//! 多引擎翻译: concurrent multi-engine translation request building, signing, response parsing,
//! target language detection, and synced provider configuration.
//!
//! Pure logic lives here (no HTTP/TLS crate in `yuyue-core`, matching `s3.rs`). Native shells
//! execute the returned `TranslateHttpRequest` with their platform HTTP stack and pass the raw
//! status code + response body back to `translate_parse_response`.
//!
//! Persisted under `settings/translate_provider/<id>` so provider lists, mirror URLs, custom HTTP
//! templates, and display order sync across macOS, iOS, Android, and Windows with
//! `SyncPart::Settings`. API keys and secrets are NEVER stored in synced registers — platforms
//! keep credentials locally and supply `TranslateCredentials` at request time.

use std::collections::{BTreeMap, BTreeSet};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::api::{YuyueCore, lock, new_hex_id};
use crate::error::{CoreError, Result};
use crate::s3::{
    format_amz_timestamps, format_utc_date_ymd, hex_lower, hmac_sha256, sha256_hex_slice, uri_encode,
};
use crate::store::{Store, StoreReader};
use crate::web_search::check_slug_id;

const ENTITY_PREFIX: &str = "settings/translate_provider/";
const PREFS_ENTITY: &str = "settings/translate_prefs";
const EDGE_USER_AGENT: &str =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0";
const DEFAULT_BING_WEB_URL: &str = "https://www.bing.com/translator";
const DEFAULT_GOOGLE_BASE: &str = "https://translate.googleapis.com";
const DEFAULT_MYMEMORY_BASE: &str = "https://api.mymemory.translated.net";
const DEFAULT_LINGVA_BASE: &str = "https://lingva.ml";
const DEFAULT_BILIBILI_TRANSLATE_URL: &str = "https://index-translate.bilibili.com/v1/chat/completions";
const DEFAULT_BILIBILI_TRANSLATE_MODEL: &str = "Index-Translate-35B-A3B";
const BILIBILI_USER_AGENT: &str = "Index-Translate-Client/1.0";
const DEFAULT_ZHIPU_URL: &str = "https://open.bigmodel.cn/api/paas/v4/chat/completions";
const DEFAULT_ZHIPU_MODEL: &str = "glm-4-flash";
const DEFAULT_SILICONFLOW_URL: &str = "https://api.siliconflow.cn/v1/chat/completions";
const DEFAULT_SILICONFLOW_MODEL: &str = "Qwen/Qwen2.5-7B-Instruct";
const DEFAULT_XIAOMI_MIMO_URL: &str = "https://api.xiaomimimo.com/v1/chat/completions";
const DEFAULT_XIAOMI_MIMO_MODEL: &str = "mimo-v2-flash";
const DEFAULT_TENCENT_REGION: &str = "ap-guangzhou";
const TENCENT_TMT_HOST: &str = "tmt.tencentcloudapi.com";
const TENCENT_TMT_VERSION: &str = "2018-03-21";
const VOLC_MT_HOST: &str = "translate.volcengineapi.com";
const VOLC_MT_REGION: &str = "cn-north-1";
const VOLC_MT_SERVICE: &str = "translate";
const VOLC_MT_VERSION: &str = "2020-06-01";
const BAIDU_FANYI_URL: &str = "https://fanyi-api.baidu.com/api/trans/vip/translate";

/// Built-in and extensible HTTP translation backends.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TranslateProviderKind {
    /// Free Microsoft / Bing web translator (`bing.com/translator` -> `ttranslatev3`, LLM-backed).
    MicrosoftEdge,
    /// Free Google Translate `gtx` endpoint (supports custom mirror base URL in `endpoint`).
    GoogleFree,
    /// Free Bilibili Index-Translate public OpenAI-compatible LLM (`index-translate.bilibili.com`, no API key).
    BilibiliTranslate,
    /// Free public MyMemory translation API (`api.mymemory.translated.net`, 5k chars/day no-key; 50k/day with email).
    MyMemory,
    /// Open-source Lingva Translate proxy (supports custom instance URL in `endpoint`).
    Lingva,
    /// Official Zhipu AI free model (`glm-4-flash`, OpenAI-compatible chat completions).
    ZhipuFree,
    /// Official SiliconFlow free tier models (`Qwen/Qwen2.5-7B-Instruct` / `Qwen/Qwen3-8B`).
    SiliconFlowFree,
    /// Xiaomi MiMo open platform limited-time free model (`mimo-v2-flash`).
    XiaomiMimo,
    /// Official Tencent Cloud TMT v3 API (`TC3-HMAC-SHA256`, 5M chars/month free tier).
    TencentTmt,
    /// Official Volcengine TranslateText API (`HMAC-SHA256`, 2M chars/month free tier).
    VolcengineMt,
    /// Official Baidu Fanyi API (`MD5`, monthly free tier).
    BaiduFanyi,
    /// Official DeepL API (auto-selects `api-free.deepl.com` for `:fx` keys, 500k chars/month free).
    DeepLFree,
    /// User-defined HTTP/JSON translation rule (DeepLX, LibreTranslate, proxies, etc.).
    CustomHttp,
}

/// Typed pricing/access tier for UI badges (`免 Key 免费`, `官方免费`, `限时免费`, `免费额度`, `自定义`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TranslatePricingTier {
    /// Works out of the box with no API key (`免 Key 免费`).
    FreeNoKey,
    /// Official permanently free model/tier with free API key (`官方免费`).
    OfficialFree,
    /// Official limited-time free promotional tier (`限时免费`).
    LimitedFree,
    /// Official monthly free character allowance (`免费额度`).
    FreeQuota,
    /// User-supplied custom HTTP endpoint (`自定义`).
    Custom,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslatePricingInfo {
    pub tier: TranslatePricingTier,
    /// Full pill label for Settings / Add Sheet (e.g. `"免 Key 免费"`, `"限时免费"`, `"500 万字/月免费"`).
    pub badge: String,
    /// Compact pill label for popover rows (e.g. `"免费"`, `"官方免费"`, `"限时免费"`, `"免费额度"`).
    pub short_badge: String,
    /// Concise one-line explanation shown in provider cards and forms.
    pub detail: String,
    /// Official console URL to request a free API key (empty when no key is required).
    pub key_url: String,
    pub needs_key: bool,
    pub needs_secret: bool,
    /// Default model ID for LLM-backed translation providers (empty for traditional MT).
    pub default_model: String,
}

/// Curated language option exported to all four native shells.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateLanguageOption {
    pub code: String,
    pub native_name: String,
    pub display_name: String,
}

/// Preferred / secondary target language pair (synced under `SyncPart::Settings`).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateLanguagePrefs {
    /// Primary target language when translating foreign text (e.g. `"zh-Hans"`).
    pub primary_target: String,
    /// Secondary target language when source text is already in `primary_target` (e.g. `"en"`).
    pub secondary_target: String,
}

/// Structured translation failure classification derived strictly from HTTP status codes and
/// documented provider error codes (never by guessing prose error messages).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, uniffi::Enum)]
#[serde(rename_all = "snake_case")]
pub enum TranslateErrorKind {
    AuthFailed,
    RateLimited,
    QuotaExceeded,
    UnsupportedLanguage,
    BadRequest,
    ServerError,
    InvalidResponse,
    HttpStatus,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateHeader {
    pub name: String,
    pub value: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateHttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<TranslateHeader>,
    pub body: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateDictSense {
    pub pos: String,
    pub terms: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateParseResult {
    pub ok: bool,
    pub translations: Vec<String>,
    pub detected_lang: Option<String>,
    pub phonetic: Option<String>,
    pub dict: Vec<TranslateDictSense>,
    pub error_kind: Option<TranslateErrorKind>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
}

/// Synced translation provider definition (credentials stay local on each device).
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct TranslateProviderConfig {
    /// Empty when creating a new provider; built-ins use stable slug IDs.
    pub id: String,
    pub name: String,
    pub kind: TranslateProviderKind,
    pub enabled: bool,
    /// Optional custom base URL / mirror / Tencent region (empty uses official default).
    pub endpoint: String,
    /// `CustomHttp`: `"POST"` (default) or `"GET"`.
    pub http_method: String,
    /// `CustomHttp`: optional JSON object of extra headers (supports `{{key}}` / `{{secret}}`).
    pub headers_json: String,
    /// `CustomHttp`: body template with `{{text}}`, `{{from}}`, `{{to}}`, `{{from_short}}`, `{{to_short}}`, `{{from_upper}}`, `{{to_upper}}`, `{{key}}`.
    pub body_template: String,
    /// `CustomHttp`: dot/bracket JSONPath to extract result string(s), e.g. `$.data`, `$.translatedText`, `$.translations[0].text`.
    pub result_json_path: String,
}

/// Device-local credentials passed at request build time (never written to synced registers).
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct TranslateCredentials {
    pub api_key: String,
    pub api_secret: String,
    pub bearer_token: String,
}

fn default_providers() -> Vec<TranslateProviderConfig> {
    vec![
        TranslateProviderConfig {
            id: "microsoft_edge".to_string(),
            name: crate::i18n::tr("微软翻译", "Microsoft Translate"),
            kind: TranslateProviderKind::MicrosoftEdge,
            enabled: true,
            endpoint: String::new(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        },
        TranslateProviderConfig {
            id: "google_free".to_string(),
            name: crate::i18n::tr("Google 翻译", "Google Translate"),
            kind: TranslateProviderKind::GoogleFree,
            enabled: true,
            endpoint: String::new(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        },
        TranslateProviderConfig {
            id: "bilibili_translate".to_string(),
            name: crate::i18n::tr("bilibili 翻译", "Bilibili Translate"),
            kind: TranslateProviderKind::BilibiliTranslate,
            enabled: true,
            endpoint: String::new(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        },
        TranslateProviderConfig {
            id: "mymemory".to_string(),
            name: "MyMemory".to_string(),
            kind: TranslateProviderKind::MyMemory,
            enabled: false,
            endpoint: String::new(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        },
        TranslateProviderConfig {
            id: "lingva".to_string(),
            name: "Lingva".to_string(),
            kind: TranslateProviderKind::Lingva,
            enabled: false,
            endpoint: DEFAULT_LINGVA_BASE.to_string(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        },
    ]
}

/// Structured pricing badge, quota hint, and key console metadata for every translation provider kind.
#[uniffi::export]
pub fn translate_provider_pricing(kind: TranslateProviderKind) -> TranslatePricingInfo {
    match kind {
        TranslateProviderKind::MicrosoftEdge => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeNoKey,
            badge: crate::i18n::tr("免密钥免费", "Free · No Key"),
            short_badge: crate::i18n::tr("免费", "Free"),
            detail: crate::i18n::tr(
                "微软翻译网页直连，无需配置，支持拼音与批量翻译",
                "Microsoft Translate direct · no key needed, supports batch",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: String::new(),
        },
        TranslateProviderKind::GoogleFree => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeNoKey,
            badge: crate::i18n::tr("免密钥免费", "Free · No Key"),
            short_badge: crate::i18n::tr("免费", "Free"),
            detail: crate::i18n::tr(
                "无需配置免费使用 · 支持词典音标，可填自建镜像地址",
                "Free · supports dictionary & phonetics, optional mirror",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: String::new(),
        },
        TranslateProviderKind::BilibiliTranslate => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeNoKey,
            badge: crate::i18n::tr("免密钥免费", "Free · No Key"),
            short_badge: crate::i18n::tr("免费", "Free"),
            detail: crate::i18n::tr(
                "B站开源 Index-Translate 大模型 · 免密钥免费直连",
                "Bilibili Index-Translate LLM · free, no API key",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: DEFAULT_BILIBILI_TRANSLATE_MODEL.to_string(),
        },
        TranslateProviderKind::MyMemory => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeNoKey,
            badge: crate::i18n::tr("免密钥免费 · 5 千字/日", "Free · 5k/day"),
            short_badge: crate::i18n::tr("免费", "Free"),
            detail: crate::i18n::tr(
                "免密钥每日 5,000 字免费 · 选填邮箱可提至 5 万字/日",
                "5,000 chars/day free without key; add email for 50,000/day",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: String::new(),
        },
        TranslateProviderKind::Lingva => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeNoKey,
            badge: crate::i18n::tr("开源免费", "Open Source"),
            short_badge: crate::i18n::tr("免费", "Free"),
            detail: crate::i18n::tr(
                "开源 Google 翻译代理，建议填写可用的自建实例地址",
                "Open-source Google Translate proxy; custom instance supported",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: String::new(),
        },
        TranslateProviderKind::ZhipuFree => TranslatePricingInfo {
            tier: TranslatePricingTier::OfficialFree,
            badge: crate::i18n::tr("官方免费", "Official Free"),
            short_badge: crate::i18n::tr("官方免费", "Free"),
            detail: crate::i18n::tr(
                "智谱 GLM-4-Flash 官方免费大模型 · 填免费密钥即用",
                "Zhipu GLM-4-Flash free LLM tier · free API key",
            ),
            key_url: "https://open.bigmodel.cn/usercenter/apikeys".to_string(),
            needs_key: true,
            needs_secret: false,
            default_model: DEFAULT_ZHIPU_MODEL.to_string(),
        },
        TranslateProviderKind::SiliconFlowFree => TranslatePricingInfo {
            tier: TranslatePricingTier::OfficialFree,
            badge: crate::i18n::tr("官方免费", "Official Free"),
            short_badge: crate::i18n::tr("官方免费", "Free"),
            detail: crate::i18n::tr(
                "硅基流动官方免费模型（Qwen2.5-7B / Qwen3-8B）",
                "SiliconFlow free Qwen models · free API key",
            ),
            key_url: "https://cloud.siliconflow.cn/account/ak".to_string(),
            needs_key: true,
            needs_secret: false,
            default_model: DEFAULT_SILICONFLOW_MODEL.to_string(),
        },
        TranslateProviderKind::XiaomiMimo => TranslatePricingInfo {
            tier: TranslatePricingTier::LimitedFree,
            badge: crate::i18n::tr("限时免费", "Limited Free"),
            short_badge: crate::i18n::tr("限时免费", "Limited Free"),
            detail: crate::i18n::tr(
                "小米 MiMo 开放平台限时免费（mimo-v2-flash）",
                "Xiaomi MiMo platform limited-time free model",
            ),
            key_url: "https://platform.xiaomimimo.com".to_string(),
            needs_key: true,
            needs_secret: false,
            default_model: DEFAULT_XIAOMI_MIMO_MODEL.to_string(),
        },
        TranslateProviderKind::TencentTmt => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeQuota,
            badge: crate::i18n::tr("500 万字/月免费", "5M chars/mo Free"),
            short_badge: crate::i18n::tr("免费额度", "Free Quota"),
            detail: crate::i18n::tr(
                "腾讯云机器翻译每月 500 万字符免费额度 · 支持批量",
                "Tencent Cloud TMT: 5M free chars/month · supports batch",
            ),
            key_url: "https://console.cloud.tencent.com/cam/capi".to_string(),
            needs_key: true,
            needs_secret: true,
            default_model: String::new(),
        },
        TranslateProviderKind::VolcengineMt => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeQuota,
            badge: crate::i18n::tr("200 万字/月免费", "2M chars/mo Free"),
            short_badge: crate::i18n::tr("免费额度", "Free Quota"),
            detail: crate::i18n::tr(
                "火山翻译每月 200 万字符免费额度 · 中文自然流畅",
                "Volcengine Translate: 2M free chars/month · supports batch",
            ),
            key_url: "https://console.volcengine.com/iam/keymanage/".to_string(),
            needs_key: true,
            needs_secret: true,
            default_model: String::new(),
        },
        TranslateProviderKind::BaiduFanyi => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeQuota,
            badge: crate::i18n::tr("免费额度", "Free Quota"),
            short_badge: crate::i18n::tr("免费额度", "Free Quota"),
            detail: crate::i18n::tr(
                "百度翻译开放平台每月免费字符额度（个人认证 100 万字/月）",
                "Baidu Fanyi Open Platform monthly free allowance",
            ),
            key_url: "https://fanyi-api.baidu.com/manage/developer".to_string(),
            needs_key: true,
            needs_secret: true,
            default_model: String::new(),
        },
        TranslateProviderKind::DeepLFree => TranslatePricingInfo {
            tier: TranslatePricingTier::FreeQuota,
            badge: crate::i18n::tr("50 万字/月免费", "500k chars/mo Free"),
            short_badge: crate::i18n::tr("免费额度", "Free Quota"),
            detail: crate::i18n::tr(
                "DeepL Free 每月 50 万字符免费 · 自动识别免费版与专业版密钥",
                "DeepL API Free: 500k chars/month · auto-detects Free & Pro keys",
            ),
            key_url: "https://www.deepl.com/your-account/keys".to_string(),
            needs_key: true,
            needs_secret: false,
            default_model: String::new(),
        },
        TranslateProviderKind::CustomHttp => TranslatePricingInfo {
            tier: TranslatePricingTier::Custom,
            badge: crate::i18n::tr("自定义", "Custom"),
            short_badge: crate::i18n::tr("自定义", "Custom"),
            detail: crate::i18n::tr(
                "兼容 DeepLX、LibreTranslate 等自定义翻译接口",
                "Compatible with DeepLX, LibreTranslate, and custom JSON APIs",
            ),
            key_url: String::new(),
            needs_key: false,
            needs_secret: false,
            default_model: String::new(),
        },
    }
}

/// Curated language list (shared across macOS, iOS, Android, Windows).
#[uniffi::export]
pub fn translate_supported_languages() -> Vec<TranslateLanguageOption> {
    let entries: &[(&str, &str, &str, &str)] = &[
        ("zh-Hans", "简体中文", "简体中文", "Chinese (Simplified)"),
        ("zh-Hant", "繁體中文", "繁體中文", "Chinese (Traditional)"),
        ("en", "English", "English", "English"),
        ("ja", "日本語", "日本語", "Japanese"),
        ("ko", "한국어", "한국어", "Korean"),
        ("fr", "Français", "Français", "French"),
        ("de", "Deutsch", "Deutsch", "German"),
        ("es", "Español", "Español", "Spanish"),
        ("ru", "Русский", "Русский", "Russian"),
        ("pt", "Português", "Português", "Portuguese"),
        ("it", "Italiano", "Italiano", "Italian"),
        ("ar", "العربية", "العربية", "Arabic"),
        ("th", "ไทย", "ไทย", "Thai"),
        ("vi", "Tiếng Việt", "Tiếng Việt", "Vietnamese"),
        ("nl", "Nederlands", "Nederlands", "Dutch"),
        ("pl", "Polski", "Polski", "Polish"),
        ("tr", "Türkçe", "Türkçe", "Turkish"),
        ("lzh", "文言文", "文言文", "Literary Chinese"),
    ];
    entries
        .iter()
        .map(|(code, native, zh, en)| TranslateLanguageOption {
            code: (*code).to_string(),
            native_name: (*native).to_string(),
            display_name: crate::i18n::tr(zh, en),
        })
        .collect()
}

/// Builds the session bootstrap request for free Microsoft / Bing translation.
/// Fetches the Bing Translator web page (`www.bing.com/translator`, which transparently
/// redirects Mainland China users to `cn.bing.com/translator`) so `translate_parse_edge_auth_response`
/// can extract the 60-minute `ttranslatev3` session tokens without any API key.
#[uniffi::export]
pub fn translate_edge_auth_request() -> TranslateHttpRequest {
    TranslateHttpRequest {
        method: "GET".to_string(),
        url: DEFAULT_BING_WEB_URL.to_string(),
        headers: vec![
            TranslateHeader {
                name: "User-Agent".to_string(),
                value: EDGE_USER_AGENT.to_string(),
            },
            TranslateHeader {
                name: "Accept-Language".to_string(),
                value: "zh-CN,zh;q=0.9,en;q=0.8".to_string(),
            },
        ],
        body: String::new(),
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct BingWebSession {
    v: u8,
    host: String,
    ig: String,
    iid: String,
    key: String,
    token: String,
}

fn extract_quoted_after<'a>(haystack: &'a str, needle: &str) -> Option<&'a str> {
    let pos = haystack.find(needle)?;
    let rest = &haystack[pos + needle.len()..];
    let end = rest.find('"')?;
    let val = &rest[..end];
    if val.is_empty() { None } else { Some(val) }
}

fn extract_bing_abuse_helper(html: &str) -> Option<(String, String)> {
    let pos = html.find("params_AbusePreventionHelper")?;
    let rest = &html[pos..];
    let bracket = rest.find('[')?;
    let inner = &rest[bracket + 1..];
    let close = inner.find(']')?;
    let slice = &inner[..close];
    let mut parts = slice.splitn(3, ',');
    let key = parts.next()?.trim().trim_matches('"').to_string();
    let token = parts.next()?.trim().trim_matches('"').to_string();
    if key.is_empty() || token.is_empty() || !key.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    Some((key, token))
}

fn extract_url_host(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let after_scheme = trimmed
        .strip_prefix("https://")
        .or_else(|| trimmed.strip_prefix("http://"))?;
    let authority = after_scheme.split('/').next()?;
    let host = authority.split(':').next()?.trim().to_ascii_lowercase();
    if host.is_empty() { None } else { Some(host) }
}

fn is_bing_host(host: &str) -> bool {
    host == "bing.com" || host.ends_with(".bing.com")
}

/// Extracts a reusable Bing Web Translator session JSON (or passes through a custom-mirror JWT)
/// from the response body + final redirected URL of `translate_edge_auth_request()`.
#[uniffi::export]
pub fn translate_parse_edge_auth_response(body: String, final_url: String) -> Result<String> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                "微软翻译连接失败，请稍后重试",
                "Couldn't connect to Microsoft Translate. Try again later.",
            ),
        });
    }
    // Backward compatibility: custom Cognitive auth mirror returning a plain 3-part JWT.
    if !trimmed.contains('<') && trimmed.split('.').count() == 3 && !trimmed.contains(char::is_whitespace) {
        return Ok(trimmed.to_string());
    }
    let host = extract_url_host(&final_url)
        .filter(|h| is_bing_host(h))
        .unwrap_or_else(|| "www.bing.com".to_string());
    let ig = extract_quoted_after(trimmed, "IG:\"")
        .ok_or_else(|| CoreError::Invalid {
            detail: crate::i18n::tr(
                "未能获取微软翻译访问凭证，请稍后重试或切换其他翻译引擎",
                "Couldn't obtain Microsoft Translate access credentials. Try again later or switch engines.",
            ),
        })?
        .to_string();
    let iid = extract_quoted_after(trimmed, "data-iid=\"")
        .unwrap_or("translator.5023")
        .to_string();
    let (key, token) = extract_bing_abuse_helper(trimmed).ok_or_else(|| CoreError::Invalid {
        detail: crate::i18n::tr(
            "未能获取微软翻译访问凭证，请稍后重试或切换其他翻译引擎",
            "Couldn't obtain Microsoft Translate access credentials. Try again later or switch engines.",
        ),
    })?;
    let session = BingWebSession {
        v: 2,
        host,
        ig,
        iid,
        key,
        token,
    };
    Ok(serde_json::to_string(&session)?)
}

