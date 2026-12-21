//! Structural representation of book sections for Book Companion:
//! - Extracts per-sentence block metadata (paragraphs, headings, quotes, list items, fenced code
//!   blocks, and HTML tables) plus sparse inline emphasis runs (`**bold**`, `*italic*`, `` `code` ``,
//!   `~~strike~~`) directly from stored section HTML (`s/{n}.html`) at zero LLM cost.
//! - Formats any strictly authorized `TextSpan` into clean, LLM-friendly Markdown while preserving
//!   exact single-paragraph plain-text fidelity and zero leakage outside the span.
//! - Builds spoiler-safe, zero-LLM-cost section skeletons (authorized subheadings, local high-signal
//!   keywords, authorized highlight counts, and compact `<book_outline>` navigation).

use std::collections::{BTreeMap, HashMap, HashSet};

use crate::companion::coverage::{BookTextSnapshot, safe_section_label};
use crate::companion::span::{
    TextSpan, clamp_span, clamp_utf16_start, full_section_span, sentence_span, slice_span,
    span_char_count, span_contains_span, utf16_len, utf16_to_byte_range,
};
use crate::dom::{Element, Node, parse_markup};
use crate::notes::Mark;

/// Column alignment extracted from `<th/td style="text-align: ...">` or `align="..."`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum TableAlign {
    #[default]
    None,
    Left,
    Center,
    Right,
}

/// Cell coordinates inside an HTML `<table>`, attached strictly per sentence.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct TableCellMeta {
    pub table_id: u32,
    pub row_idx: u16,
    pub col_idx: u16,
    pub is_header: bool,
    pub align: TableAlign,
}

/// Semantic block type of a sentence extracted from `s/{n}.html`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum BlockKind {
    Paragraph,
    Heading(u8),
    Quote,
    ListItem,
    Code,
    TableCell(TableCellMeta),
}

/// Block membership metadata for a single sentence index `data-s`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct SentenceBlock {
    pub block_id: u32,
    pub kind: BlockKind,
    /// True if this sentence is the first non-empty sentence inside its block.
    pub is_block_start: bool,
}

/// Bitmask of inline Markdown emphasis styles extracted from HTML inline tags.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct InlineStyle(u8);

impl InlineStyle {
    pub(crate) const NONE: Self = Self(0);
    pub(crate) const BOLD: Self = Self(1 << 0);
    pub(crate) const ITALIC: Self = Self(1 << 1);
    pub(crate) const CODE: Self = Self(1 << 2);
    pub(crate) const STRIKE: Self = Self(1 << 3);

    fn is_empty(self) -> bool {
        self.0 == 0
    }

    fn union(self, other: Self) -> Self {
        Self(self.0 | other.0)
    }

    fn intersection(self, other: Self) -> Self {
        Self(self.0 & other.0)
    }

    fn without(self, other: Self) -> Self {
        Self(self.0 & !other.0)
    }

    fn contains(self, flag: Self) -> bool {
        (self.0 & flag.0) == flag.0
    }
}

/// Styled UTF-16 sub-range inside a single sentence (`[start_u16, end_u16)`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct InlineRun {
    pub start_u16: u32,
    pub end_u16: u32,
    pub style: InlineStyle,
}

/// Extracted structural metadata for one book section (aligned 1:1 with `sentences`).
/// Sparse maps keep plain `.txt` books at zero extra allocation overhead.
#[derive(Clone, Debug, Default)]
pub(crate) struct SectionStructure {
    pub blocks: Vec<SentenceBlock>,
    /// Sparse map `sentence_idx -> sorted non-overlapping inline style runs`.
    pub inline_runs: HashMap<u32, Vec<InlineRun>>,
    /// Optional code-fence language (`data-lang` / `language-*`) keyed by `block_id`.
    pub code_langs: HashMap<u32, String>,
}

/// Lightweight, spoiler-safe structural skeleton for one authorized section.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SectionSkeleton {
    pub section: u32,
    pub label: String,
    pub full: bool,
    pub read_chars: u32,
    pub is_current: bool,
    pub subheadings: Vec<String>,
    pub keywords: Vec<String>,
    pub mark_count: u32,
    pub thought_count: u32,
    /// Optional spoiler-verified chapter summary ("人话梗概") saved by the reader/LLM.
    pub summary: Option<String>,
}

#[derive(Default)]
struct InlineBuilder {
    prev_char: Option<char>,
    prev_style: InlineStyle,
    pending_space: bool,
    cur_u16: u32,
    runs: Vec<InlineRun>,
}

impl InlineBuilder {
    fn push_whitespace(&mut self) {
        if self.prev_char.is_some() {
            self.pending_space = true;
        }
    }

    fn push_text(&mut self, text: &str, style: InlineStyle) {
        for c in text.chars() {
            if c.is_whitespace() && c != '\u{3000}' {
                self.push_whitespace();
                continue;
            }
            if self.pending_space {
                if let Some(prev) = self.prev_char {
                    if !crate::text::joins_without_space(prev, c) {
                        let space_style = self.prev_style.intersection(style);
                        self.push_unit(1, space_style);
                    }
                }
                self.pending_space = false;
            }
            let u16_len = c.len_utf16() as u32;
            self.push_unit(u16_len, style);
            self.prev_char = Some(c);
            self.prev_style = style;
        }
    }

    fn push_unit(&mut self, len: u32, style: InlineStyle) {
        let start = self.cur_u16;
        let end = start + len;
        self.cur_u16 = end;
        if !style.is_empty() {
            if let Some(last) = self.runs.last_mut() {
                if last.style == style && last.end_u16 == start {
                    last.end_u16 = end;
                    return;
                }
            }
            self.runs.push(InlineRun { start_u16: start, end_u16: end, style });
        }
    }
}

struct WalkState<'a> {
    next_block_id: u32,
    seen_blocks: HashSet<u32>,
    out: Vec<Option<SentenceBlock>>,
    inline_builders: HashMap<usize, InlineBuilder>,
    code_langs: HashMap<u32, String>,
    sentences: &'a [String],
    track_inline: bool,
}

fn html_might_have_inline_tags(html: &str) -> bool {
    let lower = html.to_ascii_lowercase();
    const TAGS: &[&str] = &[
        "<strong", "<b>", "<b ", "<em", "<i>", "<i ", "<code", "<kbd", "<samp", "<tt", "<del",
        "<s>", "<s ", "<strike",
    ];
    TAGS.iter().any(|t| lower.contains(t))
}

#[derive(Clone, Copy)]
struct WalkCtx {
    block_id: u32,
    kind: BlockKind,
    inline_style: InlineStyle,
    table_id: Option<u32>,
    row_idx: u16,
    in_thead: bool,
}

