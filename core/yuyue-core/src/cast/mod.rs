//! 分角色朗读 (`cast`): whole-chapter streaming speaker attribution, rolling character bible
//! with 5-dimension voice personas, deterministic native multi-voice casting, natural-language
//! director notes (`direction`) + structured `CastMood` / `UtteranceKind`, text-free `.yyscript`
//! sharing, decoupled dialogue bubbles, and 1ms Rust DSP audio polish.
//!
//! Design principles:
//! - Whole-chapter attribution by default (up to ~5500 chars / 75 quotes per chunk) with `FIX`
//!   backtracking for delayed attribution and a rolling Top-35 `BookCast`.
//! - Zero whole-chunk rejection: tolerant line-by-line parsing (`NEW` / `ALIAS` / `Q` / `FIX` / `SCENE`)
//!   with Simplified/Traditional normalization via `zhconv` and single-line fallback.
//! - Pure native multi-voice decoupling: any existing Yuyue voice (Edge, Cloud,
//!   Kokoro, Cloned, System) can serve as Narrator or Troupe actor, with first-class acting pass-through.
//! - Pure rules & DSP live here so macOS, iOS, Android, and Windows behave identically.

pub mod api;
pub mod audio;
pub mod caster;
pub mod chunk;
pub mod protocol;
pub mod yyscript;

use serde::{Deserialize, Serialize};

pub use crate::drama::{CharacterAge, CharacterGender, SegKind};

/// How multi-voice playback renders a book's dialogue.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CastMode {
    /// Normal single-voice reading (100% narrator voice).
    #[default]
    Off,
    /// Zero-LLM instant punctuation split: Narrator voice vs unified Dialogue voice.
    DualVoice,
    /// Native multi-voice troupe: distinct TTS voices per character + director acting notes.
    Troupe,
}

/// Speech delivery register for an attributed quote.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum UtteranceKind {
    /// Spoken out loud by a character.
    #[default]
    Dialogue,
    /// Inner monologue / thought (OS).
    InnerThought,
    /// Written notice, broadcast, or web-novel system announcement.
    SystemAnnounce,
}

impl UtteranceKind {
    pub fn parse(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "thought" | "inner_thought" | "os" | "内心" | "心理" | "独白" => {
                UtteranceKind::InnerThought
            }
            "system" | "system_announce" | "announce" | "系统" | "广播" | "播报" => {
                UtteranceKind::SystemAnnounce
            }
            _ => UtteranceKind::Dialogue,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            UtteranceKind::Dialogue => "dialogue",
            UtteranceKind::InnerThought => "inner_thought",
            UtteranceKind::SystemAnnounce => "system_announce",
        }
    }
}

/// Structured fallback mood parsed from the attribution protocol (for enum-based TTS backends;
/// modern L2/L3 backends additionally receive the full natural-language `direction`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CastMood {
    #[default]
    Neutral,
    Calm,
    Warm,
    Happy,
    Angry,
    Sad,
    Tense,
    Soft,
    Whisper,
    Shout,
    Mocking,
    Tender,
}

impl CastMood {
    pub fn parse(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "calm" | "平" | "平静" => CastMood::Calm,
            "warm" | "温" | "温和" => CastMood::Warm,
            "happy" | "joy" | "笑" | "开心" | "高兴" => CastMood::Happy,
            "angry" | "怒" | "生气" | "愤怒" => CastMood::Angry,
            "sad" | "悲" | "难过" | "哀" => CastMood::Sad,
            "tense" | "anxious" | "fear" | "紧" | "紧张" | "急" => CastMood::Tense,
            "soft" | "gentle" | "轻" | "轻声" => CastMood::Soft,
            "whisper" | "低" | "低声" | "耳语" => CastMood::Whisper,
            "shout" | "yell" | "喊" | "大喊" => CastMood::Shout,
            "mocking" | "sarcastic" | "嘲" | "冷笑" | "讽" => CastMood::Mocking,
            "tender" | "柔" | "温柔" => CastMood::Tender,
            _ => CastMood::Neutral,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            CastMood::Neutral => "neutral",
            CastMood::Calm => "calm",
            CastMood::Warm => "warm",
            CastMood::Happy => "happy",
            CastMood::Angry => "angry",
            CastMood::Sad => "sad",
            CastMood::Tense => "tense",
            CastMood::Soft => "soft",
            CastMood::Whisper => "whisper",
            CastMood::Shout => "shout",
            CastMood::Mocking => "mocking",
            CastMood::Tender => "tender",
        }
    }
}

