//! 自定义搜索引擎查词: user-configurable web search engines, dictionaries, and encyclopedias.
//!
//! Supports `{q}`, browser `%s`, and Via-style `@` query placeholders. Stored under
//! `settings/web_search/<id>` in the CRDT operation log so custom engines sync across
//! macOS, iOS, Android, and Windows automatically with `SyncPart::Settings`.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{YuyueCore, lock, new_hex_id, now_ms};
use crate::error::{CoreError, Result};
use crate::s3::uri_encode;
use crate::store::Store;

const ENTITY_PREFIX: &str = "settings/web_search/";

/// Which language context an engine is prioritized for when smart language sorting is active.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "lowercase")]
pub enum WebSearchScope {
    /// Shown prominently for every language (e.g., Bing, Google, Wikipedia).
    #[default]
    All,
    /// Prioritized for Chinese text selections (e.g., Zhihu, Zdic, Baidu).
    Chinese,
    /// Prioritized for foreign-language text selections (e.g., Cambridge, Eudic, Jisho).
    Foreign,
}

/// A configurable web search engine or online dictionary entry.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct WebSearchEngine {
    /// Empty when creating a new custom engine; built-in engines use stable slug IDs so edits merge cleanly across devices.
    pub id: String,
    pub name: String,
    /// `http://` or `https://` template containing `{q}`, `%s`, or Via-style `@`.
    pub url_template: String,
    pub scope: WebSearchScope,
    pub enabled: bool,
}

struct PresetDef {
    id: &'static str,
    name_zh: &'static str,
    name_en: &'static str,
    url_template: &'static str,
    scope: WebSearchScope,
    default_seeded: bool,
    default_enabled: bool,
}

const PRESETS: &[PresetDef] = &[
    PresetDef {
        id: "bing",
        name_zh: "必应",
        name_en: "Bing",
        url_template: "https://www.bing.com/search?q={q}",
        scope: WebSearchScope::All,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "google",
        name_zh: "Google",
        name_en: "Google",
        url_template: "https://www.google.com/search?q={q}",
        scope: WebSearchScope::All,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "wiki",
        name_zh: "维基百科",
        name_en: "Wikipedia",
        url_template: "https://zh.wikipedia.org/w/index.php?search={q}",
        scope: WebSearchScope::All,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "zhihu",
        name_zh: "知乎",
        name_en: "Zhihu",
        url_template: "https://www.zhihu.com/search?type=content&q={q}",
        scope: WebSearchScope::Chinese,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "cambridge",
        name_zh: "剑桥词典",
        name_en: "Cambridge Dictionary",
        url_template: "https://dictionary.cambridge.org/search/direct/?datasetsearch=english-chinese-simplified&q={q}",
        scope: WebSearchScope::Foreign,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "eudic",
        name_zh: "欧路词典",
        name_en: "Eudic",
        url_template: "https://dict.eudic.net/dicts/en/{q}",
        scope: WebSearchScope::Foreign,
        default_seeded: true,
        default_enabled: true,
    },
    PresetDef {
        id: "baidu",
        name_zh: "百度",
        name_en: "Baidu",
        url_template: "https://www.baidu.com/s?wd={q}",
        scope: WebSearchScope::Chinese,
        default_seeded: true,
        default_enabled: false,
    },
    PresetDef {
        id: "zdic",
        name_zh: "汉典",
        name_en: "Zdic",
        url_template: "https://www.zdic.net/hans/{q}",
        scope: WebSearchScope::Chinese,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "douban",
        name_zh: "豆瓣",
        name_en: "Douban",
        url_template: "https://www.douban.com/search?q={q}",
        scope: WebSearchScope::Chinese,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "merriam",
        name_zh: "韦氏词典",
        name_en: "Merriam-Webster",
        url_template: "https://www.merriam-webster.com/dictionary/{q}",
        scope: WebSearchScope::Foreign,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "jisho",
        name_zh: "Jisho 日语",
        name_en: "Jisho",
        url_template: "https://jisho.org/search/{q}",
        scope: WebSearchScope::Foreign,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "enwiki",
        name_zh: "Wikipedia (EN)",
        name_en: "Wikipedia (EN)",
        url_template: "https://en.wikipedia.org/w/index.php?search={q}",
        scope: WebSearchScope::Foreign,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "duckduckgo",
        name_zh: "DuckDuckGo",
        name_en: "DuckDuckGo",
        url_template: "https://duckduckgo.com/?q={q}",
        scope: WebSearchScope::All,
        default_seeded: false,
        default_enabled: true,
    },
    PresetDef {
        id: "perplexity",
        name_zh: "Perplexity",
        name_en: "Perplexity",
        url_template: "https://www.perplexity.ai/search?q={q}",
        scope: WebSearchScope::All,
        default_seeded: false,
        default_enabled: true,
    },
];