/// Extracts per-sentence block metadata, table cell coordinates, code-block languages, and
/// verified inline emphasis runs from a section HTML body fragment (`s/{n}.html`).
pub(crate) fn extract_section_structure(html: &str, sentences: &[String]) -> SectionStructure {
    let sentence_count = sentences.len();
    if sentence_count == 0 || html.trim().is_empty() {
        return SectionStructure::default();
    }
    let wrapped = format!("<html><body>{html}</body></html>");
    let root = parse_markup(&wrapped);

    let mut state = WalkState {
        next_block_id: 1,
        seen_blocks: HashSet::new(),
        out: vec![None; sentence_count],
        inline_builders: HashMap::new(),
        code_langs: HashMap::new(),
        sentences,
        track_inline: html_might_have_inline_tags(html),
    };

    let root_ctx = WalkCtx {
        block_id: 0,
        kind: BlockKind::Paragraph,
        inline_style: InlineStyle::NONE,
        table_id: None,
        row_idx: 0,
        in_thead: false,
    };
    walk_blocks(&root, root_ctx, None, None, &mut state);

    // Fill any unmapped sentences safely as sequential standalone paragraphs.
    let mut fallback_block = state.next_block_id;
    let blocks: Vec<SentenceBlock> = state
        .out
        .into_iter()
        .map(|slot| {
            slot.unwrap_or_else(|| {
                fallback_block += 1;
                SentenceBlock {
                    block_id: fallback_block,
                    kind: BlockKind::Paragraph,
                    is_block_start: true,
                }
            })
        })
        .collect();

    // Retain inline runs ONLY when the HTML-reconstructed UTF-16 length matches the active visual
    // sentence exactly (guards against length-changing replace rules misaligning `**` / `` ` ``).
    let mut inline_runs: HashMap<u32, Vec<InlineRun>> = HashMap::new();
    for (idx, builder) in state.inline_builders {
        if builder.runs.is_empty() {
            continue;
        }
        if let Some(sent) = sentences.get(idx) {
            if builder.cur_u16 == utf16_len(sent) {
                inline_runs.insert(idx as u32, builder.runs);
            }
        }
    }

    SectionStructure {
        blocks,
        inline_runs,
        code_langs: state.code_langs,
    }
}

fn is_excluded_node(el: &Element) -> bool {
    matches!(el.name.as_str(), "rt" | "rp" | "img" | "svg" | "math" | "picture")
        || el.has_class("yy-noteref")
        || el.has_class("yy-meta")
        || el.has_class("yy-footnote")
        || el.has_class("yy-md-task")
        || el.has_class("yy-md-img-fallback")
        || el.has_class("yy-md-net-img")
}

fn inline_style_for(el: &Element) -> InlineStyle {
    if el.ns != crate::dom::Ns::Html {
        return InlineStyle::NONE;
    }
    match el.name.as_str() {
        "strong" | "b" => InlineStyle::BOLD,
        "em" | "i" => InlineStyle::ITALIC,
        "code" | "kbd" | "samp" | "tt" => InlineStyle::CODE,
        "del" | "s" | "strike" => InlineStyle::STRIKE,
        _ => InlineStyle::NONE,
    }
}

fn parse_table_align(el: &Element) -> TableAlign {
    if let Some(style) = el.attr("style") {
        let lower = style.to_ascii_lowercase();
        if let Some(pos) = lower.find("text-align") {
            let after = &lower[pos + "text-align".len()..];
            if let Some(colon) = after.find(':') {
                let val = after[colon + 1..].split(';').next().unwrap_or("").trim();
                match val {
                    "left" | "start" => return TableAlign::Left,
                    "center" => return TableAlign::Center,
                    "right" | "end" => return TableAlign::Right,
                    _ => {}
                }
            }
        }
    }
    if let Some(align) = el.attr("align") {
        match align.trim().to_ascii_lowercase().as_str() {
            "left" => return TableAlign::Left,
            "center" => return TableAlign::Center,
            "right" => return TableAlign::Right,
            _ => {}
        }
    }
    TableAlign::None
}

fn extract_code_lang(pre: &Element) -> Option<String> {
    let raw = pre.attr("data-lang").map(str::to_string).or_else(|| {
        pre.children.iter().find_map(|child| {
            if let Node::Element(c) = child {
                if c.is("code") {
                    if let Some(cls) = c.attr("class") {
                        for tok in cls.split_whitespace() {
                            if let Some(lang) = tok.strip_prefix("language-").or_else(|| tok.strip_prefix("lang-")) {
                                return Some(lang.to_string());
                            }
                        }
                    }
                }
            }
            None
        })
    })?;
    let clean: String = raw
        .trim()
        .to_ascii_lowercase()
        .chars()
        .take(24)
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '#' | '-' | '_' | '.'))
        .collect();
    if clean.is_empty() || matches!(clean.as_str(), "text" | "plain" | "plaintext" | "txt") {
        None
    } else {
        Some(clean)
    }
}

fn collect_span_inline(nodes: &[Node], style: InlineStyle, builder: &mut InlineBuilder) {
    for node in nodes {
        match node {
            Node::Text(t) => builder.push_text(t, style),
            Node::Element(e) if e.is("br") => builder.push_whitespace(),
            Node::Element(e) if is_excluded_node(e) => {}
            Node::Element(e) => {
                let next_style = style.union(inline_style_for(e));
                collect_span_inline(&e.children, next_style, builder);
            }
        }
    }
}

