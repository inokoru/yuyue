//! The book folder: everything an import produces, read back while reading.
//!
//! ```text
//! books/<id>/
//!   book.json        the manifest: title, sections, table of contents
//!   original.epub    the imported file, kept to re-import when the importer improves
//!   cover.jpg
//!   sections.pak     per-section compressed HTML + sentence arrays (legacy `s/` still readable)
//!   layout.json      a TXT's encoding and chapter rule, if the reader chose them
//!   r/…              images, stylesheets and fonts, at their paths in the EPUB
//! ```
//!
//! The id is the file's BLAKE3 hash, so importing the same file again finds the first import.
//! A book is built in a temporary folder and renamed into place, so a failed or interrupted
//! import never leaves half a book behind.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{Read, Seek, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use serde::{Deserialize, Serialize};

use crate::dom;
use crate::epub::{self, Kind, TocEntry};
use crate::error::{CoreError, Result};
use crate::normalize::{self, Context, Link, Normalized};
use crate::text::{self, Stats};
use crate::txt;

/// Bumped whenever an import would come out differently; books from older versions are
/// re-imported from their original file.
pub const FORMAT_VERSION: u32 = 7;

/// Fixed domain prefix separating Markdown book IDs from legacy TXT IDs of identical bytes.
pub const MARKDOWN_ID_PREFIX: &[u8] = b"yuyue:markdown:v1\0";

static SWAP_LOCK: Mutex<()> = Mutex::new(());
static MATERIALIZE_PRUNE_LOCK: Mutex<()> = Mutex::new(());
static MATERIALIZE_LOCKS: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> = OnceLock::new();
/// Bumped whenever any book's on-disk `book.json` is replaced (reimport or in-place heal)
/// so `YuyueCore`'s in-memory manifest cache never serves stale section metadata.
static MANIFEST_EPOCH: AtomicU64 = AtomicU64::new(0);

pub(crate) fn manifest_epoch() -> u64 {
    MANIFEST_EPOCH.load(Ordering::Acquire)
}

fn materialize_lock(key: &Path) -> Arc<Mutex<()>> {
    let table = MATERIALIZE_LOCKS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut guard = table.lock().unwrap_or_else(|e| e.into_inner());
    if guard.len() > 128 {
        guard.retain(|_, v| Arc::strong_count(v) > 1);
    }
    guard
        .entry(key.to_path_buf())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone()
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Format {
    Epub,
    Txt,
    /// Markdown documents (`.md`, `.markdown`), parsed to controlled semantic HTML.
    Markdown,
    /// Shown as it is printed (PDFKit, PdfRenderer); its pages are the one section's positions.
    Pdf,
    /// MOBI and AZW3, turned into an EPUB to read.
    Mobi,
    /// 有声书: a recording on its own (`audio`); its chapters' positions are milliseconds.
    Audio,
    /// 播客: an episode's script, written here (`podcast`), read like a TXT.
    Podcast,
}

impl Format {
    pub(crate) fn extension(self) -> &'static str {
        match self {
            Format::Epub => "epub",
            Format::Txt => "txt",
            Format::Markdown => "md",
            Format::Pdf => "pdf",
            Format::Mobi => "mobi",
            // No one file it came from: the recording is its files under `a/`.
            Format::Audio => "audio",
            Format::Podcast => "podcast",
        }
    }
}

/// Half-open `[start, end)` range of sentence indices within a section (e.g. code blocks skipped in speech).
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SentenceRange {
    pub start: u32,
    pub end: u32,
}

impl SentenceRange {
    pub fn contains(self, sentence: u32) -> bool {
        sentence >= self.start && sentence < self.end
    }
}

/// How a TXT was read: the encoding and the chapter rule chosen in 编码和目录 (none means the
/// importer's own guess).
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct TxtOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub encoding: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rule: Option<String>,
}

