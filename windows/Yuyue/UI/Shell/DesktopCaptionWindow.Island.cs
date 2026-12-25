using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics;
using Windows.UI;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.UI.Shell;

/// <summary>
/// Pure-baseline top-docked Notch / Dynamic Island mode for <see cref="DesktopCaptionWindow"/>:
/// compact ears / live sweeping lyric chin, hover-expand or click-expand into the baseline `.la` card,
/// maximize-window dodge (auto-shrinks to a slim top bar when a maximized app is underneath),
/// clean clickable sentence tick bar / segmented audiobook bar (zero highlight button/dots),
/// and inline 1-tap speed preset strip + mouse-wheel speed stepping.
/// </summary>
public sealed partial class DesktopCaptionWindow
{
    private const uint MONITOR_DEFAULTTONEAREST = 2;

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsZoomed(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

    private CaptionPresentationMode? _builtPresentationMode;
    private bool? _builtIslandExpanded;
    private bool? _builtIslandSpeedStripOpen;
    private bool? _builtIslandSettingsOpen;
    private CaptionIslandCompactMode? _builtIslandCompact;
    private bool? _builtIslandDodged;

    private bool _islandExpanded;
    private bool _islandSpeedStripOpen;
    private bool _islandSettingsOpen;
    private bool _islandMaxDodged;
    private DispatcherTimer? _islandHoverEnterTimer;
    private DispatcherTimer? _islandHoverLeaveTimer;
    private DispatcherTimer? _islandEqTimer;
    private int _islandEqPhase;

    private TextBlock? _islandHeaderTitle;
    private TextBlock? _islandMetaText;
    private TextBlock? _islandLyricText;
    private TextBlock? _islandSubText;
    private readonly List<Border> _islandEqBars = [];
    private Grid? _islandTickHost;

    private bool IsIslandMode => _service.PresentationMode == CaptionPresentationMode.Island;

    private BackdropPalette ResolveIslandBackdrop()
    {
        var basePal = ResolveBackdrop(hovered: _islandExpanded || HasOpenPopover);
        if (_service.Backdrop == CaptionBackdropPreset.Frost && !IsDarkTheme && _service.IslandShape == CaptionIslandShape.Notch)
        {
            byte a = (byte)Math.Round(Math.Clamp(_service.BackdropOpacity, 0.88, 0.96) * 255.0);
            return new BackdropPalette(
                DarkSurface: true,
                Fill: Color.FromArgb(a, 14, 17, 15),
                Border: Color.FromArgb(46, 255, 255, 255),
                Ink: Color.FromArgb(255, 241, 240, 232),
                Muted: Color.FromArgb(168, 226, 232, 224),
                Pill: Color.FromArgb(34, 255, 255, 255),
                Hairline: Color.FromArgb(40, 255, 255, 255),
                Accent: Color.FromArgb(255, 159, 211, 174));
        }
        if (basePal.DarkSurface && _service.Backdrop is CaptionBackdropPreset.Pine or CaptionBackdropPreset.Obsidian or CaptionBackdropPreset.Frost)
        {
            return basePal with { Accent = Color.FromArgb(255, 159, 211, 174) };
        }
        return basePal;
    }

    private Color IslandAccent(BackdropPalette pal)
    {
        string custom = (_service.Settings.AccentHex ?? "").Trim();
        if (!string.IsNullOrEmpty(custom) && DesktopCaptionService.IsValidHexColor(custom))
            return DesktopCaptionService.ParseHexColor(custom, pal.Accent);
        return pal.Accent;
    }

    private string ResolvedIslandSubLine(CaptionLiveLine live)
    {
        if (_service.Settings.Rows < 2) return "";
        return _service.Settings.SubMode switch
        {
            CaptionSubMode.Translation => live.Translation,
            CaptionSubMode.NextLine => live.NextText,
            CaptionSubMode.Meta => string.Join(" · ", new[] { live.BookTitle, live.ChapterTitle }.Where(s => !string.IsNullOrWhiteSpace(s))),
            _ => !string.IsNullOrWhiteSpace(live.Translation) ? live.Translation : live.NextText,
        };
    }

    private bool IslandHasSubLine =>
        _service.IsSessionActive && !string.IsNullOrWhiteSpace(ResolvedIslandSubLine(_service.DisplayLine));

    private void HandleIslandPointerEntered()
    {
        if (!IsIslandMode || _service.Locked) return;
        _islandHoverLeaveTimer?.Stop();
        if (_islandMaxDodged)
        {
            _islandMaxDodged = false;
            RebuildIslandAndSync();
        }
        if (_service.IslandHoverExpand && !_islandExpanded)
        {
            _islandHoverEnterTimer ??= CreateOneShotTimer(150, () =>
            {
                if (_hovered && IsIslandMode && !_service.Locked)
                    SetIslandExpanded(true);
            });
            _islandHoverEnterTimer.Stop();
            _islandHoverEnterTimer.Start();
        }
    }

    private void HandleIslandPointerExited()
    {
        if (!IsIslandMode) return;
        _islandHoverEnterTimer?.Stop();
        if (!_islandExpanded || HasOpenPopover || _islandSettingsOpen) return;
        _islandHoverLeaveTimer ??= CreateOneShotTimer(260, () =>
        {
            if (!_hovered && !HasOpenPopover && !_islandSettingsOpen && IsIslandMode)
                SetIslandExpanded(false);
        });
        _islandHoverLeaveTimer.Stop();
        _islandHoverLeaveTimer.Start();
    }

    private DispatcherTimer CreateOneShotTimer(int delayMs, Action callback)
    {
        var t = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(delayMs) };
        t.Tick += (sender, _) =>
        {
            ((DispatcherTimer)sender!).Stop();
            if (!_closed) callback();
        };
        return t;
    }

    private void SetIslandExpanded(bool expanded)
    {
        if (!expanded)
        {
            _islandSpeedStripOpen = false;
            _islandSettingsOpen = false;
        }
        if (_islandExpanded == expanded) return;
        _islandExpanded = expanded;
        RebuildIslandAndSync();
    }

