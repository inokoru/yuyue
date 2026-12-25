//! EPUB import: container, package, spine and table of contents, and the cut into
//! reader-sized sections.
//!
//! Books come in two shapes and both have to end up as one section per chapter:
//!
//! - one file per chapter with a table of contents that matches (most commercial books);
//! - files split by size, as Project Gutenberg makes them: chapters start in the middle of a
//!   file and run on into the next. Some (红楼梦, #24264) are text files wrapped in a few huge
//!   `<p>` elements, with no table of contents at all.
//!
//! So documents are cut at the anchors the table of contents points to, the leading part of a
//! file that merely continues the previous chapter is joined to it, and documents that are
//! really hard-wrapped text go through the plain-text rules in `txt`.

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{BufReader, Read};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;

use percent_encoding::{AsciiSet, CONTROLS, percent_decode_str, utf8_percent_encode};
use regex::Regex;
use serde::{Deserialize, Serialize};
use zip::ZipArchive;

use crate::dom::{self, Element, Node, Ns};
use crate::error::{CoreError, Result};
use crate::normalize::Link;
use crate::text::{self, is_wide};
use crate::txt;

/// Limits on decompressed data per file and per book, so a malicious archive can't exhaust
/// memory or disk.
const MAX_ENTRY: u64 = 50 << 20;
const MAX_TOTAL: u64 = 1 << 30;

/// Files shorter than this aren't cut at table-of-contents anchors.
const SPLIT_FILE_CHARS: usize = 8_000;
/// Sections longer than this are cut into parts of about `PART_CHARS`.
const MAX_SECTION_CHARS: usize = 60_000;
const PART_CHARS: usize = 40_000;
/// The leading part of a file is only joined to the previous chapter up to this size.
const MAX_JOINED_CHARS: usize = 150_000;
/// Documents with a line break inside a Chinese text block every this many characters are
/// hard-wrapped text.
const TEXT_DUMP_BREAK_CHARS: usize = 1_000;

/// Marks elements with an id with the document they came from, until sections are final.
const SRC_ATTR: &str = "data-yy-src";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Text,
    /// A page that is only a picture, such as the cover.
    Image,
    /// Project Gutenberg's licence header and footer.
    Boilerplate,
}

pub struct Section {
    pub title: Option<String>,
    /// The section's `<body>`. Links and resources still point into the archive
    /// (`/OEBPS/ch1.xhtml#note`); see `Book::link` and `Book::resource_url`.
    pub body: Element,
    /// Stylesheets, as paths under the book's `r/` directory.
    pub styles: Vec<String>,
    pub lang: Option<String>,
    pub body_class: Option<String>,
    pub linear: bool,
    pub kind: Kind,
    /// A later part of a chapter that was too long for one section.
    pub continued: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TocEntry {
    pub title: String,
    pub depth: u16,
    pub section: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor: Option<String>,
    /// First sentence index at or after this TOC entry inside `section`, when known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sentence: Option<u32>,
}

pub struct Book {
    pub title: Option<String>,
    pub authors: Vec<String>,
    pub language: String,
    /// From `dc:identifier`, when one is a valid ISBN: 13 digits.
    pub isbn: Option<String>,
    /// Archive path of the cover image.
    pub cover: Option<String>,
    pub sections: Vec<Section>,
    pub toc: Vec<TocEntry>,
    /// The section reading starts at: past the cover and licence pages.
    pub start: u32,
    /// Whether the EPUB declares vertical right-to-left reading (`page-progression-direction="rtl"`
    /// or `writing-mode: vertical-rl` on the root / body).
    pub vertical: bool,
    archive: Archive,
    /// Stylesheets that were inline `<style>` elements: path under `r/` → CSS.
    styles: Vec<(String, String)>,
    /// (archive path, element id) → section, and the id the element has there.
    targets: HashMap<(String, String), (u32, String)>,
    /// Archive path of a document → the section its content starts in.
    doc_sections: HashMap<String, u32>,
    encryption: Encryption,
}

impl Book {
    /// Where an `<a href>` in a section body leads.
    pub fn link(&self, href: &str) -> Link {
        let href = href.trim();
        if has_scheme(href) {
            let lower = href.to_ascii_lowercase();
            let web = ["http://", "https://", "mailto:"].iter().any(|s| lower.starts_with(s));
            return if web { Link::External(href.to_string()) } else { Link::Dead };
        }
        let Some((path, fragment)) = href.strip_prefix('/').map(split_fragment) else { return Link::Dead };
        let Some(path) = self.archive.name(path) else { return Link::Dead };
        if let Some(id) = fragment
            && let Some((section, anchor)) = self.targets.get(&(path.to_string(), id.to_string())) {
                return Link::Internal(*section, Some(anchor.clone()));
            }
        match self.doc_sections.get(path) {
            Some(section) => Link::Internal(*section, None),
            None => Link::Dead,
        }
    }

    /// The URL a section document uses for an image in the archive, relative to the document.
    pub fn resource_url(&self, src: &str) -> Option<String> {
        let raw = src.trim().strip_prefix('/')?;
        let name = self
            .archive
            .name(raw)
            .or_else(|| {
                let (path, _) = split_fragment(raw);
                self.archive.name(path)
            })?;
        let normalized = safe_archive_path(name)?;
        Some(format!("../r/{}", encode_path(&normalized)))
    }

    /// For EPUBs kept alongside `original.epub`: writes only synthesized inline stylesheets
    /// (`__styles/*.css`) and decrypted/de-obfuscated font files into `dir`, leaving all raw
    /// images/CSS/fonts inside `original.epub` to be served on demand without 2× disk duplication.
    pub fn extract_override_resources(&mut self, dir: &Path) -> Result<()> {
        let encrypted: Vec<String> = self.encryption.entries.keys().cloned().collect();
        for name in encrypted {
            let Some(rel) = safe_relative(&name) else { continue };
            if self.archive.size(&name).is_none_or(|s| s > MAX_ENTRY) {
                continue;
            }
            let Ok(mut bytes) = self.archive.read(&name) else { continue };
            if !self.encryption.prepare_resource(&name, &mut bytes) {
                continue;
            }
            let dest = dir.join(rel);
            if let Some(parent) = dest.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(dest, bytes)?;
        }
        self.write_inline_styles(dir)
    }

    /// For MOBI/AZW3 books converted via a temporary EPUB: writes stylesheets/SVG/fonts into `dir`
    /// while skipping `OEBPS/images/<n>.*` records, which are read directly from `original.mobi`.
    pub fn extract_mobi_resources(&mut self, dir: &Path) -> Result<()> {
        for name in self.archive.resources() {
            if crate::mobi::parse_image_resource_num(&name).is_some() {
                continue;
            }
            let Some(rel) = safe_relative(&name) else { continue };
            if self.archive.size(&name).is_none_or(|s| s > MAX_ENTRY) {
                continue;
            }
            let mut bytes = self.archive.read(&name)?;
            if !self.encryption.prepare_resource(&name, &mut bytes) {
                continue;
            }
            let dest = dir.join(rel);
            if let Some(parent) = dest.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(dest, bytes)?;
        }
        self.write_inline_styles(dir)
    }

    fn write_inline_styles(&self, dir: &Path) -> Result<()> {
        for (path, css) in &self.styles {
            let dest = dir.join(path);
            if let Some(parent) = dest.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(dest, css)?;
        }
        Ok(())
    }

    pub fn cover_bytes(&mut self) -> Option<Vec<u8>> {
        let cover = self.cover.clone()?;
        self.archive.read_direct(&cover).ok()
    }
}

// ---------------------------------------------------------------------------------------------
// Archive

fn normalize_archive_key(path: &str) -> String {
    let replaced = path.replace('\\', "/");
    let mut parts: Vec<&str> = Vec::new();
    for seg in replaced.split('/') {
        match seg {
            "" | "." => {}
            s => parts.push(s),
        }
    }
    parts.join("/").to_lowercase()
}

struct Archive {
    zip: ZipArchive<BufReader<File>>,
    /// Normalized lowercased path → name as stored in the ZIP (decoded to UTF-8 for legacy GBK ZIPs).
    /// Book paths are compared case-insensitively and tolerantly of `\` / `./` prefixes.
    names: HashMap<String, String>,
    /// Normalized lowercased path → ZIP entry index (works even when the raw ZIP name isn't UTF-8).
    indices: HashMap<String, usize>,
    /// Lowercased basename → `Some(stored_name)` when unambiguous among non-markup resources, `None` when duplicated.
    unique_basenames: HashMap<String, Option<String>>,
    order: Vec<String>,
    total: u64,
}

impl Archive {
    fn open(path: &Path) -> Result<Archive> {
        let mut zip = ZipArchive::new(BufReader::new(File::open(path)?))?;
        let mut names = HashMap::new();
        let mut indices = HashMap::new();
        let mut unique_basenames: HashMap<String, Option<String>> = HashMap::new();
        let mut order = Vec::new();
        const SKIP_BASENAME: &[&str] = &[".opf", ".ncx", ".xhtml", ".html", ".htm", ".xml", ".js", ".css"];
        for i in 0..zip.len() {
            let raw = match zip.by_index_raw(i) {
                Ok(file) => file.name_raw().to_vec(),
                Err(_) => continue,
            };
            let name = match std::str::from_utf8(&raw) {
                Ok(s) => s.to_string(),
                Err(_) => encoding_rs::GB18030.decode(&raw).0.into_owned(),
            };
            if name.is_empty() || name.ends_with('/') || name.ends_with('\\') {
                continue;
            }
            let key = normalize_archive_key(&name);
            if !key.is_empty() {
                names.entry(key.clone()).or_insert_with(|| name.clone());
                indices.entry(key.clone()).or_insert(i);
                if !key.starts_with("meta-inf/")
                    && key != "mimetype"
                    && !SKIP_BASENAME.iter().any(|ext| key.ends_with(ext))
                    && let Some(base) = key.rsplit('/').next().filter(|b| !b.is_empty())
                {
                    unique_basenames
                        .entry(base.to_string())
                        .and_modify(|slot| *slot = None)
                        .or_insert_with(|| Some(name.clone()));
                }
            }
            order.push(name);
        }
        Ok(Archive { zip, names, indices, unique_basenames, order, total: 0 })
    }

    fn name(&self, path: &str) -> Option<&str> {
        self.names.get(&normalize_archive_key(path)).map(String::as_str)
    }

    /// Resolves a resource reference (`<img src>`, `<svg><image href>`) from `doc` against the
    /// archive, tolerating literal `#`/`%` filenames, OPF-relative / archive-root-relative paths
    /// missing `../`, and unambiguous basename matches.
    fn find_resource(&self, doc: &str, package_dir: &str, raw_href: &str) -> Option<&str> {
        let href = raw_href.trim();
        if href.is_empty() || has_scheme(href) {
            return None;
        }
        let doc_dir = dir_of(doc);
        let no_query = href.split('?').next().unwrap_or(href);
        let (no_frag, _) = split_fragment(no_query);
        let decoded_full = percent_decode_str(no_query).decode_utf8_lossy();
        let decoded_no_frag = percent_decode_str(no_frag).decode_utf8_lossy();

        let try_under = |base: &str, rel: &str| -> Option<&str> {
            let p = if rel.starts_with('/') { join("", rel) } else { join(base, rel) };
            self.name(&p)
        };

        // 1. Exact relative to document (literal first for filenames containing `#` or `%`, then decoded).
        if let Some(hit) = try_under(&doc_dir, href)
            .or_else(|| try_under(&doc_dir, no_query))
            .or_else(|| try_under(&doc_dir, &decoded_no_frag))
            .or_else(|| try_under(&doc_dir, &decoded_full))
        {
            return Some(hit);
        }
        // 2. Relative to OPF directory (e.g. `src="Images/a.jpg"` inside `OEBPS/Text/ch1.xhtml`).
        if !package_dir.is_empty() && package_dir != doc_dir {
            if let Some(hit) = try_under(package_dir, href)
                .or_else(|| try_under(package_dir, &decoded_no_frag))
                .or_else(|| try_under(package_dir, &decoded_full))
            {
                return Some(hit);
            }
        }
        // 3. Archive-root relative (e.g. `src="OEBPS/Images/a.jpg"` missing leading `/`).
        if let Some(hit) = self
            .name(&join("", href))
            .or_else(|| self.name(&join("", &decoded_no_frag)))
            .or_else(|| self.name(&join("", &decoded_full)))
        {
            return Some(hit);
        }
        // 4. Unique resource basename fallback (only when unambiguous in the archive).
        for candidate in [decoded_no_frag.as_ref(), decoded_full.as_ref(), no_frag, href] {
            let norm = candidate.replace('\\', "/");
            if let Some(base) = norm.rsplit('/').next().filter(|b| !b.is_empty())
                && let Some(Some(stored)) = self.unique_basenames.get(&base.to_lowercase())
            {
                return Some(stored.as_str());
            }
        }
        None
    }

    fn size(&mut self, name: &str) -> Option<u64> {
        let idx = *self.indices.get(&normalize_archive_key(name))?;
        self.zip.by_index(idx).ok().map(|f| f.size())
    }

    /// Reads an entry up to `MAX_ENTRY` without charging the shared `MAX_TOTAL` extraction budget
    /// (used for cover lookup/extraction after resources were already read).
    fn read_direct(&mut self, path: &str) -> Result<Vec<u8>> {
        let key = normalize_archive_key(path);
        let idx = *self.indices.get(&key).ok_or_else(|| CoreError::not_found(path))?;
        let file = self.zip.by_index(idx)?;
        let mut bytes = Vec::new();
        file.take(MAX_ENTRY + 1).read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_ENTRY {
            return Err(CoreError::TooLarge);
        }
        Ok(bytes)
    }

    fn read(&mut self, path: &str) -> Result<Vec<u8>> {
        let bytes = self.read_direct(path)?;
        self.total += bytes.len() as u64;
        if self.total > MAX_TOTAL {
            return Err(CoreError::TooLarge);
        }
        Ok(bytes)
    }

    /// Files a section may load: everything except the package, the documents and scripts.
    fn resources(&self) -> Vec<String> {
        const SKIP: &[&str] = &[".opf", ".ncx", ".xhtml", ".html", ".htm", ".xml", ".js"];
        self.order
            .iter()
            .filter(|name| {
                let lower = normalize_archive_key(name);
                !lower.starts_with("meta-inf/") && lower != "mimetype" && !SKIP.iter().any(|ext| lower.ends_with(ext))
            })
            .cloned()
            .collect()
    }
}

/// A normalized relative path inside an archive (`/`-separated), allowing characters such as `:`
/// that are valid inside ZIP entries and served in-memory, while still rejecting NUL, leading
/// slashes, and `..` traversal. Use [`safe_relative`] instead when writing to the host filesystem.
pub(crate) fn safe_archive_path(name: &str) -> Option<String> {
    if name.contains('\0') || name.starts_with('/') || name.starts_with('\\') {
        return None;
    }
    let normalized = name.replace('\\', "/");
    let mut parts = Vec::new();
    for segment in normalized.split('/') {
        if segment.is_empty() || segment == "." {
            continue;
        }
        if segment == ".." {
            return None;
        }
        parts.push(segment);
    }
    (!parts.is_empty()).then(|| parts.join("/"))
}

/// A relative path for an archive name, or `None` if it would escape the destination
/// directory ("../", absolute paths, drive letters).
pub(crate) fn safe_relative(name: &str) -> Option<PathBuf> {
    if name.contains('\0') || name.starts_with('/') || name.starts_with('\\') {
        return None;
    }
    let normalized = name.replace('\\', "/");
    let mut path = PathBuf::new();
    for segment in normalized.split('/') {
        if segment.is_empty() || segment == "." {
            continue;
        }
        if segment == ".." || segment.contains(':') {
            return None;
        }
        path.push(segment);
    }
    (!path.as_os_str().is_empty()).then_some(path)
}

struct CachedEpub {
    archive: Archive,
    encrypted: HashSet<String>,
    /// Bounded LRU of decompressed embedded fonts & stylesheets so repeated chapter loads
    /// never re-decompress multi-MB publisher fonts from `original.epub`.
    cached_assets: Vec<(String, Vec<u8>)>,
    cached_asset_bytes: usize,
}

const MAX_CACHED_ASSET_BYTES: usize = 32 * 1024 * 1024;

struct CachedEpubSlot {
    path: PathBuf,
    len: u64,
    mtime: std::time::SystemTime,
    entry: std::sync::Arc<std::sync::Mutex<CachedEpub>>,
}

/// Small LRU cache of open EPUB ZIP indices so on-demand `/book/<id>/r/<path>` serving reads
/// images/fonts directly from `original.epub` without reparsing the central directory per page.
/// Path/length/mtime metadata lives outside each entry's `Mutex` so concurrent decompression
/// of one EPUB never blocks cache lookup or eviction of another.
fn epub_cache() -> &'static std::sync::Mutex<Vec<CachedEpubSlot>> {
    static CACHE: LazyLock<std::sync::Mutex<Vec<CachedEpubSlot>>> =
        LazyLock::new(|| std::sync::Mutex::new(Vec::new()));
    &CACHE
}

