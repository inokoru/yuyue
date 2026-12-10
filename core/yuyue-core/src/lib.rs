//! 语阅 core: everything that is a rule rather than a pixel.
//!
//! Imports books and normalizes them into per-section HTML with sentence spans, keeps the
//! library, progress and settings in an operation log that syncs between devices, and plans
//! what to speak next. The apps (SwiftUI, Compose) call it through UniFFI; see `api`.

pub mod align;
pub mod api;
pub mod audio;
pub mod book;
mod book_archive;
pub mod changelog;
pub mod color_rules;
pub mod companion;
pub mod audiobook;
pub mod conflicts;
pub mod drama;
pub mod document;
pub mod dom;
pub mod epub;
pub mod error;
pub mod export;
pub mod fonts;
pub mod footnote;
pub mod forced;
pub mod hard;
pub mod i18n;
pub mod listening;
pub mod m4b;
pub mod mark_index;
pub mod markdown;
pub mod mobi;
pub mod normalize;
pub mod notes;
pub mod pagination;
pub mod paper;
pub mod playback;
pub mod podcast_hub;
pub mod punct;
pub mod reading;
pub mod records;
pub mod roles;
pub mod rules;
pub mod s3;
pub mod script;
pub mod mdict;
pub(crate) mod sections;
pub mod segment;
pub mod sensevoice;
pub mod shelf;
pub mod snapshot;
pub mod store;
pub mod text;
pub mod tracking;
pub mod translate;
pub mod txt;
pub mod txtlayout;
pub mod web_search;
pub mod words;

pub use api::*;
pub use align::*;
pub use audio::*;
pub use shelf::*;
pub use notes::*;
pub use mark_index::*;
pub use rules::*;
pub use color_rules::*;
pub use companion::*;
pub use mdict::*;
pub use pagination::*;
pub use paper::*;
pub use playback::*;
pub use footnote::*;
pub use txtlayout::*;
pub use podcast_hub::*;
pub use s3::*;
pub use translate::*;
pub use web_search::*;
pub use error::CoreError;

uniffi::setup_scaffolding!();
