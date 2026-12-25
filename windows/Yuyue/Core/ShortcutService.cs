using System.Linq;
using System.Text.Json;
using Windows.System;

namespace Yuyue.Core;

/// <summary>
/// Manages customizable Windows keyboard shortcuts backed by <c>yuyue-core</c>'s canonical
/// shortcut engine (<c>shortcuts.rs</c>). Overrides are persisted per-device in
/// <see cref="DevicePrefs.CustomShortcutsJson"/>.
/// </summary>
public sealed class ShortcutService
{
    private readonly DevicePrefs _prefs;
    private readonly Action _savePrefs;
    private readonly object _gate = new();
    private Dictionary<string, string> _overrides = new(StringComparer.Ordinal);
    private IReadOnlyList<ShortcutSpec> _specs = Array.Empty<ShortcutSpec>();
    private IReadOnlyList<ShortcutBinding> _bindings = Array.Empty<ShortcutBinding>();
    private Dictionary<string, ShortcutBinding> _byId = new(StringComparer.Ordinal);
    private Dictionary<string, string> _chordToAction = new(StringComparer.Ordinal);

    /// <summary>
    /// True while Settings → 快捷键 is actively recording a keystroke, so window-level
    /// hotkeys in <c>MainWindow</c> yield all keys to the recorder control.
    /// </summary>
    public static volatile bool IsRecording;

    public event Action? Changed;

    public ShortcutService(LibraryService library)
        : this(library.Prefs, library.SavePrefs)
    {
    }

    internal ShortcutService(DevicePrefs prefs, Action savePrefs)
    {
        _prefs = prefs;
        _savePrefs = savePrefs;
        _specs = YuyueCoreMethods.ShortcutCatalog(ShortcutPlatform.Windows);
        Reload();
    }

    public IReadOnlyList<ShortcutSpec> Specs => _specs;

    public IReadOnlyList<ShortcutBinding> Bindings
    {
        get { lock (_gate) return _bindings; }
    }

    public bool HasCustomBindings
    {
        get { lock (_gate) return _bindings.Any(b => b.IsCustom); }
    }

    public int CustomCount
    {
        get { lock (_gate) return _bindings.Count(b => b.IsCustom); }
    }

    public void Reload()
    {
        lock (_gate)
        {
            _overrides = ParseOverrides(_prefs.CustomShortcutsJson);
            RebuildLocked();
        }
    }

    public ShortcutBinding? GetBinding(string actionId)
    {
        lock (_gate)
            return _byId.TryGetValue(actionId, out var b) ? b : null;
    }

    public string GetChord(string actionId) => GetBinding(actionId)?.Chord ?? "";

    public string GetDisplayLabel(string actionId) => GetBinding(actionId)?.DisplayLabel ?? "";

    public string? ResolveAction(string? canonicalChord)
    {
        if (string.IsNullOrWhiteSpace(canonicalChord)) return null;
        lock (_gate)
            return _chordToAction.TryGetValue(canonicalChord, out var actionId) ? actionId : null;
    }

    public string? ResolveAction(VirtualKey key, bool ctrl, bool shift, bool alt) =>
        ResolveAction(CanonicalChordFromKey(key, ctrl, shift, alt));

    public string? ResolveWebAction(string? key, string? code, bool ctrl, bool shift, bool alt) =>
        ResolveAction(CanonicalChordFromWebKey(key, code, ctrl, shift, alt));

    public bool Matches(string actionId, VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        string target = GetChord(actionId);
        if (string.IsNullOrEmpty(target)) return false;
        string? got = CanonicalChordFromKey(key, ctrl, shift, alt);
        return string.Equals(got, target, StringComparison.Ordinal);
    }

