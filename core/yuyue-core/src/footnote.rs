//! 脚注: the text a note marker points to, for the card the reader opens in place
//! instead of turning to the notes at the back.

use std::sync::LazyLock;

use regex::Regex;

use crate::api::YuyueCore;
use crate::book;
use crate::dom::{self, Element};
use crate::error::Result;

#[derive(Clone, Debug, PartialEq, uniffi::Record)]
pub struct Footnote {
    pub text: String,
    /// Which of the notes this chapter points to the same place it is, from 1; with `count`,
    /// "注释 1 / 8".
    pub index: Option<u32>,
    pub count: u32,
    /// Where the notes are, for 到注释页.
    pub section: u32,
    /// The title of that section.
    pub title: Option<String>,
}

/// Longest note shown in the card; the rest is on the notes page.
const MAX_CHARS: usize = 1_200;

/// "[1]", "〔一〕", "1.", "①", "注1：", "*" before a note's words (not the "1921" of "1921年"
/// or the "注" of "注意"), and the "↩" back links after them.
static LEADING_MARK: LazyLock<Regex> = LazyLock::new(|| {
    const NUM: &str = r"(?:[0-9０-９]{1,4}|[零〇○◯一二三四五六七八九十百千廿卅]{1,5})";
    let body = format!(r"(?:[注註]\s*(?:{NUM})?|{NUM})");
    let pattern = format!(
        r"^\s*(?:\[\s*{body}\s*\][:：]?|【\s*{body}\s*】[:：]?|〔\s*{body}\s*〕[:：]?|〖\s*{body}\s*〗[:：]?|［\s*{body}\s*］[:：]?|〘\s*{body}\s*〙[:：]?|\(\s*{body}\s*\)[:：]?|（\s*{body}\s*）[:：]?|[0-9０-９]{{1,3}}(?:\s*[\.．、:：)）]|\s)|[①-⑳㉑-㉟㊱-㊿❶-❿➀-➉⑴-⒇㈠-㈩㊀-㊉†‡※]+|[注註]\s*(?:{NUM})?\s*[:：]|[注註]\s*{NUM}\s|\*+)\s*"
    );
    Regex::new(&pattern).unwrap()
});
static TRAILING_MARK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\s*(?:↩\u{FE0E}?|↑|返回|Back)\s*$").unwrap());

const BLOCKS: &[&str] = &["p", "li", "aside", "div", "dd", "dt", "td", "blockquote", "section", "ol", "body"];

#[uniffi::export]
impl YuyueCore {
    /// The note a marker in `from_section` points to (`target` as the reader reports it,
    /// "12#note1"); none when there is no such place or nothing in it to show.
    pub fn footnote(&self, book_id: String, from_section: u32, target: String) -> Result<Option<Footnote>> {
        let dir = self.book_dir(&book_id)?;
        let m = self.manifest(&book_id)?;
        let Some((section, anchor)) = target.split_once('#') else { return Ok(None) };
        let Ok(section) = section.parse::<u32>() else { return Ok(None) };
        if section as usize >= m.sections.len() || anchor.is_empty() {
            return Ok(None);
        }
        let page = dom::parse_html(&book::section_html(&dir, section)?);
        let Some(text) = note_text(&page, anchor) else { return Ok(None) };
        let text = self.rules_for(&book_id, false)?.apply(&text);

        // The markers in the chapter read, pointing into the same notes page.
        let mut targets: Vec<String> = Vec::new();
        if let Ok(html) = book::section_html(&dir, from_section) {
            let from = dom::parse_html(&html);
            let mut refs = Vec::new();
            from.find_all(&|e| e.is("a") && e.has_class("yy-noteref"), &mut refs);
            let prefix = format!("{section}#");
            for t in refs.iter().filter_map(|e| e.attr("data-yy-target")) {
                if t.starts_with(&prefix) && !targets.iter().any(|x| x == t) {
                    targets.push(t.to_string());
                }
            }
        }
        let index = targets.iter().position(|t| *t == target).map(|i| i as u32 + 1);
        Ok(Some(Footnote {
            text,
            index,
            count: targets.len() as u32,
            section,
            title: m.sections[section as usize].title.clone(),
        }))
    }
}

