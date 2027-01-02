//! Highlights, thoughts, bookmarks, in-book search and the time spent in each chapter.
//!
//! Registers: `mark/<book>/<id>` · `section` / `start` / `end` / `text` / `style` / `note` /
//! `at` / `review` / `reviewedAt` / `deleted`, `bookmark/<book>/<id>` · `section` / `sentence` / `text` / `at` /
//! `deleted`, and `time/<book>/<device>` · `s<section>` = `{read, listen}` in seconds. Only
//! one device writes each time register, so adding up stays right after a sync.
//!
//! A highlight's ends are a sentence and a character offset into that sentence's text as the
//! page shows it; the reader works them out and draws them.

use std::collections::{BTreeMap, HashSet};

use serde_json::{Value, json};

use crate::api::{YuyueCore, check_hex_id, lock, new_hex_id, now_ms};
use crate::error::{CoreError, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MarkStyle {
    Yellow,
    Blue,
    Pink,
    /// A red wavy line.
    Wave,
    Underline,
    Dotted,
}

impl MarkStyle {
    pub(crate) fn name(self) -> &'static str {
        match self {
            MarkStyle::Yellow => "yellow",
            MarkStyle::Blue => "blue",
            MarkStyle::Pink => "pink",
            MarkStyle::Wave => "wave",
            MarkStyle::Underline => "underline",
            MarkStyle::Dotted => "dotted",
        }
    }

    pub(crate) fn from_name(s: &str) -> MarkStyle {
        match s {
            "blue" => MarkStyle::Blue,
            "pink" => MarkStyle::Pink,
            "wave" => MarkStyle::Wave,
            "underline" => MarkStyle::Underline,
            "dotted" => MarkStyle::Dotted,
            _ => MarkStyle::Yellow,
        }
    }
}

/// A place inside a section: a sentence and a character offset into it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, serde::Serialize, serde::Deserialize, uniffi::Record)]
pub struct TextPoint {
    pub sentence: u32,
    pub offset: u32,
}

/// Identifies one highlight by its book ID and mark ID, for atomic batch operations.
#[derive(Clone, Debug, PartialEq, Eq, Hash, uniffi::Record)]
pub struct MarkRef {
    pub book: String,
    pub id: String,
}

/// 划线, with the thought written on it if any (想法).
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Mark {
    pub id: String,
    pub section: u32,
    pub start: TextPoint,
    pub end: TextPoint,
    /// The words marked, as they were.
    pub text: String,
    pub style: MarkStyle,
    pub note: Option<String>,
    pub at: i64,
    /// 双击耳机: marked while listening, shown with a small headphone.
    pub heard: bool,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Bookmark {
    pub id: String,
    pub section: u32,
    pub sentence: u32,
    /// The start of the sentence it was put on.
    pub text: String,
    pub at: i64,
}

/// One place a search found.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SearchHit {
    pub section: u32,
    pub sentence: u32,
    /// Which match within the sentence (0 for the first).
    pub nth: u32,
    /// The words before, starting with "……" when the sentence goes on further back.
    pub before: String,
    pub matched: String,
    /// The words after, ending with "……" when the sentence goes on.
    pub after: String,
}

/// A highlight up for 今天回顾, with the book it is in.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ReviewItem {
    pub book: String,
    pub mark: Mark,
}

/// 今天回顾: what is left to look at today, and how many were looked at already.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ReviewDeck {
    pub items: Vec<ReviewItem>,
    pub done_today: u32,
}

/// A highlight kept in 回顾 comes back after this long.
const REVIEW_AGAIN_MS: i64 = 7 * 24 * 3600 * 1000;

/// Time spent on one book on one day (the app's local "2026-10-16"), added up over every device:
/// what 我的 · 阅读统计 counts.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct DayTime {
    pub day: String,
    pub book: String,
    pub read_seconds: u32,
    pub listen_seconds: u32,
}

/// Time spent in one section, added up over every device.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SectionTime {
    pub section: u32,
    pub read_seconds: u32,
    pub listen_seconds: u32,
}

fn new_id() -> String { new_hex_id() }
fn check_id(id: &str) -> Result<()> { check_hex_id(id, "note") }

fn point(v: Option<&Value>) -> Option<TextPoint> {
    let v = v?;
    Some(TextPoint { sentence: v.get("s")?.as_u64()? as u32, offset: v.get("o")?.as_u64()? as u32 })
}

pub(crate) fn live(f: &BTreeMap<String, Value>) -> bool {
    f.get("deleted") != Some(&json!(true))
}

fn int(f: &BTreeMap<String, Value>, key: &str) -> i64 {
    f.get(key).and_then(Value::as_i64).unwrap_or(0)
}

fn normalize_note_newlines(raw: &str) -> String {
    if !raw.contains('\r') {
        return raw.to_string();
    }
    raw.replace("\r\n", "\n").replace('\r', "\n")
}

