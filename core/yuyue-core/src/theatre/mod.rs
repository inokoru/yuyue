//! 有声剧 (`theatre`): decoupled Sound Director storyboard scripting, multi-engine L3
//! scene compilation (`SeedAudio15`, `ElevenDialogue`, `FishDrama3`, `Gemini38Multi`,
//! `QwenAudioNext`) with universal `L2Sequential` fallback, lightweight deterministic
//! Rust PCM mixing (-18 LUFS + `InnerOs` filter + rapid dialogue overlap + event timeline),
//! single-scene Retake, and M4B chapter/metadata stamping.
//!
//! Strictly decoupled from `cast/` (track A verbatim multi-voice reading): episode metadata
//! is stored under `theatre/<book>/sec_<n>` in `store`, while rendered audio files stay local
//! under `<book>/theatre/sec_<n>/`.

pub mod api;
pub mod compile;
pub mod director;
pub mod mix;

use serde::{Deserialize, Serialize};

pub use crate::cast::{CastMood, CastVoiceSlot, CharacterAge, CharacterGender};

/// Lifecycle state of one chapter's radio-drama episode.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TheatreStatus {
    #[default]
    Draft,
    Scripting,
    Rendering,
    Ready,
    Failed,
}

/// Target rendering backend for a chapter episode or individual scene.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TheatreEngine {
    /// ByteDance Seed Audio 1.5 (6-min full scene, <=6 reference voices, native stems).
    SeedAudio15,
    /// ElevenLabs v3 Text-to-Dialogue with millisecond timestamps.
    ElevenDialogue,
    /// Fish Audio Drama 3 (`<|speaker:N|>` multi-speaker synthesis).
    FishDrama3,
    /// Google Gemini 3.8 Flash TTS native multi-speaker screenplay.
    Gemini38Multi,
    /// Alibaba Qwen-Audio-3.1-TTS-Next single-pass dialogue + SFX + ambience.
    QwenAudioNext,
    /// Universal fallback: sequential L2 director TTS + Rust lightweight mix.
    #[default]
    L2Sequential,
}

/// Event type within a Sound Director scene timeline.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TheatreEventKind {
    #[default]
    Narration,
    Dialogue,
    /// Inner monologue / thought (OS), rendered with intimate EQ filter in L2 mix.
    InnerOs,
    /// Non-verbal foley / environmental sound effect cue.
    Sfx,
    /// Explicit dramatic breathing room / silence (800-2000 ms).
    Pause,
}

impl TheatreEventKind {
    pub fn parse(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "dialogue" | "speech" | "line" | "对白" | "台词" => Self::Dialogue,
            "inner_os" | "inner" | "os" | "thought" | "inner_thought" | "内心" | "独白" => {
                Self::InnerOs
            }
            "sfx" | "foley" | "sound" | "音效" => Self::Sfx,
            "pause" | "silence" | "beat" | "停顿" | "留白" => Self::Pause,
            _ => Self::Narration,
        }
    }
}

/// One cast speaker inside a `TheatreScene` (capped at <= 6 speakers per scene).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreSpeaker {
    /// Scene-local speaker token (`narrator`, `s1`, `s2`, ...).
    pub id: String,
    /// Optional link to `BookCast` character ID for cross-chapter consistency.
    pub char_id: Option<String>,
    pub name: String,
    pub gender: CharacterGender,
    pub age: CharacterAge,
    /// Five-dimension concrete acoustic persona (age + gender + register + timbre + cadence).
    pub voice_persona: String,
    /// Resolved native TTS voice ID (used by `L2Sequential` / `ElevenDialogue` / `FishDrama3` / `Gemini38Multi`).
    pub voice_id: Option<String>,
    /// Optional `VoiceCard` ID (6-10s reference clip) for zero-shot multi-speaker backends.
    pub voice_card_id: Option<String>,
}

/// One sequential timeline event in a `TheatreScene`, always anchored to `source_sentence`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreEvent {
    pub event_index: u32,
    pub kind: TheatreEventKind,
    pub speaker_id: Option<String>,
    pub text: String,
    pub direction: String,
    pub mood: CastMood,
    /// Original sentence index in the chapter so the player can jump straight back to prose.
    pub source_sentence: u32,
    pub duration_hint_ms: u32,
    /// Resolved playback start offset inside the rendered scene audio (ms).
    pub start_ms: u32,
    /// Resolved playback end offset inside the rendered scene audio (ms).
    pub end_ms: u32,
}

