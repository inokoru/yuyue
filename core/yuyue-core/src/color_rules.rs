//! 着色规则 & 朗读高亮色板: text coloring rules (e.g. coloring text inside “” or 《》,
//! keywords, or regex matches) and the shared literary color palette used by both coloring rules
//! and read-aloud highlighting.
//!
//! Registers: `color_rule/<id>` · `book` (`""` for all books) / `name` / `kind` / `pattern` /
//! `close` / `includeDelimiters` / `color` / `darkColor` / `style` / `on` / `order` / `deleted`.
//! Under `SyncPart::Settings`, so rules sync and back up across devices.
//!
//! Matching runs per paragraph/block on the rendered section HTML (after replace rules and 简繁
//! conversion), so multi-sentence dialogue like “句子一。句子二。” matches cleanly as one span.
//! Offsets are UTF-16 code units inside each `<span class="s" data-s="K">`, matching `marks.ts`.

use std::collections::BTreeMap;
use std::sync::Arc;

use aho_corasick::{AhoCorasick, AhoCorasickBuilder, MatchKind};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{YuyueCore, check_hex_id, lock, new_hex_id};
use crate::dom::{sentence_of_tag, unescape_html as unescape};
use crate::error::{CoreError, Result};

/// A curated literary reading swatch with paired day/night ink and translucent backdrop colors.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ColorSwatch {
    pub id: String,
    pub name: String,
    /// `#RRGGBB` on light papers.
    pub light: String,
    /// `#RRGGBB` on dark papers.
    pub dark: String,
    /// Soft translucent fill on light papers (`rgba(...)`).
    pub bg_light: String,
    /// Soft translucent fill on dark papers (`rgba(...)`).
    pub bg_dark: String,
}

/// Resolved day/night foreground and soft background pair for a swatch id or custom `#RRGGBB`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ColorPair {
    pub light: String,
    pub dark: String,
    pub bg_light: String,
    pub bg_dark: String,
}

/// How a coloring rule finds text to style.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum ColorRuleKind {
    /// 成对符号包裹, e.g. `“”`, `「」`, `《》`, `（）`, `【】`, `""`.
    #[default]
    Pair,
    /// 指定词句 (plain literal match; multiple terms separated by `\n`, compiled longest-first).
    Keyword,
    /// 正则表达式 (Rust regex).
    Regex,
}

/// Visual emphasis applied to matched spans (all zero-layout-shift).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum ColorRuleStyle {
    /// 纯变色: text color only.
    #[default]
    Text,
    /// 淡底色: text color + soft letter-hugging rounded tint behind the text.
    Tint,
    /// 细下划线: text color + subtle underline.
    Underline,
    /// 波浪线: text color + fine, tight, translucent high-frequency sine wave
    /// (distinct from user vermilion wave highlights on the outer track).
    Wave,
}

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ColorRule {
    /// Empty for an unsaved rule.
    pub id: String,
    /// The book it applies to; `None` for every book.
    pub book: Option<String>,
    /// Optional human-friendly label (e.g. "对话引号").
    pub name: String,
    pub kind: ColorRuleKind,
    /// Opening delimiter (`Pair`), literal term(s) separated by `\n` (`Keyword`), or regex pattern (`Regex`).
    pub pattern: String,
    /// Closing delimiter for `Pair`; ignored for `Keyword` and `Regex`.
    pub close: String,
    /// For `Pair`: color the delimiters too (`“字”`) or only inner text (`字`).
    /// For `Regex`: when false and the regex has capture group 1, color group 1 only.
    pub include_delimiters: bool,
    /// Swatch id (`"indigo"`..`"slate"`) or custom `#RRGGBB`.
    pub color: String,
    /// Optional explicit night-paper `#RRGGBB`; `None` auto-derives a readable night shade.
    pub dark_color: Option<String>,
    pub style: ColorRuleStyle,
    pub enabled: bool,
    /// Lower runs higher in the list (higher visual priority on overlap).
    pub order: f64,
}

/// One of 常用着色规则, ready to add with one tap.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct CommonColorRule {
    pub title: String,
    pub detail: String,
    pub sample: String,
    pub rule: ColorRule,
}

/// A UTF-16 span within a section's sentences (`marks.ts` `{s, o}` coordinate space).
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct ColorSpan {
    pub start_sentence: u32,
    pub start_offset: u32,
    pub end_sentence: u32,
    pub end_offset: u32,
}

/// All matched spans for one enabled rule in one section, ready for `window.yy.setColorLayers`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct SectionColorLayer {
    pub rule_id: String,
    pub light_color: String,
    pub dark_color: String,
    pub light_bg: String,
    pub dark_bg: String,
    pub style: ColorRuleStyle,
    /// Higher wins in `CSS.highlights` when two rules overlap (kept below read-aloud priority 50).
    pub priority: i32,
    pub spans: Vec<ColorSpan>,
}

/// The first match found when previewing a coloring rule.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ColorRuleSample {
    pub section: u32,
    pub sentence: u32,
    pub lead: String,
    pub matched: String,
    pub tail: String,
}

/// Live preview of a coloring rule while editing.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ColorRulePreview {
    pub count: u32,
    pub more: bool,
    pub error: Option<String>,
    pub first: Option<ColorRuleSample>,
}

const PREVIEW_MAX: u32 = 999;
const CONTEXT: usize = 24;

// Hand-tuned vivid yet literary ink-and-paper palette: (id, zh, en, light_hex, dark_hex)
const PALETTE: [(&str, &str, &str, &str, &str); 8] = [
    ("indigo", "靛青", "Indigo", "#1F5CC4", "#7BB6FA"),
    ("amber", "琥珀", "Amber", "#B8600E", "#F0B65E"),
    ("pine", "松绿", "Pine", "#1E7A4D", "#6DD49A"),
    ("crimson", "赤茶", "Crimson", "#C23B34", "#F2847A"),
    ("plum", "紫棠", "Plum", "#7A46AD", "#BD98EB"),
    ("teal", "苍青", "Teal", "#157980", "#68CBD2"),
    ("ochre", "赭石", "Ochre", "#9A5226", "#E2A278"),
    ("slate", "烟灰", "Slate", "#64686F", "#A4A9B0"),
];

#[derive(Clone, Copy, Debug)]
struct Rgb(f64, f64, f64);

