//! 数据快照: the library's state — progress and bookmarks, highlights, 生词, settings and
//! replace rules — and, if asked, the books' own files, in one `.yuyue` file to carry to another
//! device or keep as a backup.
//!
//! The file is a zip: `snapshot.json` (who made it, when, what's in it, and every register it
//! holds as the operation that set it, stamp and all), and `books/<id>/…` when the files came
//! along.
//!
//! Bringing one back writes what it holds as this device's own changes, so the next sync carries
//! them on like any other edit (and nothing about which operations another device has seen gets
//! muddled by a file holding only some of them). 合并 takes a value only where the snapshot's is
//! newer than this device's; 覆盖 takes all of them, and removes the highlights, bookmarks, words,
//! rules and collections the snapshot doesn't have. Books are never removed, either way.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::api::{YuyueCore, lock, now_ms};
use crate::error::{CoreError, Result};
use crate::store::{Op, Version};

const FORMAT: &str = "yuyue-snapshot";
const HEADER: &str = "snapshot.json";
/// The header without the registers, for listing snapshots quickly.
const ABOUT: &str = "about.json";

/// What goes into a snapshot.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SnapshotParts {
    /// 进度和书签: where each book is, bookmarks, time spent, 读完, collections.
    pub progress: bool,
    /// 笔记: highlights and the thoughts on them.
    pub notes: bool,
    pub words: bool,
    /// 设置和替换规则.
    pub settings: bool,
    /// 书文件: the books themselves.
    pub files: bool,
}

/// How much there is of each kind, in the library or in a snapshot.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct SnapshotCounts {
    /// Books on the shelf.
    pub books: u32,
    /// Books with a position saved.
    pub read: u32,
    pub notes: u32,
    pub words: u32,
    pub rules: u32,
    /// The books' files, in bytes.
    pub file_bytes: u64,
    /// Everything else, in bytes, before compression.
    pub data_bytes: u64,
}

/// A snapshot read back, before anything is done with it.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SnapshotInfo {
    pub device_name: String,
    pub platform: String,
    /// Wall-clock milliseconds.
    pub made_at: i64,
    /// The file's size in bytes.
    pub bytes: u64,
    pub parts: SnapshotParts,
    pub counts: SnapshotCounts,
    /// This library now, after 合并, and after 覆盖.
    pub now: SnapshotCounts,
    pub merged: SnapshotCounts,
    pub replaced: SnapshotCounts,
}

/// Who made a snapshot and when, for a list of them.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotAbout {
    pub device_name: String,
    pub platform: String,
    pub made_at: i64,
    #[serde(default)]
    pub bytes: u64,
    pub parts: SnapshotParts,
    pub counts: SnapshotCounts,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Header {
    format: String,
    version: u32,
    device: String,
    device_name: String,
    platform: String,
    made_at: i64,
    parts: SnapshotParts,
    counts: SnapshotCounts,
    ops: Vec<Op>,
    /// Device-local reader font sizes included in manual `.yuyue` backups (never synced via CRDT).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    local_font_sizes: BTreeMap<String, f64>,
}

/// Kinds of register, by the start of their entity's name, and the part each belongs to.
/// `book/` and `device/` always come along: the rest refers to them.
const KINDS: &[(&str, Part)] = &[
    ("book/", Part::Always),
    ("textversion/", Part::Always),
    ("device/", Part::Always),
    ("progress/", Part::Progress),
    ("bookmark/", Part::Progress),
    ("time/", Part::Progress),
    ("days/", Part::Progress),
    ("listen/", Part::Progress),
    ("collection/", Part::Progress),
    ("member/", Part::Progress),
    ("tag/", Part::Progress),
    ("drama/", Part::Progress),
    ("pod_channel/", Part::Progress),
    ("pod_issue/", Part::Progress),
    ("coverage/", Part::Progress),
    ("coverage_gen/", Part::Progress),
    ("coverage_node/", Part::Progress),
    ("mark/", Part::Notes),
    ("pod_clip/", Part::Notes),
    ("pod_interrupt/", Part::Notes),
    ("chapter_summary/", Part::Notes),
    ("word/", Part::Words),
    ("settings/", Part::Settings),
    ("rule/", Part::Settings),
    ("color_rule/", Part::Settings),
    ("clones", Part::Settings),
];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Part {
    Always,
    Progress,
    Notes,
    Words,
    Settings,
}

fn kind_of(entity: &str) -> Option<(&'static str, Part)> {
    KINDS.iter().find(|(prefix, _)| entity.starts_with(prefix)).copied()
}

fn included(part: Part, parts: &SnapshotParts) -> bool {
    match part {
        Part::Always => true,
        Part::Progress => parts.progress,
        Part::Notes => parts.notes,
        Part::Words => parts.words,
        Part::Settings => parts.settings,
    }
}

/// Things 覆盖 removes when the snapshot doesn't have them.
const REMOVABLE: &[&str] = &["bookmark/", "mark/", "pod_clip/", "pod_interrupt/", "chapter_summary/", "word/", "rule/", "color_rule/", "collection/", "member/"];

/// The registers as entity → field → value.
type State = BTreeMap<String, BTreeMap<String, Value>>;

fn state_of(ops: &[Op]) -> State {
    let mut state = State::new();
    for op in ops {
        state.entry(op.entity.clone()).or_default().insert(op.field.clone(), op.value.clone());
    }
    state
}

fn live(fields: &BTreeMap<String, Value>) -> bool {
    fields.get("deleted") != Some(&json!(true))
}

fn count(state: &State, prefix: &str) -> u32 {
    state.range(prefix.to_string()..).take_while(|(e, _)| e.starts_with(prefix)).filter(|(_, f)| live(f)).count() as u32
}