pub(crate) fn mark_from(id: &str, f: &BTreeMap<String, Value>) -> Option<Mark> {
    Some(Mark {
        id: id.to_string(),
        section: f.get("section")?.as_u64()? as u32,
        start: point(f.get("start"))?,
        end: point(f.get("end"))?,
        text: f.get("text").and_then(Value::as_str).unwrap_or_default().to_string(),
        style: MarkStyle::from_name(f.get("style").and_then(Value::as_str).unwrap_or_default()),
        note: f.get("note").and_then(Value::as_str).map(normalize_note_newlines),
        at: int(f, "at"),
        heard: f.get("heard").and_then(Value::as_bool).unwrap_or(false),
    })
}

fn clean_note(note: Option<String>) -> Option<String> {
    note.map(|n| normalize_note_newlines(&n).trim().to_string()).filter(|n| !n.is_empty())
}

/// How far a search hit's context reaches on each side, in characters.
const CONTEXT: usize = 14;
/// A search stops after this many hits.
const MAX_HITS: usize = 500;

#[uniffi::export]
impl YuyueCore {

    /// The book's highlights in reading order.
    pub fn marks(&self, book: String) -> Result<Vec<Mark>> {
        self.book_dir(&book)?;
        let store = self.read_store()?;
        let bypass_index = self.pdf_reflow_parent_internal(&book).is_some() || self.has_pdf_reflow_dir(&book);
        if !bypass_index && store.mark_index_is_ready()? && store.get(&format!("book/{book}"), "deleted")? != Some(json!(true)) {
            let mut stmt = store.conn().prepare_cached(
                "SELECT mark_id, section, start_sentence, start_offset, end_sentence, end_offset, \
                 text, note, style, at, heard \
                 FROM mark_index WHERE book_id = ?1 \
                 ORDER BY section, start_sentence, start_offset, at",
            )?;
            let rows = stmt.query_map([&book], |r| {
                let style_s: String = r.get(8)?;
                Ok(Mark {
                    id: r.get(0)?,
                    section: r.get::<_, i64>(1)?.max(0) as u32,
                    start: TextPoint {
                        sentence: r.get::<_, i64>(2)?.max(0) as u32,
                        offset: r.get::<_, i64>(3)?.max(0) as u32,
                    },
                    end: TextPoint {
                        sentence: r.get::<_, i64>(4)?.max(0) as u32,
                        offset: r.get::<_, i64>(5)?.max(0) as u32,
                    },
                    text: r.get(6)?,
                    note: r.get(7)?,
                    style: MarkStyle::from_name(&style_s),
                    at: r.get(9)?,
                    heard: r.get::<_, i64>(10)? != 0,
                })
            })?;
            return Ok(rows.collect::<std::result::Result<Vec<_>, _>>()?);
        }
        let prefix = format!("mark/{book}/");
        let entities = store.entities(&prefix)?;
        let mut out: Vec<Mark> = entities
            .into_iter()
            .filter(|(_, f)| live(f))
            .filter_map(|(e, f)| mark_from(e.strip_prefix(&prefix)?, &f))
            .collect();
        out.sort_by_key(|a| (a.section, a.start, a.at));
        Ok(out)
    }

    /// How many highlights each book has, books without any left out: one pass over the
    /// store, for counts that would otherwise fetch every book's marks.
    pub fn mark_counts(&self) -> Result<std::collections::HashMap<String, u32>> {
        let mut out = std::collections::HashMap::new();
        // What `mark_from` can't do without: a section and two points, as whole numbers ≥ 0.
        const WHOLE: &str = "json_type(value) = 'integer' AND json_extract(value, '$') >= 0";
        const POINT: &str = "json_type(value, '$.s') = 'integer' AND json_extract(value, '$.s') >= 0 \
             AND json_type(value, '$.o') = 'integer' AND json_extract(value, '$.o') >= 0";
        let required = [("section", WHOLE), ("start", POINT), ("end", POINT)];
        let store = self.read_store()?;
        let mut reflow_to_parent = std::collections::HashMap::new();
        for (entity, fields) in store.entities("book/")? {
            if live(&fields)
                && let Some(id) = entity.strip_prefix("book/")
            {
                reflow_to_parent.insert(crate::pdf_reflow::pdf_reflow_id(id), id.to_string());
            }
        }
        let entities = store.live_entities("mark/", &required)?;
        for entity in entities {
            if let Some((book, _)) = entity["mark/".len()..].split_once('/') {
                let target = reflow_to_parent.get(book).map(String::as_str).unwrap_or(book);
                *out.entry(target.to_string()).or_insert(0) += 1;
            }
        }
        Ok(out)
    }

    /// Marks `text` from `start` to `end` of a section.
    pub fn add_mark(
        &self,
        book: String,
        section: u32,
        start: TextPoint,
        end: TextPoint,
        text: String,
        style: MarkStyle,
        note: Option<String>,
    ) -> Result<Mark> {
        self.insert_mark(book, section, start, end, text, style, note, false)
    }

    /// 双击耳机: marks the sentence just heard, unless a mark already covers it.
    pub fn mark_heard(&self, book: String, section: u32, start: TextPoint, end: TextPoint, text: String, style: MarkStyle) -> Result<Mark> {
        if let Some(mark) = self.marks(book.clone())?.into_iter().find(|m| m.section == section && m.start <= start && m.end >= end) {
            return Ok(mark);
        }
        self.insert_mark(book, section, start, end, text, style, None, true)
    }