fn walk_blocks(
    el: &Element,
    ctx: WalkCtx,
    mut row_counter: Option<&mut u16>,
    mut col_counter: Option<&mut u16>,
    state: &mut WalkState<'_>,
) {
    if el.ns == crate::dom::Ns::Html && is_excluded_node(el) {
        return;
    }

    // Sentence span: `<span class="s" data-s="N">` (may appear multiple times per sentence when
    // split across inline elements like `<em>` / `<strong>` / `<code>`).
    if el.is("span") {
        if let Some(raw_idx) = el.attr("data-s") {
            if let Ok(idx) = raw_idx.parse::<usize>() {
                if idx < state.out.len() {
                    if state.out[idx].is_none() {
                        let bid = if ctx.block_id != 0 {
                            ctx.block_id
                        } else {
                            let id = state.next_block_id;
                            state.next_block_id += 1;
                            id
                        };
                        let is_start = state.seen_blocks.insert(bid);
                        state.out[idx] = Some(SentenceBlock {
                            block_id: bid,
                            kind: ctx.kind,
                            is_block_start: is_start,
                        });
                    }
                    // Extract inline runs for non-code blocks only when the section has inline tags.
                    if state.track_inline && ctx.kind != BlockKind::Code && !state.sentences[idx].is_empty() {
                        let builder = state.inline_builders.entry(idx).or_default();
                        collect_span_inline(&el.children, ctx.inline_style, builder);
                    }
                }
                return;
            }
        }
    }

    // Handle HTML tables with dedicated row/col counters so columns stay aligned even across empty cells.
    if el.ns == crate::dom::Ns::Html {
        match el.name.as_str() {
            "table" => {
                let table_id = state.next_block_id;
                state.next_block_id += 1;
                let mut rows: u16 = 0;
                let next_ctx = WalkCtx {
                    block_id: ctx.block_id,
                    kind: ctx.kind,
                    inline_style: ctx.inline_style,
                    table_id: Some(table_id),
                    row_idx: 0,
                    in_thead: false,
                };
                for child in &el.children {
                    if let Node::Element(child_el) = child {
                        walk_blocks(child_el, next_ctx, Some(&mut rows), None, state);
                    }
                }
                return;
            }
            "thead" if ctx.table_id.is_some() => {
                let next_ctx = WalkCtx { in_thead: true, ..ctx };
                for child in &el.children {
                    if let Node::Element(child_el) = child {
                        walk_blocks(child_el, next_ctx, row_counter.as_deref_mut(), None, state);
                    }
                }
                return;
            }
            "tbody" | "tfoot" if ctx.table_id.is_some() => {
                let next_ctx = WalkCtx { in_thead: false, ..ctx };
                for child in &el.children {
                    if let Node::Element(child_el) = child {
                        walk_blocks(child_el, next_ctx, row_counter.as_deref_mut(), None, state);
                    }
                }
                return;
            }
            "tr" if ctx.table_id.is_some() => {
                let row_idx = if let Some(rc) = row_counter.as_deref_mut() {
                    let cur = *rc;
                    *rc = rc.saturating_add(1);
                    cur
                } else {
                    0
                };
                let mut cols: u16 = 0;
                let next_ctx = WalkCtx { row_idx, ..ctx };
                for child in &el.children {
                    if let Node::Element(child_el) = child {
                        walk_blocks(child_el, next_ctx, None, Some(&mut cols), state);
                    }
                }
                return;
            }
            "th" | "td" => {
                if let Some(table_id) = ctx.table_id {
                    let col_idx = if let Some(cc) = col_counter.as_deref_mut() {
                        let cur = *cc;
                        let span = el
                            .attr("colspan")
                            .and_then(|s| s.trim().parse::<u16>().ok())
                            .unwrap_or(1)
                            .clamp(1, 16);
                        *cc = cc.saturating_add(span);
                        cur
                    } else {
                        0
                    };
                    let bid = state.next_block_id;
                    state.next_block_id += 1;
                    let meta = TableCellMeta {
                        table_id,
                        row_idx: ctx.row_idx,
                        col_idx,
                        is_header: el.is("th") || ctx.in_thead,
                        align: parse_table_align(el),
                    };
                    let next_ctx = WalkCtx {
                        block_id: bid,
                        kind: BlockKind::TableCell(meta),
                        inline_style: ctx.inline_style,
                        table_id: Some(table_id),
                        row_idx: ctx.row_idx,
                        in_thead: ctx.in_thead,
                    };
                    for child in &el.children {
                        if let Node::Element(child_el) = child {
                            walk_blocks(child_el, next_ctx, None, None, state);
                        }
                    }
                    return;
                }
            }
            _ => {}
        }
    }

    let (block_id, kind) = if let Some(new_kind) = block_kind_for(el, ctx.kind) {
        let id = state.next_block_id;
        state.next_block_id += 1;
        if new_kind == BlockKind::Code {
            if let Some(lang) = extract_code_lang(el) {
                state.code_langs.insert(id, lang);
            }
        }
        (id, new_kind)
    } else {
        (ctx.block_id, ctx.kind)
    };

    let inline_style = if kind == BlockKind::Code {
        InlineStyle::NONE
    } else {
        ctx.inline_style.union(inline_style_for(el))
    };

    let next_ctx = WalkCtx {
        block_id,
        kind,
        inline_style,
        ..ctx
    };

    for child in &el.children {
        if let Node::Element(child_el) = child {
            walk_blocks(
                child_el,
                next_ctx,
                row_counter.as_deref_mut(),
                col_counter.as_deref_mut(),
                state,
            );
        }
    }
}

fn block_kind_for(el: &Element, inherited: BlockKind) -> Option<BlockKind> {
    if el.ns != crate::dom::Ns::Html {
        return None;
    }
    match el.name.as_str() {
        "h1" => Some(BlockKind::Heading(1)),
        "h2" => Some(BlockKind::Heading(2)),
        "h3" => Some(BlockKind::Heading(3)),
        "h4" => Some(BlockKind::Heading(4)),
        "h5" => Some(BlockKind::Heading(5)),
        "h6" => Some(BlockKind::Heading(6)),
        "blockquote" => Some(match inherited {
            BlockKind::TableCell(meta) => BlockKind::TableCell(meta),
            _ => BlockKind::Quote,
        }),
        "li" => Some(match inherited {
            BlockKind::TableCell(meta) => BlockKind::TableCell(meta),
            _ => BlockKind::ListItem,
        }),
        "pre" => Some(match inherited {
            BlockKind::TableCell(meta) => BlockKind::TableCell(meta),
            _ => BlockKind::Code,
        }),
        "p" | "dt" | "dd" | "tr" | "figcaption" => Some(match inherited {
            BlockKind::Quote => BlockKind::Quote,
            BlockKind::ListItem => BlockKind::ListItem,
            BlockKind::Code => BlockKind::Code,
            BlockKind::TableCell(meta) => BlockKind::TableCell(meta),
            _ => BlockKind::Paragraph,
        }),
        "div" if el.has_class("yy-meta") => Some(BlockKind::Paragraph),
        _ => None,
    }
}

fn needs_inter_sentence_space(prev: &str, next: &str) -> bool {
    let Some(last_ch) = prev.chars().next_back() else { return false };
    let Some(first_ch) = next.chars().next() else { return false };
    if last_ch.is_whitespace() || first_ch.is_whitespace() {
        return false;
    }
    last_ch.is_ascii() && first_ch.is_ascii()
}

fn wrap_inline_markdown(core: &str, style: InlineStyle) -> String {
    let mut buf = if style.contains(InlineStyle::CODE) {
        if core.contains('`') {
            let pad = if core.starts_with('`') || core.ends_with('`') { " " } else { "" };
            format!("``{pad}{core}{pad}``")
        } else {
            format!("`{core}`")
        }
    } else {
        core.to_string()
    };
    if style.contains(InlineStyle::STRIKE) {
        buf = format!("~~{buf}~~");
    }
    match (style.contains(InlineStyle::BOLD), style.contains(InlineStyle::ITALIC)) {
        (true, true) => format!("***{buf}***"),
        (true, false) => format!("**{buf}**"),
        (false, true) => format!("*{buf}*"),
        (false, false) => buf,
    }
}

/// Applies strictly clipped inline emphasis runs to `sent` within UTF-16 range `[lo, hi)`.
fn format_inline_slice(
    sent: &str,
    lo: u32,
    hi: u32,
    runs: Option<&[InlineRun]>,
    is_heading: bool,
) -> Option<String> {
    let (b_start, b_end) = utf16_to_byte_range(sent, lo, hi)?;
    let raw = &sent[b_start..b_end];
    if raw.is_empty() {
        return None;
    }
    let Some(runs) = runs.filter(|r| !r.is_empty()) else {
        return Some(raw.to_string());
    };

    let mut out = String::with_capacity(raw.len() + 16);
    let mut cursor = lo;
    for run in runs {
        let r_lo = run.start_u16.max(lo);
        let r_hi = run.end_u16.min(hi);
        if r_lo >= r_hi {
            continue;
        }
        if r_lo > cursor {
            if let Some((ps, pe)) = utf16_to_byte_range(sent, cursor, r_lo) {
                out.push_str(&sent[ps..pe]);
            }
        }
        if let Some((rs, re)) = utf16_to_byte_range(sent, r_lo, r_hi) {
            let sub = &sent[rs..re];
            let eff_style = if is_heading {
                run.style.without(InlineStyle::BOLD)
            } else {
                run.style
            };
            if eff_style.is_empty() {
                out.push_str(sub);
            } else {
                let lead_len = sub.len() - sub.trim_start().len();
                let trimmed_start = &sub[lead_len..];
                let core = trimmed_start.trim_end();
                let trail = &trimmed_start[core.len()..];
                if core.is_empty() {
                    out.push_str(sub);
                } else {
                    out.push_str(&sub[..lead_len]);
                    out.push_str(&wrap_inline_markdown(core, eff_style));
                    out.push_str(trail);
                }
            }
        }
        cursor = r_hi;
    }
    if cursor < hi {
        if let Some((ps, pe)) = utf16_to_byte_range(sent, cursor, hi) {
            out.push_str(&sent[ps..pe]);
        }
    }
    Some(out)
}

