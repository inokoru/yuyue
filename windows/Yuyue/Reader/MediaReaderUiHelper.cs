using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Shell;

namespace Yuyue.Reader;

/// <summary>
/// Shared WinUI 3 Fluent 2 craft components for both Audiobook and Podcast Paper Reader surfaces:
/// paper chrome resolution, shared <c>Aa</c> typography/paper/audio-focus flyout, floating selection
/// &amp; mark edit action bars, inline dictionary/vocab popover, elastic <c>回声条</c> pill,
/// inline search bar, and transcript-grounded <c>问书伴</c> Q&amp;A dialog.
/// </summary>
public static class MediaReaderUiHelper
{
    private static readonly MarkStyle[] PaletteMarkStyles =
    [
        MarkStyle.Yellow,
        MarkStyle.Blue,
        MarkStyle.Pink,
        MarkStyle.Wave,
    ];

    public static PaperChromeTheme ComputePaperChrome(LibraryService library, ReaderSettings? settingsOverride = null)
    {
        ReaderSettings? rs = settingsOverride;
        if (rs is null)
        {
            try { rs = library.GetReaderSettings(); }
            catch { rs = null; }
        }

        if (library.Prefs.GlobalEinkMode)
        {
            var eink = YYPapers.Eink;
            return new PaperChromeTheme(
                PaperBg: eink.Bg,
                TabStripBg: ShiftColor(eink.Bg, -6),
                Ink1: eink.Ink,
                Ink2: eink.Ink2,
                Line: eink.Line,
                IsDark: false);
        }

        if (rs is null)
        {
            bool fallbackDark = ThemeHelper.IsDark(library.Prefs.ToElementTheme());
            YYPaper fallbackPaper = fallbackDark ? YYPapers.Kaminight : YYPapers.Kami;
            return new PaperChromeTheme(
                PaperBg: fallbackPaper.Bg,
                TabStripBg: ShiftColor(fallbackPaper.Bg, fallbackDark ? -5 : -7),
                Ink1: fallbackPaper.Ink,
                Ink2: fallbackPaper.Ink2,
                Line: fallbackPaper.Line,
                IsDark: fallbackDark);
        }

        var resolved = PaperAppearance.Resolve(library, rs);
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
                bg = CustomPaperDialog.ParseHexColor(cols.Bg, bg);
                ink1 = CustomPaperDialog.ParseHexColor(cols.Ink, ink1);
                ink2 = CustomPaperDialog.ParseHexColor(cols.Ink2, ink2);
                line = CustomPaperDialog.ParseHexColor(cols.Line, line);
                pDark = cols.Dark;
            }
            catch { }
        }

        return new PaperChromeTheme(
            PaperBg: bg,
            TabStripBg: ShiftColor(bg, pDark ? -5 : -7),
            Ink1: ink1,
            Ink2: ink2,
            Line: line,
            IsDark: pDark);
    }

    private static Color ShiftColor(Color c, int delta)
    {
        static byte Clamp(int v) => (byte)Math.Clamp(v, 0, 255);
        return Color.FromArgb(c.A, Clamp(c.R + delta), Clamp(c.G + delta), Clamp(c.B + delta));
    }

    public static void CopyToClipboard(string text)
    {
        if (string.IsNullOrEmpty(text)) return;
        try
        {
            var dp = new DataPackage();
            dp.SetText(text);
            Clipboard.SetContent(dp);
        }
        catch { }
    }

    /// <summary>
    /// Builds the shared <c>Aa</c> Paper, Typography, Width, Read Highlight, Audio Focus &amp; Filler Clean flyout.
    /// </summary>
    public static Flyout BuildTypographyFlyout(
        LibraryService library,
        Func<bool> getAudioFocus,
        Action<bool> setAudioFocus,
        Action onSettingsChanged,
        Func<bool>? getCleanFillers = null,
        Action<bool>? setCleanFillers = null)
    {
        var flyout = new Flyout
        {
            Placement = FlyoutPlacementMode.BottomEdgeAlignedRight,
            ShouldConstrainToRootBounds = true,
        };
        if (Application.Current.Resources.TryGetValue("YYFloatFlyoutPresenterStyle", out var styleObj) && styleObj is Style presStyle)
            flyout.FlyoutPresenterStyle = presStyle;

        var host = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        flyout.Content = host;

        void Rebuild()
        {
            var chrome = ComputePaperChrome(library);
            bool dark = chrome.IsDark;
            var p = ThemeHelper.Palette(dark);
            var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
            var rs = library.GetReaderSettings();
            var activeRes = PaperAppearance.Resolve(library, rs);

            var root = new StackPanel
            {
                Spacing = 12,
                Width = 312,
                Padding = new Thickness(16, 14, 16, 14),
                Background = ThemeHelper.Brush(p.Card),
                RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            };
            ThemeHelper.ApplyControlThemeResources(root.Resources, dark, library.Prefs.Tint);

            // 1. Paper presets
            root.Children.Add(new TextBlock
            {
                Text = L10n.T("纸色"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
            });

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
            for (int i = 0; i < papers.Length; i++)
            {
                paperRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var (preset, name, bg, ink) = papers[i];
                bool isSel = activeRes.Custom is null && activeRes.Preset == preset;
                var btn = new Button
                {
                    Height = 32,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(bg),
                    BorderBrush = ThemeHelper.Brush(isSel ? tc.Accent : p.Line),
                    BorderThickness = new Thickness(isSel ? 2 : 1),
                    UseSystemFocusVisuals = false,
                    Content = new TextBlock
                    {
                        Text = L10n.T(name),
                        FontSize = 10.5,
                        FontWeight = isSel ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(ink),
                    },
                };
                btn.Click += (_, _) =>
                {
                    var cur = library.GetReaderSettings();
                    if (PaperAppearance.PickPreset(library, preset, cur, out var updated))
                        library.SaveReaderSettings(updated);
                    App.CurrentApp.BroadcastReaderSettingsChanged();
                    onSettingsChanged();
                    Rebuild();
                };
                Grid.SetColumn(btn, i);
                paperRow.Children.Add(btn);
            }
            root.Children.Add(paperRow);

            // 2. Font size (- / size / +)
            var fsRow = new Grid { ColumnSpacing = 8 };
            fsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            fsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            fsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            fsRow.Children.Add(new TextBlock
            {
                Text = L10n.T("字号"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var fsControls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            var minusBtn = new Button
            {
                Content = "A-",
                Height = 28,
                MinHeight = 28,
                MinWidth = 44,
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Foreground = ThemeHelper.Brush(p.T1),
                FontSize = 12,
                UseSystemFocusVisuals = false,
            };
            minusBtn.Click += (_, _) =>
            {
                var cur = library.GetReaderSettings();
                double next = Math.Clamp(cur.FontSize - 1.0, 14.0, 32.0);
                library.SaveReaderSettings(cur with { FontSize = next });
                App.CurrentApp.BroadcastReaderSettingsChanged();
                onSettingsChanged();
                Rebuild();
            };
            var fsValTb = new TextBlock
            {
                Text = $"{(int)Math.Round(rs.FontSize)}px",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
                MinWidth = 36,
                TextAlignment = TextAlignment.Center,
            };
            var plusBtn = new Button
            {
                Content = "A+",
                Height = 28,
                MinHeight = 28,
                MinWidth = 44,
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Foreground = ThemeHelper.Brush(p.T1),
                FontSize = 12,
                UseSystemFocusVisuals = false,
            };
            plusBtn.Click += (_, _) =>
            {
                var cur = library.GetReaderSettings();
                double next = Math.Clamp(cur.FontSize + 1.0, 14.0, 32.0);
                library.SaveReaderSettings(cur with { FontSize = next });
                App.CurrentApp.BroadcastReaderSettingsChanged();
                onSettingsChanged();
                Rebuild();
            };
            fsControls.Children.Add(minusBtn);
            fsControls.Children.Add(fsValTb);
            fsControls.Children.Add(plusBtn);
            Grid.SetColumn(fsControls, 2);
            fsRow.Children.Add(fsControls);
            root.Children.Add(fsRow);

            // 3. Body width (窄 / 适中 / 宽)
            var widthRow = new Grid { ColumnSpacing = 6 };
            widthRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            widthRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            widthRow.Children.Add(new TextBlock
            {
                Text = L10n.T("版心宽度"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var widthBtns = new Grid { ColumnSpacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
            (string Label, double Value)[] widths = [(L10n.T("窄"), 0.0), (L10n.T("适中"), 0.5), (L10n.T("宽"), 1.0)];
            for (int wi = 0; wi < widths.Length; wi++)
            {
                widthBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var (wLbl, wVal) = widths[wi];
                bool sel = Math.Abs(rs.BodyWidth - wVal) < 0.2;
                var wb = new Button
                {
                    Content = wLbl,
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(10, 0, 10, 0),
                    CornerRadius = new CornerRadius(6),
                    FontSize = 11.5,
                    FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                    Background = ThemeHelper.Brush(sel ? tc.Soft : p.Inset),
                    BorderBrush = ThemeHelper.Brush(sel ? tc.Edge : p.Line),
                    BorderThickness = new Thickness(1),
                    Foreground = ThemeHelper.Brush(sel ? tc.Accent : p.T1),
                    UseSystemFocusVisuals = false,
                };
                wb.Click += (_, _) =>
                {
                    var cur = library.GetReaderSettings();
                    library.SaveReaderSettings(cur with { BodyWidth = wVal });
                    App.CurrentApp.BroadcastReaderSettingsChanged();
                    onSettingsChanged();
                    Rebuild();
                };
                Grid.SetColumn(wb, wi);
                widthBtns.Children.Add(wb);
            }
            Grid.SetColumn(widthBtns, 1);
            widthRow.Children.Add(widthBtns);
            root.Children.Add(widthRow);

            // 4. Font family quick strip (系统 / 宋体 / 楷体 / 霞鹜文楷)
            var fontRow = new Grid { ColumnSpacing = 6 };
            (Font? Value, string? Face, string Label)[] fontChoices =
            [
                (Font.Sans, null, L10n.T("系统")),
                (Font.Serif, null, L10n.T("宋体")),
                (Font.Kai, null, L10n.T("楷体")),
                (Font.WenKai, "wenkai", L10n.T("文楷")),
            ];
            for (int fi = 0; fi < fontChoices.Length; fi++)
            {
                fontRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var (fVal, fFace, fLbl) = fontChoices[fi];
                bool sel = rs.Font == fVal && (fFace is null ? string.IsNullOrEmpty(rs.FontFace) : string.Equals(rs.FontFace, fFace, StringComparison.OrdinalIgnoreCase));
                var fb = new Button
                {
                    Content = fLbl,
                    Height = 28,
                    MinHeight = 28,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(4, 0, 4, 0),
                    CornerRadius = new CornerRadius(6),
                    FontSize = 11.5,
                    FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                    Background = ThemeHelper.Brush(sel ? tc.Soft : p.Inset),
                    BorderBrush = ThemeHelper.Brush(sel ? tc.Edge : p.Line),
                    BorderThickness = new Thickness(1),
                    Foreground = ThemeHelper.Brush(sel ? tc.Accent : p.T1),
                    UseSystemFocusVisuals = false,
                };
                fb.Click += (_, _) =>
                {
                    var cur = library.GetReaderSettings();
                    library.SaveReaderSettings(cur with { Font = fVal, FontFace = fFace });
                    App.CurrentApp.BroadcastReaderSettingsChanged();
                    onSettingsChanged();
                    Rebuild();
                };
                Grid.SetColumn(fb, fi);
                fontRow.Children.Add(fb);
            }
            root.Children.Add(fontRow);

            root.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

            // 5. Audio Focus toggle (`音频聚焦`)
            void AddToggleRow(string title, string subtitle, bool initial, Action<bool> onChanged)
            {
                var tr = new Grid { ColumnSpacing = 8 };
                tr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                tr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var col = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                col.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                col.Children.Add(new TextBlock { Text = L10n.T(subtitle), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap });
                tr.Children.Add(col);
                var sw = new ToggleSwitch { IsOn = initial, OnContent = null, OffContent = null, MinWidth = 0 };
                sw.Toggled += (_, _) => onChanged(sw.IsOn);
                Grid.SetColumn(sw, 1);
                tr.Children.Add(sw);
                root.Children.Add(tr);
            }

            AddToggleRow("音频聚焦", "播放时柔和淡化非当前段落，更易跟听", getAudioFocus(), setAudioFocus);
            if (getCleanFillers is not null && setCleanFillers is not null)
                AddToggleRow("去口水顺读", "柔化「呃、嗯、那个、um」等口头禅填充词", getCleanFillers(), setCleanFillers);

            host.Content = root;
        }

        flyout.Opening += (_, _) => Rebuild();
        return flyout;
    }

    /// <summary>
    /// Builds the floating selection action bar (`从这句听` / 4 highlight dots / `划线` / `写想法` / `查词` / `翻译` / `问书伴` / `复制`).
    /// </summary>
    public static Border BuildSelectionActionBar(
        bool dark,
        YYTint tint,
        Action onListenFromHere,
        Action<MarkStyle> onHighlight,
        Action onWriteThought,
        Action onLookUpWord,
        Action onTranslate,
        Action onAskCompanion,
        Action onCopy,
        Action onDismiss)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };

        Button MakeAction(string icon, string label, Action click, bool accent = false)
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(YYIcons.Make(icon, 12, ThemeHelper.Brush(accent ? tc.Accent : p.T2)));
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 11.5,
                FontWeight = accent ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(accent ? tc.Accent : p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var btn = new Button
            {
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(6),
                Background = accent ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = sp,
            };
            btn.Click += (_, _) => click();
            return btn;
        }

        row.Children.Add(MakeAction("play", "从这句听", onListenFromHere, accent: true));
        row.Children.Add(new Border { Width = 1, Height = 16, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(2, 0, 2, 0) });

        foreach (var style in PaletteMarkStyles)
        {
            var cap = style;
            var dotBtn = new Button
            {
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(12),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = new Border
                {
                    Width = 14,
                    Height = 14,
                    CornerRadius = new CornerRadius(7),
                    Background = ThemeHelper.Brush(FluentNoteUI.MarkStyleColor(cap, tc)),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                },
            };
            ToolTipService.SetToolTip(dotBtn, L10n.T("划线"));
            dotBtn.Click += (_, _) => onHighlight(cap);
            row.Children.Add(dotBtn);
        }

        row.Children.Add(new Border { Width = 1, Height = 16, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(2, 0, 2, 0) });
        row.Children.Add(MakeAction("pencil", "写想法", onWriteThought));
        row.Children.Add(MakeAction("char-book", "查词", onLookUpWord));
        row.Children.Add(MakeAction("translate", "翻译", onTranslate));
        row.Children.Add(MakeAction("sparkle", "问书伴", onAskCompanion));
        row.Children.Add(MakeAction("copy", "复制", onCopy));

        var closeBtn = new Button
        {
            Width = 24,
            Height = 24,
            MinWidth = 24,
            MinHeight = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(p.T3)),
        };
        closeBtn.Click += (_, _) => onDismiss();
        row.Children.Add(closeBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 5, 6, 5),
            Child = row,
        };
    }

    /// <summary>
    /// Builds the floating action bar when tapping an existing highlight mark.
    /// </summary>
    public static Border BuildMarkEditBar(
        MediaReaderMark mark,
        bool dark,
        YYTint tint,
        Action<MarkStyle> onChangeStyle,
        Action onEditNote,
        Action onAskCompanion,
        Action onCopy,
        Action onDelete,
        Action onDismiss)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };

        foreach (var style in PaletteMarkStyles)
        {
            var cap = style;
            bool selected = mark.Style == cap;
            var dotBtn = new Button
            {
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(12),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = new Border
                {
                    Width = selected ? 16 : 14,
                    Height = selected ? 16 : 14,
                    CornerRadius = new CornerRadius(selected ? 8 : 7),
                    Background = ThemeHelper.Brush(FluentNoteUI.MarkStyleColor(cap, tc)),
                    BorderBrush = ThemeHelper.Brush(selected ? p.T1 : p.Line),
                    BorderThickness = new Thickness(selected ? 1.5 : 0.75),
                },
            };
            ToolTipService.SetToolTip(dotBtn, L10n.T("更改样式"));
            dotBtn.Click += (_, _) => onChangeStyle(cap);
            row.Children.Add(dotBtn);
        }

        row.Children.Add(new Border { Width = 1, Height = 16, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(2, 0, 2, 0) });

        Button MakeBtn(string icon, string label, Action click, bool danger = false)
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(YYIcons.Make(icon, 12, ThemeHelper.Brush(danger ? p.Danger : p.T2)));
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(danger ? p.Danger : p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var b = new Button
            {
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = sp,
            };
            b.Click += (_, _) => click();
            return b;
        }

        row.Children.Add(MakeBtn("pencil", string.IsNullOrWhiteSpace(mark.Note) ? "写想法" : "编辑想法", onEditNote));
        row.Children.Add(MakeBtn("sparkle", "问书伴", onAskCompanion));
        row.Children.Add(MakeBtn("copy", "复制", onCopy));
        row.Children.Add(MakeBtn("trash", "删除", onDelete, danger: true));

        var closeBtn = new Button
        {
            Width = 24,
            Height = 24,
            MinWidth = 24,
            MinHeight = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("xmark", 10, ThemeHelper.Brush(p.T3)),
        };
        closeBtn.Click += (_, _) => onDismiss();
        row.Children.Add(closeBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 5, 6, 5),
            Child = row,
        };
    }

    /// <summary>
    /// Builds the inline Word Lookup popup card (`core.LookUp` / built-in ECDICT + `core.AddWord`).
    /// </summary>
    public static Border BuildWordLookupCard(
        LibraryService library,
        string rawWord,
        string contextSentence,
        string bookId,
        uint section,
        uint sentence,
        bool dark,
        Action onVocabChanged,
        Action onClose)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        string cleaned = rawWord.Trim();
        var lookup = library.LookUpWordRich(cleaned);
        string headword = lookup?.Headword ?? cleaned;

        bool IsSaved()
        {
            try
            {
                return library.GetWords().Any(w => !w.Known && string.Equals(w.Word, headword, StringComparison.OrdinalIgnoreCase));
            }
            catch { return false; }
        }

        bool saved = IsSaved();

        var stack = new StackPanel { Spacing = 8, Width = 320 };

        var head = new Grid { ColumnSpacing = 8 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var wordCol = new StackPanel { Spacing = 2 };
        var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        titleRow.Children.Add(L10n.Skip(new TextBlock
        {
            Text = headword,
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        }));
        if (!string.IsNullOrWhiteSpace(lookup?.Phonetic))
        {
            titleRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = lookup.Phonetic,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Bottom,
            }));
        }
        wordCol.Children.Add(titleRow);
        if (!string.IsNullOrWhiteSpace(lookup?.Source))
        {
            wordCol.Children.Add(new TextBlock
            {
                Text = L10n.T(lookup.Source),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
            });
        }
        head.Children.Add(wordCol);

        var closeBtn = new Button
        {
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(13),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            VerticalAlignment = VerticalAlignment.Top,
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("xmark", 11, ThemeHelper.Brush(p.T3)),
        };
        closeBtn.Click += (_, _) => onClose();
        Grid.SetColumn(closeBtn, 1);
        head.Children.Add(closeBtn);
        stack.Children.Add(head);

        stack.Children.Add(new TextBlock
        {
            Text = !string.IsNullOrWhiteSpace(lookup?.Summary) ? lookup.Summary : L10n.T("未在本地词典中查到该词，可使用多引擎翻译。"),
            FontSize = 12.5,
            LineHeight = 19,
            Foreground = ThemeHelper.Brush(lookup is not null ? p.T1 : p.T3),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 6,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        var footer = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        var vocabBtn = new Button
        {
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            FontSize = 11.5,
            UseSystemFocusVisuals = false,
        };
        void SyncVocabBtn()
        {
            vocabBtn.Content = saved ? L10n.T("✓ 在生词本里") : L10n.T("+ 加入生词本");
            vocabBtn.Background = ThemeHelper.Brush(saved ? tc.Soft : p.Inset);
            vocabBtn.BorderBrush = ThemeHelper.Brush(saved ? tc.Edge : p.Line);
            vocabBtn.BorderThickness = new Thickness(1);
            vocabBtn.Foreground = ThemeHelper.Brush(saved ? tc.Accent : p.T1);
        }
        SyncVocabBtn();
        vocabBtn.Click += (_, _) =>
        {
            try
            {
                if (saved)
                {
                    library.DeleteWord(headword);
                    saved = false;
                }
                else
                {
                    library.AddWord(headword, lookup?.Phonetic, lookup?.Summary ?? "", bookId, section, sentence, contextSentence);
                    saved = true;
                }
                SyncVocabBtn();
                onVocabChanged();
            }
            catch { }
        };
        footer.Children.Add(vocabBtn);

        var copyBtn = new Button
        {
            Content = L10n.T("复制"),
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(6),
            FontSize = 11.5,
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Foreground = ThemeHelper.Brush(p.T1),
            UseSystemFocusVisuals = false,
        };
        copyBtn.Click += (_, _) =>
        {
            CopyToClipboard(lookup is not null ? $"{headword}\n{lookup.Summary}" : headword);
            onClose();
        };
        footer.Children.Add(copyBtn);
        stack.Children.Add(footer);

        return new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 12, 14, 12),
            Child = stack,
        };
    }

    /// <summary>
    /// Builds the elastic <c>回声条</c> ("Return to Voice") pill anchored in the bottom-right corner when the user scrolls away.
    /// </summary>
    public static Button BuildReturnToVoicePill(
        MediaDetachDirection direction,
        string timeText,
        string snippet,
        bool isPlaying,
        bool dark,
        YYTint tint,
        Action onReturn)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
        row.Children.Add(YYIcons.Make(direction == MediaDetachDirection.Above ? "arrow-up" : "arrow-down-plain", 11.5, ThemeHelper.Brush(tc.Accent)));
        if (isPlaying)
            row.Children.Add(YYIcons.Make("wave", 12, ThemeHelper.Brush(tc.Accent)));
        row.Children.Add(new TextBlock
        {
            Text = L10n.T("回到声音"),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(tc.Accent),
            VerticalAlignment = VerticalAlignment.Center,
        });
        row.Children.Add(new TextBlock
        {
            Text = timeText,
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (!string.IsNullOrWhiteSpace(snippet))
        {
            row.Children.Add(L10n.Skip(new TextBlock
            {
                Text = snippet.Trim(),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T2),
                MaxWidth = 150,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            }));
        }

        var btn = new Button
        {
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(12, 0, 12, 0),
            CornerRadius = new CornerRadius(16),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(tc.Edge),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
            Content = row,
        };
        btn.Click += (_, _) => onReturn();
        return btn;
    }

    /// <summary>
    /// Builds an inline search bar (`Ctrl+F`) for searching across the currently loaded media transcript.
    /// </summary>
    public static (Border Root, TextBox Input, TextBlock Counter) BuildSearchBar(
        bool dark,
        YYTint tint,
        Action<string> onQueryChanged,
        Action onPrev,
        Action onNext,
        Action onClose)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);

        var grid = new Grid { ColumnSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = YYIcons.Make("search", 13, ThemeHelper.Brush(p.T3));
        icon.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(icon);

        var box = new TextBox
        {
            PlaceholderText = L10n.T("在当前文稿中搜索…"),
            FontSize = 12.5,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
            MinWidth = 180,
        };
        YYChrome.StripTextBoxChrome(box);
        box.TextChanged += (_, _) => onQueryChanged(box.Text);
        box.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                onNext();
            }
            else if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                onClose();
            }
        };
        Grid.SetColumn(box, 1);
        grid.Children.Add(box);

        var counter = new TextBlock
        {
            Text = "",
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(4, 0, 4, 0),
        };
        Grid.SetColumn(counter, 2);
        grid.Children.Add(counter);

        Button MakeNav(string glyph, string tip, Action click)
        {
            var b = new Button
            {
                Width = 26,
                Height = 26,
                MinWidth = 26,
                MinHeight = 26,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = YYIcons.Make(glyph, 11, ThemeHelper.Brush(p.T2)),
            };
            ToolTipService.SetToolTip(b, L10n.T(tip));
            b.Click += (_, _) => click();
            return b;
        }

        var prevBtn = MakeNav("chevron-up", "上一处", onPrev);
        Grid.SetColumn(prevBtn, 3);
        grid.Children.Add(prevBtn);

        var nextBtn = MakeNav("chevron-down", "下一处", onNext);
        Grid.SetColumn(nextBtn, 4);
        grid.Children.Add(nextBtn);

        var closeBtn = MakeNav("xmark", "关闭", onClose);
        Grid.SetColumn(closeBtn, 5);
        grid.Children.Add(closeBtn);

        var border = new Border
        {
            MaxWidth = 420,
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(tc.Edge),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(10, 4, 6, 4),
            Child = grid,
        };
        return (border, box, counter);
    }

    /// <summary>
    /// Shows a transcript-grounded <c>问书伴</c> Fluent 2 dialog powered by <see cref="CompanionClient.ChatAsync"/>.
    /// </summary>
    public static async Task ShowCompanionDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string mediaTitle,
        string? subtitle,
        string transcriptWindow,
        string? initialQuote,
        UsageSource usageSource,
        bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        ContentDialog dlg = null!;
        CancellationTokenSource? activeCts = null;

        var body = new StackPanel { Spacing = 12, Padding = new Thickness(20, 18, 20, 18) };
        body.Children.Add(YYChrome.MakeDialogHeader(
            title: "问书伴",
            subtitle: string.IsNullOrWhiteSpace(subtitle) ? mediaTitle : $"{mediaTitle} · {subtitle}",
            onClose: () =>
            {
                try { activeCts?.Cancel(); } catch { }
                dlg.Hide();
            },
            dark: dark,
            leading: YYIcons.Make("sparkle", 16, ThemeHelper.Brush(tc.Accent))));

        if (!string.IsNullOrWhiteSpace(initialQuote))
        {
            body.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(tc.Edge),
                BorderThickness = new Thickness(2, 0, 0, 0),
                Padding = new Thickness(12, 8, 12, 8),
                Child = L10n.Skip(new TextBlock
                {
                    Text = $"「{initialQuote.Trim()}」",
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                    MaxLines = 3,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }),
            });
        }

        var answerTb = new TextBlock
        {
            Text = library.Companion.IsConfigured
                ? L10n.T("结合当前正在收听的文稿片段向书伴提问，例如提炼要点、解释概念或梳理上下文。")
                : L10n.T("尚未配置书伴服务，请在「设置 › 书伴」中配置 API Key 或本机模型。"),
            FontSize = 13,
            LineHeight = 21,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = true,
        };
        var answerScroll = new ScrollViewer
        {
            MaxHeight = 280,
            MinHeight = 96,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = answerTb,
        };
        body.Children.Add(new Border
        {
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12, 10, 12, 10),
            Child = answerScroll,
        });

        var inputBox = new TextBox
        {
            PlaceholderText = L10n.T("输入你的问题，按 Enter 发送…"),
            Text = string.IsNullOrWhiteSpace(initialQuote) ? "" : L10n.T("请结合上下文解读这段内容。"),
            AcceptsReturn = false,
            FontSize = 13,
            IsEnabled = library.Companion.IsConfigured,
        };
        body.Children.Add(inputBox);

        var footer = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        string lastReply = "";

        var copyBtn = YYChrome.MakeDialogButton(L10n.T("复制回答"), () =>
        {
            if (!string.IsNullOrWhiteSpace(lastReply))
                CopyToClipboard(lastReply);
        }, dark, library.Prefs.Tint, kind: "secondary");
        copyBtn.IsEnabled = false;
        footer.Children.Add(copyBtn);

        Button sendBtn = null!;
        async Task SendAsync()
        {
            string q = (inputBox.Text ?? "").Trim();
            if (string.IsNullOrEmpty(q) || !library.Companion.IsConfigured) return;

            try { activeCts?.Cancel(); } catch { }
            activeCts?.Dispose();
            activeCts = new CancellationTokenSource();
            var ct = activeCts.Token;

            sendBtn.IsEnabled = false;
            copyBtn.IsEnabled = false;
            answerTb.Foreground = ThemeHelper.Brush(p.T1);
            answerTb.Text = L10n.T("书伴正在思考…");

            string sysPrompt =
                $"你是语阅的 AI 书伴，正在陪伴用户收听《{mediaTitle}》。请严格基于提供的当前文稿片段，用{CompanionClient.ReplyLanguage}清晰、简洁、有条理地回答用户问题，不编造未出现的内容。";
            string userPrompt = string.IsNullOrWhiteSpace(initialQuote)
                ? $"【当前收听文稿片段】\n{transcriptWindow}\n\n【用户问题】\n{q}"
                : $"【当前收听文稿片段】\n{transcriptWindow}\n\n【用户选中的原句】\n{initialQuote}\n\n【用户问题】\n{q}";

            try
            {
                string reply = await library.Companion.ChatAsync(
                    userPrompt,
                    sysPrompt,
                    maxTokens: 1024,
                    fast: false,
                    source: usageSource,
                    ct: ct,
                    onStreamRaw: partial =>
                    {
                        if (!ct.IsCancellationRequested && !string.IsNullOrEmpty(partial))
                            answerTb.DispatcherQueue.TryEnqueue(() => answerTb.Text = partial);
                    });
                if (!ct.IsCancellationRequested)
                {
                    lastReply = reply.Trim();
                    answerTb.Text = string.IsNullOrEmpty(lastReply) ? L10n.T("未收到回答，请重试。") : lastReply;
                    copyBtn.IsEnabled = !string.IsNullOrEmpty(lastReply);
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested)
                {
                    answerTb.Foreground = ThemeHelper.Brush(p.Danger);
                    answerTb.Text = UserErrorFormatter.Format(ex, "书伴暂时无法回应，请检查网络或书伴设置");
                }
            }
            finally
            {
                sendBtn.IsEnabled = library.Companion.IsConfigured;
            }
        }

        sendBtn = YYChrome.MakeDialogButton(L10n.T("提问"), () => _ = SendAsync(), dark, library.Prefs.Tint, kind: "primary");
        sendBtn.IsEnabled = library.Companion.IsConfigured;
        footer.Children.Add(sendBtn);
        body.Children.Add(footer);

        inputBox.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter && sendBtn.IsEnabled)
            {
                e.Handled = true;
                _ = SendAsync();
            }
        };

        dlg = YYChrome.CreateFluentDialog(xamlRoot, dark, width: 520, body: body, maxHeight: 620, tint: library.Prefs.Tint);
        dlg.Closed += (_, _) =>
        {
            try { activeCts?.Cancel(); } catch { }
            activeCts?.Dispose();
            activeCts = null;
        };

        await dlg.ShowSafeAsync(library.Prefs.Tint);
    }
}