    pub fn set_mark_style(&self, book: String, id: String, style: MarkStyle) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (storage_book, index_book) = self.resolve_mark_owner(&book, &id)?;
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        let ent = format!("mark/{storage_book}/{id}");
        store.set_many_then(&[(ent.as_str(), "style", json!(style.name()))], |tx| {
            if was_ready {
                crate::mark_index::update_mark_style_in_tx(tx, &index_book, &id, style)?;
            }
            Ok(())
        })
    }

    /// 想法: the thought on a highlight; empty takes it off and leaves the highlight.
    pub fn set_mark_note(&self, book: String, id: String, note: Option<String>) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (storage_book, index_book) = self.resolve_mark_owner(&book, &id)?;
        let note = clean_note(note);
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        let ent = format!("mark/{storage_book}/{id}");
        let val = note.as_ref().map_or(Value::Null, |n| json!(n));
        store.set_many_then(&[(ent.as_str(), "note", val)], |tx| {
            if was_ready {
                crate::mark_index::update_mark_note_in_tx(tx, &index_book, &id, note.as_deref())?;
            }
            Ok(())
        })
    }

    /// Moves a highlight's ends and updates its quoted words, keeping style and thought intact.
    pub fn set_mark_range(&self, book: String, id: String, start: TextPoint, end: TextPoint, text: String) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (start, end) = if end < start { (end, start) } else { (start, end) };
        let clean = text.trim();
        if start == end || clean.is_empty() {
            return Err(CoreError::Invalid { detail: crate::i18n::tr("没有选中文字", "Nothing is selected") });
        }
        let (storage_book, index_book) = self.resolve_mark_owner(&book, &id)?;
        let entity = format!("mark/{storage_book}/{id}");
        let section = lock(&self.store).get(&entity, "section")?.and_then(|v| v.as_u64()).map(|s| s as u32);
        let chapter_title = section.and_then(|sec| self.resolve_mark_chapter_title(&storage_book, sec, start.sentence));
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        let writes = [
            (entity.as_str(), "start", json!({ "s": start.sentence, "o": start.offset })),
            (entity.as_str(), "end", json!({ "s": end.sentence, "o": end.offset })),
            (entity.as_str(), "text", json!(clean)),
        ];
        store.set_many_then(&writes, |tx| {
            if was_ready {
                crate::mark_index::update_mark_range_in_tx(
                    tx,
                    &index_book,
                    &id,
                    start,
                    end,
                    clean,
                    chapter_title.as_deref(),
                )?;
            }
            Ok(())
        })
    }

    pub fn delete_mark(&self, book: String, id: String) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (storage_book, index_book) = self.resolve_mark_owner(&book, &id)?;
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        let ent = format!("mark/{storage_book}/{id}");
        store.set_many_then(&[(ent.as_str(), "deleted", json!(true))], |tx| {
            if was_ready {
                crate::mark_index::delete_mark_row_in_tx(tx, &index_book, &id)?;
            }
            Ok(())
        })
    }

    pub fn restore_mark(&self, book: String, id: String) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (storage_book, _) = self.resolve_mark_owner(&book, &id)?;
        self.set_deleted("mark", &storage_book, &id, false)
    }

    /// Soft-deletes multiple highlights in one atomic SQLite transaction (and removes them
    /// from the local `mark_index` immediately when the index is warm).
    pub fn delete_marks(&self, refs: Vec<MarkRef>) -> Result<u32> {
        let unique = self.validate_mark_refs(refs)?;
        if unique.is_empty() {
            return Ok(0);
        }
        let mut entities = Vec::with_capacity(unique.len());
        let mut index_refs = Vec::with_capacity(unique.len());
        for r in &unique {
            let (storage_book, index_book) = self.resolve_mark_owner(&r.book, &r.id)?;
            entities.push(format!("mark/{storage_book}/{}", r.id));
            index_refs.push(MarkRef { book: index_book, id: r.id.clone() });
        }
        let writes: Vec<(&str, &str, Value)> = entities.iter().map(|e| (e.as_str(), "deleted", json!(true))).collect();
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        store.set_many_then(&writes, |tx| {
            if was_ready {
                crate::mark_index::delete_mark_rows_in_tx(tx, &index_refs)?;
            }
            Ok(())
        })?;
        Ok(unique.len().min(u32::MAX as usize) as u32)
    }

    /// Restores multiple soft-deleted highlights in one atomic SQLite transaction (for batch Undo).
    pub fn restore_marks(&self, refs: Vec<MarkRef>) -> Result<u32> {
        let unique = self.validate_mark_refs(refs)?;
        if unique.is_empty() {
            return Ok(0);
        }
        let mut entities = Vec::with_capacity(unique.len());
        for r in &unique {
            let (storage_book, _) = self.resolve_mark_owner(&r.book, &r.id)?;
            entities.push(format!("mark/{storage_book}/{}", r.id));
        }
        let writes: Vec<(&str, &str, Value)> = entities.iter().map(|e| (e.as_str(), "deleted", json!(false))).collect();
        lock(&self.store).set_many(&writes)?;
        Ok(unique.len().min(u32::MAX as usize) as u32)
    }

    /// Changes the highlight style of multiple highlights in one atomic SQLite transaction.
    pub fn set_marks_style(&self, refs: Vec<MarkRef>, style: MarkStyle) -> Result<u32> {
        let unique = self.validate_mark_refs(refs)?;
        if unique.is_empty() {
            return Ok(0);
        }
        let style_name = style.name();
        let mut entities = Vec::with_capacity(unique.len());
        let mut index_refs = Vec::with_capacity(unique.len());
        for r in &unique {
            let (storage_book, index_book) = self.resolve_mark_owner(&r.book, &r.id)?;
            entities.push(format!("mark/{storage_book}/{}", r.id));
            index_refs.push(MarkRef { book: index_book, id: r.id.clone() });
        }
        let writes: Vec<(&str, &str, Value)> = entities.iter().map(|e| (e.as_str(), "style", json!(style_name))).collect();
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        store.set_many_then(&writes, |tx| {
            if was_ready {
                crate::mark_index::update_marks_style_in_tx(tx, &index_refs, style)?;
            }
            Ok(())
        })?;
        Ok(unique.len().min(u32::MAX as usize) as u32)
    }

    /// 今天回顾: up to `count` highlights for today, never-seen ones first (oldest first), then
    /// kept ones not seen for a week. `day_start` is the local midnight in ms; whatever was
    /// looked at since then counts toward today's `count`. With `book`, only that book.
    pub fn review_today(&self, book: Option<String>, day_start: i64, count: u32) -> Result<ReviewDeck> {
        let store = self.read_store()?;
        let mut gone: HashSet<String> = HashSet::new();
        let mut reflow_to_parent: std::collections::HashMap<String, String> = std::collections::HashMap::new();
        for (entity, f) in store.entities("book/")? {
            let Some(id) = entity.strip_prefix("book/") else { continue };
            let rid = crate::pdf_reflow::pdf_reflow_id(id);
            if !live(&f) {
                gone.insert(id.to_string());
                gone.insert(rid);
            } else {
                reflow_to_parent.insert(rid, id.to_string());
            }
        }
        let prefixes: Vec<String> = match &book {
            Some(b) => vec![format!("mark/{b}/"), format!("mark/{}/", crate::pdf_reflow::pdf_reflow_id(b))],
            None => vec!["mark/".to_string()],
        };
        let now = now_ms();
        let mut done_today = 0u32;
        let mut due = BTreeMap::new();
        let limit = count as usize;
        for prefix in prefixes {
            let upper = crate::store::prefix_upper(&prefix).unwrap();
            store.visit_entities(&prefix, &upper, |entity, f| {
                if !live(&f) { return; }
                let Some((b, id)) = entity.strip_prefix("mark/").and_then(|r| r.split_once('/')) else { return };
                if gone.contains(b) { return; }
                let reviewed = int(&f, "reviewedAt");
                if f.contains_key("reviewedAt") && reviewed >= day_start {
                    done_today += 1;
                    return;
                }
                let wait = match f.get("review").and_then(Value::as_str) {
                    Some("drop") => return,
                    Some(_) if now - reviewed < REVIEW_AGAIN_MS => return,
                    Some(_) => reviewed,
                    None => 0,
                };
                if done_today >= count { return; }
                let at = int(&f, "at");
                if due.len() >= limit && due.last_key_value().is_some_and(|((w, a, _), _)| (*w, *a) <= (wait, at)) {
                    return;
                }
                let Some(mark) = mark_from(id, &f) else { return };
                let display_book = reflow_to_parent.get(b).cloned().unwrap_or_else(|| b.to_string());
                let item = ReviewItem { book: display_book, mark };
                due.insert((wait, at, entity), item);
                if due.len() > limit { due.pop_last(); }
            })?;
        }
        let left = count.saturating_sub(done_today) as usize;
        Ok(ReviewDeck { items: due.into_values().take(left).collect(), done_today })
    }

    /// 留下 (`keep`) or 不要了 in 回顾. 不要了 only stops it coming back; the highlight stays.
    pub fn set_mark_review(&self, book: String, id: String, keep: bool) -> Result<()> {
        self.book_dir(&book)?;
        check_id(&id)?;
        let (storage_book, _) = self.resolve_mark_owner(&book, &id)?;
        lock(&self.store).set_fields(
            &format!("mark/{storage_book}/{id}"),
            &[("review", json!(if keep { "keep" } else { "drop" })), ("reviewedAt", json!(now_ms()))],
        )
    }

    /// The book's bookmarks in reading order.
    pub fn bookmarks(&self, book: String) -> Result<Vec<Bookmark>> {
        self.book_dir(&book)?;
        let prefix = format!("bookmark/{book}/");
        let entities = self.read_store()?.entities(&prefix)?;
        let mut out: Vec<Bookmark> = entities
            .into_iter()
            .filter(|(_, f)| live(f))
            .filter_map(|(e, f)| {
                Some(Bookmark {
                    id: e.strip_prefix(&prefix)?.to_string(),
                    section: f.get("section")?.as_u64()? as u32,
                    sentence: f.get("sentence")?.as_u64()? as u32,
                    text: f.get("text").and_then(Value::as_str).unwrap_or_default().to_string(),
                    at: int(&f, "at"),
                })
            })
            .collect();
        out.sort_by_key(|a| (a.section, a.sentence, a.at));
        Ok(out)
    }

    /// Puts a bookmark on a sentence, with the sentence's opening words to show for it.
    pub fn add_bookmark(&self, book: String, section: u32, sentence: u32) -> Result<Bookmark> {
        let dir = self.book_dir(&book)?;
        // An audiobook has no sentences: the app shows its bookmarks by the time.
        let text: String = crate::book::sentences(&dir, section)
            .ok()
            .and_then(|all| all.get(sentence as usize).map(|s| s.trim().chars().take(60).collect()))
            .unwrap_or_default();
        let id = new_id();
        let at = now_ms();
        lock(&self.store).set_fields(
            &format!("bookmark/{book}/{id}"),
            &[("section", json!(section)), ("sentence", json!(sentence)), ("text", json!(text)), ("at", json!(at))],
        )?;
        Ok(Bookmark { id, section, sentence, text, at })
    }

    pub fn delete_bookmark(&self, book: String, id: String) -> Result<()> {
        self.set_deleted("bookmark", &book, &id, true)
    }

    pub fn restore_bookmark(&self, book: String, id: String) -> Result<()> {
        self.set_deleted("bookmark", &book, &id, false)
    }

    /// 书内搜索: every place `query` turns up, in reading order, ignoring case.
    pub fn search_book(&self, book: String, query: String) -> Result<Vec<SearchHit>> {
        let dir = self.book_dir(&book)?;
        let query_lower = query.trim().to_lowercase();
        let query: Vec<char> = query_lower.chars().collect();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let query_has_case = query.iter().any(|&c| c.is_alphabetic() && c.to_uppercase().ne(std::iter::once(c)));
        let query_ascii_bytes = if query_lower.is_ascii() { Some(query_lower.as_bytes()) } else { None };
        let rules = self.rules_for(&book, false)?;
        let manifest = self.manifest(&book)?;
        let Ok(mut reader) = crate::book::SectionReader::open(&dir) else {
            return Ok(Vec::new());
        };
        let mut out = Vec::new();
        for (i, section) in manifest.sections.iter().enumerate() {
            if section.sentences == 0 {
                continue;
            }
            let Ok(sentences) = reader.sentences(i as u32) else { continue };
            for (s, text) in sentences.into_iter().enumerate() {
                let text = if rules.is_empty() { text } else { rules.apply(&text) };
                // Zero-allocation fast reject for non-matching sentences (>99% of a book).
                if !query_has_case {
                    if !text.contains(&query_lower) {
                        continue;
                    }
                } else if let Some(qbytes) = query_ascii_bytes {
                    if text.is_ascii()
                        && !text
                            .as_bytes()
                            .windows(qbytes.len())
                            .any(|w| w.eq_ignore_ascii_case(qbytes))
                    {
                        continue;
                    }
                }
                let chars: Vec<char> = text.chars().collect();
                let lower: Vec<char> = chars.iter().map(|c| c.to_lowercase().next().unwrap_or(*c)).collect();
                let mut nth = 0;
                let mut k = 0;
                while k + query.len() <= lower.len() {
                    if lower[k..k + query.len()] == query[..] {
                        let from = k.saturating_sub(CONTEXT);
                        let to = (k + query.len() + CONTEXT).min(chars.len());
                        out.push(SearchHit {
                            section: i as u32,
                            sentence: s as u32,
                            nth,
                            before: format!(
                                "{}{}",
                                if from > 0 { "……" } else { "" },
                                chars[from..k].iter().collect::<String>().trim_start()
                            ),
                            matched: chars[k..k + query.len()].iter().collect(),
                            after: format!(
                                "{}{}",
                                chars[k + query.len()..to].iter().collect::<String>().trim_end(),
                                if to < chars.len() { "……" } else { "" }
                            ),
                        });
                        if out.len() >= MAX_HITS {
                            return Ok(out);
                        }
                        nth += 1;
                        k += query.len();
                    } else {
                        k += 1;
                    }
                }
            }
        }
        Ok(out)
    }

    /// Adds time spent in a section on this device: reading with the eyes, or listening. `day` is
    /// the app's local date, "2026-10-16", for 阅读统计.
    pub fn add_time(&self, book: String, section: u32, read_seconds: u32, listen_seconds: u32, day: String) -> Result<()> {
        self.book_dir(&book)?;
        if read_seconds == 0 && listen_seconds == 0 {
            return Ok(());
        }
        if !is_day(&day) {
            return Err(CoreError::Invalid { detail: format!("not a day: {day}") });
        }
        let mut store = lock(&self.store);
        let device = store.device().to_string();
        let add = |store: &crate::store::Store, entity: &str, field: &str| -> Result<Value> {
            let old = store.get(entity, field)?;
            let get = |k: &str| old.as_ref().and_then(|v| v.get(k)).and_then(Value::as_u64).unwrap_or(0);
            Ok(json!({ "read": get("read") + read_seconds as u64, "listen": get("listen") + listen_seconds as u64 }))
        };
        let day_book = self.pdf_reflow_parent_internal(&book).unwrap_or_else(|| book.clone());
        let time_entity = format!("time/{book}/{device}");
        let time_field = format!("s{section}");
        let time_value = add(&store, &time_entity, &time_field)?;
        let day_entity = format!("days/{day}/{device}");
        let day_value = add(&store, &day_entity, &day_book)?;
        store.set_many(&[
            (time_entity.as_str(), time_field.as_str(), time_value),
            (day_entity.as_str(), day_book.as_str(), day_value),
        ])
    }

    /// Time spent on each book on each day from `from` to `to` ("2026-10-01", both included),
    /// over every device; days with nothing are left out.
    pub fn day_times(&self, from: String, to: String) -> Result<Vec<DayTime>> {
        let mut sums: BTreeMap<(String, String), (u64, u64)> = BTreeMap::new();
        let lower = format!("days/{from}");
        let upper = crate::store::prefix_upper(&format!("days/{to}/"))
            .unwrap_or_else(|| format!("days/{to}\u{10FFFF}"));
        self.read_store()?.visit_entities(&lower, &upper, |entity, fields| {
            let Some(day) = entity.strip_prefix("days/").and_then(|r| r.split('/').next()) else { return };
            if day < from.as_str() || day > to.as_str() {
                return;
            }
            for (book, v) in fields {
                let e = sums.entry((day.to_string(), book)).or_default();
                e.0 += v.get("read").and_then(Value::as_u64).unwrap_or(0);
                e.1 += v.get("listen").and_then(Value::as_u64).unwrap_or(0);
            }
        })?;
        let clamp = |n: u64| n.min(u32::MAX as u64) as u32;
        Ok(sums
            .into_iter()
            .map(|((day, book), (r, l))| DayTime { day, book, read_seconds: clamp(r), listen_seconds: clamp(l) })
            .collect())
    }

    /// Time spent in each section, over every device; sections never opened are left out.
    pub fn section_times(&self, book: String) -> Result<Vec<SectionTime>> {
        self.book_dir(&book)?;
        let mut sums: BTreeMap<u32, (u64, u64)> = BTreeMap::new();
        let entities = self.read_store()?.entities(&format!("time/{book}/"))?;
        for (_, fields) in entities {
            for (k, v) in fields {
                let Some(section) = k.strip_prefix('s').and_then(|n| n.parse::<u32>().ok()) else { continue };
                let e = sums.entry(section).or_default();
                e.0 += v.get("read").and_then(Value::as_u64).unwrap_or(0);
                e.1 += v.get("listen").and_then(Value::as_u64).unwrap_or(0);
            }
        }
        Ok(sums
            .into_iter()
            .map(|(section, (r, l))| SectionTime { section, read_seconds: r.min(u32::MAX as u64) as u32, listen_seconds: l.min(u32::MAX as u64) as u32 })
            .collect())
    }
}