struct PendingTableRow {
    is_header: bool,
    cells: BTreeMap<u16, (TableAlign, String)>,
}

struct PendingTable {
    table_id: u32,
    rows: BTreeMap<u16, PendingTableRow>,
}

impl PendingTable {
    fn new(table_id: u32) -> Self {
        Self { table_id, rows: BTreeMap::new() }
    }

    fn push_cell(&mut self, meta: TableCellMeta, text: &str) {
        let row = self.rows.entry(meta.row_idx).or_insert_with(|| PendingTableRow {
            is_header: meta.is_header,
            cells: BTreeMap::new(),
        });
        row.is_header |= meta.is_header;
        let entry = row.cells.entry(meta.col_idx).or_insert_with(|| (meta.align, String::new()));
        if entry.0 == TableAlign::None && meta.align != TableAlign::None {
            entry.0 = meta.align;
        }
        if !entry.1.is_empty() && needs_inter_sentence_space(&entry.1, text) {
            entry.1.push(' ');
        }
        entry.1.push_str(text);
    }

    fn flush(self, out: &mut String) {
        if self.rows.is_empty() {
            return;
        }
        let non_empty_cells: usize = self
            .rows
            .values()
            .flat_map(|r| r.cells.values())
            .filter(|(_, s)| !s.trim().is_empty())
            .count();
        if non_empty_cells == 0 {
            return;
        }
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        // Single-cell or sub-cell selection: keep clean without noisy single-cell table chrome.
        if self.rows.len() == 1 && non_empty_cells == 1 {
            if let Some((_, (_, text))) = self
                .rows
                .values()
                .next()
                .and_then(|r| r.cells.iter().find(|(_, (_, s))| !s.trim().is_empty()))
            {
                out.push_str(text);
            }
            return;
        }

        let max_col = self
            .rows
            .values()
            .flat_map(|r| r.cells.keys().copied())
            .max()
            .unwrap_or(0) as usize;
        let col_count = (max_col + 1).min(32);

        let mut col_aligns = vec![TableAlign::None; col_count];
        for row in self.rows.values() {
            for (&col, &(align, _)) in &row.cells {
                let c = col as usize;
                if c < col_count && col_aligns[c] == TableAlign::None && align != TableAlign::None {
                    col_aligns[c] = align;
                }
            }
        }

        let format_row = |cells: &BTreeMap<u16, (TableAlign, String)>| -> String {
            let mut line = String::from("|");
            for col in 0..col_count {
                let raw = cells.get(&(col as u16)).map(|(_, s)| s.as_str()).unwrap_or("");
                let escaped = raw.trim().replace('\n', " ").replace('|', "\\|");
                line.push(' ');
                line.push_str(&escaped);
                line.push_str(" |");
            }
            line
        };

        let sep_row = {
            let mut line = String::from("|");
            for align in &col_aligns {
                let token = match align {
                    TableAlign::Left => ":---",
                    TableAlign::Center => ":---:",
                    TableAlign::Right => "---:",
                    TableAlign::None => "---",
                };
                line.push(' ');
                line.push_str(token);
                line.push_str(" |");
            }
            line
        };

        let mut row_iter = self.rows.into_iter();
        let Some((first_idx, first_row)) = row_iter.next() else { return };
        if first_row.is_header || first_idx == 0 {
            out.push_str(&format_row(&first_row.cells));
            out.push('\n');
            out.push_str(&sep_row);
            for (_, row) in row_iter {
                out.push('\n');
                out.push_str(&format_row(&row.cells));
            }
        } else {
            // Partial mid-table slice starting after row 0 with no header row.
            let empty_header: BTreeMap<u16, (TableAlign, String)> = BTreeMap::new();
            out.push_str(&format_row(&empty_header));
            out.push('\n');
            out.push_str(&sep_row);
            out.push('\n');
            out.push_str(&format_row(&first_row.cells));
            for (_, row) in row_iter {
                out.push('\n');
                out.push_str(&format_row(&row.cells));
            }
        }
    }
}

struct PendingCode {
    block_id: u32,
    lines: Vec<String>,
    is_partial_single: bool,
}

impl PendingCode {
    fn flush(self, out: &mut String, code_langs: &HashMap<u32, String>) {
        if self.lines.is_empty() {
            return;
        }
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        if self.lines.len() == 1 && self.is_partial_single {
            out.push_str(&self.lines[0]);
            return;
        }
        let fence = if self.lines.iter().any(|l| l.contains("```")) { "````" } else { "```" };
        let lang = code_langs.get(&self.block_id).map(String::as_str).unwrap_or("");
        out.push_str(fence);
        out.push_str(lang);
        out.push('\n');
        out.push_str(&self.lines.join("\n"));
        out.push('\n');
        out.push_str(fence);
    }
}

