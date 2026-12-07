//! TextSpan & UTF-16 interval algebra for Book Companion.
//!
//! Coordinates reuse `crate::notes::TextPoint { sentence, offset }` where `offset` is a
//! UTF-16 code-unit index into the section's normalized sentence text.
//!
//! Invariants:
//! - Every normalized `TextSpan` is left-closed, right-open `[start, end)` within a single section.
//! - Endpoints never split a UTF-16 surrogate pair; ambiguous edges shrink inward.
//! - Adjacent spans are merged ONLY when zero characters exist between them (preserving even
//!   single-character reading holes).

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::notes::TextPoint;

/// A half-open text range `[start, end)` within a single book section.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, uniffi::Record)]
pub struct TextSpan {
    pub section: u32,
    pub start: TextPoint,
    pub end: TextPoint,
}

impl TextSpan {
    pub fn new(section: u32, start: TextPoint, end: TextPoint) -> Self {
        Self { section, start, end }
    }

    pub fn is_empty(&self) -> bool {
        self.start >= self.end
    }
}

/// Number of UTF-16 code units in `text`.
#[inline]
pub fn utf16_len(text: &str) -> u32 {
    text.encode_utf16().count() as u32
}

/// Clamps a UTF-16 offset for a span **start** inward (never splitting a surrogate pair).
/// If `offset` lands on the low surrogate of a 2-unit scalar value, advances to the next scalar
/// boundary (shrinking the interval inward).
pub fn clamp_utf16_start(text: &str, offset: u32) -> u32 {
    let mut u16_pos: u32 = 0;
    for ch in text.chars() {
        let len = ch.len_utf16() as u32;
        if offset <= u16_pos {
            return u16_pos;
        }
        let next = u16_pos + len;
        if offset < next {
            // Inside a surrogate pair: shrink inward (advance start).
            return next;
        }
        u16_pos = next;
    }
    u16_pos
}

/// Clamps a UTF-16 offset for a span **end** inward (never splitting a surrogate pair).
/// If `offset` lands on the low surrogate of a 2-unit scalar value, retreats to the start of
/// that scalar value (shrinking the interval inward).
pub fn clamp_utf16_end(text: &str, offset: u32) -> u32 {
    let mut u16_pos: u32 = 0;
    for ch in text.chars() {
        let len = ch.len_utf16() as u32;
        if offset <= u16_pos {
            return u16_pos;
        }
        let next = u16_pos + len;
        if offset < next {
            // Inside a surrogate pair: shrink inward (retreat end).
            return u16_pos;
        }
        u16_pos = next;
    }
    u16_pos
}

/// Converts a UTF-16 offset range `[start, end)` within `text` into valid UTF-8 byte indices,
/// shrinking inward if either edge falls inside a surrogate pair.
pub fn utf16_to_byte_range(text: &str, start_u16: u32, end_u16: u32) -> Option<(usize, usize)> {
    let start_c = clamp_utf16_start(text, start_u16);
    let end_c = clamp_utf16_end(text, end_u16);
    if start_c >= end_c {
        return None;
    }
    let mut u16_pos: u32 = 0;
    let mut byte_start = None;
    let mut byte_end = None;
    for (idx, ch) in text.char_indices() {
        if u16_pos == start_c {
            byte_start = Some(idx);
        }
        if u16_pos == end_c {
            byte_end = Some(idx);
            break;
        }
        u16_pos += ch.len_utf16() as u32;
    }
    if u16_pos == end_c && byte_end.is_none() {
        byte_end = Some(text.len());
    }
    match (byte_start, byte_end) {
        (Some(s), Some(e)) if s < e => Some((s, e)),
        _ => None,
    }
}

/// Normalizes a start point to the first sentence at or after `p` that still has characters,
/// shrinking surrogate pairs inward.
fn normalize_start_point(p: TextPoint, sentences: &[String]) -> Option<TextPoint> {
    let mut s = p.sentence as usize;
    if s >= sentences.len() {
        return None;
    }
    let mut o = clamp_utf16_start(&sentences[s], p.offset);
    while s < sentences.len() {
        let len = utf16_len(&sentences[s]);
        if o < len {
            return Some(TextPoint { sentence: s as u32, offset: o });
        }
        s += 1;
        o = 0;
    }
    None
}

