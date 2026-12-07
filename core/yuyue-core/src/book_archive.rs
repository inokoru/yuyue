use std::borrow::Cow;
use std::fs::{self, File};
use std::io::{self, BufReader, Read};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::UNIX_EPOCH;

use zip::ZipArchive;

use crate::api::YuyueCore;
use crate::audiobook::import::AUDIO_EXTENSIONS;
use crate::error::{CoreError, Result};
use crate::i18n::tr;

const MAX_BOOKS: usize = 2_000;
const MAX_BOOK_BYTES: u64 = 256 * 1024 * 1024;
const MAX_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;
const MAX_CACHED_ARCHIVES: usize = 4;

type ZipStamp = (PathBuf, u64, u128);

struct CachedZip {
    stamp: ZipStamp,
    zip: ZipArchive<BufReader<File>>,
}

static ZIP_CACHE: OnceLock<Mutex<Vec<CachedZip>>> = OnceLock::new();

fn with_cached_zip<T>(
    path: &Path,
    f: impl FnOnce(&mut ZipArchive<BufReader<File>>) -> Result<T>,
) -> Result<T> {
    let meta = fs::metadata(path)?;
    let mtime_ns = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let stamp: ZipStamp = (path.to_path_buf(), meta.len(), mtime_ns);
    let cache = ZIP_CACHE.get_or_init(|| Mutex::new(Vec::new()));

    let mut zip = {
        let mut guard = cache.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(pos) = guard.iter().position(|c| c.stamp == stamp) {
            Some(guard.remove(pos).zip)
        } else {
            // Drop any stale handle for the same path whose size/mtime changed.
            guard.retain(|c| c.stamp.0 != path);
            None
        }
    };

    let mut archive = match zip.take() {
        Some(z) => z,
        None => ZipArchive::new(BufReader::new(File::open(path)?))?,
    };
    let result = f(&mut archive);
    if result.is_ok() {
        let mut guard = cache.lock().unwrap_or_else(|e| e.into_inner());
        guard.retain(|c| c.stamp.0 != path);
        if guard.len() >= MAX_CACHED_ARCHIVES {
            guard.remove(0);
        }
        guard.push(CachedZip { stamp, zip: archive });
    }
    result
}

fn is_book_ext(ext: &str) -> bool {
    matches!(
        ext,
        "epub" | "txt" | "text" | "md" | "markdown" | "pdf" | "mobi" | "azw3" | "azw4" | "azw" | "prc"
    )
}

#[derive(Default, uniffi::Record)]
pub struct BookArchive {
    pub files: Vec<String>,
    pub failures: Vec<BookArchiveFailure>,
    pub has_audio: bool,
}

#[derive(Default, uniffi::Record)]
pub struct BookArchiveEntries {
    pub entries: Vec<BookArchiveEntry>,
    pub failures: Vec<BookArchiveFailure>,
    pub has_audio: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct BookArchiveEntry {
    pub index: u32,
    /// Canonical archive-internal path (UTF-8 / GB18030 decoded), used to relocate this entry later.
    pub entry: String,
    /// Safe leaf filename (e.g. `故事.txt`), used for display and fallback title.
    pub name: String,
    pub size: u64,
}

#[derive(uniffi::Record)]
pub struct BookArchiveFailure {
    pub name: String,
    pub reason: String,
}

#[uniffi::export]
impl YuyueCore {
    /// Extracts the books to a caller-owned scratch directory for the platform's usual importer.
    pub fn unzip_books(&self, path: String, into: String) -> Result<BookArchive> {
        unzip_books(Path::new(&path), Path::new(&into))
    }

