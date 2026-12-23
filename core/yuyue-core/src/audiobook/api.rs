//! What the apps call for 有声书: the work queue (find speech, transcribe), the map, and
//! the player's questions (where is this moment, where does this sentence start, where to go
//! back to after a pause).
//!
//! Kept on this device beside the recording (`<book>/align/`): transcript, pauses, and coarse
//! times — megabytes, not synced. Synced: the map (packed), the user's pins, the pairing,
//! skip settings. Another device with the same recording picks the map up and does no work.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Mutex;

use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::anchor::{BookToks, Class, Coarse, HeardToks, HeardWord, SentCoarse, coarse};
use super::grade::{SyncBy, grade};
use super::map::{ExtraKind, ExtraPlace, ExtraSpan, SyncHit, SyncChapter, SyncMap};
use super::matchbook::{KIndex, MatchKind, best};
use super::progress::resume_at;
use super::refine::{SpeechPause, Refined, sentence_unit_times, snap};
use crate::api::{BookFormat, YuyueCore, lock};
use crate::error::{CoreError, Result};

/// The aligner's version: part of every map, so a better one redoes the work.
pub const ALIGNER: &str = "3";
/// How far before a word's first sound a jump to it starts.
pub const WORD_LEAD: f64 = 0.1;
/// Transcribed a block at a time.
pub const BLOCK: f64 = 600.0;

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct AudiobookCaps {
    pub vad: bool,
    pub transcribe: bool,
    /// Plugged in, or the user said “现在就做”: the whole book may be done now (phones).
    pub whole_book_now: bool,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct AudioSpan {
    pub t0: f64,
    pub t1: f64,
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum AudiobookTask {
    /// Find speech and music in [from, to) of the whole recording (seconds).
    Vad { id: String, file: u32, from: f64, to: f64, file_offset: f64 },
    /// Transcribe these stretches, word times in the whole recording's seconds.
    Transcribe { id: String, file: u32, spans: Vec<AudioSpan>, lang: String, careful: bool, file_offset: f64 },
}

#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum AudiobookResult {
    Vad { speech: Vec<AudioSpan>, music: Vec<AudioSpan> },
    Transcribe { words: Vec<HeardWord> },
    Failed { reason: String },
    /// Not done, and not the task's fault (paused, stopped): handed back without counting.
    Returned,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct AudiobookProgress {
    pub seconds: f64,
    pub transcribed: f64,
    pub paired_with: Option<String>,
    pub match_kind: Option<MatchKind>,
    pub sentences: u32,
    pub exact: u32,
    pub spread: u32,
    pub unread: u32,
    pub done: bool,
}

/// 这本录音: each recording's own settings, synced.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct SkipSettings {
    /// 片头片尾 跳过 (or 照放).
    pub head_tail: bool,
    /// Talk in the middle not in the book: skipped (default: played).
    pub middle: bool,
    /// 章间音乐 压到 1.5 秒.
    pub shorten_chapter_gaps: bool,
    /// 人声清楚一点: low hum down, the voice up a little.
    pub clearer_voice: bool,
    /// 缩短停顿: pauses over 0.6 s cut to 0.35 s.
    pub shorten_pauses: bool,
    /// 没念的用朗读补上.
    pub fill_unread: bool,
    /// 逐词跟读: the line goes under the word being said, not across the sentence.
    pub word_follow: bool,
}

impl Default for SkipSettings {
    fn default() -> Self {
        SkipSettings { head_tail: true, middle: false, shorten_chapter_gaps: true, clearer_voice: false, shorten_pauses: false, fill_unread: false, word_follow: false }
    }
}

/// What the map says about one moment, for the player: where it is, and whether it should go
/// somewhere else.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct AudiobookMoment {
    pub hit: SyncHit,
    /// Jump here (past 片头 / 片尾 / music / a long pause); None to play on.
    pub skip_to: Option<f64>,
    /// What's being passed, when skipping or in an extra.
    pub extra: Option<ExtraSpan>,
}

/// A sentence of the e-book the recording is laid against.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct BookSentence {
    pub book: String,
    pub section: u32,
    pub sentence: u32,
}

/// Pre-indexed wrapper around `SyncMap` so 6.7–10Hz playback ticks (`audiobook_moment`,
/// `audiobook_pause_savings`, `audiobook_sentence_bounds`) run in O(log N) without allocating or
/// sorting all sentences on every tick.
pub struct IndexedSyncMap {
    pub map: std::sync::Arc<SyncMap>,
    /// Row indices sorted by `t0_ms` for `Auto | Spread | User`.
    timed: Vec<usize>,
    /// Pre-sorted long pauses `(start_s, end_s)` matching `fromlisten::long_pauses(map, 0.0)`.
    long_pauses: Vec<(f64, f64)>,
    /// Suffix sums of `(b - a - PAUSE_KEPT)` for `long_pauses[i..]`.
    pause_suffix_savings: Vec<f64>,
}

impl IndexedSyncMap {
    fn new(map: SyncMap) -> Self {
        let mut timed: Vec<usize> = (0..map.rows.len())
            .filter(|&i| matches!(map.rows[i].by, SyncBy::Auto | SyncBy::Spread | SyncBy::User))
            .collect();
        timed.sort_by_key(|&i| map.rows[i].t0_ms);
        let long_pauses = super::fromlisten::long_pauses(&map, 0.0);
        let mut pause_suffix_savings = vec![0.0; long_pauses.len() + 1];
        for i in (0..long_pauses.len()).rev() {
            let (a, b) = long_pauses[i];
            pause_suffix_savings[i] = pause_suffix_savings[i + 1] + (b - a - super::fromlisten::PAUSE_KEPT);
        }
        Self {
            map: std::sync::Arc::new(map),
            timed,
            long_pauses,
            pause_suffix_savings,
        }
    }

    fn time_to_loc(&self, t: f64) -> SyncHit {
        let ms = (t * 1000.0).max(0.0) as u32;
        if let Some(i) = self.map.extras.iter().position(|e| t >= e.t0 && t < e.t1) {
            return SyncHit::Extra { index: i as u32 };
        }
        let k = self.timed.partition_point(|&i| self.map.rows[i].t0_ms <= ms);
        if k == 0 {
            return SyncHit::Nothing;
        }
        let r = &self.map.rows[self.timed[k - 1]];
        if ms < r.t1_ms {
            let through = (ms - r.t0_ms) as f32 / (r.t1_ms - r.t0_ms).max(1) as f32;
            SyncHit::Sentence { section: r.section, sentence: r.sentence, through }
        } else {
            SyncHit::Gap { section: r.section, sentence: r.sentence }
        }
    }

    fn pause_skip_at(&self, seconds: f64) -> Option<f64> {
        let half = super::fromlisten::PAUSE_KEPT / 2.0;
        let from = (seconds - 10.0).max(0.0);
        let start = self.long_pauses.partition_point(|&(_, b)| b < from);
        for &(a, b) in &self.long_pauses[start..] {
            if a + half > seconds {
                break;
            }
            if seconds >= a + half && seconds < b {
                let to = b - half;
                if to > seconds + 0.05 {
                    return Some(to);
                }
            }
        }
        None
    }

    fn pause_savings_from(&self, seconds: f64) -> f64 {
        let from_ms = (seconds.max(0.0) * 1000.0) as u32;
        let idx = self.long_pauses.partition_point(|&(_, b)| ((b * 1000.0).round() as u32) < from_ms);
        self.pause_suffix_savings[idx]
    }
}

#[derive(Default)]
pub struct AudiobookRuntime {
    pub caps: AudiobookCaps,
    pub inflight: HashSet<String>,
    pub failures: HashMap<String, u32>,
    /// Pre-indexed maps by recording, with the stamp they were made at.
    pub derived: HashMap<String, (String, std::sync::Arc<IndexedSyncMap>)>,
    /// Cached skip settings by recording, keyed by `audiobook/<id>.skip` HLC stamp.
    pub skip_cache: HashMap<String, (String, SkipSettings)>,
    /// Cached `align/work.json` keyed by `(file_len, mtime_nanos)` so high-frequency playback
    /// calls (`audiobook_units`, `audiobook_word_time`, `audiobook_resume_at`, `audiobook_progress`)
    /// never re-parse multi-MB JSON from disk on every tick.
    work_cache: HashMap<String, (u64, u128, std::sync::Arc<Work>)>,
}