/// Normalizes an end point to the last sentence at or before `p` that has characters before the end,
/// shrinking surrogate pairs inward.
fn normalize_end_point(p: TextPoint, sentences: &[String]) -> Option<TextPoint> {
    if sentences.is_empty() {
        return None;
    }
    let mut s = (p.sentence as usize).min(sentences.len() - 1);
    let raw_o = if (p.sentence as usize) >= sentences.len() {
        utf16_len(&sentences[s])
    } else {
        p.offset
    };
    let mut o = clamp_utf16_end(&sentences[s], raw_o);
    loop {
        if o > 0 {
            return Some(TextPoint { sentence: s as u32, offset: o });
        }
        if s == 0 {
            return None;
        }
        s -= 1;
        o = utf16_len(&sentences[s]);
    }
}

/// Clamps `span` strictly inside `sentences` (shrinking surrogate edges inward).
/// Returns `None` if the resulting span is empty or out of bounds.
pub fn clamp_span(section: u32, span: TextSpan, sentences: &[String]) -> Option<TextSpan> {
    if span.section != section || span.start >= span.end || sentences.is_empty() {
        return None;
    }
    let start = normalize_start_point(span.start, sentences)?;
    let end = normalize_end_point(span.end, sentences)?;
    if start < end {
        Some(TextSpan { section, start, end })
    } else {
        None
    }
}

/// Returns true iff `a_end` and `b_start` meet or overlap with ZERO readable characters between them.
pub fn are_touching_or_overlapping(a_end: TextPoint, b_start: TextPoint, sentences: &[String]) -> bool {
    if b_start <= a_end {
        return true;
    }
    // Check whether there are any characters strictly between `a_end` and `b_start`.
    let s0 = a_end.sentence as usize;
    let s1 = b_start.sentence as usize;
    if s0 >= sentences.len() {
        return true;
    }
    if s0 == s1 {
        // Same sentence and b_start.offset > a_end.offset -> at least 1 code unit gap.
        return false;
    }
    // Remainder of sentence s0 must be empty.
    if a_end.offset < utf16_len(&sentences[s0]) {
        return false;
    }
    // Any intermediate sentences (s0+1 .. s1) must be empty.
    for s in (s0 + 1)..s1.min(sentences.len()) {
        if utf16_len(&sentences[s]) > 0 {
            return false;
        }
    }
    // Start of sentence s1 must be at offset 0.
    b_start.offset == 0
}

/// Canonicalizes a list of spans for `section`: clamps safely, sorts, deduplicates, and merges
/// ONLY overlapping or strictly adjacent spans (preserving every single-character hole).
pub fn normalize_spans(section: u32, spans: impl IntoIterator<Item = TextSpan>, sentences: &[String]) -> Vec<TextSpan> {
    let mut cleaned: Vec<TextSpan> = spans
        .into_iter()
        .filter_map(|sp| clamp_span(section, sp, sentences))
        .collect();
    cleaned.sort_by_key(|sp| (sp.start, sp.end));

    let mut out: Vec<TextSpan> = Vec::with_capacity(cleaned.len());
    for sp in cleaned {
        if let Some(last) = out.last_mut() {
            if are_touching_or_overlapping(last.end, sp.start, sentences) {
                if sp.end > last.end {
                    last.end = sp.end;
                }
                continue;
            }
        }
        out.push(sp);
    }
    out
}

/// Unions two span slices for `section` and canonicalizes the result.
pub fn union_spans(section: u32, a: &[TextSpan], b: &[TextSpan], sentences: &[String]) -> Vec<TextSpan> {
    normalize_spans(section, a.iter().copied().chain(b.iter().copied()), sentences)
}

/// Intersects two single spans.
pub fn intersect_span(a: &TextSpan, b: &TextSpan) -> Option<TextSpan> {
    if a.section != b.section {
        return None;
    }
    let start = a.start.max(b.start);
    let end = a.end.min(b.end);
    if start < end {
        Some(TextSpan { section: a.section, start, end })
    } else {
        None
    }
}

/// Intersects two canonical span lists for the same section.
pub fn intersect_spans(a: &[TextSpan], b: &[TextSpan]) -> Vec<TextSpan> {
    let mut out = Vec::new();
    let (mut i, mut j) = (0, 0);
    while i < a.len() && j < b.len() {
        if let Some(inter) = intersect_span(&a[i], &b[j]) {
            out.push(inter);
        }
        if a[i].end < b[j].end {
            i += 1;
        } else {
            j += 1;
        }
    }
    out
}

