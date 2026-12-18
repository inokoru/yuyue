using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// 3-slot adjacent-chapter WebView2 pager aligned with <c>TECH.md §3</c> and <c>apple/Yuyue/Reader/ReaderPager.swift</c>.
/// Keeps <c>prev</c>, <c>current</c>, and <c>next</c> sections preloaded in pooled <see cref="WebView2"/> instances
/// sharing one <see cref="Microsoft.Web.WebView2.Core.CoreWebView2Environment"/>, so turning across chapter
/// boundaries swaps instantly without navigation flash.
/// </summary>
public sealed class ReaderPagerHost : IDisposable
{
    private sealed class Slot
    {
        public required WebView2 View { get; init; }
        public required ReaderWebViewHost Host { get; init; }
        public uint? Section { get; set; }
        public bool HtmlReady { get; set; }
        public bool IsReady { get; set; }
        public bool JoinAtEnd { get; set; }
        public object? PendingSettings { get; set; }
        public SectionLayout? Layout { get; set; }
        public TaskCompletionSource<bool>? LoadReadyTcs { get; set; }
    }

    private readonly Grid _container;
    private readonly LibraryService _library;
    private readonly string _bookId;
    private readonly Func<PageGeometry> _geometryProvider;
    private readonly Func<bool>? _isHostWindowForeground;

    private readonly List<Slot> _pool = [];
    private Slot? _current;
    private object? _lastSettingsPayload;
    private long _navigation;
    private bool _hostWindowHidden;
    private bool _tabHidden;
    private uint? _deferredPreloadSection;
    private bool _needsLayoutSyncOnRestore;
    private bool _disposed;

    private bool IsSuppressed => _hostWindowHidden || _tabHidden;

    internal static bool ShouldSlotBeVisible(
        bool isCurrent,
        bool hasSection,
        bool hostWindowHidden,
        bool tabHidden) =>
        !hostWindowHidden && !tabHidden && (isCurrent || hasSection);

    public void SetHostWindowHidden(bool hidden)
    {
        if (_disposed || _hostWindowHidden == hidden) return;
        bool wasSuppressed = IsSuppressed;
        _hostWindowHidden = hidden;
        OnSuppressionChanged(wasSuppressed);
    }

    public void SetTabVisible(bool visible)
    {
        bool hidden = !visible;
        if (_disposed || _tabHidden == hidden) return;
        bool wasSuppressed = IsSuppressed;
        _tabHidden = hidden;
        OnSuppressionChanged(wasSuppressed);
    }

    private void OnSuppressionChanged(bool wasSuppressed)
    {
        bool nowSuppressed = IsSuppressed;
        if (wasSuppressed == nowSuppressed) return;

        ApplySlotVisibility();

        if (!nowSuppressed)
        {
            if (_needsLayoutSyncOnRestore
                && _current is { } cur
                && cur.Host.IsInitialized
                && cur.Section is not null)
            {
                _needsLayoutSyncOnRestore = false;
                if (_lastSettingsPayload is { } payload)
                    _ = cur.Host.ApplySettingsAsync(payload);
            }

            if (_deferredPreloadSection is uint deferredSec && _current?.Section == deferredSec)
            {
                _deferredPreloadSection = null;
                _ = PreloadNeighborsAsync(deferredSec);
            }

            FocusActiveWebViewIfSafe(_current?.View);
        }
    }

    private void ApplySlotVisibility()
    {
        bool suppressed = IsSuppressed;
        foreach (var s in _pool)
        {
            bool isCur = ReferenceEquals(s, _current);
            bool show = ShouldSlotBeVisible(isCur, s.Section is not null, _hostWindowHidden, _tabHidden);
            s.View.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            s.View.Opacity = isCur && !suppressed ? 1.0 : 0.0;
            s.View.IsHitTestVisible = isCur && !suppressed;
            s.View.IsTabStop = isCur && !suppressed;
            s.View.AllowFocusOnInteraction = isCur && !suppressed;
            Canvas.SetZIndex(s.View, isCur ? 1 : -1);
            AutomationProperties.SetAccessibilityView(
                s.View,
                isCur && !suppressed ? AccessibilityView.Content : AccessibilityView.Raw);
        }
    }

