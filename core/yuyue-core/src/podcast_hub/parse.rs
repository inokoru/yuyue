//! Podcast RSS 2.0, Podcasting 2.0, OPML, SRT/WebVTT/JSON transcripts, and webpage metadata
//! parsers. Pure Rust, zero network I/O.

use roxmltree::Node;
use serde_json::Value;

use crate::audiobook::anchor::HeardWord;
use crate::error::{CoreError, Result};

/// A transcript file referenced by `<podcast:transcript>`.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct PodcastTranscriptLink {
    pub url: String,
    pub mime_type: String,
    pub language: Option<String>,
}

/// A chapter from `<podcast:chapters>` JSON or Podlove Simple Chapters.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize, uniffi::Record)]
pub struct PodcastChapter {
    pub title: String,
    pub start_sec: f64,
    pub end_sec: Option<f64>,
}

/// A person from `<podcast:person>`.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize, uniffi::Record)]
pub struct PodcastPerson {
    pub name: String,
    pub role: Option<String>,
}

/// One episode parsed from an external podcast RSS feed.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ParsedPodcastEpisode {
    pub guid: String,
    pub title: String,
    pub summary: String,
    pub shownotes: String,
    pub audio_url: String,
    pub audio_mime: String,
    pub duration_sec: u32,
    pub published_at: i64,
    pub artwork_url: Option<String>,
    pub episode_number: Option<String>,
    pub transcripts: Vec<PodcastTranscriptLink>,
    pub chapters_url: Option<String>,
    pub chapters: Vec<PodcastChapter>,
    pub people: Vec<PodcastPerson>,
}

/// A parsed external podcast RSS feed.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ParsedPodcastFeed {
    pub title: String,
    pub author: String,
    pub summary: String,
    pub language: String,
    pub link: Option<String>,
    pub artwork_url: Option<String>,
    pub episodes: Vec<ParsedPodcastEpisode>,
}

/// An OPML subscription outline.
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct OpmlFeed {
    pub title: String,
    pub xml_url: String,
    pub html_url: Option<String>,
}

/// A timed word or character span within `MagazineSentence.text_orig`, using UTF-16 code unit
/// offsets so Swift, Kotlin, and C# can slice and highlight spans safely even with emoji.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize, uniffi::Record)]
pub struct SubtitleWord {
    pub start_u16: u32,
    pub end_u16: u32,
    pub t0: f64,
    pub t1: f64,
}

/// A single sentence parsed from SRT / WebVTT / LRC / JSON transcripts or on-device ASR.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize, uniffi::Record)]
pub struct MagazineSentence {
    pub id: String,
    pub speaker: Option<String>,
    pub text_orig: String,
    pub text_trans: Option<String>,
    pub coach_note: Option<String>,
    pub t0: f64,
    pub t1: f64,
    /// When set ("ad", "intro", "outro", "banter"), the reader folds consecutive skipped lines.
    pub skip_reason: Option<String>,
    /// Optional clickable anchor into a book on the user's shelf.
    pub book_id: Option<String>,
    pub book_title: Option<String>,
    pub book_section: Option<u32>,
    pub book_sentence: Option<u32>,
    pub book_quote: Option<String>,
    /// Word/character-level timings within `text_orig` (exact when available from ASR, enhanced
    /// LRC, WebVTT inline timestamps, or JSON `words`; estimated otherwise).
    #[serde(default)]
    #[uniffi(default = [])]
    pub words: Vec<SubtitleWord>,
}

/// Metadata extracted from a single-episode webpage HTML (og:*, audio tags, JSON-LD).
#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct ParsedWebEpisode {
    pub title: String,
    pub show_title: String,
    pub summary: String,
    pub audio_url: Option<String>,
    pub rss_url: Option<String>,
    pub artwork_url: Option<String>,
    pub duration_sec: u32,
}