    public bool TryAssign(
        string actionId,
        string rawChord,
        bool replaceConflict,
        out ShortcutValidationError? validationError,
        out ShortcutConflict? conflict)
    {
        validationError = null;
        conflict = null;

        string? normalized = YuyueCoreMethods.ShortcutNormalizeChord(rawChord ?? "", ShortcutPlatform.Windows);
        if (normalized is null)
        {
            validationError = ShortcutValidationError.InvalidFormat;
            return false;
        }

        var vErr = YuyueCoreMethods.ShortcutValidateChord(actionId, normalized, ShortcutPlatform.Windows);
        if (vErr is not null)
        {
            validationError = vErr;
            return false;
        }

        lock (_gate)
        {
            string json = SerializeOverridesLocked();
            if (!string.IsNullOrEmpty(normalized))
            {
                var found = YuyueCoreMethods.ShortcutFindConflict(actionId, normalized, json, ShortcutPlatform.Windows);
                if (found is not null)
                {
                    if (!replaceConflict)
                    {
                        conflict = found;
                        return false;
                    }
                    _overrides[found.ActionId] = "";
                }
            }

            string defChord = _specs.FirstOrDefault(s => s.Id == actionId)?.DefaultChord ?? "";
            if (string.Equals(normalized, defChord, StringComparison.Ordinal))
                _overrides.Remove(actionId);
            else
                _overrides[actionId] = normalized;

            PersistLocked();
        }

        Changed?.Invoke();
        return true;
    }

    public void ResetAction(string actionId)
    {
        bool changed;
        lock (_gate)
        {
            changed = _overrides.Remove(actionId);
            if (changed) PersistLocked();
        }
        if (changed) Changed?.Invoke();
    }

    public void ResetAll()
    {
        bool changed;
        lock (_gate)
        {
            changed = _overrides.Count > 0;
            if (changed)
            {
                _overrides.Clear();
                PersistLocked();
            }
        }
        if (changed) Changed?.Invoke();
    }

    public static string? CanonicalChordFromKey(VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        string? token = KeyTokenFromVirtualKey(key);
        if (token is null) return null;
        return BuildCanonicalChord(token, ctrl, shift, alt);
    }

    public static string? CanonicalChordFromWebKey(string? key, string? code, bool ctrl, bool shift, bool alt)
    {
        string? token = KeyTokenFromWebKey(key ?? "", code ?? "");
        if (token is null) return null;
        return BuildCanonicalChord(token, ctrl, shift, alt);
    }

    private static string? BuildCanonicalChord(string keyToken, bool ctrl, bool shift, bool alt)
    {
        var parts = new List<string>(4);
        if (ctrl) parts.Add("Primary");
        if (alt) parts.Add("Alt");
        if (shift) parts.Add("Shift");
        parts.Add(keyToken);
        return YuyueCoreMethods.ShortcutNormalizeChord(string.Join("+", parts), ShortcutPlatform.Windows);
    }

    private static string? KeyTokenFromVirtualKey(VirtualKey key)
    {
        if (key >= VirtualKey.A && key <= VirtualKey.Z)
            return ((char)('a' + ((int)key - (int)VirtualKey.A))).ToString();
        if (key >= VirtualKey.Number0 && key <= VirtualKey.Number9)
            return ((char)('0' + ((int)key - (int)VirtualKey.Number0))).ToString();
        if (key >= VirtualKey.NumberPad0 && key <= VirtualKey.NumberPad9)
            return ((char)('0' + ((int)key - (int)VirtualKey.NumberPad0))).ToString();
        if (key >= VirtualKey.F1 && key <= VirtualKey.F12)
            return "f" + (1 + ((int)key - (int)VirtualKey.F1));

        return (int)key switch
        {
            (int)VirtualKey.Space => "space",
            (int)VirtualKey.Up => "up",
            (int)VirtualKey.Down => "down",
            (int)VirtualKey.Left => "left",
            (int)VirtualKey.Right => "right",
            (int)VirtualKey.PageUp => "pageup",
            (int)VirtualKey.PageDown => "pagedown",
            (int)VirtualKey.Home => "home",
            (int)VirtualKey.End => "end",
            (int)VirtualKey.Enter => "return",
            (int)VirtualKey.Tab => "tab",
            (int)VirtualKey.Add or 187 => "+",
            (int)VirtualKey.Subtract or 189 => "-",
            219 => "[",
            221 => "]",
            188 => ",",
            190 => ".",
            191 => "/",
            186 => ";",
            222 => "'",
            220 => "\\",
            192 => "`",
            _ => null,
        };
    }