pub type AudiobookState = Mutex<AudiobookRuntime>;

/// What's kept on this device for one recording.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Work {
    /// Blocks done (start seconds).
    vad_done: Vec<u64>,
    speech: Vec<(f64, f64)>,
    music: Vec<(f64, f64)>,
    transcribed: Vec<u64>,
    words: Vec<HeardWord>,
    book: Option<String>,
    kind: Option<MatchKind>,
    /// Coarse sentences (when paired).
    coarse: Vec<SentCoarse>,
    sec_per_tok: f64,
    extras: Vec<(f64, f64, String)>,
}

fn entity(id: &str) -> String {
    format!("ab/{id}")
}

impl YuyueCore {
    fn align_dir(&self, id: &str) -> Result<PathBuf> {
        let d = self.book_dir(id)?.join("align");
        std::fs::create_dir_all(&d)?;
        Ok(d)
    }

    fn work_arc(&self, id: &str) -> Result<std::sync::Arc<Work>> {
        let p = self.book_dir(id)?.join("align").join("work.json");
        let meta = match std::fs::metadata(&p) {
            Ok(m) => m,
            Err(_) => return Ok(std::sync::Arc::new(Work::default())),
        };
        let len = meta.len();
        let mtime = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_nanos());
        if let Some((clen, cmtime, cached)) = lock(&self.audiobook).work_cache.get(id)
            && *clen == len
            && *cmtime == mtime
        {
            return Ok(cached.clone());
        }
        let loaded: Work = std::fs::read(&p).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let arc = std::sync::Arc::new(loaded);
        let mut rt = lock(&self.audiobook);
        if rt.work_cache.len() >= 4 && !rt.work_cache.contains_key(id) {
            rt.work_cache.clear();
        }
        rt.work_cache.insert(id.to_string(), (len, mtime, arc.clone()));
        Ok(arc)
    }

    fn work(&self, id: &str) -> Result<Work> {
        Ok((*self.work_arc(id)?).clone())
    }

    fn save_work(&self, id: &str, w: &Work) -> Result<()> {
        let p = self.align_dir(id)?.join("work.json");
        let bytes = serde_json::to_vec(w).map_err(|e| CoreError::Invalid { detail: e.to_string() })?;
        std::fs::write(&p, &bytes)?;
        if let Ok(meta) = std::fs::metadata(&p) {
            let len = meta.len();
            let mtime = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map_or(0, |d| d.as_nanos());
            let mut rt = lock(&self.audiobook);
            if rt.work_cache.len() >= 4 && !rt.work_cache.contains_key(id) {
                rt.work_cache.clear();
            }
            rt.work_cache.insert(id.to_string(), (len, mtime, std::sync::Arc::new(w.clone())));
        } else {
            lock(&self.audiobook).work_cache.remove(id);
        }
        Ok(())
    }

    fn file_at(&self, id: &str, t: f64) -> Result<(u32, f64)> {
        let r = self.audio_recording(id.to_string())?;
        let mut at = 0.0;
        for (i, f) in r.files.iter().enumerate() {
            if t < at + f.seconds || i + 1 == r.files.len() {
                return Ok((i as u32, at));
            }
            at += f.seconds;
        }
        Ok((0, 0.0))
    }

    fn pauses_of(w: &Work) -> Vec<SpeechPause> {
        let mut sp = w.speech.clone();
        sp.sort_by(|a, b| a.0.total_cmp(&b.0));
        sp.windows(2).filter(|p| p[1].0 - p[0].1 >= 0.15).map(|p| SpeechPause { t0: p[0].1, t1: p[1].0 }).collect()
    }

    fn lang_of_book(&self, book: &str) -> bool {
        self.manifest(book).map(|m| m.language.starts_with("zh")).unwrap_or(true)
    }

    /// Primary BCP-47 language code of a book (e.g. `"zh"`, `"en"`, `"ja"`, `"fr"`), or `"auto"`.
    fn primary_lang_of_book(&self, book: &str) -> String {
        let raw = self.manifest(book).map(|m| m.language.clone()).unwrap_or_default();
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return "auto".to_string();
        }
        trimmed
            .split(['-', '_'])
            .next()
            .unwrap_or(trimmed)
            .to_ascii_lowercase()
    }

    fn book_sections(&self, book: &str) -> Vec<Vec<String>> {
        let Ok(manifest) = self.manifest(book) else { return Vec::new() };
        let Ok(dir) = self.book_dir(book) else { return Vec::new() };
        let rules = self.rules_for(book, false).ok();
        let Ok(mut reader) = crate::book::SectionReader::open(&dir) else {
            return (0..manifest.sections.len() as u32)
                .map(|i| self.sentences(book.to_string(), i).unwrap_or_default())
                .collect();
        };
        manifest
            .sections
            .iter()
            .enumerate()
            .map(|(i, sec_info)| {
                let raw = reader.sentences(i as u32).unwrap_or_default();
                match rules.as_ref() {
                    Some(r) if !r.is_empty() => raw
                        .into_iter()
                        .enumerate()
                        .map(|(si, s)| if sec_info.is_speech_skipped(si as u32) { s } else { r.apply(&s) })
                        .collect(),
                    _ => raw,
                }
            })
            .collect()
    }

    /// Which book on the shelf the transcript reads, by a sample of it.
    fn pair(&self, id: &str, w: &mut Work) -> Result<()> {
        if w.book.is_some() || w.words.len() < 200 {
            return Ok(());
        }
        if let Some(b) = lock(&self.store).get(&entity(id), "book").ok().flatten().and_then(|v| v.as_str().map(str::to_string)) {
            w.book = Some(b);
            w.kind = Some(MatchKind::Same);
            return Ok(());
        }
        let books: Vec<String> = self.books()?.into_iter().filter(|b| matches!(b.format, BookFormat::Epub | BookFormat::Txt | BookFormat::Markdown | BookFormat::Mobi)).map(|b| b.id).collect();
        let mut best_of: Option<(String, f32, MatchKind)> = None;
        for b in books {
            let zh = self.lang_of_book(&b);
            // The first three minutes and a few minutes from the middle.
            let sample: Vec<HeardWord> = w.words.iter().filter(|x| x.t0 < 180.0).cloned().chain(w.words.iter().skip(w.words.len() / 2).take(400).cloned()).collect();
            let heard = HeardToks::build(&sample, zh);
            let bt = BookToks::build(&self.book_sections(&b), zh);
            let ix = KIndex::build(&bt.toks, super::matchbook::k_for(zh));
            if let Some((_, r, kind)) = best([&ix], &heard.toks)
                && best_of.as_ref().is_none_or(|x| r > x.1) {
                    best_of = Some((b.clone(), r, kind));
                }
        }
        if let Some((b, _, kind)) = best_of {
            lock(&self.store).set(&entity(id), "book", json!(b))?;
            w.book = Some(b);
            w.kind = Some(kind);
        }
        Ok(())
    }

    /// The coarse pass from Cohere Transcribe 2.0 word timestamps.
    fn lay_coarse(&self, id: &str, w: &mut Work) -> Result<()> {
        let Some(book) = w.book.clone() else { return Ok(()) };
        if !matches!(w.kind, Some(MatchKind::Same | MatchKind::Revised)) {
            return Ok(());
        }
        let zh = self.lang_of_book(&book);
        let bt = BookToks::build(&self.book_sections(&book), zh);
        let ht = HeardToks::build(&w.words, zh);
        let r = self.audio_recording(id.to_string())?;
        // The recording's chapters as transcript ranges.
        let mut chunks = Vec::new();
        for (i, c) in r.chapters.iter().enumerate() {
            let a = ht.at(c.start);
            let b = r.chapters.get(i + 1).map(|n| ht.at(n.start)).unwrap_or(ht.toks.len());
            if b > a {
                chunks.push((a, b));
            }
        }
        if chunks.is_empty() {
            chunks.push((0, ht.toks.len()));
        }
        let c: Coarse = coarse(&bt, &ht, &chunks, zh);
        w.extras = c.extras.iter().map(|e| {
            let text = e.text.split('-').filter_map(|x| x.parse::<usize>().ok()).collect::<Vec<_>>();
            let words = match text.as_slice() {
                [a, b] => w.words[*a..=*b].iter().map(|x| x.text.as_str()).collect::<Vec<_>>().join(if zh { "" } else { " " }),
                _ => String::new(),
            };
            (e.t0, e.t1, words)
        }).collect();
        w.sec_per_tok = c.sec_per_tok;
        w.coarse = c.sentences;
        Ok(())
    }

    /// Grades and keeps the map.
    fn finish(&self, id: &str, w: &Work) -> Result<SyncMap> {
        let book = w.book.clone().unwrap_or_default();
        let pauses = Self::pauses_of(w);
        let zh = self.lang_of_book(&book);
        let bt = BookToks::build(&self.book_sections(&book), zh);
        let sounds: Vec<u32> = bt.sentences.iter().map(|s| s.3 - s.2).collect();
        // Snap each aligned sentence's start (from word timestamps) into its preceding VAD pause.
        let mut refined: Vec<Option<(Refined, bool)>> = vec![None; w.coarse.len()];
        let mut prev_end: Option<f64> = None;
        for (i, c) in w.coarse.iter().enumerate() {
            if c.class != Class::Aligned || c.t0 < 0.0 {
                continue;
            }
            let mut r = Refined { index: i as u32, t0: c.t0, t1: c.t1, score: f32::NAN, units: Vec::new() };
            let (e, s, found) = snap(prev_end.unwrap_or(r.t0), r.t0, &pauses);
            if prev_end.is_some() && found
                && let Some(Some(last)) = refined.iter_mut().rev().find(|x| x.is_some())
            {
                last.0.t1 = last.0.t1.min(e.max(last.0.t0));
            }
            r.t0 = s;
            prev_end = Some(r.t1);
            refined[i] = Some((r, found));
        }
        let pins: Vec<(u32, f64)> = self.pins(id).into_iter().filter_map(|(sec, sen, t)| w.coarse.iter().position(|c| c.section == sec && c.sentence == sen).map(|i| (i as u32, t))).collect();
        let g = grade(&w.coarse, &refined, &sounds, w.sec_per_tok.max(0.05), &pins);
        let rec = self.audio_recording(id.to_string())?;
        let first = g.iter().filter(|x| matches!(x.by, SyncBy::Auto | SyncBy::User | SyncBy::Spread)).map(|x| x.t0).fold(f64::MAX, f64::min);
        let last = g.iter().filter(|x| matches!(x.by, SyncBy::Auto | SyncBy::User | SyncBy::Spread)).map(|x| x.t1).fold(0.0, f64::max);
        // Before the book's first sentence (by its middle: the edges are a breath either way) is
        // 片头, from the very start; after the last is 片尾, to the very end.
        let mut extras: Vec<ExtraSpan> = w
            .extras
            .iter()
            .map(|(a, b, t)| {
                let mid = (a + b) / 2.0;
                let place = if mid <= first { ExtraPlace::Head } else if mid >= last { ExtraPlace::Tail } else { ExtraPlace::Middle };
                let (t0, t1) = match place {
                    ExtraPlace::Head => (0.0, b.min(first - 0.05).max(0.0)),
                    ExtraPlace::Tail => (a.max(last + 0.05), rec.seconds.max(*b)),
                    _ => (*a, *b),
                };
                ExtraSpan { t0, t1, kind: ExtraKind::Speech, place, text: Some(t.clone()) }
            })
            .collect();
        // Loud stretches the transcriber heard no words in: music.
        let mut music = w.music.clone();
        let mut speech = w.speech.clone();
        speech.sort_by(|a, b| a.0.total_cmp(&b.0));
        let starts: Vec<f64> = w.words.iter().map(|x| x.t0).collect();
        music.extend(super::vad::music_of(&speech, &starts));
        for (a, b) in &music {
            let place = if *b <= first + 1.0 { ExtraPlace::Head } else if *a >= last - 1.0 { ExtraPlace::Tail } else if b - a >= 4.0 && rec.chapters.iter().any(|c| (c.start - a).abs() < 10.0 || (c.start - b).abs() < 10.0) { ExtraPlace::ChapterGap } else { continue };
            extras.push(ExtraSpan { t0: *a, t1: *b, kind: ExtraKind::Music, place, text: None });
        }
        if first > 1.0 && first < f64::MAX && !extras.iter().any(|e| e.place == ExtraPlace::Head) {
            extras.push(ExtraSpan { t0: 0.0, t1: first - 0.2, kind: ExtraKind::Speech, place: ExtraPlace::Head, text: None });
        }
        // Confirmed book sentences aren't talk outside it: trim any overlapping extra span.
        let heard: Vec<(f64, f64)> = g
            .iter()
            .filter(|x| matches!(x.by, SyncBy::Auto | SyncBy::User))
            .map(|x| (x.t0, x.t1))
            .collect();
        for e in extras.iter_mut().filter(|e| e.kind == ExtraKind::Speech) {
            for &(a, b) in &heard {
                if a < e.t1 && b > e.t0 {
                    if a - e.t0 >= e.t1 - b { e.t1 = a - 0.05 } else { e.t0 = b + 0.05 }
                }
            }
        }
        extras.retain(|e| e.t1 - e.t0 > 0.3);
        extras.sort_by(|a, b| a.t0.total_cmp(&b.t0));
        let chapters = rec.chapters.iter().map(|c| SyncChapter { title: c.title.clone().unwrap_or_default(), t0: c.start, book_section: g.iter().filter(|x| matches!(x.by, SyncBy::Auto | SyncBy::User) && x.t0 >= c.start).min_by(|a, b| a.t0.total_cmp(&b.t0)).map(|x| x.section) }).collect();
        let m = SyncMap::from_graded(id, &book, w.kind.unwrap_or(MatchKind::Same), rec.files.iter().map(|f| f.seconds).collect(), &g, extras, chapters, &format!("{ALIGNER}:{}", self.text_digest(&book)));
        self.save_map(id, &m)?;
        Ok(m)
    }

    fn text_digest(&self, book: &str) -> String {
        let mut h = blake3::Hasher::new();
        for s in self.book_sections(book) {
            for t in s {
                h.update(t.as_bytes());
            }
        }
        h.finalize().to_hex()[..12].to_string()
    }

    fn save_map(&self, id: &str, m: &SyncMap) -> Result<()> {
        let packed = base64::engine::general_purpose::STANDARD.encode(m.pack());
        lock(&self.store).set(&entity(id), "map", json!(packed))
    }

    /// Several pins at once (微调 saves a chapter's moved sentences together); the map is made
    /// again once, and only when one of them is new or moved.
    pub(crate) fn audiobook_pin_many(&self, book_id: &str, new: &[(u32, u32, f64)]) -> Result<()> {
        let mut pins = self.pins(book_id);
        let mut changed = false;
        for &(section, sentence, seconds) in new {
            if pins.iter().any(|p| p.0 == section && p.1 == sentence && (p.2 - seconds).abs() < 0.001) {
                continue;
            }
            pins.retain(|p| !(p.0 == section && p.1 == sentence));
            pins.push((section, sentence, seconds));
            changed = true;
        }
        if !changed {
            return Ok(());
        }
        lock(&self.store).set(&entity(book_id), "pins", serde_json::to_value(&pins).unwrap_or(Value::Null))?;
        // Made again where the recording is; elsewhere the pins wait for it.
        if let Ok(w) = self.work(book_id)
            && !w.coarse.is_empty() {
                self.finish(book_id, &w)?;
            }
        Ok(())
    }

    fn pins(&self, id: &str) -> Vec<(u32, u32, f64)> {
        self.read_store()
            .ok()
            .and_then(|s| s.get(&entity(id), "pins").ok().flatten())
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default()
    }

    /// The new pipeline's map, when it has made one.
    fn stored_map(&self, id: &str) -> Result<Option<SyncMap>> {
        let v = self.read_store()?.get(&entity(id), "map")?;
        Ok(v.and_then(|v| v.as_str().map(str::to_string)).and_then(|s| base64::engine::general_purpose::STANDARD.decode(s).ok()).and_then(|b| SyncMap::unpack(&b)))
    }

    /// The map the player and the page go by: the new pipeline's, else today's lay-out graded.
    /// Kept between calls (the player asks several times a second) until either changes.
    fn indexed_map_of(&self, id: &str) -> Result<Option<std::sync::Arc<IndexedSyncMap>>> {
        let stamp = {
            let store = self.read_store()?;
            let ent = entity(id);
            format!(
                "{}|{}|{}",
                store.stamp_of(&ent, "map")?.unwrap_or_default(),
                store.stamp_of(&ent, "book")?.unwrap_or_default(),
                store.last_stamp(&format!("listen/{id}"))?.unwrap_or_default(),
            )
        };
        if let Some((s, m)) = lock(&self.audiobook).derived.get(id)
            && *s == stamp {
                return Ok(Some(m.clone()));
            }
        let map = match self.stored_map(id)? {
            Some(m) => Some(m),
            None => self.listening(id.to_string())?.filter(|l| !l.sentences.is_empty()).map(|l| {
                let rec = self.audio_recording(id.to_string()).ok();
                let total = rec.as_ref().map(|r| r.seconds).filter(|t| *t > 0.0).unwrap_or(l.through);
                let chapters: Vec<(String, f64)> = rec.map(|r| r.chapters.iter().map(|c| (c.title.clone().unwrap_or_default(), c.start)).collect()).unwrap_or_default();
                // Lengths in letters, a chapter read at a time.
                let mut lens: HashMap<u32, Vec<u32>> = HashMap::new();
                for x in &l.sentences {
                    lens.entry(x.section).or_insert_with(|| {
                        self.sentences(l.book.clone(), x.section).unwrap_or_default().iter().map(|t| t.chars().filter(|c| c.is_alphanumeric()).count().max(1) as u32).collect()
                    });
                }
                super::fromlisten::map_of(&l, total, &chapters, &|sec, n| lens.get(&sec).and_then(|v| v.get(n as usize)).copied().unwrap_or(10))
            }),
        };
        let Some(map) = map else { return Ok(None) };
        let indexed = std::sync::Arc::new(IndexedSyncMap::new(map));
        lock(&self.audiobook).derived.insert(id.to_string(), (stamp, indexed.clone()));
        Ok(Some(indexed))
    }

    pub(crate) fn map_of(&self, id: &str) -> Result<Option<std::sync::Arc<SyncMap>>> {
        Ok(self.indexed_map_of(id)?.map(|im| im.map.clone()))
    }

    fn claim(&self, id: String) -> bool {
        let mut rt = lock(&self.audiobook);
        if rt.inflight.contains(&id) || rt.failures.get(&id).copied().unwrap_or(0) >= 3 {
            return false;
        }
        rt.inflight.insert(id);
        true
    }

    pub(crate) fn audiobook_loc_to_time(&self, book_id: &str, section: u32, sentence: u32) -> Result<Option<f64>> {
        Ok(self.map_of(book_id)?.and_then(|m| m.loc_to_time(section, sentence)))
    }

    /// 划线搬家: the highlights (and their thoughts) on `from` (a 文字版) moved to the same words in
    /// `to` (the real e-book), found by reading; the ones whose place isn't sure stay on the 文字版.
    pub(crate) fn audiobook_move_marks(&self, from: &str, to: &str) -> Result<MarksMoved> {
        let to_n = self.manifest(to)?.sections.len() as u32;
        let to_dir = self.book_dir(to)?;
        let sections: Vec<Vec<String>> = match crate::book::SectionReader::open(&to_dir) {
            Ok(mut reader) => (0..to_n).map(|i| reader.sentences(i).unwrap_or_default()).collect(),
            Err(_) => vec![Vec::new(); to_n as usize],
        };
        let from_n = self.manifest(from)?.sections.len().max(1) as f64;
        let chinese = self.lang_of_book(to);
        let mut out = MarksMoved { moved: 0, left: 0 };
        for m in self.marks(from.to_string())? {
            let near = (m.section as f64 + 0.5) / from_n;
            let Some((sec, (s0, o0), (s1, o1))) = super::textbook::find_words(&m.text, &sections, chinese, Some(near)) else {
                out.left += 1;
                continue;
            };
            // The words as the real book has them.
            let ss = &sections[sec as usize];
            let text: String = (s0..=s1)
                .map(|k| {
                    let t: Vec<char> = ss[k as usize].chars().collect();
                    let a = if k == s0 { o0 as usize } else { 0 };
                    let b = if k == s1 { (o1 as usize).min(t.len()) } else { t.len() };
                    t[a.min(b)..b].iter().collect::<String>()
                })
                .collect();
            let p = |s, o| crate::notes::TextPoint { sentence: s, offset: o };
            if self.add_mark(to.to_string(), sec, p(s0, o0), p(s1, o1), text, m.style, m.note.clone()).is_ok() {
                self.delete_mark(from.to_string(), m.id)?;
                out.moved += 1;
            } else {
                out.left += 1;
            }
        }
        lock(&self.store).set(&format!("textversion/{from}"), "marks_left", json!(out.left))?;
        Ok(out)
    }

    /// A book that carries its own reading (EPUB 3 Media Overlays): the recording out of it onto
    /// the shelf as an 有声书, laid against the book by the package's own times. Returns the
    /// recording's id, or None when the book has no overlays. Called when an EPUB comes in.
    pub(crate) fn audiobook_import_overlays(&self, book_id: String) -> Result<Option<String>> {
        let epub = std::path::PathBuf::from(self.original_file(book_id.clone())?);
        let Some(o) = super::overlay::read(&epub) else { return Ok(None) };
        let dir = std::env::temp_dir().join(format!("yuyue-overlay-{book_id}"));
        let Some(files) = super::overlay::extract_audio(&epub, &o, &dir) else { return Ok(None) };
        let m = self.manifest(&book_id)?;
        let rec = self.import_audiobook(crate::audio::AudioImport {
            files: files.iter().map(|(p, s)| crate::audio::AudioFile { path: p.to_string_lossy().into_owned(), seconds: *s }).collect(),
            title: m.title.clone(),
            authors: m.authors.clone(),
            marks: Vec::new(),
            cover: None,
        })?;
        let _ = std::fs::remove_dir_all(&dir);
        // Each file's start in the whole recording.
        let mut starts: HashMap<String, f64> = HashMap::new();
        let mut at = 0.0;
        for (a, (_, s)) in o.audio.iter().zip(&files) {
            starts.insert(a.clone(), at);
            at += s;
        }
        // Each par on its sentence via a single-pass fragment index (O(HTML + P)).
        let dir = self.book_dir(&book_id)?;
        let sections: Vec<String> = match crate::book::SectionReader::open(&dir) {
            Ok(mut reader) => (0..m.sections.len())
                .map(|i| reader.html(i as u32).unwrap_or_default())
                .collect(),
            Err(_) => vec![String::new(); m.sections.len()],
        };
        let frag_index = super::overlay::build_index(&sections);
        let mut placed: Vec<(u32, u32, f64, f64)> = o
            .pars
            .iter()
            .filter_map(|(_, frag, a, b, e)| {
                let &(sec, sen) = frag_index.get(frag.as_str())?;
                let off = starts.get(a).copied().unwrap_or(0.0);
                Some((sec, sen, off + b, off + e))
            })
            .collect();
        placed.sort_by(|x, y| (x.0, x.1).cmp(&(y.0, y.1)).then(x.2.total_cmp(&y.2)));
        placed.dedup_by(|a, b| a.0 == b.0 && a.1 == b.1);
        // A par running over several sentences: its time shared out by length among them.
        // Cache `sentences` per section (`placed` is already sorted by `sec`).
        let mut graded = Vec::new();
        let mut cached_sec: Option<u32> = None;
        let mut texts: Vec<String> = Vec::new();
        for (i, &(sec, sen, t0, t1)) in placed.iter().enumerate() {
            if cached_sec != Some(sec) {
                texts = self.sentences(book_id.clone(), sec).unwrap_or_default();
                cached_sec = Some(sec);
            }
            let upto = placed.get(i + 1).filter(|n| n.0 == sec).map(|n| n.1).unwrap_or(sen + 1).max(sen + 1).min(texts.len() as u32);
            let lens: Vec<f64> = (sen..upto).map(|k| texts.get(k as usize).map(|t| t.chars().count().max(1)).unwrap_or(1) as f64).collect();
            let total: f64 = lens.iter().sum();
            let mut t = t0;
            for (j, l) in lens.iter().enumerate() {
                let d = (t1 - t0) * l / total;
                graded.push(super::grade::Graded { section: sec, sentence: sen + j as u32, t0: t, t1: t + d, by: if lens.len() == 1 { SyncBy::Auto } else { SyncBy::Spread }, conf: 1.0, no_gap: false });
                t += d;
            }
        }
        if graded.is_empty() {
            return Ok(Some(rec.id));
        }
        let map = SyncMap::from_graded(&rec.id, &book_id, MatchKind::Imported, files.iter().map(|f| f.1).collect(), &graded, Vec::new(), Vec::new(), &format!("{ALIGNER}:imported"));
        self.save_map(&rec.id, &map)?;
        lock(&self.store).set(&entity(&rec.id), "book", json!(book_id))?;
        // The apps' own record of where each sentence is, as another device would have left it.
        let through = files.iter().map(|f| f.1).sum();
        self.save_listening(crate::listening::Listening {
            recording: rec.id.clone(),
            book: book_id,
            sentences: graded.iter().map(|g| crate::listening::ListenSentence { section: g.section, sentence: g.sentence, start: g.t0, end: g.t1, heard: 1.0, adjusted: false }).collect(),
            sections: Vec::new(),
            intro: 0.0,
            through,
            intro_skipped: false,
            made_ms: Some(0),
            took: Some(0.0),
        })?;
        Ok(Some(rec.id))
    }
}

