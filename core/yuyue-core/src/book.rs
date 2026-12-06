//! The book folder: everything an import produces, read back while reading.
//!
//! ```text
//! books/<id>/
//!   book.json        the manifest: title, sections, table of contents
//!   original.epub    the imported file, kept to re-import when the importer improves
//!   cover.jpg
//!   s/<n>.html       section n, normalized (docs/dev/reader-contract.md §3)
//!   s/<n>.json       its sentences, for speech
//!   layout.json      a TXT's encoding and chapter rule, if the reader chose them
//!   r/…              images, stylesheets and fonts, at their paths in the EPUB
//! ```
//!
//! The id is the file's BLAKE3 hash, so importing the same file again finds the first import.
//! A book is built in a temporary folder and renamed into place, so a failed or interrupted
//! import never leaves half a book behind.

use std::collections::HashSet;
use std::fs;
use std::io::{Read, Seek};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::dom;
use crate::epub::{self, Kind, TocEntry};
use crate::error::{CoreError, Result};
use crate::normalize::{self, Context, Link, Normalized};
use crate::text::{self, Stats};
use crate::txt;

/// Bumped whenever an import would come out differently; books from older versions are
/// re-imported from their original file.
pub const FORMAT_VERSION: u32 = 4;

/// Fixed domain prefix separating Markdown book IDs from legacy TXT IDs of identical bytes.
pub const MARKDOWN_ID_PREFIX: &[u8] = b"yuyue:markdown:v1\0";

static SWAP_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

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
/// importer's own guess), and what looked doubtful about the result.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
pub struct TxtOptions {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub encoding: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rule: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub doubt: Option<String>,
}