fn preset_to_engine(def: &PresetDef, enabled: bool) -> WebSearchEngine {
    WebSearchEngine {
        id: def.id.to_string(),
        name: crate::i18n::tr(def.name_zh, def.name_en),
        url_template: def.url_template.to_string(),
        scope: def.scope,
        enabled,
    }
}

fn default_engines() -> Vec<WebSearchEngine> {
    PRESETS
        .iter()
        .filter(|p| p.default_seeded)
        .map(|p| preset_to_engine(p, p.default_enabled))
        .collect()
}

/// Curated web search / dictionary presets users can add in Settings with one tap.
#[uniffi::export]
pub fn web_search_presets() -> Vec<WebSearchEngine> {
    PRESETS
        .iter()
        .map(|p| preset_to_engine(p, true))
        .collect()
}

/// Validates a custom engine URL template and returns its trimmed form plus the byte index where path/query starts.
fn validate_url_template(raw: &str) -> Result<(String, usize)> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 1024 {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("搜索引擎链接不能为空", "Search URL template cannot be empty"),
        });
    }
    if trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("搜索引擎链接不能包含空白或控制字符", "Search URL template cannot contain whitespace or control characters"),
        });
    }
    let lower = trimmed.to_ascii_lowercase();
    let scheme_len = if lower.starts_with("https://") {
        8
    } else if lower.starts_with("http://") {
        7
    } else {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("搜索引擎链接必须以 https:// 或 http:// 开头", "Search URL template must start with https:// or http://"),
        });
    };
    let rest = &trimmed[scheme_len..];
    let path_rel = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let host = &rest[..path_rel];
    if host.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("搜索引擎链接缺少域名", "Search URL template is missing a host"),
        });
    }
    let path_start = scheme_len + path_rel;
    let tail = &trimmed[path_start..];
    let has_placeholder = trimmed.contains("{q}") || trimmed.contains("%s") || tail.contains('@');
    if !has_placeholder {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                "搜索引擎链接需包含 {q}、%s 或 @ 占位符",
                "Search URL template must contain a {q}, %s, or @ placeholder",
            ),
        });
    }
    Ok((trimmed.to_string(), path_start))
}