impl Rgb {
    fn parse(s: &str) -> Option<Rgb> {
        let raw = s.trim();
        let h = raw.strip_prefix('#').unwrap_or(raw);
        if h.len() != 6 || !h.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let at = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok().map(f64::from);
        Some(Rgb(at(0)?, at(2)?, at(4)?))
    }

    fn hex(self) -> String {
        let c = |v: f64| v.round().clamp(0.0, 255.0) as u8;
        format!("#{:02X}{:02X}{:02X}", c(self.0), c(self.1), c(self.2))
    }

    fn rgba(self, alpha: f64) -> String {
        let c = |v: f64| v.round().clamp(0.0, 255.0) as u8;
        format!("rgba({},{},{},{alpha:.2})", c(self.0), c(self.1), c(self.2))
    }

    fn luminance(self) -> f64 {
        let ch = |v: f64| {
            let v = v / 255.0;
            if v <= 0.03928 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
        };
        0.2126 * ch(self.0) + 0.7152 * ch(self.1) + 0.0722 * ch(self.2)
    }

    fn to_hsl(self) -> (f64, f64, f64) {
        let (r, g, b) = (self.0 / 255.0, self.1 / 255.0, self.2 / 255.0);
        let (max, min) = (r.max(g).max(b), r.min(g).min(b));
        let l = (max + min) / 2.0;
        let d = max - min;
        if d < 1e-9 {
            return (0.0, 0.0, l * 100.0);
        }
        let s = d / (1.0 - (2.0 * l - 1.0).abs());
        let h = if max == r {
            60.0 * ((g - b) / d).rem_euclid(6.0)
        } else if max == g {
            60.0 * ((b - r) / d + 2.0)
        } else {
            60.0 * ((r - g) / d + 4.0)
        };
        (h, s * 100.0, l * 100.0)
    }

    fn from_hsl(h: f64, s: f64, l: f64) -> Rgb {
        let (s, l) = (s.clamp(0.0, 100.0) / 100.0, l.clamp(0.0, 100.0) / 100.0);
        let a = s * l.min(1.0 - l);
        let f = |n: f64| {
            let k = (n + h.rem_euclid(360.0) / 30.0) % 12.0;
            (l - a * (k - 3.0).min(9.0 - k).clamp(-1.0, 1.0)) * 255.0
        };
        Rgb(f(0.0), f(8.0), f(4.0))
    }
}

fn pair_from_rgb(light: Rgb, dark: Rgb) -> ColorPair {
    ColorPair {
        light: light.hex(),
        dark: dark.hex(),
        bg_light: light.rgba(0.22),
        bg_dark: dark.rgba(0.30),
    }
}

/// Curated literary palette shared by read-aloud highlighting and coloring rules.
#[uniffi::export]
pub fn color_palette() -> Vec<ColorSwatch> {
    PALETTE
        .iter()
        .map(|(id, zh, en, light_hex, dark_hex)| {
            let l = Rgb::parse(light_hex).unwrap();
            let d = Rgb::parse(dark_hex).unwrap();
            ColorSwatch {
                id: (*id).to_string(),
                name: crate::i18n::tr(zh, en),
                light: l.hex(),
                dark: d.hex(),
                bg_light: l.rgba(0.22),
                bg_dark: d.rgba(0.30),
            }
        })
        .collect()
}

/// Resolves a swatch id (`"indigo"`..`"slate"`) or custom `#RRGGBB` into paired day/night colors.
#[uniffi::export]
pub fn resolve_color_pair(spec: String, dark_override: Option<String>) -> ColorPair {
    resolve_pair_ref(&spec, dark_override.as_deref())
}

pub(crate) fn resolve_pair_ref(spec: &str, dark_override: Option<&str>) -> ColorPair {
    let trimmed = spec.trim();
    if let Some((_, _, _, lh, dh)) = PALETTE.iter().find(|(id, ..)| id.eq_ignore_ascii_case(trimmed)) {
        let light = Rgb::parse(lh).unwrap();
        let dark = dark_override.and_then(Rgb::parse).unwrap_or_else(|| Rgb::parse(dh).unwrap());
        return pair_from_rgb(light, dark);
    }
    if let Some(rgb) = Rgb::parse(trimmed) {
        let (h, s, l) = rgb.to_hsl();
        let (light, auto_dark) = if rgb.luminance() < 0.28 {
            // Chosen color reads well on light paper; lift lightness for dark paper.
            let dark_l = (72.0 - (s * 0.06)).clamp(66.0, 78.0);
            let dark_s = if s < 8.0 { s } else { s.clamp(38.0, 82.0) };
            (rgb, Rgb::from_hsl(h, dark_s, dark_l))
        } else {
            // Chosen color is bright (better suited to dark paper); deepen for light paper.
            let light_l = l.clamp(28.0, 42.0);
            let light_s = if s < 8.0 { s } else { s.clamp(36.0, 84.0) };
            (Rgb::from_hsl(h, light_s, light_l), rgb)
        };
        let dark = dark_override.and_then(Rgb::parse).unwrap_or(auto_dark);
        return pair_from_rgb(light, dark);
    }
    // Fallback to indigo.
    let (_, _, _, lh, dh) = PALETTE[0];
    pair_from_rgb(Rgb::parse(lh).unwrap(), dark_override.and_then(Rgb::parse).unwrap_or_else(|| Rgb::parse(dh).unwrap()))
}

pub(crate) fn resolve_pair_tuple(spec: &str) -> (String, String, String, String) {
    let p = resolve_pair_ref(spec, None);
    (p.light, p.dark, p.bg_light, p.bg_dark)
}

pub(crate) fn normalize_color_spec(spec: &str) -> Option<String> {
    let t = spec.trim();
    if t.is_empty() {
        return None;
    }
    if let Some((id, ..)) = PALETTE.iter().find(|(id, ..)| id.eq_ignore_ascii_case(t)) {
        return Some((*id).to_string());
    }
    Rgb::parse(t).map(Rgb::hex)
}

// ---------- Rule compilation & matching ----------

pub(crate) enum CompiledRule {
    Pair { open: String, close: String, include_delimiters: bool },
    Keyword { ac: AhoCorasick },
    Regex { re: Regex, capture_inner: bool },
}

pub(crate) struct PreparedColorRule {
    pub(crate) rule_id: String,
    pub(crate) style: ColorRuleStyle,
    pub(crate) pair: ColorPair,
    pub(crate) priority: i32,
    pub(crate) compiled: CompiledRule,
}