pub fn txt_options(dir: &Path) -> TxtOptions {
    fs::read_to_string(dir.join("layout.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// A cover path stored in `book.json` must stay inside the book's own folder and name an image.
/// Snapshots/sync can carry `book.json` from another device, so reject absolute paths, `..`,
/// backslashes/control bytes, hidden components and non-image extensions before joining.
pub(crate) fn safe_cover_path(raw: &str) -> bool {
    if raw.is_empty()
        || raw.len() > 512
        || raw.starts_with('.')
        || raw.chars().any(|c| c.is_control() || matches!(c, '\\' | ':'))
    {
        return false;
    }
    if raw.split('/').any(|part| part.is_empty() || part == "." || part == ".." || part.starts_with('.')) {
        return false;
    }
    let lower = raw.to_ascii_lowercase();
    // Keep in sync with `sniff_image_ext` (covers imported EPUBs/MOBIs write cover.<ext>).
    [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".avif"].iter().any(|ext| lower.ends_with(ext))
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Manifest {
    pub version: u32,
    pub id: String,
    pub format: Format,
    pub title: String,
    pub authors: Vec<String>,
    pub language: String,
    /// 13 digits, when the book says.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub isbn: Option<String>,
    /// File name of the cover image in the book folder.
    pub cover: Option<String>,
    /// The section reading starts at.
    pub start: u32,
    pub sections: Vec<SectionInfo>,
    pub toc: Vec<TocEntry>,
    /// Length of the main text (linear text sections), for progress and reading time.
    pub units: u32,
    pub read_minutes: u32,
    pub listen_minutes: u32,
    /// Whether the book itself declares vertical right-to-left layout (EPUB `page-progression-direction="rtl"`
    /// or vertical root/body CSS). `None` on legacy manifests imported before detection existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vertical: Option<bool>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct SectionInfo {
    pub title: Option<String>,
    /// Only when it differs from the book's language (an English chapter in a Chinese book).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lang: Option<String>,
    /// Stylesheets, as paths under `r/`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub styles: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body_class: Option<String>,
    pub linear: bool,
    pub kind: Kind,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub continued: bool,
    pub sentences: u32,
    pub units: u32,
    /// A PDF's pages; its positions count pages instead of sentences.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub pages: u32,
    /// An audiobook chapter's length in milliseconds; its positions count milliseconds.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub ms: u32,
    /// Sentence index ranges excluded from continuous read-aloud (e.g. Markdown block code).
    /// Older manifests without this field deserialize with an empty list.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub speech_skip: Vec<SentenceRange>,
}

impl SectionInfo {
    pub fn is_speech_skipped(&self, sentence: u32) -> bool {
        self.speech_skip.iter().any(|r| r.contains(sentence))
    }

    pub fn spoken_sentence_count(&self) -> u32 {
        let skipped: u32 = self
            .speech_skip
            .iter()
            .map(|r| r.end.min(self.sentences).saturating_sub(r.start.min(self.sentences)))
            .sum();
        self.sentences.saturating_sub(skipped)
    }
}

fn is_zero(n: &u32) -> bool {
    *n == 0
}

impl Manifest {
    pub fn section_lang(&self, n: u32) -> &str {
        self.sections.get(n as usize).and_then(|s| s.lang.as_deref()).unwrap_or(&self.language)
    }
}

pub fn book_id(bytes: &[u8]) -> String {
    blake3::hash(bytes).to_hex()[..32].to_string()
}

pub fn markdown_book_id(bytes: &[u8]) -> String {
    let mut hash = blake3::Hasher::new();
    hash.update(MARKDOWN_ID_PREFIX);
    hash.update(bytes);
    hash.finalize().to_hex()[..32].to_string()
}

pub fn book_id_for(format: Format, bytes: &[u8]) -> String {
    match format {
        Format::Markdown => markdown_book_id(bytes),
        _ => book_id(bytes),
    }
}

fn hash_file_ids(format: Format, reader: &mut impl Read) -> Result<(String, Option<String>)> {
    if format != Format::Markdown {
        let mut hash = blake3::Hasher::new();
        hash.update_reader(reader)?;
        return Ok((hash.finalize().to_hex()[..32].to_string(), None));
    }
    let mut md_hash = blake3::Hasher::new();
    md_hash.update(MARKDOWN_ID_PREFIX);
    let mut raw_hash = blake3::Hasher::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        md_hash.update(&buf[..n]);
        raw_hash.update(&buf[..n]);
    }
    Ok((
        md_hash.finalize().to_hex()[..32].to_string(),
        Some(raw_hash.finalize().to_hex()[..32].to_string()),
    ))
}

/// Result of importing or linking a file: the manifest and, for Markdown files, the legacy
/// unprefixed raw-byte BLAKE3 ID so callers can detect coexistence with an earlier TXT copy.
pub(crate) struct ImportedBook {
    pub manifest: Manifest,
    pub legacy_txt_id: Option<String>,
}

/// Imports a book file into `books_dir`. Importing a file that is already there returns the
/// existing book. Streams the BLAKE3 hash and copies the file directly so large comic EPUBs/PDFs
/// never load hundreds of megabytes into RAM at once.
pub fn import(books_dir: &Path, source: &Path) -> Result<Manifest> {
    Ok(import_with_dir(books_dir, source, None)?.manifest)
}

pub(crate) fn import_with_dir(books_dir: &Path, source: &Path, resource_dir: Option<&Path>) -> Result<ImportedBook> {
    ingest_from_disk(books_dir, source, resource_dir, IngestMode::Copy)
}

pub(crate) const LOCAL_SOURCE: &str = ".local-source";

const MAX_MATERIALIZED_FILES: usize = 20;
const MAX_MATERIALIZED_BYTES: u64 = 512 * 1024 * 1024;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
#[serde(untagged)]
pub(crate) enum LocalSource {
    /// Legacy `.local-source` written as a bare JSON path string.
    LegacyPath(PathBuf),
    /// Structured source descriptors (`file`, `zip_entry`, `external`).
    Structured(StructuredSource),
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Eq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub(crate) enum StructuredSource {
    File {
        path: PathBuf,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        relative: Option<String>,
    },
    ZipEntry {
        archive: PathBuf,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        relative_archive: Option<String>,
        entry: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        entry_index: Option<usize>,
    },
    External {
        uri: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        entry: Option<String>,
    },
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
struct MaterializedMeta {
    archive: String,
    archive_size: u64,
    archive_mtime_ns: u128,
    entry: String,
}

struct TempDirGuard(PathBuf);
impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn library_data_dir(books_dir: &Path) -> &Path {
    if books_dir.file_name().is_some_and(|n| n == "books") {
        books_dir.parent().unwrap_or(books_dir)
    } else {
        books_dir
    }
}

pub(crate) fn materialized_dir(books_dir: &Path) -> PathBuf {
    if books_dir.file_name().is_some_and(|n| n == "books")
        && let Some(data_dir) = books_dir.parent()
    {
        return data_dir.join("cache").join("materialized");
    }
    books_dir.join(".materialized")
}

pub(crate) fn materialized_path(books_dir: &Path, id: &str, format: Format) -> PathBuf {
    materialized_dir(books_dir).join(format!("{id}.{}", format.extension()))
}

pub(crate) fn evict_materialized(books_dir: &Path, id: &str) {
    let dir = materialized_dir(books_dir);
    let prefix = format!("{id}.");
    let Ok(entries) = fs::read_dir(&dir) else { return };
    for entry in entries.flatten() {
        let name = entry.file_name();
        if name.to_str().is_some_and(|n| n.starts_with(&prefix)) {
            let path = entry.path();
            crate::epub::evict_cached_under(&path);
            let _ = fs::remove_file(path);
        }
    }
}

/// Strips Windows verbatim prefixes (`\\?\C:\...` -> `C:\...`, `\\?\UNC\srv\sh` -> `\\srv\sh`)
/// and resolves `.` and `..` lexically so relative-path arithmetic is immune to `..` / verbatim drift.
fn normalize_lexical(path: &Path) -> PathBuf {
    use std::path::Component;
    let abs = std::path::absolute(path).unwrap_or_else(|_| path.to_path_buf());
    let cleaned = if let Some(s) = abs.to_str() {
        if let Some(unc) = s.strip_prefix(r"\\?\UNC\") {
            PathBuf::from(format!(r"\\{unc}"))
        } else if let Some(rest) = s.strip_prefix(r"\\?\") {
            PathBuf::from(rest)
        } else {
            abs
        }
    } else {
        abs
    };
    let mut out = PathBuf::new();
    for comp in cleaned.components() {
        match comp {
            Component::Prefix(p) => out.push(p.as_os_str()),
            Component::RootDir => out.push(comp.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => {
                // Never pop past prefix/root.
                if matches!(out.components().next_back(), Some(Component::Normal(_))) {
                    out.pop();
                }
            }
            Component::Normal(s) => out.push(s),
        }
    }
    out
}

/// Resolves symlinks on existing directories (e.g. macOS `/var` -> `/private/var`) while falling
/// back cleanly to lexical normalization when the path does not yet exist.
fn normalize_for_relative(path: &Path) -> PathBuf {
    if let Ok(canon) = path.canonicalize() {
        return normalize_lexical(&canon);
    }
    if let (Some(parent), Some(name)) = (path.parent(), path.file_name())
        && let Ok(canon_parent) = parent.canonicalize()
    {
        return normalize_lexical(&canon_parent.join(name));
    }
    normalize_lexical(path)
}

fn components_equal(a: &std::path::Component<'_>, b: &std::path::Component<'_>) -> bool {
    use std::path::Component;
    match (a, b) {
        (Component::Normal(x), Component::Normal(y)) if cfg!(windows) => {
            x.to_string_lossy().eq_ignore_ascii_case(&y.to_string_lossy())
        }
        _ => a == b,
    }
}

pub(crate) fn compute_relative_path(base: &Path, target: &Path) -> Option<String> {
    use std::path::Component;
    let base = normalize_for_relative(base);
    let target = normalize_for_relative(target);
    let base_parts: Vec<_> = base.components().collect();
    let target_parts: Vec<_> = target.components().collect();

    let mut b_idx = 0usize;
    let mut t_idx = 0usize;

    match (base_parts.first(), target_parts.first()) {
        (Some(Component::Prefix(bp)), Some(Component::Prefix(tp))) => {
            let bs = bp.as_os_str().to_string_lossy();
            let ts = tp.as_os_str().to_string_lossy();
            if !bs.eq_ignore_ascii_case(&ts) {
                return None;
            }
            b_idx = 1;
            t_idx = 1;
        }
        (Some(Component::Prefix(_)), _) | (_, Some(Component::Prefix(_))) => return None,
        _ => {}
    }

    if base_parts.get(b_idx) != target_parts.get(t_idx) {
        return None;
    }
    if matches!(base_parts.get(b_idx), Some(Component::RootDir)) {
        b_idx += 1;
        t_idx += 1;
    }

    while b_idx < base_parts.len()
        && t_idx < target_parts.len()
        && components_equal(&base_parts[b_idx], &target_parts[t_idx])
    {
        b_idx += 1;
        t_idx += 1;
    }

    let mut rel = Vec::new();
    for part in &base_parts[b_idx..] {
        if matches!(part, Component::Normal(_)) {
            rel.push("..".to_string());
        }
    }
    for part in &target_parts[t_idx..] {
        match part {
            Component::Normal(s) => rel.push(s.to_str()?.to_string()),
            Component::CurDir => {}
            Component::ParentDir | Component::Prefix(_) | Component::RootDir => return None,
        }
    }
    if rel.is_empty() {
        return None;
    }
    Some(rel.join("/"))
}

pub(crate) fn resolve_relative_path(base: &Path, rel: &str) -> Option<PathBuf> {
    resolve_relative_from(normalize_lexical(base), rel)
}

fn resolve_relative_from(mut out: PathBuf, rel: &str) -> Option<PathBuf> {
    use std::path::Component;
    if rel.is_empty() || rel.contains('\0') {
        return None;
    }
    for seg in rel.split(['/', '\\']) {
        match seg {
            "" | "." => {}
            ".." => {
                if !matches!(out.components().next_back(), Some(Component::Normal(_))) {
                    return None;
                }
                out.pop();
            }
            other => {
                // Reject drive prefixes or colon-injected segments (`C:`, ADS) inside relative paths.
                if other.contains(':') {
                    return None;
                }
                out.push(other);
            }
        }
    }
    out.is_absolute().then_some(out)
}

fn resolve_disk_path(books_dir: &Path, path: &Path, relative: Option<&str>) -> Option<PathBuf> {
    // Prefer the relative sibling copy first so duplicating a portable library onto a USB drive
    // while the original copy still exists on C:\ reads from the portable drive's own files.
    if let Some(rel) = relative {
        let base = library_data_dir(books_dir);
        if let Some(candidate) = resolve_relative_path(base, rel)
            && candidate.is_file()
        {
            return Some(candidate);
        }
        if let Some(candidate) = resolve_relative_from(normalize_for_relative(base), rel)
            && candidate.is_file()
        {
            return Some(candidate);
        }
    }
    if path.is_absolute() && path.is_file() {
        return Some(path.to_path_buf());
    }
    None
}

pub(crate) fn is_linked(dir: &Path) -> bool {
    dir.join(LOCAL_SOURCE).is_file()
}

pub(crate) fn read_local_source(dir: &Path) -> Option<LocalSource> {
    let raw = fs::read(dir.join(LOCAL_SOURCE)).ok()?;
    // Tolerate a leading UTF-8 BOM if an external tool rewrote `.local-source`.
    let bytes = raw.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&raw);
    serde_json::from_slice::<LocalSource>(bytes).ok()
}

pub(crate) fn external_source(dir: &Path) -> Option<(String, Option<String>)> {
    match read_local_source(dir)? {
        LocalSource::Structured(StructuredSource::External { uri, entry }) => Some((uri, entry)),
        _ => None,
    }
}

fn file_source_record(books_dir: &Path, source: &Path) -> LocalSource {
    let relative = compute_relative_path(library_data_dir(books_dir), source);
    LocalSource::Structured(StructuredSource::File {
        path: source.to_path_buf(),
        relative,
    })
}

fn zip_source_record(books_dir: &Path, archive: &Path, entry: String, entry_index: Option<usize>) -> LocalSource {
    let relative_archive = compute_relative_path(library_data_dir(books_dir), archive);
    LocalSource::Structured(StructuredSource::ZipEntry {
        archive: archive.to_path_buf(),
        relative_archive,
        entry,
        entry_index,
    })
}

enum IngestMode {
    Copy,
    Link(LocalSource),
}

enum BuildInput<'a> {
    Path(&'a Path),
    Bytes(&'a [u8]),
}

impl BuildInput<'_> {
    fn as_bytes(&self) -> Result<std::borrow::Cow<'_, [u8]>> {
        match self {
            BuildInput::Path(p) => Ok(std::borrow::Cow::Owned(fs::read(p)?)),
            BuildInput::Bytes(b) => Ok(std::borrow::Cow::Borrowed(b)),
        }
    }
}

fn check_outside_library(books_dir: &Path, source: &Path) -> Result<PathBuf> {
    let abs = std::path::absolute(source)?;
    if abs.canonicalize()?.starts_with(books_dir.canonicalize()?) {
        return Err(CoreError::bad_book("the source is already inside the library"));
    }
    Ok(abs)
}

#[allow(clippy::too_many_arguments)]
fn build_format(
    tmp: &Path,
    id: &str,
    format: Format,
    input: BuildInput<'_>,
    title: &str,
    txt_opts: &TxtOptions,
    md_path: Option<&Path>,
    resource_dir: Option<&Path>,
    prev_dir: Option<&Path>,
    sections_only: bool,
) -> Result<Manifest> {
    match format {
        Format::Pdf => build_pdf(tmp, id, title),
        Format::Epub => match input {
            BuildInput::Path(p) => build_epub(tmp, id, p, title, Format::Epub, sections_only),
            BuildInput::Bytes(b) => {
                let staged = tmp.join("staged.epub");
                fs::write(&staged, b)?;
                let built = build_epub(tmp, id, &staged, title, Format::Epub, sections_only);
                let _ = fs::remove_file(&staged);
                built
            }
        },
        Format::Mobi => build_mobi(tmp, id, &input.as_bytes()?, title, sections_only),
        Format::Txt => build_txt(tmp, id, &input.as_bytes()?, title, txt_opts, sections_only),
        Format::Markdown => crate::markdown::build(
            tmp,
            id,
            &input.as_bytes()?,
            title,
            md_path,
            resource_dir,
            prev_dir,
        ),
        Format::Audio | Format::Podcast => Err(CoreError::bad_book("not a book file")),
    }
}

fn ingest_from_disk(
    books_dir: &Path,
    source: &Path,
    resource_dir: Option<&Path>,
    mode: IngestMode,
) -> Result<ImportedBook> {
    let mut file = std::io::BufReader::new(fs::File::open(source)?);
    let mut header = Vec::new();
    (&mut file).take(8192).read_to_end(&mut header)?;
    if header.is_empty() {
        return Err(CoreError::Empty);
    }
    let format = detect_source(source, &header)?;
    file.rewind()?;
    let (id, legacy_txt_id) = hash_file_ids(format, &mut file)?;
    drop(file);
    let title = source.file_stem().and_then(|s| s.to_str()).unwrap_or("").trim().to_string();
    ingest_resolved(books_dir, &id, legacy_txt_id, format, BuildInput::Path(source), Some(source), &title, resource_dir, mode)
}

#[allow(clippy::too_many_arguments)]
fn ingest_resolved(
    books_dir: &Path,
    id: &str,
    legacy_txt_id: Option<String>,
    format: Format,
    input: BuildInput<'_>,
    source_disk_path: Option<&Path>,
    title: &str,
    resource_dir: Option<&Path>,
    mode: IngestMode,
) -> Result<ImportedBook> {
    let dir = books_dir.join(id);
    let existing_any = load(&dir).ok();
    let existing = existing_any.as_ref().filter(|m| m.version == FORMAT_VERSION);
    let already_managed = dir.join(format!("original.{}", format.extension())).is_file();

    if let Some(existing_manifest) = existing {
        let should_enrich = format == Format::Markdown
            && resource_dir.is_some()
            && source_disk_path.is_some_and(|p| crate::markdown::can_enrich_resources(&dir, p, resource_dir));
        if !should_enrich {
            if let IngestMode::Link(record) = &mode
                && !already_managed
                && dir.join(LOCAL_SOURCE).is_file()
            {
                write_local_source(&dir, record)?;
            }
            return Ok(ImportedBook {
                manifest: existing_manifest.clone(),
                legacy_txt_id,
            });
        }
    }

    // Never silently downgrade an existing managed book (`original.*`) to linked across a FORMAT_VERSION bump.
    let effective_mode = if already_managed && matches!(mode, IngestMode::Link(_)) {
        IngestMode::Copy
    } else {
        mode
    };
    let existing_cover = existing_any
        .as_ref()
        .and_then(|m| m.cover.as_deref().filter(|c| c.starts_with("cover-own-")).map(str::to_string));

    let manifest = build_into(books_dir, id, |tmp| {
        let copied_path;
        let build_input = match &effective_mode {
            IngestMode::Copy => {
                copied_path = tmp.join(format!("original.{}", format.extension()));
                match input {
                    BuildInput::Path(p) => {
                        fs::copy(p, &copied_path)?;
                    }
                    BuildInput::Bytes(b) => {
                        fs::write(&copied_path, b)?;
                    }
                }
                BuildInput::Path(&copied_path)
            }
            IngestMode::Link(record) => {
                write_local_source(tmp, record)?;
                input
            }
        };
        let built = build_format(
            tmp,
            id,
            format,
            build_input,
            title,
            &TxtOptions::default(),
            source_disk_path,
            resource_dir,
            existing.map(|_| dir.as_path()),
            false,
        );
        preserve_own_cover(built, &dir, tmp, existing_cover.as_deref())
    })?;
    Ok(ImportedBook { manifest, legacy_txt_id })
}

/// Builds the reader cache while leaving the source file in its original location.
#[cfg(test)]
pub(crate) fn link(books_dir: &Path, source: &Path) -> Result<Manifest> {
    Ok(link_with_dir(books_dir, source, None)?.manifest)
}

/// Builds the reader cache while leaving the source file in its original location.
pub(crate) fn link_with_dir(books_dir: &Path, source: &Path, resource_dir: Option<&Path>) -> Result<ImportedBook> {
    let source = check_outside_library(books_dir, source)?;
    let record = file_source_record(books_dir, &source);
    ingest_from_disk(books_dir, &source, resource_dir, IngestMode::Link(record))
}

/// Links a single book entry inside a local `.zip` archive without keeping an extracted `original.*` copy.
/// Reads directly from the cached `ZipArchive` in memory — zero temporary disk staging for TXT/MD/MOBI/PDF.
pub(crate) fn link_zip_entry(
    books_dir: &Path,
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
) -> Result<ImportedBook> {
    let archive = check_outside_library(books_dir, archive)?;
    let (leaf, bytes) = crate::book_archive::read_entry_with_name(&archive, entry_name, entry_index)?;
    if bytes.is_empty() {
        return Err(CoreError::Empty);
    }
    let leaf_path = Path::new(&leaf);
    let format = detect_source(leaf_path, &bytes[..bytes.len().min(8192)])?;
    let mut cursor = std::io::Cursor::new(&bytes);
    let (id, legacy_txt_id) = hash_file_ids(format, &mut cursor)?;
    let title = leaf_path.file_stem().and_then(|s| s.to_str()).unwrap_or("").trim();
    let record = zip_source_record(books_dir, &archive, entry_name.to_string(), entry_index);
    ingest_resolved(
        books_dir,
        &id,
        legacy_txt_id,
        format,
        BuildInput::Bytes(&bytes),
        None,
        title,
        None,
        IngestMode::Link(record),
    )
}

/// Builds the reader cache from a temporary staged file while recording an external URI (e.g., Android SAF)
/// in `.local-source`, keeping no `original.*` copy inside the library.
pub(crate) fn link_external_book(
    books_dir: &Path,
    staged_source: &Path,
    external_uri: &str,
    external_entry: Option<&str>,
    resource_dir: Option<&Path>,
) -> Result<ImportedBook> {
    if external_uri.trim().is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("外部文件地址无效", "Invalid external source URI."),
        });
    }
    let record = LocalSource::Structured(StructuredSource::External {
        uri: external_uri.to_string(),
        entry: external_entry.map(str::to_string),
    });
    ingest_from_disk(books_dir, staged_source, resource_dir, IngestMode::Link(record))
}

/// Registers an external PDF (e.g., Android SAF) using its streamed BLAKE3 book ID with zero file copy.
pub(crate) fn link_external_pdf(
    books_dir: &Path,
    book_id: &str,
    title: &str,
    external_uri: &str,
    external_entry: Option<&str>,
) -> Result<ImportedBook> {
    if book_id.len() != 32 || !book_id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("书籍标识格式无效", "Invalid book ID."),
        });
    }
    if external_uri.trim().is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("外部文件地址无效", "Invalid external source URI."),
        });
    }
    let id = book_id.to_ascii_lowercase();
    let dir = books_dir.join(&id);
    let record = LocalSource::Structured(StructuredSource::External {
        uri: external_uri.to_string(),
        entry: external_entry.map(str::to_string),
    });
    let existing_any = load(&dir).ok();
    if let Some(existing_manifest) = existing_any.as_ref().filter(|m| m.version == FORMAT_VERSION) {
        if existing_manifest.format != Format::Pdf {
            return Err(CoreError::bad_book("not a pdf"));
        }
        if !dir.join("original.pdf").is_file() && dir.join(LOCAL_SOURCE).is_file() {
            write_local_source(&dir, &record)?;
        }
        return Ok(ImportedBook {
            manifest: existing_manifest.clone(),
            legacy_txt_id: None,
        });
    }
    if dir.join("original.pdf").is_file() {
        // Existing managed PDF from an older FORMAT_VERSION: reimport as managed rather than downgrading.
        let manifest = reimport(books_dir, &id, None)?;
        return Ok(ImportedBook { manifest, legacy_txt_id: None });
    }
    let existing_cover = existing_any
        .as_ref()
        .and_then(|m| m.cover.as_deref().filter(|c| c.starts_with("cover-own-")).map(str::to_string));
    let manifest = build_into(books_dir, &id, |tmp| {
        write_local_source(tmp, &record)?;
        let built = build_pdf(tmp, &id, title.trim());
        preserve_own_cover(built, &dir, tmp, existing_cover.as_deref())
    })?;
    Ok(ImportedBook {
        manifest,
        legacy_txt_id: None,
    })
}

