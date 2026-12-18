using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Controls;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Reader;

/// <summary>
/// Brand-new native Windows 11 reading pane (<see cref="UserControl"/>).
/// Composable standalone OR side-by-side inside <see cref="ReaderTabView"/> for Dual-Book Split View.
/// Features paper-matched 40px topbar &amp; 28px watermark statusbar, docked resizable Left (TOC/Bookmarks/Search)
/// &amp; Right (Notes/AI Companion/Cast) panes, in-flow paper-matched Live TTS bar, Smart Space, Ctrl+Wheel zoom,
/// Alt+←/→ &amp; Mouse XButton navigation history, and 100% real ReaderPagerHost + AudioPlayer + CompanionClient engines.
/// </summary>
public sealed partial class ReaderPaneView : UserControl, IDisposable
{
    private MainWindow _ownerWindow;
    private ITabContent? _ownerTab;
    private readonly LibraryService _library;
    private readonly string _bookId;
    private Script? _appliedScript;
    private readonly bool _isSecondarySplitPane;

    private BookDetail _detail = null!;
    private ReaderSettings _settings = null!;
    private bool _ownSettings;
    private ReaderPagerHost _pager = null!;
    private AudioPlayer _audio = null!;

    private uint _currentSection;
    private int _currentPage;
    private int _currentSentence;
    private double _scrollProgress;
    private SectionLayout? _layout;
    private IReadOnlyList<string> _currentSentences = [];
    private bool _pendingEndOfSection;
    private int? _pendingJumpSentence;
    private (uint Section, string? Anchor)? _pendingTocTarget;
    private long _tocNavigation;
    private int? _pendingContinuousCarry;
    private long _sectionNavigation;
    private string? _pendingSearchHighlight;
    private TextSpan? _pendingSourceSpan;
    private readonly List<TextSpan> _pendingReadSpans = [];
    private readonly List<TextSpan> _deferredReadSpans = [];
    private string? _textRevisionDigest;
    private int _textRevisionEpoch;
    private Task? _revisionWarmTask;
    private Task _pendingFlushTask = Task.CompletedTask;
    private Position? _pendingCoverageReturn;
    private string? _pendingReadGeneration;
    private Position? _companionReturnSpot;
    private Position? _lastHeardSpot;
    private bool _autoListenOnReady;
    private bool _isFullScreen;
    private bool _disposed;
    private bool _initStarted;
    private bool _initializing;
    private DispatcherTimer? _settingsPushTimer;
    private bool _settingsPushPendingSave;
    private DispatcherTimer? _resizeGeometryTimer;

    // Docked pane state
    private bool _leftPaneOpen;
    private string _leftPaneTab = "toc"; // toc | bookmarks | search
    private double _leftPaneWidth = 260;

    private bool _rightPaneOpen;
    private string _rightPaneTab = "notes"; // notes | companion | cast
    private double _rightPaneWidth = CompanionDeckGeometry.DefaultSidebarWidth;
    private readonly HashSet<string> _expandedNoteIds = new();