pub fn txt_options(dir: &Path) -> TxtOptions {
    fs::read_to_string(dir.join("layout.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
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
    let mut file = std::io::BufReader::new(fs::File::open(source)?);
    let mut header = Vec::new();
    (&mut file).take(8192).read_to_end(&mut header)?;
    if header.is_empty() {
        return Err(CoreError::bad_book("empty"));
    }
    let format = detect_source(source, &header)?;
    file.rewind()?;
    let (id, legacy_txt_id) = hash_file_ids(format, &mut file)?;
    drop(file);
    let dir = books_dir.join(&id);
    let existing = load(&dir).ok().filter(|m| m.version == FORMAT_VERSION);
    if let Some(existing_manifest) = &existing {
        let should_enrich = format == Format::Markdown
            && resource_dir.is_some()
            && crate::markdown::can_enrich_resources(&dir, source, resource_dir);
        if !should_enrich {
            return Ok(ImportedBook {
                manifest: existing_manifest.clone(),
                legacy_txt_id,
            });
        }
    }
    let fallback_title = source.file_stem().and_then(|s| s.to_str()).unwrap_or("").trim().to_string();
    let existing_cover = existing
        .as_ref()
        .and_then(|m| m.cover.as_deref().filter(|c| c.starts_with("cover-own-")).map(str::to_string));
    let manifest = build_into(books_dir, &id, |tmp| {
        let original = tmp.join(format!("original.{}", format.extension()));
        fs::copy(source, &original)?;
        let built = match format {
            Format::Epub => build_epub(tmp, &id, &original, &fallback_title, Format::Epub),
            Format::Mobi => build_mobi(tmp, &id, &fs::read(&original)?, &fallback_title),
            Format::Txt => build_txt(tmp, &id, &fs::read(&original)?, &fallback_title, &TxtOptions::default()),
            Format::Markdown => crate::markdown::build(
                tmp,
                &id,
                &fs::read(&original)?,
                &fallback_title,
                Some(source),
                resource_dir,
                existing.as_ref().map(|_| dir.as_path()),
            ),
            Format::Pdf => build_pdf(tmp, &id, &fallback_title),
            Format::Audio | Format::Podcast => Err(CoreError::bad_book("not a book file")),
        };
        preserve_own_cover(built, &dir, tmp, existing_cover.as_deref())
    })?;
    Ok(ImportedBook { manifest, legacy_txt_id })
}

pub(crate) const LOCAL_SOURCE: &str = ".local-source";

/// Builds the reader cache while leaving the source file in its original location.
#[cfg(test)]
pub(crate) fn link(books_dir: &Path, source: &Path) -> Result<Manifest> {
    Ok(link_with_dir(books_dir, source, None)?.manifest)
}

/// Builds the reader cache while leaving the source file in its original location.
pub(crate) fn link_with_dir(books_dir: &Path, source: &Path, resource_dir: Option<&Path>) -> Result<ImportedBook> {
    let source = std::path::absolute(source)?;
    if source.canonicalize()?.starts_with(books_dir.canonicalize()?) {
        return Err(CoreError::bad_book("the source is already inside the library"));
    }
    let mut file = std::io::BufReader::new(fs::File::open(&source)?);
    let mut header = Vec::new();
    (&mut file).take(8192).read_to_end(&mut header)?;
    if header.is_empty() {
        return Err(CoreError::bad_book("empty"));
    }
    let format = detect_source(&source, &header)?;
    file.rewind()?;
    let (id, legacy_txt_id) = hash_file_ids(format, &mut file)?;
    drop(file);
    let dir = books_dir.join(&id);
    let existing = load(&dir).ok().filter(|m| m.version == FORMAT_VERSION);
    if let Some(existing_manifest) = &existing {
        let should_enrich = format == Format::Markdown
            && resource_dir.is_some()
            && crate::markdown::can_enrich_resources(&dir, &source, resource_dir);
        if !should_enrich {
            if dir.join(LOCAL_SOURCE).is_file() {
                write_source(&dir, &source)?;
            }
            return Ok(ImportedBook {
                manifest: existing_manifest.clone(),
                legacy_txt_id,
            });
        }
    }
    let title = source.file_stem().and_then(|s| s.to_str()).unwrap_or("").trim();
    let existing_cover = existing
        .as_ref()
        .and_then(|m| m.cover.as_deref().filter(|c| c.starts_with("cover-own-")).map(str::to_string));
    let manifest = build_into(books_dir, &id, |tmp| {
        write_source(tmp, &source)?;
        let built = match format {
            Format::Pdf => build_pdf(tmp, &id, title),
            Format::Epub => build_epub(tmp, &id, &source, title, Format::Epub),
            Format::Mobi => build_mobi(tmp, &id, &fs::read(&source)?, title),
            Format::Txt => build_txt(tmp, &id, &fs::read(&source)?, title, &TxtOptions::default()),
            Format::Markdown => crate::markdown::build(
                tmp,
                &id,
                &fs::read(&source)?,
                title,
                Some(&source),
                resource_dir,
                existing.as_ref().map(|_| dir.as_path()),
            ),
            Format::Audio | Format::Podcast => Err(CoreError::bad_book("not a book file")),
        };
        preserve_own_cover(built, &dir, tmp, existing_cover.as_deref())
    })?;
    Ok(ImportedBook { manifest, legacy_txt_id })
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

fn write_source(dir: &Path, source: &Path) -> Result<()> {
    let temporary = dir.join(format!("{LOCAL_SOURCE}-{:016x}", getrandom::u64().unwrap_or_else(|_| std::process::id() as u64)));
    fs::write(&temporary, serde_json::to_vec(source)?)?;
    if let Err(e) = fs::rename(&temporary, dir.join(LOCAL_SOURCE)) {
        let _ = fs::remove_file(&temporary);
        return Err(e.into());
    }
    Ok(())
}

pub(crate) fn original_path(dir: &Path, format: Format) -> Result<PathBuf> {
    let managed = dir.join(format!("original.{}", format.extension()));
    if managed.is_file() {
        return Ok(managed);
    }
    let linked = fs::read(dir.join(LOCAL_SOURCE))
        .ok()
        .and_then(|bytes| serde_json::from_slice::<PathBuf>(&bytes).ok())
        .filter(|path| path.is_absolute() && path.is_file());
    linked.ok_or_else(|| CoreError::not_found(crate::i18n::tr(
        "源文件已移走或不可访问。可从原位置重新添加这本书。",
        "The source file moved or is unavailable. Add the book again from its current location.",
    )))
}

/// Rebuilds a book from its original file, after the importer changed, or to read a TXT in
/// another encoding or with another chapter rule (`txt`; none keeps how it was read).
pub fn reimport(books_dir: &Path, id: &str, txt: Option<&TxtOptions>) -> Result<Manifest> {
    let dir = books_dir.join(id);
    let manifest = load(&dir)?;
    let options = txt.cloned().unwrap_or_else(|| txt_options(&dir));
    let original = original_path(&dir, manifest.format)?;
    let linked = dir.join(LOCAL_SOURCE).is_file();
    let title = manifest.title.clone();
    build_into(books_dir, id, |tmp| {
        let copy = if linked {
            write_source(tmp, &original)?;
            original.clone()
        } else {
            let copy = tmp.join(format!("original.{}", manifest.format.extension()));
            fs::copy(&original, &copy)?;
            copy
        };
        let built = match manifest.format {
            Format::Epub => build_epub(tmp, id, &copy, &title, Format::Epub),
            Format::Mobi => build_mobi(tmp, id, &fs::read(&copy)?, &title),
            Format::Txt => build_txt(tmp, id, &fs::read(&copy)?, &title, &options),
            Format::Markdown => crate::markdown::build(
                tmp,
                id,
                &fs::read(&copy)?,
                &title,
                Some(&copy),
                None,
                Some(&dir),
            ),
            // What the app read from the PDF is kept; there is nothing of ours to rebuild.
            Format::Pdf => {
                if let Some(cover) = &manifest.cover {
                    fs::copy(dir.join(cover), tmp.join(cover))?;
                }
                let m = Manifest { version: FORMAT_VERSION, ..manifest.clone() };
                fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&m)?)?;
                Ok(m)
            }
            // A recording or an episode isn't rebuilt (see `YuyueCore::manifest`).
            Format::Audio | Format::Podcast => Err(CoreError::bad_book("not a book file")),
        };
        // A cover the user picked (换封面) outlives the rebuild.
        preserve_own_cover(built, &dir, tmp, manifest.cover.as_deref().filter(|c| c.starts_with("cover-own-")))
    })
}

pub fn load(dir: &Path) -> Result<Manifest> {
    let text = match fs::read_to_string(dir.join("book.json")) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Err(CoreError::not_found("book")),
        Err(e) => return Err(e.into()),
    };
    Ok(serde_json::from_str(&text)?)
}

