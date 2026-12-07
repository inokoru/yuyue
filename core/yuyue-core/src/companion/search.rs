//! Strictly scoped in-book search and contiguous passage reading.
//!
//! Security & spoiler-fence invariant:
//! Every single character returned by `search_authorized` or `read_authorized_passage` is
//! extracted exclusively from the frozen `authorized: BTreeMap<u32, Vec<TextSpan>>` map.
//! Nothing outside those spans can ever be matched, counted, previewed, or read.

use std::collections::{BTreeMap, BTreeSet, HashSet};

use crate::api::Position;
use crate::companion::coverage::{BookTextSnapshot, safe_section_label};
use crate::companion::index::{TermIndex, candidate_sections_in_authorized};
use crate::companion::span::{TextSpan, clamp_span, slice_span_with_points, span_contains_point};
use crate::companion::structure::{authorized_subheading_for, format_span_markdown};
use crate::notes::TextPoint;

/// Maximum hits returned by `search_book`.
pub const MAX_SEARCH_HITS: usize = 5;
const PREVIEW_RADIUS_CHARS: usize = 45;

/// A single scoped search hit inside an authorized span.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ScopedSearchHit {
    pub section: u32,
    pub section_label: String,
    pub subheading: Option<String>,
    pub span: TextSpan,
    pub preview: String,
    pub score: i32,
}

/// Authorized hit distribution for one section (never counts hits outside authorized spans).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SectionHitCount {
    pub section: u32,
    pub section_label: String,
    pub count: u32,
}

/// Complete scoped search result: ranked top hits + authorized per-section distribution.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ScopedSearchSummary {
    pub hits: Vec<ScopedSearchHit>,
    pub by_section: Vec<SectionHitCount>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReadDirection {
    Around,
    Forward,
    Backward,
}

/// Output of reading a contiguous slice from a single authorized span.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PassageSlice {
    pub section: u32,
    pub section_label: String,
    pub span: TextSpan,
    pub text: String,
    pub char_count: u32,
    pub truncated_by_hole: bool,
    pub truncated_by_budget: bool,
    pub next_point: Option<TextPoint>,
    pub prev_point: Option<TextPoint>,
}

/// Lowercases `text` while tracking for every byte offset in the normalized string the
/// corresponding char index in `orig_chars`.
fn normalize_with_map(text: &str) -> (String, Vec<usize>) {
    let mut norm = String::with_capacity(text.len());
    let mut byte_to_char: Vec<usize> = Vec::with_capacity(text.len() + 1);
    for (ci, ch) in text.chars().enumerate() {
        for lc in ch.to_lowercase() {
            let start_len = norm.len();
            norm.push(lc);
            while byte_to_char.len() < norm.len() {
                byte_to_char.push(ci);
            }
            debug_assert!(norm.len() > start_len);
        }
    }
    byte_to_char.push(text.chars().count());
    (norm, byte_to_char)
}

/// Splits a query into distinct normalized tokens for fallback multi-term matching.
/// Supports CJK short words (2+ chars) and Latin/numeric words.
pub(crate) fn query_tokens(query: &str) -> Vec<String> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let mut seen = HashSet::new();
    let mut tokens = Vec::new();

    let mut cur = String::new();
    let flush = |buf: &mut String, seen: &mut HashSet<String>, out: &mut Vec<String>| {
        if buf.is_empty() {
            return;
        }
        let s: String = buf.chars().flat_map(char::to_lowercase).collect();
        buf.clear();
        if s.chars().count() >= 2 && seen.insert(s.clone()) {
            out.push(s);
        }
    };

    for ch in trimmed.chars() {
        if ch.is_alphanumeric() || is_cjk(ch) {
            cur.push(ch);
        } else {
            flush(&mut cur, &mut seen, &mut tokens);
        }
    }
    flush(&mut cur, &mut seen, &mut tokens);

    // If a single long CJK phrase produced 1 token (> 4 chars), also add overlapping 2-char
    // sub-tokens so multi-word CJK queries ("老钟 铜钥匙" or "姐姐交给我的铜钥匙") still match.
    let extra: Vec<String> = tokens
        .iter()
        .filter(|t| t.chars().all(is_cjk) && t.chars().count() >= 4)
        .flat_map(|t| {
            let cs: Vec<char> = t.chars().collect();
            (0..cs.len().saturating_sub(1)).map(move |i| format!("{}{}", cs[i], cs[i + 1]))
        })
        .collect();
    for e in extra {
        if seen.insert(e.clone()) {
            tokens.push(e);
        }
    }

    // If the entire query is a single CJK char or 1-char token, keep it so single-char searches work.
    if tokens.is_empty() {
        let lone: String = trimmed.chars().filter(|c| !c.is_whitespace()).flat_map(char::to_lowercase).collect();
        if !lone.is_empty() {
            tokens.push(lone);
        }
    }
    tokens
}