    [StructLayout(LayoutKind.Sequential)]
    private struct Win32Point
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out Win32Point lpPoint);

    [DllImport("user32.dll")]
    private static extern bool ScreenToClient(IntPtr hWnd, ref Win32Point lpPoint);

    // Book Companion Floating / Sidebar display mode, detached OS window, and drag-dock state
    private CompanionDisplayMode _companionMode = CompanionDisplayMode.Sidebar;
    private CompanionFloatingWindow? _companionWindow;
    private bool _companionWindowBoundsInitialized;
    private bool _isTabActive = true;
    private bool _hostWindowHidden;
    private bool _suppressNextCompanionActivate;
    private UIElement? _companionDragCaptureElement;
    private Win32Point _companionDragStartScreenPt;
    private (int X, int Y) _companionDragStartWinPos;
    private double _companionDragGrabRatioX = 0.5;
    private double _companionDragGrabOffsetY = 22;
    private CompanionRect _companionFloatRect = new(0, 0, CompanionDeckGeometry.DefaultFloatWidth, CompanionDeckGeometry.DefaultFloatHeight);
    private bool _companionFloatRectInitialized;
    private bool _companionDragging;
    private bool _companionDragMoved;
    private bool _companionDragFromSidebar;
    private bool _companionLeftDockZone;
    private bool _companionDockArmed;
    private uint _companionDragPointerId;
    private CompanionHeaderDragStrip? _companionActiveDragStrip;
    private long _lastCompanionHeaderClickTick;
    private double _lastCompanionHeaderClickX;
    private double _lastCompanionHeaderClickY;
    private CompanionRect _companionResizeStartRect;

    // Navigation history stack (Alt+←/→ & mouse XButton1/XButton2) + macOS ReturnPill
    private readonly Stack<(uint Section, int Sentence)> _backStack = new();
    private readonly Stack<(uint Section, int Sentence)> _forwardStack = new();
    private (uint Section, int Sentence)? _returnFrom;
    private int _returnTurnsRemaining;

    // Foreign translation, dialogue bubbles, drama & context cards state
    private bool _translationsActive;
    private bool _translateOnly;
    private bool _bubblesOn;
    private bool _dramaModeOn;
    private bool _isTextVersion;
    private BubbleLine[] _sectionBubbles = [];
    private long? _previousOpenedAtMs;
    private bool _finishedPrompted;
    private Position? _recapPosition;
    private CancellationTokenSource? _translateCts;
    private CancellationTokenSource? _sentenceTransCts;
    private string? _lastSentenceTranslation;
    private bool _dictFullExpanded;
    private SyncMap? _pairedMap;
    private string? _pairedAudioBookId;

    // Reading time tracking
    private readonly DispatcherTimer _timeTracker;
    private DateTime _lastTimeTickUtc = DateTime.UtcNow;
    private uint _accumReadSec;
    private uint _accumListenSec;
    private DispatcherTimer? _alertTimer;
    private Action? _alertAction;
    private readonly BookOpeningIndicator _bookOpening = new();
    private readonly PageTurnOverlay _pageTurnOverlay = new();
    private long _pageTurnToken;
    private long _overlayTurnLoopOwnerToken;
    private bool _overlayTurnLoopActive;
    private bool _overlayTurnForward = true;
    private int _queuedOverlaySteps;
    private long _lastOverlayTurnEndTick;

    // Active paper chrome broadcast to MainWindow
    public PaperChromeTheme? CurrentPaperChrome { get; private set; }
    public string BookId => _bookId;
    public string BookTitle => _detail?.Summary.Title ?? "";
    public bool IsAudioPlaying => _audio?.IsPlaying == true;
    public bool IsLeftPaneOpen => _leftPaneOpen;

    public event Action? ChromeOrMetaChanged;
    public event Action? PaneActivated;
    public event Action<string>? RequestOpenSplitBook;
    public event Action? RequestCloseSplitPane;
    public event Action? RequestDetachWindow;

    public void SetOwnerWindow(MainWindow owner)
    {
        _ownerWindow = owner;
        _companionWindow?.AttachOwnerWindow(owner);
        SetHostWindowHidden(owner.IsHostOccluded);
    }

    public void SetHostWindowHidden(bool hidden)
    {
        if (_disposed || _hostWindowHidden == hidden) return;
        _hostWindowHidden = hidden;
        _pager?.SetHostWindowHidden(hidden);
        SyncDictEntryWebViewVisibility();
    }

    private void SyncDictEntryWebViewVisibility()
    {
        if (_disposed || !_dictFullExpanded) return;
        bool shouldShow = !_hostWindowHidden && _isTabActive && WordCard.Visibility == Visibility.Visible;
        DictEntryWebView.Visibility = shouldShow ? Visibility.Visible : Visibility.Collapsed;
    }

    public void OnTabActivated()
    {
        _isTabActive = true;
        _pager?.SetTabVisible(true);
        SyncDictEntryWebViewVisibility();
        if (CurrentPaperChrome is null)
            ApplyPaperAndChrome();
        if (IsCompanionFloatingActive)
        {
            _suppressNextCompanionActivate = true;
            ApplyDockedPanesLayout(refreshLeft: false, refreshRight: false, applyChrome: false);
        }
    }

    public void OnTabDeactivated()
    {
        _isTabActive = false;
        _pager?.SetTabVisible(false);
        SyncDictEntryWebViewVisibility();
        _companionWindow?.HideFloating();
    }

    public void SetOwnerTab(ITabContent ownerTab)
    {
        _ownerTab = ownerTab;
    }

    internal sealed class ReaderPaneTransferState
    {
        public required string BookId { get; init; }
        public required uint Section { get; init; }
        public required int Sentence { get; init; }
        public bool AutoListen { get; init; }
        public bool LeftPaneOpen { get; init; }
        public string LeftPaneTab { get; init; } = "toc";
        public double LeftPaneWidth { get; init; } = 260;
        public bool RightPaneOpen { get; init; }
        public string RightPaneTab { get; init; } = "notes";
        public double RightPaneWidth { get; init; } = CompanionDeckGeometry.DefaultSidebarWidth;
        public string InBookSearchQuery { get; init; } = "";
        public string TocFilterQuery { get; init; } = "";
        public string NotesPaneQuery { get; init; } = "";
        public string NotesPaneFilter { get; init; } = "all";
        public (uint Section, int Sentence)[] BackStack { get; init; } = [];
        public (uint Section, int Sentence)[] ForwardStack { get; init; } = [];
        public (uint Section, int Sentence)? ReturnFrom { get; init; }
        public int ReturnTurnsRemaining { get; init; }
        public bool ListenOnlyCoverVisible { get; init; }
        public CompanionChatMsg[] CompanionMessages { get; init; } = [];
        public string[] CompanionContextBookIds { get; init; } = [];
        public string CompanionDraft { get; init; } = "";
        public bool CompanionStrictTextOnly { get; init; }
        public CompanionClient.CompanionUserScope CompanionScope { get; init; } = CompanionClient.CompanionUserScope.Read;
    }

    internal static (uint Section, int Sentence)[] CaptureNavigationStack(Stack<(uint Section, int Sentence)> stack) =>
        stack.ToArray();

    internal static void RestoreNavigationStack(
        Stack<(uint Section, int Sentence)> target,
        IReadOnlyList<(uint Section, int Sentence)>? items)
    {
        target.Clear();
        if (items is null) return;
        for (int i = items.Count - 1; i >= 0; i--)
            target.Push(items[i]);
    }

    internal ReaderPaneTransferState CaptureTransferState() => new()
    {
        BookId = _bookId,
        Section = _currentSection,
        Sentence = CurrentReadingSentence(),
        AutoListen = IsAudioPlaying,
        LeftPaneOpen = _leftPaneOpen,
        LeftPaneTab = _leftPaneTab,
        LeftPaneWidth = _leftPaneWidth,
        RightPaneOpen = _rightPaneOpen,
        RightPaneTab = _rightPaneTab,
        RightPaneWidth = _rightPaneWidth,
        InBookSearchQuery = _inBookSearchQuery,
        TocFilterQuery = _tocFilterQuery,
        NotesPaneQuery = _notesPaneQuery,
        NotesPaneFilter = _notesPaneFilter,
        BackStack = CaptureNavigationStack(_backStack),
        ForwardStack = CaptureNavigationStack(_forwardStack),
        ReturnFrom = _returnFrom,
        ReturnTurnsRemaining = _returnTurnsRemaining,
        ListenOnlyCoverVisible = ListenOnlyCover.Visibility == Visibility.Visible,
        CompanionMessages = _companionMessages.ToArray(),
        CompanionContextBookIds = _companionContextBookIds.ToArray(),
        CompanionDraft = _companionDraft,
        CompanionStrictTextOnly = _companionStrictTextOnly,
        CompanionScope = _companionScope,
    };

    public ReaderPaneView(
        MainWindow ownerWindow,
        LibraryService library,
        string bookId,
        bool isSecondarySplitPane = false,
        bool autoListen = false,
        uint? initialSection = null,
        int? initialSentence = null,
        string? initialAskQuestion = null,
        string? initialSearchQuery = null)
        : this(
            ownerWindow,
            library,
            bookId,
            isSecondarySplitPane,
            autoListen,
            initialSection,
            initialSentence,
            initialAskQuestion,
            initialSearchQuery,
            transferState: null)
    {
    }

    internal ReaderPaneView(
        MainWindow ownerWindow,
        LibraryService library,
        string bookId,
        bool isSecondarySplitPane,
        bool autoListen,
        uint? initialSection,
        int? initialSentence,
        string? initialAskQuestion,
        string? initialSearchQuery,
        ReaderPaneTransferState? transferState)
    {
        _ownerWindow = ownerWindow;
        _library = library;
        _bookId = bookId;
        _isSecondarySplitPane = isSecondarySplitPane;
        _autoListenOnReady = autoListen || (transferState?.AutoListen == true);
        _pendingJumpSentence = initialSentence ?? transferState?.Sentence;
        _pendingSearchHighlight = initialSearchQuery;
        initialSection ??= transferState?.Section;

        InitializeComponent();

        L10n.Skip(TopBookTitleText);
        L10n.Skip(TopChapterText);
        L10n.Skip(TopPageText);
        L10n.Skip(SelectionNotePreviewText);
        L10n.Skip(WordHeadwordText);
        L10n.Skip(WordPhoneticText);
        L10n.Skip(WordMeaningText);
        L10n.Skip(WordSourceText);
        L10n.Skip(SentenceOrigText);
        L10n.Skip(SentenceTransText);
        L10n.Skip(InfoPopupBody);
        L10n.Skip(ListenOnlyTitle);
        L10n.Skip(TtsLiveSentenceText);
        L10n.Skip(CompanionSizeBadgeText);
        // Keep glyph-style toolbar icons (译 / Aa) locked to icon scale so they always align with adjacent vector icons.
        UiTypography.PreserveSize(TranslateBtn);
        UiTypography.PreserveSize(TypographyBtn);

        _detail = _library.GetBookDetail(bookId);
        _previousOpenedAtMs = _detail.Summary.OpenedAt;
        try { _appliedScript = _library.Core.BookScript(_bookId); } catch { _appliedScript = null; }
        try { _bubblesOn = !DramaSynthService.TemporarilyUnavailable && _library.Core.BookBubbles(_bookId); } catch { _bubblesOn = false; }
        try { _dramaModeOn = !DramaSynthService.TemporarilyUnavailable && _library.Core.DramaEnabled(_bookId); } catch { _dramaModeOn = false; }
        try { _isTextVersion = _library.Core.AudiobookIsTextVersion(_bookId); } catch { _isTextVersion = false; }
        LoadCompanionBookState();
        if (_library.Prefs.BookTranslateModes.TryGetValue(_bookId, out var savedMode) && savedMode is "bilingual" or "only")
        {
            _translationsActive = true;
            _translateOnly = savedMode == "only";
        }
        TranslateBtn.Visibility = CanTranslateBook() ? Visibility.Visible : Visibility.Collapsed;
        var perBook = _library.GetBookReaderSettings(bookId);
        _ownSettings = perBook is not null;
        _settings = perBook ?? _library.GetReaderSettings();

        _leftPaneWidth = Math.Clamp(_library.Prefs.ReaderLeftPaneWidth, 210, 400);
        _rightPaneWidth = Math.Clamp(_library.Prefs.ReaderPanelWidth, CompanionDeckGeometry.MinSidebarWidth, CompanionDeckGeometry.MaxSidebarWidth);
        _companionMode = CompanionDeckGeometry.ParseMode(_library.Prefs.CompanionDisplayMode);

        if (_isSecondarySplitPane)
        {
            SplitViewBtn.Visibility = Visibility.Collapsed;
            CloseSplitPaneBtn.Visibility = Visibility.Visible;
            LeftPaneBtn.Visibility = Visibility.Visible;
            LeftPaneCloseBtn.Visibility = Visibility.Visible;
        }
        else
        {
            LeftPaneBtn.Visibility = Visibility.Collapsed;
            LeftPaneCloseBtn.Visibility = Visibility.Collapsed;
            _leftPaneOpen = _library.Prefs.ReaderLeftPaneOpen;
            _leftPaneTab = string.IsNullOrWhiteSpace(_library.Prefs.ReaderLeftPaneTab) ? "toc" : _library.Prefs.ReaderLeftPaneTab;
        }

        // Determine starting position
        if (initialSection is uint sec)
        {
            _currentSection = sec;
        }
        else if (_library.GetProgress(bookId) is { } prog)
        {
            _currentSection = prog.Position.Section;
            _pendingJumpSentence ??= (int)prog.Position.Sentence;
        }
        else
        {
            _currentSection = _detail.Start;
        }

        // Initialize AudioPlayer & PagerHost
        InitAudioPlayer();
        _pager = new ReaderPagerHost(
            WebViewSlotHost,
            _library,
            _bookId,
            BuildGeometry,
            isHostWindowForeground: () => _ownerWindow?.IsForegroundWindow() ?? true);
        _hostWindowHidden = ownerWindow.IsHostOccluded;
        _pager.SetHostWindowHidden(_hostWindowHidden);
        _pager.SetTabVisible(_isTabActive);
        _pager.MessageReceived += OnReaderMessage;
        _pager.CurrentNavigationFailed += msg =>
        {
            _bookOpening.Stop();
            ShowReaderAlert(msg ?? "无法读取此书，文件可能已损坏", seconds: 6);
        };
        _pager.DecorateSectionBeforeReadyAsync = DecorateSectionHostAsync;
        int webSlotIndex = BookStage.Children.IndexOf(WebViewSlotHost);
        BookStage.Children.Insert(webSlotIndex >= 0 ? webSlotIndex + 1 : 1, _pageTurnOverlay);
        BookStage.Children.Insert(BookStage.Children.IndexOf(_pageTurnOverlay) + 1, _bookOpening);
        _pageTurnOverlay.ShouldHoldDestinationOnComplete = () =>
            _overlayTurnLoopActive
            && _overlayTurnLoopOwnerToken == _pageTurnToken
            && _queuedOverlaySteps != 0
            && (_queuedOverlaySteps > 0) == _overlayTurnForward;

        // Splitter wiring
        LeftSplitter.DragDelta += dx =>
        {
            _leftPaneWidth = Math.Clamp(_leftPaneWidth + dx, 200, 420);
            LeftPaneCol.Width = new GridLength(_leftPaneWidth);
        };
        LeftSplitter.DragCompleted += () =>
        {
            _library.Prefs.ReaderLeftPaneWidth = _leftPaneWidth;
            _library.SavePrefs();
            PushGeometryToReader();
        };
        RightSplitter.DragDelta += dx =>
        {
            double currentW = RightPaneCol.Width.Value > 0 ? RightPaneCol.Width.Value : _rightPaneWidth;
            _rightPaneWidth = CompanionDeckGeometry.ClampSidebarWidth(currentW - dx, WorkspaceGrid.ActualWidth);
            RightPaneCol.Width = new GridLength(_rightPaneWidth);
        };
        RightSplitter.DragCompleted += () =>
        {
            _library.Prefs.ReaderPanelWidth = _rightPaneWidth;
            _library.SavePrefs();
            PushGeometryToReader();
        };
        RightSplitter.ResetDoubleTapped += () =>
        {
            double defaultW = _rightPaneTab == "companion" ? CompanionDeckGeometry.DefaultSidebarWidth : 320;
            _rightPaneWidth = CompanionDeckGeometry.ClampSidebarWidth(defaultW, WorkspaceGrid.ActualWidth);
            RightPaneCol.Width = new GridLength(_rightPaneWidth);
            _library.Prefs.ReaderPanelWidth = _rightPaneWidth;
            _library.SavePrefs();
            PushGeometryToReader();
        };

        WorkspaceGrid.SizeChanged += WorkspaceGrid_SizeChanged;
        WorkspaceGrid.PointerMoved += WorkspaceGrid_PointerMoved;
        WorkspaceGrid.PointerReleased += WorkspaceGrid_PointerReleased;
        WorkspaceGrid.PointerCanceled += WorkspaceGrid_PointerReleased;
        WorkspaceGrid.PointerCaptureLost += WorkspaceGrid_PointerCaptureLost;
        ThemeHelper.ApplyElevation(CompanionFloatCard, BookStage, 28f);
        InitCompanionResizeHandles();

        BuildSleepTimerFlyout();
        InitFloatingBar();
        InitRestReminder();

        _timeTracker = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(30) };
        _timeTracker.Tick += (_, _) => OnTimeTrackerTick();
        _timeTracker.Start();

        if (transferState is not null)
        {
            _leftPaneOpen = transferState.LeftPaneOpen;
            _leftPaneTab = string.IsNullOrWhiteSpace(transferState.LeftPaneTab) ? "toc" : transferState.LeftPaneTab;
            _leftPaneWidth = Math.Clamp(transferState.LeftPaneWidth, 200, 420);
            _rightPaneOpen = transferState.RightPaneOpen;
            _rightPaneTab = string.IsNullOrWhiteSpace(transferState.RightPaneTab) ? "notes" : transferState.RightPaneTab;
            if (DramaSynthService.TemporarilyUnavailable && _rightPaneTab == "cast")
            {
                _rightPaneOpen = false;
                _rightPaneTab = "notes";
            }
            _rightPaneWidth = Math.Clamp(transferState.RightPaneWidth, CompanionDeckGeometry.MinSidebarWidth, CompanionDeckGeometry.MaxSidebarWidth);
            _tocFilterQuery = transferState.TocFilterQuery ?? "";
            _notesPaneQuery = transferState.NotesPaneQuery ?? "";
            _notesPaneFilter = string.IsNullOrWhiteSpace(transferState.NotesPaneFilter) ? "all" : transferState.NotesPaneFilter;
            _inBookSearchQuery = transferState.InBookSearchQuery ?? "";
            RestoreNavigationStack(_backStack, transferState.BackStack);
            RestoreNavigationStack(_forwardStack, transferState.ForwardStack);
            _returnFrom = transferState.ReturnFrom;
            _returnTurnsRemaining = transferState.ReturnTurnsRemaining;
            if (transferState.ListenOnlyCoverVisible)
                ListenOnlyCover.Visibility = Visibility.Visible;
            if (transferState.CompanionMessages.Length > 0)
                _companionMessages.AddRange(transferState.CompanionMessages);
            if (transferState.CompanionContextBookIds.Length > 0)
            {
                _companionContextBookIds.Clear();
                _companionContextBookIds.AddRange(transferState.CompanionContextBookIds);
            }
            _companionDraft = transferState.CompanionDraft ?? "";
            _companionStrictTextOnly = transferState.CompanionStrictTextOnly;
            _companionScope = transferState.CompanionScope;
            if (IsCompanionFloatingActive)
                _suppressNextCompanionActivate = true;
            if (_rightPaneOpen && _rightPaneTab == "companion")
                RefreshCompanionCoverageSummary();
            UpdateHistoryButtons();
        }

        ApplyPaperAndChrome();
        ApplyDockedPanesLayout();
        UpdateHeaderAndStatus();

        // Defer WebView2 creation until the control is in the live visual tree so XamlRoot
        // and the real window HWND exist (avoids premature dummy-HWND initialization).
        Loaded += (_, _) =>
        {
            if (_disposed || _initStarted) return;
            _initStarted = true;
            _ = InitializeReaderAsync(initialAskQuestion, transferState);
        };
    }

    private async Task InitializeReaderAsync(string? initialAskQuestion, ReaderPaneTransferState? transferState = null)
    {
        if (_disposed || _initializing || _pager.IsInitialized) return;
        _initializing = true;
        try
        {
            _bookOpening.Start(_library.Prefs.GlobalEinkMode || PaperAppearance.Resolve(_library, _settings).Preset == Paper.Eink);
            await _pager.InitializeAsync();
            if (_disposed) return;
            LoadSection(_currentSection);
            if (transferState is null)
            {
                CheckInitialContextCards();
            }
            else if (!string.IsNullOrWhiteSpace(transferState.InBookSearchQuery))
            {
                _ = RunInBookSearchAsync(transferState.InBookSearchQuery);
            }
            if (!string.IsNullOrWhiteSpace(initialAskQuestion))
            {
                OpenRightPane("companion");
                _ = SendCompanionQuestionAsync(initialAskQuestion);
            }
        }
        catch (Exception ex)
        {
            if (_disposed) return;
            _bookOpening.Stop();
            App.AppendCrashLog(
                _library.DataDir,
                "READER_INIT",
                $"book={_bookId} section={_currentSection} udf={ReaderWebViewHost.ActiveSharedUserDataDir ?? "(none)"} diag={(ex as WebView2InitException)?.DiagnosticDetail ?? ""}",
                ex);

            if (ex is WebView2InitException { IsMissingRuntime: true })
            {
                ShowReaderAlert(
                    UserErrorFormatter.Format(ex, "未检测到系统阅读组件（Microsoft Edge WebView2），请先安装后重启语阅"),
                    L10n.Tr("下载安装", "Install"),
                    () =>
                    {
                        try
                        {
                            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(ReaderWebViewHost.WebView2DownloadUrl)
                            {
                                UseShellExecute = true,
                            });
                        }
                        catch { }
                    },
                    seconds: 30);
            }
            else
            {
                ShowReaderAlert(
                    UserErrorFormatter.Format(ex, "阅读页面加载失败，请点击「重试」或重启语阅"),
                    L10n.Tr("重试", "Retry"),
                    () =>
                    {
                        if (_disposed || _initializing || _pager.IsInitialized) return;
                        ReaderWebViewHost.InvalidateSharedEnvironment();
                        _ = InitializeReaderAsync(initialAskQuestion);
                    },
                    seconds: 20);
            }
        }
        finally
        {
            _initializing = false;
        }
    }

    public void OnAppearanceChanged()
    {
        ApplyPaperAndChrome();
        PushSettingsToReader(save: false);
        if (_leftPaneOpen) RenderLeftPane();
        if (_rightPaneOpen) RenderRightPane();
    }

    public void ReloadReaderSettingsFromCore()
    {
        Font? prevFont = _settings.Font;
        string? prevFace = _settings.FontFace;
        var globalRs = _library.GetReaderSettings();
        var perBook = _library.GetBookReaderSettings(_bookId);
        _ownSettings = perBook is not null;
        if (perBook is not null)
        {
            _settings = perBook with
            {
                ReadHighlight = globalRs.ReadHighlight,
                ReadHighlightColor = globalRs.ReadHighlightColor,
            };
        }
        else
        {
            _settings = globalRs;
        }

        bool faceChanged = !string.Equals(prevFace, _settings.FontFace, StringComparison.OrdinalIgnoreCase)
            || (_settings.Font == Font.WenKai && prevFont != Font.WenKai);
        bool usesManagedFontFace = _settings.Font == Font.WenKai
            || (!string.IsNullOrWhiteSpace(_settings.FontFace)
                && !_settings.FontFace.StartsWith("local:", StringComparison.OrdinalIgnoreCase));

        ApplyPaperAndChrome();
        Script? nowScript = null;
        try { nowScript = _library.Core.BookScript(_bookId); } catch { }
        bool scriptChanged = nowScript != _appliedScript;
        if (scriptChanged)
        {
            ApplyOpenBookScript(nowScript);
            return;
        }
        if (faceChanged && usesManagedFontFace && _pager.IsInitialized)
        {
            _pendingJumpSentence = CurrentReadingSentence();
            _pendingEndOfSection = false;
            LoadSection(_currentSection, forceReload: true);
            return;
        }
        PushSettingsToReader(save: false);
        UpdateTtsBarVisuals();
        _ = RefreshColorLayersAsync();
    }

    /// <summary>
    /// Refresh the open book after its effective 简繁 changes: pages, spoken text,
    /// chapter titles, and an in-book search already in flight. The file is unchanged.
    /// </summary>
    private void ApplyOpenBookScript(Script? nowScript)
    {
        _appliedScript = nowScript;
        Interlocked.Increment(ref _textRevisionEpoch);
        _revisionWarmTask = null;
        _deferredReadSpans.Clear();
        _pendingReadSpans.Clear();
        _pendingReadGeneration = null;
        _textRevisionDigest = null;
        _lastHeardSpot = null;
        try { _detail = _library.GetBookDetail(_bookId); } catch { }
        DramaSynthService.InvalidateCast(_bookId);
        _audio.SetMetadata(_detail.Summary.Title, ResolveCurrentChapterTitle(), _detail.Summary.CoverPath);
        if (_pager.IsInitialized)
        {
            _pendingJumpSentence = CurrentReadingSentence();
            _pendingEndOfSection = false;
            LoadSection(_currentSection, forceReload: true, syncAudio: true);
        }
        else if (_speakingSentence >= 0)
        {
            _ = LoadSpokenSentencesAsync(_currentSection, _sectionNavigation, syncAudio: true);
        }
        if (!string.IsNullOrEmpty(_inBookSearchQuery))
            _ = RunInBookSearchAsync(_inBookSearchQuery);
        if (_leftPaneOpen && (_leftPaneTab != "search" || string.IsNullOrEmpty(_inBookSearchQuery)))
            RenderLeftPane();
        UpdateHeaderAndStatus();
    }

    public void ReloadVoicePrefs()
    {
        DramaSynthService.InvalidateCast(_bookId);
        string vid = _library.Prefs.GetVoiceForLanguage(_detail.Summary.Language);
        _audio.SetVoice(vid);
        _audio.SetRate(_library.Prefs.SpeechRate);
        UpdateTtsBarVisuals();
    }

    public void ReloadForeignPrefs()
    {
        if (_pager.IsInitialized)
        {
            _ = _pager.ApplySettingsAllAsync(new
            {
                glossSize = ColorRulesDialog.GlossSizeCss(_library.Prefs.GlossSize),
                glossColors = ColorRulesDialog.GlossColorsCss(_library.Prefs.GlossColor),
            });
        }
        _ = RefreshSectionOverlaysAsync();
    }

    public void SetFullScreenChrome(bool isFullScreen)
    {
        _isFullScreen = isFullScreen;
        TopBarRow.Height = isFullScreen ? new GridLength(0) : new GridLength(44);
        TopBar.Visibility = isFullScreen ? Visibility.Collapsed : Visibility.Visible;
        UpdateWorkspaceFrame();
        PushGeometryToReader();
    }

    private void UpdateWorkspaceFrame()
    {
        bool framedLeft = _leftPaneOpen && !_isSecondarySplitPane && !_isFullScreen;
        if (framedLeft)
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(10, 0, 0, 0);
            MainWorkspaceBorder.BorderThickness = new Thickness(1, 1, 0, 0);
        }
        else if (_leftPaneOpen)
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(0);
            MainWorkspaceBorder.BorderThickness = new Thickness(1, _isFullScreen ? 0 : 1, 0, 0);
        }
        else
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(0);
            MainWorkspaceBorder.BorderThickness = new Thickness(0, _isFullScreen ? 0 : 1, 0, 0);
        }
    }

    /// <summary>
    /// Computes the active reading paper palette and tints the TopBar, docked panes, TTS Bar, StatusBar,
    /// AND notifies <see cref="MainWindow"/> so the 38px TabView strip merges seamlessly with the paper!
    /// </summary>
    public void ApplyPaperAndChrome()
    {
        var resolved = PaperAppearance.Resolve(_library, _settings);
        YYPaper paper = YYPapers.FromId(PaperAppearance.PaperCssId(resolved.Preset));
        Color bg = paper.Bg;
        Color ink1 = paper.Ink;
        Color ink2 = paper.Ink2;
        Color line = paper.Line;
        bool pDark = paper.IsDark;

        if (resolved.Custom is { } cp)
        {
            try
            {
                var cols = YuyueCoreMethods.PaperColors(cp);
                bg = ParseHexColor(cols.Bg, bg);
                ink1 = ParseHexColor(cols.Ink, ink1);
                ink2 = ParseHexColor(cols.Ink2, ink2);
                line = ParseHexColor(cols.Line, line);
                pDark = cols.Dark;
            }
            catch { }
        }

        // Slightly deeper/warmer tab strip derived from paperBg so tabs look crafted from the same paper stock
        Color tabStripBg = ShiftColor(bg, pDark ? -5 : -7);
        Color sidePaneBg = ShiftColor(bg, pDark ? 4 : -3);

        CurrentPaperChrome = new PaperChromeTheme(bg, tabStripBg, ink1, ink2, line, pDark);
        _pageTurnOverlay.InvalidateSnapshots();

        RootGrid.RequestedTheme = pDark ? ElementTheme.Dark : ElementTheme.Light;
        ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, pDark, _library.Prefs.Tint);
        RootGrid.Background = ThemeHelper.Brush(tabStripBg);
        MainWorkspaceBorder.Background = ThemeHelper.Brush(bg);
        _bookOpening.Background = MainWorkspaceBorder.Background;
        MainWorkspaceBorder.BorderBrush = ThemeHelper.Brush(line);
        TopBar.Background = new SolidColorBrush(Colors.Transparent);
        TopBar.BorderBrush = ThemeHelper.Brush(line);
        StatusBarHost.Background = ThemeHelper.Brush(bg);
        StatusBarHost.BorderBrush = ThemeHelper.Brush(line);
        TtsBarHost.Background = ThemeHelper.Brush(sidePaneBg);
        TtsBarHost.BorderBrush = ThemeHelper.Brush(line);
        LeftPaneHost.Background = new SolidColorBrush(Colors.Transparent);
        RightPaneHost.Background = ThemeHelper.Brush(sidePaneBg);
        RightPaneHost.BorderBrush = ThemeHelper.Brush(line);
        var compPal = ThemeHelper.Palette(pDark);
        var compTint = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        CompanionFloatCard.Background = ThemeHelper.Brush(sidePaneBg);
        CompanionFloatCard.BorderBrush = ThemeHelper.Brush(pDark ? Color.FromArgb(255, 68, 64, 59) : line);
        _companionWindow?.ApplyPaperTheme(
            sidePaneBg,
            pDark ? Color.FromArgb(255, 68, 64, 59) : line,
            pDark,
            _library.Prefs.Tint);
        if (_companionWindow is not null && _companionWindow.BodyHost.Children.Count > 0)
            L10n.ApplyTree(_companionWindow.BodyHost);
        CompanionDockGhost.Background = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)42 : (byte)32, compTint.Accent.R, compTint.Accent.G, compTint.Accent.B));
        CompanionDockGhost.BorderBrush = ThemeHelper.Brush(compTint.Accent);
        CompanionDockGhostPill.Background = ThemeHelper.Brush(compPal.Card);
        CompanionDockGhostPill.BorderBrush = ThemeHelper.Brush(compTint.Edge);
        CompanionDockGhostLabel.Foreground = ThemeHelper.Brush(compTint.Accent);
        CompanionSizeBadge.Background = ThemeHelper.Brush(compPal.Card);
        CompanionSizeBadge.BorderBrush = ThemeHelper.Brush(compPal.Line);
        CompanionSizeBadgeText.Foreground = ThemeHelper.Brush(compPal.T2);
        ListenOnlyCover.Background = ThemeHelper.Brush(bg);
        UpdateWorkspaceFrame();

        var fg1 = ThemeHelper.Brush(ink1);
        var fg2 = ThemeHelper.Brush(ink2);
        var accent = ThemeHelper.Brush(ThemeHelper.TintColors(_library.Prefs.Tint, pDark).Accent);

        TopBookTitleText.Foreground = fg1;
        TopChapterSep.Foreground = fg2;
        TopChapterText.Foreground = fg2;
        TopPageSep.Foreground = fg2;
        TopPageText.Foreground = fg2;
        TopProgressPctText.Foreground = (resolved.Preset == Paper.Eink || _library.Prefs.GlobalEinkMode) ? fg1 : accent;
        TopProgressChevron.Content = YYIcons.Make("chevron-down", 10, fg2);
        TopBarDivider.Background = fg2;
        TopLeftSep.Background = fg2;
        StatusSep1.Background = fg2;
        StatusSep2.Background = fg2;
        StatusSep3.Background = fg2;
        StatusProgressText.Foreground = fg2;
        StatusFontSizeText.Foreground = fg2;
        StatusModeBtn.Foreground = fg2;
        StatusColBtn.Foreground = fg2;
        StatusPaperBtn.Foreground = fg2;
        TtsLiveSentenceText.Foreground = fg1;
        ListenOnlyTitle.Foreground = fg1;

        LeftPaneBtn.Content = YYIcons.Make("panel-left", 14.5, _leftPaneOpen ? accent : fg2);
        HistBackBtn.Content = YYIcons.Make("arrow-left", 14, fg2);
        HistFwdBtn.Content = YYIcons.Make("arrow-right", 14, fg2);
        IconRecapPill.Content = YYIcons.Make("clock-history", 14, accent);
        RecapTopPillLabel.Foreground = accent;
        TranslateBtnLabel.Foreground = _translationsActive ? accent : fg2;
        TranslateBtn.Background = _translationsActive
            ? ThemeHelper.Brush(ThemeHelper.TintColors(_library.Prefs.Tint, pDark).Soft)
            : new SolidColorBrush(Colors.Transparent);
        SearchBtn.Content = YYIcons.Make("search", 14.5, fg2);
        TypographyBtn.Foreground = fg2;
        TypographyBtnLabel.Foreground = fg2;
        ListenBtn.Content = YYIcons.Make("headphones", 14.5, IsAudioPlaying ? accent : fg2);
        SplitViewBtn.Content = YYIcons.Make("split-view", 14.5, fg2);
        MoreBtn.Content = YYIcons.Make("more", 14.5, fg2);
        CloseSplitPaneBtn.Content = YYIcons.Make("xmark", 12, fg2);
        ApplyReaderLightOverlays(pDark, resolved.Preset == Paper.Eink || _library.Prefs.GlobalEinkMode);
        RefreshTimerChrome();
        ApplyScrolledEdgeScrubberTheme();
        UpdateScrolledEdgeScrubberVisibility();
        UpdateReturnPillUI();

        IconTopNotes.Content = YYIcons.Make("square.and.pencil", 14.5, (_rightPaneOpen && _rightPaneTab == "notes") ? accent : fg2);
        LabelTopNotes.Foreground = (_rightPaneOpen && _rightPaneTab == "notes") ? accent : fg2;
        IconTopCompanion.Content = YYIcons.Make("sparkle", 14, (_rightPaneOpen && _rightPaneTab == "companion") ? accent : fg2);
        LabelTopCompanion.Foreground = (_rightPaneOpen && _rightPaneTab == "companion") ? accent : fg2;
        IconTopCast.Content = YYIcons.Make("cast", 15, (_rightPaneOpen && _rightPaneTab == "cast") ? accent : fg2);
        LabelTopCast.Foreground = (_rightPaneOpen && _rightPaneTab == "cast") ? accent : fg2;

        LeftPaneCloseBtn.Content = YYIcons.Make("xmark", 11.5, fg2);
        RefreshDeleteMarkButtonVisual(pDark, overlappingOnly: _editingMark is null && _overlappingSelectionMark is not null);
        WordShadowBtn.Visibility = Yuyue.Speech.OfflineVoiceControls.ShadowingFeatureEnabled ? Visibility.Visible : Visibility.Collapsed;
        WordShadowBtn.Content = YYIcons.Make("waveform", 12.5, fg2);
        WordSpeakBtn.Content = YYIcons.Make("speaker", 13, fg2);
        ListenOnlyIcon.Content = YYIcons.Make("headphones", 15, accent);

        TtsPrevBtn.Content = YYIcons.Make("chevron-left", 14, fg1);
        TtsNextBtn.Content = YYIcons.Make("chevron-right", 14, fg1);
        TtsPureBtn.Content = YYIcons.Make("eye-slash", 13.5, ListenOnlyCover.Visibility == Visibility.Visible ? accent : fg2);
        TtsPipBtn.Content = YYIcons.Make("pip", 13.5, fg2);
        TtsStopBtn.Content = YYIcons.Make("xmark", 12, fg2);
        TtsVoiceBtn.Background = ThemeHelper.Brush(ThemeHelper.TintColors(_library.Prefs.Tint, pDark).Soft);
        TtsVoiceLabel.Foreground = accent;
        TtsVoiceChevron.Foreground = accent;

        StatusPaperBtn.Content = L10n.T(resolved.Custom?.Name ?? paper.Name);
        StatusFontSizeText.Text = $"{Math.Round(_settings.FontSize)}px";
        StatusModeBtn.Content = L10n.T(IsVertical ? "竖排" : (EffectiveLayoutMode == LayoutMode.Scrolled ? "上下滚动" : "左右翻页"));
        StatusModeBtn.IsEnabled = !IsVertical;
        StatusColBtn.Content = L10n.T(EffectiveColumnCount() == 2 ? "双栏" : "单栏");
        StatusColBtn.IsEnabled = !IsVertical && EffectiveLayoutMode == LayoutMode.Paginated;

        ApplyFloatingBarTheme(bg, sidePaneBg, ink1, ink2, line, pDark, resolved.Preset == Paper.Eink || _library.Prefs.GlobalEinkMode);
        SyncBottomChromeMode();
        UpdateTtsBarVisuals();
        if (StepGuideHost.Visibility == Visibility.Visible)
            ShowStepGuideRibbon();
        L10n.ApplyTree(RootGrid);
        ChromeOrMetaChanged?.Invoke();
    }

    private void RootGrid_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        bool compact = e.NewSize.Width < 740;
        var vis = compact ? Visibility.Collapsed : Visibility.Visible;
        LabelTopNotes.Visibility = vis;
        LabelTopCompanion.Visibility = vis;
        LabelTopCast.Visibility = vis;
        NotesPaneBtn.Padding = compact ? new Thickness(6, 0, 6, 0) : new Thickness(8, 0, 8, 0);
        CompanionPaneBtn.Padding = compact ? new Thickness(6, 0, 6, 0) : new Thickness(8, 0, 8, 0);
        CastPaneBtn.Padding = compact ? new Thickness(6, 0, 6, 0) : new Thickness(8, 0, 8, 0);
        bool narrow = e.NewSize.Width < 560;
        TopBookTitleText.MaxWidth = narrow ? 72 : compact ? 150 : 210;
        ExtraReaderTools.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        HistoryTools.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        ReaderPills.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        TopBar.ColumnSpacing = narrow ? 2 : 6;
        TopBar.Padding = new Thickness(narrow ? 4 : 10, 0, narrow ? 4 : 10, 0);
        if (narrow && (_leftPaneOpen || (_rightPaneOpen && !IsCompanionFloatingActive)) && e.PreviousSize.Width >= 560)
        {
            _leftPaneOpen = false;
            if (!IsCompanionFloatingActive) _rightPaneOpen = false;
            ApplyDockedPanesLayout();
        }
    }

    private byte EffectiveColumnCount()
    {
        if (IsVertical || EffectiveLayoutMode == LayoutMode.Scrolled) return 1;
        if (!_library.Prefs.TwoColumns) return 1;
        double stageW = BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 960;
        // When both docked panes or Split View squeeze center stage below 820px, cleanly adapt to airy single-column!
        return stageW >= 820 ? (byte)2 : (byte)1;
    }

    private bool IsCompanionFloatingActive =>
        _rightPaneOpen && _rightPaneTab == "companion" && _companionMode == CompanionDisplayMode.Floating;

    private void InitCompanionResizeHandles()
    {
        (CompanionResizeHandle Handle, CompanionResizeEdge Edge)[] handles =
        [
            (CompanionResizeN, CompanionResizeEdge.North),
            (CompanionResizeS, CompanionResizeEdge.South),
            (CompanionResizeW, CompanionResizeEdge.West),
            (CompanionResizeE, CompanionResizeEdge.East),
            (CompanionResizeNW, CompanionResizeEdge.NorthWest),
            (CompanionResizeNE, CompanionResizeEdge.NorthEast),
            (CompanionResizeSW, CompanionResizeEdge.SouthWest),
            (CompanionResizeSE, CompanionResizeEdge.SouthEast),
        ];

        foreach (var (handle, edge) in handles)
        {
            handle.Edge = edge;
            handle.ResizeStarted += _ =>
            {
                EnsureCompanionFloatRect();
                _companionResizeStartRect = _companionFloatRect;
                CompanionSizeBadgeText.Text = $"{(int)_companionFloatRect.Width} × {(int)_companionFloatRect.Height}";
                CompanionSizeBadge.Visibility = Visibility.Visible;
            };
            handle.ResizeDelta += (resizeEdge, dx, dy) =>
            {
                double stageW = WorkspaceGrid.ActualWidth;
                double stageH = WorkspaceGrid.ActualHeight;
                _companionFloatRect = CompanionDeckGeometry.ApplyResize(_companionResizeStartRect, resizeEdge, dx, dy, stageW, stageH);
                ApplyCompanionFloatGeometry();
                CompanionSizeBadgeText.Text = $"{(int)_companionFloatRect.Width} × {(int)_companionFloatRect.Height}";
            };
            handle.ResizeCompleted += _ =>
            {
                CompanionSizeBadge.Visibility = Visibility.Collapsed;
                SaveCompanionFloatPrefs();
            };
            handle.ResetDoubleTapped += () =>
            {
                double stageW = WorkspaceGrid.ActualWidth;
                double stageH = WorkspaceGrid.ActualHeight;
                _companionFloatRect = CompanionDeckGeometry.DefaultFloatingRect(stageW, stageH);
                _companionFloatRectInitialized = true;
                ApplyCompanionFloatGeometry();
                SaveCompanionFloatPrefs();
            };
        }
    }

    private void EnsureCompanionFloatRect()
    {
        double stageW = WorkspaceGrid.ActualWidth;
        double stageH = WorkspaceGrid.ActualHeight;
        if (stageW <= 1 || stageH <= 1)
        {
            double w = _library.Prefs.CompanionFloatWidth is > 0 ? _library.Prefs.CompanionFloatWidth : CompanionDeckGeometry.DefaultFloatWidth;
            double h = _library.Prefs.CompanionFloatHeight is > 0 ? _library.Prefs.CompanionFloatHeight : CompanionDeckGeometry.DefaultFloatHeight;
            _companionFloatRect = new CompanionRect(
                _library.Prefs.CompanionFloatX ?? CompanionDeckGeometry.EdgeMargin,
                _library.Prefs.CompanionFloatY ?? CompanionDeckGeometry.EdgeMargin,
                w,
                h);
            return;
        }

        if (!_companionFloatRectInitialized)
        {
            _companionFloatRect = CompanionDeckGeometry.DefaultFloatingRect(
                stageW,
                stageH,
                _library.Prefs.CompanionFloatWidth,
                _library.Prefs.CompanionFloatHeight,
                _library.Prefs.CompanionFloatX,
                _library.Prefs.CompanionFloatY);
            _companionFloatRectInitialized = true;
        }
        else
        {
            _companionFloatRect = CompanionDeckGeometry.ClampFloatingRect(_companionFloatRect, stageW, stageH);
        }
    }

    private void ApplyCompanionFloatGeometry()
    {
        CompanionFloatHost.Width = _companionFloatRect.Width;
        CompanionFloatHost.Height = _companionFloatRect.Height;
        CompanionFloatHost.Margin = new Thickness(_companionFloatRect.X, _companionFloatRect.Y, 0, 0);
    }

    private CompanionFloatingWindow EnsureCompanionFloatingWindow()
    {
        if (_companionWindow is not null)
            return _companionWindow;

        var win = new CompanionFloatingWindow(_ownerWindow, _library);
        win.RequestCloseCompanion += () =>
        {
            _rightPaneOpen = false;
            ApplyDockedPanesLayout();
        };
        win.RequestResetDefaultSize += ResetCompanionFloatingDefaultSize;
        win.UserBoundsChanged += OnCompanionWindowUserBoundsChanged;
        win.RootGrid.PointerMoved += WorkspaceGrid_PointerMoved;
        win.RootGrid.PointerReleased += WorkspaceGrid_PointerReleased;
        win.RootGrid.PointerCanceled += WorkspaceGrid_PointerReleased;
        win.RootGrid.PointerCaptureLost += WorkspaceGrid_PointerCaptureLost;

        if (CurrentPaperChrome is { } chrome)
        {
            Color sidePaneBg = ShiftColor(chrome.PaperBg, chrome.IsDark ? 4 : -3);
            Color borderColor = chrome.IsDark ? Color.FromArgb(255, 68, 64, 59) : chrome.Line;
            win.ApplyPaperTheme(sidePaneBg, borderColor, chrome.IsDark, _library.Prefs.Tint);
        }

        _companionWindow = win;
        return win;
    }

    private CompanionDeckGeometry.ScreenRectInt GetOwnerWindowScreenBounds()
    {
        try
        {
            if (_ownerWindow.AppWindow is { } ownerApp && ownerApp.Size.Width > 0 && ownerApp.Size.Height > 0)
            {
                return new CompanionDeckGeometry.ScreenRectInt(
                    ownerApp.Position.X,
                    ownerApp.Position.Y,
                    ownerApp.Size.Width,
                    ownerApp.Size.Height);
            }
        }
        catch { }
        return new CompanionDeckGeometry.ScreenRectInt(160, 120, 1200, 800);
    }

    private double GetCompanionWindowScale() =>
        _companionWindow is not null
            ? ThemeHelper.GetWindowScale(_companionWindow)
            : ThemeHelper.GetWindowScale(_ownerWindow);

    private CompanionDeckGeometry.ScreenRectInt ResolveCompanionWindowScreenBounds()
    {
        double scale = GetCompanionWindowScale();
        var ownerBounds = GetOwnerWindowScreenBounds();
        var workAreas = CompanionFloatingWindow.QueryAllWorkAreas(_ownerWindow.AppWindow);
        double wDip = _library.Prefs.CompanionFloatWidth is > 0
            ? _library.Prefs.CompanionFloatWidth
            : CompanionDeckGeometry.DefaultFloatWidth;
        double hDip = _library.Prefs.CompanionFloatHeight is > 0
            ? _library.Prefs.CompanionFloatHeight
            : CompanionDeckGeometry.DefaultFloatHeight;

        return CompanionDeckGeometry.ResolveFloatingScreenBounds(
            wDip,
            hDip,
            _library.Prefs.CompanionFloatScreenX,
            _library.Prefs.CompanionFloatScreenY,
            scale,
            ownerBounds,
            workAreas);
    }

    private void OnCompanionWindowUserBoundsChanged(int screenX, int screenY, double widthDip, double heightDip)
    {
        if (_companionDragging) return;
        _library.Prefs.CompanionFloatScreenX = screenX;
        _library.Prefs.CompanionFloatScreenY = screenY;
        _library.Prefs.CompanionFloatWidth = widthDip;
        _library.Prefs.CompanionFloatHeight = heightDip;
        _library.SavePrefs();
    }

    private void ResetCompanionFloatingDefaultSize()
    {
        _library.Prefs.CompanionFloatWidth = CompanionDeckGeometry.DefaultFloatWidth;
        _library.Prefs.CompanionFloatHeight = CompanionDeckGeometry.DefaultFloatHeight;
        if (_companionWindow?.AppWindow is { } appWin)
        {
            _library.Prefs.CompanionFloatScreenX = appWin.Position.X;
            _library.Prefs.CompanionFloatScreenY = appWin.Position.Y;
        }
        _library.SavePrefs();

        if (_companionWindow is not null)
        {
            var bounds = ResolveCompanionWindowScreenBounds();
            _companionWindow.SetBounds(bounds);
            _library.Prefs.CompanionFloatScreenX = bounds.X;
            _library.Prefs.CompanionFloatScreenY = bounds.Y;
            _library.SavePrefs();
        }
    }

    private bool TryMapScreenPointToWorkspaceDip(Win32Point screenPt, out double stageX, out double stageY)
    {
        stageX = 0;
        stageY = 0;
        try
        {
            IntPtr ownerHwnd = WindowNative.GetWindowHandle(_ownerWindow);
            if (ownerHwnd == IntPtr.Zero) return false;
            var clientPt = screenPt;
            if (!ScreenToClient(ownerHwnd, ref clientPt)) return false;

            double ownerScale = ThemeHelper.GetWindowScale(_ownerWindow);
            double rootDipX = clientPt.X / ownerScale;
            double rootDipY = clientPt.Y / ownerScale;
            var wgOrigin = WorkspaceGrid.TransformToVisual(null).TransformPoint(new Windows.Foundation.Point(0, 0));
            stageX = rootDipX - wgOrigin.X;
            stageY = rootDipY - wgOrigin.Y;
            return true;
        }
        catch
        {
            return false;
        }
    }

    private void SaveCompanionFloatPrefs()
    {
        if (_companionWindow?.AppWindow is { } appWin && appWin.Size.Width > 100 && appWin.Size.Height > 100)
        {
            double scale = ThemeHelper.GetWindowScale(_companionWindow);
            _library.Prefs.CompanionFloatScreenX = appWin.Position.X;
            _library.Prefs.CompanionFloatScreenY = appWin.Position.Y;
            _library.Prefs.CompanionFloatWidth = Math.Max(CompanionDeckGeometry.MinWidth, Math.Round(appWin.Size.Width / scale));
            _library.Prefs.CompanionFloatHeight = Math.Max(CompanionDeckGeometry.MinHeight, Math.Round(appWin.Size.Height / scale));
        }
        else
        {
            _library.Prefs.CompanionFloatWidth = _companionFloatRect.Width;
            _library.Prefs.CompanionFloatHeight = _companionFloatRect.Height;
            _library.Prefs.CompanionFloatX = _companionFloatRect.X;
            _library.Prefs.CompanionFloatY = _companionFloatRect.Y;
        }
        _library.SavePrefs();
    }

    private void SetCompanionDisplayMode(CompanionDisplayMode mode, bool save = true)
    {
        if (_companionMode == mode && _rightPaneOpen && _rightPaneTab == "companion") return;
        _companionMode = mode;
        if (mode == CompanionDisplayMode.Floating)
            _companionWindowBoundsInitialized = false;
        if (save)
        {
            _library.Prefs.CompanionDisplayMode = CompanionDeckGeometry.ModeKey(mode);
            _library.SavePrefs();
        }
        ApplyDockedPanesLayout();
        if (mode == CompanionDisplayMode.Sidebar)
        {
            try { _ownerWindow.Activate(); } catch { }
        }
    }

    private void ToggleCompanionDisplayMode()
    {
        SetCompanionDisplayMode(_companionMode == CompanionDisplayMode.Floating
            ? CompanionDisplayMode.Sidebar
            : CompanionDisplayMode.Floating);
    }

    private void BeginCompanionHeaderDrag(CompanionHeaderDragStrip strip, PointerRoutedEventArgs e)
    {
        if (!_rightPaneOpen || _rightPaneTab != "companion") return;
        if (!GetCursorPos(out var screenPt)) return;

        long now = Environment.TickCount64;
        double clickDx = screenPt.X - _lastCompanionHeaderClickX;
        double clickDy = screenPt.Y - _lastCompanionHeaderClickY;
        if (now - _lastCompanionHeaderClickTick <= 400
            && Math.Sqrt(clickDx * clickDx + clickDy * clickDy) <= 8)
        {
            _lastCompanionHeaderClickTick = 0;
            e.Handled = true;
            ToggleCompanionDisplayMode();
            return;
        }

        _lastCompanionHeaderClickTick = now;
        _lastCompanionHeaderClickX = screenPt.X;
        _lastCompanionHeaderClickY = screenPt.Y;

        bool fromSidebar = _companionMode == CompanionDisplayMode.Sidebar;
        UIElement captureHost = fromSidebar
            ? WorkspaceGrid
            : (UIElement?)_companionWindow?.RootGrid ?? WorkspaceGrid;

        var localInStrip = e.GetCurrentPoint(strip).Position;
        double currentPaneWidth = fromSidebar
            ? Math.Max(1.0, RightPaneHost.ActualWidth)
            : Math.Max(1.0, _companionWindow?.RootGrid.ActualWidth ?? CompanionDeckGeometry.DefaultFloatWidth);

        _companionDragGrabRatioX = Math.Clamp(localInStrip.X / currentPaneWidth, 0.14, 0.86);
        _companionDragGrabOffsetY = Math.Clamp(localInStrip.Y, 6.0, 42.0);
        _companionDragStartScreenPt = screenPt;
        if (_companionWindow?.AppWindow is { } appWin)
            _companionDragStartWinPos = (appWin.Position.X, appWin.Position.Y);

        bool nearDockInitially = TryMapScreenPointToWorkspaceDip(screenPt, out double stX, out double stY)
            && CompanionDeckGeometry.IsNearRightEdgeDockZone(stX, stY, WorkspaceGrid.ActualWidth, WorkspaceGrid.ActualHeight);

        _companionDragging = true;
        _companionDragMoved = false;
        _companionDragFromSidebar = fromSidebar;
        _companionLeftDockZone = !fromSidebar && !nearDockInitially;
        _companionDockArmed = false;
        _companionDragPointerId = e.Pointer.PointerId;
        _companionActiveDragStrip = strip;
        _companionDragCaptureElement = captureHost;
        captureHost.CapturePointer(e.Pointer);
        e.Handled = true;
    }

    private double EffectiveRightPaneWidth() =>
        WorkspaceGrid.ActualWidth > 1
            ? CompanionDeckGeometry.ClampSidebarWidth(_rightPaneWidth, WorkspaceGrid.ActualWidth)
            : Math.Clamp(_rightPaneWidth, CompanionDeckGeometry.MinSidebarWidth, CompanionDeckGeometry.MaxSidebarWidth);

    private void WorkspaceGrid_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (_rightPaneOpen && !IsCompanionFloatingActive)
        {
            double clampedW = EffectiveRightPaneWidth();
            if (Math.Abs(RightPaneCol.Width.Value - clampedW) > 0.5)
                RightPaneCol.Width = new GridLength(clampedW);
        }
    }

    private void WorkspaceGrid_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!_companionDragging || e.Pointer.PointerId != _companionDragPointerId) return;
        if (!GetCursorPos(out var curScreenPt)) return;

        double scale = GetCompanionWindowScale();
        double dxDip = (curScreenPt.X - _companionDragStartScreenPt.X) / scale;
        double dyDip = (curScreenPt.Y - _companionDragStartScreenPt.Y) / scale;

        if (_companionDragFromSidebar)
        {
            if (!CompanionDeckGeometry.ShouldUndockOnDrag(dxDip, dyDip))
                return;

            _companionDragFromSidebar = false;
            _companionDragMoved = true;
            _lastCompanionHeaderClickTick = 0;

            var win = EnsureCompanionFloatingWindow();
            double winScale = ThemeHelper.GetWindowScale(win);
            double wDip = _library.Prefs.CompanionFloatWidth is > 0
                ? _library.Prefs.CompanionFloatWidth
                : CompanionDeckGeometry.DefaultFloatWidth;
            double hDip = _library.Prefs.CompanionFloatHeight is > 0
                ? _library.Prefs.CompanionFloatHeight
                : CompanionDeckGeometry.DefaultFloatHeight;
            int winW = Math.Max((int)Math.Round(CompanionDeckGeometry.MinWidth * winScale), (int)Math.Round(wDip * winScale));
            int winH = Math.Max((int)Math.Round(CompanionDeckGeometry.MinHeight * winScale), (int)Math.Round(hDip * winScale));

            int rawX = curScreenPt.X - (int)Math.Round(_companionDragGrabRatioX * winW);
            int rawY = curScreenPt.Y - (int)Math.Round(_companionDragGrabOffsetY * winScale);
            var workAreas = CompanionFloatingWindow.QueryAllWorkAreas(_ownerWindow.AppWindow);
            var (clampedX, clampedY) = CompanionDeckGeometry.ClampDraggedScreenOrigin(
                rawX, rawY, winW, winH, curScreenPt.X, curScreenPt.Y, winScale, workAreas);

            win.SetBounds(new CompanionDeckGeometry.ScreenRectInt(clampedX, clampedY, winW, winH));
            _companionWindowBoundsInitialized = true;
            _library.Prefs.CompanionFloatScreenX = clampedX;
            _library.Prefs.CompanionFloatScreenY = clampedY;

            _companionDragStartScreenPt = curScreenPt;
            _companionDragStartWinPos = (clampedX, clampedY);
            _companionLeftDockZone = false;
            _companionMode = CompanionDisplayMode.Floating;
            _library.Prefs.CompanionDisplayMode = CompanionDeckGeometry.ModeKey(_companionMode);
            _library.SavePrefs();
            ApplyDockedPanesLayout();
            e.Handled = true;
            return;
        }

        int dxPx = curScreenPt.X - _companionDragStartScreenPt.X;
        int dyPx = curScreenPt.Y - _companionDragStartScreenPt.Y;
        if (!_companionDragMoved && Math.Sqrt(dxDip * dxDip + dyDip * dyDip) < 2) return;
        if (!_companionDragMoved)
        {
            _companionDragMoved = true;
            _lastCompanionHeaderClickTick = 0;
            _companionActiveDragStrip?.SetDraggingCursor(true);
        }

        if (_companionWindow?.AppWindow is { } floatAppWin)
        {
            double winScale = ThemeHelper.GetWindowScale(_companionWindow);
            var workAreas = CompanionFloatingWindow.QueryAllWorkAreas(floatAppWin);
            var (clampedX, clampedY) = CompanionDeckGeometry.ClampDraggedScreenOrigin(
                _companionDragStartWinPos.X + dxPx,
                _companionDragStartWinPos.Y + dyPx,
                floatAppWin.Size.Width,
                floatAppWin.Size.Height,
                curScreenPt.X,
                curScreenPt.Y,
                winScale,
                workAreas);
            _companionWindow.MoveToScreenOrigin(clampedX, clampedY);
        }

        double stageW = WorkspaceGrid.ActualWidth;
        double stageH = WorkspaceGrid.ActualHeight;
        bool ownerVisible = _ownerWindow.AppWindow is { IsVisible: true } oApp
            && !(oApp.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized);

        bool armDock = false;
        if (ownerVisible && TryMapScreenPointToWorkspaceDip(curScreenPt, out double stageX, out double stageY))
        {
            if (!_companionLeftDockZone && !CompanionDeckGeometry.IsNearRightEdgeDockZone(stageX, stageY, stageW, stageH))
                _companionLeftDockZone = true;

            armDock = _companionLeftDockZone
                && CompanionDeckGeometry.ShouldArmRightEdgeDockInStage(stageX, stageY, stageW, stageH);
        }

        if (armDock != _companionDockArmed)
        {
            _companionDockArmed = armDock;
            CompanionDockGhost.Width = CompanionDeckGeometry.ClampSidebarWidth(_rightPaneWidth, stageW);
            CompanionDockGhost.Visibility = armDock ? Visibility.Visible : Visibility.Collapsed;
        }
        e.Handled = true;
    }

    private void FinishCompanionHeaderDrag(Pointer? pointer)
    {
        if (!_companionDragging) return;
        _companionDragging = false;
        _companionActiveDragStrip?.SetDraggingCursor(false);
        _companionActiveDragStrip = null;
        var capEl = _companionDragCaptureElement;
        _companionDragCaptureElement = null;
        if (pointer is not null && capEl is not null)
        {
            try { capEl.ReleasePointerCapture(pointer); } catch { }
        }
        bool shouldDock = _companionDockArmed;
        _companionDockArmed = false;
        CompanionDockGhost.Visibility = Visibility.Collapsed;

        if (shouldDock)
        {
            SetCompanionDisplayMode(CompanionDisplayMode.Sidebar);
        }
        else if (_companionDragMoved && _companionMode == CompanionDisplayMode.Floating)
        {
            SaveCompanionFloatPrefs();
            try { _companionWindow?.Activate(); } catch { }
        }
        _companionDragMoved = false;
        _companionDragFromSidebar = false;
    }

    private void WorkspaceGrid_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!_companionDragging || e.Pointer.PointerId != _companionDragPointerId) return;
        FinishCompanionHeaderDrag(e.Pointer);
        e.Handled = true;
    }

    private void WorkspaceGrid_PointerCaptureLost(object sender, PointerRoutedEventArgs e)
    {
        FinishCompanionHeaderDrag(null);
    }

    private void ApplyDockedPanesLayout(bool refreshLeft = true, bool refreshRight = true, bool applyChrome = true)
    {
        LeftPaneHost.Visibility = _leftPaneOpen ? Visibility.Visible : Visibility.Collapsed;
        LeftSplitter.Visibility = _leftPaneOpen ? Visibility.Visible : Visibility.Collapsed;
        LeftPaneCol.Width = _leftPaneOpen ? new GridLength(Math.Min(_leftPaneWidth, Math.Max(210, RootGrid.ActualWidth - 48))) : new GridLength(0);

        bool companionFloating = IsCompanionFloatingActive;
        bool rightDockedVisible = _rightPaneOpen && !companionFloating;

        RightPaneHost.Visibility = rightDockedVisible ? Visibility.Visible : Visibility.Collapsed;
        RightSplitter.Visibility = rightDockedVisible ? Visibility.Visible : Visibility.Collapsed;
        RightPaneCol.Width = rightDockedVisible ? new GridLength(Math.Min(EffectiveRightPaneWidth(), Math.Max(250, RootGrid.ActualWidth - 48))) : new GridLength(0);
        RightSplitterCol.Width = rightDockedVisible ? new GridLength(6) : new GridLength(0);

        // In-window float overlay stays collapsed; Floating mode runs in `CompanionFloatingWindow` outside the reader canvas.
        CompanionFloatHost.Visibility = Visibility.Collapsed;
        CompanionSizeBadge.Visibility = Visibility.Collapsed;
        if (!companionFloating)
            CompanionDockGhost.Visibility = Visibility.Collapsed;

        UpdateWorkspaceFrame();
        if (_leftPaneOpen && refreshLeft) RenderLeftPane();
        if (_rightPaneOpen)
        {
            if (refreshRight) RenderRightPane();
        }
        else
        {
            RightPaneBody.Children.Clear();
            CompanionFloatBody.Children.Clear();
            _companionWindow?.BodyHost.Children.Clear();
        }

        if (companionFloating && _isTabActive)
        {
            var win = EnsureCompanionFloatingWindow();
            if (!_companionWindowBoundsInitialized)
            {
                var bounds = ResolveCompanionWindowScreenBounds();
                win.SetBounds(bounds);
                _companionWindowBoundsInitialized = true;
            }
            bool activateNow = !_companionDragging && !_suppressNextCompanionActivate;
            _suppressNextCompanionActivate = false;
            win.ShowFloating(activate: activateNow);
        }
        else
        {
            _suppressNextCompanionActivate = false;
            _companionWindow?.HideFloating();
        }

        if (applyChrome) ApplyPaperAndChrome();
        PushGeometryToReader();
    }

    public void ToggleLeftPane()
    {
        _leftPaneOpen = !_leftPaneOpen;
        if (!_isSecondarySplitPane)
        {
            _library.Prefs.ReaderLeftPaneOpen = _leftPaneOpen;
            _library.SavePrefs();
        }
        ApplyDockedPanesLayout(refreshLeft: true, refreshRight: false);
    }

    public void OpenLeftPane(string tab)
    {
        _leftPaneTab = tab;
        _leftPaneOpen = true;
        if (!_isSecondarySplitPane)
        {
            _library.Prefs.ReaderLeftPaneOpen = true;
            _library.Prefs.ReaderLeftPaneTab = tab;
            _library.SavePrefs();
        }
        ApplyDockedPanesLayout(refreshLeft: true, refreshRight: false);
    }

    private async Task ShowDramaUnavailableDialogAsync(DramaUnavailableFeature feature)
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var (title, message) = DramaSynthService.GetUnavailableNotice(feature);
        await YYChrome.ShowNoticeAsync(xr, dark, title, message, tint: _library.Prefs.Tint);
    }

    public void OpenRightPane(string tab)
    {
        if (tab == "cast" && DramaSynthService.TemporarilyUnavailable)
        {
            _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.Cast);
            return;
        }
        _rightPaneTab = tab;
        _rightPaneOpen = true;
        if (tab == "companion") RefreshCompanionCoverageSummary();
        ApplyDockedPanesLayout(refreshLeft: false, refreshRight: true);
    }

    public void ConfigureDebugView(string? panel, bool showListenBar)
    {
        if (!string.IsNullOrWhiteSpace(panel))
        {
            if (panel is "toc" or "bookmarks" or "search") OpenLeftPane(panel);
            else if (panel is "notes" or "companion" or "cast") OpenRightPane(panel);
#if DEBUG
            else if (panel == "companion-demo")
            {
                _companionMessages.Clear();
                _companionMessages.Add(new CompanionChatMsg
                {
                    IsUser = true,
                    Text = "这一段里贾母和王夫人的对话透露了哪些细节？",
                    AskedSection = _currentSection,
                    AskedSentence = 0,
                });
                _companionMessages.Add(new CompanionChatMsg
                {
                    IsUser = false,
                    Text = "### 对话要点\n- **贾母精神好转**：吃了两剂药后便说「今日可大好了」[1]，还夸野鸡崽子汤受用。\n- **凤姐受宠细节**：王夫人点明这是*凤丫头*的孝心，贾母顺势称赞「难为他想着」[2]。\n> 看似家常闲话，实则通过 `饮食照料` 写活了荣国府的日常秩序。",
                    Sources =
                    [
                        new CompanionClient.CompanionSource(1, _currentSection, 2, "贾母道：“今日可大好了。方才你们送来野鸡崽子汤，我尝了一尝，倒有味儿。”"),
                        new CompanionClient.CompanionSource(2, _currentSection, 4, "贾母点头笑道：“难为他想着。若是还有生的，再炸上两块，咸浸浸的，吃粥有味儿。”"),
                    ],
                    FollowUps = ["凤姐平时还有哪些讨好贾母的桥段？", "这一回的庆寿有哪些伏笔？"],
                    AskedSection = _currentSection,
                    AskedSentence = 2,
                });
                OpenRightPane("companion");
            }
#endif
            else if (panel is "more" or "translate" or "typography")
            {
                string cap = panel;
                _ = OpenDebugFlyoutAfterDelayAsync(cap);
            }
        }
        if (showListenBar)
        {
            _ttsSessionActive = true;
            SyncBottomChromeMode();
            if (IsFloatingBottomBar)
                SetFloatingBarVisible(true, immediate: true);
            if (_audio.StepBySentence && !_library.Prefs.StepGuideSeen)
                ShowStepGuideRibbon();
            UpdateTtsBarVisuals();
        }
    }

    private async Task OpenDebugFlyoutAfterDelayAsync(string cap)
    {
        await Task.Delay(2400);
        if (_disposed) return;
#if DEBUG
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        FrameworkElement? content = cap switch
        {
            "more" => BuildMoreCardContent(() => { }),
            "translate" => BuildTranslateModeContent(() => { }),
            _ => null,
        };
        if (content is not null)
        {
            var previewShell = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = cap == "translate" ? new Thickness(0, 44, 290, 0) : new Thickness(0, 44, 14, 0),
                Child = content,
            };
            Grid.SetRowSpan(previewShell, 4);
            MainWorkspaceGrid.Children.Add(previewShell);
        }