/// How a chapter's speaker attribution was obtained.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum CastScriptSource {
    #[default]
    None,
    Llm,
    Imported,
    Manual,
}

/// Per-book multi-voice configuration (synced via `store`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastConfig {
    pub enabled: bool,
    pub mode: CastMode,
    /// Preset slug: `edge_free`, `cloud_director`, `offline_kokoro`, `custom`.
    pub troupe_preset: String,
    /// Narrator voice ID (None = book's normal reading voice; accepts any Yuyue voice).
    pub narrator_voice: Option<String>,
    /// Unified dialogue fallback voice ID (used in `DualVoice` and for unattributed quotes).
    pub dialogue_voice: Option<String>,
    /// Light drama ("轻剧化"): omit pure speech tags like `宝玉道：` before attributed quotes.
    pub skip_speech_tags: bool,
}

impl Default for CastConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            mode: CastMode::Off,
            troupe_preset: "edge_free".into(),
            narrator_voice: None,
            dialogue_voice: None,
            skip_speech_tags: false,
        }
    }
}

/// One character in a book's rolling cast, spoiler-filtered up to the reader's current chapter.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastCharacter {
    pub id: String,
    pub name: String,
    pub aliases: Vec<String>,
    pub gender: CharacterGender,
    pub age: CharacterAge,
    /// Five-dimension concrete acoustic persona (age + gender + register + timbre + cadence).
    pub voice_persona: String,
    pub lines_here: u32,
    pub lines_so_far: u32,
    pub first_section: u32,
    pub avatar: String,
    pub color: String,
    pub voice_override: Option<String>,
    pub bubble_right: bool,
}

/// A native TTS voice slot offered by the host app to Core's deterministic caster.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastVoiceSlot {
    pub id: String,
    pub gender: CharacterGender,
    pub age: CharacterAge,
}

/// Prompt payload for one chapter/window chunk (up to ~5500 chars / <= 75 quotes).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastChunkPrompt {
    pub chunk_index: u32,
    pub total_chunks: u32,
    pub quote_count: u32,
    pub system_prompt: String,
    pub user_prompt: String,
    pub cache_prefix_len: u32,
    pub max_output_tokens: u32,
}

/// Result of feeding streamed or completed LLM lines back into Core.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastApplyResult {
    pub applied_quotes: u32,
    pub total_quotes: u32,
    pub new_characters: u32,
    pub chunk_done: bool,
    pub section_done: bool,
}

/// Attribution progress for a single chapter/section.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastSectionStatus {
    pub total_chunks: u32,
    pub done_chunks: u32,
    pub total_quotes: u32,
    pub attributed_quotes: u32,
    pub has_dialogue: bool,
    pub script_source: CastScriptSource,
}

/// One resolved, coalesced speakable segment for the audio player, carrying full acting context.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct CastPlaySegment {
    pub sentence: u32,
    pub start: u32,
    pub end: u32,
    pub text: String,
    pub is_dialogue: bool,
    pub utterance_kind: UtteranceKind,
    pub role_id: Option<String>,
    pub role_name: Option<String>,
    pub gender: CharacterGender,
    pub voice_id: String,
    pub voice_persona: String,
    pub mood: CastMood,
    /// Concise natural-language acting direction (<= 14 chars), passed directly to L2/L3 engines.
    pub direction: String,
    /// Preceding spoken context (<= 120 chars) for context-aware synthesis engines.
    pub prev_context: Option<String>,
    pub pause_after_ms: u32,
    pub cache_key: String,
}