use crate::text::is_cjk;

fn proximity_bonus(section: u32, sentence: u32, anchor: Option<Position>) -> i32 {
    let Some(a) = anchor else { return 0 };
    if section == a.section {
        let dist = sentence.abs_diff(a.sentence).min(60) as i32;
        60 - dist
    } else {
        let sec_dist = section.abs_diff(a.section).min(20) as i32;
        -(sec_dist * 4)
    }
}

/// Searches strictly inside `authorized` spans (optionally limited to `section_limit`).
/// Ranks exact phrase matches first, then multi-keyword matches, breaking ties by proximity to
/// `anchor`, deduplicating before truncating to `MAX_SEARCH_HITS`.
pub(crate) fn search_authorized(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    query: &str,
    section_limit: Option<u32>,
    anchor: Option<Position>,
    ui_lang: &str,
) -> Vec<ScopedSearchHit> {
    search_authorized_indexed(text, authorized, is_whole, query, &[], None, section_limit, anchor, ui_lang)
}

/// Indexed scoped search supporting optional per-revision `TermIndex` pruning and optional
/// authorized-entry alias expansion. Every returned hit is STILL verified strictly inside
/// `slice_span_with_points(sents, sp)` so no character outside `authorized` can ever leak.
pub(crate) fn search_authorized_indexed(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    query: &str,
    alias_queries: &[String],
    term_index: Option<&TermIndex>,
    section_limit: Option<u32>,
    anchor: Option<Position>,
    ui_lang: &str,
) -> Vec<ScopedSearchHit> {
    search_authorized_detailed(
        text,
        authorized,
        is_whole,
        query,
        alias_queries,
        term_index,
        section_limit,
        anchor,
        ui_lang,
    )
    .hits
}

