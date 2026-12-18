using System.Numerics;
using System.Text;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.UI.Library;

public sealed partial class LibraryView
{
    private string _notesQuery = "";
    private string _notesStyleFilter = "all"; // all | plain | thought | yellow | blue | pink | wave | underline | dotted
    private string? _selectedNotesBookId;
    private uint _notesTimelineLimit = 100;
    private uint _notesBookLimit = 100;
    private readonly HashSet<string> _expandedNoteIds = new(StringComparer.Ordinal);
    private bool _notesSelecting;
    private readonly HashSet<string> _selectedNoteKeys = new(StringComparer.Ordinal);
    private string? _notesSelectAnchorKey;
    private List<IndexedMark> _notesVisibleEntries = [];
    private Action? _lastNotesUndoAction;
    private string? _notesDockNoticeText;
    private Action? _notesDockNoticeUndo;
    private DispatcherTimer? _notesDockNoticeTimer;
    private Button? _notesSelectToggleBtn;
    private Button? _notesExportBtn;
    private StackPanel? _notesResultsHost;
    private Grid? _notesFilterBarHost;
    private TextBox? _notesSearchBox;
    private bool _notesDark;
    private string _wordsQuery = "";
    private string _wordsFilter = "learning"; // all | learning | known

    private static string NoteKey(string bookId, string markId) => $"{bookId}/{markId}";

    private static bool HasThought(Mark mark) => !string.IsNullOrWhiteSpace(mark.Note);

    private static bool IsCtrlOrShiftPressed(out bool shift)
    {
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        return ctrl || shift;
    }

    private List<IndexedMark> GetSelectedNoteEntries() =>
        _notesVisibleEntries.Where(e => _selectedNoteKeys.Contains(NoteKey(e.BookId, e.Mark.Id))).ToList();

    private void ClearNotesDockNotice()
    {
        _notesDockNoticeTimer?.Stop();
        _notesDockNoticeTimer = null;
        _notesDockNoticeText = null;
        _notesDockNoticeUndo = null;
    }

