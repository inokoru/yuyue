//! Compressed single-file section storage (`sections.pak`) for a book's normalized HTML and
//! sentence arrays.
//!
//! Layout:
//! - Header (12 bytes):
//!   - `[0..4]`  magic `b"YYSP"`
//!   - `[4..6]`  format version (`1u16` LE)
//!   - `[6..8]`  flags (`0u16` LE, reserved)
//!   - `[8..12]` `section_count` (`u32` LE)
//! - Index table (`section_count * 20` bytes, starting at byte 12):
//!   - `offset: u64` LE
//!   - `compressed_len: u32` LE (`1..=MAX_FRAME_COMPRESSED`)
//!   - `uncompressed_len: u32` LE (`8..=MAX_FRAME_UNCOMPRESSED`)
//!   - `crc32: u32` LE (IEEE CRC-32 of the uncompressed frame)
//! - Per-section raw Deflate frames (`flate2`, fast compression with a single reused compressor):
//!   - `html_len: u32` LE
//!   - `html_bytes: [u8; html_len]` (UTF-8)
//!   - `sentence_count: u32` LE
//!   - repeated `sentence_count` times: `[len: u32 LE][utf8 bytes]`

use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{self, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use flate2::read::DeflateDecoder;
use flate2::{Compress, Compression, Crc, FlushCompress, Status};

use crate::error::{CoreError, Result};

pub(crate) const PACK_FILE: &str = "sections.pak";
pub(crate) const TEMP_PREFIX: &str = ".sections.pak-";

const MAGIC: &[u8; 4] = b"YYSP";
const VERSION: u16 = 1;
const HEADER_LEN: u64 = 12;
const INDEX_ENTRY_LEN: u64 = 20;
const MIN_FRAME_UNCOMPRESSED: usize = 8; // html_len (4) + sentence_count (4)
const MAX_SECTIONS: u32 = 1_000_000;
const MAX_FRAME_COMPRESSED: usize = 64 * 1024 * 1024;
const MAX_FRAME_UNCOMPRESSED: usize = 128 * 1024 * 1024;
/// Caps initial `Vec::with_capacity` against length-forged corrupt/untrusted packs (OOM defense).
const INITIAL_FRAME_CAP: usize = 64 * 1024;
const INITIAL_SENTENCES_CAP: usize = 4096;

static TEMP_SEQ: AtomicU64 = AtomicU64::new(1);
static DIR_LOCKS: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> = OnceLock::new();

/// Per-book-directory lock serializing `update_section`, `compact_legacy_dir`, `remove_cache`,
/// and transparent section-cache rebuilds so concurrent writers never lose updates or race.
pub(crate) fn dir_lock(dir: &Path) -> Arc<Mutex<()>> {
    let table = DIR_LOCKS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut guard = table.lock().unwrap_or_else(|e| e.into_inner());
    if guard.len() > 128 {
        guard.retain(|_, v| Arc::strong_count(v) > 1);
    }
    guard
        .entry(dir.to_path_buf())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone()
}

pub(crate) fn unique_nonce() -> u64 {
    let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
    let rand = getrandom::u64().unwrap_or(0);
    let pid = u64::from(std::process::id());
    rand ^ seq.rotate_left(17) ^ pid.rotate_left(41)
}

#[derive(Clone, Copy, Debug)]
struct IndexEntry {
    offset: u64,
    compressed_len: u32,
    uncompressed_len: u32,
    crc32: u32,
}

#[derive(Clone, Copy, Debug)]
pub(crate) struct CacheInfo {
    pub bytes: u64,
    pub mtime_ms: i64,
    pub has_legacy: bool,
}

/// Incrementally compresses sections with one reused Deflate compressor and writes `sections.pak`
/// atomically (with `sync_all` before rename).
pub(crate) struct PackBuilder {
    frames: Vec<(Vec<u8>, u32, u32)>, // (compressed, uncompressed_len, crc32)
    scratch: Vec<u8>,
    compressor: Compress,
}

impl PackBuilder {
    pub(crate) fn with_capacity(capacity: usize) -> Self {
        Self {
            frames: Vec::with_capacity(capacity),
            scratch: Vec::new(),
            compressor: Compress::new(Compression::fast(), false),
        }
    }

    pub(crate) fn push(&mut self, html: &str, sentences: &[String]) -> Result<()> {
        if self.frames.len() >= MAX_SECTIONS as usize {
            return Err(CoreError::Invalid { detail: "too many sections".into() });
        }
        encode_frame(html, sentences, &mut self.scratch)?;
        let uncompressed_len = u32::try_from(self.scratch.len())
            .map_err(|_| CoreError::Invalid { detail: "section frame too large".into() })?;
        let crc = crc32_of(&self.scratch);
        let compressed = compress_with(&mut self.compressor, &self.scratch)?;
        self.frames.push((compressed, uncompressed_len, crc));
        Ok(())
    }

    pub(crate) fn write_to(self, dir: &Path) -> Result<()> {
        let count = u32::try_from(self.frames.len())
            .map_err(|_| CoreError::Invalid { detail: "too many sections".into() })?;
        let data_start = data_start_offset(count)?;
        let mut entries = Vec::with_capacity(self.frames.len());
        let mut offset = data_start;
        for (compressed, uncompressed_len, crc32) in &self.frames {
            let comp_len = u32::try_from(compressed.len())
                .map_err(|_| CoreError::Invalid { detail: "compressed section too large".into() })?;
            entries.push(IndexEntry {
                offset,
                compressed_len: comp_len,
                uncompressed_len: *uncompressed_len,
                crc32: *crc32,
            });
            offset = offset.checked_add(u64::from(comp_len)).ok_or_else(corrupt)?;
        }

        write_pack_atomic(dir, &entries, |out| {
            for (compressed, _, _) in &self.frames {
                out.write_all(compressed)?;
            }
            Ok(())
        })
    }
}

/// Reusable reader that opens `sections.pak` once, validates and caches the index table, and
/// reuses decompression buffers across all sections (`O(1)` syscalls per chapter instead of 8).
pub(crate) struct PackReader {
    file: File,
    entries: Vec<IndexEntry>,
    comp_buf: Vec<u8>,
    raw_buf: Vec<u8>,
}

impl PackReader {
    /// Opens `<dir>/sections.pak`. Returns `Ok(None)` if `sections.pak` does not exist.
    pub(crate) fn open(dir: &Path) -> Result<Option<Self>> {
        let pack = dir.join(PACK_FILE);
        let mut file = match File::open(&pack) {
            Ok(f) => f,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        let file_len = file.metadata()?.len();
        let count = read_header(&mut file)?;
        let entries = read_all_index_entries(&mut file, count, file_len)?;
        Ok(Some(Self {
            file,
            entries,
            comp_buf: Vec::new(),
            raw_buf: Vec::new(),
        }))
    }

    pub(crate) fn read_html(&mut self, n: u32) -> Result<String> {
        self.load_frame(n)?;
        let (html_bytes, _) = split_html_slice(&self.raw_buf)?;
        Ok(std::str::from_utf8(html_bytes).map_err(|_| corrupt())?.to_string())
    }

    pub(crate) fn read_sentences(&mut self, n: u32) -> Result<Vec<String>> {
        self.load_frame(n)?;
        let (_, rest) = split_html_slice(&self.raw_buf)?;
        decode_sentences(rest)
    }

    #[cfg(test)]
    pub(crate) fn read_section(&mut self, n: u32) -> Result<(String, Vec<String>)> {
        self.load_frame(n)?;
        let (html_bytes, rest) = split_html_slice(&self.raw_buf)?;
        let html = std::str::from_utf8(html_bytes).map_err(|_| corrupt())?.to_string();
        let sentences = decode_sentences(rest)?;
        Ok((html, sentences))
    }

    fn load_frame(&mut self, n: u32) -> Result<()> {
        let entry = *self.entries.get(n as usize).ok_or_else(|| CoreError::not_found("section"))?;
        self.file.seek(SeekFrom::Start(entry.offset))?;
        self.comp_buf.resize(entry.compressed_len as usize, 0);
        self.file.read_exact(&mut self.comp_buf).map_err(|_| corrupt())?;
        decompress_and_verify(&self.comp_buf, entry, &mut self.raw_buf)
    }
}

/// Reads the normalized HTML of section `n` from `<dir>/sections.pak`.
/// Returns `Ok(None)` when `sections.pak` does not exist.
pub(crate) fn read_html(dir: &Path, n: u32) -> Result<Option<String>> {
    let Some(frame) = read_single_frame(dir, n)? else { return Ok(None) };
    let (html_bytes, _) = split_html_slice(&frame)?;
    Ok(Some(std::str::from_utf8(html_bytes).map_err(|_| corrupt())?.to_string()))
}

/// Reads the sentence list of section `n` from `<dir>/sections.pak`.
/// Returns `Ok(None)` when `sections.pak` does not exist.
pub(crate) fn read_sentences(dir: &Path, n: u32) -> Result<Option<Vec<String>>> {
    let Some(frame) = read_single_frame(dir, n)? else { return Ok(None) };
    let (_, rest) = split_html_slice(&frame)?;
    Ok(Some(decode_sentences(rest)?))
}

/// Reads both normalized HTML and sentence list in a single decompress (used by 文字版 polish).
pub(crate) fn read_section(dir: &Path, n: u32) -> Result<Option<(String, Vec<String>)>> {
    let Some(frame) = read_single_frame(dir, n)? else { return Ok(None) };
    let (html_bytes, rest) = split_html_slice(&frame)?;
    let html = std::str::from_utf8(html_bytes).map_err(|_| corrupt())?.to_string();
    let sentences = decode_sentences(rest)?;
    Ok(Some((html, sentences)))
}

/// Replaces section `n`'s HTML and sentences atomically (used by 有声书 文字版 polish).
/// Uses at most 2 contiguous range copies for unchanged sections (`O(1)` seeks instead of `O(S)`).
pub(crate) fn update_section(dir: &Path, n: u32, html: &str, sentences: &[String]) -> Result<()> {
    let lock = dir_lock(dir);
    let _guard = lock.lock().unwrap_or_else(|e| e.into_inner());
    let pack = dir.join(PACK_FILE);
    if pack.is_file() {
        let mut raw = Vec::new();
        encode_frame(html, sentences, &mut raw)?;
        let new_uncompressed = u32::try_from(raw.len())
            .map_err(|_| CoreError::Invalid { detail: "section frame too large".into() })?;
        let new_crc = crc32_of(&raw);
        let mut comp = Compress::new(Compression::fast(), false);
        let new_compressed = compress_with(&mut comp, &raw)?;
        let new_comp_len = u32::try_from(new_compressed.len())
            .map_err(|_| CoreError::Invalid { detail: "compressed section too large".into() })?;

        let mut src = File::open(&pack)?;
        let file_len = src.metadata()?.len();
        let count = read_header(&mut src)?;
        if n >= count {
            return Err(CoreError::not_found("section"));
        }
        let old_entries = read_all_index_entries(&mut src, count, file_len)?;
        let data_start = data_start_offset(count)?;

        let mut new_entries = Vec::with_capacity(old_entries.len());
        let mut offset = data_start;
        for (i, old) in old_entries.iter().enumerate() {
            let (comp_len, uncomp_len, crc32) = if i == n as usize {
                (new_comp_len, new_uncompressed, new_crc)
            } else {
                (old.compressed_len, old.uncompressed_len, old.crc32)
            };
            new_entries.push(IndexEntry {
                offset,
                compressed_len: comp_len,
                uncompressed_len: uncomp_len,
                crc32,
            });
            offset = offset.checked_add(u64::from(comp_len)).ok_or_else(corrupt)?;
        }

        // Check whether existing frames are strictly contiguous in index order so we can copy
        // prefix and suffix in at most 2 bulk range transfers.
        let contiguous = old_entries.iter().scan(data_start, |expected, e| {
            let ok = e.offset == *expected;
            *expected = expected.saturating_add(u64::from(e.compressed_len));
            Some(ok)
        }).all(|ok| ok);

        let target_idx = n as usize;
        let prefix_len = old_entries[target_idx].offset.saturating_sub(data_start);
        let suffix_start = old_entries[target_idx]
            .offset
            .checked_add(u64::from(old_entries[target_idx].compressed_len))
            .ok_or_else(corrupt)?;
        let old_end = old_entries
            .last()
            .and_then(|e| e.offset.checked_add(u64::from(e.compressed_len)))
            .unwrap_or(data_start);
        let suffix_len = old_end.saturating_sub(suffix_start);

        // Build into temp file while `src` is open, then drop `src` BEFORE rename (critical on Windows).
        let tmp = temp_pack_path(dir);
        let write_result = (|| -> Result<()> {
            let out_file = File::create(&tmp)?;
            let mut out = BufWriter::new(out_file);
            write_header_and_index(&mut out, &new_entries)?;
            if contiguous {
                if prefix_len > 0 {
                    src.seek(SeekFrom::Start(data_start))?;
                    let copied = io::copy(&mut Read::by_ref(&mut src).take(prefix_len), &mut out)?;
                    if copied != prefix_len {
                        return Err(corrupt());
                    }
                }
                out.write_all(&new_compressed)?;
                if suffix_len > 0 {
                    src.seek(SeekFrom::Start(suffix_start))?;
                    let copied = io::copy(&mut Read::by_ref(&mut src).take(suffix_len), &mut out)?;
                    if copied != suffix_len {
                        return Err(corrupt());
                    }
                }
            } else {
                for (i, old) in old_entries.iter().enumerate() {
                    if i == target_idx {
                        out.write_all(&new_compressed)?;
                    } else {
                        src.seek(SeekFrom::Start(old.offset))?;
                        let copied = io::copy(
                            &mut Read::by_ref(&mut src).take(u64::from(old.compressed_len)),
                            &mut out,
                        )?;
                        if copied != u64::from(old.compressed_len) {
                            return Err(corrupt());
                        }
                    }
                }
            }
            out.flush()?;
            out.get_ref().sync_all()?;
            Ok(())
        })();
        drop(src);

        if let Err(err) = write_result {
            let _ = fs::remove_file(&tmp);
            return Err(err);
        }
        if let Err(err) = fs::rename(&tmp, &pack) {
            let _ = fs::remove_file(&tmp);
            return Err(err.into());
        }
        return Ok(());
    }

    let legacy_dir = dir.join("s");
    if legacy_dir.is_dir() {
        let json = serde_json::to_string(sentences)
            .map_err(|e| CoreError::Invalid { detail: e.to_string() })?;
        write_file_atomic(&legacy_dir.join(format!("{n}.json")), json.as_bytes())?;
        write_file_atomic(&legacy_dir.join(format!("{n}.html")), html.as_bytes())?;
        return Ok(());
    }

    Err(CoreError::not_found("section"))
}

/// Compacts a legacy uncompressed `s/` directory into `sections.pak` in place, preserving the
/// original modification timestamp so cold books never jump to the top of LRU.
/// Also cleans up any leftover `s/` folder if `sections.pak` already exists.
/// Returns net bytes freed on disk.
pub(crate) fn compact_legacy_dir(dir: &Path, expected_sections: usize) -> Result<u64> {
    let lock = dir_lock(dir);
    let _guard = lock.lock().unwrap_or_else(|e| e.into_inner());
    let legacy_dir = dir.join("s");
    if !legacy_dir.is_dir() {
        return Ok(0);
    }
    let pack = dir.join(PACK_FILE);
    if pack.is_file() {
        // Leftover `s/` from an interrupted or previously locked cleanup: remove it if `sections.pak` is valid.
        let old_bytes = dir_bytes(&legacy_dir);
        return match fs::remove_dir_all(&legacy_dir) {
            Ok(()) => Ok(old_bytes),
            Err(_) => Ok(0),
        };
    }
    if expected_sections == 0 {
        return Ok(0);
    }
    let old_mtime = fs::metadata(&legacy_dir).ok().and_then(|m| m.modified().ok());
    let old_bytes = dir_bytes(&legacy_dir);
    let mut builder = PackBuilder::with_capacity(expected_sections);
    for i in 0..expected_sections {
        let Ok(html) = fs::read_to_string(legacy_dir.join(format!("{i}.html"))) else {
            return Ok(0);
        };
        let Ok(json) = fs::read_to_string(legacy_dir.join(format!("{i}.json"))) else {
            return Ok(0);
        };
        let Ok(sentences) = serde_json::from_str::<Vec<String>>(&json) else {
            return Ok(0);
        };
        builder.push(&html, &sentences)?;
    }
    builder.write_to(dir)?;
    if let Some(ts) = old_mtime
        && let Ok(file) = File::options().write(true).open(&pack)
    {
        let _ = file.set_modified(ts);
    }
    let new_bytes = fs::metadata(&pack).map(|m| m.len()).unwrap_or(0);
    match fs::remove_dir_all(&legacy_dir) {
        Ok(()) => Ok(old_bytes.saturating_sub(new_bytes)),
        Err(_) => Ok(0),
    }
}

/// Inspects `<dir>`'s section cache in at most 2 `stat` calls (plus recursive size only if legacy `s/` exists).
/// Returns `None` when neither `sections.pak` nor `s/` exists.
pub(crate) fn inspect_cache(dir: &Path) -> Option<CacheInfo> {
    let pack_meta = fs::metadata(dir.join(PACK_FILE)).ok().filter(|m| m.is_file());
    let legacy_meta = fs::metadata(dir.join("s")).ok().filter(|m| m.is_dir());
    if pack_meta.is_none() && legacy_meta.is_none() {
        return None;
    }
    let pack_bytes = pack_meta.as_ref().map_or(0, |m| m.len());
    let legacy_bytes = if legacy_meta.is_some() { dir_bytes(&dir.join("s")) } else { 0 };
    let mtime_ms = pack_meta
        .as_ref()
        .or(legacy_meta.as_ref())
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    Some(CacheInfo {
        bytes: pack_bytes.saturating_add(legacy_bytes),
        mtime_ms,
        has_legacy: legacy_meta.is_some(),
    })
}

/// Whether the book directory currently holds section data (`sections.pak` or legacy `s/`).
pub(crate) fn has_cache(dir: &Path) -> bool {
    dir.join(PACK_FILE).is_file() || dir.join("s").is_dir()
}

/// Updates `sections.pak` modification time so LRU eviction knows the book was recently opened.
pub(crate) fn touch_cache(dir: &Path) {
    let pack = dir.join(PACK_FILE);
    if let Ok(file) = File::options().write(true).open(&pack) {
        let _ = file.set_modified(SystemTime::now());
    }
}

/// Removes `sections.pak` and/or legacy `s/` inside `dir` under the per-book lock.
/// Never touches `book.json`, `cover.*`, `original.*`, `.local-source`, `layout.json`, or `r/`.
pub(crate) fn remove_cache(dir: &Path) -> Result<u64> {
    let lock = dir_lock(dir);
    let _guard = lock.lock().unwrap_or_else(|e| e.into_inner());
    let mut freed = 0u64;
    let pack = dir.join(PACK_FILE);
    if let Ok(meta) = fs::metadata(&pack)
        && meta.is_file()
    {
        fs::remove_file(&pack)?;
        freed = freed.saturating_add(meta.len());
    }
    let legacy = dir.join("s");
    if legacy.is_dir() {
        let legacy_bytes = dir_bytes(&legacy);
        fs::remove_dir_all(&legacy)?;
        freed = freed.saturating_add(legacy_bytes);
    }
    Ok(freed)
}

/// Sweeps any crashed `.sections.pak-*` temporary files in `dir` (startup housekeeping only).
pub(crate) fn sweep_temp_files(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        if let Some(name) = entry.file_name().to_str()
            && name.starts_with(TEMP_PREFIX)
        {
            let _ = fs::remove_file(entry.path());
        }
    }
}

fn dir_bytes(path: &Path) -> u64 {
    if !path.is_dir() {
        return 0;
    }
    let mut total = 0u64;
    let Ok(entries) = fs::read_dir(path) else { return 0 };
    for entry in entries.flatten() {
        let p = entry.path();
        if let Ok(meta) = entry.metadata() {
            if meta.is_file() {
                total = total.saturating_add(meta.len());
            } else if meta.is_dir() {
                total = total.saturating_add(dir_bytes(&p));
            }
        }
    }
    total
}

fn temp_pack_path(dir: &Path) -> PathBuf {
    dir.join(format!("{TEMP_PREFIX}{:016x}", unique_nonce()))
}

fn write_file_atomic(target: &Path, bytes: &[u8]) -> Result<()> {
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    let tmp = parent.join(format!(".tmp-{:016x}", unique_nonce()));
    let res = (|| -> io::Result<()> {
        let mut f = File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        Ok(())
    })();
    if let Err(e) = res {
        let _ = fs::remove_file(&tmp);
        return Err(e.into());
    }
    if let Err(e) = fs::rename(&tmp, target) {
        let _ = fs::remove_file(&tmp);
        return Err(e.into());
    }
    Ok(())
}

fn write_pack_atomic(
    dir: &Path,
    entries: &[IndexEntry],
    write_payload: impl FnOnce(&mut BufWriter<File>) -> Result<()>,
) -> Result<()> {
    let tmp = temp_pack_path(dir);
    let write_result = (|| -> Result<()> {
        let file = File::create(&tmp)?;
        let mut out = BufWriter::new(file);
        write_header_and_index(&mut out, entries)?;
        write_payload(&mut out)?;
        out.flush()?;
        out.get_ref().sync_all()?;
        Ok(())
    })();
    if let Err(err) = write_result {
        let _ = fs::remove_file(&tmp);
        return Err(err);
    }
    if let Err(err) = fs::rename(&tmp, dir.join(PACK_FILE)) {
        let _ = fs::remove_file(&tmp);
        return Err(err.into());
    }
    Ok(())
}

fn write_header_and_index(out: &mut impl Write, entries: &[IndexEntry]) -> io::Result<()> {
    let count = entries.len() as u32;
    out.write_all(MAGIC)?;
    out.write_all(&VERSION.to_le_bytes())?;
    out.write_all(&0u16.to_le_bytes())?;
    out.write_all(&count.to_le_bytes())?;
    for entry in entries {
        out.write_all(&entry.offset.to_le_bytes())?;
        out.write_all(&entry.compressed_len.to_le_bytes())?;
        out.write_all(&entry.uncompressed_len.to_le_bytes())?;
        out.write_all(&entry.crc32.to_le_bytes())?;
    }
    Ok(())
}

fn encode_frame(html: &str, sentences: &[String], buf: &mut Vec<u8>) -> Result<()> {
    let html_bytes = html.as_bytes();
    let html_len = u32::try_from(html_bytes.len())
        .map_err(|_| CoreError::Invalid { detail: "section html too large".into() })?;
    let sent_count = u32::try_from(sentences.len())
        .map_err(|_| CoreError::Invalid { detail: "too many sentences".into() })?;
    let mut est = 8usize
        .checked_add(html_bytes.len())
        .ok_or_else(|| CoreError::Invalid { detail: "section frame too large".into() })?;
    for s in sentences {
        est = est
            .checked_add(4)
            .and_then(|v| v.checked_add(s.len()))
            .ok_or_else(|| CoreError::Invalid { detail: "section frame too large".into() })?;
        if est > MAX_FRAME_UNCOMPRESSED {
            return Err(CoreError::Invalid { detail: "section frame too large".into() });
        }
    }
    buf.clear();
    buf.reserve(est);
    buf.extend_from_slice(&html_len.to_le_bytes());
    buf.extend_from_slice(html_bytes);
    buf.extend_from_slice(&sent_count.to_le_bytes());
    for s in sentences {
        let s_bytes = s.as_bytes();
        let s_len = u32::try_from(s_bytes.len())
            .map_err(|_| CoreError::Invalid { detail: "sentence too large".into() })?;
        buf.extend_from_slice(&s_len.to_le_bytes());
        buf.extend_from_slice(s_bytes);
    }
    Ok(())
}

fn crc32_of(bytes: &[u8]) -> u32 {
    let mut crc = Crc::new();
    crc.update(bytes);
    crc.sum()
}

fn compress_with(comp: &mut Compress, raw: &[u8]) -> Result<Vec<u8>> {
    comp.reset();
    let mut out = Vec::with_capacity((raw.len() / 3).max(64));
    let mut input = raw;
    loop {
        let before_in = comp.total_in();
        let before_out = comp.total_out();
        if out.capacity() - out.len() < 1024 {
            out.reserve(4096);
        }
        let status = comp
            .compress_vec(input, &mut out, FlushCompress::Finish)
            .map_err(|e| CoreError::Io { detail: e.to_string() })?;
        let consumed = (comp.total_in() - before_in) as usize;
        input = &input[consumed..];
        match status {
            Status::StreamEnd => break,
            Status::Ok | Status::BufError => {
                if comp.total_in() == before_in && comp.total_out() == before_out {
                    out.reserve(out.capacity().max(4096));
                }
            }
        }
    }
    if out.is_empty() || out.len() > MAX_FRAME_COMPRESSED {
        return Err(CoreError::Invalid { detail: "compressed section too large".into() });
    }
    Ok(out)
}

fn data_start_offset(count: u32) -> Result<u64> {
    HEADER_LEN
        .checked_add(u64::from(count).checked_mul(INDEX_ENTRY_LEN).ok_or_else(corrupt)?)
        .ok_or_else(corrupt)
}

fn read_header(file: &mut File) -> Result<u32> {
    let mut header = [0u8; HEADER_LEN as usize];
    file.read_exact(&mut header).map_err(|_| corrupt())?;
    if &header[0..4] != MAGIC {
        return Err(corrupt());
    }
    let version = u16::from_le_bytes([header[4], header[5]]);
    let flags = u16::from_le_bytes([header[6], header[7]]);
    if version != VERSION || flags != 0 {
        return Err(corrupt());
    }
    let count = u32::from_le_bytes([header[8], header[9], header[10], header[11]]);
    if count > MAX_SECTIONS {
        return Err(corrupt());
    }
    Ok(count)
}

fn parse_index_entry(bytes: &[u8; INDEX_ENTRY_LEN as usize], min_offset: u64, file_len: u64) -> Result<IndexEntry> {
    let offset = u64::from_le_bytes(bytes[0..8].try_into().unwrap());
    let compressed_len = u32::from_le_bytes(bytes[8..12].try_into().unwrap());
    let uncompressed_len = u32::from_le_bytes(bytes[12..16].try_into().unwrap());
    let crc32 = u32::from_le_bytes(bytes[16..20].try_into().unwrap());
    let end = offset.checked_add(u64::from(compressed_len)).ok_or_else(corrupt)?;
    if offset < min_offset
        || end > file_len
        || compressed_len == 0
        || compressed_len as usize > MAX_FRAME_COMPRESSED
        || (uncompressed_len as usize) < MIN_FRAME_UNCOMPRESSED
        || uncompressed_len as usize > MAX_FRAME_UNCOMPRESSED
    {
        return Err(corrupt());
    }
    Ok(IndexEntry {
        offset,
        compressed_len,
        uncompressed_len,
        crc32,
    })
}

fn read_all_index_entries(file: &mut File, count: u32, file_len: u64) -> Result<Vec<IndexEntry>> {
    let min_offset = data_start_offset(count)?;
    if min_offset > file_len {
        return Err(corrupt());
    }
    let table_bytes = (min_offset - HEADER_LEN) as usize;
    let mut raw = vec![0u8; table_bytes];
    file.read_exact(&mut raw).map_err(|_| corrupt())?;
    let mut entries = Vec::with_capacity(count as usize);
    for chunk in raw.chunks_exact(INDEX_ENTRY_LEN as usize) {
        let arr: &[u8; INDEX_ENTRY_LEN as usize] = chunk.try_into().unwrap();
        entries.push(parse_index_entry(arr, min_offset, file_len)?);
    }
    Ok(entries)
}

fn read_single_frame(dir: &Path, n: u32) -> Result<Option<Vec<u8>>> {
    let pack = dir.join(PACK_FILE);
    let mut file = match File::open(&pack) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.into()),
    };
    let file_len = file.metadata()?.len();
    let count = read_header(&mut file)?;
    if n >= count {
        return Err(CoreError::not_found("section"));
    }
    let min_offset = data_start_offset(count)?;
    if min_offset > file_len {
        return Err(corrupt());
    }
    let entry_pos = HEADER_LEN
        .checked_add(u64::from(n).checked_mul(INDEX_ENTRY_LEN).ok_or_else(corrupt)?)
        .ok_or_else(corrupt)?;
    file.seek(SeekFrom::Start(entry_pos))?;
    let mut entry_bytes = [0u8; INDEX_ENTRY_LEN as usize];
    file.read_exact(&mut entry_bytes).map_err(|_| corrupt())?;
    let entry = parse_index_entry(&entry_bytes, min_offset, file_len)?;

    file.seek(SeekFrom::Start(entry.offset))?;
    let mut compressed = vec![0u8; entry.compressed_len as usize];
    file.read_exact(&mut compressed).map_err(|_| corrupt())?;

    let mut out = Vec::new();
    decompress_and_verify(&compressed, entry, &mut out)?;
    Ok(Some(out))
}

