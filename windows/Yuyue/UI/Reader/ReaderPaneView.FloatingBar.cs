using System.Numerics;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    private const int FloatingEnterDelayMs = 120;
    private const int FloatingLeaveGraceMs = 480;
    private const int FloatingPeekDefaultMs = 2200;

    /// <summary>
    /// Base bottom inset for page geometry: floating mode mirrors macOS (ReaderPager.swift)
    /// by reserving clearance above the 48px+16px floating capsule so bottom-line footnotes
    /// never physically collide with the bar in hovered, peeking, or pinned states.
    /// </summary>
    public static double ResolveBaseBottomInset(bool isFloatingBottomBar, bool isFloatingBarPinned) =>
        isFloatingBottomBar ? 80.0 : 28.0;

    /// <summary>
    /// Hard minimum bottom inset after applying user vertical-margin offsets (which can
    /// subtract up to 22px in Core's resolve_reader_geometry), guaranteeing the 64px
    /// floating capsule still clears bottom-line text and footnotes.
    /// </summary>
    public static double ResolveMinBottomInset(bool isFloatingBottomBar, bool isFloatingBarPinned) =>
        isFloatingBottomBar ? 72.0 : 12.0;

    private bool _ttsSessionActive;
    private bool _floatingBarVisible;
    private bool _floatingWebEdgeHot;
    private bool _floatingEdgeStripHot;
    private bool _floatingCapsuleHot;
    private bool _listenOnlyShowLyrics;
    private bool _floatingIdleBadgeHot;
    private bool _floatingListenCoverHot;
    private int _floatingOpenFlyoutCount;
    private bool _floatingElevationApplied;
    private bool _floatingLastModeWasFloating;
    private bool _floatingModeInitialized;
    private double _floatingProgressRatio;

    private DispatcherTimer? _floatingEnterTimer;
    private DispatcherTimer? _floatingLeaveTimer;
    private DispatcherTimer? _floatingPeekTimer;
    private DispatcherTimer? _floatingHideCollapseTimer;

    private float FloatingCapsuleElevationZ => _floatingElevationApplied ? 24f : 0f;

    private bool IsFloatingBottomBar =>
        !string.Equals(_library.Prefs.ReaderBottomBarMode, "docked", StringComparison.OrdinalIgnoreCase);

    private bool IsFloatingBarPinned => _library.Prefs.ReaderFloatingBarPinned;

    private bool IsAnyFloatingHoverActive =>
        _floatingWebEdgeHot || _floatingEdgeStripHot || _floatingCapsuleHot || _floatingIdleBadgeHot || _floatingListenCoverHot;

    private bool ShouldHoldFloatingBarOpen =>
        IsFloatingBarPinned || _floatingOpenFlyoutCount > 0 || (_floatingPeekTimer?.IsEnabled == true);

    private void InitFloatingBar()
    {
        L10n.Skip(FloatTitleText);
        L10n.Skip(FloatSubText);
        L10n.Skip(FloatingIdleText);
        L10n.Skip(ListenOnlyLyricsTitle);
        L10n.Skip(ListenOnlyPrevText);
        L10n.Skip(ListenOnlySentenceText);
        L10n.Skip(ListenOnlyNextText);

        var listenSerif = new FontFamily($"{YYFontFamily.Serif.WindowsFamily()}, {YYFontFamily.LatinSerif.WindowsFamily()}");
        ListenOnlyTitle.FontFamily = listenSerif;
        ListenOnlyPrevText.FontFamily = listenSerif;
        ListenOnlySentenceText.FontFamily = listenSerif;
        ListenOnlyNextText.FontFamily = listenSerif;

        _floatingEnterTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(FloatingEnterDelayMs) };
        _floatingEnterTimer.Tick += (_, _) =>
        {
            _floatingEnterTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            if (IsAnyFloatingHoverActive || ShouldHoldFloatingBarOpen)
                SetFloatingBarVisible(true);
        };

        _floatingLeaveTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(FloatingLeaveGraceMs) };
        _floatingLeaveTimer.Tick += (_, _) =>
        {
            _floatingLeaveTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            if (!IsAnyFloatingHoverActive && !ShouldHoldFloatingBarOpen)
                SetFloatingBarVisible(false);
        };

        _floatingPeekTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(FloatingPeekDefaultMs) };
        _floatingPeekTimer.Tick += (_, _) =>
        {
            _floatingPeekTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            OnFloatingPointerSignalChanged();
        };

        _floatingHideCollapseTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(YYDuration.ExitMs + 30) };
        _floatingHideCollapseTimer.Tick += (_, _) =>
        {
            _floatingHideCollapseTimer?.Stop();
            if (_disposed || _floatingBarVisible) return;
            FloatingCapsuleBorder.Visibility = Visibility.Collapsed;
        };
    }

    private void DisposeFloatingBar()
    {
        _floatingEnterTimer?.Stop();
        _floatingLeaveTimer?.Stop();
        _floatingPeekTimer?.Stop();
        _floatingHideCollapseTimer?.Stop();
    }

    private void SyncBottomChromeMode()
    {
        bool floating = IsFloatingBottomBar;
        bool modeChanged = !_floatingModeInitialized || _floatingLastModeWasFloating != floating;
        _floatingModeInitialized = true;
        _floatingLastModeWasFloating = floating;

        if (floating)
        {
            StatusBarRow.Height = new GridLength(0);
            StatusBarHost.Visibility = Visibility.Collapsed;
            TtsBarHost.Visibility = Visibility.Collapsed;
            FloatingEdgeStrip.Visibility = Visibility.Visible;
            FloatingIdleBadge.Visibility = _library.Prefs.HideReaderFooter ? Visibility.Collapsed : Visibility.Visible;

            UpdateFloatingBarResponsiveLayout();
            UpdateFloatingBarContent();

            if (IsFloatingBarPinned)
            {
                _floatingEnterTimer?.Stop();
                _floatingLeaveTimer?.Stop();
                SetFloatingBarVisible(true, immediate: modeChanged);
            }
            else if (modeChanged)
            {
                SetFloatingBarVisible(false, immediate: true);
            }
            else
            {
                OnFloatingPointerSignalChanged();
            }
        }
        else
        {
            _floatingEnterTimer?.Stop();
            _floatingLeaveTimer?.Stop();
            _floatingPeekTimer?.Stop();
            _floatingHideCollapseTimer?.Stop();
            _floatingBarVisible = false;
            _floatingWebEdgeHot = false;
            _floatingEdgeStripHot = false;
            _floatingCapsuleHot = false;
            _floatingIdleBadgeHot = false;
            _floatingListenCoverHot = false;

            FloatingEdgeStrip.Visibility = Visibility.Collapsed;
            FloatingCapsuleBorder.TranslationTransition = null;
            FloatingCapsuleBorder.OpacityTransition = null;
            FloatingCapsuleBorder.Visibility = Visibility.Collapsed;
            FloatingCapsuleBorder.Opacity = 0;
            FloatingCapsuleBorder.IsHitTestVisible = false;
            FloatingCapsuleBorder.Translation = new Vector3(0f, 10f, FloatingCapsuleElevationZ);
            FloatingIdleBadge.OpacityTransition = null;
            FloatingIdleBadge.Visibility = Visibility.Collapsed;

            bool hideDockedFooter = _library.Prefs.HideReaderFooter;
            StatusBarRow.Height = hideDockedFooter ? new GridLength(0) : new GridLength(28);
            StatusBarHost.Visibility = hideDockedFooter ? Visibility.Collapsed : Visibility.Visible;
            TtsBarHost.Visibility = _ttsSessionActive ? Visibility.Visible : Visibility.Collapsed;
        }

        UpdateBottomHairlineVisual();
        UpdateBottomOverlayLift();
    }

    private void DismissFloatingPeekOnPageInteraction()
    {
        if (_disposed || !IsFloatingBottomBar || IsFloatingBarPinned) return;
        if (_floatingPeekTimer?.IsEnabled != true) return;
        _floatingPeekTimer.Stop();
        if (!_floatingCapsuleHot && _floatingOpenFlyoutCount == 0 && !_floatingWebEdgeHot && !_floatingEdgeStripHot && !_floatingIdleBadgeHot)
            SetFloatingBarVisible(false);
    }

    private void UpdateBottomOverlayLift()
    {
        bool lift = IsFloatingBottomBar && (_floatingBarVisible || IsFloatingBarPinned);
        BottomOverlayStack.Margin = lift ? new Thickness(0, 0, 0, 76) : new Thickness(0, 0, 0, 14);
    }

    private void SetBottomBarMode(string mode)
    {
        string normalized = string.Equals(mode, "docked", StringComparison.OrdinalIgnoreCase) ? "docked" : "floating";
        bool changed = !string.Equals(_library.Prefs.ReaderBottomBarMode, normalized, StringComparison.OrdinalIgnoreCase);
        _library.Prefs.ReaderBottomBarMode = normalized;
        _library.SavePrefs();
        if (changed)
            App.CurrentApp.BroadcastReaderSettingsChanged();
        else
            SyncBottomChromeMode();

        if (normalized == "floating")
            PeekFloatingBar(2600);
    }

    private void SetFloatingBarPinned(bool pinned)
    {
        _library.Prefs.ReaderFloatingBarPinned = pinned;
        _library.SavePrefs();
        App.CurrentApp.BroadcastReaderSettingsChanged();
    }

    private void PeekFloatingBar(int durationMs = FloatingPeekDefaultMs)
    {
        if (_disposed || !IsFloatingBottomBar) return;
        _floatingEnterTimer?.Stop();
        _floatingLeaveTimer?.Stop();
        SetFloatingBarVisible(true);
        if (!IsFloatingBarPinned && _floatingPeekTimer is not null)
        {
            _floatingPeekTimer.Stop();
            _floatingPeekTimer.Interval = System.TimeSpan.FromMilliseconds(Math.Max(600, durationMs));
            _floatingPeekTimer.Start();
        }
    }

    private void OnWebViewEdgeHover(bool nearBottom)
    {
        if (_disposed) return;
        if (_floatingWebEdgeHot == nearBottom) return;
        _floatingWebEdgeHot = nearBottom;
        OnFloatingPointerSignalChanged();
    }

    private void OnFloatingPointerSignalChanged()
    {
        if (_disposed || !IsFloatingBottomBar) return;

        if (ShouldHoldFloatingBarOpen || _floatingCapsuleHot || _floatingIdleBadgeHot)
        {
            _floatingEnterTimer?.Stop();
            _floatingLeaveTimer?.Stop();
            SetFloatingBarVisible(true);
            return;
        }

        if (IsAnyFloatingHoverActive)
        {
            _floatingLeaveTimer?.Stop();
            if (_floatingBarVisible) return;
            if (_floatingEnterTimer is not null && !_floatingEnterTimer.IsEnabled)
                _floatingEnterTimer.Start();
            return;
        }

        _floatingEnterTimer?.Stop();
        if (_floatingBarVisible && _floatingLeaveTimer is not null)
        {
            _floatingLeaveTimer.Stop();
            _floatingLeaveTimer.Start();
        }
    }

    private void SetFloatingBarVisible(bool show, bool immediate = false)
    {
        if (_disposed || !IsFloatingBottomBar) return;
        if (_floatingBarVisible == show && !immediate) return;
        _floatingBarVisible = show;

        bool hideFooter = _library.Prefs.HideReaderFooter;
        _floatingHideCollapseTimer?.Stop();
        FloatingCapsuleBorder.IsHitTestVisible = show;
        FloatingIdleBadge.Visibility = hideFooter ? Visibility.Collapsed : Visibility.Visible;
        FloatingIdleBadge.IsHitTestVisible = !show && !hideFooter;
        UpdateBottomHairlineVisual();
        UpdateBottomOverlayLift();

        bool reduceMotion = immediate || IsPageTurnReducedMotion || YYMotion.IsReducedMotion(_library.Prefs.GlobalEinkMode);

        // Use native UIElement implicit Composition transitions (TranslationTransition / OpacityTransition)
        // instead of ElementCompositionPreview.SetIsTranslationEnabled so ThemeShadow's Z=24 elevation
        // never conflicts with XAML hit-testing or leaves a visible non-hittable ghost capsule.
        double targetCapsuleOpacity = show ? 1.0 : 0.0;
        float targetCapsuleY = show ? 0.0f : 10.0f;
        float elevationZ = FloatingCapsuleElevationZ;
        double targetBadgeOpacity = (show || hideFooter) ? 0.0 : 0.72;

        if (reduceMotion)
        {
            FloatingCapsuleBorder.TranslationTransition = null;
            FloatingCapsuleBorder.OpacityTransition = null;
            FloatingCapsuleBorder.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            FloatingCapsuleBorder.Translation = new Vector3(0f, targetCapsuleY, elevationZ);
            FloatingCapsuleBorder.Opacity = targetCapsuleOpacity;

            FloatingIdleBadge.OpacityTransition = null;
            FloatingIdleBadge.Opacity = targetBadgeOpacity;
            return;
        }

        int capsuleDurationMs = show ? YYDuration.StandardMs : YYDuration.ExitMs;
        int badgeDurationMs = show ? YYDuration.ExitMs : YYDuration.PopoverMs;

        if (show)
        {
            if (FloatingCapsuleBorder.Visibility != Visibility.Visible)
            {
                FloatingCapsuleBorder.TranslationTransition = null;
                FloatingCapsuleBorder.OpacityTransition = null;
                FloatingCapsuleBorder.Translation = new Vector3(0f, 10f, elevationZ);
                FloatingCapsuleBorder.Opacity = 0.0;
                FloatingCapsuleBorder.Visibility = Visibility.Visible;
            }
        }

        FloatingCapsuleBorder.TranslationTransition = new Vector3Transition
        {
            Duration = System.TimeSpan.FromMilliseconds(capsuleDurationMs),
        };
        FloatingCapsuleBorder.OpacityTransition = new ScalarTransition
        {
            Duration = System.TimeSpan.FromMilliseconds(capsuleDurationMs),
        };
        FloatingCapsuleBorder.Translation = new Vector3(0f, targetCapsuleY, elevationZ);
        FloatingCapsuleBorder.Opacity = targetCapsuleOpacity;

        if (!show)
            _floatingHideCollapseTimer?.Start();

        FloatingIdleBadge.OpacityTransition = new ScalarTransition
        {
            Duration = System.TimeSpan.FromMilliseconds(badgeDurationMs),
        };
        FloatingIdleBadge.Opacity = targetBadgeOpacity;
    }

    private void ApplyFloatingBarTheme(Color bg, Color sidePaneBg, Color ink1, Color ink2, Color line, bool pDark, bool eink)
    {
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        var fg1 = ThemeHelper.Brush(ink1);
        var fg2 = ThemeHelper.Brush(ink2);
        var accent = ThemeHelper.Brush(tc.Accent);

        if (eink)
        {
            FloatingCapsuleBorder.Background = ThemeHelper.Brush(bg);
            FloatingCapsuleBorder.BorderBrush = ThemeHelper.Brush(line);
            FloatingCapsuleTopHighlight.Visibility = Visibility.Collapsed;
            FloatingCapsuleBorder.Shadow = null;
            _floatingElevationApplied = false;
            FloatingCapsuleBorder.Translation = new Vector3(0f, _floatingBarVisible ? 0f : 10f, 0f);
        }
        else
        {
            Color surface = pDark
                ? Color.FromArgb(244, (byte)Math.Min(255, sidePaneBg.R + 7), (byte)Math.Min(255, sidePaneBg.G + 7), (byte)Math.Min(255, sidePaneBg.B + 7))
                : Color.FromArgb(248, (byte)Math.Min(255, bg.R + 4), (byte)Math.Min(255, bg.G + 4), (byte)Math.Min(255, bg.B + 4));
            Color borderCol = pDark
                ? Color.FromArgb(36, 255, 255, 255)
                : Color.FromArgb(34, ink1.R, ink1.G, ink1.B);
            Color topSpec = pDark
                ? Color.FromArgb(22, 255, 255, 255)
                : Color.FromArgb(145, 255, 255, 255);

            FloatingCapsuleBorder.Background = ThemeHelper.Brush(surface);
            FloatingCapsuleBorder.BorderBrush = ThemeHelper.Brush(borderCol);
            FloatingCapsuleTopHighlight.Background = ThemeHelper.Brush(topSpec);
            FloatingCapsuleTopHighlight.Visibility = Visibility.Visible;

            if (!_floatingElevationApplied)
            {
                try
                {
                    var shadow = new ThemeShadow();
                    shadow.Receivers.Add(WebViewSlotHost);
                    shadow.Receivers.Add(ListenOnlyCover);
                    FloatingCapsuleBorder.Shadow = shadow;
                    _floatingElevationApplied = true;
                    FloatingCapsuleBorder.Translation = new Vector3(0f, _floatingBarVisible ? 0f : 10f, 24f);
                }
                catch { }
            }
        }

        FloatTitleText.Foreground = fg1;
        FloatSubText.Foreground = fg2;
        FloatLiveDot.Fill = accent;
        var sepBrush = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)28 : (byte)26, ink1.R, ink1.G, ink1.B));
        FloatSep1.Background = sepBrush;
        FloatSep2.Background = sepBrush;

        FloatPrevBtn.Content = YYIcons.Make("chevron-left", 15, fg1);
        FloatNextBtn.Content = YYIcons.Make("chevron-right", 15, fg1);
        FloatMoreBtn.Content = YYIcons.Make("more", 15, fg2);

        FloatProgressTrack.Background = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)24 : (byte)18, ink1.R, ink1.G, ink1.B));
        FloatProgressFill.Background = accent;
        ReaderBottomHairlineTrack.Background = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)20 : (byte)16, ink1.R, ink1.G, ink1.B));
        ReaderBottomHairlineFill.Background = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)110 : (byte)90, ink1.R, ink1.G, ink1.B));

        FloatingIdleBadge.Background = ThemeHelper.Brush(
            eink ? bg : Color.FromArgb(218, bg.R, bg.G, bg.B));
        FloatingIdleBadge.BorderBrush = ThemeHelper.Brush(
            eink ? line : Color.FromArgb(pDark ? (byte)28 : (byte)24, ink1.R, ink1.G, ink1.B));
        FloatingIdleText.Foreground = fg2;
        FloatingIdleDot.Fill = accent;

        ListenOnlyTitle.Foreground = fg1;
        ListenOnlyLyricsTitle.Foreground = fg2;
        ListenOnlyPrevText.Foreground = fg2;
        ListenOnlySentenceText.Foreground = fg1;
        ListenOnlyNextText.Foreground = fg2;
        ListenOnlyHintText.Foreground = fg2;
        ListenOnlyLyricsHintText.Foreground = fg2;

        StatusSep4.Background = fg2;
        StatusFloatingSwitchBtn.Foreground = fg2;

        UpdateFloatingPlayPauseButton(pDark);
        UpdateFloatingPinButton(pDark, eink);
    }

    private (bool Pinned, bool Dark, bool Eink, string TintId, Color Ink1, Color Ink2)? _lastFloatPinKey;
    private (bool Playing, bool Dark, string TintId)? _lastFloatPlayKey;
    private (bool TtsActive, bool Playing, bool IsEn, bool IsHant)? _lastFloatTooltipKey;

    private void UpdateFloatingPinButton(bool? darkOverride = null, bool? einkOverride = null)
    {
        bool pDark = darkOverride ?? CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool eink = einkOverride ?? (_library.Prefs.GlobalEinkMode
            || (_settings is not null && PaperAppearance.Resolve(_library, _settings).Preset == Paper.Eink));
        Color ink1 = CurrentPaperChrome?.Ink1 ?? ThemeHelper.Palette(pDark).T1;
        Color ink2 = CurrentPaperChrome?.Ink2 ?? ThemeHelper.Palette(pDark).T2;
        bool pinned = IsFloatingBarPinned;
        var key = (pinned, pDark, eink, _library.Prefs.Tint.Id, ink1, ink2);
        if (_lastFloatPinKey == key) return;
        _lastFloatPinKey = key;

        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        Color iconColor = pinned ? (eink ? ink1 : tc.Accent) : ink2;
        var icon = YYIcons.Make("pin", 14.5, ThemeHelper.Brush(iconColor), filled: pinned);
        icon.RenderTransformOrigin = new Windows.Foundation.Point(0.5, 0.5);
        icon.RenderTransform = new RotateTransform { Angle = pinned ? 0 : 35 };
        FloatPinBtn.Content = icon;

        Color bgColor = pinned
            ? (eink
                ? Color.FromArgb(30, ink1.R, ink1.G, ink1.B)
                : Color.FromArgb(pDark ? (byte)46 : (byte)30, tc.Accent.R, tc.Accent.G, tc.Accent.B))
            : Colors.Transparent;
        FloatPinBtn.Background = ThemeHelper.Brush(bgColor);

        ToolTipService.SetToolTip(
            FloatPinBtn,
            L10n.T(pinned ? "取消锁定：移开鼠标自动隐藏" : "锁定胶囊：常驻显示"));
        AutomationProperties.SetName(
            FloatPinBtn,
            L10n.T(pinned ? "取消锁定胶囊" : "锁定胶囊：常驻显示"));
    }

    private void UpdateFloatingPlayPauseButton(bool? darkOverride = null)
    {
        bool pDark = darkOverride ?? CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool playing = _audio?.IsPlaying == true;
        var key = (playing, pDark, _library.Prefs.Tint.Id);
        if (_lastFloatPlayKey == key) return;
        _lastFloatPlayKey = key;

        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        FloatPlayPauseBtn.Background = ThemeHelper.Brush(tc.Accent);
        FloatPlayPauseBtn.BorderThickness = new Thickness(0);
        double lum = 0.2126 * tc.Accent.R + 0.7152 * tc.Accent.G + 0.0722 * tc.Accent.B;
        Color iconColor = lum > 175 ? Color.FromArgb(255, 11, 17, 23) : Colors.White;
        FloatPlayPauseBtn.Content = YYIcons.Make(playing ? "pause" : "play", 13.5, ThemeHelper.Brush(iconColor), filled: true);
    }

    private void UpdateFloatingBarResponsiveLayout()
    {
        double stageW = BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 900;
        // Keep the play controls and overflow reachable in a snapped reading window.
        bool narrow = stageW < 400;
        FloatSep1.Visibility = FloatSep2.Visibility = narrow ? Visibility.Collapsed : Visibility.Visible;
        FloatProgressBtn.MinWidth = narrow ? 66 : 120;
        FloatProgressBtn.Width = narrow ? Math.Clamp(stageW - 238, 66, 122)
            : stageW >= 580 ? 216 : stageW >= 480 ? 164 : 122;
        UpdateFloatingProgressBarWidth();
    }

    private void UpdateBottomHairlineVisual()
    {
        bool show = _library.Prefs.ShowProgressHairline
            && (!IsFloatingBottomBar || !_floatingBarVisible);
        ReaderBottomHairlineHost.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        if (show) UpdateBottomHairlineWidth();
    }

    private void UpdateBottomHairlineWidth()
    {
        double trackW = ReaderBottomHairlineHost.ActualWidth;
        if (trackW <= 0) return;
        double targetW = Math.Round(trackW * Math.Clamp(_floatingProgressRatio, 0.0, 1.0), 1);
        if (Math.Abs(ReaderBottomHairlineFill.Width - targetW) > 0.05)
            ReaderBottomHairlineFill.Width = targetW;
    }

    private void UpdateFloatingProgressBarWidth()
    {
        double trackW = FloatProgressBarHost.ActualWidth;
        if (trackW > 0)
        {
            double targetW = Math.Round(trackW * Math.Clamp(_floatingProgressRatio, 0.0, 1.0), 1);
            if (Math.Abs(FloatProgressFill.Width - targetW) > 0.05)
                FloatProgressFill.Width = targetW;
        }
        UpdateBottomHairlineWidth();
    }

    private void UpdateFloatingBarContent(double? bookFracOverride = null, string? chapTitleOverride = null)
    {
        if (_disposed || _detail is null || _settings is null) return;

        string chapTitle = chapTitleOverride ?? ResolveCurrentChapterTitle();
        string fallbackTitle = !string.IsNullOrWhiteSpace(chapTitle) ? chapTitle : _detail.Summary.Title;
        bool playing = _audio?.IsPlaying == true;
        string? spoken = _ttsSessionActive && _speakingSentence >= 0 && _speakingSentence < _currentSentences.Count
            ? _currentSentences[_speakingSentence]?.Trim()
            : null;

        string nextTitle = !string.IsNullOrWhiteSpace(spoken) ? spoken : fallbackTitle;
        if (FloatTitleText.Text != nextTitle)
            FloatTitleText.Text = nextTitle;

        string pageLabel;
        string compactPageLabel;
        double bookFrac = bookFracOverride ?? CalculateCurrentBookFraction();
        double bookPct = Math.Clamp(bookFrac * 100.0, 0.0, 100.0);
        var bookEst = EstimateWholeBookPages(bookFrac);
        int pageTotal = Math.Max(1, _layout?.PageCount ?? 1);
        int pageNum = Math.Clamp(_currentPage + 1, 1, pageTotal);
        int remPages = Math.Max(0, pageTotal - pageNum);
        int remMin = Math.Max(1, (int)Math.Ceiling(remPages * 1.2));

        if (_detail.Summary.Format == BookFormat.Podcast)
        {
            double secPct = EffectiveLayoutMode == LayoutMode.Scrolled
                ? Math.Clamp(_scrollProgress, 0.0, 1.0)
                : Math.Clamp((double)pageNum / pageTotal, 0.0, 1.0);
            pageLabel = L10n.Tr($"本集 {(int)Math.Round(secPct * 100)}%", $"Ep. {(int)Math.Round(secPct * 100)}%");
            compactPageLabel = pageLabel;
        }
        else
        {
            pageLabel = L10n.Tr($"第 {bookEst.CurrentPage} / {bookEst.TotalPages} 页", $"Page {bookEst.CurrentPage} / {bookEst.TotalPages}");
            compactPageLabel = L10n.Tr($"{bookEst.CurrentPage}/{bookEst.TotalPages} 页", $"p.{bookEst.CurrentPage}/{bookEst.TotalPages}");
        }

        _floatingProgressRatio = Math.Clamp(bookFrac, 0.0, 1.0);
        UpdateFloatingProgressBarWidth();

        string pctText = $"{bookPct:0.#}%";
        if (_ttsSessionActive)
        {
            if (FloatLiveDot.Visibility != Visibility.Visible) FloatLiveDot.Visibility = Visibility.Visible;
            double dotOp = playing ? 1.0 : 0.42;
            if (Math.Abs(FloatLiveDot.Opacity - dotOp) > 0.01) FloatLiveDot.Opacity = dotOp;

            var subParts = new List<string>(4);
            double rate = _audio?.Rate ?? 1.0;
            bool hasCustomRate = Math.Abs(rate - 1.0) >= 0.04;
            string? sleepTag = FormatActiveSleepTag();
            bool hasExtraMeta = hasCustomRate || !string.IsNullOrWhiteSpace(sleepTag);

            subParts.Add(hasExtraMeta ? compactPageLabel : pageLabel);
            subParts.Add(pctText);
            if (!playing)
            {
                subParts.Add(L10n.T("已暂停"));
            }
            else if (!hasExtraMeta)
            {
                subParts.Add(L10n.T("朗读中"));
            }
            if (hasCustomRate) subParts.Add($"{rate:0.##}×");
            if (!string.IsNullOrWhiteSpace(sleepTag)) subParts.Add(sleepTag);
            string subText = string.Join(" · ", subParts);
            if (FloatSubText.Text != subText) FloatSubText.Text = subText;
        }
        else
        {
            if (FloatLiveDot.Visibility != Visibility.Collapsed) FloatLiveDot.Visibility = Visibility.Collapsed;
            string subText = EffectiveLayoutMode == LayoutMode.Scrolled
                ? $"{pageLabel} · {pctText}"
                : $"{pageLabel} · {pctText} · {L10n.T($"还剩 {remMin} 分")}";
            if (FloatSubText.Text != subText) FloatSubText.Text = subText;
        }

        // Subtle idle bottom-right corner badge (respects ReaderFooterMode preference)
        var idleDotVis = (_ttsSessionActive && playing) ? Visibility.Visible : Visibility.Collapsed;
        if (FloatingIdleDot.Visibility != idleDotVis) FloatingIdleDot.Visibility = idleDotVis;
        string footerReadout = FormatFooterProgress(bookFrac, pageNum, pageTotal, remMin);
        string idleText = (_ttsSessionActive && playing)
            ? $"{footerReadout} · {L10n.T("朗读中")}"
            : footerReadout;
        if (FloatingIdleText.Text != idleText) FloatingIdleText.Text = idleText;

        // Contextual tooltips & pin state (only update when state/language changes)
        var ttKey = (_ttsSessionActive, playing, L10n.IsEnglish, L10n.IsTraditional);
        if (_lastFloatTooltipKey != ttKey)
        {
            _lastFloatTooltipKey = ttKey;
            ToolTipService.SetToolTip(FloatPrevBtn, L10n.T(_ttsSessionActive ? "上一句 (Ctrl+[)" : "上一页 (←)"));
            ToolTipService.SetToolTip(FloatNextBtn, L10n.T(_ttsSessionActive ? "下一句 (Ctrl+])" : "下一页 (→)"));
            ToolTipService.SetToolTip(
                FloatPlayPauseBtn,
                L10n.T(playing ? "暂停朗读 (空格)" : (_ttsSessionActive ? "继续朗读 (空格)" : "从当前页开始朗读")));
        }

        UpdateFloatingPlayPauseButton();
        UpdateFloatingPinButton();
        UpdateListenOnlyContent(chapTitle);
    }

    private void SetListenOnlyLyricsVisible(bool showLyrics)
    {
        _listenOnlyShowLyrics = showLyrics;
        ListenOnlyStillnessPanel.Visibility = showLyrics ? Visibility.Collapsed : Visibility.Visible;
        ListenOnlyLyricsPanel.Visibility = showLyrics ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateListenOnlyContent(string? chapTitleOverride = null)
    {
        if (_detail is null || ListenOnlyCover.Visibility != Visibility.Visible) return;
        string ch = chapTitleOverride ?? ResolveCurrentChapterTitle();
        string heading = string.IsNullOrWhiteSpace(ch) ? _detail.Summary.Title : ch;
        ListenOnlyTitle.Text = heading;
        ListenOnlyLyricsTitle.Text = heading;
        ListenOnlyLyricsTitle.Visibility = string.IsNullOrWhiteSpace(heading) ? Visibility.Collapsed : Visibility.Visible;

        int idx = _speakingSentence >= 0 ? _speakingSentence : CurrentReadingSentence();
        if (_currentSentences.Count > 0 && idx >= 0 && idx < _currentSentences.Count)
        {
            ListenOnlySentenceText.Text = _currentSentences[idx];
            if (idx > 0 && !string.IsNullOrWhiteSpace(_currentSentences[idx - 1]))
            {
                ListenOnlyPrevText.Text = _currentSentences[idx - 1];
                ListenOnlyPrevText.Visibility = Visibility.Visible;
            }
            else
            {
                ListenOnlyPrevText.Visibility = Visibility.Collapsed;
            }

            if (idx + 1 < _currentSentences.Count && !string.IsNullOrWhiteSpace(_currentSentences[idx + 1]))
            {
                ListenOnlyNextText.Text = _currentSentences[idx + 1];
                ListenOnlyNextText.Visibility = Visibility.Visible;
            }
            else
            {
                ListenOnlyNextText.Visibility = Visibility.Collapsed;
            }
        }
        else
        {
            ListenOnlySentenceText.Text = L10n.T("轻按下方播放开始听书");
            ListenOnlyPrevText.Visibility = Visibility.Collapsed;
            ListenOnlyNextText.Visibility = Visibility.Collapsed;
        }
    }

    private void TrackFloatingFlyout(FlyoutBase flyout)
    {
        flyout.Opening += (_, _) =>
        {
            _floatingOpenFlyoutCount++;
            OnFloatingPointerSignalChanged();
        };
        flyout.Closed += (_, _) =>
        {
            _floatingOpenFlyoutCount = Math.Max(0, _floatingOpenFlyoutCount - 1);
            OnFloatingPointerSignalChanged();
        };
    }

    private void FloatMoreBtn_Click(object sender, RoutedEventArgs e)
    {
        bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(pDark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        var accent = ThemeHelper.Brush(tc.Accent);
        var fg1 = ThemeHelper.Brush(p.T1);
        var fg2 = ThemeHelper.Brush(p.T2);

        Flyout? flyoutRef = null;

        var stack = new StackPanel
        {
            Width = 296,
            Spacing = 10,
            Padding = new Thickness(14, 12, 14, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = pDark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(stack.Resources, pDark, _library.Prefs.Tint);

        Border MakeHairline() => new()
        {
            Height = 1,
            Background = ThemeHelper.Brush(p.Line),
            Margin = new Thickness(0, 1, 0, 1),
        };

        // Top playback header: immediate Start / Stop Read-Aloud without scrolling the menu
        var headerGrid = new Grid { ColumnSpacing = 8 };
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var headerTitle = new TextBlock
        {
            Text = L10n.T("听书"),
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(headerTitle, 0);
        headerGrid.Children.Add(headerTitle);

        var headerActionRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 5,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var headerActionBrush = _ttsSessionActive ? ThemeHelper.Brush(p.Danger) : accent;
        headerActionRow.Children.Add(YYIcons.Make(_ttsSessionActive ? "stop" : "play", 11, headerActionBrush, filled: true));
        headerActionRow.Children.Add(new TextBlock
        {
            Text = L10n.T(_ttsSessionActive ? "停止朗读" : "开始朗读"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = headerActionBrush,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var headerActionBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(_ttsSessionActive
                ? Color.FromArgb(pDark ? (byte)36 : (byte)22, p.Danger.R, p.Danger.G, p.Danger.B)
                : tc.AccentSoft),
            Content = headerActionRow,
        };
        AutomationProperties.SetAutomationId(headerActionBtn, _ttsSessionActive ? "yy.reader.stopListen" : "yy.reader.startListen");
        headerActionBtn.Click += (_, _) =>
        {
            flyoutRef?.Hide();
            if (_ttsSessionActive)
                StopReadAloudFromFloatingMenu();
            else
                StartListenFromCurrentPage();
        };
        Grid.SetColumn(headerActionBtn, 1);
        headerGrid.Children.Add(headerActionBtn);
        stack.Children.Add(headerGrid);
        stack.Children.Add(MakeHairline());

        // 0. Narration voice selector row
        string curVoiceName = _audio?.VoiceName ?? "";
        var voiceRowContent = new Grid { ColumnSpacing = 8 };
        voiceRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        voiceRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        voiceRowContent.Children.Add(new TextBlock
        {
            Text = L10n.T("朗读声音"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var voiceRight = new Grid
        {
            ColumnSpacing = 4,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        voiceRight.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        voiceRight.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        voiceRight.Children.Add(L10n.Skip(new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(curVoiceName) ? L10n.T("默认") : curVoiceName,
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = accent,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        var voiceChev = YYIcons.Make("chevron-right", 11, fg2);
        Grid.SetColumn(voiceChev, 1);
        voiceRight.Children.Add(voiceChev);
        Grid.SetColumn(voiceRight, 1);
        voiceRowContent.Children.Add(voiceRight);

        var voiceRowBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(6, 0, 6, 0),
            CornerRadius = new CornerRadius(6),
            Content = voiceRowContent,
        };
        ToolTipService.SetToolTip(voiceRowBtn, L10n.T("点击试听并切换朗读声音"));
        voiceRowBtn.Click += (_, _) =>
        {
            flyoutRef?.Hide();
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!_disposed) TtsVoice_Click(FloatMoreBtn, new RoutedEventArgs());
            });
        };
        stack.Children.Add(voiceRowBtn);

        stack.Children.Add(MakeHairline());

        // 1. Speech rate stepper + presets
        double curRate = Math.Clamp(_audio?.Rate ?? _library.Prefs.SpeechRate, 0.8, 3.0);
        var rateHeader = new Grid { ColumnSpacing = 8 };
        rateHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        rateHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        rateHeader.Children.Add(new TextBlock
        {
            Text = L10n.T("朗读倍速"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        });

        var rateValTb = L10n.Skip(new TextBlock
        {
            Text = $"{curRate:0.##}×",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            MinWidth = 42,
            TextAlignment = TextAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        });

        var ratePresets = new (double Value, Button Btn)[5];
        void SyncRateUi(double r)
        {
            rateValTb.Text = $"{r:0.##}×";
            foreach (var (val, btn) in ratePresets)
            {
                if (btn is null) continue;
                bool active = Math.Abs(val - r) < 0.04;
                btn.Background = ThemeHelper.Brush(active ? tc.AccentSoft : Colors.Transparent);
                if (btn.Content is TextBlock tb)
                {
                    tb.Foreground = active ? accent : fg2;
                    tb.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                }
            }
        }

        void SetRateClamped(double next)
        {
            double clamped = Math.Round(Math.Clamp(next, 0.8, 3.0), 2);
            ApplyTtsRate(clamped);
            SyncRateUi(clamped);
        }

        var minusBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = "−",
            Width = 28,
            Height = 26,
            MinWidth = 28,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
        };
        minusBtn.Click += (_, _) => SetRateClamped((_audio?.Rate ?? _library.Prefs.SpeechRate) - 0.1);

        var plusBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = "+",
            Width = 28,
            Height = 26,
            MinWidth = 28,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
        };
        plusBtn.Click += (_, _) => SetRateClamped((_audio?.Rate ?? _library.Prefs.SpeechRate) + 0.1);

        var stepper = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        stepper.Children.Add(minusBtn);
        stepper.Children.Add(rateValTb);
        stepper.Children.Add(plusBtn);
        Grid.SetColumn(stepper, 1);
        rateHeader.Children.Add(stepper);
        stack.Children.Add(rateHeader);

        double[] presetVals = [0.8, 1.0, 1.25, 1.5, 2.0];
        var presetGrid = new Grid { ColumnSpacing = 4 };
        for (int i = 0; i < presetVals.Length; i++)
        {
            presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            double rCap = presetVals[i];
            var pBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Content = L10n.Skip(new TextBlock { Text = $"{rCap:0.##}×", FontSize = 11 }),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                Height = 24,
                MinHeight = 24,
                MinWidth = 0,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
            };
            pBtn.Click += (_, _) => SetRateClamped(rCap);
            Grid.SetColumn(pBtn, i);
            presetGrid.Children.Add(pBtn);
            ratePresets[i] = (rCap, pBtn);
        }
        SyncRateUi(curRate);
        stack.Children.Add(presetGrid);

        stack.Children.Add(MakeHairline());

        // 2. Embedded 16-segment Apple/Fluent Volume Control (100% parity with TtsVolumeBtn)
        stack.Children.Add(BookVolumeControlBuilder.BuildPanel(
            dark: pDark,
            tintId: _library.Prefs.Tint,
            getState: () => _audio?.VolumeState ?? new BookVolumeState(),
            setFollowSystem: follow => _audio?.SetFollowSystemVolume(follow),
            setVolume: vol => _audio?.SetBookVolume(vol),
            toggleMute: () => _audio?.ToggleMute()));

        stack.Children.Add(MakeHairline());

        // 3. Unified Timer trigger row (睡眠定时 + 休息提醒)
        bool timerActive = IsAnyTimerActive();
        var timerRowContent = new Grid { ColumnSpacing = 8 };
        timerRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        timerRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var timerLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        timerLeft.Children.Add(YYIcons.Make(IsAnySleepArmed ? "moon" : "clock", 13.5, timerActive ? accent : fg2));
        timerLeft.Children.Add(new TextBlock
        {
            Text = L10n.T("定时"),
            FontSize = 12,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        });
        timerRowContent.Children.Add(timerLeft);
        var timerRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        timerRight.Children.Add(L10n.Skip(new TextBlock
        {
            Text = FormatUnifiedTimerSummary(),
            FontSize = 11.5,
            FontWeight = timerActive ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = timerActive ? accent : fg2,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        timerRight.Children.Add(YYIcons.Make("chevron-right", 11, fg2));
        Grid.SetColumn(timerRight, 1);
        timerRowContent.Children.Add(timerRight);

        var timerRowBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(6, 0, 6, 0),
            CornerRadius = new CornerRadius(6),
            Content = timerRowContent,
        };
        timerRowBtn.Click += (_, _) =>
        {
            flyoutRef?.Hide();
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!_disposed) ShowUnifiedTimerFlyout(FloatMoreBtn, "sleep");
            });
        };
        stack.Children.Add(timerRowBtn);

        stack.Children.Add(MakeHairline());

        // 4. Read highlight picker trigger row
        var hlDotColor = ColorRulesDialog.ResolveReadHighlightDot(_settings.ReadHighlightColor, _settings.ReadHighlight, pDark);
        var hlRowContent = new Grid { ColumnSpacing = 8 };
        hlRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        hlRowContent.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        hlRowContent.Children.Add(new TextBlock
        {
            Text = L10n.T("朗读跟随高亮"),
            FontSize = 12,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var hlRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        hlRight.Children.Add(new Border
        {
            Width = 9,
            Height = 9,
            CornerRadius = new CornerRadius(4.5),
            Background = ThemeHelper.Brush(hlDotColor),
            VerticalAlignment = VerticalAlignment.Center,
        });
        hlRight.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.T(ColorRulesDialog.ReadHighlightLabel(_settings.ReadHighlight)),
            FontSize = 11.5,
            Foreground = fg2,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        hlRight.Children.Add(YYIcons.Make("chevron-right", 11, fg2));
        Grid.SetColumn(hlRight, 1);
        hlRowContent.Children.Add(hlRight);

        var hlRowBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(6, 0, 6, 0),
            CornerRadius = new CornerRadius(6),
            Content = hlRowContent,
        };
        hlRowBtn.Click += (_, _) =>
        {
            flyoutRef?.Hide();
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!_disposed) ShowReadHighlightFlyout(FloatMoreBtn);
            });
        };
        stack.Children.Add(hlRowBtn);

        // 5. Toggle rows: Step-by-sentence, Pure listening
        Grid MakeToggleRow(string label, string? subtitle, bool isOn, Action<bool> onToggled)
        {
            var g = new Grid { ColumnSpacing = 10, Padding = new Thickness(6, 0, 2, 0) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var txtStack = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            txtStack.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 12,
                Foreground = fg1,
            });
            if (!string.IsNullOrWhiteSpace(subtitle))
            {
                txtStack.Children.Add(new TextBlock
                {
                    Text = L10n.T(subtitle),
                    FontSize = 10.5,
                    Foreground = fg2,
                });
            }
            var sw = new ToggleSwitch { IsOn = isOn, MinWidth = 0, OnContent = "", OffContent = "" };
            sw.Toggled += (_, _) => onToggled(sw.IsOn);
            Grid.SetColumn(txtStack, 0);
            Grid.SetColumn(sw, 1);
            g.Children.Add(txtStack);
            g.Children.Add(sw);
            return g;
        }

        stack.Children.Add(MakeToggleRow(
            "逐句模式",
            "每句读完自动暂停，点击正文任意句直达",
            _audio.StepBySentence,
            on =>
            {
                if (_audio.StepBySentence == on) return;
                TtsStepMode_Click(this, new RoutedEventArgs());
            }));

        stack.Children.Add(MakeToggleRow(
            "纯听模式",
            "隐藏正文，仅显示当前朗读句段",
            ListenOnlyCover.Visibility == Visibility.Visible,
            on =>
            {
                bool cur = ListenOnlyCover.Visibility == Visibility.Visible;
                if (cur == on) return;
                TtsPureListen_Click(this, new RoutedEventArgs());
            }));

        stack.Children.Add(MakeHairline());

        // 6. Action rows: Mini player, Stop TTS (when active), Switch back to classic docked bar
        Button MakeActionRow(string iconName, string label, Brush textBrush, Action onClick)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(YYIcons.Make(iconName, 14, textBrush));
            row.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 12,
                Foreground = textBrush,
                VerticalAlignment = VerticalAlignment.Center,
            });
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Height = 32,
                MinHeight = 32,
                Padding = new Thickness(8, 0, 8, 0),
                CornerRadius = new CornerRadius(6),
                Content = row,
            };
            btn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                onClick();
            };
            return btn;
        }

        if (OfflineVoiceControls.ShadowingFeatureEnabled)
            stack.Children.Add(MakeActionRow("waveform", "跟读", fg1, OpenBookShadowingStream));
        stack.Children.Add(MakeActionRow("share-up", "导出本章音频与字幕", fg1, () => _ = ExportCurrentChapterAudioAsync()));
        stack.Children.Add(MakeActionRow("text-quote", "桌面书词", fg1, () => App.CurrentApp?.ToggleDesktopCaption()));
        stack.Children.Add(MakeActionRow("pip", "弹出迷你听书浮窗", fg1, OpenMiniPlayer));

        stack.Children.Add(MakeActionRow(
            "sliders",
            "切回经典固定底栏",
            fg2,
            () => SetBottomBarMode("docked")));

        var scroller = new ScrollViewer
        {
            MaxHeight = 540,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = stack,
        };

        flyoutRef = new Flyout
        {
            Placement = FlyoutPlacementMode.TopEdgeAlignedRight,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = scroller,
        };
        TrackFloatingFlyout(flyoutRef);
        flyoutRef.ShowAt(FloatMoreBtn);
    }

    private void ShowReadHighlightFlyout(FrameworkElement anchor)
    {
        bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(pDark);
        var panel = ColorRulesDialog.BuildReadHighlightSettingsPanel(
            _library,
            pDark,
            onChanged: () =>
            {
                var updated = _library.GetReaderSettings();
                _settings = _settings with
                {
                    ReadHighlight = updated.ReadHighlight,
                    ReadHighlightColor = updated.ReadHighlightColor,
                };
                if (_ownSettings) _library.SetBookReaderSettings(_bookId, _settings);
                App.CurrentApp.BroadcastReaderSettingsChanged();
                PushSettingsToReader(save: false);
                UpdateTtsBarVisuals();
            },
            compact: true);
        var host = new StackPanel
        {
            Width = 340,
            Padding = new Thickness(14, 12, 14, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = pDark ? ElementTheme.Dark : ElementTheme.Light,
            Children = { panel },
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, pDark, _library.Prefs.Tint);
        var fly = new Flyout
        {
            Placement = FlyoutPlacementMode.TopEdgeAlignedRight,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        TrackFloatingFlyout(fly);
        fly.ShowAt(anchor);
    }

    // XAML Event Handlers for Floating Capsule, Edge Strip, Idle Badge & Pure Listening
    private void FloatProgressBarHost_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateFloatingProgressBarWidth();

    private void ReaderBottomHairlineHost_SizeChanged(object sender, SizeChangedEventArgs e) =>
        UpdateBottomHairlineWidth();

    private void FloatingEdgeStrip_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        _floatingEdgeStripHot = true;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingEdgeStrip_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        _floatingEdgeStripHot = false;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingCapsule_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        _floatingCapsuleHot = true;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingCapsule_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        _floatingCapsuleHot = false;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingIdleBadge_PointerEntered(object sender, PointerRoutedEventArgs e)
    {
        _floatingIdleBadgeHot = true;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingIdleBadge_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        _floatingIdleBadgeHot = false;
        OnFloatingPointerSignalChanged();
    }

    private void FloatingIdleBadge_Click(object sender, RoutedEventArgs e) => PeekFloatingBar(3200);

    private void ListenOnlyCover_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!IsFloatingBottomBar || ListenOnlyCover.ActualHeight <= 0) return;
        var pos = e.GetCurrentPoint(ListenOnlyCover).Position;
        bool nearBottom = (ListenOnlyCover.ActualHeight - pos.Y) <= 96;
        if (nearBottom != _floatingListenCoverHot)
        {
            _floatingListenCoverHot = nearBottom;
            OnFloatingPointerSignalChanged();
        }
    }

    private void ListenOnlyCover_PointerExited(object sender, PointerRoutedEventArgs e)
    {
        if (!_floatingListenCoverHot) return;
        _floatingListenCoverHot = false;
        OnFloatingPointerSignalChanged();
    }

    private void ListenOnlyCover_Tapped(object sender, TappedRoutedEventArgs e)
    {
        DependencyObject? src = e.OriginalSource as DependencyObject;
        while (src is not null)
        {
            if (ReferenceEquals(src, ExitListenOnlyBtn)) return;
            src = VisualTreeHelper.GetParent(src);
        }
        SetListenOnlyLyricsVisible(!_listenOnlyShowLyrics);
    }

    private void FloatProgressBtn_Click(object sender, RoutedEventArgs e)
    {
        ShowJumpProgressFlyout(FloatProgressBtn, FlyoutPlacementMode.TopEdgeAlignedLeft);
    }

    private void FloatPrevBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_ttsSessionActive)
        {
            _ttsFollowPage = true;
            _audio.Previous();
        }
        else
        {
            _ = PrevPageOrSectionAsync();
        }
    }

    private void FloatPlayPauseBtn_Click(object sender, RoutedEventArgs e) => ToggleListenPlayback();

    private void FloatNextBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_ttsSessionActive)
        {
            _ttsFollowPage = true;
            _audio.Next();
        }
        else
        {
            _ = NextPageOrSectionAsync();
        }
    }

    private void FloatPinBtn_Click(object sender, RoutedEventArgs e) => SetFloatingBarPinned(!IsFloatingBarPinned);

    private void StopReadAloudFromFloatingMenu()
    {
        TtsStop_Click(this, new RoutedEventArgs());
        if (IsFloatingBottomBar && !IsFloatingBarPinned)
        {
            _floatingEnterTimer?.Stop();
            _floatingLeaveTimer?.Stop();
            _floatingPeekTimer?.Stop();
            _floatingWebEdgeHot = false;
            _floatingEdgeStripHot = false;
            _floatingCapsuleHot = false;
            _floatingIdleBadgeHot = false;
            _floatingListenCoverHot = false;
            SetFloatingBarVisible(false);
        }
    }

    private void StatusSwitchToFloating_Click(object sender, RoutedEventArgs e) => SetBottomBarMode("floating");
}
