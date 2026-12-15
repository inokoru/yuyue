//! Turns a section's body into the normalized markup described in docs/dev/reader-contract.md:
//! unsafe markup removed, resource and link URLs rewritten, footnote references marked, line
//! breaks between CJK characters removed, every sentence wrapped in `<span class="s" data-s>`,
//! and adjacent full-width punctuation marked for compression.

use std::collections::HashMap;

use crate::book::SentenceRange;
use crate::dom::{Element, Node};
use crate::punct::{self, Style};
use crate::segment;
use crate::text::{self, Stats};

/// Where a link in the book points, as decided by the importer.
pub enum Link {
    /// Section index and optional element id.
    Internal(u32, Option<String>),
    External(String),
    Dead,
}

pub struct Context<'a> {
    /// Book or section language; decides punctuation compression.
    pub lang: &'a str,
    /// Maps a resource reference (img src, svg image href) to the URL used in the section
    /// document (`../r/...`), or `None` to drop it.
    pub resource: &'a dyn Fn(&str) -> Option<String>,
    /// Maps an `<a href>` to its target.
    pub link: &'a dyn Fn(&str) -> Link,
}

#[derive(Clone, Copy, Debug)]
pub struct Options {
    /// Re-join hard-wrapped scanned Chinese `<p>` lines. Disabled for Markdown to preserve authored blocks.
    pub join_wrapped_lines: bool,
    /// Infer `.yy-noteref` on short internal links like `[1]`. Disabled for Markdown v1.
    pub detect_noterefs: bool,
    /// Preserve `<pre><code>` verbatim line-by-line with `speech_skip` ranges (Markdown).
    pub markdown_code_blocks: bool,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            join_wrapped_lines: true,
            detect_noterefs: true,
            markdown_code_blocks: false,
        }
    }
}

pub struct Normalized {
    pub content: Vec<Node>,
    /// Text of each sentence (whitespace collapsed for prose, verbatim per non-empty line for Markdown code), indexed by `data-s`.
    pub sentences: Vec<String>,
    pub stats: Stats,
    /// Stats of spoken sentences only (excluding `speech_skip`).
    pub spoken_stats: Stats,
    /// Half-open sentence index ranges excluded from speech (e.g. Markdown block code).
    pub speech_skip: Vec<SentenceRange>,
}

pub fn normalize(body: Element, ctx: &Context) -> Normalized {
    normalize_with(body, ctx, &Options::default())
}

pub fn normalize_with(mut body: Element, ctx: &Context, opts: &Options) -> Normalized {
    sanitize(&mut body, ctx, opts, false, false);
    if opts.join_wrapped_lines {
        join_wrapped_lines(&mut body);
    }
    if opts.detect_noterefs {
        strip_footnote_backlinks(&mut body);
    }
    let mut st = WrapState {
        sentences: Vec::new(),
        style: punct::style_for(ctx.lang),
        speech_skip: Vec::new(),
        markdown_code_blocks: opts.markdown_code_blocks,
    };
    wrap_container(&mut body, &mut st);
    let mut stats = Stats::default();
    let mut spoken_stats = Stats::default();
    for (idx, s) in st.sentences.iter().enumerate() {
        let one = Stats::of(s);
        stats.add(one);
        if !st.speech_skip.iter().any(|r| r.contains(idx as u32)) {
            spoken_stats.add(one);
        }
    }
    Normalized {
        content: body.children,
        sentences: st.sentences,
        stats,
        spoken_stats,
        speech_skip: st.speech_skip,
    }
}

/// Inserts `<div class="yy-meta">` with structured reading/listening spans after the first heading
/// near the top of the section. Returns false if there was no heading to put it under.
pub fn insert_meta(content: &mut Vec<Node>, read_text: &str, listen_text: Option<&str>) -> bool {
    let mut div = Element::new("div").with_attr("class", "yy-meta");
    div.children.push(Node::Element(
        Element::new("span").with_attr("class", "yy-rd").with_text(read_text),
    ));
    if let Some(listen) = listen_text {
        div.children.push(Node::Element(Element::new("span").with_text("·")));
        div.children.push(Node::Element(
            Element::new("span").with_attr("class", "yy-ls").with_text(listen),
        ));
    }
    let meta = Node::Element(div);
    // Only look at the first few top-level blocks: a heading deep inside the chapter isn't
    // the chapter title.
    let mut seen_blocks = 0;
    for i in 0..content.len() {
        let Node::Element(e) = &content[i] else { continue };
        if is_heading(e) {
            content.insert(i + 1, meta);
            return true;
        }
        if let Some(mut path) = e.find_path(&|x| is_heading(x)) {
            // Heading wrapped in a <div class="chapter"> or similar.
            if !has_text_before(e, &path) {
                let last = path.pop().unwrap();
                let Node::Element(e) = &mut content[i] else { unreachable!() };
                let parent = if path.is_empty() { e } else { e.get_mut(&path).unwrap() };
                parent.children.insert(last + 1, meta);
                return true;
            }
        }
        if !e.text_content().trim().is_empty() {
            seen_blocks += 1;
            if seen_blocks >= 3 {
                break;
            }
        }
    }
    false
}

