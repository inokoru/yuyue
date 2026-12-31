//! Cross-platform compact bilingual (ZH/EN) on-device neural TTS via `mili-tts` v0.3.1
//! (`kevinzhow/mili-tts`, Apache-2.0, pure-Rust `zh_frontend` + `en_frontend` + `mili-yomi-zh`
//! + `chibi-tts` FastSpeech2-style acoustic model with source-filter vocoder and hot-swappable
//! 126 KiB FiLM voice adapters).
//!
//! Centralizes across macOS, iOS, Android, and Windows:
//! - Verified ~8.5 MB Q8_0 bundle manifest (5.07 MB frozen bilingual trunk + 3 × 126 KiB FiLM
//!   adapters for `suqing`, `linxi`, `luchuan` + 3.00 MB `mili-yomi-zh` polyphone & pause model)
//! - ZH / EN / ZH-EN code-switching frontend (`zh-en-l1-1`, 111 symbols, 9 tone/stress values)
//!   with calibrated per-language default speaking rates (`zh=0.98`, `en=0.92`, `cs=0.95`)
//! - Zero-leak owned aligned GGUF buffers (`AlignedBytes` + `ManuallyDrop`) with instant
//!   in-memory FiLM voice switching across all 3 voices
//! - Frame-accurate word timestamps (`MiliWord`) and atomic cancellation

use std::alloc::{Layout, alloc, dealloc};
use std::collections::HashMap;
use std::mem::ManuallyDrop;
use std::path::Path;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use chibi_tts::film::FilmAdapter;
use chibi_tts::model::{Model as TtsModel, Options as TtsOptions};
use en_frontend::EnFrontend;
use serde::{Deserialize, Serialize};
use zh_frontend::{MiliYomiZh, TextSpan, ZhFrontend};

use crate::drama::CharacterGender;

pub const MILI_SAMPLE_RATE: u32 = 24_000;
const PEAK_LIMIT: f32 = 0.99;

/// Maximum characters per Mandarin sentence sent to the acoustic model at once.
const MAX_CHARS_ZH: usize = 60;
/// Maximum characters per English sentence sent to the acoustic model at once.
const MAX_CHARS_EN: usize = 180;
/// Maximum characters per ZH-EN code-switched sentence sent to the acoustic model at once.
const MAX_CHARS_CS: usize = 120;

/// Offset added to nonzero `en_frontend` vowel stress (`1..=3` -> `6..=8`) in `zh-en-l1-1`.
const ZH_EN_EN_STRESS_OFFSET: u8 = 5;

/// Calibrated v0.3.0/v0.3.1 per-language default speaking rates.
const CALIBRATED_SPEED_ZH: f32 = 0.98;
const CALIBRATED_SPEED_EN: f32 = 0.92;
const CALIBRATED_SPEED_CS: f32 = 0.95;

/// Short inter-sentence silence inserted when a single input is split into multiple chunks (120 ms at 24 kHz).
const INTER_SENTENCE_PAUSE_SAMPLES: usize = 2_880;

const TRUNK_FILE: &str = "mili-tts-zh-en-v0.3.0-trunk-pn1p0-q8_0.gguf";
const YOMI_FILE: &str = "mili-yomi-zh-q8_0.gguf";

const ADAPTER_FILES: &[(&str, &str)] = &[
    ("suqing", "mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf"),
    ("linxi", "mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf"),
    ("luchuan", "mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf"),
];

// ============================================================================
// Exact verified `kevinzhow/mili-tts` v0.3.1 Q8_0 file manifest (~8.5 MB total)
// ============================================================================