/// Detects the dominant script/language of a passage for MyMemory and automatic target routing.
#[uniffi::export]
pub fn translate_detect_source_lang(text: String) -> String {
    let mut han = 0usize;
    let mut kana = 0usize;
    let mut hangul = 0usize;
    let mut cyrillic = 0usize;
    let mut arabic = 0usize;
    let mut thai = 0usize;
    let mut latin = 0usize;

    for ch in text.chars() {
        match ch {
            '\u{3400}'..='\u{4DBF}' | '\u{4E00}'..='\u{9FFF}' | '\u{F900}'..='\u{FAFF}' => han += 1,
            '\u{3040}'..='\u{30FF}' | '\u{31F0}'..='\u{31FF}' => kana += 1,
            '\u{AC00}'..='\u{D7AF}' | '\u{1100}'..='\u{11FF}' => hangul += 1,
            '\u{0400}'..='\u{04FF}' => cyrillic += 1,
            '\u{0600}'..='\u{06FF}' => arabic += 1,
            '\u{0E00}'..='\u{0E7F}' => thai += 1,
            c if c.is_alphabetic() => latin += 1,
            _ => {}
        }
    }

    if kana > 0 {
        return "ja".to_string();
    }
    if hangul > 0 {
        return "ko".to_string();
    }
    if han > 0 && han * 2 >= latin {
        return "zh-Hans".to_string();
    }
    if cyrillic > 0 && cyrillic >= latin {
        return "ru".to_string();
    }
    if arabic > 0 && arabic >= latin {
        return "ar".to_string();
    }
    if thai > 0 && thai >= latin {
        return "th".to_string();
    }
    if latin > 0 {
        return "en".to_string();
    }
    "auto".to_string()
}

fn lang_same_family(source: &str, target: &str) -> bool {
    let s = normalize_lang(source);
    let t = normalize_lang(target);
    if s == "auto" || t == "auto" {
        return false;
    }
    if s == t {
        return true;
    }
    // Simplified/Traditional Chinese share the Han script family for script-based detection
    // unless the user explicitly configured zh-Hans <-> zh-Hant as primary/secondary.
    s.starts_with("zh") && t.starts_with("zh")
}

/// Automatic target language resolution using the user's primary & secondary languages.
/// If the selected text is already in `primary_target`, translates into `secondary_target`;
/// otherwise translates into `primary_target`.
#[uniffi::export]
pub fn translate_resolve_target_lang(
    text: String,
    book_lang: Option<String>,
    primary_target: String,
    secondary_target: String,
) -> String {
    let primary = {
        let n = normalize_lang(&primary_target);
        if n == "auto" { "zh-Hans".to_string() } else { n }
    };
    let secondary = {
        let n = normalize_lang(&secondary_target);
        if n == "auto" || n == primary {
            if primary.starts_with("zh") {
                "en".to_string()
            } else {
                "zh-Hans".to_string()
            }
        } else {
            n
        }
    };

    let detected = translate_detect_source_lang(text);
    if detected != "auto" {
        if lang_same_family(&detected, &primary) {
            return secondary;
        }
        return primary;
    }

    if let Some(bl) = book_lang.as_deref() {
        let norm = normalize_lang(bl);
        if norm != "auto" && lang_same_family(&norm, &primary) {
            return secondary;
        }
    }
    primary
}

/// Chooses the default target language for a selected passage based on Unicode script composition
/// and the reader's interface language (kept for backward compatibility).
#[uniffi::export]
pub fn translate_detect_target_lang(
    text: String,
    book_lang: Option<String>,
    ui_chinese: bool,
    ui_traditional: bool,
) -> String {
    let primary = if ui_chinese {
        if ui_traditional { "zh-Hant" } else { "zh-Hans" }
    } else {
        "en"
    };
    let secondary = if ui_chinese { "en" } else if ui_traditional { "zh-Hant" } else { "zh-Hans" };

    // Preserve legacy non-Chinese UI behavior when reading an English book.
    if !ui_chinese {
        let detected = translate_detect_source_lang(text.clone());
        if detected == "en" {
            if let Some(bl) = book_lang.as_deref() {
                if normalize_lang(bl) == "en" {
                    return secondary.to_string();
                }
            }
            return "en".to_string();
        }
    }
    translate_resolve_target_lang(text, book_lang, primary.to_string(), secondary.to_string())
}

fn normalize_lang(raw: &str) -> String {
    let t = raw.trim().replace('_', "-").to_ascii_lowercase();
    if t.is_empty() || t == "auto" {
        return "auto".to_string();
    }
    if t == "zh" || t == "zh-cn" || t == "zh-sg" || t == "zh-hans" || t.starts_with("zh-hans-") {
        return "zh-Hans".to_string();
    }
    if t == "zh-tw" || t == "zh-hk" || t == "zh-mo" || t == "zh-hant" || t.starts_with("zh-hant-") {
        return "zh-Hant".to_string();
    }
    // Keep primary ISO subtag for other languages (e.g. en-us -> en, ja-jp -> ja).
    t.split('-').next().unwrap_or("auto").to_string()
}

fn short_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" | "zh-Hant" => "zh",
        other => other,
    }
}

fn google_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" => "zh-CN",
        "zh-Hant" => "zh-TW",
        other => other,
    }
}

fn lingva_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" => "zh",
        "zh-Hant" => "zh_HANT",
        other => other,
    }
}

fn tencent_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" => "zh",
        "zh-Hant" => "zh-TW",
        other => other,
    }
}

fn deepl_source_lang(canonical: &str) -> Option<String> {
    if canonical == "auto" {
        return None;
    }
    Some(match canonical {
        "zh-Hans" | "zh-Hant" => "ZH".to_string(),
        other => other.to_ascii_uppercase(),
    })
}

fn deepl_target_lang(canonical: &str) -> String {
    match canonical {
        "zh-Hans" => "ZH-HANS".to_string(),
        "zh-Hant" => "ZH-HANT".to_string(),
        "en" => "EN-US".to_string(),
        "pt" => "PT-PT".to_string(),
        other => other.to_ascii_uppercase(),
    }
}

fn bing_from_lang(canonical: &str) -> &str {
    match canonical {
        "auto" => "auto-detect",
        other => other,
    }
}

fn mymemory_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" | "lzh" => "zh-CN",
        "zh-Hant" => "zh-TW",
        other => other,
    }
}

fn volc_lang(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" | "lzh" => "zh",
        "zh-Hant" => "zh-Hant",
        other => other,
    }
}

fn baidu_lang(canonical: &str) -> &str {
    match canonical {
        "auto" => "auto",
        "zh-Hans" => "zh",
        "zh-Hant" => "cht",
        "ja" => "jp",
        "ko" => "kor",
        "fr" => "fra",
        "es" => "spa",
        "ar" => "ara",
        "vi" => "vie",
        "lzh" => "wyw",
        other => other,
    }
}

fn llm_lang_label(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" => "Simplified Chinese (简体中文)",
        "zh-Hant" => "Traditional Chinese (繁體中文)",
        "en" => "English",
        "ja" => "Japanese (日本語)",
        "ko" => "Korean (한국어)",
        "fr" => "French (Français)",
        "de" => "German (Deutsch)",
        "es" => "Spanish (Español)",
        "ru" => "Russian (Русский)",
        "pt" => "Portuguese (Português)",
        "it" => "Italian (Italiano)",
        "ar" => "Arabic (العربية)",
        "th" => "Thai (ไทย)",
        "vi" => "Vietnamese (Tiếng Việt)",
        "nl" => "Dutch (Nederlands)",
        "pl" => "Polish (Polski)",
        "tr" => "Turkish (Türkçe)",
        "lzh" => "Classical / Literary Chinese (文言文)",
        other => other,
    }
}

