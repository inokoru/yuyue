//! Multi-Book Comparative Reading ("对照阅读") Sessions, Independent Per-Book Authorization &
//! Evidence Namespaces, Immediate Single-Book Revocation, and Comparison Notes Export.
//!
//! Security & isolation invariants (spec "多书与外部资料" & "完整能力验收集"):
//! - Each selected book receives its own frozen authorized spans, text revision, and evidence
//!   namespace (`b1:e1`, `b2:e1`, ...).
//! - Unselected books NEVER enter the session, search results, or prompts.
//! - Same character/term names across different books NEVER auto-merge into one entity.
//! - Revoking or deleting one book immediately invalidates its handles and any composite answer
//!   containing it, while keeping all remaining books searchable.
//! - Saved comparison notes preserve the reader's own text when a book is deleted, marking only
//!   the deleted book's citations as `source_removed = true` ("来源已移除").

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::api::{YuyueCore, lock, now_ms};
use crate::companion::coverage::{
    BookTextSnapshot, format_scope_label, is_book_deleted, load_book_text, load_effective_coverage,
    safe_section_label,
};
use crate::companion::index::load_or_build_term_index;
use crate::companion::search::{ReadDirection, read_authorized_passage, search_authorized_indexed};
use crate::companion::session::{CompanionScope, CompanionToolStatus};
use crate::companion::span::{TextSpan, full_section_span, intersect_section_maps, slice_span, span_covered_by_map};
use crate::error::{CoreError, Result};

fn resolve_authorized_map(
    core: &YuyueCore,
    text: &BookTextSnapshot,
    use_whole_book: bool,
) -> Result<BTreeMap<u32, Vec<TextSpan>>> {
    if use_whole_book {
        let mut out = BTreeMap::new();
        for (idx, sents) in text.sentences.iter().enumerate() {
            if let Some(full) = full_section_span(idx as u32, sents) {
                out.insert(idx as u32, vec![full]);
            }
        }
        Ok(out)
    } else {
        Ok(load_effective_coverage(core, text)?.by_section)
    }
}