    /// Scans a book ZIP archive without extracting its entries, for linking books in place.
    pub fn inspect_book_archive(&self, path: String) -> Result<BookArchiveEntries> {
        inspect_book_archive(Path::new(&path))
    }
}

struct ScannedEntry {
    index: usize,
    entry: String,
    name: String,
    size: u64,
    encrypted: bool,
}

enum ScanOutcome {
    HasAudio,
    Books(Vec<ScannedEntry>),
}

fn scan_archive(zip: &mut ZipArchive<BufReader<File>>) -> Result<ScanOutcome> {
    let mut books = Vec::new();
    for index in 0..zip.len() {
        let entry = zip.by_index_data(index)?;
        if !entry.is_file() {
            continue;
        }
        let decoded = entry.name()?;
        let name = archive_name(entry.name_raw(), decoded);
        let Some(leaf) = book_leaf(&name) else {
            continue;
        };
        let Some((stem, ext)) = leaf.rsplit_once('.') else {
            continue;
        };
        let ext = ext.to_ascii_lowercase();
        // Recording archives can include TXT sidecars. Keep them in the audiobook flow.
        if !entry.encrypted() && AUDIO_EXTENSIONS.contains(&ext.as_str()) {
            return Ok(ScanOutcome::HasAudio);
        }
        if !is_book_ext(&ext) {
            continue;
        }
        if matches!(ext.as_str(), "txt" | "text" | "md" | "markdown")
            && matches!(
                stem.trim().to_ascii_lowercase().as_str(),
                "readme"
                    | "license"
                    | "说明"
                    | "說明"
                    | "使用说明"
                    | "使用說明"
                    | "下载说明"
                    | "下載說明"
            )
        {
            continue;
        }
        if books.len() <= MAX_BOOKS {
            books.push(ScannedEntry {
                index,
                entry: canonical_entry_path(&name),
                name: safe_filename(stem, &ext),
                size: entry.size(),
                encrypted: entry.encrypted(),
            });
        }
    }
    if books.len() > MAX_BOOKS {
        return Err(CoreError::Invalid {
            detail: tr(
                "压缩包里的书太多，请分成几个 ZIP 再导入",
                "Split this ZIP into smaller archives and try again.",
            ),
        });
    }
    Ok(ScanOutcome::Books(books))
}

fn plan_books(zip: &mut ZipArchive<BufReader<File>>) -> Result<BookArchiveEntries> {
    let ScanOutcome::Books(books) = scan_archive(zip)? else {
        return Ok(BookArchiveEntries {
            has_audio: true,
            ..BookArchiveEntries::default()
        });
    };

    let mut result = BookArchiveEntries::default();
    let mut remaining = MAX_TOTAL_BYTES;
    for item in books {
        let failure = if item.encrypted {
            tr(
                "这个压缩包设了密码，打不开",
                "This ZIP is password-protected.",
            )
        } else if item.size > MAX_BOOK_BYTES || item.size > remaining {
            tr(
                "解压后的文件太大，无法导入",
                "The extracted file is too large to import.",
            )
        } else {
            remaining -= item.size;
            result.entries.push(BookArchiveEntry {
                index: item.index as u32,
                entry: item.entry,
                name: item.name,
                size: item.size,
            });
            continue;
        };
        result.failures.push(BookArchiveFailure {
            name: item.name,
            reason: failure,
        });
    }
    Ok(result)
}

fn inspect_book_archive(path: &Path) -> Result<BookArchiveEntries> {
    with_cached_zip(path, plan_books)
}

fn unzip_books(path: &Path, into: &Path) -> Result<BookArchive> {
    with_cached_zip(path, |zip| {
        let plan = plan_books(zip)?;
        if plan.has_audio {
            return Ok(BookArchive {
                has_audio: true,
                ..BookArchive::default()
            });
        }
        let mut result = BookArchive {
            files: Vec::with_capacity(plan.entries.len()),
            failures: plan.failures,
            has_audio: false,
        };
        for item in plan.entries {
            let dir = into.join(item.index.to_string());
            let path = dir.join(&item.name);
            match extract_book(zip, item.index as usize, &dir, &path, item.size) {
                Ok(()) => result.files.push(path.to_string_lossy().into_owned()),
                Err(error) => result.failures.push(BookArchiveFailure {
                    name: item.name,
                    reason: match error {
                        CoreError::Io { detail } => detail,
                        CoreError::Empty => tr("这个文件是空的，里面没有内容", "This file is empty."),
                        CoreError::TooLarge => tr(
                            "解压后的文件太大，无法导入",
                            "The extracted file is too large to import.",
                        ),
                        CoreError::PasswordProtected => tr(
                            "这个压缩包设了密码，打不开",
                            "This ZIP is password-protected.",
                        ),
                        CoreError::PermissionDenied => tr(
                            "没有权限读这个文件",
                            "No permission to read this file.",
                        ),
                        CoreError::OutOfSpace => tr(
                            "磁盘空间不足，请清理空间后重新导入",
                            "The disk is full. Free some space, then import.",
                        ),
                        _ => tr(
                            "无法从压缩包读取这个文件",
                            "This file could not be read from the ZIP.",
                        ),
                    },
                }),
            }
        }
        Ok(result)
    })
}

fn canonical_entry_path(name: &str) -> String {
    name.trim_start_matches("./").replace('\\', "/")
}

fn find_entry(
    zip: &mut ZipArchive<BufReader<File>>,
    entry_name: &str,
    entry_index: Option<usize>,
) -> Result<(usize, String, u64)> {
    let target = canonical_entry_path(entry_name);
    let check_index = |zip: &mut ZipArchive<BufReader<File>>, idx: usize| -> Result<Option<(usize, String, u64)>> {
        if idx >= zip.len() {
            return Ok(None);
        }
        let info = zip.by_index_data(idx)?;
        if !info.is_file() {
            return Ok(None);
        }
        let decoded = info.name()?;
        let name = archive_name(info.name_raw(), decoded);
        if canonical_entry_path(&name) != target {
            return Ok(None);
        }
        if info.encrypted() {
            return Err(CoreError::PasswordProtected);
        }
        let size = info.size();
        if size > MAX_BOOK_BYTES {
            return Err(CoreError::TooLarge);
        }
        let leaf = book_leaf(&name).ok_or_else(|| CoreError::bad_book("invalid archive entry"))?;
        let Some((stem, ext)) = leaf.rsplit_once('.') else {
            return Err(CoreError::Unsupported);
        };
        let ext = ext.to_ascii_lowercase();
        if !is_book_ext(&ext) {
            return Err(CoreError::Unsupported);
        }
        Ok(Some((idx, safe_filename(stem, &ext), size)))
    };

    if let Some(idx) = entry_index
        && let Some(found) = check_index(zip, idx)?
    {
        return Ok(found);
    }
    for idx in 0..zip.len() {
        if Some(idx) == entry_index {
            continue;
        }
        if let Some(found) = check_index(zip, idx)? {
            return Ok(found);
        }
    }
    Err(CoreError::not_found(tr(
        "压缩包里找不到这本书了，可能已被修改或删除。",
        "This book is no longer inside the ZIP archive.",
    )))
}

/// Reads a single archive entry's safe leaf name and bytes in memory using the cached ZIP handle.
pub(crate) fn read_entry_with_name(
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
) -> Result<(String, Vec<u8>)> {
    with_cached_zip(archive, |zip| {
        let (idx, leaf, size) = find_entry(zip, entry_name, entry_index)?;
        let mut input = zip.by_index(idx)?.take(size + 1);
        let mut buf = Vec::with_capacity(size.min(4 * 1024 * 1024) as usize);
        let read = input.read_to_end(&mut buf)?;
        if read as u64 != size {
            return Err(CoreError::bad_book("wrong ZIP entry size"));
        }
        Ok((leaf, buf))
    })
}

/// Reads a single archive entry's bytes into memory without writing a temporary file to disk.
pub(crate) fn read_entry_bytes(
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
) -> Result<Vec<u8>> {
    Ok(read_entry_with_name(archive, entry_name, entry_index)?.1)
}

/// Extracts a single archive entry to `dest` (creating parent dirs) and returns its safe leaf name + byte size.
pub(crate) fn extract_entry_to(
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
    dest: &Path,
) -> Result<(String, u64)> {
    with_cached_zip(archive, |zip| {
        let (idx, leaf, size) = find_entry(zip, entry_name, entry_index)?;
        let parent = dest.parent().unwrap_or_else(|| Path::new("."));
        extract_book(zip, idx, parent, dest, size)?;
        Ok((leaf, size))
    })
}

/// Returns the uncompressed byte size of a single archive entry from cached ZIP metadata.
pub(crate) fn entry_uncompressed_size(
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
) -> Option<u64> {
    with_cached_zip(archive, |zip| {
        let (_, _, size) = find_entry(zip, entry_name, entry_index)?;
        Ok(size)
    })
    .ok()
}

/// Streams a single archive entry straight into `hasher` to verify its BLAKE3 book ID with
/// bounded RAM (no full-entry allocation) and cached ZIP metadata.
pub(crate) fn hash_entry(
    archive: &Path,
    entry_name: &str,
    entry_index: Option<usize>,
    prefix: Option<&[u8]>,
) -> Option<String> {
    with_cached_zip(archive, |zip| {
        let (idx, _, size) = find_entry(zip, entry_name, entry_index)?;
        if size == 0 {
            return Err(CoreError::Empty);
        }
        let mut input = zip.by_index(idx)?.take(size + 1);
        let mut hasher = blake3::Hasher::new();
        if let Some(p) = prefix {
            hasher.update(p);
        }
        let mut buf = [0u8; 64 * 1024];
        let mut total = 0u64;
        loop {
            let n = input.read(&mut buf)?;
            if n == 0 {
                break;
            }
            total += n as u64;
            if total > size {
                return Err(CoreError::bad_book("wrong ZIP entry size"));
            }
            hasher.update(&buf[..n]);
        }
        if total != size {
            return Err(CoreError::bad_book("wrong ZIP entry size"));
        }
        Ok(hasher.finalize().to_hex()[..32].to_string())
    })
    .ok()
}

fn archive_name<'a>(raw: &'a [u8], decoded: Cow<'a, str>) -> Cow<'a, str> {
    if std::str::from_utf8(raw).is_ok() {
        return decoded;
    }
    // Older Chinese ZIP tools leave GBK byte names without a UTF-8 flag.
    encoding_rs::GB18030
        .decode_without_bom_handling_and_without_replacement(raw)
        .unwrap_or(decoded)
}

fn book_leaf(name: &str) -> Option<&str> {
    let name = name.trim_start_matches("./");
    let has_drive_prefix =
        matches!(name.as_bytes(), [first, b':', ..] if first.is_ascii_alphabetic());
    if name.starts_with(['/', '\\']) || has_drive_prefix || name.contains('\0') {
        return None;
    }
    let mut leaf = None;
    for part in name.split(['/', '\\']) {
        if part.is_empty() || part.starts_with('.') || part.eq_ignore_ascii_case("__MACOSX") {
            return None;
        }
        leaf = Some(part);
    }
    leaf
}

fn safe_filename(stem: &str, ext: &str) -> String {
    let mut stem = stem.replace(|ch: char| ch.is_control() || ":<>\"|?*".contains(ch), "-");
    if stem.len() > 180 {
        stem.truncate(stem.floor_char_boundary(180));
    }
    let stem = stem.trim_end_matches([' ', '.']);
    let first = stem
        .split('.')
        .next()
        .unwrap_or_default()
        .trim_end()
        .to_ascii_uppercase();
    let reserved = matches!(
        first.as_str(),
        "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
    ) || first
        .strip_prefix("COM")
        .or_else(|| first.strip_prefix("LPT"))
        .is_some_and(|number| {
            matches!(
                number,
                "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
            )
        });
    let prefix = if reserved || stem.is_empty() { "_" } else { "" };
    format!("{prefix}{stem}.{ext}")
}

fn extract_book(
    zip: &mut ZipArchive<BufReader<File>>,
    index: usize,
    dir: &Path,
    path: &Path,
    size: u64,
) -> Result<()> {
    let mut input = zip.by_index(index)?.take(size + 1);
    fs::create_dir_all(dir)?;
    let mut output = File::options().write(true).create_new(true).open(path)?;
    let copied = io::copy(&mut input, &mut output);
    drop(output);
    match copied {
        Ok(written) if written == size => Ok(()),
        other => {
            let _ = fs::remove_file(path);
            other?;
            Err(CoreError::bad_book("wrong ZIP entry size"))
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::Write;
    use std::path::PathBuf;

    use zip::ZipWriter;
    use zip::write::SimpleFileOptions;

    use super::*;

    fn write_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let mut zip = ZipWriter::new(File::create(path).unwrap());
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
        for (name, bytes) in entries {
            zip.start_file(*name, options).unwrap();
            zip.write_all(bytes).unwrap();
        }
        zip.finish().unwrap();
    }

    #[test]
    fn imports_nested_books_from_zip_with_normal_deduplication() {
        let dir = std::env::temp_dir().join(format!("yuyue-book-zip-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir(&dir).unwrap();
        let zip = dir.join("合集.zip");
        let (gbk, _, _) = encoding_rs::GBK.encode("第一章\n山上的松林迎来了第一场雪。\n");
        let corrupt = b"broken book contents";
        write_zip(
            &zip,
            &[
                ("甲/故事.TXT", &gbk),
                ("甲/损坏.txt", corrupt),
                ("乙/故事.txt", "第一章\n海边的渔船在清晨启航。\n".as_bytes()),
                ("乙/破损.txt", b""),
                (
                    "丙/背影.epub",
                    include_bytes!("../../../fixtures/books/beiying.epub"),
                ),
                ("乙/札记.MD", "# 札记\n\n保留 **强调** 标记。".as_bytes()),
                ("乙/README.md", b"# Instructions"),
                ("乙/README.txt", b"Read me first"),
                ("乙/说明.txt", b"Instructions"),
                ("封面.jpg", b"image"),
                ("__MACOSX/extra.txt", b"metadata"),
                ("../outside.txt", b"outside"),
            ],
        );
        let mut bytes = fs::read(&zip).unwrap();
        let offset = bytes
            .windows(corrupt.len())
            .position(|window| window == corrupt)
            .unwrap();
        bytes[offset] ^= 1;
        fs::write(&zip, bytes).unwrap();
        let core = YuyueCore::open(
            dir.join("library").to_string_lossy().into_owned(),
            "Test".into(),
            "test".into(),
        )
        .unwrap();
        let out = core
            .unzip_books(
                zip.to_string_lossy().into_owned(),
                dir.join("extracted").to_string_lossy().into_owned(),
            )
            .unwrap();
        assert_eq!(out.files.len(), 5);
        assert_eq!(out.failures.len(), 1);
        assert_eq!(out.failures[0].name, "损坏.txt");
        assert!(!out.has_audio);
        let books: Vec<_> = out
            .files
            .iter()
            .map(|file| core.import_book(file.clone()))
            .collect();
        assert!(books[2].is_err());
        assert_eq!(books[3].as_ref().unwrap().format, crate::BookFormat::Epub);
        assert_eq!(books[4].as_ref().unwrap().format, crate::BookFormat::Markdown);
        let first = books[0].as_ref().unwrap();
        let second = books[1].as_ref().unwrap();
        assert_ne!(first.id, second.id);
        assert_eq!(first.title, "故事");
        assert_eq!(second.title, "故事");
        let standalone = dir.join("故事.txt");
        fs::write(&standalone, &gbk).unwrap();
        assert_eq!(
            core.import_book(standalone.to_string_lossy().into_owned())
                .unwrap()
                .id,
            first.id
        );
        assert!(!dir.join("outside.txt").exists());
        drop(core);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn audio_archives_keep_txt_sidecars_in_the_audiobook_flow() {
        let dir = std::env::temp_dir().join(format!("yuyue-audio-zip-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir(&dir).unwrap();
        let zip = dir.join("recording.zip");
        write_zip(
            &zip,
            &[("chapters.txt", b"transcript"), ("CD1/01.mp3", b"audio")],
        );
        let out = unzip_books(&zip, &dir.join("books")).unwrap();
        assert!(out.has_audio);
        assert!(out.files.is_empty());
        assert!(!dir.join("books").exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn links_zip_entries_survives_portable_relocation_and_materializes_on_demand() {
        let base = std::env::temp_dir().join(format!("yuyue-zip-link-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let root_a = base.join("portable-a");
        let lib_a = root_a.join("data");
        let novels_a = root_a.join("novels");
        fs::create_dir_all(&novels_a).unwrap();

        let (gbk, _, _) = encoding_rs::GBK.encode("第一章 雪夜\n山上的松林迎来了第一场雪。\n第二章 启程\n天亮后他背起行囊离开。\n");
        let epub_bytes = include_bytes!("../../../fixtures/books/edge-cases.epub");
        let pdf_bytes = include_bytes!("../../../fixtures/books/sample.pdf");
        let zip_a = novels_a.join("合集.zip");
        write_zip(
            &zip_a,
            &[
                ("武侠/雪夜.txt", &gbk),
                ("精排/边界.epub", epub_bytes),
                ("扫描/样本.pdf", pdf_bytes),
            ],
        );

        let standalone_a = novels_a.join("单本.txt");
        fs::write(&standalone_a, "第一章\n单独存放的关联文本。\n").unwrap();

        let core_a = YuyueCore::open(lib_a.to_string_lossy().into_owned(), "Test".into(), "windows".into()).unwrap();
        let inspected = core_a.inspect_book_archive(zip_a.to_string_lossy().into_owned()).unwrap();
        assert!(!inspected.has_audio);
        assert_eq!(inspected.entries.len(), 3);
        assert!(inspected.failures.is_empty());

        let linked_txt = core_a
            .link_zip_entry(
                zip_a.to_string_lossy().into_owned(),
                inspected.entries[0].entry.clone(),
                inspected.entries[0].index,
            )
            .unwrap();
        let linked_epub = core_a
            .link_zip_entry(
                zip_a.to_string_lossy().into_owned(),
                inspected.entries[1].entry.clone(),
                inspected.entries[1].index,
            )
            .unwrap();
        let linked_pdf = core_a
            .link_zip_entry(
                zip_a.to_string_lossy().into_owned(),
                inspected.entries[2].entry.clone(),
                inspected.entries[2].index,
            )
            .unwrap();
        let linked_file = core_a.link_book(standalone_a.to_string_lossy().into_owned()).unwrap();

        assert!(core_a.is_linked_book(linked_txt.id.clone()));
        assert!(!lib_a.join("books").join(&linked_txt.id).join("original.txt").exists());
        assert!(!lib_a.join("books").join(&linked_epub.id).join("original.epub").exists());
        assert!(!lib_a.join("books").join(&linked_pdf.id).join("original.pdf").exists());
        assert_eq!(
            PathBuf::from(core_a.source_file(linked_txt.id.clone()).unwrap()),
            std::path::absolute(&zip_a).unwrap()
        );

        // TXT layout & reimport read directly from ZIP without creating a materialized file.
        let layout = core_a
            .txt_layout(linked_txt.id.clone(), crate::TxtChoice { encoding: Some("GB18030".into()), rule: None })
            .unwrap();
        assert!(layout.error.is_none());
        assert_eq!(layout.chapters.len(), 2);
        assert!(!lib_a.join("cache/materialized").join(format!("{}.txt", linked_txt.id)).exists());
        core_a
            .set_txt_choice(linked_txt.id.clone(), crate::TxtChoice { encoding: Some("GB18030".into()), rule: None })
            .unwrap();
        assert!(core_a.is_linked_book(linked_txt.id.clone()));
        assert!(!lib_a.join("books").join(&linked_txt.id).join("original.txt").exists());

        // Snapshot includes original bytes for ZIP-linked books and excludes `.local-source`.
        let snap = base.join("snap.yuyue");
        core_a
            .make_snapshot(
                snap.to_string_lossy().into_owned(),
                crate::snapshot::SnapshotParts { progress: true, notes: true, words: true, settings: true, files: true },
            )
            .unwrap();
        let snap_zip = ZipArchive::new(File::open(&snap).unwrap()).unwrap();
        let snap_names = snap_zip.file_names().collect::<std::result::Result<Vec<_>, _>>().unwrap();
        assert!(snap_names.iter().any(|n| n == &format!("books/{}/original.txt", linked_txt.id)));
        assert!(snap_names.iter().any(|n| n == &format!("books/{}/original.pdf", linked_pdf.id)));
        assert!(!snap_names.iter().any(|n| n.contains(".local-source")));

        drop(core_a);

        // Simulate moving the entire portable drive/folder to a new path (drive-letter change).
        let root_b = base.join("portable-b");
        fs::rename(&root_a, &root_b).unwrap();
        let lib_b = root_b.join("data");
        let novels_b = root_b.join("novels");
        let core_b = YuyueCore::open(lib_b.to_string_lossy().into_owned(), "Test".into(), "windows".into()).unwrap();

        assert_eq!(
            PathBuf::from(core_b.original_file(linked_file.id.clone()).unwrap()),
            std::path::absolute(novels_b.join("单本.txt")).unwrap()
        );
        assert_eq!(
            PathBuf::from(core_b.source_file(linked_txt.id.clone()).unwrap()),
            std::path::absolute(novels_b.join("合集.zip")).unwrap()
        );
        // EPUB image served on demand via materialized cache after relocation.
        let img = crate::book::read_resource_bytes(
            &lib_b.join("books").join(&linked_epub.id),
            crate::book::Format::Epub,
            "OEBPS/images/dot.png",
        );
        assert!(img.is_some_and(|b| b.starts_with(b"\x89PNG")));
        // PDF materialized on demand matches original bytes.
        let mat_pdf = core_b.original_file(linked_pdf.id.clone()).unwrap();
        assert_eq!(fs::read(&mat_pdf).unwrap(), pdf_bytes);

        drop(core_b);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn links_external_uri_books_and_pdfs_with_streaming_hasher() {
        let base = std::env::temp_dir().join(format!("yuyue-ext-link-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        let lib = base.join("data");
        fs::create_dir_all(&base).unwrap();

        let core = YuyueCore::open(lib.to_string_lossy().into_owned(), "Phone".into(), "android".into()).unwrap();
        let pdf_bytes = include_bytes!("../../../fixtures/books/sample.pdf");
        let hasher = crate::BookIdHasher::new();
        for chunk in pdf_bytes.chunks(1024) {
            hasher.update(chunk.to_vec());
        }
        let pdf_id = hasher.finish();
        assert_eq!(pdf_id, crate::book::book_id(pdf_bytes));

        let pdf_book = core
            .link_external_pdf(
                pdf_id.clone(),
                "扫描教材".into(),
                "content://com.android.externalstorage.documents/tree/primary%3ABooks/document/1".into(),
                None,
            )
            .unwrap();
        assert_eq!(pdf_book.id, pdf_id);
        assert!(core.is_linked_book(pdf_id.clone()));
        assert!(!lib.join("books").join(&pdf_id).join("original.pdf").exists());
        assert_eq!(
            core.external_source(pdf_id.clone()),
            Some(crate::ExternalSourceInfo {
                uri: "content://com.android.externalstorage.documents/tree/primary%3ABooks/document/1".into(),
                entry: None,
            })
        );

        let epub_bytes = include_bytes!("../../../fixtures/books/edge-cases.epub");
        let staged = base.join("staged.epub");
        fs::write(&staged, epub_bytes).unwrap();
        let epub_book = core
            .link_external_book(
                staged.to_string_lossy().into_owned(),
                "content://com.android.externalstorage.documents/tree/primary%3ABooks/document/2".into(),
                None,
                None,
            )
            .unwrap();
        fs::remove_file(&staged).unwrap();
        assert!(!lib.join("books").join(&epub_book.id).join("original.epub").exists());
        assert!(core.original_file(epub_book.id.clone()).is_err());

        // Host materializes EPUB into cache path on demand; core serves resources from it.
        let cache_path = PathBuf::from(core.materialize_cache_path(epub_book.id.clone()).unwrap());
        fs::create_dir_all(cache_path.parent().unwrap()).unwrap();
        fs::write(&cache_path, epub_bytes).unwrap();
        assert_eq!(PathBuf::from(core.original_file(epub_book.id.clone()).unwrap()), cache_path);
        let img = crate::book::read_resource_bytes(
            &lib.join("books").join(&epub_book.id),
            crate::book::Format::Epub,
            "OEBPS/images/dot.png",
        );
        assert!(img.is_some_and(|b| b.starts_with(b"\x89PNG")));

        drop(core);
        fs::remove_dir_all(&base).unwrap();
    }
}