fn preserve_own_cover(built: Result<Manifest>, old_dir: &Path, tmp: &Path, own: Option<&str>) -> Result<Manifest> {
    match (built, own) {
        (Ok(mut m), Some(own)) if m.format != Format::Pdf && old_dir.join(own).is_file() => {
            fs::copy(old_dir.join(own), tmp.join(own))?;
            m.cover = Some(own.to_string());
            fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&m)?)?;
            Ok(m)
        }
        (built, _) => built,
    }
}

fn write_local_source(dir: &Path, source: &LocalSource) -> Result<()> {
    let temporary = dir.join(format!("{LOCAL_SOURCE}-{:016x}", crate::sections::unique_nonce()));
    fs::write(&temporary, serde_json::to_vec(source)?)?;
    if let Err(e) = fs::rename(&temporary, dir.join(LOCAL_SOURCE)) {
        let _ = fs::remove_file(&temporary);
        return Err(e.into());
    }
    Ok(())
}

fn not_found_source_error() -> CoreError {
    CoreError::not_found(crate::i18n::tr(
        "原文件已被移动或无法读取，请重新导入此书",
        "The original file was moved or can't be read. Import this book again.",
    ))
}

fn book_id_from_dir(dir: &Path) -> Option<&str> {
    dir.file_name().and_then(|s| s.to_str())
}

fn materialize_zip_entry(
    books_dir: &Path,
    id: &str,
    format: Format,
    archive: &Path,
    entry: &str,
    entry_index: Option<usize>,
) -> Result<PathBuf> {
    let cache_dir = materialized_dir(books_dir);
    let dest = materialized_path(books_dir, id, format);
    let book_lock = materialize_lock(&dest);
    let _book_guard = book_lock.lock().unwrap_or_else(|e| e.into_inner());

    let meta_path = cache_dir.join(format!("{id}.{}.meta", format.extension()));
    let stat = fs::metadata(archive)?;
    let mtime_ns = stat
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let expected = MaterializedMeta {
        archive: archive.to_string_lossy().into_owned(),
        archive_size: stat.len(),
        archive_mtime_ns: mtime_ns,
        entry: entry.to_string(),
    };

    if dest.is_file()
        && let Ok(raw) = fs::read(&meta_path)
        && let Ok(cached) = serde_json::from_slice::<MaterializedMeta>(&raw)
        && cached == expected
    {
        // Touch mtime on hit so `prune_materialized_cache` evicts true LRU instead of FIFO.
        if let Ok(f) = fs::File::options().write(true).open(&dest) {
            let _ = f.set_modified(std::time::SystemTime::now());
        }
        return Ok(dest);
    }

    fs::create_dir_all(&cache_dir)?;
    let tmp = cache_dir.join(format!(".tmp-{id}-{:016x}.{}", crate::sections::unique_nonce(), format.extension()));
    if let Err(e) = crate::book_archive::extract_entry_to(archive, entry, entry_index, &tmp) {
        let _ = fs::remove_file(&tmp);
        return Err(e);
    }
    crate::epub::evict_cached_under(&dest);
    if let Err(e) = fs::rename(&tmp, &dest) {
        let _ = fs::remove_file(&tmp);
        return Err(e.into());
    }
    let _ = fs::write(&meta_path, serde_json::to_vec(&expected)?);
    {
        let _prune_guard = MATERIALIZE_PRUNE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        prune_materialized_cache(&cache_dir, &dest);
    }
    Ok(dest)
}

fn prune_materialized_cache(cache_dir: &Path, keep: &Path) {
    let Ok(entries) = fs::read_dir(cache_dir) else { return };
    let mut items: Vec<(PathBuf, u64, std::time::SystemTime)> = Vec::new();
    let mut total_bytes = 0u64;
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = entry.file_name().to_str().map(str::to_string) else { continue };
        if name.starts_with(".tmp-") || name.ends_with(".meta") || !path.is_file() {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue };
        let len = meta.len();
        total_bytes = total_bytes.saturating_add(len);
        let mtime = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
        items.push((path, len, mtime));
    }
    if items.len() <= MAX_MATERIALIZED_FILES && total_bytes <= MAX_MATERIALIZED_BYTES {
        return;
    }
    items.sort_by_key(|(_, _, mtime)| *mtime);
    let mut remaining = items.len();
    for (path, len, _) in items {
        if remaining <= MAX_MATERIALIZED_FILES && total_bytes <= MAX_MATERIALIZED_BYTES {
            break;
        }
        if path == keep {
            continue;
        }
        let candidate_lock = materialize_lock(&path);
        let Ok(_guard) = candidate_lock.try_lock() else { continue };
        crate::epub::evict_cached_under(&path);
        if fs::remove_file(&path).is_ok() {
            if let Some(name) = path.file_name().and_then(|s| s.to_str()) {
                let _ = fs::remove_file(cache_dir.join(format!("{name}.meta")));
            }
            remaining = remaining.saturating_sub(1);
            total_bytes = total_bytes.saturating_sub(len);
        }
    }
}

enum ResolvedSource {
    Managed(PathBuf),
    DiskFile(PathBuf),
    ZipEntry {
        archive: PathBuf,
        entry: String,
        entry_index: Option<usize>,
    },
    ExternalMaterialized(PathBuf),
}

