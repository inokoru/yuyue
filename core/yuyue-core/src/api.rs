//! What the apps call (through UniFFI): one `YuyueCore` per app, opened on its data folder.
//!
//! ```text
//! <data>/library.db   the operation log (store.rs)
//! <data>/books/<id>/  one folder per book (book.rs)
//! ```
//!
//! Entities in the log:
//! - `book/<id>`: `title`, `authors`, `language`, `format`, `addedAt`, `openedAt`, `deleted`,
//!   `deletedAt`, `finished`; collections are in `shelf`
//! - `progress/<book>/<device>`: `position` = `{section, sentence, fraction, at}`
//! - `settings/reader`: one field per setting, so changes made on two devices merge
//! - `device/<id>`: `name`, `platform`

use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use percent_encoding::percent_decode_str;
use serde_json::{Value, json};

use crate::book::{self, Format, Manifest};
use crate::document::{self, Font, LayoutMode, PageSettings, Paging, Paper, ReadHighlightStyle, WritingDirection};
use crate::epub::Kind;
use crate::error::{CoreError, Result};
use crate::shelf::ReadingStatus;
use crate::store::{Batch, Store, Version};

/// A device sharing the library (`devices`), and the book it read last.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct DeviceInfo {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub this_device: bool,
    /// The book it read last, how far through, and when (wall-clock ms).
    pub last_book: Option<String>,
    pub last_fraction: Option<f64>,
    pub last_at: Option<i64>,
    /// When this device last completed a sync upload (wall-clock ms).
    #[uniffi(default = None)]
    pub synced_at: Option<i64>,
}

/// Per-book clearable section cache size (`sections.pak` / legacy `s/`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BookSectionCache {
    pub book_id: String,
    pub bytes: u64,
}

/// Summary of on-disk normalized section caches (`sections.pak` and legacy `s/`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SectionCacheStats {
    /// Total bytes used by active books' section caches on disk.
    pub total_bytes: u64,
    /// Bytes that can be safely cleared now (intact source file, not a 文字版).
    pub clearable_bytes: u64,
    /// Number of active books currently holding a section cache on disk.
    pub cached_books: u32,
    /// Number of active books whose section cache can be safely cleared now.
    pub clearable_books: u32,
    /// Per-book breakdown of clearable section caches (`book_id`, `bytes`).
    pub clearable_entries: Vec<BookSectionCache>,
}

/// Outcome of pruning or clearing normalized section caches (`prune_section_cache`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SectionCacheCleanResult {
    /// Number of books whose section cache was evicted.
    pub cleared_books: u32,
    /// Total bytes reclaimed (evicted caches plus legacy `s/` folders compacted into `sections.pak`).
    pub freed_bytes: u64,
}

struct ActiveSectionCache {
    id: String,
    dir: PathBuf,
    format: Format,
    bytes: u64,
    last_used_ms: i64,
    is_text_version: bool,
    has_legacy: bool,
}

/// Platform-owned external source pointer (e.g., Android SAF content URI + optional ZIP entry name).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ExternalSourceInfo {
    pub uri: String,
    pub entry: Option<String>,
}

/// Streaming BLAKE3 book ID hasher so mobile hosts (e.g. Android SAF) can hash large PDFs
/// directly from an InputStream without creating a temporary disk copy.
#[derive(uniffi::Object)]
pub struct BookIdHasher {
    inner: Mutex<blake3::Hasher>,
}

#[uniffi::export]
impl BookIdHasher {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            inner: Mutex::new(blake3::Hasher::new()),
        })
    }

    pub fn update(&self, chunk: Vec<u8>) {
        lock(&self.inner).update(&chunk);
    }

    pub fn finish(&self) -> String {
        lock(&self.inner).finalize().to_hex()[..32].to_string()
    }
}

/// What 同步这些 can leave out. Books, collections and devices always go.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SyncPart {
    /// 进度和书签, with the time spent reading.
    Reading,
    /// 笔记和生词.
    Notes,
    /// 设置和替换规则.
    Settings,
}

impl SyncPart {
    fn prefixes(self) -> &'static [&'static str] {
        match self {
            SyncPart::Reading => &["progress/", "bookmark/", "time/", "days/", "listen/", "drama/", "cast/", "theatre/", "pod_channel/", "pod_issue/", "coverage/", "coverage_gen/", "coverage_node/"],
            SyncPart::Notes => &["mark/", "word/", "pod_clip/", "pod_interrupt/", "chapter_summary/"],
            SyncPart::Settings => &["settings/", "rule/", "color_rule/", "clones"],
        }
    }
}