/// Formats an authorized `TextSpan` into clean, LLM-friendly Markdown preserving paragraph breaks,
/// headings, quotes, list items, fenced code blocks, GFM tables, and inline emphasis — strictly
/// reading ONLY characters inside `span` (never touching any character outside `span`).
///
/// For any plain-text sub-span inside a single `Paragraph` block without inline emphasis tags,
/// the output is character-for-character identical to `slice_span(sentences, span)`.
pub(crate) fn format_span_markdown(
    sentences: &[String],
    structure: &SectionStructure,
    span: &TextSpan,
) -> String {
    let Some(clamped) = clamp_span(span.section, *span, sentences) else {
        return String::new();
    };
    if structure.blocks.len() != sentences.len() {
        return slice_span(sentences, &clamped);
    }

    let mut out = String::new();
    let mut prev_block: Option<SentenceBlock> = None;
    let mut pending_table: Option<PendingTable> = None;
    let mut pending_code: Option<PendingCode> = None;

    for s_idx in clamped.start.sentence..=clamped.end.sentence {
        let Some(sent) = sentences.get(s_idx as usize) else { break };
        let len_u16 = utf16_len(sent);
        if len_u16 == 0 {
            continue;
        }
        let lo = if s_idx == clamped.start.sentence {
            clamp_utf16_start(sent, clamped.start.offset)
        } else {
            0
        };
        let hi = if s_idx == clamped.end.sentence { clamped.end.offset } else { len_u16 };
        let meta = structure.blocks[s_idx as usize];
        let is_heading = matches!(meta.kind, BlockKind::Heading(_));
        let runs = if meta.kind == BlockKind::Code {
            None
        } else {
            structure.inline_runs.get(&s_idx).map(Vec::as_slice)
        };
        let Some(slice) = format_inline_slice(sent, lo, hi, runs, is_heading) else {
            continue;
        };

        // 1. Table cell run.
        if let BlockKind::TableCell(cell_meta) = meta.kind {
            if let Some(code) = pending_code.take() {
                code.flush(&mut out, &structure.code_langs);
            }
            if pending_table.as_ref().is_some_and(|t| t.table_id != cell_meta.table_id) {
                if let Some(tbl) = pending_table.take() {
                    tbl.flush(&mut out);
                }
            }
            let tbl = pending_table.get_or_insert_with(|| PendingTable::new(cell_meta.table_id));
            tbl.push_cell(cell_meta, &slice);
            prev_block = Some(meta);
            continue;
        }

        // Flush any open table before non-table content.
        let mut flushed_special = false;
        if let Some(tbl) = pending_table.take() {
            tbl.flush(&mut out);
            flushed_special = true;
        }

        // 2. Code block run.
        if meta.kind == BlockKind::Code {
            if pending_code.as_ref().is_some_and(|c| c.block_id != meta.block_id) {
                if let Some(code) = pending_code.take() {
                    code.flush(&mut out, &structure.code_langs);
                }
            }
            let is_partial = lo > 0 || hi < len_u16;
            match pending_code.as_mut() {
                Some(code) => {
                    code.lines.push(slice);
                    code.is_partial_single = false;
                }
                None => {
                    pending_code = Some(PendingCode {
                        block_id: meta.block_id,
                        lines: vec![slice],
                        is_partial_single: is_partial,
                    });
                }
            }
            prev_block = Some(meta);
            continue;
        }

        // Flush any open code block before normal prose.
        if let Some(code) = pending_code.take() {
            code.flush(&mut out, &structure.code_langs);
            flushed_special = true;
        }

        // 3. Normal prose / heading / quote / list item.
        let entered_new_block = flushed_special || prev_block.is_some_and(|pb| pb.block_id != meta.block_id);
        let at_block_origin = meta.is_block_start && lo == 0;

        if entered_new_block && !out.is_empty() {
            let prev_kind = if flushed_special { None } else { prev_block.map(|b| b.kind) };
            if matches!((prev_kind, meta.kind), (Some(BlockKind::ListItem), BlockKind::ListItem)) {
                out.push('\n');
            } else {
                out.push_str("\n\n");
            }
        } else if !out.is_empty() && needs_inter_sentence_space(&out, &slice) {
            out.push(' ');
        }

        if at_block_origin && (out.is_empty() || entered_new_block) {
            let trimmed = slice.trim_start();
            match meta.kind {
                BlockKind::Heading(level) => {
                    if !trimmed.starts_with('#') {
                        let hashes = level.clamp(1, 4) as usize;
                        for _ in 0..hashes {
                            out.push('#');
                        }
                        out.push(' ');
                    }
                }
                BlockKind::Quote => {
                    if !trimmed.starts_with('>') {
                        out.push_str("> ");
                    }
                }
                BlockKind::ListItem => {
                    if !trimmed.starts_with("- ") && !trimmed.starts_with("* ") {
                        out.push_str("- ");
                    }
                }
                BlockKind::Paragraph | BlockKind::Code | BlockKind::TableCell(_) => {}
            }
        }

        out.push_str(&slice);
        prev_block = Some(meta);
    }

    if let Some(tbl) = pending_table {
        tbl.flush(&mut out);
    }
    if let Some(code) = pending_code {
        code.flush(&mut out, &structure.code_langs);
    }

    out
}

fn span_covered_by_list(authorized: &[TextSpan], candidate: &TextSpan) -> bool {
    authorized.iter().any(|outer| span_contains_span(outer, candidate))
}

pub(crate) fn compact_norm(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

/// Returns the nearest authorized heading preceding `target_sentence` inside `section`,
/// strictly verifying that the heading's full span is authorized and differs from `section_label`.
pub(crate) fn authorized_subheading_for(
    text: &BookTextSnapshot,
    section: u32,
    authorized_spans: &[TextSpan],
    section_label: &str,
    target_sentence: u32,
) -> Option<String> {
    let sents = text.sentences.get(section as usize)?;
    let structure = text.section_structure(section as usize);
    let blocks = &structure.blocks;
    if blocks.len() != sents.len() {
        return None;
    }
    let label_norm = compact_norm(section_label);
    let start_idx = (target_sentence as usize).min(sents.len().saturating_sub(1));

    for idx in (0..=start_idx).rev() {
        if let BlockKind::Heading(_) = blocks[idx].kind {
            if !blocks[idx].is_block_start {
                continue;
            }
            let Some(h_span) = sentence_span(section, idx as u32, sents) else { continue };
            if !span_covered_by_list(authorized_spans, &h_span) {
                continue;
            }
            let raw = sents[idx].trim().trim_start_matches('#').trim();
            if raw.is_empty() || compact_norm(raw) == label_norm {
                continue;
            }
            return Some(truncate_chars(raw, 40));
        }
    }
    None
}

/// Extracts all authorized subheadings inside `section` (strictly excluding any heading not fully
/// inside `authorized_spans` and deduplicating against `section_label`).
pub(crate) fn extract_authorized_subheadings(
    text: &BookTextSnapshot,
    section: u32,
    authorized_spans: &[TextSpan],
    section_label: &str,
    max_items: usize,
) -> Vec<String> {
    let Some(sents) = text.sentences.get(section as usize) else { return Vec::new() };
    let structure = text.section_structure(section as usize);
    let blocks = &structure.blocks;
    if blocks.len() != sents.len() || authorized_spans.is_empty() {
        return Vec::new();
    }

    let label_norm = compact_norm(section_label);
    let mut seen = HashSet::new();
    seen.insert(label_norm);
    let mut out = Vec::new();

    for (idx, meta) in blocks.iter().enumerate() {
        if !matches!(meta.kind, BlockKind::Heading(_)) || !meta.is_block_start {
            continue;
        }
        let Some(h_span) = sentence_span(section, idx as u32, sents) else { continue };
        if !span_covered_by_list(authorized_spans, &h_span) {
            continue;
        }
        let raw = sents[idx].trim().trim_start_matches('#').trim();
        if raw.is_empty() {
            continue;
        }
        let norm = compact_norm(raw);
        if norm.is_empty() || !seen.insert(norm) {
            continue;
        }
        out.push(truncate_chars(raw, 36));
        if out.len() >= max_items {
            break;
        }
    }
    out
}

fn truncate_chars(s: &str, max_chars: usize) -> String {
    let mut chars = s.chars();
    let head: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        format!("{head}…")
    } else {
        head
    }
}

use crate::text::is_cjk;

