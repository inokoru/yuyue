//! Markdown import: CommonMark + GFM tables, strikethrough and read-only task lists,
//! deterministic heading anchors and hierarchy, 60k/40k physical splitting, verbatim code
//! blocks with speech-skip intervals, and sandboxed image ingestion into `r/`.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use base64::Engine as _;
use percent_encoding::percent_decode_str;
use pulldown_cmark::{Alignment, CodeBlockKind, Event, HeadingLevel, Options, Parser, Tag, TagEnd};

use crate::book::{Built, Format, Manifest, SectionInfo, finish};
use crate::dom::{Element, Node};
use crate::epub::{Kind, TocEntry};
use crate::error::{CoreError, Result};
use crate::normalize::{self, Context, Link};
use crate::text;
use crate::txt;

/// Threshold above which a Markdown document is split into physical sections at block boundaries.
const MAX_SINGLE_SECTION_CHARS: usize = 60_000;
/// Target size for each physical section when splitting long documents.
const TARGET_SPLIT_CHARS: usize = 40_000;
/// Prefer splitting at a top-level heading once a chunk reaches this size.
const PREFERRED_HEADING_SPLIT_CHARS: usize = 32_000;

/// First-version image budgets (docs/dev/markdown-reading.md §四).
pub(crate) const MAX_IMAGE_BYTES: usize = 10 * 1024 * 1024; // 10 MiB per image
pub(crate) const MAX_BOOK_IMAGES_BYTES: usize = 50 * 1024 * 1024; // 50 MiB total per document
const MAX_IMAGE_DIM: u32 = 16_384;
const MAX_IMAGE_PIXELS: u64 = 64_000_000;

/// Stored mapping from normalized relative image key -> filename under `r/`, so rebuilds
/// preserve previously ingested images even after the original source folder is gone.
pub(crate) const RESOURCES_MAP_FILE: &str = "resources.json";

/// Public prefix for internal heading DOM IDs.
const HEADING_ID_PREFIX: &str = "md-h-";

fn parser_options() -> Options {
    let mut opts = Options::empty();
    opts.insert(Options::ENABLE_TABLES);
    opts.insert(Options::ENABLE_STRIKETHROUGH);
    opts.insert(Options::ENABLE_TASKLISTS);
    opts
}

/// Stable public fragment name for a heading's visible text:
/// Latin letters lowercased, whitespace runs collapsed to a single `-`, CJK / alphanumerics /
/// `-` / `_` kept, other punctuation stripped, empty result falls back to `section`.
pub fn heading_slug(visible: &str) -> String {
    let mut out = String::new();
    let mut pending_ws = false;
    for c in visible.trim().chars() {
        if c.is_whitespace() {
            if !out.is_empty() {
                pending_ws = true;
            }
        } else if c.is_alphanumeric() || text::is_cjk(c) || c == '-' || c == '_' {
            if pending_ws {
                out.push('-');
                pending_ws = false;
            }
            for lc in c.to_lowercase() {
                out.push(lc);
            }
        }
    }
    if out.is_empty() {
        "section".to_string()
    } else {
        out
    }
}

fn claim_slug(base: &str, used: &mut HashSet<String>) -> String {
    if used.insert(base.to_string()) {
        return base.to_string();
    }
    let mut n = 1usize;
    loop {
        let cand = format!("{base}-{n}");
        if used.insert(cand.clone()) {
            return cand;
        }
        n += 1;
    }
}

fn heading_level_num(level: HeadingLevel) -> u8 {
    match level {
        HeadingLevel::H1 => 1,
        HeadingLevel::H2 => 2,
        HeadingLevel::H3 => 3,
        HeadingLevel::H4 => 4,
        HeadingLevel::H5 => 5,
        HeadingLevel::H6 => 6,
    }
}

fn heading_tag(level: u8) -> &'static str {
    match level {
        1 => "h1",
        2 => "h2",
        3 => "h3",
        4 => "h4",
        5 => "h5",
        _ => "h6",
    }
}

#[derive(Clone, Debug)]
struct HeadingMeta {
    level: u8,
    visible_title: String,
    slug: String,
    dom_id: String,
}

struct TopBlock {
    node: Node,
    char_count: usize,
    /// Present only when this top-level block is itself an H1–H6 heading.
    top_heading: Option<HeadingMeta>,
    /// Public slugs of any headings (top-level or nested) inside this block.
    all_headings: Vec<(String, String)>,
}

/// Checks whether re-importing an already-cached Markdown book with `resource_dir` would add
/// at least one previously missing relative image.
pub(crate) fn can_enrich_resources(existing_dir: &Path, source: &Path, resource_dir: Option<&Path>) -> bool {
    let Some(auth_dir) = resource_dir else { return false };
    let Ok(auth_root) = fs::canonicalize(auth_dir) else { return false };
    let Some(source_parent) = source.parent() else { return false };
    let Ok(bytes) = fs::read(source) else { return false };
    let decoded = txt::decode(&bytes);
    let existing_map = load_resource_map(existing_dir);
    let r_dir = existing_dir.join("r");

    for event in Parser::new_ext(&decoded, parser_options()) {
        if let Event::Start(Tag::Image { dest_url, .. }) = event {
            let url = dest_url.trim();
            if is_data_uri(url) || is_http_or_https(url) || has_scheme(url) {
                continue;
            }
            let Some(key) = normalize_rel_image_key(url) else { continue };
            if let Some(name) = existing_map.get(&key)
                && r_dir.join(name).is_file()
            {
                continue;
            }
            if resolve_authorized_image(source_parent, &auth_root, &key).is_some() {
                return true;
            }
        }
    }
    false
}

/// Builds a Markdown book inside `tmp` (an empty staging directory created by `book::build_into`).
///
/// - `source_path`: original file path (used only to compute relative paths when `resource_dir` is granted).
/// - `resource_dir`: explicitly authorized directory (only for folder imports; `None` for single files).
/// - `existing_dir`: previously built book directory, whose `r/` and `resources.json` are preserved first.
#[allow(clippy::too_many_arguments)]
pub(crate) fn build(
    tmp: &Path,
    id: &str,
    bytes: &[u8],
    fallback_title: &str,
    source_path: Option<&Path>,
    resource_dir: Option<&Path>,
    existing_dir: Option<&Path>,
) -> Result<Manifest> {
    let decoded = txt::decode(bytes);
    if decoded.trim().is_empty() {
        return Err(CoreError::Empty);
    }

    let r_dir = tmp.join("r");
    let mut images = ImageStore::new(&r_dir, source_path.and_then(|p| p.parent()), resource_dir, existing_dir)?;

    let mut top_blocks = parse_blocks(&decoded, &mut images);
    if top_blocks.is_empty() {
        return Err(CoreError::Empty);
    }

    // Pass 1: Assign stable public slugs & DOM IDs across the entire document.
    // Top-level headings claim slugs first so example headings inside quotes/lists
    // never shadow real document headings.
    let mut used_slugs = HashSet::new();
    for block in &mut top_blocks {
        if let Some(h) = &mut block.top_heading {
            let base = heading_slug(&h.visible_title);
            let slug = claim_slug(&base, &mut used_slugs);
            let dom_id = format!("{HEADING_ID_PREFIX}{slug}");
            if let Node::Element(el) = &mut block.node {
                el.set_attr("id", dom_id.clone());
            }
            h.slug = slug.clone();
            h.dom_id = dom_id.clone();
            block.all_headings.push((slug, dom_id));
        }
    }
    for block in &mut top_blocks {
        if block.top_heading.is_some() {
            continue;
        }
        let mut nested = Vec::new();
        assign_nested_heading_ids(&mut block.node, &mut used_slugs, &mut nested);
        block.all_headings.extend(nested);
    }

    // Book title: first top-level block if it is H1 (leading blank lines already skipped by parser),
    // otherwise original filename stem.
    let title = top_blocks
        .first()
        .and_then(|b| b.top_heading.as_ref())
        .filter(|h| h.level == 1 && !h.visible_title.is_empty())
        .map(|h| h.visible_title.clone())
        .unwrap_or_else(|| {
            let trimmed = fallback_title.trim();
            if trimmed.is_empty() { "Markdown".to_string() } else { trimmed.to_string() }
        });

    // Detect book language from visible prose sample.
    let sample: String = decoded.chars().take(100_000).collect();
    let language = text::refine_language(None, &sample);

    // Pass 2: Physical section partitioning (> 60k chars split at ~40k between complete blocks).
    let section_ranges = split_sections(&top_blocks);

    // Build whole-document public_slug -> (section_idx, dom_id) table.
    let mut slug_targets: HashMap<String, (u32, String)> = HashMap::new();
    for (sec_idx, range) in section_ranges.iter().enumerate() {
        for block in &top_blocks[range.clone()] {
            for (slug, dom_id) in &block.all_headings {
                slug_targets.entry(slug.clone()).or_insert((sec_idx as u32, dom_id.clone()));
            }
        }
    }

    // Build TOC hierarchy from top-level H1–H6 headings across sections.
    let mut toc: Vec<TocEntry> = Vec::new();
    let mut toc_stack: Vec<(u8, u16)> = Vec::new();
    for (sec_idx, range) in section_ranges.iter().enumerate() {
        for block in &top_blocks[range.clone()] {
            let Some(h) = &block.top_heading else { continue };
            while toc_stack.last().is_some_and(|&(lvl, _)| lvl >= h.level) {
                toc_stack.pop();
            }
            let depth = match toc_stack.last() {
                None => 0,
                Some(&(_, parent_depth)) => parent_depth + 1,
            };
            toc_stack.push((h.level, depth));
            toc.push(TocEntry {
                title: h.visible_title.clone(),
                depth,
                section: sec_idx as u32,
                anchor: Some(h.dom_id.clone()),
                sentence: None,
            });
        }
    }
    if toc.is_empty() {
        toc.push(TocEntry {
            title: title.clone(),
            depth: 0,
            section: 0,
            anchor: None,
            sentence: None,
        });
    }

    // Pass 3: Normalize each physical section with document-wide anchor resolution.
    let norm_opts = normalize::Options {
        join_wrapped_lines: false,
        detect_noterefs: false,
        markdown_code_blocks: true,
    };
    let mut block_iter = top_blocks.into_iter();
    let mut built: Vec<Built> = Vec::with_capacity(section_ranges.len());
    for (sec_idx, range) in section_ranges.iter().enumerate() {
        let count = range.end - range.start;
        let mut body = Element::new("body");
        let mut section_title: Option<String> = None;
        for b in (&mut block_iter).take(count) {
            if section_title.is_none()
                && let Some(h) = &b.top_heading
            {
                section_title = Some(h.visible_title.clone());
            }
            body.children.push(b.node);
        }

        let resource = |src: &str| {
            // Ingested Markdown images already point to `../r/<name>`.
            if src.starts_with("../r/") {
                Some(src.to_string())
            } else {
                None
            }
        };
        let link = |href: &str| resolve_link(href, &slug_targets);
        let ctx = Context {
            lang: &language,
            resource: &resource,
            link: &link,
        };
        let normalized = normalize::normalize_with(body, &ctx, &norm_opts);

        // Populate exact first sentence index for every TOC entry anchored in this section.
        for entry in &mut toc {
            if entry.section == sec_idx as u32 {
                if let Some(anchor) = &entry.anchor {
                    entry.sentence = find_anchor_sentence(&normalized.content, anchor);
                } else {
                    entry.sentence = Some(0);
                }
            }
        }

        let stats = normalized.stats;
        let spoken_stats = normalized.spoken_stats;
        let speech_skip = normalized.speech_skip.clone();
        let sentences = normalized.sentences.len() as u32;
        built.push(Built {
            info: SectionInfo {
                title: if sec_idx == 0 {
                    section_title.or_else(|| Some(title.clone()))
                } else {
                    section_title
                },
                lang: None,
                styles: Vec::new(),
                body_class: Some("yy-md".into()),
                linear: true,
                kind: Kind::Text,
                continued: sec_idx > 0,
                sentences,
                units: stats.units(),
                pages: 0,
                ms: 0,
                speech_skip,
            },
            normalized,
            stats,
            spoken_stats,
        });
    }

    images.save_map(tmp)?;
    finish(
        tmp,
        id,
        Format::Markdown,
        title,
        Vec::new(),
        language,
        None,
        None,
        0,
        built,
        toc,
    )
}

