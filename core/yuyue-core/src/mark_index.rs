//! Global derived annotations index (`mark_index` SQLite table in `library.db`).
//!
//! All highlights and thoughts remain stored as CRDT registers (`mark/<book>/<id>`); this module
//! maintains a strictly device-local, auto-reconciled relational index so every app (Windows,
//! macOS/iOS, Android) can list, filter, group by book/chapter, and search across the whole
//! library in milliseconds without N+1 per-book scans or wire-format changes.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use rusqlite::types::Value as SqlValue;
use rusqlite::{OptionalExtension, params, params_from_iter};
use serde_json::Value;

use crate::api::{YuyueCore, lock};
use crate::book::Manifest;
use crate::error::Result;
use crate::notes::{Mark, MarkRef, MarkStyle, TextPoint, live, mark_from};
use crate::store::MARK_INDEX_READY_STATE;

/// Ordering for `query_mark_index`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MarkIndexSort {
    /// Most recently highlighted first (`at DESC`).
    Recent,
    /// In-book reading order (`section`, `start.sentence`, `start.offset`, `at`).
    ReadingOrder,
}

/// Thought presence filter for global annotations index queries.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum MarkNoteFilter {
    /// Both plain highlights and highlights with thoughts.
    All,
    /// Only highlights that carry a non-empty thought (`note`).
    WithNote,
    /// Only plain highlights without a thought (`note` is null or empty).
    WithoutNote,
}

/// Filter and pagination parameters for querying the global annotations index.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MarkIndexFilter {
    /// Optional search query; whitespace-separated tokens must all match (case-insensitively)
    /// across book title, authors, chapter title, quote text, and thought text.
    #[uniffi(default = None)]
    pub query: Option<String>,
    /// When set, restrict results to this book ID.
    #[uniffi(default = None)]
    pub book_id: Option<String>,
    /// When set, restrict results to this highlight style.
    #[uniffi(default = None)]
    pub style: Option<MarkStyle>,
    /// Filter by whether a highlight has a thought (`None` = `MarkNoteFilter::All`).
    #[uniffi(default = None)]
    pub note_filter: Option<MarkNoteFilter>,
    pub sort: MarkIndexSort,
    /// Maximum rows to return (`0` returns all matching rows).
    #[uniffi(default = 0)]
    pub limit: u32,
    /// Row offset for pagination.
    #[uniffi(default = 0)]
    pub offset: u32,
}

/// One indexed highlight/thought together with its resolved book and chapter metadata.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct IndexedMark {
    pub book_id: String,
    pub book_title: String,
    pub book_authors: Vec<String>,
    /// Resolved chapter title (from TOC/section metadata in the book's chosen script), if known.
    pub chapter_title: Option<String>,
    pub mark: Mark,
}

/// Per-book aggregate in the global annotations index (for "按书" navigation).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct MarkIndexBookSummary {
    pub book_id: String,
    pub book_title: String,
    pub book_authors: Vec<String>,
    pub total_marks: u32,
    pub thought_count: u32,
    pub latest_at: i64,
}

/// One page of results from `query_mark_index`, alongside aggregate totals across all matches.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct MarkIndexPage {
    pub items: Vec<IndexedMark>,
    /// Total matching highlights across all pages.
    pub total_count: u32,
    /// Distinct books represented among all matching highlights.
    pub book_count: u32,
    /// Matching highlights that include a non-empty thought.
    pub thought_count: u32,
    /// Whether additional rows remain beyond `offset + items.len()`.
    pub has_more: bool,
}

struct MarkIndexRow {
    book_id: String,
    mark_id: String,
    book_title: String,
    book_authors_json: String,
    section: u32,
    chapter_title: String,
    start_sentence: u32,
    start_offset: u32,
    end_sentence: u32,
    end_offset: u32,
    text: String,
    note: Option<String>,
    style: String,
    at: i64,
    heard: bool,
    search_text: String,
}

impl MarkIndexRow {
    fn new(
        book_id: &str,
        book_title: &str,
        book_authors: &[String],
        chapter_title: Option<&str>,
        mark: &Mark,
    ) -> Self {
        let chapter = chapter_title.unwrap_or("").trim().to_string();
        let authors_json = serde_json::to_string(book_authors).unwrap_or_else(|_| "[]".to_string());
        let search_text = build_search_text(book_title, book_authors, &chapter, &mark.text, mark.note.as_deref());
        Self {
            book_id: book_id.to_string(),
            mark_id: mark.id.clone(),
            book_title: book_title.to_string(),
            book_authors_json: authors_json,
            section: mark.section,
            chapter_title: chapter,
            start_sentence: mark.start.sentence,
            start_offset: mark.start.offset,
            end_sentence: mark.end.sentence,
            end_offset: mark.end.offset,
            text: mark.text.clone(),
            note: mark.note.clone(),
            style: mark.style.name().to_string(),
            at: mark.at,
            heard: mark.heard,
            search_text,
        }
    }
}

