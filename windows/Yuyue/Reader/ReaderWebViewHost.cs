using System.Runtime.InteropServices.WindowsRuntime;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Web.WebView2.Core;
using Windows.Foundation;
using Windows.Storage.Streams;
using Yuyue.Core;

namespace Yuyue.Reader;

public sealed class WebView2InitException : InvalidOperationException
{
    public bool IsMissingRuntime { get; }
    public string? RuntimeVersion { get; }
    public string? DiagnosticDetail { get; }

    public WebView2InitException(
        string message,
        bool isMissingRuntime = false,
        string? runtimeVersion = null,
        Exception? innerException = null,
        string? diagnosticDetail = null)
        : base(message, innerException)
    {
        IsMissingRuntime = isMissingRuntime;
        RuntimeVersion = runtimeVersion;
        DiagnosticDetail = diagnosticDetail;
    }
}

/// <summary>
/// Hosts the shared TypeScript reader bundle inside WinUI 3's <see cref="WebView2"/>.
/// Serves <c>https://yuyue.test/app/*</c> from bundled reader assets and
/// <c>https://yuyue.test/book/*</c> directly from <see cref="YuyueCore.Serve"/> (zero temp files).
/// <c>.test</c> is a reserved TLD. <c>yuyue.local</c> triggered a ~2s mDNS wait before
/// the WebView requested <c>reader.css</c>/<c>reader.js</c> on every chapter navigation.
/// Shares one prewarmed <see cref="CoreWebView2Environment"/> across all reader &amp; dictionary WebViews.
/// </summary>
public sealed class ReaderWebViewHost : IDisposable
{
    public const string Origin = "https://yuyue.test";
    public const string WebView2DownloadUrl = "https://go.microsoft.com/fwlink/p/?LinkId=2124703";

    private static readonly object EnvLock = new();
    private static Task<CoreWebView2Environment>? _sharedEnvTask;
    private static readonly Dictionary<string, string> s_userDataDirOverrides = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Registers an explicit WebView2 <c>UserDataFolder</c> for a given library <paramref name="dataDir"/>
    /// (used in portable mode so browser runtime cache lives in <c>%TEMP%</c> instead of the portable folder).
    /// </summary>
    public static void RegisterUserDataDir(string dataDir, string userDataDir)
    {
        if (string.IsNullOrWhiteSpace(dataDir) || string.IsNullOrWhiteSpace(userDataDir)) return;
        lock (EnvLock)
        {
            s_userDataDirOverrides[dataDir] = userDataDir;
        }
    }

    internal static string ResolvePrimaryUserDataDir(string dataDir)
    {
        lock (EnvLock)
        {
            if (s_userDataDirOverrides.TryGetValue(dataDir, out var custom) && !string.IsNullOrWhiteSpace(custom))
                return custom;
        }
        return Path.Combine(dataDir, "webview2");
    }
    private static string? _sharedEnvBaseDataDir;
    private static string? _sharedEnvUserDataDir;

    internal static string? ActiveSharedUserDataDir
    {
        get { lock (EnvLock) return _sharedEnvUserDataDir; }
    }

    internal static bool HasCachedSharedEnvironment
    {
        get { lock (EnvLock) return _sharedEnvTask is not null; }
    }

    public static bool IsWebView2RuntimeAvailable(out string? version)
    {
        try
        {
            string v = CoreWebView2Environment.GetAvailableBrowserVersionString();
            version = string.IsNullOrWhiteSpace(v) ? null : v;
            return version is not null;
        }
        catch
        {
            version = null;
            return false;
        }
    }

    private static bool IsReusableEnvTask(Task<CoreWebView2Environment>? task, string? cachedBaseDir, string dataDir)
    {
        if (task is null) return false;
        if (!string.Equals(cachedBaseDir, dataDir, StringComparison.OrdinalIgnoreCase)) return false;
        if (task.IsFaulted || task.IsCanceled) return false;
        if (task.IsCompletedSuccessfully && task.Result is null) return false;
        return true;
    }

    private static Task<CoreWebView2Environment> CreateEnvironmentCoreAsync(string userDataDir)
    {
        Directory.CreateDirectory(userDataDir);
        var options = new CoreWebView2EnvironmentOptions();
        return CoreWebView2Environment.CreateWithOptionsAsync("", userDataDir, options).AsTask();
    }

    public static Task<CoreWebView2Environment> GetSharedEnvironmentAsync(string dataDir)
    {
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            throw new InvalidOperationException("CoreWebView2Environment must be created on the UI (STA) thread.");

        lock (EnvLock)
        {
            if (IsReusableEnvTask(_sharedEnvTask, _sharedEnvBaseDataDir, dataDir))
                return _sharedEnvTask!;

            string userDataDir = ResolvePrimaryUserDataDir(dataDir);
            var task = CreateEnvironmentCoreAsync(userDataDir);
            _sharedEnvBaseDataDir = dataDir;
            _sharedEnvUserDataDir = userDataDir;
            _sharedEnvTask = task;
            return task;
        }
    }

    public static void InvalidateSharedEnvironment(Task<CoreWebView2Environment>? onlyIfMatches = null)
    {
        lock (EnvLock)
        {
            if (onlyIfMatches is not null && !ReferenceEquals(_sharedEnvTask, onlyIfMatches))
                return;
            _sharedEnvTask = null;
            _sharedEnvBaseDataDir = null;
            _sharedEnvUserDataDir = null;
        }
    }

    private static void CacheWorkingEnvironment(string baseDataDir, string userDataDir, Task<CoreWebView2Environment> envTask)
    {
        lock (EnvLock)
        {
            _sharedEnvBaseDataDir = baseDataDir;
            _sharedEnvUserDataDir = userDataDir;
            _sharedEnvTask = envTask;
        }
    }

    public static void PrewarmAsync(string dataDir)
    {
        // CoreWebView2Environment is UI/STA-thread affine. CreateWithOptionsAsync already launches
        // the browser out-of-proc asynchronously, so invoking it on an MTA threadpool thread via
        // Task.Run poisoned the shared environment and caused EnsureCoreWebView2Async on the UI
        // thread to fail silently with CoreWebView2 == null.
        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            return;
        if (!IsWebView2RuntimeAvailable(out _))
            return;
        _ = PrewarmOnStaAsync(dataDir);
    }

    private static async Task PrewarmOnStaAsync(string dataDir)
    {
        try { await GetSharedEnvironmentAsync(dataDir); }
        catch { }
    }

    internal static bool IsAsciiPath(string path)
    {
        foreach (char ch in path)
        {
            if (ch > 0x7F) return false;
        }
        return true;
    }

    internal static IReadOnlyList<string> BuildFallbackUserDataDirs(
        string dataDir,
        string? commonAppData = null,
        string? tempDir = null,
        int? processId = null)
    {
        string primary = ResolvePrimaryUserDataDir(dataDir);
        var results = new List<string>(2);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { primary };

        if (!IsAsciiPath(primary))
        {
            string common = commonAppData ?? Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
            if (!string.IsNullOrWhiteSpace(common) && IsAsciiPath(common))
            {
                byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(dataDir.ToLowerInvariant()));
                string tag = Convert.ToHexString(hash)[..10].ToLowerInvariant();
                string asciiFallback = Path.Combine(common, "Yuyue", $"wv2-{tag}");
                if (seen.Add(asciiFallback))
                    results.Add(asciiFallback);
            }
        }