    private void ToggleIslandSpeedStrip()
    {
        if (!_islandExpanded) _islandExpanded = true;
        _islandSettingsOpen = false;
        _islandSpeedStripOpen = !_islandSpeedStripOpen;
        RebuildIslandAndSync();
    }

    private void ToggleIslandSettings()
    {
        if (!_islandExpanded) _islandExpanded = true;
        _islandSpeedStripOpen = false;
        _islandSettingsOpen = !_islandSettingsOpen;
        RebuildIslandAndSync();
    }

    private void RebuildIslandAndSync()
    {
        if (_closed) return;
        RebuildCardLayout(DesktopCaptionService.GetStyleMeta(_service.Settings.Style).IsVertical);
        RefreshCardChrome();
        SyncGeometry(snap: false);
    }

    private void PollIslandMaximizeDodge()
    {
        if (!IsIslandMode || !_service.IslandMaxDodge || _islandExpanded || HasOpenPopover || _hovered)
        {
            if (_islandMaxDodged)
            {
                _islandMaxDodged = false;
                RebuildIslandAndSync();
            }
            return;
        }
        try
        {
            IntPtr myHwnd = _hwnd != IntPtr.Zero ? _hwnd : WindowNative.GetWindowHandle(this);
            IntPtr fg = GetForegroundWindow();
            bool shouldDodge = fg != IntPtr.Zero
                && fg != myHwnd
                && IsZoomed(fg)
                && MonitorFromWindow(fg, MONITOR_DEFAULTTONEAREST) == MonitorFromWindow(myHwnd, MONITOR_DEFAULTTONEAREST);
            if (_islandMaxDodged != shouldDodge)
            {
                _islandMaxDodged = shouldDodge;
                RebuildIslandAndSync();
            }
        }
        catch { }
    }

    private (double Width, double Height) IslandDimensions()
    {
        bool isIdle = !_service.IsSessionActive;
        if (_islandExpanded)
        {
            if (_islandSettingsOpen) return (448.0, 260.0);
            if (isIdle) return (444.0, 140.0);
            double h = (IslandHasSubLine ? 250.0 : 220.0) + (_islandSpeedStripOpen ? 40.0 : 0.0);
            return (448.0, h);
        }
        if (_islandMaxDodged)
        {
            return (168.0, 12.0);
        }
        if (isIdle || _service.IslandCompact == CaptionIslandCompactMode.Minimal)
        {
            return (220.0, 36.0);
        }
        return (376.0, 72.0);
    }

    private void SyncIslandGeometry(double scale)
    {
        if (AppWindow is null) return;
        var display = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary);
        var bounds = _service.IslandShape == CaptionIslandShape.Notch ? display.OuterBounds : display.WorkArea;
        var (wDip, hDip) = IslandDimensions();
        int wPx = Math.Max(48, (int)Math.Round(wDip * scale));
        int hPx = Math.Max(10, (int)Math.Round(hDip * scale));
        int xPx = bounds.X + Math.Max(0, (bounds.Width - wPx) / 2);
        int yPx = _service.IslandShape == CaptionIslandShape.Notch
            ? bounds.Y
            : bounds.Y + (int)Math.Round(8 * scale);