/// Detailed indexed scoped search returning top ranked hits (with authorized subheading context)
/// plus authorized per-section hit distribution counts.
pub(crate) fn search_authorized_detailed(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    query: &str,
    alias_queries: &[String],
    term_index: Option<&TermIndex>,
    section_limit: Option<u32>,
    anchor: Option<Position>,
    ui_lang: &str,
) -> ScopedSearchSummary {
    let q_clean = query.trim();
    if q_clean.is_empty() && alias_queries.iter().all(|a| a.trim().is_empty()) {
        return ScopedSearchSummary { hits: Vec::new(), by_section: Vec::new() };
    }
    let mut all_queries: Vec<String> = Vec::new();
    if !q_clean.is_empty() {
        all_queries.push(q_clean.to_string());
    }
    for a in alias_queries {
        let t = a.trim();
        if !t.is_empty() && !all_queries.iter().any(|x| x.eq_ignore_ascii_case(t)) {
            all_queries.push(t.to_string());
        }
    }

    let pruned_sections: Option<BTreeSet<u32>> = term_index
        .and_then(|idx| candidate_sections_in_authorized(idx, authorized, &all_queries));

    let q_norms: Vec<String> = all_queries
        .iter()
        .map(|q| q.chars().flat_map(char::to_lowercase).collect())
        .collect();
    let mut tokens = query_tokens(q_clean);
    for a in alias_queries {
        for t in query_tokens(a) {
            if !tokens.contains(&t) {
                tokens.push(t);
            }
        }
    }

    let mut candidates: Vec<ScopedSearchHit> = Vec::new();

    for (&sec, spans) in authorized {
        if let Some(limit) = section_limit {
            if sec != limit {
                continue;
            }
        }
        if let Some(ref allowed_secs) = pruned_sections {
            if !allowed_secs.contains(&sec) {
                continue;
            }
        }
        let Some(sents) = text.sentences.get(sec as usize) else { continue };
        let section_label = safe_section_label(text, sec, spans, is_whole, ui_lang);

        for sp in spans {
            let (slice_text, points) = slice_span_with_points(sents, sp);
            if slice_text.is_empty() || points.len() < 2 {
                continue;
            }
            let orig_chars: Vec<char> = slice_text.chars().collect();
            let (norm, byte_to_char) = normalize_with_map(&slice_text);

            // 1. Exact phrase matches (primary query + authorized aliases) inside this contiguous authorized span.
            let mut exact_found = false;
            for (qi, q_norm) in q_norms.iter().enumerate() {
                if q_norm.is_empty() {
                    continue;
                }
                let base_score = if qi == 0 { 1000 } else { 850 };
                let mut search_from = 0usize;
                while let Some(rel) = norm[search_from..].find(q_norm.as_str()) {
                    let b0 = search_from + rel;
                    let b1 = b0 + q_norm.len();
                    let c0 = byte_to_char[b0];
                    let c1 = byte_to_char[b1.min(byte_to_char.len() - 1)].max(c0 + 1).min(orig_chars.len());
                    let raw_span = TextSpan {
                        section: sec,
                        start: points[c0],
                        end: points[c1],
                    };
                    let Some(hit_span) = clamp_span(sec, raw_span, sents) else {
                        search_from = b1.max(search_from + 1);
                        if search_from >= norm.len() {
                            break;
                        }
                        continue;
                    };
                    let preview = build_preview(&orig_chars, c0, c1);
                    let score = base_score + proximity_bonus(sec, hit_span.start.sentence, anchor);
                    candidates.push(ScopedSearchHit {
                        section: sec,
                        section_label: section_label.clone(),
                        subheading: None,
                        span: hit_span,
                        preview,
                        score,
                    });
                    exact_found = true;
                    search_from = b1.max(search_from + 1);
                    if search_from >= norm.len() {
                        break;
                    }
                }
            }

            // 2. Multi-keyword fallback when no exact phrase matched in this span.
            if !exact_found && !tokens.is_empty() {
                let mut token_hits: Vec<(usize, usize, usize)> = Vec::new(); // (c0, c1, token_idx)
                for (ti, tok) in tokens.iter().enumerate() {
                    let mut pos = 0usize;
                    let mut per_tok = 0usize;
                    while let Some(rel) = norm[pos..].find(tok.as_str()) {
                        let b0 = pos + rel;
                        let b1 = b0 + tok.len();
                        let c0 = byte_to_char[b0];
                        let c1 = byte_to_char[b1.min(byte_to_char.len() - 1)].max(c0 + 1).min(orig_chars.len());
                        token_hits.push((c0, c1, ti));
                        pos = b1.max(pos + 1);
                        per_tok += 1;
                        if per_tok >= 4 || pos >= norm.len() {
                            break;
                        }
                    }
                }
                token_hits.sort_by_key(|h| h.0);

                // Cluster nearby token hits (within 120 chars) inside the SAME authorized span.
                let mut i = 0;
                while i < token_hits.len() {
                    let (start_c, mut end_c, first_ti) = token_hits[i];
                    let mut distinct = HashSet::new();
                    distinct.insert(first_ti);
                    let mut j = i + 1;
                    while j < token_hits.len() && token_hits[j].0.saturating_sub(start_c) <= 120 {
                        distinct.insert(token_hits[j].2);
                        end_c = end_c.max(token_hits[j].1);
                        j += 1;
                    }
                    let matched = distinct.len() as i32;
                    let raw_span = TextSpan {
                        section: sec,
                        start: points[start_c],
                        end: points[end_c.min(orig_chars.len())],
                    };
                    let Some(hit_span) = clamp_span(sec, raw_span, sents) else {
                        i = j;
                        continue;
                    };
                    let score = matched * 200 + proximity_bonus(sec, hit_span.start.sentence, anchor);
                    let preview = build_preview(&orig_chars, start_c, end_c);
                    candidates.push(ScopedSearchHit {
                        section: sec,
                        section_label: section_label.clone(),
                        subheading: None,
                        span: hit_span,
                        preview,
                        score,
                    });
                    i = j;
                }
            }
        }
    }

    // Rank BEFORE deduplicating and truncating.
    candidates.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| a.section.cmp(&b.section))
            .then_with(|| a.span.start.cmp(&b.span.start))
    });

    // Deduplicate all authorized hits in O(H) via (section, sentence) buckets so per-section
    // counts reflect exact authorized occurrences without O(H^2) scanning.
    let mut all_deduped: Vec<ScopedSearchHit> = Vec::with_capacity(candidates.len());
    let mut buckets: std::collections::HashMap<(u32, u32), Vec<usize>> = std::collections::HashMap::new();
    for hit in candidates {
        let sec = hit.section;
        let sent = hit.span.start.sentence;
        let mut too_close = false;
        for near_sent in sent.saturating_sub(1)..=sent.saturating_add(1) {
            if let Some(idxs) = buckets.get(&(sec, near_sent)) {
                if idxs.iter().any(|&idx| all_deduped[idx].preview == hit.preview) {
                    too_close = true;
                    break;
                }
            }
        }
        if !too_close {
            let idx = all_deduped.len();
            all_deduped.push(hit);
            buckets.entry((sec, sent)).or_default().push(idx);
        }
    }

    // Aggregate strictly authorized per-section distribution counts.
    let mut sec_counts: BTreeMap<u32, (String, u32)> = BTreeMap::new();
    for h in &all_deduped {
        let entry = sec_counts
            .entry(h.section)
            .or_insert_with(|| (h.section_label.clone(), 0));
        entry.1 = entry.1.saturating_add(1);
    }
    let by_section: Vec<SectionHitCount> = sec_counts
        .into_iter()
        .map(|(section, (section_label, count))| SectionHitCount {
            section,
            section_label,
            count,
        })
        .collect();

    // Diversify top hits across sections when searching book-wide (prevents a single high-frequency
    // chapter from drowning out matches in other chapters), while keeping the highest-scored hit first.
    let mut hits: Vec<ScopedSearchHit> = if section_limit.is_none() && by_section.len() > 1 {
        select_diverse_top_hits(all_deduped, MAX_SEARCH_HITS)
    } else {
        all_deduped.into_iter().take(MAX_SEARCH_HITS).collect()
    };
    for hit in &mut hits {
        if let Some(spans) = authorized.get(&hit.section) {
            hit.subheading = authorized_subheading_for(
                text,
                hit.section,
                spans,
                &hit.section_label,
                hit.span.start.sentence,
            );
        }
    }

    ScopedSearchSummary { hits, by_section }
}