fn with_cached_epub<T>(epub_path: &Path, f: impl FnOnce(&mut CachedEpub) -> T) -> Option<T> {
    let meta = std::fs::metadata(epub_path).ok()?;
    let len = meta.len();
    let mtime = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
    let entry_arc = {
        let mut cache = epub_cache().lock().unwrap_or_else(|e| e.into_inner());
        let found = cache.iter().position(|slot| {
            slot.path == epub_path && slot.len == len && slot.mtime == mtime
        });
        if let Some(pos) = found {
            let slot = cache.remove(pos);
            let arc = slot.entry.clone();
            cache.push(slot);
            Some(arc)
        } else {
            cache.retain(|slot| slot.path != epub_path);
            None
        }
    };
    if let Some(arc) = entry_arc {
        let mut guard = arc.lock().unwrap_or_else(|e| e.into_inner());
        return Some(f(&mut guard));
    }
    let mut archive = Archive::open(epub_path).ok()?;
    let encrypted = read_encryption(&mut archive)
        .map(|e| e.entries.into_keys().map(|k| normalize_archive_key(&k)).collect())
        .unwrap_or_default();
    let entry_arc = std::sync::Arc::new(std::sync::Mutex::new(CachedEpub {
        archive,
        encrypted,
        cached_assets: Vec::new(),
        cached_asset_bytes: 0,
    }));
    let out = {
        let mut guard = entry_arc.lock().unwrap_or_else(|e| e.into_inner());
        f(&mut guard)
    };
    let mut cache = epub_cache().lock().unwrap_or_else(|e| e.into_inner());
    cache.retain(|slot| slot.path != epub_path);
    if cache.len() >= 4 {
        cache.remove(0);
    }
    cache.push(CachedEpubSlot {
        path: epub_path.to_path_buf(),
        len,
        mtime,
        entry: entry_arc,
    });
    Some(out)
}

fn is_cacheable_asset_path(key: &str) -> bool {
    key.ends_with(".woff2")
        || key.ends_with(".woff")
        || key.ends_with(".ttf")
        || key.ends_with(".otf")
        || key.ends_with(".ttc")
        || key.ends_with(".css")
}

/// Evicts any cached open ZIP handle under `dir` so Windows can delete or replace book files.
pub(crate) fn evict_cached_under(dir: &Path) {
    let mut cache = epub_cache().lock().unwrap_or_else(|e| e.into_inner());
    cache.retain(|slot| !slot.path.starts_with(dir));
}

/// Reads a resource entry directly from `original.epub` on demand. Entries listed in
/// `META-INF/encryption.xml` are still served if their bytes are already plaintext assets
/// (common in EPUBs with stale encryption metadata), while ciphertext stays hidden.
pub(crate) fn read_cached_resource(epub_path: &Path, resource: &str) -> Option<Vec<u8>> {
    safe_archive_path(resource)?;
    let key = normalize_archive_key(resource);
    with_cached_epub(epub_path, |entry| {
        if let Some(pos) = entry.cached_assets.iter().position(|(k, _)| k == &key) {
            let item = entry.cached_assets.remove(pos);
            let bytes = item.1.clone();
            entry.cached_assets.push(item);
            return Some(bytes);
        }
        let bytes = entry.archive.read_direct(resource).ok()?;
        if entry.encrypted.contains(&key) && !is_known_asset_header(&bytes) {
            return None;
        }
        if is_cacheable_asset_path(&key) && bytes.len() <= MAX_CACHED_ASSET_BYTES {
            while entry.cached_asset_bytes + bytes.len() > MAX_CACHED_ASSET_BYTES && !entry.cached_assets.is_empty() {
                let evicted = entry.cached_assets.remove(0);
                entry.cached_asset_bytes = entry.cached_asset_bytes.saturating_sub(evicted.1.len());
            }
            entry.cached_asset_bytes += bytes.len();
            entry.cached_assets.push((key, bytes.clone()));
        }
        Some(bytes)
    })?
}

/// Lists all non-encrypted resource paths stored in `original.epub` (normalized with `/`).
pub(crate) fn list_archive_resources(epub_path: &Path) -> Vec<String> {
    with_cached_epub(epub_path, |entry| {
        entry
            .archive
            .resources()
            .into_iter()
            .filter(|name| !entry.encrypted.contains(&normalize_archive_key(name)))
            .filter_map(|name| safe_archive_path(&name))
            .collect()
    })
    .unwrap_or_default()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum FontObfuscation {
    Idpf,
    Adobe,
}

#[derive(Default)]
struct Encryption {
    /// Stored archive path → font obfuscation method, or `None` for other encryption (AES, etc.).
    entries: HashMap<String, Option<FontObfuscation>>,
    /// Whether the archive carries a DRM marker (`sinf.xml`, `license.lcpl`, `rights.xml`, or non-font `encryption.xml`).
    drm_marked: bool,
    idpf_key: Option<[u8; 20]>,
    adobe_key: Option<[u8; 16]>,
}

impl Encryption {
    fn set_keys(&mut self, package: &Package) {
        if let Some(uid) = &package.uid {
            let clean: String = uid.chars().filter(|c| !matches!(c, ' ' | '\t' | '\r' | '\n')).collect();
            if !clean.is_empty() {
                self.idpf_key = Some(sha1(clean.as_bytes()));
            }
        }
        self.adobe_key = package
            .uid
            .iter()
            .chain(package.identifiers.iter())
            .find_map(|s| parse_adobe_key(s));
    }

    /// Unscrambles standard obfuscated fonts, keeps resources that were already decrypted in-place,
    /// and skips resources still locked with unknown encryption so WebView falls back cleanly.
    fn prepare_resource(&self, name: &str, bytes: &mut [u8]) -> bool {
        let Some(&method) = self.entries.get(name) else { return true };
        if is_known_asset_header(bytes) {
            return true;
        }
        match method {
            Some(FontObfuscation::Idpf) => {
                let Some(key) = &self.idpf_key else { return false };
                let limit = bytes.len().min(1040);
                for (i, b) in bytes[..limit].iter_mut().enumerate() {
                    *b ^= key[i % 20];
                }
                is_font_header(bytes)
            }
            Some(FontObfuscation::Adobe) => {
                let Some(key) = &self.adobe_key else { return false };
                let limit = bytes.len().min(1024);
                for (i, b) in bytes[..limit].iter_mut().enumerate() {
                    *b ^= key[i % 16];
                }
                is_font_header(bytes)
            }
            None => false,
        }
    }
}

fn attr_ci<'a>(el: &'a Element, name: &str) -> Option<&'a str> {
    el.attrs.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
}

fn classify_algorithm(alg: &str) -> Option<FontObfuscation> {
    match alg.trim() {
        "http://www.idpf.org/2008/embedding" => Some(FontObfuscation::Idpf),
        "http://ns.adobe.com/pdf/enc#RC" | "http://www.ns.adobe.com/pdf/enc#RC" => Some(FontObfuscation::Adobe),
        _ => None,
    }
}

fn read_encryption(archive: &mut Archive) -> Result<Encryption> {
    let mut enc = Encryption {
        drm_marked: archive.name("META-INF/sinf.xml").is_some()
            || archive.name("META-INF/license.lcpl").is_some()
            || archive.name("META-INF/rights.xml").is_some(),
        ..Default::default()
    };
    if archive.name("META-INF/encryption.xml").is_none() {
        return Ok(enc);
    }
    let Ok(bytes) = archive.read("META-INF/encryption.xml") else { return Ok(enc) };
    let text = decode_markup(&bytes);
    let Ok(root) = dom::parse_xml_lenient(&text, "encryption") else { return Ok(enc) };
    let mut blocks = Vec::new();
    root.find_all(&|e| e.name == "encrypteddata", &mut blocks);
    for block in &blocks {
        let alg = block
            .child_elements()
            .find(|e| e.name == "encryptionmethod")
            .and_then(|m| attr_ci(m, "algorithm"));
        let obf = alg.and_then(classify_algorithm);
        if obf.is_none() {
            enc.drm_marked = true;
        }
        if let Some(uri) = block
            .child_elements()
            .find(|e| e.name == "cipherdata")
            .and_then(|c| c.child_elements().find(|e| e.name == "cipherreference"))
            .and_then(|r| attr_ci(r, "uri"))
            && let Some((p, _)) = resolve("", uri)
            && let Some(stored) = archive.name(&p).map(str::to_string)
        {
            enc.entries.insert(stored, obf);
        }
    }
    if blocks.is_empty() {
        let mut methods = Vec::new();
        root.find_all(&|e| e.name == "encryptionmethod", &mut methods);
        if methods.iter().any(|m| attr_ci(m, "algorithm").and_then(classify_algorithm).is_none()) {
            enc.drm_marked = true;
        }
    }
    Ok(enc)
}

fn is_font_header(bytes: &[u8]) -> bool {
    bytes.len() >= 4
        && matches!(
            &bytes[..4],
            [0x00, 0x01, 0x00, 0x00] | b"OTTO" | b"true" | b"typ1" | b"ttcf" | b"wOFF" | b"wOF2"
        )
}

fn is_known_asset_header(bytes: &[u8]) -> bool {
    if is_font_header(bytes) {
        return true;
    }
    if bytes.starts_with(&[0x89, b'P', b'N', b'G'])
        || bytes.starts_with(&[0xFF, 0xD8, 0xFF])
        || bytes.starts_with(b"GIF8")
        || bytes.starts_with(b"RIFF")
        || bytes.starts_with(b"BM")
        || bytes.starts_with(&[0x00, 0x00, 0x01, 0x00])
        || (bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && matches!(&bytes[8..12], b"avif" | b"avis" | b"heic" | b"heix" | b"mif1"))
    {
        return true;
    }
    let head = bytes.trim_ascii_start();
    head.starts_with(b"<svg") || head.starts_with(b"<?xml")
}

fn parse_adobe_key(raw: &str) -> Option<[u8; 16]> {
    let mut s = raw.trim();
    if let Some((_, rest)) = s.split_once(':')
        && s[..s.find(':').unwrap()].eq_ignore_ascii_case("urn")
    {
        s = rest.strip_prefix("uuid:").or_else(|| rest.strip_prefix("UUID:")).unwrap_or(rest);
    }
    let hex: Vec<u8> = s.bytes().filter(|b| !matches!(b, b'-' | b' ' | b'\t' | b'\r' | b'\n')).collect();
    if hex.len() != 32 || !hex.iter().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut out = [0u8; 16];
    for (i, slot) in out.iter_mut().enumerate() {
        let hi = (hex[i * 2] as char).to_digit(16)? as u8;
        let lo = (hex[i * 2 + 1] as char).to_digit(16)? as u8;
        *slot = (hi << 4) | lo;
    }
    Some(out)
}

fn sha1(data: &[u8]) -> [u8; 20] {
    let mut padded = Vec::with_capacity((data.len() + 9).div_ceil(64) * 64);
    padded.extend_from_slice(data);
    padded.push(0x80);
    while padded.len() % 64 != 56 {
        padded.push(0);
    }
    padded.extend_from_slice(&((data.len() as u64) * 8).to_be_bytes());

    let (mut h0, mut h1, mut h2, mut h3, mut h4) =
        (0x67452301u32, 0xEFCDAB89u32, 0x98BADCFEu32, 0x10325476u32, 0xC3D2E1F0u32);
    for chunk in padded.chunks_exact(64) {
        let mut w = [0u32; 80];
        for (i, word) in chunk.chunks_exact(4).enumerate() {
            w[i] = u32::from_be_bytes([word[0], word[1], word[2], word[3]]);
        }
        for i in 16..80 {
            w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1);
        }
        let (mut a, mut b, mut c, mut d, mut e) = (h0, h1, h2, h3, h4);
        for (i, &wi) in w.iter().enumerate() {
            let (f, k) = match i {
                0..=19 => ((b & c) | ((!b) & d), 0x5A827999u32),
                20..=39 => (b ^ c ^ d, 0x6ED9EBA1u32),
                40..=59 => ((b & c) | (b & d) | (c & d), 0x8F1BBCDCu32),
                _ => (b ^ c ^ d, 0xCA62C1D6u32),
            };
            let temp = a.rotate_left(5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(wi);
            e = d;
            d = c;
            c = b.rotate_left(30);
            b = a;
            a = temp;
        }
        h0 = h0.wrapping_add(a);
        h1 = h1.wrapping_add(b);
        h2 = h2.wrapping_add(c);
        h3 = h3.wrapping_add(d);
        h4 = h4.wrapping_add(e);
    }
    let mut out = [0u8; 20];
    for (i, h) in [h0, h1, h2, h3, h4].into_iter().enumerate() {
        out[i * 4..i * 4 + 4].copy_from_slice(&h.to_be_bytes());
    }
    out
}

/// Checks whether a markup entry is unreadable binary ciphertext, while reusing the parsed
/// XHTML DOM (when valid) so `read_document` never decodes and parses the same chapter twice.
/// Returns `None` if encrypted, `Some(Some(root))` if valid XHTML was parsed, or `Some(None)` if
/// plaintext HTML needing HTML5 parsing.
fn check_markup_or_parse(bytes: &[u8], flagged: bool) -> Option<Option<Element>> {
    let trimmed = bytes.trim_ascii();
    if trimmed.is_empty() {
        return Some(None);
    }
    let utf16_no_bom = bytes.starts_with(b"<\0") || bytes.starts_with(b"\0<");
    let has_bom = encoding_rs::Encoding::for_bom(bytes).is_some();
    let text = if bytes.starts_with(b"<\0") {
        encoding_rs::UTF_16LE.decode_without_bom_handling(bytes).0.into_owned()
    } else if bytes.starts_with(b"\0<") {
        encoding_rs::UTF_16BE.decode_without_bom_handling(bytes).0.into_owned()
    } else {
        decode_markup(bytes)
    };
    if let Ok(root) = dom::parse_xhtml(&text) {
        return Some(Some(root));
    }
    let lower = text.to_ascii_lowercase();
    let has_tag = [
        "<!doctype", "<?xml", "<html", "<body", "<head", "<div", "<p>", "<p ", "<span",
        "<h1", "<h2", "<h3", "<svg", "<section", "<article", "<img", "<br",
    ]
    .iter()
    .any(|tag| lower.contains(tag));
    let sample = &bytes[..bytes.len().min(4096)];
    let binary_controls = if utf16_no_bom || has_bom {
        text.chars()
            .take(4096)
            .filter(|&c| matches!(c, '\0'..='\x08' | '\x0b' | '\x0c' | '\x0e'..='\x1f'))
            .count()
    } else {
        sample.iter().filter(|&&b| matches!(b, 0x00..=0x08 | 0x0b | 0x0c | 0x0e..=0x1f)).count()
    };
    let total = sample.len().max(1);
    let encrypted = if has_tag {
        binary_controls * 20 > total
    } else if binary_controls * 50 > total {
        true
    } else {
        flagged && std::str::from_utf8(bytes).is_err()
    };
    if encrypted { None } else { Some(None) }
}

fn is_encrypted_markup(bytes: &[u8], flagged: bool) -> bool {
    check_markup_or_parse(bytes, flagged).is_none()
}

// ---------------------------------------------------------------------------------------------
// Reading

pub fn read(path: &Path) -> Result<Book> {
    let mut archive = Archive::open(path)?;
    let mut encryption = read_encryption(&mut archive)?;
    let opf = match find_package(&mut archive) {
        Ok(p) => p,
        Err(_) if encryption.drm_marked => return Err(CoreError::Protected),
        Err(e) => return Err(e),
    };
    let opf_bytes = archive.read(&opf)?;
    let opf_flagged = encryption.drm_marked || matches!(encryption.entries.get(&opf), Some(None));
    let mut package = match parse_package(&decode_markup(&opf_bytes), &opf) {
        Ok(p) => p,
        Err(_) if encryption.drm_marked || is_encrypted_markup(&opf_bytes, opf_flagged) => {
            return Err(CoreError::Protected);
        }
        Err(e) => return Err(e),
    };
    encryption.set_keys(&package);
    for item in package.manifest.values_mut() {
        if let Some(name) = archive.name(&item.path) {
            item.path = name.to_string();
        }
    }
    let package_dir = dir_of(&opf);
    let toc = read_toc(&mut archive, &package);
    let (docs, styles) = read_docs(&mut archive, &package, &package_dir, &encryption)?;
    if docs.is_empty() {
        if encryption.drm_marked {
            return Err(CoreError::Protected);
        }
        return Err(CoreError::bad_book("no readable content"));
    }

    let pieces = cut(&docs, &toc);
    let mut a = assemble(pieces, &docs, &toc);
    split_large(&mut a);
    if a.sections.is_empty() {
        if encryption.drm_marked {
            return Err(CoreError::Protected);
        }
        return Err(CoreError::bad_book("no readable content"));
    }
    let targets = collect_targets(&mut a.sections, &docs);
    let doc_sections: HashMap<String, u32> =
        a.doc_sections.iter().map(|(d, s)| (docs[*d].path.clone(), *s)).collect();
    let toc = final_toc(&toc, &docs, &a, &targets, &doc_sections);

    let mut sample = String::new();
    for s in a.sections.iter().filter(|s| s.kind == Kind::Text) {
        sample.push_str(&plain_text(&s.body));
        if sample.len() > 100_000 {
            break;
        }
    }
    let language = text::refine_language(package.language.as_deref(), &sample);
    let linear_images = a.sections.iter().filter(|s| s.linear && s.kind == Kind::Image).count();
    let linear_text = a.sections.iter().filter(|s| s.linear && s.kind == Kind::Text).count();
    let image_book = linear_text == 0 || (linear_images >= 4 && linear_images > linear_text * 2);
    let start = if image_book {
        a.sections.iter().position(|s| s.linear).unwrap_or(0) as u32
    } else {
        a.sections.iter().position(|s| s.linear && s.kind == Kind::Text).unwrap_or(0) as u32
    };
    let cover = resolve_cover(&package, &docs, &a.sections, &mut archive);
    let title = package.title.or_else(|| a.sections.get(start as usize).and_then(|s| s.title.clone()));
    let vertical = package.page_progression_rtl || detect_vertical_from_styles(&a.sections, &styles, &mut archive);

    Ok(Book {
        title,
        authors: package.authors,
        language,
        isbn: package.isbn,
        cover,
        sections: a.sections,
        toc,
        start,
        vertical,
        archive,
        styles,
        targets,
        doc_sections,
        encryption,
    })
}

