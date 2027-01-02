//! PDF text reflow backed by `pdf_oxide`.
//!
//! Architecture:
//! - The shelf keeps only the original `Format::Pdf` book (`pdf_id`).
//! - On first toggle to Reflow mode, core extracts page-by-page Markdown + images + PDF outline
//!   via `pdf_oxide`, stitches cross-page broken paragraphs, and builds a derived hidden
//!   `Format::Markdown` book under `<books_dir>/<reflow_id>/` (with `reflow_meta.json` holding
//!   the parent pointer and exact bidirectional `page <-> (section, sentence)` anchors).
//! - Because `book/<reflow_id>` is never written into the synced CRDT `Store`, older clients
//!   never see a phantom book on the shelf, while reflow progress and highlights remain isolated
//!   from original PDF page coordinates and fold cleanly under the parent PDF in Notes/stats.

use std::fs;
use std::path::{Path, PathBuf};

use pdf_oxide::converters::{ConversionOptions, TableMode};
use pdf_oxide::extractors::auto::DocumentSummary;
use pdf_oxide::{Destination, OutlineItem, PdfDocument};
use serde::{Deserialize, Serialize};

use crate::api::{Position, YuyueCore, lock};
use crate::book::{self, Format};
use crate::error::{CoreError, Result};
use crate::markdown::{PdfOutlineSeed, PdfPageInput, build_pdf_reflow};
use crate::text;

/// Stored inside `<books_dir>/<reflow_id>/reflow_meta.json`.
pub(crate) const META_FILE: &str = "reflow_meta.json";

/// Bump whenever reflow extraction / stitching changes so cached reflow layers rebuild cleanly.
const REFLOW_META_VERSION: u32 = 1;

/// Minimum non-whitespace prose characters across the PDF to treat it as text-bearing rather than
/// a pure scan (excluding Markdown image placeholders).
const MIN_PROSE_CHARS: usize = 30;

/// Outcome state of preparing a PDF's reflowable text layer.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum PdfReflowState {
    /// Reflowable text layer is built (or loaded from cache) and ready to open.
    Ready,
    /// PDF contains no extractable text layer (image scan or blank pages).
    ScannedOnly,
}