/// `(rel_path, hf_path_under_v0_3_1, github_release_tag, size_bytes, sha256)`
const BUNDLE_FILES: &[(&str, &str, &str, u64, &str)] = &[
    (
        TRUNK_FILE,
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-trunk-pn1p0-q8_0.gguf",
        "v0.3.1",
        5_067_648,
        "7d906c8c849f80d1bec8a5b61e368c3bcbd0ac3d2d1cdcf8dfcf5fe550d3b5a6",
    ),
    (
        "mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "0bda8bbb64a0ef5a8d24eca13f08332145273f5da3faa57625a42e9263547c08",
    ),
    (
        "mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "7165b0314f631c36df56e6b89367e212087c939e13638d444d749d0fd1bae85b",
    ),
    (
        "mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf",
        "mili-tts-zh-en/mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf",
        "v0.3.1",
        128_992,
        "6e58988e787758a763e47332b47d80ca2c78d8492eabbaed4d6e4835bc118df6",
    ),
    (
        YOMI_FILE,
        "mili-yomi-zh/mili-yomi-zh-q8_0.gguf",
        "v0.2.0",
        3_003_648,
        "3b0047ca00e52fbb7b19c74f8d8ccabff23720aa92dfbd1479df695614a54003",
    ),
];

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MiliErrorKind {
    InvalidArg,
    NotFound,
    InvalidModel,
    InvalidVoice,
    Cancelled,
    Internal,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum MiliError {
    #[error("{detail}")]
    Failed { kind: MiliErrorKind, detail: String },
}

impl MiliError {
    fn new(kind: MiliErrorKind, detail: impl Into<String>) -> Self {
        Self::Failed { kind, detail: detail.into() }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct MiliVoiceSpec {
    /// Stable voice identifier (`"mili.suqing"`, `"mili.linxi"`, `"mili.luchuan"`).
    pub id: String,
    /// Adapter key (`"suqing"`, `"linxi"`, `"luchuan"`).
    pub voice_key: String,
    /// Localized display name shown in voice pickers.
    pub name: String,
    /// Primary language tag (`"zh"`); all Mili v0.3.1 voices natively speak ZH, EN, and ZH-EN code-switching.
    pub lang: String,
    pub gender: CharacterGender,
    /// Default recommended narrator for this gender.
    pub narrator: bool,
    /// Concise timbre summary.
    pub summary: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct MiliWord {
    pub text: String,
    pub start_s: f64,
    pub end_s: f64,
}

#[derive(Clone, Debug, uniffi::Record)]
pub struct MiliAudio {
    pub samples: Vec<f32>,
    pub sample_rate: u32,
    pub words: Vec<MiliWord>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct MiliManifestFile {
    /// Filename relative to the Mili bundle directory.
    pub rel_path: String,
    /// Path relative to `https://huggingface.co/kevinzhow/mili-tts/resolve/v0.3.1/`.
    pub hf_path: String,
    /// Upstream GitHub release tag on `kevinzhow/mili-tts` (`"v0.3.1"` or `"v0.2.0"`).
    pub github_tag: String,
    pub size_bytes: u64,
    /// Lowercase hex SHA-256 digest verified after download.
    pub sha256: String,
}

/// Returns whether a BCP 47 language tag is supported by Mili v0.3.1 (Mandarin Chinese and English).
#[uniffi::export]
pub fn mili_supports_language(raw: String) -> bool {
    let norm = raw.trim().replace('_', "-").to_ascii_lowercase();
    if norm.is_empty() {
        return false;
    }
    if norm == "yue"
        || norm.starts_with("yue-")
        || norm == "zh-hk"
        || norm.starts_with("zh-hk-")
        || norm == "zh-mo"
        || norm.starts_with("zh-mo-")
        || norm == "zh-yue"
        || norm.starts_with("zh-yue-")
    {
        return false;
    }
    let primary = norm.split('-').next().unwrap_or("");
    matches!(primary, "zh" | "cmn" | "en")
}

/// Returns the verified file manifest for Mili v0.3.1 Q8_0 (5 files, 8,458,272 bytes ≈ 8.5 MB).
#[uniffi::export]
pub fn mili_bundle_files() -> Vec<MiliManifestFile> {
    BUNDLE_FILES
        .iter()
        .map(|&(rel_path, hf_path, github_tag, size_bytes, sha256)| MiliManifestFile {
            rel_path: rel_path.to_string(),
            hf_path: hf_path.to_string(),
            github_tag: github_tag.to_string(),
            size_bytes,
            sha256: sha256.to_string(),
        })
        .collect()
}

/// Checks whether every required Mili v0.3.1 manifest file exists in `dir` with the expected byte size.
#[uniffi::export]
pub fn mili_bundle_installed(dir: String) -> bool {
    let root = Path::new(&dir);
    if !root.is_dir() {
        return false;
    }
    for &(rel_path, _, _, size_bytes, _) in BUNDLE_FILES {
        let Ok(meta) = std::fs::metadata(root.join(rel_path)) else {
            return false;
        };
        if !meta.is_file() || meta.len() != size_bytes {
            return false;
        }
    }
    true
}

/// Built-in bilingual ZH/EN voices for Mili v0.3.1 (`suqing`, `linxi`, `luchuan`).
#[uniffi::export]
pub fn mili_builtin_voices() -> Vec<MiliVoiceSpec> {
    let raw: &[(&str, (&str, &str), CharacterGender, bool, (&str, &str))] = &[
        (
            "suqing",
            ("苏晴", "Suqing"),
            CharacterGender::F,
            true,
            ("清晰自然 · 中英双语女声", "Clear and natural · Bilingual ZH/EN female"),
        ),
        (
            "linxi",
            ("林溪", "Linxi"),
            CharacterGender::F,
            false,
            ("柔和清澈 · 中英双语女声", "Gentle and crisp · Bilingual ZH/EN female"),
        ),
        (
            "luchuan",
            ("陆川", "Luchuan"),
            CharacterGender::M,
            true,
            ("沉稳自然 · 中英双语男声", "Steady and natural · Bilingual ZH/EN male"),
        ),
    ];

    raw.iter()
        .map(|&(voice_key, (zh_name, en_name), gender, narrator, (zh_sum, en_sum))| MiliVoiceSpec {
            id: format!("mili.{voice_key}"),
            voice_key: voice_key.to_string(),
            name: crate::i18n::tr(zh_name, en_name),
            lang: "zh".to_string(),
            gender,
            narrator,
            summary: crate::i18n::tr(zh_sum, en_sum),
        })
        .collect()
}

// ============================================================================
// Owned 32-byte-aligned GGUF memory buffer (zero-leak Drop with ManuallyDrop)
// ============================================================================

struct AlignedBytes {
    ptr: NonNull<u8>,
    len: usize,
    layout: Layout,
}

unsafe impl Send for AlignedBytes {}
unsafe impl Sync for AlignedBytes {}

impl AlignedBytes {
    const ALIGN: usize = 32;

    fn from_file(path: &Path) -> Result<Self, MiliError> {
        let data = std::fs::read(path).map_err(|e| {
            let kind = if e.kind() == std::io::ErrorKind::NotFound {
                MiliErrorKind::NotFound
            } else {
                MiliErrorKind::InvalidModel
            };
            MiliError::new(kind, format!("failed to read {}: {e}", path.display()))
        })?;
        Self::from_slice(&data)
    }

    fn from_slice(data: &[u8]) -> Result<Self, MiliError> {
        let alloc_size = data.len().max(1);
        let layout = Layout::from_size_align(alloc_size, Self::ALIGN)
            .map_err(|e| MiliError::new(MiliErrorKind::Internal, format!("invalid layout: {e}")))?;
        let raw = unsafe { alloc(layout) };
        let ptr = NonNull::new(raw).ok_or_else(|| {
            MiliError::new(MiliErrorKind::Internal, format!("out of memory allocating {alloc_size} bytes"))
        })?;
        if !data.is_empty() {
            unsafe {
                std::ptr::copy_nonoverlapping(data.as_ptr(), ptr.as_ptr(), data.len());
            }
        }
        Ok(Self { ptr, len: data.len(), layout })
    }

    /// Safety: caller must ensure any reference derived from this slice is dropped strictly before `Self`.
    unsafe fn as_static_slice(&self) -> &'static [u8] {
        unsafe { std::slice::from_raw_parts(self.ptr.as_ptr(), self.len) }
    }
}

impl Drop for AlignedBytes {
    fn drop(&mut self) {
        unsafe {
            dealloc(self.ptr.as_ptr(), self.layout);
        }
    }
}

struct OwnedTrunk {
    model: ManuallyDrop<TtsModel<'static>>,
    symbols_to_id: HashMap<String, usize>,
    _bytes: ManuallyDrop<AlignedBytes>,
}

impl OwnedTrunk {
    fn from_file(path: &Path) -> Result<Self, MiliError> {
        let bytes = AlignedBytes::from_file(path)?;
        let slice = unsafe { bytes.as_static_slice() };
        let gguf = chibi_core::gguf::read(slice)
            .map_err(|e| MiliError::new(MiliErrorKind::InvalidModel, format!("invalid trunk GGUF: {e}")))?;
        let model = TtsModel::new(&gguf)
            .map_err(|e| MiliError::new(MiliErrorKind::InvalidModel, format!("failed to load trunk: {e}")))?;
        let symbols_to_id = model
            .config
            .symbols
            .iter()
            .enumerate()
            .map(|(id, sym)| (sym.clone(), id))
            .collect();
        Ok(Self {
            model: ManuallyDrop::new(model),
            symbols_to_id,
            _bytes: ManuallyDrop::new(bytes),
        })
    }
}

impl Drop for OwnedTrunk {
    fn drop(&mut self) {
        unsafe {
            ManuallyDrop::drop(&mut self.model);
            ManuallyDrop::drop(&mut self._bytes);
        }
    }
}

struct OwnedFilm {
    adapter: ManuallyDrop<FilmAdapter<'static>>,
    _bytes: ManuallyDrop<AlignedBytes>,
}

impl OwnedFilm {
    fn from_file(path: &Path, config: &chibi_tts::config::Config) -> Result<Self, MiliError> {
        let bytes = AlignedBytes::from_file(path)?;
        let slice = unsafe { bytes.as_static_slice() };
        let gguf = chibi_core::gguf::read(slice)
            .map_err(|e| MiliError::new(MiliErrorKind::InvalidVoice, format!("invalid FiLM GGUF: {e}")))?;
        let adapter = FilmAdapter::new(&gguf, config)
            .map_err(|e| MiliError::new(MiliErrorKind::InvalidVoice, format!("failed to load FiLM adapter: {e}")))?;
        Ok(Self {
            adapter: ManuallyDrop::new(adapter),
            _bytes: ManuallyDrop::new(bytes),
        })
    }
}

impl Drop for OwnedFilm {
    fn drop(&mut self) {
        unsafe {
            ManuallyDrop::drop(&mut self.adapter);
            ManuallyDrop::drop(&mut self._bytes);
        }
    }
}

// ============================================================================
// Bilingual (`zh-en-l1-1`) sentence reader (ported from `kevinzhow/mili-tts` v0.3.1, Apache-2.0)
// ============================================================================

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CalibratedLanguage {
    Zh,
    En,
    Cs,
}

impl CalibratedLanguage {
    const fn default_speed(self) -> f32 {
        match self {
            Self::Zh => CALIBRATED_SPEED_ZH,
            Self::En => CALIBRATED_SPEED_EN,
            Self::Cs => CALIBRATED_SPEED_CS,
        }
    }
}

#[derive(Debug, Clone)]
struct BilingualSentence {
    text: String,
    char_offset: usize,
    utf16_offset: usize,
    symbols: Vec<String>,
    tones: Vec<u8>,
    symbol_spans: Vec<Option<TextSpan>>,
    default_speed: f32,
}

#[inline]
fn is_hanzi_char(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF)
}

fn detect_language(text: &str) -> CalibratedLanguage {
    let mut has_zh = false;
    let mut has_en = false;
    for ch in text.chars() {
        if is_hanzi_char(ch) {
            has_zh = true;
        } else if ch.is_ascii_alphabetic() {
            has_en = true;
        }
        if has_zh && has_en {
            return CalibratedLanguage::Cs;
        }
    }
    if has_en {
        CalibratedLanguage::En
    } else {
        CalibratedLanguage::Zh
    }
}

#[inline]
fn is_non_phone(sym: &str) -> bool {
    matches!(
        sym,
        "<pad>" | "<bos>" | "<eos>" | "<sp>" | "#1" | "#2" | "," | "." | "?" | "!" | "—" | "…"
    )
}

#[inline]
fn is_punct_symbol(sym: &str) -> bool {
    matches!(sym, "," | "." | "?" | "!" | "—" | "…")
}

#[inline]
fn is_break_symbol(sym: &str) -> bool {
    matches!(sym, "#1" | "#2")
}

#[inline]
fn convert_en_span(span: en_frontend::TextSpan, char_offset: usize, utf16_offset: usize) -> TextSpan {
    TextSpan {
        char_start: span.char_start + char_offset,
        char_end: span.char_end + char_offset,
        utf16_start: span.utf16_start + utf16_offset,
        utf16_end: span.utf16_end + utf16_offset,
    }
}

fn has_pronounceable_phone(symbols: &[String]) -> bool {
    symbols.iter().any(|s| !is_non_phone(s))
}

fn trim_trailing_breaks(
    symbols: &mut Vec<String>,
    tones: &mut Vec<u8>,
    symbol_spans: &mut Vec<Option<TextSpan>>,
) {
    while symbols.last().is_some_and(|s| is_break_symbol(s)) {
        symbols.pop();
        tones.pop();
        symbol_spans.pop();
    }
}

fn push_punct(
    symbols: &mut Vec<String>,
    tones: &mut Vec<u8>,
    symbol_spans: &mut Vec<Option<TextSpan>>,
    sym: &str,
    span: Option<TextSpan>,
) {
    if !has_pronounceable_phone(symbols) {
        return;
    }
    trim_trailing_breaks(symbols, tones, symbol_spans);
    if symbols.last().map(String::as_str) == Some(sym) {
        if let (Some(Some(last)), Some(cur)) = (symbol_spans.last_mut(), span) {
            *last = last.merge(cur);
        }
        return;
    }
    symbols.push(sym.to_string());
    tones.push(0);
    symbol_spans.push(span);
}

fn push_pause(
    symbols: &mut Vec<String>,
    tones: &mut Vec<u8>,
    symbol_spans: &mut Vec<Option<TextSpan>>,
) {
    if !symbols.last().is_some_and(|s| !is_non_phone(s)) {
        return;
    }
    symbols.push("#2".to_string());
    tones.push(0);
    symbol_spans.push(None);
}

fn append_en_inner(
    en: &EnFrontend,
    run_text: &str,
    char_offset: usize,
    utf16_offset: usize,
    symbols: &mut Vec<String>,
    tones: &mut Vec<u8>,
    symbol_spans: &mut Vec<Option<TextSpan>>,
) {
    let fo = en.frontend(run_text);
    if fo.symbols.len() <= 2 {
        return;
    }
    let mut prev_span: Option<en_frontend::TextSpan> = None;
    for ((sym, &st), &sp) in fo
        .symbols
        .iter()
        .zip(fo.stress.iter())
        .zip(fo.spans.iter())
        .skip(1)
        .take(fo.symbols.len() - 2)
    {
        let mapped_span = sp.map(|s| convert_en_span(s, char_offset, utf16_offset));
        if is_punct_symbol(sym) {
            push_punct(symbols, tones, symbol_spans, sym, mapped_span);
            prev_span = None;
            continue;
        }
        if is_break_symbol(sym) {
            if symbols.last().is_some_and(|s| !is_non_phone(s)) {
                symbols.push(sym.clone());
                tones.push(0);
                symbol_spans.push(None);
            }
            prev_span = None;
            continue;
        }
        let is_ph = !is_non_phone(sym) && sym != "<unk>";
        if is_ph {
            let need_word_break = match prev_span {
                Some(prev) => sp != Some(prev),
                None => symbols.last().is_some_and(|s| !is_non_phone(s)),
            };
            if need_word_break {
                symbols.push("#1".to_string());
                tones.push(0);
                symbol_spans.push(None);
            }
        }
        let mapped_tone = if st > 0 { st + ZH_EN_EN_STRESS_OFFSET } else { 0 };
        symbols.push(sym.clone());
        tones.push(mapped_tone);
        symbol_spans.push(mapped_span);
        prev_span = if is_ph { sp } else { None };
    }
}

fn phonemize_zh_slice(
    zh: &ZhFrontend,
    yomi: Option<&MiliYomiZh>,
    slice_text: &str,
    char_offset: usize,
    utf16_offset: usize,
) -> Option<BilingualSentence> {
    let mut fo = match yomi {
        Some(y) => zh.to_zh_l1_with_spans_and_neural(slice_text, y),
        None => zh.to_zh_l1_with_spans(slice_text),
    };
    if fo.symbols.is_empty() || !has_pronounceable_phone(&fo.symbols) {
        return None;
    }
    fo.offset_spans(char_offset, utf16_offset);
    Some(BilingualSentence {
        text: slice_text.to_string(),
        char_offset,
        utf16_offset,
        symbols: fo.symbols,
        tones: fo.tones,
        symbol_spans: fo.symbol_spans,
        default_speed: CalibratedLanguage::Zh.default_speed(),
    })
}

fn phonemize_en_slice(
    en: &EnFrontend,
    slice_text: &str,
    char_offset: usize,
    utf16_offset: usize,
) -> Option<BilingualSentence> {
    let mut symbols = vec!["<bos>".to_string()];
    let mut tones = vec![0u8];
    let mut symbol_spans = vec![None];

    append_en_inner(
        en,
        slice_text,
        char_offset,
        utf16_offset,
        &mut symbols,
        &mut tones,
        &mut symbol_spans,
    );

    trim_trailing_breaks(&mut symbols, &mut tones, &mut symbol_spans);
    if !has_pronounceable_phone(&symbols) {
        return None;
    }

    symbols.push("<eos>".to_string());
    tones.push(0);
    symbol_spans.push(None);

    Some(BilingualSentence {
        text: slice_text.to_string(),
        char_offset,
        utf16_offset,
        symbols,
        tones,
        symbol_spans,
        default_speed: CalibratedLanguage::En.default_speed(),
    })
}

enum CodeSwitchRun<'a> {
    English { text: &'a str, char_offset: usize, utf16_offset: usize },
    Chinese { text: &'a str, char_offset: usize, utf16_offset: usize },
}

fn is_english_word_inner(chars: &[char], idx: usize) -> bool {
    let ch = chars[idx];
    if ch.is_ascii_alphanumeric() {
        return true;
    }
    if matches!(ch, '\'' | '\u{2019}' | '-' | '.') {
        let prev_ok = idx > 0 && chars[idx - 1].is_ascii_alphanumeric();
        let next_ok = idx + 1 < chars.len() && chars[idx + 1].is_ascii_alphanumeric();
        return prev_ok && next_ok;
    }
    false
}

fn segment_code_switch(text: &str) -> Vec<CodeSwitchRun<'_>> {
    let chars: Vec<char> = text.chars().collect();
    let mut byte_pos = Vec::with_capacity(chars.len() + 1);
    let mut utf16_pos = Vec::with_capacity(chars.len() + 1);
    let mut u16_acc = 0usize;
    for (b, ch) in text.char_indices() {
        byte_pos.push(b);
        utf16_pos.push(u16_acc);
        u16_acc += ch.len_utf16();
    }
    byte_pos.push(text.len());
    utf16_pos.push(u16_acc);

    let mut runs = Vec::new();
    let mut i = 0usize;
    let n = chars.len();
    while i < n {
        if chars[i].is_ascii_alphabetic() {
            let start = i;
            let mut end = i;
            loop {
                while end < n && is_english_word_inner(&chars, end) {
                    end += 1;
                }
                let mut sp = end;
                while sp < n && chars[sp] == ' ' {
                    sp += 1;
                }
                if sp > end && sp < n && chars[sp].is_ascii_alphabetic() {
                    end = sp;
                    continue;
                }
                break;
            }
            runs.push(CodeSwitchRun::English {
                text: &text[byte_pos[start]..byte_pos[end]],
                char_offset: start,
                utf16_offset: utf16_pos[start],
            });
            i = end;
        } else {
            let start = i;
            while i < n && !chars[i].is_ascii_alphabetic() {
                i += 1;
            }
            runs.push(CodeSwitchRun::Chinese {
                text: &text[byte_pos[start]..byte_pos[i]],
                char_offset: start,
                utf16_offset: utf16_pos[start],
            });
        }
    }
    runs
}

fn peel_leading_punct<'a>(
    run_text: &'a str,
    base_char: usize,
    base_utf16: usize,
    symbols: &mut Vec<String>,
    tones: &mut Vec<u8>,
    symbol_spans: &mut Vec<Option<TextSpan>>,
) -> (&'a str, usize, usize) {
    let chars: Vec<char> = run_text.chars().collect();
    let mut byte_pos = Vec::with_capacity(chars.len() + 1);
    let mut utf16_pos = Vec::with_capacity(chars.len() + 1);
    let mut u16_acc = 0usize;
    for (b, ch) in run_text.char_indices() {
        byte_pos.push(b);
        utf16_pos.push(u16_acc);
        u16_acc += ch.len_utf16();
    }
    byte_pos.push(run_text.len());
    utf16_pos.push(u16_acc);

    let mut i = 0usize;
    while i < chars.len() {
        let ch = chars[i];
        if ch.is_whitespace() {
            i += 1;
            continue;
        }
        if matches!(ch, '“' | '‘' | '「' | '『' | '（' | '(' | '《' | '【' | '[') {
            break;
        }
        if matches!(ch, '”' | '’' | '」' | '』' | '）' | ')' | '》' | '】' | ']' | '"' | '\'') {
            i += 1;
            continue;
        }
        if ch == '.' && i + 2 < chars.len() && chars[i + 1] == '.' && chars[i + 2] == '.' {
            let start = i;
            while i < chars.len() && chars[i] == '.' {
                i += 1;
            }
            let span = Some(TextSpan {
                char_start: base_char + start,
                char_end: base_char + i,
                utf16_start: base_utf16 + utf16_pos[start],
                utf16_end: base_utf16 + utf16_pos[i],
            });
            push_punct(symbols, tones, symbol_spans, "…", span);
            continue;
        }
        if ch == '-' && i + 1 < chars.len() && chars[i + 1] == '-' {
            let start = i;
            while i < chars.len() && chars[i] == '-' {
                i += 1;
            }
            let span = Some(TextSpan {
                char_start: base_char + start,
                char_end: base_char + i,
                utf16_start: base_utf16 + utf16_pos[start],
                utf16_end: base_utf16 + utf16_pos[i],
            });
            push_punct(symbols, tones, symbol_spans, "—", span);
            continue;
        }
        let mapped = match ch {
            '，' | ',' | '；' | ';' => Some(","),
            '。' | '.' => Some("."),
            '？' | '?' => Some("?"),
            '！' | '!' => Some("!"),
            '：' | ':' | '…' => Some("…"),
            '—' | '–' => Some("—"),
            '、' | '～' | '~' => {
                push_pause(symbols, tones, symbol_spans);
                i += 1;
                continue;
            }
            _ => None,
        };
        if let Some(sym) = mapped {
            let span = Some(TextSpan {
                char_start: base_char + i,
                char_end: base_char + i + 1,
                utf16_start: base_utf16 + utf16_pos[i],
                utf16_end: base_utf16 + utf16_pos[i + 1],
            });
            push_punct(symbols, tones, symbol_spans, sym, span);
            i += 1;
            continue;
        }
        break;
    }

    (&run_text[byte_pos[i]..], base_char + i, base_utf16 + utf16_pos[i])
}

fn phonemize_cs_slice(
    zh: &ZhFrontend,
    en: &EnFrontend,
    yomi: Option<&MiliYomiZh>,
    slice_text: &str,
    char_offset: usize,
    utf16_offset: usize,
) -> Option<BilingualSentence> {
    let mut symbols = vec!["<bos>".to_string()];
    let mut tones = vec![0u8];
    let mut symbol_spans = vec![None];

    for run in segment_code_switch(slice_text) {
        match run {
            CodeSwitchRun::English { text, char_offset: run_c, utf16_offset: run_u16 } => {
                append_en_inner(
                    en,
                    text,
                    char_offset + run_c,
                    utf16_offset + run_u16,
                    &mut symbols,
                    &mut tones,
                    &mut symbol_spans,
                );
            }
            CodeSwitchRun::Chinese { text, char_offset: run_c, utf16_offset: run_u16 } => {
                let (rest, rest_c, rest_u16) = peel_leading_punct(
                    text,
                    char_offset + run_c,
                    utf16_offset + run_u16,
                    &mut symbols,
                    &mut tones,
                    &mut symbol_spans,
                );
                if rest.trim().is_empty() {
                    continue;
                }
                let mut fo = match yomi {
                    Some(y) => zh.to_zh_l1_with_spans_and_neural(rest, y),
                    None => zh.to_zh_l1_with_spans(rest),
                };
                if fo.symbols.len() <= 2 {
                    continue;
                }
                fo.offset_spans(rest_c, rest_u16);
                let inner_len = fo.symbols.len() - 2;
                for ((sym, &t), &sp) in fo
                    .symbols
                    .iter()
                    .zip(fo.tones.iter())
                    .zip(fo.symbol_spans.iter())
                    .skip(1)
                    .take(inner_len)
                {
                    if is_punct_symbol(sym) {
                        push_punct(&mut symbols, &mut tones, &mut symbol_spans, sym, sp);
                        continue;
                    }
                    if is_break_symbol(sym) {
                        if symbols.last().is_some_and(|s| !is_non_phone(s)) {
                            symbols.push(sym.clone());
                            tones.push(0);
                            symbol_spans.push(None);
                        }
                        continue;
                    }
                    if !is_non_phone(sym) && symbols.last().is_some_and(|s| !is_non_phone(s)) {
                        let prev_is_en = symbols
                            .last()
                            .is_some_and(|s| s.bytes().all(|b| b.is_ascii_uppercase()));
                        if prev_is_en {
                            symbols.push("#1".to_string());
                            tones.push(0);
                            symbol_spans.push(None);
                        }
                    }
                    symbols.push(sym.clone());
                    tones.push(t);
                    symbol_spans.push(sp);
                }
            }
        }
    }

    trim_trailing_breaks(&mut symbols, &mut tones, &mut symbol_spans);
    if !has_pronounceable_phone(&symbols) {
        return None;
    }

    symbols.push("<eos>".to_string());
    tones.push(0);
    symbol_spans.push(None);

    Some(BilingualSentence {
        text: slice_text.to_string(),
        char_offset,
        utf16_offset,
        symbols,
        tones,
        symbol_spans,
        default_speed: CalibratedLanguage::Cs.default_speed(),
    })
}

fn read_bilingual_sentences(
    zh: &ZhFrontend,
    en: &EnFrontend,
    yomi: Option<&MiliYomiZh>,
    text: &str,
    max_chars_override: Option<usize>,
    base_char_offset: usize,
    base_utf16_offset: usize,
) -> Vec<BilingualSentence> {
    let whole_lang = detect_language(text);
    let mut out = Vec::new();
    match whole_lang {
        CalibratedLanguage::En => {
            let max_chars = max_chars_override.unwrap_or(MAX_CHARS_EN);
            for slice in en.split_sentences_with_spans(text, max_chars) {
                if let Some(sent) = phonemize_en_slice(
                    en,
                    &slice.text,
                    base_char_offset + slice.span.char_start,
                    base_utf16_offset + slice.span.utf16_start,
                ) {
                    out.push(sent);
                }
            }
        }
        CalibratedLanguage::Zh | CalibratedLanguage::Cs => {
            let default_max = if whole_lang == CalibratedLanguage::Cs {
                MAX_CHARS_CS
            } else {
                MAX_CHARS_ZH
            };
            let max_chars = max_chars_override.unwrap_or(default_max);
            for slice in zh.split_sentences_with_spans(text, max_chars) {
                let c_off = base_char_offset + slice.span.char_start;
                let u16_off = base_utf16_offset + slice.span.utf16_start;
                let sent = match detect_language(&slice.text) {
                    CalibratedLanguage::Zh => phonemize_zh_slice(zh, yomi, &slice.text, c_off, u16_off),
                    CalibratedLanguage::En => phonemize_en_slice(en, &slice.text, c_off, u16_off),
                    CalibratedLanguage::Cs => phonemize_cs_slice(zh, en, yomi, &slice.text, c_off, u16_off),
                };
                if let Some(s) = sent {
                    out.push(s);
                }
            }
        }
    }
    out
}

fn limit_peak(audio: &mut [f32]) -> Result<(), MiliError> {
    let mut loudest = 0.0f32;
    for &sample in audio.iter() {
        if !sample.is_finite() {
            return Err(MiliError::new(
                MiliErrorKind::Internal,
                "synthesized audio contained a non-finite sample",
            ));
        }
        let abs = sample.abs();
        if abs > loudest {
            loudest = abs;
        }
    }
    if loudest > PEAK_LIMIT {
        let scale = PEAK_LIMIT / loudest;
        for sample in audio.iter_mut() {
            *sample *= scale;
        }
    }
    Ok(())
}

// ============================================================================
// MiliEngine UniFFI Object
// ============================================================================

#[derive(uniffi::Object)]
pub struct MiliEngine {
    trunk: OwnedTrunk,
    adapters: HashMap<String, OwnedFilm>,
    zh_frontend: ZhFrontend,
    en_frontend: EnFrontend,
    yomi: Option<MiliYomiZh>,
    synth_lock: Mutex<()>,
    cancelled: AtomicBool,
}

const _: () = {
    const fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<MiliEngine>();
};

#[uniffi::export]
impl MiliEngine {
    /// Opens a downloaded Mili v0.3.1 bundle directory containing the frozen bilingual trunk,
    /// the three FiLM voice adapters (`suqing`, `linxi`, `luchuan`), and optionally `mili-yomi-zh-q8_0.gguf`.
    #[uniffi::constructor]
    pub fn open(bundle_dir: String) -> Result<Arc<Self>, MiliError> {
        let dir = Path::new(&bundle_dir);
        let trunk_path = dir.join(TRUNK_FILE);
        if !dir.is_dir() || !trunk_path.is_file() {
            return Err(MiliError::new(
                MiliErrorKind::NotFound,
                format!("Mili model directory incomplete: {bundle_dir}"),
            ));
        }
        let trunk = OwnedTrunk::from_file(&trunk_path)?;
        let mut adapters = HashMap::with_capacity(ADAPTER_FILES.len());
        for &(key, filename) in ADAPTER_FILES {
            let path = dir.join(filename);
            if path.is_file() {
                let film = OwnedFilm::from_file(&path, &trunk.model.config)?;
                adapters.insert(key.to_string(), film);
            }
        }
        if adapters.is_empty() {
            return Err(MiliError::new(
                MiliErrorKind::NotFound,
                format!("No Mili FiLM voice adapters found in {bundle_dir}"),
            ));
        }
        let yomi_path = dir.join(YOMI_FILE);
        let yomi = if yomi_path.is_file() {
            Some(MiliYomiZh::from_file(&yomi_path).map_err(|e| {
                MiliError::new(MiliErrorKind::InvalidModel, format!("failed to load mili-yomi-zh: {e}"))
            })?)
        } else {
            None
        };
        Ok(Arc::new(Self {
            trunk,
            adapters,
            zh_frontend: ZhFrontend::new(),
            en_frontend: EnFrontend::new(),
            yomi,
            synth_lock: Mutex::new(()),
            cancelled: AtomicBool::new(false),
        }))
    }

    pub fn has_yomi(&self) -> bool {
        self.yomi.is_some()
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    /// Synthesizes Mandarin, English, or ZH-EN code-switched text into 24 kHz mono float32 PCM
    /// with frame-accurate word timestamps.
    ///
    /// - `voice_key`: `"suqing"`, `"linxi"`, `"luchuan"` (with or without `"mili."` prefix).
    /// - `speed_scale`: multiplier over Mili's calibrated per-language default speed (`1.0` or `<= 0.0` = calibrated default).
    /// - `seed`: deterministic RNG seed (`0` = default).
    pub fn synthesize(
        &self,
        voice_key: String,
        text: String,
        speed_scale: f32,
        seed: u32,
    ) -> Result<MiliAudio, MiliError> {
        let trimmed = text.trim();
        let sample_rate = self.trunk.model.config.sample_rate as u32;
        if trimmed.is_empty() {
            return Ok(MiliAudio {
                samples: Vec::new(),
                sample_rate,
                words: Vec::new(),
            });
        }

        let norm_key = voice_key
            .trim()
            .strip_prefix("mili.")
            .unwrap_or_else(|| voice_key.trim());
        let resolved_key = if norm_key.is_empty() { "suqing" } else { norm_key };
        let film = self.adapters.get(resolved_key).ok_or_else(|| {
            MiliError::new(
                MiliErrorKind::InvalidVoice,
                format!("unknown Mili voice '{voice_key}'"),
            )
        })?;

        let sentences = read_bilingual_sentences(
            &self.zh_frontend,
            &self.en_frontend,
            self.yomi.as_ref(),
            trimmed,
            None,
            0,
            0,
        );
        if sentences.is_empty() {
            return Ok(MiliAudio {
                samples: Vec::new(),
                sample_rate,
                words: Vec::new(),
            });
        }

        self.cancelled.store(false, Ordering::Release);
        let _guard = self
            .synth_lock
            .lock()
            .map_err(|_| MiliError::new(MiliErrorKind::Internal, "mili engine mutex poisoned"))?;

        let effective_scale = if speed_scale.is_finite() && speed_scale > 0.0 {
            speed_scale
        } else {
            1.0
        };
        let hop = self.trunk.model.config.hop;
        let mut all_samples: Vec<f32> = Vec::new();
        let mut all_words: Vec<MiliWord> = Vec::new();

        for (idx, sent) in sentences.iter().enumerate() {
            if self.cancelled.load(Ordering::Acquire) {
                return Err(MiliError::new(MiliErrorKind::Cancelled, "synthesis cancelled"));
            }
            let (pcm, words) = self.synthesize_sentence_with_fallback(
                trimmed,
                sent,
                film,
                effective_scale,
                seed.wrapping_add(idx as u32),
                sample_rate,
                hop,
                all_samples.len(),
            )?;
            if !pcm.is_empty() {
                all_samples.extend_from_slice(&pcm);
                all_words.extend(words);
                if idx + 1 < sentences.len() {
                    all_samples.resize(all_samples.len() + INTER_SENTENCE_PAUSE_SAMPLES, 0.0);
                }
            }
        }

        limit_peak(&mut all_samples)?;
        Ok(MiliAudio {
            samples: all_samples,
            sample_rate,
            words: all_words,
        })
    }
}

impl MiliEngine {
    #[allow(clippy::too_many_arguments)]
    fn synthesize_sentence_with_fallback(
        &self,
        full_text: &str,
        sent: &BilingualSentence,
        film: &OwnedFilm,
        speed_scale: f32,
        seed: u32,
        sample_rate: u32,
        hop: usize,
        sample_offset: usize,
    ) -> Result<(Vec<f32>, Vec<MiliWord>), MiliError> {
        match self.synthesize_one(full_text, sent, film, speed_scale, seed, sample_rate, hop, sample_offset) {
            Ok(ok) => Ok(ok),
            Err(MiliError::Failed { kind: MiliErrorKind::Cancelled, detail }) => {
                Err(MiliError::Failed { kind: MiliErrorKind::Cancelled, detail })
            }
            Err(first_err) => {
                for max_chars in [35usize, 20usize] {
                    let sub_sents = read_bilingual_sentences(
                        &self.zh_frontend,
                        &self.en_frontend,
                        self.yomi.as_ref(),
                        &sent.text,
                        Some(max_chars),
                        sent.char_offset,
                        sent.utf16_offset,
                    );
                    if sub_sents.len() <= 1 {
                        continue;
                    }
                    let mut sub_pcm = Vec::new();
                    let mut sub_words = Vec::new();
                    let mut ok = true;
                    for (si, sub) in sub_sents.iter().enumerate() {
                        if self.cancelled.load(Ordering::Acquire) {
                            return Err(MiliError::new(MiliErrorKind::Cancelled, "synthesis cancelled"));
                        }
                        match self.synthesize_one(
                            full_text,
                            sub,
                            film,
                            speed_scale,
                            seed.wrapping_add(si as u32),
                            sample_rate,
                            hop,
                            sample_offset + sub_pcm.len(),
                        ) {
                            Ok((p, w)) => {
                                sub_pcm.extend_from_slice(&p);
                                sub_words.extend(w);
                            }
                            Err(_) => {
                                ok = false;
                                break;
                            }
                        }
                    }
                    if ok && !sub_pcm.is_empty() {
                        return Ok((sub_pcm, sub_words));
                    }
                }
                Err(first_err)
            }
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn synthesize_one(
        &self,
        full_text: &str,
        sent: &BilingualSentence,
        film: &OwnedFilm,
        speed_scale: f32,
        seed: u32,
        sample_rate: u32,
        hop: usize,
        sample_offset: usize,
    ) -> Result<(Vec<f32>, Vec<MiliWord>), MiliError> {
        let ids: Vec<usize> = sent
            .symbols
            .iter()
            .map(|s| {
                self.trunk
                    .symbols_to_id
                    .get(s)
                    .copied()
                    .ok_or_else(|| MiliError::new(MiliErrorKind::Internal, format!("unknown symbol '{s}'")))
            })
            .collect::<Result<_, _>>()?;
        let stress: Vec<usize> = sent.tones.iter().map(|&t| usize::from(t)).collect();
        let speed = (sent.default_speed * speed_scale).clamp(0.25, 4.0);
        let options = TtsOptions {
            voice: 0,
            speed,
            pitch_shift: 0.0,
            pitch_range: 1.0,
            seed,
        };
        let out = self
            .trunk
            .model
            .synthesize_with_film::<String>(&ids, &stress, &options, Some(&film.adapter), None, None, Ok)
            .map_err(|e| MiliError::new(MiliErrorKind::Internal, e))?;

        let offset_s = sample_offset as f64 / sample_rate.max(1) as f64;
        let words = zh_frontend::align_durations(full_text, &sent.symbol_spans, &out.durations, sample_rate, hop)
            .unwrap_or_default()
            .into_iter()
            .map(|seg| MiliWord {
                text: seg.text,
                start_s: offset_s + seg.start_ms as f64 / 1000.0,
                end_s: offset_s + seg.end_ms as f64 / 1000.0,
            })
            .collect();

        Ok((out.audio, words))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn language_support_covers_mandarin_and_english_only() {
        assert!(mili_supports_language("zh".into()));
        assert!(mili_supports_language("zh-Hans".into()));
        assert!(mili_supports_language("zh-Hant".into()));
        assert!(mili_supports_language("zh-TW".into()));
        assert!(mili_supports_language("cmn".into()));
        assert!(mili_supports_language("en".into()));
        assert!(mili_supports_language("en-US".into()));
        assert!(mili_supports_language("en-GB".into()));
        assert!(!mili_supports_language("yue".into()));
        assert!(!mili_supports_language("zh-HK".into()));
        assert!(!mili_supports_language("ja".into()));
        assert!(!mili_supports_language("fr".into()));
        assert!(!mili_supports_language("".into()));
    }

    #[test]
    fn builtin_voices_and_manifest_match_v031_release() {
        let voices = mili_builtin_voices();
        assert_eq!(voices.len(), 3);
        let ids: Vec<&str> = voices.iter().map(|v| v.id.as_str()).collect();
        assert_eq!(ids, vec!["mili.suqing", "mili.linxi", "mili.luchuan"]);
        assert_eq!(voices[0].gender, CharacterGender::F);
        assert_eq!(voices[1].gender, CharacterGender::F);
        assert_eq!(voices[2].gender, CharacterGender::M);

        let files = mili_bundle_files();
        assert_eq!(files.len(), 5);
        assert_eq!(files.iter().map(|f| f.size_bytes).sum::<u64>(), 8_458_272);
        assert!(files.iter().all(|f| f.sha256.len() == 64));
    }

    #[test]
    fn bilingual_frontend_handles_zh_en_and_code_switching() {
        let zh = ZhFrontend::new();
        let en = EnFrontend::new();

        let zh_sents = read_bilingual_sentences(&zh, &en, None, "一行人去中国银行。", None, 0, 0);
        assert_eq!(zh_sents.len(), 1);
        assert!((zh_sents[0].default_speed - CALIBRATED_SPEED_ZH).abs() < 1e-6);
        assert!(zh_sents[0].tones.iter().any(|&t| (1..=5).contains(&t)));

        let en_sents = read_bilingual_sentences(&zh, &en, None, "The morning rain stopped.", None, 0, 0);
        assert_eq!(en_sents.len(), 1);
        assert!((en_sents[0].default_speed - CALIBRATED_SPEED_EN).abs() < 1e-6);
        assert!(en_sents[0].tones.iter().any(|&t| (6..=8).contains(&t)));

        let cs_sents = read_bilingual_sentences(
            &zh,
            &en,
            None,
            "这个 audio pipeline 的 latency 非常低。",
            None,
            0,
            0,
        );
        assert_eq!(cs_sents.len(), 1);
        assert!((cs_sents[0].default_speed - CALIBRATED_SPEED_CS).abs() < 1e-6);
        assert!(cs_sents[0].tones.iter().any(|&t| (1..=5).contains(&t)));
        assert!(cs_sents[0].tones.iter().any(|&t| (6..=8).contains(&t)));
    }

    #[test]
    fn missing_bundle_returns_not_found() {
        let bogus = std::env::temp_dir().join("yy-mili-does-not-exist-xyz");
        assert!(!mili_bundle_installed(bogus.to_string_lossy().into_owned()));
        let err = MiliEngine::open(bogus.to_string_lossy().into_owned()).err().unwrap();
        match err {
            MiliError::Failed { kind, .. } => assert_eq!(kind, MiliErrorKind::NotFound),
        }
    }

    #[test]
    #[ignore = "requires downloaded mili-tts v0.3.1 bundle in MILI_SMOKE_DIR"]
    fn live_smoke_bilingual_synthesis_and_voice_hotswap() {
        let dir = std::env::var("MILI_SMOKE_DIR").expect("set MILI_SMOKE_DIR");
        assert!(mili_bundle_installed(dir.clone()), "manifest incomplete in {dir}");
        let engine = MiliEngine::open(dir).expect("open MiliEngine");
        assert!(engine.has_yomi(), "expected mili-yomi-zh loaded");

        let prompts = [
            "我们的太阳系有八大行星：水星、金星、地球。",
            "Have you ever noticed how quiet the city feels right after an evening summer rain?",
            "这个 audio pipeline 的 latency 非常低：不仅支持离线推理，还能实时切换三个不同的 voice。",
        ];

        for text in prompts {
            let mut per_voice = Vec::new();
            for voice in ["suqing", "linxi", "luchuan"] {
                let audio = engine
                    .synthesize(voice.into(), text.into(), 1.0, 0)
                    .unwrap_or_else(|e| panic!("synth {voice} failed: {e}"));
                assert_eq!(audio.sample_rate, 24_000);
                assert!(audio.samples.len() > 12_000, "{voice} audio too short");
                assert!(audio.samples.iter().all(|v| v.is_finite()));
                let rms = (audio.samples.iter().map(|v| (*v as f64) * (*v as f64)).sum::<f64>()
                    / audio.samples.len() as f64)
                    .sqrt();
                assert!(rms > 0.01, "{voice} audio silent: rms={rms}");
                assert!(!audio.words.is_empty(), "{voice} expected word timestamps");
                per_voice.push(audio.samples);
            }
            assert_ne!(per_voice[0], per_voice[1]);
            assert_ne!(per_voice[0], per_voice[2]);
            assert_ne!(per_voice[1], per_voice[2]);
        }
    }
}
