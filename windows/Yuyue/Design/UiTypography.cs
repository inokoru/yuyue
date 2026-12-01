using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace Yuyue.Design;

/// <summary>
/// Live, reversible UI font family and UI text-size scaling engine for Windows (WinUI 3).
/// Mirrors <see cref="Yuyue.Core.L10n"/>'s visual-tree tracking so switching UI font or text scale
/// updates every window, tab, dialog, and flyout immediately without double-scaling or breaking
/// icon fonts, monospace badges, font-specimen previews, or reading paper previews.
/// </summary>
public static class UiTypography
{
    public const string DefaultFontId = "system";
    public static readonly double[] Stops = [0.92, 1.00, 1.08, 1.16, 1.24];
    public const int DefaultStopIndex = 1;
    public const double DefaultScale = 1.0;

    private static readonly ConditionalWeakTable<DependencyObject, Baseline> Baselines = new();
    private static bool s_hasEverApplied;
    private static object? s_defaultThemeFontFamily;
    private static string? s_cachedFamilySource;
    private static FontFamily? s_cachedFontFamily;

    public static string ActiveFontId { get; private set; } = DefaultFontId;
    public static string? ActiveFontSource { get; private set; }
    public static double ActiveScale { get; private set; } = DefaultScale;

    private sealed class Baseline
    {
        public double? BaseFontSize;
        public bool HadLocalFontSize;
        public bool MutatedFontSize;
        public double? BaseLineHeight;
        public bool MutatedLineHeight;
        public FontFamily? BaseFontFamily;
        public bool HadLocalFontFamily;
        public bool FontFamilyCaptured;
        public bool FontProtected;
        public bool MutatedFontFamily;
    }

    // Deferred nested holder so headless unit tests calling ClampScale / Configure never touch WinRT DependencyProperty.
    private static class XamlProps
    {
        public static readonly DependencyProperty PreserveFontProperty = DependencyProperty.RegisterAttached(
            "PreserveFont",
            typeof(bool),
            typeof(UiTypography),
            new PropertyMetadata(false));

        public static readonly DependencyProperty PreserveSizeProperty = DependencyProperty.RegisterAttached(
            "PreserveSize",
            typeof(bool),
            typeof(UiTypography),
            new PropertyMetadata(false));
    }

    public static int StopIndex(double raw)
    {
        if (!double.IsFinite(raw) || raw <= 0) return DefaultStopIndex;
        int bestIdx = DefaultStopIndex;
        double bestDist = double.MaxValue;
        for (int i = 0; i < Stops.Length; i++)
        {
            double dist = Math.Abs(Stops[i] - raw);
            if (dist < bestDist)
            {
                bestDist = dist;
                bestIdx = i;
            }
        }
        return bestIdx;
    }

    public static double ClampScale(double raw) => Stops[StopIndex(raw)];

    public static string StopNameZh(double scale) => StopIndex(scale) switch
    {
        0 => "偏小",
        1 => "标准",
        2 => "偏大",
        3 => "大号",
        _ => "特大",
    };

    public static string FormatScaleLabel(double scale) =>
        Yuyue.Core.L10n.T(StopNameZh(scale));

    public static bool IsProtectedFontSource(string? source)
    {
        if (string.IsNullOrWhiteSpace(source)) return false;
        return source.Contains("Segoe Fluent Icons", StringComparison.OrdinalIgnoreCase)
            || source.Contains("Segoe MDL2 Assets", StringComparison.OrdinalIgnoreCase)
            || source.Contains("SymbolThemeFontFamily", StringComparison.OrdinalIgnoreCase)
            || source.Contains("Cascadia", StringComparison.OrdinalIgnoreCase)
            || source.Contains("Consolas", StringComparison.OrdinalIgnoreCase)
            || source.Contains("Courier", StringComparison.OrdinalIgnoreCase)
            || source.Contains("Mono", StringComparison.OrdinalIgnoreCase);
    }

