using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace Yuyue.Core;

public sealed record AiProviderPreset(
    string Id,
    string Name,
    string BaseUrl,
    string DefaultModel,
    bool NeedsKey,
    string Kind = "openai",
    string Group = "key",
    string KeyHint = "sk-…",
    string? Blurb = null,
    string Aliases = "",
    string DefaultKey = "",
    string DefaultFastModel = "",
    string KeyUrl = "",
    string? RetiredDefault = null)
{
    public bool UsesDefaultEndpoint(string? url) =>
        string.IsNullOrWhiteSpace(url) || url.Trim().TrimEnd('/') == BaseUrl.TrimEnd('/');
}

/// <summary>
/// 1:1 port of <c>apple/Yuyue/App/Companion.swift</c>, <c>CompanionProviders.swift</c>,
/// <c>OpenRouterSignIn.swift</c> &amp; <c>Reader/BookCompanion.swift</c>:
/// unified LLM client for 书伴, 声剧认人, 错字整理, 前情提要 &amp; 播客编辑部 with:
/// <list type="bullet">
/// <item>OpenRouter PKCE OAuth sign-in, Anthropic native <c>/v1/messages</c>, and OpenAI-compatible <c>/chat/completions</c></item>
/// <item>Fast-tier model routing with automatic HTTP 400/404 fallback to primary model</item>
/// <item>Anthropic &amp; OpenRouter Claude <c>cache_control: ephemeral</c> prompt caching (<see cref="SplitUtf8Prefix"/>)</item>
/// <item>30-day token usage accounting (<see cref="CompanionUsageLedger"/>) &amp; daily budget cap enforcement</item>
/// <item>Persistent per-book Q&amp;A disk cache (<c>companion/{bookId}.json</c>), dynamic <c>接着问</c> parsing &amp; <c>[n]</c> citations</item>
/// </list>
/// </summary>
public sealed class CompanionClient
{
    public static readonly IReadOnlyList<AiProviderPreset> Presets =
    [
        new("openrouter", "OpenRouter", "https://openrouter.ai/api/v1", "openrouter/auto", true,
            Group: "signIn", KeyHint: "sk-or-…", Blurb: "登录即可使用，一个账号支持数百款模型",
            KeyUrl: "https://openrouter.ai/keys"),
        new("claude", "Claude", "https://api.anthropic.com/v1", "claude-sonnet-4-6", true,
            Kind: "anthropic", KeyHint: "sk-ant-…", Aliases: "anthropic 克劳德",
            DefaultFastModel: "claude-haiku-4-5", RetiredDefault: "claude-sonnet-4-5", KeyUrl: "https://console.anthropic.com/settings/keys"),
        new("openai", "OpenAI", "https://api.openai.com/v1", "gpt-5.4-mini", true,
            Aliases: "chatgpt gpt", DefaultFastModel: "gpt-5.4-mini", RetiredDefault: "gpt-5-mini", KeyUrl: "https://platform.openai.com/api-keys"),
        new("gemini", "Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-2.5-flash", true,
            KeyHint: "AIza…", Aliases: "google 谷歌", DefaultFastModel: "gemini-2.5-flash", KeyUrl: "https://aistudio.google.com/apikey"),
        new("deepseek", "DeepSeek", "https://api.deepseek.com/v1", "deepseek-chat", true,
            Aliases: "深度求索", DefaultFastModel: "deepseek-chat", KeyUrl: "https://platform.deepseek.com/api_keys"),
        new("dashscope", "通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus", true,
            Aliases: "qwen 阿里 百炼 dashscope", DefaultFastModel: "qwen-turbo", KeyUrl: "https://bailian.console.aliyun.com/"),
        new("moonshot", "Kimi", "https://api.moonshot.cn/v1", "kimi-k2-turbo-preview", true,
            Aliases: "moonshot 月之暗面", DefaultFastModel: "kimi-k2-turbo-preview", KeyUrl: "https://platform.moonshot.cn/console/api-keys"),
        new("zhipu", "智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "glm-4.6", true,
            Aliases: "zhipu glm z.ai 清言", DefaultFastModel: "glm-4-flash", KeyUrl: "https://open.bigmodel.cn/usercenter/apikeys"),
        new("volcengine", "豆包", "https://ark.cn-beijing.volces.com/api/v3", "doubao-seed-1-6-250615", true,
            Aliases: "doubao 火山引擎 volcengine 字节", DefaultFastModel: "doubao-seed-1-6-flash-250615", KeyUrl: "https://console.volcengine.com/ark/region:ark+cn-beijing/apiKey"),
        new("siliconflow", "硅基流动", "https://api.siliconflow.cn/v1", "deepseek-ai/DeepSeek-V3", true,
            Aliases: "siliconflow", DefaultFastModel: "deepseek-ai/DeepSeek-V3", KeyUrl: "https://cloud.siliconflow.cn/account/ak"),
        new("minimax", "MiniMax", "https://api.minimaxi.com/v1", "MiniMax-M2", true,
            Aliases: "海螺 稀宇", DefaultFastModel: "MiniMax-M2", KeyUrl: "https://platform.minimaxi.com/user-center/basic-information/interface-key"),
        new("xai", "Grok", "https://api.x.ai/v1", "grok-4", true,
            KeyHint: "xai-…", Aliases: "xai", DefaultFastModel: "grok-3-mini", KeyUrl: "https://console.x.ai/"),
        new("mistral", "Mistral", "https://api.mistral.ai/v1", "mistral-small-latest", true,
            KeyHint: "", DefaultFastModel: "mistral-small-latest", KeyUrl: "https://console.mistral.ai/api-keys"),
        new("groq", "Groq", "https://api.groq.com/openai/v1", "llama-3.3-70b-versatile", true,
            KeyHint: "gsk_…", DefaultFastModel: "llama-3.1-8b-instant", KeyUrl: "https://console.groq.com/keys"),
        new("magpie", "magpie", "http://127.0.0.1:3425/v1", "claude-sonnet-4-5", false,
            Group: "local", KeyHint: "仅局域网访问需填写网关密钥",
            Blurb: "连接本机或局域网中的 magpie 模型网关", Aliases: "喜鹊 网关 gateway", DefaultKey: "magpie"),
        new("ollama", "Ollama", "http://localhost:11434/v1", "qwen2.5:7b", false,
            Group: "local", KeyHint: "无需填写"),
        new("lmstudio", "LM Studio", "http://localhost:1234/v1", "qwen2.5-7b-instruct", false,
            Group: "local", KeyHint: "无需填写"),
        new("custom", "自定义 OpenAI 接口", "", "", false,
            Group: "key", KeyHint: "选填"),
    ];

