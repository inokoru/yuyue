using System.Globalization;
using System.Text;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Speech;
using Yuyue.UI.Shell;
using TimeSpan = System.TimeSpan;

namespace Yuyue.UI.Reader;

public enum CastActingCapability
{
    Free,
    EnumMood,
    Plain,
}

/// <summary>
/// Shared Cast acting-capability classifier, mood labels, deterministic character color parser,
/// avatar primitives, and sample-quote resolver used across 01 Listen Bar, 02 Listen Flyout,
/// 03 Bubble Flyout, 04 Cast Right Pane, 05 Theatre Studio, and 07 Theatre Player.
/// </summary>
public static class CastUiHelper
{
    public static readonly (CastMood Mood, string Label)[] MoodChoices =
    [
        (CastMood.Neutral, "自然"),
        (CastMood.Calm, "平静"),
        (CastMood.Warm, "温和"),
        (CastMood.Happy, "开心"),
        (CastMood.Angry, "生气"),
        (CastMood.Sad, "难过"),
        (CastMood.Tense, "紧张"),
        (CastMood.Soft, "轻柔"),
        (CastMood.Whisper, "低声"),
    ];

    public static readonly string[] DirectionPresets =
    [
        "轻柔",
        "低声",
        "急促",
        "冷笑",
        "哽咽",
        "坚定",
    ];

    public static Color SemanticGreen(bool dark) =>
        dark ? Color.FromArgb(255, 0x52, 0xB7, 0x80) : Color.FromArgb(255, 0x2D, 0x8A, 0x56);

    public static Color WithAlpha(Color c, byte alpha) =>
        Color.FromArgb(alpha, c.R, c.G, c.B);

    public static string MoodLabel(CastMood mood)
    {
        foreach (var (m, label) in MoodChoices)
        {
            if (m == mood) return label;
        }
        return "自然";
    }

    public static CastActingCapability GetCapability(string? voiceId)
    {
        string? norm = CastScriptWorker.NormalizeVoiceId(voiceId);
        if (string.IsNullOrWhiteSpace(norm)) return CastActingCapability.Plain;
        if (CloudVoiceService.TryParseFullId(norm, out var prov, out _))
        {
            return prov switch
            {
                CloudTtsProvider.Xiaomi or CloudTtsProvider.Moss or CloudTtsProvider.Gemini
                    or CloudTtsProvider.Fish or CloudTtsProvider.ElevenLabs or CloudTtsProvider.Volcengine
                    or CloudTtsProvider.OpenAi or CloudTtsProvider.DashScope or CloudTtsProvider.SiliconFlow
                    => CastActingCapability.Free,
                CloudTtsProvider.Azure or CloudTtsProvider.MiniMax => CastActingCapability.EnumMood,
                _ => CastActingCapability.Plain,
            };
        }
        return CastActingCapability.Plain;
    }

    public static string CapabilityBadge(string? voiceId) => GetCapability(voiceId) switch
    {
        CastActingCapability.Free => L10n.T("带情绪"),
        CastActingCapability.EnumMood => L10n.T("情绪档位"),
        _ => L10n.T("平调"),
    };

    public static string VoiceSubtitle(SpeechVoiceOption v)
    {
        var parts = new List<string>(3);
        bool offline = v.Kind is SpeechVoiceKind.System or SpeechVoiceKind.Kokoro
            or SpeechVoiceKind.NeuTts or SpeechVoiceKind.Pokka or SpeechVoiceKind.BuiltinCard;
        parts.Add(L10n.T(offline ? "本地离线" : "云端"));
        switch (GetCapability(v.Id))
        {
            case CastActingCapability.Free:
                parts.Add(L10n.T("支持语气提示"));
                break;
            case CastActingCapability.EnumMood:
                parts.Add(L10n.T("固定情绪档位"));
                break;
        }
        return string.Join(" · ", parts);
    }

    public static string CleanVoiceTitle(SpeechVoiceOption? v)
    {
        if (v is null) return L10n.T("默认声音");
        return v.Label.TrimStart('✦', '☁', ' ').Trim();
    }

    public static SpeechVoiceOption? FindVoiceOption(
        IReadOnlyList<SpeechVoiceOption> allVoices,
        string? rawVoiceId)
    {
        string? norm = CastScriptWorker.NormalizeVoiceId(rawVoiceId);
        if (string.IsNullOrWhiteSpace(norm)) return null;
        return allVoices.FirstOrDefault(v =>
            string.Equals(v.Id, rawVoiceId, StringComparison.OrdinalIgnoreCase)
            || string.Equals(CastScriptWorker.NormalizeVoiceId(v.Id) ?? v.Id, norm, StringComparison.OrdinalIgnoreCase));
    }

    public static SpeechVoiceOption? ResolveVoice(
        LibraryService library,
        IReadOnlyList<SpeechVoiceOption> allVoices,
        string charId,
        string language,
        CastConfig config,
        IReadOnlyList<CastCharacter> characters)
    {
        string defaultId = library.Prefs.GetVoiceForLanguage(language);
        SpeechVoiceOption? Fallback() => FindVoiceOption(allVoices, defaultId) ?? allVoices.FirstOrDefault();

        if (charId == "nar")
            return FindVoiceOption(allVoices, config.NarratorVoice) ?? Fallback();
        if (charId == "__dual__")
            return FindVoiceOption(allVoices, config.DialogueVoice) ?? Fallback();

        var ch = characters.FirstOrDefault(c => c.Id == charId);
        if (ch is not null && !string.IsNullOrWhiteSpace(ch.VoiceOverride))
        {
            if (FindVoiceOption(allVoices, ch.VoiceOverride) is { } ov)
                return ov;
        }
        return FindVoiceOption(allVoices, config.DialogueVoice) ?? Fallback();
    }

    public static List<(string Text, string Direction, CastMood Mood)> SampleQuotes(
        YuyueCore core,
        string bookId,
        uint section,
        string charId)
    {
        string[] sents;
        try { sents = core.Sentences(bookId, section); }
        catch { sents = []; }

        if (charId == "nar")
        {
            string line = sents.FirstOrDefault(s => (s ?? "").Trim().Length >= 8)?.Trim()
                ?? "细看形容，与众各别。";
            return [(line, L10n.T("旁白示例句"), CastMood.Neutral)];
        }

        BubbleLine[] bubbles;
        try { bubbles = core.SectionBubbles(bookId, section); }
        catch { bubbles = []; }

        var outList = new List<(string, string, CastMood)>();
        foreach (var b in bubbles)
        {
            if (!string.Equals(b.RoleId, charId, StringComparison.Ordinal)) continue;
            int idx = (int)b.First;
            if (idx < 0 || idx >= sents.Length) continue;
            string raw = (sents[idx] ?? "").Trim();
            if (!string.IsNullOrEmpty(raw))
                outList.Add((raw, b.Direction ?? "", b.Mood));
        }

        if (outList.Count == 0)
        {
            string fallback = sents.FirstOrDefault(s => (s ?? "").Trim().Length >= 8)?.Trim()
                ?? "「你好，这一段由我来读。」";
            outList.Add((fallback, L10n.T("示例句"), CastMood.Neutral));
        }
        return outList;
    }