/// Intersects two section-keyed canonical span maps.
pub fn intersect_section_maps(
    a: &std::collections::BTreeMap<u32, Vec<TextSpan>>,
    b: &std::collections::BTreeMap<u32, Vec<TextSpan>>,
) -> std::collections::BTreeMap<u32, Vec<TextSpan>> {
    let mut out = std::collections::BTreeMap::new();
    for (&sec, spans_a) in a {
        if let Some(spans_b) = b.get(&sec) {
            let inter = intersect_spans(spans_a, spans_b);
            if !inter.is_empty() {
                out.insert(sec, inter);
            }
        }
    }
    out
}

/// Returns true iff `span` is completely covered by one of the canonical spans in `map`.
pub fn span_covered_by_map(
    map: &std::collections::BTreeMap<u32, Vec<TextSpan>>,
    span: &TextSpan,
) -> bool {
    let Some(spans) = map.get(&span.section) else { return false };
    spans.iter().any(|outer| span_contains_span(outer, span))
}

/// Computes a deterministic compact BLAKE3 fingerprint for an authorized scope map.
pub fn scope_fingerprint(
    is_whole: bool,
    map: &std::collections::BTreeMap<u32, Vec<TextSpan>>,
) -> String {
    scope_fingerprint_with_tag(u8::from(is_whole), map)
}

pub(crate) fn scope_fingerprint_with_tag(
    tag: u8,
    map: &std::collections::BTreeMap<u32, Vec<TextSpan>>,
) -> String {
    let mut hasher = blake3::Hasher::new();
    hasher.update(&[tag]);
    for (&sec, spans) in map {
        hasher.update(&sec.to_le_bytes());
        hasher.update(&(spans.len() as u32).to_le_bytes());
        for sp in spans {
            hasher.update(&sp.start.sentence.to_le_bytes());
            hasher.update(&sp.start.offset.to_le_bytes());
            hasher.update(&sp.end.sentence.to_le_bytes());
            hasher.update(&sp.end.offset.to_le_bytes());
        }
    }
    hasher.finalize().to_hex()[..16].to_string()
}

/// Returns true iff `point` lies inside `[span.start, span.end)` (or at `span.end` when inclusive).
pub fn span_contains_point(span: &TextSpan, point: TextPoint) -> bool {
    point >= span.start && point < span.end
}

/// Returns true iff `inner` is completely covered by `outer`.
pub fn span_contains_span(outer: &TextSpan, inner: &TextSpan) -> bool {
    outer.section == inner.section && inner.start >= outer.start && inner.end <= outer.end
}

/// Returns the full span covering all readable characters in `sentences`.
pub fn full_section_span(section: u32, sentences: &[String]) -> Option<TextSpan> {
    let start = normalize_start_point(TextPoint { sentence: 0, offset: 0 }, sentences)?;
    let last_idx = sentences.len().checked_sub(1)?;
    let end = normalize_end_point(
        TextPoint { sentence: last_idx as u32, offset: utf16_len(&sentences[last_idx]) },
        sentences,
    )?;
    if start < end {
        Some(TextSpan { section, start, end })
    } else {
        None
    }
}

/// Returns the span covering the full text of sentence `sentence_idx` in `section`.
pub fn sentence_span(section: u32, sentence_idx: u32, sentences: &[String]) -> Option<TextSpan> {
    let text = sentences.get(sentence_idx as usize)?;
    let len = utf16_len(text);
    if len == 0 {
        return None;
    }
    Some(TextSpan {
        section,
        start: TextPoint { sentence: sentence_idx, offset: 0 },
        end: TextPoint { sentence: sentence_idx, offset: len },
    })
}

/// Returns true if inserting a space between two joined sentence slices makes Latin text readable
/// without adding spurious spaces between CJK characters.
fn needs_inter_sentence_space(prev: &str, next: &str) -> bool {
    let Some(last_ch) = prev.chars().next_back() else { return false };
    let Some(first_ch) = next.chars().next() else { return false };
    if last_ch.is_whitespace() || first_ch.is_whitespace() {
        return false;
    }
    last_ch.is_ascii() && first_ch.is_ascii()
}