fn counts_of(state: &State) -> SnapshotCounts {
    let read: BTreeSet<&str> = state
        .range("progress/".to_string()..)
        .take_while(|(e, _)| e.starts_with("progress/"))
        .filter_map(|(e, _)| e.strip_prefix("progress/")?.split('/').next())
        .filter(|book| state.get(&format!("book/{book}")).is_some_and(live))
        .collect();
    SnapshotCounts {
        books: count(state, "book/"),
        read: read.len() as u32,
        notes: count(state, "mark/"),
        words: count(state, "word/"),
        rules: count(state, "rule/") + count(state, "color_rule/"),
        file_bytes: 0,
        data_bytes: 0,
    }
}

/// What bringing `snap` back writes on a library whose registers are `local`.
fn plan(local: &[Op], snap: &[Op], parts: &SnapshotParts, replace: bool) -> Vec<(String, String, Value)> {
    let here: HashMap<(&str, &str), (&Value, &str)> =
        local.iter().map(|op| ((op.entity.as_str(), op.field.as_str()), (&op.value, op.hlc.as_str()))).collect();
    let mut writes = Vec::new();
    for op in snap {
        let Some((prefix, part)) = kind_of(&op.entity) else { continue };
        // Device names are each device's own to say.
        if prefix == "device/" || !included(part, parts) {
            continue;
        }
        let valid_hlc = crate::store::is_canonical_hlc(&op.hlc, &op.device);
        let take = match here.get(&(op.entity.as_str(), op.field.as_str())) {
            None => true,
            Some((value, _)) if **value == op.value => false,
            Some((_, hlc)) => (replace && part != Part::Always) || (valid_hlc && op.hlc.as_str() > *hlc),
        };
        if take {
            writes.push((op.entity.clone(), op.field.clone(), op.value.clone()));
        }
    }
    if replace {
        let mut their_fields: HashMap<&str, BTreeSet<&str>> = HashMap::new();
        for op in snap {
            their_fields.entry(op.entity.as_str()).or_default().insert(op.field.as_str());
        }
        for (entity, fields) in state_of(local) {
            let Some((prefix, part)) = kind_of(&entity) else { continue };
            if !included(part, parts) || !REMOVABLE.contains(&prefix) {
                continue;
            }
            if let Some(snap_fields) = their_fields.get(entity.as_str()) {
                // Reset optional fields added locally after the snapshot (e.g. a thought added on a mark).
                if prefix == "mark/"
                    && !snap_fields.contains("note")
                    && fields.get("note").is_some_and(|v| !v.is_null())
                {
                    writes.push((entity, "note".into(), Value::Null));
                }
                continue;
            }
            if prefix == "member/" {
                if fields.get("in") == Some(&json!(true)) {
                    writes.push((entity, "in".into(), json!(false)));
                }
            } else if live(&fields) {
                writes.push((entity, "deleted".into(), json!(true)));
            }
        }
    }
    writes
}

fn after(local: &[Op], writes: &[(String, String, Value)]) -> SnapshotCounts {
    let mut state = state_of(local);
    for (entity, field, value) in writes {
        state.entry(entity.clone()).or_default().insert(field.clone(), value.clone());
    }
    counts_of(&state)
}

fn dir_size(dir: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(dir) else { return 0 };
    entries
        .flatten()
        .map(|e| match e.file_type() {
            Ok(t) if t.is_dir() => dir_size(&e.path()),
            Ok(_) => e.metadata().map(|m| m.len()).unwrap_or(0),
            Err(_) => 0,
        })
        .sum()
}

fn files_in(dir: &Path, out: &mut Vec<PathBuf>) -> Result<()> {
    for e in std::fs::read_dir(dir)? {
        let e = e?;
        if e.file_type()?.is_dir() {
            files_in(&e.path(), out)?;
        } else {
            out.push(e.path());
        }
    }
    Ok(())
}

fn is_local_source(path: &Path) -> bool {
    path.components().next().is_some_and(|c| {
        let name = c.as_os_str().to_string_lossy().to_ascii_lowercase();
        let name = name.trim_end_matches(['.', ' ']);
        name == crate::book::LOCAL_SOURCE || name.starts_with(".local-source-")
    })
}

fn book_file_bytes(dir: &Path) -> u64 {
    let cache = dir_size(dir);
    let local = dir.join(crate::book::LOCAL_SOURCE);
    if !local.is_file() {
        return cache;
    }
    let original = crate::book::load(dir)
        .ok()
        .and_then(|m| crate::book::original_byte_len(dir, m.format))
        .unwrap_or(0);
    cache.saturating_sub(local.metadata().map(|m| m.len()).unwrap_or(0)) + original
}

fn book_file_bytes_fast(dir: &Path) -> u64 {
    let cache = dir_size(dir);
    let local = dir.join(crate::book::LOCAL_SOURCE);
    if !local.is_file() {
        return cache;
    }
    let original = crate::book::estimated_linked_original_bytes(dir);
    cache.saturating_sub(local.metadata().map(|m| m.len()).unwrap_or(0)) + original
}

fn json_string_byte_len(s: &str) -> u64 {
    let mut len = 2u64; // opening & closing quotes
    for b in s.bytes() {
        len += match b {
            b'"' | b'\\' | 0x08 | 0x0c | b'\n' | b'\r' | b'\t' => 2,
            0x00..=0x1f => 6,
            _ => 1,
        };
    }
    len
}

fn decimal_u64_len(mut n: u64) -> u64 {
    let mut digits = 1u64;
    while n >= 10 {
        n /= 10;
        digits += 1;
    }
    digits
}

/// `books/<id>/<path>` inside the zip, checked so it can't land outside that book's folder.
fn book_entry(name: &Path) -> Option<(String, PathBuf)> {
    let mut parts = name.components();
    if parts.next() != Some(Component::Normal("books".as_ref())) {
        return None;
    }
    let Some(Component::Normal(id)) = parts.next() else { return None };
    let id = id.to_str()?;
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f')) {
        return None;
    }
    let rest: PathBuf = parts.clone().collect();
    if rest.as_os_str().is_empty() || is_local_source(&rest) || !parts.all(|c| matches!(c, Component::Normal(_))) {
        return None;
    }
    Some((id.to_string(), rest))
}

