//! 更新日志 and 检查更新. `CHANGELOG.md` is the one place the notes are written: a section per
//! version, newest first, `## 0.2.0 · 2026-11-20`, then `### zh` and `### en`, a `- ` line each.
//! The release script makes the GitHub release's text, the Mac's appcast and `update.json` from
//! it; the apps carry it to show every version's notes offline, and read `update.json` (fetched
//! by them — the core never goes online) to know of a newer one.

use serde::{Deserialize, Serialize};

use crate::error::{CoreError, Result};

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
pub struct Release {
    pub version: String,
    /// `2026-11-20`, as written.
    pub date: String,
    pub notes_zh: Vec<String>,
    pub notes_en: Vec<String>,
}

impl Release {
    /// The notes in the reader's language, the other one's when that's missing.
    pub fn notes(&self, chinese: bool) -> &[String] {
        let (a, b) = if chinese { (&self.notes_zh, &self.notes_en) } else { (&self.notes_en, &self.notes_zh) };
        if a.is_empty() { b } else { a }
    }
}

/// Every version in a `CHANGELOG.md`, as written (newest first). Lines before the first version,
/// and notes under no language, are left out; a note may run on to indented lines.
#[uniffi::export]
pub fn parse_changelog(text: String) -> Vec<Release> {
    let mut out: Vec<Release> = Vec::new();
    let mut lang: Option<bool> = None; // Some(true) = zh
    for raw in text.lines() {
        let line = raw.trim_end();
        if let Some(head) = line.strip_prefix("## ") {
            // `0.2.0 · 2026-11-20` (or ` - `, ` — `); a version may carry its own `-beta`.
            let cut = [" · ", " - ", " — "].iter().filter_map(|s| head.find(s).map(|i| (i, s.len()))).min();
            let (v, date) = match cut {
                Some((i, n)) => (&head[..i], head[i + n..].trim()),
                None => (head, ""),
            };
            let version = v.trim().trim_start_matches('v').to_string();
            let date = date.to_string();
            out.push(Release { version, date, ..Default::default() });
            lang = None;
        } else if let Some(l) = line.strip_prefix("### ") {
            lang = match l.trim().to_lowercase().as_str() {
                "zh" | "中文" => Some(true),
                "en" | "english" => Some(false),
                _ => None,
            };
        } else if let (Some(r), Some(zh)) = (out.last_mut(), lang) {
            let notes = if zh { &mut r.notes_zh } else { &mut r.notes_en };
            if let Some(n) = line.trim_start().strip_prefix("- ").filter(|_| !line.starts_with("  ")) {
                notes.push(n.trim().to_string());
            } else if !line.trim().is_empty()
                && let Some(last) = notes.last_mut() {
                    // A note run on to the next line.
                    if !zh {
                        last.push(' ');
                    }
                    last.push_str(line.trim());
                }
        }
    }
    out
}

/// Versions compared part by part as arbitrary-precision non-negative integers (`0.10.0` after
/// `0.9.2`); a missing part is 0, and a pre-release (`1.0.0-beta`) sorts before its final release
/// (`1.0.0`). Returns −1, 0 or 1.
#[uniffi::export]
pub fn compare_versions(a: String, b: String) -> i32 {
    fn split_pre(v: &str) -> (&str, Option<&str>) {
        let trimmed = v.trim().trim_start_matches('v');
        let trimmed = trimmed.split('+').next().unwrap_or(trimmed);
        match trimmed.split_once('-') {
            Some((core, pre)) => (core, Some(pre)),
            None => (trimmed, None),
        }
    }
    fn cmp_num(a: &str, b: &str) -> std::cmp::Ordering {
        let da = a.trim_start_matches('0');
        let db = b.trim_start_matches('0');
        da.len().cmp(&db.len()).then_with(|| da.cmp(db))
    }
    fn num_parts(core: &str) -> Vec<&str> {
        core.split('.')
            .map(|p| {
                let end = p.bytes().take_while(|b| b.is_ascii_digit()).count();
                &p[..end]
            })
            .collect()
    }
    let (ca, pa) = split_pre(&a);
    let (cb, pb) = split_pre(&b);
    let (x, y) = (num_parts(ca), num_parts(cb));
    for i in 0..x.len().max(y.len()) {
        let (p, q) = (x.get(i).copied().unwrap_or("0"), y.get(i).copied().unwrap_or("0"));
        match cmp_num(p, q) {
            std::cmp::Ordering::Less => return -1,
            std::cmp::Ordering::Greater => return 1,
            std::cmp::Ordering::Equal => {}
        }
    }
    match (pa, pb) {
        (None, None) => 0,
        (Some(_), None) => -1,
        (None, Some(_)) => 1,
        (Some(xa), Some(xb)) => match xa.cmp(xb) {
            std::cmp::Ordering::Less => -1,
            std::cmp::Ordering::Greater => 1,
            std::cmp::Ordering::Equal => 0,
        },
    }
}

