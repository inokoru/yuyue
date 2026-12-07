using System.Numerics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.UI;
using WinRT.Interop;
using Yuyue.Core;

namespace Yuyue.Design;

/// <summary>
/// Theme, Fluent 2 Warm Mica backdrop, brush, shadow &amp; paper-matched titlebar helpers
/// backed by <see cref="YYColors"/>, <see cref="YYTints"/>, and <see cref="YYPapers"/>.
/// </summary>
public static class ThemeHelper
{
    /// <summary>
    /// Optional Windows 11 System Accent Blue tint alongside Yuyue's 4 oriental low-chroma tints.
    /// </summary>
    public static readonly YYTint WinBlue = new(
        Id: "winblue",
        Name: "系统蓝",
        Light: new YYTintColors(
            Black: Color.FromArgb(255, 224, 238, 250),
            OnBlack: Color.FromArgb(255, 0, 103, 192),
            Accent: Color.FromArgb(255, 0, 103, 192),
            AccentSoft: Color.FromArgb(255, 224, 238, 250),
            Edge: Color.FromArgb(255, 152, 196, 235),
            Fill: Color.FromArgb(255, 0, 103, 192),
            Soft: Color.FromArgb(255, 224, 238, 250),
            OnSoft: Color.FromArgb(255, 0, 103, 192)),
        Dark: new YYTintColors(
            Black: Color.FromArgb(255, 26, 44, 62),
            OnBlack: Color.FromArgb(255, 96, 205, 255),
            Accent: Color.FromArgb(255, 96, 205, 255),
            AccentSoft: Color.FromArgb(255, 26, 44, 62),
            Edge: Color.FromArgb(255, 52, 92, 128),
            Fill: Color.FromArgb(255, 27, 123, 194),
            Soft: Color.FromArgb(255, 26, 44, 62),
            OnSoft: Color.FromArgb(255, 96, 205, 255)),
        PaperAccentLight: Color.FromArgb(255, 0, 103, 192),
        PaperAccentDark: Color.FromArgb(255, 96, 205, 255),
        PlayPlain: Color.FromArgb(255, 0, 103, 192),
        PlayKami: Color.FromArgb(255, 0, 103, 192),
        PlayDark: Color.FromArgb(255, 96, 205, 255),
        PlayKaminight: Color.FromArgb(255, 96, 205, 255),
        PlaySage: Color.FromArgb(255, 0, 103, 192));

    public static readonly IReadOnlyList<YYTint> AllTints = [.. YYTints.All, WinBlue];

    public static YYTint ResolveTint(string? id)
    {
        if (string.Equals(id, WinBlue.Id, StringComparison.OrdinalIgnoreCase)) return WinBlue;
        return YYTints.All.FirstOrDefault(t => string.Equals(t.Id, id, StringComparison.OrdinalIgnoreCase)) ?? YYTints.Default;
    }

    public static void ConfigureWindowBackdrop(Window window, bool useWarmMica)
    {
        try
        {
            if (useWarmMica && MicaController.IsSupported())
            {
                if (window.SystemBackdrop is not MicaBackdrop mb || mb.Kind != MicaKind.BaseAlt)
                    window.SystemBackdrop = new MicaBackdrop { Kind = MicaKind.BaseAlt };
            }
            else
            {
                if (window.SystemBackdrop is not null)
                    window.SystemBackdrop = null;
            }
        }
        catch
        {
            // Fallback cleanly on Windows 10 builds without Mica
        }
    }

    private static readonly object s_uiSettingsLock = new();
    private static Windows.UI.ViewManagement.UISettings? s_uiSettings;
    private static bool? s_cachedSystemDark;

    [ThreadStatic]
    private static Dictionary<uint, SolidColorBrush>? s_brushCache;

    public static bool IsSystemDark()
    {
        if (s_cachedSystemDark is bool cached) return cached;
        try
        {
            lock (s_uiSettingsLock)
            {
                if (s_cachedSystemDark is bool lockedCached) return lockedCached;
                if (s_uiSettings is null)
                {
                    var settings = new Windows.UI.ViewManagement.UISettings();
                    settings.ColorValuesChanged += (_, _) => s_cachedSystemDark = null;
                    s_uiSettings = settings;
                }
                var bg = s_uiSettings.GetColorValue(Windows.UI.ViewManagement.UIColorType.Background);
                bool dark = (bg.R + bg.G + bg.B) < 384;
                s_cachedSystemDark = dark;
                return dark;
            }
        }
        catch
        {
            return Application.Current.RequestedTheme == ApplicationTheme.Dark;
        }
    }

    public static bool IsDark(ElementTheme theme) => theme switch
    {
        ElementTheme.Dark => true,
        ElementTheme.Light => false,
        _ => IsSystemDark(),
    };

    public static YYPalette Palette(bool dark) => dark ? YYColors.Dark : YYColors.Light;

    public static YYTintColors TintColors(YYTint tint, bool dark) => dark ? tint.Dark : tint.Light;

    public static SolidColorBrush Brush(Color color)
    {
        uint key = ((uint)color.A << 24) | ((uint)color.R << 16) | ((uint)color.G << 8) | color.B;
        var cache = s_brushCache;
        if (cache is not null && cache.TryGetValue(key, out var existing))
            return existing;

        var brush = new SolidColorBrush(color);
        cache ??= s_brushCache = new Dictionary<uint, SolidColorBrush>(64);
        if (cache.Count < 512)
            cache[key] = brush;
        return brush;
    }