/// The words of the note with this id: the element itself when it is a block, else the block
/// it is in ("<p><a id="n1">[1]</a> …</p>").
fn note_text(page: &Element, id: &str) -> Option<String> {
    let path = page.find_path(&|e| e.attr("id") == Some(id))?;
    let block = (1..=path.len())
        .rev()
        .filter_map(|n| page.get(&path[..n]))
        .find(|e| BLOCKS.iter().any(|b| e.is(b)))?;
    // A heading or a whole chapter isn't a note.
    if block.is("body") || block.is("section") && block.text_content().chars().count() > MAX_CHARS * 2 {
        return None;
    }
    let raw = block.text_content();
    let collapsed = raw.split_whitespace().collect::<Vec<_>>().join(" ");
    let text = TRAILING_MARK.replace(&collapsed, "");
    let text = LEADING_MARK.replace(&text, "").trim().to_string();
    if text.is_empty() {
        return None;
    }
    Some(if text.chars().count() > MAX_CHARS { format!("{}…", text.chars().take(MAX_CHARS).collect::<String>()) } else { text })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_note_and_drops_its_markers() {
        let page = dom::parse_html(
            r##"<h2>注释</h2><aside class="yy-footnote" id="fn1"><p>[1] 曲尺是木匠画直角用的尺。 ↩</p></aside><p><a id="n2" href="#">2</a>. 短衣帮：穿短衣的劳动者。</p><ol><li id="e3"><p>③ 第三条。</p></li></ol>"##,
        );
        assert_eq!(note_text(&page, "fn1").as_deref(), Some("曲尺是木匠画直角用的尺。"));
        assert_eq!(note_text(&page, "n2").as_deref(), Some("短衣帮：穿短衣的劳动者。"));
        assert_eq!(note_text(&page, "e3").as_deref(), Some("第三条。"));
        assert_eq!(note_text(&page, "nothing"), None);
        let year = dom::parse_html(r#"<p id="y">1921年写成。</p>"#);
        assert_eq!(note_text(&year, "y").as_deref(), Some("1921年写成。"));
    }

    #[test]
    fn drops_hexagonal_cjk_numeral_markers_and_preserves_prose_prefixes() {
        let page = dom::parse_html(concat!(
            r##"<p class="note"><a id="m8"></a><a href="#w8">〔一〕</a>  “此开卷第一回也”以下一大段文字。</p>"##,
            r##"<p class="note"><a id="m99"></a><a href="#w99">〔一〇〕</a>  “且听下回分解”——底本无。</p>"##,
            r##"<p class="note"><a id="m100"></a><a href="#w100">〔一○〕</a>  异文校记。</p>"##,
            r##"<p class="note"><a id="m101"></a><a href="#w101">〔二四〕</a>  第二十四条校记。</p>"##,
            r##"<p class="note" id="m102">【注一】甲戌本此句异文甚多。</p>"##,
            r##"<p class="note" id="m103">注意：此句有异文。</p>"##,
            r##"<p class="note" id="m104">（甲戌本）此句异文甚多。</p>"##,
            r##"<p class="note" id="m105">〔一七六○年〕秋月定本。</p>"##,
        ));
        assert_eq!(note_text(&page, "m8").as_deref(), Some("“此开卷第一回也”以下一大段文字。"));
        assert_eq!(note_text(&page, "m99").as_deref(), Some("“且听下回分解”——底本无。"));
        assert_eq!(note_text(&page, "m100").as_deref(), Some("异文校记。"));
        assert_eq!(note_text(&page, "m101").as_deref(), Some("第二十四条校记。"));
        assert_eq!(note_text(&page, "m102").as_deref(), Some("甲戌本此句异文甚多。"));
        assert_eq!(note_text(&page, "m103").as_deref(), Some("注意：此句有异文。"));
        assert_eq!(note_text(&page, "m104").as_deref(), Some("（甲戌本）此句异文甚多。"));
        assert_eq!(note_text(&page, "m105").as_deref(), Some("〔一七六○年〕秋月定本。"));
    }

    #[test]
    fn imports_hexagonal_bracket_epub_and_counts_only_forward_refs() {
        use std::io::Write as _;
        let dir = std::env::temp_dir().join(format!("yuyue-fn-hex-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let epub_path = dir.join("hlm-sample.epub");
        {
            let file = std::fs::File::create(&epub_path).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            let chapter = concat!(
                r#"<?xml version="1.0" encoding="UTF-8"?>"#,
                r#"<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN"><body>"#,
                r#"<h1>第一回</h1>"#,
                r##"<p>立意本旨。<a id="w8"></a><a href="ch1.xhtml#m8"><sup class="calibre6">〔一〕</sup></a></p>"##,
                r##"<p>这贾雨村原系湖州<a id="w53"></a><a href="ch1.xhtml#m53"><sup class="calibre6">〔一〇〕</sup></a><a id="w54"></a><a href="ch1.xhtml#m54"><sup class="calibre6">[54]</sup></a>人氏。</p>"##,
                r##"<p class="note"><a id="m8"></a><a href="ch1.xhtml#w8">〔一〕</a>  “此开卷第一回也”以下一大段文字。</p>"##,
                r##"<p class="note"><a id="m53"></a><a href="ch1.xhtml#w53">〔一〇〕</a>  “湖州”，底本作“胡州”。</p>"##,
                r##"<p class="note"><a id="m54"></a><a href="ch1.xhtml#w54">[54]</a> 湖州——今浙江省湖州市。</p>"##,
                r#"</body></html>"#,
            );
            for (name, data) in [
                ("META-INF/container.xml", br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#.as_slice()),
                ("OEBPS/content.opf", r#"<?xml version="1.0"?><package version="3.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:identifier id="id">hlm</dc:identifier><dc:title>红楼梦</dc:title><dc:language>zh-CN</dc:language></metadata><manifest><item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>"#.as_bytes()),
                ("OEBPS/ch1.xhtml", chapter.as_bytes()),
            ] {
                zip.start_file(name, opts).unwrap();
                zip.write_all(data).unwrap();
            }
            zip.finish().unwrap();
        }

        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Test".into(), "macos".into()).unwrap();
        let summary = core.import_book(epub_path.to_string_lossy().into_owned()).unwrap();

        let fn1 = core.footnote(summary.id.clone(), 0, "0#m8".into()).unwrap().expect("〔一〕 footnote");
        assert_eq!(fn1.text, "“此开卷第一回也”以下一大段文字。");
        assert_eq!(fn1.index, Some(1));
        assert_eq!(fn1.count, 3);

        let fn2 = core.footnote(summary.id.clone(), 0, "0#m53".into()).unwrap().expect("〔一〇〕 footnote");
        assert_eq!(fn2.text, "“湖州”，底本作“胡州”。");
        assert_eq!(fn2.index, Some(2));
        assert_eq!(fn2.count, 3);

        let fn3 = core.footnote(summary.id.clone(), 0, "0#m54".into()).unwrap().expect("[54] footnote");
        assert_eq!(fn3.text, "湖州——今浙江省湖州市。");
        assert_eq!(fn3.index, Some(3));
        assert_eq!(fn3.count, 3);

        drop(core);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