/// User edits from the minimal `角色` sheet.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum CastEditOp {
    SetVoice { char_id: String, voice_id: Option<String> },
    SetPersona { char_id: String, persona: String },
    SetGender { char_id: String, gender: CharacterGender },
    SetAge { char_id: String, age: CharacterAge },
    SetBubbleRight { char_id: String, right: bool },
    Rename { char_id: String, name: String },
    AddAlias { char_id: String, alias: String },
    Merge { source_id: String, target_id: String },
    RemoveCharacter { char_id: String },
}

/// User single-line tap-to-fix override on a quote/bubble.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum CastLinePick {
    Character { id: String },
    NewCharacter { name: String, gender: CharacterGender },
    Group,
    NotSpeech,
    Clear,
}

/// One dialogue quote for Reader WebView `setBubbles` (100% compatible with `reader/src/bubbles.ts`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct BubbleLine {
    pub first: u32,
    pub last: u32,
    pub start: u32,
    pub end: u32,
    pub who: Option<String>,
    pub role_id: Option<String>,
    pub avatar: String,
    pub color: String,
    pub right: bool,
    pub quote_index: u32,
    pub utterance_kind: UtteranceKind,
    pub mood: CastMood,
    pub direction: String,
}

/// Polished mono PCM returned by the 1ms Rust DSP helper.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct CastAudioPolish {
    pub samples: Vec<f32>,
    pub rate: u32,
    pub duration_ms: u32,
}