#[uniffi::export]
impl YuyueCore {
    pub fn audiobook_set_caps(&self, caps: AudiobookCaps) {
        lock(&self.audiobook).caps = caps;
    }

    /// The next piece of work for a recording, nearest `focus` (seconds) first.
    pub fn audiobook_next_task(&self, book_id: String, focus: Option<f64>) -> Result<Option<AudiobookTask>> {
        let caps = lock(&self.audiobook).caps.clone();
        let rec = self.audio_recording(book_id.clone())?;
        let w = self.work_arc(&book_id)?;
        if self.stored_map(&book_id)?.is_some() {
            return Ok(None);
        }
        let total = rec.seconds;
        let nblocks = (total / BLOCK).ceil() as u64;
        let focus_block = (focus.unwrap_or(0.0) / BLOCK) as u64;
        // The block being listened to and the two after it, then the rest in order — all of it
        // only when the device may (plugged in, or asked).
        let mut order: Vec<u64> = (focus_block..(focus_block + 3).min(nblocks)).collect();
        if caps.whole_book_now {
            let rest: Vec<u64> = (0..nblocks).filter(|b| !order.contains(b)).collect();
            order.extend(rest);
        }
        let lang = w
            .book
            .as_deref()
            .map(|b| self.primary_lang_of_book(b))
            .unwrap_or_else(|| "auto".to_string());
        for b in &order {
            let from = *b as f64 * BLOCK;
            let to = (from + BLOCK).min(total);
            let (file, offset) = self.file_at(&book_id, from)?;
            if caps.vad && !w.vad_done.contains(b) {
                let id = format!("vad:{book_id}:{b}");
                if self.claim(id.clone()) {
                    return Ok(Some(AudiobookTask::Vad { id, file, from, to, file_offset: offset }));
                }
            }
            if caps.transcribe && !w.transcribed.contains(b) && (w.vad_done.contains(b) || !caps.vad) {
                let spans: Vec<AudioSpan> = if caps.vad { speech_units(&w.speech, from, to) } else { vec![AudioSpan { t0: from, t1: to }] };
                let id = format!("asr:{book_id}:{b}");
                if self.claim(id.clone()) {
                    return Ok(Some(AudiobookTask::Transcribe { id, file, spans, lang: lang.clone(), careful: false, file_offset: offset }));
                }
            }
        }
        Ok(None)
    }