        string tmp = tempDir ?? Path.GetTempPath();
        if (!string.IsNullOrWhiteSpace(tmp))
        {
            int pid = processId ?? Environment.ProcessId;
            string tempFallback = Path.Combine(tmp, $"Yuyue-wv2-{pid}");
            if (seen.Add(tempFallback))
                results.Add(tempFallback);
        }

        return results;
    }

    internal static bool IsMissingRuntimeException(Exception? ex)
    {
        for (var cur = ex; cur is not null; cur = cur.InnerException)
        {
            if (cur is FileNotFoundException) return true;
            if (cur.HResult is unchecked((int)0x80070002) or unchecked((int)0x80040154)) return true;
        }
        return false;
    }

    internal static string FormatInitFailureDetail(Exception? ex, string? runtimeVersion)
    {
        if (ex is null)
        {
            return string.IsNullOrWhiteSpace(runtimeVersion)
                ? "阅读组件未完成初始化"
                : $"阅读组件未完成初始化 (WebView2 {runtimeVersion})";
        }
        string hr = $"0x{ex.HResult:X8}";
        string msg = string.IsNullOrWhiteSpace(ex.Message) ? ex.GetType().Name : ex.Message.Trim();
        return msg.Contains(hr, StringComparison.OrdinalIgnoreCase)
            ? msg
            : $"{msg} ({hr})";
    }

    private static async Task<(CoreWebView2? Core, Exception? InitEx)> TryEnsureCoreWebView2Async(
        WebView2 webView,
        CoreWebView2Environment? env)
    {
        Exception? captured = null;
        TypedEventHandler<WebView2, CoreWebView2InitializedEventArgs> onInit = (_, args) =>
        {
            if (args.Exception is not null)
                captured = args.Exception;
        };

        webView.CoreWebView2Initialized += onInit;
        try
        {
            if (env is not null)
                await webView.EnsureCoreWebView2Async(env);
            else
                await webView.EnsureCoreWebView2Async();
        }
        catch (Exception ex)
        {
            captured ??= ex;
        }
        finally
        {
            webView.CoreWebView2Initialized -= onInit;
        }

        return (webView.CoreWebView2, captured);
    }

    /// <summary>
    /// Initializes <paramref name="webView"/> on the UI (STA) thread and guarantees a non-null
    /// <see cref="CoreWebView2"/>. WinUI 3's <c>WebView2.EnsureCoreWebView2Async</c> catches
    /// <c>winrt::hresult_error</c> internally, fires <c>CoreWebView2Initialized</c> with
    /// <c>args.Exception</c>, and returns normally with <c>CoreWebView2 == null</c>; this helper
    /// captures that real failure, recovers across stale/locked/non-ASCII user-data folders, and
    /// surfaces an actionable <see cref="WebView2InitException"/> instead of a NullReferenceException.
    /// </summary>
    public static async Task<CoreWebView2> EnsureInitializedCoreWebView2Async(WebView2 webView, string dataDir)
    {
        if (webView.CoreWebView2 is { } existing)
        {
            RegisterCoreBrowserProcess(existing);
            return existing;
        }

        if (Thread.CurrentThread.GetApartmentState() != ApartmentState.STA)
            throw new InvalidOperationException("WebView2 must be initialized on the UI (STA) thread.");

        if (!IsWebView2RuntimeAvailable(out string? runtimeVersion))
        {
            throw new WebView2InitException(
                L10n.Tr("未检测到系统阅读组件（WebView2），安装后即可显示正文",
                        "Microsoft Edge WebView2 Runtime is missing. Install it to display book text."),
                isMissingRuntime: true);
        }

        Exception? lastEx = null;
        Task<CoreWebView2Environment>? attemptedTask = null;
        bool reusedExistingTask;
        lock (EnvLock)
        {
            reusedExistingTask = IsReusableEnvTask(_sharedEnvTask, _sharedEnvBaseDataDir, dataDir);
        }

        // Attempt 1: Shared STA environment
        try
        {
            attemptedTask = GetSharedEnvironmentAsync(dataDir);
            var env = await attemptedTask;
            if (env is not null)
            {
                var (core, initEx) = await TryEnsureCoreWebView2Async(webView, env);
                if (core is not null)
                {
                    RegisterCoreBrowserProcess(core);
                    return core;
                }
                lastEx = initEx;
            }
        }
        catch (Exception ex)
        {
            lastEx = ex;
        }

        InvalidateSharedEnvironment(attemptedTask);

        // Attempt 1b: If Attempt 1 reused a cached environment (e.g. browser process exited), retry once fresh
        if (reusedExistingTask)
        {
            try
            {
                attemptedTask = GetSharedEnvironmentAsync(dataDir);
                var freshEnv = await attemptedTask;
                if (freshEnv is not null)
                {
                    var (core, initEx) = await TryEnsureCoreWebView2Async(webView, freshEnv);
                    if (core is not null)
                    {
                        RegisterCoreBrowserProcess(core);
                        return core;
                    }
                    lastEx = initEx ?? lastEx;
                }
            }
            catch (Exception ex)
            {
                lastEx = ex;
            }
            InvalidateSharedEnvironment(attemptedTask);
        }

        // Attempt 2: Fallback writable user data folders (locked, corrupted, or non-ASCII paths)
        foreach (string fallbackDir in BuildFallbackUserDataDirs(dataDir))
        {
            try
            {
                Directory.CreateDirectory(fallbackDir);
            }
            catch
            {
                continue;
            }

            try
            {
                var fbTask = CreateEnvironmentCoreAsync(fallbackDir);
                var fbEnv = await fbTask;
                if (fbEnv is not null)
                {
                    var (core, initEx) = await TryEnsureCoreWebView2Async(webView, fbEnv);
                    if (core is not null)
                    {
                        CacheWorkingEnvironment(dataDir, fallbackDir, fbTask);
                        RegisterCoreBrowserProcess(core);
                        return core;
                    }
                    lastEx = initEx ?? lastEx;
                }
            }
            catch (Exception ex)
            {
                lastEx = ex;
            }
        }

        // Attempt 3 (last resort): WinUI 3 default environment. Must run last because WebView2.cpp
        // leaves m_creationInProgressAsync set if CreateDefaultCoreEnvironment() fails.
        {
            var (core, initEx) = await TryEnsureCoreWebView2Async(webView, null);
            if (core is not null)
            {
                RegisterCoreBrowserProcess(core);
                return core;
            }
            lastEx = initEx ?? lastEx;
        }

        if (IsMissingRuntimeException(lastEx) || !IsWebView2RuntimeAvailable(out runtimeVersion))
        {
            throw new WebView2InitException(
                L10n.Tr("未检测到可用的系统阅读组件（Microsoft Edge WebView2），安装或修复后即可显示正文",
                        "Microsoft Edge WebView2 Runtime is unavailable. Install or repair it to display book text."),
                isMissingRuntime: true,
                runtimeVersion: runtimeVersion,
                innerException: lastEx,
                diagnosticDetail: FormatInitFailureDetail(lastEx, runtimeVersion));
        }

        throw new WebView2InitException(
            L10n.Tr("阅读页面加载失败，请点击「重试」或重启语阅",
                    "Failed to load reading page. Click Retry or restart Yuyue."),
            isMissingRuntime: false,
            runtimeVersion: runtimeVersion,
            innerException: lastEx,
            diagnosticDetail: FormatInitFailureDetail(lastEx, runtimeVersion));
    }

    private static void RegisterCoreBrowserProcess(CoreWebView2 core)
    {
        try { WebView2VirtualDesktopGuard.RegisterBrowserProcessId(core.BrowserProcessId); } catch { }
    }

    private readonly WebView2 _webView;
    private readonly LibraryService _library;
    private readonly Func<PageGeometry> _geometryProvider;
    private readonly string _readerAssetsDir;

    private bool _initialized;
    private long _generation;
    private readonly Dictionary<long, TaskCompletionSource<bool>> _paintWaiters = new();
    private long _paintWaitSeq;

    public WebView2 WebView => _webView;
    public bool IsInitialized => _initialized;
    public long Generation => _generation;

    public event Action<ReaderMessage>? MessageReceived;

    /// <summary>Milliseconds spent building the last section HTML (core Serve + wrappers).</summary>
    public static long LastSectionHtmlMs { get; private set; }

    /// <summary>Resource + boot trace for the most recent <see cref="LoadSection"/>.</summary>
    public static string LastNavigationTrace { get; private set; } = "";

    private static readonly System.Text.StringBuilder NavigationTrace = new();
    private static readonly System.Diagnostics.Stopwatch NavigationWatch = new();
    private static readonly object NavTraceLock = new();

    private static void ResetNavTrace()
    {
        lock (NavTraceLock)
        {
            NavigationTrace.Clear();
            LastNavigationTrace = "";
            LastSectionHtmlMs = 0;
            NavigationWatch.Restart();
        }
    }

    private static void TraceNav(string line)
    {
        lock (NavTraceLock)
        {
            if (NavigationTrace.Length > 4000) return;
            NavigationTrace.Append(NavigationWatch.ElapsedMilliseconds).Append(' ').AppendLine(line);
            LastNavigationTrace = NavigationTrace.ToString();
        }
    }

    public ReaderWebViewHost(WebView2 webView, LibraryService library, Func<PageGeometry> geometryProvider)
    {
        _webView = webView;
        _library = library;
        _geometryProvider = geometryProvider;
        _readerAssetsDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Reader");
    }

    public async Task InitializeAsync()
    {
        if (_initialized) return;

        var core = await EnsureInitializedCoreWebView2Async(_webView, _library.DataDir);
        if (core.Settings is { } settings)
        {
            settings.AreDefaultContextMenusEnabled = false;
            settings.AreBrowserAcceleratorKeysEnabled = false;
            settings.IsStatusBarEnabled = false;
            settings.IsZoomControlEnabled = false;
            settings.IsBuiltInErrorPageEnabled = false;
#if DEBUG
            settings.AreDevToolsEnabled = true;
#else
            settings.AreDevToolsEnabled = false;
#endif
        }

        // Intercept every source kind (document, script, stylesheet, iframe, …). The
        // Document-only filter still left subresource requests to do a host lookup first.
        core.AddWebResourceRequestedFilter($"{Origin}/*", CoreWebView2WebResourceContext.All);
        core.WebResourceRequested += OnWebResourceRequested;
        core.WebMessageReceived += OnWebMessageReceived;
        core.NewWindowRequested += OnNewWindowRequested;

        // Windows desktop ergonomics + reliable keyboard interception when WebView2 holds focus:
        // 1. Mouse wheel turns pages in paginated mode; Ctrl+Wheel zooms font size.
        // 2. Right-click forwards coordinates so WinUI 3 shows a native context MenuFlyout.
        // 3. Reader navigation/shortcut keys are forwarded to WinUI before Chromium swallows them.
        await core.AddScriptToExecuteOnDocumentCreatedAsync(@"
            (() => {
                let lastWheel = 0;
                if (window.top !== window) return;
                window.addEventListener('pointerdown', () => { window.__yyWinPointerDown = true; }, true);
                for (const name of ['pointerup', 'pointercancel', 'blur'])
                    window.addEventListener(name, () => { window.__yyWinPointerDown = false; }, true);
                window.addEventListener('wheel', (e) => {
                    if (e.ctrlKey) {
                        e.preventDefault();
                        window.chrome?.webview?.postMessage({ type: 'wheel', deltaY: e.deltaY, ctrl: true });
                        return;
                    }
                    if (Math.abs(e.deltaY) < Math.abs(e.deltaX) || e.deltaY === 0) return;
                    if (document.documentElement.dataset.yyMode !== 'scrolled') {
                        e.preventDefault();
                        const now = performance.now();
                        if (now - lastWheel < 200) return;
                        lastWheel = now;
                        window.chrome?.webview?.postMessage({ type: 'wheel', deltaY: e.deltaY, ctrl: false });
                        return;
                    }
                }, { passive: false });
                window.addEventListener('contextmenu', (e) => {
                    if (e.defaultPrevented) return;
                    e.preventDefault();
                    if (!window.yy) {
                        window.chrome?.webview?.postMessage({ type: 'winContext', x: e.clientX, y: e.clientY });
                    }
                });
                window.addEventListener('keydown', (e) => {
                    const tag = (document.activeElement && document.activeElement.tagName) || '';
                    if (tag === 'INPUT' || tag === 'TEXTAREA') return;
                    const ctrl = e.ctrlKey || e.metaKey;
                    const alt = e.altKey;
                    const shift = e.shiftKey;
                    const k = e.key;
                    const c = e.code || '';
                    if (k === 'Control' || k === 'Shift' || k === 'Alt' || k === 'Meta') return;
                    if (ctrl && !alt && !shift && ['c','C','a','A','v','V','x','X'].includes(k)) return;
                    const isFunctionKey = /^F([1-9]|1[0-2])$/.test(k);
                    const isNavKey = !ctrl && !alt && (
                        ['ArrowLeft','ArrowRight','ArrowUp','ArrowDown','PageUp','PageDown','Home','End',' ','Escape','Delete','Backspace'].includes(k) ||
                        c === 'Space' || k.length === 1
                    );
                    if (ctrl || alt || isFunctionKey || isNavKey) {
                        if (ctrl || alt || isFunctionKey || k !== 'h' && k !== 'H') {
                            e.preventDefault();
                            e.stopPropagation();
                        }
                        window.chrome?.webview?.postMessage({ type: 'winKey', key: k, code: c, ctrl, shift, alt });
                    }
                }, true);
                window.__yyWinTurnSeq = 0;
                window.__yyScrollProgress = () => {
                    const ch = document.getElementById('yy-continuous-chapter');
                    const start = ch ? ch.offsetTop : 0;
                    const end = ch ? start + ch.offsetHeight : (document.scrollingElement ? document.scrollingElement.scrollHeight : 0);
                    const max = end - start - window.innerHeight;
                    const raw = max > 0 ? Math.max(0, Math.min(1, (window.pageYOffset - start) / max)) : 0;
                    return Math.round(raw * 1000) / 1000;
                };
                let liveScrollRaf = 0;
                let lastLivePage = -1;
                let lastLiveProgress = -1;
                const emitLiveProgress = () => {
                    liveScrollRaf = 0;
                    if (!window.yy || !document.documentElement.hasAttribute('data-yy-ready')) return;
                    const seq = window.__yyWinTurnSeq || 0;
                    if (document.documentElement.dataset.yyMode === 'scrolled') {
                        lastLivePage = -1;
                        const progress = window.__yyScrollProgress();
                        if (progress !== lastLiveProgress) {
                            lastLiveProgress = progress;
                            window.chrome?.webview?.postMessage({ type: 'winScroll', progress, seq });
                        }
                        return;
                    }
                    lastLiveProgress = -1;
                    const page = window.yy.currentPage();
                    if (typeof page === 'number' && page >= 0 && page !== lastLivePage) {
                        lastLivePage = page;
                        window.chrome?.webview?.postMessage({ type: 'winPage', page, seq });
                    }
                };
                window.addEventListener('scroll', () => {
                    if (!liveScrollRaf) liveScrollRaf = requestAnimationFrame(emitLiveProgress);
                }, { passive: true });
                let bottomHot = false;
                const setBottomHot = (next) => {
                    if (next === bottomHot) return;
                    bottomHot = next;
                    window.chrome?.webview?.postMessage({ type: 'winEdgeHover', bottom: next });
                };
                const isInteractiveEdgeTarget = (target) => {
                    if (!(target instanceof Element)) return false;
                    return !!target.closest('a, .yy-noteref, .yy-mark, .yy-gloss, button, [role=""button""]');
                };
                window.addEventListener('pointermove', (e) => {
                    if (e.pointerType === 'touch') return;
                    const nearBottom = e.buttons === 0
                        && (window.innerHeight - e.clientY) <= 22
                        && !isInteractiveEdgeTarget(e.target);
                    setBottomHot(nearBottom);
                }, { passive: true });
                document.addEventListener('pointerleave', () => setBottomHot(false), { passive: true });
                window.addEventListener('blur', () => setBottomHot(false));
            })();
        ");

        _initialized = true;
    }

    public int LayoutGeneration { get; private set; }
    public string? LastSectionLoadError { get; private set; }

    public void LoadSection(string bookId, uint section)
    {
        if (!_initialized || _webView.CoreWebView2 is null) return;
        _generation++;
        LayoutGeneration = 0;
        LastSectionLoadError = null;
        CompleteAllPaintWaiters();
        ResetNavTrace();
        TraceNav($"navigate book/{bookId}/s/{section}");
        _webView.CoreWebView2.Navigate($"{Origin}/book/{bookId}/s/{section}.html?g={_generation}");
    }

    public void ClearBlank()
    {
        if (!_initialized || _webView.CoreWebView2 is null) return;
        _generation++;
        CompleteAllPaintWaiters();
        _webView.CoreWebView2.Navigate("about:blank");
    }

    public Task<string> CallAsync(string script)
    {
        if (!_initialized || _webView.CoreWebView2 is null) return Task.FromResult("null");
        return _webView.CoreWebView2.ExecuteScriptAsync(script).AsTask();
    }

    /// <summary>
    /// Waits for <paramref name="frames"/> real Chromium <c>requestAnimationFrame</c> ticks via
    /// <c>postMessage</c> so layout/scroll updates are committed to the compositor before capturing
    /// a preview bitmap. (<c>CoreWebView2.ExecuteScriptAsync</c> does NOT await JS Promises.)
    /// </summary>
    public async Task WaitForPaintAsync(int frames = 2, int timeoutMs = 150)
    {
        if (!_initialized || _webView.CoreWebView2 is null) return;
        long id = Interlocked.Increment(ref _paintWaitSeq);
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_paintWaiters) _paintWaiters[id] = tcs;
        try
        {
            int n = Math.Clamp(frames, 1, 4);
            string script =
                $"(() => {{ let n = {n}; const step = () => {{ if (--n <= 0) window.chrome?.webview?.postMessage({{ type: '__yy_paint', id: {id} }}); else requestAnimationFrame(step); }}; requestAnimationFrame(step); }})();";
            await _webView.CoreWebView2.ExecuteScriptAsync(script).AsTask();
            await Task.WhenAny(tcs.Task, Task.Delay(timeoutMs));
        }
        catch { }
        finally
        {
            lock (_paintWaiters) _paintWaiters.Remove(id);
        }
    }

    private void CompleteAllPaintWaiters()
    {
        List<TaskCompletionSource<bool>>? pending = null;
        lock (_paintWaiters)
        {
            if (_paintWaiters.Count > 0)
            {
                pending = new List<TaskCompletionSource<bool>>(_paintWaiters.Values);
                _paintWaiters.Clear();
            }
        }
        if (pending is not null)
        {
            foreach (var tcs in pending) tcs.TrySetResult(false);
        }
    }

    public Task ApplySettingsAsync(object settingsPayload)
    {
        var json = JsonSerializer.Serialize(settingsPayload, ReaderMessage.JsonOptions);
        return CallAsync($"window.yy && window.yy.applySettings({json});");
    }

    private const string ClearReaderSelectionScript = "window.yy.clearSelection(); window.yy.setLooking(null, null);";

    public async Task<TurnPageResult> TurnPageAsync(bool forward, bool animated, bool silent = false)
    {
        string method = forward ? "nextPage" : "prevPage";
        string animJs = animated ? "true" : "false";
        var result = await CallAsync($@"(() => {{
            if (!window.yy) return null;
            {(silent ? $"if (!({AutoPageWeb.CanTurn})) return null;" : ClearReaderSelectionScript)}
            const ok = window.yy.{method}({animJs});
            if (!ok) return {{ moved: false }};
            const seq = (window.__yyWinTurnSeq = (window.__yyWinTurnSeq || 0) + 1);
            const scrolled = document.documentElement.dataset.yyMode === 'scrolled';
            return {{
                moved: true,
                page: window.yy.currentPage(),
                progress: scrolled && !{animJs} && typeof window.__yyScrollProgress === 'function' ? window.__yyScrollProgress() : null,
                seq
            }};
        }})();");
        return TurnPageResult.Parse(result);
    }

    public async Task<long> ScrollToPageAsync(int page, bool animated = false)
    {
        var raw = await CallAsync($@"(() => {{
            if (!window.yy) return 0;
            window.yy.scrollToPage({page}, {(animated ? "true" : "false")});
            return (window.__yyWinTurnSeq = (window.__yyWinTurnSeq || 0) + 1);
        }})();");
        return long.TryParse(raw.Trim(), out long seq) && seq > 0 ? seq : 0;
    }

    public Task SetContinuousNeighborsAsync(IReadOnlyList<uint>? previous, IReadOnlyList<uint>? next)
    {
        static string Urls(IReadOnlyList<uint>? sections)
        {
            if (sections is null || sections.Count == 0) return "null";
            return "[" + string.Join(",", sections.Select(n => $"'{n}.html?yy-preview=1'")) + "]";
        }
        return CallAsync($"window.yy?.setContinuousNeighbors({Urls(previous)}, {Urls(next)})");
    }

    public Task ScrollToStartOfSectionAsync() => ScrollToSectionEdgeAsync(atEnd: false);

    public Task ScrollToSectionEdgeAsync(bool atEnd, int? carry = null)
    {
        string offset = carry?.ToString(System.Globalization.CultureInfo.InvariantCulture) ?? "undefined";
        return CallAsync($"window.yy?.scrollToSectionEdge('{(atEnd ? "end" : "start")}', {offset})");
    }

    public Task ClearTransientOverlaysAsync() =>
        CallAsync(@"(() => {
            if (!window.yy) return;
            window.yy.setActive(null);
            window.yy.setHits(null);
            window.yy.clearSelection();
            window.yy.setSource(null);
            window.yy.setFlag(null);
        })();");

    public Task ScrollToSentenceAsync(int sentence, bool animated = false, string? align = null)
    {
        string opts = align is "top" or "third" ? $", {{ align: '{align}' }}" : "";
        return CallAsync($"window.yy && window.yy.scrollToSentence({sentence}, {(animated ? "true" : "false")}{opts});");
    }

    public async Task<bool> ScrollToAnchorAsync(string anchor, bool animated = false, string? align = null)
    {
        var escaped = JsonSerializer.Serialize(anchor);
        string opts = align is "top" or "third" ? $", {{ align: '{align}' }}" : "";
        var result = await CallAsync($"window.yy ? window.yy.scrollToAnchor({escaped}, {(animated ? "true" : "false")}{opts}) : -1;");
        return double.TryParse(result, System.Globalization.CultureInfo.InvariantCulture, out double offset) && offset >= 0;
    }

    public async Task<int?> CurrentSentenceAsync()
    {
        var raw = await CallAsync("window.yy ? window.yy.currentSentence() : null");
        return int.TryParse(raw, out int sentence) ? sentence : null;
    }

    public async Task<int> CurrentPageAsync()
    {
        var raw = await CallAsync("window.yy ? window.yy.currentPage() : 0");
        return int.TryParse(raw.Trim(), out int p) ? p : 0;
    }

    public Task SetActiveAsync(int? sentence, int durationMs = 0, int elapsedMs = 0, bool playing = true, int[]? words = null)
    {
        if (sentence is null)
            return CallAsync("window.yy && window.yy.setActive(null);");
        string wordsPart = words is { Length: >= 4 } ? $", words: {JsonSerializer.Serialize(words)}" : "";
        return CallAsync($"window.yy && window.yy.setActive({sentence.Value}, {{ durationMs: {durationMs}, elapsedMs: {elapsedMs}, playing: {(playing ? "true" : "false")}{wordsPart} }});");
    }

    public Task SetPlayingAsync(bool playing) =>
        CallAsync($"window.yy && window.yy.setPlaying({(playing ? "true" : "false")});");

    public Task SetStepModeAsync(bool on) =>
        CallAsync($"window.yy && window.yy.setStepMode({(on ? "true" : "false")});");

    public Task SetUiAsync(string ui)
    {
        var escaped = JsonSerializer.Serialize(ui == "en" ? "en" : ui == "zh-Hant" ? "zh-Hant" : "zh");
        return CallAsync($"window.yy && window.yy.setUi({escaped});");
    }

    public Task SetChapterSummaryAsync(bool enabled, string? text, bool loading, bool collapsed, string? error)
    {
        var payload = JsonSerializer.Serialize(new
        {
            enabled,
            text,
            loading,
            collapsed,
            error,
        });
        return CallAsync($"window.yy && window.yy.setChapterSummary({payload});");
    }

    public Task SetSourceAsync(int? sentence)
    {
        if (sentence is null) return CallAsync("window.yy && window.yy.setSource(null);");
        return CallAsync($"window.yy && window.yy.setSource({sentence.Value});");
    }

    public Task SetSourceSpanAsync(TextSpan? span)
    {
        if (span is null) return CallAsync("window.yy && window.yy.setSourceSpan(null, null);");
        return CallAsync($"window.yy && window.yy.setSourceSpan({{ s: {span.Start.Sentence}, o: {span.Start.Offset} }}, {{ s: {span.End.Sentence}, o: {span.End.Offset} }});");
    }

    public Task SetFlagAsync(int? first, int? last = null)
    {
        if (first is null) return CallAsync("window.yy && window.yy.setFlag(null);");
        return last is int l
            ? CallAsync($"window.yy && window.yy.setFlag({first.Value}, {l});")
            : CallAsync($"window.yy && window.yy.setFlag({first.Value});");
    }

    public Task SetUnreadAsync(IEnumerable<int>? sentences, string? tag = null)
    {
        if (sentences is null) return CallAsync("window.yy && window.yy.setUnread(null);");
        var list = sentences.ToArray();
        if (list.Length == 0) return CallAsync("window.yy && window.yy.setUnread(null);");
        var json = JsonSerializer.Serialize(list);
        var tagJs = tag is null ? "null" : JsonSerializer.Serialize(tag);
        return CallAsync($"window.yy && window.yy.setUnread({json}, {tagJs});");
    }

    public Task SetBubblesAsync(IEnumerable<BubbleLine>? lines)
    {
        if (lines is null)
            return CallAsync("window.yy && window.yy.setBubbles(null);");

        var payload = lines.Select(b => new
        {
            first = b.First,
            last = b.Last,
            start = b.Start,
            end = b.End,
            who = b.Who,
            avatar = b.Avatar,
            color = b.Color,
            right = b.Right,
            utteranceKind = b.UtteranceKind switch
            {
                UtteranceKind.InnerThought => "inner_thought",
                UtteranceKind.SystemAnnounce => "system_announce",
                _ => "dialogue",
            },
            kindLabel = b.UtteranceKind == UtteranceKind.InnerThought ? L10n.Tr("心里想", "Thought") : null,
        });
        var json = JsonSerializer.Serialize(payload);
        return CallAsync($"window.yy && window.yy.setBubbles({json});");
    }

    public Task SetMarksAsync(IEnumerable<Mark> marks)
    {
        var list = marks.Select(m => new
        {
            id = m.Id,
            start = new { s = m.Start.Sentence, o = m.Start.Offset },
            end = new { s = m.End.Sentence, o = m.End.Offset },
            style = m.Style.ToString().ToLowerInvariant(),
            note = !string.IsNullOrWhiteSpace(m.Note),
        });
        var json = JsonSerializer.Serialize(list);
        return CallAsync($"window.yy && window.yy.setMarks({json});");
    }

    public Task SetActiveMarkAsync(string? markId, bool pulse = false)
    {
        if (string.IsNullOrEmpty(markId))
            return CallAsync("window.yy && window.yy.setActiveMark(null);");
        var q = JsonSerializer.Serialize(markId);
        return CallAsync($"window.yy && window.yy.setActiveMark({q}, {(pulse ? "true" : "false")});");
    }

    public Task ExpandMarkToSentenceAsync(string markId)
    {
        var q = JsonSerializer.Serialize(markId);
        return CallAsync($"window.yy && window.yy.expandMarkToSentence({q});");
    }

    internal static string SerializeColorLayersJson(IEnumerable<SectionColorLayer>? layers)
    {
        if (layers is null) return "[]";

        var list = layers.Select(l => new
        {
            id = l.RuleId,
            lightColor = l.LightColor,
            darkColor = l.DarkColor,
            lightBg = l.LightBg,
            darkBg = l.DarkBg,
            style = l.Style.ToString().ToLowerInvariant(),
            priority = l.Priority,
            spans = l.Spans.Select(s => new
            {
                start = new { s = s.StartSentence, o = s.StartOffset },
                end = new { s = s.EndSentence, o = s.EndOffset },
            }),
        });
        return JsonSerializer.Serialize(list);
    }

    public Task SetColorLayersAsync(IEnumerable<SectionColorLayer>? layers)
    {
        var json = SerializeColorLayersJson(layers);
        return CallAsync($"window.yy && window.yy.setColorLayers({json});");
    }

    public Task SetHitsAsync(string? query, int? sentence = null, int? nth = null)
    {
        if (string.IsNullOrEmpty(query))
            return CallAsync("window.yy && window.yy.setHits(null);");
        var q = JsonSerializer.Serialize(query);
        var cur = sentence is int s && nth is int n ? $"{{ s: {s}, nth: {n} }}" : "null";
        return CallAsync($"window.yy && window.yy.setHits({q}, {cur});");
    }

    public Task ClearReaderSelectionAsync() =>
        CallAsync($"if (window.yy) {{ {ClearReaderSelectionScript} }}");

    public Task SelectRangeAsync(ReaderPoint start, ReaderPoint end) =>
        CallAsync($"window.yy && window.yy.select({{ s: {start.S}, o: {start.O} }}, {{ s: {end.S}, o: {end.O} }});");

    public async Task<ReaderRect?> MarkRectAsync(string id)
    {
        try
        {
            var escaped = JsonSerializer.Serialize(id);
            var raw = await CallAsync($"window.yy ? JSON.stringify(window.yy.markRect({escaped})) : 'null'");
            string? unescaped = JsonSerializer.Deserialize<string>(raw);
            if (string.IsNullOrWhiteSpace(unescaped) || unescaped == "null") return null;
            return JsonSerializer.Deserialize<ReaderRect>(unescaped, ReaderMessage.JsonOptions);
        }
        catch { return null; }
    }

    public Task SetLookupAsync(bool on, bool? translate = null, bool? translationLookup = null)
    {
        bool tr = translate ?? on;
        bool trLookup = translationLookup ?? on;
        return CallAsync($"window.yy && window.yy.setLookup({(on ? "true" : "false")}, {(tr ? "true" : "false")}, {(trLookup ? "true" : "false")});");
    }

    public Task SetVocabAsync(IEnumerable<string> words)
    {
        var json = JsonSerializer.Serialize(words);
        return CallAsync($"window.yy && window.yy.setVocab({json});");
    }

    public Task SetGlossesAsync(IEnumerable<Gloss> glosses)
    {
        var list = glosses.Select(g => new { form = g.Form, gloss = g.GlossValue });
        var json = JsonSerializer.Serialize(list);
        return CallAsync($"window.yy && window.yy.setGlosses({json});");
    }

    public Task SetLookingAsync(ReaderPoint? start, ReaderPoint? end)
    {
        if (start is null || end is null)
            return CallAsync("window.yy && window.yy.setLooking(null, null);");
        string sTr = start.Tr is int st ? $", tr: {st}" : "";
        string eTr = end.Tr is int et ? $", tr: {et}" : "";
        return CallAsync($"window.yy && window.yy.setLooking({{ s: {start.S}, o: {start.O}{sTr} }}, {{ s: {end.S}, o: {end.O}{eTr} }});");
    }

    public sealed record ForeignParagraphDto(int first, int last, string text);

    public async Task<IReadOnlyList<ForeignParagraphDto>> GetForeignParagraphsAsync()
    {
        try
        {
            var raw = await CallAsync("window.yy ? JSON.stringify(window.yy.paragraphs()) : '[]'");
            string? unescaped = JsonSerializer.Deserialize<string>(raw);
            if (string.IsNullOrWhiteSpace(unescaped)) return Array.Empty<ForeignParagraphDto>();
            return JsonSerializer.Deserialize<ForeignParagraphDto[]>(unescaped) ?? Array.Empty<ForeignParagraphDto>();
        }
        catch
        {
            return Array.Empty<ForeignParagraphDto>();
        }
    }

    public Task SetTranslationsAsync(IEnumerable<(int Last, string Text)>? items, bool only = false, string? lang = null)
    {
        // reader/src/main.ts already runs relayout() inside setTranslations; no extra applySettings needed.
        if (items is null)
            return CallAsync("window.yy && window.yy.setTranslations(null);");
        string htmlLang = string.IsNullOrWhiteSpace(lang) || string.Equals(lang, "zh-baihua", StringComparison.OrdinalIgnoreCase)
            ? "zh-Hans"
            : lang.Trim();
        var list = items.Select(x => new { last = x.Last, text = x.Text, lang = htmlLang });
        var json = JsonSerializer.Serialize(list);
        return CallAsync($"window.yy && window.yy.setTranslations({json}, {(only ? "true" : "false")});");
    }

    /// <summary>Switches already-rendered translations between bilingual and translation-only without re-sending them.</summary>
    public Task SetTranslationOnlyAsync(bool only) =>
        CallAsync($"window.yy && window.yy.setTranslationOnly && window.yy.setTranslationOnly({(only ? "true" : "false")});");

    /// <summary>
    /// Captures the currently visible WebView2 page into an in-memory <see cref="BitmapImage"/>
    /// for GPU-composited Cover/Curl page-turn overlays (zero disk I/O).
    /// </summary>
    public async Task<BitmapImage?> CapturePreviewBitmapAsync()
    {
        if (!_initialized || _webView.CoreWebView2 is null) return null;
        try
        {
            using var mem = new InMemoryRandomAccessStream();
            await _webView.CoreWebView2.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, mem);
            if (mem.Size == 0) return null;
            mem.Seek(0);
            var bmp = new BitmapImage();
            await bmp.SetSourceAsync(mem);
            return bmp;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Saves a PNG snapshot of the currently rendered page for instant-open preview (TECH.md §3).
    /// </summary>
    public async Task CapturePreviewPngAsync(string filePath)
    {
        if (!_initialized || _webView.CoreWebView2 is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(filePath)!);
            using var mem = new InMemoryRandomAccessStream();
            await _webView.CoreWebView2.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, mem);
            if (mem.Size == 0) return;
            mem.Seek(0);
            var bytes = new byte[mem.Size];
            await mem.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None);
            string tmp = filePath + ".tmp";
            await File.WriteAllBytesAsync(tmp, bytes);
            File.Move(tmp, filePath, overwrite: true);
        }
        catch { }
    }

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (long Ticks, byte[] Bytes)> s_appAssetCache = new(StringComparer.OrdinalIgnoreCase);
    private static readonly object s_woff2CacheLock = new();
    private static string? s_woff2CacheDir;
    private static long s_woff2CacheTicks = -1;
    private static string s_woff2CacheStyle = "";

    private async void OnWebResourceRequested(CoreWebView2 sender, CoreWebView2WebResourceRequestedEventArgs args)
    {
        if (!Uri.TryCreate(args.Request.Uri, UriKind.Absolute, out var uri)) return;
        var path = uri.AbsolutePath;
        var env = sender.Environment;
        var reqSw = System.Diagnostics.Stopwatch.StartNew();

        // 1. Reader bundle (/app/reader.js, /app/reader.css)
        if (path.StartsWith("/app/", StringComparison.Ordinal))
        {
            var rel = path["/app/".Length..];
            if (!ReaderAssetPath.TryResolve(_readerAssetsDir, rel, out var full)) { args.Response = NotFound(env); return; }
            var deferral = args.GetDeferral();
            try
            {
                var info = new FileInfo(full);
                if (info.Exists)
                {
                    long ticks = info.LastWriteTimeUtc.Ticks;
                    byte[] bytes;
                    if (s_appAssetCache.TryGetValue(full, out var hit) && hit.Ticks == ticks)
                    {
                        bytes = hit.Bytes;
                    }
                    else
                    {
                        bytes = await File.ReadAllBytesAsync(full);
                        s_appAssetCache[full] = (ticks, bytes);
                    }
                    var mime = rel.EndsWith(".js", StringComparison.OrdinalIgnoreCase)
                        ? "text/javascript; charset=utf-8"
                        : rel.EndsWith(".css", StringComparison.OrdinalIgnoreCase)
                            ? "text/css; charset=utf-8"
                            : "application/octet-stream";
                    args.Response = await FromBytesAsync(env, bytes, mime, cacheable: true);
                    TraceNav($"app {path} {reqSw.ElapsedMilliseconds}ms");
                    return;
                }
                args.Response = NotFound(env);
                TraceNav($"app-miss {path} {reqSw.ElapsedMilliseconds}ms");
            }
            catch
            {
                args.Response = NotFound(env);
            }
            finally { deferral.Complete(); }
            return;
        }

        // 2. Downloaded custom fonts (/fonts/<file>)
        if (path.StartsWith("/fonts/", StringComparison.Ordinal))
        {
            string rel;
            try { rel = Uri.UnescapeDataString(path["/fonts/".Length..]); }
            catch { args.Response = NotFound(env); return; }
            if (!YuyueCoreMethods.SafeLeafName(rel) || !ReaderAssetPath.TryResolve(_library.FontsDir, rel, out var full))
            {
                args.Response = NotFound(env);
                return;
            }
            var deferral = args.GetDeferral();
            try
            {
                if (File.Exists(full))
                {
                    var mime = rel.EndsWith(".woff2", StringComparison.OrdinalIgnoreCase)
                        ? "font/woff2"
                        : rel.EndsWith(".otf", StringComparison.OrdinalIgnoreCase)
                            ? "font/otf"
                            : rel.EndsWith(".ttc", StringComparison.OrdinalIgnoreCase)
                                ? "font/collection"
                                : "font/ttf";
                    byte[] bytes = await File.ReadAllBytesAsync(full);
                    args.Response = await FromBytesAsync(env, bytes, mime, cacheable: true);
                    TraceNav($"font {path} {reqSw.ElapsedMilliseconds}ms");
                    return;
                }
                args.Response = NotFound(env);
                TraceNav($"font-miss {path} {reqSw.ElapsedMilliseconds}ms");
            }
            catch
            {
                args.Response = NotFound(env);
            }
            finally { deferral.Complete(); }
            return;
        }

        // 2b. Custom paper background images (/papers/<file>)
        if (path.StartsWith("/papers/", StringComparison.Ordinal))
        {
            var deferral = args.GetDeferral();
            try
            {
                var geometry = _geometryProvider();
                var served = await Task.Run(() => _library.Serve(path, geometry));
                if (served is Served.File file && File.Exists(file.Path))
                {
                    byte[] bytes = await File.ReadAllBytesAsync(file.Path);
                    args.Response = await FromBytesAsync(env, bytes, file.Mime, cacheable: true);
                    return;
                }
                args.Response = NotFound(env);
            }
            catch
            {
                args.Response = NotFound(env);
            }
            finally { deferral.Complete(); }
            return;
        }

        // 3. Book section HTML & embedded resources (/book/<id>/s/<n>.html, /book/<id>/r/<path>)
        if (path.StartsWith("/book/", StringComparison.Ordinal))
        {
            var deferral = args.GetDeferral();
            bool isPreview = uri.Query.Contains("yy-preview=1", StringComparison.Ordinal);
            try
            {
                var geometry = _geometryProvider();
                var htmlSw = System.Diagnostics.Stopwatch.StartNew();
                if (TryParseSectionRequest(path, out string reqBookId, out uint reqSection))
                {
                    string rawHtml = await Task.Run(() => _library.SectionDocument(reqBookId, reqSection, geometry));
                    if (!isPreview) LastSectionLoadError = null;
                    string body = BuildSectionHtml(path, rawHtml);
                    args.Response = await FromBytesAsync(env, Encoding.UTF8.GetBytes(body), "text/html; charset=utf-8");
                    LastSectionHtmlMs = htmlSw.ElapsedMilliseconds;
                    TraceNav($"html {path} serve={LastSectionHtmlMs}ms total={reqSw.ElapsedMilliseconds}ms");
                    return;
                }
                var served = await Task.Run(() => _library.Serve(path, geometry));
                switch (served)
                {
                    case Served.Html html:
                        if (!isPreview) LastSectionLoadError = null;
                        string body = BuildSectionHtml(path, html.Body);
                        args.Response = await FromBytesAsync(env, Encoding.UTF8.GetBytes(body), "text/html; charset=utf-8");
                        LastSectionHtmlMs = htmlSw.ElapsedMilliseconds;
                        TraceNav($"html {path} serve={LastSectionHtmlMs}ms total={reqSw.ElapsedMilliseconds}ms");
                        break;
                    case Served.File file:
                        args.Response = await FromBytesAsync(env, await File.ReadAllBytesAsync(file.Path), file.Mime, cacheable: true);
                        break;
                    case Served.Bytes bytes:
                        args.Response = await FromBytesAsync(env, bytes.Data, bytes.Mime, cacheable: true);
                        break;
                    default:
                        args.Response = NotFound(env);
                        break;
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"[Reader WebView] {path}: {ex.Message}");
                if (!isPreview && TryParseSectionRequest(path, out _, out _))
                    LastSectionLoadError = FormatSectionLoadError(ex);
                args.Response = NotFound(env);
            }
            finally { deferral.Complete(); }
            return;
        }

        args.Response = NotFound(env);
    }

    private static bool TryParseSectionRequest(string path, out string bookId, out uint section)
    {
        bookId = "";
        section = 0;
        const string prefix = "/book/";
        const string marker = "/s/";
        const string suffix = ".html";
        if (!path.StartsWith(prefix, StringComparison.Ordinal) || !path.EndsWith(suffix, StringComparison.Ordinal))
            return false;
        int sep = path.IndexOf(marker, prefix.Length, StringComparison.Ordinal);
        if (sep <= prefix.Length) return false;
        string id = path[prefix.Length..sep];
        if (id.Contains('/')) return false;
        int numStart = sep + marker.Length;
        int numLen = path.Length - suffix.Length - numStart;
        if (numLen <= 0) return false;
        string numStr = path.Substring(numStart, numLen);
        if (numStr.Contains('/') || !uint.TryParse(numStr, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out uint parsed))
            return false;
        bookId = id;
        section = parsed;
        return true;
    }

    private static string FormatSectionLoadError(Exception ex) =>
        UserErrorFormatter.Format(ex, "无法读取此书，文件可能已损坏");

    private string BuildSectionHtml(string path, string body)
    {
        body = InjectWoff2FontFaces(body);

        if (_library.Prefs.GlobalEinkMode)
        {
            body = PaperAppearance.ApplyToHtml(body, "eink", null, null);
            int start = body.IndexOf("<html ", StringComparison.Ordinal);
            if (start >= 0)
            {
                int end = body.IndexOf('>', start);
                if (end > start)
                {
                    string tag = body[start..end];
                    tag = Regex.Replace(tag, @" data-yy-eink=""[^""]*""", "");
                    tag = Regex.Replace(tag, @" data-yy-eink-gray=""[^""]*""", "");
                    string grayVal = _library.Prefs.GlobalEinkGray ? "1" : "0";
                    tag += $@" data-yy-eink=""1"" data-yy-eink-gray=""{grayVal}""";
                    body = body[..start] + tag + body[end..];
                }
            }
            return body;
        }

        if (_library.Prefs.PaperFollowAppearance)
        {
            var segs = path.Split('/', StringSplitOptions.RemoveEmptyEntries);
            string? bookId = segs.Length >= 2 ? Uri.UnescapeDataString(segs[1]) : null;
            try
            {
                var rs = (bookId is not null ? _library.GetBookReaderSettings(bookId) : null)
                    ?? _library.GetReaderSettings();
                var resolved = PaperAppearance.Resolve(_library, rs);
                if (resolved != PaperAppearance.Raw(_library, rs))
                    body = PaperAppearance.ApplyToHtml(body, resolved, _library);
            }
            catch { }
        }

        return body;
    }

    private string InjectWoff2FontFaces(string body)
    {
        try
        {
            string fontsDir = _library.FontsDir;
            string styleTag;
            lock (s_woff2CacheLock)
            {
                long dirTicks = Directory.Exists(fontsDir) ? Directory.GetLastWriteTimeUtc(fontsDir).Ticks : -1;
                if (dirTicks < 0)
                {
                    s_woff2CacheDir = fontsDir;
                    s_woff2CacheTicks = -1;
                    s_woff2CacheStyle = "";
                    return body;
                }
                if (string.Equals(s_woff2CacheDir, fontsDir, StringComparison.OrdinalIgnoreCase) && s_woff2CacheTicks == dirTicks)
                {
                    styleTag = s_woff2CacheStyle;
                }
                else
                {
                    StringBuilder? css = null;
                    foreach (string full in Directory.EnumerateFiles(fontsDir, "*.woff2"))
                    {
                        string name = Path.GetFileName(full);
                        if (string.IsNullOrEmpty(name) || name.StartsWith('.') || name.Contains('"') || name.Contains('\''))
                            continue;
                        var clean = new StringBuilder(name.Length);
                        foreach (char ch in name)
                        {
                            if (ch is not ('"' or '\\' or '<' or '>' or ';' or '{' or '}'))
                                clean.Append(ch);
                        }
                        css ??= new StringBuilder();
                        css.Append($"@font-face{{font-family:\"yy-file:{clean}\";src:url(\"/fonts/{Uri.EscapeDataString(name)}\");font-display:swap}}");
                    }
                    styleTag = css is not null ? $"<style>{css}</style>\n" : "";
                    s_woff2CacheDir = fontsDir;
                    s_woff2CacheTicks = dirTicks;
                    s_woff2CacheStyle = styleTag;
                }
            }
            if (!string.IsNullOrEmpty(styleTag))
            {
                int headEnd = body.IndexOf("</head>", StringComparison.OrdinalIgnoreCase);
                if (headEnd >= 0)
                    body = body.Insert(headEnd, styleTag);
            }
        }
        catch { }
        return body;
    }

    private static async Task<CoreWebView2WebResourceResponse> FromBytesAsync(CoreWebView2Environment env, byte[] bytes, string contentType, bool cacheable = false)
    {
        var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(bytes);
            await writer.StoreAsync().AsTask();
            writer.DetachStream();
        }
        stream.Seek(0);
        var cache = cacheable ? "private, max-age=3600" : "no-store";
        return env.CreateWebResourceResponse(stream, 200, "OK", $"Content-Type: {contentType}\r\nCache-Control: {cache}");
    }

    private static CoreWebView2WebResourceResponse NotFound(CoreWebView2Environment env) =>
        env.CreateWebResourceResponse(null, 404, "Not Found", "Content-Type: text/plain");

    private void OnWebMessageReceived(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        // Guard against stale messages from a previous navigation generation
        if (Uri.TryCreate(args.Source, UriKind.Absolute, out var srcUri))
        {
            var q = srcUri.Query;
            int gIdx = q.IndexOf("g=", StringComparison.Ordinal);
            if (gIdx >= 0 && long.TryParse(q[(gIdx + 2)..].Split('&')[0], out long msgGen) && msgGen != _generation)
                return;
        }

        if (args.WebMessageAsJson is string rawJson && rawJson.Contains("\"__yy_paint\"", StringComparison.Ordinal))
        {
            try
            {
                using var doc = JsonDocument.Parse(rawJson);
                if (doc.RootElement.TryGetProperty("id", out var idProp) && idProp.TryGetInt64(out long paintId))
                {
                    TaskCompletionSource<bool>? waiter;
                    lock (_paintWaiters) _paintWaiters.Remove(paintId, out waiter);
                    waiter?.TrySetResult(true);
                    return;
                }
            }
            catch { }
        }

        var msg = ReaderMessage.Parse(args.WebMessageAsJson);
        if (msg is null) return;
        if (msg.Type is "ready" or "layout" && msg.LayoutGeneration is int lg)
            LayoutGeneration = lg;
        if (msg.Type == "log")
        {
            System.Diagnostics.Debug.WriteLine($"[ReaderJS/{msg.Level}] {msg.Message}");
            if (msg.Message is string bootMsg && bootMsg.StartsWith("boot ", StringComparison.Ordinal))
                TraceNav("js " + bootMsg);
            return;
        }
        MessageReceived?.Invoke(msg);
    }

    private static void OnNewWindowRequested(CoreWebView2 sender, CoreWebView2NewWindowRequestedEventArgs args)
    {
        args.Handled = true;
    }

    public void Dispose()
    {
        if (_initialized && _webView.CoreWebView2 is not null)
        {
            try
            {
                _webView.CoreWebView2.WebResourceRequested -= OnWebResourceRequested;
                _webView.CoreWebView2.WebMessageReceived -= OnWebMessageReceived;
                _webView.CoreWebView2.NewWindowRequested -= OnNewWindowRequested;
            }
            catch { }
        }
        _initialized = false;
        CompleteAllPaintWaiters();
        try { _webView.Close(); } catch { }
    }
}