// ── Internal persisted records ────────────────────────────────────────────────

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SpeakerRef {
    Character { id: String },
    Npc { gender: CharacterGender, age: CharacterAge },
    Group,
    NotSpeech,
    Unattributed,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredCharacter {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub aliases: Vec<String>,
    #[serde(default = "default_gender")]
    pub gender: CharacterGender,
    #[serde(default = "default_age")]
    pub age: CharacterAge,
    #[serde(default)]
    pub voice_persona: String,
    #[serde(default)]
    pub first_section: u32,
    #[serde(default)]
    pub last_seen_section: u32,
    #[serde(default)]
    pub total_lines: u32,
    #[serde(default)]
    pub voice_override: Option<String>,
    #[serde(default)]
    pub bubble_right: bool,
}

fn default_gender() -> CharacterGender {
    CharacterGender::Unknown
}

fn default_age() -> CharacterAge {
    CharacterAge::Unknown
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredBookCast {
    #[serde(default = "default_next_id")]
    pub next_id: u32,
    #[serde(default)]
    pub characters: Vec<StoredCharacter>,
    #[serde(default)]
    pub last_scene_chars: Vec<String>,
}

impl Default for StoredBookCast {
    fn default() -> Self {
        Self {
            next_id: 1,
            characters: Vec::new(),
            last_scene_chars: Vec::new(),
        }
    }
}

fn default_next_id() -> u32 {
    1
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredQuoteLabel {
    pub quote_index: u32,
    pub anchor_hash: String,
    pub speaker: SpeakerRef,
    #[serde(default)]
    pub addressee: Option<String>,
    #[serde(default)]
    pub utterance_kind: UtteranceKind,
    #[serde(default)]
    pub mood: CastMood,
    #[serde(default)]
    pub direction: String,
    #[serde(default)]
    pub manual: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredSectionScript {
    pub section: u32,
    pub chapter_hash: String,
    #[serde(default)]
    pub source: CastScriptSource,
    #[serde(default)]
    pub done_chunks: Vec<u32>,
    #[serde(default)]
    pub scene_chars: Vec<String>,
    #[serde(default)]
    pub labels: Vec<StoredQuoteLabel>,
}

// ── Shared deterministic helpers ──────────────────────────────────────────────

const PALETTE: [&str; 7] = [
    "#3E6FA8", "#B5523E", "#A87A1F", "#3E8F62", "#7A5AA6", "#A4506F", "#5E7F86",
];

/// Deterministic character color derived from canonical name (Simplified-normalized).
pub fn color(name: &str) -> &'static str {
    let norm = norm_name(name);
    let h = fnv1a_32(norm.as_bytes()) as usize;
    PALETTE[h % PALETTE.len()]
}

/// Deterministic 32-bit FNV-1a hash (cross-platform stable; never process-randomized).
pub fn fnv1a_32(bytes: &[u8]) -> u32 {
    let mut h: u32 = 0x811c_9dc5;
    for &b in bytes {
        h ^= b as u32;
        h = h.wrapping_mul(0x0100_0193);
    }
    h
}

/// Deterministic 64-bit FNV-1a hash.
pub fn fnv1a_64(bytes: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in bytes {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

/// Normalizes a character name for deduplication across Traditional/Simplified & case differences.
pub fn norm_name(raw: &str) -> String {
    let trimmed = raw
        .trim()
        .trim_matches(|c: char| matches!(c, '「' | '」' | '『' | '』' | '“' | '”' | '"' | '\'' | '[' | ']' | '(' | ')' | '（' | '）'));
    if trimmed.is_empty() {
        return String::new();
    }
    let simp = zhconv::zhconv(trimmed, zhconv::Variant::ZhHans);
    simp.chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

/// Whether two names clearly refer to the same person (exact match after Simp/Trad + trailing `儿`).
pub fn names_match(a: &str, b: &str) -> bool {
    let na = norm_name(a);
    let nb = norm_name(b);
    if na.is_empty() || nb.is_empty() {
        return false;
    }
    if na == nb {
        return true;
    }
    let ta = na.trim_end_matches('儿');
    let tb = nb.trim_end_matches('儿');
    !ta.is_empty() && ta == tb
}

/// Single-character avatar for bubbles & cast sheet: prefers the last char unique among peers.
pub fn avatar(name: &str, among: &[String]) -> String {
    let others: String = among
        .iter()
        .filter(|n| !names_match(n, name))
        .map(String::as_str)
        .collect();
    let chars: Vec<char> = name.chars().collect();
    chars
        .iter()
        .rev()
        .find(|c| !others.contains(**c))
        .or(chars.first())
        .map(|c| c.to_string())
        .unwrap_or_else(|| "?".into())
}

pub fn parse_gender(raw: &str) -> CharacterGender {
    match raw.trim().to_ascii_lowercase().as_str() {
        "m" | "male" | "男" | "男性" => CharacterGender::M,
        "f" | "female" | "女" | "女性" => CharacterGender::F,
        _ => CharacterGender::Unknown,
    }
}

pub fn parse_age(raw: &str) -> CharacterAge {
    match raw.trim().to_ascii_lowercase().as_str() {
        "child" | "kid" | "童" | "儿童" | "孩童" => CharacterAge::Child,
        "teen" | "少年" | "少女" => CharacterAge::Teen,
        "young" | "青年" | "年轻" => CharacterAge::Young,
        "middle" | "middle_aged" | "中年" => CharacterAge::Middle,
        "old" | "elder" | "elderly" | "老年" | "老" => CharacterAge::Old,
        _ => CharacterAge::Unknown,
    }
}

pub fn gender_code(g: CharacterGender) -> &'static str {
    match g {
        CharacterGender::M => "M",
        CharacterGender::F => "F",
        CharacterGender::Unknown => "U",
    }
}

pub fn age_code(a: CharacterAge) -> &'static str {
    match a {
        CharacterAge::Child => "child",
        CharacterAge::Teen => "teen",
        CharacterAge::Young => "young",
        CharacterAge::Middle => "middle",
        CharacterAge::Old => "old",
        CharacterAge::Unknown => "unknown",
    }
}