fn resolve_source(dir: &Path, format: Format) -> Result<ResolvedSource> {
    let managed = dir.join(format!("original.{}", format.extension()));
    if managed.is_file() {
        return Ok(ResolvedSource::Managed(managed));
    }
    let books_dir = dir.parent().unwrap_or(dir);
    match read_local_source(dir).ok_or_else(not_found_source_error)? {
        LocalSource::LegacyPath(p) => (p.is_absolute() && p.is_file())
            .then_some(ResolvedSource::DiskFile(p))
            .ok_or_else(not_found_source_error),
        LocalSource::Structured(StructuredSource::File { path, relative }) => {
            resolve_disk_path(books_dir, &path, relative.as_deref())
                .map(ResolvedSource::DiskFile)
                .ok_or_else(not_found_source_error)
        }
        LocalSource::Structured(StructuredSource::ZipEntry {
            archive,
            relative_archive,
            entry,
            entry_index,
        }) => {
            let resolved = resolve_disk_path(books_dir, &archive, relative_archive.as_deref())
                .ok_or_else(not_found_source_error)?;
            Ok(ResolvedSource::ZipEntry { archive: resolved, entry, entry_index })
        }
        LocalSource::Structured(StructuredSource::External { .. }) => {
            let id = book_id_from_dir(dir).ok_or_else(not_found_source_error)?;
            let cached = materialized_path(books_dir, id, format);
            cached
                .is_file()
                .then_some(ResolvedSource::ExternalMaterialized(cached))
                .ok_or_else(not_found_source_error)
        }
    }
}

/// Returns the user-facing source file path (for Explorer reveal): the `.zip` archive itself for
/// `ZipEntry` links, the linked file for `File` links, or `original.<ext>` for managed books.
pub(crate) fn source_path(dir: &Path, format: Format) -> Result<PathBuf> {
    match resolve_source(dir, format)? {
        ResolvedSource::Managed(p) | ResolvedSource::DiskFile(p) | ResolvedSource::ZipEntry { archive: p, .. } => Ok(p),
        ResolvedSource::ExternalMaterialized(_) => Err(not_found_source_error()),
    }
}

pub(crate) fn original_path(dir: &Path, format: Format) -> Result<PathBuf> {
    match resolve_source(dir, format)? {
        ResolvedSource::Managed(p) | ResolvedSource::DiskFile(p) | ResolvedSource::ExternalMaterialized(p) => Ok(p),
        ResolvedSource::ZipEntry { archive, entry, entry_index } => {
            let books_dir = dir.parent().unwrap_or(dir);
            let id = book_id_from_dir(dir).ok_or_else(not_found_source_error)?;
            materialize_zip_entry(books_dir, id, format, &archive, &entry, entry_index)
        }
    }
}

/// Reads original book bytes directly (for ZIP entries, streams from the ZIP in memory without
/// creating a materialized cache file on disk).
pub(crate) fn read_original_bytes(dir: &Path, format: Format) -> Result<Vec<u8>> {
    match resolve_source(dir, format)? {
        ResolvedSource::ZipEntry { archive, entry, entry_index } => {
            crate::book_archive::read_entry_bytes(&archive, &entry, entry_index)
        }
        ResolvedSource::Managed(p) | ResolvedSource::DiskFile(p) | ResolvedSource::ExternalMaterialized(p) => {
            Ok(fs::read(p)?)
        }
    }
}

/// Returns the uncompressed byte size of the original book without extracting ZIP entries.
pub(crate) fn original_byte_len(dir: &Path, format: Format) -> Option<u64> {
    match resolve_source(dir, format).ok()? {
        ResolvedSource::ZipEntry { archive, entry, entry_index } => {
            crate::book_archive::entry_uncompressed_size(&archive, &entry, entry_index)
        }
        ResolvedSource::Managed(p) | ResolvedSource::DiskFile(p) | ResolvedSource::ExternalMaterialized(p) => {
            fs::metadata(p).ok().map(|m| m.len())
        }
    }
}

/// Fast, non-intrusive original size estimate for passive UI counts (`snapshot_counts`):
/// avoids parsing `book.json` or opening external ZIP archives (which could trigger OS
/// folder permission prompts or scan large archives on disk).
pub(crate) fn estimated_linked_original_bytes(dir: &Path) -> u64 {
    let books_dir = dir.parent().unwrap_or(dir);
    match read_local_source(dir) {
        Some(LocalSource::LegacyPath(p)) => {
            if p.is_absolute() {
                fs::metadata(&p).ok().filter(|m| m.is_file()).map(|m| m.len()).unwrap_or(0)
            } else {
                0
            }
        }
        Some(LocalSource::Structured(StructuredSource::File { path, relative })) => {
            resolve_disk_path(books_dir, &path, relative.as_deref())
                .and_then(|p| fs::metadata(p).ok())
                .map(|m| m.len())
                .unwrap_or(0)
        }
        Some(LocalSource::Structured(StructuredSource::ZipEntry { .. }))
        | Some(LocalSource::Structured(StructuredSource::External { .. })) => {
            // If already materialized inside our own cache dir, stat that without touching external files.
            if let Some(id) = book_id_from_dir(dir) {
                let cache_dir = materialized_dir(books_dir);
                let prefix = format!("{id}.");
                if let Ok(entries) = fs::read_dir(cache_dir) {
                    for e in entries.flatten() {
                        let name = e.file_name();
                        let name = name.to_string_lossy();
                        if name.starts_with(&prefix) && !name.ends_with(".meta") {
                            if let Ok(m) = e.metadata() {
                                if m.is_file() {
                                    return m.len();
                                }
                            }
                        }
                    }
                }
            }
            0
        }
        None => 0,
    }
}

/// Rebuilds a book from its original file, after the importer changed, or to read a TXT in
/// another encoding or with another chapter rule (`txt`; none keeps how it was read).
pub fn reimport(books_dir: &Path, id: &str, txt: Option<&TxtOptions>) -> Result<Manifest> {
    let dir = books_dir.join(id);
    let manifest = load(&dir)?;
    let options = txt.cloned().unwrap_or_else(|| txt_options(&dir));
    let managed_path = dir.join(format!("original.{}", manifest.format.extension()));
    let managed_original = managed_path.is_file().then_some(managed_path);
    let local_source = if managed_original.is_none() { read_local_source(&dir) } else { None };
    let title = manifest.title.clone();
    build_into(books_dir, id, |tmp| {
        if let Some(orig) = &managed_original {
            let copy = tmp.join(format!("original.{}", manifest.format.extension()));
            fs::copy(orig, &copy)?;
        } else if let Some(local) = &local_source {
            write_local_source(tmp, local)?;
        }
        let built = match manifest.format {
            Format::Pdf => {
                if let Some(cover) = &manifest.cover {
                    fs::copy(dir.join(cover), tmp.join(cover))?;
                }
                let m = Manifest { version: FORMAT_VERSION, ..manifest.clone() };
                fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&m)?)?;
                Ok(m)
            }
            Format::Epub => {
                let source = match &managed_original {
                    Some(_) => tmp.join("original.epub"),
                    None => original_path(&dir, Format::Epub)?,
                };
                build_format(tmp, id, Format::Epub, BuildInput::Path(&source), &title, &options, None, None, Some(&dir), false)
            }
            Format::Mobi | Format::Txt | Format::Markdown => {
                let bytes = read_original_bytes(&dir, manifest.format)?;
                let md_path = (manifest.format == Format::Markdown).then(|| source_path(&dir, Format::Markdown).ok()).flatten();
                build_format(tmp, id, manifest.format, BuildInput::Bytes(&bytes), &title, &options, md_path.as_deref(), None, Some(&dir), false)
            }
            Format::Audio | Format::Podcast => Err(CoreError::bad_book("not a book file")),
        };
        preserve_own_cover(built, &dir, tmp, manifest.cover.as_deref().filter(|c| c.starts_with("cover-own-")))
    })
}

pub fn load(dir: &Path) -> Result<Manifest> {
    let text = match fs::read_to_string(dir.join("book.json")) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(CoreError::not_found("book")),
        Err(e) => return Err(e.into()),
    };
    let mut manifest: Manifest = serde_json::from_str(&text)?;
    if manifest.cover.as_deref().is_some_and(|c| !safe_cover_path(c)) {
        manifest.cover = None;
    }
    Ok(manifest)
}

/// Reusable reader across a book's chapters: opens `sections.pak` once, validates and caches
/// the index table, and reuses decompression buffers across `0..S`.
pub(crate) struct SectionReader {
    dir: PathBuf,
    allow_rebuild: bool,
    inner: SectionReaderInner,
}

enum SectionReaderInner {
    Pack(crate::sections::PackReader),
    Legacy(PathBuf),
}