/// Summary returned by [`YuyueCore::prepare_pdf_reflow`].
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct PdfReflowResult {
    pub state: PdfReflowState,
    /// Derived reflow book ID when `state == Ready`, empty otherwise.
    pub reflow_book_id: String,
    pub total_pages: u32,
    pub text_pages: u32,
    pub scanned_pages: u32,
    pub image_count: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub(crate) struct PageAnchor {
    pub page: u32,
    pub section: u32,
    pub sentence: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
pub(crate) struct ReflowMeta {
    pub version: u32,
    pub format_version: u32,
    pub parent_pdf: String,
    pub total_pages: u32,
    pub text_pages: u32,
    pub scanned_pages: u32,
    pub image_count: u32,
    pub page_anchors: Vec<PageAnchor>,
}

/// Deterministic 32-hex-digit derived book ID for a PDF's reflowable text layer.
pub(crate) fn pdf_reflow_id(pdf_book_id: &str) -> String {
    let mut h = blake3::Hasher::new();
    h.update(b"yuyue:pdf-reflow:v1:");
    h.update(pdf_book_id.as_bytes());
    h.finalize().to_hex()[..32].to_string()
}

pub(crate) fn is_reflow_dir(dir: &Path) -> bool {
    dir.join(META_FILE).is_file()
}

pub(crate) fn load_meta(dir: &Path) -> Option<ReflowMeta> {
    let raw = fs::read_to_string(dir.join(META_FILE)).ok()?;
    serde_json::from_str(&raw).ok()
}

impl ReflowMeta {
    pub(crate) fn position_for_page(&self, page: u32) -> Position {
        if self.page_anchors.is_empty() {
            return Position { section: 0, sentence: 0 };
        }
        match self.page_anchors.binary_search_by_key(&page, |a| a.page) {
            Ok(i) => Position {
                section: self.page_anchors[i].section,
                sentence: self.page_anchors[i].sentence,
            },
            Err(ins) => {
                // Prefer the first anchor at or after `page`; if past the last text page, use the last anchor.
                let idx = if ins < self.page_anchors.len() { ins } else { self.page_anchors.len() - 1 };
                Position {
                    section: self.page_anchors[idx].section,
                    sentence: self.page_anchors[idx].sentence,
                }
            }
        }
    }

    pub(crate) fn page_for_position(&self, section: u32, sentence: u32) -> u32 {
        if self.page_anchors.is_empty() {
            return 0;
        }
        // Find the last anchor with `(a.section, a.sentence) <= (section, sentence)`.
        let mut best: Option<u32> = None;
        for a in &self.page_anchors {
            if (a.section, a.sentence) <= (section, sentence) {
                best = Some(a.page);
            } else {
                break;
            }
        }
        best.unwrap_or(self.page_anchors[0].page)
    }
}

impl YuyueCore {
    pub(crate) fn pdf_reflow_parent_internal(&self, book_id: &str) -> Option<String> {
        let dir = self.book_dir(book_id).ok()?;
        load_meta(&dir).map(|m| m.parent_pdf)
    }

    pub(crate) fn pdf_reflow_meta_for_reflow(&self, reflow_book_id: &str) -> Option<ReflowMeta> {
        let dir = self.book_dir(reflow_book_id).ok()?;
        load_meta(&dir)
    }

    pub(crate) fn has_pdf_reflow_dir(&self, pdf_book_id: &str) -> bool {
        let reflow_id = pdf_reflow_id(pdf_book_id);
        self.book_dir(&reflow_id).ok().is_some_and(|d| d.join(META_FILE).is_file())
    }

    pub(crate) fn cleanup_reflow_dir(&self, pdf_book_id: &str) {
        let reflow_id = pdf_reflow_id(pdf_book_id);
        lock(&self.manifests).remove(&reflow_id);
        lock(&self.descriptions_cache).remove(&reflow_id);
        self.invalidate_section_html_cache(&reflow_id);
        crate::companion::coverage::invalidate_book_on_delete_internal(self, &reflow_id);
        if let Ok(dir) = self.book_dir(&reflow_id)
            && dir.is_dir()
        {
            let _ = fs::remove_dir_all(&dir);
        }
    }
}

#[uniffi::export]
impl YuyueCore {
    /// Builds (or returns the cached) reflowable text layer for a `Format::Pdf` book using
    /// `pdf_oxide`. `source_path` may override the PDF path on platforms whose linked PDFs are
    /// materialized externally (e.g. Android SAF); desktop and iOS pass `None`.
    pub fn prepare_pdf_reflow(
        &self,
        pdf_book_id: String,
        source_path: Option<String>,
    ) -> Result<PdfReflowResult> {
        let pdf_dir = self.book_dir(&pdf_book_id)?;
        let pdf_manifest = self.manifest(&pdf_book_id)?;
        if pdf_manifest.format != Format::Pdf {
            return Err(CoreError::bad_book("not a PDF"));
        }

        let reflow_id = pdf_reflow_id(&pdf_book_id);
        let reflow_dir = self.book_dir(&reflow_id)?;
        if let Some(meta) = load_meta(&reflow_dir)
            && meta.version == REFLOW_META_VERSION
            && meta.format_version == book::FORMAT_VERSION
            && meta.parent_pdf == pdf_book_id
            && reflow_dir.join("book.json").is_file()
            && reflow_dir.join(crate::sections::PACK_FILE).is_file()
        {
            return Ok(PdfReflowResult {
                state: PdfReflowState::Ready,
                reflow_book_id: reflow_id,
                total_pages: meta.total_pages,
                text_pages: meta.text_pages,
                scanned_pages: meta.scanned_pages,
                image_count: meta.image_count,
            });
        }

        let pdf_path = match source_path.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(p) => PathBuf::from(p),
            None => book::source_path(&pdf_dir, Format::Pdf)?,
        };
        if !pdf_path.is_file() {
            return Err(CoreError::not_found(crate::i18n::tr(
                "原 PDF 文件不存在或已被移动，请重新导入此书",
                "The original PDF file is missing or was moved. Import this book again.",
            )));
        }

        let doc = open_pdf(&pdf_path)?;
        let total_pages = doc.page_count().map_err(map_pdf_error)? as u32;
        if total_pages == 0 {
            return Err(CoreError::Empty);
        }

        let classification = doc.classify_document().ok();
        let scanned_pages = classification
            .as_ref()
            .map(|c| c.pages_needing_ocr.len().min(total_pages as usize) as u32)
            .unwrap_or(0);
        let text_pages = total_pages.saturating_sub(scanned_pages);
        let mostly_scanned = classification
            .as_ref()
            .is_some_and(|c| matches!(c.summary, DocumentSummary::MostlyScanned | DocumentSummary::Empty));

        // Stage extracted images into a unique temporary directory next to the target book folder.
        let staging_nonce = format!("{:016x}", crate::sections::unique_nonce());
        let staging_imgs = self.books_dir.join(format!(".pdf-imgs-{reflow_id}-{staging_nonce}"));
        fs::create_dir_all(&staging_imgs)?;
        let _staging_guard = TempDirGuard(staging_imgs.clone());

        let mut opts = ConversionOptions::default();
        opts.detect_headings = true;
        opts.extract_tables = true;
        opts.table_mode = TableMode::RuledOnly;
        opts.include_images = true;
        opts.embed_images = false;
        opts.image_output_dir = Some(staging_imgs.to_string_lossy().into_owned());
        opts.strip_running_headers_footers = true;
        opts.expand_ligatures = true;

        let threads = std::thread::available_parallelism()
            .map(|n| n.get())
            .unwrap_or(2)
            .clamp(1, 4);
        let raw_pages = doc
            .to_markdown_pages(0..total_pages as usize, &opts, threads)
            .map_err(map_pdf_error)?;

        let mut cleaned_pages: Vec<(u32, String)> = Vec::with_capacity(raw_pages.len());
        let mut prose_chars = 0usize;
        for (idx, raw) in raw_pages.into_iter().enumerate() {
            let cleaned = clean_page_markdown(&raw, &staging_imgs);
            prose_chars += count_prose_chars(&cleaned);
            cleaned_pages.push((idx as u32, cleaned));
        }

        if prose_chars < MIN_PROSE_CHARS && (mostly_scanned || prose_chars == 0) {
            return Ok(PdfReflowResult {
                state: PdfReflowState::ScannedOnly,
                reflow_book_id: String::new(),
                total_pages,
                text_pages,
                scanned_pages: scanned_pages.max(total_pages.saturating_sub(if prose_chars == 0 { 0 } else { text_pages })),
                image_count: 0,
            });
        }

        let stitched = stitch_pages(cleaned_pages);
        let outline = doc
            .get_outline()
            .ok()
            .flatten()
            .map(|items| flatten_outline(&items, total_pages))
            .unwrap_or_default();

        // Inherit title, authors, and cover from the parent PDF (respecting user edits in Store).
        let parent_summary = self.summary(&pdf_book_id).ok();
        let title = parent_summary
            .as_ref()
            .map(|s| s.title.clone())
            .filter(|t| !t.trim().is_empty())
            .unwrap_or_else(|| pdf_manifest.title.clone());
        let authors = parent_summary
            .as_ref()
            .map(|s| s.authors.clone())
            .filter(|a| !a.is_empty())
            .unwrap_or_else(|| pdf_manifest.authors.clone());
        let parent_cover = pdf_manifest
            .cover
            .as_deref()
            .filter(|c| book::safe_cover_path(c))
            .map(|c| (c.to_string(), pdf_dir.join(c)))
            .filter(|(_, p)| p.is_file());

        let mut built_meta: Option<ReflowMeta> = None;
        book::build_into(&self.books_dir, &reflow_id, |tmp| {
            let copied_cover = if let Some((name, src)) = &parent_cover {
                fs::copy(src, tmp.join(name))?;
                Some(name.clone())
            } else {
                None
            };
            let built = build_pdf_reflow(
                tmp,
                &reflow_id,
                &stitched,
                &title,
                authors.clone(),
                copied_cover,
                &outline,
                Some(&staging_imgs),
            )?;
            let anchors: Vec<PageAnchor> = built
                .page_anchors
                .into_iter()
                .map(|(page, section, sentence)| PageAnchor { page, section, sentence })
                .collect();
            let meta = ReflowMeta {
                version: REFLOW_META_VERSION,
                format_version: book::FORMAT_VERSION,
                parent_pdf: pdf_book_id.clone(),
                total_pages,
                text_pages,
                scanned_pages,
                image_count: built.image_count,
                page_anchors: anchors,
            };
            fs::write(tmp.join(META_FILE), serde_json::to_string_pretty(&meta)?)?;
            built_meta = Some(meta);
            Ok(built.manifest)
        })?;

        lock(&self.manifests).remove(&reflow_id);
        self.invalidate_section_html_cache(&reflow_id);

        let meta = built_meta.ok_or_else(|| CoreError::BadBook { detail: "missing reflow meta".into() })?;
        Ok(PdfReflowResult {
            state: PdfReflowState::Ready,
            reflow_book_id: reflow_id,
            total_pages: meta.total_pages,
            text_pages: meta.text_pages,
            scanned_pages: meta.scanned_pages,
            image_count: meta.image_count,
        })
    }

    /// Maps a 0-based PDF page index to the corresponding `(section, sentence)` in its reflow book.
    pub fn pdf_reflow_position_for_page(&self, pdf_book_id: String, page: u32) -> Result<Position> {
        let reflow_id = pdf_reflow_id(&pdf_book_id);
        let dir = self.book_dir(&reflow_id)?;
        let meta = load_meta(&dir).ok_or_else(|| CoreError::not_found("pdf reflow"))?;
        Ok(meta.position_for_page(page))
    }

    /// Maps a reflow `(section, sentence)` back to the corresponding 0-based PDF page index.
    pub fn pdf_page_for_reflow_position(&self, pdf_book_id: String, section: u32, sentence: u32) -> Result<u32> {
        let reflow_id = pdf_reflow_id(&pdf_book_id);
        let dir = self.book_dir(&reflow_id)?;
        let meta = load_meta(&dir).ok_or_else(|| CoreError::not_found("pdf reflow"))?;
        Ok(meta.page_for_position(section, sentence))
    }

    /// Returns the parent PDF book ID if `book_id` is a derived PDF reflow book, otherwise `None`.
    pub fn pdf_reflow_parent(&self, book_id: String) -> Option<String> {
        self.pdf_reflow_parent_internal(&book_id)
    }
}

struct TempDirGuard(PathBuf);

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn open_pdf(path: &Path) -> Result<PdfDocument> {
    let doc = PdfDocument::open(path).map_err(map_pdf_error)?;
    if doc.is_encrypted() && !doc.is_authenticated() {
        let unlocked = doc.authenticate(b"").unwrap_or(false);
        if !unlocked {
            return Err(CoreError::PasswordProtected);
        }
    }
    Ok(doc)
}

fn map_pdf_error(err: pdf_oxide::Error) -> CoreError {
    match err {
        pdf_oxide::Error::EncryptedPdf => CoreError::PasswordProtected,
        pdf_oxide::Error::Io(e) => CoreError::Io { detail: e.to_string() },
        other => CoreError::BadBook { detail: other.to_string() },
    }
}

fn flatten_outline(items: &[OutlineItem], total_pages: u32) -> Vec<PdfOutlineSeed> {
    fn walk(items: &[OutlineItem], depth: u16, total_pages: u32, out: &mut Vec<PdfOutlineSeed>) {
        for item in items {
            if out.len() >= 2000 {
                return;
            }
            let title: String = item.title.split_whitespace().collect::<Vec<_>>().join(" ");
            if !title.is_empty()
                && let Some(Destination::PageIndex(p)) = &item.dest
                && (*p as u32) < total_pages
            {
                out.push(PdfOutlineSeed {
                    title,
                    depth: depth.min(3),
                    page: *p as u32,
                });
            }
            if depth < 3 && !item.children.is_empty() {
                walk(&item.children, depth + 1, total_pages, out);
            }
        }
    }
    let mut out = Vec::new();
    walk(items, 0, total_pages, &mut out);
    out
}

/// Cleans a single page's Markdown from `pdf_oxide`:
/// 1. Rewrites absolute extracted image links under `image_dir` into bare filenames so
///    `markdown::ImageStore` ingests them into `r/`.
/// 2. Drops standalone page-number lines at the very top or bottom of a page.
/// 3. Removes spurious spaces around full-width CJK punctuation (outside code/tables).
fn clean_page_markdown(raw: &str, image_dir: &Path) -> String {
    let dir_str = image_dir.to_string_lossy();
    let dir_prefix_slash = format!("{}/", dir_str.trim_end_matches(['/', '\\']));
    let dir_prefix_backslash = format!("{}\\", dir_str.trim_end_matches(['/', '\\']));

    let mut lines: Vec<String> = Vec::new();
    let mut in_code = false;
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("```") {
            in_code = !in_code;
            lines.push(line.to_string());
            continue;
        }
        if in_code {
            lines.push(line.to_string());
            continue;
        }
        // Rewrite absolute image directory paths emitted by pdf_oxide into relative image filenames.
        let mut s = if line.contains(&dir_prefix_slash) {
            line.replace(&dir_prefix_slash, "")
        } else if line.contains(&dir_prefix_backslash) {
            line.replace(&dir_prefix_backslash, "")
        } else {
            line.to_string()
        };
        // Clean spurious spaces around CJK full-width punctuation on normal prose lines.
        if !trimmed.starts_with('|') && !trimmed.starts_with("![") {
            s = tidy_cjk_punct_spaces(&s);
        }
        lines.push(s);
    }

    // Trim leading/trailing blank lines and isolated page-number headers/footers.
    while lines.first().is_some_and(|l| l.trim().is_empty()) {
        lines.remove(0);
    }
    while lines.last().is_some_and(|l| l.trim().is_empty()) {
        lines.pop();
    }
    if lines.len() > 1 && lines.first().is_some_and(|l| is_standalone_page_number(l)) {
        lines.remove(0);
    }
    if lines.len() > 1 && lines.last().is_some_and(|l| is_standalone_page_number(l)) {
        lines.pop();
    }

    lines.join("\n").trim().to_string()
}

