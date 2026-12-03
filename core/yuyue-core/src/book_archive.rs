use std::borrow::Cow;
use std::fs::{self, File};
use std::io::{self, BufReader, Read};
use std::path::Path;

use zip::ZipArchive;

use crate::api::YuyueCore;
use crate::audiobook::import::AUDIO_EXTENSIONS;
use crate::error::{CoreError, Result};
use crate::i18n::tr;

const MAX_BOOKS: usize = 2_000;
const MAX_BOOK_BYTES: u64 = 256 * 1024 * 1024;
const MAX_TOTAL_BYTES: u64 = 2 * 1024 * 1024 * 1024;

#[derive(Default, uniffi::Record)]
pub struct BookArchive {
    pub files: Vec<String>,
    pub failures: Vec<BookArchiveFailure>,
    pub has_audio: bool,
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
}

fn unzip_books(path: &Path, into: &Path) -> Result<BookArchive> {
    let mut zip = ZipArchive::new(BufReader::new(File::open(path)?))?;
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
            return Ok(BookArchive {
                has_audio: true,
                ..BookArchive::default()
            });
        }
        if !matches!(
            ext.as_str(),
            "epub" | "txt" | "text" | "md" | "markdown" | "pdf" | "mobi" | "azw3" | "azw4" | "azw" | "prc"
        ) {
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
            books.push((
                index,
                safe_filename(stem, &ext),
                entry.size(),
                entry.encrypted(),
            ));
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

    let mut result = BookArchive::default();
    let mut remaining = MAX_TOTAL_BYTES;
    for (index, name, size, encrypted) in books {
        let failure = if encrypted {
            tr(
                "这个压缩包设了密码，打不开",
                "This ZIP is password-protected.",
            )
        } else if size > MAX_BOOK_BYTES || size > remaining {
            tr(
                "解压后的文件太大，无法导入",
                "The extracted file is too large to import.",
            )
        } else {
            remaining -= size;
            let dir = into.join(index.to_string());
            let path = dir.join(&name);
            match extract_book(&mut zip, index, &dir, &path, size) {
                Ok(()) => {
                    result.files.push(path.to_string_lossy().into_owned());
                    continue;
                }
                Err(error) => match error {
                    CoreError::Io { detail } => detail,
                    _ => tr(
                        "无法从压缩包读取这个文件",
                        "This file could not be read from the ZIP.",
                    ),
                },
            }
        };
        result.failures.push(BookArchiveFailure {
            name,
            reason: failure,
        });
    }
    Ok(result)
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
}
