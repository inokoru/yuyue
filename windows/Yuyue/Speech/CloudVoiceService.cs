using System.Diagnostics;
using System.Globalization;
using System.Net.Http.Headers;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Security.Cryptography;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using Windows.Storage.Streams;
using Yuyue.Core;

namespace Yuyue.Speech;

public enum CloudProviderGroup
{
    Domestic,
    Global,
    Local,
}

public enum CloudTtsProvider
{
    // Free / Domestic
    Edge,
    Free,
    Volcengine,
    Xiaomi,
    Moss,
    SiliconFlow,
    DashScope,
    MiniMax,
    // Global
    Fish,
    Gemini,
    Azure,
    OpenAi,
    ElevenLabs,
    Deepgram,
    // Local & LAN OpenAI-compatible
    VoiceStudio,
    Voicebox,
    MlxAudio,
    Speaches,
    Local,
}

public sealed record CloudVoiceEntry(
    CloudTtsProvider Provider,
    string VoiceId,
    string Name,
    string? Language,
    string? Gender,
    string? Age)
{
    public string DisplayName => Name;
    public string FullId => $"cloud.{ProviderKey(Provider)}.{VoiceId}";

    public bool Speaks(string? lang)
    {
        if (string.IsNullOrWhiteSpace(Language) || string.IsNullOrWhiteSpace(lang)) return true;
        string a = Language.ToLowerInvariant();
        string b = lang.ToLowerInvariant();
        int da = a.IndexOfAny(['-', '_']);
        int db = b.IndexOfAny(['-', '_']);
        return (da > 0 ? a[..da] : a) == (db > 0 ? b[..db] : b);
    }

    public static string ProviderKey(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge => "edge",
        CloudTtsProvider.Free => "free",
        CloudTtsProvider.Volcengine => "volcengine",
        CloudTtsProvider.Xiaomi => "xiaomi",
        CloudTtsProvider.Moss => "moss",
        CloudTtsProvider.SiliconFlow => "siliconflow",
        CloudTtsProvider.DashScope => "dashscope",
        CloudTtsProvider.MiniMax => "minimax",
        CloudTtsProvider.Fish => "fish",
        CloudTtsProvider.Gemini => "gemini",
        CloudTtsProvider.Azure => "azure",
        CloudTtsProvider.OpenAi => "openai",
        CloudTtsProvider.ElevenLabs => "elevenlabs",
        CloudTtsProvider.Deepgram => "deepgram",
        CloudTtsProvider.VoiceStudio => "voicestudio",
        CloudTtsProvider.Voicebox => "voicebox",
        CloudTtsProvider.MlxAudio => "mlxaudio",
        CloudTtsProvider.Speaches => "speaches",
        CloudTtsProvider.Local => "local",
        _ => "openai",
    };

    public static bool TryParseProviderKey(string pKey, out CloudTtsProvider provider)
    {
        switch (pKey.ToLowerInvariant())
        {
            case "edge": provider = CloudTtsProvider.Edge; return true;
            case "free": provider = CloudTtsProvider.Free; return true;
            case "volcengine": provider = CloudTtsProvider.Volcengine; return true;
            case "fish": provider = CloudTtsProvider.Fish; return true;
            case "gemini": provider = CloudTtsProvider.Gemini; return true;
            case "xiaomi": provider = CloudTtsProvider.Xiaomi; return true;
            case "moss": provider = CloudTtsProvider.Moss; return true;
            case "siliconflow": provider = CloudTtsProvider.SiliconFlow; return true;
            case "dashscope": provider = CloudTtsProvider.DashScope; return true;
            case "minimax": provider = CloudTtsProvider.MiniMax; return true;
            case "azure": provider = CloudTtsProvider.Azure; return true;
            case "openai": provider = CloudTtsProvider.OpenAi; return true;
            case "elevenlabs": provider = CloudTtsProvider.ElevenLabs; return true;
            case "deepgram": provider = CloudTtsProvider.Deepgram; return true;
            case "voicestudio": provider = CloudTtsProvider.VoiceStudio; return true;
            case "voicebox": provider = CloudTtsProvider.Voicebox; return true;
            case "mlxaudio": provider = CloudTtsProvider.MlxAudio; return true;
            case "speaches": provider = CloudTtsProvider.Speaches; return true;
            case "local": provider = CloudTtsProvider.Local; return true;
            default: provider = CloudTtsProvider.OpenAi; return false;
        }
    }
}

public enum ExtraParamValueType
{
    Auto,
    String,
    Number,
    Boolean,
}

public sealed class ExtraParamRow
{
    public string Key { get; set; } = "";
    public string Value { get; set; } = "";
    public ExtraParamValueType ValueType { get; set; } = ExtraParamValueType.Auto;
}

public sealed class HeaderRow
{
    public string Key { get; set; } = "";
    public string Value { get; set; } = "";
}

public sealed record ParsedCurlImport(
    string? ModelOverride,
    string? Instructions,
    string? ResponseFormat,
    List<HeaderRow> Headers,
    List<ExtraParamRow> ExtraRows);

public sealed record CloudVoiceActing(
    string Instruction = "",
    string Head = "",
    string Tail = "",
    string? Style = null,
    double Degree = 1.0,
    string? Emotion = null,
    string Direction = "",
    string? PrevContext = null)
{
    public bool IsFlat =>
        string.IsNullOrEmpty(Instruction) &&
        string.IsNullOrEmpty(Head) &&
        string.IsNullOrEmpty(Tail) &&
        string.IsNullOrEmpty(Style) &&
        string.IsNullOrEmpty(Emotion) &&
        string.IsNullOrEmpty(Direction);

    public string CacheKeyPart =>
        $"{Instruction}|{Head}|{Tail}|{Style ?? ""}|{Degree:0.0}|{Emotion ?? ""}|{Direction}";

    /// <summary>
    /// Converts structured + natural-language fields from <see cref="CastPlaySegment"/> into
    /// provider-ready acting cues strictly from structured fields (no keyword guessing on prose).
    /// </summary>
    public static CloudVoiceActing? FromSegment(CastPlaySegment seg) =>
        FromParts(seg.Direction, seg.Mood, seg.UtteranceKind, seg.VoicePersona, seg.PrevContext);

    public static CloudVoiceActing? FromParts(
        string? direction,
        CastMood mood,
        UtteranceKind utteranceKind,
        string? voicePersona = null,
        string? prevContext = null)
    {
        string dir = (direction ?? "").Trim();
        string persona = (voicePersona ?? "").Trim();
        if (string.IsNullOrEmpty(dir) &&
            mood == CastMood.Neutral &&
            utteranceKind == UtteranceKind.Dialogue &&
            string.IsNullOrEmpty(persona))
        {
            return null;
        }

        var instParts = new List<string>(3);
        if (!string.IsNullOrEmpty(persona)) instParts.Add($"声线特征：{persona}");
        if (utteranceKind == UtteranceKind.InnerThought)
            instParts.Add("内心独白，轻声贴耳");
        else if (utteranceKind == UtteranceKind.SystemAnnounce)
            instParts.Add("平稳清晰的播报口吻");
        if (!string.IsNullOrEmpty(dir))
            instParts.Add($"演播要求：{dir}");
        else if (mood != CastMood.Neutral)
            instParts.Add($"情绪：{MoodLabel(mood)}");

        string? emotion = mood switch
        {
            CastMood.Happy => "happy",
            CastMood.Angry or CastMood.Shout => "angry",
            CastMood.Sad => "sad",
            CastMood.Tense => "fearful",
            CastMood.Calm or CastMood.Warm or CastMood.Soft or CastMood.Whisper or CastMood.Tender => "calm",
            CastMood.Mocking => "disgusted",
            _ => null,
        };

        string? azureStyle = mood switch
        {
            CastMood.Happy => "cheerful",
            CastMood.Angry => "angry",
            CastMood.Sad => "sad",
            CastMood.Tense => "fearful",
            CastMood.Soft or CastMood.Tender => "gentle",
            CastMood.Whisper => "whispering",
            CastMood.Shout => "shouting",
            CastMood.Calm => "calm",
            CastMood.Warm => "affectionate",
            CastMood.Mocking => "disgruntled",
            _ => utteranceKind == UtteranceKind.InnerThought ? "whispering" : null,
        };

        string head = mood switch
        {
            CastMood.Whisper => "[whispering] ",
            CastMood.Soft or CastMood.Tender => "[softly] ",
            CastMood.Happy => "[cheerfully] ",
            CastMood.Sad => "[sadly] ",
            CastMood.Angry => "[angrily] ",
            CastMood.Shout => "[shouting] ",
            CastMood.Tense => "[nervously] ",
            CastMood.Mocking => "[sarcastically] ",
            _ => utteranceKind == UtteranceKind.InnerThought ? "[softly] " : "",
        };

        var acting = new CloudVoiceActing(
            Instruction: string.Join("；", instParts),
            Head: head,
            Tail: "",
            Style: azureStyle,
            Degree: mood is CastMood.Shout or CastMood.Angry ? 1.3 : 1.0,
            Emotion: emotion,
            Direction: dir,
            PrevContext: string.IsNullOrWhiteSpace(prevContext) ? null : prevContext.Trim());
        return acting.IsFlat ? null : acting;
    }

    private static string MoodLabel(CastMood mood) => mood switch
    {
        CastMood.Calm => "沉着平静",
        CastMood.Warm => "温和亲切",
        CastMood.Happy => "愉悦带笑",
        CastMood.Angry => "克制怒意",
        CastMood.Sad => "低落哀伤",
        CastMood.Tense => "紧张急促",
        CastMood.Soft => "轻声柔和",
        CastMood.Whisper => "压低耳语",
        CastMood.Shout => "高声急呼",
        CastMood.Mocking => "讥讽冷笑",
        CastMood.Tender => "温柔深情",
        _ => "自然平静",
    };
}

/// <summary>
/// 1:1 port of <c>LocalVoiceProbe</c> in <c>apple/Yuyue/Speech/CloudVoice.swift</c>:
/// concurrent zero-config discovery for local/LAN OpenAI-compatible TTS servers
/// (VoiceStudio :3900, Voicebox :17493, mlx-audio / Speaches / Custom :8000).
/// </summary>
public sealed class LocalVoiceProbe
{
    public static LocalVoiceProbe Shared { get; } = new();

    public sealed record DiscoveredVoice(string Id, string Name, string Gender);
    public sealed record EndpointInfo(IReadOnlyList<DiscoveredVoice> Voices, string FirstModel);

    private readonly object _gate = new();
    private readonly HashSet<CloudTtsProvider> _live = [];
    private readonly HashSet<CloudTtsProvider> _checked = [];
    private readonly Dictionary<CloudTtsProvider, string> _urls = new();
    private readonly Dictionary<CloudTtsProvider, string> _models = new();
    private readonly Dictionary<CloudTtsProvider, IReadOnlyList<DiscoveredVoice>> _voices = new();

    public bool IsLive(CloudTtsProvider p) { lock (_gate) return _live.Contains(p); }
    public bool WasChecked(CloudTtsProvider p) { lock (_gate) return _checked.Contains(p); }
    public string? DiscoveredUrl(CloudTtsProvider p) { lock (_gate) return _urls.TryGetValue(p, out var u) ? u : null; }
    public string? DiscoveredModel(CloudTtsProvider p) { lock (_gate) return _models.TryGetValue(p, out var m) ? m : null; }
    public IReadOnlyList<DiscoveredVoice> DiscoveredVoices(CloudTtsProvider p) { lock (_gate) return _voices.TryGetValue(p, out var v) ? v : []; }

    public void RecordManualSuccess(CloudTtsProvider p, string baseV1, EndpointInfo info)
    {
        lock (_gate)
        {
            _live.Add(p);
            _checked.Add(p);
            _urls[p] = baseV1;
            if (!string.IsNullOrEmpty(info.FirstModel)) _models[p] = info.FirstModel;
            if (info.Voices.Count > 0) _voices[p] = info.Voices;
        }
    }

    public void Clear(CloudTtsProvider p)
    {
        lock (_gate)
        {
            _live.Remove(p);
            _voices.Remove(p);
        }
    }

    public async Task<bool> ScanAllAsync(LibraryService library, CancellationToken ct = default)
    {
        IReadOnlyDictionary<string, string>? HeadersFor(CloudTtsProvider p)
        {
            var h = CloudVoiceService.ParseCustomHeaders(library.CloudVoices.GetAdvancedParams(p).CustomHeadersJson);
            return h.Count > 0 ? h : null;
        }

        var targets = new List<(CloudTtsProvider Provider, string BaseV1, string? Key, IReadOnlyDictionary<string, string>? CustomHeaders)>();

        string vsUrl = library.CloudVoices.GetSavedUrl(CloudTtsProvider.VoiceStudio);
        targets.Add((CloudTtsProvider.VoiceStudio, CloudVoiceService.NormalizedBaseV1(vsUrl), library.CloudVoices.GetApiKey(CloudTtsProvider.VoiceStudio), HeadersFor(CloudTtsProvider.VoiceStudio)));

        string vbUrl = library.CloudVoices.GetSavedUrl(CloudTtsProvider.Voicebox);
        targets.Add((CloudTtsProvider.Voicebox, CloudVoiceService.NormalizedBaseV1(vbUrl), library.CloudVoices.GetApiKey(CloudTtsProvider.Voicebox), HeadersFor(CloudTtsProvider.Voicebox)));

        bool any8000 = false;
        foreach (var p in new[] { CloudTtsProvider.MlxAudio, CloudTtsProvider.Speaches, CloudTtsProvider.Local })
        {
            string pKey = CloudVoiceEntry.ProviderKey(p);
            if (library.Prefs.CloudVoiceEnabled.Contains(pKey) || library.Prefs.CloudVoiceBaseUrls.ContainsKey(pKey))
            {
                string u = CloudVoiceService.NormalizedBaseV1(library.CloudVoices.GetSavedUrl(p));
                if (!string.IsNullOrEmpty(u))
                {
                    targets.Add((p, u, library.CloudVoices.GetApiKey(p), HeadersFor(p)));
                    any8000 = true;
                }
            }
        }
        if (!any8000)
        {
            targets.Add((CloudTtsProvider.Speaches, "http://127.0.0.1:8000/v1", null, HeadersFor(CloudTtsProvider.Speaches)));
        }

        HashSet<CloudTtsProvider> before;
        lock (_gate) before = new HashSet<CloudTtsProvider>(_live);

        var tasks = targets.Select(async t =>
        {
            try
            {
                var info = await InspectEndpointAsync(t.BaseV1, t.Key, System.TimeSpan.FromMilliseconds(550), passiveScan: true, ct: ct, customHeaders: t.CustomHeaders);
                return (t.Provider, HitBase: (string?)t.BaseV1, Info: (EndpointInfo?)info);
            }
            catch
            {
                return (t.Provider, HitBase: (string?)null, Info: (EndpointInfo?)null);
            }
        }).ToArray();

        var results = await Task.WhenAll(tasks);
        lock (_gate)
        {
            foreach (var (provider, hitBase, info) in results)
            {
                _checked.Add(provider);
                if (!string.IsNullOrEmpty(hitBase) && info is not null)
                {
                    _live.Add(provider);
                    _urls[provider] = hitBase;
                    if (!string.IsNullOrEmpty(info.FirstModel)) _models[provider] = info.FirstModel;
                    if (info.Voices.Count > 0) _voices[provider] = info.Voices;
                }
                else
                {
                    _live.Remove(provider);
                }
            }
            return !before.SetEquals(_live);
        }
    }

    public static async Task<EndpointInfo> InspectEndpointAsync(
        string baseV1,
        string? apiKey,
        System.TimeSpan timeout,
        bool passiveScan = false,
        CancellationToken ct = default,
        IReadOnlyDictionary<string, string>? customHeaders = null)
    {
        if (CloudVoiceService.IsFishTtsEndpoint(baseV1))
        {
            string origin = CloudVoiceService.FishOrigin(baseV1);
            using var fishHttp = new HttpClient { Timeout = timeout };
            async Task<string?> GetFishStrAsync(string url)
            {
                try
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, url);
                    if (!string.IsNullOrWhiteSpace(apiKey))
                        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await fishHttp.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return null;
                    return await resp.Content.ReadAsStringAsync(ct);
                }
                catch { return null; }
            }

            bool fishReachable = false;
            var fishVoices = new List<DiscoveredVoice>
            {
                new("default", "Fish Audio · 默认自然旁白", "female"),
            };
            var fishSeen = new HashSet<string>(StringComparer.Ordinal) { "default" };
            string fishModel = CloudVoiceService.DefaultFishModel;

            foreach (var (url, owned) in new[]
            {
                ($"{origin}/model?self=true&page_size=50&page_number=1&sort_by=created_at", true),
                ($"{origin}/model?page_size=50&page_number=1&sort_by=score", false),
            })
            {
                string? raw = await GetFishStrAsync(url);
                if (raw is null) continue;
                fishReachable = true;
                foreach (var row in CloudVoiceService.ParseFishVoiceItems(raw, owned))
                {
                    if (row.Length >= 2 && !string.IsNullOrEmpty(row[0]) && fishSeen.Add(row[0]))
                        fishVoices.Add(new DiscoveredVoice(row[0], row[1], row.Length > 3 ? row[3] : ""));
                }
            }

            foreach (string path in new[] { $"{origin}/compat/v1/models", $"{origin}/v1/models" })
            {
                string? raw = await GetFishStrAsync(path);
                if (raw is null) continue;
                fishReachable = true;
                var merged = CloudVoiceService.MergedFishModels(CloudVoiceService.ParseFishCatalogModels(raw));
                if (merged.Count > 0) fishModel = merged[0];
                break;
            }

            if (!fishReachable && await GetFishStrAsync($"{origin}/v1/health") is not null)
                fishReachable = true;

            if (!fishReachable)
                throw new HttpRequestException("无法连接到 Fish Audio 语音服务");
            return new EndpointInfo(fishVoices, fishModel);
        }

        string cleanBase = CloudVoiceService.NormalizedBaseV1(baseV1);
        string root = cleanBase.EndsWith("/v1", StringComparison.OrdinalIgnoreCase) ? cleanBase[..^3] : cleanBase;

        using var http = new HttpClient { Timeout = timeout };

        async Task<JsonDocument?> GetJsonAsync(string url)
        {
            try
            {
                using var req = new HttpRequestMessage(HttpMethod.Get, url);
                if (!string.IsNullOrWhiteSpace(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                if (customHeaders is not null)
                {
                    foreach (var (hk, hv) in customHeaders)
                        req.Headers.TryAddWithoutValidation(hk, hv);
                }
                using var resp = await http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) return null;
                string body = await resp.Content.ReadAsStringAsync(ct);
                return JsonDocument.Parse(body);
            }
            catch { return null; }
        }

        var foundVoices = new List<DiscoveredVoice>();
        string firstModel = "";
        bool anyReachable = false;

        foreach (string path in new[] { $"{cleanBase}/audio/voices", $"{cleanBase}/voices", $"{root}/profiles" })
        {
            using var doc = await GetJsonAsync(path);
            if (doc is null) continue;
            anyReachable = true;
            var parsed = ParseVoices(doc.RootElement);
            if (parsed.Count > 0)
            {
                foundVoices = parsed;
                break;
            }
        }

        using (var doc = await GetJsonAsync($"{cleanBase}/models"))
        {
            if (doc is not null)
            {
                anyReachable = true;
                if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                    doc.RootElement.TryGetProperty("data", out var dataArr) &&
                    dataArr.ValueKind == JsonValueKind.Array)
                {
                    var ids = new List<string>();
                    foreach (var el in dataArr.EnumerateArray())
                    {
                        if (el.TryGetProperty("id", out var idEl) && idEl.GetString() is { Length: > 0 } id)
                            ids.Add(id);
                    }
                    if (ids.Count > 0) firstModel = ids[0];
                    if (foundVoices.Count == 0 && passiveScan)
                        anyReachable = false;
                }
            }
        }

        if (!anyReachable)
            throw new HttpRequestException("无法连接到本地语音服务");

        if (foundVoices.Count == 0)
        {
            foundVoices = CloudVoiceService.DefaultLocalVoices
                .Select(v => new DiscoveredVoice(v.Id, v.Name, v.Gender))
                .ToList();
        }
        return new EndpointInfo(foundVoices, firstModel);
    }

    internal static List<DiscoveredVoice> ParseVoices(JsonElement root)
    {
        JsonElement arr = default;
        bool hasArr = false;
        if (root.ValueKind == JsonValueKind.Array)
        {
            arr = root;
            hasArr = true;
        }
        else if (root.ValueKind == JsonValueKind.Object)
        {
            if (root.TryGetProperty("voices", out var v) && v.ValueKind == JsonValueKind.Array) { arr = v; hasArr = true; }
            else if (root.TryGetProperty("data", out var d) && d.ValueKind == JsonValueKind.Array) { arr = d; hasArr = true; }
            else if (root.TryGetProperty("profiles", out var p) && p.ValueKind == JsonValueKind.Array) { arr = p; hasArr = true; }
        }
        if (!hasArr) return [];

        var seen = new HashSet<string>(StringComparer.Ordinal);
        var list = new List<DiscoveredVoice>();
        foreach (var item in arr.EnumerateArray())
        {
            if (item.ValueKind == JsonValueKind.String)
            {
                string s = item.GetString() ?? "";
                if (!string.IsNullOrEmpty(s) && seen.Add(s))
                    list.Add(new DiscoveredVoice(s, s, GuessGender(s)));
            }
            else if (item.ValueKind == JsonValueKind.Object)
            {
                string id = TryGetStr(item, "voice_id") ?? TryGetStr(item, "id") ?? TryGetStr(item, "name") ?? "";
                if (string.IsNullOrEmpty(id) || !seen.Add(id)) continue;
                string name = TryGetStr(item, "name") ?? TryGetStr(item, "title") ?? id;
                string gender = (TryGetStr(item, "gender") ?? GuessGender($"{id} {name}")).ToLowerInvariant();
                list.Add(new DiscoveredVoice(id, name, gender));
            }
        }
        return list;
    }

    private static string? TryGetStr(JsonElement el, string prop) =>
        el.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static string GuessGender(string text)
    {
        string l = text.ToLowerInvariant();
        if (l.StartsWith("af_", StringComparison.Ordinal) || l.StartsWith("bf_", StringComparison.Ordinal) || l.StartsWith("zf_", StringComparison.Ordinal))
            return "female";
        if (l.StartsWith("am_", StringComparison.Ordinal) || l.StartsWith("bm_", StringComparison.Ordinal) || l.StartsWith("zm_", StringComparison.Ordinal))
            return "male";
        return "";
    }
}

/// <summary>
/// 1:1 Windows implementation of <c>apple/Yuyue/Speech/CloudVoice.swift</c>:
/// supports all 13 voice providers (4 domestic: Xiaomi MiMo, SiliconFlow, DashScope, MiniMax;
/// 4 global: Azure, OpenAI, ElevenLabs, Deepgram; 5 local/LAN OpenAI-compatible: VoiceStudio, Voicebox,
/// mlx-audio, Speaches, Custom Local), 300 MB persistent LRU audio cache, Companion API key reuse,
/// paid-cloud daily character budget enforcement, and automatic MP3→WAV decoding for seamless mixer/player use.
/// </summary>
public sealed class CloudVoiceService
{
    public const long MaxPersistentCacheBytes = 300_000_000L; // 300 MB

    private static readonly HttpClient Http = new() { Timeout = System.TimeSpan.FromSeconds(45) };
    private static readonly HttpClient LocalHttp = new() { Timeout = System.TimeSpan.FromSeconds(90) };
    private int _trimCounter;

    private sealed class InFlightFetch
    {
        public CancellationTokenSource SharedCts { get; } = new();
        public Task<byte[]> Task { get; set; } = null!;
        public int RefCount;
    }

    private readonly object _inFlightLock = new();
    private readonly Dictionary<string, InFlightFetch> _inFlightFetches = new(StringComparer.OrdinalIgnoreCase);

    private async Task<byte[]> CoalesceFetchAsync(string key, Func<CancellationToken, Task<byte[]>> factory, CancellationToken callerCt)
    {
        callerCt.ThrowIfCancellationRequested();
        InFlightFetch entry;
        bool isOwner = false;
        lock (_inFlightLock)
        {
            if (!_inFlightFetches.TryGetValue(key, out entry!))
            {
                entry = new InFlightFetch { RefCount = 1 };
                entry.Task = RunOwnedFetchAsync(key, entry, factory);
                _inFlightFetches[key] = entry;
                isOwner = true;
            }
            else
            {
                entry.RefCount++;
            }
        }
        _ = isOwner;

        try
        {
            return await entry.Task.WaitAsync(callerCt);
        }
        catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
        {
            bool cancelShared = false;
            lock (_inFlightLock)
            {
                entry.RefCount--;
                if (entry.RefCount <= 0)
                {
                    _inFlightFetches.Remove(key);
                    cancelShared = true;
                }
            }
            if (cancelShared)
            {
                try { entry.SharedCts.Cancel(); } catch { }
            }
            throw;
        }
    }

