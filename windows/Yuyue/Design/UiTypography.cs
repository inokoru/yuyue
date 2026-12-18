using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;

namespace Yuyue.Design;

/// <summary>
/// Live, reversible UI font family and UI text-size scaling engine for Windows (WinUI 3).
/// Stores per-element baselines on WinRT attached <see cref="DependencyProperty"/> slots so element
/// identity survives CsWinRT visual-tree projection and GC without ever double-scaling or losing baselines.
/// </summary>
public static class UiTypography
{
    public const string DefaultFontId = "system";
    public static readonly double[] Stops = [0.92, 1.00, 1.08, 1.16, 1.24];
    public const int DefaultStopIndex = 1;
    public const double DefaultScale = 1.0;

    private const int FlagHadLocalFontSize = 1 << 0;
    private const int FlagMutatedFontSize = 1 << 1;
    private const int FlagMutatedLineHeight = 1 << 2;
    private const int FlagFontFamilyCaptured = 1 << 3;
    private const int FlagHadLocalFontFamily = 1 << 4;
    private const int FlagFontProtected = 1 << 5;
    private const int FlagMutatedFontFamily = 1 << 6;

    private static bool s_hasEverApplied;
    private static object? s_defaultThemeFontFamily;
    private static string? s_cachedFamilySource;
    private static FontFamily? s_cachedFontFamily;

    public static string ActiveFontId { get; private set; } = DefaultFontId;
    public static string? ActiveFontSource { get; private set; }
    public static double ActiveScale { get; private set; } = DefaultScale;
    public static int Revision { get; private set; }

    internal readonly record struct FontSizeTrackingState(
        double BaseFontSize,
        bool HadLocalFontSize,
        bool MutatedFontSize)
    {
        public bool HasBaseline => !double.IsNaN(BaseFontSize) && BaseFontSize > 0;
    }

    internal readonly record struct FontSizeUpdateResult(
        FontSizeTrackingState NextState,
        bool ShouldSetValue,
        bool ShouldClearValue,
        double TargetFontSize,
        bool OwnsScaledSubtree);

    // Deferred nested holder so headless unit tests calling ClampScale / Configure / ComputeFontSizeUpdate
    // never touch WinRT DependencyProperty.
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

        public static readonly DependencyProperty BaseFontSizeProperty = DependencyProperty.RegisterAttached(
            "BaseFontSize",
            typeof(double),
            typeof(UiTypography),
            new PropertyMetadata(double.NaN));

        public static readonly DependencyProperty BaseLineHeightProperty = DependencyProperty.RegisterAttached(
            "BaseLineHeight",
            typeof(double),
            typeof(UiTypography),
            new PropertyMetadata(double.NaN));

        public static readonly DependencyProperty BaseFontFamilyProperty = DependencyProperty.RegisterAttached(
            "BaseFontFamily",
            typeof(FontFamily),
            typeof(UiTypography),
            new PropertyMetadata(null));