/// `podcast_hub/issues/<id>.json` or `podcast_hub/clips/<file>` inside the zip, validated against traversal.
fn podcast_entry(name: &Path) -> Option<(&'static str, String)> {
    let mut parts = name.components();
    if parts.next() != Some(Component::Normal("podcast_hub".as_ref())) {
        return None;
    }
    let kind = match parts.next() {
        Some(Component::Normal(s)) if s == "issues" => "issues",
        Some(Component::Normal(s)) if s == "clips" => "clips",
        _ => return None,
    };
    let Some(Component::Normal(file)) = parts.next() else { return None };
    if parts.next().is_some() {
        return None;
    }
    let file = file.to_str()?;
    if file.is_empty()
        || file.starts_with('.')
        || !file.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
    {
        return None;
    }
    Some((kind, file.to_string()))
}

/// `papers/<file>` inside the zip, validated against traversal and supported image extensions.
fn paper_entry(name: &Path) -> Option<String> {
    let mut parts = name.components();
    if parts.next() != Some(Component::Normal("papers".as_ref())) {
        return None;
    }
    let Some(Component::Normal(file)) = parts.next() else { return None };
    if parts.next().is_some() {
        return None;
    }
    let file = file.to_str()?;
    crate::paper::safe_image_file(file).then(|| file.to_string())
}

impl YuyueCore {
    fn snapshot_ops(&self, parts: &SnapshotParts) -> Result<Vec<Op>> {
        let ops = self.read_store()?.export(&Version::new())?.ops;
        Ok(ops.into_iter().filter(|op| kind_of(&op.entity).is_some_and(|(_, part)| included(part, parts))).collect())
    }

    fn live_books(&self) -> Result<Vec<String>> {
        let candidates: Vec<String> = self
            .read_store()?
            .entities("book/")?
            .into_iter()
            .filter(|(_, f)| live(f) && !crate::tracking::is_record(f))
            .filter_map(|(e, _)| e.strip_prefix("book/").map(str::to_string))
            .collect();
        Ok(candidates.into_iter().filter(|id| self.books_dir.join(id).join("book.json").is_file()).collect())
    }

    fn read_header(path: &str) -> Result<(Header, ZipArchive<File>)> {
        let mut zip = ZipArchive::new(File::open(path)?).map_err(|_| CoreError::Invalid { detail: crate::i18n::tr("不是有效的语阅快照文件", "This isn't a Yuyue snapshot") })?;
        let mut text = String::new();
        zip.by_name(HEADER)
            .map_err(|_| CoreError::Invalid { detail: crate::i18n::tr("不是有效的语阅快照文件", "This isn't a Yuyue snapshot") })?
            .read_to_string(&mut text)?;
        let header: Header = serde_json::from_str(&text).map_err(|_| CoreError::Invalid {
            detail: crate::i18n::tr(
                "快照文件已损坏或格式无效，请重新导出后再试",
                "This snapshot is damaged or invalid. Export a new one and try again.",
            ),
        })?;
        if header.format != FORMAT {
            return Err(CoreError::Invalid { detail: crate::i18n::tr("不是有效的语阅快照文件", "This isn't a Yuyue snapshot") });
        }
        if header.version > 1 {
            return Err(CoreError::Invalid { detail: crate::i18n::tr("该快照由更新版本的语阅生成，请先升级应用后再导入", "This snapshot is from a newer version of Yuyue. Update the app, then import it") });
        }
        Ok((header, zip))
    }
}

#[uniffi::export]
impl YuyueCore {
    /// How much of each kind the library holds, for choosing what goes into a snapshot.
    pub fn snapshot_counts(&self) -> Result<SnapshotCounts> {
        let mut books: HashSet<String> = HashSet::new();
        let mut deleted_books: HashSet<String> = HashSet::new();
        let mut record_books: HashSet<String> = HashSet::new();
        let mut progress_books: HashSet<String> = HashSet::new();
        let mut marks: HashSet<String> = HashSet::new();
        let mut deleted_marks: HashSet<String> = HashSet::new();
        let mut words: HashSet<String> = HashSet::new();
        let mut deleted_words: HashSet<String> = HashSet::new();
        let mut rules: HashSet<String> = HashSet::new();
        let mut deleted_rules: HashSet<String> = HashSet::new();
        let mut op_count = 0u64;
        let mut op_bytes = 0u64;

        self.read_store()?.visit_all_raw_ops(|device, seq, hlc, entity, field, value_raw| {
            let Some((prefix, _)) = kind_of(entity) else { return };
            op_count += 1;
            // Serialized size of `{"device":...,"seq":...,"hlc":...,"entity":...,"field":...,"value":...}`
            op_bytes += 53
                + json_string_byte_len(device)
                + decimal_u64_len(seq)
                + json_string_byte_len(hlc)
                + json_string_byte_len(entity)
                + json_string_byte_len(field)
                + value_raw.len() as u64;

            let is_true = value_raw.trim() == "true";
            match prefix {
                "book/" => {
                    if let Some(id) = entity.strip_prefix("book/") {
                        if !books.contains(id) {
                            books.insert(id.to_string());
                        }
                        if field == "deleted" && is_true {
                            deleted_books.insert(id.to_string());
                        } else if field == "record" && is_true {
                            record_books.insert(id.to_string());
                        }
                    }
                }
                "progress/" => {
                    if let Some(book_id) = entity.strip_prefix("progress/").and_then(|s| s.split('/').next()) {
                        if !progress_books.contains(book_id) {
                            progress_books.insert(book_id.to_string());
                        }
                    }
                }
                "mark/" => {
                    if !marks.contains(entity) {
                        marks.insert(entity.to_string());
                    }
                    if field == "deleted" && is_true {
                        deleted_marks.insert(entity.to_string());
                    }
                }
                "word/" => {
                    if !words.contains(entity) {
                        words.insert(entity.to_string());
                    }
                    if field == "deleted" && is_true {
                        deleted_words.insert(entity.to_string());
                    }
                }
                "rule/" | "color_rule/" => {
                    if !rules.contains(entity) {
                        rules.insert(entity.to_string());
                    }
                    if field == "deleted" && is_true {
                        deleted_rules.insert(entity.to_string());
                    }
                }
                _ => {}
            }
        })?;

        let live_book_count = books.iter().filter(|id| !deleted_books.contains(*id)).count() as u32;
        let read_count = progress_books
            .iter()
            .filter(|id| books.contains(*id) && !deleted_books.contains(*id))
            .count() as u32;
        let notes_count = marks.iter().filter(|e| !deleted_marks.contains(*e)).count() as u32;
        let words_count = words.iter().filter(|e| !deleted_words.contains(*e)).count() as u32;
        let rules_count = rules.iter().filter(|e| !deleted_rules.contains(*e)).count() as u32;
        let data_bytes = 2 + op_bytes + op_count.saturating_sub(1);
        let file_bytes: u64 = books
            .iter()
            .filter(|id| !deleted_books.contains(*id) && !record_books.contains(*id))
            .map(|id| self.books_dir.join(id))
            .filter(|dir| dir.join("book.json").is_file())
            .map(|dir| book_file_bytes_fast(&dir))
            .sum();

        Ok(SnapshotCounts {
            books: live_book_count,
            read: read_count,
            notes: notes_count,
            words: words_count,
            rules: rules_count,
            file_bytes,
            data_bytes,
        })
    }

