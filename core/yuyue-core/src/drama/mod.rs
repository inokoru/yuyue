//! Offline neural TTS voices (`Kokoro`), voice-cloning reference cards (`VoiceCard`),
//! speech-span splitting, phoneme stripping, and voice-sample acoustic checks.
//!
//! Multi-character attribution, casting, bubbles, and acting pass-through live in `crate::cast`.

pub mod card;
pub mod cards_api;
pub mod kokoro;
mod kokoro_model;
pub mod phoneme;
pub mod spans;
pub mod speaker;

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize, uniffi::Enum)]
pub enum SegKind {
    Narration,
    Speech,
    Thought,
    /// A letter, a poem, a notice: read in its writer's voice when known, the narrator's otherwise.
    Quoted,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum CharacterGender {
    M,
    F,
    Unknown,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum CharacterAge {
    Child,
    Teen,
    Young,
    Middle,
    Old,
    Unknown,
}