fn decompress_and_verify(compressed: &[u8], entry: IndexEntry, out: &mut Vec<u8>) -> Result<()> {
    let expected = entry.uncompressed_len as usize;
    out.clear();
    // Bounded initial preallocation prevents 30-byte forged headers from OOMing with 128 MiB allocs.
    let target_cap = expected.min(INITIAL_FRAME_CAP);
    if out.capacity() < target_cap {
        out.reserve(target_cap - out.len());
    }
    let mut decoder = DeflateDecoder::new(compressed).take(expected as u64 + 1);
    decoder.read_to_end(out).map_err(|_| corrupt())?;
    if out.len() != expected || crc32_of(out) != entry.crc32 {
        return Err(corrupt());
    }
    Ok(())
}

fn split_html_slice(frame: &[u8]) -> Result<(&[u8], &[u8])> {
    if frame.len() < 4 {
        return Err(corrupt());
    }
    let html_len = u32::from_le_bytes(frame[0..4].try_into().unwrap()) as usize;
    let end = 4usize.checked_add(html_len).ok_or_else(corrupt)?;
    if end > frame.len() {
        return Err(corrupt());
    }
    Ok((&frame[4..end], &frame[end..]))
}

fn decode_sentences(mut rest: &[u8]) -> Result<Vec<String>> {
    if rest.len() < 4 {
        return Err(corrupt());
    }
    let count = u32::from_le_bytes(rest[0..4].try_into().unwrap()) as usize;
    rest = &rest[4..];
    if count > rest.len() / 4 {
        return Err(corrupt());
    }
    let mut out = Vec::with_capacity(count.min(INITIAL_SENTENCES_CAP));
    for _ in 0..count {
        if rest.len() < 4 {
            return Err(corrupt());
        }
        let len = u32::from_le_bytes(rest[0..4].try_into().unwrap()) as usize;
        rest = &rest[4..];
        if len > rest.len() {
            return Err(corrupt());
        }
        let s = std::str::from_utf8(&rest[..len]).map_err(|_| corrupt())?;
        out.push(s.to_string());
        rest = &rest[len..];
    }
    if !rest.is_empty() {
        return Err(corrupt());
    }
    Ok(out)
}