    /// Writes a snapshot of `parts` to `path`. Returns its size in bytes.
    pub fn make_snapshot(&self, path: String, parts: SnapshotParts) -> Result<u64> {
        let ops = self.snapshot_ops(&parts)?;
        let mut counts = counts_of(&state_of(&ops));
        counts.data_bytes = serde_json::to_vec(&ops)?.len() as u64;
        let books = if parts.files { self.live_books()? } else { Vec::new() };
        counts.file_bytes = books.iter().map(|id| book_file_bytes(&self.books_dir.join(id))).sum();
        let (device, device_name, platform, local_font_sizes) = {
            let store = self.read_store()?;
            let me = self.device_id.clone();
            let text = |f: &str| store.get(&format!("device/{me}"), f).ok().flatten().and_then(|v| v.as_str().map(str::to_string));
            let (name, platform) = (text("name").unwrap_or_default(), text("platform").unwrap_or_default());
            let mut font_sizes = BTreeMap::new();
            if parts.settings {
                for (key, value) in store.local_prefix(crate::api::LOCAL_FONT_SIZE_SETTINGS_PREFIX)? {
                    if let (Some(entity), Some(fs)) = (
                        key.strip_prefix(crate::api::LOCAL_FONT_SIZE_PREFIX),
                        value.as_f64().filter(|fs| fs.is_finite() && *fs > 0.0),
                    ) {
                        font_sizes.insert(entity.to_string(), fs);
                    }
                }
            }
            (me, name, platform, font_sizes)
        };
        let header = Header {
            format: FORMAT.into(),
            version: 1,
            device,
            device_name,
            platform,
            made_at: now_ms(),
            parts,
            counts,
            ops,
            local_font_sizes,
        };

        // Written beside the target and moved into place, so a half-written file is never taken for one.
        let target = PathBuf::from(&path);
        let partial = target.with_extension("yuyue-part");
        let result = (|| -> Result<()> {
            let mut zip = ZipWriter::new(File::create(&partial)?);
            zip.start_file(HEADER, SimpleFileOptions::default().compression_method(CompressionMethod::Deflated))?;
            zip.write_all(&serde_json::to_vec(&header)?)?;
            let about = SnapshotAbout {
                device_name: header.device_name.clone(),
                platform: header.platform.clone(),
                made_at: header.made_at,
                bytes: 0,
                parts: header.parts,
                counts: header.counts,
            };
            zip.start_file(ABOUT, SimpleFileOptions::default())?;
            zip.write_all(&serde_json::to_vec(&about)?)?;
            // Books are zips and pictures already: stored as they are.
            let stored = SimpleFileOptions::default().compression_method(CompressionMethod::Stored).large_file(true);
            for id in &books {
                let dir = self.books_dir.join(id);
                let mut files = Vec::new();
                files_in(&dir, &mut files)?;
                for file in files {
                    let Ok(rel) = file.strip_prefix(&dir) else { continue };
                    if is_local_source(rel) { continue; }
                    let name = Path::new("books").join(id).join(rel);
                    zip.start_file(name.to_string_lossy().replace('\\', "/"), stored)?;
                    std::io::copy(&mut File::open(&file)?, &mut zip)?;
                }
                if dir.join(crate::book::LOCAL_SOURCE).is_file() {
                    let manifest = crate::book::load(&dir)?;
                    let orig_name = format!("original.{}", manifest.format.extension());
                    if !dir.join(&orig_name).is_file() {
                        let name = format!("books/{id}/{orig_name}");
                        if matches!(
                            crate::book::read_local_source(&dir),
                            Some(crate::book::LocalSource::Structured(crate::book::StructuredSource::ZipEntry { .. }))
                        ) {
                            let bytes = crate::book::read_original_bytes(&dir, manifest.format)?;
                            zip.start_file(name, stored)?;
                            zip.write_all(&bytes)?;
                        } else {
                            let file = crate::book::original_path(&dir, manifest.format)?;
                            zip.start_file(name, stored)?;
                            std::io::copy(&mut File::open(file)?, &mut zip)?;
                        }
                    }
                }
            }
            if parts.progress {
                let issues_dir = self.podcast_hub_dir().join("issues");
                if let Ok(entries) = std::fs::read_dir(&issues_dir) {
                    let deflated = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
                    for entry in entries.flatten() {
                        let p = entry.path();
                        let Some(name) = p.file_name().and_then(|s| s.to_str()) else { continue };
                        if p.is_file() && name.ends_with(".json") {
                            zip.start_file(format!("podcast_hub/issues/{name}"), deflated)?;
                            std::io::copy(&mut File::open(&p)?, &mut zip)?;
                        }
                    }
                }
            }
            if parts.files && parts.notes {
                let clips_dir = self.podcast_hub_dir().join("clips");
                if let Ok(entries) = std::fs::read_dir(&clips_dir) {
                    for entry in entries.flatten() {
                        let p = entry.path();
                        let Some(name) = p.file_name().and_then(|s| s.to_str()) else { continue };
                        if p.is_file() && !name.starts_with('.') {
                            zip.start_file(format!("podcast_hub/clips/{name}"), stored)?;
                            std::io::copy(&mut File::open(&p)?, &mut zip)?;
                        }
                    }
                }
            }
            if parts.settings {
                let paper_files = crate::paper::referenced_paper_images(&lock(&self.store))?;
                let papers_dir = self.papers_path();
                for file in paper_files {
                    let p = papers_dir.join(&file);
                    if p.is_file() {
                        zip.start_file(format!("papers/{file}"), stored)?;
                        std::io::copy(&mut File::open(&p)?, &mut zip)?;
                    }
                }
            }
            zip.finish()?.sync_all()?;
            Ok(())
        })();
        if let Err(e) = result {
            let _ = std::fs::remove_file(&partial);
            return Err(e);
        }
        std::fs::rename(&partial, &target)?;
        Ok(std::fs::metadata(&target)?.len())
    }

