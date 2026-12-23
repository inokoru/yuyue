//! Quote extraction, edition-resilient BLAKE3 anchor hashing, and sliding-window chunking.

use crate::drama::spans::{RawSeg, seg_text, segments};
use crate::drama::SegKind;

/// Target character budget per attribution chunk (whole-chapter default up to ~5500 chars).
pub const TARGET_CHUNK_CHARS: usize = 5500;
/// Hard ceiling for quotes in a single chunk so long-context LLM output stays crisp and accurate.
pub const MAX_CHUNK_QUOTES: usize = 75;
/// Number of sentences from the preceding chunk included as labeled `<prev>` overlap.
pub const OVERLAP_SENTENCES: usize = 6;

/// One extracted dialogue utterance in a chapter (may span multiple sentences).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExtractedQuote {
    pub quote_index: u32,
    pub first_sentence: u32,
    pub last_sentence: u32,
    /// Full span on the first sentence (quote marks included).
    pub raw_start: u32,
    /// Inner span on the first sentence (outer quote marks excluded, matching `BubbleLine`).
    pub inner_start: u32,
    pub inner_end: u32,
    /// Joined spoken text across all sentences of this utterance.
    pub text: String,
    /// First-6-char Simplified-normalized BLAKE3 anchor hash (16 hex chars) for `.yyscript`.
    pub anchor_hash: String,
}

/// One sliding-window chunk of a section cut cleanly on narration boundaries.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SectionChunk {
    pub chunk_index: u32,
    /// Inclusive sentence range `[first_sentence, last_sentence]`.
    pub first_sentence: u32,
    pub last_sentence: u32,
    /// 0-based quote indices contained inside this chunk.
    pub quote_indices: Vec<u32>,
}

/// Complete segmentation of a section ready for chunking, bubbles, and playback.
#[derive(Clone, Debug)]
pub struct SectionLayout {
    pub raw_segs: Vec<RawSeg>,
    pub quotes: Vec<ExtractedQuote>,
    pub chunks: Vec<SectionChunk>,
    pub chapter_hash: String,
}

/// Computes a 16-hex BLAKE3 fingerprint for the chapter (Edition/Simp/Trad resilient).
pub fn chapter_fingerprint(sentences: &[String]) -> String {
    let mut norm = String::with_capacity(256);
    for s in sentences {
        let simp = zhconv::zhconv(s, zhconv::Variant::ZhHans);
        for c in simp.chars() {
            if c.is_alphanumeric() {
                for lc in c.to_lowercase() {
                    norm.push(lc);
                }
                if norm.chars().count() >= 120 {
                    break;
                }
            }
        }
        if norm.chars().count() >= 120 {
            break;
        }
    }
    blake3::hash(norm.as_bytes()).to_hex()[..16].to_string()
}

/// Computes a 16-hex BLAKE3 anchor hash from the first 6 alphanumeric chars (Simplified-normalized).
pub fn quote_anchor_hash(text: &str) -> String {
    let simp = zhconv::zhconv(text, zhconv::Variant::ZhHans);
    let head: String = simp
        .chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .take(6)
        .collect();
    blake3::hash(head.as_bytes()).to_hex()[..16].to_string()
}

const OPEN_QUOTES: &[char] = &['“', '"', '「', '『', '«', '‘'];
const CLOSE_QUOTES: &[char] = &['”', '"', '」', '』', '»', '’'];

/// Extracts quotes and builds narration-aligned sliding-window chunks for a chapter.
pub fn analyze_section(sentences: &[String]) -> SectionLayout {
    let raw_segs = segments(sentences, None);
    let chapter_hash = chapter_fingerprint(sentences);

    let mut quotes = Vec::new();
    let mut i = 0;
    while i < raw_segs.len() {
        let first = &raw_segs[i];
        let Some(utt_id) = first.utterance else {
            i += 1;
            continue;
        };
        let mut j = i;
        while j + 1 < raw_segs.len() && raw_segs[j + 1].utterance == Some(utt_id) {
            j += 1;
        }
        let last = &raw_segs[j];
        let is_speech = matches!(first.kind, SegKind::Speech | SegKind::Thought);
        if is_speech {
            let mut full_text = String::new();
            for seg in &raw_segs[i..=j] {
                full_text.push_str(&seg_text(sentences, seg));
            }
            let s0: Vec<char> = sentences
                .get(first.sentence as usize)
                .map(|s| s.chars().collect())
                .unwrap_or_default();
            let mut inner_start = first.start as usize;
            let mut inner_end = first.end as usize;
            if inner_start < s0.len() && OPEN_QUOTES.contains(&s0[inner_start]) {
                inner_start += 1;
            }
            if first.sentence == last.sentence
                && inner_end > inner_start
                && inner_end <= s0.len()
                && CLOSE_QUOTES.contains(&s0[inner_end - 1])
            {
                inner_end -= 1;
            }
            let q_idx = quotes.len() as u32;
            quotes.push(ExtractedQuote {
                quote_index: q_idx,
                first_sentence: first.sentence,
                last_sentence: last.sentence,
                raw_start: first.start,
                inner_start: inner_start as u32,
                inner_end: inner_end as u32,
                anchor_hash: quote_anchor_hash(&full_text),
                text: full_text,
            });
        }
        i = j + 1;
    }

    let chunks = build_chunks(sentences, &quotes);
    SectionLayout {
        raw_segs,
        quotes,
        chunks,
        chapter_hash,
    }
}