/// Splits a `Keyword` rule's `pattern` into unique non-empty trimmed terms (one per line),
/// preserving insertion order. Single-term patterns stay a 1-element slice.
pub(crate) fn parse_keyword_terms(pattern: &str) -> Vec<&str> {
    let mut out = Vec::new();
    for raw in pattern.split('\n') {
        let term = raw.trim();
        if !term.is_empty() && !out.contains(&term) {
            out.push(term);
        }
    }
    out
}

fn compile_rule(rule: &ColorRule) -> std::result::Result<CompiledRule, String> {
    match rule.kind {
        ColorRuleKind::Pair => {
            if rule.pattern.is_empty() || rule.close.is_empty() {
                return Err(crate::i18n::tr("请填写起始和结束符号", "Enter both opening and closing symbols"));
            }
            Ok(CompiledRule::Pair {
                open: rule.pattern.clone(),
                close: rule.close.clone(),
                include_delimiters: rule.include_delimiters,
            })
        }
        ColorRuleKind::Keyword => {
            let mut terms = parse_keyword_terms(&rule.pattern);
            if terms.is_empty() {
                return Err(crate::i18n::tr("请输入要着色的词句", "Type the text to color"));
            }
            // Match longer terms first so overlapping names (e.g. full name + short name) color completely.
            terms.sort_by(|a, b| b.len().cmp(&a.len()));
            let ac = AhoCorasickBuilder::new()
                .match_kind(MatchKind::LeftmostFirst)
                .build(&terms)
                .map_err(|_| crate::i18n::tr("词条数量过多，请拆分为多条规则", "Too many terms — split into multiple rules"))?;
            Ok(CompiledRule::Keyword { ac })
        }
        ColorRuleKind::Regex => {
            if rule.pattern.is_empty() {
                return Err(crate::i18n::tr("请输入正则表达式", "Type a regular expression"));
            }
            let re = Regex::new(&rule.pattern).map_err(|e| match e {
                regex::Error::Syntax(_) => crate::i18n::tr("正则表达式语法有误", "The regular expression isn't valid"),
                regex::Error::CompiledTooBig(_) => crate::i18n::tr("正则表达式过于复杂", "The regular expression is too complex"),
                _ => crate::i18n::tr("无法解析该正则表达式", "The regular expression can't be used"),
            })?;
            Ok(CompiledRule::Regex {
                capture_inner: !rule.include_delimiters && re.captures_len() > 1,
                re,
            })
        }
    }
}

fn is_multiparagraph_quote_opener(open: &str) -> bool {
    matches!(open, "“" | "「" | "『")
}

/// Finds non-empty `(byte_start, byte_end)` matches inside `text`.
fn find_matches(compiled: &CompiledRule, text: &str) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    match compiled {
        CompiledRule::Keyword { ac } => {
            for m in ac.find_iter(text) {
                if m.start() < m.end() {
                    out.push((m.start(), m.end()));
                }
            }
        }
        CompiledRule::Regex { re, capture_inner } => {
            if *capture_inner {
                for caps in re.captures_iter(text) {
                    if let Some(m) = caps.get(1).or_else(|| caps.get(0))
                        && m.start() < m.end()
                    {
                        out.push((m.start(), m.end()));
                    }
                }
            } else {
                for m in re.find_iter(text) {
                    if m.start() < m.end() {
                        out.push((m.start(), m.end()));
                    }
                }
            }
        }
        CompiledRule::Pair { open, close, include_delimiters } => {
            if open == close {
                let mut pos = 0;
                while let Some(rel_a) = text[pos..].find(open.as_str()) {
                    let a = pos + rel_a;
                    let after_a = a + open.len();
                    let Some(rel_b) = text[after_a..].find(close.as_str()) else { break };
                    let b = after_a + rel_b;
                    let end = b + close.len();
                    let (s, e) = if *include_delimiters { (a, end) } else { (after_a, b) };
                    if s < e {
                        out.push((s, e));
                    }
                    pos = end;
                }
            } else {
                let mut pos = 0;
                let mut depth: usize = 0;
                let mut start_open: usize = 0;
                let mut start_inner: usize = 0;
                while pos < text.len() {
                    let next_open = text[pos..].find(open.as_str()).map(|i| pos + i);
                    let next_close = text[pos..].find(close.as_str()).map(|i| pos + i);
                    match (next_open, next_close) {
                        (Some(o), Some(c)) if o < c => {
                            if depth == 0 {
                                start_open = o;
                                start_inner = o + open.len();
                            }
                            depth += 1;
                            pos = o + open.len();
                        }
                        (_, Some(c)) if depth > 0 => {
                            depth -= 1;
                            let end_close = c + close.len();
                            if depth == 0 {
                                let (s, e) = if *include_delimiters { (start_open, end_close) } else { (start_inner, c) };
                                if s < e {
                                    out.push((s, e));
                                }
                            }
                            pos = end_close;
                        }
                        (_, Some(c)) => {
                            // Stray closing delimiter with depth == 0: skip past it.
                            pos = c + close.len();
                        }
                        (Some(o), None) => {
                            if depth == 0 {
                                start_open = o;
                                start_inner = o + open.len();
                            }
                            depth += 1;
                            pos = o + open.len();
                        }
                        (None, None) => break,
                    }
                }
                // Chinese multi-paragraph dialogue: a paragraph opening with “ / 「 / 『 and no closing
                // quote runs to the end of the paragraph.
                if depth > 0
                    && is_multiparagraph_quote_opener(open)
                    && text[..start_open].trim().is_empty()
                {
                    let (s, e) = if *include_delimiters { (start_open, text.len()) } else { (start_inner, text.len()) };
                    if s < e {
                        out.push((s, e));
                    }
                }
            }
        }
    }
    out
}

// ---------- Paragraph extraction from section HTML ----------

struct CharLoc {
    byte_start: usize,
    byte_end: usize,
    /// `Some((sentence_id, utf16_start, utf16_end))` for characters inside a spoken sentence.
    sentence: Option<(u32, u32, u32)>,
}

struct Paragraph {
    text: String,
    locs: Vec<CharLoc>,
}

