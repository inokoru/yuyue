using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Windows.UI.Text;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Shelf;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Shell;

/// <summary>
/// Native Windows 11 single-window shell matching <c>prototype-win11</c>:
/// 40px Warm Mica Alt titlebar, fixed 54px top-left sidebar toggle icon (no logo),
/// bottom-attached 7px top-corner Win11 TabView strip seamlessly fusing active tabs
/// into Mica Base (Library/Settings), reading paper (Reader/PDF), or canvas (Audiobook),
/// pinned Library tab, closeable Settings tab, drag-reorder, tab tear-out, middle-click close,
/// closed-tab history (<c>Ctrl+Shift+T</c>), <c>F11</c> full-screen, mouse side-buttons,
/// and Windows 11 Taskbar Thumbnail Toolbar (<c>ITaskbarList3</c>).
/// </summary>
public sealed partial class MainWindow : Window, IDebugScreenshotCapable
{
    public enum ActiveTabSurfaceKind
    {
        MicaBase,
        Paper,
        Canvas,
    }

    public const double SidebarToggleSlotWidth = 54.0;

    /// <summary>
    /// Resolves which background surface the active bottom-attached Win11 tab should fuse into
    /// (matching <c>prototype-win11</c>: Mica Base for Library/Settings sidebar, Paper for Reader/PDF,
    /// Canvas for Audiobook or sidebar-less Settings).
    /// </summary>
    public static ActiveTabSurfaceKind ResolveActiveTabSurface(
        string? tabKind,
        bool hasPaperChrome,
        bool isLeftSidebarOpen)
    {
        if (hasPaperChrome)
            return ActiveTabSurfaceKind.Paper;
        if (isLeftSidebarOpen &&
            (string.Equals(tabKind, "library", StringComparison.OrdinalIgnoreCase)
             || string.Equals(tabKind, "settings", StringComparison.OrdinalIgnoreCase)))
            return ActiveTabSurfaceKind.MicaBase;
        return ActiveTabSurfaceKind.Canvas;
    }

    /// <summary>
    /// Returns true when the active tab sits directly over a full-width 1px top canvas/paper border
    /// and should extend 1px downward (y=40..41) to bridge the border seamlessly.
    /// </summary>
    public static bool ShouldExtendActiveTabSeam(ActiveTabSurfaceKind surface, bool isLeftSidebarOpen) =>
        surface switch
        {
            ActiveTabSurfaceKind.Canvas => true,
            ActiveTabSurfaceKind.Paper => !isLeftSidebarOpen,
            _ => false,
        };

    /// <summary>
    /// Computes the horizontal scroll budget for the tab strip so many open tabs never crowd
    /// the '+' button or Windows 11 native caption buttons.
    /// </summary>
    public static double ComputeTabStripMaxWidth(
        double titleBarWidth,
        double leftSlotWidth = SidebarToggleSlotWidth,
        double addButtonTotalWidth = 34.0,
        double rightDragMinWidth = 168.0)
    {
        if (!double.IsFinite(titleBarWidth) || titleBarWidth <= 0)
            return double.PositiveInfinity;
        double left = double.IsFinite(leftSlotWidth) && leftSlotWidth > 0 ? leftSlotWidth : SidebarToggleSlotWidth;
        return Math.Max(120.0, titleBarWidth - left - addButtonTotalWidth - rightDragMinWidth);
    }

    public LibraryService Library { get; }
    public bool IsPrimaryShell { get; }

    private readonly List<ITabContent> _tabs = [];
    private readonly Dictionary<ITabContent, Action> _tabMetaHandlers = new();
    private readonly Dictionary<ITabContent, (int L10nRev, int TypoRev)> _appliedTabRev = new();
    private readonly Stack<SavedTabEntry> _closedTabHistory = new();

    private ITabContent? _activeTab;
    private ITabContent? _draggingTab;
    private bool _isFullScreen;
    private bool _closingInternally;
    private bool _suppressGeometryEvents;