impl SectionReader {
    /// Opens an existing section cache without waking up or rebuilding evicted books (used by
    /// library-wide background scans such as `word_counts`).
    pub(crate) fn open_cached(dir: &Path) -> Result<Option<Self>> {
        match crate::sections::PackReader::open(dir) {
            Ok(Some(pack)) => Ok(Some(Self {
                dir: dir.to_path_buf(),
                allow_rebuild: false,
                inner: SectionReaderInner::Pack(pack),
            })),
            Ok(None) => {
                let legacy = dir.join("s");
                Ok(legacy.is_dir().then(|| Self {
                    dir: dir.to_path_buf(),
                    allow_rebuild: false,
                    inner: SectionReaderInner::Legacy(legacy),
                }))
            }
            Err(CoreError::Invalid { .. }) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Opens a book's section cache, rebuilding transparently at most once if missing or corrupt.
    pub(crate) fn open(dir: &Path) -> Result<Self> {
        match crate::sections::PackReader::open(dir) {
            Ok(Some(pack)) => {
                return Ok(Self {
                    dir: dir.to_path_buf(),
                    allow_rebuild: true,
                    inner: SectionReaderInner::Pack(pack),
                });
            }
            Ok(None) => {
                let legacy = dir.join("s");
                if legacy.is_dir() {
                    return Ok(Self {
                        dir: dir.to_path_buf(),
                        allow_rebuild: false,
                        inner: SectionReaderInner::Legacy(legacy),
                    });
                }
                ensure_section_cache(dir, None, false)?;
            }
            Err(CoreError::Invalid { .. }) => {
                ensure_section_cache(dir, None, true)?;
            }
            Err(e) => return Err(e),
        }
        crate::sections::PackReader::open(dir)?
            .map(|pack| Self {
                dir: dir.to_path_buf(),
                allow_rebuild: false,
                inner: SectionReaderInner::Pack(pack),
            })
            .ok_or_else(|| CoreError::not_found("section"))
    }

    fn heal_and_reopen(&mut self, n: u32) -> Result<()> {
        self.allow_rebuild = false;
        ensure_section_cache(&self.dir, Some(n), true)?;
        let pack = crate::sections::PackReader::open(&self.dir)?
            .ok_or_else(|| CoreError::not_found("section"))?;
        self.inner = SectionReaderInner::Pack(pack);
        Ok(())
    }

    pub(crate) fn html(&mut self, n: u32) -> Result<String> {
        let res = match &mut self.inner {
            SectionReaderInner::Pack(p) => p.read_html(n),
            SectionReaderInner::Legacy(s) => {
                return fs::read_to_string(s.join(format!("{n}.html")))
                    .map_err(|_| CoreError::not_found("section"));
            }
        };
        match res {
            Err(CoreError::Invalid { .. }) if self.allow_rebuild => {
                self.heal_and_reopen(n)?;
                self.html(n)
            }
            other => other,
        }
    }

    pub(crate) fn sentences(&mut self, n: u32) -> Result<Vec<String>> {
        let res = match &mut self.inner {
            SectionReaderInner::Pack(p) => p.read_sentences(n),
            SectionReaderInner::Legacy(s) => {
                let text = fs::read_to_string(s.join(format!("{n}.json")))
                    .map_err(|_| CoreError::not_found("section"))?;
                return Ok(serde_json::from_str(&text)?);
            }
        };
        match res {
            Err(CoreError::Invalid { .. }) if self.allow_rebuild => {
                self.heal_and_reopen(n)?;
                self.sentences(n)
            }
            other => other,
        }
    }
}

pub fn section_html(dir: &Path, n: u32) -> Result<String> {
    match crate::sections::read_html(dir, n) {
        Ok(Some(html)) => return Ok(html),
        Ok(None) => {
            if dir.join("s").is_dir() {
                return fs::read_to_string(dir.join("s").join(format!("{n}.html")))
                    .map_err(|_| CoreError::not_found("section"));
            }
            ensure_section_cache(dir, Some(n), false)?;
        }
        Err(CoreError::Invalid { .. }) => {
            ensure_section_cache(dir, Some(n), true)?;
        }
        Err(e) => return Err(e),
    }
    crate::sections::read_html(dir, n)?.ok_or_else(|| CoreError::not_found("section"))
}

pub fn sentences(dir: &Path, n: u32) -> Result<Vec<String>> {
    match crate::sections::read_sentences(dir, n) {
        Ok(Some(list)) => return Ok(list),
        Ok(None) => {
            if dir.join("s").is_dir() {
                let text = fs::read_to_string(dir.join("s").join(format!("{n}.json")))
                    .map_err(|_| CoreError::not_found("section"))?;
                return Ok(serde_json::from_str(&text)?);
            }
            ensure_section_cache(dir, Some(n), false)?;
        }
        Err(CoreError::Invalid { .. }) => {
            ensure_section_cache(dir, Some(n), true)?;
        }
        Err(e) => return Err(e),
    }
    crate::sections::read_sentences(dir, n)?.ok_or_else(|| CoreError::not_found("section"))
}

/// Reads both normalized HTML and sentence list in one decompression (used by 文字版 polish).
pub(crate) fn read_section(dir: &Path, n: u32) -> Result<(String, Vec<String>)> {
    match crate::sections::read_section(dir, n) {
        Ok(Some(pair)) => return Ok(pair),
        Ok(None) => {
            if dir.join("s").is_dir() {
                let html = fs::read_to_string(dir.join("s").join(format!("{n}.html")))
                    .map_err(|_| CoreError::not_found("section"))?;
                let json = fs::read_to_string(dir.join("s").join(format!("{n}.json")))
                    .map_err(|_| CoreError::not_found("section"))?;
                return Ok((html, serde_json::from_str(&json)?));
            }
            ensure_section_cache(dir, Some(n), false)?;
        }
        Err(CoreError::Invalid { .. }) => {
            ensure_section_cache(dir, Some(n), true)?;
        }
        Err(e) => return Err(e),
    }
    crate::sections::read_section(dir, n)?.ok_or_else(|| CoreError::not_found("section"))
}

/// Replaces section `n`'s normalized HTML and sentence array in place (used by 文字版 polish).
pub(crate) fn update_section(dir: &Path, n: u32, html: &str, sentences: &[String]) -> Result<()> {
    if !crate::sections::has_cache(dir) {
        ensure_section_cache(dir, Some(n), false)?;
    }
    crate::sections::update_section(dir, n, html, sentences)
}

/// Rebuilds `sections.pak` transparently when a cold book's section cache was evicted or corrupted.
/// Does not copy `original.*` or modify `book.json` / `cover.*` / `r/` / `layout.json`.
fn ensure_section_cache(dir: &Path, requested_section: Option<u32>, force_corrupt_heal: bool) -> Result<()> {
    let lock = crate::sections::dir_lock(dir);
    let _guard = lock.lock().unwrap_or_else(|e| e.into_inner());
    let manifest = load(dir)?;
    if !matches!(manifest.format, Format::Epub | Format::Mobi | Format::Txt | Format::Markdown) {
        return Err(CoreError::not_found("section"));
    }
    if let Some(n) = requested_section
        && n as usize >= manifest.sections.len()
    {
        return Err(CoreError::not_found("section"));
    }
    if !force_corrupt_heal && crate::sections::has_cache(dir) {
        return Ok(());
    }
    if force_corrupt_heal {
        let already_healthy = match requested_section {
            Some(n) => crate::sections::read_section(dir, n).is_ok_and(|p| p.is_some()),
            None => crate::sections::PackReader::open(dir).is_ok_and(|p| p.is_some()),
        };
        if already_healthy {
            return Ok(());
        }
    }
    let books_dir = dir.parent().ok_or_else(|| CoreError::not_found("book"))?;
    if manifest.version != FORMAT_VERSION {
        let _ = reimport(books_dir, &manifest.id, None)?;
        return Ok(());
    }
    rebuild_section_cache_in_place(books_dir, dir, &manifest)
}

fn rebuild_section_cache_in_place(books_dir: &Path, dir: &Path, manifest: &Manifest) -> Result<()> {
    let id = &manifest.id;
    let options = txt_options(dir);
    let tmp = books_dir.join(format!(".rebuild-{id}-{:016x}", crate::sections::unique_nonce()));
    let _tmp_guard = TempDirGuard(tmp.clone());
    fs::create_dir_all(&tmp)?;

    let title = manifest.title.clone();
    let (rebuilt, epub_source, mobi_bytes) = match manifest.format {
        Format::Epub => {
            let source = original_path(dir, Format::Epub)?;
            if !verify_disk_source_intact(Format::Epub, &source, id, true) {
                return Err(not_found_source_error());
            }
            let built = build_format(&tmp, id, Format::Epub, BuildInput::Path(&source), &title, &options, None, None, Some(dir), true)?;
            (built, Some(source), None)
        }
        Format::Mobi | Format::Txt | Format::Markdown => {
            if crate::pdf_reflow::is_reflow_dir(dir) {
                return Err(CoreError::not_found("section"));
            }
            let bytes = read_original_bytes(dir, manifest.format)?;
            if book_id_for(manifest.format, &bytes) != *id {
                return Err(not_found_source_error());
            }
            let md_path = (manifest.format == Format::Markdown).then(|| source_path(dir, Format::Markdown).ok()).flatten();
            let built = build_format(&tmp, id, manifest.format, BuildInput::Bytes(&bytes), &title, &options, md_path.as_deref(), None, Some(dir), true)?;
            let keep_mobi = (manifest.format == Format::Mobi).then_some(bytes);
            (built, None, keep_mobi)
        }
        Format::Pdf | Format::Audio | Format::Podcast => return Err(CoreError::not_found("section")),
    };

    let built_pack = tmp.join(crate::sections::PACK_FILE);
    if !built_pack.is_file() {
        return Err(CoreError::not_found("section"));
    }

    let coords_match = rebuilt.sections.len() == manifest.sections.len()
        && rebuilt
            .sections
            .iter()
            .zip(&manifest.sections)
            .all(|(a, b)| a.sentences == b.sentences && a.speech_skip == b.speech_skip && a.styles == b.styles);

    if coords_match {
        let _swap = SWAP_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        if !dir.is_dir() {
            return Err(CoreError::not_found("book"));
        }
        fs::rename(&built_pack, dir.join(crate::sections::PACK_FILE))?;
        return Ok(());
    }

    // Source bytes matched `manifest.id` (not an external TOCTOU edit), so any section/sentence
    // divergence comes from normalizer or parser improvements since `book.json` was written.
    // Re-verify EPUB on disk to close any parse-time TOCTOU window, extract any updated override
    // resources into `tmp/r`, and update `sections.pak` + `book.json` together while preserving
    // `original.*`, `.local-source`, `cover.*`, `drama/`, and `layout.json`.
    if let Some(source) = epub_source {
        if !verify_disk_source_intact(Format::Epub, &source, id, true) {
            return Err(not_found_source_error());
        }
        epub::read(&source)?.extract_override_resources(&tmp.join("r"))?;
    } else if let Some(bytes) = mobi_bytes {
        let converted = tmp.join("converted-resources.epub");
        fs::write(&converted, crate::mobi::to_epub(&bytes)?)?;
        let res = epub::read(&converted).and_then(|mut b| b.extract_mobi_resources(&tmp.join("r")));
        let _ = fs::remove_file(&converted);
        res?;
    }

    let mut updated_manifest = rebuilt;
    if manifest.cover.is_some() {
        updated_manifest.cover = manifest.cover.clone();
    }
    let manifest_bytes = serde_json::to_vec_pretty(&updated_manifest)?;
    let tmp_manifest = dir.join(format!(".book.json-{:016x}", crate::sections::unique_nonce()));
    {
        let mut f = fs::File::create(&tmp_manifest)?;
        f.write_all(&manifest_bytes)?;
        f.sync_all()?;
    }

    let swap_res: Result<()> = (|| {
        let _swap = SWAP_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        if !dir.is_dir() {
            return Err(CoreError::not_found("book"));
        }
        let tmp_r = tmp.join("r");
        if tmp_r.is_dir() {
            merge_dir_files(&tmp_r, &dir.join("r"))?;
        }
        fs::rename(&built_pack, dir.join(crate::sections::PACK_FILE))?;
        fs::rename(&tmp_manifest, dir.join("book.json"))?;
        MANIFEST_EPOCH.fetch_add(1, Ordering::Release);
        Ok(())
    })();
    if swap_res.is_err() {
        let _ = fs::remove_file(&tmp_manifest);
    }
    swap_res
}

fn merge_dir_files(src: &Path, dst: &Path) -> Result<()> {
    fs::create_dir_all(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let from = entry.path();
        let to = dst.join(entry.file_name());
        let ty = entry.file_type()?;
        if ty.is_dir() {
            merge_dir_files(&from, &to)?;
        } else if ty.is_file() {
            if fs::rename(&from, &to).is_err() {
                fs::copy(&from, &to)?;
            }
        }
    }
    Ok(())
}

/// Returns whether a book's section cache (`sections.pak` / legacy `s/`) can be safely evicted and
/// deterministically rebuilt later from its intact source file.
/// Pass `verify_hash = false` for fast metadata stats display, and `verify_hash = true` before
/// actual deletion so modified linked files or ZIP entries are never evicted.
pub(crate) fn can_evict_section_cache(
    dir: &Path,
    format: Format,
    id: &str,
    is_text_version: bool,
    verify_hash: bool,
) -> bool {
    if is_text_version || !matches!(format, Format::Epub | Format::Mobi | Format::Txt | Format::Markdown) {
        return false;
    }
    let managed = dir.join(format!("original.{}", format.extension()));
    if let Ok(meta) = fs::metadata(&managed)
        && meta.is_file()
        && meta.len() > 0
    {
        return true;
    }
    let books_dir = dir.parent().unwrap_or(dir);
    match read_local_source(dir) {
        Some(LocalSource::LegacyPath(p)) => {
            p.is_absolute() && verify_disk_source_intact(format, &p, id, verify_hash)
        }
        Some(LocalSource::Structured(StructuredSource::File { path, relative })) => {
            resolve_disk_path(books_dir, &path, relative.as_deref())
                .is_some_and(|p| verify_disk_source_intact(format, &p, id, verify_hash))
        }
        Some(LocalSource::Structured(StructuredSource::ZipEntry {
            archive,
            relative_archive,
            entry,
            entry_index,
        })) => resolve_disk_path(books_dir, &archive, relative_archive.as_deref())
            .is_some_and(|a| verify_zip_source_intact(format, &a, &entry, entry_index, id, verify_hash)),
        // Platform-managed external URIs (e.g. Android SAF) cannot be verified for permission or
        // offline reachability from Rust core, so never evict their section cache.
        Some(LocalSource::Structured(StructuredSource::External { .. })) | None => false,
    }
}

fn verify_disk_source_intact(format: Format, path: &Path, expected_id: &str, verify_hash: bool) -> bool {
    let Ok(meta) = fs::metadata(path) else { return false };
    if !meta.is_file() || meta.len() == 0 {
        return false;
    }
    if !verify_hash {
        return true;
    }
    let Ok(file) = fs::File::open(path) else { return false };
    let mut reader = std::io::BufReader::new(file);
    hash_file_ids(format, &mut reader).is_ok_and(|(id, _)| id == expected_id)
}

fn verify_zip_source_intact(
    format: Format,
    archive: &Path,
    entry: &str,
    entry_index: Option<usize>,
    expected_id: &str,
    verify_hash: bool,
) -> bool {
    if !verify_hash {
        return crate::book_archive::entry_uncompressed_size(archive, entry, entry_index)
            .is_some_and(|size| size > 0);
    }
    let prefix = (format == Format::Markdown).then_some(MARKDOWN_ID_PREFIX);
    crate::book_archive::hash_entry(archive, entry, entry_index, prefix)
        .is_some_and(|id| id == expected_id)
}

/// The file for a resource URL path (`OEBPS/images/a.jpg`, already percent-decoded), if it
/// stays inside the book's `r/` folder.
pub fn resource_path(dir: &Path, path: &str) -> Option<PathBuf> {
    let mut out = dir.join("r");
    for segment in path.split('/') {
        if segment.is_empty() || segment == "." || segment == ".." || segment.contains(['\\', '\0', ':']) {
            return None;
        }
        out.push(segment);
    }
    out.is_file().then_some(out)
}

/// Reads a resource directly from `original.epub` or `original.mobi` when it is not extracted in `r/`.
pub(crate) fn read_archive_resource_bytes(dir: &Path, format: Format, path: &str) -> Option<Vec<u8>> {
    match format {
        Format::Epub => {
            let orig = original_path(dir, Format::Epub).ok()?;
            epub::read_cached_resource(&orig, path)
        }
        Format::Mobi => {
            let num = crate::mobi::parse_image_resource_num(path)?;
            let orig = original_path(dir, Format::Mobi).ok()?;
            crate::mobi::read_image_record(&orig, num)
        }
        _ => None,
    }
}

/// Reads a resource from `r/` first, falling back to `original.epub` / `original.mobi`.
pub(crate) fn read_resource_bytes(dir: &Path, format: Format, path: &str) -> Option<Vec<u8>> {
    if let Some(file) = resource_path(dir, path)
        && let Ok(bytes) = fs::read(file)
    {
        return Some(bytes);
    }
    read_archive_resource_bytes(dir, format, path)
}

/// Sweeps crashed `.import-*` / `.old-*` / `.rebuild-*` staging folders left behind by interrupted builds.
pub(crate) fn cleanup_and_prune_library(books_dir: &Path) {
    let Ok(entries) = fs::read_dir(books_dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = entry.file_name().to_str().map(str::to_string) else { continue };
        if name.starts_with(".import-") || name.starts_with(".old-") || name.starts_with(".rebuild-") {
            let _ = fs::remove_dir_all(&path);
        } else if path.is_dir() {
            crate::sections::sweep_temp_files(&path);
            if let Ok(sub) = fs::read_dir(&path) {
                for item in sub.flatten() {
                    if let Some(n) = item.file_name().to_str()
                        && n.starts_with(".book.json-")
                    {
                        let _ = fs::remove_file(item.path());
                    }
                }
            }
        }
    }
}

fn is_markdown_extension(path: &Path) -> bool {
    let Some(ext) = path.extension().and_then(|e| e.to_str()) else { return false };
    matches!(ext.to_ascii_lowercase().as_str(), "md" | "markdown")
}

fn is_book_extension(path: &Path) -> bool {
    let Some(ext) = path.extension().and_then(|e| e.to_str()) else { return false };
    matches!(
        ext.to_ascii_lowercase().as_str(),
        "epub" | "mobi" | "azw" | "azw3" | "azw4" | "pdf" | "txt" | "text" | "md" | "markdown"
    )
}

fn detect_source(path: &Path, bytes: &[u8]) -> Result<Format> {
    match detect(bytes) {
        Ok(Format::Txt) if path.extension().is_some_and(|ext| ext.eq_ignore_ascii_case("epub")) => {
            Err(CoreError::bad_book("unreadable"))
        }
        Ok(Format::Txt) if is_markdown_extension(path) => Ok(Format::Markdown),
        Err(CoreError::Unsupported) if is_book_extension(path) => Err(CoreError::bad_book("unreadable")),
        result => result,
    }
}

fn detect(bytes: &[u8]) -> Result<Format> {
    let head = &bytes[..bytes.len().min(8192)];
    if bytes.starts_with(b"PK\x03\x04") {
        return Ok(Format::Epub);
    }
    if encoding_rs::Encoding::for_bom(bytes).is_some() {
        return Ok(Format::Txt);
    }
    // Readers allow a little junk before the header.
    let preamble = &head[..head.len().min(1024)];
    if preamble.windows(5).any(|w| w == b"%PDF-") {
        return Ok(Format::Pdf);
    }
    if crate::mobi::is_mobi(bytes) {
        return Ok(Format::Mobi);
    }
    if preamble.windows(4).any(|w| w == b"PK\x03\x04") {
        return Ok(Format::Epub);
    }
    // Other binary formats; text files don't contain NUL.
    if bytes.is_empty() || head.contains(&0) {
        return Err(CoreError::Unsupported);
    }
    Ok(Format::Txt)
}

/// A PDF is kept as it is. How many pages it has, its title and its cover come from the app,
/// which reads PDFs with the system's own viewer (`set_pdf_info`); until then it is one empty
/// section named after the file.
fn build_pdf(tmp: &Path, id: &str, fallback_title: &str) -> Result<Manifest> {
    let manifest = Manifest {
        version: FORMAT_VERSION,
        id: id.to_string(),
        format: Format::Pdf,
        title: fallback_title.to_string(),
        authors: Vec::new(),
        language: "und".into(),
        isbn: None,
        cover: None,
        start: 0,
        sections: vec![pdf_section(0)],
        toc: Vec::new(),
        units: 0,
        read_minutes: 0,
        listen_minutes: 0,
        vertical: Some(false),
    };
    fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&manifest)?)?;
    Ok(manifest)
}