    private async Task<byte[]> RunOwnedFetchAsync(string key, InFlightFetch entry, Func<CancellationToken, Task<byte[]>> factory)
    {
        try
        {
            return await factory(entry.SharedCts.Token);
        }
        finally
        {
            lock (_inFlightLock)
            {
                if (_inFlightFetches.TryGetValue(key, out var cur) && ReferenceEquals(cur, entry))
                    _inFlightFetches.Remove(key);
            }
            try { entry.SharedCts.Dispose(); } catch { }
        }
    }

    public static readonly CloudTtsProvider[] AllProviders =
    [
        CloudTtsProvider.Edge,
        CloudTtsProvider.Free,
        CloudTtsProvider.Volcengine,
        CloudTtsProvider.Xiaomi,
        CloudTtsProvider.Moss,
        CloudTtsProvider.SiliconFlow,
        CloudTtsProvider.DashScope,
        CloudTtsProvider.MiniMax,
        CloudTtsProvider.Fish,
        CloudTtsProvider.Gemini,
        CloudTtsProvider.Azure,
        CloudTtsProvider.OpenAi,
        CloudTtsProvider.ElevenLabs,
        CloudTtsProvider.Deepgram,
        CloudTtsProvider.VoiceStudio,
        CloudTtsProvider.Voicebox,
        CloudTtsProvider.MlxAudio,
        CloudTtsProvider.Speaches,
        CloudTtsProvider.Local,
    ];

    public static CloudProviderGroup ProviderGroup(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Free or CloudTtsProvider.Volcengine or CloudTtsProvider.Xiaomi or CloudTtsProvider.Moss or CloudTtsProvider.SiliconFlow or CloudTtsProvider.DashScope or CloudTtsProvider.MiniMax => CloudProviderGroup.Domestic,
        CloudTtsProvider.Edge or CloudTtsProvider.Fish or CloudTtsProvider.Gemini or CloudTtsProvider.Azure or CloudTtsProvider.OpenAi or CloudTtsProvider.ElevenLabs or CloudTtsProvider.Deepgram => CloudProviderGroup.Global,
        _ => CloudProviderGroup.Local,
    };

    public static bool IsLocalProvider(CloudTtsProvider p) => ProviderGroup(p) == CloudProviderGroup.Local;
    public static bool IsFreeOnline(CloudTtsProvider p) => p is CloudTtsProvider.Edge or CloudTtsProvider.Free;
    public static bool IsPaidCloud(CloudTtsProvider p) => !IsLocalProvider(p) && !IsFreeOnline(p);
    public static bool NeedsKey(CloudTtsProvider p) => !IsLocalProvider(p) && !IsFreeOnline(p);

    /// <summary>
    /// Tier 2 JSON paid cloud providers that support custom voices and advanced parameters
    /// (model override, default instructions, extra JSON body parameters).
    /// Excludes Fish (dedicated Fish custom voice panel) and Tier 3 (Edge, Free, Azure, Deepgram).
    /// </summary>
    public static bool SupportsCloudCustomAndAdvanced(CloudTtsProvider p) => p is
        CloudTtsProvider.OpenAi
        or CloudTtsProvider.MiniMax
        or CloudTtsProvider.DashScope
        or CloudTtsProvider.Volcengine
        or CloudTtsProvider.SiliconFlow
        or CloudTtsProvider.ElevenLabs
        or CloudTtsProvider.Gemini
        or CloudTtsProvider.Moss
        or CloudTtsProvider.Xiaomi;

    public static bool SupportsCloudInstructions(CloudTtsProvider p) => p is
        CloudTtsProvider.OpenAi
        or CloudTtsProvider.Moss
        or CloudTtsProvider.DashScope
        or CloudTtsProvider.Gemini
        or CloudTtsProvider.Xiaomi
        or CloudTtsProvider.Volcengine;

    public static string[] GetModelPresets(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.OpenAi => ["gpt-4o-mini-tts", "tts-1", "tts-1-hd"],
        CloudTtsProvider.MiniMax => ["speech-2.8-hd", "speech-2.8-turbo", "speech-2.6-hd", "speech-02-hd"],
        CloudTtsProvider.DashScope => ["qwen3-tts-flash", "qwen-tts"],
        CloudTtsProvider.Volcengine => ["seed-tts-2.0", "seed-tts-1.0"],
        CloudTtsProvider.SiliconFlow => ["FunAudioLLM/CosyVoice2-0.5B", "fishaudio/fish-speech-1.5", "IndexTeam/IndexTTS-2"],
        CloudTtsProvider.ElevenLabs => ["eleven_flash_v2_5", "eleven_v3", "eleven_multilingual_v2"],
        CloudTtsProvider.Gemini => ["gemini-3.8-flash-tts", "gemini-2.5-flash-preview-tts", "gemini-2.5-pro-preview-tts"],
        CloudTtsProvider.Moss => ["moss-tts-2.0-pro", "moss-tts-2.0-lite"],
        CloudTtsProvider.Xiaomi => ["mimo-v2.5-tts"],
        _ => Array.Empty<string>(),
    };

