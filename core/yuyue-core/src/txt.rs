//! Plain-text books: encoding detection, paragraph reconstruction and chapter detection.
//!
//! The structure detection is also used for EPUBs that are really text files in XHTML clothes
//! (many public-domain Chinese books: one huge `<p>` per few hundred lines, hard-wrapped, with
//! "　　" starting each paragraph and no table of contents).

use std::collections::HashSet;
use std::sync::LazyLock;

use encoding_rs::Encoding;
use regex::Regex;

use crate::dom::{Element, Node};
use crate::text::{guess_language, is_cjk, is_wide, width};

pub struct TextBook {
    pub title: Option<String>,
    /// True when `title` came from an explicit header (`书名：…`, `Title: …`, combined
    /// `《书名》作者：…`, or a `《…》`-wrapped first line) rather than guessing a bare first line.
    pub title_explicit: bool,
    pub author: Option<String>,
    pub language: &'static str,
    pub chapters: Vec<Chapter>,
}

#[derive(Debug, Default, PartialEq)]
pub struct Chapter {
    pub title: Option<String>,
    pub paragraphs: Vec<String>,
    /// A later part of a chapter that was too long for one section.
    pub continued: bool,
}

/// Chapters longer than this are cut into parts at paragraph boundaries, so a WebView never has
/// to lay out a whole novel at once.
const MAX_SECTION_CHARS: usize = 60_000;
const PART_CHARS: usize = 30_000;

/// The paragraph text used for a scene break ("* * *", "————").
pub const SCENE_BREAK: &str = "* * *";

/// Decodes a text file: BOM, strict UTF-8, BOM-less UTF-16, or multi-candidate statistical
/// scoring (UTF-8 tolerant of isolated corrupt bytes, GB18030, Big5, Shift_JIS, EUC-KR, …).
pub fn decode(bytes: &[u8]) -> String {
    decode_as(bytes, None).text
}

pub struct Decoded {
    pub text: String,
    pub encoding: &'static Encoding,
    /// Bytes that weren't text in that encoding, each now a U+FFFD.
    pub errors: usize,
}

/// Decodes in the given encoding, or the one `decode` would pick.
pub fn decode_as(bytes: &[u8], forced: Option<&'static Encoding>) -> Decoded {
    let (text, encoding) = match forced {
        Some(enc) => (enc.decode_with_bom_removal(bytes).0.into_owned(), enc),
        None => {
            if let Some((enc, bom_len)) = Encoding::for_bom(bytes) {
                (enc.decode_without_bom_handling(&bytes[bom_len..]).0.into_owned(), enc)
            } else if let Some(enc) = detect_bomless_utf16(bytes) {
                (enc.decode_without_bom_handling(bytes).0.into_owned(), enc)
            } else if let Ok(s) = std::str::from_utf8(bytes) {
                (s.to_string(), encoding_rs::UTF_8)
            } else {
                let enc = detect_encoding(bytes);
                (enc.decode_without_bom_handling(bytes).0.into_owned(), enc)
            }
        }
    };
    let errors = text.chars().filter(|&c| c == '\u{FFFD}').count();
    Decoded { text, encoding, errors }
}

/// Detects BOM-less UTF-16LE/BE or picks the highest-scoring encoding among `chardetng`'s guess
/// and common CJK / UTF-8 encodings. Rescues UTF-8 files with isolated corrupt bytes from being
/// misdecoded as GB18030 mojibake, and resolves GB18030 vs Big5 vs Latin ambiguities.
fn detect_encoding(bytes: &[u8]) -> &'static Encoding {
    if let Some(utf16) = detect_bomless_utf16(bytes) {
        return utf16;
    }
    let sample = encoding_sample(bytes);
    let mut detector = chardetng::EncodingDetector::new(chardetng::Iso2022JpDetection::Deny);
    detector.feed(&sample, true);
    let guessed = detector.guess(None, chardetng::Utf8Detection::Allow);

    let mut candidates: Vec<&'static Encoding> = Vec::with_capacity(6);
    for enc in [
        guessed,
        encoding_rs::UTF_8,
        encoding_rs::GB18030,
        encoding_rs::BIG5,
        encoding_rs::SHIFT_JIS,
        encoding_rs::EUC_KR,
    ] {
        if !candidates.contains(&enc) {
            candidates.push(enc);
        }
    }

    candidates
        .into_iter()
        .max_by_key(|&enc| {
            let (decoded, _, _) = enc.decode(&sample);
            score_decoded(&decoded, enc == guessed)
        })
        .unwrap_or(guessed)
}

fn detect_bomless_utf16(bytes: &[u8]) -> Option<&'static Encoding> {
    let n = bytes.len().min(4096) & !1;
    if n < 8 {
        return None;
    }
    let pairs = n / 2;
    let mut even_nul = 0usize;
    let mut odd_nul = 0usize;
    for chunk in bytes[..n].chunks_exact(2) {
        if chunk[0] == 0 {
            even_nul += 1;
        }
        if chunk[1] == 0 {
            odd_nul += 1;
        }
    }
    let enc = if odd_nul * 5 >= pairs && even_nul * 20 < pairs {
        encoding_rs::UTF_16LE
    } else if even_nul * 5 >= pairs && odd_nul * 20 < pairs {
        encoding_rs::UTF_16BE
    } else {
        return None;
    };
    let (decoded, _, had_errors) = enc.decode(&bytes[..n]);
    let bad_ctrl = decoded.chars().filter(|&c| (c as u32) < 0x20 && !matches!(c, '\t' | '\n' | '\r')).count();
    (!had_errors && bad_ctrl * 20 <= decoded.chars().count().max(1)).then_some(enc)
}

/// Extracts up to three newline-aligned 16 KB slices (start, middle, end) so multi-byte characters
/// are never torn at window boundaries and detection stays O(1) on multi-megabyte novels.
fn encoding_sample(bytes: &[u8]) -> Vec<u8> {
    const WINDOW: usize = 16 * 1024;
    if bytes.len() <= WINDOW * 3 {
        return bytes.to_vec();
    }
    let mut out = Vec::with_capacity(WINDOW * 3);
    let starts = [0, bytes.len() / 2 - WINDOW / 2, bytes.len() - WINDOW];
    for &raw_start in &starts {
        let mut s = raw_start;
        if s > 0 {
            if let Some(nl) = bytes[s..bytes.len().min(s + 256)].iter().position(|&b| b == b'\n') {
                s += nl + 1;
            }
        }
        let mut e = (s + WINDOW).min(bytes.len());
        if e < bytes.len() {
            if let Some(nl) = bytes[s..e].iter().rposition(|&b| b == b'\n') {
                if nl >= 256 {
                    e = s + nl + 1;
                }
            }
        }
        if s < e {
            out.extend_from_slice(&bytes[s..e]);
            out.push(b'\n');
        }
    }
    out
}

fn score_decoded(text: &str, is_guessed: bool) -> i64 {
    let mut total: i64 = 0;
    let mut score: i64 = 0;
    for c in text.chars() {
        total += 1;
        let u = c as u32;
        score += if c == '\u{FFFD}' {
            -50
        } else if (u < 0x20 && !matches!(c, '\t' | '\n' | '\r'))
            || (0x7F..=0x9F).contains(&u)
            || (0xE000..=0xF8FF).contains(&u)
        {
            -25
        } else if matches!(
            c,
            '，' | '。' | '！' | '？' | '：' | '；' | '、' | '“' | '”' | '‘' | '’'
                | '「' | '」' | '『' | '』' | '《' | '》' | '（' | '）' | '—' | '…' | '\u{3000}'
        ) {
            12
        } else if (0x3040..=0x30FF).contains(&u) || (0xAC00..=0xD7A3).contains(&u) {
            4
        } else if (0x4E00..=0x9FFF).contains(&u) {
            3
        } else if (0x20..=0x7E).contains(&u) || matches!(c, '\t' | '\n' | '\r') {
            2
        } else if (0x00A0..=0x024F).contains(&u) {
            1
        } else if (0xFF61..=0xFF9F).contains(&u) {
            -4
        } else if (0x2500..0x3000).contains(&u) || (0xF900..=0xFAFF).contains(&u) || u >= 0x20000 {
            -3
        } else {
            0
        };
    }
    if total == 0 {
        return i64::MIN;
    }
    // Modest tie-breaker in favor of chardetng's pick for ambiguous or non-CJK texts.
    if is_guessed {
        score += (total / 4).max(10);
    }
    score
}

/// "GBK", "UTF-8", "GB18030", "Big5"…
pub fn encoding_name(enc: &'static Encoding) -> String {
    if enc == encoding_rs::GB18030 { "GB18030".into() } else { enc.name().to_string() }
}

pub fn encoding_for(name: &str) -> Option<&'static Encoding> {
    Encoding::for_label(name.trim().as_bytes())
}

/// The chapter rule shown when none was written: what the importer looks for in Chinese books.
/// It also knows 序章, 楔子, "Chapter 3" and the like, which a written rule replaces.
pub const DEFAULT_RULE: &str = "^第[0-9零一二三四五六七八九十百千万两]+[章回节卷部篇集]";

/// What starts a chapter: the importer's own idea, or a rule the reader wrote.
#[derive(Default)]
pub struct Headings(Option<Regex>);

impl Headings {
    /// A rule the reader wrote; the default one, or none, means the importer's own.
    pub fn rule(rule: Option<&str>) -> Result<Headings, regex::Error> {
        match rule.map(str::trim).filter(|r| !r.is_empty() && *r != DEFAULT_RULE) {
            Some(r) => Ok(Headings(Some(Regex::new(r)?))),
            None => Ok(Headings(None)),
        }
    }

    fn is(&self, line: &str) -> bool {
        match &self.0 {
            Some(r) => line.chars().count() <= 60 && r.is_match(line),
            None => is_heading(line),
        }
    }

    fn is_bare(&self, line: &str) -> bool {
        self.0.is_none() && is_bare_heading(line)
    }
}

const CJK_NUMBER: &str = r"[\s　]*[0-9０-９零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟萬]+[\s　]*";
const LATIN_NUMBER: &str = r"(?i:[0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last)";

