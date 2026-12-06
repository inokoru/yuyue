using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Windows.UI.Text;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

/// <summary>
/// 1:1 alignment with macOS <c>ReplaceRules.swift</c> (<c>替换规则</c>) and
/// <c>TxtLayout.swift</c> (<c>编码和目录</c>):
/// live 250ms debounced rule preview with strikethrough before/after sample,
/// Legado / JSON replace-rule import, midpoint reordering, 5-second undo,
/// cross-scope banner, TXT re-chaptering reset, and long-chapter anomaly warning &amp; jump.
/// </summary>
public static class BookToolsDialogs
{
    [DllImport("user32.dll")]
    private static extern IntPtr GetActiveWindow();

    private static int ImportReplaceRulesFromJson(LibraryService library, string json, string? targetBookId)
    {
        using var doc = JsonDocument.Parse(json);
        int imported = 0;

        void TrySaveElement(JsonElement el)
        {
            if (el.ValueKind != JsonValueKind.Object) return;
            string? find = null;
            string replace = "";
            bool isRegex = false;
            bool speechOnly = false;
            bool enabled = true;

            foreach (var prop in el.EnumerateObject())
            {
                string key = prop.Name;
                if (key.Equals("pattern", StringComparison.OrdinalIgnoreCase) || key.Equals("find", StringComparison.OrdinalIgnoreCase))
                    find = prop.Value.ValueKind == JsonValueKind.String ? prop.Value.GetString() : null;
                else if (key.Equals("replacement", StringComparison.OrdinalIgnoreCase) || key.Equals("replace", StringComparison.OrdinalIgnoreCase))
                    replace = prop.Value.ValueKind == JsonValueKind.String ? (prop.Value.GetString() ?? "") : "";
                else if (key.Equals("isRegex", StringComparison.OrdinalIgnoreCase) || key.Equals("regex", StringComparison.OrdinalIgnoreCase))
                    isRegex = prop.Value.ValueKind == JsonValueKind.True || (prop.Value.ValueKind == JsonValueKind.Number && prop.Value.TryGetInt32(out int rv) && rv != 0);
                else if (key.Equals("speechOnly", StringComparison.OrdinalIgnoreCase) || key.Equals("speech_only", StringComparison.OrdinalIgnoreCase))
                    speechOnly = prop.Value.ValueKind == JsonValueKind.True;
                else if (key.Equals("isEnabled", StringComparison.OrdinalIgnoreCase) || key.Equals("enabled", StringComparison.OrdinalIgnoreCase))
                    enabled = prop.Value.ValueKind != JsonValueKind.False && !(prop.Value.ValueKind == JsonValueKind.Number && prop.Value.TryGetInt32(out int ev) && ev == 0);
            }

            if (string.IsNullOrEmpty(find)) return;
            try
            {
                library.Core.SaveReplaceRule(new ReplaceRule("", targetBookId, find, replace, isRegex, speechOnly, enabled, 0));
                imported++;
            }
            catch { }
        }

        if (doc.RootElement.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in doc.RootElement.EnumerateArray())
                TrySaveElement(item);
        }
        else if (doc.RootElement.ValueKind == JsonValueKind.Object)
        {
            if (doc.RootElement.TryGetProperty("rules", out var rulesArr) && rulesArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in rulesArr.EnumerateArray())
                    TrySaveElement(item);
            }
            else
            {
                TrySaveElement(doc.RootElement);
            }
        }

        return imported;
    }
    public static async Task<bool> ShowReplaceRulesDialogAsync(
        XamlRoot xamlRoot, LibraryService library, string? bookId, string? bookTitle, Action? onRulesChanged = null)
    {
        bool anyChanged = false;
        void NotifyRulesChanged()
        {
            anyChanged = true;
            try { onRulesChanged?.Invoke(); } catch { }
        }

        bool hasBook = !string.IsNullOrWhiteSpace(bookId);
        bool scopeBook = hasBook;
        bool showsCommon = false;
        ReplaceRule? activeDraft = null;
        string? selectedRuleId = null;
        List<ReplaceRule> removedRules = [];
        Guid removedToken = Guid.Empty;
        CancellationTokenSource? previewCts = null;
        Action? triggerSaveShortcut = null;
        string? importNotice = null;

        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(library.Prefs.Tint, dark);

        BookDetail? detail = null;
        if (hasBook)
        {
            try { detail = library.GetBookDetail(bookId!); } catch { }
        }

        CommonRule[] presets;
        try { presets = library.Core.CommonReplaceRules(); } catch { presets = []; }

        string FriendlyTitle(ReplaceRule rule)
        {
            var match = presets.FirstOrDefault(c => c.Rule.Find == rule.Find && c.Rule.Regex == rule.Regex);
            if (match is not null) return L10n.T(match.Title);
            string f = (rule.Find ?? "").Trim();
            if (string.IsNullOrEmpty(f)) return L10n.T("未命名规则");
            return f.Length > 22 ? f[..20] + "…" : f;
        }

        ContentDialog? dlgRef = null;
        var shell = RulesStudioChrome.CreateStudioShell(dark, out var leftHost, out var rightHost);

        ReplaceRule[] LoadMine()
        {
            if (!hasBook) return [];
            try { return library.Core.ReplaceRules(bookId); } catch { return []; }
        }

        ReplaceRule[] LoadShared()
        {
            try { return library.Core.ReplaceRules(null); } catch { return []; }
        }

        ReplaceRule[] ActiveRules(out ReplaceRule[] mine, out ReplaceRule[] shared)
        {
            mine = LoadMine();
            shared = LoadShared();
            return (hasBook && scopeBook) ? mine : shared;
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

        void MoveRule(ReplaceRule[] current, int fromIdx, int toIdx)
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
            try { library.Core.MoveReplaceRule(moved.Id, newOrder); } catch { }
        }

        void DeleteRule(ReplaceRule rule)
        {
            try
            {
                library.Core.DeleteReplaceRule(rule.Id);
                NotifyRulesChanged();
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

            var header = RulesStudioChrome.MakeLeftHeader("替换规则", canCreate: !isCreating, () =>
            {
                activeDraft = new ReplaceRule("", (hasBook && scopeBook) ? bookId : null, "", "", false, false, true, 0);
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
                string pendingSub = string.IsNullOrWhiteSpace(activeDraft.Find)
                    ? L10n.T("在右侧填写查找与替换内容")
                    : $"{activeDraft.Find} → {(string.IsNullOrEmpty(activeDraft.Replace) ? L10n.T("删掉") : activeDraft.Replace)}";
                listStack.Children.Add(RulesStudioChrome.MakePendingDraftRow("新建替换规则（未保存）", pendingSub, dark, library.Prefs.Tint));
            }

            if (rules.Length == 0 && !isCreating)
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("从右侧常用替换规则点「＋ 加上」，或点右上角「新建」自定义。"),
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

                    var info = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                    info.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = FriendlyTitle(rule),
                        FontFamily = new FontFamily(rule.Regex && FriendlyTitle(rule) == rule.Find ? YYFontFamily.Mono.WindowsFamily() : YYFontFamily.Sans.WindowsFamily()),
                        FontSize = 12.5,
                        FontWeight = sel ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(rule.Enabled ? p.T1 : p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));

                    var subLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                    subLine.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = string.IsNullOrEmpty(rule.Replace) ? $"→ {L10n.T("删掉")}" : $"→ {rule.Replace}",
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(rule.Enabled ? p.T2 : p.T3),
                        MaxWidth = 96,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    }));
                    if (rule.Regex)
                    {
                        subLine.Children.Add(new Border
                        {
                            CornerRadius = new CornerRadius(4),
                            Background = ThemeHelper.Brush(p.Inset),
                            Padding = new Thickness(4, 1, 4, 1),
                            Child = new TextBlock { Text = L10n.T("正则"), FontSize = 9.5, Foreground = ThemeHelper.Brush(p.T2) },
                        });
                    }
                    if (rule.SpeechOnly)
                    {
                        subLine.Children.Add(new Border
                        {
                            CornerRadius = new CornerRadius(4),
                            Background = ThemeHelper.Brush(p.Inset),
                            Padding = new Thickness(4, 1, 4, 1),
                            Child = new TextBlock { Text = L10n.T("只改朗读"), FontSize = 9.5, Foreground = ThemeHelper.Brush(p.T2) },
                        });
                    }
                    info.Children.Add(subLine);

                    listStack.Children.Add(RulesStudioChrome.MakeRuleListItem(
                        selected: sel,
                        enabled: rule.Enabled,
                        leading: null,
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
                                library.Core.SetReplaceRuleEnabled(rule.Id, on);
                                if (activeDraft?.Id == rule.Id) activeDraft = activeDraft with { Enabled = on };
                                NotifyRulesChanged();
                                RenderLeft();
                            }
                            catch { }
                        },
                        onMoveUp: rules.Length > 1 && idx > 0 ? () => { MoveRule(rules, idx, idx - 1); NotifyRulesChanged(); RenderStudio(); } : null,
                        onMoveDown: rules.Length > 1 && idx < rules.Length - 1 ? () => { MoveRule(rules, idx, idx + 1); NotifyRulesChanged(); RenderStudio(); } : null,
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
                                NotifyRulesChanged();
                                RenderStudio();
                            }
                        }));
                }
            }

            if (removedRules.Count > 0)
            {
                string msg = removedRules.Count == 1
                    ? $"{L10n.T("已删除")} “{FriendlyTitle(removedRules[0])}”"
                    : $"{L10n.T("已删除")} {removedRules.Count}";
                listStack.Children.Add(RulesStudioChrome.MakeUndoBanner(msg, () =>
                {
                    foreach (var r in removedRules)
                    {
                        try { library.Core.RestoreReplaceRule(r.Id); } catch { }
                    }
                    string restoredId = removedRules[0].Id;
                    removedRules.Clear();
                    selectedRuleId = restoredId;
                    NotifyRulesChanged();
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

            if (!string.IsNullOrEmpty(importNotice))
            {
                bodyStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = importNotice,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(4, 2, 4, 0),
                }));
            }

            if (rules.Length > 0)
            {
                bodyStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("拖动或右键可调顺序，只改朗读的规则不动屏幕上的字。"),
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

            var leftFoot = new Grid { ColumnSpacing = 6 };
            leftFoot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            leftFoot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var commonBtn = YYChrome.MakeDialogButton(
                L10n.T("＋ 常用规则"),
                () =>
                {
                    showsCommon = true;
                    RenderStudio();
                },
                dark,
                library.Prefs.Tint,
                kind: showsCommon ? "warm" : "secondary",
                height: 32,
                horizontalPadding: 10,
                stretch: true);
            leftFoot.Children.Add(commonBtn);

            var importBtn = YYChrome.MakeDialogButton(
                L10n.T("导入…"),
                async () =>
                {
                    try
                    {
                        string? filePath = await NativePickerHelper.PickSingleFileAsync(GetActiveWindow(), [".json", ".txt"]);
                        if (string.IsNullOrEmpty(filePath)) return;
                        string raw = await File.ReadAllTextAsync(filePath);
                        int count = ImportReplaceRulesFromJson(library, raw, (hasBook && scopeBook) ? bookId : null);
                        if (count > 0)
                        {
                            importNotice = L10n.T($"已导入 {count} 条替换规则");
                            NotifyRulesChanged();
                            SyncSelection();
                            RenderStudio();
                        }
                        else
                        {
                            importNotice = L10n.T("未在所选文件中识别到可用的替换规则（支持阅读 Legado 净化规则 JSON）。");
                            RenderLeft();
                        }
                    }
                    catch (Exception ex)
                    {
                        importNotice = $"{L10n.T("导入失败：")}{ex.Message}";
                        RenderLeft();
                    }
                },
                dark,
                library.Prefs.Tint,
                kind: "secondary",
                height: 32,
                horizontalPadding: 10);
            ToolTipService.SetToolTip(importBtn, L10n.T("导入替换规则 JSON（支持阅读 Legado 净化规则）"));
            Grid.SetColumn(importBtn, 1);
            leftFoot.Children.Add(importBtn);

            leftHost.Children.Clear();
            leftHost.Children.Add(RulesStudioChrome.MakeColumnScaffold(header, leftScroll, leftFoot, dark, bottomLeftCorner: true));
            L10n.ApplyTree(leftHost);
        }

        void RenderRightCommon()
        {
            previewCts?.Cancel();
            triggerSaveShortcut = null;
            var rules = ActiveRules(out _, out _);

            var header = RulesStudioChrome.MakeRightHeader(
                (hasBook && scopeBook) ? "加到这本书" : "加到全部书",
                L10n.T("常用替换规则"),
                () => dlgRef?.Hide(),
                dark);

            var group = new StackPanel { Spacing = 0 };
            for (int i = 0; i < presets.Length; i++)
            {
                if (i > 0)
                    group.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.65, Margin = new Thickness(14, 0, 14, 0) });

                var c = presets[i];
                var existingMatch = rules.FirstOrDefault(r => r.Find == c.Rule.Find && r.Regex == c.Rule.Regex);
                bool added = existingMatch is not null;
                group.Children.Add(RulesStudioChrome.MakePresetRow(
                    leading: null,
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
                            var saved = library.Core.SaveReplaceRule(c.Rule with { Id = "", Book = (hasBook && scopeBook) ? bookId : null, Enabled = true });
                            selectedRuleId = saved.Id;
                            NotifyRulesChanged();
                            RenderStudio();
                        }
                        catch { }
                    },
                    dark: dark,
                    tint: library.Prefs.Tint));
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
                Text = L10n.T("点「使用」可在右侧修改内容后再保存"),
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

        void RenderRightEditor(ReplaceRule initial, bool flashSavedOnMount = false)
        {
            previewCts?.Cancel();
            bool isNew = string.IsNullOrEmpty(initial.Id);
            var draft = initial;
            RulePreview? lastPreview = null;

            var currentRules = ActiveRules(out _, out _);
            int curIdx = isNew ? -1 : Array.FindIndex(currentRules, r => r.Id == initial.Id);
            FrameworkElement? priorityControls = (!isNew && curIdx >= 0 && currentRules.Length > 1)
                ? RulesStudioChrome.MakePriorityControls(
                    curIdx > 0 ? () => { MoveRule(currentRules, curIdx, curIdx - 1); NotifyRulesChanged(); RenderStudio(); } : null,
                    curIdx < currentRules.Length - 1 ? () => { MoveRule(currentRules, curIdx, curIdx + 1); NotifyRulesChanged(); RenderStudio(); } : null,
                    dark)
                : null;

            string headerTitle = isNew ? L10n.T("新建替换规则") : FriendlyTitle(draft);
            var header = RulesStudioChrome.MakeRightHeader(
                headerTitle,
                hasBook ? bookTitle : null,
                () => dlgRef?.Hide(),
                dark,
                skipTitleL10n: !isNew,
                trailingActions: priorityControls);

            var findBox = new TextBox
            {
                Header = L10n.T("查找"),
                Text = draft.Find,
                PlaceholderText = L10n.T("查找内容"),
                FontFamily = new FontFamily(draft.Regex ? YYFontFamily.Mono.WindowsFamily() : YYFontFamily.Sans.WindowsFamily()),
            };
            var replaceBox = new TextBox
            {
                Header = L10n.T("替换为"),
                Text = draft.Replace,
                PlaceholderText = L10n.T("留空表示删除匹配内容"),
                FontFamily = new FontFamily(draft.Regex ? YYFontFamily.Mono.WindowsFamily() : YYFontFamily.Sans.WindowsFamily()),
            };

            var optStack = new StackPanel { Spacing = 10 };
            var regexRow = new Grid();
            regexRow.Children.Add(new TextBlock { Text = L10n.T("正则表达式"), FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center, Foreground = ThemeHelper.Brush(p.T1) });
            var regexSw = new ToggleSwitch { IsOn = draft.Regex, MinWidth = 0, OnContent = "", OffContent = "", HorizontalAlignment = HorizontalAlignment.Right };
            regexRow.Children.Add(regexSw);
            optStack.Children.Add(regexRow);

            var whereRow = new Grid { ColumnSpacing = 8 };
            whereRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            whereRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            whereRow.Children.Add(new TextBlock { Text = L10n.T("生效范围"), FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center, Foreground = ThemeHelper.Brush(p.T1) });
            var whereHost = new Border();
            Grid.SetColumn(whereHost, 1);
            whereRow.Children.Add(whereHost);
            optStack.Children.Add(whereRow);

            var scopeHost = new Border();
            if (hasBook)
            {
                var scopeRow = new Grid { ColumnSpacing = 8 };
                scopeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                scopeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                scopeRow.Children.Add(new TextBlock { Text = L10n.T("适用书籍"), FontSize = 12.5, VerticalAlignment = VerticalAlignment.Center, Foreground = ThemeHelper.Brush(p.T1) });
                Grid.SetColumn(scopeHost, 1);
                scopeRow.Children.Add(scopeHost);
                optStack.Children.Add(scopeRow);
            }

            var optionsCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 14, 10),
                Child = optStack,
            };

            var previewHost = new StackPanel { Spacing = 6 };
            var previewCard = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 14, 12),
                Child = previewHost,
            };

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
                bool valid = !string.IsNullOrEmpty(draft.Find) && string.IsNullOrEmpty(lastPreview?.Error);
                saveBtn.IsEnabled = valid;
            }

            void MarkDraftDirty()
            {
                activeDraft = draft;
                errTb.Visibility = Visibility.Collapsed;
                resetSaveVisual();
                UpdateSaveEnabled();
            }

            void PerformSave()
            {
                if (string.IsNullOrEmpty(draft.Find)) return;
                try
                {
                    var saved = library.Core.SaveReplaceRule(draft);
                    if (hasBook) scopeBook = saved.Book is not null;
                    activeDraft = saved;
                    selectedRuleId = saved.Id;
                    NotifyRulesChanged();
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
                catch (Exception ex) { errTb.Text = ex.Message; errTb.Visibility = Visibility.Visible; }
            }

            var (sBtn, flashSaved, resetSaved) = RulesStudioChrome.MakeSaveButtonWithFeedback("保存", PerformSave, dark, library.Prefs.Tint);
            saveBtn = sBtn;
            flashSaveVisual = flashSaved;
            resetSaveVisual = resetSaved;
            triggerSaveShortcut = PerformSave;

            var previewWrap = new Border
            {
                Padding = new Thickness(18, 12, 18, 10),
                Child = previewCard,
            };

            var formStack = new StackPanel { Spacing = 12, Padding = new Thickness(18, 10, 18, 14) };
            formStack.Children.Add(findBox);
            formStack.Children.Add(replaceBox);
            formStack.Children.Add(optionsCard);
            formStack.Children.Add(errTb);

            var bodyScroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = formStack,
            };

            var bodyPane = new Grid();
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            bodyPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(previewWrap, 0);
            bodyPane.Children.Add(previewWrap);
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

            void RefreshOptionControls()
            {
                whereHost.Child = YYChrome.MakeSegmentedBar(
                    [("both", "显示和朗读"), ("speech", "只改朗读")],
                    draft.SpeechOnly ? "speech" : "both",
                    val =>
                    {
                        draft = draft with { SpeechOnly = val == "speech" };
                        MarkDraftDirty();
                        SchedulePreview(immediate: true);
                    },
                    dark,
                    fontSize: 11.5,
                    height: 28);

                if (hasBook)
                {
                    scopeHost.Child = YYChrome.MakeSegmentedBar(
                        [("book", "这本书"), ("all", "全部书")],
                        draft.Book is not null ? "book" : "all",
                        val =>
                        {
                            draft = draft with { Book = val == "book" ? bookId : null };
                            MarkDraftDirty();
                        },
                        dark,
                        fontSize: 11.5,
                        height: 28);
                }

                findBox.FontFamily = new FontFamily(draft.Regex ? YYFontFamily.Mono.WindowsFamily() : YYFontFamily.Sans.WindowsFamily());
                replaceBox.FontFamily = new FontFamily(draft.Regex ? YYFontFamily.Mono.WindowsFamily() : YYFontFamily.Sans.WindowsFamily());
            }

            void RenderPreview(RulePreview? pv)
            {
                lastPreview = pv;
                previewHost.Children.Clear();
                UpdateSaveEnabled();

                var top = new Grid { ColumnSpacing = 8 };
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                if (!string.IsNullOrEmpty(pv?.Error))
                {
                    top.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = pv.Error,
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.Danger),
                        TextWrapping = TextWrapping.Wrap,
                    }));
                }
                else if (hasBook && pv is not null && !string.IsNullOrEmpty(draft.Find))
                {
                    string cntText = pv.Count == 0
                        ? L10n.T("这本书里没有找到")
                        : L10n.T($"这本书里有 {pv.Count}{(pv.More ? "+" : "")} 处");
                    top.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = cntText,
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                    }));
                    if (pv.First is RuleSample fst)
                    {
                        string? chap = fst.Section < (detail?.Sections.Length ?? 0) ? detail!.Sections[fst.Section].Title : null;
                        string loc = string.IsNullOrWhiteSpace(chap) ? L10n.T("第 1 处") : $"{L10n.T("第 1 处")} · {chap}";
                        var locTb = L10n.Skip(new TextBlock
                        {
                            Text = loc,
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            MaxWidth = 220,
                            MaxLines = 1,
                            TextTrimming = TextTrimming.CharacterEllipsis,
                            VerticalAlignment = VerticalAlignment.Center,
                        });
                        Grid.SetColumn(locTb, 1);
                        top.Children.Add(locTb);
                    }
                }
                else
                {
                    top.Children.Add(new TextBlock
                    {
                        Text = L10n.T(hasBook ? "实时预览" : "全局替换规则"),
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                    });
                }
                previewHost.Children.Add(top);

                if (hasBook && pv?.First is RuleSample sample && string.IsNullOrEmpty(pv.Error))
                {
                    Grid MakeSampleRow(string label, bool isBefore)
                    {
                        var g = new Grid { ColumnSpacing = 8 };
                        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        g.Children.Add(new TextBlock { Text = L10n.T(label), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), Margin = new Thickness(0, 2, 0, 0) });

                        var tb = L10n.Skip(new TextBlock
                        {
                            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                            FontSize = 12.5,
                            Foreground = ThemeHelper.Brush(p.T1),
                            TextWrapping = TextWrapping.Wrap,
                            LineHeight = 20,
                        });
                        if (!string.IsNullOrEmpty(sample.Lead)) tb.Inlines.Add(new Run { Text = sample.Lead });
                        if (isBefore)
                        {
                            tb.Inlines.Add(new Run
                            {
                                Text = sample.Matched,
                                Foreground = ThemeHelper.Brush(p.Danger),
                                TextDecorations = TextDecorations.Strikethrough,
                                FontWeight = FontWeights.SemiBold,
                            });
                        }
                        else
                        {
                            tb.Inlines.Add(new Run
                            {
                                Text = string.IsNullOrEmpty(sample.Replaced) ? L10n.T("（已删）") : sample.Replaced,
                                Foreground = ThemeHelper.Brush(tint.Accent),
                                FontWeight = FontWeights.SemiBold,
                            });
                        }
                        if (!string.IsNullOrEmpty(sample.Tail)) tb.Inlines.Add(new Run { Text = sample.Tail });

                        Grid.SetColumn(tb, 1);
                        g.Children.Add(tb);
                        return g;
                    }

                    previewHost.Children.Add(MakeSampleRow("替换前", isBefore: true));
                    previewHost.Children.Add(MakeSampleRow("替换后", isBefore: false));
                    if (draft.SpeechOnly)
                    {
                        previewHost.Children.Add(new TextBlock
                        {
                            Text = L10n.T("屏幕上还是改前的样子，只有朗读按改后的读"),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                        });
                    }
                }
                else if (string.IsNullOrEmpty(pv?.Error))
                {
                    string hint = !hasBook
                        ? (string.IsNullOrEmpty(draft.Find)
                            ? L10n.T("作用于全部书；在任意书的阅读页打开可实时预览本书命中。")
                            : $"{draft.Find}  →  {(string.IsNullOrEmpty(draft.Replace) ? L10n.T("（删掉）") : draft.Replace)}")
                        : (string.IsNullOrEmpty(draft.Find) ? L10n.T("写好要查找的字，这里马上显示改前改后") : L10n.T("没有可以预览的地方"));
                    previewHost.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = hint,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                    }));
                }
            }

            void SchedulePreview(bool immediate = false)
            {
                previewCts?.Cancel();
                if (!hasBook)
                {
                    RenderPreview(null);
                    return;
                }
                var cts = new CancellationTokenSource();
                previewCts = cts;
                var snap = draft;
                _ = Task.Run(async () =>
                {
                    if (!immediate)
                    {
                        try { await Task.Delay(220, cts.Token); } catch { return; }
                    }
                    if (cts.IsCancellationRequested) return;
                    RulePreview? res = null;
                    if (!string.IsNullOrEmpty(snap.Find))
                    {
                        try { res = library.Core.PreviewReplaceRule(bookId!, snap); } catch { }
                    }
                    shell.DispatcherQueue?.TryEnqueue(() =>
                    {
                        if (!cts.IsCancellationRequested) RenderPreview(res);
                    });
                });
            }

            findBox.TextChanged += (_, _) => { draft = draft with { Find = findBox.Text }; MarkDraftDirty(); SchedulePreview(); };
            replaceBox.TextChanged += (_, _) => { draft = draft with { Replace = replaceBox.Text }; MarkDraftDirty(); SchedulePreview(); };
            regexSw.Toggled += (_, _) => { draft = draft with { Regex = regexSw.IsOn }; MarkDraftDirty(); RefreshOptionControls(); SchedulePreview(immediate: true); };

            RefreshOptionControls();
            RenderPreview(null);
            if (!string.IsNullOrEmpty(draft.Find)) SchedulePreview(immediate: true);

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

    // ---------- 2. 编码和目录 (1:1 TxtLayout.swift) ----------

    public static async Task<bool> ShowTxtLayoutDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string bookId,
        string bookTitle,
        Action<uint>? onJumpToSection = null,
        Action? beforeRebuild = null)
    {
        TxtChoice applied;
        try { applied = library.Core.TxtChoice(bookId); }
        catch { applied = new TxtChoice(null, null); }

        string? selectedEnc = applied.Encoding;
        string ruleText = applied.Rule ?? "";
        TxtLayout? currentLayout = null;
        string? readFailure = null;
        bool showAllChapters = false;
        bool working = false;
        uint? pendingJumpSection = null;
        CancellationTokenSource? debounceCts = null;

        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(library.Prefs.Tint, dark);

        ContentDialog? dlgRef = null;
        bool confirmedSave = false;
        var host = new Grid();
        var headerSubtitleTb = new TextBlock
        {
            Text = $"{bookTitle}.txt",
            FontSize = 13,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(4, 1, 0, 0),
        };

        bool IsChoiceChanged()
        {
            string? r = string.IsNullOrWhiteSpace(ruleText) ? null : ruleText.Trim();
            return !string.Equals(selectedEnc, applied.Encoding, StringComparison.OrdinalIgnoreCase)
                || !string.Equals(r, applied.Rule, StringComparison.Ordinal);
        }

        static string FormatWan(uint n)
        {
            double w = n / 10_000.0;
            int tenths = (int)Math.Round(w * 10.0);
            return (w >= 2.0 || tenths % 10 == 0) ? $"{(int)Math.Round(w)} 万" : $"{tenths / 10}.{tenths % 10} 万";
        }

        static string FormatRoughly(uint n)
        {
            if (n >= 10_000) return FormatWan(n);
            if (n >= 1_000) return $"{(int)Math.Round(n / 1_000.0)} 千";
            return $"{(int)Math.Round(n / 100.0) * 100} ";
        }

        static string FormatBytesShort(ulong b)
        {
            if (b >= 1024 * 1024) return $"{b / (1024.0 * 1024.0):0.0} MB";
            if (b >= 1024) return $"{b / 1024.0:0} KB";
            return $"{b} B";
        }

        void RefreshLayout(bool debounce)
        {
            debounceCts?.Cancel();
            var cts = new CancellationTokenSource();
            debounceCts = cts;
            string? enc = selectedEnc;
            string? r = string.IsNullOrWhiteSpace(ruleText) ? null : ruleText.Trim();

            _ = Task.Run(async () =>
            {
                if (debounce)
                {
                    try { await Task.Delay(250, cts.Token); } catch { return; }
                }
                if (cts.IsCancellationRequested) return;
                TxtLayout? found = null;
                string? err = null;
                try { found = library.Core.TxtLayout(bookId, new TxtChoice(enc, r)); }
                catch (Exception ex) { err = ex.Message; }

                host.DispatcherQueue?.TryEnqueue(() =>
                {
                    if (cts.IsCancellationRequested) return;
                    currentLayout = found;
                    readFailure = err;
                    if (!showAllChapters) RenderMainContent();
                });
            });
        }

        var ruleBox = new TextBox
        {
            Text = ruleText,
            FontFamily = new FontFamily(YYFontFamily.Mono.WindowsFamily()),
            FontSize = 12,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0, 4, 0, 4),
        };
        YYChrome.StripTextBoxChrome(ruleBox);
        var encSegGrid = new Grid { ColumnSpacing = 3 };
        for (int c = 0; c < 4; c++) encSegGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var encHost = new Border
        {
            CornerRadius = new CornerRadius(19),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.75),
            Padding = new Thickness(3),
            Child = encSegGrid,
        };
        Button? saveSheetBtn = null;
        var encTrailTb = new TextBlock { FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right };
        var chapTrailTb = new TextBlock { FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right };
        var previewCardHost = new StackPanel { Spacing = 4 };
        var unreadableTb = new TextBlock { FontSize = 11, Foreground = ThemeHelper.Brush(p.Danger), Visibility = Visibility.Collapsed };
        var chaptersHost = new StackPanel { Spacing = 0 };
        var resetRuleBtn = new Button
        {
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(4, 2, 4, 2),
            FontSize = 11,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(tint.Accent),
            Content = "恢复自动识别",
            Visibility = Visibility.Collapsed,
        };
        var warningHost = new ContentControl();
        StackPanel? mainView = null;

        ruleBox.TextChanged += (_, _) =>
        {
            ruleText = ruleBox.Text;
            resetRuleBtn.Visibility = !string.IsNullOrWhiteSpace(ruleText) ? Visibility.Visible : Visibility.Collapsed;
            RefreshLayout(debounce: true);
        };
        resetRuleBtn.Click += (_, _) =>
        {
            ruleBox.Text = "";
            ruleText = "";
            resetRuleBtn.Visibility = Visibility.Collapsed;
            RefreshLayout(debounce: false);
        };

        Grid MakeChapterRow(TxtChapter c, bool isLong)
        {
            var g = new Grid { Height = 32, Padding = new Thickness(12, 0, 12, 0), ColumnSpacing = 8 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.Children.Add(new TextBlock
            {
                Text = c.Title,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            var charsTb = new TextBlock
            {
                Text = $"{c.Chars:N0} 字",
                FontFamily = new FontFamily(YYFontFamily.Mono.WindowsFamily()),
                FontSize = 11,
                FontWeight = isLong ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(isLong ? p.Warn : p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(charsTb, 1);
            g.Children.Add(charsTb);
            return g;
        }

        void RenderAllChaptersView()
        {
            if (currentLayout is null) return;
            host.Children.Clear();
            var sp = new StackPanel { Spacing = 10, Padding = new Thickness(22, 18, 22, 18) };
            sp.Children.Add(YYChrome.MakeDialogHeader($"全部 {currentLayout.Chapters.Length} 章", bookTitle, () =>
            {
                showAllChapters = false;
                BuildMainFrame();
                RenderMainContent();
            }, dark, titleSize: 18));

            var allStack = new StackPanel { Spacing = 0 };
            int? longIdx = currentLayout.Long is uint l ? (int)l : null;
            for (int i = 0; i < currentLayout.Chapters.Length; i++)
            {
                if (i > 0) allStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                allStack.Children.Add(MakeChapterRow(currentLayout.Chapters[i], longIdx == i));
            }
            sp.Children.Add(new ScrollViewer
            {
                MaxHeight = 380,
                Content = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.75),
                    Child = allStack,
                },
            });
            host.Children.Add(sp);
        }

        void RenderMainContent()
        {
            string sub = currentLayout is not null ? $" · {FormatBytesShort(currentLayout.Size)}" : "";
            headerSubtitleTb.Text = $"{bookTitle}.txt{sub}";
            if (saveSheetBtn is not null)
                saveSheetBtn.IsEnabled = string.IsNullOrEmpty(currentLayout?.Error);

            encTrailTb.Text = currentLayout is not null ? $"自动识别为 {currentLayout.Detected}" : "";
            chapTrailTb.Text = currentLayout is not null && string.IsNullOrEmpty(currentLayout.Error)
                ? $"识别出 {currentLayout.Chapters.Length} 章"
                : "";
            if (currentLayout is not null)
                ruleBox.PlaceholderText = currentLayout.DefaultRule;

            // 1:1 reader-txt/1.png: 4-segment white capsule with warm active pill ("自动 · GBK", "UTF-8", "GB18030", "Big5")
            encSegGrid.Children.Clear();
            string autoLabel = currentLayout is not null ? $"自动 · {currentLayout.Detected}" : "自动";
            var encItems = new (string? Id, string Label)[] { (null, autoLabel), ("UTF-8", "UTF-8"), ("GB18030", "GB18030"), ("Big5", "Big5") };
            for (int ei = 0; ei < encItems.Length; ei++)
            {
                var (id, lbl) = encItems[ei];
                bool on = string.Equals(id, selectedEnc, StringComparison.OrdinalIgnoreCase);
                var b = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Content = lbl,
                    Height = 31,
                    MinHeight = 31,
                    CornerRadius = new CornerRadius(15.5),
                    Background = on ? ThemeHelper.Brush(tint.AccentSoft) : new SolidColorBrush(Colors.Transparent),
                    Foreground = ThemeHelper.Brush(on ? tint.Accent : p.T2),
                    FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal,
                    BorderThickness = new Thickness(0),
                    FontSize = 12,
                    UseSystemFocusVisuals = false,
                };
                string? targetEnc = id;
                b.Click += (_, _) => { selectedEnc = targetEnc; RefreshLayout(debounce: false); };
                Grid.SetColumn(b, ei);
                encSegGrid.Children.Add(b);
            }

            // Preview card
            previewCardHost.Children.Clear();
            if (currentLayout is not null && currentLayout.Preview.Length > 0)
            {
                if (!string.IsNullOrWhiteSpace(currentLayout.PreviewTitle))
                {
                    previewCardHost.Children.Add(new TextBlock
                    {
                        Text = currentLayout.PreviewTitle,
                        FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                        FontSize = 13,
                        FontWeight = FontWeights.Bold,
                        Foreground = ThemeHelper.Brush(p.T1),
                    });
                }
                previewCardHost.Children.Add(new TextBlock
                {
                    Text = "　　" + currentLayout.Preview[0],
                    FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    MaxLines = 2,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    LineHeight = 21,
                });
            }
            else
            {
                previewCardHost.Children.Add(new TextBlock
                {
                    Text = readFailure ?? (currentLayout?.Error is null ? "正在读…" : "当前编码无法正常解析文字"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                });
            }

            if (currentLayout is not null && currentLayout.Unreadable > 0)
            {
                unreadableTb.Text = $"⚠ 检测到 {currentLayout.Unreadable} 处乱码，请切换其他编码尝试";
                unreadableTb.Visibility = Visibility.Visible;
            }
            else
            {
                unreadableTb.Visibility = Visibility.Collapsed;
            }

            // Chapters list (first 3 + 全部 N 章 / long jump)
            chaptersHost.Children.Clear();
            if (!string.IsNullOrEmpty(currentLayout?.Error))
            {
                chaptersHost.Children.Add(new TextBlock
                {
                    Text = currentLayout.Error,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.Danger),
                    Margin = new Thickness(12, 8, 12, 8),
                    TextWrapping = TextWrapping.Wrap,
                });
            }
            else if (currentLayout is not null)
            {
                int? longIdx = currentLayout.Long is uint l ? (int)l : null;
                int shown = Math.Min(3, currentLayout.Chapters.Length);
                for (int i = 0; i < shown; i++)
                {
                    if (i > 0) chaptersHost.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                    chaptersHost.Children.Add(MakeChapterRow(currentLayout.Chapters[i], longIdx == i));
                }

                if (currentLayout.Chapters.Length > 3)
                {
                    chaptersHost.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                    if (longIdx is int li && li >= 3 && li < currentLayout.Chapters.Length)
                    {
                        var dotsBtn = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            Height = 24,
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                            Content = new TextBlock { Text = $"⋯ 全部 {currentLayout.Chapters.Length} 章 ›", FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Center },
                        };
                        dotsBtn.Click += (_, _) => { showAllChapters = true; RenderAllChaptersView(); };
                        chaptersHost.Children.Add(dotsBtn);
                        chaptersHost.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                        chaptersHost.Children.Add(MakeChapterRow(currentLayout.Chapters[li], isLong: true));
                    }
                    else
                    {
                        var allBtn = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Stretch,
                            Padding = new Thickness(12, 8, 12, 8),
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                        };
                        var ag = new Grid();
                        ag.Children.Add(new TextBlock { Text = $"全部 {currentLayout.Chapters.Length} 章", FontSize = 12, Foreground = ThemeHelper.Brush(p.T1) });
                        ag.Children.Add(new TextBlock { Text = "›", FontSize = 13, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right });
                        allBtn.Content = ag;
                        allBtn.Click += (_, _) => { showAllChapters = true; RenderAllChaptersView(); };
                        chaptersHost.Children.Add(allBtn);
                    }
                }
            }

            // Long-chapter anomaly warning card (1:1 TxtLayout.swift:266-310)
            warningHost.Content = null;
            if (currentLayout is not null && currentLayout.Long is uint lu && lu < currentLayout.Chapters.Length)
            {
                int li = (int)lu;
                var c = currentLayout.Chapters[li];
                int n = li + (currentLayout.Chapters.FirstOrDefault()?.Title == "开头" ? 0 : 1);
                bool hasNext = li + 1 < currentLayout.Chapters.Length;
                var sortedSizes = currentLayout.Chapters.Select(x => x.Chars).OrderBy(x => x).ToArray();
                uint usual = sortedSizes[sortedSizes.Length / 2];

                var wStack = new StackPanel { Spacing = 4 };
                wStack.Children.Add(new TextBlock
                {
                    Text = hasNext
                        ? $"⚠ 第 {n} 与 {n + 1} 章之间约有 {FormatWan(c.Chars)}字，可能遗漏了分章"
                        : $"⚠ 第 {n} 章之后约有 {FormatWan(c.Chars)}字，可能遗漏了分章",
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                });
                wStack.Children.Add(new TextBlock
                {
                    Text = $"其他章节平均约 {FormatRoughly(usual)}字，此处可能因标题格式不同未能自动识别分章。",
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });

                if (onJumpToSection is not null && !IsChoiceChanged())
                {
                    uint targetSec = c.Section;
                    var goBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Content = $"查看第 {n} 章",
                        Height = 26,
                        MinHeight = 26,
                        FontSize = 11.5,
                        Margin = new Thickness(0, 4, 0, 0),
                    };
                    goBtn.Click += (_, _) =>
                    {
                        pendingJumpSection = targetSec;
                        dlgRef?.Hide();
                    };
                    wStack.Children.Add(goBtn);
                }
                else if (onJumpToSection is not null)
                {
                    wStack.Children.Add(new TextBlock { Text = "保存后可跳转查看该章节", FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3) });
                }

                warningHost.Content = new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(Color.FromArgb(28, p.Warn.R, p.Warn.G, p.Warn.B)),
                    Padding = new Thickness(12, 10, 12, 10),
                    Child = wStack,
                };
            }
            else if (!string.IsNullOrEmpty(currentLayout?.Doubt) && currentLayout.Unreadable == 0)
            {
                warningHost.Content = new TextBlock
                {
                    Text = $"⚠ {currentLayout.Doubt}",
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.Warn),
                    TextWrapping = TextWrapping.Wrap,
                };
            }
        }

        void BuildMainFrame()
        {
            if (mainView is not null)
            {
                resetRuleBtn.Visibility = !string.IsNullOrWhiteSpace(ruleText) ? Visibility.Visible : Visibility.Collapsed;
                host.Children.Clear();
                host.Children.Add(mainView);
                return;
            }

            host.Children.Clear();
            var topHead = new Grid();
            var topLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            topLeft.Children.Add(new TextBlock { Text = L10n.T("编码和目录"), FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            topLeft.Children.Add(headerSubtitleTb);
            topHead.Children.Add(topLeft);
            var closeCircle = YYChrome.MakeDialogCloseButton(() => { if (!working) dlgRef?.Hide(); }, dark);
            closeCircle.HorizontalAlignment = HorizontalAlignment.Right;
            topHead.Children.Add(closeCircle);

            var sp = new StackPanel { Spacing = 8 };
            var encHead = new Grid { Margin = new Thickness(2, 2, 2, 0) };
            encHead.Children.Add(new TextBlock { Text = "编码", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
            encHead.Children.Add(encTrailTb);
            sp.Children.Add(encHead);
            sp.Children.Add(encHost);
            sp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.75),
                Padding = new Thickness(14, 11, 14, 11),
                Child = previewCardHost,
            });
            sp.Children.Add(unreadableTb);

            var chapHead = new Grid { Margin = new Thickness(2, 6, 2, 0) };
            chapHead.Children.Add(new TextBlock { Text = "目录", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
            chapHead.Children.Add(chapTrailTb);
            sp.Children.Add(chapHead);

            var chapCard = new StackPanel { Spacing = 0 };
            var ruleRow = new Grid { Padding = new Thickness(14, 6, 12, 6), ColumnSpacing = 10, MinHeight = 38 };
            ruleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });
            ruleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            ruleRow.Children.Add(new TextBlock { Text = "规则", FontSize = 12, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(ruleBox, 1);
            ruleRow.Children.Add(ruleBox);
            chapCard.Children.Add(ruleRow);
            chapCard.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
            chapCard.Children.Add(chaptersHost);

            sp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.75),
                Child = chapCard,
            });

            resetRuleBtn.Visibility = !string.IsNullOrWhiteSpace(ruleText) ? Visibility.Visible : Visibility.Collapsed;
            var repaginateBtn = new Button
            {
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(4, 2, 4, 2),
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(tint.Accent),
                HorizontalAlignment = HorizontalAlignment.Right,
                UseSystemFocusVisuals = false,
                Content = L10n.T("重新分章"),
            };
            var ruleResetRow = new Grid();
            ruleResetRow.Children.Add(resetRuleBtn);
            ruleResetRow.Children.Add(repaginateBtn);
            sp.Children.Add(ruleResetRow);
            sp.Children.Add(warningHost);

            var workingRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Visibility = Visibility.Collapsed,
                Margin = new Thickness(2, 4, 2, 0),
                Children =
                {
                    new ProgressRing { IsActive = true, Width = 16, Height = 16 },
                    new TextBlock
                    {
                        Text = L10n.T("正在按新的方式整理这本书…"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    },
                },
            };
            var applyErrorTb = new TextBlock
            {
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.Danger),
                TextWrapping = TextWrapping.Wrap,
                Visibility = Visibility.Collapsed,
                Margin = new Thickness(2, 2, 2, 0),
            };
            sp.Children.Add(workingRow);
            sp.Children.Add(applyErrorTb);

            var saveSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            saveSp.Children.Add(new TextBlock { Text = L10n.T("保存"), FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(tint.Accent) });
            saveSp.Children.Add(new TextBlock { Text = "↵", FontSize = 11.5, Foreground = ThemeHelper.Brush(tint.Accent), Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center });

            Button? cancelSheetBtn = null;
            void SetSheetWorking(bool busy)
            {
                working = busy;
                workingRow.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
                closeCircle.IsEnabled = !busy;
                if (cancelSheetBtn is not null) cancelSheetBtn.IsEnabled = !busy;
                if (saveSheetBtn is not null) saveSheetBtn.IsEnabled = !busy && string.IsNullOrEmpty(currentLayout?.Error);
                ruleBox.IsEnabled = !busy;
                encHost.IsHitTestVisible = !busy;
                resetRuleBtn.IsEnabled = !busy;
                repaginateBtn.IsEnabled = !busy;
            }

            repaginateBtn.Click += async (_, _) =>
            {
                if (working) return;
                selectedEnc = null;
                ruleText = "";
                ruleBox.Text = "";
                resetRuleBtn.Visibility = Visibility.Collapsed;
                applyErrorTb.Visibility = Visibility.Collapsed;
                SetSheetWorking(true);
                try
                {
                    beforeRebuild?.Invoke();
                    var autoChoice = new TxtChoice(null, null);
                    await Task.Run(() => library.Core.SetTxtChoice(bookId, autoChoice));
                    applied = autoChoice;
                    confirmedSave = true;
                    SetSheetWorking(false);
                    dlgRef?.Hide();
                }
                catch (CoreException.Invalid inv)
                {
                    SetSheetWorking(false);
                    applyErrorTb.Text = inv.detail;
                    applyErrorTb.Visibility = Visibility.Visible;
                }
                catch (Exception ex)
                {
                    SetSheetWorking(false);
                    applyErrorTb.Text = ex.Message;
                    applyErrorTb.Visibility = Visibility.Visible;
                }
            };

            cancelSheetBtn = YYChrome.MakeDialogButton("取消", () => { if (!working) dlgRef?.Hide(); }, dark, library.Prefs.Tint, "secondary", height: 36, horizontalPadding: 18);
            saveSheetBtn = YYChrome.MakeDialogButton(saveSp, async () =>
            {
                if (working) return;
                if (!IsChoiceChanged())
                {
                    dlgRef?.Hide();
                    return;
                }

                applyErrorTb.Visibility = Visibility.Collapsed;
                SetSheetWorking(true);
                try
                {
                    beforeRebuild?.Invoke();
                    var finalChoice = new TxtChoice(selectedEnc, string.IsNullOrWhiteSpace(ruleText) ? null : ruleText.Trim());
                    await Task.Run(() => library.Core.SetTxtChoice(bookId, finalChoice));
                    confirmedSave = true;
                    SetSheetWorking(false);
                    dlgRef?.Hide();
                }
                catch (CoreException.Invalid inv)
                {
                    SetSheetWorking(false);
                    applyErrorTb.Text = inv.detail;
                    applyErrorTb.Visibility = Visibility.Visible;
                }
                catch (Exception ex)
                {
                    SetSheetWorking(false);
                    applyErrorTb.Text = ex.Message;
                    applyErrorTb.Visibility = Visibility.Visible;
                }
            }, dark, library.Prefs.Tint, "warm", height: 36, horizontalPadding: 18);

            var footActs = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 10,
                HorizontalAlignment = HorizontalAlignment.Right,
                Children =
                {
                    cancelSheetBtn,
                    saveSheetBtn,
                },
            };
            var footRow = new Grid { Margin = new Thickness(2, 4, 0, 0) };
            footRow.Children.Add(new TextBlock { Text = "自动识别还认得序章、楔子、Chapter 1", FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            footRow.Children.Add(footActs);

            var outer = new StackPanel
            {
                Spacing = 12,
                Padding = new Thickness(22, 18, 22, 18),
                Children =
                {
                    topHead,
                    new ScrollViewer { MaxHeight = 430, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = sp },
                    footRow,
                },
            };
            mainView = outer;
            host.Children.Add(mainView);
        }

        BuildMainFrame();
        RenderMainContent();
        RefreshLayout(debounce: false);

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 504, host, maxHeight: 780, tint: library.Prefs.Tint);
        dlgRef.Closing += (_, args) =>
        {
            if (working) args.Cancel = true;
        };
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        debounceCts?.Cancel();

        if (pendingJumpSection is uint jumpSec)
        {
            onJumpToSection?.Invoke(jumpSec);
            return false;
        }

        return confirmedSave;
    }
}