    pub fn audiobook_submit(&self, book_id: String, task_id: String, result: AudiobookResult) -> Result<AudiobookProgress> {
        lock(&self.audiobook).inflight.remove(&task_id);
        let mut w = self.work(&book_id)?;
        let parts: Vec<&str> = task_id.split(':').collect();
        let n: u64 = parts.get(2).and_then(|x| x.parse().ok()).unwrap_or(0);
        match (parts.first().copied(), result) {
            (_, AudiobookResult::Returned) => {}
            (_, AudiobookResult::Failed { .. }) => {
                *lock(&self.audiobook).failures.entry(task_id).or_default() += 1;
            }
            (Some("vad"), AudiobookResult::Vad { speech, music }) => {
                w.speech.extend(speech.iter().map(|s| (s.t0, s.t1)));
                w.music.extend(music.iter().map(|s| (s.t0, s.t1)));
                if !w.vad_done.contains(&n) {
                    w.vad_done.push(n);
                }
            }
            (Some("asr"), AudiobookResult::Transcribe { words }) => {
                let from = n as f64 * BLOCK;
                w.words.retain(|x| x.t0 < from || x.t0 >= from + BLOCK);
                w.words.extend(words);
                w.words.sort_by(|a, b| a.t0.total_cmp(&b.t0));
                if !w.transcribed.contains(&n) {
                    w.transcribed.push(n);
                }
                self.pair(&book_id, &mut w)?;
                self.lay_coarse(&book_id, &mut w)?;
            }
            _ => {}
        }
        let rec = self.audio_recording(book_id.clone())?;
        let all_heard = w.transcribed.len() as u64 >= (rec.seconds / BLOCK).ceil() as u64;
        if all_heard && rec.chapters.len() <= 1 {
            let spoken = super::import::spoken_chapters(&w.words);
            if spoken.len() >= 2 {
                let _ = self.set_inferred_chapters(&book_id, &spoken);
            }
        }
        if all_heard && w.book.is_some() {
            self.finish(&book_id, &w)?;
        }
        self.save_work(&book_id, &w)?;
        self.audiobook_progress(book_id)
    }