fn is_cjk_stop_char(ch: char) -> bool {
    matches!(
        ch,
        '的' | '了' | '着' | '过' | '在' | '是' | '有' | '和' | '与' | '或' | '但' | '而' | '却'
            | '把' | '被' | '给' | '向' | '从' | '到' | '为' | '对' | '于' | '之' | '其' | '也'
            | '都' | '就' | '又' | '再' | '还' | '很' | '太' | '更' | '最' | '不' | '没' | '无'
            | '我' | '你' | '他' | '她' | '它' | '们' | '这' | '那' | '哪' | '谁' | '什' | '么'
            | '怎' | '吗' | '呢' | '吧' | '啊' | '呀' | '哦' | '嗯' | '以' | '及' | '等' | '中'
            | '上' | '下' | '里' | '内' | '外' | '前' | '后' | '来' | '去' | '说' | '道' | '问'
            | '答' | '看' | '听' | '想' | '觉' | '知' | '让' | '使' | '将' | '可' | '能' | '会'
            | '要' | '应' | '该' | '只' | '才' | '已' | '经' | '正' | '曾' | '一' | '个' | '两'
            | '三' | '几' | '些' | '每' | '各' | '某' | '此' | '彼' | '若' | '如' | '则' | '因'
            | '所' | '并' | '且' | '仍' | '便' | '即' | '亦' | '皆' | '惟' | '既'
            | '時' | '时' | '這' | '與' | '為' | '對' | '從' | '過' | '說' | '們' | '麼' | '沒'
            | '無' | '來' | '經' | '將' | '還' | '讓' | '給'
    )
}

fn is_latin_stopword(word: &str) -> bool {
    matches!(
        word,
        "the" | "and" | "that" | "with" | "from" | "this" | "have" | "were" | "they" | "their"
            | "what" | "when" | "where" | "which" | "there" | "about" | "would" | "could"
            | "should" | "into" | "after" | "before" | "other" | "being" | "these" | "those"
            | "while" | "through" | "under" | "between" | "because" | "however" | "without"
            | "still" | "never" | "always" | "every" | "might" | "shall" | "first" | "second"
            | "third" | "chapter" | "section" | "some" | "more" | "most" | "very" | "much"
            | "many" | "only" | "just" | "also" | "then" | "than" | "such" | "even" | "here"
            | "over" | "down" | "back" | "been" | "will" | "does" | "done" | "said" | "like"
            | "make" | "made" | "take" | "took" | "come" | "came" | "know" | "knew" | "well"
            | "good" | "long" | "time" | "year" | "years" | "onto" | "upon" | "your"
            | "ours" | "them" | "him" | "her" | "she" | "his" | "its" | "our" | "not" | "but"
            | "for" | "are" | "was" | "you" | "all" | "any" | "can" | "had" | "has" | "one"
            | "two" | "out" | "who" | "now" | "how" | "why" | "way"
    )
}

/// Extracts top local high-signal terms/entities strictly from authorized text slices
/// (zero LLM cost, deterministic, and impossible to leak unread text).
pub(crate) fn extract_authorized_keywords(
    sentences: &[String],
    authorized_spans: &[TextSpan],
    max_items: usize,
) -> Vec<String> {
    if authorized_spans.is_empty() || max_items == 0 {
        return Vec::new();
    }

    // Score table: normalized_key -> (display_form, score, occurrences).
    let mut scores: HashMap<String, (String, u32, u32)> = HashMap::new();

    let mut add_term = |key: String, display: String, weight: u32| {
        let entry = scores.entry(key).or_insert((display, 0, 0));
        entry.1 = entry.1.saturating_add(weight);
        entry.2 = entry.2.saturating_add(1);
    };

    for sp in authorized_spans {
        let slice = slice_span(sentences, sp);
        if slice.is_empty() {
            continue;
        }

        // 1. Boost explicitly quoted short terms/titles (`“...”`, `「...」`, `《...》`).
        let quote_pairs = [('“', '”'), ('「', '」'), ('《', '》'), ('『', '』')];
        for (open, close) in quote_pairs {
            let mut rest = slice.as_str();
            while let Some(i) = rest.find(open) {
                let after = &rest[i + open.len_utf8()..];
                let Some(j) = after.find(close) else { break };
                let inner = after[..j].trim();
                let count = inner.chars().count();
                if (2..=8).contains(&count)
                    && !inner.chars().any(|c| c.is_whitespace() || matches!(c, '，' | '。' | '！' | '？' | ',' | '.' | ';' | '；'))
                {
                    let key = inner.to_lowercase();
                    add_term(key, inner.to_string(), 3);
                }
                rest = &after[j + close.len_utf8()..];
            }
        }

        // 2. Scan CJK content runs (split on punctuation & common functional stop chars) and Latin words.
        let mut cjk_run: Vec<char> = Vec::new();
        let mut latin_run = String::new();

        let flush_cjk = |run: &mut Vec<char>, add: &mut dyn FnMut(String, String, u32)| {
            let n = run.len();
            if (2..=4).contains(&n) {
                let s: String = run.iter().collect();
                add(s.clone(), s, 2);
            }
            if n >= 4 {
                for w in run.windows(3) {
                    let s: String = w.iter().collect();
                    add(s.clone(), s, 2);
                }
            }
            if n >= 3 {
                for w in run.windows(2) {
                    let s: String = w.iter().collect();
                    add(s.clone(), s, 1);
                }
            }
            run.clear();
        };

        let flush_latin = |run: &mut String, add: &mut dyn FnMut(String, String, u32)| {
            if run.len() >= 3 {
                let lower = run.to_ascii_lowercase();
                let is_cap = run.chars().next().is_some_and(char::is_uppercase);
                if (run.len() >= 4 || is_cap)
                    && !is_latin_stopword(&lower)
                    && !lower.bytes().all(|b| b.is_ascii_digit())
                {
                    let weight = if is_cap { 3 } else { 2 };
                    add(lower, run.clone(), weight);
                }
            }
            run.clear();
        };

        for ch in slice.chars() {
            if is_cjk(ch) {
                flush_latin(&mut latin_run, &mut add_term);
                if is_cjk_stop_char(ch) {
                    flush_cjk(&mut cjk_run, &mut add_term);
                } else {
                    cjk_run.push(ch);
                }
            } else if ch.is_ascii_alphanumeric() || ch == '-' {
                flush_cjk(&mut cjk_run, &mut add_term);
                if ch == '-' && latin_run.is_empty() {
                    continue;
                }
                latin_run.push(ch);
            } else {
                flush_cjk(&mut cjk_run, &mut add_term);
                flush_latin(&mut latin_run, &mut add_term);
            }
        }
        flush_cjk(&mut cjk_run, &mut add_term);
        flush_latin(&mut latin_run, &mut add_term);
    }

    let mut ranked: Vec<(String, u32, u32)> = scores
        .into_values()
        .filter(|(disp, score, occ)| {
            let len = disp.chars().count();
            len >= 2 && (*occ >= 2 || *score >= 3)
        })
        .collect();

    // Sort by (occurrences >= 2 first, score desc, longer phrase desc, lexicographical).
    ranked.sort_by(|a, b| {
        let a_rep = a.2 >= 2;
        let b_rep = b.2 >= 2;
        b_rep
            .cmp(&a_rep)
            .then_with(|| b.1.cmp(&a.1))
            .then_with(|| b.0.chars().count().cmp(&a.0.chars().count()))
            .then_with(|| a.0.cmp(&b.0))
    });

    // Deduplicate substrings already covered by a stronger kept superstring (or vice versa).
    let mut kept: Vec<String> = Vec::with_capacity(max_items);
    for (term, _, _) in ranked {
        let term_l = term.to_lowercase();
        let redundant = kept.iter().any(|k| {
            let kl = k.to_lowercase();
            kl.contains(&term_l) || term_l.contains(&kl)
        });
        if !redundant {
            kept.push(term);
            if kept.len() >= max_items {
                break;
            }
        }
    }
    kept
}