    public static Color ParseHexColor(string? hex, Color fallback)
    {
        if (string.IsNullOrWhiteSpace(hex)) return fallback;
        string s = hex.Trim().TrimStart('#');
        if (s.Length == 6 &&
            byte.TryParse(s[0..2], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out byte r) &&
            byte.TryParse(s[2..4], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out byte g) &&
            byte.TryParse(s[4..6], NumberStyles.HexNumber, CultureInfo.InvariantCulture, out byte b))
        {
            return Color.FromArgb(255, r, g, b);
        }
        return fallback;
    }

    /// <summary>Deterministic FNV-1a speaker color (never uses randomized string.GetHashCode).</summary>
    public static string DeterministicSpeakerHex(string? id, string name, IReadOnlyDictionary<string, string>? knownColors = null)
    {
        if (knownColors is not null)
        {
            if (!string.IsNullOrEmpty(id) && knownColors.TryGetValue(id, out var byId)) return byId;
            if (!string.IsNullOrEmpty(name) && knownColors.TryGetValue(name, out var byName)) return byName;
        }
        string[] palette = ["#5E7B95", "#8D6E7C", "#807958", "#5C8273", "#6E758C", "#8A6D5D"];
        ulong h = 14695981039346656037UL;
        foreach (byte b in Encoding.UTF8.GetBytes(name ?? ""))
        {
            h ^= b;
            h *= 1099511628211UL;
        }
        return palette[(int)(h % (ulong)palette.Length)];
    }

    public static Border CreateAvatarCircle(string glyph, string? hex, double size, bool active = false, bool dark = false)
    {
        var baseCol = ParseHexColor(hex, dark ? Color.FromArgb(255, 160, 164, 174) : Color.FromArgb(255, 121, 123, 130));
        string text = string.IsNullOrWhiteSpace(glyph) ? "?" : glyph.Trim();
        if (text.Length > 1) text = text[..1];
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 2.0),
            Background = ThemeHelper.Brush(WithAlpha(baseCol, dark ? (byte)56 : (byte)46)),
            BorderBrush = active ? ThemeHelper.Brush(WithAlpha(baseCol, 195)) : null,
            BorderThickness = new Thickness(active ? 1.5 : 0),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = L10n.Skip(new TextBlock
            {
                Text = text,
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = Math.Max(9.5, size * 0.44),
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(baseCol),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }),
        };
    }

    public static Border CreateGhostAvatar(string glyph, double size, bool active, YYPalette p)
    {
        string text = string.IsNullOrWhiteSpace(glyph) ? "旁" : glyph.Trim();
        if (text.Length > 1) text = text[..1];
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 2.0),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = active ? ThemeHelper.Brush(WithAlpha(p.T1, 120)) : null,
            BorderThickness = new Thickness(active ? 1.4 : 0),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = L10n.Skip(new TextBlock
            {
                Text = text,
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = Math.Max(9.5, size * 0.44),
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            }),
        };
    }

    /// <summary>
    /// Creates a pure-white lifted primary pill (#FFFFFF + #1C1E22 ink + soft border/elevation)
    /// adhering strictly to the locked StoryWeave + Windows 11 Fluent 2 button hierarchy (zero flat solid colored CTA).
    /// </summary>
    public static Button CreateLiftedWhitePillButton(
        FrameworkElement content,
        double height,
        bool ambientSurface,
        bool dark,
        bool stretch = true)
    {
        Color fill = (dark && !ambientSurface)
            ? Color.FromArgb(245, 250, 250, 252)
            : Color.FromArgb(255, 255, 255, 255);
        Color hoverFill = Color.FromArgb(255, 245, 246, 248);
        Color pressedFill = Color.FromArgb(255, 236, 238, 241);
        Color ink = Color.FromArgb(255, 0x1C, 0x1E, 0x22);
        Color border = ambientSurface
            ? Color.FromArgb(46, 255, 255, 255)
            : (dark ? Color.FromArgb(40, 255, 255, 255) : Color.FromArgb(28, 0x1C, 0x1E, 0x22));

        var bgBrush = new SolidColorBrush(fill);
        var hoverBrush = new SolidColorBrush(hoverFill);
        var pressBrush = new SolidColorBrush(pressedFill);
        var fgBrush = new SolidColorBrush(ink);

        var btn = new Button
        {
            Content = content,
            Height = height,
            MinHeight = height,
            HorizontalAlignment = stretch ? HorizontalAlignment.Stretch : HorizontalAlignment.Left,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(height / 2.0),
            Background = bgBrush,
            Foreground = fgBrush,
            BorderBrush = new SolidColorBrush(border),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
        };
        btn.Resources["ButtonBackground"] = bgBrush;
        btn.Resources["ButtonBackgroundPointerOver"] = hoverBrush;
        btn.Resources["ButtonBackgroundPressed"] = pressBrush;
        btn.Resources["ButtonForeground"] = fgBrush;
        btn.Resources["ButtonForegroundPointerOver"] = fgBrush;
        btn.Resources["ButtonForegroundPressed"] = fgBrush;
        btn.Resources["ButtonBorderBrush"] = new SolidColorBrush(border);
        btn.Resources["ButtonBorderBrushPointerOver"] = new SolidColorBrush(border);
        return btn;
    }

    public static Button CreateFrostedSecondaryPillButton(
        FrameworkElement content,
        double height,
        bool ambientSurface,
        bool dark,
        bool stretch = true)
    {
        Color fill = ambientSurface
            ? Color.FromArgb(36, 255, 255, 255)
            : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(17, 24, 26, 32));
        Color hoverFill = ambientSurface
            ? Color.FromArgb(52, 255, 255, 255)
            : (dark ? Color.FromArgb(42, 255, 255, 255) : Color.FromArgb(28, 24, 26, 32));
        Color ink = (ambientSurface || dark)
            ? Color.FromArgb(255, 250, 250, 250)
            : Color.FromArgb(255, 0x26, 0x28, 0x2D);
        Color border = ambientSurface
            ? Color.FromArgb(36, 255, 255, 255)
            : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 24, 26, 32));

        var bgBrush = new SolidColorBrush(fill);
        var hoverBrush = new SolidColorBrush(hoverFill);
        var fgBrush = new SolidColorBrush(ink);

        var btn = new Button
        {
            Content = content,
            Height = height,
            MinHeight = height,
            HorizontalAlignment = stretch ? HorizontalAlignment.Stretch : HorizontalAlignment.Left,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            Padding = new Thickness(12, 0, 12, 0),
            CornerRadius = new CornerRadius(height / 2.0),
            Background = bgBrush,
            Foreground = fgBrush,
            BorderBrush = new SolidColorBrush(border),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
        };
        btn.Resources["ButtonBackground"] = bgBrush;
        btn.Resources["ButtonBackgroundPointerOver"] = hoverBrush;
        btn.Resources["ButtonBackgroundPressed"] = hoverBrush;
        btn.Resources["ButtonForeground"] = fgBrush;
        btn.Resources["ButtonForegroundPointerOver"] = fgBrush;
        btn.Resources["ButtonForegroundPressed"] = fgBrush;
        return btn;
    }
}

