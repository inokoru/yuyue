//! Strictly scoped retrieval and browsing over the reader's highlights and written thoughts
//! ("划线与想法") for Book Companion.
//!
//! Security & spoiler-fence invariant:
//! Every mark surfaced by this module MUST have its clamped `TextSpan` strictly covered by
//! `authorized: BTreeMap<u32, Vec<TextSpan>>`. Highlight quotes are re-sliced from the live
//! `BookTextSnapshot` inside `authorized` so no character outside authorized spans can ever leak,
//! and unauthorized marks are neither matched nor counted.

use std::collections::{BTreeMap, HashSet};

use crate::api::Position;
use crate::companion::coverage::{BookTextSnapshot, safe_section_label};
use crate::companion::search::query_tokens;
use crate::companion::span::{
    TextSpan, clamp_span, intersect_span, slice_span, span_covered_by_map,
};
use crate::notes::Mark;

/// Default page size returned by `search_notes`.
pub(crate) const DEFAULT_NOTES_PAGE_SIZE: usize = 8;
/// Soft cap on a single note's thought text inside a tool payload.
pub(crate) const MAX_THOUGHT_CHARS_PER_HIT: usize = 480;
/// Soft cap on a single note's highlight quote inside a tool payload.
pub(crate) const MAX_QUOTE_CHARS_PER_HIT: usize = 240;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum NotesSort {
    Relevance,
    Recent,
    ReadingOrder,
}

impl NotesSort {
    pub(crate) fn from_arg(raw: Option<&str>) -> Self {
        match raw {
            Some("recent") => NotesSort::Recent,
            Some("reading_order") => NotesSort::ReadingOrder,
            _ => NotesSort::Relevance,
        }
    }
}