/// Counts highlights and highlights-with-thoughts strictly inside `authorized_spans` for `section`.
pub(crate) fn count_authorized_marks_and_thoughts(
    marks: &[Mark],
    section: u32,
    authorized_spans: &[TextSpan],
) -> (u32, u32) {
    if marks.is_empty() || authorized_spans.is_empty() {
        return (0, 0);
    }
    let mut mark_count = 0u32;
    let mut thought_count = 0u32;
    for m in marks {
        if m.section == section
            && span_covered_by_list(
                authorized_spans,
                &TextSpan::new(m.section, m.start, m.end),
            )
        {
            mark_count += 1;
            if m.note.as_deref().is_some_and(|n| !n.trim().is_empty()) {
                thought_count += 1;
            }
        }
    }
    (mark_count, thought_count)
}

/// Builds a spoiler-safe `SectionSkeleton` for one authorized section.
pub(crate) fn build_section_skeleton(
    text: &BookTextSnapshot,
    section: u32,
    authorized_spans: &[TextSpan],
    is_whole: bool,
    current_section: Option<u32>,
    marks: &[Mark],
    chapter_summaries: &HashMap<u32, String>,
    ui_lang: &str,
) -> SectionSkeleton {
    let sents = text.sentences.get(section as usize).map(Vec::as_slice).unwrap_or(&[]);
    let label = safe_section_label(text, section, authorized_spans, is_whole, ui_lang);
    let full = full_section_span(section, sents)
        .is_some_and(|f| authorized_spans.len() == 1 && authorized_spans[0] == f);
    let read_chars: u32 = authorized_spans
        .iter()
        .map(|sp| span_char_count(sents, sp))
        .sum();
    let subheadings = extract_authorized_subheadings(text, section, authorized_spans, &label, 5);
    let summary = chapter_summaries
        .get(&section)
        .map(|s| {
            let flat = s
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .collect::<Vec<_>>()
                .join(" ");
            truncate_chars(&flat, 140)
        })
        .filter(|s| !s.is_empty());
    let keywords = extract_authorized_keywords(sents, authorized_spans, 5);
    let (mark_count, thought_count) = count_authorized_marks_and_thoughts(marks, section, authorized_spans);

    SectionSkeleton {
        section,
        label,
        full,
        read_chars,
        is_current: current_section == Some(section),
        subheadings,
        keywords,
        mark_count,
        thought_count,
        summary,
    }
}

