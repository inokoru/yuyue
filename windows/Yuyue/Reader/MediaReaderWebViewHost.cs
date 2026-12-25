using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Windows.Storage.Streams;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// Unified WinUI 3 <see cref="WebView2"/> host powering both Audiobook and Podcast Paper Reader surfaces.
/// Reuses <see cref="ReaderWebViewHost.EnsureInitializedCoreWebView2Async"/>, obeys
/// <see cref="WebView2VirtualDesktopGuard"/> virtual-desktop cloaking, serves bundled <c>/app/*</c>,
/// <c>/media/*</c>, <c>/fonts/*</c>, and <c>/papers/*</c> directly from memory/core, and supports
/// zero-flash incremental DOM patching (<c>data-yy-dirty="1"</c> + <c>yy.relayout()</c>), live playback
/// highlighting, smart scroll-detach, highlights, vocabulary lookup, search, and bilingual translation.
/// </summary>
public sealed class MediaReaderWebViewHost : IDisposable
{
    public const string Origin = ReaderWebViewHost.Origin;

    private static readonly ConcurrentDictionary<string, (long Ticks, byte[] Bytes)> s_appAssetCache = new(StringComparer.OrdinalIgnoreCase);

    private readonly WebView2 _webView;
    private readonly LibraryService _library;
    private readonly string _readerAssetsDir;
    private readonly double _topInset;
    private readonly double _bottomInset;

    private bool _initialized;
    private bool _initializing;
    private Task? _initTask;
    private bool _disposed;
    private bool _hostWindowHidden;
    private bool _tabHidden;

    private long _generation;
    private string? _loadedDocKey;
    private IReadOnlyList<MediaReaderLine> _loadedLines = [];
    private MediaReaderDocument? _document;
    private string _cachedHtml = "";
    private double _lastViewportWidth = 760.0;
    private double _sideMargin = 48.0;

    private bool _audioFocus;
    private bool _cleanFillers;
    private bool _blindBlur;

    private (int? Index, double ElapsedMs, double DurationMs, bool Playing)? _pendingPlayback;
    private DateTime _suppressDetachUntilUtc = DateTime.MinValue;
    private int? _lastAutoScrolledIndex;
    private IReadOnlyList<MediaReaderMark> _currentMarks = [];
    private string? _activeSearchQuery;
    private (int Sentence, int Nth)? _activeSearchHit;

    private bool _bilingualActive;
    private bool _isTranslating;
    private CancellationTokenSource? _translateCts;
    private readonly Dictionary<string, List<(int Last, string Text, string Lang)>> _translationCache = new(StringComparer.Ordinal);

    public WebView2 WebView => _webView;
    public bool IsInitialized => _initialized;
    public bool IsReady { get; private set; }
    public MediaReaderDocument? Document => _document;
    public int? ActiveIndex { get; private set; }
    public bool IsPlaying { get; private set; }
    public int VisibleSentence { get; private set; }
    public double ScrollProgress { get; private set; }
    public bool IsUserDetached { get; private set; }
    public MediaDetachDirection DetachDirection { get; private set; } = MediaDetachDirection.Above;
    public bool IsBilingualActive => _bilingualActive;
    public bool IsTranslating => _isTranslating;

    public bool AudioFocus => _audioFocus;
    public bool CleanFillers => _cleanFillers;
    public bool BlindBlur => _blindBlur;

    public event Action? Ready;
    public event Action? DetachStateChanged;
    public event Action<ReaderMessage>? SelectionChanged;
    public event Action<int>? SentenceTapped;
    public event Action<int, double?, double?>? SentenceDoubleTapped;
    public event Action<string, double, double>? MarkTapped;
    public event Action<ReaderWord>? WordTapped;
    public event Action<bool>? MarkDraggingChanged;
    public event Action<ReaderMessage>? MarkRangeUpdated;
    public event Action<ReaderMessage>? KeyForwarded;
    public event Action<double>? CtrlWheelZoom;
    public event Action? TranslationStateChanged;
    public event Action<string>? StatusNotice;