    public static void Configure(string? fontId, string? resolvedXamlFontSource, double textScale)
    {
        string normId = string.IsNullOrWhiteSpace(fontId) ? DefaultFontId : fontId.Trim();
        string? normSource = string.Equals(normId, DefaultFontId, StringComparison.OrdinalIgnoreCase) || string.IsNullOrWhiteSpace(resolvedXamlFontSource)
            ? null
            : resolvedXamlFontSource;
        double clamped = ClampScale(textScale);

        ActiveFontId = normId;
        ActiveFontSource = normSource;
        ActiveScale = clamped;
        if (!string.Equals(s_cachedFamilySource, normSource, StringComparison.Ordinal))
        {
            s_cachedFamilySource = normSource;
            s_cachedFontFamily = null;
        }
        if (normSource is not null || Math.Abs(clamped - DefaultScale) > 0.001)
            s_hasEverApplied = true;
    }

    /// <summary>Marks an element (and its subtree) so its explicit font family is preserved (e.g. font tiles, FontBook previews).</summary>
    public static T PreserveFont<T>(T element) where T : DependencyObject
    {
        element.SetValue(XamlProps.PreserveFontProperty, true);
        return element;
    }

    /// <summary>Marks an element (and its subtree) so its explicit font size is preserved (e.g. A-to-A slider labels, MiZiGe glyph).</summary>
    public static T PreserveSize<T>(T element) where T : DependencyObject
    {
        element.SetValue(XamlProps.PreserveSizeProperty, true);
        return element;
    }

    /// <summary>Preserves both font family and font size for the element and its subtree (e.g. reading paper sample, quote share canvas).</summary>
    public static T PreserveAll<T>(T element) where T : DependencyObject
    {
        element.SetValue(XamlProps.PreserveFontProperty, true);
        element.SetValue(XamlProps.PreserveSizeProperty, true);
        return element;
    }

    private static FontFamily? ResolveActiveFontFamily()
    {
        string? src = ActiveFontSource;
        if (string.IsNullOrWhiteSpace(src)) return null;
        if (s_cachedFontFamily is not null && string.Equals(s_cachedFamilySource, src, StringComparison.Ordinal))
            return s_cachedFontFamily;
        try
        {
            s_cachedFamilySource = src;
            s_cachedFontFamily = new FontFamily(src);
            return s_cachedFontFamily;
        }
        catch
        {
            return null;
        }
    }

    /// <summary>
    /// Updates <c>ContentControlThemeFontFamily</c> on app or window/dialog resources so newly realized
    /// WinUI templates, tooltips, and popups also pick up the active UI font.
    /// </summary>
    public static void ApplyThemeFontResource(ResourceDictionary? target)
    {
        if (target is null) return;
        try
        {
            if (s_defaultThemeFontFamily is null)
            {
                if (Application.Current?.Resources is { } appRes &&
                    appRes.TryGetValue("ContentControlThemeFontFamily", out var existing) &&
                    existing is not null)
                {
                    s_defaultThemeFontFamily = existing;
                }
                else
                {
                    s_defaultThemeFontFamily = new FontFamily(YYFontFamily.Sans.WindowsFamily());
                }
            }

            var active = ResolveActiveFontFamily();
            if (active is not null)
            {
                target["ContentControlThemeFontFamily"] = active;
            }
            else if (s_defaultThemeFontFamily is not null)
            {
                target["ContentControlThemeFontFamily"] = s_defaultThemeFontFamily;
            }
        }
        catch { }
    }

    public static void ApplyTree(DependencyObject? root)
    {
        if (root is null) return;
        double scale = ActiveScale;
        var activeFamily = ResolveActiveFontFamily();
        if (!s_hasEverApplied && activeFamily is null && Math.Abs(scale - DefaultScale) < 0.001)
            return;
        s_hasEverApplied = true;
        ApplyNode(root, activeFamily, scale, preserveFont: false, preserveSize: false, insideScaledControl: false);
    }