fn child_text(node: Node<'_, '_>, name: &str) -> Option<String> {
    node.children()
        .find(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case(name))
        .and_then(|n| collect_text(n))
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn child_text_ns(node: Node<'_, '_>, local: &str, ns_hint: &str) -> Option<String> {
    node.children()
        .find(|n| {
            n.is_element()
                && n.tag_name().name().eq_ignore_ascii_case(local)
                && n.tag_name().namespace().is_some_and(|ns| ns.to_ascii_lowercase().contains(ns_hint))
        })
        .and_then(|n| collect_text(n))
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn collect_text(node: Node<'_, '_>) -> Option<String> {
    let mut out = String::new();
    for desc in node.descendants() {
        if desc.is_text() {
            if let Some(t) = desc.text() {
                out.push_str(t);
            }
        }
    }
    if out.trim().is_empty() { None } else { Some(out) }
}

/// Strips HTML tags and collapses excessive blank lines into clean readable plain text.
pub fn strip_html(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut in_tag = false;
    let mut tag_buf = String::new();
    for ch in raw.chars() {
        match ch {
            '<' => {
                in_tag = true;
                tag_buf.clear();
            }
            '>' if in_tag => {
                in_tag = false;
                let t = tag_buf.trim().to_ascii_lowercase();
                if t.starts_with("br") || t.starts_with("/p") || t.starts_with("/div") || t.starts_with("/li") || t.starts_with("p ") || t == "p" {
                    if !out.ends_with('\n') {
                        out.push('\n');
                    }
                }
            }
            _ if in_tag => tag_buf.push(ch),
            _ => out.push(ch),
        }
    }
    let decoded = decode_entities(&out);
    let mut lines = Vec::new();
    for line in decoded.lines() {
        let trimmed = line.split_whitespace().collect::<Vec<_>>().join(" ");
        if !trimmed.is_empty() {
            lines.push(trimmed);
        }
    }
    lines.join("\n")
}

fn decode_entities(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&nbsp;", " ")
        .replace("&#x27;", "'")
        .replace("&#8217;", "’")
        .replace("&#8220;", "“")
        .replace("&#8221;", "”")
        .replace("&#8212;", "—")
}

/// Parses `<itunes:duration>` ("1:42:06", "45:10", "3620") into seconds.
pub fn parse_duration_sec(raw: &str) -> u32 {
    let s = raw.trim();
    if s.is_empty() {
        return 0;
    }
    if let Ok(secs) = s.parse::<f64>() {
        return secs.max(0.0).round() as u32;
    }
    let parts: Vec<f64> = s.split(':').filter_map(|p| p.trim().parse::<f64>().ok()).collect();
    match parts.as_slice() {
        [m, sec] => (m * 60.0 + sec).max(0.0).round() as u32,
        [h, m, sec] => (h * 3600.0 + m * 60.0 + sec).max(0.0).round() as u32,
        _ => 0,
    }
}

/// Parses RFC 2822 / ISO 8601 date strings to Unix milliseconds (reusing `feed.rs` logic style).
pub fn parse_pubdate_ms(raw: &str) -> i64 {
    let s = raw.trim();
    if s.is_empty() {
        return 0;
    }
    // ISO 8601: YYYY-MM-DD(THH:MM:SS)?
    if s.len() >= 10 && s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-' {
        if let (Some(Ok(y)), Some(Ok(m)), Some(Ok(d))) = (
            s.get(0..4).map(str::parse::<i64>),
            s.get(5..7).map(str::parse::<i64>),
            s.get(8..10).map(str::parse::<i64>),
        ) {
            let (hh, mm, ss) = if s.get(11..19).is_some_and(|t| t.is_ascii() && t.as_bytes()[2] == b':' && t.as_bytes()[5] == b':') {
                (
                    s.get(11..13).and_then(|x| x.parse::<i64>().ok()).unwrap_or(0),
                    s.get(14..16).and_then(|x| x.parse::<i64>().ok()).unwrap_or(0),
                    s.get(17..19).and_then(|x| x.parse::<i64>().ok()).unwrap_or(0),
                )
            } else {
                (0, 0, 0)
            };
            return ymd_hms_to_ms(y, m, d, hh, mm, ss);
        }
    }
    // RFC 2822: "Thu, 14 Nov 2026 08:30:00 +0000"
    let after_comma = s.split_once(',').map(|x| x.1).unwrap_or(s).trim();
    let toks: Vec<&str> = after_comma.split_whitespace().collect();
    if toks.len() >= 3 {
        let day = toks[0].parse::<i64>().ok();
        let mon = month_num(toks[1]);
        let year = toks[2].parse::<i64>().ok().map(|y| if y < 100 { 2000 + y } else { y });
        if let (Some(d), Some(m), Some(y)) = (day, mon, year) {
            let (hh, mm, ss) = toks
                .get(3)
                .map(|t| {
                    let p: Vec<i64> = t.split(':').filter_map(|x| x.parse().ok()).collect();
                    (p.first().copied().unwrap_or(0), p.get(1).copied().unwrap_or(0), p.get(2).copied().unwrap_or(0))
                })
                .unwrap_or((0, 0, 0));
            return ymd_hms_to_ms(y, m, d, hh, mm, ss);
        }
    }
    0
}

fn month_num(s: &str) -> Option<i64> {
    match s.get(0..3)?.to_ascii_lowercase().as_str() {
        "jan" => Some(1),
        "feb" => Some(2),
        "mar" => Some(3),
        "apr" => Some(4),
        "may" => Some(5),
        "jun" => Some(6),
        "jul" => Some(7),
        "aug" => Some(8),
        "sep" => Some(9),
        "oct" => Some(10),
        "nov" => Some(11),
        "dec" => Some(12),
        _ => None,
    }
}

fn ymd_hms_to_ms(y: i64, m: i64, d: i64, hh: i64, mm: i64, ss: i64) -> i64 {
    // Howard Hinnant's civil-from-days inverse.
    let y = y - if m <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = m + if m > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    let secs = days * 86400 + hh * 3600 + mm * 60 + ss;
    secs * 1000
}

fn artwork_of(node: Node<'_, '_>) -> Option<String> {
    for child in node.children().filter(|n| n.is_element()) {
        let name = child.tag_name().name();
        if name.eq_ignore_ascii_case("image") {
            if let Some(href) = child.attribute("href").filter(|s| !s.trim().is_empty()) {
                return Some(href.trim().to_string());
            }
            if let Some(url) = child_text(child, "url") {
                return Some(url);
            }
        }
        if name.eq_ignore_ascii_case("thumbnail") {
            if let Some(url) = child.attribute("url").filter(|s| !s.trim().is_empty()) {
                return Some(url.trim().to_string());
            }
        }
    }
    None
}

/// Parses a Podcast RSS 2.0 / Podcasting 2.0 XML document.
#[uniffi::export]
pub fn parse_podcast_rss(xml: String) -> Result<ParsedPodcastFeed> {
    let cleaned = xml.trim_start_matches('\u{feff}').trim();
    let doc = roxmltree::Document::parse(cleaned).map_err(|_| {
        CoreError::bad_book(crate::i18n::tr(
            "无法解析该播客订阅源，请确认链接是否为有效的 RSS 地址",
            "Couldn't parse this podcast feed. Check that the link is a valid RSS URL.",
        ))
    })?;
    let root = doc.root_element();
    let channel = root
        .children()
        .find(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case("channel"))
        .unwrap_or(root);

    let title = child_text(channel, "title")
        .unwrap_or_else(|| crate::i18n::tr("未命名播客", "Untitled Podcast"));
    let author = child_text_ns(channel, "author", "itunes")
        .or_else(|| child_text(channel, "author"))
        .or_else(|| child_text(channel, "managingEditor"))
        .unwrap_or_default();
    let summary = child_text_ns(channel, "summary", "itunes")
        .or_else(|| child_text(channel, "description"))
        .map(|s| strip_html(&s))
        .unwrap_or_default();
    let language = child_text(channel, "language").unwrap_or_else(|| "auto".to_string());
    let link = child_text(channel, "link");
    let artwork_url = artwork_of(channel);

    let mut episodes = Vec::new();
    for item in channel.children().filter(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case("item")) {
        let enclosure = item.children().find(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case("enclosure"));
        let Some(enc) = enclosure else { continue };
        let Some(audio_url) = enc.attribute("url").map(str::trim).filter(|s| !s.is_empty()) else { continue };
        let audio_mime = enc.attribute("type").unwrap_or("audio/mpeg").trim().to_string();

        let ep_title = child_text(item, "title")
            .unwrap_or_else(|| crate::i18n::tr("未命名单集", "Untitled Episode"));
        let guid = child_text(item, "guid").unwrap_or_else(|| audio_url.to_string());
        let raw_notes = child_text_ns(item, "encoded", "content")
            .or_else(|| child_text(item, "description"))
            .or_else(|| child_text_ns(item, "summary", "itunes"))
            .unwrap_or_default();
        let shownotes = strip_html(&raw_notes);
        let ep_summary = child_text_ns(item, "subtitle", "itunes")
            .or_else(|| child_text_ns(item, "summary", "itunes"))
            .map(|s| strip_html(&s))
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| shownotes.lines().next().unwrap_or("").chars().take(120).collect());

        let duration_sec = child_text_ns(item, "duration", "itunes")
            .or_else(|| child_text(item, "duration"))
            .map(|d| parse_duration_sec(&d))
            .unwrap_or(0);
        let published_at = child_text(item, "pubDate").map(|d| parse_pubdate_ms(&d)).unwrap_or(0);
        let ep_artwork = artwork_of(item).or_else(|| artwork_url.clone());
        let episode_number = child_text_ns(item, "episode", "itunes");

        let mut transcripts = Vec::new();
        let mut chapters_url = None;
        let mut chapters = Vec::new();
        let mut people = Vec::new();

        for child in item.children().filter(|n| n.is_element()) {
            let local = child.tag_name().name();
            if local.eq_ignore_ascii_case("transcript") {
                if let Some(url) = child.attribute("url").map(str::trim).filter(|s| !s.is_empty()) {
                    transcripts.push(PodcastTranscriptLink {
                        url: url.to_string(),
                        mime_type: child.attribute("type").unwrap_or("text/vtt").trim().to_string(),
                        language: child.attribute("language").map(|s| s.trim().to_string()),
                    });
                }
            } else if local.eq_ignore_ascii_case("chapters") {
                if let Some(url) = child.attribute("url").map(str::trim).filter(|s| !s.is_empty()) {
                    chapters_url = Some(url.to_string());
                } else {
                    // Podlove Simple Chapters: <psc:chapters><psc:chapter start="..." title="..."/>
                    for ch in child.children().filter(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case("chapter")) {
                        if let (Some(start), Some(t)) = (ch.attribute("start"), ch.attribute("title")) {
                            chapters.push(PodcastChapter {
                                title: t.trim().to_string(),
                                start_sec: parse_timestamp_sec(start),
                                end_sec: None,
                            });
                        }
                    }
                }
            } else if local.eq_ignore_ascii_case("person") {
                if let Some(name) = collect_text(child).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
                    people.push(PodcastPerson {
                        name,
                        role: child.attribute("role").map(|s| s.trim().to_string()),
                    });
                }
            }
        }

        // Fallback: parse timestamps from shownotes when no explicit chapters exist.
        if chapters.is_empty() {
            chapters = extract_chapters_from_shownotes(&shownotes);
        }

        episodes.push(ParsedPodcastEpisode {
            guid,
            title: ep_title,
            summary: ep_summary,
            shownotes,
            audio_url: audio_url.to_string(),
            audio_mime,
            duration_sec,
            published_at,
            artwork_url: ep_artwork,
            episode_number,
            transcripts,
            chapters_url,
            chapters,
            people,
        });
    }

    Ok(ParsedPodcastFeed { title, author, summary, language, link, artwork_url, episodes })
}