/// Extracts the exact text covered by `span` alongside a char-boundary coordinate map.
///
/// `points` has length `text.chars().count() + 1`:
/// - `points[i]` is the `TextPoint` at the start of character `i`
/// - `points[i + 1]` is the `TextPoint` immediately after character `i`
/// Any synthetic inter-sentence ASCII space maps cleanly to the sentence boundary so slicing
/// `[points[a], points[b])` always produces a valid sub-span strictly inside `span`.
pub fn slice_span_with_points(sentences: &[String], span: &TextSpan) -> (String, Vec<TextPoint>) {
    let Some(clamped) = clamp_span(span.section, *span, sentences) else {
        return (String::new(), Vec::new());
    };
    let mut text = String::new();
    let mut points: Vec<TextPoint> = Vec::new();

    for s_idx in clamped.start.sentence..=clamped.end.sentence {
        let Some(sent) = sentences.get(s_idx as usize) else { break };
        let len_u16 = utf16_len(sent);
        if len_u16 == 0 {
            continue;
        }
        let lo = if s_idx == clamped.start.sentence { clamped.start.offset } else { 0 };
        let hi = if s_idx == clamped.end.sentence { clamped.end.offset } else { len_u16 };
        let Some((b_start, b_end)) = utf16_to_byte_range(sent, lo, hi) else {
            continue;
        };
        let slice = &sent[b_start..b_end];
        if slice.is_empty() {
            continue;
        }
        if !text.is_empty() && needs_inter_sentence_space(&text, slice) {
            // Synthetic ASCII space maps to the start of the incoming sentence.
            let boundary = TextPoint { sentence: s_idx, offset: lo };
            if points.is_empty() {
                points.push(boundary);
            }
            text.push(' ');
            points.push(boundary);
        }
        let mut cur_u16 = clamp_utf16_start(sent, lo);
        for ch in slice.chars() {
            let pt_start = TextPoint { sentence: s_idx, offset: cur_u16 };
            if points.is_empty() {
                points.push(pt_start);
            }
            text.push(ch);
            cur_u16 += ch.len_utf16() as u32;
            points.push(TextPoint { sentence: s_idx, offset: cur_u16 });
        }
    }
    (text, points)
}

/// Extracts the exact text covered by `span`.
pub fn slice_span(sentences: &[String], span: &TextSpan) -> String {
    slice_span_with_points(sentences, span).0
}

/// Counts Unicode scalar values covered by `span` without allocating intermediate strings or maps.
pub fn span_char_count(sentences: &[String], span: &TextSpan) -> u32 {
    let Some(clamped) = clamp_span(span.section, *span, sentences) else {
        return 0;
    };
    let mut count: u32 = 0;
    let mut prev_last: Option<char> = None;
    for s_idx in clamped.start.sentence..=clamped.end.sentence {
        let Some(sent) = sentences.get(s_idx as usize) else { break };
        let len_u16 = utf16_len(sent);
        if len_u16 == 0 {
            continue;
        }
        let lo = if s_idx == clamped.start.sentence { clamped.start.offset } else { 0 };
        let hi = if s_idx == clamped.end.sentence { clamped.end.offset } else { len_u16 };
        let Some((b_start, b_end)) = utf16_to_byte_range(sent, lo, hi) else {
            continue;
        };
        let slice = &sent[b_start..b_end];
        let mut chars = slice.chars();
        let Some(first_ch) = chars.next() else { continue };
        if let Some(last_ch) = prev_last {
            if !last_ch.is_whitespace() && !first_ch.is_whitespace() && last_ch.is_ascii() && first_ch.is_ascii() {
                count = count.saturating_add(1);
            }
        }
        let mut last_ch = first_ch;
        let mut slice_count: u32 = 1;
        for ch in chars {
            last_ch = ch;
            slice_count = slice_count.saturating_add(1);
        }
        count = count.saturating_add(slice_count);
        prev_last = Some(last_ch);
    }
    count
}

/// Serializes spans compactly as `[[start_s, start_o, end_s, end_o], ...]`.
pub fn encode_spans_json(spans: &[TextSpan]) -> Value {
    Value::Array(
        spans
            .iter()
            .map(|sp| json!([sp.start.sentence, sp.start.offset, sp.end.sentence, sp.end.offset]))
            .collect(),
    )
}