pub(crate) fn resolve_book_meta(fields: &BTreeMap<String, Value>, manifest: Option<&Manifest>) -> (String, Vec<String>) {
    let text = |k: &str| fields.get(k).and_then(Value::as_str).map(str::to_string);
    let title = text("titleEdit")
        .or_else(|| manifest.map(|m| m.title.clone()))
        .or_else(|| text("title"))
        .unwrap_or_default();
    let authors = ["authorsEdit", "authors"]
        .iter()
        .filter(|k| **k == "authorsEdit" || manifest.is_none())
        .find_map(|k| fields.get(*k).and_then(|v| serde_json::from_value(v.clone()).ok()))
        .or_else(|| manifest.map(|m| m.authors.clone()))
        .unwrap_or_default();
    (title, authors)
}

/// Resolves the human-readable chapter title for a highlight position.
///
/// Matches Apple `BookDetail.chapterTitle(for:)` for EPUB/TXT while also supporting sentence-indexed
/// TOC entries (such as Markdown headings inside section 0).
pub(crate) fn chapter_title_for(
    manifest: &Manifest,
    section: u32,
    start_sentence: u32,
    script: Option<crate::rules::Script>,
) -> Option<String> {
    let same_section: Vec<_> = manifest
        .toc
        .iter()
        .filter(|e| e.section == section && !e.title.trim().is_empty())
        .collect();

    let toc_title = if same_section.iter().any(|e| e.sentence.is_some()) {
        same_section
            .iter()
            .rev()
            .find(|e| e.sentence.is_some_and(|s| s <= start_sentence))
            .copied()
            .or_else(|| manifest.toc.iter().rev().find(|e| e.section < section && !e.title.trim().is_empty()))
            .or_else(|| same_section.first().copied())
            .map(|e| e.title.as_str())
    } else {
        same_section
            .first()
            .copied()
            .or_else(|| manifest.toc.iter().rev().find(|e| e.section < section && !e.title.trim().is_empty()))
            .map(|e| e.title.as_str())
    };

    let raw = toc_title
        .or_else(|| manifest.sections.get(section as usize).and_then(|s| s.title.as_deref()))
        .map(str::trim)
        .filter(|s| !s.is_empty())?;

    let converted = match script {
        Some(sc) => sc.convert(raw),
        None => raw.to_string(),
    };
    let trimmed = converted.trim();
    if trimmed.is_empty() { None } else { Some(trimmed.to_string()) }
}

fn normalize_for_search(raw: &str) -> String {
    raw.replace('\u{3000}', " ")
        .replace("\r\n", "\n")
        .replace('\r', "\n")
        .to_lowercase()
}

fn build_search_text(
    book_title: &str,
    book_authors: &[String],
    chapter_title: &str,
    text: &str,
    note: Option<&str>,
) -> String {
    let authors = book_authors.join(" ");
    let mut combined = String::with_capacity(
        book_title.len() + authors.len() + chapter_title.len() + text.len() + note.map_or(0, str::len) + 8,
    );
    combined.push_str(book_title);
    combined.push('\n');
    combined.push_str(&authors);
    combined.push('\n');
    combined.push_str(chapter_title);
    combined.push('\n');
    combined.push_str(text);
    if let Some(n) = note
        && !n.is_empty()
    {
        combined.push('\n');
        combined.push_str(n);
    }
    normalize_for_search(&combined)
}

fn escape_like(token: &str) -> String {
    let mut out = String::with_capacity(token.len() + 2);
    out.push('%');
    for ch in token.chars() {
        match ch {
            '\\' | '%' | '_' => {
                out.push('\\');
                out.push(ch);
            }
            _ => out.push(ch),
        }
    }
    out.push('%');
    out
}

fn tokenize_query(query: Option<&str>) -> Vec<String> {
    let Some(raw) = query else { return Vec::new() };
    let mut seen = std::collections::HashSet::new();
    normalize_for_search(raw)
        .split_whitespace()
        .filter(|t| !t.is_empty() && seen.insert((*t).to_string()))
        .take(64)
        .map(escape_like)
        .collect()
}

fn build_where_clause(
    book_id: Option<&str>,
    style: Option<MarkStyle>,
    note_filter: MarkNoteFilter,
    query: Option<&str>,
) -> (String, Vec<SqlValue>) {
    let mut clauses: Vec<String> = Vec::new();
    let mut params: Vec<SqlValue> = Vec::new();

    if let Some(bid) = book_id.map(str::trim).filter(|b| !b.is_empty()) {
        params.push(SqlValue::Text(bid.to_string()));
        clauses.push(format!("book_id = ?{}", params.len()));
    }
    if let Some(st) = style {
        params.push(SqlValue::Text(st.name().to_string()));
        clauses.push(format!("style = ?{}", params.len()));
    }
    match note_filter {
        MarkNoteFilter::All => {}
        MarkNoteFilter::WithNote => clauses.push("note IS NOT NULL AND note != ''".to_string()),
        MarkNoteFilter::WithoutNote => clauses.push("(note IS NULL OR note = '')".to_string()),
    }
    for pattern in tokenize_query(query) {
        params.push(SqlValue::Text(pattern));
        clauses.push(format!("search_text LIKE ?{} ESCAPE '\\'", params.len()));
    }

    let where_sql = if clauses.is_empty() {
        String::new()
    } else {
        format!(" WHERE {}", clauses.join(" AND "))
    };
    (where_sql, params)
}