    pub fn audiobook_progress(&self, book_id: String) -> Result<AudiobookProgress> {
        let rec = self.audio_recording(book_id.clone())?;
        let w = self.work_arc(&book_id)?;
        let map = self.map_of(&book_id)?;
        let count = |b: SyncBy| map.as_ref().map(|m| m.rows.iter().filter(|r| r.by == b).count() as u32).unwrap_or(0);
        Ok(AudiobookProgress {
            seconds: rec.seconds,
            transcribed: (w.transcribed.len() as f64 * BLOCK).min(rec.seconds),
            paired_with: w.book.clone(),
            match_kind: w.kind,
            sentences: w.coarse.len() as u32,
            exact: count(SyncBy::Auto) + count(SyncBy::User),
            spread: count(SyncBy::Spread),
            unread: count(SyncBy::Unread) + w.coarse.iter().filter(|c| c.class == Class::Unread).count() as u32 * map.is_none() as u32,
            done: self.stored_map(&book_id)?.is_some(),
        })
    }

    /// The map, from this device or another: the new pipeline's when it has made one, else
    /// today's lay-out graded the same way.
    pub fn audiobook_map(&self, book_id: String) -> Result<Option<SyncMap>> {
        Ok(self.map_of(&book_id)?.map(|m| (*m).clone()))
    }

    /// What's in the recording and not in the book.
    pub fn audiobook_extras(&self, book_id: String) -> Result<Vec<ExtraSpan>> {
        Ok(self.map_of(&book_id)?.map(|m| m.extras.clone()).unwrap_or_default())
    }