/// Resolves a search URL template (`{q}`, `%s`, or Via-style `@`) with a UTF-8 percent-encoded query.
#[uniffi::export]
pub fn resolve_web_search_url(url_template: String, query: String) -> Result<String> {
    let (template, path_start) = validate_url_template(&url_template)?;
    let normalized = query.split_whitespace().collect::<Vec<_>>().join(" ");
    let encoded = uri_encode(&normalized, true);
    if template.contains("{q}") {
        Ok(template.replace("{q}", &encoded))
    } else if template.contains("%s") {
        Ok(template.replace("%s", &encoded))
    } else {
        let head = &template[..path_start];
        let tail = &template[path_start..];
        Ok(format!("{head}{}", tail.replace('@', &encoded)))
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum TextScript {
    Chinese,
    Foreign,
    Neutral,
}

fn classify_text_script(text: &str) -> TextScript {
    let mut han = 0usize;
    let mut kana = 0usize;
    let mut hangul = 0usize;
    let mut other_alpha = 0usize;

    for ch in text.chars() {
        match ch {
            '\u{3400}'..='\u{4DBF}' | '\u{4E00}'..='\u{9FFF}' | '\u{F900}'..='\u{FAFF}' => han += 1,
            '\u{3040}'..='\u{30FF}' | '\u{31F0}'..='\u{31FF}' => kana += 1,
            '\u{AC00}'..='\u{D7AF}' | '\u{1100}'..='\u{11FF}' => hangul += 1,
            c if c.is_alphabetic() => other_alpha += 1,
            _ => {}
        }
    }

    if kana > 0 || hangul > 0 {
        TextScript::Foreign
    } else if han > 0 && han * 2 >= other_alpha {
        TextScript::Chinese
    } else if other_alpha > 0 {
        TextScript::Foreign
    } else {
        TextScript::Neutral
    }
}

/// Filters to enabled search engines and optionally prioritizes language-matching engines for `text`.
#[uniffi::export]
pub fn rank_web_search_engines(
    engines: Vec<WebSearchEngine>,
    text: String,
    smart_lang: bool,
) -> Vec<WebSearchEngine> {
    let mut enabled: Vec<WebSearchEngine> = engines.into_iter().filter(|e| e.enabled).collect();
    if !smart_lang {
        return enabled;
    }
    let script = classify_text_script(&text);
    if script == TextScript::Neutral {
        return enabled;
    }
    enabled.sort_by_key(|e| match (script, e.scope) {
        (TextScript::Chinese, WebSearchScope::Chinese) => 0u8,
        (TextScript::Foreign, WebSearchScope::Foreign) => 0u8,
        (_, WebSearchScope::All) => 1u8,
        _ => 2u8,
    });
    enabled
}

pub(crate) fn check_slug_id(id: &str, kind: &str) -> Result<()> {
    if id.is_empty()
        || id.len() > 48
        || id.starts_with('-')
        || id.ends_with('-')
        || !id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
    {
        return Err(CoreError::Invalid {
            detail: format!("invalid {kind} id: {id}"),
        });
    }
    Ok(())
}

fn read_engine(id: &str, f: &BTreeMap<String, Value>) -> Option<(f64, WebSearchEngine)> {
    if f.get("deleted") == Some(&json!(true)) {
        return None;
    }
    let url_template = f.get("urlTemplate")?.as_str()?.trim().to_string();
    if validate_url_template(&url_template).is_err() {
        return None;
    }
    let name = f
        .get("name")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .trim()
        .to_string();
    if name.is_empty() {
        return None;
    }
    let scope = f
        .get("scope")
        .cloned()
        .and_then(|v| serde_json::from_value::<WebSearchScope>(v).ok())
        .unwrap_or(WebSearchScope::All);
    let enabled = f.get("enabled").and_then(Value::as_bool).unwrap_or(true);
    let order = f.get("order").and_then(Value::as_f64).unwrap_or(0.0);
    Some((
        order,
        WebSearchEngine {
            id: id.to_string(),
            name,
            url_template,
            scope,
            enabled,
        },
    ))
}

fn ensure_seeded(store: &mut Store) -> Result<()> {
    if !store.entities(ENTITY_PREFIX)?.is_empty() {
        return Ok(());
    }
    for (idx, engine) in default_engines().into_iter().enumerate() {
        store.set_fields(
            &format!("{ENTITY_PREFIX}{}", engine.id),
            &[
                ("name", json!(engine.name)),
                ("urlTemplate", json!(engine.url_template)),
                ("scope", json!(engine.scope)),
                ("enabled", json!(engine.enabled)),
                ("order", json!((idx + 1) as f64)),
                ("deleted", json!(false)),
            ],
        )?;
    }
    Ok(())
}

fn live_engines(store: &Store) -> Result<Vec<WebSearchEngine>> {
    let entities = store.entities(ENTITY_PREFIX)?;
    if entities.is_empty() {
        return Ok(default_engines());
    }
    let mut out: Vec<(f64, WebSearchEngine)> = entities
        .into_iter()
        .filter_map(|(entity, fields)| {
            let id = entity.strip_prefix(ENTITY_PREFIX)?;
            read_engine(id, &fields)
        })
        .collect();
    out.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.id.cmp(&b.1.id)));
    Ok(out.into_iter().map(|(_, e)| e).collect())
}

#[uniffi::export]
impl YuyueCore {
    /// Configured web search engines in user-defined order (curated defaults before first edit).
    pub fn web_search_engines(&self) -> Result<Vec<WebSearchEngine>> {
        live_engines(&lock(&self.store))
    }

