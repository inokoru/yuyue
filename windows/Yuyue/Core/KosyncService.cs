using System.Net.Http;
using System.Text;

namespace Yuyue.Core;

public sealed class KosyncHttpException : Exception
{
    public int StatusCode { get; }
    public KosyncErrorKind Kind { get; }

    public KosyncHttpException(int statusCode, KosyncErrorKind kind)
        : base($"KOSync HTTP {statusCode} ({kind})")
    {
        StatusCode = statusCode;
        Kind = kind;
    }
}

/// <summary>
/// Orthogonal KOReader Progress Sync (KOSync API v1) companion service for Windows.
/// Works standalone or alongside Yuyue's primary sync (WebDAV / S3 / Folder / Google Drive)
/// to sync reading progress with BookOrbit (<c>/api/v1/koreader</c>), KOReader devices,
/// Komga (<c>/koreader</c>), BookLore, and Calibre-Web.
/// </summary>
public sealed class KosyncService
{
    public const string PasswordSecretKey = "sync.kosync.password";
    public static readonly System.TimeSpan ForegroundMinInterval = System.TimeSpan.FromMinutes(2);
    public const uint BatchCandidateLimit = 30u;

    private readonly LibraryService _library;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly object _pendingLock = new();
    private bool _pendingRun;
    private bool _pendingForce;
    private static readonly HttpClient s_http = new() { Timeout = System.TimeSpan.FromSeconds(20) };

    public SyncStateKind State { get; private set; } = SyncStateKind.Idle;
    public string? LastError { get; private set; }
    public DateTimeOffset? LastSynced { get; private set; }

    public event Action? StatusChanged;
    public event Action? ProgressChanged;

    public KosyncService(LibraryService library)
    {
        _library = library;
        if (library.Prefs.KosyncLastSyncedUnixMs is long ms && ms > 0)
        {
            LastSynced = DateTimeOffset.FromUnixTimeMilliseconds(ms);
        }
    }

    public bool IsEnabled =>
        _library.Prefs.KosyncEnabled
        && !string.IsNullOrWhiteSpace(_library.Prefs.KosyncServerUrl)
        && !string.IsNullOrWhiteSpace(_library.Prefs.KosyncUsername);

    public string EffectiveDeviceName =>
        string.IsNullOrWhiteSpace(_library.Prefs.KosyncDeviceName)
            ? Environment.MachineName
            : _library.Prefs.KosyncDeviceName.Trim();

    public static KosyncMatchMode ParseMatchMode(string? raw) =>
        string.Equals((raw ?? "").Trim(), "filename", StringComparison.OrdinalIgnoreCase)
            ? KosyncMatchMode.Filename
            : KosyncMatchMode.Binary;

    public KosyncConfig BuildConfig(
        string? serverUrl = null,
        string? username = null,
        string? password = null,
        string? deviceName = null,
        KosyncMatchMode? matchMode = null)
    {
        string url = (serverUrl ?? _library.Prefs.KosyncServerUrl ?? "").Trim();
        string user = (username ?? _library.Prefs.KosyncUsername ?? "").Trim();
        string pass = password ?? (_library.Secrets.Get(PasswordSecretKey) ?? "");
        string dev = string.IsNullOrWhiteSpace(deviceName) ? EffectiveDeviceName : deviceName.Trim();
        var mode = matchMode ?? ParseMatchMode(_library.Prefs.KosyncMatchMode);
        return new KosyncConfig(url, user, pass, dev, mode);
    }

    public string StatusSummary()
    {
        if (State == SyncStateKind.Syncing) return "正在同步 KOReader 进度…";
        if (State == SyncStateKind.Failed) return LastError ?? "KOReader 进度同步未成功";
        if (!IsEnabled) return "未开启 · 可与网盘同步同时使用（支持 BookOrbit、KOReader、Komga）";

        string host = _library.Prefs.KosyncServerUrl;
        if (Uri.TryCreate(host, UriKind.Absolute, out var uri) && !string.IsNullOrEmpty(uri.Host))
            host = uri.Host;

        if (LastSynced is null) return $"已开启（{host}）· 待同步";
        var delta = DateTimeOffset.Now - LastSynced.Value;
        string ago = delta.TotalMinutes < 1 ? "刚刚同步"
            : delta.TotalHours < 1 ? $"{(int)delta.TotalMinutes} 分钟前同步"
            : delta.TotalDays < 1 ? $"今天 {LastSynced.Value.LocalDateTime:HH:mm} 同步"
            : $"{LastSynced.Value.LocalDateTime:M/d HH:mm} 同步";
        return $"{host} · {ago}";
    }