    /// Everything the player asks each tick: where `seconds` is, and where to go instead under
    /// this recording's settings.
    pub fn audiobook_moment(&self, book_id: String, seconds: f64) -> Result<AudiobookMoment> {
        let Some(indexed) = self.indexed_map_of(&book_id)? else {
            return Ok(AudiobookMoment { hit: SyncHit::Nothing, skip_to: None, extra: None });
        };
        let s = self.audiobook_skip_settings(book_id)?;
        let hit = indexed.time_to_loc(seconds);
        let extra = match &hit {
            SyncHit::Extra { index } => indexed.map.extras.get(*index as usize).cloned(),
            _ => None,
        };
        let mut skip_to = extra.as_ref().and_then(|e| skip_past(e, seconds, &s));
        if skip_to.is_none() && s.shorten_pauses {
            skip_to = indexed.pause_skip_at(seconds);
        }
        Ok(AudiobookMoment { hit, skip_to, extra })
    }

    /// Seconds 缩短停顿 would save from `seconds` to the end.
    pub fn audiobook_pause_savings(&self, book_id: String, seconds: f64) -> Result<f64> {
        Ok(self.indexed_map_of(&book_id)?.map(|im| im.pause_savings_from(seconds)).unwrap_or(0.0))
    }

    /// 这本已经省了…: seconds 缩短停顿 has saved on this recording so far.
    pub fn audiobook_saved(&self, book_id: String) -> Result<f64> {
        Ok(lock(&self.store).get(&entity(&book_id), "saved")?.and_then(|v| v.as_f64()).unwrap_or(0.0))
    }

    pub fn audiobook_add_saved(&self, book_id: String, seconds: f64) -> Result<()> {
        let have = self.audiobook_saved(book_id.clone())?;
        lock(&self.store).set(&entity(&book_id), "saved", json!(((have + seconds.max(0.0)) * 10.0).round() / 10.0))
    }

    /// 书签键 划线: the sentence just heard at `seconds` (0.8 s back, so a press as a sentence
    /// ends takes that one), in the e-book.
    pub fn audiobook_heard_sentence(&self, book_id: String, seconds: f64) -> Result<Option<BookSentence>> {
        let Some(m) = self.map_of(&book_id)? else { return Ok(None) };
        Ok(match m.time_to_loc((seconds - 0.8).max(0.0)) {
            SyncHit::Sentence { section, sentence, .. } | SyncHit::Gap { section, sentence } => Some(BookSentence { book: m.book_id.clone(), section, sentence }),
            _ => None,
        })
    }

    /// The previous or next sentence from `seconds`; None without a map (the app steps 15 s).
    pub fn audiobook_step(&self, book_id: String, seconds: f64, forward: bool) -> Result<Option<f64>> {
        Ok(self.map_of(&book_id)?.and_then(|m| m.step(seconds, forward)))
    }

    pub fn audiobook_sentence_bounds(&self, book_id: String, seconds: f64) -> Result<Option<AudioSpan>> {
        Ok(self.map_of(&book_id)?.and_then(|m| m.sentence_bounds(seconds)).map(|(t0, t1)| AudioSpan { t0, t1 }))
    }

    /// Where to play from after a pause of `paused` seconds at `seconds`.
    pub fn audiobook_resume_at(&self, book_id: String, seconds: f64, paused: f64) -> Result<f64> {
        let map = self.map_of(&book_id)?;
        let w = self.work_arc(&book_id)?;
        let pauses = Self::pauses_of(&w);
        // Paragraphs: the first sentence after a long pause in the recording stands for one.
        let para = |s: u32, n: u32| -> (u32, u32) {
            let Some(m) = &map else { return (s, n) };
            let rows: Vec<_> = m.rows.iter().filter(|r| r.section == s && r.sentence <= n).collect();
            for pair in rows.windows(2).rev() {
                if pair[1].t0_ms.saturating_sub(pair[0].t1_ms) >= 900 {
                    return (s, pair[1].sentence);
                }
            }
            (s, rows.first().map(|r| r.sentence).unwrap_or(n))
        };
        Ok(resume_at(seconds, paused, map.as_deref(), &pauses, &para))
    }

    /// “从这里对准”: this sentence starts at this moment. Kept through every recompute.
    pub fn audiobook_pin(&self, book_id: String, section: u32, sentence: u32, seconds: f64) -> Result<()> {
        self.audiobook_pin_many(&book_id, &[(section, sentence, seconds)])
    }

    /// Pairs a recording with a book by hand (or None to unpair); the work starts over. Paired
    /// away from its 文字版 to a real e-book, the 文字版's highlights go along (划线搬家).
    pub fn audiobook_pair(&self, book_id: String, with: Option<String>) -> Result<()> {
        let was = lock(&self.store).get(&entity(&book_id), "book").ok().flatten().and_then(|v| v.as_str().map(str::to_string));
        if let (Some(old), Some(new)) = (&was, &with)
            && old != new && self.audiobook_is_text_version(old.clone()) && !self.audiobook_is_text_version(new.clone()) {
                let _ = self.audiobook_move_marks(old, new);
            }
        lock(&self.store).set(&entity(&book_id), "book", with.clone().map(Value::from).unwrap_or(Value::Null))?;
        lock(&self.store).set(&entity(&book_id), "map", Value::Null)?;
        let mut w = self.work(&book_id)?;
        w.book = with;
        w.kind = w.book.as_ref().map(|_| MatchKind::Same);
        self.lay_coarse(&book_id, &mut w)?;
        self.save_work(&book_id, &w)
    }

    pub fn audiobook_skip_settings(&self, book_id: String) -> Result<SkipSettings> {
        let stamp = self.read_store()?.stamp_of(&entity(&book_id), "skip")?.unwrap_or_default();
        if let Some((cached_stamp, cached)) = lock(&self.audiobook).skip_cache.get(&book_id)
            && *cached_stamp == stamp
        {
            return Ok(cached.clone());
        }
        let val: SkipSettings = self
            .read_store()?
            .get(&entity(&book_id), "skip")?
            .and_then(|v| serde_json::from_value(v).ok())
            .unwrap_or_default();
        lock(&self.audiobook).skip_cache.insert(book_id, (stamp, val.clone()));
        Ok(val)
    }

    pub fn audiobook_set_skip_settings(&self, book_id: String, s: SkipSettings) -> Result<()> {
        lock(&self.store).set(&entity(&book_id), "skip", serde_json::to_value(&s).unwrap_or(Value::Null))?;
        lock(&self.audiobook).skip_cache.remove(&book_id);
        Ok(())
    }

    /// 人声检测 on the app's measure of loudness: `levels` in dB, `frame_seconds` apart, from
    /// `from` seconds into the recording. The app hands the answer back as the Vad result.
    pub fn audiobook_speech(&self, levels: Vec<f32>, frame_seconds: f64, from: f64) -> Vec<AudioSpan> {
        super::vad::speech(&levels, frame_seconds, from)
    }