fn is_standalone_page_number(line: &str) -> bool {
    let t = line.trim();
    if t.is_empty() || t.len() > 24 {
        return false;
    }
    let stripped = t.trim_matches(|c: char| matches!(c, '-' | '—' | '–' | '·' | '•' | '[' | ']' | '(' | ')' | ' '));
    if !stripped.is_empty() && stripped.len() <= 5 && stripped.chars().all(|c| c.is_ascii_digit()) {
        return true;
    }
    if let Some(rest) = t.strip_prefix('第').and_then(|s| s.strip_suffix('页').or_else(|| s.strip_suffix('頁'))) {
        let num = rest.trim();
        if !num.is_empty() && num.len() <= 5 && num.chars().all(|c| c.is_ascii_digit()) {
            return true;
        }
    }
    if let Some(rest) = t.strip_prefix("Page ").or_else(|| t.strip_prefix("page ")) {
        let num = rest.trim();
        if !num.is_empty() && num.len() <= 5 && num.chars().all(|c| c.is_ascii_digit()) {
            return true;
        }
    }
    false
}

/// Removes stray ASCII spaces immediately adjacent to CJK full-width quotation marks and sentence
/// punctuation (e.g. `宇宙的 “ 四大 ” 。` -> `宇宙的“四大”。`).
fn tidy_cjk_punct_spaces(line: &str) -> String {
    let chars: Vec<char> = line.chars().collect();
    if chars.len() < 3 {
        return line.to_string();
    }
    let mut out = String::with_capacity(line.len());
    for (i, &c) in chars.iter().enumerate() {
        if c == ' ' && i > 0 && i + 1 < chars.len() {
            let prev = chars[i - 1];
            let next = chars[i + 1];
            let drop = (is_cjk_char(prev) && is_cjk_open_or_close_punct(next))
                || (is_cjk_open_or_close_punct(prev) && is_cjk_char(next))
                || (is_cjk_open_or_close_punct(prev) && is_cjk_open_or_close_punct(next));
            if drop {
                continue;
            }
        }
        out.push(c);
    }
    out
}