// ---------------------------------------------------------------------------------------------
// Package

/// An ISBN in any of its spellings (`urn:isbn:978-7-…`, ten digits), as 13 digits, if its check
/// digit is right: identifiers are often UUIDs or shop numbers that only look like one.
pub(crate) fn isbn13(text: &str) -> Option<String> {
    let t = text.trim();
    let t = t.rsplit_once(':').map_or(t, |(_, v)| v);
    let chars: Vec<char> = t.chars().filter(|c| !matches!(c, '-' | ' ')).collect();
    let digit = |c: &char| c.to_digit(10);
    match chars.len() {
        13 => {
            let d: Vec<u32> = chars.iter().map(digit).collect::<Option<_>>()?;
            let sum: u32 = d.iter().enumerate().map(|(i, v)| if i % 2 == 0 { *v } else { v * 3 }).sum();
            (sum.is_multiple_of(10) && (d[..3] == [9, 7, 8] || d[..3] == [9, 7, 9])).then(|| chars.iter().collect())
        }
        10 => {
            let mut d: Vec<u32> = chars[..9].iter().map(digit).collect::<Option<_>>()?;
            let last = if matches!(chars[9], 'x' | 'X') { 10 } else { digit(&chars[9])? };
            let sum: u32 = d.iter().enumerate().map(|(i, v)| (10 - i as u32) * v).sum::<u32>() + last;
            if !sum.is_multiple_of(11) {
                return None;
            }
            let mut full = vec![9, 7, 8];
            full.append(&mut d);
            let check = (10 - full.iter().enumerate().map(|(i, v)| if i % 2 == 0 { *v } else { v * 3 }).sum::<u32>() % 10) % 10;
            full.push(check);
            Some(full.iter().map(|v| char::from_digit(*v, 10).unwrap_or('0')).collect())
        }
        _ => None,
    }
}

struct Item {
    path: String,
    media_type: String,
    properties: Vec<String>,
}

struct Package {
    title: Option<String>,
    authors: Vec<String>,
    language: Option<String>,
    isbn: Option<String>,
    uid: Option<String>,
    identifiers: Vec<String>,
    manifest: HashMap<String, Item>,
    spine: Vec<(String, bool)>,
    page_progression_rtl: bool,
    nav: Option<String>,
    ncx: Option<String>,
    /// Candidate archive paths for the cover (image, SVG, or XHTML cover page), in priority order.
    cover_candidates: Vec<String>,
}

fn find_package(archive: &mut Archive) -> Result<String> {
    if archive.name("META-INF/container.xml").is_some()
        && let Ok(bytes) = archive.read("META-INF/container.xml")
    {
        let text = decode_markup(&bytes);
        if let Ok(root) = dom::parse_xml_lenient(&text, "container") {
            let mut files = Vec::new();
            root.find_all(&|e| e.name.eq_ignore_ascii_case("rootfile"), &mut files);
            let opf = files
                .iter()
                .filter(|e| attr_ci(e, "media-type").is_none_or(|m| m.to_ascii_lowercase().contains("oebps-package")))
                .filter_map(|e| attr_ci(e, "full-path"))
                .find_map(|p| archive.name(&join("", p)).map(str::to_string));
            if let Some(opf) = opf {
                return Ok(opf);
            }
        }
    }
    archive
        .order
        .iter()
        .find(|n| n.to_lowercase().ends_with(".opf"))
        .cloned()
        .ok_or_else(|| CoreError::bad_book("not an EPUB file"))
}

/// 简介: the book's own description (`dc:description`), its markup taken out. Read from the
/// kept original when asked for, so books imported before it was wanted have one too.
pub fn description(path: &Path) -> Result<Option<String>> {
    let opf_bytes = if let Some(res) = with_cached_epub(path, |entry| -> Result<Vec<u8>> {
        let opf = find_package(&mut entry.archive)?;
        entry.archive.read(&opf)
    }) {
        res?
    } else {
        let mut archive = Archive::open(path)?;
        let opf = find_package(&mut archive)?;
        archive.read(&opf)?
    };
    let root = dom::parse_xml_lenient(&decode_markup(&opf_bytes), "package").map_err(CoreError::bad_book)?;
    let Some(metadata) = root.find(&|e| e.name.eq_ignore_ascii_case("metadata")) else { return Ok(None) };
    let Some(el) = metadata.find(&|e| e.name == "description") else { return Ok(None) };
    let raw = el.text_content();
    // Often escaped HTML inside: drop the tags, keep paragraph breaks.
    let mut text = String::new();
    let mut in_tag = false;
    let mut tag = String::new();
    for c in raw.chars() {
        match c {
            '<' => {
                in_tag = true;
                tag.clear();
            }
            '>' if in_tag => {
                in_tag = false;
                let t = tag.trim_start_matches('/').to_ascii_lowercase();
                if t.starts_with('p') || t.starts_with("br") || t.starts_with("div") {
                    text.push('\n');
                }
            }
            _ if in_tag => tag.push(c),
            _ => text.push(c),
        }
    }
    let text = text.replace("&nbsp;", " ").replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"");
    let paragraphs: Vec<String> = text.split('\n').map(collapse).filter(|p| !p.is_empty()).collect();
    Ok(Some(paragraphs.join("\n")).filter(|t| !t.is_empty()))
}

fn collapse(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn parse_package(text: &str, opf: &str) -> Result<Package> {
    let root = dom::parse_xml_lenient(text, "package").map_err(CoreError::bad_book)?;
    let base = dir_of(opf);
    let metadata = root.find(&|e| e.name.eq_ignore_ascii_case("metadata"));
    let mut metas = Vec::new();
    if let Some(m) = metadata {
        m.find_all(&|e| e.name == "meta", &mut metas);
    }
    let field = |name: &str| -> Option<String> {
        let el = metadata?.find(&|e| e.name == name)?;
        Some(collapse(&el.text_content())).filter(|t| !t.is_empty())
    };

    let mut creators: Vec<(String, Option<String>)> = Vec::new();
    if let Some(m) = metadata {
        let mut nodes = Vec::new();
        m.find_all(&|e| e.name == "creator", &mut nodes);
        for e in nodes {
            let name = collapse(&e.text_content());
            if name.is_empty() {
                continue;
            }
            // EPUB 2 puts the role on the element, EPUB 3 in a <meta refines="#id">.
            let role = e.attr("opf:role").map(str::to_string).or_else(|| {
                let id = e.attr("id")?;
                metas.iter().find_map(|meta| {
                    let about = meta.attr("refines")?.strip_prefix('#')?;
                    (about == id && meta.attr("property") == Some("role")).then(|| meta.text_content())
                })
            });
            creators.push((name, role));
        }
    }
    let mut authors: Vec<String> = creators
        .iter()
        .filter(|(_, role)| role.as_deref().is_some_and(|r| r.trim() == "aut"))
        .map(|(name, _)| name.clone())
        .collect();
    if authors.is_empty() {
        authors = creators.into_iter().map(|(name, _)| name).collect();
    }

    let mut isbn = None;
    let mut uid = None;
    let mut identifiers = Vec::new();
    let uid_id = root.attr("unique-identifier");
    if let Some(m) = metadata {
        let mut nodes = Vec::new();
        m.find_all(&|e| e.name == "identifier", &mut nodes);
        isbn = nodes.iter().find_map(|e| isbn13(&e.text_content()));
        for e in &nodes {
            let text = e.text_content();
            let trimmed = text.trim();
            if trimmed.is_empty() {
                continue;
            }
            if uid.is_none() && uid_id.is_some_and(|id| e.attr("id") == Some(id)) {
                uid = Some(trimmed.to_string());
            }
            identifiers.push(trimmed.to_string());
        }
        if uid.is_none() {
            uid = identifiers.first().cloned();
        }
    }

    let manifest_el = root
        .find(&|e| e.name.eq_ignore_ascii_case("manifest"))
        .ok_or_else(|| CoreError::bad_book("no manifest"))?;
    let mut manifest = HashMap::new();
    let mut manifest_items = Vec::new();
    manifest_el.find_all(&|e| e.name.eq_ignore_ascii_case("item"), &mut manifest_items);
    for item in manifest_items {
        let (Some(id), Some(href)) = (attr_ci(item, "id"), attr_ci(item, "href")) else { continue };
        let Some((path, _)) = resolve(&format!("{base}/package"), href) else { continue };
        manifest.insert(
            id.to_string(),
            Item {
                path,
                media_type: attr_ci(item, "media-type").unwrap_or_default().to_ascii_lowercase(),
                properties: attr_ci(item, "properties").unwrap_or_default().split_whitespace().map(str::to_string).collect(),
            },
        );
    }

    let spine_el = root.find(&|e| e.name.eq_ignore_ascii_case("spine"));
    let page_progression_rtl = spine_el
        .and_then(|s| attr_ci(s, "page-progression-direction"))
        .is_some_and(|v| v.trim().eq_ignore_ascii_case("rtl"));
    let mut spine_refs = Vec::new();
    if let Some(s) = spine_el {
        s.find_all(&|e| e.name.eq_ignore_ascii_case("itemref"), &mut spine_refs);
    }
    let spine = spine_refs
        .into_iter()
        .filter_map(|e| Some((attr_ci(e, "idref")?.to_string(), !attr_ci(e, "linear").is_some_and(|v| v.eq_ignore_ascii_case("no")))))
        .collect();
    let nav = manifest.values().find(|i| i.properties.iter().any(|p| p.eq_ignore_ascii_case("nav"))).map(|i| i.path.clone());
    let ncx = spine_el
        .and_then(|s| attr_ci(s, "toc"))
        .and_then(|id| manifest.get(id).or_else(|| manifest.iter().find(|(k, _)| k.eq_ignore_ascii_case(id)).map(|(_, v)| v)))
        .or_else(|| manifest.values().find(|i| i.media_type == "application/x-dtbncx+xml"))
        .map(|i| i.path.clone());

    let mut cover_candidates: Vec<String> = Vec::new();
    let mut push_candidate = |p: String| {
        if !p.is_empty() && !cover_candidates.iter().any(|x| x.eq_ignore_ascii_case(&p)) {
            cover_candidates.push(p);
        }
    };
    // 1. EPUB 3 manifest `properties="cover-image"`.
    for item in manifest.values().filter(|i| i.properties.iter().any(|p| p.eq_ignore_ascii_case("cover-image"))) {
        push_candidate(item.path.clone());
    }
    // 2. EPUB 2 `<meta name="cover" content="..."/>` (accepts manifest id, case-insensitive id, or href/path).
    for meta in metas.iter().filter(|e| attr_ci(e, "name").is_some_and(|n| n.eq_ignore_ascii_case("cover"))) {
        let Some(raw) = attr_ci(meta, "content").map(str::trim).filter(|s| !s.is_empty()) else { continue };
        if let Some(item) = manifest.get(raw)
            .or_else(|| manifest.iter().find(|(k, _)| k.eq_ignore_ascii_case(raw)).map(|(_, v)| v))
        {
            push_candidate(item.path.clone());
            continue;
        }
        if let Some((resolved, _)) = resolve(&format!("{base}/package"), raw) {
            if let Some(item) = manifest.values().find(|i| {
                i.path.eq_ignore_ascii_case(&resolved)
                    || i.path.eq_ignore_ascii_case(raw)
                    || i.path.rsplit('/').next().is_some_and(|f| f.eq_ignore_ascii_case(raw))
            }) {
                push_candidate(item.path.clone());
            } else {
                push_candidate(resolved);
            }
        }
    }
    // 3. EPUB 2 `<guide><reference type="cover" href="..."/>`.
    if let Some(guide) = root.child_elements().find(|e| e.name.eq_ignore_ascii_case("guide")) {
        for r in guide.child_elements().filter(|e| e.name.eq_ignore_ascii_case("reference")) {
            if attr_ci(r, "type").is_some_and(|t| t.eq_ignore_ascii_case("cover"))
                && let Some(href) = attr_ci(r, "href")
                && let Some((resolved, _)) = resolve(&format!("{base}/package"), href)
            {
                push_candidate(resolved);
            }
        }
    }
    // 4. Manifest items named `cover` / `cover-image` by id or filename stem.
    for (id, item) in &manifest {
        let stem = item.path.rsplit('/').next().unwrap_or(&item.path).split('.').next().unwrap_or("");
        if id.eq_ignore_ascii_case("cover")
            || id.eq_ignore_ascii_case("cover-image")
            || id.eq_ignore_ascii_case("cover_image")
            || stem.eq_ignore_ascii_case("cover")
        {
            push_candidate(item.path.clone());
        }
    }

    Ok(Package {
        title: field("title"),
        authors,
        language: field("language"),
        isbn,
        uid,
        identifiers,
        manifest,
        spine,
        page_progression_rtl,
        nav,
        ncx,
        cover_candidates,
    })
}

/// Detects whether an already-imported EPUB declares vertical right-to-left reading
/// (`<spine page-progression-direction="rtl">` or root/body `writing-mode: vertical-rl`).
pub fn detect_vertical(path: &Path) -> bool {
    let check = |archive: &mut Archive| -> bool {
        let Ok(opf) = find_package(archive) else { return false };
        let Ok(opf_bytes) = archive.read(&opf) else { return false };
        let Ok(root) = dom::parse_xml(&decode_markup(&opf_bytes)) else { return false };
        if let Some(spine) = root.child_elements().find(|e| e.name == "spine")
            && spine.attr("page-progression-direction").is_some_and(|v| v.trim().eq_ignore_ascii_case("rtl"))
        {
            return true;
        }
        let empty = HashSet::new();
        for name in archive.order.clone() {
            if !name.to_ascii_lowercase().ends_with(".css") {
                continue;
            }
            if let Ok(bytes) = archive.read(&name) {
                let css = String::from_utf8_lossy(&bytes);
                if css_declares_root_vertical(&css, &empty) {
                    return true;
                }
            }
        }
        false
    };
    if let Some(res) = with_cached_epub(path, |entry| check(&mut entry.archive)) {
        return res;
    }
    Archive::open(path).map(|mut a| check(&mut a)).unwrap_or(false)
}

/// Returns the resolved archive paths of all `<spine>` items in exact OPF reading order
/// (matching KOReader/CREngine's 1-based `DocFragment[N]` indexing where `N = index + 1`).
pub(crate) fn spine_document_paths(path: &Path) -> Vec<String> {
    let read_paths = |archive: &mut Archive| -> Vec<String> {
        let Ok(opf) = find_package(archive) else { return Vec::new() };
        let Ok(opf_bytes) = archive.read_direct(&opf) else { return Vec::new() };
        let Ok(package) = parse_package(&decode_markup(&opf_bytes), &opf) else { return Vec::new() };
        package
            .spine
            .iter()
            .filter_map(|(idref, _)| {
                let item = package.manifest.get(idref)?;
                let resolved = archive.name(&item.path).unwrap_or(&item.path);
                Some(resolved.to_string())
            })
            .collect()
    };
    if let Some(paths) = with_cached_epub(path, |entry| read_paths(&mut entry.archive)) {
        return paths;
    }
    Archive::open(path).map(|mut a| read_paths(&mut a)).unwrap_or_default()
}

/// Parses one raw EPUB spine XHTML/HTML document into an owned `dom::Element` tree (`<html>` root)
/// preserving the original sibling structure for CREngine XPointer generation and resolution.
pub(crate) fn read_spine_dom(path: &Path, spine_path: &str) -> Option<dom::Element> {
    let read_dom = |archive: &mut Archive| -> Option<dom::Element> {
        let bytes = archive.read_direct(spine_path).ok()?;
        let text = decode_markup(&bytes);
        Some(dom::parse_markup(&text))
    };
    if let Some(res) = with_cached_epub(path, |entry| read_dom(&mut entry.archive)) {
        return res;
    }
    Archive::open(path).ok().and_then(|mut a| read_dom(&mut a))
}

fn detect_vertical_from_styles(sections: &[Section], inline: &[(String, String)], archive: &mut Archive) -> bool {
    let mut body_classes: HashSet<&str> = HashSet::new();
    let mut style_paths: HashSet<&str> = HashSet::new();
    for s in sections.iter().filter(|s| s.linear && s.kind == Kind::Text) {
        if let Some(cls) = s.body_class.as_deref() {
            for c in cls.split_ascii_whitespace() {
                if !c.is_empty() {
                    body_classes.insert(c);
                }
            }
        }
        for st in &s.styles {
            style_paths.insert(st.as_str());
        }
    }
    let inline_map: HashMap<&str, &str> = inline.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
    for path in style_paths {
        if let Some(css) = inline_map.get(path) {
            if css_declares_root_vertical(css, &body_classes) {
                return true;
            }
            continue;
        }
        if let Ok(bytes) = archive.read(path) {
            let css = String::from_utf8_lossy(&bytes);
            if css_declares_root_vertical(&css, &body_classes) {
                return true;
            }
        }
    }
    false
}

fn css_declares_root_vertical(css: &str, body_classes: &HashSet<&str>) -> bool {
    static COMMENTS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)/\*.*?\*/").unwrap());
    static VERTICAL_DECL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)(?:^|[;{\s])(?:-(?:epub|webkit)-)?writing-mode\s*:\s*vertical-rl\b").unwrap()
    });
    let stripped = COMMENTS.replace_all(css, "");
    for block in stripped.split('}') {
        let Some((selectors, decls)) = block.rsplit_once('{') else { continue };
        if !VERTICAL_DECL.is_match(decls) {
            continue;
        }
        for sel in selectors.split(',') {
            let s = sel.trim();
            if s.is_empty() || s.starts_with('@') {
                continue;
            }
            // Match root/html/body selectors (e.g. `html`, `body`, `:root`, `html.vrtl`, `body.vrtl`)
            // or a standalone `.class` present on `<body class="...">`.
            let last_part = s.split_whitespace().last().unwrap_or(s);
            let head = last_part.split(['.', '#', ':', '[']).next().unwrap_or("");
            if head.eq_ignore_ascii_case("html")
                || head.eq_ignore_ascii_case("body")
                || last_part.eq_ignore_ascii_case(":root")
            {
                return true;
            }
            if let Some(cls) = last_part.strip_prefix('.')
                && !cls.contains(['.', '#', ':', '['])
                && body_classes.contains(cls)
            {
                return true;
            }
        }
    }
    false
}

