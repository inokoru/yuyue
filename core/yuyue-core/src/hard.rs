//! 难词注释: a short Chinese meaning written above the harder words of a book
//! in English. Which words are hard comes from ECDICT's exam lists (四级, 六级, 考研, 雅思,
//! GRE) and, for words no exam lists, how rarely they turn up; the list is trimmed from ECDICT
//! (MIT) by `scripts/ecdict-trim.py` into `data/hardwords.tsv`.

use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

use regex::Regex;

use crate::api::YuyueCore;
use crate::error::Result;
use crate::words::{forms, latin_words};

/// One word to write a meaning above, as it is spelt in the text ("acknowledged").
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Gloss {
    pub form: String,
    pub gloss: String,
}

struct Entry {
    level: u8,
    gloss: &'static str,
}

/// Every word and its inflected forms, to the word's level and meaning.
static LIST: LazyLock<HashMap<&'static str, Entry>> = LazyLock::new(|| {
    let mut map = HashMap::new();
    for line in include_str!("../data/hardwords.tsv").lines() {
        if line.starts_with('#') {
            continue;
        }
        let mut cols = line.split('\t');
        let (Some(word), Some(level), Some(gloss)) = (cols.next(), cols.next(), cols.next()) else { continue };
        let level = level.parse().unwrap_or(6);
        map.insert(word, Entry { level, gloss });
        for form in cols.next().unwrap_or("").split(',').filter(|f| !f.is_empty()) {
            map.entry(form).or_insert(Entry { level, gloss });
        }
    }
    map
});

/// A short capitalised word or known section/reference abbreviation before a number, as in
/// "Chap 34", "Chap I", "chap. 34", "Vol. II", "CH. 3", "Stanza 1": an abbreviation/label, not
/// the standalone word "chap" (小伙子). Taken out before the words are looked up.
static NUMBERED: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\b(?:(?i:chap|chaps|ch|sect|sec|vol|vols|fig|figs|no|nos|pt|art|pl|pp|canto|stanza|verse|psalm|appendix)\.?\s*(?:\d+|[IVXLCDM]+)|(?:[A-Z][a-z]{1,4}|[A-Z]{2,5})(?:\.\s*(?:\d+|[IVXLCDM]+)|\s+(?:\d+|[IVXLCDM]{2,})))\b").unwrap()
});

#[uniffi::export]
impl YuyueCore {
    /// The harder words in one section, each spelling once: those at `level` (2 四级, 3 六级,
    /// 4 考研, 5 雅思, 6 GRE) or harder; or, with `vocab_only`, just the 生词本's words still
    /// being learned, with the meaning they were kept with when the list has none.
    pub fn glosses(&self, book_id: String, section: u32, level: u8, vocab_only: bool) -> Result<Vec<Gloss>> {
        let dir = self.book_dir(&book_id)?;
        let Ok(sentences) = crate::book::sentences(&dir, section) else { return Ok(Vec::new()) };
        let mut learning: HashMap<String, String> = HashMap::new();
        if vocab_only {
            for w in self.words()?.into_iter().filter(|w| !w.known) {
                let kept = w.meaning.as_deref().map(short).unwrap_or_default();
                for f in forms(&w.word) {
                    learning.insert(f, kept.clone());
                }
            }
        }
        let mut seen = HashSet::new();
        let mut out = Vec::new();
        for text in &sentences {
            for w in latin_words(&NUMBERED.replace_all(text, " ")) {
                if !seen.insert(w.clone()) {
                    continue;
                }
                let listed = LIST.get(w.as_str());
                let gloss = if vocab_only {
                    learning.get(&w).map(|kept| listed.map(|e| e.gloss.to_string()).unwrap_or_else(|| kept.clone()))
                } else {
                    listed.filter(|e| e.level >= level).map(|e| e.gloss.to_string())
                };
                if let Some(gloss) = gloss.filter(|g| !g.is_empty()) {
                    out.push(Gloss { form: w, gloss });
                }
            }
        }
        Ok(out)
    }
}

/// "n. 财富，大笔的钱；运气" → "财富".
/// Strips IPA phonetics (`/.../`, `[...]`), headword/derivative prefixes (`·ly adv.`),
/// part-of-speech tags, and parenthetical notes so inline ruby glosses show clean meanings.
fn short(meaning: &str) -> String {
    let trimmed = meaning.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    let no_ipa = strip_delimited(trimmed, '/', '/', true);
    let no_brackets = strip_delimited(&no_ipa, '[', ']', false);
    if has_cjk(trimmed) {
        let base = if has_cjk(&no_brackets) { no_brackets.as_str() } else { no_ipa.as_str() };
        let no_cn_parens = strip_delimited(base, '（', '）', false);
        let no_parens = strip_delimited(&no_cn_parens, '(', ')', false);
        let candidate = if has_cjk(&no_parens) { no_parens.as_str() } else { base };
        for line in candidate.lines() {
            for clause in line.split(['；', ';', '，', ',', '、', '。', '/']) {
                let Some(first_cjk) = clause.char_indices().find(|&(_, c)| is_cjk(c)).map(|(i, _)| i) else {
                    continue;
                };
                let cleaned = clause[first_cjk..]
                    .trim_end_matches(|c: char| {
                        c.is_whitespace()
                            || matches!(c, '.' | '…' | '·' | ':' | '：' | '(' | '（' | '[' | '【' | '-' | '—' | '/')
                    });
                if !cleaned.is_empty() {
                    let short_gloss: String = cleaned.chars().take(6).collect();
                    let short_gloss = short_gloss.trim_end_matches(|c: char| {
                        c.is_whitespace() || matches!(c, '/' | '(' | '（' | '[' | '【' | '·')
                    });
                    if !short_gloss.is_empty() {
                        return short_gloss.to_string();
                    }
                }
            }
        }
        return String::new();
    }

    // English-only / non-CJK dictionary fallback: strip phonetics, parens, numbering,
    // derivative middot fragments ("·ly"), and part-of-speech abbreviations.
    let no_parens = strip_delimited(&no_brackets, '(', ')', false);
    let rest = LEADING_META.replace(&no_parens, "");
    let clause = rest
        .split([';', ',', '；', '，', '/', '\n'])
        .next()
        .unwrap_or("")
        .trim()
        .trim_matches(|c: char| matches!(c, '.' | '…' | '·' | '•' | ':' | '-' | '—'));
    if clause.is_empty() || !clause.chars().any(|c| c.is_alphabetic()) {
        return String::new();
    }
    // Reject leftover pure part-of-speech labels with no definition after them.
    if ONLY_POS.is_match(clause) {
        return String::new();
    }
    clause.chars().take(12).collect::<String>().trim().to_string()
}

