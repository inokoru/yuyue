//! 书的记录: what the reader keeps about a book besides reading it — a score, a line of their
//! own, tags — and books kept only as a record (a paper book, one read elsewhere).
//!
//! Registers: `book/<id>` · `rating` (1–5), `comment`, `record` (no files: only the record is
//! kept); `tag/<book>/<tag>` · `on`, one register per
//! pair as collection membership is, so tags added on two devices both survive a sync.

use std::collections::BTreeMap;

use serde_json::{Value, json};

use crate::api::{BookSummary, YuyueCore, lock, now_ms};
use crate::error::{CoreError, Result};
use crate::shelf::ReadingStatus;
use crate::store::StoreReader;

pub(crate) fn rating_of(fields: &BTreeMap<String, Value>) -> Option<u8> {
    fields.get("rating").and_then(Value::as_u64).filter(|r| (1..=5).contains(r)).map(|r| r as u8)
}

pub(crate) fn is_record(fields: &BTreeMap<String, Value>) -> bool {
    fields.get("record") == Some(&json!(true))
}

/// A book's tags, in the order they were first put on.
pub(crate) fn tags_of(store: &StoreReader, book: &str) -> Result<Vec<String>> {
    let prefix = format!("tag/{book}/");
    let mut raw: BTreeMap<String, (bool, String)> = BTreeMap::new();
    store.visit_prefix_rows(&prefix, |entity, field, value, hlc| {
        let Some(tag) = entity.strip_prefix(&prefix) else { return };
        let entry = raw.entry(tag.to_string()).or_insert((false, String::new()));
        match field {
            "on" => entry.0 = value == json!(true),
            "since" => entry.1 = hlc.to_string(),
            _ => {}
        }
    })?;
    let mut tags: Vec<(String, String)> = raw
        .into_iter()
        .filter(|(_, (on, _))| *on)
        .map(|(tag, (_, since))| (since, tag))
        .collect();
    tags.sort();
    Ok(tags.into_iter().map(|(_, t)| t).collect())
}

fn clean_line(text: &str, max: usize) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(max).collect()
}

/// A tag is a few words; `/` would read as a new part of the register's name.
fn clean_tag(tag: &str) -> Result<String> {
    let tag = clean_line(&tag.replace('/', " "), 20);
    if tag.is_empty() {
        return Err(CoreError::Invalid { detail: crate::i18n::tr("请输入标签名称", "A tag needs a word") });
    }
    Ok(tag)
}

/// A fresh book id, shaped like the hash ids of imported books (32 hex digits).
fn record_id() -> String {
    let part = || getrandom::u64().unwrap_or_else(|_| now_ms() as u64 ^ ((std::process::id() as u64) << 40));
    format!("{:016x}{:016x}", part(), part())
}

#[uniffi::export]
impl YuyueCore {
    /// 加一本书: a book kept only as a record, by its title. The rest can come later.
    pub fn add_record_book(&self, title: String, authors: Vec<String>, status: ReadingStatus) -> Result<BookSummary> {
        let title = clean_line(&title, 200);
        if title.is_empty() {
            return Err(CoreError::Invalid { detail: crate::i18n::tr("请输入书名", "A book needs a title") });
        }
        let authors: Vec<String> = authors.iter().map(|a| clean_line(a, 100)).filter(|a| !a.is_empty()).collect();
        let id = record_id();
        lock(&self.store).set_fields(
            &format!("book/{id}"),
            &[
                ("title", json!(title)),
                ("authors", json!(authors)),
                ("record", json!(true)),
                ("addedAt", json!(now_ms())),
                ("deleted", json!(false)),
            ],
        )?;
        if status != ReadingStatus::Want {
            self.set_status(id.clone(), status)?;
        }
        self.summary(&id)
    }

    /// 只删文件，留下记录: the book's files go (on every device, at the next purge); its status,
    /// score, notes and dates stay, as a book kept only as a record. Importing the file again
    /// brings it back as it was.
    pub fn keep_record_only(&self, book: String) -> Result<BookSummary> {
        self.book_dir(&book)?;
        lock(&self.store).set_fields(&format!("book/{book}"), &[("record", json!(true)), ("recordAt", json!(now_ms()))])?;
        lock(&self.manifests).remove(&book);
        lock(&self.descriptions_cache).remove(&book);
        self.invalidate_section_html_cache(&book);
        crate::companion::coverage::cancel_book_turns(self, &book, false);
        self.companion.clear_book_caches(&book);
        self.cleanup_reflow_dir(&book);
        self.summary(&book)
    }