/// The versions in `text` newer than `current`, newest first: what an update brings, every
/// version skipped included.
#[uniffi::export]
pub fn releases_after(text: String, current: String) -> Vec<Release> {
    parse_changelog(text).into_iter().filter(|r| compare_versions(r.version.clone(), current.clone()) > 0).collect()
}

/// One ABI-specific Android APK inside `update.json`'s `apks` list.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct UpdateApk {
    /// Android ABI name, e.g. `"arm64-v8a"` or `"armeabi-v7a"`.
    pub abi: String,
    pub apk: String,
    pub size: u64,
    pub sha256: String,
}

/// `update.json`: the newest version, published with each release.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct UpdateInfo {
    pub version: String,
    /// Android's `versionCode`.
    pub code: u64,
    pub date: String,
    /// The release's page, for a download by hand (iPhone).
    pub page: String,
    /// Android: the universal APK, its size and SHA-256 (hex). Kept at the top level so
    /// older clients (<= 0.1.10) keep updating cleanly.
    pub apk: String,
    pub size: u64,
    pub sha256: String,
    /// Optional per-ABI Android APKs (`arm64-v8a`, `armeabi-v7a`). Newer Android clients
    /// pick the first entry matching `Build.SUPPORTED_ABIS` and fall back to top-level `apk`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub apks: Vec<UpdateApk>,
    /// The whole `CHANGELOG.md` of that release: the notes of the versions in between.
    pub changelog: String,
    pub notes: Notes,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize, uniffi::Record)]
#[serde(default)]
pub struct Notes {
    pub zh: Vec<String>,
    pub en: Vec<String>,
}

#[uniffi::export]
pub fn parse_update(json: String) -> Result<UpdateInfo> {
    let u: UpdateInfo = serde_json::from_str(&json).map_err(|_| CoreError::Invalid {
        detail: crate::i18n::tr("未能解析更新信息，请稍后重试", "Couldn't parse update info. Try again later."),
    })?;
    if u.version.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("更新信息缺少版本号，请稍后重试", "Update info is missing a version number. Try again later."),
        });
    }
    Ok(u)
}

/// Section category inside a structured single-language changelog (`changelog/{zh-Hans,zh-Hant,en}.md`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
pub enum ChangelogSectionKind {
    Breaking,
    Features,
    Improvements,
    Fixes,
    Upgrading,
    Other,
}

/// One bullet item inside a structured changelog section: `**Label** (Platform): Body`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct ChangelogItem {
    pub label: String,
    pub platform: Option<String>,
    pub body: String,
}

/// A grouped section (e.g. `新功能` / `体验优化` / `修复`) within one release.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct ChangelogSection {
    pub kind: ChangelogSectionKind,
    pub title: String,
    pub items: Vec<ChangelogItem>,
}

/// One release parsed from a structured single-language changelog file (`changelog/<lang>.md`).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Record)]
pub struct StructuredRelease {
    pub version: String,
    pub date: String,
    pub lead: String,
    pub sections: Vec<ChangelogSection>,
}

fn classify_section(title: &str) -> ChangelogSectionKind {
    match title.trim() {
        "破坏性变更" | "破壞性變更" | "Breaking Changes" => ChangelogSectionKind::Breaking,
        "新功能" | "What's New" | "Features" => ChangelogSectionKind::Features,
        "体验优化" | "體驗優化" | "體驗最佳化" | "Improvements" => ChangelogSectionKind::Improvements,
        "修复" | "修復" | "Fixes" => ChangelogSectionKind::Fixes,
        "升级提示" | "升級提示" | "Upgrading" => ChangelogSectionKind::Upgrading,
        _ => ChangelogSectionKind::Other,
    }
}