impl Paragraph {
    fn span_for_bytes(&self, b_start: usize, b_end: usize) -> Option<ColorSpan> {
        let mut first: Option<(u32, u32)> = None;
        let mut last: Option<(u32, u32)> = None;
        let idx = self.locs.partition_point(|loc| loc.byte_end <= b_start);
        for loc in &self.locs[idx..] {
            if loc.byte_start >= b_end {
                break;
            }
            if let Some((s, u0, u1)) = loc.sentence {
                if first.is_none() {
                    first = Some((s, u0));
                }
                last = Some((s, u1));
            }
        }
        let (s0, o0) = first?;
        let (s1, o1) = last?;
        if s0 == s1 && o0 >= o1 {
            return None;
        }
        Some(ColorSpan {
            start_sentence: s0,
            start_offset: o0,
            end_sentence: s1,
            end_offset: o1,
        })
    }
}

fn tag_name(raw: &str) -> (&str, bool) {
    let inner = raw.trim_start_matches('<').trim_end_matches('>').trim();
    let (closing, rest) = match inner.strip_prefix('/') {
        Some(r) => (true, r.trim_start()),
        None => (false, inner),
    };
    let name = rest.split(|c: char| c.is_ascii_whitespace() || c == '/').next().unwrap_or("");
    (name, closing)
}

fn is_block_boundary_lower(lower: &str) -> bool {
    matches!(
        lower,
        "p" | "div" | "li" | "blockquote" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "dd" | "dt" | "td" | "th" | "figcaption" | "section" | "article" | "aside" | "pre" | "br" | "hr"
    )
}

fn is_noteref_tag(tag: &str) -> bool {
    tag.contains("yy-noteref")
}

fn is_skipped_block_tag(tag: &str) -> bool {
    tag.contains("yy-meta") || tag.contains("yy-footnote")
}

/// Extracts paragraphs with exact per-sentence UTF-16 offset maps from normalized section HTML
/// (handles nested `<a>`/`<div>` without mismatching skip depth).
fn extract_paragraphs_clean(html: &str) -> Vec<Paragraph> {
    let mut paragraphs = Vec::new();
    let mut cur_text = String::new();
    let mut cur_locs: Vec<CharLoc> = Vec::new();
    let mut sentence_utf16: BTreeMap<u32, u32> = BTreeMap::new();
    let mut span_stack: Vec<Option<u32>> = Vec::new();
    // Depth of active skipped subtrees (`rt`, `rp`, `svg`, `math`, `a.yy-noteref`, `.yy-meta`, `.yy-footnote`, `.yy-md-*`).
    let mut skip_depth: usize = 0;
    // Stack of open elements `(lowercased_tag, was_skip)` so stray closing tags never unwind skip_depth.
    let mut tag_stack: Vec<(String, bool)> = Vec::new();

    let flush = |text: &mut String, locs: &mut Vec<CharLoc>, out: &mut Vec<Paragraph>| {
        if locs.iter().any(|l| l.sentence.is_some()) {
            out.push(Paragraph {
                text: std::mem::take(text),
                locs: std::mem::take(locs),
            });
        } else {
            text.clear();
            locs.clear();
        }
    };

    let mut rest = html;
    while !rest.is_empty() {
        if rest.starts_with('<') {
            let end = rest.find('>').map_or(rest.len(), |e| e + 1);
            let raw = &rest[..end];
            rest = &rest[end..];
            if raw.starts_with("<!--") || raw.starts_with("<!") {
                continue;
            }
            let self_closing = raw.ends_with("/>");
            let (name, closing) = tag_name(raw);
            let lower = name.to_ascii_lowercase();
            let is_void = self_closing || matches!(lower.as_str(), "br" | "hr" | "img" | "meta" | "link" | "input" | "source" | "wbr");

            if is_block_boundary_lower(&lower) {
                flush(&mut cur_text, &mut cur_locs, &mut paragraphs);
            }

            if lower == "span" && !is_void {
                if closing {
                    span_stack.pop();
                } else {
                    span_stack.push(sentence_of_tag(raw));
                }
            }

            if !is_void {
                if closing {
                    if tag_stack.iter().any(|(open_tag, _)| open_tag == &lower) {
                        while let Some((open_tag, was_skip)) = tag_stack.pop() {
                            if was_skip {
                                skip_depth = skip_depth.saturating_sub(1);
                            }
                            if open_tag == lower {
                                break;
                            }
                        }
                    }
                } else {
                    let skips = matches!(lower.as_str(), "rt" | "rp" | "svg" | "math")
                        || is_noteref_tag(raw)
                        || is_skipped_block_tag(raw)
                        || raw.contains("yy-md-task")
                        || raw.contains("yy-md-img-fallback")
                        || raw.contains("yy-md-net-img");
                    if skips {
                        skip_depth += 1;
                    }
                    tag_stack.push((lower, skips));
                }
            }
        } else {
            let end = rest.find('<').unwrap_or(rest.len());
            let raw = &rest[..end];
            rest = &rest[end..];
            if skip_depth > 0 || raw.is_empty() {
                continue;
            }
            let decoded: std::borrow::Cow<'_, str> = if raw.contains('&') {
                std::borrow::Cow::Owned(unescape(raw))
            } else {
                std::borrow::Cow::Borrowed(raw)
            };
            let active_sentence = span_stack.iter().rev().find_map(|s| *s);
            let mut u16_entry = active_sentence.map(|s| (s, sentence_utf16.entry(s).or_insert(0)));
            cur_text.reserve(decoded.len());
            for ch in decoded.chars() {
                let byte_start = cur_text.len();
                cur_text.push(ch);
                let byte_end = cur_text.len();
                let u_len = ch.len_utf16() as u32;
                let sentence = u16_entry.as_mut().map(|(s, entry)| {
                    let u0 = **entry;
                    **entry += u_len;
                    (*s, u0, **entry)
                });
                cur_locs.push(CharLoc { byte_start, byte_end, sentence });
            }
        }
    }
    flush(&mut cur_text, &mut cur_locs, &mut paragraphs);
    paragraphs
}

// ---------- Store serialization ----------