    private static string? KeyTokenFromWebKey(string k, string c)
    {
        if (c == "Space" || k is " " or "Spacebar") return "space";
        if (c == "BracketLeft" || k == "[") return "[";
        if (c == "BracketRight" || k == "]") return "]";
        if (c is "Equal" or "NumpadAdd" || k is "+" or "=") return "+";
        if (c is "Minus" or "NumpadSubtract" || k is "-" or "_") return "-";
        if (c.Length == 4 && c.StartsWith("Key", StringComparison.Ordinal))
            return char.ToLowerInvariant(c[3]).ToString();
        if (c.Length == 6 && c.StartsWith("Digit", StringComparison.Ordinal))
            return c[5].ToString();
        if (c.Length == 7 && c.StartsWith("Numpad", StringComparison.Ordinal) && char.IsDigit(c[6]))
            return c[6].ToString();

        return k switch
        {
            "ArrowUp" => "up",
            "ArrowDown" => "down",
            "ArrowLeft" => "left",
            "ArrowRight" => "right",
            "PageUp" => "pageup",
            "PageDown" => "pagedown",
            "Home" => "home",
            "End" => "end",
            "Enter" => "return",
            "Tab" => "tab",
            "," or "." or "/" or ";" or "'" or "\\" or "`" => k,
            _ when k.Length == 1 && (char.IsAsciiLetter(k[0]) || char.IsAsciiDigit(k[0])) => k.ToLowerInvariant(),
            _ when k.Length is 2 or 3 && (k[0] == 'F' || k[0] == 'f') && int.TryParse(k[1..], out int fn) && fn is >= 1 and <= 12 => "f" + fn,
            _ => null,
        };
    }

    public static string FormatChord(string chord) =>
        YuyueCoreMethods.ShortcutFormatChord(chord ?? "", ShortcutPlatform.Windows);

    public static string ValidationMessage(ShortcutValidationError error) => error switch
    {
        ShortcutValidationError.ReservedSystem => "该组合键为系统或编辑保留快捷键，无法占用",
        ShortcutValidationError.ModifierRequired => "该操作需搭配 Ctrl / Alt 或使用功能键（F1–F12）",
        _ => "暂不支持此按键组合，请换一个快捷键",
    };

    public static string GetCategoryTitle(ShortcutCategory category) => category switch
    {
        ShortcutCategory.Navigation => "翻页与导航",
        ShortcutCategory.Reading => "阅读与搜索",
        ShortcutCategory.Listening => "听书朗读",
        ShortcutCategory.Window => "窗口与面板",
        _ => "快捷键",
    };

    public static string GetActionTitle(string actionId) => actionId switch
    {
        "next_page" => "下一页",
        "prev_page" => "上一页",
        "next_chapter" => "下一章",
        "prev_chapter" => "上一章",
        "jump_progress" => "跳到进度",
        "book_search" => "书内搜索",
        "search_next" => "搜索下一处",
        "search_prev" => "搜索上一处",
        "toggle_bookmark" => "加书签 / 取消书签",
        "font_increase" => "字号大一号",
        "font_decrease" => "字号小一号",
        "toggle_translate" => "译文对照",
        "toggle_play" => "朗读 / 暂停",
        "prev_sentence" => "上一句",
        "next_sentence" => "下一句",
        "replay_sentence" => "重播当前句",
        "quick_search" => "搜索 / 问书伴",
        "toggle_toc" => "目录",
        "toggle_sidebar" => "显示或收起侧栏",
        "toggle_companion" => "书伴",
        "toggle_immersive" => "全屏阅读",
        _ => actionId,
    };

    private static Dictionary<string, string> ParseOverrides(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new(StringComparer.Ordinal);
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, string>>(json)
                ?? new(StringComparer.Ordinal);
        }
        catch
        {
            return new(StringComparer.Ordinal);
        }
    }

    private string SerializeOverridesLocked() =>
        _overrides.Count == 0 ? "{}" : JsonSerializer.Serialize(_overrides);

    private void RebuildLocked()
    {
        string json = SerializeOverridesLocked();
        _bindings = YuyueCoreMethods.ShortcutResolveBindings(json, ShortcutPlatform.Windows);
        _byId = new Dictionary<string, ShortcutBinding>(StringComparer.Ordinal);
        _chordToAction = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var b in _bindings)
        {
            _byId[b.Id] = b;
            if (!string.IsNullOrEmpty(b.Chord) && !_chordToAction.ContainsKey(b.Chord))
                _chordToAction[b.Chord] = b.Id;
        }
    }

    private void PersistLocked()
    {
        _prefs.CustomShortcutsJson = _overrides.Count == 0 ? "" : JsonSerializer.Serialize(_overrides);
        RebuildLocked();
        _savePrefs();
    }
}