#endif
    }

    public void JumpTo(uint section, int sentence, bool recordHistory = true)
    {
        _pendingCoverageReturn = null;
        if (recordHistory)
        {
            PushHistoryPoint();
            RecordReturnOrigin();
        }
        DismissOverlays();
        int clampedSent = Math.Max(0, sentence);
        if (section == _currentSection && _pager.IsInitialized)
        {
            _currentSentence = clampedSent;
            if (_settings.Mode == LayoutMode.Paginated && _layout is not null)
                _currentPage = Math.Clamp(_layout.PageOf(clampedSent), 0, Math.Max(0, _layout.PageCount - 1));
            _livePageTracker.Reset();
            UpdateHeaderAndStatus();
            _ = _pager.Current.ScrollToSentenceAsync(clampedSent, animated: false, align: "top");
            return;
        }
        _pendingJumpSentence = clampedSent;
        _pendingEndOfSection = false;
        LoadSection(section);
    }

    private void RecordReturnOrigin()
    {
        _returnTurnsRemaining = 3;
        if (_returnFrom is null)
        {
            int curSent = CurrentReadingSentence();
            _returnFrom = (_currentSection, curSent);
        }
        UpdateReturnPillUI();
        UpdateTocProgressHeader();
    }

    private void ReturnPill_Click(object sender, RoutedEventArgs e)
    {
        ReturnPillHost.Visibility = Visibility.Collapsed;
        if (_returnFrom is var (sec, sent))
        {
            _returnFrom = null;
            _returnTurnsRemaining = 0;
            JumpTo(sec, sent, recordHistory: false);
            UpdateTocProgressHeader();
        }
    }

    private void TickReturnPillTurn()
    {
        if (_returnFrom is null) return;
        _returnTurnsRemaining--;
        if (_returnTurnsRemaining <= 0)
        {
            _returnFrom = null;
            ReturnPillHost.Visibility = Visibility.Collapsed;
            UpdateTocProgressHeader();
        }
    }

    private double CalculateBookFraction(uint section, int sentence)
    {
        if (_detail is null) return 0;
        EnsureProgressCache();
        if (_totalTextUnits <= 0)
            return _detail.Sections.Length > 0 ? Math.Clamp((double)section / _detail.Sections.Length, 0, 1) : 0;

        int secIdx = Math.Clamp((int)section, 0, _detail.Sections.Length);
        double before = secIdx < _sectionUnitPrefix.Length ? _sectionUnitPrefix[secIdx] : _totalTextUnits;
        if (section < _detail.Sections.Length)
        {
            var cur = _detail.Sections[section];
            if (cur.Linear && cur.Kind == SectionKind.Text && cur.Sentences > 0)
                before += cur.Units * Math.Clamp((double)sentence / cur.Sentences, 0, 1);
        }
        return Math.Clamp(before / _totalTextUnits, 0, 1);
    }

    private int EstimateBookPage(uint section, int sentence)
    {
        if (_detail is null) return 1;
        EnsureProgressCache();
        if (_totalTextUnits <= 0) return (int)section + 1;
        double f = CalculateBookFraction(section, sentence);
        return ReaderProgressNavigation.EstimatedPage(f, TotalEstimatedBookPages());
    }

    public void AskCompanion(string question)
    {
        OpenRightPane("companion");
        _ = SendCompanionQuestionAsync(question);
    }

    public void HighlightSearch(string query)
    {
        _inBookSearchQuery = query.Trim();
        OpenLeftPane("search");
        _ = RunInBookSearchAsync(query);
    }

    private void ToggleLeftPaneTab(string tab)
    {
        if (_leftPaneOpen && _leftPaneTab == tab)
        {
            _leftPaneOpen = false;
            if (!_isSecondarySplitPane)
            {
                _library.Prefs.ReaderLeftPaneOpen = false;
                _library.SavePrefs();
            }
            ApplyDockedPanesLayout();
        }
        else
        {
            OpenLeftPane(tab);
        }
    }

    private void ToggleRightPaneTab(string tab)
    {
        if (_rightPaneOpen && _rightPaneTab == tab)
        {
            _rightPaneOpen = false;
            ApplyDockedPanesLayout();
        }
        else
        {
            OpenRightPane(tab);
        }
    }

    public bool HandleWindowKeyDown(VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        // Leave Space, arrows and Tab to the focused WinUI controls in the practice overlay.
        if (ShadowingOverlayHost.Visibility == Visibility.Visible)
        {
            if (key != VirtualKey.Escape) return false;
            CloseShadowingOverlay();
            return true;
        }

        if (ctrl && alt)
        {
            if (key == VirtualKey.T)
            {
                ToggleLeftPaneTab("toc");
                return true;
            }
            if (key == VirtualKey.N)
            {
                ToggleRightPaneTab("notes");
                return true;
            }
            if (key == VirtualKey.Up)
            {
                MoveToPreviousSection(joinAtEnd: false);
                return true;
            }
            if (key == VirtualKey.Down)
            {
                MoveToNextSection();
                return true;
            }
        }

        if (ctrl && !alt)
        {
            if (key == VirtualKey.Z && !shift)
                return TryUndoLastMarkAction();
            if (key == VirtualKey.A && _rightPaneOpen && _rightPaneTab == "notes" && _notesPaneSelecting
                && RootGrid.XamlRoot is { } aXr && FocusManager.GetFocusedElement(aXr) is not TextBox
                && _notesPaneVisibleEntries.Count > 0)
            {
                ToggleSelectAllNotesPane();
                return true;
            }
            if (key == VirtualKey.F)
            {
                OpenLeftPane("search");
                FocusLeftSearchBox();
                return true;
            }
            if (key == VirtualKey.D)
            {
                ToggleBookmarkAtCurrentPosition();
                return true;
            }
            if (key == VirtualKey.G)
            {
                OpenProgressJump(initialEditing: true);
                return true;
            }
            if (key == VirtualKey.I && !shift)
            {
                OpenBookInfo();
                return true;
            }
            if (key == VirtualKey.J && !shift)
            {
                ToggleRightPaneTab("companion");
                return true;
            }
            if (key == (VirtualKey)219) // Ctrl+[
            {
                if (_audio.IsPlaying || _ttsSessionActive)
                {
                    _audio.Previous();
                    return true;
                }
            }
            if (key == (VirtualKey)221) // Ctrl+]
            {
                if (_audio.IsPlaying || _ttsSessionActive)
                {
                    _audio.Next();
                    return true;
                }
            }
            if (key == (VirtualKey)187 || key == VirtualKey.Add) // Ctrl+= / Ctrl++
            {
                AdjustFontSize(+1);
                return true;
            }
            if (key == (VirtualKey)189 || key == VirtualKey.Subtract) // Ctrl+-
            {
                AdjustFontSize(-1);
                return true;
            }
            if (key == VirtualKey.Number0 || key == VirtualKey.NumberPad0) // Ctrl+0 reset 18px
            {
                SetFontSize(18);
                return true;
            }
        }

        if (alt && !ctrl)
        {
            if (key == VirtualKey.Left) return NavigateHistory(isBack: true);
            if (key == VirtualKey.Right) return NavigateHistory(isBack: false);
        }

        if (!ctrl && !alt)
        {
            if (!shift && (key == VirtualKey.Delete || key == VirtualKey.Back)
                && _rightPaneOpen && _rightPaneTab == "notes" && _notesPaneSelecting
                && RootGrid.XamlRoot is { } dXr && FocusManager.GetFocusedElement(dXr) is not TextBox
                && _notesPaneSelectedIds.Count > 0)
            {
                _ = ConfirmAndDeleteNotesPaneSelectionAsync();
                return true;
            }
            if (!shift && (key == VirtualKey.Delete || key == VirtualKey.Back) && (_editingMark ?? _overlappingSelectionMark) is { } delMark)
            {
                DeleteMarkWithUndo(delMark);
                return true;
            }
            if (_activeSelection is not null || _editingMark is not null)
            {
                if (key == VirtualKey.Number1 || key == VirtualKey.NumberPad1) { ApplySelectionStyle(MarkStyle.Yellow); return true; }
                if (key == VirtualKey.Number2 || key == VirtualKey.NumberPad2) { ApplySelectionStyle(MarkStyle.Blue); return true; }
                if (key == VirtualKey.Number3 || key == VirtualKey.NumberPad3) { ApplySelectionStyle(MarkStyle.Pink); return true; }
                if (key == VirtualKey.Number4 || key == VirtualKey.NumberPad4) { ApplySelectionStyle(MarkStyle.Wave); return true; }
            }
            if (key == VirtualKey.F3)
            {
                StepSearchHit(forward: !shift);
                return true;
            }
            if (key == VirtualKey.Right)
            {
                if (TryHandleStepModeArrowKey("right")) return true;
                _ = IsVertical ? PrevPageOrSectionAsync() : NextPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.PageDown)
            {
                _ = NextPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.Left)
            {
                if (TryHandleStepModeArrowKey("left")) return true;
                _ = IsVertical ? NextPageOrSectionAsync() : PrevPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.PageUp)
            {
                _ = PrevPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.Down)
            {
                if (TryHandleStepModeArrowKey("down")) return true;
                if (EffectiveLayoutMode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: true);
                else _ = NextPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.Up)
            {
                if (TryHandleStepModeArrowKey("up")) return true;
                if (EffectiveLayoutMode == LayoutMode.Scrolled) _ = ScrollLinesAsync(down: false);
                else _ = PrevPageOrSectionAsync();
                return true;
            }
            if (key == VirtualKey.H && TryHandleStepModeHighlightKey())
            {
                return true;
            }
            if (key == VirtualKey.Space)
            {
                HandleSpaceKey(shift);
                return true;
            }
            if (key == VirtualKey.Escape)
            {
                if (ListenOnlyCover.Visibility == Visibility.Visible)
                {
                    ExitListenOnly_Click(this, new RoutedEventArgs());
                    return true;
                }
                if (_rightPaneOpen && _rightPaneTab == "notes" && _notesPaneSelecting)
                {
                    ClearNotesPaneSelection(rerender: true);
                    return true;
                }
                if (HasOpenOverlay())
                {
                    DismissOverlays();
                    return true;
                }
                if (_rightPaneOpen)
                {
                    _rightPaneOpen = false;
                    ApplyDockedPanesLayout();
                    return true;
                }
                if (_isFullScreen)
                {
                    _ownerWindow.SetFullScreen(false);
                    return true;
                }
            }
        }
        return false;
    }

    public bool HandleMouseBackForward(bool isBack) => NavigateHistory(isBack);

    internal enum ReaderSpaceKeyAction
    {
        ToggleListen,
        NextPage,
        PrevPage,
    }

    internal static ReaderSpaceKeyAction ResolveSpaceKeyAction(
        bool shift,
        string? readerSpaceAction,
        bool ttsSessionActive,
        bool audioPlaying)
    {
        if (shift) return ReaderSpaceKeyAction.PrevPage;
        bool alwaysListen = string.Equals(readerSpaceAction, "listen", StringComparison.OrdinalIgnoreCase);
        if (alwaysListen || ttsSessionActive || audioPlaying)
            return ReaderSpaceKeyAction.ToggleListen;
        return ReaderSpaceKeyAction.NextPage;
    }

    /// <summary>
    /// Locked-in Windows 11 Smart Space decision:
    /// Default ("smart"): Space pages down and Shift+Space pages up during quiet reading; Space toggles play/pause while TTS/audio is active.
    /// Optional ("listen"): Space always toggles read-aloud (matching macOS habit); Shift+Space still pages up.
    /// </summary>
    private void HandleSpaceKey(bool shift = false)
    {
        switch (ResolveSpaceKeyAction(shift, _library.Prefs.ReaderSpaceAction, _ttsSessionActive, _audio.IsPlaying))
        {
            case ReaderSpaceKeyAction.ToggleListen:
                ToggleListenPlayback();
                break;
            case ReaderSpaceKeyAction.PrevPage:
                _ = PrevPageOrSectionAsync();
                break;
            default:
                _ = NextPageOrSectionAsync();
                break;
        }
    }

    private void PushHistoryPoint()
    {
        int curSent = CurrentReadingSentence();
        if (_backStack.Count == 0 || _backStack.Peek() != (_currentSection, curSent))
            _backStack.Push((_currentSection, curSent));
        _forwardStack.Clear();
        UpdateHistoryButtons();
    }

    private bool NavigateHistory(bool isBack)
    {
        var src = isBack ? _backStack : _forwardStack;
        var dst = isBack ? _forwardStack : _backStack;
        if (src.Count == 0) return false;
        int curSent = CurrentReadingSentence();
        dst.Push((_currentSection, curSent));
        var target = src.Pop();
        UpdateHistoryButtons();
        JumpTo(target.Section, target.Sentence, recordHistory: false);
        return true;
    }

    private void UpdateHistoryButtons()
    {
        HistBackBtn.IsEnabled = _backStack.Count > 0;
        HistFwdBtn.IsEnabled = _forwardStack.Count > 0;
    }

    private void UpdateHeaderAndStatus()
    {
        if (TopBookTitleText.Text != _detail.Summary.Title)
            TopBookTitleText.Text = _detail.Summary.Title;
        L10n.Skip(TopBookTitleText);

        string chapTitle = ResolveCurrentChapterTitle();
        if (TopChapterText.Text != chapTitle)
            TopChapterText.Text = chapTitle;
        L10n.Skip(TopChapterText);
        var sepVis = string.IsNullOrWhiteSpace(chapTitle) ? Visibility.Collapsed : Visibility.Visible;
        if (TopChapterSep.Visibility != sepVis)
            TopChapterSep.Visibility = sepVis;

        double bookFrac = CalculateCurrentBookFraction();
        double bookPct = Math.Clamp(bookFrac * 100.0, 0.0, 100.0);
        var bookEst = EstimateWholeBookPages(bookFrac);
        bool showBookPages = _detail.Summary.Format != BookFormat.Podcast && _totalTextUnits > 0;
        string topPageText = showBookPages
            ? L10n.Tr($"第 {bookEst.CurrentPage} / {bookEst.TotalPages} 页", $"p. {bookEst.CurrentPage}/{bookEst.TotalPages}")
            : "";
        if (TopPageText.Text != topPageText)
            TopPageText.Text = topPageText;
        var pageVis = showBookPages ? Visibility.Visible : Visibility.Collapsed;
        if (TopPageSep.Visibility != pageVis) TopPageSep.Visibility = pageVis;
        if (TopPageText.Visibility != pageVis) TopPageText.Visibility = pageVis;

        string topPctText = $"{(int)Math.Round(bookPct)}%";
        if (TopProgressPctText.Text != topPctText)
            TopProgressPctText.Text = topPctText;

        int pageTotal = Math.Max(1, _layout?.PageCount ?? 1);
        int pageNum = Math.Clamp(_currentPage + 1, 1, pageTotal);
        int remPages = Math.Max(0, pageTotal - pageNum);
        int remMin = Math.Max(1, (int)Math.Ceiling(remPages * 1.2));
        string statusText = FormatFooterProgress(bookFrac, pageNum, pageTotal, remMin);
        if (StatusProgressText.Text != statusText)
            StatusProgressText.Text = statusText;

        string fontSizeText = $"{Math.Round(_settings.FontSize)}px";
        if (StatusFontSizeText.Text != fontSizeText)
            StatusFontSizeText.Text = fontSizeText;

        string modeLabel = L10n.T(IsVertical ? "竖排" : (EffectiveLayoutMode == LayoutMode.Scrolled ? "上下滚动" : "左右翻页"));
        if (!Equals(StatusModeBtn.Content, modeLabel))
            StatusModeBtn.Content = modeLabel;
        StatusModeBtn.IsEnabled = !IsVertical;

        string colLabel = L10n.T(EffectiveColumnCount() == 2 ? "双栏" : "单栏");
        if (!Equals(StatusColBtn.Content, colLabel))
            StatusColBtn.Content = colLabel;
        StatusColBtn.IsEnabled = !IsVertical && EffectiveLayoutMode == LayoutMode.Paginated;

        UpdateFloatingBarContent(bookFrac, chapTitle);
        UpdateTocProgressHeader(bookFrac, chapTitle);
        UpdateScrolledEdgeScrubberVisibility(bookFrac);
        UpdateReturnPillUI(bookFrac);
    }

    private string ResolveCurrentChapterTitle()
    {
        int tocIdx = ResolveCurrentTocIndex();
        if (tocIdx >= 0 && tocIdx < _detail.Toc.Length && !string.IsNullOrWhiteSpace(_detail.Toc[tocIdx].Title))
            return _detail.Toc[tocIdx].Title;
        var tocHit = _detail.Toc.LastOrDefault(t => t.Section <= _currentSection);
        if (tocHit is not null && !string.IsNullOrWhiteSpace(tocHit.Title)) return tocHit.Title;
        if (_currentSection < _detail.Sections.Length && !string.IsNullOrWhiteSpace(_detail.Sections[_currentSection].Title))
            return _detail.Sections[_currentSection].Title!;
        return L10n.T($"第 {_currentSection + 1} 节");
    }

    private void ScheduleDebouncedSettingsPush(bool save)
    {
        if (_disposed) return;
        _settingsPushPendingSave |= save;
        if (_settingsPushTimer is null)
        {
            _settingsPushTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(75) };
            _settingsPushTimer.Tick += (_, _) =>
            {
                _settingsPushTimer.Stop();
                bool shouldSave = _settingsPushPendingSave;
                _settingsPushPendingSave = false;
                if (!_disposed)
                    PushSettingsToReader(save: shouldSave);
            };
        }
        _settingsPushTimer.Stop();
        _settingsPushTimer.Start();
    }

    private void AdjustFontSize(double delta, bool debounced = false) =>
        SetFontSize(Math.Clamp(_settings.FontSize + delta, 12, 34), debounced);

    private void SetFontSize(double size, bool debounced = false)
    {
        double clamped = Math.Clamp(Math.Round(size), 12, 34);
        if (Math.Abs(_settings.FontSize - clamped) < 0.01) return;
        _settings = _settings with { FontSize = clamped };
        if (debounced)
            ScheduleDebouncedSettingsPush(save: true);
        else
            PushSettingsToReader(save: true);
        UpdateHeaderAndStatus();
    }

    private void ShowReaderAlert(string msg, string? actionLabel = null, Action? action = null, int seconds = 4)
    {
        ReaderAlertText.Text = L10n.T(msg);
        _alertAction = action;
        if (!string.IsNullOrWhiteSpace(actionLabel) && action is not null)
        {
            ReaderAlertActionBtn.Content = L10n.T(actionLabel);
            ReaderAlertActionBtn.Visibility = Visibility.Visible;
        }
        else
        {
            ReaderAlertActionBtn.Visibility = Visibility.Collapsed;
        }
        ReaderAlertBanner.Visibility = Visibility.Visible;
        _alertTimer?.Stop();
        _alertTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(seconds) };
        _alertTimer.Tick += (_, _) =>
        {
            _alertTimer.Stop();
            ReaderAlertBanner.Visibility = Visibility.Collapsed;
            _alertAction = null;
        };
        _alertTimer.Start();
    }

    private void CheckInitialContextCards()
    {
        if (_disposed) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var resolved = PaperAppearance.Resolve(_library, _settings);
        var activePaper = YYPapers.FromId(PaperAppearance.PaperCssId(resolved.Preset));

        // 0. Audio-transcribed text version notice (parity with Apple TextVersionBanner & Android ReaderScreen)
        if (_isTextVersion)
        {
            ShowReaderAlert("这是录音转出来的文字，可能有错字", "整理错字", () =>
            {
                if (RootGrid.XamlRoot is { } xr)
                {
                    _ = global::Yuyue.Audiobook.AlignCheckAndPolishService.ShowTextPolishDialogAsync(xr, _library, _bookId, () =>
                    {
                        if (!_disposed) LoadSection(_currentSection, forceReload: true, syncAudio: true);
                    });
                }
            }, seconds: 7);
        }

        // 1. TXT encoding/chapter doubt pill (ReaderReturn.swift)
        if (_detail.Summary.Format == BookFormat.Txt && !_library.Prefs.DismissedTxtDoubtBooks.Contains(_bookId))
        {
            try
            {
                string? doubt = _library.Core.TxtDoubt(_bookId);
                if (!string.IsNullOrWhiteSpace(doubt))
                {
                    DoubtPillHost.Content = ReaderRecapAndSleepHelper.BuildDoubtPill(
                        doubt,
                        p,
                        onOpen: async () =>
                        {
                            DoubtPillHost.Visibility = Visibility.Collapsed;
                            if (RootGrid.XamlRoot is { } xr && await BookToolsDialogs.ShowTxtLayoutDialogAsync(xr, _library, _bookId, _detail.Summary.Title))
                            {
                                _detail = _library.GetBookDetail(_bookId);
                                LoadSection(_currentSection, forceReload: true);
                            }
                        },
                        onDismiss: () =>
                        {
                            DoubtPillHost.Visibility = Visibility.Collapsed;
                            _library.Prefs.DismissedTxtDoubtBooks.Add(_bookId);
                            _library.SavePrefs();
                        },
                        paper: activePaper);
                    DoubtPillHost.Visibility = Visibility.Visible;
                }
            }
            catch { }
        }

        // 2. ElsewhereCard when another synced device moved to a newer spot (forward OR backward)
        if (CheckElsewhereProgress(p, tc))
            return;

        // 3. SleepReturnCard ("回到昨晚" sleep-timer origin return pill)
        var sleepInfo = ReaderRecapAndSleepHelper.TryGetSleepReturn(_library, _bookId, _detail);
        if (sleepInfo is not null)
        {
            SleepReturnHost.Content = ReaderRecapAndSleepHelper.BuildSleepReturnCard(sleepInfo, p, tc, go =>
            {
                SleepReturnHost.Visibility = Visibility.Collapsed;
                ReaderRecapAndSleepHelper.ClearSleepReturn(_library, _bookId);
                if (go) JumpTo(sleepInfo.Section, sleepInfo.Sentence, recordHistory: true);
            });
            SleepReturnHost.Visibility = Visibility.Visible;
        }

        // 4. RecapTopPill when returning after >= 1 day away and Companion AI is configured
        long? lastReadMs = _previousOpenedAtMs;
        try
        {
            var latestProg = _library.Core.LatestProgress(_bookId);
            if (latestProg is not null && latestProg.At > (lastReadMs ?? 0))
                lastReadMs = latestProg.At;
        }
        catch { }

        if (_library.Companion.IsConfigured && lastReadMs is long lms && lms > 0)
        {
            long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            int daysAway = (int)((nowSec - lms / 1000.0) / 86400.0);
            int curSent = CurrentReadingSentence();
            if (daysAway >= 1 && (_currentSection > _detail.Start || curSent > 20))
            {
                _recapPosition = new Position(_currentSection, (uint)Math.Max(0, curSent));
                RecapTopPillLabel.Text = L10n.T($"前情提要 · {daysAway} 天前");
                RecapTopPillBtn.Visibility = Visibility.Visible;
                ApplyPaperAndChrome();
            }
        }
    }

    private bool CheckElsewhereProgress(YYPalette p, YYTintColors tc)
    {
        try
        {
            var latest = _library.Core.LatestProgress(_bookId);
            var here = _library.GetProgress(_bookId);
            long mineAt = here?.At ?? 0;
            int curSent = CurrentReadingSentence();
            double hereFrac = here?.Fraction ?? CalculateBookFraction(_currentSection, curSent);
            bool differentSpot = latest is not null
                && (latest.Position.Section != _currentSection || (int)latest.Position.Sentence != curSent);

            if (latest is not null
                && !latest.ThisDevice
                && differentSpot
                && latest.At > mineAt
                && Math.Abs(latest.Fraction - hereFrac) > 0.005)
            {
                string? chapTitle = _detail.Toc.LastOrDefault(t => t.Section <= latest.Position.Section)?.Title;
                if (string.IsNullOrWhiteSpace(chapTitle) && latest.Position.Section < _detail.Sections.Length)
                    chapTitle = _detail.Sections[latest.Position.Section].Title;

                string? excerpt = null;
                try
                {
                    var sents = _library.Core.Sentences(_bookId, latest.Position.Section);
                    if (latest.Position.Sentence < sents.Length)
                        excerpt = sents[latest.Position.Sentence];
                }
                catch { }

                ElsewhereCardHost.Content = ReaderRecapAndSleepHelper.BuildElsewhereCard(
                    latest,
                    hereFrac,
                    chapTitle,
                    excerpt,
                    p,
                    tc,
                    onStay: () =>
                    {
                        ElsewhereCardHost.Visibility = Visibility.Collapsed;
                        SaveCurrentProgress();
                    },
                    onJump: () =>
                    {
                        ElsewhereCardHost.Visibility = Visibility.Collapsed;
                        bool wasPlaying = _audio.IsPlaying;
                        if (wasPlaying && latest.Position.Section != _currentSection)
                            _autoListenOnReady = true;
                        JumpTo(latest.Position.Section, (int)latest.Position.Sentence, recordHistory: true);
                        if (wasPlaying && latest.Position.Section == _currentSection)
                            StartListenFromSentence((int)latest.Position.Sentence);
                        SaveCurrentProgress();
                    });
                ElsewhereCardHost.Visibility = Visibility.Visible;
                return true;
            }
        }
        catch { }
        return false;
    }

    private async void RecapTopPill_Click(object sender, RoutedEventArgs e)
    {
        await ShowRecapDialogAsync(_recapPosition);
    }

    private async Task ShowRecapDialogAsync(Position? position = null)
    {
        OpenRightPane("companion");
        if (_companionBusy) return;
        RecapTopPillBtn.Visibility = Visibility.Collapsed;
        await SendCompanionQuestionAsync(
            L10n.Tr("帮我回顾一下目前为止发生了什么？", "Catch me up on what I read before this point."), displayQuestion: L10n.Tr("前情提要", "Reading recap"),
            scopeOverride: CompanionClient.CompanionUserScope.Read, actionKind: "recap",
            referencedBooksOverride: [], readingPosition: position);
    }

    // Complete Fluent 2 Typography & Paper Flyout (stays open while tweaking paper/font/layout, 1:1 macOS)
    private void TypographyBtn_Click(object sender, RoutedEventArgs e)
    {
        Flyout? flyoutRef = null;
        var scroller = new ScrollViewer { MaxHeight = Math.Clamp(RootGrid.ActualHeight - 64, 220, 560) };

        void RebuildTypographyKeepingScroll(double? restoreOffset = null)
        {
            double prevY = restoreOffset ?? scroller.VerticalOffset;
            bool nextDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var nextP = ThemeHelper.Palette(nextDark);
            var nextRoot = BuildTypographyRoot();
            scroller.RequestedTheme = nextDark ? ElementTheme.Dark : ElementTheme.Light;
            scroller.Content = nextRoot;
            if (VisualTreeHelper.GetParent(scroller) is FlyoutPresenter fp)
            {
                fp.RequestedTheme = nextDark ? ElementTheme.Dark : ElementTheme.Light;
                fp.Background = ThemeHelper.Brush(nextP.Card);
                fp.BorderBrush = ThemeHelper.Brush(nextP.Line);
            }
            if (prevY > 0.5)
            {
                nextRoot.Loaded += (_, _) =>
                {
                    scroller.UpdateLayout();
                    scroller.ChangeView(null, prevY, null, disableAnimation: true);
                };
            }
        }

        StackPanel BuildTypographyRoot()
        {
            bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var p = ThemeHelper.Palette(dark);
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

            var root = new StackPanel
            {
                Spacing = 12,
                Width = Math.Clamp(RootGrid.ActualWidth - 24, 280, 336),
                Padding = new Thickness(16, 14, 16, 14),
                Background = ThemeHelper.Brush(p.Card),
                RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            };
            ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);

            // 1. Reading papers + Custom papers + Follow system toggle
            var paperHead = new Grid { ColumnSpacing = 8 };
            paperHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            paperHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var paperLbl = new TextBlock { Text = L10n.T("纸色"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
            var newPaperBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("自定义纸张"),
                FontSize = 11.5,
                MinHeight = 22,
                Padding = new Thickness(6, 0, 6, 0),
                Foreground = ThemeHelper.Brush(tc.Accent),
            };
            newPaperBtn.Click += async (_, _) =>
            {
                flyoutRef?.Hide();
                if (RootGrid.XamlRoot is not { } xr) return;
                var cp = await CustomPaperDialog.ShowEditorAsync(xr, _library, existing: null, onPreview: PreviewCustomPaper, currentSettings: _settings);
                if (cp is not null)
                {
                    if (PaperAppearance.PickCustom(_library, cp, _settings, out var updated, perBookOverride: _ownSettings))
                        _settings = updated;
                    PushSettingsToReader(save: true);
                }
            };
            Grid.SetColumn(paperLbl, 0);
            Grid.SetColumn(newPaperBtn, 1);
            paperHead.Children.Add(paperLbl);
            paperHead.Children.Add(newPaperBtn);
            root.Children.Add(paperHead);

            var paperRow = new Grid { ColumnSpacing = 6 };
            (Paper Preset, string Name, Color Bg, Color Ink)[] papers =
            [
                (Paper.Plain, "素白", YYPapers.Plain.Bg, YYPapers.Plain.Ink),
                (Paper.Kami, "纸本", YYPapers.Kami.Bg, YYPapers.Kami.Ink),
                (Paper.Sage, "芦苇", YYPapers.Sage.Bg, YYPapers.Sage.Ink),
                (Paper.Eink, "铅纸", YYPapers.Eink.Bg, YYPapers.Eink.Ink),
                (Paper.Dark, "暗黑", YYPapers.Dark.Bg, YYPapers.Dark.Ink),
                (Paper.KamiNight, "纸本 · 夜", YYPapers.Kaminight.Bg, YYPapers.Kaminight.Ink),
            ];
            var activeRes = PaperAppearance.Resolve(_library, _settings);
            for (int i = 0; i < papers.Length; i++)
            {
                paperRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var (preset, name, bg, ink) = papers[i];
                bool isSel = activeRes.Custom is null && activeRes.Preset == preset;
                var btn = new Button
                {
                    Height = 34,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(bg),
                    BorderBrush = ThemeHelper.Brush(isSel ? tc.Accent : p.Line),
                    BorderThickness = new Thickness(isSel ? 2 : 1),
                    Content = new TextBlock { Text = L10n.T(name), FontSize = 11, FontWeight = isSel ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(ink) },
                    UseSystemFocusVisuals = false,
                };
                btn.Click += (_, _) =>
                {
                    if (PaperAppearance.PickPreset(_library, preset, _settings, out var updated, perBookOverride: _ownSettings))
                        _settings = updated;
                    PushSettingsToReader(save: true);
                    RebuildTypographyKeepingScroll();
                };
                Grid.SetColumn(btn, i);
                paperRow.Children.Add(btn);
            }
            root.Children.Add(paperRow);

            // Saved custom papers row (if any)
            var savedCustoms = _library.Core.CustomPapers();
            if (savedCustoms.Length > 0)
            {
                var cpWrap = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                foreach (var cp in savedCustoms.Take(5))
                {
                    var cpCap = cp;
                    bool isSel = activeRes.Custom?.Id == cpCap.Id;
                    Color bgCol = CustomPaperDialog.ParseHexColor(cpCap.Bg, YYPapers.Kami.Bg);
                    Color inkCol = CustomPaperDialog.ParseHexColor(cpCap.Ink ?? "", YYPapers.Kami.Ink);
                    try
                    {
                        var cols = YuyueCoreMethods.PaperColors(cpCap);
                        bgCol = ParseHexColor(cols.Bg, bgCol);
                        inkCol = ParseHexColor(cols.Ink, inkCol);
                    }
                    catch { }
                    var chipGrid = new Grid();
                    var chipImg = CustomPaperDialog.BuildPaperImageBackdrop(_library, cpCap.BgImage, cpCap.BgImageMode, cpCap.BgImageOpacity, decodeWidth: 128);
                    if (chipImg is not null) chipGrid.Children.Add(chipImg);
                    chipGrid.Children.Add(new TextBlock
                    {
                        Text = cpCap.Name,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(inkCol),
                        MaxWidth = 64,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        Margin = new Thickness(8, 0, 8, 0),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var cBtn = new Button
                    {
                        Height = 28,
                        MinHeight = 28,
                        Padding = new Thickness(0),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(bgCol),
                        BorderBrush = ThemeHelper.Brush(isSel ? tc.Accent : p.Line),
                        BorderThickness = new Thickness(isSel ? 2 : 1),
                        Content = chipGrid,
                        UseSystemFocusVisuals = false,
                    };
                    cBtn.Click += (_, _) =>
                    {
                        if (PaperAppearance.PickCustom(_library, cpCap, _settings, out var updated, perBookOverride: _ownSettings))
                            _settings = updated;
                        PushSettingsToReader(save: true);
                        RebuildTypographyKeepingScroll();
                    };
                    var cpMenu = new MenuFlyout();
                    var editPaperMi = new MenuFlyoutItem { Text = L10n.T("调整颜色") };
                    editPaperMi.Click += async (_, _) =>
                    {
                        flyoutRef?.Hide();
                        if (RootGrid.XamlRoot is not { } xr) return;
                        var edited = await CustomPaperDialog.ShowEditorAsync(
                            xr,
                            _library,
                            existing: cpCap,
                            onPreview: PreviewCustomPaper,
                            currentSettings: _settings,
                            onDeleted: deleted =>
                            {
                                ShowReaderAlert($"已删除「{deleted.Name}」", "撤销", () =>
                                {
                                    try { _library.RestoreCustomPaper(deleted.Id); } catch { }
                                    ShowReaderAlert($"已恢复「{deleted.Name}」");
                                });
                            });
                        if (edited is not null)
                        {
                            if (PaperAppearance.PickCustom(_library, edited, _settings, out var updated, perBookOverride: _ownSettings))
                                _settings = updated;
                            PushSettingsToReader(save: true);
                        }
                    };
                    var delPaperMi = new MenuFlyoutItem { Text = L10n.T("删除"), Foreground = ThemeHelper.Brush(p.Danger) };
                    delPaperMi.Click += (_, _) =>
                    {
                        flyoutRef?.Hide();
                        string deletedId = cpCap.Id;
                        string deletedName = cpCap.Name;
                        try { _library.Core.DeleteCustomPaper(deletedId); } catch { }
                        PaperAppearance.Forget(_library, deletedId);
                        PushSettingsToReader(save: false);
                        ShowReaderAlert($"已删除「{deletedName}」", "撤销", () =>
                        {
                            try { _library.RestoreCustomPaper(deletedId); } catch { }
                            ShowReaderAlert($"已恢复「{deletedName}」");
                        });
                    };
                    cpMenu.Items.Add(editPaperMi);
                    cpMenu.Items.Add(delPaperMi);
                    cBtn.ContextFlyout = cpMenu;
                    cpWrap.Children.Add(cBtn);
                }
                root.Children.Add(cpWrap);
            }

            // 2. Font family segmented selector + imported custom fonts
            root.Children.Add(new TextBlock { Text = L10n.T("字体"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
            var fontRow = new Grid { ColumnSpacing = 6 };
            (Font? F, string Label)[] fonts = [(null, "系统"), (Font.Sans, "黑体"), (Font.Serif, "宋体"), (Font.Kai, "楷体"), (Font.Publisher, "原书")];
            for (int i = 0; i < fonts.Length; i++)
            {
                fontRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var (fVal, fLbl) = fonts[i];
                bool on = _settings.Font == fVal && string.IsNullOrEmpty(_settings.FontFace);
                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Height = 30,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(on ? tc.Soft : p.Inset),
                    BorderBrush = ThemeHelper.Brush(on ? tc.Accent : p.Line),
                    BorderThickness = new Thickness(1),
                    Content = new TextBlock { Text = L10n.T(fLbl), FontSize = 12, Foreground = ThemeHelper.Brush(on ? tc.Accent : p.T1) },
                    UseSystemFocusVisuals = false,
                };
                btn.Click += (_, _) =>
                {
                    _settings = _settings with { Font = fVal, FontFace = null };
                    PushSettingsToReader(save: true);
                    RebuildTypographyKeepingScroll();
                };
                Grid.SetColumn(btn, i);
                fontRow.Children.Add(btn);
            }
            root.Children.Add(fontRow);

            var extraFonts = new List<(string Label, Font? Font, string? FontFace)>();
            foreach (var pack in _library.Fonts.Catalog)
            {
                if (!_library.Fonts.IsPackInstalled(pack.Id)) continue;
                if (string.Equals(pack.Id, "wenkai", StringComparison.OrdinalIgnoreCase))
                {
                    extraFonts.Add((pack.Name, Font.WenKai, null));
                }
                else
                {
                    Font fallbackFont = pack.Kind switch
                    {
                        FontKind.Hei => Font.Sans,
                        FontKind.Kai or FontKind.Hand => Font.Kai,
                        _ => Font.Serif,
                    };
                    extraFonts.Add((pack.Name, fallbackFont, pack.Id));
                }
            }
            foreach (var fn in _library.Fonts.GetCustomFontFiles())
            {
                extraFonts.Add((_library.Fonts.GetFontFileDisplayName(fn), _settings.Font, $"file:{fn}"));
            }
            if (!string.IsNullOrWhiteSpace(_settings.FontFace) &&
                _settings.FontFace.StartsWith("local:", StringComparison.OrdinalIgnoreCase))
            {
                string localFamily = _settings.FontFace[6..].Trim();
                if (!string.IsNullOrEmpty(localFamily))
                    extraFonts.Add((localFamily, _settings.Font, _settings.FontFace));
            }

            if (extraFonts.Count > 0)
            {
                var customFontCombo = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, PlaceholderText = L10n.T("选用已下载或已导入字体…") };
                foreach (var ef in extraFonts) customFontCombo.Items.Add(ef.Label);
                int curFIdx = extraFonts.FindIndex(ef =>
                    ef.FontFace is not null
                        ? string.Equals(_settings.FontFace, ef.FontFace, StringComparison.OrdinalIgnoreCase)
                        : (string.IsNullOrEmpty(_settings.FontFace) && _settings.Font == ef.Font));
                if (curFIdx >= 0) customFontCombo.SelectedIndex = curFIdx;
                customFontCombo.SelectionChanged += (_, _) =>
                {
                    if (customFontCombo.SelectedIndex >= 0 && customFontCombo.SelectedIndex < extraFonts.Count)
                    {
                        var chosen = extraFonts[customFontCombo.SelectedIndex];
                        _settings = _settings with { Font = chosen.Font, FontFace = chosen.FontFace };
                        PushSettingsToReader(save: true);
                        RebuildTypographyKeepingScroll();
                    }
                };
                root.Children.Add(customFontCombo);
            }

            // 3. Font size & Line height sliders
            var szHeader = new Grid { ColumnSpacing = 8 };
            szHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            szHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var szLbl = new TextBlock { Text = L10n.T("字号"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
            var szValTb = new TextBlock { Text = $"{Math.Round(_settings.FontSize)} px", FontSize = 12, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(szLbl, 0);
            Grid.SetColumn(szValTb, 1);
            szHeader.Children.Add(szLbl);
            szHeader.Children.Add(szValTb);
            var szSlider = new Slider { Minimum = 12, Maximum = 34, StepFrequency = 1, Value = Math.Clamp(_settings.FontSize, 12, 34) };
            szSlider.ValueChanged += (_, args) =>
            {
                szValTb.Text = $"{Math.Round(args.NewValue)} px";
                SetFontSize(args.NewValue, debounced: true);
            };
            root.Children.Add(szHeader);
            root.Children.Add(szSlider);

            string fwKey = _settings.FontWeight switch
            {
                < 350 => "300",
                >= 450 and < 550 => "500",
                >= 550 and < 650 => "600",
                >= 650 => "700",
                _ => "auto",
            };
            var fwHeader = new Grid { ColumnSpacing = 10 };
            fwHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            fwHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var fwLbl = new TextBlock { Text = L10n.T("字重"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
            var fwSeg = YYChrome.MakeSegmentedBar(
                [("300", "细"), ("auto", "常规"), ("500", "中"), ("600", "偏粗"), ("700", "粗")],
                fwKey,
                v =>
                {
                    ushort? fw = v switch { "300" => 300, "500" => 500, "600" => 600, "700" => 700, _ => null };
                    _settings = _settings with { FontWeight = fw };
                    PushSettingsToReader(save: true);
                },
                dark, fontSize: 11.5, height: 28);
            Grid.SetColumn(fwLbl, 0);
            Grid.SetColumn(fwSeg, 1);
            fwHeader.Children.Add(fwLbl);
            fwHeader.Children.Add(fwSeg);
            root.Children.Add(fwHeader);

            root.Children.Add(MakeOptionRow("行距", YYChrome.MakeSegmentedBar(
                [("tight", "紧凑"), ("normal", "适中"), ("loose", "宽松")],
                _settings.LineHeight switch { 1.6 => "tight", null => "normal", 2.2 => "loose", _ => "" },
                id =>
                {
                    _settings = _settings with { LineHeight = id switch { "tight" => 1.6, "loose" => 2.2, _ => null } };
                    PushSettingsToReader(save: true);
                }, dark, fontSize: 11.5, height: 28)));

            root.Children.Add(MakeOptionRow("边距", YYChrome.MakeSegmentedBar(
                [("1.0", "窄"), ("0.5", "适中"), ("0.0", "宽")],
                _settings.Insets?.Left != null ? "" : _settings.BodyWidth switch { >= 0.75 => "1.0", <= 0.25 => "0.0", _ => "0.5" },
                v =>
                {
                    double bw = v switch { "1.0" => 1.0, "0.0" => 0.0, _ => 0.5 };
                    _settings = _settings with { BodyWidth = bw, Insets = _settings.Insets is { } customInsets ? customInsets with { Left = null, Right = null } : null };
                    PushSettingsToReader(save: true);
                },
                dark, fontSize: 11.5, height: 28)));

            root.Children.Add(MakeOptionRow("段距", YYChrome.MakeSegmentedBar(
                [("0", "无"), ("0.5", "适中"), ("1.0", "宽")],
                _settings.ParagraphSpacing switch { 0 => "0", 1 => "1.0", null or 0.5 => "0.5", _ => "" },
                v => { _settings = _settings with { ParagraphSpacing = v switch { "0" => 0.0, "1.0" => 1.0, _ => 0.5 } }; PushSettingsToReader(save: true); },
                dark, fontSize: 11.5, height: 28)));

            var fine = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Content = MakeOptionRow("间距微调", new StackPanel
                {
                    Orientation = Orientation.Horizontal, Spacing = 8,
                    Children =
                    {
                        new TextBlock { Text = L10n.T("行距、段距、页边距"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) },
                        new FontIcon { Glyph = "\uE76C", FontSize = 12 },
                    },
                }),
            };
            fine.Click += (_, _) =>
            {
                double previous = scroller.VerticalOffset;
                ShowSpacingEditor(scroller, () =>
                {
                    RebuildTypographyKeepingScroll(previous);
                }, () => flyoutRef?.Hide(), _settings);
                scroller.ChangeView(null, 0, null, disableAnimation: true);
            };
            root.Children.Add(fine);

            // 4. Layout mode + Columns + Paragraph spacing + Indent + Justify + Script
            Grid MakeOptionRow(string label, FrameworkElement ctrl)
            {
                var g = new Grid { ColumnSpacing = 10 };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var tb = new TextBlock { Text = L10n.T(label), FontSize = 12, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(tb, 0);
                Grid.SetColumn(ctrl, 1);
                g.Children.Add(tb);
                g.Children.Add(ctrl);
                return g;
            }

            if (SupportsWritingDirection)
            {
                string writingKey = _settings.Writing switch
                {
                    WritingDirection.Horizontal => "horizontal",
                    WritingDirection.Vertical => "vertical",
                    _ => "auto",
                };
                root.Children.Add(MakeOptionRow("排版方向", YYChrome.MakeSegmentedBar(
                    [("auto", "跟随原书"), ("horizontal", "横排"), ("vertical", "竖排")],
                    writingKey,
                    v =>
                    {
                        WritingDirection? next = v switch
                        {
                            "horizontal" => WritingDirection.Horizontal,
                            "vertical" => WritingDirection.Vertical,
                            _ => null,
                        };
                        _settings = _settings with { Writing = next };
                        PushSettingsToReader(save: true);
                        UpdateHeaderAndStatus();
                        RebuildTypographyKeepingScroll();
                    },
                    dark, fontSize: 11.5, height: 28)));
            }

            var modeSeg = YYChrome.MakeSegmentedBar(
                [("page", "左右翻页"), ("scroll", "上下滚动")],
                _settings.Mode == LayoutMode.Scrolled ? "scroll" : "page",
                v => { _settings = _settings with { Mode = v == "scroll" ? LayoutMode.Scrolled : LayoutMode.Paginated }; PushSettingsToReader(save: true); UpdateHeaderAndStatus(); RebuildTypographyKeepingScroll(); },
                dark, fontSize: 11.5, height: 28);
            if (IsVertical)
            {
                modeSeg.IsHitTestVisible = false;
                modeSeg.Opacity = 0.5;
            }
            root.Children.Add(MakeOptionRow("翻页方式", modeSeg));
            if (IsVertical)
            {
                root.Children.Add(new TextBlock
                {
                    Text = L10n.T("竖排自动使用翻页模式"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(0, -6, 0, 2),
                });
            }

            if (EffectiveLayoutMode == LayoutMode.Scrolled)
            {
                root.Children.Add(MakeOptionRow("正文宽度", YYChrome.MakeSegmentedBar(
                    [("0", "默认"), ("65", "65%"), ("80", "80%"), ("100", "全宽")],
                    _library.Prefs.ReaderScrollWidth.ToString("0", System.Globalization.CultureInfo.InvariantCulture),
                    v =>
                    {
                        _library.Prefs.ReaderScrollWidth = int.Parse(v, System.Globalization.CultureInfo.InvariantCulture);
                        _library.SavePrefs();
                        PushGeometryToReader();
                    }, dark, fontSize: 11.5, height: 28)));
            }

            if (EffectiveLayoutMode == LayoutMode.Paginated)
            {
                root.Children.Add(MakeOptionRow("翻页动画", YYChrome.MakeSegmentedBar(
                    [("slide", "滑动"), ("cover", "覆盖"), ("curl", "仿真"), ("none", "无")],
                    _library.Prefs.EffectivePageTurnStyle().Key(),
                    v =>
                    {
                        _library.Prefs.SetPageTurnStyle(PageTurnStyleHelper.Parse(v));
                        _library.SavePrefs();
                        ++_pageTurnToken;
                        _pageTurnOverlay.Cancel();
                        PushGeometryToReader();
                    },
                    dark, fontSize: 11.5, height: 28, stretch: true)));

                var typoTapSwapSw = new ToggleSwitch { IsOn = _library.Prefs.TapTurnSwap };
                typoTapSwapSw.Toggled += (_, _) =>
                {
                    _library.Prefs.TapTurnSwap = typoTapSwapSw.IsOn;
                    _library.SavePrefs();
                };
                var typoTapSwapRow = MakeOptionRow("左右点击互换", typoTapSwapSw);
                typoTapSwapRow.Visibility = _library.Prefs.EffectiveTapTurnZone() != TapTurnZone.Vertical
                    ? Visibility.Visible
                    : Visibility.Collapsed;

                root.Children.Add(MakeOptionRow("点击翻页", YYChrome.MakeSegmentedBar(
                    [("horizontal", "左右"), ("vertical", "上下"), ("both", "上下左右")],
                    TapTurnZoneHelper.Key(_library.Prefs.EffectiveTapTurnZone()),
                    v =>
                    {
                        var nextZone = TapTurnZoneHelper.Parse(v);
                        _library.Prefs.SetTapTurnZone(nextZone);
                        _library.SavePrefs();
                        typoTapSwapRow.Visibility = nextZone != TapTurnZone.Vertical
                            ? Visibility.Visible
                            : Visibility.Collapsed;
                    },
                    dark, fontSize: 11.5, height: 28, stretch: true)));
                root.Children.Add(typoTapSwapRow);

                var typoSfxPickerWrap = new Border
                {
                    Padding = new Thickness(0, 2, 0, 2),
                    Visibility = _library.Prefs.PageTurnSound ? Visibility.Visible : Visibility.Collapsed,
                    Child = PageTurnSoundUi.BuildSoundPicker(
                        _library,
                        dark,
                        showSubtitle: false,
                        compact: true,
                        showVolume: true,
                        getXamlRoot: () => RootGrid.XamlRoot,
                        eink: _library.Prefs.GlobalEinkMode),
                };
                var typoSfxSw = new ToggleSwitch { IsOn = _library.Prefs.PageTurnSound };
                typoSfxSw.Toggled += (_, _) =>
                {
                    _library.Prefs.PageTurnSound = typoSfxSw.IsOn;
                    _library.SavePrefs();
                    typoSfxPickerWrap.Visibility = typoSfxSw.IsOn ? Visibility.Visible : Visibility.Collapsed;
                    if (typoSfxSw.IsOn) _library.PageTurnSounds.PreviewSelection(_library.Prefs.PageTurnSoundStyle);
                };
                root.Children.Add(MakeOptionRow("翻页音效", typoSfxSw));
                root.Children.Add(typoSfxPickerWrap);
            }

            if (!IsVertical)
            {
                root.Children.Add(MakeOptionRow("栏数", YYChrome.MakeSegmentedBar(
                    [("1", "单栏"), ("2", "双栏")],
                    _library.Prefs.TwoColumns ? "2" : "1",
                    v => { _library.Prefs.TwoColumns = v == "2"; _library.SavePrefs(); PushSettingsToReader(save: false); UpdateHeaderAndStatus(); },
                    dark, fontSize: 11.5, height: 28)));
            }

            root.Children.Add(MakeOptionRow("底部控制栏", YYChrome.MakeSegmentedBar(
                [("floating", "悬浮胶囊"), ("docked", "经典固定")],
                IsFloatingBottomBar ? "floating" : "docked",
                v => { SetBottomBarMode(v); RebuildTypographyKeepingScroll(); },
                dark, fontSize: 11.5, height: 28)));

            root.Children.Add(MakeOptionRow("首行缩进", YYChrome.MakeSegmentedBar(
                [("auto", "跟随原书"), ("on", "缩进"), ("off", "不缩进")],
                _settings.Indent is null ? "auto" : (_settings.Indent.Value ? "on" : "off"),
                v => { _settings = _settings with { Indent = v switch { "on" => true, "off" => false, _ => null } }; PushSettingsToReader(save: true); },
                dark, fontSize: 11.5, height: 28)));

            root.Children.Add(MakeOptionRow("两端对齐", YYChrome.MakeSegmentedBar(
                [("auto", "跟随原书"), ("on", "两端对齐"), ("off", "左对齐")],
                _settings.Justify is null ? "auto" : (_settings.Justify.Value ? "on" : "off"),
                v => { _settings = _settings with { Justify = v switch { "on" => true, "off" => false, _ => null } }; PushSettingsToReader(save: true); },
                dark, fontSize: 11.5, height: 28)));

            bool isChinese = (_detail.Summary.Language ?? "").StartsWith("zh", StringComparison.OrdinalIgnoreCase);
            if (isChinese)
            {
            var curScript = _library.Core.BookScript(_bookId);
            _appliedScript = curScript;
            string scriptKey = curScript switch { Script.Simplified => "simp", Script.Traditional => "trad", _ => "orig" };
            string selectedScriptKey = scriptKey;
            root.Children.Add(MakeOptionRow("简繁", YYChrome.MakeSegmentedBar(
                [("orig", "原样"), ("simp", "简体"), ("trad", "繁體")],
                scriptKey,
                v =>
                {
                    // Skip a re-click of the already-shown segment so a book that is
                    // only following the global setting is not frozen to that value.
                    if (v == selectedScriptKey) return;
                    selectedScriptKey = v;
                    Script? sc = v switch { "simp" => Script.Simplified, "trad" => Script.Traditional, _ => null };
                    _library.Core.SetBookScript(_bookId, sc);
                    ApplyOpenBookScript(sc);
                },
                dark, fontSize: 11.5, height: 28)));
            }

            var compSw = new ToggleSwitch { IsOn = _settings.Compress };
            compSw.Toggled += (_, _) => { _settings = _settings with { Compress = compSw.IsOn }; PushSettingsToReader(save: true); };
            root.Children.Add(MakeOptionRow("中文标点挤压", compSw));

            var bubblesSw = new ToggleSwitch { IsOn = !DramaSynthService.TemporarilyUnavailable && _bubblesOn };
            bool revertingBubbles = false;
            bubblesSw.Toggled += (_, _) =>
            {
                if (revertingBubbles) return;
                if (DramaSynthService.TemporarilyUnavailable)
                {
                    if (bubblesSw.IsOn)
                    {
                        revertingBubbles = true;
                        bubblesSw.IsOn = false;
                        revertingBubbles = false;
                        flyoutRef?.Hide();
                        _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.Bubbles);
                    }
                    return;
                }
                _bubblesOn = bubblesSw.IsOn;
                try { _library.Core.SetBookBubbles(_bookId, _bubblesOn); } catch { }
                _ = ApplySectionBubblesAsync();
            };
            root.Children.Add(MakeOptionRow("对话气泡", bubblesSw));

            var perBookSw = new ToggleSwitch { IsOn = _ownSettings };
            perBookSw.Toggled += (_, _) =>
            {
                _ownSettings = perBookSw.IsOn;
                if (_ownSettings)
                {
                    _library.SetBookReaderSettings(_bookId, _settings);
                }
                else
                {
                    _library.SetBookReaderSettings(_bookId, null);
                    _settings = _library.GetReaderSettings();
                    ApplyPaperAndChrome();
                    PushSettingsToReader(save: false);
                    UpdateHeaderAndStatus();
                    RebuildTypographyKeepingScroll();
                }
            };
            root.Children.Add(MakeOptionRow("只用于这本书", perBookSw));
            return root;
        }

        RebuildTypographyKeepingScroll();
        flyoutRef = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = scroller,
        };
        flyoutRef.ShowAt(TypographyBtn);
    }

    // Event handlers
    private void LeftPaneBtn_Click(object sender, RoutedEventArgs e) => ToggleLeftPane();

    private void CloseLeftPane_Click(object sender, RoutedEventArgs e)
    {
        _leftPaneOpen = false;
        if (!_isSecondarySplitPane)
        {
            _library.Prefs.ReaderLeftPaneOpen = false;
            _library.SavePrefs();
        }
        ApplyDockedPanesLayout();
    }

    private void RightPaneTab_Click(object sender, RoutedEventArgs e)
    {
        string tab = (sender as FrameworkElement)?.Tag as string ?? "notes";
        if (tab == "cast" && DramaSynthService.TemporarilyUnavailable)
        {
            _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.Cast);
            return;
        }
        if (_rightPaneOpen && _rightPaneTab == tab)
        {
            _rightPaneOpen = false;
        }
        else
        {
            _rightPaneTab = tab;
            _rightPaneOpen = true;
        }
        ApplyDockedPanesLayout();
    }

    private void SearchBtn_Click(object sender, RoutedEventArgs e)
    {
        OpenLeftPane("search");
        FocusLeftSearchBox();
    }

    private void HistBackBtn_Click(object sender, RoutedEventArgs e) => NavigateHistory(isBack: true);
    private void HistFwdBtn_Click(object sender, RoutedEventArgs e) => NavigateHistory(isBack: false);

    private void SplitViewBtn_Click(object sender, RoutedEventArgs e)
    {
        var menu = new MenuFlyout();
        var others = _library.GetShelfBooks()
            .Where(b => b.Id != _bookId && b.Available && b.Format is BookFormat.Epub or BookFormat.Txt or BookFormat.Markdown or BookFormat.Mobi)
            .OrderByDescending(b => b.OpenedAt ?? b.AddedAt)
            .Take(12)
            .ToList();

        if (others.Count == 0)
        {
            menu.Items.Add(new MenuFlyoutItem { Text = L10n.T("书库中暂无其他电子书可对照"), IsEnabled = false });
        }
        else
        {
            foreach (var b in others)
            {
                string bid = b.Id;
                var mi = new MenuFlyoutItem { Text = b.Title };
                mi.Click += (_, _) => RequestOpenSplitBook?.Invoke(bid);
                menu.Items.Add(mi);
            }
        }
        UiTypography.ApplyFlyout(menu);
        menu.ShowAt(ExtraReaderTools.Visibility == Visibility.Collapsed ? MoreBtn : SplitViewBtn);
    }

    private void CloseSplitPane_Click(object sender, RoutedEventArgs e) => RequestCloseSplitPane?.Invoke();

    private void OpenProgressJump(bool initialEditing = false)
    {
        if (TopBar.Visibility == Visibility.Visible)
        {
            ShowJumpProgressFlyout(TopTitleBtn, FlyoutPlacementMode.Bottom, initialEditing);
            return;
        }
        if (IsFloatingBottomBar)
        {
            PeekFloatingBar(3200);
            ShowJumpProgressFlyout(FloatProgressBtn, FlyoutPlacementMode.TopEdgeAlignedLeft, initialEditing);
            return;
        }
        ShowJumpProgressFlyout(StatusProgressBtn, FlyoutPlacementMode.TopEdgeAlignedLeft, initialEditing);
    }

    private void StatusProgress_Click(object sender, RoutedEventArgs e)
    {
        if (IsFloatingBottomBar)
        {
            PeekFloatingBar(3200);
            ShowJumpProgressFlyout(FloatProgressBtn, FlyoutPlacementMode.TopEdgeAlignedLeft, initialEditing: false);
            return;
        }
        ShowJumpProgressFlyout(StatusProgressBtn, FlyoutPlacementMode.TopEdgeAlignedLeft, initialEditing: false);
    }

    private void StatusModeToggle_Click(object sender, RoutedEventArgs e)
    {
        if (IsVertical) return;
        _settings = _settings with
        {
            Mode = _settings.Mode == LayoutMode.Scrolled ? LayoutMode.Paginated : LayoutMode.Scrolled,
        };
        PushSettingsToReader(save: true);
        UpdateHeaderAndStatus();
    }

    private void StatusColToggle_Click(object sender, RoutedEventArgs e)
    {
        if (IsVertical) return;
        _library.Prefs.TwoColumns = !_library.Prefs.TwoColumns;
        _library.SavePrefs();
        PushGeometryToReader();
        UpdateHeaderAndStatus();
    }

    private void FontSmaller_Click(object sender, RoutedEventArgs e) => AdjustFontSize(-1);
    private void FontLarger_Click(object sender, RoutedEventArgs e) => AdjustFontSize(+1);

    private void StatusPaperToggle_Click(object sender, RoutedEventArgs e)
    {
        var cur = PaperAppearance.Resolve(_library, _settings);
        Paper target = cur.IsDark ? Paper.Kami : Paper.KamiNight;
        if (PaperAppearance.PickPreset(_library, target, _settings, out var updated, perBookOverride: _ownSettings))
            _settings = updated;
        PushSettingsToReader(save: true);
    }

    private void BookStage_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        ++_pageTurnToken;
        _pageTurnOverlay.Cancel();
        _pageTurnOverlay.InvalidateSnapshots();
        UpdateFloatingBarResponsiveLayout();
        if (_pager.IsInitialized)
        {
            if (_resizeGeometryTimer is null)
            {
                _resizeGeometryTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(60) };
                _resizeGeometryTimer.Tick += (_, _) =>
                {
                    _resizeGeometryTimer.Stop();
                    if (_disposed || !_pager.IsInitialized) return;
                    PushGeometryToReader();
                    UpdateHeaderAndStatus();
                };
            }
            _resizeGeometryTimer.Stop();
            _resizeGeometryTimer.Start();
        }
    }

    private void ExitListenOnly_Click(object sender, RoutedEventArgs e)
    {
        ListenOnlyCover.Visibility = Visibility.Collapsed;
        ApplyPaperAndChrome();
    }

    private void ReaderAlertAction_Click(object sender, RoutedEventArgs e)
    {
        ReaderAlertBanner.Visibility = Visibility.Collapsed;
        _alertTimer?.Stop();
        _alertAction?.Invoke();
    }

    private bool IsPaneTabActiveAndVisible()
    {
        try
        {
            if (_ownerWindow is null) return false;
            if (_ownerWindow.IsHostOccluded) return false;
            if (_ownerWindow.AppWindow is { IsVisible: false }) return false;
            if (_ownerWindow.AppWindow?.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized)
                return false;
            var activeTab = _ownerWindow.ActiveTab;
            if (activeTab is null) return false;
            if (_ownerTab is not null)
                return ReferenceEquals(activeTab, _ownerTab);
            return activeTab.ContainsBookId(_bookId);
        }
        catch
        {
            return false;
        }
    }

    private void OnTimeTrackerTick()
    {
        if (_disposed) return;
        bool playing = _audio?.IsPlaying == true;
        if (playing)
        {
            _accumListenSec += 30;
        }
        else if (IsPaneTabActiveAndVisible())
        {
            _accumReadSec += 30;
        }
        else
        {
            _lastTimeTickUtc = DateTime.UtcNow;
            return;
        }
        _lastTimeTickUtc = DateTime.UtcNow;
        FlushReadingTime();
    }

    private void FlushReadingTime(bool includePartial = false)
    {
        if (_disposed) return;
        if (includePartial)
        {
            uint partialSec = (uint)Math.Clamp((DateTime.UtcNow - _lastTimeTickUtc).TotalSeconds, 0, 29);
            if (partialSec >= 5)
            {
                if (_audio?.IsPlaying == true) _accumListenSec += partialSec;
                else if (IsPaneTabActiveAndVisible()) _accumReadSec += partialSec;
            }
            _lastTimeTickUtc = DateTime.UtcNow;
        }

        if (_accumReadSec > 0 || _accumListenSec > 0)
        {
            uint readSec = _accumReadSec;
            uint listenSec = _accumListenSec;
            uint sec = _currentSection;
            string bookId = _bookId;
            _accumReadSec = 0;
            _accumListenSec = 0;
            if (includePartial)
            {
                try { _library.AddTime(bookId, sec, readSec, listenSec); } catch { }
            }
            else
            {
                ChainFlushWork(() => _library.AddTime(bookId, sec, readSec, listenSec));
            }
        }
    }

    private static Color ShiftColor(Color c, int delta) => Color.FromArgb(
        c.A,
        (byte)Math.Clamp(c.R + delta, 0, 255),
        (byte)Math.Clamp(c.G + delta, 0, 255),
        (byte)Math.Clamp(c.B + delta, 0, 255));

    private static Color ParseHexColor(string? hex, Color fallback)
    {
        if (string.IsNullOrWhiteSpace(hex)) return fallback;
        string s = hex.Trim().TrimStart('#');
        if (s.Length == 6 &&
            byte.TryParse(s[0..2], System.Globalization.NumberStyles.HexNumber, null, out byte r) &&
            byte.TryParse(s[2..4], System.Globalization.NumberStyles.HexNumber, null, out byte g) &&
            byte.TryParse(s[4..6], System.Globalization.NumberStyles.HexNumber, null, out byte b))
        {
            return Color.FromArgb(255, r, g, b);
        }
        return fallback;
    }

    public (UIElement HostElement, ReaderWebViewHost? WebViewHost) GetWebViewCaptureTarget() =>
        (BookStage, _pager.IsInitialized ? _pager.Current : null);

    public async Task<bool> SaveCompositeScreenshotAsync(string path)
    {
        try
        {
            await QuoteShareDialog.SaveElementPngAsync(RootGrid, path);
            return File.Exists(path);
        }
        catch { return false; }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _timeTracker.Stop();
        _settingsPushTimer?.Stop();
        _resizeGeometryTimer?.Stop();
        _tocFilterTimer?.Stop();
        _bookOpening.Stop();
        _alertTimer?.Stop();
        _companionUndoTimer?.Stop();
        try { _companionWindow?.DestroyWindow(); } catch { }
        _companionWindow = null;
        DisposeFloatingBar();
        DisposeRestReminder();
        DisposeProgressNav();
        CloseShadowingOverlay();
        try { _translateCts?.Cancel(); _translateCts?.Dispose(); } catch { }
        try { _sentenceTransCts?.Cancel(); _sentenceTransCts?.Dispose(); } catch { }
        CancelCompanionTurn();
        FlushReadCoverage();
        FlushReadingTime(includePartial: true);
        SaveCurrentProgress(synchronous: true);
        if (!App.CurrentApp.IsExitingApp) _library.Sync.PushIfDirty();
        _disposed = true;
        ++_pageTurnToken;
        _pageTurnOverlay.Dispose();
        DisposeAudioPlayer();
        try { DictEntryWebView.Close(); } catch { }
        try { _pager.Dispose(); } catch { }
    }
}