fn bilibili_lang_name(canonical: &str) -> &str {
    match canonical {
        "zh-Hans" => "简体中文",
        "zh-Hant" => "繁体中文",
        "en" => "英语",
        "ja" => "日语",
        "ko" => "韩语",
        "fr" => "法语",
        "de" => "德语",
        "es" => "西班牙语",
        "ru" => "俄语",
        "pt" => "葡萄牙语",
        "it" => "意大利语",
        "ar" => "阿拉伯语",
        "th" => "泰语",
        "vi" => "越南语",
        "nl" => "荷兰语",
        "pl" => "波兰语",
        "tr" => "土耳其语",
        "lzh" => "文言文",
        other => other,
    }
}

/// Pure-Rust RFC 1321 MD5 (used solely for Baidu Fanyi's documented API signature).
fn md5_hex(input: &[u8]) -> String {
    const S: [u32; 64] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ];
    const K: [u32; 64] = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
    ];
    let mut msg = input.to_vec();
    let bit_len = (input.len() as u64).wrapping_mul(8);
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_le_bytes());

    let (mut a0, mut b0, mut c0, mut d0) = (0x67452301u32, 0xefcdab89u32, 0x98badcfeu32, 0x10325476u32);
    for chunk in msg.chunks_exact(64) {
        let mut m = [0u32; 16];
        for (i, w) in m.iter_mut().enumerate() {
            *w = u32::from_le_bytes([
                chunk[i * 4],
                chunk[i * 4 + 1],
                chunk[i * 4 + 2],
                chunk[i * 4 + 3],
            ]);
        }
        let (mut a, mut b, mut c, mut d) = (a0, b0, c0, d0);
        for i in 0..64 {
            let (f, g) = match i {
                0..=15 => ((b & c) | ((!b) & d), i),
                16..=31 => ((d & b) | ((!d) & c), (5 * i + 1) % 16),
                32..=47 => (b ^ c ^ d, (3 * i + 5) % 16),
                _ => (c ^ (b | (!d)), (7 * i) % 16),
            };
            let temp = d;
            d = c;
            c = b;
            let sum = a.wrapping_add(f).wrapping_add(K[i]).wrapping_add(m[g]);
            b = b.wrapping_add(sum.rotate_left(S[i]));
            a = temp;
        }
        a0 = a0.wrapping_add(a);
        b0 = b0.wrapping_add(b);
        c0 = c0.wrapping_add(c);
        d0 = d0.wrapping_add(d);
    }
    let mut digest = [0u8; 16];
    digest[0..4].copy_from_slice(&a0.to_le_bytes());
    digest[4..8].copy_from_slice(&b0.to_le_bytes());
    digest[8..12].copy_from_slice(&c0.to_le_bytes());
    digest[12..16].copy_from_slice(&d0.to_le_bytes());
    hex_lower(&digest)
}

fn strip_think_blocks(raw: &str) -> String {
    let mut s = raw.trim().to_string();
    while let Some(start) = s.find("<think>") {
        if let Some(end_rel) = s[start..].find("</think>") {
            let end = start + end_rel + "</think>".len();
            s.replace_range(start..end, "");
        } else {
            break;
        }
    }
    s.trim().to_string()
}

#[allow(clippy::too_many_arguments)]
fn build_openai_translate_request(
    provider: &TranslateProviderConfig,
    credentials: &TranslateCredentials,
    texts: &[String],
    from: &str,
    to: &str,
    default_url: &str,
    default_model: &str,
    label_zh: &str,
    label_en: &str,
) -> Result<TranslateHttpRequest> {
    let api_key = credentials.api_key.trim();
    if api_key.is_empty() {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                &format!("请先填写 {label_zh} 的密钥"),
                &format!("{label_en} API key is required"),
            ),
        });
    }
    let url = if provider.endpoint.trim().is_empty() {
        default_url.to_string()
    } else {
        let u = validate_http_url(
            &provider.endpoint,
            &format!("{label_zh}接口地址"),
            &format!("{label_en} endpoint"),
        )?;
        if u.ends_with("/chat/completions") {
            u
        } else {
            format!("{}/chat/completions", u.trim_end_matches('/'))
        }
    };
    let model = {
        let m = provider.body_template.trim();
        if m.is_empty() { default_model } else { m }
    };
    let joined = texts.join("\n");
    let target_label = llm_lang_label(to);
    let source_clause = if from == "auto" {
        String::new()
    } else {
        format!(" from {}", llm_lang_label(from))
    };
    let line_clause = if texts.len() > 1 {
        format!(
            " Preserve the exact {} newline-separated lines with one translated line per input line.",
            texts.len()
        )
    } else {
        String::new()
    };
    let sys = format!(
        "You are a precise literary translator. Translate the user's text{source_clause} naturally and faithfully into {target_label}.{line_clause} Output ONLY the translation without explanations, notes, or markdown fences."
    );
    let body = serde_json::to_string(&json!({
        "model": model,
        "temperature": 0.2,
        "messages": [
            {"role": "system", "content": sys},
            {"role": "user", "content": joined}
        ]
    }))?;
    Ok(TranslateHttpRequest {
        method: "POST".to_string(),
        url,
        headers: vec![
            TranslateHeader {
                name: "Authorization".to_string(),
                value: format!("Bearer {api_key}"),
            },
            TranslateHeader {
                name: "Content-Type".to_string(),
                value: "application/json; charset=utf-8".to_string(),
            },
        ],
        body,
    })
}

fn validate_http_url(raw: &str, label_zh: &str, label_en: &str) -> Result<String> {
    let trimmed = raw.trim();
    let lower = trimmed.to_ascii_lowercase();
    if trimmed.is_empty() || (!lower.starts_with("https://") && !lower.starts_with("http://")) {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                &format!("{label_zh}必须以 https:// 或 http:// 开头"),
                &format!("{label_en} must start with https:// or http://"),
            ),
        });
    }
    if trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                &format!("{label_zh}不能包含空白或控制字符"),
                &format!("{label_en} cannot contain whitespace or control characters"),
            ),
        });
    }
    Ok(trimmed.to_string())
}

fn json_escape_inner(s: &str) -> String {
    let encoded = serde_json::to_string(s).unwrap_or_else(|_| "\"\"".to_string());
    if encoded.len() >= 2 && encoded.starts_with('"') && encoded.ends_with('"') {
        encoded[1..encoded.len() - 1].to_string()
    } else {
        encoded
    }
}

fn apply_placeholders(
    template: &str,
    text: &str,
    from: &str,
    to: &str,
    creds: &TranslateCredentials,
    url_encode_values: bool,
) -> String {
    let encode = |v: &str| {
        if url_encode_values {
            uri_encode(v, true)
        } else {
            json_escape_inner(v)
        }
    };
    let from_short = short_lang(from);
    let to_short = short_lang(to);
    let from_upper = if from == "auto" {
        "auto".to_string()
    } else {
        from_short.to_ascii_uppercase()
    };
    let to_upper = to_short.to_ascii_uppercase();

    // Single-pass placeholder substitution so literal tokens like `{{key}}` or `{{secret}}`
    // inside user-selected `text` are never re-expanded into credentials.
    let mut out = String::with_capacity(template.len() + text.len());
    let mut rest = template;
    while let Some(pos) = rest.find("{{") {
        out.push_str(&rest[..pos]);
        let after = &rest[pos + 2..];
        if let Some(end) = after.find("}}") {
            let name = &after[..end];
            let replacement = match name {
                "text" => Some(encode(text)),
                "from" => Some(encode(from)),
                "to" => Some(encode(to)),
                "from_short" => Some(encode(from_short)),
                "to_short" => Some(encode(to_short)),
                "from_upper" => Some(encode(&from_upper)),
                "to_upper" => Some(encode(&to_upper)),
                "key" => Some(encode(creds.api_key.trim())),
                "secret" => Some(encode(creds.api_secret.trim())),
                _ => None,
            };
            if let Some(val) = replacement {
                out.push_str(&val);
            } else {
                out.push_str(&rest[pos..pos + 2 + end + 2]);
            }
            rest = &after[end + 2..];
        } else {
            out.push_str(&rest[pos..]);
            rest = "";
            break;
        }
    }
    out.push_str(rest);
    out
}

fn resolve_timestamp(timestamp_secs: i64) -> Result<i64> {
    if timestamp_secs > 0 {
        return Ok(timestamp_secs);
    }
    Ok(SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| CoreError::Invalid {
            detail: crate::i18n::tr(
                "系统时间异常，请检查设备日期与时间设置",
                "Invalid system clock. Check your device date and time.",
            ),
        })?
        .as_secs() as i64)
}

fn provider_supports_target_lang(kind: TranslateProviderKind, canonical_to: &str) -> bool {
    match kind {
        TranslateProviderKind::MicrosoftEdge
        | TranslateProviderKind::GoogleFree
        | TranslateProviderKind::MyMemory
        | TranslateProviderKind::Lingva
        | TranslateProviderKind::VolcengineMt => canonical_to != "lzh",
        TranslateProviderKind::DeepLFree => !matches!(canonical_to, "lzh" | "th" | "vi"),
        TranslateProviderKind::TencentTmt => !matches!(canonical_to, "lzh" | "nl" | "pl"),
        TranslateProviderKind::BilibiliTranslate
        | TranslateProviderKind::BaiduFanyi
        | TranslateProviderKind::ZhipuFree
        | TranslateProviderKind::SiliconFlowFree
        | TranslateProviderKind::XiaomiMimo
        | TranslateProviderKind::CustomHttp => true,
    }
}