/// One stitched page of Markdown produced from a PDF by `pdf_reflow`.
pub(crate) struct PdfPageInput {
    pub page: u32,
    pub markdown: String,
}

/// A flattened outline entry from a PDF's bookmark tree.
pub(crate) struct PdfOutlineSeed {
    pub title: String,
    pub depth: u16,
    pub page: u32,
}

/// Output of building a derived reflowable Markdown book from PDF pages.
pub(crate) struct PdfReflowBuilt {
    pub manifest: Manifest,
    /// Ordered `(page_zero_based, section, sentence)` anchors for bidirectional page/sentence mapping.
    pub page_anchors: Vec<(u32, u32, u32)>,
    pub image_count: u32,
}

/// Builds a derived reflowable `Format::Markdown` book from page-tagged PDF Markdown segments,
/// preserving exact `page -> (section, sentence)` anchors, PDF outline TOC, extracted images,
/// and parent PDF metadata/cover.
#[allow(clippy::too_many_arguments)]
pub(crate) fn build_pdf_reflow(
    tmp: &Path,
    id: &str,
    pages: &[PdfPageInput],
    fallback_title: &str,
    authors: Vec<String>,
    cover_file: Option<String>,
    outline: &[PdfOutlineSeed],
    resource_dir: Option<&Path>,
) -> Result<PdfReflowBuilt> {
    let r_dir = tmp.join("r");
    let mut images = ImageStore::new(&r_dir, resource_dir, resource_dir, None)?;

    let mut top_blocks: Vec<TopBlock> = Vec::new();
    // Each entry: (block_index_in_top_blocks, pdf_page_zero_based, dom_anchor_id).
    let mut page_markers: Vec<(usize, u32, String)> = Vec::new();
    let mut full_markdown = String::new();
    let mut sample = String::new();

    for page_input in pages {
        let trimmed = page_input.markdown.trim();
        if trimmed.is_empty() {
            continue;
        }
        if !full_markdown.is_empty() {
            full_markdown.push_str("\n\n");
        }
        full_markdown.push_str(trimmed);
        if sample.len() < 100_000 {
            sample.push_str(trimmed);
            sample.push('\n');
        }
        let start_idx = top_blocks.len();
        let parsed = parse_blocks(trimmed, &mut images);
        if parsed.is_empty() {
            continue;
        }
        top_blocks.extend(parsed);
        let anchor_id = format!("pdf-p-{}", page_input.page);
        page_markers.push((start_idx, page_input.page, anchor_id));
    }

    if top_blocks.is_empty() {
        return Err(CoreError::Empty);
    }

    // Pass 1: Assign stable public slugs & DOM IDs to headings, identically to `markdown::build`.
    let mut used_slugs = HashSet::new();
    for block in &mut top_blocks {
        if let Some(h) = &mut block.top_heading {
            let base = heading_slug(&h.visible_title);
            let slug = claim_slug(&base, &mut used_slugs);
            let dom_id = format!("{HEADING_ID_PREFIX}{slug}");
            if let Node::Element(el) = &mut block.node {
                el.set_attr("id", dom_id.clone());
            }
            h.slug = slug.clone();
            h.dom_id = dom_id.clone();
            block.all_headings.push((slug, dom_id));
        }
    }
    for block in &mut top_blocks {
        if block.top_heading.is_some() {
            continue;
        }
        let mut nested = Vec::new();
        assign_nested_heading_ids(&mut block.node, &mut used_slugs, &mut nested);
        block.all_headings.extend(nested);
    }

    // Attach page anchor IDs to the first block of each page (reusing heading ID if already set).
    for (block_idx, _page, anchor_id) in &mut page_markers {
        if let Some(block) = top_blocks.get_mut(*block_idx)
            && let Node::Element(el) = &mut block.node
        {
            if let Some(existing) = el.attr("id") {
                *anchor_id = existing.to_string();
            } else {
                el.set_attr("id", anchor_id.clone());
            }
        }
    }

    let title = {
        let trimmed = fallback_title.trim();
        if !trimmed.is_empty() {
            trimmed.to_string()
        } else {
            top_blocks
                .first()
                .and_then(|b| b.top_heading.as_ref())
                .filter(|h| !h.visible_title.is_empty())
                .map(|h| h.visible_title.clone())
                .unwrap_or_else(|| "PDF".to_string())
        }
    };

    let language = text::refine_language(None, &sample);

    // Pass 2: Physical section partitioning (> 60k chars split at ~40k between complete blocks).
    let section_ranges = split_sections(&top_blocks);

    let mut slug_targets: HashMap<String, (u32, String)> = HashMap::new();
    for (sec_idx, range) in section_ranges.iter().enumerate() {
        for block in &top_blocks[range.clone()] {
            for (slug, dom_id) in &block.all_headings {
                slug_targets.entry(slug.clone()).or_insert((sec_idx as u32, dom_id.clone()));
            }
        }
    }

    // Map each page marker to its owning section index.
    let mut markers_by_section: HashMap<u32, Vec<(u32, String)>> = HashMap::new();
    for (block_idx, page, anchor_id) in &page_markers {
        if let Some((sec_idx, _)) = section_ranges.iter().enumerate().find(|(_, r)| r.contains(block_idx)) {
            markers_by_section
                .entry(sec_idx as u32)
                .or_default()
                .push((*page, anchor_id.clone()));
        }
    }

    // Build fallback heading TOC from detected Markdown headings.
    let mut heading_toc: Vec<TocEntry> = Vec::new();
    let mut toc_stack: Vec<(u8, u16)> = Vec::new();
    for (sec_idx, range) in section_ranges.iter().enumerate() {
        for block in &top_blocks[range.clone()] {
            let Some(h) = &block.top_heading else { continue };
            while toc_stack.last().is_some_and(|&(lvl, _)| lvl >= h.level) {
                toc_stack.pop();
            }
            let depth = match toc_stack.last() {
                None => 0,
                Some(&(_, parent_depth)) => parent_depth + 1,
            };
            toc_stack.push((h.level, depth));
            heading_toc.push(TocEntry {
                title: h.visible_title.clone(),
                depth,
                section: sec_idx as u32,
                anchor: Some(h.dom_id.clone()),
                sentence: None,
            });
        }
    }

    // Pass 3: Normalize each physical section and resolve exact page & heading sentence indices.
    let norm_opts = normalize::Options {
        join_wrapped_lines: false,
        detect_noterefs: false,
        markdown_code_blocks: true,
    };
    let mut block_iter = top_blocks.into_iter();
    let mut built: Vec<Built> = Vec::with_capacity(section_ranges.len());
    let mut page_anchors: Vec<(u32, u32, u32)> = Vec::with_capacity(page_markers.len());
    let mut page_anchor_ids: HashMap<u32, (u32, String, u32)> = HashMap::new();

    for (sec_idx, range) in section_ranges.iter().enumerate() {
        let count = range.end - range.start;
        let mut body = Element::new("body");
        let mut section_title: Option<String> = None;
        for b in (&mut block_iter).take(count) {
            if section_title.is_none()
                && let Some(h) = &b.top_heading
            {
                section_title = Some(h.visible_title.clone());
            }
            body.children.push(b.node);
        }

        let resource = |src: &str| {
            if src.starts_with("../r/") {
                Some(src.to_string())
            } else {
                None
            }
        };
        let link = |href: &str| resolve_link(href, &slug_targets);
        let ctx = Context {
            lang: &language,
            resource: &resource,
            link: &link,
        };
        let normalized = normalize::normalize_with(body, &ctx, &norm_opts);

        for entry in &mut heading_toc {
            if entry.section == sec_idx as u32 {
                if let Some(anchor) = &entry.anchor {
                    entry.sentence = find_anchor_sentence(&normalized.content, anchor);
                } else {
                    entry.sentence = Some(0);
                }
            }
        }

        if let Some(sec_markers) = markers_by_section.get(&(sec_idx as u32)) {
            let max_sentence = normalized.sentences.len().saturating_sub(1) as u32;
            for (page, anchor_id) in sec_markers {
                let sentence = find_anchor_sentence(&normalized.content, anchor_id)
                    .unwrap_or(0)
                    .min(max_sentence);
                page_anchors.push((*page, sec_idx as u32, sentence));
                page_anchor_ids.insert(*page, (sec_idx as u32, anchor_id.clone(), sentence));
            }
        }

        let stats = normalized.stats;
        let spoken_stats = normalized.spoken_stats;
        let speech_skip = normalized.speech_skip.clone();
        let sentences = normalized.sentences.len() as u32;
        built.push(Built {
            info: SectionInfo {
                title: if sec_idx == 0 {
                    section_title.or_else(|| Some(title.clone()))
                } else {
                    section_title
                },
                lang: None,
                styles: Vec::new(),
                body_class: Some("yy-md".into()),
                linear: true,
                kind: Kind::Text,
                continued: sec_idx > 0,
                sentences,
                units: stats.units(),
                pages: 0,
                ms: 0,
                speech_skip,
            },
            normalized,
            stats,
            spoken_stats,
        });
    }

    page_anchors.sort_by_key(|&(page, sec, sen)| (page, sec, sen));

    // Prefer the PDF's own outline when it has real chapter entries; map each entry's target page
    // through the resolved page anchors so TOC clicks land on the exact reflow sentence.
    let mut toc: Vec<TocEntry> = Vec::new();
    if outline.len() >= 2 || (!outline.is_empty() && heading_toc.is_empty()) {
        for item in outline {
            let resolved = page_anchor_ids.get(&item.page).cloned().or_else(|| {
                page_anchors
                    .iter()
                    .find(|&&(p, _, _)| p >= item.page)
                    .or_else(|| page_anchors.last())
                    .and_then(|&(p, sec, sen)| {
                        let anchor = page_anchor_ids.get(&p).map(|(_, a, _)| a.clone());
                        Some((sec, anchor.unwrap_or_default(), sen))
                    })
            });
            let Some((section, anchor, sentence)) = resolved else { continue };
            toc.push(TocEntry {
                title: item.title.clone(),
                depth: item.depth,
                section,
                anchor: if anchor.is_empty() { None } else { Some(anchor) },
                sentence: Some(sentence),
            });
        }
    }
    if toc.is_empty() {
        toc = heading_toc;
    }
    if toc.is_empty() {
        toc.push(TocEntry {
            title: title.clone(),
            depth: 0,
            section: 0,
            anchor: None,
            sentence: Some(0),
        });
    }

    // Persist the stitched Markdown as `original.md` for inspection/debugging and `images` map.
    let _ = fs::write(tmp.join("original.md"), full_markdown.as_bytes());
    let image_count = images.rel_map.len().min(u32::MAX as usize) as u32;
    images.save_map(tmp)?;
    let manifest = finish(
        tmp,
        id,
        Format::Markdown,
        title,
        authors,
        language,
        None,
        cover_file,
        0,
        built,
        toc,
    )?;
    Ok(PdfReflowBuilt {
        manifest,
        page_anchors,
        image_count,
    })
}