/// <summary>
/// 04 Cast Right Pane: docked 420px Fluent 2 inspector inside <see cref="ReaderPaneView"/>
/// (<c>OpenRightPane("cast")</c>), replacing the iOS bottom sheet with Windows 11 desktop ergonomics.
/// </summary>
public sealed class CastRightPaneBuilder
{
    private readonly LibraryService _library;
    private readonly Window _ownerWindow;
    private readonly string _bookId;
    private readonly string _bookTitle;
    private readonly string _language;
    private readonly Func<uint> _getSection;
    private readonly Func<string> _getChapterTitle;
    private readonly Func<XamlRoot?> _getXamlRoot;
    private readonly Action _onChanged;
    private readonly Action _onClose;
    private readonly Action<string> _showNotice;
    private readonly Func<string, string?, Action<string>, string?, Task> _openFullVoicePicker;

    private string? _selectedCharId; // null = cast list page; non-null = detail inspector page
    private int _sampleIndex;
    private bool _moreSettingsOpen;
    private string? _previewingKey;
    private int _previewSeq;
    private string? _inlineStatus;

    public CastRightPaneBuilder(
        LibraryService library,
        Window ownerWindow,
        string bookId,
        string bookTitle,
        string language,
        Func<uint> getSection,
        Func<string> getChapterTitle,
        Func<XamlRoot?> getXamlRoot,
        Action onChanged,
        Action onClose,
        Action<string> showNotice,
        Func<string, string?, Action<string>, string?, Task> openFullVoicePicker)
    {
        _library = library;
        _ownerWindow = ownerWindow;
        _bookId = bookId;
        _bookTitle = bookTitle;
        _language = language;
        _getSection = getSection;
        _getChapterTitle = getChapterTitle;
        _getXamlRoot = getXamlRoot;
        _onChanged = onChanged;
        _onClose = onClose;
        _showNotice = showNotice;
        _openFullVoicePicker = openFullVoicePicker;
    }

    public void SelectCharacter(string? charId)
    {
        _selectedCharId = string.IsNullOrWhiteSpace(charId) ? null : charId;
        _sampleIndex = 0;
        _moreSettingsOpen = false;
    }

