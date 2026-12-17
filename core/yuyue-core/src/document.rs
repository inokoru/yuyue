//! The document the WebView loads for one section (docs/dev/reader-contract.md §2): the stored
//! normalized content inside the page template, with the page settings on `<html>` so the
//! first layout is already the right one.

use std::fmt::Write as _;

use serde::{Deserialize, Serialize};

use crate::book::Manifest;
use crate::dom::escape;
use crate::epub::{Kind, encode_path};

/// Only the reader's own script runs; book content can load nothing from outside the book.
pub const CSP: &str = "default-src 'self' data: blob:; style-src 'self' 'unsafe-inline' data:; \
    img-src 'self' data: blob:; font-src 'self' data:; script-src 'self'; media-src 'self' data: blob:; \
    connect-src 'self'";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum Paper {
    /// 素白
    Plain,
    /// 暗黑
    Dark,
    /// 纸本
    Kami,
    /// 纸本·夜
    KamiNight,
    /// 鼠尾草: a grey-green paper, laid out like 纸本
    Sage,
    /// 铅纸: a warm-grey, grained monochrome paper (separate from the device-local 墨水屏模式)
    Eink,
}

impl Paper {
    fn css(self) -> &'static str {
        match self {
            Paper::Plain => "plain",
            Paper::Dark => "dark",
            Paper::Kami => "kami",
            Paper::KamiNight => "kaminight",
            Paper::Sage => "sage",
            Paper::Eink => "eink",
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum WritingDirection {
    /// 跟随原书: honours EPUB `page-progression-direction="rtl"` / vertical CSS; horizontal otherwise.
    #[default]
    Auto,
    /// 横排: horizontal top-to-bottom (`horizontal-tb`).
    Horizontal,
    /// 竖排: vertical right-to-left (`vertical-rl`) with right-to-left page progression.
    Vertical,
}

impl WritingDirection {
    pub fn resolves_vertical(self, book_vertical: bool) -> bool {
        match self {
            WritingDirection::Auto => book_vertical,
            WritingDirection::Horizontal => false,
            WritingDirection::Vertical => true,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum LayoutMode {
    /// 翻页
    Paginated,
    /// 滚动
    Scrolled,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum Paging {
    /// The platform's scroll view pages (iOS).
    Native,
    /// CSS scroll snapping inside the WebView (Mac, Android).
    Snap,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum Font {
    Sans,
    Serif,
    Kai,
    /// 霞鹜文楷, an open-source 楷体 the app downloads when it is first chosen.
    #[serde(rename = "wenkai")]
    WenKai,
    /// 原书字体: honour the EPUB's own embedded and stylesheet font families (body, headings, notes, annotations).
    Publisher,
}

/// How the sentence currently being read aloud is highlighted.
/// Every style progresses strictly with the voice ("读到哪里，高亮就在哪里").
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum ReadHighlightStyle {
    /// 文字变色: spoken characters turn into the highlight color as the voice reaches them (default).
    #[default]
    Text,
    /// 底色高亮: soft rounded translucent highlighter wash growing behind spoken words.
    Fill,
    /// 流光扫读: luminous leading-edge wash sweeping across spoken words.
    Sweep,
    /// 聚光专注: gently dims surrounding sentences while the focus highlight grows with the voice.
    Focus,
    /// 墨线: sweeping 2px ink underline growing beneath spoken words.
    Line,
}

impl ReadHighlightStyle {
    pub(crate) fn css(self) -> &'static str {
        match self {
            ReadHighlightStyle::Text => "text",
            ReadHighlightStyle::Fill => "fill",
            ReadHighlightStyle::Sweep => "sweep",
            ReadHighlightStyle::Focus => "focus",
            ReadHighlightStyle::Line => "line",
        }
    }
}

/// Everything that shapes a page. Typography comes from the synced reader settings; the
/// geometry (paging, margins that clear the status bar and floating controls, columns) is
/// decided by each device.
#[derive(Clone, Debug, PartialEq)]
pub struct PageSettings {
    pub paper: Paper,
    /// 我的纸's colours over the preset's (`paper::page_style`).
    pub paper_style: Option<String>,
    /// 纹理 on 我的纸 (`data-yy-texture`).
    pub texture: Option<&'static str>,
    /// Custom background image URL (`/papers/<file>`) when a 我的纸 has one on disk.
    pub bg_image: Option<String>,
    /// Custom background image fit mode (`cover`, `stretch`, `tile`).
    pub bg_image_mode: Option<&'static str>,
    /// Custom background image opacity over `--yy-p-bg` (`0.05..=1.0`).
    pub bg_image_opacity: Option<f64>,
    pub mode: LayoutMode,
    pub paging: Paging,
    /// `None`: the paper's default.
    pub justify: Option<bool>,
    pub indent: Option<bool>,
    /// 中文标点挤压.
    pub compress: bool,
    pub reduced_motion: bool,
    /// CSS pixels.
    pub font_size: f64,
    /// Body font weight (`None` = default; otherwise 100..=900).
    pub font_weight: Option<u16>,
    pub line_height: Option<f64>,
    /// Em after each paragraph.
    pub paragraph_spacing: Option<f64>,
    pub font: Option<Font>,
    /// The CSS family of a face beyond the built-in ones (`fonts::css_family`), drawn before `font`.
    pub font_face: Option<String>,
    /// Left and right page margin, CSS pixels.
    pub margin: f64,
    pub margin_shift: f64,
    pub top: f64,
    pub bottom: f64,
    /// 1, or 2 for 双栏 on wide screens.
    pub columns: u8,
    /// How read-aloud highlights the active sentence.
    pub read_highlight: ReadHighlightStyle,
    /// Resolved read-aloud highlight colors `(light_fg, dark_fg, light_bg, dark_bg)` when custom/preset chosen.
    pub read_highlight_colors: Option<(String, String, String, String)>,
    /// Effective vertical right-to-left layout (`writing-mode: vertical-rl`).
    pub vertical: bool,
}

impl Default for PageSettings {
    fn default() -> Self {
        PageSettings {
            paper: Paper::Plain,
            paper_style: None,
            texture: None,
            bg_image: None,
            bg_image_mode: None,
            bg_image_opacity: None,
            mode: LayoutMode::Paginated,
            paging: Paging::Snap,
            justify: None,
            indent: None,
            compress: true,
            reduced_motion: false,
            font_size: 18.0,
            font_weight: None,
            line_height: None,
            paragraph_spacing: None,
            font: None,
            font_face: None,
            margin: 24.0,
            margin_shift: 0.0,
            top: 56.0,
            bottom: 88.0,
            columns: 1,
            read_highlight: ReadHighlightStyle::Text,
            read_highlight_colors: None,
            vertical: false,
        }
    }
}

/// The full HTML for section `n` of a book, given its stored content (`s/<n>.html`).
pub fn section_document(manifest: &Manifest, n: u32, content: &str, settings: &PageSettings) -> String {
    let section = manifest.sections.get(n as usize);
    let s = settings;
    let effective_mode = if s.vertical { LayoutMode::Paginated } else { s.mode };
    let effective_compress = if s.vertical { false } else { s.compress };
    let mut html = String::with_capacity(content.len() + 2048);
    html.push_str("<!DOCTYPE html>\n");
    let _ = write!(
        html,
        r#"<html lang="{}" data-yy-paper="{}" data-yy-mode="{}" data-yy-paging="{}" data-yy-justify="{}" data-yy-indent="{}" data-yy-compress="{}" data-yy-motion="{}"{}{}{}{}{}{} style="{}">"#,
        escape(&html_lang(manifest.section_lang(n))),
        s.paper.css(),
        match effective_mode {
            LayoutMode::Paginated => "paginated",
            LayoutMode::Scrolled => "scrolled",
        },
        match s.paging {
            Paging::Native => "native",
            Paging::Snap => "snap",
        },
        tristate(s.justify),
        tristate(s.indent),
        u8::from(effective_compress),
        if s.reduced_motion { "reduced" } else { "full" },
        if s.vertical { r#" data-yy-writing="vertical""# } else { "" },
        if s.font_face.is_some() {
            r#" data-yy-font="1""#
        } else {
            match s.font {
                Some(Font::Publisher) => r#" data-yy-font="publisher""#,
                Some(_) => r#" data-yy-font="1""#,
                None => "",
            }
        },
        if s.font_weight.is_some() { r#" data-yy-fw="1""# } else { "" },
        s.texture.map(|t| format!(r#" data-yy-texture="{t}""#)).unwrap_or_default(),
        if s.bg_image.is_some() {
            format!(r#" data-yy-bg-img="1" data-yy-bg-mode="{}""#, s.bg_image_mode.unwrap_or("cover"))
        } else {
            String::new()
        },
        if s.read_highlight == ReadHighlightStyle::Text {
            String::new()
        } else {
            format!(r#" data-yy-ink-style="{}""#, s.read_highlight.css())
        },
        escape(&custom_properties(s)),
    );
    html.push_str("\n<head>\n<meta charset=\"utf-8\">\n");
    let _ = writeln!(html, r#"<meta http-equiv="Content-Security-Policy" content="{CSP}">"#);
    html.push_str(
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, viewport-fit=cover\">\n",
    );
    for style in section.map(|s| s.styles.as_slice()).unwrap_or_default() {
        let _ = writeln!(html, r#"<link rel="stylesheet" href="../r/{}">"#, escape(&encode_path(style)));
    }
    html.push_str("<link rel=\"stylesheet\" href=\"/app/reader.css\">\n</head>\n");
    match section.and_then(|s| s.body_class.as_deref()) {
        Some(class) => {
            let _ = writeln!(html, r#"<body class="{}">"#, escape(class));
        }
        None => html.push_str("<body>\n"),
    }
    let kind = match section.map(|s| s.kind) {
        Some(Kind::Image) => r#" data-kind="image""#,
        Some(Kind::Boilerplate) => r#" data-kind="boilerplate""#,
        _ => "",
    };
    let _ = write!(html, r#"<main id="yy-content" class="yy-section" data-section="{n}"{kind}>"#);
    html.push_str(content);
    html.push_str("</main>\n<script src=\"/app/reader.js\"></script>\n</body>\n</html>\n");
    html
}

/// A bare "zh" leaves the WebView to guess which glyphs to use; mainland forms are the
/// common case when the script couldn't be told from the text.
fn html_lang(lang: &str) -> String {
    if lang.eq_ignore_ascii_case("zh") { "zh-CN".to_string() } else { lang.to_string() }
}

fn tristate(v: Option<bool>) -> &'static str {
    match v {
        None => "auto",
        Some(false) => "0",
        Some(true) => "1",
    }
}

fn custom_properties(s: &PageSettings) -> String {
    let clamp = |v: f64, lo: f64, hi: f64, default: f64| if v.is_finite() { v.clamp(lo, hi) } else { default };
    let mut css = format!(
        "--yy-fs:{}px;--yy-margin:{}px;--yy-top:{}px;--yy-bottom:{}px;--yy-cols:{}",
        round(clamp(s.font_size, 8.0, 96.0, 18.0)),
        round(clamp(s.margin, 0.0, 8192.0, 24.0)),
        round(clamp(s.top, 0.0, 600.0, 56.0)),
        round(clamp(s.bottom, 0.0, 600.0, 88.0)),
        if s.vertical { 1 } else { s.columns.clamp(1, 2) },
    );
    if s.margin_shift.is_finite() && s.margin_shift != 0.0 {
        let bound = s.margin.max(0.0);
        let _ = write!(css, ";--yy-margin-shift:{}px", round(s.margin_shift.clamp(-bound, bound)));
    }
    if let Some(lh) = s.line_height.filter(|v| v.is_finite()) {
        let _ = write!(css, ";--yy-lh:{}", round(lh.clamp(1.0, 4.0)));
    }
    if let Some(fw) = s.font_weight {
        let _ = write!(css, ";--yy-fw:{}", fw.clamp(100, 900));
    }
    if let Some(ps) = s.paragraph_spacing.filter(|v| v.is_finite()) {
        let _ = write!(css, ";--yy-ps:{}em", round(ps.clamp(0.0, 4.0)));
    }
    if s.font_face.is_some() || matches!(s.font, Some(f) if f != Font::Publisher) {
        // CJK faces have poor Latin letters, so Latin text gets a matching Latin face.
        let (name, latin) = match s.font {
            Some(Font::Sans) => ("sans", "sans"),
            Some(Font::Serif) => ("serif", "latin-serif"),
            Some(Font::Kai) => ("kaiti", "latin-serif"),
            Some(Font::WenKai) => ("wenkai", "latin-serif"),
            Some(Font::Publisher) | None => ("p-font", "latin-serif"),
        };
        // A face of its own goes first; the built-in one it reads like fills in what it lacks.
        let face = s.font_face.as_deref().map(|f| format!("{f},")).unwrap_or_default();
        let _ = write!(css, ";--yy-font:{face}var(--yy-{name});--yy-font-en:{face}var(--yy-{latin})");
    }
    if let Some(style) = &s.paper_style {
        let _ = write!(css, ";{style}");
    }
    if let Some(url) = &s.bg_image {
        let _ = write!(css, ";--yy-p-bg-img:url({url})");
        if let Some(op) = s.bg_image_opacity.filter(|v| v.is_finite()) {
            let _ = write!(css, ";--yy-p-bg-alpha:{}", round(op.clamp(0.05, 1.0)));
        }
    }
    if let Some((lf, df, lb, db)) = &s.read_highlight_colors {
        let _ = write!(css, ";--yy-read-l:{lf};--yy-read-d:{df};--yy-read-bg-l:{lb};--yy-read-bg-d:{db}");
    }
    css
}

/// Two decimals at most: "18", "1.85".
fn round(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::book::{Format, SectionInfo};

    fn manifest() -> Manifest {
        let section = |lang: Option<&str>, styles: Vec<&str>, kind| SectionInfo {
            title: None,
            lang: lang.map(str::to_string),
            styles: styles.into_iter().map(str::to_string).collect(),
            body_class: Some("x-ebookmaker \"q\"".into()),
            linear: true,
            kind,
            continued: false,
            sentences: 1,
            units: 1,
            pages: 0,
            ms: 0,
            speech_skip: Vec::new(),
        };
        Manifest {
            version: 1,
            id: "abc".into(),
            format: Format::Epub,
            title: "书".into(),
            authors: vec![],
            language: "zh".into(),
            isbn: None,
            cover: None,
            start: 0,
            sections: vec![
                section(None, vec!["OEBPS/style sheet.css", "__styles/0123.css"], Kind::Text),
                section(Some("en"), vec![], Kind::Image),
            ],
            toc: vec![],
            units: 1,
            read_minutes: 1,
            listen_minutes: 1,
            vertical: Some(false),
        }
    }

    #[test]
    fn document_template() {
        let m = manifest();
        let html = section_document(&m, 0, r#"<p><span class="s" data-s="0">正文。</span></p>"#, &PageSettings::default());
        assert!(html.starts_with("<!DOCTYPE html>\n<html lang=\"zh-CN\" data-yy-paper=\"plain\" data-yy-mode=\"paginated\" data-yy-paging=\"snap\" data-yy-justify=\"auto\" data-yy-indent=\"auto\" data-yy-compress=\"1\" data-yy-motion=\"full\" style=\"--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1\">"), "{html}");
        assert!(html.contains(&format!(r#"<meta http-equiv="Content-Security-Policy" content="{CSP}">"#)));
        assert!(html.contains(r#"<link rel="stylesheet" href="../r/OEBPS/style%20sheet.css">"#), "{html}");
        let publisher = html.find("../r/__styles/0123.css").unwrap();
        assert!(publisher < html.find("/app/reader.css").unwrap(), "the reader's CSS comes last");
        assert!(html.contains(r#"<body class="x-ebookmaker &quot;q&quot;">"#), "{html}");
        assert!(html.contains(r#"<main id="yy-content" class="yy-section" data-section="0"><p><span class="s" data-s="0">正文。</span></p></main>"#));
        assert!(html.trim_end().ends_with("<script src=\"/app/reader.js\"></script>\n</body>\n</html>"));
    }

    #[test]
    fn a_face_goes_before_the_font_it_reads_like() {
        let s = PageSettings { font: Some(Font::Serif), font_face: Some("\"yy-notoserif\"".into()), ..PageSettings::default() };
        assert!(custom_properties(&s).contains("--yy-font:\"yy-notoserif\",var(--yy-serif)"));
        let s = PageSettings { font_face: Some("\"Yuanti SC\"".into()), ..PageSettings::default() };
        assert!(custom_properties(&s).contains("--yy-font:\"Yuanti SC\",var(--yy-p-font)"));
    }

    #[test]
    fn settings_become_attributes() {
        let m = manifest();
        let s = PageSettings {
            paper: Paper::KamiNight,
            paper_style: None,
            texture: None,
            bg_image: None,
            bg_image_mode: None,
            bg_image_opacity: None,
            mode: LayoutMode::Scrolled,
            paging: Paging::Native,
            justify: Some(false),
            indent: Some(true),
            compress: false,
            reduced_motion: true,
            font_size: 20.5,
            font_weight: Some(500),
            line_height: Some(1.857),
            paragraph_spacing: Some(0.5),
            font: Some(Font::Kai),
            font_face: None,
            margin: f64::NAN, margin_shift: 0.0,
            top: 60.0,
            bottom: 90.0,
            columns: 3,
            read_highlight: ReadHighlightStyle::Fill,
            read_highlight_colors: Some(("#B8600E".into(), "#F0B65E".into(), "rgba(184,96,14,0.22)".into(), "rgba(240,182,94,0.30)".into())),
            vertical: false,
        };
        let html = section_document(&m, 1, "", &s);
        assert!(html.contains(r#"<html lang="en" data-yy-paper="kaminight" data-yy-mode="scrolled" data-yy-paging="native" data-yy-justify="0" data-yy-indent="1" data-yy-compress="0" data-yy-motion="reduced" data-yy-font="1" data-yy-fw="1" data-yy-ink-style="fill""#), "{html}");
        assert!(html.contains(r#"style="--yy-fs:20.5px;--yy-margin:24px;--yy-top:60px;--yy-bottom:90px;--yy-cols:2;--yy-lh:1.86;--yy-fw:500;--yy-ps:0.5em;--yy-font:var(--yy-kaiti);--yy-font-en:var(--yy-latin-serif);--yy-read-l:#B8600E;--yy-read-d:#F0B65E;--yy-read-bg-l:rgba(184,96,14,0.22);--yy-read-bg-d:rgba(240,182,94,0.30)""#), "{html}");
        assert!(html.contains(r#"data-section="1" data-kind="image""#));
        // 铅纸 (Paper::Eink) is a regular paper preset; reduced motion is controlled by device settings.
        let lead = PageSettings { paper: Paper::Eink, ..PageSettings::default() };
        assert!(section_document(&m, 0, "", &lead).contains(r#"data-yy-motion="full""#));
        // 我的纸: the preset's typography, its own colours and texture.
        let mine = PageSettings { paper_style: Some("--yy-p-bg:#CCE3CB;color-scheme:light".into()), texture: Some("xuan"), ..PageSettings::default() };
        let html = section_document(&m, 0, "", &mine);
        assert!(html.contains(r#"data-yy-paper="plain""#) && html.contains(r#"data-yy-motion="full" data-yy-texture="xuan" style="#), "{html}");
        assert!(html.contains(";--yy-p-bg:#CCE3CB;color-scheme:light\""), "{html}");

        // 我的纸 with custom background image.
        let img = PageSettings {
            paper_style: Some("--yy-p-bg:#F5F0E1;color-scheme:light".into()),
            bg_image: Some("/papers/a1b2c3d4e5f67890.jpg".into()),
            bg_image_mode: Some("stretch"),
            bg_image_opacity: Some(0.8),
            ..PageSettings::default()
        };
        let html = section_document(&m, 0, "", &img);
        assert!(html.contains(r#"data-yy-bg-img="1" data-yy-bg-mode="stretch""#), "{html}");
        assert!(html.contains(";--yy-p-bg-img:url(/papers/a1b2c3d4e5f67890.jpg);--yy-p-bg-alpha:0.8\""), "{html}");
    }

    #[test]
    fn publisher_font_sets_attribute_without_forcing_reader_font_vars() {
        let m = manifest();
        let s = PageSettings { font: Some(Font::Publisher), font_face: None, ..PageSettings::default() };
        let html = section_document(&m, 0, "", &s);
        assert!(html.contains(r#"data-yy-font="publisher""#), "{html}");
        assert!(!html.contains("--yy-font:"), "{html}");
        assert!(!html.contains("--yy-font-en:"), "{html}");
        assert_eq!(serde_json::to_string(&Font::Publisher).unwrap(), r#""publisher""#);
        assert_eq!(serde_json::from_str::<Font>(r#""publisher""#).unwrap(), Font::Publisher);
    }

    #[test]
    fn vertical_mode_emits_writing_attr_and_forces_paginated_single_column() {
        let m = manifest();
        let s = PageSettings {
            mode: LayoutMode::Scrolled,
            columns: 2,
            compress: true,
            vertical: true,
            ..PageSettings::default()
        };
        let html = section_document(&m, 0, "", &s);
        assert!(html.contains(r#"data-yy-mode="paginated""#), "{html}");
        assert!(html.contains(r#"data-yy-compress="0""#), "{html}");
        assert!(html.contains(r#"data-yy-writing="vertical""#), "{html}");
        assert!(html.contains("--yy-cols:1"), "{html}");
        assert!(WritingDirection::Auto.resolves_vertical(true));
        assert!(!WritingDirection::Auto.resolves_vertical(false));
        assert!(!WritingDirection::Horizontal.resolves_vertical(true));
        assert!(WritingDirection::Vertical.resolves_vertical(false));
    }
}