fn split_sections(blocks: &[TopBlock]) -> Vec<std::ops::Range<usize>> {
    let total_chars: usize = blocks.iter().map(|b| b.char_count).sum();
    if total_chars <= MAX_SINGLE_SECTION_CHARS || blocks.len() <= 1 {
        return vec![0..blocks.len()];
    }
    let mut ranges = Vec::new();
    let mut start = 0usize;
    let mut acc = 0usize;
    for (i, b) in blocks.iter().enumerate() {
        let prefer_heading_cut = acc >= PREFERRED_HEADING_SPLIT_CHARS && b.top_heading.is_some();
        let size_cut = acc > 0 && acc + b.char_count > TARGET_SPLIT_CHARS;
        if i > start && (prefer_heading_cut || size_cut) {
            ranges.push(start..i);
            start = i;
            acc = 0;
        }
        acc += b.char_count;
    }
    if start < blocks.len() {
        ranges.push(start..blocks.len());
    }
    ranges
}

fn resolve_link(href: &str, slugs: &HashMap<String, (u32, String)>) -> Link {
    let trimmed = href.trim();
    if let Some(raw_frag) = trimmed.strip_prefix('#') {
        if raw_frag.is_empty() {
            return Link::Dead;
        }
        let decoded = percent_decode_str(raw_frag).decode_utf8_lossy();
        if let Some((sec, dom_id)) = slugs
            .get(decoded.as_ref())
            .or_else(|| slugs.get(&decoded.to_lowercase()))
        {
            return Link::Internal(*sec, Some(dom_id.clone()));
        }
        return Link::Dead;
    }
    if is_http_or_https(trimmed) {
        return Link::External(trimmed.to_string());
    }
    Link::Dead
}

fn is_http_or_https(s: &str) -> bool {
    s.get(..7).is_some_and(|p| p.eq_ignore_ascii_case("http://"))
        || s.get(..8).is_some_and(|p| p.eq_ignore_ascii_case("https://"))
}

fn is_https(s: &str) -> bool {
    s.get(..8).is_some_and(|p| p.eq_ignore_ascii_case("https://"))
}

fn is_data_uri(s: &str) -> bool {
    s.get(..5).is_some_and(|p| p.eq_ignore_ascii_case("data:"))
}

fn has_scheme(s: &str) -> bool {
    let Some((scheme, _)) = s.split_once(':') else { return false };
    !scheme.is_empty()
        && scheme.as_bytes()[0].is_ascii_alphabetic()
        && scheme.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'-' | b'.'))
}

// ---------------------------------------------------------------------------------------------
// Event stream -> controlled DOM

enum Frame {
    Element(Element),
    Heading {
        el: Element,
        level: u8,
        top_level: bool,
    },
    ListItem {
        el: Element,
        pending_task: Option<Element>,
    },
    CodeBlock {
        pre: Element,
        code: Element,
        text: String,
    },
    Table {
        table: Element,
        alignments: Vec<Alignment>,
        tbody: Option<Element>,
    },
    TableHead {
        tr: Element,
        col: usize,
    },
    TableRow {
        tr: Element,
        col: usize,
    },
    Image {
        dest_url: String,
        title: String,
        alt: String,
    },
}