    public bool IsInitialized => _current is not null;
    public bool CurrentIsReady => _current?.IsReady == true;
    public uint? CurrentSection => _current?.Section;
    public ReaderWebViewHost Current => _current?.Host ?? throw new InvalidOperationException("ReaderPagerHost not initialized");
    public WebView2? CurrentWebView => _current?.View;
    public SectionLayout? CurrentLayout => _current?.Layout;

    /// <summary>
    /// Returns true when <paramref name="section"/> is already preloaded &amp; laid out in a neighbor slot,
    /// exposing its page count for seamless cross-chapter Cover/Curl snapshot lookups.
    /// </summary>
    public bool TryGetPreloadedPageCount(uint section, out int pageCount)
    {
        var slot = _pool.FirstOrDefault(s => !ReferenceEquals(s, _current) && s.Section == section && s.IsReady && s.Layout is not null);
        if (slot?.Layout is { } layout)
        {
            pageCount = layout.PageCount;
            return true;
        }
        pageCount = 0;
        return false;
    }

    /// <summary>
    /// Returns true when <paramref name="section"/> already has a measured <see cref="SectionLayout"/>
    /// in a neighbor slot so cross-chapter navigation can display the exact page count and destination
    /// page immediately without flashing <c>1 / 1</c>.
    /// </summary>
    public bool TryGetPreloadedLayout(uint section, out SectionLayout? layout)
    {
        var slot = _pool.FirstOrDefault(s =>
            !ReferenceEquals(s, _current)
            && s.Section == section
            && (s.IsReady || s.HtmlReady)
            && s.Layout is not null);
        if (slot?.Layout is { } readyLayout)
        {
            layout = readyLayout;
            return true;
        }
        layout = null;
        return false;
    }

    /// <summary>
    /// Optional decorator invoked on preloaded neighbor slots right after <c>ApplySettingsAsync</c>
    /// so bubbles, marks, vocab, glosses, and cached translations settle before <c>IsReady</c> and <c>JoinAtEnd</c> page calculation.
    /// </summary>
    public Func<ReaderWebViewHost, uint, Task>? DecorateSectionBeforeReadyAsync { get; set; }

    public event Action<ReaderMessage>? MessageReceived;
    public event Action<string?>? CurrentNavigationFailed;

    public ReaderPagerHost(
        Grid container,
        LibraryService library,
        string bookId,
        Func<PageGeometry> geometryProvider,
        Func<bool>? isHostWindowForeground = null)
    {
        _container = container;
        _library = library;
        _bookId = bookId;
        _geometryProvider = geometryProvider;
        _isHostWindowForeground = isHostWindowForeground;
    }

    public async Task InitializeAsync()
    {
        if (_current is not null) return;
        _current = await CreateSlotAsync();
        SetActiveSlot(_current);
    }

    private async Task<Slot> CreateSlotAsync()
    {
        var wv = new WebView2
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            DefaultBackgroundColor = Colors.Transparent,
            Opacity = 0,
            IsHitTestVisible = false,
            IsTabStop = false,
            AllowFocusOnInteraction = false,
        };
        Canvas.SetZIndex(wv, -1);
        AutomationProperties.SetAccessibilityView(wv, AccessibilityView.Raw);
        _container.Children.Insert(0, wv);