/// Optional volume / section prefix before a CJK chapter heading:
/// "正文 第1章 …", "正文卷 第001章 …", "第一卷 农家子弟 第1章 …", "VIP卷 第100章 …".
static VOLUME_PREFIX: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"^(?:正文卷?|VIP卷|vip卷|公众卷|免费卷|外篇|番外卷?|卷[\s　]*[0-9０-９零〇一二三四五六七八九十百千万两上中下终]+|第[\s　]*[0-9０-９零〇一二三四五六七八九十百千万两]+[\s　]*[卷部篇集])(?:[\s　：:·\-—]+[^第\s　][^\s　]{0,23})?[\s　]+",
    )
    .unwrap()
});
static CJK_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(
        r"^第{CJK_NUMBER}[章回节節卷部篇集幕话話](?:[\s　：:．.、，,·\-—–_~～!！?？(（\[【『「《\x22“'‘/|]|$)"
    ))
    .unwrap()
});
/// "第1章山村少年" (no space or punctuation after 章/回/节/话). Checked against prose starters.
static CJK_HEADING_COMPACT: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(r"^第{CJK_NUMBER}[章回节節话話]([^\s　])")).unwrap()
});
static CJK_BARE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(&format!(r"^第{CJK_NUMBER}[章回节節卷部篇集幕话話]$")).unwrap());
static NAMED_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(序章|序言|序幕|序|楔子|引子|引言|前言|后记|後記|尾声|尾聲|终章|終章|大结局|大結局|番外|外传|外傳|附录|附錄|跋|上架感言|完本感言)(?:[\s　]*[0-9０-９零〇一二三四五六七八九十百千万两]+)?([\s　：:．.、·\-—（(【\[].*)?$").unwrap()
});
/// "CHAPTER XII.", "Chapter 3: The Party", "BOOK ONE — THE RIVER", "Prologue". A sentence that
/// merely starts with "Chapter one of…" doesn't match: anything after the number must follow a
/// separator or start with a capital.
static LATIN_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(
        r"^(?:(?i:chapter|book|part|volume|act|canto)\s+{LATIN_NUMBER}(?:[\s-]{LATIN_NUMBER})*|(?i:prologue|epilogue|preface|introduction|afterword|foreword|appendix))\.?(?:\s*[:.\-—–]\s*\S.*|\s+\p{{Lu}}.*)?$"
    ))
    .unwrap()
});
static LATIN_BARE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(r"^(?i:chapter|book|part|volume)\s+{LATIN_NUMBER}(?:[\s-]{LATIN_NUMBER})*\.?$")).unwrap()
});
/// Bare numeric headings ("001 联盟远征军", "1. 山猫流浪记", "251、大梦学宫", "【001】标题"),
/// enabled automatically for whole books or long unsplit stretches.
static BARE_NUMERIC_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:[【『\[\(（〔〖][\s　]*([0-9０-９]{1,4})[\s　]*[】』\]\)）〕〗][\s　]*|([0-9０-９]{1,4})(?:[\s　]*[．.、:：\-—][\s　]*|[\s　]+))(\S.*)$")
        .unwrap()
});
/// Standalone Arabic numeral headings ("001", "1", "【01】", "（1）", "- 1 -", "=== 01 ===").
static BARE_NUMERIC_ONLY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:[【『\[\(（〔〖][\s　]*([0-9０-９]{1,4})[\s　]*[】』\]\)）〕〗]|[=\-—–*~～·\s　]*([0-9０-９]{1,4})[．.、:：]?[\s　=\-—–*~～·]*)$")
        .unwrap()
});
/// Chinese numeral chapter headings ("一、标题", "（一）标题", "【十二】标题", "一 标题", or standalone "一", "（二）").
static CN_NUMERAL_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?:[【『\[\(（〔〖][\s　]*([零〇一二三四五六七八九十百千两]{1,8})[\s　]*[】』\]\)）〕〗](?:[\s　：:．.、·\-—]*(\S.*))?|([零〇一二三四五六七八九十百千两]{1,8})(?:[\s　]*[、．.:：][\s　]*(\S.*)|[\s　]+(\S.*)|$))$")
        .unwrap()
});
/// Roman numeral chapter headings ("I", "IV", "II. The Return", "IX — Ending").
static ROMAN_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^([IVXLC]{1,8})(?:[\s　]*[.\-—–:：][\s　]*(\S.*))?$").unwrap()
});
/// Markdown-style headings inside plain `.txt` files ("# 标题", "## 第二节").
static MARKDOWN_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^#{1,3}[\s　]+(\S.*)$").unwrap()
});

/// Built-in one-tap structural chapter rule presets exposed in 编码和目录 across all platforms.
pub fn rule_presets() -> Vec<(String, Option<String>)> {
    vec![
        (crate::i18n::tr("自动", "Auto"), None),
        (
            crate::i18n::tr("第X章", "第X章"),
            Some(r"^第[\s　]*[0-9０-９零〇一二三四五六七八九十百千万两]+[\s　]*[章回节節卷部篇集幕话話]".into()),
        ),
        (
            crate::i18n::tr("一、/（一）", "一、/(一)"),
            Some(r"^(?:[（(【\[〔][\s　]*[零〇一二三四五六七八九十百千两]+[\s　]*[）)\]】〕]|[零〇一二三四五六七八九十百千两]+(?:[\s　]*[、.．:：]|[\s　]+|$))".into()),
        ),
        (
            crate::i18n::tr("1. / 001", "1. / 001"),
            Some(r"^(?:[【『\[（(][\s　]*[0-9０-９]{1,4}[\s　]*[】』\]）)]|[0-9０-９]{1,4}(?:[\s　]*[．.、:：\-—]|[\s　]+|$))".into()),
        ),
        (
            "Chapter".into(),
            Some(r"(?i)^(?:chapter|ch\.|part|book|volume|vol\.|section|episode|act)\s*(?:[0-9]+|[ivxlcdm]+)\b".into()),
        ),
        (
            crate::i18n::tr("# 标题", "# Heading"),
            Some(r"^#{1,3}[\s　]+\S".into()),
        ),
    ]
}

/// Strips balanced outer brackets and leading decoration / volume prefixes so headings like
/// "正文 第1章 …", "【第1章 …】", "☆、第1章 …" or "=== 第1章 … ===" match cleanly.
fn unwrap_heading_candidate(line: &str) -> &str {
    let mut s = trim(line);
    for (open, close) in [('【', '】'), ('『', '』'), ('「', '」'), ('[', ']'), ('（', '）'), ('(', ')'), ('《', '》')] {
        if let Some(inner) = s.strip_prefix(open).and_then(|rest| rest.strip_suffix(close)) {
            s = trim(inner);
            break;
        }
    }
    let stripped = s.trim_start_matches(|c: char| {
        matches!(c, '☆' | '★' | '●' | '◆' | '◇' | '※' | '•' | '·' | '=' | '-' | '—' | '*' | '#' | '~' | '～')
    });
    if stripped.len() < s.len() {
        s = trim(stripped.trim_start_matches('、'));
    }
    if let Some(m) = VOLUME_PREFIX.find(s)
        && s[m.end()..].starts_with('第')
    {
        s = &s[m.end()..];
    }
    s
}

/// Characters that immediately follow "第X章" in prose ("第三章说的是…", "第一章里…") rather than
/// starting a compact title without a space ("第1章山村少年").
const PROSE_AFTER_CHAPTER: &str = "说写讲里中的是有会在就把被给让到了也都还很太真不没可但而和与才便又再只却并若如虽因为从向对于以之其这那他她它我你们过完后前末尾头";

pub fn is_heading(line: &str) -> bool {
    let n = line.chars().count();
    if n == 0 || n > 70 {
        return false;
    }
    // Dialogue lines starting with quotes are prose, not chapter headings.
    if line.starts_with(['“', '”', '"', '\'']) {
        return false;
    }
    let candidate = unwrap_heading_candidate(line);
    if candidate.is_empty() {
        return false;
    }
    if CJK_HEADING.is_match(candidate) || NAMED_HEADING.is_match(candidate) {
        // "第三章说的是……。" is a sentence, not a heading; web-novel titles often contain ！ / ？.
        return !candidate.contains('。');
    }
    if let Some(c) = CJK_HEADING_COMPACT.captures(candidate) {
        let next = c[1].chars().next().unwrap_or(' ');
        return n <= 60
            && !candidate.contains('。')
            && !candidate.ends_with(['，', '；', '：', '、', ',', ';', ':'])
            && !PROSE_AFTER_CHAPTER.contains(next);
    }
    n <= 60 && LATIN_HEADING.is_match(candidate)
}

/// A heading with only its number ("第一章", "CHAPTER I."), whose name may be on the next line.
fn is_bare_heading(line: &str) -> bool {
    let candidate = unwrap_heading_candidate(line);
    CJK_BARE.is_match(candidate) || LATIN_BARE.is_match(candidate)
}

static COUPLET_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(r"^(第{CJK_NUMBER}回)[\s　]+(\p{{Han}}{{5,9}})[\s　]+(\p{{Han}}{{5,9}})[\s　]+(\S.*)$")).unwrap()
});

static COUPLET: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^(\p{Han}{5,9})[\s　]+(\p{Han}{5,9})$").unwrap());

/// "賈雨村夤緣复舊職　林黛玉拋父進京都": the name of a chapter in a classical novel, which may
/// be followed directly by the chapter's text.
fn is_couplet(line: &str) -> bool {
    COUPLET.captures(line).is_some_and(|c| c[1].chars().count() == c[2].chars().count())
}

/// Splits text that ran on into a heading line off the heading. Chapter titles of classical
/// novels are couplets of two equal halves ("第三十一回　撕扇子作千金一笑　因麒麟伏白首雙星"), so
/// anything after the second half is the chapter's first words.
fn split_heading(line: &str) -> (String, Option<String>) {
    if let Some(c) = COUPLET_HEADING.captures(line)
        && c[2].chars().count() == c[3].chars().count() {
            return (format!("{} {} {}", collapse_inner(&c[1]), &c[2], &c[3]), Some(c[4].to_string()));
        }
    (collapse_inner(line), None)
}

fn is_decoration(line: &str) -> bool {
    line.chars().count() >= 3
        && line.chars().all(|c| matches!(c, '─' | '—' | '-' | '=' | '*' | '~' | '_' | '·' | '－' | '＝' | '＊' | '※' | ' ' | '　'))
}

/// `Some(true)` for "*** START OF THE PROJECT GUTENBERG EBOOK …", `Some(false)` for its "END".
fn is_gutenberg_marker(line: &str) -> Option<bool> {
    let upper = line.trim_start_matches(['*', ' ']).to_ascii_uppercase();
    if !upper.contains("PROJECT GUTENBERG") {
        return None;
    }
    if upper.starts_with("START OF") {
        Some(true)
    } else if upper.starts_with("END OF") {
        Some(false)
    } else {
        None
    }
}