/// Parses an OPML file (exported from Overcast, Apple Podcasts, Pocket Casts, Xiaoyuzhou, etc.).
#[uniffi::export]
pub fn parse_podcast_opml(xml: String) -> Result<Vec<OpmlFeed>> {
    let cleaned = xml.trim_start_matches('\u{feff}').trim();
    let doc = roxmltree::Document::parse(cleaned).map_err(|_| {
        CoreError::bad_book(crate::i18n::tr(
            "无法解析该 OPML 文件，请确认文件格式完整",
            "Couldn't parse this OPML file. Check that the file is complete.",
        ))
    })?;
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for node in doc.descendants().filter(|n| n.is_element() && n.tag_name().name().eq_ignore_ascii_case("outline")) {
        let xml_url = node
            .attribute("xmlUrl")
            .or_else(|| node.attribute("xmlurl"))
            .map(str::trim)
            .filter(|s| !s.is_empty());
        let Some(url) = xml_url else { continue };
        if !seen.insert(url.to_string()) {
            continue;
        }
        let title = node
            .attribute("title")
            .or_else(|| node.attribute("text"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(url)
            .to_string();
        let html_url = node.attribute("htmlUrl").or_else(|| node.attribute("htmlurl")).map(|s| s.trim().to_string());
        out.push(OpmlFeed { title, xml_url: url.to_string(), html_url });
    }
    Ok(out)
}

/// Decodes raw subtitle file bytes (UTF-8 / UTF-8 BOM / UTF-16 LE & BE / GBK / Big5 / etc.).
pub fn decode_subtitle_bytes(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(rest).into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        let (cow, _, _) = encoding_rs::UTF_16LE.decode(rest);
        return cow.into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        let (cow, _, _) = encoding_rs::UTF_16BE.decode(rest);
        return cow.into_owned();
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_string();
    }
    let mut det = chardetng::EncodingDetector::new(chardetng::Iso2022JpDetection::Allow);
    det.feed(bytes, true);
    let enc = det.guess(None, chardetng::Utf8Detection::Allow);
    let (cow, _, _) = enc.decode(bytes);
    cow.into_owned()
}

use crate::text::is_cjk;

fn is_opening_punct(c: char) -> bool {
    matches!(c, '“' | '‘' | '「' | '『' | '《' | '（' | '【' | '(' | '[' | '{')
}

fn is_closing_or_trailing_punct(c: char) -> bool {
    matches!(
        c,
        '，' | ',' | '、' | '：' | ':' | '；' | ';' | '。' | '.' | '！' | '!' | '？' | '?' | '…'
            | '”' | '’' | '」' | '』' | '》' | '）' | '】' | ')' | ']' | '}' | '—' | '·'
    )
}

fn punct_pause_weight(c: char) -> f64 {
    match c {
        '。' | '.' | '！' | '!' | '？' | '?' | '…' => 0.55,
        '，' | ',' | '、' | '：' | ':' | '；' | ';' | '—' => 0.35,
        _ => 0.1,
    }
}

fn is_word_joiner(c: char) -> bool {
    matches!(c, '\'' | '’' | '-')
}

/// Estimates per-character (CJK) / per-word (Latin) `SubtitleWord` spans across `[t0, t1]`,
/// weighted by spoken length and punctuation pauses so plain SRT/VTT/Studio lines still support
/// smooth word-by-word follow-along.
#[uniffi::export]
pub fn estimate_subtitle_words(text: String, t0: f64, t1: f64) -> Vec<SubtitleWord> {
    if text.trim().is_empty() || !t0.is_finite() || !t1.is_finite() || t1 <= t0 {
        return Vec::new();
    }
    let chars: Vec<(u32, u32, char)> = {
        let mut out = Vec::new();
        let mut u16_pos = 0u32;
        for ch in text.chars() {
            let len = ch.len_utf16() as u32;
            out.push((u16_pos, u16_pos + len, ch));
            u16_pos += len;
        }
        out
    };

    struct Unit {
        start_u16: u32,
        end_u16: u32,
        weight: f64,
    }

    let mut units: Vec<Unit> = Vec::new();
    let mut pending_start: Option<u32> = None;
    let mut i = 0usize;

    while i < chars.len() {
        let (s_u16, e_u16, ch) = chars[i];
        if ch.is_whitespace() {
            if let Some(ps) = pending_start.take() {
                if let Some(last) = units.last_mut() {
                    last.end_u16 = s_u16;
                } else {
                    units.push(Unit { start_u16: ps, end_u16: s_u16, weight: 0.2 });
                }
            }
            i += 1;
            continue;
        }

        if is_opening_punct(ch) {
            if pending_start.is_none() {
                pending_start = Some(s_u16);
            }
            i += 1;
            continue;
        }

        if is_cjk(ch) {
            let start = pending_start.take().unwrap_or(s_u16);
            units.push(Unit { start_u16: start, end_u16: e_u16, weight: 1.0 });
            i += 1;
            continue;
        }

        if ch.is_alphanumeric() {
            let start = pending_start.take().unwrap_or(s_u16);
            let mut end = e_u16;
            let mut char_count = 1usize;
            i += 1;
            while i < chars.len() {
                let (_, ne, nc) = chars[i];
                if !is_cjk(nc) && nc.is_alphanumeric() {
                    end = ne;
                    char_count += 1;
                    i += 1;
                } else if is_word_joiner(nc)
                    && i + 1 < chars.len()
                    && !is_cjk(chars[i + 1].2)
                    && chars[i + 1].2.is_alphanumeric()
                {
                    end = ne;
                    i += 1;
                } else {
                    break;
                }
            }
            let w = (char_count.clamp(2, 12) as f64).powf(0.75);
            units.push(Unit { start_u16: start, end_u16: end, weight: w });
            continue;
        }

        if is_closing_or_trailing_punct(ch) {
            if let Some(last) = units.last_mut() {
                last.end_u16 = e_u16;
                last.weight += punct_pause_weight(ch);
            } else {
                let start = pending_start.take().unwrap_or(s_u16);
                units.push(Unit { start_u16: start, end_u16: e_u16, weight: 0.3 });
            }
            i += 1;
            continue;
        }

        // Other symbol / quote / emoji.
        let start = pending_start.take().unwrap_or(s_u16);
        units.push(Unit { start_u16: start, end_u16: e_u16, weight: 0.6 });
        i += 1;
    }

    if let Some(ps) = pending_start.take() {
        let end = chars.last().map(|c| c.1).unwrap_or(ps);
        if let Some(last) = units.last_mut() {
            last.end_u16 = end;
        } else if end > ps {
            units.push(Unit { start_u16: ps, end_u16: end, weight: 0.3 });
        }
    }

    if units.is_empty() {
        return Vec::new();
    }

    let total_w: f64 = units.iter().map(|u| u.weight).sum::<f64>().max(1e-6);
    let dur = t1 - t0;
    let mut acc = 0.0f64;
    let last_idx = units.len() - 1;
    let mut out = Vec::with_capacity(units.len());
    for (idx, u) in units.into_iter().enumerate() {
        let wt0 = if idx == 0 { t0 } else { t0 + dur * (acc / total_w) };
        acc += u.weight;
        let wt1 = if idx == last_idx { t1 } else { t0 + dur * (acc / total_w) };
        out.push(SubtitleWord {
            start_u16: u.start_u16,
            end_u16: u.end_u16,
            t0: wt0,
            t1: wt1.max(wt0),
        });
    }
    out
}

/// Groups word-level ASR output (`HeardWord` from Cohere Transcribe 2.0 / Apple SpeechTranscriber / Whisper)
/// into punctuated `MagazineSentence`s while preserving exact word/character-level `SubtitleWord`
/// timings for word-by-word follow-along.
fn is_unspaced_cjk_char(c: char) -> bool {
    matches!(
        c as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x3FFFF
            | 0x3040..=0x30FF | 0x31F0..=0x31FF
            | 0x3100..=0x312F | 0x31A0..=0x31BF
            | 0x3005 | 0x3007
    )
}

#[uniffi::export]
pub fn podcast_sentences_from_words(
    words: Vec<HeardWord>,
    default_speaker: Option<String>,
    language: String,
) -> Vec<MagazineSentence> {
    let cleaned: Vec<HeardWord> = words
        .into_iter()
        .filter_map(|mut w| {
            let trimmed = w.text.trim().to_string();
            if trimmed.is_empty() || !w.t0.is_finite() || !w.t1.is_finite() {
                return None;
            }
            let t0 = w.t0.max(0.0);
            let t1 = w.t1.max(t0 + 0.04);
            w.text = trimmed;
            w.t0 = t0;
            w.t1 = t1;
            Some(w)
        })
        .collect();
    if cleaned.is_empty() {
        return Vec::new();
    }

    let primary_lang = language
        .trim()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let is_cjk_lang = match primary_lang.as_str() {
        "zh" | "ja" | "yue" => true,
        "" | "auto" => {
            let mut unspaced = 0usize;
            let mut spaced = 0usize;
            for w in cleaned.iter().take(64) {
                for ch in w.text.chars() {
                    if is_unspaced_cjk_char(ch) {
                        unspaced += 1;
                    } else if ch.is_alphabetic() {
                        spaced += 1;
                    }
                }
            }
            unspaced > spaced
        }
        _ => false,
    };
    let speaker = default_speaker
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    let mut out: Vec<MagazineSentence> = Vec::new();
    let mut buf = String::new();
    let mut cur_words: Vec<SubtitleWord> = Vec::new();
    let mut seg_start = cleaned[0].t0;
    let mut seg_end = cleaned[0].t1;

    let flush = |out: &mut Vec<MagazineSentence>,
                 buf: &mut String,
                 cur_words: &mut Vec<SubtitleWord>,
                 seg_start: f64,
                 seg_end: f64,
                 speaker: &Option<String>| {
        let text = buf.trim().to_string();
        if !text.is_empty() {
            let t1 = seg_end.max(seg_start + 0.5);
            let mut wlist = std::mem::take(cur_words);
            if wlist.is_empty() {
                wlist = estimate_subtitle_words(text.clone(), seg_start, t1);
            }
            out.push(MagazineSentence {
                id: format!("tr-{}", out.len()),
                speaker: speaker.clone(),
                text_orig: text,
                text_trans: None,
                coach_note: None,
                t0: seg_start,
                t1,
                skip_reason: None,
                book_id: None,
                book_title: None,
                book_section: None,
                book_sentence: None,
                book_quote: None,
                words: wlist,
            });
        }
        buf.clear();
        cur_words.clear();
    };

    for (idx, w) in cleaned.iter().enumerate() {
        if buf.is_empty() {
            seg_start = w.t0;
        } else {
            let first_ch = w.text.chars().next();
            let last_ch = buf.chars().last();
            let starts_closing = first_ch.is_some_and(is_closing_or_trailing_punct);
            let needs_space = if starts_closing {
                false
            } else if !is_cjk_lang {
                true
            } else {
                // In CJK mode, still put a space between two adjacent ASCII/Latin words.
                last_ch.is_some_and(|c| c.is_ascii_alphanumeric())
                    && first_ch.is_some_and(|c| c.is_ascii_alphanumeric())
            };
            if needs_space {
                buf.push(' ');
            }
        }

        let start_u16 = buf.encode_utf16().count() as u32;
        buf.push_str(&w.text);
        let end_u16 = buf.encode_utf16().count() as u32;

        // If a single ASR segment bundles multiple unspaced CJK characters (Han/Kana, not Korean
        // Hangul), split it evenly into per-character `SubtitleWord` spans.
        let cjk_count = w.text.chars().filter(|&c| is_unspaced_cjk_char(c)).count();
        let has_latin = w.text.chars().any(|c| c.is_ascii_alphanumeric());
        if cjk_count >= 2 && !has_latin {
            let sub = estimate_subtitle_words(w.text.clone(), w.t0, w.t1);
            if !sub.is_empty() {
                for mut sw in sub {
                    sw.start_u16 += start_u16;
                    sw.end_u16 += start_u16;
                    cur_words.push(sw);
                }
            } else {
                cur_words.push(SubtitleWord { start_u16, end_u16, t0: w.t0, t1: w.t1 });
            }
        } else {
            cur_words.push(SubtitleWord { start_u16, end_u16, t0: w.t0, t1: w.t1 });
        }

        seg_end = w.t1;

        let ends_punct = w
            .text
            .chars()
            .last()
            .is_some_and(|c| matches!(c, '。' | '？' | '！' | '.' | '?' | '!' | '；' | ';'));
        let long_pause = idx + 1 < cleaned.len() && (cleaned[idx + 1].t0 - w.t1) > 1.4;
        let char_len = buf.chars().count();
        let too_long = (seg_end - seg_start) >= 14.0 || char_len >= if is_cjk_lang { 72 } else { 160 };

        if ends_punct || long_pause || too_long {
            flush(&mut out, &mut buf, &mut cur_words, seg_start, seg_end, &speaker);
        }
    }
    flush(&mut out, &mut buf, &mut cur_words, seg_start, seg_end, &speaker);
    out
}

/// Assigns speaker labels (e.g. `"说话人 A"` / `"Speaker A"`) to transcribed podcast sentences
/// using timestamp overlap against Sortformer `SpeakerTurn` segments, remapping speaker IDs in
/// chronological order of first appearance and smoothing brief `< 1.0s` sandwiched flickers.
#[uniffi::export]
pub fn podcast_assign_speakers(
    mut sentences: Vec<MagazineSentence>,
    mut turns: Vec<crate::cohere_asr::SpeakerTurn>,
    speaker_prefix: String,
) -> Vec<MagazineSentence> {
    if sentences.is_empty() || turns.is_empty() {
        return sentences;
    }
    turns.sort_by(|a, b| a.t0.total_cmp(&b.t0).then_with(|| a.t1.total_cmp(&b.t1)));
    let prefix = speaker_prefix.trim();
    let label_prefix = if prefix.is_empty() { "Speaker" } else { prefix };

    // 1. Find best overlapping raw speaker_id per sentence.
    let mut raw_ids: Vec<Option<u32>> = vec![None; sentences.len()];
    for (idx, sent) in sentences.iter().enumerate() {
        let s0 = sent.t0;
        let s1 = sent.t1.max(s0 + 0.05);
        let mut best_id: Option<u32> = None;
        let mut best_overlap = 0.0f64;
        // Accumulate total overlap per speaker across all turns intersecting this sentence.
        let mut sums: [(u32, f64); 8] = [(0, 0.0); 8];
        let mut n_sums = 0usize;
        for turn in &turns {
            if turn.t1 <= s0 {
                continue;
            }
            if turn.t0 >= s1 {
                break;
            }
            let ov = s1.min(turn.t1) - s0.max(turn.t0);
            if ov <= 0.0 {
                continue;
            }
            if let Some(slot) = sums[..n_sums].iter_mut().find(|x| x.0 == turn.speaker_id) {
                slot.1 += ov;
            } else if n_sums < sums.len() {
                sums[n_sums] = (turn.speaker_id, ov);
                n_sums += 1;
            }
        }
        for &(sp, ov) in &sums[..n_sums] {
            if ov > best_overlap {
                best_overlap = ov;
                best_id = Some(sp);
            }
        }
        raw_ids[idx] = best_id;
    }

    // 2. Smooth isolated ultra-brief (< 1.0s) sandwiched flickers when both adjacent sentences
    // belong to the same speaker, are substantive (>= 1.0s), and sit close in time (<= 1.5s gap).
    if raw_ids.len() >= 3 {
        let snapshot = raw_ids.clone();
        for i in 1..raw_ids.len() - 1 {
            let dur = (sentences[i].t1 - sentences[i].t0).max(0.0);
            let prev_dur = (sentences[i - 1].t1 - sentences[i - 1].t0).max(0.0);
            let next_dur = (sentences[i + 1].t1 - sentences[i + 1].t0).max(0.0);
            let prev_gap = (sentences[i].t0 - sentences[i - 1].t1).max(0.0);
            let next_gap = (sentences[i + 1].t0 - sentences[i].t1).max(0.0);
            if dur < 1.0
                && prev_dur >= 1.0
                && next_dur >= 1.0
                && prev_gap <= 1.5
                && next_gap <= 1.5
                && snapshot[i - 1].is_some()
                && snapshot[i - 1] == snapshot[i + 1]
            {
                raw_ids[i] = snapshot[i - 1];
            }
        }
    }

    // 3. Remap raw IDs chronologically (first appearance -> A, second -> B, ...).
    let mut order: Vec<u32> = Vec::new();
    for id in raw_ids.iter().flatten() {
        if !order.contains(id) {
            order.push(*id);
        }
    }
    if order.is_empty() {
        return sentences;
    }

    for (sent, raw_id) in sentences.iter_mut().zip(raw_ids) {
        if let Some(id) = raw_id
            && let Some(pos) = order.iter().position(|&x| x == id)
        {
            let letter = (b'A' + (pos % 26) as u8) as char;
            sent.speaker = Some(format!("{label_prefix} {letter}"));
        }
    }
    sentences
}

/// Decodes raw subtitle bytes (auto-detecting UTF-8 / UTF-16 / GBK / Big5) and parses SRT, WebVTT,
/// LRC / Enhanced LRC, or JSON transcripts into `MagazineSentence`s with word-level timings.
#[uniffi::export]
pub fn parse_podcast_subtitle_bytes(bytes: Vec<u8>, file_name_or_mime: String) -> Vec<MagazineSentence> {
    let text = decode_subtitle_bytes(&bytes);
    parse_podcast_transcript(text, file_name_or_mime)
}

/// Parses SRT, WebVTT, LRC / Enhanced LRC, or Podcasting 2.0 / Whisper JSON transcripts into
/// `MagazineSentence`s (with exact or estimated word-level timings), automatically running the
/// ad-folding rule engine over the result.
#[uniffi::export]
pub fn parse_podcast_transcript(content: String, mime_type: String) -> Vec<MagazineSentence> {
    let trimmed = content.trim_start_matches('\u{feff}').trim();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let hint = mime_type.to_ascii_lowercase();
    let mut sentences = if hint.contains("lrc") || (!hint.contains("json") && looks_like_lrc(trimmed)) {
        parse_lrc_transcript(trimmed)
    } else if hint.contains("json")
        || trimmed.starts_with('{')
        || (trimmed.starts_with('[') && serde_json::from_str::<Value>(trimmed).is_ok())
    {
        parse_json_transcript(trimmed)
    } else {
        parse_vtt_or_srt(trimmed)
    };
    crate::podcast_hub::adfold::mark_skippable_sentences(&mut sentences);
    for s in &mut sentences {
        if s.words.is_empty() && s.skip_reason.is_none() && s.t1 > s.t0 && !s.text_orig.trim().is_empty() {
            s.words = estimate_subtitle_words(s.text_orig.clone(), s.t0, s.t1);
        }
    }
    sentences
}

fn looks_like_lrc(raw: &str) -> bool {
    if raw.contains("-->") {
        return false;
    }
    raw.lines().take(30).any(|line| parse_lrc_leading_timestamps(line.trim()).0 > 0)
}

fn parse_json_transcript(raw: &str) -> Vec<MagazineSentence> {
    let Ok(val) = serde_json::from_str::<Value>(raw) else { return Vec::new() };
    let segments = val
        .get("segments")
        .and_then(Value::as_array)
        .or_else(|| val.as_array())
        .cloned();

    if let Some(segments) = segments {
        let mut out = Vec::new();
        for (idx, seg) in segments.into_iter().enumerate() {
            let text = seg
                .get("body")
                .or_else(|| seg.get("text"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim();
            if text.is_empty() {
                continue;
            }
            let t0 = seg
                .get("startTime")
                .or_else(|| seg.get("start"))
                .and_then(Value::as_f64)
                .unwrap_or(0.0)
                .max(0.0);
            let t1 = seg
                .get("endTime")
                .or_else(|| seg.get("end"))
                .and_then(Value::as_f64)
                .unwrap_or(t0 + 3.0)
                .max(t0);
            let speaker = seg
                .get("speaker")
                .and_then(Value::as_str)
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let words = seg
                .get("words")
                .and_then(Value::as_array)
                .map(|arr| map_json_words_to_text(text, arr))
                .filter(|w| !w.is_empty())
                .unwrap_or_else(|| estimate_subtitle_words(text.to_string(), t0, t1));
            out.push(MagazineSentence {
                id: format!("s{idx}"),
                speaker,
                text_orig: text.to_string(),
                text_trans: None,
                coach_note: None,
                t0,
                t1,
                skip_reason: None,
                book_id: None,
                book_title: None,
                book_section: None,
                book_sentence: None,
                book_quote: None,
                words,
            });
        }
        return out;
    }

    // Word-only JSON transcript (`{"words": [{"word": "...", "start": 0.1, "end": 0.4}, ...]}`).
    if let Some(words_arr) = val.get("words").and_then(Value::as_array) {
        let heard: Vec<HeardWord> = words_arr
            .iter()
            .filter_map(|w| {
                let text = w
                    .get("word")
                    .or_else(|| w.get("text"))
                    .and_then(Value::as_str)?
                    .trim();
                if text.is_empty() {
                    return None;
                }
                let t0 = w.get("start").or_else(|| w.get("startTime")).and_then(Value::as_f64)?;
                let t1 = w
                    .get("end")
                    .or_else(|| w.get("endTime"))
                    .and_then(Value::as_f64)
                    .unwrap_or(t0 + 0.3);
                Some(HeardWord { text: text.to_string(), t0, t1: t1.max(t0 + 0.04) })
            })
            .collect();
        if !heard.is_empty() {
            let lang = val
                .get("language")
                .and_then(Value::as_str)
                .unwrap_or_else(|| {
                    if heard.iter().take(20).any(|w| w.text.chars().any(is_cjk)) {
                        "zh-Hans"
                    } else {
                        "en"
                    }
                });
            return podcast_sentences_from_words(heard, None, lang.to_string());
        }
    }

    Vec::new()
}

fn map_json_words_to_text(text: &str, arr: &[Value]) -> Vec<SubtitleWord> {
    let mut out = Vec::new();
    let mut byte_cursor = 0usize;
    let mut u16_cursor = 0u32;
    for item in arr {
        let Some(raw_w) = item.get("word").or_else(|| item.get("text")).and_then(Value::as_str) else {
            continue;
        };
        let w = raw_w.trim();
        if w.is_empty() {
            continue;
        }
        let Some(t0) = item.get("start").or_else(|| item.get("startTime")).and_then(Value::as_f64) else {
            continue;
        };
        let t1 = item
            .get("end")
            .or_else(|| item.get("endTime"))
            .and_then(Value::as_f64)
            .unwrap_or(t0 + 0.25)
            .max(t0);
        if let Some(rel) = text[byte_cursor..].find(w) {
            let prefix = &text[byte_cursor..byte_cursor + rel];
            u16_cursor += prefix.encode_utf16().count() as u32;
            let w_u16 = w.encode_utf16().count() as u32;
            out.push(SubtitleWord {
                start_u16: u16_cursor,
                end_u16: u16_cursor + w_u16,
                t0: t0.max(0.0),
                t1: t1.max(0.0),
            });
            byte_cursor += rel + w.len();
            u16_cursor += w_u16;
        }
    }
    out
}

fn strip_ass_override_tags(s: &str) -> String {
    if !s.contains("{\\") {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'{' && i + 1 < bytes.len() && bytes[i + 1] == b'\\' {
            if let Some(rel_end) = s[i..].find('}') {
                i += rel_end + 1;
                continue;
            }
        }
        let ch = s[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

/// Parses an inline timestamp like `00:01.200` or `01:02:03.450` (strictly digits + `:` + `.`/`,`).
fn parse_strict_inline_timestamp(raw: &str) -> Option<f64> {
    let s = raw.trim().replace(',', ".");
    if !s.contains(':') {
        return None;
    }
    let parts: Vec<&str> = s.split(':').collect();
    if parts.len() != 2 && parts.len() != 3 {
        return None;
    }
    let mut nums = Vec::with_capacity(parts.len());
    for (idx, p) in parts.iter().enumerate() {
        if p.is_empty() {
            return None;
        }
        if idx + 1 < parts.len() {
            if !p.chars().all(|c| c.is_ascii_digit()) {
                return None;
            }
            nums.push(p.parse::<f64>().ok()?);
        } else {
            if !p.chars().all(|c| c.is_ascii_digit() || c == '.') {
                return None;
            }
            nums.push(p.parse::<f64>().ok()?);
        }
    }
    match nums.as_slice() {
        [m, sec] => Some((m * 60.0 + sec).max(0.0)),
        [h, m, sec] => Some((h * 3600.0 + m * 60.0 + sec).max(0.0)),
        _ => None,
    }
}

/// Parses inline `<mm:ss.xx>` or `<hh:mm:ss.mmm>` karaoke word timestamps (used by both WebVTT
/// word-level cues and Enhanced LRC files) into clean text and exact `SubtitleWord` spans.
fn parse_inline_angle_timed_text(raw: &str, line_t0: f64, line_t1: f64) -> Option<(String, Vec<SubtitleWord>)> {
    let mut chunks: Vec<(f64, String)> = Vec::new();
    let mut cur_t = line_t0;
    let mut cur_raw = String::new();
    let mut saw_inline_ts = false;
    let mut i = 0usize;

    while i < raw.len() {
        if raw.as_bytes()[i] == b'<' {
            if let Some(rel_end) = raw[i..].find('>') {
                let inner = &raw[i + 1..i + rel_end];
                if let Some(ts) = parse_strict_inline_timestamp(inner) {
                    saw_inline_ts = true;
                    if !cur_raw.is_empty() {
                        chunks.push((cur_t, std::mem::take(&mut cur_raw)));
                    }
                    cur_t = ts;
                    i += rel_end + 1;
                    continue;
                }
            }
        }
        let ch = raw[i..].chars().next().unwrap();
        cur_raw.push(ch);
        i += ch.len_utf8();
    }
    if !cur_raw.is_empty() {
        chunks.push((cur_t, cur_raw));
    }

    if !saw_inline_ts || chunks.is_empty() {
        return None;
    }

    let mut clean_chunks: Vec<(f64, String)> = Vec::new();
    for (t, piece) in chunks {
        let stripped = strip_html(&strip_ass_override_tags(&piece));
        let collapsed = stripped.split_whitespace().collect::<Vec<_>>().join(" ");
        if !collapsed.is_empty() {
            clean_chunks.push((t, collapsed));
        }
    }
    if clean_chunks.is_empty() {
        return None;
    }

    let mut text = String::new();
    let mut words = Vec::new();
    for idx in 0..clean_chunks.len() {
        let (ct0, ref piece) = clean_chunks[idx];
        let next_t = clean_chunks.get(idx + 1).map(|c| c.0).unwrap_or(line_t1);
        let ct1 = if next_t > ct0 { next_t } else { (ct0 + 0.25).min(line_t1.max(ct0 + 0.1)) };

        if !text.is_empty() {
            let prev_ch = text.chars().last();
            let next_ch = piece.chars().next();
            let needs_space = prev_ch.is_some_and(|c| !is_cjk(c))
                && next_ch.is_some_and(|c| !is_cjk(c) && !is_closing_or_trailing_punct(c));
            if needs_space {
                text.push(' ');
            }
        }

        let start_u16 = text.encode_utf16().count() as u32;
        text.push_str(piece);
        let end_u16 = text.encode_utf16().count() as u32;

        let sub = estimate_subtitle_words(piece.clone(), ct0, ct1);
        if sub.len() > 1 {
            for mut sw in sub {
                sw.start_u16 += start_u16;
                sw.end_u16 += start_u16;
                words.push(sw);
            }
        } else if end_u16 > start_u16 {
            words.push(SubtitleWord { start_u16, end_u16, t0: ct0, t1: ct1 });
        }
    }

    Some((text, words))
}

fn parse_lrc_leading_timestamps(line: &str) -> (usize, Vec<f64>, &str) {
    let mut rest = line;
    let mut times = Vec::new();
    while rest.starts_with('[') {
        let Some(end) = rest.find(']') else { break };
        let inside = &rest[1..end];
        if let Some(ts) = parse_strict_inline_timestamp(inside) {
            times.push(ts);
            rest = &rest[end + 1..];
        } else {
            break;
        }
    }
    (times.len(), times, rest)
}

fn parse_lrc_offset_sec(raw: &str) -> f64 {
    for line in raw.lines().take(30) {
        let t = line.trim();
        if t.len() > 9 && t.starts_with('[') && t.ends_with(']') {
            let inner = &t[1..t.len() - 1];
            if let Some((k, v)) = inner.split_once(':') {
                if k.trim().eq_ignore_ascii_case("offset") {
                    if let Ok(ms) = v.trim().parse::<f64>() {
                        return ms / 1000.0;
                    }
                }
            }
        }
    }
    0.0
}

fn parse_lrc_transcript(raw: &str) -> Vec<MagazineSentence> {
    let offset_sec = parse_lrc_offset_sec(raw);
    struct RawLrcLine {
        t0: f64,
        body: String,
        inline_delta: f64,
    }
    let mut items: Vec<RawLrcLine> = Vec::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        let (count, times, rest) = parse_lrc_leading_timestamps(trimmed);
        if count == 0 {
            continue;
        }
        let body = rest.trim();
        if body.is_empty() {
            continue;
        }
        let base_t = times[0];
        for t in times {
            items.push(RawLrcLine {
                t0: (t + offset_sec).max(0.0),
                body: body.to_string(),
                inline_delta: (t - base_t) + offset_sec,
            });
        }
    }
    if items.is_empty() {
        return Vec::new();
    }
    items.sort_by(|a, b| a.t0.partial_cmp(&b.t0).unwrap_or(std::cmp::Ordering::Equal));

    let mut out = Vec::with_capacity(items.len());
    for i in 0..items.len() {
        let t0 = items[i].t0;
        let est_end = t0 + estimate_line_duration(&items[i].body);
        let next_t0 = items.get(i + 1).map(|n| n.t0);
        let provisional_t1 = match next_t0 {
            Some(nt) if nt > t0 + 0.1 => nt,
            _ => est_end,
        };

        let (speaker, text_orig, words, final_t1) =
            if let Some((clean_text, mut inline_words)) = parse_inline_angle_timed_text(&items[i].body, t0 - items[i].inline_delta, provisional_t1 - items[i].inline_delta) {
                for w in &mut inline_words {
                    w.t0 = (w.t0 + items[i].inline_delta).max(0.0);
                    w.t1 = (w.t1 + items[i].inline_delta).max(w.t0);
                }
                let t1 = inline_words
                    .last()
                    .map(|w| w.t1.max(provisional_t1))
                    .unwrap_or(provisional_t1);
                (None, clean_text, inline_words, t1)
            } else {
                let (sp, clean_text) = split_speaker(&strip_ass_override_tags(&items[i].body));
                let est_words = estimate_subtitle_words(clean_text.clone(), t0, provisional_t1);
                (sp, clean_text, est_words, provisional_t1)
            };

        if text_orig.is_empty() {
            continue;
        }
        out.push(MagazineSentence {
            id: format!("s{}", out.len()),
            speaker,
            text_orig,
            text_trans: None,
            coach_note: None,
            t0,
            t1: final_t1.max(t0 + 0.2),
            skip_reason: None,
            book_id: None,
            book_title: None,
            book_section: None,
            book_sentence: None,
            book_quote: None,
            words,
        });
    }
    out
}

fn estimate_line_duration(raw: &str) -> f64 {
    let clean = strip_html(raw);
    let chars = clean.chars().count();
    let ascii_letters = clean.bytes().filter(|b| b.is_ascii_alphabetic()).count();
    if ascii_letters * 2 > clean.len().max(1) {
        let words = clean.split_whitespace().count().max(1);
        (words as f64 / 2.6).clamp(1.8, 12.0)
    } else {
        (chars as f64 / 4.2).clamp(1.8, 12.0)
    }
}

fn parse_vtt_or_srt(raw: &str) -> Vec<MagazineSentence> {
    let mut out = Vec::new();
    let lines: Vec<&str> = raw.lines().collect();
    let mut i = 0;
    let mut idx = 0usize;
    while i < lines.len() {
        let line = lines[i].trim();
        // Skip WebVTT NOTE / STYLE / REGION metadata blocks.
        if line == "NOTE" || line.starts_with("NOTE ") || line == "STYLE" || line == "REGION" {
            i += 1;
            while i < lines.len() && !lines[i].trim().is_empty() {
                i += 1;
            }
            continue;
        }
        if line.contains("-->") {
            let parts: Vec<&str> = line.split("-->").collect();
            let t0 = parse_timestamp_sec(parts.first().copied().unwrap_or("0"));
            let t1 = parse_timestamp_sec(
                parts
                    .get(1)
                    .copied()
                    .unwrap_or("0")
                    .split_whitespace()
                    .next()
                    .unwrap_or("0"),
            )
            .max(t0);
            i += 1;
            let mut body_lines = Vec::new();
            while i < lines.len() && !lines[i].trim().is_empty() {
                body_lines.push(lines[i].trim());
                i += 1;
            }
            let joined = body_lines.join(" ");
            let (vtt_speaker, after_voice) = if let Some(rest) = joined.strip_prefix("<v ") {
                if let Some((sp, tail)) = rest.split_once('>') {
                    (Some(sp.trim().to_string()).filter(|s| !s.is_empty()), tail.trim())
                } else {
                    (None, joined.as_str())
                }
            } else {
                (None, joined.as_str())
            };

            let (speaker, text, words) =
                if let Some((clean_text, inline_words)) = parse_inline_angle_timed_text(after_voice, t0, t1) {
                    (vtt_speaker, clean_text, inline_words)
                } else {
                    let cleaned_ass = strip_ass_override_tags(&joined);
                    let (sp, clean_text) = split_speaker(&cleaned_ass);
                    let est_words = estimate_subtitle_words(clean_text.clone(), t0, t1);
                    (sp, clean_text, est_words)
                };

            if !text.is_empty() {
                out.push(MagazineSentence {
                    id: format!("s{idx}"),
                    speaker,
                    text_orig: text,
                    text_trans: None,
                    coach_note: None,
                    t0,
                    t1,
                    skip_reason: None,
                    book_id: None,
                    book_title: None,
                    book_section: None,
                    book_sentence: None,
                    book_quote: None,
                    words,
                });
                idx += 1;
            }
        } else {
            i += 1;
        }
    }
    out
}

fn split_speaker(raw: &str) -> (Option<String>, String) {
    // WebVTT `<v Speaker Name>Text`
    if let Some(rest) = raw.strip_prefix("<v ") {
        if let Some((sp, text)) = rest.split_once('>') {
            let clean = strip_html(text).trim().to_string();
            return (Some(sp.trim().to_string()), clean);
        }
    }
    let clean = strip_html(raw);
    if let Some((left, right)) = clean.split_once(": ") {
        if !left.is_empty() && left.chars().count() <= 24 && !left.contains('.') {
            return (Some(left.trim().to_string()), right.trim().to_string());
        }
    }
    if let Some((left, right)) = clean.split_once("：") {
        if !left.is_empty() && left.chars().count() <= 16 && !left.contains('。') {
            return (Some(left.trim().to_string()), right.trim().to_string());
        }
    }
    (None, clean.trim().to_string())
}

pub fn parse_timestamp_sec(raw: &str) -> f64 {
    let s = raw.trim().replace(',', ".");
    let parts: Vec<f64> = s.split(':').filter_map(|p| p.trim().parse::<f64>().ok()).collect();
    match parts.as_slice() {
        [sec] => sec.max(0.0),
        [m, sec] => (m * 60.0 + sec).max(0.0),
        [h, m, sec] => (h * 3600.0 + m * 60.0 + sec).max(0.0),
        _ => 0.0,
    }
}

/// Extracts chapters from shownote lines like `00:12:30 为什么地方政府依赖土地财政`.
pub fn extract_chapters_from_shownotes(notes: &str) -> Vec<PodcastChapter> {
    let mut out = Vec::new();
    for line in notes.lines() {
        let trimmed = line.trim();
        let Some(first) = trimmed.split_whitespace().next() else { continue };
        let clean_ts = first.trim_matches(|c| c == '[' || c == ']' || c == '(' || c == ')');
        if !clean_ts.contains(':') || !clean_ts.chars().all(|c| c.is_ascii_digit() || c == ':') {
            continue;
        }
        let sec = parse_timestamp_sec(clean_ts);
        let rest = trimmed[first.len()..].trim().trim_start_matches(|c| c == '-' || c == '—' || c == ':' || c == '·' || c == ' ');
        if rest.chars().count() >= 2 {
            out.push(PodcastChapter { title: rest.to_string(), start_sec: sec, end_sec: None });
        }
    }
    out
}

/// Extracts metadata from a single-episode webpage (Xiaoyuzhou, Apple Podcasts, Substack, etc.).
#[uniffi::export]
pub fn parse_episode_webpage(html: String, page_url: String) -> ParsedWebEpisode {
    let title = meta_content(&html, "og:title")
        .or_else(|| meta_content(&html, "twitter:title"))
        .or_else(|| tag_inner(&html, "title"))
        .unwrap_or_else(|| page_url.clone());
    let show_title = meta_content(&html, "og:site_name")
        .unwrap_or_else(|| crate::i18n::tr("单集导入", "Imported Episode"));
    let summary = meta_content(&html, "og:description")
        .or_else(|| meta_content(&html, "description"))
        .unwrap_or_default();
    let artwork_url = meta_content(&html, "og:image");
    let audio_url = meta_content(&html, "og:audio")
        .or_else(|| meta_content(&html, "og:audio:secure_url"))
        .or_else(|| find_audio_url_in_html(&html));
    let rss_url = find_rss_link_in_html(&html);
    ParsedWebEpisode { title, show_title, summary, audio_url, rss_url, artwork_url, duration_sec: 0 }
}

fn meta_content(html: &str, key: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let needle = key.to_ascii_lowercase();
    let mut start = 0;
    while let Some(pos) = lower[start..].find("<meta") {
        let abs = start + pos;
        let Some(end) = html[abs..].find('>') else { break };
        let tag = &html[abs..abs + end + 1];
        let tag_l = tag.to_ascii_lowercase();
        if tag_l.contains(&format!("\"{needle}\"")) || tag_l.contains(&format!("'{needle}'")) {
            if let Some(val) = attr_value(tag, "content") {
                return Some(decode_entities(&val).trim().to_string());
            }
        }
        start = abs + end + 1;
    }
    None
}

fn tag_inner(html: &str, tag: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let open = format!("<{tag}");
    let close = format!("</{tag}>");
    let start = lower.find(&open)?;
    let body_start = start + html[start..].find('>')? + 1;
    let body_end = body_start + lower[body_start..].find(&close)?;
    Some(decode_entities(&html[body_start..body_end]).trim().to_string())
}

fn attr_value(tag: &str, attr: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    let idx = lower.find(&format!("{attr}="))?;
    let rest = tag[idx + attr.len() + 1..].trim_start();
    let quote = rest.chars().next()?;
    if quote == '"' || quote == '\'' {
        let inner = &rest[1..];
        let end = inner.find(quote)?;
        Some(inner[..end].to_string())
    } else {
        let end = rest.find(|c: char| c.is_whitespace() || c == '>').unwrap_or(rest.len());
        Some(rest[..end].to_string())
    }
}

fn find_audio_url_in_html(html: &str) -> Option<String> {
    for ext in [".mp3", ".m4a", ".aac", ".ogg"] {
        if let Some(idx) = html.find(ext) {
            let prefix = &html[..idx + ext.len()];
            if let Some(http_idx) = prefix.rfind("http") {
                let tail = &html[http_idx..];
                let end = tail.find(|c: char| c == '"' || c == '\'' || c == '<' || c.is_whitespace()).unwrap_or(tail.len());
                let candidate = &tail[..end];
                if candidate.starts_with("http://") || candidate.starts_with("https://") {
                    return Some(candidate.to_string());
                }
            }
        }
    }
    None
}

fn find_rss_link_in_html(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let mut start = 0;
    while let Some(pos) = lower[start..].find("<link") {
        let abs = start + pos;
        let Some(end) = html[abs..].find('>') else { break };
        let tag = &html[abs..abs + end + 1];
        let tag_l = tag.to_ascii_lowercase();
        if tag_l.contains("application/rss+xml") || tag_l.contains("application/atom+xml") {
            if let Some(href) = attr_value(tag, "href") {
                return Some(href);
            }
        }
        start = abs + end + 1;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_pubdate_handles_non_ascii_without_panicking() {
        // Previously panicked slicing across multibyte UTF-8 characters.
        assert!(parse_pubdate_ms("2026-11-24 下午3点") > 0);
        assert!(parse_pubdate_ms("2026-11-24（周二）") > 0);
        assert_eq!(parse_pubdate_ms("2026-11-一"), 0);
        assert_eq!(parse_pubdate_ms("2026-11-24T12:34:56Z"), ymd_hms_to_ms(2026, 11, 24, 12, 34, 56));
    }

    fn slice_u16(s: &str, w: &SubtitleWord) -> String {
        let units: Vec<u16> = s.encode_utf16().collect();
        String::from_utf16(&units[w.start_u16 as usize..w.end_u16 as usize]).unwrap()
    }

    #[test]
    fn parses_enhanced_lrc_and_standard_lrc_with_offset() {
        let lrc = "\
[ti:测试播客]
[offset:500]
[00:01.00]<00:01.00>这<00:01.20>是<00:01.40>逐<00:01.60>字<00:01.80>字<00:02.00>幕。
[00:03.00]普通逐行字幕
";
        let sents = parse_podcast_transcript(lrc.into(), "episode.lrc".into());
        assert_eq!(sents.len(), 2);
        assert_eq!(sents[0].text_orig, "这是逐字字幕。");
        assert!((sents[0].t0 - 1.5).abs() < 1e-6);
        assert!(sents[0].words.len() >= 6);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[0]), "这");
        assert!((sents[0].words[0].t0 - 1.5).abs() < 1e-6);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[2]), "逐");
        assert!((sents[0].words[2].t0 - 1.9).abs() < 1e-6);

        assert_eq!(sents[1].text_orig, "普通逐行字幕");
        assert!((sents[1].t0 - 3.5).abs() < 1e-6);
        assert_eq!(sents[1].words.len(), 6);
        assert_eq!(slice_u16(&sents[1].text_orig, &sents[1].words[5]), "幕");
    }

    #[test]
    fn parses_vtt_inline_word_timestamps_and_skips_note_blocks() {
        let vtt = "\
WEBVTT

NOTE
This note should be ignored 00:00:00.000 --> 00:00:01.000

00:00:02.000 --> 00:00:05.000 align:start
<v Alice>Hello <00:00:02.800><c>brave</c> <00:00:03.700>world!
";
        let sents = parse_podcast_transcript(vtt.into(), "text/vtt".into());
        assert_eq!(sents.len(), 1);
        assert_eq!(sents[0].speaker.as_deref(), Some("Alice"));
        assert_eq!(sents[0].text_orig, "Hello brave world!");
        assert_eq!(sents[0].words.len(), 3);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[0]), "Hello");
        assert!((sents[0].words[0].t0 - 2.0).abs() < 1e-6);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[1]), "brave");
        assert!((sents[0].words[1].t0 - 2.8).abs() < 1e-6);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[2]), "world!");
        assert!((sents[0].words[2].t0 - 3.7).abs() < 1e-6);
    }

    #[test]
    fn parses_json_word_timings_and_gbk_srt_bytes() {
        let json = r#"{
          "segments": [{
            "speaker": "Host",
            "start": 1.0,
            "end": 3.0,
            "text": "Read slowly today.",
            "words": [
              {"word": "Read", "start": 1.0, "end": 1.5},
              {"word": "slowly", "start": 1.5, "end": 2.2},
              {"word": "today.", "start": 2.2, "end": 3.0}
            ]
          }]
        }"#;
        let sents = parse_podcast_transcript(json.into(), "application/json".into());
        assert_eq!(sents.len(), 1);
        assert_eq!(sents[0].words.len(), 3);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[1]), "slowly");
        assert!((sents[0].words[1].t0 - 1.5).abs() < 1e-6);

        let srt = "1\r\n00:00:00,500 --> 00:00:03,000\r\n{\\an8}你好，世界！\r\n";
        let (gbk_bytes, _, _) = encoding_rs::GB18030.encode(srt);
        let decoded = parse_podcast_subtitle_bytes(gbk_bytes.into_owned(), "ep01.srt".into());
        assert_eq!(decoded.len(), 1);
        assert_eq!(decoded[0].text_orig, "你好，世界！");
        assert_eq!(decoded[0].words.len(), 4);
        assert_eq!(slice_u16(&decoded[0].text_orig, &decoded[0].words[1]), "好，");
        assert_eq!(slice_u16(&decoded[0].text_orig, &decoded[0].words[3]), "界！");
    }

    #[test]
    fn groups_heard_words_with_exact_spans_and_cjk_char_split() {
        let en = vec![
            HeardWord { text: "Hello".into(), t0: 0.0, t1: 0.4 },
            HeardWord { text: "world.".into(), t0: 0.4, t1: 0.9 },
            HeardWord { text: "Next".into(), t0: 1.1, t1: 1.4 },
            HeardWord { text: "sentence".into(), t0: 1.4, t1: 1.9 },
            HeardWord { text: "after".into(), t0: 4.0, t1: 4.4 },
            HeardWord { text: "pause".into(), t0: 4.4, t1: 4.8 },
        ];
        let sents = podcast_sentences_from_words(en, Some("Host".into()), "en-US".into());
        assert_eq!(sents.len(), 3);
        assert_eq!(sents[0].text_orig, "Hello world.");
        assert_eq!(sents[0].words.len(), 2);
        assert_eq!(slice_u16(&sents[0].text_orig, &sents[0].words[1]), "world.");
        assert_eq!(sents[1].text_orig, "Next sentence");
        assert_eq!(sents[2].text_orig, "after pause");

        let zh = vec![
            HeardWord { text: "人工智能".into(), t0: 0.0, t1: 0.8 },
            HeardWord { text: "改变了".into(), t0: 0.8, t1: 1.4 },
            HeardWord { text: "阅读。".into(), t0: 1.4, t1: 2.0 },
        ];
        let zh_sents = podcast_sentences_from_words(zh, None, "zh-Hans".into());
        assert_eq!(zh_sents.len(), 1);
        assert_eq!(zh_sents[0].text_orig, "人工智能改变了阅读。");
        assert_eq!(zh_sents[0].words.len(), 9);
        assert_eq!(slice_u16(&zh_sents[0].text_orig, &zh_sents[0].words[0]), "人");
        assert_eq!(slice_u16(&zh_sents[0].text_orig, &zh_sents[0].words[8]), "读。");
    }

    #[test]
    fn estimate_subtitle_words_handles_emoji_utf16_offsets() {
        let text = "🎙 Hello 你好！";
        let words = estimate_subtitle_words(text.into(), 0.0, 2.0);
        assert!(!words.is_empty());
        let total_u16 = text.encode_utf16().count() as u32;
        assert!(words.iter().all(|w| w.end_u16 <= total_u16 && w.start_u16 < w.end_u16));
        assert_eq!(slice_u16(text, &words[0]), "🎙");
        assert_eq!(slice_u16(text, &words[1]), "Hello");
        assert_eq!(slice_u16(text, &words[2]), "你");
        assert_eq!(slice_u16(text, &words[3]), "好！");
    }

    #[test]
    fn groups_spaced_european_and_korean_words_with_spaces_and_assigns_speakers() {
        let fr = vec![
            HeardWord { text: "Bonjour".into(), t0: 0.0, t1: 0.5 },
            HeardWord { text: "à".into(), t0: 0.5, t1: 0.7 },
            HeardWord { text: "tous.".into(), t0: 0.7, t1: 1.2 },
            HeardWord { text: "Merci".into(), t0: 3.0, t1: 3.5 },
            HeardWord { text: "beaucoup.".into(), t0: 3.5, t1: 4.2 },
            HeardWord { text: "Oui.".into(), t0: 4.5, t1: 5.0 },
            HeardWord { text: "Continuons.".into(), t0: 5.5, t1: 7.0 },
        ];
        let sents = podcast_sentences_from_words(fr, Some("Show".into()), "fr".into());
        assert_eq!(sents[0].text_orig, "Bonjour à tous.");
        assert_eq!(sents[1].text_orig, "Merci beaucoup.");

        let turns = vec![
            crate::cohere_asr::SpeakerTurn { speaker_id: 2, t0: 0.0, t1: 2.0 },
            crate::cohere_asr::SpeakerTurn { speaker_id: 1, t0: 2.8, t1: 4.4 },
            // Brief 0.5s flicker of speaker 2 sandwiched between speaker 1
            crate::cohere_asr::SpeakerTurn { speaker_id: 2, t0: 4.5, t1: 5.0 },
            crate::cohere_asr::SpeakerTurn { speaker_id: 1, t0: 5.3, t1: 7.5 },
        ];
        let assigned = podcast_assign_speakers(sents, turns, "说话人".into());
        // First chronological speaker (raw id 2) becomes A; raw id 1 becomes B.
        assert_eq!(assigned[0].speaker.as_deref(), Some("说话人 A"));
        assert_eq!(assigned[1].speaker.as_deref(), Some("说话人 B"));
        // Brief 0.5s flicker smoothed back to B.
        assert_eq!(assigned[2].speaker.as_deref(), Some("说话人 B"));
        assert_eq!(assigned[3].speaker.as_deref(), Some("说话人 B"));

        // Korean under both "auto" and "ko" must preserve spaces and keep words intact.
        let ko = vec![
            HeardWord { text: "안녕하세요".into(), t0: 0.0, t1: 0.8 },
            HeardWord { text: "여러분.".into(), t0: 0.8, t1: 1.5 },
        ];
        let ko_auto = podcast_sentences_from_words(ko.clone(), None, "auto".into());
        assert_eq!(ko_auto[0].text_orig, "안녕하세요 여러분.");
        assert_eq!(ko_auto[0].words.len(), 2);
        let ko_explicit = podcast_sentences_from_words(ko, None, "ko".into());
        assert_eq!(ko_explicit[0].text_orig, "안녕하세요 여러분.");
        assert_eq!(ko_explicit[0].words.len(), 2);
    }
}
