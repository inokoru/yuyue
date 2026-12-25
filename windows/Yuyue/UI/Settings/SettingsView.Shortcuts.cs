using System.Linq;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI.Core;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Settings;

public sealed partial class SettingsView
{
    private string? _recordingShortcutId;
    private string? _shortcutNotice;
    private (string ActionId, string Chord, ShortcutConflict Conflict)? _pendingShortcutConflict;

    private void StopShortcutRecording()
    {
        _recordingShortcutId = null;
        ShortcutService.IsRecording = false;
    }

    private void BuildShortcutsPage(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var shortcuts = _library.Shortcuts;

        if (_pendingShortcutConflict is { } pending)
        {
            string keyLabel = ShortcutService.FormatChord(pending.Chord);
            string holder = L10n.T(ShortcutService.GetActionTitle(pending.Conflict.ActionId));
            string target = L10n.T(ShortcutService.GetActionTitle(pending.ActionId));

            var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var cancelBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T("取消"),
            };
            cancelBtn.Click += (_, _) =>
            {
                _pendingShortcutConflict = null;
                RenderActivePage();
            };
            var replaceBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                Content = L10n.T("替换"),
            };
            replaceBtn.Click += (_, _) =>
            {
                shortcuts.TryAssign(pending.ActionId, pending.Chord, replaceConflict: true, out _, out _);
                _pendingShortcutConflict = null;
                _shortcutNotice = null;
                RenderActivePage();
            };
            acts.Children.Add(cancelBtn);
            acts.Children.Add(replaceBtn);