    private static readonly Regex CitationRx = new(@"\[e?(\d+)\]", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex ThinkBlockRx = new(@"<think>.*?</think>", RegexOptions.IgnoreCase | RegexOptions.Singleline | RegexOptions.Compiled);
    private static readonly Regex TrailingCiteOpenRx = new(@"\s*\[e?\d*$", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex TrailingMdTokenRx = new(@"(?:\*\*|\*|`|~~)$", RegexOptions.Compiled);
    private static readonly Regex HrLineRx = new(@"^\s*([-*_])\1{2,}\s*$", RegexOptions.Compiled);
    private static readonly Regex HeadingLineRx = new(@"^\s{0,3}#{1,6}\s+(.*)$", RegexOptions.Compiled);
    private static readonly Regex BulletLineRx = new(@"^\s*[-*•]\s+(.*)$", RegexOptions.Compiled);
    private static readonly Regex QuoteLineRx = new(@"^\s*>\s?(.*)$", RegexOptions.Compiled);
    private static readonly Regex InlineCitePrefixRx = new(@"\G\s?\[e?(\d+)\]", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    private static readonly Regex MultiBlankRx = new(@"\n{3,}", RegexOptions.Compiled);
    private static readonly HttpClient Http = new() { Timeout = System.TimeSpan.FromSeconds(240) };

    private readonly LibraryService _library;

    public CompanionClient(LibraryService library)
    {
        _library = library;
    }

    public static AiProviderPreset? FindPreset(string id) =>
        Presets.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));

    // Keep both the active selection and the saved per-provider settings in sync.
    // A gateway may still serve a model under the old name.
    internal static void ResolveSavedModels(DevicePrefs prefs)
    {
        foreach (var preset in Presets)
        {
            if (preset.RetiredDefault is not { } old) continue;
            string id = preset.Id;
            bool active = prefs.AiProvider == id;
            string? url = active ? prefs.AiBaseUrl : prefs.AiProviderUrls.GetValueOrDefault(id);
            if (!preset.UsesDefaultEndpoint(url)) continue;
            if (active && (string.IsNullOrWhiteSpace(prefs.AiModel) || prefs.AiModel == old))
                prefs.AiModel = preset.DefaultModel;
            if (prefs.AiProviderModels.GetValueOrDefault(id) == old)
                prefs.AiProviderModels[id] = preset.DefaultModel;
            if (prefs.AiProviderFastModels.GetValueOrDefault(id) == old)
                prefs.AiProviderFastModels[id] = preset.DefaultModel;
        }
    }

    internal static string CompletionLimitKey(string providerId, string baseUrl) =>
        providerId == "openai" && FindPreset(providerId)!.UsesDefaultEndpoint(baseUrl)
            ? "max_completion_tokens" : "max_tokens";

    public static string ReplyLanguage => L10n.IsEnglish ? "英文（English）" : L10n.IsTraditional ? "繁體中文" : "简体中文";

    public bool IsPaidCloudProvider(string? providerId = null, string? baseUrl = null)
    {
        string id = providerId ?? _library.Prefs.AiProvider;
        var preset = FindPreset(id);
        if (preset is not null)
            return preset.Group != "local";
        string u = (baseUrl ?? _library.Prefs.AiBaseUrl ?? "").ToLowerInvariant();
        if (u.Contains("localhost") || u.Contains("127.0.0.1") || u.Contains("192.168.") || u.Contains("10.0."))
            return false;
        return true;
    }

    public bool IsCurrentProviderPaidCloud => IsPaidCloudProvider(_library.Prefs.AiProvider, _library.Prefs.AiBaseUrl);

    public string CurrentProviderLabel
    {
        get
        {
            var p = _library.Prefs;
            var preset = FindPreset(p.AiProvider);
            string title = preset?.Name ?? (p.AiCustomProviderNames.TryGetValue(p.AiProvider, out var cn) ? cn : p.AiProvider);
            string model = !string.IsNullOrWhiteSpace(p.AiModel) ? p.AiModel.Trim() : (preset?.DefaultModel ?? "");
            return string.IsNullOrEmpty(model) ? title : $"{title} · {model}";
        }
    }

    /// <summary>
    /// 1:1 <c>CompanionConfig.resolvedFastModel</c>: picks the lighter/cheaper model for bulk tasks
    /// (drama speaker identification, homophone polish, recap), or <c>null</c> when already lightweight.
    /// </summary>
    public string? ResolvedFastModel(string? providerId = null, string? primaryModel = null)
    {
        string id = providerId ?? _library.Prefs.AiProvider;
        var preset = FindPreset(id);
        string model = (primaryModel ?? _library.Prefs.AiModel ?? preset?.DefaultModel ?? "").Trim();
        if (string.IsNullOrEmpty(model)) return null;

        if (_library.Prefs.AiProviderFastModels.TryGetValue(id, out var manual) && !string.IsNullOrWhiteSpace(manual))
        {
            string m = manual.Trim();
            return string.Equals(m, model, StringComparison.Ordinal) ? null : m;
        }

        string lower = model.ToLowerInvariant();
        if (lower.Contains("haiku") || lower.Contains("mini") || lower.Contains("nano")
            || lower.Contains("flash") || lower.Contains("turbo") || lower.Contains("small")
            || lower.Contains("instant") || lower.Contains("lite"))
            return null;

        if (string.Equals(id, "openrouter", StringComparison.OrdinalIgnoreCase))
        {
            if (lower.StartsWith("anthropic/claude-", StringComparison.Ordinal)) return "anthropic/claude-haiku-4.5";
            if (lower.StartsWith("openai/gpt-5", StringComparison.Ordinal)) return "openai/gpt-5.4-mini";
            if (lower.StartsWith("openai/gpt-4o", StringComparison.Ordinal)) return "openai/gpt-4o-mini";
            if (lower.StartsWith("google/gemini-2.5-pro", StringComparison.Ordinal) || lower.StartsWith("google/gemini-pro", StringComparison.Ordinal)) return "google/gemini-2.5-flash";
            if (lower.StartsWith("deepseek/deepseek-r1", StringComparison.Ordinal)) return "deepseek/deepseek-chat";
            return null;
        }

        string? cand = preset?.DefaultFastModel;
        return !string.IsNullOrWhiteSpace(cand) && !string.Equals(cand, model, StringComparison.Ordinal) ? cand : null;
    }

    public bool IsConfigured
    {
        get
        {
            var p = _library.Prefs;
            if (string.IsNullOrWhiteSpace(p.AiBaseUrl) || string.IsNullOrWhiteSpace(p.AiModel)) return false;
            var preset = FindPreset(p.AiProvider);
            if (preset is { NeedsKey: false } || p.AiProvider.StartsWith("custom.", StringComparison.OrdinalIgnoreCase))
                return true;
            return !string.IsNullOrWhiteSpace(_library.Secrets.Get($"ai.key.{p.AiProvider}"));
        }
    }

    public enum CompanionRichKind
    {
        Text,
        Bold,
        Italic,
        Code,
        Strike,
        Bullet,
        QuoteBar,
        Heading,
        Citation,
        Newline,
    }

    public readonly record struct CompanionRichSegment(CompanionRichKind Kind, string Text = "", int CitationIndex = 0);

    public enum CompanionUserScope
    {
        Read,
        WholeOnce,
        Whole,
    }

    public sealed record CompanionReferencedBook(string Id, string Title, string? Author = null);

    public sealed record CompanionSource(
        int Index,
        uint Section,
        uint Sentence,
        string Snippet,
        bool Later = false,
        string? Chapter = null,
        string? EvidenceId = null,
        uint? StartSentence = null,
        uint? StartOffset = null,
        uint? EndSentence = null,
        uint? EndOffset = null,
        string? BookId = null,
        string? BookTitle = null)
    {
        public TextSpan? ToTextSpan() =>
            StartSentence is uint s0 && StartOffset is uint o0 && EndSentence is uint s1 && EndOffset is uint o1
                ? new TextSpan(Section, new TextPoint(s0, o0), new TextPoint(s1, o1))
                : null;
    }

    public sealed record CompanionContextInfo(
        string Scope,
        int ExcerptCount,
        int ExcerptChars,
        int QuoteChars,
        int HistoryTurns,
        bool HasGlobalPrompt,
        long InputTokens,
        long CachedTokens,
        long OutputTokens,
        bool Estimated,
        IReadOnlyList<CompanionSource> Excerpts,
        string? CoveredRanges = null,
        int? ToolCallsUsed = null,
        string? CoverageNote = null,
        bool StrictTextOnly = false)
    {
        public long TotalInputTokens => InputTokens + CachedTokens;
    }

    public sealed record CompanionAnswer(
        string Text,
        IReadOnlyList<CompanionSource> Sources,
        IReadOnlyList<string>? NextQuestions = null,
        string? ProviderLabel = null,
        CompanionContextInfo? Context = null,
        bool OfferWholeOnce = false,
        string? CoverageNote = null,
        bool StrictTextOnly = false);

    public async Task<(bool Ok, string Message)> TestConnectionAsync()
    {
        try
        {
            var reply = await ChatAsync("用一个词回答：天空通常是什么颜色？", "你是一个简短的助手。", maxTokens: 64, source: UsageSource.Other);
            return (true, $"连接成功：{reply.Trim()}");
        }
        catch (Exception ex)
        {
            return (false, FormatErrorMessage(ex));
        }
    }

    /// <summary>
    /// Tests a specific provider's endpoint/key/model WITHOUT switching the user's active companion provider.
    /// </summary>
    public async Task<(bool Ok, string Message)> TestProviderAsync(string providerId, string baseUrl, string model, string apiKey)
    {
        try
        {
            var preset = FindPreset(providerId);
            string url = !string.IsNullOrWhiteSpace(baseUrl) ? baseUrl.Trim().TrimEnd('/') : (preset?.BaseUrl?.TrimEnd('/') ?? "");
            string mdl = !string.IsNullOrWhiteSpace(model) ? model.Trim() : (preset?.DefaultModel ?? "");
            string key = !string.IsNullOrWhiteSpace(apiKey) ? apiKey.Trim() : (preset?.DefaultKey ?? "");
            if (string.IsNullOrEmpty(url)) return (false, "未填写接口地址");
            if (string.IsNullOrEmpty(mdl)) return (false, "未选择模型");

            bool isAnthropic = preset?.Kind == "anthropic" || url.Contains("api.anthropic.com", StringComparison.OrdinalIgnoreCase);
            bool paid = IsPaidCloudProvider(providerId, url);
            string text = isAnthropic
                ? await SendAnthropicAsync(url, mdl, key, "你是一个简短的助手。", "用一个词回答：天空通常是什么颜色？", 64, 0, paid, UsageSource.Other, default)
                : await SendOpenAiAsync(providerId, url, mdl, key, "你是一个简短的助手。", "用一个词回答：天空通常是什么颜色？", 64, 0, paid, UsageSource.Other, default);
            return (true, $"连接成功：{text.Trim()}");
        }
        catch (Exception ex)
        {
            return (false, FormatErrorMessage(ex));
        }
    }

    /// <summary>
    /// Probes local Ollama (:11434), LM Studio (:1234), and magpie (:3425) endpoints in parallel (500 ms timeout)
    /// so Settings can highlight live local LLM servers automatically.
    /// </summary>
    public static async Task<Dictionary<string, IReadOnlyList<string>>> ProbeLocalProvidersAsync(CancellationToken ct = default)
    {
        var targets = new (string Id, string Url, string Key)[]
        {
            ("ollama", "http://127.0.0.1:11434/v1/models", ""),
            ("lmstudio", "http://127.0.0.1:1234/v1/models", ""),
            ("magpie", "http://127.0.0.1:3425/v1/models", "magpie"),
        };
        using var probe = new HttpClient { Timeout = System.TimeSpan.FromMilliseconds(550) };
        var result = new Dictionary<string, IReadOnlyList<string>>(StringComparer.OrdinalIgnoreCase);

        var tasks = targets.Select(async t =>
        {
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, t.Url);
                if (!string.IsNullOrEmpty(t.Key))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", t.Key);
                using var resp = await probe.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) return (t.Id, Models: (IReadOnlyList<string>?)null);
                string raw = await resp.Content.ReadAsStringAsync(ct);
                var ids = ParseModelList(raw);
                return (t.Id, Models: (IReadOnlyList<string>?)ids);
            }
            catch { return (t.Id, Models: (IReadOnlyList<string>?)null); }
        }).ToArray();

        foreach (var (id, models) in await Task.WhenAll(tasks))
        {
            if (models is not null) result[id] = models;
        }
        return result;
    }

    /// <summary>Removes <c>&lt;think&gt;…&lt;/think&gt;</c> blocks from reasoning models, reporting whether an unclosed block is still streaming.</summary>
    public static (string Visible, bool Thinking) StripThinking(string raw)
    {
        if (string.IsNullOrEmpty(raw)) return ("", false);
        string completed = ThinkBlockRx.Replace(raw, "");
        int openIdx = completed.IndexOf("<think>", StringComparison.OrdinalIgnoreCase);
        if (openIdx >= 0)
            return (completed[..openIdx].Trim(), true);
        return (completed.Trim(), false);
    }

    private static bool IsFollowUpLine(string line)
    {
        string t = line.Trim();
        return t.StartsWith("接着问：", StringComparison.Ordinal)
            || t.StartsWith("Follow-up:", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>Live preview string during SSE streaming: hides <c>&lt;think&gt;</c>, trailing <c>接着问</c> line, and partial <c>[e1</c> / <c>[n</c> tail.</summary>
    public static (string Visible, bool Thinking) FormatStreamingPreview(string raw)
    {
        var (cleaned, thinking) = StripThinking(raw);
        if (string.IsNullOrEmpty(cleaned)) return ("", thinking);

        var lines = cleaned.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n').ToList();
        if (lines.Count > 0 && IsFollowUpLine(lines[^1]))
            lines.RemoveAt(lines.Count - 1);

        string body = TrailingCiteOpenRx.Replace(string.Join("\n", lines), "").Trim();
        return (body, thinking);
    }

    private static string StripInlineMarkdownSimple(string line)
    {
        string s = Regex.Replace(line, @"\*\*(.+?)\*\*", "$1");
        s = Regex.Replace(s, @"__(.+?)__", "$1");
        s = Regex.Replace(s, @"`([^`\n]+)`", "$1");
        s = Regex.Replace(s, @"~~(.+?)~~", "$1");
        s = Regex.Replace(s, @"(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)", "$1");
        return s;
    }

    /// <summary>
    /// 1:1 port of <c>BookCompanion.richSegments</c>: parses headings, bullets, blockquotes, bold (CJK-safe),
    /// italic, inline code, strikethrough, and <c>[n]</c> citations into structured rendering segments.
    /// </summary>
    public static IReadOnlyList<CompanionRichSegment> ParseRichSegments(string rawText, bool streaming = false)
    {
        if (string.IsNullOrEmpty(rawText)) return [];
        string text = rawText.Replace("\r\n", "\n").Replace('\r', '\n');
        if (streaming)
            text = TrailingMdTokenRx.Replace(text, "");
        text = MultiBlankRx.Replace(text, "\n\n");

        string[] lines = text.Split('\n');
        var output = new List<CompanionRichSegment>(lines.Length * 2);

        for (int lineIdx = 0; lineIdx < lines.Length; lineIdx++)
        {
            if (lineIdx > 0) output.Add(new CompanionRichSegment(CompanionRichKind.Newline));
            string rawLine = lines[lineIdx];
            if (HrLineRx.IsMatch(rawLine)) continue;

            var hm = HeadingLineRx.Match(rawLine);
            if (hm.Success)
            {
                string title = StripInlineMarkdownSimple(hm.Groups[1].Value).Trim();
                if (!string.IsNullOrEmpty(title))
                    output.Add(new CompanionRichSegment(CompanionRichKind.Heading, title));
                continue;
            }

            string rest = rawLine;
            var bm = BulletLineRx.Match(rawLine);
            if (bm.Success)
            {
                output.Add(new CompanionRichSegment(CompanionRichKind.Bullet));
                rest = bm.Groups[1].Value;
            }
            else
            {
                var qm = QuoteLineRx.Match(rawLine);
                if (qm.Success)
                {
                    output.Add(new CompanionRichSegment(CompanionRichKind.QuoteBar));
                    rest = qm.Groups[1].Value;
                }
            }

            ParseInlineSegments(rest, output);
        }

        return output;
    }

    private static void ParseInlineSegments(string input, List<CompanionRichSegment> output)
    {
        int i = 0;
        int plainStart = 0;

        void FlushPlain(int end)
        {
            if (plainStart < end)
                output.Add(new CompanionRichSegment(CompanionRichKind.Text, input[plainStart..end]));
        }

        while (i < input.Length)
        {
            // 1. Citation `[n]` (with optional single leading space)
            if (input[i] == '[' || (char.IsWhiteSpace(input[i]) && i + 1 < input.Length && input[i + 1] == '['))
            {
                var cm = InlineCitePrefixRx.Match(input, i);
                if (cm.Success && cm.Index == i && int.TryParse(cm.Groups[1].Value, out int citeNum))
                {
                    FlushPlain(i);
                    output.Add(new CompanionRichSegment(CompanionRichKind.Citation, CitationIndex: citeNum));
                    i += cm.Length;
                    plainStart = i;
                    continue;
                }
            }

            // 2. Bold `**...**`
            if (i + 1 < input.Length && input[i] == '*' && input[i + 1] == '*')
            {
                int innerStart = i + 2;
                int close = input.IndexOf("**", innerStart, StringComparison.Ordinal);
                if (close > innerStart)
                {
                    FlushPlain(i);
                    string inner = input[innerStart..close];
                    if (CitationRx.IsMatch(inner))
                    {
                        var sub = new List<CompanionRichSegment>();
                        ParseInlineSegments(inner, sub);
                        foreach (var seg in sub)
                            output.Add(seg.Kind == CompanionRichKind.Text ? new CompanionRichSegment(CompanionRichKind.Bold, seg.Text) : seg);
                    }
                    else
                    {
                        output.Add(new CompanionRichSegment(CompanionRichKind.Bold, inner));
                    }
                    i = close + 2;
                    plainStart = i;
                    continue;
                }
            }

            // 3. Inline code `` `...` ``
            if (input[i] == '`')
            {
                int innerStart = i + 1;
                int close = input.IndexOf('`', innerStart);
                if (close > innerStart)
                {
                    FlushPlain(i);
                    output.Add(new CompanionRichSegment(CompanionRichKind.Code, input[innerStart..close]));
                    i = close + 1;
                    plainStart = i;
                    continue;
                }
            }

            // 4. Strikethrough `~~...~~`
            if (i + 1 < input.Length && input[i] == '~' && input[i + 1] == '~')
            {
                int innerStart = i + 2;
                int close = input.IndexOf("~~", innerStart, StringComparison.Ordinal);
                if (close > innerStart)
                {
                    FlushPlain(i);
                    output.Add(new CompanionRichSegment(CompanionRichKind.Strike, input[innerStart..close]));
                    i = close + 2;
                    plainStart = i;
                    continue;
                }
            }

            // 5. Italic `*...*`
            if (input[i] == '*' && (i + 1 >= input.Length || input[i + 1] != '*'))
            {
                int innerStart = i + 1;
                if (innerStart < input.Length && !char.IsWhiteSpace(input[innerStart]))
                {
                    int close = input.IndexOf('*', innerStart);
                    if (close > innerStart && !char.IsWhiteSpace(input[close - 1]))
                    {
                        int afterClose = close + 1;
                        if (afterClose == input.Length || input[afterClose] != '*')
                        {
                            FlushPlain(i);
                            output.Add(new CompanionRichSegment(CompanionRichKind.Italic, input[innerStart..close]));
                            i = afterClose;
                            plainStart = i;
                            continue;
                        }
                    }
                }
            }

            i++;
        }

        FlushPlain(input.Length);
    }

    /// <summary>
    /// 1:1 <c>Companion.answer</c> with budget gating, fast-tier model routing + HTTP 400/404 primary fallback,
    /// prompt caching, streaming usage tracking, and persistent 30-day ledger recording.
    /// </summary>
    public async Task<string> ChatAsync(
        string userPrompt,
        string? systemPrompt,
        int maxTokens = 1024,
        bool fast = false,
        int cachePrefixLen = 0,
        UsageSource source = UsageSource.Other,
        CancellationToken ct = default,
        Action<string>? onStreamRaw = null,
        Action<long, long, long, bool>? onUsage = null)
    {
        var p = _library.Prefs;
        var preset = FindPreset(p.AiProvider);
        var baseUrl = (p.AiBaseUrl?.Trim().TrimEnd('/') is { Length: > 0 } u ? u : preset?.BaseUrl?.TrimEnd('/')) ?? "";
        var primaryModel = (p.AiModel?.Trim() is { Length: > 0 } m ? m : preset?.DefaultModel) ?? "";
        var rawKey = _library.Secrets.Get($"ai.key.{p.AiProvider}");
        if (string.IsNullOrWhiteSpace(rawKey) && preset is { DefaultKey.Length: > 0 })
            rawKey = preset.DefaultKey;

        if (string.IsNullOrEmpty(baseUrl))
            throw new UserFacingException("尚未配置书伴服务，请在「设置 · 书伴」中添加服务商");
        if (string.IsNullOrEmpty(primaryModel))
            throw new UserFacingException("未选择模型");

        bool paid = IsPaidCloudProvider(p.AiProvider, baseUrl);
        _library.Usage.CheckLlmBudget(paid);

        string effectiveModel = primaryModel;
        if (fast && p.AiTierRoutingEnabled && ResolvedFastModel(p.AiProvider, primaryModel) is { Length: > 0 } lighter)
            effectiveModel = lighter;

        bool isAnthropic = preset?.Kind == "anthropic" || baseUrl.Contains("api.anthropic.com", StringComparison.OrdinalIgnoreCase);

        string text;
        try
        {
            text = isAnthropic
                ? await SendAnthropicAsync(baseUrl, effectiveModel, rawKey, systemPrompt, userPrompt, maxTokens, cachePrefixLen, paid, source, ct, onStreamRaw, onUsage)
                : await SendOpenAiAsync(p.AiProvider, baseUrl, effectiveModel, rawKey, systemPrompt, userPrompt, maxTokens, cachePrefixLen, paid, source, ct, onStreamRaw, onUsage);
        }
        catch (HttpStatusException ex) when (effectiveModel != primaryModel && (ex.StatusCode == 400 || ex.StatusCode == 404))
        {
            text = isAnthropic
                ? await SendAnthropicAsync(baseUrl, primaryModel, rawKey, systemPrompt, userPrompt, maxTokens, cachePrefixLen, paid, source, ct, onStreamRaw, onUsage)
                : await SendOpenAiAsync(p.AiProvider, baseUrl, primaryModel, rawKey, systemPrompt, userPrompt, maxTokens, cachePrefixLen, paid, source, ct, onStreamRaw, onUsage);
        }

        var trimmed = text.Trim();
        if (string.IsNullOrEmpty(trimmed))
            throw new UserFacingException("模型未返回内容，请调整提问方式后重试");
        return trimmed;
    }

    /// <summary>
    /// Splits <paramref name="text"/> at UTF-8 byte offset <paramref name="byteLen"/>, snapping cleanly to a
    /// valid Unicode char boundary so prompt cache prefixes never corrupt multi-byte characters.
    /// </summary>
    public static (string Prefix, string Suffix)? SplitUtf8Prefix(string text, int byteLen)
    {
        if (byteLen <= 0 || string.IsNullOrEmpty(text)) return null;
        byte[] bytes = Encoding.UTF8.GetBytes(text);
        if (byteLen >= bytes.Length) return null;

        int splitByte = byteLen;
        // Back up past UTF-8 continuation bytes (10xxxxxx)
        while (splitByte > 0 && (bytes[splitByte] & 0xC0) == 0x80)
            splitByte--;
        if (splitByte <= 0 || splitByte >= bytes.Length) return null;

        string prefix = Encoding.UTF8.GetString(bytes, 0, splitByte);
        string suffix = Encoding.UTF8.GetString(bytes, splitByte, bytes.Length - splitByte);
        if (prefix.Length == 0 || suffix.Length == 0) return null;
        return (prefix, suffix);
    }

    public static int EstimateTokens(string text)
    {
        int cjk = 0, other = 0;
        foreach (char ch in text)
        {
            if (ch >= 0x2E80) cjk++;
            else other++;
        }
        return Math.Max(1, (int)(cjk * 0.72 + other * 0.28));
    }

    private async Task<string> SendAnthropicAsync(
        string baseUrl, string model, string apiKey, string? systemPrompt, string userPrompt,
        int maxTokens, int cachePrefixLen, bool paid, UsageSource source, CancellationToken ct,
        Action<string>? onAccumulated = null,
        Action<long, long, long, bool>? onUsage = null)
    {
        string endpoint = baseUrl.EndsWith("/messages", StringComparison.OrdinalIgnoreCase)
            ? baseUrl
            : baseUrl.TrimEnd('/') + "/messages";
        bool stream = onAccumulated is not null || maxTokens > 2048;

        string sysText = systemPrompt ?? "";
        bool useCache = cachePrefixLen > 0 || Encoding.UTF8.GetByteCount(sysText) >= 1024;
        object? systemPayload = string.IsNullOrWhiteSpace(sysText)
            ? null
            : (useCache
                ? new object[] { new { type = "text", text = sysText, cache_control = new { type = "ephemeral" } } }
                : sysText);

        object userContent = SplitUtf8Prefix(userPrompt, cachePrefixLen) is { } parts
            ? new object[]
            {
                new { type = "text", text = parts.Prefix, cache_control = new { type = "ephemeral" } },
                new { type = "text", text = parts.Suffix },
            }
            : userPrompt;

        var bodyDict = new Dictionary<string, object>
        {
            ["model"] = model,
            ["max_tokens"] = maxTokens,
            ["messages"] = new[] { new { role = "user", content = userContent } },
            ["stream"] = stream,
        };
        if (systemPayload is not null)
            bodyDict["system"] = systemPayload;

        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        req.Headers.TryAddWithoutValidation("x-api-key", apiKey);
        req.Headers.TryAddWithoutValidation("anthropic-version", "2023-06-01");
        req.Content = new StringContent(JsonSerializer.Serialize(bodyDict), Encoding.UTF8, "application/json");

        if (stream)
        {
            long inTok = 0, outTok = 0, cachedTok = 0;
            string reply = await ReadSseStreamAsync(req, ev =>
            {
                string? kind = ev.TryGetProperty("type", out var tp) ? tp.GetString() : null;
                if (kind == "message_start" &&
                    ev.TryGetProperty("message", out var msg) &&
                    msg.TryGetProperty("usage", out var u))
                {
                    inTok = TryLong(u, "input_tokens") + TryLong(u, "cache_creation_input_tokens");
                    cachedTok = TryLong(u, "cache_read_input_tokens");
                }
                else if (kind == "message_delta" && ev.TryGetProperty("usage", out var ud))
                {
                    long o = TryLong(ud, "output_tokens");
                    if (o > 0) outTok = o;
                }
                if (kind == "content_block_delta" &&
                    ev.TryGetProperty("delta", out var delta) &&
                    delta.TryGetProperty("text", out var txt))
                {
                    return txt.GetString();
                }
                return null;
            }, ct, onAccumulated);

            bool est = false;
            if (inTok == 0 && outTok == 0)
            {
                inTok = EstimateTokens(sysText + userPrompt);
                outTok = EstimateTokens(reply);
                est = true;
            }
            _library.Usage.RecordLlm(inTok, outTok, cachedTok, paid, source);
            onUsage?.Invoke(inTok, outTok, cachedTok, est);
            return reply;
        }

        using var res = await Http.SendAsync(req, ct);
        var raw = await res.Content.ReadAsStringAsync(ct);
        EnsureSuccessOrThrow((int)res.StatusCode, raw);

        using var doc = JsonDocument.Parse(raw);
        var sb = new StringBuilder();
        if (doc.RootElement.TryGetProperty("content", out var blocks) && blocks.ValueKind == JsonValueKind.Array)
        {
            foreach (var b in blocks.EnumerateArray())
            {
                if (b.TryGetProperty("text", out var t) && t.GetString() is string s)
                    sb.Append(s);
            }
        }
        string replyText = sb.ToString();
        if (doc.RootElement.TryGetProperty("usage", out var usageEl))
        {
            long inTok = TryLong(usageEl, "input_tokens") + TryLong(usageEl, "cache_creation_input_tokens");
            long outTok = TryLong(usageEl, "output_tokens");
            long cachedTok = TryLong(usageEl, "cache_read_input_tokens");
            _library.Usage.RecordLlm(inTok, outTok, cachedTok, paid, source);
            onUsage?.Invoke(inTok, outTok, cachedTok, false);
        }
        else
        {
            long inTok = EstimateTokens(sysText + userPrompt);
            long outTok = EstimateTokens(replyText);
            _library.Usage.RecordLlm(inTok, outTok, 0, paid, source);
            onUsage?.Invoke(inTok, outTok, 0, true);
        }
        return replyText;
    }

    private async Task<string> SendOpenAiAsync(
        string providerId, string baseUrl, string model, string apiKey, string? systemPrompt, string userPrompt,
        int maxTokens, int cachePrefixLen, bool paid, UsageSource source, CancellationToken ct,
        Action<string>? onAccumulated = null,
        Action<long, long, long, bool>? onUsage = null)
    {
        string endpoint = baseUrl.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
            ? baseUrl
            : baseUrl.TrimEnd('/') + "/chat/completions";
        bool stream = onAccumulated is not null || maxTokens > 2048;
        bool isOpenRouterClaude = string.Equals(providerId, "openrouter", StringComparison.OrdinalIgnoreCase)
            && model.StartsWith("anthropic/", StringComparison.OrdinalIgnoreCase);

        var messages = new List<object>();
        if (isOpenRouterClaude && SplitUtf8Prefix(userPrompt, cachePrefixLen) is { } parts)
        {
            if (!string.IsNullOrWhiteSpace(systemPrompt))
                messages.Add(new { role = "system", content = new object[] { new { type = "text", text = systemPrompt, cache_control = new { type = "ephemeral" } } } });
            messages.Add(new
            {
                role = "user",
                content = new object[]
                {
                    new { type = "text", text = parts.Prefix, cache_control = new { type = "ephemeral" } },
                    new { type = "text", text = parts.Suffix },
                },
            });
        }
        else
        {
            if (!string.IsNullOrWhiteSpace(systemPrompt))
                messages.Add(new { role = "system", content = systemPrompt });
            messages.Add(new { role = "user", content = userPrompt });
        }

        var payloadObj = new Dictionary<string, object>
        {
            ["model"] = model,
            ["temperature"] = 0.3,
            [CompletionLimitKey(providerId, baseUrl)] = maxTokens,
            ["stream"] = stream,
            ["messages"] = messages,
        };
        if (stream && providerId is "openai" or "deepseek" or "openrouter" or "dashscope" or "moonshot")
            payloadObj["stream_options"] = new { include_usage = true };

        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        if (!string.IsNullOrWhiteSpace(apiKey))
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        req.Content = new StringContent(JsonSerializer.Serialize(payloadObj), Encoding.UTF8, "application/json");

        if (stream)
        {
            long inTok = 0, outTok = 0, cachedTok = 0;
            string reply = await ReadSseStreamAsync(req, ev =>
            {
                if (ev.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
                {
                    var parsed = ParseOpenAiUsage(u);
                    if (parsed.Input > 0) inTok = parsed.Input;
                    if (parsed.Output > 0) outTok = parsed.Output;
                    if (parsed.Cached > 0) cachedTok = parsed.Cached;
                }
                if (ev.TryGetProperty("choices", out var ch) && ch.ValueKind == JsonValueKind.Array && ch.GetArrayLength() > 0)
                {
                    var first = ch[0];
                    if (first.TryGetProperty("delta", out var d) && d.TryGetProperty("content", out var c) && c.ValueKind == JsonValueKind.String)
                        return c.GetString();
                }
                return null;
            }, ct, onAccumulated);

            bool est = false;
            if (inTok == 0 && outTok == 0)
            {
                inTok = EstimateTokens((systemPrompt ?? "") + userPrompt);
                outTok = EstimateTokens(reply);
                est = true;
            }
            _library.Usage.RecordLlm(inTok, outTok, cachedTok, paid, source);
            onUsage?.Invoke(inTok, outTok, cachedTok, est);
            return reply;
        }

        using var res = await Http.SendAsync(req, ct);
        var raw = await res.Content.ReadAsStringAsync(ct);
        EnsureSuccessOrThrow((int)res.StatusCode, raw);

        using var doc = JsonDocument.Parse(raw);
        string replyText = doc.RootElement
            .GetProperty("choices")[0]
            .GetProperty("message")
            .GetProperty("content")
            .GetString() ?? "";

        if (doc.RootElement.TryGetProperty("usage", out var usageEl) && usageEl.ValueKind == JsonValueKind.Object)
        {
            var parsed = ParseOpenAiUsage(usageEl);
            _library.Usage.RecordLlm(parsed.Input, parsed.Output, parsed.Cached, paid, source);
            onUsage?.Invoke(parsed.Input, parsed.Output, parsed.Cached, false);
        }
        else
        {
            long inTok = EstimateTokens((systemPrompt ?? "") + userPrompt);
            long outTok = EstimateTokens(replyText);
            _library.Usage.RecordLlm(inTok, outTok, 0, paid, source);
            onUsage?.Invoke(inTok, outTok, 0, true);
        }
        return replyText;
    }

    internal static (long Input, long Output, long Cached) ParseOpenAiUsage(JsonElement u)
    {
        long prompt = TryLong(u, "prompt_tokens");
        if (prompt == 0) prompt = TryLong(u, "input_tokens");
        long completion = TryLong(u, "completion_tokens");
        if (completion == 0) completion = TryLong(u, "output_tokens");
        long cached = 0;
        if (u.TryGetProperty("prompt_tokens_details", out var details) && details.ValueKind == JsonValueKind.Object)
            cached = TryLong(details, "cached_tokens");
        if (cached == 0) cached = TryLong(u, "prompt_cache_hit_tokens");
        if (cached == 0) cached = TryLong(u, "cache_read_input_tokens");
        return (Math.Max(0, prompt - cached), completion, cached);
    }

    private static long TryLong(JsonElement obj, string prop)
    {
        if (obj.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt64(out long n))
            return n;
        return 0;
    }

    private static async Task<string> ReadSseStreamAsync(
        HttpRequestMessage req, Func<JsonElement, string?> extractDelta, CancellationToken ct,
        Action<string>? onAccumulated = null)
    {
        using var res = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
        if (!res.IsSuccessStatusCode)
        {
            var errBody = await res.Content.ReadAsStringAsync(ct);
            EnsureSuccessOrThrow((int)res.StatusCode, errBody);
        }

        using var stream = await res.Content.ReadAsStreamAsync(ct);
        using var reader = new StreamReader(stream, Encoding.UTF8);
        var sb = new StringBuilder();
        while (await reader.ReadLineAsync(ct) is string line)
        {
            if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
            var data = line[5..].Trim();
            if (data == "[DONE]") break;
            try
            {
                using var doc = JsonDocument.Parse(data);
                if (extractDelta(doc.RootElement) is { Length: > 0 } piece)
                {
                    sb.Append(piece);
                    onAccumulated?.Invoke(sb.ToString());
                }
            }
            catch { }
        }
        return sb.ToString();
    }

    public async Task<IReadOnlyList<string>> ListModelsAsync(string providerId, string? overrideUrl = null, string? overrideKey = null)
    {
        var preset = FindPreset(providerId);
        string baseUrl = (overrideUrl?.Trim().TrimEnd('/') is { Length: > 0 } u
            ? u
            : (_library.Prefs.AiProviderUrls.TryGetValue(providerId, out var saved) && !string.IsNullOrWhiteSpace(saved)
                ? saved.Trim().TrimEnd('/')
                : preset?.BaseUrl?.TrimEnd('/'))) ?? "";
        if (string.IsNullOrEmpty(baseUrl)) return [];

        string key = overrideKey ?? _library.Secrets.Get($"ai.key.{providerId}");
        if (string.IsNullOrWhiteSpace(key) && preset is { DefaultKey.Length: > 0 })
            key = preset.DefaultKey;

        string endpoint = baseUrl.EndsWith("/models", StringComparison.OrdinalIgnoreCase)
            ? baseUrl
            : baseUrl + "/models";

        using var cts = new CancellationTokenSource(System.TimeSpan.FromSeconds(15));
        using var req = new HttpRequestMessage(HttpMethod.Get, endpoint);
        bool isAnthropic = preset?.Kind == "anthropic" || baseUrl.Contains("api.anthropic.com", StringComparison.OrdinalIgnoreCase);
        if (isAnthropic)
        {
            req.Headers.TryAddWithoutValidation("x-api-key", key);
            req.Headers.TryAddWithoutValidation("anthropic-version", "2023-06-01");
        }
        else if (!string.IsNullOrWhiteSpace(key))
        {
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        }

        using var res = await Http.SendAsync(req, cts.Token);
        if (!res.IsSuccessStatusCode) return [];
        var raw = await res.Content.ReadAsStringAsync(cts.Token);
        var parsed = ParseModelList(raw);
        if (parsed.Count > 0)
            SaveCachedModels(providerId, parsed);
        return parsed;
    }

    public IReadOnlyList<string> GetCachedModels(string providerId) =>
        _library.Prefs.CachedAiProviderModels.TryGetValue(providerId, out var list) && list is { Count: > 0 }
            ? list
            : Array.Empty<string>();

    public void SaveCachedModels(string providerId, IReadOnlyList<string> models)
    {
        if (string.IsNullOrWhiteSpace(providerId) || models.Count == 0) return;
        _library.Prefs.CachedAiProviderModels[providerId] = models
            .Where(m => !string.IsNullOrWhiteSpace(m))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Take(250)
            .ToList();
        _library.SavePrefs();
    }

    public bool IsModelStarred(string providerId, string modelId) =>
        _library.Prefs.StarredAiModels.Contains($"{providerId}:{modelId}", StringComparer.OrdinalIgnoreCase);

    public bool ToggleStarModel(string providerId, string modelId)
    {
        string key = $"{providerId}:{modelId}";
        int idx = _library.Prefs.StarredAiModels.FindIndex(x => string.Equals(x, key, StringComparison.OrdinalIgnoreCase));
        bool starred;
        if (idx >= 0)
        {
            _library.Prefs.StarredAiModels.RemoveAt(idx);
            starred = false;
        }
        else
        {
            _library.Prefs.StarredAiModels.Insert(0, key);
            starred = true;
        }
        _library.SavePrefs();
        return starred;
    }

    public void RecordModelUsed(string providerId, string modelId)
    {
        if (string.IsNullOrWhiteSpace(providerId) || string.IsNullOrWhiteSpace(modelId)) return;
        if (!_library.Prefs.AiRecentModels.TryGetValue(providerId, out var rec))
        {
            rec = [];
            _library.Prefs.AiRecentModels[providerId] = rec;
        }
        rec.RemoveAll(x => string.Equals(x, modelId, StringComparison.OrdinalIgnoreCase));
        rec.Insert(0, modelId);
        if (rec.Count > 5) rec.RemoveRange(5, rec.Count - 5);

        string gKey = $"{providerId}:{modelId}";
        _library.Prefs.GlobalRecentAiModels.RemoveAll(x => string.Equals(x, gKey, StringComparison.OrdinalIgnoreCase));
        _library.Prefs.GlobalRecentAiModels.Insert(0, gKey);
        if (_library.Prefs.GlobalRecentAiModels.Count > 12)
            _library.Prefs.GlobalRecentAiModels.RemoveRange(12, _library.Prefs.GlobalRecentAiModels.Count - 12);
        _library.SavePrefs();
    }

    public static string InferModelMaker(string modelId)
    {
        string m = (modelId ?? "").Trim().ToLowerInvariant();
        if (m.Contains("claude") || m.StartsWith("anthropic/")) return "Anthropic";
        if (m.Contains("gpt") || m.StartsWith("openai/")
            || System.Text.RegularExpressions.Regex.IsMatch(m, @"(?:^|[/-])o[134](?:$|[-.])")) return "OpenAI";
        if (m.Contains("gemini") || m.StartsWith("google/")) return "Google";
        if (m.Contains("deepseek")) return "DeepSeek";
        if (m.Contains("qwen") || m.Contains("qwq")) return "Qwen";
        if (m.Contains("kimi") || m.Contains("moonshot")) return "Moonshot";
        if (m.Contains("glm") || m.Contains("zhipu")) return "Zhipu";
        if (m.Contains("doubao") || m.Contains("seed-")) return "Doubao";
        if (m.Contains("minimax")) return "MiniMax";
        if (m.Contains("llama") || m.StartsWith("meta-llama/")) return "Meta";
        if (m.Contains("mistral") || m.Contains("mixtral")) return "Mistral";
        if (m.Contains("grok") || m.StartsWith("x-ai/")) return "xAI";
        return "其他";
    }

    public static string? InferRouteBadge(string providerId, string modelId)
    {
        string m = (modelId ?? "").ToLowerInvariant();
        if (providerId is "ollama" or "lmstudio") return "本机";
        if (providerId is "openrouter" or "siliconflow")
            return m.EndsWith(":free", StringComparison.Ordinal) ? "免费路由" : "聚合路由";
        return "直连";
    }

    private static IReadOnlyList<string> ParseModelList(string raw)
    {
        using var doc = JsonDocument.Parse(raw);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var list = new List<string>();

        void AddModelId(string? id)
        {
            if (string.IsNullOrWhiteSpace(id)) return;
            string clean = id.StartsWith("models/", StringComparison.Ordinal) ? id[7..] : id;
            if (!string.IsNullOrWhiteSpace(clean) && seen.Add(clean))
                list.Add(clean);
        }

        var root = doc.RootElement;
        if (root.ValueKind == JsonValueKind.Object)
        {
            JsonElement arr = default;
            bool hasArr = (root.TryGetProperty("data", out arr) && arr.ValueKind == JsonValueKind.Array)
                || (root.TryGetProperty("models", out arr) && arr.ValueKind == JsonValueKind.Array);
            if (hasArr)
            {
                foreach (var item in arr.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String) AddModelId(item.GetString());
                    else if (item.ValueKind == JsonValueKind.Object)
                    {
                        if (item.TryGetProperty("id", out var idProp)) AddModelId(idProp.GetString());
                        else if (item.TryGetProperty("name", out var nameProp)) AddModelId(nameProp.GetString());
                    }
                }
            }
        }
        else if (root.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in root.EnumerateArray())
            {
                if (item.ValueKind == JsonValueKind.String) AddModelId(item.GetString());
                else if (item.ValueKind == JsonValueKind.Object)
                {
                    if (item.TryGetProperty("id", out var idProp)) AddModelId(idProp.GetString());
                    else if (item.TryGetProperty("name", out var nameProp)) AddModelId(nameProp.GetString());
                }
            }
        }

        list.Sort(StringComparer.OrdinalIgnoreCase);
        return list;
    }

    public static async Task<string> SignInWithOpenRouterAsync(CancellationToken ct = default)
    {
        string verifier = Base64Url(RandomNumberGenerator.GetBytes(32));
        string challenge = Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(verifier)));
        string state = Guid.NewGuid().ToString("D");

        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        int port = ((IPEndPoint)listener.LocalEndpoint).Port;

        string callbackUrl = $"http://localhost:{port}/callback";
        string authUrl = $"https://openrouter.ai/auth" +
            $"?callback_url={Uri.EscapeDataString(callbackUrl)}" +
            $"&code_challenge={Uri.EscapeDataString(challenge)}" +
            $"&code_challenge_method=S256" +
            $"&state={Uri.EscapeDataString(state)}" +
            $"&key_label={Uri.EscapeDataString("语阅 · 书伴")}";

        Process.Start(new ProcessStartInfo(authUrl) { UseShellExecute = true });

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(System.TimeSpan.FromMinutes(3));

        string? code = null;
        while (!timeoutCts.IsCancellationRequested)
        {
            using var client = await listener.AcceptTcpClientAsync(timeoutCts.Token);
            using var net = client.GetStream();
            var buf = new byte[16 * 1024];
            int read = await net.ReadAsync(buf.AsMemory(0, buf.Length), timeoutCts.Token);
            if (read <= 0) continue;

            string reqText = Encoding.UTF8.GetString(buf, 0, read);
            string target = reqText.Split(' ').Skip(1).FirstOrDefault() ?? "";
            if (!target.StartsWith("/callback", StringComparison.Ordinal))
            {
                byte[] ignore = Encoding.UTF8.GetBytes("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n");
                await net.WriteAsync(ignore, timeoutCts.Token);
                continue;
            }

            var query = ParseQueryString(target);
            query.TryGetValue("code", out var gotCode);
            query.TryGetValue("state", out var gotState);
            bool ok = !string.IsNullOrEmpty(gotCode) && gotState == state;

            string pageMsg = ok ? "已完成 OpenRouter 登录，现在可以返回语阅。" : "登录未完成，请返回语阅重试。";
            byte[] html = Encoding.UTF8.GetBytes(
                $"<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><body style='font:16px \"Microsoft YaHei UI\",sans-serif;padding:48px 24px;text-align:center'>{pageMsg}</body>");
            byte[] head = Encoding.UTF8.GetBytes(
                $"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {html.Length}\r\nConnection: close\r\n\r\n");
            await net.WriteAsync(head, timeoutCts.Token);
            await net.WriteAsync(html, timeoutCts.Token);
            await net.FlushAsync(timeoutCts.Token);

            if (!ok) throw new UserFacingException("未能获取 OpenRouter 授权密钥，请重新登录");
            code = gotCode;
            break;
        }

        listener.Stop();
        if (string.IsNullOrEmpty(code))
            throw new OperationCanceledException("已取消登录");

        using var exchReq = new HttpRequestMessage(HttpMethod.Post, "https://openrouter.ai/api/v1/auth/keys")
        {
            Content = new StringContent(
                JsonSerializer.Serialize(new
                {
                    code,
                    code_verifier = verifier,
                    code_challenge_method = "S256",
                }),
                Encoding.UTF8,
                "application/json"),
        };
        using var exchRes = await Http.SendAsync(exchReq, ct);
        var exchBody = await exchRes.Content.ReadAsStringAsync(ct);
        if (!exchRes.IsSuccessStatusCode)
            throw new UserFacingException("未能获取 OpenRouter 授权密钥，请重新登录");

        using var keyDoc = JsonDocument.Parse(exchBody);
        var key = keyDoc.RootElement.TryGetProperty("key", out var kp) ? kp.GetString() : null;
        if (string.IsNullOrWhiteSpace(key))
            throw new UserFacingException("未能获取 OpenRouter 授权密钥，请重新登录");
        return key;
    }

    public enum CompanionErrorKind
    {
        Other,
        BadKey,
        NoCredit,
        RateLimited,
    }

    public sealed class HttpStatusException : InvalidOperationException
    {
        public int StatusCode { get; }
        public CompanionErrorKind Kind { get; }
        public HttpStatusException(int statusCode, string message, CompanionErrorKind kind = CompanionErrorKind.Other) : base(message)
        {
            StatusCode = statusCode;
            Kind = kind;
        }
    }

    public static bool IsFatalModelError(Exception? ex) => ex switch
    {
        BudgetExceededException => true,
        HttpStatusException http => http.Kind is CompanionErrorKind.BadKey or CompanionErrorKind.NoCredit,
        _ => false,
    };

    private static void EnsureSuccessOrThrow(int code, string raw)
    {
        if (code is >= 200 and < 300) return;

        string? msg = null;
        string? errorCode = null;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (doc.RootElement.TryGetProperty("error", out var err))
            {
                if (err.ValueKind == JsonValueKind.Object)
                {
                    msg = err.TryGetProperty("message", out var mp) ? mp.GetString() : null;
                    errorCode = err.TryGetProperty("code", out var cp) && cp.ValueKind == JsonValueKind.String
                        ? cp.GetString()
                        : null;
                }
                else if (err.ValueKind == JsonValueKind.String)
                {
                    msg = err.GetString();
                }
            }
            else if (doc.RootElement.TryGetProperty("message", out var topMsg))
            {
                msg = topMsg.GetString();
            }
        }
        catch { }

        throw code switch
        {
            401 or 403 => new HttpStatusException(code, "密钥无效或已过期，请在「设置 · 书伴」中重新填写", CompanionErrorKind.BadKey),
            402 => new HttpStatusException(code, "账户余额不足，请检查服务商余额", CompanionErrorKind.NoCredit),
            429 when string.Equals(errorCode, "insufficient_quota", StringComparison.OrdinalIgnoreCase) =>
                new HttpStatusException(code, "账户余额不足，请检查服务商余额", CompanionErrorKind.NoCredit),
            429 or 529 => new HttpStatusException(code, "请求过于频繁，请稍后再试", CompanionErrorKind.RateLimited),
            _ => new HttpStatusException(
                code,
                string.IsNullOrWhiteSpace(msg)
                    ? $"服务器返回错误（{code}）"
                    : $"服务器返回错误（{code}）：{(msg.Length > 180 ? msg[..180] : msg)}"),
        };
    }

    public static string FormatErrorMessage(Exception ex) => ex switch
    {
        TaskCanceledException => L10n.T("请求超时，请稍后重试"),
        HttpRequestException => L10n.T("无法连接服务器，请检查接口地址与网络"),
        _ => UserErrorFormatter.Format(ex, "请求未能完成，请稍后重试"),
    };

    private static string Base64Url(byte[] data) =>
        Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    private static Dictionary<string, string> ParseQueryString(string pathAndQuery)
    {
        var map = new Dictionary<string, string>(StringComparer.Ordinal);
        int qIdx = pathAndQuery.IndexOf('?');
        if (qIdx < 0 || qIdx + 1 >= pathAndQuery.Length) return map;
        foreach (var pair in pathAndQuery[(qIdx + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = pair.IndexOf('=');
            if (eq > 0)
                map[Uri.UnescapeDataString(pair[..eq])] = Uri.UnescapeDataString(pair[(eq + 1)..]);
        }
        return map;
    }

    // ---------- Redesigned Book Companion: Tool-Calling Adapters & Core-Driven Turn Loop ----------

    public sealed class ToolsUnsupportedException : InvalidOperationException
    {
        public ToolsUnsupportedException(string? detail) : base(detail ?? "tools unsupported") { }
    }

    public sealed record CompanionToolCall(string CallId, string Name, string ArgumentsJson);

    public sealed record CompanionChatMessage(
        string Role,
        string Content,
        IReadOnlyList<CompanionToolCall>? ToolCalls = null,
        string? ToolCallId = null,
        string? ToolName = null);

    public sealed record CompanionTurnStepResult(
        string Text,
        IReadOnlyList<CompanionToolCall> ToolCalls,
        string? FinishReason,
        long InputTokens,
        long OutputTokens,
        long CachedTokens,
        bool Estimated);

    public delegate Task<CompanionTurnStepResult> CompanionChatTurnTransport(
        IReadOnlyList<CompanionChatMessage> messages,
        IReadOnlyList<CompanionToolSpec> tools,
        int maxTokens,
        Action<string>? onStream,
        CancellationToken ct);

    private string CurrentEndpointCapabilityKey()
    {
        var p = _library.Prefs;
        string url = (p.AiBaseUrl ?? "").Trim().ToLowerInvariant();
        return $"{p.AiProvider.ToLowerInvariant()}|{url}|{p.AiModel.Trim().ToLowerInvariant()}";
    }

    public CompanionCapability GetEndpointCapability()
    {
        string key = CurrentEndpointCapabilityKey();
        if (_library.Prefs.CompanionEndpointToolCaps.TryGetValue(key, out string? val))
        {
            if (string.Equals(val, "plain", StringComparison.OrdinalIgnoreCase))
                return CompanionCapability.PlainText;
            if (string.Equals(val, "tool", StringComparison.OrdinalIgnoreCase))
                return CompanionCapability.ToolCalling;
        }
        return IsCurrentProviderPaidCloud ? CompanionCapability.ToolCalling : CompanionCapability.PlainText;
    }

    public void MarkEndpointToolsUnsupported()
    {
        _library.Prefs.CompanionEndpointToolCaps[CurrentEndpointCapabilityKey()] = "plain";
        _library.SavePrefs();
    }

    public sealed class CompanionOpenAISSEAccumulator
    {
        private sealed class PartialCall
        {
            public string Id = "";
            public string Name = "";
            public readonly StringBuilder Args = new();
        }

        private readonly StringBuilder _text = new();
        private readonly Dictionary<int, PartialCall> _calls = new();
        public string? FinishReason { get; private set; }
        public long InputTokens { get; private set; }
        public long OutputTokens { get; private set; }
        public long CachedTokens { get; private set; }
        public string Text => _text.ToString();

        public string? Ingest(JsonElement ev)
        {
            if (ev.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
            {
                var parsed = ParseOpenAiUsage(u);
                if (parsed.Input > 0) InputTokens = parsed.Input;
                if (parsed.Output > 0) OutputTokens = parsed.Output;
                if (parsed.Cached > 0) CachedTokens = parsed.Cached;
            }
            if (!ev.TryGetProperty("choices", out var ch) || ch.ValueKind != JsonValueKind.Array || ch.GetArrayLength() == 0)
                return null;
            var first = ch[0];
            if (first.TryGetProperty("finish_reason", out var fr) && fr.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(fr.GetString()))
                FinishReason = fr.GetString();
            if (!first.TryGetProperty("delta", out var delta) || delta.ValueKind != JsonValueKind.Object)
                return null;

            if (delta.TryGetProperty("tool_calls", out var tcs) && tcs.ValueKind == JsonValueKind.Array)
            {
                foreach (var td in tcs.EnumerateArray())
                {
                    int idx = td.TryGetProperty("index", out var ip) && ip.ValueKind == JsonValueKind.Number ? ip.GetInt32() : 0;
                    if (!_calls.TryGetValue(idx, out var p))
                    {
                        p = new PartialCall();
                        _calls[idx] = p;
                    }
                    if (td.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(idp.GetString()))
                        p.Id = idp.GetString()!;
                    if (td.TryGetProperty("function", out var fn) && fn.ValueKind == JsonValueKind.Object)
                    {
                        if (fn.TryGetProperty("name", out var np) && np.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(np.GetString()))
                            p.Name += np.GetString();
                        if (fn.TryGetProperty("arguments", out var ap) && ap.ValueKind == JsonValueKind.String)
                            p.Args.Append(ap.GetString());
                    }
                }
            }

            if (delta.TryGetProperty("content", out var c) && c.ValueKind == JsonValueKind.String)
            {
                string piece = c.GetString() ?? "";
                if (piece.Length > 0)
                {
                    _text.Append(piece);
                    return piece;
                }
            }
            return null;
        }

        public void IngestNonStreaming(JsonElement doc)
        {
            if (doc.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
            {
                var parsed = ParseOpenAiUsage(u);
                InputTokens = parsed.Input;
                OutputTokens = parsed.Output;
                CachedTokens = parsed.Cached;
            }
            if (!doc.TryGetProperty("choices", out var ch) || ch.ValueKind != JsonValueKind.Array || ch.GetArrayLength() == 0)
                return;
            var first = ch[0];
            if (first.TryGetProperty("finish_reason", out var fr) && fr.ValueKind == JsonValueKind.String)
                FinishReason = fr.GetString();
            if (!first.TryGetProperty("message", out var msg) || msg.ValueKind != JsonValueKind.Object)
                return;
            if (msg.TryGetProperty("content", out var cp) && cp.ValueKind == JsonValueKind.String)
            {
                _text.Clear();
                _text.Append(cp.GetString());
            }
            if (msg.TryGetProperty("tool_calls", out var tcs) && tcs.ValueKind == JsonValueKind.Array)
            {
                int i = 0;
                foreach (var tc in tcs.EnumerateArray())
                {
                    if (tc.TryGetProperty("function", out var fn) && fn.ValueKind == JsonValueKind.Object)
                    {
                        var p = new PartialCall
                        {
                            Id = tc.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(idp.GetString()) ? idp.GetString()! : $"call_{i}",
                            Name = fn.TryGetProperty("name", out var np) && np.ValueKind == JsonValueKind.String ? (np.GetString() ?? "") : "",
                        };
                        string a = fn.TryGetProperty("arguments", out var ap) && ap.ValueKind == JsonValueKind.String ? (ap.GetString() ?? "{}") : "{}";
                        p.Args.Append(a);
                        _calls[i] = p;
                    }
                    i++;
                }
            }
        }

        public CompanionTurnStepResult FinalizeStep()
        {
            var built = _calls
                .OrderBy(kv => kv.Key)
                .Where(kv => !string.IsNullOrEmpty(kv.Value.Name))
                .Select(kv => new CompanionToolCall(
                    string.IsNullOrEmpty(kv.Value.Id) ? $"call_{kv.Key}" : kv.Value.Id,
                    kv.Value.Name,
                    string.IsNullOrWhiteSpace(kv.Value.Args.ToString()) ? "{}" : kv.Value.Args.ToString().Trim()))
                .ToArray();
            return new CompanionTurnStepResult(Text, built, FinishReason, InputTokens, OutputTokens, CachedTokens, Estimated: false);
        }
    }

    public sealed class CompanionAnthropicSSEAccumulator
    {
        private sealed class BlockCall
        {
            public string Id = "";
            public string Name = "";
            public readonly StringBuilder Json = new();
        }

        private readonly StringBuilder _text = new();
        private readonly Dictionary<int, BlockCall> _blocks = new();
        public string? FinishReason { get; private set; }
        public long InputTokens { get; private set; }
        public long OutputTokens { get; private set; }
        public long CachedTokens { get; private set; }
        public string Text => _text.ToString();

        public string? Ingest(JsonElement ev)
        {
            string type = ev.TryGetProperty("type", out var tp) && tp.ValueKind == JsonValueKind.String ? (tp.GetString() ?? "") : "";
            switch (type)
            {
                case "message_start":
                    if (ev.TryGetProperty("message", out var msg) && msg.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
                    {
                        InputTokens = TryLong(u, "input_tokens") + TryLong(u, "cache_creation_input_tokens");
                        CachedTokens = TryLong(u, "cache_read_input_tokens");
                    }
                    break;
                case "content_block_start":
                    if (ev.TryGetProperty("index", out var ip) && ip.ValueKind == JsonValueKind.Number
                        && ev.TryGetProperty("content_block", out var cb) && cb.ValueKind == JsonValueKind.Object
                        && cb.TryGetProperty("type", out var cbt) && cbt.GetString() == "tool_use")
                    {
                        int idx = ip.GetInt32();
                        var b = new BlockCall
                        {
                            Id = cb.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(idp.GetString()) ? idp.GetString()! : $"tool_{idx}",
                            Name = cb.TryGetProperty("name", out var np) && np.ValueKind == JsonValueKind.String ? (np.GetString() ?? "") : "",
                        };
                        if (cb.TryGetProperty("input", out var inp) && inp.ValueKind == JsonValueKind.Object && inp.EnumerateObject().Any())
                            b.Json.Append(inp.GetRawText());
                        _blocks[idx] = b;
                    }
                    break;
                case "content_block_delta":
                    if (ev.TryGetProperty("delta", out var d) && d.ValueKind == JsonValueKind.Object)
                    {
                        string dt = d.TryGetProperty("type", out var dtp) && dtp.ValueKind == JsonValueKind.String ? (dtp.GetString() ?? "") : "";
                        if (dt == "text_delta" && d.TryGetProperty("text", out var txt) && txt.ValueKind == JsonValueKind.String)
                        {
                            string piece = txt.GetString() ?? "";
                            if (piece.Length > 0)
                            {
                                _text.Append(piece);
                                return piece;
                            }
                        }
                        else if (dt == "input_json_delta"
                            && ev.TryGetProperty("index", out var bIdx) && bIdx.ValueKind == JsonValueKind.Number
                            && d.TryGetProperty("partial_json", out var pj) && pj.ValueKind == JsonValueKind.String
                            && _blocks.TryGetValue(bIdx.GetInt32(), out var blk))
                        {
                            blk.Json.Append(pj.GetString());
                        }
                    }
                    break;
                case "message_delta":
                    if (ev.TryGetProperty("delta", out var md) && md.TryGetProperty("stop_reason", out var sr) && sr.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(sr.GetString()))
                        FinishReason = sr.GetString();
                    if (ev.TryGetProperty("usage", out var mu) && mu.ValueKind == JsonValueKind.Object)
                    {
                        long o = TryLong(mu, "output_tokens");
                        if (o > 0) OutputTokens = o;
                    }
                    break;
            }
            return null;
        }

        public void IngestNonStreaming(JsonElement doc)
        {
            if (doc.TryGetProperty("usage", out var u) && u.ValueKind == JsonValueKind.Object)
            {
                InputTokens = TryLong(u, "input_tokens") + TryLong(u, "cache_creation_input_tokens");
                OutputTokens = TryLong(u, "output_tokens");
                CachedTokens = TryLong(u, "cache_read_input_tokens");
            }
            if (doc.TryGetProperty("stop_reason", out var sr) && sr.ValueKind == JsonValueKind.String)
                FinishReason = sr.GetString();
            if (!doc.TryGetProperty("content", out var arr) || arr.ValueKind != JsonValueKind.Array)
                return;
            int i = 0;
            foreach (var b in arr.EnumerateArray())
            {
                string bt = b.TryGetProperty("type", out var btp) && btp.ValueKind == JsonValueKind.String ? (btp.GetString() ?? "") : "";
                if (bt == "text" && b.TryGetProperty("text", out var txt) && txt.ValueKind == JsonValueKind.String)
                    _text.Append(txt.GetString());
                else if (bt == "tool_use")
                {
                    var call = new BlockCall
                    {
                        Id = b.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String && !string.IsNullOrEmpty(idp.GetString()) ? idp.GetString()! : $"tool_{i}",
                        Name = b.TryGetProperty("name", out var np) && np.ValueKind == JsonValueKind.String ? (np.GetString() ?? "") : "",
                    };
                    if (b.TryGetProperty("input", out var inp) && inp.ValueKind == JsonValueKind.Object)
                        call.Json.Append(inp.GetRawText());
                    _blocks[i] = call;
                }
                i++;
            }
        }

        public CompanionTurnStepResult FinalizeStep()
        {
            var built = _blocks
                .OrderBy(kv => kv.Key)
                .Where(kv => !string.IsNullOrEmpty(kv.Value.Name))
                .Select(kv => new CompanionToolCall(
                    kv.Value.Id,
                    kv.Value.Name,
                    string.IsNullOrWhiteSpace(kv.Value.Json.ToString()) ? "{}" : kv.Value.Json.ToString().Trim()))
                .ToArray();
            return new CompanionTurnStepResult(Text, built, FinishReason, InputTokens, OutputTokens, CachedTokens, Estimated: false);
        }
    }

    public async Task<CompanionTurnStepResult> ChatTurnAsync(
        IReadOnlyList<CompanionChatMessage> messages,
        IReadOnlyList<CompanionToolSpec> tools,
        int maxTokens = 1024,
        UsageSource source = UsageSource.Companion,
        CompanionChatTurnTransport? transport = null,
        Action<string>? onStream = null,
        CancellationToken ct = default)
    {
        bool paid = IsCurrentProviderPaidCloud;
        _library.Usage.CheckLlmBudget(paid);

        if (transport is not null)
        {
            var step = await transport(messages, tools, maxTokens, onStream, ct);
            _library.Usage.RecordLlm(step.InputTokens, step.OutputTokens, step.CachedTokens, paid, source);
            return step;
        }

        var p = _library.Prefs;
        var preset = FindPreset(p.AiProvider);
        string baseUrl = (string.IsNullOrWhiteSpace(p.AiBaseUrl) ? preset?.BaseUrl : p.AiBaseUrl)?.Trim().TrimEnd('/') ?? "";
        string model = (string.IsNullOrWhiteSpace(p.AiModel) ? preset?.DefaultModel : p.AiModel)?.Trim() ?? "";
        string apiKey = _library.Secrets.Get($"ai.key.{p.AiProvider}");
        if (string.IsNullOrWhiteSpace(apiKey) && preset is { DefaultKey.Length: > 0 })
            apiKey = preset.DefaultKey;
        if (string.IsNullOrEmpty(baseUrl) || string.IsNullOrEmpty(model))
            throw new UserFacingException("尚未配置书伴服务，请在「设置 · 书伴」中添加服务商");

        bool isAnthropic = preset?.Kind == "anthropic" || baseUrl.Contains("api.anthropic.com", StringComparison.OrdinalIgnoreCase);
        string promptEstText = string.Join("\n", messages.Select(m => m.Content));

        try
        {
            var rawStep = isAnthropic
                ? await SendAnthropicTurnAsync(baseUrl, model, apiKey, messages, tools, maxTokens, onStream, ct)
                : await SendOpenAiTurnAsync(p.AiProvider, baseUrl, model, apiKey, messages, tools, maxTokens, onStream, ct);

            var finalStep = rawStep.InputTokens == 0 && rawStep.OutputTokens == 0
                ? rawStep with
                {
                    InputTokens = EstimateTokens(promptEstText),
                    OutputTokens = EstimateTokens(rawStep.Text + string.Concat(rawStep.ToolCalls.Select(t => t.ArgumentsJson))),
                    Estimated = true,
                }
                : rawStep;
            _library.Usage.RecordLlm(finalStep.InputTokens, finalStep.OutputTokens, finalStep.CachedTokens, paid, source);
            return finalStep;
        }
        catch (HttpStatusException ex) when (tools.Count > 0 && ex.StatusCode == 501)
        {
            throw new ToolsUnsupportedException(ex.Message);
        }
    }

    private static async Task<CompanionTurnStepResult> SendOpenAiTurnAsync(
        string providerId,
        string baseUrl,
        string model,
        string apiKey,
        IReadOnlyList<CompanionChatMessage> messages,
        IReadOnlyList<CompanionToolSpec> tools,
        int maxTokens,
        Action<string>? onStream,
        CancellationToken ct)
    {
        var encoded = new List<object>(messages.Count);
        foreach (var m in messages)
        {
            if (m.Role == "assistant" && m.ToolCalls is { Count: > 0 })
            {
                var tcArr = m.ToolCalls.Select(tc => new Dictionary<string, object>
                {
                    ["id"] = tc.CallId,
                    ["type"] = "function",
                    ["function"] = new Dictionary<string, object>
                    {
                        ["name"] = tc.Name,
                        ["arguments"] = tc.ArgumentsJson,
                    },
                }).ToArray();
                var obj = new Dictionary<string, object?> { ["role"] = "assistant", ["tool_calls"] = tcArr };
                obj["content"] = string.IsNullOrEmpty(m.Content) ? null : m.Content;
                encoded.Add(obj);
            }
            else if (m.Role == "tool")
            {
                var obj = new Dictionary<string, object> { ["role"] = "tool", ["content"] = m.Content };
                if (!string.IsNullOrEmpty(m.ToolCallId)) obj["tool_call_id"] = m.ToolCallId;
                if (!string.IsNullOrEmpty(m.ToolName)) obj["name"] = m.ToolName;
                encoded.Add(obj);
            }
            else
            {
                encoded.Add(new Dictionary<string, object> { ["role"] = m.Role, ["content"] = m.Content });
            }
        }

        bool stream = onStream is not null;
        var payload = new Dictionary<string, object>
        {
            ["model"] = model,
            ["temperature"] = 0.3,
            [CompletionLimitKey(providerId, baseUrl)] = maxTokens,
            ["stream"] = stream,
            ["messages"] = encoded,
        };
        if (tools.Count > 0)
        {
            var toolObjs = new List<object>(tools.Count);
            foreach (var spec in tools)
            {
                JsonElement schema;
                try { using var sd = JsonDocument.Parse(spec.ParametersJson); schema = sd.RootElement.Clone(); }
                catch { using var sd = JsonDocument.Parse("""{"type":"object","properties":{}}"""); schema = sd.RootElement.Clone(); }
                toolObjs.Add(new Dictionary<string, object>
                {
                    ["type"] = "function",
                    ["function"] = new Dictionary<string, object>
                    {
                        ["name"] = spec.Name,
                        ["description"] = spec.Description,
                        ["parameters"] = schema,
                    },
                });
            }
            payload["tools"] = toolObjs;
            payload["tool_choice"] = "auto";
        }
        if (stream && providerId is "openai" or "deepseek" or "openrouter" or "dashscope" or "moonshot")
            payload["stream_options"] = new Dictionary<string, object> { ["include_usage"] = true };

        string endpoint = baseUrl.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
            ? baseUrl
            : baseUrl + "/chat/completions";
        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        if (!string.IsNullOrWhiteSpace(apiKey))
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        return await ExecuteTurnHttpAsync(req, expectOpenAi: true, onStream, ct);
    }

    private static async Task<CompanionTurnStepResult> SendAnthropicTurnAsync(
        string baseUrl,
        string model,
        string apiKey,
        IReadOnlyList<CompanionChatMessage> messages,
        IReadOnlyList<CompanionToolSpec> tools,
        int maxTokens,
        Action<string>? onStream,
        CancellationToken ct)
    {
        string sysText = string.Join("\n\n", messages.Where(m => m.Role == "system").Select(m => m.Content));
        var encoded = new List<object>();
        var pendingToolResults = new List<object>();

        void FlushToolResults()
        {
            if (pendingToolResults.Count == 0) return;
            encoded.Add(new Dictionary<string, object> { ["role"] = "user", ["content"] = pendingToolResults.ToArray() });
            pendingToolResults.Clear();
        }

        foreach (var m in messages)
        {
            if (m.Role == "system") continue;
            if (m.Role == "tool")
            {
                pendingToolResults.Add(new Dictionary<string, object>
                {
                    ["type"] = "tool_result",
                    ["tool_use_id"] = m.ToolCallId ?? "",
                    ["content"] = m.Content,
                });
            }
            else if (m.Role == "user")
            {
                FlushToolResults();
                encoded.Add(new Dictionary<string, object> { ["role"] = "user", ["content"] = m.Content });
            }
            else if (m.Role == "assistant")
            {
                FlushToolResults();
                if (m.ToolCalls is not { Count: > 0 })
                {
                    encoded.Add(new Dictionary<string, object> { ["role"] = "assistant", ["content"] = m.Content });
                }
                else
                {
                    var blocks = new List<object>();
                    if (!string.IsNullOrEmpty(m.Content))
                        blocks.Add(new Dictionary<string, object> { ["type"] = "text", ["text"] = m.Content });
                    foreach (var tc in m.ToolCalls)
                    {
                        JsonElement inputEl;
                        try { using var id = JsonDocument.Parse(tc.ArgumentsJson); inputEl = id.RootElement.Clone(); }
                        catch { using var id = JsonDocument.Parse("{}"); inputEl = id.RootElement.Clone(); }
                        blocks.Add(new Dictionary<string, object>
                        {
                            ["type"] = "tool_use",
                            ["id"] = tc.CallId,
                            ["name"] = tc.Name,
                            ["input"] = inputEl,
                        });
                    }
                    encoded.Add(new Dictionary<string, object> { ["role"] = "assistant", ["content"] = blocks });
                }
            }
        }
        FlushToolResults();

        bool stream = onStream is not null;
        object sysPayload = Encoding.UTF8.GetByteCount(sysText) >= 1024
            ? new object[] { new Dictionary<string, object> { ["type"] = "text", ["text"] = sysText, ["cache_control"] = new Dictionary<string, object> { ["type"] = "ephemeral" } } }
            : sysText;
        var payload = new Dictionary<string, object>
        {
            ["model"] = model,
            ["max_tokens"] = maxTokens,
            ["system"] = sysPayload,
            ["messages"] = encoded,
            ["stream"] = stream,
        };
        if (tools.Count > 0)
        {
            var toolObjs = new List<object>(tools.Count);
            foreach (var spec in tools)
            {
                JsonElement schema;
                try { using var sd = JsonDocument.Parse(spec.ParametersJson); schema = sd.RootElement.Clone(); }
                catch { using var sd = JsonDocument.Parse("""{"type":"object","properties":{}}"""); schema = sd.RootElement.Clone(); }
                toolObjs.Add(new Dictionary<string, object>
                {
                    ["name"] = spec.Name,
                    ["description"] = spec.Description,
                    ["input_schema"] = schema,
                });
            }
            payload["tools"] = toolObjs;
        }

        string endpoint = baseUrl.EndsWith("/messages", StringComparison.OrdinalIgnoreCase)
            ? baseUrl
            : baseUrl + "/messages";
        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        req.Headers.TryAddWithoutValidation("x-api-key", apiKey);
        req.Headers.TryAddWithoutValidation("anthropic-version", "2023-06-01");
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        return await ExecuteTurnHttpAsync(req, expectOpenAi: false, onStream, ct);
    }

    private static async Task<CompanionTurnStepResult> ExecuteTurnHttpAsync(
        HttpRequestMessage req,
        bool expectOpenAi,
        Action<string>? onStream,
        CancellationToken ct)
    {
        using var res = await Http.SendAsync(req, onStream is not null ? HttpCompletionOption.ResponseHeadersRead : HttpCompletionOption.ResponseContentRead, ct);
        if (!res.IsSuccessStatusCode)
        {
            string errBody = await res.Content.ReadAsStringAsync(ct);
            EnsureSuccessOrThrow((int)res.StatusCode, errBody);
        }

        if (onStream is null)
        {
            string raw = await res.Content.ReadAsStringAsync(ct);
            using var doc = JsonDocument.Parse(string.IsNullOrWhiteSpace(raw) ? "{}" : raw);
            if (expectOpenAi)
            {
                var acc = new CompanionOpenAISSEAccumulator();
                acc.IngestNonStreaming(doc.RootElement);
                return acc.FinalizeStep();
            }
            else
            {
                var acc = new CompanionAnthropicSSEAccumulator();
                acc.IngestNonStreaming(doc.RootElement);
                return acc.FinalizeStep();
            }
        }

        using var stream = await res.Content.ReadAsStreamAsync(ct);
        using var reader = new StreamReader(stream, Encoding.UTF8);
        var openAi = new CompanionOpenAISSEAccumulator();
        var anthropic = new CompanionAnthropicSSEAccumulator();
        var rawLines = new List<string>();
        bool sawSse = false;
        while (await reader.ReadLineAsync(ct) is string line)
        {
            ct.ThrowIfCancellationRequested();
            if (!line.StartsWith("data:", StringComparison.Ordinal))
            {
                if (!sawSse && rawLines.Count < 512) rawLines.Add(line);
                continue;
            }
            sawSse = true;
            string data = line[5..].Trim();
            if (data == "[DONE]") break;
            try
            {
                using var doc = JsonDocument.Parse(data);
                string? piece = expectOpenAi ? openAi.Ingest(doc.RootElement) : anthropic.Ingest(doc.RootElement);
                if (!string.IsNullOrEmpty(piece))
                    onStream(expectOpenAi ? openAi.Text : anthropic.Text);
            }
            catch { }
        }
        if (!sawSse && rawLines.Count > 0)
        {
            try
            {
                using var doc = JsonDocument.Parse(string.Join("\n", rawLines));
                if (expectOpenAi) openAi.IngestNonStreaming(doc.RootElement);
                else anthropic.IngestNonStreaming(doc.RootElement);
            }
            catch { }
        }
        var finalStep = expectOpenAi ? openAi.FinalizeStep() : anthropic.FinalizeStep();
        if (!string.IsNullOrEmpty(finalStep.Text)) onStream(finalStep.Text);
        return finalStep;
    }

    public static async Task<CompanionAnswer> ExecuteTurnAsync(
        YuyueCore core,
        Func<CompanionCapability, CompanionTurnRequest> makeRequest,
        CompanionCapability initialCapability,
        Position here,
        string providerLabel,
        bool hasGlobalPrompt,
        CompanionChatTurnTransport sendTurn,
        Action? onMarkToolsUnsupported = null,
        Action<CompanionTurnPlan>? onPlan = null,
        Action<string?>? onToolStatus = null,
        Action<string>? onStream = null,
        CancellationToken ct = default)
    {
        var capability = initialCapability;
        bool downgradedOnce = false;

        while (true)
        {
            var plan = await Task.Run(() => core.CompanionBeginTurn(makeRequest(capability)), ct);
            onPlan?.Invoke(plan);

            if (plan.Route == CompanionRoute.NeedClarification)
            {
                string clarify = plan.ClarificationPrompt ?? "请先划选想问的句子，或直接说出词句、人名。";
                try { core.CompanionFinishTurn(plan.TurnId); } catch { }
                return new CompanionAnswer(
                    Text: clarify,
                    Sources: [],
                    NextQuestions: null,
                    ProviderLabel: providerLabel,
                    Context: new CompanionContextInfo(
                        Scope: plan.ScopeLabel,
                        ExcerptCount: 0,
                        ExcerptChars: 0,
                        QuoteChars: 0,
                        HistoryTurns: plan.HistoryMessages.Length / 2,
                        HasGlobalPrompt: hasGlobalPrompt,
                        InputTokens: 0,
                        CachedTokens: 0,
                        OutputTokens: 0,
                        Estimated: false,
                        Excerpts: [],
                        CoveredRanges: plan.CoveredRangesSummary,
                        ToolCallsUsed: 0,
                        CoverageNote: plan.CoverageNote,
                        StrictTextOnly: plan.StrictTextOnly),
                    OfferWholeOnce: false,
                    CoverageNote: plan.CoverageNote,
                    StrictTextOnly: plan.StrictTextOnly);
            }

            var messages = new List<CompanionChatMessage> { new("system", plan.SystemPrompt) };
            foreach (var h in plan.HistoryMessages)
                messages.Add(new(h.Role == "assistant" ? "assistant" : "user", h.Content));
            messages.Add(new("user", plan.UserPrompt));

            long totalIn = 0, totalOut = 0, totalCached = 0;
            bool anyEst = false;
            string finalRaw = "";
            bool didDowngrade = false;

            try
            {
                int maxRounds = plan.Tools.Length == 0 ? 1 : (int)Math.Max(1u, plan.MaxToolRounds) + 1;
                Action<string>? filteredStream = onStream is null
                    ? null
                    : plan.PresentationMode switch
                    {
                        CompanionPresentationMode.StreamDirect => partial =>
                        {
                            if (core.CompanionPreflightTurn(plan.TurnId, false).Allowed) onStream(partial);
                        },
                        CompanionPresentationMode.ConservativeSpoilerGuard => null,
                        _ => partial =>
                        {
                            int cut = partial.LastIndexOf("\n\n", StringComparison.Ordinal);
                            if (cut > 0)
                            {
                                string completed = partial[..(cut + 2)];
                                try
                                {
                                    var check = core.CompanionValidateSegment(plan.TurnId, completed);
                                    if (!check.HasInvalidCitation) onStream(check.SafeText);
                                }
                                catch { }
                            }
                        }
                    };

                async Task<CompanionTurnStepResult> SendWithTimeoutsAsync(
                    IReadOnlyList<CompanionChatMessage> msgs,
                    IReadOnlyList<CompanionToolSpec> tools,
                    Action<string>? streamCb)
                {
                    int totalMs = (int)Math.Max(1000u, plan.TotalTimeoutMs);
                    int idleMs = (int)Math.Max(1000u, plan.IdleTimeoutMs);
                    long lastProgressTicks = Environment.TickCount64;
                    using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    linked.CancelAfter(totalMs);
                    Action<string>? tracked = streamCb is null
                        ? null
                        : chunk =>
                        {
                            if (!string.IsNullOrEmpty(chunk))
                                System.Threading.Interlocked.Exchange(ref lastProgressTicks, Environment.TickCount64);
                            streamCb(chunk);
                        };
                    using var watchdogCts = CancellationTokenSource.CreateLinkedTokenSource(linked.Token);
                    var watchdog = Task.Run(async () =>
                    {
                        while (!watchdogCts.IsCancellationRequested)
                        {
                            await Task.Delay(500, watchdogCts.Token);
                            if (Environment.TickCount64 - System.Threading.Interlocked.Read(ref lastProgressTicks) >= idleMs)
                            {
                                linked.Cancel();
                                break;
                            }
                        }
                    }, watchdogCts.Token);
                    try
                    {
                        return await sendTurn(msgs, tools, (int)plan.MaxOutputTokens, tracked, linked.Token);
                    }
                    finally
                    {
                        watchdogCts.Cancel();
                        try { await watchdog; } catch { }
                    }
                }

                for (int round = 0; round < maxRounds; round++)
                {
                    ct.ThrowIfCancellationRequested();
                    var preflight = await Task.Run(() => core.CompanionPreflightTurn(plan.TurnId, true), ct);
                    if (!preflight.Allowed)
                    {
                        if (preflight.Reason == "generation_limit_reached") break;
                        throw new OperationCanceledException(ct);
                    }
                    bool isFinalForced = plan.Tools.Length > 0 && round == maxRounds - 1;
                    IReadOnlyList<CompanionToolSpec> roundTools = isFinalForced ? Array.Empty<CompanionToolSpec>() : plan.Tools;
                    Action<string>? streamHandler = roundTools.Count == 0
                        ? filteredStream
                        : (partial => { if (!string.IsNullOrEmpty(partial)) filteredStream?.Invoke(partial); });

                    var step = await SendWithTimeoutsAsync(messages, roundTools, streamHandler);
                    totalIn += step.InputTokens;
                    totalOut += step.OutputTokens;
                    totalCached += step.CachedTokens;
                    if (step.Estimated) anyEst = true;

                    if (step.ToolCalls.Count == 0 || isFinalForced)
                    {
                        finalRaw = step.Text;
                        break;
                    }

                    messages.Add(new("assistant", step.Text, ToolCalls: step.ToolCalls));
                    bool budgetExhausted = false;
                    bool protocolError = false;
                    foreach (var call in step.ToolCalls)
                    {
                        ct.ThrowIfCancellationRequested();
                        var toolRes = await Task.Run(() => core.CompanionRunTool(plan.TurnId, call.CallId, call.Name, call.ArgumentsJson), ct);
                        if (!string.IsNullOrEmpty(toolRes.StatusLabel))
                            onToolStatus?.Invoke(toolRes.StatusLabel);
                        if (toolRes.Status == CompanionToolStatus.Cancelled)
                            throw new OperationCanceledException(ct);
                        if (toolRes.Status == CompanionToolStatus.ProtocolError)
                        {
                            protocolError = true;
                            break;
                        }
                        if (toolRes.BudgetExhausted) budgetExhausted = true;
                        messages.Add(new("tool", toolRes.ResultJson, ToolCallId: call.CallId, ToolName: call.Name));
                    }
                    onToolStatus?.Invoke(null);
                    if (protocolError || budgetExhausted)
                    {
                        var finalPf = await Task.Run(() => core.CompanionPreflightTurn(plan.TurnId, true), ct);
                        if (!finalPf.Allowed) break;
                        var finalStep = await SendWithTimeoutsAsync(messages, Array.Empty<CompanionToolSpec>(), filteredStream);
                        totalIn += finalStep.InputTokens;
                        totalOut += finalStep.OutputTokens;
                        totalCached += finalStep.CachedTokens;
                        if (finalStep.Estimated) anyEst = true;
                        finalRaw = finalStep.Text;
                        break;
                    }
                }
            }
            catch (ToolsUnsupportedException) when (!downgradedOnce && capability == CompanionCapability.ToolCalling)
            {
                onMarkToolsUnsupported?.Invoke();
                try { core.CompanionCancelTurn(plan.TurnId); } catch { }
                capability = CompanionCapability.PlainText;
                downgradedOnce = true;
                didDowngrade = true;
            }
            catch (HttpStatusException ex) when (
                ex.StatusCode is 400 or 422
                && plan.Tools.Length > 0
                && !downgradedOnce
                && capability == CompanionCapability.ToolCalling
                && !messages.Any(m => m.Role == "tool"))
            {
                try { core.CompanionCancelTurn(plan.TurnId); } catch { }
                capability = CompanionCapability.PlainText;
                downgradedOnce = true;
                didDowngrade = true;
            }
            catch
            {
                try { core.CompanionCancelTurn(plan.TurnId); } catch { }
                throw;
            }

            if (didDowngrade) continue;

            var validated = await Task.Run(() => core.CompanionValidateAnswer(plan.TurnId, finalRaw), ct);
            if (validated.NeedsRepair && !string.IsNullOrEmpty(validated.RepairPrompt) && !ct.IsCancellationRequested)
            {
                var repairPf = await Task.Run(() => core.CompanionPreflightTurn(plan.TurnId, true), ct);
                if (repairPf.Allowed)
                {
                    messages.Add(new("assistant", finalRaw));
                    messages.Add(new("user", validated.RepairPrompt));
                    try
                    {
                        var repaired = await sendTurn(messages, Array.Empty<CompanionToolSpec>(), (int)plan.MaxOutputTokens, null, ct);
                        totalIn += repaired.InputTokens;
                        totalOut += repaired.OutputTokens;
                        totalCached += repaired.CachedTokens;
                        if (repaired.Estimated) anyEst = true;
                        validated = await Task.Run(() => core.CompanionValidateAnswer(plan.TurnId, repaired.Text), ct);
                    }
                    catch { }
                }
            }

            var report = await Task.Run(() => core.CompanionFinishTurn(plan.TurnId), ct);
            bool isWhole = plan.EffectiveScope != CompanionScope.ReadOnly;

            static int ParseEvNum(string eid)
            {
                string s = eid.StartsWith("e", StringComparison.OrdinalIgnoreCase) ? eid[1..] : eid;
                return int.TryParse(s, out int n) ? n : 0;
            }

            var citedSources = new List<CompanionSource>(validated.CitedEvidence.Length);
            foreach (var ev in validated.CitedEvidence)
            {
                int idx = ParseEvNum(ev.EvidenceId);
                if (idx <= 0) continue;
                bool later = isWhole && (ev.Span.Section > here.Section || (ev.Span.Section == here.Section && ev.Span.Start.Sentence > here.Sentence));
                citedSources.Add(new CompanionSource(
                    Index: idx,
                    Section: ev.Span.Section,
                    Sentence: ev.Span.Start.Sentence,
                    Snippet: ev.Text,
                    Later: later,
                    Chapter: ev.SectionLabel,
                    EvidenceId: ev.EvidenceId,
                    StartSentence: ev.Span.Start.Sentence,
                    StartOffset: ev.Span.Start.Offset,
                    EndSentence: ev.Span.End.Sentence,
                    EndOffset: ev.Span.End.Offset));
            }

            var allExcerpts = new List<CompanionSource>(report.Evidence.Length);
            for (int i = 0; i < report.Evidence.Length; i++)
            {
                var ev = report.Evidence[i];
                bool later = isWhole && (ev.Span.Section > here.Section || (ev.Span.Section == here.Section && ev.Span.Start.Sentence > here.Sentence));
                allExcerpts.Add(new CompanionSource(
                    Index: i + 1,
                    Section: ev.Span.Section,
                    Sentence: ev.Span.Start.Sentence,
                    Snippet: ev.Text,
                    Later: later,
                    Chapter: ev.SectionLabel,
                    EvidenceId: ev.EvidenceId,
                    StartSentence: ev.Span.Start.Sentence,
                    StartOffset: ev.Span.Start.Offset,
                    EndSentence: ev.Span.End.Sentence,
                    EndOffset: ev.Span.End.Offset));
            }

            var ctxInfo = new CompanionContextInfo(
                Scope: plan.ScopeLabel,
                ExcerptCount: allExcerpts.Count,
                ExcerptChars: (int)report.CharsRead,
                QuoteChars: 0,
                HistoryTurns: plan.HistoryMessages.Length / 2,
                HasGlobalPrompt: hasGlobalPrompt,
                InputTokens: totalIn,
                CachedTokens: totalCached,
                OutputTokens: totalOut,
                Estimated: anyEst,
                Excerpts: allExcerpts,
                CoveredRanges: plan.CoveredRangesSummary,
                ToolCallsUsed: (int)report.ToolCallsUsed,
                CoverageNote: report.CoverageNote,
                StrictTextOnly: plan.StrictTextOnly);

            return new CompanionAnswer(
                Text: validated.CleanText,
                Sources: citedSources,
                NextQuestions: validated.FollowUps.Length == 0 ? null : validated.FollowUps,
                ProviderLabel: providerLabel,
                Context: ctxInfo,
                OfferWholeOnce: validated.OfferWholeOnce,
                CoverageNote: report.CoverageNote,
                StrictTextOnly: plan.StrictTextOnly);
        }
    }

    public Task<CompanionAnswer> AskBookTurnAsync(
        Func<CompanionCapability, CompanionTurnRequest> makeRequest,
        Position here,
        CompanionChatTurnTransport? transport = null,
        Action<CompanionTurnPlan>? onPlan = null,
        Action<string?>? onToolStatus = null,
        Action<string, bool>? onStreamPreview = null,
        CancellationToken ct = default,
        UsageSource usageSource = UsageSource.Companion)
    {
        bool hasGlobalPrompt = !string.IsNullOrWhiteSpace(CompanionPromptsHelper.GetGlobalPrompt(_library.Prefs));
        Action<string>? streamAdapter = onStreamPreview is null
            ? null
            : raw =>
            {
                var (visible, thinking) = FormatStreamingPreview(raw);
                onStreamPreview(visible, thinking);
            };
        return ExecuteTurnAsync(
            core: _library.Core,
            makeRequest: makeRequest,
            initialCapability: GetEndpointCapability(),
            here: here,
            providerLabel: CurrentProviderLabel,
            hasGlobalPrompt: hasGlobalPrompt,
            sendTurn: (msgs, tools, maxTok, onStr, token) => ChatTurnAsync(msgs, tools, maxTok, usageSource, transport, onStr, token),
            onMarkToolsUnsupported: MarkEndpointToolsUnsupported,
            onPlan: onPlan,
            onToolStatus: onToolStatus,
            onStream: streamAdapter,
            ct: ct);
    }

    /// <summary>
    /// Executes a multi-book comparative reading turn triggered by <c>@</c> mentions in the composer,
    /// backed by Rust core's scoped <c>CompanionResearchBegin/Search/ReadPassage</c> session.
    /// </summary>
    public static async Task<CompanionAnswer> ExecuteMultiBookTurnAsync(
        YuyueCore core,
        string currentBookId,
        IReadOnlyList<CompanionReferencedBook> referencedBooks,
        string question,
        string? quote,
        CompanionUserScope effectiveScope,
        CompanionCapability initialCapability,
        Position here,
        string uiLang,
        string? globalPrompt,
        string providerLabel,
        Func<IReadOnlyList<CompanionChatMessage>, IReadOnlyList<CompanionToolSpec>, int, Action<string>?, CancellationToken, Task<CompanionTurnStepResult>> sendTurn,
        Action? onMarkToolsUnsupported = null,
        Action<string?>? onToolStatus = null,
        Action<string>? onStream = null,
        CancellationToken ct = default)
    {
        bool isWhole = effectiveScope is CompanionUserScope.Whole or CompanionUserScope.WholeOnce;
        var currentCoreScope = effectiveScope switch
        {
            CompanionUserScope.Whole => CompanionScope.WholeBook,
            CompanionUserScope.WholeOnce => CompanionScope.WholeOnce,
            _ => CompanionScope.ReadOnly,
        };

        var seenIds = new HashSet<string>(StringComparer.Ordinal);
        var specs = new List<ResearchBookSpec>();
        foreach (var rb in referencedBooks)
        {
            if (string.IsNullOrWhiteSpace(rb.Id) || !seenIds.Add(rb.Id)) continue;
            var scopeForBook = string.Equals(rb.Id, currentBookId, StringComparison.Ordinal)
                ? currentCoreScope
                : CompanionScope.ReadOnly;
            specs.Add(new ResearchBookSpec(rb.Id, scopeForBook));
        }
        if (specs.Count == 0)
            specs.Add(new ResearchBookSpec(currentBookId, currentCoreScope));

        var plan = await Task.Run(() => core.CompanionResearchBegin(specs.ToArray(), question, uiLang), ct);

        Action<string>? checkedStream = onStream is null ? null : partial =>
        {
            core.CompanionResearchPreflight(plan.SessionId);
            onStream(partial);
        };

        var searchTool = new CompanionToolSpec(
            Name: "search_books",
            Description: "Search passages across the authorized books in this comparative reading session. Returns passageId handles grouped by book.",
            ParametersJson: """{"type":"object","properties":{"query":{"type":"string","description":"Keywords or phrase to search across the books"}},"required":["query"]}""");
        var readTool = new CompanionToolSpec(
            Name: "read_passage",
            Description: "Read the exact grounded text of a passage returned by search_books and register an evidenceId for citation.",
            ParametersJson: """{"type":"object","properties":{"passageId":{"type":"string","description":"The passageId returned by search_books"}},"required":["passageId"]}""");

        string systemText = plan.SystemPrompt;
        if (!string.IsNullOrWhiteSpace(globalPrompt))
            systemText += "\n\n用户附加偏好：\n" + globalPrompt.Trim();

        string baseUserText = string.IsNullOrWhiteSpace(quote)
            ? question
            : $"选中的原文片段：\n「{quote}」\n\n问题：{question}";

        var capability = initialCapability;
        bool downgradedOnce = false;
        long totalIn = 0, totalOut = 0, totalCached = 0;
        bool anyEst = false;
        int toolCallsUsed = 0;
        var collected = new List<ResearchEvidence>();
        string finalRaw = "";

        while (true)
        {
            bool didDowngrade = false;
            bool useTools = capability == CompanionCapability.ToolCalling;
            var messages = new List<CompanionChatMessage> { new("system", systemText) };
            string userText = baseUserText;

            if (!useTools)
            {
                onToolStatus?.Invoke(L10n.Tr("正在翻阅多本书籍…", "Searching selected books…"));
                try
                {
                    var resp = await Task.Run(() => core.CompanionResearchSearch(plan.SessionId, question), ct);
                    var blocks = new List<string>();
                    foreach (var hit in resp.MergedHits.Take(6))
                    {
                        try
                        {
                            var ev = await Task.Run(() => core.CompanionResearchReadPassage(plan.SessionId, hit.PassageId), ct);
                            if (collected.All(x => !string.Equals(x.EvidenceId, ev.EvidenceId, StringComparison.Ordinal)))
                                collected.Add(ev);
                            blocks.Add($"[{ev.EvidenceId}] 《{ev.BookTitle}》· {ev.SectionLabel}：\n{ev.Text}");
                        }
                        catch { }
                    }
                    if (blocks.Count > 0)
                        userText = "已授权范围内检索到的原文片段：\n\n" + string.Join("\n\n", blocks) + "\n\n问题：" + question;
                }
                catch { }
                onToolStatus?.Invoke(null);
            }

            messages.Add(new("user", userText));

            try
            {
                IReadOnlyList<CompanionToolSpec> allTools = useTools ? [searchTool, readTool] : Array.Empty<CompanionToolSpec>();
                int maxRounds = useTools ? 6 : 1;
                for (int round = 0; round < maxRounds; round++)
                {
                    ct.ThrowIfCancellationRequested();
                    bool isFinal = useTools && round == maxRounds - 1;
                    IReadOnlyList<CompanionToolSpec> roundTools = isFinal ? Array.Empty<CompanionToolSpec>() : allTools;

                    core.CompanionResearchPreflight(plan.SessionId);
                    var step = await sendTurn(messages, roundTools, 1536, roundTools.Count == 0 ? checkedStream : null, ct);
                    totalIn += step.InputTokens;
                    totalOut += step.OutputTokens;
                    totalCached += step.CachedTokens;
                    if (step.Estimated) anyEst = true;

                    if (step.ToolCalls.Count == 0 || isFinal)
                    {
                        finalRaw = step.Text;
                        break;
                    }

                    messages.Add(new("assistant", step.Text, ToolCalls: step.ToolCalls));
                    foreach (var call in step.ToolCalls)
                    {
                        ct.ThrowIfCancellationRequested();
                        toolCallsUsed++;
                        string resultJson;
                        try
                        {
                            using var argDoc = JsonDocument.Parse(string.IsNullOrWhiteSpace(call.ArgumentsJson) ? "{}" : call.ArgumentsJson);
                            var root = argDoc.RootElement;
                            if (call.Name == "search_books" && root.TryGetProperty("query", out var qEl) && qEl.ValueKind == JsonValueKind.String)
                            {
                                string qStr = qEl.GetString() ?? "";
                                onToolStatus?.Invoke(L10n.Tr($"正在对照检索「{qStr}」…", $"Searching \"{qStr}\"…"));
                                var resp = await Task.Run(() => core.CompanionResearchSearch(plan.SessionId, qStr), ct);
                                var groupsObj = resp.Groups.Select(g => new
                                {
                                    bookTitle = g.BookTitle,
                                    @namespace = g.Namespace,
                                    hits = g.Hits.Take(4).Select(h => new
                                    {
                                        passageId = h.PassageId,
                                        sectionLabel = h.SectionLabel,
                                        preview = h.Preview,
                                    }).ToArray(),
                                }).ToArray();
                                resultJson = JsonSerializer.Serialize(new { groups = groupsObj });
                            }
                            else if (call.Name == "read_passage" && root.TryGetProperty("passageId", out var pEl) && pEl.ValueKind == JsonValueKind.String)
                            {
                                string pid = pEl.GetString() ?? "";
                                onToolStatus?.Invoke(L10n.Tr("正在翻阅对照原文…", "Reading comparative passage…"));
                                var ev = await Task.Run(() => core.CompanionResearchReadPassage(plan.SessionId, pid), ct);
                                if (collected.All(x => !string.Equals(x.EvidenceId, ev.EvidenceId, StringComparison.Ordinal)))
                                    collected.Add(ev);
                                resultJson = JsonSerializer.Serialize(new
                                {
                                    evidenceId = ev.EvidenceId,
                                    bookTitle = ev.BookTitle,
                                    sectionLabel = ev.SectionLabel,
                                    text = ev.Text,
                                });
                            }
                            else
                            {
                                resultJson = """{"error":"unknown_tool"}""";
                            }
                        }
                        catch
                        {
                            resultJson = """{"error":"tool_failed"}""";
                        }
                        messages.Add(new("tool", resultJson, ToolCallId: call.CallId, ToolName: call.Name));
                    }
                    onToolStatus?.Invoke(null);
                }
            }
            catch (ToolsUnsupportedException) when (!downgradedOnce && capability == CompanionCapability.ToolCalling)
            {
                onMarkToolsUnsupported?.Invoke();
                capability = CompanionCapability.PlainText;
                downgradedOnce = true;
                didDowngrade = true;
            }
            catch (HttpStatusException ex) when (
                ex.StatusCode is 400 or 422
                && useTools
                && !downgradedOnce
                && capability == CompanionCapability.ToolCalling
                && !messages.Any(m => m.Role == "tool"))
            {
                capability = CompanionCapability.PlainText;
                downgradedOnce = true;
                didDowngrade = true;
            }

            if (!didDowngrade) break;
        }

        core.CompanionResearchPreflight(plan.SessionId);
        var (cleaned, _) = StripThinking(finalRaw);
        string rewritten = cleaned;
        var citedSources = new List<CompanionSource>();
        int nextIdx = 1;

        foreach (var ev in collected)
        {
            string token = $"[{ev.EvidenceId}]";
            if (!rewritten.Contains(token, StringComparison.Ordinal)) continue;
            int idx = nextIdx++;
            rewritten = rewritten.Replace(token, $"[{idx}]", StringComparison.Ordinal);
            bool isCurrent = string.Equals(ev.BookId, currentBookId, StringComparison.Ordinal);
            bool later = isCurrent && isWhole && (ev.Span.Section > here.Section || (ev.Span.Section == here.Section && ev.Span.Start.Sentence > here.Sentence));
            citedSources.Add(new CompanionSource(
                Index: idx,
                Section: ev.Span.Section,
                Sentence: ev.Span.Start.Sentence,
                Snippet: ev.Text,
                Later: later,
                Chapter: isCurrent ? ev.SectionLabel : $"《{ev.BookTitle}》· {ev.SectionLabel}",
                EvidenceId: ev.EvidenceId,
                StartSentence: ev.Span.Start.Sentence,
                StartOffset: ev.Span.Start.Offset,
                EndSentence: ev.Span.End.Sentence,
                EndOffset: ev.Span.End.Offset,
                BookId: ev.BookId,
                BookTitle: ev.BookTitle));
        }

        var allExcerpts = new List<CompanionSource>(collected.Count);
        int excerptChars = 0;
        for (int i = 0; i < collected.Count; i++)
        {
            var ev = collected[i];
            excerptChars += ev.Text.Length;
            bool isCurrent = string.Equals(ev.BookId, currentBookId, StringComparison.Ordinal);
            bool later = isCurrent && isWhole && (ev.Span.Section > here.Section || (ev.Span.Section == here.Section && ev.Span.Start.Sentence > here.Sentence));
            allExcerpts.Add(new CompanionSource(
                Index: i + 1,
                Section: ev.Span.Section,
                Sentence: ev.Span.Start.Sentence,
                Snippet: ev.Text,
                Later: later,
                Chapter: isCurrent ? ev.SectionLabel : $"《{ev.BookTitle}》· {ev.SectionLabel}",
                EvidenceId: ev.EvidenceId,
                StartSentence: ev.Span.Start.Sentence,
                StartOffset: ev.Span.Start.Offset,
                EndSentence: ev.Span.End.Sentence,
                EndOffset: ev.Span.End.Offset,
                BookId: ev.BookId,
                BookTitle: ev.BookTitle));
        }

        string booksLabel = string.Join(" / ", plan.Books.Select(b => $"《{b.BookTitle}》"));
        var ctxInfo = new CompanionContextInfo(
            Scope: L10n.Tr($"多书对照（{plan.Books.Length} 本）", $"Multi-book ({plan.Books.Length} books)"),
            ExcerptCount: allExcerpts.Count,
            ExcerptChars: excerptChars,
            QuoteChars: quote?.Length ?? 0,
            HistoryTurns: 0,
            HasGlobalPrompt: !string.IsNullOrWhiteSpace(globalPrompt),
            InputTokens: totalIn,
            CachedTokens: totalCached,
            OutputTokens: totalOut,
            Estimated: anyEst,
            Excerpts: allExcerpts,
            CoveredRanges: booksLabel,
            ToolCallsUsed: toolCallsUsed,
            CoverageNote: null,
            StrictTextOnly: false);

        return new CompanionAnswer(
            Text: rewritten,
            Sources: citedSources,
            NextQuestions: null,
            ProviderLabel: providerLabel,
            Context: ctxInfo,
            OfferWholeOnce: false,
            CoverageNote: null,
            StrictTextOnly: false);
    }

    public Task<CompanionAnswer> AskMultiBookTurnAsync(
        string currentBookId,
        IReadOnlyList<CompanionReferencedBook> referencedBooks,
        string question,
        string? quote,
        CompanionUserScope effectiveScope,
        Position here,
        string uiLang,
        CompanionChatTurnTransport? transport = null,
        Action<string?>? onToolStatus = null,
        Action<string, bool>? onStreamPreview = null,
        CancellationToken ct = default)
    {
        string globalPrompt = CompanionPromptsHelper.GetGlobalPrompt(_library.Prefs);
        Action<string>? streamAdapter = onStreamPreview is null
            ? null
            : raw =>
            {
                var (visible, thinking) = FormatStreamingPreview(raw);
                onStreamPreview(visible, thinking);
            };
        return ExecuteMultiBookTurnAsync(
            core: _library.Core,
            currentBookId: currentBookId,
            referencedBooks: referencedBooks,
            question: question,
            quote: quote,
            effectiveScope: effectiveScope,
            initialCapability: GetEndpointCapability(),
            here: here,
            uiLang: uiLang,
            globalPrompt: string.IsNullOrWhiteSpace(globalPrompt) ? null : globalPrompt,
            providerLabel: CurrentProviderLabel,
            sendTurn: (msgs, tools, maxTok, onStr, token) => ChatTurnAsync(msgs, tools, maxTok, UsageSource.Companion, transport, onStr, token),
            onMarkToolsUnsupported: MarkEndpointToolsUnsupported,
            onToolStatus: onToolStatus,
            onStream: streamAdapter,
            ct: ct);
    }
}
