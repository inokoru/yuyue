using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Data.Pdf;
using Windows.Foundation;
using Windows.Storage;
using Windows.Storage.Streams;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Pdf;
using Yuyue.Speech;
using Yuyue.UI.Controls;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Pdf;

/// <summary>
/// Native Windows 11 PDF reader tab (<see cref="ITabContent"/> &amp; <see cref="IMiniPlayerSource"/>).
/// Renders crisp WinRT <see cref="PdfDocument"/> pages with continuous/single/two-page layouts, Ctrl+Wheel zoom,
/// warm night mode, PDF outline &amp; full-text search, annotations pane, and integrated read-aloud with Mini Player.
/// </summary>
public sealed partial class PdfTabView : UserControl, ITabContent, IMiniPlayerSource
{
    private MainWindow _ownerWindow;
    private readonly LibraryService _library;
    private readonly string _bookId;
    private readonly BookDetail _detail;
    private readonly AudioPlayer _audio;
    private readonly DispatcherTimer _scrollRenderTimer;
    private readonly DispatcherTimer _progressSaveTimer;
    private DispatcherTimer? _pdfAlertTimer;
    private Action? _pdfAlertAction;
    private Action? _lastPdfMarkUndoAction;

    private string? _pdfPath;
    private PdfDocument? _pdfDoc;
    private int _pageCount;
    private int _currentPage;
    private double _zoom = 1.0;
    private string _layoutMode; // scroll | single | double
    private bool _nightMode;
    private bool _cropMargins;
    private PdfCropPlan? _cropPlan;
    private bool _leftOpen;
    private double _leftPaneWidth = 240;
    private bool _isFullScreen;
    private string _leftTab = "outline"; // outline | search
    private bool _rightOpen;
    private string _outlineFilterQuery = "";
    private string _searchQuery = "";
    private IReadOnlyList<(string Title, int PageZeroBased, int Level)>? _cachedOutline;
    private string? _cachedOutlinePath;
    private int _searchGen;
    private int _outlineLoadGen;
    private DispatcherTimer? _outlineFilterTimer;
    private IReadOnlyList<string> _currentPageSentences = [];
    private int _speakingIdx = -1;
    private bool _disposed;

    // Continuous scroll virtualization & render concurrency state
    private double[] _pageAspects = [];
    private readonly List<Border> _scrollPageContainers = [];
    private double[] _scrollPageHeights = [];
    private readonly HashSet<int> _renderedScrollPages = [];
    private readonly HashSet<int> _renderingScrollPages = [];
    private PdfFit? _preferredFit;
    private PdfFit EffectiveFit => _preferredFit ?? (IsPagedMode ? PdfFit.Page : PdfFit.Width);
    private bool IsPagedMode => _layoutMode is "single" or "double";
    private readonly DispatcherTimer _resizeTimer = new() { Interval = System.TimeSpan.FromMilliseconds(140) };
    private int _renderSeq;
    private int _scrollRenderGen;
    private int _pendingTurnDirection; // +1 forward, -1 backward, 0 direct jump
    private long _lastWheelTurnTick;
    private bool _suppressScrollTracking;
    private long _suppressScrollUntilTick;
    private readonly PointerEventHandler _scrollerPointerPressedHandler;
    private readonly PointerEventHandler _scrollerPointerReleasedHandler;
    private Point? _backdropPointerDownInHost;
    private uint _backdropPointerId;
    private bool _backdropPointerIsTouch;
    private bool _suppressedBackdropTurnOnDown;
    private long _overlayHandledPagedClickTick;

    private bool IsEffectiveDark => _nightMode || ThemeHelper.IsDark(_library.Prefs.ToElementTheme());

    private static string NormalizeLayoutMode(string? mode) => mode switch
    {
        "single" => "single",
        "double" => "double",
        "scroll" => "scroll",
        _ => "scroll",
    };

    private static int ResolveMarkPageIndex(Mark mk) =>
        (int)(mk.Start.Sentence > 0 ? mk.Start.Sentence : mk.Section);

    // ITabContent
    public string TabId { get; }
    public string TabTitle => _detail.Summary.Title;
    public string? BookId => _bookId;
    public string TabKind => "pdf";
    public string TabIconName => "doc-lines";
    public bool IsPinned => false;
    public bool IsAudioPlaying => !_disposed && _audio.IsPlaying;
    public PaperChromeTheme? ActivePaperChrome => _activePaperChrome;
    private PaperChromeTheme? _activePaperChrome;
    public UIElement ViewElement => this;
    public bool SupportsLeftSidebar => true;
    public bool IsLeftSidebarOpen => _leftOpen;
    public string LeftSidebarToolTip => _leftOpen ? "收起目录与搜索 (Ctrl+B)" : "展开目录与搜索 (Ctrl+B)";
    public void ToggleLeftSidebar() => ToggleLeftPane();
    public event Action? TabMetaChanged;

    // IMiniPlayerSource
    string IMiniPlayerSource.SourceId => $"pdf:{_bookId}";
    string IMiniPlayerSource.Title => _detail.Summary.Title;
    string IMiniPlayerSource.Subtitle => _speakingIdx >= 0 && _speakingIdx < _currentPageSentences.Count
        ? _currentPageSentences[_speakingIdx]
        : $"第 {_currentPage + 1} / {Math.Max(1, _pageCount)} 页";
    string? IMiniPlayerSource.CoverPath => _detail.Summary.CoverPath;
    bool IMiniPlayerSource.IsPlaying => !_disposed && _audio.IsPlaying;
    double IMiniPlayerSource.ProgressRatio => _pageCount > 0 ? Math.Clamp((double)(_currentPage + 1) / _pageCount, 0, 1) : 0;
    double IMiniPlayerSource.PlaybackRate => _audio.Rate;
    public event Action? StateChanged;

    private sealed class PdfTabTransferState
    {
        public required string BookId { get; init; }
        public required uint Page { get; init; }
        public bool AutoListen { get; init; }
        public double Zoom { get; init; } = 1.0;
        public bool LeftOpen { get; init; }
        public string LeftTab { get; init; } = "outline";
        public double LeftPaneWidth { get; init; } = 240;
        public bool RightOpen { get; init; }
        public string SearchQuery { get; init; } = "";
        public string OutlineFilterQuery { get; init; } = "";
    }

    public PdfTabView(MainWindow ownerWindow, LibraryService library, string bookId, bool autoListen = false, uint? initialPage = null)
        : this(ownerWindow, library, bookId, autoListen, initialPage, transferState: null)
    {
    }

