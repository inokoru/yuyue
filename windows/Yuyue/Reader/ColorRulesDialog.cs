using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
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

    internal static readonly (string Insert, string Label, int CursorOffset)[] QuickRegexSymbols =
    [
        ("|", "或", 0),
        ("()", "分组", -1),
        ("[]", "候选字符", -1),
        (".*?", "任意字", 0),
        ("\\d+", "数字", 0),
        ("^", "段首", 0),
        ("$", "段尾", 0),
    ];

    internal static List<string> ParseKeywordTerms(string? raw)
    {
        var outList = new List<string>();
        if (string.IsNullOrEmpty(raw)) return outList;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var line in raw.Split('\n'))
        {
            var term = line.Trim();
            if (term.Length > 0 && seen.Add(term))
                outList.Add(term);
        }
        return outList;
    }

    internal static List<string> SplitPastedKeywordTerms(string? raw)
    {
        var outList = new List<string>();
        if (string.IsNullOrEmpty(raw)) return outList;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var piece in raw.Split(['\n', '|', '、', '，']))
        {
            var term = piece.Trim();
            if (term.Length > 0 && seen.Add(term))
                outList.Add(term);
        }
        return outList;
    }

    internal static string FormatQuickColorDisplayWord(string? raw, int maxLen = 14)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        var parts = raw.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries);
        string singleLine = string.Join(" ", parts.Select(s => s.Trim()).Where(s => s.Length > 0));
        if (singleLine.Length <= maxLen) return singleLine;
        int cut = maxLen;
        if (cut > 0 && char.IsHighSurrogate(singleLine[cut - 1])) cut--;
        return singleLine[..cut] + "…";
    }

    internal static (string Text, int Caret) ApplyRegexSymbol(string current, int selStart, int selLength, string insert, int cursorOffset)
    {
        current ??= "";
        int start = Math.Clamp(selStart, 0, current.Length);
        int end = Math.Clamp(start + Math.Max(0, selLength), start, current.Length);
        string next = current[..start] + insert + current[end..];
        int caret = Math.Clamp(start + insert.Length + cursorOffset, 0, next.Length);
        return (next, caret);
    }

    private sealed class ChipWrapPanel : Panel
    {
        public double HorizontalSpacing { get; set; } = 6;
        public double VerticalSpacing { get; set; } = 6;

        protected override Size MeasureOverride(Size availableSize)
        {
            double maxW = double.IsInfinity(availableSize.Width) || availableSize.Width <= 0 ? 440 : availableSize.Width;
            double x = 0, y = 0, rowH = 0, usedW = 0;
            foreach (var child in Children)
            {
                child.Measure(new Size(maxW, double.PositiveInfinity));
                var sz = child.DesiredSize;
                if (x > 0 && x + sz.Width > maxW)
                {
                    x = 0;
                    y += rowH + VerticalSpacing;
                    rowH = 0;
                }
                usedW = Math.Max(usedW, x + sz.Width);
                x += sz.Width + HorizontalSpacing;
                rowH = Math.Max(rowH, sz.Height);
            }
            return new Size(Math.Min(maxW, usedW), y + rowH);
        }

        protected override Size ArrangeOverride(Size finalSize)
        {
            double maxW = finalSize.Width > 0 ? finalSize.Width : 440;
            double x = 0, y = 0, rowH = 0;
            foreach (var child in Children)
            {
                var sz = child.DesiredSize;
                if (x > 0 && x + sz.Width > maxW)
                {
                    x = 0;
                    y += rowH + VerticalSpacing;
                    rowH = 0;
                }
                child.Arrange(new Rect(x, y, Math.Min(sz.Width, maxW), sz.Height));
                x += sz.Width + HorizontalSpacing;
                rowH = Math.Max(rowH, sz.Height);
            }
            return new Size(maxW, y + rowH);
        }
    }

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
        (ColorRuleStyle.Wave, "波浪线"),
    ];

    /// <summary>
    /// Wraps a sample <see cref="TextBlock"/> with a tight, translucent high-frequency sine wave
    /// matching reader Scheme A (`period=9`, `stroke=0.9`, `opacity=0.55`).
    /// </summary>
    private static FrameworkElement WrapWithFineWave(TextBlock tb, Color col, double approxWidth)
    {
        double w = Math.Max(18, Math.Min(approxWidth, 380));
        var wave = new Microsoft.UI.Xaml.Shapes.Polyline
        {
            Stroke = ThemeHelper.Brush(col),
            StrokeThickness = 1.0,
            Opacity = 0.68,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round,
            Height = 4.6,
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 0),
        };
        const double period = 10.0;
        const double step = 1.25;
        for (double x = 0; x <= w; x += step)
        {
            double y = 2.3 + Math.Sin((x / period) * Math.PI * 2.0) * 1.1;
            wave.Points.Add(new Point(x, y));
        }
        return new StackPanel
        {
            Spacing = 0,
            HorizontalAlignment = tb.HorizontalAlignment,
            VerticalAlignment = VerticalAlignment.Center,
            Children = { tb, wave },
        };
    }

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
        var fallback = (style ?? ReadHighlightStyle.Text) switch
        {
            ReadHighlightStyle.Line => dark ? Color.FromArgb(255, 200, 148, 86) : Color.FromArgb(255, 138, 75, 24),
            ReadHighlightStyle.Fill or ReadHighlightStyle.Sweep or ReadHighlightStyle.Focus =>
                dark ? Color.FromArgb(255, 233, 210, 140) : Color.FromArgb(255, 200, 146, 26),
            _ => dark ? AutoDarkInk : AutoLightInk,
        };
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

        var root = new StackPanel { Spacing = 0 };
        var body = new StackPanel { Spacing = 12, Padding = new Thickness(22, 18, 22, 18) };
        body.Children.Add(YYChrome.MakeDialogHeader(
            "朗读高亮",
            "作用于全部书 · 自动适配日夜纸色",
            () => dlgRef?.Hide(),
            dark,
            titleSize: 16));
        body.Children.Add(BuildReadHighlightSettingsPanel(library, dark, onChanged));
        root.Children.Add(body);

        var okBtn = YYChrome.MakeDialogButton(L10n.T("完成"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, "warm", height: 32, horizontalPadding: 20);
        okBtn.MinWidth = 84;
        okBtn.HorizontalAlignment = HorizontalAlignment.Right;
        root.Children.Add(new Border
        {
            Background = ThemeHelper.Brush(RulesStudioChrome.FooterBg(dark)),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(22, 12, 22, 14),
            Child = okBtn,
        });

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 460, root, tint: library.Prefs.Tint);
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

    public const int GlossPercentMin = 70;
    public const int GlossPercentMax = 160;
    public const int GlossPercentStep = 5;
    public const int DefaultGlossPercent = 100;

    public static int GlossPercent(string? size)
    {
        string trimmed = (size ?? "").Trim().ToLowerInvariant();
        switch (trimmed)
        {
            case "sm": return 85;
            case "md": return 100;
            case "lg": return 115;
            case "xl": return 130;
            case "xxl": return 145;
        }
        string stripped = trimmed.EndsWith("%", StringComparison.Ordinal) ? trimmed[..^1] : trimmed;
        if (double.TryParse(stripped, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double parsed)
            && double.IsFinite(parsed))
        {
            double clamped = Math.Clamp(parsed, GlossPercentMin, GlossPercentMax);
            int snapped = (int)Math.Round(clamped / GlossPercentStep, MidpointRounding.AwayFromZero) * GlossPercentStep;
            return Math.Clamp(snapped, GlossPercentMin, GlossPercentMax);
        }
        return DefaultGlossPercent;
    }

    public static string GlossPresetKey(string? size) => GlossPercent(size) switch
    {
        85 => "sm",
        100 => "md",
        115 => "lg",
        130 => "xl",
        145 => "xxl",
        _ => "",
    };

    public static string FormatGlossStorage(int percent)
    {
        int clamped = Math.Clamp(percent, GlossPercentMin, GlossPercentMax);
        int snapped = Math.Clamp((int)Math.Round(clamped / (double)GlossPercentStep, MidpointRounding.AwayFromZero) * GlossPercentStep,
            GlossPercentMin, GlossPercentMax);
        return snapped switch
        {
            85 => "sm",
            100 => "md",
            115 => "lg",
            130 => "xl",
            145 => "xxl",
            _ => $"{snapped}%",
        };
    }

    public static string NormalizeGlossSize(string? size) => FormatGlossStorage(GlossPercent(size));

    public static string? GlossSizeCss(string? size)
    {
        string norm = NormalizeGlossSize(size);
        return norm == "md" ? null : norm;
    }

    public static string GlossSizeLabel(string? size)
    {
        int pct = GlossPercent(size);
        string? presetTitle = pct switch
        {
            85 => L10n.T("偏小"),
            100 => L10n.T("标准"),
            115 => L10n.T("偏大"),
            130 => L10n.T("大号"),
            145 => L10n.T("特大"),
            _ => null,
        };
        return presetTitle is not null ? $"{presetTitle} · {pct}%" : $"{pct}%";
    }

    public static double GlossPreviewFontSize(string? size) =>
        Math.Round(10.5 * GlossPercent(size) / 100.0, 1, MidpointRounding.AwayFromZero);

    public static string? GlossColorsCss(string? colorSpec)
    {
        if (string.IsNullOrWhiteSpace(colorSpec)) return null;
        try
        {
            var pair = YuyueCoreMethods.ResolveColorPair(colorSpec.Trim(), null);
            return $"--yy-gl-l:{pair.Light};--yy-gl-d:{pair.Dark}";
        }
        catch
        {
            return null;
        }
    }

    public static Color ResolveGlossPreviewColor(string? colorSpec, bool dark, Color fallback) =>
        ResolvePreviewInk(colorSpec, null, dark, fallback);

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

    private static string KeywordPatternSummary(string pattern, int maxShown = 3)
    {
        var terms = ParseKeywordTerms(pattern);
        if (terms.Count == 0) return "";
        if (terms.Count <= maxShown) return string.Join("、", terms);
        return $"{string.Join("、", terms.Take(maxShown))} +{terms.Count - maxShown}";
    }

    private static string DefaultRuleName(ColorRule rule) => rule.Kind switch
    {
        ColorRuleKind.Pair => !string.IsNullOrEmpty(rule.Pattern) && !string.IsNullOrEmpty(rule.Close)
            ? $"{rule.Pattern}…{rule.Close}"
            : L10n.T("符号着色"),
        ColorRuleKind.Keyword => ParseKeywordTerms(rule.Pattern) switch
        {
            { Count: 0 } => L10n.T("指定词句"),
            { Count: <= 2 } ts => string.Join("、", ts),
            var ts => $"{ts[0]}、{ts[1]} {L10n.T("等")} {ts.Count} {L10n.T("词")}",
        },
        ColorRuleKind.Regex => !string.IsNullOrEmpty(rule.Pattern) ? rule.Pattern : L10n.T("正则着色"),
        _ => L10n.T("着色规则"),
    };

    private static string RuleSampleBadgeText(ColorRule rule) => rule.Kind switch
    {
        ColorRuleKind.Pair => rule.IncludeDelimiters
            ? $"{rule.Pattern}{L10n.T("字")}{rule.Close}"
            : $"{rule.Pattern}{L10n.T("色")}{rule.Close}",
        ColorRuleKind.Keyword => ParseKeywordTerms(rule.Pattern).FirstOrDefault() is { Length: > 0 } first
            ? (first.Length > 4 ? first[..4] + "…" : first)
            : L10n.T("词句"),
        ColorRuleKind.Regex => ".*",
        _ => L10n.T("文"),
    };

    // =========================================================================
    // 1. Shared Swatch Strip (Auto + 8 curated swatches + native ColorPicker)
    // =========================================================================

    internal static UIElement BuildColorSwatchStrip(
        ColorSwatch[] palette,
        string? selected,
        bool allowAuto,
        bool dark,
        YYTint tint,
        Action<string?> onPick,
        bool singleRow = false,
        bool? swatchDark = null)
    {
        bool dotDark = swatchDark ?? dark;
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
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(isAuto ? tc.Soft : p.Card),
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
            Color dotCol = CustomPaperDialog.ParseHexColor(dotDark ? swCap.Dark : swCap.Light, tc.Accent);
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
                    BorderBrush = ThemeHelper.Brush(WithAlpha(dotDark ? Colors.White : Colors.Black, 36)),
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
            Padding = new Thickness(7, 0, 9, 0),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(isCustom ? tc.Soft : p.Card),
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

        if (singleRow)
        {
            var single = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            foreach (var it in items) single.Children.Add(it);
            return new ScrollViewer
            {
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = single,
            };
        }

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

    private static Grid BuildRuleStylePicker(
        ColorRuleStyle selected,
        string? colorSpec,
        string? darkColorOverride,
        bool dark,
        YYTint tint,
        FontFamily serif,
        Action<ColorRuleStyle> onPick)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(tint, dark);
        var styleGrid = new Grid { ColumnSpacing = 6 };
        for (int i = 0; i < RuleStyles.Length; i++)
            styleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        Color col = ResolvePreviewInk(colorSpec, darkColorOverride, dark, tc.Accent);
        for (int i = 0; i < RuleStyles.Length; i++)
        {
            var (st, lbl) = RuleStyles[i];
            var stCap = st;
            bool sel = selected == st;

            var sampleTb = L10n.Skip(new TextBlock
            {
                Text = L10n.T("示例"),
                FontFamily = serif,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(col),
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            if (st == ColorRuleStyle.Underline) sampleTb.TextDecorations = TextDecorations.Underline;
            FrameworkElement sampleContent = st == ColorRuleStyle.Wave
                ? WrapWithFineWave(sampleTb, col, 26)
                : sampleTb;
            var sampleView = new Border
            {
                CornerRadius = new CornerRadius(4),
                Background = st == ColorRuleStyle.Tint
                    ? ThemeHelper.Brush(WithAlpha(col, (byte)(dark ? 52 : 34)))
                    : new SolidColorBrush(Colors.Transparent),
                Padding = new Thickness(5, 1, 5, 1),
                HorizontalAlignment = HorizontalAlignment.Center,
                Child = sampleContent,
            };

            var stBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                VerticalContentAlignment = VerticalAlignment.Center,
                Height = 48,
                Padding = new Thickness(6, 4, 6, 4),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(sel ? tc.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(sel ? tc.Accent : p.Line),
                BorderThickness = new Thickness(sel ? 1.5 : 1),
                UseSystemFocusVisuals = false,
                Content = new StackPanel
                {
                    Spacing = 2,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Children =
                    {
                        sampleView,
                        new TextBlock
                        {
                            Text = L10n.T(lbl),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(sel ? tc.Accent : p.T2),
                            HorizontalAlignment = HorizontalAlignment.Center,
                        },
                    },
                },
            };
            stBtn.Click += (_, _) => onPick(stCap);
            Grid.SetColumn(stBtn, i);
            styleGrid.Children.Add(stBtn);
        }
        return styleGrid;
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
            Color defaultInk = curStyle switch
            {
                ReadHighlightStyle.Line => previewDark ? Color.FromArgb(255, 200, 148, 86) : Color.FromArgb(255, 138, 75, 24),
                ReadHighlightStyle.Fill or ReadHighlightStyle.Sweep or ReadHighlightStyle.Focus =>
                    previewDark ? Color.FromArgb(255, 233, 210, 140) : Color.FromArgb(255, 200, 146, 26),
                _ => previewDark ? AutoDarkInk : AutoLightInk,
            };
            Color hlInk = ResolvePreviewInk(curColor, null, previewDark, defaultInk);
            Color hlFill = curColor is null && curStyle is ReadHighlightStyle.Fill or ReadHighlightStyle.Sweep or ReadHighlightStyle.Focus
                ? (previewDark ? Color.FromArgb(62, 233, 210, 140) : Color.FromArgb(218, 239, 227, 184))
                : WithAlpha(hlInk, (byte)(previewDark ? 72 : 54));

            var previewCard = new Border
            {
                CornerRadius = new CornerRadius(8),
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

            var dayNightRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 2,
            };
            Button MakeThemeChip(bool isNight, string icon, string label)
            {
                bool active = previewDark == isNight;
                var b = new Button
                {
                    Height = 22,
                    MinHeight = 22,
                    Padding = new Thickness(7, 0, 7, 0),
                    CornerRadius = new CornerRadius(4),
                    Background = ThemeHelper.Brush(active ? WithAlpha(paperInk, 24) : Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 3,
                        Children =
                        {
                            YYIcons.Make(icon, 10, ThemeHelper.Brush(active ? paperInk : WithAlpha(paperInk, 145))),
                            new TextBlock
                            {
                                Text = L10n.T(label),
                                FontSize = 10.5,
                                Foreground = ThemeHelper.Brush(active ? paperInk : WithAlpha(paperInk, 145)),
                                VerticalAlignment = VerticalAlignment.Center,
                            },
                        },
                    },
                };
                b.Click += (_, _) => { previewDark = isNight; Rebuild(); };
                return b;
            }
            dayNightRow.Children.Add(MakeThemeChip(false, "sun", "日"));
            dayNightRow.Children.Add(MakeThemeChip(true, "moon", "夜"));
            var dayNightBar = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Right,
                CornerRadius = new CornerRadius(6),
                BorderBrush = ThemeHelper.Brush(paperLine),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(2),
                Child = dayNightRow,
            };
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
            int splitAt = Math.Clamp((int)(activeSentence.Length * 0.65), 1, Math.Max(1, activeSentence.Length));
            string spokenPart = activeSentence[..splitAt];
            string unspokenPart = activeSentence[splitAt..];
            FrameworkElement activeVisual;
            switch (curStyle)
            {
                case ReadHighlightStyle.Line:
                {
                    var lineGrid = new Grid { RowSpacing = 2, HorizontalAlignment = HorizontalAlignment.Left };
                    lineGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    lineGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    lineGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(66, GridUnitType.Star) });
                    lineGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34, GridUnitType.Star) });
                    var tb = L10n.Skip(new TextBlock
                    {
                        Text = activeSentence,
                        FontFamily = serif,
                        FontSize = compact ? 12.5 : 13.5,
                        Foreground = ThemeHelper.Brush(paperInk),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    Grid.SetColumnSpan(tb, 2);
                    lineGrid.Children.Add(tb);
                    var bar = new Border
                    {
                        Height = 2,
                        CornerRadius = new CornerRadius(1),
                        Background = ThemeHelper.Brush(hlInk),
                    };
                    Grid.SetRow(bar, 1);
                    Grid.SetColumn(bar, 0);
                    lineGrid.Children.Add(bar);
                    activeVisual = lineGrid;
                    break;
                }
                case ReadHighlightStyle.Fill:
                {
                    var fillBg = new LinearGradientBrush
                    {
                        StartPoint = new Point(0, 0.5),
                        EndPoint = new Point(1, 0.5),
                        GradientStops =
                        {
                            new GradientStop { Color = hlFill, Offset = 0.0 },
                            new GradientStop { Color = hlFill, Offset = 0.66 },
                            new GradientStop { Color = Colors.Transparent, Offset = 0.665 },
                            new GradientStop { Color = Colors.Transparent, Offset = 1.0 },
                        },
                    };
                    activeVisual = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = fillBg,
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
                            new GradientStop { Color = WithAlpha(hlInk, (byte)(previewDark ? 38 : 28)), Offset = 0.0 },
                            new GradientStop { Color = hlFill, Offset = 0.52 },
                            new GradientStop { Color = WithAlpha(hlInk, (byte)(previewDark ? 92 : 76)), Offset = 0.66 },
                            new GradientStop { Color = Colors.Transparent, Offset = 0.665 },
                            new GradientStop { Color = Colors.Transparent, Offset = 1.0 },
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
                    var focusWash = WithAlpha(hlInk, (byte)(previewDark ? 44 : 32));
                    var focusBg = new LinearGradientBrush
                    {
                        StartPoint = new Point(0, 0.5),
                        EndPoint = new Point(1, 0.5),
                        GradientStops =
                        {
                            new GradientStop { Color = focusWash, Offset = 0.0 },
                            new GradientStop { Color = focusWash, Offset = 0.66 },
                            new GradientStop { Color = Colors.Transparent, Offset = 0.665 },
                            new GradientStop { Color = Colors.Transparent, Offset = 1.0 },
                        },
                    };
                    var focusTb = L10n.Skip(new TextBlock
                    {
                        FontFamily = serif,
                        FontSize = compact ? 12.5 : 13.5,
                        FontWeight = FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(paperInk),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    focusTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
                    {
                        Text = spokenPart,
                        Foreground = ThemeHelper.Brush(curColor is not null ? hlInk : paperInk),
                    });
                    focusTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
                    {
                        Text = unspokenPart,
                        Foreground = ThemeHelper.Brush(paperInk),
                    });
                    activeVisual = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = focusBg,
                        Padding = new Thickness(5, 2, 5, 2),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Child = focusTb,
                    };
                    break;
                }
                case ReadHighlightStyle.Text:
                default:
                {
                    var textTb = L10n.Skip(new TextBlock
                    {
                        FontFamily = serif,
                        FontSize = compact ? 12.5 : 13.5,
                        Foreground = ThemeHelper.Brush(paperInk),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    textTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
                    {
                        Text = spokenPart,
                        Foreground = ThemeHelper.Brush(hlInk),
                    });
                    textTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run
                    {
                        Text = unspokenPart,
                        Foreground = ThemeHelper.Brush(paperInk),
                    });
                    activeVisual = textTb;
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
                            L10n.Skip(new TextBlock { Text = "文字", FontFamily = serif, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(glyphAccent) }),
                            L10n.Skip(new TextBlock { Text = "色", FontFamily = serif, FontSize = 12.5, Foreground = ThemeHelper.Brush(WithAlpha(p.T1, 115)) }),
                        },
                    },
                    ReadHighlightStyle.Fill => new Border
                    {
                        CornerRadius = new CornerRadius(3),
                        Background = new LinearGradientBrush
                        {
                            StartPoint = new Point(0, 0.5),
                            EndPoint = new Point(1, 0.5),
                            GradientStops =
                            {
                                new GradientStop { Color = curColor is null ? (dark ? Color.FromArgb(72, 233, 210, 140) : Color.FromArgb(228, 251, 231, 160)) : WithAlpha(glyphAccent, (byte)(dark ? 72 : 52)), Offset = 0.0 },
                                new GradientStop { Color = curColor is null ? (dark ? Color.FromArgb(72, 233, 210, 140) : Color.FromArgb(228, 251, 231, 160)) : WithAlpha(glyphAccent, (byte)(dark ? 72 : 52)), Offset = 0.65 },
                                new GradientStop { Color = Colors.Transparent, Offset = 0.66 },
                                new GradientStop { Color = Colors.Transparent, Offset = 1.0 },
                            },
                        },
                        Padding = new Thickness(6, 1, 6, 1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Child = L10n.Skip(new TextBlock { Text = "高亮", FontFamily = serif, FontSize = 12, Foreground = ThemeHelper.Brush(p.T1) }),
                    },
                    ReadHighlightStyle.Sweep => new Border
                    {
                        CornerRadius = new CornerRadius(3),
                        Padding = new Thickness(6, 1, 6, 1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Background = new LinearGradientBrush
                        {
                            StartPoint = new Point(0, 0.5),
                            EndPoint = new Point(1, 0.5),
                            GradientStops =
                            {
                                new GradientStop { Color = curColor is null ? (dark ? Color.FromArgb(30, 233, 210, 140) : Color.FromArgb(115, 251, 231, 160)) : WithAlpha(glyphAccent, (byte)(dark ? 32 : 24)), Offset = 0.0 },
                                new GradientStop { Color = curColor is null ? (dark ? Color.FromArgb(88, 233, 210, 140) : Color.FromArgb(235, 243, 211, 107)) : WithAlpha(glyphAccent, (byte)(dark ? 86 : 68)), Offset = 0.65 },
                                new GradientStop { Color = Colors.Transparent, Offset = 0.66 },
                                new GradientStop { Color = Colors.Transparent, Offset = 1.0 },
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
        Action? onChanged = null,
        ColorRule? initialDraft = null)
    {
        bool anyChanged = false;
        void NotifyChanged()
        {
            anyChanged = true;
            try { onChanged?.Invoke(); } catch { }
        }

        bool hasBook = !string.IsNullOrWhiteSpace(bookId);
        bool scopeBook = initialDraft is not null && hasBook ? initialDraft.Book is not null : hasBook;
        bool showsCommon = false;
        ColorRule? activeDraft = initialDraft;
        string? selectedRuleId = initialDraft is not null && !string.IsNullOrEmpty(initialDraft.Id) ? initialDraft.Id : null;
        List<ColorRule> removedRules = [];
        Guid removedToken = Guid.Empty;
        CancellationTokenSource? previewCts = null;
        Action? triggerSaveShortcut = null;

        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        ColorSwatch[] palette;
        try { palette = YuyueCoreMethods.ColorPalette(); } catch { palette = []; }

        ContentDialog? dlgRef = null;
        var shell = RulesStudioChrome.CreateStudioShell(dark, out var leftHost, out var rightHost);

        ColorRule[] LoadMine()
        {
            if (!hasBook) return [];
            try { return library.Core.ColorRules(bookId); } catch { return []; }
        }

        ColorRule[] LoadShared()
        {
            try { return library.Core.ColorRules(null); } catch { return []; }
        }

        ColorRule[] ActiveRules(out ColorRule[] mine, out ColorRule[] shared)
        {
            mine = LoadMine();
            shared = LoadShared();
            return (hasBook && scopeBook) ? mine : shared;
        }

        ColorRule MakeSmartBlank(ColorRule[] current)
        {
            var unused = QuickDelimiters.FirstOrDefault(d =>
                !current.Any(r => r.Kind == ColorRuleKind.Pair && r.Pattern == d.Open && r.Close == d.Close));
            string open = string.IsNullOrEmpty(unused.Open) ? "“" : unused.Open;
            string close = string.IsNullOrEmpty(unused.Close) ? "”" : unused.Close;
            string color = current.Length == 0 ? "indigo" : (current.Length % 2 == 1 ? "pine" : "amber");
            return new ColorRule(
                Id: "",
                Book: (hasBook && scopeBook) ? bookId : null,
                Name: "",
                Kind: ColorRuleKind.Pair,
                Pattern: open,
                Close: close,
                IncludeDelimiters: true,
                Color: color,
                DarkColor: null,
                Style: ColorRuleStyle.Text,
                Enabled: true,
                Order: 0);
        }

        void SyncSelection(bool reset = false)
        {
            var rules = ActiveRules(out _, out _);
            if (!reset && activeDraft is not null && string.IsNullOrEmpty(activeDraft.Id) && !showsCommon)
                return;

            if (!reset && !string.IsNullOrEmpty(selectedRuleId))
            {
                var fresh = rules.FirstOrDefault(r => r.Id == selectedRuleId);
                if (fresh is not null)
                {
                    activeDraft = fresh;
                    return;
                }
            }

            if (rules.Length > 0)
            {
                activeDraft = rules[0];
                selectedRuleId = rules[0].Id;
                showsCommon = false;
            }
            else
            {
                activeDraft = null;
                selectedRuleId = null;
                showsCommon = true;
            }
        }

        void TriggerUndoExpiry(Guid token)
        {
            _ = Task.Run(async () =>
            {
                await Task.Delay(5000);
                shell.DispatcherQueue?.TryEnqueue(() =>
                {
                    if (removedToken == token && removedRules.Count > 0)
                    {
                        removedRules.Clear();
                        RenderLeft();
                    }
                });
            });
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
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(col),
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            if (rule.Style == ColorRuleStyle.Underline)
                tb.TextDecorations = TextDecorations.Underline;
            FrameworkElement badgeChild = rule.Style == ColorRuleStyle.Wave
                ? WrapWithFineWave(tb, col, Math.Max(22, tb.Text.Length * 9))
                : tb;

            return new Border
            {
                MinWidth = 42,
                Height = 26,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(badgeBg),
                BorderBrush = ThemeHelper.Brush(WithAlpha(col, (byte)(badgeDark ? 90 : 75))),
                BorderThickness = new Thickness(1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = badgeChild,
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

        void DeleteRule(ColorRule rule)
        {
            try
            {
                library.Core.DeleteColorRule(rule.Id);
                NotifyChanged();
                removedRules = [rule];
                removedToken = Guid.NewGuid();
                TriggerUndoExpiry(removedToken);
                if (selectedRuleId == rule.Id)
                {
                    selectedRuleId = null;
                    activeDraft = null;
                }
                SyncSelection();
                RenderStudio();
            }
            catch { }
        }

        void RenderLeft()
        {
            var rules = ActiveRules(out var mine, out var shared);
            bool isCreating = !showsCommon && activeDraft is not null && string.IsNullOrEmpty(activeDraft.Id);

            var header = RulesStudioChrome.MakeLeftHeader("着色规则", canCreate: !isCreating, () =>
            {
                activeDraft = MakeSmartBlank(rules);
                selectedRuleId = null;
                showsCommon = false;
                RenderStudio();
            }, dark, library.Prefs.Tint);

            var bodyStack = new StackPanel { Spacing = 8, Padding = new Thickness(10, 10, 10, 12) };
            if (hasBook)
            {
                bodyStack.Children.Add(RulesStudioChrome.MakeScopeBar(scopeBook, mine.Length, shared.Length, isBook =>
                {
                    scopeBook = isBook;
                    SyncSelection(reset: true);
                    RenderStudio();
                }, dark));
            }
            else
            {
                bodyStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("作用于全部书"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(4, 0, 4, 2),
                });
            }

            var listStack = new StackPanel { Spacing = 4 };
            if (isCreating && activeDraft is not null)
            {
                string pendingTitle = string.IsNullOrWhiteSpace(activeDraft.Name)
                    ? L10n.T("新建着色规则（未保存）")
                    : activeDraft.Name;
                string pendingSub = activeDraft.Kind == ColorRuleKind.Pair
                    ? $"{activeDraft.Pattern}…{activeDraft.Close}"
                    : activeDraft.Pattern;
                listStack.Children.Add(RulesStudioChrome.MakePendingDraftRow(pendingTitle, pendingSub, dark, library.Prefs.Tint));
            }

            if (rules.Length == 0 && !isCreating)
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("从右侧常用着色规则点「使用」，或点右上角「新建」自定义。"),
                    FontSize = 11.5,
                    LineHeight = 18,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(4, 6, 4, 6),
                });
            }
            else
            {
                for (int i = 0; i < rules.Length; i++)
                {
                    int idx = i;
                    var rule = rules[i];
                    bool sel = !showsCommon && !isCreating && selectedRuleId == rule.Id;

                    var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                    string displayName = string.IsNullOrWhiteSpace(rule.Name) ? DefaultRuleName(rule) : rule.Name;
                    info.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = displayName,
                        FontSize = 12.5,
                        FontWeight = sel ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(rule.Enabled ? p.T1 : p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    string desc = rule.Kind switch
                    {
                        ColorRuleKind.Pair => $"{rule.Pattern}…{rule.Close} · {(rule.IncludeDelimiters ? L10n.T("含符号") : L10n.T("仅内部文字"))}",
                        ColorRuleKind.Keyword => $"{L10n.T("词句")} · {KeywordPatternSummary(rule.Pattern)}",
                        ColorRuleKind.Regex => $"{L10n.T("正则")} · {rule.Pattern}",
                        _ => rule.Pattern,
                    };
                    info.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = desc,
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));

                    listStack.Children.Add(RulesStudioChrome.MakeRuleListItem(
                        selected: sel,
                        enabled: rule.Enabled,
                        leading: MakeRuleBadge(rule, dark),
                        mainContent: info,
                        onSelect: () =>
                        {
                            activeDraft = rule;
                            selectedRuleId = rule.Id;
                            showsCommon = false;
                            RenderStudio();
                        },
                        onToggle: on =>
                        {
                            try
                            {
                                library.Core.SetColorRuleEnabled(rule.Id, on);
                                if (activeDraft?.Id == rule.Id) activeDraft = activeDraft with { Enabled = on };
                                NotifyChanged();
                                RenderLeft();
                            }
                            catch { }
                        },
                        onMoveUp: rules.Length > 1 && idx > 0 ? () => { MoveRule(rules, idx, idx - 1); NotifyChanged(); RenderStudio(); } : null,
                        onMoveDown: rules.Length > 1 && idx < rules.Length - 1 ? () => { MoveRule(rules, idx, idx + 1); NotifyChanged(); RenderStudio(); } : null,
                        onDelete: () => DeleteRule(rule),
                        dark: dark,
                        tint: library.Prefs.Tint,
                        dragId: rules.Length > 1 ? rule.Id : null,
                        onDropRule: srcId =>
                        {
                            int from = Array.FindIndex(rules, r => r.Id == srcId);
                            if (from >= 0 && from != idx)
                            {
                                MoveRule(rules, from, idx);
                                NotifyChanged();
                                RenderStudio();
                            }
                        }));
                }
            }

            if (removedRules.Count > 0)
            {
                string removedName = string.IsNullOrWhiteSpace(removedRules[0].Name) ? DefaultRuleName(removedRules[0]) : removedRules[0].Name;
                string msg = removedRules.Count == 1
                    ? $"{L10n.T("已删除")}「{removedName}」"
                    : $"{L10n.T("已删除")} {removedRules.Count}";
                listStack.Children.Add(RulesStudioChrome.MakeUndoBanner(msg, () =>
                {
                    foreach (var r in removedRules)
                    {
                        try { library.Core.RestoreColorRule(r.Id); } catch { }
                    }
                    string restoredId = removedRules[0].Id;
                    removedRules.Clear();
                    selectedRuleId = restoredId;
                    NotifyChanged();
                    SyncSelection();
                    RenderStudio();
                }, dark, library.Prefs.Tint));
            }

            bodyStack.Children.Add(listStack);

            if (hasBook && scopeBook && shared.Length > 0)
            {
                bodyStack.Children.Add(RulesStudioChrome.MakeCrossScopeHint(
                    $"{L10n.T("全部书的")} {shared.Length} {L10n.T("条也在生效")}",
                    () =>
                    {
                        scopeBook = false;
                        SyncSelection(reset: true);
                        RenderStudio();
                    },
                    dark,
                    library.Prefs.Tint));
            }

            if (rules.Length > 0)
            {
                bodyStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("拖动或右键可调优先级，靠上的优先着色，自动适配日夜纸色。"),
                    FontSize = 10.5,
                    LineHeight = 16,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(4, 2, 4, 0),
                });
            }

            var leftScroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = bodyStack,
            };

            FrameworkElement? leftFooter = showsCommon
                ? null
                : YYChrome.MakeDialogButton(
                    L10n.T("＋ 常用规则"),
                    () =>
                    {
                        showsCommon = true;
                        RenderStudio();
                    },
                    dark,
                    library.Prefs.Tint,
                    kind: "secondary",
                    height: 32,
                    horizontalPadding: 12,
                    stretch: true);

            leftHost.Children.Clear();
            leftHost.Children.Add(RulesStudioChrome.MakeColumnScaffold(header, leftScroll, leftFooter, dark, bottomLeftCorner: true));
            L10n.ApplyTree(leftHost);
        }

        void RenderRightCommon()
        {
            previewCts?.Cancel();
            triggerSaveShortcut = null;
            var rules = ActiveRules(out _, out _);
            CommonColorRule[] presets = [];
            try { presets = library.Core.CommonColorRules(); } catch { }

            var header = RulesStudioChrome.MakeRightHeader(
                (hasBook && scopeBook) ? "加到这本书" : "加到全部书",
                L10n.T("常用着色规则"),
                () => dlgRef?.Hide(),
                dark);

            var group = new StackPanel { Spacing = 0 };
            for (int i = 0; i < presets.Length; i++)
            {
                if (i > 0)
                    group.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.65, Margin = new Thickness(14, 0, 14, 0) });

                var c = presets[i];
                var existingMatch = rules.FirstOrDefault(r => r.Kind == c.Rule.Kind && r.Pattern == c.Rule.Pattern && r.Close == c.Rule.Close);
                bool added = existingMatch is not null;
                Color sampleFg = ResolvePreviewInk(c.Rule.Color, c.Rule.DarkColor, dark, tint.Accent);
                FrameworkElement? sampleView = string.IsNullOrWhiteSpace(c.Sample)
                    ? null
                    : L10n.Skip(new TextBlock
                    {
                        Text = c.Sample,
                        FontFamily = serif,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(sampleFg),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        Margin = new Thickness(0, 1, 0, 0),
                    });

                group.Children.Add(RulesStudioChrome.MakePresetRow(
                    leading: MakeRuleBadge(c.Rule, dark),
                    title: c.Title,
                    detail: c.Detail,
                    added: added,
                    onEditOrUse: () =>
                    {
                        if (existingMatch is not null)
                        {
                            activeDraft = existingMatch;
                            selectedRuleId = existingMatch.Id;
                        }
                        else
                        {
                            activeDraft = c.Rule with { Id = "", Book = (hasBook && scopeBook) ? bookId : null, Enabled = true };
                            selectedRuleId = null;
                        }
                        showsCommon = false;
                        RenderStudio();
                    },
                    onAddDirect: () =>
                    {
                        try
                        {
                            var saved = library.Core.SaveColorRule(c.Rule with { Id = "", Book = (hasBook && scopeBook) ? bookId : null, Enabled = true });
                            selectedRuleId = saved.Id;
                            NotifyChanged();
                            RenderStudio();
                        }
                        catch { }
                    },
                    dark: dark,
                    tint: library.Prefs.Tint,
                    samplePreview: sampleView));
            }

            var contentWrap = new Border
            {
                Padding = new Thickness(18, 14, 18, 16),
                Child = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = group,
                },
            };
            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = contentWrap,
            };

            var footer = new Grid { ColumnSpacing = 8 };
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            footer.Children.Add(new TextBlock
            {
                Text = L10n.T("点「使用」可在右侧调整细节后再保存"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            var footBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            if (rules.Length > 0)
            {
                footBtns.Children.Add(YYChrome.MakeDialogButton(L10n.T("返回编辑"), () =>
                {
                    SyncSelection();
                    showsCommon = false;
                    RenderStudio();
                }, dark, library.Prefs.Tint, kind: "secondary", height: 32, horizontalPadding: 14));
            }
            footBtns.Children.Add(YYChrome.MakeDialogButton(L10n.T("完成"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, kind: "primary", height: 32, horizontalPadding: 18));
            Grid.SetColumn(footBtns, 1);
            footer.Children.Add(footBtns);

            rightHost.Children.Clear();
            rightHost.Children.Add(RulesStudioChrome.MakeColumnScaffold(header, scroll, footer, dark, bottomRightCorner: true));
            L10n.ApplyTree(rightHost);
        }

        void RenderRightEditor(ColorRule initial, bool flashSavedOnMount = false)
        {
            previewCts?.Cancel();
            bool isNew = string.IsNullOrEmpty(initial.Id);
            var draft = initial;
            string pendingKeywordInput = "";
            bool previewDark = dark;
            ColorRulePreview? lastPreview = null;

            ColorRule EffectiveDraft()
            {
                if (draft.Kind != ColorRuleKind.Keyword) return draft;
                var extra = pendingKeywordInput.Trim();
                if (extra.Length == 0) return draft;
                var merged = ParseKeywordTerms(draft.Pattern);
                if (!merged.Contains(extra, StringComparer.Ordinal)) merged.Add(extra);
                return draft with { Pattern = string.Join("\n", merged) };
            }

            var currentRules = ActiveRules(out _, out _);
            int curIdx = isNew ? -1 : Array.FindIndex(currentRules, r => r.Id == initial.Id);
            FrameworkElement? priorityControls = (!isNew && curIdx >= 0 && currentRules.Length > 1)
                ? RulesStudioChrome.MakePriorityControls(
                    curIdx > 0 ? () => { MoveRule(currentRules, curIdx, curIdx - 1); NotifyChanged(); RenderStudio(); } : null,
                    curIdx < currentRules.Length - 1 ? () => { MoveRule(currentRules, curIdx, curIdx + 1); NotifyChanged(); RenderStudio(); } : null,
                    dark)
                : null;

            string headerTitle = isNew
                ? L10n.T("新建着色规则")
                : (string.IsNullOrWhiteSpace(draft.Name) ? DefaultRuleName(draft) : draft.Name);
            var header = RulesStudioChrome.MakeRightHeader(
                headerTitle,
                hasBook ? bookTitle : null,
                () => dlgRef?.Hide(),
                dark,
                skipTitleL10n: !isNew,
                trailingActions: priorityControls);

            var previewHost = new Border { Padding = new Thickness(18, 12, 18, 10) };
            var kindHost = new Border();
            var matchHost = new StackPanel { Spacing = 8 };
            var appearanceHost = new StackPanel { Spacing = 8 };
            var scopeHost = new Border();
            var errTb = new TextBlock
            {
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.Danger),
                Visibility = Visibility.Collapsed,
                TextWrapping = TextWrapping.Wrap,
            };

            Action resetSaveVisual = () => { };
            Action flashSaveVisual = () => { };
            Button saveBtn = null!;

            void UpdateSaveEnabled()
            {
                var eff = EffectiveDraft();
                bool valid = eff.Kind switch
                {
                    ColorRuleKind.Pair => !string.IsNullOrEmpty(eff.Pattern) && !string.IsNullOrEmpty(eff.Close),
                    ColorRuleKind.Keyword => ParseKeywordTerms(eff.Pattern).Count > 0,
                    _ => !string.IsNullOrEmpty(eff.Pattern),
                };
                saveBtn.IsEnabled = valid && string.IsNullOrEmpty(lastPreview?.Error);
            }

            void MarkDraftDirty()
            {
                activeDraft = draft;
                resetSaveVisual();
                UpdateSaveEnabled();
            }

            void PerformSave()
            {
                draft = EffectiveDraft();
                pendingKeywordInput = "";
                if (draft.Kind == ColorRuleKind.Pair && (string.IsNullOrEmpty(draft.Pattern) || string.IsNullOrEmpty(draft.Close))) return;
                if (draft.Kind == ColorRuleKind.Keyword && ParseKeywordTerms(draft.Pattern).Count == 0) return;
                if (draft.Kind == ColorRuleKind.Regex && string.IsNullOrEmpty(draft.Pattern)) return;
                try
                {
                    var toSave = draft with
                    {
                        Name = string.IsNullOrWhiteSpace(draft.Name) ? DefaultRuleName(draft) : draft.Name.Trim(),
                    };
                    var saved = library.Core.SaveColorRule(toSave);
                    if (hasBook) scopeBook = saved.Book is not null;
                    activeDraft = saved;
                    selectedRuleId = saved.Id;
                    NotifyChanged();
                    if (isNew)
                    {
                        RenderLeft();
                        RenderRightEditor(saved, flashSavedOnMount: true);
                    }
                    else
                    {
                        draft = saved;
                        RenderLeft();
                        flashSaveVisual();
                    }
                }
                catch (CoreException.Invalid inv) { errTb.Text = inv.detail; errTb.Visibility = Visibility.Visible; }
                catch (Exception ex) { errTb.Text = UserErrorFormatter.Format(ex, "保存规则失败，请检查填写内容后重试"); errTb.Visibility = Visibility.Visible; }
            }

            var (sBtn, flashSaved, resetSaved) = RulesStudioChrome.MakeSaveButtonWithFeedback("保存", PerformSave, dark, library.Prefs.Tint);
            saveBtn = sBtn;
            flashSaveVisual = flashSaved;
            resetSaveVisual = resetSaved;
            triggerSaveShortcut = PerformSave;

            var nameBox = new TextBox
            {
                Header = L10n.T("规则名称（可选）"),
                Text = draft.Name,
                PlaceholderText = L10n.T("例如：对话引号、书名、主角名"),
            };
            nameBox.TextChanged += (_, _) =>
            {
                draft = draft with { Name = nameBox.Text };
                MarkDraftDirty();
            };

            var formStack = new StackPanel { Spacing = 10, Padding = new Thickness(18, 10, 18, 14) };
            formStack.Children.Add(kindHost);
            formStack.Children.Add(matchHost);
            formStack.Children.Add(appearanceHost);
            formStack.Children.Add(nameBox);
            if (hasBook) formStack.Children.Add(scopeHost);
            formStack.Children.Add(errTb);

            var bodyScroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = formStack,
            };

            // Pin live paper preview sticky above the scrollable form so it is never scrolled off or half-clipped
            var bodyPane = new Grid();
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(previewHost, 0);
            bodyPane.Children.Add(previewHost);
            var previewSep = new Border { Background = ThemeHelper.Brush(p.Line), Opacity = 0.6 };
            Grid.SetRow(previewSep, 1);
            bodyPane.Children.Add(previewSep);
            Grid.SetRow(bodyScroll, 2);
            bodyPane.Children.Add(bodyScroll);

            var footer = new Grid { ColumnSpacing = 8 };
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            if (!isNew)
            {
                var delBtn = YYChrome.MakeSettingsActionButton("删除此规则", () => DeleteRule(draft), dark, destructive: true);
                delBtn.HorizontalAlignment = HorizontalAlignment.Left;
                footer.Children.Add(delBtn);
            }
            else
            {
                footer.Children.Add(new TextBlock
                {
                    Text = L10n.T("保存后即刻生效"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
            }

            var footRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            footRight.Children.Add(YYChrome.MakeDialogButton(L10n.T("关闭"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, kind: "secondary", height: 32, horizontalPadding: 14));
            footRight.Children.Add(saveBtn);
            Grid.SetColumn(footRight, 1);
            footer.Children.Add(footRight);

            void RenderPreview()
            {
                Color paperBg = previewDark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
                Color paperInk = previewDark ? YYPapers.Kaminight.Ink : YYPapers.Kami.Ink;
                Color paperLine = previewDark ? WithAlpha(Colors.White, 28) : WithAlpha(Colors.Black, 22);
                Color hlInk = ResolvePreviewInk(draft.Color, draft.DarkColor, previewDark, tint.Accent);
                Color hlBg = WithAlpha(hlInk, (byte)(previewDark ? 52 : 34));

                var stack = new StackPanel { Spacing = 8 };
                var top = new Grid { ColumnSpacing = 8 };
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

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

                var dnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
                Button MakeChip(bool isNight, string icon, string lbl)
                {
                    bool act = previewDark == isNight;
                    var b = new Button
                    {
                        Height = 22,
                        MinHeight = 22,
                        Padding = new Thickness(7, 0, 7, 0),
                        CornerRadius = new CornerRadius(4),
                        Background = ThemeHelper.Brush(act ? WithAlpha(paperInk, 24) : Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Content = new StackPanel
                        {
                            Orientation = Orientation.Horizontal,
                            Spacing = 3,
                            Children =
                            {
                                YYIcons.Make(icon, 10, ThemeHelper.Brush(act ? paperInk : WithAlpha(paperInk, 145))),
                                new TextBlock { Text = L10n.T(lbl), FontSize = 10.5, Foreground = ThemeHelper.Brush(act ? paperInk : WithAlpha(paperInk, 145)), VerticalAlignment = VerticalAlignment.Center },
                            },
                        },
                    };
                    b.Click += (_, _) => { previewDark = isNight; RenderPreview(); };
                    return b;
                }
                dnRow.Children.Add(MakeChip(false, "sun", "日"));
                dnRow.Children.Add(MakeChip(true, "moon", "夜"));
                var dnTrack = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    BorderBrush = ThemeHelper.Brush(paperLine),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(2),
                    Child = dnRow,
                };
                Grid.SetColumn(dnTrack, 1);
                top.Children.Add(dnTrack);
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
                                MaxWidth = 400,
                            }),
                        };
                        para.Inlines.Add(new InlineUIContainer { Child = pill });
                    }
                    else if (draft.Style == ColorRuleStyle.Wave)
                    {
                        var matchedTb = L10n.Skip(new TextBlock
                        {
                            Text = sample.Matched,
                            FontFamily = serif,
                            FontSize = 14,
                            Foreground = ThemeHelper.Brush(hlInk),
                            HorizontalAlignment = HorizontalAlignment.Left,
                        });
                        para.Inlines.Add(new InlineUIContainer { Child = WrapWithFineWave(matchedTb, hlInk, Math.Max(24, sample.Matched.Length * 13)) });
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
                    CornerRadius = new CornerRadius(8),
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
                var snap = EffectiveDraft();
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
                    shell.DispatcherQueue?.TryEnqueue(() =>
                    {
                        if (token.IsCancellationRequested) return;
                        lastPreview = pv;
                        errTb.Visibility = Visibility.Collapsed;
                        RenderPreview();
                        UpdateSaveEnabled();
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
                        MarkDraftDirty();
                        RenderKindAndMatch();
                        SchedulePreview(immediate: true);
                    },
                    dark,
                    fontSize: 12,
                    height: 30,
                    stretch: true);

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
                            CornerRadius = new CornerRadius(6),
                            Background = ThemeHelper.Brush(sel ? tint.Soft : p.Card),
                            BorderBrush = ThemeHelper.Brush(sel ? tint.Accent : p.Line),
                            BorderThickness = new Thickness(1),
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
                            MarkDraftDirty();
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
                    openBox.TextChanged += (_, _) => { draft = draft with { Pattern = openBox.Text }; MarkDraftDirty(); SchedulePreview(); };
                    closeBox.TextChanged += (_, _) => { draft = draft with { Close = closeBox.Text }; MarkDraftDirty(); SchedulePreview(); };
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
                            MarkDraftDirty();
                            SchedulePreview(immediate: true);
                        },
                        dark,
                        fontSize: 11.5,
                        height: 28,
                        stretch: true));
                }
                else if (draft.Kind == ColorRuleKind.Keyword)
                {
                    var terms = ParseKeywordTerms(draft.Pattern);
                    var inputRow = new Grid { ColumnSpacing = 6 };
                    inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var kwBox = new TextBox
                    {
                        Header = L10n.T("要着色的词句"),
                        Text = pendingKeywordInput,
                        PlaceholderText = terms.Count == 0
                            ? L10n.T("输入人名或词句后按回车，支持添加多个")
                            : L10n.T("继续添加同色词句，按回车确认"),
                    };

                    void CommitKeywordText(string? overrideText = null)
                    {
                        string src = overrideText ?? kwBox.Text;
                        bool hasDelims = src.IndexOfAny(['\n', '|', '、', '，']) >= 0;
                        var incoming = hasDelims ? SplitPastedKeywordTerms(src) : ParseKeywordTerms(src);
                        pendingKeywordInput = "";
                        if (incoming.Count == 0)
                        {
                            kwBox.Text = "";
                            return;
                        }
                        var merged = ParseKeywordTerms(draft.Pattern);
                        foreach (var item in incoming)
                        {
                            if (!merged.Contains(item, StringComparer.Ordinal))
                                merged.Add(item);
                        }
                        draft = draft with { Pattern = string.Join("\n", merged) };
                        MarkDraftDirty();
                        RenderKindAndMatch();
                        SchedulePreview(immediate: true);
                    }

                    var addTermBtn = YYChrome.MakeDialogButton(
                        L10n.T("＋ 添加"),
                        () => CommitKeywordText(),
                        dark,
                        library.Prefs.Tint,
                        kind: "secondary",
                        height: 32,
                        horizontalPadding: 10);
                    addTermBtn.VerticalAlignment = VerticalAlignment.Bottom;
                    addTermBtn.Visibility = string.IsNullOrWhiteSpace(pendingKeywordInput) ? Visibility.Collapsed : Visibility.Visible;

                    kwBox.TextChanged += (_, _) =>
                    {
                        if (kwBox.Text.IndexOfAny(['\n', '|', '、', '，']) >= 0)
                        {
                            CommitKeywordText(kwBox.Text);
                            return;
                        }
                        pendingKeywordInput = kwBox.Text;
                        addTermBtn.Visibility = string.IsNullOrWhiteSpace(pendingKeywordInput) ? Visibility.Collapsed : Visibility.Visible;
                        MarkDraftDirty();
                        SchedulePreview();
                    };
                    kwBox.KeyDown += (_, ke) =>
                    {
                        if (ke.Key == VirtualKey.Enter)
                        {
                            ke.Handled = true;
                            CommitKeywordText();
                        }
                    };

                    Grid.SetColumn(kwBox, 0);
                    Grid.SetColumn(addTermBtn, 1);
                    inputRow.Children.Add(kwBox);
                    inputRow.Children.Add(addTermBtn);
                    matchHost.Children.Add(inputRow);

                    if (terms.Count > 0)
                    {
                        Color col = ResolvePreviewInk(draft.Color, draft.DarkColor, dark, tint.Accent);
                        Color chipPaper = dark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
                        Color chipBg = draft.Style == ColorRuleStyle.Tint
                            ? WithAlpha(col, (byte)(dark ? 52 : 34))
                            : chipPaper;
                        var wrap = new ChipWrapPanel { HorizontalSpacing = 6, VerticalSpacing = 6 };
                        foreach (var term in terms)
                        {
                            string tCap = term;
                            var lbl = L10n.Skip(new TextBlock
                            {
                                Text = tCap,
                                FontFamily = serif,
                                FontSize = 11.5,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(col),
                                VerticalAlignment = VerticalAlignment.Center,
                            });
                            if (draft.Style == ColorRuleStyle.Underline)
                                lbl.TextDecorations = TextDecorations.Underline;
                            FrameworkElement chipLabel = draft.Style == ColorRuleStyle.Wave
                                ? WrapWithFineWave(lbl, col, Math.Max(18, tCap.Length * 9))
                                : lbl;

                            var rmBtn = new Button
                            {
                                Width = 16,
                                Height = 16,
                                MinWidth = 16,
                                MinHeight = 16,
                                Padding = new Thickness(0),
                                CornerRadius = new CornerRadius(8),
                                Background = new SolidColorBrush(Colors.Transparent),
                                BorderThickness = new Thickness(0),
                                UseSystemFocusVisuals = false,
                                Content = YYIcons.Make("xmark", 8, ThemeHelper.Brush(WithAlpha(col, 175))),
                            };
                            rmBtn.Click += (_, _) =>
                            {
                                var rest = ParseKeywordTerms(draft.Pattern).Where(x => x != tCap).ToList();
                                draft = draft with { Pattern = string.Join("\n", rest) };
                                MarkDraftDirty();
                                RenderKindAndMatch();
                                SchedulePreview(immediate: true);
                            };

                            var pill = new Border
                            {
                                CornerRadius = new CornerRadius(12),
                                Background = ThemeHelper.Brush(chipBg),
                                BorderBrush = ThemeHelper.Brush(WithAlpha(col, (byte)(dark ? 90 : 70))),
                                BorderThickness = new Thickness(1),
                                Padding = new Thickness(9, 3, 5, 3),
                                Child = new StackPanel
                                {
                                    Orientation = Orientation.Horizontal,
                                    Spacing = 4,
                                    Children = { chipLabel, rmBtn },
                                },
                            };
                            wrap.Children.Add(pill);
                        }
                        matchHost.Children.Add(wrap);
                        matchHost.Children.Add(new TextBlock
                        {
                            Text = $"{L10n.T("已添")} {terms.Count} {L10n.T("个词 · 共享同一配色，空格可直接用于英文短语")}",
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                        });
                    }
                }
                else
                {
                    var rxBox = new TextBox
                    {
                        Header = L10n.T("正则表达式"),
                        Text = draft.Pattern,
                        PlaceholderText = L10n.T("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”"),
                        FontFamily = new FontFamily(YYFontFamily.Mono.WindowsFamily()),
                    };
                    rxBox.TextChanged += (_, _) => { draft = draft with { Pattern = rxBox.Text }; MarkDraftDirty(); SchedulePreview(); };
                    matchHost.Children.Add(rxBox);

                    var symRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                    foreach (var (ins, lbl, offset) in QuickRegexSymbols)
                    {
                        string insCap = ins;
                        int offCap = offset;
                        var symBtn = new Button
                        {
                            Height = 26,
                            MinHeight = 26,
                            Padding = new Thickness(9, 0, 9, 0),
                            CornerRadius = new CornerRadius(13),
                            Background = ThemeHelper.Brush(p.Inset),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.5),
                            UseSystemFocusVisuals = false,
                            Content = new StackPanel
                            {
                                Orientation = Orientation.Horizontal,
                                Spacing = 4,
                                Children =
                                {
                                    L10n.Skip(new TextBlock
                                    {
                                        Text = insCap,
                                        FontFamily = new FontFamily(YYFontFamily.Mono.WindowsFamily()),
                                        FontSize = 11.5,
                                        FontWeight = FontWeights.SemiBold,
                                        Foreground = ThemeHelper.Brush(p.T1),
                                        VerticalAlignment = VerticalAlignment.Center,
                                    }),
                                    new TextBlock
                                    {
                                        Text = L10n.T(lbl),
                                        FontSize = 10,
                                        Foreground = ThemeHelper.Brush(p.T3),
                                        VerticalAlignment = VerticalAlignment.Center,
                                    },
                                },
                            },
                        };
                        symBtn.Click += (_, _) =>
                        {
                            var (nextText, caret) = ApplyRegexSymbol(rxBox.Text, rxBox.SelectionStart, rxBox.SelectionLength, insCap, offCap);
                            rxBox.Text = nextText;
                            rxBox.Focus(FocusState.Programmatic);
                            rxBox.Select(caret, 0);
                        };
                        symRow.Children.Add(symBtn);
                    }
                    matchHost.Children.Add(new ScrollViewer
                    {
                        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                        VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                        Content = symRow,
                    });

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
                        MarkDraftDirty();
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
                    MarkDraftDirty();
                    RenderAppearance();
                    if (draft.Kind == ColorRuleKind.Keyword) RenderKindAndMatch();
                    RenderPreview();
                }, singleRow: true));

                appearanceHost.Children.Add(new TextBlock
                {
                    Text = L10n.T("视觉样式"),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                });
                appearanceHost.Children.Add(BuildRuleStylePicker(
                    draft.Style,
                    draft.Color,
                    draft.DarkColor,
                    dark,
                    library.Prefs.Tint,
                    serif,
                    picked =>
                    {
                        draft = draft with { Style = picked };
                        MarkDraftDirty();
                        RenderAppearance();
                        if (draft.Kind == ColorRuleKind.Keyword) RenderKindAndMatch();
                        RenderPreview();
                    }));
            }

            void RenderScope()
            {
                if (!hasBook) return;
                scopeHost.Child = YYChrome.MakeSegmentedBar(
                    [("book", "仅用于这本书"), ("all", "用于全部书")],
                    draft.Book is not null ? "book" : "all",
                    v =>
                    {
                        draft = draft with { Book = v == "book" ? bookId : null };
                        MarkDraftDirty();
                    },
                    dark,
                    fontSize: 11.5,
                    height: 28,
                    stretch: true);
            }

            RenderKindAndMatch();
            RenderAppearance();
            RenderScope();
            RenderPreview();
            UpdateSaveEnabled();
            if (!string.IsNullOrEmpty(draft.Pattern)) SchedulePreview(immediate: true);

            rightHost.Children.Clear();
            rightHost.Children.Add(RulesStudioChrome.MakeColumnScaffold(header, bodyPane, footer, dark, bottomRightCorner: true));
            L10n.ApplyTree(rightHost);
            if (flashSavedOnMount) flashSaveVisual();
        }

        void RenderStudio()
        {
            RenderLeft();
            if (showsCommon || activeDraft is null)
                RenderRightCommon();
            else
                RenderRightEditor(activeDraft);
        }

        if (initialDraft is null)
            SyncSelection(reset: true);
        RenderStudio();

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, RulesStudioChrome.StudioWidth, shell, maxHeight: RulesStudioChrome.StudioHeight + 24, tint: library.Prefs.Tint);
        dlgRef.PreviewKeyDown += (_, e) =>
        {
            bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
            if (ctrl && e.Key == VirtualKey.Enter && triggerSaveShortcut is not null)
            {
                triggerSaveShortcut();
                e.Handled = true;
            }
        };
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        previewCts?.Cancel();
        return anyChanged;
    }

    // =========================================================================
    // 4. Selection Quick-Color Dialog (Triggered from Reader SelectionCard 「着色」)
    // =========================================================================

    public static async Task ShowQuickColorSelectionDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string bookId,
        string bookTitle,
        string rawText,
        Action onChanged,
        Action<string, Action?> showFeedback,
        Func<ColorRule, Task> onOpenFullEditor)
    {
        string trimmed = (rawText ?? "").Trim();
        bool multiParagraph = trimmed.Contains('\n') || trimmed.Contains('\r');
        string displayWord = FormatQuickColorDisplayWord(trimmed);

        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());

        ColorSwatch[] palette;
        try { palette = YuyueCoreMethods.ColorPalette(); } catch { palette = []; }
        ColorRule[] mine;
        try { mine = library.Core.ColorRules(bookId); } catch { mine = []; }
        ColorRule[] shared;
        try { shared = library.Core.ColorRules(null); } catch { shared = []; }
        var appendable = mine.Concat(shared).Where(r => r.Kind == ColorRuleKind.Keyword).ToArray();

        var usedColors = new HashSet<string>(mine.Select(r => r.Color), StringComparer.OrdinalIgnoreCase);
        string colorSpec = palette.FirstOrDefault(sw => !usedColors.Contains(sw.Id))?.Id
            ?? (palette.Length > 3 ? palette[3].Id : "indigo");
        ColorRuleStyle style = ColorRuleStyle.Text;
        bool forBook = true;
        bool previewDark = dark;
        ColorRulePreview? preview = null;
        ColorRule? openFullDraft = null;
        ContentDialog? dlgRef = null;

        ColorRule BuildDraft() => new(
            Id: "",
            Book: forBook ? bookId : null,
            Name: "",
            Kind: ColorRuleKind.Keyword,
            Pattern: trimmed,
            Close: "",
            IncludeDelimiters: true,
            Color: colorSpec,
            DarkColor: null,
            Style: style,
            Enabled: true,
            Order: 0);

        if (!multiParagraph && trimmed.Length > 0)
        {
            try { preview = library.Core.PreviewColorRule(bookId, BuildDraft()); } catch { }
        }

        Border MakeBadge(ColorRule rule)
        {
            Color col = ResolvePreviewInk(rule.Color, rule.DarkColor, dark, tint.Accent);
            Color badgeBg = rule.Style == ColorRuleStyle.Tint
                ? WithAlpha(col, (byte)(dark ? 52 : 34))
                : (dark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg);
            var tb = L10n.Skip(new TextBlock
            {
                Text = RuleSampleBadgeText(rule),
                FontFamily = serif,
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(col),
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            if (rule.Style == ColorRuleStyle.Underline) tb.TextDecorations = TextDecorations.Underline;
            FrameworkElement badgeChild = rule.Style == ColorRuleStyle.Wave
                ? WrapWithFineWave(tb, col, Math.Max(22, tb.Text.Length * 9))
                : tb;
            return new Border
            {
                MinWidth = 42,
                Height = 26,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(badgeBg),
                BorderBrush = ThemeHelper.Brush(WithAlpha(col, (byte)(dark ? 90 : 75))),
                BorderThickness = new Thickness(1),
                Child = badgeChild,
            };
        }

        var root = new StackPanel { Spacing = 0 };
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new TextBlock
        {
            Text = L10n.T("着色规则"),
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var wordTb = L10n.Skip(new TextBlock
        {
            Text = $"“{displayWord}”",
            FontSize = 12.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        Grid.SetColumn(wordTb, 1);
        header.Children.Add(wordTb);
        var closeBtn = YYChrome.MakeDialogCloseButton(() => dlgRef?.Hide(), dark, size: 32);
        closeBtn.Margin = new Thickness(0, -4, -8, -4);
        Grid.SetColumn(closeBtn, 2);
        header.Children.Add(closeBtn);
        root.Children.Add(new Border
        {
            Padding = new Thickness(22, 18, 22, 12),
            Child = header,
        });

        var footerBand = new Border
        {
            Background = ThemeHelper.Brush(RulesStudioChrome.FooterBg(dark)),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
            CornerRadius = new CornerRadius(0, 0, 10, 10),
            Padding = new Thickness(22, 12, 22, 14),
        };

        if (multiParagraph)
        {
            var warnRow = new Grid { ColumnSpacing = 10 };
            warnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            warnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var warnIcon = YYIcons.Make("alert-triangle", 15, ThemeHelper.Brush(p.Warn));
            warnIcon.VerticalAlignment = VerticalAlignment.Top;
            warnIcon.Margin = new Thickness(0, 2, 0, 0);
            warnRow.Children.Add(warnIcon);
            var warnTb = new TextBlock
            {
                Text = L10n.T("着色规则按段落匹配正文，当前选中的内容跨了多个段落，请重新选中同一段内的词句。"),
                FontSize = 12.5,
                LineHeight = 19,
                Foreground = ThemeHelper.Brush(p.Warn),
                TextWrapping = TextWrapping.Wrap,
            };
            Grid.SetColumn(warnTb, 1);
            warnRow.Children.Add(warnTb);

            root.Children.Add(new Border
            {
                Padding = new Thickness(22, 0, 22, 18),
                Child = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(WithAlpha(p.Warn, (byte)(dark ? 22 : 14))),
                    BorderBrush = ThemeHelper.Brush(WithAlpha(p.Warn, (byte)(dark ? 72 : 58))),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(14, 12, 14, 12),
                    Child = warnRow,
                },
            });

            var okBtn = YYChrome.MakeDialogButton(L10n.T("完成"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, kind: "primary", height: 32, horizontalPadding: 18);
            okBtn.MinWidth = 84;
            okBtn.HorizontalAlignment = HorizontalAlignment.Right;
            footerBand.Child = okBtn;
            root.Children.Add(footerBand);
        }
        else
        {
            var previewHost = new Border();
            var creatorHost = new StackPanel { Spacing = 10 };

            void RenderPreview()
            {
                Color paperBg = previewDark ? YYPapers.Kaminight.Bg : YYPapers.Kami.Bg;
                Color paperInk = previewDark ? YYPapers.Kaminight.Ink : YYPapers.Kami.Ink;
                Color paperLine = previewDark ? WithAlpha(Colors.White, 28) : WithAlpha(Colors.Black, 22);
                Color hlInk = ResolvePreviewInk(colorSpec, null, previewDark, tint.Accent);
                Color hlBg = WithAlpha(hlInk, (byte)(previewDark ? 52 : 34));

                var st = new StackPanel { Spacing = 8 };
                var top = new Grid { ColumnSpacing = 8 };
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                string countText = preview is { Count: > 0 } pv
                    ? (pv.More ? $"{L10n.T("本书命中")} {pv.Count}+ {L10n.T("处")}" : $"{L10n.T("本书命中")} {pv.Count} {L10n.T("处")}")
                    : L10n.T("实时预览");
                top.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = countText,
                    FontSize = 11,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(WithAlpha(paperInk, 175)),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                var togglePaperBtn = new Button
                {
                    Height = 22,
                    MinHeight = 22,
                    Padding = new Thickness(8, 0, 8, 0),
                    CornerRadius = new CornerRadius(11),
                    Background = ThemeHelper.Brush(WithAlpha(paperInk, 22)),
                    BorderThickness = new Thickness(0),
                    Content = new TextBlock
                    {
                        Text = L10n.T(previewDark ? "夜间纸" : "日间纸"),
                        FontSize = 10,
                        Foreground = ThemeHelper.Brush(WithAlpha(paperInk, 200)),
                    },
                };
                togglePaperBtn.Click += (_, _) => { previewDark = !previewDark; RenderPreview(); RenderCreator(); };
                Grid.SetColumn(togglePaperBtn, 1);
                top.Children.Add(togglePaperBtn);
                st.Children.Add(top);

                var rtb = new RichTextBlock
                {
                    FontFamily = serif,
                    FontSize = 14,
                    LineHeight = 23,
                    Foreground = ThemeHelper.Brush(paperInk),
                    IsTextSelectionEnabled = false,
                };
                var para = new Paragraph();
                string lead = preview?.First?.Lead ?? L10n.T("文中出现的");
                string matched = preview?.First?.Matched ?? trimmed;
                string tail = preview?.First?.Tail ?? L10n.T("都会按此颜色显示。");
                if (!string.IsNullOrEmpty(lead)) para.Inlines.Add(new Run { Text = lead });
                if (style == ColorRuleStyle.Tint)
                {
                    para.Inlines.Add(new InlineUIContainer
                    {
                        Child = new Border
                        {
                            CornerRadius = new CornerRadius(4),
                            Background = ThemeHelper.Brush(hlBg),
                            Padding = new Thickness(4, 0, 4, 1),
                            Child = L10n.Skip(new TextBlock { Text = matched, FontFamily = serif, FontSize = 14, Foreground = ThemeHelper.Brush(hlInk) }),
                        },
                    });
                }
                else if (style == ColorRuleStyle.Wave)
                {
                    var matchedTb = L10n.Skip(new TextBlock { Text = matched, FontFamily = serif, FontSize = 14, Foreground = ThemeHelper.Brush(hlInk), HorizontalAlignment = HorizontalAlignment.Left });
                    para.Inlines.Add(new InlineUIContainer { Child = WrapWithFineWave(matchedTb, hlInk, Math.Max(24, matched.Length * 13)) });
                }
                else
                {
                    var run = new Run { Text = matched, Foreground = ThemeHelper.Brush(hlInk) };
                    if (style == ColorRuleStyle.Underline) run.TextDecorations = TextDecorations.Underline;
                    para.Inlines.Add(run);
                }
                if (!string.IsNullOrEmpty(tail)) para.Inlines.Add(new Run { Text = tail });
                rtb.Blocks.Add(para);
                st.Children.Add(L10n.Skip(rtb));

                previewHost.Child = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(paperBg),
                    BorderBrush = ThemeHelper.Brush(paperLine),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(14, 10, 14, 12),
                    Child = st,
                };
            }

            void RenderCreator()
            {
                creatorHost.Children.Clear();
                creatorHost.Children.Add(BuildColorSwatchStrip(palette, colorSpec, allowAuto: false, dark, library.Prefs.Tint, picked =>
                {
                    if (string.IsNullOrWhiteSpace(picked)) return;
                    colorSpec = picked;
                    RenderCreator();
                    RenderPreview();
                }, singleRow: true, swatchDark: previewDark));
                creatorHost.Children.Add(BuildRuleStylePicker(
                    style,
                    colorSpec,
                    darkColorOverride: null,
                    dark,
                    library.Prefs.Tint,
                    serif,
                    picked =>
                    {
                        style = picked;
                        RenderCreator();
                        RenderPreview();
                    }));
                creatorHost.Children.Add(YYChrome.MakeSegmentedBar(
                    [("book", "仅用于这本书"), ("all", "用于全部书")],
                    forBook ? "book" : "all",
                    v => { forBook = v == "book"; },
                    dark,
                    fontSize: 11.5,
                    height: 28,
                    stretch: true));
            }

            RenderPreview();
            RenderCreator();

            var bodyStack = new StackPanel { Spacing = 10, Padding = new Thickness(22, 0, 22, 16) };
            bodyStack.Children.Add(previewHost);

            if (trimmed.Length > 30)
            {
                bodyStack.Children.Add(new TextBlock
                {
                    Text = $"{L10n.T("选中内容较长")}（{trimmed.Length}），{L10n.T("着色规则更适合人名与短词；标记单句建议直接划线。")}",
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });
            }

            if (appendable.Length > 0)
            {
                bodyStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("补充到已有规则"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T3),
                });
                var existGroup = new StackPanel { Spacing = 0 };
                for (int i = 0; i < appendable.Length; i++)
                {
                    if (i > 0)
                        existGroup.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.6 });
                    var rule = appendable[i];
                    var terms = ParseKeywordTerms(rule.Pattern);
                    bool already = terms.Contains(trimmed, StringComparer.Ordinal);
                    var rowGrid = new Grid { ColumnSpacing = 10, Padding = new Thickness(10, 8, 10, 8) };
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var badge = MakeBadge(rule);
                    Grid.SetColumn(badge, 0);
                    rowGrid.Children.Add(badge);
                    var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                    info.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = string.IsNullOrWhiteSpace(rule.Name) ? DefaultRuleName(rule) : rule.Name,
                        FontSize = 12.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    info.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = KeywordPatternSummary(rule.Pattern),
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T2),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    Grid.SetColumn(info, 1);
                    rowGrid.Children.Add(info);

                    var actBtn = YYChrome.MakeDialogButton(
                        L10n.T(already ? "已加入" : "＋ 加入"),
                        () =>
                        {
                            var prev = rule;
                            var curTerms = ParseKeywordTerms(rule.Pattern);
                            if (already)
                            {
                                if (curTerms.Count <= 1)
                                {
                                    showFeedback(L10n.T("规则中仅剩这一个词，请在着色规则列表中删除整条规则"), null);
                                    return;
                                }
                                var updated = rule with { Pattern = string.Join("\n", curTerms.Where(t => t != trimmed)) };
                                try
                                {
                                    var saved = library.Core.SaveColorRule(updated);
                                    onChanged();
                                    dlgRef?.Hide();
                                    showFeedback($"{L10n.T("已从")}「{(string.IsNullOrWhiteSpace(saved.Name) ? DefaultRuleName(saved) : saved.Name)}」{L10n.T("移除")}", () =>
                                    {
                                        try { library.Core.SaveColorRule(prev); onChanged(); } catch { }
                                    });
                                }
                                catch { }
                            }
                            else
                            {
                                curTerms.Add(trimmed);
                                var updated = rule with { Pattern = string.Join("\n", curTerms), Enabled = true };
                                try
                                {
                                    var saved = library.Core.SaveColorRule(updated);
                                    onChanged();
                                    dlgRef?.Hide();
                                    showFeedback($"{L10n.T("已加入")}「{(string.IsNullOrWhiteSpace(saved.Name) ? DefaultRuleName(saved) : saved.Name)}」", () =>
                                    {
                                        try { library.Core.SaveColorRule(prev); onChanged(); } catch { }
                                    });
                                }
                                catch { }
                            }
                        },
                        dark,
                        library.Prefs.Tint,
                        kind: already ? "secondary" : "warm",
                        height: 28,
                        horizontalPadding: 10);
                    Grid.SetColumn(actBtn, 2);
                    rowGrid.Children.Add(actBtn);
                    existGroup.Children.Add(rowGrid);
                }
                bodyStack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = existGroup,
                });
            }

            bodyStack.Children.Add(new TextBlock
            {
                Text = L10n.T("新建着色规则"),
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T3),
            });
            bodyStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 10, 12, 10),
                Child = creatorHost,
            });

            root.Children.Add(new ScrollViewer
            {
                MaxHeight = 420,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = bodyStack,
            });

            var footer = new Grid { ColumnSpacing = 8 };
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var moreBtn = YYChrome.MakeDialogButton(L10n.T("更多设置"), () =>
            {
                openFullDraft = BuildDraft();
                dlgRef?.Hide();
            }, dark, library.Prefs.Tint, kind: "secondary", height: 32, horizontalPadding: 12);
            Grid.SetColumn(moreBtn, 0);
            footer.Children.Add(moreBtn);

            var createBtn = YYChrome.MakeDialogButton(L10n.T("新建并着色"), () =>
            {
                if (trimmed.Length == 0) return;
                try
                {
                    var saved = library.Core.SaveColorRule(BuildDraft());
                    onChanged();
                    dlgRef?.Hide();
                    showFeedback($"{L10n.T("已为")}「{displayWord}」{L10n.T("应用全书着色")}", () =>
                    {
                        try { library.Core.DeleteColorRule(saved.Id); onChanged(); } catch { }
                    });
                }
                catch { }
            }, dark, library.Prefs.Tint, kind: "primary", height: 32, horizontalPadding: 16);
            Grid.SetColumn(createBtn, 2);
            footer.Children.Add(createBtn);
            footerBand.Child = footer;
            root.Children.Add(footerBand);
        }

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 460, root, maxHeight: 590, tint: library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);

        if (openFullDraft is not null)
        {
            await onOpenFullEditor(openFullDraft);
        }
    }
}