    /// Aligns a book's sentences against transcribed `words` (from Cohere Transcribe 2.0 or system
    /// ASR) and optional VAD `pauses` (falls back to inter-word gaps ≥ 0.15 s when empty), returning
    /// graded sentence/section `Alignment` timings. Used for incremental per-file audiobook pairing
    /// across all 14+ languages with zero MMS dependency.
    pub fn audiobook_align_words(&self, book_id: String, words: Vec<HeardWord>, pauses: Vec<AudioSpan>) -> Result<crate::align::Alignment> {
        let zh = self.lang_of_book(&book_id);
        let sections_text = self.book_sections(&book_id);
        let bt = BookToks::build(&sections_text, zh);
        let ht = HeardToks::build(&words, zh);
        let c = coarse(&bt, &ht, &[(0, ht.toks.len())], zh);
        let sounds: Vec<u32> = bt.sentences.iter().map(|s| s.3 - s.2).collect();
        let pause_list: Vec<SpeechPause> = if pauses.is_empty() {
            words
                .windows(2)
                .filter(|w| w[1].t0 - w[0].t1 >= 0.15)
                .map(|w| SpeechPause { t0: w[0].t1, t1: w[1].t0 })
                .collect()
        } else {
            let mut ps: Vec<SpeechPause> = pauses.into_iter().map(|p| SpeechPause { t0: p.t0, t1: p.t1 }).collect();
            ps.sort_by(|a, b| a.t0.total_cmp(&b.t0));
            ps
        };
        let mut refined: Vec<Option<(Refined, bool)>> = vec![None; c.sentences.len()];
        let mut prev_end: Option<f64> = None;
        for (i, s) in c.sentences.iter().enumerate() {
            if s.class != Class::Aligned || s.t0 < 0.0 {
                continue;
            }
            let mut r = Refined { index: i as u32, t0: s.t0, t1: s.t1, score: f32::NAN, units: Vec::new() };
            let (e, snapped_start, found) = snap(prev_end.unwrap_or(r.t0), r.t0, &pause_list);
            if prev_end.is_some() && found
                && let Some(Some(last)) = refined.iter_mut().rev().find(|x| x.is_some())
            {
                last.0.t1 = last.0.t1.min(e.max(last.0.t0));
            }
            r.t0 = snapped_start;
            prev_end = Some(r.t1);
            refined[i] = Some((r, found));
        }
        let g = grade(&c.sentences, &refined, &sounds, c.sec_per_tok.max(0.05), &[]);
        let sentences: Vec<crate::align::SentenceTime> = g
            .iter()
            .map(|x| {
                if x.by == SyncBy::Unread || x.t0 < 0.0 || x.t1 <= x.t0 {
                    crate::align::SentenceTime {
                        section: x.section,
                        sentence: x.sentence,
                        start: -1.0,
                        end: -1.0,
                        heard: 0.0,
                    }
                } else {
                    crate::align::SentenceTime {
                        section: x.section,
                        sentence: x.sentence,
                        start: x.t0,
                        end: x.t1,
                        heard: x.conf.clamp(0.0, 1.0),
                    }
                }
            })
            .collect();
        let intro = sentences.iter().filter(|t| t.start >= 0.0).map(|t| t.start).fold(f64::MAX, f64::min);
        let intro = if intro == f64::MAX { 0.0 } else { intro };
        let mut by_sec: HashMap<u32, (u32, f32, u32, u32, u32)> = HashMap::new();
        for (idx, t) in sentences.iter().enumerate() {
            let e = by_sec.entry(t.section).or_insert((0, 0.0, 0, 0, 0));
            e.0 += 1;
            if sounds.get(idx).copied().unwrap_or(0) > 0 {
                e.1 += t.heard;
                e.2 += 1;
                if t.start < 0.0 {
                    e.3 += 1;
                } else if t.heard < crate::align::UNSURE_BELOW {
                    e.4 += 1;
                }
            }
        }
        let sections: Vec<crate::align::SectionFit> = (0..sections_text.len() as u32)
            .map(|sec| {
                let (count, heard_sum, worded, missing, unsure) = by_sec.get(&sec).copied().unwrap_or((0, 0.0, 0, 0, 0));
                crate::align::SectionFit {
                    section: sec,
                    sentences: count,
                    heard: if worded == 0 { 1.0 } else { heard_sum / worded as f32 },
                    missing,
                    unsure,
                }
            })
            .collect();
        Ok(crate::align::Alignment {
            sentences,
            sections,
            intro,
            unit_seconds: c.sec_per_tok.max(0.05),
        })
    }

    /// 字级时间: when each character (Chinese) or word (other languages) of a sentence is read,
    /// derived from Cohere Transcribe 2.0 word timestamps (`work.words`) and bounded by the
    /// sentence's aligned time span. For 搜索 to jump to a word, 点一个词从这里念, and 逐词跟读.
    pub fn audiobook_units(&self, book_id: String, section: u32, sentence: u32) -> Result<Vec<UnitTime>> {
        let w = self.work_arc(&book_id)?;
        let map = self.map_of(&book_id)?;
        let (book, t0, t1) = if let Some(m) = map.as_ref()
            && let Some(row) = m
                .rows
                .iter()
                .find(|r| r.section == section && r.sentence == sentence && r.by != SyncBy::Unread && r.t1_ms > r.t0_ms)
        {
            (m.book_id.clone(), row.t0_ms as f64 / 1000.0, row.t1_ms as f64 / 1000.0)
        } else if let Some(c) = w
            .coarse
            .iter()
            .find(|c| c.section == section && c.sentence == sentence && c.class != Class::Unread && c.t0 >= 0.0 && c.t1 > c.t0)
            && let Some(book) = w.book.clone()
        {
            (book, c.t0, c.t1)
        } else {
            return Ok(Vec::new());
        };
        let zh = self.lang_of_book(&book);
        let text = self.sentences(book, section)?.into_iter().nth(sentence as usize).unwrap_or_default();
        Ok(sentence_unit_times(&text, zh, &w.words, t0, t1)
            .into_iter()
            .map(|(at, seconds)| UnitTime { at, seconds })
            .collect())
    }

    /// Where the word at character `at` of a sentence is read: its own time when the fine pass
    /// placed it, else the sentence's start.
    pub fn audiobook_word_time(&self, book_id: String, section: u32, sentence: u32, at: u32) -> Result<Option<f64>> {
        let units = self.audiobook_units(book_id.clone(), section, sentence)?;
        // The sentence's first word: the sentence's own start (its breath already left in).
        if let Some(i) = units.iter().rposition(|u| u.at <= at)
            && i > 0 {
                // A breath before the word's first sound, so its consonant isn't cut; never
                // into the word before.
                return Ok(Some((units[i].seconds - WORD_LEAD).max(units[i - 1].seconds)));
            }
        self.audiobook_loc_to_time(&book_id, section, sentence)
    }

    /// 导出带朗读时间的电子书: the e-book this recording is laid against, with the recording and
    /// each sentence's time, as an EPUB 3 (Media Overlays) at `out`. Spread sentences go as one
    /// stretch, not as times they don't have.
    pub fn audiobook_export_epub(&self, book_id: String, out: String) -> Result<()> {
        let Some(map) = self.map_of(&book_id)? else { return Err(CoreError::not_found("map")) };
        let book = map.book_id.clone();
        let m = self.manifest(&book)?;
        let dir = self.book_dir(&book)?;
        let mut sections = Vec::new();
        let mut resources: Vec<(String, Vec<u8>)> = Vec::new();
        if let Ok(mut reader) = crate::book::SectionReader::open(&dir) {
            for (i, info) in m.sections.iter().enumerate() {
                let Ok(html) = reader.html(i as u32) else { continue };
                // Pictures and the like the section points at, by their path under r/.
                let mut rest = html.as_str();
                while let Some(k) = rest.find("\"../r/") {
                    let tail = &rest[k + 6..];
                    let end = tail.find('"').unwrap_or(0);
                    let raw_name = &tail[..end];
                    let name = percent_encoding::percent_decode_str(raw_name).decode_utf8_lossy().into_owned();
                    if !name.is_empty() && !resources.iter().any(|r| r.0 == name)
                        && let Some(bytes) = crate::book::read_resource_bytes(&dir, m.format, &name) {
                            resources.push((name, bytes));
                        }
                    rest = &tail[end..];
                }
                sections.push((i as u32, info.title.clone().unwrap_or_default(), html));
            }
        }
        let rec = self.audio_recording(book_id.clone())?;
        let audio: Vec<(String, std::path::PathBuf, f64)> = rec.files.iter().enumerate().map(|(i, f)| {
            let ext = std::path::Path::new(&f.path).extension().and_then(|e| e.to_str()).unwrap_or("m4a").to_lowercase();
            (format!("{i:03}.{ext}"), std::path::PathBuf::from(&f.path), f.seconds)
        }).collect();
        let author = m.authors.join(&crate::i18n::tr("、", ", "));
        let p = super::export::Package { id: &book, title: &m.title, author: &author, lang: &m.language, sections, audio, resources, map: &map };
        super::export::write_epub(&p, std::path::Path::new(&out))?;
        Ok(())
    }