fn parse_blocks(src: &str, images: &mut ImageStore) -> Vec<TopBlock> {
    let mut blocks: Vec<TopBlock> = Vec::new();
    let mut stack: Vec<Frame> = Vec::new();

    for event in Parser::new_ext(src, parser_options()) {
        // Inside an image, only accumulate plain alt text.
        if let Some(Frame::Image { alt, .. }) = stack.last_mut() {
            match event {
                Event::Text(t) | Event::Code(t) => alt.push_str(&t),
                Event::SoftBreak | Event::HardBreak => alt.push(' '),
                Event::End(TagEnd::Image) => {
                    let Some(Frame::Image { dest_url, title, alt }) = stack.pop() else { unreachable!() };
                    let node = images.render(&dest_url, &alt, &title);
                    push_node(&mut stack, &mut blocks, node, None);
                }
                _ => {}
            }
            continue;
        }

        // Inside a code block, accumulate raw code text verbatim.
        if let Some(Frame::CodeBlock { text, .. }) = stack.last_mut() {
            match event {
                Event::Text(t) | Event::Code(t) => text.push_str(&t),
                Event::SoftBreak | Event::HardBreak => text.push('\n'),
                Event::End(TagEnd::CodeBlock) => {
                    let Some(Frame::CodeBlock { mut pre, mut code, text }) = stack.pop() else {
                        unreachable!()
                    };
                    if !text.is_empty() {
                        code.children.push(Node::Text(text));
                    }
                    pre.children.push(Node::Element(code));
                    push_node(&mut stack, &mut blocks, Node::Element(pre), None);
                }
                _ => {}
            }
            continue;
        }

        match event {
            Event::Start(tag) => match tag {
                Tag::Paragraph => stack.push(Frame::Element(Element::new("p"))),
                Tag::Heading { level, .. } => {
                    let lvl = heading_level_num(level);
                    let top_level = stack.is_empty();
                    stack.push(Frame::Heading {
                        el: Element::new(heading_tag(lvl)),
                        level: lvl,
                        top_level,
                    });
                }
                Tag::BlockQuote(_) => stack.push(Frame::Element(Element::new("blockquote"))),
                Tag::CodeBlock(kind) => {
                    let mut pre = Element::new("pre").with_attr("class", "yy-md-code");
                    let mut code = Element::new("code");
                    if let CodeBlockKind::Fenced(info) = kind {
                        let lang = info.trim().split_whitespace().next().unwrap_or("");
                        if !lang.is_empty() {
                            let clean_lang: String = lang
                                .chars()
                                .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '+' | '.' | '#'))
                                .take(40)
                                .collect();
                            if !clean_lang.is_empty() {
                                pre.set_attr("data-lang", clean_lang.clone());
                                code.set_attr("class", format!("language-{clean_lang}"));
                            }
                        }
                    }
                    stack.push(Frame::CodeBlock { pre, code, text: String::new() });
                }
                Tag::List(first) => {
                    let el = match first {
                        Some(1) => Element::new("ol"),
                        Some(n) => Element::new("ol").with_attr("start", n.to_string()),
                        None => Element::new("ul"),
                    };
                    stack.push(Frame::Element(el));
                }
                Tag::Item => stack.push(Frame::ListItem {
                    el: Element::new("li"),
                    pending_task: None,
                }),
                Tag::Table(alignments) => stack.push(Frame::Table {
                    table: Element::new("table"),
                    alignments,
                    tbody: None,
                }),
                Tag::TableHead => stack.push(Frame::TableHead {
                    tr: Element::new("tr"),
                    col: 0,
                }),
                Tag::TableRow => stack.push(Frame::TableRow {
                    tr: Element::new("tr"),
                    col: 0,
                }),
                Tag::TableCell => {
                    let (tag_name, col) = match stack.last_mut() {
                        Some(Frame::TableHead { col, .. }) => {
                            let c = *col;
                            *col += 1;
                            ("th", c)
                        }
                        Some(Frame::TableRow { col, .. }) => {
                            let c = *col;
                            *col += 1;
                            ("td", c)
                        }
                        _ => ("td", 0),
                    };
                    let mut cell = Element::new(tag_name);
                    if let Some(align) = current_table_alignment(&stack, col) {
                        let css = match align {
                            Alignment::Left => Some("text-align: left"),
                            Alignment::Center => Some("text-align: center"),
                            Alignment::Right => Some("text-align: right"),
                            Alignment::None => None,
                        };
                        if let Some(s) = css {
                            cell.set_attr("style", s);
                        }
                    }
                    stack.push(Frame::Element(cell));
                }
                Tag::Emphasis => stack.push(Frame::Element(Element::new("em"))),
                Tag::Strong => stack.push(Frame::Element(Element::new("strong"))),
                Tag::Strikethrough => stack.push(Frame::Element(Element::new("del"))),
                Tag::Link { dest_url, title, .. } => {
                    let mut a = Element::new("a").with_attr("href", dest_url.as_ref());
                    if !title.is_empty() {
                        a.set_attr("title", title.as_ref());
                    }
                    stack.push(Frame::Element(a));
                }
                Tag::Image { dest_url, title, .. } => {
                    stack.push(Frame::Image {
                        dest_url: dest_url.into_string(),
                        title: title.into_string(),
                        alt: String::new(),
                    });
                }
                _ => {}
            },
            Event::End(end) => match end {
                TagEnd::Paragraph => {
                    if let Some(Frame::Element(mut el)) = stack.pop() {
                        if is_standalone_md_image_para(&el) {
                            el.add_class("yy-md-img-block");
                        }
                        push_node(&mut stack, &mut blocks, Node::Element(el), None);
                    }
                }
                TagEnd::BlockQuote(_)
                | TagEnd::List(_)
                | TagEnd::TableCell
                | TagEnd::Emphasis
                | TagEnd::Strong
                | TagEnd::Strikethrough
                | TagEnd::Link => {
                    if let Some(Frame::Element(el)) = stack.pop() {
                        push_node(&mut stack, &mut blocks, Node::Element(el), None);
                    }
                }
                TagEnd::Heading(_) => {
                    if let Some(Frame::Heading { el, level, top_level }) = stack.pop() {
                        let meta = if top_level {
                            let visible = text::collapse_ws(&el.text_content());
                            Some(HeadingMeta {
                                level,
                                visible_title: visible,
                                slug: String::new(),
                                dom_id: String::new(),
                            })
                        } else {
                            None
                        };
                        push_node(&mut stack, &mut blocks, Node::Element(el), meta);
                    }
                }
                TagEnd::Item => {
                    if let Some(Frame::ListItem { mut el, pending_task }) = stack.pop() {
                        if let Some(task) = pending_task {
                            el.children.insert(0, Node::Element(task));
                        }
                        push_node(&mut stack, &mut blocks, Node::Element(el), None);
                    }
                }
                TagEnd::TableHead => {
                    if let Some(Frame::TableHead { tr, .. }) = stack.pop()
                        && let Some(Frame::Table { table, .. }) = stack.last_mut()
                    {
                        table.children.push(Node::Element(Element::new("thead").with_child(tr)));
                    }
                }
                TagEnd::TableRow => {
                    if let Some(Frame::TableRow { tr, .. }) = stack.pop()
                        && let Some(Frame::Table { tbody, .. }) = stack.last_mut()
                    {
                        let body = tbody.get_or_insert_with(|| Element::new("tbody"));
                        body.children.push(Node::Element(tr));
                    }
                }
                TagEnd::Table => {
                    if let Some(Frame::Table { mut table, tbody, .. }) = stack.pop() {
                        if let Some(tb) = tbody {
                            table.children.push(Node::Element(tb));
                        }
                        let wrap = Element::new("div")
                            .with_attr("class", "yy-md-table-wrap")
                            .with_child(table);
                        push_node(&mut stack, &mut blocks, Node::Element(wrap), None);
                    }
                }
                _ => {}
            },
            Event::Text(t) => push_node(&mut stack, &mut blocks, Node::Text(t.into_string()), None),
            Event::Code(t) => {
                let code = Element::new("code").with_text(t.into_string());
                push_node(&mut stack, &mut blocks, Node::Element(code), None);
            }
            Event::SoftBreak => push_node(&mut stack, &mut blocks, Node::Text("\n".into()), None),
            Event::HardBreak => push_node(&mut stack, &mut blocks, Node::Element(Element::new("br")), None),
            Event::Rule => push_node(&mut stack, &mut blocks, Node::Element(Element::new("hr")), None),
            Event::TaskListMarker(checked) => {
                let label = if checked {
                    crate::i18n::tr("已完成", "Completed")
                } else {
                    crate::i18n::tr("未完成", "Not completed")
                };
                let badge = Element::new("span")
                    .with_attr("class", "yy-md-task")
                    .with_attr("data-checked", if checked { "1" } else { "0" })
                    .with_attr("role", "img")
                    .with_attr("aria-label", label);
                // Mark the enclosing `<li>` as a task item and attach checkbox cleanly.
                for frame in stack.iter_mut().rev() {
                    if let Frame::ListItem { el, .. } = frame {
                        el.add_class("yy-md-task-item");
                        break;
                    }
                }
                match stack.last_mut() {
                    Some(Frame::ListItem { pending_task, .. }) => {
                        *pending_task = Some(badge);
                    }
                    _ => push_node(&mut stack, &mut blocks, Node::Element(badge), None),
                }
            }
            // Raw HTML is displayed verbatim as literal text (never injected as active markup).
            Event::Html(raw) => {
                let text_raw = raw.trim_end_matches('\n');
                if !text_raw.trim().is_empty() {
                    if stack.is_empty() {
                        let p = Element::new("p")
                            .with_attr("class", "yy-md-raw-html")
                            .with_text(text_raw.to_string());
                        push_node(&mut stack, &mut blocks, Node::Element(p), None);
                    } else {
                        push_node(&mut stack, &mut blocks, Node::Text(text_raw.to_string()), None);
                    }
                }
            }
            Event::InlineHtml(raw) => {
                push_node(&mut stack, &mut blocks, Node::Text(raw.into_string()), None);
            }
            Event::InlineMath(m) | Event::DisplayMath(m) => {
                push_node(&mut stack, &mut blocks, Node::Text(m.into_string()), None);
            }
            _ => {}
        }
    }

    blocks
}

fn current_table_alignment(stack: &[Frame], col: usize) -> Option<Alignment> {
    for f in stack.iter().rev() {
        if let Frame::Table { alignments, .. } = f {
            return alignments.get(col).copied();
        }
    }
    None
}

fn is_standalone_md_image_para(el: &Element) -> bool {
    let mut found = false;
    for child in &el.children {
        match child {
            Node::Text(t) if t.trim().is_empty() => {}
            Node::Element(e) if e.has_class("yy-md-img-fallback") || e.has_class("yy-md-net-img") => {
                found = true;
            }
            _ => return false,
        }
    }
    found
}

fn append_node(children: &mut Vec<Node>, node: Node) {
    if let (Some(Node::Text(prev)), Node::Text(next)) = (children.last_mut(), &node) {
        prev.push_str(next);
        return;
    }
    children.push(node);
}

fn push_node(stack: &mut [Frame], blocks: &mut Vec<TopBlock>, mut node: Node, top_heading: Option<HeadingMeta>) {
    match stack.last_mut() {
        Some(Frame::Element(el)) | Some(Frame::Heading { el, .. }) => append_node(&mut el.children, node),
        Some(Frame::ListItem { el, pending_task }) => {
            if let Some(task) = pending_task.take() {
                match &mut node {
                    Node::Element(child) if child.is("p") => {
                        child.children.insert(0, Node::Element(task));
                    }
                    _ => el.children.push(Node::Element(task)),
                }
            }
            append_node(&mut el.children, node);
        }
        Some(Frame::TableHead { tr, .. }) | Some(Frame::TableRow { tr, .. }) => append_node(&mut tr.children, node),
        Some(Frame::Table { table, .. }) => append_node(&mut table.children, node),
        Some(Frame::CodeBlock { .. }) | Some(Frame::Image { .. }) => {}
        None => {
            let char_count = match &node {
                Node::Text(t) => t.chars().count(),
                Node::Element(e) => e.text_content().chars().count(),
            };
            blocks.push(TopBlock {
                node,
                char_count,
                top_heading,
                all_headings: Vec::new(),
            });
        }
    }
}