fn is_cjk_char(c: char) -> bool {
    text::is_cjk(c)
}

fn is_cjk_open_or_close_punct(c: char) -> bool {
    matches!(
        c,
        '“' | '”' | '‘' | '’' | '「' | '」' | '『' | '』' | '《' | '》' | '〈' | '〉'
            | '（' | '）' | '【' | '】' | '。' | '，' | '、' | '；' | '：' | '！' | '？'
    )
}

fn count_prose_chars(md: &str) -> usize {
    let mut count = 0usize;
    for line in md.lines() {
        let t = line.trim();
        if t.is_empty() || t.starts_with("![") || t == "---" {
            continue;
        }
        count += t.chars().filter(|c| !c.is_whitespace() && !matches!(c, '#' | '*' | '|' | '-')).count();
    }
    count
}

/// Stitches cross-page broken paragraphs across consecutive PDF pages while keeping every page's
/// remaining blocks tagged with their exact 0-based PDF page index.
fn stitch_pages(pages: Vec<(u32, String)>) -> Vec<PdfPageInput> {
    let mut out: Vec<(u32, Vec<String>)> = Vec::with_capacity(pages.len());
    for (page, md) in pages {
        let mut blocks = split_md_blocks(&md);
        if blocks.is_empty() {
            continue;
        }
        if let Some((_, prev_blocks)) = out.last_mut()
            && let (Some(prev_last), Some(cur_first)) = (prev_blocks.last_mut(), blocks.first())
            && should_merge_across_page(prev_last, cur_first)
        {
            let merged = join_paragraph_text(prev_last, cur_first);
            *prev_last = merged;
            blocks.remove(0);
        }
        if !blocks.is_empty() {
            out.push((page, blocks));
        }
    }
    out.into_iter()
        .map(|(page, blocks)| PdfPageInput {
            page,
            markdown: blocks.join("\n\n"),
        })
        .collect()
}