    private static void ApplyNode(
        DependencyObject node,
        FontFamily? activeFamily,
        double scale,
        bool preserveFont,
        bool preserveSize,
        bool insideScaledControl)
    {
        if (node is IconElement) return;

        bool keepFont = preserveFont || node.GetValue(XamlProps.PreserveFontProperty) is true;
        bool keepSize = preserveSize || node.GetValue(XamlProps.PreserveSizeProperty) is true;
        if (keepFont && keepSize) return;

        bool childInsideScaledControl = insideScaledControl;
        bool isDefaultScale = Math.Abs(scale - DefaultScale) < 0.001;

        if (node is TextBlock tb)
        {
            var b = Baselines.GetOrCreateValue(tb);
            if (!keepFont)
                ApplyFontFamily(tb, TextBlock.FontFamilyProperty, tb.FontFamily, v => tb.FontFamily = v, activeFamily, b);

            if (!keepSize)
            {
                if (b.BaseFontSize is null)
                {
                    bool hasLocal = tb.ReadLocalValue(TextBlock.FontSizeProperty) != DependencyProperty.UnsetValue;
                    if (hasLocal || !insideScaledControl)
                    {
                        b.HadLocalFontSize = hasLocal;
                        b.BaseFontSize = tb.FontSize;
                    }
                }
                if (b.BaseFontSize is double bfs && bfs > 0)
                {
                    if (isDefaultScale)
                    {
                        if (b.MutatedFontSize)
                        {
                            if (b.HadLocalFontSize) tb.FontSize = bfs;
                            else tb.ClearValue(TextBlock.FontSizeProperty);
                            b.MutatedFontSize = false;
                        }
                    }
                    else
                    {
                        tb.FontSize = Math.Round(bfs * scale, 2);
                        b.MutatedFontSize = true;
                    }
                }

                if (b.BaseLineHeight is null &&
                    tb.ReadLocalValue(TextBlock.LineHeightProperty) != DependencyProperty.UnsetValue &&
                    tb.LineHeight > 0)
                {
                    b.BaseLineHeight = tb.LineHeight;
                }
                if (b.BaseLineHeight is double blh && blh > 0)
                {
                    if (isDefaultScale)
                    {
                        if (b.MutatedLineHeight)
                        {
                            tb.LineHeight = blh;
                            b.MutatedLineHeight = false;
                        }
                    }
                    else
                    {
                        tb.LineHeight = Math.Round(blh * scale, 2);
                        b.MutatedLineHeight = true;
                    }
                }
            }

            if (tb.Inlines.Count > 0)
            {
                foreach (var inline in tb.Inlines)
                    ApplyInline(inline, activeFamily, scale, keepFont, keepSize);
            }
        }
        else if (node is Control ctrl)
        {
            var b = Baselines.GetOrCreateValue(ctrl);
            if (!keepFont)
                ApplyFontFamily(ctrl, Control.FontFamilyProperty, ctrl.FontFamily, v => ctrl.FontFamily = v, activeFamily, b);

            bool ownsFontSize = ctrl is ButtonBase or TextBox or PasswordBox or ComboBox or ComboBoxItem
                or CheckBox or ToggleSwitch or AutoSuggestBox or RichEditBox or MenuFlyoutItemBase;

            if (!keepSize)
            {
                if (b.BaseFontSize is null)
                {
                    bool hasLocal = ctrl.ReadLocalValue(Control.FontSizeProperty) != DependencyProperty.UnsetValue;
                    if ((ownsFontSize && !insideScaledControl) || hasLocal)
                    {
                        b.HadLocalFontSize = hasLocal;
                        b.BaseFontSize = ctrl.FontSize;
                    }
                }
                if (b.BaseFontSize is double bfs && bfs > 0)
                {
                    if (isDefaultScale)
                    {
                        if (b.MutatedFontSize)
                        {
                            if (b.HadLocalFontSize) ctrl.FontSize = bfs;
                            else ctrl.ClearValue(Control.FontSizeProperty);
                            b.MutatedFontSize = false;
                        }
                    }
                    else
                    {
                        ctrl.FontSize = Math.Round(bfs * scale, 2);
                        b.MutatedFontSize = true;
                    }
                    childInsideScaledControl = true;
                }
            }
        }

        if (node is ComboBox cb)
        {
            foreach (object item in cb.Items)
            {
                if (item is DependencyObject itemDep)
                    ApplyNode(itemDep, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
            }
        }

        if (node is FrameworkElement fe && fe.ContextFlyout is FlyoutBase ctx)
            ApplyFlyout(ctx, activeFamily, scale);

        if (node is Button btn && btn.Flyout is FlyoutBase fly)
            ApplyFlyout(fly, activeFamily, scale);

        if (node is ItemsRepeater ir && ir.ItemsSource is System.Collections.IEnumerable items)
        {
            foreach (object item in items)
            {
                if (item is DependencyObject itemDep)
                    ApplyNode(itemDep, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            }
        }

        int vCount = VisualTreeHelper.GetChildrenCount(node);
        if (vCount > 0)
        {
            for (int i = 0; i < vCount; i++)
                ApplyNode(VisualTreeHelper.GetChild(node, i), activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
        else if (node is Panel panel)
        {
            foreach (var child in panel.Children)
                ApplyNode(child, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
        else if (node is Border border && border.Child is not null)
        {
            ApplyNode(border.Child, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
        else if (node is ContentControl cc && cc.Content is DependencyObject ccChild)
        {
            ApplyNode(ccChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
        else if (node is ContentPresenter cp && cp.Content is DependencyObject cpChild)
        {
            ApplyNode(cpChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
        else if (node is ScrollViewer sv && sv.Content is DependencyObject svChild)
        {
            ApplyNode(svChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
        }
    }

    private static void ApplyInline(Inline inline, FontFamily? activeFamily, double scale, bool keepFont, bool keepSize)
    {
        if (inline is Run run)
        {
            var b = Baselines.GetOrCreateValue(run);
            bool isDefaultScale = Math.Abs(scale - DefaultScale) < 0.001;
            if (!keepFont && run.ReadLocalValue(TextElement.FontFamilyProperty) != DependencyProperty.UnsetValue)
                ApplyFontFamily(run, TextElement.FontFamilyProperty, run.FontFamily, v => run.FontFamily = v, activeFamily, b);
            if (!keepSize)
            {
                if (b.BaseFontSize is null && run.ReadLocalValue(TextElement.FontSizeProperty) != DependencyProperty.UnsetValue)
                {
                    b.HadLocalFontSize = true;
                    b.BaseFontSize = run.FontSize;
                }
                if (b.BaseFontSize is double bfs && bfs > 0)
                    run.FontSize = isDefaultScale ? bfs : Math.Round(bfs * scale, 2);
            }
        }
        else if (inline is Span span)
        {
            foreach (var child in span.Inlines)
                ApplyInline(child, activeFamily, scale, keepFont, keepSize);
        }
    }

    private static void ApplyFlyout(FlyoutBase flyout, FontFamily? activeFamily, double scale)
    {
        if (flyout is MenuFlyout mf)
        {
            foreach (var item in mf.Items)
            {
                ApplyNode(item, activeFamily, scale, preserveFont: false, preserveSize: false, insideScaledControl: false);
                if (item is MenuFlyoutSubItem sub)
                {
                    foreach (var subItem in sub.Items)
                        ApplyNode(subItem, activeFamily, scale, preserveFont: false, preserveSize: false, insideScaledControl: false);
                }
            }
        }
        else if (flyout is Flyout f && f.Content is DependencyObject content)
        {
            ApplyNode(content, activeFamily, scale, preserveFont: false, preserveSize: false, insideScaledControl: false);
        }
    }

    private static void ApplyFontFamily(
        DependencyObject obj,
        DependencyProperty prop,
        FontFamily? current,
        Action<FontFamily> setter,
        FontFamily? activeFamily,
        Baseline b)
    {
        if (!b.FontFamilyCaptured)
        {
            b.FontFamilyCaptured = true;
            b.HadLocalFontFamily = obj.ReadLocalValue(prop) != DependencyProperty.UnsetValue;
            b.BaseFontFamily = current;
            b.FontProtected = IsProtectedFontSource(current?.Source);
        }

        if (b.FontProtected) return;

        if (activeFamily is not null)
        {
            if (!ReferenceEquals(current, activeFamily))
                setter(activeFamily);
            b.MutatedFontFamily = true;
        }
        else if (b.MutatedFontFamily)
        {
            if (b.HadLocalFontFamily && b.BaseFontFamily is not null)
                setter(b.BaseFontFamily);
            else
                obj.ClearValue(prop);
            b.MutatedFontFamily = false;
        }
    }
}