/// Builds a signed/formatted HTTP request for any supported translation provider.
#[uniffi::export]
pub fn translate_build_request(
    provider: TranslateProviderConfig,
    credentials: TranslateCredentials,
    texts: Vec<String>,
    source_lang: String,
    target_lang: String,
    timestamp_secs: i64,
) -> Result<TranslateHttpRequest> {
    if texts.is_empty() || texts.iter().all(|t| t.trim().is_empty()) {
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr("待翻译文本不能为空", "Text to translate cannot be empty"),
        });
    }
    let from = normalize_lang(&source_lang);
    let to = normalize_lang(&target_lang);
    let to = if to == "auto" { "zh-Hans".to_string() } else { to };
    if !provider_supports_target_lang(provider.kind, &to) {
        let lang_zh = bilibili_lang_name(&to);
        let lang_en = llm_lang_label(&to);
        return Err(CoreError::Invalid {
            detail: crate::i18n::tr(
                &format!("当前引擎不支持译为「{lang_zh}」，请切换其他引擎或选择「自动选择」"),
                &format!("This engine does not support translating to {lang_en}. Switch engines or use Auto."),
            ),
        });
    }

    match provider.kind {
        TranslateProviderKind::MicrosoftEdge => {
            let token = credentials.bearer_token.trim();
            if token.is_empty() {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr(
                        "缺少微软翻译访问凭证，请稍后重试",
                        "Microsoft Translate access credentials are missing. Try again later.",
                    ),
                });
            }
            // v2 Bing Web Translator session JSON (works directly in China & globally without API key).
            let custom_ep = provider.endpoint.trim();
            let use_bing_web = custom_ep.is_empty()
                || extract_url_host(custom_ep).is_some_and(|h| is_bing_host(&h));
            if use_bing_web && let Ok(session) = serde_json::from_str::<BingWebSession>(token) {
                let host = if !custom_ep.is_empty() {
                    extract_url_host(custom_ep)
                        .filter(|h| is_bing_host(h))
                        .unwrap_or(session.host)
                } else {
                    session.host
                };
                let joined = texts.join("\n");
                let url = format!(
                    "https://{host}/ttranslatev3?isVertical=1&IG={}&IID={}",
                    uri_encode(&session.ig, true),
                    uri_encode(&session.iid, true),
                );
                let body = format!(
                    "fromLang={}&to={}&text={}&token={}&key={}&tryFetchingGenderDebiasedTranslations=true",
                    uri_encode(bing_from_lang(&from), true),
                    uri_encode(&to, true),
                    uri_encode(&joined, true),
                    uri_encode(&session.token, true),
                    uri_encode(&session.key, true),
                );
                return Ok(TranslateHttpRequest {
                    method: "POST".to_string(),
                    url,
                    headers: vec![
                        TranslateHeader {
                            name: "Content-Type".to_string(),
                            value: "application/x-www-form-urlencoded; charset=utf-8".to_string(),
                        },
                        TranslateHeader {
                            name: "Referer".to_string(),
                            value: format!("https://{host}/translator"),
                        },
                        TranslateHeader {
                            name: "Origin".to_string(),
                            value: format!("https://{host}"),
                        },
                        TranslateHeader {
                            name: "User-Agent".to_string(),
                            value: EDGE_USER_AGENT.to_string(),
                        },
                    ],
                    body,
                });
            }

            // Legacy / custom Cognitive Translator mirror with Bearer JWT.
            let base = if custom_ep.is_empty() {
                "https://api-edge.cognitive.microsofttranslator.com".to_string()
            } else {
                validate_http_url(custom_ep, "微软翻译接口地址", "Microsoft Translate endpoint")?
                    .trim_end_matches('/')
                    .to_string()
            };
            let mut url = format!("{base}/translate?api-version=3.0&to={}", uri_encode(&to, true));
            if from != "auto" {
                url.push_str("&from=");
                url.push_str(&uri_encode(&from, true));
            }
            let payload: Vec<Value> = texts.iter().map(|t| json!({ "Text": t })).collect();
            let body = serde_json::to_string(&payload)?;
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url,
                headers: vec![
                    TranslateHeader {
                        name: "Authorization".to_string(),
                        value: format!("Bearer {token}"),
                    },
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: "application/json; charset=utf-8".to_string(),
                    },
                    TranslateHeader {
                        name: "User-Agent".to_string(),
                        value: EDGE_USER_AGENT.to_string(),
                    },
                ],
                body,
            })
        }

        TranslateProviderKind::MyMemory => {
            let base = if provider.endpoint.trim().is_empty() {
                DEFAULT_MYMEMORY_BASE.to_string()
            } else {
                validate_http_url(&provider.endpoint, "MyMemory 接口地址", "MyMemory endpoint")?
                    .trim_end_matches('/')
                    .to_string()
            };
            let joined = texts.join("\n");
            let detected_from = if from == "auto" {
                let d = translate_detect_source_lang(joined.clone());
                if d == "auto" {
                    if to == "en" { "zh-Hans".to_string() } else { "en".to_string() }
                } else {
                    d
                }
            } else {
                from.clone()
            };
            let sl = mymemory_lang(&detected_from);
            let tl = mymemory_lang(&to);
            let mut url = format!(
                "{base}/get?q={}&langpair={}",
                uri_encode(&joined, true),
                uri_encode(&format!("{sl}|{tl}"), true),
            );
            let email = credentials.api_key.trim();
            if !email.is_empty() {
                url.push_str("&de=");
                url.push_str(&uri_encode(email, true));
            }
            Ok(TranslateHttpRequest {
                method: "GET".to_string(),
                url,
                headers: vec![
                    TranslateHeader {
                        name: "Accept".to_string(),
                        value: "application/json".to_string(),
                    },
                    TranslateHeader {
                        name: "User-Agent".to_string(),
                        value: EDGE_USER_AGENT.to_string(),
                    },
                ],
                body: String::new(),
            })
        }

        TranslateProviderKind::BilibiliTranslate => {
            let url = if provider.endpoint.trim().is_empty() {
                DEFAULT_BILIBILI_TRANSLATE_URL.to_string()
            } else {
                let u = validate_http_url(&provider.endpoint, "bilibili 翻译接口地址", "Bilibili Translate endpoint")?;
                if u.ends_with("/chat/completions") {
                    u
                } else {
                    format!("{}/chat/completions", u.trim_end_matches('/'))
                }
            };
            let model = {
                let m = provider.body_template.trim();
                if m.is_empty() {
                    DEFAULT_BILIBILI_TRANSLATE_MODEL
                } else {
                    m
                }
            };
            let joined = texts.join("\n");
            let tgt = bilibili_lang_name(&to);
            let src_prefix = if from == "auto" {
                String::new()
            } else {
                bilibili_lang_name(&from).to_string()
            };
            let line_clause = if texts.len() > 1 {
                format!("，严格保持原有的 {} 行逐行对应", texts.len())
            } else {
                String::new()
            };
            let prompt = format!(
                "请将以下{src_prefix}文本翻译为{tgt}{line_clause}，直接输出翻译结果，不要进行任何解释。\n\n{joined}"
            );
            let body = serde_json::to_string(&json!({
                "model": model,
                "temperature": 0.0,
                "stream": false,
                "messages": [
                    {"role": "user", "content": prompt}
                ],
                "chat_template_kwargs": {
                    "enable_thinking": false
                }
            }))?;
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url,
                headers: vec![
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: "application/json; charset=utf-8".to_string(),
                    },
                    TranslateHeader {
                        name: "User-Agent".to_string(),
                        value: BILIBILI_USER_AGENT.to_string(),
                    },
                ],
                body,
            })
        }

        TranslateProviderKind::ZhipuFree => build_openai_translate_request(
            &provider,
            &credentials,
            &texts,
            &from,
            &to,
            DEFAULT_ZHIPU_URL,
            DEFAULT_ZHIPU_MODEL,
            "智谱 GLM",
            "Zhipu GLM",
        ),

        TranslateProviderKind::SiliconFlowFree => build_openai_translate_request(
            &provider,
            &credentials,
            &texts,
            &from,
            &to,
            DEFAULT_SILICONFLOW_URL,
            DEFAULT_SILICONFLOW_MODEL,
            "硅基流动",
            "SiliconFlow",
        ),

        TranslateProviderKind::XiaomiMimo => build_openai_translate_request(
            &provider,
            &credentials,
            &texts,
            &from,
            &to,
            DEFAULT_XIAOMI_MIMO_URL,
            DEFAULT_XIAOMI_MIMO_MODEL,
            "小米 MiMo",
            "Xiaomi MiMo",
        ),

        TranslateProviderKind::VolcengineMt => {
            let access_key = credentials.api_key.trim();
            let secret_key = credentials.api_secret.trim();
            if access_key.is_empty() || secret_key.is_empty() {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr(
                        "请先填写火山引擎 AccessKeyId 与 SecretAccessKey",
                        "Volcengine AccessKeyId and SecretAccessKey are required",
                    ),
                });
            }
            let ts = resolve_timestamp(timestamp_secs)?;
            let (ymd, amz_date) = format_amz_timestamps(ts);
            let mut obj = serde_json::Map::new();
            obj.insert("TargetLanguage".to_string(), json!(volc_lang(&to)));
            obj.insert("TextList".to_string(), json!(texts));
            if from != "auto" {
                obj.insert("SourceLanguage".to_string(), json!(volc_lang(&from)));
            }
            let payload = serde_json::to_string(&Value::Object(obj))?;
            let content_type = "application/json; charset=utf-8";
            let payload_hash = sha256_hex_slice(payload.as_bytes());
            let canonical_query = format!("Action=TranslateText&Version={VOLC_MT_VERSION}");
            let canonical_headers = format!(
                "content-type:{content_type}\nhost:{VOLC_MT_HOST}\nx-content-sha256:{payload_hash}\nx-date:{amz_date}\n"
            );
            let signed_headers = "content-type;host;x-content-sha256;x-date";
            let canonical_request = format!(
                "POST\n/\n{canonical_query}\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
            );
            let credential_scope = format!("{ymd}/{VOLC_MT_REGION}/{VOLC_MT_SERVICE}/request");
            let hashed_canonical = sha256_hex_slice(canonical_request.as_bytes());
            let string_to_sign =
                format!("HMAC-SHA256\n{amz_date}\n{credential_scope}\n{hashed_canonical}");
            let k_date = hmac_sha256(secret_key.as_bytes(), ymd.as_bytes());
            let k_region = hmac_sha256(&k_date, VOLC_MT_REGION.as_bytes());
            let k_service = hmac_sha256(&k_region, VOLC_MT_SERVICE.as_bytes());
            let k_signing = hmac_sha256(&k_service, b"request");
            let signature = hex_lower(&hmac_sha256(&k_signing, string_to_sign.as_bytes()));
            let authorization = format!(
                "HMAC-SHA256 Credential={access_key}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}"
            );
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url: format!("https://{VOLC_MT_HOST}/?{canonical_query}"),
                headers: vec![
                    TranslateHeader {
                        name: "Authorization".to_string(),
                        value: authorization,
                    },
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: content_type.to_string(),
                    },
                    TranslateHeader {
                        name: "Host".to_string(),
                        value: VOLC_MT_HOST.to_string(),
                    },
                    TranslateHeader {
                        name: "X-Content-Sha256".to_string(),
                        value: payload_hash,
                    },
                    TranslateHeader {
                        name: "X-Date".to_string(),
                        value: amz_date,
                    },
                ],
                body: payload,
            })
        }

        TranslateProviderKind::BaiduFanyi => {
            let app_id = credentials.api_key.trim();
            let secret = credentials.api_secret.trim();
            if app_id.is_empty() || secret.is_empty() {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr(
                        "请先填写百度翻译 APP ID 与密钥",
                        "Baidu Fanyi APP ID and Secret Key are required",
                    ),
                });
            }
            let ts = resolve_timestamp(timestamp_secs)?;
            let salt = ts.to_string();
            let joined = texts.join("\n");
            let sign_src = format!("{app_id}{joined}{salt}{secret}");
            let sign = md5_hex(sign_src.as_bytes());
            let url = if provider.endpoint.trim().is_empty() {
                BAIDU_FANYI_URL.to_string()
            } else {
                validate_http_url(&provider.endpoint, "百度翻译接口地址", "Baidu Fanyi endpoint")?
            };
            let body = format!(
                "q={}&from={}&to={}&appid={}&salt={}&sign={}",
                uri_encode(&joined, true),
                uri_encode(baidu_lang(&from), true),
                uri_encode(baidu_lang(&to), true),
                uri_encode(app_id, true),
                uri_encode(&salt, true),
                sign,
            );
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url,
                headers: vec![TranslateHeader {
                    name: "Content-Type".to_string(),
                    value: "application/x-www-form-urlencoded; charset=utf-8".to_string(),
                }],
                body,
            })
        }

        TranslateProviderKind::GoogleFree => {
            let base = if provider.endpoint.trim().is_empty() {
                DEFAULT_GOOGLE_BASE.to_string()
            } else {
                validate_http_url(&provider.endpoint, "Google 翻译接口地址", "Google Translate endpoint")?
                    .trim_end_matches('/')
                    .to_string()
            };
            let joined = texts.join("\n");
            let sl = google_lang(&from);
            let tl = google_lang(&to);
            let url = format!(
                "{base}/translate_a/single?client=gtx&sl={}&tl={}&dt=t&dt=bd&dt=rm&dj=1",
                uri_encode(sl, true),
                uri_encode(tl, true)
            );
            let body = format!("q={}", uri_encode(&joined, true));
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url,
                headers: vec![
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: "application/x-www-form-urlencoded; charset=utf-8".to_string(),
                    },
                    TranslateHeader {
                        name: "User-Agent".to_string(),
                        value: EDGE_USER_AGENT.to_string(),
                    },
                ],
                body,
            })
        }

        TranslateProviderKind::Lingva => {
            let base = if provider.endpoint.trim().is_empty() {
                DEFAULT_LINGVA_BASE.to_string()
            } else {
                validate_http_url(&provider.endpoint, "Lingva 接口地址", "Lingva endpoint")?
                    .trim_end_matches('/')
                    .to_string()
            };
            let joined = texts.join("\n");
            let sl = lingva_lang(&from);
            let tl = lingva_lang(&to);
            let url = format!(
                "{base}/api/v1/{}/{}/{}",
                uri_encode(sl, true),
                uri_encode(tl, true),
                uri_encode(&joined, true)
            );
            Ok(TranslateHttpRequest {
                method: "GET".to_string(),
                url,
                headers: vec![TranslateHeader {
                    name: "Accept".to_string(),
                    value: "application/json".to_string(),
                }],
                body: String::new(),
            })
        }

        TranslateProviderKind::TencentTmt => {
            let secret_id = credentials.api_key.trim();
            let secret_key = credentials.api_secret.trim();
            if secret_id.is_empty() || secret_key.is_empty() {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr(
                        "请先填写腾讯云 SecretId 与 SecretKey",
                        "Tencent Cloud SecretId and SecretKey are required",
                    ),
                });
            }
            let region = {
                let ep = provider.endpoint.trim();
                if ep.is_empty() || ep.contains("://") {
                    DEFAULT_TENCENT_REGION.to_string()
                } else {
                    ep.to_string()
                }
            };
            let is_batch = texts.len() > 1;
            let action = if is_batch { "TextTranslateBatch" } else { "TextTranslate" };
            let sl = tencent_lang(&from);
            let tl = tencent_lang(&to);
            let payload_val = if is_batch {
                json!({
                    "SourceTextList": texts,
                    "Source": sl,
                    "Target": tl,
                    "ProjectId": 0
                })
            } else {
                json!({
                    "SourceText": texts[0],
                    "Source": sl,
                    "Target": tl,
                    "ProjectId": 0
                })
            };
            let payload = serde_json::to_string(&payload_val)?;
            let ts = resolve_timestamp(timestamp_secs)?;
            let date = format_utc_date_ymd(ts);
            let content_type = "application/json; charset=utf-8";
            let action_lower = action.to_ascii_lowercase();
            let canonical_headers = format!(
                "content-type:{content_type}\nhost:{TENCENT_TMT_HOST}\nx-tc-action:{action_lower}\n"
            );
            let signed_headers = "content-type;host;x-tc-action";
            let hashed_payload = sha256_hex_slice(payload.as_bytes());
            let canonical_request =
                format!("POST\n/\n\n{canonical_headers}\n{signed_headers}\n{hashed_payload}");
            let credential_scope = format!("{date}/tmt/tc3_request");
            let hashed_canonical = sha256_hex_slice(canonical_request.as_bytes());
            let string_to_sign =
                format!("TC3-HMAC-SHA256\n{ts}\n{credential_scope}\n{hashed_canonical}");

            let mut k_secret = Vec::with_capacity(3 + secret_key.len());
            k_secret.extend_from_slice(b"TC3");
            k_secret.extend_from_slice(secret_key.as_bytes());
            let secret_date = hmac_sha256(&k_secret, date.as_bytes());
            let secret_service = hmac_sha256(&secret_date, b"tmt");
            let secret_signing = hmac_sha256(&secret_service, b"tc3_request");
            let signature = hex_lower(&hmac_sha256(&secret_signing, string_to_sign.as_bytes()));
            let authorization = format!(
                "TC3-HMAC-SHA256 Credential={secret_id}/{credential_scope}, SignedHeaders={signed_headers}, Signature={signature}"
            );

            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url: format!("https://{TENCENT_TMT_HOST}/"),
                headers: vec![
                    TranslateHeader {
                        name: "Authorization".to_string(),
                        value: authorization,
                    },
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: content_type.to_string(),
                    },
                    TranslateHeader {
                        name: "Host".to_string(),
                        value: TENCENT_TMT_HOST.to_string(),
                    },
                    TranslateHeader {
                        name: "X-TC-Action".to_string(),
                        value: action.to_string(),
                    },
                    TranslateHeader {
                        name: "X-TC-Timestamp".to_string(),
                        value: ts.to_string(),
                    },
                    TranslateHeader {
                        name: "X-TC-Version".to_string(),
                        value: TENCENT_TMT_VERSION.to_string(),
                    },
                    TranslateHeader {
                        name: "X-TC-Region".to_string(),
                        value: region,
                    },
                ],
                body: payload,
            })
        }

        TranslateProviderKind::DeepLFree => {
            let api_key = credentials.api_key.trim();
            if api_key.is_empty() {
                return Err(CoreError::Invalid {
                    detail: crate::i18n::tr("请先填写 DeepL 的密钥", "DeepL API key is required"),
                });
            }
            let url = if provider.endpoint.trim().is_empty() {
                if api_key.ends_with(":fx") {
                    "https://api-free.deepl.com/v2/translate".to_string()
                } else {
                    "https://api.deepl.com/v2/translate".to_string()
                }
            } else {
                let u = validate_http_url(&provider.endpoint, "DeepL 接口地址", "DeepL endpoint")?;
                if u.ends_with("/v2/translate") {
                    u
                } else {
                    format!("{}/v2/translate", u.trim_end_matches('/'))
                }
            };
            let mut obj = serde_json::Map::new();
            obj.insert("text".to_string(), json!(texts));
            obj.insert("target_lang".to_string(), json!(deepl_target_lang(&to)));
            if let Some(src) = deepl_source_lang(&from) {
                obj.insert("source_lang".to_string(), json!(src));
            }
            let body = serde_json::to_string(&Value::Object(obj))?;
            Ok(TranslateHttpRequest {
                method: "POST".to_string(),
                url,
                headers: vec![
                    TranslateHeader {
                        name: "Authorization".to_string(),
                        value: format!("DeepL-Auth-Key {api_key}"),
                    },
                    TranslateHeader {
                        name: "Content-Type".to_string(),
                        value: "application/json; charset=utf-8".to_string(),
                    },
                ],
                body,
            })
        }

        TranslateProviderKind::CustomHttp => {
            let raw_endpoint = validate_http_url(&provider.endpoint, "自定义翻译接口地址", "Custom translation endpoint")?;
            let method = {
                let m = provider.http_method.trim().to_ascii_uppercase();
                if m.is_empty() {
                    "POST".to_string()
                } else if m == "GET" || m == "POST" {
                    m
                } else {
                    return Err(CoreError::Invalid {
                        detail: crate::i18n::tr(
                            "请求方式仅支持 GET 或 POST",
                            "Only GET and POST HTTP methods are supported",
                        ),
                    });
                }
            };
            let joined = texts.join("\n");
            let url = apply_placeholders(&raw_endpoint, &joined, &from, &to, &credentials, true);

            let mut headers = Vec::new();
            let mut has_content_type = false;
            let mut is_form_encoded = false;
            let hj = provider.headers_json.trim();
            if !hj.is_empty() {
                let map: BTreeMap<String, String> = serde_json::from_str(hj).map_err(|_| {
                    CoreError::Invalid {
                        detail: crate::i18n::tr(
                            "自定义请求头格式有误，请输入合法的 JSON 键值对",
                            "Invalid custom headers. Enter a valid JSON object of key-value pairs.",
                        ),
                    }
                })?;
                for (k, v) in map {
                    let rendered = v
                        .replace("{{key}}", credentials.api_key.trim())
                        .replace("{{secret}}", credentials.api_secret.trim());
                    if k.eq_ignore_ascii_case("content-type") {
                        has_content_type = true;
                        if rendered.to_ascii_lowercase().contains("x-www-form-urlencoded") {
                            is_form_encoded = true;
                        }
                    }
                    headers.push(TranslateHeader {
                        name: k,
                        value: rendered,
                    });
                }
            }
            if method == "POST" && !has_content_type {
                headers.push(TranslateHeader {
                    name: "Content-Type".to_string(),
                    value: "application/json; charset=utf-8".to_string(),
                });
            }
            let body = if method == "GET" {
                String::new()
            } else {
                let tpl = provider.body_template.trim();
                if tpl.is_empty() {
                    serde_json::to_string(&json!({
                        "text": joined,
                        "source_lang": from,
                        "target_lang": to,
                    }))?
                } else {
                    apply_placeholders(tpl, &joined, &from, &to, &credentials, is_form_encoded)
                }
            };
            Ok(TranslateHttpRequest {
                method,
                url,
                headers,
                body,
            })
        }
    }
}