    private PdfTabView(
        MainWindow ownerWindow,
        LibraryService library,
        string bookId,
        bool autoListen,
        uint? initialPage,
        PdfTabTransferState? transferState)
    {
        _ownerWindow = ownerWindow;
        _library = library;
        _bookId = bookId;
        TabId = $"pdf:{bookId}:{Guid.NewGuid():N}";
        _detail = _library.GetBookDetail(bookId);

        InitializeComponent();

        string rawLayout = _library.Prefs.PdfBookLayouts.TryGetValue(bookId, out var savedLay) ? savedLay : "scroll";
        _layoutMode = NormalizeLayoutMode(rawLayout);
        if (_library.Prefs.PdfBookFits.TryGetValue(bookId, out var savedFit) && Enum.TryParse(savedFit, out PdfFit parsedFit))
            _preferredFit = parsedFit;
        _scrollerPointerPressedHandler = new PointerEventHandler(PdfScroller_PointerPressed);
        _scrollerPointerReleasedHandler = new PointerEventHandler(PdfScroller_PointerReleased);
        PdfScroller.AddHandler(UIElement.PointerPressedEvent, _scrollerPointerPressedHandler, handledEventsToo: true);
        PdfScroller.AddHandler(UIElement.PointerReleasedEvent, _scrollerPointerReleasedHandler, handledEventsToo: true);
        _resizeTimer.Tick += (_, _) =>
        {
            _resizeTimer.Stop();
            _ = RenderVisiblePagesAsync();
        };
        _nightMode = _library.Prefs.PdfNightBooks.Contains(bookId);
        _cropMargins = _library.Prefs.PdfCropBooks.Contains(bookId);
        if (transferState is not null)
        {
            _zoom = Math.Clamp(transferState.Zoom, 0.5, 3.0);
            _leftOpen = transferState.LeftOpen;
            _leftTab = string.IsNullOrWhiteSpace(transferState.LeftTab) ? "outline" : transferState.LeftTab;
            _leftPaneWidth = Math.Clamp(transferState.LeftPaneWidth, 180, 380);
            _rightOpen = transferState.RightOpen;
            _searchQuery = transferState.SearchQuery ?? "";
            _outlineFilterQuery = transferState.OutlineFilterQuery ?? "";
            autoListen = autoListen || transferState.AutoListen;
            initialPage ??= transferState.Page;
        }
        _currentPage = initialPage is uint p0
            ? (int)p0
            : (int)(_library.GetProgress(bookId)?.Position.Sentence ?? 0);

        _scrollRenderTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(90) };
        _scrollRenderTimer.Tick += (_, _) =>
        {
            _scrollRenderTimer.Stop();
            if (_disposed || _layoutMode != "scroll") return;
            _ = EnsureScrollViewportRenderedAsync(_renderSeq);
        };
        _progressSaveTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(450) };
        _progressSaveTimer.Tick += (_, _) =>
        {
            _progressSaveTimer.Stop();
            if (!_disposed) SaveProgress();
        };

        _audio = new AudioPlayer(_library);
        _audio.SetBookContext(_bookId, _detail.Summary.Language);
        _audio.SetVoice(_library.Prefs.GetVoiceForLanguage(_detail.Summary.Language));
        _audio.SetRate(_library.Prefs.SpeechRate);
        App.CurrentApp.BindAudioClaimOwner(_audio, this);

        _audio.SentenceStarted += OnAudioSentenceStarted;
        _audio.SentenceProgressSynced += OnAudioSentenceProgressSynced;
        _audio.PlayStateChanged += OnAudioPlayStateChanged;
        _audio.SectionFinished += OnAudioSectionFinished;
        _audio.VolumeChanged += () => DispatcherQueue.TryEnqueue(UpdateTtsIcons);
        BuildVolumeFlyout();

        _speechOverlayTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(55) };
        _speechOverlayTimer.Tick += (_, _) =>
        {
            if (_disposed || !_speakingPlaying || _listeningPage < 0)
            {
                _speechOverlayTimer.Stop();
                return;
            }
            RefreshPageOverlay(_listeningPage);
        };

        LeftSplitter.DragDelta += dx =>
        {
            _leftPaneWidth = Math.Clamp(_leftPaneWidth + dx, 180, 380);
            LeftCol.Width = new GridLength(_leftPaneWidth);
        };
        RightSplitter.DragDelta += dx =>
        {
            double cur = RightCol.Width.Value > 0 ? RightCol.Width.Value : 300;
            RightCol.Width = new GridLength(Math.Clamp(cur - dx, 220, 420));
        };

        TitleText.Text = _detail.Summary.Title;
        L10n.Skip(TitleText);
        L10n.Skip(TtsLineText);
        L10n.Skip(PdfSelNotePreviewText);
        L10n.Skip(PdfInfoPopupBody);
        if (_leftOpen)
        {
            LeftPaneHost.Visibility = Visibility.Visible;
            LeftSplitter.Visibility = Visibility.Visible;
            LeftCol.Width = new GridLength(_leftPaneWidth);
        }
        if (_rightOpen)
        {
            RightPaneHost.Visibility = Visibility.Visible;
            RightSplitter.Visibility = Visibility.Visible;
            RightCol.Width = new GridLength(300);
            RightSplitCol.Width = new GridLength(6);
        }
        ApplyAppearance();
        _library.Kosync.PullBookAsync(_bookId);
        _ = LoadPdfAsync(autoListen);
    }

    private void OnAudioSentenceStarted(int idx, int durMs, bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _speakingIdx = idx;
            _speakingDurMs = durMs;
            _speakingElapsedMs = 0;
            _speakingAnchorUtc = DateTime.UtcNow;
            _speakingPlaying = playing;
            if (playing && durMs > 0) _speechOverlayTimer.Start();
            else _speechOverlayTimer.Stop();
            if (idx >= 0 && idx < _currentPageSentences.Count)
            {
                string lineText = _currentPageSentences[idx];
                TtsLineText.Text = lineText;
                string prevTxt = idx > 0 ? _currentPageSentences[idx - 1] : "";
                string nextTxt = idx + 1 < _currentPageSentences.Count ? _currentPageSentences[idx + 1] : "";
                var cap = DesktopCaptionService.Shared;
                cap.ClearSourceActions();
                cap.OnMarkHeard = () =>
                {
                    if (_disposed || _listeningPage < 0) return;
                    try { _library.AddBookmark(_bookId, (uint)_listeningPage, (uint)Math.Max(0, idx)); } catch { }
                };
                cap.UpdatePlayback(
                    new CaptionLiveLine(
                        Source: CaptionSourceKind.Pdf,
                        BookId: _bookId,
                        BookTitle: _detail.Summary.Title,
                        ChapterTitle: L10n.T($"第 {Math.Max(1, _listeningPage + 1)} 页"),
                        Text: lineText,
                        PrevText: prevTxt,
                        NextText: nextTxt,
                        SeqLabel: $"{idx + 1:00} / {Math.Max(1, _currentPageSentences.Count):00}",
                        LineIndex: idx,
                        Author: _detail.Summary.Authors.FirstOrDefault() ?? "",
                        CoverPath: _detail.Summary.CoverPath),
                    durationMs: durMs > 0 ? durMs : Math.Max(1200.0, lineText.Length * 210.0),
                    elapsedMs: 0,
                    playing: playing,
                    rate: _audio.Rate);
            }
            if (_listeningPage >= 0) RefreshPageOverlay(_listeningPage);
            StateChanged?.Invoke();
        });
    }

    private void OnAudioSentenceProgressSynced(int idx, int durMs, int elapsedMs, bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || idx != _speakingIdx) return;
            _speakingDurMs = durMs;
            _speakingElapsedMs = elapsedMs;
            _speakingAnchorUtc = DateTime.UtcNow;
            _speakingPlaying = playing;
            if (playing && durMs > 0 && elapsedMs < durMs) _speechOverlayTimer.Start();
            else _speechOverlayTimer.Stop();
            if (_listeningPage >= 0) RefreshPageOverlay(_listeningPage);
            double fallbackDur = idx >= 0 && idx < _currentPageSentences.Count
                ? Math.Max(1200.0, _currentPageSentences[idx].Length * 210.0)
                : 1500.0;
            DesktopCaptionService.Shared.SyncProgress(
                CaptionSourceKind.Pdf,
                durationMs: durMs > 0 ? durMs : fallbackDur,
                elapsedMs: elapsedMs,
                playing: playing,
                rate: _audio.Rate);
        });
    }

    private void OnAudioPlayStateChanged(bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (!playing && _speakingPlaying)
            {
                _speakingElapsedMs = Math.Clamp(
                    _speakingElapsedMs + (int)(DateTime.UtcNow - _speakingAnchorUtc).TotalMilliseconds,
                    0,
                    Math.Max(0, _speakingDurMs));
                _speakingPlaying = false;
                _speechOverlayTimer.Stop();
            }
            if (_listeningPage >= 0) RefreshPageOverlay(_listeningPage);
            if (playing)
            {
                App.CurrentApp.ClaimAudioPlayback(this, () => { if (!_disposed) _audio.Pause(); });
                App.CurrentApp.SetActiveMiniPlayerSource(this);
            }
            _library.SystemIntegration.SetAudioPlaying(this, playing, _detail.Summary.Title, ToggleListen);
            DesktopCaptionService.Shared.SetPlaying(playing, CaptionSourceKind.Pdf);
            UpdateTtsIcons();
            TabMetaChanged?.Invoke();
            StateChanged?.Invoke();
        });
    }

    private void OnAudioSectionFinished()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (_currentPage + 1 < _pageCount)
            {
                JumpToPage(_currentPage + 1);
                StartReadCurrentPage();
            }
            else
            {
                DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Pdf);
            }
        });
    }

    private async Task LoadPdfAsync(bool autoListen)
    {
        try
        {
            _pdfPath = _library.TryOriginalFile(_bookId);
            if (string.IsNullOrEmpty(_pdfPath) || !File.Exists(_pdfPath))
            {
                if (_disposed) return;
                ErrorText.Text = L10n.T("未找到该 PDF 原始文件，请重新导入。");
                ErrorText.Visibility = Visibility.Visible;
                return;
            }
            var sf = await StorageFile.GetFileFromPathAsync(_pdfPath);
            if (_disposed) return;
            _pdfDoc = await PdfDocument.LoadFromFileAsync(sf);
            if (_disposed) return;
            _pageCount = (int)_pdfDoc.PageCount;
            _currentPage = Math.Clamp(_currentPage, 0, Math.Max(0, _pageCount - 1));
            var doc = _pdfDoc;
            var pdfPath = _pdfPath;
            _pageAspects = await Task.Run(() => PdfInfoReader.GetPageAspectRatios(doc, pdfPath));
            if (_disposed) return;
            if (_cropMargins)
            {
                _cropPlan = await PdfCropHelper.AnalyzeAsync(_pdfDoc, _currentPage);
                if (_disposed) return;
            }
            PdfScroller.SizeChanged += ViewportChanged;
            await RenderVisiblePagesAsync();
            if (_disposed) return;
            UpdateHeaderLabels();
            if (autoListen) StartReadCurrentPage();
        }
        catch (Exception ex)
        {
            if (_disposed) return;
            ErrorText.Text = ex.HResult == unchecked((int)0x80070056)
                ? L10n.T("此 PDF 受密码保护，请先解除密码后再导入。")
                : UserErrorFormatter.Format(ex, "无法打开此 PDF，文件可能已损坏或格式不受支持。");
            ErrorText.Visibility = Visibility.Visible;
        }
    }

    private PdfCropRect GetActiveCropRect(int pageIdx) =>
        _cropMargins && _cropPlan is not null ? _cropPlan.RectFor(pageIdx) : PdfCropRect.Full;

    private async Task<PdfCropRect> ResolveRenderCropRectAsync(int pageIdx)
    {
        if (!_cropMargins || _pdfDoc is null || _cropPlan is null) return PdfCropRect.Full;
        if (_cropPlan.TryGetVerified(pageIdx, out var verified)) return verified;
        var reference = _cropPlan.RectFor(pageIdx);
        var detected = await PdfCropHelper.DetectPageAsync(_pdfDoc, pageIdx);
        var resolved = detected is null
            ? reference
            : detected.IsFull
                ? PdfCropRect.Full
                : detected.Union(reference).ClampedMinimum();
        _cropPlan.SetVerified(pageIdx, resolved);
        return resolved;
    }

    private double GetPageAspect(int pageIdx)
    {
        double raw = (pageIdx >= 0 && pageIdx < _pageAspects.Length && _pageAspects[pageIdx] > 0)
            ? _pageAspects[pageIdx]
            : 1.414;
        var crop = GetActiveCropRect(pageIdx);
        return crop.IsFull ? raw : Math.Clamp(raw * (crop.H / Math.Max(0.01, crop.W)), 0.25, 4.0);
    }

    private TextBlock MakeScrollPlaceholder(int pageIdx, SolidColorBrush fgBrush) =>
        new()
        {
            Text = $"{pageIdx + 1}",
            FontSize = 13,
            Foreground = fgBrush,
            Opacity = 0.45,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };

    private double GetScrollPageOffsetY(int pageIdx)
    {
        double y = PagesStack.Padding.Top;
        double spacing = PagesStack.Spacing;
        int limit = Math.Min(pageIdx, _scrollPageHeights.Length);
        for (int i = 0; i < limit; i++)
            y += _scrollPageHeights[i] + spacing;
        return y;
    }

    private void ScrollToPageInScrollMode(int pageIdx)
    {
        if (_disposed || _scrollPageContainers.Count == 0) return;
        double targetY = Math.Max(0, GetScrollPageOffsetY(pageIdx) - 12);
        PagesStack.UpdateLayout();
        PdfScroller.ChangeView(null, targetY, null, disableAnimation: true);
        if (targetY > 1 && PdfScroller.ScrollableHeight < targetY - 2)
        {
            int capturedPage = pageIdx;
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
            {
                if (_disposed || _layoutMode != "scroll" || _currentPage != capturedPage) return;
                _suppressScrollTracking = true;
                _suppressScrollUntilTick = Environment.TickCount64 + 350;
                double retryY = Math.Max(0, GetScrollPageOffsetY(capturedPage) - 12);
                PdfScroller.ChangeView(null, retryY, null, disableAnimation: true);
            });
        }
    }

    private int FindVisiblePageIndex()
    {
        if (_scrollPageHeights.Length == 0) return 0;
        double offsetY = PdfScroller.VerticalOffset;
        double viewportH = PdfScroller.ViewportHeight > 0 ? PdfScroller.ViewportHeight : 600;
        if (offsetY <= 1) return 0;
        if (PdfScroller.ScrollableHeight > 0 && offsetY >= PdfScroller.ScrollableHeight - 2)
            return _scrollPageHeights.Length - 1;

        double viewTop = offsetY;
        double viewBottom = offsetY + viewportH;
        double spacing = PagesStack.Spacing;
        double y = PagesStack.Padding.Top;

        int bestPage = _currentPage;
        double bestOverlap = -1;
        for (int i = 0; i < _scrollPageHeights.Length; i++)
        {
            double h = _scrollPageHeights[i];
            double top = y;
            double bottom = y + h;
            double overlap = Math.Min(viewBottom, bottom) - Math.Max(viewTop, top);
            if (overlap > bestOverlap)
            {
                bestOverlap = overlap;
                bestPage = i;
            }
            if (top > viewBottom) break;
            y = bottom + spacing;
        }
        return Math.Clamp(bestPage, 0, _scrollPageHeights.Length - 1);
    }

    private (int First, int Last) FindVisiblePageRange(int? centerPageOverride = null)
    {
        if (_scrollPageHeights.Length == 0) return (0, -1);
        if (centerPageOverride is int cp)
        {
            int f = Math.Clamp(cp - 2, 0, _scrollPageHeights.Length - 1);
            int l = Math.Clamp(cp + 4, 0, _scrollPageHeights.Length - 1);
            return (f, l);
        }

        double offsetY = PdfScroller.VerticalOffset;
        double viewportH = PdfScroller.ViewportHeight > 0 ? PdfScroller.ViewportHeight : 700;
        double preloadTop = Math.Max(0, offsetY - viewportH * 1.2);
        double preloadBottom = offsetY + viewportH * 2.2;
        double spacing = PagesStack.Spacing;
        double y = PagesStack.Padding.Top;
        int first = -1, last = -1;
        for (int i = 0; i < _scrollPageHeights.Length; i++)
        {
            double top = y;
            double bottom = y + _scrollPageHeights[i];
            if (bottom >= preloadTop && top <= preloadBottom)
            {
                if (first < 0) first = i;
                last = i;
            }
            if (top > preloadBottom) break;
            y = bottom + spacing;
        }
        if (first < 0)
        {
            first = Math.Clamp(_currentPage - 2, 0, _scrollPageHeights.Length - 1);
            last = Math.Clamp(_currentPage + 4, 0, _scrollPageHeights.Length - 1);
        }
        else
        {
            first = Math.Max(0, first - 1);
            last = Math.Min(_scrollPageHeights.Length - 1, last + 2);
        }
        return (first, last);
    }

    private void ViewportChanged(object sender, SizeChangedEventArgs e)
    {
        _resizeTimer.Stop();
        if (!_disposed && e.NewSize.Width > 0 && e.NewSize.Height > 0) _resizeTimer.Start();
    }

    private double DisplayWidth(double aspect)
    {
        var padding = PagesStack.Padding;
        int columns = _layoutMode == "double" && _pageCount > 1 ? 2 : 1;
        return _zoom * PdfViewport.PageWidth(EffectiveFit,
            PdfScroller.ActualWidth - padding.Left - padding.Right,
            PdfScroller.ActualHeight - padding.Top - padding.Bottom, aspect, columns);
    }

    private static void AnimatePageSlide(UIElement target, int direction)
    {
        var tt = new TranslateTransform { X = direction * 52.0 };
        target.RenderTransform = tt;
        target.Opacity = 0.42;
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        var dur = new Duration(System.TimeSpan.FromMilliseconds(185));
        var xAnim = new DoubleAnimation { From = direction * 52.0, To = 0.0, Duration = dur, EasingFunction = ease };
        var opAnim = new DoubleAnimation { From = 0.42, To = 1.0, Duration = dur, EasingFunction = ease };
        Storyboard.SetTarget(xAnim, tt);
        Storyboard.SetTargetProperty(xAnim, "X");
        Storyboard.SetTarget(opAnim, target);
        Storyboard.SetTargetProperty(opAnim, "Opacity");
        var sb = new Storyboard();
        sb.Children.Add(xAnim);
        sb.Children.Add(opAnim);
        sb.Begin();
    }

    private async Task RenderVisiblePagesAsync()
    {
        if (_pdfDoc is null || _disposed || _pageCount <= 0) return;
        int seq = ++_renderSeq;
        _scrollRenderGen++;
        _scrollRenderTimer.Stop();
        int slideDir = _pendingTurnDirection;
        _pendingTurnDirection = 0;

        HidePdfSelectionCard();

        if (IsPagedMode)
        {
            bool twoUp = _layoutMode == "double";
            int spreadIdx = PdfPaging.SpreadIndex(_currentPage, _pageCount, twoUp);
            int[] spreadPages = PdfPaging.PagesInSpread(spreadIdx, _pageCount, twoUp);
            if (spreadPages.Length == 0) return;
            _currentPage = spreadPages[0];

            var renderedBorders = new List<Border>(spreadPages.Length);
            foreach (int pg in spreadPages)
            {
                var border = await RenderSinglePageBorderAsync(pg);
                if (_disposed || seq != _renderSeq) return;
                renderedBorders.Add(border);
            }

            // Swap atomically after bitmaps are ready so horizontal page turns never flash blank.
            PagesStack.Children.Clear();
            PagesStack.VerticalAlignment = VerticalAlignment.Center;
            _scrollPageContainers.Clear();
            _renderedScrollPages.Clear();
            _renderingScrollPages.Clear();
            _scrollPageHeights = [];
            foreach (int stale in _pageOverlays.Keys.Where(k => !spreadPages.Contains(k)).ToArray())
                _pageOverlays.Remove(stale);

            UIElement stageElement;
            if (twoUp && renderedBorders.Count > 1)
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = PdfViewport.SpreadGap, HorizontalAlignment = HorizontalAlignment.Center };
                foreach (var b in renderedBorders) row.Children.Add(b);
                stageElement = row;
            }
            else
            {
                stageElement = renderedBorders[0];
            }

            PagesStack.Children.Add(stageElement);
            PdfScroller.ChangeView(0, 0, null, disableAnimation: true);
            if (slideDir != 0 && !_library.Prefs.GlobalEinkMode && _library.Prefs.EffectivePageTurnStyle() != Yuyue.Reader.PageTurnStyle.None)
                AnimatePageSlide(stageElement, slideDir);

            SaveProgress();
            UpdateHeaderLabels();
            StateChanged?.Invoke();
            return;
        }

        PagesStack.Children.Clear();
        PagesStack.VerticalAlignment = VerticalAlignment.Top;
        _scrollPageContainers.Clear();
        _renderedScrollPages.Clear();
        _renderingScrollPages.Clear();
        _pageOverlays.Clear();
        _scrollPageHeights = [];

        {
            // Full-document continuous scroll with lightweight placeholders for ALL pages + lazy viewport rendering
            bool dark = IsEffectiveDark;
            var pal = ThemeHelper.Palette(dark);
            var pageBg = ThemeHelper.Brush(_nightMode ? Color.FromArgb(255, 28, 27, 25) : Colors.White);
            var lineBrush = ThemeHelper.Brush(pal.Line);
            var mutedBrush = ThemeHelper.Brush(pal.T3);

            _scrollPageHeights = new double[_pageCount];

            for (int i = 0; i < _pageCount; i++)
            {
                double aspect = GetPageAspect(i);
                double baseW = DisplayWidth(aspect);
                double displayH = Math.Round(baseW * aspect);
                double outerH = displayH + 2;
                _scrollPageHeights[i] = outerH;
                var border = new Border
                {
                    Width = baseW + 2,
                    Height = outerH,
                    CornerRadius = new CornerRadius(4),
                    Background = pageBg,
                    BorderBrush = lineBrush,
                    BorderThickness = new Thickness(1),
                    Tag = i,
                    Child = MakeScrollPlaceholder(i, mutedBrush),
                };
                _scrollPageContainers.Add(border);
                PagesStack.Children.Add(border);
            }

            _suppressScrollTracking = true;
            _suppressScrollUntilTick = Environment.TickCount64 + 400;
            ScrollToPageInScrollMode(_currentPage);
            SaveProgress();
            UpdateHeaderLabels();
            await EnsureScrollViewportRenderedAsync(seq, centerPageOverride: _currentPage);
        }
    }

    private async Task EnsureScrollViewportRenderedAsync(int seq, int? centerPageOverride = null)
    {
        if (_disposed || _pdfDoc is null || seq != _renderSeq || _layoutMode != "scroll" || _scrollPageContainers.Count == 0)
            return;

        int gen = ++_scrollRenderGen;
        var (first, last) = FindVisiblePageRange(centerPageOverride);
        if (last < first) return;

        // Evict far-away bitmaps so long PDFs stay lean on memory
        int keepMin = Math.Max(0, first - 6);
        int keepMax = Math.Min(_scrollPageContainers.Count - 1, last + 6);
        List<int>? toEvict = null;
        foreach (int renderedIdx in _renderedScrollPages)
        {
            if ((renderedIdx < keepMin || renderedIdx > keepMax) && !_renderingScrollPages.Contains(renderedIdx))
            {
                toEvict ??= [];
                toEvict.Add(renderedIdx);
            }
        }
        if (toEvict is not null)
        {
            var mutedBrush = ThemeHelper.Brush(ThemeHelper.Palette(IsEffectiveDark).T3);
            foreach (int evIdx in toEvict)
            {
                _renderedScrollPages.Remove(evIdx);
                _pageOverlays.Remove(evIdx);
                if (evIdx >= 0 && evIdx < _scrollPageContainers.Count)
                    _scrollPageContainers[evIdx].Child = MakeScrollPlaceholder(evIdx, mutedBrush);
            }
        }

        int center = centerPageOverride ?? _currentPage;
        var order = Enumerable.Range(first, last - first + 1)
            .OrderBy(i => Math.Abs(i - center))
            .ToArray();

        foreach (int pageIdx in order)
        {
            if (_disposed || seq != _renderSeq || gen != _scrollRenderGen || _layoutMode != "scroll")
                return;
            if (_renderedScrollPages.Contains(pageIdx) || _renderingScrollPages.Contains(pageIdx))
                continue;
            await RenderIntoScrollBorderAsync(pageIdx, seq);
        }
    }

    private async Task RenderIntoScrollBorderAsync(int pageIdx, int seq)
    {
        if (_disposed || _pdfDoc is null || seq != _renderSeq || pageIdx < 0 || pageIdx >= _scrollPageContainers.Count)
            return;
        if (!_renderingScrollPages.Add(pageIdx))
            return;

        try
        {
            var crop = await ResolveRenderCropRectAsync(pageIdx);
            if (_disposed || seq != _renderSeq) return;
            using var page = _pdfDoc.GetPage((uint)pageIdx);
            double rawAspect = page.Size.Width > 0 && page.Size.Height > 0
                ? Math.Clamp(page.Size.Height / page.Size.Width, 0.25, 4.0)
                : ((pageIdx >= 0 && pageIdx < _pageAspects.Length && _pageAspects[pageIdx] > 0) ? _pageAspects[pageIdx] : 1.414);
            double aspect = crop.IsFull ? rawAspect : Math.Clamp(rawAspect * (crop.H / Math.Max(0.01, crop.W)), 0.25, 4.0);
            double displayW = DisplayWidth(aspect);
            double displayH = Math.Round(displayW * aspect);
            uint destW = (uint)Math.Clamp(Math.Round(displayW * 1.5), 400, 2400);
            using var stream = new InMemoryRandomAccessStream();
            var opts = new PdfPageRenderOptions
            {
                DestinationWidth = destW,
                BackgroundColor = _nightMode ? Color.FromArgb(255, 232, 228, 218) : Colors.White,
            };
            if (!crop.IsFull && page.Size.Width > 1 && page.Size.Height > 1)
            {
                opts.SourceRect = new Windows.Foundation.Rect(
                    crop.X * page.Size.Width,
                    crop.Y * page.Size.Height,
                    Math.Max(1.0, crop.W * page.Size.Width),
                    Math.Max(1.0, crop.H * page.Size.Height));
                opts.DestinationHeight = (uint)Math.Clamp(Math.Round(destW * aspect), 100, 4800);
            }
            await page.RenderToStreamAsync(stream, opts);
            if (_disposed || seq != _renderSeq) return;

            stream.Seek(0);
            var bmp = new BitmapImage();
            await bmp.SetSourceAsync(stream);
            if (_disposed || seq != _renderSeq || pageIdx >= _scrollPageContainers.Count) return;

            var border = _scrollPageContainers[pageIdx];
            border.Width = displayW + 2;
            double outerH = displayH + 2;
            if (Math.Abs(outerH - _scrollPageHeights[pageIdx]) > 1.0)
            {
                _scrollPageHeights[pageIdx] = outerH;
                border.Height = outerH;
            }
            border.Child = BuildInteractivePageSurface(pageIdx, bmp, displayW, displayH);
            _renderedScrollPages.Add(pageIdx);
        }
        catch { }
        finally
        {
            _renderingScrollPages.Remove(pageIdx);
        }
    }

    private async Task<Border> RenderSinglePageBorderAsync(int pageIdx)
    {
        var border = new Border
        {
            CornerRadius = new CornerRadius(4),
            Background = ThemeHelper.Brush(_nightMode ? Color.FromArgb(255, 28, 27, 25) : Colors.White),
            BorderBrush = ThemeHelper.Brush(ThemeHelper.Palette(IsEffectiveDark).Line),
            BorderThickness = new Thickness(1),
            Tag = pageIdx,
        };
        try
        {
            var crop = await ResolveRenderCropRectAsync(pageIdx);
            using var page = _pdfDoc!.GetPage((uint)pageIdx);
            double rawAspect = page.Size.Height / Math.Max(1, page.Size.Width);
            double aspect = crop.IsFull ? rawAspect : Math.Clamp(rawAspect * (crop.H / Math.Max(0.01, crop.W)), 0.25, 4.0);
            double displayW = DisplayWidth(aspect);
            double displayH = Math.Round(displayW * aspect);
            uint destW = (uint)Math.Clamp(Math.Round(displayW * 1.5), 400, 2400);
            using var stream = new InMemoryRandomAccessStream();
            var opts = new PdfPageRenderOptions
            {
                DestinationWidth = destW,
                BackgroundColor = _nightMode ? Color.FromArgb(255, 232, 228, 218) : Colors.White,
            };
            if (!crop.IsFull && page.Size.Width > 1 && page.Size.Height > 1)
            {
                opts.SourceRect = new Windows.Foundation.Rect(
                    crop.X * page.Size.Width,
                    crop.Y * page.Size.Height,
                    Math.Max(1.0, crop.W * page.Size.Width),
                    Math.Max(1.0, crop.H * page.Size.Height));
                opts.DestinationHeight = (uint)Math.Clamp(Math.Round(destW * aspect), 100, 4800);
            }
            await page.RenderToStreamAsync(stream, opts);
            stream.Seek(0);
            var bmp = new BitmapImage();
            await bmp.SetSourceAsync(stream);
            border.Child = BuildInteractivePageSurface(pageIdx, bmp, displayW, displayH);
        }
        catch { }
        return border;
    }

    public void JumpToPage(int pageZeroBased)
    {
        if (_disposed || _pageCount <= 0) return;
        _pendingTurnDirection = 0;
        _currentPage = Math.Clamp(pageZeroBased, 0, _pageCount - 1);
        if (_layoutMode == "scroll" && _scrollPageContainers.Count == _pageCount && _pdfDoc is not null)
        {
            _suppressScrollTracking = true;
            _suppressScrollUntilTick = Environment.TickCount64 + 400;
            ScrollToPageInScrollMode(_currentPage);
            SaveProgress();
            UpdateHeaderLabels();
            StateChanged?.Invoke();
            _ = EnsureScrollViewportRenderedAsync(_renderSeq, centerPageOverride: _currentPage);
            return;
        }
        _ = RenderVisiblePagesAsync();
    }

    private bool TurnPage(bool forward)
    {
        if (_disposed || _pageCount <= 0) return false;
        int next = PdfPaging.StepPage(_currentPage, forward, _layoutMode == "double", _pageCount);
        if (next == _currentPage) return false;
        _currentPage = next;
        _library.PageTurnSounds.PlayManualTurn(isReadingAloud: _audio.IsPlaying);
        if (_layoutMode == "scroll" && _scrollPageContainers.Count == _pageCount && _pdfDoc is not null)
        {
            _suppressScrollTracking = true;
            _suppressScrollUntilTick = Environment.TickCount64 + 400;
            ScrollToPageInScrollMode(_currentPage);
            SaveProgress();
            UpdateHeaderLabels();
            StateChanged?.Invoke();
            _ = EnsureScrollViewportRenderedAsync(_renderSeq, centerPageOverride: _currentPage);
            return true;
        }
        _pendingTurnDirection = forward ? 1 : -1;
        _ = RenderVisiblePagesAsync();
        return true;
    }

    public void TriggerListen() => StartReadCurrentPage();

    private void StartReadCurrentPage(int startSentenceIndex = 0)
    {
        if (_disposed || string.IsNullOrEmpty(_pdfPath)) return;
        try
        {
            var layout = GetOrLoadPageLayoutSync(_currentPage);
            var spanSents = YuyueCoreMethods.PageSentences(layout.Text);
            var sents = spanSents.Select(s => s.Text.Trim()).Where(s => s.Length > 0).ToArray();
            if (sents.Length == 0) return;
            _listeningPage = _currentPage;
            _activePageSentences = spanSents;
            _currentPageSentences = sents;
            TtsBarHost.Visibility = Visibility.Visible;
            _audio.SetMetadata(_detail.Summary.Title, $"第 {_currentPage + 1} 页", _detail.Summary.CoverPath);
            _audio.Start(sents, Math.Clamp(startSentenceIndex, 0, sents.Length - 1));
            App.CurrentApp.SetActiveMiniPlayerSource(this);
            UpdateTtsIcons();
            RefreshPageOverlay(_listeningPage);
        }
        catch { }
    }

    private void ToggleListen()
    {
        if (_disposed) return;
        if (TtsBarHost.Visibility != Visibility.Visible)
        {
            StartReadCurrentPage();
            return;
        }
        if (_audio.IsPlaying) _audio.Pause();
        else if (_speakingIdx >= 0) _audio.Resume();
        else StartReadCurrentPage();
    }

    private void SaveProgress()
    {
        try { _library.SaveProgress(_bookId, 0, (uint)Math.Max(0, _currentPage)); } catch { }
    }

    private static string LayoutLabel(string mode) => mode switch
    {
        "single" => L10n.T("左右翻页"),
        "double" => L10n.T("双页翻页"),
        _ => L10n.T("连续滚动"),
    };

    private void UpdateHeaderLabels()
    {
        int total = Math.Max(1, _pageCount);
        int[] spreadPages = _layoutMode == "double" && _pageCount > 0
            ? PdfPaging.PagesInSpread(PdfPaging.SpreadIndex(_currentPage, _pageCount, true), _pageCount, true)
            : [];
        if (spreadPages.Length == 2)
        {
            PageCounterText.Text = $"{spreadPages[0] + 1}–{spreadPages[1] + 1} / {total}";
            double pct = _pageCount > 0 ? (spreadPages[1] + 1.0) / _pageCount * 100.0 : 0;
            StatusLeftText.Text = L10n.T($"第 {spreadPages[0] + 1}–{spreadPages[1] + 1} / {total} 页") + $" · {pct:0.#}%";
        }
        else
        {
            PageCounterText.Text = $"{_currentPage + 1} / {total}";
            double pct = _pageCount > 0 ? (_currentPage + 1.0) / _pageCount * 100.0 : 0;
            StatusLeftText.Text = L10n.T($"第 {_currentPage + 1} / {total} 页") + $" · {pct:0.#}%";
        }
        FitBtn.Content = (_zoom == 1 ? FitLabel(EffectiveFit) : $"{Math.Round(_zoom * 100)}%") + " ▾";
        LayoutModeBtn.Content = LayoutLabel(_layoutMode) + " ▾";
        StatusRightText.Text = IsPagedMode
            ? L10n.T("← → / 滚轮 / 点击两侧翻页 · Ctrl+滚轮缩放")
            : L10n.T("Ctrl+滚轮缩放 · F11 全屏");
        UpdateEdgeTurnButtons();
    }

    private void UpdateEdgeTurnButtons()
    {
        bool showEdge = IsPagedMode && _pageCount > 1;
        bool canPrev = showEdge && PdfPaging.StepPage(_currentPage, false, _layoutMode == "double", _pageCount) != _currentPage;
        bool canNext = showEdge && PdfPaging.StepPage(_currentPage, true, _layoutMode == "double", _pageCount) != _currentPage;
        EdgePrevZone.Visibility = canPrev ? Visibility.Visible : Visibility.Collapsed;
        EdgeNextZone.Visibility = canNext ? Visibility.Visible : Visibility.Collapsed;
        if (!canPrev) EdgePrevBtn.Opacity = 0;
        if (!canNext) EdgeNextBtn.Opacity = 0;
    }

    private void UpdateTtsIcons()
    {
        if (_disposed) return;
        bool dark = IsEffectiveDark;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        TtsPrevBtn.Content = YYIcons.Make("chevron-left", 14, ThemeHelper.Brush(p.T1));
        TtsNextBtn.Content = YYIcons.Make("chevron-right", 14, ThemeHelper.Brush(p.T1));
        TtsPlayBtn.Background = ThemeHelper.Brush(tc.Fill);
        TtsPlayBtn.BorderThickness = new Thickness(0);
        TtsPlayBtn.Content = YYIcons.Make(_audio.IsPlaying ? "pause" : "play", 12, ThemeHelper.Brush(Colors.White), filled: true);
        TtsPipBtn.Content = YYIcons.Make("pip", 13.5, ThemeHelper.Brush(p.T2));
        TtsStopBtn.Content = YYIcons.Make("xmark", 12, ThemeHelper.Brush(p.T2));
        TtsRateBtn.Content = $"{_audio.Rate:0.##}×";
        BookVolumeControlBuilder.UpdateToolbarButton(
            TtsVolumeBtn,
            _audio.VolumeState,
            dark,
            _library.Prefs.Tint,
            ThemeHelper.Brush(p.T2));
    }

    private void BuildVolumeFlyout()
    {
        TtsVolumeBtn.Flyout = BookVolumeControlBuilder.CreateFlyout(
            getTheme: () => (IsEffectiveDark, _library.Prefs.Tint),
            getState: () => _audio.VolumeState,
            setFollowSystem: follow => _audio.SetFollowSystemVolume(follow),
            setVolume: vol => _audio.SetBookVolume(vol),
            toggleMute: () => _audio.ToggleMute());
    }

    private (bool Dark, YYTint Tint, int L10nRev, int TypoRev)? _appliedAppearanceKey;

    public void ApplyAppearance()
    {
        if (_disposed) return;
        bool dark = IsEffectiveDark;
        _appliedAppearanceKey = (dark, _library.Prefs.Tint, L10n.Revision, UiTypography.Revision);
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        // Unified warm reading paper chrome across tabstrip, toolbar, backdrop, and statusbar (eliminates 4-shade mismatch)
        Color chromeBg = dark ? Color.FromArgb(255, 29, 28, 26) : Color.FromArgb(255, 246, 243, 237);
        Color tabStripBg = dark ? Color.FromArgb(255, 22, 21, 20) : Color.FromArgb(255, 239, 235, 228);
        Color backdropBg = dark ? Color.FromArgb(255, 20, 19, 18) : Color.FromArgb(255, 237, 233, 226);
        Color line = dark ? Color.FromArgb(255, 48, 45, 41) : Color.FromArgb(255, 226, 221, 213);

        _activePaperChrome = new PaperChromeTheme(chromeBg, tabStripBg, p.T1, p.T2, line, dark);
        RootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, dark, _library.Prefs.Tint);
        RootGrid.Background = ThemeHelper.Brush(tabStripBg);
        LeftPaneHost.Background = new SolidColorBrush(Colors.Transparent);
        MainWorkspaceBorder.Background = ThemeHelper.Brush(chromeBg);
        MainWorkspaceBorder.BorderBrush = ThemeHelper.Brush(line);
        UpdateWorkspaceFrame();
        TopBar.Background = new SolidColorBrush(Colors.Transparent);
        TopBar.BorderBrush = ThemeHelper.Brush(line);
        StatusBarHost.Background = ThemeHelper.Brush(chromeBg);
        StatusBarHost.BorderBrush = ThemeHelper.Brush(line);
        TtsBarHost.Background = ThemeHelper.Brush(chromeBg);
        TtsBarHost.BorderBrush = ThemeHelper.Brush(line);
        CanvasHost.Background = ThemeHelper.Brush(backdropBg);

        LeftPaneBtn.Content = YYIcons.Make("panel-left", 14, ThemeHelper.Brush(_leftOpen ? tc.Accent : p.T2));
        PrevPageBtn.Content = YYIcons.Make("chevron-left", 14, ThemeHelper.Brush(p.T1));
        NextPageBtn.Content = YYIcons.Make("chevron-right", 14, ThemeHelper.Brush(p.T1));
        EdgePrevBtn.Content = YYIcons.Make("chevron-left", 15, ThemeHelper.Brush(p.T1));
        EdgeNextBtn.Content = YYIcons.Make("chevron-right", 15, ThemeHelper.Brush(p.T1));
        EdgePrevBtn.Background = ThemeHelper.Brush(p.Card);
        EdgeNextBtn.Background = ThemeHelper.Brush(p.Card);
        EdgePrevBtn.BorderBrush = ThemeHelper.Brush(p.Line);
        EdgeNextBtn.BorderBrush = ThemeHelper.Brush(p.Line);
        EdgePrevBtn.BorderThickness = new Thickness(1);
        EdgeNextBtn.BorderThickness = new Thickness(1);
        CropBtn.Content = YYIcons.Make("crop", 14, ThemeHelper.Brush(_cropMargins ? tc.Accent : p.T2));
        NightBtn.Content = YYIcons.Make("moon", 14, ThemeHelper.Brush(_nightMode ? tc.Accent : p.T2));
        ListenBtn.Content = YYIcons.Make("headphones", 14, ThemeHelper.Brush(_audio.IsPlaying ? tc.Accent : p.T2));
        NotesPaneBtn.Content = YYIcons.Make("square.and.pencil", 14, ThemeHelper.Brush(_rightOpen ? tc.Accent : p.T2));
        DetachBtn.Content = YYIcons.Make("detach", 13.5, ThemeHelper.Brush(p.T2));
        DetachBtn.Visibility = (_ownerWindow.IsPrimaryShell || _ownerWindow.CanTearOutTab(this))
            ? Visibility.Visible
            : Visibility.Collapsed;
        RefreshPdfDeleteButtonVisual(dark);

        L10n.ApplyTree(RootGrid);
        UpdateHeaderLabels();
        UpdateTtsIcons();
        RefreshAllVisibleOverlays();
        if (_leftOpen) RenderLeftPane();
        if (_rightOpen) RenderRightNotesPane();
        TabMetaChanged?.Invoke();
    }

    private void RenderLeftPane()
    {
        bool dark = IsEffectiveDark;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        LeftTabsBar.Children.Clear();
        var leftSeg = YYChrome.MakeSegmentedBar(
            [("outline", "目录"), ("search", "搜索")],
            _leftTab,
            cap =>
            {
                _leftTab = cap;
                RenderLeftPane();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        LeftTabsBar.Children.Add(leftSeg);

        LeftPaneBody.Children.Clear();
        _outlineFilterTimer?.Stop();
        if (_leftTab == "search")
        {
            var g = new Grid();
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            var resStack = new StackPanel { Spacing = 6, Padding = new Thickness(10, 0, 10, 16) };
            TextBox? box = null;

            async Task RunSearchAsync()
            {
                _searchQuery = (box?.Text ?? _searchQuery).Trim();
                int gen = ++_searchGen;
                resStack.Children.Clear();
                if (string.IsNullOrEmpty(_searchQuery) || string.IsNullOrEmpty(_pdfPath)) return;
                bool curDark = IsEffectiveDark;
                var curP = ThemeHelper.Palette(curDark);
                string query = _searchQuery;
                string pdfPath = _pdfPath;

                resStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("搜索中…"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(curP.T3),
                    Margin = new Thickness(4, 6, 4, 0),
                });

                List<(int PageZeroBased, int CharOffset, int MatchLen, string Snippet)> hits;
                try
                {
                    hits = await Task.Run(() => PdfInfoReader.SearchText(pdfPath, query).Take(80).ToList());
                }
                catch
                {
                    hits = [];
                }
                if (_disposed || gen != _searchGen) return;

                resStack.Children.Clear();
                foreach (var hit in hits)
                {
                    int pg = hit.PageZeroBased;
                    int charOff = hit.CharOffset;
                    int matchLen = hit.MatchLen;
                    var btn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        Padding = new Thickness(8, 6, 8, 6),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(curP.Card),
                        BorderBrush = ThemeHelper.Brush(curP.Line),
                        BorderThickness = new Thickness(1),
                        Content = L10n.Skip(new TextBlock { Text = $"{L10n.T($"第 {pg + 1} 页")} · {hit.Snippet}", FontSize = 11.5, Foreground = ThemeHelper.Brush(curP.T1), TextWrapping = TextWrapping.Wrap, MaxLines = 3 }),
                    };
                    btn.Click += (_, _) =>
                    {
                        int prevHitPg = _activeSearchHighlight?.Page ?? -1;
                        _activeSearchHighlight = (pg, charOff, matchLen);
                        if (prevHitPg >= 0 && prevHitPg != pg) RefreshPageOverlay(prevHitPg);
                        JumpToPage(pg);
                        RefreshPageOverlay(pg);
                    };
                    resStack.Children.Add(btn);
                }
                UiTypography.ApplyTree(resStack);
            }

            box = YYChrome.MakeSearchBox("在这个 PDF 里找", _searchQuery, height: 30, fontSize: 12, onCleared: () =>
            {
                _searchQuery = "";
                _searchGen++;
                resStack.Children.Clear();
            });
            box.Margin = new Thickness(10, 0, 10, 8);
            box.Padding = new Thickness(9, 0, 4, 0);
            box.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { _ = RunSearchAsync(); e.Handled = true; } };
            if (!string.IsNullOrWhiteSpace(_searchQuery)) _ = RunSearchAsync();
            Grid.SetRow(box, 0);
            var sv = new ScrollViewer { Content = resStack };
            Grid.SetRow(sv, 1);
            g.Children.Add(box);
            g.Children.Add(sv);
            LeftPaneBody.Children.Add(g);
        }
        else
        {
            var g = new Grid();
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var filterBox = YYChrome.MakeSearchBox("筛选章节…", _outlineFilterQuery, height: 30, fontSize: 12);
            filterBox.Margin = new Thickness(10, 0, 10, 8);
            filterBox.Padding = new Thickness(9, 0, 4, 0);

            var stack = new StackPanel { Spacing = 2, Padding = new Thickness(8, 2, 8, 24) };
            bool hasCachedOutline = !string.IsNullOrEmpty(_pdfPath)
                && string.Equals(_cachedOutlinePath, _pdfPath, StringComparison.OrdinalIgnoreCase)
                && _cachedOutline is not null;
            IReadOnlyList<(string Title, int PageZeroBased, int Level)> outline = hasCachedOutline
                ? _cachedOutline!
                : [];

            void AddOutlineRow(string title, int pg, int lvl, bool localizeTitle)
            {
                bool isCur = pg == _currentPage;
                var rowHost = new Grid();
                if (isCur)
                {
                    rowHost.Children.Add(new Border
                    {
                        Width = 3,
                        Height = 14,
                        CornerRadius = new CornerRadius(1.5),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        VerticalAlignment = VerticalAlignment.Center,
                        Margin = new Thickness(-8, 0, 0, 0),
                        Background = ThemeHelper.Brush(tc.Accent),
                    });
                }
                var tb = new TextBlock
                {
                    Text = localizeTitle ? L10n.T(title) : title,
                    FontSize = 12.5,
                    FontWeight = isCur ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(isCur ? tc.Accent : p.T1),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                if (!localizeTitle) L10n.Skip(tb);
                rowHost.Children.Add(tb);

                int pCap = pg;
                var b = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(12 + Math.Min(3, lvl) * 14, 7, 10, 7),
                    Background = isCur ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    UseSystemFocusVisuals = false,
                    Content = rowHost,
                };
                b.Click += (_, _) => JumpToPage(pCap);
                stack.Children.Add(b);
            }

            void PopulateOutline(string q)
            {
                stack.Children.Clear();
                if (outline.Count == 0)
                {
                    for (int i = 0; i < Math.Min(_pageCount, 200); i++)
                    {
                        string lbl = L10n.T($"第 {i + 1} 页");
                        if (!string.IsNullOrWhiteSpace(q) && !lbl.Contains(q, StringComparison.OrdinalIgnoreCase)) continue;
                        AddOutlineRow(lbl, i, 0, localizeTitle: false);
                    }
                }
                else
                {
                    foreach (var (title, pg, lvl) in outline)
                    {
                        if (!string.IsNullOrWhiteSpace(q) && !title.Contains(q, StringComparison.OrdinalIgnoreCase)) continue;
                        AddOutlineRow(title, pg, lvl, localizeTitle: false);
                    }
                }
            }

            filterBox.TextChanged += (_, _) =>
            {
                _outlineFilterQuery = filterBox.Text ?? "";
                if (string.IsNullOrEmpty(_outlineFilterQuery))
                {
                    _outlineFilterTimer?.Stop();
                    PopulateOutline(_outlineFilterQuery);
                    return;
                }
                _outlineFilterTimer?.Stop();
                _outlineFilterTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(100) };
                _outlineFilterTimer.Tick += (_, _) =>
                {
                    _outlineFilterTimer.Stop();
                    if (_disposed) return;
                    PopulateOutline(_outlineFilterQuery);
                };
                _outlineFilterTimer.Start();
            };

            if (hasCachedOutline || string.IsNullOrEmpty(_pdfPath))
            {
                PopulateOutline(_outlineFilterQuery);
            }
            else
            {
                stack.Children.Add(new TextBlock
                {
                    Text = L10n.T("正在加载目录…"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(12, 8, 12, 0),
                });
                int outlineGen = ++_outlineLoadGen;
                string outlinePath = _pdfPath;
                _ = Task.Run(() => PdfInfoReader.ExtractOutline(outlinePath)).ContinueWith(t =>
                {
                    IReadOnlyList<(string Title, int PageZeroBased, int Level)> loaded = t.IsCompletedSuccessfully ? t.Result : [];
                    if (_disposed) return;
                    DispatcherQueue.TryEnqueue(() =>
                    {
                        if (_disposed || outlineGen != _outlineLoadGen) return;
                        _cachedOutline = loaded;
                        _cachedOutlinePath = outlinePath;
                        outline = loaded;
                        PopulateOutline(_outlineFilterQuery);
                        UiTypography.ApplyTree(stack);
                    });
                });
            }

            var sv = new ScrollViewer
            {
                Content = stack,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Margin = new Thickness(0, 0, 0, 4),
            };
            Grid.SetRow(filterBox, 0);
            Grid.SetRow(sv, 1);
            g.Children.Add(filterBox);
            g.Children.Add(sv);
            LeftPaneBody.Children.Add(g);
        }
        UiTypography.ApplyTree(LeftTabsBar);
        UiTypography.ApplyTree(LeftPaneBody);
    }

    private void RenderRightNotesPane()
    {
        bool dark = IsEffectiveDark;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        PdfNotesStack.Children.Clear();
        var marks = _library.GetMarks(_bookId)
            .OrderBy(ResolveMarkPageIndex)
            .ThenBy(m => m.At)
            .ToList();
        if (marks.Count == 0)
        {
            PdfNotesStack.Children.Add(new TextBlock { Text = L10n.T("暂无划线。选中文字后按 1–4 即可标注，或点击上方「+ 记当前页」。"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap });
            UiTypography.ApplyTree(PdfNotesStack);
            return;
        }
        foreach (var mk in marks)
        {
            int pg = ResolveMarkPageIndex(mk);
            var card = new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 8, 8),
            };
            var s = new StackPanel { Spacing = 5 };
            var headerRow = new Grid();
            headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            headerRow.Children.Add(new TextBlock
            {
                Text = L10n.T($"第 {pg + 1} 页"),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var delBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                Content = YYIcons.Make("trash", 12, ThemeHelper.Brush(p.T3)),
            };
            ToolTipService.SetToolTip(delBtn, L10n.T("删除标注"));
            delBtn.Click += (_, _) =>
            {
                if (_disposed) return;
                DeletePdfMarkWithUndo(mk);
            };
            Grid.SetColumn(delBtn, 1);
            headerRow.Children.Add(delBtn);

            s.Children.Add(headerRow);
            s.Children.Add(BookVisuals.BuildHighlightedQuote(mk, p, dark, 12));
            if (!string.IsNullOrWhiteSpace(mk.Note))
                s.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildNoteRichView(mk.Note, p, tc, clamped: false, baseFontSize: 12));
            card.Child = s;
            card.PointerPressed += (_, e) =>
            {
                if (!e.Handled && e.GetCurrentPoint(card).Properties.IsLeftButtonPressed)
                    JumpToPage(pg);
            };
            PdfNotesStack.Children.Add(card);
        }
        UiTypography.ApplyTree(PdfNotesStack);
    }

    private void ShowPdfAlert(string msg, string? actionLabel = null, Action? action = null, int seconds = 4)
    {
        PdfAlertText.Text = L10n.T(msg);
        _pdfAlertAction = action;
        if (!string.IsNullOrWhiteSpace(actionLabel) && action is not null)
        {
            PdfAlertActionBtn.Content = L10n.T(actionLabel);
            PdfAlertActionBtn.Visibility = Visibility.Visible;
        }
        else
        {
            PdfAlertActionBtn.Visibility = Visibility.Collapsed;
        }
        UiTypography.ApplyTree(PdfAlertBanner);
        PdfAlertBanner.Visibility = Visibility.Visible;
        _pdfAlertTimer?.Stop();
        _pdfAlertTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(seconds) };
        _pdfAlertTimer.Tick += (_, _) =>
        {
            _pdfAlertTimer.Stop();
            PdfAlertBanner.Visibility = Visibility.Collapsed;
            _pdfAlertAction = null;
        };
        _pdfAlertTimer.Start();
    }

    private void ShowUndoablePdfMarkAlert(string message, Action undoWork, int seconds = 6)
    {
        bool executed = false;
        Action? wrapped = null;
        wrapped = () =>
        {
            if (executed) return;
            executed = true;
            if (ReferenceEquals(_lastPdfMarkUndoAction, wrapped))
                _lastPdfMarkUndoAction = null;
            undoWork();
        };
        _lastPdfMarkUndoAction = wrapped;
        ShowPdfAlert(message, "撤销", wrapped, seconds: seconds);
    }

    private bool TryUndoLastPdfMarkAction()
    {
        if (_lastPdfMarkUndoAction is not { } undo) return false;
        _lastPdfMarkUndoAction = null;
        if (ReferenceEquals(_pdfAlertAction, undo))
        {
            PdfAlertBanner.Visibility = Visibility.Collapsed;
            _pdfAlertTimer?.Stop();
            _pdfAlertAction = null;
        }
        undo();
        return true;
    }

    private void PdfAlertAction_Click(object sender, RoutedEventArgs e)
    {
        PdfAlertBanner.Visibility = Visibility.Collapsed;
        _pdfAlertTimer?.Stop();
        var act = _pdfAlertAction;
        _pdfAlertAction = null;
        act?.Invoke();
    }

    // Event handlers
    private void UpdateWorkspaceFrame()
    {
        if (_leftOpen && !_isFullScreen)
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(10, 0, 0, 0);
            MainWorkspaceBorder.BorderThickness = new Thickness(1, 1, 0, 0);
        }
        else if (_leftOpen)
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(0);
            MainWorkspaceBorder.BorderThickness = new Thickness(1, 0, 0, 0);
        }
        else
        {
            MainWorkspaceBorder.CornerRadius = new CornerRadius(0);
            MainWorkspaceBorder.BorderThickness = new Thickness(0, _isFullScreen ? 0 : 1, 0, 0);
        }
    }

    private void ToggleLeftPane()
    {
        _leftOpen = !_leftOpen;
        LeftPaneHost.Visibility = _leftOpen ? Visibility.Visible : Visibility.Collapsed;
        LeftSplitter.Visibility = _leftOpen ? Visibility.Visible : Visibility.Collapsed;
        LeftCol.Width = _leftOpen ? new GridLength(_leftPaneWidth) : new GridLength(0);
        UpdateWorkspaceFrame();
        ApplyAppearance();
    }

    private void LeftPaneBtn_Click(object sender, RoutedEventArgs e) => ToggleLeftPane();

    private void RightPaneBtn_Click(object sender, RoutedEventArgs e)
    {
        _rightOpen = !_rightOpen;
        RightPaneHost.Visibility = _rightOpen ? Visibility.Visible : Visibility.Collapsed;
        RightSplitter.Visibility = _rightOpen ? Visibility.Visible : Visibility.Collapsed;
        RightCol.Width = _rightOpen ? new GridLength(300) : new GridLength(0);
        RightSplitCol.Width = _rightOpen ? new GridLength(6) : new GridLength(0);
        ApplyAppearance();
    }

    private void PrevPage_Click(object sender, RoutedEventArgs e) => TurnPage(forward: false);

    private void NextPage_Click(object sender, RoutedEventArgs e) => TurnPage(forward: true);

    private void EdgePrevZone_PointerEntered(object sender, PointerRoutedEventArgs e) => EdgePrevBtn.Opacity = 0.94;
    private void EdgePrevZone_PointerExited(object sender, PointerRoutedEventArgs e) => EdgePrevBtn.Opacity = 0;
    private void EdgeNextZone_PointerEntered(object sender, PointerRoutedEventArgs e) => EdgeNextBtn.Opacity = 0.94;
    private void EdgeNextZone_PointerExited(object sender, PointerRoutedEventArgs e) => EdgeNextBtn.Opacity = 0;
    private async Task ShowJumpToPageDialogAsync()
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr || _pageCount <= 1) return;
        bool dark = IsEffectiveDark;
        string? res = await YYChrome.ShowPromptAsync(
            xr,
            dark,
            "跳转到页码",
            placeholder: "页码",
            initialText: (_currentPage + 1).ToString(),
            confirmText: "跳转",
            cancelText: "取消",
            subtitle: $"请输入页码（1 – {_pageCount}）：",
            tint: _library.Prefs.Tint);
        if (_disposed) return;
        if (int.TryParse((res ?? "").Trim(), out int pg) && pg >= 1 && pg <= _pageCount)
            JumpToPage(pg - 1);
    }
    private static string FitLabel(PdfFit fit) => fit switch
    {
        PdfFit.Width => L10n.T("适应宽度"),
        PdfFit.Height => L10n.T("适应高度"),
        _ => L10n.T("适应整页"),
    };

    private void ChooseFit_Click(object sender, RoutedEventArgs e)
    {
        var menu = new MenuFlyout();
        var activeFit = EffectiveFit;
        foreach (var fit in Enum.GetValues<PdfFit>())
        {
            var item = new ToggleMenuFlyoutItem { Text = FitLabel(fit), IsChecked = activeFit == fit && _zoom == 1 };
            item.Click += (_, _) =>
            {
                _preferredFit = fit;
                _zoom = 1;
                _library.Prefs.PdfBookFits[_bookId] = fit.ToString();
                _library.SavePrefs();
                _ = RenderVisiblePagesAsync();
            };
            menu.Items.Add(item);
        }
        menu.ShowAt(FitBtn);
    }

    private void ZoomOut_Click(object sender, RoutedEventArgs e) { _zoom = Math.Clamp(_zoom - 0.15, 0.5, 2.5); _ = RenderVisiblePagesAsync(); }
    private void ZoomIn_Click(object sender, RoutedEventArgs e) { _zoom = Math.Clamp(_zoom + 0.15, 0.5, 2.5); _ = RenderVisiblePagesAsync(); }

    private void ChooseLayout_Click(object sender, RoutedEventArgs e)
    {
        var menu = new MenuFlyout();
        foreach (string mode in new[] { "scroll", "single", "double" })
        {
            string captured = mode;
            var item = new ToggleMenuFlyoutItem { Text = LayoutLabel(captured), IsChecked = _layoutMode == captured };
            item.Click += (_, _) =>
            {
                if (_layoutMode == captured) return;
                _layoutMode = captured;
                _library.Prefs.PdfBookLayouts[_bookId] = _layoutMode;
                _library.SavePrefs();
                _ = RenderVisiblePagesAsync();
            };
            menu.Items.Add(item);
        }
        menu.ShowAt(LayoutModeBtn);
    }

    private async void ToggleCrop_Click(object sender, RoutedEventArgs e)
    {
        _cropMargins = !_cropMargins;
        if (_cropMargins) _library.Prefs.PdfCropBooks.Add(_bookId);
        else _library.Prefs.PdfCropBooks.Remove(_bookId);
        _library.SavePrefs();
        ApplyAppearance();
        if (_cropMargins && _cropPlan is null && _pdfDoc is not null)
        {
            _cropPlan = await PdfCropHelper.AnalyzeAsync(_pdfDoc, _currentPage);
            if (_disposed) return;
        }
        await RenderVisiblePagesAsync();
    }

    private void ToggleNight_Click(object sender, RoutedEventArgs e)
    {
        _nightMode = !_nightMode;
        if (_nightMode) _library.Prefs.PdfNightBooks.Add(_bookId);
        else _library.Prefs.PdfNightBooks.Remove(_bookId);
        _library.SavePrefs();
        ApplyAppearance();
        _ = RenderVisiblePagesAsync();
    }

    private void ToggleListen_Click(object sender, RoutedEventArgs e) => ToggleListen();
    private void TtsPrev_Click(object sender, RoutedEventArgs e) { if (!_disposed) _audio.Previous(); }
    private void TtsNext_Click(object sender, RoutedEventArgs e) { if (!_disposed) _audio.Next(); }

    private void TtsRate_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        double[] rates = [0.8, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0];
        int idx = Array.FindIndex(rates, r => Math.Abs(r - _audio.Rate) < 0.05);
        ApplyTtsRate(rates[(idx + 1) % rates.Length]);
    }

    private void ApplyTtsRate(double rate)
    {
        if (_disposed) return;
        double next = Math.Clamp(rate, 0.5, 3.0);
        _audio.SetRate(next);
        _library.Prefs.SpeechRate = next;
        _library.SavePrefs();
        UpdateTtsIcons();
        StateChanged?.Invoke();
    }

    private void OpenMiniPlayer_Click(object sender, RoutedEventArgs e)
    {
        if (!_disposed) App.CurrentApp.ShowMiniPlayer(this);
    }

    private void TtsStop_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        int prevPg = _listeningPage;
        _listeningPage = -1;
        _audio.Pause();
        DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Pdf);
        TtsBarHost.Visibility = Visibility.Collapsed;
        if (prevPg >= 0) RefreshPageOverlay(prevPg);
        ApplyAppearance();
    }

    private async void AddPageNote_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr) return;
        int targetPage = Math.Max(0, _currentPage);
        bool dark = IsEffectiveDark;
        var noteBox = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, PlaceholderText = L10n.T("写下本页笔记…"), MinHeight = 84 };
        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Title = L10n.T($"添加第 {targetPage + 1} 页笔记"),
            PrimaryButtonText = L10n.T("保存"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = noteBox,
        };
        ThemeHelper.ApplyControlThemeResources(dlg.Resources, dark, _library.Prefs.Tint);
        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary || _disposed) return;
        string txt = YYChrome.GetNormalizedText(noteBox).Trim();
        if (string.IsNullOrEmpty(txt)) return;
        uint page = (uint)targetPage;
        _library.AddMark(_bookId, 0, new TextPoint(page, 0), new TextPoint(page, 1), $"第 {page + 1} 页笔记", MarkStyle.Yellow, txt);
        RenderRightNotesPane();
    }

    private void PdfScroller_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (_disposed || !IsPagedMode) return;
        var pt = e.GetCurrentPoint(CanvasHost);
        bool isTouch = e.Pointer.PointerDeviceType == PointerDeviceType.Touch;
        if (!isTouch && !pt.Properties.IsLeftButtonPressed) return;
        _suppressedBackdropTurnOnDown = PdfSelectionCard.Visibility == Visibility.Visible || PdfInfoPopupCard.Visibility == Visibility.Visible;
        _backdropPointerDownInHost = pt.Position;
        _backdropPointerId = e.Pointer.PointerId;
        _backdropPointerIsTouch = isTouch;
    }

    private void PdfScroller_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (_disposed || !IsPagedMode || _backdropPointerDownInHost is not { } down || e.Pointer.PointerId != _backdropPointerId)
            return;
        _backdropPointerDownInHost = null;

        if (_selDragging || _suppressedBackdropTurnOnDown || Environment.TickCount64 - _overlayHandledPagedClickTick < 80)
            return;

        var up = e.GetCurrentPoint(CanvasHost).Position;
        double dx = up.X - down.X;
        double dy = up.Y - down.Y;
        double dist = Math.Sqrt(dx * dx + dy * dy);

        // Touch horizontal swipe turns pages when page is not horizontally overflowing.
        if (_backdropPointerIsTouch && PdfScroller.ScrollableWidth <= 2 && Math.Abs(dx) >= 48 && Math.Abs(dx) > Math.Abs(dy) * 1.4)
        {
            TurnPage(forward: dx < 0);
            return;
        }

        // Clean single click in outer 18% left/right zones turns pages.
        if (dist < 5 && PdfSelectionCard.Visibility != Visibility.Visible && e.KeyModifiers == VirtualKeyModifiers.None)
        {
            var action = PdfPaging.DesktopTapAction(up.X, CanvasHost.ActualWidth, swapHorizontal: _library.Prefs.TapTurnSwap);
            if (action == PdfTapAction.Prev) TurnPage(forward: false);
            else if (action == PdfTapAction.Next) TurnPage(forward: true);
        }
    }

    private void PdfScroller_PointerWheelChanged(object sender, PointerRoutedEventArgs e)
    {
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        var props = e.GetCurrentPoint(PdfScroller).Properties;
        int delta = props.MouseWheelDelta;
        if (ctrl)
        {
            _zoom = Math.Clamp(_zoom + (delta > 0 ? 0.1 : -0.1), 0.5, 2.5);
            _ = RenderVisiblePagesAsync();
            e.Handled = true;
            return;
        }
        if (!IsPagedMode || delta == 0) return;

        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        bool isHoriz = props.IsHorizontalMouseWheel || shift;
        long now = Environment.TickCount64;
        if (isHoriz)
        {
            bool forward = props.IsHorizontalMouseWheel ? delta > 0 : delta < 0;
            bool canTurn = PdfScroller.ScrollableWidth <= 2
                || (forward && PdfScroller.HorizontalOffset >= PdfScroller.ScrollableWidth - 2)
                || (!forward && PdfScroller.HorizontalOffset <= 2);
            if (canTurn)
            {
                if (now - _lastWheelTurnTick >= 220)
                {
                    _lastWheelTurnTick = now;
                    TurnPage(forward);
                }
                e.Handled = true;
            }
            return;
        }

        if (PdfScroller.ScrollableHeight <= 2)
        {
            if (now - _lastWheelTurnTick >= 220)
            {
                _lastWheelTurnTick = now;
                TurnPage(forward: delta < 0);
            }
            e.Handled = true;
        }
    }

    private void PdfScroller_ViewChanged(object sender, ScrollViewerViewChangedEventArgs e)
    {
        if (_disposed || _pdfDoc is null) return;
        if (PdfSelectionCard.Visibility == Visibility.Visible || PdfInfoPopupCard.Visibility == Visibility.Visible)
        {
            PdfSelectionCard.Visibility = Visibility.Collapsed;
            PdfInfoPopupCard.Visibility = Visibility.Collapsed;
        }
        if (_layoutMode != "scroll" || _scrollPageContainers.Count == 0)
            return;

        if (_suppressScrollTracking && Environment.TickCount64 < _suppressScrollUntilTick)
        {
            if (!e.IsIntermediate)
                _suppressScrollTracking = false;
        }
        else
        {
            _suppressScrollTracking = false;
            int visPage = FindVisiblePageIndex();
            if (visPage != _currentPage)
            {
                _currentPage = visPage;
                UpdateHeaderLabels();
                StateChanged?.Invoke();
                if (!e.IsIntermediate)
                {
                    _progressSaveTimer.Stop();
                    SaveProgress();
                }
                else
                {
                    _progressSaveTimer.Stop();
                    _progressSaveTimer.Start();
                }
            }
        }

        if (!e.IsIntermediate)
        {
            _scrollRenderTimer.Stop();
            _ = EnsureScrollViewportRenderedAsync(_renderSeq);
        }
        else if (!_scrollRenderTimer.IsEnabled)
        {
            _scrollRenderTimer.Start();
        }
    }

    private void Detach_Click(object sender, RoutedEventArgs e) => App.CurrentApp.TearOutTabToNewWindow(_ownerWindow, this);

    // ITabContent methods
    public void OnTabActivated()
    {
        var key = (IsEffectiveDark, _library.Prefs.Tint, L10n.Revision, UiTypography.Revision);
        if (_appliedAppearanceKey != key) ApplyAppearance();
    }
    public void OnTabDeactivated() { }
    public void OnAppearanceChanged() => ApplyAppearance();
    public void OnReaderSettingsChanged() { }
    public void OnVoiceChanged() { if (!_disposed) _audio.SetVoice(_library.Prefs.GetVoiceForLanguage(_detail.Summary.Language)); }
    public void OnForeignPrefsChanged() { }
    public void OnSnapshotRestored() => ApplyAppearance();
    public void SetOwnerWindow(MainWindow owner) => _ownerWindow = owner;
    public Func<MainWindow, ITabContent>? PrepareWindowTransfer()
    {
        if (_disposed) return null;
        var state = new PdfTabTransferState
        {
            BookId = _bookId,
            Page = (uint)Math.Max(0, _currentPage),
            AutoListen = IsAudioPlaying,
            Zoom = _zoom,
            LeftOpen = _leftOpen,
            LeftTab = _leftTab,
            LeftPaneWidth = _leftPaneWidth,
            RightOpen = _rightOpen,
            SearchQuery = _searchQuery,
            OutlineFilterQuery = _outlineFilterQuery,
        };
        return targetWin => new PdfTabView(targetWin, _library, state.BookId, state.AutoListen, state.Page, state);
    }
    public void SetFullScreenChrome(bool isFullScreen)
    {
        _isFullScreen = isFullScreen;
        TopBarRow.Height = isFullScreen ? new GridLength(0) : new GridLength(44);
        TopBar.Visibility = isFullScreen ? Visibility.Collapsed : Visibility.Visible;
        UpdateWorkspaceFrame();
    }

    public bool HandleWindowKeyDown(VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        if (ctrl && !alt && !shift && key == VirtualKey.Z) return TryUndoLastPdfMarkAction();
        if (ctrl && key == VirtualKey.F) { _leftTab = "search"; if (!_leftOpen) LeftPaneBtn_Click(this, new RoutedEventArgs()); else RenderLeftPane(); return true; }
        if (ctrl && key == VirtualKey.G) { _ = ShowJumpToPageDialogAsync(); return true; }
        if (ctrl && (key == (VirtualKey)187 || key == VirtualKey.Add)) { ZoomIn_Click(this, new RoutedEventArgs()); return true; }
        if (ctrl && (key == (VirtualKey)189 || key == VirtualKey.Subtract)) { ZoomOut_Click(this, new RoutedEventArgs()); return true; }
        if (ctrl && (key == VirtualKey.Number0 || key == VirtualKey.NumberPad0)) { _zoom = 1.0; _ = RenderVisiblePagesAsync(); return true; }
        if (!ctrl && !alt)
        {
            if (PdfSelectionCard.Visibility == Visibility.Visible)
            {
                if (!shift && (key == VirtualKey.Delete || key == VirtualKey.Back) && _editingMark is { } delMark)
                {
                    DeletePdfMarkWithUndo(delMark);
                    return true;
                }
                if (key == VirtualKey.Number1 || key == VirtualKey.NumberPad1) { ApplyPdfMarkStyle(MarkStyle.Yellow); return true; }
                if (key == VirtualKey.Number2 || key == VirtualKey.NumberPad2) { ApplyPdfMarkStyle(MarkStyle.Blue); return true; }
                if (key == VirtualKey.Number3 || key == VirtualKey.NumberPad3) { ApplyPdfMarkStyle(MarkStyle.Pink); return true; }
                if (key == VirtualKey.Number4 || key == VirtualKey.NumberPad4) { ApplyPdfMarkStyle(MarkStyle.Wave); return true; }
            }
            if (key == VirtualKey.Escape && (PdfSelectionCard.Visibility == Visibility.Visible || PdfInfoPopupCard.Visibility == Visibility.Visible))
            {
                HidePdfSelectionCard();
                PdfInfoPopupCard.Visibility = Visibility.Collapsed;
                return true;
            }
            if (key == VirtualKey.Right || key == VirtualKey.PageDown || (key == VirtualKey.Down && IsPagedMode && PdfScroller.ScrollableHeight <= 2)) { NextPage_Click(this, new RoutedEventArgs()); return true; }
            if (key == VirtualKey.Left || key == VirtualKey.PageUp || (key == VirtualKey.Up && IsPagedMode && PdfScroller.ScrollableHeight <= 2)) { PrevPage_Click(this, new RoutedEventArgs()); return true; }
            if (key == VirtualKey.Space) { ToggleListen(); return true; }
        }
        return false;
    }

    public bool HandleMouseBackForward(bool isBack) => false;
    public SavedTabEntry? SerializeTabState() => new(_bookId, "pdf");
    public Task<bool> PrepareCloseAsync() => Task.FromResult(true);
    public async Task<bool> SaveCompositeScreenshotAsync(string path)
    {
        try { await Yuyue.Reader.QuoteShareDialog.SaveElementPngAsync(RootGrid, path); return File.Exists(path); }
        catch { return false; }
    }

    // IMiniPlayerSource actions
    void IMiniPlayerSource.TogglePlayPause() { if (!_disposed) ToggleListen(); }
    void IMiniPlayerSource.SkipPrevious() { if (!_disposed) _audio.Previous(); }
    void IMiniPlayerSource.SkipNext() { if (!_disposed) _audio.Next(); }
    void IMiniPlayerSource.CycleRate() { if (!_disposed) TtsRate_Click(this, new RoutedEventArgs()); }
    void IMiniPlayerSource.SetRate(double rate) => ApplyTtsRate(rate);
    void IMiniPlayerSource.JumpToSource()
    {
        if (_disposed) return;
        App.CurrentApp.RestoreAndSelectTab(_ownerWindow, this);
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        PdfScroller.SizeChanged -= ViewportChanged;
        PdfScroller.RemoveHandler(UIElement.PointerPressedEvent, _scrollerPointerPressedHandler);
        PdfScroller.RemoveHandler(UIElement.PointerReleasedEvent, _scrollerPointerReleasedHandler);
        _resizeTimer.Stop();
        _renderSeq++;
        _scrollRenderGen++;
        try { _scrollRenderTimer.Stop(); } catch { }
        try { _progressSaveTimer.Stop(); } catch { }
        try { _pdfAlertTimer?.Stop(); } catch { }
        try { _speechOverlayTimer.Stop(); } catch { }
        try { _outlineFilterTimer?.Stop(); } catch { }
        SaveProgress();
        if (!App.CurrentApp.IsExitingApp)
        {
            _library.Sync.PushIfDirty();
            _library.Kosync.PushBookAsync(_bookId);
        }
        _audio.SentenceStarted -= OnAudioSentenceStarted;
        _audio.SentenceProgressSynced -= OnAudioSentenceProgressSynced;
        _audio.PlayStateChanged -= OnAudioPlayStateChanged;
        _audio.SectionFinished -= OnAudioSectionFinished;
        try { DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Pdf); } catch { }
        try { App.CurrentApp.ClearActiveMiniPlayerSource(this); } catch { }
        try { App.CurrentApp.ReleaseAudioClaim(this); } catch { }
        try { _audio.Pause(); _library.SystemIntegration.ClearAudioSource(this); _audio.Dispose(); } catch { }
        if (!string.IsNullOrEmpty(_pdfPath))
        {
            try { PdfInfoReader.CloseCachedDocument(_pdfPath); } catch { }
        }
    }
}