fn is_raster_image_bytes(bytes: &[u8]) -> bool {
    bytes.starts_with(&[0xFF, 0xD8, 0xFF])
        || bytes.starts_with(&[0x89, b'P', b'N', b'G'])
        || bytes.starts_with(b"GIF8")
        || bytes.starts_with(b"BM")
        || (bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP")
        || (bytes.len() >= 12 && &bytes[4..8] == b"ftyp" && (&bytes[8..12] == b"avif" || &bytes[8..12] == b"avis"))
}

fn is_markup_or_svg(path: &str, media_type: Option<&str>) -> bool {
    let lower = path.to_ascii_lowercase();
    if let Some(m) = media_type
        && (m.contains("html") || m.contains("svg") || m.ends_with("+xml"))
    {
        return true;
    }
    [".xhtml", ".html", ".htm", ".svg", ".xml"].iter().any(|ext| lower.ends_with(ext))
}

fn first_image_hrefs(el: &Element, out: &mut Vec<String>) {
    if el.is("img") {
        if let Some(src) = el.attr("src").map(str::trim).filter(|s| !s.is_empty() && !s.starts_with("data:")) {
            out.push(src.to_string());
        }
    } else if el.ns == Ns::Svg && el.name == "image" {
        for attr in ["href", "xlink:href"] {
            if let Some(src) = el.attr(attr).map(str::trim).filter(|s| !s.is_empty() && !s.starts_with("data:")) {
                out.push(src.to_string());
                break;
            }
        }
    }
    for child in el.child_elements() {
        first_image_hrefs(child, out);
    }
}

fn resolve_raster_candidate(path: &str, package: &Package, archive: &mut Archive, depth: u8) -> Option<String> {
    if depth > 2 {
        return None;
    }
    let name = archive.name(path)?.to_string();
    let media_type = package
        .manifest
        .values()
        .find(|i| i.path.eq_ignore_ascii_case(&name))
        .map(|i| i.media_type.as_str());
    let bytes = archive.read_direct(&name).ok()?;
    if is_raster_image_bytes(&bytes) {
        return Some(name);
    }
    if is_markup_or_svg(&name, media_type) {
        let root = dom::parse_markup(&decode_markup(&bytes));
        let mut refs = Vec::new();
        first_image_hrefs(&root, &mut refs);
        for href in refs {
            let Some((resolved, _)) = resolve(&name, &href) else { continue };
            if let Some(found) = resolve_raster_candidate(&resolved, package, archive, depth + 1) {
                return Some(found);
            }
        }
    }
    None
}

fn nav_landmark_cover(package: &Package, archive: &mut Archive) -> Option<String> {
    let nav_path = package.nav.as_deref()?;
    let bytes = archive.read_direct(nav_path).ok()?;
    let root = dom::parse_markup(&decode_markup(&bytes));
    let landmarks = root.find(&|e| e.is("nav") && e.has_epub_type("landmarks"))?;
    let a = landmarks.find(&|e| e.is("a") && e.has_epub_type("cover"))?;
    let href = a.attr("href")?;
    let (resolved, _) = resolve(nav_path, href)?;
    Some(resolved)
}

fn resolve_cover(package: &Package, docs: &[Doc], sections: &[Section], archive: &mut Archive) -> Option<String> {
    for candidate in &package.cover_candidates {
        if let Some(found) = resolve_raster_candidate(candidate, package, archive, 0) {
            return Some(found);
        }
    }
    if let Some(landmark) = nav_landmark_cover(package, archive)
        && let Some(found) = resolve_raster_candidate(&landmark, package, archive, 0)
    {
        return Some(found);
    }
    // Final fallback: if the first spine page is a cover/image page (or has very little text),
    // pick the first raster image embedded in it (matches Apple Books / Calibre / Moon+).
    if let Some(first) = docs.first() {
        let cover_like = sections.first().is_some_and(|s| s.kind == Kind::Image)
            || first.chars <= 100
            || first.path.to_ascii_lowercase().contains("cover");
        if cover_like {
            let mut refs = Vec::new();
            first_image_hrefs(&first.body, &mut refs);
            for href in refs {
                // `prepare()` already rewrote doc-relative refs to archive-absolute `/path`.
                let cleaned = href.trim_start_matches('/');
                if let Some(found) = resolve_raster_candidate(cleaned, package, archive, 0) {
                    return Some(found);
                }
            }
        }
    }
    None
}

// ---------------------------------------------------------------------------------------------
// Table of contents

#[derive(Clone, Debug)]
struct RawToc {
    title: String,
    depth: u16,
    path: String,
    fragment: Option<String>,
}

fn read_toc(archive: &mut Archive, package: &Package) -> Vec<RawToc> {
    let mut out = Vec::new();
    if let Some(nav) = &package.nav
        && let Ok(bytes) = archive.read(nav) {
            out = parse_nav(&decode_markup(&bytes), nav);
        }
    if out.is_empty()
        && let Some(ncx) = &package.ncx
            && let Ok(bytes) = archive.read(ncx) {
                out = parse_ncx(&decode_markup(&bytes), ncx);
            }
    for e in &mut out {
        e.title = clean_title(&e.title);
        if let Some(name) = archive.name(&e.path) {
            e.path = name.to_string();
        }
    }
    out
}

fn parse_nav(text: &str, path: &str) -> Vec<RawToc> {
    let root = dom::parse_markup(text);
    let nav = root
        .find(&|e| e.is("nav") && e.has_epub_type("toc"))
        .or_else(|| root.find(&|e| e.is("nav") && !e.has_epub_type("landmarks") && !e.has_epub_type("page-list")));
    let mut out = Vec::new();
    if let Some(list) = nav.and_then(|n| n.find(&|e| e.is("ol") || e.is("ul"))) {
        nav_list(list, 0, path, &mut out);
    }
    out
}

fn nav_list(list: &Element, depth: u16, path: &str, out: &mut Vec<RawToc>) {
    for li in list.child_elements().filter(|e| e.is("li")) {
        let mut child_depth = depth;
        if let Some(label) = li.child_elements().find(|e| e.is("a") || e.is("span"))
            && let Some((target, fragment)) = label.attr("href").and_then(|h| resolve(path, h))
        {
            out.push(RawToc { title: plain_text(label), depth, path: target, fragment });
            child_depth = depth + 1;
        }
        for sub in li.child_elements().filter(|e| e.is("ol") || e.is("ul")) {
            nav_list(sub, child_depth, path, out);
        }
    }
}

fn parse_ncx(text: &str, path: &str) -> Vec<RawToc> {
    let Ok(root) = dom::parse_xml(text) else { return Vec::new() };
    let mut out = Vec::new();
    if let Some(map) = root.find(&|e| e.name == "navmap") {
        for point in map.child_elements().filter(|e| e.name == "navpoint") {
            ncx_point(point, 0, path, &mut out);
        }
    }
    out
}

fn ncx_point(point: &Element, depth: u16, path: &str, out: &mut Vec<RawToc>) {
    let title = point
        .child_elements()
        .find(|e| e.name == "navlabel")
        .map(|l| collapse(&l.text_content()))
        .unwrap_or_default();
    let target = point.child_elements().find(|e| e.name == "content").and_then(|e| e.attr("src")).and_then(|s| resolve(path, s));
    let child_depth = if let Some((p, fragment)) = target {
        out.push(RawToc { title, depth, path: p, fragment });
        depth + 1
    } else {
        depth
    };
    for sub in point.child_elements().filter(|e| e.name == "navpoint") {
        ncx_point(sub, child_depth, path, out);
    }
}

/// Gutenberg's labels carry illustration captions ("I hope Mr. Bingley will like it. CHAPTER
/// II.") and run words together ("CHAPTERXXVII.").
fn clean_title(title: &str) -> String {
    static LABEL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\b(chapter|book|part|volume|canto)\s*([0-9]+|[ivxlcdm]+)\b[\s.:]*$").unwrap()
    });
    let title = collapse(title);
    let mut out = title.as_str();
    if let Some(m) = LABEL.find(&title) {
        let prefix = title[..m.start()].trim_end();
        if prefix.ends_with(['.', '!', '?', '”', '"', '’']) {
            out = &title[m.start()..];
        }
    }
    let out = LABEL.replace(out, |c: &regex::Captures| format!("{} {}", &c[1], &c[2]));
    let out = out.trim().to_string();
    if out.is_empty() { title } else { out }
}

// ---------------------------------------------------------------------------------------------
// Documents

struct Doc {
    path: String,
    body: Element,
    styles: Vec<String>,
    lang: Option<String>,
    body_class: Option<String>,
    linear: bool,
    chars: usize,
    /// Hard-wrapped text in a few huge blocks: rebuilt with the plain-text rules.
    text_dump: bool,
}

fn read_docs(
    archive: &mut Archive,
    package: &Package,
    package_dir: &str,
    encryption: &Encryption,
) -> Result<(Vec<Doc>, Vec<(String, String)>)> {
    let mut docs = Vec::new();
    let mut inline = Vec::new();
    let mut seen = HashSet::new();
    let mut encrypted_docs = 0usize;
    for (idref, linear) in &package.spine {
        let Some(item) = package
            .manifest
            .get(idref)
            .or_else(|| package.manifest.iter().find(|(k, _)| k.eq_ignore_ascii_case(idref)).map(|(_, v)| v))
        else {
            continue;
        };
        if !seen.insert(item.path.clone()) {
            continue;
        }
        let media = item.media_type.as_str();
        let lower = item.path.to_lowercase();
        let markup = media.contains("html")
            || media.contains("svg")
            || media.ends_with("+xml") && !media.contains("ncx")
            || [".xhtml", ".html", ".htm", ".svg"].iter().any(|ext| lower.ends_with(ext));
        let mut doc = if media.starts_with("image/") && !media.contains("svg") {
            let img = Element::new("img").with_attr("src", format!("/{}", item.path)).with_attr("alt", "");
            Doc {
                path: item.path.clone(),
                body: Element::new("body").with_child(Element::new("div").with_attr("class", "yy-image").with_child(img)),
                styles: Vec::new(),
                lang: None,
                body_class: None,
                linear: *linear,
                chars: 0,
                text_dump: false,
            }
        } else if markup {
            let bytes = match archive.read(&item.path) {
                Ok(b) => b,
                Err(CoreError::NotFound { .. }) => continue,
                Err(e) => return Err(e),
            };
            let flagged = encryption.drm_marked || matches!(encryption.entries.get(&item.path), Some(None));
            let Some(parsed_root) = check_markup_or_parse(&bytes, flagged) else {
                encrypted_docs += 1;
                continue;
            };
            read_document(&bytes, parsed_root, &item.path, package_dir, archive, *linear, docs.len(), &mut inline)
        } else {
            continue;
        };
        doc.styles = doc
            .styles
            .into_iter()
            .filter_map(|s| if s.starts_with("__styles/") { Some(s) } else { archive.name(&s).map(str::to_string) })
            .collect();
        docs.push(doc);
    }
    if docs.is_empty() && encrypted_docs == 0 {
        let fallback_paths: Vec<String> = archive
            .order
            .iter()
            .filter(|name| {
                let lower = name.to_ascii_lowercase();
                [".xhtml", ".html", ".htm"].iter().any(|ext| lower.ends_with(ext))
                    && !lower.starts_with("meta-inf/")
                    && !lower.starts_with("__macosx/")
            })
            .cloned()
            .collect();
        for path in fallback_paths {
            if !seen.insert(path.clone()) {
                continue;
            }
            let Ok(bytes) = archive.read(&path) else { continue };
            let flagged = encryption.drm_marked || matches!(encryption.entries.get(&path), Some(None));
            let Some(parsed_root) = check_markup_or_parse(&bytes, flagged) else {
                encrypted_docs += 1;
                continue;
            };
            let mut doc = read_document(&bytes, parsed_root, &path, package_dir, archive, true, docs.len(), &mut inline);
            doc.styles = doc
                .styles
                .into_iter()
                .filter_map(|s| if s.starts_with("__styles/") { Some(s) } else { archive.name(&s).map(str::to_string) })
                .collect();
            docs.push(doc);
        }
    }
    let text_docs = docs.iter().filter(|d| d.chars > 0).count();
    if encrypted_docs > 0 && (encryption.drm_marked || text_docs == 0) {
        return Err(CoreError::Protected);
    }
    Ok((docs, inline))
}

fn read_document(
    bytes: &[u8],
    parsed_root: Option<Element>,
    path: &str,
    package_dir: &str,
    archive: &Archive,
    linear: bool,
    index: usize,
    inline: &mut Vec<(String, String)>,
) -> Doc {
    let root = parsed_root.unwrap_or_else(|| dom::parse_markup(&decode_markup(bytes)));
    let mut styles = Vec::new();
    if let Some(head) = root.first_child("head") {
        for e in head.child_elements() {
            if e.is("link") {
                let rel = e.attr("rel").unwrap_or_default().to_ascii_lowercase();
                let stylesheet = rel.split_ascii_whitespace().any(|r| r == "stylesheet") && !rel.contains("alternate");
                if let Some((css, _)) = e.attr("href").filter(|_| stylesheet).and_then(|h| resolve(path, h))
                    && !styles.contains(&css) {
                        styles.push(css);
                    }
            } else if e.is("style") {
                let css = rebase_css(&e.text_content(), &dir_of(path));
                if css.trim().is_empty() {
                    continue;
                }
                let name = format!("__styles/{}.css", &blake3::hash(css.as_bytes()).to_hex()[..16]);
                if !inline.iter().any(|(n, _)| *n == name) {
                    inline.push((name.clone(), css));
                }
                styles.push(name);
            }
        }
    }
    let mut body = match root.first_child("body") {
        Some(b) => b.clone(),
        // An SVG page, or a fragment without <body>.
        None => {
            let mut body = Element::new("body");
            if root.is("html") {
                body.children = root.children.iter().filter(|n| n.as_element().is_none_or(|e| !e.is("head"))).cloned().collect();
            } else {
                body.children.push(Node::Element(root.clone()));
            }
            body
        }
    };
    prepare(&mut body, path, package_dir, archive, index);
    let lang = ["lang", "xml:lang"]
        .iter()
        .find_map(|a| root.attr(a).or_else(|| body.attr(a)))
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(normalize_lang);
    let chars = count_chars(&body.children);
    let text_dump = is_text_dump(&body, chars - boilerplate_chars(&body.children));
    Doc { path: path.to_string(), body_class: body.attr("class").map(str::to_string), body, styles, lang, linear, chars, text_dump }
}

