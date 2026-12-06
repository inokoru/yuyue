using System.Numerics;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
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
    private const int FloatingEnterDelayMs = 65;
    private const int FloatingLeaveGraceMs = 480;
    private const int FloatingPeekDefaultMs = 2200;

    private bool _ttsSessionActive;
    private bool _floatingBarVisible;
    private bool _floatingWebEdgeHot;
    private bool _floatingEdgeStripHot;
    private bool _floatingCapsuleHot;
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
    private Storyboard? _floatingAnimStoryboard;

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
        L10n.Skip(FloatVoiceLabel);
        L10n.Skip(FloatingIdleText);
        L10n.Skip(ListenOnlyPrevText);
        L10n.Skip(ListenOnlySentenceText);
        L10n.Skip(ListenOnlyNextText);

        _floatingEnterTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(FloatingEnterDelayMs) };
        _floatingEnterTimer.Tick += (_, _) =>
        {
            _floatingEnterTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            if (IsAnyFloatingHoverActive || ShouldHoldFloatingBarOpen)
                SetFloatingBarVisible(true);
        };

        _floatingLeaveTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(FloatingLeaveGraceMs) };
        _floatingLeaveTimer.Tick += (_, _) =>
        {
            _floatingLeaveTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            if (!IsAnyFloatingHoverActive && !ShouldHoldFloatingBarOpen)
                SetFloatingBarVisible(false);
        };

        _floatingPeekTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(FloatingPeekDefaultMs) };
        _floatingPeekTimer.Tick += (_, _) =>
        {
            _floatingPeekTimer?.Stop();
            if (_disposed || !IsFloatingBottomBar) return;
            OnFloatingPointerSignalChanged();
        };
    }

    private void DisposeFloatingBar()
    {
        _floatingEnterTimer?.Stop();
        _floatingLeaveTimer?.Stop();
        _floatingPeekTimer?.Stop();
        _floatingAnimStoryboard?.Stop();
        _floatingAnimStoryboard = null;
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
            FloatingCapsuleBorder.Visibility = Visibility.Visible;
            FloatingIdleBadge.Visibility = Visibility.Visible;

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
            _floatingAnimStoryboard?.Stop();
            _floatingBarVisible = false;
            _floatingWebEdgeHot = false;
            _floatingEdgeStripHot = false;
            _floatingCapsuleHot = false;
            _floatingIdleBadgeHot = false;
            _floatingListenCoverHot = false;

            FloatingEdgeStrip.Visibility = Visibility.Collapsed;
            FloatingCapsuleBorder.Visibility = Visibility.Collapsed;
            FloatingCapsuleBorder.Opacity = 0;
            FloatingCapsuleBorder.IsHitTestVisible = false;
            FloatingCapsuleTranslate.Y = 10;
            FloatingIdleBadge.Visibility = Visibility.Collapsed;

            StatusBarRow.Height = new GridLength(28);
            StatusBarHost.Visibility = Visibility.Visible;
            TtsBarHost.Visibility = _ttsSessionActive ? Visibility.Visible : Visibility.Collapsed;
        }

        UpdateBottomOverlayLift();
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
            _floatingPeekTimer.Interval = TimeSpan.FromMilliseconds(Math.Max(600, durationMs));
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

        FloatingCapsuleBorder.IsHitTestVisible = show;
        FloatingIdleBadge.IsHitTestVisible = !show;
        UpdateBottomOverlayLift();

        bool reduceMotion = immediate || IsPageTurnReducedMotion;
        _floatingAnimStoryboard?.Stop();
        _floatingAnimStoryboard = null;

        double targetCapsuleOpacity = show ? 1.0 : 0.0;
        double targetCapsuleY = show ? 0.0 : 10.0;
        double targetBadgeOpacity = show ? 0.0 : 0.72;

        if (reduceMotion)
        {
            FloatingCapsuleBorder.Opacity = targetCapsuleOpacity;
            FloatingCapsuleTranslate.Y = targetCapsuleY;
            FloatingIdleBadge.Opacity = targetBadgeOpacity;
            return;
        }

        var sb = new Storyboard();
        var dur = TimeSpan.FromMilliseconds(show ? 180 : 130);
        var easeMode = show ? EasingMode.EaseOut : EasingMode.EaseIn;

        var animOpacity = new DoubleAnimation
        {
            To = targetCapsuleOpacity,
            Duration = new Duration(dur),
            EasingFunction = new CubicEase { EasingMode = easeMode },
        };
        Storyboard.SetTarget(animOpacity, FloatingCapsuleBorder);
        Storyboard.SetTargetProperty(animOpacity, "Opacity");
        sb.Children.Add(animOpacity);

        var animY = new DoubleAnimation
        {
            To = targetCapsuleY,
            Duration = new Duration(dur),
            EasingFunction = new CubicEase { EasingMode = easeMode },
        };
        Storyboard.SetTarget(animY, FloatingCapsuleTranslate);
        Storyboard.SetTargetProperty(animY, "Y");
        sb.Children.Add(animY);

        var animBadge = new DoubleAnimation
        {
            To = targetBadgeOpacity,
            Duration = new Duration(TimeSpan.FromMilliseconds(show ? 110 : 180)),
        };
        Storyboard.SetTarget(animBadge, FloatingIdleBadge);
        Storyboard.SetTargetProperty(animBadge, "Opacity");
        sb.Children.Add(animBadge);

        _floatingAnimStoryboard = sb;
        sb.Begin();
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
            FloatingCapsuleBorder.Translation = Vector3.Zero;
            _floatingElevationApplied = false;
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
                    FloatingCapsuleBorder.Translation = new Vector3(0, 0, 24f);
                    _floatingElevationApplied = true;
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

        FloatVoiceBtn.Background = ThemeHelper.Brush(tc.Soft);
        FloatVoiceLabel.Foreground = accent;
        FloatVoiceChevron.Foreground = accent;

        FloatProgressTrack.Background = ThemeHelper.Brush(Color.FromArgb(pDark ? (byte)24 : (byte)18, ink1.R, ink1.G, ink1.B));
        FloatProgressFill.Background = accent;

        FloatingIdleBadge.Background = ThemeHelper.Brush(
            eink ? bg : Color.FromArgb(218, bg.R, bg.G, bg.B));
        FloatingIdleBadge.BorderBrush = ThemeHelper.Brush(
            eink ? line : Color.FromArgb(pDark ? (byte)28 : (byte)24, ink1.R, ink1.G, ink1.B));
        FloatingIdleText.Foreground = fg2;
        FloatingIdleDot.Fill = accent;

        ListenOnlyTitle.Foreground = fg2;
        ListenOnlyPrevText.Foreground = fg2;
        ListenOnlySentenceText.Foreground = fg1;
        ListenOnlyNextText.Foreground = fg2;
        ListenOnlyHintText.Foreground = fg2;

        StatusSep4.Background = fg2;
        StatusFloatingSwitchBtn.Foreground = fg2;

        UpdateFloatingPlayPauseButton(pDark);
    }

    private void UpdateFloatingPlayPauseButton(bool? darkOverride = null)
    {
        bool pDark = darkOverride ?? CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        FloatPlayPauseBtn.Background = ThemeHelper.Brush(tc.Accent);
        double lum = 0.2126 * tc.Accent.R + 0.7152 * tc.Accent.G + 0.0722 * tc.Accent.B;
        Color iconColor = lum > 175 ? Color.FromArgb(255, 11, 17, 23) : Colors.White;
        bool playing = _audio?.IsPlaying == true;
        FloatPlayPauseBtn.Content = YYIcons.Make(playing ? "pause" : "play", 13.5, ThemeHelper.Brush(iconColor), filled: true);
    }

    private void UpdateFloatingBarResponsiveLayout()
    {
        double stageW = BookStage.ActualWidth > 0 ? BookStage.ActualWidth : 900;
        FloatProgressBtn.Width = stageW >= 580 ? 216 : (stageW >= 480 ? 164 : 122);
        UpdateFloatingProgressBarWidth();
    }

    private void UpdateFloatingProgressBarWidth()
    {
        double trackW = FloatProgressBarHost.ActualWidth;
        if (trackW <= 0) return;
        FloatProgressFill.Width = Math.Round(trackW * Math.Clamp(_floatingProgressRatio, 0.0, 1.0), 1);
    }

    private void UpdateFloatingBarContent()
    {
        if (_disposed || _detail is null || _settings is null) return;

        string chapTitle = ResolveCurrentChapterTitle();
        string fallbackTitle = !string.IsNullOrWhiteSpace(chapTitle) ? chapTitle : _detail.Summary.Title;
        bool playing = _audio?.IsPlaying == true;
        string? spoken = _ttsSessionActive && _speakingSentence >= 0 && _speakingSentence < _currentSentences.Count
            ? _currentSentences[_speakingSentence]?.Trim()
            : null;

        FloatTitleText.Text = !string.IsNullOrWhiteSpace(spoken) ? spoken : fallbackTitle;

        string pageLabel;
        string compactPageLabel;
        double bookPct;
        int remMin = 1;

        if (_settings.Mode == LayoutMode.Scrolled)
        {
            double secPct = Math.Clamp(_scrollProgress, 0.0, 1.0);
            bookPct = _detail.Sections.Length > 0
                ? Math.Clamp((_currentSection + secPct) / _detail.Sections.Length * 100.0, 0, 100)
                : secPct * 100.0;
            int secPctInt = (int)Math.Round(secPct * 100);
            pageLabel = L10n.T($"本章 {secPctInt}%");
            compactPageLabel = pageLabel;
        }
        else
        {
            int pageTotal = Math.Max(1, _layout?.PageCount ?? 1);
            int pageNum = Math.Clamp(_currentPage + 1, 1, pageTotal);
            bookPct = _detail.Sections.Length > 0
                ? Math.Clamp((_currentSection + (double)pageNum / pageTotal) / _detail.Sections.Length * 100.0, 0, 100)
                : 0;
            int remPages = Math.Max(0, pageTotal - pageNum);
            remMin = Math.Max(1, (int)Math.Ceiling(remPages * 1.2));
            pageLabel = L10n.T($"第 {pageNum} / {pageTotal} 页");
            compactPageLabel = L10n.IsEnglish
                ? $"P.{pageNum}/{pageTotal}"
                : (L10n.IsTraditional ? $"{pageNum}/{pageTotal} 頁" : $"{pageNum}/{pageTotal} 页");
        }

        _floatingProgressRatio = Math.Clamp(bookPct / 100.0, 0.0, 1.0);
        UpdateFloatingProgressBarWidth();

        string pctText = $"{bookPct:0.#}%";
        if (_ttsSessionActive)
        {
            FloatLiveDot.Visibility = Visibility.Visible;
            FloatLiveDot.Opacity = playing ? 1.0 : 0.42;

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
            FloatSubText.Text = string.Join(" · ", subParts);
        }
        else
        {
            FloatLiveDot.Visibility = Visibility.Collapsed;
            FloatSubText.Text = _settings.Mode == LayoutMode.Scrolled
                ? $"{pageLabel} · {pctText}"
                : $"{pageLabel} · {pctText} · {L10n.T($"还剩 {remMin} 分")}";
        }

        // Subtle idle bottom-right corner badge
        FloatingIdleDot.Visibility = (_ttsSessionActive && playing) ? Visibility.Visible : Visibility.Collapsed;
        FloatingIdleText.Text = (_ttsSessionActive && playing)
            ? $"{pageLabel} · {pctText} · {L10n.T("朗读中")}"
            : $"{pageLabel} · {pctText}";

        // Voice chip & contextual tooltips
        string voiceName = _audio?.VoiceName ?? "";
        FloatVoiceLabel.Text = string.IsNullOrWhiteSpace(voiceName) ? L10n.T("朗读") : voiceName;

        ToolTipService.SetToolTip(FloatPrevBtn, L10n.T(_ttsSessionActive ? "上一句 (Ctrl+[)" : "上一页 (←)"));
        ToolTipService.SetToolTip(FloatNextBtn, L10n.T(_ttsSessionActive ? "下一句 (Ctrl+])" : "下一页 (→)"));
        ToolTipService.SetToolTip(
            FloatPlayPauseBtn,
            L10n.T(playing ? "暂停朗读 (空格)" : (_ttsSessionActive ? "继续朗读 (空格)" : "从当前页开始朗读")));

        UpdateFloatingPlayPauseButton();
        UpdateListenOnlyContent();
    }

    private void UpdateListenOnlyContent()
    {
        if (_detail is null) return;
        string ch = ResolveCurrentChapterTitle();
        ListenOnlyTitle.Text = string.IsNullOrWhiteSpace(ch)
            ? _detail.Summary.Title
            : $"{_detail.Summary.Title} · {ch}";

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
            ListenOnlySentenceText.Text = string.IsNullOrWhiteSpace(ch) ? _detail.Summary.Title : ch;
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

    private void ShowJumpProgressFlyout(FrameworkElement anchor, FlyoutPlacementMode placement)
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        bool isScrolled = _settings.Mode == LayoutMode.Scrolled;
        int totalPages = Math.Max(1, _layout?.PageCount ?? 1);
        int originSection = (int)_currentSection;
        int originPage = _currentPage;
        int originSentence = CurrentReadingSentence();
        double originScroll = _scrollProgress;
        bool scrubbed = false;

        var root = new StackPanel
        {
            Spacing = 10,
            Width = 296,
            Padding = new Thickness(14, 12, 14, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);

        // Header: chapter title + live page/percent readout
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var chapTb = L10n.Skip(new TextBlock
        {
            Text = ResolveCurrentChapterTitle(),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(chapTb, 0);
        header.Children.Add(chapTb);

        string FormatReadout(int curPageZeroBased, double scrollFrac)
        {
            if (isScrolled)
            {
                double bp = _detail.Sections.Length > 0
                    ? Math.Clamp((_currentSection + scrollFrac) / _detail.Sections.Length * 100.0, 0, 100)
                    : scrollFrac * 100.0;
                return L10n.T($"本章 {(int)Math.Round(scrollFrac * 100)}% · {bp:0.#}%");
            }
            int pn = Math.Clamp(curPageZeroBased + 1, 1, totalPages);
            double bPct = _detail.Sections.Length > 0
                ? Math.Clamp((_currentSection + (double)pn / totalPages) / _detail.Sections.Length * 100.0, 0, 100)
                : 0;
            return $"{L10n.T($"第 {pn} / {totalPages} 页")} · {bPct:0.#}%";
        }

        var metaTb = L10n.Skip(new TextBlock
        {
            Text = FormatReadout(_currentPage, _scrollProgress),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(metaTb, 1);
        header.Children.Add(metaTb);
        root.Children.Add(header);

        var undoBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("↩ 返回跳前位置"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(tc.Accent),
            Padding = new Thickness(6, 0, 6, 0),
            MinHeight = 26,
            Visibility = Visibility.Collapsed,
        };

        if (isScrolled)
        {
            var scrollSlider = new Slider
            {
                Minimum = 0,
                Maximum = 100,
                StepFrequency = 1,
                Value = Math.Round(Math.Clamp(_scrollProgress, 0.0, 1.0) * 100.0),
                IsThumbToolTipEnabled = false,
            };
            scrollSlider.ValueChanged += (_, args) =>
            {
                double frac = Math.Clamp(args.NewValue / 100.0, 0.0, 1.0);
                if (!scrubbed)
                {
                    scrubbed = true;
                    RecordReturnOrigin();
                    undoBtn.Visibility = Visibility.Visible;
                }
                _scrollProgress = frac;
                if (_currentSentences.Count > 0 && _pager.IsInitialized)
                {
                    int targetSent = Math.Clamp((int)Math.Round(frac * (_currentSentences.Count - 1)), 0, _currentSentences.Count - 1);
                    _currentSentence = targetSent;
                    _ = _pager.Current.ScrollToSentenceAsync(targetSent, animated: false, align: "top");
                }
                metaTb.Text = FormatReadout(_currentPage, frac);
                UpdateHeaderAndStatus();
            };
            root.Children.Add(scrollSlider);
        }
        else
        {
            var pageSlider = new Slider
            {
                Minimum = 1,
                Maximum = totalPages,
                StepFrequency = 1,
                Value = Math.Clamp(_currentPage + 1, 1, totalPages),
                IsEnabled = totalPages > 1,
                IsThumbToolTipEnabled = false,
            };
            pageSlider.ValueChanged += (_, args) =>
            {
                int targetP = Math.Clamp((int)Math.Round(args.NewValue) - 1, 0, totalPages - 1);
                if (targetP != _currentPage && _pager.IsInitialized)
                {
                    if (!scrubbed)
                    {
                        scrubbed = true;
                        RecordReturnOrigin();
                        undoBtn.Visibility = Visibility.Visible;
                    }
                    if (_audio.IsPlaying)
                    {
                        _autoTurnTargetPage = null;
                        _ttsFollowPage = false;
                    }
                    _currentPage = targetP;
                    _currentSentence = _layout?.FirstSentenceOn(targetP) ?? _currentSentence;
                    _ = _pager.Current.ScrollToPageAsync(targetP);
                    metaTb.Text = FormatReadout(targetP, _scrollProgress);
                    UpdateHeaderAndStatus();
                }
            };
            root.Children.Add(pageSlider);
        }

        // Footer: Prev chapter · Next chapter · Undo jump
        var footer = new Grid { ColumnSpacing = 6 };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        Flyout? flyoutRef = null;

        var prevChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("‹ 上一章"),
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
            Padding = new Thickness(10, 0, 10, 0),
            IsEnabled = _library.PreviousSection(_bookId, _currentSection) is not null,
        };
        prevChapBtn.Click += (_, _) =>
        {
            RecordReturnOrigin();
            flyoutRef?.Hide();
            MoveToPreviousSection(joinAtEnd: false);
        };
        Grid.SetColumn(prevChapBtn, 0);
        footer.Children.Add(prevChapBtn);

        var nextChapBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("下一章 ›"),
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
            Padding = new Thickness(10, 0, 10, 0),
            IsEnabled = _library.NextSection(_bookId, _currentSection) is not null,
        };
        nextChapBtn.Click += (_, _) =>
        {
            RecordReturnOrigin();
            flyoutRef?.Hide();
            MoveToNextSection();
        };
        Grid.SetColumn(nextChapBtn, 1);
        footer.Children.Add(nextChapBtn);

        undoBtn.Click += (_, _) =>
        {
            if (isScrolled)
            {
                _scrollProgress = originScroll;
                JumpTo((uint)originSection, originSentence, recordHistory: false);
            }
            else if (_currentSection == (uint)originSection && _pager.IsInitialized)
            {
                _currentPage = originPage;
                _currentSentence = originSentence;
                _ = _pager.Current.ScrollToPageAsync(originPage);
                UpdateHeaderAndStatus();
            }
            else
            {
                JumpTo((uint)originSection, originSentence, recordHistory: false);
            }
            flyoutRef?.Hide();
        };
        Grid.SetColumn(undoBtn, 3);
        footer.Children.Add(undoBtn);
        root.Children.Add(footer);

        flyoutRef = new Flyout
        {
            Placement = placement,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = root,
        };
        TrackFloatingFlyout(flyoutRef);
        flyoutRef.ShowAt(anchor);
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

        // 3. Sleep timer quick chips
        var sleepHeader = new Grid { ColumnSpacing = 6 };
        sleepHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sleepHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sleepHeader.Children.Add(new TextBlock
        {
            Text = L10n.T("定时关闭"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            VerticalAlignment = VerticalAlignment.Center,
        });
        var sleepStatusTb = L10n.Skip(new TextBlock
        {
            Text = FormatActiveSleepTag() ?? L10n.T("已关闭"),
            FontSize = 11.5,
            Foreground = FormatActiveSleepTag() is not null ? accent : fg2,
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(sleepStatusTb, 1);
        sleepHeader.Children.Add(sleepStatusTb);
        stack.Children.Add(sleepHeader);

        string ActiveSleepKey()
        {
            if (_sleepStopAtPageEnd) return "page";
            if (_audio is null) return "off";
            return _audio.SleepMode switch
            {
                2 => "chapter",
                3 => "sentence",
                1 => _audio.SleepSecondsRemaining switch
                {
                    <= 16 * 60 => "15",
                    <= 35 * 60 => "30",
                    _ => "60",
                },
                _ => "off",
            };
        }

        (string Key, string Label, Action Apply)[] sleepOptions =
        [
            ("off", "关", () => { _sleepArmedSpot = null; _sleepStopAtPageEnd = false; _sleepEndPageTarget = -1; _audio.CancelSleepTimer(); }),
            ("15", "15分", () => { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _sleepStopAtPageEnd = false; _sleepEndPageTarget = -1; _audio.StartSleepTimer(15); }),
            ("30", "30分", () => { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _sleepStopAtPageEnd = false; _sleepEndPageTarget = -1; _audio.StartSleepTimer(30); }),
            ("chapter", "本章完", () => { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _sleepStopAtPageEnd = false; _sleepEndPageTarget = -1; _audio.SetSleepEndOfChapter(); }),
            ("page", "本页完", () =>
            {
                _sleepArmedSpot = (_currentSection, CurrentReadingSentence());
                _audio.CancelSleepTimer();
                int curSent = _speakingSentence >= 0 ? _speakingSentence : CurrentReadingSentence();
                _sleepEndPageTarget = _layout is not null ? _layout.PageOf(Math.Max(0, curSent)) : _currentPage;
                _sleepStopAtPageEnd = true;
                ShowReaderAlert("已设定：本页读完自动暂停");
            }),
        ];

        var sleepBtns = new List<(string Key, Button Btn)>(sleepOptions.Length);
        var sleepGrid = new Grid { ColumnSpacing = 4 };
        void SyncSleepChips()
        {
            string active = ActiveSleepKey();
            string? tag = FormatActiveSleepTag();
            sleepStatusTb.Text = tag ?? L10n.T("已关闭");
            sleepStatusTb.Foreground = tag is not null ? accent : fg2;
            foreach (var (key, btn) in sleepBtns)
            {
                bool on = key == active;
                btn.Background = ThemeHelper.Brush(on ? tc.AccentSoft : Colors.Transparent);
                if (btn.Content is TextBlock tb)
                {
                    tb.Foreground = on ? accent : fg2;
                    tb.FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal;
                }
            }
        }

        for (int i = 0; i < sleepOptions.Length; i++)
        {
            sleepGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var opt = sleepOptions[i];
            var sBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Content = L10n.Skip(new TextBlock { Text = L10n.T(opt.Label), FontSize = 11 }),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                Height = 26,
                MinHeight = 26,
                MinWidth = 0,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
            };
            sBtn.Click += (_, _) =>
            {
                opt.Apply();
                ApplyPaperAndChrome();
                SyncSleepChips();
            };
            Grid.SetColumn(sBtn, i);
            sleepGrid.Children.Add(sBtn);
            sleepBtns.Add((opt.Key, sBtn));
        }
        SyncSleepChips();
        stack.Children.Add(sleepGrid);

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

        // 5. Toggle rows: Step-by-sentence, Pure listening, Pin floating capsule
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
            "逐句精听模式",
            "每句读完自动停下，点正文任意句直达",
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

        stack.Children.Add(MakeToggleRow(
            "悬浮胶囊常驻显示",
            "关闭自动隐藏，始终停留在底部",
            IsFloatingBarPinned,
            SetFloatingBarPinned));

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

        stack.Children.Add(MakeActionRow("pip", "弹出迷你听书浮窗", fg1, OpenMiniPlayer));

        if (_ttsSessionActive)
        {
            stack.Children.Add(MakeActionRow(
                "xmark",
                "停止朗读",
                ThemeHelper.Brush(p.Danger),
                () => TtsStop_Click(this, new RoutedEventArgs())));
        }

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

    private void FloatVoiceBtn_Click(object sender, RoutedEventArgs e) => TtsVoice_Click(sender, e);

    private void StatusSwitchToFloating_Click(object sender, RoutedEventArgs e) => SetBottomBarMode("floating");
}