pub(crate) fn pdf_section(pages: u32) -> SectionInfo {
    SectionInfo {
        title: None,
        lang: None,
        styles: Vec::new(),
        body_class: None,
        linear: true,
        kind: Kind::Image,
        continued: false,
        sentences: 0,
        units: pages,
        pages,
        ms: 0,
        speech_skip: Vec::new(),
    }
}

/// Builds a book folder in a temporary folder next to its final place, then swaps it in.
pub(crate) fn build_into(books_dir: &Path, id: &str, build: impl FnOnce(&Path) -> Result<Manifest>) -> Result<Manifest> {
    let nonce = format!("{:016x}", crate::sections::unique_nonce());
    let tmp = books_dir.join(format!(".import-{id}-{nonce}"));
    fs::create_dir_all(&tmp)?;
    let manifest = match build(&tmp) {
        Ok(m) => m,
        Err(e) => {
            let _ = fs::remove_dir_all(&tmp);
            return Err(e);
        }
    };
    let dir = books_dir.join(id);
    let old = books_dir.join(format!(".old-{id}-{nonce}"));
    let had_old = {
        let _guard = SWAP_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        // Release any cached EPUB file handle under `dir` so Windows `rename(&dir, &old)` never hits EACCES.
        crate::epub::evict_cached_under(&dir);
        let existed = dir.exists();
        if existed {
            fs::rename(&dir, &old)?;
        }
        if let Err(e) = fs::rename(&tmp, &dir) {
            if existed {
                let _ = fs::rename(&old, &dir);
            }
            let _ = fs::remove_dir_all(&tmp);
            return Err(e.into());
        }
        MANIFEST_EPOCH.fetch_add(1, Ordering::Release);
        existed
    };
    if had_old {
        let _ = fs::remove_dir_all(&old);
    }
    Ok(manifest)
}

/// A section ready to be written: its normalized content and what the manifest says about it.
pub(crate) struct Built {
    pub(crate) info: SectionInfo,
    pub(crate) normalized: Normalized,
    pub(crate) stats: Stats,
    pub(crate) spoken_stats: Stats,
}

fn sniff_image_ext(bytes: &[u8]) -> Option<String> {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("jpg".into())
    } else if bytes.starts_with(&[0x89, b'P', b'N', b'G']) {
        Some("png".into())
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        Some("webp".into())
    } else if bytes.starts_with(b"GIF8") {
        Some("gif".into())
    } else if bytes.starts_with(b"BM") {
        Some("bmp".into())
    } else if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && (&bytes[8..12] == b"avif" || &bytes[8..12] == b"avis") {
        Some("avif".into())
    } else {
        None
    }
}

