using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Speech;

namespace Yuyue.UI.Controls;

/// <summary>
/// Reusable Apple-style 16-segment pill volume capsule (12 base segments 0–100% + hairline detent
/// at 100% + 4 boost segments 101–150%) paired with Yuyue's compact「跟随系统」toggle.
/// Shared across the Reader TTS bar flyout, PDF TTS bar flyout, and Audiobook player view.
/// </summary>
public static class BookVolumeControlBuilder
{
    private const int BaseSegments = BookVolumeStore.BaseSegments;
    private const int BoostSegments = BookVolumeStore.BoostSegments;
    private const int TotalSegments = BookVolumeStore.TotalSegments;
    private const double SystemPreviewFraction = 0.75;

    public static UIElement BuildPanel(
        bool dark,
        YYTint tintId,
        Func<BookVolumeState> getState,
        Action<bool> setFollowSystem,
        Action<float> setVolume,
        Action toggleMute,
        double? width = null,
        Thickness? padding = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tintId, dark);

        var root = new StackPanel
        {
            Spacing = 8,
            Padding = padding ?? new Thickness(0),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        if (width.HasValue) root.Width = width.Value;
        ThemeHelper.ApplyControlThemeResources(root.Resources, dark, tintId);

        // 1. Header row: 音量 [68% / 135% 响度增强] ---- 跟随系统 [34×20 mini switch]
        var header = new Grid { Padding = new Thickness(2, 0, 2, 0) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var leftTitle = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 7,
            VerticalAlignment = VerticalAlignment.Center,
        };
        leftTitle.Children.Add(new TextBlock
        {
            Text = L10n.T("音量"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var readoutTb = L10n.Skip(new TextBlock
        {
            FontSize = 15,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        leftTitle.Children.Add(readoutTb);
        var boostBadge = new Border
        {
            Background = ThemeHelper.Brush(tc.AccentSoft),
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(6, 2, 6, 2),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
            Child = new TextBlock
            {
                Text = L10n.T("响度增强"),
                FontSize = 10,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(tc.Accent),
            },
        };
        leftTitle.Children.Add(boostBadge);
        Grid.SetColumn(leftTitle, 0);
        header.Children.Add(leftTitle);

        // Compact 34×20 mini-switch matching Android MoreMiniSwitch / macOS MacMoreMiniSwitch
        var followLabel = new TextBlock
        {
            Text = L10n.T("跟随系统"),
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var knob = new Border
        {
            Width = 16,
            Height = 16,
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(Colors.White),
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var switchTrack = new Border
        {
            Width = 34,
            Height = 20,
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(2),
            Child = knob,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var followRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
        followRow.Children.Add(followLabel);
        followRow.Children.Add(switchTrack);

        var followBtn = new Button
        {
            Content = followRow,
            Padding = new Thickness(4, 2, 0, 2),
            MinHeight = 24,
            MinWidth = 0,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(followBtn, 1);
        header.Children.Add(followBtn);
        root.Children.Add(header);

        // 2. Full-pill 12 | 4 Apple volume capsule
        var capsuleGrid = new Grid { ColumnSpacing = 9 };
        capsuleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        capsuleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var speakerBtn = new Button
        {
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(13),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(speakerBtn, 0);
        capsuleGrid.Children.Add(speakerBtn);

        // 12 base columns + 1 hairline detent column (Auto) + 4 boost columns
        var segGrid = new Grid
        {
            ColumnSpacing = 2,
            Height = 26,
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var segBgBorders = new Border[TotalSegments];
        var segFillBorders = new Border[TotalSegments];
        var detentDivider = new Border
        {
            Width = 1.5,
            Height = 11,
            CornerRadius = new CornerRadius(1),
            Margin = new Thickness(1, 0, 1, 0),
            VerticalAlignment = VerticalAlignment.Center,
        };

        int col = 0;
        for (int i = 0; i < TotalSegments; i++)
        {
            if (i == BaseSegments)
            {
                segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                Grid.SetColumn(detentDivider, col++);
                segGrid.Children.Add(detentDivider);
            }
            segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var leftR = i == 0 ? 2.5 : 1.5;
            var rightR = i == TotalSegments - 1 ? 2.5 : 1.5;
            var cr = new CornerRadius(leftR, rightR, rightR, leftR);
            var fill = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Stretch,
                CornerRadius = cr,
            };
            var segHost = new Border
            {
                Height = 5,
                CornerRadius = cr,
                VerticalAlignment = VerticalAlignment.Center,
                Child = fill,
            };
            Grid.SetColumn(segHost, col++);
            segGrid.Children.Add(segHost);
            segBgBorders[i] = segHost;
            segFillBorders[i] = fill;
        }
        Grid.SetColumn(segGrid, 1);
        capsuleGrid.Children.Add(segGrid);

        var capsule = new Border
        {
            Height = 40,
            CornerRadius = new CornerRadius(20),
            Padding = new Thickness(10, 0, 14, 0),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = capsuleGrid,
        };
        root.Children.Add(capsule);

        bool scrubbing = false;
        Color emptySegColor = dark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(26, 42, 43, 46);
        Color mutedFollowFill = Color.FromArgb(128, p.T3.R, p.T3.G, p.T3.B);
        Color boostColor = dark ? Color.FromArgb(255, 224, 164, 99) : Color.FromArgb(255, 183, 110, 34);
        Color idleDivider = Color.FromArgb(120, p.T3.R, p.T3.G, p.T3.B);

        void SyncVisuals()
        {
            var st = getState();
            int pct = st.Percent;
            bool muted = !st.FollowSystem && pct == 0;
            bool boosted = st.IsBoosted;
            double visualLevel = st.FollowSystem ? SystemPreviewFraction : st.ClampedVolume;

            if (st.FollowSystem)
            {
                readoutTb.Visibility = Visibility.Collapsed;
                boostBadge.Visibility = Visibility.Collapsed;
            }
            else
            {
                readoutTb.Visibility = Visibility.Visible;
                readoutTb.Text = muted ? L10n.T("静音") : $"{pct}%";
                readoutTb.Foreground = ThemeHelper.Brush(muted ? p.T3 : p.T1);
                boostBadge.Visibility = boosted ? Visibility.Visible : Visibility.Collapsed;
            }

            followLabel.Foreground = ThemeHelper.Brush(st.FollowSystem ? p.T1 : p.T2);
            switchTrack.Background = ThemeHelper.Brush(st.FollowSystem ? tc.Accent : p.Line);
            knob.HorizontalAlignment = st.FollowSystem ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            detentDivider.Background = ThemeHelper.Brush(!st.FollowSystem && pct == 100 ? tc.Accent : idleDivider);

            string glyph = (muted || visualLevel <= 0.005)
                ? "speaker-slash"
                : (visualLevel <= 0.40 ? "speaker-low" : "speaker");
            Color speakerColor = (st.FollowSystem || muted) ? p.T3 : (boosted ? boostColor : p.T1);
            speakerBtn.Content = YYIcons.Make(glyph, 14.5, ThemeHelper.Brush(speakerColor));
            ToolTipService.SetToolTip(speakerBtn, L10n.T(muted ? "恢复声音" : "静音"));

            Color activeColor = st.FollowSystem ? mutedFollowFill : (muted ? p.T3 : tc.Fill);
            var activeBrush = ThemeHelper.Brush(activeColor);
            var boostBrush = ThemeHelper.Brush(boostColor);
            var emptyBrush = ThemeHelper.Brush(emptySegColor);
            double barH = scrubbing ? 6.5 : 5.0;

            double baseProgress = Math.Clamp(visualLevel, 0.0, 1.0) * BaseSegments;
            double boostProgress = st.FollowSystem
                ? 0.0
                : Math.Clamp((visualLevel - 1.0) / 0.5, 0.0, 1.0) * BoostSegments;
            double totalW = segGrid.ActualWidth;
            double segW = totalW > 0 ? Math.Max(1.0, (totalW - 2.0 * TotalSegments - 4.0) / TotalSegments) : 10.0;

            for (int i = 0; i < TotalSegments; i++)
            {
                bool isBoostSeg = i >= BaseSegments;
                double segFill = isBoostSeg
                    ? Math.Clamp(boostProgress - (i - BaseSegments), 0.0, 1.0)
                    : Math.Clamp(baseProgress - i, 0.0, 1.0);
                segBgBorders[i].Height = barH;
                segBgBorders[i].Background = emptyBrush;
                segFillBorders[i].Background = isBoostSeg ? boostBrush : activeBrush;
                segFillBorders[i].Width = segFill <= 0.005 ? 0 : segW * segFill;
            }
        }

        void ApplyPointer(PointerRoutedEventArgs e)
        {
            double w = segGrid.ActualWidth;
            if (w <= 1) return;
            double x = e.GetCurrentPoint(segGrid).Position.X;
            float ratio = (float)Math.Clamp(x / w, 0.0, 1.0);
            setVolume(BookVolumeStore.VolumeFromBarRatio(ratio, snapTo100: true));
            SyncVisuals();
        }

        segGrid.SizeChanged += (_, _) => SyncVisuals();
        segGrid.PointerPressed += (_, e) =>
        {
            scrubbing = true;
            segGrid.CapturePointer(e.Pointer);
            ApplyPointer(e);
            e.Handled = true;
        };
        segGrid.PointerMoved += (_, e) =>
        {
            if (!scrubbing) return;
            ApplyPointer(e);
            e.Handled = true;
        };
        segGrid.PointerReleased += (_, e) =>
        {
            if (!scrubbing) return;
            scrubbing = false;
            try { segGrid.ReleasePointerCapture(e.Pointer); } catch { }
            SyncVisuals();
            e.Handled = true;
        };
        segGrid.PointerCaptureLost += (_, _) =>
        {
            if (!scrubbing) return;
            scrubbing = false;
            SyncVisuals();
        };
        segGrid.DoubleTapped += (_, e) =>
        {
            setVolume(1.0f);
            SyncVisuals();
            e.Handled = true;
        };

        followBtn.Click += (_, _) =>
        {
            setFollowSystem(!getState().FollowSystem);
            SyncVisuals();
        };
        speakerBtn.Click += (_, _) =>
        {
            toggleMute();
            SyncVisuals();
        };

        SyncVisuals();
        return root;
    }

    public static Flyout CreateFlyout(
        Func<(bool Dark, YYTint TintId)> getTheme,
        Func<BookVolumeState> getState,
        Action<bool> setFollowSystem,
        Action<float> setVolume,
        Action toggleMute)
    {
        var fly = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
        };
        fly.Opening += (_, _) =>
        {
            var (dark, tintId) = getTheme();
            var p = ThemeHelper.Palette(dark);
            var panel = BuildPanel(
                dark: dark,
                tintId: tintId,
                getState: getState,
                setFollowSystem: setFollowSystem,
                setVolume: setVolume,
                toggleMute: toggleMute,
                width: 276,
                padding: new Thickness(14, 12, 14, 12));
            if (panel is StackPanel sp)
                sp.Background = ThemeHelper.Brush(p.Card);
            fly.Content = panel;
        };
        return fly;
    }

    public static void UpdateToolbarButton(Button button, BookVolumeState state, bool dark, YYTint tintId, Brush defaultBrush)
    {
        var tc = ThemeHelper.TintColors(tintId, dark);
        bool custom = !state.FollowSystem;
        bool muted = custom && state.Percent == 0;
        var brush = custom ? ThemeHelper.Brush(tc.Accent) : defaultBrush;
        string glyph = muted ? "speaker-slash" : (custom && state.ClampedVolume <= 0.40f ? "speaker-low" : "speaker");

        var icon = YYIcons.Make(glyph, 13.5, brush);
        if (custom)
        {
            var row = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
            };
            row.Children.Add(icon);
            row.Children.Add(L10n.Skip(new TextBlock
            {
                Text = muted ? L10n.T("静音") : $"{state.Percent}%",
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = brush,
                VerticalAlignment = VerticalAlignment.Center,
            }));
            button.Content = row;
            button.Background = ThemeHelper.Brush(tc.AccentSoft);
        }
        else
        {
            button.Content = icon;
            button.Background = new SolidColorBrush(Colors.Transparent);
        }
        ToolTipService.SetToolTip(
            button,
            custom
                ? (muted ? L10n.T("本书音量：静音") : $"{L10n.T("本书音量")}：{state.Percent}%")
                : L10n.T("音量：跟随系统"));
    }
}