fn strip_inline_md(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        // Markdown link: [label](url) -> label
        if bytes[i] == b'['
            && let Some(close_br) = input[i + 1..].find(']')
        {
            let label_end = i + 1 + close_br;
            if bytes.get(label_end + 1) == Some(&b'(')
                && let Some(close_paren) = input[label_end + 2..].find(')')
            {
                out.push_str(&input[i + 1..label_end]);
                i = label_end + 2 + close_paren + 1;
                continue;
            }
        }
        // Bold: **text** -> text
        if bytes.get(i..i + 2) == Some(b"**")
            && let Some(close_bold) = input[i + 2..].find("**")
        {
            out.push_str(&input[i + 2..i + 2 + close_bold]);
            i = i + 2 + close_bold + 2;
            continue;
        }
        // Inline code: `text` -> text
        if bytes[i] == b'`'
            && let Some(close_tick) = input[i + 1..].find('`')
        {
            out.push_str(&input[i + 1..i + 1 + close_tick]);
            i = i + 1 + close_tick + 1;
            continue;
        }
        if let Some(ch) = input[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out.trim().to_string()
}

fn parse_structured_heading(head: &str) -> Option<(String, String)> {
    let trimmed = head.trim();
    let (ver_part, date_part) = if let Some(rest) = trimmed.strip_prefix('[') {
        let close_br = rest.find(']')?;
        let ver = rest[..close_br].trim();
        let after_br = &rest[close_br + 1..];
        let after_link = if let Some(link_rest) = after_br.strip_prefix('(') {
            let close_paren = link_rest.find(')')?;
            &link_rest[close_paren + 1..]
        } else {
            after_br
        };
        let cut = [" - ", " · ", " — "]
            .iter()
            .filter_map(|sep| after_link.find(sep).map(|idx| (idx, sep.len())))
            .min();
        let date = match cut {
            Some((idx, len)) => after_link[idx + len..].trim(),
            None => "",
        };
        (ver, date)
    } else {
        let cut = [" - ", " · ", " — "]
            .iter()
            .filter_map(|sep| trimmed.find(sep).map(|idx| (idx, sep.len())))
            .min();
        match cut {
            Some((idx, len)) => (&trimmed[..idx], trimmed[idx + len..].trim()),
            None => (trimmed, ""),
        }
    };
    let version = ver_part.trim().trim_start_matches('v').to_string();
    if version.is_empty() {
        return None;
    }
    Some((version, date_part.to_string()))
}

fn parse_structured_item(raw: &str) -> ChangelogItem {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("**")
        && let Some(end_bold) = rest.find("**")
    {
        let label = rest[..end_bold].trim().to_string();
        let after = &rest[end_bold + 2..];
        // Optional platform badge: `（iOS / Android）` or ` (iOS / Android)`
        let (platform, after_plat) = if let Some(p_rest) = after.strip_prefix('（') {
            if let Some(p_end) = p_rest.find('）') {
                (Some(p_rest[..p_end].trim().to_string()), &p_rest[p_end + '）'.len_utf8()..])
            } else {
                (None, after)
            }
        } else if let Some(p_rest) = after.strip_prefix(" (") {
            if let Some(p_end) = p_rest.find(')') {
                (Some(p_rest[..p_end].trim().to_string()), &p_rest[p_end + 1..])
            } else {
                (None, after)
            }
        } else {
            (None, after)
        };
        let body_raw = after_plat
            .strip_prefix('：')
            .or_else(|| after_plat.strip_prefix(':'))
            .map(str::trim);
        if let Some(body) = body_raw {
            return ChangelogItem { label, platform, body: strip_inline_md(body) };
        }
    }
    ChangelogItem { label: String::new(), platform: None, body: strip_inline_md(trimmed) }
}

/// Parses a structured single-language changelog (`changelog/{zh-Hans,zh-Hant,en}.md`), newest first.
#[uniffi::export]
pub fn parse_structured_changelog(text: String) -> Vec<StructuredRelease> {
    let mut out: Vec<StructuredRelease> = Vec::new();
    let mut raw_items: Vec<Vec<Vec<String>>> = Vec::new();
    let mut in_sections = false;

    for raw in text.lines() {
        let line = raw.trim_end();
        if line.starts_with("# ") {
            continue;
        }
        if let Some(head) = line.strip_prefix("## ") {
            if let Some((version, date)) = parse_structured_heading(head) {
                out.push(StructuredRelease { version, date, ..Default::default() });
                raw_items.push(Vec::new());
                in_sections = false;
            }
            continue;
        }
        let Some(rel) = out.last_mut() else { continue };
        let Some(rel_raw) = raw_items.last_mut() else { continue };

        if let Some(sec_head) = line.strip_prefix("### ") {
            let title = sec_head.trim().to_string();
            let kind = classify_section(&title);
            rel.sections.push(ChangelogSection { kind, title, items: Vec::new() });
            rel_raw.push(Vec::new());
            in_sections = true;
            continue;
        }

        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }

        if !in_sections {
            if !rel.lead.is_empty() {
                rel.lead.push(' ');
            }
            rel.lead.push_str(&strip_inline_md(trimmed));
        } else if let Some(sec_items) = rel_raw.last_mut() {
            if let Some(bullet) = line.trim_start().strip_prefix("- ").filter(|_| !line.starts_with("  ")) {
                sec_items.push(bullet.trim().to_string());
            } else if let Some(last) = sec_items.last_mut() {
                if !last.ends_with(' ') && trimmed.is_ascii() {
                    last.push(' ');
                }
                last.push_str(trimmed);
            }
        }
    }

    for (rel, rel_raw) in out.iter_mut().zip(raw_items.into_iter()) {
        for (sec, items) in rel.sections.iter_mut().zip(rel_raw.into_iter()) {
            sec.items = items.into_iter().map(|raw| parse_structured_item(&raw)).collect();
        }
    }
    out
}