fn without(batch: &mut Batch, parts: &[SyncPart]) {
    batch.ops.retain(|op| !parts.iter().any(|p| p.prefixes().iter().any(|x| op.entity.starts_with(x))));
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BookFormat {
    Epub,
    Txt,
    Markdown,
    Pdf,
    /// A Kindle book (MOBI, AZW3), read like an EPUB.
    Mobi,
    /// 有声书 on its own: listened to, not read (`audiobook`).
    Audio,
    /// 播客: an episode written for one of the reader's shows.
    Podcast,
}

/// What the app read from a PDF with the system's viewer.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PdfInfo {
    pub pages: u32,
    /// The document's own title and author, when it has sensible ones.
    pub title: Option<String>,
    pub authors: Vec<String>,
    /// Characters of text over all pages, for 还剩多久; 0 for a scan.
    pub characters: u64,
    /// The first page, as a JPEG.
    pub cover: Option<Vec<u8>>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum SectionKind {
    Text,
    Image,
    /// Licence pages: shown, never spoken.
    Boilerplate,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct BookSummary {
    pub id: String,
    pub title: String,
    pub authors: Vec<String>,
    pub language: String,
    pub format: BookFormat,
    /// Absolute path of the cover image, if the book has one.
    pub cover_path: Option<String>,
    pub added_at: i64,
    pub opened_at: Option<i64>,
    /// When it was marked 读完, if it was.
    pub finished_at: Option<i64>,
    /// 0–1, from the most recent position on any device.
    pub progress: f64,
    /// 想读 / 在读 / 读完, kept by the app.
    pub status: ReadingStatus,
    /// Ids of the collections the book is in.
    pub collections: Vec<String>,
    pub read_minutes: u32,
    pub listen_minutes: u32,
    /// The book's files are on this device (the library syncs; files don't, yet).
    pub available: bool,
    /// A PDF's current page, 1-based (0 before opening).
    pub page: u32,
    /// Kept only as a record: a paper book, one read elsewhere, or one whose files were let go.
    #[uniffi(default = false)]
    pub record: bool,
    /// 你的评分, 1–5.
    #[uniffi(default = None)]
    pub rating: Option<u8>,
    /// 短评.
    #[uniffi(default = None)]
    pub comment: Option<String>,
    #[uniffi(default = [])]
    pub tags: Vec<String>,
    /// When it was begun.
    #[uniffi(default = None)]
    pub started_at: Option<i64>,
    /// Furthest progress ever reached across devices (`0.0..=1.0`, monotonic when revisiting earlier pages).
    #[uniffi(default = 0.0)]
    pub furthest_progress: f64,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SectionSummary {
    pub title: Option<String>,
    pub kind: SectionKind,
    pub linear: bool,
    pub continued: bool,
    /// The section's language (the book's unless the section says otherwise).
    pub lang: String,
    pub sentences: u32,
    pub units: u32,
    /// A PDF's pages; its positions count pages instead of sentences.
    pub pages: u32,
    /// An audiobook chapter's length in milliseconds; its positions count milliseconds.
    #[uniffi(default = 0)]
    pub ms: u32,
    /// Half-open `[start, end)` sentence ranges skipped during continuous speech (e.g. Markdown code blocks).
    #[uniffi(default = [])]
    pub speech_skip: Vec<crate::book::SentenceRange>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct TocItem {
    pub title: String,
    pub depth: u16,
    pub section: u32,
    pub anchor: Option<String>,
    /// First sentence index at or after this TOC entry within `section`, when known.
    #[uniffi(default = None)]
    pub sentence: Option<u32>,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct BookDetail {
    pub summary: BookSummary,
    /// The section reading starts at, past covers and licence pages.
    pub start: u32,
    pub sections: Vec<SectionSummary>,
    pub toc: Vec<TocItem>,
    /// Whether the book itself declares vertical right-to-left reading (EPUB `rtl` / `vertical-rl`).
    #[uniffi(default = false)]
    pub vertical: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Position {
    pub section: u32,
    pub sentence: u32,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Progress {
    pub position: Position,
    /// 0–1 through the main text.
    pub fraction: f64,
    pub device: String,
    pub device_name: Option<String>,
    pub this_device: bool,
    /// Wall-clock milliseconds when it was saved.
    pub at: i64,
}

/// The reading settings that follow the reader from device to device.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ReaderSettings {
    pub paper: Paper,
    pub mode: LayoutMode,
    pub font: Option<Font>,
    pub font_size: f64,
    pub line_height: Option<f64>,
    pub paragraph_spacing: Option<f64>,
    pub justify: Option<bool>,
    pub indent: Option<bool>,
    pub compress: bool,
    /// 我的纸 the page is on, over `paper` (which is then the preset it reads like, so an app
    /// that doesn't know the paper still shows something close).
    #[uniffi(default = None)]
    pub custom_paper: Option<String>,
    /// A face beyond the built-in ones (`fonts`): `notoserif`, `file:<name>`, `local:<family>`.
    /// `font` is then the built-in face it reads like.
    #[uniffi(default = None)]
    pub font_face: Option<String>,
    /// Body line length, from narrower (0) through 适中 (0.5, about 31 characters) to 全宽 (1).
    /// Each device turns this into margins; a book with its own typography keeps its own value.
    #[uniffi(default = 0.5)]
    pub body_width: f64,
    /// How the sentence being read aloud is highlighted (`None` = `Text`).
    #[uniffi(default = None)]
    pub read_highlight: Option<ReadHighlightStyle>,
    /// Read-aloud highlight color: `None` (paper default), swatch id ("indigo".."slate"), or `#RRGGBB`.
    #[uniffi(default = None)]
    pub read_highlight_color: Option<String>,
    /// Body font weight (`None` = default; otherwise 100..=900, e.g. 300/400/500/600/700).
    #[uniffi(default = None)]
    pub font_weight: Option<u16>,
    /// Writing direction preference (`None` = `Auto`, following the book's own layout).
    #[uniffi(default = None)]
    pub writing: Option<WritingDirection>,
    #[uniffi(default = None)]
    pub insets: Option<ReaderInsets>,
}

impl Default for ReaderSettings {
    fn default() -> Self {
        let p = PageSettings::default();
        ReaderSettings {
            paper: p.paper,
            mode: p.mode,
            font: p.font,
            font_size: p.font_size,
            line_height: p.line_height,
            paragraph_spacing: p.paragraph_spacing,
            justify: p.justify,
            indent: p.indent,
            compress: p.compress,
            custom_paper: None,
            font_face: None,
            body_width: 0.5,
            read_highlight: None,
            read_highlight_color: None,
            font_weight: None,
            writing: None,
            insets: None,
        }
    }
}

/// Physical edges in logical pixels. None follows the current automatic body width.
/// Top and bottom are extra space inside the device's safe area and reader controls.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct ReaderInsets {
    pub left: Option<f64>,
    pub right: Option<f64>,
    pub top: f64,
    pub bottom: f64,
    pub split_sides: bool,
    pub split_vertical: bool,
}

/// Keep user preferences intact when moving to a smaller display. Native callers supply
/// their existing default geometry (including status bars, folds and control clearance).
#[uniffi::export]
pub fn resolve_reader_geometry(
    mut page: PageGeometry,
    insets: Option<ReaderInsets>,
    width: f64,
    height: f64,
    side_floor: f64,
) -> PageGeometry {
    let Some(edges) = insets else { return page };
    let pitch = width / f64::from(page.columns.max(1));
    let cap = ((pitch - 196.0) / 2.0).floor().max(6.0);
    let side = |value: Option<f64>| match value {
        Some(v) if v.is_finite() => v.round().clamp(6.0, cap).max(side_floor),
        _ => page.margin,
    };
    let left = side(edges.left);
    let right = if edges.split_sides { side(edges.right) } else { left };
    page.margin = (left + right) / 2.0;
    page.margin_shift = (left - right) / 2.0;
    // 22 is the neutral slider value. Never subtract space reserved for system chrome.
    let cap = ((height - page.top - page.bottom - 120.0) / 2.0 + 22.0).floor().clamp(22.0, 96.0);
    let offset = |n: f64| if n.is_finite() { n.round().clamp(0.0, cap) - 22.0 } else { 0.0 };
    page.top = (page.top + offset(edges.top)).max(0.0);
    page.bottom = (page.bottom + offset(if edges.split_vertical { edges.bottom } else { edges.top })).max(0.0);
    page
}

/// What each device decides about the page itself.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PageGeometry {
    pub paging: Paging,
    pub margin: f64,
    pub top: f64,
    pub bottom: f64,
    pub columns: u8,
    pub reduced_motion: bool,
    /// Half the difference, so column gap stays exactly twice the mean margin.
    #[uniffi(default = 0.0)]
    pub margin_shift: f64,
}

/// The answer to a request the WebView makes for a book URL.
#[derive(Clone, Debug, PartialEq, uniffi::Enum)]
pub enum Served {
    Html { body: String },
    File { path: String, mime: String },
    Bytes { data: Vec<u8>, mime: String },
    NotFound,
}

#[derive(uniffi::Object)]
pub struct YuyueCore {
    pub(crate) books_dir: PathBuf,
    /// Declared before `store` so pooled read-only SQLite handles close before `Store::drop`
    /// runs `PRAGMA wal_checkpoint(TRUNCATE)`.
    pub(crate) read_pool: crate::store::ReadPool,
    pub(crate) device_id: String,
    pub(crate) rules_gen: Arc<AtomicU64>,
    pub(crate) color_rules_gen: Arc<AtomicU64>,
    pub(crate) script_gen: Arc<AtomicU64>,
    pub(crate) mark_index_epoch: Arc<AtomicU64>,
    pub(crate) store: Mutex<Store>,
    /// Cached manifests: `(manifest, verified_for_open)`. Shelf loads store `false` for TXT/legacy
    /// manifests so `books()` stays in-memory without bypassing `manifest()`'s lazy migration.
    pub(crate) manifests: Mutex<HashMap<String, (Arc<Manifest>, bool)>>,
    pub(crate) manifest_epoch: AtomicU64,
    pub(crate) word_index: Mutex<Option<crate::words::BookWordIndex>>,
    /// Cached compiled replace+script rules per `(book_id, speech)`, keyed by `(rules_gen, script_gen)`.
    pub(crate) rules_cache: Mutex<HashMap<(String, bool), ((u64, u64), Arc<crate::rules::Rules>)>>,
    /// Cached compiled color rules per `book_id`, keyed by `color_rules_gen`.
    pub(crate) color_rules_cache: Mutex<HashMap<String, (u64, Arc<Vec<crate::color_rules::PreparedColorRule>>)>>,
    /// Small LRU cache of transformed section HTML shared between `section_document` and `section_color_layers`.
    pub(crate) section_html_cache: Mutex<Vec<((String, u32, u64, u64), Arc<String>)>>,
    /// Books whose `sections.pak` mtime was already touched during this session (for LRU ordering).
    pub(crate) touched_section_caches: Mutex<std::collections::HashSet<String>>,
    /// Cached `@font-face` CSS keyed by sorted `(filename, len, mtime_nanos)` entries in `fonts/`.
    pub(crate) font_faces_cache: Mutex<Option<(Vec<(String, u64, u128)>, Arc<String>)>>,
    /// Cached EPUB descriptions keyed by `book_id` so BookRecordPage avoids re-opening `original.epub`.
    pub(crate) descriptions_cache: Mutex<HashMap<String, Option<String>>>,
    /// 分角色与实时变声: cached section layouts, paragraph starts, and dialogue detection.
    pub(crate) cast: crate::cast::api::CastState,
    /// 有声书: tasks out.
    pub(crate) audiobook: crate::audiobook::api::AudiobookState,
    /// 书伴: cached text revisions, active frozen turns, and scoped search cache.
    pub(crate) companion: crate::companion::session::CompanionState,
    /// One-shot user-facing notices produced during import (e.g. Markdown coexisting with legacy TXT).
    pub(crate) import_notices: Mutex<HashMap<String, String>>,
}

pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

pub(crate) fn new_hex_id() -> String {
    format!("{:016x}", getrandom::u64().unwrap_or_else(|_| now_ms() as u64 ^ (std::process::id() as u64) << 40))
}

pub(crate) fn check_hex_id(id: &str, what: &'static str) -> Result<()> {
    if id.len() == 16 && id.bytes().all(|b| b.is_ascii_hexdigit()) {
        Ok(())
    } else {
        Err(CoreError::not_found(what))
    }
}

pub(crate) fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

#[uniffi::export]
impl YuyueCore {
    /// Opens (or creates) the library in `data_dir` and records this device's name.
    #[uniffi::constructor]
    pub fn open(data_dir: String, device_name: String, platform: String) -> Result<Arc<YuyueCore>> {
        let dir = PathBuf::from(data_dir);
        let books_dir = dir.join("books");
        std::fs::create_dir_all(&books_dir)?;
        book::cleanup_and_prune_library(&books_dir);
        let db_path = dir.join("library.db");
        let mut store = Store::open(&db_path)?;
        migrate_local_font_sizes(&mut store)?;
        crate::translate::migrate_endpoint_confirmations(&mut store)?;
        let device_id = store.device().to_string();
        let rules_gen = store.rules_gen_atomic();
        let color_rules_gen = store.color_rules_gen_atomic();
        let script_gen = store.script_gen_atomic();
        let mark_index_epoch = store.mark_index_epoch_atomic();
        let entity = format!("device/{device_id}");
        let current = store.fields(&entity)?;
        let mut changed = Vec::new();
        if current.get("name") != Some(&json!(device_name)) {
            changed.push(("name", json!(device_name)));
        }
        if current.get("platform") != Some(&json!(platform)) {
            changed.push(("platform", json!(platform)));
        }
        if !changed.is_empty() {
            store.set_fields(&entity, &changed)?;
        }
        Ok(Arc::new(YuyueCore {
            books_dir,
            read_pool: crate::store::ReadPool::new(db_path),
            device_id,
            rules_gen,
            color_rules_gen,
            script_gen,
            mark_index_epoch,
            store: Mutex::new(store),
            manifests: Default::default(),
            manifest_epoch: AtomicU64::new(book::manifest_epoch()),
            word_index: Default::default(),
            rules_cache: Default::default(),
            color_rules_cache: Default::default(),
            section_html_cache: Default::default(),
            touched_section_caches: Default::default(),
            font_faces_cache: Default::default(),
            descriptions_cache: Default::default(),
            cast: Default::default(),
            audiobook: Default::default(),
            companion: Default::default(),
            import_notices: Default::default(),
        }))
    }

    pub fn device_id(&self) -> String {
        self.device_id.clone()
    }

    /// Imports a book file (EPUB, MOBI, PDF, TXT, Markdown). Importing the same file again returns the same book.
    pub fn import_book(&self, path: String) -> Result<BookSummary> {
        let imported = book::import_with_dir(&self.books_dir, Path::new(&path), None)?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Imports a book file with an explicitly authorized directory for resolving relative images (folder imports).
    pub fn import_book_in_dir(&self, path: String, resource_dir: String) -> Result<BookSummary> {
        let imported = book::import_with_dir(&self.books_dir, Path::new(&path), Some(Path::new(&resource_dir)))?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Adds a desktop file in place, with only generated reader data kept in the library.
    pub fn link_book(&self, path: String) -> Result<BookSummary> {
        let imported = book::link_with_dir(&self.books_dir, Path::new(&path), None)?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Adds a desktop file in place while granting an explicit folder for relative Markdown images.
    pub fn link_book_in_dir(&self, path: String, resource_dir: String) -> Result<BookSummary> {
        let imported = book::link_with_dir(&self.books_dir, Path::new(&path), Some(Path::new(&resource_dir)))?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Links a single book entry inside a local `.zip` archive in place (no extracted `original.*` copy kept).
    pub fn link_zip_entry(&self, archive_path: String, entry_name: String, entry_index: u32) -> Result<BookSummary> {
        let imported = book::link_zip_entry(
            &self.books_dir,
            Path::new(&archive_path),
            &entry_name,
            Some(entry_index as usize),
        )?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Builds reader data from a temporary staged file while recording an external platform URI
    /// (e.g., Android SAF) as the book's source, without keeping `original.*` inside the library.
    pub fn link_external_book(
        &self,
        staged_path: String,
        external_uri: String,
        external_entry: Option<String>,
        resource_dir: Option<String>,
    ) -> Result<BookSummary> {
        let imported = book::link_external_book(
            &self.books_dir,
            Path::new(&staged_path),
            &external_uri,
            external_entry.as_deref(),
            resource_dir.as_deref().map(Path::new),
        )?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Registers an external PDF (e.g., Android SAF) using its streamed BLAKE3 book ID with zero file copy.
    pub fn link_external_pdf(
        &self,
        book_id: String,
        title: String,
        external_uri: String,
        external_entry: Option<String>,
    ) -> Result<BookSummary> {
        let imported = book::link_external_pdf(
            &self.books_dir,
            &book_id,
            &title,
            &external_uri,
            external_entry.as_deref(),
        )?;
        self.finish_book_import(imported.manifest, imported.legacy_txt_id.as_deref())
    }

    /// Returns whether `book_id` is linked to an external source rather than copied into `books/<id>/original.*`.
    pub fn is_linked_book(&self, book_id: String) -> bool {
        self.book_dir(&book_id).map(|dir| book::is_linked(&dir)).unwrap_or(false)
    }

    /// Returns the external URI metadata for a platform-managed linked book (e.g. Android SAF), if any.
    pub fn external_source(&self, book_id: String) -> Option<ExternalSourceInfo> {
        let dir = self.book_dir(&book_id).ok()?;
        let (uri, entry) = book::external_source(&dir)?;
        Some(ExternalSourceInfo { uri, entry })
    }

    /// Returns the on-disk cache path where a host platform may materialize an external book on demand.
    /// Reads `book.json` directly (never triggering `reimport`) so Android SAF hosts can materialize
    /// an external source before a `FORMAT_VERSION` migration runs.
    pub fn materialize_cache_path(&self, book_id: String) -> Result<String> {
        let dir = self.book_dir(&book_id)?;
        let format = if let Some((m, _)) = lock(&self.manifests).get(&book_id) {
            m.format
        } else {
            book::load(&dir)?.format
        };
        let path = book::materialized_path(&self.books_dir, &book_id, format);
        Ok(path.to_string_lossy().into_owned())
    }

    /// Returns the user-facing source file on disk (for revealing in Explorer/Finder): the `.zip`
    /// itself for ZIP-linked books, the linked file for file-linked books, or `original.<ext>`.
    pub fn source_file(&self, book_id: String) -> Result<String> {
        let manifest = self.manifest_for_shelf(&book_id)?;
        let path = book::source_path(&self.book_dir(&book_id)?, manifest.format)?;
        Ok(path.to_string_lossy().into_owned())
    }

    /// Returns and clears any one-shot notice recorded when `book_id` was just imported
    /// (for example, adding a Markdown edition alongside an existing legacy TXT copy).
    pub fn take_import_notice(&self, book_id: String) -> Option<String> {
        lock(&self.import_notices).remove(&book_id)
    }

    /// The file a book was imported from, as kept here. 同步 · 书文件 puts it in the shared
    /// folder; importing it on another device gives the same book, since ids are the file's hash.
    pub fn original_file(&self, book_id: String) -> Result<String> {
        let manifest = self.manifest(&book_id)?;
        let path = book::original_path(&self.book_dir(&book_id)?, manifest.format)?;
        Ok(path.to_string_lossy().into_owned())
    }

    /// 换封面: an image the user picked (JPEG or PNG) becomes the book's cover on this device.
    /// It gets a new name each time, so whatever caches the old one by path lets it go.
    pub fn set_cover(&self, book_id: String, image: Vec<u8>) -> Result<BookSummary> {
        let dir = self.book_dir(&book_id)?;
        let mut m = (*self.manifest(&book_id)?).clone();
        let ext = if image.starts_with(&[0x89, b'P', b'N', b'G']) { "png" } else { "jpg" };
        let name = format!("cover-own-{}.{ext}", now_ms());
        std::fs::write(dir.join(&name), &image)?;
        if let Some(old) = m.cover.as_deref().filter(|c| c.starts_with("cover-own-")) {
            let _ = std::fs::remove_file(dir.join(old));
        }
        m.cover = Some(name);
        let tmp = dir.join(format!("book.json.{}", std::process::id()));
        std::fs::write(&tmp, serde_json::to_string_pretty(&m)?)?;
        std::fs::rename(&tmp, dir.join("book.json"))?;
        lock(&self.manifests).insert(book_id.clone(), (Arc::new(m), true));
        self.summary(&book_id)
    }

    /// A PDF's page count, title and cover, read by the app after importing it. Only the first
    /// time counts: a PDF already described keeps what it has.
    pub fn set_pdf_info(&self, book_id: String, info: PdfInfo) -> Result<BookSummary> {
        let dir = self.book_dir(&book_id)?;
        let mut m = (*self.manifest(&book_id)?).clone();
        if m.format != Format::Pdf {
            return Err(CoreError::bad_book("not a PDF"));
        }
        if m.units > 0 || info.pages == 0 {
            return self.summary(&book_id);
        }
        let clean = |s: &str| s.split_whitespace().collect::<Vec<_>>().join(" ");
        if let Some(title) = info.title.as_deref().map(clean).filter(|t| !t.is_empty()) {
            m.title = title;
        }
        m.authors = info.authors.iter().map(|a| clean(a)).filter(|a| !a.is_empty()).collect();
        if let Some(jpeg) = &info.cover {
            std::fs::write(dir.join("cover.jpg"), jpeg)?;
            m.cover = Some("cover.jpg".into());
        }
        m.sections = vec![book::pdf_section(info.pages)];
        m.units = info.pages;
        // Text read at 400 characters a minute; a scan, or a page with little on it, a minute a page.
        m.read_minutes = ((info.characters / 400) as u32).max(info.pages).max(1);
        let tmp = dir.join(format!("book.json.{}", std::process::id()));
        std::fs::write(&tmp, serde_json::to_string_pretty(&m)?)?;
        std::fs::rename(&tmp, dir.join("book.json"))?;
        {
            let mut store = lock(&self.store);
            store.set_fields(&format!("book/{book_id}"), &[("title", json!(m.title)), ("authors", json!(m.authors))])?;
        }
        lock(&self.manifests).insert(book_id.clone(), (Arc::new(m), true));
        self.summary(&book_id)
    }

    /// The library, most recently opened first.
    /// Batch-loads `book/`, `shelf`, `progress/`, `device/`, and `tag/` on a concurrent WAL
    /// read-only connection without contending on writes or triggering `book::reimport()`.
    pub fn books(&self) -> Result<Vec<BookSummary>> {
        let (fields, mut memberships, mut latest_progress, mut furthest_by_book, mut tags_by_book) = {
            let store = self.read_store()?;
            let book_fields = store.entities("book/")?;
            let memberships = crate::shelf::collections_by_book(&store, None)?;
            let me = &self.device_id;

            let mut device_names: HashMap<String, String> = HashMap::new();
            store.visit_prefix_rows("device/", |entity, field, value, _| {
                if field == "name" {
                    if let (Some(id), Some(name)) = (entity.strip_prefix("device/"), value.as_str()) {
                        device_names.insert(id.to_string(), name.to_string());
                    }
                }
            })?;

            // Latest progress per book ordered by effective timestamp/HLC stamp (exact match to `all_progress().next()`).
            let mut latest_progress: HashMap<String, (String, Progress)> = HashMap::new();
            let mut furthest_by_book: HashMap<String, f64> = HashMap::new();
            store.visit_prefix_rows("progress/", |entity, field, p, hlc| {
                if field != "position" {
                    return;
                }
                let Some((book_id, device)) = entity.strip_prefix("progress/").and_then(|r| r.split_once('/')) else {
                    return;
                };
                let frac = progress_furthest_fraction(&p);
                let entry = furthest_by_book.entry(book_id.to_string()).or_insert(0.0);
                if frac > *entry {
                    *entry = frac;
                }
                let at = p["at"].as_i64().unwrap_or(0);
                let sort_key = progress_sort_key(device, hlc, at);
                let replace = latest_progress
                    .get(book_id)
                    .is_none_or(|(best_key, _)| sort_key.as_str() > best_key.as_str());
                if replace {
                    let device_name = device_names
                        .get(device)
                        .cloned()
                        .or_else(|| p["deviceName"].as_str().filter(|s| !s.is_empty()).map(str::to_string));
                    let prog = Progress {
                        position: Position {
                            section: p["section"].as_u64().unwrap_or(0) as u32,
                            sentence: p["sentence"].as_u64().unwrap_or(0) as u32,
                        },
                        fraction: p["fraction"].as_f64().unwrap_or(0.0),
                        device: device.to_string(),
                        device_name,
                        this_device: device == me.as_str(),
                        at,
                    };
                    latest_progress.insert(book_id.to_string(), (sort_key, prog));
                }
            })?;

            // Active tags per book sorted by `(since_hlc, tag)` (exact match to `tracking::tags_of`).
            let mut raw_tags: HashMap<(String, String), (bool, String)> = HashMap::new();
            store.visit_prefix_rows("tag/", |entity, field, value, hlc| {
                let Some((book_id, tag)) = entity.strip_prefix("tag/").and_then(|r| r.split_once('/')) else {
                    return;
                };
                let entry = raw_tags.entry((book_id.to_string(), tag.to_string())).or_insert((false, String::new()));
                match field {
                    "on" => entry.0 = value == json!(true),
                    "since" => entry.1 = hlc.to_string(),
                    _ => {}
                }
            })?;
            let mut grouped_tags: HashMap<String, Vec<(String, String)>> = HashMap::new();
            for ((book_id, tag), (on, since)) in raw_tags {
                if on {
                    grouped_tags.entry(book_id).or_default().push((since, tag));
                }
            }
            let mut tags_by_book: HashMap<String, Vec<String>> = HashMap::with_capacity(grouped_tags.len());
            for (book_id, mut list) in grouped_tags {
                list.sort();
                tags_by_book.insert(book_id, list.into_iter().map(|(_, t)| t).collect());
            }

            (book_fields, memberships, latest_progress, furthest_by_book, tags_by_book)
        };

        let mut books = Vec::with_capacity(fields.len());
        for (entity, fields) in fields {
            if fields.get("deleted") == Some(&json!(true)) { continue; }
            let Some(id) = entity.strip_prefix("book/") else { continue };
            let record = crate::tracking::is_record(&fields);
            let manifest = if record { None } else { self.manifest_for_shelf(id).ok() };
            let latest = latest_progress.remove(id).map(|(_, p)| p);
            let furthest_progress = furthest_by_book.remove(id).unwrap_or(0.0);
            let tags = tags_by_book.remove(id).unwrap_or_default();
            let collections = memberships.remove(id).unwrap_or_default();
            books.push(self.build_summary(id, fields, collections, manifest, latest, furthest_progress, tags));
        }
        books.sort_by_key(|b| std::cmp::Reverse(b.opened_at.unwrap_or(0).max(b.added_at)));
        Ok(books)
    }

    pub fn book(&self, id: String) -> Result<BookDetail> {
        let m = self.manifest(&id)?;
        // Chapter titles in the book's chosen script (简繁转换), as its pages are.
        let script = self.effective_script(&id)?;
        let conv = |t: &str| match script {
            Some(sc) => sc.convert(t),
            None => t.to_string(),
        };
        let vertical = self.book_is_vertical(&id, &m);
        Ok(BookDetail {
            summary: self.summary(&id)?,
            start: m.start,
            sections: m
                .sections
                .iter()
                .enumerate()
                .map(|(i, s)| SectionSummary {
                    title: s.title.as_deref().map(&conv),
                    kind: section_kind(s.kind),
                    linear: s.linear,
                    continued: s.continued,
                    lang: m.section_lang(i as u32).to_string(),
                    sentences: s.sentences,
                    units: s.units,
                    pages: s.pages,
                    ms: s.ms,
                    speech_skip: s.speech_skip.clone(),
                })
                .collect(),
            toc: m
                .toc
                .iter()
                .map(|e| TocItem {
                    title: conv(&e.title),
                    depth: e.depth,
                    section: e.section,
                    anchor: e.anchor.clone(),
                    sentence: e.sentence,
                })
                .collect(),
            vertical,
        })
    }

    /// Removes a book from the library on every device. Its files stay on this one until
    /// `purge_deleted`, so the delete can be undone (`restore_book`).
    /// Also revokes Book Companion authorizations, coverage heads, active turns, and local
    /// derived indexes so re-importing the same file hash never resurrects old authorization.
    pub fn delete_book(&self, id: String) -> Result<()> {
        self.book_dir(&id)?;
        crate::companion::coverage::invalidate_book_on_delete_internal(self, &id);
        self.invalidate_section_html_cache(&id);
        let reflow_id = crate::pdf_reflow::pdf_reflow_id(&id);
        crate::companion::coverage::invalidate_book_on_delete_internal(self, &reflow_id);
        self.invalidate_section_html_cache(&reflow_id);
        lock(&self.store).set_fields(&format!("book/{id}"), &[("deleted", json!(true)), ("deletedAt", json!(now_ms()))])?;
        Ok(())
    }

    /// Books in the local trash, newest deletion first. Tombstones without local files
    /// cannot be restored here.
    pub fn deleted_books(&self) -> Result<Vec<BookSummary>> {
        let mut deleted: Vec<_> = {
            let store = self.read_store()?;
            store
                .entities("book/")?
                .into_iter()
                .filter(|(_, fields)| fields.get("deleted") == Some(&json!(true)))
                .filter_map(|(entity, fields)| {
                    let id = entity.strip_prefix("book/")?.to_string();
                    let when = fields.get("deletedAt").and_then(Value::as_i64).unwrap_or(0);
                    Some((id, when))
                })
                .collect()
        };
        deleted.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        let mut books = Vec::new();
        for (id, _) in deleted {
            if self.book_dir(&id)?.join("book.json").is_file() {
                books.push(self.summary_for_shelf(&id)?);
            }
        }
        Ok(books)
    }

    /// Undoes `delete_book`, while the files are still here.
    pub fn restore_book(&self, id: String) -> Result<BookSummary> {
        if !self.book_dir(&id)?.exists() {
            return Err(CoreError::not_found("book"));
        }
        lock(&self.store).set(&format!("book/{id}"), "deleted", json!(false))?;
        self.summary(&id)
    }

    /// Removes the files of books deleted at least `older_than_ms` ago (on any device).
    /// Returns how many books' files went.
    pub fn purge_deleted(&self, older_than_ms: i64) -> Result<u32> {
        let cutoff = now_ms() - older_than_ms;
        let deleted: Vec<String> = {
            let store = self.read_store()?;
            store
                .entities("book/")?
                .into_iter()
                .filter(|(_, f)| {
                    // Deleted a while ago, or kept only as a record (只删文件): the files go either way.
                    (f.get("deleted") == Some(&json!(true)) && f.get("deletedAt").and_then(Value::as_i64).unwrap_or(0) <= cutoff)
                        || (crate::tracking::is_record(f) && f.get("recordAt").and_then(Value::as_i64).unwrap_or(0) <= cutoff)
                })
                .filter_map(|(e, _)| e.strip_prefix("book/").map(str::to_string))
                .collect()
        };
        let mut n = 0;
        for id in deleted {
            lock(&self.manifests).remove(&id);
            lock(&self.descriptions_cache).remove(&id);
            self.invalidate_section_html_cache(&id);
            let dir = self.book_dir(&id)?;
            crate::epub::evict_cached_under(&dir);
            book::evict_materialized(&self.books_dir, &id);
            if dir.exists() {
                std::fs::remove_dir_all(dir)?;
                n += 1;
            }
            self.cleanup_reflow_dir(&id);
        }
        Ok(n)
    }

    /// Reports on-disk usage of active books' normalized section caches (`sections.pak` and legacy `s/`).
    pub fn section_cache_stats(&self) -> Result<SectionCacheStats> {
        let entries = self.collect_active_section_caches()?;
        let mut stats = SectionCacheStats {
            total_bytes: 0,
            clearable_bytes: 0,
            cached_books: 0,
            clearable_books: 0,
            clearable_entries: Vec::new(),
        };
        for entry in entries {
            stats.total_bytes = stats.total_bytes.saturating_add(entry.bytes);
            stats.cached_books = stats.cached_books.saturating_add(1);
            if book::can_evict_section_cache(&entry.dir, entry.format, &entry.id, entry.is_text_version, false) {
                stats.clearable_bytes = stats.clearable_bytes.saturating_add(entry.bytes);
                stats.clearable_books = stats.clearable_books.saturating_add(1);
                stats.clearable_entries.push(BookSectionCache {
                    book_id: entry.id,
                    bytes: entry.bytes,
                });
            }
        }
        Ok(stats)
    }

    /// Prunes active books' normalized section caches to at most `max_books` / `max_bytes` in
    /// most-recently-used order, compacting any remaining legacy `s/` folders into `sections.pak`.
    /// Passing `(0, 0)` clears all clearable section caches immediately while protecting 文字版 and
    /// books whose original file cannot be verified. Cleared books rebuild transparently on reopen.
    pub fn prune_section_cache(&self, max_books: u32, max_bytes: u64) -> Result<SectionCacheCleanResult> {
        let mut entries = self.collect_active_section_caches()?;
        entries.sort_by(|a, b| b.last_used_ms.cmp(&a.last_used_ms).then_with(|| a.id.cmp(&b.id)));

        let mut cleared_books = 0u32;
        let mut freed_bytes = 0u64;

        let try_evict = |entry: &ActiveSectionCache, cleared: &mut u32, freed: &mut u64| -> bool {
            if !book::can_evict_section_cache(&entry.dir, entry.format, &entry.id, entry.is_text_version, true) {
                return false;
            }
            let Ok(removed) = crate::sections::remove_cache(&entry.dir) else {
                return false;
            };
            self.invalidate_section_html_cache(&entry.id);
            lock(&self.touched_section_caches).remove(&entry.id);
            *cleared = cleared.saturating_add(1);
            *freed = freed.saturating_add(removed);
            true
        };

        let compact_if_legacy = |entry: &mut ActiveSectionCache, freed: &mut u64| {
            if !entry.has_legacy {
                return;
            }
            let Ok(manifest) = self.manifest_for_shelf(&entry.id) else { return };
            if let Ok(saved) = crate::sections::compact_legacy_dir(&entry.dir, manifest.sections.len()) {
                *freed = freed.saturating_add(saved);
                if let Some(info) = crate::sections::inspect_cache(&entry.dir) {
                    entry.bytes = info.bytes;
                    entry.has_legacy = info.has_legacy;
                }
            }
        };

        if max_books == 0 && max_bytes == 0 {
            for entry in &entries {
                try_evict(entry, &mut cleared_books, &mut freed_bytes);
            }
            return Ok(SectionCacheCleanResult { cleared_books, freed_bytes });
        }

        // Phase 1: Compact and account for all non-evictable caches first so they never cause
        // later over-budget drift or non-idempotency.
        let mut non_evictable_bytes = 0u64;
        let mut candidates = Vec::with_capacity(entries.len());
        for mut entry in entries {
            if book::can_evict_section_cache(&entry.dir, entry.format, &entry.id, entry.is_text_version, false) {
                candidates.push(entry);
            } else {
                compact_if_legacy(&mut entry, &mut freed_bytes);
                non_evictable_bytes = non_evictable_bytes.saturating_add(entry.bytes);
            }
        }

        // Phase 2: Keep MRU candidates that fit `(max_books, max_bytes)` alongside non-evictables.
        let mut kept: Vec<ActiveSectionCache> = Vec::new();
        let mut evictable_bytes = 0u64;
        for mut entry in candidates {
            let within_book_cap = (kept.len() as u32) < max_books;
            let always_keep_top = kept.is_empty() && max_books > 0;
            if within_book_cap {
                compact_if_legacy(&mut entry, &mut freed_bytes);
            }
            let fits = always_keep_top
                || (within_book_cap
                    && non_evictable_bytes
                        .saturating_add(evictable_bytes)
                        .saturating_add(entry.bytes)
                        <= max_bytes);
            if fits {
                evictable_bytes = evictable_bytes.saturating_add(entry.bytes);
                kept.push(entry);
            } else if !try_evict(&entry, &mut cleared_books, &mut freed_bytes) {
                compact_if_legacy(&mut entry, &mut freed_bytes);
                non_evictable_bytes = non_evictable_bytes.saturating_add(entry.bytes);
            }
        }

        // Phase 3: If an older candidate turned out non-evictable (e.g. externally modified source)
        // and pushed total usage past `max_bytes`, trim the oldest kept evictable entries until
        // total bytes fit (always preserving at least 1 MRU entry when `max_books > 0`).
        let min_kept = usize::from(max_books > 0);
        while non_evictable_bytes.saturating_add(evictable_bytes) > max_bytes && kept.len() > min_kept {
            let Some(tail) = kept.pop() else { break };
            evictable_bytes = evictable_bytes.saturating_sub(tail.bytes);
            if !try_evict(&tail, &mut cleared_books, &mut freed_bytes) {
                non_evictable_bytes = non_evictable_bytes.saturating_add(tail.bytes);
            }
        }

        Ok(SectionCacheCleanResult { cleared_books, freed_bytes })
    }

    /// Answers the WebView's request for `/book/<id>/s/<n>.html` (the section document) or
    /// `/book/<id>/r/<path>` (a resource). `path` is the URL path as requested, still
    /// percent-encoded. `/app/…` is the reader bundle, which the app serves itself.
    pub fn serve(&self, path: String, geometry: PageGeometry) -> Served {
        self.try_serve(&path, &geometry).unwrap_or(Served::NotFound)
    }

    /// The section document, for callers that don't go through a URL.
    pub fn section_document(&self, book_id: String, section: u32, geometry: PageGeometry) -> Result<String> {
        let mut m = self.manifest(&book_id)?;
        if section as usize >= m.sections.len() {
            return Err(CoreError::not_found("section"));
        }
        let epoch_before = book::manifest_epoch();
        let content = self.transformed_section_html(&book_id, section)?;
        if book::manifest_epoch() != epoch_before {
            m = self.manifest(&book_id)?;
            if section as usize >= m.sections.len() {
                return Err(CoreError::not_found("section"));
            }
        }
        let html = document::section_document(&m, section, &content, &self.page_settings(&book_id, &geometry)?);
        let faces = self.font_faces();
        Ok(if faces.is_empty() { html } else { html.replacen("</head>", &format!("<style>{faces}</style>\n</head>"), 1) })
    }

    /// Where downloaded fonts are kept (霞鹜文楷); the page loads them from `/fonts/<file>`.
    pub fn fonts_dir(&self) -> String {
        self.fonts_path().to_string_lossy().into_owned()
    }

    /// The text of each sentence in a section, indexed like `data-s`, as the page shows it:
    /// after the replace rules, not the 只改朗读 ones. Code block lines (`speech_skip`) stay verbatim.
    pub fn sentences(&self, book_id: String, section: u32) -> Result<Vec<String>> {
        let mut manifest = self.manifest(&book_id)?;
        let rules = self.rules_for(&book_id, false)?;
        let dir = self.book_dir(&book_id)?;
        let epoch_before = book::manifest_epoch();
        let out = book::sentences(&dir, section)?;
        if book::manifest_epoch() != epoch_before {
            self.invalidate_section_html_cache(&book_id);
            manifest = self.manifest(&book_id)?;
        }
        self.touch_section_cache_once(&book_id, &dir);
        if rules.is_empty() {
            return Ok(out);
        }
        let sec_info = manifest.sections.get(section as usize);
        Ok(out
            .into_iter()
            .enumerate()
            .map(|(i, s)| {
                if sec_info.is_some_and(|info| info.is_speech_skipped(i as u32)) {
                    s
                } else {
                    rules.apply(&s)
                }
            })
            .collect())
    }

    /// The section after `section` in reading order. For speech, pictures and licence pages
    /// are skipped as well.
    pub fn next_section(&self, book_id: String, section: u32, speech: bool) -> Result<Option<u32>> {
        let m = self.manifest(&book_id)?;
        Ok((section as usize + 1..m.sections.len()).find(|&i| in_order(&m, i, speech)).map(|i| i as u32))
    }

    pub fn previous_section(&self, book_id: String, section: u32, speech: bool) -> Result<Option<u32>> {
        let m = self.manifest(&book_id)?;
        Ok((0..(section as usize).min(m.sections.len())).rev().find(|&i| in_order(&m, i, speech)).map(|i| i as u32))
    }

    pub fn save_progress(&self, book_id: String, position: Position) -> Result<()> {
        let m = self.manifest(&book_id)?;
        let fraction = fraction(&m, position);
        let now = now_ms();
        let reflow_meta = self.pdf_reflow_meta_for_reflow(&book_id);
        let parent_pdf_manifest = reflow_meta
            .as_ref()
            .and_then(|meta| self.manifest_for_shelf(&meta.parent_pdf).ok());
        let mut store = lock(&self.store);
        let device = store.device().to_string();
        let entity = format!("progress/{book_id}/{device}");
        let book_entity = match &reflow_meta {
            Some(meta) => format!("book/{}", meta.parent_pdf),
            None => format!("book/{book_id}"),
        };
        // Retain the previous frontier when revisiting earlier pages. Legacy records
        // have only section/fraction, which are also the best available initial frontier.
        let prev_val = store.get(&entity, "position")?;
        let (prev_sec, prev_sen) = prev_val.as_ref().map(progress_frontier_pos).unwrap_or((0, 0));
        let prev_frac = prev_val.as_ref().map(progress_furthest_fraction).unwrap_or(0.0);
        let max_sec = m.sections.len().saturating_sub(1) as u32;
        let cur_sec = position.section.min(max_sec);
        let (furthest_sec, furthest_sen) = if (cur_sec, position.sentence) >= (prev_sec, prev_sen) {
            (cur_sec, position.sentence)
        } else {
            (prev_sec.min(max_sec), prev_sen)
        };
        let furthest_frac = prev_frac.max(fraction).clamp(0.0, 1.0);
        let value = json!({
            "section": position.section,
            "sentence": position.sentence,
            "fraction": fraction,
            "at": now,
            "furthestSection": furthest_sec,
            "furthestSentence": furthest_sen,
            "furthestFraction": furthest_frac,
        });
        let parent_progress_update = if let Some(meta) = &reflow_meta {
            let pdf_page = meta.page_for_position(position.section, position.sentence);
            let parent_ent = format!("progress/{}/{device}", meta.parent_pdf);
            let prev_parent = store.get(&parent_ent, "position")?;
            let (_, prev_pdf_page) = prev_parent.as_ref().map(progress_frontier_pos).unwrap_or((0, 0));
            let prev_parent_frac = prev_parent.as_ref().map(progress_furthest_fraction).unwrap_or(0.0);
            let parent_pos = Position { section: 0, sentence: pdf_page };
            let pdf_frac = parent_pdf_manifest
                .as_deref()
                .map(|pm| super::api::fraction(pm, parent_pos))
                .filter(|&f| f > 0.0 || pdf_page == 0)
                .unwrap_or(fraction);
            let parent_val = json!({
                "section": 0,
                "sentence": pdf_page,
                "fraction": pdf_frac,
                "at": now,
                "furthestSection": 0,
                "furthestSentence": prev_pdf_page.max(pdf_page),
                "furthestFraction": prev_parent_frac.max(pdf_frac).clamp(0.0, 1.0),
            });
            Some((parent_ent, parent_val))
        } else {
            None
        };
        let needs_started = store.get(&book_entity, "startedAt")?.is_none_or(|v| v.is_null());
        let mut writes: Vec<(&str, &str, Value)> = Vec::with_capacity(4);
        writes.push((entity.as_str(), "position", value));
        if let Some((ref parent_ent, ref parent_val)) = parent_progress_update {
            writes.push((parent_ent.as_str(), "position", parent_val.clone()));
        }
        writes.push((book_entity.as_str(), "openedAt", json!(now)));
        if needs_started {
            writes.push((book_entity.as_str(), "startedAt", json!(now)));
        }
        store.set_many(&writes)?;
        Ok(())
    }

    /// Where this device left off.
    pub fn progress(&self, book_id: String) -> Result<Option<Progress>> {
        let device = self.device_id();
        Ok(self.all_progress(&book_id)?.into_iter().find(|p| p.device == device))
    }

    /// The most recent position on any device, to offer "continue where you left off on iPad".
    pub fn latest_progress(&self, book_id: String) -> Result<Option<Progress>> {
        Ok(self.all_progress(&book_id)?.into_iter().next())
    }

    /// Chapter history only. Never use this for resume or spoiler authorization.
    pub fn furthest_section(&self, book_id: String) -> Result<u32> {
        let mut furthest = 0;
        self.read_store()?.visit_prefix_rows(&format!("progress/{book_id}/"), |_, field, value, _| {
            if field == "position" {
                furthest = furthest.max(progress_frontier(&value));
            }
        })?;
        Ok(furthest)
    }

    pub fn reader_settings(&self) -> Result<ReaderSettings> {
        self.settings_at("settings/reader")
    }

    /// Saves the settings that changed.
    pub fn set_reader_settings(&self, settings: ReaderSettings) -> Result<()> {
        self.set_settings_at("settings/reader", settings)
    }

    /// A book's own settings (只用于这本书), when it has them.
    pub fn book_reader_settings(&self, book_id: String) -> Result<Option<ReaderSettings>> {
        self.book_dir(&book_id)?;
        let entity = format!("settings/book/{book_id}");
        if self.read_store()?.get(&entity, "own")? != Some(json!(true)) {
            return Ok(None);
        }
        self.settings_at(&entity).map(Some)
    }

    /// Gives a book settings of its own, or (None) lets it follow the shared ones again.
    pub fn set_book_reader_settings(&self, book_id: String, settings: Option<ReaderSettings>) -> Result<()> {
        self.book_dir(&book_id)?;
        let entity = format!("settings/book/{book_id}");
        lock(&self.store).set(&entity, "own", json!(settings.is_some()))?;
        match settings {
            Some(s) => self.set_settings_at(&entity, s),
            None => {
                lock(&self.store).local_delete(&local_font_size_key(&entity))?;
                Ok(())
            }
        }
    }
}

impl YuyueCore {
    fn finish_book_import(&self, manifest: book::Manifest, legacy_txt_id: Option<&str>) -> Result<BookSummary> {
        let id = manifest.id.clone();
        let (was_absent_or_deleted, was_deleted, has_legacy_txt) = {
            let store = lock(&self.store);
            let current = store.fields(&format!("book/{id}"))?;
            let deleted = current.get("deleted") == Some(&json!(true));
            let absent_or_deleted = current.is_empty() || deleted;
            let legacy = legacy_txt_id.is_some_and(|raw_id| {
                store
                    .fields(&format!("book/{raw_id}"))
                    .ok()
                    .is_some_and(|f| {
                        !f.is_empty()
                            && f.get("deleted") != Some(&json!(true))
                            && f.get("format").and_then(Value::as_str) == Some("txt")
                    })
            });
            (absent_or_deleted, deleted, legacy)
        };
        let epub = manifest.format == book::Format::Epub;
        let is_md = manifest.format == book::Format::Markdown;
        self.record_import(&manifest)?;
        if was_deleted {
            crate::companion::coverage::reset_local_scope_on_reimport(self, &id);
        }
        if is_md && was_absent_or_deleted && has_legacy_txt {
            lock(&self.import_notices).insert(
                id.clone(),
                crate::i18n::tr(
                    "已添加 Markdown 版，原 TXT 版及笔记已保留",
                    "Added Markdown edition; original TXT edition and notes preserved",
                ),
            );
        }
        lock(&self.manifests).insert(id.clone(), (Arc::new(manifest), true));
        lock(&self.descriptions_cache).remove(&id);
        self.invalidate_section_html_cache(&id);
        // A book with its own reading brings the recording in with it, laid out already.
        if epub && self.audio_recording(id.clone()).is_err() {
            let _ = self.audiobook_import_overlays(id.clone());
        }
        self.summary(&id)
    }

    fn settings_at(&self, entity: &str) -> Result<ReaderSettings> {
        let store = self.read_store()?;
        let fields = store.fields(entity)?;
        let d = ReaderSettings::default();
        let get = |k: &str| fields.get(k).cloned().unwrap_or(Value::Null);
        let opt_f64 = |k: &str, default: Option<f64>| match fields.get(k) {
            Some(v) => v.as_f64(),
            None => default,
        };
        let opt_bool = |k: &str, default: Option<bool>| match fields.get(k) {
            Some(v) => v.as_bool(),
            None => default,
        };
        let font_size = store
            .local_get(&local_font_size_key(entity))?
            .and_then(|v| v.as_f64())
            .filter(|fs| fs.is_finite() && *fs > 0.0)
            .or_else(|| {
                if entity != "settings/reader" {
                    store
                        .local_get(&local_font_size_key("settings/reader"))
                        .ok()
                        .flatten()
                        .and_then(|v| v.as_f64())
                        .filter(|fs| fs.is_finite() && *fs > 0.0)
                } else {
                    None
                }
            })
            .unwrap_or(d.font_size);
        Ok(ReaderSettings {
            paper: serde_json::from_value(get("paper")).unwrap_or(d.paper),
            mode: serde_json::from_value(get("mode")).unwrap_or(d.mode),
            font: match fields.get("font") {
                Some(v) => serde_json::from_value(v.clone()).unwrap_or(None),
                None => d.font,
            },
            font_size,
            line_height: opt_f64("lineHeight", d.line_height),
            paragraph_spacing: opt_f64("paragraphSpacing", d.paragraph_spacing),
            justify: opt_bool("justify", d.justify),
            indent: opt_bool("indent", d.indent),
            compress: get("compress").as_bool().unwrap_or(d.compress),
            custom_paper: get("customPaper").as_str().map(str::to_string),
            font_face: get("fontFace").as_str().filter(|s| !s.is_empty()).map(str::to_string),
            body_width: get("bodyWidth").as_f64().unwrap_or(d.body_width).clamp(0.0, 1.0),
            read_highlight: match fields.get("readHighlight") {
                Some(v) => serde_json::from_value(v.clone()).ok(),
                None => d.read_highlight,
            },
            read_highlight_color: get("readHighlightColor").as_str().and_then(crate::color_rules::normalize_color_spec),
            font_weight: get("fontWeight").as_u64().and_then(|v| u16::try_from(v).ok()).map(|w| w.clamp(100, 900)),
            insets: serde_json::from_value(get("insets")).ok(),
            writing: match fields.get("writing") {
                Some(v) => serde_json::from_value(v.clone()).ok(),
                None => d.writing,
            },
        })
    }

    fn set_settings_at(&self, entity: &str, mut settings: ReaderSettings) -> Result<()> {
        let current = self.settings_at(entity)?;
        settings.font_weight = settings.font_weight.map(|w| w.clamp(100, 900));
        settings.read_highlight_color = settings
            .read_highlight_color
            .as_deref()
            .and_then(crate::color_rules::normalize_color_spec);
        // On 我的纸, `paper` is the preset it reads like.
        if let Some(id) = &settings.custom_paper {
            match crate::paper::find_paper(&*self.read_store()?, id)? {
                Some(p) => settings.paper = crate::paper::paper_colors(p).preset,
                None => settings.custom_paper = None,
            }
        }
        let mut fields: Vec<(&str, Value)> = Vec::new();
        let mut put = |name, changed: bool, value: Value| {
            if changed {
                fields.push((name, value));
            }
        };
        let s = &settings;
        put("paper", s.paper != current.paper, json!(s.paper));
        put("mode", s.mode != current.mode, json!(s.mode));
        put("font", s.font != current.font, json!(s.font));
        // `fontSize` is strictly device-local (stored in `local_kv`) so phones, tablets, and desktops
        // keep screen-appropriate font sizes without overwriting each other over sync.
        put("lineHeight", s.line_height != current.line_height, json!(s.line_height));
        put("paragraphSpacing", s.paragraph_spacing != current.paragraph_spacing, json!(s.paragraph_spacing));
        put("justify", s.justify != current.justify, json!(s.justify));
        put("indent", s.indent != current.indent, json!(s.indent));
        put("compress", s.compress != current.compress, json!(s.compress));
        put("customPaper", s.custom_paper != current.custom_paper, json!(s.custom_paper));
        put("fontFace", s.font_face != current.font_face, json!(s.font_face));
        put("bodyWidth", (s.body_width - current.body_width).abs() > 1e-6, json!(s.body_width));
        put("readHighlight", s.read_highlight != current.read_highlight, json!(s.read_highlight));
        put("readHighlightColor", s.read_highlight_color != current.read_highlight_color, json!(s.read_highlight_color));
        put("fontWeight", s.font_weight != current.font_weight, json!(s.font_weight));
        put("insets", s.insets != current.insets, json!(s.insets));
        put("writing", s.writing != current.writing, json!(s.writing));
        let font_size_changed = (s.font_size - current.font_size).abs() > 1e-6;
        let need_book_local = entity != "settings/reader"
            && self.read_store()?.local_get(&local_font_size_key(entity))?.is_none();
        if !fields.is_empty() || font_size_changed || need_book_local {
            let mut store = lock(&self.store);
            if !fields.is_empty() {
                store.set_fields(entity, &fields)?;
            }
            if (font_size_changed || need_book_local) && s.font_size.is_finite() && s.font_size > 0.0 {
                store.local_set(&local_font_size_key(entity), &json!(s.font_size))?;
            }
        }
        Ok(())
    }
}

pub(crate) const LOCAL_FONT_SIZE_PREFIX: &str = "local-font-size/";
pub(crate) const LOCAL_FONT_SIZE_SETTINGS_PREFIX: &str = "local-font-size/settings/";
const LOCAL_FONT_SIZE_MIGRATED_KEY: &str = "local-font-size/migrated";

pub(crate) fn local_font_size_key(entity: &str) -> String {
    format!("{LOCAL_FONT_SIZE_PREFIX}{entity}")
}

/// One-time migration on library open: copies any pre-existing synced `fontSize` registers into
/// strictly device-local `local_kv` so upgrading devices preserve their current font size while
/// preventing future remote syncs (including from older app versions) from overwriting it.
fn migrate_local_font_sizes(store: &mut Store) -> Result<()> {
    if store.local_get(LOCAL_FONT_SIZE_MIGRATED_KEY)?.is_some() {
        return Ok(());
    }
    if let Some(fs) = store
        .get("settings/reader", "fontSize")?
        .and_then(|v| v.as_f64())
        .filter(|fs| fs.is_finite() && *fs > 0.0)
    {
        store.local_set(&local_font_size_key("settings/reader"), &json!(fs))?;
    }
    for (entity, fields) in store.entities("settings/book/")? {
        if fields.get("own") == Some(&json!(true)) {
            if let Some(fs) = fields
                .get("fontSize")
                .and_then(Value::as_f64)
                .filter(|fs| fs.is_finite() && *fs > 0.0)
            {
                store.local_set(&local_font_size_key(&entity), &json!(fs))?;
            }
        }
    }
    store.local_set(LOCAL_FONT_SIZE_MIGRATED_KEY, &json!(true))?;
    Ok(())
}

#[uniffi::export]
impl YuyueCore {

    /// This library's sync version, to send to another device (JSON).
    pub fn sync_version(&self) -> Result<String> {
        let v = self.read_store()?.version()?;
        Ok(serde_json::to_string(&v)?)
    }

    /// The changes a device at `version` (from its `sync_version`) hasn't seen (JSON).
    pub fn export_changes(&self, version: String) -> Result<String> {
        let since: Version = serde_json::from_str(&version)?;
        let batch = self.read_store()?.export(&since)?;
        Ok(serde_json::to_string(&batch)?)
    }

    /// `export_changes` with `left_out` not sent.
    pub fn export_changes_except(&self, version: String, left_out: Vec<SyncPart>) -> Result<String> {
        let since: Version = serde_json::from_str(&version)?;
        let mut batch = self.read_store()?.export(&since)?;
        without(&mut batch, &left_out);
        Ok(serde_json::to_string(&batch)?)
    }

    /// `import_changes` with `left_out` not taken. A device's file always holds all it has, so
    /// turning a part back on means reading the files again from the start.
    pub fn import_changes_except(&self, batch: String, left_out: Vec<SyncPart>) -> Result<u32> {
        let mut batch: Batch = serde_json::from_str(&batch)?;
        without(&mut batch, &left_out);
        self.import_batch(batch)
    }

    /// Applies another device's changes. Returns how many values changed.
    pub fn import_changes(&self, batch: String) -> Result<u32> {
        self.import_batch(serde_json::from_str(&batch)?)
    }
}

impl YuyueCore {
    fn import_batch(&self, batch: Batch) -> Result<u32> {
        // Track which entity families appear in the incoming batch so a routine progress/time/mark
        // sync doesn't nuke unrelated in-memory caches (manifests, drama, section HTML, companion text).
        let mut txt_choice_books: std::collections::HashSet<String> = std::collections::HashSet::new();
        let mut any_text_rule_or_script = false;
        let mut any_audiobook = false;
        let mut any_cast = false;
        let mut any_companion = false;
        for op in &batch.ops {
            if let Some(book_id) = op.entity.strip_prefix("book/") {
                if matches!(op.field.as_str(), "txtEncoding" | "txtRule" | "deleted" | "record") {
                    txt_choice_books.insert(book_id.to_string());
                    any_companion = true;
                } else if op.field == "script" {
                    any_text_rule_or_script = true;
                    any_companion = true;
                }
            } else if op.entity.starts_with("rule/") || op.entity == "settings/script" {
                any_text_rule_or_script = true;
                any_companion = true;
            } else if op.entity.starts_with("audiobook/") || op.entity.starts_with("ab/") || op.entity.starts_with("listen/") {
                any_audiobook = true;
            } else if op.entity.starts_with("cast/") || op.entity.starts_with("drama/") {
                any_cast = true;
            } else if op.entity.starts_with("progress/") || op.entity.starts_with("companion/") {
                any_companion = true;
            }
        }
        let changed = lock(&self.store).import(&batch)? as u32;
        if changed > 0 {
            if !txt_choice_books.is_empty() {
                let mut manifests = lock(&self.manifests);
                let mut descs = lock(&self.descriptions_cache);
                for id in &txt_choice_books {
                    manifests.remove(id);
                    descs.remove(id);
                    self.invalidate_section_html_cache(id);
                }
            }
            if any_text_rule_or_script {
                lock(&self.section_html_cache).clear();
                self.forget_all_cast();
            } else if any_cast || !txt_choice_books.is_empty() {
                self.forget_all_cast();
            }
            if any_audiobook {
                lock(&self.audiobook).skip_cache.clear();
            }
            if any_text_rule_or_script {
                self.companion.clear_caches();
            } else if !txt_choice_books.is_empty() {
                for id in &txt_choice_books {
                    self.companion.clear_book_caches(id);
                }
            }
            if any_companion {
                // Spec §6: Immediately invalidate active companion turns narrowed or deleted remotely.
                self.companion.revalidate_active_turns_after_sync(self);
                self.refresh_research_scopes(None);
            }
        }
        Ok(changed)
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Records when this device completed a sync upload so peer devices also see up-to-date sync timestamps.
    pub fn record_device_sync(&self, at_ms: i64) -> Result<()> {
        let mut store = lock(&self.store);
        let entity = format!("device/{}", store.device());
        store.set(&entity, "syncedAt", json!(at_ms))?;
        Ok(())
    }

    /// The devices sharing this library, this one first, then the most recently used.
    pub fn devices(&self) -> Result<Vec<DeviceInfo>> {
        let store = self.read_store()?;
        let me = self.device_id.as_str();
        let text = |f: &std::collections::BTreeMap<String, Value>, k: &str| f.get(k).and_then(Value::as_str).unwrap_or("").to_string();
        let mut out: Vec<DeviceInfo> = store
            .entities("device/")?
            .into_iter()
            .filter_map(|(e, f)| {
                let id = e.strip_prefix("device/")?.to_string();
                Some(DeviceInfo {
                    this_device: id == me,
                    name: text(&f, "name"),
                    platform: text(&f, "platform"),
                    id,
                    last_book: None,
                    last_fraction: None,
                    last_at: None,
                    synced_at: f.get("syncedAt").and_then(Value::as_i64),
                })
            })
            .collect();
        for (entity, fields) in store.entities("progress/")? {
            let Some((book, device)) = entity.strip_prefix("progress/").and_then(|r| r.split_once('/')) else { continue };
            let Some(p) = fields.get("position") else { continue };
            let at = p["at"].as_i64().unwrap_or(0);
            if let Some(d) = out.iter_mut().find(|d| d.id == device)
                && d.last_at.is_none_or(|t| at > t) {
                    d.last_book = Some(book.to_string());
                    d.last_fraction = p["fraction"].as_f64();
                    d.last_at = Some(at);
                }
        }
        out.sort_by(|a, b| {
            b.this_device
                .cmp(&a.this_device)
                .then(b.synced_at.max(b.last_at).cmp(&a.synced_at.max(a.last_at)))
        });
        Ok(out)
    }
}

impl YuyueCore {
    pub(crate) fn read_store(&self) -> Result<crate::store::PooledReader<'_>> {
        self.read_pool.checkout()
    }

    pub(crate) fn rules_gen(&self) -> u64 {
        self.rules_gen.load(Ordering::Acquire)
    }

    pub(crate) fn color_rules_gen(&self) -> u64 {
        self.color_rules_gen.load(Ordering::Acquire)
    }

    pub(crate) fn script_gen(&self) -> u64 {
        self.script_gen.load(Ordering::Acquire)
    }

    pub(crate) fn mark_index_epoch(&self) -> u64 {
        self.mark_index_epoch.load(Ordering::Acquire)
    }

    pub(crate) fn book_dir(&self, id: &str) -> Result<PathBuf> {
        // Ids are lowercase hex hashes; anything else could point outside the books folder
        // or collide across case-sensitive vs case-insensitive filesystems.
        if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f')) {
            return Err(CoreError::not_found("book"));
        }
        Ok(self.books_dir.join(id))
    }

    fn sync_manifest_cache(&self) {
        let current = book::manifest_epoch();
        if self.manifest_epoch.load(Ordering::Acquire) != current {
            let mut map = lock(&self.manifests);
            let latest = book::manifest_epoch();
            if self.manifest_epoch.load(Ordering::Relaxed) != latest {
                map.clear();
                self.manifest_epoch.store(latest, Ordering::Release);
            }
        }
    }

    pub(crate) fn manifest(&self, id: &str) -> Result<Arc<Manifest>> {
        self.sync_manifest_cache();
        if let Some((m, true)) = lock(&self.manifests).get(id) {
            return Ok(m.clone());
        }
        let epoch_before = book::manifest_epoch();
        let dir = self.book_dir(id)?;
        let mut m = book::load(&dir)?;
        // A recording has nothing the importer made, so nothing to make again.
        let mut rebuilt_on_disk = false;
        if m.version != book::FORMAT_VERSION
            && !matches!(m.format, Format::Audio | Format::Podcast)
            && !crate::pdf_reflow::is_reflow_dir(&dir)
        {
            m = book::reimport(&self.books_dir, id, None)?;
            rebuilt_on_disk = true;
        }
        // Another device chose another encoding or chapter rule; a bad choice leaves the book as it is.
        if let Ok(Some(rebuilt)) = self.follow_txt_choice(id, &m) {
            m = rebuilt;
            rebuilt_on_disk = true;
        }
        if rebuilt_on_disk {
            self.invalidate_section_html_cache(id);
        }
        let m = Arc::new(m);
        if rebuilt_on_disk || book::manifest_epoch() == epoch_before {
            lock(&self.manifests).insert(id.to_string(), (m.clone(), true));
        }
        Ok(m)
    }

    /// Lightweight manifest load for shelf listing and read-only indexing: never triggers
    /// synchronous `book::reimport()` or TXT rebuilds. Still caches TXT and older-format
    /// manifests as `(manifest, false)` so repeated `books()` / `mark_index` calls stay in RAM.
    pub(crate) fn manifest_for_shelf(&self, id: &str) -> Result<Arc<Manifest>> {
        self.sync_manifest_cache();
        if let Some((m, _)) = lock(&self.manifests).get(id) {
            return Ok(m.clone());
        }
        let epoch_before = book::manifest_epoch();
        let dir = self.book_dir(id)?;
        let m = Arc::new(book::load(&dir)?);
        let verified = (m.version == book::FORMAT_VERSION || matches!(m.format, Format::Audio | Format::Podcast))
            && m.format != Format::Txt;
        if book::manifest_epoch() == epoch_before {
            lock(&self.manifests).insert(id.to_string(), (m.clone(), verified));
        }
        Ok(m)
    }

    pub(crate) fn transformed_section_html(&self, book_id: &str, section: u32) -> Result<Arc<String>> {
        let (rules_gen, script_gen) = (self.rules_gen(), self.script_gen());
        let key = (book_id.to_string(), section, rules_gen, script_gen);
        {
            let mut cache = lock(&self.section_html_cache);
            if let Some(pos) = cache.iter().position(|(k, _)| *k == key) {
                let item = cache.remove(pos);
                let out = item.1.clone();
                cache.push(item);
                return Ok(out);
            }
        }
        let dir = self.book_dir(book_id)?;
        let epoch_before = book::manifest_epoch();
        let raw = book::section_html(&dir, section)?;
        if book::manifest_epoch() != epoch_before {
            self.invalidate_section_html_cache(book_id);
        }
        self.touch_section_cache_once(book_id, &dir);
        let rules = self.rules_for(book_id, false)?;
        let transformed = Arc::new(if rules.is_empty() { raw } else { rules.apply_html(&raw) });
        let mut cache = lock(&self.section_html_cache);
        cache.retain(|(k, _)| !(k.0 == book_id && k.1 == section));
        if cache.len() >= 8 {
            cache.remove(0);
        }
        cache.push((key, transformed.clone()));
        Ok(transformed)
    }

    pub(crate) fn invalidate_section_html_cache(&self, book_id: &str) {
        lock(&self.section_html_cache).retain(|(k, _)| k.0 != book_id);
        self.forget_cast(book_id);
    }

    fn touch_section_cache_once(&self, book_id: &str, dir: &Path) {
        let first = lock(&self.touched_section_caches).insert(book_id.to_string());
        if first {
            crate::sections::touch_cache(dir);
        }
    }

    fn collect_active_section_caches(&self) -> Result<Vec<ActiveSectionCache>> {
        struct BookMeta {
            deleted: bool,
            record: bool,
            added_at: i64,
            opened_at: i64,
            format: Option<Format>,
        }
        let (books_meta, progress_at, text_versions) = {
            let store = lock(&self.store);
            let mut meta: HashMap<String, BookMeta> = HashMap::new();
            store.visit_prefix_rows("book/", |entity, field, value, _| {
                let Some(id) = entity.strip_prefix("book/") else { return };
                let entry = meta.entry(id.to_string()).or_insert(BookMeta {
                    deleted: false,
                    record: false,
                    added_at: 0,
                    opened_at: 0,
                    format: None,
                });
                match field {
                    "deleted" => entry.deleted = value == json!(true),
                    "record" => entry.record = value == json!(true),
                    "addedAt" => entry.added_at = value.as_i64().unwrap_or(0),
                    "openedAt" => entry.opened_at = value.as_i64().unwrap_or(0),
                    "format" => {
                        entry.format = value.as_str().and_then(|s| match s {
                            "epub" => Some(Format::Epub),
                            "txt" => Some(Format::Txt),
                            "markdown" => Some(Format::Markdown),
                            "pdf" => Some(Format::Pdf),
                            "mobi" => Some(Format::Mobi),
                            "audio" => Some(Format::Audio),
                            "podcast" => Some(Format::Podcast),
                            _ => None,
                        });
                    }
                    _ => {}
                }
            })?;
            let mut prog: HashMap<String, i64> = HashMap::new();
            store.visit_prefix_rows("progress/", |entity, field, value, _| {
                if field != "position" {
                    return;
                }
                let Some((book_id, _)) = entity.strip_prefix("progress/").and_then(|r| r.split_once('/')) else {
                    return;
                };
                let at = value.get("at").and_then(Value::as_i64).unwrap_or(0);
                prog.entry(book_id.to_string())
                    .and_modify(|cur| *cur = (*cur).max(at))
                    .or_insert(at);
            })?;
            let mut tv = std::collections::HashSet::new();
            store.visit_prefix_rows("textversion/", |entity, field, _, _| {
                if field == "from"
                    && let Some(id) = entity.strip_prefix("textversion/")
                {
                    tv.insert(id.to_string());
                }
            })?;
            (meta, prog, tv)
        };

        let mut out = Vec::new();
        for (id, meta) in books_meta {
            if meta.deleted || meta.record {
                continue;
            }
            let Ok(dir) = self.book_dir(&id) else { continue };
            let Some(info) = crate::sections::inspect_cache(&dir) else {
                continue;
            };
            let format = match meta.format {
                Some(f) => f,
                None => match self.manifest_for_shelf(&id) {
                    Ok(m) => m.format,
                    Err(_) => continue,
                },
            };
            let last_used_ms = progress_at
                .get(&id)
                .copied()
                .unwrap_or(0)
                .max(meta.opened_at)
                .max(info.mtime_ms)
                .max(meta.added_at);
            out.push(ActiveSectionCache {
                is_text_version: text_versions.contains(&id),
                has_legacy: info.has_legacy,
                id,
                dir,
                format,
                bytes: info.bytes,
                last_used_ms,
            });
        }
        Ok(out)
    }

    pub(crate) fn summary(&self, id: &str) -> Result<BookSummary> {
        self.summary_inner(id, true)
    }

    fn summary_for_shelf(&self, id: &str) -> Result<BookSummary> {
        self.summary_inner(id, false)
    }

    fn summary_inner(&self, id: &str, allow_reimport: bool) -> Result<BookSummary> {
        let parent_pdf = self.pdf_reflow_parent_internal(id);
        let meta_id = parent_pdf.as_deref().unwrap_or(id);
        let (fields, memberships, latest, furthest_progress, tags) = {
            let store = self.read_store()?;
            let fields = store.fields(&format!("book/{meta_id}"))?;
            let memberships = crate::shelf::collections_by_book(&store, Some(meta_id))?.remove(meta_id).unwrap_or_default();
            let latest = self.all_progress_with(&store, id)?.into_iter().next();
            let mut furthest = 0.0_f64;
            store.visit_prefix_rows(&format!("progress/{id}/"), |_, field, val, _| {
                if field == "position" {
                    furthest = furthest.max(progress_furthest_fraction(&val));
                }
            })?;
            let tags = crate::tracking::tags_of(&store, meta_id)?;
            (fields, memberships, latest, furthest, tags)
        };
        let record = crate::tracking::is_record(&fields);
        let manifest = if record {
            None
        } else if allow_reimport {
            self.manifest(id).ok()
        } else {
            self.manifest_for_shelf(id).ok()
        };
        Ok(self.build_summary(id, fields, memberships, manifest, latest, furthest_progress, tags))
    }

    fn build_summary(
        &self,
        id: &str,
        fields: BTreeMap<String, Value>,
        collections: Vec<String>,
        manifest: Option<Arc<Manifest>>,
        latest: Option<Progress>,
        furthest_progress: f64,
        tags: Vec<String>,
    ) -> BookSummary {
        let record = crate::tracking::is_record(&fields);
        let text = |k: &str| fields.get(k).and_then(Value::as_str).map(str::to_string);
        let progress = latest.as_ref().map_or(0.0, |p| p.fraction);
        let status = crate::shelf::status(&fields, progress);
        let furthest_progress = if status == ReadingStatus::Finished {
            1.0
        } else {
            furthest_progress.max(progress).clamp(0.0, 1.0)
        };
        let page = latest
            .as_ref()
            .filter(|p| manifest.as_ref().and_then(|m| m.sections.get(p.position.section as usize)).is_some_and(|s| s.pages > 0))
            .map(|p| p.position.sentence + 1)
            .unwrap_or(0);
        let format = match (&manifest, fields.get("format").and_then(Value::as_str)) {
            (Some(m), _) => m.format.into(),
            (None, Some("txt")) => BookFormat::Txt,
            (None, Some("markdown")) => BookFormat::Markdown,
            (None, Some("pdf")) => BookFormat::Pdf,
            (None, Some("mobi")) => BookFormat::Mobi,
            (None, Some("audio")) => BookFormat::Audio,
            (None, Some("podcast")) => BookFormat::Podcast,
            (None, _) => BookFormat::Epub,
        };
        BookSummary {
            id: id.to_string(),
            // What the user typed in 编辑信息 wins over what the file says.
            title: text("titleEdit")
                .or_else(|| manifest.as_ref().map(|m| m.title.clone()))
                .or_else(|| text("title"))
                .unwrap_or_default(),
            authors: ["authorsEdit", "authors"]
                .iter()
                .filter(|k| **k == "authorsEdit" || manifest.is_none())
                .find_map(|k| fields.get(*k).and_then(|v| serde_json::from_value(v.clone()).ok()))
                .or_else(|| manifest.as_ref().map(|m| m.authors.clone()))
                .unwrap_or_default(),
            language: manifest.as_ref().map(|m| m.language.clone()).or_else(|| text("language")).unwrap_or_default(),
            format,
            cover_path: manifest
                .as_ref()
                .and_then(|m| m.cover.as_ref())
                .and_then(|c| self.book_dir(id).ok().map(|d| d.join(c).to_string_lossy().into_owned())),
            added_at: fields.get("addedAt").and_then(Value::as_i64).unwrap_or(0),
            opened_at: fields.get("openedAt").and_then(Value::as_i64),
            finished_at: fields.get("finishedAt").and_then(Value::as_i64),
            progress,
            status,
            collections,
            read_minutes: manifest.as_ref().map(|m| m.read_minutes).unwrap_or(0),
            listen_minutes: manifest.as_ref().map(|m| m.listen_minutes).unwrap_or(0),
            available: manifest.is_some(),
            page,
            record,
            rating: crate::tracking::rating_of(&fields),
            comment: text("comment"),
            tags,
            started_at: fields.get("startedAt").and_then(Value::as_i64),
            furthest_progress,
        }
    }

    /// Every device's position in a book, most recent first.
    pub(crate) fn all_progress(&self, book_id: &str) -> Result<Vec<Progress>> {
        let store = self.read_store()?;
        self.all_progress_with(&store, book_id)
    }

    fn all_progress_with(&self, store: &crate::store::StoreReader, book_id: &str) -> Result<Vec<Progress>> {
        let me = self.device_id.as_str();
        let prefix = format!("progress/{book_id}/");
        let mut device_names: HashMap<String, String> = HashMap::new();
        let mut out = Vec::new();
        store.visit_prefix_rows(&prefix, |entity, field, p, stamp| {
            if field != "position" {
                return;
            }
            let Some(device) = entity.strip_prefix(&prefix) else { return };
            let device_name = device_names
                .entry(device.to_string())
                .or_insert_with(|| {
                    store
                        .get(&format!("device/{device}"), "name")
                        .ok()
                        .flatten()
                        .and_then(|v| v.as_str().map(str::to_string))
                        .unwrap_or_default()
                });
            let device_name = if !device_name.is_empty() {
                Some(device_name.clone())
            } else {
                p["deviceName"].as_str().filter(|s| !s.is_empty()).map(str::to_string)
            };
            let at = p["at"].as_i64().unwrap_or(0);
            let sort_key = progress_sort_key(device, stamp, at);
            out.push((
                sort_key,
                Progress {
                    position: Position {
                        section: p["section"].as_u64().unwrap_or(0) as u32,
                        sentence: p["sentence"].as_u64().unwrap_or(0) as u32,
                    },
                    fraction: p["fraction"].as_f64().unwrap_or(0.0),
                    device: device.to_string(),
                    device_name,
                    this_device: device == me,
                    at,
                },
            ));
        })?;
        // Clock stamps order changes even when the devices' wall clocks disagree.
        out.sort_by(|a, b| b.0.cmp(&a.0));
        Ok(out.into_iter().map(|(_, p)| p).collect())
    }

    fn book_is_vertical(&self, book_id: &str, m: &book::Manifest) -> bool {
        if let Some(v) = m.vertical {
            return v;
        }
        if m.format != book::Format::Epub {
            return false;
        }
        let detected = self
            .book_dir(book_id)
            .ok()
            .map(|dir| crate::epub::detect_vertical(&dir.join("original.epub")))
            .unwrap_or(false);
        let mut updated = m.clone();
        updated.vertical = Some(detected);
        let verified = lock(&self.manifests).get(book_id).is_none_or(|(_, v)| *v);
        lock(&self.manifests).insert(book_id.to_string(), (Arc::new(updated), verified));
        detected
    }

    fn page_settings(&self, book_id: &str, g: &PageGeometry) -> Result<PageSettings> {
        // The book's own settings when it has them (只用于这本书).
        let r = match self.book_reader_settings(book_id.to_string())? {
            Some(own) => own,
            None => self.reader_settings()?,
        };
        let vertical = match self.manifest(book_id) {
            Ok(m) if !matches!(m.format, book::Format::Pdf | book::Format::Audio | book::Format::Podcast) => {
                let book_vertical = self.book_is_vertical(book_id, &m);
                r.writing.unwrap_or_default().resolves_vertical(book_vertical)
            }
            _ => false,
        };
        let custom = match &r.custom_paper {
            Some(id) => crate::paper::find_paper(&*self.read_store()?, id)?,
            None => None,
        };
        let colors = custom.clone().map(crate::paper::paper_colors);
        let bg_image = custom
            .as_ref()
            .and_then(|p| p.bg_image.as_deref())
            .filter(|f| crate::paper::safe_image_file(f) && self.papers_path().join(f).is_file())
            .map(|f| format!("/papers/{f}"));
        let bg_image_mode = bg_image
            .as_ref()
            .and_then(|_| custom.as_ref().map(|p| p.bg_image_mode.unwrap_or_default().css()));
        let bg_image_opacity = bg_image
            .as_ref()
            .and_then(|_| custom.as_ref().and_then(|p| p.bg_image_opacity));
        Ok(PageSettings {
            paper: colors.as_ref().map_or(r.paper, |c| c.preset),
            paper_style: colors.as_ref().map(crate::paper::page_style),
            texture: custom.and_then(|p| p.texture.css()),
            bg_image,
            bg_image_mode,
            bg_image_opacity,
            mode: r.mode,
            paging: g.paging,
            justify: r.justify,
            indent: r.indent,
            compress: r.compress,
            reduced_motion: g.reduced_motion,
            font_size: r.font_size,
            font_weight: r.font_weight,
            font_face: r.font_face.as_deref().and_then(crate::fonts::css_family),
            line_height: r.line_height,
            paragraph_spacing: r.paragraph_spacing,
            font: r.font,
            margin: g.margin,
            margin_shift: g.margin_shift,
            top: g.top,
            bottom: g.bottom,
            columns: g.columns,
            read_highlight: r.read_highlight.unwrap_or_default(),
            read_highlight_colors: r.read_highlight_color.as_deref().map(crate::color_rules::resolve_pair_tuple),
            vertical,
        })
    }

    fn fonts_path(&self) -> PathBuf {
        self.books_dir.parent().map(|p| p.join("fonts")).unwrap_or_else(|| self.books_dir.join("../fonts"))
    }

    /// `@font-face` for each font in the fonts folder (`fonts::faces_css`), cached by directory listing and file metadata.
    fn font_faces(&self) -> Arc<String> {
        let dir = self.fonts_path();
        let files = crate::fonts::list_font_files(&dir);
        let stamp: Vec<(String, u64, u128)> = files
            .iter()
            .map(|name| {
                let meta = std::fs::metadata(dir.join(name)).ok();
                let len = meta.as_ref().map_or(0, std::fs::Metadata::len);
                let mtime = meta
                    .and_then(|m| m.modified().ok())
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map_or(0, |d| d.as_nanos());
                (name.clone(), len, mtime)
            })
            .collect();
        {
            let guard = lock(&self.font_faces_cache);
            if let Some((cached_stamp, css)) = guard.as_ref() {
                if *cached_stamp == stamp {
                    return css.clone();
                }
            }
        }
        let css = Arc::new(crate::fonts::faces_css_for_files(&dir, &files));
        *lock(&self.font_faces_cache) = Some((stamp, css.clone()));
        css
    }

    fn try_serve(&self, path: &str, geometry: &PageGeometry) -> Result<Served> {
        let path = path.split(['?', '#']).next().unwrap_or("");
        if let Some(raw) = path.strip_prefix("/fonts/") {
            // A bare file name in the fonts folder (percent-decoded for non-ASCII / space names).
            let name = percent_decode_str(raw).decode_utf8_lossy();
            if !crate::fonts::safe_file(&name) {
                return Ok(Served::NotFound);
            }
            let file = self.fonts_path().join(name.as_ref());
            return Ok(if file.is_file() { Served::File { path: file.to_string_lossy().into_owned(), mime: crate::fonts::mime(&name).into() } } else { Served::NotFound });
        }
        if let Some(raw) = path.strip_prefix("/papers/") {
            let name = percent_decode_str(raw).decode_utf8_lossy();
            if !crate::paper::safe_image_file(&name) {
                return Ok(Served::NotFound);
            }
            let file = self.papers_path().join(name.as_ref());
            return Ok(if file.is_file() {
                Served::File { path: file.to_string_lossy().into_owned(), mime: crate::paper::image_mime(&name).into() }
            } else {
                Served::NotFound
            });
        }
        let Some(rest) = path.strip_prefix("/book/") else { return Ok(Served::NotFound) };
        let Some((id, rest)) = rest.split_once('/') else { return Ok(Served::NotFound) };
        if let Some(name) = rest.strip_prefix("s/") {
            let Some(n) = name.strip_suffix(".html").and_then(|n| n.parse::<u32>().ok()) else {
                return Ok(Served::NotFound);
            };
            let body = self.section_document(id.to_string(), n, geometry.clone())?;
            return Ok(Served::Html { body });
        }
        if let Some(resource) = rest.strip_prefix("r/") {
            let decoded = percent_decode_str(resource).decode_utf8_lossy();
            let dir = self.book_dir(id)?;
            if let Some(file) = book::resource_path(&dir, &decoded) {
                let mut mime = mime_type(&decoded);
                if mime == "application/octet-stream"
                    && let Ok(mut f) = std::fs::File::open(&file)
                {
                    use std::io::Read as _;
                    let mut head = [0u8; 64];
                    if let Ok(n) = f.read(&mut head)
                        && let Some(sniffed) = sniff_image_mime(&head[..n]).or_else(|| sniff_font_mime(&head[..n]))
                    {
                        mime = sniffed;
                    }
                }
                return Ok(Served::File { path: file.to_string_lossy().into_owned(), mime: mime.to_string() });
            }
            if let Ok(manifest) = self.manifest(id)
                && let Some(data) = book::read_archive_resource_bytes(&dir, manifest.format, &decoded)
            {
                let mime = sniff_resource_mime(&decoded, &data).to_string();
                return Ok(Served::Bytes { data, mime });
            }
            return Ok(Served::NotFound);
        }
        Ok(Served::NotFound)
    }
}

fn section_kind(kind: Kind) -> SectionKind {
    match kind {
        Kind::Text => SectionKind::Text,
        Kind::Image => SectionKind::Image,
        Kind::Boilerplate => SectionKind::Boilerplate,
    }
}

fn in_order(m: &Manifest, i: usize, speech: bool) -> bool {
    let s = &m.sections[i];
    s.linear && (!speech || (s.kind == Kind::Text && s.spoken_sentence_count() > 0))
}

fn progress_frontier(value: &Value) -> u32 {
    let section = value["section"].as_u64().unwrap_or(0);
    u32::try_from(value["furthestSection"].as_u64().unwrap_or(section).max(section)).unwrap_or(0)
}

fn progress_frontier_pos(value: &Value) -> (u32, u32) {
    let cur_sec = u32::try_from(value["section"].as_u64().unwrap_or(0)).unwrap_or(0);
    let cur_sen = u32::try_from(value["sentence"].as_u64().unwrap_or(0)).unwrap_or(0);
    let f_sec = u32::try_from(value["furthestSection"].as_u64().unwrap_or(cur_sec as u64)).unwrap_or(cur_sec);
    let f_sen = u32::try_from(value["furthestSentence"].as_u64().unwrap_or(if f_sec == cur_sec { cur_sen as u64 } else { 0 })).unwrap_or(0);
    if (f_sec, f_sen) >= (cur_sec, cur_sen) {
        (f_sec, f_sen)
    } else {
        (cur_sec, cur_sen)
    }
}

fn progress_furthest_fraction(value: &Value) -> f64 {
    let cur = value["fraction"].as_f64().unwrap_or(0.0);
    let furthest = value["furthestFraction"].as_f64().unwrap_or(cur);
    if furthest.is_finite() { furthest.max(cur).clamp(0.0, 1.0) } else { cur.clamp(0.0, 1.0) }
}

/// Orders progress entries across devices. Native Yuyue devices use their HLC stamp directly;
/// external KOSync progress entries (`kosync:*`) are pulled lazily, so we order them by their
/// remote reading timestamp formatted in the same fixed-width hex domain as an HLC.
pub(crate) fn progress_sort_key(device: &str, hlc: &str, at_ms: i64) -> String {
    if device.starts_with(crate::kosync::KOSYNC_DEVICE_PREFIX) {
        let clamped = (at_ms.max(0) as u64).min((1u64 << 52) - 1);
        format!("{clamped:013x}.0000.{device}")
    } else {
        hlc.to_string()
    }
}

/// How far through the main text a position is: the text sections before it, plus the share
/// of its own sentences already read.
pub(crate) fn fraction(m: &Manifest, p: Position) -> f64 {
    if m.units == 0 {
        return 0.0;
    }
    // A PDF's pages count as its text, an audiobook's milliseconds likewise.
    let counts = |s: &book::SectionInfo| s.linear && (s.kind == Kind::Text || s.pages > 0 || s.ms > 0);
    let before: u32 = m.sections.iter().take(p.section as usize).filter(|s| counts(s)).map(|s| s.units).sum();
    let within = m
        .sections
        .get(p.section as usize)
        .filter(|s| counts(s))
        .map(|s| {
            let steps = if s.ms > 0 { s.ms } else if s.pages > 0 { s.pages } else { s.sentences };
            if steps == 0 { 0.0 } else { s.units as f64 * (p.sentence.min(steps) as f64 / steps as f64) }
        })
        .unwrap_or(0.0);
    ((before as f64 + within) / m.units as f64).clamp(0.0, 1.0)
}

fn mime_type(path: &str) -> &'static str {
    let ext = path.rsplit('.').next().unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "css" => "text/css",
        "jpg" | "jpeg" | "jpe" | "jfif" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "avif" => "image/avif",
        "bmp" => "image/bmp",
        "ico" => "image/x-icon",
        "tif" | "tiff" => "image/tiff",
        "heic" | "heif" => "image/heic",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "ttc" => "font/collection",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "mp3" => "audio/mpeg",
        "m4a" | "mp4" => "audio/mp4",
        _ => "application/octet-stream",
    }
}

/// Sniffs magic bytes for raster/SVG images so extensionless or mis-extended EPUB image entries
/// (e.g. WebP bytes stored with `.jpg` or no extension) still get an accurate `Content-Type`.
fn sniff_image_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        Some("image/png")
    } else if bytes.starts_with(b"GIF8") {
        Some("image/gif")
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else if bytes.starts_with(b"BM") {
        Some("image/bmp")
    } else if bytes.starts_with(&[0x00, 0x00, 0x01, 0x00]) {
        Some("image/x-icon")
    } else if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && matches!(&bytes[8..12], b"avif" | b"avis") {
        Some("image/avif")
    } else if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && matches!(&bytes[8..12], b"heic" | b"heix" | b"mif1") {
        Some("image/heic")
    } else {
        let head = bytes.trim_ascii_start();
        if head.starts_with(b"<svg") || (head.starts_with(b"<?xml") && head.windows(4).any(|w| w == b"<svg")) {
            Some("image/svg+xml")
        } else {
            None
        }
    }
}

fn sniff_font_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.len() < 4 {
        return None;
    }
    match &bytes[..4] {
        b"wOF2" => Some("font/woff2"),
        b"wOFF" => Some("font/woff"),
        b"OTTO" => Some("font/otf"),
        b"ttcf" => Some("font/collection"),
        [0x00, 0x01, 0x00, 0x00] | b"true" | b"typ1" => Some("font/ttf"),
        _ => None,
    }
}

fn sniff_resource_mime(path: &str, bytes: &[u8]) -> &'static str {
    let by_ext = mime_type(path);
    if by_ext == "application/octet-stream" || by_ext.starts_with("image/") {
        if let Some(sniffed) = sniff_image_mime(bytes) {
            return sniffed;
        }
    }
    if by_ext == "application/octet-stream" {
        if let Some(sniffed) = sniff_font_mime(bytes) {
            return sniffed;
        }
    }
    by_ext
}

impl From<Format> for BookFormat {
    fn from(f: Format) -> Self {
        match f {
            Format::Epub => BookFormat::Epub,
            Format::Txt => BookFormat::Txt,
            Format::Markdown => BookFormat::Markdown,
            Format::Pdf => BookFormat::Pdf,
            Format::Mobi => BookFormat::Mobi,
            Format::Audio => BookFormat::Audio,
            Format::Podcast => BookFormat::Podcast,
        }
    }
}

/// Computes the domain-separated Markdown book ID (`BLAKE3("yuyue:markdown:v1\0" || bytes)[..32]`).
#[uniffi::export]
pub fn markdown_book_id(bytes: Vec<u8>) -> String {
    book::markdown_book_id(&bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn geometry() -> PageGeometry {
        PageGeometry { margin_shift: 0.0, paging: Paging::Native, margin: 20.0, top: 50.0, bottom: 80.0, columns: 1, reduced_motion: false }
    }

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-api-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    #[test]
    fn reader_spacing_survives_reopen_and_adapts_to_narrow_windows() {
        let dir = temp("reader-insets");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let mut settings = core.reader_settings().unwrap();
        assert_eq!(resolve_reader_geometry(geometry(), settings.insets.clone(), 360.0, 600.0, 0.0), geometry());
        settings.insets = Some(ReaderInsets { left: Some(280.0), right: Some(16.0), top: 12.0, bottom: 32.0, split_sides: true, split_vertical: true });
        settings.line_height = Some(1.85);
        settings.paragraph_spacing = Some(0.65);
        core.set_reader_settings(settings.clone()).unwrap();
        drop(core);
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        assert_eq!(core.reader_settings().unwrap(), settings);
        let wide = resolve_reader_geometry(geometry(), settings.insets.clone(), 1400.0, 600.0, 0.0);
        assert_eq!((wide.margin, wide.margin_shift, wide.top, wide.bottom), (148.0, 132.0, 40.0, 90.0));
        let narrow = resolve_reader_geometry(geometry(), settings.insets.clone(), 360.0, 420.0, 0.0);
        assert_eq!((narrow.margin + narrow.margin_shift, narrow.margin - narrow.margin_shift), (82.0, 16.0));
        let mut book = settings.clone();
        book.insets = None;
        let id = core.import_book(fixture("edge-cases.epub")).unwrap().id;
        core.set_book_reader_settings(id.clone(), Some(book.clone())).unwrap();
        assert_eq!(core.book_reader_settings(id).unwrap(), Some(book));
        assert_eq!(core.reader_settings().unwrap(), settings);
        drop(core);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn imports_a_pdf() {
        let dir = temp("pdf");
        let core = YuyueCore::open(dir.clone(), "测试 Mac".into(), "macos".into()).unwrap();
        let file = std::env::temp_dir().join(format!("yuyue-api-pdf-{}.pdf", std::process::id()));
        std::fs::write(&file, b"%PDF-1.7\n% not parsed by the core\n%%EOF\n").unwrap();
        let pdf = core.import_book(file.to_string_lossy().into_owned()).unwrap();
        assert_eq!((pdf.format, pdf.read_minutes, pdf.cover_path.is_none()), (BookFormat::Pdf, 0, true));

        let info = PdfInfo { pages: 40, title: Some(" 一份  说明书 ".into()), authors: vec!["某人".into()], characters: 40_000, cover: Some(vec![0xff, 0xd8, 0xff]) };
        let pdf = core.set_pdf_info(pdf.id.clone(), info.clone()).unwrap();
        assert_eq!((pdf.title.as_str(), pdf.authors.clone(), pdf.read_minutes), ("一份 说明书", vec!["某人".to_string()], 100));
        assert!(pdf.cover_path.as_deref().is_some_and(|p| Path::new(p).is_file()));
        // Described once; another reading changes nothing.
        let again = core.set_pdf_info(pdf.id.clone(), PdfInfo { pages: 2, title: None, ..info }).unwrap();
        assert_eq!(again.title, "一份 说明书");

        core.save_progress(pdf.id.clone(), Position { section: 0, sentence: 9 }).unwrap();
        let pdf = core.summary(&pdf.id).unwrap();
        assert_eq!((pdf.page, (pdf.progress * 100.0).round()), (10, 23.0));
        // A fresh start reads the manifest from disk.
        drop(core);
        let core = YuyueCore::open(dir.clone(), "测试 Mac".into(), "macos".into()).unwrap();
        assert_eq!(core.book(pdf.id.clone()).unwrap().sections[0].pages, 40);
        let _ = std::fs::remove_file(&file);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_picked_cover_replaces_the_books_own_and_outlives_a_rebuild() {
        let dir = temp("cover");
        let core = YuyueCore::open(dir.clone(), "测试 iPhone".into(), "ios".into()).unwrap();
        let book = core.import_book(fixture("pride-and-prejudice.epub")).unwrap();
        let first = core.set_cover(book.id.clone(), vec![0x89, b'P', b'N', b'G', 1, 2]).unwrap();
        let path = first.cover_path.clone().unwrap();
        assert!(path.ends_with(".png") && Path::new(&path).is_file());
        std::thread::sleep(std::time::Duration::from_millis(2));
        let second = core.set_cover(book.id.clone(), vec![0xff, 0xd8, 0xff]).unwrap();
        let path2 = second.cover_path.clone().unwrap();
        assert!(path2.ends_with(".jpg") && path2 != path && !Path::new(&path).exists());
        let rebuilt = book::reimport(&core.books_dir, &book.id, None).unwrap();
        assert_eq!(rebuilt.cover.as_deref(), Path::new(&path2).file_name().and_then(|n| n.to_str()));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn library_reading_and_progress() {
        let dir = temp("library");
        let core = YuyueCore::open(dir.clone(), "测试 iPhone".into(), "ios".into()).unwrap();
        let book = core.import_book(fixture("pride-and-prejudice.epub")).unwrap();
        let txt = core.import_book(fixture("beiying.txt")).unwrap();
        assert_eq!(core.import_book(fixture("beiying.txt")).unwrap().id, txt.id);
        assert!(book.cover_path.as_deref().is_some_and(|p| Path::new(p).is_file()));
        assert!(book.available && book.progress == 0.0);
        let books = core.books().unwrap();
        assert_eq!(books.len(), 2);

        let detail = core.book(book.id.clone()).unwrap();
        assert_eq!(detail.sections[detail.start as usize].kind, SectionKind::Text);
        let ch1 = detail.toc.iter().find(|e| e.title == "Chapter I").unwrap().section;

        // Documents and resources through the URL scheme.
        let Served::Html { body } = core.serve(format!("/book/{}/s/{ch1}.html", book.id), geometry()) else { panic!() };
        assert!(body.contains(r#"data-yy-paging="native""#) && body.contains("--yy-margin:20px"));
        assert!(body.contains(r#"<div class="yy-meta"><span class="yy-rd">读"#), "chapter openings carry the reading time");
        let css = body.split("<link rel=\"stylesheet\" href=\"../r/").nth(1).unwrap().split('"').next().unwrap();
        let served = core.serve(format!("/book/{}/r/{css}", book.id), geometry());
        assert!(
            matches!(&served, Served::File { mime, path } if mime == "text/css" && Path::new(path).is_file())
                || matches!(&served, Served::Bytes { mime, data } if mime == "text/css" && !data.is_empty()),
            "{served:?}"
        );
        let Served::Html { body: cover } = core.serve(format!("/book/{}/s/0.html?v=2", book.id), geometry()) else { panic!() };
        assert!(cover.contains(r#"data-kind="image""#));
        let img = cover.split("src=\"../r/").nth(1).unwrap().split('"').next().unwrap();
        let served = core.serve(format!("/book/{}/r/{img}", book.id), geometry());
        assert!(
            matches!(&served, Served::Bytes { mime, data } if mime == "image/jpeg" && data.starts_with(&[0xFF, 0xD8, 0xFF])),
            "{served:?}"
        );
        // Raw EPUB images must NOT be duplicated on disk inside books/<id>/r/ alongside original.epub.
        let r_dir = Path::new(&dir).join("books").join(&book.id).join("r");
        let decoded_img = percent_decode_str(img).decode_utf8_lossy();
        assert!(!r_dir.join(decoded_img.as_ref()).exists(), "EPUB image should be served from original.epub without duplicating into r/");

        // Stale .import-* staging folders are swept on YuyueCore::open.
        let stale_staging = Path::new(&dir).join("books").join(".import-crashed-1234");
        std::fs::create_dir_all(&stale_staging).unwrap();
        std::fs::write(stale_staging.join("original.epub"), b"leftover").unwrap();
        drop(core);
        let core = YuyueCore::open(dir.clone(), "测试 iPhone".into(), "ios".into()).unwrap();
        assert!(!stale_staging.exists(), "stale .import-* staging dir should be removed on open");
        assert!(matches!(
            core.serve(format!("/book/{}/r/{img}", book.id), geometry()),
            Served::Bytes { mime, data } if mime == "image/jpeg" && data.starts_with(&[0xFF, 0xD8, 0xFF])
        ));
        assert_eq!(core.serve(format!("/book/{}/r/../book.json", book.id), geometry()), Served::NotFound);
        assert_eq!(core.serve("/book/../../etc/s/1.html".into(), geometry()), Served::NotFound);
        assert_eq!(core.serve(format!("/book/{}/s/999.html", book.id), geometry()), Served::NotFound);

        // Speech skips the cover and the licence; paging doesn't.
        assert_eq!(core.next_section(book.id.clone(), 0, false).unwrap(), Some(1));
        assert_eq!(core.next_section(book.id.clone(), 0, true).unwrap(), Some(detail.start));
        let last = detail.sections.len() as u32 - 1;
        assert_eq!(core.next_section(book.id.clone(), last - 1, true).unwrap(), None);
        assert_eq!(core.previous_section(book.id.clone(), detail.start, true).unwrap(), None);

        let sentences = core.sentences(book.id.clone(), ch1).unwrap();
        assert!(sentences[0].starts_with("Chapter I"));
        core.save_progress(book.id.clone(), Position { section: ch1, sentence: 3 }).unwrap();
        let p = core.progress(book.id.clone()).unwrap().unwrap();
        assert!(p.this_device && p.position.sentence == 3 && p.fraction > 0.0 && p.fraction < 0.05, "{p:?}");
        assert_eq!(p.device_name.as_deref(), Some("测试 iPhone"));
        assert_eq!(core.books().unwrap()[0].id, book.id, "the book just read comes first");

        // Settings persist field by field and reach the next document.
        let mut s = core.reader_settings().unwrap();
        assert_eq!(s, ReaderSettings::default());
        s.paper = Paper::Kami;
        s.font_size = 20.0;
        s.font = Some(Font::Serif);
        s.font_weight = Some(500);
        core.set_reader_settings(s.clone()).unwrap();
        drop(core);
        let core = YuyueCore::open(dir.clone(), "测试 iPhone".into(), "ios".into()).unwrap();
        assert_eq!(core.reader_settings().unwrap(), s);
        let body = core.section_document(book.id.clone(), ch1, geometry()).unwrap();
        assert!(body.contains(r#"data-yy-paper="kami""#) && body.contains("--yy-fs:20px") && body.contains("--yy-fw:500") && body.contains(r#"data-yy-fw="1""#) && body.contains("--yy-font:var(--yy-serif)"));

        // A book with settings of its own keeps them; the rest follow the shared ones.
        assert_eq!(core.book_reader_settings(book.id.clone()).unwrap(), None);
        let mut own = s.clone();
        own.font_size = 26.0;
        core.set_book_reader_settings(book.id.clone(), Some(own.clone())).unwrap();
        assert_eq!(core.book_reader_settings(book.id.clone()).unwrap(), Some(own));
        assert!(core.section_document(book.id.clone(), ch1, geometry()).unwrap().contains("--yy-fs:26px"));
        assert_eq!(core.reader_settings().unwrap(), s);
        core.set_book_reader_settings(book.id.clone(), None).unwrap();
        assert!(core.section_document(book.id.clone(), ch1, geometry()).unwrap().contains("--yy-fs:20px"));

        core.delete_book(txt.id.clone()).unwrap();
        assert_eq!(core.books().unwrap().len(), 1);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn two_devices_share_progress_and_settings() {
        let (da, db) = (temp("dev-a"), temp("dev-b"));
        let a = YuyueCore::open(da.clone(), "iPhone".into(), "ios".into()).unwrap();
        let b = YuyueCore::open(db.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = a.import_book(fixture("edge-cases.epub")).unwrap();
        b.import_book(fixture("edge-cases.epub")).unwrap();
        a.save_progress(book.id.clone(), Position { section: 1, sentence: 2 }).unwrap();
        let mut s = a.reader_settings().unwrap();
        s.paper = Paper::Dark;
        s.font_size = 16.0;
        a.set_reader_settings(s).unwrap();
        let mut s = b.reader_settings().unwrap();
        s.font = Some(Font::Serif);
        s.font_size = 22.0;
        b.set_reader_settings(s).unwrap();

        let exchange = |from: &YuyueCore, to: &YuyueCore| {
            let changes = from.export_changes(to.sync_version().unwrap()).unwrap();
            to.import_changes(changes).unwrap()
        };
        assert!(exchange(&a, &b) > 0);
        exchange(&b, &a);
        // Shared settings merge across devices while each device keeps its own font size.
        let sa = a.reader_settings().unwrap();
        let sb = b.reader_settings().unwrap();
        assert_eq!((sa.paper, sa.font, sa.font_size), (Paper::Dark, Some(Font::Serif), 16.0));
        assert_eq!((sb.paper, sb.font, sb.font_size), (Paper::Dark, Some(Font::Serif), 22.0));
        let latest = b.latest_progress(book.id.clone()).unwrap().unwrap();
        assert_eq!((latest.position.section, latest.device_name.as_deref(), latest.this_device), (1, Some("iPhone"), false));
        assert!(b.progress(book.id.clone()).unwrap().is_none());
        assert_eq!(exchange(&a, &b), 0);
        let devices = b.devices().unwrap();
        assert_eq!(devices.iter().map(|d| (d.name.as_str(), d.this_device)).collect::<Vec<_>>(), [("Mac", true), ("iPhone", false)]);
        assert_eq!(devices[1].last_book.as_deref(), Some(book.id.as_str()));
        // Everything from nothing: what a device puts in the shared folder.
        let everything = a.export_changes("{}".into()).unwrap();
        assert_eq!(b.import_changes(everything).unwrap(), 0);
        std::fs::remove_dir_all(&da).unwrap();
        std::fs::remove_dir_all(&db).unwrap();
    }

    #[test]
    fn font_size_stays_device_local_across_global_book_and_legacy_sync() {
        let (da, db) = (temp("fs-local-a"), temp("fs-local-b"));
        let a = YuyueCore::open(da.clone(), "iPhone".into(), "ios".into()).unwrap();
        let b = YuyueCore::open(db.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = a.import_book(fixture("edge-cases.epub")).unwrap();
        b.import_book(fixture("edge-cases.epub")).unwrap();

        let exchange = |from: &YuyueCore, to: &YuyueCore| {
            let changes = from.export_changes(to.sync_version().unwrap()).unwrap();
            to.import_changes(changes).unwrap()
        };

        // 1. Global font size is never exported or overwritten over sync.
        let mut sa = a.reader_settings().unwrap();
        sa.font_size = 15.0;
        a.set_reader_settings(sa).unwrap();
        let mut sb = b.reader_settings().unwrap();
        sb.font_size = 24.0;
        b.set_reader_settings(sb).unwrap();
        exchange(&a, &b);
        exchange(&b, &a);
        assert_eq!(a.reader_settings().unwrap().font_size, 15.0);
        assert_eq!(b.reader_settings().unwrap().font_size, 24.0);

        // 2. Per-book settings share paper/font while keeping font size per device
        //    (un-customized peers fall back to their own global font size).
        let mut own_a = a.reader_settings().unwrap();
        own_a.paper = Paper::Sage;
        own_a.font_size = 13.5;
        a.set_book_reader_settings(book.id.clone(), Some(own_a)).unwrap();
        exchange(&a, &b);
        let own_b = b.book_reader_settings(book.id.clone()).unwrap().unwrap();
        assert_eq!(own_b.paper, Paper::Sage);
        assert_eq!(own_b.font_size, 24.0);

        // Customizing per-book font size on Mac does not overwrite iPhone's per-book font size.
        let mut own_b_edit = own_b;
        own_b_edit.font_size = 27.0;
        b.set_book_reader_settings(book.id.clone(), Some(own_b_edit)).unwrap();
        exchange(&b, &a);
        assert_eq!(a.book_reader_settings(book.id.clone()).unwrap().unwrap().font_size, 13.5);
        assert_eq!(b.book_reader_settings(book.id.clone()).unwrap().unwrap().font_size, 27.0);

        // 3. Clearing per-book settings also clears that device's local per-book font size.
        b.set_book_reader_settings(book.id.clone(), None).unwrap();
        assert!(b.book_reader_settings(book.id.clone()).unwrap().is_none());

        // 4. Even a legacy remote CRDT op writing `settings/reader · fontSize` cannot overwrite a
        //    new-version device's font size.
        let dc = temp("fs-local-c");
        let c = YuyueCore::open(dc.clone(), "iPad".into(), "ios".into()).unwrap();
        assert_eq!(c.reader_settings().unwrap().font_size, ReaderSettings::default().font_size);
        let mut legacy = Store::in_memory("legacy-mac", Box::new(|| 9_999_999_999_999)).unwrap();
        legacy.set("settings/reader", "fontSize", json!(30.0)).unwrap();
        let legacy_delta = serde_json::to_string(&legacy.export(&Default::default()).unwrap()).unwrap();
        c.import_changes(legacy_delta).unwrap();
        assert_eq!(c.reader_settings().unwrap().font_size, ReaderSettings::default().font_size);

        std::fs::remove_dir_all(&da).unwrap();
        std::fs::remove_dir_all(&db).unwrap();
        std::fs::remove_dir_all(&dc).unwrap();
    }

    #[test]
    fn sync_parts_left_out_come_back_when_turned_on() {
        let (da, db) = (temp("part-a"), temp("part-b"));
        let a = YuyueCore::open(da.clone(), "iPhone".into(), "ios".into()).unwrap();
        let b = YuyueCore::open(db.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = a.import_book(fixture("edge-cases.epub")).unwrap();
        b.import_book(fixture("edge-cases.epub")).unwrap();
        a.save_progress(book.id.clone(), Position { section: 1, sentence: 2 }).unwrap();
        let mut s = a.reader_settings().unwrap();
        s.paper = Paper::Dark;
        a.set_reader_settings(s).unwrap();

        // Not sent: a's file has the progress but not the settings.
        let sent = a.export_changes_except("{}".into(), vec![SyncPart::Settings]).unwrap();
        assert!(sent.contains("progress/") && !sent.contains("\"settings/"));
        // Not taken: b reads a's whole file but leaves the settings out…
        let everything = a.export_changes("{}".into()).unwrap();
        assert!(b.import_changes_except(everything.clone(), vec![SyncPart::Settings]).unwrap() > 0);
        assert_ne!(b.reader_settings().unwrap().paper, Paper::Dark);
        assert!(b.latest_progress(book.id.clone()).unwrap().is_some());
        // A book's kept file, imported elsewhere, is the same book.
        let file = a.original_file(book.id.clone()).unwrap();
        assert_eq!(b.import_book(file).unwrap().id, book.id);
        // …and when they're on again, reading the same file from the start brings them.
        assert!(b.import_changes(everything).unwrap() > 0);
        assert_eq!(b.reader_settings().unwrap().paper, Paper::Dark);
        std::fs::remove_dir_all(&da).unwrap();
        std::fs::remove_dir_all(&db).unwrap();
    }

    #[test]
    fn serve_sniffs_extensionless_and_mismatched_epub_images() {
        use std::io::Write as _;
        let dir = temp("sniff-img");
        let epub = std::env::temp_dir().join(format!("yuyue-sniff-{}.epub", std::process::id()));
        let webp = b"RIFF\x1a\x00\x00\x00WEBPVP8 \x0e\x00\x00\x00\x00\x00\x00\x00";
        let png = [0x89u8, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0];
        {
            let file = std::fs::File::create(&epub).unwrap();
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in [
                ("META-INF/container.xml", br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.as_slice()),
                ("OEBPS/content.opf", r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">s</dc:identifier><dc:title>嗅探测试</dc:title><dc:language>zh</dc:language></metadata><manifest><item id="c" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="i1" href="img/rawimg" media-type="image/png"/><item id="i2" href="img/fake.jpg" media-type="image/jpeg"/></manifest><spine><itemref idref="c"/></spine></package>"#.as_bytes()),
                ("OEBPS/ch1.xhtml", r#"<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>至情鸟</h1><p><img src="img/rawimg"/><img src="img/fake.jpg"/></p></body></html>"#.as_bytes()),
                ("OEBPS/img/rawimg", png.as_slice()),
                ("OEBPS/img/fake.jpg", webp.as_slice()),
            ] {
                z.start_file(name, opts).unwrap();
                z.write_all(data).unwrap();
            }
            z.finish().unwrap();
        }
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(epub.to_string_lossy().into_owned()).unwrap();
        assert!(matches!(
            core.serve(format!("/book/{}/r/OEBPS/img/rawimg", book.id), geometry()),
            Served::Bytes { ref mime, ref data } if mime == "image/png" && data.starts_with(&png)
        ));
        assert!(matches!(
            core.serve(format!("/book/{}/r/OEBPS/img/fake.jpg", book.id), geometry()),
            Served::Bytes { ref mime, ref data } if mime == "image/webp" && data.starts_with(b"RIFF")
        ));
        let _ = std::fs::remove_file(&epub);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn serve_sniffs_embedded_fonts_and_publisher_font_mode_persists() {
        use std::io::Write as _;
        let dir = temp("publisher-font");
        let epub = std::env::temp_dir().join(format!("yuyue-pubfont-{}.epub", std::process::id()));
        let woff2 = b"wOF2\x00\x01\x00\x00testfontdata";
        let ttc = b"ttcf\x00\x01\x00\x00testcoll";
        {
            let file = std::fs::File::create(&epub).unwrap();
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in [
                ("META-INF/container.xml", br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.as_slice()),
                ("OEBPS/content.opf", r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">pf</dc:identifier><dc:title>精排测试</dc:title><dc:language>zh</dc:language></metadata><manifest><item id="c" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="f1" href="Fonts/rawfont" media-type="font/woff2"/><item id="f2" href="Fonts/book.ttc" media-type="font/collection"/></manifest><spine><itemref idref="c"/></spine></package>"#.as_bytes()),
                ("OEBPS/ch1.xhtml", r#"<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>序言</h1><p><span style="font-family: 'BookKai'">批注。</span></p></body></html>"#.as_bytes()),
                ("OEBPS/Fonts/rawfont", woff2.as_slice()),
                ("OEBPS/Fonts/book.ttc", ttc.as_slice()),
            ] {
                z.start_file(name, opts).unwrap();
                z.write_all(data).unwrap();
            }
            z.finish().unwrap();
        }
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(epub.to_string_lossy().into_owned()).unwrap();
        assert!(matches!(
            core.serve(format!("/book/{}/r/OEBPS/Fonts/rawfont", book.id), geometry()),
            Served::Bytes { ref mime, ref data } if mime == "font/woff2" && data == woff2
        ));
        assert!(matches!(
            core.serve(format!("/book/{}/r/OEBPS/Fonts/book.ttc", book.id), geometry()),
            Served::Bytes { ref mime, ref data } if mime == "font/collection" && data == ttc
        ));
        let mut s = core.reader_settings().unwrap();
        s.font = Some(Font::Publisher);
        s.font_face = None;
        core.set_reader_settings(s).unwrap();
        assert_eq!(core.reader_settings().unwrap().font, Some(Font::Publisher));
        let html = core.section_document(book.id.clone(), 0, geometry()).unwrap();
        assert!(html.contains(r#"data-yy-font="publisher""#), "{html}");
        assert!(!html.contains("--yy-font:"), "{html}");
        assert!(html.contains(r#"style="font-family: 'BookKai'""#), "{html}");
        let _ = std::fs::remove_file(&epub);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn save_progress_does_not_invalidate_companion_text_cache() {
        let dir = temp("perf-cov-cache");
        let core = YuyueCore::open(dir.clone(), "Test".into(), "windows".into()).unwrap();
        let book = core.import_book(fixture("beiying.txt")).unwrap();
        let snap1 = crate::companion::coverage::load_book_text(&core, &book.id).unwrap();
        let ptr1 = Arc::as_ptr(&snap1);

        // Repeated page turns / progress writes must NOT invalidate the companion text cache.
        for s in 0..5 {
            core.save_progress(book.id.clone(), Position { section: 0, sentence: s }).unwrap();
        }
        let snap2 = crate::companion::coverage::load_book_text(&core, &book.id).unwrap();
        assert_eq!(ptr1, Arc::as_ptr(&snap2), "save_progress must not bust companion text_cache");

        // Revision lookup and span recording should stay consistent and fast.
        let rev = core.book_text_revision(book.id.clone()).unwrap();
        assert_eq!(rev, snap1.revision);
        let changed = core
            .record_read_spans(
                book.id.clone(),
                rev.digest.clone(),
                vec![crate::companion::span::TextSpan {
                    section: 0,
                    start: crate::notes::TextPoint { sentence: 0, offset: 0 },
                    end: crate::notes::TextPoint { sentence: 0, offset: 5 },
                }],
            )
            .unwrap();
        assert!(changed);
        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn books_shelf_does_not_reimport_older_format_version() {
        let dir = temp("perf-shelf-lazy-reimport");
        let core = YuyueCore::open(dir.clone(), "Test".into(), "windows".into()).unwrap();
        let book = core.import_book(fixture("beiying.txt")).unwrap();
        let book_json = Path::new(&dir).join("books").join(&book.id).join("book.json");
        drop(core);

        // Simulate an older FORMAT_VERSION manifest on disk.
        let mut raw: Value = serde_json::from_str(&std::fs::read_to_string(&book_json).unwrap()).unwrap();
        raw["version"] = json!(book::FORMAT_VERSION.saturating_sub(1));
        std::fs::write(&book_json, serde_json::to_string_pretty(&raw).unwrap()).unwrap();

        let core = YuyueCore::open(dir.clone(), "Test".into(), "windows".into()).unwrap();
        let listed = core.books().unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, book.id);
        let after_books: Value = serde_json::from_str(&std::fs::read_to_string(&book_json).unwrap()).unwrap();
        assert_eq!(
            after_books["version"].as_u64(),
            Some(book::FORMAT_VERSION.saturating_sub(1) as u64),
            "books() must not trigger synchronous reimport on shelf load"
        );

        // Opening the book still lazily migrates to the current FORMAT_VERSION.
        let _ = core.book(book.id.clone()).unwrap();
        let after_open: Value = serde_json::from_str(&std::fs::read_to_string(&book_json).unwrap()).unwrap();
        assert_eq!(after_open["version"].as_u64(), Some(book::FORMAT_VERSION as u64));
        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn section_cache_clear_protects_unsafe_books_and_rebuilds_transparently() {
        use std::io::Write;
        let dir = temp("section-cache-clear");
        let ext_dir = temp("section-cache-ext");
        std::fs::create_dir_all(&ext_dir).unwrap();
        let core = YuyueCore::open(dir.clone(), "Test".into(), "windows".into()).unwrap();

        // 1. Managed EPUB
        let epub = core.import_book(fixture("edge-cases.epub")).unwrap();
        let epub_dir = core.book_dir(&epub.id).unwrap();
        assert!(epub_dir.join(crate::sections::PACK_FILE).is_file());
        assert!(!epub_dir.join("s").exists());
        let epub_html_before = core.section_document(epub.id.clone(), 0, geometry()).unwrap();
        let epub_sents_before = core.sentences(epub.id.clone(), 0).unwrap();

        // 2. Linked TXT with intact source
        let linked_ok_path = Path::new(&ext_dir).join("intact.txt");
        std::fs::write(&linked_ok_path, "第一章 相逢\n\n春风十里，不如读一页好书。\n\n第二章 别离\n\n秋水共长天一色。\n").unwrap();
        let linked_ok = core.link_book(linked_ok_path.to_string_lossy().into_owned()).unwrap();
        let linked_ok_sents = core.sentences(linked_ok.id.clone(), 0).unwrap();

        // 3. Linked TXT that gets modified on disk later (must NOT be evicted!)
        let linked_mod_path = Path::new(&ext_dir).join("modified.txt");
        std::fs::write(&linked_mod_path, "第一章 原版\n\n这是修改前的内容。\n").unwrap();
        let linked_mod = core.link_book(linked_mod_path.to_string_lossy().into_owned()).unwrap();
        std::fs::write(&linked_mod_path, "第一章 改版\n\n外部原文件已经被用户改写。\n").unwrap();

        // 4. Linked ZIP entry
        let zip_path = Path::new(&ext_dir).join("novels.zip");
        {
            let mut zw = zip::ZipWriter::new(std::fs::File::create(&zip_path).unwrap());
            zw.start_file("卷一.txt", zip::write::SimpleFileOptions::default()).unwrap();
            zw.write_all("第一章 启程\n\n山高水长。\n".as_bytes()).unwrap();
            zw.finish().unwrap();
        }
        let inspected = core.inspect_book_archive(zip_path.to_string_lossy().into_owned()).unwrap();
        let linked_zip = core
            .link_zip_entry(
                zip_path.to_string_lossy().into_owned(),
                inspected.entries[0].entry.clone(),
                inspected.entries[0].index,
            )
            .unwrap();
        let linked_zip_sents = core.sentences(linked_zip.id.clone(), 0).unwrap();

        // 5. External SAF-style book (must NOT be evicted!)
        let staged_ext = Path::new(&ext_dir).join("saf.txt");
        std::fs::write(&staged_ext, "第一章 云端\n\n来自外部权限的文本。\n").unwrap();
        let ext_book = core
            .link_external_book(
                staged_ext.to_string_lossy().into_owned(),
                "content://example/doc/1".into(),
                None,
                None,
            )
            .unwrap();
        std::fs::remove_file(&staged_ext).unwrap();

        // 6. Managed TXT marked as 文字版 (must NOT be evicted so AI polish edits stay intact!)
        let tv_path = Path::new(&ext_dir).join("transcript.txt");
        std::fs::write(&tv_path, "第一章 录音\n\n这是有声书文字版内容。\n").unwrap();
        let tv_book = core.import_book(tv_path.to_string_lossy().into_owned()).unwrap();
        lock(&core.store).set(&format!("textversion/{}", tv_book.id), "from", json!("rec-id")).unwrap();

        let stats = core.section_cache_stats().unwrap();
        assert_eq!(stats.cached_books, 6);
        assert_eq!(stats.clearable_books, 4); // fast check excludes tv_book and ext_book; modified linked file is caught on hash check during prune
        assert_eq!(stats.clearable_entries.len(), 4);
        assert_eq!(
            stats.clearable_entries.iter().map(|e| e.bytes).sum::<u64>(),
            stats.clearable_bytes
        );
        assert!(stats.clearable_entries.iter().any(|e| e.book_id == epub.id && e.bytes > 0));
        assert!(!stats.clearable_entries.iter().any(|e| e.book_id == tv_book.id));
        assert!(!stats.clearable_entries.iter().any(|e| e.book_id == ext_book.id));

        // Clear all clearable caches.
        let cleaned = core.prune_section_cache(0, 0).unwrap();
        assert_eq!(cleaned.cleared_books, 3, "epub + intact linked txt + linked zip cleared; modified/external/textversion protected");
        assert!(cleaned.freed_bytes > 0);
        // After pruning, only protected books (ext_book + tv_book + linked_mod after hash-check) remain;
        // linked_mod still shows in fast stats, while cleared books are gone from clearable_entries.
        let stats_after = core.section_cache_stats().unwrap();
        assert!(!stats_after.clearable_entries.iter().any(|e| e.book_id == epub.id));
        assert!(!stats_after.clearable_entries.iter().any(|e| e.book_id == linked_ok.id));
        assert!(!stats_after.clearable_entries.iter().any(|e| e.book_id == linked_zip.id));
        assert!(!epub_dir.join(crate::sections::PACK_FILE).exists());
        assert!(!core.book_dir(&linked_ok.id).unwrap().join(crate::sections::PACK_FILE).exists());
        assert!(!core.book_dir(&linked_zip.id).unwrap().join(crate::sections::PACK_FILE).exists());
        // Protected books still have their caches!
        assert!(core.book_dir(&linked_mod.id).unwrap().join(crate::sections::PACK_FILE).is_file());
        assert!(core.book_dir(&ext_book.id).unwrap().join(crate::sections::PACK_FILE).is_file());
        assert!(core.book_dir(&tv_book.id).unwrap().join(crate::sections::PACK_FILE).is_file());

        // Shelf listing must NOT wake up evicted caches.
        assert_eq!(core.books().unwrap().len(), 6);
        assert!(!epub_dir.join(crate::sections::PACK_FILE).exists());

        // Concurrent reopen of cleared EPUB rebuilds cleanly and returns identical HTML & sentences.
        let core_a = core.clone();
        let epub_id_a = epub.id.clone();
        let t1 = std::thread::spawn(move || core_a.sentences(epub_id_a, 0).unwrap());
        let rebuilt_html = core.section_document(epub.id.clone(), 0, geometry()).unwrap();
        let rebuilt_sents = t1.join().unwrap();
        assert_eq!(rebuilt_html, epub_html_before);
        assert_eq!(rebuilt_sents, epub_sents_before);
        assert!(epub_dir.join(crate::sections::PACK_FILE).is_file());

        // Cleared linked TXT and ZIP entry also rebuild transparently with exact sentence parity.
        assert_eq!(core.sentences(linked_ok.id.clone(), 0).unwrap(), linked_ok_sents);
        assert_eq!(core.sentences(linked_zip.id.clone(), 0).unwrap(), linked_zip_sents);

        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
        let _ = std::fs::remove_dir_all(&ext_dir);
    }

    #[test]
    fn section_cache_lru_prune_keeps_mru_and_compacts_legacy_s_dirs() {
        let dir = temp("section-cache-lru");
        let core = YuyueCore::open(dir.clone(), "Test".into(), "macos".into()).unwrap();

        let make_txt = |name: &str, body: &str| {
            let p = Path::new(&dir).join(name);
            std::fs::write(&p, body).unwrap();
            let b = core.import_book(p.to_string_lossy().into_owned()).unwrap();
            let _ = std::fs::remove_file(&p);
            b
        };
        let old_book = make_txt("old.txt", "第一章 旧书\n\n很久以前读过的一本书。");
        let mid_book = make_txt("mid.txt", "第一章 中间书\n\n前几天读过的一本书。");
        let new_book = make_txt("new.txt", "第一章 新书\n\n刚刚打开读的一本书。");

        // Convert `new_book` back to a legacy uncompressed `s/` directory to verify auto-compaction.
        let new_dir = core.book_dir(&new_book.id).unwrap();
        let new_html = book::section_html(&new_dir, 0).unwrap();
        let new_sents = book::sentences(&new_dir, 0).unwrap();
        std::fs::remove_file(new_dir.join(crate::sections::PACK_FILE)).unwrap();
        std::fs::create_dir_all(new_dir.join("s")).unwrap();
        std::fs::write(new_dir.join("s/0.html"), &new_html).unwrap();
        std::fs::write(new_dir.join("s/0.json"), serde_json::to_string(&new_sents).unwrap()).unwrap();
        assert!(crate::sections::inspect_cache(&new_dir).is_some_and(|info| info.has_legacy));

        // Establish explicit MRU order via progress timestamps (old < mid < new) far above file mtimes.
        let base_at = now_ms() + 10_000_000;
        {
            let mut store = lock(&core.store);
            let dev = store.device().to_string();
            store.set(&format!("progress/{}/{dev}", old_book.id), "position", json!({"section": 0, "sentence": 0, "fraction": 0.1, "at": base_at + 100})).unwrap();
            store.set(&format!("progress/{}/{dev}", mid_book.id), "position", json!({"section": 0, "sentence": 0, "fraction": 0.2, "at": base_at + 200})).unwrap();
            store.set(&format!("progress/{}/{dev}", new_book.id), "position", json!({"section": 0, "sentence": 0, "fraction": 0.3, "at": base_at + 300})).unwrap();
        }

        let res = core.prune_section_cache(2, 100 * 1024 * 1024).unwrap();
        assert_eq!(res.cleared_books, 1, "only the oldest book should be evicted");
        assert!(!core.book_dir(&old_book.id).unwrap().join(crate::sections::PACK_FILE).exists());
        assert!(core.book_dir(&mid_book.id).unwrap().join(crate::sections::PACK_FILE).is_file());
        assert!(new_dir.join(crate::sections::PACK_FILE).is_file(), "kept legacy book should be compacted into sections.pak");
        assert!(!new_dir.join("s").exists(), "legacy s/ folder should be removed after compaction");
        assert_eq!(book::section_html(&new_dir, 0).unwrap(), new_html);
        assert_eq!(book::sentences(&new_dir, 0).unwrap(), new_sents);

        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn obfuscated_colon_and_star_epub_resources_render_and_serve() {
        use std::io::Write as _;

        let dir = temp("obfuscated-colon-epub");
        let epub_path = std::env::temp_dir().join(format!("yuyue-api-colon-{}.epub", std::process::id()));
        let png_bytes = vec![0x89u8, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];
        let css_bytes = b"body { color: #222; background: url(../Images/_*:***:logo.png); }".to_vec();

        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = br#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:title>Obfuscated Paths</dc:title><dc:language>zh-CN</dc:language></metadata>
  <manifest>
    <item id="ch1" href="Text/_*:*:ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="Styles/_**:*:style.css" media-type="text/css"/>
    <item id="img" href="Images/_*:***:logo.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>"#;
        let ch1 = r#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><link rel="stylesheet" type="text/css" href="../Styles/_**:*:style.css"/></head>
<body><p><img alt="logo" src="../Images/_*:***:logo.png"/></p><p>正文第一段。</p></body>
</html>"#.as_bytes();

        {
            let file = std::fs::File::create(&epub_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in [
                ("META-INF/container.xml", container.as_slice()),
                ("OEBPS/content.opf", opf.as_slice()),
                ("OEBPS/Text/_*:*:ch1.xhtml", ch1),
                ("OEBPS/Styles/_**:*:style.css", css_bytes.as_slice()),
                ("OEBPS/Images/_*:***:logo.png", png_bytes.as_slice()),
            ] {
                zip.start_file(name, opts).unwrap();
                zip.write_all(data).unwrap();
            }
            zip.finish().unwrap();
        }

        let core = YuyueCore::open(dir.clone(), "Test".into(), "android".into()).unwrap();
        let summary = core.import_book(epub_path.to_string_lossy().into_owned()).unwrap();
        let book_dir = core.book_dir(&summary.id).unwrap();

        let doc = core.section_document(summary.id.clone(), 0, geometry()).unwrap();
        assert!(
            doc.contains(r#"src="../r/OEBPS/Images/_*%3A***%3Alogo.png""#),
            "expected encoded image src in section document, got: {doc}"
        );
        assert!(
            doc.contains(r#"href="../r/OEBPS/Styles/_**%3A*%3Astyle.css""#),
            "expected encoded stylesheet href in section document, got: {doc}"
        );

        let served_img_encoded = core.serve(format!("/book/{}/r/OEBPS/Images/_*%3A***%3Alogo.png", summary.id), geometry());
        assert_eq!(
            served_img_encoded,
            Served::Bytes { data: png_bytes.clone(), mime: "image/png".into() }
        );

        let served_img_raw = core.serve(format!("/book/{}/r/OEBPS/Images/_*:***:logo.png", summary.id), geometry());
        assert_eq!(
            served_img_raw,
            Served::Bytes { data: png_bytes, mime: "image/png".into() }
        );

        let served_css = core.serve(format!("/book/{}/r/OEBPS/Styles/_**%3A*%3Astyle.css", summary.id), geometry());
        assert_eq!(
            served_css,
            Served::Bytes { data: css_bytes, mime: "text/css".into() }
        );

        assert!(
            book::resource_path(&book_dir, "OEBPS/Images/_*:***:logo.png").is_none(),
            "colon resource path must never touch host filesystem r/"
        );

        let listed = crate::epub::list_archive_resources(&book_dir.join("original.epub"));
        assert!(listed.contains(&"OEBPS/Images/_*:***:logo.png".to_string()), "{listed:?}");
        assert!(listed.contains(&"OEBPS/Styles/_**:*:style.css".to_string()), "{listed:?}");

        drop(core);
        let _ = std::fs::remove_file(&epub_path);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn vertical_epub_defaults_to_vertical_and_respects_writing_direction_override() {
        use std::io::Write as _;
        let dir = std::env::temp_dir().join(format!("yuyue-vertical-writing-{}", now_ms()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let epub_path = dir.join("jp.epub");
        {
            let file = std::fs::File::create(&epub_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            for (name, data) in [
                ("META-INF/container.xml", br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.as_slice()),
                ("OEBPS/content.opf", r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">jp</dc:identifier><dc:title>縦書き本</dc:title><dc:language>ja</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine page-progression-direction="rtl"><itemref idref="c1"/></spine></package>"#.as_bytes()),
                ("OEBPS/ch1.xhtml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xml:lang=\"ja\"><body><p>屋上に申請を出した団体が対峙する。</p></body></html>".as_bytes()),
            ] {
                zip.start_file(name, opts).unwrap();
                zip.write_all(data).unwrap();
            }
            zip.finish().unwrap();
        }
        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).unwrap();
        let summary = core.import_book(epub_path.to_string_lossy().into_owned()).unwrap();
        let detail = core.book(summary.id.clone()).unwrap();
        assert!(detail.vertical, "RTL EPUB detail should report vertical=true");

        let auto_html = core.section_document(summary.id.clone(), 0, geometry()).unwrap();
        assert!(auto_html.contains(r#"data-yy-writing="vertical""#), "{auto_html}");

        let mut s = core.reader_settings().unwrap();
        s.writing = Some(WritingDirection::Horizontal);
        core.set_book_reader_settings(summary.id.clone(), Some(s.clone())).unwrap();
        assert_eq!(core.book_reader_settings(summary.id.clone()).unwrap().unwrap().writing, Some(WritingDirection::Horizontal));
        let horiz_html = core.section_document(summary.id.clone(), 0, geometry()).unwrap();
        assert!(!horiz_html.contains(r#"data-yy-writing="vertical""#), "{horiz_html}");

        s.writing = Some(WritingDirection::Vertical);
        core.set_book_reader_settings(summary.id.clone(), Some(s)).unwrap();
        let vert_html = core.section_document(summary.id.clone(), 0, geometry()).unwrap();
        assert!(vert_html.contains(r#"data-yy-writing="vertical""#), "{vert_html}");

        // Device sync timestamp round-trip.
        core.record_device_sync(1_735_000_123_000).unwrap();
        let devs = core.devices().unwrap();
        assert_eq!(devs[0].synced_at, Some(1_735_000_123_000));

        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
