using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.Text;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// Windows WinUI 3 UI for Read-Aloud Highlight modes/colors (<c>朗读高亮</c>) and
/// Text Coloring Rules (<c>着色规则</c>), aligned with Apple (<c>ReadHighlightPicker.swift</c>,
/// <c>ColorRules.swift</c>) and Android (<c>ReadHighlightPicker.kt</c>, <c>ColorRulesSheet.kt</c>).
/// All color resolution, rule matching, live preview, and persistence live in <c>yuyue-core</c>.
/// </summary>
public static class ColorRulesDialog
{
    private static readonly (string Open, string Close, string Label)[] QuickDelimiters =
    [
        ("“", "”", "“ ”"),
        ("「", "」", "「 」"),
        ("《", "》", "《 》"),
        ("（", "）", "（ ）"),
        ("【", "】", "【 】"),
        ("\"", "\"", "\" \""),
        ("『", "』", "『 』"),
    ];

    private static readonly Color AutoLightInk = Color.FromArgb(255, 31, 92, 196);
    private static readonly Color AutoDarkInk = Color.FromArgb(255, 123, 182, 250);

    private static readonly (ReadHighlightStyle Style, string Title, string Hint)[] ReadHighlightModes =
    [
        (ReadHighlightStyle.Text, "文字变色", "朗读中的句子直接变色，干净无下划线"),
        (ReadHighlightStyle.Fill, "底色高亮", "柔和荧光底色贴合字高，醒目不刺眼"),
        (ReadHighlightStyle.Sweep, "流光扫读", "柔光底色随声音进度流畅推进"),
        (ReadHighlightStyle.Focus, "聚光专注", "柔化周围文字，视线自然聚焦当前句"),
        (ReadHighlightStyle.Line, "墨线", "经典细墨线随声音在句底生长"),
    ];

    private static readonly (ColorRuleStyle Style, string Title)[] RuleStyles =
    [
        (ColorRuleStyle.Text, "纯变色"),
        (ColorRuleStyle.Tint, "淡底色"),
        (ColorRuleStyle.Underline, "细下划线"),
    ];

    public static string ReadHighlightCss(ReadHighlightStyle? style) => style switch
    {
        ReadHighlightStyle.Fill => "fill",
        ReadHighlightStyle.Sweep => "sweep",
        ReadHighlightStyle.Focus => "focus",
        ReadHighlightStyle.Line => "line",
        _ => "text",
    };

    public static string ReadHighlightLabel(ReadHighlightStyle? style) => style switch
    {
        ReadHighlightStyle.Fill => L10n.T("底色高亮"),
        ReadHighlightStyle.Sweep => L10n.T("流光扫读"),
        ReadHighlightStyle.Focus => L10n.T("聚光专注"),
        ReadHighlightStyle.Line => L10n.T("墨线"),
        _ => L10n.T("文字变色"),
    };

    public static Color ResolveReadHighlightDot(string? colorSpec, ReadHighlightStyle? style, bool dark)
    {
        var fallback = (style ?? ReadHighlightStyle.Text) == ReadHighlightStyle.Line
            ? (dark ? Color.FromArgb(255, 200, 148, 86) : Color.FromArgb(255, 138, 75, 24))
            : (dark ? AutoDarkInk : AutoLightInk);
        return ResolvePreviewInk(colorSpec, null, dark, fallback);
    }

    public static string ReadHighlightColorLabel(string? colorSpec)
    {
        if (string.IsNullOrWhiteSpace(colorSpec)) return L10n.T("跟随纸色");
        try
        {
            var found = YuyueCoreMethods.ColorPalette()
                .FirstOrDefault(sw => string.Equals(sw.Id, colorSpec, StringComparison.OrdinalIgnoreCase));
            if (found is not null) return L10n.T(found.Name);
        }
        catch { }
        return colorSpec.ToUpperInvariant();
    }