    public (string SourceName, string ServerUrl)? SuggestServerFromOpds()
    {
        foreach (var src in _library.RemoteLibraries.GetSources())
        {
            if (!string.Equals(src.Kind, "opds", StringComparison.OrdinalIgnoreCase)) continue;
            string? inferred = YuyueCoreMethods.KosyncInferServerFromOpds(src.Url);
            if (!string.IsNullOrWhiteSpace(inferred))
                return (src.Name, inferred);
        }
        return null;
    }

    public async Task<string> TestConnectionAsync(
        string serverUrl,
        string username,
        string password,
        string? deviceName = null,
        KosyncMatchMode? matchMode = null,
        HttpClient? httpClient = null)
    {
        string normalized = YuyueCoreMethods.KosyncNormalizeServerUrl(serverUrl);
        var cfg = BuildConfig(normalized, username, password, deviceName, matchMode);
        var req = YuyueCoreMethods.KosyncBuildAuthRequest(cfg);
        await ExecuteAsync(req, httpClient ?? s_http).ConfigureAwait(false);
        return normalized;
    }

    public void OnForeground()
    {
        if (!IsEnabled || State == SyncStateKind.Syncing) return;
        if (LastSynced is DateTimeOffset last && DateTimeOffset.Now - last < ForegroundMinInterval) return;
        _ = Task.Run(() => SyncAllAsync(force: false));
    }

    public void PushIfDirty()
    {
        if (!IsEnabled) return;
        _ = Task.Run(() => SyncAllAsync(force: false));
    }

    public void PullBookAsync(string bookId)
    {
        if (!IsEnabled || string.IsNullOrWhiteSpace(bookId)) return;
        _ = Task.Run(async () =>
        {
            try
            {
                var cfg = BuildConfig();
                bool applied = await PullOneAsync(_library.Core, cfg, bookId, s_http).ConfigureAwait(false);
                if (applied)
                {
                    ProgressChanged?.Invoke();
                }
            }
            catch { }
        });
    }

    public void PushBookAsync(string bookId)
    {
        if (!IsEnabled || string.IsNullOrWhiteSpace(bookId)) return;
        _ = Task.Run(async () =>
        {
            try
            {
                var cfg = BuildConfig();
                bool pushed = await PushOneAsync(_library.Core, cfg, bookId, force: false, s_http).ConfigureAwait(false);
                if (pushed)
                {
                    LastSynced = DateTimeOffset.Now;
                    _library.Prefs.KosyncLastSyncedUnixMs = LastSynced.Value.ToUnixTimeMilliseconds();
                    _library.SavePrefs();
                    StatusChanged?.Invoke();
                }
            }
            catch { }
        });
    }

    public async Task<int> SyncAllAsync(bool force = false, HttpClient? httpClient = null)
    {
        if (!IsEnabled) return 0;
        if (!await _gate.WaitAsync(0).ConfigureAwait(false))
        {
            lock (_pendingLock)
            {
                _pendingRun = true;
                if (force) _pendingForce = true;
            }
            return 0;
        }

        int totalApplied = 0;
        try
        {
            bool runForce = force;
            while (true)
            {
                if (!IsEnabled) break;
                State = SyncStateKind.Syncing;
                LastError = null;
                StatusChanged?.Invoke();

                try
                {
                    var cfg = BuildConfig();
                    int applied = await SyncBatchAsync(_library.Core, cfg, runForce, httpClient ?? s_http).ConfigureAwait(false);
                    totalApplied += applied;
                    LastSynced = DateTimeOffset.Now;
                    _library.Prefs.KosyncLastSyncedUnixMs = LastSynced.Value.ToUnixTimeMilliseconds();
                    _library.SavePrefs();
                    State = SyncStateKind.Idle;
                    StatusChanged?.Invoke();
                    if (applied > 0)
                    {
                        ProgressChanged?.Invoke();
                    }
                }
                catch (Exception ex)
                {
                    State = SyncStateKind.Failed;
                    LastError = FormatError(ex);
                    StatusChanged?.Invoke();
                }

                lock (_pendingLock)
                {
                    if (_pendingRun && IsEnabled)
                    {
                        runForce = _pendingForce;
                        _pendingRun = false;
                        _pendingForce = false;
                    }
                    else
                    {
                        break;
                    }
                }
            }
        }
        finally
        {
            _gate.Release();
        }
        return totalApplied;
    }

    internal static HttpRequestMessage BuildRequest(KosyncRequest spec)
    {
        var req = new HttpRequestMessage(new HttpMethod(spec.Method), spec.Url);
        foreach (var h in spec.Headers)
        {
            if (spec.Body is not null && string.Equals(h.Name, "Content-Type", StringComparison.OrdinalIgnoreCase))
                continue;
            req.Headers.TryAddWithoutValidation(h.Name, h.Value);
        }
        if (spec.Body is not null)
        {
            req.Content = new StringContent(spec.Body, Encoding.UTF8, "application/json");
        }
        return req;
    }