fn is_trim_char(c: char) -> bool {
    c.is_whitespace() || matches!(c, '\u{FEFF}' | '\u{200B}' | '\u{200C}' | '\u{200D}' | '\u{2060}' | '\u{3164}' | '\u{2800}')
}

fn trim(line: &str) -> &str {
    line.trim_matches(is_trim_char)
}

fn indent(line: &str) -> usize {
    line.chars()
        .take_while(|&c| is_trim_char(c))
        .filter(|c| c.is_whitespace() || matches!(*c, '\u{3164}' | '\u{2800}'))
        .map(|c| if matches!(c, '\u{3000}' | '\u{3164}' | '\u{2800}') { 2 } else { 1 })
        .sum()
}

/// How the lines of a file are laid out.
struct Layout {
    /// The width hard-wrapped lines were wrapped at, if the file is hard-wrapped at all. Files
    /// with one paragraph per line have wildly varying line widths and no such width.
    wrap: Option<usize>,
    /// The indent of continuation lines; paragraphs start indented further.
    base_indent: usize,
}

impl Layout {
    fn of(lines: &[&str]) -> Layout {
        let body: Vec<&str> = lines.iter().copied().filter(|l| !trim(l).is_empty()).collect();
        if body.len() < 20 {
            return Layout { wrap: None, base_indent: 0 };
        }
        let mut widths: Vec<usize> = body.iter().map(|l| width(l.trim_end())).collect();
        widths.sort_unstable();
        let w = widths[widths.len() * 9 / 10];
        let full = widths.iter().filter(|&&x| x * 100 >= w * 85).count();
        let mut indents: Vec<usize> = body.iter().map(|l| indent(l)).collect();
        indents.sort_unstable();
        // When (nearly) every line starts with the same indent, every line starts a paragraph.
        let mut common = (0, 0);
        for run in indents.chunk_by(|a, b| a == b) {
            if run.len() > common.1 {
                common = (run[0], run.len());
            }
        }
        let every_line_indented = common.0 > 0 && common.1 * 10 >= body.len() * 8;
        // Hard wrapping happens at 60–80 columns; most lines then sit near the maximum.
        let wrapped = w <= 200 && full * 100 >= body.len() * 35 && !every_line_indented;
        Layout { wrap: wrapped.then_some(w), base_indent: indents[indents.len() / 20] }
    }

    fn is_full(&self, raw: &str) -> bool {
        self.wrap.is_some_and(|w| width(raw.trim_end()) * 10 >= w * 8)
    }
}

/// A text file read one way: in an encoding, with a chapter rule.
pub struct Analysis {
    pub decoded: Decoded,
    pub book: TextBook,
    /// Each chapter's title, length in characters with its parts put back together, and the
    /// section it starts.
    pub outline: Vec<(Option<String>, usize, usize)>,
}

pub fn analyze(bytes: &[u8], encoding: Option<&'static Encoding>, headings: &Headings) -> Analysis {
    let decoded = decode_as(bytes, encoding);
    let book = structure_with(&decoded.text, headings);
    let mut outline: Vec<(Option<String>, usize, usize)> = Vec::new();
    for (i, ch) in book.chapters.iter().enumerate() {
        let n = ch.paragraphs.iter().map(|p| p.chars().count()).sum::<usize>();
        match outline.last_mut() {
            Some(last) if ch.continued => last.1 += n,
            _ => outline.push((ch.title.clone(), n, i)),
        }
    }
    Analysis { decoded, book, outline }
}

/// Finds the title, author, paragraphs and chapters of a text file.
pub fn structure(text: &str) -> TextBook {
    structure_with(text, &Headings::default())
}

pub fn structure_with(text: &str, headings: &Headings) -> TextBook {
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<&str> = text.split('\n').collect();
    let (extra_headings, bare_extra_headings) = if headings.0.is_none() {
        detect_extra_headings(&lines, 0)
    } else {
        (HashSet::new(), HashSet::new())
    };
    let (title, title_explicit, author, start) = front_matter(&lines, headings, &extra_headings);
    let language = guess_language(&text);
    let mut chapters = chapters_from(&lines, start, headings, &extra_headings, &bare_extra_headings, language, true);
    if chapters.len() == 1 && chapters[0].title.is_none() {
        chapters[0].title = title.clone();
    }
    TextBook { title, title_explicit, author, language, chapters }
}

/// Paragraphs and chapters only, for text whose title is known from elsewhere.
pub fn chapters(text: &str) -> Vec<Chapter> {
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    let lines: Vec<&str> = text.split('\n').collect();
    let (extra_headings, bare_extra_headings) = detect_extra_headings(&lines, 0);
    let language = guess_language(&text);
    chapters_from(&lines, 0, &Headings::default(), &extra_headings, &bare_extra_headings, language, false)
}

/// Parses an ASCII or fullwidth decimal integer ("001", "２５０").
fn parse_digits(s: &str) -> Option<u32> {
    let mut val: u32 = 0;
    let mut any = false;
    for c in s.chars() {
        let d = match c {
            '0'..='9' => c as u32 - '0' as u32,
            '０'..='９' => c as u32 - '０' as u32,
            _ => return None,
        };
        val = val.checked_mul(10)?.checked_add(d)?;
        any = true;
    }
    any.then_some(val)
}

/// Parses a Chinese numeral ("一".."九千九百九十九", or positional "一零一") into 1..=9999.
fn parse_chinese_numeral(s: &str) -> Option<u32> {
    let digit = |c: char| -> Option<u32> {
        match c {
            '零' | '〇' => Some(0),
            '一' | '壹' => Some(1),
            '二' | '两' | '兩' | '贰' | '貳' => Some(2),
            '三' | '叁' | '參' => Some(3),
            '四' | '肆' => Some(4),
            '五' | '伍' => Some(5),
            '六' | '陆' | '陸' => Some(6),
            '七' | '柒' => Some(7),
            '八' | '捌' => Some(8),
            '九' | '玖' => Some(9),
            _ => None,
        }
    };
    let unit = |c: char| -> Option<u32> {
        match c {
            '十' | '拾' => Some(10),
            '百' | '佰' => Some(100),
            '千' | '仟' => Some(1000),
            _ => None,
        }
    };
    if s.is_empty() {
        return None;
    }
    let has_unit = s.chars().any(|c| unit(c).is_some());
    if !has_unit {
        let mut val: u32 = 0;
        for c in s.chars() {
            val = val.checked_mul(10)?.checked_add(digit(c)?)?;
        }
        return (1..=9999).contains(&val).then_some(val);
    }
    let mut total: u32 = 0;
    let mut current: u32 = 0;
    let mut has_current = false;
    let mut last_unit: u32 = u32::MAX;
    for c in s.chars() {
        if let Some(d) = digit(c) {
            if has_current && current > 0 {
                return None;
            }
            current = d;
            has_current = true;
        } else if let Some(u) = unit(c) {
            if u >= last_unit {
                return None;
            }
            let mult = if has_current { current } else { 1 };
            total = total.checked_add(mult.checked_mul(u)?)?;
            current = 0;
            has_current = false;
            last_unit = u;
        } else {
            return None;
        }
    }
    if has_current {
        total = total.checked_add(current)?;
    }
    (1..=9999).contains(&total).then_some(total)
}