        AppWindow.MoveAndResize(new RectInt32(xPx, yPx, wPx, hPx));
    }

    private void BuildIslandLayout(bool isIdle)
    {
        _islandHeaderTitle = null;
        _islandMetaText = null;
        _islandLyricText = null;
        _islandSubText = null;
        _islandTickHost = null;
        _islandEqBars.Clear();
        _islandEqTimer?.Stop();

        _coverFront = null;
        _coverBack = null;
        _coverImage = null;
        _coverFallbackTitle = null;
        _coverFallbackAuthor = null;
        _coverSurface = null;
        _coverInsetFrame = null;
        _kickerText = null;
        _timeText = null;
        _progressFill = null;
        _playBtn = null;
        _prevBtn = null;
        _nextBtn = null;
        _speedBtn = null;
        _cornerActions = null;

        var pal = ResolveIslandBackdrop();
        var accent = IslandAccent(pal);
        var live = _service.DisplayLine;

        // Maximize-dodged slim non-intrusive bar at top center
        if (_islandMaxDodged && !_islandExpanded)
        {
            _cardBody.Padding = new Thickness(12, 0, 12, 0);
            var bar = new Border
            {
                Height = 4,
                Width = 56,
                CornerRadius = new CornerRadius(2),
                Background = new SolidColorBrush(accent),
                Opacity = 0.72,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
            _cardBody.Children.Add(bar);
            return;
        }

        // Compact Ears / Live Lyric Chin
        if (!_islandExpanded)
        {
            _cardBody.Padding = new Thickness(14, 5, 14, 5);
            _cardBody.RowDefinitions.Add(new RowDefinition { Height = new GridLength(26) });
            bool showChin = !isIdle && _service.IslandCompact == CaptionIslandCompactMode.Lyrics;
            if (showChin)
                _cardBody.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var earRow = new Grid { ColumnSpacing = 8 };
            earRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            earRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            earRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            earRow.Tapped += (_, e) => { e.Handled = true; SetIslandExpanded(true); };

            if (isIdle)
            {
                earRow.Children.Add(new TextBlock
                {
                    Text = L10n.T("语阅伴听"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(pal.Ink),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var pickLbl = new TextBlock
                {
                    Text = L10n.T("选书"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(accent),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(pickLbl, 2);
                earRow.Children.Add(pickLbl);
            }
            else
            {
                var leftWing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
                leftWing.Children.Add(BuildIslandCover(live.IsUnpairedAudiobook ? 18 : 14, live.IsUnpairedAudiobook ? 18 : 20, live.IsUnpairedAudiobook, pal.DarkSurface));
                if (!showChin)
                {
                    leftWing.Children.Add(new TextBlock
                    {
                        Text = string.IsNullOrEmpty(live.BookTitle) ? L10n.T("语阅") : live.BookTitle,
                        FontSize = 11,
                        FontWeight = FontWeights.Medium,
                        Foreground = new SolidColorBrush(pal.Ink),
                        VerticalAlignment = VerticalAlignment.Center,
                        MaxWidth = 116,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    });
                }
                earRow.Children.Add(leftWing);

                var rightWing = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                if (showChin)
                {
                    rightWing.Children.Add(new TextBlock
                    {
                        Text = DesktopCaptionService.RateLabel(_service.PlaybackRate),
                        FontSize = 10,
                        Foreground = new SolidColorBrush(pal.Muted),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                }
                rightWing.Children.Add(BuildIslandEqualizer(accent, maxHeight: 11));
                Grid.SetColumn(rightWing, 2);
                earRow.Children.Add(rightWing);
            }
            _cardBody.Children.Add(earRow);

            if (showChin)
            {
                _islandLyricText = new TextBlock
                {
                    FontSize = 13.5,
                    FontFamily = new FontFamily("Noto Serif SC, SimSun, Georgia, Segoe UI"),
                    Foreground = new SolidColorBrush(pal.Ink),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    TextAlignment = TextAlignment.Center,
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                };
                _islandLyricText.Tapped += (_, e) => { e.Handled = true; SetIslandExpanded(true); };
                Grid.SetRow(_islandLyricText, 1);
                _cardBody.Children.Add(_islandLyricText);
            }
            return;
        }

        // Expanded Pure-Baseline `.la` Card (NO highlight button, NO yellow dots)
        _cardBody.Padding = new Thickness(16, 8, 16, 10);
        _cardBody.RowDefinitions.Add(new RowDefinition { Height = new GridLength(28) });
        _cardBody.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Top strip: `换书` | spacer | `回书页` `切浮卡`
        var topStrip = new Grid { ColumnSpacing = 6 };
        topStrip.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topStrip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topStrip.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var switchBtn = new Button
        {
            Height = 22,
            MinHeight = 22,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(11),
            Background = new SolidColorBrush(pal.Pill),
            BorderThickness = new Thickness(0),
            Content = new TextBlock
            {
                Text = _islandSettingsOpen
                    ? $"‹ {L10n.T("返回伴听")}"
                    : (isIdle ? $"{L10n.T("选书听书")} ▾" : $"{L10n.T("换书")} ▾"),
                FontSize = 10.5,
                FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(pal.Ink),
            },
        };
        switchBtn.Click += (_, _) =>
        {
            if (_islandSettingsOpen) ToggleIslandSettings();
            else ToggleBookPicker();
        };
        topStrip.Children.Add(switchBtn);

        var topRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var jumpBtn = new Button
        {
            Height = 22,
            MinHeight = 22,
            Padding = new Thickness(6, 0, 6, 0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = isIdle ? L10n.T("书架") : L10n.T("回书页"), FontSize = 10.5, Foreground = new SolidColorBrush(pal.Muted) },
        };
        jumpBtn.Click += (_, _) => _service.TriggerJumpToSource();
        topRight.Children.Add(jumpBtn);

        var toCardBtn = new Button
        {
            Height = 22,
            MinHeight = 22,
            Padding = new Thickness(6, 0, 6, 0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = L10n.T("切浮卡"), FontSize = 10.5, Foreground = new SolidColorBrush(pal.Muted) },
        };
        toCardBtn.Click += (_, _) =>
        {
            _islandExpanded = false;
            _islandSpeedStripOpen = false;
            _service.SetPresentationMode(CaptionPresentationMode.Card);
        };
        topRight.Children.Add(toCardBtn);
        Grid.SetColumn(topRight, 2);
        topStrip.Children.Add(topRight);
        _cardBody.Children.Add(topStrip);

        if (_islandSettingsOpen)
        {
            var settingsPanel = BuildIslandQuickSettings(pal, accent);
            Grid.SetRow(settingsPanel, 1);
            _cardBody.Children.Add(settingsPanel);
            return;
        }

        if (isIdle)
        {
            var idleRow = new Grid { ColumnSpacing = 12, VerticalAlignment = VerticalAlignment.Center };
            idleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            idleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var copy = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            copy.Children.Add(new TextBlock
            {
                Text = _service.HasPlayableBooks ? L10n.T("暂未朗读") : L10n.T("书架还没有可朗读的书"),
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(pal.Ink),
            });
            copy.Children.Add(new TextBlock
            {
                Text = L10n.T("选一本书，直接在灵动岛伴听"),
                FontSize = 11.5,
                Foreground = new SolidColorBrush(pal.Muted),
            });
            idleRow.Children.Add(copy);

            var ctaBtn = new Button
            {
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(12, 0, 12, 0),
                CornerRadius = new CornerRadius(15),
                Background = new SolidColorBrush(Color.FromArgb(42, accent.R, accent.G, accent.B)),
                BorderBrush = new SolidColorBrush(accent),
                BorderThickness = new Thickness(0.8),
                Content = new TextBlock
                {
                    Text = _service.HasPlayableBooks ? L10n.T("选书听书") : L10n.T("打开书架"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = new SolidColorBrush(pal.Ink),
                },
            };
            ctaBtn.Click += (_, _) => { if (_service.HasPlayableBooks) ToggleBookPicker(); else _service.TriggerJumpToSource(); };
            Grid.SetColumn(ctaBtn, 1);
            idleRow.Children.Add(ctaBtn);
            Grid.SetRow(idleRow, 1);
            _cardBody.Children.Add(idleRow);
            return;
        }

        // Active `.la` body
        var body = new StackPanel { Spacing = 0 };

        // Row 1: 2:3 Portrait Cover + Book/Chapter + Meta + 4-bar Equalizer
        var r1 = new Grid { ColumnSpacing = 11, Margin = new Thickness(0, 6, 0, 0) };
        r1.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        r1.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        r1.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        r1.Children.Add(BuildIslandCover(live.IsUnpairedAudiobook ? 38 : 30, live.IsUnpairedAudiobook ? 38 : 44, live.IsUnpairedAudiobook, pal.DarkSurface));

        var infoCol = new StackPanel { Spacing = 2.5, VerticalAlignment = VerticalAlignment.Center };
        _islandHeaderTitle = new TextBlock
        {
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(pal.Ink),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        _islandMetaText = new TextBlock
        {
            FontSize = 10.5,
            Foreground = new SolidColorBrush(pal.Muted),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        infoCol.Children.Add(_islandHeaderTitle);
        infoCol.Children.Add(_islandMetaText);
        Grid.SetColumn(infoCol, 1);
        r1.Children.Add(infoCol);

        var eq = BuildIslandEqualizer(accent, maxHeight: 13);
        Grid.SetColumn(eq, 2);
        r1.Children.Add(eq);
        body.Children.Add(r1);

        // Row 2: Live Token-Sweeping Serif Lyrics + Optional Sub-Line
        _islandLyricText = new TextBlock
        {
            Margin = new Thickness(0, 10, 0, 0),
            FontSize = 15,
            FontFamily = new FontFamily("Noto Serif SC, SimSun, Georgia, Segoe UI"),
            Foreground = new SolidColorBrush(pal.Ink),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MinHeight = 42,
        };
        body.Children.Add(_islandLyricText);

        if (IslandHasSubLine)
        {
            _islandSubText = new TextBlock
            {
                Margin = new Thickness(0, 4, 0, 2),
                FontSize = 11.5,
                Foreground = new SolidColorBrush(pal.Muted),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
            body.Children.Add(_islandSubText);
        }

        // Row 3: Pure-Baseline Horizontal Sentence Tick Bar (`.la .tk2`) OR Audiobook Segmented Chapter Bar
        _islandTickHost = new Grid { Height = 18, Margin = new Thickness(0, 8, 0, 0) };
        body.Children.Add(_islandTickHost);

        // Inline 1-Tap Speed Preset Strip (`−` · 0.8×..3.0× · `+`)
        if (_islandSpeedStripOpen)
        {
            body.Children.Add(BuildIslandSpeedStrip(pal, accent));
        }

        // Row 4: Speed Pill (left) · Centered Prev / Play-Pause / Next · Settings & Close (right) — NO 划线 button
        var ctl = new Grid { Height = 36, Margin = new Thickness(0, 8, 0, 0) };

        var transport = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        _prevBtn = MakeFlatIconBtn(
            YYIcons.Make("backward-end", 13, new SolidColorBrush(pal.Ink)),
            30,
            live.IsUnpairedAudiobook ? L10n.T("后退 15 秒") : L10n.T("上一句"),
            () => _service.TriggerSkipPrevious());
        _playBtn = MakePlayPillBtn(pal.Ink, pal.Pill, 34, 12.5);
        _nextBtn = MakeFlatIconBtn(
            YYIcons.Make("forward-end", 13, new SolidColorBrush(pal.Ink)),
            30,
            live.IsUnpairedAudiobook ? L10n.T("快进 30 秒") : L10n.T("下一句"),
            () => _service.TriggerSkipNext());
        transport.Children.Add(_prevBtn);
        transport.Children.Add(_playBtn);
        transport.Children.Add(_nextBtn);
        ctl.Children.Add(transport);

        // Left: Convenient speed pill (click → inline 1-tap preset bar, scroll wheel → instant step)
        var spdOpenBg = pal.DarkSurface ? Color.FromArgb(46, 255, 255, 255) : Color.FromArgb(240, 255, 255, 255);
        var spdOpenBorder = pal.DarkSurface ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(24, 0, 0, 0);
        var spdPill = new Button
        {
            Height = 25,
            MinHeight = 25,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(12.5),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Background = new SolidColorBrush(_islandSpeedStripOpen ? spdOpenBg : pal.Pill),
            BorderBrush = new SolidColorBrush(_islandSpeedStripOpen ? spdOpenBorder : pal.Border),
            BorderThickness = new Thickness(_islandSpeedStripOpen ? 0.6 : 0.75),
            Content = new TextBlock
            {
                Text = $"{DesktopCaptionService.RateLabel(_service.PlaybackRate)} {(_islandSpeedStripOpen ? "▾" : "▴")}",
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(pal.Ink),
            },
        };
        ToolTipService.SetToolTip(spdPill, L10n.T("点击展开快捷倍速条，或滚动滚轮直接调节倍速"));
        spdPill.Click += (_, _) => ToggleIslandSpeedStrip();
        spdPill.PointerWheelChanged += (_, e) =>
        {
            int delta = e.GetCurrentPoint(spdPill).Properties.MouseWheelDelta;
            if (delta != 0)
            {
                _service.StepRate(delta > 0 ? 1 : -1);
                e.Handled = true;
            }
        };
        _speedBtn = spdPill;
        ctl.Children.Add(spdPill);

        var rightBtns = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        rightBtns.Children.Add(MakeFlatIconBtn(YYIcons.Make("sliders", 12, new SolidColorBrush(_islandSettingsOpen ? accent : pal.Muted)), 26, L10n.T("灵动岛快捷设置"), ToggleIslandSettings));
        rightBtns.Children.Add(MakeFlatIconBtn(YYIcons.Make("xmark", 11, new SolidColorBrush(pal.Muted)), 24, L10n.T("隐藏灵动岛"), Close));
        ctl.Children.Add(rightBtns);

        body.Children.Add(ctl);
        Grid.SetRow(body, 1);
        _cardBody.Children.Add(body);
    }

    private StackPanel BuildIslandQuickSettings(BackdropPalette pal, Color accent)
    {
        var panel = new StackPanel { Spacing = 8, Margin = new Thickness(0, 6, 0, 0) };
        var trackColor = Color.FromArgb(pal.DarkSurface ? (byte)20 : (byte)14, pal.Ink.R, pal.Ink.G, pal.Ink.B);
        var activePillBg = pal.DarkSurface ? Color.FromArgb(44, 255, 255, 255) : Color.FromArgb(236, 255, 255, 255);
        var activePillBorder = pal.DarkSurface ? Color.FromArgb(36, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0);
        var ringColor = pal.DarkSurface ? accent : Color.FromArgb(148, pal.Ink.R, pal.Ink.G, pal.Ink.B);

        Button MakeSegItem(string text, bool active, Action onClick)
        {
            var btn = new Button
            {
                Height = 22,
                MinHeight = 22,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(active ? activePillBg : Colors.Transparent),
                BorderBrush = new SolidColorBrush(active ? activePillBorder : Colors.Transparent),
                BorderThickness = new Thickness(active ? 0.6 : 0),
                Content = new TextBlock
                {
                    Text = text,
                    FontSize = 10.5,
                    FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = new SolidColorBrush(active ? pal.Ink : pal.Muted),
                },
            };
            btn.Click += (_, _) => { onClick(); RebuildIslandAndSync(); };
            return btn;
        }

        Border MakeSegmentTrack(params Button[] items)
        {
            var inner = new Grid { ColumnSpacing = 2 };
            for (int i = 0; i < items.Length; i++)
            {
                inner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                Grid.SetColumn(items[i], i);
                inner.Children.Add(items[i]);
            }
            return new Border
            {
                Padding = new Thickness(2.5),
                CornerRadius = new CornerRadius(8),
                Background = new SolidColorBrush(trackColor),
                Child = inner,
            };
        }

        Grid MakeLabeledRow(string label, FrameworkElement control)
        {
            var g = new Grid { ColumnSpacing = 10 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(46) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(pal.Muted),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(control, 1);
            g.Children.Add(control);
            return g;
        }

        panel.Children.Add(MakeLabeledRow(
            L10n.T("形态"),
            MakeSegmentTrack(
                MakeSegItem(L10n.T("贴顶刘海"), _service.IslandShape == CaptionIslandShape.Notch, () => _service.SetIslandShape(CaptionIslandShape.Notch)),
                MakeSegItem(L10n.T("顶置胶囊"), _service.IslandShape == CaptionIslandShape.Floating, () => _service.SetIslandShape(CaptionIslandShape.Floating)))));

        panel.Children.Add(MakeLabeledRow(
            L10n.T("收起态"),
            MakeSegmentTrack(
                MakeSegItem(L10n.T("常驻书词檐"), _service.IslandCompact == CaptionIslandCompactMode.Lyrics, () => _service.SetIslandCompact(CaptionIslandCompactMode.Lyrics)),
                MakeSegItem(L10n.T("极简耳翼"), _service.IslandCompact == CaptionIslandCompactMode.Minimal, () => _service.SetIslandCompact(CaptionIslandCompactMode.Minimal)))));

        // Row 3: 行数 + 悬停展开 / 最大化避让
        var behaviorRow = new Grid { ColumnSpacing = 8 };
        behaviorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(126) });
        behaviorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        behaviorRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        behaviorRow.Children.Add(MakeSegmentTrack(
            MakeSegItem(L10n.T("单行"), _service.Settings.Rows <= 1, () => _service.UpdateSettings(s => s with { Rows = 1 })),
            MakeSegItem(L10n.T("双行"), _service.Settings.Rows >= 2, () => _service.UpdateSettings(s => s with { Rows = 2 }))));

        Button MakeQuietToggle(string label, bool on, Action onToggle)
        {
            var dotFill = on ? (pal.DarkSurface ? accent : Color.FromArgb(215, 42, 43, 46)) : Color.FromArgb(64, pal.Ink.R, pal.Ink.G, pal.Ink.B);
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = new SolidColorBrush(dotFill) });
            sp.Children.Add(new TextBlock { Text = label, FontSize = 10.5, FontWeight = on ? FontWeights.Medium : FontWeights.Normal, Foreground = new SolidColorBrush(on ? pal.Ink : pal.Muted) });
            var btn = new Button
            {
                Height = 27,
                MinHeight = 27,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(8),
                Background = new SolidColorBrush(on ? activePillBg : trackColor),
                BorderBrush = new SolidColorBrush(on ? activePillBorder : Colors.Transparent),
                BorderThickness = new Thickness(on ? 0.6 : 0),
                Content = sp,
            };
            btn.Click += (_, _) => { onToggle(); RebuildIslandAndSync(); };
            return btn;
        }

        var hoverToggle = MakeQuietToggle(L10n.T("悬停展开"), _service.IslandHoverExpand, () => _service.SetIslandHoverExpand(!_service.IslandHoverExpand));
        Grid.SetColumn(hoverToggle, 1);
        behaviorRow.Children.Add(hoverToggle);
        var dodgeToggle = MakeQuietToggle(L10n.T("自动避让"), _service.IslandMaxDodge, () => _service.SetIslandMaxDodge(!_service.IslandMaxDodge));
        Grid.SetColumn(dodgeToggle, 2);
        behaviorRow.Children.Add(dodgeToggle);
        panel.Children.Add(MakeLabeledRow(L10n.T("行数"), behaviorRow));

        // Row 4: 材质 — visual color swatches (matching Yuyue editorial craft)
        (CaptionBackdropPreset Preset, string Name, Color Swatch)[] swatches =
        [
            (CaptionBackdropPreset.Frost, L10n.T("冰雾"), Color.FromArgb(255, 238, 241, 245)),
            (CaptionBackdropPreset.Obsidian, L10n.T("墨玻"), Color.FromArgb(255, 22, 24, 28)),
            (CaptionBackdropPreset.Paper, L10n.T("素笺"), Color.FromArgb(255, 245, 241, 232)),
            (CaptionBackdropPreset.Pine, L10n.T("松烟"), Color.FromArgb(255, 24, 42, 33)),
            (CaptionBackdropPreset.Indigo, L10n.T("暮靛"), Color.FromArgb(255, 24, 33, 52)),
        ];
        var swatchGrid = new Grid { ColumnSpacing = 6 };
        for (int i = 0; i < swatches.Length; i++)
        {
            var item = swatches[i];
            bool sel = _service.Backdrop == item.Preset;
            swatchGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var col = new StackPanel { Spacing = 3, HorizontalAlignment = HorizontalAlignment.Stretch };
            col.Children.Add(new Border
            {
                Height = 14,
                CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(item.Swatch),
                BorderBrush = new SolidColorBrush(Color.FromArgb(40, 0, 0, 0)),
                BorderThickness = new Thickness(0.5),
            });
            col.Children.Add(new TextBlock
            {
                Text = item.Name,
                FontSize = 9.5,
                FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = new SolidColorBrush(sel ? pal.Ink : pal.Muted),
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            var tile = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(5, 4, 5, 4),
                CornerRadius = new CornerRadius(8),
                Background = new SolidColorBrush(sel ? activePillBg : trackColor),
                BorderBrush = new SolidColorBrush(sel ? ringColor : Colors.Transparent),
                BorderThickness = new Thickness(sel ? 1.2 : 0),
                Content = col,
            };
            tile.Click += (_, _) => { _service.SetBackdrop(item.Preset); RebuildIslandAndSync(); };
            Grid.SetColumn(tile, i);
            swatchGrid.Children.Add(tile);
        }
        panel.Children.Add(MakeLabeledRow(L10n.T("材质"), swatchGrid));

        panel.Children.Add(new Border { Height = 0.6, Background = new SolidColorBrush(pal.Border), Margin = new Thickness(0, 2, 0, 0) });

        // Quiet ghost footer links
        var footer = new Grid();
        var toCard = new Button
        {
            Height = 24,
            MinHeight = 24,
            Padding = new Thickness(2, 0, 2, 0),
            HorizontalAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = L10n.T("切换为自由浮卡"), FontSize = 11, Foreground = new SolidColorBrush(pal.Muted) },
        };
        toCard.Click += (_, _) =>
        {
            _islandExpanded = false;
            _islandSettingsOpen = false;
            _service.SetPresentationMode(CaptionPresentationMode.Card);
        };
        footer.Children.Add(toCard);

        var openFull = new Button
        {
            Height = 24,
            MinHeight = 24,
            Padding = new Thickness(2, 0, 2, 0),
            HorizontalAlignment = HorizontalAlignment.Right,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = $"{L10n.T("完整设置")} ↗", FontSize = 11, FontWeight = FontWeights.Medium, Foreground = new SolidColorBrush(pal.Ink) },
        };
        openFull.Click += (_, _) =>
        {
            _islandSettingsOpen = false;
            _service.OnOpenSettings?.Invoke();
        };
        footer.Children.Add(openFull);
        panel.Children.Add(footer);
        return panel;
    }

    private Border BuildIslandSpeedStrip(BackdropPalette pal, Color accent)
    {
        var row = new Grid { ColumnSpacing = 2 };
        var presets = DesktopCaptionService.RatePresets;
        int totalCols = presets.Length + 2;
        for (int i = 0; i < totalCols; i++)
        {
            row.ColumnDefinitions.Add(new ColumnDefinition
            {
                Width = (i == 0 || i == totalCols - 1) ? new GridLength(24) : new GridLength(1, GridUnitType.Star),
            });
        }

        var trackBg = Color.FromArgb(pal.DarkSurface ? (byte)20 : (byte)14, pal.Ink.R, pal.Ink.G, pal.Ink.B);
        var activePillBg = pal.DarkSurface ? Color.FromArgb(46, 255, 255, 255) : Color.FromArgb(242, 255, 255, 255);
        var activePillBorder = pal.DarkSurface ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0);
        var inactiveInk = Color.FromArgb(pal.DarkSurface ? (byte)184 : (byte)168, pal.Ink.R, pal.Ink.G, pal.Ink.B);

        var minusBtn = new Button
        {
            Height = 24,
            MinHeight = 24,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = "−", FontSize = 12, Foreground = new SolidColorBrush(pal.Muted) },
        };
        ToolTipService.SetToolTip(minusBtn, L10n.T("减慢 0.1×"));
        minusBtn.Click += (_, _) => _service.NudgeRate(-0.1);
        row.Children.Add(minusBtn);

        double cur = _service.PlaybackRate;
        for (int i = 0; i < presets.Length; i++)
        {
            double rate = presets[i];
            bool selected = DesktopCaptionService.RateMatches(rate, cur);
            var chip = new Button
            {
                Height = 24,
                MinHeight = 24,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(selected ? activePillBg : Colors.Transparent),
                BorderBrush = new SolidColorBrush(selected ? activePillBorder : Colors.Transparent),
                BorderThickness = new Thickness(selected ? 0.6 : 0),
                Content = new TextBlock
                {
                    Text = DesktopCaptionService.RateLabel(rate),
                    FontSize = 10.5,
                    FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = new SolidColorBrush(selected ? pal.Ink : inactiveInk),
                },
            };
            chip.Click += (_, _) =>
            {
                _service.SetRate(rate);
                _islandSpeedStripOpen = false;
                RebuildIslandAndSync();
            };
            Grid.SetColumn(chip, i + 1);
            row.Children.Add(chip);
        }

        var plusBtn = new Button
        {
            Height = 24,
            MinHeight = 24,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Content = new TextBlock { Text = "+", FontSize = 12, Foreground = new SolidColorBrush(pal.Muted) },
        };
        ToolTipService.SetToolTip(plusBtn, L10n.T("加快 0.1×"));
        plusBtn.Click += (_, _) => _service.NudgeRate(0.1);
        Grid.SetColumn(plusBtn, totalCols - 1);
        row.Children.Add(plusBtn);

        return new Border
        {
            Margin = new Thickness(0, 7, 0, 0),
            Padding = new Thickness(3),
            CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(trackBg),
            BorderBrush = new SolidColorBrush(pal.Border),
            BorderThickness = new Thickness(0.6),
            Child = row,
        };
    }

    private Border BuildIslandCover(double width, double height, bool isSquareAudio, bool darkSurface)
    {
        var inner = new Grid();
        _coverFallbackTitle = new TextBlock
        {
            FontSize = width < 22 ? 6.5 : 9,
            FontWeight = FontWeights.Medium,
            FontFamily = new FontFamily("Noto Serif SC, SimSun, Georgia"),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
        };
        inner.Children.Add(_coverFallbackTitle);

        _coverImage = new Image { Stretch = Stretch.UniformToFill, Visibility = Visibility.Collapsed };
        inner.Children.Add(_coverImage);

        if (!isSquareAudio)
        {
            inner.Children.Add(new Border
            {
                Width = 0.8,
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(Math.Max(2.5, width * 0.14), 0, 0, 0),
                Background = new SolidColorBrush(Color.FromArgb(62, 0, 0, 0)),
                IsHitTestVisible = false,
            });
        }

        _coverSurface = new Border
        {
            Width = width,
            Height = height,
            CornerRadius = new CornerRadius(isSquareAudio ? 6 : 4),
            BorderThickness = new Thickness(0.6),
            BorderBrush = new SolidColorBrush(darkSurface ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(32, 0, 0, 0)),
            Child = inner,
        };
        return _coverSurface;
    }

    private StackPanel BuildIslandEqualizer(Color accent, double maxHeight)
    {
        var panel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
            Height = maxHeight,
        };
        for (int i = 0; i < 4; i++)
        {
            var bar = new Border
            {
                Width = 2.2,
                Height = maxHeight,
                CornerRadius = new CornerRadius(1.1),
                Background = new SolidColorBrush(accent),
                VerticalAlignment = VerticalAlignment.Center,
            };
            YYMotion.AnimateScaleY(bar, 0.35f, durationMs: 0, reduced: true, anchorY: 0.5f);
            _islandEqBars.Add(bar);
            panel.Children.Add(bar);
        }
        return panel;
    }

    private void UpdateIslandEqualizerBars()
    {
        if (_islandEqBars.Count == 0) return;
        bool reduced = YYMotion.IsReducedMotion();
        bool playing = _service.IsSessionActive && _service.IsPlaying && !reduced;
        double[] rest = [0.28, 0.42, 0.32, 0.24];
        for (int i = 0; i < _islandEqBars.Count; i++)
        {
            double frac = !playing
                ? rest[i % rest.Length]
                : 0.28 + 0.72 * ((Math.Sin(_islandEqPhase * 0.65 + i * 1.45) + 1.0) * 0.5);
            YYMotion.AnimateScaleY(_islandEqBars[i], (float)Math.Clamp(frac, 0.22, 1.0), durationMs: YYDuration.QuickMs, reduced: reduced, anchorY: 0.5f);
        }
    }

    private void RefreshIslandChrome()
    {
        if (!_service.IsSessionActive) return;
        var active = _service.DisplayLine;
        var pal = ResolveIslandBackdrop();
        var accent = IslandAccent(pal);
        string title = string.IsNullOrEmpty(active.BookTitle) ? L10n.T("语阅") : active.BookTitle;
        var tone = ClothToneForKey(title);

        if (_coverSurface is not null) _coverSurface.Background = new SolidColorBrush(tone.Surface);
        if (_coverFallbackTitle is not null)
        {
            _coverFallbackTitle.Foreground = new SolidColorBrush(tone.Ink);
            _coverFallbackTitle.Text = DesktopCaptionService.SafeFirstTextElements(title, 2);
        }

        string? coverPath = string.IsNullOrWhiteSpace(active.CoverPath) ? null : active.CoverPath;
        if (!string.Equals(coverPath, _loadedCoverPath, StringComparison.Ordinal))
        {
            _loadedCoverPath = coverPath;
            if (coverPath is not null && File.Exists(coverPath) && _coverImage is not null)
            {
                try
                {
                    _coverImage.Source = new BitmapImage { DecodePixelWidth = 140, UriSource = new Uri(coverPath) };
                    _coverImage.Visibility = Visibility.Visible;
                }
                catch
                {
                    _coverImage.Source = null;
                    _coverImage.Visibility = Visibility.Collapsed;
                }
            }
            else if (_coverImage is not null)
            {
                _coverImage.Source = null;
                _coverImage.Visibility = Visibility.Collapsed;
            }
        }
        else if (_coverImage is not null)
        {
            _coverImage.Visibility = _coverImage.Source is not null ? Visibility.Visible : Visibility.Collapsed;
        }

        if (_islandHeaderTitle is not null)
        {
            _islandHeaderTitle.Text = string.IsNullOrEmpty(active.ChapterTitle)
                ? title
                : $"{title} · {active.ChapterTitle}";
        }
        if (_islandMetaText is not null)
            _islandMetaText.Text = BuildIslandMetaLine(active);
        if (_islandSubText is not null)
            _islandSubText.Text = ResolvedIslandSubLine(active);

        UpdateIslandLyricSweep(_service.Progress);
        PopulateIslandProgressTicks(active, pal, accent);

        bool playing = _service.IsSessionActive && _service.IsPlaying;
        if (_playBtn is not null)
            _playBtn.Content = YYIcons.Make(playing ? "pause" : "play", 12.5, new SolidColorBrush(pal.Ink), filled: true);
        if (_speedBtn?.Content is TextBlock stb)
            stb.Text = $"{DesktopCaptionService.RateLabel(_service.PlaybackRate)} {(_islandSpeedStripOpen ? "▾" : "▴")}";

        UpdateIslandEqualizerBars();
        if (playing && _islandEqBars.Count > 0)
        {
            if (_islandEqTimer is null)
            {
                _islandEqTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(220) };
                _islandEqTimer.Tick += (_, _) =>
                {
                    if (_closed || !IsIslandMode || !_service.IsPlaying) { _islandEqTimer?.Stop(); return; }
                    _islandEqPhase = (_islandEqPhase + 1) % 24;
                    UpdateIslandEqualizerBars();
                };
            }
            if (!_islandEqTimer.IsEnabled) _islandEqTimer.Start();
        }
        else
        {
            _islandEqTimer?.Stop();
        }
    }

    private void UpdateIslandLyricSweep(double progress)
    {
        if (_islandLyricText is null) return;
        var active = _service.DisplayLine;
        var spans = _service.CurrentTokenSpans;
        var pal = ResolveIslandBackdrop();
        var accent = IslandAccent(pal);
        byte unreadA = (byte)Math.Clamp((int)Math.Round(_service.Settings.UnreadOpacity * 2.55), 38, 224);
        var unreadCol = Color.FromArgb(unreadA, pal.Ink.R, pal.Ink.G, pal.Ink.B);

        _islandLyricText.Inlines.Clear();
        if (spans.Count == 0 || !string.Equals(_service.Line.Text, active.Text, StringComparison.Ordinal))
        {
            _islandLyricText.Inlines.Add(new Run { Text = active.Text, Foreground = new SolidColorBrush(pal.Ink) });
            return;
        }
        foreach (var sp in spans)
        {
            Color col = progress >= sp.EndRatio - 0.001
                ? pal.Ink
                : (progress > sp.StartRatio ? accent : unreadCol);
            _islandLyricText.Inlines.Add(new Run { Text = sp.Text, Foreground = new SolidColorBrush(col) });
        }
    }

    private void PopulateIslandProgressTicks(CaptionLiveLine live, BackdropPalette pal, Color accent)
    {
        if (_islandTickHost is null) return;
        _islandTickHost.Children.Clear();
        _islandTickHost.ColumnDefinitions.Clear();

        if (live.IsUnpairedAudiobook)
        {
            IReadOnlyList<double> weights = live.ChapterWeights is { Count: > 0 } ? live.ChapterWeights : new double[] { 1.0 };
            int total = weights.Count;
            int cur = Math.Clamp(live.LineIndex, 0, total - 1);
            const int maxVis = 12;
            int startIdx = total <= maxVis ? 0 : Math.Clamp(cur - maxVis / 2, 0, total - maxVis);
            int count = Math.Min(maxVis, total - startIdx);
            _islandTickHost.ColumnSpacing = 3;
            var trackBrush = new SolidColorBrush(Color.FromArgb(38, pal.Ink.R, pal.Ink.G, pal.Ink.B));
            var doneBrush = new SolidColorBrush(Color.FromArgb(115, pal.Ink.R, pal.Ink.G, pal.Ink.B));
            var accentBrush = new SolidColorBrush(accent);
            for (int i = 0; i < count; i++)
            {
                int absIdx = startIdx + i;
                double w = Math.Max(1.0, weights[absIdx]);
                _islandTickHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(w, GridUnitType.Star) });
                var segGrid = new Grid { Height = absIdx == cur ? 4.5 : 3.2, VerticalAlignment = VerticalAlignment.Center };
                segGrid.Children.Add(new Border { CornerRadius = new CornerRadius(2), Background = trackBrush });
                if (absIdx < cur)
                {
                    segGrid.Children.Add(new Border { CornerRadius = new CornerRadius(2), Background = doneBrush });
                }
                else if (absIdx == cur)
                {
                    double prog = Math.Clamp(live.ChapterProgress, 0.05, 1.0);
                    var fillGrid = new Grid();
                    fillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(prog, GridUnitType.Star) });
                    fillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, 1.0 - prog), GridUnitType.Star) });
                    fillGrid.Children.Add(new Border { CornerRadius = new CornerRadius(2), Background = accentBrush });
                    segGrid.Children.Add(fillGrid);
                }
                int targetChap = absIdx;
                segGrid.Tapped += (_, e) => { e.Handled = true; _service.SeekLine(targetChap); };
                Grid.SetColumn(segGrid, i);
                _islandTickHost.Children.Add(segGrid);
            }
            return;
        }

        int totalLines = Math.Max(1, live.TotalLines);
        const int maxTicks = 24;
        int tickCount = Math.Min(maxTicks, totalLines);
        int activeTick = totalLines <= tickCount
            ? Math.Clamp(live.LineIndex, 0, tickCount - 1)
            : (int)Math.Round(Math.Clamp(live.LineIndex, 0, totalLines - 1) / (double)Math.Max(1, totalLines - 1) * (tickCount - 1));

        _islandTickHost.ColumnSpacing = 2.5;
        var doneTickBrush = new SolidColorBrush(Color.FromArgb(pal.DarkSurface ? (byte)220 : (byte)160, pal.Ink.R, pal.Ink.G, pal.Ink.B));
        var unreadTickBrush = new SolidColorBrush(Color.FromArgb(60, pal.Ink.R, pal.Ink.G, pal.Ink.B));
        var curTickBrush = new SolidColorBrush(accent);
        for (int i = 0; i < tickCount; i++)
        {
            _islandTickHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bool isCur = i == activeTick;
            bool isDone = i < activeTick;
            var hit = new Grid { Height = 18, Background = new SolidColorBrush(Colors.Transparent) };
            hit.Children.Add(new Border
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Center,
                Height = isCur ? 8.5 : 3.2,
                CornerRadius = new CornerRadius(isCur ? 2.5 : 1.6),
                Background = isCur ? curTickBrush : (isDone ? doneTickBrush : unreadTickBrush),
            });
            int mapped = totalLines <= tickCount
                ? i
                : (int)Math.Round(i / (double)Math.Max(1, tickCount - 1) * (totalLines - 1));
            ToolTipService.SetToolTip(hit, $"{L10n.T("跳至第")} {mapped + 1} {L10n.T("句")}");
            hit.Tapped += (_, e) => { e.Handled = true; _service.SeekLine(mapped); };
            Grid.SetColumn(hit, i);
            _islandTickHost.Children.Add(hit);
        }
    }

    private static string BuildIslandMetaLine(CaptionLiveLine live)
    {
        var parts = new List<string>(3);
        if (live.IsUnpairedAudiobook)
        {
            if (!string.IsNullOrEmpty(live.TimeLabel)) parts.Add(live.TimeLabel);
            if (live.TotalLines > 0) parts.Add($"{L10n.T("第")} {live.LineIndex + 1} / {live.TotalLines} {L10n.T("章")}");
            if (live.RemainingSeconds is int rem and > 0)
                parts.Add($"−{rem / 60}:{rem % 60:00}");
            return parts.Count > 0 ? string.Join(" · ", parts) : L10n.T("正在伴听");
        }
        if (live.TotalLines > 0)
            parts.Add($"{L10n.T("第")} {live.LineIndex + 1} / {live.TotalLines} {L10n.T("句")}");
        else if (!string.IsNullOrEmpty(live.SeqLabel))
            parts.Add(live.SeqLabel);
        if (live.RemainingSeconds is int rSec and > 0)
            parts.Add($"{L10n.T("还剩")} {Math.Max(1, (int)Math.Round(rSec / 60.0))} {L10n.T("分钟")}");
        else if (!string.IsNullOrEmpty(live.TimeLabel))
            parts.Add(live.TimeLabel);
        return parts.Count > 0 ? string.Join(" · ", parts) : L10n.T("正在朗读");
    }

    private void DisposeIslandTimers()
    {
        try { _islandHoverEnterTimer?.Stop(); _islandHoverEnterTimer = null; } catch { }
        try { _islandHoverLeaveTimer?.Stop(); _islandHoverLeaveTimer = null; } catch { }
        try { _islandEqTimer?.Stop(); _islandEqTimer = null; } catch { }
    }
}