/// One highlight (and optional written thought) verified to lie strictly inside `authorized`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct AuthorizedNote {
    pub mark_id: String,
    pub section: u32,
    pub section_label: String,
    pub span: TextSpan,
    /// Highlighted book text strictly sliced from `text` inside `authorized`.
    pub quote: String,
    /// Trimmed reader thought/annotation (`None` when the highlight carries no thought).
    pub thought: Option<String>,
    /// Epoch milliseconds when the mark was last written/updated.
    pub at: i64,
    /// True if marked while listening (double-tap headphones).
    pub heard: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct NoteSearchHit {
    pub note: AuthorizedNote,
    pub score: i32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct NoteSearchPage {
    pub hits: Vec<NoteSearchHit>,
    pub total_matched: usize,
    pub next_offset: Option<usize>,
    pub total_authorized_marks: usize,
    pub total_authorized_thoughts: usize,
}

/// Returns the clamped `TextSpan` of `mark` iff it is non-empty and strictly inside `authorized`.
pub(crate) fn authorized_mark_span(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    mark: &Mark,
) -> Option<TextSpan> {
    let sents = text.sentences.get(mark.section as usize)?;
    let raw = TextSpan::new(mark.section, mark.start, mark.end);
    let clamped = clamp_span(mark.section, raw, sents)?;
    if span_covered_by_map(authorized, &clamped) {
        Some(clamped)
    } else {
        None
    }
}

/// Returns the trimmed non-empty thought text of a mark, if any.
pub(crate) fn trimmed_thought(mark: &Mark) -> Option<&str> {
    mark.note.as_deref().map(str::trim).filter(|s| !s.is_empty())
}

/// Collects all reader marks strictly covered by `authorized`, re-slicing quotes from `text`.
pub(crate) fn collect_authorized_notes(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    marks: &[Mark],
    ui_lang: &str,
) -> Vec<AuthorizedNote> {
    if !text.has_readable_text || authorized.is_empty() || marks.is_empty() {
        return Vec::new();
    }
    let mut out = Vec::new();
    for mark in marks {
        let Some(span) = authorized_mark_span(text, authorized, mark) else {
            continue;
        };
        let Some(sents) = text.sentences.get(span.section as usize) else {
            continue;
        };
        let quote = slice_span(sents, &span);
        if quote.trim().is_empty() {
            continue;
        }
        let spans_for_sec = authorized.get(&span.section).map(Vec::as_slice).unwrap_or(&[]);
        let section_label = safe_section_label(text, span.section, spans_for_sec, is_whole, ui_lang);
        out.push(AuthorizedNote {
            mark_id: mark.id.clone(),
            section: span.section,
            section_label,
            span,
            quote,
            thought: trimmed_thought(mark).map(str::to_string),
            at: mark.at,
            heard: mark.heard,
        });
    }
    out
}

/// Finds authorized thoughts directly linked to the reader's tapped highlight (`anchor_mark_id`)
/// or overlapping `selection_span`, prioritized by exact mark ID then recency (capped at 3).
pub(crate) fn find_anchor_thoughts(
    notes: &[AuthorizedNote],
    anchor_mark_id: Option<&str>,
    selection_span: Option<TextSpan>,
) -> Vec<AuthorizedNote> {
    let mut out: Vec<AuthorizedNote> = Vec::new();
    let mut seen: HashSet<&str> = HashSet::new();

    if let Some(target_id) = anchor_mark_id.map(str::trim).filter(|s| !s.is_empty()) {
        if let Some(found) = notes.iter().find(|n| n.mark_id == target_id && n.thought.is_some()) {
            if seen.insert(found.mark_id.as_str()) {
                out.push(found.clone());
            }
        }
    }

    if let Some(sel) = selection_span {
        let mut overlapping: Vec<&AuthorizedNote> = notes
            .iter()
            .filter(|n| {
                n.thought.is_some()
                    && !seen.contains(n.mark_id.as_str())
                    && intersect_span(&n.span, &sel).is_some()
            })
            .collect();
        overlapping.sort_by(|a, b| {
            b.at.cmp(&a.at)
                .then_with(|| a.span.start.cmp(&b.span.start))
                .then_with(|| a.mark_id.cmp(&b.mark_id))
        });
        for n in overlapping {
            if out.len() >= 3 {
                break;
            }
            if seen.insert(n.mark_id.as_str()) {
                out.push(n.clone());
            }
        }
    }

    out
}

fn note_proximity_bonus(section: u32, sentence: u32, anchor: Option<Position>) -> i32 {
    let Some(a) = anchor else { return 0 };
    if section == a.section {
        let dist = sentence.abs_diff(a.sentence).min(45) as i32;
        15 - (dist / 3)
    } else {
        0
    }
}

fn score_note_against_query(note: &AuthorizedNote, query: &str) -> i32 {
    let q_trim = query.trim();
    if q_trim.is_empty() {
        return 0;
    }
    let q_lc = q_trim.to_lowercase();
    let thought_lc = note.thought.as_deref().unwrap_or("").to_lowercase();
    let quote_lc = note.quote.to_lowercase();
    let label_lc = note.section_label.to_lowercase();

    let mut score = 0i32;

    if !thought_lc.is_empty() && thought_lc.contains(&q_lc) {
        score += 120;
    }
    if quote_lc.contains(&q_lc) {
        score += 85;
    }
    if label_lc.contains(&q_lc) {
        score += 40;
    }

    // Check whitespace-separated co-occurrence terms (AND bonus).
    let raw_terms: Vec<String> = q_lc
        .split_whitespace()
        .filter(|t| !t.is_empty())
        .map(str::to_string)
        .collect();
    if raw_terms.len() >= 2 {
        let combined_matched = raw_terms.iter().all(|t| {
            thought_lc.contains(t.as_str())
                || quote_lc.contains(t.as_str())
                || label_lc.contains(t.as_str())
        });
        if combined_matched {
            score += 45;
        }
    }

    // Token-level recall (supports CJK phrases & multi-word queries).
    let tokens = query_tokens(q_trim);
    let mut token_hits = 0i32;
    for tok in &tokens {
        if !thought_lc.is_empty() && thought_lc.contains(tok.as_str()) {
            score += 32;
            token_hits += 1;
        } else if quote_lc.contains(tok.as_str()) {
            score += 22;
            token_hits += 1;
        } else if label_lc.contains(tok.as_str()) {
            score += 10;
            token_hits += 1;
        }
    }

    // Require at least one real lexical match.
    if score == 0 || (token_hits == 0 && !thought_lc.contains(&q_lc) && !quote_lc.contains(&q_lc) && !label_lc.contains(&q_lc)) {
        return 0;
    }
    score
}

/// Searches or browses strictly within `notes` (which must already be filtered by `authorized`).
#[allow(clippy::too_many_arguments)]
pub(crate) fn search_authorized_notes(
    notes: &[AuthorizedNote],
    queries: &[String],
    section_limit: Option<u32>,
    only_with_thoughts: bool,
    sort: NotesSort,
    anchor: Option<Position>,
    offset: usize,
    limit: usize,
) -> NoteSearchPage {
    let total_authorized_marks = notes.len();
    let total_authorized_thoughts = notes.iter().filter(|n| n.thought.is_some()).count();

    let clean_queries: Vec<String> = queries
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect();

    let mut matched: Vec<NoteSearchHit> = Vec::new();
    for note in notes {
        if let Some(sec) = section_limit {
            if note.section != sec {
                continue;
            }
        }
        if only_with_thoughts && note.thought.is_none() {
            continue;
        }

        if clean_queries.is_empty() {
            let bonus = note_proximity_bonus(note.section, note.span.start.sentence, anchor);
            matched.push(NoteSearchHit {
                note: note.clone(),
                score: bonus + if note.thought.is_some() { 10 } else { 0 },
            });
        } else {
            let mut best = 0i32;
            let mut matched_aliases = 0i32;
            for q in &clean_queries {
                let s = score_note_against_query(note, q);
                if s > 0 {
                    matched_aliases += 1;
                    if s > best {
                        best = s;
                    }
                }
            }
            if best > 0 {
                let multi_bonus = (matched_aliases - 1).max(0) * 10;
                let prox = note_proximity_bonus(note.section, note.span.start.sentence, anchor);
                let thought_bonus = if !only_with_thoughts && note.thought.is_some() { 10 } else { 0 };
                matched.push(NoteSearchHit {
                    note: note.clone(),
                    score: best + multi_bonus + prox + thought_bonus,
                });
            }
        }
    }

    let effective_sort = if clean_queries.is_empty() && sort == NotesSort::Relevance {
        if section_limit.is_some() {
            NotesSort::ReadingOrder
        } else {
            NotesSort::Recent
        }
    } else {
        sort
    };

    match effective_sort {
        NotesSort::Relevance => {
            matched.sort_by(|a, b| {
                b.score
                    .cmp(&a.score)
                    .then_with(|| b.note.at.cmp(&a.note.at))
                    .then_with(|| a.note.section.cmp(&b.note.section))
                    .then_with(|| a.note.span.start.cmp(&b.note.span.start))
                    .then_with(|| a.note.mark_id.cmp(&b.note.mark_id))
            });
        }
        NotesSort::Recent => {
            matched.sort_by(|a, b| {
                b.note
                    .at
                    .cmp(&a.note.at)
                    .then_with(|| b.score.cmp(&a.score))
                    .then_with(|| a.note.section.cmp(&b.note.section))
                    .then_with(|| a.note.span.start.cmp(&b.note.span.start))
                    .then_with(|| a.note.mark_id.cmp(&b.note.mark_id))
            });
        }
        NotesSort::ReadingOrder => {
            matched.sort_by(|a, b| {
                a.note
                    .section
                    .cmp(&b.note.section)
                    .then_with(|| a.note.span.start.cmp(&b.note.span.start))
                    .then_with(|| a.note.span.end.cmp(&b.note.span.end))
                    .then_with(|| a.note.at.cmp(&b.note.at))
                    .then_with(|| a.note.mark_id.cmp(&b.note.mark_id))
            });
        }
    }

    let total_matched = matched.len();
    let page_limit = limit.max(1);
    let page_hits: Vec<NoteSearchHit> = matched.into_iter().skip(offset).take(page_limit).collect();
    let next_offset = if offset + page_hits.len() < total_matched {
        Some(offset + page_hits.len())
    } else {
        None
    };

    NoteSearchPage {
        hits: page_hits,
        total_matched,
        next_offset,
        total_authorized_marks,
        total_authorized_thoughts,
    }
}

/// Truncates `text` cleanly at a char boundary with `"…"` if it exceeds `max_chars`.
/// Returns `(truncated_string, was_truncated)`.
pub(crate) fn truncate_note_text(text: &str, max_chars: usize) -> (String, bool) {
    let trimmed = text.trim();
    if max_chars == 0 {
        return (String::new(), !trimmed.is_empty());
    }
    let count = trimmed.chars().count();
    if count <= max_chars {
        return (trimmed.to_string(), false);
    }
    let keep = max_chars.saturating_sub(1);
    let mut out: String = trimmed.chars().take(keep).collect();
    out.push('…');
    (out, true)
}

/// Formats epoch milliseconds as UTC `YYYY-MM-DD` for compact chronological context.
pub(crate) fn format_note_date(ms: i64) -> Option<String> {
    if ms <= 0 {
        return None;
    }
    let secs = ms / 1000;
    let days = secs.div_euclid(86_400);
    // Howard Hinnant's civil_from_days algorithm (days since 1970-01-01).
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let y = (yoe as i64) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = if m <= 2 { y + 1 } else { y };
    Some(format!("{year:04}-{m:02}-{d:02}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notes::TextPoint;

    #[test]
    fn formats_epoch_dates_accurately() {
        assert_eq!(format_note_date(0), None);
        assert_eq!(format_note_date(1_704_067_200_000), Some("2024-01-01".into()));
        assert_eq!(format_note_date(1_709_164_800_000), Some("2024-02-29".into()));
    }

    #[test]
    fn truncates_cjk_text_without_splitting_chars() {
        let (s, trunc) = truncate_note_text("一二三四五六", 4);
        assert!(trunc);
        assert_eq!(s, "一二三…");
        let (s2, trunc2) = truncate_note_text("一二三", 4);
        assert!(!trunc2);
        assert_eq!(s2, "一二三");
    }

    #[test]
    fn scores_thought_matches_higher_than_quote_only_matches() {
        let mk = |id: &str, quote: &str, thought: Option<&str>, at: i64| AuthorizedNote {
            mark_id: id.into(),
            section: 0,
            section_label: "第一章".into(),
            span: TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 4 }),
            quote: quote.into(),
            thought: thought.map(str::to_string),
            at,
            heard: false,
        };
        let notes = vec![
            mk("m1", "铜钥匙在桌上。", Some("感觉是伏笔"), 1000),
            mk("m2", "他抬头看雨。", Some("这把铜钥匙到底是谁留下的？"), 900),
        ];
        let page = search_authorized_notes(
            &notes,
            &["铜钥匙".into()],
            None,
            true,
            NotesSort::Relevance,
            None,
            0,
            8,
        );
        assert_eq!(page.hits.len(), 2);
        assert_eq!(page.hits[0].note.mark_id, "m2");
        assert_eq!(page.hits[1].note.mark_id, "m1");
    }
}