fn build_epub(
    tmp: &Path,
    id: &str,
    original: &Path,
    fallback_title: &str,
    format: Format,
    sections_only: bool,
) -> Result<Manifest> {
    let mut book = epub::read(original)?;
    let cover = if sections_only {
        None
    } else {
        match format {
            Format::Mobi => book.extract_mobi_resources(&tmp.join("r"))?,
            _ => book.extract_override_resources(&tmp.join("r"))?,
        }
        match (book.cover.clone(), book.cover_bytes()) {
            (Some(path), Some(bytes)) => {
                let ext = sniff_image_ext(&bytes)
                    .or_else(|| Path::new(&path).extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()))
                    .unwrap_or_else(|| "jpg".into());
                let name = format!("cover.{ext}");
                fs::write(tmp.join(&name), bytes)?;
                Some(name)
            }
            _ => None,
        }
    };
    let sections = std::mem::take(&mut book.sections);
    let build_one = |s: epub::Section| -> Built {
        let sample = s.body.text_content();
        let refined = s.lang.as_deref().map(|l| {
            if sample.chars().any(text::is_speakable) {
                text::refine_language(Some(l), &sample)
            } else {
                book.language.clone()
            }
        });
        let lang = refined.as_deref().unwrap_or(&book.language).to_string();
        let resource = |src: &str| book.resource_url(src);
        let link = |href: &str| book.link(href);
        let ctx = Context { lang: &lang, resource: &resource, link: &link };
        let normalized = normalize::normalize(s.body, &ctx);
        let stats = normalized.stats;
        let spoken_stats = normalized.spoken_stats;
        Built {
            info: SectionInfo {
                title: s.title,
                lang: own_lang(refined.as_deref(), &book.language),
                styles: s.styles,
                body_class: s.body_class,
                linear: s.linear,
                kind: s.kind,
                continued: s.continued,
                sentences: normalized.sentences.len() as u32,
                units: stats.units(),
                pages: 0,
                ms: 0,
                speech_skip: Vec::new(),
            },
            normalized,
            stats,
            spoken_stats,
        }
    };
    let workers = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1).min(4);
    let built: Vec<Built> = if workers > 1 && sections.len() >= 8 {
        let chunk_size = sections.len().div_ceil(workers);
        let mut iter = sections.into_iter();
        let mut chunks: Vec<Vec<epub::Section>> = Vec::with_capacity(workers);
        loop {
            let chunk: Vec<epub::Section> = iter.by_ref().take(chunk_size).collect();
            if chunk.is_empty() {
                break;
            }
            chunks.push(chunk);
        }
        std::thread::scope(|scope| {
            let handles: Vec<_> = chunks
                .into_iter()
                .map(|chunk| scope.spawn(|| chunk.into_iter().map(build_one).collect::<Vec<_>>()))
                .collect();
            let mut all = Vec::new();
            for handle in handles {
                all.extend(handle.join().unwrap_or_default());
            }
            all
        })
    } else {
        sections.into_iter().map(build_one).collect()
    };
    let title = book.title.clone().filter(|t| !t.is_empty()).unwrap_or_else(|| fallback_title.to_string());
    finish_inner(
        tmp,
        id,
        format,
        title,
        book.authors.clone(),
        book.language.clone(),
        book.isbn.clone(),
        cover,
        book.start,
        built,
        book.toc.clone(),
        Some(book.vertical),
        !sections_only,
    )
}

/// A Kindle book, read as the EPUB it turns into; the EPUB isn't kept.
fn build_mobi(tmp: &Path, id: &str, bytes: &[u8], fallback_title: &str, sections_only: bool) -> Result<Manifest> {
    let converted = tmp.join("converted.epub");
    fs::write(&converted, crate::mobi::to_epub(bytes)?)?;
    let built = build_epub(tmp, id, &converted, fallback_title, Format::Mobi, sections_only);
    fs::remove_file(&converted)?;
    built
}

fn build_txt(
    tmp: &Path,
    id: &str,
    bytes: &[u8],
    fallback_title: &str,
    options: &TxtOptions,
    sections_only: bool,
) -> Result<Manifest> {
    let encoding = match &options.encoding {
        Some(name) => Some(txt::encoding_for(name).ok_or_else(|| CoreError::Invalid { detail: format!("{}{name}", crate::i18n::tr("不支持的编码：", "Unknown encoding: ")) })?),
        None => None,
    };
    let headings = txt::Headings::rule(options.rule.as_deref()).map_err(|_| CoreError::Invalid { detail: crate::i18n::tr("目录规则格式有误", "The chapter rule isn't valid") })?;
    let analysis = txt::analyze(bytes, encoding, &headings);
    if !sections_only && *options != TxtOptions::default() {
        fs::write(tmp.join("layout.json"), serde_json::to_string_pretty(options)?)?;
    }
    let text = analysis.decoded.text;
    let structured = analysis.book;
    let sample: String = text.chars().take(100_000).collect();
    let language = text::refine_language(Some(structured.language), &sample);
    let no_resource = |_: &str| None;
    let no_link = |_: &str| Link::Dead;
    let ctx = Context { lang: &language, resource: &no_resource, link: &no_link };
    let mut built = Vec::new();
    let mut toc = Vec::new();
    // Project Gutenberg's licence header is a chapter of its own; reading starts after it.
    let mut start = 0;
    for (i, ch) in structured.chapters.iter().enumerate() {
        if ch.paragraphs.iter().any(|p| p.starts_with("*** START OF")) && i < 3 {
            start = i + 1;
        }
        if let (Some(t), false) = (&ch.title, ch.continued) {
            toc.push(TocEntry { title: t.clone(), depth: 0, section: i as u32, anchor: None, sentence: None });
        }
        let normalized = normalize::normalize(txt::chapter_body(ch), &ctx);
        let stats = normalized.stats;
        let spoken_stats = normalized.spoken_stats;
        built.push(Built {
            info: SectionInfo {
                title: ch.title.clone(),
                lang: None,
                styles: Vec::new(),
                body_class: None,
                linear: true,
                kind: Kind::Text,
                continued: ch.continued,
                sentences: normalized.sentences.len() as u32,
                units: stats.units(),
                pages: 0,
                ms: 0,
                speech_skip: Vec::new(),
            },
            normalized,
            stats,
            spoken_stats,
        });
    }
    if built.is_empty() {
        return Err(CoreError::Empty);
    }
    let start = start.min(built.len() - 1) as u32;
    let parsed_fallback = txt::parse_title_author(fallback_title);
    let structured_title = structured.title.clone().filter(|t| !t.is_empty());
    let title = if structured.title_explicit {
        structured_title
    } else {
        parsed_fallback.as_ref().map(|(t, _)| t.clone()).or(structured_title)
    }
    .unwrap_or_else(|| txt::strip_book_marks(fallback_title).to_string());
    let authors = structured
        .author
        .clone()
        .or_else(|| parsed_fallback.and_then(|(_, a)| a))
        .into_iter()
        .collect();
    finish_inner(tmp, id, Format::Txt, title, authors, language, None, None, start, built, toc, Some(false), !sections_only)
}

/// Adds the reading-time line to chapter openings, writes the sections and the manifest.
#[allow(clippy::too_many_arguments)]
pub(crate) fn finish(
    tmp: &Path,
    id: &str,
    format: Format,
    title: String,
    authors: Vec<String>,
    language: String,
    isbn: Option<String>,
    cover: Option<String>,
    start: u32,
    built: Vec<Built>,
    toc: Vec<TocEntry>,
) -> Result<Manifest> {
    finish_inner(tmp, id, format, title, authors, language, isbn, cover, start, built, toc, Some(false), true)
}

#[allow(clippy::too_many_arguments)]
fn finish_inner(
    tmp: &Path,
    id: &str,
    format: Format,
    title: String,
    authors: Vec<String>,
    language: String,
    isbn: Option<String>,
    cover: Option<String>,
    start: u32,
    mut built: Vec<Built>,
    toc: Vec<TocEntry>,
    vertical: Option<bool>,
    write_manifest: bool,
) -> Result<Manifest> {
    let mut chapter_starts: HashSet<u32> = toc.iter().filter(|e| e.anchor.is_none()).map(|e| e.section).collect();
    if format == Format::Markdown && !built.is_empty() {
        chapter_starts.insert(0);
    }
    for i in 0..built.len() {
        if !chapter_starts.contains(&(i as u32)) || built[i].info.kind != Kind::Text || built[i].info.continued {
            continue;
        }
        // A chapter cut into parts is timed as a whole.
        let mut stats = built[i].stats;
        let mut spoken_stats = built[i].spoken_stats;
        for next in built[i + 1..].iter().take_while(|b| b.info.continued) {
            stats.add(next.stats);
            spoken_stats.add(next.spoken_stats);
        }
        if stats.units() > 0 {
            let (read_label, listen_label) = meta_parts(&stats, &spoken_stats);
            normalize::insert_meta(&mut built[i].normalized.content, &read_label, listen_label.as_deref());
        }
    }

    let mut total = Stats::default();
    let mut total_spoken = Stats::default();
    let mut sections = Vec::with_capacity(built.len());
    let mut pack = crate::sections::PackBuilder::with_capacity(built.len());
    for b in built {
        if b.info.linear && b.info.kind == Kind::Text {
            total.add(b.stats);
            total_spoken.add(b.spoken_stats);
        }
        let html = dom::to_html(&b.normalized.content);
        pack.push(&html, &b.normalized.sentences)?;
        sections.push(b.info);
    }
    pack.write_to(tmp)?;
    let manifest = Manifest {
        version: FORMAT_VERSION,
        id: id.to_string(),
        format,
        title,
        authors,
        language,
        isbn,
        cover,
        start,
        sections,
        toc,
        units: total.units(),
        read_minutes: total.read_minutes(),
        listen_minutes: total_spoken.listen_minutes(),
        vertical,
    };
    if write_manifest {
        fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&manifest)?)?;
    }
    Ok(manifest)
}

/// "读 8 分钟 · 听 12 分钟"
pub fn meta_line(stats: &Stats) -> String {
    let (read, listen) = meta_parts(stats, stats);
    match listen {
        Some(l) => format!("{read} · {l}"),
        None => read,
    }
}

fn meta_parts(read_stats: &Stats, spoken_stats: &Stats) -> (String, Option<String>) {
    let read = read_stats.read_minutes();
    let listen = spoken_stats.listen_minutes();
    if crate::i18n::english() {
        (format!("Read {read} min"), (listen > 0).then(|| format!("Listen {listen} min")))
    } else if crate::i18n::traditional() {
        (format!("讀 {read} 分鐘"), (listen > 0).then(|| format!("聽 {listen} 分鐘")))
    } else {
        (format!("读 {read} 分钟"), (listen > 0).then(|| format!("听 {listen} 分钟")))
    }
}