fn assign_nested_heading_ids(node: &mut Node, used: &mut HashSet<String>, out: &mut Vec<(String, String)>) {
    let Node::Element(el) = node else { return };
    if matches!(el.name.as_str(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6") && el.attr("id").is_none() {
        let visible = text::collapse_ws(&el.text_content());
        let slug = claim_slug(&heading_slug(&visible), used);
        let dom_id = format!("{HEADING_ID_PREFIX}{slug}");
        el.set_attr("id", dom_id.clone());
        out.push((slug, dom_id));
    }
    for child in &mut el.children {
        assign_nested_heading_ids(child, used, out);
    }
}

/// Finds the first sentence index inside (or following) the element with `id == anchor`.
fn find_anchor_sentence(nodes: &[Node], anchor: &str) -> Option<u32> {
    let mut found_anchor = false;
    find_anchor_sentence_walk(nodes, anchor, &mut found_anchor)
}

fn find_anchor_sentence_walk(nodes: &[Node], anchor: &str, found_anchor: &mut bool) -> Option<u32> {
    for node in nodes {
        let Node::Element(el) = node else { continue };
        if !*found_anchor && el.attr("id") == Some(anchor) {
            *found_anchor = true;
        }
        if *found_anchor
            && el.is("span")
            && el.has_class("s")
            && let Some(s) = el.attr("data-s").and_then(|v| v.parse::<u32>().ok())
        {
            return Some(s);
        }
        if let Some(s) = find_anchor_sentence_walk(&el.children, anchor, found_anchor) {
            return Some(s);
        }
    }
    None
}

// ---------------------------------------------------------------------------------------------
// Image ingestion & safety limits

struct ImageStore {
    r_dir: PathBuf,
    source_parent: Option<PathBuf>,
    auth_root: Option<PathBuf>,
    /// Normalized relative key -> filename inside `r/` (e.g. `md-<hash>.png`).
    rel_map: BTreeMap<String, String>,
    /// Filenames already written to `r/`, mapped to their byte size (for cumulative 50 MiB cap).
    stored_sizes: HashMap<String, usize>,
    total_bytes: usize,
}

impl ImageStore {
    fn new(
        r_dir: &Path,
        source_parent: Option<&Path>,
        resource_dir: Option<&Path>,
        existing_dir: Option<&Path>,
    ) -> Result<Self> {
        let auth_root = resource_dir.and_then(|d| fs::canonicalize(d).ok());
        let mut store = ImageStore {
            r_dir: r_dir.to_path_buf(),
            source_parent: source_parent.map(Path::to_path_buf),
            auth_root,
            rel_map: BTreeMap::new(),
            stored_sizes: HashMap::new(),
            total_bytes: 0,
        };
        if let Some(old_dir) = existing_dir {
            store.seed_existing(old_dir)?;
        }
        Ok(store)
    }

    /// Preserves previously ingested images from `existing_dir/r/` and `resources.json`
    /// during rebuilds or incremental folder re-imports.
    fn seed_existing(&mut self, existing_dir: &Path) -> Result<()> {
        let old_r = existing_dir.join("r");
        let old_map = load_resource_map(existing_dir);
        if old_r.is_dir() {
            for entry in fs::read_dir(&old_r)?.flatten() {
                let path = entry.path();
                if !path.is_file() {
                    continue;
                }
                let Some(name) = entry.file_name().to_str().map(str::to_string) else { continue };
                let size = entry.metadata().map(|m| m.len() as usize).unwrap_or(0);
                if size == 0 || size > MAX_IMAGE_BYTES || self.total_bytes.saturating_add(size) > MAX_BOOK_IMAGES_BYTES {
                    continue;
                }
                fs::create_dir_all(&self.r_dir)?;
                fs::copy(&path, self.r_dir.join(&name))?;
                self.stored_sizes.insert(name, size);
                self.total_bytes += size;
            }
        }
        for (key, name) in old_map {
            if self.stored_sizes.contains_key(&name) {
                self.rel_map.insert(key, name);
            }
        }
        Ok(())
    }

    fn save_map(&self, tmp: &Path) -> Result<()> {
        if !self.rel_map.is_empty() {
            fs::write(tmp.join(RESOURCES_MAP_FILE), serde_json::to_string_pretty(&self.rel_map)?)?;
        }
        Ok(())
    }

    fn render(&mut self, dest_url: &str, alt: &str, title: &str) -> Node {
        let url = dest_url.trim();
        let alt_clean = text::collapse_ws(alt);

        // 1. Network image (HTTPS clickable link, HTTP or other schemes degraded safely; offline readable).
        if is_http_or_https(url) {
            return render_network_image(url, &alt_clean);
        }

        // 2. Embedded data URI (PNG, JPEG, WebP only).
        if is_data_uri(url) {
            if let Some(name) = self.ingest_data_uri(url) {
                return render_img(&name, &alt_clean, title);
            }
            return render_missing_image(&alt_clean);
        }

        // 3. Reject unknown URI schemes (file:, javascript:, ftp:, etc.).
        if has_scheme(url) {
            return render_missing_image(&alt_clean);
        }

        // 4. Relative path image (existing stored copy first, else explicitly authorized folder only).
        if let Some(key) = normalize_rel_image_key(url) {
            if let Some(existing_name) = self.rel_map.get(&key)
                && self.stored_sizes.contains_key(existing_name)
            {
                return render_img(existing_name, &alt_clean, title);
            }
            if let Some(name) = self.ingest_relative(&key) {
                self.rel_map.insert(key, name.clone());
                return render_img(&name, &alt_clean, title);
            }
        }

        render_missing_image(&alt_clean)
    }

    fn ingest_data_uri(&mut self, uri: &str) -> Option<String> {
        let rest = uri.get(5..)?; // after "data:"
        let (meta, payload) = rest.split_once(',')?;
        let mut parts = meta.split(';');
        let mime = parts.next()?.trim().to_ascii_lowercase();
        if !matches!(mime.as_str(), "image/png" | "image/jpeg" | "image/jpg" | "image/webp") {
            return None;
        }
        let is_base64 = parts.any(|p| p.trim().eq_ignore_ascii_case("base64"));
        if !is_base64 {
            return None;
        }
        // Reject oversized base64 payload before allocating/decoding.
        let compact: Vec<u8> = payload.bytes().filter(|b| !b.is_ascii_whitespace()).collect();
        if compact.is_empty() || compact.len() > (MAX_IMAGE_BYTES / 3 + 2) * 4 {
            return None;
        }
        let bytes = base64::engine::general_purpose::STANDARD.decode(&compact).ok()?;
        self.store_image_bytes(&bytes)
    }

    fn ingest_relative(&mut self, key: &str) -> Option<String> {
        let source_parent = self.source_parent.as_deref()?;
        let auth_root = self.auth_root.as_deref()?;
        let target = resolve_authorized_image(source_parent, auth_root, key)?;
        let len = fs::metadata(&target).ok()?.len();
        if len == 0 || len > MAX_IMAGE_BYTES as u64 {
            return None;
        }
        let bytes = fs::read(&target).ok()?;
        self.store_image_bytes(&bytes)
    }

    fn store_image_bytes(&mut self, bytes: &[u8]) -> Option<String> {
        if bytes.is_empty() || bytes.len() > MAX_IMAGE_BYTES {
            return None;
        }
        let ext = validate_supported_image(bytes)?;
        let hash = blake3::hash(bytes).to_hex();
        let name = format!("md-{}.{ext}", &hash[..16]);
        if self.stored_sizes.contains_key(&name) {
            return Some(name);
        }
        if self.total_bytes.saturating_add(bytes.len()) > MAX_BOOK_IMAGES_BYTES {
            return None;
        }
        fs::create_dir_all(&self.r_dir).ok()?;
        fs::write(self.r_dir.join(&name), bytes).ok()?;
        self.stored_sizes.insert(name.clone(), bytes.len());
        self.total_bytes += bytes.len();
        Some(name)
    }
}

fn load_resource_map(dir: &Path) -> BTreeMap<String, String> {
    fs::read_to_string(dir.join(RESOURCES_MAP_FILE))
        .ok()
        .and_then(|s| serde_json::from_str(&s).ok())
        .unwrap_or_default()
}

fn render_img(r_name: &str, alt: &str, title: &str) -> Node {
    let mut img = Element::new("img")
        .with_attr("src", format!("../r/{r_name}"))
        .with_attr("alt", alt.to_string());
    if !title.is_empty() {
        img.set_attr("title", title.to_string());
    }
    Node::Element(img)
}

fn render_missing_image(alt: &str) -> Node {
    let label = if alt.is_empty() {
        crate::i18n::tr("图片不可用", "Image unavailable")
    } else {
        alt.to_string()
    };
    Node::Element(
        Element::new("span")
            .with_attr("class", "yy-md-img-fallback")
            .with_attr("role", "img")
            .with_attr("aria-label", label.clone())
            .with_text(label),
    )
}

fn render_network_image(url: &str, alt: &str) -> Node {
    if !is_https(url) {
        return render_missing_image(alt);
    }
    let label = if alt.is_empty() {
        crate::i18n::tr("查看网络图片", "Open online image")
    } else {
        alt.to_string()
    };
    let mut wrap = Element::new("span")
        .with_attr("class", "yy-md-net-img")
        .with_attr("role", "group")
        .with_attr("aria-label", label.clone());
    if !alt.is_empty() {
        wrap.children.push(Node::Element(
            Element::new("span")
                .with_attr("class", "yy-md-net-img-caption")
                .with_text(alt.to_string()),
        ));
    }
    wrap.children.push(Node::Element(
        Element::new("a")
            .with_attr("class", "yy-md-net-img-link")
            .with_attr("href", url.to_string())
            .with_text(crate::i18n::tr("打开原图链接", "Open image link")),
    ));
    Node::Element(wrap)
}

fn normalize_rel_image_key(raw: &str) -> Option<String> {
    let stripped = raw.split(['?', '#']).next().unwrap_or("").trim();
    if stripped.is_empty() || stripped.starts_with(['/', '\\']) {
        return None;
    }
    let decoded = percent_decode_str(stripped).decode_utf8().ok()?;
    if decoded.contains('\0') {
        return None;
    }
    let mut parts: Vec<String> = Vec::new();
    for seg in decoded.split(['/', '\\']) {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".." {
            parts.push("..".to_string());
        } else {
            parts.push(seg.to_string());
        }
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join("/"))
    }
}

fn resolve_authorized_image(source_parent: &Path, auth_root: &Path, rel_key: &str) -> Option<PathBuf> {
    let mut candidate = source_parent.to_path_buf();
    for seg in rel_key.split('/') {
        match seg {
            "" | "." => {}
            ".." => candidate.push(Component::ParentDir),
            s => candidate.push(s),
        }
    }
    // Canonicalize resolves both `..` and symlinks; must remain strictly inside `auth_root`.
    let canonical = fs::canonicalize(&candidate).ok()?;
    if !canonical.starts_with(auth_root) || !canonical.is_file() {
        return None;
    }
    Some(canonical)
}