/// Parses a canonical uppercase Roman numeral ("I".."CC", 1..=200). Rejects `D`/`M` and
/// non-canonical forms so English words like "MIX", "DIM", "CIVIL" never match.
fn parse_roman_numeral(s: &str) -> Option<u32> {
    if s.is_empty() || s.len() > 8 {
        return None;
    }
    let val = |b: u8| -> Option<u32> {
        match b {
            b'I' => Some(1),
            b'V' => Some(5),
            b'X' => Some(10),
            b'L' => Some(50),
            b'C' => Some(100),
            _ => None,
        }
    };
    let bytes = s.as_bytes();
    let mut total = 0u32;
    let mut i = 0;
    while i < bytes.len() {
        let v = val(bytes[i])?;
        if i + 1 < bytes.len() {
            let next = val(bytes[i + 1])?;
            if v < next {
                total += next - v;
                i += 2;
                continue;
            }
        }
        total += v;
        i += 1;
    }
    if !(1..=200).contains(&total) {
        return None;
    }
    // Canonical check: re-encode and compare.
    let mut rem = total;
    let mut canon = String::with_capacity(8);
    for &(num, sym) in &[(100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
        while rem >= num {
            canon.push_str(sym);
            rem -= num;
        }
    }
    (canon == s).then_some(total)
}

/// Units after a number that mark a date, quantity or list item rather than a chapter title
/// ("2026年…", "100元…", "3个人…").
const QUANTITY_AFTER_NUMBER: &str = "年月日号点分秒元块万亿千百个名人次岁米斤克%％";

fn bare_numeric_chapter(line: &str) -> Option<u32> {
    let n = line.chars().count();
    if n < 2 || n > 60 || line.contains('。') || line.starts_with(['“', '”', '"', '\'']) {
        return None;
    }
    let c = BARE_NUMERIC_HEADING.captures(line)?;
    let num_str = c.get(1).or_else(|| c.get(2))?.as_str();
    let num = parse_digits(num_str)?;
    if num == 0 || num > 9999 {
        return None;
    }
    let title = trim(&c[3]);
    if title.is_empty() || title.ends_with(['，', '；', '：', ',', ';', ':']) {
        return None;
    }
    let first = title.chars().next().unwrap_or(' ');
    if QUANTITY_AFTER_NUMBER.contains(first) {
        return None;
    }
    Some(num)
}

fn bare_numeric_only(line: &str) -> Option<u32> {
    if line.chars().count() > 20 {
        return None;
    }
    let c = BARE_NUMERIC_ONLY.captures(line)?;
    let num_str = c.get(1).or_else(|| c.get(2))?.as_str();
    let num = parse_digits(num_str)?;
    if num == 0 || num > 9999 || (1900..=2100).contains(&num) {
        return None;
    }
    Some(num)
}

/// Returns `(chapter_number, is_bare_without_title)` for Chinese numeral headings.
fn chinese_numeral_chapter(line: &str) -> Option<(u32, bool)> {
    let n = line.chars().count();
    if n == 0 || n > 50 || line.contains('。') || line.starts_with(['“', '”', '"', '\'']) {
        return None;
    }
    let c = CN_NUMERAL_HEADING.captures(line)?;
    let num_str = c.get(1).or_else(|| c.get(3))?.as_str();
    let num = parse_chinese_numeral(num_str)?;
    let title = c.get(2).or_else(|| c.get(4)).or_else(|| c.get(5)).map(|m| trim(m.as_str()));
    if let Some(t) = title {
        if t.is_empty() || t.ends_with(['，', '；', '：', ',', ';', ':']) {
            return None;
        }
        return Some((num, false));
    }
    Some((num, true))
}

/// Returns `(chapter_number, is_bare_without_title)` for Roman numeral headings.
fn roman_chapter(line: &str) -> Option<(u32, bool)> {
    let n = line.chars().count();
    if n == 0 || n > 50 || line.contains('。') || line.starts_with(['“', '”', '"', '\'']) {
        return None;
    }
    let c = ROMAN_HEADING.captures(line)?;
    let num = parse_roman_numeral(&c[1])?;
    if let Some(t) = c.get(2).map(|m| trim(m.as_str())) {
        if t.is_empty() || t.ends_with(['，', '；', '：', ',', ';', ':']) {
            return None;
        }
        return Some((num, false));
    }
    Some((num, true))
}

fn markdown_chapter(line: &str) -> bool {
    let n = line.chars().count();
    if !(3..=60).contains(&n) || line.contains('。') {
        return false;
    }
    MARKDOWN_HEADING.captures(line).is_some_and(|c| {
        let t = trim(&c[1]);
        !t.is_empty() && !t.ends_with(['，', '；', '：', ',', ';', ':'])
    })
}

#[derive(Clone, Copy)]
struct HeadingCand {
    line_i: usize,
    num: Option<u32>,
    offset: usize,
    bare: bool,
}

#[derive(Clone, Copy)]
struct FamilySpec {
    numbered: bool,
    min_median_gap: usize,
    priority: i64,
    max_gap_ratio_pct: usize,
}

struct EvaluatedFamily {
    accepted: Vec<HeadingCand>,
    score: i64,
}

fn evaluate_family(
    cands: &[HeadingCand],
    stretch_start: usize,
    stretch_end: usize,
    whole_book: bool,
    spec: FamilySpec,
) -> Option<EvaluatedFamily> {
    let stretch_chars = stretch_end.saturating_sub(stretch_start);
    const MIN_COUNT: usize = 3;
    if cands.len() < MIN_COUNT {
        return None;
    }

    // Filter out isolated tight inline numbered lists (tiny gap on both sides), while keeping
    // real chapters spaced apart and preserving leading TOC runs (dropped later by drop_contents_lists).
    let mut accepted: Vec<HeadingCand> = Vec::with_capacity(cands.len());
    for (idx, &c) in cands.iter().enumerate() {
        let prev_gap = idx.checked_sub(1).map(|p| c.offset.saturating_sub(cands[p].offset)).unwrap_or(usize::MAX);
        let next_gap = cands.get(idx + 1).map(|n| n.offset.saturating_sub(c.offset)).unwrap_or(usize::MAX);
        if prev_gap >= 150 || next_gap >= 150 {
            accepted.push(c);
        }
    }
    if accepted.len() < MIN_COUNT {
        return None;
    }

    let mut body_gaps: Vec<usize> = Vec::with_capacity(accepted.len() + 1);
    let mut sequential = 0usize;
    let mut transitions = 0usize;
    for w in accepted.windows(2) {
        let gap = w[1].offset.saturating_sub(w[0].offset);
        if gap >= 50 {
            body_gaps.push(gap);
        }
        if let (Some(n0), Some(n1)) = (w[0].num, w[1].num) {
            transitions += 1;
            if n1 > n0 && n1 <= n0 + 20 {
                sequential += 1;
            }
        }
    }
    // Include the last chapter's body inside the stretch so all real chapter bodies count.
    let tail_gap = stretch_end.saturating_sub(accepted.last().unwrap().offset);
    if tail_gap >= 50 {
        body_gaps.push(tail_gap);
    }

    if body_gaps.len() < MIN_COUNT {
        return None;
    }
    if spec.numbered && (sequential < 2 || sequential * 2 < transitions) {
        return None;
    }

    body_gaps.sort_unstable();
    let median_gap = body_gaps[body_gaps.len() / 2];
    if median_gap < spec.min_median_gap {
        return None;
    }

    // Verify the headings actually break up the stretch meaningfully.
    let mut max_after = accepted[0].offset.saturating_sub(stretch_start);
    for w in accepted.windows(2) {
        max_after = max_after.max(w[1].offset.saturating_sub(w[0].offset));
    }
    max_after = max_after.max(tail_gap);
    if !whole_book && max_after * 100 > stretch_chars * spec.max_gap_ratio_pct {
        return None;
    }

    // Score: prefer numbered sequential matches, strong gap reduction, and natural chapter lengths.
    let reduction = stretch_chars.saturating_sub(max_after) as i64 * 1000 / stretch_chars.max(1) as i64;
    let seq_bonus = if spec.numbered && transitions > 0 {
        (sequential as i64 * 400) / transitions as i64
    } else {
        0
    };
    let size_bonus = if (600..=15_000).contains(&median_gap) { 250 } else { 0 };
    let score = spec.priority + reduction + seq_bonus + size_bonus;
    Some(EvaluatedFamily { accepted, score })
}

/// Multi-family whole-book and local-stretch chapter recovery.
///
/// Runs when the standard rule finds no chapters across a book (≥ 3,000 chars), or leaves any
/// individual stretch unusually long (≥ 12,000 chars and ≥ 3× median, or ≥ 25,000 chars). Each
/// unsplit stretch is analysed independently so numbered lists inside normal chapters never
/// interfere with format-switched volumes or extras (e.g. `001`, `一、`, `（一）`, `I`, `# `).
fn detect_extra_headings(lines: &[&str], start: usize) -> (HashSet<usize>, HashSet<usize>) {
    let mut non_empty: Vec<(usize, &str, usize)> = Vec::new();
    let mut std_anchors: Vec<(usize, usize)> = Vec::new(); // (pos in non_empty, char offset)
    let mut total_chars = 0usize;

    for (i, raw) in lines.iter().enumerate().skip(start) {
        let line = trim(raw);
        if line.is_empty() {
            continue;
        }
        let pos = non_empty.len();
        if is_heading(line) {
            std_anchors.push((pos, total_chars));
        }
        non_empty.push((i, line, total_chars));
        total_chars += line.chars().count();
    }

    if total_chars < 3_000 || non_empty.is_empty() {
        return (HashSet::new(), HashSet::new());
    }

    // Build stretches between standard headings.
    let mut stretches: Vec<(usize, usize, usize, usize)> = Vec::new(); // (ne_lo, ne_hi, off_lo, off_hi)
    if std_anchors.is_empty() {
        stretches.push((0, non_empty.len(), 0, total_chars));
    } else {
        let mut prev_pos = 0usize;
        let mut prev_off = 0usize;
        for &(anc_pos, anc_off) in &std_anchors {
            if anc_pos > prev_pos {
                stretches.push((prev_pos, anc_pos, prev_off, anc_off));
            }
            prev_pos = anc_pos + 1;
            prev_off = anc_off;
        }
        if prev_pos < non_empty.len() {
            stretches.push((prev_pos, non_empty.len(), prev_off, total_chars));
        }
    }

    let median_std = if std_anchors.len() >= 3 {
        let mut sizes: Vec<usize> = stretches
            .iter()
            .map(|&(_, _, lo, hi)| hi.saturating_sub(lo))
            .filter(|&n| n > 0)
            .collect();
        if sizes.len() >= 3 {
            sizes.sort_unstable();
            Some(sizes[sizes.len() / 2])
        } else {
            None
        }
    } else {
        None
    };

    let whole_book = std_anchors.is_empty();
    let mut extra = HashSet::new();
    let mut bare_extra = HashSet::new();

    for (ne_lo, ne_hi, off_lo, off_hi) in stretches {
        let stretch_chars = off_hi.saturating_sub(off_lo);
        let needs_recovery = if whole_book {
            stretch_chars >= 3_000
        } else {
            stretch_chars >= 12_000 && (median_std.is_some_and(|m| stretch_chars >= m.saturating_mul(3)) || stretch_chars >= 25_000)
        };
        if !needs_recovery {
            continue;
        }

        let mut arabic_titled = Vec::new();
        let mut arabic_bare = Vec::new();
        let mut cn_num = Vec::new();
        let mut roman = Vec::new();
        let mut markdown = Vec::new();

        for &(line_i, line, off) in &non_empty[ne_lo..ne_hi] {
            if let Some(num) = bare_numeric_chapter(line) {
                arabic_titled.push(HeadingCand { line_i, num: Some(num), offset: off, bare: false });
            } else if let Some(num) = bare_numeric_only(line) {
                arabic_bare.push(HeadingCand { line_i, num: Some(num), offset: off, bare: true });
            }
            if let Some((num, bare)) = chinese_numeral_chapter(line) {
                cn_num.push(HeadingCand { line_i, num: Some(num), offset: off, bare });
            }
            if let Some((num, bare)) = roman_chapter(line) {
                roman.push(HeadingCand { line_i, num: Some(num), offset: off, bare });
            }
            if markdown_chapter(line) {
                markdown.push(HeadingCand { line_i, num: None, offset: off, bare: false });
            }
        }

        let mut best: Option<EvaluatedFamily> = None;
        let mut consider = |cand: Option<EvaluatedFamily>| {
            if let Some(eval) = cand {
                if best.as_ref().is_none_or(|cur| eval.score > cur.score) {
                    best = Some(eval);
                }
            }
        };

        consider(evaluate_family(
            &arabic_titled,
            off_lo,
            off_hi,
            whole_book,
            FamilySpec { numbered: true, min_median_gap: 300, priority: 500, max_gap_ratio_pct: 75 },
        ));
        consider(evaluate_family(
            &cn_num,
            off_lo,
            off_hi,
            whole_book,
            FamilySpec { numbered: true, min_median_gap: 350, priority: 480, max_gap_ratio_pct: 75 },
        ));
        consider(evaluate_family(
            &arabic_bare,
            off_lo,
            off_hi,
            whole_book,
            FamilySpec { numbered: true, min_median_gap: 600, priority: 440, max_gap_ratio_pct: 75 },
        ));
        consider(evaluate_family(
            &roman,
            off_lo,
            off_hi,
            whole_book,
            FamilySpec { numbered: true, min_median_gap: 600, priority: 420, max_gap_ratio_pct: 75 },
        ));
        consider(evaluate_family(
            &markdown,
            off_lo,
            off_hi,
            whole_book,
            FamilySpec { numbered: false, min_median_gap: 500, priority: 360, max_gap_ratio_pct: 70 },
        ));

        if let Some(winner) = best {
            for c in winner.accepted {
                extra.insert(c.line_i);
                if c.bare {
                    bare_extra.insert(c.line_i);
                }
            }
        }
    }

    (extra, bare_extra)
}

/// Silently segments a long TXT that truly has zero chapter headings into ~10k-char navigable
/// sections (preferring `* * *` scene breaks) so the book gets a usable TOC automatically.
fn auto_section_unheaded(chapters: &mut Vec<Chapter>, language: &str) {
    const MIN_AUTO_CHARS: usize = 20_000;
    const TARGET_CHARS: usize = 10_000;
    const MIN_SCENE_BREAK_CHARS: usize = 5_000;
    const MIN_TAIL_CHARS: usize = 3_000;

    if chapters.len() != 1 || chapters[0].title.is_some() {
        return;
    }
    let total: usize = chapters[0].paragraphs.iter().map(|p| p.chars().count()).sum();
    if total < MIN_AUTO_CHARS {
        return;
    }

    let cjk = matches!(language, "zh" | "ja");
    let make_title = |n: usize| -> String {
        if cjk { format!("第 {n} 节") } else { format!("Section {n}") }
    };

    let paras = std::mem::take(&mut chapters[0].paragraphs);
    let mut out: Vec<Chapter> = Vec::new();
    let mut cur: Vec<String> = Vec::new();
    let mut cur_chars = 0usize;
    let mut consumed = 0usize;

    for p in paras {
        let n = p.chars().count();
        let remaining = total.saturating_sub(consumed + n);
        if p == SCENE_BREAK && cur_chars >= MIN_SCENE_BREAK_CHARS && remaining >= MIN_TAIL_CHARS {
            out.push(Chapter { title: Some(make_title(out.len() + 1)), paragraphs: std::mem::take(&mut cur), continued: false });
            cur_chars = 0;
            consumed += n;
            continue;
        }
        cur.push(p);
        cur_chars += n;
        consumed += n;
        if cur_chars >= TARGET_CHARS && remaining >= MIN_TAIL_CHARS {
            out.push(Chapter { title: Some(make_title(out.len() + 1)), paragraphs: std::mem::take(&mut cur), continued: false });
            cur_chars = 0;
        }
    }
    if !cur.is_empty() {
        out.push(Chapter { title: Some(make_title(out.len() + 1)), paragraphs: cur, continued: false });
    }
    if out.len() >= 2 {
        *chapters = out;
    } else if let Some(only) = out.into_iter().next() {
        chapters[0].paragraphs = only.paragraphs;
    }
}

fn chapters_from(
    lines: &[&str],
    start: usize,
    headings: &Headings,
    extra_headings: &HashSet<usize>,
    bare_extra_headings: &HashSet<usize>,
    language: &str,
    auto_section: bool,
) -> Vec<Chapter> {
    let layout = Layout::of(lines);

    let mut chapters = vec![Chapter::default()];
    let mut para: Option<String> = None;
    let mut prev_full = false;
    // The chapter just started with a bare "第一章" / "01" / "（一）"; its name may follow on its own line.
    let mut bare_heading = false;

    fn end_para(para: &mut Option<String>, chapters: &mut [Chapter]) {
        if let Some(p) = para.take() {
            chapters.last_mut().unwrap().paragraphs.push(p);
        }
    }

    for (i, raw) in lines.iter().enumerate().skip(start) {
        let line = trim(raw);
        if line.is_empty() {
            end_para(&mut para, &mut chapters);
            prev_full = false;
            continue;
        }
        if headings.is(line) || extra_headings.contains(&i) {
            end_para(&mut para, &mut chapters);
            let (title, rest) = split_heading(line);
            chapters.push(Chapter { title: Some(title), ..Default::default() });
            // Text that ran on into the heading line continues on the next line.
            prev_full = rest.is_some();
            para = rest;
            bare_heading = if extra_headings.contains(&i) {
                bare_extra_headings.contains(&i)
            } else {
                headings.is_bare(line)
            };
            continue;
        }
        if let Some(starting) = is_gutenberg_marker(line) {
            // Project Gutenberg's licence header and footer become sections of their own.
            end_para(&mut para, &mut chapters);
            if !starting {
                chapters.push(Chapter::default());
            }
            chapters.last_mut().unwrap().paragraphs.push(line.to_string());
            if starting {
                chapters.push(Chapter::default());
            }
            prev_full = false;
            bare_heading = false;
            continue;
        }
        if is_decoration(line) {
            end_para(&mut para, &mut chapters);
            let current = chapters.last_mut().unwrap();
            if current.paragraphs.last().is_some_and(|p| p != SCENE_BREAK) {
                current.paragraphs.push(SCENE_BREAK.into());
            }
            prev_full = false;
            continue;
        }
        if bare_heading {
            bare_heading = false;
            // The name stands alone: the text starts after a blank or a new indented paragraph.
            let stands_alone = lines.get(i + 1).is_none_or(|next| {
                let t = trim(next);
                t.is_empty()
                    || is_decoration(t)
                    || headings.is(t)
                    || extra_headings.contains(&(i + 1))
                    || indent(next) > layout.base_indent
            });
            let ends_sentence = line.ends_with(['。', '！', '？', '，', '；', '：', '.', '!', '?', ',', ';', ':']);
            if para.is_none() && (stands_alone || is_couplet(line)) && width(line) <= 60 && !ends_sentence {
                if let Some(t) = &mut chapters.last_mut().unwrap().title {
                    t.push(' ');
                    t.push_str(&collapse_inner(line));
                }
                continue;
            }
        }
        let continues = para.is_some() && prev_full && indent(raw) <= layout.base_indent;
        if continues {
            let p = para.as_mut().unwrap();
            let last = p.chars().last().unwrap_or(' ');
            let first = line.chars().next().unwrap_or(' ');
            if !(is_wide(last) || is_wide(first)) {
                p.push(' ');
            }
            p.push_str(line);
        } else {
            end_para(&mut para, &mut chapters);
            para = Some(line.to_string());
        }
        prev_full = layout.is_full(raw);
    }
    end_para(&mut para, &mut chapters);

    chapters.retain(|c| c.title.is_some() || !c.paragraphs.is_empty());
    // A heading repeated after a separator line: keep the one with the text.
    let mut i = 0;
    while i + 1 < chapters.len() {
        if chapters[i].paragraphs.is_empty() && chapters[i].title == chapters[i + 1].title {
            chapters.remove(i);
        } else {
            i += 1;
        }
    }
    for c in &mut chapters {
        if c.paragraphs.last().is_some_and(|p| p == SCENE_BREAK) {
            c.paragraphs.pop();
        }
    }
    drop_contents_lists(&mut chapters);
    if auto_section && headings.0.is_none() {
        auto_section_unheaded(&mut chapters, language);
    }
    chapters.into_iter().flat_map(split_long).collect()
}

const TITLE_LABELS: &[&str] = &["书名", "書名", "Title"];
const AUTHOR_LABELS: &[&str] = &["作者", "著者", "Author"];

/// Strips `open` and `close` only when they form a single balanced outer pair wrapping all of `s`.
/// Preserves strings with separate bracketed segments like `《上》《下》` or `【甲】【乙】`.
fn strip_matching_pair(s: &str, open: char, close: char) -> Option<&str> {
    let inner = s.strip_prefix(open)?.strip_suffix(close)?;
    let mut depth: i32 = 1;
    for c in inner.chars() {
        if c == open {
            depth += 1;
        } else if c == close {
            depth -= 1;
            if depth == 0 {
                return None;
            }
        }
    }
    (depth == 1).then_some(inner)
}

/// Strips enclosing pairs of Chinese book-title marks (`《…》`) only when they wrap the whole
/// string (e.g. `《三体》` → `三体`), preserving `作者《作品名》`, `《作品名》作者`, and `《上》《下》`.
pub(crate) fn strip_book_marks(mut s: &str) -> &str {
    loop {
        let trimmed = trim(s);
        match strip_matching_pair(trimmed, '《', '》') {
            Some(inner) if !trim(inner).is_empty() => s = trim(inner),
            _ => return trimmed,
        }
    }
}

/// Strips one or two pairs of matching decorative brackets ("『…』", "【…】", "《…》"…).
fn strip_brackets(mut s: &str) -> &str {
    for _ in 0..2 {
        let before = s;
        s = trim(s);
        for (open, close) in [('『', '』'), ('【', '】'), ('「', '」'), ('《', '》'), ('[', ']'), ('（', '）'), ('(', ')')] {
            if let Some(inner) = strip_matching_pair(s, open, close) {
                s = trim(inner);
                break;
            }
        }
        if s == before {
            break;
        }
    }
    s
}

/// "作者：曹雪芹" / "『作者:曹雪芹』" → "曹雪芹".
fn labelled<'a>(line: &'a str, labels: &[&str]) -> Option<&'a str> {
    let inner = strip_brackets(line);
    let rest = labels.iter().find_map(|l| inner.strip_prefix(l))?;
    let value = trim(rest.trim_start().strip_prefix([':', '：'])?);
    let value = value.trim_end_matches(['』', '】', '」', ']', '）', ')']);
    let value = trim(value);
    (!value.is_empty()).then_some(value)
}