fn set_ready(conn: &rusqlite::Connection) -> Result<()> {
    conn.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('mark_index_state', ?1)")?
        .execute([MARK_INDEX_READY_STATE])?;
    Ok(())
}

pub(crate) fn upsert_mark_row_in_tx(
    tx: &rusqlite::Transaction<'_>,
    book_id: &str,
    book_title: &str,
    book_authors: &[String],
    chapter_title: Option<&str>,
    mark: &Mark,
) -> Result<()> {
    let row = MarkIndexRow::new(book_id, book_title, book_authors, chapter_title, mark);
    tx.prepare_cached(
        "INSERT OR REPLACE INTO mark_index (
            book_id, mark_id, book_title, book_authors_json, section, chapter_title,
            start_sentence, start_offset, end_sentence, end_offset,
            text, note, style, at, heard, search_text
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)",
    )?
    .execute(params![
        row.book_id,
        row.mark_id,
        row.book_title,
        row.book_authors_json,
        row.section as i64,
        row.chapter_title,
        row.start_sentence as i64,
        row.start_offset as i64,
        row.end_sentence as i64,
        row.end_offset as i64,
        row.text,
        row.note,
        row.style,
        row.at,
        if row.heard { 1i64 } else { 0i64 },
        row.search_text,
    ])?;
    set_ready(tx)
}

pub(crate) fn update_mark_style_in_tx(
    tx: &rusqlite::Transaction<'_>,
    book_id: &str,
    mark_id: &str,
    style: MarkStyle,
) -> Result<()> {
    tx.prepare_cached("UPDATE mark_index SET style = ?1 WHERE book_id = ?2 AND mark_id = ?3")?
        .execute(params![style.name(), book_id, mark_id])?;
    set_ready(tx)
}