/// Verifies magic bytes and decoded dimension budget for PNG, JPEG, or WebP.
fn validate_supported_image(bytes: &[u8]) -> Option<&'static str> {
    let (ext, dims) = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        ("png", png_dims(bytes)?)
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        ("jpg", jpeg_dims(bytes)?)
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        ("webp", webp_dims(bytes)?)
    } else {
        return None;
    };
    let (w, h) = dims;
    if w == 0 || h == 0 || w > MAX_IMAGE_DIM || h > MAX_IMAGE_DIM || (w as u64) * (h as u64) > MAX_IMAGE_PIXELS {
        return None;
    }
    Some(ext)
}

fn png_dims(b: &[u8]) -> Option<(u32, u32)> {
    if b.len() < 24 || &b[12..16] != b"IHDR" {
        return None;
    }
    let w = u32::from_be_bytes([b[16], b[17], b[18], b[19]]);
    let h = u32::from_be_bytes([b[20], b[21], b[22], b[23]]);
    Some((w, h))
}

fn jpeg_dims(b: &[u8]) -> Option<(u32, u32)> {
    let mut i = 2usize;
    while i + 1 < b.len() {
        if b[i] != 0xFF {
            i += 1;
            continue;
        }
        while i < b.len() && b[i] == 0xFF {
            i += 1;
        }
        if i >= b.len() {
            break;
        }
        let marker = b[i];
        i += 1;
        if marker == 0xD9 || marker == 0xDA {
            break;
        }
        if marker == 0xD8 || marker == 0x01 || (0xD0..=0xD7).contains(&marker) {
            continue;
        }
        if i + 1 >= b.len() {
            break;
        }
        let seg_len = u16::from_be_bytes([b[i], b[i + 1]]) as usize;
        if seg_len < 2 || i + seg_len > b.len() {
            break;
        }
        if matches!(marker, 0xC0..=0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF) {
            if i + 7 > b.len() {
                return None;
            }
            let h = u16::from_be_bytes([b[i + 3], b[i + 4]]) as u32;
            let w = u16::from_be_bytes([b[i + 5], b[i + 6]]) as u32;
            return Some((w, h));
        }
        i += seg_len;
    }
    None
}