            PageBodyStack.Children.Add(new FluentSettingsCard(
                "快捷键冲突",
                $"「{keyLabel}」已被「{holder}」占用，是否改为分配给「{target}」？",
                "info-circle",
                acts,
                dark: dark));
        }
        else if (!string.IsNullOrWhiteSpace(_shortcutNotice))
        {
            var dismissBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("知道了"),
            };
            dismissBtn.Click += (_, _) =>
            {
                _shortcutNotice = null;
                RenderActivePage();
            };
            PageBodyStack.Children.Add(new FluentSettingsCard(
                "无法设置此快捷键",
                _shortcutNotice,
                "info-circle",
                dismissBtn,
                dark: dark));
        }

        ShortcutCategory[] categories =
        [
            ShortcutCategory.Navigation,
            ShortcutCategory.Reading,
            ShortcutCategory.Listening,
            ShortcutCategory.Window,
        ];

        bool isFirst = true;
        foreach (var category in categories)
        {
            var items = shortcuts.Specs.Where(s => s.Category == category).ToArray();
            if (items.Length == 0) continue;

            PageBodyStack.Children.Add(MakeSectionHeader(ShortcutService.GetCategoryTitle(category), dark, first: isFirst));
            isFirst = false;

            foreach (var spec in items)
            {
                var binding = shortcuts.GetBinding(spec.Id);
                bool isRecording = string.Equals(_recordingShortcutId, spec.Id, StringComparison.Ordinal);
                bool isCustom = binding?.IsCustom == true;
                string label = binding?.DisplayLabel ?? "";

                var rightStack = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    VerticalAlignment = VerticalAlignment.Center,
                };

                if (isCustom && !isRecording)
                {
                    string resetId = spec.Id;
                    var resetBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("恢复默认"),
                        FontSize = 11.5,
                        MinHeight = 26,
                    };
                    resetBtn.Click += (_, _) =>
                    {
                        StopShortcutRecording();
                        _pendingShortcutConflict = null;
                        _shortcutNotice = null;
                        shortcuts.ResetAction(resetId);
                        RenderActivePage();
                    };
                    rightStack.Children.Add(resetBtn);
                }

                string capId = spec.Id;
                var recordBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    MinWidth = 96,
                    Height = 30,
                    Padding = new Thickness(12, 0, 12, 0),
                    Content = isRecording
                        ? L10n.T("按下快捷键…")
                        : (string.IsNullOrEmpty(label) ? L10n.T("未设置") : label),
                    Foreground = ThemeHelper.Brush(
                        isRecording ? tc.Accent : (string.IsNullOrEmpty(label) ? p.T3 : p.T1)),
                    BorderBrush = ThemeHelper.Brush(isRecording ? tc.Accent : p.Line),
                    BorderThickness = new Thickness(isRecording ? 1.5 : 1.0),
                };
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(recordBtn, $"yy.shortcut.{spec.Id}");

                recordBtn.Click += (_, _) =>
                {
                    if (string.Equals(_recordingShortcutId, capId, StringComparison.Ordinal))
                    {
                        StopShortcutRecording();
                        RenderActivePage();
                        return;
                    }
                    _pendingShortcutConflict = null;
                    _shortcutNotice = null;
                    _recordingShortcutId = capId;
                    ShortcutService.IsRecording = true;
                    RenderActivePage();
                };

                if (isRecording)
                {
                    recordBtn.PreviewKeyDown += (_, e) => HandleShortcutRecordKeyDown(capId, e);
                    recordBtn.LostFocus += (_, _) =>
                    {
                        if (string.Equals(_recordingShortcutId, capId, StringComparison.Ordinal))
                        {
                            StopShortcutRecording();
                            if (!_disposed && _activePage == "shortcuts")
                                RenderActivePage();
                        }
                    };
                    recordBtn.Loaded += (_, _) =>
                    {
                        if (string.Equals(_recordingShortcutId, capId, StringComparison.Ordinal))
                            recordBtn.Focus(FocusState.Programmatic);
                    };
                }

                rightStack.Children.Add(recordBtn);

                PageBodyStack.Children.Add(new FluentSettingsCard(
                    ShortcutService.GetActionTitle(spec.Id),
                    isCustom ? "已自定义" : null,
                    "keyboard",
                    rightStack,
                    dark: dark));
            }
        }

        var resetAllBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("恢复全部默认"),
            IsEnabled = shortcuts.HasCustomBindings,
        };
        resetAllBtn.Click += (_, _) =>
        {
            StopShortcutRecording();
            _pendingShortcutConflict = null;
            _shortcutNotice = null;
            shortcuts.ResetAll();
            RenderActivePage();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "恢复默认快捷键",
            "点击任意快捷键按钮后直接按键录制；按 Esc 取消，按 Backspace 或 Delete 清除绑定",
            "keyboard",
            resetAllBtn,
            dark: dark));
    }

    private void HandleShortcutRecordKeyDown(string actionId, KeyRoutedEventArgs e)
    {
        if (!string.Equals(_recordingShortcutId, actionId, StringComparison.Ordinal)) return;
        e.Handled = true;

        var key = e.Key;
        // Ignore bare modifier presses until a real key is pressed.
        if (key is VirtualKey.Control or VirtualKey.LeftControl or VirtualKey.RightControl
            or VirtualKey.Shift or VirtualKey.LeftShift or VirtualKey.RightShift
            or VirtualKey.Menu or VirtualKey.LeftMenu or VirtualKey.RightMenu
            or VirtualKey.LeftWindows or VirtualKey.RightWindows)
        {
            return;
        }

        if (key == VirtualKey.Escape)
        {
            StopShortcutRecording();
            RenderActivePage();
            return;
        }

        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        bool alt = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down);

        if (!ctrl && !shift && !alt && (key == VirtualKey.Back || key == VirtualKey.Delete))
        {
            StopShortcutRecording();
            _pendingShortcutConflict = null;
            _shortcutNotice = null;
            _library.Shortcuts.TryAssign(actionId, "", replaceConflict: false, out _, out _);
            RenderActivePage();
            return;
        }

        string? chord = ShortcutService.CanonicalChordFromKey(key, ctrl, shift, alt);
        if (chord is null)
        {
            _shortcutNotice = ShortcutService.ValidationMessage(ShortcutValidationError.InvalidFormat);
            StopShortcutRecording();
            RenderActivePage();
            return;
        }

        StopShortcutRecording();
        if (_library.Shortcuts.TryAssign(actionId, chord, replaceConflict: false, out var valErr, out var conflict))
        {
            _shortcutNotice = null;
            _pendingShortcutConflict = null;
        }
        else if (valErr is { } err)
        {
            _pendingShortcutConflict = null;
            _shortcutNotice = ShortcutService.ValidationMessage(err);
        }
        else if (conflict is not null)
        {
            _shortcutNotice = null;
            _pendingShortcutConflict = (actionId, chord, conflict);
        }

        RenderActivePage();
    }
}