    public MediaReaderWebViewHost(
        LibraryService library,
        double topInset = 24.0,
        double bottomInset = 96.0,
        bool audioFocus = false,
        bool cleanFillers = false,
        bool blindBlur = false)
    {
        _library = library;
        _topInset = topInset;
        _bottomInset = bottomInset;
        _audioFocus = audioFocus;
        _cleanFillers = cleanFillers;
        _blindBlur = blindBlur;
        _readerAssetsDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Reader");
        _webView = new WebView2
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            DefaultBackgroundColor = ResolveInitialBackgroundColor(),
        };
    }

    public void SetHostWindowHidden(bool hidden)
    {
        if (_disposed || _hostWindowHidden == hidden) return;
        _hostWindowHidden = hidden;
        ApplyWebViewVisibility();
    }

    public void SetTabHidden(bool hidden)
    {
        if (_disposed || _tabHidden == hidden) return;
        _tabHidden = hidden;
        ApplyWebViewVisibility();
    }

    private void ApplyWebViewVisibility()
    {
        if (_disposed) return;
        bool shouldHide = _hostWindowHidden || _tabHidden;
        var target = shouldHide ? Visibility.Collapsed : Visibility.Visible;
        if (_webView.Visibility != target)
            _webView.Visibility = target;
        try { WebView2VirtualDesktopGuard.SyncBrowserProcessShields(); } catch { }
    }

    public Task EnsureInitializedAsync()
    {
        if (_disposed) return Task.CompletedTask;
        if (_initialized) return Task.CompletedTask;
        if (_initTask is not null && !_initTask.IsFaulted && !_initTask.IsCanceled)
            return _initTask;
        _initTask = InitializeCoreAsync();
        return _initTask;
    }

    private async Task InitializeCoreAsync()
    {
        if (_initialized || _initializing || _disposed) return;
        _initializing = true;
        try
        {
            var core = await ReaderWebViewHost.EnsureInitializedCoreWebView2Async(_webView, _library.DataDir);
            if (_disposed) return;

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

            core.AddWebResourceRequestedFilter($"{Origin}/*", CoreWebView2WebResourceContext.All);
            core.WebResourceRequested += OnWebResourceRequested;
            core.WebMessageReceived += OnWebMessageReceived;
            core.NewWindowRequested += OnNewWindowRequested;

            await core.AddScriptToExecuteOnDocumentCreatedAsync(@"
                (() => {
                    if (window.top !== window) return;
                    let scrollNotifyTick = 0;
                    window.addEventListener('wheel', (e) => {
                        if (e.ctrlKey) {
                            e.preventDefault();
                            window.chrome?.webview?.postMessage({ type: 'wheel', deltaY: e.deltaY, ctrl: true });
                            return;
                        }
                        if (Math.abs(e.deltaY) >= 4) {
                            const now = performance.now();
                            if (now - scrollNotifyTick > 120) {
                                scrollNotifyTick = now;
                                window.chrome?.webview?.postMessage({ type: 'winUserScroll' });
                            }
                        }
                    }, { passive: false });
                    window.addEventListener('contextmenu', (e) => {
                        if (e.defaultPrevented) return;
                        e.preventDefault();
                    });
                    window.addEventListener('keydown', (e) => {
                        const tag = (document.activeElement && document.activeElement.tagName) || '';
                        if (tag === 'INPUT' || tag === 'TEXTAREA') return;
                        const ctrl = e.ctrlKey || e.metaKey;
                        const alt = e.altKey;
                        const shift = e.shiftKey;
                        const k = e.key;
                        const c = e.code || '';
                        if (ctrl && (k === 'c' || k === 'C' || k === 'a' || k === 'A')) return;
                        const isCtrlShortcut = ctrl && (
                            ['f','F','g','G','b','B','=','+','-','_','0'].includes(k)
                        );
                        const isNavKey = !ctrl && !alt && (
                            [' ','Escape','ArrowLeft','ArrowRight','ArrowUp','ArrowDown','1','2','3','4','Delete','Backspace','h','H','i','I','[',']'].includes(k) ||
                            c === 'Space'
                        );
                        if (isCtrlShortcut || isNavKey) {
                            e.preventDefault();
                            e.stopPropagation();
                            window.chrome?.webview?.postMessage({ type: 'winKey', key: k, code: c, ctrl, shift, alt });
                        }
                    }, true);
                })();
            ");

            _initialized = true;
            ApplyWebViewVisibility();
            try { WebView2VirtualDesktopGuard.SyncBrowserProcessShields(); } catch { }

            if (_document is { } pendingDoc)
            {
                await NavigateDocumentLockedAsync(pendingDoc);
            }
        }
        finally
        {
            _initializing = false;
        }
    }

    public async Task SyncDocumentAsync(MediaReaderDocument doc, double viewportWidth = 760.0)
    {
        if (_disposed) return;
        if (viewportWidth > 100.0) _lastViewportWidth = viewportWidth;
        _document = doc;

        var rs = SafeReaderSettings();
        double fontSize = rs?.FontSize ?? 18.0;
        double bodyWidth = rs?.BodyWidth ?? 0.5;
        double computedMargin = MediaReaderHTMLBuilder.ComputeSideMargin(_lastViewportWidth, fontSize, bodyWidth, doc.Kind);
        bool marginChanged = Math.Abs(computedMargin - _sideMargin) >= 4.0;
        _sideMargin = computedMargin;

        if (!_initialized)
        {
            _loadedDocKey = null;
            await EnsureInitializedAsync();
            return;
        }

        if (!string.Equals(_loadedDocKey, doc.DocKey, StringComparison.Ordinal))
        {
            await NavigateDocumentLockedAsync(doc);
            return;
        }

        if (!LinesEqual(_loadedLines, doc.Lines))
        {
            _loadedLines = doc.Lines;
            string newBody = MediaReaderHTMLBuilder.BuildBodyInnerHtml(doc);
            if (IsReady)
            {
                await PatchBodyInPlaceAsync(newBody);
            }
            else
            {
                _cachedHtml = BuildFullHtml(doc);
            }
        }
        else if (marginChanged && IsReady)
        {
            await SyncAppearanceAsync();
        }
    }

    private async Task NavigateDocumentLockedAsync(MediaReaderDocument doc)
    {
        if (_disposed || !_initialized || _webView.CoreWebView2 is null) return;
        _loadedDocKey = doc.DocKey;
        _loadedLines = doc.Lines;
        IsReady = false;
        IsUserDetached = false;
        _lastAutoScrolledIndex = null;
        _generation++;
        _cachedHtml = BuildFullHtml(doc);
        UpdateWebViewBackground();

        string safeKey = Uri.EscapeDataString(doc.DocKey);
        _webView.CoreWebView2.Navigate($"{Origin}/media/{safeKey}.html?g={_generation}");
        await Task.CompletedTask;
    }

    public void UpdateViewportWidth(double width)
    {
        if (_disposed || width <= 100.0 || _document is null) return;
        _lastViewportWidth = width;
        var rs = SafeReaderSettings();
        double next = MediaReaderHTMLBuilder.ComputeSideMargin(width, rs?.FontSize ?? 18.0, rs?.BodyWidth ?? 0.5, _document.Kind);
        if (Math.Abs(next - _sideMargin) < 2.0) return;
        _sideMargin = next;
        if (IsReady)
        {
            _ = ApplySettingsAsync(new { margin = _sideMargin });
        }
    }

    private async Task PatchBodyInPlaceAsync(string innerHtml)
    {
        if (_disposed || !IsReady) return;
        string jsonHtml = JsonSerializer.Serialize(innerHtml);
        string script = $@"(() => {{
            const main = document.getElementById('yy-content');
            if (main) {{
                main.innerHTML = {jsonHtml};
                main.setAttribute('data-yy-dirty', '1');
                if (window.yy) yy.relayout();
            }}
        }})();";
        await CallAsync(script);
        await SyncMarksToWebViewAsync();
        if (_pendingPlayback is { } p)
            await PushPlaybackToWebViewAsync(p.Index, p.ElapsedMs, p.DurationMs, p.Playing);
        if (!string.IsNullOrEmpty(_activeSearchQuery))
            await SetHitsAsync(_activeSearchQuery, _activeSearchHit?.Sentence, _activeSearchHit?.Nth);
    }

    public void SetAudioFocus(bool on)
    {
        if (_audioFocus == on) return;
        _audioFocus = on;
        _ = SyncRootFlagAsync("data-yy-audio-focus", on);
    }

    public void SetCleanFillers(bool on)
    {
        if (_cleanFillers == on) return;
        _cleanFillers = on;
        _ = SyncRootFlagAsync("data-yy-clean-fillers", on);
    }

    public void SetBlindBlur(bool on)
    {
        if (_blindBlur == on) return;
        _blindBlur = on;
        _ = SyncRootFlagAsync("data-yy-blind", on);
    }

    public async Task SyncAppearanceAsync()
    {
        if (_disposed) return;
        UpdateWebViewBackground();
        var rs = SafeReaderSettings();
        if (rs is null) return;
        if (_document is not null)
            _sideMargin = MediaReaderHTMLBuilder.ComputeSideMargin(_lastViewportWidth, rs.FontSize, rs.BodyWidth, _document.Kind);
        if (!IsReady) return;

        await SyncFontsToWebViewAsync();

        var resolved = PaperAppearance.Resolve(_library, rs);
        Paper effectivePreset = resolved.Preset;
        string? paperStyle = null;
        string? texture = null;
        string? bgImage = null;
        string? bgImageMode = null;
        double? bgImageOpacity = null;
        if (resolved.Custom is { } cp)
        {
            try
            {
                effectivePreset = YuyueCoreMethods.PaperColors(cp).Preset;
                paperStyle = YuyueCoreMethods.PaperStyle(cp);
                texture = cp.Texture == PaperTexture.None ? null : cp.Texture.ToString().ToLowerInvariant();
                bgImage = _library.PaperImageUrl(cp);
                if (!string.IsNullOrEmpty(bgImage))
                {
                    bgImageMode = PaperAppearance.PaperImageModeCss(cp.BgImageMode);
                    bgImageOpacity = cp.BgImageOpacity ?? 1.0;
                }
            }
            catch { }
        }

        var readerTint = ThemeHelper.TintReaderArgs(_library.Prefs.TintId);
        await ApplySettingsAsync(new
        {
            paper = PaperAppearance.PaperCssId(effectivePreset),
            paperStyle,
            texture,
            bgImage,
            bgImageMode,
            bgImageOpacity,
            tint = readerTint.TintAttr,
            tintStyle = readerTint.TintStyle,
            eink = _library.Prefs.GlobalEinkMode,
            einkGray = _library.Prefs.GlobalEinkMode && _library.Prefs.GlobalEinkGray,
            mode = "scrolled",
            writing = (string?)null,
            paging = "native",
            fontSize = rs.FontSize,
            fontWeight = rs.FontWeight,
            lineHeight = rs.LineHeight,
            paragraphSpacing = rs.ParagraphSpacing,
            justify = rs.Justify,
            indent = rs.Indent,
            font = ResolveFontCssValue(rs.Font, rs.FontFace),
            compress = rs.Compress,
            inkStyle = ColorRulesDialog.ReadHighlightCss(rs.ReadHighlight),
            inkColors = ColorRulesDialog.InkColorsCss(rs.ReadHighlightColor),
            motion = "full",
            margin = _sideMargin,
            marginShift = 0.0,
            top = _topInset,
            bottom = _bottomInset,
            cols = 1,
        });

        await SyncRootFlagAsync("data-yy-audio-focus", _audioFocus);
        await SyncRootFlagAsync("data-yy-clean-fillers", _cleanFillers);
        await SyncRootFlagAsync("data-yy-blind", _blindBlur);
    }

    public Task SyncPlaybackAsync(int? activeIndex, double elapsedMs, double durationMs, bool playing)
    {
        int? prev = ActiveIndex;
        ActiveIndex = activeIndex;
        IsPlaying = playing;
        _pendingPlayback = (activeIndex, elapsedMs, durationMs, playing);
        if (!IsReady || _disposed) return Task.CompletedTask;

        _ = PushPlaybackToWebViewAsync(activeIndex, elapsedMs, durationMs, playing);

        if (activeIndex is int idx)
        {
            if (!IsUserDetached && playing && (idx != prev || idx != _lastAutoScrolledIndex))
            {
                _lastAutoScrolledIndex = idx;
                return ScrollToSentenceAsync(idx, animated: true, align: "third", markAuto: true);
            }
            if (IsUserDetached)
            {
                RefreshDetachDirection();
            }
        }
        return Task.CompletedTask;
    }

    private Task PushPlaybackToWebViewAsync(int? index, double elapsedMs, double durationMs, bool playing)
    {
        if (index is int idx)
        {
            int dur = (int)Math.Round(Math.Max(800.0, durationMs));
            int el = (int)Math.Round(Math.Max(0.0, elapsedMs));
            string playStr = playing ? "true" : "false";
            return CallAsync($"window.yy && window.yy.setActive({idx}, {{ durationMs: {dur}, elapsedMs: {el}, playing: {playStr} }});");
        }
        return CallAsync("window.yy && window.yy.setActive(null);");
    }

    public Task ScrollToSentenceAsync(int index, bool animated = true, string align = "third", bool markAuto = false)
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        if (markAuto)
            _suppressDetachUntilUtc = DateTime.UtcNow.AddMilliseconds(750);
        string anim = animated ? "true" : "false";
        string alignStr = align is "top" or "third" ? align : "third";
        return CallAsync($"window.yy && window.yy.scrollToSentence({index}, {anim}, {{ align: '{alignStr}' }});");
    }

    public Task ReturnToVoiceAsync()
    {
        if (IsUserDetached)
        {
            IsUserDetached = false;
            DetachStateChanged?.Invoke();
        }
        if (ActiveIndex is int idx)
        {
            _lastAutoScrolledIndex = idx;
            return ScrollToSentenceAsync(idx, animated: true, align: "third", markAuto: true);
        }
        return Task.CompletedTask;
    }

    public Task SyncMarksAsync(IReadOnlyList<MediaReaderMark> marks)
    {
        _currentMarks = marks;
        return SyncMarksToWebViewAsync();
    }

    private Task SyncMarksToWebViewAsync()
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        var list = _currentMarks.Select(m => new
        {
            id = m.Id,
            start = new { s = (int)m.Start.Sentence, o = (int)m.Start.Offset },
            end = new { s = (int)m.End.Sentence, o = (int)m.End.Offset },
            style = MediaReaderHTMLBuilder.MarkStyleToCss(m.Style),
            note = !string.IsNullOrWhiteSpace(m.Note),
        });
        string json = JsonSerializer.Serialize(list);
        return CallAsync($"window.yy && window.yy.setMarks({json});");
    }

    public Task SetActiveMarkAsync(string? markId, bool pulse = false)
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        if (string.IsNullOrEmpty(markId))
            return CallAsync("window.yy && window.yy.setActiveMark(null);");
        string q = JsonSerializer.Serialize(markId);
        return CallAsync($"window.yy && window.yy.setActiveMark({q}, {(pulse ? "true" : "false")});");
    }

    public Task ClearSelectionAsync()
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        return CallAsync("if (window.yy) { window.yy.clearSelection(); window.yy.setLooking(null, null); }");
    }

    public Task SyncVocabAsync()
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        string[] words = [];
        try
        {
            words = _library.GetWords().Where(w => !w.Known).Select(w => w.Word).ToArray();
        }
        catch { }
        string json = JsonSerializer.Serialize(words);
        return CallAsync($"if (window.yy) {{ window.yy.setLookup(true, true, true); window.yy.setVocab({json}); }}");
    }

    public Task SetHitsAsync(string? query, int? sentence = null, int? nth = null)
    {
        _activeSearchQuery = string.IsNullOrWhiteSpace(query) ? null : query.Trim();
        _activeSearchHit = sentence is int s && nth is int n ? (s, n) : null;
        if (!IsReady || _disposed) return Task.CompletedTask;
        if (string.IsNullOrEmpty(_activeSearchQuery))
            return CallAsync("window.yy && window.yy.setHits(null);");
        string q = JsonSerializer.Serialize(_activeSearchQuery);
        string cur = _activeSearchHit is { } h ? $"{{ s: {h.Sentence}, nth: {h.Nth} }}" : "null";
        return CallAsync($"window.yy && window.yy.setHits({q}, {cur});");
    }

    public async Task<IReadOnlyList<ReaderWebViewHost.ForeignParagraphDto>> GetParagraphsAsync()
    {
        if (!IsReady || _disposed) return Array.Empty<ReaderWebViewHost.ForeignParagraphDto>();
        try
        {
            string raw = await CallAsync("window.yy ? JSON.stringify(window.yy.paragraphs()) : '[]'");
            string? unescaped = JsonSerializer.Deserialize<string>(raw);
            if (string.IsNullOrWhiteSpace(unescaped)) return Array.Empty<ReaderWebViewHost.ForeignParagraphDto>();
            return JsonSerializer.Deserialize<ReaderWebViewHost.ForeignParagraphDto[]>(unescaped)
                ?? Array.Empty<ReaderWebViewHost.ForeignParagraphDto>();
        }
        catch
        {
            return Array.Empty<ReaderWebViewHost.ForeignParagraphDto>();
        }
    }

    public Task SetTranslationsAsync(IEnumerable<(int Last, string Text, string Lang)>? items, bool only = false)
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        if (items is null)
            return CallAsync("window.yy && window.yy.setTranslations(null);");
        var list = items.Select(x => new { last = x.Last, text = x.Text, lang = x.Lang });
        string json = JsonSerializer.Serialize(list);
        return CallAsync($"window.yy && window.yy.setTranslations({json}, {(only ? "true" : "false")});");
    }

    public async Task ToggleBilingualTranslationAsync()
    {
        await SetBilingualTranslationAsync(!_bilingualActive);
    }

    public async Task SetBilingualTranslationAsync(bool enabled)
    {
        CancelTranslation();
        _bilingualActive = enabled;
        TranslationStateChanged?.Invoke();

        if (!enabled)
        {
            await SetTranslationsAsync(null);
            return;
        }
        if (!IsReady || _disposed) return;

        string cacheKey = $"{_loadedDocKey ?? ""}|{_library.Prefs.TranslateBilingualEngine}";
        if (_translationCache.TryGetValue(cacheKey, out var cached) && cached.Count > 0)
        {
            await SetTranslationsAsync(cached, only: false);
            return;
        }

        var cts = new CancellationTokenSource();
        _translateCts = cts;
        _isTranslating = true;
        TranslationStateChanged?.Invoke();

        try
        {
            var paras = await GetParagraphsAsync();
            if (cts.IsCancellationRequested || _disposed || paras.Count == 0)
                return;

            var valid = paras
                .Where(x => !string.IsNullOrWhiteSpace(x.text))
                .ToArray();
            if (valid.Length == 0) return;

            string[] texts = valid.Select(x => x.text.Trim()).ToArray();
            string sample = string.Join(" ", texts.Take(3));
            string targetLang = ResolveTargetLang(sample);
            var providers = BuildProviderQueue();

            string?[]? finalTranslated = null;
            foreach (var (provider, creds) in providers)
            {
                if (cts.IsCancellationRequested || _disposed) break;
                var (results, _) = await MultiTranslateClient.Shared.TranslateBatchAsync(
                    provider,
                    creds,
                    texts,
                    targetLang,
                    cts.Token,
                    async partial =>
                    {
                        if (cts.IsCancellationRequested || _disposed) return;
                        var partialPayload = BuildTranslationItems(valid, partial, targetLang);
                        if (partialPayload.Count > 0)
                            await SetTranslationsAsync(partialPayload, only: false);
                    });

                if (results.Any(r => !string.IsNullOrWhiteSpace(r)))
                {
                    finalTranslated = results;
                    break;
                }
            }

            if (cts.IsCancellationRequested || _disposed) return;

            if (finalTranslated is not null)
            {
                var finalItems = BuildTranslationItems(valid, finalTranslated, targetLang);
                if (finalItems.Count > 0)
                {
                    _translationCache[cacheKey] = finalItems;
                    await SetTranslationsAsync(finalItems, only: false);
                    return;
                }
            }

            _bilingualActive = false;
            StatusNotice?.Invoke(L10n.T("翻译暂未返回结果，可在「设置 › 工具」查看或切换翻译引擎"));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            if (!_disposed && !cts.IsCancellationRequested)
            {
                _bilingualActive = false;
                StatusNotice?.Invoke(UserErrorFormatter.Format(ex, "翻译失败，请检查网络或翻译设置"));
            }
        }
        finally
        {
            if (ReferenceEquals(_translateCts, cts))
            {
                _translateCts = null;
                _isTranslating = false;
                TranslationStateChanged?.Invoke();
            }
            cts.Dispose();
        }
    }

    public void CancelTranslation()
    {
        var old = _translateCts;
        _translateCts = null;
        _isTranslating = false;
        if (old is not null)
        {
            try { old.Cancel(); } catch { }
            old.Dispose();
        }
    }

    private string ResolveTargetLang(string sample)
    {
        try
        {
            return TranslateUI.ResolveTargetLang(_library, sample, _document?.Lang);
        }
        catch
        {
            return MediaReaderHTMLBuilder.LooksMostlyChinese(sample) ? "en" : "zh-Hans";
        }
    }

    private List<(TranslateProviderConfig Provider, TranslateCredentials Creds)> BuildProviderQueue()
    {
        var queue = new List<(TranslateProviderConfig, TranslateCredentials)>();
        var seenIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seenKinds = new HashSet<TranslateProviderKind>();

        try
        {
            var configured = _library.GetTranslateProviders().Where(p => p.Enabled).ToArray();
            string prefId = _library.Prefs.TranslateBilingualEngine ?? "";
            var preferred = configured.FirstOrDefault(p => string.Equals(p.Id, prefId, StringComparison.OrdinalIgnoreCase));
            if (preferred is not null && seenIds.Add(preferred.Id))
            {
                seenKinds.Add(preferred.Kind);
                queue.Add((preferred, _library.GetTranslateCredentials(preferred.Id)));
            }
            foreach (var p in configured)
            {
                if (seenIds.Add(p.Id))
                {
                    seenKinds.Add(p.Kind);
                    queue.Add((p, _library.GetTranslateCredentials(p.Id)));
                }
            }
        }
        catch { }

        // Always append zero-key built-in free engines so bilingual translation works out of the box.
        TranslateProviderConfig[] fallbacks =
        [
            new TranslateProviderConfig("builtin-edge-free", L10n.T("微软翻译"), TranslateProviderKind.MicrosoftEdge, true, "", "", "", "", ""),
            new TranslateProviderConfig("builtin-google-free", L10n.T("Google 翻译"), TranslateProviderKind.GoogleFree, true, "", "", "", "", ""),
        ];
        foreach (var fb in fallbacks)
        {
            if (seenKinds.Add(fb.Kind))
                queue.Add((fb, new TranslateCredentials("", "", "")));
        }

        return queue;
    }

    private static List<(int Last, string Text, string Lang)> BuildTranslationItems(
        ReaderWebViewHost.ForeignParagraphDto[] paras,
        string?[] translated,
        string lang)
    {
        var items = new List<(int, string, string)>(paras.Length);
        for (int i = 0; i < paras.Length && i < translated.Length; i++)
        {
            if (!string.IsNullOrWhiteSpace(translated[i]))
                items.Add((paras[i].last, translated[i]!.Trim(), lang));
        }
        return items;
    }

    private Task ApplySettingsAsync(object payload)
    {
        string json = JsonSerializer.Serialize(payload, ReaderMessage.JsonOptions);
        return CallAsync($"window.yy && window.yy.applySettings({json});");
    }

    private Task SyncRootFlagAsync(string attr, bool on)
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        string q = JsonSerializer.Serialize(attr);
        return on
            ? CallAsync($"document.documentElement.setAttribute({q}, '1');")
            : CallAsync($"document.documentElement.removeAttribute({q});");
    }

    private Task SyncFontsToWebViewAsync()
    {
        if (!IsReady || _disposed) return Task.CompletedTask;
        string css = BuildInstalledFontsCss();
        string jsonCss = JsonSerializer.Serialize(css);
        return CallAsync($@"(() => {{
            const css = {jsonCss};
            let el = document.getElementById('yy-fonts');
            if (!css) {{ if (el) el.remove(); return; }}
            if (!el) {{
                el = document.createElement('style');
                el.id = 'yy-fonts';
                document.head.appendChild(el);
            }}
            if (el.textContent !== css) el.textContent = css;
        }})();");
    }

    public Task<string> CallAsync(string script)
    {
        if (!_initialized || _disposed || _webView.CoreWebView2 is null)
            return Task.FromResult("null");
        return _webView.CoreWebView2.ExecuteScriptAsync(script).AsTask();
    }

    private string BuildFullHtml(MediaReaderDocument doc)
    {
        var rs = SafeReaderSettings();
        string paperId = "kami";
        string? customStyle = null;
        string? customTexture = null;
        string? bgImageUrl = null;
        string? bgImageMode = null;
        double? bgImageOpacity = null;
        if (rs is not null)
        {
            var resolved = PaperAppearance.Resolve(_library, rs);
            paperId = PaperAppearance.PaperCssId(resolved.Preset);
            if (resolved.Custom is { } cp)
            {
                try
                {
                    paperId = PaperAppearance.PaperCssId(YuyueCoreMethods.PaperColors(cp).Preset);
                    customStyle = YuyueCoreMethods.PaperStyle(cp);
                    customTexture = cp.Texture == PaperTexture.None ? null : cp.Texture.ToString().ToLowerInvariant();
                    bgImageUrl = _library.PaperImageUrl(cp);
                    if (!string.IsNullOrEmpty(bgImageUrl))
                    {
                        bgImageMode = PaperAppearance.PaperImageModeCss(cp.BgImageMode);
                        bgImageOpacity = cp.BgImageOpacity;
                    }
                }
                catch { }
            }
        }

        return MediaReaderHTMLBuilder.BuildFullDocument(
            doc: doc,
            paperId: paperId,
            fontSizePx: rs?.FontSize ?? 18.0,
            topInset: _topInset,
            bottomInset: _bottomInset,
            sideMargin: _sideMargin,
            readHighlightCss: ColorRulesDialog.ReadHighlightCss(rs?.ReadHighlight),
            einkOn: _library.Prefs.GlobalEinkMode,
            einkGray: _library.Prefs.GlobalEinkGray,
            hasCustomFont: rs is not null && (rs.Font is not null || !string.IsNullOrWhiteSpace(rs.FontFace)),
            installedFontsCss: BuildInstalledFontsCss(),
            customPaperStyle: customStyle,
            customTexture: customTexture,
            bgImageUrl: bgImageUrl,
            bgImageMode: bgImageMode,
            bgImageOpacity: bgImageOpacity,
            audioFocus: _audioFocus,
            cleanFillers: _cleanFillers,
            blindBlur: _blindBlur);
    }

    private string BuildInstalledFontsCss()
    {
        var sb = new StringBuilder();
        try
        {
            var shelf = _library.Fonts;
            foreach (var pack in shelf.Catalog)
            {
                if (!shelf.IsPackInstalled(pack.Id)) continue;
                string family = string.Equals(pack.Id, "wenkai", StringComparison.OrdinalIgnoreCase)
                    ? "\"LXGW WenKai\""
                    : $"\"yy-{pack.Id}\"";
                foreach (var file in pack.Files)
                {
                    string encoded = Uri.EscapeDataString(file.File);
                    string weight = string.IsNullOrWhiteSpace(file.Weight) ? "font-weight:100 900;" : $"font-weight:{file.Weight};";
                    sb.Append($"@font-face{{font-family:{family};src:url(\"/fonts/{encoded}\");{weight}font-display:swap}}");
                }
            }
            foreach (string fileName in shelf.GetCustomFontFiles())
            {
                string encoded = Uri.EscapeDataString(fileName);
                var clean = new StringBuilder(fileName.Length);
                foreach (char ch in fileName)
                {
                    if (ch is not ('"' or '\\' or '<' or '>' or ';' or '{' or '}'))
                        clean.Append(ch);
                }
                sb.Append($"@font-face{{font-family:\"yy-file:{clean}\";src:url(\"/fonts/{encoded}\");font-weight:100 900;font-display:swap}}");
            }
        }
        catch { }
        return sb.ToString();
    }

    private Color ResolveInitialBackgroundColor()
    {
        try
        {
            var chrome = MediaReaderUiHelper.ComputePaperChrome(_library);
            return chrome.PaperBg;
        }
        catch
        {
            bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            return ThemeHelper.Palette(dark).Bg;
        }
    }

    private void UpdateWebViewBackground()
    {
        if (_disposed) return;
        try { _webView.DefaultBackgroundColor = ResolveInitialBackgroundColor(); }
        catch { }
    }

    private ReaderSettings? SafeReaderSettings()
    {
        try { return _library.GetReaderSettings(); }
        catch { return null; }
    }

    private void RefreshDetachDirection()
    {
        if (ActiveIndex is not int idx || _document is null || _document.Lines.Count == 0)
        {
            if (IsUserDetached)
            {
                IsUserDetached = false;
                DetachStateChanged?.Invoke();
            }
            return;
        }

        bool prevDetached = IsUserDetached;
        var prevDir = DetachDirection;
        bool nextDetached = MediaReaderHTMLBuilder.ShouldDetachScroll(VisibleSentence, idx, IsUserDetached, out var nextDir);
        IsUserDetached = nextDetached;
        DetachDirection = nextDir;
        if (prevDetached != nextDetached || prevDir != nextDir)
            DetachStateChanged?.Invoke();
    }

    private async void OnWebResourceRequested(CoreWebView2 sender, CoreWebView2WebResourceRequestedEventArgs args)
    {
        if (_disposed || !Uri.TryCreate(args.Request.Uri, UriKind.Absolute, out var uri)) return;
        string path = uri.AbsolutePath;
        var env = sender.Environment;

        // 1. Reader bundle (/app/reader.js, /app/reader.css)
        if (path.StartsWith("/app/", StringComparison.Ordinal))
        {
            string rel = path["/app/".Length..];
            if (rel.Contains("..")) { args.Response = NotFound(env); return; }
            string full = Path.Combine(_readerAssetsDir, rel.Replace('/', Path.DirectorySeparatorChar));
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
                    string mime = rel.EndsWith(".js", StringComparison.OrdinalIgnoreCase)
                        ? "text/javascript; charset=utf-8"
                        : rel.EndsWith(".css", StringComparison.OrdinalIgnoreCase)
                            ? "text/css; charset=utf-8"
                            : "application/octet-stream";
                    args.Response = await FromBytesAsync(env, bytes, mime, cacheable: true);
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

        // 2. Media reader document HTML (/media/*)
        if (path.StartsWith("/media/", StringComparison.Ordinal))
        {
            var deferral = args.GetDeferral();
            try
            {
                byte[] bytes = Encoding.UTF8.GetBytes(_cachedHtml);
                args.Response = await FromBytesAsync(env, bytes, "text/html; charset=utf-8", cacheable: false);
            }
            catch
            {
                args.Response = NotFound(env);
            }
            finally { deferral.Complete(); }
            return;
        }

        // 3. Installed custom fonts (/fonts/*)
        if (path.StartsWith("/fonts/", StringComparison.Ordinal))
        {
            string rel = Uri.UnescapeDataString(path["/fonts/".Length..]);
            if (rel.Contains("..") || rel.Contains('/') || rel.Contains('\\'))
            {
                args.Response = NotFound(env);
                return;
            }
            string full = Path.Combine(_library.FontsDir, rel);
            var deferral = args.GetDeferral();
            try
            {
                if (File.Exists(full))
                {
                    string mime = rel.EndsWith(".woff2", StringComparison.OrdinalIgnoreCase)
                        ? "font/woff2"
                        : rel.EndsWith(".otf", StringComparison.OrdinalIgnoreCase)
                            ? "font/otf"
                            : rel.EndsWith(".ttc", StringComparison.OrdinalIgnoreCase)
                                ? "font/collection"
                                : "font/ttf";
                    args.Response = await FromBytesAsync(env, await File.ReadAllBytesAsync(full), mime, cacheable: true);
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

        // 4. Custom paper backgrounds (/papers/*)
        if (path.StartsWith("/papers/", StringComparison.Ordinal))
        {
            var deferral = args.GetDeferral();
            try
            {
                var geom = new PageGeometry(Paging: Paging.Snap, Margin: 44.0, Top: 44.0, Bottom: 72.0, Columns: (byte)1, ReducedMotion: false);
                var served = await Task.Run(() => _library.Serve(path, geom));
                if (served is Served.File file && File.Exists(file.Path))
                {
                    args.Response = await FromBytesAsync(env, await File.ReadAllBytesAsync(file.Path), file.Mime, cacheable: true);
                    return;
                }
                if (served is Served.Bytes bytes)
                {
                    args.Response = await FromBytesAsync(env, bytes.Data, bytes.Mime, cacheable: true);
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

        args.Response = NotFound(env);
    }

    private async void OnWebMessageReceived(CoreWebView2 sender, CoreWebView2WebMessageReceivedEventArgs args)
    {
        if (_disposed) return;

        if (Uri.TryCreate(args.Source, UriKind.Absolute, out var srcUri))
        {
            string q = srcUri.Query;
            int gIdx = q.IndexOf("g=", StringComparison.Ordinal);
            if (gIdx >= 0 && long.TryParse(q[(gIdx + 2)..].Split('&')[0], out long msgGen) && msgGen != _generation)
                return;
        }

        var msg = ReaderMessage.Parse(args.WebMessageAsJson);
        if (msg is null) return;

        switch (msg.Type)
        {
            case "ready":
                IsReady = true;
                await SyncAppearanceAsync();
                await SyncVocabAsync();
                await SyncMarksToWebViewAsync();
                if (!string.IsNullOrEmpty(_activeSearchQuery))
                    await SetHitsAsync(_activeSearchQuery, _activeSearchHit?.Sentence, _activeSearchHit?.Nth);
                if (_pendingPlayback is { } p)
                {
                    await PushPlaybackToWebViewAsync(p.Index, p.ElapsedMs, p.DurationMs, p.Playing);
                    if (p.Index is int pi && pi > 0)
                        await ScrollToSentenceAsync(pi, animated: false, align: "third", markAuto: true);
                }
                if (_bilingualActive)
                    _ = SetBilingualTranslationAsync(true);
                Ready?.Invoke();
                break;

            case "scroll":
                if (msg.Sentence is int s) VisibleSentence = s;
                if (msg.Progress is double prog) ScrollProgress = Math.Clamp(prog, 0.0, 1.0);
                if (DateTime.UtcNow > _suppressDetachUntilUtc && IsPlaying && ActiveIndex is not null)
                    RefreshDetachDirection();
                break;

            case "winUserScroll":
                if (DateTime.UtcNow > _suppressDetachUntilUtc && IsPlaying && ActiveIndex is not null)
                    RefreshDetachDirection();
                break;

            case "selection":
                SelectionChanged?.Invoke(msg);
                break;

            case "tap":
                if (!string.IsNullOrEmpty(msg.Mark))
                {
                    _ = SetActiveMarkAsync(msg.Mark);
                    MarkTapped?.Invoke(msg.Mark, msg.X ?? 200.0, msg.Y ?? 200.0);
                    break;
                }
                _ = SetActiveMarkAsync(null);
                if (msg.Word is { } word)
                {
                    WordTapped?.Invoke(word);
                    break;
                }
                if (msg.Sentence is int tapSentence)
                {
                    if (IsUserDetached)
                    {
                        IsUserDetached = false;
                        DetachStateChanged?.Invoke();
                    }
                    _lastAutoScrolledIndex = tapSentence;
                    SentenceTapped?.Invoke(tapSentence);
                }
                break;

            case "doubleTap":
                if (msg.Sentence is int dblSentence)
                    SentenceDoubleTapped?.Invoke(dblSentence, msg.X, msg.Y);
                break;

            case "markDrag":
                if (msg.Dragging is bool dragging)
                    MarkDraggingChanged?.Invoke(dragging);
                break;

            case "markRange":
                MarkRangeUpdated?.Invoke(msg);
                break;

            case "winKey":
                KeyForwarded?.Invoke(msg);
                break;

            case "wheel":
                if (msg.Ctrl == true && msg.DeltaY is double dy)
                    CtrlWheelZoom?.Invoke(dy);
                break;
        }
    }

    private static void OnNewWindowRequested(CoreWebView2 sender, CoreWebView2NewWindowRequestedEventArgs args)
    {
        args.Handled = true;
    }

    private static bool LinesEqual(IReadOnlyList<MediaReaderLine> a, IReadOnlyList<MediaReaderLine> b)
    {
        if (ReferenceEquals(a, b)) return true;
        if (a.Count != b.Count) return false;
        for (int i = 0; i < a.Count; i++)
        {
            if (a[i] != b[i]) return false;
        }
        return true;
    }

    private static string QuoteCssFontFamily(string raw)
    {
        var sb = new StringBuilder(raw.Length + 2);
        sb.Append('"');
        foreach (char ch in raw)
        {
            if (ch is '"' or '\\' or '<' or '>' or ';' or '{' or '}') continue;
            sb.Append(ch);
        }
        sb.Append('"');
        return sb.ToString();
    }

    private static string? ResolveFontCssValue(Font? font, string? face)
    {
        static string FallbackVar(Font? f) => f switch
        {
            Font.Sans => "var(--yy-sans)",
            Font.Serif => "var(--yy-serif)",
            Font.Kai => "var(--yy-kaiti)",
            Font.WenKai => "var(--yy-wenkai)",
            Font.Publisher or _ => "var(--yy-p-font)",
        };

        if (!string.IsNullOrWhiteSpace(face))
        {
            string trimmed = face.Trim();
            if (trimmed.StartsWith("local:", StringComparison.OrdinalIgnoreCase))
            {
                string localFamily = trimmed[6..].Trim();
                if (!string.IsNullOrEmpty(localFamily))
                    return $"{QuoteCssFontFamily(localFamily)}, {FallbackVar(font)}";
            }
            if (trimmed.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
            {
                string fileName = trimmed[5..].Trim();
                if (!string.IsNullOrEmpty(fileName) &&
                    !fileName.StartsWith('.') &&
                    !fileName.Contains('/') &&
                    !fileName.Contains('\\') &&
                    !fileName.Contains('"') &&
                    !fileName.Contains('\''))
                {
                    return $"{QuoteCssFontFamily($"yy-file:{fileName}")}, {FallbackVar(font)}";
                }
            }
            if (string.Equals(trimmed, "wenkai", StringComparison.OrdinalIgnoreCase))
                return "wenkai";
            if (string.Equals(trimmed, "notoserif", StringComparison.OrdinalIgnoreCase))
                return $"\"yy-notoserif\", {FallbackVar(font ?? Font.Serif)}";
            if (string.Equals(trimmed, "notosans", StringComparison.OrdinalIgnoreCase))
                return $"\"yy-notosans\", {FallbackVar(font ?? Font.Sans)}";

            var pack = YuyueCoreMethods.FontCatalog()
                .FirstOrDefault(p => string.Equals(p.Id, trimmed, StringComparison.OrdinalIgnoreCase));
            if (pack is not null)
            {
                Font packFb = font ?? pack.Kind switch
                {
                    FontKind.Hei => Font.Sans,
                    FontKind.Kai or FontKind.Hand => Font.Kai,
                    _ => Font.Serif,
                };
                return $"{QuoteCssFontFamily($"yy-{pack.Id}")}, {FallbackVar(packFb)}";
            }
        }

        return font switch
        {
            Font.Sans => "sans",
            Font.Serif => "serif",
            Font.Kai => "kai",
            Font.WenKai => "wenkai",
            Font.Publisher => "publisher",
            _ => null,
        };
    }

    private static async Task<CoreWebView2WebResourceResponse> FromBytesAsync(
        CoreWebView2Environment env,
        byte[] bytes,
        string contentType,
        bool cacheable)
    {
        var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(bytes);
            await writer.StoreAsync().AsTask();
            writer.DetachStream();
        }
        stream.Seek(0);
        string cache = cacheable ? "private, max-age=3600" : "no-store";
        return env.CreateWebResourceResponse(stream, 200, "OK", $"Content-Type: {contentType}\r\nCache-Control: {cache}");
    }

    private static CoreWebView2WebResourceResponse NotFound(CoreWebView2Environment env) =>
        env.CreateWebResourceResponse(null, 404, "Not Found", "Content-Type: text/plain");

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        CancelTranslation();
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
        IsReady = false;
        try { _webView.Close(); } catch { }
        try { WebView2VirtualDesktopGuard.SyncBrowserProcessShields(); } catch { }
    }
}