fn error_result(
    kind: TranslateErrorKind,
    code: Option<String>,
    message: Option<String>,
) -> TranslateParseResult {
    TranslateParseResult {
        ok: false,
        translations: Vec::new(),
        detected_lang: None,
        phonetic: None,
        dict: Vec::new(),
        error_kind: Some(kind),
        error_code: code,
        error_message: message,
    }
}

fn classify_http_status(status: u16) -> TranslateErrorKind {
    match status {
        401 | 403 => TranslateErrorKind::AuthFailed,
        402 | 456 => TranslateErrorKind::QuotaExceeded,
        429 => TranslateErrorKind::RateLimited,
        400 | 404 | 422 => TranslateErrorKind::BadRequest,
        500..=599 => TranslateErrorKind::ServerError,
        _ => TranslateErrorKind::HttpStatus,
    }
}

fn extract_raw_error_message(body: &str) -> (Option<String>, Option<String>) {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return (None, None);
    }
    if let Ok(v) = serde_json::from_str::<Value>(trimmed) {
        // Microsoft: {"error": {"code": 401000, "message": "..."}}
        if let Some(err) = v.get("error").and_then(Value::as_object) {
            let code = err.get("code").map(|c| match c {
                Value::String(s) => s.clone(),
                other => other.to_string(),
            });
            let msg = err.get("message").and_then(Value::as_str).map(str::to_string);
            return (code, msg);
        }
        // Lingva / generic: {"error": "..."}
        if let Some(msg) = v.get("error").and_then(Value::as_str) {
            return (None, Some(msg.to_string()));
        }
        // DeepL / generic: {"message": "..."}
        if let Some(msg) = v.get("message").and_then(Value::as_str) {
            let code = v.get("code").map(|c| match c {
                Value::String(s) => s.clone(),
                other => other.to_string(),
            });
            return (code, Some(msg.to_string()));
        }
        // Tencent TMT: {"Response": {"Error": {"Code": "...", "Message": "..."}}}
        if let Some(err) = v
            .get("Response")
            .and_then(|r| r.get("Error"))
            .and_then(Value::as_object)
        {
            let code = err.get("Code").and_then(Value::as_str).map(str::to_string);
            let msg = err.get("Message").and_then(Value::as_str).map(str::to_string);
            return (code, msg);
        }
        // Volcengine Translate: {"ResponseMetadata": {"Error": {"Code": "...", "Message": "..."}}}
        if let Some(err) = v
            .get("ResponseMetadata")
            .and_then(|r| r.get("Error"))
            .and_then(Value::as_object)
        {
            let code = err.get("Code").and_then(Value::as_str).map(str::to_string);
            let msg = err.get("Message").and_then(Value::as_str).map(str::to_string);
            return (code, msg);
        }
        // Bing Web v3: {"statusCode": 400, "errorMessage": "..."}
        if let Some(sc) = v.get("statusCode").and_then(Value::as_i64) {
            let msg = v.get("errorMessage").and_then(Value::as_str).map(str::to_string);
            return (Some(sc.to_string()), msg);
        }
    }
    // Never surface raw HTML/XML error pages (e.g. Google HTTP 429 "<html><head><title>Sorry...</title>")
    // to users; let the structured HTTP status / TranslateErrorKind message speak cleanly instead.
    let probe: String = trimmed.chars().take(32).collect::<String>().to_ascii_lowercase();
    if probe.starts_with("<!doctype")
        || probe.starts_with("<html")
        || probe.starts_with("<head")
        || probe.starts_with("<body")
        || probe.starts_with("<?xml")
    {
        return (None, None);
    }
    let snippet: String = trimmed.chars().take(240).collect();
    (None, Some(snippet))
}

fn classify_tencent_code(code: &str) -> TranslateErrorKind {
    if code.starts_with("AuthFailure") {
        TranslateErrorKind::AuthFailed
    } else if code.starts_with("RequestLimitExceeded") {
        TranslateErrorKind::RateLimited
    } else if code.starts_with("LimitExceeded")
        || matches!(
            code,
            "FailedOperation.NoFreeAmount"
                | "FailedOperation.ServiceIsolate"
                | "FailedOperation.UserNotRegistered"
        )
    {
        TranslateErrorKind::QuotaExceeded
    } else if matches!(
        code,
        "UnsupportedOperation.UnsupportedSourceLanguage"
            | "UnsupportedOperation.UnsupportedTargetLanguage"
            | "UnsupportedOperation.UnSupportedTargetLanguage"
            | "UnsupportedOperation.UnsupportedLanguage"
    ) {
        TranslateErrorKind::UnsupportedLanguage
    } else if code.starts_with("InvalidParameter") || code == "MissingParameter" {
        TranslateErrorKind::BadRequest
    } else if code.starts_with("InternalError") {
        TranslateErrorKind::ServerError
    } else {
        TranslateErrorKind::HttpStatus
    }
}

fn classify_ms_code(code_num: i64, status: u16) -> TranslateErrorKind {
    match code_num {
        205 | 401 | 403 | 401000..=401999 | 403000..=403999 => TranslateErrorKind::AuthFailed,
        400035 | 400036 => TranslateErrorKind::UnsupportedLanguage,
        429 | 429000..=429999 => TranslateErrorKind::RateLimited,
        400000..=400999 => TranslateErrorKind::BadRequest,
        500000..=599999 => TranslateErrorKind::ServerError,
        _ => classify_http_status(status),
    }
}

fn classify_baidu_code(code: &str) -> TranslateErrorKind {
    match code {
        "52003" | "54001" | "58000" | "90107" => TranslateErrorKind::AuthFailed,
        "54003" | "54005" => TranslateErrorKind::RateLimited,
        "54004" => TranslateErrorKind::QuotaExceeded,
        "58001" => TranslateErrorKind::UnsupportedLanguage,
        "52001" | "52002" => TranslateErrorKind::ServerError,
        "54000" | "58002" => TranslateErrorKind::BadRequest,
        _ => TranslateErrorKind::HttpStatus,
    }
}

fn classify_volc_code(code: &str, status: u16) -> TranslateErrorKind {
    match code {
        "SignatureDoesNotMatch" | "InvalidAccessKey" | "Unauthorized" | "AccessDenied" => {
            TranslateErrorKind::AuthFailed
        }
        "TooManyRequests" | "RateLimitExceeded" => TranslateErrorKind::RateLimited,
        "AccountOverdue" | "QuotaExceeded" | "InsufficientBalance" => {
            TranslateErrorKind::QuotaExceeded
        }
        "UnsupportedLanguage" | "InvalidLanguage" => TranslateErrorKind::UnsupportedLanguage,
        _ => classify_http_status(status),
    }
}

#[derive(Debug)]
enum PathStep<'a> {
    Field(&'a str),
    Index(usize),
    Wildcard,
}

fn parse_json_path(path: &str) -> Vec<PathStep<'_>> {
    let mut s = path.trim();
    if let Some(rest) = s.strip_prefix('$') {
        s = rest;
    }
    if let Some(rest) = s.strip_prefix('.') {
        s = rest;
    }
    let mut steps = Vec::new();
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'.' {
            i += 1;
            continue;
        }
        if bytes[i] == b'[' {
            if let Some(end_rel) = s[i + 1..].find(']') {
                let inner = s[i + 1..i + 1 + end_rel].trim();
                if inner == "*" {
                    steps.push(PathStep::Wildcard);
                } else if let Ok(idx) = inner.parse::<usize>() {
                    steps.push(PathStep::Index(idx));
                } else {
                    let unquoted = inner.trim_matches(|c| c == '\'' || c == '"');
                    if !unquoted.is_empty() {
                        steps.push(PathStep::Field(unquoted));
                    }
                }
                i = i + 1 + end_rel + 1;
                continue;
            }
            break;
        }
        let start = i;
        while i < bytes.len() && bytes[i] != b'.' && bytes[i] != b'[' {
            i += 1;
        }
        let seg = &s[start..i];
        if !seg.is_empty() {
            steps.push(PathStep::Field(seg));
        }
    }
    steps
}