fn split_md_blocks(md: &str) -> Vec<String> {
    let mut blocks: Vec<String> = Vec::new();
    let mut cur: Vec<&str> = Vec::new();
    let mut in_code = false;
    for line in md.lines() {
        let t = line.trim();
        if t.starts_with("```") {
            in_code = !in_code;
            cur.push(line);
            continue;
        }
        if !in_code && t.is_empty() {
            if !cur.is_empty() {
                let joined = cur.join("\n").trim().to_string();
                if !joined.is_empty() {
                    blocks.push(joined);
                }
                cur.clear();
            }
        } else {
            cur.push(line);
        }
    }
    if !cur.is_empty() {
        let joined = cur.join("\n").trim().to_string();
        if !joined.is_empty() {
            blocks.push(joined);
        }
    }
    blocks
}

fn is_plain_prose_block(block: &str) -> bool {
    let t = block.trim();
    if t.is_empty() {
        return false;
    }
    if t.starts_with('#')
        || t.starts_with("![")
        || t.starts_with('>')
        || t.starts_with('|')
        || t.starts_with("```")
        || t == "---"
        || t == "***"
        || t.starts_with("- ")
        || t.starts_with("* ")
        || t.starts_with("+ ")
        || t.starts_with("【")
        || t.starts_with("**【")
    {
        return false;
    }
    // Reject ordered list items like "1. foo".
    let bytes = t.as_bytes();
    let digits = bytes.iter().take_while(|b| b.is_ascii_digit()).count();
    if digits > 0 && digits <= 4 && bytes.get(digits) == Some(&b'.') && bytes.get(digits + 1) == Some(&b' ') {
        return false;
    }
    true
}