/// "2026-10-16".
fn is_day(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 10 && b[4] == b'-' && b[7] == b'-' && b.iter().enumerate().all(|(i, c)| i == 4 || i == 7 || c.is_ascii_digit())
}

impl YuyueCore {
    #[allow(clippy::too_many_arguments)]
    fn insert_mark(
        &self,
        book: String,
        section: u32,
        start: TextPoint,
        end: TextPoint,
        text: String,
        style: MarkStyle,
        note: Option<String>,
        heard: bool,
    ) -> Result<Mark> {
        self.book_dir(&book)?;
        let (start, end) = if end < start { (end, start) } else { (start, end) };
        if start == end || text.trim().is_empty() {
            return Err(CoreError::Invalid { detail: crate::i18n::tr("没有选中文字", "Nothing is selected") });
        }
        let id = new_id();
        let note = clean_note(note);
        let at = now_ms();
        let mut fields = vec![
            ("section", json!(section)),
            ("start", json!({ "s": start.sentence, "o": start.offset })),
            ("end", json!({ "s": end.sentence, "o": end.offset })),
            ("text", json!(text)),
            ("style", json!(style.name())),
            ("note", note.as_ref().map_or(Value::Null, |n| json!(n))),
            ("at", json!(at)),
        ];
        if heard {
            fields.push(("heard", json!(true)));
        }
        let manifest = self.manifest(&book).ok();
        let script = self.effective_script(&book).ok().flatten();
        let parent_pdf = self.pdf_reflow_parent_internal(&book);
        let index_book = parent_pdf.as_deref().unwrap_or(&book);
        let parent_manifest = parent_pdf.as_deref().and_then(|p| self.manifest_for_shelf(p).ok());
        let mark = Mark { id: id.clone(), section, start, end, text, style, note, at, heard };
        let mut store = lock(&self.store);
        let was_ready = store.mark_index_is_ready()?;
        let book_fields = if was_ready { store.fields(&format!("book/{index_book}"))? } else { BTreeMap::new() };
        let ent = format!("mark/{book}/{id}");
        let writes: Vec<(&str, &str, Value)> = fields.into_iter().map(|(f, v)| (ent.as_str(), f, v)).collect();
        store.set_many_then(&writes, |tx| {
            if was_ready && !book_fields.is_empty() && live(&book_fields) {
                let record = crate::tracking::is_record(&book_fields);
                let meta_manifest = if record {
                    None
                } else {
                    parent_manifest.as_deref().or(manifest.as_deref())
                };
                let (book_title, book_authors) = crate::mark_index::resolve_book_meta(&book_fields, meta_manifest);
                let chapter_title = if record {
                    None
                } else {
                    manifest
                        .as_deref()
                        .and_then(|m| crate::mark_index::chapter_title_for(m, section, start.sentence, script))
                };
                crate::mark_index::upsert_mark_row_in_tx(
                    tx,
                    index_book,
                    &book_title,
                    &book_authors,
                    chapter_title.as_deref(),
                    &mark,
                )?;
            }
            Ok(())
        })?;
        Ok(mark)
    }