/// Groups quotes into chunks of ~1200–1600 chars / <= 25 quotes, never splitting a quote.
fn build_chunks(sentences: &[String], quotes: &[ExtractedQuote]) -> Vec<SectionChunk> {
    if quotes.is_empty() || sentences.is_empty() {
        return Vec::new();
    }
    let mut chunks = Vec::new();
    let mut q_pos = 0usize;
    let mut chunk_first_sent = 0u32;

    while q_pos < quotes.len() {
        let start_q = q_pos;
        let mut chars_in_chunk = 0usize;
        let mut cursor_sent = chunk_first_sent;

        while q_pos < quotes.len() {
            let q = &quotes[q_pos];
            // Include all narration sentences leading up to and covering this quote.
            let end_s = q.last_sentence.min(sentences.len().saturating_sub(1) as u32);
            let mut added_chars = 0usize;
            for s in cursor_sent..=end_s {
                added_chars += sentences.get(s as usize).map(|t| t.chars().count()).unwrap_or(0);
            }
            let quotes_count = q_pos - start_q + 1;
            let over_budget = quotes_count > MAX_CHUNK_QUOTES
                || (quotes_count > 1 && chars_in_chunk + added_chars > TARGET_CHUNK_CHARS);
            if over_budget {
                break;
            }
            chars_in_chunk += added_chars;
            cursor_sent = end_s + 1;
            q_pos += 1;
        }

        // Guarantee forward progress even if a single quote exceeds TARGET_CHUNK_CHARS.
        if q_pos == start_q {
            q_pos += 1;
        }

        let last_q = &quotes[q_pos - 1];
        // Extend trailing boundary to include trailing narration sentence if next quote starts later.
        let last_sent = if q_pos < quotes.len() {
            let next_first = quotes[q_pos].first_sentence;
            if next_first > last_q.last_sentence + 1 {
                (last_q.last_sentence + 1).min(next_first - 1)
            } else {
                last_q.last_sentence
            }
        } else {
            sentences.len().saturating_sub(1) as u32
        };

        let quote_indices = (start_q as u32..q_pos as u32).collect();
        chunks.push(SectionChunk {
            chunk_index: chunks.len() as u32,
            first_sentence: chunk_first_sent,
            last_sentence: last_sent,
            quote_indices,
        });

        chunk_first_sent = last_sent + 1;
        if q_pos < quotes.len() && chunk_first_sent > quotes[q_pos].first_sentence {
            // Multiple quotes share the same sentence boundary: include that sentence cleanly.
            chunk_first_sent = quotes[q_pos].first_sentence;
        }
    }

    chunks
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anchor_hash_matches_across_traditional_and_simplified() {
        assert_eq!(
            quote_anchor_hash("“過日他還來拜老祖宗。”"),
            quote_anchor_hash("“过日他还来拜老祖宗！”")
        );
    }

    #[test]
    fn chunker_uses_whole_chapter_for_typical_chapters_and_respects_quote_cap() {
        let mut sents = Vec::new();
        for i in 0..40 {
            sents.push(format!("甲说道：“第{i}句开头，"));
            sents.push(format!("第{i}句结尾。”"));
        }
        let typical = analyze_section(&sents);
        assert_eq!(typical.quotes.len(), 40);
        assert_eq!(typical.chunks.len(), 1);

        let mut huge = Vec::new();
        for i in 0..90 {
            huge.push(format!("甲说道：“第{i}句开头，"));
            huge.push(format!("第{i}句结尾。”"));
        }
        let layout = analyze_section(&huge);
        assert_eq!(layout.quotes.len(), 90);
        assert!(layout.chunks.len() >= 2);
        let mut covered = Vec::new();
        for c in &layout.chunks {
            assert!(c.quote_indices.len() <= MAX_CHUNK_QUOTES);
            covered.extend_from_slice(&c.quote_indices);
        }
        assert_eq!(covered, (0..90u32).collect::<Vec<_>>());
    }
}