    /// 简介: what the book says about itself, when it says something (EPUB only).
    pub fn book_description(&self, book: String) -> Result<Option<String>> {
        if let Some(cached) = lock(&self.descriptions_cache).get(&book) {
            return Ok(cached.clone());
        }
        let desc = if self.manifest_for_shelf(&book).is_ok_and(|m| m.format == crate::book::Format::Epub) {
            self.book_dir(&book)
                .ok()
                .and_then(|dir| crate::book::original_path(&dir, crate::book::Format::Epub).ok())
                .and_then(|path| crate::epub::description(&path).unwrap_or(None))
        } else {
            None
        };
        let mut cache = lock(&self.descriptions_cache);
        if cache.len() >= 128 && !cache.contains_key(&book) {
            cache.clear();
        }
        cache.insert(book, desc.clone());
        Ok(desc)
    }

    /// 你的评分: 1–5 stars, or none.
    pub fn set_rating(&self, book: String, rating: Option<u8>) -> Result<()> {
        self.book_dir(&book)?;
        let value = match rating {
            Some(r) if (1..=5).contains(&r) => json!(r),
            Some(_) => return Err(CoreError::Invalid { detail: "rating".into() }),
            None => Value::Null,
        };
        lock(&self.store).set(&format!("book/{book}"), "rating", value)
    }

    /// 短评: a few lines of the reader's own. Empty takes it away.
    pub fn set_comment(&self, book: String, comment: Option<String>) -> Result<()> {
        self.book_dir(&book)?;
        let comment = comment.map(|c| c.trim().chars().take(2000).collect::<String>()).filter(|c| !c.is_empty());
        lock(&self.store).set(&format!("book/{book}"), "comment", comment.map_or(Value::Null, |c| json!(c)))
    }

    /// Puts a tag on a book, or takes it off.
    pub fn set_tag(&self, book: String, tag: String, on: bool) -> Result<()> {
        self.book_dir(&book)?;
        let tag = clean_tag(&tag)?;
        let entity = format!("tag/{book}/{tag}");
        let mut store = lock(&self.store);
        let mut fields = vec![("on", json!(on))];
        if on && store.get(&entity, "since")?.is_none() {
            fields.push(("since", json!(now_ms())));
        }
        store.set_fields(&entity, &fields)
    }