    /// Resolves `(storage_book_id, mark_index_book_id)` for a mark ID. Allows Global Notes
    /// (keyed by parent PDF ID) to edit/delete/restore marks created inside a PDF's reflow book.
    fn resolve_mark_owner(&self, book: &str, id: &str) -> Result<(String, String)> {
        if let Some(parent) = self.pdf_reflow_parent_internal(book) {
            return Ok((book.to_string(), parent));
        }
        let store = self.read_store()?;
        if !store.fields(&format!("mark/{book}/{id}"))?.is_empty() {
            return Ok((book.to_string(), book.to_string()));
        }
        let reflow = crate::pdf_reflow::pdf_reflow_id(book);
        if !store.fields(&format!("mark/{reflow}/{id}"))?.is_empty() {
            return Ok((reflow, book.to_string()));
        }
        Ok((book.to_string(), book.to_string()))
    }

    fn set_deleted(&self, kind: &str, book: &str, id: &str, deleted: bool) -> Result<()> {
        self.book_dir(book)?;
        check_id(id)?;
        lock(&self.store).set(&format!("{kind}/{book}/{id}"), "deleted", json!(deleted))
    }

    fn validate_mark_refs(&self, refs: Vec<MarkRef>) -> Result<Vec<MarkRef>> {
        let mut seen = HashSet::with_capacity(refs.len());
        let mut unique = Vec::with_capacity(refs.len());
        for item in refs {
            self.book_dir(&item.book)?;
            check_id(&item.id)?;
            if seen.insert((item.book.clone(), item.id.clone())) {
                unique.push(item);
            }
        }
        Ok(unique)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-notes-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    #[test]
    fn limited_review_keeps_oldest_and_counts_later_reviews() {
        let dir = temp("limited-review");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = "a".repeat(32);
        {
            let mut store = lock(&core.store);
            // Entity order differs from age. Three marks share the oldest timestamp.
            for (id, at) in [9, 7, 1, 1, 1, 0, 3].into_iter().enumerate() {
                store.set_fields(&format!("mark/{book}/{id}"), &[
                    ("at", json!(at)), ("section", json!(0)),
                    ("start", json!({"s": 0, "o": 0})), ("end", json!({"s": 0, "o": 1})),
                ]).unwrap();
            }
            store.set(&format!("mark/{book}/5"), "end", Value::Null).unwrap();
            store.set(&format!("mark/{book}/6"), "reviewedAt", json!(10)).unwrap();
        }
        let deck = core.review_today(None, 10, 3).unwrap();
        assert_eq!(deck.done_today, 1);
        assert_eq!(deck.items.iter().map(|item| item.mark.id.as_str()).collect::<Vec<_>>(), ["2", "3"]);
        let empty = core.review_today(Some(book), 10, 0).unwrap();
        assert!(empty.items.is_empty());
        assert_eq!(empty.done_today, 1);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn marks_bookmarks_search_and_time() {
        let dir = temp("one");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let b = core.import_book(fixture("beiying.txt")).unwrap();
        let p = |s, o| TextPoint { sentence: s, offset: o };

        let late = core.add_mark(b.id.clone(), 0, p(5, 0), p(5, 4), "我买几个".into(), MarkStyle::Yellow, None).unwrap();
        let early = core.add_mark(b.id.clone(), 0, p(2, 6), p(1, 3), "父亲".into(), MarkStyle::Wave, Some("  ".into())).unwrap();
        assert_eq!((early.start, early.end, early.note.as_deref()), (p(1, 3), p(2, 6), None));
        assert!(core.add_mark(b.id.clone(), 0, p(1, 1), p(1, 1), "".into(), MarkStyle::Blue, None).is_err());
        core.set_mark_note(b.id.clone(), late.id.clone(), Some(" 难忘 ".into())).unwrap();
        core.set_mark_style(b.id.clone(), late.id.clone(), MarkStyle::Pink).unwrap();
        core.set_mark_range(b.id.clone(), late.id.clone(), p(5, 6), p(5, 0), " 我买几个橘子 ".into()).unwrap();
        assert!(core.set_mark_range(b.id.clone(), late.id.clone(), p(5, 2), p(5, 2), " ".into()).is_err());
        let marks = core.marks(b.id.clone()).unwrap();
        assert_eq!(marks.iter().map(|m| m.id.as_str()).collect::<Vec<_>>(), [early.id.as_str(), late.id.as_str()]);
        assert_eq!((marks[1].style, marks[1].note.as_deref()), (MarkStyle::Pink, Some("难忘")));
        assert_eq!((marks[1].start, marks[1].end, marks[1].text.as_str()), (p(5, 0), p(5, 6), "我买几个橘子"));
        // 双击耳机: a sentence already marked stays as it is; another is marked as heard.
        assert_eq!(core.mark_heard(b.id.clone(), 0, p(5, 0), p(5, 4), "我买几个".into(), MarkStyle::Yellow).unwrap().id, late.id);
        let heard = core.mark_heard(b.id.clone(), 0, p(7, 0), p(7, 5), "看见他的背影".into(), MarkStyle::Yellow).unwrap();
        assert!(heard.heard && !marks[0].heard);
        assert!(core.marks(b.id.clone()).unwrap().iter().any(|m| m.id == heard.id && m.heard));
        core.delete_mark(b.id.clone(), heard.id).unwrap();
        core.delete_mark(b.id.clone(), early.id.clone()).unwrap();
        assert_eq!(core.marks(b.id.clone()).unwrap().len(), 1);
        assert_eq!(core.mark_counts().unwrap().get(&b.id), Some(&1));
        core.restore_mark(b.id.clone(), early.id.clone()).unwrap();
        assert_eq!(core.marks(b.id.clone()).unwrap().len(), 2);
        assert_eq!(core.mark_counts().unwrap(), [(b.id.clone(), 2)].into());
        // A mark `marks()` can't read (say, a point gone null in sync) isn't counted either.
        let entity = format!("mark/{}/{}", b.id, early.id);
        let start = lock(&core.store).get(&entity, "start").unwrap().unwrap();
        lock(&core.store).set(&entity, "start", Value::Null).unwrap();
        assert_eq!(core.marks(b.id.clone()).unwrap().len(), 1);
        assert_eq!(core.mark_counts().unwrap(), [(b.id.clone(), 1)].into());
        lock(&core.store).set(&entity, "start", start).unwrap();
        assert_eq!(core.mark_counts().unwrap(), [(b.id.clone(), 2)].into());

        let deck = core.review_today(None, 0, 5).unwrap();
        assert_eq!((deck.items.len(), deck.done_today), (2, 0));
        core.set_mark_review(b.id.clone(), deck.items[0].mark.id.clone(), false).unwrap();
        let deck = core.review_today(Some(b.id.clone()), 0, 5).unwrap();
        assert_eq!((deck.items.len(), deck.done_today), (1, 1));
        core.set_mark_review(b.id.clone(), deck.items[0].mark.id.clone(), true).unwrap();
        // Tomorrow: the dropped one stays away, the kept one waits a week.
        assert!(core.review_today(None, now_ms() + 1, 5).unwrap().items.is_empty());
        assert_eq!(core.marks(b.id.clone()).unwrap().len(), 2);

        let mark = core.add_bookmark(b.id.clone(), 0, 0).unwrap();
        assert!(!mark.text.is_empty());
        assert_eq!(core.bookmarks(b.id.clone()).unwrap().len(), 1);
        core.delete_bookmark(b.id.clone(), mark.id).unwrap();
        assert!(core.bookmarks(b.id.clone()).unwrap().is_empty());

        let hits = core.search_book(b.id.clone(), "父亲".into()).unwrap();
        assert!(hits.len() > 3);
        assert!(hits.iter().all(|h| h.matched == "父亲"));
        assert!(core.search_book(b.id.clone(), " ".into()).unwrap().is_empty());

        core.add_time(b.id.clone(), 0, 60, 0, "2026-10-15".into()).unwrap();
        core.add_time(b.id.clone(), 0, 30, 90, "2026-10-16".into()).unwrap();
        assert_eq!(core.section_times(b.id.clone()).unwrap(), [SectionTime { section: 0, read_seconds: 90, listen_seconds: 90 }]);
        assert!(core.add_time(b.id.clone(), 0, 1, 0, "16 Oct".into()).is_err());
        let days = core.day_times("2026-10-16".into(), "2026-10-31".into()).unwrap();
        assert_eq!(days, [DayTime { day: "2026-10-16".into(), book: b.id.clone(), read_seconds: 30, listen_seconds: 90 }]);
        assert_eq!(core.day_times("2026-10-01".into(), "2026-10-31".into()).unwrap().len(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn note_newlines_normalize_cr_and_crlf() {
        let dir = temp("newlines");
        let core = YuyueCore::open(dir.clone(), "Win".into(), "windows".into()).unwrap();
        let b = core.import_book(fixture("beiying.txt")).unwrap();
        let p = |s, o| TextPoint { sentence: s, offset: o };

        // WinUI 3 multiline TextBox returns bare CR (`\r`), and Windows paste may contain `\r\n`.
        let m = core
            .add_mark(
                b.id.clone(),
                0,
                p(1, 0),
                p(1, 2),
                "父亲".into(),
                MarkStyle::Yellow,
                Some("第一行\r第二行\r\n\r\n第三行".into()),
            )
            .unwrap();
        assert_eq!(m.note.as_deref(), Some("第一行\n第二行\n\n第三行"));

        // Legacy notes already persisted in SQLite with bare `\r` are also healed on read.
        lock(&core.store)
            .set(&format!("mark/{}/{}", b.id, m.id), "note", json!("# 标题\r\r- 列表1\r- 列表2"))
            .unwrap();
        let loaded = core.marks(b.id.clone()).unwrap();
        assert_eq!(loaded[0].note.as_deref(), Some("# 标题\n\n- 列表1\n- 列表2"));

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