/// Round-robin selects up to `limit` hits across distinct sections ordered by each section's best
/// hit score, then re-sorts by `(score desc, section asc, start asc)` so `hits[0]` is always the
/// overall highest-scoring match.
fn select_diverse_top_hits(all_deduped: Vec<ScopedSearchHit>, limit: usize) -> Vec<ScopedSearchHit> {
    use std::collections::{HashMap, VecDeque};

    let mut groups: Vec<(u32, VecDeque<ScopedSearchHit>)> = Vec::new();
    let mut sec_to_group: HashMap<u32, usize> = HashMap::new();
    for hit in all_deduped {
        if let Some(&gi) = sec_to_group.get(&hit.section) {
            let q = &mut groups[gi].1;
            if q.len() < limit {
                q.push_back(hit);
            }
        } else {
            let sec = hit.section;
            let mut q = VecDeque::with_capacity(limit);
            q.push_back(hit);
            sec_to_group.insert(sec, groups.len());
            groups.push((sec, q));
        }
    }

    let mut selected: Vec<ScopedSearchHit> = Vec::with_capacity(limit);
    while selected.len() < limit {
        let mut progressed = false;
        for (_, q) in &mut groups {
            if selected.len() >= limit {
                break;
            }
            if let Some(hit) = q.pop_front() {
                selected.push(hit);
                progressed = true;
            }
        }
        if !progressed {
            break;
        }
    }

    selected.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| a.section.cmp(&b.section))
            .then_with(|| a.span.start.cmp(&b.span.start))
    });
    selected
}

fn build_preview(orig_chars: &[char], c0: usize, c1: usize) -> String {
    let lo = c0.saturating_sub(PREVIEW_RADIUS_CHARS);
    let hi = (c1 + PREVIEW_RADIUS_CHARS).min(orig_chars.len());
    let mut out = String::new();
    if lo > 0 {
        out.push('…');
    }
    for &ch in &orig_chars[lo..hi] {
        out.push(ch);
    }
    if hi < orig_chars.len() {
        out.push('…');
    }
    out
}