    public static async Task ShowReadHighlightDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        Action onChanged)
    {
        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        ContentDialog? dlgRef = null;

        var body = new StackPanel { Spacing = 12 };
        var header = new StackPanel { Spacing = 2 };
        header.Children.Add(new TextBlock
        {
            Text = L10n.T("朗读高亮"),
            FontSize = 15,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        header.Children.Add(new TextBlock
        {
            Text = L10n.T("作用于全部书 · 自动适配日夜纸色"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
        });
        body.Children.Add(header);
        body.Children.Add(BuildReadHighlightSettingsPanel(library, dark, onChanged));

        var okBtn = YYChrome.MakeDialogButton(L10n.T("好了"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, "warm", height: 34, horizontalPadding: 20);
        okBtn.HorizontalAlignment = HorizontalAlignment.Right;
        body.Children.Add(okBtn);

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 460, body, tint: library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
    }

    public static string? InkColorsCss(string? colorSpec)
    {
        if (string.IsNullOrWhiteSpace(colorSpec)) return null;
        try
        {
            var pair = YuyueCoreMethods.ResolveColorPair(colorSpec, null);
            return $"--yy-read-l:{pair.Light};--yy-read-d:{pair.Dark};--yy-read-bg-l:{pair.BgLight};--yy-read-bg-d:{pair.BgDark}";
        }
        catch
        {
            return null;
        }
    }

    private static Color WithAlpha(Color c, byte alpha) => Color.FromArgb(alpha, c.R, c.G, c.B);

    private static Color ResolvePreviewInk(string? spec, string? darkOverride, bool previewDark, Color autoFallback)
    {
        if (string.IsNullOrWhiteSpace(spec)) return autoFallback;
        try
        {
            var pair = YuyueCoreMethods.ResolveColorPair(spec, darkOverride);
            return CustomPaperDialog.ParseHexColor(previewDark ? pair.Dark : pair.Light, autoFallback);
        }
        catch
        {
            return autoFallback;
        }
    }

    private static string DefaultRuleName(ColorRule rule) => rule.Kind switch
    {
        ColorRuleKind.Pair => !string.IsNullOrEmpty(rule.Pattern) && !string.IsNullOrEmpty(rule.Close)
            ? $"{rule.Pattern}…{rule.Close}"
            : L10n.T("符号着色"),
        ColorRuleKind.Keyword => !string.IsNullOrEmpty(rule.Pattern) ? rule.Pattern : L10n.T("词句着色"),
        ColorRuleKind.Regex => !string.IsNullOrEmpty(rule.Pattern) ? rule.Pattern : L10n.T("正则着色"),
        _ => L10n.T("着色规则"),
    };

    private static string RuleSampleBadgeText(ColorRule rule) => rule.Kind switch
    {
        ColorRuleKind.Pair => rule.IncludeDelimiters
            ? $"{rule.Pattern}{L10n.T("字")}{rule.Close}"
            : $"{rule.Pattern}{L10n.T("色")}{rule.Close}",
        ColorRuleKind.Keyword => string.IsNullOrWhiteSpace(rule.Pattern)
            ? L10n.T("词句")
            : (rule.Pattern.Length > 5 ? rule.Pattern[..5] + "…" : rule.Pattern),
        ColorRuleKind.Regex => ".*",
        _ => L10n.T("文"),
    };

    // =========================================================================
    // 1. Shared Swatch Strip (Auto + 8 curated swatches + native ColorPicker)
    // =========================================================================

    private static UIElement BuildColorSwatchStrip(
        ColorSwatch[] palette,
        string? selected,
        bool allowAuto,
        bool dark,
        YYTint tint,
        Action<string?> onPick)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        bool isAuto = allowAuto && string.IsNullOrWhiteSpace(selected);
        bool isKnownPreset = !string.IsNullOrWhiteSpace(selected)
            && palette.Any(sw => string.Equals(sw.Id, selected, StringComparison.OrdinalIgnoreCase));
        bool isCustom = !string.IsNullOrWhiteSpace(selected) && !isKnownPreset;

        var items = new List<FrameworkElement>();

        if (allowAuto)
        {
            var autoDot = new Border
            {
                Width = 18,
                Height = 18,
                CornerRadius = new CornerRadius(9),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Background = new LinearGradientBrush
                {
                    StartPoint = new Point(0, 0),
                    EndPoint = new Point(1, 1),
                    GradientStops =
                    {
                        new GradientStop { Color = AutoLightInk, Offset = 0.0 },
                        new GradientStop { Color = AutoLightInk, Offset = 0.49 },
                        new GradientStop { Color = AutoDarkInk, Offset = 0.51 },
                        new GradientStop { Color = AutoDarkInk, Offset = 1.0 },
                    },
                },
            };
            var autoBtn = new Button
            {
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(6, 0, 8, 0),
                CornerRadius = new CornerRadius(14),
                Background = ThemeHelper.Brush(isAuto ? tc.Soft : p.Inset),
                BorderBrush = ThemeHelper.Brush(isAuto ? tc.Accent : p.Line),
                BorderThickness = new Thickness(isAuto ? 1.5 : 1),
                UseSystemFocusVisuals = false,
                Content = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 5,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children =
                    {
                        autoDot,
                        new TextBlock
                        {
                            Text = L10n.T("自动"),
                            FontSize = 11.5,
                            FontWeight = isAuto ? FontWeights.SemiBold : FontWeights.Normal,
                            Foreground = ThemeHelper.Brush(isAuto ? tc.Accent : p.T2),
                            VerticalAlignment = VerticalAlignment.Center,
                        },
                    },
                },
            };
            ToolTipService.SetToolTip(autoBtn, L10n.T("随纸张主题自动配色"));
            autoBtn.Click += (_, _) => onPick(null);
            items.Add(autoBtn);
        }

        foreach (var sw in palette)
        {
            var swCap = sw;
            bool sel = string.Equals(selected, swCap.Id, StringComparison.OrdinalIgnoreCase);
            Color dotCol = CustomPaperDialog.ParseHexColor(dark ? swCap.Dark : swCap.Light, tc.Accent);
            var ring = new Border
            {
                Width = 26,
                Height = 26,
                CornerRadius = new CornerRadius(13),
                BorderBrush = ThemeHelper.Brush(sel ? tc.Accent : Colors.Transparent),
                BorderThickness = new Thickness(sel ? 2 : 0),
                Padding = new Thickness(2),
                Child = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(dotCol),
                    BorderBrush = ThemeHelper.Brush(WithAlpha(dark ? Colors.White : Colors.Black, 36)),
                    BorderThickness = new Thickness(0.75),
                },
            };
            var btn = new Button
            {
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(14),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = ring,
            };
            ToolTipService.SetToolTip(btn, L10n.T(swCap.Name));
            btn.Click += (_, _) => onPick(swCap.Id);
            items.Add(btn);
        }

        // Custom color picker pill
        Color customCol = isCustom
            ? CustomPaperDialog.ParseHexColor(selected!, tc.Accent)
            : (dark ? Color.FromArgb(255, 160, 148, 214) : Color.FromArgb(255, 115, 73, 158));
        var customBtn = new Button
        {
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(6, 0, 8, 0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(isCustom ? tc.Soft : p.Inset),
            BorderBrush = ThemeHelper.Brush(isCustom ? tc.Accent : p.Line),
            BorderThickness = new Thickness(isCustom ? 1.5 : 1),
            UseSystemFocusVisuals = false,
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                VerticalAlignment = VerticalAlignment.Center,
                Children =
                {
                    new Border
                    {
                        Width = 14,
                        Height = 14,
                        CornerRadius = new CornerRadius(7),
                        Background = isCustom
                            ? ThemeHelper.Brush(customCol)
                            : new LinearGradientBrush
                            {
                                StartPoint = new Point(0, 0),
                                EndPoint = new Point(1, 1),
                                GradientStops =
                                {
                                    new GradientStop { Color = Color.FromArgb(255, 198, 72, 68), Offset = 0.0 },
                                    new GradientStop { Color = Color.FromArgb(255, 224, 158, 46), Offset = 0.35 },
                                    new GradientStop { Color = Color.FromArgb(255, 58, 154, 108), Offset = 0.7 },
                                    new GradientStop { Color = Color.FromArgb(255, 58, 106, 184), Offset = 1.0 },
                                },
                            },
                    },
                    new TextBlock
                    {
                        Text = isCustom ? selected!.ToUpperInvariant() : L10n.T("自选"),
                        FontSize = 11.5,
                        FontWeight = isCustom ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(isCustom ? tc.Accent : p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    },
                },
            },
        };
        customBtn.Click += (_, _) =>
        {
            Flyout? fly = null;
            Color working = customCol;
            var picker = new ColorPicker
            {
                Color = working,
                ColorSpectrumShape = ColorSpectrumShape.Ring,
                IsAlphaEnabled = false,
                IsColorSliderVisible = true,
                IsColorChannelTextInputVisible = false,
                IsHexInputVisible = true,
                IsMoreButtonVisible = false,
                MinWidth = 240,
            };
            var applyBtn = YYChrome.MakeDialogButton(L10n.T("应用颜色"), () =>
            {
                var c = picker.Color;
                string hex = $"#{c.R:X2}{c.G:X2}{c.B:X2}";
                fly?.Hide();
                onPick(hex);
            }, dark, tint, "primary", height: 30, horizontalPadding: 14, stretch: true);

            var panel = new StackPanel
            {
                Spacing = 10,
                Padding = new Thickness(12),
                Background = ThemeHelper.Brush(p.Card),
                RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
                Children = { picker, applyBtn },
            };
            fly = new Flyout
            {
                ShouldConstrainToRootBounds = true,
                FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
                Content = panel,
            };
            fly.ShowAt(customBtn);
        };
        items.Add(customBtn);

        // Two neat horizontal rows if needed so it never clips horizontally
        var row1 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var row2 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        int split = allowAuto ? 6 : 5;
        for (int i = 0; i < items.Count; i++)
        {
            if (i < split) row1.Children.Add(items[i]);
            else row2.Children.Add(items[i]);
        }

        var wrap = new StackPanel { Spacing = 6 };
        wrap.Children.Add(row1);
        if (row2.Children.Count > 0) wrap.Children.Add(row2);
        return wrap;
    }

    // =========================================================================
    // 2. Read-Aloud Highlight Settings Panel (Settings -> 朗读 & TTS Flyout)
    // =========================================================================

    public static FrameworkElement BuildReadHighlightSettingsPanel(
        LibraryService library,
        bool dark,
        Action onChanged,
        bool compact = false)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        ColorSwatch[] palette;
        try { palette = YuyueCoreMethods.ColorPalette(); } catch { palette = []; }

        bool previewDark = dark;
        var root = new StackPanel { Spacing = compact ? 10 : 12 };

        void Rebuild()
        {
            root.Children.Clear();
            var rs = library.GetReaderSettings();
            var curStyle = rs.ReadHighlight ?? ReadHighlightStyle.Text;
            string? curColor = string.IsNullOrWhiteSpace(rs.ReadHighlightColor) ? null : rs.ReadHighlightColor;

            // --- Live Day / Night Miniature Paper Preview ---
            Color paperBg = previewDark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
            Color paperInk = previewDark ? YYPapers.Kaminight.Ink : YYPapers.Kami.Ink;
            Color paperLine = previewDark ? WithAlpha(Colors.White, 28) : WithAlpha(Colors.Black, 22);
            Color defaultInk = curStyle == ReadHighlightStyle.Line
                ? (previewDark ? Color.FromArgb(255, 200, 148, 86) : Color.FromArgb(255, 138, 75, 24))
                : (previewDark ? AutoDarkInk : AutoLightInk);
            Color hlInk = ResolvePreviewInk(curColor, null, previewDark, defaultInk);
            Color hlFill = WithAlpha(hlInk, (byte)(previewDark ? 72 : 54));

            var previewCard = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(paperBg),
                BorderBrush = ThemeHelper.Brush(paperLine),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 14, 12),
            };
            var previewStack = new StackPanel { Spacing = 8 };

            var previewTop = new Grid();
            previewTop.Children.Add(new TextBlock
            {
                Text = $"{L10n.T("朗读效果预览")} · {ReadHighlightLabel(curStyle)}",
                FontSize = 11,
                Foreground = ThemeHelper.Brush(WithAlpha(paperInk, 148)),
                VerticalAlignment = VerticalAlignment.Center,
            });

            var dayNightBar = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                HorizontalAlignment = HorizontalAlignment.Right,
            };
            Button MakeThemeChip(bool isNight, string icon, string label)
            {
                bool active = previewDark == isNight;
                var b = new Button
                {
                    Height = 22,
                    MinHeight = 22,
                    Padding = new Thickness(7, 0, 7, 0),
                    CornerRadius = new CornerRadius(11),
                    Background = ThemeHelper.Brush(active ? WithAlpha(paperInk, 26) : Colors.Transparent),
                    BorderBrush = ThemeHelper.Brush(active ? WithAlpha(paperInk, 60) : WithAlpha(paperInk, 24)),
                    BorderThickness = new Thickness(0.75),
                    UseSystemFocusVisuals = false,
                    Content = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 3,
                        Children =
                        {
                            YYIcons.Make(icon, 10.5, ThemeHelper.Brush(active ? paperInk : WithAlpha(paperInk, 150))),
                            new TextBlock
                            {
                                Text = L10n.T(label),
                                FontSize = 10.5,
                                Foreground = ThemeHelper.Brush(active ? paperInk : WithAlpha(paperInk, 150)),
                                VerticalAlignment = VerticalAlignment.Center,
                            },
                        },
                    },
                };
                b.Click += (_, _) => { previewDark = isNight; Rebuild(); };
                return b;
            }
            dayNightBar.Children.Add(MakeThemeChip(false, "sun", "日"));
            dayNightBar.Children.Add(MakeThemeChip(true, "moon", "夜"));
            previewTop.Children.Add(dayNightBar);
            previewStack.Children.Add(previewTop);

            // Miniature prose lines
            var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
            double inactiveOpacity = curStyle == ReadHighlightStyle.Focus ? 0.34 : 0.88;
            previewStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.T("窗外细雨敲打着青瓦，案头一盏暖灯映着书页。"),
                FontFamily = serif,
                FontSize = compact ? 12.5 : 13.5,
                Foreground = ThemeHelper.Brush(paperInk),
                Opacity = inactiveOpacity,
                TextWrapping = TextWrapping.Wrap,
            }));

            string activeSentence = L10n.T("翻开一卷旧书，字句便随声律缓缓流淌出来。");
            FrameworkElement activeVisual;
            switch (curStyle)
            {
                case ReadHighlightStyle.Line:
                {
                    var linePanel = new StackPanel { Spacing = 2, HorizontalAlignment = HorizontalAlignment.Left };
                    linePanel.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = activeSentence,
                        FontFamily = serif,
                        FontSize = compact ? 12.5 : 13.5,
                        Foreground = ThemeHelper.Brush(paperInk),
                        TextWrapping = TextWrapping.Wrap,
                    }));
                    linePanel.Children.Add(new Border
                    {
                        Height = 2,
                        CornerRadius = new CornerRadius(1),
                        Background = ThemeHelper.Brush(hlInk),
                    });
                    activeVisual = linePanel;
                    break;
                }
                case ReadHighlightStyle.Fill:
                {
                    activeVisual = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = ThemeHelper.Brush(hlFill),
                        Padding = new Thickness(5, 2, 5, 2),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = activeSentence,
                            FontFamily = serif,
                            FontSize = compact ? 12.5 : 13.5,
                            Foreground = ThemeHelper.Brush(paperInk),
                            TextWrapping = TextWrapping.Wrap,
                        }),
                    };
                    break;
                }
                case ReadHighlightStyle.Sweep:
                {
                    var sweepBg = new LinearGradientBrush
                    {
                        StartPoint = new Point(0, 0.5),
                        EndPoint = new Point(1, 0.5),
                        GradientStops =
                        {
                            new GradientStop { Color = hlFill, Offset = 0.0 },
                            new GradientStop { Color = hlFill, Offset = 0.65 },
                            new GradientStop { Color = WithAlpha(hlInk, (byte)(previewDark ? 24 : 18)), Offset = 0.66 },
                            new GradientStop { Color = WithAlpha(hlInk, (byte)(previewDark ? 24 : 18)), Offset = 1.0 },
                        },
                    };
                    activeVisual = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = sweepBg,
                        Padding = new Thickness(5, 2, 5, 2),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = activeSentence,
                            FontFamily = serif,
                            FontSize = compact ? 12.5 : 13.5,
                            Foreground = ThemeHelper.Brush(paperInk),
                            TextWrapping = TextWrapping.Wrap,
                        }),
                    };
                    break;
                }
                case ReadHighlightStyle.Focus:
                {
                    activeVisual = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = ThemeHelper.Brush(WithAlpha(hlInk, (byte)(previewDark ? 44 : 32))),
                        Padding = new Thickness(5, 2, 5, 2),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = activeSentence,
                            FontFamily = serif,
                            FontSize = compact ? 12.5 : 13.5,
                            FontWeight = FontWeights.Medium,
                            Foreground = ThemeHelper.Brush(curColor is not null ? hlInk : paperInk),
                            TextWrapping = TextWrapping.Wrap,
                        }),
                    };
                    break;
                }
                case ReadHighlightStyle.Text:
                default:
                {
                    activeVisual = L10n.Skip(new TextBlock
                    {
                        Text = activeSentence,
                        FontFamily = serif,
                        FontSize = compact ? 12.5 : 13.5,
                        Foreground = ThemeHelper.Brush(hlInk),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    break;
                }
            }
            previewStack.Children.Add(activeVisual);
            previewCard.Child = previewStack;
            root.Children.Add(previewCard);

            // --- 5 Visual Style Glyph Tiles (Single Clean Row) ---
            var tileGrid = new Grid { ColumnSpacing = 6 };
            for (int c = 0; c < ReadHighlightModes.Length; c++)
                tileGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            Color glyphAccent = ResolveReadHighlightDot(curColor, curStyle, dark);
            for (int i = 0; i < ReadHighlightModes.Length; i++)
            {
                var (st, title, hint) = ReadHighlightModes[i];
                var stCap = st;
                bool sel = curStyle == st;

                FrameworkElement glyph = st switch
                {
                    ReadHighlightStyle.Text => new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                        Children =
                        {
                            L10n.Skip(new TextBlock { Text = "文", FontFamily = serif, FontSize = 12.5, Foreground = ThemeHelper.Brush(WithAlpha(p.T1, 115)) }),
                            L10n.Skip(new TextBlock { Text = "字色", FontFamily = serif, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(glyphAccent) }),
                        },
                    },
                    ReadHighlightStyle.Fill => new Border
                    {
                        CornerRadius = new CornerRadius(4),
                        Background = ThemeHelper.Brush(WithAlpha(glyphAccent, (byte)(dark ? 72 : 52))),
                        Padding = new Thickness(6, 1, 6, 1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Child = L10n.Skip(new TextBlock { Text = "高亮", FontFamily = serif, FontSize = 12, Foreground = ThemeHelper.Brush(p.T1) }),
                    },
                    ReadHighlightStyle.Sweep => new Border
                    {
                        CornerRadius = new CornerRadius(4),
                        Padding = new Thickness(6, 1, 6, 1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Background = new LinearGradientBrush
                        {
                            StartPoint = new Point(0, 0.5),
                            EndPoint = new Point(1, 0.5),
                            GradientStops =
                            {
                                new GradientStop { Color = WithAlpha(glyphAccent, (byte)(dark ? 76 : 56)), Offset = 0.0 },
                                new GradientStop { Color = WithAlpha(glyphAccent, (byte)(dark ? 76 : 56)), Offset = 0.62 },
                                new GradientStop { Color = WithAlpha(glyphAccent, (byte)(dark ? 22 : 16)), Offset = 0.63 },
                                new GradientStop { Color = WithAlpha(glyphAccent, (byte)(dark ? 22 : 16)), Offset = 1.0 },
                            },
                        },
                        Child = L10n.Skip(new TextBlock { Text = "流光", FontFamily = serif, FontSize = 12, Foreground = ThemeHelper.Brush(p.T1) }),
                    },
                    ReadHighlightStyle.Focus => new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 3,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                        Children =
                        {
                            new Border { Width = 6, Height = 2, CornerRadius = new CornerRadius(1), Background = ThemeHelper.Brush(p.T3), Opacity = 0.35, VerticalAlignment = VerticalAlignment.Center },
                            L10n.Skip(new TextBlock { Text = "聚焦", FontFamily = serif, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) }),
                            new Border { Width = 6, Height = 2, CornerRadius = new CornerRadius(1), Background = ThemeHelper.Brush(p.T3), Opacity = 0.35, VerticalAlignment = VerticalAlignment.Center },
                        },
                    },
                    ReadHighlightStyle.Line => new StackPanel
                    {
                        Spacing = 2,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Children =
                        {
                            L10n.Skip(new TextBlock { Text = "墨线", FontFamily = serif, FontSize = 12, Foreground = ThemeHelper.Brush(p.T1), HorizontalAlignment = HorizontalAlignment.Center }),
                            new Border { Width = 24, Height = 2, CornerRadius = new CornerRadius(1), Background = ThemeHelper.Brush(glyphAccent) },
                        },
                    },
                    _ => L10n.Skip(new TextBlock { Text = "文", FontSize = 13 }),
                };

                var tileInner = new StackPanel
                {
                    Spacing = 4,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Children =
                    {
                        new Grid { Height = 24, HorizontalAlignment = HorizontalAlignment.Center, Children = { glyph } },
                        new TextBlock
                        {
                            Text = L10n.T(title),
                            FontSize = 11,
                            FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                            Foreground = ThemeHelper.Brush(sel ? tc.Accent : p.T2),
                            HorizontalAlignment = HorizontalAlignment.Center,
                        },
                    },
                };

                var tileBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Height = compact ? 54 : 58,
                    Padding = new Thickness(4, 6, 4, 6),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(sel ? tc.Soft : p.Inset),
                    BorderBrush = ThemeHelper.Brush(sel ? glyphAccent : p.Line),
                    BorderThickness = new Thickness(sel ? 1.5 : 0.75),
                    UseSystemFocusVisuals = false,
                    Content = tileInner,
                };
                ToolTipService.SetToolTip(tileBtn, L10n.T(hint));
                tileBtn.Click += (_, _) =>
                {
                    var cur = library.GetReaderSettings();
                    library.SaveReaderSettings(cur with { ReadHighlight = stCap });
                    onChanged();
                    Rebuild();
                };
                Grid.SetColumn(tileBtn, i);
                tileGrid.Children.Add(tileBtn);
            }
            root.Children.Add(tileGrid);

            // --- Color Swatch Strip ---
            var colorBlock = new StackPanel { Spacing = 6 };
            colorBlock.Children.Add(new TextBlock
            {
                Text = L10n.T("高亮颜色"),
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T2),
            });
            colorBlock.Children.Add(BuildColorSwatchStrip(palette, curColor, allowAuto: true, dark, library.Prefs.Tint, picked =>
            {
                var cur = library.GetReaderSettings();
                library.SaveReaderSettings(cur with { ReadHighlightColor = picked });
                onChanged();
                Rebuild();
            }));
            root.Children.Add(colorBlock);
        }

        Rebuild();
        return root;
    }

    // =========================================================================
    // 3. Text Coloring Rules Dialog (List + Live Editor + Common Presets)
    // =========================================================================

    public static async Task<bool> ShowColorRulesDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string? bookId,
        string? bookTitle,
        Action? onChanged = null)
    {
        bool anyChanged = false;
        void NotifyChanged()
        {
            anyChanged = true;
            try { onChanged?.Invoke(); } catch { }
        }

        bool hasBook = !string.IsNullOrWhiteSpace(bookId);
        bool scopeBook = hasBook;
        string subMode = "list"; // list | edit | common
        ColorRule? editingRule = null;
        List<ColorRule> removedRules = [];
        Guid removedToken = Guid.Empty;
        CancellationTokenSource? previewCts = null;

        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        ColorSwatch[] palette;
        try { palette = YuyueCoreMethods.ColorPalette(); } catch { palette = []; }

        ContentDialog? dlgRef = null;
        var host = new Grid();

        void TriggerUndoExpiry(Guid token)
        {
            _ = Task.Run(async () =>
            {
                await Task.Delay(5000);
                host.DispatcherQueue?.TryEnqueue(() =>
                {
                    if (removedToken == token && removedRules.Count > 0)
                    {
                        removedRules.Clear();
                        if (subMode == "list") RenderHost();
                    }
                });
            });
        }

        void RenderHost()
        {
            previewCts?.Cancel();
            host.Children.Clear();
            if (subMode == "edit" && editingRule is not null)
                host.Children.Add(BuildEditorView(editingRule));
            else if (subMode == "common")
                host.Children.Add(BuildCommonView());
            else
                host.Children.Add(BuildListView());
            L10n.ApplyTree(host);
        }

        Border MakeRuleBadge(ColorRule rule, bool badgeDark)
        {
            Color col = ResolvePreviewInk(rule.Color, rule.DarkColor, badgeDark, tint.Accent);
            Color badgePaper = badgeDark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
            Color badgeBg = rule.Style == ColorRuleStyle.Tint
                ? WithAlpha(col, (byte)(badgeDark ? 52 : 34))
                : badgePaper;
            var tb = L10n.Skip(new TextBlock
            {
                Text = RuleSampleBadgeText(rule),
                FontFamily = rule.Kind == ColorRuleKind.Regex
                    ? new FontFamily(YYFontFamily.Mono.WindowsFamily())
                    : serif,
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(col),
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            if (rule.Style == ColorRuleStyle.Underline)
                tb.TextDecorations = TextDecorations.Underline;

            return new Border
            {
                MinWidth = 46,
                Height = 28,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(badgeBg),
                BorderBrush = ThemeHelper.Brush(WithAlpha(col, (byte)(badgeDark ? 90 : 75))),
                BorderThickness = new Thickness(0.75),
                VerticalAlignment = VerticalAlignment.Center,
                Child = tb,
            };
        }

        void MoveRule(ColorRule[] current, int fromIdx, int toIdx)
        {
            if (toIdx < 0 || toIdx >= current.Length || fromIdx == toIdx) return;
            var list = current.ToList();
            var moved = list[fromIdx];
            list.RemoveAt(fromIdx);
            list.Insert(toIdx, moved);

            double? before = toIdx > 0 ? list[toIdx - 1].Order : null;
            double? after = toIdx < list.Count - 1 ? list[toIdx + 1].Order : null;
            double newOrder = (before, after) switch
            {
                (double b, double a) => (b + a) / 2.0,
                (double b, null) => b + 1.0,
                (null, double a) => a - 1.0,
                _ => moved.Order,
            };
            try { library.Core.MoveColorRule(moved.Id, newOrder); } catch { }
        }

        // ---------- Sub-view: List ----------
        UIElement BuildListView()
        {
            ColorRule[] mine = [];
            ColorRule[] shared = [];
            if (hasBook)
            {
                try { mine = library.Core.ColorRules(bookId); } catch { mine = []; }
            }
            try { shared = library.Core.ColorRules(null); } catch { shared = []; }
            var rules = (hasBook && scopeBook) ? mine : shared;

            var root = new StackPanel { Spacing = 12, Padding = new Thickness(22, 18, 22, 18) };
            root.Children.Add(YYChrome.MakeDialogHeader(
                "着色规则",
                hasBook ? bookTitle : L10n.T("全部书"),
                () => dlgRef?.Hide(),
                dark,
                titleSize: 18));

            if (hasBook)
            {
                var segGrid = new Grid { ColumnSpacing = 3 };
                segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                Button MakeScopeSeg(int col, bool isBook, string label, int count)
                {
                    bool on = scopeBook == isBook;
                    var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                    sp.Children.Add(new TextBlock { Text = L10n.T(label), FontSize = 12.5, FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(on ? p.T1 : p.T2) });
                    sp.Children.Add(L10n.Skip(new TextBlock { Text = count.ToString(), FontSize = 12, Foreground = ThemeHelper.Brush(p.T3) }));
                    var b = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Height = 30,
                        MinHeight = 30,
                        CornerRadius = new CornerRadius(8),
                        BorderThickness = new Thickness(0),
                        Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                        UseSystemFocusVisuals = false,
                        Content = sp,
                    };
                    b.Click += (_, _) => { scopeBook = isBook; RenderHost(); };
                    Grid.SetColumn(b, col);
                    return b;
                }
                segGrid.Children.Add(MakeScopeSeg(0, true, "这本书", mine.Length));
                segGrid.Children.Add(MakeScopeSeg(1, false, "全部书", shared.Length));
                root.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(3),
                    Child = segGrid,
                });
            }

            var groupStack = new StackPanel { Spacing = 0 };
            if (rules.Length == 0)
            {
                var emptyBox = new StackPanel { Spacing = 10, Padding = new Thickness(14, 14, 14, 14) };
                emptyBox.Children.Add(new TextBlock
                {
                    Text = (hasBook && scopeBook)
                        ? L10n.T("这本书还没有着色规则，点下方常用预设即可一键试用：")
                        : L10n.T("还没有着色规则，点下方常用预设即可一键试用："),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });

                CommonColorRule[] starters = [];
                try { starters = library.Core.CommonColorRules(); } catch { }
                if (starters.Length > 0)
                {
                    var chipGrid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
                    chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    int show = Math.Min(4, starters.Length);
                    for (int r = 0; r < (show + 1) / 2; r++)
                        chipGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                    for (int i = 0; i < show; i++)
                    {
                        var st = starters[i];
                        var stCol = ResolvePreviewInk(st.Rule.Color, st.Rule.DarkColor, dark, tint.Accent);
                        var chipContent = new StackPanel
                        {
                            Orientation = Orientation.Horizontal,
                            Spacing = 8,
                            VerticalAlignment = VerticalAlignment.Center,
                            Children =
                            {
                                new Border
                                {
                                    Padding = new Thickness(6, 2, 6, 2),
                                    CornerRadius = new CornerRadius(5),
                                    Background = ThemeHelper.Brush(WithAlpha(stCol, (byte)(dark ? 44 : 26))),
                                    Child = L10n.Skip(new TextBlock
                                    {
                                        Text = $"{st.Rule.Pattern}…{st.Rule.Close}",
                                        FontFamily = serif,
                                        FontSize = 11.5,
                                        FontWeight = FontWeights.SemiBold,
                                        Foreground = ThemeHelper.Brush(stCol),
                                    }),
                                },
                                new TextBlock
                                {
                                    Text = L10n.T(st.Title),
                                    FontSize = 12,
                                    Foreground = ThemeHelper.Brush(p.T1),
                                    VerticalAlignment = VerticalAlignment.Center,
                                    TextTrimming = TextTrimming.CharacterEllipsis,
                                },
                            },
                        };
                        var chipBtn = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Left,
                            Padding = new Thickness(9, 7, 9, 7),
                            CornerRadius = new CornerRadius(8),
                            Background = ThemeHelper.Brush(p.Inset),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.75),
                            UseSystemFocusVisuals = false,
                            Content = chipContent,
                        };
                        chipBtn.Click += (_, _) =>
                        {
                            try
                            {
                                library.Core.SaveColorRule(st.Rule with { Id = "", Book = (hasBook && scopeBook) ? bookId : null, Enabled = true });
                                NotifyChanged();
                                RenderHost();
                            }
                            catch { }
                        };
                        Grid.SetRow(chipBtn, i / 2);
                        Grid.SetColumn(chipBtn, i % 2);
                        chipGrid.Children.Add(chipBtn);
                    }
                    emptyBox.Children.Add(chipGrid);
                }
                groupStack.Children.Add(emptyBox);
            }

            for (int i = 0; i < rules.Length; i++)
            {
                if (i > 0)
                    groupStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });

                int idx = i;
                var rule = rules[i];
                var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(12, 9, 10, 9), Opacity = rule.Enabled ? 1.0 : 0.55 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var badge = MakeRuleBadge(rule, dark);
                row.Children.Add(badge);

                var infoStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                string displayName = string.IsNullOrWhiteSpace(rule.Name) ? DefaultRuleName(rule) : rule.Name;
                infoStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = displayName,
                    FontSize = 12.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(rule.Enabled ? p.T1 : p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                string desc = rule.Kind switch
                {
                    ColorRuleKind.Pair => $"{rule.Pattern}…{rule.Close} · {(rule.IncludeDelimiters ? L10n.T("含符号") : L10n.T("仅内部文字"))}",
                    ColorRuleKind.Keyword => $"{L10n.T("词句")} · {rule.Pattern}",
                    ColorRuleKind.Regex => $"{L10n.T("正则")} · {rule.Pattern}",
                    _ => rule.Pattern,
                };
                infoStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = desc,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                var editBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Padding = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = infoStack,
                };
                editBtn.Click += (_, _) => { editingRule = rule; subMode = "edit"; RenderHost(); };
                Grid.SetColumn(editBtn, 1);
                row.Children.Add(editBtn);

                if (rules.Length > 1)
                {
                    var orderBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                    var upBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↑", Width = 22, Height = 24, FontSize = 11, IsEnabled = idx > 0 };
                    upBtn.Click += (_, _) => { MoveRule(rules, idx, idx - 1); NotifyChanged(); RenderHost(); };
                    var downBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↓", Width = 22, Height = 24, FontSize = 11, IsEnabled = idx < rules.Length - 1 };
                    downBtn.Click += (_, _) => { MoveRule(rules, idx, idx + 1); NotifyChanged(); RenderHost(); };
                    orderBtns.Children.Add(upBtn);
                    orderBtns.Children.Add(downBtn);
                    Grid.SetColumn(orderBtns, 2);
                    row.Children.Add(orderBtns);
                }

                var sw = new ToggleSwitch { IsOn = rule.Enabled, MinWidth = 0, OnContent = "", OffContent = "", VerticalAlignment = VerticalAlignment.Center };
                sw.Toggled += (_, _) =>
                {
                    try { library.Core.SetColorRuleEnabled(rule.Id, sw.IsOn); NotifyChanged(); RenderHost(); } catch { }
                };
                Grid.SetColumn(sw, 3);
                row.Children.Add(sw);

                var delBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = "✕",
                    Width = 24,
                    Height = 24,
                    FontSize = 11,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                delBtn.Click += (_, _) =>
                {
                    try
                    {
                        library.Core.DeleteColorRule(rule.Id);
                        NotifyChanged();
                        removedRules = [rule];
                        removedToken = Guid.NewGuid();
                        TriggerUndoExpiry(removedToken);
                        RenderHost();
                    }
                    catch { }
                };
                Grid.SetColumn(delBtn, 4);
                row.Children.Add(delBtn);

                var ctx = new MenuFlyout();
                var editMi = new MenuFlyoutItem { Text = L10n.T("编辑") };
                editMi.Click += (_, _) => { editingRule = rule; subMode = "edit"; RenderHost(); };
                var delMi = new MenuFlyoutItem { Text = L10n.T("删掉"), Foreground = ThemeHelper.Brush(p.Danger) };
                delMi.Click += (_, _) =>
                {
                    try
                    {
                        library.Core.DeleteColorRule(rule.Id);
                        NotifyChanged();
                        removedRules = [rule];
                        removedToken = Guid.NewGuid();
                        TriggerUndoExpiry(removedToken);
                        RenderHost();
                    }
                    catch { }
                };
                ctx.Items.Add(editMi);
                ctx.Items.Add(delMi);
                row.ContextFlyout = ctx;

                groupStack.Children.Add(row);
            }

            if (removedRules.Count > 0)
            {
                groupStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                var undoGrid = new Grid { Padding = new Thickness(12, 8, 12, 8), ColumnSpacing = 8 };
                undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                string removedName = string.IsNullOrWhiteSpace(removedRules[0].Name) ? DefaultRuleName(removedRules[0]) : removedRules[0].Name;
                string msg = removedRules.Count == 1
                    ? $"{L10n.T("已删除")} “{removedName}”"
                    : $"{L10n.T("已删除")} {removedRules.Count}";
                undoGrid.Children.Add(L10n.Skip(new TextBlock { Text = msg, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
                var undoBtn = new Button
                {
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(6, 2, 6, 2),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                    Content = L10n.T("撤销"),
                };
                undoBtn.Click += (_, _) =>
                {
                    foreach (var r in removedRules)
                    {
                        try { library.Core.RestoreColorRule(r.Id); } catch { }
                    }
                    removedRules.Clear();
                    NotifyChanged();
                    RenderHost();
                };
                Grid.SetColumn(undoBtn, 1);
                undoGrid.Children.Add(undoBtn);
                groupStack.Children.Add(undoGrid);
            }

            groupStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
            var addRuleBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(12, 9, 12, 9),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(tint.Accent),
                UseSystemFocusVisuals = false,
                Content = L10n.T("＋ 新建着色规则"),
            };
            addRuleBtn.Click += (_, _) =>
            {
                editingRule = new ColorRule(
                    Id: "",
                    Book: (hasBook && scopeBook) ? bookId : null,
                    Name: "",
                    Kind: ColorRuleKind.Pair,
                    Pattern: "“",
                    Close: "”",
                    IncludeDelimiters: false,
                    Color: "indigo",
                    DarkColor: null,
                    Style: ColorRuleStyle.Text,
                    Enabled: true,
                    Order: 0);
                subMode = "edit";
                RenderHost();
            };
            groupStack.Children.Add(addRuleBtn);

            root.Children.Add(new ScrollViewer
            {
                MaxHeight = 310,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = groupStack,
                },
            });

            if (hasBook && scopeBook && shared.Length > 0)
            {
                var crossBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(12, 9, 12, 9),
                    CornerRadius = new CornerRadius(11),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.5),
                    UseSystemFocusVisuals = false,
                };
                var xg = new Grid();
                xg.Children.Add(L10n.Skip(new TextBlock { Text = $"{L10n.T("全部书的")} {shared.Length} {L10n.T("条规则也在生效")}", FontSize = 12, Foreground = ThemeHelper.Brush(p.T1) }));
                xg.Children.Add(new TextBlock { Text = L10n.T("看看 ›"), FontSize = 11, Foreground = ThemeHelper.Brush(tint.Accent), HorizontalAlignment = HorizontalAlignment.Right });
                crossBtn.Content = xg;
                crossBtn.Click += (_, _) => { scopeBook = false; RenderHost(); };
                root.Children.Add(crossBtn);
            }

            root.Children.Add(new TextBlock
            {
                Text = L10n.T("规则靠上的优先着色，仅改变文字视觉样式，不改动书本原文与排版，且随日间 / 夜间纸张自动适配亮度。"),
                FontSize = 11.5,
                LineHeight = 18,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });

            var footRow = new Grid { Margin = new Thickness(0, 4, 0, 0) };
            var commonPill = YYChrome.MakeDialogButton(L10n.T("＋ 常用规则"), () => { subMode = "common"; RenderHost(); }, dark, library.Prefs.Tint, "secondary", height: 34, horizontalPadding: 14);
            commonPill.HorizontalAlignment = HorizontalAlignment.Left;
            var donePill = YYChrome.MakeDialogButton(L10n.T("好了"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, "warm", height: 34, horizontalPadding: 20);
            donePill.HorizontalAlignment = HorizontalAlignment.Right;
            footRow.Children.Add(commonPill);
            footRow.Children.Add(donePill);
            root.Children.Add(footRow);

            return root;
        }

        // ---------- Sub-view: Live Editor ----------
        UIElement BuildEditorView(ColorRule initial)
        {
            bool isNew = string.IsNullOrEmpty(initial.Id);
            var draft = initial;
            bool previewDark = dark;
            ColorRulePreview? lastPreview = null;

            var root = new StackPanel { Spacing = 10, Padding = new Thickness(22, 18, 22, 18) };
            root.Children.Add(YYChrome.MakeDialogHeader(
                isNew ? "新建着色规则" : "编辑着色规则",
                hasBook ? bookTitle : L10n.T("全部书"),
                () => { subMode = "list"; RenderHost(); },
                dark,
                titleSize: 18));

            // Sticky live paper preview host
            var previewHost = new Border();
            root.Children.Add(previewHost);

            var bodyStack = new StackPanel { Spacing = 12, Padding = new Thickness(0, 2, 8, 4) };

            // Kind segmented bar
            var kindHost = new Border();
            bodyStack.Children.Add(kindHost);

            // Dynamic match inputs area (Pair / Keyword / Regex)
            var matchHost = new StackPanel { Spacing = 8 };
            bodyStack.Children.Add(matchHost);

            // Color & Style section
            var appearanceHost = new StackPanel { Spacing = 10 };
            bodyStack.Children.Add(appearanceHost);

            // Name & Scope
            var nameBox = new TextBox
            {
                Header = L10n.T("规则名称（可选）"),
                Text = draft.Name,
                PlaceholderText = L10n.T("例如：对话引号、书名、主角名"),
            };
            nameBox.TextChanged += (_, _) => draft = draft with { Name = nameBox.Text };
            bodyStack.Children.Add(nameBox);

            var scopeHost = new Border();
            if (hasBook) bodyStack.Children.Add(scopeHost);

            var bodyScroll = new ScrollViewer
            {
                MaxHeight = 360,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = bodyStack,
            };
            root.Children.Add(bodyScroll);

            var errTb = new TextBlock { FontSize = 11.5, Foreground = ThemeHelper.Brush(p.Danger), Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };
            root.Children.Add(errTb);

            var btnRow = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 2, 0, 0) };
            btnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            btnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            if (!isNew)
            {
                var delBtn = YYChrome.MakeDialogButton(L10n.T("删掉"), () =>
                {
                    try
                    {
                        library.Core.DeleteColorRule(draft.Id);
                        NotifyChanged();
                        removedRules = [draft];
                        removedToken = Guid.NewGuid();
                        TriggerUndoExpiry(removedToken);
                        subMode = "list";
                        RenderHost();
                    }
                    catch { }
                }, dark, library.Prefs.Tint, "secondary", height: 34, horizontalPadding: 14);
                delBtn.Foreground = ThemeHelper.Brush(p.Danger);
                btnRow.Children.Add(delBtn);
            }

            var saveBtn = YYChrome.MakeDialogButton(L10n.T("保存规则"), () =>
            {
                if (string.IsNullOrEmpty(draft.Pattern)) return;
                if (draft.Kind == ColorRuleKind.Pair && string.IsNullOrEmpty(draft.Close)) return;
                try
                {
                    var toSave = draft with
                    {
                        Name = string.IsNullOrWhiteSpace(draft.Name) ? DefaultRuleName(draft) : draft.Name.Trim(),
                    };
                    var saved = library.Core.SaveColorRule(toSave);
                    if (hasBook) scopeBook = saved.Book is not null;
                    NotifyChanged();
                    subMode = "list";
                    RenderHost();
                }
                catch (CoreException.Invalid inv) { errTb.Text = inv.detail; errTb.Visibility = Visibility.Visible; }
                catch (Exception ex) { errTb.Text = ex.Message; errTb.Visibility = Visibility.Visible; }
            }, dark, library.Prefs.Tint, "primary", height: 34, horizontalPadding: 18, stretch: true);
            if (isNew)
            {
                Grid.SetColumn(saveBtn, 0);
                Grid.SetColumnSpan(saveBtn, 2);
            }
            else
            {
                Grid.SetColumn(saveBtn, 1);
            }
            btnRow.Children.Add(saveBtn);
            root.Children.Add(btnRow);

            void RenderPreview()
            {
                Color paperBg = previewDark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
                Color paperInk = previewDark ? YYPapers.Kaminight.Ink : YYPapers.Kami.Ink;
                Color paperLine = previewDark ? WithAlpha(Colors.White, 28) : WithAlpha(Colors.Black, 22);
                Color hlInk = ResolvePreviewInk(draft.Color, draft.DarkColor, previewDark, tint.Accent);
                Color hlBg = WithAlpha(hlInk, (byte)(previewDark ? 52 : 34));

                var stack = new StackPanel { Spacing = 8 };
                var top = new Grid();

                string statusText;
                Color statusCol = WithAlpha(paperInk, 155);
                if (lastPreview?.Error is { Length: > 0 } err)
                {
                    statusText = err;
                    statusCol = p.Danger;
                }
                else if (lastPreview is { Count: > 0 } pv)
                {
                    statusText = hasBook
                        ? (pv.More ? $"{L10n.T("本书命中")} {pv.Count}+ {L10n.T("处")}" : $"{L10n.T("本书命中")} {pv.Count} {L10n.T("处")}")
                        : L10n.T("示例预览");
                    statusCol = hlInk;
                }
                else
                {
                    statusText = string.IsNullOrEmpty(draft.Pattern) ? L10n.T("输入匹配内容查看效果") : L10n.T("未匹配到内容");
                }
                top.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = statusText,
                    FontSize = 11,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(statusCol),
                    VerticalAlignment = VerticalAlignment.Center,
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                var dnBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right };
                Button MakeChip(bool isNight, string icon, string lbl)
                {
                    bool act = previewDark == isNight;
                    var b = new Button
                    {
                        Height = 22,
                        MinHeight = 22,
                        Padding = new Thickness(7, 0, 7, 0),
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(act ? WithAlpha(paperInk, 26) : Colors.Transparent),
                        BorderBrush = ThemeHelper.Brush(act ? WithAlpha(paperInk, 60) : WithAlpha(paperInk, 24)),
                        BorderThickness = new Thickness(0.75),
                        UseSystemFocusVisuals = false,
                        Content = new StackPanel
                        {
                            Orientation = Orientation.Horizontal,
                            Spacing = 3,
                            Children =
                            {
                                YYIcons.Make(icon, 10.5, ThemeHelper.Brush(act ? paperInk : WithAlpha(paperInk, 150))),
                                new TextBlock { Text = L10n.T(lbl), FontSize = 10.5, Foreground = ThemeHelper.Brush(act ? paperInk : WithAlpha(paperInk, 150)), VerticalAlignment = VerticalAlignment.Center },
                            },
                        },
                    };
                    b.Click += (_, _) => { previewDark = isNight; RenderPreview(); };
                    return b;
                }
                dnBar.Children.Add(MakeChip(false, "sun", "日"));
                dnBar.Children.Add(MakeChip(true, "moon", "夜"));
                top.Children.Add(dnBar);
                stack.Children.Add(top);

                if (lastPreview?.First is { } sample)
                {
                    var rtb = new RichTextBlock
                    {
                        FontFamily = serif,
                        FontSize = 14,
                        LineHeight = 24,
                        Foreground = ThemeHelper.Brush(paperInk),
                        IsTextSelectionEnabled = false,
                    };
                    var para = new Paragraph();
                    if (!string.IsNullOrEmpty(sample.Lead))
                        para.Inlines.Add(new Run { Text = sample.Lead });

                    if (draft.Style == ColorRuleStyle.Tint)
                    {
                        var pill = new Border
                        {
                            CornerRadius = new CornerRadius(4),
                            Background = ThemeHelper.Brush(hlBg),
                            Padding = new Thickness(4, 0, 4, 1),
                            Child = L10n.Skip(new TextBlock
                            {
                                Text = sample.Matched,
                                FontFamily = serif,
                                FontSize = 14,
                                Foreground = ThemeHelper.Brush(hlInk),
                                TextWrapping = TextWrapping.Wrap,
                                MaxWidth = 380,
                            }),
                        };
                        para.Inlines.Add(new InlineUIContainer { Child = pill });
                    }
                    else
                    {
                        var run = new Run
                        {
                            Text = sample.Matched,
                            Foreground = ThemeHelper.Brush(hlInk),
                        };
                        if (draft.Style == ColorRuleStyle.Underline)
                            run.TextDecorations = TextDecorations.Underline;
                        para.Inlines.Add(run);
                    }

                    if (!string.IsNullOrEmpty(sample.Tail))
                        para.Inlines.Add(new Run { Text = sample.Tail });
                    rtb.Blocks.Add(para);
                    stack.Children.Add(L10n.Skip(rtb));
                }
                else
                {
                    stack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = L10n.T("他说：“夜色温柔，正好翻开下一章。”"),
                        FontFamily = serif,
                        FontSize = 13.5,
                        Foreground = ThemeHelper.Brush(WithAlpha(paperInk, 130)),
                        TextWrapping = TextWrapping.Wrap,
                    }));
                }

                previewHost.Child = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(paperBg),
                    BorderBrush = ThemeHelper.Brush(paperLine),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(14, 10, 14, 12),
                    Child = stack,
                };
            }

            void SchedulePreview(bool immediate = false)
            {
                previewCts?.Cancel();
                previewCts = new CancellationTokenSource();
                var token = previewCts.Token;
                var snap = draft;
                _ = Task.Run(async () =>
                {
                    if (!immediate)
                    {
                        try { await Task.Delay(160, token); }
                        catch (TaskCanceledException) { return; }
                    }
                    if (token.IsCancellationRequested) return;
                    ColorRulePreview? pv = null;
                    try { pv = library.Core.PreviewColorRule(hasBook ? bookId : null, snap); } catch { }
                    if (token.IsCancellationRequested) return;
                    host.DispatcherQueue?.TryEnqueue(() =>
                    {
                        if (token.IsCancellationRequested) return;
                        lastPreview = pv;
                        errTb.Visibility = Visibility.Collapsed;
                        RenderPreview();
                    });
                }, token);
            }

            void RenderKindAndMatch()
            {
                string curKind = draft.Kind switch
                {
                    ColorRuleKind.Keyword => "keyword",
                    ColorRuleKind.Regex => "regex",
                    _ => "pair",
                };
                kindHost.Child = YYChrome.MakeSegmentedBar(
                    [("pair", "符号包裹"), ("keyword", "指定词句"), ("regex", "正则表达式")],
                    curKind,
                    k =>
                    {
                        var nextKind = k switch
                        {
                            "keyword" => ColorRuleKind.Keyword,
                            "regex" => ColorRuleKind.Regex,
                            _ => ColorRuleKind.Pair,
                        };
                        if (nextKind == draft.Kind) return;
                        draft = nextKind == ColorRuleKind.Pair && string.IsNullOrEmpty(draft.Close)
                            ? draft with { Kind = nextKind, Pattern = "“", Close = "”" }
                            : draft with { Kind = nextKind };
                        RenderKindAndMatch();
                        SchedulePreview(immediate: true);
                    },
                    dark,
                    fontSize: 12,
                    height: 30);

                matchHost.Children.Clear();
                if (draft.Kind == ColorRuleKind.Pair)
                {
                    var chipRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                    foreach (var (open, close, lbl) in QuickDelimiters)
                    {
                        string oCap = open, cCap = close;
                        bool sel = draft.Pattern == oCap && draft.Close == cCap;
                        var b = new Button
                        {
                            Height = 28,
                            MinHeight = 28,
                            Padding = new Thickness(9, 0, 9, 0),
                            CornerRadius = new CornerRadius(14),
                            Background = ThemeHelper.Brush(sel ? tint.Soft : p.Inset),
                            BorderBrush = ThemeHelper.Brush(sel ? tint.Accent : p.Line),
                            BorderThickness = new Thickness(sel ? 1.5 : 0.75),
                            UseSystemFocusVisuals = false,
                            Content = L10n.Skip(new TextBlock
                            {
                                Text = lbl,
                                FontFamily = serif,
                                FontSize = 12,
                                FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                                Foreground = ThemeHelper.Brush(sel ? tint.Accent : p.T1),
                            }),
                        };
                        b.Click += (_, _) =>
                        {
                            draft = draft with { Pattern = oCap, Close = cCap };
                            RenderKindAndMatch();
                            SchedulePreview(immediate: true);
                        };
                        chipRow.Children.Add(b);
                    }
                    matchHost.Children.Add(new ScrollViewer
                    {
                        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                        VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                        Content = chipRow,
                    });

                    var pairGrid = new Grid { ColumnSpacing = 8 };
                    pairGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    pairGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    var openBox = new TextBox { Header = L10n.T("起始符号"), Text = draft.Pattern, PlaceholderText = "“" };
                    var closeBox = new TextBox { Header = L10n.T("结束符号"), Text = draft.Close, PlaceholderText = "”" };
                    openBox.TextChanged += (_, _) => { draft = draft with { Pattern = openBox.Text }; SchedulePreview(); };
                    closeBox.TextChanged += (_, _) => { draft = draft with { Close = closeBox.Text }; SchedulePreview(); };
                    pairGrid.Children.Add(openBox);
                    Grid.SetColumn(closeBox, 1);
                    pairGrid.Children.Add(closeBox);
                    matchHost.Children.Add(pairGrid);

                    matchHost.Children.Add(YYChrome.MakeSegmentedBar(
                        [("inner", "仅内部文字 (字)"), ("include", "含符号 (“字”)")],
                        draft.IncludeDelimiters ? "include" : "inner",
                        v =>
                        {
                            draft = draft with { IncludeDelimiters = v == "include" };
                            SchedulePreview(immediate: true);
                        },
                        dark,
                        fontSize: 11.5,
                        height: 28));
                }
                else if (draft.Kind == ColorRuleKind.Keyword)
                {
                    var kwBox = new TextBox
                    {
                        Header = L10n.T("要着色的词句"),
                        Text = draft.Pattern,
                        PlaceholderText = L10n.T("输入人名、地名或特定短语"),
                    };
                    kwBox.TextChanged += (_, _) => { draft = draft with { Pattern = kwBox.Text }; SchedulePreview(); };
                    matchHost.Children.Add(kwBox);
                }
                else
                {
                    var rxBox = new TextBox
                    {
                        Header = L10n.T("正则表达式"),
                        Text = draft.Pattern,
                        PlaceholderText = "“([^”]+)”",
                        FontFamily = new FontFamily(YYFontFamily.Mono.WindowsFamily()),
                    };
                    rxBox.TextChanged += (_, _) => { draft = draft with { Pattern = rxBox.Text }; SchedulePreview(); };
                    matchHost.Children.Add(rxBox);

                    var capRow = new Grid();
                    capRow.Children.Add(new TextBlock
                    {
                        Text = L10n.T("有括号分组时仅着色第 1 组内容"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var capSw = new ToggleSwitch
                    {
                        IsOn = !draft.IncludeDelimiters,
                        MinWidth = 0,
                        OnContent = "",
                        OffContent = "",
                        HorizontalAlignment = HorizontalAlignment.Right,
                    };
                    capSw.Toggled += (_, _) =>
                    {
                        draft = draft with { IncludeDelimiters = !capSw.IsOn };
                        SchedulePreview(immediate: true);
                    };
                    capRow.Children.Add(capSw);
                    matchHost.Children.Add(capRow);
                }
            }

            void RenderAppearance()
            {
                appearanceHost.Children.Clear();
                appearanceHost.Children.Add(new TextBlock
                {
                    Text = L10n.T("着色颜色"),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                });
                appearanceHost.Children.Add(BuildColorSwatchStrip(palette, draft.Color, allowAuto: false, dark, library.Prefs.Tint, picked =>
                {
                    if (string.IsNullOrWhiteSpace(picked)) return;
                    draft = draft with { Color = picked, DarkColor = null };
                    RenderAppearance();
                    RenderPreview();
                }));

                appearanceHost.Children.Add(new TextBlock
                {
                    Text = L10n.T("视觉样式"),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                });
                var styleGrid = new Grid { ColumnSpacing = 6 };
                for (int i = 0; i < RuleStyles.Length; i++)
                    styleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                Color col = ResolvePreviewInk(draft.Color, draft.DarkColor, dark, tint.Accent);
                for (int i = 0; i < RuleStyles.Length; i++)
                {
                    var (st, lbl) = RuleStyles[i];
                    var stCap = st;
                    bool sel = draft.Style == st;

                    var sampleTb = L10n.Skip(new TextBlock
                    {
                        Text = L10n.T("示例"),
                        FontFamily = serif,
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(col),
                    });
                    if (st == ColorRuleStyle.Underline) sampleTb.TextDecorations = TextDecorations.Underline;
                    FrameworkElement sampleView = st == ColorRuleStyle.Tint
                        ? new Border
                        {
                            CornerRadius = new CornerRadius(4),
                            Background = ThemeHelper.Brush(WithAlpha(col, (byte)(dark ? 52 : 34))),
                            Padding = new Thickness(5, 1, 5, 1),
                            Child = sampleTb,
                        }
                        : sampleTb;

                    var stBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Height = 46,
                        CornerRadius = new CornerRadius(8),
                        Background = ThemeHelper.Brush(sel ? tint.Soft : p.Inset),
                        BorderBrush = ThemeHelper.Brush(sel ? tint.Accent : p.Line),
                        BorderThickness = new Thickness(sel ? 1.5 : 0.75),
                        UseSystemFocusVisuals = false,
                        Content = new StackPanel
                        {
                            Spacing = 2,
                            HorizontalAlignment = HorizontalAlignment.Center,
                            Children =
                            {
                                sampleView,
                                new TextBlock { Text = L10n.T(lbl), FontSize = 10.5, Foreground = ThemeHelper.Brush(sel ? tint.Accent : p.T2), HorizontalAlignment = HorizontalAlignment.Center },
                            },
                        },
                    };
                    stBtn.Click += (_, _) =>
                    {
                        draft = draft with { Style = stCap };
                        RenderAppearance();
                        RenderPreview();
                    };
                    Grid.SetColumn(stBtn, i);
                    styleGrid.Children.Add(stBtn);
                }
                appearanceHost.Children.Add(styleGrid);
            }

            void RenderScope()
            {
                if (!hasBook) return;
                scopeHost.Child = YYChrome.MakeSegmentedBar(
                    [("book", "仅用于这本书"), ("all", "用于全部书")],
                    draft.Book is not null ? "book" : "all",
                    v => draft = draft with { Book = v == "book" ? bookId : null },
                    dark,
                    fontSize: 11.5,
                    height: 28);
            }

            RenderKindAndMatch();
            RenderAppearance();
            RenderScope();
            RenderPreview();
            if (!string.IsNullOrEmpty(draft.Pattern)) SchedulePreview(immediate: true);

            return root;
        }

        // ---------- Sub-view: Common Presets ----------
        UIElement BuildCommonView()
        {
            ColorRule[] existing = [];
            try { existing = library.Core.ColorRules((hasBook && scopeBook) ? bookId : null); } catch { }
            CommonColorRule[] presets = [];
            try { presets = library.Core.CommonColorRules(); } catch { }

            var root = new StackPanel { Spacing = 12, Padding = new Thickness(22, 18, 22, 18) };
            root.Children.Add(YYChrome.MakeDialogHeader(
                (hasBook && scopeBook) ? "加到这本书" : "加到全部书",
                (hasBook && scopeBook) ? bookTitle : null,
                () => { subMode = "list"; RenderHost(); },
                dark,
                titleSize: 18));

            var group = new StackPanel { Spacing = 0 };
            for (int i = 0; i < presets.Length; i++)
            {
                if (i > 0) group.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                var c = presets[i];
                bool added = existing.Any(r => r.Kind == c.Rule.Kind && r.Pattern == c.Rule.Pattern && r.Close == c.Rule.Close);

                var row = new Grid { Padding = new Thickness(12, 10, 12, 10), ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                row.Children.Add(MakeRuleBadge(c.Rule, dark));

                var meta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                meta.Children.Add(new TextBlock { Text = L10n.T(c.Title), FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                meta.Children.Add(new TextBlock { Text = L10n.T(c.Detail), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap });
                Grid.SetColumn(meta, 1);
                row.Children.Add(meta);

                var addBtn = new Button
                {
                    Height = 28,
                    MinHeight = 28,
                    Padding = new Thickness(12, 0, 12, 0),
                    CornerRadius = new CornerRadius(14),
                    Background = ThemeHelper.Brush(added ? p.Inset : p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(added ? 0 : 0.75),
                    Foreground = ThemeHelper.Brush(added ? p.T3 : tint.Accent),
                    FontWeight = FontWeights.SemiBold,
                    FontSize = 11.5,
                    IsEnabled = !added,
                    VerticalAlignment = VerticalAlignment.Center,
                    UseSystemFocusVisuals = false,
                    Content = added ? L10n.T("✓ 已加上") : L10n.T("＋ 加上"),
                };
                addBtn.Click += (_, _) =>
                {
                    try
                    {
                        library.Core.SaveColorRule(c.Rule with { Id = "", Book = (hasBook && scopeBook) ? bookId : null, Enabled = true });
                        NotifyChanged();
                        RenderHost();
                    }
                    catch { }
                };
                Grid.SetColumn(addBtn, 2);
                row.Children.Add(addBtn);
                group.Children.Add(row);
            }

            root.Children.Add(new ScrollViewer
            {
                MaxHeight = 360,
                Content = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                    Child = group,
                },
            });

            var footRow = new Grid { Margin = new Thickness(2, 2, 0, 0) };
            footRow.Children.Add(new TextBlock { Text = L10n.T("加上后随时可以改颜色或关闭"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            var okBtn = YYChrome.MakeDialogButton(L10n.T("好了"), () => { subMode = "list"; RenderHost(); }, dark, library.Prefs.Tint, "warm", height: 34, horizontalPadding: 20);
            okBtn.HorizontalAlignment = HorizontalAlignment.Right;
            footRow.Children.Add(okBtn);
            root.Children.Add(footRow);
            return root;
        }

        RenderHost();

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 500, host, tint: library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        previewCts?.Cancel();
        return anyChanged;
    }
}
