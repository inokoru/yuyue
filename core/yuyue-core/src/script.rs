//! 剧本: extracts quoted lines from a section by pure punctuation. Speaker attribution is handled
//! by the LLM pipeline and user overrides in `drama`, never by hand-written speech-verb word lists.

use crate::api::{YuyueCore, lock};
use crate::drama::SegKind;
use crate::drama::spans::split;
use crate::error::Result;
use serde::{Deserialize, Serialize};

/// One extracted quote span in a section (UniFFI record kept ABI-compatible).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Line {
    /// The sentence the quote starts in, and the one it ends in.
    pub first: u32,
    pub last: u32,
    /// Where in the first sentence the quote's text starts and ends (characters, quotes left out).
    pub start: u32,
    pub end: u32,
    /// None until attributed by the LLM or user.
    pub who: Option<String>,
    pub how: How,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum How {
    Named,
    Before,
    Group,
    Unsure,
}

/// Offline rule-based cast extraction is intentionally empty; character lists come from the LLM
/// (`drama::cast::from_model`) or user edits.
pub struct Cast {
    names: Vec<String>,
}

impl Cast {
    pub fn read(_sections: &[Vec<String>]) -> Cast {
        Cast { names: Vec::new() }
    }

    pub fn with_names(names: Vec<String>) -> Cast {
        Cast { names }
    }

    pub fn names(&self) -> &[String] {
        &self.names
    }
}

/// Extracts quoted speech spans from `sentences` purely by paired quote punctuation.
pub fn lines(_cast: &Cast, sentences: &[String]) -> Vec<Line> {
    let segs = split(sentences);
    let mut out: Vec<Line> = Vec::new();
    let mut i = 0;
    while i < segs.len() {
        let f = &segs[i];
        let Some(u) = f.utterance else {
            i += 1;
            continue;
        };
        let mut j = i;
        while j + 1 < segs.len() && segs[j + 1].utterance == Some(u) {
            j += 1;
        }
        let l = &segs[j];
        i = j + 1;
        if !matches!(f.kind, SegKind::Speech | SegKind::Thought) {
            continue;
        }
        // Trim opening/closing quote marks on the first sentence to keep the historical contract.
        let s0: Vec<char> = sentences.get(f.sentence as usize).map(|s| s.chars().collect()).unwrap_or_default();
        let mut start = f.start as usize;
        let mut end = f.end as usize;
        if start < s0.len() && "“\"「『«".contains(s0[start]) {
            start += 1;
        }
        if f.sentence == l.sentence && end > start && end <= s0.len() && "”\"」』»".contains(s0[end - 1]) {
            end -= 1;
        }
        out.push(Line {
            first: f.sentence,
            last: l.sentence,
            start: start as u32,
            end: end as u32,
            who: None,
            how: How::Unsure,
        });
    }
    out
}

/// The same person written two ways (宝玉, 贾宝玉): the shorter one when one ends the other.
pub fn same_person(a: &str, b: &str) -> bool {
    a == b || (a.chars().count() >= 2 && b.chars().count() >= 2 && (a.ends_with(b) || b.ends_with(a)))
}

/// A section's lines, for the bubbles and the voices.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SectionScript {
    pub lines: Vec<Line>,
    pub cast: Vec<String>,
}

#[uniffi::export]
impl YuyueCore {
    /// Extracts a section's quoted lines purely by punctuation.
    pub fn section_script(&self, book_id: String, section: u32) -> Result<SectionScript> {
        let cast = self.cast(&book_id)?;
        let sentences = self.sentences(book_id, section)?;
        Ok(SectionScript { lines: lines(&cast, &sentences), cast: cast.names.clone() })
    }
}

impl YuyueCore {
    pub(crate) fn cast(&self, book_id: &str) -> Result<std::sync::Arc<Cast>> {
        if let Some(c) = lock(&self.casts).get(book_id) {
            return Ok(c.clone());
        }
        let cast = std::sync::Arc::new(Cast::read(&[]));
        lock(&self.casts).insert(book_id.to_string(), cast.clone());
        Ok(cast)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_quoted_spans_across_sentences_without_guessing_speakers() {
        let cast = Cast::read(&[]);
        let s: Vec<String> = ["寶玉道：“這話不對．", "你別說了。”賈母道：“怎么了？”"].iter().map(|t| t.to_string()).collect();
        let got = lines(&cast, &s);
        assert_eq!(got.len(), 2);
        assert_eq!((got[0].first, got[0].last, got[0].who.as_deref(), got[0].how), (0, 1, None, How::Unsure));
        assert_eq!((got[1].first, got[1].last, got[1].who.as_deref(), got[1].how), (1, 1, None, How::Unsure));
        let body: String = s[1].chars().skip(got[1].start as usize).take((got[1].end - got[1].start) as usize).collect();
        assert_eq!(body, "怎么了？");
    }

    #[test]
    fn same_person_matches_full_and_short_suffix() {
        assert!(same_person("宝玉", "贾宝玉"));
        assert!(same_person("贾宝玉", "宝玉"));
        assert!(!same_person("宝玉", "黛玉"));
    }
}