fn first_srcset_url(srcset: &str) -> Option<String> {
    for candidate in srcset.split(',') {
        let url = candidate.split_whitespace().next().unwrap_or("").trim();
        if !url.is_empty() {
            return Some(url.to_string());
        }
    }
    None
}

fn is_placeholder_src(src: Option<&str>) -> bool {
    let Some(s) = src.map(str::trim) else { return true };
    if s.is_empty() || s == "#" || s.eq_ignore_ascii_case("about:blank") {
        return true;
    }
    // 1x1 transparent GIF/PNG data URIs used as lazy-load placeholders in web-scraped EPUBs.
    let lower = s.to_ascii_lowercase();
    lower.starts_with("data:image/gif;base64,r0lgodlhaqab") || lower.starts_with("data:image/svg+xml") && s.len() < 160
}

fn promote_lazy_img_src(img: &mut Element) {
    if !is_placeholder_src(img.attr("src")) {
        return;
    }
    for attr in ["data-src", "data-original", "data-actualsrc", "data-lazy-src", "data-url"] {
        if let Some(v) = img.attr(attr).map(str::trim).filter(|s| !s.is_empty()).map(str::to_string) {
            img.set_attr("src", v);
            return;
        }
    }
    if let Some(url) = img.attr("srcset").and_then(first_srcset_url) {
        img.set_attr("src", url);
    }
}

/// Makes every link and resource reference archive-absolute (`/OEBPS/ch1.xhtml#n1`), so it can
/// be resolved however the document is cut up later, and tags elements that have an id.
fn prepare(el: &mut Element, doc: &str, package_dir: &str, archive: &Archive, index: usize) {
    // `<picture><source srcset="..."><img .../></picture>`: if `<img>` lacks a usable `src`, promote from `<source>`.
    if el.is("picture") {
        let fallback = el
            .child_elements()
            .filter(|c| c.is("source"))
            .find_map(|s| s.attr("srcset").and_then(first_srcset_url).or_else(|| s.attr("src").map(str::trim).filter(|v| !v.is_empty()).map(str::to_string)));
        if let Some(url) = fallback {
            for child in &mut el.children {
                if let Node::Element(img) = child
                    && img.is("img")
                    && is_placeholder_src(img.attr("src"))
                {
                    img.set_attr("src", url.clone());
                }
            }
        }
    }
    for child in &mut el.children {
        let Node::Element(e) = child else { continue };
        if e.is("a") && e.attr("id").is_none()
            && let Some(name) = e.remove_attr("name") {
                e.set_attr("id", name);
            }
        if e.attr("id").is_some() {
            e.set_attr(SRC_ATTR, index.to_string());
        }
        if e.is("img") {
            promote_lazy_img_src(e);
        }
        if e.is("a") || e.is("area") {
            if let Some((path, fragment)) = e.attr("href").and_then(|v| resolve(doc, v)) {
                let url = match fragment {
                    Some(f) => format!("/{path}#{f}"),
                    None => format!("/{path}"),
                };
                e.set_attr("href", url);
            }
        } else {
            let attrs: &[&str] = match (e.ns, e.name.as_str()) {
                (Ns::Html, "img" | "source") => &["src"],
                (Ns::Html, "video") => &["poster"],
                (Ns::Svg, "image") => &["href", "xlink:href"],
                _ => &[],
            };
            for attr in attrs {
                let resolved = e.attr(attr).and_then(|v| {
                    archive
                        .find_resource(doc, package_dir, v)
                        .map(|stored| format!("/{stored}"))
                        .or_else(|| resolve(doc, v).map(|(path, _)| format!("/{path}")))
                });
                if let Some(url) = resolved {
                    e.set_attr(attr, url);
                }
            }
        }
        prepare(e, doc, package_dir, archive, index);
    }
}

/// Inline styles are saved as files under `r/__styles/`; their relative URLs are rebased so
/// they still point where they did from the document.
fn rebase_css(css: &str, doc_dir: &str) -> String {
    static URL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"url\(\s*(?:"([^"]*)"|'([^']*)'|([^)"'\s]*))\s*\)|@import\s+(?:"([^"]*)"|'([^']*)')"#).unwrap()
    });
    URL.replace_all(css, |c: &regex::Captures| {
        let (value, import) = match (1..=5).find_map(|i| c.get(i).map(|m| (m.as_str(), i >= 4))) {
            Some(v) => v,
            None => return c[0].to_string(),
        };
        if value.is_empty() || value.starts_with(['#', '/']) || has_scheme(value) {
            return c[0].to_string();
        }
        let rebased = format!("../{}", encode_path(&join(doc_dir, value)));
        if import { format!("@import \"{rebased}\"") } else { format!("url(\"{rebased}\")") }
    })
    .into_owned()
}

/// Detects plain-text dumps wrapped inside a handful of huge `<p>`/`<div>` elements (such as
/// Project Gutenberg's 紅樓夢 #24264) where a single element contains multiple paragraphs separated
/// by blank lines or `\n　　`. Never triggers on normal HTML EPUBs that contain images, figures,
/// tables, multiple headings, or normal-length paragraphs (pretty-printed source newlines between
/// CJK characters are already cleaned cleanly by `normalize.rs` without discarding HTML).
fn is_text_dump(body: &Element, chars: usize) -> bool {
    if chars < 5_000 || has_rich_markup(body) {
        return false;
    }
    if max_leaf_block_chars(body) < 2_000 {
        return false;
    }
    let (mut blank_breaks, mut indent_breaks, mut cjk_breaks) = (0, 0, 0);
    count_breaks(body, &mut blank_breaks, &mut indent_breaks, &mut cjk_breaks);
    blank_breaks >= 3 || indent_breaks >= 5 || cjk_breaks * TEXT_DUMP_BREAK_CHARS >= chars
}

fn has_rich_markup(body: &Element) -> bool {
    fn walk(el: &Element, headings: &mut usize) -> bool {
        for child in &el.children {
            let Node::Element(e) = child else { continue };
            if is_boilerplate(e) {
                continue;
            }
            if is_media(e) || matches!(e.name.as_str(), "figure" | "table" | "picture") {
                return true;
            }
            if is_heading_element(e) {
                *headings += 1;
                if *headings >= 3 {
                    return true;
                }
            }
            if walk(e, headings) {
                return true;
            }
        }
        false
    }
    walk(body, &mut 0)
}

fn max_leaf_block_chars(el: &Element) -> usize {
    let mut best = 0usize;
    let mut direct_chars = 0usize;
    let mut has_child_block = false;
    for child in &el.children {
        match child {
            Node::Text(t) => direct_chars += t.chars().filter(|c| !c.is_whitespace()).count(),
            Node::Element(e) => {
                if is_boilerplate(e) || matches!(e.name.as_str(), "pre" | "code" | "style" | "script" | "rt" | "rp") {
                    continue;
                }
                if is_block(e) {
                    has_child_block = true;
                    best = best.max(max_leaf_block_chars(e));
                } else {
                    direct_chars += count_chars(&e.children);
                }
            }
        }
    }
    if !has_child_block || direct_chars > best {
        best = best.max(direct_chars);
    }
    best
}