/// Download-site promos, URLs, metadata tags and watermarks commonly pasted at the top of web-novel
/// TXTs; never treat them as a book title.
fn looks_like_junk_title(line: &str) -> bool {
    let s = trim(line);
    if s.is_empty() || is_decoration(s) {
        return true;
    }
    let lower = s.to_ascii_lowercase();
    const URL_TOKENS: &[&str] = &[
        "http://", "https://", "www.", ".com", ".net", ".cn", ".org", ".cc", ".tv", ".la", ".me",
        ".xyz", ".top", ".info", ".txt", ".epub", ".zip", ".rar",
    ];
    if URL_TOKENS.iter().any(|t| lower.contains(t)) {
        return true;
    }
    if s.contains([':', '：', '/', '\\', '|', '=', '*', '#', '@', '©']) {
        return true;
    }
    // Unparsed metadata lines wrapped in 『…』 / 【…】 / […] / (…) are almost always site headers.
    if s.starts_with(['『', '【', '[', '（', '(']) {
        return true;
    }
    false
}

/// Cleans the author value after an `作者：` / `著者：` colon, stopping before trailing metadata.
fn clean_author_value(after_colon: &str) -> Option<String> {
    let raw_author = after_colon.split(['/', '|', '【', '『', '（', '(']).next().unwrap_or(after_colon);
    let author = trim(raw_author.trim_end_matches(['』', '】', '」', '》', ']', '）', ')']));
    (!author.is_empty()
        && author.chars().count() <= 30
        && !author.contains(['。', '！', '？', '，', '；', ',', ';'])
        && !looks_like_junk_title(author))
    .then(|| author.to_string())
}