/// The newest version's notes as a `Release`, for a list that also holds the changelog's.
#[uniffi::export]
pub fn update_release(u: UpdateInfo) -> Release {
    Release { version: u.version, date: u.date, notes_zh: u.notes.zh, notes_en: u.notes.en }
}

/// A version's notes as a list in HTML, for the Mac's update window (the appcast).
pub fn release_html(r: &Release, chinese: bool) -> String {
    let items: String = r.notes(chinese).iter().map(|n| format!("<li>{}</li>", crate::dom::escape(n))).collect();
    format!("<ul>{items}</ul>")
}

/// A version's notes for the GitHub release's text: the Chinese, then the English.
pub fn release_markdown(r: &Release) -> String {
    let list = |v: &[String]| v.iter().map(|n| format!("- {n}\n")).collect::<String>();
    match (r.notes_zh.is_empty(), r.notes_en.is_empty()) {
        (false, false) => format!("{}\n{}", list(&r.notes_zh), list(&r.notes_en)),
        (false, true) => list(&r.notes_zh),
        _ => list(&r.notes_en),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOG: &str = "# 更新日志\n\n说明文字。\n\n## 0.10.0 · 2026-12-01\n\n### zh\n- 第一条。\n- 第二条，\n  接着写。\n\n### en\n- First.\n- Second,\n  run on.\n\n## 0.9.2 · 2026-11-20\n\n### zh\n- 只有中文。\n\n## v0.1.0 - 2026-11-14\n\n### en\n- Only English.\n";

    #[test]
    fn reads_every_version() {
        let r = parse_changelog(LOG.into());
        assert_eq!(r.len(), 3);
        assert_eq!((r[0].version.as_str(), r[0].date.as_str()), ("0.10.0", "2026-12-01"));
        assert_eq!(r[0].notes_zh, ["第一条。", "第二条，接着写。"]);
        assert_eq!(r[0].notes_en, ["First.", "Second, run on."]);
        assert_eq!(r[2].version, "0.1.0");
        assert_eq!(r[1].notes(false), ["只有中文。"]);
        assert_eq!(r[2].notes(true), ["Only English."]);
    }

    #[test]
    fn parses_structured_changelog_across_languages() {
        let zh = "\
# 更新日志（简体中文）

## [0.3.1](https://github.com/inokoru/yuyue/compare/v0.3.0...v0.3.1) - 2026-12-19

0.3.1 重点加速了全端翻页。

### 新功能

- **精细间距**：支持行距微调（`排版`）。

### 修复

- **墨水屏残影**（Android）：修复半屏残影。

## 0.1.0 - 2026-11-23

首个版本。

### 新功能

- **本地书库**：支持 EPUB。
";
        let releases = parse_structured_changelog(zh.into());
        assert_eq!(releases.len(), 2);
        assert_eq!((releases[0].version.as_str(), releases[0].date.as_str()), ("0.3.1", "2026-12-19"));
        assert_eq!(releases[0].lead, "0.3.1 重点加速了全端翻页。");
        assert_eq!(releases[0].sections.len(), 2);
        assert_eq!(releases[0].sections[0].kind, ChangelogSectionKind::Features);
        assert_eq!(releases[0].sections[0].items[0], ChangelogItem {
            label: "精细间距".into(),
            platform: None,
            body: "支持行距微调（排版）。".into(),
        });
        assert_eq!(releases[0].sections[1].kind, ChangelogSectionKind::Fixes);
        assert_eq!(releases[0].sections[1].items[0], ChangelogItem {
            label: "墨水屏残影".into(),
            platform: Some("Android".into()),
            body: "修复半屏残影。".into(),
        });
        assert_eq!(releases[1].version, "0.1.0");

        let en = "\
## [0.3.2] - 2026-12-25

Faster reading with cleaner controls.

### Fixes

- **Accidental immersive trigger** (iOS / Android): Removed edge double-tap (`0.12`).
";
        let en_rel = parse_structured_changelog(en.into());
        assert_eq!(en_rel.len(), 1);
        assert_eq!(en_rel[0].sections[0].items[0], ChangelogItem {
            label: "Accidental immersive trigger".into(),
            platform: Some("iOS / Android".into()),
            body: "Removed edge double-tap (0.12).".into(),
        });
    }

    #[test]
    fn versions_compare_as_numbers() {
        assert_eq!(compare_versions("0.10.0".into(), "0.9.2".into()), 1);
        assert_eq!(compare_versions("1.0".into(), "1.0.0".into()), 0);
        assert_eq!(compare_versions("v1.0.0-beta".into(), "1.0.1".into()), -1);
    }

    #[test]
    fn an_update_brings_the_skipped_versions_too() {
        let v: Vec<String> = releases_after(LOG.into(), "0.1.0".into()).into_iter().map(|r| r.version).collect();
        assert_eq!(v, ["0.10.0", "0.9.2"]);
        assert!(releases_after(LOG.into(), "0.10.0".into()).is_empty());
    }

    #[test]
    fn reads_update_json() {
        let u = parse_update(r#"{"version":"0.2.0","code":3,"apk":"https://x/a.apk","notes":{"zh":["好"],"en":["Good"]}}"#.into()).unwrap();
        assert_eq!((u.version.as_str(), u.code, u.notes.zh[0].as_str()), ("0.2.0", 3, "好"));
        assert!(u.apks.is_empty());
        assert!(parse_update("{}".into()).is_err());
        assert_eq!(update_release(u).notes_en, ["Good"]);

        let multi = parse_update(
            r#"{"version":"0.2.1","code":4,"apk":"https://x/u.apk","size":50,"sha256":"aaa","apks":[{"abi":"arm64-v8a","apk":"https://x/64.apk","size":30,"sha256":"bbb"}]}"#
                .into(),
        )
        .unwrap();
        assert_eq!(multi.apks.len(), 1);
        assert_eq!(multi.apks[0], UpdateApk { abi: "arm64-v8a".into(), apk: "https://x/64.apk".into(), size: 30, sha256: "bbb".into() });
        let roundtrip = serde_json::to_string(&multi).unwrap();
        assert!(roundtrip.contains("\"apks\""));
        assert!(!serde_json::to_string(&UpdateInfo { version: "0.2.0".into(), ..Default::default() }).unwrap().contains("\"apks\""));
    }

    #[test]
    fn html_and_markdown() {
        let r = &parse_changelog(LOG.into())[0];
        assert_eq!(release_html(r, true), "<ul><li>第一条。</li><li>第二条，接着写。</li></ul>");
        assert!(release_markdown(r).starts_with("- 第一条。\n"));
        assert!(release_html(&Release { notes_en: vec!["a < b".into()], ..Default::default() }, false).contains("a &lt; b"));
    }
}