fn is_cjk(c: char) -> bool {
    matches!(c, '\u{3400}'..='\u{4DBF}' | '\u{4E00}'..='\u{9FFF}' | '\u{F900}'..='\u{FAFF}')
}

fn has_cjk(s: &str) -> bool {
    s.chars().any(is_cjk)
}

fn strip_delimited(s: &str, open: char, close: char, only_without_cjk: bool) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(start) = rest.find(open) {
        out.push_str(&rest[..start]);
        let after_open = &rest[start + open.len_utf8()..];
        if let Some(end) = after_open.find(close) {
            let inside = &after_open[..end];
            if only_without_cjk && has_cjk(inside) {
                out.push(open);
                out.push_str(inside);
                out.push(close);
            } else {
                out.push(' ');
            }
            rest = &after_open[end + close.len_utf8()..];
        } else {
            if only_without_cjk && has_cjk(after_open) {
                out.push(open);
                out.push_str(after_open);
            }
            return out;
        }
    }
    out.push_str(rest);
    out
}

static LEADING_META: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)^\s*(?:(?:\d+[.)]?\s*)|(?:[·•∙‧][a-z]+\s*)|(?:(?:n|v|vt|vi|adj|adv|ad|a|prep|conj|pron|int|interj|art|abbr|aux|pl|num|suf|pref)\.(?:\s+|$))|(?:(?:n|v|vt|vi|adj|adv|ad|prep|conj|pron|int|interj|art|abbr|aux|pl)\s+))+",
    )
    .unwrap()
});

static ONLY_POS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:n|v|vt|vi|adj|adv|ad|a|prep|conj|pron|int|interj|art|abbr|aux|pl|num|suf|pref)\.?$").unwrap()
});

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn short_extracts_clean_meaning_without_ipa_or_pos_fragments() {
        assert_eq!(short("n. 财富，大笔的钱；运气"), "财富");
        assert_eq!(short("/dræɡ/ v. 拖，拉；拖拽"), "拖");
        assert_eq!(short("/pɪə(r)/ vi. 凝视，仔细看"), "凝视");
        assert_eq!(short("/kɪl/ vt. 杀死；扼杀"), "杀死");
        assert_eq!(short("·ly adv. 简短地，生硬地"), "简短地");
        assert_eq!(short("·ry adj. 抱歉的，难过的"), "抱歉的");
        assert_eq!(short("n. [计] 缓冲区；缓冲器"), "缓冲区");
        assert_eq!(short("v. （使）平静；镇定"), "平静");
        assert_eq!(short("沿海航行者/沿岸贸易船"), "沿海航行者");
        // Pure phonetics or truncated IPA / POS-only entries produce no garbage gloss.
        assert_eq!(short("/dræɡ/"), "");
        assert_eq!(short("/pɪə(r"), "");
        assert_eq!(short("·ly adv."), "");
        assert_eq!(short("·ry adj."), "");
        // English-only definition fallback skips POS & IPA.
        assert_eq!(short("/dræɡ/ v. pull along forcefully; haul"), "pull along f");
        assert_eq!(short("adj. quick; brisk"), "quick");
    }

    #[test]
    fn glosses_the_harder_words() {
        assert_eq!(LIST.get("ascertained").map(|e| (e.level, e.gloss)), Some((3, "确定")));
        assert_eq!(short("n. 财富，大笔的钱；运气"), "财富");
        for label in ["Chap 34", "Chap. 3", "CHAP. XXXIV", "Vol. II", "Chap XII", "Chap I", "CHAP. IV", "chap. 34", "sect. 2", "Stanza 1"] {
            assert_eq!(NUMBERED.replace_all(label, " ").trim(), "", "{label}");
        }
        assert_eq!(NUMBERED.replace_all("a nice chap, Could I come", " "), "a nice chap, Could I come");

        let dir = std::env::temp_dir().join(format!("yuyue-hard-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        let b = core
            .import_book(format!("{}/../../fixtures/books/pride-and-prejudice.epub", env!("CARGO_MANIFEST_DIR")))
            .unwrap();
        let sections = core.book(b.id.clone()).unwrap().sections.len() as u32;
        let all = |level, only| -> Vec<Gloss> {
            (0..sections).flat_map(|s| core.glosses(b.id.clone(), s, level, only).unwrap()).collect()
        };
        let six = all(3, false);
        assert!(six.iter().any(|g| g.form == "universally"), "{six:?}");
        // A higher level marks fewer words; nothing in the 生词本 yet, nothing to mark there.
        assert!(all(6, false).len() < six.len());
        assert!(all(2, false).len() > six.len());
        assert!(all(3, true).is_empty());
        assert!(all(2, false).iter().any(|g| g.form == "neighbourhood"));
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