fn count_breaks(el: &Element, blank_breaks: &mut usize, indent_breaks: &mut usize, cjk_breaks: &mut usize) {
    for child in &el.children {
        match child {
            Node::Text(t) => {
                let mut prev: Option<&str> = None;
                let mut blank = false;
                for line in t.split('\n') {
                    let trimmed = line.trim();
                    if trimmed.is_empty() {
                        blank = prev.is_some();
                        continue;
                    }
                    if let Some(p) = prev {
                        let wraps = p.chars().last().is_some_and(is_wide) && trimmed.chars().next().is_some_and(is_wide);
                        if blank {
                            *blank_breaks += 1;
                        } else if line.starts_with('\u{3000}') {
                            *indent_breaks += 1;
                            *cjk_breaks += 1;
                        } else if wraps {
                            *cjk_breaks += 1;
                        }
                    }
                    prev = Some(trimmed);
                    blank = false;
                }
            }
            Node::Element(e) if !is_boilerplate(e) && !matches!(e.name.as_str(), "pre" | "code" | "style" | "script") => {
                count_breaks(e, blank_breaks, indent_breaks, cjk_breaks)
            }
            Node::Element(_) => {}
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Cutting documents into pieces

enum Content {
    Html(Element),
    Text(txt::Chapter),
}

struct Piece {
    doc: usize,
    content: Content,
    /// The table-of-contents entry this piece starts.
    entry: Option<usize>,
    /// Comes before the first cut in its document, so it may continue the previous document.
    lead: bool,
    kind: Kind,
    chars: usize,
}

fn cut(docs: &[Doc], toc: &[RawToc]) -> Vec<Piece> {
    let mut pieces = Vec::new();
    // Hard-wrapped text from consecutive documents is collected and structured at once:
    // chapters run across the file boundaries.
    let mut text = String::new();
    let mut text_doc = 0;
    let flush = |text: &mut String, doc: usize, pieces: &mut Vec<Piece>| {
        for ch in txt::chapters(text) {
            let chars = ch.paragraphs.iter().map(|p| p.chars().filter(|c| !c.is_whitespace()).count()).sum();
            pieces.push(Piece { doc, content: Content::Text(ch), entry: None, lead: false, kind: Kind::Text, chars });
        }
        text.clear();
    };
    for (d, doc) in docs.iter().enumerate() {
        if !(doc.text_dump && doc.linear) {
            flush(&mut text, text_doc, &mut pieces);
            pieces.extend(cut_document(d, doc, toc));
            continue;
        }
        let has_blocks = doc.body.child_elements().any(is_block);
        for child in &doc.body.children {
            match child {
                Node::Element(e) if is_boilerplate(e) => {
                    flush(&mut text, text_doc, &mut pieces);
                    let mut body = doc.body.shallow_clone();
                    body.children.push(child.clone());
                    let chars = count_chars(&body.children);
                    pieces.push(Piece { doc: d, content: Content::Html(body), entry: None, lead: false, kind: Kind::Boilerplate, chars });
                }
                Node::Text(t) if has_blocks && t.trim().is_empty() => {}
                _ => {
                    if text.is_empty() {
                        text_doc = d;
                    }
                    push_lines(child, &mut text);
                }
            }
        }
        if !text.ends_with('\n') {
            text.push('\n');
        }
    }
    flush(&mut text, text_doc, &mut pieces);
    pieces
}

fn cut_document(d: usize, doc: &Doc, toc: &[RawToc]) -> Vec<Piece> {
    let body = &doc.body;
    let entries: Vec<(usize, &RawToc)> = toc.iter().enumerate().filter(|(_, e)| e.path == doc.path).collect();

    let mut points: Vec<(Vec<usize>, Option<usize>)> = Vec::new();
    if doc.linear && doc.chars >= SPLIT_FILE_CHARS {
        // Single-pass `id -> DOM path` index replaces O(T × N) `body.find_path` traversals.
        // Index only strict descendants of `body` (matching `body.find_path`) so an id on `<body>`
        // itself never produces an empty split path.
        let mut id_paths: HashMap<&str, Vec<usize>> = HashMap::new();
        fn index_ids<'a>(el: &'a Element, prefix: &mut Vec<usize>, out: &mut HashMap<&'a str, Vec<usize>>) {
            for (i, child) in el.children.iter().enumerate() {
                if let Node::Element(c) = child {
                    prefix.push(i);
                    if let Some(id) = c.attr("id") {
                        out.entry(id).or_insert_with(|| prefix.clone());
                    }
                    index_ids(c, prefix, out);
                    prefix.pop();
                }
            }
        }
        index_ids(body, &mut Vec::new(), &mut id_paths);
        let at_depth = |depth: u16| -> Vec<(Vec<usize>, Option<usize>)> {
            entries
                .iter()
                .filter(|(_, e)| e.depth == depth)
                .filter_map(|(i, e)| {
                    let id = e.fragment.as_deref()?;
                    let path = id_paths.get(id)?.clone();
                    (!inside_boilerplate(body, &path)).then(|| (hoist(body, path), Some(*i)))
                })
                .collect()
        };
        // Cut at the shallowest entries: sections listed inside a chapter don't cut it up,
        // unless the file is too long to be one section.
        if let Some(min) = entries.iter().map(|(_, e)| e.depth).min() {
            points = at_depth(min);
            if points.is_empty() && doc.chars > MAX_SECTION_CHARS {
                points = at_depth(min + 1);
            }
        }
        if points.is_empty() && doc.chars > MAX_SECTION_CHARS {
            points = heading_points(body);
        }
        if points.len() > 300 {
            points.clear();
        }
    }
    // Gutenberg's licence header and footer become sections of their own.
    for (start, after) in boilerplate_points(body) {
        points.push((start, None));
        if let Some(after) = after {
            points.push((after, None));
        }
    }
    points.sort_by(|a, b| a.0.cmp(&b.0));
    points.dedup_by(|later, earlier| later.0 == earlier.0);

    let lead_entry = entries
        .iter()
        .find(|(_, e)| e.fragment.is_none())
        .or_else(|| {
            let bid = body.attr("id")?;
            entries
                .iter()
                .find(|(i, e)| e.fragment.as_deref() == Some(bid) && !points.iter().any(|(_, pe)| *pe == Some(*i)))
        })
        .map(|(i, _)| *i);

    let paths: Vec<Vec<usize>> = points.iter().map(|(p, _)| p.clone()).collect();
    let mut out = Vec::new();
    for (k, part) in split(body, &paths).into_iter().enumerate() {
        if !has_content(&part) {
            continue;
        }
        let entry = if k == 0 { lead_entry } else { points[k - 1].1 };
        let chars = count_chars(&part.children);
        let kind = if chars == 0 {
            Kind::Image
        } else if boilerplate_chars(&part.children) * 2 >= chars {
            Kind::Boilerplate
        } else {
            Kind::Text
        };
        out.push(Piece { doc: d, content: Content::Html(part), entry, lead: k == 0, kind, chars });
    }
    out
}

/// Moves a cut point up to the enclosing element while the target is that element's first
/// content: `<div class="chapter"><h2 id="c2">` is cut before the div, not inside it.
fn hoist(body: &Element, mut path: Vec<usize>) -> Vec<usize> {
    while path.len() > 1 {
        let Some((last, parent)) = path.split_last() else { break };
        let Some(parent) = body.get(parent) else { break };
        if parent.children[..*last].iter().any(is_meaningful) {
            break;
        }
        path.pop();
    }
    path
}

fn count_chars_capped(nodes: &[Node], limit: usize) -> usize {
    let mut n = 0;
    for node in nodes {
        if n >= limit {
            return n;
        }
        match node {
            Node::Text(t) => {
                for c in t.chars() {
                    if !c.is_whitespace() {
                        n += 1;
                        if n >= limit {
                            return n;
                        }
                    }
                }
            }
            Node::Element(e) => n += count_chars_capped(&e.children, limit - n),
        }
    }
    n
}

/// Blocks that read like chapter headings, for long files without a usable table of contents.
fn heading_points(body: &Element) -> Vec<(Vec<usize>, Option<usize>)> {
    fn walk(el: &Element, prefix: &mut Vec<usize>, out: &mut Vec<Vec<usize>>) {
        for (i, child) in el.children.iter().enumerate() {
            let Node::Element(e) = child else { continue };
            if is_boilerplate(e) {
                continue;
            }
            prefix.push(i);
            if is_heading_element(e) || matches!(e.name.as_str(), "p" | "div") && count_chars_capped(&e.children, 61) <= 60 {
                let t = plain_text(e);
                if !t.is_empty() && txt::is_heading(&t) {
                    out.push(prefix.clone());
                }
            }
            if !is_heading_element(e) && !e.is("p") && prefix.len() < 6 {
                walk(e, prefix, out);
            }
            prefix.pop();
        }
    }
    let mut paths = Vec::new();
    walk(body, &mut Vec::new(), &mut paths);
    paths.into_iter().map(|p| (hoist(body, p), None)).collect()
}

/// Each licence block's path, and the path just after it if anything follows.
fn boilerplate_points(body: &Element) -> Vec<(Vec<usize>, Option<Vec<usize>>)> {
    fn walk(el: &Element, prefix: &mut Vec<usize>, out: &mut Vec<(Vec<usize>, Option<Vec<usize>>)>) {
        for (i, child) in el.children.iter().enumerate() {
            let Node::Element(e) = child else { continue };
            prefix.push(i);
            if is_boilerplate(e) {
                let after = (i + 1 < el.children.len()).then(|| {
                    let mut p = prefix.clone();
                    if let Some(last) = p.last_mut() {
                        *last += 1;
                    }
                    p
                });
                out.push((prefix.clone(), after));
            } else if prefix.len() < 4 {
                walk(e, prefix, out);
            }
            prefix.pop();
        }
    }
    let mut out = Vec::new();
    walk(body, &mut Vec::new(), &mut out);
    out
}

fn inside_boilerplate(body: &Element, path: &[usize]) -> bool {
    (1..=path.len()).any(|n| body.get(&path[..n]).is_some_and(is_boilerplate))
}

/// Cuts `body` before each of `paths` (sorted, in document order). Elements a cut passes
/// through are cloned into both halves; the right-hand clone loses its id.
fn split(body: &Element, paths: &[Vec<usize>]) -> Vec<Element> {
    let mut rest = body.clone();
    let mut parts = Vec::with_capacity(paths.len() + 1);
    // Cutting from the end keeps the earlier paths valid in what's left.
    for path in paths.iter().rev() {
        let (left, right) = split_one(rest, path);
        parts.push(right);
        rest = left;
    }
    parts.push(rest);
    parts.reverse();
    parts
}

fn split_one(mut el: Element, path: &[usize]) -> (Element, Element) {
    let mut right = el.shallow_clone();
    right.remove_attr("id");
    right.remove_attr(SRC_ATTR);
    let Some((&first, rest)) = path.split_first() else {
        right.children = std::mem::take(&mut el.children);
        return (el, right);
    };
    let i = first.min(el.children.len());
    let mut tail = el.children.split_off(i).into_iter();
    if !rest.is_empty() {
        match tail.next() {
            Some(Node::Element(child)) => {
                let (l, r) = split_one(child, rest);
                el.children.push(Node::Element(l));
                right.children.push(Node::Element(r));
            }
            Some(text) => right.children.push(text),
            None => {}
        }
    }
    right.children.extend(tail);
    (el, right)
}

// ---------------------------------------------------------------------------------------------
// Sections

#[derive(Default)]
struct Assembled {
    sections: Vec<Section>,
    chars: Vec<usize>,
    /// The section began at a table-of-contents entry, in the book's own markup.
    joinable: Vec<bool>,
    /// Table-of-contents entry → the section it starts.
    entry_sections: HashMap<usize, u32>,
    /// Document → the section its content starts in.
    doc_sections: HashMap<usize, u32>,
}

fn assemble(pieces: Vec<Piece>, docs: &[Doc], toc: &[RawToc]) -> Assembled {
    let mut a = Assembled::default();
    for piece in pieces {
        let doc = &docs[piece.doc];
        let index = a.sections.len() as u32;
        match piece.content {
            Content::Html(body) => {
                // The start of a file that only continues the chapter before it, as when a
                // chapter is split into files by size.
                let joins = piece.lead
                    && piece.entry.is_none()
                    && piece.kind == Kind::Text
                    && doc.linear
                    && a.joinable.last() == Some(&true)
                    && a.chars.last().is_some_and(|c| c + piece.chars <= MAX_JOINED_CHARS)
                    && !starts_with_heading(&body);
                if joins
                    && let (Some(last), Some(last_chars)) = (a.sections.last_mut(), a.chars.last_mut())
                {
                    last.body.children.extend(body.children);
                    for s in &doc.styles {
                        if !last.styles.contains(s) {
                            last.styles.push(s.clone());
                        }
                    }
                    *last_chars += piece.chars;
                    a.doc_sections.entry(piece.doc).or_insert(index - 1);
                    continue;
                }
                let title = piece.entry.map(|i| toc[i].title.clone()).filter(|t| !t.is_empty()).or_else(|| heading_title(&body));
                a.sections.push(Section {
                    title,
                    body,
                    styles: doc.styles.clone(),
                    lang: doc.lang.clone(),
                    body_class: doc.body_class.clone(),
                    linear: doc.linear,
                    kind: piece.kind,
                    continued: false,
                });
                a.joinable.push(piece.entry.is_some() && piece.kind == Kind::Text);
                if let Some(e) = piece.entry {
                    a.entry_sections.insert(e, index);
                }
            }
            Content::Text(ch) => {
                a.sections.push(Section {
                    body: txt::chapter_body(&ch),
                    title: ch.title.clone(),
                    styles: Vec::new(),
                    lang: doc.lang.clone(),
                    body_class: None,
                    linear: true,
                    kind: Kind::Text,
                    continued: ch.continued,
                });
                a.joinable.push(false);
            }
        }
        a.chars.push(piece.chars);
        a.doc_sections.entry(piece.doc).or_insert(index);
    }
    a
}

/// Cuts sections that are still too long into parts at block boundaries.
fn split_large(a: &mut Assembled) {
    let sections = std::mem::take(&mut a.sections);
    let mut out = Vec::with_capacity(sections.len());
    let mut chars = Vec::with_capacity(sections.len());
    let mut joinable = Vec::with_capacity(sections.len());
    let mut remap = Vec::with_capacity(sections.len());
    for (i, section) in sections.into_iter().enumerate() {
        remap.push(out.len() as u32);
        let points = if a.chars[i] > MAX_SECTION_CHARS { size_points(&section.body) } else { Vec::new() };
        if points.is_empty() {
            out.push(section);
            chars.push(a.chars[i]);
            joinable.push(a.joinable[i]);
            continue;
        }
        let first = out.len();
        for body in split(&section.body, &points) {
            if !has_content(&body) {
                continue;
            }
            let continued = section.continued || out.len() > first;
            chars.push(count_chars(&body.children));
            joinable.push(a.joinable[i] && out.len() == first);
            out.push(Section {
                title: section.title.clone(),
                body,
                styles: section.styles.clone(),
                lang: section.lang.clone(),
                body_class: section.body_class.clone(),
                linear: section.linear,
                kind: section.kind,
                continued,
            });
        }
        if out.len() == first {
            chars.push(a.chars[i]);
            joinable.push(a.joinable[i]);
            out.push(section);
        }
    }
    for s in a.entry_sections.values_mut().chain(a.doc_sections.values_mut()) {
        *s = remap[*s as usize];
    }
    a.sections = out;
    a.chars = chars;
    a.joinable = joinable;
}

fn size_points(body: &Element) -> Vec<Vec<usize>> {
    // Look inside wrappers that hold nearly everything (<div class="chapter">).
    let total = count_chars(&body.children);
    let mut prefix = Vec::new();
    let mut container = body;
    while let Some((i, e)) = container.children.iter().enumerate().find_map(|(i, n)| {
        let e = n.as_element()?;
        (count_chars(&e.children) * 10 >= total * 9 && e.child_elements().count() > 1).then_some((i, e))
    }) {
        prefix.push(i);
        container = e;
    }
    let total = count_chars(&container.children);
    let mut points = Vec::new();
    let (mut size, mut consumed) = (0, 0);
    for (i, child) in container.children.iter().enumerate() {
        if size >= PART_CHARS && total - consumed >= PART_CHARS / 4 {
            let mut p = prefix.clone();
            p.push(i);
            points.push(p);
            size = 0;
        }
        let n = count_chars(std::slice::from_ref(child));
        size += n;
        consumed += n;
    }
    points
}

/// Records where every element id ended up, making ids unique within each section.
fn collect_targets(sections: &mut [Section], docs: &[Doc]) -> HashMap<(String, String), (u32, String)> {
    fn visit(el: &mut Element, f: &mut dyn FnMut(&mut Element)) {
        for child in &mut el.children {
            if let Node::Element(e) = child {
                f(e);
                visit(e, f);
            }
        }
    }
    let mut targets = HashMap::new();
    for (s, section) in sections.iter_mut().enumerate() {
        let mut seen = HashSet::new();
        visit(&mut section.body, &mut |e| {
            let src = e.remove_attr(SRC_ATTR);
            let Some(id) = e.attr("id").map(str::to_string) else { return };
            let mut unique = id.clone();
            let mut n = 2;
            while !seen.insert(unique.clone()) {
                unique = format!("{id}-{n}");
                n += 1;
            }
            if unique != id {
                e.set_attr("id", unique.clone());
            }
            if let Some(doc) = src.and_then(|i| i.parse::<usize>().ok()).and_then(|i| docs.get(i)) {
                targets.entry((doc.path.clone(), id)).or_insert((s as u32, unique));
            }
        });
    }
    targets
}

fn final_toc(
    raw: &[RawToc],
    docs: &[Doc],
    a: &Assembled,
    targets: &HashMap<(String, String), (u32, String)>,
    doc_sections: &HashMap<String, u32>,
) -> Vec<TocEntry> {
    debug_assert_eq!(a.sections.len(), a.joinable.len());
    debug_assert_eq!(a.sections.len(), a.chars.len());
    let dumped: HashSet<&str> = docs.iter().filter(|d| d.text_dump && d.linear).map(|d| d.path.as_str()).collect();
    let mut entries: Vec<(u32, usize, TocEntry)> = Vec::new();
    for (i, e) in raw.iter().enumerate() {
        // Anchors in text that was rebuilt from hard-wrapped lines don't exist any more.
        if dumped.contains(e.path.as_str()) {
            continue;
        }
        let target = match a.entry_sections.get(&i) {
            Some(s) => Some((*s, None)),
            None => e
                .fragment
                .as_ref()
                .and_then(|f| targets.get(&(e.path.clone(), f.clone())))
                .map(|(s, id)| (*s, Some(id.clone())))
                .or_else(|| doc_sections.get(&e.path).map(|s| (*s, None))),
        };
        if let Some((section, anchor)) = target {
            let title = if e.title.is_empty() {
                a.sections.get(section as usize).and_then(|s| s.title.clone()).unwrap_or_default()
            } else {
                e.title.clone()
            };
            entries.push((section, i, TocEntry { title, depth: e.depth, section, anchor, sentence: None }));
        }
    }
    let generated: Vec<(u32, usize, TocEntry)> = a
        .sections
        .iter()
        .enumerate()
        .filter(|(i, s)| {
            s.styles.is_empty()
                && s.body_class.is_none()
                && !a.joinable.get(*i).copied().unwrap_or(false)
                && is_text_chapter(s)
        })
        .filter_map(|(i, s)| {
            let title = s.title.clone()?;
            Some((i as u32, raw.len() + i, TocEntry { title, depth: 0, section: i as u32, anchor: None, sentence: None }))
        })
        .collect();
    if !generated.is_empty() {
        entries.extend(generated);
        entries.sort_by_key(|(section, order, _)| (*section, *order));
    }
    if entries.is_empty() {
        // No table of contents: list the sections that have titles.
        return a
            .sections
            .iter()
            .enumerate()
            .filter(|(_, s)| s.linear && s.kind == Kind::Text && !s.continued)
            .filter_map(|(i, s)| {
                let title = s.title.clone()?;
                Some(TocEntry { title, depth: 0, section: i as u32, anchor: None, sentence: None })
            })
            .collect();
    }
    entries.into_iter().map(|(_, _, e)| e).collect()
}

/// A chapter rebuilt from plain text, with its own title.
fn is_text_chapter(s: &Section) -> bool {
    !s.continued && s.title.is_some() && s.body.first_child("h2").is_some_and(|h| h.has_class("yy-title"))
}

// ---------------------------------------------------------------------------------------------
// Tree helpers

fn is_boilerplate(e: &Element) -> bool {
    e.has_class("pg-boilerplate") || e.attr("id") == Some("pg-footer") || e.attr("id") == Some("pg-header")
}

fn is_heading_element(e: &Element) -> bool {
    matches!(e.name.as_str(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6") && e.ns == Ns::Html
}

fn is_block(e: &Element) -> bool {
    e.ns == Ns::Html
        && matches!(
            e.name.as_str(),
            "p" | "div" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "li" | "ul" | "ol" | "dl" | "dt" | "dd"
                | "blockquote" | "pre" | "section" | "article" | "header" | "footer" | "aside" | "nav"
                | "figure" | "figcaption" | "table" | "tr" | "hr" | "main" | "body"
        )
}

fn is_media(e: &Element) -> bool {
    e.ns != Ns::Html || matches!(e.name.as_str(), "img" | "video" | "object")
}

fn is_meaningful(n: &Node) -> bool {
    match n {
        Node::Text(t) => !t.trim().is_empty(),
        Node::Element(e) => is_media(e) || e.children.iter().any(is_meaningful),
    }
}

fn has_content(body: &Element) -> bool {
    body.children.iter().any(is_meaningful)
}

/// Non-blank characters, not counting ruby annotations or hidden markup (`style`/`script`/SVG metadata).
fn count_chars(nodes: &[Node]) -> usize {
    nodes
        .iter()
        .map(|n| match n {
            Node::Text(t) => t.chars().filter(|c| !c.is_whitespace()).count(),
            Node::Element(e) if matches!(e.name.as_str(), "rt" | "rp" | "style" | "script") => 0,
            Node::Element(e) if e.ns == Ns::Svg && matches!(e.name.as_str(), "title" | "desc" | "metadata") => 0,
            Node::Element(e) => count_chars(&e.children),
        })
        .sum()
}

fn boilerplate_chars(nodes: &[Node]) -> usize {
    nodes
        .iter()
        .map(|n| match n {
            Node::Element(e) if is_boilerplate(e) => count_chars(&e.children),
            Node::Element(e) => boilerplate_chars(&e.children),
            Node::Text(_) => 0,
        })
        .sum()
}

/// Text with line structure: `<br>` and block boundaries become line breaks.
fn push_lines(node: &Node, out: &mut String) {
    match node {
        Node::Text(t) => out.push_str(t),
        Node::Element(e) => {
            if e.is("br") {
                out.push('\n');
                return;
            }
            if matches!(e.name.as_str(), "rt" | "rp" | "script" | "style" | "head") {
                return;
            }
            let block = is_block(e);
            if block && !out.is_empty() && !out.ends_with('\n') {
                out.push('\n');
            }
            let has_blocks = e.child_elements().any(is_block);
            for child in &e.children {
                if has_blocks && matches!(child, Node::Text(t) if t.trim().is_empty()) {
                    continue;
                }
                push_lines(child, out);
            }
            if block && !out.ends_with('\n') {
                out.push('\n');
            }
        }
    }
}

/// An element's text on one line, for titles.
fn plain_text(e: &Element) -> String {
    let mut s = String::new();
    for child in &e.children {
        push_lines(child, &mut s);
    }
    collapse(&s)
}

fn heading_title(body: &Element) -> Option<String> {
    fn first(el: &Element, blocks: &mut usize) -> Option<String> {
        for e in el.child_elements() {
            if *blocks >= 3 {
                return None;
            }
            if is_heading_element(e) {
                let t = plain_text(e);
                if !t.is_empty() {
                    return Some(t);
                }
            } else if matches!(e.name.as_str(), "p" | "li" | "blockquote" | "pre" | "table") || is_media(e) {
                if is_meaningful(&Node::Element(e.clone())) {
                    *blocks += 1;
                }
            } else if let Some(t) = first(e, blocks) {
                return Some(t);
            }
        }
        None
    }
    let t = first(body, &mut 0)?;
    Some(if t.chars().count() > 80 { format!("{}…", t.chars().take(79).collect::<String>()) } else { t })
}

fn starts_with_heading(el: &Element) -> bool {
    for child in &el.children {
        match child {
            Node::Text(t) if t.trim().is_empty() => continue,
            Node::Text(_) => return false,
            Node::Element(e) => {
                if !is_meaningful(child) {
                    continue;
                }
                if is_heading_element(e) {
                    return true;
                }
                if matches!(e.name.as_str(), "div" | "section" | "article" | "header" | "hgroup" | "main") {
                    return starts_with_heading(e);
                }
                // A paragraph that reads like a heading: "第二章", "CHAPTER II."
                return txt::is_heading(&plain_text(e));
            }
        }
    }
    false
}

// ---------------------------------------------------------------------------------------------
// Paths and encodings

const PATH_SEGMENT: &AsciiSet = &CONTROLS
    .add(b' ')
    .add(b'"')
    .add(b'#')
    .add(b'%')
    .add(b'\'')
    .add(b':')
    .add(b'<')
    .add(b'>')
    .add(b'?')
    .add(b'[')
    .add(b'\\')
    .add(b']')
    .add(b'^')
    .add(b'`')
    .add(b'{')
    .add(b'|')
    .add(b'}');

pub(crate) fn encode_path(path: &str) -> String {
    path.split('/').map(|s| utf8_percent_encode(s, PATH_SEGMENT).to_string()).collect::<Vec<_>>().join("/")
}

fn has_scheme(href: &str) -> bool {
    let Some(colon) = href.find(':') else { return false };
    let scheme = &href[..colon];
    if !(scheme.len() >= 2
        && scheme.starts_with(|c: char| c.is_ascii_alphabetic())
        && scheme.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.')))
    {
        return false;
    }
    href[colon + 1..].starts_with("//")
        || matches!(
            scheme.to_ascii_lowercase().as_str(),
            "http" | "https" | "mailto" | "tel" | "data" | "javascript" | "file" | "ftp" | "urn" | "about" | "blob" | "sms" | "geo"
        )
}

fn split_fragment(s: &str) -> (&str, Option<&str>) {
    match s.split_once('#') {
        Some((p, f)) => (p, Some(f).filter(|f| !f.is_empty())),
        None => (s, None),
    }
}

/// The archive path an href in `doc` names, and its fragment. `None` for URLs with a scheme.
fn resolve(doc: &str, href: &str) -> Option<(String, Option<String>)> {
    let href = href.trim();
    if href.is_empty() || has_scheme(href) {
        return None;
    }
    let (path, fragment) = split_fragment(href);
    let path = percent_decode_str(path.split('?').next().unwrap_or("")).decode_utf8_lossy();
    let path = if path.is_empty() {
        doc.to_string()
    } else if path.starts_with('/') {
        join("", &path)
    } else {
        join(&dir_of(doc), &path)
    };
    let fragment = fragment.map(|f| percent_decode_str(f).decode_utf8_lossy().into_owned());
    Some((path, fragment))
}

fn dir_of(path: &str) -> String {
    path.rfind('/').map(|i| path[..i].to_string()).unwrap_or_default()
}

/// `join("OEBPS/text", "../images/a.png")` → `OEBPS/images/a.png`. Paths never climb above the
/// archive root: books in the wild have one `..` too many and readers cope.
fn join(base: &str, href: &str) -> String {
    let base = base.replace('\\', "/");
    let href = href.replace('\\', "/");
    let mut parts: Vec<&str> = base.split('/').filter(|s| !s.is_empty() && *s != ".").collect();
    for segment in href.split('/') {
        match segment {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            s => parts.push(s),
        }
    }
    parts.join("/")
}

fn normalize_lang(lang: &str) -> String {
    let mut parts = lang.trim().split(['-', '_']).filter(|p| !p.is_empty());
    let mut out = parts.next().unwrap_or_default().to_ascii_lowercase();
    for part in parts {
        out.push('-');
        if part.len() == 4 {
            let mut chars = part.chars();
            out.extend(chars.next().map(|c| c.to_ascii_uppercase()));
            out.extend(chars.map(|c| c.to_ascii_lowercase()));
        } else {
            out.push_str(&part.to_ascii_uppercase());
        }
    }
    out
}

/// Decodes a book file: the BOM, UTF-8 if it is valid, the declared encoding, then a guess.
fn decode_markup(bytes: &[u8]) -> String {
    if let Some((enc, bom_len)) = encoding_rs::Encoding::for_bom(bytes) {
        return enc.decode_without_bom_handling(&bytes[bom_len..]).0.into_owned();
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }
    let head = String::from_utf8_lossy(&bytes[..bytes.len().min(1024)]);
    let enc = declared_encoding(&head).filter(|e| *e != encoding_rs::UTF_8).unwrap_or_else(|| {
        let mut detector = chardetng::EncodingDetector::new(chardetng::Iso2022JpDetection::Deny);
        detector.feed(bytes, true);
        detector.guess(None, chardetng::Utf8Detection::Allow)
    });
    enc.decode(bytes).0.into_owned()
}

fn declared_encoding(head: &str) -> Option<&'static encoding_rs::Encoding> {
    static DECLARED: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r#"(?i)(?:charset|encoding)\s*=\s*["']?\s*([A-Za-z0-9_.:\-]+)"#).unwrap());
    let label = DECLARED.captures(head)?.get(1)?.as_str();
    let enc = encoding_rs::Encoding::for_label(label.as_bytes())?;
    (enc != encoding_rs::UTF_16LE && enc != encoding_rs::UTF_16BE).then_some(enc)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> Book {
        read(Path::new(&format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR")))).unwrap()
    }

    fn titles(book: &Book) -> Vec<String> {
        book.toc.iter().map(|e| e.title.clone()).collect()
    }

    #[test]
    fn paths() {
        assert_eq!(join("OEBPS/text", "../images/a.png"), "OEBPS/images/a.png");
        assert_eq!(join("", "OEBPS/ch1.xhtml"), "OEBPS/ch1.xhtml");
        assert_eq!(join("OEBPS", "../../a.css"), "a.css");
        assert_eq!(resolve("OEBPS/text/ch1.xhtml", "ch2.xhtml#p2"), Some(("OEBPS/text/ch2.xhtml".into(), Some("p2".into()))));
        assert_eq!(resolve("OEBPS/ch1.xhtml", "#n1"), Some(("OEBPS/ch1.xhtml".into(), Some("n1".into()))));
        assert_eq!(resolve("OEBPS/ch1.xhtml", "a%20b.png"), Some(("OEBPS/a b.png".into(), None)));
        assert_eq!(resolve("OEBPS/ch1.xhtml", "https://example.com/x"), None);
        assert_eq!(resolve("OEBPS/ch1.xhtml", "data:image/png;base64,AAA"), None);
        assert_eq!(encode_path("OEBPS/图片/a b.png"), "OEBPS/%E5%9B%BE%E7%89%87/a%20b.png");
        assert_eq!(encode_path("OEBPS/Images/_*:***.png"), "OEBPS/Images/_*%3A***.png");
        assert_eq!(safe_archive_path("OEBPS/Images/_*:***:.png"), Some("OEBPS/Images/_*:***:.png".into()));
        assert_eq!(safe_archive_path(r"OEBPS\Images\a:b*.png"), Some("OEBPS/Images/a:b*.png".into()));
        assert_eq!(safe_archive_path("../evil"), None);
        assert_eq!(safe_archive_path("OEBPS/../../evil"), None);
        assert_eq!(safe_archive_path("/etc/passwd"), None);
        assert_eq!(safe_archive_path(r"\etc\passwd"), None);
        assert_eq!(safe_archive_path("a\0b.png"), None);
        assert_eq!(safe_archive_path(""), None);
        assert_eq!(safe_relative("OEBPS/a.png"), Some(PathBuf::from("OEBPS/a.png")));
        assert_eq!(safe_relative("../evil"), None);
        assert_eq!(safe_relative("OEBPS/../../evil"), None);
        assert_eq!(safe_relative("/etc/passwd"), None);
        assert_eq!(safe_relative("C:/x"), None);
    }

    #[test]
    fn langs_and_encodings() {
        assert_eq!(normalize_lang("zh"), "zh");
        assert_eq!(normalize_lang("zh-hans-cn"), "zh-Hans-CN");
        assert_eq!(normalize_lang("zh_TW"), "zh-TW");
        assert_eq!(
            declared_encoding(r#"<meta http-equiv="Content-Type" content="text/html; charset=GBK"/>"#),
            Some(encoding_rs::GBK)
        );
        assert_eq!(declared_encoding(r#"<?xml version="1.0" encoding="utf-8"?>"#), Some(encoding_rs::UTF_8));
        let (gbk, _, _) = encoding_rs::GBK.encode(r#"<?xml version="1.0" encoding="gbk"?><p>背影</p>"#);
        assert_eq!(decode_markup(&gbk), r#"<?xml version="1.0" encoding="gbk"?><p>背影</p>"#);
    }

    #[test]
    fn toc_labels() {
        assert_eq!(clean_title("I hope Mr. Bingley will like it. CHAPTER II."), "CHAPTER II");
        assert_eq!(clean_title("“On the Stairs.” CHAPTERXXVII."), "CHAPTER XXVII");
        assert_eq!(clean_title("Chapter I."), "Chapter I");
        assert_eq!(clean_title("A Tale of Two Cities, Book 2"), "A Tale of Two Cities, Book 2");
        assert_eq!(clean_title("  第一章　标点和注音 "), "第一章 标点和注音");
    }

    #[test]
    fn inline_css_is_rebased() {
        assert_eq!(
            rebase_css("p{background:url(img/a.png)} @import 'x.css'; q{src:url(data:x)}", "OEBPS/text"),
            "p{background:url(\"../OEBPS/text/img/a.png\")} @import \"../OEBPS/text/x.css\"; q{src:url(data:x)}"
        );
    }

    #[test]
    fn splitting_keeps_wrappers() {
        let root = dom::parse_markup(
            r#"<html><body><div class="ch" id="c1"><h2 id="a">One</h2><p>1</p></div><div class="ch"><p>2</p><h2 id="b">Two</h2><p>3</p></div></body></html>"#,
        );
        let body = root.first_child("body").unwrap();
        let a = hoist(body, body.find_path(&|e| e.attr("id") == Some("a")).unwrap());
        let b = hoist(body, body.find_path(&|e| e.attr("id") == Some("b")).unwrap());
        assert_eq!(a, vec![0]);
        assert_eq!(b, vec![1, 1]);
        let parts: Vec<String> = split(body, &[a, b]).iter().map(|p| dom::to_html(&p.children)).collect();
        assert_eq!(
            parts,
            vec![
                "".to_string(),
                r#"<div class="ch" id="c1"><h2 id="a">One</h2><p>1</p></div><div class="ch"><p>2</p></div>"#.into(),
                r#"<div class="ch"><h2 id="b">Two</h2><p>3</p></div>"#.into(),
            ]
        );
        // Defensively ensure an empty path never panics in `split_one`.
        let (left, right) = split_one(body.clone(), &[]);
        assert!(left.children.is_empty());
        assert_eq!(right.children.len(), body.children.len());
    }

    #[test]
    fn small_book() {
        let mut book = fixture("edge-cases.epub");
        assert_eq!(book.title.as_deref(), Some("边界情况"));
        assert_eq!(book.sections.len(), 2);
        assert_eq!(book.language, "zh-CN");
        assert_eq!(titles(&book), vec!["第一章 标点和注音", "Chapter Two", "Part Two"]);
        assert_eq!(book.toc[2], TocEntry { title: "Part Two".into(), depth: 0, section: 1, anchor: Some("part2".into()), sentence: None });
        assert_eq!(book.sections[1].lang.as_deref(), Some("en"));
        assert!(matches!(book.link("/OEBPS/text/ch2.xhtml#part2"), Link::Internal(1, Some(a)) if a == "part2"));
        assert!(matches!(book.link("/OEBPS/text/ch1.xhtml#fn1"), Link::Internal(0, Some(a)) if a == "fn1"));
        assert!(matches!(book.link("/oebps/TEXT/ch2.xhtml"), Link::Internal(1, None)));
        assert!(matches!(book.link("https://example.com/"), Link::External(_)));
        assert!(matches!(book.link("javascript:alert(1)"), Link::Dead));
        assert_eq!(book.resource_url("/OEBPS/images/dot.png").as_deref(), Some("../r/OEBPS/images/dot.png"));
        assert_eq!(book.resource_url("/OEBPS/missing.png"), None);
        assert!(book.sections[0].styles.iter().any(|s| s.ends_with("style.css")));
        assert!(!book.archive.read("OEBPS/images/dot.png").unwrap().is_empty());
        assert!(!book.archive.resources().iter().any(|r| r.ends_with("ch1.xhtml")));
    }

    #[test]
    fn pride_and_prejudice_chapters() {
        let book = fixture("pride-and-prejudice.epub");
        assert_eq!(book.authors, vec!["Jane Austen"]);
        assert_eq!(book.language, "en");
        let chapters: Vec<&TocEntry> = book.toc.iter().filter(|e| e.title.to_lowercase().starts_with("chapter")).collect();
        assert_eq!(chapters.len(), 61);
        // Every chapter starts its own section, at the top.
        let mut sections: Vec<u32> = chapters.iter().map(|e| e.section).collect();
        sections.dedup();
        assert_eq!(sections.len(), 61);
        assert!(chapters.iter().all(|e| e.anchor.is_none()), "{chapters:?}");
        assert_eq!(chapters[1].title, "CHAPTER II");
        // Chapter I runs on into the second file; the run-on part is joined to it.
        let one = &book.sections[chapters[0].section as usize];
        let two = &book.sections[chapters[1].section as usize];
        assert!(plain_text(&one.body).contains("This was invitation enough."));
        assert!(plain_text(&two.body).trim_start().starts_with("I hope Mr. Bingley will like it."), "{}", &plain_text(&two.body)[..200]);
        assert_eq!(book.sections[book.start as usize].kind, Kind::Text);
        assert_eq!(book.sections.first().unwrap().kind, Kind::Image);
        assert_eq!(book.sections.last().unwrap().kind, Kind::Boilerplate);
        assert!(book.sections.iter().any(|s| s.kind == Kind::Boilerplate && plain_text(&s.body).contains("START OF THE PROJECT GUTENBERG")));
        assert!(book.sections.iter().all(|s| count_chars(&s.body.children) <= MAX_JOINED_CHARS));
    }

    #[test]
    fn gatsby_chapters_inside_big_files() {
        let book = fixture("great-gatsby.epub");
        let numbered: Vec<&TocEntry> = book.toc.iter().filter(|e| e.title.chars().all(|c| "IVX".contains(c))).collect();
        assert_eq!(numbered.len(), 9);
        let mut sections: Vec<u32> = numbered.iter().map(|e| e.section).collect();
        sections.dedup();
        assert_eq!(sections.len(), 9);
    }

    #[test]
    fn hongloumeng_is_rebuilt_from_text() {
        let book = fixture("hongloumeng.epub");
        assert_eq!(book.language, "zh-Hant");
        let chapters: Vec<&TocEntry> = book.toc.iter().filter(|e| e.title.starts_with('第')).collect();
        assert_eq!(chapters.len(), 120, "{:?}", titles(&book));
        assert_eq!(chapters[0].title, "第一回 甄士隱夢幻識通靈 賈雨村風塵怀閨秀");
        assert_eq!(chapters[2].title, "第三回 賈雨村夤緣复舊職 林黛玉拋父進京都");
        assert_eq!(chapters[119].title, "第一二零回 甄士隱詳說太虛情 賈雨村歸結紅樓夢");
        let first = &book.sections[chapters[0].section as usize];
        let p = first.body.child_elements().find(|e| e.is("p")).unwrap();
        assert!(p.text_content().starts_with("此開卷第一回也"), "{}", p.text_content());
        assert!(book.toc.iter().any(|e| e.title.contains("LICENSE")));
        assert!(book.sections[book.start as usize].title.as_deref().unwrap().starts_with("第一回"));
    }

    #[test]
    fn isbn_only_when_it_checks_out() {
        assert_eq!(isbn13("urn:isbn:978-7-5366-9293-0").as_deref(), Some("9787536692930"));
        assert_eq!(isbn13("7536692935").as_deref(), Some("9787536692930"));
        assert_eq!(isbn13("ISBN 978 7 5366 9293 1"), None);
        assert_eq!(isbn13("urn:uuid:5a5f6a2e-9d65-4c4b-9c25-6f6d1e1f2a3b"), None);
    }

    fn write_test_epub(name: &str, entries: &[(&str, &[u8])]) -> PathBuf {
        use std::io::Write as _;
        let path = std::env::temp_dir().join(format!("yuyue-{name}-{}.epub", std::process::id()));
        let file = File::create(&path).unwrap();
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        for (entry_name, data) in entries {
            zip.start_file(*entry_name, opts).unwrap();
            zip.write_all(data).unwrap();
        }
        zip.finish().unwrap();
        path
    }

    #[test]
    fn leftover_residual_encryption_and_locked_fonts_still_import() {
        assert_eq!(
            sha1(b"abc"),
            [
                0xa9, 0x99, 0x3e, 0x36, 0x47, 0x06, 0x81, 0x6a, 0xba, 0x3e,
                0x25, 0x71, 0x78, 0x50, 0xc2, 0x6c, 0x9c, 0xd0, 0xd8, 0x9d,
            ]
        );
        let uid = "urn:uuid:5a5f6a2e-9d65-4c4b-9c25-6f6d1e1f2a3b";
        let key = sha1(uid.as_bytes());
        let mut raw_font = b"OTTO".to_vec();
        raw_font.resize(1200, 0x42);
        let mut obf_font = raw_font.clone();
        for (i, b) in obf_font[..1040].iter_mut().enumerate() {
            *b ^= key[i % 20];
        }
        let locked_font = [0xde, 0xad, 0xbe, 0xef, 0x13, 0x37, 0x99, 0x00];

        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" unique-identifier="BookId" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata>
    <dc:title>残留加密标记测试</dc:title>
    <dc:language>zh-CN</dc:language>
    <dc:identifier id="BookId">urn:uuid:5a5f6a2e-9d65-4c4b-9c25-6f6d1e1f2a3b</dc:identifier>
  </metadata>
  <manifest>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="f1" href="Fonts/idpf.otf" media-type="font/otf"/>
    <item id="f2" href="Fonts/locked-font.ttf" media-type="font/ttf"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>"#.as_bytes();
        let ch1 = r#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><body><h1>第一章</h1><p>正文已经是明文。</p></body></html>"#.as_bytes();
        let enc = br#"<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-ctr"/>
    <enc:KeyInfo><enc:EncryptedKey><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#rsa-1_5"/></enc:EncryptedKey></enc:KeyInfo>
    <enc:CipherData><enc:CipherReference URI="OEBPS/Text/ch1.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/idpf.otf"/></enc:CipherData>
  </enc:EncryptedData>
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/Fonts/locked-font.ttf"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>"#;

        let path = write_test_epub(
            "residual-enc-meta",
            &[
                ("META-INF/container.xml", container),
                ("META-INF/encryption.xml", enc),
                ("META-INF/sinf.xml", b"<sinf/>"),
                ("OEBPS/content.opf", opf),
                ("OEBPS/Text/ch1.xhtml", ch1),
                ("OEBPS/Fonts/idpf.otf", &obf_font),
                ("OEBPS/Fonts/locked-font.ttf", &locked_font),
            ],
        );
        let mut book = read(&path).unwrap();
        assert_eq!(book.title.as_deref(), Some("残留加密标记测试"));
        assert!(plain_text(&book.sections[0].body).contains("正文已经是明文"));

        let res_dir = std::env::temp_dir().join(format!("yuyue-residual-enc-res-{}", std::process::id()));
        book.extract_override_resources(&res_dir).unwrap();
        assert_eq!(std::fs::read(res_dir.join("OEBPS/Fonts/idpf.otf")).unwrap(), raw_font);
        assert!(!res_dir.join("OEBPS/Fonts/locked-font.ttf").exists());
        let _ = std::fs::remove_dir_all(&res_dir);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn genuinely_encrypted_spine_returns_protected() {
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:title>加密书</dc:title><dc:language>zh</dc:language></metadata>
  <manifest>
    <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="cover"/><itemref idref="ch1"/></spine>
</package>"#.as_bytes();
        let cover = br#"<html><body><div><img src="../cover.jpg" alt=""/></div></body></html>"#;
        let enc = br#"<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-ctr"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/Text/ch1.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>"#;
        let ciphertext: Vec<u8> = (0u8..=255).cycle().take(512).collect();

        let path = write_test_epub(
            "encrypted-spine",
            &[
                ("META-INF/container.xml", container),
                ("META-INF/encryption.xml", enc),
                ("OEBPS/content.opf", opf),
                ("OEBPS/Text/cover.xhtml", cover),
                ("OEBPS/Text/ch1.xhtml", &ciphertext),
            ],
        );
        let err = read(&path).err().expect("expected Protected error");
        assert!(matches!(err, CoreError::Protected), "got {err:?}");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn unstyled_oversized_section_splits_without_toc_out_of_bounds() {
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:identifier id="id">test</dc:identifier><dc:title>长章切分测试</dc:title><dc:language>zh</dc:language></metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="p0" href="part0.html" media-type="application/xhtml+xml"/>
    <item id="p1" href="part1.html" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="p0"/><itemref idref="p1"/></spine>
</package>"#.as_bytes();
        let nav = r#"<!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><meta charset="utf-8"/></head><body><nav epub:type="toc"><ol><li><a href="part0.html">黄昏</a></li><li><a href="part1.html">跋</a></li></ol></nav></body></html>"#.as_bytes();
        let mut part0 = String::from("<!DOCTYPE html><html lang=\"zh\"><head><meta charset=\"utf-8\"/></head><body><h2>黄昏</h2>");
        for _ in 0..1350 {
            part0.push_str("<p>森林里的篝火映照着驯鹿的影子，风穿过白桦林，带来远方山峦与河流的气息，夜色缓缓降临在右岸的营地。</p>");
        }
        part0.push_str("</body></html>");
        let part1 = "<!DOCTYPE html><html lang=\"zh\"><head><meta charset=\"utf-8\"/></head><body><h2>跋</h2><p>尾声段落。</p></body></html>".as_bytes();

        let path = write_test_epub(
            "unstyled-oversized-split",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf),
                ("OEBPS/nav.xhtml", nav),
                ("OEBPS/part0.html", part0.as_bytes()),
                ("OEBPS/part1.html", part1),
            ],
        );
        let book = read(&path).unwrap();
        assert_eq!(book.sections.len(), 3);
        assert!(!book.sections[0].continued);
        assert!(book.sections[1].continued);
        assert!(!book.sections[2].continued);
        assert_eq!(book.toc.len(), 2);
        assert_eq!(book.toc[0].section, 0);
        assert_eq!(book.toc[1].section, 2);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn cover_fallback_handles_xhtml_svg_guide_and_spine_first_image() {
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let fake_jpg = [0xFFu8, 0xD8, 0xFF, 0xE0, 0x00, 0x10, b'J', b'F', b'I', b'F', 0x00, 0x01];

        // Case 1: `<meta name="cover">` points to an XHTML cover page wrapping an `<svg><image>` (without xmlns!)
        let opf1 = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata>
    <dc:title>封面测试一</dc:title><dc:language>zh</dc:language>
    <meta name="Cover" content="coverpage"/>
  </metadata>
  <manifest>
    <item id="coverpage" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
    <item id="img0" href="Images/front.jpg" media-type="application/octet-stream"/>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="coverpage"/><itemref idref="ch1"/></spine>
</package>"#.as_bytes();
        let cover_xhtml = br#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink"><body><style>body{margin:0}</style><svg viewBox="0 0 600 800"><title>Cover</title><image width="600" height="800" xlink:href="../Images/front.jpg"/></svg></body></html>"#;
        let ch1 = "<html><body><p>正文第一句。</p></body></html>".as_bytes();
        let p1 = write_test_epub(
            "cover-xhtml-svg",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf1),
                ("OEBPS/Text/cover.xhtml", cover_xhtml),
                ("OEBPS/Images/front.jpg", &fake_jpg),
                ("OEBPS/Text/ch1.xhtml", ch1),
            ],
        );
        let mut b1 = read(&p1).unwrap();
        assert_eq!(b1.cover.as_deref(), Some("OEBPS/Images/front.jpg"));
        assert_eq!(b1.cover_bytes().as_deref(), Some(fake_jpg.as_slice()));
        // `<body><style>` and `<svg><title>` must not misclassify a pure cover page as `Kind::Text`.
        assert_eq!(b1.sections[0].kind, Kind::Image);
        assert_eq!(b1.start, 1);
        let _ = std::fs::remove_file(&p1);

        // Case 2: Comic EPUB with no OPF cover metadata at all, 5 image pages + 1 trailing text colophon.
        let opf2 = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:identifier id="id">comic</dc:identifier><dc:title>漫画测试</dc:title><dc:language>zh</dc:language></metadata>
  <manifest>
    <item id="p0" href="p0.xhtml" media-type="application/xhtml+xml"/>
    <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="p2" href="p2.xhtml" media-type="application/xhtml+xml"/>
    <item id="p3" href="p3.xhtml" media-type="application/xhtml+xml"/>
    <item id="p4" href="p4.xhtml" media-type="application/xhtml+xml"/>
    <item id="colophon" href="colophon.xhtml" media-type="application/xhtml+xml"/>
    <item id="i0" href="img/000.jpg" media-type="image/jpeg"/>
  </manifest>
  <spine><itemref idref="p0"/><itemref idref="p1"/><itemref idref="p2"/><itemref idref="p3"/><itemref idref="p4"/><itemref idref="colophon"/></spine>
</package>"#.as_bytes();
        let page = br#"<html><body><img src="img/000.jpg" alt=""/></body></html>"#;
        let colophon = "<html><body><p>版权页：第一版。</p></body></html>".as_bytes();
        let p2 = write_test_epub(
            "comic-fallback",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf2),
                ("OEBPS/p0.xhtml", page),
                ("OEBPS/p1.xhtml", page),
                ("OEBPS/p2.xhtml", page),
                ("OEBPS/p3.xhtml", page),
                ("OEBPS/p4.xhtml", page),
                ("OEBPS/colophon.xhtml", colophon),
                ("OEBPS/img/000.jpg", &fake_jpg),
            ],
        );
        let b2 = read(&p2).unwrap();
        assert_eq!(b2.cover.as_deref(), Some("OEBPS/img/000.jpg"));
        // Comic EPUB must open on page 0, never jump straight to the trailing colophon!
        assert_eq!(b2.start, 0);
        let _ = std::fs::remove_file(&p2);
    }

    #[test]
    fn pretty_printed_cjk_chapter_with_images_is_not_treated_as_text_dump() {
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata><dc:identifier id="id">progit</dc:identifier><dc:title>图文排布测试</dc:title><dc:language>zh-CN</dc:language></metadata>
  <manifest>
    <item id="ch1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="i1" href="Images/fig1.png" media-type="image/png"/>
    <item id="i2" href="Images/pic#2.png" media-type="image/png"/>
    <item id="i3" href="Images/lazy.png" media-type="image/png"/>
    <item id="i4" href="Images/unique_only.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="ch1"/></spine>
</package>"#.as_bytes();
        let fake_png = [0x89u8, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0];
        let mut ch1 = String::from(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><body>
<h1>第一章</h1>
<figure><img SRC="Images/fig1.png" alt="OPF相对路径与大写SRC"/></figure>
<p><img src="../Images/pic#2.png" alt="含井号文件名"/></p>
<p><img src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" data-src="../Images/lazy.png" alt="懒加载"/></p>
<picture><source srcset="../wrong/dir/unique_only.png 1x"/><img alt="唯一文件名兜底"/></picture>
<pre>code line 1

code line 2

code line 3

code line 4</pre>
"#,
        );
        // > 5,000 CJK chars with pretty-printed newlines inside `<p>`, like AsciiDoc / Pro Git.
        for _ in 0..120 {
            ch1.push_str("<p>这是一段带有源换行符的中文段落，第一句写在这里。\n第二句紧接在换行之后，普通电子书排版器经常这样生成源代码。\n第三句继续补充说明图文混排。</p>\n");
        }
        ch1.push_str("</body></html>");

        let path = write_test_epub(
            "pretty-cjk-images",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf),
                ("OEBPS/Text/ch1.xhtml", ch1.as_bytes()),
                ("OEBPS/Images/fig1.png", &fake_png),
                ("OEBPS/Images/pic#2.png", &fake_png),
                ("OEBPS/Images/lazy.png", &fake_png),
                ("OEBPS/Images/unique_only.png", &fake_png),
            ],
        );
        let book = read(&path).unwrap();
        assert_eq!(book.sections.len(), 1);
        let mut imgs = Vec::new();
        book.sections[0].body.find_all(&|e| e.is("img"), &mut imgs);
        assert_eq!(imgs.len(), 4, "all 4 <img> tags must be preserved");
        let urls: Vec<Option<String>> = imgs.iter().map(|i| i.attr("src").and_then(|s| book.resource_url(s))).collect();
        assert_eq!(
            urls,
            vec![
                Some("../r/OEBPS/Images/fig1.png".into()),
                Some("../r/OEBPS/Images/pic%232.png".into()),
                Some("../r/OEBPS/Images/lazy.png".into()),
                Some("../r/OEBPS/Images/unique_only.png".into()),
            ]
        );
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn toc_fragment_targeting_body_id_does_not_panic() {
        let container = br#"<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"#;
        let opf = r#"<?xml version="1.0" encoding="UTF-8"?>
<package version="2.0" unique-identifier="BookId" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <metadata>
    <dc:title>正文锚点测试</dc:title>
    <dc:language>zh-CN</dc:language>
    <dc:identifier id="BookId">urn:uuid:11111111-2222-3333-4444-555555555555</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="p1" href="Text/part0001.xhtml" media-type="application/xhtml+xml"/>
    <item id="p2" href="Text/part0002.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="p1"/>
    <itemref idref="p2"/>
  </spine>
</package>"#.as_bytes();
        let ncx = r#"<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="np1" playOrder="1">
      <navLabel><text>第一章 开端</text></navLabel>
      <content src="Text/part0001.xhtml#UGL10-ch1"/>
    </navPoint>
    <navPoint id="np2" playOrder="2">
      <navLabel><text>第二章 发展</text></navLabel>
      <content src="Text/part0002.xhtml#UGL10-ch2"/>
    </navPoint>
    <navPoint id="np3" playOrder="3">
      <navLabel><text>第三章 转折</text></navLabel>
      <content src="Text/part0002.xhtml#sec-ch3"/>
    </navPoint>
  </navMap>
</ncx>"#.as_bytes();

        // Both files exceed SPLIT_FILE_CHARS (8_000) so `cut_document` builds `id_paths`.
        let mut p1 = String::from(
            r#"<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><body id="UGL10-ch1" class="calibre"><p class="title">第一章 开端</p>"#,
        );
        for _ in 0..220 {
            p1.push_str("<p>这是一段用于触发长文件目录锚点切分的测试正文内容，确保该章节超过八千字门槛。</p>");
        }
        p1.push_str("</body></html>");

        let mut p2 = String::from(
            r#"<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><body id="UGL10-ch2" class="calibre"><p class="title">第二章 发展</p>"#,
        );
        for _ in 0..120 {
            p2.push_str("<p>第二章前半部分内容，位于同一文件开头，由 body 元素自身的 id 标识。</p>");
        }
        p2.push_str(r#"<h2 id="sec-ch3">第三章 转折</h2>"#);
        for _ in 0..120 {
            p2.push_str("<p>第三章后半部分内容，位于同一文件中段，由子元素的 id 标识并切分为独立章节。</p>");
        }
        p2.push_str("</body></html>");

        let path = write_test_epub(
            "body-id-toc",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf),
                ("OEBPS/toc.ncx", ncx),
                ("OEBPS/Text/part0001.xhtml", p1.as_bytes()),
                ("OEBPS/Text/part0002.xhtml", p2.as_bytes()),
            ],
        );
        let book = read(&path).unwrap();
        assert_eq!(book.sections.len(), 3);
        assert_eq!(book.sections[0].title.as_deref(), Some("第一章 开端"));
        assert_eq!(book.sections[1].title.as_deref(), Some("第二章 发展"));
        assert_eq!(book.sections[2].title.as_deref(), Some("第三章 转折"));
        assert_eq!(titles(&book), vec!["第一章 开端", "第二章 发展", "第三章 转折"]);
        assert_eq!(book.toc[0].section, 0);
        assert_eq!(book.toc[1].section, 1);
        assert_eq!(book.toc[2].section, 2);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn detects_vertical_epub_from_spine_rtl_and_root_css() {
        let container = br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#;
        let opf_rtl = r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">jp-rtl</dc:identifier><dc:title>縦書きテスト</dc:title><dc:language>ja</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine page-progression-direction="rtl"><itemref idref="c1"/></spine></package>"#.as_bytes();
        let ch1 = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xml:lang=\"ja\"><body><p><ruby>熾<rt>し</rt>烈<rt>れつ</rt></ruby>な争奪戦。</p></body></html>".as_bytes();
        let path_rtl = write_test_epub(
            "jp-vertical-rtl",
            &[("META-INF/container.xml", container), ("OEBPS/content.opf", opf_rtl), ("OEBPS/ch1.xhtml", ch1)],
        );
        let book_rtl = read(&path_rtl).unwrap();
        assert!(book_rtl.vertical, "spine page-progression-direction=rtl must set vertical=true");
        assert!(detect_vertical(&path_rtl));
        let _ = std::fs::remove_file(&path_rtl);

        let opf_css = r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">jp-css</dc:identifier><dc:title>縦書きCSS</dc:title><dc:language>ja</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/><item id="s1" href="style.css" media-type="text/css"/></manifest><spine><itemref idref="c1"/></spine></package>"#.as_bytes();
        let ch1_css = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><link rel=\"stylesheet\" href=\"style.css\"/></head><body class=\"vrtl\"><p>本文テスト。</p></body></html>".as_bytes();
        let css = b"/* comment */ .vrtl { -epub-writing-mode: vertical-rl; writing-mode: vertical-rl; }";
        let path_css = write_test_epub(
            "jp-vertical-css",
            &[("META-INF/container.xml", container), ("OEBPS/content.opf", opf_css), ("OEBPS/ch1.xhtml", ch1_css), ("OEBPS/style.css", css)],
        );
        let book_css = read(&path_css).unwrap();
        assert!(book_css.vertical, "body class writing-mode: vertical-rl must set vertical=true");
        let _ = std::fs::remove_file(&path_css);
    }

    #[test]
    fn tolerates_malformed_opf_control_chars_undeclared_ns_and_case_idref() {
        let container = br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#;
        // Undeclared `calibre:` prefix, illegal XML control char `\x0b`, case-mismatched idref, colon in filename, trailing junk.
        let opf = "<?xml version=\"1.0\"?><package version=\"2.0\" xmlns=\"http://www.idpf.org/2007/opf\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><metadata><dc:title>容错\x0b测试</dc:title><calibre:series>系列</calibre:series></metadata><manifest><item id=\"Ch1\" href=\"part1:ch1.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"ch1\"/></spine></package>trailing-junk".as_bytes();
        let ch1 = "<html><body><h1>第一章</h1><p>这是一段可以正常解析的正文内容。</p></body></html>".as_bytes();
        let path = write_test_epub(
            "tolerant-opf",
            &[
                ("META-INF/container.xml", container),
                ("OEBPS/content.opf", opf),
                ("OEBPS/part1:ch1.xhtml", ch1),
            ],
        );
        let book = read(&path).unwrap();
        assert_eq!(book.title.as_deref(), Some("容错测试"));
        assert_eq!(book.sections.len(), 1);
        let _ = std::fs::remove_file(&path);
    }
}