    public static HashSet<string> GetProtectedExtraKeys(CloudTtsProvider provider) => provider switch
    {
        CloudTtsProvider.OpenAi or CloudTtsProvider.Moss or CloudTtsProvider.SiliconFlow =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "input", "voice" },
        CloudTtsProvider.DashScope =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "input" },
        CloudTtsProvider.MiniMax =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "text", "stream", "output_format" },
        CloudTtsProvider.ElevenLabs =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "text" },
        CloudTtsProvider.Gemini =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "contents" },
        CloudTtsProvider.Xiaomi =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "messages", "audio" },
        CloudTtsProvider.Volcengine =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "text", "app", "user" },
        _ when IsLocalProvider(provider) =>
            new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "input", "voice" },
        _ => new HashSet<string>(StringComparer.OrdinalIgnoreCase),
    };

    public static string ProviderDisplayName(CloudTtsProvider p, DevicePrefs? prefs = null) => p switch
    {
        CloudTtsProvider.Edge => "微软 Edge",
        CloudTtsProvider.Free => "百度在线语音",
        CloudTtsProvider.Volcengine => "火山引擎（豆包）",
        CloudTtsProvider.Fish => "Fish Audio",
        CloudTtsProvider.Gemini => "Google Gemini",
        CloudTtsProvider.Xiaomi => "小米 MiMo",
        CloudTtsProvider.Moss => "MOSS-TTS",
        CloudTtsProvider.SiliconFlow => "硅基流动",
        CloudTtsProvider.DashScope => "阿里云百炼",
        CloudTtsProvider.MiniMax => "MiniMax",
        CloudTtsProvider.Azure => "微软 Azure",
        CloudTtsProvider.OpenAi => "OpenAI",
        CloudTtsProvider.ElevenLabs => "ElevenLabs",
        CloudTtsProvider.Deepgram => "Deepgram",
        CloudTtsProvider.VoiceStudio => "VoiceStudio",
        CloudTtsProvider.Voicebox => "Voicebox",
        CloudTtsProvider.MlxAudio => "mlx-audio",
        CloudTtsProvider.Speaches => "Speaches",
        CloudTtsProvider.Local => prefs is not null
            && prefs.CloudVoiceCustomNames.TryGetValue("local", out var custom)
            && !string.IsNullOrWhiteSpace(custom)
                ? custom.Trim()
                : "自定义语音接口",
        _ => p.ToString(),
    };

    public static string? ProviderBadge(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge or CloudTtsProvider.Free => "免密钥",
        CloudTtsProvider.Xiaomi => "限时免费",
        CloudTtsProvider.Moss => "高性价比",
        CloudTtsProvider.Volcengine or CloudTtsProvider.Fish or CloudTtsProvider.Azure or CloudTtsProvider.Deepgram => "含免费额度",
        CloudTtsProvider.VoiceStudio or CloudTtsProvider.Voicebox or CloudTtsProvider.MlxAudio or CloudTtsProvider.Speaches => "本机开源",
        _ => null,
    };

    public static string ProviderKeyHint(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge or CloudTtsProvider.Free => "免填密钥",
        CloudTtsProvider.Volcengine => "AppID|Access Token 或单独填写 Access Token",
        CloudTtsProvider.Fish => "Fish Audio API 密钥",
        CloudTtsProvider.Gemini => "AIza…",
        CloudTtsProvider.Xiaomi or CloudTtsProvider.Moss or CloudTtsProvider.SiliconFlow or CloudTtsProvider.DashScope or CloudTtsProvider.OpenAi => "sk-…",
        CloudTtsProvider.MiniMax => "eyJ…",
        CloudTtsProvider.Azure => "资源的密钥 1",
        CloudTtsProvider.ElevenLabs => "sk_…",
        CloudTtsProvider.Deepgram => "Token…",
        _ => "本机无需填写",
    };

    public static string ProviderHelp(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge => "免注册、免填密钥，直连微软 Edge 自然神经语音（晓晓、云希、Ava 等），已朗读句子自动缓存在本机。",
        CloudTtsProvider.Free => "免注册、免填密钥，直连百度翻译公共语音接口，已朗读句子自动缓存在本机；高频朗读建议下载本机离线语音。",
        CloudTtsProvider.Volcengine => "火山引擎语音合成（豆包 Seed TTS 2.0/3.0），在控制台新建应用获取 AppID 与 Access Token，支持情绪演播。",
        CloudTtsProvider.Fish => "在 fish.audio 控制台新建 API 密钥，默认使用最新 S3 Pro 引擎（可切 Drama 3 / S2.1 Pro 等），支持演播提示词与社区声音库。",
        CloudTtsProvider.Gemini => "在 aistudio.google.com 获取 Gemini API 密钥（可一键复用书伴密钥），支持自然语言导演控情与精准中英多音字。",
        CloudTtsProvider.Xiaomi => "在 platform.xiaomimimo.com 控制台新建 API 密钥，当前限时免费，支持自然语言导演语气控制。",
        CloudTtsProvider.Moss => "在 studio.mosi.cn 控制台获取 API 密钥，MOSS-TTS-2.0-Pro 支持原生 48 kHz 高保真音质与自然语言演播指令。",
        CloudTtsProvider.SiliconFlow => "cloud.siliconflow.cn › API 密钥新建。内置 CosyVoice2 音色并支持控制台克隆音色。",
        CloudTtsProvider.DashScope => "在阿里云百炼控制台获取 API 密钥，千问3-TTS 按字计费（约 0.1 元/千字），支持语气指令，新开通含免费体验包。",
        CloudTtsProvider.MiniMax => "platform.minimaxi.com › 接口密钥新建。默认使用 Speech-2.8-HD，支持高拟真呼吸感、情绪与角色朗读。",
        CloudTtsProvider.OpenAi => "在 platform.openai.com › API keys 创建密钥。费用按字数计算，由你的账号直接结算。",
        CloudTtsProvider.Azure => "在 Azure 门户创建「语音」资源，复制密钥和区域（如 eastasia），含免费额度。",
        CloudTtsProvider.ElevenLabs => "在 elevenlabs.io › 个人资料 › API Keys 创建密钥，额度按字数计算。",
        CloudTtsProvider.Deepgram => "在 console.deepgram.com 新建 API 密钥，Aura-2 英文极速低延迟，注册含免费体验金。",
        CloudTtsProvider.VoiceStudio => "在本机启动 VoiceStudio（默认端口 3900），语阅会自动连接你在其中保存的克隆音色。",
        CloudTtsProvider.Voicebox => "在本机启动 Voicebox（默认端口 17493），直接复用其本地多引擎音色，完全离线。",
        CloudTtsProvider.MlxAudio => "连接运行 mlx-audio.server 的局域网或本机（默认端口 8000）。",
        CloudTtsProvider.Speaches => "通过 Docker 部署 Speaches（默认端口 8000），适合本机或家里 NAS 局域网共享。",
        CloudTtsProvider.Local => "支持 GPT-SoVITS、Kokoro-FastAPI、LocalAI、unspeech 等兼容 OpenAI /v1/audio/speech 的服务，也支持 Fish Audio /v1/tts 接口。",
        _ => "",
    };

    public static string DefaultLocalUrl(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.VoiceStudio => "http://127.0.0.1:3900/v1",
        CloudTtsProvider.Voicebox => "http://127.0.0.1:17493/v1",
        CloudTtsProvider.MlxAudio or CloudTtsProvider.Speaches or CloudTtsProvider.Local => "http://127.0.0.1:8000/v1",
        _ => "",
    };

    public const string DefaultFishModel = "s3-pro";

    public static readonly (string Id, string Name)[] FishBuiltInModels =
    [
        ("s3-pro", "S3 Pro · 推荐"),
        ("s3-pro-free", "S3 Pro Free · 免费额度"),
        ("drama-3", "Drama 3 · 表现力演绎"),
        ("s2.1-pro", "S2.1 Pro"),
        ("s2.1-pro-free", "S2.1 Pro Free"),
        ("s2-pro", "S2 Pro"),
        ("s1", "S1 · 旧版"),
    ];

    public static string FishModelDisplayName(string? id)
    {
        string norm = NormalizeFishTtsModel(id);
        foreach (var item in FishBuiltInModels)
        {
            if (string.Equals(item.Id, norm, StringComparison.OrdinalIgnoreCase))
                return item.Name;
        }
        return norm;
    }

    public static string NormalizeFishTtsModel(string? raw)
    {
        string s = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(s)) return DefaultFishModel;
        if (s.StartsWith("fish-audio/", StringComparison.OrdinalIgnoreCase))
            s = s["fish-audio/".Length..];
        if (s.EndsWith(":free", StringComparison.OrdinalIgnoreCase))
            s = s[..^":free".Length] + "-free";
        s = s.Trim();
        return string.IsNullOrEmpty(s) ? DefaultFishModel : s;
    }

    public string ResolveFishTtsModel(CloudTtsProvider provider)
    {
        string saved = GetSavedModel(provider).Trim();
        if (IsLocalProvider(provider) && string.Equals(saved, "kokoro", StringComparison.OrdinalIgnoreCase))
            return DefaultFishModel;
        return NormalizeFishTtsModel(saved);
    }

    public IReadOnlyList<string> GetAvailableFishModels(CloudTtsProvider provider = CloudTtsProvider.Fish)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        IReadOnlyList<string> cached = _library.Prefs.CachedCloudModels.TryGetValue(pKey, out var list) && list is { Count: > 0 }
            ? list
            : [];
        var merged = MergedFishModels(cached);
        string current = ResolveFishTtsModel(provider);
        if (!merged.Any(m => string.Equals(m, current, StringComparison.OrdinalIgnoreCase)))
            merged.Insert(0, current);
        return merged;
    }

    public static bool IsFishTtsEndpoint(string? rawUrl)
    {
        string s = (rawUrl ?? "").Trim();
        if (string.IsNullOrEmpty(s)) return false;
        int q = s.IndexOfAny(['?', '#']);
        if (q >= 0) s = s[..q];
        s = s.TrimEnd('/');
        if (s.Contains("/compat/v1", StringComparison.OrdinalIgnoreCase) ||
            s.Contains("/openai/v1", StringComparison.OrdinalIgnoreCase) ||
            s.EndsWith("/audio/speech", StringComparison.OrdinalIgnoreCase))
            return false;
        if (s.EndsWith("/v1/tts", StringComparison.OrdinalIgnoreCase)) return true;
        return Uri.TryCreate(s, UriKind.Absolute, out var uri) &&
               string.Equals(uri.Host, "api.fish.audio", StringComparison.OrdinalIgnoreCase);
    }

    public static string FishOrigin(string? rawUrl)
    {
        string s = (rawUrl ?? "").Trim();
        int q = s.IndexOfAny(['?', '#']);
        if (q >= 0) s = s[..q];
        s = s.TrimEnd('/');
        if (s.EndsWith("/v1/tts", StringComparison.OrdinalIgnoreCase))
            s = s[..^"/v1/tts".Length];
        else if (s.EndsWith("/v1", StringComparison.OrdinalIgnoreCase))
            s = s[..^"/v1".Length];
        return s.TrimEnd('/');
    }

    public static List<string> ParseFishCatalogModels(string rawJson)
    {
        HashSet<string> nonTts = new(StringComparer.Ordinal)
        {
            "transcribe", "asr", "whisper", "live3", "stt", "embedding", "rerank",
        };
        var outList = new List<string>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            using var doc = JsonDocument.Parse(rawJson);
            JsonElement arr = default;
            bool hasArr = false;
            if (doc.RootElement.ValueKind == JsonValueKind.Array)
            {
                arr = doc.RootElement;
                hasArr = true;
            }
            else if (doc.RootElement.ValueKind == JsonValueKind.Object)
            {
                if (doc.RootElement.TryGetProperty("data", out var d) && d.ValueKind == JsonValueKind.Array) { arr = d; hasArr = true; }
                else if (doc.RootElement.TryGetProperty("models", out var m) && m.ValueKind == JsonValueKind.Array) { arr = m; hasArr = true; }
            }
            if (!hasArr) return outList;

            foreach (var el in arr.EnumerateArray())
            {
                string rawId = "";
                if (el.ValueKind == JsonValueKind.String)
                {
                    rawId = el.GetString() ?? "";
                }
                else if (el.ValueKind == JsonValueKind.Object)
                {
                    if (el.TryGetProperty("id", out var idEl) && idEl.ValueKind == JsonValueKind.String)
                        rawId = idEl.GetString() ?? "";
                    else if (el.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String)
                        rawId = nEl.GetString() ?? "";
                }
                rawId = rawId.Trim();
                if (string.IsNullOrEmpty(rawId)) continue;
                string norm = NormalizeFishTtsModel(rawId);
                string low = norm.ToLowerInvariant();
                var tokens = System.Text.RegularExpressions.Regex.Split(low, @"[^a-z0-9]+");
                if (tokens.Any(t => nonTts.Contains(t))
                    || (tokens.Contains("voice") && tokens.Contains("design")))
                    continue;
                if (seen.Add(norm)) outList.Add(norm);
            }
        }
        catch { }
        return outList;
    }

    public static List<string> MergedFishModels(IEnumerable<string> discovered)
    {
        var builtInIds = FishBuiltInModels.Select(m => m.Id).ToList();
        var builtInSet = new HashSet<string>(builtInIds, StringComparer.OrdinalIgnoreCase);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var outList = new List<string>();
        foreach (string raw in discovered)
        {
            string norm = NormalizeFishTtsModel(raw);
            if (!builtInSet.Contains(norm) && seen.Add(norm))
                outList.Add(norm);
        }
        foreach (string id in builtInIds)
        {
            if (seen.Add(id)) outList.Add(id);
        }
        return outList;
    }

    public sealed record FishVoicePage(
        List<string[]> Items,
        int Total,
        int PageNumber,
        int PageSize,
        bool HasMore);

    public sealed record FishSingleVoice(
        string Id,
        string Title,
        bool RejectedNonTts);

    public sealed record CustomFishVoice(
        string Id,
        string Name);

    public const int FishCommunityPageSize = 50;

    public bool IsFishProvider(CloudTtsProvider provider) =>
        provider == CloudTtsProvider.Fish ||
        (IsLocalProvider(provider) && IsFishTtsEndpoint(GetSavedUrl(provider)));

    public string FishOriginForProvider(CloudTtsProvider provider) =>
        provider == CloudTtsProvider.Fish ? "https://api.fish.audio" : FishOrigin(GetSavedUrl(provider));

    public static string ExtractFishReferenceId(string? raw)
    {
        static string CleanToken(string input) => input.Trim().Trim('"', '\'', '`').Trim();
        static bool HasWhitespace(string input)
        {
            foreach (char c in input)
            {
                if (char.IsWhiteSpace(c)) return true;
            }
            return false;
        }

        string s = CleanToken(raw ?? "");
        if (string.IsNullOrEmpty(s)) return "";

        if (s.Contains("://", StringComparison.Ordinal) && Uri.TryCreate(s, UriKind.Absolute, out var uri))
        {
            string query = uri.Query.TrimStart('?');
            if (!string.IsNullOrEmpty(query))
            {
                foreach (string pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
                {
                    int eq = pair.IndexOf('=');
                    if (eq > 0 && string.Equals(pair[..eq], "reference_id", StringComparison.OrdinalIgnoreCase))
                    {
                        string val = CleanToken(Uri.UnescapeDataString(pair[(eq + 1)..]));
                        if (!string.IsNullOrEmpty(val) && !HasWhitespace(val) && !val.Contains('/'))
                            return val;
                    }
                }
            }

            string[] segments = uri.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < segments.Length; i++)
            {
                string seg = segments[i].ToLowerInvariant();
                if (seg is "m" or "model" or "models" && i + 1 < segments.Length)
                {
                    string cand = CleanToken(Uri.UnescapeDataString(segments[i + 1]));
                    if (!string.IsNullOrEmpty(cand) && !HasWhitespace(cand))
                        return cand;
                }
            }

            string host = uri.Host.ToLowerInvariant();
            if ((host == "fish.audio" || host.EndsWith(".fish.audio", StringComparison.Ordinal)) && segments.Length > 0)
            {
                HashSet<string> reserved = new(StringComparer.OrdinalIgnoreCase)
                {
                    "m", "model", "models", "discovery", "app", "tts", "v1", "zh-cn", "zh-tw", "en",
                };
                string cand = CleanToken(Uri.UnescapeDataString(segments[^1]));
                if (!string.IsNullOrEmpty(cand) && !reserved.Contains(cand))
                    return cand;
            }
            return "";
        }

        if (s.StartsWith("reference_id=", StringComparison.OrdinalIgnoreCase))
            s = CleanToken(s["reference_id=".Length..]);
        else if (s.StartsWith("reference_id:", StringComparison.OrdinalIgnoreCase))
            s = CleanToken(s["reference_id:".Length..]);

        if (string.IsNullOrEmpty(s) || HasWhitespace(s) || s.IndexOfAny(['/', '?', '#']) >= 0)
            return "";
        return s;
    }

    public static FishVoicePage ParseFishVoicePage(string rawJson, bool owned, int pageNumber, int pageSize)
    {
        int effectiveSize = Math.Max(1, pageSize);
        var rows = new List<string[]>();
        int total = 0;
        bool? explicitHasMore = null;
        int rawCount = 0;

        try
        {
            using var doc = JsonDocument.Parse(rawJson);
            JsonElement items = default;
            bool hasItems = false;
            if (doc.RootElement.ValueKind == JsonValueKind.Object)
            {
                if (doc.RootElement.TryGetProperty("total", out var totalEl) && totalEl.ValueKind == JsonValueKind.Number && totalEl.TryGetInt32(out int t))
                    total = Math.Max(0, t);
                if (doc.RootElement.TryGetProperty("has_more", out var hmEl) && hmEl.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    explicitHasMore = hmEl.GetBoolean();
                if (doc.RootElement.TryGetProperty("items", out var it) && it.ValueKind == JsonValueKind.Array)
                {
                    items = it;
                    hasItems = true;
                }
            }
            else if (doc.RootElement.ValueKind == JsonValueKind.Array)
            {
                items = doc.RootElement;
                hasItems = true;
            }
            if (!hasItems)
                return new FishVoicePage(rows, total, pageNumber, effectiveSize, false);

            foreach (var el in items.EnumerateArray())
            {
                rawCount++;
                if (el.ValueKind != JsonValueKind.Object) continue;
                string id = el.TryGetProperty("_id", out var ip) && ip.ValueKind == JsonValueKind.String
                    ? ip.GetString() ?? ""
                    : (el.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String ? idp.GetString() ?? "" : "");
                string rawTitle = el.TryGetProperty("title", out var tp) && tp.ValueKind == JsonValueKind.String
                    ? (tp.GetString() ?? "").Trim()
                    : "";
                if (string.IsNullOrEmpty(id) || string.IsNullOrEmpty(rawTitle)) continue;

                if (el.TryGetProperty("type", out var typeProp) && typeProp.ValueKind == JsonValueKind.String)
                {
                    string t = (typeProp.GetString() ?? "").Trim();
                    if (!string.IsNullOrEmpty(t) && !string.Equals(t, "tts", StringComparison.OrdinalIgnoreCase))
                        continue;
                }
                if (el.TryGetProperty("state", out var stateProp) && stateProp.ValueKind == JsonValueKind.String &&
                    string.Equals(stateProp.GetString(), "failed", StringComparison.OrdinalIgnoreCase))
                    continue;

                string title = owned && !rawTitle.Contains("我的音色", StringComparison.Ordinal)
                    ? $"{rawTitle} · 我的音色"
                    : rawTitle;
                rows.Add([id, title, "", "", ""]);
            }
        }
        catch
        {
            return new FishVoicePage(rows, 0, pageNumber, effectiveSize, false);
        }

        bool hasMore = explicitHasMore ?? (total > 0 ? pageNumber * effectiveSize < total : rawCount >= effectiveSize);
        return new FishVoicePage(rows, total, pageNumber, effectiveSize, hasMore);
    }

    public static List<string[]> ParseFishVoiceItems(string rawJson, bool owned) =>
        ParseFishVoicePage(rawJson, owned, 1, FishCommunityPageSize).Items;

    public static FishSingleVoice? ParseFishSingleVoiceItem(string rawJson, string fallbackId)
    {
        try
        {
            using var doc = JsonDocument.Parse(rawJson);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
            JsonElement obj = doc.RootElement;
            if (obj.TryGetProperty("data", out var dataEl) && dataEl.ValueKind == JsonValueKind.Object)
                obj = dataEl;
            else if (obj.TryGetProperty("item", out var itemEl) && itemEl.ValueKind == JsonValueKind.Object)
                obj = itemEl;

            if (obj.TryGetProperty("type", out var typeProp) && typeProp.ValueKind == JsonValueKind.String)
            {
                string t = (typeProp.GetString() ?? "").Trim();
                if (!string.IsNullOrEmpty(t) && !string.Equals(t, "tts", StringComparison.OrdinalIgnoreCase))
                    return new FishSingleVoice(fallbackId, "", RejectedNonTts: true);
            }
            if (obj.TryGetProperty("state", out var stateProp) && stateProp.ValueKind == JsonValueKind.String &&
                string.Equals(stateProp.GetString(), "failed", StringComparison.OrdinalIgnoreCase))
                return null;

            string id = obj.TryGetProperty("_id", out var ip) && ip.ValueKind == JsonValueKind.String
                ? (ip.GetString() ?? "").Trim()
                : (obj.TryGetProperty("id", out var idp) && idp.ValueKind == JsonValueKind.String ? (idp.GetString() ?? "").Trim() : "");
            if (string.IsNullOrEmpty(id)) id = fallbackId;

            string title = obj.TryGetProperty("title", out var tp) && tp.ValueKind == JsonValueKind.String
                ? (tp.GetString() ?? "").Trim()
                : "";
            return new FishSingleVoice(id, title, RejectedNonTts: false);
        }
        catch
        {
            return null;
        }
    }

    public static List<string[]> MergeFishVoiceRows(
        IReadOnlyList<string[]> custom,
        IReadOnlyList<string[]> catalog,
        bool includeDefault)
    {
        var outList = new List<string[]>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        if (includeDefault)
        {
            outList.Add(["default", "Fish Audio · 默认自然旁白", "", "female", "young"]);
            seen.Add("default");
        }
        foreach (var row in custom)
        {
            if (row.Length >= 2 && !string.IsNullOrEmpty(row[0]) && seen.Add(row[0]))
                outList.Add(row);
        }
        foreach (var row in catalog)
        {
            if (row.Length >= 2 && !string.IsNullOrEmpty(row[0]) && seen.Add(row[0]))
                outList.Add(row);
        }
        return outList;
    }

    private static string BuildFishModelQueryUrl(
        string origin,
        int pageNumber,
        int pageSize,
        string sortBy,
        bool selfOnly = false,
        string? title = null)
    {
        var sb = new StringBuilder();
        sb.Append(origin).Append("/model?");
        if (selfOnly) sb.Append("self=true&");
        sb.Append("page_size=").Append(pageSize);
        sb.Append("&page_number=").Append(Math.Max(1, pageNumber));
        sb.Append("&sort_by=").Append(Uri.EscapeDataString(string.IsNullOrWhiteSpace(sortBy) ? "score" : sortBy));
        string q = (title ?? "").Trim();
        if (!string.IsNullOrEmpty(q))
            sb.Append("&title=").Append(Uri.EscapeDataString(q));
        return sb.ToString();
    }

    public sealed record CustomCloudVoiceItem(string Id, string Name, string Language);

    public IReadOnlyList<CustomCloudVoiceItem> GetCustomVoices(CloudTtsProvider provider)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows) || rows.Count == 0)
            return Array.Empty<CustomCloudVoiceItem>();
        return rows
            .Where(r => r.Length >= 1 && !string.IsNullOrWhiteSpace(r[0]))
            .Select(r => new CustomCloudVoiceItem(
                r[0].Trim(),
                r.Length > 1 && !string.IsNullOrWhiteSpace(r[1]) ? r[1].Trim() : r[0].Trim(),
                r.Length > 2 ? (r[2] ?? "").Trim() : ""))
            .ToArray();
    }

    public void SaveCustomVoice(CloudTtsProvider provider, string id, string? name, string? language = null)
    {
        string cleanId = (id ?? "").Trim();
        if (string.IsNullOrEmpty(cleanId)) return;
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        string trimmedName = (name ?? "").Trim();
        string displayName = string.IsNullOrEmpty(trimmedName) ? cleanId : trimmedName;
        string cleanLang = (language ?? "").Trim().Replace('_', '-');
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows))
        {
            rows = new List<string[]>();
            _library.Prefs.CustomCloudVoices[pKey] = rows;
        }
        rows.RemoveAll(r => r.Length > 0 && string.Equals(r[0], cleanId, StringComparison.OrdinalIgnoreCase));
        rows.Insert(0, [cleanId, displayName, cleanLang, "", ""]);
        _library.SavePrefs();
    }

    public void RemoveCustomVoice(CloudTtsProvider provider, string id)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows)) return;
        rows.RemoveAll(r => r.Length > 0 && string.Equals(r[0], id, StringComparison.OrdinalIgnoreCase));
        if (rows.Count == 0)
            _library.Prefs.CustomCloudVoices.Remove(pKey);
        _library.SavePrefs();
    }

    public CustomTtsAdvancedParams GetAdvancedParams(CloudTtsProvider provider)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (_library.Prefs.CloudVoiceAdvancedParams is not null
            && _library.Prefs.CloudVoiceAdvancedParams.TryGetValue(pKey, out var adv)
            && adv is not null)
        {
            return new CustomTtsAdvancedParams
            {
                ModelOverride = (adv.ModelOverride ?? "").Trim(),
                ResponseFormat = NormalizeResponseFormat(adv.ResponseFormat),
                LanguageParamMode = NormalizeLanguageParamMode(adv.LanguageParamMode),
                CustomLanguageTag = (adv.CustomLanguageTag ?? "").Trim(),
                DefaultInstructions = (adv.DefaultInstructions ?? "").Trim(),
                ExtraBodyJson = (adv.ExtraBodyJson ?? "").Trim(),
                CustomHeadersJson = (adv.CustomHeadersJson ?? "").Trim(),
            };
        }
        return new CustomTtsAdvancedParams();
    }

    public void SaveAdvancedParams(CloudTtsProvider provider, CustomTtsAdvancedParams adv)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        var normalized = new CustomTtsAdvancedParams
        {
            ModelOverride = (adv.ModelOverride ?? "").Trim(),
            ResponseFormat = NormalizeResponseFormat(adv.ResponseFormat),
            LanguageParamMode = NormalizeLanguageParamMode(adv.LanguageParamMode),
            CustomLanguageTag = (adv.CustomLanguageTag ?? "").Trim(),
            DefaultInstructions = (adv.DefaultInstructions ?? "").Trim(),
            ExtraBodyJson = (adv.ExtraBodyJson ?? "").Trim(),
            CustomHeadersJson = (adv.CustomHeadersJson ?? "").Trim(),
        };
        _library.Prefs.CloudVoiceAdvancedParams ??= new(StringComparer.OrdinalIgnoreCase);
        if (normalized.IsDefault)
            _library.Prefs.CloudVoiceAdvancedParams.Remove(pKey);
        else
            _library.Prefs.CloudVoiceAdvancedParams[pKey] = normalized;
        _library.SavePrefs();
    }

    public static string NormalizeResponseFormat(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "mp3" => "mp3",
        "wav" => "wav",
        "opus" => "opus",
        "aac" => "aac",
        _ => "auto",
    };

    public static string NormalizeLanguageParamMode(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "auto" => "auto",
        "custom" => "custom",
        _ => "off",
    };

    public static bool TryValidateJsonObject(string? raw, out string? error)
    {
        string trimmed = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            error = null;
            return true;
        }
        try
        {
            var node = JsonNode.Parse(trimmed);
            if (node is JsonObject)
            {
                error = null;
                return true;
            }
            error = "附加 JSON 参数格式有误，需为 JSON 对象";
            return false;
        }
        catch
        {
            error = "附加 JSON 参数格式有误，需为 JSON 对象";
            return false;
        }
    }

    private static readonly JsonSerializerOptions PrettyJsonOpts = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static (string Label, JsonNode Value) InferExtraParamValue(string raw, ExtraParamValueType valueType)
    {
        string text = raw ?? "";
        string trimmed = text.Trim();

        switch (valueType)
        {
            case ExtraParamValueType.String:
                return ("文本", JsonValue.Create(text)!);

            case ExtraParamValueType.Number:
                if (long.TryParse(trimmed, NumberStyles.Integer, CultureInfo.InvariantCulture, out long forcedInt))
                    return ("数字", JsonValue.Create(forcedInt)!);
                if (double.TryParse(trimmed, NumberStyles.Float, CultureInfo.InvariantCulture, out double forcedDbl) && double.IsFinite(forcedDbl))
                    return ("数字", JsonValue.Create(forcedDbl)!);
                return ("文本", JsonValue.Create(text)!);

            case ExtraParamValueType.Boolean:
                if (string.Equals(trimmed, "true", StringComparison.OrdinalIgnoreCase))
                    return ("布尔", JsonValue.Create(true)!);
                if (string.Equals(trimmed, "false", StringComparison.OrdinalIgnoreCase))
                    return ("布尔", JsonValue.Create(false)!);
                return ("文本", JsonValue.Create(text)!);

            default:
                if (string.IsNullOrEmpty(trimmed))
                    return ("文本", JsonValue.Create("")!);
                if (string.Equals(trimmed, "true", StringComparison.OrdinalIgnoreCase))
                    return ("布尔", JsonValue.Create(true)!);
                if (string.Equals(trimmed, "false", StringComparison.OrdinalIgnoreCase))
                    return ("布尔", JsonValue.Create(false)!);
                if (long.TryParse(trimmed, NumberStyles.Integer, CultureInfo.InvariantCulture, out long autoInt))
                    return ("数字", JsonValue.Create(autoInt)!);
                if (double.TryParse(trimmed, NumberStyles.Float, CultureInfo.InvariantCulture, out double autoDbl) && double.IsFinite(autoDbl))
                    return ("数字", JsonValue.Create(autoDbl)!);
                if ((trimmed.StartsWith('{') && trimmed.EndsWith('}')) || (trimmed.StartsWith('[') && trimmed.EndsWith(']')))
                {
                    try
                    {
                        var parsed = JsonNode.Parse(trimmed);
                        if (parsed is JsonObject or JsonArray)
                            return ("JSON", parsed);
                    }
                    catch { }
                }
                return ("文本", JsonValue.Create(text)!);
        }
    }

    public static List<ExtraParamRow>? ParseExtraParamRows(string? json)
    {
        string trimmed = (json ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed))
            return new List<ExtraParamRow>();
        try
        {
            if (JsonNode.Parse(trimmed) is not JsonObject obj)
                return null;
            var rows = new List<ExtraParamRow>(obj.Count);
            foreach (var kv in obj)
                rows.Add(NodeToExtraParamRow(kv.Key, kv.Value));
            return rows;
        }
        catch
        {
            return null;
        }
    }

    private static ExtraParamRow NodeToExtraParamRow(string key, JsonNode? node)
    {
        if (node is null)
            return new ExtraParamRow { Key = key, Value = "", ValueType = ExtraParamValueType.String };

        if (node is JsonValue jv)
        {
            switch (jv.GetValueKind())
            {
                case JsonValueKind.String:
                {
                    string s = jv.GetValue<string>() ?? "";
                    var (autoLabel, _) = InferExtraParamValue(s, ExtraParamValueType.Auto);
                    return new ExtraParamRow
                    {
                        Key = key,
                        Value = s,
                        ValueType = autoLabel != "文本" ? ExtraParamValueType.String : ExtraParamValueType.Auto,
                    };
                }
                case JsonValueKind.Number:
                    return new ExtraParamRow { Key = key, Value = jv.ToJsonString(), ValueType = ExtraParamValueType.Auto };
                case JsonValueKind.True:
                    return new ExtraParamRow { Key = key, Value = "true", ValueType = ExtraParamValueType.Auto };
                case JsonValueKind.False:
                    return new ExtraParamRow { Key = key, Value = "false", ValueType = ExtraParamValueType.Auto };
                default:
                    return new ExtraParamRow { Key = key, Value = jv.ToJsonString(), ValueType = ExtraParamValueType.String };
            }
        }

        return new ExtraParamRow
        {
            Key = key,
            Value = node.ToJsonString(new JsonSerializerOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }),
            ValueType = ExtraParamValueType.Auto,
        };
    }

    public static string EncodeExtraParamRows(IEnumerable<ExtraParamRow> rows)
    {
        var obj = new JsonObject();
        foreach (var row in rows)
        {
            string key = (row.Key ?? "").Trim();
            if (string.IsNullOrEmpty(key)) continue;
            var (_, node) = InferExtraParamValue(row.Value ?? "", row.ValueType);
            obj[key] = node.DeepClone();
        }
        return obj.Count == 0 ? "" : obj.ToJsonString(PrettyJsonOpts);
    }

    public static List<HeaderRow> ParseHeaderRows(string? json) =>
        ParseCustomHeaders(json)
            .Select(kv => new HeaderRow { Key = kv.Key, Value = kv.Value })
            .ToList();

    public static string EncodeHeaderRows(IEnumerable<HeaderRow> rows)
    {
        var obj = new JsonObject();
        foreach (var row in rows)
        {
            string key = (row.Key ?? "").Trim();
            string val = (row.Value ?? "").Trim();
            if (string.IsNullOrEmpty(key) || string.IsNullOrEmpty(val)) continue;
            obj[key] = val;
        }
        return obj.Count == 0 ? "" : obj.ToJsonString(PrettyJsonOpts);
    }

    public static ParsedCurlImport? ParseCurlOrJson(string raw, CloudTtsProvider provider)
    {
        string trimmed = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return null;

        bool isLocal = IsLocalProvider(provider);
        bool supportsInst = isLocal || SupportsCloudInstructions(provider);
        var protectedKeys = GetProtectedExtraKeys(provider);

        var headers = new List<HeaderRow>();
        void UpsertHeader(string k, string v)
        {
            string ck = k.Trim();
            string cv = v.Trim();
            if (string.IsNullOrEmpty(ck) || string.IsNullOrEmpty(cv)) return;
            if (string.Equals(ck, "Content-Type", StringComparison.OrdinalIgnoreCase)
                || string.Equals(ck, "Authorization", StringComparison.OrdinalIgnoreCase))
                return;
            headers.RemoveAll(h => string.Equals(h.Key, ck, StringComparison.OrdinalIgnoreCase));
            headers.Add(new HeaderRow { Key = ck, Value = cv });
        }

        string? jsonCandidate = null;
        bool isCurl = trimmed.Equals("curl", StringComparison.OrdinalIgnoreCase)
            || (trimmed.StartsWith("curl", StringComparison.OrdinalIgnoreCase)
                && trimmed.Length > 4
                && char.IsWhiteSpace(trimmed[4]));

        if (isCurl)
        {
            var tokens = TokenizeShellArgs(trimmed);
            for (int i = 1; i < tokens.Count; i++)
            {
                string tok = tokens[i];
                if (tok is "-H" or "--header")
                {
                    if (i + 1 < tokens.Count)
                    {
                        string hdr = tokens[++i];
                        int colon = hdr.IndexOf(':');
                        if (colon > 0)
                            UpsertHeader(hdr[..colon], hdr[(colon + 1)..]);
                    }
                }
                else if (tok.StartsWith("--header=", StringComparison.Ordinal))
                {
                    string hdr = tok["--header=".Length..];
                    int colon = hdr.IndexOf(':');
                    if (colon > 0)
                        UpsertHeader(hdr[..colon], hdr[(colon + 1)..]);
                }
                else if (tok is "-d" or "--data" or "--data-raw" or "--data-binary" or "--data-ascii")
                {
                    if (i + 1 < tokens.Count)
                        jsonCandidate = tokens[++i];
                }
                else if (tok.StartsWith("--data=", StringComparison.Ordinal))
                    jsonCandidate = tok["--data=".Length..];
                else if (tok.StartsWith("--data-raw=", StringComparison.Ordinal))
                    jsonCandidate = tok["--data-raw=".Length..];
                else if (tok.StartsWith("--data-binary=", StringComparison.Ordinal))
                    jsonCandidate = tok["--data-binary=".Length..];
                else if (tok.StartsWith("--data-ascii=", StringComparison.Ordinal))
                    jsonCandidate = tok["--data-ascii=".Length..];
            }

            if (!isLocal) headers.Clear();
            if (string.IsNullOrWhiteSpace(jsonCandidate))
            {
                return headers.Count > 0
                    ? new ParsedCurlImport(null, null, null, headers, new List<ExtraParamRow>())
                    : null;
            }
        }
        else
        {
            jsonCandidate = trimmed;
        }

        JsonObject jsonObj;
        try
        {
            if (JsonNode.Parse(jsonCandidate.Trim()) is not JsonObject parsedObj)
                return null;
            jsonObj = parsedObj;
        }
        catch
        {
            return null;
        }

        string? modelOverride = null;
        string? instructions = null;
        string? responseFormat = null;
        var extraRows = new List<ExtraParamRow>();

        foreach (var kv in jsonObj)
        {
            string key = kv.Key;
            var node = kv.Value;

            if (protectedKeys.Contains(key))
                continue;

            if (string.Equals(key, "model", StringComparison.OrdinalIgnoreCase)
                || (provider == CloudTtsProvider.ElevenLabs && string.Equals(key, "model_id", StringComparison.OrdinalIgnoreCase)))
            {
                if (node is JsonValue mv && mv.GetValueKind() == JsonValueKind.String)
                {
                    string m = (mv.GetValue<string>() ?? "").Trim();
                    if (!string.IsNullOrEmpty(m)) modelOverride = m;
                    continue;
                }
            }

            if (supportsInst && string.Equals(key, "instructions", StringComparison.OrdinalIgnoreCase))
            {
                if (node is JsonValue iv && iv.GetValueKind() == JsonValueKind.String)
                {
                    string inst = (iv.GetValue<string>() ?? "").Trim();
                    if (!string.IsNullOrEmpty(inst)) instructions = inst;
                    continue;
                }
            }

            if (isLocal && string.Equals(key, "response_format", StringComparison.OrdinalIgnoreCase))
            {
                if (node is JsonValue fv && fv.GetValueKind() == JsonValueKind.String)
                {
                    string rf = (fv.GetValue<string>() ?? "").Trim().ToLowerInvariant();
                    if (rf is "mp3" or "wav" or "opus" or "aac")
                    {
                        responseFormat = rf;
                        continue;
                    }
                }
            }

            if (isLocal && string.Equals(key, "headers", StringComparison.OrdinalIgnoreCase) && node is JsonObject hObj)
            {
                foreach (var hkv in hObj)
                {
                    string hv = hkv.Value is JsonValue hvVal && hvVal.GetValueKind() == JsonValueKind.String
                        ? (hvVal.GetValue<string>() ?? "")
                        : (hkv.Value?.ToJsonString() ?? "");
                    UpsertHeader(hkv.Key, hv);
                }
                continue;
            }

            extraRows.Add(NodeToExtraParamRow(key, node));
        }

        if (!isLocal) headers.Clear();
        return new ParsedCurlImport(modelOverride, instructions, responseFormat, headers, extraRows);
    }

    private static List<string> TokenizeShellArgs(string input)
    {
        string normalized = input
            .Replace("\\\r\n", " ", StringComparison.Ordinal)
            .Replace("\\\n", " ", StringComparison.Ordinal)
            .Replace("^\r\n", " ", StringComparison.Ordinal)
            .Replace("^\n", " ", StringComparison.Ordinal);

        var tokens = new List<string>();
        var current = new StringBuilder();
        bool inSingle = false;
        bool inDouble = false;
        bool hasToken = false;

        for (int i = 0; i < normalized.Length; i++)
        {
            char c = normalized[i];
            if (inSingle)
            {
                if (c == '\'') inSingle = false;
                else current.Append(c);
                continue;
            }
            if (inDouble)
            {
                if (c == '\\' && i + 1 < normalized.Length)
                {
                    char next = normalized[++i];
                    current.Append(next switch
                    {
                        'n' => '\n',
                        'r' => '\r',
                        't' => '\t',
                        _ => next,
                    });
                }
                else if (c == '"')
                {
                    inDouble = false;
                }
                else
                {
                    current.Append(c);
                }
                continue;
            }

            if (char.IsWhiteSpace(c))
            {
                if (hasToken)
                {
                    tokens.Add(current.ToString());
                    current.Clear();
                    hasToken = false;
                }
                continue;
            }

            if (c == '$' && i + 1 < normalized.Length && normalized[i + 1] == '\'')
            {
                i += 2;
                hasToken = true;
                while (i < normalized.Length && normalized[i] != '\'')
                {
                    if (normalized[i] == '\\' && i + 1 < normalized.Length)
                    {
                        char next = normalized[++i];
                        current.Append(next switch
                        {
                            'n' => '\n',
                            'r' => '\r',
                            't' => '\t',
                            _ => next,
                        });
                    }
                    else
                    {
                        current.Append(normalized[i]);
                    }
                    i++;
                }
                continue;
            }

            if (c == '\'') { inSingle = true; hasToken = true; continue; }
            if (c == '"') { inDouble = true; hasToken = true; continue; }
            if (c == '\\' && i + 1 < normalized.Length)
            {
                current.Append(normalized[++i]);
                hasToken = true;
                continue;
            }

            current.Append(c);
            hasToken = true;
        }

        if (hasToken)
            tokens.Add(current.ToString());

        return tokens;
    }

    internal static string MergeInstructions(string? defaultInst, string? actInst)
    {
        string d = (defaultInst ?? "").Trim();
        string a = (actInst ?? "").Trim();
        if (string.IsNullOrEmpty(d)) return a;
        if (string.IsNullOrEmpty(a)) return d;
        if (string.Equals(d, a, StringComparison.OrdinalIgnoreCase)) return a;
        return $"{d}; {a}";
    }

    internal static void ApplyCloudExtraJson(JsonObject body, string? extraBodyJson, params string[] protectedKeys)
    {
        string raw = (extraBodyJson ?? "").Trim();
        if (string.IsNullOrEmpty(raw)) return;
        try
        {
            if (JsonNode.Parse(raw) is not JsonObject extraObj) return;
            var blocked = protectedKeys.Length > 0
                ? new HashSet<string>(protectedKeys, StringComparer.OrdinalIgnoreCase)
                : null;
            foreach (var kv in extraObj)
            {
                if (blocked is not null && blocked.Contains(kv.Key)) continue;
                body[kv.Key] = kv.Value?.DeepClone();
            }
        }
        catch { }
    }

    internal static JsonObject BuildOpenAiRequestBody(string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : "gpt-4o-mini-tts";
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["voice"] = voiceId,
            ["input"] = plain,
            ["response_format"] = "wav",
        };
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
            body["instructions"] = effInst;
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "input", "voice");
        return body;
    }

    internal static JsonObject BuildMossRequestBody(string savedModel, string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride)
            ? adv.ModelOverride.Trim()
            : (!string.IsNullOrWhiteSpace(savedModel) ? savedModel.Trim() : "moss-tts-2.0-pro");
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["voice"] = voiceId,
            ["input"] = plain,
            ["response_format"] = "mp3",
        };
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
            body["instructions"] = effInst;
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "input", "voice");
        return body;
    }

    internal static JsonObject BuildSiliconFlowRequestBody(string voiceId, string plain, CustomTtsAdvancedParams adv)
    {
        var (splitModel, actualVoice) = SplitSiliconFlowVoice(voiceId);
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : splitModel;
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["voice"] = actualVoice,
            ["input"] = plain,
            ["response_format"] = "wav",
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "input", "voice");
        return body;
    }

    internal static JsonObject BuildDashScopeRequestBody(string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : "qwen3-tts-flash";
        var inputObj = new JsonObject
        {
            ["text"] = plain,
            ["voice"] = voiceId,
        };
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
            inputObj["instructions"] = effInst;
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["input"] = inputObj,
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "input");
        return body;
    }

    internal static JsonObject BuildMiniMaxRequestBody(string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : "speech-2.8-hd";
        var voiceSetting = new JsonObject
        {
            ["voice_id"] = voiceId,
            ["speed"] = 1.0,
            ["vol"] = 1.0,
            ["pitch"] = 0,
        };
        if (MiniMaxEmotion(act) is { Length: > 0 } emo)
            voiceSetting["emotion"] = emo;

        var audioSetting = new JsonObject
        {
            ["sample_rate"] = 24000,
            ["bitrate"] = 64000,
            ["format"] = "wav",
            ["channel"] = 1,
        };
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["text"] = plain,
            ["stream"] = false,
            ["voice_setting"] = voiceSetting,
            ["audio_setting"] = audioSetting,
            ["output_format"] = "hex",
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "text", "stream", "output_format");
        return body;
    }

    internal static JsonObject BuildElevenLabsRequestBody(string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        bool hasTags = !(string.IsNullOrEmpty(act.Head) && string.IsNullOrEmpty(act.Tail));
        string defaultModel = hasTags ? "eleven_v3" : "eleven_flash_v2_5";
        string modelId = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : defaultModel;
        string inputText = hasTags ? $"{act.Head}{plain}{act.Tail}" : plain;
        var body = new JsonObject
        {
            ["text"] = inputText,
            ["model_id"] = modelId,
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "text");
        return body;
    }

    internal static (string ModelName, JsonObject Body) BuildGeminiRequestBody(string savedModel, string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride)
            ? adv.ModelOverride.Trim()
            : (!string.IsNullOrWhiteSpace(savedModel) ? savedModel.Trim() : "gemini-3.8-flash-tts");
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        string promptText = !string.IsNullOrWhiteSpace(effInst)
            ? $"Read aloud verbatim with this performance direction ({effInst}):\n{plain}"
            : plain;
        var body = new JsonObject
        {
            ["contents"] = new JsonArray(
                new JsonObject
                {
                    ["parts"] = new JsonArray(
                        new JsonObject { ["text"] = promptText }),
                }),
            ["generationConfig"] = new JsonObject
            {
                ["responseModalities"] = new JsonArray(JsonValue.Create("AUDIO")),
                ["speechConfig"] = new JsonObject
                {
                    ["voiceConfig"] = new JsonObject
                    {
                        ["prebuiltVoiceConfig"] = new JsonObject
                        {
                            ["voiceName"] = voiceId,
                        },
                    },
                },
            },
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "contents");
        return (modelName, body);
    }

    internal static JsonObject BuildXiaomiRequestBody(string voiceId, string plain, CloudVoiceActing act, CustomTtsAdvancedParams adv)
    {
        string modelName = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : "mimo-v2.5-tts";
        var msgs = new JsonArray();
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
        {
            string prompt = !string.IsNullOrWhiteSpace(act.PrevContext)
                ? $"{effInst}（上文：{act.PrevContext}）"
                : effInst;
            msgs.Add(new JsonObject { ["role"] = "user", ["content"] = prompt });
        }
        msgs.Add(new JsonObject { ["role"] = "assistant", ["content"] = plain });
        var body = new JsonObject
        {
            ["model"] = modelName,
            ["messages"] = msgs,
            ["audio"] = new JsonObject
            {
                ["format"] = "wav",
                ["voice"] = voiceId,
            },
        };
        ApplyCloudExtraJson(body, adv.ExtraBodyJson, "messages", "audio");
        return body;
    }

    internal static (string ResourceId, JsonObject Body) BuildVolcengineV3RequestBody(
        string savedModel,
        string voiceId,
        string plain,
        CloudVoiceActing act,
        CustomTtsAdvancedParams adv)
    {
        string resourceOverride = !string.IsNullOrWhiteSpace(adv.ModelOverride) ? adv.ModelOverride.Trim() : savedModel;
        string resourceId = string.IsNullOrWhiteSpace(resourceOverride) ? "seed-tts-2.0" : resourceOverride.Trim();
        var audioParams = new JsonObject
        {
            ["format"] = "mp3",
            ["sample_rate"] = 24000,
        };
        if (!string.IsNullOrEmpty(act.Emotion))
            audioParams["emotion"] = act.Emotion;

        var additions = new Dictionary<string, object> { ["disable_markdown_filter"] = true };
        if (!string.IsNullOrWhiteSpace(act.PrevContext))
            additions["context_texts"] = new[] { act.PrevContext };
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
            additions["instruction"] = effInst;

        var reqParams = new JsonObject
        {
            ["text"] = plain,
            ["speaker"] = voiceId,
            ["audio_params"] = audioParams,
            ["additions"] = JsonSerializer.Serialize(additions),
        };
        ApplyCloudExtraJson(reqParams, adv.ExtraBodyJson, "text", "app", "user");

        var body = new JsonObject
        {
            ["user"] = new JsonObject { ["uid"] = "yuyue" },
            ["req_params"] = reqParams,
        };
        return (resourceId, body);
    }

    internal static JsonObject BuildVolcengineV1RequestBody(
        string appId,
        string token,
        string voiceId,
        string plain,
        CloudVoiceActing act,
        CustomTtsAdvancedParams adv)
    {
        var audioObj = new JsonObject
        {
            ["voice_type"] = voiceId,
            ["encoding"] = "mp3",
            ["speed_ratio"] = 1.0,
        };
        if (!string.IsNullOrEmpty(act.Emotion))
        {
            audioObj["emotion"] = act.Emotion;
            audioObj["enable_emotion"] = true;
        }
        var reqObj = new JsonObject
        {
            ["reqid"] = Guid.NewGuid().ToString(),
            ["text"] = plain,
            ["operation"] = "query",
        };
        string effInst = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effInst))
        {
            var additions = new Dictionary<string, object> { ["instruction"] = effInst };
            if (!string.IsNullOrWhiteSpace(act.PrevContext))
                additions["context_texts"] = new[] { act.PrevContext };
            reqObj["extra_param"] = JsonSerializer.Serialize(additions);
        }
        ApplyCloudExtraJson(reqObj, adv.ExtraBodyJson, "text", "app", "user");

        return new JsonObject
        {
            ["app"] = new JsonObject
            {
                ["appid"] = appId,
                ["token"] = token,
                ["cluster"] = "volcano_tts",
            },
            ["user"] = new JsonObject { ["uid"] = "yuyue" },
            ["audio"] = audioObj,
            ["request"] = reqObj,
        };
    }

    internal static string BuildLocalCustomBodyJson(
        string model,
        string voiceId,
        string plain,
        string language,
        CloudVoiceActing act,
        CustomTtsAdvancedParams adv)
    {
        string fmt = NormalizeResponseFormat(adv.ResponseFormat);
        var root = new JsonObject
        {
            ["model"] = model,
            ["voice"] = voiceId,
            ["input"] = plain,
            ["response_format"] = fmt == "auto" ? "wav" : fmt,
        };

        string langMode = NormalizeLanguageParamMode(adv.LanguageParamMode);
        if (langMode == "auto")
        {
            string resolvedLang = DevicePrefs.VoiceLanguage(language);
            if (!string.IsNullOrWhiteSpace(resolvedLang))
                root["language"] = resolvedLang;
        }
        else if (langMode == "custom" && !string.IsNullOrWhiteSpace(adv.CustomLanguageTag))
        {
            root["language"] = adv.CustomLanguageTag.Trim();
        }

        string effectiveInstructions = MergeInstructions(adv.DefaultInstructions, act.Instruction);
        if (!string.IsNullOrWhiteSpace(effectiveInstructions))
            root["instructions"] = effectiveInstructions;

        ApplyCloudExtraJson(root, adv.ExtraBodyJson, "input", "voice");
        return root.ToJsonString();
    }

    internal static Dictionary<string, string> ParseCustomHeaders(string? raw)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        string trimmed = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return headers;
        try
        {
            using var doc = JsonDocument.Parse(trimmed);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return headers;
            foreach (var prop in doc.RootElement.EnumerateObject())
            {
                string key = prop.Name.Trim();
                if (string.IsNullOrEmpty(key)) continue;
                string val = prop.Value.ValueKind switch
                {
                    JsonValueKind.String => prop.Value.GetString() ?? "",
                    JsonValueKind.Null or JsonValueKind.Undefined => "",
                    _ => prop.Value.GetRawText(),
                };
                if (!string.IsNullOrEmpty(val))
                    headers[key] = val;
            }
        }
        catch { }
        return headers;
    }

    internal static string ComputeCustomParamsSignature(CustomTtsAdvancedParams adv, string url, string model, string language)
    {
        string langMode = NormalizeLanguageParamMode(adv.LanguageParamMode);
        string effectiveLang = langMode == "auto"
            ? DevicePrefs.VoiceLanguage(language)
            : (langMode == "custom" ? (adv.CustomLanguageTag ?? "").Trim() : "");
        string canonical = string.Join("\u001F",
            (url ?? "").Trim(),
            (model ?? "").Trim(),
            (adv.ModelOverride ?? "").Trim(),
            NormalizeResponseFormat(adv.ResponseFormat),
            langMode,
            effectiveLang,
            (adv.DefaultInstructions ?? "").Trim(),
            (adv.ExtraBodyJson ?? "").Trim(),
            (adv.CustomHeadersJson ?? "").Trim());
        byte[] digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        return Convert.ToHexString(digest, 0, 8).ToLowerInvariant();
    }

    internal static string ComputeTier2CacheTag(CloudTtsProvider provider, CustomTtsAdvancedParams adv, string language = "") =>
        SupportsCloudCustomAndAdvanced(provider) && !adv.IsDefault
            ? ComputeCustomParamsSignature(adv, "", "", language)
            : "";

    public IReadOnlyList<CustomFishVoice> GetCustomFishVoices(CloudTtsProvider provider)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows) || rows.Count == 0)
            return Array.Empty<CustomFishVoice>();
        return rows
            .Where(r => r.Length >= 2 && !string.IsNullOrEmpty(r[0]))
            .Select(r => new CustomFishVoice(r[0], string.IsNullOrWhiteSpace(r[1]) ? r[0] : r[1]))
            .ToArray();
    }

    public void SaveCustomFishVoice(CloudTtsProvider provider, string id, string? name)
    {
        string cleanId = (id ?? "").Trim();
        if (string.IsNullOrEmpty(cleanId) || string.Equals(cleanId, "default", StringComparison.Ordinal)) return;
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        string trimmedName = (name ?? "").Trim();
        string shortId = cleanId.Length > 12 ? cleanId[..12] : cleanId;
        string displayName = string.IsNullOrEmpty(trimmedName) ? $"自定义音色 · {shortId}" : trimmedName;
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows))
        {
            rows = new List<string[]>();
            _library.Prefs.CustomCloudVoices[pKey] = rows;
        }
        rows.RemoveAll(r => r.Length > 0 && string.Equals(r[0], cleanId, StringComparison.Ordinal));
        rows.Insert(0, [cleanId, displayName, "", "", ""]);
        _library.SavePrefs();
    }

    public void RemoveCustomFishVoice(CloudTtsProvider provider, string id)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (!_library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var rows)) return;
        rows.RemoveAll(r => r.Length > 0 && string.Equals(r[0], id, StringComparison.Ordinal));
        if (rows.Count == 0)
            _library.Prefs.CustomCloudVoices.Remove(pKey);
        _library.SavePrefs();
    }

    public FishCatalogPaginationMeta GetFishCatalogMeta(CloudTtsProvider provider)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (_library.Prefs.FishCatalogMeta.TryGetValue(pKey, out var meta) && meta is not null)
        {
            return new FishCatalogPaginationMeta
            {
                PageNumber = meta.PageNumber,
                HasMore = meta.HasMore,
                Total = Math.Max(0, meta.Total),
                SortBy = string.IsNullOrWhiteSpace(meta.SortBy) ? "score" : meta.SortBy,
            };
        }
        int cachedCount = _library.Prefs.CachedCloudVoices.TryGetValue(pKey, out var cached) ? cached.Count : 0;
        if (IsFishProvider(provider) && cachedCount >= 25)
        {
            return new FishCatalogPaginationMeta { PageNumber = 0, HasMore = true, Total = 0, SortBy = "score" };
        }
        return new FishCatalogPaginationMeta { PageNumber = 1, HasMore = false, Total = 0, SortBy = "score" };
    }

    public async Task<(bool Ok, CustomFishVoice? Voice, string Error)> AddCustomFishVoiceAsync(
        CloudTtsProvider provider,
        string rawInput,
        string? customName = null,
        CancellationToken ct = default)
    {
        string extracted = ExtractFishReferenceId(rawInput);
        if (string.IsNullOrEmpty(extracted))
            return (false, null, "请输入有效的音色 ID 或 Fish Audio 音色链接");

        string cleanCustomName = (customName ?? "").Trim();
        string origin = FishOriginForProvider(provider);
        string pName = ProviderDisplayName(provider, _library.Prefs);
        bool isOfficialFish = provider == CloudTtsProvider.Fish ||
            (Uri.TryCreate(origin, UriKind.Absolute, out var uri) &&
             string.Equals(uri.Host, "api.fish.audio", StringComparison.OrdinalIgnoreCase));

        string resolvedId = extracted;
        string resolvedName = cleanCustomName;
        string apiKey = GetApiKey(provider);

        if (!string.IsNullOrEmpty(origin))
        {
            try
            {
                string detailUrl = $"{origin}/model/{Uri.EscapeDataString(extracted)}";
                using var req = new HttpRequestMessage(HttpMethod.Get, detailUrl);
                if (!string.IsNullOrWhiteSpace(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                using var resp = await Http.SendAsync(req, ct);
                int code = (int)resp.StatusCode;
                if (code is 401 or 403)
                    return (false, null, await FormatHttpErrorAsync(pName, resp));
                if (resp.IsSuccessStatusCode)
                {
                    string body = await resp.Content.ReadAsStringAsync(ct);
                    var parsed = ParseFishSingleVoiceItem(body, extracted);
                    if (parsed is not null)
                    {
                        if (parsed.RejectedNonTts)
                            return (false, null, $"该 ID 不是有效的 {pName} 朗读音色");
                        resolvedId = parsed.Id;
                        if (string.IsNullOrEmpty(resolvedName) && !string.IsNullOrEmpty(parsed.Title))
                            resolvedName = parsed.Title;
                    }
                }
                else if (code == 404 && isOfficialFish && string.IsNullOrEmpty(cleanCustomName))
                {
                    return (false, null, $"未在 {pName} 音色库找到该音色 ID，请核对 ID；若为私有音色可填写名称后直接添加");
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                if (isOfficialFish && string.IsNullOrEmpty(cleanCustomName))
                    return (false, null, UserErrorFormatter.Format(ex, "查询音色信息失败，请检查网络后重试"));
            }
        }

        string shortId = resolvedId.Length > 12 ? resolvedId[..12] : resolvedId;
        if (string.IsNullOrEmpty(resolvedName))
            resolvedName = $"自定义音色 · {shortId}";
        SaveCustomFishVoice(provider, resolvedId, resolvedName);
        return (true, new CustomFishVoice(resolvedId, resolvedName), "");
    }

    public async Task<(bool Ok, int Added, int TotalLoaded, FishCatalogPaginationMeta Meta, string Error)> LoadMoreFishVoicesAsync(
        CloudTtsProvider provider,
        CancellationToken ct = default)
    {
        var prev = GetFishCatalogMeta(provider);
        if (!IsFishProvider(provider))
            return (false, 0, 0, prev, "当前服务不支持 Fish 音色分页");

        string apiKey = GetApiKey(provider);
        if (provider == CloudTtsProvider.Fish && string.IsNullOrWhiteSpace(apiKey))
            return (false, 0, 0, prev, "请先填写 Fish Audio API 密钥");

        string origin = FishOriginForProvider(provider);
        string pName = ProviderDisplayName(provider, _library.Prefs);
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        int nextPage = prev.PageNumber + 1;

        try
        {
            string url = BuildFishModelQueryUrl(origin, nextPage, FishCommunityPageSize, prev.SortBy);
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            if (!string.IsNullOrWhiteSpace(apiKey))
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
            using var resp = await Http.SendAsync(req, ct);
            if (!resp.IsSuccessStatusCode)
                return (false, 0, 0, prev, await FormatHttpErrorAsync(pName, resp));

            string body = await resp.Content.ReadAsStringAsync(ct);
            var page = ParseFishVoicePage(body, owned: false, nextPage, FishCommunityPageSize);
            if (!_library.Prefs.CachedCloudVoices.TryGetValue(pKey, out var existing))
            {
                existing = new List<string[]>();
                _library.Prefs.CachedCloudVoices[pKey] = existing;
            }
            var seen = new HashSet<string>(existing.Where(r => r.Length > 0).Select(r => r[0]), StringComparer.Ordinal);
            int added = 0;
            foreach (var row in page.Items)
            {
                if (row.Length >= 2 && !string.IsNullOrEmpty(row[0]) && seen.Add(row[0]))
                {
                    existing.Add(row);
                    added++;
                }
            }

            var newMeta = new FishCatalogPaginationMeta
            {
                PageNumber = nextPage,
                HasMore = page.HasMore,
                Total = page.Total > 0 ? page.Total : prev.Total,
                SortBy = prev.SortBy,
            };
            _library.Prefs.FishCatalogMeta[pKey] = newMeta;
            _library.SavePrefs();
            int totalLoaded = GetVoices(provider).Count;
            return (true, added, totalLoaded, newMeta, "");
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            return (false, 0, 0, prev, UserErrorFormatter.Format(ex, "加载音色列表失败，请稍后重试"));
        }
    }

    public async Task<(bool Ok, List<CloudVoiceEntry> Voices, int Total, int PageNumber, bool HasMore, string Error)> SearchFishVoicesAsync(
        CloudTtsProvider provider,
        string query,
        int pageNumber = 1,
        CancellationToken ct = default)
    {
        string trimmed = (query ?? "").Trim();
        if (!IsFishProvider(provider) || string.IsNullOrEmpty(trimmed))
            return (true, new List<CloudVoiceEntry>(), 0, 1, false, "");

        string apiKey = GetApiKey(provider);
        if (provider == CloudTtsProvider.Fish && string.IsNullOrWhiteSpace(apiKey))
            return (false, new List<CloudVoiceEntry>(), 0, 1, false, "请先填写 Fish Audio API 密钥");

        string origin = FishOriginForProvider(provider);
        string pName = ProviderDisplayName(provider, _library.Prefs);
        int targetPage = Math.Max(1, pageNumber);

        try
        {
            string url = BuildFishModelQueryUrl(origin, targetPage, FishCommunityPageSize, "score", title: trimmed);
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            if (!string.IsNullOrWhiteSpace(apiKey))
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
            using var resp = await Http.SendAsync(req, ct);
            if (!resp.IsSuccessStatusCode)
                return (false, new List<CloudVoiceEntry>(), 0, targetPage, false, await FormatHttpErrorAsync(pName, resp));

            string body = await resp.Content.ReadAsStringAsync(ct);
            var page = ParseFishVoicePage(body, owned: false, targetPage, FishCommunityPageSize);
            var list = page.Items
                .Where(r => r.Length >= 2)
                .Select(r => new CloudVoiceEntry(provider, r[0], r[1], null, null, null))
                .ToList();
            return (true, list, page.Total, targetPage, page.HasMore, "");
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            return (false, new List<CloudVoiceEntry>(), 0, targetPage, false, UserErrorFormatter.Format(ex, "搜索音色失败，请稍后重试"));
        }
    }

    private IReadOnlyList<CloudVoiceEntry> FishVoicesForProvider(CloudTtsProvider provider, string pKey)
    {
        List<string[]> custom = _library.Prefs.CustomCloudVoices.TryGetValue(pKey, out var cRows) ? cRows : [];
        List<string[]> catalog = _library.Prefs.CachedCloudVoices.TryGetValue(pKey, out var vRows) ? vRows : [];
        if (IsLocalProvider(provider) && catalog.Count == 0)
        {
            var probed = LocalVoiceProbe.Shared.DiscoveredVoices(provider);
            if (probed.Count > 0)
                catalog = probed.Select(v => new[] { v.Id, v.Name, "", v.Gender, "" }).ToList();
        }
        var merged = MergeFishVoiceRows(custom, catalog, includeDefault: true);
        return merged
            .Where(r => r.Length >= 2)
            .Select(r => new CloudVoiceEntry(
                provider,
                r[0],
                r[1],
                r.Length > 2 && !string.IsNullOrEmpty(r[2]) ? r[2] : null,
                r.Length > 3 && !string.IsNullOrEmpty(r[3]) ? r[3] : null,
                r.Length > 4 && !string.IsNullOrEmpty(r[4]) ? r[4] : null))
            .ToArray();
    }

    public static string DefaultLocalModel(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Fish => DefaultFishModel,
        CloudTtsProvider.Moss => "moss-tts-2.0-pro",
        CloudTtsProvider.Gemini => "gemini-3.8-flash-tts",
        CloudTtsProvider.VoiceStudio => "omnivoice",
        CloudTtsProvider.Voicebox => "tts-1",
        CloudTtsProvider.MlxAudio => "mlx-community/Kokoro-82M-bf16",
        CloudTtsProvider.Speaches => "speaches-ai/Kokoro-82M-v1.0-ONNX",
        CloudTtsProvider.Local => "kokoro",
        _ => "",
    };

    public static string? CompanionSharedProviderId(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.SiliconFlow => "siliconflow",
        CloudTtsProvider.DashScope => "dashscope",
        CloudTtsProvider.MiniMax => "minimax",
        CloudTtsProvider.Gemini => "gemini",
        CloudTtsProvider.OpenAi => "openai",
        _ => null,
    };

    public static readonly (string Id, string Name, string Locale, string Gender, string Age)[] EdgeBuiltinVoices =
    [
        ("zh-CN-XiaoxiaoNeural", "晓晓 · 温暖自然女声", "zh-CN", "female", "young"),
        ("zh-CN-YunxiNeural", "云希 · 阳光清朗男声", "zh-CN", "male", "young"),
        ("zh-CN-YunjianNeural", "云健 · 沉稳播讲男声", "zh-CN", "male", "middle_aged"),
        ("zh-CN-XiaoyiNeural", "晓伊 · 灵动活泼女声", "zh-CN", "female", "young"),
        ("zh-CN-YunyangNeural", "云扬 · 新闻播报男声", "zh-CN", "male", "middle_aged"),
        ("zh-CN-YunxiaNeural", "云夏 · 少年清亮男声", "zh-CN", "male", "young"),
        ("zh-CN-liaoning-XiaobeiNeural", "晓北 · 东北风趣女声", "zh-CN", "female", "young"),
        ("zh-CN-shaanxi-XiaoniNeural", "晓妮 · 陕西温婉女声", "zh-CN", "female", "young"),
        ("zh-TW-HsiaoChenNeural", "曉臻 · 台湾温润女声", "zh-TW", "female", "young"),
        ("zh-TW-YunJheNeural", "雲哲 · 台湾沉稳男声", "zh-TW", "male", "middle_aged"),
        ("zh-HK-HiuMaanNeural", "曉曼 · 粤语自然女声", "zh-HK", "female", "young"),
        ("zh-HK-WanLungNeural", "雲龍 · 粤语沉稳男声", "zh-HK", "male", "middle_aged"),
        ("en-US-AvaMultilingualNeural", "Ava · Natural Multilingual", "en-US", "female", "young"),
        ("en-US-AndrewMultilingualNeural", "Andrew · Warm Multilingual", "en-US", "male", "middle_aged"),
        ("en-US-EmmaMultilingualNeural", "Emma · Clear Multilingual", "en-US", "female", "young"),
        ("en-US-BrianMultilingualNeural", "Brian · Calm Multilingual", "en-US", "male", "middle_aged"),
        ("en-US-AriaNeural", "Aria · Expressive American", "en-US", "female", "young"),
        ("en-US-GuyNeural", "Guy · Deep American", "en-US", "male", "middle_aged"),
        ("en-GB-SoniaNeural", "Sonia · British Female", "en-GB", "female", "young"),
        ("en-GB-RyanNeural", "Ryan · British Male", "en-GB", "male", "middle_aged"),
        ("ja-JP-NanamiNeural", "七海 · 自然日本語女声", "ja-JP", "female", "young"),
        ("ja-JP-KeitaNeural", "圭太 · 自然日本語男声", "ja-JP", "male", "young"),
        ("fr-FR-DeniseNeural", "Denise · Français", "fr-FR", "female", "young"),
        ("fr-FR-HenriNeural", "Henri · Français", "fr-FR", "male", "young"),
        ("fr-CA-SylvieNeural", "Sylvie · Français (Canada)", "fr-CA", "female", "young"),
        ("fr-CA-JeanNeural", "Jean · Français (Canada)", "fr-CA", "male", "middle_aged"),
        ("de-DE-KatjaNeural", "Katja · Deutsch", "de-DE", "female", "young"),
        ("de-DE-ConradNeural", "Conrad · Deutsch", "de-DE", "male", "middle_aged"),
        ("es-ES-ElviraNeural", "Elvira · Español", "es-ES", "female", "young"),
        ("es-ES-AlvaroNeural", "Alvaro · Español", "es-ES", "male", "middle_aged"),
        ("ko-KR-SunHiNeural", "선희 · 한국어", "ko-KR", "female", "young"),
        ("ko-KR-InJoonNeural", "인준 · 한국어", "ko-KR", "male", "young"),
        ("it-IT-ElsaNeural", "Elsa · Italiano", "it-IT", "female", "young"),
        ("it-IT-DiegoNeural", "Diego · Italiano", "it-IT", "male", "middle_aged"),
        ("pt-BR-FranciscaNeural", "Francisca · Português", "pt-BR", "female", "young"),
        ("pt-BR-AntonioNeural", "Antônio · Português", "pt-BR", "male", "middle_aged"),
        ("ru-RU-SvetlanaNeural", "Светлана · Русский", "ru-RU", "female", "young"),
        ("ru-RU-DmitryNeural", "Дмитрий · Русский", "ru-RU", "male", "middle_aged"),
    ];

    public static readonly (string Id, string Name, string Locale, string Gender)[] FreeBuiltinVoices =
    [
        ("zh_baidu", "知声 · 清晰播报", "zh-CN", "female"),
        ("en_us", "Emma · American", "en-US", "female"),
        ("en_uk", "Clara · British", "en-GB", "female"),
    ];

    public static string NormalizeFreeVoiceId(string? voiceId, string? language = null)
    {
        string v = (voiceId ?? "").Trim();
        if (string.Equals(v, "zh_baidu", StringComparison.OrdinalIgnoreCase)) return "zh_baidu";
        if (string.Equals(v, "en_uk", StringComparison.OrdinalIgnoreCase)) return "en_uk";
        if (string.Equals(v, "en_us", StringComparison.OrdinalIgnoreCase)) return "en_us";
        string lang = (language ?? "").Trim();
        if (lang.StartsWith("en-GB", StringComparison.OrdinalIgnoreCase)) return "en_uk";
        if (lang.StartsWith("en", StringComparison.OrdinalIgnoreCase)) return "en_us";
        return "zh_baidu";
    }

    public static readonly (string Id, string Name, string Locale, string Gender)[] VolcengineBuiltinVoices =
    [
        ("BV700_V2_streaming", "灿灿 2.0 · 自然温暖女声", "zh-CN", "female"),
        ("BV705_streaming", "炀炀 · 阳光自然男声", "zh-CN", "male"),
        ("BV406_V2_streaming", "梓梓 2.0 · 灵动清亮女声", "zh-CN", "female"),
        ("BV001_V2_streaming", "通用女声 2.0 · 沉稳旁白", "zh-CN", "female"),
        ("BV002_V2_streaming", "通用男声 2.0 · 醇厚旁白", "zh-CN", "male"),
        ("BV102_streaming", "儒雅青年 · 温和男声", "zh-CN", "male"),
    ];

    public static string NormalizeVolcengineVoiceId(string? voiceId)
    {
        string v = (voiceId ?? "").Trim();
        return v switch
        {
            "" or "zh_female_cancan_mars_bigtts" => "BV700_V2_streaming",
            "zh_female_shuangkuaisisi_moon_bigtts" => "BV406_V2_streaming",
            "zh_male_wennuanahu_moon_bigtts" => "BV002_V2_streaming",
            "zh_male_shaonianzixin_moon_bigtts" => "BV705_streaming",
            "zh_female_wanwanxiaohe_moon_bigtts" or "en_female_anna_mars_bigtts" => "BV001_V2_streaming",
            _ when v.EndsWith("_bigtts", StringComparison.OrdinalIgnoreCase) => "BV700_V2_streaming",
            _ => v,
        };
    }

    public static readonly (string Id, string Name, string Locale, string Gender)[] FishBuiltinVoices =
    [
        ("default", "Fish Audio · 默认自然旁白", "", "female"),
        ("54a5170264694bfc8e9ad98df7bd89c3", "温柔电台女声", "zh-CN", "female"),
    ];

    public static readonly (string Id, string Gender)[] OpenAiBuiltinVoices =
    [
        ("alloy", "female"), ("ash", "male"), ("ballad", "male"), ("coral", "female"), ("echo", "male"),
        ("fable", "male"), ("nova", "female"), ("onyx", "male"), ("sage", "female"), ("shimmer", "female"),
    ];

    public static readonly (string Id, string Name, string Lang, string Gender, string Age)[] XiaomiVoices =
    [
        ("冰糖", "冰糖 · 清甜活泼", "zh-CN", "female", "young"),
        ("茉莉", "茉莉 · 温柔细腻", "zh-CN", "female", "young"),
        ("苏打", "苏打 · 清爽阳光", "zh-CN", "male", "young"),
        ("白桦", "白桦 · 沉稳厚重", "zh-CN", "male", "middle_aged"),
        ("Mia", "Mia · 自然女声", "en-US", "female", "young"),
        ("Chloe", "Chloe · 知性女声", "en-US", "female", "middle_aged"),
        ("Milo", "Milo · 明亮男声", "en-US", "male", "young"),
        ("Dean", "Dean · 浑厚男声", "en-US", "male", "middle_aged"),
    ];

    public static readonly (string Id, string Name, string Lang, string Gender, string Age)[] MossVoices =
    [
        ("moss-narrator-f", "墨韵 · 温润旁白女声", "zh-CN", "female", "young"),
        ("moss-narrator-m", "青松 · 沉稳旁白男声", "zh-CN", "male", "middle_aged"),
        ("moss-youth-f", "清荷 · 灵动少女声", "zh-CN", "female", "young"),
        ("moss-youth-m", "朗星 · 清朗少年声", "zh-CN", "male", "young"),
        ("moss-elder-m", "沧澜 · 厚重长者男声", "zh-CN", "male", "old"),
        ("moss-en-f", "Clara · Natural Female", "en-US", "female", "young"),
        ("moss-en-m", "Arthur · Warm Male", "en-US", "male", "middle_aged"),
    ];

    public static readonly (string Id, string Name, string Gender, string Age)[] GeminiVoices =
    [
        ("Kore", "Kore · 沉稳知性女声", "female", "middle_aged"),
        ("Aoede", "Aoede · 轻快自然女声", "female", "young"),
        ("Leda", "Leda · 清甜少女声", "female", "young"),
        ("Zephyr", "Zephyr · 明朗活力女声", "female", "young"),
        ("Puck", "Puck · 阳光少年男声", "male", "young"),
        ("Charon", "Charon · 深沉叙事男声", "male", "middle_aged"),
        ("Fenrir", "Fenrir · 浑厚磁性男声", "male", "middle_aged"),
        ("Orus", "Orus · 稳重长者男声", "male", "old"),
    ];

    public static readonly (string Id, string Name, string Gender, string Age)[] SiliconFlowPresets =
    [
        ("FunAudioLLM/CosyVoice2-0.5B:anna", "安娜 · 沉稳女声", "female", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:claire", "克莱尔 · 温柔女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:bella", "贝拉 · 热情女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:diana", "黛安娜 · 欢快女声", "female", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:alex", "亚历克斯 · 沉稳男声", "male", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:charles", "查尔斯 · 磁性男声", "male", "middle_aged"),
        ("FunAudioLLM/CosyVoice2-0.5B:david", "大卫 · 明亮男声", "male", "young"),
        ("FunAudioLLM/CosyVoice2-0.5B:benjamin", "本杰明 · 低沉男声", "male", "old"),
    ];

    public static readonly (string Id, string Name, string Gender, string Age)[] DashScopeVoices =
    [
        ("Cherry", "芊悦 · 阳光女声", "female", "young"),
        ("Serena", "苏瑶 · 温婉女声", "female", "young"),
        ("Ethan", "晨煦 · 温暖男声", "male", "young"),
        ("Chelsie", "千雪 · 灵动女声", "female", "young"),
    ];

    public static readonly (string Id, string Name, string Gender, string Age)[] MiniMaxPresets =
    [
        ("female-tianmei", "温柔甜美 · 女声", "female", "young"),
        ("female-yujie", "知性御姐 · 女声", "female", "middle_aged"),
        ("female-shaonv", "元气少女 · 女声", "female", "young"),
        ("male-qn-qingse", "青涩青年 · 男声", "male", "young"),
        ("male-qn-jingying", "精英沉稳 · 男声", "male", "middle_aged"),
    ];

    public static readonly (string Id, string Name, string Gender, string Age)[] DeepgramVoices =
    [
        ("aura-2-thalia-en", "Thalia · 温暖女声", "female", "young"),
        ("aura-2-andromeda-en", "Andromeda · 知性女声", "female", "middle_aged"),
        ("aura-2-helena-en", "Helena · 柔和女声", "female", "young"),
        ("aura-2-apollo-en", "Apollo · 沉稳男声", "male", "middle_aged"),
        ("aura-2-aries-en", "Aries · 明亮男声", "male", "young"),
    ];

    public static readonly (string Id, string Name, string Gender)[] DefaultLocalVoices =
    [
        ("default", "默认音色", ""),
        ("alloy", "Alloy", "female"),
        ("nova", "Nova", "female"),
        ("onyx", "Onyx", "male"),
    ];

    private static readonly (string Id, string Name, string Locale, string Gender)[] DefaultAzureVoices =
    [
        ("zh-CN-XiaoxiaoNeural", "晓晓 (自然女声)", "zh-CN", "female"),
        ("zh-CN-YunxiNeural", "云希 (清朗男声)", "zh-CN", "male"),
        ("zh-CN-XiaoyiNeural", "晓伊 (温婉女声)", "zh-CN", "female"),
        ("zh-CN-YunjianNeural", "云健 (沉稳旁白)", "zh-CN", "male"),
        ("en-US-JennyNeural", "Jenny (English)", "en-US", "female"),
        ("en-US-GuyNeural", "Guy (English)", "en-US", "male"),
    ];

    private readonly LibraryService _library;

    public CloudVoiceService(LibraryService library)
    {
        _library = library;
    }

    public string PersistentCacheDir => Path.Combine(_library.DataDir, "cloud-voices");

    public static bool TryParseFullId(string? id, out CloudTtsProvider provider, out string voiceId)
    {
        provider = CloudTtsProvider.OpenAi;
        voiceId = "";
        if (string.IsNullOrWhiteSpace(id) || !id.StartsWith("cloud.", StringComparison.OrdinalIgnoreCase))
            return false;

        int secondDot = id.IndexOf('.', 6);
        if (secondDot <= 6 || secondDot >= id.Length - 1) return false;
        string pKey = id[6..secondDot];
        voiceId = id[(secondDot + 1)..];
        return CloudVoiceEntry.TryParseProviderKey(pKey, out provider);
    }

    public string GetApiKey(CloudTtsProvider p) =>
        _library.Secrets.Get($"tts.{CloudVoiceEntry.ProviderKey(p)}.key").Trim();

    public void SetApiKey(CloudTtsProvider p, string key) =>
        _library.Secrets.Set($"tts.{CloudVoiceEntry.ProviderKey(p)}.key", key.Trim());

    public string? GetCompanionSharedKey(CloudTtsProvider p)
    {
        string? compId = CompanionSharedProviderId(p);
        if (string.IsNullOrEmpty(compId)) return null;
        string k = _library.Secrets.Get($"ai.key.{compId}").Trim();
        return string.IsNullOrEmpty(k) ? null : k;
    }

    public string GetSavedUrl(CloudTtsProvider p)
    {
        string pKey = CloudVoiceEntry.ProviderKey(p);
        if (_library.Prefs.CloudVoiceBaseUrls.TryGetValue(pKey, out var u) && !string.IsNullOrWhiteSpace(u))
            return u.Trim();
        if (LocalVoiceProbe.Shared.DiscoveredUrl(p) is { Length: > 0 } probed)
            return probed;
        return DefaultLocalUrl(p);
    }

    public string GetSavedModel(CloudTtsProvider p)
    {
        string pKey = CloudVoiceEntry.ProviderKey(p);
        if (_library.Prefs.CloudVoiceModels.TryGetValue(pKey, out var m) && !string.IsNullOrWhiteSpace(m))
            return m.Trim();
        if (LocalVoiceProbe.Shared.DiscoveredModel(p) is { Length: > 0 } probed)
            return probed;
        return DefaultLocalModel(p);
    }

    public bool IsAutoDiscovered(CloudTtsProvider p)
    {
        if (!IsLocalProvider(p)) return false;
        string pKey = CloudVoiceEntry.ProviderKey(p);
        if (_library.Prefs.CloudVoiceDismissed.Contains(pKey)) return false;
        return LocalVoiceProbe.Shared.IsLive(p);
    }

    public bool IsConfigured(CloudTtsProvider provider)
    {
        if (provider == CloudTtsProvider.Edge)
            return _library.Secrets.Get("tts.edge.dismissed") != "1";
        if (provider == CloudTtsProvider.Free)
            return _library.Secrets.Get("tts.free.dismissed") != "1";
        if (IsLocalProvider(provider))
        {
            string pKey = CloudVoiceEntry.ProviderKey(provider);
            bool explicitOn = _library.Prefs.CloudVoiceEnabled.Contains(pKey) && !string.IsNullOrWhiteSpace(GetSavedUrl(provider));
            return explicitOn || IsAutoDiscovered(provider);
        }
        string key = GetApiKey(provider);
        if (string.IsNullOrWhiteSpace(key)) return false;
        if (provider == CloudTtsProvider.Volcengine)
            return key.Contains('|') || !string.IsNullOrWhiteSpace(_library.Secrets.Get("tts.volcengine.appid"));
        if (provider == CloudTtsProvider.Azure)
            return !string.IsNullOrWhiteSpace(_library.Prefs.CloudVoiceAzureRegion);
        return true;
    }

    public IReadOnlyList<CloudVoiceEntry> GetVoices(CloudTtsProvider provider)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        switch (provider)
        {
            case CloudTtsProvider.Edge:
            {
                var merged = new List<CloudVoiceEntry>(EdgeBuiltinVoices.Length + 64);
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var v in EdgeBuiltinVoices)
                {
                    if (seen.Add(v.Id))
                        merged.Add(new CloudVoiceEntry(provider, v.Id, v.Name, v.Locale, v.Gender, v.Age));
                }
                foreach (var cached in SavedTuples(provider, pKey))
                {
                    if (seen.Add(cached.VoiceId))
                        merged.Add(cached);
                }
                return merged;
            }

            case CloudTtsProvider.Free:
                return FreeBuiltinVoices
                    .Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, v.Locale, v.Gender, v.Id == "zh_baidu" ? "middle_aged" : "young"))
                    .ToArray();

            case CloudTtsProvider.Volcengine:
                return MergeCustomVoicesFirst(
                    provider,
                    VolcengineBuiltinVoices.Select(v => new CloudVoiceEntry(
                        provider,
                        v.Id,
                        v.Name,
                        v.Locale,
                        v.Gender,
                        v.Id is "BV001_V2_streaming" or "BV002_V2_streaming" ? "middle_aged" : "young")));

            case CloudTtsProvider.Fish:
                return FishVoicesForProvider(provider, pKey);

            case CloudTtsProvider.OpenAi:
                return MergeCustomVoicesFirst(
                    provider,
                    OpenAiBuiltinVoices.Select(v => new CloudVoiceEntry(provider, v.Id, char.ToUpperInvariant(v.Id[0]) + v.Id[1..], null, v.Gender, null)));

            case CloudTtsProvider.Xiaomi:
                return MergeCustomVoicesFirst(
                    provider,
                    XiaomiVoices.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, v.Lang, v.Gender, v.Age)));

            case CloudTtsProvider.Moss:
                return MergeCustomVoicesFirst(
                    provider,
                    MossVoices.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, v.Lang, v.Gender, v.Age)));

            case CloudTtsProvider.Gemini:
                return MergeCustomVoicesFirst(
                    provider,
                    GeminiVoices.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, null, v.Gender, v.Age)));

            case CloudTtsProvider.DashScope:
                return MergeCustomVoicesFirst(
                    provider,
                    DashScopeVoices.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, null, v.Gender, v.Age)));

            case CloudTtsProvider.SiliconFlow:
                return MergeCustomVoicesFirst(
                    provider,
                    SavedTuples(provider, pKey)
                        .Concat(SiliconFlowPresets.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, null, v.Gender, v.Age))));

            case CloudTtsProvider.MiniMax:
                return MergeCustomVoicesFirst(
                    provider,
                    SavedTuples(provider, pKey)
                        .Concat(MiniMaxPresets.Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, null, v.Gender, v.Age))));

            case CloudTtsProvider.Deepgram:
                return DeepgramVoices
                    .Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, "en-US", v.Gender, v.Age))
                    .ToArray();

            case CloudTtsProvider.Azure:
            {
                var saved = SavedTuples(provider, pKey);
                if (saved.Count > 0) return saved;
                return DefaultAzureVoices
                    .Select(v => new CloudVoiceEntry(provider, v.Id, v.Name, v.Locale, v.Gender, null))
                    .ToArray();
            }

            case CloudTtsProvider.ElevenLabs:
                return MergeCustomVoicesFirst(provider, SavedTuples(provider, pKey));

            default:
            {
                if (IsFishProvider(provider))
                    return FishVoicesForProvider(provider, pKey);
                var merged = new List<CloudVoiceEntry>();
                var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (var cv in GetCustomVoices(provider))
                {
                    if (seen.Add(cv.Id))
                        merged.Add(new CloudVoiceEntry(provider, cv.Id, cv.Name, string.IsNullOrWhiteSpace(cv.Language) ? null : cv.Language, null, null));
                }
                var probed = LocalVoiceProbe.Shared.DiscoveredVoices(provider);
                if (probed.Count > 0)
                {
                    foreach (var v in probed)
                    {
                        if (seen.Add(v.Id))
                            merged.Add(new CloudVoiceEntry(provider, v.Id, v.Name, null, string.IsNullOrEmpty(v.Gender) ? null : v.Gender, null));
                    }
                    return merged;
                }
                var saved = SavedTuples(provider, pKey);
                if (saved.Count > 0)
                {
                    foreach (var v in saved)
                    {
                        if (seen.Add(v.VoiceId))
                            merged.Add(v);
                    }
                    return merged;
                }
                foreach (var v in DefaultLocalVoices)
                {
                    if (seen.Add(v.Id))
                        merged.Add(new CloudVoiceEntry(provider, v.Id, v.Name, null, string.IsNullOrEmpty(v.Gender) ? null : v.Gender, null));
                }
                return merged;
            }
        }
    }

    private bool IsCustomVoiceId(CloudTtsProvider provider, string voiceId) =>
        GetCustomVoices(provider).Any(cv => string.Equals(cv.Id, voiceId, StringComparison.OrdinalIgnoreCase));

    private IReadOnlyList<CloudVoiceEntry> MergeCustomVoicesFirst(CloudTtsProvider provider, IEnumerable<CloudVoiceEntry> baseVoices)
    {
        var custom = GetCustomVoices(provider);
        var merged = new List<CloudVoiceEntry>(custom.Count + 16);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var cv in custom)
        {
            if (seen.Add(cv.Id))
                merged.Add(new CloudVoiceEntry(provider, cv.Id, cv.Name, string.IsNullOrWhiteSpace(cv.Language) ? null : cv.Language, null, null));
        }
        foreach (var v in baseVoices)
        {
            if (seen.Add(v.VoiceId))
                merged.Add(v);
        }
        return merged;
    }

    private IReadOnlyList<CloudVoiceEntry> SavedTuples(CloudTtsProvider provider, string pKey)
    {
        if (_library.Prefs.CachedCloudVoices.TryGetValue(pKey, out var rows) && rows.Count > 0)
        {
            return rows
                .Where(r => r.Length >= 2)
                .Select(r => new CloudVoiceEntry(
                    provider,
                    r[0],
                    r[1],
                    r.Length > 2 && !string.IsNullOrEmpty(r[2]) ? r[2] : null,
                    r.Length > 3 && !string.IsNullOrEmpty(r[3]) ? r[3] : null,
                    r.Length > 4 && !string.IsNullOrEmpty(r[4]) ? r[4] : null))
                .ToArray();
        }
        return Array.Empty<CloudVoiceEntry>();
    }

    public IReadOnlyList<CloudVoiceEntry> GetAllConfiguredVoices()
    {
        var list = new List<CloudVoiceEntry>();
        foreach (var p in AllProviders)
        {
            if (IsConfigured(p)) list.AddRange(GetVoices(p));
        }
        return list;
    }

    public async Task<(bool Ok, int Count, string Message)> RefreshVoicesAsync(CloudTtsProvider provider, CancellationToken ct = default)
    {
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        string apiKey = GetApiKey(provider);
        string name = ProviderDisplayName(provider, _library.Prefs);
        if (NeedsKey(provider) && string.IsNullOrEmpty(apiKey))
            return (false, 0, $"请先填写 {name} API 密钥");

        try
        {
            switch (provider)
            {
                case CloudTtsProvider.Edge:
                {
                    _library.Secrets.Set("tts.edge.dismissed", "");
                    try
                    {
                        using var listReq = new HttpRequestMessage(
                            HttpMethod.Get,
                            "https://speech.platform.bing.com/consumer/speech/synthesize/readaloud/voices/list?trustedclienttoken=6A5AA1D4EAFF4E9FB37E23D68491D6F4");
                        listReq.Headers.TryAddWithoutValidation(
                            "User-Agent",
                            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36 Edg/130.0.0.0");
                        using var listResp = await Http.SendAsync(listReq, ct);
                        if (listResp.IsSuccessStatusCode)
                        {
                            string json = await listResp.Content.ReadAsStringAsync(ct);
                            using var doc = JsonDocument.Parse(json);
                            if (doc.RootElement.ValueKind == JsonValueKind.Array)
                            {
                                var rows = new List<string[]>();
                                foreach (var el in doc.RootElement.EnumerateArray())
                                {
                                    string shortName = el.TryGetProperty("ShortName", out var sp) ? (sp.GetString() ?? "").Trim() : "";
                                    if (string.IsNullOrEmpty(shortName)) continue;
                                    string locale = el.TryGetProperty("Locale", out var lp) ? (lp.GetString() ?? "").Trim() : "";
                                    string localName = el.TryGetProperty("LocalName", out var lnp) ? (lnp.GetString() ?? "").Trim() : "";
                                    string friendlyName = el.TryGetProperty("FriendlyName", out var fnp) ? (fnp.GetString() ?? "").Trim() : "";
                                    string gender = el.TryGetProperty("Gender", out var gp) ? (gp.GetString() ?? "").Trim().ToLowerInvariant() : "";
                                    string label = !string.IsNullOrEmpty(localName)
                                        ? (string.IsNullOrEmpty(locale) ? localName : $"{localName} ({locale})")
                                        : (!string.IsNullOrEmpty(friendlyName) ? friendlyName : shortName);
                                    rows.Add([shortName, label, locale, gender, ""]);
                                }
                                if (rows.Count > 0)
                                {
                                    _library.Prefs.CachedCloudVoices[pKey] = rows;
                                    _library.SavePrefs();
                                }
                            }
                        }
                    }
                    catch { /* Fallback to curated EdgeBuiltinVoices if public catalog list is temporarily unreachable */ }

                    byte[] mp3 = await FetchEdgeAudioAsync("zh-CN-XiaoxiaoNeural", "你好，我来给你读这本书。", "zh-CN", ct);
                    if (mp3.Length < 128)
                        return (false, 0, "微软 Edge 语音线路当前繁忙，请稍后再试");
                    int total = GetVoices(CloudTtsProvider.Edge).Count;
                    return (true, total, $"已连通微软 Edge 神经语音（{total} 个音色可用）");
                }

                case CloudTtsProvider.Free:
                {
                    _library.Secrets.Set("tts.free.dismissed", "");
                    byte[]? probe = await FetchFreeOnlineWavAsync("zh_baidu", "你好，我来给你读这本书。", "zh-CN", ct);
                    if (probe is null || !IsValidRiffWav(probe))
                        return (false, 0, "在线公共线路当前繁忙，请稍后再试或下载本地离线模型");
                    return (true, FreeBuiltinVoices.Length, $"已连通免密钥百度在线语音（{FreeBuiltinVoices.Length} 个音色可用）");
                }

                case CloudTtsProvider.Volcengine:
                {
                    var (appId, token) = ResolveVolcengineCredentials(apiKey);
                    if (string.IsNullOrEmpty(appId) || string.IsNullOrEmpty(token))
                        return (false, 0, "请同时填写火山引擎 AppID 与 Access Token");
                    var probeBody = new
                    {
                        app = new { appid = appId, token = token, cluster = "volcano_tts" },
                        user = new { uid = "yuyue" },
                        audio = new { voice_type = "BV700_V2_streaming", encoding = "mp3", speed_ratio = 1.0 },
                        request = new { reqid = Guid.NewGuid().ToString(), text = "好", operation = "query" },
                    };
                    using var req = new HttpRequestMessage(HttpMethod.Post, "https://openspeech.bytedance.com/api/v1/tts");
                    req.Headers.TryAddWithoutValidation("Authorization", $"Bearer;{token}");
                    req.Content = new StringContent(JsonSerializer.Serialize(probeBody), Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode)
                        return (false, 0, await FormatHttpErrorAsync("火山豆包", resp));
                    using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct));
                    if (doc.RootElement.TryGetProperty("code", out var cProp) && cProp.GetInt32() != 3000)
                        return (false, 0, "火山引擎 AppID 或 Token 验证未通过");
                    return (true, VolcengineBuiltinVoices.Length, $"已连通火山引擎豆包语音（{VolcengineBuiltinVoices.Length} 个精选音色）");
                }

                case CloudTtsProvider.Fish:
                {
                    var res = await FetchFishCatalogAsync("https://api.fish.audio", apiKey, "Fish Audio", requireAuth: true, ct);
                    if (!res.Ok) return (false, 0, res.Error);
                    _library.Prefs.CachedCloudVoices[pKey] = res.Voices;
                    _library.Prefs.CachedCloudModels[pKey] = res.Models;
                    _library.Prefs.FishCatalogMeta[pKey] = res.Meta;
                    _library.SavePrefs();
                    string activeModel = ResolveFishTtsModel(provider);
                    int totalCount = GetVoices(provider).Count;
                    return (true, totalCount, $"已连通 Fish Audio（共加载 {totalCount} 个音色 · 模型 {activeModel}）");
                }

                case CloudTtsProvider.OpenAi:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://api.openai.com/v1/models/gpt-4o-mini-tts");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, OpenAiBuiltinVoices.Length, $"已连通 OpenAI TTS（{OpenAiBuiltinVoices.Length} 个内置音色可用）");
                }

                case CloudTtsProvider.Xiaomi:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://api.xiaomimimo.com/v1/models");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, XiaomiVoices.Length, $"已连通小米 MiMo（{XiaomiVoices.Length} 个音色可用）");
                }

                case CloudTtsProvider.Moss:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://studio.mosi.cn/api/v1/models");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, MossVoices.Length, $"已连通 MOSS-TTS（{MossVoices.Length} 个高保真音色可用）");
                }

                case CloudTtsProvider.Gemini:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://generativelanguage.googleapis.com/v1beta/models");
                    req.Headers.Add("x-goog-api-key", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, GeminiVoices.Length, $"已连通 Google Gemini（{GeminiVoices.Length} 个导演级音色可用）");
                }

                case CloudTtsProvider.SiliconFlow:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://api.siliconflow.cn/v1/audio/voice/list");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    string json = await resp.Content.ReadAsStringAsync(ct);
                    using var doc = JsonDocument.Parse(json);
                    var custom = new List<string[]>();
                    if (doc.RootElement.TryGetProperty("results", out var resArr) && resArr.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var item in resArr.EnumerateArray())
                        {
                            string uri = item.TryGetProperty("uri", out var u) ? u.GetString() ?? "" : "";
                            if (string.IsNullOrEmpty(uri)) continue;
                            string mdl = item.TryGetProperty("model", out var m) && !string.IsNullOrWhiteSpace(m.GetString())
                                ? m.GetString()! : "FunAudioLLM/CosyVoice2-0.5B";
                            string cname = item.TryGetProperty("customName", out var cn) && !string.IsNullOrWhiteSpace(cn.GetString())
                                ? cn.GetString()! : uri;
                            custom.Add([$"{mdl}|{uri}", $"{cname} · 我的克隆", "", "", ""]);
                        }
                    }
                    _library.Prefs.CachedCloudVoices[pKey] = custom;
                    _library.SavePrefs();
                    int total = SiliconFlowPresets.Length + custom.Count;
                    return (true, total, $"已连通硅基流动（{SiliconFlowPresets.Length} 预设 + {custom.Count} 克隆音色）");
                }

                case CloudTtsProvider.DashScope:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://dashscope.aliyuncs.com/compatible-mode/v1/models");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, DashScopeVoices.Length, $"已连通阿里云百炼（{DashScopeVoices.Length} 个千问3-TTS 音色）");
                }

                case CloudTtsProvider.MiniMax:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.minimaxi.com/v1/t2a_v2");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                    req.Content = new StringContent(JsonSerializer.Serialize(new
                    {
                        model = "speech-2.8-turbo",
                        text = "好",
                        stream = false,
                        voice_setting = new { voice_id = "female-tianmei" },
                        audio_setting = new { sample_rate = 24000, bitrate = 32000, format = "mp3", channel = 1 },
                        output_format = "hex",
                    }), Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    string json = await resp.Content.ReadAsStringAsync(ct);
                    ValidateMiniMaxBaseResp(json, name);
                    return (true, MiniMaxPresets.Length, $"已连通 MiniMax（{MiniMaxPresets.Length} 个高拟真音色）");
                }

                case CloudTtsProvider.Azure:
                {
                    string region = _library.Prefs.CloudVoiceAzureRegion.Trim();
                    if (string.IsNullOrEmpty(region)) return (false, 0, "请填写 Azure 区域（如 eastasia）");

                    using var req = new HttpRequestMessage(HttpMethod.Get, $"https://{region}.tts.speech.microsoft.com/cognitiveservices/voices/list");
                    req.Headers.Add("Ocp-Apim-Subscription-Key", apiKey);
                    req.Headers.UserAgent.ParseAdd("Yuyue");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));

                    string json = await resp.Content.ReadAsStringAsync(ct);
                    using var doc = JsonDocument.Parse(json);
                    var rows = new List<string[]>();
                    foreach (var el in doc.RootElement.EnumerateArray())
                    {
                        string locale = el.TryGetProperty("Locale", out var lp) ? lp.GetString() ?? "" : "";
                        string shortName = el.TryGetProperty("ShortName", out var sp) ? sp.GetString() ?? "" : "";
                        if (string.IsNullOrEmpty(shortName)) continue;
                        string localName = el.TryGetProperty("LocalName", out var lnp) ? lnp.GetString() ?? shortName : shortName;
                        string gender = el.TryGetProperty("Gender", out var gp) ? (gp.GetString() ?? "").ToLowerInvariant() : "";
                        rows.Add([shortName, $"{localName} ({locale})", locale, gender, ""]);
                    }
                    _library.Prefs.CachedCloudVoices[pKey] = rows;
                    _library.SavePrefs();
                    return (true, rows.Count, $"已连通 Azure 语音服务（共拉取 {rows.Count} 个音色）");
                }

                case CloudTtsProvider.ElevenLabs:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://api.elevenlabs.io/v1/voices");
                    req.Headers.Add("xi-api-key", apiKey);
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));

                    string json = await resp.Content.ReadAsStringAsync(ct);
                    using var doc = JsonDocument.Parse(json);
                    var rows = new List<string[]>();
                    if (doc.RootElement.TryGetProperty("voices", out var vArr) && vArr.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in vArr.EnumerateArray())
                        {
                            string vid = el.TryGetProperty("voice_id", out var vp) ? vp.GetString() ?? "" : "";
                            string vname = el.TryGetProperty("name", out var np) ? np.GetString() ?? vid : vid;
                            if (string.IsNullOrEmpty(vid)) continue;
                            string gender = "", age = "";
                            if (el.TryGetProperty("labels", out var lbl) && lbl.ValueKind == JsonValueKind.Object)
                            {
                                if (lbl.TryGetProperty("gender", out var g)) gender = (g.GetString() ?? "").ToLowerInvariant();
                                if (lbl.TryGetProperty("age", out var a)) age = (a.GetString() ?? "").ToLowerInvariant();
                            }
                            rows.Add([vid, vname, "", gender, age]);
                        }
                    }
                    _library.Prefs.CachedCloudVoices[pKey] = rows;
                    _library.SavePrefs();
                    return (true, rows.Count, $"已连通 ElevenLabs（共拉取 {rows.Count} 个音色）");
                }

                case CloudTtsProvider.Deepgram:
                {
                    using var req = new HttpRequestMessage(HttpMethod.Get, "https://api.deepgram.com/v1/projects");
                    req.Headers.TryAddWithoutValidation("Authorization", $"Token {apiKey}");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode) return (false, 0, await FormatHttpErrorAsync(name, resp));
                    return (true, DeepgramVoices.Length, $"已连通 Deepgram（{DeepgramVoices.Length} 个 Aura-2 音色）");
                }

                default:
                {
                    string baseV1 = NormalizedBaseV1(GetSavedUrl(provider));
                    if (string.IsNullOrWhiteSpace(baseV1))
                        return (false, 0, $"请先填写 {name} 服务地址");
                    if (IsFishTtsEndpoint(baseV1))
                    {
                        var res = await FetchFishCatalogAsync(FishOrigin(baseV1), apiKey, name, requireAuth: false, ct);
                        if (!res.Ok) return (false, 0, res.Error);
                        _library.Prefs.CachedCloudVoices[pKey] = res.Voices;
                        _library.Prefs.CachedCloudModels[pKey] = res.Models;
                        _library.Prefs.FishCatalogMeta[pKey] = res.Meta;
                        _library.Prefs.CloudVoiceEnabled.Add(pKey);
                        _library.Prefs.CloudVoiceDismissed.Remove(pKey);
                        string curModel = _library.Prefs.CloudVoiceModels.TryGetValue(pKey, out var cm) ? (cm ?? "").Trim() : "";
                        string chosenModel = string.IsNullOrEmpty(curModel) || string.Equals(curModel, "kokoro", StringComparison.OrdinalIgnoreCase)
                            ? (res.Models.Count > 0 ? res.Models[0] : DefaultFishModel)
                            : NormalizeFishTtsModel(curModel);
                        _library.Prefs.CloudVoiceModels[pKey] = chosenModel;
                        _library.SavePrefs();
                        var allFish = GetVoices(provider);
                        var discovered = allFish.Select(v => new LocalVoiceProbe.DiscoveredVoice(v.VoiceId, v.DisplayName, v.Gender ?? "")).ToList();
                        LocalVoiceProbe.Shared.RecordManualSuccess(provider, baseV1, new LocalVoiceProbe.EndpointInfo(discovered, chosenModel));
                        return (true, allFish.Count, $"已连通 {name}（共加载 {allFish.Count} 个音色 · 模型 {chosenModel}）");
                    }
                    var advHeaders = ParseCustomHeaders(GetAdvancedParams(provider).CustomHeadersJson);
                    var info = await LocalVoiceProbe.InspectEndpointAsync(
                        baseV1,
                        string.IsNullOrEmpty(apiKey) ? null : apiKey,
                        System.TimeSpan.FromSeconds(4),
                        passiveScan: false,
                        ct: ct,
                        customHeaders: advHeaders.Count > 0 ? advHeaders : null);
                    var rows = info.Voices.Select(v => new[] { v.Id, v.Name, "", v.Gender, "" }).ToList();
                    _library.Prefs.CachedCloudVoices[pKey] = rows;
                    _library.Prefs.CloudVoiceEnabled.Add(pKey);
                    _library.Prefs.CloudVoiceDismissed.Remove(pKey);
                    if (!string.IsNullOrEmpty(info.FirstModel) && !_library.Prefs.CloudVoiceModels.ContainsKey(pKey))
                        _library.Prefs.CloudVoiceModels[pKey] = info.FirstModel;
                    _library.SavePrefs();
                    LocalVoiceProbe.Shared.RecordManualSuccess(provider, baseV1, info);
                    int cnt = Math.Max(rows.Count, DefaultLocalVoices.Length);
                    return (true, cnt, $"已连通 {name}（发现 {cnt} 个音色）");
                }
            }
        }
        catch (Exception ex)
        {
            return (false, 0, UserErrorFormatter.Format(ex, "连接失败，请检查网络或配置后重试"));
        }
    }

    private static async Task<(bool Ok, List<string[]> Voices, List<string> Models, FishCatalogPaginationMeta Meta, string Error)> FetchFishCatalogAsync(
        string origin,
        string apiKey,
        string providerName,
        bool requireAuth,
        CancellationToken ct)
    {
        bool anyReachable = false;
        string? lastError = null;
        var rows = new List<string[]>
        {
            new[] { "default", "Fish Audio · 默认自然旁白", "", "female", "young" },
        };
        var seen = new HashSet<string>(StringComparer.Ordinal) { "default" };
        var communityMeta = new FishCatalogPaginationMeta { PageNumber = 1, HasMore = false, Total = 0, SortBy = "score" };

        void AppendRows(List<string[]> incoming)
        {
            foreach (var r in incoming)
            {
                if (r.Length >= 2 && !string.IsNullOrEmpty(r[0]) && seen.Add(r[0]))
                    rows.Add(r);
            }
        }

        async Task<(int Code, string Body, string? Err)> GetAsync(string url)
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, url);
            if (!string.IsNullOrWhiteSpace(apiKey))
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
            using var resp = await Http.SendAsync(req, ct);
            int code = (int)resp.StatusCode;
            if (resp.IsSuccessStatusCode)
                return (code, await resp.Content.ReadAsStringAsync(ct), null);
            return (code, "", await FormatHttpErrorAsync(providerName, resp));
        }

        for (int ownedPage = 1; ownedPage <= 4; ownedPage++)
        {
            try
            {
                var owned = await GetAsync(BuildFishModelQueryUrl(origin, ownedPage, FishCommunityPageSize, "created_at", selfOnly: true));
                if (owned.Code is 401 or 403)
                    return (false, rows, [], communityMeta, owned.Err ?? $"{providerName} API 密钥无效");
                if (owned.Err is null)
                {
                    anyReachable = true;
                    var page = ParseFishVoicePage(owned.Body, owned: true, ownedPage, FishCommunityPageSize);
                    AppendRows(page.Items);
                    if (!page.HasMore || page.Items.Count == 0) break;
                }
                else
                {
                    if (ownedPage == 1) lastError = owned.Err;
                    break;
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                if (ownedPage == 1) lastError = UserErrorFormatter.Format(ex, "拉取音色列表失败，请稍后重试");
                break;
            }
        }

        bool gotCommunity = false;
        foreach (string sort in new[] { "score", "task_count" })
        {
            if (gotCommunity) break;
            try
            {
                var comm = await GetAsync(BuildFishModelQueryUrl(origin, 1, FishCommunityPageSize, sort));
                if (comm.Code is 401 or 403)
                    return (false, rows, [], communityMeta, comm.Err ?? $"{providerName} API 密钥无效");
                if (comm.Err is null)
                {
                    anyReachable = true;
                    var page = ParseFishVoicePage(comm.Body, owned: false, 1, FishCommunityPageSize);
                    AppendRows(page.Items);
                    if (page.Items.Count > 0)
                    {
                        gotCommunity = true;
                        communityMeta = new FishCatalogPaginationMeta
                        {
                            PageNumber = 1,
                            HasMore = page.HasMore,
                            Total = page.Total,
                            SortBy = sort,
                        };
                    }
                }
                else
                {
                    lastError ??= comm.Err;
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                lastError ??= UserErrorFormatter.Format(ex, "拉取社区音色失败，请稍后重试");
            }
        }

        var discoveredModels = new List<string>();
        foreach (string path in new[] { $"{origin}/compat/v1/models", $"{origin}/v1/models" })
        {
            try
            {
                var mod = await GetAsync(path);
                if (mod.Code is 401 or 403)
                {
                    if (!anyReachable)
                        return (false, rows, [], communityMeta, mod.Err ?? $"{providerName} API 密钥无效");
                    break;
                }
                if (mod.Err is null)
                {
                    anyReachable = true;
                    var parsed = ParseFishCatalogModels(mod.Body);
                    if (parsed.Count > 0)
                    {
                        discoveredModels = parsed;
                        break;
                    }
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException) { }
        }

        if (!anyReachable && !requireAuth)
        {
            try
            {
                var health = await GetAsync($"{origin}/v1/health");
                if (health.Err is null) anyReachable = true;
            }
            catch (Exception ex) when (ex is not OperationCanceledException) { }
        }

        if (!anyReachable)
            return (false, rows, [], communityMeta, lastError ?? $"无法连接 {providerName}");

        return (true, rows, MergedFishModels(discoveredModels), communityMeta, "");
    }

    public async Task<byte[]?> SynthesizeWavAsync(
        string fullVoiceId,
        string rawText,
        string language = "zh-CN",
        CloudVoiceActing? acting = null,
        CancellationToken ct = default)
    {
        if (!TryParseFullId(fullVoiceId, out var provider, out var voiceId)) return null;
        string plain = CardVoiceEngine.PlainSpokenText(rawText);
        if (!plain.Any(char.IsLetterOrDigit)) return null;

        string pKey = CloudVoiceEntry.ProviderKey(provider);
        if (provider == CloudTtsProvider.Free &&
            (!_library.Prefs.CloudVoiceBaseUrls.TryGetValue("free", out var customFreeUrl) || string.IsNullOrWhiteSpace(customFreeUrl)))
        {
            voiceId = NormalizeFreeVoiceId(voiceId, language);
            fullVoiceId = $"cloud.free.{voiceId}";
        }
        else if (provider == CloudTtsProvider.Volcengine && !IsCustomVoiceId(provider, voiceId))
        {
            voiceId = NormalizeVolcengineVoiceId(voiceId);
            fullVoiceId = $"cloud.volcengine.{voiceId}";
        }
        string apiKey = GetApiKey(provider);
        if (NeedsKey(provider) && string.IsNullOrEmpty(apiKey)) return null;

        var act = acting ?? new CloudVoiceActing();
        SpokenPart[]? parts = null;
        string readingsKey = "";
        if (provider == CloudTtsProvider.Azure && language.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                parts = _library.Core.CardSpokenParts(rawText);
                var poly = parts.Where(p => !string.IsNullOrEmpty(p.Reading)).Select(p => $"{p.Text}={p.Reading}").ToArray();
                if (poly.Length > 0) readingsKey = string.Join(",", poly);
            }
            catch { }
        }

        string cachePath = GetCacheFilePath(pKey, fullVoiceId, plain, act, readingsKey, language);
        if (File.Exists(cachePath))
        {
            try
            {
                byte[] cached = await File.ReadAllBytesAsync(cachePath, ct);
                if (IsValidRiffWav(cached))
                {
                    try { File.SetLastWriteTimeUtc(cachePath, DateTime.UtcNow); } catch { }
                    if (IsPaidCloud(provider)) _library.Usage.RecordTts(plain.Length, cached: true);
                    return cached;
                }
                try { File.Delete(cachePath); } catch { }
            }
            catch { }
        }

        return await CoalesceFetchAsync(cachePath, async sharedCt =>
        {
            if (File.Exists(cachePath))
            {
                try
                {
                    byte[] raceHit = await File.ReadAllBytesAsync(cachePath, sharedCt);
                    if (IsValidRiffWav(raceHit)) return raceHit;
                }
                catch { }
            }

            if (IsPaidCloud(provider))
                _library.Usage.CheckTtsBudget(plain.Length);

            byte[] rawAudio = await FetchProviderAudioAsync(provider, voiceId, apiKey, plain, language, parts, act, sharedCt);
            if (IsPaidCloud(provider))
                _library.Usage.RecordTts(plain.Length, cached: false);

            byte[] wavBytes = await EnsureWavBytesAsync(rawAudio, sharedCt);
            if (!IsValidRiffWav(wavBytes))
                throw new InvalidOperationException("语音服务返回的音频数据无法解码为 WAV");

            string? tmp = null;
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(cachePath)!);
                tmp = $"{cachePath}.{Guid.NewGuid():N}.part";
                await File.WriteAllBytesAsync(tmp, wavBytes, sharedCt);
                File.Move(tmp, cachePath, overwrite: true);
                TrimPersistentCacheIfNeeded();
            }
            catch
            {
                if (tmp is not null) { try { if (File.Exists(tmp)) File.Delete(tmp); } catch { } }
            }
            return wavBytes;
        }, ct);
    }

    /// <summary>
    /// Synthesizes raw audio for chapter export: returns native MP3 bytes directly for MP3-native
    /// cloud providers (such as Edge TTS) so callers can feed them to UniFFI <c>StripMp3MetadataAndDuration</c>
    /// without re-encoding loss, or WAV bytes otherwise.
    /// </summary>
    public async Task<(byte[] Bytes, bool IsMp3)?> SynthesizeRawForExportAsync(
        string fullVoiceId,
        string rawText,
        string language = "zh-CN",
        CancellationToken ct = default)
    {
        if (!TryParseFullId(fullVoiceId, out var provider, out var voiceId)) return null;
        string plain = CardVoiceEngine.PlainSpokenText(rawText);
        if (!plain.Any(char.IsLetterOrDigit)) return null;

        if (provider == CloudTtsProvider.Free &&
            (!_library.Prefs.CloudVoiceBaseUrls.TryGetValue("free", out var customFreeUrl) || string.IsNullOrWhiteSpace(customFreeUrl)))
        {
            voiceId = NormalizeFreeVoiceId(voiceId, language);
            fullVoiceId = $"cloud.free.{voiceId}";
        }
        else if (provider == CloudTtsProvider.Volcengine && !IsCustomVoiceId(provider, voiceId))
        {
            voiceId = NormalizeVolcengineVoiceId(voiceId);
            fullVoiceId = $"cloud.volcengine.{voiceId}";
        }
        string apiKey = GetApiKey(provider);
        if (NeedsKey(provider) && string.IsNullOrEmpty(apiKey)) return null;

        bool preferDirectMp3 = provider is CloudTtsProvider.Edge or CloudTtsProvider.Volcengine
            || (IsLocalProvider(provider) && NormalizeResponseFormat(GetAdvancedParams(provider).ResponseFormat) == "mp3");
        if (!preferDirectMp3)
        {
            byte[]? wav = await SynthesizeWavAsync(fullVoiceId, rawText, language, null, ct);
            return wav is { Length: > 44 } ? (wav, false) : null;
        }

        if (IsPaidCloud(provider))
            _library.Usage.CheckTtsBudget(plain.Length);

        byte[] rawAudio = await FetchProviderAudioAsync(provider, voiceId, apiKey, plain, language, null, new CloudVoiceActing(), ct);
        if (IsPaidCloud(provider))
            _library.Usage.RecordTts(plain.Length, cached: false);

        if (SniffExt(rawAudio, "") == "mp3")
            return (rawAudio, true);

        byte[] wavBytes = await EnsureWavBytesAsync(rawAudio, ct);
        return IsValidRiffWav(wavBytes) ? (wavBytes, false) : null;
    }

    private async Task<byte[]> FetchEdgeAudioAsync(string voiceId, string plain, string language, CancellationToken ct)
    {
        if (_library.Prefs.CloudVoiceBaseUrls.TryGetValue("edge", out var customBase) && !string.IsNullOrWhiteSpace(customBase))
        {
            string baseV1 = NormalizedBaseV1(customBase);
            string mdl = _library.Prefs.CloudVoiceModels.TryGetValue("edge", out var cm) && !string.IsNullOrWhiteSpace(cm)
                ? cm.Trim()
                : "tts-1";
            using var req = new HttpRequestMessage(HttpMethod.Post, $"{baseV1}/audio/speech");
            req.Content = new StringContent(JsonSerializer.Serialize(new
            {
                model = mdl,
                voice = voiceId,
                input = plain,
                response_format = "mp3",
            }), Encoding.UTF8, "application/json");
            using var resp = await Http.SendAsync(req, ct);
            if (!resp.IsSuccessStatusCode)
            {
                bool transient = (int)resp.StatusCode is 408 or 429 or >= 500;
                throw new UserFacingException(await FormatHttpErrorAsync("微软 Edge", resp), isTransient: transient);
            }
            return await resp.Content.ReadAsByteArrayAsync(ct);
        }

        return await EdgeTtsClient.SynthesizeMp3Async(plain, voiceId, language, ct);
    }

    public static async Task<(byte[] AudioBytes, string Ext, int ElapsedMs)> TestDraftPreviewAsync(
        LibraryService library,
        CloudTtsProvider provider,
        CustomTtsAdvancedParams draftParams,
        CancellationToken ct = default)
    {
        var svc = library.CloudVoices;
        string apiKey = svc.GetApiKey(provider);
        bool isLocal = IsLocalProvider(provider);

        if (NeedsKey(provider) && !svc.IsConfigured(provider))
            throw new InvalidOperationException(L10n.T("暂无可用音色，请先连接服务或添加自定义音色"));

        string? voiceId = svc.GetCustomVoices(provider).FirstOrDefault()?.Id
            ?? svc.GetVoices(provider).FirstOrDefault()?.VoiceId;
        if (string.IsNullOrWhiteSpace(voiceId) && isLocal && !string.IsNullOrWhiteSpace(svc.GetSavedUrl(provider)))
            voiceId = "alloy";
        if (string.IsNullOrWhiteSpace(voiceId))
            throw new InvalidOperationException(L10n.T("暂无可用音色，请先连接服务或添加自定义音色"));

        string sampleText = L10n.IsEnglish
            ? "A quick preview of your voice request settings."
            : "风起微澜，书页轻翻，这是一段朗读参数试听。";
        string sampleLang = L10n.IsEnglish ? "en-US" : "zh-CN";

        var sw = Stopwatch.StartNew();
        byte[] rawBytes = await svc.FetchProviderAudioAsync(
            provider,
            voiceId,
            apiKey,
            sampleText,
            sampleLang,
            parts: null,
            act: new CloudVoiceActing(),
            ct: ct,
            paramsOverride: draftParams);
        sw.Stop();

        string requestedFmt = NormalizeResponseFormat(draftParams.ResponseFormat);
        string sniffed = SniffExt(rawBytes, requestedFmt == "auto" ? "wav" : requestedFmt);
        string ext = sniffed;
        if (sniffed == "ogg" && requestedFmt == "opus") ext = "opus";
        else if (sniffed == "mp3" && requestedFmt == "aac") ext = "aac";

        return (rawBytes, ext, (int)sw.ElapsedMilliseconds);
    }

    private async Task<byte[]> FetchProviderAudioAsync(
        CloudTtsProvider provider,
        string voiceId,
        string apiKey,
        string plain,
        string language,
        SpokenPart[]? parts,
        CloudVoiceActing act,
        CancellationToken ct,
        CustomTtsAdvancedParams? paramsOverride = null)
    {
        string name = ProviderDisplayName(provider, _library.Prefs);
        CustomTtsAdvancedParams ResolveAdv() => paramsOverride ?? GetAdvancedParams(provider);
        switch (provider)
        {
            case CloudTtsProvider.Edge:
                return await FetchEdgeAudioAsync(voiceId, plain, language, ct);

            case CloudTtsProvider.Free:
            {
                byte[]? freeWav = await FetchFreeOnlineWavAsync(voiceId, plain, language, ct);
                if (freeWav is null || freeWav.Length <= 44)
                    throw new UserFacingException("在线公共线路当前繁忙，请稍后再试或切换其他声音", isTransient: true);
                return freeWav;
            }

            case CloudTtsProvider.Volcengine:
            {
                var adv = ResolveAdv();
                string volcVoiceId = IsCustomVoiceId(provider, voiceId) ? voiceId.Trim() : NormalizeVolcengineVoiceId(voiceId);
                var (appId, token) = ResolveVolcengineCredentials(apiKey);
                bool hasPair = !string.IsNullOrEmpty(appId) && !string.IsNullOrEmpty(token);
                byte[]? v3Audio = await TryFetchVolcengineV3Async(
                    rawKey: apiKey.Trim(),
                    appId: hasPair ? appId : null,
                    token: hasPair ? token : null,
                    voiceId: volcVoiceId,
                    plain: plain,
                    act: act,
                    savedModel: GetSavedModel(provider),
                    adv: adv,
                    ct: ct);
                if (v3Audio is { Length: > 0 })
                    return v3Audio;

                if (!hasPair)
                    throw new UserFacingException("请先填写火山引擎 AppID 与 Access Token");
                var body = BuildVolcengineV1RequestBody(appId, token, volcVoiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://openspeech.bytedance.com/api/v1/tts");
                req.Headers.TryAddWithoutValidation("Authorization", $"Bearer;{token}");
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync("火山豆包", resp));
                using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct));
                if (doc.RootElement.TryGetProperty("code", out var cProp) && cProp.ValueKind == JsonValueKind.Number && cProp.GetInt32() is int apiCode && apiCode != 3000)
                {
                    string apiMsg = doc.RootElement.TryGetProperty("message", out var mp) ? mp.GetString() ?? "" : "";
                    if (apiCode is 3001 or 3003)
                        throw new UserFacingException("火山引擎 AppID 或 Access Token 无效");
                    throw new UserFacingException(string.IsNullOrWhiteSpace(apiMsg) ? $"火山豆包返回错误（{apiCode}）" : $"火山豆包返回错误（{apiCode}）：{apiMsg}");
                }
                string b64 = doc.RootElement.TryGetProperty("data", out var dp) ? dp.GetString() ?? "" : "";
                if (string.IsNullOrEmpty(b64)) throw new UserFacingException("火山豆包未返回音频数据，请稍后重试");
                return Convert.FromBase64String(b64);
            }

            case CloudTtsProvider.Fish:
                return await FetchFishTtsAudioAsync(
                    "https://api.fish.audio/v1/tts",
                    apiKey,
                    ResolveFishTtsModel(provider),
                    voiceId,
                    plain,
                    act,
                    "Fish Audio",
                    isLocal: false,
                    ct);

            case CloudTtsProvider.Xiaomi:
            {
                var adv = ResolveAdv();
                var body = BuildXiaomiRequestBody(voiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.xiaomimimo.com/v1/chat/completions");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                string json = await resp.Content.ReadAsStringAsync(ct);
                using var doc = JsonDocument.Parse(json);
                string? b64 = doc.RootElement
                    .GetProperty("choices")[0]
                    .GetProperty("message")
                    .GetProperty("audio")
                    .GetProperty("data")
                    .GetString();
                if (string.IsNullOrWhiteSpace(b64)) throw new UserFacingException("小米 MiMo 未返回音频数据，请稍后重试");
                return Convert.FromBase64String(b64);
            }

            case CloudTtsProvider.Moss:
            {
                var adv = ResolveAdv();
                var body = BuildMossRequestBody(GetSavedModel(provider), voiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://studio.mosi.cn/api/v1/audio/speech");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return await resp.Content.ReadAsByteArrayAsync(ct);
            }

            case CloudTtsProvider.Gemini:
            {
                var adv = ResolveAdv();
                var (modelName, body) = BuildGeminiRequestBody(GetSavedModel(provider), voiceId, plain, act, adv);
                string url = $"https://generativelanguage.googleapis.com/v1beta/models/{Uri.EscapeDataString(modelName)}:generateContent";
                using var req = new HttpRequestMessage(HttpMethod.Post, url);
                req.Headers.Add("x-goog-api-key", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return DecodeGeminiAudioResponse(await resp.Content.ReadAsStringAsync(ct));
            }

            case CloudTtsProvider.SiliconFlow:
            {
                var adv = ResolveAdv();
                var body = BuildSiliconFlowRequestBody(voiceId, plain, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.siliconflow.cn/v1/audio/speech");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return await resp.Content.ReadAsByteArrayAsync(ct);
            }

            case CloudTtsProvider.DashScope:
            {
                var adv = ResolveAdv();
                var body = BuildDashScopeRequestBody(voiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                string json = await resp.Content.ReadAsStringAsync(ct);
                using var doc = JsonDocument.Parse(json);
                var audioObj = doc.RootElement.GetProperty("output").GetProperty("audio");
                if (audioObj.TryGetProperty("data", out var dataProp) && dataProp.GetString() is { Length: > 0 } b64)
                    return Convert.FromBase64String(b64);
                if (audioObj.TryGetProperty("url", out var urlProp) && urlProp.GetString() is { Length: > 0 } audioUrl)
                {
                    string secureUrl = audioUrl.Replace("http://", "https://", StringComparison.OrdinalIgnoreCase);
                    return await Http.GetByteArrayAsync(secureUrl, ct);
                }
                throw new UserFacingException("阿里云百炼未返回音频数据，请稍后重试");
            }

            case CloudTtsProvider.MiniMax:
            {
                var adv = ResolveAdv();
                var body = BuildMiniMaxRequestBody(voiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.minimaxi.com/v1/t2a_v2");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                string json = await resp.Content.ReadAsStringAsync(ct);
                ValidateMiniMaxBaseResp(json, name);
                using var doc = JsonDocument.Parse(json);
                string audioStr = (doc.RootElement.GetProperty("data").GetProperty("audio").GetString() ?? "").Trim();
                if (string.IsNullOrEmpty(audioStr))
                    throw new UserFacingException("MiniMax 未返回音频数据，请稍后重试");
                byte[] mmBytes;
                if (audioStr.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                    audioStr.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                {
                    if (!Uri.TryCreate(audioStr, UriKind.Absolute, out var mmUri) ||
                        (mmUri.Scheme != Uri.UriSchemeHttps && mmUri.Scheme != Uri.UriSchemeHttp) ||
                        string.IsNullOrWhiteSpace(mmUri.Host))
                    {
                        throw new UserFacingException("MiniMax 返回的音频地址无效");
                    }
                    mmBytes = await Http.GetByteArrayAsync(mmUri, ct);
                }
                else
                {
                    try { mmBytes = Convert.FromHexString(audioStr); }
                    catch (FormatException) { throw new UserFacingException("MiniMax 返回的音频编码格式无效"); }
                }
                if (mmBytes.Length == 0)
                    throw new UserFacingException("MiniMax 未返回音频数据，请稍后重试");
                return mmBytes;
            }

            case CloudTtsProvider.OpenAi:
            {
                var adv = ResolveAdv();
                var body = BuildOpenAiRequestBody(voiceId, plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.openai.com/v1/audio/speech");
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return await resp.Content.ReadAsByteArrayAsync(ct);
            }

            case CloudTtsProvider.Azure:
            {
                string region = _library.Prefs.CloudVoiceAzureRegion.Trim();
                if (string.IsNullOrEmpty(region)) throw new UserFacingException("请先填写 Azure 服务区域");
                string xmlLang = ResolveXmlLang(voiceId, language);
                string inner = BuildAzureSsmlInner(plain, parts, xmlLang, act);
                string ssml = $"<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xmlns:mstts='https://www.w3.org/2001/mstts' xml:lang='{EscapeXml(xmlLang)}'><voice name='{EscapeXml(voiceId)}'>{inner}</voice></speak>";

                using var req = new HttpRequestMessage(HttpMethod.Post, $"https://{region}.tts.speech.microsoft.com/cognitiveservices/v1");
                req.Headers.Add("Ocp-Apim-Subscription-Key", apiKey);
                req.Headers.Add("X-Microsoft-OutputFormat", "riff-24khz-16bit-mono-pcm");
                req.Headers.UserAgent.ParseAdd("Yuyue");
                req.Content = new StringContent(ssml, Encoding.UTF8, "application/ssml+xml");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return await resp.Content.ReadAsByteArrayAsync(ct);
            }

            case CloudTtsProvider.ElevenLabs:
            {
                var adv = ResolveAdv();
                var body = BuildElevenLabsRequestBody(plain, act, adv);
                using var req = new HttpRequestMessage(HttpMethod.Post, $"https://api.elevenlabs.io/v1/text-to-speech/{Uri.EscapeDataString(voiceId)}?output_format=pcm_24000");
                req.Headers.Add("xi-api-key", apiKey);
                req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                byte[] pcm = await resp.Content.ReadAsByteArrayAsync(ct);
                return WrapPcm16MonoInWav(pcm, 24_000);
            }

            case CloudTtsProvider.Deepgram:
            {
                string url = $"https://api.deepgram.com/v1/speak?model={Uri.EscapeDataString(voiceId)}&encoding=linear16&container=wav&sample_rate=24000";
                using var req = new HttpRequestMessage(HttpMethod.Post, url);
                req.Headers.TryAddWithoutValidation("Authorization", $"Token {apiKey}");
                req.Content = new StringContent(JsonSerializer.Serialize(new { text = plain }), Encoding.UTF8, "application/json");
                using var resp = await Http.SendAsync(req, ct);
                if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                return await resp.Content.ReadAsByteArrayAsync(ct);
            }

            default:
            {
                string rawUrl = GetSavedUrl(provider);
                string? endpoint = SpeechEndpoint(rawUrl);
                if (string.IsNullOrEmpty(endpoint))
                    throw new UserFacingException($"尚未填写 {name} 的服务地址");

                if (IsFishTtsEndpoint(rawUrl))
                {
                    return await FetchFishTtsAudioAsync(
                        endpoint,
                        apiKey,
                        ResolveFishTtsModel(provider),
                        voiceId,
                        plain,
                        act,
                        name,
                        isLocal: true,
                        ct);
                }

                var adv = ResolveAdv();
                using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
                if (!string.IsNullOrEmpty(apiKey))
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                foreach (var (hk, hv) in ParseCustomHeaders(adv.CustomHeadersJson))
                    req.Headers.TryAddWithoutValidation(hk, hv);
                string bodyJson = BuildLocalCustomBodyJson(GetSavedModel(provider), voiceId, plain, language, act, adv);
                req.Content = new StringContent(bodyJson, Encoding.UTF8, "application/json");

                HttpResponseMessage resp;
                try { resp = await LocalHttp.SendAsync(req, ct); }
                catch { throw new UserFacingException($"无法连接 {name}，请确认本地语音服务已启动"); }
                using (resp)
                {
                    if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(name, resp));
                    return await resp.Content.ReadAsByteArrayAsync(ct);
                }
            }
        }
    }

    private static async Task<byte[]> FetchFishTtsAudioAsync(
        string endpoint,
        string apiKey,
        string model,
        string voiceId,
        string plain,
        CloudVoiceActing act,
        string providerName,
        bool isLocal,
        CancellationToken ct)
    {
        string directedText = !string.IsNullOrWhiteSpace(act.Direction)
            ? $"[{act.Direction}] {plain}"
            : (!string.IsNullOrEmpty(act.Head) ? $"{act.Head}{plain}" : plain);
        object payload = string.IsNullOrEmpty(voiceId) || voiceId == "default"
            ? new { text = directedText, format = "wav", sample_rate = 24000, latency = "normal" }
            : new { text = directedText, reference_id = voiceId, format = "wav", sample_rate = 24000, latency = "normal" };
        using var req = new HttpRequestMessage(HttpMethod.Post, endpoint);
        if (!string.IsNullOrWhiteSpace(apiKey))
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        req.Headers.TryAddWithoutValidation("model", NormalizeFishTtsModel(model));
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        HttpResponseMessage resp;
        try
        {
            resp = await (isLocal ? LocalHttp : Http).SendAsync(req, ct);
        }
        catch when (isLocal)
        {
            throw new UserFacingException($"无法连接 {providerName}，请确认语音服务已启动");
        }
        using (resp)
        {
            if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync(providerName, resp));
            return await resp.Content.ReadAsByteArrayAsync(ct);
        }
    }

    /// <summary>
    /// Volcengine Seed TTS v3 unidirectional HTTP endpoint (<c>/api/v3/tts/unidirectional</c>).
    /// Returns null to trigger legacy v1 fallback when credentials are an AppID+Token pair and the voice is v1-only.
    /// </summary>
    private async Task<byte[]?> TryFetchVolcengineV3Async(
        string rawKey,
        string? appId,
        string? token,
        string voiceId,
        string plain,
        CloudVoiceActing act,
        string savedModel,
        CustomTtsAdvancedParams adv,
        CancellationToken ct)
    {
        var (resourceId, body) = BuildVolcengineV3RequestBody(savedModel, voiceId, plain, act, adv);

        using var req = new HttpRequestMessage(HttpMethod.Post, "https://openspeech.bytedance.com/api/v3/tts/unidirectional");
        req.Headers.TryAddWithoutValidation("X-Api-Resource-Id", resourceId);
        req.Headers.TryAddWithoutValidation("X-Api-Request-Id", Guid.NewGuid().ToString());
        if (!string.IsNullOrEmpty(appId) && !string.IsNullOrEmpty(token))
        {
            req.Headers.TryAddWithoutValidation("X-Api-App-Id", appId);
            req.Headers.TryAddWithoutValidation("X-Api-Access-Key", token);
        }
        else
        {
            req.Headers.TryAddWithoutValidation("X-Api-Key", rawKey);
        }
        req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");

        try
        {
            using var resp = await Http.SendAsync(req, ct);
            int httpCode = (int)resp.StatusCode;
            if (httpCode is 401 or 403)
            {
                if (string.IsNullOrEmpty(appId))
                    throw new UserFacingException("火山引擎 API 密钥无效，请核对后重试");
                return null;
            }
            if (!resp.IsSuccessStatusCode) return null;

            string textBody = await resp.Content.ReadAsStringAsync(ct);
            using var ms = new MemoryStream();
            foreach (string rawLine in textBody.Split('\n'))
            {
                string line = rawLine.Trim();
                if (line.Length == 0) continue;
                try
                {
                    using var doc = JsonDocument.Parse(line);
                    int code = doc.RootElement.TryGetProperty("code", out var cp) && cp.ValueKind == JsonValueKind.Number
                        ? cp.GetInt32()
                        : 0;
                    if (code == 20_000_000) break;
                    if (code != 0)
                    {
                        if (!string.IsNullOrEmpty(appId)) return null;
                        string msg = doc.RootElement.TryGetProperty("message", out var mp) ? mp.GetString() ?? "" : "";
                        throw new UserFacingException(string.IsNullOrWhiteSpace(msg) ? $"火山豆包返回错误（{code}）" : $"火山豆包返回错误（{code}）：{msg}");
                    }
                    if (doc.RootElement.TryGetProperty("data", out var dp) && dp.ValueKind == JsonValueKind.String)
                    {
                        string? b64 = dp.GetString();
                        if (!string.IsNullOrEmpty(b64))
                        {
                            byte[] chunk = Convert.FromBase64String(b64);
                            ms.Write(chunk, 0, chunk.Length);
                        }
                    }
                }
                catch (UserFacingException) { throw; }
                catch { }
            }
            byte[] bytes = ms.ToArray();
            return bytes.Length > 0 ? bytes : null;
        }
        catch (OperationCanceledException) { throw; }
        catch (UserFacingException) { throw; }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Zero-shot Fish Audio synthesis powered by a saved local <see cref="VoiceCard"/> (6–10s WAV + transcript).
    /// </summary>
    public async Task<byte[]?> SynthesizeFishZeroShotWavAsync(
        string rawText,
        byte[] referenceWav,
        string referenceText,
        CloudVoiceActing? acting,
        CancellationToken ct)
    {
        string apiKey = GetApiKey(CloudTtsProvider.Fish);
        if (string.IsNullOrWhiteSpace(apiKey)) return null;
        string plain = CardVoiceEngine.PlainSpokenText(rawText).Trim();
        if (plain.Length == 0) return null;
        var act = acting ?? new CloudVoiceActing();
        string directedText = !string.IsNullOrWhiteSpace(act.Direction)
            ? $"[{act.Direction}] {plain}"
            : (!string.IsNullOrEmpty(act.Head) ? $"{act.Head}{plain}" : plain);

        var payload = new
        {
            text = directedText,
            format = "wav",
            sample_rate = 24000,
            latency = "normal",
            references = new[]
            {
                new
                {
                    audio = Convert.ToBase64String(referenceWav),
                    text = referenceText ?? "",
                },
            },
        };
        using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.fish.audio/v1/tts");
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
        req.Headers.TryAddWithoutValidation("model", NormalizeFishTtsModel(ResolveFishTtsModel(CloudTtsProvider.Fish)));
        req.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        using var resp = await Http.SendAsync(req, ct);
        if (!resp.IsSuccessStatusCode) throw new UserFacingException(await FormatHttpErrorAsync("Fish Audio", resp));
        byte[] raw = await resp.Content.ReadAsByteArrayAsync(ct);
        if (raw.Length <= 44) return null;
        return await EnsureWavBytesAsync(raw, ct);
    }

    internal static async Task<byte[]> EnsureWavBytesAsync(byte[] data, CancellationToken ct)
    {
        if (data.Length < 12) return data;
        string ext = SniffExt(data, "wav");
        if (ext == "wav") return data;

        var profile = new MediaEncodingProfile
        {
            Audio = AudioEncodingProperties.CreatePcm(24_000, 1, 16),
            Container = new ContainerEncodingProperties { Subtype = MediaEncodingSubtypes.Wave },
        };

        // Fast path: in-memory stream transcode via Windows Media Foundation (zero temp files / StorageFile IPC)
        try
        {
            using var inStream = new InMemoryRandomAccessStream();
            await inStream.WriteAsync(data.AsBuffer()).AsTask(ct);
            inStream.Seek(0);
            using var outStream = new InMemoryRandomAccessStream();
            var transcoder = new MediaTranscoder();
            var prep = await transcoder.PrepareStreamTranscodeAsync(inStream, outStream, profile);
            if (prep.CanTranscode)
            {
                await prep.TranscodeAsync().AsTask(ct);
                if (outStream.Size > 44)
                {
                    outStream.Seek(0);
                    byte[] decoded = new byte[outStream.Size];
                    await outStream.ReadAsync(decoded.AsBuffer(), (uint)decoded.Length, InputStreamOptions.None).AsTask(ct);
                    return decoded;
                }
            }
        }
        catch (OperationCanceledException) { throw; }
        catch { }

        // Fallback: temp-file transcode for codecs requiring file-backed demuxers
        string tmpDir = Path.Combine(Path.GetTempPath(), "yuyue-tts-decode");
        Directory.CreateDirectory(tmpDir);
        string id = Guid.NewGuid().ToString("N");
        string inFile = Path.Combine(tmpDir, $"{id}.{ext}");
        string outFile = Path.Combine(tmpDir, $"{id}.wav");
        try
        {
            await File.WriteAllBytesAsync(inFile, data, ct);
            var src = await StorageFile.GetFileFromPathAsync(inFile);
            var folder = await StorageFolder.GetFolderFromPathAsync(tmpDir);
            var dst = await folder.CreateFileAsync($"{id}.wav", CreationCollisionOption.ReplaceExisting);
            var transcoder = new MediaTranscoder();
            var prep = await transcoder.PrepareFileTranscodeAsync(src, dst, profile);
            if (!prep.CanTranscode) return data;
            await prep.TranscodeAsync().AsTask(ct);
            return await File.ReadAllBytesAsync(outFile, ct);
        }
        catch
        {
            return data;
        }
        finally
        {
            try { File.Delete(inFile); } catch { }
            try { File.Delete(outFile); } catch { }
        }
    }

    public async Task PrefetchAsync(string fullVoiceId, IEnumerable<string> sentences, string language, CancellationToken ct)
    {
        if (!TryParseFullId(fullVoiceId, out var provider, out _)) return;
        string pKey = CloudVoiceEntry.ProviderKey(provider);
        var act = new CloudVoiceActing();
        var pending = sentences
            .Where(s => CardVoiceEngine.PlainSpokenText(s).Any(char.IsLetterOrDigit))
            .Where(s => !HasCached(pKey, fullVoiceId, CardVoiceEngine.PlainSpokenText(s), act, "", language))
            .Take(8)
            .ToArray();

        bool sequential = provider is CloudTtsProvider.Edge or CloudTtsProvider.Free;
        if (sequential)
        {
            int consecutiveFailures = 0;
            foreach (string sentence in pending)
            {
                ct.ThrowIfCancellationRequested();
                try
                {
                    await SynthesizeWavAsync(fullVoiceId, sentence, language, null, ct);
                    consecutiveFailures = 0;
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    if (!AudioPlayer.IsTransientSynthesisFailure(ex) || ++consecutiveFailures >= 2)
                        break;
                }
            }
            return;
        }

        for (int i = 0; i < pending.Length; i += 2)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                if (i + 1 < pending.Length)
                {
                    await Task.WhenAll(
                        SynthesizeWavAsync(fullVoiceId, pending[i], language, null, ct),
                        SynthesizeWavAsync(fullVoiceId, pending[i + 1], language, null, ct));
                }
                else
                {
                    await SynthesizeWavAsync(fullVoiceId, pending[i], language, null, ct);
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch
            {
                break;
            }
        }
    }

    private (string AppId, string Token) ResolveVolcengineCredentials(string rawKey)
    {
        int bar = rawKey.IndexOf('|');
        if (bar > 0 && bar < rawKey.Length - 1)
            return (rawKey[..bar].Trim(), rawKey[(bar + 1)..].Trim());
        return (_library.Secrets.Get("tts.volcengine.appid").Trim(), rawKey);
    }

    private async Task<byte[]?> FetchFreeOnlineWavAsync(string voiceId, string text, string language, CancellationToken ct)
    {
        if (_library.Prefs.CloudVoiceBaseUrls.TryGetValue("free", out var customBase) && !string.IsNullOrWhiteSpace(customBase))
        {
            string? endpoint = SpeechEndpoint(customBase);
            if (!string.IsNullOrEmpty(endpoint))
            {
                string mdl = _library.Prefs.CloudVoiceModels.TryGetValue("free", out var cm) && !string.IsNullOrWhiteSpace(cm)
                    ? cm.Trim()
                    : "kokoro";
                using var req = new HttpRequestMessage(HttpMethod.Post, endpoint)
                {
                    Content = new StringContent(JsonSerializer.Serialize(new
                    {
                        model = mdl,
                        voice = voiceId,
                        input = text,
                        response_format = "mp3",
                    }), Encoding.UTF8, "application/json"),
                };
                using var customCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                customCts.CancelAfter(System.TimeSpan.FromSeconds(25));
                using var resp = await Http.SendAsync(req, customCts.Token);
                if (!resp.IsSuccessStatusCode) return null;
                byte[] customBytes = await resp.Content.ReadAsByteArrayAsync(customCts.Token);
                if (customBytes.Length == 0) return null;
                byte[] customWav = await EnsureWavBytesAsync(customBytes, ct);
                return IsValidRiffWav(customWav) ? customWav : null;
            }
        }

        string clean = (text ?? "").Trim();
        if (string.IsNullOrEmpty(clean)) return null;

        // Keep chosen free speaker strictly locked across sentences regardless of inline CJK/Latin characters.
        string mappedId = NormalizeFreeVoiceId(voiceId, language);
        bool isEnglish = mappedId is "en_us" or "en_uk";
        string lan = mappedId == "en_uk" ? "uk" : (isEnglish ? "en" : "zh");
        string spd = isEnglish ? "3" : "5";
        var chunks = SplitFreeChunks(clean, maxChars: 160);

        for (int attempt = 0; attempt < 2; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            if (attempt > 0)
                await Task.Delay(250, ct);

            try
            {
                var parts = new List<byte[]>(chunks.Count);
                foreach (string chunk in chunks)
                {
                    ct.ThrowIfCancellationRequested();
                    string url = $"https://fanyi.baidu.com/gettts?lan={lan}&spd={spd}&source=web&text={Uri.EscapeDataString(chunk)}";
                    using var req = new HttpRequestMessage(HttpMethod.Get, url);
                    req.Headers.TryAddWithoutValidation("User-Agent", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15");
                    using var chunkCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    chunkCts.CancelAfter(System.TimeSpan.FromSeconds(12));
                    using var resp = await Http.SendAsync(req, chunkCts.Token);
                    if (!resp.IsSuccessStatusCode)
                        throw new HttpRequestException($"HTTP {(int)resp.StatusCode}");
                    byte[] data = await resp.Content.ReadAsByteArrayAsync(chunkCts.Token);
                    if (!LooksLikeAudio(data))
                        throw new InvalidDataException("返回内容不是有效音频");
                    parts.Add(data);
                }

                if (parts.Count > 0)
                {
                    byte[] combinedMp3 = CombineMp3Chunks(parts);
                    byte[] wav = await EnsureWavBytesAsync(combinedMp3, ct);
                    if (IsValidRiffWav(wav))
                        return wav;
                }
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch
            {
                // Retry once on transient network/timeout error; never silently switch voice route.
            }
        }
        return null;
    }

    internal static List<string> SplitFreeChunks(string text, int maxChars = 160)
    {
        if (text.Length <= maxChars) return [text];
        ReadOnlySpan<char> breaks = "。！？；，.!?;,";
        var chunks = new List<string>();
        var current = new StringBuilder();
        foreach (char ch in text)
        {
            current.Append(ch);
            if (current.Length >= maxChars || (current.Length >= maxChars * 2 / 3 && breaks.Contains(ch)))
            {
                string t = current.ToString().Trim();
                if (!string.IsNullOrEmpty(t)) chunks.Add(t);
                current.Clear();
            }
        }
        string rem = current.ToString().Trim();
        if (!string.IsNullOrEmpty(rem)) chunks.Add(rem);
        return chunks.Count == 0 ? [text] : chunks;
    }

    public static bool IsValidRiffWav(ReadOnlySpan<byte> data) =>
        data.Length > 44
        && data[0] == (byte)'R' && data[1] == (byte)'I' && data[2] == (byte)'F' && data[3] == (byte)'F'
        && data[8] == (byte)'W' && data[9] == (byte)'A' && data[10] == (byte)'V' && data[11] == (byte)'E';

    public static bool LooksLikeAudio(ReadOnlySpan<byte> data)
    {
        if (data.Length < 64) return false;
        if (data[0] == (byte)'<' || data[0] == (byte)'{') return false;
        if (data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46) return true; // RIFF
        if (data[0] == 0x66 && data[1] == 0x4C && data[2] == 0x61 && data[3] == 0x43) return true; // fLaC
        if (data[0] == 0x4F && data[1] == 0x67 && data[2] == 0x67 && data[3] == 0x53) return true; // OggS
        if (data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) return true; // ID3
        if (data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) return true; // MPEG sync
        return false;
    }

    /// <summary>
    /// Concatenates multiple MP3 chunks after stripping leading ID3v2 tags, trailing ID3v1 tags,
    /// and leading Xing/Info/VBRI VBR header frames (1:1 <c>CloudVoice.combineAudioChunks</c>).
    /// </summary>
    public static byte[] CombineMp3Chunks(IReadOnlyList<byte[]> parts)
    {
        if (parts.Count == 0) return [];
        if (parts.Count == 1) return parts[0];

        int totalCap = 0;
        for (int i = 0; i < parts.Count; i++) totalCap += parts[i].Length;
        using var ms = new MemoryStream(totalCap);
        for (int i = 0; i < parts.Count; i++)
        {
            byte[] stripped = StripMp3Metadata(parts[i]);
            if (stripped.Length > 0)
                ms.Write(stripped, 0, stripped.Length);
        }
        return ms.ToArray();
    }

    /// <summary>
    /// Strips leading ID3v2 tags, trailing ID3v1 tags, and leading Xing/Info/VBRI VBR info
    /// frames from an MP3 buffer, leaving raw MPEG audio frames safe to concatenate
    /// (1:1 <c>CloudVoice.stripMP3Metadata</c>).
    /// </summary>
    public static byte[] StripMp3Metadata(ReadOnlySpan<byte> data)
    {
        int start = 0;
        int end = data.Length;

        // 1. Strip one or more leading ID3v2 headers ("ID3" + 2B version + 1B flags + 4B synchsafe size).
        while (end - start >= 10 &&
               data[start] == 0x49 && data[start + 1] == 0x44 && data[start + 2] == 0x33 &&
               data[start + 3] < 0xFF && data[start + 4] < 0xFF &&
               data[start + 6] < 0x80 && data[start + 7] < 0x80 &&
               data[start + 8] < 0x80 && data[start + 9] < 0x80)
        {
            int tagSize = (data[start + 6] << 21)
                | (data[start + 7] << 14)
                | (data[start + 8] << 7)
                | data[start + 9];
            int footerSize = (data[start + 5] & 0x10) != 0 ? 10 : 0;
            int skip = 10 + tagSize + footerSize;
            if (skip <= 0 || start + skip > end) break;
            start += skip;
        }

        // 2. Strip trailing 128-byte ID3v1 tag ("TAG...").
        if (end - start >= 128 &&
            data[end - 128] == 0x54 && data[end - 127] == 0x41 && data[end - 126] == 0x47)
        {
            end -= 128;
        }

        // 3. Sync to first valid MPEG audio frame and skip an optional Xing/Info/VBRI metadata frame.
        ReadOnlySpan<int> mpeg1Bitrates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];
        ReadOnlySpan<int> mpeg2Bitrates = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0];
        ReadOnlySpan<int> mpeg1Rates = [44100, 48000, 32000];
        ReadOnlySpan<int> mpeg2Rates = [22050, 24000, 16000];
        ReadOnlySpan<int> mpeg25Rates = [11025, 12000, 8000];

        int i = start;
        while (i + 4 <= end)
        {
            byte b0 = data[i], b1 = data[i + 1], b2 = data[i + 2], b3 = data[i + 3];
            int version = (b1 >> 3) & 0x03;
            int layer = (b1 >> 1) & 0x03;
            int bitrateIdx = (b2 >> 4) & 0x0F;
            int srIdx = (b2 >> 2) & 0x03;
            if (b0 == 0xFF && (b1 & 0xE0) == 0xE0 &&
                version != 1 && layer != 0 &&
                bitrateIdx is >= 1 and <= 14 && srIdx < 3)
            {
                start = i;
                if (layer == 1)
                {
                    int padding = (b2 >> 1) & 0x01;
                    int channelMode = (b3 >> 6) & 0x03;
                    int frameLen;
                    int xingOffset;
                    if (version == 3)
                    {
                        frameLen = (144 * mpeg1Bitrates[bitrateIdx] * 1000) / mpeg1Rates[srIdx] + padding;
                        xingOffset = i + 4 + (channelMode == 3 ? 17 : 32);
                    }
                    else
                    {
                        var srTable = version == 2 ? mpeg2Rates : mpeg25Rates;
                        frameLen = (72 * mpeg2Bitrates[bitrateIdx] * 1000) / srTable[srIdx] + padding;
                        xingOffset = i + 4 + (channelMode == 3 ? 9 : 17);
                    }
                    int frameEnd = i + frameLen;
                    if (frameLen >= 4 && frameEnd <= end)
                    {
                        bool isXingOrInfo = xingOffset + 4 <= frameEnd && (
                            (data[xingOffset] == 0x58 && data[xingOffset + 1] == 0x69 && data[xingOffset + 2] == 0x6E && data[xingOffset + 3] == 0x67)
                            || (data[xingOffset] == 0x49 && data[xingOffset + 1] == 0x6E && data[xingOffset + 2] == 0x66 && data[xingOffset + 3] == 0x6F));
                        bool isVbri = i + 40 <= frameEnd &&
                            data[i + 36] == 0x56 && data[i + 37] == 0x42 && data[i + 38] == 0x52 && data[i + 39] == 0x49;
                        if (isXingOrInfo || isVbri)
                            start = frameEnd;
                    }
                }
                break;
            }
            i++;
        }

        return start < end ? data[start..end].ToArray() : data.ToArray();
    }

    private string ActiveModelCacheTag(string providerKey, string language = "")
    {
        if (!CloudVoiceEntry.TryParseProviderKey(providerKey, out var prov)) return "";
        if (prov == CloudTtsProvider.Fish) return ResolveFishTtsModel(prov);
        if (IsLocalProvider(prov))
        {
            if (IsFishTtsEndpoint(GetSavedUrl(prov))) return ResolveFishTtsModel(prov);
            return ComputeCustomParamsSignature(GetAdvancedParams(prov), GetSavedUrl(prov), GetSavedModel(prov), language);
        }
        if (SupportsCloudCustomAndAdvanced(prov))
            return ComputeTier2CacheTag(prov, GetAdvancedParams(prov), language);
        return "";
    }

    private bool HasCached(string providerKey, string fullVoiceId, string plainText, CloudVoiceActing act, string readings, string language = "") =>
        File.Exists(GetCacheFilePath(providerKey, fullVoiceId, plainText, act, readings, language));

    private string GetCacheFilePath(string providerKey, string fullVoiceId, string plainText, CloudVoiceActing act, string readings, string language = "")
    {
        string hex32 = ComputeCacheHash(fullVoiceId, plainText, act, readings, ActiveModelCacheTag(providerKey, language));
        return Path.Combine(PersistentCacheDir, providerKey, $"{hex32}.wav");
    }

    private static string ComputeCacheHash(string fullVoiceId, string plainText, CloudVoiceActing act, string readings, string modelTag = "")
    {
        string cacheKey = (act.IsFlat && string.IsNullOrEmpty(readings))
            ? plainText
            : $"{plainText}\u0002{act.CacheKeyPart}\u0002{readings}";
        string raw = string.IsNullOrEmpty(modelTag)
            ? $"{fullVoiceId}\u0001{cacheKey}"
            : $"{fullVoiceId}\u0001model={modelTag}\u0001{cacheKey}";
        byte[] digest = SHA256.HashData(Encoding.UTF8.GetBytes(raw));
        return Convert.ToHexString(digest, 0, 16).ToLowerInvariant();
    }

    private void TrimPersistentCacheIfNeeded()
    {
        if (Interlocked.Increment(ref _trimCounter) % 32 != 0) return;
        string root = PersistentCacheDir;
        _ = Task.Run(() => TrimCacheDirectoryToCap(root, MaxPersistentCacheBytes));
    }

    /// <summary>
    /// Evicts oldest-modified files from <paramref name="rootDir"/> down to 80% of <paramref name="capBytes"/>
    /// whenever total size exceeds <paramref name="capBytes"/> (1:1 <c>CloudVoice.trimPersistentCacheIfNeeded</c>).
    /// </summary>
    public static int TrimCacheDirectoryToCap(string rootDir, long capBytes)
    {
        if (!Directory.Exists(rootDir) || capBytes <= 0) return 0;
        try
        {
            var files = new DirectoryInfo(rootDir)
                .EnumerateFiles("*", SearchOption.AllDirectories)
                .Select(fi => (fi.FullName, fi.Length, fi.LastWriteTimeUtc))
                .ToList();
            long total = files.Sum(f => f.Length);
            if (total <= capBytes) return 0;

            long target = (long)(capBytes * 0.8);
            int removed = 0;
            foreach (var f in files.OrderBy(x => x.LastWriteTimeUtc))
            {
                if (total <= target) break;
                try
                {
                    File.Delete(f.FullName);
                    total -= f.Length;
                    removed++;
                }
                catch { }
            }
            return removed;
        }
        catch { return 0; }
    }

    public static string? SpeechEndpoint(string rawBase)
    {
        string s = (rawBase ?? "").Trim().TrimEnd('/');
        if (string.IsNullOrEmpty(s)) return null;
        if (IsFishTtsEndpoint(s)) return FishOrigin(s) + "/v1/tts";
        if (s.EndsWith("/audio/speech", StringComparison.OrdinalIgnoreCase)) return s;
        if (!s.EndsWith("/v1", StringComparison.OrdinalIgnoreCase) && !s.Contains("/v1/", StringComparison.OrdinalIgnoreCase))
            s += "/v1";
        return s + "/audio/speech";
    }

    public static string NormalizedBaseV1(string rawBase)
    {
        string s = (rawBase ?? "").Trim().TrimEnd('/');
        if (IsFishTtsEndpoint(s)) return FishOrigin(s) + "/v1/tts";
        if (s.EndsWith("/audio/speech", StringComparison.OrdinalIgnoreCase))
            s = s[..^"/audio/speech".Length].TrimEnd('/');
        if (!string.IsNullOrEmpty(s) && !s.EndsWith("/v1", StringComparison.OrdinalIgnoreCase))
            s += "/v1";
        return s;
    }

    internal static (string Model, string Voice) SplitSiliconFlowVoice(string id)
    {
        int bar = id.IndexOf('|');
        if (bar > 0) return (id[..bar], id[(bar + 1)..]);
        int colon = id.IndexOf(':');
        if (colon > 0 && (id.StartsWith("FunAudioLLM/", StringComparison.Ordinal) || id.StartsWith("fishaudio/", StringComparison.Ordinal) || id.StartsWith("IndexTeam/", StringComparison.Ordinal)))
            return (id[..colon], id);
        return ("FunAudioLLM/CosyVoice2-0.5B", id);
    }

    internal static string? MiniMaxEmotion(CloudVoiceActing? act) =>
        string.IsNullOrEmpty(act?.Emotion) ? null : act.Emotion;

    private static void ValidateMiniMaxBaseResp(string json, string providerName)
    {
        using var doc = JsonDocument.Parse(json);
        if (doc.RootElement.TryGetProperty("base_resp", out var br) &&
            br.TryGetProperty("status_code", out var sc) &&
            sc.ValueKind == JsonValueKind.Number &&
            sc.GetInt32() is int status && status != 0)
        {
            string msg = br.TryGetProperty("status_msg", out var sm) ? sm.GetString() ?? "" : "";
            if (status is 1004 or 2049) throw new UserFacingException($"{providerName} API 密钥无效");
            if (status is 1008 or 1026) throw new UserFacingException($"{providerName} 账户余额不足");
            throw new UserFacingException(string.IsNullOrWhiteSpace(msg) ? $"{providerName} 返回错误（{status}）" : $"{providerName} 返回错误（{status}）：{msg}");
        }
    }

    public static string SniffExt(byte[] data, string fallback)
    {
        if (data.Length >= 4)
        {
            if (data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46) return "wav";
            if (data[0] == 0x66 && data[1] == 0x4C && data[2] == 0x61 && data[3] == 0x43) return "flac";
            if (data[0] == 0x4F && data[1] == 0x67 && data[2] == 0x67 && data[3] == 0x53) return "ogg";
            if (data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) return "mp3";
            if (data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) return "mp3";
        }
        return fallback;
    }

    private static string ResolveXmlLang(string voiceId, string language)
    {
        int dash1 = voiceId.IndexOf('-');
        int dash2 = dash1 > 0 ? voiceId.IndexOf('-', dash1 + 1) : -1;
        if (dash1 == 2 && dash2 == 5) return voiceId[..5];
        if (language.StartsWith("zh", StringComparison.OrdinalIgnoreCase)) return "zh-CN";
        if (language.StartsWith("ja", StringComparison.OrdinalIgnoreCase)) return "ja-JP";
        return "en-US";
    }

    private static string BuildAzureSsmlInner(string plain, SpokenPart[]? parts, string xmlLang, CloudVoiceActing act)
    {
        string inner;
        if (parts is { Length: > 0 } && xmlLang.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
        {
            var sb = new StringBuilder();
            foreach (var p in parts)
            {
                string esc = EscapeXml(p.Text);
                if (!string.IsNullOrWhiteSpace(p.Reading))
                    sb.Append($"<phoneme alphabet='sapi' ph='{EscapeXml(ToSapiPinyin(p.Reading!))}'>{esc}</phoneme>");
                else
                    sb.Append(esc);
            }
            inner = sb.ToString();
        }
        else
        {
            inner = EscapeXml(plain);
        }

        if (!string.IsNullOrEmpty(act.Style))
            inner = $"<mstts:express-as style='{EscapeXml(act.Style!)}' styledegree='{act.Degree:0.0}'>{inner}</mstts:express-as>";

        return inner;
    }

    private static string ToSapiPinyin(string pinyin)
    {
        var toneMap = new Dictionary<char, (string Base, int Tone)>
        {
            ['ā'] = ("a", 1), ['á'] = ("a", 2), ['ǎ'] = ("a", 3), ['à'] = ("a", 4),
            ['ē'] = ("e", 1), ['é'] = ("e", 2), ['ě'] = ("e", 3), ['è'] = ("e", 4),
            ['ī'] = ("i", 1), ['í'] = ("i", 2), ['ǐ'] = ("i", 3), ['ì'] = ("i", 4),
            ['ō'] = ("o", 1), ['ó'] = ("o", 2), ['ǒ'] = ("o", 3), ['ò'] = ("o", 4),
            ['ū'] = ("u", 1), ['ú'] = ("u", 2), ['ǔ'] = ("u", 3), ['ù'] = ("u", 4),
            ['ǖ'] = ("v", 1), ['ǘ'] = ("v", 2), ['ǚ'] = ("v", 3), ['ǜ'] = ("v", 4),
        };

        var outSyllables = new List<string>();
        foreach (var raw in pinyin.ToLowerInvariant().Split([' ', '\'', '-'], StringSplitOptions.RemoveEmptyEntries))
        {
            int tone = 5;
            var sb = new StringBuilder();
            foreach (char c in raw)
            {
                if (toneMap.TryGetValue(c, out var m)) { sb.Append(m.Base); tone = m.Tone; }
                else if (c == 'ü') sb.Append('v');
                else if (c is >= '1' and <= '5') tone = c - '0';
                else if (char.IsLetter(c)) sb.Append(c);
            }
            if (sb.Length > 0) outSyllables.Add($"{sb} {tone}");
        }
        return string.Join(" ", outSyllables);
    }

    public static string EscapeXml(string? s)
    {
        if (string.IsNullOrEmpty(s)) return "";
        var sb = new StringBuilder(s.Length + 16);
        foreach (Rune r in s.EnumerateRunes())
        {
            int v = r.Value;
            // Strip illegal XML 1.0 control characters (0x00-0x08, 0x0B, 0x0C, 0x0E-0x1F) and noncharacters
            if (v <= 0x08 || v == 0x0B || v == 0x0C || (v >= 0x0E && v <= 0x1F) || v == 0xFFFE || v == 0xFFFF)
                continue;
            switch (v)
            {
                case '&': sb.Append("&amp;"); break;
                case '<': sb.Append("&lt;"); break;
                case '>': sb.Append("&gt;"); break;
                case '"': sb.Append("&quot;"); break;
                case '\'': sb.Append("&apos;"); break;
                default: sb.Append(r.ToString()); break;
            }
        }
        return sb.ToString();
    }

    internal static byte[] DecodeGeminiAudioResponse(string json)
    {
        using var doc = JsonDocument.Parse(json);
        if (!doc.RootElement.TryGetProperty("candidates", out var candidates) ||
            candidates.ValueKind != JsonValueKind.Array ||
            candidates.GetArrayLength() == 0)
            throw new UserFacingException("Google Gemini 未返回音频数据，请稍后重试");

        var content = candidates[0].GetProperty("content");
        if (!content.TryGetProperty("parts", out var parts) || parts.ValueKind != JsonValueKind.Array)
            throw new UserFacingException("Google Gemini 未返回音频数据，请稍后重试");

        foreach (var part in parts.EnumerateArray())
        {
            if (!part.TryGetProperty("inlineData", out var inline) || inline.ValueKind != JsonValueKind.Object)
                continue;
            string b64 = inline.TryGetProperty("data", out var dp) ? dp.GetString() ?? "" : "";
            if (string.IsNullOrWhiteSpace(b64)) continue;
            byte[] raw = Convert.FromBase64String(b64);
            if (raw.Length == 0) continue;

            string mime = (inline.TryGetProperty("mimeType", out var mp) ? mp.GetString() ?? "" : "").ToLowerInvariant();
            if (mime.Contains("pcm", StringComparison.Ordinal) || mime.Contains("l16", StringComparison.Ordinal))
            {
                int rate = 24_000;
                int rateIdx = mime.IndexOf("rate=", StringComparison.Ordinal);
                if (rateIdx >= 0)
                {
                    int start = rateIdx + 5;
                    int end = start;
                    while (end < mime.Length && char.IsDigit(mime[end])) end++;
                    if (end > start && int.TryParse(mime[start..end], out int parsed) && parsed is >= 8_000 and <= 96_000)
                        rate = parsed;
                }
                return WrapPcm16MonoInWav(raw, rate);
            }
            return raw;
        }
        throw new UserFacingException("Google Gemini 未返回音频数据，请稍后重试");
    }

    public static byte[] WrapPcm16MonoInWav(byte[] pcmBytes, int sampleRate)
    {
        var wav = new byte[44 + pcmBytes.Length];
        Encoding.ASCII.GetBytes("RIFF").CopyTo(wav, 0);
        BitConverter.GetBytes(36 + pcmBytes.Length).CopyTo(wav, 4);
        Encoding.ASCII.GetBytes("WAVEfmt ").CopyTo(wav, 8);
        BitConverter.GetBytes(16).CopyTo(wav, 16);
        BitConverter.GetBytes((short)1).CopyTo(wav, 20);
        BitConverter.GetBytes((short)1).CopyTo(wav, 22);
        BitConverter.GetBytes(sampleRate).CopyTo(wav, 24);
        BitConverter.GetBytes(sampleRate * 2).CopyTo(wav, 28);
        BitConverter.GetBytes((short)2).CopyTo(wav, 32);
        BitConverter.GetBytes((short)16).CopyTo(wav, 34);
        Encoding.ASCII.GetBytes("data").CopyTo(wav, 36);
        BitConverter.GetBytes(pcmBytes.Length).CopyTo(wav, 40);
        System.Buffer.BlockCopy(pcmBytes, 0, wav, 44, pcmBytes.Length);
        return wav;
    }

    private static async Task<string> FormatHttpErrorAsync(string provider, HttpResponseMessage resp)
    {
        string body = "";
        try { body = await resp.Content.ReadAsStringAsync(); } catch { }
        int code = (int)resp.StatusCode;
        string? errorCode = null;
        string? detailStatus = null;
        string? serverMessage = null;
        try
        {
            using var doc = JsonDocument.Parse(body);
            if (doc.RootElement.ValueKind == JsonValueKind.Object)
            {
                if (doc.RootElement.TryGetProperty("error", out var err))
                {
                    if (err.ValueKind == JsonValueKind.Object)
                    {
                        if (err.TryGetProperty("code", out var ec) && ec.ValueKind == JsonValueKind.String)
                            errorCode = ec.GetString();
                        if (err.TryGetProperty("message", out var em) && em.ValueKind == JsonValueKind.String)
                            serverMessage = em.GetString()?.Trim();
                    }
                    else if (err.ValueKind == JsonValueKind.String)
                    {
                        serverMessage = err.GetString()?.Trim();
                    }
                }
                if (doc.RootElement.TryGetProperty("detail", out var det))
                {
                    if (det.ValueKind == JsonValueKind.Object)
                    {
                        if (det.TryGetProperty("status", out var ds) && ds.ValueKind == JsonValueKind.String)
                            detailStatus = ds.GetString();
                        if (string.IsNullOrEmpty(serverMessage) && det.TryGetProperty("message", out var dm) && dm.ValueKind == JsonValueKind.String)
                            serverMessage = dm.GetString()?.Trim();
                    }
                    else if (string.IsNullOrEmpty(serverMessage) && det.ValueKind == JsonValueKind.String)
                    {
                        serverMessage = det.GetString()?.Trim();
                    }
                }
                if (string.IsNullOrEmpty(serverMessage) && doc.RootElement.TryGetProperty("message", out var tm) && tm.ValueKind == JsonValueKind.String)
                    serverMessage = tm.GetString()?.Trim();
            }
        }
        catch { }

        if (code is 401 or 403)
        {
            if (string.Equals(detailStatus, "quota_exceeded", StringComparison.OrdinalIgnoreCase))
                return $"{provider} 账户额度已用尽";
            return $"{provider} API 密钥无效或无权限";
        }
        if (code == 402) return $"{provider} 账户余额不足";
        if (code == 429)
            return string.Equals(errorCode, "insufficient_quota", StringComparison.OrdinalIgnoreCase)
                ? $"{provider} 账户额度已用尽"
                : $"{provider} 请求过于频繁，请稍后再试";
        if (!string.IsNullOrWhiteSpace(serverMessage))
        {
            string shortMsg = serverMessage.Length > 140 ? serverMessage[..140] + "…" : serverMessage;
            return $"{provider} 返回错误（状态码 {code}）：{shortMsg}";
        }
        return $"{provider} 服务返回错误（状态码 {code}）";
    }
}