fn webp_dims(b: &[u8]) -> Option<(u32, u32)> {
    if b.len() < 26 {
        return None;
    }
    match &b[12..16] {
        b"VP8 " => {
            if b.len() < 30 || &b[23..26] != &[0x9D, 0x01, 0x2A] {
                return None;
            }
            let w = (u16::from_le_bytes([b[26], b[27]]) & 0x3FFF) as u32;
            let h = (u16::from_le_bytes([b[28], b[29]]) & 0x3FFF) as u32;
            Some((w, h))
        }
        b"VP8L" => {
            if b.len() < 25 || b[20] != 0x2F {
                return None;
            }
            let bits = u32::from_le_bytes([b[21], b[22], b[23], b[24]]);
            let w = (bits & 0x3FFF) + 1;
            let h = ((bits >> 14) & 0x3FFF) + 1;
            Some((w, h))
        }
        b"VP8X" => {
            if b.len() < 30 {
                return None;
            }
            let w = 1 + (b[24] as u32 | ((b[25] as u32) << 8) | ((b[26] as u32) << 16));
            let h = 1 + (b[27] as u32 | ((b[28] as u32) << 8) | ((b[29] as u32) << 16));
            Some((w, h))
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::{BookFormat, PageGeometry, YuyueCore};
    use crate::book::{self, Format};
    use crate::document::Paging;
    use crate::notes::MarkStyle;
    use crate::rules::{ReplaceRule, Script};
    use crate::snapshot::SnapshotParts;

    /// Minimal valid 1x1 PNG bytes.
    const TINY_PNG: &[u8] = &[
        0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, // signature
        0x00, 0x00, 0x00, 0x0D, b'I', b'H', b'D', b'R', // IHDR
        0x00, 0x00, 0x00, 0x01, // width = 1
        0x00, 0x00, 0x00, 0x01, // height = 1
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, // rest of IHDR
    ];

    /// Minimal valid JPEG header with SOF0 2x3 dimensions.
    const TINY_JPEG: &[u8] = &[
        0xFF, 0xD8, // SOI
        0xFF, 0xC0, 0x00, 0x0B, 0x08, // SOF0, len=11, precision=8
        0x00, 0x03, // height = 3
        0x00, 0x02, // width = 2
        0x01, 0x01, 0x11, 0x00, // component
        0xFF, 0xD9, // EOI
    ];

    /// Minimal valid WebP VP8L header (1x1).
    const TINY_WEBP: &[u8] = &[
        b'R', b'I', b'F', b'F', 0x14, 0x00, 0x00, 0x00,
        b'W', b'E', b'B', b'P', b'V', b'P', b'8', b'L',
        0x08, 0x00, 0x00, 0x00, 0x2F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ];

    const ACCEPTANCE_SAMPLE: &str = "\
# 阅读方法

见[第一次练习](#练习)和[第二次练习](#练习-1)。

## 练习

请把 **重点📖** 记下来，读完再看[参考资料](https://example.org/notes)。

```text
  x  =  42
# 这行属于代码
```

## 练习

继续朗读这一句。
";

    fn temp_dir(name: &str) -> PathBuf {
        let nonce = getrandom::u64().unwrap_or(0);
        let dir = std::env::temp_dir().join(format!("yuyue-md-{name}-{}-{nonce:08x}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn geom() -> PageGeometry {
        PageGeometry {
            margin_shift: 0.0,
            paging: Paging::Snap,
            margin: 24.0,
            top: 56.0,
            bottom: 88.0,
            columns: 1,
            reduced_motion: false,
        }
    }

    #[test]
    fn acceptance_sample_structure_anchors_code_skip_and_search() {
        let dir = temp_dir("sample");
        let md_path = dir.join("第一讲.MD");
        fs::write(&md_path, ACCEPTANCE_SAMPLE).unwrap();

        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let summary = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
        assert_eq!(summary.format, BookFormat::Markdown);
        assert_eq!(summary.title, "阅读方法");
        assert!(summary.authors.is_empty());
        assert_eq!(summary.id, book::markdown_book_id(ACCEPTANCE_SAMPLE.as_bytes()));

        let detail = core.book(summary.id.clone()).unwrap();
        assert_eq!(detail.sections.len(), 1);
        assert_eq!(detail.toc.len(), 3);
        assert_eq!(
            detail.toc.iter().map(|t| (t.title.as_str(), t.depth, t.section, t.anchor.as_deref())).collect::<Vec<_>>(),
            vec![
                ("阅读方法", 0, 0, Some("md-h-阅读方法")),
                ("练习", 1, 0, Some("md-h-练习")),
                ("练习", 1, 0, Some("md-h-练习-1")),
            ]
        );
        // Every TOC item carries its heading's exact starting sentence index.
        assert!(detail.toc.iter().all(|t| t.sentence.is_some()));
        assert!(detail.toc[0].sentence < detail.toc[1].sentence);
        assert!(detail.toc[1].sentence < detail.toc[2].sentence);

        let html = core.section_document(summary.id.clone(), 0, geom()).unwrap();
        assert!(html.contains(r#"<body class="yy-md">"#), "{html}");
        assert!(html.contains(r##"data-yy-target="0#md-h-练习""##), "{html}");
        assert!(html.contains(r##"data-yy-target="0#md-h-练习-1""##), "{html}");
        assert!(html.contains(r#"data-yy-external="https://example.org/notes""#), "{html}");
        assert!(html.contains(r#"<h1 id="md-h-阅读方法">"#), "{html}");
        assert!(html.contains(r#"<h2 id="md-h-练习">"#), "{html}");
        assert!(html.contains(r#"<h2 id="md-h-练习-1">"#), "{html}");
        assert!(html.contains(r#"<pre class="yy-md-code" data-lang="text">"#), "{html}");
        assert!(html.contains("<strong>"), "{html}");
        assert!(html.contains("重点📖"), "{html}");
        // Raw code indentation preserved in DOM.
        assert!(html.contains(">  x  =  42</span>\n<span"), "{html}");

        let sentences = core.sentences(summary.id.clone(), 0).unwrap();
        let spoken = core.spoken_sentences(summary.id.clone(), 0).unwrap();
        assert_eq!(sentences.len(), spoken.len());
        // Code lines are present in `sentences` (for search & highlights) and skipped in `spoken_sentences`.
        let code_idx_1 = sentences.iter().position(|s| s == "  x  =  42").expect("code line 1");
        let code_idx_2 = sentences.iter().position(|s| s == "# 这行属于代码").expect("code line 2");
        assert_eq!(code_idx_2, code_idx_1 + 1);
        assert_eq!(spoken[code_idx_1], "");
        assert_eq!(spoken[code_idx_2], "");
        assert_eq!(
            detail.sections[0].speech_skip,
            vec![book::SentenceRange { start: code_idx_1 as u32, end: (code_idx_2 + 1) as u32 }]
        );
        assert!(spoken.iter().any(|s| s.contains("参考资料")));
        assert!(spoken.iter().any(|s| s.contains("继续朗读这一句")));

        // Search hits both emoji prose and code literal.
        let emoji_hits = core.search_book(summary.id.clone(), "重点📖".into()).unwrap();
        assert_eq!(emoji_hits.len(), 1);
        let code_hits = core.search_book(summary.id.clone(), "42".into()).unwrap();
        assert_eq!(code_hits.len(), 1);
        assert_eq!(code_hits[0].sentence as usize, code_idx_1);

        // Re-importing with another filename deduplicates to the exact same ID.
        let renamed = dir.join("重命名.markdown");
        fs::write(&renamed, ACCEPTANCE_SAMPLE).unwrap();
        let again = core.import_book(renamed.to_string_lossy().into_owned()).unwrap();
        assert_eq!(again.id, summary.id);

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn detection_rules_and_title_fallbacks() {
        let dir = temp_dir("detect");
        let books = dir.join("books");
        fs::create_dir_all(&books).unwrap();

        // Plain .txt starting with `#` stays TXT.
        let txt_file = dir.join("notes.txt");
        fs::write(&txt_file, "# Not Markdown\n\nPlain text paragraph.\n").unwrap();
        assert_eq!(book::import(&books, &txt_file).unwrap().format, Format::Txt);

        // README.md directly selected is imported as Markdown.
        let readme = dir.join("README.md");
        fs::write(&readme, "\n\n# Project Guide\n\nHello world.\n").unwrap();
        let m = book::import(&books, &readme).unwrap();
        assert_eq!(m.format, Format::Markdown);
        assert_eq!(m.title, "Project Guide");

        // No leading H1 -> filename stem is used as title.
        let no_h1 = dir.join("学习笔记.markdown");
        fs::write(&no_h1, "开篇直接正文，没有一级标题。\n\n## 小节\n\n内容。\n").unwrap();
        let m2 = book::import(&books, &no_h1).unwrap();
        assert_eq!(m2.format, Format::Markdown);
        assert_eq!(m2.title, "学习笔记");

        // Setext H1 is recognized for title.
        let setext = dir.join("setext.md");
        fs::write(&setext, "Setext Title\n============\n\nBody.\n").unwrap();
        assert_eq!(book::import(&books, &setext).unwrap().title, "Setext Title");

        // Valid PDF named .md stays PDF.
        let pdf_as_md = dir.join("actually.md");
        fs::write(&pdf_as_md, b"%PDF-1.7\n% body\n%%EOF\n").unwrap();
        assert_eq!(book::import(&books, &pdf_as_md).unwrap().format, Format::Pdf);

        // Empty and whitespace-only .md fail with CoreError::Empty.
        let empty = dir.join("empty.md");
        fs::write(&empty, b"").unwrap();
        assert!(matches!(book::import(&books, &empty), Err(CoreError::Empty)));
        let ws = dir.join("ws.md");
        fs::write(&ws, "   \n\t\r\n  ").unwrap();
        assert!(matches!(book::import(&books, &ws), Err(CoreError::Empty)));

        // Binary NUL file named .md fails with BadBook("unreadable").
        let bin = dir.join("bad.md");
        fs::write(&bin, b"\x7fELF\x00\x01\x02\x03").unwrap();
        assert!(matches!(book::import(&books, &bin), Err(CoreError::BadBook { .. })));

        // GBK encoded .md decodes cleanly via txt::decode.
        let (gbk, _, _) = encoding_rs::GBK.encode("# 中文标题\n\n这是 GBK 编码的正文。\n");
        let gbk_md = dir.join("gbk.md");
        fs::write(&gbk_md, &gbk).unwrap();
        let gm = book::import(&books, &gbk_md).unwrap();
        assert_eq!(gm.format, Format::Markdown);
        assert_eq!(gm.title, "中文标题");

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn toc_hierarchy_jump_levels_nested_headings_and_url_encoded_anchors() {
        let dir = temp_dir("toc");
        let books = dir.join("books");
        fs::create_dir_all(&books).unwrap();

        let src = "\
### 起步三级

> ## 引用里的示例标题

- ### 列表里的示例标题

# 一级标题

#### 跳到四级

## 回到二级

##### 再跳五级

## !!!

见[中文编码](#%E4%B8%80%E7%BA%A7%E6%A0%87%E9%A2%98)和[引用标题](#%E5%BC%95%E7%94%A8%E9%87%8C%E7%9A%84%E7%A4%BA%E4%BE%8B%E6%A0%87%E9%A2%98)和[跨文件](other.md)和[无效](#nope)。
";
        let path = dir.join("toc.md");
        fs::write(&path, src).unwrap();
        let m = book::import(&books, &path).unwrap();

        // Only top-level H1-H6 enter TOC; quote/list headings stay in body only.
        assert_eq!(
            m.toc.iter().map(|t| (t.title.as_str(), t.depth, t.anchor.as_deref())).collect::<Vec<_>>(),
            vec![
                ("起步三级", 0, Some("md-h-起步三级")),
                ("一级标题", 0, Some("md-h-一级标题")),
                ("跳到四级", 1, Some("md-h-跳到四级")),
                ("回到二级", 1, Some("md-h-回到二级")),
                ("再跳五级", 2, Some("md-h-再跳五级")),
                ("!!!", 1, Some("md-h-section")),
            ]
        );
        let html = book::section_html(&books.join(&m.id), 0).unwrap();
        assert!(html.contains(r##"data-yy-target="0#md-h-一级标题""##), "{html}");
        assert!(html.contains(r##"data-yy-target="0#md-h-引用里的示例标题""##), "{html}");
        // Cross-file and missing anchor links preserve visible text without clickable targets.
        assert!(html.contains("跨文件") && !html.contains("other.md"), "{html}");
        assert!(html.contains("无效") && !html.contains("#nope"), "{html}");

        // Document without any headings gets a single TOC entry named after the book.
        let untitled = dir.join("无标题随笔.md");
        fs::write(&untitled, "第一段话。\n\n第二段话。\n").unwrap();
        let m2 = book::import(&books, &untitled).unwrap();
        assert_eq!(m2.title, "无标题随笔");
        assert_eq!(m2.toc.len(), 1);
        assert_eq!((m2.toc[0].title.as_str(), m2.toc[0].depth, m2.toc[0].section, m2.toc[0].anchor.as_deref()), ("无标题随笔", 0, 0, None));

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn syntax_gfm_tables_tasks_softbreaks_raw_html_and_rules_preserve_code() {
        let dir = temp_dir("syntax");
        let md = "\
# 语法测试

第一行中文
第二行中文，English
word，以及显式换行  \n新行开始。

> 外层引用
> > 嵌套引用

3. 从三开始
4. 第四项

- [x] 已完成任务
- [ ] 待办任务

| 左对齐 | 居中 | 右对齐 |
| :--- | :---: | ---: |
| **粗体** | `a  b` | ~~删除~~ |

行内代码 `父亲，“测试”` 保持原样。

```rust
// 父亲，“测试”
  let x = 1;

  let y = 2;
```

```mermaid
graph TD
  A --> B
```

<script>alert('xss')</script>
内联 <span onclick=\"evil()\">原文</span> 保留。

数学 $E = mc^2$ 保留。
";
        let file = dir.join("syntax.md");
        fs::write(&file, md).unwrap();
        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(file.to_string_lossy().into_owned()).unwrap();
        let html = core.section_document(book.id.clone(), 0, geom()).unwrap();

        // SoftBreak CJK/English spacing & HardBreak.
        assert!(html.contains("第一行中文第二行中文，English word"), "{html}");
        assert!(html.contains("<br>"), "{html}");
        // Ordered list start attribute and readonly task list (not <input>).
        assert!(html.contains(r#"<ol start="3">"#), "{html}");
        assert!(html.contains(r#"class="yy-md-task""#) && !html.contains("<input"), "{html}");
        // Table structure and alignments.
        assert!(html.contains(r#"class="yy-md-table-wrap""#), "{html}");
        assert!(html.contains(r#"<th style="text-align: left">"#), "{html}");
        assert!(html.contains(r#"<th style="text-align: center">"#), "{html}");
        assert!(html.contains(r#"<th style="text-align: right">"#), "{html}");
        assert!(html.contains("<del>"), "{html}");
        // Raw HTML escaped as literal text, never active script/onclick.
        assert!(html.contains("&lt;script&gt;alert('xss')&lt;/script&gt;"), "{html}");
        assert!(!html.contains("<script>alert"), "{html}");
        assert!(!html.contains("<span onclick="), "{html}");
        assert!(html.contains(r#"&lt;span onclick="evil()"&gt;"#), "{html}");
        // Mermaid kept as code block; math text preserved.
        assert!(html.contains(r#"data-lang="mermaid""#), "{html}");
        assert!(html.contains("$E = mc^2$"), "{html}");
        // No punctuation compression inside inline or block code.
        assert!(!html.contains(r#"<code>父亲<span class="pz-r">"#), "{html}");
        assert!(!html.contains(r#"// 父亲<span class="pz-r">"#), "{html}");
        // Blank line inside code block preserved in DOM.
        assert!(html.contains("  let x = 1;</span>\n\n<span"), "{html}");

        // Replace rule & zhconv must NOT modify inline code or block code literals!
        core.save_replace_rule(ReplaceRule {
            id: String::new(),
            book: Some(book.id.clone()),
            find: "父亲".into(),
            replace: "爸爸".into(),
            regex: false,
            speech_only: false,
            enabled: true,
            order: 0.0,
        })
        .unwrap();
        core.set_book_script(book.id.clone(), Some(Script::Traditional)).unwrap();

        let rendered = core.section_document(book.id.clone(), 0, geom()).unwrap();
        // Prose converted to Traditional ("语法测试" -> "語法測試"), while inline & block code keep exact "父亲".
        assert!(rendered.contains("語法測試"), "{rendered}");
        assert!(rendered.contains("<code><span class=\"s\" data-s=\""), "{rendered}");
        assert!(rendered.contains("父亲，“测试”"), "inline code must remain verbatim: {rendered}");
        assert!(rendered.contains("// 父亲，“测试”"), "block code must remain verbatim: {rendered}");
        let sents = core.sentences(book.id.clone(), 0).unwrap();
        assert!(sents.iter().any(|s| s == "// 父亲，“测试”"));

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn code_only_markdown_has_zero_listen_minutes_and_no_spoken_sections() {
        let dir = temp_dir("code-only");
        let file = dir.join("snippet.md");
        fs::write(&file, "```py\ndef hello():\n    return 42\n```\n").unwrap();
        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let book = core.import_book(file.to_string_lossy().into_owned()).unwrap();
        assert_eq!(book.format, BookFormat::Markdown);
        assert_eq!(book.listen_minutes, 0);
        assert!(book.read_minutes >= 1);
        assert_eq!(core.next_section(book.id.clone(), 0, true).unwrap(), None);
        let sents = core.sentences(book.id.clone(), 0).unwrap();
        let spoken = core.spoken_sentences(book.id.clone(), 0).unwrap();
        assert_eq!(sents, vec!["def hello():", "    return 42"]);
        assert_eq!(spoken, vec!["", ""]);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn images_embedded_authorized_symlink_guard_enrichment_and_rebuild() {
        let dir = temp_dir("images");
        let folder = dir.join("course");
        let outside = dir.join("secret");
        fs::create_dir_all(folder.join("img")).unwrap();
        fs::create_dir_all(&outside).unwrap();
        fs::write(folder.join("img/local.png"), TINY_PNG).unwrap();
        fs::write(folder.join("img/pic.jpg"), TINY_JPEG).unwrap();
        fs::write(folder.join("img/pic.webp"), TINY_WEBP).unwrap();
        fs::write(outside.join("leak.png"), TINY_PNG).unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(outside.join("leak.png"), folder.join("img/escape.png")).unwrap();

        let png_b64 = base64::engine::general_purpose::STANDARD.encode(TINY_PNG);
        let md = format!(
            "\
# 图文测试

前一句。

![内嵌图](data:image/png;base64,{png_b64})

![相对图](img/local.png)

![越权图](../secret/leak.png)

![符号链接图](img/escape.png)

![网络图](https://example.org/pic.png)

![缺失图](img/missing.png)

后一句。
"
        );
        let md_path = folder.join("doc.md");
        fs::write(&md_path, &md).unwrap();

        let core = YuyueCore::open(dir.join("lib").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();

        // 1. Single-file import (no resource_dir): embedded PNG works, relative images degrade safely.
        let single = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
        let sents_before = core.sentences(single.id.clone(), 0).unwrap();
        let html_single = core.section_document(single.id.clone(), 0, geom()).unwrap();
        assert!(html_single.contains(r#"<img src="../r/md-"#), "{html_single}");
        assert!(html_single.contains(r#"class="yy-md-img-fallback""#), "{html_single}");
        assert!(html_single.contains(r#"class="yy-md-net-img""#), "{html_single}");
        assert!(html_single.contains(r#"data-yy-external="https://example.org/pic.png""#), "{html_single}");
        assert!(!html_single.contains(r#"<img src="https://example.org/pic.png""#), "{html_single}");

        // 2. Folder re-import with authorized `folder`: enriches missing relative image, keeps same ID & sentence indices!
        let enriched = core
            .import_book_in_dir(
                md_path.to_string_lossy().into_owned(),
                folder.to_string_lossy().into_owned(),
            )
            .unwrap();
        assert_eq!(enriched.id, single.id);
        let sents_after = core.sentences(enriched.id.clone(), 0).unwrap();
        assert_eq!(sents_before, sents_after, "sentence indices must stay identical when images load");
        let html_enriched = core.section_document(enriched.id.clone(), 0, geom()).unwrap();
        // Relative local.png is now ingested; ../secret/leak.png and symlink escape remain blocked!
        assert!(html_enriched.contains(r#"alt="相对图""#), "{html_enriched}");
        assert!(!html_enriched.contains("leak.png"), "{html_enriched}");
        assert!(html_enriched.contains("越权图") && html_enriched.contains("符号链接图"), "{html_enriched}");

        // 3. Remove source folder and rebuild: already-ingested images stay intact!
        fs::remove_dir_all(&folder).unwrap();
        let rebuilt = book::reimport(&dir.join("lib/books"), &enriched.id, None).unwrap();
        assert_eq!(rebuilt.id, enriched.id);
        let html_rebuilt = book::section_html(&dir.join("lib/books").join(&enriched.id), 0).unwrap();
        assert!(html_rebuilt.contains(r#"alt="相对图""#), "{html_rebuilt}");

        // 4. Snapshot roundtrip with files preserves book and ingested resources.
        let snap = dir.join("backup.yuyue");
        core.make_snapshot(
            snap.to_string_lossy().into_owned(),
            SnapshotParts { progress: true, notes: true, words: true, settings: true, files: true },
        )
        .unwrap();
        let core2 = YuyueCore::open(dir.join("lib2").to_string_lossy().into_owned(), "iPad".into(), "ios".into()).unwrap();
        core2.restore_snapshot(snap.to_string_lossy().into_owned(), false).unwrap();
        let restored = core2.books().unwrap();
        assert_eq!(restored.len(), 1);
        assert_eq!(restored[0].format, BookFormat::Markdown);
        assert!(restored[0].available);
        assert!(core2.section_document(restored[0].id.clone(), 0, geom()).unwrap().contains(r#"alt="相对图""#));

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn legacy_txt_coexistence_notice_sync_and_concurrent_import() {
        let dir = temp_dir("coexist");
        let txt_path = dir.join("article.txt");
        let md_path = dir.join("article.md");
        fs::write(&txt_path, ACCEPTANCE_SAMPLE).unwrap();
        fs::write(&md_path, ACCEPTANCE_SAMPLE).unwrap();

        let core = YuyueCore::open(dir.join("lib-a").to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        // Legacy user already had the file imported as TXT with a highlight.
        let legacy = core.import_book(txt_path.to_string_lossy().into_owned()).unwrap();
        assert_eq!(legacy.format, BookFormat::Txt);
        core.add_mark(
            legacy.id.clone(),
            0,
            crate::notes::TextPoint { sentence: 0, offset: 0 },
            crate::notes::TextPoint { sentence: 0, offset: 2 },
            "阅读".into(),
            MarkStyle::Yellow,
            Some("旧笔记".into()),
        )
        .unwrap();

        // Now user actively imports identical bytes as Markdown.
        let md = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
        assert_eq!(md.format, BookFormat::Markdown);
        assert_ne!(md.id, legacy.id);
        let notice = core.take_import_notice(md.id.clone());
        assert_eq!(notice.as_deref(), Some("已添加 Markdown 版，原 TXT 版及笔记已保留"));
        // Consumed once, and re-importing does not fire the notice again.
        assert_eq!(core.take_import_notice(md.id.clone()), None);
        let _ = core.import_book(md_path.to_string_lossy().into_owned()).unwrap();
        assert_eq!(core.take_import_notice(md.id.clone()), None);

        // Old TXT marks intact; both books coexist.
        assert_eq!(core.books().unwrap().len(), 2);
        assert_eq!(core.marks(legacy.id.clone()).unwrap().len(), 1);
        assert!(core.marks(md.id.clone()).unwrap().is_empty());

        // Sync to a second device without local files yet: summary reports Markdown & unavailable!
        let core_b = YuyueCore::open(dir.join("lib-b").to_string_lossy().into_owned(), "iPhone".into(), "ios".into()).unwrap();
        let changes = core.export_changes("{}".into()).unwrap();
        assert!(core_b.import_changes(changes).unwrap() > 0);
        let synced_md = core_b.books().unwrap().into_iter().find(|b| b.id == md.id).unwrap();
        assert_eq!(synced_md.format, BookFormat::Markdown);
        assert!(!synced_md.available);

        // Concurrent imports of the same Markdown file succeed cleanly without leftover staging dirs.
        let conc_dir = dir.join("conc-books");
        fs::create_dir_all(&conc_dir).unwrap();
        let handles: Vec<_> = (0..4)
            .map(|_| {
                let b = conc_dir.clone();
                let p = md_path.clone();
                std::thread::spawn(move || book::import(&b, &p))
            })
            .collect();
        let ids: HashSet<String> = handles.into_iter().map(|h| h.join().unwrap().unwrap().id).collect();
        assert_eq!(ids.len(), 1);
        let entries: Vec<_> = fs::read_dir(&conc_dir).unwrap().flatten().collect();
        assert_eq!(entries.len(), 1, "no leftover staging directories");

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn splits_long_100k_char_markdown_and_resolves_cross_section_anchors() {
        let dir = temp_dir("long");
        let mut doc = String::from("# 十万字长文测试\n\n跳到[末节标题](#末节标题)。\n\n");
        let para = "这是一段用于测试十万字中英混排长文档性能与物理分段的自然段落，containing English words and punctuation，确保每一节边界都落在完整块之间。\n\n";
        for i in 1..=10 {
            doc.push_str(&format!("## 第 {i} 部分\n\n"));
            for _ in 0..140 {
                doc.push_str(para);
            }
        }
        doc.push_str("## 末节标题\n\n这是最后一节的正文。\n");
        assert!(doc.chars().count() > 100_000);

        let file = dir.join("long.md");
        fs::write(&file, &doc).unwrap();
        let books = dir.join("books");
        fs::create_dir_all(&books).unwrap();

        let t0 = std::time::Instant::now();
        let m = book::import(&books, &file).unwrap();
        let elapsed = t0.elapsed();
        assert!(m.sections.len() >= 3, "expected >= 3 physical sections, got {}", m.sections.len());
        assert!(!m.sections[0].continued);
        assert!(m.sections[1..].iter().all(|s| s.continued));
        // TOC has exactly 12 real headings (1 H1 + 10 H2 + 1 final H2), zero synthetic continuation items.
        assert_eq!(m.toc.len(), 12);
        let last_toc = m.toc.last().unwrap();
        assert_eq!(last_toc.title, "末节标题");
        assert!(last_toc.section >= 2);
        // Link in section 0 points directly to final section + anchor!
        let html0 = book::section_html(&books.join(&m.id), 0).unwrap();
        let expected_target = format!(r##"data-yy-target="{}#md-h-末节标题""##, last_toc.section);
        assert!(html0.contains(&expected_target), "missing {expected_target}");
        // Sanity check performance (should easily finish well under a couple seconds even in debug mode).
        eprintln!("100k-char Markdown import: {} sections, {} chars, {:?}", m.sections.len(), doc.chars().count(), elapsed);

        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn fixed_cross_language_markdown_id_vector() {
        // Canonical vector shared across Rust, Swift, Kotlin, and C# conformance tests.
        let bytes = ACCEPTANCE_SAMPLE.as_bytes();
        let md_id = book::markdown_book_id(bytes);
        let raw_id = book::book_id(bytes);
        assert_eq!(md_id.len(), 32);
        assert_ne!(md_id, raw_id);
        // Deterministic manual verification against BLAKE3("yuyue:markdown:v1\0" || bytes).
        let mut h = blake3::Hasher::new();
        h.update(b"yuyue:markdown:v1\0");
        h.update(bytes);
        assert_eq!(md_id, &h.finalize().to_hex()[..32]);
    }
}