fn rule_from(id: &str, f: &BTreeMap<String, Value>) -> Option<ColorRule> {
    let book = f.get("book").and_then(Value::as_str).unwrap_or_default();
    let kind: ColorRuleKind = f
        .get("kind")
        .and_then(|v| serde_json::from_value(v.clone()).ok())
        .unwrap_or(ColorRuleKind::Pair);
    let style: ColorRuleStyle = f
        .get("style")
        .and_then(|v| serde_json::from_value(v.clone()).ok())
        .unwrap_or(ColorRuleStyle::Text);
    Some(ColorRule {
        id: id.to_string(),
        book: (!book.is_empty()).then(|| book.to_string()),
        name: f.get("name").and_then(Value::as_str).unwrap_or_default().to_string(),
        kind,
        pattern: f.get("pattern")?.as_str()?.to_string(),
        close: f.get("close").and_then(Value::as_str).unwrap_or_default().to_string(),
        include_delimiters: f.get("includeDelimiters").and_then(Value::as_bool).unwrap_or(true),
        color: f.get("color").and_then(Value::as_str).unwrap_or("indigo").to_string(),
        dark_color: f.get("darkColor").and_then(Value::as_str).filter(|s| !s.is_empty()).map(str::to_string),
        style,
        enabled: f.get("on").and_then(Value::as_bool).unwrap_or(true),
        order: f.get("order").and_then(Value::as_f64).unwrap_or(0.0),
    })
}

fn new_id() -> String { new_hex_id() }
fn check_id(id: &str) -> Result<()> { check_hex_id(id, "color_rule") }

fn pair_template(name: &str, open: &str, close: &str, color: &str, style: ColorRuleStyle) -> ColorRule {
    ColorRule {
        id: String::new(),
        book: None,
        name: name.to_string(),
        kind: ColorRuleKind::Pair,
        pattern: open.to_string(),
        close: close.to_string(),
        include_delimiters: true,
        color: color.to_string(),
        dark_color: None,
        style,
        enabled: true,
        order: 0.0,
    }
}

fn sample_snippet(text: &str, start: usize, end: usize, section: u32, sentence: u32) -> ColorRuleSample {
    let lead: Vec<char> = text[..start].chars().collect();
    let tail: Vec<char> = text[end..].chars().collect();
    let from = lead.len().saturating_sub(CONTEXT);
    let to = tail.len().min(CONTEXT);
    ColorRuleSample {
        section,
        sentence,
        lead: format!("{}{}", if from > 0 { "……" } else { "" }, lead[from..].iter().collect::<String>()),
        matched: text[start..end].to_string(),
        tail: format!("{}{}", tail[..to].iter().collect::<String>(), if to < tail.len() { "……" } else { "" }),
    }
}

#[uniffi::export]
impl YuyueCore {
    /// A book's own coloring rules (`Some`), or the ones for every book (`None`), ordered top-down.
    pub fn color_rules(&self, book: Option<String>) -> Result<Vec<ColorRule>> {
        if let Some(b) = &book {
            self.book_dir(b)?;
        }
        Ok(self.all_color_rules()?.into_iter().filter(|r| r.book == book).collect())
    }

    /// Saves a coloring rule (new when `id` is empty, updated otherwise).
    pub fn save_color_rule(&self, mut rule: ColorRule) -> Result<ColorRule> {
        if rule.kind == ColorRuleKind::Keyword {
            rule.pattern = parse_keyword_terms(&rule.pattern).join("\n");
        }
        compile_rule(&rule).map_err(|detail| CoreError::Invalid { detail })?;
        if let Some(b) = &rule.book {
            self.book_dir(b)?;
        }
        rule.color = normalize_color_spec(&rule.color).unwrap_or_else(|| "indigo".to_string());
        rule.dark_color = rule.dark_color.as_deref().and_then(|s| Rgb::parse(s).map(Rgb::hex));
        if rule.id.is_empty() {
            rule.id = new_id();
            let last = self
                .all_color_rules()?
                .iter()
                .filter(|r| r.book == rule.book)
                .map(|r| r.order)
                .fold(0.0, f64::max);
            rule.order = last + 1.0;
        } else {
            check_id(&rule.id)?;
        }
        lock(&self.store).set_fields(
            &format!("color_rule/{}", rule.id),
            &[
                ("book", json!(rule.book.clone().unwrap_or_default())),
                ("name", json!(rule.name)),
                ("kind", json!(rule.kind)),
                ("pattern", json!(rule.pattern)),
                ("close", json!(rule.close)),
                ("includeDelimiters", json!(rule.include_delimiters)),
                ("color", json!(rule.color)),
                ("darkColor", json!(rule.dark_color.clone().unwrap_or_default())),
                ("style", json!(rule.style)),
                ("on", json!(rule.enabled)),
                ("order", json!(rule.order)),
                ("deleted", json!(false)),
            ],
        )?;
        Ok(rule)
    }

    pub fn set_color_rule_enabled(&self, id: String, enabled: bool) -> Result<()> {
        check_id(&id)?;
        lock(&self.store).set(&format!("color_rule/{id}"), "on", json!(enabled))
    }

    /// Moves a coloring rule to run at `order` (lower runs first = higher visual priority).
    pub fn move_color_rule(&self, id: String, order: f64) -> Result<()> {
        check_id(&id)?;
        lock(&self.store).set(&format!("color_rule/{id}"), "order", json!(order))
    }

    pub fn delete_color_rule(&self, id: String) -> Result<()> {
        check_id(&id)?;
        lock(&self.store).set(&format!("color_rule/{id}"), "deleted", json!(true))
    }

    pub fn restore_color_rule(&self, id: String) -> Result<()> {
        check_id(&id)?;
        lock(&self.store).set(&format!("color_rule/{id}"), "deleted", json!(false))
    }