/// Reads a contiguous passage strictly within the SINGLE authorized `TextSpan` containing
/// `focus` in `section`. Immediately truncates at any reading hole (span boundary) and never
/// crosses into another span over a hole.
pub(crate) fn read_authorized_passage(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    section: u32,
    focus: TextPoint,
    direction: ReadDirection,
    max_chars: usize,
    ui_lang: &str,
) -> Option<PassageSlice> {
    if max_chars == 0 {
        return None;
    }
    let spans = authorized.get(&section)?;
    let sents = text.sentences.get(section as usize)?;

    // Find the authorized span containing `focus` (or matching its end for backward reads).
    let span = spans.iter().find(|sp| {
        span_contains_point(sp, focus)
            || (direction == ReadDirection::Backward && focus == sp.end)
    })?;

    let (full_text, points) = slice_span_with_points(sents, span);
    if full_text.is_empty() || points.len() < 2 {
        return None;
    }
    let chars: Vec<char> = full_text.chars().collect();
    let total_chars = chars.len();

    // Locate `focus` inside `points`.
    let focus_ci = match points.binary_search(&focus) {
        Ok(idx) => idx.min(total_chars),
        Err(idx) => idx.saturating_sub(1).min(total_chars),
    };

    let (lo, hi) = match direction {
        ReadDirection::Forward => {
            let mut start = focus_ci.min(total_chars);
            // Skip a synthetic inter-sentence ASCII space sitting right at `focus_ci` so a small
            // `max_chars` (e.g. 1) never slices an empty gap between two sentences.
            if start < total_chars
                && chars[start] == ' '
                && points[start].sentence < points[start + 1].sentence
                && points[start + 1].offset == 0
            {
                start += 1;
            }
            let end = (start + max_chars).min(total_chars);
            (start, end)
        }
        ReadDirection::Backward => {
            let mut end = focus_ci.min(total_chars);
            if end > 0
                && chars[end - 1] == ' '
                && points[end - 1].sentence < points[end].sentence
                && points[end].offset == 0
            {
                end -= 1;
            }
            let start = end.saturating_sub(max_chars);
            (start, end)
        }
        ReadDirection::Around => {
            if total_chars <= max_chars {
                (0, total_chars)
            } else {
                let half = max_chars / 2;
                let mut start = focus_ci.saturating_sub(half);
                let mut end = (start + max_chars).min(total_chars);
                if end - start < max_chars {
                    start = end.saturating_sub(max_chars);
                }
                // Snap inward slightly to sentence boundaries (both ASCII spaced & CJK direct joins)
                // without losing focus.
                while start > 0
                    && start < focus_ci
                    && points[start].sentence == points[start - 1].sentence
                    && points[start].offset != 0
                    && (start + 1 >= points.len() || points[start + 1].sentence == points[start].sentence)
                {
                    start += 1;
                }
                while end < total_chars
                    && end > focus_ci + 1
                    && points[end].sentence == points[end - 1].sentence
                    && points[end - 1].offset != 0
                    && (end + 1 >= points.len() || points[end + 1].sentence == points[end].sentence)
                {
                    // Keep at least a reasonable window.
                    if end - start <= max_chars / 2 {
                        break;
                    }
                    end -= 1;
                }
                (start, end)
            }
        }
    };

    if lo >= hi {
        return None;
    }

    let raw_slice_span = TextSpan {
        section,
        start: points[lo],
        end: points[hi],
    };
    let slice_span = clamp_span(section, raw_slice_span, sents)?;
    let structure = text.section_structure(section as usize);
    let formatted = format_span_markdown(sents, &structure, &slice_span);
    let slice_text: String = if formatted.is_empty() {
        chars[lo..hi].iter().collect()
    } else {
        formatted
    };

    // Detect whether reading stopped because of a hole (span boundary inside the section).
    let section_end = crate::companion::span::full_section_span(section, sents).map(|f| f.end);
    let hit_right_hole = hi == total_chars
        && section_end.is_some_and(|sec_end| span.end < sec_end);
    let hit_left_hole = lo == 0
        && crate::companion::span::full_section_span(section, sents)
            .is_some_and(|f| span.start > f.start);

    let truncated_by_hole = match direction {
        ReadDirection::Forward => hit_right_hole,
        ReadDirection::Backward => hit_left_hole,
        ReadDirection::Around => hit_right_hole || hit_left_hole,
    };

    let next_point = if hi < total_chars { Some(points[hi]) } else { None };
    let prev_point = if lo > 0 { Some(points[lo]) } else { None };
    let truncated_by_budget = match direction {
        ReadDirection::Forward => hi < total_chars,
        ReadDirection::Backward => lo > 0,
        ReadDirection::Around => hi < total_chars || lo > 0,
    };

    Some(PassageSlice {
        section,
        section_label: safe_section_label(text, section, spans, is_whole, ui_lang),
        span: slice_span,
        char_count: (hi - lo) as u32,
        text: slice_text,
        truncated_by_hole,
        truncated_by_budget,
        next_point,
        prev_point,
    })
}
