//! 精修: sentence boundaries snapped into pauses heard by VAD, plus word/character unit timing
//! derived directly from Cohere Transcribe 2.0 word timestamps (`HeardWord`), so jumping to a
//! sentence never clips its first sound and 逐词跟读 works across all supported languages.

use serde::{Deserialize, Serialize};

use super::anchor::{HeardWord, align};
use super::phon::{Tok, phon};

/// Breath left before a sentence's first sound.
pub const LEAD: f64 = 0.12;
/// How much of a pause the sentence before may keep.
pub const TAIL: f64 = 0.25;
/// How far from the sentence's start a pause may be and still be the one.
pub const SNAP: f64 = 0.15;

/// A pause between speech (from the speech finder), seconds.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct SpeechPause {
    pub t0: f64,
    pub t1: f64,
}

/// Snapped sentence timing handed to the grader.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Refined {
    pub index: u32,
    pub t0: f64,
    pub t1: f64,
    /// Mean acoustic score when provided, or `NaN` for word-timestamp + pause-snapped timing.
    pub score: f32,
    /// Start of each character or word, when given.
    pub units: Vec<f64>,
}

/// Snaps a start into the pause before it: the sentence starts `LEAD` before the pause ends, the
/// one before ends `TAIL` into the pause. Two sentences read without a pause meet halfway.
/// Returns (new end of the one before, new start, whether a pause was found).
pub fn snap(prev_end: f64, start: f64, pauses: &[SpeechPause]) -> (f64, f64, bool) {
    let lo = prev_end.min(start) - SNAP;
    let hi = prev_end.max(start) + SNAP;
    let idx = pauses.partition_point(|p| p.t1 < lo);
    let mut best: Option<&SpeechPause> = None;
    let mut best_len = f64::NEG_INFINITY;
    for p in &pauses[idx..] {
        if p.t0 > hi {
            break;
        }
        let d = p.t1 - p.t0;
        if d >= best_len {
            best_len = d;
            best = Some(p);
        }
    }
    match best {
        Some(p) => {
            let s = (p.t1 - LEAD).max(p.t0);
            let e = (p.t0 + TAIL).min(s);
            (e, s, true)
        }
        None => {
            let mid = (prev_end + start) / 2.0;
            (mid, mid, false)
        }
    }
}

/// Display units of a sentence as `(char_offset, slice_text)`:
/// - Chinese / CJK: each CJK/non-ASCII-alphanumeric character is one unit, consecutive ASCII
///   alphanumeric runs (e.g. `1978`, `Q`, `AI`) are grouped into one unit.
/// - Other languages: each whitespace-delimited word containing at least one alphanumeric char.
fn sentence_units(text: &str, chinese: bool) -> Vec<(u32, String)> {
    let chars: Vec<char> = text.chars().collect();
    let mut out = Vec::new();
    if chinese {
        let mut i = 0;
        while i < chars.len() {
            let c = chars[i];
            if c.is_ascii_alphanumeric() {
                let start = i;
                while i < chars.len() && chars[i].is_ascii_alphanumeric() {
                    i += 1;
                }
                let s: String = chars[start..i].iter().collect();
                out.push((start as u32, s));
            } else if c.is_alphanumeric() {
                out.push((i as u32, c.to_string()));
                i += 1;
            } else {
                i += 1;
            }
        }
    } else {
        let mut start: Option<usize> = None;
        for i in 0..=chars.len() {
            let sep = i == chars.len() || chars[i].is_whitespace();
            match (sep, start) {
                (false, None) => start = Some(i),
                (true, Some(a)) => {
                    if chars[a..i].iter().any(|c| c.is_alphanumeric()) {
                        let s: String = chars[a..i].iter().collect();
                        out.push((a as u32, s));
                    }
                    start = None;
                }
                _ => {}
            }
        }
    }
    out
}