        var host = new ReaderWebViewHost(wv, _library, _geometryProvider);
        var slot = new Slot { View = wv, Host = host };
        host.MessageReceived += msg => OnSlotMessage(slot, msg);
        wv.NavigationCompleted += (_, args) =>
        {
            if (!_disposed && ReferenceEquals(slot, _current) && !args.IsSuccess &&
                args.WebErrorStatus != Microsoft.Web.WebView2.Core.CoreWebView2WebErrorStatus.OperationCanceled)
                CurrentNavigationFailed?.Invoke(slot.Host.LastSectionLoadError);
        };
        try
        {
            await host.InitializeAsync();
        }
        catch
        {
            _container.Children.Remove(wv);
            try { host.Dispose(); } catch { }
            throw;
        }
        if (_disposed)
        {
            _container.Children.Remove(wv);
            host.Dispose();
            throw new ObjectDisposedException(nameof(ReaderPagerHost));
        }
        bool isCur = _current is null || ReferenceEquals(slot, _current);
        wv.Visibility = ShouldSlotBeVisible(isCur, slot.Section is not null, _hostWindowHidden, _tabHidden)
            ? Visibility.Visible
            : Visibility.Collapsed;
        _pool.Add(slot);
        if (_hostWindowHidden)
            WebView2VirtualDesktopGuard.SyncBrowserProcessShields();
        return slot;
    }

    private void SetActiveSlot(Slot active)
    {
        _current = active;
        ApplySlotVisibility();
        if (!IsSuppressed)
            FocusActiveWebViewIfSafe(active.View);
    }

    internal static bool ShouldFocusActiveWebView(
        bool disposed,
        bool hasView,
        bool hasXamlRoot,
        bool isHostWindowForeground,
        bool focusedElementIsTextInput,
        bool hasBlockingModalOrFlyout) =>
        !disposed
        && hasView
        && hasXamlRoot
        && isHostWindowForeground
        && !focusedElementIsTextInput
        && !hasBlockingModalOrFlyout;

    private void FocusActiveWebViewIfSafe(WebView2? view)
    {
        if (IsSuppressed) return;
        var xamlRoot = _container.XamlRoot;
        bool isForeground = _isHostWindowForeground?.Invoke() ?? true;
        bool inTextInput = xamlRoot is not null
            && FocusManager.GetFocusedElement(xamlRoot) is TextBox or PasswordBox or RichEditBox;
        bool hasModalOrFlyout = xamlRoot is not null && YYChrome.HasBlockingModalOrFlyoutOpen(xamlRoot);

        if (!ShouldFocusActiveWebView(
            _disposed,
            hasView: view is not null,
            hasXamlRoot: xamlRoot is not null,
            isHostWindowForeground: isForeground,
            focusedElementIsTextInput: inTextInput,
            hasBlockingModalOrFlyout: hasModalOrFlyout))
        {
            return;
        }
        try { view!.Focus(FocusState.Programmatic); } catch { }
    }

    /// <summary>
    /// Opens <paramref name="section"/>. If already preloaded in a neighbor slot and <paramref name="forceReload"/>
    /// is false, swaps it into view immediately and fires a synthetic <c>ready</c> message for zero-flash chapter turns!
    /// </summary>
    public bool OpenSection(uint section, bool forceReload = false, bool joinAtEnd = false, int? continuousCarry = null)
    {
        if (_disposed || _current is null) return false;
        long navigation = ++_navigation;
        if (IsSuppressed)
            _needsLayoutSyncOnRestore = true;

        if (!forceReload)
        {
            var preloaded = _pool.FirstOrDefault(s => !ReferenceEquals(s, _current) && s.Section == section);
            if (preloaded is not null)
            {
                var prevSlot = _current;
                if (prevSlot.IsReady || prevSlot.HtmlReady)
                    _ = prevSlot.Host.ClearTransientOverlaysAsync();

                preloaded.JoinAtEnd = joinAtEnd;
                if ((preloaded.IsReady || preloaded.HtmlReady) && preloaded.Layout is not null)
                {
                    preloaded.LoadReadyTcs?.TrySetResult(false);
                    preloaded.LoadReadyTcs = null;
                    _ = ActivatePreloadedAsync(preloaded, section, joinAtEnd, continuousCarry, navigation);
                    return true;
                }

                SetActiveSlot(preloaded);
                preloaded.PendingSettings ??= _lastSettingsPayload;
                return false;
            }
        }

        // Fresh load or forced reload (e.g. replace rules / script / font pack changed): clear neighbor caches
        foreach (var s in _pool.Where(s => !ReferenceEquals(s, _current)))
        {
            s.LoadReadyTcs?.TrySetResult(false);
            s.LoadReadyTcs = null;
            s.Section = null;
            s.HtmlReady = false;
            s.IsReady = false;
            s.Layout = null;
            s.PendingSettings = null;
            s.Host.ClearBlank();
        }

        _current.LoadReadyTcs?.TrySetResult(false);
        _current.LoadReadyTcs = null;
        _current.Section = section;
        _current.HtmlReady = false;
        _current.IsReady = false;
        _current.Layout = null;
        _current.JoinAtEnd = joinAtEnd;
        _current.PendingSettings = _lastSettingsPayload;
        _current.Host.LoadSection(_bookId, section);
        return false;
    }

    private async Task ActivatePreloadedAsync(Slot slot, uint section, bool joinAtEnd, int? carry, long navigation)
    {
        slot.View.Visibility = ShouldSlotBeVisible(
            isCurrent: true,
            hasSection: true,
            _hostWindowHidden,
            _tabHidden)
            ? Visibility.Visible
            : Visibility.Collapsed;
        try
        {
            await slot.Host.ClearTransientOverlaysAsync();
            if (_disposed || navigation != _navigation) return;
            if (slot.PendingSettings is { } pending)
            {
                slot.PendingSettings = null;
                await slot.Host.ApplySettingsAsync(pending);
            }
            if (_disposed || navigation != _navigation) return;
            await ConfigureContinuousNeighborsAsync(slot.Host, section);
            if (_disposed || navigation != _navigation) return;
            await slot.Host.ScrollToSectionEdgeAsync(joinAtEnd, carry);
            if (carry is not null)
            {
                if (_disposed || navigation != _navigation) return;
                await slot.Host.WaitForPaintAsync(frames: 1);
            }
        }
        catch { }
        if (_disposed || navigation != _navigation || slot.Layout is not { } layout) return;

        slot.IsReady = true;
        SetActiveSlot(slot);
        MessageReceived?.Invoke(new ReaderMessage
        {
            Type = "ready",
            Section = section,
            PageCount = layout.PageCount,
            PageWidth = layout.PageWidth,
            PageHeight = layout.PageHeight,
            SentencePages = layout.SentencePages,
            PageFirstSentence = layout.PageFirstSentence,
        });
    }

    private List<uint> CollectNeighborChain(uint section, bool forward, int limit = 3)
    {
        var list = new List<uint>(limit);
        uint cursor = section;
        for (int i = 0; i < limit; i++)
        {
            uint? step = forward
                ? _library.NextSection(_bookId, cursor)
                : _library.PreviousSection(_bookId, cursor);
            if (step is not uint next || next == cursor) break;
            list.Add(next);
            cursor = next;
        }
        return list;
    }

    private Task ConfigureContinuousNeighborsAsync(ReaderWebViewHost host, uint section)
    {
        var previous = CollectNeighborChain(section, forward: false);
        var next = CollectNeighborChain(section, forward: true);
        return host.SetContinuousNeighborsAsync(previous, next);
    }

    /// <summary>
    /// Wires prev/next preview chapters for scrolled continuous reading on the active slot.
    /// Typography is already baked into the section HTML, so this is the only post-ready
    /// work a freshly loaded chapter still needs before jumping to an anchor.
    /// </summary>
    public Task SyncContinuousNeighborsAsync()
    {
        if (_disposed || _current is not { Section: uint section } slot)
            return Task.CompletedTask;
        return ConfigureContinuousNeighborsAsync(slot.Host, section);
    }

    /// <summary>
    /// Preloads <c>previousSection</c> (joined to its last page) and <c>nextSection</c> (joined to page 0)
    /// into idle pooled WebView2 slots after the current section settles.
    /// </summary>
    public async Task PreloadNeighborsAsync(uint currentSection)
    {
        if (_disposed || _current is null) return;
        if (IsSuppressed)
        {
            _deferredPreloadSection = currentSection;
            return;
        }
        _deferredPreloadSection = null;
        long navigation = _navigation;
        uint? prev = _library.PreviousSection(_bookId, currentSection);
        uint? next = _library.NextSection(_bookId, currentSection);

        var targets = new List<(uint Sec, bool AtEnd)>();
        if (next is uint n) targets.Add((n, false));
        if (prev is uint p) targets.Add((p, true));

        var wantedSet = targets.Select(t => t.Sec).ToHashSet();
        wantedSet.Add(currentSection);

        // Recycle any slot not in {prev, current, next}
        foreach (var s in _pool.Where(s => !ReferenceEquals(s, _current) && (s.Section is null || !wantedSet.Contains(s.Section.Value))))
        {
            s.LoadReadyTcs?.TrySetResult(false);
            s.LoadReadyTcs = null;
            s.Section = null;
            s.HtmlReady = false;
            s.IsReady = false;
            s.Layout = null;
            s.PendingSettings = null;
        }

        foreach (var (sec, atEnd) in targets)
        {
            if (_disposed || navigation != _navigation) return;
            var existing = _pool.FirstOrDefault(s => !ReferenceEquals(s, _current) && s.Section == sec);
            if (existing is not null)
            {
                existing.JoinAtEnd = atEnd;
                if (existing.IsReady && existing.Layout is not null)
                {
                    if (existing.PendingSettings is { } pending)
                    {
                        existing.PendingSettings = null;
                        await existing.Host.ApplySettingsAsync(pending);
                    }
                    if (_disposed || navigation != _navigation || existing.Section != sec || ReferenceEquals(existing, _current)) continue;
                    await existing.Host.ScrollToSectionEdgeAsync(atEnd);
                }
                else
                {
                    existing.PendingSettings ??= _lastSettingsPayload;
                }
                continue;
            }

            var free = _pool.FirstOrDefault(s => !ReferenceEquals(s, _current) && s.Section is null);
            if (free is null && _pool.Count < 3)
            {
                try { free = await CreateSlotAsync(); }
                catch { continue; }
            }
            if (_disposed || navigation != _navigation || free is null) return;
            if (IsSuppressed)
            {
                _deferredPreloadSection = currentSection;
                return;
            }

            await PreloadSlotAsync(free, sec, atEnd);
        }
    }

    private async Task PreloadSlotAsync(Slot slot, uint sec, bool atEnd)
    {
        slot.LoadReadyTcs?.TrySetResult(false);
        var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        slot.LoadReadyTcs = tcs;
        slot.Section = sec;
        slot.HtmlReady = false;
        slot.IsReady = false;
        slot.Layout = null;
        slot.JoinAtEnd = atEnd;
        slot.PendingSettings = _lastSettingsPayload;
        slot.View.Opacity = 0;
        if (IsSuppressed)
        {
            _deferredPreloadSection = _current?.Section;
            slot.Section = null;
            slot.View.Visibility = Visibility.Collapsed;
            return;
        }
        slot.View.Visibility = Visibility.Visible;
        try
        {
            slot.Host.LoadSection(_bookId, sec);

            var completed = await Task.WhenAny(tcs.Task, Task.Delay(8000));
            if (_disposed || completed != tcs.Task || !tcs.Task.IsCompletedSuccessfully || !tcs.Task.Result)
                return;
            if (slot.Section != sec || slot.LoadReadyTcs != tcs || ReferenceEquals(slot, _current))
                return;

            try
            {
                var payload = slot.PendingSettings ?? _lastSettingsPayload;
                slot.PendingSettings = null;
                if (payload is not null)
                    await slot.Host.ApplySettingsAsync(payload);

                if (slot.Section != sec || slot.LoadReadyTcs != tcs || ReferenceEquals(slot, _current)) return;
                await ConfigureContinuousNeighborsAsync(slot.Host, sec);
                if (slot.Section != sec || slot.LoadReadyTcs != tcs || ReferenceEquals(slot, _current)) return;
                if (DecorateSectionBeforeReadyAsync is not null)
                    await DecorateSectionBeforeReadyAsync(slot.Host, sec);

                if (slot.Section != sec || slot.LoadReadyTcs != tcs || ReferenceEquals(slot, _current)) return;
                await slot.Host.ClearTransientOverlaysAsync();
                // Let reader.js flush any relayout() queued by settings/bubbles/glosses/translations
                await slot.Host.WaitForPaintAsync(frames: 2);
            }
            catch { }

            if (_disposed || IsSuppressed || slot.Section != sec || slot.LoadReadyTcs != tcs || ReferenceEquals(slot, _current))
            {
                if (IsSuppressed && !_disposed && slot.Section == sec && !ReferenceEquals(slot, _current))
                {
                    slot.Section = null;
                    slot.HtmlReady = false;
                    slot.IsReady = false;
                    slot.Layout = null;
                    _deferredPreloadSection = _current?.Section;
                }
                return;
            }

            if (slot.Layout is not null)
                await slot.Host.ScrollToSectionEdgeAsync(slot.JoinAtEnd);
            slot.IsReady = true;
        }
        finally
        {
            if (!_disposed && slot.LoadReadyTcs == tcs && (!slot.IsReady || IsSuppressed) && !ReferenceEquals(slot, _current))
                slot.View.Visibility = Visibility.Collapsed;
        }
    }

    /// <summary>
    /// Applies settings to the active slot AND any preloaded neighbor slots so chapter flips stay visually identical.
    /// In-flight unready slots store <see cref="Slot.PendingSettings"/> and apply them immediately on <c>ready</c>.
    /// </summary>
    public Task ApplySettingsAllAsync(object settingsPayload)
    {
        _lastSettingsPayload = settingsPayload;
        var tasks = new List<Task>();
        foreach (var s in _pool)
        {
            if (s.Host.IsInitialized && (ReferenceEquals(s, _current) || s.IsReady))
            {
                s.PendingSettings = null;
                tasks.Add(ApplySlotSettingsAsync(s, settingsPayload));
            }
            else if (s.Section is not null)
            {
                s.PendingSettings = settingsPayload;
            }
        }
        return Task.WhenAll(tasks);
    }

    public Task ForEachReadySlotAsync(Func<ReaderWebViewHost, uint, Task> action)
    {
        var tasks = new List<Task>();
        foreach (var s in _pool)
        {
            if (s.Host.IsInitialized && s.Section is uint sec && (ReferenceEquals(s, _current) || s.IsReady))
                tasks.Add(action(s.Host, sec));
        }
        return Task.WhenAll(tasks);
    }

    private async Task ApplySlotSettingsAsync(Slot slot, object settings)
    {
        uint? section = slot.Section;
        await slot.Host.ApplySettingsAsync(settings);
        if (!_disposed && section is uint sec && section == slot.Section)
            await ConfigureContinuousNeighborsAsync(slot.Host, sec);
    }

    private void OnSlotMessage(Slot slot, ReaderMessage msg)
    {
        if (_disposed) return;
        if (msg.Type is "ready" or "layout")
        {
            if (slot.Section != msg.Section) return;
            slot.Layout = new SectionLayout(msg.PageCount ?? 1, msg.SentencePages, msg.PageFirstSentence, msg.PageWidth ?? 0, msg.PageHeight ?? 0);
            if (msg.Type == "ready") slot.HtmlReady = true;
        }

        if (ReferenceEquals(slot, _current))
        {
            if (msg.Type == "ready")
            {
                slot.IsReady = true;
                slot.LoadReadyTcs?.TrySetResult(false);
                if (slot.PendingSettings is { } pending)
                {
                    slot.PendingSettings = null;
                    _ = slot.Host.ApplySettingsAsync(pending);
                }
            }
            MessageReceived?.Invoke(msg);
            return;
        }

        // Inactive slot: if a residual key/wheel event lands on an old Chromium HWND, still forward and restore focus to current!
        if (msg.Type is "winKey" or "wheel")
        {
            MessageReceived?.Invoke(msg);
            FocusActiveWebViewIfSafe(_current?.View);
            return;
        }

        if (msg.Type == "ready")
        {
            if (slot.LoadReadyTcs is { } tcs && tcs.TrySetResult(true))
                return;

            // Fallback if slot became ready outside PreloadSlotAsync
            var payload = slot.PendingSettings ?? _lastSettingsPayload;
            slot.PendingSettings = null;
            if (payload is not null)
                _ = slot.Host.ApplySettingsAsync(payload);
            _ = slot.Host.ClearTransientOverlaysAsync();
            slot.IsReady = true;
            if (slot.Layout is not null)
                _ = slot.Host.ScrollToSectionEdgeAsync(slot.JoinAtEnd);
        }
    }

    public void Dispose()
    {
        _disposed = true;
        foreach (var s in _pool)
        {
            s.LoadReadyTcs?.TrySetResult(false);
            s.Host.Dispose();
        }
        _pool.Clear();
    }
}