    /// Curated one-tap coloring presets (dialogue quotes, book titles, notes, brackets).
    pub fn common_color_rules(&self) -> Vec<CommonColorRule> {
        let tr = crate::i18n::tr;
        vec![
            CommonColorRule {
                title: tr("双引号对话", "Dialogue quotes “…”"),
                detail: tr("让“……”内的人物对白与旁白自然区分", "Distinguish spoken dialogue inside “…” from narration"),
                sample: tr("他说：“我买几个橘子去。”", "He said, “I will fetch some oranges.”"),
                rule: pair_template(&tr("双引号对话", "Dialogue “…”"), "“", "”", "indigo", ColorRuleStyle::Text),
            },
            CommonColorRule {
                title: tr("直角引号对话", "Corner quotes 「…」"),
                detail: tr("适配繁体与日系排版的「……」对话", "Style dialogue inside 「…」 corner brackets"),
                sample: tr("她轻声道：「今晚月色真美。」", "She whispered, 「The moon is lovely tonight.」"),
                rule: pair_template(&tr("直角引号对话", "Dialogue 「…」"), "「", "」", "teal", ColorRuleStyle::Text),
            },
            CommonColorRule {
                title: tr("书名号", "Book titles 《…》"),
                detail: tr("突出文中提到的典籍、篇名与作品", "Highlight book titles and works inside 《…》"),
                sample: tr("案头摊着一本《红楼梦》。", "A copy of 《Dream of the Red Chamber》 lay open."),
                rule: pair_template(&tr("书名号", "Titles 《…》"), "《", "》", "amber", ColorRuleStyle::Text),
            },
            CommonColorRule {
                title: tr("括号注释", "Parenthetical notes (…)"),
                detail: tr("将（……）内的括注与补充说明调成柔和烟灰", "Soften asides and notes inside (…)"),
                sample: tr("此处的典故（见前文第三回）颇有深意。", "This allusion (see Chapter 3) carries weight."),
                rule: pair_template(&tr("括号注释", "Notes (…)"), "（", "）", "slate", ColorRuleStyle::Text),
            },
            CommonColorRule {
                title: tr("方括号提示", "System brackets 【…】"),
                detail: tr("用松绿淡底突出【……】内的提示与面板", "Emphasize 【…】 notices or panels with a soft pine tint"),
                sample: tr("【提示：已领悟新技能】", "【Notice: New skill unlocked】"),
                rule: pair_template(&tr("方括号提示", "Brackets 【…】"), "【", "】", "pine", ColorRuleStyle::Tint),
            },
            CommonColorRule {
                title: tr("英文双引号", "Straight quotes \"…\""),
                detail: tr("突出外文书籍中的双引号对白", "Color dialogue enclosed in straight \"…\" quotes"),
                sample: "“Wait,” she said. \"Is he married?\"".to_string(),
                rule: pair_template(&tr("英文双引号", "Quotes \"…\""), "\"", "\"", "indigo", ColorRuleStyle::Text),
            },
        ]
    }

    /// Live preview for a rule being edited. When `book` is `Some`, scans the actual book;
    /// when `None` (global settings), runs against a curated literary sample passage.
    pub fn preview_color_rule(&self, book: Option<String>, rule: ColorRule) -> Result<ColorRulePreview> {
        let mut preview = ColorRulePreview { count: 0, more: false, error: None, first: None };
        let empty = match rule.kind {
            ColorRuleKind::Pair => rule.pattern.is_empty() || rule.close.is_empty(),
            ColorRuleKind::Keyword => parse_keyword_terms(&rule.pattern).is_empty(),
            ColorRuleKind::Regex => rule.pattern.is_empty(),
        };
        if empty {
            return Ok(preview);
        }
        let compiled = match compile_rule(&rule) {
            Ok(c) => c,
            Err(e) => {
                preview.error = Some(e);
                return Ok(preview);
            }
        };
        let Some(book_id) = book else {
            let sample = crate::i18n::tr(
                "他说：“我买几个橘子去。你就在此地，不要走动。”（摘自《背影》）【批注：父爱如山】「你好」\"Hello\"",
                "He said, “I will fetch some oranges. Wait right here.” (from 《Back View》) 【Note: classic】 「Hi」 \"Hello\"",
            );
            for (s, e) in find_matches(&compiled, &sample) {
                preview.count += 1;
                if preview.first.is_none() {
                    preview.first = Some(sample_snippet(&sample, s, e, 0, 0));
                }
            }
            return Ok(preview);
        };

        let dir = self.book_dir(&book_id)?;
        let detail = self.book(book_id.clone())?;
        let text_rules = self.rules_for(&book_id, false)?;
        let Ok(mut reader) = crate::book::SectionReader::open(&dir) else {
            return Ok(preview);
        };
        for (i, section) in detail.sections.iter().enumerate() {
            if section.sentences == 0 {
                continue;
            }
            let Ok(raw_html) = reader.html(i as u32) else { continue };
            let html = text_rules.apply_html(&raw_html);
            for para in extract_paragraphs_clean(&html) {
                for (b_start, b_end) in find_matches(&compiled, &para.text) {
                    let Some(span) = para.span_for_bytes(b_start, b_end) else { continue };
                    if preview.count == PREVIEW_MAX {
                        preview.more = true;
                        return Ok(preview);
                    }
                    preview.count += 1;
                    if preview.first.is_none() {
                        preview.first = Some(sample_snippet(&para.text, b_start, b_end, i as u32, span.start_sentence));
                    }
                }
            }
        }
        Ok(preview)
    }

    /// Computes all active coloring layers for one section of a book, ready for `window.yy.setColorLayers`.
    pub fn section_color_layers(&self, book_id: String, section: u32) -> Result<Vec<SectionColorLayer>> {
        self.book_dir(&book_id)?;
        let prepared = self.prepared_color_rules_for(&book_id)?;
        if prepared.is_empty() {
            return Ok(Vec::new());
        }
        let html = self.transformed_section_html(&book_id, section)?;
        let paragraphs = extract_paragraphs_clean(&html);
        if paragraphs.is_empty() {
            return Ok(Vec::new());
        }
        let mut layers = Vec::new();
        for rule in prepared.iter() {
            let mut spans = Vec::new();
            for para in &paragraphs {
                for (b_start, b_end) in find_matches(&rule.compiled, &para.text) {
                    if let Some(span) = para.span_for_bytes(b_start, b_end) {
                        spans.push(span);
                    }
                }
            }
            if spans.is_empty() {
                continue;
            }
            layers.push(SectionColorLayer {
                rule_id: rule.rule_id.clone(),
                light_color: rule.pair.light.clone(),
                dark_color: rule.pair.dark.clone(),
                light_bg: rule.pair.bg_light.clone(),
                dark_bg: rule.pair.bg_dark.clone(),
                style: rule.style,
                priority: rule.priority,
                spans,
            });
        }
        Ok(layers)
    }
}

impl YuyueCore {
    fn all_color_rules(&self) -> Result<Vec<ColorRule>> {
        let prefix = "color_rule/";
        let entities = self.read_store()?.entities(prefix)?;
        let mut out: Vec<ColorRule> = entities
            .into_iter()
            .filter(|(_, f)| f.get("deleted") != Some(&json!(true)))
            .filter_map(|(e, f)| rule_from(e.strip_prefix(prefix)?, &f))
            .collect();
        out.sort_by(|a, b| a.order.total_cmp(&b.order).then_with(|| a.id.cmp(&b.id)));
        Ok(out)
    }