pub fn section_html(dir: &Path, n: u32) -> Result<String> {
    fs::read_to_string(dir.join("s").join(format!("{n}.html"))).map_err(|_| CoreError::not_found("section"))
}

pub fn sentences(dir: &Path, n: u32) -> Result<Vec<String>> {
    let text = fs::read_to_string(dir.join("s").join(format!("{n}.json"))).map_err(|_| CoreError::not_found("section"))?;
    Ok(serde_json::from_str(&text)?)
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

/// Sweeps crashed `.import-*` / `.old-*` staging folders left behind by interrupted imports.
pub(crate) fn cleanup_and_prune_library(books_dir: &Path) {
    let Ok(entries) = fs::read_dir(books_dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = entry.file_name().to_str().map(str::to_string) else { continue };
        if name.starts_with(".import-") || name.starts_with(".old-") {
            let _ = fs::remove_dir_all(&path);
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
    if bytes.starts_with(b"PK\x03\x04") {
        return Ok(Format::Epub);
    }
    if encoding_rs::Encoding::for_bom(bytes).is_some() {
        return Ok(Format::Txt);
    }
    let head = &bytes[..bytes.len().min(8192)];
    // Readers allow a little junk before the header.
    if head[..head.len().min(1024)].windows(5).any(|w| w == b"%PDF-") {
        return Ok(Format::Pdf);
    }
    if crate::mobi::is_mobi(bytes) {
        return Ok(Format::Mobi);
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
    let nonce = format!("{:016x}", getrandom::u64().unwrap_or_else(|_| std::process::id() as u64));
    let tmp = books_dir.join(format!(".import-{id}-{nonce}"));
    fs::create_dir_all(tmp.join("s"))?;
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

fn build_epub(tmp: &Path, id: &str, original: &Path, fallback_title: &str, format: Format) -> Result<Manifest> {
    let mut book = epub::read(original)?;
    match format {
        Format::Mobi => book.extract_mobi_resources(&tmp.join("r"))?,
        _ => book.extract_override_resources(&tmp.join("r"))?,
    }
    let cover = match (book.cover.clone(), book.cover_bytes()) {
        (Some(path), Some(bytes)) => {
            let ext = sniff_image_ext(&bytes)
                .or_else(|| Path::new(&path).extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()))
                .unwrap_or_else(|| "jpg".into());
            let name = format!("cover.{ext}");
            fs::write(tmp.join(&name), bytes)?;
            Some(name)
        }
        _ => None,
    };
    let sections = std::mem::take(&mut book.sections);
    let mut built = Vec::with_capacity(sections.len());
    for s in sections {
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
        built.push(Built {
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
        });
    }
    let title = book.title.clone().filter(|t| !t.is_empty()).unwrap_or_else(|| fallback_title.to_string());
    finish(tmp, id, format, title, book.authors.clone(), book.language.clone(), book.isbn.clone(), cover, book.start, built, book.toc.clone())
}

/// A Kindle book, read as the EPUB it turns into; the EPUB isn't kept.
fn build_mobi(tmp: &Path, id: &str, bytes: &[u8], fallback_title: &str) -> Result<Manifest> {
    let converted = tmp.join("converted.epub");
    fs::write(&converted, crate::mobi::to_epub(bytes)?)?;
    let built = build_epub(tmp, id, &converted, fallback_title, Format::Mobi);
    fs::remove_file(&converted)?;
    built
}

fn build_txt(tmp: &Path, id: &str, bytes: &[u8], fallback_title: &str, options: &TxtOptions) -> Result<Manifest> {
    let encoding = match &options.encoding {
        Some(name) => Some(txt::encoding_for(name).ok_or_else(|| CoreError::Invalid { detail: format!("{}{name}", crate::i18n::tr("不支持的编码：", "Unknown encoding: ")) })?),
        None => None,
    };
    let headings = txt::Headings::rule(options.rule.as_deref()).map_err(|_| CoreError::Invalid { detail: crate::i18n::tr("目录规则格式有误", "The chapter rule isn't valid") })?;
    let analysis = txt::analyze(bytes, encoding, &headings);
    let layout = TxtOptions { doubt: analysis.doubt.clone(), ..options.clone() };
    if layout != TxtOptions::default() {
        fs::write(tmp.join("layout.json"), serde_json::to_string_pretty(&layout)?)?;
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
        return Err(CoreError::bad_book("the file has no text"));
    }
    let start = start.min(built.len() - 1) as u32;
    let parsed_fallback = txt::parse_title_author(fallback_title);
    let title = structured
        .title
        .clone()
        .filter(|t| !t.is_empty())
        .or_else(|| parsed_fallback.as_ref().map(|(t, _)| t.clone()))
        .unwrap_or_else(|| fallback_title.trim_matches(['《', '》']).to_string());
    let authors = structured
        .author
        .clone()
        .or_else(|| parsed_fallback.and_then(|(_, a)| a))
        .into_iter()
        .collect();
    finish(tmp, id, Format::Txt, title, authors, language, None, None, start, built, toc)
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
    mut built: Vec<Built>,
    toc: Vec<TocEntry>,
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
    for (i, b) in built.into_iter().enumerate() {
        if b.info.linear && b.info.kind == Kind::Text {
            total.add(b.stats);
            total_spoken.add(b.spoken_stats);
        }
        let s = tmp.join("s");
        fs::write(s.join(format!("{i}.html")), dom::to_html(&b.normalized.content))?;
        fs::write(s.join(format!("{i}.json")), serde_json::to_string(&b.normalized.sentences)?)?;
        sections.push(b.info);
    }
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
    };
    fs::write(tmp.join("book.json"), serde_json::to_string_pretty(&manifest)?)?;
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
        assert!(matches!(import(&books, &empty), Err(CoreError::BadBook { ref detail }) if detail == "empty"));
        let broken = books.join("broken.epub");
        fs::write(&broken, b"\x00not an epub at all").unwrap();
        assert!(matches!(import(&books, &broken), Err(CoreError::BadBook { .. })));
        let mislabeled = books.join("mislabeled.EPUB");
        fs::write(&mislabeled, b"UEsDBBQAAAAAAG92OV1v").unwrap();
        assert!(matches!(import(&books, &mislabeled), Err(CoreError::BadBook { .. })));
        assert!(matches!(link(&books, &mislabeled), Err(CoreError::BadBook { .. })));
        fs::remove_dir_all(&books).unwrap();
    }
}