    /// 文字版: a recording with no e-book made into one from what was heard (`words`, the whole
    /// recording transcribed with care): punctuated and cut into paragraphs by its pauses, into
    /// chapters by its marks, brought onto the shelf as a book of its own and laid against the
    /// recording. The page says where its words came from (`audiobook_is_text_version`).
    pub fn audiobook_make_text_version(&self, book_id: String, words: Vec<HeardWord>, title: String) -> Result<crate::BookSummary> {
        if words.is_empty() {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr(
                    "未识别到有效语音内容，无法生成文字版",
                    "No speech was recognized, so a text edition couldn't be created.",
                ),
            });
        }
        let rec = self.audio_recording(book_id.clone())?;
        let mut marks: Vec<crate::audio::AudioMark> = rec.chapters.iter().map(|c| crate::audio::AudioMark { title: c.title.clone(), start: c.start }).collect();
        if marks.len() <= 1 {
            let spoken = super::import::spoken_chapters(&words);
            if spoken.len() >= 2 {
                let _ = self.set_inferred_chapters(&book_id, &spoken);
                marks = spoken;
            }
        }
        let unspaced = words
            .iter()
            .flat_map(|w| w.text.chars())
            .filter(|&c| {
                matches!(
                    c as u32,
                    0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF
                        | 0x3040..=0x30FF | 0x31F0..=0x31FF
                )
            })
            .count();
        let spaced = words
            .iter()
            .flat_map(|w| w.text.chars())
            .filter(|&c| {
                c.is_alphabetic()
                    && !matches!(
                        c as u32,
                        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF
                            | 0x3040..=0x30FF | 0x31F0..=0x31FF
                    )
            })
            .count();
        let chapters = super::textbook::make(&words, &marks, unspaced > 0 && unspaced * 3 >= spaced);
        let dir = std::env::temp_dir().join(format!("yuyue-text-{book_id}"));
        std::fs::create_dir_all(&dir)?;
        let name: String = title.chars().map(|c| if c == '/' || c == '\\' || c == ':' { '-' } else { c }).collect();
        let path = dir.join(format!("{name}.txt"));
        // The book's name as its first line: the plain-text import takes its title from there.
        std::fs::write(&path, format!("{title}\n\n{}", super::textbook::as_text(&chapters)))?;
        let made = self.import_book(path.to_string_lossy().into_owned())?;
        let _ = std::fs::remove_dir_all(&dir);
        lock(&self.store).set(&format!("textversion/{}", made.id), "from", json!(book_id))?;
        self.audiobook_pair(book_id, Some(made.id.clone()))?;
        Ok(made)
    }

    /// 局域网传录音: the secret this person's devices share (made once, then synced), asked for
    /// before a recording is handed to another device on the network.
    pub fn lan_token(&self) -> Result<String> {
        if let Some(t) = lock(&self.store).get("lan", "token")?.and_then(|v| v.as_str().map(str::to_string)) {
            return Ok(t);
        }
        let t = format!("{:016x}{:016x}", getrandom::u64().unwrap_or(0), getrandom::u64().unwrap_or(1));
        lock(&self.store).set("lan", "token", json!(t))?;
        Ok(t)
    }

    /// 整理文字版 (asked for, with a model connected): the requests, each about 2000 characters
    /// of the 文字版. The app sends each to the reader's model and hands the answer to
    /// `audiobook_polish_apply`.
    pub fn audiobook_polish_asks(&self, book: String) -> Result<Vec<PolishAsk>> {
        let n = self.manifest(&book)?.sections.len() as u32;
        let dir = self.book_dir(&book)?;
        let sections: Vec<Vec<String>> = match crate::book::SectionReader::open(&dir) {
            Ok(mut reader) => (0..n).map(|i| reader.sentences(i).unwrap_or_default()).collect(),
            Err(_) => vec![Vec::new(); n as usize],
        };
        Ok(super::textbook::polish_chunks(&sections)
            .into_iter()
            .map(|c| PolishAsk { id: format!("polish:{}:{}:{}", c.section, c.first, c.last), system: super::textbook::POLISH_PROMPT.into(), user: c.text })
            .collect())
    }

    /// A model's answer to one 整理 request: the fixes that read the same as what they replace
    /// are made in the 文字版 (its sentences and its page), the rest dropped. How many were made.
    pub fn audiobook_polish_apply(&self, book: String, ask_id: String, answer: String) -> Result<u32> {
        let parts: Vec<u32> = ask_id.split(':').skip(1).filter_map(|x| x.parse().ok()).collect();
        let [section, first, last] = parts[..] else { return Err(CoreError::Invalid { detail: "ask id".into() }) };
        let dir = self.book_dir(&book)?;
        let (mut html, mut sentences) = crate::book::read_section(&dir, section)?;
        let chinese = self.lang_of_book(&book);
        let chunk = super::textbook::PolishChunk { section, first, last, text: String::new() };
        let mut made = 0;
        for f in super::textbook::checked_fixes(&answer, &chunk, &sentences, chinese) {
            let Some(page) = super::textbook::fix_html(&html, f.sentence, &f.from, &f.to) else { continue };
            html = page;
            let s = &mut sentences[f.sentence as usize];
            *s = s.replacen(&f.from, &f.to, 1);
            made += 1;
        }
        if made > 0 {
            crate::book::update_section(&dir, section, &html, &sentences)?;
            self.invalidate_word_index(&book);
            crate::companion::coverage::cancel_book_turns(self, &book, false);
            let _ = lock(&self.store).local_delete(&crate::companion::coverage::rev_local_key(&book));
            self.companion.clear_book_caches(&book);
            self.invalidate_section_html_cache(&book);
        }
        Ok(made)
    }

    /// Whether `book` is a 文字版: made from a recording's words, so its page says so.
    pub fn audiobook_is_text_version(&self, book: String) -> bool {
        lock(&self.store).get(&format!("textversion/{book}"), "from").ok().flatten().is_some()
    }

    /// Whether a sound file is locked (DRM): Audible's, or an MP4 with encrypted sound. 导入
    /// says so instead of bringing in what can't be played.
    pub fn audiobook_is_locked(&self, path: String) -> bool {
        super::import::is_locked(std::path::Path::new(&path))
    }

    /// The sound files of a zip, taken out into `into`, in the order they were packed; empty
    /// when it holds none (it's something else).
    pub fn audiobook_unzip(&self, path: String, into: String) -> Result<Vec<String>> {
        super::import::unzip_sound(std::path::Path::new(&path), std::path::Path::new(&into))
    }
}

/// Where to go from `seconds`, inside extra `e`, under settings `s`.
fn skip_past(e: &ExtraSpan, seconds: f64, s: &SkipSettings) -> Option<f64> {
    match e.place {
        ExtraPlace::Head | ExtraPlace::Tail if s.head_tail => Some(e.t1),
        ExtraPlace::Middle if s.middle => Some(e.t1),
        ExtraPlace::ChapterGap if s.shorten_chapter_gaps && e.t1 - seconds > 1.5 => Some(e.t1 - 1.5),
        _ => None,
    }
}

/// 划线搬家's count: moved to the real book, and left on the 文字版 (not found for sure).
#[derive(Clone, Debug, PartialEq)]
pub struct MarksMoved {
    pub moved: u32,
    pub left: u32,
}

/// One 整理文字版 request for the reader's model.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PolishAsk {
    pub id: String,
    pub system: String,
    pub user: String,
}

/// One character or word and when it's read.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct UnitTime {
    /// Where it starts in the sentence (characters).
    pub at: u32,
    pub seconds: f64,
}

/// Speech stretches of a block cut into units of at most 30 s, at the longest pauses.
fn speech_units(speech: &[(f64, f64)], from: f64, to: f64) -> Vec<AudioSpan> {
    let mut sp: Vec<(f64, f64)> = speech.iter().filter(|s| s.1 > from && s.0 < to).map(|s| (s.0.max(from), s.1.min(to))).collect();
    sp.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut out: Vec<AudioSpan> = Vec::new();
    for (a, b) in sp {
        match out.last_mut() {
            Some(l) if b - l.t0 <= 30.0 && a - l.t1 < 1.0 => l.t1 = b,
            _ => out.push(AudioSpan { t0: a, t1: b }),
        }
    }
    out
}