    /// <summary>
    /// Writes WinUI 3 control theme resources (<c>Slider</c>, <c>ToggleSwitch</c>, <c>TextBox</c>, accent fills)
    /// directly onto a <see cref="ResourceDictionary"/> (app root or window <c>RootGrid.Resources</c>) so they
    /// cleanly override <c>XamlControlsResources</c> in both Light and Dark themes without shadowing one another.
    /// </summary>
    public static void ApplyControlThemeResources(ResourceDictionary target, bool dark, YYTint tint)
    {
        var tc = TintColors(tint, dark);
        static Color Shift(Color c, int delta) => Color.FromArgb(
            c.A,
            (byte)Math.Clamp(c.R + delta, 0, 255),
            (byte)Math.Clamp(c.G + delta, 0, 255),
            (byte)Math.Clamp(c.B + delta, 0, 255));

        Color accent = tc.Fill;
        Color accentHover = Shift(accent, dark ? 14 : -12);
        Color accentPress = Shift(accent, dark ? -10 : -24);

        void SetBrush(string key, Color color)
        {
            if (target.TryGetValue(key, out var existing) && existing is SolidColorBrush sb)
            {
                try
                {
                    sb.Color = color;
                    return;
                }
                catch
                {
                    // System/ThemeDictionaries brushes can be frozen/immutable; replace with a mutable brush in target.
                }
            }
            target[key] = new SolidColorBrush(color);
        }

        void SetColor(string key, Color color) => target[key] = color;

        // Accent (override Light1/2/3 & Dark1/2/3 too so WinUI 3 system templates never fall back to Windows blue)
        SetColor("SystemAccentColor", accent);
        SetColor("SystemAccentColorLight1", Shift(accent, 12));
        SetColor("SystemAccentColorLight2", Shift(accent, 22));
        SetColor("SystemAccentColorLight3", Shift(accent, 34));
        SetColor("SystemAccentColorDark1", Shift(accent, -12));
        SetColor("SystemAccentColorDark2", Shift(accent, -24));
        SetColor("SystemAccentColorDark3", Shift(accent, -36));
        SetBrush("AccentFillColorDefaultBrush", accent);
        SetBrush("AccentFillColorSecondaryBrush", accentHover);
        SetBrush("AccentFillColorTertiaryBrush", accentPress);
        SetBrush("TextOnAccentFillColorPrimaryBrush", Colors.White);
        SetBrush("TextOnAccentFillColorSecondaryBrush", Color.FromArgb(230, 255, 255, 255));

        // Slider (Native Windows 11 Fluent 2: crisp warm accent center dot inside white/surface ring)
        SetBrush("SliderTrackFill", dark ? Color.FromArgb(255, 52, 50, 47) : Color.FromArgb(255, 224, 220, 213));
        SetBrush("SliderTrackFillPointerOver", dark ? Color.FromArgb(255, 62, 60, 56) : Color.FromArgb(255, 214, 209, 201));
        SetBrush("SliderTrackFillPressed", dark ? Color.FromArgb(255, 72, 69, 65) : Color.FromArgb(255, 204, 198, 190));
        SetBrush("SliderTrackValueFill", accent);
        SetBrush("SliderTrackValueFillPointerOver", accentHover);
        SetBrush("SliderTrackValueFillPressed", accentPress);
        SetBrush("SliderThumbBackground", accent);
        SetBrush("SliderThumbBackgroundPointerOver", accentHover);
        SetBrush("SliderThumbBackgroundPressed", accentPress);
        SetBrush("SliderOuterThumbBackground", dark ? Color.FromArgb(255, 58, 55, 52) : Colors.White);
        SetBrush("SliderThumbBorderBrush", dark ? Color.FromArgb(255, 84, 80, 75) : Color.FromArgb(255, 202, 196, 188));

        // TextBox clean 1px warm border
        SetBrush("TextControlBorderBrush", dark ? Color.FromArgb(255, 56, 53, 50) : Color.FromArgb(255, 220, 215, 207));
        SetBrush("TextControlBorderBrushPointerOver", dark ? Color.FromArgb(255, 74, 70, 66) : Color.FromArgb(255, 201, 195, 186));
        SetBrush("TextControlBorderBrushFocused", accent);
        target["TextControlBorderThemeThickness"] = new Thickness(1);
        target["TextControlBorderThemeThicknessFocused"] = new Thickness(1, 1, 1, 2);

        // ToggleSwitch (Fluent 2 warm pill with subtle off-stroke + warm accent on-fill)
        Color transparent = Colors.Transparent;
        Color offStroke = dark ? Color.FromArgb(88, 255, 255, 255) : Color.FromArgb(132, 114, 109, 103);
        SetBrush("ToggleSwitchFillOn", accent);
        SetBrush("ToggleSwitchFillOnPointerOver", accentHover);
        SetBrush("ToggleSwitchFillOnPressed", accentPress);
        SetBrush("ToggleSwitchFillOnDisabled", dark ? Color.FromArgb(255, 44, 45, 48) : Color.FromArgb(255, 227, 224, 218));
        SetBrush("ToggleSwitchStrokeOn", transparent);
        SetBrush("ToggleSwitchStrokeOnPointerOver", transparent);
        SetBrush("ToggleSwitchStrokeOnPressed", transparent);
        SetBrush("ToggleSwitchStrokeOnDisabled", transparent);
        SetBrush("ToggleSwitchKnobFillOn", Colors.White);
        SetBrush("ToggleSwitchKnobFillOnPointerOver", Colors.White);
        SetBrush("ToggleSwitchKnobFillOnPressed", Colors.White);
        SetBrush("ToggleSwitchKnobFillOnDisabled", dark ? Color.FromArgb(255, 126, 124, 121) : Colors.White);

        SetBrush("ToggleSwitchFillOff", dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(14, 42, 43, 46));
        SetBrush("ToggleSwitchFillOffPointerOver", dark ? Color.FromArgb(36, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));
        SetBrush("ToggleSwitchFillOffPressed", dark ? Color.FromArgb(48, 255, 255, 255) : Color.FromArgb(34, 42, 43, 46));
        SetBrush("ToggleSwitchFillOffDisabled", dark ? Color.FromArgb(255, 44, 45, 48) : Color.FromArgb(255, 228, 226, 220));
        SetBrush("ToggleSwitchStrokeOff", offStroke);
        SetBrush("ToggleSwitchStrokeOffPointerOver", offStroke);
        SetBrush("ToggleSwitchStrokeOffPressed", offStroke);
        SetBrush("ToggleSwitchStrokeOffDisabled", dark ? Color.FromArgb(60, 255, 255, 255) : Color.FromArgb(50, 42, 43, 46));
        SetBrush("ToggleSwitchKnobFillOff", dark ? Color.FromArgb(220, 237, 237, 238) : Color.FromArgb(200, 90, 86, 82));
        SetBrush("ToggleSwitchKnobFillOffPointerOver", dark ? Colors.White : Color.FromArgb(230, 56, 54, 52));
        SetBrush("ToggleSwitchKnobFillOffPressed", dark ? Colors.White : Color.FromArgb(255, 42, 43, 46));
        SetBrush("ToggleSwitchKnobFillOffDisabled", dark ? Color.FromArgb(255, 126, 124, 121) : Color.FromArgb(120, 110, 107, 104));

        // CheckBox & RadioButton warm accent alignment
        SetBrush("CheckBoxCheckBackgroundFillChecked", accent);
        SetBrush("CheckBoxCheckBackgroundFillCheckedPointerOver", accentHover);
        SetBrush("CheckBoxCheckBackgroundFillCheckedPressed", accentPress);
        SetBrush("CheckBoxCheckBackgroundStrokeChecked", accent);
        SetBrush("CheckBoxCheckBackgroundStrokeCheckedPointerOver", accentHover);
        SetBrush("CheckBoxCheckBackgroundStrokeCheckedPressed", accentPress);
        SetBrush("CheckBoxCheckBackgroundFillIndeterminate", accent);
        SetBrush("CheckBoxCheckBackgroundFillIndeterminatePointerOver", accentHover);
        SetBrush("CheckBoxCheckBackgroundFillIndeterminatePressed", accentPress);
        SetBrush("CheckBoxCheckBackgroundStrokeIndeterminate", accent);
        SetBrush("CheckBoxCheckBackgroundStrokeIndeterminatePointerOver", accentHover);
        SetBrush("CheckBoxCheckBackgroundStrokeIndeterminatePressed", accentPress);
        SetBrush("CheckBoxCheckGlyphForegroundChecked", Colors.White);
        SetBrush("CheckBoxCheckGlyphForegroundCheckedPointerOver", Colors.White);
        SetBrush("CheckBoxCheckGlyphForegroundCheckedPressed", Colors.White);
        SetBrush("CheckBoxCheckGlyphForegroundIndeterminate", Colors.White);
        SetBrush("CheckBoxCheckBackgroundFillUncheckedPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(14, 42, 43, 46));
        SetBrush("CheckBoxCheckBackgroundFillUncheckedPressed", dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));

        // Button warm paper fallback states (defense-in-depth alongside custom App.xaml ControlTemplates)
        SetBrush("ButtonBackground", dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White);
        SetBrush("ButtonBackgroundPointerOver", dark ? Color.FromArgb(255, 47, 44, 41) : Color.FromArgb(255, 245, 242, 236));
        SetBrush("ButtonBackgroundPressed", dark ? Color.FromArgb(255, 32, 30, 28) : Color.FromArgb(255, 236, 232, 224));
        SetBrush("ButtonBackgroundDisabled", dark ? Color.FromArgb(128, 36, 34, 32) : Color.FromArgb(128, 255, 255, 255));
        SetBrush("ButtonBorderBrush", dark ? Color.FromArgb(255, 52, 49, 46) : Color.FromArgb(255, 228, 223, 216));
        SetBrush("ButtonBorderBrushPointerOver", dark ? Color.FromArgb(255, 75, 71, 66) : Color.FromArgb(255, 207, 200, 189));
        SetBrush("ButtonBorderBrushPressed", dark ? Color.FromArgb(255, 64, 61, 57) : Color.FromArgb(255, 196, 189, 178));
        SetBrush("ButtonForeground", dark ? Color.FromArgb(255, 240, 237, 232) : Color.FromArgb(255, 35, 36, 39));
        SetBrush("ButtonForegroundPointerOver", dark ? Color.FromArgb(255, 240, 237, 232) : Color.FromArgb(255, 35, 36, 39));
        SetBrush("ButtonForegroundPressed", dark ? Color.FromArgb(255, 166, 160, 153) : Color.FromArgb(255, 99, 95, 91));

        // TextBox & PasswordBox warm background hover/focus
        SetBrush("TextControlBackground", dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White);
        SetBrush("TextControlBackgroundPointerOver", dark ? Color.FromArgb(255, 43, 40, 37) : Color.FromArgb(255, 250, 248, 245));
        SetBrush("TextControlBackgroundFocused", dark ? Color.FromArgb(255, 32, 30, 28) : Colors.White);
        SetBrush("TextControlBackgroundDisabled", dark ? Color.FromArgb(128, 36, 34, 32) : Color.FromArgb(128, 242, 239, 234));

        // ComboBox warm paper surface, hover, and dropdown accent indicator
        SetBrush("ComboBoxBackground", dark ? Color.FromArgb(255, 36, 34, 32) : Colors.White);
        SetBrush("ComboBoxBackgroundPointerOver", dark ? Color.FromArgb(255, 47, 44, 41) : Color.FromArgb(255, 245, 242, 236));
        SetBrush("ComboBoxBackgroundPressed", dark ? Color.FromArgb(255, 32, 30, 28) : Color.FromArgb(255, 236, 232, 224));
        SetBrush("ComboBoxBackgroundDisabled", dark ? Color.FromArgb(128, 36, 34, 32) : Color.FromArgb(128, 255, 255, 255));
        SetBrush("ComboBoxBorderBrush", dark ? Color.FromArgb(255, 57, 54, 50) : Color.FromArgb(255, 220, 215, 207));
        SetBrush("ComboBoxBorderBrushPointerOver", dark ? Color.FromArgb(255, 78, 74, 69) : Color.FromArgb(255, 201, 195, 186));
        SetBrush("ComboBoxBorderBrushPressed", dark ? Color.FromArgb(255, 69, 65, 60) : Color.FromArgb(255, 192, 185, 175));
        SetBrush("ComboBoxDropDownBackground", dark ? Color.FromArgb(255, 37, 35, 33) : Color.FromArgb(255, 252, 251, 249));
        SetBrush("ComboBoxDropDownBorderBrush", dark ? Color.FromArgb(255, 59, 56, 52) : Color.FromArgb(255, 221, 216, 208));
        SetBrush("ComboBoxItemBackgroundPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(13, 42, 43, 46));
        SetBrush("ComboBoxItemBackgroundPressed", dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(22, 42, 43, 46));
        SetBrush("ComboBoxItemBackgroundSelected", dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(17, 42, 43, 46));
        SetBrush("ComboBoxItemBackgroundSelectedPointerOver", dark ? Color.FromArgb(34, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));
        SetBrush("ComboBoxItemBackgroundSelectedPressed", dark ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(32, 42, 43, 46));
        SetBrush("ComboBoxItemPillFillBrush", accent);

        // MenuFlyout & ToolTip warm hover states
        SetBrush("MenuFlyoutPresenterBackground", dark ? Color.FromArgb(255, 38, 36, 34) : Color.FromArgb(255, 252, 251, 249));
        SetBrush("MenuFlyoutPresenterBorderBrush", dark ? Color.FromArgb(255, 59, 56, 52) : Color.FromArgb(255, 224, 219, 211));
        SetBrush("MenuFlyoutItemBackgroundPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(14, 42, 43, 46));
        SetBrush("MenuFlyoutItemBackgroundPressed", dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));
        SetBrush("MenuFlyoutSubItemBackgroundPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(14, 42, 43, 46));
        SetBrush("MenuFlyoutSubItemBackgroundPressed", dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));
        SetBrush("ToggleMenuFlyoutItemBackgroundPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(14, 42, 43, 46));
        SetBrush("ToggleMenuFlyoutItemBackgroundPressed", dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(24, 42, 43, 46));
        SetBrush("MenuFlyoutItemForeground", dark ? Color.FromArgb(255, 240, 237, 232) : Color.FromArgb(255, 35, 36, 39));
        SetBrush("MenuFlyoutItemForegroundPointerOver", dark ? Color.FromArgb(255, 240, 237, 232) : Color.FromArgb(255, 35, 36, 39));
        SetBrush("ToolTipBackground", dark ? Color.FromArgb(255, 40, 38, 35) : Color.FromArgb(255, 252, 251, 249));
        SetBrush("ToolTipBorderBrush", dark ? Color.FromArgb(255, 61, 58, 54) : Color.FromArgb(255, 221, 216, 208));
        SetBrush("ToolTipForeground", dark ? Color.FromArgb(255, 240, 237, 232) : Color.FromArgb(255, 35, 36, 39));

        // HyperlinkButton warm accent hover
        SetBrush("HyperlinkButtonForeground", accent);
        SetBrush("HyperlinkButtonForegroundPointerOver", accentHover);
        SetBrush("HyperlinkButtonForegroundPressed", accentPress);
        SetBrush("HyperlinkButtonBackgroundPointerOver", dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(12, 42, 43, 46));
    }

    /// <summary>
    /// Elevates an element above a receiver using WinUI 3's native <see cref="ThemeShadow"/>.
    /// </summary>
    public static void ApplyElevation(UIElement target, UIElement receiver, float z = 16f)
    {
        try
        {
            var shadow = new ThemeShadow();
            shadow.Receivers.Add(receiver);
            target.Shadow = shadow;
            target.Translation = new Vector3(0, 0, z);
        }
        catch
        {
            // Best effort on older builds
        }
    }

    public const string DefaultAppIconId = "fish";

    public static readonly (string Id, string Title)[] AppIcons =
    [
        (DefaultAppIconId, "蓝鱼"),
        ("default", "宣纸"),
        ("night", "暗夜"),
        ("camel", "暖纸"),
        ("sage", "草木"),
        ("mist", "烟雨"),
        ("blush", "海棠"),
    ];

    public static string NormalizeAppIconId(string? id) =>
        AppIcons.Any(x => x.Id == id) ? id! : DefaultAppIconId;

    public static string GetAppIconTitle(string? id)
    {
        string norm = NormalizeAppIconId(id);
        return AppIcons.First(x => x.Id == norm).Title;
    }

    public static string ResolveAppIconAssetPath(string? iconId, bool dark, bool ico)
    {
        string norm = NormalizeAppIconId(iconId);
        string variant = dark ? "dark" : "light";
        string ext = ico ? "ico" : "png";
        string candidate = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcons", $"{norm}-{variant}.{ext}");
        if (File.Exists(candidate)) return candidate;
        return Path.Combine(AppContext.BaseDirectory, "Assets", ico ? "AppIcon.ico" : "AppIcon.png");
    }

    [ThreadStatic]
    private static Dictionary<(string Path, int DecodeW, int DecodeH), BitmapImage>? s_assetBitmapCache;

    private static readonly ConditionalWeakTable<Window, AppliedWindowIconState> s_appliedWindowIcons = new();

    private sealed class AppliedWindowIconState
    {
        public string? Path;
    }

    internal static bool ShouldApplyWindowIcon(string? appliedPath, string? nextPath) =>
        !string.IsNullOrWhiteSpace(nextPath)
        && !string.Equals(appliedPath, nextPath, StringComparison.OrdinalIgnoreCase);

    public static bool ApplyWindowIcon(Window window, string? iconId, bool dark)
    {
        var appWindow = window.AppWindow;
        if (appWindow is null) return false;
        try
        {
            string iconPath = ResolveAppIconAssetPath(iconId, dark, ico: true);
            if (!File.Exists(iconPath)) return false;
            var state = s_appliedWindowIcons.GetOrCreateValue(window);
            if (!ShouldApplyWindowIcon(state.Path, iconPath)) return false;
            appWindow.SetIcon(iconPath);
            state.Path = iconPath;
            return true;
        }
        catch
        {
            return false;
        }
    }

    internal static BitmapImage? GetCachedAssetBitmap(string path, int decodeWidth = 0, int decodeHeight = 0)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return null;
        try
        {
            string fullPath = Path.GetFullPath(path);
            var key = (fullPath, decodeWidth, decodeHeight);
            s_assetBitmapCache ??= new Dictionary<(string Path, int DecodeW, int DecodeH), BitmapImage>();
            if (s_assetBitmapCache.TryGetValue(key, out var cached))
                return cached;

            var bmp = new BitmapImage();
            if (decodeWidth > 0) bmp.DecodePixelWidth = decodeWidth;
            if (decodeHeight > 0) bmp.DecodePixelHeight = decodeHeight;
            var cacheRef = s_assetBitmapCache;
            bmp.ImageFailed += (_, _) => cacheRef.Remove(key);
            bmp.UriSource = new Uri(fullPath);
            s_assetBitmapCache[key] = bmp;
            return bmp;
        }
        catch
        {
            return null;
        }
    }

    public static Image? CreateAppIconPreviewImage(string? iconId, bool dark, double size = 36)
    {
        string path = ResolveAppIconAssetPath(iconId, dark, ico: false);
        int decodePx = (int)Math.Ceiling(size * 2);
        var bmp = GetCachedAssetBitmap(path, decodePx, decodePx);
        if (bmp is null) return null;
        return new Image
        {
            Source = bmp,
            Width = size,
            Height = size,
            Stretch = Stretch.UniformToFill,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    public static string? ResolveBrandLogoAssetPath(string? brandId, bool dark)
    {
        if (string.IsNullOrWhiteSpace(brandId)) return null;
        string id = brandId.Trim().ToLowerInvariant();
        string brandsDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Brands");
        if (dark)
        {
            string darkCand = Path.Combine(brandsDir, $"{id}-dark.png");
            if (File.Exists(darkCand)) return darkCand;
        }
        string lightCand = Path.Combine(brandsDir, $"{id}.png");
        return File.Exists(lightCand) ? lightCand : null;
    }

    public static Image? CreateBrandLogoImage(string? brandId, bool dark, double size = 18)
    {
        string? path = ResolveBrandLogoAssetPath(brandId, dark);
        if (string.IsNullOrEmpty(path)) return null;
        int decodePx = (int)Math.Ceiling(size * 2);
        var bmp = GetCachedAssetBitmap(path, decodePx, decodePx);
        if (bmp is null) return null;
        return new Image
        {
            Source = bmp,
            Width = size,
            Height = size,
            Stretch = Stretch.Uniform,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    /// <summary>
    /// Uniform rounded-square brand tile for note export targets (Obsidian, flomo, Notion, 新枝),
    /// matching macOS <c>ExportTile</c> (<c>MacNoteExportSettings.swift</c>) so full-bleed app icons
    /// (flomo / 新枝) and transparent symbol marks (Obsidian / Notion) share one cohesive framed silhouette
    /// in both Light and Dark themes.
    /// </summary>
    public static UIElement? CreateExportBrandTile(string brandId, bool dark, double size = 28)
    {
        if (string.IsNullOrWhiteSpace(brandId)) return null;
        string id = brandId.Trim().ToLowerInvariant();
        bool fullBleed = id is "flomo" or "xinzhi";
        double radius = Math.Round(size * 0.25);
        Color borderColor = dark
            ? Color.FromArgb(46, 255, 255, 255)
            : Color.FromArgb(30, 0, 0, 0);

        if (fullBleed)
        {
            string? path = ResolveBrandLogoAssetPath(id, dark: false);
            if (string.IsNullOrEmpty(path)) return null;
            int decodePx = (int)Math.Ceiling(size * 3);
            var bmp = GetCachedAssetBitmap(path, decodePx, decodePx);
            if (bmp is null) return null;
            return new Border
            {
                Width = size,
                Height = size,
                CornerRadius = new CornerRadius(radius),
                BorderThickness = new Thickness(1),
                BorderBrush = Brush(borderColor),
                Background = new ImageBrush
                {
                    ImageSource = bmp,
                    Stretch = Stretch.UniformToFill,
                },
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            };
        }

        var inner = CreateBrandLogoImage(id, dark: false, size: Math.Round(size * 0.62));
        if (inner is null) return null;
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(radius),
            BorderThickness = new Thickness(1),
            BorderBrush = Brush(borderColor),
            Background = Brush(Colors.White),
            Child = inner,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    public static void ConfigureTitleBar(Window window, bool dark, Color? buttonHoverBg = null)
    {
        // IMPORTANT: Use ONLY Window.ExtendsContentIntoTitleBar + Window.SetTitleBar(dragElement).
        // Never also set AppWindow.TitleBar.ExtendsContentIntoTitleBar = true, because in Windows App SDK
        // that overrides Window.SetTitleBar's Passthrough regions and swallows physical mouse clicks on
        // top-bar buttons/inputs as HTCAPTION window drags (microsoft/microsoft-ui-xaml#8456).
        if (!window.ExtendsContentIntoTitleBar)
            window.ExtendsContentIntoTitleBar = true;

        var appWindow = window.AppWindow;
        if (appWindow is null) return;

        string iconId = App.CurrentApp?.Library?.Prefs.AppIconId ?? DefaultAppIconId;
        ApplyWindowIcon(window, iconId, dark);

        if (!AppWindowTitleBar.IsCustomizationSupported()) return;

        var titleBar = appWindow.TitleBar;
        titleBar.ButtonBackgroundColor = Colors.Transparent;
        titleBar.ButtonInactiveBackgroundColor = Colors.Transparent;

        var palette = Palette(dark);
        titleBar.ButtonForegroundColor = palette.T2;
        titleBar.ButtonInactiveForegroundColor = palette.T3;
        titleBar.ButtonHoverForegroundColor = palette.T1;
        titleBar.ButtonPressedForegroundColor = palette.T1;
        titleBar.ButtonHoverBackgroundColor = buttonHoverBg ?? (dark
            ? Color.FromArgb(20, 255, 255, 255)
            : Color.FromArgb(14, 42, 43, 46));
        titleBar.ButtonPressedBackgroundColor = dark
            ? Color.FromArgb(36, 255, 255, 255)
            : Color.FromArgb(24, 42, 43, 46);
    }

    /// <summary>
    /// Tints the native Windows 11 titlebar caption buttons to harmonize with the active Reader tab's paper color.
    /// </summary>
    public static void ConfigureTitleBarForPaper(Window window, Color? ink1, Color? ink2, bool paperDark)
    {
        var appWindow = window.AppWindow;
        if (appWindow is null || !AppWindowTitleBar.IsCustomizationSupported()) return;

        var titleBar = appWindow.TitleBar;
        titleBar.ButtonBackgroundColor = Colors.Transparent;
        titleBar.ButtonInactiveBackgroundColor = Colors.Transparent;

        var palette = Palette(paperDark);
        Color fg1 = ink1 ?? palette.T1;
        Color fg2 = ink2 ?? palette.T2;
        titleBar.ButtonForegroundColor = fg2;
        titleBar.ButtonInactiveForegroundColor = Color.FromArgb(140, fg2.R, fg2.G, fg2.B);
        titleBar.ButtonHoverForegroundColor = fg1;
        titleBar.ButtonPressedForegroundColor = fg1;
        titleBar.ButtonHoverBackgroundColor = paperDark
            ? Color.FromArgb(22, 255, 255, 255)
            : Color.FromArgb(16, fg1.R, fg1.G, fg1.B);
        titleBar.ButtonPressedBackgroundColor = paperDark
            ? Color.FromArgb(38, 255, 255, 255)
            : Color.FromArgb(28, fg1.R, fg1.G, fg1.B);
    }

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr hwnd);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromRect(ref RECT_WIN32 lprc, uint dwFlags);

    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT_WIN32
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    private const uint MONITOR_DEFAULTTONEAREST = 2;
    private const int MDT_EFFECTIVE_DPI = 0;

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool SetWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass, nuint dwRefData);

    [DllImport("comctl32.dll", SetLastError = true)]
    private static extern bool RemoveWindowSubclass(IntPtr hWnd, SubclassProc pfnSubclass, nuint uIdSubclass);

    [DllImport("comctl32.dll")]
    private static extern IntPtr DefSubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam);

    private delegate IntPtr SubclassProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, nuint dwRefData);

    [StructLayout(LayoutKind.Sequential)]
    private struct POINT_WIN32
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MINMAXINFO
    {
        public POINT_WIN32 ptReserved;
        public POINT_WIN32 ptMaxSize;
        public POINT_WIN32 ptMaxPosition;
        public POINT_WIN32 ptMinTrackSize;
        public POINT_WIN32 ptMaxTrackSize;
    }

    private const uint WM_GETMINMAXINFO = 0x0024;
    private const uint WM_NCDESTROY = 0x0082;
    private const nuint MinSizeSubclassId = 0x5959_4D49;
    private static readonly SubclassProc s_minSizeSubclassDelegate = MinSizeSubclassWndProc;
    private static readonly Dictionary<IntPtr, (int MinWidthDip, int MinHeightDip)> s_windowMinBounds = new();

    private static IntPtr MinSizeSubclassWndProc(IntPtr hWnd, uint uMsg, IntPtr wParam, IntPtr lParam, nuint uIdSubclass, nuint dwRefData)
    {
        if (uMsg == WM_GETMINMAXINFO && lParam != IntPtr.Zero)
        {
            IntPtr res = DefSubclassProc(hWnd, uMsg, wParam, lParam);
            (int minWDip, int minHDip) bounds;
            bool found;
            lock (s_windowMinBounds) found = s_windowMinBounds.TryGetValue(hWnd, out bounds);
            if (found)
            {
                uint dpi = GetDpiForWindow(hWnd);
                double scale = dpi >= 96 ? dpi / 96.0 : 1.0;
                var mmi = Marshal.PtrToStructure<MINMAXINFO>(lParam);
                mmi.ptMinTrackSize.X = Math.Max(mmi.ptMinTrackSize.X, (int)Math.Round(bounds.minWDip * scale));
                mmi.ptMinTrackSize.Y = Math.Max(mmi.ptMinTrackSize.Y, (int)Math.Round(bounds.minHDip * scale));
                Marshal.StructureToPtr(mmi, lParam, fDeleteOld: false);
                return IntPtr.Zero;
            }
            return res;
        }
        else if (uMsg == WM_NCDESTROY)
        {
            lock (s_windowMinBounds) s_windowMinBounds.Remove(hWnd);
            RemoveWindowSubclass(hWnd, s_minSizeSubclassDelegate, uIdSubclass);
        }
        return DefSubclassProc(hWnd, uMsg, wParam, lParam);
    }

    public static void SetWindowMinimumSize(Window window, int minWidthDip, int minHeightDip)
    {
        if (minWidthDip <= 0 || minHeightDip <= 0) return;
        try
        {
            IntPtr hwnd = WindowNative.GetWindowHandle(window);
            if (hwnd == IntPtr.Zero) return;
            bool isNew;
            lock (s_windowMinBounds)
            {
                isNew = !s_windowMinBounds.ContainsKey(hwnd);
                s_windowMinBounds[hwnd] = (minWidthDip, minHeightDip);
            }
            if (isNew)
            {
                SetWindowSubclass(hwnd, s_minSizeSubclassDelegate, MinSizeSubclassId, 0);
            }
        }
        catch { }
    }

    public static uint GetWindowDpi(Window window)
    {
        try
        {
            uint dpi = GetDpiForWindow(WindowNative.GetWindowHandle(window));
            if (dpi >= 96) return dpi;
        }
        catch { }
        return 96;
    }

    public static double GetWindowScale(Window window) => GetWindowDpi(window) / 96.0;

    public static uint GetDpiForWorkArea(Windows.Graphics.RectInt32 workArea, uint fallbackDpi = 96)
    {
        uint safeFallback = fallbackDpi >= 96 ? fallbackDpi : 96;
        try
        {
            var rect = new RECT_WIN32
            {
                Left = workArea.X,
                Top = workArea.Y,
                Right = workArea.X + Math.Max(1, workArea.Width),
                Bottom = workArea.Y + Math.Max(1, workArea.Height),
            };
            IntPtr hMonitor = MonitorFromRect(ref rect, MONITOR_DEFAULTTONEAREST);
            if (hMonitor != IntPtr.Zero
                && GetDpiForMonitor(hMonitor, MDT_EFFECTIVE_DPI, out uint dpiX, out _) == 0
                && dpiX >= 96)
            {
                return dpiX;
            }
        }
        catch { }
        return safeFallback;
    }

    public static IReadOnlyList<MonitorWorkArea> QueryMonitorWorkAreas(Window? preferredWindow = null)
    {
        uint fallbackDpi = preferredWindow is not null ? GetWindowDpi(preferredWindow) : 96;
        var list = new List<MonitorWorkArea>();
        try
        {
            var all = DisplayArea.FindAll();
            int count = all.Count;
            for (int i = 0; i < count; i++)
            {
                var d = all[i];
                if (d is null || d.WorkArea.Width <= 0 || d.WorkArea.Height <= 0) continue;
                uint dpi = GetDpiForWorkArea(d.WorkArea, fallbackDpi);
                list.Add(new MonitorWorkArea(
                    new ScreenRect(d.WorkArea.X, d.WorkArea.Y, d.WorkArea.Width, d.WorkArea.Height),
                    dpi,
                    d.IsPrimary));
            }
        }
        catch { }

        if (list.Count == 0)
        {
            try
            {
                var fallback = preferredWindow?.AppWindow is { } appWin
                    ? DisplayArea.GetFromWindowId(appWin.Id, DisplayAreaFallback.Primary)
                    : DisplayArea.Primary;
                if (fallback is not null && fallback.WorkArea.Width > 0 && fallback.WorkArea.Height > 0)
                {
                    uint dpi = GetDpiForWorkArea(fallback.WorkArea, fallbackDpi);
                    list.Add(new MonitorWorkArea(
                        new ScreenRect(fallback.WorkArea.X, fallback.WorkArea.Y, fallback.WorkArea.Width, fallback.WorkArea.Height),
                        dpi,
                        fallback.IsPrimary));
                }
            }
            catch { }
        }

        return list;
    }

    public static bool TryGetWindowMonitorWorkArea(Window window, out MonitorWorkArea monitor)
    {
        monitor = default;
        var appWindow = window.AppWindow;
        if (appWindow is null) return false;
        try
        {
            var area = DisplayArea.GetFromWindowId(appWindow.Id, DisplayAreaFallback.Nearest)
                ?? DisplayArea.GetFromWindowId(appWindow.Id, DisplayAreaFallback.Primary);
            if (area is null || area.WorkArea.Width <= 0 || area.WorkArea.Height <= 0)
                return false;
            uint dpi = GetDpiForWorkArea(area.WorkArea, GetWindowDpi(window));
            monitor = new MonitorWorkArea(
                new ScreenRect(area.WorkArea.X, area.WorkArea.Y, area.WorkArea.Width, area.WorkArea.Height),
                dpi,
                area.IsPrimary);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsWindowMinimized(Window window)
    {
        var appWindow = window.AppWindow;
        if (appWindow?.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized)
            return true;
        try
        {
            IntPtr hwnd = WindowNative.GetWindowHandle(window);
            if (hwnd != IntPtr.Zero && IsIconic(hwnd))
                return true;
        }
        catch { }
        return false;
    }

    internal static (int WidthDip, int HeightDip) PhysicalSizeToDip(int physicalWidth, int physicalHeight, uint dpi)
    {
        double scale = dpi >= 96 ? dpi / 96.0 : 1.0;
        return (
            Math.Max(320, (int)Math.Round(physicalWidth / scale)),
            Math.Max(240, (int)Math.Round(physicalHeight / scale)));
    }

    public static bool TryGetRestoredWindowSnapshot(
        Window window,
        out ScreenRect physicalRect,
        out int widthDip,
        out int heightDip,
        out uint dpi)
    {
        physicalRect = default;
        widthDip = 0;
        heightDip = 0;
        dpi = 96;

        var appWindow = window.AppWindow;
        if (appWindow is null || !appWindow.IsVisible) return false;
        if (IsWindowMinimized(window)) return false;
        if (appWindow.Presenter is OverlappedPresenter op && op.State != OverlappedPresenterState.Restored)
            return false;
        if (appWindow.Presenter?.Kind == AppWindowPresenterKind.FullScreen)
            return false;

        var pos = appWindow.Position;
        var sz = appWindow.Size;
        var rect = new ScreenRect(pos.X, pos.Y, sz.Width, sz.Height);
        if (!WindowPlacementMath.IsValidLiveWindowRect(rect))
            return false;

        dpi = GetWindowDpi(window);
        (widthDip, heightDip) = PhysicalSizeToDip(sz.Width, sz.Height, dpi);
        physicalRect = rect;
        return true;
    }

    public static bool TryGetRestoredDipSize(Window window, out int widthDip, out int heightDip)
    {
        widthDip = 0;
        heightDip = 0;
        var appWindow = window.AppWindow;
        if (appWindow is null) return false;

        if (IsWindowMinimized(window)) return false;
        if (appWindow.Presenter is OverlappedPresenter op && op.State != OverlappedPresenterState.Restored)
            return false;
        if (appWindow.Presenter?.Kind == AppWindowPresenterKind.FullScreen)
            return false;

        uint dpi = GetWindowDpi(window);
        var sz = appWindow.Size;
        if (sz.Width <= 200 || sz.Height <= 200) return false;
        (widthDip, heightDip) = PhysicalSizeToDip(sz.Width, sz.Height, dpi);
        return true;
    }

    public static void MoveAndResizeExact(AppWindow appWindow, ScreenRect bounds)
    {
        if (!bounds.IsValid) return;
        var target = new Windows.Graphics.RectInt32(bounds.X, bounds.Y, bounds.Width, bounds.Height);
        appWindow.MoveAndResize(target);

        // Moving across mixed-DPI monitors can trigger a synchronous WM_DPICHANGED rescale inside WinUI 3;
        // re-applying once after the window has landed on the target monitor restores exact target pixels.
        var afterPos = appWindow.Position;
        var afterSz = appWindow.Size;
        if (afterPos.X != target.X
            || afterPos.Y != target.Y
            || afterSz.Width != target.Width
            || afterSz.Height != target.Height)
        {
            appWindow.MoveAndResize(target);
        }
    }

    public static void ApplyResolvedWindowBounds(
        Window window,
        ResolvedWindowBounds resolved,
        int minWidthDip = 0,
        int minHeightDip = 0)
    {
        var appWindow = window.AppWindow;
        if (appWindow is null) return;

        if (minWidthDip > 0 && minHeightDip > 0)
        {
            double scale = resolved.TargetMonitor.Scale;
            int effMinW = WindowPlacementMath.ComputeEffectiveMinDip(minWidthDip, scale, resolved.TargetMonitor.WorkArea.Width, floorDip: 320);
            int effMinH = WindowPlacementMath.ComputeEffectiveMinDip(minHeightDip, scale, resolved.TargetMonitor.WorkArea.Height, floorDip: 240);
            SetWindowMinimumSize(window, effMinW, effMinH);
        }

        try
        {
            MoveAndResizeExact(appWindow, resolved.Bounds);
        }
        catch
        {
            try { appWindow.Resize(new Windows.Graphics.SizeInt32(resolved.Bounds.Width, resolved.Bounds.Height)); } catch { }
        }

        if (resolved.ShouldMaximize && appWindow.Presenter is OverlappedPresenter op)
        {
            try { op.Maximize(); } catch { }
        }
    }

    public static void ResizeWindow(Window window, int widthDip, int heightDip, int minWidthDip = 0, int minHeightDip = 0)
    {
        var appWindow = window.AppWindow;
        if (appWindow is null) return;

        double scale = GetWindowScale(window);

        DisplayArea? area = null;
        try { area = DisplayArea.GetFromWindowId(appWindow.Id, DisplayAreaFallback.Primary); } catch { }

        if (minWidthDip > 0 && minHeightDip > 0)
        {
            if (area is not null)
            {
                int maxWorkWDip = Math.Max(320, (int)Math.Floor(area.WorkArea.Width / scale));
                int maxWorkHDip = Math.Max(240, (int)Math.Floor(area.WorkArea.Height / scale));
                minWidthDip = Math.Min(minWidthDip, maxWorkWDip);
                minHeightDip = Math.Min(minHeightDip, maxWorkHDip);
            }
            widthDip = Math.Max(widthDip, minWidthDip);
            heightDip = Math.Max(heightDip, minHeightDip);
            SetWindowMinimumSize(window, minWidthDip, minHeightDip);
        }

        if (appWindow.Presenter is OverlappedPresenter curOp && curOp.State == OverlappedPresenterState.Maximized)
            return;

        int pw = (int)Math.Round(widthDip * scale);
        int ph = (int)Math.Round(heightDip * scale);

        try
        {
            if (area is not null)
            {
                int maxInitialW = (int)(area.WorkArea.Width * 0.90);
                int maxInitialH = (int)(area.WorkArea.Height * 0.88);
                int minPhysW = minWidthDip > 0 ? Math.Min(area.WorkArea.Width, (int)Math.Round(minWidthDip * scale)) : 0;
                int minPhysH = minHeightDip > 0 ? Math.Min(area.WorkArea.Height, (int)Math.Round(minHeightDip * scale)) : 0;
                pw = Math.Clamp(pw, minPhysW, Math.Max(minPhysW, maxInitialW));
                ph = Math.Clamp(ph, minPhysH, Math.Max(minPhysH, maxInitialH));
                int cx = area.WorkArea.X + Math.Max(0, (area.WorkArea.Width - pw) / 2);
                int cy = area.WorkArea.Y + Math.Max(0, (area.WorkArea.Height - ph) / 2);
                appWindow.MoveAndResize(new Windows.Graphics.RectInt32(cx, cy, pw, ph));
                return;
            }
        }
        catch { }

        appWindow.Resize(new Windows.Graphics.SizeInt32(pw, ph));
    }
}