/// Author-only lines: "作者：曹雪芹", "『作者:曹雪芹』", or prefixed labels like "本书作者：春溪笛"
/// / "原著作者：…" where a short CJK modifier sits directly before `作者：` with no separator.
fn labelled_author(line: &str) -> Option<String> {
    if let Some(v) = labelled(line, AUTHOR_LABELS) {
        let cleaned = strip_brackets(v);
        if !cleaned.is_empty() {
            return Some(cleaned.to_string());
        }
    }
    let inner = strip_brackets(line);
    if inner.is_empty() || inner.chars().count() > 80 {
        return None;
    }
    let (before, after_colon) = ["作者", "著者"].iter().find_map(|label| {
        let pos = inner.find(label)?;
        let after_label = &inner[pos + label.len()..];
        let after_colon = after_label.trim_start().strip_prefix([':', '：'])?;
        Some((&inner[..pos], after_colon))
    })?;
    let prefix_len = before.chars().count();
    if (1..=4).contains(&prefix_len) && before.chars().all(is_cjk) {
        return clean_author_value(after_colon);
    }
    None
}

/// Parses combined title + author headers common in web-novel TXTs and filenames:
/// "《暴风城打工实录》作者：又一个鱼雷", "『神农道君/作者:神威校尉』", "书名：三体 作者：刘慈欣".
/// Requires a structural boundary (closing bracket, whitespace, or separator) before `作者`/`著者`
/// so prefixed author labels like "本书作者：…" are never misread as book titles.
pub fn parse_title_author(raw: &str) -> Option<(String, Option<String>)> {
    let inner = strip_brackets(raw);
    if inner.is_empty() || inner.chars().count() > 80 {
        return None;
    }
    let split = ["作者", "著者"].iter().find_map(|label| {
        let pos = inner.find(label)?;
        let after_label = &inner[pos + label.len()..];
        let after_colon = after_label.trim_start().strip_prefix([':', '：'])?;
        Some((&inner[..pos], after_colon))
    })?;

    let has_boundary = split.0.ends_with(|c: char| {
        c.is_whitespace()
            || matches!(
                c,
                '/' | '|' | '-' | '—' | '–' | '·' | '(' | '（' | '[' | '【' | '『' | '》' | '】' | '』' | '」' | ')' | '）' | ']'
            )
    });
    if !has_boundary {
        return None;
    }

    let mut title_part = trim(split.0);
    // Drop separator characters between title and "作者：" ("/", "|", "（", "-", spaces).
    title_part = trim(title_part.trim_end_matches(|c: char| {
        matches!(c, '/' | '|' | '-' | '—' | '–' | '·' | '(' | '（' | '[' | '【' | '『' | ' ' | '\u{3000}')
    }));
    if let Some(v) = labelled(title_part, TITLE_LABELS) {
        title_part = v;
    }
    let title = trim(strip_brackets(title_part));
    if title.is_empty()
        || title.chars().count() > 40
        || title.contains(['。', '！', '？', '，', '；'])
        || looks_like_junk_title(title)
    {
        return None;
    }

    let author = clean_author_value(split.1);

    Some((title.to_string(), author))
}

/// Title and author: labelled lines near the top ("书名：…", Gutenberg's "Title: …"), combined
/// web-novel headers ("《书名》作者：…", "『书名/作者:…』"), or a clean short first line followed by
/// a short name. Returns the index of the first line after them.
fn front_matter(lines: &[&str], headings: &Headings, extra_headings: &HashSet<usize>) -> (Option<String>, bool, Option<String>, usize) {
    let mut title = None;
    let mut title_explicit = false;
    let mut author = None;
    for (i, raw) in lines.iter().enumerate().take(100) {
        let line = trim(raw);
        if line.is_empty() {
            continue;
        }
        if headings.is(line) || extra_headings.contains(&i) {
            break;
        }
        if let Some((t, a)) = parse_title_author(line) {
            if title.is_none() {
                title = Some(t);
                title_explicit = true;
            }
            if author.is_none() && a.is_some() {
                author = a;
            }
            continue;
        }
        if title.is_none()
            && let Some(v) = labelled(line, TITLE_LABELS).map(|v| strip_brackets(v).to_string()).filter(|v| !v.is_empty())
        {
            title = Some(v);
            title_explicit = true;
        }
        if author.is_none() {
            author = labelled_author(line);
        }
    }
    let mut start = 0;
    let mut seen = 0;
    for (i, raw) in lines.iter().enumerate() {
        let line = trim(raw);
        if line.is_empty() {
            continue;
        }
        seen += 1;
        let consumed = if labelled(line, TITLE_LABELS).is_some()
            || labelled_author(line).is_some()
            || parse_title_author(line).is_some()
        {
            true
        } else if seen == 1
            && title.is_none()
            && !headings.is(line)
            && !extra_headings.contains(&i)
            && !looks_like_junk_title(line)
            && line.chars().count() <= 30
            && !line.ends_with(['。', '！', '？', '，', '；', '.', '!', '?', ',', ';'])
        {
            title_explicit = strip_matching_pair(line, '《', '》').is_some();
            title = Some(strip_book_marks(line).to_string());
            true
        } else if seen == 2 && start > 0 && author.is_none() && !headings.is(line) && !extra_headings.contains(&i) {
            let name = line.strip_prefix("by ").or_else(|| line.strip_prefix("By ")).unwrap_or(line);
            let is_name = looks_like_name(name) || (name.len() < line.len() && name.len() <= 40);
            if is_name {
                author = Some(name.to_string());
            }
            is_name
        } else {
            false
        };
        if !consumed {
            break;
        }
        start = i + 1;
        if seen >= 6 {
            break;
        }
    }
    (title, title_explicit, author, start)
}

fn looks_like_name(s: &str) -> bool {
    let n = s.chars().count();
    (2..=6).contains(&n) && s.chars().all(|c| is_cjk(c) || c == '·')
}

fn collapse_inner(s: &str) -> String {
    let mut out = String::new();
    let mut space = false;
    for c in s.chars() {
        if c.is_whitespace() {
            space = !out.is_empty();
        } else {
            if space {
                out.push(' ');
                space = false;
            }
            out.push(c);
        }
    }
    out
}

/// Web-novel TXTs often start with their own table of contents: many headings in a row with
/// nothing between them. Those aren't chapters.
fn drop_contents_lists(chapters: &mut Vec<Chapter>) {
    let mut i = 0;
    while i < chapters.len() {
        let mut j = i;
        while j < chapters.len() && chapters[j].paragraphs.is_empty() && chapters[j].title.is_some() {
            j += 1;
        }
        if j - i >= 3 {
            chapters.drain(i..j);
        } else {
            i = j.max(i + 1);
        }
    }
}

fn split_long(ch: Chapter) -> Vec<Chapter> {
    let total: usize = ch.paragraphs.iter().map(|p| p.chars().count()).sum();
    if total <= MAX_SECTION_CHARS {
        return vec![ch];
    }
    let mut parts = vec![Chapter { title: ch.title.clone(), ..Default::default() }];
    let mut size = 0;
    for p in ch.paragraphs {
        let n = p.chars().count();
        if size + n > PART_CHARS && size > 0 {
            parts.push(Chapter { title: ch.title.clone(), continued: true, ..Default::default() });
            size = 0;
        }
        size += n;
        parts.last_mut().unwrap().paragraphs.push(p);
    }
    parts
}