    /// Enabled coloring rules for `book`, highest visual priority first:
    /// per-book rules top-down, then all-book rules top-down.
    fn active_color_rules_for(&self, book: &str) -> Result<Vec<ColorRule>> {
        let all = self.all_color_rules()?;
        Ok(all
            .iter()
            .filter(|r| r.enabled && r.book.as_deref() == Some(book))
            .chain(all.iter().filter(|r| r.enabled && r.book.is_none()))
            .cloned()
            .collect())
    }

    /// Cached compiled coloring rules for `book`, invalidated whenever `color_rules_gen` changes.
    fn prepared_color_rules_for(&self, book: &str) -> Result<Arc<Vec<PreparedColorRule>>> {
        let rev = self.color_rules_gen();
        if let Some((cached_rev, cached)) = lock(&self.color_rules_cache).get(book) {
            if *cached_rev == rev {
                return Ok(cached.clone());
            }
        }
        let active = self.active_color_rules_for(book)?;
        let mut prepared = Vec::with_capacity(active.len());
        for (idx, rule) in active.iter().enumerate() {
            let Ok(compiled) = compile_rule(rule) else { continue };
            let pair = resolve_pair_ref(&rule.color, rule.dark_color.as_deref());
            // Top rules get higher priority (up to 40, safely below read-aloud 50 / word 60 / search 80).
            let priority = (40_i32 - idx as i32).max(1);
            prepared.push(PreparedColorRule {
                rule_id: rule.id.clone(),
                style: rule.style,
                pair,
                priority,
                compiled,
            });
        }
        let prepared = Arc::new(prepared);
        let mut cache = lock(&self.color_rules_cache);
        if cache.len() >= 16 && !cache.contains_key(book) {
            cache.clear();
        }
        cache.insert(book.to_string(), (rev, prepared.clone()));
        Ok(prepared)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("yuyue-color-rules-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().into_owned()
    }

    #[test]
    fn resolves_palette_and_custom_hex_day_night_pairs() {
        let palette = color_palette();
        assert_eq!(palette.len(), 8);
        let amber = resolve_color_pair("amber".into(), None);
        assert_eq!(amber.light, "#B8600E");
        assert_eq!(amber.dark, "#F0B65E");
        assert!(amber.bg_light.starts_with("rgba("));
        assert!(amber.bg_dark.starts_with("rgba("));

        // Dark custom color stays as-is on light paper and lifts cleanly on dark paper.
        let custom = resolve_color_pair("#1A4E8A".into(), None);
        assert_eq!(custom.light, "#1A4E8A");
        assert_ne!(custom.dark, "#1A4E8A");
        assert!(Rgb::parse(&custom.dark).unwrap().luminance() > 0.35);

        // Explicit dark override wins.
        let custom_override = resolve_color_pair("#1A4E8A".into(), Some("#99CCFF".into()));
        assert_eq!(custom_override.dark, "#99CCFF");
    }

    #[test]
    fn pair_rule_matches_multi_sentence_quotes_and_respects_include_delimiters() {
        let html = r#"<p><span class="s" data-s="0">他说：“我买几个橘子去。</span><span class="s" data-s="1">你就在此地，不要走动。”</span><span class="s" data-s="2">我看那边月台。</span></p>"#;
        let paras = extract_paragraphs_clean(html);
        assert_eq!(paras.len(), 1);

        let with_quotes = compile_rule(&pair_template("对话", "“", "”", "indigo", ColorRuleStyle::Text)).unwrap();
        let m1 = find_matches(&with_quotes, &paras[0].text);
        assert_eq!(m1.len(), 1);
        let span1 = paras[0].span_for_bytes(m1[0].0, m1[0].1).unwrap();
        assert_eq!(span1, ColorSpan { start_sentence: 0, start_offset: 3, end_sentence: 1, end_offset: 12 });

        let mut inner_rule = pair_template("对话内部", "“", "”", "amber", ColorRuleStyle::Text);
        inner_rule.include_delimiters = false;
        let inner_only = compile_rule(&inner_rule).unwrap();
        let m2 = find_matches(&inner_only, &paras[0].text);
        let span2 = paras[0].span_for_bytes(m2[0].0, m2[0].1).unwrap();
        assert_eq!(span2, ColorSpan { start_sentence: 0, start_offset: 4, end_sentence: 1, end_offset: 11 });
    }

    #[test]
    fn handles_multi_paragraph_dialogue_nested_brackets_and_utf16_emoji() {
        let html = r#"<p><span class="s" data-s="0">“第一段😀话。</span></p><p><span class="s" data-s="1">“第二段。”</span></p><p><span class="s" data-s="2">注释（外（内）外）完毕。</span></p>"#;
        let paras = extract_paragraphs_clean(html);
        assert_eq!(paras.len(), 3);

        let quotes = compile_rule(&pair_template("对话", "“", "”", "indigo", ColorRuleStyle::Text)).unwrap();
        let m0 = find_matches(&quotes, &paras[0].text);
        assert_eq!(m0.len(), 1);
        // UTF-16 length of "“第一段😀话。" = 1+3+2+2 = 8
        assert_eq!(
            paras[0].span_for_bytes(m0[0].0, m0[0].1).unwrap(),
            ColorSpan { start_sentence: 0, start_offset: 0, end_sentence: 0, end_offset: 8 }
        );

        let parens = compile_rule(&pair_template("括号", "（", "）", "slate", ColorRuleStyle::Text)).unwrap();
        let m2 = find_matches(&parens, &paras[2].text);
        assert_eq!(m2.len(), 1);
        assert_eq!(&paras[2].text[m2[0].0..m2[0].1], "（外（内）外）");
    }

    #[test]
    fn skips_ruby_and_noteref_when_computing_offsets() {
        let html = r#"<p><span class="s" data-s="0">读<ruby>书<rt>shū</rt></ruby><a class="yy-noteref">1</a>“好”</span></p>"#;
        let paras = extract_paragraphs_clean(html);
        assert_eq!(paras[0].text, "读书“好”");
        let quotes = compile_rule(&pair_template("对话", "“", "”", "indigo", ColorRuleStyle::Text)).unwrap();
        let m = find_matches(&quotes, &paras[0].text);
        assert_eq!(
            paras[0].span_for_bytes(m[0].0, m[0].1).unwrap(),
            ColorSpan { start_sentence: 0, start_offset: 2, end_sentence: 0, end_offset: 5 }
        );
    }

    #[test]
    fn crud_priority_preview_and_section_layers_work_end_to_end() {
        let dir = temp("crud");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let book = core
            .import_book(format!("{}/../../fixtures/books/beiying.txt", env!("CARGO_MANIFEST_DIR")))
            .unwrap();

        // Common presets all compile cleanly.
        assert!(core.common_color_rules().len() >= 5);
        for c in core.common_color_rules() {
            assert!(compile_rule(&c.rule).is_ok(), "{}", c.title);
        }

        // Global quote rule + per-book keyword rule.
        let q_rule = core
            .save_color_rule(pair_template("对话", "“", "”", "indigo", ColorRuleStyle::Text))
            .unwrap();
        let mut kw = ColorRule {
            id: String::new(),
            book: Some(book.id.clone()),
            name: "父亲".into(),
            kind: ColorRuleKind::Keyword,
            pattern: "父亲".into(),
            close: String::new(),
            include_delimiters: true,
            color: "crimson".into(),
            dark_color: None,
            style: ColorRuleStyle::Tint,
            enabled: true,
            order: 0.0,
        };
        kw = core.save_color_rule(kw).unwrap();

        assert_eq!(core.color_rules(None).unwrap().len(), 1);
        assert_eq!(core.color_rules(Some(book.id.clone())).unwrap().len(), 1);

        // Live preview on real book and global sample.
        let p_book = core.preview_color_rule(Some(book.id.clone()), q_rule.clone()).unwrap();
        assert!(p_book.count > 0 && p_book.first.is_some() && p_book.error.is_none());
        let p_global = core.preview_color_rule(None, q_rule.clone()).unwrap();
        assert!(p_global.count >= 1 && p_global.first.is_some());

        // Section layers: per-book rule has higher priority than global rule.
        let layers = core.section_color_layers(book.id.clone(), 0).unwrap();
        assert_eq!(layers.len(), 2);
        assert_eq!(layers[0].rule_id, kw.id);
        assert_eq!(layers[1].rule_id, q_rule.id);
        assert!(layers[0].priority > layers[1].priority);

        // Disable, delete, restore roundtrip.
        core.set_color_rule_enabled(kw.id.clone(), false).unwrap();
        assert_eq!(core.section_color_layers(book.id.clone(), 0).unwrap().len(), 1);
        core.delete_color_rule(kw.id.clone()).unwrap();
        assert!(core.color_rules(Some(book.id.clone())).unwrap().is_empty());
        core.restore_color_rule(kw.id.clone()).unwrap();
        assert_eq!(core.color_rules(Some(book.id.clone())).unwrap().len(), 1);

        // Reorder and invalid regex rejection.
        core.move_color_rule(q_rule.id.clone(), -1.0).unwrap();
        assert_eq!(core.color_rules(None).unwrap()[0].order, -1.0);
        let bad = ColorRule {
            kind: ColorRuleKind::Regex,
            pattern: "[".into(),
            ..q_rule
        };
        assert!(core.save_color_rule(bad.clone()).is_err());
        assert!(core.preview_color_rule(None, bad).unwrap().error.is_some());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn keyword_rule_matches_multiple_newline_terms_longest_first_and_escapes_metachars() {
        let html = r#"<p><span class="s" data-s="0">Mr. Darcy met MrX Darcy, while 贾宝玉与宝玉同在，还有(a+b)。</span></p>"#;
        let paras = extract_paragraphs_clean(html);
        assert_eq!(paras.len(), 1);

        let rule = ColorRule {
            id: String::new(),
            book: None,
            name: String::new(),
            kind: ColorRuleKind::Keyword,
            // Deliberately unsorted, with duplicate, blank line, spaces inside English phrase, and regex metachars.
            pattern: " 宝玉 \n\n贾宝玉\n宝玉\nMr. Darcy\n(a+b)\n".into(),
            close: String::new(),
            include_delimiters: true,
            color: "pine".into(),
            dark_color: None,
            style: ColorRuleStyle::Tint,
            enabled: true,
            order: 0.0,
        };
        let compiled = compile_rule(&rule).unwrap();
        let matches: Vec<&str> = find_matches(&compiled, &paras[0].text)
            .into_iter()
            .map(|(s, e)| &paras[0].text[s..e])
            .collect();
        // "Mr. Darcy" matches literally (not "MrX Darcy"); "贾宝玉" matches whole 3-char name before "宝玉"; "(a+b)" matches literally.
        assert_eq!(matches, vec!["Mr. Darcy", "贾宝玉", "宝玉", "(a+b)"]);

        // Saving normalizes whitespace, empty lines, and duplicates while preserving order.
        let dir = temp("multi-keyword");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let saved = core.save_color_rule(rule).unwrap();
        assert_eq!(saved.pattern, "宝玉\n贾宝玉\nMr. Darcy\n(a+b)");

        // Whitespace-only keyword rule is rejected on save and produces empty preview without error.
        let blank_kw = ColorRule { pattern: " \n  \n".into(), ..saved.clone() };
        assert!(core.save_color_rule(blank_kw.clone()).is_err());
        let pv = core.preview_color_rule(None, blank_kw).unwrap();
        assert_eq!(pv.count, 0);
        assert!(pv.error.is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn wave_style_persists_and_surfaces_in_section_layers() {
        let dir = temp("wave-style");
        let core = YuyueCore::open(dir.clone(), "Mac".into(), "macos".into()).unwrap();
        let fixture = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/books/beiying.epub")
            .to_string_lossy()
            .into_owned();
        let book = core.import_book(fixture).unwrap();
        let detail = core.book(book.id.clone()).unwrap();

        let saved = core
            .save_color_rule(pair_template("对话波浪", "“", "”", "#C0504D", ColorRuleStyle::Wave))
            .unwrap();
        assert_eq!(saved.style, ColorRuleStyle::Wave);

        let listed = core.color_rules(None).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].style, ColorRuleStyle::Wave);

        let mut saw_wave_layer = false;
        for sec in 0..(detail.sections.len() as u32) {
            let layers = core.section_color_layers(book.id.clone(), sec).unwrap();
            if layers.iter().any(|l| l.rule_id == saved.id && l.style == ColorRuleStyle::Wave && !l.spans.is_empty()) {
                saw_wave_layer = true;
                break;
            }
        }
        assert!(saw_wave_layer, "expected wave color rule to emit at least one section layer");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