/// Builds a compact, spoiler-safe `<book_outline>` Markdown block for the turn's authorized sections
/// so the model immediately understands the authorized structure without burning an extra round.
pub(crate) fn build_book_outline_block(
    text: &BookTextSnapshot,
    authorized: &BTreeMap<u32, Vec<TextSpan>>,
    is_whole: bool,
    current_section: Option<u32>,
    marks: &[Mark],
    chapter_summaries: &HashMap<u32, String>,
    ui_lang: &str,
) -> Option<String> {
    if authorized.is_empty() {
        return None;
    }
    let all_secs: Vec<u32> = authorized.keys().copied().collect();
    // Pick up to 10 high-signal sections (always including current section and edge sections).
    let selected: Vec<u32> = if all_secs.len() <= 10 {
        all_secs.clone()
    } else {
        let mut chosen: Vec<u32> = Vec::with_capacity(10);
        for &s in all_secs.iter().take(3) {
            chosen.push(s);
        }
        if let Some(cur) = current_section {
            if let Some(pos) = all_secs.iter().position(|&s| s == cur) {
                let lo = pos.saturating_sub(1);
                let hi = (pos + 2).min(all_secs.len());
                for &s in &all_secs[lo..hi] {
                    if !chosen.contains(&s) {
                        chosen.push(s);
                    }
                }
            }
        }
        for &s in all_secs.iter().rev().take(3) {
            if !chosen.contains(&s) {
                chosen.push(s);
            }
        }
        chosen.sort_unstable();
        chosen.truncate(10);
        chosen
    };

    let is_en = ui_lang == "en";
    let is_hant = ui_lang == "zh-Hant";
    let mut lines: Vec<String> = Vec::with_capacity(selected.len() + 3);
    let mut total_chars = 0usize;
    let outline_char_cap: usize = if chapter_summaries.is_empty() { 750 } else { 1_300 };

    for sec in &selected {
        let Some(spans) = authorized.get(sec) else { continue };
        let sk = build_section_skeleton(
            text,
            *sec,
            spans,
            is_whole,
            current_section,
            marks,
            chapter_summaries,
            ui_lang,
        );
        let mut meta_parts: Vec<String> = Vec::new();
        if sk.is_current {
            meta_parts.push(if is_en { "current" } else if is_hant { "當前位置" } else { "当前位置" }.into());
        }
        meta_parts.push(match (sk.full, is_en, is_hant) {
            (true, true, _) => format!("full · {} chars", sk.read_chars),
            (false, true, _) => format!("partial · {} chars", sk.read_chars),
            (true, false, true) => format!("已讀完·{}字", sk.read_chars),
            (false, false, true) => format!("部分·{}字", sk.read_chars),
            (true, false, false) => format!("已读完·{}字", sk.read_chars),
            (false, false, false) => format!("部分·{}字", sk.read_chars),
        });
        if !sk.subheadings.is_empty() {
            let tag = if is_en { "sub: " } else if is_hant { "小節: " } else { "小节: " };
            meta_parts.push(format!("{tag}{}", sk.subheadings.iter().take(3).cloned().collect::<Vec<_>>().join(" / ")));
        }
        if sk.summary.is_none() && !sk.keywords.is_empty() {
            let tag = if is_en { "terms: " } else if is_hant { "關鍵詞: " } else { "关键词: " };
            meta_parts.push(format!("{tag}{}", sk.keywords.iter().take(4).cloned().collect::<Vec<_>>().join(", ")));
        }
        if sk.mark_count > 0 {
            meta_parts.push(if is_en {
                if sk.thought_count > 0 {
                    format!("{} highlights · {} thoughts", sk.mark_count, sk.thought_count)
                } else {
                    format!("{} highlights", sk.mark_count)
                }
            } else if is_hant {
                if sk.thought_count > 0 {
                    format!("劃線{}處·想法{}條", sk.mark_count, sk.thought_count)
                } else {
                    format!("劃線{}處", sk.mark_count)
                }
            } else if sk.thought_count > 0 {
                format!("划线{}处·想法{}条", sk.mark_count, sk.thought_count)
            } else {
                format!("划线{}处", sk.mark_count)
            });
        }
        let line = match sk.summary {
            Some(ref gist) => format!("- [s{}] {} ({}) — {gist}", sk.section, sk.label, meta_parts.join(" | ")),
            None => format!("- [s{}] {} ({})", sk.section, sk.label, meta_parts.join(" | ")),
        };
        if total_chars + line.chars().count() > outline_char_cap && !lines.is_empty() {
            break;
        }
        total_chars += line.chars().count();
        lines.push(line);
    }

    if lines.is_empty() {
        return None;
    }

    if lines.len() < all_secs.len() {
        lines.push(if is_en {
            format!("... ({} authorized sections total; call list_sections for more)", all_secs.len())
        } else if is_hant {
            format!("…（共 {} 個已授權章節，可用 list_sections 查看其餘）", all_secs.len())
        } else {
            format!("…（共 {} 个已授权章节，可用 list_sections 查看其余）", all_secs.len())
        });
    }

    Some(format!("<book_outline>\n{}\n</book_outline>", lines.join("\n")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notes::TextPoint;

    #[test]
    fn extracts_blocks_and_formats_markdown_without_touching_single_paragraph_subspans() {
        let html = r#"<h2 class="yy-title"><span class="s" data-s="0">第一章 渡口</span></h2><p><span class="s" data-s="1">秋雨落进江湾。</span><span class="s" data-s="2">林舟等着老钟。</span></p><blockquote><p><span class="s" data-s="3">旧账本封在北仓库。</span></p></blockquote><ul><li><span class="s" data-s="4">铜钥匙</span></li><li><span class="s" data-s="5">铁柜</span></li></ul>"#;
        let sents = vec![
            "第一章 渡口".to_string(),
            "秋雨落进江湾。".to_string(),
            "林舟等着老钟。".to_string(),
            "旧账本封在北仓库。".to_string(),
            "铜钥匙".to_string(),
            "铁柜".to_string(),
        ];
        let structure = extract_section_structure(html, &sents);
        assert_eq!(structure.blocks.len(), 6);
        assert_eq!(structure.blocks[0].kind, BlockKind::Heading(2));
        assert_eq!(structure.blocks[1].block_id, structure.blocks[2].block_id);
        assert_eq!(structure.blocks[3].kind, BlockKind::Quote);
        assert_eq!(structure.blocks[4].kind, BlockKind::ListItem);
        assert_eq!(structure.blocks[5].kind, BlockKind::ListItem);

        // Full section formats cleanly as Markdown with heading, paragraphs, quote, and list.
        let full = full_section_span(0, &sents).unwrap();
        let md = format_span_markdown(&sents, &structure, &full);
        assert_eq!(
            md,
            "## 第一章 渡口\n\n秋雨落进江湾。林舟等着老钟。\n\n> 旧账本封在北仓库。\n\n- 铜钥匙\n- 铁柜"
        );

        // Single-paragraph partial span stays character-identical to slice_span.
        let sub = TextSpan::new(0, TextPoint { sentence: 1, offset: 0 }, TextPoint { sentence: 1, offset: 2 });
        assert_eq!(format_span_markdown(&sents, &structure, &sub), "秋雨");
    }

    #[test]
    fn formats_gfm_tables_inline_emphasis_and_fenced_code_strictly_inside_authorized_span() {
        let html = concat!(
            r#"<h2><span class="s" data-s="0">The </span><code><span class="s" data-s="0">Option</span></code><span class="s" data-s="0"> Type</span></h2>"#,
            r#"<p><span class="s" data-s="1">这里强调</span><strong><span class="s" data-s="1">核心结论</span></strong><span class="s" data-s="1">和</span><em><span class="s" data-s="1">重点</span></em><span class="s" data-s="1">以及</span><del><span class="s" data-s="1">旧方案</span></del><span class="s" data-s="1">。</span></p>"#,
            r#"<table><thead><tr><th style="text-align: left"><span class="s" data-s="2">指标</span></th><th style="text-align: right"><span class="s" data-s="3">耗时</span></th></tr></thead>"#,
            r#"<tbody><tr><td><span class="s" data-s="4">旧版</span></td><td><span class="s" data-s="5">206</span></td></tr>"#,
            r#"<tr><td><strong><span class="s" data-s="6">新版</span></strong></td><td><span class="s" data-s="7">CANARY_ROW</span></td></tr></tbody></table>"#,
            r#"<pre class="yy-md-code" data-lang="rust"><code><span class="s" data-s="8">let x = 1;</span>"#,
            "\n",
            r#"<span class="s" data-s="9">let y = 2;</span></code></pre>"#,
        );
        let sents = vec![
            "The Option Type".to_string(),
            "这里强调核心结论和重点以及旧方案。".to_string(),
            "指标".to_string(),
            "耗时".to_string(),
            "旧版".to_string(),
            "206".to_string(),
            "新版".to_string(),
            "CANARY_ROW".to_string(),
            "let x = 1;".to_string(),
            "let y = 2;".to_string(),
        ];
        let structure = extract_section_structure(html, &sents);

        // Authorize up through row 1 ("206"), excluding row 2 ("新版" / "CANARY_ROW").
        let partial = TextSpan::new(0, TextPoint { sentence: 0, offset: 0 }, TextPoint { sentence: 5, offset: 3 });
        let md_partial = format_span_markdown(&sents, &structure, &partial);
        assert_eq!(
            md_partial,
            "## The `Option` Type\n\n这里强调**核心结论**和*重点*以及~~旧方案~~。\n\n| 指标 | 耗时 |\n| :--- | ---: |\n| 旧版 | 206 |"
        );
        assert!(!md_partial.contains("CANARY_ROW"));

        // Single-cell selection does NOT emit table pipe chrome.
        let single_cell = TextSpan::new(0, TextPoint { sentence: 4, offset: 0 }, TextPoint { sentence: 4, offset: 2 });
        assert_eq!(format_span_markdown(&sents, &structure, &single_cell), "旧版");

        // Mid-emphasis sub-span clips inline run strictly to [0, 6) ("这里强调核心"), never leaking "结论".
        let mid_emph = TextSpan::new(0, TextPoint { sentence: 1, offset: 0 }, TextPoint { sentence: 1, offset: 6 });
        assert_eq!(format_span_markdown(&sents, &structure, &mid_emph), "这里强调**核心**");

        // Fenced code block preserves language tag; partial sub-line stays unfenced.
        let code_span = TextSpan::new(0, TextPoint { sentence: 8, offset: 0 }, TextPoint { sentence: 9, offset: 10 });
        assert_eq!(format_span_markdown(&sents, &structure, &code_span), "```rust\nlet x = 1;\nlet y = 2;\n```");
        let code_sub = TextSpan::new(0, TextPoint { sentence: 8, offset: 0 }, TextPoint { sentence: 8, offset: 5 });
        assert_eq!(format_span_markdown(&sents, &structure, &code_sub), "let x");
    }

    #[test]
    fn extracts_local_keywords_strictly_inside_authorized_spans() {
        let sents = vec![
            "第一章 码头与铜钥匙".to_string(),
            "秋雨落进江湾时，林舟在旧渡口等了半个钟头。".to_string(),
            "钟明远提着灯笼走过来，渡口上的船工都叫他老钟。".to_string(),
            "林岚把那把旧铜钥匙交给了林舟，叮嘱他不要弄丢。".to_string(),
            "林舟把铜钥匙放进大衣内袋，看见老钟点头致意。".to_string(),
            "CANARY_SECRET 绝不能出现在未读区域。".to_string(),
        ];
        let auth = vec![TextSpan::new(
            0,
            TextPoint { sentence: 1, offset: 0 },
            TextPoint { sentence: 4, offset: utf16_len(&sents[4]) },
        )];
        let kws = extract_authorized_keywords(&sents, &auth, 5);
        assert!(kws.iter().any(|k| k.contains("林舟")));
        assert!(kws.iter().any(|k| k.contains("铜钥匙")));
        assert!(!kws.iter().any(|k| k.contains("CANARY")));
    }
}