fn is_heading(e: &Element) -> bool {
    matches!(e.name.as_str(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6") || e.has_class("yy-title")
}

fn has_text_before(root: &Element, path: &[usize]) -> bool {
    let mut cur = root;
    for &i in path {
        for c in &cur.children[..i] {
            let t = match c {
                Node::Text(t) => t.clone(),
                Node::Element(e) => e.text_content(),
            };
            if !t.trim().is_empty() {
                return true;
            }
        }
        match &cur.children[i] {
            Node::Element(e) => cur = e,
            Node::Text(_) => break,
        }
    }
    false
}

// ---------------------------------------------------------------------------------------------
// Hard-wrapped books

/// Some Chinese EPUBs are a scanned text with every printed line in a `<p>` of its own (紅樓夢
/// 第十九到四十四回 in fixtures/books). Sentences and quotes then run across “paragraphs”, and the
/// page has a gap after each line. A run of lines is put back into paragraphs only when the signs
/// of fixed-column hard wrapping are unambiguous: mostly Chinese, a fixed wrap column (40–120
/// columns) without a tail of long multi-sentence paragraphs past it, and most mid-sentence lines
/// stopping right at that wrap margin (with a substantial share breaking mid-clause). Poems,
/// praise/attribution pages, dialogues, lists and normal paragraphs don't look like that.
fn join_wrapped_lines(el: &mut Element) {
    for c in &mut el.children {
        if let Node::Element(e) = c
            && !is_excluded(e)
        {
            join_wrapped_lines(e);
        }
    }
    let lines: Vec<String> = el
        .child_elements()
        .filter(|e| is_line(e))
        .map(|e| e.text_content().trim().to_string())
        .filter(|t| !t.is_empty())
        .collect();
    if lines.len() < 20 {
        return;
    }
    let chars: usize = lines.iter().map(|l| l.chars().count()).sum();
    let wide: usize = lines.iter().map(|l| l.chars().filter(|c| text::is_cjk(*c)).count()).sum();
    if wide * 2 < chars {
        return;
    }
    let mut open_widths: Vec<usize> = lines
        .iter()
        .filter(|l| !ends_a_sentence(l))
        .map(|l| text::width(l))
        .collect();
    if open_widths.len() * 2 < lines.len() {
        return;
    }
    open_widths.sort_unstable();
    let wrap = open_widths[open_widths.len() / 2];
    // Hard-wrapped scans wrap at one fixed column (20–60 CJK chars).
    if !(40..=120).contains(&wrap) {
        return;
    }
    let at_margin = |w: usize| w * 100 >= wrap * 80 && w * 100 <= wrap * 115 + 400;
    let open = open_widths.len();
    let mut open_at_margin = 0usize;
    let mut mid_clause_at_margin = 0usize;
    let mut closed_past_margin = 0usize;
    for l in &lines {
        let w = text::width(l);
        if !ends_a_sentence(l) {
            if at_margin(w) {
                open_at_margin += 1;
                if !ends_a_clause(l) {
                    mid_clause_at_margin += 1;
                }
            }
        } else if w * 100 > wrap * 115 + 400 {
            closed_past_margin += 1;
        }
    }
    // Mid-sentence lines must cluster tightly at the wrap margin (not short attributions,
    // speaker labels or poems), many must break mid-clause rather than on punctuation, and
    // the container cannot be mostly long complete-sentence paragraphs wider than `wrap`.
    if open_at_margin * 4 < open * 3
        || mid_clause_at_margin * 3 < lines.len()
        || closed_past_margin * 4 > lines.len()
    {
        return;
    }
    let mut out: Vec<Node> = Vec::with_capacity(el.children.len());
    // The line last put in `out`, on its own: `out`'s last may already be several joined.
    let mut last = String::new();
    for child in std::mem::take(&mut el.children) {
        // The white space between two lines goes when they join.
        if let Node::Text(t) = &child
            && t.trim().is_empty()
        {
            continue;
        }
        let Node::Element(mut next) = child else {
            out.push(child);
            last.clear();
            continue;
        };
        let line = if is_line(&next) { next.text_content().trim().to_string() } else { String::new() };
        let last_w = text::width(&last);
        // Only a line that reached the wrap margin could have wrapped onto the next line:
        // a sentence-ending line only runs on when it sits right at the wrap margin (not when it
        // is already a multi-line paragraph), while an open line runs on at >= 70% of `wrap`.
        let runs_on = !last.is_empty()
            && (at_margin(last_w) || (!ends_a_sentence(&last) && last_w * 10 >= wrap * 7));
        if runs_on
            && !line.is_empty()
            && !starts_indented(&next)
            && let Some(Node::Element(prev)) = out.last_mut()
            && is_line(prev)
            && same_line_style(prev, &next)
        {
            prev.children.append(&mut next.children);
        } else {
            out.push(Node::Element(next));
        }
        last = line;
    }
    el.children = out;
}

/// A `<p>` that's only words in normal reading flow.
fn is_line(e: &Element) -> bool {
    e.is("p")
        && !contains_block(e)
        && !e.has_class("yy-footnote")
        && !has_non_flow_align(e)
        && e.find_path(&|x| is_excluded(x)).is_none()
}

fn has_non_flow_align(e: &Element) -> bool {
    if let Some(align) = e.attr("align")
        && matches!(align.trim().to_ascii_lowercase().as_str(), "right" | "center" | "end")
    {
        return true;
    }
    e.attr("style").is_some_and(|s| {
        s.split(';').any(|decl| {
            let Some((k, v)) = decl.split_once(':') else { return false };
            k.trim().eq_ignore_ascii_case("text-align")
                && matches!(v.trim().to_ascii_lowercase().as_str(), "right" | "center" | "end")
        })
    })
}

fn same_line_style(a: &Element, b: &Element) -> bool {
    fn norm(v: Option<&str>) -> Option<&str> {
        v.map(str::trim).filter(|s| !s.is_empty())
    }
    norm(a.attr("class")) == norm(b.attr("class"))
        && norm(a.attr("style")) == norm(b.attr("style"))
        && norm(a.attr("align")) == norm(b.attr("align"))
}

fn starts_indented(e: &Element) -> bool {
    let raw = e.text_content();
    let trimmed = raw.trim_start_matches([' ', '\t', '\r', '\n']);
    trimmed.starts_with(['\u{3000}', '\u{2003}'])
}

fn ends_a_sentence(line: &str) -> bool {
    line.chars().next_back().is_some_and(|c| "。．！？!?…”\"」』：；）)".contains(c))
}

fn ends_a_clause(line: &str) -> bool {
    line.chars()
        .next_back()
        .is_some_and(|c| "。．！？!?…”\"」』：；）)，、,.;:—–-》】〕〗".contains(c))
}

// ---------------------------------------------------------------------------------------------
// Sanitizing and rewriting

const DROP: &[&str] = &[
    "script", "noscript", "iframe", "frame", "frameset", "object", "embed", "applet", "template",
    "link", "meta", "base", "style", "title", "head", "input", "button", "select", "textarea",
    "audio", "video", "canvas", "dialog", "portal",
];

const UNWRAP: &[&str] = &["form", "font", "body", "html", "basefont"];

/// Inline style properties we keep from the book; everything else (sizes, colours,
/// positions) would fight the reader's layout and paper themes. `font-family` is kept
/// so finely typeset EPUBs that distinguish body, notes and annotations via inline styles
/// work when publisher fonts are enabled, while `typography.ts` still overrides dominant
/// body fonts when a reader typeface is chosen.
const KEEP_STYLE: &[&str] = &[
    "text-align", "font-family", "font-style", "font-weight", "font-variant", "text-decoration",
    "vertical-align", "text-transform", "white-space",
    "text-combine-upright", "-webkit-text-combine", "-epub-text-combine",
    "text-orientation", "-webkit-text-orientation",
];

/// Sizing properties kept on inline media (`<img>`, `<svg>`) when expressed in font-relative
/// units (`em`/`rem`/`ex`/`ch`/`cap`/`ic`/`lh`/`rlh`) or `auto`, so publisher-sized inline
/// rare-character and formula graphics scale with the reader's font size instead of snapping
/// back to raw intrinsic pixel dimensions.
const KEEP_MEDIA_SIZE_STYLE: &[&str] = &["width", "height", "max-width", "max-height"];

fn sanitize(el: &mut Element, ctx: &Context, opts: &Options, in_sup: bool, in_footnote: bool) {
    let children = std::mem::take(&mut el.children);
    for child in children {
        match child {
            Node::Text(t) => el.children.push(Node::Text(t)),
            Node::Element(mut e) => {
                let is_html = e.ns == crate::dom::Ns::Html;
                if is_html && DROP.contains(&e.name.as_str()) {
                    continue;
                }
                if e.ns == crate::dom::Ns::Svg && matches!(e.name.as_str(), "script" | "foreignObject" | "style" | "animate" | "set") {
                    continue;
                }
                let child_in_sup = in_sup || e.is("sup");
                let child_in_footnote = in_footnote
                    || (e.is("aside")
                        && (e.has_epub_type("footnote")
                            || e.has_epub_type("endnote")
                            || e.has_epub_type("rearnote")));
                sanitize(&mut e, ctx, opts, child_in_sup, child_in_footnote);
                if is_html && e.name == "font" {
                    let face = e.remove_attr("face").and_then(|v| sanitize_font_family(&v));
                    e.remove_attr("size");
                    e.remove_attr("color");
                    if let Some(face) = face {
                        e.name = "span".into();
                        let merged = match e.attr("style") {
                            Some(existing) if !existing.trim().is_empty() => format!("font-family: {face}; {existing}"),
                            _ => format!("font-family: {face}"),
                        };
                        e.set_attr("style", merged);
                    } else {
                        el.children.append(&mut e.children);
                        continue;
                    }
                } else if is_html && UNWRAP.contains(&e.name.as_str()) {
                    el.children.append(&mut e.children);
                    continue;
                }
                if is_html && e.name == "center" {
                    e.name = "div".into();
                    e.set_attr("style", "text-align: center");
                }
                clean_attrs(&mut e, ctx, opts, in_sup, in_footnote);
                el.children.push(Node::Element(e));
            }
        }
    }
}

fn clean_attrs(e: &mut Element, ctx: &Context, opts: &Options, in_sup: bool, in_footnote: bool) {
    let attrs = std::mem::take(&mut e.attrs);
    let mut cjk_text_cache: Option<bool> = None;
    let is_a = e.is("a");
    let is_media = e.is("img") || (e.ns == crate::dom::Ns::Svg && e.name == "svg");
    let mut new_attrs: Vec<(String, String)> = Vec::with_capacity(attrs.len());
    let mut keep_lang_cached = |declared: &str| -> bool {
        let d = declared.trim();
        if d.is_empty() || d.eq_ignore_ascii_case("und") {
            return false;
        }
        let primary = d.split(['-', '_']).next().unwrap_or(d).to_ascii_lowercase();
        if !matches!(primary.as_str(), "zh" | "ja" | "ko") {
            let is_cjk = *cjk_text_cache.get_or_insert_with(|| text::looks_cjk(&e.text_content()));
            if is_cjk {
                return false;
            }
        }
        true
    };
    let has_explicit_lang = attrs.iter().any(|(k, v)| k.eq_ignore_ascii_case("lang") && keep_lang_cached(v));
    for (k, v) in attrs {
        let lower = k.to_ascii_lowercase();
        if lower.starts_with("on") || lower.starts_with("xmlns") || lower == "srcset" || lower == "contenteditable" {
            continue;
        }
        match lower.as_str() {
            "lang" => {
                if keep_lang_cached(&v) {
                    new_attrs.push(("lang".into(), v));
                }
            }
            "xml:lang" => {
                if !has_explicit_lang && !new_attrs.iter().any(|(ak, _)| ak == "lang") && keep_lang_cached(&v) {
                    new_attrs.push(("lang".into(), v));
                }
            }
            "style" => {
                if let Some(style) = filter_style(&v, is_media) {
                    new_attrs.push(("style".into(), style));
                }
            }
            "name" if is_a => {
                if !new_attrs.iter().any(|(ak, _)| ak == "id") {
                    new_attrs.push(("id".into(), v));
                }
            }
            _ => new_attrs.push((k, v)),
        }
    }
    drop(keep_lang_cached);
    e.attrs = new_attrs;

    // Resources.
    let is_img = e.is("img") || e.is("source");
    if is_img {
        rewrite_resource(e, "src", ctx);
    }
    if e.ns == crate::dom::Ns::Svg && e.name == "image" {
        rewrite_resource(e, "xlink:href", ctx);
        rewrite_resource(e, "href", ctx);
    }
    if e.is("a") || (e.ns == crate::dom::Ns::Svg && e.name == "a") {
        rewrite_link(e, ctx, opts.detect_noterefs, in_sup, in_footnote);
    }
    if e.is("aside") && (e.has_epub_type("footnote") || e.has_epub_type("endnote") || e.has_epub_type("rearnote")) {
        e.add_class("yy-footnote");
    }
}

fn sanitize_font_family(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.contains([';', '{', '}', '<', '>', '\\']) {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.contains("url(") || lower.contains("expression") || lower.contains("@import") {
        return None;
    }
    Some(trimmed.to_string())
}

fn sanitize_relative_size(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let val = if let Some((before, after)) = trimmed.split_once('!') {
        if !after.trim().eq_ignore_ascii_case("important") {
            return None;
        }
        before.trim()
    } else {
        trimmed
    };
    if val.eq_ignore_ascii_case("auto") {
        return Some("auto".into());
    }
    let split = val
        .find(|c: char| !(c.is_ascii_digit() || c == '.'))
        .unwrap_or(val.len());
    let (num_str, unit) = val.split_at(split);
    if num_str.is_empty() || unit.is_empty() {
        return None;
    }
    let num: f64 = num_str.parse().ok()?;
    if !num.is_finite() || num <= 0.0 || num > 100.0 {
        return None;
    }
    let unit_lower = unit.to_ascii_lowercase();
    if matches!(unit_lower.as_str(), "em" | "rem" | "ex" | "ch" | "cap" | "ic" | "lh" | "rlh") {
        Some(format!("{num_str}{unit_lower}"))
    } else {
        None
    }
}

fn filter_style(style: &str, keep_media_size: bool) -> Option<String> {
    let lower_all = style.to_ascii_lowercase();
    if lower_all.contains("url(") || lower_all.contains("expression") || lower_all.contains("@import") {
        return None;
    }
    let kept: Vec<String> = style
        .split(';')
        .filter_map(|decl| {
            let (prop, value) = decl.split_once(':')?;
            let prop = prop.trim().to_ascii_lowercase();
            if keep_media_size && KEEP_MEDIA_SIZE_STYLE.contains(&prop.as_str()) {
                return sanitize_relative_size(value).map(|v| format!("{prop}: {v}"));
            }
            if !KEEP_STYLE.contains(&prop.as_str()) {
                return None;
            }
            if prop == "font-family" {
                return sanitize_font_family(value).map(|v| format!("font-family: {v}"));
            }
            let v = value.trim();
            (!v.is_empty()).then(|| format!("{prop}: {v}"))
        })
        .collect();
    (!kept.is_empty()).then(|| kept.join("; "))
}

fn rewrite_resource(e: &mut Element, attr: &str, ctx: &Context) {
    let Some(v) = e.attr(attr).map(str::to_string) else { return };
    let trimmed = v.trim();
    if trimmed.as_bytes().get(..5).is_some_and(|p| p.eq_ignore_ascii_case(b"data:")) {
        if trimmed != v {
            e.set_attr(attr, trimmed.to_string());
        }
        return;
    }
    match (ctx.resource)(trimmed) {
        Some(url) => e.set_attr(attr, url),
        None => {
            e.remove_attr(attr);
        }
    }
}

fn is_explicit_noteref(e: &Element) -> bool {
    e.has_epub_type("noteref")
        || e.has_class("fnanchor")
        || e.has_class("noteref")
        || e.has_class("footnote-ref")
}

fn rewrite_link(e: &mut Element, ctx: &Context, detect_noterefs: bool, in_sup: bool, in_footnote: bool) {
    let Some(href) = e.remove_attr("href").or_else(|| e.remove_attr("xlink:href")) else { return };
    e.remove_attr("xlink:href");
    let is_backlink = e.has_epub_type("backlink") || in_footnote;
    let noteref = detect_noterefs && !is_backlink && is_explicit_noteref(e);
    match (ctx.link)(&href) {
        Link::Internal(section, anchor) => {
            let has_anchor = anchor.as_deref().is_some_and(|a| !a.is_empty());
            let target = match anchor {
                Some(a) => format!("{section}#{a}"),
                None => section.to_string(),
            };
            e.set_attr("href", "#");
            e.set_attr("data-yy-target", target);
            if detect_noterefs
                && !is_backlink
                && (noteref || (has_anchor && looks_like_noteref(e, in_sup)))
            {
                e.add_class("yy-noteref");
            }
        }
        Link::External(url) => {
            e.set_attr("href", "#");
            e.set_attr("data-yy-external", url);
        }
        Link::Dead => {}
    }
}

fn strip_matching_brackets(s: &str) -> (&str, bool) {
    let mut chars = s.chars();
    let (Some(first), Some(last)) = (chars.next(), chars.next_back()) else {
        return (s, false);
    };
    let paired = matches!(
        (first, last),
        ('[', ']')
            | ('(', ')')
            | ('（', '）')
            | ('〔', '〕')
            | ('【', '】')
            | ('〖', '〗')
            | ('［', '］')
            | ('〘', '〙')
    );
    if paired {
        let inner = &s[first.len_utf8()..s.len() - last.len_utf8()];
        (inner.trim(), true)
    } else {
        (s, false)
    }
}

fn strip_note_prefix(s: &str) -> (&str, bool) {
    if let Some(rest) = s.strip_prefix('注').or_else(|| s.strip_prefix('註')) {
        (rest.trim_start(), true)
    } else {
        (s, false)
    }
}

fn is_note_digit(c: char) -> bool {
    c.is_ascii_digit() || ('０'..='９').contains(&c)
}

fn is_cjk_numeral(c: char) -> bool {
    matches!(
        c,
        '零' | '〇' | '○' | '◯' | '一' | '二' | '三' | '四' | '五' | '六' | '七' | '八' | '九' | '十' | '百' | '千' | '廿' | '卅'
    )
}

fn is_note_symbol(c: char) -> bool {
    matches!(
        c,
        '*' | '†' | '‡' | '※'
            | '①'..='⑳'
            | '㉑'..='㉟'
            | '㊱'..='㊿'
            | '❶'..='❿'
            | '➀'..='➉'
            | '⑴'..='⒇'
            | '㈠'..='㈩'
            | '㊀'..='㊉'
    )
}

/// `<a>1</a>`, `<a>[12]</a>`, `<a>〔一〕</a>`, `<a>*</a>`, `<a>注3</a>`: short markers that point
/// to an anchor inside the book.
fn looks_like_noteref(e: &Element, in_sup: bool) -> bool {
    let raw = e.text_content();
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return false;
    }
    let is_sup = in_sup || e.find_path(&|x| x.is("sup")).is_some();

    // Handle both `〔注一〕` (prefix inside brackets) and `注〔一〕` (prefix outside brackets).
    let (after_outer_prefix, outer_prefix) = strip_note_prefix(trimmed);
    let (inner, bracketed) = strip_matching_brackets(after_outer_prefix);
    let (body, inner_prefix) = if outer_prefix {
        (inner, false)
    } else {
        strip_note_prefix(inner)
    };
    let has_note_prefix = outer_prefix || inner_prefix;

    if body.is_empty() {
        // `[注]`, `〔注〕`, `【注】`, `<sup>注</sup>` (never bare prose `<a>注</a>`).
        return has_note_prefix && (bracketed || is_sup);
    }

    let len = body.chars().count();
    if len <= 4 && body.chars().all(|c| is_note_digit(c) || is_note_symbol(c)) {
        return true;
    }
    if len <= 5 && body.chars().all(is_cjk_numeral) {
        // Require brackets, `注`/`註` prefix, or superscript so bare prose/TOC links like `<a>一</a>`
        // are not misclassified as footnotes.
        return bracketed || has_note_prefix || is_sup;
    }
    false
}

struct NoterefLink {
    block: usize,
    section: String,
    anchor: String,
    explicit: bool,
    path: Vec<usize>,
}

/// Removes `.yy-noteref` from same-section footnote back-links: when an earlier block `B1` holds a
/// footnote reference pointing to an anchor in a later block `B2`, and `B2` contains a link whose
/// target points back to an anchor in `B1` (e.g. `<p class="note"><a id="m8"></a><a href="#w8">〔一〕</a> …</p>`),
/// the back-link in `B2` should jump back to the body rather than open a popup or double-count notes.
fn strip_footnote_backlinks(body: &mut Element) {
    let mut id_to_blocks: HashMap<String, Vec<usize>> = HashMap::new();
    let mut links: Vec<NoterefLink> = Vec::new();
    let mut next_block: usize = 0;
    let mut inherited_ids: Vec<String> = Vec::new();
    let mut path: Vec<usize> = Vec::new();

    #[allow(clippy::too_many_arguments)]
    fn collect(
        el: &Element,
        cur_block: Option<usize>,
        next_block: &mut usize,
        inherited_ids: &mut Vec<String>,
        id_to_blocks: &mut HashMap<String, Vec<usize>>,
        links: &mut Vec<NoterefLink>,
        path: &mut Vec<usize>,
    ) {
        let mut active_block = cur_block;
        let is_note_scope = el.ns == crate::dom::Ns::Html
            && matches!(el.name.as_str(), "li" | "aside" | "dd" | "dt" | "p" | "blockquote" | "div");
        let pushed_id = if is_note_scope {
            if let Some(id) = el.attr("id").filter(|s| !s.is_empty()) {
                inherited_ids.push(id.to_string());
                true
            } else {
                false
            }
        } else {
            false
        };

        let starts_block = is_block(el)
            && (!contains_block(el)
                || el.children.iter().any(|c| match c {
                    Node::Element(ce) => !is_block(ce),
                    Node::Text(t) => !t.trim().is_empty(),
                }));
        if starts_block {
            let b = *next_block;
            *next_block += 1;
            active_block = Some(b);
            for id in inherited_ids.iter() {
                let slots = id_to_blocks.entry(id.clone()).or_default();
                if slots.last() != Some(&b) {
                    slots.push(b);
                }
            }
        }

        if let Some(b) = active_block {
            if let Some(id) = el.attr("id").filter(|s| !s.is_empty()) {
                let slots = id_to_blocks.entry(id.to_string()).or_default();
                if slots.last() != Some(&b) {
                    slots.push(b);
                }
            }
            if (el.is("a") || (el.ns == crate::dom::Ns::Svg && el.name == "a"))
                && el.has_class("yy-noteref")
                && let Some(target) = el.attr("data-yy-target")
                && let Some((sec, anchor)) = target.split_once('#')
                && !anchor.is_empty()
            {
                links.push(NoterefLink {
                    block: b,
                    section: sec.to_string(),
                    anchor: anchor.to_string(),
                    explicit: is_explicit_noteref(el),
                    path: path.clone(),
                });
            }
        }

        for (i, child) in el.children.iter().enumerate() {
            if let Node::Element(ce) = child {
                path.push(i);
                collect(ce, active_block, next_block, inherited_ids, id_to_blocks, links, path);
                path.pop();
            }
        }

        if pushed_id {
            inherited_ids.pop();
        }
    }

    for (i, child) in body.children.iter().enumerate() {
        if let Node::Element(ce) = child {
            path.push(i);
            collect(ce, None, &mut next_block, &mut inherited_ids, &mut id_to_blocks, &mut links, &mut path);
            path.pop();
        }
    }

    if links.len() < 2 {
        return;
    }

    let mut block_targets: HashMap<usize, Vec<(&str, &str)>> = HashMap::new();
    for l in &links {
        block_targets.entry(l.block).or_default().push((l.section.as_str(), l.anchor.as_str()));
    }

    let mut to_strip: Vec<Vec<usize>> = Vec::new();
    for l in &links {
        if l.explicit {
            continue;
        }
        let Some(ref_blocks) = id_to_blocks.get(&l.anchor) else { continue };
        if ref_blocks.contains(&l.block) {
            continue;
        }
        let is_reciprocal_backlink = ref_blocks.iter().any(|&earlier| {
            earlier < l.block
                && block_targets.get(&earlier).is_some_and(|targets| {
                    targets.iter().any(|&(sec, tgt_anchor)| {
                        sec == l.section
                            && id_to_blocks
                                .get(tgt_anchor)
                                .is_some_and(|bs| bs.contains(&l.block) && !bs.contains(&earlier))
                    })
                })
        });
        if is_reciprocal_backlink {
            to_strip.push(l.path.clone());
        }
    }

    for p in to_strip {
        if let Some(el) = body.get_mut(&p) {
            el.remove_class("yy-noteref");
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Sentence wrapping

struct WrapState {
    sentences: Vec<String>,
    style: Option<Style>,
    speech_skip: Vec<SentenceRange>,
    markdown_code_blocks: bool,
}

const BLOCKS: &[&str] = &[
    "address", "article", "aside", "blockquote", "body", "dd", "details", "div", "dl", "dt",
    "fieldset", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header",
    "hgroup", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tbody", "thead",
    "tfoot", "tr", "td", "th", "caption", "ul", "summary", "colgroup", "col", "center", "menu",
];

fn is_block(e: &Element) -> bool {
    e.ns == crate::dom::Ns::Html && BLOCKS.contains(&e.name.as_str())
}

/// Subtrees that hold no sentence text: ruby annotations, note markers, non-text content.
fn is_excluded(e: &Element) -> bool {
    matches!(e.name.as_str(), "rt" | "rp" | "img" | "svg" | "math" | "picture")
        || e.has_class("yy-noteref")
        || e.has_class("yy-meta")
        || e.has_class("yy-footnote")
        || e.has_class("yy-md-task")
        || e.has_class("yy-md-img-fallback")
        || e.has_class("yy-md-net-img")
}

fn contains_block(e: &Element) -> bool {
    e.child_elements().any(|c| is_block(c) || contains_block(c))
}

fn is_blockish(n: &Node) -> bool {
    match n {
        Node::Element(e) => is_block(e) || (!is_excluded(e) && contains_block(e)),
        Node::Text(_) => false,
    }
}

fn wrap_container(el: &mut Element, st: &mut WrapState) {
    if is_excluded(el) || el.is("nav") {
        return;
    }
    if st.markdown_code_blocks && el.is("pre") {
        wrap_markdown_code_block(el, st);
        return;
    }
    let children = std::mem::take(&mut el.children);
    let mut out = Vec::with_capacity(children.len());
    let mut run: Vec<Node> = Vec::new();
    for mut child in children {
        if is_blockish(&child) {
            flush_run(&mut run, &mut out, st);
            if let Node::Element(e) = &mut child {
                wrap_container(e, st);
            }
            out.push(child);
        } else {
            run.push(child);
        }
    }
    flush_run(&mut run, &mut out, st);
    el.children = out;
}

/// Preserves block code verbatim in DOM (indentation, blank lines, newlines, punctuation) while
/// assigning one sentence index per non-empty code line and recording the range in `speech_skip`.
fn wrap_markdown_code_block(pre: &mut Element, st: &mut WrapState) {
    let target = if pre.children.len() == 1
        && matches!(&pre.children[0], Node::Element(e) if e.is("code"))
    {
        match &mut pre.children[0] {
            Node::Element(code) => code,
            _ => unreachable!(),
        }
    } else {
        pre
    };
    let raw = target.text_content().replace("\r\n", "\n").replace('\r', "\n");
    let body = raw.strip_suffix('\n').unwrap_or(&raw);
    let start = st.sentences.len() as u32;
    let mut out = Vec::new();
    for (idx, line) in body.split('\n').enumerate() {
        if idx > 0 {
            out.push(Node::Text("\n".into()));
        }
        if !line.trim().is_empty() {
            let k = st.sentences.len();
            st.sentences.push(line.to_string());
            out.push(Node::Element(
                Element::new("span")
                    .with_attr("class", "s")
                    .with_attr("data-s", k.to_string())
                    .with_text(line.to_string()),
            ));
        } else if !line.is_empty() {
            out.push(Node::Text(line.to_string()));
        }
    }
    let end = st.sentences.len() as u32;
    if end > start {
        st.speech_skip.push(SentenceRange { start, end });
    }
    target.children = out;
}

/// One piece of a run's text, in document order: a text node, an inline code text node, or a `<br>`.
enum Piece {
    Text(String),
    Code(String),
    Break,
}

fn collect(nodes: &[Node], in_code: bool, out: &mut Vec<Piece>) {
    for n in nodes {
        match n {
            Node::Text(t) => out.push(if in_code { Piece::Code(t.clone()) } else { Piece::Text(t.clone()) }),
            Node::Element(e) if e.is("br") => out.push(Piece::Break),
            Node::Element(e) if is_excluded(e) => {}
            Node::Element(e) => collect(&e.children, in_code || e.is("code"), out),
        }
    }
}

struct Plan {
    /// Cleaned text of each piece (`"\n"` for breaks).
    pieces: Vec<String>,
    /// Sentence byte ranges in the run text and their global index.
    sentences: Vec<(usize, usize, usize)>,
    /// Byte offsets (in the run text) of characters to compress, with their class.
    marks: Vec<(usize, &'static str)>,
}

fn flush_run(run: &mut Vec<Node>, out: &mut Vec<Node>, st: &mut WrapState) {
    if run.is_empty() {
        return;
    }
    let nodes = std::mem::take(run);
    let mut raw = Vec::new();
    collect(&nodes, false, &mut raw);

    // Clean each text piece knowing its neighbours, so line breaks at element boundaries
    // between CJK characters vanish too. Inline `<code>` pieces keep their spaces verbatim and
    // are exempt from CJK punctuation compression.
    let raw_text: Vec<&str> = raw
        .iter()
        .map(|p| match p {
            Piece::Text(t) | Piece::Code(t) => t.as_str(),
            Piece::Break => "\n",
        })
        .collect();
    let mut pieces = Vec::with_capacity(raw.len());
    let mut code_ranges: Vec<(usize, usize)> = Vec::new();
    let mut run_offset = 0usize;
    for (i, p) in raw.iter().enumerate() {
        match p {
            Piece::Break => {
                pieces.push("\n".to_string());
                run_offset += 1;
            }
            Piece::Code(t) => {
                let kept = t.replace('\r', "");
                let start = run_offset;
                run_offset += kept.len();
                if run_offset > start {
                    code_ranges.push((start, run_offset));
                }
                pieces.push(kept);
            }
            Piece::Text(t) => {
                let before = pieces.iter().rev().find_map(|s: &String| s.chars().last());
                let after = raw_text[i + 1..].iter().find_map(|s| s.chars().next());
                let cleaned = text::clean(t, before, after);
                run_offset += cleaned.len();
                pieces.push(cleaned);
            }
        }
    }
    let run_text: String = pieces.concat();
    if !run_text.chars().any(text::is_speakable) {
        // Nothing to wrap, but keep the cleaned text.
        let plan = Plan { pieces, sentences: Vec::new(), marks: Vec::new() };
        out.extend(rebuild(nodes, &mut 0, &mut 0, &plan));
        return;
    }

    let mut sentences = Vec::new();
    for (s, e) in segment::sentences(&run_text) {
        sentences.push((s, e, st.sentences.len()));
        st.sentences.push(text::collapse_ws(&run_text[s..e]));
    }
    let marks = match st.style {
        Some(style) => punct::marks(&run_text, style)
            .into_iter()
            .filter(|(i, _)| !code_ranges.iter().any(|&(cs, ce)| *i >= cs && *i < ce))
            .map(|(i, m)| (i, m.class()))
            .collect(),
        None => Vec::new(),
    };
    let plan = Plan { pieces, sentences, marks };
    out.extend(rebuild(nodes, &mut 0, &mut 0, &plan));
}

/// Rebuilds the run's nodes, replacing each text node with its cleaned text split into sentence
/// spans. `idx` walks the pieces, `offset` the run text, in the same order `collect` used.
fn rebuild(nodes: Vec<Node>, idx: &mut usize, offset: &mut usize, plan: &Plan) -> Vec<Node> {
    let mut out = Vec::with_capacity(nodes.len());
    for n in nodes {
        match n {
            Node::Text(_) => {
                let t = &plan.pieces[*idx];
                *idx += 1;
                let start = *offset;
                *offset += t.len();
                render_text(t, start, plan, &mut out);
            }
            Node::Element(e) if e.is("br") => {
                *idx += 1;
                *offset += 1;
                out.push(Node::Element(e));
            }
            Node::Element(e) if is_excluded(&e) => out.push(Node::Element(e)),
            Node::Element(mut e) => {
                e.children = rebuild(std::mem::take(&mut e.children), idx, offset, plan);
                out.push(Node::Element(e));
            }
        }
    }
    out
}

/// Emits `t` (which starts at `start` in the run text) as plain text and sentence spans.
fn render_text(t: &str, start: usize, plan: &Plan, out: &mut Vec<Node>) {
    if t.is_empty() {
        return;
    }
    let end = start + t.len();
    let mut pos = start;
    // `plan.sentences` is sorted and disjoint; binary-search the first sentence ending after `start`.
    let first = plan.sentences.partition_point(|&(_, e, _)| e <= start);
    for &(s, e, k) in &plan.sentences[first..] {
        if s >= end {
            break;
        }
        if e <= pos {
            continue;
        }
        let (a, b) = (s.max(pos), e.min(end));
        if a > pos {
            out.push(Node::Text(t[pos - start..a - start].to_string()));
        }
        let mut span = Element::new("span").with_attr("class", "s").with_attr("data-s", k.to_string());
        render_marks(&t[a - start..b - start], a, plan, &mut span.children);
        out.push(Node::Element(span));
        pos = b;
    }
    if pos < end {
        render_marks(&t[pos - start..], pos, plan, out);
    }
}

/// Emits text with compression spans around the marked characters.
fn render_marks(t: &str, start: usize, plan: &Plan, out: &mut Vec<Node>) {
    let end = start + t.len();
    let mut pos = start;
    // `plan.marks` is strictly sorted by byte offset; binary-search the first mark at or after `start`.
    let first = plan.marks.partition_point(|&(i, _)| i < start);
    for &(i, class) in &plan.marks[first..] {
        if i >= end {
            break;
        }
        let c = t[i - start..].chars().next().unwrap();
        if i > pos {
            out.push(Node::Text(t[pos - start..i - start].to_string()));
        }
        out.push(Node::Element(Element::new("span").with_attr("class", class).with_text(c.to_string())));
        pos = i + c.len_utf8();
    }
    if pos < end {
        out.push(Node::Text(t[pos - start..].to_string()));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dom::{parse_markup, to_html};

    fn run(body: &str, lang: &str) -> Normalized {
        let root = parse_markup(&format!(
            r#"<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>{body}</body></html>"#
        ));
        let body = root.first_child("body").unwrap().clone();
        let resource = |src: &str| Some(format!("../r/OEBPS/{}", src.trim_start_matches("../")));
        let link = |href: &str| {
            if href.starts_with("http") {
                Link::External(href.to_string())
            } else if let Some(a) = href.strip_prefix('#') {
                Link::Internal(0, Some(a.to_string()))
            } else {
                Link::Internal(1, None)
            }
        };
        normalize(body, &Context { lang, resource: &resource, link: &link })
    }

    #[test]
    fn puts_hard_wrapped_lines_back_into_paragraphs() {
        // Twenty-odd lines of one width, stopping mid-sentence; the last of each paragraph is short.
        let line = "这是一本扫描来的书每一行都是一个段落所以句子断在半路上";
        let mut html = String::new();
        for _ in 0..3 {
            for _ in 0..8 {
                html += &format!("<p>{line}</p>");
            }
            html += "<p>到这里才完。</p>";
        }
        let n = run(&html, "zh-CN");
        let paragraphs = n.content.iter().filter(|c| matches!(c, Node::Element(e) if e.is("p"))).count();
        assert_eq!(paragraphs, 3);
    }

    #[test]
    fn leaves_poems_and_short_paragraphs_alone() {
        let poem = "<p>轻轻的我走了</p><p>正如我轻轻的来</p>".repeat(15);
        assert_eq!(run(&poem, "zh-CN").content.iter().filter(|c| matches!(c, Node::Element(_))).count(), 30);
        let talk = "<p>这一段不长，但它是一个完整的段落，句子说完了才结束。</p>".repeat(30);
        assert_eq!(run(&talk, "zh-CN").content.iter().filter(|c| matches!(c, Node::Element(_))).count(), 30);
        // Regulated seven-character couplets (32 columns) ending on commas/stops must not merge.
        let couplets = "<p>春风拂槛露华浓，云想衣裳花想容，</p><p>若非群玉山头见，会向瑶台月下逢。</p>".repeat(12);
        assert_eq!(run(&couplets, "zh-CN").content.iter().filter(|c| matches!(c, Node::Element(_))).count(), 24);
    }

    #[test]
    fn leaves_endorsements_attributions_and_dialogues_separate() {
        // Alternating endorsement paragraphs (complete sentences) and attribution lines (`——署名`,
        // no trailing sentence punctuation) hit >= 20 `<p>` with 50% open lines and median width >= 30.
        // Both styled (`class="right"`, `style="text-align: right"`, `align="right"`) and bare `<p>`
        // must keep every paragraph separate.
        let pairs = [
            ("它期许我这一年能拥有更多的勇气，继续大胆地许下做自己的愿望，并勇敢实现它！", "——评论人甲"),
            ("小心检视，你的成功是否只是以害怕被他人讨厌而换来的。若是如此，那你的成功不幸只代表你为他人活了一辈子。", "——评论人乙"),
            ("一部振奋人心又好读易懂的作品。看完之后，你绝对可以为平凡的日常增添新的意义。好书！", "——自由撰稿人  评论人丙"),
            ("如果说自卑是人类与世界互动的必然结果，那么勇气就是人们在追寻意义人生中的必然能力。它就藏在每个生命体的某个角落，期待着特别的机遇。作者以对话的方式娓娓道来，是一本很有帮助的书。", "——心理咨询协会理事  资深督导师  评论人丁"),
            ("这本书的名字提醒我们，承担自由和责任需要无畏的勇气，这也是心理学里的关键概念，更是日常困惑的解药。", "——专栏作者  评论人戊"),
        ];
        let mut styled = String::from("<h1>本书的赞誉</h1>");
        let mut bare = String::from("<h1>本书的赞誉</h1>");
        for i in 0..12 {
            let (quote, attr) = pairs[i % pairs.len()];
            match i % 3 {
                0 => styled += &format!(r#"<p class="body">{quote}</p><p class="right">{attr}</p>"#),
                1 => styled += &format!(r#"<p>{quote}</p><p style="text-align: right">{attr}</p>"#),
                _ => styled += &format!(r#"<p>{quote}</p><p align="right">{attr}</p>"#),
            }
            bare += &format!("<p>{quote}</p><p>{attr}</p>");
        }
        let n_styled = run(&styled, "zh-CN");
        let styled_ps: Vec<&Element> = n_styled
            .content
            .iter()
            .filter_map(|c| match c {
                Node::Element(e) if e.is("p") => Some(e),
                _ => None,
            })
            .collect();
        assert_eq!(styled_ps.len(), 24, "styled endorsements and attributions must not merge");
        assert_eq!(styled_ps[1].attr("class"), Some("right"));
        assert_eq!(styled_ps[3].attr("style"), Some("text-align: right"));
        assert_eq!(styled_ps[5].attr("align"), Some("right"));
        assert_eq!(styled_ps[1].text_content(), "——评论人甲");

        let n_bare = run(&bare, "zh-CN");
        let bare_ps = n_bare.content.iter().filter(|c| matches!(c, Node::Element(e) if e.is("p"))).count();
        assert_eq!(bare_ps, 24, "bare-<p> endorsements and attributions must not merge");

        // Dialogue chapters with bare speaker lines before each turn must also remain intact.
        let mut dialogue = String::new();
        for _ in 0..12 {
            dialogue += "<p>甲</p><p>如果一切都能从头选择，你还会沿着原来的路径走下去吗？我觉得未必如此。</p>";
            dialogue += "<p>乙</p><p>选择从来不是孤立的一瞬间，而是由无数次微小的判断累积而成的。</p>";
        }
        let n_dlg = run(&dialogue, "zh-CN");
        let dlg_ps = n_dlg.content.iter().filter(|c| matches!(c, Node::Element(e) if e.is("p"))).count();
        assert_eq!(dlg_ps, 48, "dialogue speaker turns must not merge");
    }

    #[test]
    fn hard_wrapped_scan_respects_style_indent_and_short_lines() {
        let line = "这是一本扫描来的书每一行都是一个段落所以句子断在半路上";
        let mut html = String::new();
        for _ in 0..3 {
            for _ in 0..7 {
                html += &format!(r#"<p class="scan">{line}</p>"#);
            }
            html += r#"<p class="scan">到这里才完。</p>"#;
        }
        // Embedded different-class attribution, short couplet lines, and an explicitly indented new paragraph.
        html += &format!(r#"<p class="scan">{line}</p>"#);
        html += r#"<p class="right">——署名</p>"#;
        html += r#"<p class="scan">春风拂槛露华浓，云想衣裳花想容，</p>"#;
        html += r#"<p class="scan">若非群玉山头见，会向瑶台月下逢。</p>"#;
        html += &format!(r#"<p class="scan">{line}</p>"#);
        html += &format!(r#"<p class="scan">　　{line}</p>"#);
        html += r#"<p class="scan">末尾收束。</p>"#;

        let n = run(&html, "zh-CN");
        let ps: Vec<&Element> = n
            .content
            .iter()
            .filter_map(|c| match c {
                Node::Element(e) if e.is("p") => Some(e),
                _ => None,
            })
            .collect();
        // 3 joined prose paragraphs + 1 line before right-aligned attribution + 1 attribution
        // + 2 short poem lines + 1 line before indented paragraph + 1 indented joined paragraph = 9.
        assert_eq!(ps.len(), 9, "got: {:?}", ps.iter().map(|p| p.text_content()).collect::<Vec<_>>());
        assert_eq!(ps[4].attr("class"), Some("right"));
        assert_eq!(ps[4].text_content(), "——署名");
        assert_eq!(ps[5].text_content(), "春风拂槛露华浓，云想衣裳花想容，");
        assert_eq!(ps[6].text_content(), "若非群玉山头见，会向瑶台月下逢。");
        assert!(ps[8].text_content().starts_with('　'));
    }

    #[test]
    fn wraps_sentences_and_compresses() {
        let n = run("<p>他说：“我买几个橘子去。你就在此地，不要走动。”我看那边。</p>", "zh-CN");
        assert_eq!(n.sentences, vec!["他说：“我买几个橘子去。", "你就在此地，不要走动。”", "我看那边。"]);
        assert_eq!(
            to_html(&n.content),
            r#"<p><span class="s" data-s="0">他说<span class="pz-r">：</span>“我买几个橘子去。</span><span class="s" data-s="1">你就在此地，不要走动<span class="pz-r">。</span>”</span><span class="s" data-s="2">我看那边。</span></p>"#
        );
    }

    #[test]
    fn sentence_crossing_inline_markup() {
        let n = run("<p>前半句<em>强调的部分。后面</em>接着说完。</p>", "zh-CN");
        assert_eq!(n.sentences, vec!["前半句强调的部分。", "后面接着说完。"]);
        assert_eq!(
            to_html(&n.content),
            r#"<p><span class="s" data-s="0">前半句</span><em><span class="s" data-s="0">强调的部分。</span><span class="s" data-s="1">后面</span></em><span class="s" data-s="1">接着说完。</span></p>"#
        );
    }

    #[test]
    fn ruby_and_noterefs_are_not_spoken() {
        let n = run(
            r##"<p><ruby>背<rp>(</rp><rt>bèi</rt><rp>)</rp></ruby>影是散文。注释<a epub:type="noteref" href="#fn1">1</a>在这里。</p>"##,
            "zh-CN",
        );
        assert_eq!(n.sentences, vec!["背影是散文。", "注释在这里。"]);
        let html = to_html(&n.content);
        assert!(html.contains(r#"<rt>bèi</rt>"#), "{html}");
        assert!(html.contains(r##"<a epub:type="noteref" href="#" data-yy-target="0#fn1" class="yy-noteref">1</a>"##), "{html}");
    }

    #[test]
    fn line_breaks_and_invisible_characters() {
        let n = run("<p>我们过了江，\n进了车站。我买票，\u{200B}他忙着照看行李。\u{FEFF}</p>", "zh-CN");
        assert_eq!(n.sentences, vec!["我们过了江，进了车站。", "我买票，他忙着照看行李。"]);
        assert!(!to_html(&n.content).contains('\n'));
    }

    #[test]
    fn sanitizes_markup() {
        let n = run(
            r#"<p onclick="alert(1)" style="color: red; text-align: center">点我。</p><script>alert(1)</script><iframe src="x"></iframe>"#,
            "zh-CN",
        );
        assert_eq!(
            to_html(&n.content),
            r#"<p style="text-align: center"><span class="s" data-s="0">点我。</span></p>"#
        );
    }

    #[test]
    fn links_and_images() {
        let n = run(
            r#"<p><a href="ch2.xhtml#part2">跳过去</a>，或者看<a href="https://example.com/">外部</a>。<img src="../images/dot.png" alt="点"/></p>"#,
            "zh-CN",
        );
        let html = to_html(&n.content);
        assert!(html.contains(r##"<a href="#" data-yy-target="1">"##), "{html}");
        assert!(html.contains(r##"<a href="#" data-yy-external="https://example.com/">"##), "{html}");
        assert!(html.contains(r#"<img src="../r/OEBPS/images/dot.png" alt="点">"#), "{html}");
        assert_eq!(n.sentences, vec!["跳过去，或者看外部。"]);
    }

    #[test]
    fn english_has_no_compression_and_keeps_spaces() {
        let n = run("<p>“Is he married?” she asked.\n“Oh! single, my dear.”</p>", "en");
        assert_eq!(n.sentences, vec!["“Is he married?” she asked.", "“Oh! single, my dear.”"]);
        let html = to_html(&n.content);
        assert!(!html.contains("pz-"));
        assert!(html.contains("asked.</span> <span"), "{html}");
    }

    #[test]
    fn nested_blocks_and_footnotes() {
        let n = run(
            r#"<div class="chapter"><h2>第一章</h2><blockquote><p>引文。</p></blockquote>正文直接在 div 里。</div><aside epub:type="footnote" id="fn1"><p>注释的内容。</p></aside>"#,
            "zh-CN",
        );
        assert_eq!(n.sentences, vec!["第一章", "引文。", "正文直接在 div 里。"]);
        assert!(to_html(&n.content).contains(r#"<aside epub:type="footnote" id="fn1" class="yy-footnote"><p>注释的内容。</p></aside>"#));
    }

    #[test]
    fn meta_goes_under_the_first_heading() {
        let mut n = run(r#"<div class="chapter"><h2>第一章</h2><p>正文。</p></div>"#, "zh-CN");
        assert!(insert_meta(&mut n.content, "读 1 分钟", Some("听 1 分钟")));
        assert!(to_html(&n.content).contains(
            r#"第一章</span></h2><div class="yy-meta"><span class="yy-rd">读 1 分钟</span><span>·</span><span class="yy-ls">听 1 分钟</span></div><p>"#
        ));
        let mut n = run(r#"<p>没有标题。</p><p>第二段。</p><p>第三段。</p><h2>很后面</h2>"#, "zh-CN");
        assert!(!insert_meta(&mut n.content, "x", None));
    }

    #[test]
    fn breaks_split_poetry_lines() {
        let n = run("<p>床前明月光<br/>疑是地上霜</p>", "zh-CN");
        assert_eq!(n.sentences, vec!["床前明月光", "疑是地上霜"]);
        assert_eq!(
            to_html(&n.content),
            r#"<p><span class="s" data-s="0">床前明月光</span><br><span class="s" data-s="1">疑是地上霜</span></p>"#
        );
    }

    #[test]
    fn drops_bogus_english_lang_on_chinese_elements() {
        let n = run(
            r#"<p lang="EN-US">我与父亲不相见已二年余了。</p><p xml:lang="en">他只说，“不要紧！”</p><p lang="en">Hello world.</p>"#,
            "zh-CN",
        );
        let html = to_html(&n.content);
        assert!(!html.contains(r#"lang="EN-US""#) && !html.contains(r#"lang="en"><span class="s" data-s="1""#), "{html}");
        assert!(html.contains(r#"<p lang="en"><span class="s" data-s="2">Hello world.</span></p>"#), "{html}");
    }

    #[test]
    fn handles_multibyte_resource_paths_and_data_uris() {
        // `/書籍/cover.jpg` puts byte index 5 inside '籍' (bytes 4..7); must not panic.
        let n = run(
            r#"<p><img src="/書籍/cover.jpg" alt="封面"/><img src="圖片/01.png" alt="插圖"/><img src=" DATA:image/png;base64,AA==" alt="内联"/></p>"#,
            "zh-Hant",
        );
        let html = to_html(&n.content);
        assert!(html.contains(r#"src="../r/OEBPS//書籍/cover.jpg""#), "{html}");
        assert!(html.contains(r#"src="../r/OEBPS/圖片/01.png""#), "{html}");
        assert!(html.contains(r#"src="DATA:image/png;base64,AA==""#), "{html}");
    }

    #[test]
    fn preserves_safe_inline_font_family_and_legacy_font_face() {
        let n = run(
            r#"<p><span style="font-family: 'FZKT', Kaiti; color: red">批注内容。</span><font face="FangSong" color="blue">夹注。</font><font color="green">无字体。</font></p>"#,
            "zh-CN",
        );
        let html = to_html(&n.content);
        assert!(html.contains(r#"<span style="font-family: 'FZKT', Kaiti">"#), "{html}");
        assert!(html.contains(r#"<span style="font-family: FangSong">"#), "{html}");
        assert!(!html.contains("color:"), "{html}");
        assert!(!html.contains("<font"), "{html}");
        assert!(html.contains("无字体。"), "{html}");
    }

    #[test]
    fn preserves_font_relative_sizes_on_inline_media_only() {
        let n = run(
            r#"<p style="width: 12em; height: 4em">玉在<img src="../images/du.png" style="height: 1.05em !important; width: auto; vertical-align: -0.15em; color: red" alt="匵"/>中求善价。<img src="../images/big.jpg" style="width: 800px; height: 600px; max-height: 2rem"/><svg style="height: 1em; width: 1em" viewBox="0 0 100 100"></svg></p>"#,
            "zh-CN",
        );
        let html = to_html(&n.content);
        assert!(!html.contains(r#"<p style="#), "block elements must still drop width/height: {html}");
        assert!(
            html.contains(r#"<img src="../r/OEBPS/images/du.png" style="height: 1.05em; width: auto; vertical-align: -0.15em" alt="匵">"#),
            "relative media sizes should be kept without !important or color: {html}"
        );
        assert!(
            html.contains(r#"<img src="../r/OEBPS/images/big.jpg" style="max-height: 2rem">"#),
            "fixed px media sizes must be dropped while keeping font-relative sizes: {html}"
        );
        assert!(
            html.contains(r#"<svg style="height: 1em; width: 1em" viewBox="0 0 100 100"/>"#),
            "inline svg font-relative sizes should be kept: {html}"
        );
    }

    #[test]
    fn detects_hexagonal_and_cjk_numeral_noterefs_without_false_positives() {
        let n = run(
            concat!(
                r##"<p>本旨。<a id="w1"></a><a href="#m1"><sup class="calibre6">〔一〕</sup></a>"##,
                r##"湖州<a id="w2"></a><a href="#m2"><sup class="calibre6">〔一〇〕</sup></a>"##,
                r##"<a id="w3"></a><a href="#m3"><sup class="calibre6">〔一○〕</sup></a>"##,
                r##"<a id="w4"></a><a href="#m4"><sup class="calibre6">〔二四〕</sup></a>"##,
                r##"其他<a href="#m5">【注一】</a><a href="#m6">〔注〕</a><sup><a href="#m7">二</a></sup><a href="#m8">㉑</a>。</p>"##,
                r##"<p>目录：<a href="#c1">一</a>、<a href="#c2">十二</a>、<a href="#c3">注</a>、<a href="#c4">〔甲戌本〕</a>、<a href="ch2.xhtml">〔一〕</a>。</p>"##,
            ),
            "zh-CN",
        );
        let html = to_html(&n.content);
        for target in ["0#m1", "0#m2", "0#m3", "0#m4", "0#m5", "0#m6", "0#m7", "0#m8"] {
            assert!(
                html.contains(&format!(r##"data-yy-target="{target}" class="yy-noteref""##)),
                "expected yy-noteref on {target}: {html}"
            );
        }
        for target in ["0#c1", "0#c2", "0#c3", "0#c4", "1"] {
            assert!(
                !html.contains(&format!(r##"data-yy-target="{target}" class="yy-noteref""##)),
                "unexpected yy-noteref on {target}: {html}"
            );
        }
        assert_eq!(n.sentences[0], "本旨。");
        assert_eq!(n.sentences[1], "湖州其他。");
    }

    #[test]
    fn strips_same_section_footnote_backlinks_from_noterefs() {
        let n = run(
            concat!(
                r##"<div id="chapter"><p>立意本旨。<a id="w8"></a><a href="#m8"><sup class="calibre6">〔一〕</sup></a>"##,
                r##"严严密密<a id="w2"></a><a href="#m2"><sup class="calibre6">[2]</sup></a>。</p>"##,
                r##"<p class="note"><a id="m8"></a><a href="#w8">〔一〕</a> “此开卷第一回也”。</p>"##,
                r##"<div id="m2"><p class="note"><a href="#w2">〔一〕</a> “严严密密”，原抄作双行小字。</p></div>"##,
                r##"<aside epub:type="footnote" id="fn1"><p><a href="#w8">[1]</a> 侧栏注。</p></aside></div>"##,
            ),
            "zh-CN",
        );
        let html = to_html(&n.content);
        assert!(html.contains(r##"data-yy-target="0#m8" class="yy-noteref""##), "{html}");
        assert!(html.contains(r##"data-yy-target="0#m2" class="yy-noteref""##), "{html}");
        assert!(
            !html.contains(r##"data-yy-target="0#w8" class="yy-noteref""##),
            "backlink #w8 must not have yy-noteref: {html}"
        );
        assert!(
            !html.contains(r##"data-yy-target="0#w2" class="yy-noteref""##),
            "backlink #w2 inside div#m2 must not have yy-noteref: {html}"
        );
    }
}