fn should_merge_across_page(prev: &str, next: &str) -> bool {
    if !is_plain_prose_block(prev) || !is_plain_prose_block(next) {
        return false;
    }
    let prev_t = prev.trim_end();
    let next_t = next.trim_start();
    // Do not merge short standalone lines (like author/subtitle) into next page.
    if prev_t.chars().count() < 12 {
        return false;
    }
    let Some(last_ch) = prev_t.chars().last() else { return false };
    // Terminal sentence punctuation means the previous paragraph finished cleanly on its page.
    if matches!(
        last_ch,
        '。' | '！' | '？' | '…' | '”' | '」' | '』' | '）' | '：' | '；' | '.' | '!' | '?' | '"' | '\'' | ':' | ';'
    ) {
        return false;
    }
    // Don't merge if next starts with an explicit chapter heading cue.
    if next_t.starts_with("第") && next_t.chars().take(10).any(|c| matches!(c, '章' | '节' | '篇' | '回' | '卷')) {
        return false;
    }
    if next_t.starts_with("Chapter ") || next_t.starts_with("CHAPTER ") {
        return false;
    }
    true
}

fn join_paragraph_text(prev: &str, next: &str) -> String {
    let prev_t = prev.trim_end();
    let next_t = next.trim_start();
    // Join English soft-hyphenated word splits (`algo-` + `rithm` -> `algorithm`).
    if let Some(stem) = prev_t.strip_suffix('-')
        && stem.chars().last().is_some_and(|c| c.is_ascii_alphabetic())
        && next_t.chars().next().is_some_and(|c| c.is_ascii_lowercase())
    {
        return format!("{stem}{next_t}");
    }
    let prev_last = prev_t.chars().last();
    let next_first = next_t.chars().next();
    let cjk_boundary = prev_last.is_some_and(|c| is_cjk_char(c) || is_cjk_open_or_close_punct(c))
        || next_first.is_some_and(|c| is_cjk_char(c) || is_cjk_open_or_close_punct(c));
    if cjk_boundary {
        format!("{prev_t}{next_t}")
    } else {
        format!("{prev_t} {next_t}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::PdfInfo;

    fn fixture(name: &str) -> String {
        format!("{}/../../fixtures/books/{name}", env!("CARGO_MANIFEST_DIR"))
    }

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-pdf-reflow-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    #[test]
    fn stitches_cross_page_cjk_and_latin_paragraphs() {
        let stitched = stitch_pages(vec![
            (0, "唐太宗李世民的这番话一直流传至今，后世很多史家都认为唐太宗李".into()),
            (1, "世民也说：“以铜为镜，可以正衣冠。”\n\n下一段正文从这里开始。".into()),
        ]);
        assert_eq!(stitched.len(), 2);
        assert!(stitched[0].markdown.contains("唐太宗李世民也说"));
        assert_eq!(stitched[1].page, 1);
        assert_eq!(stitched[1].markdown, "下一段正文从这里开始。");

        let en = stitch_pages(vec![
            (0, "This long English paragraph ends with a soft hy-".into()),
            (1, "phenation break across the page boundary.".into()),
        ]);
        assert_eq!(en.len(), 1);
        assert_eq!(en[0].markdown, "This long English paragraph ends with a soft hyphenation break across the page boundary.");
    }

    #[test]
    fn tidies_cjk_punct_spaces_and_page_numbers() {
        let cleaned = clean_page_markdown("12\n\n称之为宇宙的 “ 四大 ” 。\n\n第 12 页", Path::new("/tmp/x"));
        assert_eq!(cleaned, "称之为宇宙的“四大”。");
    }

    #[test]
    fn prepares_real_chinese_pdfs_and_maps_progress_and_marks() {
        let dir = temp("real-chinese");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();

        let pdf = core.import_book(fixture("sample.pdf")).unwrap();
        let _ = core.set_pdf_info(
            pdf.id.clone(),
            PdfInfo {
                pages: 5,
                title: Some("背影".into()),
                authors: vec!["朱自清".into()],
                characters: 1500,
                cover: None,
            },
        );

        let result = core.prepare_pdf_reflow(pdf.id.clone(), None).unwrap();
        assert_eq!(result.state, PdfReflowState::Ready);
        assert_eq!(result.total_pages, 5);
        assert_eq!(result.text_pages, 5);
        assert_eq!(core.pdf_reflow_parent(result.reflow_book_id.clone()), Some(pdf.id.clone()));

        // Shelf must show ONLY the parent PDF, never the derived reflow book.
        let shelf = core.books().unwrap();
        assert_eq!(shelf.len(), 1);
        assert_eq!(shelf[0].id, pdf.id);

        // Reflow book opens cleanly with full reflowable sections and sentences.
        let detail = core.book(result.reflow_book_id.clone()).unwrap();
        assert_eq!(detail.summary.title, "背影");
        assert!(!detail.sections.is_empty());
        assert!(detail.sections.iter().map(|s| s.sentences).sum::<u32>() > 15);

        // Bidirectional page <-> reflow position mapping round-trips monotonically.
        let pos3 = core.pdf_reflow_position_for_page(pdf.id.clone(), 3).unwrap();
        let back3 = core.pdf_page_for_reflow_position(pdf.id.clone(), pos3.section, pos3.sentence).unwrap();
        assert!((2..=4).contains(&back3), "expected page near 3, got {back3}");

        // Saving reflow progress mirrors page progress onto the parent PDF without creating a phantom book.
        core.save_progress(result.reflow_book_id.clone(), pos3).unwrap();
        let parent_prog = core.progress(pdf.id.clone()).unwrap().expect("parent progress updated");
        assert_eq!(parent_prog.position.section, 0);
        assert_eq!(parent_prog.position.sentence, back3);
        assert_eq!(core.books().unwrap().len(), 1);

        // Reflow marks stay isolated from original PDF marks, yet fold under parent PDF in mark_index & counts.
        let _ = core.rebuild_mark_index().unwrap();
        let orig_mark = core
            .add_mark(
                pdf.id.clone(),
                0,
                crate::notes::TextPoint { sentence: 3, offset: 0 },
                crate::notes::TextPoint { sentence: 3, offset: 6 },
                "原版划线".into(),
                crate::notes::MarkStyle::Yellow,
                None,
            )
            .unwrap();
        let reflow_mark = core
            .add_mark(
                result.reflow_book_id.clone(),
                pos3.section,
                crate::notes::TextPoint { sentence: pos3.sentence, offset: 0 },
                crate::notes::TextPoint { sentence: pos3.sentence, offset: 6 },
                "重排划线".into(),
                crate::notes::MarkStyle::Blue,
                Some("重排想法".into()),
            )
            .unwrap();
        assert_eq!(core.marks(pdf.id.clone()).unwrap().len(), 1);
        assert_eq!(core.marks(result.reflow_book_id.clone()).unwrap().len(), 1);
        let indexed = core
            .query_mark_index(crate::mark_index::MarkIndexFilter {
                query: None,
                book_id: Some(pdf.id.clone()),
                style: None,
                note_filter: None,
                sort: crate::mark_index::MarkIndexSort::ReadingOrder,
                limit: 0,
                offset: 0,
            })
            .unwrap();
        assert_eq!(indexed.items.len(), 2);
        assert_eq!(core.mark_counts().unwrap().get(&pdf.id).copied(), Some(2));

        // Mutating a reflow mark via parent PDF ID (as Global Notes view does) resolves cleanly.
        core.set_mark_note(pdf.id.clone(), reflow_mark.id.clone(), Some("更新想法".into())).unwrap();
        assert_eq!(core.marks(result.reflow_book_id.clone()).unwrap()[0].note.as_deref(), Some("更新想法"));
        core.delete_mark(pdf.id.clone(), reflow_mark.id.clone()).unwrap();
        assert!(core.marks(result.reflow_book_id.clone()).unwrap().is_empty());
        assert_eq!(core.marks(pdf.id.clone()).unwrap().len(), 1);
        assert_eq!(core.marks(pdf.id.clone()).unwrap()[0].id, orig_mark.id);

        // Reading time in reflow mode attributes to parent PDF in annual heatmap (`day_times`).
        core.add_time(result.reflow_book_id.clone(), 0, 120, 0, "2026-12-31".into()).unwrap();
        let days = core.day_times("2026-12-31".into(), "2026-12-31".into()).unwrap();
        assert_eq!(days.len(), 1);
        assert_eq!(days[0].book, pdf.id);
        assert_eq!(days[0].read_seconds, 120);

        // Second prepare call hits the on-disk cache immediately.
        let cached = core.prepare_pdf_reflow(pdf.id.clone(), None).unwrap();
        assert_eq!(cached, result);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn sample_pdf_reflows_without_cross_page_split() {
        let dir = temp("sample-pdf");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let pdf = core.import_book(fixture("sample.pdf")).unwrap();
        let res = core.prepare_pdf_reflow(pdf.id.clone(), None).unwrap();
        assert_eq!(res.state, PdfReflowState::Ready);
        let sentences = core.sentences(res.reflow_book_id.clone(), 0).unwrap();
        let joined = sentences.join("");
        assert!(joined.contains("情郁于中"), "cross-page paragraph should be stitched cleanly");
        assert!(joined.contains("我本来要去的，他不肯"), "cross-page sentence should be stitched cleanly");
        let _ = fs::remove_dir_all(&dir);
    }
}