        public static readonly DependencyProperty FlagsProperty = DependencyProperty.RegisterAttached(
            "Flags",
            typeof(int),
            typeof(UiTypography),
            new PropertyMetadata(0));
    }

    internal static FontSizeUpdateResult ComputeFontSizeUpdate(
        FontSizeTrackingState current,
        double currentFontSize,
        bool hasLocalFontSize,
        bool eligibleToScale,
        double scale)
    {
        bool isDefaultScale = Math.Abs(scale - DefaultScale) < 0.001;

        if (!current.HasBaseline)
        {
            if (isDefaultScale || !eligibleToScale || !double.IsFinite(currentFontSize) || currentFontSize <= 0)
                return new FontSizeUpdateResult(current, false, false, currentFontSize, false);

            current = new FontSizeTrackingState(currentFontSize, hasLocalFontSize, MutatedFontSize: false);
        }

        if (isDefaultScale)
        {
            if (!current.MutatedFontSize)
                return new FontSizeUpdateResult(current, false, false, current.BaseFontSize, false);

            var restored = current with { MutatedFontSize = false };
            return current.HadLocalFontSize
                ? new FontSizeUpdateResult(restored, ShouldSetValue: true, ShouldClearValue: false, current.BaseFontSize, false)
                : new FontSizeUpdateResult(restored, ShouldSetValue: false, ShouldClearValue: true, current.BaseFontSize, false);
        }

        double target = Math.Round(current.BaseFontSize * scale, 2);
        var scaled = current with { MutatedFontSize = true };
        bool needsWrite = !current.MutatedFontSize || Math.Abs(currentFontSize - target) > 0.001;
        return new FontSizeUpdateResult(scaled, ShouldSetValue: needsWrite, ShouldClearValue: false, target, OwnsScaledSubtree: true);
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

    /// <summary>
    /// Resolves the XAML <c>FrameworkElement.Language</c> tag for top-level windows so DirectWrite CJK
    /// fallback uses Simplified/Traditional Chinese fonts instead of unpackaged WinUI 3's <c>en-US</c>
    /// default (which falls back to Japanese <c>Yu Gothic UI</c> and causes mixed Hanzi stroke weights).
    /// </summary>
    public static string ResolveWindowLanguageTag(bool isTraditional, bool isEnglish) =>
        isTraditional ? "zh-Hant" : (isEnglish ? "en-US" : "zh-Hans");

    public static string ResolveWindowLanguageTag() =>
        ResolveWindowLanguageTag(Yuyue.Core.L10n.IsTraditional, Yuyue.Core.L10n.IsEnglish);

    /// <summary>
    /// Explicit CJK-first font stack for AI Book Companion rich text so all Simplified/Traditional Hanzi
    /// and Latin glyphs share a single font family with uniform Regular (400) and Bold (700) weights.
    /// </summary>
    public static string ResolveCompanionFontFamily(bool isTraditional) =>
        isTraditional
            ? "Microsoft JhengHei UI, Microsoft YaHei UI, Segoe UI Variable, Segoe UI"
            : YYFontFamily.Sans.WindowsFamily();

    public static string ResolveCompanionFontFamily() =>
        ResolveCompanionFontFamily(Yuyue.Core.L10n.IsTraditional);

    public static string ResolveCompanionLanguageTag(bool isTraditional) =>
        isTraditional ? "zh-Hant" : "zh-Hans";

    public static string ResolveCompanionLanguageTag() =>
        ResolveCompanionLanguageTag(Yuyue.Core.L10n.IsTraditional);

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

        bool changed = !string.Equals(ActiveFontId, normId, StringComparison.Ordinal)
            || !string.Equals(ActiveFontSource, normSource, StringComparison.Ordinal)
            || Math.Abs(ActiveScale - clamped) > 0.0001;
        ActiveFontId = normId;
        ActiveFontSource = normSource;
        ActiveScale = clamped;
        if (changed) Revision++;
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

        bool preserveFont = false;
        bool preserveSize = false;
        bool insideScaledControl = false;
        InspectAncestors(root, ref preserveFont, ref preserveSize, ref insideScaledControl);

        ApplyNode(root, activeFamily, scale, preserveFont, preserveSize, insideScaledControl);
    }

    public static void ApplyFlyout(FlyoutBase? flyout)
    {
        if (flyout is null) return;
        double scale = ActiveScale;
        var activeFamily = ResolveActiveFontFamily();
        if (!s_hasEverApplied && activeFamily is null && Math.Abs(scale - DefaultScale) < 0.001)
            return;
        s_hasEverApplied = true;
        ApplyFlyout(flyout, activeFamily, scale);
    }

    private static int GetFlags(DependencyObject obj) =>
        obj.GetValue(XamlProps.FlagsProperty) is int flags ? flags : 0;

    private static void SetFlags(DependencyObject obj, int flags) =>
        obj.SetValue(XamlProps.FlagsProperty, flags);

    private static double GetBaseFontSize(DependencyObject obj) =>
        obj.GetValue(XamlProps.BaseFontSizeProperty) is double d ? d : double.NaN;

    private static double GetBaseLineHeight(DependencyObject obj) =>
        obj.GetValue(XamlProps.BaseLineHeightProperty) is double d ? d : double.NaN;

    private static void InspectAncestors(
        DependencyObject root,
        ref bool preserveFont,
        ref bool preserveSize,
        ref bool insideScaledControl)
    {
        try
        {
            var cur = VisualTreeHelper.GetParent(root);
            for (int depth = 0; cur is not null && depth < 64; depth++)
            {
                if (cur.GetValue(XamlProps.PreserveFontProperty) is true) preserveFont = true;
                if (cur.GetValue(XamlProps.PreserveSizeProperty) is true) preserveSize = true;
                if (cur is Control)
                {
                    int flags = GetFlags(cur);
                    if ((flags & FlagMutatedFontSize) != 0 || !double.IsNaN(GetBaseFontSize(cur)))
                        insideScaledControl = true;
                }
                if (preserveFont && preserveSize && insideScaledControl) break;
                cur = VisualTreeHelper.GetParent(cur);
            }
        }
        catch { }
    }

    private static bool ApplyFontSizeTracked(
        DependencyObject obj,
        DependencyProperty prop,
        double currentFontSize,
        Action<double> setter,
        bool eligibleToScale,
        double scale)
    {
        int flags = GetFlags(obj);
        double baseSize = GetBaseFontSize(obj);
        var state = new FontSizeTrackingState(
            BaseFontSize: baseSize,
            HadLocalFontSize: (flags & FlagHadLocalFontSize) != 0,
            MutatedFontSize: (flags & FlagMutatedFontSize) != 0);

        bool hasLocal = obj.ReadLocalValue(prop) != DependencyProperty.UnsetValue;
        var res = ComputeFontSizeUpdate(state, currentFontSize, hasLocal, eligibleToScale, scale);

        if (res.NextState != state)
        {
            if (double.IsNaN(baseSize) && res.NextState.HasBaseline)
                obj.SetValue(XamlProps.BaseFontSizeProperty, res.NextState.BaseFontSize);

            int nextFlags = flags;
            if (res.NextState.HadLocalFontSize) nextFlags |= FlagHadLocalFontSize;
            else nextFlags &= ~FlagHadLocalFontSize;
            if (res.NextState.MutatedFontSize) nextFlags |= FlagMutatedFontSize;
            else nextFlags &= ~FlagMutatedFontSize;
            if (nextFlags != flags)
                SetFlags(obj, nextFlags);
        }

        if (res.ShouldClearValue)
            obj.ClearValue(prop);
        else if (res.ShouldSetValue)
            setter(res.TargetFontSize);

        return res.OwnsScaledSubtree;
    }

    private static void ApplyLineHeightTracked(TextBlock tb, double scale)
    {
        ApplyLineHeightTrackedCore(tb, TextBlock.LineHeightProperty, tb.LineHeight, v => tb.LineHeight = v, scale);
    }

    private static void ApplyRichTextLineHeightTracked(RichTextBlock rtb, double scale)
    {
        ApplyLineHeightTrackedCore(rtb, RichTextBlock.LineHeightProperty, rtb.LineHeight, v => rtb.LineHeight = v, scale);
    }

    private static void ApplyLineHeightTrackedCore(
        DependencyObject obj,
        DependencyProperty prop,
        double currentLineHeight,
        Action<double> setter,
        double scale)
    {
        bool isDefaultScale = Math.Abs(scale - DefaultScale) < 0.001;
        int flags = GetFlags(obj);
        double baseLineHeight = GetBaseLineHeight(obj);
        bool mutated = (flags & FlagMutatedLineHeight) != 0;

        if (double.IsNaN(baseLineHeight))
        {
            if (isDefaultScale) return;
            if (obj.ReadLocalValue(prop) == DependencyProperty.UnsetValue || currentLineHeight <= 0)
                return;
            baseLineHeight = currentLineHeight;
            obj.SetValue(XamlProps.BaseLineHeightProperty, baseLineHeight);
        }

        if (baseLineHeight <= 0) return;

        if (isDefaultScale)
        {
            if (mutated)
            {
                if (Math.Abs(currentLineHeight - baseLineHeight) > 0.001)
                    setter(baseLineHeight);
                SetFlags(obj, flags & ~FlagMutatedLineHeight);
            }
            return;
        }

        double target = Math.Round(baseLineHeight * scale, 2);
        if (!mutated || Math.Abs(currentLineHeight - target) > 0.001)
            setter(target);
        if (!mutated)
            SetFlags(obj, flags | FlagMutatedLineHeight);
    }

    private static void ApplyNode(
        DependencyObject node,
        FontFamily? activeFamily,
        double scale,
        bool preserveFont,
        bool preserveSize,
        bool insideScaledControl)
    {
        if (node is IconElement or Microsoft.UI.Xaml.Shapes.Shape or Image) return;

        bool keepFont = preserveFont || node.GetValue(XamlProps.PreserveFontProperty) is true;
        bool keepSize = preserveSize || node.GetValue(XamlProps.PreserveSizeProperty) is true;
        if (keepFont && keepSize) return;

        bool childInsideScaledControl = insideScaledControl;

        if (node is TextBlock tb)
        {
            if (!keepFont)
                ApplyFontFamily(tb, TextBlock.FontFamilyProperty, tb.FontFamily, v => tb.FontFamily = v, activeFamily);

            if (!keepSize)
            {
                bool hasLocal = tb.ReadLocalValue(TextBlock.FontSizeProperty) != DependencyProperty.UnsetValue;
                ApplyFontSizeTracked(
                    tb,
                    TextBlock.FontSizeProperty,
                    tb.FontSize,
                    v => tb.FontSize = v,
                    eligibleToScale: hasLocal || !insideScaledControl,
                    scale);
                ApplyLineHeightTracked(tb, scale);
            }

            if (tb.Inlines.Count > 0)
            {
                foreach (var inline in tb.Inlines)
                    ApplyInline(inline, activeFamily, scale, keepFont, keepSize);
            }
            return;
        }

        // RichTextBlock inherits directly from FrameworkElement (not TextBlock or Control) in WinUI 3,
        // and renders Companion answers and Markdown notes. Scale both the block container and any
        // locally-sized paragraphs/inlines inside it.
        if (node is RichTextBlock rtb)
        {
            if (!keepFont)
                ApplyFontFamily(rtb, RichTextBlock.FontFamilyProperty, rtb.FontFamily, v => rtb.FontFamily = v, activeFamily);

            if (!keepSize)
            {
                bool hasLocal = rtb.ReadLocalValue(RichTextBlock.FontSizeProperty) != DependencyProperty.UnsetValue;
                ApplyFontSizeTracked(
                    rtb,
                    RichTextBlock.FontSizeProperty,
                    rtb.FontSize,
                    v => rtb.FontSize = v,
                    eligibleToScale: hasLocal || !insideScaledControl,
                    scale);
                ApplyRichTextLineHeightTracked(rtb, scale);
            }

            foreach (var block in rtb.Blocks)
                ApplyBlock(block, activeFamily, scale, keepFont, keepSize);
            return;
        }

        if (node is Control ctrl)
        {
            if (!keepFont)
                ApplyFontFamily(ctrl, Control.FontFamilyProperty, ctrl.FontFamily, v => ctrl.FontFamily = v, activeFamily);

            bool ownsFontSize = ctrl is ButtonBase or TextBox or PasswordBox or ComboBox or ComboBoxItem
                or CheckBox or ToggleSwitch or AutoSuggestBox or RichEditBox or MenuFlyoutItemBase;

            if (!keepSize)
            {
                bool hasLocal = ctrl.ReadLocalValue(Control.FontSizeProperty) != DependencyProperty.UnsetValue;
                bool scaledSelf = ApplyFontSizeTracked(
                    ctrl,
                    Control.FontSizeProperty,
                    ctrl.FontSize,
                    v => ctrl.FontSize = v,
                    eligibleToScale: (ownsFontSize && !insideScaledControl) || hasLocal,
                    scale);
                if (scaledSelf)
                    childInsideScaledControl = true;
            }
        }

        WalkChildren(node, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
    }

    private static void WalkLogicalChild(
        object? maybeChild,
        FontFamily? activeFamily,
        double scale,
        bool keepFont,
        bool keepSize,
        bool insideScaledControl)
    {
        if (maybeChild is DependencyObject dep)
            ApplyNode(dep, activeFamily, scale, keepFont, keepSize, insideScaledControl);
    }

    private static void WalkVisualChildren(
        DependencyObject node,
        FontFamily? activeFamily,
        double scale,
        bool keepFont,
        bool keepSize,
        bool insideScaledControl)
    {
        int vCount = VisualTreeHelper.GetChildrenCount(node);
        for (int i = 0; i < vCount; i++)
            ApplyNode(VisualTreeHelper.GetChild(node, i), activeFamily, scale, keepFont, keepSize, insideScaledControl);
    }

    private static void WalkChildren(
        DependencyObject node,
        FontFamily? activeFamily,
        double scale,
        bool keepFont,
        bool keepSize,
        bool childInsideScaledControl)
    {
        if (node is FrameworkElement fe && fe.ContextFlyout is FlyoutBase ctx)
            ApplyFlyout(ctx, activeFamily, scale);

        if (node is Button btn && btn.Flyout is FlyoutBase fly)
            ApplyFlyout(fly, activeFamily, scale);

        // Atomic input/selection controls drive their template internals (e.g. PlaceholderTextContentPresenter)
        // via TemplateBinding FontSize/FontFamily. Never walk their template visual tree, which would break
        // TemplateBinding and double-scale placeholder text.
        switch (node)
        {
            case TextBox tb:
                WalkLogicalChild(tb.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(tb.Description, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case PasswordBox pb:
                WalkLogicalChild(pb.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(pb.Description, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case RichEditBox reb:
                WalkLogicalChild(reb.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(reb.Description, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case AutoSuggestBox asb:
                WalkLogicalChild(asb.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(asb.Description, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case ComboBox cb:
                WalkLogicalChild(cb.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(cb.Description, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                foreach (object item in cb.Items)
                    WalkLogicalChild(item, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case ToggleSwitch ts:
                WalkLogicalChild(ts.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                WalkLogicalChild(ts.OnContent, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
                WalkLogicalChild(ts.OffContent, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
                return;
            case Slider sl:
                WalkLogicalChild(sl.Header, activeFamily, scale, keepFont, keepSize, insideScaledControl: false);
                return;
            case ProgressBar or ProgressRing:
                return;
        }

        if (node is ContentDialog dlg)
        {
            WalkLogicalChild(dlg.Title, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            WalkLogicalChild(dlg.Content, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            WalkVisualChildren(dlg, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is ButtonBase bb)
        {
            if (bb.Content is DependencyObject bbChild)
                ApplyNode(bbChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            else if (bb.ContentTemplate is not null)
                WalkVisualChildren(bb, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        // UserControl inherits from Control (not ContentControl) in WinUI 3; walk its logical Content
        // directly so newly built controls (e.g. FluentSettingsCard / FluentSettingsExpander) are scaled
        // reliably even before visual-tree realization.
        if (node is UserControl uc)
        {
            if (uc.Content is not null)
                ApplyNode(uc.Content, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is Panel panel)
        {
            foreach (var child in panel.Children)
                ApplyNode(child, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is Border border)
        {
            if (border.Child is not null)
                ApplyNode(border.Child, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is Viewbox viewbox)
        {
            if (viewbox.Child is not null)
                ApplyNode(viewbox.Child, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is ScrollViewer sv)
        {
            WalkLogicalChild(sv.Content, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is ContentPresenter cp)
        {
            if (cp.Content is DependencyObject cpChild)
                ApplyNode(cpChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            else if (cp.ContentTemplate is not null)
                WalkVisualChildren(cp, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is ContentControl cc)
        {
            if (cc.Content is DependencyObject ccChild)
                ApplyNode(ccChild, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            else if (cc.ContentTemplate is not null)
                WalkVisualChildren(cc, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            return;
        }

        if (node is ItemsRepeater ir)
        {
            int irCount = VisualTreeHelper.GetChildrenCount(ir);
            if (irCount > 0)
            {
                WalkVisualChildren(ir, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            }
            else if (ir.ItemsSource is System.Collections.IEnumerable items)
            {
                foreach (object item in items)
                    WalkLogicalChild(item, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
            }
            return;
        }

        WalkVisualChildren(node, activeFamily, scale, keepFont, keepSize, childInsideScaledControl);
    }

    private static void ApplyBlock(Block block, FontFamily? activeFamily, double scale, bool keepFont, bool keepSize)
    {
        if (block is Paragraph para)
        {
            if (!keepFont && para.ReadLocalValue(TextElement.FontFamilyProperty) != DependencyProperty.UnsetValue)
                ApplyFontFamily(para, TextElement.FontFamilyProperty, para.FontFamily, v => para.FontFamily = v, activeFamily);

            if (!keepSize)
            {
                bool hasLocal = para.ReadLocalValue(TextElement.FontSizeProperty) != DependencyProperty.UnsetValue;
                ApplyFontSizeTracked(
                    para,
                    TextElement.FontSizeProperty,
                    para.FontSize,
                    v => para.FontSize = v,
                    eligibleToScale: hasLocal,
                    scale);
            }

            foreach (var inline in para.Inlines)
                ApplyInline(inline, activeFamily, scale, keepFont, keepSize);
        }
    }

    private static void ApplyInline(Inline inline, FontFamily? activeFamily, double scale, bool keepFont, bool keepSize)
    {
        if (inline is Run run)
        {
            if (!keepFont && run.ReadLocalValue(TextElement.FontFamilyProperty) != DependencyProperty.UnsetValue)
                ApplyFontFamily(run, TextElement.FontFamilyProperty, run.FontFamily, v => run.FontFamily = v, activeFamily);

            if (!keepSize)
            {
                bool hasLocal = run.ReadLocalValue(TextElement.FontSizeProperty) != DependencyProperty.UnsetValue;
                ApplyFontSizeTracked(
                    run,
                    TextElement.FontSizeProperty,
                    run.FontSize,
                    v => run.FontSize = v,
                    eligibleToScale: hasLocal,
                    scale);
            }
        }
        else if (inline is Span span)
        {
            if (!keepFont && span.ReadLocalValue(TextElement.FontFamilyProperty) != DependencyProperty.UnsetValue)
                ApplyFontFamily(span, TextElement.FontFamilyProperty, span.FontFamily, v => span.FontFamily = v, activeFamily);

            if (!keepSize)
            {
                bool hasLocal = span.ReadLocalValue(TextElement.FontSizeProperty) != DependencyProperty.UnsetValue;
                ApplyFontSizeTracked(
                    span,
                    TextElement.FontSizeProperty,
                    span.FontSize,
                    v => span.FontSize = v,
                    eligibleToScale: hasLocal,
                    scale);
            }

            foreach (var child in span.Inlines)
                ApplyInline(child, activeFamily, scale, keepFont, keepSize);
        }
    }

    private static void ApplyMenuFlyoutItems(IList<MenuFlyoutItemBase> items, FontFamily? activeFamily, double scale)
    {
        foreach (var item in items)
        {
            ApplyNode(item, activeFamily, scale, preserveFont: false, preserveSize: false, insideScaledControl: false);
            if (item is MenuFlyoutSubItem sub)
                ApplyMenuFlyoutItems(sub.Items, activeFamily, scale);
        }
    }

    private static void ApplyFlyout(FlyoutBase flyout, FontFamily? activeFamily, double scale)
    {
        if (flyout is MenuFlyout mf)
        {
            ApplyMenuFlyoutItems(mf.Items, activeFamily, scale);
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
        FontFamily? activeFamily)
    {
        int flags = GetFlags(obj);
        if ((flags & FlagFontFamilyCaptured) == 0)
        {
            flags |= FlagFontFamilyCaptured;
            if (obj.ReadLocalValue(prop) != DependencyProperty.UnsetValue)
                flags |= FlagHadLocalFontFamily;
            if (current is not null)
                obj.SetValue(XamlProps.BaseFontFamilyProperty, current);
            if (IsProtectedFontSource(current?.Source))
                flags |= FlagFontProtected;
            SetFlags(obj, flags);
        }

        if ((flags & FlagFontProtected) != 0) return;

        if (activeFamily is not null)
        {
            if (!ReferenceEquals(current, activeFamily))
                setter(activeFamily);
            if ((flags & FlagMutatedFontFamily) == 0)
                SetFlags(obj, flags | FlagMutatedFontFamily);
        }
        else if ((flags & FlagMutatedFontFamily) != 0)
        {
            var baseFamily = obj.GetValue(XamlProps.BaseFontFamilyProperty) as FontFamily;
            if ((flags & FlagHadLocalFontFamily) != 0 && baseFamily is not null)
                setter(baseFamily);
            else
                obj.ClearValue(prop);
            SetFlags(obj, flags & ~FlagMutatedFontFamily);
        }
    }
}