fn eval_json_path<'a>(root: &'a Value, steps: &[PathStep<'_>]) -> Vec<&'a Value> {
    let mut current = vec![root];
    for step in steps {
        let mut next = Vec::new();
        for val in current {
            match step {
                PathStep::Field(k) => {
                    if let Some(child) = val.get(*k) {
                        next.push(child);
                    }
                }
                PathStep::Index(idx) => {
                    if let Some(arr) = val.as_array()
                        && let Some(child) = arr.get(*idx)
                    {
                        next.push(child);
                    }
                }
                PathStep::Wildcard => {
                    if let Some(arr) = val.as_array() {
                        next.extend(arr.iter());
                    }
                }
            }
        }
        current = next;
        if current.is_empty() {
            break;
        }
    }
    current
}

fn split_if_needed(text: String, expected_count: u32) -> Vec<String> {
    if expected_count <= 1 {
        return vec![text];
    }
    let expected = expected_count as usize;
    let lines: Vec<String> = text.split('\n').map(str::to_string).collect();
    if lines.len() == expected {
        return lines;
    }
    // LLM-backed web translators (e.g. Bing Web v3) sometimes insert blank lines between
    // translated paragraphs; recover cleanly when the non-empty paragraph count matches.
    let non_empty: Vec<String> = lines
        .into_iter()
        .map(|l| l.trim().to_string())
        .filter(|l| !l.is_empty())
        .collect();
    if non_empty.len() == expected {
        non_empty
    } else {
        vec![text]
    }
}

/// Parses a translation HTTP response into structured translated text, optional dictionary/phonetic
/// metadata, or a structured `TranslateErrorKind` (derived only from HTTP status and documented error codes).
#[uniffi::export]
pub fn translate_parse_response(
    kind: TranslateProviderKind,
    result_json_path: String,
    status_code: u16,
    body: String,
    expected_count: u32,
) -> TranslateParseResult {
    let expected = expected_count.max(1) as usize;

    // Non-2xx handling with structured provider error code support.
    if !(200..300).contains(&status_code) {
        let (code, msg) = extract_raw_error_message(&body);
        let err_kind = match kind {
            TranslateProviderKind::MicrosoftEdge => code
                .as_deref()
                .and_then(|c| c.parse::<i64>().ok())
                .map(|n| classify_ms_code(n, status_code))
                .unwrap_or_else(|| classify_http_status(status_code)),
            TranslateProviderKind::TencentTmt => code
                .as_deref()
                .map(classify_tencent_code)
                .unwrap_or_else(|| classify_http_status(status_code)),
            TranslateProviderKind::VolcengineMt => code
                .as_deref()
                .map(|c| classify_volc_code(c, status_code))
                .unwrap_or_else(|| classify_http_status(status_code)),
            TranslateProviderKind::BaiduFanyi => code
                .as_deref()
                .map(classify_baidu_code)
                .unwrap_or_else(|| classify_http_status(status_code)),
            TranslateProviderKind::BilibiliTranslate if status_code == 412 => {
                TranslateErrorKind::RateLimited
            }
            _ => classify_http_status(status_code),
        };
        return error_result(err_kind, code, msg);
    }

    match kind {
        TranslateProviderKind::MicrosoftEdge => {
            // Bing Web returns empty body or HTTP 200 error JSON when session token expires.
            if body.trim().is_empty() {
                return error_result(TranslateErrorKind::AuthFailed, None, None);
            }
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(err) = v.get("error").and_then(Value::as_object) {
                let code_num = err.get("code").and_then(Value::as_i64);
                let code = err.get("code").map(|c| c.to_string());
                let msg = err.get("message").and_then(Value::as_str).map(str::to_string);
                let err_kind = code_num
                    .map(|n| classify_ms_code(n, status_code))
                    .unwrap_or(TranslateErrorKind::HttpStatus);
                return error_result(err_kind, code, msg);
            }
            // Bing Web v3 structured error object: {"statusCode": 205/400/429, "errorMessage": "..."}
            if let Some(obj) = v.as_object() {
                if obj.get("ShowCaptcha").and_then(Value::as_bool) == Some(true) {
                    return error_result(
                        TranslateErrorKind::RateLimited,
                        Some("ShowCaptcha".into()),
                        None,
                    );
                }
                if let Some(sc) = obj.get("statusCode").and_then(Value::as_i64) {
                    let msg = obj
                        .get("errorMessage")
                        .and_then(Value::as_str)
                        .map(str::to_string);
                    return error_result(classify_ms_code(sc, status_code), Some(sc.to_string()), msg);
                }
            }
            let Some(arr) = v.as_array() else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let mut translations = Vec::with_capacity(arr.len());
            let mut detected_lang = None;
            let mut phonetic = None;
            for item in arr {
                if detected_lang.is_none() {
                    detected_lang = item
                        .get("detectedLanguage")
                        .and_then(|d| d.get("language"))
                        .and_then(Value::as_str)
                        .map(str::to_string);
                }
                if phonetic.is_none() {
                    phonetic = item
                        .get("inputTransliteration")
                        .and_then(Value::as_str)
                        .filter(|s| !s.trim().is_empty())
                        .map(str::to_string);
                }
                if let Some(first_tr) = item
                    .get("translations")
                    .and_then(Value::as_array)
                    .and_then(|a| a.first())
                {
                    if let Some(t) = first_tr.get("text").and_then(Value::as_str) {
                        translations.push(t.to_string());
                    }
                    if phonetic.is_none() {
                        phonetic = first_tr
                            .get("transliteration")
                            .and_then(|tr| tr.get("text"))
                            .and_then(Value::as_str)
                            .filter(|s| !s.trim().is_empty())
                            .map(str::to_string);
                    }
                }
            }
            if translations.len() == 1 && expected > 1 {
                translations = split_if_needed(translations.remove(0), expected_count);
            }
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::MyMemory => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if v.get("quotaFinished").and_then(Value::as_bool) == Some(true) {
                let msg = v.get("responseDetails").and_then(Value::as_str).map(str::to_string);
                return error_result(TranslateErrorKind::QuotaExceeded, Some("quotaFinished".into()), msg);
            }
            let resp_status = v
                .get("responseStatus")
                .and_then(|s| s.as_i64().or_else(|| s.as_str().and_then(|x| x.parse::<i64>().ok())))
                .unwrap_or(200);
            if !(200..300).contains(&resp_status) {
                let msg = v
                    .get("responseDetails")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                    .map(str::to_string);
                let ek = match resp_status {
                    429 => TranslateErrorKind::RateLimited,
                    403 => TranslateErrorKind::QuotaExceeded,
                    _ => classify_http_status(resp_status.clamp(0, 65535) as u16),
                };
                return error_result(ek, Some(resp_status.to_string()), msg);
            }
            let Some(tr) = v
                .get("responseData")
                .and_then(|d| d.get("translatedText"))
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
            else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let translations = split_if_needed(tr.to_string(), expected_count);
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang: None,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::BilibiliTranslate
        | TranslateProviderKind::ZhipuFree
        | TranslateProviderKind::SiliconFlowFree
        | TranslateProviderKind::XiaomiMimo => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(err) = v.get("error").and_then(Value::as_object) {
                let code = err.get("code").map(|c| match c {
                    Value::String(s) => s.clone(),
                    other => other.to_string(),
                });
                let msg = err.get("message").and_then(Value::as_str).map(str::to_string);
                return error_result(classify_http_status(status_code), code, msg);
            }
            let Some(raw) = v
                .get("choices")
                .and_then(Value::as_array)
                .and_then(|a| a.first())
                .and_then(|c| c.get("message"))
                .and_then(|m| m.get("content"))
                .and_then(Value::as_str)
            else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let cleaned = strip_think_blocks(raw);
            if cleaned.is_empty() {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            let translations = split_if_needed(cleaned, expected_count);
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang: None,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::VolcengineMt => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(err) = v
                .get("ResponseMetadata")
                .and_then(|m| m.get("Error"))
                .and_then(Value::as_object)
            {
                let code = err.get("Code").and_then(Value::as_str).map(str::to_string);
                let msg = err.get("Message").and_then(Value::as_str).map(str::to_string);
                let ek = code
                    .as_deref()
                    .map(|c| classify_volc_code(c, status_code))
                    .unwrap_or_else(|| classify_http_status(status_code));
                return error_result(ek, code, msg);
            }
            let Some(arr) = v.get("TranslationList").and_then(Value::as_array) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let mut translations = Vec::with_capacity(arr.len());
            let mut detected_lang = None;
            for item in arr {
                if detected_lang.is_none() {
                    detected_lang = item
                        .get("DetectedSourceLanguage")
                        .and_then(Value::as_str)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string);
                }
                if let Some(t) = item.get("Translation").and_then(Value::as_str) {
                    translations.push(t.to_string());
                }
            }
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::BaiduFanyi => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(code_val) = v.get("error_code") {
                let code = match code_val {
                    Value::String(s) => s.clone(),
                    other => other.to_string(),
                };
                if code != "52000" && !code.is_empty() {
                    let msg = v.get("error_msg").and_then(Value::as_str).map(str::to_string);
                    return error_result(classify_baidu_code(&code), Some(code), msg);
                }
            }
            let Some(arr) = v.get("trans_result").and_then(Value::as_array) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let detected_lang = v.get("from").and_then(Value::as_str).map(str::to_string);
            let lines: Vec<String> = arr
                .iter()
                .filter_map(|item| item.get("dst").and_then(Value::as_str).map(str::to_string))
                .collect();
            let translations = if expected == 1 {
                let joined = lines.join("\n");
                if joined.is_empty() { Vec::new() } else { vec![joined] }
            } else {
                lines
            };
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::GoogleFree => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let mut out = String::new();
            let mut detected_lang = None;
            let mut phonetic = None;
            let mut dict = Vec::new();

            if let Some(obj) = v.as_object() {
                // `dj=1` JSON object format
                if let Some(sentences) = obj.get("sentences").and_then(Value::as_array) {
                    for s in sentences {
                        if let Some(tr) = s.get("trans").and_then(Value::as_str) {
                            out.push_str(tr);
                        }
                        if phonetic.is_none() {
                            phonetic = s
                                .get("src_translit")
                                .and_then(Value::as_str)
                                .filter(|p| !p.trim().is_empty())
                                .map(str::to_string);
                        }
                    }
                }
                detected_lang = obj.get("src").and_then(Value::as_str).map(str::to_string);
                if let Some(d_arr) = obj.get("dict").and_then(Value::as_array) {
                    for entry in d_arr {
                        let pos = entry.get("pos").and_then(Value::as_str).unwrap_or_default().to_string();
                        let terms: Vec<String> = entry
                            .get("terms")
                            .and_then(Value::as_array)
                            .map(|a| {
                                a.iter()
                                    .filter_map(Value::as_str)
                                    .take(8)
                                    .map(str::to_string)
                                    .collect()
                            })
                            .unwrap_or_default();
                        if !terms.is_empty() {
                            dict.push(TranslateDictSense { pos, terms });
                        }
                    }
                }
            } else if let Some(arr) = v.as_array() {
                // Classic nested array format (custom mirror without dj=1)
                if let Some(segs) = arr.first().and_then(Value::as_array) {
                    for seg in segs {
                        if let Some(tr) = seg.as_array().and_then(|a| a.first()).and_then(Value::as_str) {
                            out.push_str(tr);
                        }
                    }
                }
                detected_lang = arr.get(2).and_then(Value::as_str).map(str::to_string);
                if let Some(d_arr) = arr.get(1).and_then(Value::as_array) {
                    for entry in d_arr {
                        if let Some(ea) = entry.as_array() {
                            let pos = ea.first().and_then(Value::as_str).unwrap_or_default().to_string();
                            let terms: Vec<String> = ea
                                .get(1)
                                .and_then(Value::as_array)
                                .map(|a| {
                                    a.iter()
                                        .filter_map(Value::as_str)
                                        .take(8)
                                        .map(str::to_string)
                                        .collect()
                                })
                                .unwrap_or_default();
                            if !terms.is_empty() {
                                dict.push(TranslateDictSense { pos, terms });
                            }
                        }
                    }
                }
            }

            if out.trim().is_empty() {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            let translations = split_if_needed(out, expected_count);
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic,
                dict,
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::Lingva => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(err) = v.get("error").and_then(Value::as_str) {
                return error_result(TranslateErrorKind::BadRequest, None, Some(err.to_string()));
            }
            let Some(tr) = v.get("translation").and_then(Value::as_str) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let detected_lang = v
                .get("info")
                .and_then(|i| i.get("detectedSource"))
                .and_then(Value::as_str)
                .map(str::to_string);
            let phonetic = v
                .get("info")
                .and_then(|i| i.get("pronunciation"))
                .and_then(|p| p.get("query"))
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
                .map(str::to_string);
            let mut dict = Vec::new();
            if let Some(extras) = v
                .get("info")
                .and_then(|i| i.get("extraTranslations"))
                .and_then(Value::as_array)
            {
                for entry in extras {
                    let pos = entry.get("type").and_then(Value::as_str).unwrap_or_default().to_string();
                    let terms: Vec<String> = entry
                        .get("list")
                        .and_then(Value::as_array)
                        .map(|list| {
                            list.iter()
                                .filter_map(|item| item.get("word").and_then(Value::as_str))
                                .take(8)
                                .map(str::to_string)
                                .collect()
                        })
                        .unwrap_or_default();
                    if !terms.is_empty() {
                        dict.push(TranslateDictSense { pos, terms });
                    }
                }
            }
            let translations = split_if_needed(tr.to_string(), expected_count);
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic,
                dict,
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::TencentTmt => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let Some(resp) = v.get("Response") else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            if let Some(err) = resp.get("Error").and_then(Value::as_object) {
                let code = err.get("Code").and_then(Value::as_str).map(str::to_string);
                let msg = err.get("Message").and_then(Value::as_str).map(str::to_string);
                let err_kind = code
                    .as_deref()
                    .map(classify_tencent_code)
                    .unwrap_or(TranslateErrorKind::HttpStatus);
                return error_result(err_kind, code, msg);
            }
            let detected_lang = resp.get("Source").and_then(Value::as_str).map(str::to_string);
            let translations: Vec<String> = if let Some(list) = resp.get("TargetTextList").and_then(Value::as_array) {
                list.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_string)
                    .collect()
            } else if let Some(single) = resp.get("TargetText").and_then(Value::as_str) {
                vec![single.to_string()]
            } else {
                Vec::new()
            };
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::DeepLFree => {
            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let Some(arr) = v.get("translations").and_then(Value::as_array) else {
                let (code, msg) = extract_raw_error_message(&body);
                return error_result(TranslateErrorKind::InvalidResponse, code, msg);
            };
            let mut translations = Vec::with_capacity(arr.len());
            let mut detected_lang = None;
            for item in arr {
                if detected_lang.is_none() {
                    detected_lang = item
                        .get("detected_source_language")
                        .and_then(Value::as_str)
                        .map(|s| s.to_ascii_lowercase());
                }
                if let Some(t) = item.get("text").and_then(Value::as_str) {
                    translations.push(t.to_string());
                }
            }
            if translations.len() < expected {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }

        TranslateProviderKind::CustomHttp => {
            let path = result_json_path.trim();
            if path.is_empty() {
                let trimmed = body.trim();
                let raw_text = if let Ok(Value::String(s)) = serde_json::from_str::<Value>(trimmed) {
                    s
                } else if !trimmed.is_empty() {
                    trimmed.to_string()
                } else {
                    return error_result(TranslateErrorKind::InvalidResponse, None, None);
                };
                let translations = split_if_needed(raw_text, expected_count);
                if translations.len() < expected {
                    return error_result(TranslateErrorKind::InvalidResponse, None, None);
                }
                return TranslateParseResult {
                    ok: true,
                    translations,
                    detected_lang: None,
                    phonetic: None,
                    dict: Vec::new(),
                    error_kind: None,
                    error_code: None,
                    error_message: None,
                };
            }

            let Ok(v) = serde_json::from_str::<Value>(&body) else {
                return error_result(TranslateErrorKind::InvalidResponse, None, None);
            };
            let steps = parse_json_path(path);
            let matches = eval_json_path(&v, &steps);
            let mut translations = Vec::new();
            for m in matches {
                match m {
                    Value::String(s) => translations.push(s.clone()),
                    Value::Array(arr) => {
                        for item in arr {
                            if let Some(s) = item.as_str() {
                                translations.push(s.to_string());
                            }
                        }
                    }
                    _ => {}
                }
            }
            if translations.len() == 1 && expected > 1 {
                translations = split_if_needed(translations.remove(0), expected_count);
            }
            if translations.len() < expected {
                let (code, msg) = extract_raw_error_message(&body);
                return error_result(TranslateErrorKind::InvalidResponse, code, msg);
            }
            TranslateParseResult {
                ok: true,
                translations,
                detected_lang: None,
                phonetic: None,
                dict: Vec::new(),
                error_kind: None,
                error_code: None,
                error_message: None,
            }
        }
    }
}

// ---------------------------------------------------------------------------
// CRDT register persistence (`settings/translate_provider/<id>`)
// ---------------------------------------------------------------------------

fn read_provider(id: &str, f: &BTreeMap<String, Value>) -> Option<(f64, TranslateProviderConfig)> {
    if f.get("deleted") == Some(&json!(true)) {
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
    let kind = f
        .get("kind")
        .cloned()
        .and_then(|v| serde_json::from_value::<TranslateProviderKind>(v).ok())?;
    let enabled = f.get("enabled").and_then(Value::as_bool).unwrap_or(true);
    let endpoint = f
        .get("endpoint")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let http_method = f
        .get("httpMethod")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let headers_json = f
        .get("headersJson")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let body_template = f
        .get("bodyTemplate")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let result_json_path = f
        .get("resultJsonPath")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let order = f.get("order").and_then(Value::as_f64).unwrap_or(0.0);

    Some((
        order,
        TranslateProviderConfig {
            id: id.to_string(),
            name,
            kind,
            enabled,
            endpoint,
            http_method,
            headers_json,
            body_template,
            result_json_path,
        },
    ))
}

fn ensure_seeded(store: &mut Store) -> Result<()> {
    if !store.entities(ENTITY_PREFIX)?.is_empty() {
        return Ok(());
    }
    for (idx, p) in default_providers().into_iter().enumerate() {
        store.set_fields(
            &format!("{ENTITY_PREFIX}{}", p.id),
            &[
                ("name", json!(p.name)),
                ("kind", json!(p.kind)),
                ("enabled", json!(p.enabled)),
                ("endpoint", json!(p.endpoint)),
                ("httpMethod", json!(p.http_method)),
                ("headersJson", json!(p.headers_json)),
                ("bodyTemplate", json!(p.body_template)),
                ("resultJsonPath", json!(p.result_json_path)),
                ("order", json!((idx + 1) as f64)),
                ("deleted", json!(false)),
            ],
        )?;
    }
    Ok(())
}

fn next_provider_order(store: &Store) -> Result<f64> {
    let max_order = store
        .entities(ENTITY_PREFIX)?
        .into_iter()
        .filter_map(|(entity, fields)| {
            let id = entity.strip_prefix(ENTITY_PREFIX)?;
            read_provider(id, &fields).map(|(o, _)| o)
        })
        .fold(0.0_f64, f64::max);
    Ok(max_order + 1.0)
}

fn live_providers(store: &StoreReader) -> Result<Vec<TranslateProviderConfig>> {
    let entities = store.entities(ENTITY_PREFIX)?;
    if entities.is_empty() {
        return Ok(default_providers());
    }
    let mut out: Vec<(f64, TranslateProviderConfig)> = entities
        .into_iter()
        .filter_map(|(entity, fields)| {
            let id = entity.strip_prefix(ENTITY_PREFIX)?;
            read_provider(id, &fields)
        })
        .collect();
    out.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.id.cmp(&b.1.id)));
    Ok(out.into_iter().map(|(_, p)| p).collect())
}

#[uniffi::export]
impl YuyueCore {
    /// Synced preferred & secondary target language settings.
    pub fn translate_language_prefs(
        &self,
        ui_chinese: bool,
        ui_traditional: bool,
    ) -> Result<TranslateLanguagePrefs> {
        let store = self.read_store()?;
        let fields = store.fields(PREFS_ENTITY)?;
        let default_primary = if ui_chinese {
            if ui_traditional { "zh-Hant" } else { "zh-Hans" }
        } else {
            "en"
        };
        let primary = fields
            .get("primaryTarget")
            .and_then(Value::as_str)
            .map(normalize_lang)
            .filter(|s| s != "auto")
            .unwrap_or_else(|| default_primary.to_string());
        let default_secondary = if primary.starts_with("zh") {
            "en"
        } else if ui_traditional {
            "zh-Hant"
        } else {
            "zh-Hans"
        };
        let secondary = fields
            .get("secondaryTarget")
            .and_then(Value::as_str)
            .map(normalize_lang)
            .filter(|s| s != "auto" && s != &primary)
            .unwrap_or_else(|| default_secondary.to_string());
        Ok(TranslateLanguagePrefs {
            primary_target: primary,
            secondary_target: secondary,
        })
    }

    /// Saves preferred & secondary target language preferences (synced via Settings).
    pub fn set_translate_language_prefs(
        &self,
        prefs: TranslateLanguagePrefs,
    ) -> Result<TranslateLanguagePrefs> {
        let primary = {
            let n = normalize_lang(&prefs.primary_target);
            if n == "auto" { "zh-Hans".to_string() } else { n }
        };
        let secondary = {
            let n = normalize_lang(&prefs.secondary_target);
            if n == "auto" || n == primary {
                if primary.starts_with("zh") {
                    "en".to_string()
                } else {
                    "zh-Hans".to_string()
                }
            } else {
                n
            }
        };
        let mut store = lock(&self.store);
        store.set_fields(
            PREFS_ENTITY,
            &[
                ("primaryTarget", json!(primary)),
                ("secondaryTarget", json!(secondary)),
            ],
        )?;
        Ok(TranslateLanguagePrefs {
            primary_target: primary,
            secondary_target: secondary,
        })
    }

    /// Configured translation providers in user-defined priority order.
    pub fn translate_providers(&self) -> Result<Vec<TranslateProviderConfig>> {
        let store = self.read_store()?;
        live_providers(&store)
    }

    /// Creates (empty `id`) or updates a translation provider configuration (without secrets).
    pub fn save_translate_provider(
        &self,
        provider: TranslateProviderConfig,
    ) -> Result<TranslateProviderConfig> {
        let name: String = provider
            .name
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ")
            .chars()
            .take(32)
            .collect();
        if name.is_empty() {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr("翻译引擎名称不能为空", "Translation provider name cannot be empty"),
            });
        }
        let endpoint = provider.endpoint.trim().to_string();
        if provider.kind == TranslateProviderKind::CustomHttp {
            validate_http_url(&endpoint, "自定义翻译接口地址", "Custom translation endpoint")?;
            let hj = provider.headers_json.trim();
            if !hj.is_empty() {
                let _: BTreeMap<String, String> = serde_json::from_str(hj).map_err(|_| {
                    CoreError::Invalid {
                        detail: crate::i18n::tr(
                            "自定义请求头格式有误，请输入合法的 JSON 键值对",
                            "Invalid custom headers. Enter a valid JSON object of key-value pairs.",
                        ),
                    }
                })?;
            }
        } else if !endpoint.is_empty() {
            if provider.kind == TranslateProviderKind::TencentTmt {
                if !endpoint.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_')) {
                    return Err(CoreError::Invalid {
                        detail: crate::i18n::tr(
                            "腾讯云地域代码格式有误，仅支持字母、数字、短横线或下划线",
                            "Invalid Tencent Cloud region. Use only letters, digits, hyphens, or underscores.",
                        ),
                    });
                }
            } else {
                validate_http_url(&endpoint, "翻译接口地址", "Translation endpoint")?;
            }
        }

        let http_method = provider.http_method.trim().to_ascii_uppercase();
        if !http_method.is_empty() && http_method != "GET" && http_method != "POST" {
            return Err(CoreError::Invalid {
                detail: crate::i18n::tr(
                    "请求方式仅支持 GET 或 POST",
                    "Only GET and POST HTTP methods are supported",
                ),
            });
        }

        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;

        let existing_id = provider.id.trim();
        let (id, is_new) = if existing_id.is_empty() {
            (new_hex_id(), true)
        } else {
            check_slug_id(existing_id, "translate_provider")?;
            let existing = store.fields(&format!("{ENTITY_PREFIX}{existing_id}"))?;
            let is_live = read_provider(existing_id, &existing).is_some();
            (existing_id.to_string(), !is_live)
        };

        let mut fields = vec![
            ("name", json!(name)),
            ("kind", json!(provider.kind)),
            ("enabled", json!(provider.enabled)),
            ("endpoint", json!(endpoint)),
            ("httpMethod", json!(http_method)),
            ("headersJson", json!(provider.headers_json.trim())),
            ("bodyTemplate", json!(provider.body_template.trim())),
            ("resultJsonPath", json!(provider.result_json_path.trim())),
            ("deleted", json!(false)),
        ];
        if is_new {
            fields.push(("order", json!(next_provider_order(&store)?)));
        }
        store.set_fields(&format!("{ENTITY_PREFIX}{id}"), &fields)?;

        let stored = store.fields(&format!("{ENTITY_PREFIX}{id}"))?;
        read_provider(&id, &stored)
            .map(|(_, p)| p)
            .ok_or_else(|| CoreError::not_found("translate_provider"))
    }

    /// Deletes a translation provider (tombstoned so removal syncs across devices).
    pub fn remove_translate_provider(&self, id: String) -> Result<()> {
        check_slug_id(&id, "translate_provider")?;
        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;
        store.set(&format!("{ENTITY_PREFIX}{id}"), "deleted", json!(true))
    }

    /// Persists the priority/display order of translation providers by ID list.
    pub fn order_translate_providers(&self, ids: Vec<String>) -> Result<()> {
        let mut store = lock(&self.store);
        ensure_seeded(&mut store)?;
        let current = live_providers(&store)?;
        let mut rank = 1.0f64;
        let mut placed = BTreeSet::new();
        let mut pending: Vec<(String, Value)> = Vec::new();
        for id in ids {
            if check_slug_id(&id, "translate_provider").is_ok()
                && current.iter().any(|p| p.id == id)
                && placed.insert(id.clone())
            {
                pending.push((format!("{ENTITY_PREFIX}{id}"), json!(rank)));
                rank += 1.0;
            }
        }
        for p in current {
            if placed.insert(p.id.clone()) {
                pending.push((format!("{ENTITY_PREFIX}{}", p.id), json!(rank)));
                rank += 1.0;
            }
        }
        if !pending.is_empty() {
            let writes: Vec<(&str, &str, Value)> = pending.iter().map(|(e, v)| (e.as_str(), "order", v.clone())).collect();
            store.set_many(&writes)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn empty_provider(kind: TranslateProviderKind) -> TranslateProviderConfig {
        TranslateProviderConfig {
            id: "test".into(),
            name: "Test".into(),
            kind,
            enabled: true,
            endpoint: String::new(),
            http_method: String::new(),
            headers_json: String::new(),
            body_template: String::new(),
            result_json_path: String::new(),
        }
    }

    #[test]
    fn edge_auth_and_batch_request_and_response() {
        let auth = translate_edge_auth_request();
        assert_eq!(auth.method, "GET");
        assert_eq!(auth.url, "https://www.bing.com/translator");

        // Parse Bing Web Translator HTML session (cn.bing.com redirect)
        let fake_html = r#"<html><script>var _G={IG:"ABC123IG"};var params_AbusePreventionHelper = [1797062648162,"tok_xyz-99",3600000];</script><div data-iid="translator.5023"></div></html>"#;
        let session_json = translate_parse_edge_auth_response(
            fake_html.into(),
            "https://cn.bing.com/translator".into(),
        )
        .unwrap();
        let bing_req = translate_build_request(
            empty_provider(TranslateProviderKind::MicrosoftEdge),
            TranslateCredentials {
                bearer_token: session_json,
                ..Default::default()
            },
            vec!["Hello".into(), "World".into()],
            "auto".into(),
            "zh-Hans".into(),
            1_700_000_000,
        )
        .unwrap();
        assert_eq!(bing_req.method, "POST");
        assert_eq!(
            bing_req.url,
            "https://cn.bing.com/ttranslatev3?isVertical=1&IG=ABC123IG&IID=translator.5023"
        );
        assert!(bing_req.body.contains("fromLang=auto-detect"));
        assert!(bing_req.body.contains("to=zh-Hans"));
        assert!(bing_req.body.split('&').any(|kv| kv == "token=tok_xyz-99"));
        assert!(bing_req.body.split('&').any(|kv| kv == "key=1797062648162"));

        // Bing Web multi-line response + transliteration
        let bing_body = r#"[{"translations":[{"text":"你好\n世界","to":"zh-Hans","transliteration":{"text":"Nǐ hǎo\nShìjiè","script":"Latn"}}],"usedLLM":true,"detectedLanguage":{"language":"en"}}]"#;
        let parsed_bing = translate_parse_response(
            TranslateProviderKind::MicrosoftEdge,
            String::new(),
            200,
            bing_body.into(),
            2,
        );
        assert!(parsed_bing.ok);
        assert_eq!(parsed_bing.translations, vec!["你好", "世界"]);
        assert_eq!(parsed_bing.detected_lang.as_deref(), Some("en"));
        assert_eq!(parsed_bing.phonetic.as_deref(), Some("Nǐ hǎo\nShìjiè"));

        // Bing Web expired session (statusCode 205 or empty body -> AuthFailed for auto-refresh)
        let expired = translate_parse_response(
            TranslateProviderKind::MicrosoftEdge,
            String::new(),
            200,
            r#"{"statusCode":205,"errorMessage":"Token expired"}"#.into(),
            1,
        );
        assert!(!expired.ok);
        assert_eq!(expired.error_kind, Some(TranslateErrorKind::AuthFailed));

        // Legacy custom Cognitive mirror with raw JWT remains supported
        let legacy_jwt = translate_parse_edge_auth_response("aaa.bbb.ccc".into(), String::new()).unwrap();
        assert_eq!(legacy_jwt, "aaa.bbb.ccc");
        let req = translate_build_request(
            empty_provider(TranslateProviderKind::MicrosoftEdge),
            TranslateCredentials {
                bearer_token: legacy_jwt,
                ..Default::default()
            },
            vec!["Hello".into(), "World".into()],
            "auto".into(),
            "zh-Hans".into(),
            1_700_000_000,
        )
        .unwrap();
        assert_eq!(req.method, "POST");
        assert!(req.url.contains("to=zh-Hans"));
        assert!(!req.url.contains("from="));
        assert!(req.headers.iter().any(|h| h.name == "Authorization" && h.value == "Bearer aaa.bbb.ccc"));

        let body = r#"[{"detectedLanguage":{"language":"en","score":1.0},"translations":[{"text":"你好","to":"zh-Hans"}]},{"detectedLanguage":{"language":"en","score":1.0},"translations":[{"text":"世界","to":"zh-Hans"}]}]"#;
        let parsed = translate_parse_response(TranslateProviderKind::MicrosoftEdge, String::new(), 200, body.into(), 2);
        assert!(parsed.ok);
        assert_eq!(parsed.translations, vec!["你好", "世界"]);
        assert_eq!(parsed.detected_lang.as_deref(), Some("en"));
    }

    #[test]
    fn mymemory_baidu_volcengine_and_free_llm_providers() {
        // RFC 1321 MD5 test vectors
        assert_eq!(md5_hex(b""), "d41d8cd98f00b204e9800998ecf8427e");
        assert_eq!(md5_hex(b"abc"), "900150983cd24fb0d6963f7d28e17f72");

        // MyMemory auto source script detection + parsing
        let mm_req = translate_build_request(
            empty_provider(TranslateProviderKind::MyMemory),
            TranslateCredentials::default(),
            vec!["是因为它第一次".into()],
            "auto".into(),
            "en".into(),
            0,
        )
        .unwrap();
        assert_eq!(mm_req.method, "GET");
        assert!(mm_req.url.contains("langpair=zh-CN%7Cen"));
        let mm_ok = translate_parse_response(
            TranslateProviderKind::MyMemory,
            String::new(),
            200,
            r#"{"responseData":{"translatedText":"Because it is the first time"},"quotaFinished":false,"responseStatus":200}"#.into(),
            1,
        );
        assert!(mm_ok.ok);
        assert_eq!(mm_ok.translations, vec!["Because it is the first time"]);
        let mm_quota = translate_parse_response(
            TranslateProviderKind::MyMemory,
            String::new(),
            200,
            r#"{"quotaFinished":true,"responseDetails":"MYMEMORY WARNING","responseStatus":429}"#.into(),
            1,
        );
        assert_eq!(mm_quota.error_kind, Some(TranslateErrorKind::QuotaExceeded));

        // Baidu Fanyi MD5 signing & error code classification
        let bd_req = translate_build_request(
            empty_provider(TranslateProviderKind::BaiduFanyi),
            TranslateCredentials {
                api_key: "2015063000000001".into(),
                api_secret: "12345678".into(),
                ..Default::default()
            },
            vec!["apple".into()],
            "en".into(),
            "zh-Hans".into(),
            1_435_660_288,
        )
        .unwrap();
        assert!(bd_req.body.contains("sign=f89f9594663708c1605f3d736d01d2d4"));
        let bd_err = translate_parse_response(
            TranslateProviderKind::BaiduFanyi,
            String::new(),
            200,
            r#"{"error_code":"54004","error_msg":"Account balance is insufficient"}"#.into(),
            1,
        );
        assert_eq!(bd_err.error_kind, Some(TranslateErrorKind::QuotaExceeded));

        // Volcengine SigV4 signing & batch parsing
        let vc_req = translate_build_request(
            empty_provider(TranslateProviderKind::VolcengineMt),
            TranslateCredentials {
                api_key: "AKLTtest".into(),
                api_secret: "SKtest".into(),
                ..Default::default()
            },
            vec!["Hello".into(), "World".into()],
            "auto".into(),
            "zh-Hans".into(),
            1_700_000_000,
        )
        .unwrap();
        assert_eq!(vc_req.url, "https://translate.volcengineapi.com/?Action=TranslateText&Version=2020-06-01");
        assert!(vc_req.headers.iter().any(|h| h.name == "Authorization" && h.value.starts_with("HMAC-SHA256 Credential=AKLTtest/20231114/cn-north-1/translate/request")));
        let vc_ok = translate_parse_response(
            TranslateProviderKind::VolcengineMt,
            String::new(),
            200,
            r#"{"TranslationList":[{"Translation":"你好","DetectedSourceLanguage":"en"},{"Translation":"世界","DetectedSourceLanguage":"en"}]}"#.into(),
            2,
        );
        assert!(vc_ok.ok);
        assert_eq!(vc_ok.translations, vec!["你好", "世界"]);

        // Free / limited-free LLM translation (Bilibili / Zhipu / SiliconFlow / Xiaomi MiMo) + <think> stripping
        let bili_req = translate_build_request(
            empty_provider(TranslateProviderKind::BilibiliTranslate),
            TranslateCredentials::default(),
            vec!["Hello world".into()],
            "en".into(),
            "zh-Hans".into(),
            0,
        )
        .unwrap();
        assert_eq!(bili_req.method, "POST");
        assert_eq!(bili_req.url, "https://index-translate.bilibili.com/v1/chat/completions");
        assert!(bili_req.headers.iter().any(|h| h.name == "User-Agent" && h.value == "Index-Translate-Client/1.0"));
        let bili_body: Value = serde_json::from_str(&bili_req.body).unwrap();
        assert_eq!(bili_body["model"], "Index-Translate-35B-A3B");
        assert_eq!(bili_body["chat_template_kwargs"]["enable_thinking"], false);
        assert_eq!(bili_body["stream"], false);
        assert!(bili_body["messages"][0]["content"].as_str().unwrap().contains("请将以下英语文本翻译为简体中文"));

        // Custom model + custom proxy endpoint override on BilibiliTranslate
        let mut bili_custom = empty_provider(TranslateProviderKind::BilibiliTranslate);
        bili_custom.endpoint = "http://127.0.0.1:8080/v1".into();
        bili_custom.body_template = "Index-Translate-9B".into();
        let bili_custom_req = translate_build_request(
            bili_custom,
            TranslateCredentials::default(),
            vec!["Hello".into(), "World".into()],
            "auto".into(),
            "zh-Hant".into(),
            0,
        )
        .unwrap();
        assert_eq!(bili_custom_req.url, "http://127.0.0.1:8080/v1/chat/completions");
        let bili_custom_body: Value = serde_json::from_str(&bili_custom_req.body).unwrap();
        assert_eq!(bili_custom_body["model"], "Index-Translate-9B");
        assert!(bili_custom_body["messages"][0]["content"].as_str().unwrap().contains("繁体中文"));

        let bili_ok = translate_parse_response(
            TranslateProviderKind::BilibiliTranslate,
            String::new(),
            200,
            r#"{"choices":[{"message":{"content":"<think>draft</think>\n你好，世界"}}]}"#.into(),
            1,
        );
        assert!(bili_ok.ok);
        assert_eq!(bili_ok.translations, vec!["你好，世界"]);

        let bili_waf = translate_parse_response(
            TranslateProviderKind::BilibiliTranslate,
            String::new(),
            412,
            r#"{"message":"request blocked"}"#.into(),
            1,
        );
        assert!(!bili_waf.ok);
        assert_eq!(bili_waf.error_kind, Some(TranslateErrorKind::RateLimited));
        assert_eq!(bili_waf.error_message.as_deref(), Some("request blocked"));

        let mimo_req = translate_build_request(
            empty_provider(TranslateProviderKind::XiaomiMimo),
            TranslateCredentials { api_key: "sk-mimo".into(), ..Default::default() },
            vec!["Inner conflict".into()],
            "en".into(),
            "zh-Hans".into(),
            0,
        )
        .unwrap();
        assert_eq!(mimo_req.url, "https://api.xiaomimimo.com/v1/chat/completions");
        assert!(mimo_req.body.contains("\"model\":\"mimo-v2-flash\""));
        let llm_res = translate_parse_response(
            TranslateProviderKind::XiaomiMimo,
            String::new(),
            200,
            r#"{"choices":[{"message":{"content":"<think>reasoning</think>\n内心的冲突"}}]}"#.into(),
            1,
        );
        assert!(llm_res.ok);
        assert_eq!(llm_res.translations, vec!["内心的冲突"]);

        // Typed pricing metadata badges
        assert_eq!(translate_provider_pricing(TranslateProviderKind::MicrosoftEdge).tier, TranslatePricingTier::FreeNoKey);
        assert_eq!(translate_provider_pricing(TranslateProviderKind::BilibiliTranslate).tier, TranslatePricingTier::FreeNoKey);
        assert!(!translate_provider_pricing(TranslateProviderKind::BilibiliTranslate).needs_key);
        assert_eq!(translate_provider_pricing(TranslateProviderKind::BilibiliTranslate).default_model, "Index-Translate-35B-A3B");
        assert_eq!(translate_provider_pricing(TranslateProviderKind::ZhipuFree).tier, TranslatePricingTier::OfficialFree);
        assert_eq!(translate_provider_pricing(TranslateProviderKind::XiaomiMimo).tier, TranslatePricingTier::LimitedFree);
        assert_eq!(translate_provider_pricing(TranslateProviderKind::VolcengineMt).tier, TranslatePricingTier::FreeQuota);
    }

    #[test]
    fn google_dj1_and_classic_array_parsing() {
        let dj1 = r#"{"sentences":[{"trans":"短暂的","orig":"ephemeral"},{"src_translit":"əˈfem(ə)rəl"}],"src":"en","dict":[{"pos":"adjective","terms":["短暂的","朝生暮死的"]}]}"#;
        let res = translate_parse_response(TranslateProviderKind::GoogleFree, String::new(), 200, dj1.into(), 1);
        assert!(res.ok);
        assert_eq!(res.translations, vec!["短暂的"]);
        assert_eq!(res.detected_lang.as_deref(), Some("en"));
        assert_eq!(res.phonetic.as_deref(), Some("əˈfem(ə)rəl"));
        assert_eq!(res.dict.len(), 1);
        assert_eq!(res.dict[0].pos, "adjective");

        let classic = r#"[[["你好","hello",null,null,1]],[["exclamation",["你好","喂"]]],"en"]"#;
        let res2 = translate_parse_response(TranslateProviderKind::GoogleFree, String::new(), 200, classic.into(), 1);
        assert!(res2.ok);
        assert_eq!(res2.translations, vec!["你好"]);
        assert_eq!(res2.dict[0].terms, vec!["你好", "喂"]);
    }

    #[test]
    fn tencent_tmt_tc3_signing_and_error_code_classification() {
        let req = translate_build_request(
            empty_provider(TranslateProviderKind::TencentTmt),
            TranslateCredentials {
                api_key: "AKIDtest123".into(),
                api_secret: "SecretKey456".into(),
                ..Default::default()
            },
            vec!["Hello world".into()],
            "auto".into(),
            "zh-Hans".into(),
            1_700_000_000, // 2023-11-14 UTC
        )
        .unwrap();
        assert_eq!(req.method, "POST");
        assert_eq!(req.url, "https://tmt.tencentcloudapi.com/");
        let auth = req
            .headers
            .iter()
            .find(|h| h.name == "Authorization")
            .unwrap()
            .value
            .clone();
        assert!(auth.starts_with("TC3-HMAC-SHA256 Credential=AKIDtest123/2023-11-14/tmt/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature="));
        assert_eq!(auth.split("Signature=").nth(1).unwrap().len(), 64);

        // Structured Tencent error code classification (HTTP 200 with Error payload)
        let err_body = r#"{"Response":{"Error":{"Code":"FailedOperation.NoFreeAmount","Message":"Monthly free quota exhausted"},"RequestId":"abc"}}"#;
        let parsed = translate_parse_response(TranslateProviderKind::TencentTmt, String::new(), 200, err_body.into(), 1);
        assert!(!parsed.ok);
        assert_eq!(parsed.error_kind, Some(TranslateErrorKind::QuotaExceeded));
        assert_eq!(parsed.error_code.as_deref(), Some("FailedOperation.NoFreeAmount"));
        assert_eq!(parsed.error_message.as_deref(), Some("Monthly free quota exhausted"));

        // Batch success
        let ok_body = r#"{"Response":{"Source":"en","Target":"zh","TargetTextList":["你好","世界"],"RequestId":"def"}}"#;
        let parsed_ok = translate_parse_response(TranslateProviderKind::TencentTmt, String::new(), 200, ok_body.into(), 2);
        assert!(parsed_ok.ok);
        assert_eq!(parsed_ok.translations, vec!["你好", "世界"]);
    }

    #[test]
    fn deepl_auto_free_endpoint_and_456_quota() {
        let free_req = translate_build_request(
            empty_provider(TranslateProviderKind::DeepLFree),
            TranslateCredentials {
                api_key: "key-abc:fx".into(),
                ..Default::default()
            },
            vec!["Hello".into()],
            "auto".into(),
            "zh-Hans".into(),
            0,
        )
        .unwrap();
        assert_eq!(free_req.url, "https://api-free.deepl.com/v2/translate");

        let pro_req = translate_build_request(
            empty_provider(TranslateProviderKind::DeepLFree),
            TranslateCredentials {
                api_key: "key-pro-xyz".into(),
                ..Default::default()
            },
            vec!["Hello".into()],
            "en".into(),
            "zh-Hant".into(),
            0,
        )
        .unwrap();
        assert_eq!(pro_req.url, "https://api.deepl.com/v2/translate");
        assert!(pro_req.body.contains("\"source_lang\":\"EN\""));
        assert!(pro_req.body.contains("\"target_lang\":\"ZH-HANT\""));

        let quota = translate_parse_response(
            TranslateProviderKind::DeepLFree,
            String::new(),
            456,
            r#"{"message":"Quota exceeded"}"#.into(),
            1,
        );
        assert!(!quota.ok);
        assert_eq!(quota.error_kind, Some(TranslateErrorKind::QuotaExceeded));
    }

    #[test]
    fn custom_http_json_escaping_and_jsonpath() {
        let provider = TranslateProviderConfig {
            id: "deeplx".into(),
            name: "DeepLX".into(),
            kind: TranslateProviderKind::CustomHttp,
            enabled: true,
            endpoint: "https://deeplx.example.com/translate".into(),
            http_method: "POST".into(),
            headers_json: r#"{"Authorization":"Bearer {{key}}"}"#.into(),
            body_template: r#"{"text":"{{text}}","source_lang":"{{from_upper}}","target_lang":"{{to_upper}}"}"#.into(),
            result_json_path: "$.data".into(),
        };
        let req = translate_build_request(
            provider,
            TranslateCredentials {
                api_key: "tok123".into(),
                api_secret: "sec456".into(),
                ..Default::default()
            },
            vec!["He said \"hi\" {{key}} {{secret}}\nnow".into()],
            "auto".into(),
            "zh-Hans".into(),
            0,
        )
        .unwrap();
        // Body must parse as valid JSON with escaped quotes/newline AND must never leak {{key}}/{{secret}}!
        let parsed_body: Value = serde_json::from_str(&req.body).unwrap();
        assert_eq!(parsed_body["text"], "He said \"hi\" {{key}} {{secret}}\nnow");
        assert!(!req.body.contains("tok123"));
        assert!(!req.body.contains("sec456"));
        assert_eq!(parsed_body["source_lang"], "auto");
        assert_eq!(parsed_body["target_lang"], "ZH");
        assert!(req.headers.iter().any(|h| h.name == "Authorization" && h.value == "Bearer tok123"));

        // Plaintext CustomHttp (empty JSONPath) must reject batch count mismatch.
        let batch_mismatch = translate_parse_response(
            TranslateProviderKind::CustomHttp,
            String::new(),
            200,
            "only one line".into(),
            2,
        );
        assert!(!batch_mismatch.ok);

        let res = translate_parse_response(
            TranslateProviderKind::CustomHttp,
            "$.data".into(),
            200,
            r#"{"code":200,"data":"他说“嗨”\n现在"}"#.into(),
            1,
        );
        assert!(res.ok);
        assert_eq!(res.translations, vec!["他说“嗨”\n现在"]);

        // Nested array index + wildcard JSONPath
        let res2 = translate_parse_response(
            TranslateProviderKind::CustomHttp,
            "$.translations[*].text".into(),
            200,
            r#"{"translations":[{"text":"一"},{"text":"二"}]}"#.into(),
            2,
        );
        assert!(res2.ok);
        assert_eq!(res2.translations, vec!["一", "二"]);
    }

    #[test]
    fn target_lang_detection_handles_scripts() {
        assert_eq!(translate_detect_target_lang("ephemeral".into(), Some("en".into()), true, false), "zh-Hans");
        assert_eq!(translate_detect_target_lang("ephemeral".into(), Some("en".into()), true, true), "zh-Hant");
        assert_eq!(translate_detect_target_lang("格物致知".into(), Some("zh".into()), true, false), "en");
        assert_eq!(translate_detect_target_lang("日本語の小説".into(), Some("ja".into()), true, false), "zh-Hans");
        assert_eq!(translate_detect_target_lang("한국어".into(), Some("ko".into()), false, false), "en");

        // Automatic primary / secondary target resolution
        assert_eq!(
            translate_resolve_target_lang("是因为它第一次".into(), None, "zh-Hans".into(), "ja".into()),
            "ja"
        );
        assert_eq!(
            translate_resolve_target_lang("The inner conflict".into(), None, "zh-Hans".into(), "ja".into()),
            "zh-Hans"
        );
        assert_eq!(
            translate_resolve_target_lang("Bonjour le monde".into(), None, "zh-Hant".into(), "en".into()),
            "zh-Hant"
        );
        assert!(translate_supported_languages().len() >= 18);
    }

    #[test]
    fn provider_persistence_and_ordering() {
        let dir = std::env::temp_dir().join(format!("yuyue-translate-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let core = YuyueCore::open(dir.to_string_lossy().into_owned(), "Mac".into(), "macos".into()).unwrap();

        let defaults = core.translate_providers().unwrap();
        assert_eq!(defaults.len(), 5);
        assert_eq!(defaults[0].id, "microsoft_edge");
        assert!(defaults[0].enabled);
        assert_eq!(defaults[1].id, "google_free");
        assert!(defaults[1].enabled);
        assert_eq!(defaults[2].id, "bilibili_translate");
        assert!(defaults[2].enabled);
        assert_eq!(defaults[3].id, "mymemory");
        assert!(!defaults[3].enabled);
        assert_eq!(defaults[4].id, "lingva");
        assert!(!defaults[4].enabled);

        // Language prefs persistence
        let lp = core.translate_language_prefs(true, false).unwrap();
        assert_eq!(lp.primary_target, "zh-Hans");
        assert_eq!(lp.secondary_target, "en");
        let saved_lp = core
            .set_translate_language_prefs(TranslateLanguagePrefs {
                primary_target: "zh-Hans".into(),
                secondary_target: "ja".into(),
            })
            .unwrap();
        assert_eq!(saved_lp.secondary_target, "ja");
        assert_eq!(core.translate_language_prefs(true, false).unwrap().secondary_target, "ja");

        let custom = core
            .save_translate_provider(TranslateProviderConfig {
                id: String::new(),
                name: "DeepLX 自建".into(),
                kind: TranslateProviderKind::CustomHttp,
                enabled: true,
                endpoint: "https://deeplx.local/translate".into(),
                http_method: "POST".into(),
                headers_json: String::new(),
                body_template: r#"{"text":"{{text}}","target_lang":"{{to_upper}}"}"#.into(),
                result_json_path: "$.data".into(),
            })
            .unwrap();
        core.order_translate_providers(vec![custom.id.clone(), "google_free".into()])
            .unwrap();
        let list = core.translate_providers().unwrap();
        assert_eq!(list[0].id, custom.id);
        assert_eq!(list[1].id, "google_free");

        core.remove_translate_provider(custom.id.clone()).unwrap();
        assert!(!core.translate_providers().unwrap().iter().any(|p| p.id == custom.id));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn provider_language_guards_and_blank_line_batch_recovery() {
        // Unsupported target language rejects immediately before making a doomed network request.
        let session = r#"{"v":2,"host":"cn.bing.com","ig":"IG1","iid":"translator.5023","key":"123","token":"tok"}"#;
        let ms_lzh = translate_build_request(
            empty_provider(TranslateProviderKind::MicrosoftEdge),
            TranslateCredentials { bearer_token: session.into(), ..Default::default() },
            vec!["今天天气很好".into()],
            "auto".into(),
            "lzh".into(),
            0,
        );
        assert!(ms_lzh.is_err());

        // Spanish is supported on MicrosoftEdge, GoogleFree, and BilibiliTranslate.
        let ms_es = translate_build_request(
            empty_provider(TranslateProviderKind::MicrosoftEdge),
            TranslateCredentials { bearer_token: session.into(), ..Default::default() },
            vec!["我在年青时候也曾经做过许多梦".into()],
            "auto".into(),
            "es".into(),
            0,
        );
        assert!(ms_es.is_ok());

        // Bilibili LLM translator supports lzh (Literary Chinese).
        let bili_lzh = translate_build_request(
            empty_provider(TranslateProviderKind::BilibiliTranslate),
            TranslateCredentials::default(),
            vec!["今天天气很好".into()],
            "auto".into(),
            "lzh".into(),
            0,
        );
        assert!(bili_lzh.is_ok());

        // DeepL rejects th/vi/lzh, Tencent rejects nl/pl/lzh.
        assert!(!provider_supports_target_lang(TranslateProviderKind::DeepLFree, "th"));
        assert!(!provider_supports_target_lang(TranslateProviderKind::DeepLFree, "vi"));
        assert!(provider_supports_target_lang(TranslateProviderKind::DeepLFree, "es"));
        assert!(!provider_supports_target_lang(TranslateProviderKind::TencentTmt, "nl"));
        assert!(provider_supports_target_lang(TranslateProviderKind::TencentTmt, "es"));

        // Blank lines inserted between paragraphs recover cleanly when non-empty count matches.
        let recovered = split_if_needed("Uno.\n\nDos.\n\nTres.".into(), 3);
        assert_eq!(recovered, vec!["Uno.", "Dos.", "Tres."]);

        // HTML error pages (e.g. Google HTTP 429 "Sorry..." page) must never leak raw markup.
        let html_429 = translate_parse_response(
            TranslateProviderKind::GoogleFree,
            String::new(),
            429,
            "<html><head><title>Sorry...</title><style>body{}</style></head><body>429</body></html>".into(),
            1,
        );
        assert!(!html_429.ok);
        assert_eq!(html_429.error_kind, Some(TranslateErrorKind::RateLimited));
        assert_eq!(html_429.error_message, None);
    }
}
