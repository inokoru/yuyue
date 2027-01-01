//! Companion LLM provider catalog, model default/fast-tier resolution, live `/models` parsing
//! & smart suggestion, and structured HTTP error classification.
//!
//! Single source of truth shared across macOS, iOS, Android, and Windows via UniFFI.

use serde_json::Value;
use std::collections::HashSet;

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionProviderKind {
    OpenAi,
    Anthropic,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionProviderGroup {
    SignIn,
    Key,
    Local,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum CompanionHttpErrorKind {
    BadKey,
    NoCredit,
    RateLimited,
    ModelUnavailable,
    Other,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionProviderSpec {
    pub id: String,
    pub title: String,
    pub kind: CompanionProviderKind,
    pub group: CompanionProviderGroup,
    pub account: String,
    pub default_model: String,
    pub default_fast_model: String,
    pub retired_defaults: Vec<String>,
    pub default_url: Option<String>,
    pub local_port: Option<u16>,
    pub local_host: Option<String>,
    pub key_hint: String,
    pub key_url: String,
    pub aliases: String,
    pub blurb: Option<String>,
    pub default_key: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionResolvedModels {
    pub model: String,
    pub fast_model: String,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionModelListResult {
    pub models: Vec<String>,
    pub suggested_model: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct CompanionHttpErrorInfo {
    pub kind: CompanionHttpErrorKind,
    pub message: Option<String>,
}

struct StaticProvider {
    id: &'static str,
    title_zh: &'static str,
    title_en: &'static str,
    kind: CompanionProviderKind,
    group: CompanionProviderGroup,
    account_zh: &'static str,
    account_en: &'static str,
    default_model: &'static str,
    default_fast_model: &'static str,
    retired_defaults: &'static [&'static str],
    default_url: Option<&'static str>,
    local_port: Option<u16>,
    local_host: Option<&'static str>,
    key_hint_zh: &'static str,
    key_hint_en: &'static str,
    key_url: &'static str,
    aliases: &'static str,
    blurb: Option<(&'static str, &'static str)>,
    default_key: &'static str,
}

const PROVIDERS: &[StaticProvider] = &[
    StaticProvider {
        id: "openrouter",
        title_zh: "OpenRouter",
        title_en: "OpenRouter",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::SignIn,
        account_zh: "OpenRouter",
        account_en: "OpenRouter",
        default_model: "openrouter/auto",
        default_fast_model: "",
        retired_defaults: &[],
        default_url: Some("https://openrouter.ai/api/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-or-…",
        key_hint_en: "sk-or-…",
        key_url: "https://openrouter.ai/keys",
        aliases: "",
        blurb: Some((
            "登录即可使用，一个账号支持数百款模型",
            "Sign in to use hundreds of models with one account",
        )),
        default_key: "",
    },
    StaticProvider {
        id: "claude",
        title_zh: "Claude",
        title_en: "Claude",
        kind: CompanionProviderKind::Anthropic,
        group: CompanionProviderGroup::Key,
        account_zh: "Anthropic",
        account_en: "Anthropic",
        default_model: "claude-sonnet-4-6",
        default_fast_model: "claude-haiku-4-5",
        retired_defaults: &["claude-sonnet-4-5"],
        default_url: Some("https://api.anthropic.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-ant-…",
        key_hint_en: "sk-ant-…",
        key_url: "https://console.anthropic.com/settings/keys",
        aliases: "anthropic 克劳德",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "openai",
        title_zh: "OpenAI",
        title_en: "OpenAI",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "OpenAI",
        account_en: "OpenAI",
        default_model: "gpt-5.4-mini",
        default_fast_model: "gpt-5.4-mini",
        retired_defaults: &["gpt-5-mini"],
        default_url: Some("https://api.openai.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://platform.openai.com/api-keys",
        aliases: "chatgpt gpt",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "gemini",
        title_zh: "Gemini",
        title_en: "Gemini",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "Google",
        account_en: "Google",
        default_model: "gemini-2.5-flash",
        default_fast_model: "gemini-2.5-flash",
        retired_defaults: &[],
        default_url: Some("https://generativelanguage.googleapis.com/v1beta/openai/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "AIza…",
        key_hint_en: "AIza…",
        key_url: "https://aistudio.google.com/apikey",
        aliases: "google 谷歌",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "deepseek",
        title_zh: "DeepSeek",
        title_en: "DeepSeek",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "DeepSeek",
        account_en: "DeepSeek",
        default_model: "deepseek-chat",
        default_fast_model: "deepseek-chat",
        retired_defaults: &[],
        default_url: Some("https://api.deepseek.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://platform.deepseek.com/api_keys",
        aliases: "深度求索",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "dashscope",
        title_zh: "通义千问",
        title_en: "Qwen",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "阿里云百炼",
        account_en: "Alibaba Cloud Model Studio",
        default_model: "qwen-plus",
        default_fast_model: "qwen-turbo",
        retired_defaults: &[],
        default_url: Some("https://dashscope.aliyuncs.com/compatible-mode/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://bailian.console.aliyun.com/",
        aliases: "qwen 阿里 百炼 dashscope",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "moonshot",
        title_zh: "Kimi",
        title_en: "Kimi",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "月之暗面",
        account_en: "Moonshot AI",
        default_model: "kimi-k2-turbo-preview",
        default_fast_model: "kimi-k2-turbo-preview",
        retired_defaults: &[],
        default_url: Some("https://api.moonshot.cn/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://platform.moonshot.cn/console/api-keys",
        aliases: "moonshot 月之暗面",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "zhipu",
        title_zh: "智谱 GLM",
        title_en: "Zhipu GLM",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "智谱",
        account_en: "Zhipu AI",
        default_model: "glm-4.6",
        default_fast_model: "glm-4-flash",
        retired_defaults: &[],
        default_url: Some("https://open.bigmodel.cn/api/paas/v4/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://open.bigmodel.cn/usercenter/apikeys",
        aliases: "zhipu glm z.ai 清言",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "volcengine",
        title_zh: "豆包",
        title_en: "Doubao",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "火山引擎",
        account_en: "Volcengine",
        default_model: "doubao-seed-1-6-250615",
        default_fast_model: "doubao-seed-1-6-flash-250615",
        retired_defaults: &[],
        default_url: Some("https://ark.cn-beijing.volces.com/api/v3/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey",
        aliases: "doubao 火山引擎 volcengine 字节",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "siliconflow",
        title_zh: "硅基流动",
        title_en: "SiliconFlow",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "硅基流动",
        account_en: "SiliconFlow",
        default_model: "deepseek-ai/DeepSeek-V3",
        default_fast_model: "deepseek-ai/DeepSeek-V3",
        retired_defaults: &[],
        default_url: Some("https://api.siliconflow.cn/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://cloud.siliconflow.cn/account/ak",
        aliases: "siliconflow",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "minimax",
        title_zh: "MiniMax",
        title_en: "MiniMax",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "MiniMax",
        account_en: "MiniMax",
        default_model: "MiniMax-M2",
        default_fast_model: "MiniMax-M2",
        retired_defaults: &[],
        default_url: Some("https://api.minimaxi.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-…",
        key_hint_en: "sk-…",
        key_url: "https://platform.minimaxi.com/user-center/basic-information/interface-key",
        aliases: "海螺 稀宇",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "xai",
        title_zh: "Grok",
        title_en: "Grok",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "xAI",
        account_en: "xAI",
        default_model: "grok-4",
        default_fast_model: "grok-3-mini",
        retired_defaults: &[],
        default_url: Some("https://api.x.ai/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "xai-…",
        key_hint_en: "xai-…",
        key_url: "https://console.x.ai/",
        aliases: "xai",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "mistral",
        title_zh: "Mistral",
        title_en: "Mistral",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "Mistral",
        account_en: "Mistral",
        default_model: "mistral-small-latest",
        default_fast_model: "mistral-small-latest",
        retired_defaults: &[],
        default_url: Some("https://api.mistral.ai/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "",
        key_hint_en: "",
        key_url: "https://console.mistral.ai/api-keys",
        aliases: "",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "groq",
        title_zh: "Groq",
        title_en: "Groq",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "Groq",
        account_en: "Groq",
        default_model: "llama-3.3-70b-versatile",
        default_fast_model: "llama-3.1-8b-instant",
        retired_defaults: &[],
        default_url: Some("https://api.groq.com/openai/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "gsk_…",
        key_hint_en: "gsk_…",
        key_url: "https://console.groq.com/keys",
        aliases: "",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "aimlapi",
        title_zh: "AI/ML API",
        title_en: "AI/ML API",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "AI/ML API",
        account_en: "AI/ML API",
        default_model: "openai/gpt-5.4-mini",
        default_fast_model: "openai/gpt-5.4-mini",
        retired_defaults: &[],
        default_url: Some("https://api.aimlapi.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "",
        key_hint_en: "",
        key_url: "https://aimlapi.com/app/keys",
        aliases: "aimlapi aiml",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "trustedrouter",
        title_zh: "TrustedRouter",
        title_en: "TrustedRouter",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Key,
        account_zh: "TrustedRouter",
        account_en: "TrustedRouter",
        default_model: "deepseek/deepseek-v4-flash",
        default_fast_model: "deepseek/deepseek-v4-flash",
        retired_defaults: &[],
        default_url: Some("https://api.trustedrouter.com/v1/"),
        local_port: None,
        local_host: None,
        key_hint_zh: "sk-tr-…",
        key_hint_en: "sk-tr-…",
        key_url: "https://trustedrouter.com/console/api-keys?utm_source=yuyue",
        aliases: "",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "magpie",
        title_zh: "magpie",
        title_en: "magpie",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Local,
        account_zh: "服务商",
        account_en: "Provider",
        default_model: "",
        default_fast_model: "",
        retired_defaults: &[],
        default_url: None,
        local_port: Some(3425),
        local_host: Some("127.0.0.1"),
        key_hint_zh: "局域网使用时需填写网关密钥",
        key_hint_en: "Gateway key required for LAN access",
        key_url: "",
        aliases: "喜鹊 网关 gateway",
        blurb: Some((
            "连接本机或局域网中的 magpie 模型网关",
            "Connect to a local or LAN magpie model gateway",
        )),
        default_key: "magpie",
    },
    StaticProvider {
        id: "ollama",
        title_zh: "Ollama",
        title_en: "Ollama",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Local,
        account_zh: "服务商",
        account_en: "Provider",
        default_model: "",
        default_fast_model: "",
        retired_defaults: &[],
        default_url: None,
        local_port: Some(11434),
        local_host: Some("localhost"),
        key_hint_zh: "不用填",
        key_hint_en: "Not needed",
        key_url: "",
        aliases: "",
        blurb: None,
        default_key: "",
    },
    StaticProvider {
        id: "lmstudio",
        title_zh: "LM Studio",
        title_en: "LM Studio",
        kind: CompanionProviderKind::OpenAi,
        group: CompanionProviderGroup::Local,
        account_zh: "服务商",
        account_en: "Provider",
        default_model: "",
        default_fast_model: "",
        retired_defaults: &[],
        default_url: None,
        local_port: Some(1234),
        local_host: Some("localhost"),
        key_hint_zh: "不用填",
        key_hint_en: "Not needed",
        key_url: "",
        aliases: "",
        blurb: None,
        default_key: "",
    },
];

fn find_static(provider_id: &str) -> Option<&'static StaticProvider> {
    PROVIDERS
        .iter()
        .find(|p| p.id.eq_ignore_ascii_case(provider_id.trim()))
}

fn uses_default_endpoint(spec: &StaticProvider, url: &str) -> bool {
    let trimmed = url.trim();
    if trimmed.is_empty() {
        return spec.default_url.is_some();
    }
    match spec.default_url {
        Some(default_url) => trimmed
            .trim_end_matches('/')
            .eq_ignore_ascii_case(default_url.trim_end_matches('/')),
        None => false,
    }
}

/// Built-in companion LLM providers, in display order.
#[uniffi::export]
pub fn companion_provider_catalog() -> Vec<CompanionProviderSpec> {
    let tr = crate::i18n::tr;
    PROVIDERS
        .iter()
        .map(|p| CompanionProviderSpec {
            id: p.id.to_string(),
            title: tr(p.title_zh, p.title_en),
            kind: p.kind,
            group: p.group,
            account: tr(p.account_zh, p.account_en),
            default_model: p.default_model.to_string(),
            default_fast_model: p.default_fast_model.to_string(),
            retired_defaults: p.retired_defaults.iter().map(|s| (*s).to_string()).collect(),
            default_url: p.default_url.map(str::to_string),
            local_port: p.local_port,
            local_host: p.local_host.map(str::to_string),
            key_hint: tr(p.key_hint_zh, p.key_hint_en),
            key_url: p.key_url.to_string(),
            aliases: p.aliases.to_string(),
            blurb: p.blurb.map(|(zh, en)| tr(zh, en)),
            default_key: p.default_key.to_string(),
        })
        .collect()
}

/// Resolves saved model & fast-model IDs for a provider.
///
/// - Empty `model` falls back to the provider's current `default_model`.
/// - Exact matches against `retired_defaults` are migrated ONLY when targeting the official
///   endpoint (leaving custom gateways, proxies, and user-chosen models untouched).
#[uniffi::export]
pub fn companion_resolve_saved_models(
    provider_id: String,
    url: String,
    model: String,
    fast_model: String,
) -> CompanionResolvedModels {
    let Some(spec) = find_static(&provider_id) else {
        return CompanionResolvedModels { model, fast_model };
    };
    let official = uses_default_endpoint(spec, &url);
    let trimmed_model = model.trim();
    let trimmed_fast = fast_model.trim();

    let resolved_model = if trimmed_model.is_empty() {
        spec.default_model.to_string()
    } else if official && spec.retired_defaults.contains(&trimmed_model) {
        spec.default_model.to_string()
    } else {
        model
    };

    let resolved_fast = if official && spec.retired_defaults.contains(&trimmed_fast) {
        if !spec.default_fast_model.is_empty() {
            spec.default_fast_model.to_string()
        } else {
            spec.default_model.to_string()
        }
    } else {
        fast_model
    };

    CompanionResolvedModels {
        model: resolved_model,
        fast_model: resolved_fast,
    }
}

/// Splits a model ID into lowercase alphanumeric tokens on standard model-ID delimiters.
fn model_tokens(id: &str) -> Vec<String> {
    id.to_ascii_lowercase()
        .split(['/', '-', '_', ':', '.', ' '])
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .collect()
}

fn is_lightweight_model(id: &str) -> bool {
    model_tokens(id).iter().any(|tok| {
        matches!(
            tok.as_str(),
            "haiku" | "mini" | "nano" | "flash" | "turbo" | "small" | "instant" | "lite"
        )
    })
}

/// Resolves the lighter/cheaper model for bulk fast-tier tasks (recap, drama attribution, polish),
/// returning `None` when the primary model is already lightweight or no pairing applies.
#[uniffi::export]
pub fn companion_resolve_fast_model(
    provider_id: String,
    primary_model: String,
    manual_fast_model: String,
) -> Option<String> {
    let primary = primary_model.trim();
    if primary.is_empty() {
        return None;
    }
    let manual = manual_fast_model.trim();
    if !manual.is_empty() {
        return (manual != primary).then(|| manual.to_string());
    }
    if is_lightweight_model(primary) {
        return None;
    }

    let lower = primary.to_ascii_lowercase();
    if provider_id.trim().eq_ignore_ascii_case("openrouter") {
        let paired = if lower.starts_with("anthropic/claude-") {
            Some("anthropic/claude-haiku-4.5")
        } else if lower.starts_with("openai/gpt-5") {
            Some("openai/gpt-5.4-mini")
        } else if lower.starts_with("openai/gpt-4o") {
            Some("openai/gpt-4o-mini")
        } else if lower.starts_with("google/gemini-2.5-pro")
            || lower.starts_with("google/gemini-pro")
        {
            Some("google/gemini-2.5-flash")
        } else if lower.starts_with("deepseek/deepseek-r1") {
            Some("deepseek/deepseek-chat")
        } else {
            None
        };
        return paired.filter(|p| *p != primary).map(str::to_string);
    }

    let spec = find_static(&provider_id)?;
    if !spec.default_fast_model.is_empty() && spec.default_fast_model != primary {
        Some(spec.default_fast_model.to_string())
    } else {
        None
    }
}

/// Returns the JSON token-limit key for OpenAI-shaped requests:
/// `"max_completion_tokens"` for direct OpenAI official endpoints, `"max_tokens"` otherwise.
#[uniffi::export]
pub fn companion_completion_limit_key(provider_id: String, url: String) -> String {
    if provider_id.trim().eq_ignore_ascii_case("openai")
        && find_static("openai").is_some_and(|spec| uses_default_endpoint(spec, &url))
    {
        "max_completion_tokens".to_string()
    } else {
        "max_tokens".to_string()
    }
}

struct ParsedModelEntry {
    id: String,
    created: Option<i64>,
    server_index: usize,
}

fn parse_iso_timestamp_key(s: &str) -> Option<i64> {
    // Converts RFC 3339 / ISO 8601 prefix like "2026-02-17T12:34:56Z" into a sortable integer.
    let digits: String = s.chars().filter(|c| c.is_ascii_digit()).take(14).collect();
    if digits.len() < 8 {
        return None;
    }
    let padded = format!("{digits:0<14}");
    padded.parse::<i64>().ok()
}

fn extract_created(obj: &serde_json::Map<String, Value>) -> Option<i64> {
    if let Some(n) = obj.get("created").and_then(Value::as_i64) {
        if n > 0 {
            return Some(n);
        }
    }
    if let Some(s) = obj.get("created_at").and_then(Value::as_str) {
        return parse_iso_timestamp_key(s);
    }
    None
}

fn is_non_chat_model(id: &str) -> bool {
    let tokens = model_tokens(id);
    tokens.iter().any(|tok| {
        matches!(
            tok.as_str(),
            "embedding"
                | "embeddings"
                | "embed"
                | "rerank"
                | "reranker"
                | "whisper"
                | "transcribe"
                | "transcription"
                | "tts"
                | "speech"
                | "audio"
                | "realtime"
                | "moderation"
                | "dall"
                | "image"
                | "imagen"
                | "veo"
                | "sora"
                | "video"
                | "music"
                | "lyria"
                | "aqa"
                | "babbage"
                | "davinci"
                | "curie"
                | "ada"
        )
    })
}

fn is_dated_snapshot(id: &str) -> bool {
    // Matches trailing `-YYYY-MM-DD` or `-YYYYMMDD` / `-YYMMDD` snapshots so canonical aliases win ties.
    let bytes = id.as_bytes();
    if bytes.len() >= 11 {
        let tail = &bytes[bytes.len() - 11..];
        if tail[0] == b'-'
            && tail[5] == b'-'
            && tail[8] == b'-'
            && tail[1..5].iter().all(u8::is_ascii_digit)
            && tail[6..8].iter().all(u8::is_ascii_digit)
            && tail[9..11].iter().all(u8::is_ascii_digit)
        {
            return true;
        }
    }
    if bytes.len() >= 9 {
        let tail = &bytes[bytes.len() - 9..];
        if tail[0] == b'-' && tail[1..].iter().all(u8::is_ascii_digit) {
            return true;
        }
    }
    if bytes.len() >= 7 {
        let tail = &bytes[bytes.len() - 7..];
        if tail[0] == b'-' && tail[1..].iter().all(u8::is_ascii_digit) {
            return true;
        }
    }
    false
}

/// Extracts up to two small version numbers (e.g. `gpt-5.4-mini` -> `(5, 4)`, `claude-sonnet-4-6` -> `(4, 6)`),
/// ignoring 4-digit years and 6/8-digit date stamps.
fn version_key(id: &str) -> (u32, u32) {
    let mut nums = Vec::new();
    for tok in model_tokens(id) {
        if let Ok(n) = tok.parse::<u32>() {
            if n < 1000 {
                nums.push(n);
                if nums.len() == 2 {
                    break;
                }
            }
        }
    }
    (
        nums.first().copied().unwrap_or(0),
        nums.get(1).copied().unwrap_or(0),
    )
}

fn provider_family_tier(provider_id: &str, id: &str) -> u8 {
    let lower = id.to_ascii_lowercase();
    let tokens = model_tokens(id);
    let has_tok = |t: &str| tokens.iter().any(|x| x == t);
    match provider_id.to_ascii_lowercase().as_str() {
        "openrouter" => {
            if lower == "openrouter/auto" {
                0
            } else {
                1
            }
        }
        "claude" => {
            if lower.starts_with("claude-sonnet-") {
                0
            } else if lower.starts_with("claude-haiku-") {
                1
            } else if lower.starts_with("claude-opus-") {
                2
            } else if lower.starts_with("claude-") {
                3
            } else {
                4
            }
        }
        "openai" => {
            if lower.starts_with("gpt-") && has_tok("mini") {
                0
            } else if lower.starts_with("gpt-") && !has_tok("nano") {
                1
            } else if lower.starts_with("gpt-") {
                2
            } else {
                3
            }
        }
        "gemini" => {
            if lower.starts_with("gemini-") && has_tok("flash") && !has_tok("lite") {
                0
            } else if lower.starts_with("gemini-") && has_tok("pro") {
                1
            } else if lower.starts_with("gemini-") {
                2
            } else {
                3
            }
        }
        "deepseek" => {
            if lower == "deepseek-chat" {
                0
            } else if lower.starts_with("deepseek-") {
                1
            } else {
                2
            }
        }
        "dashscope" => {
            if lower == "qwen-plus" {
                0
            } else if lower == "qwen-turbo" || lower == "qwen-max" {
                1
            } else if lower.starts_with("qwen") {
                2
            } else {
                3
            }
        }
        "moonshot" => {
            if lower.starts_with("kimi-") {
                0
            } else if lower.starts_with("moonshot-") {
                1
            } else {
                2
            }
        }
        "zhipu" => {
            if lower.starts_with("glm-") {
                0
            } else {
                1
            }
        }
        "volcengine" => {
            if lower.starts_with("doubao-") {
                0
            } else {
                1
            }
        }
        "minimax" => {
            if lower.starts_with("minimax-") {
                0
            } else {
                1
            }
        }
        "xai" => {
            if lower.starts_with("grok-") {
                0
            } else {
                1
            }
        }
        "mistral" => {
            if lower.starts_with("mistral-small") || lower.starts_with("mistral-large") {
                0
            } else if lower.starts_with("mistral-") {
                1
            } else {
                2
            }
        }
        "groq" => {
            if lower.starts_with("llama-") {
                0
            } else {
                1
            }
        }
        "aimlapi" => {
            if lower.starts_with("openai/gpt-") && has_tok("mini") {
                0
            } else if lower.starts_with("openai/gpt-") && !has_tok("nano") {
                1
            } else {
                2
            }
        }
        "trustedrouter" => {
            if lower.starts_with("deepseek/") && has_tok("flash") {
                0
            } else {
                1
            }
        }
        _ => 0,
    }
}

/// Parses a `GET .../models` JSON body (OpenAI, Anthropic, Gemini, Ollama, LM Studio, or bare array)
/// and selects the best live chat-capable `suggested_model` if the saved default is unavailable.
#[uniffi::export]
pub fn companion_parse_model_list(
    provider_id: String,
    raw_json: String,
) -> CompanionModelListResult {
    let trimmed = raw_json.trim();
    if trimmed.is_empty() {
        return CompanionModelListResult {
            models: Vec::new(),
            suggested_model: None,
        };
    }

    let Ok(root) = serde_json::from_str::<Value>(trimmed) else {
        return CompanionModelListResult {
            models: Vec::new(),
            suggested_model: None,
        };
    };

    let items: &[Value] = match &root {
        Value::Array(arr) => arr.as_slice(),
        Value::Object(map) => map
            .get("data")
            .and_then(Value::as_array)
            .or_else(|| map.get("models").and_then(Value::as_array))
            .map(Vec::as_slice)
            .unwrap_or(&[]),
        _ => &[],
    };

    // AI/ML API lists every endpoint of a model (`openai/chat-completions`, `anthropic/messages`,
    // image/video/speech jobs, …) under the same `/models`; keep only the chat-completions rows.
    let chat_type_only = provider_id.trim().eq_ignore_ascii_case("aimlapi");
    // TrustedRouter lists embedding, rerank, image, video and speech models too, each flagged with
    // `trustedrouter.supports_chat`; keep only the ones that answer chat requests.
    let chat_flag_only = provider_id.trim().eq_ignore_ascii_case("trustedrouter");

    let mut seen = HashSet::new();
    let mut entries = Vec::with_capacity(items.len());
    for (idx, item) in items.iter().enumerate() {
        let (raw_id, created) = match item {
            Value::String(s) => (Some(s.as_str()), None),
            Value::Object(obj) => {
                if chat_type_only
                    && obj
                        .get("type")
                        .and_then(Value::as_str)
                        .is_some_and(|t| t != "openai/chat-completions")
                {
                    continue;
                }
                if chat_flag_only
                    && item
                        .pointer("/trustedrouter/supports_chat")
                        .and_then(Value::as_bool)
                        == Some(false)
                {
                    continue;
                }
                let id = obj
                    .get("id")
                    .and_then(Value::as_str)
                    .or_else(|| obj.get("name").and_then(Value::as_str));
                (id, extract_created(obj))
            }
            _ => (None, None),
        };
        let Some(id_str) = raw_id else { continue };
        let cleaned = id_str.trim().strip_prefix("models/").unwrap_or(id_str.trim());
        if cleaned.is_empty() || !seen.insert(cleaned.to_string()) {
            continue;
        }
        entries.push(ParsedModelEntry {
            id: cleaned.to_string(),
            created,
            server_index: idx,
        });
    }

    let models: Vec<String> = entries.iter().map(|e| e.id.clone()).collect();
    if entries.is_empty() {
        return CompanionModelListResult {
            models,
            suggested_model: None,
        };
    }

    // 1. Prefer the provider's curated default if the live endpoint still serves it.
    if let Some(spec) = find_static(&provider_id) {
        if !spec.default_model.is_empty() {
            if let Some(hit) = entries
                .iter()
                .find(|e| e.id.eq_ignore_ascii_case(spec.default_model))
            {
                return CompanionModelListResult {
                    models,
                    suggested_model: Some(hit.id.clone()),
                };
            }
        }
    }

    // 2. Filter out non-chat media/utility models; fall back to all entries if everything was filtered.
    let chat_entries: Vec<&ParsedModelEntry> = entries
        .iter()
        .filter(|e| !is_non_chat_model(&e.id))
        .collect();
    let pool: Vec<&ParsedModelEntry> = if chat_entries.is_empty() {
        entries.iter().collect()
    } else {
        chat_entries
    };

    let is_local_or_custom = find_static(&provider_id)
        .map(|s| s.group == CompanionProviderGroup::Local)
        .unwrap_or(true);

    let suggested = if is_local_or_custom {
        // Local servers / custom endpoints: keep server order (usually the user's loaded models).
        pool.first().map(|e| e.id.clone())
    } else {
        let best = pool.iter().min_by(|a, b| {
            let ta = provider_family_tier(&provider_id, &a.id);
            let tb = provider_family_tier(&provider_id, &b.id);
            ta.cmp(&tb)
                .then_with(|| b.created.is_some().cmp(&a.created.is_some()))
                .then_with(|| b.created.cmp(&a.created))
                .then_with(|| version_key(&b.id).cmp(&version_key(&a.id)))
                .then_with(|| is_dated_snapshot(&a.id).cmp(&is_dated_snapshot(&b.id)))
                .then_with(|| a.server_index.cmp(&b.server_index))
        });
        best.map(|e| e.id.clone())
    };

    CompanionModelListResult {
        models,
        suggested_model: suggested,
    }
}

/// Classifies an HTTP error from a companion provider strictly via HTTP status code and
/// documented structured JSON error fields (`error.code`, `error.type`), never by guessing
/// substrings in human-readable error messages.
#[uniffi::export]
pub fn companion_classify_http_error(
    status_code: u16,
    raw_body: String,
    is_model_request: bool,
) -> CompanionHttpErrorInfo {
    let mut message: Option<String> = None;
    let mut error_code: Option<String> = None;
    let mut error_type: Option<String> = None;

    if let Ok(Value::Object(root)) = serde_json::from_str::<Value>(raw_body.trim()) {
        if let Some(err) = root.get("error") {
            match err {
                Value::Object(obj) => {
                    message = obj
                        .get("message")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string);
                    error_code = obj
                        .get("code")
                        .and_then(Value::as_str)
                        .map(|s| s.trim().to_ascii_lowercase())
                        .filter(|s| !s.is_empty());
                    error_type = obj
                        .get("type")
                        .and_then(Value::as_str)
                        .map(|s| s.trim().to_ascii_lowercase())
                        .filter(|s| !s.is_empty());
                }
                Value::String(s) => {
                    let t = s.trim();
                    if !t.is_empty() {
                        message = Some(t.to_string());
                    }
                }
                _ => {}
            }
        }
        if message.is_none() {
            message = root
                .get("message")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
        }
    }

    let kind = match status_code {
        401 | 403 => CompanionHttpErrorKind::BadKey,
        402 => CompanionHttpErrorKind::NoCredit,
        429 if error_code.as_deref() == Some("insufficient_quota") => {
            CompanionHttpErrorKind::NoCredit
        }
        429 | 529 => CompanionHttpErrorKind::RateLimited,
        _ if is_model_request
            && (status_code == 404
                || error_code.as_deref() == Some("model_not_found")
                || error_type.as_deref() == Some("not_found_error")) =>
        {
            CompanionHttpErrorKind::ModelUnavailable
        }
        _ => CompanionHttpErrorKind::Other,
    };

    CompanionHttpErrorInfo { kind, message }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catalog_has_expected_defaults_and_no_stale_magpie_model() {
        let cat = companion_provider_catalog();
        let openai = cat.iter().find(|p| p.id == "openai").unwrap();
        assert_eq!(openai.default_model, "gpt-5.4-mini");
        assert_eq!(openai.default_fast_model, "gpt-5.4-mini");
        assert_eq!(openai.retired_defaults, vec!["gpt-5-mini"]);

        let claude = cat.iter().find(|p| p.id == "claude").unwrap();
        assert_eq!(claude.default_model, "claude-sonnet-4-6");
        assert_eq!(claude.default_fast_model, "claude-haiku-4-5");
        assert_eq!(claude.retired_defaults, vec!["claude-sonnet-4-5"]);

        let magpie = cat.iter().find(|p| p.id == "magpie").unwrap();
        assert!(magpie.default_model.is_empty());
        assert_eq!(magpie.local_port, Some(3425));
    }

    #[test]
    fn aimlapi_is_a_key_provider_on_its_exact_https_host() {
        let cat = companion_provider_catalog();
        assert_eq!(cat.first().map(|p| p.id.as_str()), Some("openrouter"));

        let pos = cat.iter().position(|p| p.id == "aimlapi").unwrap();
        let groq = cat.iter().position(|p| p.id == "groq").unwrap();
        let magpie = cat.iter().position(|p| p.id == "magpie").unwrap();
        assert!(groq < pos && pos < magpie);

        let aiml = &cat[pos];
        assert_eq!(aiml.title, "AI/ML API");
        assert_eq!(aiml.kind, CompanionProviderKind::OpenAi);
        assert_eq!(aiml.group, CompanionProviderGroup::Key);
        assert_eq!(aiml.default_model, "openai/gpt-5.4-mini");
        assert_eq!(aiml.key_url, "https://aimlapi.com/app/keys");
        assert!(aiml.default_key.is_empty());

        let url = aiml.default_url.as_deref().unwrap();
        let rest = url.strip_prefix("https://").unwrap();
        let host = rest.split('/').next().unwrap();
        assert_eq!(host, "api.aimlapi.com");
        assert_eq!(&rest[host.len()..], "/v1/");

        let spec = find_static("aimlapi").unwrap();
        assert!(uses_default_endpoint(spec, ""));
        assert!(uses_default_endpoint(spec, "https://api.aimlapi.com/v1"));
        assert!(!uses_default_endpoint(
            spec,
            "https://api.aimlapi.com.example.net/v1/"
        ));
        assert!(!uses_default_endpoint(spec, "http://api.aimlapi.com/v1/"));
        assert!(!uses_default_endpoint(spec, "https://example.net/v1/"));

        let r = companion_resolve_saved_models("aimlapi".into(), "".into(), "".into(), "".into());
        assert_eq!(r.model, "openai/gpt-5.4-mini");
        assert_eq!(
            companion_completion_limit_key("aimlapi".into(), "".into()),
            "max_tokens"
        );
    }

    #[test]
    fn parse_model_list_keeps_only_chat_completions_rows_for_aimlapi() {
        let raw = r#"{"object": "list", "data": [
            {"id": "flux/schnell", "type": "openai/image-generations"},
            {"id": "openai/gpt-5.4-nano", "type": "anthropic/messages"},
            {"id": "openai/gpt-5.4-nano", "type": "openai/chat-completions"},
            {"id": "openai/gpt-5.4-pro", "type": "openai/responses/submit"},
            {"id": "google/veo-3", "type": "internal/video-generations/submit"},
            {"id": "deepseek/deepseek-chat", "type": "openai/chat-completions"},
            {"id": "openai/gpt-5.4-mini", "type": "openai/chat-completions"}
        ]}"#;
        let r = companion_parse_model_list("aimlapi".into(), raw.into());
        assert_eq!(
            r.models,
            vec![
                "openai/gpt-5.4-nano",
                "deepseek/deepseek-chat",
                "openai/gpt-5.4-mini"
            ]
        );
        assert_eq!(r.suggested_model.as_deref(), Some("openai/gpt-5.4-mini"));

        // Without the curated default, the family tier still picks a GPT mini over others.
        let raw = r#"{"data": [
            {"id": "deepseek/deepseek-chat", "type": "openai/chat-completions"},
            {"id": "openai/gpt-5.4-nano", "type": "openai/chat-completions"},
            {"id": "openai/gpt-4.1-mini", "type": "openai/chat-completions"},
            {"id": "openai/gpt-4.1-mini", "type": "openai/image-generations"}
        ]}"#;
        let r = companion_parse_model_list("aimlapi".into(), raw.into());
        assert_eq!(r.models.len(), 3);
        assert_eq!(r.suggested_model.as_deref(), Some("openai/gpt-4.1-mini"));

        // Other providers keep every row, as before.
        let raw = r#"{"data": [
            {"id": "flux/schnell", "type": "openai/image-generations"},
            {"id": "gpt-5.4-mini", "type": "model"}
        ]}"#;
        let r = companion_parse_model_list("openai".into(), raw.into());
        assert_eq!(r.models, vec!["flux/schnell", "gpt-5.4-mini"]);
    }

    #[test]
    fn trustedrouter_is_a_key_provider_on_its_exact_https_host() {
        let cat = companion_provider_catalog();
        assert_eq!(cat.first().map(|p| p.id.as_str()), Some("openrouter"));

        let pos = cat.iter().position(|p| p.id == "trustedrouter").unwrap();
        let aiml = cat.iter().position(|p| p.id == "aimlapi").unwrap();
        let magpie = cat.iter().position(|p| p.id == "magpie").unwrap();
        assert!(aiml < pos && pos < magpie);

        let row = &cat[pos];
        assert_eq!(row.title, "TrustedRouter");
        assert_eq!(row.kind, CompanionProviderKind::OpenAi);
        assert_eq!(row.group, CompanionProviderGroup::Key);
        assert!(row.default_key.is_empty());
        assert_eq!(
            row.default_url.as_deref(),
            Some("https://api.trustedrouter.com/v1/")
        );

        let spec = find_static("trustedrouter").unwrap();
        assert!(uses_default_endpoint(
            spec,
            "https://api.trustedrouter.com/v1"
        ));
        assert!(!uses_default_endpoint(
            spec,
            "https://api.trustedrouter.com.example.net/v1/"
        ));

        let r =
            companion_resolve_saved_models("trustedrouter".into(), "".into(), "".into(), "".into());
        assert_eq!(r.model, "deepseek/deepseek-v4-flash");
        assert_eq!(
            companion_completion_limit_key("trustedrouter".into(), "".into()),
            "max_tokens"
        );
    }

    #[test]
    fn parse_model_list_drops_rows_trustedrouter_flags_as_not_chat() {
        let raw = r#"{"data": [
            {"id": "openai/text-embedding-3-small", "created": 0, "trustedrouter": {"supports_chat": false}},
            {"id": "google/veo-3.1", "created": 0, "trustedrouter": {"supports_chat": false}},
            {"id": "anthropic/claude-sonnet-5.5", "created": 0, "trustedrouter": {"supports_chat": true}},
            {"id": "deepseek/deepseek-v4-flash", "created": 0, "trustedrouter": {"supports_chat": true}},
            {"id": "vendor/unflagged"}
        ]}"#;
        let r = companion_parse_model_list("trustedrouter".into(), raw.into());
        assert_eq!(
            r.models,
            vec![
                "anthropic/claude-sonnet-5.5",
                "deepseek/deepseek-v4-flash",
                "vendor/unflagged"
            ]
        );
        assert_eq!(
            r.suggested_model.as_deref(),
            Some("deepseek/deepseek-v4-flash")
        );

        // Without the curated default, another DeepSeek Flash is still picked over the rest.
        let raw = r#"{"data": [
            {"id": "openai/gpt-6.1-terra", "trustedrouter": {"supports_chat": true}},
            {"id": "deepseek/deepseek-v4.1-flash", "trustedrouter": {"supports_chat": true}}
        ]}"#;
        let r = companion_parse_model_list("trustedrouter".into(), raw.into());
        assert_eq!(
            r.suggested_model.as_deref(),
            Some("deepseek/deepseek-v4.1-flash")
        );

        // Other providers keep every row, as before.
        let raw = r#"{"data": [{"id": "m", "trustedrouter": {"supports_chat": false}}]}"#;
        let r = companion_parse_model_list("openai".into(), raw.into());
        assert_eq!(r.models, vec!["m"]);
    }

    #[test]
    fn resolves_retired_defaults_only_on_official_endpoints() {
        let r = companion_resolve_saved_models(
            "openai".into(),
            "".into(),
            "".into(),
            "".into(),
        );
        assert_eq!(r.model, "gpt-5.4-mini");

        let r = companion_resolve_saved_models(
            "openai".into(),
            "https://api.openai.com/v1".into(),
            "gpt-5-mini".into(),
            "gpt-5-mini".into(),
        );
        assert_eq!(r.model, "gpt-5.4-mini");
        assert_eq!(r.fast_model, "gpt-5.4-mini");

        let gateway = companion_resolve_saved_models(
            "openai".into(),
            "https://example.invalid/v1/".into(),
            "gpt-5-mini".into(),
            "gpt-5-mini".into(),
        );
        assert_eq!(gateway.model, "gpt-5-mini");
        assert_eq!(gateway.fast_model, "gpt-5-mini");

        let claude = companion_resolve_saved_models(
            "claude".into(),
            "".into(),
            "claude-sonnet-4-5".into(),
            "claude-haiku-4-5".into(),
        );
        assert_eq!(claude.model, "claude-sonnet-4-6");
        assert_eq!(claude.fast_model, "claude-haiku-4-5");
    }

    #[test]
    fn completion_limit_key_uses_max_completion_tokens_only_for_direct_openai() {
        assert_eq!(
            companion_completion_limit_key("openai".into(), "".into()),
            "max_completion_tokens"
        );
        assert_eq!(
            companion_completion_limit_key("openai".into(), "https://api.openai.com/v1".into()),
            "max_completion_tokens"
        );
        assert_eq!(
            companion_completion_limit_key("openai".into(), "https://relay.example/v1".into()),
            "max_tokens"
        );
        assert_eq!(
            companion_completion_limit_key("deepseek".into(), "".into()),
            "max_tokens"
        );
    }

    #[test]
    fn fast_model_pairing_uses_word_tokens_so_gemini_pro_still_pairs() {
        assert_eq!(
            companion_resolve_fast_model("openrouter".into(), "openai/gpt-5.4".into(), "".into()),
            Some("openai/gpt-5.4-mini".into())
        );
        assert_eq!(
            companion_resolve_fast_model(
                "openrouter".into(),
                "anthropic/claude-sonnet-4.6".into(),
                "".into()
            ),
            Some("anthropic/claude-haiku-4.5".into())
        );
        // Previously broken because "gemini" contained substring "mini"!
        assert_eq!(
            companion_resolve_fast_model(
                "openrouter".into(),
                "google/gemini-2.5-pro".into(),
                "".into()
            ),
            Some("google/gemini-2.5-flash".into())
        );
        assert_eq!(
            companion_resolve_fast_model("gemini".into(), "gemini-2.5-pro".into(), "".into()),
            Some("gemini-2.5-flash".into())
        );
        assert_eq!(
            companion_resolve_fast_model("openai".into(), "gpt-5.4-mini".into(), "".into()),
            None
        );
    }

    #[test]
    fn parse_model_list_skips_non_chat_and_prefers_newest_family_when_default_retires() {
        let openai_future = r#"{
            "data": [
                {"id": "babbage-002", "created": 1692634615},
                {"id": "dall-e-3", "created": 1698785189},
                {"id": "text-embedding-3-small", "created": 1705948997},
                {"id": "whisper-1", "created": 1677532384},
                {"id": "gpt-4o-mini", "created": 1721172741},
                {"id": "gpt-5.6-mini-2026-11-01", "created": 1793500000},
                {"id": "gpt-5.6-mini", "created": 1793500000},
                {"id": "gpt-5.6-realtime-preview", "created": 1794000000},
                {"id": "gpt-5.6", "created": 1793500000}
            ]
        }"#;
        let res = companion_parse_model_list("openai".into(), openai_future.into());
        assert_eq!(res.suggested_model.as_deref(), Some("gpt-5.6-mini"));
        assert_eq!(res.models.len(), 9);

        // When current default is still live, keep the verified default.
        let openai_current = r#"{
            "data": [
                {"id": "babbage-002", "created": 1692634615},
                {"id": "gpt-5.4-mini", "created": 1773700000},
                {"id": "gpt-6.1-terra", "created": 1796000000}
            ]
        }"#;
        let res = companion_parse_model_list("openai".into(), openai_current.into());
        assert_eq!(res.suggested_model.as_deref(), Some("gpt-5.4-mini"));

        // Anthropic future retirement: picks newest claude-sonnet by created_at.
        let claude_future = r#"{
            "data": [
                {"id": "claude-opus-5-5", "created_at": "2027-01-15T00:00:00Z"},
                {"id": "claude-sonnet-5-5", "created_at": "2027-01-15T00:00:00Z"},
                {"id": "claude-haiku-5-5", "created_at": "2027-01-15T00:00:00Z"}
            ]
        }"#;
        let res = companion_parse_model_list("claude".into(), claude_future.into());
        assert_eq!(res.suggested_model.as_deref(), Some("claude-sonnet-5-5"));

        // Gemini models/ prefix stripped and non-chat embedding/imagen skipped.
        let gemini = r#"{
            "models": [
                {"name": "models/text-embedding-004"},
                {"name": "models/imagen-4.0-generate-001"},
                {"name": "models/gemini-3.0-flash"}
            ]
        }"#;
        let res = companion_parse_model_list("gemini".into(), gemini.into());
        assert_eq!(res.suggested_model.as_deref(), Some("gemini-3.0-flash"));
        assert_eq!(
            res.models,
            vec!["text-embedding-004", "imagen-4.0-generate-001", "gemini-3.0-flash"]
        );

        // Local Ollama preserves server order and skips embeddings.
        let ollama = r#"{"data":[{"id":"nomic-embed-text"},{"id":"qwen3:8b"},{"id":"llama3.2:latest"}]}"#;
        let res = companion_parse_model_list("ollama".into(), ollama.into());
        assert_eq!(res.suggested_model.as_deref(), Some("qwen3:8b"));
    }

    #[test]
    fn classify_http_error_uses_status_and_structured_codes() {
        let openai_404 = companion_classify_http_error(
            404,
            r#"{"error":{"message":"The model `gpt-5-mini` does not exist","type":"invalid_request_error","code":"model_not_found"}}"#.into(),
            true,
        );
        assert_eq!(openai_404.kind, CompanionHttpErrorKind::ModelUnavailable);
        assert_eq!(
            openai_404.message.as_deref(),
            Some("The model `gpt-5-mini` does not exist")
        );

        let claude_404 = companion_classify_http_error(
            404,
            r#"{"type":"error","error":{"type":"not_found_error","message":"model: claude-sonnet-4-5"}}"#.into(),
            true,
        );
        assert_eq!(claude_404.kind, CompanionHttpErrorKind::ModelUnavailable);

        // GET /models 404 is NOT classified as model_unavailable.
        let list_404 = companion_classify_http_error(404, r#"{"error":{"message":"not found"}}"#.into(), false);
        assert_eq!(list_404.kind, CompanionHttpErrorKind::Other);

        let quota = companion_classify_http_error(
            429,
            r#"{"error":{"code":"insufficient_quota","message":"You exceeded your current quota"}}"#.into(),
            true,
        );
        assert_eq!(quota.kind, CompanionHttpErrorKind::NoCredit);

        let auth = companion_classify_http_error(401, r#"{"error":{"message":"bad key"}}"#.into(), true);
        assert_eq!(auth.kind, CompanionHttpErrorKind::BadKey);
    }
}