    /// Who made a snapshot, when, and what's in it, without reading it all.
    pub fn peek_snapshot(&self, path: String) -> Result<SnapshotAbout> {
        let bytes = std::fs::metadata(&path)?.len();
        let not_one = || CoreError::Invalid { detail: crate::i18n::tr("不是有效的语阅快照文件", "This isn't a Yuyue snapshot") };
        let mut zip = ZipArchive::new(File::open(&path)?).map_err(|_| not_one())?;
        let mut text = String::new();
        zip.by_name(ABOUT).map_err(|_| not_one())?.read_to_string(&mut text)?;
        let about: SnapshotAbout = serde_json::from_str(&text).map_err(|_| CoreError::Invalid {
            detail: crate::i18n::tr(
                "快照文件已损坏或格式无效，请重新导出后再试",
                "This snapshot is damaged or invalid. Export a new one and try again.",
            ),
        })?;
        Ok(SnapshotAbout { bytes, ..about })
    }

    /// What a snapshot holds, and what the library would hold after 合并 or 覆盖.
    pub fn read_snapshot(&self, path: String) -> Result<SnapshotInfo> {
        let bytes = std::fs::metadata(&path)?.len();
        let (header, _) = Self::read_header(&path)?;
        let local = lock(&self.store).export(&Version::new())?.ops;
        let merged = after(&local, &plan(&local, &header.ops, &header.parts, false));
        let replaced = after(&local, &plan(&local, &header.ops, &header.parts, true));
        Ok(SnapshotInfo {
            device_name: header.device_name,
            platform: header.platform,
            made_at: header.made_at,
            bytes,
            parts: header.parts,
            counts: header.counts,
            now: counts_of(&state_of(&local)),
            merged,
            replaced,
        })
    }