    /// Creates (empty `id`) or updates a web search engine, persisting it to synced settings.
    pub fn save_web_search_engine(&self, engine: WebSearchEngine) -> Result<WebSearchEngine> {
        let name: String = engine
            .name
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .chars()
            .take(32)
            .collect();
        if name.is_empty() {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("搜索引擎名称不能为空", "Search engine name cannot be empty"),
            });
        }
        let (url_template, _) = validate_url_template(&engine.url_template)?;

        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;

        let existing_id = engine.id.trim();
        let (id, is_new) = if existing_id.is_empty() {
            (new_hex_id(), true)
        } else {
            check_slug_id(existing_id, "web_search")?;
            let existing = store.fields(&format!("{ENTITY_PREFIX}{existing_id}"))?;
            let is_live = read_engine(existing_id, &existing).is_some();
            (existing_id.to_string(), !is_live)
        };

        let mut fields = vec![
            ("name", json!(name)),
            ("urlTemplate", json!(url_template)),
            ("scope", json!(engine.scope)),
            ("enabled", json!(engine.enabled)),
            ("deleted", json!(false)),
        ];
        if is_new {
            let next_order = live_engines(&store)?.len() as f64 + 1.0 + (now_ms() as f64 * 1e-9);
            fields.push(("order", json!(next_order)));
        }
        store.set_fields(&format!("{ENTITY_PREFIX}{id}"), &fields)?;

        let stored = store.fields(&format!("{ENTITY_PREFIX}{id}"))?;
        read_engine(&id, &stored)
            .map(|(_, e)| e)
            .ok_or_else(|| CoreError::not_found("web_search"))
    }

    /// Deletes a web search engine (tombstoned so deletion syncs across devices).
    pub fn remove_web_search_engine(&self, id: String) -> Result<()> {
        check_slug_id(&id, "web_search")?;
        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;
        store.set(&format!("{ENTITY_PREFIX}{id}"), "deleted", json!(true))
    }

    /// Persists the display order of web search engines by ID list.
    pub fn order_web_search_engines(&self, ids: Vec<String>) -> Result<()> {
        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;
        let current = live_engines(&store)?;
        let mut rank = 1.0f64;
        let mut placed = std::collections::BTreeSet::new();
        for id in ids {
            if check_slug_id(&id, "web_search").is_ok()
                && current.iter().any(|e| e.id == id)
                && placed.insert(id.clone())
            {
                store.set(&format!("{ENTITY_PREFIX}{id}"), "order", json!(rank))?;
                rank += 1.0;
            }
        }
        for e in current {
            if placed.insert(e.id.clone()) {
                store.set(&format!("{ENTITY_PREFIX}{}", e.id), "order", json!(rank))?;
                rank += 1.0;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_core(tag: &str) -> (std::sync::Arc<YuyueCore>, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!("yuyue-web-search-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();
        (core, dir)
    }

    #[test]
    fn resolves_curly_percent_and_via_placeholders() {
        assert_eq!(
            resolve_web_search_url("https://www.bing.com/search?q={q}".into(), "格物 致知".into()).unwrap(),
            "https://www.bing.com/search?q=%E6%A0%BC%E7%89%A9%20%E8%87%B4%E7%9F%A5"
        );
        assert_eq!(
            resolve_web_search_url("https://www.google.com/search?q=%s".into(), "a&b=c".into()).unwrap(),
            "https://www.google.com/search?q=a%26b%3Dc"
        );
        assert_eq!(
            resolve_web_search_url("https://dict.eudic.net/dicts/en/@".into(), "ephemeral".into()).unwrap(),
            "https://dict.eudic.net/dicts/en/ephemeral"
        );
        // Preserves @ in path when {q} takes precedence.
        assert_eq!(
            resolve_web_search_url("https://example.com/@reader/search?q={q}".into(), "hello".into()).unwrap(),
            "https://example.com/@reader/search?q=hello"
        );
        // Rejects unsafe schemes and missing placeholders.
        assert!(resolve_web_search_url("javascript:alert({q})".into(), "x".into()).is_err());
        assert!(resolve_web_search_url("file:///etc/passwd?q={q}".into(), "x".into()).is_err());
        assert!(resolve_web_search_url("https://example.com/search".into(), "x".into()).is_err());
    }

    #[test]
    fn ranks_engines_by_text_script() {
        let all = default_engines();
        let foreign = rank_web_search_engines(all.clone(), "ephemeral".into(), true);
        assert_eq!(foreign[0].id, "cambridge");
        assert_eq!(foreign[1].id, "eudic");
        assert!(foreign.iter().all(|e| e.enabled));

        let zh = rank_web_search_engines(all.clone(), "格物致知".into(), true);
        assert_eq!(zh[0].id, "zhihu");

        // Japanese text containing Kanji + Kana must classify as Foreign, not Chinese.
        let jp = rank_web_search_engines(all.clone(), "日本語の辞書".into(), true);
        assert_eq!(jp[0].id, "cambridge");

        // Disabled smart_lang preserves configured order.
        let raw = rank_web_search_engines(all, "ephemeral".into(), false);
        assert_eq!(raw[0].id, "bing");
        assert_eq!(raw[1].id, "google");
    }

    #[test]
    fn crud_order_and_delete_all_do_not_resurrect_defaults() {
        let (core, dir) = temp_core("crud");
        let defaults = core.web_search_engines().unwrap();
        assert!(defaults.len() >= 6);
        assert_eq!(defaults[0].id, "bing");

        // Custom engine saved & reordered to front.
        let added = core
            .save_web_search_engine(WebSearchEngine {
                id: String::new(),
                name: "Perplexity".into(),
                url_template: "https://www.perplexity.ai/search?q=@".into(),
                scope: WebSearchScope::All,
                enabled: true,
            })
            .unwrap();
        assert!(!added.id.is_empty());

        core.order_web_search_engines(vec![added.id.clone(), "google".into()])
            .unwrap();
        let list = core.web_search_engines().unwrap();
        assert_eq!(list[0].id, added.id);
        assert_eq!(list[1].id, "google");

        // Delete every engine -> stays empty rather than silently re-seeding defaults.
        for e in list {
            core.remove_web_search_engine(e.id).unwrap();
        }
        assert!(core.web_search_engines().unwrap().is_empty());
        assert!(!web_search_presets().is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