/// A section's language, unless it's just a variant of the book's: the book's language was
/// checked against the text, so it wins over a publisher's "zh" or "zh-CN" on each file.
fn own_lang(section: Option<&str>, book: &str) -> Option<String> {
    let section = section?;
    let primary = |l: &str| l.split('-').next().unwrap_or("").to_ascii_lowercase();
    (primary(section) != primary(book)).then(|| section.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> PathBuf {
        PathBuf::from(format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR")))
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("yuyue-book-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn imports_an_epub() {
        let books = temp_dir("epub");
        let m = import(&books, &fixture("edge-cases.epub")).unwrap();
        let dir = books.join(&m.id);
        assert_eq!(m.id.len(), 32);
        assert_eq!(m.format, Format::Epub);
        assert_eq!(m.title, "边界情况");
        assert_eq!(m.sections.len(), 2);
        assert_eq!(m.section_lang(0), "zh-CN");
        assert_eq!(m.section_lang(1), "en");
        assert!(dir.join("original.epub").is_file());
        assert!(resource_path(&dir, "OEBPS/images/dot.png").is_none());
        assert!(read_resource_bytes(&dir, m.format, "OEBPS/images/dot.png").is_some_and(|b| b.starts_with(b"\x89PNG")));
        assert!(resource_path(&dir, "../book.json").is_none());

        let html = section_html(&dir, 0).unwrap();
        assert!(html.contains(r#"<div class="yy-meta"><span class="yy-rd">读 1 分钟</span><span>·</span><span class="yy-ls">听 1 分钟</span></div>"#), "{html}");
        assert!(html.contains(r#"class="pz-r""#), "{html}");
        assert!(html.contains(r#"src="../r/OEBPS/images/dot.png""#), "{html}");
        assert!(html.contains(r##"data-yy-target="1#part2""##), "{html}");
        assert!(html.contains("yy-noteref"), "{html}");
        let sentences = sentences(&dir, 0).unwrap();
        assert_eq!(sentences.len() as u32, m.sections[0].sentences);
        assert!(sentences[0].starts_with("第一章"));

        // The same file again is the same book, without another import.
        let again = import(&books, &fixture("edge-cases.epub")).unwrap();
        assert_eq!(again, m);
        let leftovers: Vec<_> = fs::read_dir(&books).unwrap().filter_map(|e| e.ok()).map(|e| e.file_name()).collect();
        assert_eq!(leftovers.len(), 1, "{leftovers:?}");
        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn imports_a_text_file() {
        let books = temp_dir("txt");
        let m = import(&books, &fixture("beiying.txt")).unwrap();
        assert_eq!(m.format, Format::Txt);
        assert_eq!(m.title, "背影");
        assert_eq!(m.authors, vec!["朱自清"]);
        let gbk = import(&books, &fixture("beiying-gbk.txt")).unwrap();
        assert_ne!(gbk.id, m.id);
        assert_eq!((gbk.title.as_str(), gbk.language.as_str()), ("背影", "zh-Hans"));
        assert_eq!(m.language, "zh-Hans");
        assert_eq!(m.toc.len(), 1);
        assert!(m.read_minutes >= 1);
        let html = section_html(&books.join(&m.id), 0).unwrap();
        assert!(html.starts_with(r#"<h2 class="yy-title"><span class="s" data-s="0">背影</span></h2><div class="yy-meta">"#), "{html}");
        let again = reimport(&books, &m.id, None).unwrap();
        assert_eq!(again, m);
        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn imports_markdown_with_domain_separated_id_and_semantics() {
        let books = temp_dir("markdown");
        let file = books.join("札记.MD");
        let source = "# 札记\n\n读到 **这里**，记下一句。\n";
        fs::write(&file, source).unwrap();
        let book = import(&books, &file).unwrap();
        assert_eq!(book.format, Format::Markdown);
        assert_eq!(book.title, "札记");
        assert!(book.authors.is_empty());
        assert_eq!(book.id, markdown_book_id(source.as_bytes()));
        assert_ne!(book.id, book_id(source.as_bytes()));
        let dir = books.join(&book.id);
        assert!(dir.join("original.md").is_file());
        assert_eq!(fs::read_to_string(original_path(&dir, book.format).unwrap()).unwrap(), source);
        let html = section_html(&dir, 0).unwrap();
        assert!(html.contains("<strong>"), "{html}");
        assert!(!html.contains("**这里**"), "{html}");
        assert_eq!(reimport(&books, &book.id, None).unwrap(), book);
        fs::remove_dir_all(books).unwrap();
    }

    #[test]
    fn keeps_reading_legacy_txt_cached_markdown_without_speech_skip_field() {
        // Legacy book.json created before Markdown support: stored as format="txt", original.txt,
        // with no `speech_skip` or `sentence` fields in JSON.
        let books = temp_dir("legacy-md-txt");
        let source = "# 札记\n\n读到 **这里**，记下一句。\n";
        let legacy_id = book_id(source.as_bytes());
        let dir = books.join(&legacy_id);
        fs::create_dir_all(dir.join("s")).unwrap();
        fs::write(dir.join("original.txt"), source).unwrap();
        fs::write(
            dir.join("s/0.html"),
            r#"<p><span class="s" data-s="0"># 札记</span></p><p><span class="s" data-s="1">读到 **这里**，记下一句。</span></p>"#,
        )
        .unwrap();
        fs::write(dir.join("s/0.json"), r##"["# 札记","读到 **这里**，记下一句。"]"##).unwrap();
        fs::write(
            dir.join("book.json"),
            format!(
                r#"{{
  "version": {FORMAT_VERSION},
  "id": "{legacy_id}",
  "format": "txt",
  "title": "札记",
  "authors": [],
  "language": "zh-Hans",
  "cover": null,
  "start": 0,
  "sections": [{{
    "title": "札记",
    "linear": true,
    "kind": "text",
    "sentences": 2,
    "units": 12
  }}],
  "toc": [{{ "title": "札记", "depth": 0, "section": 0 }}],
  "units": 12,
  "read_minutes": 1,
  "listen_minutes": 1
}}"#
            ),
        )
        .unwrap();

        let loaded = load(&dir).unwrap();
        assert_eq!(loaded.format, Format::Txt);
        assert!(loaded.sections[0].speech_skip.is_empty());
        assert_eq!(loaded.toc[0].sentence, None);
        assert_eq!(sentences(&dir, 0).unwrap(), vec!["# 札记", "读到 **这里**，记下一句。"]);

        // Importing the same bytes as `.md` creates a separate Markdown entry without altering legacy TXT.
        let md_file = books.join("札记.md");
        fs::write(&md_file, source).unwrap();
        let md_book = import(&books, &md_file).unwrap();
        assert_eq!(md_book.format, Format::Markdown);
        assert_ne!(md_book.id, legacy_id);
        assert_eq!(load(&dir).unwrap().format, Format::Txt);
        fs::remove_dir_all(books).unwrap();
    }

    #[test]
    fn rejects_other_files() {
        let books = temp_dir("bad");
        let bin = books.join("a.bin");
        fs::write(&bin, b"\x7fELF\x02\x01\x01\x00\x00").unwrap();
        assert!(matches!(import(&books, &bin), Err(CoreError::Unsupported)));
        let zip = books.join("a.epub");
        fs::write(&zip, b"PK\x03\x04garbage").unwrap();
        assert!(matches!(import(&books, &zip), Err(CoreError::BadBook { .. })));
        let names: Vec<_> = fs::read_dir(&books).unwrap().filter_map(|e| e.ok()).map(|e| e.file_name()).collect();
        assert_eq!(names.len(), 2, "no temporary folders left: {names:?}");
        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn empty_and_broken_say_what_is_wrong() {
        let books = temp_dir("empty-broken");
        let empty = books.join("empty.txt");
        fs::write(&empty, b"").unwrap();
        assert!(matches!(import(&books, &empty), Err(CoreError::Empty)));
        let broken = books.join("broken.epub");
        fs::write(&broken, b"\x00not an epub at all").unwrap();
        assert!(matches!(import(&books, &broken), Err(CoreError::BadBook { .. })));
        let mislabeled = books.join("mislabeled.EPUB");
        fs::write(&mislabeled, b"UEsDBBQAAAAAAG92OV1v").unwrap();
        assert!(matches!(import(&books, &mislabeled), Err(CoreError::BadBook { .. })));
        assert!(matches!(link(&books, &mislabeled), Err(CoreError::BadBook { .. })));
        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn relative_path_roundtrip_and_colon_injection_blocked() {
        let root = temp_dir("relpath");
        let base = root.join("portable").join("data");
        let target = root.join("books").join("科幻").join("三体.epub");
        fs::create_dir_all(&base).unwrap();
        fs::create_dir_all(target.parent().unwrap()).unwrap();
        fs::write(&target, b"stub").unwrap();

        let rel = compute_relative_path(&base, &target).expect("same root computes relative path");
        assert_eq!(rel, "../../books/科幻/三体.epub");
        let resolved = resolve_relative_path(&base, &rel).expect("resolves back");
        assert_eq!(resolved, normalize_lexical(&target));

        // Colon/drive injection inside relative paths must always be rejected.
        assert!(resolve_relative_path(&base, "C:/Windows/win.ini").is_none());
        assert!(resolve_relative_path(&base, "../C:evil.txt").is_none());
        assert!(resolve_relative_path(&base, "book.txt:stream").is_none());
        assert!(resolve_relative_path(&base, "").is_none());
        assert!(resolve_relative_path(&base, "a\0b").is_none());

        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn txt_import_preserves_unmatched_book_marks_in_filename() {
        let books = temp_dir("txt-book-marks");
        let body = "第一章 开始\n正文第一段。\n";

        let author_title = books.join("作者《作品名》.txt");
        fs::write(&author_title, body).unwrap();
        let imported = import(&books, &author_title).unwrap();
        assert_eq!(imported.title, "作者《作品名》");

        let wrapped = books.join("《纯书名》.txt");
        fs::write(&wrapped, "第一章 开始\n另一段正文。\n").unwrap();
        let imported_wrapped = import(&books, &wrapped).unwrap();
        assert_eq!(imported_wrapped.title, "纯书名");

        let pair_titles = books.join("《上卷》《下卷》.txt");
        fs::write(&pair_titles, "第一章 开始\n第三段正文。\n").unwrap();
        let imported_pair = import(&books, &pair_titles).unwrap();
        assert_eq!(imported_pair.title, "《上卷》《下卷》");

        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn hongloumeng_rejoins_hard_wrapped_middle_chapters() {
        let books = temp_dir("hongloumeng-wrapped");
        let m = import(&books, &fixture("hongloumeng.epub")).unwrap();
        let dir = books.join(&m.id);
        for prefix in ["第十九回", "第二十五回", "第三十八回", "第四十四回"] {
            let entry = m.toc.iter().find(|e| e.title.starts_with(prefix)).expect(prefix);
            let html = section_html(&dir, entry.section).unwrap();
            let p_count = html.matches("<p>").count() + html.matches("<p ").count();
            // Chapters 19–44 in hongloumeng.epub arrive as 200–350 hard-wrapped lines per chapter;
            // `join_wrapped_lines` must still rejoin them into real paragraphs (< 120 `<p>`).
            assert!(
                p_count > 5 && p_count < 120,
                "{prefix} should have rejoined hard-wrapped lines into paragraphs, got {p_count} <p> elements"
            );
        }
        fs::remove_dir_all(&books).unwrap();
    }

    #[test]
    fn txt_import_prefers_structured_filename_over_prefixed_author_or_bare_label() {
        let books = temp_dir("txt-prefixed-author");

        // Case 1: TXT header has "本书作者：春溪笛" while filename has "《书名》作者：…"
        let prefixed = books.join("《重案现场[九零刑侦]》作者：春溪笛.txt");
        fs::write(&prefixed, "本书作者：春溪笛\n\n第1章 案发\n　　正文第一段。\n").unwrap();
        let imported = import(&books, &prefixed).unwrap();
        assert_eq!(imported.title, "重案现场[九零刑侦]");
        assert_eq!(imported.authors, vec!["春溪笛"]);

        // Case 2: Unlabelled bare first line ("文案") should not override structured filename.
        let bare = books.join("《重案现场》作者：春溪笛.txt");
        fs::write(&bare, "文案\n\n第1章 案发\n　　正文第二段。\n").unwrap();
        let imported_bare = import(&books, &bare).unwrap();
        assert_eq!(imported_bare.title, "重案现场");
        assert_eq!(imported_bare.authors, vec!["春溪笛"]);

        // Case 3: Explicit "书名：…" inside the file still wins over the filename.
        let explicit = books.join("《临时名》作者：甲.txt");
        fs::write(&explicit, "书名：正式书名\n作者：乙\n\n第1章 开始\n　　正文第三段。\n").unwrap();
        let imported_explicit = import(&books, &explicit).unwrap();
        assert_eq!(imported_explicit.title, "正式书名");
        assert_eq!(imported_explicit.authors, vec!["乙"]);

        fs::remove_dir_all(&books).unwrap();
    }
}