    /// Brings a snapshot back: 合并 (`replace` false) or 覆盖. Books whose files it carries and
    /// this device lacks are put in place. Returns how many values changed.
    pub fn restore_snapshot(&self, path: String, replace: bool) -> Result<u32> {
        let (header, mut zip) = Self::read_header(&path)?;
        if header.parts.files {
            // Each book unpacked to one side first, then moved in whole.
            let mut books: BTreeMap<String, Vec<(usize, PathBuf)>> = BTreeMap::new();
            for i in 0..zip.len() {
                let entry = zip.by_index(i)?;
                if entry.is_dir() {
                    continue;
                }
                let Some(name) = entry.enclosed_name() else { continue };
                if let Some((id, rel)) = book_entry(&name) {
                    books.entry(id).or_default().push((i, rel));
                }
            }
            for (id, files) in books {
                let dir = self.books_dir.join(&id);
                if dir.join("book.json").is_file() {
                    continue;
                }
                let incoming = self.books_dir.join(format!(".incoming-{id}"));
                let _ = std::fs::remove_dir_all(&incoming);
                for (i, rel) in files {
                    let out = incoming.join(rel);
                    if let Some(parent) = out.parent() {
                        std::fs::create_dir_all(parent)?;
                    }
                    std::io::copy(&mut zip.by_index(i)?, &mut File::create(&out)?)?;
                }
                if !incoming.join("book.json").is_file() {
                    let _ = std::fs::remove_dir_all(&incoming);
                    continue;
                }
                let _ = std::fs::remove_dir_all(&dir);
                std::fs::rename(&incoming, &dir)?;
            }
        }
        if header.parts.progress || (header.parts.files && header.parts.notes) {
            let mut pod_entries: Vec<(usize, &'static str, String)> = Vec::new();
            for i in 0..zip.len() {
                let entry = zip.by_index(i)?;
                if entry.is_dir() {
                    continue;
                }
                let Some(name) = entry.enclosed_name() else { continue };
                if let Some((kind, file)) = podcast_entry(&name) {
                    if (kind == "issues" && header.parts.progress)
                        || (kind == "clips" && header.parts.files && header.parts.notes)
                    {
                        pod_entries.push((i, kind, file));
                    }
                }
            }
            for (i, kind, file) in pod_entries {
                let out_dir = self.podcast_hub_dir().join(kind);
                std::fs::create_dir_all(&out_dir)?;
                let out = out_dir.join(&file);
                if !replace && out.is_file() {
                    continue;
                }
                let partial = out_dir.join(format!(".incoming-{file}"));
                std::io::copy(&mut zip.by_index(i)?, &mut File::create(&partial)?)?;
                std::fs::rename(&partial, &out)?;
            }
        }
        if header.parts.settings {
            let mut paper_entries: Vec<(usize, String)> = Vec::new();
            for i in 0..zip.len() {
                let entry = zip.by_index(i)?;
                if entry.is_dir() || entry.size() > crate::paper::MAX_PAPER_IMAGE_BYTES as u64 {
                    continue;
                }
                let Some(name) = entry.enclosed_name() else { continue };
                if let Some(file) = paper_entry(&name) {
                    paper_entries.push((i, file));
                }
            }
            if !paper_entries.is_empty() {
                let out_dir = self.papers_path();
                std::fs::create_dir_all(&out_dir)?;
                for (i, file) in paper_entries {
                    let out = out_dir.join(&file);
                    if !replace && out.is_file() {
                        continue;
                    }
                    let partial = out_dir.join(format!(".incoming-{file}"));
                    std::io::copy(&mut zip.by_index(i)?, &mut File::create(&partial)?)?;
                    std::fs::rename(&partial, &out)?;
                }
            }
        }
        let local = self.read_store()?.export(&Version::new())?.ops;
        let writes = plan(&local, &header.ops, &header.parts, replace);
        let borrowed: Vec<(&str, &str, Value)> = writes.iter().map(|(e, f, v)| (e.as_str(), f.as_str(), v.clone())).collect();
        let mut changed = writes.len() as u32;
        {
            let mut store = lock(&self.store);
            if !borrowed.is_empty() {
                store.set_many(&borrowed)?;
            }
            if header.parts.settings {
                let mut restored_font_sizes = header.local_font_sizes.clone();
                if restored_font_sizes.is_empty() {
                    // Legacy snapshots (created before per-device font sizes) stored `fontSize` in CRDT ops.
                    let snap_state = state_of(&header.ops);
                    for (entity, fields) in snap_state {
                        if entity == "settings/reader" || entity.starts_with("settings/book/") {
                            if let Some(fs) = fields
                                .get("fontSize")
                                .and_then(Value::as_f64)
                                .filter(|fs| fs.is_finite() && *fs > 0.0)
                            {
                                restored_font_sizes.insert(entity, fs);
                            }
                        }
                    }
                }
                if replace {
                    store.local_delete_prefix(crate::api::LOCAL_FONT_SIZE_SETTINGS_PREFIX)?;
                }
                for (entity, fs) in restored_font_sizes {
                    if !fs.is_finite() || fs <= 0.0 {
                        continue;
                    }
                    let key = crate::api::local_font_size_key(&entity);
                    let existing = store.local_get(&key)?.and_then(|v| v.as_f64());
                    if replace || existing.is_none() {
                        if existing.map_or(true, |cur| (cur - fs).abs() > 1e-6) {
                            store.local_set(&key, &serde_json::json!(fs))?;
                            changed += 1;
                        }
                    }
                }
            }
        }
        lock(&self.manifests).clear();
        lock(&self.descriptions_cache).clear();
        lock(&self.section_html_cache).clear();
        lock(&self.touched_section_caches).clear();
        self.forget_all_drama();
        self.companion.clear_caches();
        self.companion.revalidate_active_turns_after_sync(self);
        Ok(changed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notes::{MarkStyle, TextPoint};
    use std::sync::Arc;

    const ALL: SnapshotParts = SnapshotParts { progress: true, notes: true, words: true, settings: true, files: false };

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("yuyue-snap-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn core(dir: &Path, name: &str) -> Arc<YuyueCore> {
        YuyueCore::open(dir.join(name).to_string_lossy().into_owned(), name.into(), "ios".into()).unwrap()
    }

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn mark(core: &YuyueCore, book: &str, sentence: u32, note: Option<&str>) -> String {
        let at = |o| TextPoint { sentence, offset: o };
        core.add_mark(book.into(), 1, at(0), at(4), "我与父亲".into(), MarkStyle::Yellow, note.map(str::to_string)).unwrap().id
    }

    #[test]
    fn a_snapshot_carries_notes_and_words_to_a_new_device() {
        let dir = temp("carry");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        mark(&a, &book.id, 0, Some("开头"));
        a.add_word("father".into(), None, Some("父亲".into()), book.id.clone(), 1, 0, "我与父亲".into()).unwrap();
        let file = dir.join("a.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), ALL).unwrap();

        let b = core(&dir, "b");
        assert_eq!(b.peek_snapshot(file.clone()).unwrap().counts.notes, 1);
        let info = b.read_snapshot(file.clone()).unwrap();
        assert_eq!((info.device_name.as_str(), info.counts.books, info.counts.notes, info.counts.words), ("a", 1, 1, 1));
        assert_eq!((info.now.notes, info.merged.notes, info.merged.words), (0, 1, 1));
        b.restore_snapshot(file, false).unwrap();
        let books = b.books().unwrap();
        // The book is on the shelf, its files still on the other device.
        assert_eq!((books.len(), books[0].available), (1, false));
        assert_eq!(b.marks(book.id.clone()).unwrap()[0].note.as_deref(), Some("开头"));
        assert_eq!(b.words().unwrap().len(), 1);
    }

    #[test]
    fn restored_snapshot_changes_sync_to_another_device() {
        let dir = temp("restore-sync");
        let source = core(&dir, "source");
        let book = source.import_book(fixture("beiying.epub")).unwrap();
        mark(&source, &book.id, 0, Some("恢复后也要同步"));
        let file = dir.join("source.yuyue").to_string_lossy().into_owned();
        source.make_snapshot(file.clone(), ALL).unwrap();

        let restored = core(&dir, "restored");
        restored.restore_snapshot(file, false).unwrap();
        let other = core(&dir, "other");
        let batch = restored.export_changes(other.sync_version().unwrap()).unwrap();
        other.import_changes(batch).unwrap();

        assert_eq!(other.books().unwrap().len(), 1);
        assert_eq!(other.marks(book.id).unwrap()[0].note.as_deref(), Some("恢复后也要同步"));
    }

    #[test]
    fn files_come_along_when_asked() {
        let dir = temp("files");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        let file = dir.join("a.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), SnapshotParts { files: true, ..ALL }).unwrap();
        assert!(a.read_snapshot(file.clone()).unwrap().counts.file_bytes > 0);

        let b = core(&dir, "b");
        b.restore_snapshot(file, false).unwrap();
        let books = b.books().unwrap();
        assert!(books[0].available);
        assert_eq!(b.sentences(book.id.clone(), 0).unwrap(), a.sentences(book.id, 0).unwrap());
    }

    #[test]
    fn linked_pdf_survives_relocation_and_keeps_its_source_out_of_snapshot_metadata() {
        let dir = temp("linked");
        let source = dir.join("my scanned book.pdf");
        std::fs::copy(fixture("sample.pdf"), &source).unwrap();
        let a = core(&dir, "a");
        let book = a.link_book(source.to_string_lossy().into_owned()).unwrap();
        let cached = a.books_dir.join(&book.id);
        assert_eq!(a.original_file(book.id.clone()).unwrap(), source.to_string_lossy());
        assert!(!cached.join("original.pdf").exists());

        let moved = dir.join("moved book.pdf");
        std::fs::rename(&source, &moved).unwrap();
        assert!(a.original_file(book.id.clone()).is_err());
        assert_eq!(a.link_book(moved.to_string_lossy().into_owned()).unwrap().id, book.id);
        assert_eq!(a.original_file(book.id.clone()).unwrap(), moved.to_string_lossy());

        let backup = dir.join("backup.yuyue");
        let backup_path = backup.to_string_lossy().into_owned();
        a.make_snapshot(backup_path.clone(), SnapshotParts { files: true, ..ALL }).unwrap();
        let zip = ZipArchive::new(File::open(backup).unwrap()).unwrap();
        let names = zip.file_names().collect::<std::result::Result<Vec<_>, _>>().unwrap();
        assert!(names.iter().any(|name| name.ends_with("/original.pdf")));
        assert!(!names.iter().any(|name| name.contains(crate::book::LOCAL_SOURCE)));
        assert!(book_entry(&Path::new("books").join(&book.id).join(".LOCAL-SOURCE")).is_none());

        let b = core(&dir, "b");
        b.restore_snapshot(backup_path, false).unwrap();
        let restored = b.original_file(book.id.clone()).unwrap();
        assert_eq!(std::fs::read(restored).unwrap(), std::fs::read(&moved).unwrap());
        a.delete_book(book.id).unwrap();
        assert!(moved.is_file());
    }

    #[test]
    fn merge_keeps_what_is_newer_here_and_replace_takes_the_snapshot() {
        let dir = temp("modes");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        let first = mark(&a, &book.id, 0, Some("旧的想法"));
        let file = dir.join("a.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), ALL).unwrap();

        // Changed after the snapshot: a newer thought, and a highlight it doesn't have.
        a.set_mark_note(book.id.clone(), first.clone(), Some("新的想法".into())).unwrap();
        mark(&a, &book.id, 2, None);

        let info = a.read_snapshot(file.clone()).unwrap();
        assert_eq!((info.now.notes, info.merged.notes, info.replaced.notes), (2, 2, 1));
        a.restore_snapshot(file.clone(), false).unwrap();
        let marks = a.marks(book.id.clone()).unwrap();
        assert_eq!(marks.len(), 2);
        assert_eq!(marks.iter().find(|m| m.id == first).unwrap().note.as_deref(), Some("新的想法"));

        a.restore_snapshot(file, true).unwrap();
        let marks = a.marks(book.id.clone()).unwrap();
        assert_eq!((marks.len(), marks[0].note.as_deref()), (1, Some("旧的想法")));
        // The book stays, and its own register wasn't turned back.
        assert_eq!(a.books().unwrap().len(), 1);
    }

    #[test]
    fn only_the_parts_asked_for() {
        let dir = temp("parts");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        mark(&a, &book.id, 0, None);
        a.add_word("father".into(), None, None, book.id.clone(), 1, 0, "我与父亲".into()).unwrap();
        let file = dir.join("a.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), SnapshotParts { notes: false, ..ALL }).unwrap();
        let b = core(&dir, "b");
        b.restore_snapshot(file, false).unwrap();
        assert!(b.marks(book.id.clone()).unwrap().is_empty());
        assert_eq!(b.words().unwrap().len(), 1);
    }

    #[test]
    fn not_a_snapshot_and_paths_outside_are_refused() {
        let dir = temp("bad");
        let a = core(&dir, "a");
        let plain = dir.join("plain.yuyue");
        std::fs::write(&plain, b"hello").unwrap();
        assert!(a.read_snapshot(plain.to_string_lossy().into_owned()).is_err());

        assert!(book_entry(Path::new("books/0123456789abcdef0123456789abcdef/book.json")).is_some());
        assert!(book_entry(Path::new("books/0123456789abcdef0123456789abcdef")).is_none());
        assert!(book_entry(Path::new("books/../escape/book.json")).is_none());
        assert!(book_entry(Path::new("books/notanid/book.json")).is_none());
        assert!(book_entry(Path::new("other/0123456789abcdef0123456789abcdef/x")).is_none());
        assert!(podcast_entry(Path::new("podcast_hub/issues/abc123.json")).is_some());
        assert!(podcast_entry(Path::new("podcast_hub/clips/clip-123.m4a")).is_some());
        assert!(podcast_entry(Path::new("podcast_hub/issues/../escape.json")).is_none());
        assert!(podcast_entry(Path::new("podcast_hub/issues/.hidden.json")).is_none());
    }

    #[test]
    fn podcast_issues_transcripts_and_notes_round_trip_in_snapshot() {
        let dir = temp("podcast");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        let brief = a
            .build_studio_brief(crate::podcast_hub::studio::StudioKind::BookGuide, vec![book.id.clone()], 8, None)
            .unwrap();
        let draft = a.finalize_studio_script(brief, String::new());
        let issue = a
            .podcast_save_studio_issue(crate::podcast_hub::studio::StudioKind::BookGuide, draft, vec![book.id], "zh-Hans".into())
            .unwrap();
        a.podcast_save_playback(issue.id.clone(), 42.0, Some(480)).unwrap();
        a.podcast_add_clip(issue.id.clone(), 10.0, 22.0, Some("林深".into()), "摘录这句".into(), Some("想法".into()), None)
            .unwrap();
        a.podcast_add_interrupt(issue.id.clone(), 15.0, "这句怎么理解？".into(), "看前文语境。".into())
            .unwrap();

        let file = dir.join("pod.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), SnapshotParts { files: true, ..ALL }).unwrap();

        let b = core(&dir, "b");
        b.restore_snapshot(file, false).unwrap();
        let restored = b.podcast_issue(issue.id.clone()).unwrap();
        assert_eq!(restored.position_sec, 42.0);
        assert!(!b.podcast_transcript(issue.id.clone()).is_empty());
        assert_eq!(b.podcast_clips(Some(issue.id.clone())).unwrap().len(), 1);
        assert_eq!(b.podcast_interrupts(issue.id).unwrap().len(), 1);
    }

    #[test]
    fn custom_paper_background_images_round_trip_in_snapshot() {
        let dir = temp("paper-img");
        let a = core(&dir, "a");
        let png = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDRsnapshot-paper".to_vec();
        let img = a.import_paper_image(png.clone()).unwrap();
        let saved = a
            .save_custom_paper(crate::paper::CustomPaper {
                id: String::new(),
                name: "古籍纸页".into(),
                bg: "#F5F0E1".into(),
                ink: None,
                layout: crate::document::Paper::Kami,
                texture: crate::paper::PaperTexture::None,
                bg_image: Some(img.clone()),
                bg_image_mode: Some(crate::paper::PaperImageMode::Stretch),
                bg_image_opacity: Some(0.85),
            })
            .unwrap();

        let file = dir.join("paper.yuyue").to_string_lossy().into_owned();
        a.make_snapshot(file.clone(), ALL).unwrap();

        let b = core(&dir, "b");
        b.restore_snapshot(file, false).unwrap();
        let list = b.custom_papers().unwrap();
        assert_eq!(list.len(), 1);
        assert_eq!(list[0], saved);
        let restored_path = b.paper_image_path(img.clone()).expect("paper image restored");
        assert_eq!(std::fs::read(restored_path).unwrap(), png);
        assert!(paper_entry(Path::new("papers/a1b2c3d4.png")).is_some());
        assert!(paper_entry(Path::new("papers/../escape.png")).is_none());
        assert!(paper_entry(Path::new("papers/nested/a.png")).is_none());
    }

    #[test]
    fn streaming_snapshot_counts_matches_full_export_counts_and_bytes() {
        let dir = temp("streaming-counts");
        let a = core(&dir, "a");
        let book = a.import_book(fixture("beiying.epub")).unwrap();
        a.save_progress(book.id.clone(), crate::api::Position { section: 0, sentence: 1 }).unwrap();
        let m1 = mark(&a, &book.id, 0, Some("保留的批注"));
        let m2 = mark(&a, &book.id, 1, None);
        a.delete_mark(book.id.clone(), m2).unwrap();
        let _ = m1;
        a.add_word("ephemeral".into(), Some("短暂的".into()), None, book.id.clone(), 0, 0, "ephemeral life".into()).unwrap();
        a.save_replace_rule(crate::rules::ReplaceRule {
            id: String::new(),
            book: None,
            find: "foo".into(),
            replace: "bar".into(),
            regex: false,
            speech_only: false,
            enabled: true,
            order: 0.0,
        }).unwrap();
        a.save_color_rule(crate::color_rules::ColorRule {
            id: String::new(),
            book: None,
            name: "对话".into(),
            kind: crate::color_rules::ColorRuleKind::Pair,
            pattern: "“".into(),
            close: "”".into(),
            include_delimiters: true,
            color: "#336699".into(),
            dark_color: None,
            style: crate::color_rules::ColorRuleStyle::Text,
            enabled: true,
            order: 0.0,
        }).unwrap();

        let fast = a.snapshot_counts().unwrap();
        let ops = a.snapshot_ops(&ALL).unwrap();
        let expected_counts = counts_of(&state_of(&ops));
        let expected_data_bytes = serde_json::to_vec(&ops).unwrap().len() as u64;

        assert_eq!(fast.books, expected_counts.books);
        assert_eq!(fast.read, expected_counts.read);
        assert_eq!(fast.notes, expected_counts.notes);
        assert_eq!(fast.words, expected_counts.words);
        assert_eq!(fast.rules, expected_counts.rules);
        assert_eq!(fast.data_bytes, expected_data_bytes);
        assert!(fast.file_bytes > 0);
    }
}