    private void ShowNotesDockNotice(string text, Action? undo = null)
    {
        _notesDockNoticeTimer?.Stop();
        _notesDockNoticeText = text;
        if (undo is not null)
        {
            bool fired = false;
            Action? wrapped = null;
            wrapped = () =>
            {
                if (fired) return;
                fired = true;
                if (ReferenceEquals(_lastNotesUndoAction, wrapped))
                    _lastNotesUndoAction = null;
                ClearNotesDockNotice();
                undo();
            };
            _notesDockNoticeUndo = wrapped;
            _lastNotesUndoAction = wrapped;
        }
        else
        {
            _notesDockNoticeUndo = null;
        }

        UpdateNotesSelectionChrome();
        double seconds = undo is not null ? 6.5 : 2.6;
        _notesDockNoticeTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(seconds) };
        _notesDockNoticeTimer.Tick += (_, _) =>
        {
            ClearNotesDockNotice();
            UpdateNotesSelectionChrome();
        };
        _notesDockNoticeTimer.Start();
    }

    private void ClearNotesSelection(bool rerender, bool clearNotice = false)
    {
        bool hadState = _notesSelecting || _selectedNoteKeys.Count > 0 || _notesSelectAnchorKey is not null;
        _notesSelecting = false;
        _selectedNoteKeys.Clear();
        _notesSelectAnchorKey = null;
        if (clearNotice || _activeSection != "notes")
            ClearNotesDockNotice();
        if (rerender && hadState)
            RerenderNotesIfMounted();
        else
            UpdateNotesSelectionChrome();
    }

    private void RerenderNotesIfMounted()
    {
        if (_activeSection != "notes" || _notesResultsHost is null || _notesFilterBarHost is null)
            return;
        double savedOffset = MainScroller.VerticalOffset;
        RenderNotesResults(_notesResultsHost, _notesFilterBarHost, _notesDark, _notesSearchBox);
        if (savedOffset > 0.5)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                if (_activeSection == "notes")
                    MainScroller.ChangeView(null, savedOffset, null, disableAnimation: true);
            });
        }
    }

    private void ToggleNoteSelection(string key, bool extendRange)
    {
        ClearNotesDockNotice();
        bool wasSelecting = _notesSelecting;
        _notesSelecting = true;
        if (extendRange && !string.IsNullOrEmpty(_notesSelectAnchorKey))
        {
            int a = _notesVisibleEntries.FindIndex(e => string.Equals(NoteKey(e.BookId, e.Mark.Id), _notesSelectAnchorKey, StringComparison.Ordinal));
            int b = _notesVisibleEntries.FindIndex(e => string.Equals(NoteKey(e.BookId, e.Mark.Id), key, StringComparison.Ordinal));
            if (a >= 0 && b >= 0)
            {
                int lo = Math.Min(a, b);
                int hi = Math.Max(a, b);
                for (int i = lo; i <= hi; i++)
                    _selectedNoteKeys.Add(NoteKey(_notesVisibleEntries[i].BookId, _notesVisibleEntries[i].Mark.Id));
                if (wasSelecting && _noteSelectionVisualUpdaters.Count > 0)
                    UpdateNotesMarqueeVisualsAndChrome();
                else
                    RerenderNotesIfMounted();
                return;
            }
        }
        if (!_selectedNoteKeys.Add(key))
            _selectedNoteKeys.Remove(key);
        _notesSelectAnchorKey = key;
        if (wasSelecting && _noteSelectionVisualUpdaters.Count > 0)
            UpdateNotesMarqueeVisualsAndChrome();
        else
            RerenderNotesIfMounted();
    }

    private void ToggleNoteGroupSelection(IEnumerable<string> keys)
    {
        var list = keys.ToList();
        if (list.Count == 0) return;
        ClearNotesDockNotice();
        bool wasSelecting = _notesSelecting;
        _notesSelecting = true;
        bool allSelected = list.All(k => _selectedNoteKeys.Contains(k));
        if (allSelected)
        {
            foreach (var k in list) _selectedNoteKeys.Remove(k);
        }
        else
        {
            foreach (var k in list) _selectedNoteKeys.Add(k);
        }
        if (wasSelecting && _noteSelectionVisualUpdaters.Count > 0)
            UpdateNotesMarqueeVisualsAndChrome();
        else
            RerenderNotesIfMounted();
    }

    private void ToggleSelectAllVisibleNotes()
    {
        ToggleNoteGroupSelection(_notesVisibleEntries.Select(e => NoteKey(e.BookId, e.Mark.Id)));
    }

    private bool HandleNotesKeyDown(VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        bool inTextBox = RootGrid.XamlRoot is { } xr && FocusManager.GetFocusedElement(xr) is TextBox;
        if (ctrl && !alt && !shift && key == VirtualKey.Z && !inTextBox)
        {
            if (_lastNotesUndoAction is { } undo)
            {
                _lastNotesUndoAction = null;
                undo();
                return true;
            }
        }
        if (ctrl && !alt && key == VirtualKey.A && _notesSelecting && !inTextBox && _notesVisibleEntries.Count > 0)
        {
            ToggleSelectAllVisibleNotes();
            return true;
        }
        if (!ctrl && !alt && key == VirtualKey.Escape && _notesSelecting)
        {
            ClearNotesSelection(rerender: true);
            return true;
        }
        if (!ctrl && !alt && !shift && (key == VirtualKey.Delete || key == VirtualKey.Back) && _notesSelecting && !inTextBox && _selectedNoteKeys.Count > 0)
        {
            _ = ConfirmAndDeleteSelectedNotesAsync();
            return true;
        }
        return false;
    }

    private void UpdateNotesSelectionChrome()
    {
        var p = ThemeHelper.Palette(_notesDark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, _notesDark);
        if (_notesSelectToggleBtn is not null)
        {
            bool visible = _notesSelecting || _notesVisibleEntries.Count > 0;
            _notesSelectToggleBtn.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
            _notesSelectToggleBtn.Style = (Style)Application.Current.Resources[_notesSelecting ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"];
            _notesSelectToggleBtn.Background = ThemeHelper.Brush(_notesSelecting ? p.Ok : p.Card);
            _notesSelectToggleBtn.BorderBrush = ThemeHelper.Brush(_notesSelecting ? p.Ok : p.Line);
            _notesSelectToggleBtn.BorderThickness = new Thickness(_notesSelecting ? 0 : 1);
            _notesSelectToggleBtn.Content = new TextBlock
            {
                Text = L10n.T(_notesSelecting ? "完成" : "选择"),
                FontSize = 12,
                FontWeight = _notesSelecting ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(_notesSelecting ? Colors.White : p.T1),
            };
        }
        if (_notesExportBtn is not null)
        {
            _notesExportBtn.Visibility = Visibility.Visible;
        }

        if (NotesSelectionDockHost is null) return;
        NotesSelectionDockHost.Children.Clear();
        if (_activeSection != "notes")
        {
            NotesSelectionDockHost.Visibility = Visibility.Collapsed;
            return;
        }

        // Unified bottom spatial anchor: morphs cleanly between Selecting Dock <-> Undo/Info Capsule!
        if (!_notesSelecting)
        {
            if (!string.IsNullOrEmpty(_notesDockNoticeText))
            {
                var undoCapsule = global::Yuyue.Reader.FluentNoteUI.BuildMorphingUndoBar(
                    _notesDockNoticeText,
                    L10n.Tr("撤销 (Ctrl+Z)", "Undo (Ctrl+Z)"),
                    _notesDockNoticeUndo,
                    _notesDark,
                    tc,
                    compact: false,
                    durationSeconds: 6.5);
                NotesSelectionDockHost.Children.Add(undoCapsule);
                NotesSelectionDockHost.Visibility = Visibility.Visible;
            }
            else
            {
                NotesSelectionDockHost.Visibility = Visibility.Collapsed;
            }
            return;
        }

        var picked = GetSelectedNoteEntries();
        int totalVisible = _notesVisibleEntries.Count;
        bool allSelected = totalVisible > 0 && picked.Count == totalVisible;

        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
        };

        row.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr($"已选 {picked.Count} 条", $"{picked.Count} selected"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(4, 0, 2, 0),
        }));

        row.Children.Add(new Border
        {
            Width = 1,
            Height = 16,
            Background = ThemeHelper.Brush(p.Line),
            VerticalAlignment = VerticalAlignment.Center,
        });

        var selectAllBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = allSelected
                ? L10n.T("取消全选")
                : L10n.Tr($"全选 ({totalVisible})", $"Select All ({totalVisible})"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T1),
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(8, 0, 8, 0),
            CornerRadius = new CornerRadius(6),
            IsEnabled = totalVisible > 0,
        };
        selectAllBtn.Click += (_, _) => ToggleSelectAllVisibleNotes();
        row.Children.Add(selectAllBtn);

        var styleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("改样式"),
            FontSize = 12,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            IsEnabled = picked.Count > 0,
        };
        styleBtn.Flyout = global::Yuyue.Reader.FluentNoteUI.BuildBatchStylePickerFlyout(_notesDark, _library.Prefs.Tint, ApplyBatchStyleToSelectedNotes);
        row.Children.Add(styleBtn);

        var exportSelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("导出"),
            FontSize = 12,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            IsEnabled = picked.Count > 0,
        };
        var exportSelMenu = new MenuFlyout();
        var exportMdItem = new MenuFlyoutItem { Text = L10n.T("Markdown…") };
        exportMdItem.Click += async (_, _) => await SaveSelectedNotesMarkdownAsync(picked);
        var copySelItem = new MenuFlyoutItem { Text = L10n.T("复制为文本") };
        copySelItem.Click += (_, _) =>
        {
            if (picked.Count == 0) return;
            var booksById = _keptBooks.ToDictionary(b => b.Id, StringComparer.OrdinalIgnoreCase);
            string text = string.Join("\n\n", picked.Select(e =>
            {
                booksById.TryGetValue(e.BookId, out var b);
                return global::Yuyue.Reader.FluentNoteUI.FormatQuoteAndNote(
                    e.Mark.Text,
                    e.Mark.Note,
                    b?.Title ?? e.BookTitle,
                    e.Mark.Section,
                    e.ChapterTitle);
            }));
            var dp = new DataPackage();
            dp.SetText(text);
            Clipboard.SetContent(dp);
            ClearNotesSelection(rerender: true);
            ShowNotesDockNotice(L10n.Tr($"已复制选中的 {picked.Count} 条标注", $"Copied {picked.Count} selected notes"));
        };
        exportSelMenu.Items.Add(exportMdItem);
        exportSelMenu.Items.Add(copySelItem);
        UiTypography.ApplyFlyout(exportSelMenu);
        exportSelBtn.Flyout = exportSelMenu;
        row.Children.Add(exportSelBtn);

        var deleteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(12, 0, 12, 0),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            Background = ThemeHelper.Brush(picked.Count > 0 ? p.Danger : p.Inset),
            Foreground = ThemeHelper.Brush(picked.Count > 0 ? Colors.White : p.T3),
            IsEnabled = picked.Count > 0,
            Content = L10n.Skip(new TextBlock
            {
                Text = picked.Count == 0
                    ? L10n.T("删除")
                    : L10n.Tr($"删除 ({picked.Count})", $"Delete ({picked.Count})"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(picked.Count > 0 ? Colors.White : p.T3),
            }),
        };
        deleteBtn.Click += async (_, _) => await ConfirmAndDeleteSelectedNotesAsync();
        row.Children.Add(deleteBtn);

        var closeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = YYIcons.Make("close", 11, ThemeHelper.Brush(p.T2)),
            MinWidth = 28,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(6, 0, 6, 0),
            CornerRadius = new CornerRadius(6),
        };
        ToolTipService.SetToolTip(closeBtn, L10n.T("退出多选 (Esc)"));
        closeBtn.Click += (_, _) => ClearNotesSelection(rerender: true);
        row.Children.Add(closeBtn);

        var dock = new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 7, 10, 7),
            Child = row,
            Shadow = new ThemeShadow(),
            Translation = new Vector3(0, 0, 24),
        };
        NotesSelectionDockHost.Children.Add(dock);
        NotesSelectionDockHost.Visibility = Visibility.Visible;
        UiTypography.ApplyTree(NotesSelectionDockHost);
    }

    private void ApplyBatchStyleToSelectedNotes(MarkStyle style)
    {
        var picked = GetSelectedNoteEntries();
        if (picked.Count == 0) return;
        var previous = picked.Select(e => (e.BookId, e.Mark.Id, e.Mark.Style)).ToList();
        var refs = picked.Select(e => new MarkRef(e.BookId, e.Mark.Id)).ToArray();
        string styleName = global::Yuyue.Reader.FluentNoteUI.MarkStyleLabel(style);
        try
        {
            _library.SetMarksStyle(refs, style);
            ClearNotesSelection(rerender: false);
            RerenderNotesIfMounted();
            ShowNotesDockNotice(
                L10n.Tr($"已将 {picked.Count} 条改为「{styleName}」", $"Changed {picked.Count} notes to {styleName}"),
                undo: () =>
                {
                    try
                    {
                        foreach (var grp in previous.GroupBy(x => x.Style))
                            _library.SetMarksStyle(grp.Select(x => new MarkRef(x.BookId, x.Id)), grp.Key);
                        RerenderNotesIfMounted();
                        ShowNotesDockNotice(L10n.T("已撤销样式更改"));
                    }
                    catch { }
                });
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "修改样式失败，请重试"));
        }
    }

    private async Task ConfirmAndDeleteSelectedNotesAsync()
    {
        var picked = GetSelectedNoteEntries();
        if (picked.Count == 0) return;
        int thoughts = picked.Count(e => HasThought(e.Mark));
        bool confirmed = await global::Yuyue.Reader.FluentNoteUI.ShowBatchDeleteConfirmAsync(
            RootGrid.XamlRoot,
            _notesDark,
            _library.Prefs.Tint,
            picked.Count,
            thoughts);
        if (!confirmed) return;

        var refs = picked.Select(e => new MarkRef(e.BookId, e.Mark.Id)).ToArray();
        try
        {
            _library.DeleteMarks(refs);
            ClearNotesSelection(rerender: false);
            RefreshBooks();
            ShowNotesDockNotice(
                L10n.Tr($"已删除 {refs.Length} 条标注", $"Deleted {refs.Length} notes"),
                undo: () =>
                {
                    try
                    {
                        _library.RestoreMarks(refs);
                        RefreshBooks();
                        ShowNotesDockNotice(L10n.Tr($"已恢复 {refs.Length} 条标注", $"Restored {refs.Length} notes"));
                    }
                    catch { }
                });
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "删除笔记失败，请重试"));
        }
    }

    private async Task SaveSelectedNotesMarkdownAsync(List<IndexedMark> picked)
    {
        if (picked.Count == 0) return;
        try
        {
            string? path = await NativePickerHelper.PickSaveFileAsync(_ownerWindow, "已选笔记", [("Markdown", [".md"])]);
            if (string.IsNullOrEmpty(path)) return;
            await File.WriteAllTextAsync(path, BuildMarkdownForEntries(picked), Encoding.UTF8);
            ClearNotesSelection(rerender: true);
            ShowNotesDockNotice(L10n.Tr($"已导出选中的 {picked.Count} 条标注为 Markdown", $"Exported {picked.Count} selected notes as Markdown"));
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "保存笔记失败，请重试"));
        }
    }

    private string CurrentNotesViewMode() =>
        string.Equals(_library.Prefs.NotesViewMode, "timeline", StringComparison.OrdinalIgnoreCase)
            ? "timeline"
            : "book";

    // ---------- 笔记与划线子页（全局标注索引：按书大纲 + 按时间线） ----------
    private void RenderNotesSubView(bool dark)
    {
        _notesDark = dark;
        var resultsHost = new StackPanel { Spacing = 16 };
        var filterBarHost = new Grid { Margin = new Thickness(0, 0, 0, 12) };
        _notesResultsHost = resultsHost;
        _notesFilterBarHost = filterBarHost;

        // Header left: View mode switcher ("按书" | "按时间"), persisted in DevicePrefs
        var modeSwitch = YYChrome.MakeSegmentedBar(
            [("book", "按书"), ("timeline", "按时间")],
            CurrentNotesViewMode(),
            mode =>
            {
                _library.Prefs.NotesViewMode = mode;
                _library.SavePrefs();
                _notesTimelineLimit = 100;
                _notesBookLimit = 100;
                ClearNotesSelection(rerender: false);
                RenderNotesResults(resultsHost, filterBarHost, dark, _notesSearchBox);
            },
            dark,
            fontSize: 12,
            height: 32);
        HeaderLeftExtras.Children.Add(modeSwitch);

        // Header right: Search across book title / chapter title / quote / thought + Select toggle + Export Menu
        var searchBox = YYChrome.MakeSearchBox("搜索书名、章节、划线或想法…", _notesQuery, width: 236);
        _notesSearchBox = searchBox;
        DispatcherTimer? notesSearchTimer = null;
        searchBox.TextChanged += (_, _) =>
        {
            _notesQuery = searchBox.Text ?? "";
            _notesTimelineLimit = 100;
            _notesBookLimit = 100;
            ClearNotesSelection(rerender: false);
            if (notesSearchTimer is null)
            {
                notesSearchTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(150) };
                notesSearchTimer.Tick += (_, _) =>
                {
                    notesSearchTimer.Stop();
                    if (ReferenceEquals(_notesSearchBox, searchBox))
                        RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                };
            }
            notesSearchTimer.Stop();
            notesSearchTimer.Start();
        };

        var selectBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T(_notesSelecting ? "完成" : "选择"),
        };
        selectBtn.Click += (_, _) =>
        {
            if (_notesSelecting)
            {
                ClearNotesSelection(rerender: true);
            }
            else
            {
                ClearNotesDockNotice();
                _notesSelecting = true;
                RerenderNotesIfMounted();
            }
        };
        _notesSelectToggleBtn = selectBtn;

        var exportBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("导出"),
        };
        _notesExportBtn = exportBtn;
        var expMenu = new MenuFlyout();
        void AddExp(string label, Func<Task> action)
        {
            var mi = new MenuFlyoutItem { Text = L10n.T(label) };
            mi.Click += async (_, _) =>
            {
                try
                {
                    await action();
                }
                catch (Exception ex)
                {
                    ShowToast(UserErrorFormatter.Format(ex, "导出失败，请重试"));
                }
            };
            expMenu.Items.Add(mi);
        }
        AddExp("复制 Markdown", () => CopyFilteredNotesMarkdownAsync(bookId: null));
        AddExp("Markdown…", () => SaveFilteredNotesMarkdownAsync(bookId: null, defaultName: "全部笔记"));
        expMenu.Items.Add(new MenuFlyoutSeparator());
        AddExp("导出到 Obsidian", async () => await RunNoteExportAsync("Obsidian", () => _library.NoteExports.ExportToObsidianAsync()));
        AddExp("导出到 Notion", async () => await RunNoteExportAsync("Notion", () => _library.NoteExports.ExportToNotionAsync()));
        AddExp("发送到 flomo", async () => await RunNoteExportAsync("flomo", () => _library.NoteExports.ExportToFlomoAsync()));
        AddExp("发送到新枝", async () => await RunNoteExportAsync("新枝", () => _library.NoteExports.ExportToXinzhiAsync()));
        exportBtn.Flyout = expMenu;

        HeaderRightExtras.Children.Add(searchBox);
        HeaderRightExtras.Children.Add(selectBtn);
        HeaderRightExtras.Children.Add(exportBtn);

        MainContentStack.Children.Add(filterBarHost);
        MainContentStack.Children.Add(resultsHost);
        RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
    }

    private void RenderNotesFilterStrip(
        Grid filterBarHost,
        StackPanel resultsHost,
        bool dark,
        TextBox? searchBox)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        filterBarHost.Children.Clear();
        filterBarHost.ColumnDefinitions.Clear();
        filterBarHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        filterBarHost.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var pills = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        (string Key, string Label, MarkStyle? Style)[] filters =
        [
            ("all", "全部", null),
            ("plain", "仅划线", null),
            ("thought", "有想法", null),
            ("yellow", "黄", MarkStyle.Yellow),
            ("blue", "蓝", MarkStyle.Blue),
            ("pink", "粉", MarkStyle.Pink),
            ("wave", "波浪", MarkStyle.Wave),
            ("underline", "下划线", MarkStyle.Underline),
            ("dotted", "点线", MarkStyle.Dotted),
        ];

        foreach (var (key, label, style) in filters)
        {
            string capKey = key;
            bool active = _notesStyleFilter == key;
            var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            if (style is { } st)
            {
                if (global::Yuyue.Reader.FluentNoteUI.IsLineMarkStyle(st))
                {
                    content.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildMarkStyleIndicator(st, tc));
                }
                else
                {
                    content.Children.Add(new Border
                    {
                        Width = 8,
                        Height = 8,
                        CornerRadius = new CornerRadius(4),
                        Background = ThemeHelper.Brush(global::Yuyue.Reader.FluentNoteUI.MarkStyleColor(st, tc)),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                }
            }
            content.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 11.5,
                FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });

            var activeBorder = dark
                ? Color.FromArgb(46, 255, 255, 255)
                : Color.FromArgb(28, 0, 0, 0);
            var pillBtn = new Button
            {
                Content = content,
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(11, 0, 11, 0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(active ? p.Card : p.Inset),
                BorderBrush = active ? ThemeHelper.Brush(activeBorder) : new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(active ? 1 : 0),
                UseSystemFocusVisuals = false,
            };
            pillBtn.Click += (_, _) =>
            {
                if (_notesStyleFilter == capKey) return;
                _notesStyleFilter = capKey;
                _notesTimelineLimit = 100;
                _notesBookLimit = 100;
                ClearNotesSelection(rerender: false);
                RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
            };
            pills.Children.Add(pillBtn);
        }

        var scroller = new ScrollViewer
        {
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = pills,
        };
        Grid.SetColumn(scroller, 0);
        filterBarHost.Children.Add(scroller);

        if (_notesStyleFilter != "all" || !string.IsNullOrWhiteSpace(_notesQuery))
        {
            var clearBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("清除筛选"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(tc.Accent),
                Height = 28,
                MinHeight = 28,
                Margin = new Thickness(8, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
            };
            clearBtn.Click += (_, _) =>
            {
                _notesStyleFilter = "all";
                _notesQuery = "";
                _notesTimelineLimit = 100;
                _notesBookLimit = 100;
                ClearNotesSelection(rerender: false);
                if (searchBox is not null) searchBox.Text = "";
                RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
            };
            Grid.SetColumn(clearBtn, 1);
            filterBarHost.Children.Add(clearBtn);
        }

        UiTypography.ApplyTree(filterBarHost);
    }

    private void RenderNotesResults(
        StackPanel resultsHost,
        Grid filterBarHost,
        bool dark,
        TextBox? searchBox = null)
    {
        RenderNotesFilterStrip(filterBarHost, resultsHost, dark, searchBox);

        CancelMarqueeSelection(restoreInitialSelection: false);
        _noteElementsByKey.Clear();
        _noteSelectionVisualUpdaters.Clear();
        _nonMarqueeOriginElements.Clear();
        _nonMarqueeOriginElements.Add(filterBarHost);

        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        resultsHost.Children.Clear();

        var (styleFilter, noteFilter) = global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter(_notesStyleFilter);
        string? query = string.IsNullOrWhiteSpace(_notesQuery) ? null : _notesQuery.Trim();
        var booksById = _keptBooks.ToDictionary(b => b.Id, StringComparer.OrdinalIgnoreCase);
        _notesVisibleEntries = [];
        resultsHost.Margin = new Thickness(0, 0, 0, _notesSelecting ? 72 : 0);

        void CopyNoteText(string text, string toast)
        {
            var dp = new DataPackage();
            dp.SetText(text);
            Clipboard.SetContent(dp);
            ShowToast(toast);
        }

        async Task EditIndexedNoteAsync(IndexedMark entry, BookSummary? book)
        {
            try
            {
                if (RootGrid.XamlRoot is not { } xr) return;
                string title = book?.Title ?? entry.BookTitle;
                string loc = global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(entry.ChapterTitle, book?.Format, entry.Mark.Section, entry.Mark.Start.Sentence);
                var res = await global::Yuyue.Reader.FluentNoteUI.ShowThoughtEditorDialogAsync(
                    xamlRoot: xr,
                    dark: dark,
                    tint: _library.Prefs.Tint,
                    quote: entry.Mark.Text,
                    initialNote: entry.Mark.Note,
                    initialStyle: entry.Mark.Style,
                    subtitle: $"《{title}》 · {loc}",
                    allowStyleSwitch: true,
                    onStyleChangedLive: st =>
                    {
                        try
                        {
                            _library.SetMarkStyle(entry.BookId, entry.Mark.Id, st);
                            RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                        }
                        catch { }
                    },
                    onCopyText: CopyNoteText);
                if (res.Saved)
                {
                    _library.SetMarkNote(entry.BookId, entry.Mark.Id, res.Note);
                    RefreshBooks();
                    ShowToast("已保存想法");
                }
            }
            catch (Exception ex)
            {
                ShowToast(UserErrorFormatter.Format(ex, "保存想法失败，请重试"));
            }
        }

        Border BuildIndexedNoteCard(IndexedMark entry, bool showBookTitle, bool showChapterInline)
        {
            booksById.TryGetValue(entry.BookId, out var capBook);
            var capMark = entry.Mark;
            string entryKey = NoteKey(entry.BookId, capMark.Id);
            bool isSelected = _notesSelecting && _selectedNoteKeys.Contains(entryKey);
            string displayTitle = capBook?.Title ?? entry.BookTitle;
            string? displayAuthor = capBook?.Authors.FirstOrDefault() ?? entry.BookAuthors.FirstOrDefault();
            string locLabel = global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(entry.ChapterTitle, capBook?.Format, capMark.Section, capMark.Start.Sentence);

            var normalBgBrush = ThemeHelper.Brush(p.Card);
            var selectedBgBrush = ThemeHelper.Brush(tc.AccentSoft);
            var normalBorderBrush = ThemeHelper.Brush(p.Line);
            var selectedBorderBrush = ThemeHelper.Brush(tc.Accent);
            var normalThickness = new Thickness(1);
            var selectedThickness = new Thickness(1.5);

            var card = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = isSelected ? selectedBgBrush : normalBgBrush,
                BorderBrush = isSelected ? selectedBorderBrush : normalBorderBrush,
                BorderThickness = isSelected ? selectedThickness : normalThickness,
                Padding = new Thickness(16, 12, 14, 12),
            };
            _noteElementsByKey[entryKey] = card;
            _nonMarqueeOriginElements.Add(card);
            var stack = new StackPanel { Spacing = 8 };

            var header = new Grid { ColumnSpacing = 12 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var metaLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
            metaLeft.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildMarkStyleIndicator(capMark.Style, tc));

            if (showBookTitle)
            {
                var bookTitleBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Padding = new Thickness(0),
                    MinHeight = 20,
                    VerticalAlignment = VerticalAlignment.Center,
                    Content = L10n.Skip(new TextBlock
                    {
                        Text = $"《{displayTitle}》",
                        FontSize = 12,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T2),
                        MaxLines = 1,
                        MaxWidth = 220,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }),
                };
                ToolTipService.SetToolTip(bookTitleBtn, L10n.T("查看本书全部标注"));
                bookTitleBtn.Click += (_, _) =>
                {
                    if (_notesSelecting || IsCtrlOrShiftPressed(out bool shift))
                    {
                        IsCtrlOrShiftPressed(out shift);
                        ToggleNoteSelection(entryKey, extendRange: shift);
                        return;
                    }
                    _selectedNotesBookId = entry.BookId;
                    _library.Prefs.NotesViewMode = "book";
                    _library.SavePrefs();
                    _notesBookLimit = 100;
                    RenderCurrentSection();
                };
                metaLeft.Children.Add(bookTitleBtn);
            }

            if (showChapterInline)
            {
                var locTb = string.IsNullOrWhiteSpace(query)
                    ? new TextBlock
                    {
                        Text = locLabel,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        VerticalAlignment = VerticalAlignment.Center,
                        MaxLines = 1,
                        MaxWidth = showBookTitle ? 200 : 320,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }
                    : global::Yuyue.Shelf.QuickSearchDialog.BuildHighlightedBlock(locLabel, query, 11.5, FontWeights.Normal, p.T3, tc.Accent);
                locTb.MaxLines = 1;
                locTb.MaxWidth = showBookTitle ? 200 : 320;
                locTb.VerticalAlignment = VerticalAlignment.Center;
                L10n.Skip(locTb);
                metaLeft.Children.Add(locTb);
            }

            if (capMark.Heard)
            {
                var heardIcon = YYIcons.Make("headphones", 11, ThemeHelper.Brush(p.T3));
                ToolTipService.SetToolTip(heardIcon, L10n.T("听书时标注"));
                metaLeft.Children.Add(heardIcon);
            }

            string dayText = global::Yuyue.Reader.FluentNoteUI.FormatMarkShortDay(capMark.At);
            if (!string.IsNullOrEmpty(dayText))
            {
                metaLeft.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = showBookTitle || showChapterInline ? $"· {dayText}" : dayText,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
            }
            Grid.SetColumn(metaLeft, 0);

            MenuFlyout BuildCardMenu(
                FrameworkElement? styleAnchor = null,
                Func<Point?>? stylePositionProvider = null,
                FlyoutPlacementMode stylePlacement = FlyoutPlacementMode.BottomEdgeAlignedRight) =>
                global::Yuyue.Reader.FluentNoteUI.BuildNoteMenuFlyout(
                mark: capMark,
                dark: dark,
                tint: _library.Prefs.Tint,
                onEdit: () => _ = EditIndexedNoteAsync(entry, capBook),
                onCopy: CopyNoteText,
                onChangeStyle: style =>
                {
                    if (capMark.Style == style) return;
                    try
                    {
                        _library.SetMarkStyle(entry.BookId, capMark.Id, style);
                        RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "修改样式失败，请重试")); }
                },
                onShare: async () =>
                {
                    try
                    {
                        if (RootGrid.XamlRoot is { } xr)
                            await global::Yuyue.Reader.QuoteShareDialog.ShowAsync(_ownerWindow, xr, capMark.Text, capMark.Note, displayTitle, displayAuthor, capBook?.CoverPath, library: _library);
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "打开书摘卡失败，请重试")); }
                },
                onClearThought: () =>
                {
                    try
                    {
                        _library.SetMarkNote(entry.BookId, capMark.Id, null);
                        RefreshBooks();
                        ShowToast("已清空想法");
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "清空想法失败，请重试")); }
                },
                onDelete: () =>
                {
                    try
                    {
                        var delRef = new MarkRef(entry.BookId, capMark.Id);
                        _library.DeleteMark(entry.BookId, capMark.Id);
                        RefreshBooks();
                        ShowNotesDockNotice(
                            HasThought(capMark) ? L10n.T("已删除划线与想法") : L10n.T("已删除划线"),
                            undo: () =>
                            {
                                try
                                {
                                    _library.RestoreMark(delRef.Book, delRef.Id);
                                    RefreshBooks();
                                    ShowNotesDockNotice(L10n.T("已恢复该条标注"));
                                }
                                catch { }
                            });
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "删除笔记失败，请重试")); }
                },
                bookTitle: displayTitle,
                onJumpToBook: capBook is not null ? () => TryOpenBook(capBook, section: capMark.Section, sentence: (int)capMark.Start.Sentence) : null,
                chapterTitle: entry.ChapterTitle,
                onStartMultiSelect: () => ToggleNoteSelection(entryKey, extendRange: false),
                styleAnchor: styleAnchor,
                stylePositionProvider: stylePositionProvider,
                stylePlacement: stylePlacement);

            header.Children.Add(metaLeft);
            if (!_notesSelecting)
            {
                var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(actions, 1);

                if (capBook is not null)
                {
                    var openBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("跳转至原书页面"),
                        FontSize = 11.5,
                        MinHeight = 24,
                        CornerRadius = new CornerRadius(6),
                    };
                    openBtn.Click += (_, _) => TryOpenBook(capBook, section: capMark.Section, sentence: (int)capMark.Start.Sentence);
                    actions.Children.Add(openBtn);
                }

                var editNoteBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T(string.IsNullOrWhiteSpace(capMark.Note) ? "写想法" : "编辑想法"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    MinHeight = 24,
                    CornerRadius = new CornerRadius(6),
                };
                editNoteBtn.Click += async (_, _) => await EditIndexedNoteAsync(entry, capBook);

                var copyBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("复制"),
                    FontSize = 11.5,
                    MinHeight = 24,
                    CornerRadius = new CornerRadius(6),
                };
                copyBtn.Click += (_, _) =>
                {
                    if (!string.IsNullOrWhiteSpace(capMark.Note))
                        global::Yuyue.Reader.FluentNoteUI.BuildCopyFlyout(capMark.Text, capMark.Note, CopyNoteText, displayTitle, capMark.Section, entry.ChapterTitle).ShowAt(copyBtn);
                    else
                        CopyNoteText(capMark.Text, "已复制原文");
                };

                var shareBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("书摘"),
                    FontSize = 11.5,
                    MinHeight = 24,
                    CornerRadius = new CornerRadius(6),
                };
                shareBtn.Click += async (_, _) =>
                {
                    try
                    {
                        if (RootGrid.XamlRoot is { } xr)
                            await global::Yuyue.Reader.QuoteShareDialog.ShowAsync(_ownerWindow, xr, capMark.Text, capMark.Note, displayTitle, displayAuthor, capBook?.CoverPath, library: _library);
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "打开书摘卡失败，请重试")); }
                };

                var moreBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = YYIcons.Make("more", 12, ThemeHelper.Brush(p.T3)),
                    MinWidth = 24,
                    MinHeight = 24,
                    Padding = new Thickness(5, 0, 5, 0),
                    CornerRadius = new CornerRadius(6),
                };
                ToolTipService.SetToolTip(moreBtn, L10n.T("更多"));
                moreBtn.Click += (_, _) => BuildCardMenu(styleAnchor: moreBtn).ShowAt(moreBtn);

                actions.Children.Add(editNoteBtn);
                actions.Children.Add(copyBtn);
                actions.Children.Add(shareBtn);
                actions.Children.Add(moreBtn);
                header.Children.Add(actions);
            }

            stack.Children.Add(header);

            var quoteEl = global::Yuyue.Reader.FluentNoteUI.BuildSearchHighlightedQuote(capMark, query, p, tc, dark, 13.5);
            if (capBook is not null && !_notesSelecting)
            {
                var quoteBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = quoteEl,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Padding = new Thickness(0),
                    UseSystemFocusVisuals = false,
                };
                ToolTipService.SetToolTip(quoteBtn, L10n.T("点击跳转至原书页面"));
                quoteBtn.Click += (_, _) =>
                {
                    if (IsCtrlOrShiftPressed(out bool shift))
                        ToggleNoteSelection(entryKey, extendRange: shift);
                    else
                        TryOpenBook(capBook, section: capMark.Section, sentence: (int)capMark.Start.Sentence);
                };
                stack.Children.Add(quoteBtn);
            }
            else
            {
                stack.Children.Add(quoteEl);
            }

            if (!string.IsNullOrWhiteSpace(capMark.Note))
            {
                bool expanded = _expandedNoteIds.Contains(capMark.Id);
                stack.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildFluentThoughtBlock(
                    capMark.Note,
                    p,
                    tc,
                    expanded,
                    onToggleExpand: () =>
                    {
                        if (_notesSelecting)
                        {
                            IsCtrlOrShiftPressed(out bool shift);
                            ToggleNoteSelection(entryKey, extendRange: shift);
                            return;
                        }
                        if (!_expandedNoteIds.Add(capMark.Id)) _expandedNoteIds.Remove(capMark.Id);
                        RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                    },
                    onDoubleTapEdit: () =>
                    {
                        if (!_notesSelecting) _ = EditIndexedNoteAsync(entry, capBook);
                    }));
            }

            card.PointerPressed += (_, args) =>
            {
                if (!args.GetCurrentPoint(card).Properties.IsLeftButtonPressed) return;
                bool modifier = IsCtrlOrShiftPressed(out bool shift);
                if (_notesSelecting || modifier)
                {
                    args.Handled = true;
                    ToggleNoteSelection(entryKey, extendRange: shift);
                }
            };

            if (!_notesSelecting)
            {
                Point? lastContextPos = null;
                card.ContextRequested += (_, args) =>
                {
                    lastContextPos = args.TryGetPosition(card, out Point pt) ? pt : null;
                };
                card.ContextFlyout = BuildCardMenu(
                    styleAnchor: card,
                    stylePositionProvider: () => lastContextPos,
                    stylePlacement: FlyoutPlacementMode.BottomEdgeAlignedLeft);
            }

            Border? checkBoxHost = null;
            if (_notesSelecting)
            {
                // Prototype-exact 2-column card: dedicated left checkbox column + indented card content
                var cardRow = new Grid { ColumnSpacing = 12 };
                cardRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                cardRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var checkBox = global::Yuyue.Reader.FluentNoteUI.BuildSelectionIndicator(isSelected, null, p, tc);
                checkBoxHost = new Border
                {
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 2, 0, 0),
                    Child = checkBox,
                };
                Grid.SetColumn(checkBoxHost, 0);
                Grid.SetColumn(stack, 1);
                cardRow.Children.Add(checkBoxHost);
                cardRow.Children.Add(stack);
                card.Child = cardRow;
            }
            else
            {
                card.Child = stack;
            }

            void SyncNoteCardVisual()
            {
                bool sel = _notesSelecting && _selectedNoteKeys.Contains(entryKey);
                card.Background = sel ? selectedBgBrush : normalBgBrush;
                card.BorderBrush = sel ? selectedBorderBrush : normalBorderBrush;
                card.BorderThickness = sel ? selectedThickness : normalThickness;
                if (checkBoxHost is not null)
                    checkBoxHost.Child = global::Yuyue.Reader.FluentNoteUI.BuildSelectionIndicator(sel, null, p, tc);
            }
            _noteSelectionVisualUpdaters.Add(SyncNoteCardVisual);
            return card;
        }

        if (CurrentNotesViewMode() == "book")
        {
            RenderNotesByBookView(
                resultsHost,
                filterBarHost,
                dark,
                p,
                tc,
                query,
                styleFilter,
                noteFilter,
                booksById,
                BuildIndexedNoteCard,
                searchBox);
        }
        else
        {
            RenderNotesTimelineView(
                resultsHost,
                filterBarHost,
                dark,
                p,
                tc,
                query,
                styleFilter,
                noteFilter,
                booksById,
                BuildIndexedNoteCard,
                searchBox);
        }

        // Prune selected keys that are no longer visible under the current view/filter (WYSIWYG)
        var visibleKeySet = new HashSet<string>(_notesVisibleEntries.Select(e => NoteKey(e.BookId, e.Mark.Id)), StringComparer.Ordinal);
        _selectedNoteKeys.IntersectWith(visibleKeySet);
        UpdateNotesSelectionChrome();

        UiTypography.ApplyTree(resultsHost);
    }

    private void RenderNotesByBookView(
        StackPanel resultsHost,
        Grid filterBarHost,
        bool dark,
        YYPalette p,
        YYTintColors tc,
        string? query,
        MarkStyle? styleFilter,
        MarkNoteFilter noteFilter,
        Dictionary<string, BookSummary> booksById,
        Func<IndexedMark, bool, bool, Border> buildCard,
        TextBox? searchBox)
    {
        IReadOnlyList<MarkIndexBookSummary> indexBooks;
        try
        {
            indexBooks = _library.GetMarkIndexBooks(query, styleFilter, noteFilter);
        }
        catch
        {
            indexBooks = [];
        }

        long totalMarks = indexBooks.Sum(b => (long)b.TotalMarks);
        long totalThoughts = indexBooks.Sum(b => (long)b.ThoughtCount);
        StatusLeftText.Text = totalThoughts > 0
            ? L10n.T($"{totalMarks} 条标注 · {totalThoughts} 条想法 · 来自 {indexBooks.Count} 本书")
            : L10n.T($"{totalMarks} 条标注 · 来自 {indexBooks.Count} 本书");

        if (indexBooks.Count == 0)
        {
            bool anyMarkExists = _markCounts.Values.Any(c => c > 0);
            resultsHost.Children.Add(anyMarkExists
                ? BuildSubPageEmptyCard("没有匹配的笔记", "换个关键词或筛选条件试试。", dark)
                : BuildSubPageEmptyCard("暂无笔记", "读书时选中文字，按 1–4 即可划线；所有书的划线和想法都会自动汇总到这里", dark));
            return;
        }

        if (string.IsNullOrEmpty(_selectedNotesBookId)
            || !indexBooks.Any(b => string.Equals(b.BookId, _selectedNotesBookId, StringComparison.OrdinalIgnoreCase)))
        {
            _selectedNotesBookId = indexBooks[0].BookId;
            _notesBookLimit = 100;
        }

        var selectedBookIndex = indexBooks.First(b => string.Equals(b.BookId, _selectedNotesBookId, StringComparison.OrdinalIgnoreCase));
        booksById.TryGetValue(selectedBookIndex.BookId, out var selectedSummary);

        // 2-column split: left book rail (268px) + right chapter-grouped outline (*)
        var split = new Grid { ColumnSpacing = 16 };
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(268) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // Left Book Index Rail
        var railStack = new StackPanel { Spacing = 4, Padding = new Thickness(6) };
        var railHeader = new Grid { Padding = new Thickness(8, 6, 8, 6) };
        railHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        railHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        railHeader.Children.Add(new TextBlock
        {
            Text = L10n.T("书目索引"),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
        });
        var bookCountTb = L10n.Skip(new TextBlock
        {
            Text = L10n.T($"{indexBooks.Count} 本"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
        });
        Grid.SetColumn(bookCountTb, 1);
        railHeader.Children.Add(bookCountTb);
        railStack.Children.Add(railHeader);

        foreach (var item in indexBooks)
        {
            var capItem = item;
            bool isSelected = string.Equals(capItem.BookId, selectedBookIndex.BookId, StringComparison.OrdinalIgnoreCase);
            booksById.TryGetValue(capItem.BookId, out var bSummary);

            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var indicator = new Border
            {
                Width = 3,
                Height = 24,
                CornerRadius = new CornerRadius(1.5),
                Background = ThemeHelper.Brush(isSelected ? tc.Accent : Colors.Transparent),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(indicator, 0);
            rowGrid.Children.Add(indicator);

            FrameworkElement thumb = bSummary is not null
                ? BookVisuals.CreateCoverView(bSummary, 30, 42, dark, eink: _library.Prefs.GlobalEinkMode)
                : new Border
                {
                    Width = 30,
                    Height = 42,
                    CornerRadius = new CornerRadius(4),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = YYIcons.Make("book", 12, ThemeHelper.Brush(p.T3)),
                };
            Grid.SetColumn(thumb, 1);
            rowGrid.Children.Add(thumb);

            var info = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            var titleTb = string.IsNullOrWhiteSpace(query)
                ? new TextBlock
                {
                    Text = capItem.BookTitle,
                    FontSize = 12.5,
                    FontWeight = isSelected ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(isSelected ? p.T1 : p.T2),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }
                : global::Yuyue.Shelf.QuickSearchDialog.BuildHighlightedBlock(capItem.BookTitle, query, 12.5, isSelected ? FontWeights.SemiBold : FontWeights.Medium, isSelected ? p.T1 : p.T2, tc.Accent);
            titleTb.MaxLines = 1;
            L10n.Skip(titleTb);
            info.Children.Add(titleTb);

            string countLine = capItem.ThoughtCount > 0
                ? L10n.T($"{capItem.TotalMarks} 条 · {capItem.ThoughtCount} 想法")
                : L10n.T($"{capItem.TotalMarks} 条");
            string latestDay = global::Yuyue.Reader.FluentNoteUI.FormatMarkShortDay(capItem.LatestAt);
            info.Children.Add(L10n.Skip(new TextBlock
            {
                Text = string.IsNullOrEmpty(latestDay) ? countLine : $"{countLine} · {latestDay}",
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            Grid.SetColumn(info, 2);
            rowGrid.Children.Add(info);

            var rowBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = ThemeHelper.Brush(isSelected ? tc.AccentSoft : Colors.Transparent),
                BorderBrush = ThemeHelper.Brush(isSelected ? Color.FromArgb(72, tc.Accent.R, tc.Accent.G, tc.Accent.B) : Colors.Transparent),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(6, 7, 8, 7),
                UseSystemFocusVisuals = false,
                Content = rowGrid,
            };
            rowBtn.Click += (_, _) =>
            {
                if (string.Equals(_selectedNotesBookId, capItem.BookId, StringComparison.OrdinalIgnoreCase)) return;
                _selectedNotesBookId = capItem.BookId;
                _notesBookLimit = 100;
                ClearNotesSelection(rerender: false);
                RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
            };
            railStack.Children.Add(rowBtn);
        }

        var railCard = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Top,
            Child = railStack,
        };
        _nonMarqueeOriginElements.Add(railCard);
        Grid.SetColumn(railCard, 0);
        split.Children.Add(railCard);

        // Right Detail Outline: Book header + Chapter quick-jump chips + Chapter-grouped annotations
        var detailStack = new StackPanel { Spacing = 14 };
        Grid.SetColumn(detailStack, 1);

        // Book Summary Header Card
        var bookHeadGrid = new Grid { ColumnSpacing = 14 };
        bookHeadGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bookHeadGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bookHeadGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        FrameworkElement headerCover = selectedSummary is not null
            ? BookVisuals.CreateCoverView(selectedSummary, 44, 62, dark, eink: _library.Prefs.GlobalEinkMode)
            : new Border
            {
                Width = 44,
                Height = 62,
                CornerRadius = new CornerRadius(5),
                Background = ThemeHelper.Brush(p.Inset),
                Child = YYIcons.Make("book", 16, ThemeHelper.Brush(p.T3)),
            };
        Grid.SetColumn(headerCover, 0);
        bookHeadGrid.Children.Add(headerCover);

        var headInfo = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        headInfo.Children.Add(L10n.Skip(new TextBlock
        {
            Text = selectedSummary?.Title ?? selectedBookIndex.BookTitle,
            FontSize = 15.5,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        var metaParts = new List<string>();
        string authors = string.Join(" · ", selectedSummary?.Authors ?? selectedBookIndex.BookAuthors);
        if (!string.IsNullOrWhiteSpace(authors)) metaParts.Add(authors);
        if (selectedSummary is not null)
        {
            metaParts.Add(selectedSummary.Status == ReadingStatus.Finished
                ? L10n.T("已读完")
                : L10n.T($"已读 {(int)Math.Round(Math.Clamp(selectedSummary.Progress, 0.0, 1.0) * 100)}%"));
        }
        metaParts.Add(selectedBookIndex.ThoughtCount > 0
            ? L10n.T($"{selectedBookIndex.TotalMarks} 条标注 · {selectedBookIndex.ThoughtCount} 条想法")
            : L10n.T($"{selectedBookIndex.TotalMarks} 条标注"));
        headInfo.Children.Add(L10n.Skip(new TextBlock
        {
            Text = string.Join(" · ", metaParts),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        }));
        Grid.SetColumn(headInfo, 1);
        bookHeadGrid.Children.Add(headInfo);

        var headActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (selectedSummary is not null)
        {
            ReviewDeck? bookReview = null;
            try { bookReview = _library.GetReviewToday(bookId: selectedSummary.Id, count: 5); } catch { }
            if (bookReview is { Items.Length: > 0 })
            {
                var reviewEntries = bookReview.Items.Select(it => (Book: selectedSummary, Mark: it.Mark)).ToList();
                var revBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = L10n.T($"回顾 ({reviewEntries.Count})"),
                    Height = 28,
                    MinHeight = 28,
                    FontSize = 11.5,
                };
                revBtn.Click += async (_, _) =>
                {
                    try
                    {
                        await ShowNotesReviewDeckDialogAsync(reviewEntries, dark);
                        RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                    }
                    catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "打开回顾失败，请重试")); }
                };
                headActions.Children.Add(revBtn);
            }

            var openBookBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T("打开书"),
                Height = 28,
                MinHeight = 28,
                FontSize = 11.5,
            };
            openBookBtn.Click += (_, _) => TryOpenBook(selectedSummary);
            headActions.Children.Add(openBookBtn);
        }

        var expBookBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("导出本书"),
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
        };
        var expBookMenu = new MenuFlyout();
        var copyBookMd = new MenuFlyoutItem { Text = L10n.T("复制本书 Markdown") };
        copyBookMd.Click += async (_, _) => await CopyFilteredNotesMarkdownAsync(selectedBookIndex.BookId);
        var saveBookMd = new MenuFlyoutItem { Text = L10n.T("保存本书 Markdown…") };
        saveBookMd.Click += async (_, _) => await SaveFilteredNotesMarkdownAsync(selectedBookIndex.BookId, $"{selectedBookIndex.BookTitle}-笔记");
        expBookMenu.Items.Add(copyBookMd);
        expBookMenu.Items.Add(saveBookMd);
        expBookBtn.Flyout = expBookMenu;
        headActions.Children.Add(expBookBtn);

        Grid.SetColumn(headActions, 2);
        bookHeadGrid.Children.Add(headActions);

        var bookHeadCard = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 12, 16, 12),
            Child = bookHeadGrid,
        };
        _nonMarqueeOriginElements.Add(bookHeadCard);
        detailStack.Children.Add(bookHeadCard);

        // Query selected book's marks in reading order
        MarkIndexPage bookPage;
        try
        {
            bookPage = _library.QueryMarkIndex(
                query: query,
                bookId: selectedBookIndex.BookId,
                style: styleFilter,
                noteFilter: noteFilter,
                sort: MarkIndexSort.ReadingOrder,
                limit: _notesBookLimit,
                offset: 0);
        }
        catch
        {
            bookPage = new MarkIndexPage([], 0, 0, 0, false);
        }
        _notesVisibleEntries = bookPage.Items.ToList();

        // Group consecutively by chapter title (or section/page fallback)
        var chapterGroups = new List<(string ChapterLabel, List<IndexedMark> Items)>();
        foreach (var entry in bookPage.Items)
        {
            string label = global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(
                entry.ChapterTitle,
                selectedSummary?.Format,
                entry.Mark.Section,
                entry.Mark.Start.Sentence);
            if (chapterGroups.Count > 0 && string.Equals(chapterGroups[^1].ChapterLabel, label, StringComparison.Ordinal))
                chapterGroups[^1].Items.Add(entry);
            else
                chapterGroups.Add((label, [entry]));
        }

        // Chapter quick-jump chips (when >= 2 distinct chapters exist)
        var chapterHeaders = new List<FrameworkElement>(chapterGroups.Count);
        var chapterChipRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        if (chapterGroups.Count >= 2)
        {
            var jumpScroller = new ScrollViewer
            {
                HorizontalScrollMode = ScrollMode.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollMode = ScrollMode.Disabled,
                VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = chapterChipRow,
            };
            detailStack.Children.Add(jumpScroller);
        }

        for (int gi = 0; gi < chapterGroups.Count; gi++)
        {
            var (chapterLabel, items) = chapterGroups[gi];
            var groupKeys = items.Select(e => NoteKey(e.BookId, e.Mark.Id)).ToList();
            int groupSelectedCount = _notesSelecting ? groupKeys.Count(k => _selectedNoteKeys.Contains(k)) : 0;
            bool groupAllSelected = groupKeys.Count > 0 && groupSelectedCount == groupKeys.Count;
            bool groupPartial = groupSelectedCount > 0 && !groupAllSelected;

            var secHeader = new Grid { Margin = new Thickness(2, gi == 0 ? 2 : 8, 2, 2), ColumnSpacing = 8 };
            secHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            secHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var chLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            if (_notesSelecting)
            {
                chLeft.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildSelectionIndicator(groupAllSelected, groupPartial ? true : null, p, tc));
            }

            var chTitleTb = string.IsNullOrWhiteSpace(query)
                ? new TextBlock
                {
                    Text = chapterLabel,
                    FontSize = 12.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T2),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                }
                : global::Yuyue.Shelf.QuickSearchDialog.BuildHighlightedBlock(chapterLabel, query, 12.5, FontWeights.SemiBold, p.T2, tc.Accent);
            chTitleTb.MaxLines = 1;
            L10n.Skip(chTitleTb);
            chLeft.Children.Add(chTitleTb);

            if (_notesSelecting)
            {
                var grpHeaderBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Padding = new Thickness(2, 2, 6, 2),
                    MinHeight = 24,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Content = chLeft,
                };
                ToolTipService.SetToolTip(grpHeaderBtn, L10n.T(groupAllSelected ? "取消全选本组" : "全选本组"));
                grpHeaderBtn.Click += (_, _) => ToggleNoteGroupSelection(groupKeys);
                secHeader.Children.Add(grpHeaderBtn);
            }
            else
            {
                secHeader.Children.Add(chLeft);
            }

            var chCountTb = L10n.Skip(new TextBlock
            {
                Text = _notesSelecting && groupSelectedCount > 0
                    ? L10n.Tr($"已选 {groupSelectedCount} / {items.Count} 条", $"{groupSelectedCount} / {items.Count} selected")
                    : L10n.T($"{items.Count} 条"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(_notesSelecting && groupSelectedCount > 0 ? tc.Accent : p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(chCountTb, 1);
            secHeader.Children.Add(chCountTb);

            var chHeaderWrap = new StackPanel { Spacing = 6 };
            chHeaderWrap.Children.Add(secHeader);
            chHeaderWrap.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.6 });
            chapterHeaders.Add(chHeaderWrap);
            detailStack.Children.Add(chHeaderWrap);

            if (chapterGroups.Count >= 2)
            {
                var targetHeader = chHeaderWrap;
                var chip = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(10, 0, 10, 0),
                    CornerRadius = new CornerRadius(13),
                    Content = L10n.Skip(new TextBlock
                    {
                        Text = $"{chapterLabel} · {items.Count}",
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T2),
                        MaxWidth = 180,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }),
                };
                chip.Click += (_, _) => targetHeader.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = true, VerticalAlignmentRatio = 0.08 });
                chapterChipRow.Children.Add(chip);
            }

            var groupCards = new StackPanel { Spacing = 8 };
            foreach (var entry in items)
                groupCards.Children.Add(buildCard(entry, false, false));
            detailStack.Children.Add(groupCards);
        }

        if (bookPage.HasMore)
        {
            var loadMoreBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T($"加载更多（已显示 {bookPage.Items.Length} / {bookPage.TotalCount} 条）"),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 6, 0, 8),
                Height = 32,
                Padding = new Thickness(18, 0, 18, 0),
            };
            loadMoreBtn.Click += (_, _) =>
            {
                _notesBookLimit += 100;
                RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
            };
            detailStack.Children.Add(loadMoreBtn);
        }

        split.Children.Add(detailStack);
        resultsHost.Children.Add(split);
    }

    private void RenderNotesTimelineView(
        StackPanel resultsHost,
        Grid filterBarHost,
        bool dark,
        YYPalette p,
        YYTintColors tc,
        string? query,
        MarkStyle? styleFilter,
        MarkNoteFilter noteFilter,
        Dictionary<string, BookSummary> booksById,
        Func<IndexedMark, bool, bool, Border> buildCard,
        TextBox? searchBox)
    {
        MarkIndexPage page;
        try
        {
            page = _library.QueryMarkIndex(
                query: query,
                bookId: null,
                style: styleFilter,
                noteFilter: noteFilter,
                sort: MarkIndexSort.Recent,
                limit: _notesTimelineLimit,
                offset: 0);
        }
        catch
        {
            page = new MarkIndexPage([], 0, 0, 0, false);
        }
        _notesVisibleEntries = page.Items.ToList();

        StatusLeftText.Text = page.ThoughtCount > 0
            ? L10n.T($"{page.TotalCount} 条标注 · {page.ThoughtCount} 条想法 · 来自 {page.BookCount} 本书")
            : L10n.T($"{page.TotalCount} 条标注 · 来自 {page.BookCount} 本书");

        if (page.TotalCount == 0)
        {
            bool anyMarkExists = _markCounts.Values.Any(c => c > 0);
            resultsHost.Children.Add(anyMarkExists
                ? BuildSubPageEmptyCard("没有匹配的笔记", "换个关键词或筛选条件试试。", dark)
                : BuildSubPageEmptyCard("暂无笔记", "读书时选中文字，按 1–4 即可划线；所有书的划线和想法都会自动汇总到这里", dark));
            return;
        }

        // 1:1 macOS ReviewDeckCard (MacReviewView.swift:70): compact horizontal bar over notes list
        if (string.IsNullOrWhiteSpace(query) && _notesStyleFilter == "all")
        {
            ReviewDeck? deck = null;
            try { deck = _library.GetReviewToday(bookId: null, count: 5); } catch { }
            var reviewItems = deck?.Items
                .Where(it => booksById.ContainsKey(it.Book))
                .Select(it => (Book: booksById[it.Book], Mark: it.Mark))
                .ToList() ?? [];
            uint doneToday = deck?.DoneToday ?? 0;

            if (reviewItems.Count > 0 || doneToday > 0)
            {
                var reviewCard = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(18, 12, 14, 12),
                };
                _nonMarqueeOriginElements.Add(reviewCard);
                var row = new Grid { ColumnSpacing = 16 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                int estMin = Math.Max(1, (int)Math.Round(reviewItems.Count * 25.0 / 60.0));
                var leftCol = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                leftCol.Children.Add(new TextBlock
                {
                    Text = L10n.T("今天回顾"),
                    FontSize = 13,
                    FontWeight = FontWeights.Bold,
                    Foreground = ThemeHelper.Brush(p.T1),
                });
                leftCol.Children.Add(new TextBlock
                {
                    Text = reviewItems.Count == 0
                        ? L10n.T("已完成")
                        : L10n.T($"{reviewItems.Count} 条 · 约 {estMin} 分钟"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                });
                Grid.SetColumn(leftCol, 0);
                row.Children.Add(leftCol);

                var sep = new Border { Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(0, 2, 0, 2) };
                Grid.SetColumn(sep, 1);
                row.Children.Add(sep);

                if (reviewItems.Count > 0)
                {
                    var first = reviewItems[0];
                    var midRow = new Grid { ColumnSpacing = 10, VerticalAlignment = VerticalAlignment.Center };
                    midRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    midRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var quoteTb = L10n.Skip(new TextBlock
                    {
                        Text = $"“{first.Mark.Text}”",
                        FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                        FontSize = 13.5,
                        Foreground = ThemeHelper.Brush(p.T1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var bookTb = L10n.Skip(new TextBlock
                    {
                        Text = first.Book.Title,
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        MaxLines = 1,
                        MaxWidth = 180,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    Grid.SetColumn(quoteTb, 0);
                    Grid.SetColumn(bookTb, 1);
                    midRow.Children.Add(quoteTb);
                    midRow.Children.Add(bookTb);
                    Grid.SetColumn(midRow, 2);
                    row.Children.Add(midRow);

                    var startBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                        Content = L10n.T("开始"),
                        Height = 28,
                        MinHeight = 28,
                        Padding = new Thickness(16, 0, 16, 0),
                        VerticalAlignment = VerticalAlignment.Center,
                    };
                    var deckSnapshot = reviewItems.ToList();
                    startBtn.Click += async (_, _) =>
                    {
                        try
                        {
                            await ShowNotesReviewDeckDialogAsync(deckSnapshot, dark);
                            RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
                        }
                        catch (Exception ex)
                        {
                            ShowToast(UserErrorFormatter.Format(ex, "打开今日回顾失败，请重试"));
                        }
                    };
                    Grid.SetColumn(startBtn, 3);
                    row.Children.Add(startBtn);
                }
                else
                {
                    var doneTb = new TextBlock
                    {
                        Text = L10n.T($"今日 {doneToday} 条回顾已完成，保留的条目之后会继续安排回顾。"),
                        FontSize = 12.5,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    };
                    Grid.SetColumn(doneTb, 2);
                    Grid.SetColumnSpan(doneTb, 2);
                    row.Children.Add(doneTb);
                }

                reviewCard.Child = row;
                resultsHost.Children.Add(reviewCard);
            }
        }

        // Group timeline entries by local calendar day
        var dayGroups = new List<(string DayKey, string DayLabel, List<IndexedMark> Items)>();
        foreach (var entry in page.Items)
        {
            string dayKey = global::Yuyue.Reader.FluentNoteUI.FormatMarkGroupDayKey(entry.Mark.At);
            if (dayGroups.Count > 0 && string.Equals(dayGroups[^1].DayKey, dayKey, StringComparison.Ordinal))
            {
                dayGroups[^1].Items.Add(entry);
            }
            else
            {
                dayGroups.Add((dayKey, global::Yuyue.Reader.FluentNoteUI.FormatMarkGroupDayHeader(entry.Mark.At), [entry]));
            }
        }

        var timelineStack = new StackPanel { Spacing = 14 };
        foreach (var (_, dayLabel, items) in dayGroups)
        {
            var groupKeys = items.Select(e => NoteKey(e.BookId, e.Mark.Id)).ToList();
            int groupSelectedCount = _notesSelecting ? groupKeys.Count(k => _selectedNoteKeys.Contains(k)) : 0;
            bool groupAllSelected = groupKeys.Count > 0 && groupSelectedCount == groupKeys.Count;
            bool groupPartial = groupSelectedCount > 0 && !groupAllSelected;

            var dayBlock = new StackPanel { Spacing = 8 };
            var dayHead = new Grid { Margin = new Thickness(2, 2, 2, 0), ColumnSpacing = 8 };
            dayHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dayHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var dayLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            if (_notesSelecting)
            {
                dayLeft.Children.Add(global::Yuyue.Reader.FluentNoteUI.BuildSelectionIndicator(groupAllSelected, groupPartial ? true : null, p, tc));
            }
            dayLeft.Children.Add(L10n.Skip(new TextBlock
            {
                Text = dayLabel,
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            }));

            if (_notesSelecting)
            {
                var grpHeaderBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Padding = new Thickness(2, 2, 6, 2),
                    MinHeight = 24,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Content = dayLeft,
                };
                ToolTipService.SetToolTip(grpHeaderBtn, L10n.T(groupAllSelected ? "取消全选本组" : "全选本组"));
                grpHeaderBtn.Click += (_, _) => ToggleNoteGroupSelection(groupKeys);
                dayHead.Children.Add(grpHeaderBtn);
            }
            else
            {
                dayHead.Children.Add(dayLeft);
            }

            var cntTb = L10n.Skip(new TextBlock
            {
                Text = _notesSelecting && groupSelectedCount > 0
                    ? L10n.Tr($"已选 {groupSelectedCount} / {items.Count} 条", $"{groupSelectedCount} / {items.Count} selected")
                    : L10n.T($"{items.Count} 条"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(_notesSelecting && groupSelectedCount > 0 ? tc.Accent : p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(cntTb, 1);
            dayHead.Children.Add(cntTb);
            dayBlock.Children.Add(dayHead);

            foreach (var entry in items)
                dayBlock.Children.Add(buildCard(entry, true, true));

            timelineStack.Children.Add(dayBlock);
        }

        if (page.HasMore)
        {
            var loadMoreBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T($"加载更多（已显示 {page.Items.Length} / {page.TotalCount} 条）"),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 6, 0, 8),
                Height = 32,
                Padding = new Thickness(18, 0, 18, 0),
            };
            loadMoreBtn.Click += (_, _) =>
            {
                _notesTimelineLimit += 100;
                RenderNotesResults(resultsHost, filterBarHost, dark, searchBox);
            };
            timelineStack.Children.Add(loadMoreBtn);
        }

        resultsHost.Children.Add(timelineStack);
    }

    private string BuildFilteredNotesMarkdown(string? bookId = null)
    {
        var (styleFilter, noteFilter) = global::Yuyue.Reader.FluentNoteUI.ParseStyleFilter(_notesStyleFilter);
        string? query = string.IsNullOrWhiteSpace(_notesQuery) ? null : _notesQuery.Trim();
        var page = _library.QueryMarkIndex(
            query: query,
            bookId: bookId,
            style: styleFilter,
            noteFilter: noteFilter,
            sort: MarkIndexSort.ReadingOrder,
            limit: 0,
            offset: 0);

        return BuildMarkdownForEntries(page.Items);
    }

    private string BuildMarkdownForEntries(IEnumerable<IndexedMark> entries)
    {
        var booksById = _keptBooks.ToDictionary(b => b.Id, StringComparer.OrdinalIgnoreCase);
        var sb = new StringBuilder();
        string? currentBookId = null;
        string? currentChapter = null;

        foreach (var entry in entries)
        {
            booksById.TryGetValue(entry.BookId, out var book);
            if (!string.Equals(currentBookId, entry.BookId, StringComparison.Ordinal))
            {
                currentBookId = entry.BookId;
                currentChapter = null;
                sb.AppendLine($"# {book?.Title ?? entry.BookTitle}");
                var authors = book?.Authors ?? entry.BookAuthors;
                if (authors.Length > 0) sb.AppendLine($"> {string.Join(" · ", authors)}");
                sb.AppendLine();
            }

            string chapter = global::Yuyue.Reader.FluentNoteUI.FormatLocationLabel(
                entry.ChapterTitle,
                book?.Format,
                entry.Mark.Section,
                entry.Mark.Start.Sentence);
            if (!string.Equals(currentChapter, chapter, StringComparison.Ordinal))
            {
                currentChapter = chapter;
                sb.AppendLine($"## {chapter}");
                sb.AppendLine();
            }

            sb.AppendLine($"> {entry.Mark.Text}");
            if (!string.IsNullOrWhiteSpace(entry.Mark.Note))
                sb.AppendLine($"\n{entry.Mark.Note}");
            sb.AppendLine();
        }
        return sb.ToString();
    }

    private Task CopyFilteredNotesMarkdownAsync(string? bookId)
    {
        try
        {
            string md = BuildFilteredNotesMarkdown(bookId);
            var dp = new DataPackage();
            dp.SetText(md);
            Clipboard.SetContent(dp);
            ShowToast("已复制 Markdown 笔记到剪贴板");
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "复制笔记失败，请重试"));
        }
        return Task.CompletedTask;
    }

    private async Task SaveFilteredNotesMarkdownAsync(string? bookId, string defaultName)
    {
        try
        {
            string safeName = string.Concat(defaultName.Select(ch => Path.GetInvalidFileNameChars().Contains(ch) ? '_' : ch)).Trim();
            if (string.IsNullOrEmpty(safeName)) safeName = "全部笔记";
            string? path = await NativePickerHelper.PickSaveFileAsync(_ownerWindow, safeName, [("Markdown", [".md"])]);
            if (string.IsNullOrEmpty(path)) return;
            await File.WriteAllTextAsync(path, BuildFilteredNotesMarkdown(bookId), Encoding.UTF8);
            ShowToast("导出成功", detail: Path.GetFileName(path));
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "保存笔记失败，请重试"));
        }
    }

    private async Task RunNoteExportAsync(string name, Func<Task<(int BooksCount, int MarksCount)>> exportFunc)
    {
        try
        {
            var (_, mCnt) = await exportFunc();
            ShowToast(mCnt > 0 ? $"已发送到 {name}" : "没有新的划线", detail: mCnt > 0 ? $"{mCnt} 条划线" : null);
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, $"{name} 导出失败，请稍后重试"));
        }
    }

    // ---------- 生词本子页 ----------
    private void RenderWordsSubView(bool dark)
    {
        var resultsHost = new StackPanel { Spacing = 8 };

        var searchBox = YYChrome.MakeSearchBox("搜索生词或释义…", _wordsQuery, width: 196);
        DispatcherTimer? wordsSearchTimer = null;
        searchBox.TextChanged += (_, _) =>
        {
            _wordsQuery = searchBox.Text ?? "";
            if (wordsSearchTimer is null)
            {
                wordsSearchTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(150) };
                wordsSearchTimer.Tick += (_, _) =>
                {
                    wordsSearchTimer.Stop();
                    RenderWordsResults(resultsHost, dark);
                };
            }
            wordsSearchTimer.Stop();
            wordsSearchTimer.Start();
        };

        var exportBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("导出"),
        };
        var wordExpMenu = new MenuFlyout();
        var ankiMi = new MenuFlyoutItem { Text = L10n.T("Anki 卡片…") };
        ankiMi.Click += async (_, _) =>
        {
            try { await ExportWordsCsvAsync(asCsv: false); }
            catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "导出失败，请重试")); }
        };
        var csvMi = new MenuFlyoutItem { Text = L10n.T("CSV 表格…") };
        csvMi.Click += async (_, _) =>
        {
            try { await ExportWordsCsvAsync(asCsv: true); }
            catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "导出失败，请重试")); }
        };
        wordExpMenu.Items.Add(ankiMi);
        wordExpMenu.Items.Add(csvMi);
        exportBtn.Flyout = wordExpMenu;

        HeaderRightExtras.Children.Add(searchBox);
        HeaderRightExtras.Children.Add(exportBtn);

        // Filter pills (exact 32px segmented track)
        var wrap = YYChrome.MakeSegmentedBar(
            [("learning", "在学"), ("known", "已掌握"), ("all", "全部")],
            _wordsFilter,
            cap =>
            {
                _wordsFilter = cap;
                RenderWordsResults(resultsHost, dark);
            },
            dark,
            fontSize: 12,
            height: 32);
        HeaderLeftExtras.Children.Add(wrap);

        MainContentStack.Children.Add(resultsHost);
        RenderWordsResults(resultsHost, dark);
    }

    private void RenderWordsResults(StackPanel resultsHost, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        resultsHost.Children.Clear();

        var filtered = _words.Where(w =>
        {
            if (_wordsFilter == "learning" && w.Known) return false;
            if (_wordsFilter == "known" && !w.Known) return false;
            if (!string.IsNullOrWhiteSpace(_wordsQuery))
            {
                string q = _wordsQuery.Trim();
                return w.Word.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || (!string.IsNullOrEmpty(w.Meaning) && w.Meaning.Contains(q, StringComparison.OrdinalIgnoreCase));
            }
            return true;
        }).ToList();

        int learningCount = _words.Count(w => !w.Known);
        int knownCount = _words.Count - learningCount;
        StatusLeftText.Text = L10n.T($"在学 {learningCount} · 已掌握 {knownCount}");

        if (filtered.Count == 0)
        {
            resultsHost.Children.Add(_words.Count == 0
                ? BuildSubPageEmptyCard("暂无生词", "读外文书时点击单词，在释义卡片中点击「加入生词本」即可收藏并保留原句", dark, icon: "vocab")
                : _wordsFilter == "known"
                    ? BuildSubPageEmptyCard("暂无已掌握的词", "将在学的词标为「已掌握」后移至此处", dark)
                    : BuildSubPageEmptyCard("已全部掌握", "新查的词加入生词本后会显示在这里", dark));
            return;
        }

        var list = new StackPanel { Spacing = 8 };
        var booksById = _keptBooks.ToDictionary(b => b.Id, StringComparer.OrdinalIgnoreCase);

        foreach (var w in filtered.Take(200))
        {
            var card = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 12, 16, 12),
            };
            var stack = new StackPanel { Spacing = 5 };

            var top = new Grid { ColumnSpacing = 12 };
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var headRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(headRow, 0);
            headRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = w.Word,
                FontFamily = new FontFamily("Georgia, Segoe UI"),
                FontSize = 17,
                FontWeight = FontWeights.Bold,
                Foreground = ThemeHelper.Brush(p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            if (!string.IsNullOrWhiteSpace(w.Phonetic))
            {
                headRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = w.Phonetic,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Margin = new Thickness(0, 0, 0, 2),
                }));
            }
            string speakWordCap = w.Word;
            string speakLangCap = booksById.TryGetValue(w.Book, out var speakBook) && !string.IsNullOrWhiteSpace(speakBook.Language)
                ? speakBook.Language
                : "en";
            var speakBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Width = 26,
                Height = 26,
                Padding = new Thickness(0),
                Content = YYIcons.Make("wave", 13, ThemeHelper.Brush(p.T2)),
                VerticalAlignment = VerticalAlignment.Center,
            };
            ToolTipService.SetToolTip(speakBtn, L10n.T("朗读单词"));
            speakBtn.Click += async (_, _) =>
            {
                try
                {
                    await Yuyue.Speech.AudioPlayer.SpeakForeignWordAsync(
                        _library,
                        speakWordCap,
                        speakLangCap,
                        onError: msg => DispatcherQueue?.TryEnqueue(() => ShowToast(msg)));
                }
                catch { }
            };
            headRow.Children.Add(speakBtn);

            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
            Grid.SetColumn(actions, 1);
            var knownBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                FontSize = 11.5,
                Content = L10n.T(w.Known ? "再学一遍" : "已掌握"),
            };
            knownBtn.Click += (_, _) =>
            {
                try
                {
                    _library.SetWordKnown(w.Word, !w.Known);
                    RefreshBooks();
                }
                catch (Exception ex)
                {
                    ShowToast(UserErrorFormatter.Format(ex, "更新生词状态失败，请重试"));
                }
            };
            var delBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("删除"),
                Foreground = ThemeHelper.Brush(p.Danger),
                FontSize = 11.5,
                MinHeight = 26,
            };
            delBtn.Click += (_, _) =>
            {
                try
                {
                    string removedWord = w.Word;
                    _library.DeleteWord(removedWord);
                    RefreshBooks();
                    ShowToast(
                        $"已删除「{removedWord}」",
                        canUndo: true,
                        isDelete: true,
                        undo: () =>
                        {
                            try { _library.RestoreWord(removedWord); } catch { }
                            RefreshBooks();
                        });
                }
                catch (Exception ex)
                {
                    ShowToast(UserErrorFormatter.Format(ex, "移除生词失败，请重试"));
                }
            };
            actions.Children.Add(knownBtn);
            actions.Children.Add(delBtn);

            top.Children.Add(headRow);
            top.Children.Add(actions);
            stack.Children.Add(top);

            if (!string.IsNullOrWhiteSpace(w.Meaning))
            {
                stack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = w.Meaning,
                    FontSize = 13,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                }));
            }

            if (!string.IsNullOrWhiteSpace(w.Context))
            {
                stack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = w.Context,
                    FontFamily = new FontFamily("Georgia, SimSun"),
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                }));
            }

            if (!string.IsNullOrEmpty(w.Book) && booksById.TryGetValue(w.Book, out var srcBook))
            {
                var srcBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = $"《{srcBook.Title}》 →",
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Padding = new Thickness(0, 2, 4, 2),
                };
                srcBtn.Click += (_, _) => TryOpenBook(srcBook, section: w.Section, sentence: (int)w.Sentence);
                stack.Children.Add(srcBtn);
            }

            card.Child = stack;
            list.Children.Add(card);
        }
        resultsHost.Children.Add(list);
    }

    private async Task ExportWordsCsvAsync(bool asCsv = false)
    {
        try
        {
            var exportList = _words.Where(w =>
                _wordsFilter == "learning" ? !w.Known : _wordsFilter == "known" ? w.Known : true).ToList();
            string? path = asCsv
                ? await NativePickerHelper.PickSaveFileAsync(_ownerWindow, "语阅生词", [("CSV", [".csv"])])
                : await NativePickerHelper.PickSaveFileAsync(_ownerWindow, "语阅生词 Anki", [("Anki", [".txt"])]);
            if (string.IsNullOrEmpty(path)) return;
            var sb = new StringBuilder();
            if (asCsv)
            {
                sb.AppendLine("Word,Phonetic,Meaning,Context");
                static string Csv(string s) => $"\"{s.Replace("\"", "\"\"")}\"";
                foreach (var w in exportList)
                    sb.AppendLine($"{Csv(SanitizeTsvField(w.Word))},{Csv(SanitizeTsvField(w.Phonetic))},{Csv(SanitizeTsvField(w.Meaning))},{Csv(SanitizeTsvField(w.Context))}");
            }
            else
            {
                foreach (var w in exportList)
                {
                    string cleanWord = SanitizeTsvField(w.Word);
                    string cleanPhonetic = SanitizeTsvField(w.Phonetic);
                    string cleanMeaning = SanitizeTsvField(w.Meaning);
                    string cleanCtx = SanitizeTsvField(w.Context);
                    string definition = string.IsNullOrEmpty(cleanPhonetic)
                        ? cleanMeaning
                        : (string.IsNullOrEmpty(cleanMeaning) ? cleanPhonetic : $"{cleanPhonetic} {cleanMeaning}");
                    sb.AppendLine($"{cleanWord}\t{definition}\t{cleanCtx}");
                }
            }
            await File.WriteAllTextAsync(path, sb.ToString(), Encoding.UTF8);
            ShowToast(
                "导出成功",
                detail: asCsv ? $"{exportList.Count} 个词" : $"{exportList.Count} 个词。在 Anki 中选择「文件 › 导入」打开");
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "导出失败，请重试"));
        }
    }

    private static string SanitizeTsvField(string? value) =>
        string.IsNullOrEmpty(value)
            ? ""
            : value.Replace("\r\n", " ").Replace('\r', ' ').Replace('\n', ' ').Replace('\t', ' ').Trim();

    private List<BookCollection> GetOrderedCollections()
    {
        var pinned = _library.Prefs.PinnedCollectionIds;
        var pinnedSet = new HashSet<string>(pinned, StringComparer.OrdinalIgnoreCase);

        var pinnedList = new List<BookCollection>();
        foreach (string pid in pinned)
        {
            var found = _collections.FirstOrDefault(c => string.Equals(c.Id, pid, StringComparison.OrdinalIgnoreCase));
            if (found is not null) pinnedList.Add(found);
        }

        IEnumerable<BookCollection> rest = _collections.Where(c => !pinnedSet.Contains(c.Id));
        rest = _library.Prefs.CollectionSort switch
        {
            "count" => rest.OrderByDescending(c => c.Count).ThenBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase),
            "name" => rest.OrderBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase),
            _ => rest,
        };

        pinnedList.AddRange(rest);
        return pinnedList;
    }

    private void TogglePinCollection(string colId)
    {
        var pins = _library.Prefs.PinnedCollectionIds;
        int existingIdx = pins.FindIndex(id => string.Equals(id, colId, StringComparison.OrdinalIgnoreCase));
        if (existingIdx >= 0) pins.RemoveAt(existingIdx);
        else pins.Insert(0, colId);
        _library.SavePrefs();
        RefreshBooks();
    }

    private void MoveCollectionOrder(string colId, int delta)
    {
        var ids = _collections.Select(x => x.Id).ToList();
        int pos = ids.FindIndex(id => string.Equals(id, colId, StringComparison.OrdinalIgnoreCase));
        int target = pos + delta;
        if (pos < 0 || target < 0 || target >= ids.Count) return;
        (ids[pos], ids[target]) = (ids[target], ids[pos]);
        try { _library.Core.ReorderCollections(ids.ToArray()); } catch { }
        RefreshBooks();
    }

    private MenuFlyout BuildCollectionContextMenu(BookCollection col, bool dark, int indexInList, int totalCount)
    {
        var menu = new MenuFlyout();
        bool populated = false;
        menu.Opening += (_, _) =>
        {
            if (populated) return;
            populated = true;
            var p = ThemeHelper.Palette(dark);
            bool isPinned = _library.Prefs.PinnedCollectionIds.Contains(col.Id, StringComparer.OrdinalIgnoreCase);

            var openMi = new MenuFlyoutItem { Text = L10n.T("打开合集") };
            openMi.Click += (_, _) => SwitchTab($"col:{col.Id}");

            var pinMi = new MenuFlyoutItem { Text = L10n.T(isPinned ? "取消固定" : "固定到侧栏") };
            pinMi.Click += (_, _) => TogglePinCollection(col.Id);

            var renameMi = new MenuFlyoutItem { Text = L10n.T("重命名") };
            renameMi.Click += async (_, _) =>
            {
                try { await RenameCollectionDialogAsync(col); }
                catch (Exception ex) { ShowToast(UserErrorFormatter.Format(ex, "重命名合集失败，请重试")); }
            };

            var iconSub = new MenuFlyoutSubItem { Text = L10n.T("换图标") };
            foreach (var (icId, icLbl) in new (string?, string)[]
            {
                (null, "按名称自动匹配"), ("book", "书"), ("stack", "书堆"), ("star", "最爱"),
                ("heart", "喜欢"), ("bookmark", "书签"), ("sparkle", "精选"), ("globe", "外文"),
            })
            {
                string? capIc = icId;
                var imi = new MenuFlyoutItem { Text = L10n.T(icLbl) };
                imi.Click += (_, _) => { _library.Core.SetCollectionIcon(col.Id, capIc); RefreshBooks(); };
                iconSub.Items.Add(imi);
            }

            menu.Items.Add(openMi);
            menu.Items.Add(pinMi);
            menu.Items.Add(renameMi);
            menu.Items.Add(iconSub);

            if (_library.Prefs.CollectionSort == "custom" && totalCount > 1)
            {
                menu.Items.Add(new MenuFlyoutSeparator());
                var upMi = new MenuFlyoutItem { Text = L10n.T("前移"), IsEnabled = indexInList > 0 };
                upMi.Click += (_, _) => MoveCollectionOrder(col.Id, -1);
                var dnMi = new MenuFlyoutItem { Text = L10n.T("后移"), IsEnabled = indexInList + 1 < totalCount };
                dnMi.Click += (_, _) => MoveCollectionOrder(col.Id, +1);
                menu.Items.Add(upMi);
                menu.Items.Add(dnMi);
            }

            menu.Items.Add(new MenuFlyoutSeparator());
            var delMi = new MenuFlyoutItem { Text = L10n.T("删除合集"), Foreground = ThemeHelper.Brush(p.Danger) };
            delMi.Click += (_, _) =>
            {
                bool wasPinned = _library.Prefs.PinnedCollectionIds.RemoveAll(id => string.Equals(id, col.Id, StringComparison.OrdinalIgnoreCase)) > 0;
                if (wasPinned) _library.SavePrefs();
                string removedId = col.Id;
                string removedName = col.Name;
                _library.DeleteCollection(removedId);
                RefreshBooks();
                ShowToast(
                    $"已删除合集「{removedName}」",
                    canUndo: true,
                    isDelete: true,
                    undo: () =>
                    {
                        try { _library.RestoreCollection(removedId); } catch { }
                        if (wasPinned && !_library.Prefs.PinnedCollectionIds.Contains(removedId, StringComparer.OrdinalIgnoreCase))
                        {
                            _library.Prefs.PinnedCollectionIds.Insert(0, removedId);
                            _library.SavePrefs();
                        }
                        RefreshBooks();
                    });
            };
            menu.Items.Add(delMi);
            UiTypography.ApplyFlyout(menu);
        };
        return menu;
    }

    // ---------- 合集墙子页 ----------
    private void RenderCollectionsSubView(bool dark)
    {
        var sortSeg = YYChrome.MakeSegmentedBar(
            [("custom", "自定义排序"), ("count", "书籍数量"), ("name", "名称")],
            string.IsNullOrWhiteSpace(_library.Prefs.CollectionSort) ? "custom" : _library.Prefs.CollectionSort,
            val =>
            {
                _library.Prefs.CollectionSort = val;
                _library.SavePrefs();
                RefreshBooks();
            },
            dark,
            fontSize: 12,
            height: 32);
        HeaderLeftExtras.Children.Add(sortSeg);

        var addBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Content = L10n.T("+ 新建合集"),
        };
        addBtn.Click += (_, _) => _ = CreateNewCollectionDialogAsync();
        HeaderRightExtras.Children.Add(addBtn);

        var ordered = GetOrderedCollections();
        StatusLeftText.Text = L10n.T($"共 {ordered.Count} 个合集");

        if (ordered.Count == 0)
        {
            MainContentStack.Children.Add(BuildSubPageEmptyCard("暂无合集", "按主题、心境或阅读计划创建合集，整理你的书籍。", dark));
            return;
        }

        double availW = Math.Max(460, SubPageAvailableWidth);
        int cols = Math.Max(2, (int)Math.Floor((availW + 16) / 252.0));
        var gridStack = new StackPanel { Spacing = 16 };

        for (int i = 0; i < ordered.Count; i += cols)
        {
            var row = new Grid { ColumnSpacing = 16 };
            for (int c = 0; c < cols; c++)
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            for (int c = 0; c < cols && (i + c) < ordered.Count; c++)
            {
                var col = ordered[i + c];
                var card = BuildCollectionCard(col, dark, i + c, ordered.Count);
                Grid.SetColumn(card, c);
                row.Children.Add(card);
            }
            gridStack.Children.Add(row);
        }
        MainContentStack.Children.Add(gridStack);
    }

    private Border BuildCollectionCard(BookCollection col, bool dark, int indexInList, int totalCount)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var tone = BookVisuals.ResolveCollectionClothTone(col.Id, col.Icon, dark, _library.Prefs.GlobalEinkMode);
        var emb = BookVisuals.ResolveExLibrisEmblem(col.Name, col.Icon);
        bool isPinned = _library.Prefs.PinnedCollectionIds.Contains(col.Id, StringComparer.OrdinalIgnoreCase);

        var card = new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(isPinned ? tc.Edge : p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14),
            ContextFlyout = BuildCollectionContextMenu(col, dark, indexInList, totalCount),
        };

        var g = new Grid { ColumnSpacing = 14 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(56) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var well = new Border
        {
            Width = 56,
            Height = 72,
            CornerRadius = new CornerRadius(6),
            Background = new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0, 0),
                EndPoint = new Windows.Foundation.Point(0, 1),
                GradientStops =
                {
                    new GradientStop { Color = tone.WellTop, Offset = 0 },
                    new GradientStop { Color = tone.WellBottom, Offset = 1 },
                },
            },
            BorderBrush = ThemeHelper.Brush(tone.WellBorder),
            BorderThickness = new Thickness(1),
            Child = emb.IsSymbol
                ? YYIcons.Make(emb.Value, 18, ThemeHelper.Brush(tone.Ink))
                : new TextBlock
                {
                    Text = emb.Value,
                    FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                    FontSize = emb.FontSize,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tone.Ink),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                },
        };
        Grid.SetColumn(well, 0);
        g.Children.Add(well);

        var info = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var titleRow = new Grid { ColumnSpacing = 6 };
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        titleRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        titleRow.Children.Add(L10n.Skip(new TextBlock
        {
            Text = col.Name,
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        if (isPinned)
        {
            var pinBadge = new Border
            {
                CornerRadius = new CornerRadius(4),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(6, 1, 6, 1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = L10n.T("固定在侧栏"), FontSize = 10, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) },
            };
            Grid.SetColumn(pinBadge, 1);
            titleRow.Children.Add(pinBadge);
        }
        info.Children.Add(titleRow);
        info.Children.Add(new TextBlock
        {
            Text = col.Count == 0 ? L10n.T("暂无书籍") : L10n.T($"{col.Count} 本"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T2),
        });
        Grid.SetColumn(info, 1);
        g.Children.Add(info);

        card.Child = g;
        var restBorder = ThemeHelper.Brush(isPinned ? tc.Edge : p.Line);
        var hoverBorder = ThemeHelper.Brush(tc.Edge);
        var dropBorder = ThemeHelper.Brush(tc.Accent);
        var restBg = ThemeHelper.Brush(p.Card);
        var hoverBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 42, 40, 37) : Color.FromArgb(255, 250, 248, 244));
        var dropBg = ThemeHelper.Brush(tc.Soft);
        card.PointerEntered += (_, _) =>
        {
            card.BorderBrush = hoverBorder;
            card.Background = hoverBg;
        };
        card.PointerExited += (_, _) =>
        {
            card.BorderBrush = restBorder;
            card.Background = restBg;
        };
        card.PointerPressed += (_, e) =>
        {
            if (e.GetCurrentPoint(card).Properties.IsLeftButtonPressed)
                SwitchTab($"col:{col.Id}");
        };
        card.AllowDrop = true;
        string colIdCap = col.Id;
        string colNameCap = col.Name;
        card.DragOver += (_, e) =>
        {
            bool isFiles = e.DataView.Contains(StandardDataFormats.StorageItems);
            bool isBooks = !isFiles && e.DataView.Contains(StandardDataFormats.Text);
            if (isFiles || isBooks)
            {
                e.AcceptedOperation = DataPackageOperation.Copy;
                e.Handled = true;
                if (isFiles)
                    _ownerWindow.HideFileDropHint();
                try
                {
                    if (e.DragUIOverride is { } ui)
                    {
                        ui.Caption = L10n.T($"放进「{colNameCap}」");
                        ui.IsCaptionVisible = true;
                        ui.IsGlyphVisible = true;
                        ui.IsContentVisible = true;
                    }
                }
                catch { }
                card.BorderBrush = dropBorder;
                card.BorderThickness = new Thickness(1.5);
                card.Padding = new Thickness(13.5);
                card.Background = dropBg;
            }
        };
        card.DragLeave += (_, _) =>
        {
            card.BorderBrush = restBorder;
            card.BorderThickness = new Thickness(1);
            card.Padding = new Thickness(14);
            card.Background = restBg;
        };
        card.Drop += async (_, e) =>
        {
            _ownerWindow.HideFileDropHint(immediate: true);
            card.BorderBrush = restBorder;
            card.BorderThickness = new Thickness(1);
            card.Padding = new Thickness(14);
            card.Background = restBg;
            if (e.DataView.Contains(StandardDataFormats.StorageItems))
            {
                e.Handled = true;
                var def = e.GetDeferral();
                try
                {
                    var items = await e.DataView.GetStorageItemsAsync();
                    var paths = items.Select(it => it.Path).Where(fp => !string.IsNullOrEmpty(fp)).ToList();
                    if (paths.Count > 0)
                        await ImportPathsAsync(paths, openFirst: false, source: "drag_drop", targetCollectionId: colIdCap);
                }
                catch { }
                finally { def.Complete(); }
                return;
            }
            if (e.DataView.Contains(StandardDataFormats.Text))
            {
                e.Handled = true;
                try
                {
                    string text = await e.DataView.GetTextAsync();
                    var bookIds = ParseBookDragPayload(text);
                    if (bookIds.Count > 0)
                    {
                        foreach (var bid in bookIds)
                            _library.SetInCollection(colIdCap, bid, true);
                        RefreshBooks();
                        ShowToast(bookIds.Count == 1
                            ? $"已加入「{colNameCap}」"
                            : L10n.Tr($"已将 {bookIds.Count} 本书加入「{colNameCap}」", $"Added {bookIds.Count} books to \"{colNameCap}\""));
                    }
                }
                catch { }
            }
        };
        return card;
    }

    private async Task RenameCollectionDialogAsync(BookCollection col)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        string? res = await YYChrome.ShowPromptAsync(
            xr,
            dark,
            "重命名",
            placeholder: "合集名称",
            initialText: col.Name,
            confirmText: "确定",
            cancelText: "取消",
            subtitle: null,
            tint: _library.Prefs.Tint);
        string name = (res ?? "").Trim();
        if (string.IsNullOrEmpty(name) || string.Equals(name, col.Name, StringComparison.Ordinal)) return;
        try
        {
            _library.Core.RenameCollection(col.Id, name);
            RefreshBooks();
            ShowToast($"已将合集重命名为「{name}」");
        }
        catch (Exception ex)
        {
            ShowToast(UserErrorFormatter.Format(ex, "重命名合集失败，请重试"));
        }
    }

    private async Task ShowNotesReviewDeckDialogAsync(List<(BookSummary Book, Mark Mark)> entries, bool dark)
    {
        if (RootGrid.XamlRoot is not { } xr || entries.Count == 0) return;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var queue = entries.ToList();
        int totalCount = queue.Count;
        int reviewedCount = 0;
        ContentDialog? dlgRef = null;

        var bodyHost = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var counterTb = new TextBlock { FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };

        void RenderCard()
        {
            if (queue.Count == 0)
            {
                dlgRef?.Hide();
                return;
            }
            var (book, mk) = queue[0];
            counterTb.Text = $"{reviewedCount + 1} / {totalCount}";
            var sp = new StackPanel { Spacing = 12 };
            sp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16, 14, 16, 14),
                Child = BookVisuals.BuildHighlightedQuote(mk, p, dark, 15),
            });
            if (!string.IsNullOrWhiteSpace(mk.Note))
            {
                sp.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = mk.Note,
                    FontSize = 13,
                    LineHeight = 20,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                }));
            }
            var metaRow = new Grid { ColumnSpacing = 8 };
            metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var srcTb = L10n.Skip(new TextBlock
            {
                Text = book.Title,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            var jumpBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("回原文 ›"),
                Foreground = ThemeHelper.Brush(tc.Accent),
            };
            jumpBtn.Click += (_, _) =>
            {
                dlgRef?.Hide();
                TryOpenBook(book, section: mk.Section, sentence: (int)mk.Start.Sentence);
            };
            Grid.SetColumn(srcTb, 0);
            Grid.SetColumn(jumpBtn, 1);
            metaRow.Children.Add(srcTb);
            metaRow.Children.Add(jumpBtn);
            sp.Children.Add(metaRow);
            bodyHost.Content = sp;
        }

        void MarkReviewed(bool keep)
        {
            if (queue.Count == 0) return;
            var (book, mk) = queue[0];
            try { _library.SetMarkReview(book.Id, mk.Id, keep); } catch { }
            queue.RemoveAt(0);
            reviewedCount++;
            if (queue.Count == 0)
            {
                dlgRef?.Hide();
                ShowToast($"今日 {totalCount} 条回顾已完成");
                return;
            }
            RenderCard();
        }

        RenderCard();

        var root = new StackPanel { Spacing = 14, Padding = new Thickness(22, 18, 22, 18) };
        root.Children.Add(YYChrome.MakeDialogHeader("今天回顾", "选择「继续回顾」的条目之后还会出现；选择「不再回顾」仅移出回顾计划，原笔记不会删除。", () => dlgRef?.Hide(), dark));
        root.Children.Add(bodyHost);

        var foot = new Grid { ColumnSpacing = 8 };
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(counterTb, 0);
        foot.Children.Add(counterTb);
        var navBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        navBtns.Children.Add(YYChrome.MakeDialogButton("不再回顾", () => MarkReviewed(keep: false), dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 14));
        navBtns.Children.Add(YYChrome.MakeDialogButton("继续回顾", () => MarkReviewed(keep: true), dark, _library.Prefs.Tint, "primary", height: 32, horizontalPadding: 16));
        Grid.SetColumn(navBtns, 1);
        foot.Children.Add(navBtns);
        root.Children.Add(foot);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 500, root, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    /// <summary>
    /// 1:1 port of macOS <c>MacStatsSheet</c> (<c>MacBooksView.swift:233</c>):
    /// opened from the header "阅读统计" button on the 阅读进度 page, with 周/月/年 switcher,
    /// period steppers, stacked read+listen bar chart, annual heatmap (Year tab only), and per-book list.
    /// </summary>
    private async Task ShowReadingStatsDialogAsync(bool dark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        string period = "year"; // week | month | year
        DateOnly anchor = DateOnly.FromDateTime(DateTime.Today);
        ContentDialog? dlgRef = null;

        var contentHost = new StackPanel { Spacing = 14 };

        static string FormatStatDuration(long seconds)
        {
            long m = seconds / 60;
            if (m < 60) return L10n.T($"{m} 分");
            return m % 60 == 0 ? L10n.T($"{m / 60} 小时") : L10n.T($"{m / 60} 小时 {m % 60} 分");
        }

        (DateOnly Start, DateOnly End, List<DateOnly> Days) ComputeRange(string kind, DateOnly a)
        {
            if (kind == "week")
            {
                int lead = ((int)a.DayOfWeek + 6) % 7;
                var start = a.AddDays(-lead);
                var days = Enumerable.Range(0, 7).Select(i => start.AddDays(i)).ToList();
                return (start, start.AddDays(6), days);
            }
            if (kind == "month")
            {
                var start = new DateOnly(a.Year, a.Month, 1);
                int n = DateTime.DaysInMonth(a.Year, a.Month);
                var days = Enumerable.Range(0, n).Select(i => start.AddDays(i)).ToList();
                return (start, start.AddDays(n - 1), days);
            }
            var yStart = new DateOnly(a.Year, 1, 1);
            var yEnd = new DateOnly(a.Year, 12, 31);
            int yDays = yEnd.DayNumber - yStart.DayNumber + 1;
            var allDays = Enumerable.Range(0, yDays).Select(i => yStart.AddDays(i)).ToList();
            return (yStart, yEnd, allDays);
        }

        void RenderStatsBody()
        {
            contentHost.Children.Clear();
            DateOnly today = DateOnly.FromDateTime(DateTime.Today);
            var (start, end, days) = ComputeRange(period, anchor);
            bool isCurrent = today >= start && today <= end;

            IReadOnlyList<DayTime> times;
            try
            {
                times = _library.GetDayTimes(
                    ReadingHeatmapBuilder.FormatDayKey(start),
                    ReadingHeatmapBuilder.FormatDayKey(end));
            }
            catch
            {
                times = Array.Empty<DayTime>();
            }

            long readTotal = times.Sum(t => (long)t.ReadSeconds);
            long listenTotal = times.Sum(t => (long)t.ListenSeconds);

            string periodTitle;
            string periodRange;
            string periodWord;
            DateOnly shownEnd = isCurrent && today < end ? today : end;
            if (period == "week")
            {
                periodWord = isCurrent ? L10n.T("本周") : L10n.T("该周");
                periodTitle = periodWord;
                periodRange = start.Month == end.Month
                    ? $"{start.Month} 月 {start.Day} 日 – {end.Day} 日"
                    : $"{start.Month} 月 {start.Day} 日 – {end.Month} 月 {end.Day} 日";
            }
            else if (period == "month")
            {
                periodWord = isCurrent ? L10n.T("本月") : L10n.T("该月");
                periodTitle = $"{start.Month} 月";
                periodRange = $"1 日 – {shownEnd.Day} 日";
            }
            else
            {
                periodWord = isCurrent ? L10n.T("今年") : L10n.T("该年");
                periodTitle = $"{start.Year} 年";
                periodRange = $"1 – {shownEnd.Month} 月";
            }

            // Period card
            var cardStack = new StackPanel { Spacing = 0 };
            var headRow = new Grid { ColumnSpacing = 8 };
            headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var titlePair = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            titlePair.Children.Add(L10n.Skip(new TextBlock { Text = periodTitle, FontSize = 14, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Bottom }));
            titlePair.Children.Add(L10n.Skip(new TextBlock { Text = periodRange, FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Bottom }));
            Grid.SetColumn(titlePair, 0);
            headRow.Children.Add(titlePair);

            var navRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            Button MakeStep(string icon, bool enabled, Action onClick)
            {
                var b = new Button
                {
                    Width = 24,
                    Height = 24,
                    MinWidth = 24,
                    MinHeight = 24,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderThickness = new Thickness(0),
                    IsEnabled = enabled,
                    Opacity = enabled ? 1.0 : 0.4,
                    UseSystemFocusVisuals = false,
                    Content = YYIcons.Make(icon, 10, ThemeHelper.Brush(p.T1)),
                };
                b.Click += (_, _) => onClick();
                return b;
            }
            navRow.Children.Add(MakeStep("chevron-left", true, () =>
            {
                anchor = period switch { "week" => anchor.AddDays(-7), "month" => anchor.AddMonths(-1), _ => anchor.AddYears(-1) };
                RenderStatsBody();
            }));
            navRow.Children.Add(MakeStep("chevron-right", !isCurrent, () =>
            {
                anchor = period switch { "week" => anchor.AddDays(7), "month" => anchor.AddMonths(1), _ => anchor.AddYears(1) };
                RenderStatsBody();
            }));
            Grid.SetColumn(navRow, 1);
            headRow.Children.Add(navRow);
            cardStack.Children.Add(headRow);

            // Totals row (读 / 听)
            var totalsRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 24, Margin = new Thickness(0, 10, 0, 0) };
            StackPanel MakeStatTotal(string lbl, long secs, Color dot)
            {
                var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                sp.Children.Add(new Border { Width = 7, Height = 7, CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(dot), VerticalAlignment = VerticalAlignment.Center });
                sp.Children.Add(new TextBlock { Text = L10n.T(lbl), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Bottom });
                sp.Children.Add(L10n.Skip(new TextBlock { Text = FormatStatDuration(secs), FontSize = 18, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Bottom }));
                return sp;
            }
            totalsRow.Children.Add(MakeStatTotal("读", readTotal, tc.Accent));
            totalsRow.Children.Add(MakeStatTotal("听", listenTotal, p.Tint));
            cardStack.Children.Add(totalsRow);

            // Stacked bar chart (12 months for year, N days for month, 7 days for week)
            var slots = new List<(long Read, long Listen, string AxisLabel, bool IsFuture)>();
            if (period == "year")
            {
                for (int m = 1; m <= 12; m++)
                {
                    string prefix = $"{start.Year:D4}-{m:D2}";
                    long r = times.Where(t => t.Day.StartsWith(prefix, StringComparison.Ordinal)).Sum(t => (long)t.ReadSeconds);
                    long l = times.Where(t => t.Day.StartsWith(prefix, StringComparison.Ordinal)).Sum(t => (long)t.ListenSeconds);
                    bool fut = new DateOnly(start.Year, m, 1) > today;
                    slots.Add((r, l, m % 2 == 1 ? $"{m} 月" : "", fut));
                }
            }
            else
            {
                string[] weekLabels = ["一", "二", "三", "四", "五", "六", "日"];
                for (int i = 0; i < days.Count; i++)
                {
                    var d = days[i];
                    string key = ReadingHeatmapBuilder.FormatDayKey(d);
                    long r = times.Where(t => t.Day == key).Sum(t => (long)t.ReadSeconds);
                    long l = times.Where(t => t.Day == key).Sum(t => (long)t.ListenSeconds);
                    string lbl = period == "week" ? weekLabels[i] : (i % 7 == 0 ? $"{i + 1}" : "");
                    slots.Add((r, l, lbl, d > today));
                }
            }

            long maxVal = Math.Max(1, slots.Max(s => s.Read + s.Listen));
            const double chartH = 60.0;
            double barW = period == "week" ? 12.0 : 7.0;
            var barsGrid = new Grid { Height = chartH, Margin = new Thickness(0, 14, 0, 0) };
            var axisGrid = new Grid { Margin = new Thickness(0, 6, 0, 0) };
            for (int i = 0; i < slots.Count; i++)
            {
                barsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                axisGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var s = slots[i];

                var colStack = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Center, Spacing = 1 };
                if (s.IsFuture)
                {
                    colStack.Children.Add(new Border { Width = barW, Height = 2, CornerRadius = new CornerRadius(1), Background = ThemeHelper.Brush(p.Line) });
                }
                else if (s.Read + s.Listen > 0)
                {
                    if (s.Listen > 0)
                        colStack.Children.Add(new Border { Width = barW, Height = Math.Max(2, chartH * s.Listen / maxVal), CornerRadius = new CornerRadius(2, 2, 0, 0), Background = ThemeHelper.Brush(p.Tint) });
                    if (s.Read > 0)
                        colStack.Children.Add(new Border { Width = barW, Height = Math.Max(2, chartH * s.Read / maxVal), CornerRadius = s.Listen > 0 ? new CornerRadius(0) : new CornerRadius(2, 2, 0, 0), Background = ThemeHelper.Brush(tc.Accent) });
                }
                else
                {
                    colStack.Children.Add(new Border { Width = barW, Height = 2, CornerRadius = new CornerRadius(1), Background = ThemeHelper.Brush(p.Inset) });
                }
                Grid.SetColumn(colStack, i);
                barsGrid.Children.Add(colStack);

                if (!string.IsNullOrEmpty(s.AxisLabel))
                {
                    var axTb = L10n.Skip(new TextBlock { Text = s.AxisLabel, FontSize = 10, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Center });
                    Grid.SetColumn(axTb, i);
                    axisGrid.Children.Add(axTb);
                }
            }
            cardStack.Children.Add(barsGrid);
            cardStack.Children.Add(axisGrid);

            // Annual heatmap shown ONLY on Year tab (1:1 MacStatsSheet)
            if (period == "year")
            {
                cardStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(0, 14, 0, 12) });
                var hm = ReadingHeatmapBuilder.BuildForYear(times, start.Year, today);
                var hmGrid = new Grid { ColumnSpacing = 2, RowSpacing = 2, HorizontalAlignment = HorizontalAlignment.Left };
                for (int r = 0; r < 7; r++)
                    hmGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(8) });
                for (int w = 0; w < hm.Weeks.Count; w++)
                {
                    hmGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(8) });
                    var col = hm.Weeks[w];
                    for (int d = 0; d < 7; d++)
                    {
                        var cell = col[d];
                        Color fill = cell.IsFuture
                            ? Colors.Transparent
                            : cell.Level switch
                            {
                                0 => p.Inset,
                                1 => Color.FromArgb(72, tc.Accent.R, tc.Accent.G, tc.Accent.B),
                                2 => Color.FromArgb(132, tc.Accent.R, tc.Accent.G, tc.Accent.B),
                                3 => Color.FromArgb(196, tc.Accent.R, tc.Accent.G, tc.Accent.B),
                                _ => tc.Accent,
                            };
                        var box = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(fill) };
                        if (!cell.IsFuture)
                            ToolTipService.SetToolTip(box, cell.TotalSeconds > 0 ? $"{cell.DayKey} · {FormatStatDuration(cell.TotalSeconds)}" : $"{cell.DayKey} · {L10n.T("未阅读")}");
                        Grid.SetColumn(box, w);
                        Grid.SetRow(box, d);
                        hmGrid.Children.Add(box);
                    }
                }
                cardStack.Children.Add(new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    Content = hmGrid,
                });
            }

            contentHost.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(16),
                Child = cardStack,
            });

            // Per-book duration breakdown (books with >= 60s in this period)
            var booksById = _keptBooks.ToDictionary(b => b.Id, StringComparer.OrdinalIgnoreCase);
            var perBook = times
                .GroupBy(t => t.Book, StringComparer.OrdinalIgnoreCase)
                .Select(g => (BookId: g.Key, Read: g.Sum(x => (long)x.ReadSeconds), Listen: g.Sum(x => (long)x.ListenSeconds)))
                .Where(x => x.Read + x.Listen >= 60 && booksById.ContainsKey(x.BookId))
                .OrderByDescending(x => x.Read + x.Listen)
                .ToList();

            if (perBook.Count > 0)
            {
                var secHead = new Grid { Margin = new Thickness(4, 2, 4, 0) };
                secHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                secHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                secHead.Children.Add(new TextBlock { Text = L10n.T("各书统计"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
                var sub = L10n.Skip(new TextBlock { Text = $"{periodWord} · {L10n.T("按时长")}", FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
                Grid.SetColumn(sub, 1);
                secHead.Children.Add(sub);
                contentHost.Children.Add(secHead);

                var bookRows = new StackPanel { Spacing = 0 };
                for (int i = 0; i < perBook.Count; i++)
                {
                    if (i > 0) bookRows.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
                    var item = perBook[i];
                    var book = booksById[item.BookId];
                    var bRow = new Grid { Padding = new Thickness(0, 9, 0, 9), ColumnSpacing = 8 };
                    bRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    bRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var left = new StackPanel { Spacing = 2 };
                    left.Children.Add(L10n.Skip(new TextBlock { Text = book.Title, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
                    var parts = new List<string>();
                    if (item.Read > 0) parts.Add($"{L10n.T("读")} {FormatStatDuration(item.Read)}");
                    if (item.Listen > 0) parts.Add($"{L10n.T("听")} {FormatStatDuration(item.Listen)}");
                    left.Children.Add(L10n.Skip(new TextBlock { Text = string.Join(" · ", parts), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3) }));
                    Grid.SetColumn(left, 0);
                    bRow.Children.Add(left);

                    string rightText = book.Status == ReadingStatus.Finished
                        ? L10n.T("已读完")
                        : $"{(int)Math.Round(Math.Clamp(book.Progress, 0f, 1f) * 100)}%";
                    var rTb = new TextBlock { Text = rightText, FontSize = 11, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
                    Grid.SetColumn(rTb, 1);
                    bRow.Children.Add(rTb);
                    bookRows.Children.Add(bRow);
                }

                contentHost.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(14, 2, 14, 2),
                    Child = bookRows,
                });
            }
        }

        var topBar = new Grid { ColumnSpacing = 12 };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        topBar.Children.Add(new TextBlock
        {
            Text = L10n.T("阅读统计"),
            FontSize = 16,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var seg = YYChrome.MakeSegmentedBar(
            [("week", "周"), ("month", "月"), ("year", "年")],
            period,
            next =>
            {
                period = next;
                anchor = DateOnly.FromDateTime(DateTime.Today);
                RenderStatsBody();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        Grid.SetColumn(seg, 1);
        topBar.Children.Add(seg);

        var doneBtn = YYChrome.MakeDialogButton("完成", () => dlgRef?.Hide(), dark, _library.Prefs.Tint, "secondary", height: 28, horizontalPadding: 14);
        Grid.SetColumn(doneBtn, 2);
        topBar.Children.Add(doneBtn);

        RenderStatsBody();

        var outer = new StackPanel { Spacing = 14, Padding = new Thickness(22, 18, 22, 18) };
        outer.Children.Add(topBar);
        outer.Children.Add(new ScrollViewer { MaxHeight = 460, Content = contentHost });

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 600, outer, maxHeight: 560, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    private Border BuildSubPageEmptyCard(string title, string desc, bool dark, string? icon = null)
    {
        var p = ThemeHelper.Palette(dark);
        var stack = new StackPanel
        {
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        if (!string.IsNullOrEmpty(icon))
        {
            var glyph = YYIcons.Make(icon, 28, ThemeHelper.Brush(p.T3));
            glyph.Margin = new Thickness(0, 0, 0, 2);
            stack.Children.Add(glyph);
        }
        stack.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 15.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), HorizontalAlignment = HorizontalAlignment.Center });
        stack.Children.Add(new TextBlock { Text = L10n.T(desc), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T2), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 420 });
        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(32, 48, 32, 48),
            Child = stack,
        };
    }
}