fn corrupt() -> CoreError {
    CoreError::Invalid { detail: "corrupt sections pack".into() }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("yuyue-sections-{name}-{:016x}", unique_nonce()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn pack_round_trip_update_reader_and_compression_ratio() {
        let dir = temp_dir("roundtrip");
        let s0_sentences: Vec<String> = (0..40)
            .map(|i| format!("这是第{i}句测试正文，包含中文标点、English words 与数字 {i}。"))
            .collect();
        let s0_html: String = s0_sentences
            .iter()
            .enumerate()
            .map(|(i, s)| format!(r#"<p><span class="s" data-s="{i}">{s}</span></p>"#))
            .collect();
        let s1_sentences = vec!["第二章开始。".to_string(), "「引号里的内容。」".to_string()];
        let s1_html = r#"<h2><span class="s" data-s="0">第二章开始。</span></h2><p><span class="s" data-s="1">「引号里的内容。」</span></p>"#.to_string();

        let raw_legacy_bytes = s0_html.len()
            + serde_json::to_string(&s0_sentences).unwrap().len()
            + s1_html.len()
            + serde_json::to_string(&s1_sentences).unwrap().len();

        let mut builder = PackBuilder::with_capacity(2);
        builder.push(&s0_html, &s0_sentences).unwrap();
        builder.push(&s1_html, &s1_sentences).unwrap();
        builder.write_to(&dir).unwrap();

        let packed_bytes = fs::metadata(dir.join(PACK_FILE)).unwrap().len() as usize;
        assert!(
            packed_bytes * 3 < raw_legacy_bytes,
            "expected >3x compression: packed={packed_bytes} vs legacy={raw_legacy_bytes}"
        );

        // Single-open PackReader matches one-shot reads.
        let mut reader = PackReader::open(&dir).unwrap().unwrap();
        assert_eq!(reader.read_html(0).unwrap(), s0_html);
        assert_eq!(reader.read_sentences(0).unwrap(), s0_sentences);
        assert_eq!(reader.read_section(1).unwrap(), (s1_html.clone(), s1_sentences.clone()));
        assert!(matches!(reader.read_html(2), Err(CoreError::NotFound { .. })));
        drop(reader);

        // Single-section in-place update keeps untouched sections identical.
        let updated_sentences = vec!["第二章开始。".to_string(), "「修订后的内容。」".to_string()];
        let updated_html = r#"<h2><span class="s" data-s="0">第二章开始。</span></h2><p><span class="s" data-s="1">「修订后的内容。」</span></p>"#;
        update_section(&dir, 1, updated_html, &updated_sentences).unwrap();
        assert_eq!(read_html(&dir, 0).unwrap().as_deref(), Some(s0_html.as_str()));
        assert_eq!(read_sentences(&dir, 0).unwrap().as_ref(), Some(&s0_sentences));
        assert_eq!(read_section(&dir, 1).unwrap(), Some((updated_html.to_string(), updated_sentences.clone())));

        let freed = remove_cache(&dir).unwrap();
        assert!(freed > 0);
        assert!(inspect_cache(&dir).is_none());
        assert_eq!(read_html(&dir, 0).unwrap(), None);
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn rejects_corrupt_truncated_crc_flipped_and_length_forged_packs() {
        let dir = temp_dir("corrupt");
        fs::write(dir.join(PACK_FILE), b"BAD!").unwrap();
        assert!(matches!(read_html(&dir, 0), Err(CoreError::Invalid { .. })));

        // Forged 128 MiB uncompressed_len in a 34-byte pack must reject immediately without OOM.
        let mut forged = Vec::new();
        forged.extend_from_slice(MAGIC);
        forged.extend_from_slice(&VERSION.to_le_bytes());
        forged.extend_from_slice(&0u16.to_le_bytes());
        forged.extend_from_slice(&1u32.to_le_bytes());
        forged.extend_from_slice(&(HEADER_LEN + INDEX_ENTRY_LEN).to_le_bytes());
        forged.extend_from_slice(&2u32.to_le_bytes());
        forged.extend_from_slice(&(MAX_FRAME_UNCOMPRESSED as u32).to_le_bytes());
        forged.extend_from_slice(&0u32.to_le_bytes());
        forged.extend_from_slice(&[0x03, 0x00]); // empty deflate block
        fs::write(dir.join(PACK_FILE), &forged).unwrap();
        assert!(matches!(read_sentences(&dir, 0), Err(CoreError::Invalid { .. })));

        // Valid pack with 1 flipped CRC bit must fail integrity check.
        let mut builder = PackBuilder::with_capacity(1);
        builder.push("<p>ok</p>", &["ok".to_string()]).unwrap();
        builder.write_to(&dir).unwrap();
        let mut bytes = fs::read(dir.join(PACK_FILE)).unwrap();
        bytes[28] ^= 0x01; // flip bit in crc32 field of entry 0
        fs::write(dir.join(PACK_FILE), &bytes).unwrap();
        assert!(matches!(read_html(&dir, 0), Err(CoreError::Invalid { .. })));

        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn compacts_legacy_s_directory_and_preserves_mtime() {
        let dir = temp_dir("compact");
        fs::create_dir_all(dir.join("s")).unwrap();
        fs::write(dir.join("s/0.html"), r#"<p><span class="s" data-s="0">你好世界。</span></p>"#).unwrap();
        fs::write(dir.join("s/0.json"), r#"["你好世界。"]"#).unwrap();
        let before = inspect_cache(&dir).unwrap();
        assert!(before.has_legacy && !dir.join(PACK_FILE).is_file());

        compact_legacy_dir(&dir, 1).unwrap();
        let after = inspect_cache(&dir).unwrap();
        assert!(dir.join(PACK_FILE).is_file() && !after.has_legacy);
        assert_eq!(read_html(&dir, 0).unwrap().as_deref(), Some(r#"<p><span class="s" data-s="0">你好世界。</span></p>"#));
        assert_eq!(read_sentences(&dir, 0).unwrap(), Some(vec!["你好世界。".to_string()]));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn concurrent_update_section_never_loses_edits() {
        let dir = temp_dir("concurrent-update");
        let mut builder = PackBuilder::with_capacity(4);
        for i in 0..4 {
            builder.push(&format!("<p>orig-{i}</p>"), &[format!("orig-{i}")]).unwrap();
        }
        builder.write_to(&dir).unwrap();

        let handles: Vec<_> = (0..4u32)
            .map(|i| {
                let d = dir.clone();
                std::thread::spawn(move || {
                    update_section(&d, i, &format!("<p>new-{i}</p>"), &[format!("new-{i}")]).unwrap();
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        for i in 0..4u32 {
            assert_eq!(read_section(&dir, i).unwrap(), Some((format!("<p>new-{i}</p>"), vec![format!("new-{i}")])));
        }
        fs::remove_dir_all(&dir).unwrap();
    }

    proptest::proptest! {
        #[test]
        fn prop_pack_roundtrip_and_update_preserve_all_sections(
            sections in proptest::collection::vec(
                (
                    ".{0,120}",
                    proptest::collection::vec(".{0,60}", 0..8),
                ),
                1..8,
            ),
            update_idx in 0usize..8,
            new_html in ".{0,120}",
            new_sents in proptest::collection::vec(".{0,60}", 0..8),
        ) {
            let dir = temp_dir("prop");
            let mut builder = PackBuilder::with_capacity(sections.len());
            for (html, sents) in &sections {
                builder.push(html, sents).unwrap();
            }
            builder.write_to(&dir).unwrap();

            let mut reader = PackReader::open(&dir).unwrap().unwrap();
            for (i, (html, sents)) in sections.iter().enumerate() {
                proptest::prop_assert_eq!(reader.read_html(i as u32).unwrap(), html.clone());
                proptest::prop_assert_eq!(reader.read_sentences(i as u32).unwrap(), sents.clone());
            }
            drop(reader);

            let target = update_idx % sections.len();
            update_section(&dir, target as u32, &new_html, &new_sents).unwrap();
            let mut reader = PackReader::open(&dir).unwrap().unwrap();
            for (i, (html, sents)) in sections.iter().enumerate() {
                if i == target {
                    proptest::prop_assert_eq!(reader.read_section(i as u32).unwrap(), (new_html.clone(), new_sents.clone()));
                } else {
                    proptest::prop_assert_eq!(reader.read_section(i as u32).unwrap(), (html.clone(), sents.clone()));
                }
            }
            let _ = fs::remove_dir_all(&dir);
        }

        #[test]
        fn prop_arbitrary_corrupt_bytes_never_panic_or_oom(data in proptest::collection::vec(proptest::num::u8::ANY, 0..256)) {
            let dir = temp_dir("fuzz");
            fs::write(dir.join(PACK_FILE), &data).unwrap();
            let _ = read_html(&dir, 0);
            let _ = read_sentences(&dir, 0);
            let _ = PackReader::open(&dir);
            let _ = fs::remove_dir_all(&dir);
        }
    }
}
