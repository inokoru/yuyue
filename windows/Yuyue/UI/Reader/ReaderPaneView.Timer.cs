using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

/// <summary>
/// Unified「定时」panel (睡眠定时 + 休息提醒), top status pill, and non-blocking rest reminder banner for Windows.
/// </summary>
public sealed partial class ReaderPaneView
{
    private static readonly int[] SleepPresets = [15, 30, 60];

    private readonly Guid _restSessionId = Guid.NewGuid();
    private DispatcherTimer? _restTickTimer;
    private Flyout? _timerFlyout;
    private int _sleepCustomMinutes = 45;
    private bool _sleepCustomExpanded;

    private bool IsAnySleepArmed => _sleepStopAtPageEnd || (_audio is not null && _audio.SleepMode != 0);

    private void InitRestReminder()
    {
        RestReminderService.Shared.BeginSession(_restSessionId, _library, () => new RestReminderService.SessionSnapshot(
            IsListening: IsAudioPlaying,
            IsSleepArmed: IsAnySleepArmed,
            PauseListening: () =>
            {
                if (_audio is not null && _audio.IsPlaying) _audio.Pause();
            }));
        RestReminderService.Shared.StateChanged += OnRestReminderStateChanged;

        _restTickTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(1) };
        _restTickTimer.Tick += (_, _) =>
        {
            if (_disposed) return;
            bool foreground = _ownerWindow?.IsForegroundWindow() ?? true;
            RestReminderService.Shared.TickFromOwner(_restSessionId, foreground);
        };
        _restTickTimer.Start();
        RefreshTimerChrome();
    }

    private void DisposeRestReminder()
    {
        if (_restTickTimer is not null)
        {
            _restTickTimer.Stop();
            _restTickTimer = null;
        }
        RestReminderService.Shared.StateChanged -= OnRestReminderStateChanged;
        RestReminderService.Shared.EndSession(_restSessionId);
    }

    private void RecordRestReminderActivity() => RestReminderService.Shared.RecordActivity();

    private void OnRestReminderStateChanged()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) RefreshTimerChrome();
        });
    }

    private string? FormatActiveRestTag()
    {
        var clock = RestReminderService.Shared.Clock;
        if (!clock.Enabled || clock.IsPausedBySleep(IsAnySleepArmed)) return null;
        return string.Format(L10n.Tr("{0} 分", "{0}m"), clock.RemainingMinutesCeil);
    }

    private string FormatUnifiedTimerSummary()
    {
        var parts = new List<string>(2);
        string? sleepTag = FormatActiveSleepTag();
        if (sleepTag is not null)
            parts.Add($"{L10n.Tr("睡眠", "Sleep")} {sleepTag}");
        var clock = RestReminderService.Shared.Clock;
        if (clock.Enabled)
        {
            parts.Add(clock.IsPausedBySleep(IsAnySleepArmed)
                ? L10n.Tr("休息已暂缓", "Rest paused")
                : string.Format(L10n.Tr("每 {0} 分休息", "Rest {0}m"), clock.IntervalMinutes));
        }
        return parts.Count == 0 ? L10n.Tr("关", "Off") : string.Join(" · ", parts);
    }

    private bool IsAnyTimerActive() => IsAnySleepArmed || RestReminderService.Shared.Clock.Enabled;

    private string DefaultTimerTab() => IsAnySleepArmed ? "sleep" : (RestReminderService.Shared.Clock.Enabled ? "rest" : "sleep");

    private void TimerStatusPill_Click(object sender, RoutedEventArgs e)
    {
        ShowUnifiedTimerFlyout(TimerStatusPillBtn, DefaultTimerTab());
    }

    private void TtsSleepBtn_Click(object sender, RoutedEventArgs e)
    {
        ShowUnifiedTimerFlyout(TtsSleepBtn, "sleep");
    }

    private void RefreshTimerChrome()
    {
        if (_disposed || _settings is null) return;
        var resolved = PaperAppearance.Resolve(_library, _settings);
        bool pDark = CurrentPaperChrome?.IsDark ?? resolved.IsDark;
        bool eink = resolved.Preset == Paper.Eink || _library.Prefs.GlobalEinkMode;
        var p = ThemeHelper.Palette(pDark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        var accent = eink ? ThemeHelper.Brush(p.T1) : ThemeHelper.Brush(tc.Accent);
        var accentSoft = eink ? ThemeHelper.Brush(p.Bg) : ThemeHelper.Brush(tc.AccentSoft);

        // 1. Top bar compact status pill
        string? sleepTag = FormatActiveSleepTag();
        string? restTag = FormatActiveRestTag();
        if (sleepTag is null && restTag is null)
        {
            TimerStatusPillBtn.Visibility = Visibility.Collapsed;
        }
        else
        {
            var pillRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            if (sleepTag is not null)
            {
                pillRow.Children.Add(YYIcons.Make("moon", 12, accent));
                pillRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = sleepTag,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = accent,
                    VerticalAlignment = VerticalAlignment.Center,
                }));
            }
            if (sleepTag is not null && restTag is not null)
            {
                pillRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = "·",
                    FontSize = 11,
                    FontWeight = FontWeights.Bold,
                    Foreground = accent,
                    Opacity = 0.45,
                    VerticalAlignment = VerticalAlignment.Center,
                }));
            }
            if (restTag is not null)
            {
                pillRow.Children.Add(YYIcons.Make("cup.and.saucer", 12, accent));
                pillRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = restTag,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = accent,
                    VerticalAlignment = VerticalAlignment.Center,
                }));
            }
            TimerStatusPillBtn.Content = pillRow;
            TimerStatusPillBtn.Background = accentSoft;
            TimerStatusPillBtn.BorderBrush = eink ? ThemeHelper.Brush(p.Line) : ThemeHelper.Brush(tc.Edge);
            TimerStatusPillBtn.BorderThickness = new Thickness(1);
            TimerStatusPillBtn.Visibility = Visibility.Visible;
        }

        // 2. Top Rest Reminder Banner
        var clock = RestReminderService.Shared.Clock;
        if (clock.BannerVisible)
        {
            RestReminderBannerHost.Content = BuildRestReminderBanner(pDark, eink, clock.IntervalMinutes);
            RestReminderBannerHost.Visibility = Visibility.Visible;
        }
        else
        {
            RestReminderBannerHost.Visibility = Visibility.Collapsed;
            RestReminderBannerHost.Content = null;
        }
    }

    private Border BuildRestReminderBanner(bool pDark, bool eink, int intervalMinutes)
    {
        var p = ThemeHelper.Palette(pDark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        var accent = eink ? ThemeHelper.Brush(p.T1) : ThemeHelper.Brush(tc.Accent);
        var accentSoft = eink ? ThemeHelper.Brush(p.Inset) : ThemeHelper.Brush(tc.AccentSoft);

        var root = new StackPanel { Spacing = 10 };
        var topRow = new Grid { ColumnSpacing = 10 };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var iconCircle = new Border
        {
            Width = 30,
            Height = 30,
            CornerRadius = new CornerRadius(6),
            Background = accentSoft,
            Child = YYIcons.Make("coffee", 14, accent),
        };
        topRow.Children.Add(iconCircle);

        var texts = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        texts.Children.Add(L10n.Skip(new TextBlock
        {
            Text = string.Format(L10n.Tr("已连续阅读 {0} 分钟，休息一下眼睛吧", "Reading for {0} min — take a short eye break"), intervalMinutes),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        texts.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr("远眺片刻，或起身活动一下", "Look away for a moment or stretch"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
        }));
        Grid.SetColumn(texts, 1);
        topRow.Children.Add(texts);
        root.Children.Add(topRow);

        var actions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        var clear = new SolidColorBrush(Colors.Transparent);
        var snoozeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.Tr("再读 10 分", "+10 min"),
            Background = clear,
            BorderThickness = new Thickness(0),
            Foreground = ThemeHelper.Brush(p.T2),
            FontSize = 12,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(12, 0, 12, 0),
            CornerRadius = new CornerRadius(6),
        };
        snoozeBtn.Click += (_, _) => RestReminderService.Shared.Snooze();
        actions.Children.Add(snoozeBtn);
        actions.Children.Add(new Border
        {
            Background = ThemeHelper.Brush(p.Line), Width = 1, Height = 14, VerticalAlignment = VerticalAlignment.Center,
        });

        var okBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.Tr("知道了", "Got it"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(6),
            Background = clear,
            BorderThickness = new Thickness(0),
            Foreground = accent,
        };
        okBtn.Click += (_, _) => RestReminderService.Shared.Acknowledge();
        actions.Children.Add(okBtn);
        root.Children.Add(actions);

        return new Border
        {
            Width = 388,
            Padding = new Thickness(14, 11, 14, 11),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = root,
        };
    }

    private void ShowUnifiedTimerFlyout(FrameworkElement target, string initialTab)
    {
        try { _timerFlyout?.Hide(); } catch { }
        var host = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        string activeTab = initialTab;

        void Rebuild()
        {
            bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var p = ThemeHelper.Palette(dark);
            host.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
            host.Content = BuildUnifiedTimerPanel(
                activeTab,
                onTabChanged: next => { activeTab = next; Rebuild(); },
                backTitle: null,
                onBack: null,
                refresh: Rebuild);
            if (VisualTreeHelper.GetParent(host) is FlyoutPresenter fp)
            {
                fp.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
                fp.Background = ThemeHelper.Brush(p.Card);
                fp.BorderBrush = ThemeHelper.Brush(p.Line);
            }
        }

        Rebuild();
        bool fromFloating = ReferenceEquals(target, FloatMoreBtn);
        var flyout = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        if (fromFloating)
        {
            _floatingOpenFlyoutCount++;
            OnFloatingPointerSignalChanged();
            flyout.Closed += (_, _) =>
            {
                _floatingOpenFlyoutCount = Math.Max(0, _floatingOpenFlyoutCount - 1);
                OnFloatingPointerSignalChanged();
            };
        }
        _timerFlyout = flyout;
        flyout.ShowAt(target);
    }

    private ScrollViewer BuildUnifiedTimerPanel(
        string activeTab,
        Action<string> onTabChanged,
        string? backTitle,
        Action? onBack,
        Action refresh)
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var accent = ThemeHelper.Brush(tc.Accent);
        var accentSoft = ThemeHelper.Brush(tc.AccentSoft);
        var fill = ThemeHelper.Brush(tc.Fill);
        var fg1 = ThemeHelper.Brush(p.T1);
        var fg2 = ThemeHelper.Brush(p.T2);
        var fg3 = ThemeHelper.Brush(p.T3);

        var root = new StackPanel
        {
            Spacing = 11,
            Width = 304,
            Padding = new Thickness(12, 10, 12, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, _library.Prefs.Tint);

        // 1. Header
        var header = new Grid { MinHeight = 28 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(68) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(68) });

        if (!string.IsNullOrEmpty(backTitle) && onBack is not null)
        {
            var backContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            backContent.Children.Add(YYIcons.Make("chevron-left", 12, accent));
            backContent.Children.Add(new TextBlock { Text = L10n.T(backTitle), FontSize = 12.5, Foreground = accent, VerticalAlignment = VerticalAlignment.Center });
            var backBtn = new Button
            {
                Content = backContent,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(2, 2, 6, 2),
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
            };
            backBtn.Click += (_, _) => onBack();
            header.Children.Add(backBtn);
        }

        var titleTb = new TextBlock
        {
            Text = L10n.T("定时"),
            FontSize = 13.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = fg1,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(titleTb, 1);
        header.Children.Add(titleTb);

        if (activeTab == "sleep" && IsAnySleepArmed)
        {
            var offBtn = new Button
            {
                Content = L10n.T("关闭"),
                FontSize = 12,
                Foreground = accent,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(4, 2, 2, 2),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
            };
            offBtn.Click += (_, _) =>
            {
                _sleepArmedSpot = null;
                _sleepStopAtPageEnd = false;
                _sleepEndPageTarget = -1;
                _audio.CancelSleepTimer();
                ApplyPaperAndChrome();
                RefreshTimerChrome();
                refresh();
            };
            Grid.SetColumn(offBtn, 2);
            header.Children.Add(offBtn);
        }
        root.Children.Add(header);

        // 2. Segmented control (睡眠定时 | 休息提醒)
        string sleepSegLabel = IsAnySleepArmed ? $"{L10n.Tr("睡眠定时", "Sleep")} ·" : L10n.Tr("睡眠定时", "Sleep");
        string restSegLabel = RestReminderService.Shared.Clock.Enabled ? $"{L10n.Tr("休息提醒", "Rest")} ·" : L10n.Tr("休息提醒", "Rest");
        root.Children.Add(YYChrome.MakeSegmentedBar(
            [("sleep", sleepSegLabel), ("rest", restSegLabel)],
            activeTab,
            next => { if (next != activeTab) onTabChanged(next); },
            dark,
            fontSize: 12,
            height: 30,
            stretch: true));

        Border Hairline() => new() { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) };

        if (activeTab == "sleep")
        {
            var cardStack = new StackPanel();
            void AddSleepRow(string title, string? detail, bool selected, Action onClick)
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                row.Children.Add(new TextBlock
                {
                    Text = L10n.T(title),
                    FontSize = 12.5,
                    FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = selected ? accent : fg1,
                    VerticalAlignment = VerticalAlignment.Center,
                });
                if (!string.IsNullOrEmpty(detail))
                {
                    var det = L10n.Skip(new TextBlock
                    {
                        Text = detail,
                        FontSize = 11.5,
                        Foreground = selected ? accent : fg3,
                        VerticalAlignment = VerticalAlignment.Center,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    });
                    Grid.SetColumn(det, 1);
                    row.Children.Add(det);
                }
                if (selected)
                {
                    var chk = YYIcons.Make("checkmark", 13, accent);
                    chk.VerticalAlignment = VerticalAlignment.Center;
                    Grid.SetColumn(chk, 2);
                    row.Children.Add(chk);
                }

                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    MinHeight = 38,
                    Padding = new Thickness(12, 0, 12, 0),
                    CornerRadius = new CornerRadius(0),
                    BorderThickness = new Thickness(0),
                    Background = selected ? accentSoft : new SolidColorBrush(Colors.Transparent),
                    UseSystemFocusVisuals = false,
                    Content = row,
                };
                btn.Click += (_, _) =>
                {
                    _sleepCustomExpanded = false;
                    onClick();
                    ApplyPaperAndChrome();
                    RefreshTimerChrome();
                    refresh();
                };
                cardStack.Children.Add(btn);
            }

            bool isSentence = !_sleepStopAtPageEnd && _audio.SleepMode == 3;
            bool isPage = _sleepStopAtPageEnd;
            bool isChapter = !_sleepStopAtPageEnd && _audio.SleepMode == 2;
            bool isTimed = !_sleepStopAtPageEnd && _audio.SleepMode == 1;
            int activeMinutes = _audio.SleepSelectedMinutes;

            AddSleepRow("本句读完", null, isSentence, () =>
            {
                _sleepStopAtPageEnd = false;
                _sleepEndPageTarget = -1;
                if (isSentence) { _sleepArmedSpot = null; _audio.CancelSleepTimer(); }
                else { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _audio.SetSleepAfterSentence(); }
            });
            cardStack.Children.Add(Hairline());
            AddSleepRow("本页读完", null, isPage, () =>
            {
                if (isPage)
                {
                    _sleepArmedSpot = null;
                    _sleepStopAtPageEnd = false;
                    _sleepEndPageTarget = -1;
                    _audio.CancelSleepTimer();
                }
                else
                {
                    _sleepArmedSpot = (_currentSection, CurrentReadingSentence());
                    _audio.CancelSleepTimer();
                    int curSent = _speakingSentence >= 0 ? _speakingSentence : CurrentReadingSentence();
                    _sleepEndPageTarget = _layout is not null ? _layout.PageOf(Math.Max(0, curSent)) : _currentPage;
                    _sleepStopAtPageEnd = true;
                }
            });
            cardStack.Children.Add(Hairline());
            AddSleepRow("本章结束", null, isChapter, () =>
            {
                _sleepStopAtPageEnd = false;
                _sleepEndPageTarget = -1;
                if (isChapter) { _sleepArmedSpot = null; _audio.CancelSleepTimer(); }
                else { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _audio.SetSleepEndOfChapter(); }
            });

            foreach (int m in SleepPresets)
            {
                bool on = isTimed && activeMinutes == m;
                string? det = on ? string.Format(L10n.Tr("还剩 {0} 分", "{0}m left"), Math.Max(1, (int)Math.Ceiling(_audio.SleepSecondsRemaining / 60.0))) : null;
                cardStack.Children.Add(Hairline());
                AddSleepRow($"{m} 分钟", det, on, () =>
                {
                    _sleepStopAtPageEnd = false;
                    _sleepEndPageTarget = -1;
                    if (on) { _sleepArmedSpot = null; _audio.CancelSleepTimer(); }
                    else { _sleepArmedSpot = (_currentSection, CurrentReadingSentence()); _audio.StartSleepTimer(m); }
                });
            }

            // Custom duration row with inline Slider + direct TextBox (zero -/+ buttons)
            cardStack.Children.Add(Hairline());
            bool isCustom = isTimed && !SleepPresets.Contains(activeMinutes);
            if (isCustom) _sleepCustomMinutes = RestReminderClock.ClampMinutes(activeMinutes);
            string? customDet = isCustom
                ? string.Format(L10n.Tr("{0} 分钟 · 还剩 {1} 分", "{0} min · {1}m left"), activeMinutes, Math.Max(1, (int)Math.Ceiling(_audio.SleepSecondsRemaining / 60.0)))
                : null;

            var customHead = new Grid { ColumnSpacing = 8 };
            customHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            customHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            customHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            customHead.Children.Add(new TextBlock
            {
                Text = L10n.T("自定义"),
                FontSize = 12.5,
                FontWeight = isCustom ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = isCustom ? accent : fg1,
                VerticalAlignment = VerticalAlignment.Center,
            });
            if (customDet is not null)
            {
                var cDet = L10n.Skip(new TextBlock { Text = customDet, FontSize = 11.5, Foreground = accent, VerticalAlignment = VerticalAlignment.Center });
                Grid.SetColumn(cDet, 1);
                customHead.Children.Add(cDet);
            }
            var customRight = isCustom
                ? YYIcons.Make("checkmark", 13, accent)
                : YYIcons.Make(_sleepCustomExpanded ? "chevron-up" : "chevron-down", 11, fg3);
            customRight.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(customRight, 2);
            customHead.Children.Add(customRight);

            var customRowBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                MinHeight = 38,
                Padding = new Thickness(12, 0, 12, 0),
                CornerRadius = new CornerRadius(0),
                BorderThickness = new Thickness(0),
                Background = isCustom ? accentSoft : new SolidColorBrush(Colors.Transparent),
                UseSystemFocusVisuals = false,
                Content = customHead,
            };
            customRowBtn.Click += (_, _) => { _sleepCustomExpanded = !_sleepCustomExpanded; refresh(); };
            cardStack.Children.Add(customRowBtn);

            if (_sleepCustomExpanded)
            {
                var customBody = new StackPanel
                {
                    Spacing = 6,
                    Padding = new Thickness(12, 8, 12, 10),
                    Background = ThemeHelper.Brush(p.Card),
                };
                var topLine = new Grid();
                topLine.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                topLine.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                topLine.Children.Add(new TextBlock { Text = L10n.T("拖动滑条或直接输入"), FontSize = 11.5, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center });

                var inputRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                var sleepBox = CreateMinuteInputBox(_sleepCustomMinutes, dark, accent, p, m =>
                {
                    _sleepCustomMinutes = m;
                    _sleepArmedSpot = (_currentSection, CurrentReadingSentence());
                    _sleepStopAtPageEnd = false;
                    _sleepEndPageTarget = -1;
                    _audio.StartSleepTimer(m);
                    ApplyPaperAndChrome();
                    RefreshTimerChrome();
                    refresh();
                });
                inputRow.Children.Add(sleepBox);
                inputRow.Children.Add(new TextBlock { Text = L10n.T("分钟"), FontSize = 11.5, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center });
                Grid.SetColumn(inputRow, 1);
                topLine.Children.Add(inputRow);
                customBody.Children.Add(topLine);

                var sleepSlider = new Slider
                {
                    Minimum = 5,
                    Maximum = 120,
                    StepFrequency = 5,
                    Value = Math.Clamp(_sleepCustomMinutes, 5, 120),
                    IsThumbToolTipEnabled = false,
                };
                sleepSlider.ValueChanged += (_, args) =>
                {
                    int stepped = Math.Clamp((int)Math.Round(args.NewValue / 5.0) * 5, 5, 120);
                    _sleepCustomMinutes = stepped;
                    sleepBox.Text = stepped.ToString();
                    _sleepArmedSpot = (_currentSection, CurrentReadingSentence());
                    _sleepStopAtPageEnd = false;
                    _sleepEndPageTarget = -1;
                    _audio.StartSleepTimer(stepped);
                    ApplyPaperAndChrome();
                    RefreshTimerChrome();
                };
                sleepSlider.PointerCaptureLost += (_, _) => refresh();
                customBody.Children.Add(sleepSlider);
                customBody.Children.Add(BuildScaleMarks(fg3, L10n.Tr("5 分", "5m"), L10n.Tr("45 分", "45m"), L10n.Tr("90 分", "90m"), L10n.Tr("120 分", "120m")));

                cardStack.Children.Add(new Border
                {
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0, 1, 0, 0),
                    Child = customBody,
                });
            }

            root.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = cardStack,
            });

            var foot = new Grid { Padding = new Thickness(2, 0, 2, 0) };
            foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            foot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            foot.Children.Add(new TextBlock { Text = L10n.T("停止时自动添加书签"), FontSize = 11, Foreground = fg3, VerticalAlignment = VerticalAlignment.Center });
            if (isTimed)
            {
                var extBtn = new Button
                {
                    Content = L10n.T("+10 分钟"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = accent,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(4, 0, 0, 0),
                };
                extBtn.Click += (_, _) =>
                {
                    _audio.ExtendSleep(10);
                    ApplyPaperAndChrome();
                    RefreshTimerChrome();
                    refresh();
                };
                Grid.SetColumn(extBtn, 1);
                foot.Children.Add(extBtn);
            }
            root.Children.Add(foot);
        }
        else
        {
            var clock = RestReminderService.Shared.Clock;
            bool pausedBySleep = clock.IsPausedBySleep(IsAnySleepArmed);
            string subText = !clock.Enabled
                ? L10n.Tr("阅读时按时轻柔提醒休息", "Gentle eye-break reminders while reading")
                : pausedBySleep
                    ? L10n.Tr("睡眠定时中 · 已自动暂缓提醒", "Sleep timer active · Paused automatically")
                    : string.Format(L10n.Tr("本次已读 {0} 分 · 约 {1} 分后提醒", "Read {0}m · Reminder in ~{1}m"), clock.ElapsedMinutes, clock.RemainingMinutesCeil);

            // Master Toggle Card + 2px progress line
            var masterStack = new StackPanel();
            var masterRow = new Grid { ColumnSpacing = 10, Padding = new Thickness(12, 10, 10, 10) };
            masterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            masterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var masterTexts = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            masterTexts.Children.Add(L10n.Skip(new TextBlock { Text = L10n.Tr("定时提醒休息", "Rest reminder"), FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = fg1 }));
            var subRow = new Grid { ColumnSpacing = 5, MinHeight = 20, HorizontalAlignment = HorizontalAlignment.Left };
            subRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            subRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            subRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = subText,
                FontSize = 11,
                Foreground = fg2,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            }));
            if (clock.Enabled && !pausedBySleep && clock.ElapsedMinutes > 0)
            {
                string resetLabel = L10n.Tr("重新计时", "Reset timer");
                var resetBtn = new Button
                {
                    Content = YYIcons.Make("refresh", 10, fg2),
                    Width = 20,
                    Height = 20,
                    MinWidth = 20,
                    MinHeight = 20,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    VerticalAlignment = VerticalAlignment.Center,
                    HorizontalContentAlignment = HorizontalAlignment.Center,
                    VerticalContentAlignment = VerticalAlignment.Center,
                    UseSystemFocusVisuals = false,
                };
                ToolTipService.SetToolTip(resetBtn, resetLabel);
                AutomationProperties.SetName(resetBtn, resetLabel);
                resetBtn.Click += (_, _) =>
                {
                    RestReminderService.Shared.ResetTimer();
                    refresh();
                };
                Grid.SetColumn(resetBtn, 1);
                subRow.Children.Add(resetBtn);
            }
            masterTexts.Children.Add(subRow);
            masterRow.Children.Add(masterTexts);
            var masterSw = new ToggleSwitch { IsOn = clock.Enabled, MinWidth = 0, OnContent = null, OffContent = null };
            masterSw.Toggled += (_, _) =>
            {
                RestReminderService.Shared.SetEnabled(masterSw.IsOn);
                refresh();
            };
            Grid.SetColumn(masterSw, 1);
            masterRow.Children.Add(masterSw);
            masterStack.Children.Add(masterRow);

            var progTrack = new Grid { Height = 2, Background = ThemeHelper.Brush(p.Line) };
            progTrack.Children.Add(new Border
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                Width = 280.0 * clock.Progress,
                Background = fill,
                Opacity = clock.Enabled && !pausedBySleep ? 1.0 : 0.25,
            });
            masterStack.Children.Add(progTrack);

            root.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = masterStack,
            });

            // Controls body (dimmed & disabled when off)
            var bodyStack = new StackPanel
            {
                Spacing = 10,
                Opacity = clock.Enabled ? 1.0 : 0.45,
                IsHitTestVisible = clock.Enabled,
            };

            // Interval Card: Presets + Slider + Editable Input
            var intervalCard = new StackPanel { Spacing = 9, Padding = new Thickness(12, 10, 12, 10) };
            var intHead = new Grid();
            intHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            intHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            intHead.Children.Add(L10n.Skip(new TextBlock { Text = L10n.Tr("每隔多久提醒", "Remind every"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center }));

            var intInputRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            intInputRow.Children.Add(L10n.Skip(new TextBlock { Text = L10n.Tr("每", "Every"), FontSize = 11.5, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center }));
            var restBox = CreateMinuteInputBox(clock.IntervalMinutes, dark, accent, p, m =>
            {
                RestReminderService.Shared.SetIntervalMinutes(m);
                refresh();
            });
            intInputRow.Children.Add(restBox);
            intInputRow.Children.Add(L10n.Skip(new TextBlock { Text = L10n.Tr("分钟", "min"), FontSize = 11.5, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center }));
            Grid.SetColumn(intInputRow, 1);
            intHead.Children.Add(intInputRow);
            intervalCard.Children.Add(intHead);

            var presetTrackBg = new SolidColorBrush(dark ? Color.FromArgb(72, 0, 0, 0) : Color.FromArgb(15, 42, 43, 46));
            var presetPillBg = dark ? ThemeHelper.Brush(Color.FromArgb(255, 56, 57, 61)) : ThemeHelper.Brush(p.Card);
            var presetPillRing = new SolidColorBrush(dark ? Color.FromArgb(20, 255, 255, 255) : Color.FromArgb(14, 0, 0, 0));
            var presetGrid = new Grid { ColumnSpacing = 2 };
            for (int i = 0; i < RestReminderClock.Presets.Length; i++)
            {
                presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int m = RestReminderClock.Presets[i];
                bool sel = clock.IntervalMinutes == m;
                var chip = new Button
                {
                    Content = L10n.Skip(new TextBlock
                    {
                        Text = string.Format(L10n.Tr("{0} 分", "{0}m"), m),
                        FontSize = 12,
                        FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = sel ? fg1 : fg2,
                    }),
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Center,
                    Height = 28,
                    MinHeight = 28,
                    MinWidth = 0,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(4),
                    Background = sel ? presetPillBg : new SolidColorBrush(Colors.Transparent),
                    BorderBrush = sel ? presetPillRing : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(sel ? 1 : 0),
                    UseSystemFocusVisuals = false,
                };
                if (sel)
                {
                    chip.Resources["ButtonBackgroundPointerOver"] = presetPillBg;
                    chip.Resources["ButtonBackgroundPressed"] = presetPillBg;
                    chip.Resources["ButtonBorderBrushPointerOver"] = presetPillRing;
                    chip.Resources["ButtonBorderBrushPressed"] = presetPillRing;
                }
                chip.Click += (_, _) =>
                {
                    RestReminderService.Shared.SetIntervalMinutes(m);
                    refresh();
                };
                Grid.SetColumn(chip, i);
                presetGrid.Children.Add(chip);
            }
            intervalCard.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(2),
                Background = presetTrackBg,
                Child = presetGrid,
            });

            var restSlider = new Slider
            {
                Minimum = RestReminderClock.SliderMinMinutes,
                Maximum = RestReminderClock.SliderMaxMinutes,
                StepFrequency = RestReminderClock.SliderStep,
                Value = Math.Clamp(clock.IntervalMinutes, RestReminderClock.SliderMinMinutes, RestReminderClock.SliderMaxMinutes),
                IsThumbToolTipEnabled = false,
            };
            restSlider.ValueChanged += (_, args) =>
            {
                int stepped = Math.Clamp(
                    (int)Math.Round(args.NewValue / RestReminderClock.SliderStep) * RestReminderClock.SliderStep,
                    RestReminderClock.SliderMinMinutes,
                    RestReminderClock.SliderMaxMinutes);
                restBox.Text = stepped.ToString();
                RestReminderService.Shared.SetIntervalMinutes(stepped);
            };
            restSlider.PointerCaptureLost += (_, _) => refresh();
            intervalCard.Children.Add(restSlider);
            intervalCard.Children.Add(BuildScaleMarks(fg3, L10n.Tr("10 分", "10m"), L10n.Tr("45 分", "45m"), L10n.Tr("90 分", "90m"), L10n.Tr("120 分", "120m")));

            bodyStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = intervalCard,
            });

            // 2 Quiet Toggles
            var optStack = new StackPanel();
            Grid OptRow(string zhTitle, string enTitle, bool isOn, Action<bool> onChanged)
            {
                var g = new Grid { ColumnSpacing = 8, Padding = new Thickness(12, 4, 10, 4), MinHeight = 38 };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                g.Children.Add(L10n.Skip(new TextBlock { Text = L10n.Tr(zhTitle, enTitle), FontSize = 12.5, Foreground = fg1, VerticalAlignment = VerticalAlignment.Center }));
                var sw = new ToggleSwitch { IsOn = isOn, MinWidth = 0, OnContent = null, OffContent = null };
                sw.Toggled += (_, _) => onChanged(sw.IsOn);
                Grid.SetColumn(sw, 1);
                g.Children.Add(sw);
                return g;
            }
            optStack.Children.Add(OptRow("睡眠定时期间暂不提醒", "Skip during sleep timer", clock.SkipDuringSleep, on =>
            {
                RestReminderService.Shared.SetSkipDuringSleep(on);
                refresh();
            }));
            optStack.Children.Add(Hairline());
            optStack.Children.Add(OptRow("提醒时暂停听书", "Pause listening on reminder", clock.PauseAudioOnRemind, on =>
            {
                RestReminderService.Shared.SetPauseAudio(on);
            }));

            bodyStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = optStack,
            });

            bodyStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.Tr("离开应用或长时间未翻页时自动暂停计时", "Pauses automatically when idle or in background"),
                FontSize = 11,
                Foreground = fg3,
                Margin = new Thickness(2, 0, 2, 0),
            }));

            root.Children.Add(bodyStack);
        }

        return new ScrollViewer
        {
            MaxHeight = 560,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = root,
        };
    }

    private static TextBox CreateMinuteInputBox(
        int initialMinutes,
        bool dark,
        SolidColorBrush accent,
        YYPalette p,
        Action<int> onCommit)
    {
        var box = new TextBox
        {
            Text = initialMinutes.ToString(),
            Width = 48,
            MinWidth = 48,
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(4, 2, 4, 2),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = accent,
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6),
            TextAlignment = TextAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            MaxLength = 3,
        };
        int committed = initialMinutes;
        void Commit(bool force)
        {
            string digits = new(box.Text.Where(char.IsDigit).ToArray());
            int parsed = int.TryParse(digits, out int val) ? val : committed;
            int clamped = RestReminderClock.ClampMinutes(parsed);
            box.Text = clamped.ToString();
            if (!force && clamped == committed) return;
            committed = clamped;
            onCommit(clamped);
        }
        box.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                Commit(force: true);
            }
        };
        box.LostFocus += (_, _) => Commit(force: false);
        return box;
    }

    private static Grid BuildScaleMarks(SolidColorBrush fg, params string[] labels)
    {
        var g = new Grid { Margin = new Thickness(2, -2, 2, 0) };
        for (int i = 0; i < labels.Length; i++)
        {
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var tb = L10n.Skip(new TextBlock
            {
                Text = L10n.T(labels[i]),
                FontSize = 10,
                Foreground = fg,
                HorizontalAlignment = i == 0 ? HorizontalAlignment.Left
                    : i == labels.Length - 1 ? HorizontalAlignment.Right
                    : HorizontalAlignment.Center,
            });
            Grid.SetColumn(tb, i);
            g.Children.Add(tb);
        }
        return g;
    }
}