/// Deserializes compact span JSON for `section`.
pub fn decode_spans_json(section: u32, val: &Value) -> Vec<TextSpan> {
    let Some(arr) = val.as_array() else { return Vec::new() };
    arr.iter()
        .filter_map(|item| {
            let a = item.as_array()?;
            if a.len() != 4 {
                return None;
            }
            Some(TextSpan {
                section,
                start: TextPoint {
                    sentence: u32::try_from(a[0].as_u64()?).ok()?,
                    offset: u32::try_from(a[1].as_u64()?).ok()?,
                },
                end: TextPoint {
                    sentence: u32::try_from(a[2].as_u64()?).ok()?,
                    offset: u32::try_from(a[3].as_u64()?).ok()?,
                },
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn surrogate_pairs_shrink_inward_and_never_panic() {
        // "钥匙🔑在箱底" -> 钥(0..1), 匙(1..2), 🔑(2..4), 在(4..5), 箱(5..6), 底(6..7)
        let sents = vec!["钥匙🔑在箱底".to_string()];
        // Start at 3 (low surrogate of 🔑) shrinks inward to 4 ("在箱底").
        let sp1 = clamp_span(0, TextSpan::new(0, TextPoint { sentence: 0, offset: 3 }, TextPoint { sentence: 0, offset: 7 }), &sents).unwrap();
        assert_eq!(sp1.start.offset, 4);
        assert_eq!(slice_span(&sents, &sp1), "在箱底");

        // End at 3 (low surrogate of 🔑) shrinks inward to 2 ("钥匙").
        let sp2 = clamp_span(0, TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 3 }), &sents).unwrap();
        assert_eq!(sp2.end.offset, 2);
        assert_eq!(slice_span(&sents, &sp2), "钥匙");

        // Covering only the low surrogate [3, 3) or inside [2, 3) collapses to None.
        assert!(clamp_span(0, TextSpan::new(0, TextPoint { sentence: 0, offset: 2 }, TextPoint { sentence: 0, offset: 3 }), &sents).is_none());
        assert!(clamp_span(0, TextSpan::new(0, TextPoint { sentence: 0, offset: 3 }, TextPoint { sentence: 0, offset: 4 }), &sents).is_none());

        // Exact emoji [2, 4) succeeds.
        let sp3 = clamp_span(0, TextSpan::new(0, TextPoint { sentence: 0, offset: 2 }, TextPoint { sentence: 0, offset: 4 }), &sents).unwrap();
        assert_eq!(slice_span(&sents, &sp3), "🔑");
    }

    #[test]
    fn preserves_single_char_holes_and_merges_strictly_adjacent() {
        let sents = vec!["甲乙丙丁".to_string(), "戊己".to_string(), "庚辛".to_string()];
        // [0:0..0:2) and [0:3..0:4) leave "丙" missing -> MUST NOT merge.
        let spans = normalize_spans(
            2,
            vec![
                TextSpan::new(2, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 2 }),
                TextSpan::new(2, TextPoint { sentence: 0, offset: 3 }, TextPoint { sentence: 0, offset: 4 }),
            ],
            &sents,
        );
        assert_eq!(spans.len(), 2);
        assert_eq!(slice_span(&sents, &spans[0]), "甲乙");
        assert_eq!(slice_span(&sents, &spans[1]), "丁");

        // [0:0..0:4) and [1:0..1:2) have zero chars between them -> MUST merge.
        let merged = normalize_spans(
            2,
            vec![
                TextSpan::new(2, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 4 }),
                TextSpan::new(2, TextPoint { sentence: 1, offset: 0 }, TextPoint { sentence: 1, offset: 2 }),
            ],
            &sents,
        );
        assert_eq!(merged.len(), 1);
        assert_eq!(slice_span(&sents, &merged[0]), "甲乙丙丁戊己");

        // [0:0..0:2) and [2:0..2:2) have sentence 1 missing -> MUST NOT merge.
        let hole_sent = normalize_spans(
            2,
            vec![
                TextSpan::new(2, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 0, offset: 2 }),
                TextSpan::new(2, TextPoint { sentence: 2, offset: 0 }, TextPoint { sentence: 2, offset: 2 }),
            ],
            &sents,
        );
        assert_eq!(hole_sent.len(), 2);
    }
}