    public Grid Build(bool dark, Action requestRebuild)
    {
        var p = ThemeHelper.Palette(dark);
        uint section = _getSection();
        string chapterTitle = _getChapterTitle();

        CastConfig config;
        try { config = _library.Core.CastConfig(_bookId); }
        catch { config = new CastConfig(false, CastMode.Off, "cloud_director", null, null, false); }

        CastCharacter[] characters;
        try { characters = _library.Core.CastCharacters(_bookId, section); }
        catch { characters = []; }

        var allVoices = AudioPlayer.GetAllVoiceOptions(_library, _bookId);
        var activeChars = characters.Where(c => c.LinesHere > 0).OrderByDescending(c => c.LinesHere).ToArray();
        var otherChars = characters.Where(c => c.LinesHere == 0).OrderByDescending(c => c.LinesSoFar).ToArray();

        if (_selectedCharId is not null &&
            _selectedCharId != "nar" &&
            _selectedCharId != "__dual__" &&
            !characters.Any(c => c.Id == _selectedCharId))
        {
            _selectedCharId = null;
        }

        var root = new Grid
        {
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        AutomationProperties.SetAutomationId(root, "yy.cast.pane");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Top Header Bar
        var headerBorder = new Border
        {
            Padding = new Thickness(14, 12, 12, 10),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 0, 0, 1),
        };
        var headerGrid = new Grid { ColumnSpacing = 8 };
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        if (_selectedCharId is not null)
        {
            var backInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            backInner.Children.Add(YYIcons.Make("chevron-left", 13, ThemeHelper.Brush(p.T1)));
            backInner.Children.Add(new TextBlock
            {
                Text = L10n.T("返回演员表"),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var backBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Content = backInner,
                HorizontalAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(4, 2, 8, 2),
                MinHeight = 28,
            };
            backBtn.Click += (_, _) =>
            {
                _selectedCharId = null;
                requestRebuild();
            };
            headerGrid.Children.Add(backBtn);
        }
        else
        {
            var titleStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            string heading = config.Mode == CastMode.Off ? L10n.T("朗读声音") : L10n.T("演员表");
            titleStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = heading,
                FontSize = 15,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            }));
            string subLine = string.IsNullOrWhiteSpace(chapterTitle) ? _bookTitle : $"{_bookTitle} · {chapterTitle}";
            titleStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = subLine,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            headerGrid.Children.Add(titleStack);
        }

        var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var moreBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("more", 14, ThemeHelper.Brush(p.T2)),
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
        };
        AutomationProperties.SetAutomationId(moreBtn, "yy.cast.more");
        ToolTipService.SetToolTip(moreBtn, L10n.T("更多"));
        moreBtn.Flyout = BuildOverflowMenu(dark, requestRebuild);
        rightBtns.Children.Add(moreBtn);

        var closeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("xmark", 12, ThemeHelper.Brush(p.T2)),
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
        };
        AutomationProperties.SetAutomationId(closeBtn, "yy.cast.pane.close");
        ToolTipService.SetToolTip(closeBtn, L10n.T("关闭"));
        closeBtn.Click += (_, _) =>
        {
            AudioPlayer.StopActivePreview();
            _previewingKey = null;
            _onClose();
        };
        rightBtns.Children.Add(closeBtn);
        Grid.SetColumn(rightBtns, 1);
        headerGrid.Children.Add(rightBtns);
        headerBorder.Child = headerGrid;
        Grid.SetRow(headerBorder, 0);
        root.Children.Add(headerBorder);

        // Scrollable Body
        var bodyStack = new StackPanel
        {
            Spacing = 12,
            Padding = new Thickness(14, 12, 14, 24),
        };

        if (!string.IsNullOrWhiteSpace(_inlineStatus))
        {
            bodyStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(10, 6, 10, 6),
                Child = L10n.Skip(new TextBlock
                {
                    Text = _inlineStatus,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                }),
            });
        }

        if (_selectedCharId is not null)
        {
            BuildCharacterDetailInto(bodyStack, _selectedCharId, config, characters, allVoices, section, dark, p, requestRebuild);
        }
        else
        {
            BuildCastListInto(bodyStack, config, characters, activeChars, otherChars, allVoices, section, dark, p, requestRebuild);
        }

        var scroller = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = bodyStack,
        };
        Grid.SetRow(scroller, 1);
        root.Children.Add(scroller);
        return root;
    }

    private FlyoutBase BuildOverflowMenu(bool dark, Action requestRebuild) =>
        YYContextMenu.Build(dark, _library.Prefs.Tint, m =>
        {
            m.AddItem("分享角色配置", "share-up", () => _ = ExportScriptAsync(requestRebuild));
            m.AddItem("导入角色配置", "share-down", () => _ = ImportScriptAsync(requestRebuild));
            m.AddSeparator();
            m.AddItem("清空本书角色记录", "trash", () =>
            {
                try
                {
                    _library.Core.CastClearBook(_bookId);
                    _selectedCharId = null;
                    _inlineStatus = L10n.T("已清空本书角色识别");
                    _onChanged();
                    CastScriptWorker.NotifyUpdated(_bookId);
                    requestRebuild();
                }
                catch { }
            }, danger: true);
        });

    private void BuildCastListInto(
        StackPanel body,
        CastConfig config,
        CastCharacter[] characters,
        CastCharacter[] activeChars,
        CastCharacter[] otherChars,
        IReadOnlyList<SpeechVoiceOption> allVoices,
        uint section,
        bool dark,
        YYPalette p,
        Action requestRebuild)
    {
        // 3-mode Cast segmented control: 单声 | 旁白对白 | 全角色
        string curModeKey = config.Mode switch
        {
            CastMode.DualVoice => "dual",
            CastMode.Troupe => "troupe",
            _ => "off",
        };
        var modeSeg = YYChrome.MakeSegmentedBar(
            [("off", "单声"), ("dual", "旁白对白"), ("troupe", "全角色")],
            curModeKey,
            key =>
            {
                var nextMode = key switch
                {
                    "dual" => CastMode.DualVoice,
                    "troupe" => CastMode.Troupe,
                    _ => CastMode.Off,
                };
                var nextCfg = config with { Mode = nextMode, Enabled = nextMode != CastMode.Off };
                try { _library.Core.CastSetConfig(_bookId, nextCfg); } catch { }
                if (nextMode == CastMode.Troupe)
                    CastScriptWorker.EnsureAttributed(_library, _bookId, section, prefetchNext: true, userInitiated: true);
                _onChanged();
                CastScriptWorker.NotifyUpdated(_bookId);
                requestRebuild();
            },
            dark,
            fontSize: 12,
            height: 32,
            stretch: true);
        AutomationProperties.SetAutomationId(modeSeg, "yy.cast.mode");
        body.Children.Add(modeSeg);

        // Live streaming attribution status banner (Troupe mode)
        if (config.Mode == CastMode.Troupe)
        {
            var castState = CastScriptWorker.GetState(_bookId);
            if (!_library.Companion.IsConfigured)
            {
                body.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(p.Warn, dark ? (byte)36 : (byte)26)),
                    Padding = new Thickness(10, 8, 10, 8),
                    Child = new TextBlock
                    {
                        Text = L10n.T("尚未配置书伴服务，暂无法自动识别全角色，可先使用旁白对白模式。"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T1),
                        TextWrapping = TextWrapping.Wrap,
                    },
                });
            }
            else if (castState.Running)
            {
                var runRow = new Grid { ColumnSpacing = 10 };
                runRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                runRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var ring = new ProgressRing
                {
                    IsActive = true,
                    Width = 16,
                    Height = 16,
                    Foreground = ThemeHelper.Brush(p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                runRow.Children.Add(ring);

                var txtStack = new StackPanel { Spacing = 2 };
                txtStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("正在流式识别本章角色…"),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                });
                string detail = castState.TotalQuotes > 0
                    ? L10n.Tr(
                        $"已发现 {activeChars.Length} 位角色 · 匹配 {castState.AppliedQuotes} / {castState.TotalQuotes} 句",
                        $"Found {activeChars.Length} roles · matched {castState.AppliedQuotes} / {castState.TotalQuotes} lines")
                    : L10n.T("正在分析本章对白，角色将逐一出现");
                txtStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = detail,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                }));
                Grid.SetColumn(txtStack, 1);
                runRow.Children.Add(txtStack);

                body.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(10, 8, 10, 8),
                    Child = runRow,
                });
            }
            else if (!string.IsNullOrWhiteSpace(castState.ErrorMessage))
            {
                var errGrid = new Grid { ColumnSpacing = 8 };
                errGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                errGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                errGrid.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = castState.ErrorMessage,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    MaxLines = 3,
                    VerticalAlignment = VerticalAlignment.Center,
                }));

                var retryBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("重试"),
                    Foreground = ThemeHelper.Brush(p.Danger),
                    FontWeight = FontWeights.SemiBold,
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                AutomationProperties.SetAutomationId(retryBtn, "yy.cast.retry");
                retryBtn.Click += (_, _) =>
                {
                    CastScriptWorker.EnsureAttributed(_library, _bookId, section, prefetchNext: true, userInitiated: true);
                    requestRebuild();
                };
                Grid.SetColumn(retryBtn, 1);
                errGrid.Children.Add(retryBtn);

                body.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(p.Danger, dark ? (byte)36 : (byte)24)),
                    Padding = new Thickness(10, 8, 10, 8),
                    Child = errGrid,
                });
            }
        }

        // Mode-specific role list
        if (config.Mode == CastMode.Off)
        {
            body.Children.Add(new TextBlock
            {
                Text = L10n.T("单声模式，全书使用同一朗读声音。"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            body.Children.Add(BuildRoleRow("nar", null, config, characters, allVoices, section, dark, p, requestRebuild));
        }
        else if (config.Mode == CastMode.DualVoice)
        {
            body.Children.Add(new TextBlock
            {
                Text = L10n.T("旁白一个声音，所有角色台词共用一个声音。"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            var group = new StackPanel { Spacing = 4 };
            group.Children.Add(BuildRoleRow("nar", null, config, characters, allVoices, section, dark, p, requestRebuild));
            group.Children.Add(BuildRoleRow("__dual__", null, config, characters, allVoices, section, dark, p, requestRebuild));
            body.Children.Add(group);
        }
        else
        {
            var secHeader = new Grid();
            secHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            secHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            secHeader.Children.Add(new TextBlock
            {
                Text = L10n.T("本章出场"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
            });
            var countHint = L10n.Skip(new TextBlock
            {
                Text = L10n.Tr($"{activeChars.Length + 1} 位 · 点右侧图标试听", $"{activeChars.Length + 1} roles · tap play to audition"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
            });
            Grid.SetColumn(countHint, 1);
            secHeader.Children.Add(countHint);
            body.Children.Add(secHeader);

            var activeList = new StackPanel { Spacing = 2 };
            activeList.Children.Add(BuildRoleRow("nar", null, config, characters, allVoices, section, dark, p, requestRebuild));
            foreach (var ch in activeChars)
                activeList.Children.Add(BuildRoleRow(ch.Id, ch, config, characters, allVoices, section, dark, p, requestRebuild));
            body.Children.Add(activeList);

            if (otherChars.Length > 0)
            {
                var otherHeader = new Grid { Margin = new Thickness(0, 6, 0, 0) };
                otherHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                otherHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                otherHeader.Children.Add(new TextBlock
                {
                    Text = L10n.T("全书其他角色"),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T2),
                });
                var idleHint = new TextBlock
                {
                    Text = L10n.T("本章未发言"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                };
                Grid.SetColumn(idleHint, 1);
                otherHeader.Children.Add(idleHint);
                body.Children.Add(otherHeader);

                var otherList = new StackPanel { Spacing = 2 };
                foreach (var ch in otherChars)
                    otherList.Children.Add(BuildRoleRow(ch.Id, ch, config, characters, allVoices, section, dark, p, requestRebuild));
                body.Children.Add(otherList);
            }

            body.Children.Add(new TextBlock
            {
                Text = L10n.T("声剧与分角色朗读共用这份演员表。生僻字读音可在「书的信息 · 替换规则」里设置。"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(2, 6, 2, 0),
            });
        }
    }

    private Border BuildRoleRow(
        string charId,
        CastCharacter? ch,
        CastConfig config,
        CastCharacter[] characters,
        IReadOnlyList<SpeechVoiceOption> allVoices,
        uint section,
        bool dark,
        YYPalette p,
        Action requestRebuild)
    {
        bool isNar = charId == "nar";
        bool isDual = charId == "__dual__";
        string name = isNar ? L10n.T("旁白") : isDual ? L10n.T("全部对白") : (ch?.Name ?? charId);
        string glyph = isNar ? "旁" : isDual ? "白" : (ch?.Avatar ?? "?");
        var voice = CastUiHelper.ResolveVoice(_library, allVoices, charId, _language, config, characters);
        string pvKey = $"cast:{charId}";
        bool isPlaying = _previewingKey == pvKey;

        var rowGrid = new Grid { ColumnSpacing = 8 };
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var mainInner = new Grid { ColumnSpacing = 10 };
        mainInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        mainInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        mainInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        Border avatar = (isNar || isDual)
            ? CastUiHelper.CreateGhostAvatar(glyph, 34, isPlaying, p)
            : CastUiHelper.CreateAvatarCircle(glyph, ch?.Color, 34, isPlaying, dark);
        mainInner.Children.Add(avatar);

        var nameStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        nameRow.Children.Add(L10n.Skip(new TextBlock
        {
            Text = name,
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        if (ch is not null && ch.LinesHere > 0)
        {
            nameRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.Tr($"{ch.LinesHere} 句", $"{ch.LinesHere}"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            }));
        }
        nameStack.Children.Add(nameRow);
        if (ch is not null && !string.IsNullOrWhiteSpace(ch.VoicePersona))
        {
            nameStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = ch.VoicePersona,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T2),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
        }
        Grid.SetColumn(nameStack, 1);
        mainInner.Children.Add(nameStack);

        var voiceMeta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right };
        voiceMeta.Children.Add(L10n.Skip(new TextBlock
        {
            Text = CastUiHelper.CleanVoiceTitle(voice),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            HorizontalAlignment = HorizontalAlignment.Right,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = 112,
        }));
        voiceMeta.Children.Add(L10n.Skip(new TextBlock
        {
            Text = CastUiHelper.CapabilityBadge(voice?.Id),
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(p.T3),
            HorizontalAlignment = HorizontalAlignment.Right,
        }));
        Grid.SetColumn(voiceMeta, 2);
        mainInner.Children.Add(voiceMeta);

        var openBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Height = double.NaN,
            MinHeight = 0,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Stretch,
            Padding = new Thickness(6, 7, 6, 7),
            CornerRadius = new CornerRadius(8),
            Content = mainInner,
        };
        openBtn.Click += (_, _) =>
        {
            _selectedCharId = charId;
            _sampleIndex = 0;
            _moreSettingsOpen = false;
            requestRebuild();
        };
        rowGrid.Children.Add(openBtn);

        var playBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(isPlaying ? CastUiHelper.WithAlpha(p.T1, 24) : p.Inset),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            VerticalAlignment = VerticalAlignment.Center,
            Content = YYIcons.Make(isPlaying ? "stop" : "play", 10, ThemeHelper.Brush(p.T1), filled: true),
        };
        ToolTipService.SetToolTip(playBtn, L10n.Tr($"试听 {name}", $"Audition {name}"));
        playBtn.Click += (_, _) =>
        {
            var sample = CastUiHelper.SampleQuotes(_library.Core, _bookId, section, isDual ? "nar" : charId).FirstOrDefault();
            _ = TogglePreviewAsync(pvKey, voice?.Id, sample.Text, sample.Direction, sample.Mood, requestRebuild);
        };
        Grid.SetColumn(playBtn, 1);
        rowGrid.Children.Add(playBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = new SolidColorBrush(Colors.Transparent),
            Padding = new Thickness(2, 2, 4, 2),
            Child = rowGrid,
        };
    }

    private void BuildCharacterDetailInto(
        StackPanel body,
        string charId,
        CastConfig config,
        CastCharacter[] characters,
        IReadOnlyList<SpeechVoiceOption> allVoices,
        uint section,
        bool dark,
        YYPalette p,
        Action requestRebuild)
    {
        bool isNar = charId == "nar";
        bool isDual = charId == "__dual__";
        var ch = characters.FirstOrDefault(c => c.Id == charId);
        string name = isNar ? L10n.T("旁白") : isDual ? L10n.T("全部对白") : (ch?.Name ?? charId);
        var curVoice = CastUiHelper.ResolveVoice(_library, allVoices, charId, _language, config, characters);
        var samples = CastUiHelper.SampleQuotes(_library.Core, _bookId, section, isDual ? "nar" : charId);
        var curSample = samples[_sampleIndex % Math.Max(1, samples.Count)];

        // Hero Header
        var hero = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center };
        hero.Children.Add((isNar || isDual)
            ? CastUiHelper.CreateGhostAvatar(isNar ? "旁" : "白", 46, false, p)
            : CastUiHelper.CreateAvatarCircle(ch?.Avatar ?? "?", ch?.Color, 46, false, dark));
        var heroTxt = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        heroTxt.Children.Add(L10n.Skip(new TextBlock
        {
            Text = name,
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 19,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(p.T1),
        }));
        string roleSub = isNar
            ? L10n.T("朗读所有叙述文字")
            : isDual
                ? L10n.T("统一朗读全部角色台词")
                : (ch?.LinesHere ?? 0) > 0
                    ? L10n.Tr($"本章 {ch!.LinesHere} 句台词", $"{ch!.LinesHere} lines in this chapter")
                    : L10n.T("本章暂未发言 · 预设声线");
        heroTxt.Children.Add(L10n.Skip(new TextBlock
        {
            Text = roleSub,
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
        }));
        hero.Children.Add(heroTxt);
        body.Children.Add(hero);

        // Sample Audition Card
        var sampleHead = new Grid();
        sampleHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sampleHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        sampleHead.Children.Add(new TextBlock
        {
            Text = L10n.T("试听当前搭配"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
        });
        if (samples.Count > 1)
        {
            var nextSampleBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("换一句"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
            };
            nextSampleBtn.Click += (_, _) =>
            {
                _sampleIndex++;
                requestRebuild();
            };
            Grid.SetColumn(nextSampleBtn, 1);
            sampleHead.Children.Add(nextSampleBtn);
        }
        body.Children.Add(sampleHead);

        var sampleGrid = new Grid { ColumnSpacing = 10 };
        sampleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sampleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var sampleTextStack = new StackPanel { Spacing = 3 };
        sampleTextStack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = curSample.Text,
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 13.5,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 3,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        sampleTextStack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(curSample.Direction) ? CastUiHelper.CleanVoiceTitle(curVoice) : curSample.Direction,
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        sampleGrid.Children.Add(sampleTextStack);

        bool samplePlaying = _previewingKey == "sample";
        var sampleBtnInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        sampleBtnInner.Children.Add(YYIcons.Make(samplePlaying ? "stop" : "play", 10, ThemeHelper.Brush(p.T1), filled: true));
        sampleBtnInner.Children.Add(new TextBlock
        {
            Text = L10n.T(samplePlaying ? "停止" : "试听"),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        var sampleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(11, 0, 11, 0),
            CornerRadius = new CornerRadius(14),
            VerticalAlignment = VerticalAlignment.Center,
            Content = sampleBtnInner,
        };
        sampleBtn.Click += (_, _) => _ = TogglePreviewAsync("sample", curVoice?.Id, curSample.Text, curSample.Direction, curSample.Mood, requestRebuild);
        Grid.SetColumn(sampleBtn, 1);
        sampleGrid.Children.Add(sampleBtn);

        body.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Inset),
            Padding = new Thickness(12, 10, 12, 10),
            Child = sampleGrid,
        });

        // Voice Sections: 带情绪 / 基础声音
        string langFilter = DevicePrefs.VoiceLanguage(_language);
        var langVoices = allVoices.Where(v =>
            string.IsNullOrWhiteSpace(v.Language)
            || DevicePrefs.VoiceLanguage(v.Language) == langFilter).ToList();
        if (langVoices.Count == 0) langVoices = [.. allVoices];

        var actingVoices = langVoices.Where(v => CastUiHelper.GetCapability(v.Id) != CastActingCapability.Plain).Take(12).ToList();
        var plainVoices = langVoices.Where(v => CastUiHelper.GetCapability(v.Id) == CastActingCapability.Plain).Take(12).ToList();

        void AddVoiceGroup(string title, string sub, List<SpeechVoiceOption> items)
        {
            if (items.Count == 0) return;
            var gHead = new Grid();
            gHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            gHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            gHead.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
            var subTb = new TextBlock { Text = L10n.T(sub), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) };
            Grid.SetColumn(subTb, 1);
            gHead.Children.Add(subTb);
            body.Children.Add(gHead);

            var cardStack = new StackPanel { Spacing = 0 };
            for (int i = 0; i < items.Count; i++)
            {
                if (i > 0)
                    cardStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(44, 0, 10, 0) });
                var v = items[i];
                bool isSel = curVoice is not null && string.Equals(v.Id, curVoice.Id, StringComparison.OrdinalIgnoreCase);
                string pvKey = $"v:{v.Id}";
                bool isPlaying = _previewingKey == pvKey;
                string? occ = OccupiedBy(v.Id, charId, config, characters);

                var rGrid = new Grid { ColumnSpacing = 8, Padding = new Thickness(8, 4, 8, 4) };
                rGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var vPlay = new Button
                {
                    Width = 26,
                    Height = 26,
                    MinWidth = 26,
                    MinHeight = 26,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(13),
                    Background = ThemeHelper.Brush(isPlaying ? CastUiHelper.WithAlpha(p.T1, 24) : p.Card),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    VerticalAlignment = VerticalAlignment.Center,
                    Content = YYIcons.Make(isPlaying ? "stop" : "play", 9.5, ThemeHelper.Brush(p.T2), filled: true),
                };
                vPlay.Click += (_, _) => _ = TogglePreviewAsync(pvKey, v.Id, curSample.Text, "", CastMood.Neutral, requestRebuild);
                rGrid.Children.Add(vPlay);

                var pickInner = new Grid { ColumnSpacing = 6 };
                pickInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                pickInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                pickInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var vMeta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                vMeta.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = CastUiHelper.CleanVoiceTitle(v),
                    FontSize = 12.5,
                    FontWeight = isSel ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                vMeta.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = CastUiHelper.VoiceSubtitle(v),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                pickInner.Children.Add(vMeta);

                if (!string.IsNullOrEmpty(occ))
                {
                    var occTag = new Border
                    {
                        CornerRadius = new CornerRadius(5),
                        Background = ThemeHelper.Brush(p.Card),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        Padding = new Thickness(6, 2, 6, 2),
                        VerticalAlignment = VerticalAlignment.Center,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = occ,
                            FontSize = 10,
                            Foreground = ThemeHelper.Brush(p.T2),
                        }),
                    };
                    Grid.SetColumn(occTag, 1);
                    pickInner.Children.Add(occTag);
                }

                if (isSel)
                {
                    var chk = YYIcons.Make("checkmark", 12, ThemeHelper.Brush(p.T1));
                    chk.VerticalAlignment = VerticalAlignment.Center;
                    Grid.SetColumn(chk, 2);
                    pickInner.Children.Add(chk);
                }

                var pickBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Height = double.NaN,
                    MinHeight = 0,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    VerticalContentAlignment = VerticalAlignment.Stretch,
                    Padding = new Thickness(4, 5, 4, 5),
                    Content = pickInner,
                };
                pickBtn.Click += (_, _) => ApplyVoice(v.Id, charId, config, allVoices, requestRebuild);
                Grid.SetColumn(pickBtn, 1);
                rGrid.Children.Add(pickBtn);
                cardStack.Children.Add(rGrid);
            }

            body.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Inset),
                Child = cardStack,
            });
        }

        AddVoiceGroup("声音", "点左侧按钮可直接试听候选音色", actingVoices);
        AddVoiceGroup("基础声音", "平调朗读", plainVoices);

        var browseAllBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            Content = L10n.T("查看全部声音…"),
            FontSize = 12,
        };
        browseAllBtn.Click += async (_, _) =>
        {
            await _openFullVoicePicker(
                L10n.Tr($"为「{name}」选择声音", $"Choose voice for {name}"),
                curVoice?.Id,
                pickedId => ApplyVoice(pickedId, charId, config, allVoices, requestRebuild),
                name);
        };
        body.Children.Add(browseAllBtn);

        // Collapsible More Settings (Persona, Clone, Merge, Remove)
        if (!isDual)
        {
            var moreHeadInner = new Grid();
            moreHeadInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            moreHeadInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            moreHeadInner.Children.Add(new TextBlock
            {
                Text = L10n.T(isNar ? "更多设置（克隆参考音频）" : "更多设置（声线描述、克隆音色与角色整理）"),
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var chev = YYIcons.Make(_moreSettingsOpen ? "chevron-up" : "chevron-down", 11, ThemeHelper.Brush(p.T3));
            Grid.SetColumn(chev, 1);
            moreHeadInner.Children.Add(chev);

            var moreToggle = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(4, 6, 4, 6),
                Content = moreHeadInner,
            };
            moreToggle.Click += (_, _) =>
            {
                _moreSettingsOpen = !_moreSettingsOpen;
                requestRebuild();
            };
            body.Children.Add(moreToggle);

            if (_moreSettingsOpen)
            {
                if (!isNar)
                {
                    body.Children.Add(new TextBlock
                    {
                        Text = L10n.T("声线描述"),
                        FontSize = 12,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T2),
                    });
                    var personaGrid = new Grid { ColumnSpacing = 8 };
                    personaGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    personaGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var personaBox = new TextBox
                    {
                        Text = ch?.VoicePersona ?? "",
                        PlaceholderText = L10n.T("描述年龄感、音域与语速特征"),
                        FontSize = 12.5,
                    };
                    var savePersonaBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Content = L10n.T("保存"),
                        Height = 32,
                        Padding = new Thickness(12, 0, 12, 0),
                    };
                    savePersonaBtn.Click += (_, _) =>
                    {
                        try
                        {
                            _library.Core.CastEditCharacter(_bookId, new CastEditOp.SetPersona(charId, (personaBox.Text ?? "").Trim()));
                            _inlineStatus = L10n.T("已保存声线描述");
                            _onChanged();
                            CastScriptWorker.NotifyUpdated(_bookId);
                            requestRebuild();
                        }
                        catch { }
                    };
                    personaGrid.Children.Add(personaBox);
                    Grid.SetColumn(savePersonaBtn, 1);
                    personaGrid.Children.Add(savePersonaBtn);
                    body.Children.Add(personaGrid);
                }

                // Clone Voice button
                var cloneInner = new Grid { ColumnSpacing = 10 };
                cloneInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                cloneInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                cloneInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                cloneInner.Children.Add(YYIcons.Make("waveform", 14, ThemeHelper.Brush(p.T2)));
                var cloneTxt = new StackPanel { Spacing = 2 };
                cloneTxt.Children.Add(new TextBlock { Text = L10n.T("上传短音频克隆这个角色的声音"), FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                cloneTxt.Children.Add(new TextBlock { Text = L10n.T("支持 6–10 秒干净人声，自动识别文字"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
                Grid.SetColumn(cloneTxt, 1);
                cloneInner.Children.Add(cloneTxt);
                var cloneChev = YYIcons.Make("chevron-right", 11, ThemeHelper.Brush(p.T3));
                Grid.SetColumn(cloneChev, 2);
                cloneInner.Children.Add(cloneChev);

                var cloneBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(12, 10, 12, 10),
                    UseSystemFocusVisuals = false,
                    Content = cloneInner,
                };
                cloneBtn.Click += async (_, _) =>
                {
                    if (_getXamlRoot() is not { } xr) return;
                    var card = await VoiceCloneAndDramaDialogs.ShowCloneVoiceDialogAsync(_ownerWindow, xr, _library, _bookId, name);
                    if (card is not null)
                    {
                        ApplyVoice(card.Id, charId, config, AudioPlayer.GetAllVoiceOptions(_library, _bookId), requestRebuild);
                        _inlineStatus = L10n.T("已克隆并绑定音色");
                        requestRebuild();
                    }
                };
                body.Children.Add(cloneBtn);

                if (!isNar)
                {
                    var orgCard = new StackPanel { Spacing = 0 };
                    var others = characters.Where(c => c.Id != charId).ToArray();
                    if (others.Length > 0)
                    {
                        var mergeInner = new Grid();
                        mergeInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        mergeInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        var mTxt = new StackPanel { Spacing = 2 };
                        mTxt.Children.Add(new TextBlock { Text = L10n.T("并入其他角色"), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T1) });
                        mTxt.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = L10n.Tr($"把「{name}」的台词合并过去", $"Merge lines from \"{name}\" into another role"),
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(p.T3),
                        }));
                        mergeInner.Children.Add(mTxt);
                        var mChev = YYIcons.Make("chevron-right", 11, ThemeHelper.Brush(p.T3));
                        Grid.SetColumn(mChev, 1);
                        mergeInner.Children.Add(mChev);

                        var mergeBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Stretch,
                            Padding = new Thickness(12, 10, 12, 10),
                            Content = mergeInner,
                        };
                        mergeBtn.Flyout = YYContextMenu.Build(dark, _library.Prefs.Tint, menu =>
                        {
                            foreach (var target in others)
                            {
                                string targetId = target.Id;
                                string targetName = target.Name;
                                menu.AddItem(targetName, "person-circle", () =>
                                {
                                    try
                                    {
                                        _library.Core.CastEditCharacter(_bookId, new CastEditOp.Merge(charId, targetId));
                                        _selectedCharId = targetId;
                                        _inlineStatus = L10n.Tr($"已并入「{targetName}」", $"Merged into \"{targetName}\"");
                                        _onChanged();
                                        CastScriptWorker.NotifyUpdated(_bookId);
                                        requestRebuild();
                                    }
                                    catch { }
                                }, rawText: true);
                            }
                        });
                        orgCard.Children.Add(mergeBtn);
                        orgCard.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                    }

                    var removeTxt = new StackPanel { Spacing = 2 };
                    removeTxt.Children.Add(new TextBlock { Text = L10n.T("移出演员表"), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.Danger) });
                    removeTxt.Children.Add(new TextBlock { Text = L10n.T("不再单独配音，台词改由旁白朗读"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
                    var removeBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        Padding = new Thickness(12, 10, 12, 10),
                        Content = removeTxt,
                    };
                    removeBtn.Click += (_, _) =>
                    {
                        try
                        {
                            _library.Core.CastEditCharacter(_bookId, new CastEditOp.RemoveCharacter(charId));
                            _selectedCharId = null;
                            _inlineStatus = L10n.T("已移出演员表，台词改由旁白朗读");
                            _onChanged();
                            CastScriptWorker.NotifyUpdated(_bookId);
                            requestRebuild();
                        }
                        catch { }
                    };
                    orgCard.Children.Add(removeBtn);

                    body.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(10),
                        Background = ThemeHelper.Brush(p.Inset),
                        Child = orgCard,
                    });
                }
            }
        }
    }

    private static string? OccupiedBy(
        string voiceId,
        string exceptCharId,
        CastConfig config,
        CastCharacter[] characters)
    {
        if (exceptCharId != "nar" && string.Equals(config.NarratorVoice, voiceId, StringComparison.OrdinalIgnoreCase))
            return L10n.T("旁白在用");
        var other = characters.FirstOrDefault(c =>
            c.Id != exceptCharId && string.Equals(c.VoiceOverride, voiceId, StringComparison.OrdinalIgnoreCase));
        if (other is not null)
            return L10n.Tr($"{other.Name}在用", $"Used by {other.Name}");
        return null;
    }

    private void ApplyVoice(
        string voiceId,
        string charId,
        CastConfig config,
        IReadOnlyList<SpeechVoiceOption> allVoices,
        Action requestRebuild)
    {
        string norm = CastScriptWorker.NormalizeVoiceId(voiceId) ?? voiceId;
        try
        {
            if (charId == "nar")
                _library.Core.CastSetConfig(_bookId, config with { NarratorVoice = norm });
            else if (charId == "__dual__")
                _library.Core.CastSetConfig(_bookId, config with { DialogueVoice = norm });
            else
                _library.Core.CastEditCharacter(_bookId, new CastEditOp.SetVoice(charId, norm));

            var opt = CastUiHelper.FindVoiceOption(allVoices, norm);
            if (opt is not null)
                _inlineStatus = L10n.Tr($"已改用「{CastUiHelper.CleanVoiceTitle(opt)}」", $"Switched to \"{CastUiHelper.CleanVoiceTitle(opt)}\"");
            _onChanged();
            CastScriptWorker.NotifyUpdated(_bookId);
            requestRebuild();
        }
        catch { }
    }

    private async Task TogglePreviewAsync(
        string key,
        string? voiceId,
        string? text,
        string direction,
        CastMood mood,
        Action requestRebuild)
    {
        if (_previewingKey == key)
        {
            _previewSeq++;
            _previewingKey = null;
            AudioPlayer.StopActivePreview();
            requestRebuild();
            return;
        }
        if (string.IsNullOrWhiteSpace(voiceId)) return;

        int mySeq = ++_previewSeq;
        _previewingKey = key;
        requestRebuild();
        try
        {
            string spoken = string.IsNullOrWhiteSpace(text) ? L10n.T("你好，这一段由我来读。") : text;
            var acting = CloudVoiceActing.FromParts(direction, mood, UtteranceKind.Dialogue);
            await AudioPlayer.PreviewVoiceWithActingAsync(_library, voiceId, _language, _library.Prefs.SpeechRate, spoken, acting);
        }
        catch { }
        finally
        {
            if (_previewSeq == mySeq && _previewingKey == key)
            {
                _previewingKey = null;
                _ownerWindow.DispatcherQueue?.TryEnqueue(() => requestRebuild());
            }
        }
    }

    private async Task ExportScriptAsync(Action requestRebuild)
    {
        try
        {
            string json = _library.Core.CastExportScript(_bookId);
            string safe = ChapterAudioExporter.SanitizeFileName(_bookTitle, "cast");
            string? path = await NativePickerHelper.PickSaveFileAsync(
                _ownerWindow,
                $"{safe}.yyscript",
                [("Yuyue Script (*.yyscript.json)", [".json"])],
                PickerLocationId.DocumentsLibrary);
            if (string.IsNullOrWhiteSpace(path)) return;
            await File.WriteAllTextAsync(path, json, new UTF8Encoding(false));
            _inlineStatus = L10n.T("已导出角色配置");
            _showNotice(L10n.T("已导出角色配置"));
            requestRebuild();
        }
        catch
        {
            _inlineStatus = L10n.T("导出角色配置失败");
            requestRebuild();
        }
    }

    private async Task ImportScriptAsync(Action requestRebuild)
    {
        try
        {
            string? path = await NativePickerHelper.PickSingleFileAsync(
                _ownerWindow,
                [".json", ".yyscript", ".txt"],
                PickerLocationId.DocumentsLibrary);
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return;
            string json = await File.ReadAllTextAsync(path, Encoding.UTF8);
            uint count = _library.Core.CastImportScript(_bookId, json);
            _inlineStatus = L10n.Tr($"已导入 {count} 条角色配置", $"Imported {count} cast items");
            _onChanged();
            CastScriptWorker.NotifyUpdated(_bookId);
            requestRebuild();
        }
        catch
        {
            _inlineStatus = L10n.T("角色配置格式无法识别");
            requestRebuild();
        }
    }
}