    private DispatcherTimer? _toastTimer;
    private Action? _toastAction;
    private bool _dropOverlayVisible;
    private Storyboard? _dropOverlayAnim;
    private DispatcherTimer? _dropOverlayHideTimer;
    private (bool Dark, string TintId)? _dropOverlayThemeSig;
    private (string? Collection, int? FileCount)? _lastDropOverlayCopySig;
    private (double Left, double Top, double TopLeftRadius)? _lastDropOverlayBounds;
    private TaskbarThumbToolbar? _thumbToolbar;
    private IntPtr _hwnd;
    private bool _subclassAttached;
    private uint _wmTaskbarCreated;
    private bool _isHostOccluded;
    private int _visibilitySyncQueued;
    private DispatcherTimer? _shieldFollowUpTimer;
    private ActiveTabSurfaceKind _lastTabSurface = ActiveTabSurfaceKind.MicaBase;
    private bool _lastTabExtendSeam;

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool SetWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass, nuint dwRefData);

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool RemoveWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass);

    [DllImport("comctl32.dll")]
    private static extern IntPtr DefSubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RegisterWindowMessageW(string lpString);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern IntPtr GetAncestor(IntPtr hWnd, uint gaFlags);

    private delegate IntPtr SubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, nuint dwRefData);

    private const uint GA_ROOT = 2;
    private const nuint ShellSubclassId = 0x5959_5348;
    private const uint WM_SIZE = 0x0005;
    private const uint WM_ACTIVATE = 0x0006;
    private const uint WM_SHOWWINDOW = 0x0018;
    private const uint WM_COMMAND = 0x0111;
    private const uint WM_XBUTTONDOWN = 0x020B;
    private const uint WM_APPCOMMAND = 0x0319;
    private const uint WM_NCDESTROY = 0x0082;
    private const int THBN_CLICKED = 0x1800;
    private const int APPCOMMAND_BROWSER_BACKWARD = 1;
    private const int APPCOMMAND_BROWSER_FORWARD = 2;

    private static readonly SubclassProc s_subclassDelegate = ShellWndProc;
    private static readonly Dictionary<IntPtr, MainWindow> s_windowByHwnd = new();

    public IReadOnlyList<ITabContent> Tabs => _tabs;
    public ITabContent? ActiveTab => _activeTab;
    public bool IsSettingsOpen => _activeTab?.TabKind == "settings";
    public bool IsHostOccluded => _isHostOccluded;
    public XamlRoot? WindowXamlRoot => RootGrid.XamlRoot;

    internal static bool CanTearOutTab(bool isPinned, int tabCount, bool containsTab) =>
        !isPinned && containsTab && tabCount > 1;

    public bool CanTearOutTab(ITabContent? tab) =>
        tab is not null && CanTearOutTab(tab.IsPinned, _tabs.Count, _tabs.Contains(tab));

    internal static bool IsWindowOrDescendantForeground(IntPtr windowHwnd, IntPtr foregroundHwnd, IntPtr foregroundRootHwnd) =>
        windowHwnd != IntPtr.Zero
        && foregroundHwnd != IntPtr.Zero
        && (foregroundHwnd == windowHwnd || foregroundRootHwnd == windowHwnd);

    public bool IsForegroundWindow()
    {
        IntPtr hwnd = _hwnd;
        if (hwnd == IntPtr.Zero)
        {
            try { hwnd = WindowNative.GetWindowHandle(this); } catch { return false; }
        }
        if (hwnd == IntPtr.Zero) return false;
        IntPtr fg = GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        IntPtr root = fg == hwnd ? hwnd : GetAncestor(fg, GA_ROOT);
        return IsWindowOrDescendantForeground(hwnd, fg, root);
    }

    public Func<string, ITabContent>? SettingsTabFactory { get; set; }
    public Func<IReadOnlyList<string>, Task>? FilesDroppedHandler { get; set; }
    public event Action<MainWindow, ITabContent>? TabTearOutRequested;
    public event Action<MainWindow>? ShellWindowClosingToTray;

    public MainWindow(LibraryService library, bool isPrimaryShell = true, MainWindow? cascadeAnchor = null)
    {
        Library = library;
        IsPrimaryShell = isPrimaryShell;
        InitializeComponent();

        Title = L10n.T("语阅");
        // IMPORTANT: Use ONLY Window.ExtendsContentIntoTitleBar + Window.SetTitleBar(TabDragRegion).
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TabDragRegion);

        L10n.Skip(DropOverlayText);
        L10n.Skip(DropOverlaySubtitle);
        DropZoneDashedBorder.StrokeDashArray = new DoubleCollection { 5, 4 };
        ThemeHelper.ApplyElevation(DropOverlayFormatsCard, DropZoneSurface, z: 24f);

        RestoreInitialWindowPlacement(cascadeAnchor);

        AttachWin32Hooks();
        ApplyAppearance();

        AppWindow.Changed += OnAppWindowChanged;
        AppWindow.Closing += OnAppWindowClosing;
        Closed += OnWindowClosed;
        Library.SystemIntegration.PlaybackStateChanged += OnPlaybackStateChanged;
    }

    private void RestoreInitialWindowPlacement(MainWindow? cascadeAnchor)
    {
        _suppressGeometryEvents = true;
        try
        {
            var monitors = ThemeHelper.QueryMonitorWorkAreas(this);
            var saved = WindowPlacementMath.ReadMainWindowPlacement(Library.Prefs);
            ResolvedWindowBounds resolved;

            if (IsPrimaryShell)
            {
                resolved = WindowPlacementMath.ResolveMainWindowBounds(
                    saved,
                    WindowPlacementMath.MinMainWidthDip,
                    WindowPlacementMath.MinMainHeightDip,
                    monitors);
            }
            else
            {
                ScreenRect? anchorRestored = null;
                MonitorWorkArea? anchorMonitor = null;
                if (cascadeAnchor is not null)
                {
                    if (!cascadeAnchor._isFullScreen
                        && ThemeHelper.TryGetRestoredWindowSnapshot(cascadeAnchor, out var anchorRect, out _, out _, out _))
                    {
                        anchorRestored = anchorRect;
                    }
                    if (ThemeHelper.TryGetWindowMonitorWorkArea(cascadeAnchor, out var mon))
                        anchorMonitor = mon;
                }

                resolved = WindowPlacementMath.ResolveCascadedBounds(
                    anchorRestored,
                    anchorMonitor,
                    saved,
                    WindowPlacementMath.MinMainWidthDip,
                    WindowPlacementMath.MinMainHeightDip,
                    monitors);
            }

            ThemeHelper.ApplyResolvedWindowBounds(
                this,
                resolved,
                WindowPlacementMath.MinMainWidthDip,
                WindowPlacementMath.MinMainHeightDip);
        }
        catch
        {
            int fallbackW = Math.Max(WindowPlacementMath.MinMainWidthDip, Library.Prefs.MainWindowWidth);
            int fallbackH = Math.Max(WindowPlacementMath.MinMainHeightDip, Library.Prefs.MainWindowHeight);
            ThemeHelper.ResizeWindow(
                this,
                fallbackW,
                fallbackH,
                minWidthDip: WindowPlacementMath.MinMainWidthDip,
                minHeightDip: WindowPlacementMath.MinMainHeightDip);
            if (IsPrimaryShell && Library.Prefs.MainWindowMaximized && AppWindow.Presenter is OverlappedPresenter op)
            {
                try { op.Maximize(); } catch { }
            }
        }
        finally
        {
            _suppressGeometryEvents = false;
        }
    }

    private void AttachWin32Hooks()
    {
        try
        {
            _hwnd = WindowNative.GetWindowHandle(this);
            if (_hwnd == IntPtr.Zero) return;
            _wmTaskbarCreated = RegisterWindowMessageW("TaskbarButtonCreated");
            lock (s_windowByHwnd) s_windowByHwnd[_hwnd] = this;
            _subclassAttached = SetWindowSubclass(_hwnd, s_subclassDelegate, ShellSubclassId, 0);
            WebView2VirtualDesktopGuard.RegisterHostWindow(_hwnd, RequestVisibilityStateSync);
            _thumbToolbar = new TaskbarThumbToolbar(_hwnd);
            DispatcherQueue.TryEnqueue(UpdateTaskbarThumbToolbar);
        }
        catch { }
    }

    public void RequestVisibilityStateSync()
    {
        if (_hwnd == IntPtr.Zero) return;
        if (Interlocked.Exchange(ref _visibilitySyncQueued, 1) != 0) return;
        if (!DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.High, SyncWindowVisibilityState))
            Volatile.Write(ref _visibilitySyncQueued, 0);
    }

    private void SyncWindowVisibilityState()
    {
        Volatile.Write(ref _visibilitySyncQueued, 0);
        if (_hwnd == IntPtr.Zero) return;

        bool occluded = WebView2VirtualDesktopGuard.IsWindowEffectivelyHidden(_hwnd);
        if (occluded != _isHostOccluded)
        {
            _isHostOccluded = occluded;
            foreach (var tab in _tabs.ToArray())
            {
                try { tab.SetHostWindowHidden(occluded); } catch { }
            }

            if (occluded)
            {
                if (_shieldFollowUpTimer is null)
                {
                    _shieldFollowUpTimer = new DispatcherTimer
                    {
                        Interval = System.TimeSpan.FromMilliseconds(150),
                    };
                    _shieldFollowUpTimer.Tick += (_, _) =>
                    {
                        _shieldFollowUpTimer?.Stop();
                        WebView2VirtualDesktopGuard.SyncBrowserProcessShields();
                    };
                }
                _shieldFollowUpTimer.Stop();
                _shieldFollowUpTimer.Start();
            }
            else
            {
                _shieldFollowUpTimer?.Stop();
            }
        }

        WebView2VirtualDesktopGuard.SyncBrowserProcessShields();
    }

    private static IntPtr ShellWndProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, nuint dwRefData)
    {
        MainWindow? win;
        lock (s_windowByHwnd) s_windowByHwnd.TryGetValue(hWnd, out win);

        if (win is not null)
        {
            if (win._wmTaskbarCreated != 0 && uMsg == win._wmTaskbarCreated)
            {
                win.DispatcherQueue.TryEnqueue(() =>
                {
                    win._thumbToolbar?.Reset();
                    win.UpdateTaskbarThumbToolbar();
                });
            }
            else if (uMsg == WM_COMMAND)
            {
                int hi = (int)(((long)wParam >> 16) & 0xFFFF);
                int lo = (int)((long)wParam & 0xFFFF);
                if (hi == THBN_CLICKED)
                {
                    win.DispatcherQueue.TryEnqueue(() => win.HandleTaskbarThumbCommand((ushort)lo));
                    return IntPtr.Zero;
                }
            }
            else if (uMsg == WM_XBUTTONDOWN)
            {
                int btn = (int)(((long)wParam >> 16) & 0xFFFF);
                bool isBack = btn == 1;
                if (btn is 1 or 2)
                {
                    win.DispatcherQueue.TryEnqueue(() => win.HandleMouseBackForward(isBack));
                    return new IntPtr(1);
                }
            }
            else if (uMsg == WM_APPCOMMAND)
            {
                int cmd = (int)(((long)lParam >> 16) & 0x0FFF);
                if (cmd == APPCOMMAND_BROWSER_BACKWARD || cmd == APPCOMMAND_BROWSER_FORWARD)
                {
                    bool isBack = cmd == APPCOMMAND_BROWSER_BACKWARD;
                    win.DispatcherQueue.TryEnqueue(() => win.HandleMouseBackForward(isBack));
                    return new IntPtr(1);
                }
            }
            else if (uMsg is WM_SHOWWINDOW or WM_SIZE or WM_ACTIVATE)
            {
                win.RequestVisibilityStateSync();
            }
            else if (uMsg == WM_NCDESTROY)
            {
                WebView2VirtualDesktopGuard.UnregisterHostWindow(hWnd);
                lock (s_windowByHwnd) s_windowByHwnd.Remove(hWnd);
                RemoveWindowSubclass(hWnd, s_subclassDelegate, uIdSubclass);
            }
        }
        return DefSubclassProc(hWnd, uMsg, wParam, lParam);
    }

    private void HandleMouseBackForward(bool isBack)
    {
        _activeTab?.HandleMouseBackForward(isBack);
    }

    private void HandleTaskbarThumbCommand(ushort cmdId)
    {
        var src = App.CurrentApp.ActiveMiniPlayerSource;
        try
        {
            switch (cmdId)
            {
                case TaskbarThumbToolbar.IdPrev:
                    src?.SkipPrevious();
                    break;
                case TaskbarThumbToolbar.IdPlayPause:
                    if (App.CurrentApp.IsPodcastActiveAudioOwner())
                        Library.SystemIntegration.TogglePlaybackCallback?.Invoke();
                    else if (src is not null)
                        src.TogglePlayPause();
                    else
                        Library.SystemIntegration.TogglePlaybackCallback?.Invoke();
                    break;
                case TaskbarThumbToolbar.IdNext:
                    src?.SkipNext();
                    break;
            }
        }
        catch (ObjectDisposedException)
        {
            App.CurrentApp.ClearActiveMiniPlayerSource(src);
        }
    }

    private void OnPlaybackStateChanged()
    {
        DispatcherQueue.TryEnqueue(UpdateTaskbarThumbToolbar);
    }

    public void UpdateTaskbarThumbToolbar()
    {
        bool hasAudio = App.CurrentApp.ActiveMiniPlayerSource is not null
            || Library.SystemIntegration.TogglePlaybackCallback is not null;
        bool isPlaying = Library.SystemIntegration.IsAudioPlaying;
        _thumbToolbar?.EnsureAdded(hasAudio, isPlaying);
    }

    public void AddTab(ITabContent content, bool select = true, int insertIndex = -1)
    {
        if (_tabs.Contains(content))
        {
            if (select) SelectTab(content);
            return;
        }

        Action metaHandler = () => DispatcherQueue.TryEnqueue(() =>
        {
            if (!_tabs.Contains(content)) return;
            if (ReferenceEquals(content, _activeTab))
            {
                ApplyActiveTabChrome();
                UpdateWindowTitle();
            }
            else
            {
                RebuildTabStrip();
            }
        });
        _tabMetaHandlers[content] = metaHandler;
        content.TabMetaChanged += metaHandler;

        if (insertIndex >= 0 && insertIndex <= _tabs.Count)
            _tabs.Insert(insertIndex, content);
        else
            _tabs.Add(content);

        if (_isHostOccluded)
            content.SetHostWindowHidden(true);

        if (select)
            ActivateTab(content);
        else
        {
            content.OnTabDeactivated();
            RebuildTabStrip();
        }
    }

    public bool SelectTab(ITabContent content)
    {
        if (!_tabs.Contains(content)) return false;
        ActivateTab(content);
        return true;
    }

    public ITabContent? FindTabByBookId(string bookId) =>
        _tabs.FirstOrDefault(t => t.ContainsBookId(bookId));

    public ITabContent? FindPinnedLibraryTab() =>
        _tabs.FirstOrDefault(t => t.IsPinned && t.TabKind == "library");

    public async Task<bool> CloseTabAsync(ITabContent content, bool recordHistory = true)
    {
        if (content.IsPinned) return false;
        if (!_tabs.Contains(content)) return false;

        if (!await content.PrepareCloseAsync()) return false;

        if (recordHistory && content.SerializeTabState() is { } saved)
            _closedTabHistory.Push(saved);

        DetachTabInternal(content, disposeContent: true);

        if (!IsPrimaryShell && _tabs.Count == 0)
        {
            _closingInternally = true;
            Close();
        }
        return true;
    }

    public ITabContent? DetachTabForTransfer(ITabContent content)
    {
        if (!CanTearOutTab(content)) return null;
        DetachTabInternal(content, disposeContent: false);
        if (!IsPrimaryShell && _tabs.Count == 0)
        {
            _closingInternally = true;
            Close();
        }
        return content;
    }

    public bool CloseTabForTransfer(ITabContent content)
    {
        if (!CanTearOutTab(content)) return false;
        DetachTabInternal(content, disposeContent: true);
        if (!IsPrimaryShell && _tabs.Count == 0)
        {
            _closingInternally = true;
            Close();
        }
        return true;
    }

    private void DetachTabInternal(ITabContent content, bool disposeContent)
    {
        int idx = _tabs.IndexOf(content);
        bool wasActive = ReferenceEquals(_activeTab, content);
        if (ReferenceEquals(_draggingTab, content))
            _draggingTab = null;

        if (_tabMetaHandlers.Remove(content, out var metaHandler))
            content.TabMetaChanged -= metaHandler;
        _appliedTabRev.Remove(content);

        if (wasActive)
        {
            content.OnTabDeactivated();
            _activeTab = null;
        }
        ContentStage.Children.Remove(content.ViewElement);
        content.ViewElement.Visibility = Visibility.Visible;

        _tabs.Remove(content);

        if (disposeContent)
        {
            if (content is IMiniPlayerSource mps)
                App.CurrentApp.ClearActiveMiniPlayerSource(mps);
            try { content.Dispose(); } catch { }
        }

        if (wasActive && _tabs.Count > 0)
        {
            int nextIdx = Math.Clamp(idx - 1, 0, _tabs.Count - 1);
            ActivateTab(_tabs[nextIdx]);
        }
        else
        {
            RebuildTabStrip();
            if (_tabs.Count == 0) ApplyActiveTabChrome();
        }
    }

    private void EnsureTabTreeLocalized(ITabContent content)
    {
        var curRev = (L10n.Revision, UiTypography.Revision);
        if (_appliedTabRev.TryGetValue(content, out var applied) && applied == curRev)
            return;
        L10n.ApplyTree(content.ViewElement);
        _appliedTabRev[content] = curRev;
    }

    private void ShowTabElementOnStage(UIElement target)
    {
        bool mounted = false;
        foreach (var child in ContentStage.Children)
        {
            if (ReferenceEquals(child, target))
            {
                mounted = true;
                if (child.Visibility != Visibility.Visible)
                    child.Visibility = Visibility.Visible;
            }
            else if (child.Visibility != Visibility.Collapsed)
            {
                child.Visibility = Visibility.Collapsed;
            }
        }
        if (!mounted)
        {
            target.Visibility = Visibility.Visible;
            ContentStage.Children.Add(target);
        }
    }

    private void ActivateTab(ITabContent content)
    {
        if (ReferenceEquals(_activeTab, content))
        {
            ShowTabElementOnStage(content.ViewElement);
            EnsureTabTreeLocalized(content);
            ApplyActiveTabChrome();
            UpdateWindowTitle();
            return;
        }

        _activeTab?.OnTabDeactivated();
        _activeTab = content;
        ShowTabElementOnStage(content.ViewElement);
        EnsureTabTreeLocalized(content);
        content.OnTabActivated();
        content.SetFullScreenChrome(_isFullScreen);
        ApplyActiveTabChrome();
        UpdateWindowTitle();
    }

    private Color ComputeTitleBarVeilColor(bool appDark, PaperChromeTheme? paper)
    {
        if (paper is not null)
            return paper.TabStripBg;
        // Subtle Warm Mica Alt veil over Warm Mica Base (#F3EFE9 -> ~#EBE7E0 Light, #1C1B19 -> ~#161514 Dark),
        // matching prototype-win11 --mica-alt vs --mica-base while preserving live Windows 11 Mica translucency.
        return appDark
            ? Color.FromArgb(62, 0, 0, 0)
            : Color.FromArgb(14, 46, 40, 34);
    }

    private static Microsoft.UI.Xaml.Shapes.Path CreateInverseCornerCutout(double radius, bool isTopRight, Brush fill)
    {
        var figure = new PathFigure
        {
            StartPoint = new Windows.Foundation.Point(0, 0),
            IsClosed = true,
            IsFilled = true,
        };
        figure.Segments.Add(new LineSegment { Point = new Windows.Foundation.Point(radius, 0) });
        if (isTopRight)
        {
            figure.Segments.Add(new LineSegment { Point = new Windows.Foundation.Point(radius, radius) });
            figure.Segments.Add(new ArcSegment
            {
                Point = new Windows.Foundation.Point(0, 0),
                Size = new Windows.Foundation.Size(radius, radius),
                SweepDirection = SweepDirection.Counterclockwise,
                IsLargeArc = false,
            });
        }
        else
        {
            figure.Segments.Add(new ArcSegment
            {
                Point = new Windows.Foundation.Point(0, radius),
                Size = new Windows.Foundation.Size(radius, radius),
                SweepDirection = SweepDirection.Counterclockwise,
                IsLargeArc = false,
            });
        }
        var geo = new PathGeometry();
        geo.Figures.Add(figure);
        return new Microsoft.UI.Xaml.Shapes.Path
        {
            Width = radius,
            Height = radius,
            Data = geo,
            Fill = fill,
            IsHitTestVisible = false,
        };
    }

    private void RebuildTabStrip()
    {
        TabStripPanel.Children.Clear();

        bool appDark = ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        var paper = _activeTab?.ActivePaperChrome;
        bool isDark = paper?.IsDark ?? appDark;
        var p = ThemeHelper.Palette(isDark);
        var tc = ThemeHelper.TintColors(Library.Prefs.Tint, isDark);

        bool leftOpen = _activeTab?.IsLeftSidebarOpen == true;
        var surface = ResolveActiveTabSurface(_activeTab?.TabKind, paper is not null, leftOpen);
        bool extendSeam = ShouldExtendActiveTabSeam(surface, leftOpen);
        _lastTabSurface = surface;
        _lastTabExtendSeam = extendSeam;

        Color stripVeilColor = ComputeTitleBarVeilColor(appDark, paper);
        Brush activeBgBrush = surface switch
        {
            ActiveTabSurfaceKind.Paper => ThemeHelper.Brush(paper!.PaperBg),
            ActiveTabSurfaceKind.Canvas => ThemeHelper.Brush(isDark
                ? Color.FromArgb(255, 28, 26, 24)
                : Color.FromArgb(255, 249, 247, 243)),
            // MicaBase: Transparent reveals RootGrid's exact live Warm Mica Base directly into the sidebar below.
            _ => new SolidColorBrush(Colors.Transparent),
        };
        Color activeBorder = surface switch
        {
            ActiveTabSurfaceKind.Paper => paper!.Line,
            ActiveTabSurfaceKind.Canvas => isDark
                ? Color.FromArgb(255, 52, 49, 46)
                : Color.FromArgb(255, 228, 223, 216),
            _ => isDark
                ? Color.FromArgb(22, 255, 255, 255)
                : Color.FromArgb(22, 46, 40, 34),
        };
        Color hoverBg = paper is not null
            ? (paper.IsDark ? Color.FromArgb(20, 255, 255, 255) : Color.FromArgb(14, paper.Ink1.R, paper.Ink1.G, paper.Ink1.B))
            : (isDark ? Color.FromArgb(16, 255, 252, 245) : Color.FromArgb(12, 46, 40, 34));
        Color pressBg = paper is not null
            ? (paper.IsDark ? Color.FromArgb(30, 255, 255, 255) : Color.FromArgb(22, paper.Ink1.R, paper.Ink1.G, paper.Ink1.B))
            : (isDark ? Color.FromArgb(24, 255, 252, 245) : Color.FromArgb(21, 46, 40, 34));
        Color textPrimary = paper is not null ? paper.Ink1 : p.T1;
        Color textMuted = paper is not null ? paper.Ink2 : p.T2;
        Color sepColor = paper is not null
            ? Color.FromArgb(40, paper.Ink2.R, paper.Ink2.G, paper.Ink2.B)
            : (isDark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 46, 40, 34));

        // Update + button visual to match active strip
        AddTabBtn.Content = YYIcons.Make("plus", 12, ThemeHelper.Brush(textMuted));
        AddTabBtn.Resources["ButtonBackground"] = new SolidColorBrush(Colors.Transparent);
        AddTabBtn.Resources["ButtonBackgroundPointerOver"] = ThemeHelper.Brush(hoverBg);
        AddTabBtn.Resources["ButtonBackgroundPressed"] = ThemeHelper.Brush(pressBg);

        for (int i = 0; i < _tabs.Count; i++)
        {
            var tab = _tabs[i];
            bool active = ReferenceEquals(tab, _activeTab);
            bool nextActive = i + 1 < _tabs.Count && ReferenceEquals(_tabs[i + 1], _activeTab);
            bool showTrailingSep = !active && !nextActive;

            var tabItem = BuildTabItem(
                tab,
                isFirstTab: i == 0,
                active,
                extendSeam,
                showTrailingSep,
                stripVeilColor,
                activeBgBrush,
                activeBorder,
                hoverBg,
                pressBg,
                textPrimary,
                textMuted,
                sepColor,
                tc.Accent);
            TabStripPanel.Children.Add(tabItem);
        }
        UiTypography.ApplyTree(TabStripPanel);
    }

    private Grid BuildTabItem(
        ITabContent tab,
        bool isFirstTab,
        bool active,
        bool extendSeam,
        bool showTrailingSep,
        Color stripVeilColor,
        Brush activeBgBrush,
        Color activeBorder,
        Color hoverBg,
        Color pressBg,
        Color textPrimary,
        Color textMuted,
        Color sepColor,
        Color accentColor)
    {
        // prototype-win11: active tab icon uses accent color; inactive uses muted ink at subtle opacity.
        Color iconFg = (active || tab.IsAudioPlaying) ? accentColor : textMuted;
        Color titleFg = active ? textPrimary : textMuted;

        var contentGrid = new Grid
        {
            ColumnSpacing = 7,
            HorizontalAlignment = tab.IsPinned ? HorizontalAlignment.Center : HorizontalAlignment.Stretch,
        };
        contentGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        contentGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = tab.IsPinned ? GridLength.Auto : new GridLength(1, GridUnitType.Star) });
        if (!tab.IsPinned)
            contentGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        string iconKey = tab.IsAudioPlaying ? "wave" : tab.TabIconName;
        var icon = YYIcons.Make(iconKey, 13.5, ThemeHelper.Brush(iconFg), filled: active && iconKey == "shelf");
        icon.VerticalAlignment = VerticalAlignment.Center;
        icon.Opacity = (active || tab.IsAudioPlaying) ? 1.0 : 0.80;
        contentGrid.Children.Add(icon);

        var titleTb = new TextBlock
        {
            Text = (tab.IsPinned || tab.TabKind == "settings") ? L10n.T(tab.TabTitle) : tab.TabTitle,
            FontSize = 12.5,
            FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = ThemeHelper.Brush(titleFg),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (!tab.IsPinned && tab.TabKind != "settings") L10n.Skip(titleTb);
        Grid.SetColumn(titleTb, 1);
        contentGrid.Children.Add(titleTb);

        Button? closeBtn = null;
        if (!tab.IsPinned)
        {
            double restCloseOpacity = active ? 0.62 : 0.55;
            closeBtn = new Button
            {
                Width = 19,
                Height = 19,
                MinWidth = 19,
                MinHeight = 19,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(4),
                BorderThickness = new Thickness(0),
                Background = new SolidColorBrush(Colors.Transparent),
                VerticalAlignment = VerticalAlignment.Center,
                UseSystemFocusVisuals = false,
                Opacity = restCloseOpacity,
                Content = YYIcons.Make("xmark", 9, ThemeHelper.Brush(textMuted)),
            };
            closeBtn.Resources["ButtonBackground"] = new SolidColorBrush(Colors.Transparent);
            closeBtn.Resources["ButtonBackgroundPointerOver"] = ThemeHelper.Brush(pressBg);
            closeBtn.Resources["ButtonBackgroundPressed"] = ThemeHelper.Brush(pressBg);
            closeBtn.Click += (_, _) => _ = CloseTabAsync(tab);
            Grid.SetColumn(closeBtn, 2);
            contentGrid.Children.Add(closeBtn);
        }

        const double tabCornerRadius = 7.0;
        double leftGap = isFirstTab ? 0 : 1;
        bool activeSeam = active && extendSeam;
        double bottomPad = activeSeam ? 1 : 0;

        // prototype-win11 .win-tab: 32px bottom-attached folder tab, 7px top corners, no bottom border.
        // First tab flushes left edge to x=54 so its 1px left border aligns 0px-exact with compact CanvasShell.
        var tabCard = new Border
        {
            Height = activeSeam ? 33 : 32,
            MinWidth = tab.IsPinned ? 78 : 112,
            MaxWidth = tab.IsPinned ? 96 : 204,
            Margin = new Thickness(leftGap, 0, 1, 0),
            Padding = tab.IsPinned
                ? new Thickness(12, 0, 12, bottomPad)
                : new Thickness(11, 0, 7, bottomPad),
            CornerRadius = new CornerRadius(tabCornerRadius, tabCornerRadius, 0, 0),
            Background = active ? activeBgBrush : new SolidColorBrush(Colors.Transparent),
            BorderBrush = active ? ThemeHelper.Brush(activeBorder) : new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(1, 1, 1, 0),
            VerticalAlignment = VerticalAlignment.Bottom,
            Child = contentGrid,
        };

        var stripVeilBrush = ThemeHelper.Brush(stripVeilColor);
        var hitHost = new Grid
        {
            Height = activeSeam ? 41 : 40,
            VerticalAlignment = VerticalAlignment.Top,
            Background = active ? new SolidColorBrush(Colors.Transparent) : stripVeilBrush,
            CanDrag = !tab.IsPinned,
            AllowDrop = true,
        };

        if (active)
        {
            // Paint Mica Alt / Paper Chrome strictly OUTSIDE the active tab's 7,7,0,0 silhouette
            // so its interior lets live Warm Mica Base shine straight through into the sidebar with zero seam.
            hitHost.Children.Add(new Border
            {
                Height = 8,
                VerticalAlignment = VerticalAlignment.Top,
                Background = stripVeilBrush,
                IsHitTestVisible = false,
            });
            if (leftGap > 0)
            {
                hitHost.Children.Add(new Border
                {
                    Width = leftGap,
                    Height = 32,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 8, 0, 0),
                    Background = stripVeilBrush,
                    IsHitTestVisible = false,
                });
            }
            hitHost.Children.Add(new Border
            {
                Width = 1,
                Height = 32,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 8, 0, 0),
                Background = stripVeilBrush,
                IsHitTestVisible = false,
            });

            var tlCorner = CreateInverseCornerCutout(tabCornerRadius, isTopRight: false, stripVeilBrush);
            tlCorner.HorizontalAlignment = HorizontalAlignment.Left;
            tlCorner.VerticalAlignment = VerticalAlignment.Top;
            tlCorner.Margin = new Thickness(leftGap, 8, 0, 0);
            hitHost.Children.Add(tlCorner);

            var trCorner = CreateInverseCornerCutout(tabCornerRadius, isTopRight: true, stripVeilBrush);
            trCorner.HorizontalAlignment = HorizontalAlignment.Right;
            trCorner.VerticalAlignment = VerticalAlignment.Top;
            trCorner.Margin = new Thickness(0, 8, 1, 0);
            hitHost.Children.Add(trCorner);
        }

        hitHost.Children.Add(tabCard);

        if (showTrailingSep)
        {
            hitHost.Children.Add(new Border
            {
                Width = 1,
                Height = 14,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 9),
                Background = ThemeHelper.Brush(sepColor),
                IsHitTestVisible = false,
            });
        }

        hitHost.PointerEntered += (_, _) =>
        {
            if (!active)
            {
                tabCard.Background = ThemeHelper.Brush(hoverBg);
                titleTb.Foreground = ThemeHelper.Brush(textPrimary);
            }
            if (closeBtn is not null) closeBtn.Opacity = 0.95;
        };
        hitHost.PointerExited += (_, _) =>
        {
            if (!active)
            {
                tabCard.Background = new SolidColorBrush(Colors.Transparent);
                titleTb.Foreground = ThemeHelper.Brush(textMuted);
            }
            if (closeBtn is not null) closeBtn.Opacity = active ? 0.62 : 0.55;
        };
        hitHost.PointerPressed += (_, e) =>
        {
            if (e.Handled) return;
            var props = e.GetCurrentPoint(hitHost).Properties;
            if (!tab.IsPinned && props.IsMiddleButtonPressed)
            {
                e.Handled = true;
                _ = CloseTabAsync(tab);
                return;
            }
            if (props.IsLeftButtonPressed)
            {
                SelectTab(tab);
            }
        };

        // Drag-to-reorder tabs
        hitHost.DragStarting += (_, args) =>
        {
            _draggingTab = tab;
            args.Data.RequestedOperation = DataPackageOperation.Move;
        };
        hitHost.DropCompleted += (_, _) => _draggingTab = null;
        hitHost.DragOver += (_, args) =>
        {
            if (_draggingTab is not null && !ReferenceEquals(_draggingTab, tab))
            {
                args.AcceptedOperation = DataPackageOperation.Move;
                args.Handled = true;
            }
        };
        hitHost.Drop += (_, args) =>
        {
            if (_draggingTab is null || ReferenceEquals(_draggingTab, tab) || _draggingTab.IsPinned) return;
            int fromIdx = _tabs.IndexOf(_draggingTab);
            int toIdx = _tabs.IndexOf(tab);
            if (fromIdx >= 0 && toIdx >= 0)
            {
                int clampedTo = Math.Max(_tabs[0].IsPinned ? 1 : 0, toIdx);
                _tabs.RemoveAt(fromIdx);
                _tabs.Insert(clampedTo, _draggingTab);
                RebuildTabStrip();
            }
            _draggingTab = null;
            args.Handled = true;
        };

        // Native Windows 11 tab context menu
        hitHost.RightTapped += (_, e) =>
        {
            var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft };
            if (CanTearOutTab(tab))
            {
                var tearItem = new MenuFlyoutItem { Text = L10n.T("移至独立窗口") };
                tearItem.Click += (_, _) => TabTearOutRequested?.Invoke(this, tab);
                menu.Items.Add(tearItem);
                menu.Items.Add(new MenuFlyoutSeparator());
            }
            if (!tab.IsPinned)
            {
                var closeItem = new MenuFlyoutItem { Text = L10n.T("关闭标签页"), KeyboardAcceleratorTextOverride = "Ctrl+W" };
                closeItem.Click += (_, _) => _ = CloseTabAsync(tab);
                menu.Items.Add(closeItem);
            }
            if (_tabs.Any(t => !t.IsPinned && !ReferenceEquals(t, tab)))
            {
                var closeOthers = new MenuFlyoutItem { Text = L10n.T("关闭其他标签页") };
                closeOthers.Click += async (_, _) =>
                {
                    foreach (var other in _tabs.Where(t => !t.IsPinned && !ReferenceEquals(t, tab)).ToArray())
                        await CloseTabAsync(other);
                };
                menu.Items.Add(closeOthers);
            }
            if (_closedTabHistory.Count > 0)
            {
                menu.Items.Add(new MenuFlyoutSeparator());
                var reopenItem = new MenuFlyoutItem { Text = L10n.T("重新打开关闭的标签页"), KeyboardAcceleratorTextOverride = "Ctrl+Shift+T" };
                reopenItem.Click += (_, _) => ReopenLastClosedTab();
                menu.Items.Add(reopenItem);
            }
            if (menu.Items.Count > 0)
                menu.ShowAt(tabCard, e.GetPosition(tabCard));
        };

        return hitHost;
    }

    private void UpdateWindowTitle()
    {
        if (_activeTab is null || _activeTab.IsPinned)
        {
            Title = L10n.T("语阅");
        }
        else if (_activeTab.TabKind == "settings")
        {
            Title = L10n.T("设置 · 语阅");
        }
        else
        {
            Title = $"{_activeTab.TabTitle} · {L10n.T("语阅")}";
        }
        FullScreenTitleText.Text = Title;
    }

    public void ApplyAppearance()
    {
        var theme = Library.Prefs.ToElementTheme();
        RootGrid.RequestedTheme = theme;
        RootGrid.Language = UiTypography.ResolveWindowLanguageTag();
        bool dark = ThemeHelper.IsDark(theme);

        ThemeHelper.ConfigureWindowBackdrop(this, Library.Prefs.UseWarmMica);
        ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, dark, Library.Prefs.Tint);
        UiTypography.ApplyThemeFontResource(RootGrid.Resources);
        ThemeHelper.ConfigureTitleBar(this, dark);

        _dropOverlayThemeSig = null;
        _lastDropOverlayCopySig = null;
        ApplyDropOverlayTheme(_activeTab?.ActivePaperChrome?.IsDark ?? dark);

        foreach (var tab in _tabs)
            tab.OnAppearanceChanged();

        ApplyActiveTabChrome();
        L10n.ApplyTree(RootGrid);
        var curRev = (L10n.Revision, UiTypography.Revision);
        foreach (var tab in _tabs)
        {
            if (ContentStage.Children.Contains(tab.ViewElement))
                _appliedTabRev[tab] = curRev;
        }
    }

    /// <summary>
    /// Synchronizes the 40px top tabstrip and native Windows 11 caption buttons with either
    /// the active Reader/PDF tab's reading paper color or Warm Mica Alt.
    /// </summary>
    public void ApplyActiveTabChrome()
    {
        bool appDark = ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        var paper = _activeTab?.ActivePaperChrome;

        if (paper is not null)
        {
            TitleBarChrome.RequestedTheme = paper.IsDark ? ElementTheme.Dark : ElementTheme.Light;
            RootGrid.Background = ThemeHelper.Brush(paper.PaperBg);
            ThemeHelper.ConfigureTitleBarForPaper(this, paper.Ink1, paper.Ink2, paper.IsDark);
        }
        else
        {
            TitleBarChrome.RequestedTheme = Library.Prefs.ToElementTheme();
            Color micaBase = Library.Prefs.UseWarmMica
                ? (appDark ? Color.FromArgb(222, 28, 27, 25) : Color.FromArgb(216, 243, 239, 233))
                : (appDark ? Color.FromArgb(255, 28, 27, 25) : Color.FromArgb(255, 243, 239, 233));
            RootGrid.Background = ThemeHelper.Brush(micaBase);
            ThemeHelper.ConfigureTitleBar(this, appDark);
        }

        var veilBrush = ThemeHelper.Brush(ComputeTitleBarVeilColor(appDark, paper));
        TitleBarLeftSlot.Background = veilBrush;
        AddTabHost.Background = veilBrush;
        TabDragRegion.Background = veilBrush;

        SyncTitleBarLeftSlot(rebuildIfSurfaceChanged: false);
        RebuildTabStrip();
    }

    public void SyncTitleBarLeftSlot() => SyncTitleBarLeftSlot(rebuildIfSurfaceChanged: true);

    private void SyncTitleBarLeftSlot(bool rebuildIfSurfaceChanged)
    {
        bool appDark = ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        var paper = _activeTab?.ActivePaperChrome;
        bool isDark = paper?.IsDark ?? appDark;
        var p = ThemeHelper.Palette(isDark);
        var tc = ThemeHelper.TintColors(Library.Prefs.Tint, isDark);

        Color mutedFg = paper is not null ? paper.Ink2 : p.T2;
        bool supportsSidebar = _activeTab?.SupportsLeftSidebar == true;
        bool sidebarOpen = supportsSidebar && _activeTab!.IsLeftSidebarOpen;

        // Keep fixed 54px left slot coaxial with the 54px compact icon rail across every tab & sidebar state.
        TitleBarLeftSlotCol.Width = new GridLength(SidebarToggleSlotWidth);
        TitleBarLeftSlot.Visibility = Visibility.Visible;
        TabStripScroller.Margin = new Thickness(0);
        UpdateTabStripMaxWidth();

        SidebarToggleBtn.IsEnabled = supportsSidebar;
        SidebarToggleBtn.Content = YYIcons.Make("panel-left", 15, ThemeHelper.Brush(sidebarOpen ? tc.Accent : mutedFg));
        SidebarToggleBtn.Background = new SolidColorBrush(Colors.Transparent);
        ToolTipService.SetToolTip(
            SidebarToggleBtn,
            L10n.T(_activeTab?.LeftSidebarToolTip ?? "显示或隐藏侧栏 (Ctrl+B)"));

        if (rebuildIfSurfaceChanged)
        {
            var surface = ResolveActiveTabSurface(_activeTab?.TabKind, paper is not null, sidebarOpen);
            bool extendSeam = ShouldExtendActiveTabSeam(surface, sidebarOpen);
            if (surface != _lastTabSurface || extendSeam != _lastTabExtendSeam)
                RebuildTabStrip();
        }
    }

    private void UpdateTabStripMaxWidth()
    {
        double width = TitleBarChrome.ActualWidth;
        double budget = ComputeTabStripMaxWidth(width);
        TabStripScroller.MaxWidth = width > 0 ? Math.Min(budget, Math.Max(0, width - SidebarToggleSlotWidth - 34 - 168)) : budget;
    }

    private void TitleBarChrome_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        UpdateTabStripMaxWidth();
    }

    private void SidebarToggleBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_activeTab is { SupportsLeftSidebar: true })
        {
            _activeTab.ToggleLeftSidebar();
            SyncTitleBarLeftSlot();
        }
    }

    public void ShowSettings(string page = "general")
    {
        try { Activate(); } catch { }
        var existing = _tabs.FirstOrDefault(t => t.TabKind == "settings");
        if (existing is Yuyue.UI.Settings.SettingsView sv)
        {
            sv.NavigateTo(page);
            SelectTab(sv);
            return;
        }

        if (SettingsTabFactory is not null)
        {
            var newSettings = SettingsTabFactory(page);
            AddTab(newSettings, select: true);
        }
    }

    public void CloseSettings()
    {
        var existing = _tabs.FirstOrDefault(t => t.TabKind == "settings");
        if (existing is not null)
            _ = CloseTabAsync(existing, recordHistory: false);
        else if (FindPinnedLibraryTab() is { } lib)
            SelectTab(lib);
    }

    public void ToggleFullScreen() => SetFullScreen(!_isFullScreen);

    public void SetFullScreen(bool fullScreen)
    {
        if (_isFullScreen == fullScreen) return;
        if (fullScreen && IsPrimaryShell)
            SaveWindowGeometry(flush: false);

        _isFullScreen = fullScreen;
        _suppressGeometryEvents = true;
        try
        {
            AppWindow.SetPresenter(fullScreen
                ? AppWindowPresenterKind.FullScreen
                : AppWindowPresenterKind.Overlapped);
        }
        catch { }
        finally
        {
            _suppressGeometryEvents = false;
        }

        TitleBarRow.Height = fullScreen ? new GridLength(0) : new GridLength(40);
        TitleBarChrome.Visibility = fullScreen ? Visibility.Collapsed : Visibility.Visible;
        FullScreenPeekZone.Visibility = fullScreen ? Visibility.Visible : Visibility.Collapsed;
        if (!fullScreen) FullScreenPeekBar.Visibility = Visibility.Collapsed;

        foreach (var tab in _tabs)
            tab.SetFullScreenChrome(fullScreen);
        if (!fullScreen)
            SyncTitleBarLeftSlot();
    }

    public void ShowToast(string message, string? actionLabel = null, Action? action = null, int autoHideSeconds = 4)
    {
        bool dark = ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(Library.Prefs.Tint, !dark);
        // High-contrast inverted ink pill (matches macOS/Android UndoToast so feedback is unmistakable)
        Color pillBg = dark ? Color.FromArgb(246, 242, 239, 234) : Color.FromArgb(246, 35, 36, 39);
        Color pillFg = dark ? Color.FromArgb(255, 28, 27, 25) : Color.FromArgb(255, 250, 248, 244);
        Color pillEdge = dark ? Color.FromArgb(36, 0, 0, 0) : Color.FromArgb(32, 255, 255, 255);
        Color iconColor = dark ? Color.FromArgb(255, 42, 146, 92) : Color.FromArgb(255, 93, 206, 142);

        ShellToastBanner.Background = ThemeHelper.Brush(pillBg);
        ShellToastBanner.BorderBrush = ThemeHelper.Brush(pillEdge);
        ShellToastIcon.Content = YYIcons.Make("check-circle", 14.5, ThemeHelper.Brush(iconColor));
        ShellToastText.Foreground = ThemeHelper.Brush(pillFg);
        ShellToastText.Text = L10n.T(message);
        ShellToastActionBtn.Foreground = ThemeHelper.Brush(tc.Accent);
        _toastAction = action;
        if (!string.IsNullOrWhiteSpace(actionLabel) && action is not null)
        {
            ShellToastActionBtn.Content = L10n.T(actionLabel);
            ShellToastActionBtn.Visibility = Visibility.Visible;
        }
        else
        {
            ShellToastActionBtn.Visibility = Visibility.Collapsed;
        }
        ShellToastBanner.Visibility = Visibility.Visible;
        YYChrome.AnimateEntrance(ShellToastBanner, fromY: 10f, durationMs: 160);

        _toastTimer?.Stop();
        _toastTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(Math.Max(2, autoHideSeconds)) };
        _toastTimer.Tick += (_, _) =>
        {
            _toastTimer.Stop();
            ShellToastBanner.Visibility = Visibility.Collapsed;
        };
        _toastTimer.Start();
    }

    public List<SavedTabEntry> CaptureOpenTabsState()
    {
        var result = new List<SavedTabEntry>();
        foreach (var tab in _tabs)
        {
            if (tab.IsPinned) continue;
            if (tab.SerializeTabState() is { } entry)
                result.Add(entry);
        }
        return result;
    }

    public void ReopenLastClosedTab()
    {
        if (_closedTabHistory.Count == 0)
        {
            ShowToast("没有可恢复的最近关闭标签页");
            return;
        }
        var entry = _closedTabHistory.Pop();
        App.CurrentApp.OpenBook(entry.BookId);
    }

    private void AddTabBtn_Click(object sender, RoutedEventArgs e)
    {
        if (RootGrid.XamlRoot is { } xr)
            _ = QuickSearchDialog.ShowAsync(xr, Library, _activeTab?.BookId);
    }

    private void RootGrid_PreviewKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (ShortcutService.IsRecording)
            return;

        if (YYChrome.HasBlockingModalOrFlyoutOpen(RootGrid.XamlRoot))
        {
            if (e.Key == VirtualKey.Escape && YYChrome.TryHideTopmostContentDialog(RootGrid.XamlRoot))
                e.Handled = true;
            return;
        }

        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);
        bool inTextInput = FocusManager.GetFocusedElement(RootGrid.XamlRoot) is TextBox or PasswordBox or RichEditBox;

        string? globalAction = Library.Shortcuts.ResolveAction(e.Key, ctrl, shift, alt);
        if (globalAction == "toggle_immersive" && (!inTextInput || ctrl || alt || e.Key == VirtualKey.F11))
        {
            ToggleFullScreen();
            e.Handled = true;
            return;
        }
        if (globalAction == "quick_search" && (!inTextInput || ctrl || alt))
        {
            if (RootGrid.XamlRoot is { } xr)
                _ = QuickSearchDialog.ShowAsync(xr, Library, _activeTab?.BookId);
            e.Handled = true;
            return;
        }

        if (e.Key == VirtualKey.Escape)
        {
            if (IsSettingsOpen && !inTextInput)
            {
                CloseSettings();
                e.Handled = true;
                return;
            }
            if (!inTextInput && _activeTab is not null && _activeTab.HandleWindowKeyDown(e.Key, ctrl, shift, alt))
            {
                e.Handled = true;
                return;
            }
            if (_isFullScreen)
            {
                SetFullScreen(false);
                e.Handled = true;
                return;
            }
        }

        if (ctrl && !alt)
        {
            if (e.Key == VirtualKey.B && !shift)
            {
                if (_activeTab is { SupportsLeftSidebar: true })
                {
                    _activeTab.ToggleLeftSidebar();
                    SyncTitleBarLeftSlot();
                    e.Handled = true;
                    return;
                }
            }

            if (e.Key == (VirtualKey)188) // Ctrl+,
            {
                if (IsSettingsOpen) CloseSettings();
                else ShowSettings("general");
                e.Handled = true;
                return;
            }

            if (e.Key == VirtualKey.W && !shift)
            {
                if (_activeTab is not null && !_activeTab.IsPinned)
                {
                    _ = CloseTabAsync(_activeTab);
                    e.Handled = true;
                    return;
                }
            }

            if (e.Key == VirtualKey.T && shift)
            {
                ReopenLastClosedTab();
                e.Handled = true;
                return;
            }

            if (e.Key == VirtualKey.Tab && _tabs.Count > 1)
            {
                int cur = _activeTab is not null ? _tabs.IndexOf(_activeTab) : 0;
                int next = shift ? (cur - 1 + _tabs.Count) % _tabs.Count : (cur + 1) % _tabs.Count;
                SelectTab(_tabs[next]);
                e.Handled = true;
                return;
            }

            if (!shift && e.Key >= VirtualKey.Number1 && e.Key <= VirtualKey.Number9)
            {
                int num = (int)e.Key - (int)VirtualKey.Number1;
                if (e.Key == VirtualKey.Number9 && _tabs.Count > 0)
                    SelectTab(_tabs[^1]);
                else if (num < _tabs.Count)
                    SelectTab(_tabs[num]);
                e.Handled = true;
                return;
            }
        }

        if (!inTextInput && _activeTab is not null)
        {
            if (_activeTab.HandleWindowKeyDown(e.Key, ctrl, shift, alt))
                e.Handled = true;
        }
    }

    private static readonly string[] DropBookFormats = ["EPUB", "PDF", "TXT", "MD", "MOBI", "AZW3"];
    private static readonly string[] DropAudioFormats = ["M4B", "MP3", "M4A"];

    private static Color WithAlpha(Color c, double opacity) =>
        Color.FromArgb((byte)Math.Clamp((int)Math.Round(opacity * 255), 0, 255), c.R, c.G, c.B);

    private static bool IsDropReducedMotion()
    {
        try { return !new Windows.UI.ViewManagement.UISettings().AnimationsEnabled; }
        catch { return false; }
    }

    internal static (string Headline, string Subtitle, string DragCaption) FormatFileDropHintCopy(
        string? collection,
        int? fileCount = null)
    {
        string? col = string.IsNullOrWhiteSpace(collection) ? null : collection.Trim();
        string headline = fileCount is int n && n > 1
            ? L10n.T($"松开即可导入这 {n} 个文件")
            : col is not null
                ? L10n.T($"松开即可导入「{col}」")
                : L10n.T("松开即可导入书库");
        string subtitle = col is not null
            ? L10n.T($"放进「{col}」· 书名、作者和封面从文件里读出来，之后都能改")
            : L10n.T("放进「书架」· 书名、作者和封面从文件里读出来，之后都能改");
        string dragCaption = col is not null
            ? L10n.T($"放进「{col}」")
            : L10n.T("导入到语阅书库");
        return (headline, subtitle, dragCaption);
    }

    internal static (double Left, double Top, double TopLeftRadius) ComputeDropOverlayBounds(
        double leftInset,
        bool hasCanvasTopLeftRadius)
    {
        if (double.IsFinite(leftInset) && leftInset > 0)
            return (leftInset + 1.0, 1.0, hasCanvasTopLeftRadius ? 9.0 : 0.0);
        return (0.0, 0.0, 0.0);
    }

    private static Border MakeDropFormatChip(string label, YYPalette p) => new()
    {
        CornerRadius = new CornerRadius(4),
        Background = ThemeHelper.Brush(p.Inset),
        BorderBrush = ThemeHelper.Brush(p.Line),
        BorderThickness = new Thickness(1),
        Padding = new Thickness(7, 2.5, 7, 2.5),
        VerticalAlignment = VerticalAlignment.Center,
        Child = L10n.Skip(new TextBlock
        {
            Text = label,
            FontSize = 10.5,
            FontWeight = FontWeights.SemiBold,
            CharacterSpacing = 20,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        }),
    };

    private void ApplyDropOverlayTheme(bool dark)
    {
        var sig = (dark, Library.Prefs.TintId);
        if (_dropOverlayThemeSig == sig) return;
        _dropOverlayThemeSig = sig;

        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(Library.Prefs.Tint, dark);

        DropOverlay.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        DropOverlay.Background = ThemeHelper.Brush(dark
            ? Color.FromArgb(234, 26, 24, 22)
            : Color.FromArgb(234, 249, 247, 243));
        DropZoneSurface.Background = ThemeHelper.Brush(WithAlpha(tc.Accent, dark ? 0.065 : 0.035));
        DropZoneDashedBorder.Stroke = ThemeHelper.Brush(WithAlpha(tc.Accent, dark ? 0.72 : 0.66));

        DropOverlayIconBadge.Background = ThemeHelper.Brush(tc.AccentSoft);
        DropOverlayIconBadge.BorderBrush = ThemeHelper.Brush(WithAlpha(tc.Edge, dark ? 0.55 : 0.72));
        DropOverlayIcon.Content = YYIcons.Make("drop-import", 26, ThemeHelper.Brush(tc.Accent));

        DropOverlayText.Foreground = ThemeHelper.Brush(p.T1);
        DropOverlaySubtitle.Foreground = ThemeHelper.Brush(p.T2);
        DropOverlayFormatsCard.Background = ThemeHelper.Brush(p.Card);
        DropOverlayFormatsCard.BorderBrush = ThemeHelper.Brush(p.Line);
        DropFormatBookIcon.Content = YYIcons.Make("book-open", 12.5, ThemeHelper.Brush(p.T3));
        DropFormatAudioIcon.Content = YYIcons.Make("headphones", 12.5, ThemeHelper.Brush(p.T3));
        DropFormatBookLabel.Foreground = ThemeHelper.Brush(p.T2);
        DropFormatAudioLabel.Foreground = ThemeHelper.Brush(p.T2);
        DropFormatDivider.Background = ThemeHelper.Brush(p.Line);
        DropFormatExtraHint.Foreground = ThemeHelper.Brush(p.T3);
        DropOverlayCheckIcon.Content = YYIcons.Make("check-circle", 13.5, ThemeHelper.Brush(p.Ok));
        DropOverlayDedupText.Foreground = ThemeHelper.Brush(p.T2);

        DropFormatBookChips.Children.Clear();
        foreach (string fmt in DropBookFormats)
            DropFormatBookChips.Children.Add(MakeDropFormatChip(fmt, p));

        DropFormatAudioChips.Children.Clear();
        foreach (string fmt in DropAudioFormats)
            DropFormatAudioChips.Children.Add(MakeDropFormatChip(fmt, p));
    }

    internal void ConfigureFileDragUI(DragEventArgs e, string? collection, int? fileCount = null)
    {
        try
        {
            if (e.DragUIOverride is { } ui)
            {
                ui.Caption = FormatFileDropHintCopy(collection, fileCount).DragCaption;
                ui.IsCaptionVisible = true;
                ui.IsGlyphVisible = true;
                ui.IsContentVisible = true;
            }
        }
        catch { }
    }

    private void RootGrid_DragOver(object sender, DragEventArgs e)
    {
        if (!e.Handled && e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            string? col = _activeTab is Yuyue.UI.Library.LibraryView lv ? lv.ActiveCollectionName : null;
            e.AcceptedOperation = DataPackageOperation.Copy;
            ConfigureFileDragUI(e, col);
            ShowFileDropHint(col);
        }
    }

    internal void ShowFileDropHint(string? collection, int? fileCount = null)
    {
        _dropOverlayHideTimer?.Stop();

        bool dark = _activeTab?.ActivePaperChrome?.IsDark ?? ThemeHelper.IsDark(Library.Prefs.ToElementTheme());
        ApplyDropOverlayTheme(dark);

        double leftInset = 0;
        bool hasTopLeftRadius = false;
        if (_activeTab is Yuyue.UI.Library.LibraryView lv)
        {
            leftInset = lv.DropOverlayLeftInset;
            hasTopLeftRadius = !lv.IsNavCompact;
        }
        var bounds = ComputeDropOverlayBounds(leftInset, hasTopLeftRadius);
        if (_lastDropOverlayBounds != bounds)
        {
            _lastDropOverlayBounds = bounds;
            DropOverlay.Margin = new Thickness(bounds.Left, bounds.Top, 0, 0);
            DropOverlay.CornerRadius = new CornerRadius(bounds.TopLeftRadius, 0, 0, 0);
        }

        var copySig = (collection, fileCount);
        if (!_dropOverlayVisible || _lastDropOverlayCopySig != copySig)
        {
            _lastDropOverlayCopySig = copySig;
            var (headline, subtitle, _) = FormatFileDropHintCopy(collection, fileCount);
            DropOverlayText.Text = headline;
            DropOverlaySubtitle.Text = subtitle;
        }

        if (_dropOverlayVisible) return;
        _dropOverlayVisible = true;
        _dropOverlayAnim?.Stop();
        _dropOverlayAnim = null;
        DropOverlay.Visibility = Visibility.Visible;

        if (IsDropReducedMotion())
        {
            DropOverlay.Opacity = 1.0;
            DropOverlayHeroTranslate.Y = 0.0;
            return;
        }

        DropOverlayHeroTranslate.Y = 8.0;
        var sb = new Storyboard();

        var opAnim = new DoubleAnimation
        {
            To = 1.0,
            Duration = new Duration(System.TimeSpan.FromMilliseconds(150)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut },
        };
        Storyboard.SetTarget(opAnim, DropOverlay);
        Storyboard.SetTargetProperty(opAnim, "Opacity");
        sb.Children.Add(opAnim);

        var yAnim = new DoubleAnimation
        {
            To = 0.0,
            Duration = new Duration(System.TimeSpan.FromMilliseconds(170)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut },
        };
        Storyboard.SetTarget(yAnim, DropOverlayHeroTranslate);
        Storyboard.SetTargetProperty(yAnim, "Y");
        sb.Children.Add(yAnim);

        _dropOverlayAnim = sb;
        sb.Begin();
    }

    internal void ScheduleHideFileDropHint()
    {
        if (!_dropOverlayVisible && DropOverlay.Visibility == Visibility.Collapsed) return;
        _dropOverlayHideTimer?.Stop();
        _dropOverlayHideTimer ??= CreateDropOverlayHideTimer();
        _dropOverlayHideTimer.Start();
    }

    private DispatcherTimer CreateDropOverlayHideTimer()
    {
        var timer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(75) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            HideFileDropHint(immediate: false);
        };
        return timer;
    }

    internal void HideFileDropHint(bool immediate = false)
    {
        _dropOverlayHideTimer?.Stop();
        if (!_dropOverlayVisible && DropOverlay.Visibility == Visibility.Collapsed) return;

        _dropOverlayVisible = false;
        _dropOverlayAnim?.Stop();
        _dropOverlayAnim = null;

        if (immediate || IsDropReducedMotion())
        {
            DropOverlay.Opacity = 0.0;
            DropOverlayHeroTranslate.Y = 8.0;
            DropOverlay.Visibility = Visibility.Collapsed;
            return;
        }

        var sb = new Storyboard();

        var opAnim = new DoubleAnimation
        {
            To = 0.0,
            Duration = new Duration(System.TimeSpan.FromMilliseconds(110)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn },
        };
        Storyboard.SetTarget(opAnim, DropOverlay);
        Storyboard.SetTargetProperty(opAnim, "Opacity");
        sb.Children.Add(opAnim);

        var yAnim = new DoubleAnimation
        {
            To = 4.0,
            Duration = new Duration(System.TimeSpan.FromMilliseconds(110)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn },
        };
        Storyboard.SetTarget(yAnim, DropOverlayHeroTranslate);
        Storyboard.SetTargetProperty(yAnim, "Y");
        sb.Children.Add(yAnim);

        sb.Completed += (_, _) =>
        {
            if (!_dropOverlayVisible)
            {
                DropOverlay.Visibility = Visibility.Collapsed;
                DropOverlayHeroTranslate.Y = 8.0;
            }
        };
        _dropOverlayAnim = sb;
        sb.Begin();
    }

    private void RootGrid_DragLeave(object sender, DragEventArgs e) => ScheduleHideFileDropHint();

    private async void RootGrid_Drop(object sender, DragEventArgs e)
    {
        HideFileDropHint(immediate: true);
        if (e.Handled || !e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.Handled = true;
        var deferral = e.GetDeferral();
        List<string> paths;
        try
        {
            var items = await e.DataView.GetStorageItemsAsync();
            paths = items.Select(it => it.Path).Where(p => !string.IsNullOrEmpty(p)).ToList();
        }
        catch { return; }
        finally
        {
            deferral.Complete();
        }
        if (paths.Count > 0 && FilesDroppedHandler is not null)
            await FilesDroppedHandler(paths);
    }

    private void FullScreenPeek_Entered(object sender, PointerRoutedEventArgs e)
    {
        if (_isFullScreen) FullScreenPeekBar.Visibility = Visibility.Visible;
    }

    private void FullScreenPeek_Exited(object sender, PointerRoutedEventArgs e)
    {
        FullScreenPeekBar.Visibility = Visibility.Collapsed;
    }

    private void ExitFullScreen_Click(object sender, RoutedEventArgs e) => SetFullScreen(false);

    private void ShellToastAction_Click(object sender, RoutedEventArgs e)
    {
        ShellToastBanner.Visibility = Visibility.Collapsed;
        _toastTimer?.Stop();
        _toastAction?.Invoke();
    }

    private void OnAppWindowChanged(AppWindow sender, AppWindowChangedEventArgs args)
    {
        if (args.DidVisibilityChange || args.DidPresenterChange || args.DidPositionChange || args.DidSizeChange)
            RequestVisibilityStateSync();

        if (!IsPrimaryShell || _suppressGeometryEvents || _closingInternally || _isFullScreen)
            return;
        if (!args.DidPositionChange && !args.DidSizeChange && !args.DidPresenterChange)
            return;
        if (!sender.IsVisible || ThemeHelper.IsWindowMinimized(this))
            return;

        SaveWindowGeometry(flush: false);
    }

    private void OnAppWindowClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (IsPrimaryShell)
            SaveWindowGeometry(flush: true);

        if (!IsPrimaryShell || _closingInternally || App.CurrentApp.IsExitingApp)
            return;

        string behavior = Library.Prefs.CloseWindowBehavior;
        bool shouldHideToTray = behavior == "always_tray"
            || (behavior == "tray_when_playing" && Library.SystemIntegration.IsAudioPlaying)
            || (Library.Prefs.AutoLaunchOnLogin && behavior != "exit");

        if (shouldHideToTray)
        {
            args.Cancel = true;
            Library.SystemIntegration.EnsureTrayVisible(forceVisible: true);
            try { AppWindow.Hide(); } catch { }
            RequestVisibilityStateSync();
            ShellWindowClosingToTray?.Invoke(this);
            return;
        }

        if (Library.Prefs.RestoreLastTabs)
        {
            Library.Prefs.LastOpenTabs = CaptureOpenTabsState();
            Library.SavePrefs();
        }
    }

    public void SaveWindowGeometry(bool flush = true)
    {
        if (!IsPrimaryShell) return;
        try
        {
            var appWindow = AppWindow;
            bool skipCapture = appWindow is null
                || !appWindow.IsVisible
                || _isFullScreen
                || appWindow.Presenter?.Kind == AppWindowPresenterKind.FullScreen
                || ThemeHelper.IsWindowMinimized(this);

            if (skipCapture)
            {
                if (flush) Library.FlushPendingPrefs();
                return;
            }

            bool changed = false;
            if (appWindow!.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Maximized)
            {
                var current = WindowPlacementMath.ReadMainWindowPlacement(Library.Prefs);
                SavedWindowPlacement updated = ThemeHelper.TryGetWindowMonitorWorkArea(this, out var curMonitor)
                    ? WindowPlacementMath.UpdatePlacementForMaximizedMonitor(
                        current,
                        curMonitor,
                        ThemeHelper.QueryMonitorWorkAreas(this),
                        WindowPlacementMath.MinMainWidthDip,
                        WindowPlacementMath.MinMainHeightDip)
                    : current with { IsMaximized = true };
                changed = WindowPlacementMath.ApplyMainWindowPlacement(Library.Prefs, updated);
            }
            else if (ThemeHelper.TryGetRestoredWindowSnapshot(this, out var rect, out int wDip, out int hDip, out uint dpi))
            {
                var next = new SavedWindowPlacement(
                    X: rect.X,
                    Y: rect.Y,
                    WidthDip: wDip,
                    HeightDip: hDip,
                    PhysicalWidth: rect.Width,
                    PhysicalHeight: rect.Height,
                    SavedDpi: dpi,
                    IsMaximized: false);
                changed = WindowPlacementMath.ApplyMainWindowPlacement(Library.Prefs, next);
            }

            if (flush)
            {
                if (changed) Library.SavePrefs();
                else Library.FlushPendingPrefs();
            }
            else if (changed)
            {
                Library.SavePrefsDebounced(400);
            }
        }
        catch { }
    }

    private void OnWindowClosed(object sender, WindowEventArgs args)
    {
        try
        {
            AppWindow.Changed -= OnAppWindowChanged;
            AppWindow.Closing -= OnAppWindowClosing;
        }
        catch { }
        if (IsPrimaryShell)
            try { Library.FlushPendingPrefs(); } catch { }
        Library.SystemIntegration.PlaybackStateChanged -= OnPlaybackStateChanged;
        _toastTimer?.Stop();
        _shieldFollowUpTimer?.Stop();
        _shieldFollowUpTimer = null;
        _dropOverlayHideTimer?.Stop();
        _dropOverlayAnim?.Stop();
        _dropOverlayAnim = null;
        _thumbToolbar?.Dispose();
        if (_hwnd != IntPtr.Zero)
            WebView2VirtualDesktopGuard.UnregisterHostWindow(_hwnd);
        if (_subclassAttached && _hwnd != IntPtr.Zero)
        {
            lock (s_windowByHwnd) s_windowByHwnd.Remove(_hwnd);
            try { RemoveWindowSubclass(_hwnd, s_subclassDelegate, ShellSubclassId); } catch { }
        }
        _hwnd = IntPtr.Zero;
        foreach (var tab in _tabs.ToArray())
        {
            if (_tabMetaHandlers.Remove(tab, out var h))
                tab.TabMetaChanged -= h;
            if (tab is IMiniPlayerSource mps)
                App.CurrentApp.ClearActiveMiniPlayerSource(mps);
            try { tab.Dispose(); } catch { }
        }
        _tabMetaHandlers.Clear();
        _tabs.Clear();
    }

    public void ForceCloseWindow()
    {
        _closingInternally = true;
        Close();
    }

    public async Task<bool> SaveCompositeScreenshotAsync(string path)
    {
        try
        {
            var rtb = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
            await rtb.RenderAsync(RootGrid);
            var pixelBuffer = await rtb.GetPixelsAsync();
            byte[] dst = System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.ToArray(pixelBuffer);
            int dstW = rtb.PixelWidth;
            int dstH = rtb.PixelHeight;
            double scaleX = RootGrid.ActualWidth > 0 ? dstW / RootGrid.ActualWidth : 1.0;
            double scaleY = RootGrid.ActualHeight > 0 ? dstH / RootGrid.ActualHeight : 1.0;

            if (_activeTab is Yuyue.UI.Reader.ReaderTabView rtv)
            {
                foreach (var (hostEl, wvHost) in rtv.GetWebViewCaptureTargets())
                {
                    if (hostEl is not FrameworkElement fe || fe.ActualWidth < 20 || fe.ActualHeight < 20) continue;
                    string tmpPng = Path.Combine(Path.GetTempPath(), $"yuyue-wv-{Guid.NewGuid():N}.png");
                    try
                    {
                        await wvHost.CapturePreviewPngAsync(tmpPng);
                        if (!File.Exists(tmpPng)) continue;
                        var pt = fe.TransformToVisual(RootGrid).TransformPoint(new Windows.Foundation.Point(0, 0));
                        int ox = Math.Max(0, (int)Math.Round(pt.X * scaleX));
                        int oy = Math.Max(0, (int)Math.Round(pt.Y * scaleY));
                        int targetW = Math.Min(dstW - ox, (int)Math.Round(fe.ActualWidth * scaleX));
                        int targetH = Math.Min(dstH - oy, (int)Math.Round(fe.ActualHeight * scaleY));
                        if (targetW <= 0 || targetH <= 0) continue;

                        var sf = await Windows.Storage.StorageFile.GetFileFromPathAsync(tmpPng);
                        using var s = await sf.OpenReadAsync();
                        var dec = await Windows.Graphics.Imaging.BitmapDecoder.CreateAsync(s);
                        var tr = new Windows.Graphics.Imaging.BitmapTransform
                        {
                            ScaledWidth = (uint)targetW,
                            ScaledHeight = (uint)targetH,
                            InterpolationMode = Windows.Graphics.Imaging.BitmapInterpolationMode.Linear,
                        };
                        var pd = await dec.GetPixelDataAsync(
                            Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,
                            Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,
                            tr,
                            Windows.Graphics.Imaging.ExifOrientationMode.IgnoreExifOrientation,
                            Windows.Graphics.Imaging.ColorManagementMode.DoNotColorManage);
                        byte[] src = pd.DetachPixelData();
                        for (int y = 0; y < targetH; y++)
                        {
                            int srcRow = y * targetW * 4;
                            int dstRow = ((oy + y) * dstW + ox) * 4;
                            Buffer.BlockCopy(src, srcRow, dst, dstRow, targetW * 4);
                        }
                    }
                    catch { }
                    finally
                    {
                        try { if (File.Exists(tmpPng)) File.Delete(tmpPng); } catch { }
                    }
                }
            }

            // Composite any open modal ContentDialog or Flyout popup from PopupRoot over the window capture
            if (RootGrid.XamlRoot is { } xr)
            {
                foreach (var pop in VisualTreeHelper.GetOpenPopupsForXamlRoot(xr))
                {
                    if (pop.Child is not FrameworkElement fe || fe.ActualWidth < 20 || fe.ActualHeight < 20) continue;
                    bool isDialog = fe is ContentDialog;
                    try
                    {
                        var pRtb = new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
                        await pRtb.RenderAsync(fe);
                        var pBuf = await pRtb.GetPixelsAsync();
                        byte[] src = System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.ToArray(pBuf);
                        int pw = pRtb.PixelWidth;
                        int ph = pRtb.PixelHeight;
                        int ox, oy;
                        if (isDialog)
                        {
                            ox = Math.Max(0, (dstW - pw) / 2);
                            oy = Math.Max(0, (dstH - ph) / 2);
                            // Subtle Windows 11 modal smoke layer
                            for (int i = 0; i < dst.Length; i += 4)
                            {
                                dst[i] = (byte)(dst[i] * 0.72);
                                dst[i + 1] = (byte)(dst[i + 1] * 0.72);
                                dst[i + 2] = (byte)(dst[i + 2] * 0.72);
                            }
                        }
                        else
                        {
                            double rawX = pop.HorizontalOffset;
                            double rawY = pop.VerticalOffset;
                            try
                            {
                                var pt = fe.TransformToVisual(null).TransformPoint(new Windows.Foundation.Point(0, 0));
                                if (pt.X > 0 || pt.Y > 0) { rawX = pt.X; rawY = pt.Y; }
                            }
                            catch { }
                            ox = Math.Clamp((int)Math.Round(rawX * scaleX), 0, Math.Max(0, dstW - pw));
                            oy = Math.Clamp((int)Math.Round(rawY * scaleY), 0, Math.Max(0, dstH - ph));
                        }
                        int cw = Math.Min(pw, dstW - ox);
                        int ch = Math.Min(ph, dstH - oy);
                        for (int y = 0; y < ch; y++)
                        {
                            for (int x = 0; x < cw; x++)
                            {
                                int si = (y * pw + x) * 4;
                                int di = ((oy + y) * dstW + (ox + x)) * 4;
                                byte sa = src[si + 3];
                                if (sa == 0) continue;
                                int invA = 255 - sa;
                                dst[di] = (byte)Math.Min(255, src[si] + (dst[di] * invA) / 255);
                                dst[di + 1] = (byte)Math.Min(255, src[si + 1] + (dst[di + 1] * invA) / 255);
                                dst[di + 2] = (byte)Math.Min(255, src[si + 2] + (dst[di + 2] * invA) / 255);
                                dst[di + 3] = 255;
                            }
                        }
                    }
                    catch { }
                }
            }

            using var outStream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var enc = await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId, outStream);
            enc.SetPixelData(
                Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,
                Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,
                (uint)dstW, (uint)dstH, 96, 96, dst);
            await enc.FlushAsync();
            outStream.Seek(0);
            byte[] outBytes = new byte[outStream.Size];
            await outStream.ReadAsync(
                System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(outBytes),
                (uint)outBytes.Length,
                Windows.Storage.Streams.InputStreamOptions.None);
            await File.WriteAllBytesAsync(path, outBytes);
            return File.Exists(path);
        }
        catch
        {
            return false;
        }
    }
}