/// One dramatic scene (~450-900 zh chars / 2.5-4.5 min), independently renderable & retakable.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreScene {
    pub scene_index: u32,
    pub title: String,
    pub first_sentence: u32,
    pub last_sentence: u32,
    /// Unified acoustic space declaration (prevents pasted multi-booth sound).
    pub acoustic_space: String,
    /// Continuous low-level background ambience cue.
    pub ambience_cue: String,
    /// Optional restrained BGM cue (only on emotional turns/climaxes, low volume under voice).
    pub bgm_cue: Option<String>,
    pub speakers: Vec<TheatreSpeaker>,
    pub events: Vec<TheatreEvent>,
    pub estimated_secs: u32,
    pub duration_ms: u32,
    /// Relative path inside `<book>/theatre/sec_<n>/` (e.g. `scene_0.wav`).
    pub audio_rel_path: Option<String>,
    /// Optional relative directory holding separated vocal/BGM/SFX stems.
    pub stems_rel_dir: Option<String>,
    pub engine_used: Option<TheatreEngine>,
    /// Preserved prior take (V1) during and after a single-scene Retake for A/B comparison.
    #[serde(default)]
    pub prev_audio_rel_path: Option<String>,
    #[serde(default)]
    pub prev_duration_ms: u32,
    #[serde(default)]
    pub prev_events: Vec<TheatreEvent>,
    #[serde(default)]
    pub prev_engine_used: Option<TheatreEngine>,
    #[serde(default)]
    pub retake_note: Option<String>,
}

/// One chapter's complete audio-drama episode metadata.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreEpisode {
    pub book_id: String,
    pub section: u32,
    pub chapter_title: String,
    pub status: TheatreStatus,
    pub engine: TheatreEngine,
    pub error_message: Option<String>,
    pub scenes: Vec<TheatreScene>,
    pub total_duration_ms: u32,
    pub updated_at: i64,
}

/// Sound Director LLM prompt returned by Core for episode scripting or single-scene Retake.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreScriptPrompt {
    pub section: u32,
    pub part_index: u32,
    pub total_parts: u32,
    pub first_sentence: u32,
    pub last_sentence: u32,
    pub system_prompt: String,
    pub user_prompt: String,
    pub max_output_tokens: u32,
}

/// One sequential line compiled for `L2Sequential` rendering.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreCompiledLine {
    pub event_index: u32,
    pub kind: TheatreEventKind,
    pub speaker_id: Option<String>,
    pub voice_id: String,
    pub voice_persona: String,
    pub text: String,
    pub direction: String,
    pub mood: CastMood,
    pub prev_context: Option<String>,
    pub pause_after_ms: u32,
    pub overlap_prev_ms: u32,
    pub source_sentence: u32,
}

/// Engine-specific compiled payload for rendering one `TheatreScene`.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreCompiledPayload {
    pub engine: TheatreEngine,
    pub scene_index: u32,
    /// Formatted script text for script-based L3 engines (`SeedAudio15`, `FishDrama3`, `Gemini38Multi`, `QwenAudioNext`).
    pub script_text: String,
    /// Ready-to-POST JSON body for structured API backends (`ElevenDialogue`, `Gemini38Multi`, etc.).
    pub json_body: String,
    /// Sequential render lines for `L2Sequential` fallback (empty for pure single-pass L3 when unused, always populated as fallback).
    pub lines: Vec<TheatreCompiledLine>,
    /// Ordered speakers referenced by this scene (<= 6).
    pub speaker_refs: Vec<TheatreSpeaker>,
}

/// Input audio clip for `theatre_mix_scene_pcm`.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreMixClip {
    pub event_index: u32,
    pub kind: TheatreEventKind,
    pub samples: Vec<f32>,
    pub rate: u32,
    pub pause_after_ms: u32,
    pub overlap_prev_ms: u32,
    pub source_sentence: u32,
}

/// Resolved millisecond span for one event in the mixed scene output.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreEventTiming {
    pub event_index: u32,
    pub source_sentence: u32,
    pub start_ms: u32,
    pub end_ms: u32,
}

/// Output of `theatre_mix_scene_pcm`: normalized mono PCM + per-event timeline anchors.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct TheatreMixOutput {
    pub samples: Vec<f32>,
    pub rate: u32,
    pub duration_ms: u32,
    pub timings: Vec<TheatreEventTiming>,
}