    internal static async Task<string> ExecuteAsync(KosyncRequest spec, HttpClient http)
    {
        using var req = BuildRequest(spec);
        using var res = await http.SendAsync(req).ConfigureAwait(false);
        string text = await res.Content.ReadAsStringAsync().ConfigureAwait(false);
        if (!res.IsSuccessStatusCode)
        {
            int status = (int)res.StatusCode;
            var kind = YuyueCoreMethods.KosyncClassifyHttpError((ushort)Math.Clamp(status, 0, ushort.MaxValue), text);
            throw new KosyncHttpException(status, kind);
        }
        return text;
    }

    internal static async Task<bool> PullOneAsync(YuyueCore core, KosyncConfig config, string bookId, HttpClient http)
    {
        string? doc = core.KosyncBookHash(bookId, config.MatchMode);
        if (string.IsNullOrEmpty(doc)) return false;

        var req = YuyueCoreMethods.KosyncBuildGetRequest(config, doc);
        string text;
        try
        {
            text = await ExecuteAsync(req, http).ConfigureAwait(false);
        }
        catch (KosyncHttpException ex) when (ex.Kind == KosyncErrorKind.NotFound)
        {
            return false;
        }
        var remote = YuyueCoreMethods.KosyncParseProgressResponse(text);
        if (remote is null) return false;
        var outcome = core.KosyncApplyPull(bookId, remote);
        return outcome.Status == KosyncPullStatus.Applied;
    }

    internal static async Task<bool> PushOneAsync(YuyueCore core, KosyncConfig config, string bookId, bool force, HttpClient http)
    {
        var payload = core.KosyncPreparePush(bookId, config.MatchMode, config.DeviceName, force);
        if (payload is null) return false;

        var req = YuyueCoreMethods.KosyncBuildPutRequest(config, payload);
        string text;
        try
        {
            text = await ExecuteAsync(req, http).ConfigureAwait(false);
        }
        catch (KosyncHttpException ex) when (ex.Kind == KosyncErrorKind.NotFound)
        {
            return false;
        }
        long serverTs = 0;
        try { serverTs = YuyueCoreMethods.KosyncParsePutResponse(text) ?? 0; } catch { }
        core.KosyncMarkPushed(bookId, payload.Document, payload.Section, payload.Sentence, serverTs);
        return true;
    }

    internal static async Task<int> SyncBatchAsync(YuyueCore core, KosyncConfig config, bool force, HttpClient http)
    {
        var candidates = core.KosyncSyncCandidates(BatchCandidateLimit);
        int applied = 0;
        foreach (var bookId in candidates)
        {
            try
            {
                if (await PullOneAsync(core, config, bookId, http).ConfigureAwait(false))
                    applied++;
                await PushOneAsync(core, config, bookId, force, http).ConfigureAwait(false);
            }
            catch (KosyncHttpException ex) when (
                ex.Kind is KosyncErrorKind.Unauthorized
                    or KosyncErrorKind.Forbidden
                    or KosyncErrorKind.RateLimited
                    or KosyncErrorKind.PreconditionFailed)
            {
                throw;
            }
            catch (KosyncHttpException)
            {
                continue;
            }
        }
        return applied;
    }

    public static string FormatError(Exception ex)
    {
        if (ex is KosyncHttpException httpEx)
        {
            return httpEx.Kind switch
            {
                KosyncErrorKind.Unauthorized => "用户名或密码（API 密钥）有误（HTTP 401）",
                KosyncErrorKind.Forbidden => "该账号未开启 KOReader 进度同步权限（HTTP 403）",
                KosyncErrorKind.NotFound => "未找到同步接口，请检查地址路径（如 /api/v1/koreader 或 /koreader）",
                KosyncErrorKind.PreconditionFailed => "服务端拒绝了同步协议版本（HTTP 412）",
                KosyncErrorKind.RateLimited => "请求过于频繁，请稍后再试（HTTP 429）",
                KosyncErrorKind.ServerError => $"同步服务器内部错误（HTTP {httpEx.StatusCode}），请稍后重试",
                _ => $"同步服务器返回错误（HTTP {httpEx.StatusCode}）",
            };
        }
        if (ex is TaskCanceledException)
            return "连接同步服务器超时";
        if (ex is HttpRequestException)
            return "无法连接同步服务器，请检查地址与网络";
        return ex.Message;
    }
}