/// Character/word-level start times `(char_offset, seconds)` for a sentence `[t0, t1)` using
/// transcribed `words` (e.g. Cohere Transcribe 2.0). Guarantees strictly bounded (`t0..=t1`)
/// monotonic timestamps even when `words` is partial or empty (graceful weighted interpolation).
pub fn sentence_unit_times(text: &str, chinese: bool, words: &[HeardWord], t0: f64, t1: f64) -> Vec<(u32, f64)> {
    if !t0.is_finite() || !t1.is_finite() || t1 <= t0 {
        return Vec::new();
    }
    let units = sentence_units(text, chinese);
    if units.is_empty() {
        return Vec::new();
    }

    // Build phonetic tokens per display unit so homophones match across ASR output.
    let mut book_toks: Vec<Tok> = Vec::new();
    let mut unit_ranges: Vec<(usize, usize)> = Vec::with_capacity(units.len());
    for (_, u) in &units {
        let a = book_toks.len();
        book_toks.extend(phon(u, chinese));
        let b = book_toks.len();
        unit_ranges.push((a, b));
    }

    // Collect transcript words overlapping `[t0 - 0.15, t1 + 0.15]`.
    let pad = 0.15;
    let lo = words.partition_point(|w| w.t1 < t0 - pad);
    let mut heard_toks: Vec<Tok> = Vec::new();
    let mut heard_t0: Vec<f64> = Vec::new();
    for w in &words[lo..] {
        if w.t0 > t1 + pad {
            break;
        }
        if !w.t0.is_finite() || !w.t1.is_finite() || w.t1 < w.t0 {
            continue;
        }
        let ts = phon(&w.text, chinese);
        let n = ts.len().max(1) as f64;
        for (k, tok) in ts.into_iter().enumerate() {
            let wt = w.t0 + (w.t1 - w.t0) * (k as f64 / n);
            heard_toks.push(tok);
            heard_t0.push(wt.clamp(t0, t1));
        }
    }

    // Phonetic alignment for the single sentence.
    let mut anchor_t: Vec<Option<f64>> = vec![None; units.len()];
    if !heard_toks.is_empty() && !book_toks.is_empty() {
        let matched = align(&heard_toks, &book_toks);
        for (ui, &(a, b)) in unit_ranges.iter().enumerate() {
            if let Some(hi) = matched[a..b].iter().flatten().copied().next()
                && let Some(&t) = heard_t0.get(hi as usize)
            {
                anchor_t[ui] = Some(t);
            }
        }
    }

    // Relative weight of each unit for interpolating unmatched spans.
    let weights: Vec<f64> = units
        .iter()
        .map(|(_, u)| u.chars().filter(|c| c.is_alphanumeric()).count().max(1) as f64)
        .collect();

    let mut times = vec![t0; units.len()];
    let mut i = 0;
    while i < units.len() {
        if let Some(t) = anchor_t[i] {
            times[i] = t;
            i += 1;
            continue;
        }
        let a = i;
        while i < units.len() && anchor_t[i].is_none() {
            i += 1;
        }
        let left_t = if a > 0 { times[a - 1] } else { t0 };
        let right_t = if i < units.len() { anchor_t[i].unwrap_or(t1).max(left_t) } else { t1.max(left_t) };
        let total_w: f64 = weights[a..i].iter().sum::<f64>().max(1.0);
        let mut acc = 0.0;
        for k in a..i {
            // When anchored on the left, advance past the previous unit before placing `a`;
            // when starting from sentence start, unit 0 starts at `t0`.
            let frac = if a > 0 {
                acc += weights[k];
                acc / (total_w + weights[a - 1].min(weights[k]))
            } else {
                let f = acc / total_w;
                acc += weights[k];
                f
            };
            times[k] = (left_t + (right_t - left_t) * frac).clamp(t0, t1);
        }
    }

    // Enforce non-decreasing monotonic order within `[t0, t1]`.
    let mut prev = t0;
    for t in &mut times {
        *t = t.clamp(prev, t1);
        prev = *t;
    }

    units.into_iter().zip(times).map(|((at, _), s)| (at, s)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_start_snaps_into_the_pause() {
        let (e, s, found) = snap(10.0, 10.2, &[SpeechPause { t0: 9.9, t1: 10.6 }]);
        assert!(found);
        assert!((s - 10.48).abs() < 1e-9);
        assert!((e - 10.15).abs() < 1e-9);
        let (e, s, found) = snap(10.0, 10.2, &[]);
        assert!(!found && e == s);
    }

    #[test]
    fn sentence_unit_times_maps_chinese_and_english_word_timestamps() {
        let words = vec![
            HeardWord { text: "the".into(), t0: 100.1, t1: 100.3 },
            HeardWord { text: "cat".into(), t0: 100.35, t1: 100.7 },
            HeardWord { text: "sat".into(), t0: 100.75, t1: 101.2 },
        ];
        let en = sentence_unit_times("the cat sat.", false, &words, 100.0, 101.4);
        assert_eq!(en.len(), 3);
        assert_eq!(en[0].0, 0);
        assert_eq!(en[1].0, 4);
        assert_eq!(en[2].0, 8);
        assert!((en[0].1 - 100.1).abs() < 1e-6);
        assert!((en[1].1 - 100.35).abs() < 1e-6);
        assert!((en[2].1 - 100.75).abs() < 1e-6);

        // Chinese with homophone + ASCII run.
        let zh_words = vec![
            HeardWord { text: "阿".into(), t0: 10.0, t1: 10.2 },
            HeardWord { text: "Q".into(), t0: 10.2, t1: 10.5 },
            HeardWord { text: "正".into(), t0: 10.5, t1: 10.8 },
            HeardWord { text: "转".into(), t0: 10.8, t1: 11.1 },
        ];
        let zh = sentence_unit_times("阿Q正传", true, &zh_words, 10.0, 11.2);
        assert_eq!(zh.len(), 4);
        assert!(zh.windows(2).all(|w| w[0].1 <= w[1].1));
        assert!((zh[0].1 - 10.0).abs() < 1e-6);
        assert!((zh[3].1 - 10.8).abs() < 1e-6);

        // Empty words still produces monotonic bounded unit times.
        let fallback = sentence_unit_times("你好世界", true, &[], 5.0, 7.0);
        assert_eq!(fallback.len(), 4);
        assert!(fallback.iter().all(|&(_, t)| (5.0..=7.0).contains(&t)));
        assert!(fallback.windows(2).all(|w| w[0].1 <= w[1].1));
    }
}