pub(crate) fn update_mark_note_in_tx(
    tx: &rusqlite::Transaction<'_>,
    book_id: &str,
    mark_id: &str,
    note: Option<&str>,
) -> Result<()> {
    let existing: Option<(String, String, String, String)> = tx
        .prepare_cached(
            "SELECT book_title, book_authors_json, chapter_title, text FROM mark_index WHERE book_id = ?1 AND mark_id = ?2",
        )?
        .query_row(params![book_id, mark_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .optional()?;
    if let Some((book_title, authors_json, chapter_title, text)) = existing {
        let authors: Vec<String> = serde_json::from_str(&authors_json).unwrap_or_default();
        let search_text = build_search_text(&book_title, &authors, &chapter_title, &text, note);
        tx.prepare_cached("UPDATE mark_index SET note = ?1, search_text = ?2 WHERE book_id = ?3 AND mark_id = ?4")?
            .execute(params![note, search_text, book_id, mark_id])?;
    }
    set_ready(tx)
}

pub(crate) fn update_mark_range_in_tx(
    tx: &rusqlite::Transaction<'_>,
    book_id: &str,
    mark_id: &str,
    start: TextPoint,
    end: TextPoint,
    text: &str,
    chapter_title: Option<&str>,
) -> Result<()> {
    let existing: Option<(String, String, String, Option<String>)> = tx
        .prepare_cached(
            "SELECT book_title, book_authors_json, chapter_title, note FROM mark_index WHERE book_id = ?1 AND mark_id = ?2",
        )?
        .query_row(params![book_id, mark_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .optional()?;
    if let Some((book_title, authors_json, old_chapter, note)) = existing {
        let authors: Vec<String> = serde_json::from_str(&authors_json).unwrap_or_default();
        let chapter = chapter_title.map(|c| c.trim().to_string()).unwrap_or(old_chapter);
        let search_text = build_search_text(&book_title, &authors, &chapter, text, note.as_deref());
        tx.prepare_cached(
            "UPDATE mark_index
             SET chapter_title = ?1, start_sentence = ?2, start_offset = ?3,
                 end_sentence = ?4, end_offset = ?5, text = ?6, search_text = ?7
             WHERE book_id = ?8 AND mark_id = ?9",
        )?
        .execute(params![
            chapter,
            start.sentence as i64,
            start.offset as i64,
            end.sentence as i64,
            end.offset as i64,
            text,
            search_text,
            book_id,
            mark_id,
        ])?;
    }
    set_ready(tx)
}

pub(crate) fn delete_mark_row_in_tx(tx: &rusqlite::Transaction<'_>, book_id: &str, mark_id: &str) -> Result<()> {
    tx.prepare_cached("DELETE FROM mark_index WHERE book_id = ?1 AND mark_id = ?2")?
        .execute(params![book_id, mark_id])?;
    set_ready(tx)
}

pub(crate) fn delete_mark_rows_in_tx(tx: &rusqlite::Transaction<'_>, refs: &[MarkRef]) -> Result<()> {
    {
        let mut stmt = tx.prepare_cached("DELETE FROM mark_index WHERE book_id = ?1 AND mark_id = ?2")?;
        for r in refs {
            stmt.execute(params![r.book, r.id])?;
        }
    }
    set_ready(tx)
}

pub(crate) fn update_marks_style_in_tx(
    tx: &rusqlite::Transaction<'_>,
    refs: &[MarkRef],
    style: MarkStyle,
) -> Result<()> {
    let style_name = style.name();
    {
        let mut stmt = tx.prepare_cached("UPDATE mark_index SET style = ?1 WHERE book_id = ?2 AND mark_id = ?3")?;
        for r in refs {
            stmt.execute(params![style_name, r.book, r.id])?;
        }
    }
    set_ready(tx)
}

impl YuyueCore {
    pub(crate) fn resolve_mark_chapter_title(&self, book_id: &str, section: u32, start_sentence: u32) -> Option<String> {
        let record = lock(&self.store)
            .fields(&format!("book/{book_id}"))
            .ok()
            .is_some_and(|f| crate::tracking::is_record(&f));
        if record {
            return None;
        }
        let manifest = self.manifest(book_id).ok()?;
        let script = self.effective_script(book_id).ok().flatten();
        chapter_title_for(&manifest, section, start_sentence, script)
    }

    /// Ensures the local derived `mark_index` table matches the live CRDT registers.
    pub(crate) fn ensure_mark_index(&self) -> Result<()> {
        if self.read_store()?.mark_index_is_ready()? {
            return Ok(());
        }
        self.rebuild_mark_index()?;
        Ok(())
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Rebuilds the local derived global annotations index from live CRDT registers and book manifests.
    /// Returns the total number of indexed highlights.
    pub fn rebuild_mark_index(&self) -> Result<u32> {
        for attempt in 0..2 {
            let before_epoch = self.mark_index_epoch();
            let (book_entities, mark_entities) = {
                let store = self.read_store()?;
                (store.entities("book/")?, store.entities("mark/")?)
            };

            let mut live_books: HashMap<String, BTreeMap<String, Value>> = HashMap::new();
            let mut reflow_to_parent: HashMap<String, String> = HashMap::new();
            for (entity, fields) in book_entities {
                if !live(&fields) {
                    continue;
                }
                if let Some(id) = entity.strip_prefix("book/") {
                    reflow_to_parent.insert(crate::pdf_reflow::pdf_reflow_id(id), id.to_string());
                    live_books.insert(id.to_string(), fields);
                }
            }

            // (display_book_id, manifest_book_id) -> marks
            let mut marks_by_source: HashMap<(String, String), Vec<Mark>> = HashMap::new();
            for (entity, fields) in mark_entities {
                if !live(&fields) {
                    continue;
                }
                let Some((book_id, mark_id)) = entity.strip_prefix("mark/").and_then(|r| r.split_once('/')) else {
                    continue;
                };
                let display_book_id = if live_books.contains_key(book_id) {
                    book_id.to_string()
                } else if let Some(parent_id) = reflow_to_parent.get(book_id) {
                    parent_id.clone()
                } else {
                    continue;
                };
                if let Some(mark) = mark_from(mark_id, &fields) {
                    marks_by_source
                        .entry((display_book_id, book_id.to_string()))
                        .or_default()
                        .push(mark);
                }
            }

            let mut rows: Vec<MarkIndexRow> = Vec::new();
            for ((display_book_id, source_book_id), marks) in marks_by_source {
                let Some(book_fields) = live_books.get(&display_book_id) else { continue };
                let record = crate::tracking::is_record(book_fields);
                let display_manifest: Option<Arc<Manifest>> =
                    if record { None } else { self.manifest_for_shelf(&display_book_id).ok() };
                let source_manifest: Option<Arc<Manifest>> = if source_book_id == display_book_id {
                    display_manifest.clone()
                } else if record {
                    None
                } else {
                    self.manifest_for_shelf(&source_book_id).ok()
                };
                let script = if source_manifest.is_some() {
                    self.effective_script(&source_book_id).ok().flatten()
                } else {
                    None
                };
                let (book_title, book_authors) = resolve_book_meta(book_fields, display_manifest.as_deref());
                for mark in marks {
                    let chapter = source_manifest
                        .as_deref()
                        .and_then(|m| chapter_title_for(m, mark.section, mark.start.sentence, script));
                    rows.push(MarkIndexRow::new(&display_book_id, &book_title, &book_authors, chapter.as_deref(), &mark));
                }
            }

            let count = rows.len().min(u32::MAX as usize) as u32;
            let mut store = lock(&self.store);
            let after_epoch = store.mark_index_epoch();
            let tx = store.conn_mut().transaction()?;
            tx.execute("DELETE FROM mark_index", [])?;
            {
                let mut stmt = tx.prepare_cached(
                    "INSERT OR REPLACE INTO mark_index (
                        book_id, mark_id, book_title, book_authors_json, section, chapter_title,
                        start_sentence, start_offset, end_sentence, end_offset,
                        text, note, style, at, heard, search_text
                    ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16)",
                )?;
                for row in &rows {
                    stmt.execute(params![
                        row.book_id,
                        row.mark_id,
                        row.book_title,
                        row.book_authors_json,
                        row.section as i64,
                        row.chapter_title,
                        row.start_sentence as i64,
                        row.start_offset as i64,
                        row.end_sentence as i64,
                        row.end_offset as i64,
                        row.text,
                        row.note,
                        row.style,
                        row.at,
                        if row.heard { 1i64 } else { 0i64 },
                        row.search_text,
                    ])?;
                }
            }
            if before_epoch == after_epoch {
                set_ready(&tx)?;
                tx.commit()?;
                return Ok(count);
            }
            tx.execute(
                "INSERT OR REPLACE INTO meta (key, value) VALUES ('mark_index_state', 'dirty')",
                [],
            )?;
            tx.commit()?;
            if attempt == 1 {
                return Ok(count);
            }
        }
        Ok(0)
    }

    /// Queries the global annotations index with optional search, book/style/thought filtering,
    /// sort order, and pagination. Automatically rebuilds the index if needed.
    pub fn query_mark_index(&self, filter: MarkIndexFilter) -> Result<MarkIndexPage> {
        self.ensure_mark_index()?;
        let (where_sql, base_params) = build_where_clause(
            filter.book_id.as_deref(),
            filter.style,
            filter.note_filter.unwrap_or(MarkNoteFilter::All),
            filter.query.as_deref(),
        );

        let store = self.read_store()?;
        let conn = store.conn();

        let count_sql = format!(
            "SELECT COUNT(*), COUNT(DISTINCT book_id),
                    COALESCE(SUM(CASE WHEN note IS NOT NULL AND note != '' THEN 1 ELSE 0 END), 0)
             FROM mark_index{where_sql}"
        );
        let (total_count, book_count, thought_count): (i64, i64, i64) =
            conn.query_row(&count_sql, params_from_iter(base_params.iter()), |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })?;

        let order_sql = match filter.sort {
            MarkIndexSort::Recent => "ORDER BY at DESC, book_id ASC, section ASC, start_sentence ASC, start_offset ASC, mark_id ASC",
            MarkIndexSort::ReadingOrder => "ORDER BY book_id ASC, section ASC, start_sentence ASC, start_offset ASC, at ASC, mark_id ASC",
        };

        let mut query_params = base_params;
        let limit_sql = if filter.limit > 0 {
            query_params.push(SqlValue::Integer(filter.limit as i64));
            let lim_idx = query_params.len();
            query_params.push(SqlValue::Integer(filter.offset as i64));
            let off_idx = query_params.len();
            format!(" LIMIT ?{lim_idx} OFFSET ?{off_idx}")
        } else if filter.offset > 0 {
            query_params.push(SqlValue::Integer(filter.offset as i64));
            let off_idx = query_params.len();
            format!(" LIMIT -1 OFFSET ?{off_idx}")
        } else {
            String::new()
        };

        let select_sql = format!(
            "SELECT book_id, mark_id, book_title, book_authors_json, section, chapter_title,
                    start_sentence, start_offset, end_sentence, end_offset,
                    text, note, style, at, heard
             FROM mark_index{where_sql} {order_sql}{limit_sql}"
        );
        let mut stmt = conn.prepare(&select_sql)?;
        let rows = stmt.query_map(params_from_iter(query_params.iter()), |r| {
            let book_id: String = r.get(0)?;
            let mark_id: String = r.get(1)?;
            let book_title: String = r.get(2)?;
            let authors_json: String = r.get(3)?;
            let section: i64 = r.get(4)?;
            let chapter_raw: String = r.get(5)?;
            let start_sentence: i64 = r.get(6)?;
            let start_offset: i64 = r.get(7)?;
            let end_sentence: i64 = r.get(8)?;
            let end_offset: i64 = r.get(9)?;
            let text: String = r.get(10)?;
            let note: Option<String> = r.get(11)?;
            let style_raw: String = r.get(12)?;
            let at: i64 = r.get(13)?;
            let heard: i64 = r.get(14)?;

            let book_authors: Vec<String> = serde_json::from_str(&authors_json).unwrap_or_default();
            let chapter_title = if chapter_raw.is_empty() { None } else { Some(chapter_raw) };
            Ok(IndexedMark {
                book_id,
                book_title,
                book_authors,
                chapter_title,
                mark: Mark {
                    id: mark_id,
                    section: section.max(0) as u32,
                    start: TextPoint {
                        sentence: start_sentence.max(0) as u32,
                        offset: start_offset.max(0) as u32,
                    },
                    end: TextPoint {
                        sentence: end_sentence.max(0) as u32,
                        offset: end_offset.max(0) as u32,
                    },
                    text,
                    style: MarkStyle::from_name(&style_raw),
                    note,
                    at,
                    heard: heard != 0,
                },
            })
        })?;

        let mut items = Vec::new();
        for row in rows {
            items.push(row?);
        }

        let total_u64 = total_count.max(0) as u64;
        let has_more = filter.limit > 0 && (filter.offset as u64 + items.len() as u64) < total_u64;

        Ok(MarkIndexPage {
            items,
            total_count: total_u64.min(u32::MAX as u64) as u32,
            book_count: (book_count.max(0) as u64).min(u32::MAX as u64) as u32,
            thought_count: (thought_count.max(0) as u64).min(u32::MAX as u64) as u32,
            has_more,
        })
    }

    /// Returns per-book mark counts and latest highlight time for books matching the filter,
    /// ordered by most recent highlight first (for "按书" navigation).
    pub fn mark_index_books(
        &self,
        query: Option<String>,
        style: Option<MarkStyle>,
        note_filter: MarkNoteFilter,
    ) -> Result<Vec<MarkIndexBookSummary>> {
        self.ensure_mark_index()?;
        let (where_sql, params) = build_where_clause(None, style, note_filter, query.as_deref());

        let store = self.read_store()?;
        let conn = store.conn();
        let sql = format!(
            "SELECT book_id, book_title, book_authors_json,
                    COUNT(*),
                    COALESCE(SUM(CASE WHEN note IS NOT NULL AND note != '' THEN 1 ELSE 0 END), 0),
                    MAX(at)
             FROM mark_index{where_sql}
             GROUP BY book_id
             ORDER BY MAX(at) DESC, book_id ASC"
        );
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(params_from_iter(params.iter()), |r| {
            let book_id: String = r.get(0)?;
            let book_title: String = r.get(1)?;
            let authors_json: String = r.get(2)?;
            let total_marks: i64 = r.get(3)?;
            let thought_count: i64 = r.get(4)?;
            let latest_at: i64 = r.get(5)?;
            let book_authors: Vec<String> = serde_json::from_str(&authors_json).unwrap_or_default();
            Ok(MarkIndexBookSummary {
                book_id,
                book_title,
                book_authors,
                total_marks: (total_marks.max(0) as u64).min(u32::MAX as u64) as u32,
                thought_count: (thought_count.max(0) as u64).min(u32::MAX as u64) as u32,
                latest_at,
            })
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::rules::Script;

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-mark-index-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    fn filter_all(sort: MarkIndexSort) -> MarkIndexFilter {
        MarkIndexFilter {
            query: None,
            book_id: None,
            style: None,
            note_filter: None,
            sort,
            limit: 0,
            offset: 0,
        }
    }

    #[test]
    fn builds_and_updates_incrementally_across_mutations_and_books() {
        let dir = temp("lifecycle");
        let core = YuyueCore::open(dir.clone(), "Win".into(), "windows".into()).unwrap();
        let epub = core.import_book(fixture("pride-and-prejudice.epub")).unwrap();
        let txt = core.import_book(fixture("beiying.txt")).unwrap();
        let detail = core.book(epub.id.clone()).unwrap();
        let ch1_toc = detail.toc.iter().find(|e| e.title == "Chapter I").unwrap().clone();
        let ch2_toc = detail.toc.iter().find(|e| e.section > ch1_toc.section && !e.title.trim().is_empty()).unwrap().clone();
        let ch1 = ch1_toc.section;
        let ch2 = ch2_toc.section;
        let p = |s, o| TextPoint { sentence: s, offset: o };

        // First mark added before index has ever been built -> auto-backfills on first query.
        let m1 = core
            .add_mark(
                epub.id.clone(),
                ch1,
                p(1, 0),
                p(1, 20),
                "It is a truth universally acknowledged".into(),
                MarkStyle::Yellow,
                Some("Classic opening".into()),
            )
            .unwrap();
        let initial = core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert_eq!((initial.total_count, initial.book_count, initial.thought_count), (1, 1, 1));
        assert_eq!(initial.items[0].chapter_title.as_deref(), Some("Chapter I"));
        assert!(lock(&core.store).mark_index_is_ready().unwrap());

        // Subsequent writes update incrementally while keeping mark_index ready.
        std::thread::sleep(std::time::Duration::from_millis(2));
        let m2 = core
            .add_mark(
                epub.id.clone(),
                ch2,
                p(2, 0),
                p(2, 18),
                "Mr. Bennet was among the earliest".into(),
                MarkStyle::Underline,
                None,
            )
            .unwrap();
        assert!(lock(&core.store).mark_index_is_ready().unwrap());

        std::thread::sleep(std::time::Duration::from_millis(2));
        let m3 = core
            .add_mark(
                txt.id.clone(),
                0,
                p(5, 0),
                p(5, 8),
                "我买几个橘子去".into(),
                MarkStyle::Dotted,
                Some("月台背影 100%_经典".into()),
            )
            .unwrap();
        assert!(lock(&core.store).mark_index_is_ready().unwrap());

        // Style, note, and range edits stay synchronized incrementally.
        core.set_mark_style(epub.id.clone(), m2.id.clone(), MarkStyle::Wave).unwrap();
        core.set_mark_note(epub.id.clone(), m2.id.clone(), Some("Early visit".into())).unwrap();
        core.set_mark_range(
            txt.id.clone(),
            m3.id.clone(),
            p(5, 0),
            p(5, 10),
            "我买几个橘子去。你就在此地".into(),
        )
        .unwrap();
        assert!(lock(&core.store).mark_index_is_ready().unwrap());

        // Recent order: m3 -> m2 -> m1
        let recent = core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert_eq!((recent.total_count, recent.book_count, recent.thought_count), (3, 2, 3));
        assert_eq!(recent.items.iter().map(|x| x.mark.id.as_str()).collect::<Vec<_>>(), [m3.id.as_str(), m2.id.as_str(), m1.id.as_str()]);
        assert_eq!(recent.items[0].mark.text, "我买几个橘子去。你就在此地");
        assert_eq!(recent.items[1].mark.style, MarkStyle::Wave);
        assert_eq!(recent.items[1].mark.note.as_deref(), Some("Early visit"));
        assert_eq!(recent.items[1].chapter_title.as_deref(), Some(ch2_toc.title.as_str()));

        // Reading order within one book: ch1 (m1) before ch2 (m2)
        let by_book = core
            .query_mark_index(MarkIndexFilter {
                book_id: Some(epub.id.clone()),
                ..filter_all(MarkIndexSort::ReadingOrder)
            })
            .unwrap();
        assert_eq!(by_book.items.iter().map(|x| x.mark.id.as_str()).collect::<Vec<_>>(), [m1.id.as_str(), m2.id.as_str()]);

        // Multi-token search across book title + chapter + quote + thought + LIKE special chars.
        let hit_multi = core
            .query_mark_index(MarkIndexFilter {
                query: Some(format!("{} early", ch2_toc.title)),
                ..filter_all(MarkIndexSort::Recent)
            })
            .unwrap();
        assert_eq!(hit_multi.items.len(), 1);
        assert_eq!(hit_multi.items[0].mark.id, m2.id);

        let hit_like_escape = core
            .query_mark_index(MarkIndexFilter {
                query: Some("100%_经典".into()),
                ..filter_all(MarkIndexSort::Recent)
            })
            .unwrap();
        assert_eq!(hit_like_escape.items.len(), 1);
        assert_eq!(hit_like_escape.items[0].mark.id, m3.id);

        // Single-char CJK search works accurately.
        let hit_cjk = core
            .query_mark_index(MarkIndexFilter {
                query: Some("橘".into()),
                ..filter_all(MarkIndexSort::Recent)
            })
            .unwrap();
        assert_eq!(hit_cjk.items.len(), 1);
        assert_eq!(hit_cjk.items[0].book_id, txt.id);

        // Pagination
        let p0 = core
            .query_mark_index(MarkIndexFilter { limit: 2, offset: 0, ..filter_all(MarkIndexSort::Recent) })
            .unwrap();
        assert_eq!((p0.items.len(), p0.total_count, p0.has_more), (2, 3, true));
        let p1 = core
            .query_mark_index(MarkIndexFilter { limit: 2, offset: 2, ..filter_all(MarkIndexSort::Recent) })
            .unwrap();
        assert_eq!((p1.items.len(), p1.total_count, p1.has_more), (1, 3, false));

        // Book summary aggregation
        let books = core.mark_index_books(None, None, MarkNoteFilter::All).unwrap();
        assert_eq!(books.len(), 2);
        assert_eq!((books[0].book_id.as_str(), books[0].total_marks, books[0].thought_count), (txt.id.as_str(), 1, 1));
        assert_eq!((books[1].book_id.as_str(), books[1].total_marks, books[1].thought_count), (epub.id.as_str(), 2, 2));

        // Plain-highlight-only (WithoutNote) filter & batch set_marks_style / delete_marks / restore_marks
        core.set_mark_note(epub.id.clone(), m2.id.clone(), None).unwrap();
        let plain_only = core
            .query_mark_index(MarkIndexFilter {
                note_filter: Some(MarkNoteFilter::WithoutNote),
                ..filter_all(MarkIndexSort::Recent)
            })
            .unwrap();
        assert_eq!(plain_only.total_count, 1);
        assert_eq!(plain_only.items[0].mark.id, m2.id);
        assert_eq!(core.mark_index_books(None, None, MarkNoteFilter::WithoutNote).unwrap().len(), 1);

        let batch = vec![
            MarkRef { book: epub.id.clone(), id: m1.id.clone() },
            MarkRef { book: txt.id.clone(), id: m3.id.clone() },
            MarkRef { book: txt.id.clone(), id: m3.id.clone() }, // duplicate safely deduped
        ];
        assert_eq!(core.set_marks_style(batch.clone(), MarkStyle::Blue).unwrap(), 2);
        assert!(lock(&core.store).mark_index_is_ready().unwrap());
        assert_eq!(
            core.query_mark_index(MarkIndexFilter { style: Some(MarkStyle::Blue), ..filter_all(MarkIndexSort::Recent) })
                .unwrap()
                .total_count,
            2
        );
        assert_eq!(core.delete_marks(batch.clone()).unwrap(), 2);
        assert!(lock(&core.store).mark_index_is_ready().unwrap());
        assert_eq!(core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap().total_count, 1);
        assert_eq!(core.restore_marks(batch).unwrap(), 2);
        assert_eq!(core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap().total_count, 3);
        // Restore note on m2 for downstream checks
        core.set_mark_note(epub.id.clone(), m2.id.clone(), Some("Early visit".into())).unwrap();

        // Editing book metadata refreshes indexed book_title / authors automatically.
        core.edit_book_info(txt.id.clone(), "背影（精校版）".into(), vec!["朱自清".into()]).unwrap();
        let renamed = core
            .query_mark_index(MarkIndexFilter {
                query: Some("精校版 橘子".into()),
                ..filter_all(MarkIndexSort::Recent)
            })
            .unwrap();
        assert_eq!(renamed.items.len(), 1);
        assert_eq!(renamed.items[0].book_title, "背影（精校版）");
        assert_eq!(renamed.items[0].book_authors, vec!["朱自清".to_string()]);

        // Delete & restore mark
        core.delete_mark(epub.id.clone(), m2.id.clone()).unwrap();
        assert_eq!(core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap().total_count, 2);
        core.restore_mark(epub.id.clone(), m2.id.clone()).unwrap();
        assert_eq!(core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap().total_count, 3);

        // Delete & restore book hides and restores its marks in the global index
        core.delete_book(txt.id.clone()).unwrap();
        let after_del = core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert_eq!((after_del.total_count, after_del.book_count), (2, 1));
        core.restore_book(txt.id.clone()).unwrap();
        let after_restore = core.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert_eq!((after_restore.total_count, after_restore.book_count), (3, 2));

        // Explicit rebuild
        assert_eq!(core.rebuild_mark_index().unwrap(), 3);

        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn sync_import_and_markdown_headings_and_script_conversion_refresh_index() {
        let (da, db) = (temp("sync-a"), temp("sync-b"));
        let a = YuyueCore::open(da.clone(), "Mac".into(), "macos".into()).unwrap();
        let b = YuyueCore::open(db.clone(), "Win".into(), "windows".into()).unwrap();

        let md_path = std::env::temp_dir().join(format!("yuyue-md-idx-{}.md", std::process::id()));
        std::fs::write(
            &md_path,
            "# 第一章 起点\n\n这是第一章的一句摘录。\n\n# 第二章 远方\n\n这是第二章关于星空的话。\n",
        )
        .unwrap();
        let md = a.import_book(md_path.to_string_lossy().into_owned()).unwrap();
        let detail = a.book(md.id.clone()).unwrap();
        let sec2_toc = detail.toc.iter().find(|t| t.title.contains("第二章")).unwrap().clone();
        let s2 = sec2_toc.sentence.unwrap();
        let p = |s, o| TextPoint { sentence: s, offset: o };

        a.add_mark(md.id.clone(), 0, p(s2 + 1, 0), p(s2 + 1, 6), "关于星空的话".into(), MarkStyle::Blue, Some("好句子".into()))
            .unwrap();

        let res_a = a.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert_eq!(res_a.items.len(), 1);
        assert_eq!(res_a.items[0].chapter_title.as_deref(), Some(sec2_toc.title.as_str()));

        // Switching the book's script to Traditional updates indexed chapter titles.
        a.set_book_script(md.id.clone(), Some(Script::Traditional)).unwrap();
        let res_trad = a.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap();
        assert!(res_trad.items[0].chapter_title.as_deref().is_some_and(|t| t.contains("遠方")));

        // Warm device B's empty index, then sync changes from A (without copying the book file to B).
        assert_eq!(b.query_mark_index(filter_all(MarkIndexSort::Recent)).unwrap().total_count, 0);
        let changes = a.export_changes(b.sync_version().unwrap()).unwrap();
        assert!(b.import_changes(changes).unwrap() > 0);
        let res_b = b.query_mark_index(MarkIndexFilter {
            query: Some("星空".into()),
            style: Some(MarkStyle::Blue),
            note_filter: Some(MarkNoteFilter::WithNote),
            ..filter_all(MarkIndexSort::Recent)
        })
        .unwrap();
        assert_eq!(res_b.items.len(), 1);
        assert_eq!(res_b.items[0].mark.note.as_deref(), Some("好句子"));
        assert!(!res_b.items[0].book_title.is_empty());

        drop(a);
        drop(b);
        let _ = std::fs::remove_file(&md_path);
        let _ = std::fs::remove_dir_all(&da);
        let _ = std::fs::remove_dir_all(&db);
    }
}