    /// Every tag in use, the most used first: what to offer when tagging another book.
    pub fn all_tags(&self) -> Result<Vec<String>> {
        let store = self.read_store()?;
        let live: std::collections::HashSet<String> = store
            .live_entities("book/", &[])?
            .into_iter()
            .filter_map(|e| e.strip_prefix("book/").map(str::to_string))
            .collect();
        let mut counts: BTreeMap<String, u32> = BTreeMap::new();
        for entity in store.entities_with_true("tag/", "on")? {
            let Some((book, tag)) = entity.strip_prefix("tag/").and_then(|r| r.split_once('/')) else { continue };
            if live.contains(book) {
                *counts.entry(tag.to_string()).or_default() += 1;
            }
        }
        let mut out: Vec<(u32, String)> = counts.into_iter().map(|(t, n)| (n, t)).collect();
        out.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
        Ok(out.into_iter().map(|(_, t)| t).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-tracking-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    fn find(core: &YuyueCore, id: &str) -> BookSummary {
        core.books().unwrap().into_iter().find(|b| b.id == id).unwrap()
    }

    #[test]
    fn five_statuses_hand_chosen_wins() {
        let dir = temp("status");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let b = core.import_book(fixture("beiying.txt")).unwrap();
        assert_eq!(b.status, ReadingStatus::Want);
        assert_eq!(b.started_at, None);

        core.save_progress(b.id.clone(), crate::api::Position { section: 0, sentence: 0 }).unwrap();
        let read = find(&core, &b.id);
        assert_eq!(read.status, ReadingStatus::Reading);
        assert!(read.started_at.is_some(), "opening it records the day it was begun");

        core.set_status(b.id.clone(), ReadingStatus::Paused).unwrap();
        // Reading on doesn't take it out of 搁置: only the reader does.
        core.save_progress(b.id.clone(), crate::api::Position { section: 0, sentence: 3 }).unwrap();
        assert_eq!(find(&core, &b.id).status, ReadingStatus::Paused);

        core.set_status(b.id.clone(), ReadingStatus::Finished).unwrap();
        let done = find(&core, &b.id);
        assert_eq!(done.status, ReadingStatus::Finished);
        assert!(done.finished_at.is_some());
        core.save_progress(b.id.clone(), crate::api::Position { section: 0, sentence: 0 }).unwrap();
        let revisited = find(&core, &b.id);
        assert_eq!((revisited.status, revisited.finished_at), (ReadingStatus::Finished, done.finished_at));
        core.set_status(b.id.clone(), ReadingStatus::Dropped).unwrap();
        let dropped = find(&core, &b.id);
        assert_eq!((dropped.status, dropped.finished_at), (ReadingStatus::Dropped, None));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn rating_comment_tags() {
        let dir = temp("notes");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let b = core.import_book(fixture("beiying.txt")).unwrap();
        core.set_rating(b.id.clone(), Some(4)).unwrap();
        assert!(core.set_rating(b.id.clone(), Some(6)).is_err());
        core.set_comment(b.id.clone(), Some("  父亲的背影  ".into())).unwrap();
        core.set_tag(b.id.clone(), "散文".into(), true).unwrap();
        core.set_tag(b.id.clone(), "二刷".into(), true).unwrap();
        core.set_tag(b.id.clone(), "a/b".into(), true).unwrap();
        assert!(core.set_tag(b.id.clone(), "  ".into(), true).is_err());
        let s = find(&core, &b.id);
        assert_eq!((s.rating, s.comment.as_deref()), (Some(4), Some("父亲的背影")));
        assert_eq!(s.tags, ["散文", "二刷", "a b"]);
        core.set_tag(b.id.clone(), "二刷".into(), false).unwrap();
        core.set_rating(b.id.clone(), None).unwrap();
        core.set_comment(b.id.clone(), Some(" ".into())).unwrap();
        let s = find(&core, &b.id);
        assert_eq!((s.rating, s.comment, s.tags.len()), (None, None, 2));
        assert_eq!(core.all_tags().unwrap().len(), 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn paper_book_record() {
        let dir = temp("paper");
        let core = YuyueCore::open(dir.clone(), "iPhone".into(), "ios".into()).unwrap();
        assert!(core.add_record_book("  ".into(), vec![], ReadingStatus::Want).is_err());
        let b = core.add_record_book(" 我与地坛 ".into(), vec!["史铁生".into()], ReadingStatus::Want).unwrap();
        assert_eq!((b.title.as_str(), b.record, b.available, b.status), ("我与地坛", true, false, ReadingStatus::Want));
        assert_eq!(b.progress, 0.0);

        core.set_status(b.id.clone(), ReadingStatus::Reading).unwrap();
        let reading = find(&core, &b.id);
        assert_eq!(reading.status, ReadingStatus::Reading);
        assert!(reading.started_at.is_some());

        let later = core.add_record_book("边城".into(), vec![], ReadingStatus::Finished).unwrap();
        assert_eq!(later.status, ReadingStatus::Finished);
        assert!(later.finished_at.is_some());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn keep_only_the_record() {
        let dir = temp("keep");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let b = core.import_book(fixture("beiying.txt")).unwrap();
        core.set_status(b.id.clone(), ReadingStatus::Finished).unwrap();
        core.set_rating(b.id.clone(), Some(5)).unwrap();
        let kept = core.keep_record_only(b.id.clone()).unwrap();
        assert_eq!((kept.record, kept.available, kept.rating), (true, false, Some(5)));
        assert_eq!(kept.title, b.title);
        assert_eq!(core.purge_deleted(0).unwrap(), 1, "the files go");
        let still = find(&core, &b.id);
        assert_eq!((still.status, still.rating), (ReadingStatus::Finished, Some(5)));
        // The same file again: the book comes back, its record with it.
        let again = core.import_book(fixture("beiying.txt")).unwrap();
        assert_eq!((again.record, again.available, again.rating), (false, true, Some(5)));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn records_and_tags_merge_across_devices() {
        let (da, db) = (temp("a"), temp("b"));
        let a = YuyueCore::open(da.clone(), "iPhone".into(), "ios".into()).unwrap();
        let b = YuyueCore::open(db.clone(), "Mac".into(), "macos".into()).unwrap();
        let x = a.add_record_book("活着".into(), vec!["余华".into()], ReadingStatus::Want).unwrap();
        b.import_changes(a.export_changes(b.sync_version().unwrap()).unwrap()).unwrap();
        a.set_tag(x.id.clone(), "小说".into(), true).unwrap();
        b.set_tag(x.id.clone(), "送人".into(), true).unwrap();
        b.set_rating(x.id.clone(), Some(5)).unwrap();
        b.import_changes(a.export_changes(b.sync_version().unwrap()).unwrap()).unwrap();
        a.import_changes(b.export_changes(a.sync_version().unwrap()).unwrap()).unwrap();
        for core in [&a, &b] {
            let s = find(core, &x.id);
            assert_eq!((s.record, s.rating, s.tags.len()), (true, Some(5), 2));
        }
        std::fs::remove_dir_all(&da).unwrap();
        std::fs::remove_dir_all(&db).unwrap();
    }
}

#[cfg(test)]
mod description_tests {
    use super::*;

    #[test]
    fn description_or_none() {
        let dir = std::env::temp_dir().join(format!("yuyue-desc-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let epub = core.import_book(format!("{}/../../fixtures/books/edge-cases.epub", env!("CARGO_MANIFEST_DIR"))).unwrap();
        let txt = core.import_book(format!("{}/../../fixtures/books/beiying.txt", env!("CARGO_MANIFEST_DIR"))).unwrap();
        assert!(core.book_description(epub.id).is_ok());
        assert_eq!(core.book_description(txt.id).unwrap(), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