const MAX_RESEARCH_SESSIONS: usize = 16;

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchBookSpec {
    pub book_id: String,
    pub scope: CompanionScope,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchBookStatus {
    pub book_id: String,
    pub book_title: String,
    pub namespace: String,
    pub scope: CompanionScope,
    pub scope_label: String,
    pub revoked: bool,
    pub deleted: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchSessionPlan {
    pub session_id: String,
    pub question: String,
    pub books: Vec<ResearchBookStatus>,
    pub system_prompt: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchSearchHit {
    pub passage_id: String,
    pub book_id: String,
    pub book_title: String,
    pub namespace: String,
    pub section: u32,
    pub section_label: String,
    pub span: TextSpan,
    pub preview: String,
    pub score: i32,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchBookHitGroup {
    pub book_id: String,
    pub book_title: String,
    pub namespace: String,
    pub status: CompanionToolStatus,
    pub hits: Vec<ResearchSearchHit>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchSearchResponse {
    pub session_id: String,
    pub query: String,
    pub groups: Vec<ResearchBookHitGroup>,
    pub merged_hits: Vec<ResearchSearchHit>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ResearchEvidence {
    pub evidence_id: String,
    pub book_id: String,
    pub book_title: String,
    pub namespace: String,
    pub revision_digest: String,
    pub section_label: String,
    pub span: TextSpan,
    pub text: String,
    pub fingerprint: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct ResearchNoteCitation {
    pub book_id: String,
    pub book_title: String,
    pub section_label: String,
    pub span: TextSpan,
    pub quote: String,
    pub source_removed: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct ResearchComparisonNote {
    pub id: String,
    pub title: String,
    pub content: String,
    pub citations: Vec<ResearchNoteCitation>,
    pub created_at: i64,
    pub updated_at: i64,
}

pub(crate) struct ResearchBookSlot {
    pub book_id: String,
    pub book_title: String,
    pub namespace: String,
    pub scope: CompanionScope,
    pub scope_label: String,
    pub text: Arc<BookTextSnapshot>,
    pub authorized: BTreeMap<u32, Vec<TextSpan>>,
    pub revoked: bool,
    pub next_evidence_seq: u32,
}

pub(crate) struct ActiveResearchSession {
    pub ui_lang: String,
    pub slots: Vec<ResearchBookSlot>,
    /// passage_id -> (book_id, span)
    pub passages: HashMap<String, (String, TextSpan)>,
    pub next_passage_seq: u32,
    pub evidences: Vec<ResearchEvidence>,
    pub invalidated_books: Vec<String>,
    scope_narrowed: bool,
}

impl ActiveResearchSession {
    pub(crate) fn revoke_book(&mut self, book_id: &str) {
        let Some(slot) = self.slots.iter_mut().find(|slot| slot.book_id == book_id) else { return };
        slot.revoked = true;
        self.passages.retain(|_, (bid, _)| bid != book_id);
        self.evidences.retain(|e| e.book_id != book_id);
        if !self.invalidated_books.iter().any(|b| b == book_id) {
            self.invalidated_books.push(book_id.to_string());
        }
    }

    // Frozen research scopes only shrink during a session. An already composed model
    // request can contain search previews, even if no passage was subsequently opened.
    fn refresh_scope(&mut self, core: &YuyueCore, book: Option<&str>) {
        for slot in &mut self.slots {
            if slot.revoked || book.is_some_and(|id| slot.book_id != id) {
                continue;
            }
            if is_book_deleted(core, &slot.book_id)
                || !load_book_text(core, &slot.book_id).is_ok_and(|text| text.revision == slot.text.revision)
            {
                slot.revoked = true;
                self.scope_narrowed = true;
            } else if slot.scope == CompanionScope::ReadOnly {
                let live = load_effective_coverage(core, &slot.text)
                    .map(|coverage| intersect_section_maps(&slot.authorized, &coverage.by_section))
                    .unwrap_or_default();
                if slot.authorized == live {
                    continue;
                }
                slot.authorized = live;
                self.scope_narrowed = true;
            } else {
                continue;
            }
            self.passages.retain(|_, (id, span)| *id != slot.book_id
                || (!slot.revoked && span_covered_by_map(&slot.authorized, span)));
            self.evidences.retain(|ev| ev.book_id != slot.book_id
                || (!slot.revoked && span_covered_by_map(&slot.authorized, &ev.span)));
        }
    }

    fn statuses(&self, core: &YuyueCore) -> Vec<ResearchBookStatus> {
        self.slots
            .iter()
            .map(|s| {
                let del = is_book_deleted(core, &s.book_id);
                ResearchBookStatus {
                    book_id: s.book_id.clone(),
                    book_title: s.book_title.clone(),
                    namespace: s.namespace.clone(),
                    scope: s.scope,
                    scope_label: s.scope_label.clone(),
                    revoked: s.revoked || del,
                    deleted: del,
                }
            })
            .collect()
    }
}

fn research_notes_key() -> &'static str {
    "research/notes"
}

fn build_research_system_prompt(slots: &[ResearchBookSlot], ui_lang: &str) -> String {
    let book_lines: Vec<String> = slots
        .iter()
        .filter(|s| !s.revoked)
        .map(|s| format!("- [{}] 《{}》 ({})", s.namespace, s.book_title, s.scope_label))
        .collect();
    if ui_lang == "en" {
        format!(
            "You are Yuyue Book Companion in Multi-Book Comparative Reading mode.\nSelected books & authorized scopes:\n{}\nRules:\n1. Cite every claim with its book-namespaced evidence ID (e.g. [b1:e1], [b2:e1]).\n2. NEVER merge identically named people or terms across books into one entity without explicit text evidence.\n3. List agreements, disagreements, and where a book does not elaborate within its authorized scope.\n4. Never reference unselected books or unread content beyond each book's scope.",
            book_lines.join("\n")
        )
    } else {
        format!(
            "你是语阅书伴（多书对照阅读模式）。\n本次参与对照的书籍与各自授权范围：\n{}\n硬规则：\n1. 每条结论必须按书分开标注对应命名空间的证据编号（如 [b1:e1]、[b2:e1]）。\n2. 相同人名或术语跨书时绝不自动合并为同一实体。\n3. 并列说明各书共识、分歧，以及某本书在所查范围内未展开的部分（如“该书在所查范围没有展开定义”）。\n4. 严禁引用未选书籍或超出各书当前授权范围的后文。",
            book_lines.join("\n")
        )
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Starts a multi-book comparative reading session with per-book independent authorizations
    /// and isolated evidence namespaces (`b1`, `b2`, ...).
    pub fn companion_research_begin(
        &self,
        books: Vec<ResearchBookSpec>,
        question: String,
        ui_lang: String,
    ) -> Result<ResearchSessionPlan> {
        if books.is_empty() {
            return Err(CoreError::bad_book("at least one book is required"));
        }
        let mut slots = Vec::with_capacity(books.len());
        let mut seen = std::collections::HashSet::new();
        for spec in books {
            if !seen.insert(spec.book_id.clone()) || is_book_deleted(self, &spec.book_id) {
                continue;
            }
            let text = load_book_text(self, &spec.book_id)?;
            let is_whole = matches!(spec.scope, CompanionScope::WholeOnce | CompanionScope::WholeBook);
            let is_once = spec.scope == CompanionScope::WholeOnce;
            let authorized = resolve_authorized_map(self, &text, is_whole)?;
            let scope_label = format_scope_label(&text, &authorized, is_whole, is_once, &ui_lang);
            let title = self
                .summary(&spec.book_id)
                .map(|s| s.title)
                .unwrap_or_else(|_| text.manifest.title.clone());
            let ns = format!("b{}", slots.len() + 1);
            slots.push(ResearchBookSlot {
                book_id: spec.book_id,
                book_title: title,
                namespace: ns,
                scope: spec.scope,
                scope_label,
                text,
                authorized,
                revoked: false,
                next_evidence_seq: 0,
            });
        }
        if slots.is_empty() {
            return Err(CoreError::not_found("book"));
        }

        let system_prompt = build_research_system_prompt(&slots, &ui_lang);
        let n = getrandom::u64().unwrap_or(1);
        let session_id = format!("res_{n:012x}");

        let session = ActiveResearchSession {
            ui_lang,
            slots,
            passages: HashMap::new(),
            next_passage_seq: 0,
            evidences: Vec::new(),
            invalidated_books: Vec::new(),
            scope_narrowed: false,
        };
        let statuses = session.statuses(self);

        {
            let mut map = lock(&self.companion.research_sessions);
            if map.len() >= MAX_RESEARCH_SESSIONS {
                if let Some(k) = map.keys().next().cloned() {
                    map.remove(&k);
                }
            }
            map.insert(session_id.clone(), session);
        }

        Ok(ResearchSessionPlan {
            session_id,
            question,
            books: statuses,
            system_prompt,
        })
    }

    /// Searches strictly within each active book's authorized spans first, preserves independent
    /// per-book no-hit status, and returns merged ranked hits without leaking unselected or revoked books.
    pub fn companion_research_search(
        &self,
        session_id: String,
        query: String,
    ) -> Result<ResearchSearchResponse> {
        let mut sessions = lock(&self.companion.research_sessions);
        let sess = sessions.get_mut(&session_id).ok_or_else(|| CoreError::not_found("research session"))?;
        sess.refresh_scope(self, None);
        let mut raw_groups = Vec::new();
        for slot in sess.slots.iter().filter(|slot| !slot.revoked) {
            let idx = load_or_build_term_index(self, &slot.text);
            let hits = search_authorized_indexed(
                &slot.text, &slot.authorized, slot.scope != CompanionScope::ReadOnly,
                &query, &[], idx.as_deref(), None, None, &sess.ui_lang,
            );
            raw_groups.push((slot.book_id.clone(), slot.book_title.clone(), slot.namespace.clone(), hits));
        }

        let mut groups = Vec::new();
        let mut merged_hits = Vec::new();
        for (book_id, book_title, namespace, hits) in raw_groups {
            if hits.is_empty() {
                groups.push(ResearchBookHitGroup {
                    book_id,
                    book_title,
                    namespace,
                    status: CompanionToolStatus::NoHits,
                    hits: Vec::new(),
                });
                continue;
            }
            let mut group_hits = Vec::with_capacity(hits.len());
            for h in hits {
                sess.next_passage_seq += 1;
                let pid = format!("{namespace}:p{}", sess.next_passage_seq);
                sess.passages.insert(pid.clone(), (book_id.clone(), h.span));
                let item = ResearchSearchHit {
                    passage_id: pid,
                    book_id: book_id.clone(),
                    book_title: book_title.clone(),
                    namespace: namespace.clone(),
                    section: h.section,
                    section_label: h.section_label,
                    span: h.span,
                    preview: h.preview,
                    score: h.score,
                };
                merged_hits.push(item.clone());
                group_hits.push(item);
            }
            groups.push(ResearchBookHitGroup {
                book_id,
                book_title,
                namespace,
                status: CompanionToolStatus::Ok,
                hits: group_hits,
            });
        }
        merged_hits.sort_by(|a, b| b.score.cmp(&a.score).then_with(|| a.book_id.cmp(&b.book_id)));

        Ok(ResearchSearchResponse {
            session_id,
            query,
            groups,
            merged_hits,
        })
    }

    /// Reads a passage from `session_id` by its namespaced `passage_id`, returning namespaced
    /// verified evidence (`b1:e1`, `b2:e1`, ...). Rejects immediately if that book was revoked/deleted.
    pub fn companion_research_read_passage(
        &self,
        session_id: String,
        passage_id: String,
    ) -> Result<ResearchEvidence> {
        let mut map = lock(&self.companion.research_sessions);
        let Some(sess) = map.get_mut(&session_id) else {
            return Err(CoreError::not_found("research session"));
        };
        let Some((book_id, span)) = sess.passages.get(&passage_id).cloned() else {
            return Err(CoreError::not_found("research passage"));
        };
        sess.refresh_scope(self, Some(&book_id));
        if !sess.passages.contains_key(&passage_id) {
            return Err(CoreError::not_found("unauthorized passage"));
        }
        let ui_lang = sess.ui_lang.clone();
        let Some(slot) = sess.slots.iter_mut().find(|s| s.book_id == book_id && !s.revoked) else {
            return Err(CoreError::not_found("book revoked"));
        };
        let is_whole = matches!(slot.scope, CompanionScope::WholeOnce | CompanionScope::WholeBook);
        let slice = read_authorized_passage(
            &slot.text,
            &slot.authorized,
            is_whole,
            span.section,
            span.start,
            ReadDirection::Around,
            700,
            &ui_lang,
        )
        .ok_or_else(|| CoreError::not_found("unauthorized passage"))?;

        slot.next_evidence_seq += 1;
        let eid = format!("{}:e{}", slot.namespace, slot.next_evidence_seq);
        let raw_txt = slot
            .text
            .sentences
            .get(slice.span.section as usize)
            .map(|sents| slice_span(sents, &slice.span))
            .unwrap_or_else(|| slice.text.clone());
        let fp = blake3::hash(raw_txt.as_bytes()).to_hex()[..12].to_string();
        let ev = ResearchEvidence {
            evidence_id: eid,
            book_id: slot.book_id.clone(),
            book_title: slot.book_title.clone(),
            namespace: slot.namespace.clone(),
            revision_digest: slot.text.revision.digest.clone(),
            section_label: slice.section_label,
            span: slice.span,
            text: slice.text,
            fingerprint: fp,
        };
        sess.evidences.push(ev.clone());
        Ok(ev)
    }

    /// Revalidate composite messages before sending or publishing a model response.
    pub fn companion_research_preflight(&self, session_id: String) -> Result<()> {
        let mut sessions = lock(&self.companion.research_sessions);
        let session = sessions.get_mut(&session_id).ok_or_else(|| CoreError::not_found("research session"))?;
        session.refresh_scope(self, None);
        if session.scope_narrowed || !session.invalidated_books.is_empty() {
            return Err(CoreError::not_found("research scope changed"));
        }
        Ok(())
    }

    /// Immediately revokes a single book from `session_id` without disrupting other books in the session.
    pub fn companion_research_revoke_book(
        &self,
        session_id: String,
        book_id: String,
    ) -> Result<Vec<ResearchBookStatus>> {
        let mut map = lock(&self.companion.research_sessions);
        let Some(sess) = map.get_mut(&session_id) else {
            return Err(CoreError::not_found("research session"));
        };
        sess.revoke_book(&book_id);
        Ok(sess.statuses(self))
    }

    /// Saves a reader's multi-book comparison note with citations pointing to each book.
    pub fn companion_research_save_note(
        &self,
        note_id: Option<String>,
        title: String,
        content: String,
        citations: Vec<ResearchNoteCitation>,
    ) -> Result<ResearchComparisonNote> {
        let now = now_ms();
        let mut store = lock(&self.store);
        let mut notes: Vec<ResearchComparisonNote> = store
            .local_get(research_notes_key())?
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default();

        let id = note_id.unwrap_or_else(|| {
            let r = getrandom::u64().unwrap_or(1);
            format!("rnote_{r:012x}")
        });

        let note = if let Some(existing) = notes.iter_mut().find(|n| n.id == id) {
            existing.title = title;
            existing.content = content;
            existing.citations = citations;
            existing.updated_at = now;
            existing.clone()
        } else {
            let n = ResearchComparisonNote {
                id,
                title,
                content,
                citations,
                created_at: now,
                updated_at: now,
            };
            notes.push(n.clone());
            n
        };
        store.local_set(research_notes_key(), &serde_json::to_value(&notes)?)?;
        Ok(note)
    }

    /// Lists all saved multi-book comparison notes, automatically marking citations whose source
    /// book has been deleted as `source_removed = true` while preserving reader text (spec line 129).
    pub fn companion_research_list_notes(&self, ui_lang: String) -> Result<Vec<ResearchComparisonNote>> {
        let notes: Vec<ResearchComparisonNote> = {
            let store = lock(&self.store);
            store
                .local_get(research_notes_key())?
                .and_then(|v| serde_json::from_value(v).ok())
                .unwrap_or_default()
        };
        let mut out = Vec::with_capacity(notes.len());
        for mut n in notes {
            for c in &mut n.citations {
                let deleted = is_book_deleted(self, &c.book_id) || load_book_text(self, &c.book_id).is_err();
                c.source_removed = deleted;
                if deleted {
                    c.section_label = if ui_lang == "en" {
                        "Source removed".into()
                    } else {
                        "来源已移除".into()
                    };
                } else if let Ok(text) = load_book_text(self, &c.book_id) {
                    if let Some(sents) = text.sentences.get(c.span.section as usize) {
                        let live_q = slice_span(sents, &c.span);
                        if !live_q.is_empty() {
                            c.quote = live_q;
                        }
                    }
                    c.section_label = safe_section_label(&text, c.span.section, &[c.span], false, &ui_lang);
                }
            }
            out.push(n);
        }
        out.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
        Ok(out)
    }

    /// Exports a comparison note + its citations to clean Markdown.
    pub fn companion_research_export_note_markdown(&self, note_id: String, ui_lang: String) -> Result<String> {
        let notes = self.companion_research_list_notes(ui_lang.clone())?;
        let Some(note) = notes.into_iter().find(|n| n.id == note_id) else {
            return Err(CoreError::not_found("research note"));
        };
        let mut md = format!("# {}\n\n{}\n\n", note.title, note.content);
        if !note.citations.is_empty() {
            md.push_str(if ui_lang == "en" { "## Citations\n\n" } else { "## 引用出处\n\n" });
            for c in &note.citations {
                if c.source_removed {
                    md.push_str(&format!("- 《{}》 — {}\n", c.book_title, c.section_label));
                } else {
                    md.push_str(&format!(
                        "- 《{}》（{}）\n  > {}\n",
                        c.book_title,
                        c.section_label,
                        c.quote.trim()
                    ));
                }
            }
        }
        Ok(md)
    }
}


impl YuyueCore {
    pub(crate) fn refresh_research_scopes(&self, book: Option<&str>) {
        for session in lock(&self.companion.research_sessions).values_mut() {
            session.refresh_scope(self, book);
        }
    }
}