/// The body for one chapter: `<h2 class="yy-title">` and one `<p>` per paragraph.
pub fn chapter_body(ch: &Chapter) -> Element {
    let mut body = Element::new("body");
    if let Some(t) = ch.title.as_ref().filter(|_| !ch.continued) {
        body.children.push(Node::Element(Element::new("h2").with_attr("class", "yy-title").with_text(t.clone())));
    }
    for p in &ch.paragraphs {
        let mut el = Element::new("p");
        if p == SCENE_BREAK {
            el.set_attr("class", "yy-break");
        }
        body.children.push(Node::Element(el.with_text(p.clone())));
    }
    body
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_gbk_and_utf8() {
        let gbk = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../../fixtures/books/beiying-gbk.txt")).unwrap();
        let utf8 = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../fixtures/books/beiying.txt")).unwrap();
        let text = decode(&gbk);
        assert!(text.starts_with("背影"));
        assert!(text.contains("我与父亲不相见已二年馀了"));
        let a = structure(&text);
        let b = structure(&utf8);
        assert_eq!(a.title.as_deref(), Some("背影"));
        assert_eq!(b.title.as_deref(), Some("背影"));
        assert_eq!(b.author.as_deref(), Some("朱自清"));
        assert_eq!(a.chapters, b.chapters);
        assert_eq!(b.chapters.len(), 1);
        assert_eq!(b.chapters[0].title.as_deref(), Some("背影"));
        assert_eq!(b.chapters[0].paragraphs.len(), 6);
        assert_eq!(a.language, "zh");
    }

    #[test]
    fn decodes_utf16_with_bom() {
        let mut bytes = vec![0xFF, 0xFE];
        for u in "第一章 开始\n正文。".encode_utf16() {
            bytes.extend_from_slice(&u.to_le_bytes());
        }
        assert_eq!(decode(&bytes), "第一章 开始\n正文。");
    }

    #[test]
    fn headings() {
        assert!(is_heading("第一回\u{3000}甄士隱夢幻識通靈\u{3000}賈雨村風塵怀閨秀"));
        assert!(is_heading("第十四回　　林如海捐館揚州城　賈寶玉路謁北靜王"));
        assert!(is_heading("第 3 章 风起"));
        assert!(is_heading("楔子"));
        assert!(is_heading("CHAPTER XII."));
        assert!(is_heading("Chapter 1"));
        assert!(is_heading("Chapter 3: The Party"));
        assert!(is_heading("BOOK TWENTY-ONE"));
        assert!(is_heading("Chapter XII.—The Return"));
        assert!(is_heading("Prologue"));
        assert!(!is_heading("第三章说的是一件旧事。"));
        assert!(!is_heading("Chapters are long, he said."));
        assert!(!is_heading("Chapter one of my life began in a small town."));
        assert!(!is_heading("Part of the problem was the weather."));
        assert!(!is_heading("Book of the Dead"));
    }

    #[test]
    fn hard_wrapped_chinese_with_chapters() {
        let line = "　　".to_string() + &"字".repeat(30);
        let cont = "字".repeat(33);
        let mut text = String::from("第一回　甄士隱夢幻識通靈\n————————————\n");
        for _ in 0..12 {
            text += &format!("{line}\n{cont}\n{cont}\n短的一行．\n");
        }
        text += "第二回　賈夫人仙逝揚州城\n";
        for _ in 0..12 {
            text += &format!("{line}\n{cont}\n短的．\n");
        }
        let book = structure(&text);
        assert_eq!(book.chapters.len(), 2);
        assert_eq!(book.chapters[0].title.as_deref(), Some("第一回 甄士隱夢幻識通靈"));
        assert_eq!(book.chapters[0].paragraphs.len(), 12);
        assert_eq!(book.chapters[0].paragraphs[0].chars().count(), 30 + 33 + 33 + 5);
        assert_eq!(book.chapters[1].paragraphs.len(), 12);
    }

    #[test]
    fn one_paragraph_per_line() {
        let mut text = String::from("第一章 风起\n");
        for i in 0..40 {
            text += &format!("　　{}。\n", "字".repeat(20 + (i * 7) % 60));
        }
        let book = structure(&text);
        assert_eq!(book.chapters.len(), 1);
        assert_eq!(book.chapters[0].paragraphs.len(), 40);
    }

    #[test]
    fn english_blank_line_paragraphs() {
        let mut text = String::new();
        for i in 0..10 {
            text += &format!("CHAPTER {}\n\n", i + 1);
            for _ in 0..3 {
                text += "It is a truth universally acknowledged, that a single man in\npossession of a good fortune, must be in want of a wife.\n\n";
            }
        }
        let book = structure(&text);
        assert_eq!(book.language, "en");
        assert_eq!(book.chapters.len(), 10);
        assert_eq!(book.chapters[0].paragraphs.len(), 3);
        assert!(book.chapters[0].paragraphs[0].contains("single man in possession"));
    }

    #[test]
    fn gutenberg_header_and_chapter_names() {
        let text = "The Project Gutenberg eBook of Alice's Adventures in Wonderland\n\n\
            Title: Alice's Adventures in Wonderland\n\nAuthor: Lewis Carroll\n\n\
            *** START OF THE PROJECT GUTENBERG EBOOK ALICE'S ADVENTURES IN WONDERLAND ***\n\n\
            CHAPTER I.\n\nDown the Rabbit-Hole\n\n\
            Alice was beginning to get very tired of sitting by her sister on the\nbank.\n\n\
            CHAPTER II.\nThe Pool of Tears\n\n“Curiouser and curiouser!” cried Alice.\n\n\
            *** END OF THE PROJECT GUTENBERG EBOOK ALICE'S ADVENTURES IN WONDERLAND ***\n\nLicence text.\n";
        let book = structure(text);
        assert_eq!(book.title.as_deref(), Some("Alice's Adventures in Wonderland"));
        assert_eq!(book.author.as_deref(), Some("Lewis Carroll"));
        let titles: Vec<_> = book.chapters.iter().map(|c| c.title.as_deref()).collect();
        assert_eq!(
            titles,
            vec![None, Some("CHAPTER I. Down the Rabbit-Hole"), Some("CHAPTER II. The Pool of Tears"), None]
        );
        assert!(book.chapters[0].paragraphs.last().unwrap().starts_with("*** START"));
        assert!(book.chapters[3].paragraphs[0].starts_with("*** END"));
    }

    #[test]
    fn labelled_front_matter() {
        let text = "书名：《三体》\n作者：刘慈欣\n\n第一章 科学边界\n正文。\n";
        let book = structure(text);
        assert_eq!(book.title.as_deref(), Some("三体"));
        assert_eq!(book.author.as_deref(), Some("刘慈欣"));
        assert_eq!(book.chapters.len(), 1);
        assert_eq!(book.chapters[0].title.as_deref(), Some("第一章 科学边界"));
        // A bare heading's name on the next line joins it, but the first sentence doesn't.
        let book = structure("红楼梦\n第一回\n\n甄士隐梦幻识通灵\n\n第二回\n\n他来了。\n");
        assert_eq!(book.author, None);
        let titles: Vec<_> = book.chapters.iter().map(|c| c.title.clone().unwrap()).collect();
        assert_eq!(titles, vec!["第一回 甄士隐梦幻识通灵", "第二回"]);
    }

    #[test]
    fn classical_novel_headings() {
        let wrapped = |s: &str| format!("{s}\n");
        let mut text = String::new();
        // A bare number, separator lines, then the couplet on its own line.
        text += "第三回\n\n\n————————————————\n\n———-\n\n　　　　　　　　 賈雨村夤緣复舊職　林黛玉拋父進京都\n\n\n";
        text += &wrapped("　　卻說雨村忙回頭看時，不是別人，乃是當日同僚一案參革的號張如圭者．");
        // The couplet followed directly by text that isn't indented.
        text += "第八回\n————\n比通靈金鶯微露意　探寶釵黛玉半含酸\n話說鳳姐和寶玉回家．\n";
        // The first words of the chapter ran on into the heading line.
        text += "第三十一回　 撕扇子作千金一笑　因麒麟伏白首雙星　話\n說端陽佳節．\n";
        // The same heading twice around a separator.
        text += "第四十五回　 金蘭契互剖金蘭語　風雨夕悶制風雨詞\n————————\n\n\n第四十五回　 金蘭契互剖金蘭語　風雨夕悶制風雨詞\n\n　　話說鳳姐兒正撫恤平兒．\n";
        let chapters = chapters(&text);
        let titles: Vec<_> = chapters.iter().map(|c| c.title.clone().unwrap()).collect();
        assert_eq!(
            titles,
            vec![
                "第三回 賈雨村夤緣复舊職 林黛玉拋父進京都",
                "第八回 比通靈金鶯微露意 探寶釵黛玉半含酸",
                "第三十一回 撕扇子作千金一笑 因麒麟伏白首雙星",
                "第四十五回 金蘭契互剖金蘭語 風雨夕悶制風雨詞",
            ]
        );
        assert_eq!(chapters[1].paragraphs, vec!["話說鳳姐和寶玉回家．"]);
        assert_eq!(chapters[2].paragraphs, vec!["話說端陽佳節．"]);
        assert_eq!(chapters[3].paragraphs.len(), 1);
    }

    #[test]
    fn contents_list_is_dropped() {
        let text = "我的书\n第一章 开始\n第二章 经过\n第三章 结束\n\n第一章 开始\n正文一。\n第二章 经过\n正文二。\n第三章 结束\n正文三。\n";
        let book = structure(text);
        assert_eq!(book.title.as_deref(), Some("我的书"));
        let titles: Vec<_> = book.chapters.iter().map(|c| c.title.clone().unwrap()).collect();
        assert_eq!(titles, vec!["第一章 开始", "第二章 经过", "第三章 结束"]);
    }

    #[test]
    fn long_chapters_are_split() {
        let para = "长".repeat(1000);
        let text = format!("第一章 很长\n{}", (0..100).map(|_| format!("{para}\n")).collect::<String>());
        let book = structure(&text);
        assert!(book.chapters.len() >= 3);
        assert_eq!(book.chapters[0].title.as_deref(), Some("第一章 很长"));
        assert!(!book.chapters[0].continued);
        assert!(book.chapters[1].continued);
        assert_eq!(book.chapters[1].title.as_deref(), Some("第一章 很长"));
        assert!(!chapter_body(&book.chapters[1]).find(&|e| e.is("h2")).is_some());
    }

    #[test]
    fn web_novel_front_matter_skips_ads_and_parses_inline_title_author() {
        // Case 1: download-site promo line before "《书名》作者：…"
        let text = concat!(
            "推荐一个小说下载必备网址：www.688txt.com\n",
            "每天更新，喜欢的去看看。\n",
            "《暴风城打工实录》作者：又一个鱼雷\n",
            "作品相关\n\n",
            "第一卷\n",
            "第001章 联盟远征军\n",
            "　　正文内容。\n",
        );
        let book = structure(text);
        assert_eq!(book.title.as_deref(), Some("暴风城打工实录"));
        assert_eq!(book.author.as_deref(), Some("又一个鱼雷"));

        // Case 2: bracketed "『书名/作者:…』"
        let text2 = concat!(
            "『神农道君/作者:神威校尉』\n",
            "『状态:更新到:第687章 山猫流浪记（八）』\n",
            "『内容简介:\n",
            "【国风游戏】【全新设定】\n\n",
            "第1章 山村少年\n",
            "　　正文。\n",
        );
        let book2 = structure(text2);
        assert_eq!(book2.title.as_deref(), Some("神农道君"));
        assert_eq!(book2.author.as_deref(), Some("神威校尉"));

        // Case 3: promo-only header with no title inside -> returns None so filename fallback wins
        let text3 = concat!(
            "更多精彩小说请访问 www.example.com\n",
            "本书由网友整理，仅供试读。\n\n",
            "第1章 开始\n",
            "　　正文。\n",
        );
        let book3 = structure(text3);
        assert_eq!(book3.title, None);
    }

    #[test]
    fn web_novel_headings_with_punctuation_prefixes_and_compact_titles() {
        assert!(is_heading("第251章：谁说我不行？！（求月票！）"));
        assert!(is_heading("第100章 什么？竟然是他！"));
        assert!(is_heading("第1章山村少年"));
        assert!(is_heading("第250章（上）"));
        assert!(is_heading("正文 第1章 联盟远征军"));
        assert!(is_heading("正文卷 第001章 联盟远征军"));
        assert!(is_heading("第一卷 第2章 出发"));
        assert!(is_heading("第一卷 农家子弟 第2章 出发"));
        assert!(is_heading("【第3章 大战】"));
        assert!(is_heading("☆、第4章 尾声"));
        assert!(is_heading("=== 第5章 结局 ==="));
        assert!(is_heading("番外1 归途"));
        assert!(is_heading("大结局"));
        // Prose sentences must still be rejected.
        assert!(!is_heading("第三章说的是一件旧事。"));
        assert!(!is_heading("第三章里写着他的名字"));
        assert!(!is_heading("“第一章？”他疑惑地问道。"));
    }

    #[test]
    fn bare_numeric_chapters_detected_without_breaking_prose_lists() {
        let para = "　　这是一段很长的小说正文，用来模拟真实的章节内容，确保每章字数足够多。".repeat(25);
        let mut novel = String::from("『神农道君/作者:神威校尉』\n\n");
        for i in 1..=10 {
            novel.push_str(&format!("{i:03} 山猫流浪记（{i}）\n{para}\n\n"));
        }
        let book = structure(&novel);
        assert_eq!(book.title.as_deref(), Some("神农道君"));
        assert_eq!(book.chapters.len(), 10, "expected 10 numeric chapters, got {:?}", book.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());

        // Short numbered list in a chapter should NOT be split into chapters.
        let mut essay = String::from("第1章 随笔\n");
        for i in 1..=6 {
            essay.push_str(&format!("{i}. 第{i}点想法\n"));
        }
        essay.push_str(&para);
        let book2 = structure(&essay);
        assert_eq!(book2.chapters.len(), 1);
    }

    #[test]
    fn utf8_with_isolated_corrupt_byte_is_not_misdecoded_as_gbk() {
        let body = "第一章 风起\n　　夜色深沉，窗外细雨绵绵，灯光在潮湿的石板路上映出微弱的光晕。\n\n".repeat(40);
        let mut bytes = body.into_bytes();
        // Inject two isolated invalid UTF-8 bytes in the middle.
        bytes.splice(200..200, [0x80, 0xFF]);
        let decoded = decode_as(&bytes, None);
        assert_eq!(decoded.encoding, encoding_rs::UTF_8);
        assert!(decoded.text.contains("第一章 风起"));
        assert!(decoded.text.contains("夜色深沉，窗外细雨绵绵"));
        assert_eq!(decoded.errors, 2);
    }

    #[test]
    fn bomless_utf16_is_detected() {
        let text = "Chapter 1 Start\nIt was a bright cold day in April, and the clocks were striking thirteen.\n";
        let mut le = Vec::new();
        for u in text.encode_utf16() {
            le.extend_from_slice(&u.to_le_bytes());
        }
        let dec = decode_as(&le, None);
        assert_eq!(dec.encoding, encoding_rs::UTF_16LE);
        assert_eq!(dec.errors, 0);
        assert!(dec.text.starts_with("Chapter 1 Start"));
    }

    #[test]
    fn chinese_numeral_and_bare_numeric_novels_split_cleanly() {
        let para = "　　长街尽头的路灯亮了一整夜，风掠过屋檐发出轻微的响声，行人早已散去，只剩下远处隐约传来的钟声。".repeat(20);
        // Chinese numerals: 一、/（一）
        let mut cn = String::from("测试集\n\n");
        for label in ["一、初遇", "二、同行", "三、别离", "四、重逢"] {
            cn.push_str(&format!("{label}\n{para}\n\n"));
        }
        let book = structure(&cn);
        assert_eq!(book.chapters.len(), 4, "{:?}", book.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());
        assert_eq!(book.chapters[0].title.as_deref(), Some("一、初遇"));
        assert_eq!(book.chapters[3].title.as_deref(), Some("四、重逢"));

        // Standalone bare numbers with titles on the next line ("01\n\n星光之下")
        let mut bare = String::new();
        for (n, name) in [(1, "启程"), (2, "迷雾"), (3, "破晓"), (4, "归途")] {
            bare.push_str(&format!("{n:02}\n\n{name}\n\n{para}\n\n"));
        }
        let book2 = structure(&bare);
        assert_eq!(book2.chapters.len(), 4, "{:?}", book2.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());
        assert_eq!(book2.chapters[0].title.as_deref(), Some("01 启程"));
        assert_eq!(book2.chapters[3].title.as_deref(), Some("04 归途"));
    }

    #[test]
    fn local_stretch_recovery_splits_format_switched_chapters() {
        // First 6 chapters use 第X章 (~3,000 chars each); then extras switch to （一）..（六）
        // creating an ~18,000-char unsplit stretch that local recovery splits automatically.
        let para = "　　山谷里起了一阵薄雾，溪水顺着青石板缓缓流过，远处传来了清脆的鸟鸣声。".repeat(85);
        let mut novel = String::new();
        for i in 1..=6 {
            novel.push_str(&format!("第{i}章 正篇\n{para}\n\n"));
        }
        for label in ["（一）雪夜", "（二）初晴", "（三）旧信", "（四）远行", "（五）重逢", "（六）终曲"] {
            novel.push_str(&format!("{label}\n{para}\n\n"));
        }
        let book = structure(&novel);
        assert_eq!(book.chapters.len(), 12, "{:?}", book.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());
        assert_eq!(book.chapters[6].title.as_deref(), Some("（一）雪夜"));
        assert_eq!(book.chapters[11].title.as_deref(), Some("（六）终曲"));
    }

    #[test]
    fn unheaded_long_txt_auto_sections_at_scene_breaks() {
        let block = "　　这是一段没有任何章节标题的纯文本正文内容，用于验证无标题长文本会自动按场景分隔或段落切节。".repeat(160);
        let text = format!("{block}\n* * *\n{block}\n* * *\n{block}\n* * *\n{block}\n");
        let book = structure(&text);
        assert_eq!(book.chapters.len(), 4, "{:?}", book.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());
        assert_eq!(book.chapters[0].title.as_deref(), Some("第 1 节"));
        assert_eq!(book.chapters[3].title.as_deref(), Some("第 4 节"));
        assert!(book.chapters.iter().all(|c| !c.continued));
    }

    #[test]
    fn two_stray_numbered_lines_in_long_chapter_do_not_false_split() {
        let normal = "　　山谷里起了一阵薄雾，溪水顺着青石板缓缓流过，远处传来了清脆的鸟鸣声。".repeat(80);
        let long_part = "　　长夜漫漫，城墙上的火把在风中摇曳，守夜人低声交谈着远方的消息。".repeat(320);
        let mut novel = String::new();
        for i in 1..=5 {
            novel.push_str(&format!("第{i}章 正篇\n{normal}\n\n"));
        }
        novel.push_str(&format!(
            "第6章 漫长一夜\n{long_part}\n1. 首先确认四周动静\n{long_part}\n2. 其次留意门外脚步\n{long_part}\n"
        ));
        let book = structure(&novel);
        assert_eq!(book.chapters.len(), 6, "{:?}", book.chapters.iter().map(|c| &c.title).collect::<Vec<_>>());
        assert_eq!(book.chapters[5].title.as_deref(), Some("第6章 漫长一夜"));
    }

    #[test]
    fn rule_presets_all_compile() {
        let presets = rule_presets();
        assert!(presets.len() >= 5);
        assert!(presets[0].1.is_none());
        for (_, pat) in &presets {
            assert!(Headings::rule(pat.as_deref()).is_ok(), "invalid preset: {pat:?}");
        }
    }

    #[test]
    fn leading_zero_width_chars_do_not_leak_literal_ideographic_spaces() {
        let novel = "第一章 开始\n\u{200B}　　他推开门走了进去。\n\u{FEFF}\u{200C}　　屋子里一片安静。\n\u{3164}　　桌上放着一封信。\n";
        let book = structure(novel);
        assert_eq!(book.chapters.len(), 1);
        assert_eq!(
            book.chapters[0].paragraphs,
            vec!["他推开门走了进去。", "屋子里一片安静。", "桌上放着一封信。"]
        );
    }

    #[test]
    fn strip_book_marks_only_removes_enclosing_pairs() {
        assert_eq!(strip_book_marks("《作品名》"), "作品名");
        assert_eq!(strip_book_marks("《《作品名》》"), "作品名");
        assert_eq!(strip_book_marks("《评《红楼梦》》"), "评《红楼梦》");
        assert_eq!(strip_book_marks("作者《作品名》"), "作者《作品名》");
        assert_eq!(strip_book_marks("《作品名》作者"), "《作品名》作者");
        assert_eq!(strip_book_marks("《上卷》《下卷》"), "《上卷》《下卷》");
        assert_eq!(strip_book_marks("《三体》与《球状闪电》"), "《三体》与《球状闪电》");
        assert_eq!(strip_book_marks("《》"), "《》");

        // First-line title in TXT front matter preserves inner/partial book marks.
        let book = structure("作者《作品名》\n\n第一章 开始\n正文。\n");
        assert_eq!(book.title.as_deref(), Some("作者《作品名》"));

        let book2 = structure("《作品名》\n\n第一章 开始\n正文。\n");
        assert_eq!(book2.title.as_deref(), Some("作品名"));

        let book3 = structure("书名：《上卷》《下卷》\n\n第一章 开始\n正文。\n");
        assert_eq!(book3.title.as_deref(), Some("《上卷》《下卷》"));
    }

    #[test]
    fn prefixed_author_label_is_not_misread_as_title() {
        assert_eq!(parse_title_author("本书作者：春溪笛"), None);
        assert_eq!(parse_title_author("【本书作者：春溪笛】"), None);
        assert_eq!(parse_title_author("本文作者: 春溪笛"), None);
        assert_eq!(parse_title_author("原著作者：春溪笛"), None);
        assert_eq!(
            parse_title_author("《重案现场[九零刑侦]》作者：春溪笛"),
            Some(("重案现场[九零刑侦]".into(), Some("春溪笛".into())))
        );

        let book = structure("本书作者：春溪笛\n\n第1章 案发现场\n　　正文。\n");
        assert_eq!(book.title, None);
        assert_eq!(book.author.as_deref(), Some("春溪笛"));
        assert_eq!(book.chapters.len(), 1);
        assert_eq!(book.chapters[0].title.as_deref(), Some("第1章 案发现场"));

        // Chapter body lines mentioning `作者：` must never overwrite front-matter metadata.
        let body_author = structure("第1章 开篇\n　　《某书》作者：路人甲\n　　正文。\n");
        assert_eq!(body_author.title, None);
        assert_eq!(body_author.author, None);
    }
}
