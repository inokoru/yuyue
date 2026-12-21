using System.Text.RegularExpressions;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;
using Windows.UI.Text;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView
{
    private string _tocFilterQuery = "";
    private StackPanel? _tocListStack;
    private DispatcherTimer? _tocFilterTimer;
    private string _notesPaneQuery = "";
    private string _notesPaneFilter = "all"; // all | plain | thought | yellow | blue | pink | wave | underline | dotted
    private ScrollViewer? _notesPaneScroller;
    private bool _notesPaneSelecting;
    private readonly HashSet<string> _notesPaneSelectedIds = new(StringComparer.Ordinal);
    private string? _notesPaneAnchorId;
    private List<IndexedMark> _notesPaneVisibleEntries = [];
    private string? _notesPaneNoticeText;
    private Action? _notesPaneNoticeUndo;
    private DispatcherTimer? _notesPaneNoticeTimer;
    private string _inBookSearchQuery = "";
    private int _searchGeneration;
    private bool _searching;
    private IReadOnlyList<SearchHit> _searchHits = [];
    private int _activeSearchHitIdx = -1;
    private TextBox? _leftSearchBox;
    private Border? _searchResultsHost;
    private Action<int>? _selectSearchHit;

    internal sealed class CompanionAnchor
    {
        public string? MarkId { get; init; }
        public uint Section { get; init; }
        public TextPoint Start { get; init; } = null!;
        public TextPoint End { get; init; } = null!;
        public string Text { get; init; } = "";
    }

    internal sealed class CompanionChatMsg
    {
        public string Id { get; } = Guid.NewGuid().ToString("N");
        public bool IsUser { get; init; }
        public string Text { get; init; } = "";
        public string? DisplayQuestion { get; init; }
        public string? Quote { get; init; }
        public IReadOnlyList<CompanionClient.CompanionSource>? Sources { get; init; }
        public CompanionClient.CompanionContextInfo? Context { get; init; }
        public IReadOnlyList<string>? FollowUps { get; init; }
        public CompanionAnchor? Anchor { get; init; }
        public uint AskedSection { get; init; }
        public int AskedSentence { get; init; }
        public string? SavedMarkId { get; set; }
        public bool IsError { get; init; }
        public bool IsModelUnavailable { get; init; }
        public bool IsIncomplete { get; init; }
        public CompanionClient.CompanionUserScope Scope { get; init; } = CompanionClient.CompanionUserScope.Read;
        public string? TurnId { get; init; }
        public string? ActionKind { get; init; }
        public bool OfferWholeOnce { get; init; }
        public string? CoverageNote { get; init; }
        public bool StrictTextOnly { get; init; }
        public bool CollapsedWhole { get; set; }
        public string? OriginalQuestion { get; init; }
        public string? OriginalDisplayQuestion { get; init; }
        public string? OriginalQuote { get; init; }
        public IReadOnlyList<CompanionClient.CompanionReferencedBook>? ReferencedBooks { get; init; }
    }

    // Companion chat state
    private readonly List<CompanionChatMsg> _companionMessages = [];
    private readonly List<string> _companionContextBookIds = [];
    private List<CompanionChatMsg>? _companionUndoSnapshot;
    private int _companionUndoRemovedTurns;
    private DispatcherTimer? _companionUndoTimer;
    private string? _companionQuote;
    private CompanionAnchor? _companionQuoteAnchor;
    private readonly HashSet<string> _companionExpandedPrompts = new(StringComparer.Ordinal);
    private readonly HashSet<string> _companionExpandedContexts = new(StringComparer.Ordinal);
    private readonly HashSet<string> _companionExpandedWholeIds = new(StringComparer.Ordinal);
    private CompanionClient.CompanionUserScope _companionScope = CompanionClient.CompanionUserScope.Read;
    private ReadCoverageSummary? _companionCoverageSummary;
    private int _coverageRefreshEpoch;
    private bool _coverageRefreshInFlight;
    private int _openCompanionFlyoutCount;
    private bool _pendingCompanionRerender;
    private CompanionClient.CompanionSource? _companionPreviewSource;
    private bool _companionStrictTextOnly;
    private bool _companionBusy;
    private CancellationTokenSource? _companionTurnCts;
    private string? _companionActiveAttemptId;
    private string? _companionActiveTurnId;
    private string? _companionToolStatus;
    private bool _companionPicking;
    private readonly HashSet<string> _companionPickedIds = new(StringComparer.Ordinal);
    private bool _companionPreviewMerged;
    private ScrollViewer? _companionScroller;
    private Border? _companionStreamBubble;
    private string _companionStreamText = "";
    private bool _companionStreamThinking;
    private string _companionDraft = "";
    private int _castRenderGen;

    private static Color CompanionAmberColor(bool dark) =>
        dark ? Color.FromArgb(255, 229, 142, 73) : Color.FromArgb(255, 200, 100, 40);

    private static string CompanionUiLang() =>
        L10n.IsEnglish ? "en" : L10n.IsTraditional ? "zh-Hant" : "zh";

    private static bool IsWholeScope(CompanionClient.CompanionUserScope s) =>
        s is CompanionClient.CompanionUserScope.Whole or CompanionClient.CompanionUserScope.WholeOnce;

    private static CompanionScope ToCoreScope(CompanionClient.CompanionUserScope s) => s switch
    {
        CompanionClient.CompanionUserScope.WholeOnce => CompanionScope.WholeOnce,
        CompanionClient.CompanionUserScope.Whole => CompanionScope.WholeBook,
        _ => CompanionScope.ReadOnly,
    };

    private void LoadCompanionBookState()
    {
        if (_companionContextBookIds.Count == 0 && !string.IsNullOrWhiteSpace(_bookId))
            _companionContextBookIds.Add(_bookId);
        try
        {
            bool whole = _library.Core.CompanionWholeBook(_bookId);
            _companionScope = whole ? CompanionClient.CompanionUserScope.Whole : CompanionClient.CompanionUserScope.Read;
        }
        catch
        {
            _companionScope = CompanionClient.CompanionUserScope.Read;
        }
    }

    private List<BookSummary> ResolveCompanionContextBooks()
    {
        var byId = new Dictionary<string, BookSummary>(StringComparer.Ordinal);
        try
        {
            foreach (var b in _library.GetShelfBooks())
                byId[b.Id] = b;
        }
        catch { }
        if (_detail?.Summary is { } cur)
            byId[cur.Id] = cur;

        var list = new List<BookSummary>(_companionContextBookIds.Count);
        foreach (var id in _companionContextBookIds)
        {
            if (byId.TryGetValue(id, out var b))
                list.Add(b);
        }
        return list;
    }

    private void ClearCompanionWithUndo()
    {
        CancelCompanionTurn();
        if (_companionMessages.Count > 0)
        {
            _companionUndoSnapshot = [.. _companionMessages];
            _companionUndoRemovedTurns = Math.Max(1, _companionMessages.Count(m => m.IsUser));
            _companionUndoTimer?.Stop();
            _companionUndoTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(5) };
            _companionUndoTimer.Tick += (_, _) =>
            {
                _companionUndoTimer?.Stop();
                _companionUndoSnapshot = null;
                _companionUndoRemovedTurns = 0;
                if (!_disposed && _rightPaneOpen && _rightPaneTab == "companion")
                    RenderRightPane();
            };
            _companionUndoTimer.Start();
        }
        _companionMessages.Clear();
        _companionQuote = null;
        _companionQuoteAnchor = null;
        _companionPreviewSource = null;
        _companionStrictTextOnly = false;
        _companionPicking = false;
        _companionPickedIds.Clear();
        _companionPreviewMerged = false;
        if (_pager.IsInitialized) _ = _pager.Current.SetSourceSpanAsync(null);
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void RestoreCompanionClearedChat()
    {
        _companionUndoTimer?.Stop();
        if (_companionUndoSnapshot is { Count: > 0 } snap)
        {
            _companionMessages.Clear();
            _companionMessages.AddRange(snap);
        }
        _companionUndoSnapshot = null;
        _companionUndoRemovedTurns = 0;
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private bool IsExternalCompanionSource(CompanionClient.CompanionSource src) =>
        !string.IsNullOrWhiteSpace(src.BookId) && !string.Equals(src.BookId, _bookId, StringComparison.Ordinal);

    private void RefreshCompanionCoverageSummary()
    {
        if (_disposed) return;
        int epoch = ++_coverageRefreshEpoch;
        _coverageRefreshInFlight = true;
        string bookId = _bookId;
        string uiLang = CompanionUiLang();
        var uiQueue = DispatcherQueue;
        _ = Task.Run(() =>
        {
            ReadCoverageSummary? loaded = null;
            try { loaded = _library.Core.ReadCoverageSummary(bookId, uiLang); }
            catch { }
            uiQueue.TryEnqueue(() =>
            {
                if (_disposed || _coverageRefreshEpoch != epoch) return;
                _coverageRefreshInFlight = false;
                bool changed = !CompanionStudioService.CoverageSummariesEqual(_companionCoverageSummary, loaded);
                _companionCoverageSummary = loaded;
                if (changed && _rightPaneOpen && _rightPaneTab == "companion")
                {
                    if (_openCompanionFlyoutCount > 0)
                        _pendingCompanionRerender = true;
                    else
                        RenderRightPane();
                }
            });
        });
    }

    private void ApplyCompanionCoverageSummary(ReadCoverageSummary summary)
    {
        ++_coverageRefreshEpoch;
        _coverageRefreshInFlight = false;
        _companionCoverageSummary = summary;
    }

    private void SelectCompanionScope(CompanionClient.CompanionUserScope nextScope)
    {
        bool wasWhole = IsWholeScope(_companionScope);
        _companionScope = nextScope;
        if (nextScope == CompanionClient.CompanionUserScope.Whole)
        {
            try { _library.Core.SetCompanionWholeBook(_bookId, true); } catch { }
            RefreshCompanionCoverageSummary();
        }
        else if (nextScope == CompanionClient.CompanionUserScope.Read)
        {
            try { _library.Core.SetCompanionWholeBook(_bookId, false); } catch { }
            if (wasWhole)
            {
                if (_companionBusy) CancelCompanionTurn();
                foreach (var m in _companionMessages)
                {
                    if (!m.IsUser && !m.IsError && !m.IsIncomplete && IsWholeScope(m.Scope))
                        m.CollapsedWhole = true;
                }
            }
            RefreshCompanionCoverageSummary();
        }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void ConfirmCompanionLegacyReadUpTo()
    {
        if (_companionCoverageSummary?.LegacyBreakpoint is not { } bp) return;
        try
        {
            ApplyCompanionCoverageSummary(_library.Core.ConfirmReadUpTo(_bookId, bp, CompanionUiLang()));
        }
        catch { }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void SetCompanionReadCoverage(TextSpan[] spans)
    {
        if (_companionBusy) CancelCompanionTurn();
        DiscardPendingReadSpans();
        try
        {
            ApplyCompanionCoverageSummary(_library.Core.SetReadCoverage(_bookId, spans, CompanionUiLang()));
        }
        catch { }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void ClearCompanionReadCoverage()
    {
        if (_companionBusy) CancelCompanionTurn();
        DiscardPendingReadSpans();
        try
        {
            ApplyCompanionCoverageSummary(_library.Core.ClearReadCoverage(_bookId, CompanionUiLang()));
        }
        catch { }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void MergeCompanionCoverageBranches(string mode, string? preferredGeneration = null)
    {
        if (_companionBusy) CancelCompanionTurn();
        DiscardPendingReadSpans();
        try
        {
            ApplyCompanionCoverageSummary(_library.Core.MergeReadCoverageBranches(_bookId, mode, preferredGeneration, CompanionUiLang()));
        }
        catch { }
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void ReplayCompanionSourceAudio(CompanionClient.CompanionSource src)
    {
        if (IsExternalCompanionSource(src)) return;
        JumpToCompanionSourceItem(src);
        StartListenFromSentence((int)src.Sentence);
    }

    private void CancelCompanionTurn()
    {
        _companionActiveAttemptId = null;
        if (_companionActiveTurnId is string tid)
        {
            _companionActiveTurnId = null;
            try { _library.Core.CompanionCancelTurn(tid); } catch { }
        }
        try { _companionTurnCts?.Cancel(); } catch { }
        if (_companionScope == CompanionClient.CompanionUserScope.WholeOnce)
        {
            bool persistent = false;
            try { persistent = _library.Core.CompanionWholeBook(_bookId); } catch { }
            _companionScope = persistent ? CompanionClient.CompanionUserScope.Whole : CompanionClient.CompanionUserScope.Read;
        }
    }

    private void PreviewOrJumpCompanionSource(CompanionClient.CompanionSource src)
    {
        if (IsExternalCompanionSource(src) || !string.IsNullOrWhiteSpace(src.Snippet))
        {
            _companionPreviewSource = src;
            if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
        }
        else
        {
            JumpToCompanionSourceItem(src);
        }
    }

    private void JumpToCompanionSourceItem(CompanionClient.CompanionSource src)
    {
        if (IsExternalCompanionSource(src)) return;
        JumpToCompanionSource(src.Section, src.Sentence, src.ToTextSpan());
    }

    private sealed record CompanionSlashCmd(
        string Name,
        string Title,
        string Subtitle,
        string Icon,
        string[] Keywords,
        bool TakesArg = false,
        string? ArgHint = null,
        string? CustomPrompt = null);

    private static readonly CompanionSlashCmd[] BuiltInAskSlashCommands =
    [
        new("recap", "回顾前情", "梳理目前为止发生了什么", "clock-history", ["前情", "回顾", "剧情", "摘要", "summary"], TakesArg: true, ArgHint: "话题"),
        new("chapter", "总结本章", "概括当前章节的主要内容", "doc-lines", ["本章", "章节", "总结", "这一章"], TakesArg: true, ArgHint: "重点"),
        new("characters", "人物关系", "梳理已出场人物与关系", "people", ["人物", "角色", "关系", "谁", "cast"], TakesArg: true, ArgHint: "人物名"),
        new("explain", "解释含义", "解读选中句子或当前段落", "doc-search", ["解释", "解析", "意思", "含义"], TakesArg: true, ArgHint: "词句"),
        new("quote", "挑出金句", "从已读内容里找值得回味的话", "text-quote", ["金句", "摘录", "名句", "句子"], TakesArg: true, ArgHint: "主题"),
        new("quiz", "考考我", "根据已读内容出两道思考题", "feedback", ["考考我", "测验", "提问", "思考"], TakesArg: true, ArgHint: "范围"),
        new("notes", "我的想法", "检索并梳理我在本书写过的想法与划线", "notes-edit", ["想法", "笔记", "批注", "划线", "notes", "thoughts", "annotations"], TakesArg: true, ArgHint: "主题"),
    ];

    private static readonly CompanionSlashCmd[] BuiltInControlSlashCommands =
    [
        new("read", "仅限已读", "切回不剧透模式", "eye-slash", ["已读", "不剧透", "防剧透"], TakesArg: true),
        new("whole", "全书范围", "检索整本书（可能剧透）", "book-open", ["全书", "剧透", "整本"], TakesArg: true),
        new("model", "切换模型", "打开模型与服务商选择", "sparkle", ["模型", "服务商", "切换", "provider"]),
        new("clear", "清空对话", "清除当前这本书的对话记录", "trash", ["清空", "新对话", "清除", "重置"]),
        new("settings", "书伴设置", "配置服务商与 API 密钥", "gear", ["设置", "配置", "key", "api"]),
    ];

    private CompanionSlashCmd[] GetAllCompanionSlashCommands()
    {
        var customItems = CompanionPromptsHelper.GetItems(_library.Prefs);
        var list = new List<CompanionSlashCmd>(BuiltInAskSlashCommands.Length + customItems.Count + BuiltInControlSlashCommands.Length);
        list.AddRange(BuiltInAskSlashCommands);
        foreach (var item in customItems)
        {
            string oneLine = item.Prompt.Replace("\r\n", " ").Replace('\n', ' ').Trim();
            string preview = oneLine.Length > 48 ? oneLine[..48] + "…" : oneLine;
            bool hasTitle = !string.IsNullOrWhiteSpace(item.Title);
            list.Add(new CompanionSlashCmd(
                item.Command,
                item.DisplayTitle,
                hasTitle ? preview : "常用提问",
                "bubble-lines",
                ["常用", "自定义", "custom", "prompt", item.DisplayTitle, preview],
                TakesArg: true,
                CustomPrompt: item.Prompt));
        }
        list.AddRange(BuiltInControlSlashCommands);
        return list.ToArray();
    }

    // ---------- 左侧停靠栏：目录 / 书签 / 搜索 ----------
    private void RenderLeftPane()
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        LeftPaneTabsBar.Children.Clear();
        var leftTabItems = IsChapterSummarySupported()
            ? new (string Id, string Label)[] { ("toc", "目录"), ("summaries", "摘要"), ("bookmarks", "书签"), ("search", "搜索") }
            : new (string Id, string Label)[] { ("toc", "目录"), ("bookmarks", "书签"), ("search", "搜索") };
        if (_leftPaneTab == "summaries" && !IsChapterSummarySupported())
            _leftPaneTab = "toc";
        var leftSeg = YYChrome.MakeSegmentedBar(
            leftTabItems,
            _leftPaneTab,
            cap =>
            {
                _leftPaneTab = cap;
                if (!_isSecondarySplitPane)
                {
                    _library.Prefs.ReaderLeftPaneTab = cap;
                    _library.SavePrefs();
                }
                RenderLeftPane();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        LeftPaneTabsBar.Children.Add(leftSeg);

        LeftPaneBody.Children.Clear();
        ResetTocProgressHeaderRefs();
        _leftSearchBox = null;
        _searchResultsHost = null;
        _selectSearchHit = null;
        switch (_leftPaneTab)
        {
            case "summaries":
                LeftPaneBody.Children.Add(BuildChapterSummariesPane(dark));
                break;
            case "bookmarks":
                LeftPaneBody.Children.Add(BuildBookmarksPane(dark));
                break;
            case "search":
                LeftPaneBody.Children.Add(BuildSearchPane(dark));
                break;
            default:
                LeftPaneBody.Children.Add(BuildTocPane(dark));
                break;
        }
        UiTypography.ApplyTree(LeftPaneTabsBar);
        UiTypography.ApplyTree(LeftPaneBody);
    }

    private Grid BuildTocPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var progressHeader = BuildTocProgressHeader(dark);

        var filterBox = YYChrome.MakeSearchBox("筛选章节…", _tocFilterQuery, height: 30, fontSize: 12);
        filterBox.Margin = new Thickness(10, 0, 10, 8);
        filterBox.Padding = new Thickness(9, 0, 4, 0);
        var listStack = new StackPanel { Spacing = 2, Padding = new Thickness(8, 2, 8, 24) };
        _tocListStack = listStack;
        _tocFilterTimer?.Stop();

        void PopulateToc(string q)
        {
            listStack.Children.Clear();
            Button? activeBtn = null;
            var items = _detail.Toc;
            if (items.Length == 0)
            {
                for (uint i = 0; i < _detail.Sections.Length; i++)
                {
                    string title = _detail.Sections[i].Title ?? L10n.T($"第 {i + 1} 节");
                    if (!string.IsNullOrWhiteSpace(q) && !title.Contains(q, StringComparison.OrdinalIgnoreCase)) continue;
                    var b = AddTocButton(listStack, title, 0, i, null, -1, i == _currentSection, p, tc);
                    if (i == _currentSection && activeBtn is null) activeBtn = b;
                }
            }
            else
            {
                int activeIdx = ResolveCurrentTocIndex();
                for (int idx = 0; idx < items.Length; idx++)
                {
                    var item = items[idx];
                    if (!string.IsNullOrWhiteSpace(q) && !item.Title.Contains(q, StringComparison.OrdinalIgnoreCase)) continue;
                    bool isCur = activeIdx >= 0 ? idx == activeIdx : item.Section == _currentSection;
                    var b = AddTocButton(listStack, item.Title, item.Depth, item.Section, item.Anchor, idx, isCur, p, tc);
                    if (isCur && activeBtn is null) activeBtn = b;
                }
            }

            BringTocButtonIntoView(activeBtn, whenLoaded: true);
        }

        filterBox.TextChanged += (_, _) =>
        {
            _tocFilterQuery = filterBox.Text ?? "";
            if (string.IsNullOrEmpty(_tocFilterQuery))
            {
                _tocFilterTimer?.Stop();
                PopulateToc(_tocFilterQuery);
                return;
            }
            _tocFilterTimer?.Stop();
            _tocFilterTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(100) };
            _tocFilterTimer.Tick += (_, _) =>
            {
                _tocFilterTimer.Stop();
                if (_disposed) return;
                PopulateToc(_tocFilterQuery);
            };
            _tocFilterTimer.Start();
        };
        PopulateToc(_tocFilterQuery);

        var scroller = new ScrollViewer
        {
            Content = listStack,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Margin = new Thickness(0, 0, 0, 4),
        };
        Grid.SetRow(progressHeader, 0);
        Grid.SetRow(filterBox, 1);
        Grid.SetRow(scroller, 2);
        g.Children.Add(progressHeader);
        g.Children.Add(filterBox);
        g.Children.Add(scroller);
        return g;
    }

    private int? _pinnedTocIndex;
    private int? _pendingPinnedTocIndex;
    private (uint Section, int Page)? _pinnedTocOrigin;

    private int ResolveCurrentTocIndex()
    {
        var items = _detail.Toc;
        if (items.Length == 0) return -1;
        if (_pinnedTocIndex is int pinned && pinned >= 0 && pinned < items.Length)
            return pinned;
        int curSent = Math.Max(0, _currentSentence);
        int match = -1;
        int firstInSection = -1;
        for (int i = 0; i < items.Length; i++)
        {
            var item = items[i];
            if (item.Section < _currentSection)
            {
                match = i;
            }
            else if (item.Section == _currentSection)
            {
                if (firstInSection < 0) firstInSection = i;
                if (item.Sentence is null || item.Sentence.Value <= (uint)curSent)
                    match = i;
            }
        }
        return match >= 0 ? match : firstInSection;
    }

    private void SyncPinnedTocOnLocationChanged()
    {
        if (_pendingPinnedTocIndex is int pending)
        {
            _pinnedTocIndex = pending;
            _pinnedTocOrigin = (_currentSection, _currentPage);
            _pendingPinnedTocIndex = null;
        }
        else if (_pinnedTocOrigin is { } origin && (origin.Section != _currentSection || origin.Page != _currentPage))
        {
            _pinnedTocIndex = null;
            _pinnedTocOrigin = null;
        }
    }

    private sealed class TocRowState
    {
        public required uint Section { get; init; }
        public required string? Anchor { get; init; }
        public int TocIndex { get; init; } = -1;
        public bool IsCurrent { get; set; }
    }

    private Button AddTocButton(StackPanel host, string title, ushort depth, uint section, string? anchor, int tocIndex, bool isCur, YYPalette p, YYTintColors tc)
    {
        var rowHost = new Grid();
        rowHost.Children.Add(L10n.Skip(new TextBlock
        {
            Text = title,
            FontSize = 12.5,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        }));

        var btn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(12 + Math.Min(3, (int)depth) * 14, 7, 10, 7),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = rowHost,
            Tag = new TocRowState { Section = section, Anchor = anchor, TocIndex = tocIndex, IsCurrent = isCur },
        };
        ApplyTocButtonStyle(btn, isCur, p, tc);
        btn.Click += async (_, _) =>
        {
            PushHistoryPoint();
            RecordReturnOrigin();
            if (tocIndex >= 0)
            {
                _pinnedTocIndex = tocIndex;
                _pendingPinnedTocIndex = tocIndex;
                _pinnedTocOrigin = null;
                UpdateTocCurrentHighlight();
            }
            await JumpToTocAsync(section, anchor);
        };
        host.Children.Add(btn);
        return btn;
    }

    private static void ApplyTocButtonStyle(Button btn, bool isCur, YYPalette p, YYTintColors tc)
    {
        btn.Background = isCur ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);
        if (btn.Content is not Grid rowHost) return;

        Border? bar = null;
        TextBlock? title = null;
        foreach (var child in rowHost.Children)
        {
            if (child is Border b) bar = b;
            else if (child is TextBlock t) title = t;
        }

        if (title is not null)
        {
            title.FontWeight = isCur ? FontWeights.SemiBold : FontWeights.Normal;
            title.Foreground = ThemeHelper.Brush(isCur ? tc.Accent : p.T1);
        }

        if (isCur)
        {
            if (bar is null)
            {
                bar = new Border
                {
                    Width = 3,
                    Height = 14,
                    CornerRadius = new CornerRadius(1.5),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(-8, 0, 0, 0),
                };
                rowHost.Children.Insert(0, bar);
            }
            bar.Background = ThemeHelper.Brush(tc.Accent);
        }
        else if (bar is not null)
        {
            rowHost.Children.Remove(bar);
        }
    }

    private static void BringTocButtonIntoView(Button? btn, bool whenLoaded = false)
    {
        if (btn is null) return;
        void Go()
        {
            try
            {
                btn.StartBringIntoView(new BringIntoViewOptions
                {
                    AnimationDesired = false,
                    VerticalAlignmentRatio = 0.35,
                });
            }
            catch { }
        }
        if (whenLoaded)
            btn.Loaded += (_, _) => Go();
        else
            Go();
    }

    /// <summary>
    /// Moves the current-chapter mark without tearing down the TOC tree. Building a Button
    /// per chapter on every jump was the main UI hitch on long tables of contents.
    /// </summary>
    private void UpdateTocCurrentHighlight()
    {
        if (_tocListStack is null || _tocListStack.Parent is null)
        {
            RenderLeftPane();
            return;
        }

        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        int activeIdx = ResolveCurrentTocIndex();
        Button? firstCurrent = null;
        foreach (var child in _tocListStack.Children)
        {
            if (child is not Button btn || btn.Tag is not TocRowState state) continue;
            bool isCur = state.TocIndex >= 0 ? state.TocIndex == activeIdx : state.Section == _currentSection;
            if (state.IsCurrent != isCur)
            {
                state.IsCurrent = isCur;
                ApplyTocButtonStyle(btn, isCur, p, tc);
            }
            if (isCur && firstCurrent is null) firstCurrent = btn;
        }
        BringTocButtonIntoView(firstCurrent);
        UpdateTocProgressHeader();
    }

    private Grid BuildBookmarksPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var addBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Margin = new Thickness(10, 0, 10, 8),
            Content = L10n.T("+ 添加当前页书签 (Ctrl+D)"),
        };
        addBtn.Click += (_, _) => ToggleBookmarkAtCurrentPosition();
        Grid.SetRow(addBtn, 0);
        g.Children.Add(addBtn);

        var stack = new StackPanel { Spacing = 6, Padding = new Thickness(10, 0, 10, 16) };
        var bms = _library.GetBookmarks(_bookId);
        if (bms.Count == 0)
        {
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T("暂无书签，按 Ctrl+D 随时记录当前位置。"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(4, 16, 4, 0),
            });
        }
        else
        {
            foreach (var bm in bms.OrderByDescending(b => b.At))
            {
                var card = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(10, 8, 10, 8),
                };
                var inner = new StackPanel { Spacing = 4 };
                var topRow = new Grid();
                topRow.Children.Add(new TextBlock
                {
                    Text = L10n.T($"第 {bm.Section + 1} 节"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var delBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = "×",
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Padding = new Thickness(4, 0, 4, 0),
                    MinHeight = 20,
                };
                string bmId = bm.Id;
                delBtn.Click += (_, _) =>
                {
                    _library.DeleteBookmark(_bookId, bmId);
                    RenderLeftPane();
                    ShowReaderAlert("已移除此处书签", "撤销", () =>
                    {
                        try { _library.RestoreBookmark(_bookId, bmId); } catch { }
                        RenderLeftPane();
                    });
                };
                topRow.Children.Add(delBtn);

                inner.Children.Add(topRow);
                inner.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = bm.Text,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 3,
                    TextWrapping = TextWrapping.Wrap,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                card.Child = inner;
                uint sCap = bm.Section;
                int sentCap = (int)bm.Sentence;
                card.PointerPressed += (_, e) =>
                {
                    if (e.GetCurrentPoint(card).Properties.IsLeftButtonPressed)
                        JumpTo(sCap, sentCap);
                };
                stack.Children.Add(card);
            }
        }

        var scroller = new ScrollViewer { Content = stack };
        Grid.SetRow(scroller, 1);
        g.Children.Add(scroller);
        return g;
    }

    private void ToggleBookmarkAtCurrentPosition()
    {
        uint sent = (uint)CurrentReadingSentence();
        var existing = _library.GetBookmarks(_bookId).FirstOrDefault(b => b.Section == _currentSection && Math.Abs((int)b.Sentence - (int)sent) <= 2);
        if (existing is not null)
        {
            string bmId = existing.Id;
            _library.DeleteBookmark(_bookId, bmId);
            ShowReaderAlert("已移除此处书签", "撤销", () =>
            {
                try { _library.RestoreBookmark(_bookId, bmId); } catch { }
                if (_leftPaneOpen && _leftPaneTab == "bookmarks") RenderLeftPane();
            });
        }
        else
        {
            _library.AddBookmark(_bookId, _currentSection, sent);
            ShowReaderAlert("已添加书签");
        }
        if (_leftPaneOpen && _leftPaneTab == "bookmarks") RenderLeftPane();
    }

    private Grid BuildSearchPane(bool dark)
    {
        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var box = YYChrome.MakeSearchBox("搜索本书全文，Enter 查找…", _inBookSearchQuery, height: 30, fontSize: 12, onCleared: () => _ = RunInBookSearchAsync(""));
        box.Margin = new Thickness(10, 0, 10, 6);
        box.Padding = new Thickness(9, 0, 4, 0);
        box.KeyDown += async (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                e.Handled = true;
                await RunInBookSearchAsync(box.Text ?? "");
            }
        };
        _leftSearchBox = box;
        Grid.SetRow(box, 0);
        g.Children.Add(box);

        _searchResultsHost = new Border { Child = BuildSearchResults(dark) };
        Grid.SetRow(_searchResultsHost, 1);
        g.Children.Add(_searchResultsHost);
        return g;
    }

    private UIElement BuildSearchResults(bool dark)
    {
        _selectSearchHit = null;
        if (_searching)
            return new ProgressRing { IsActive = true, Width = 20, Height = 20, VerticalAlignment = VerticalAlignment.Top };

        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Prev / Next F3 bar
        var navBar = new Grid { Padding = new Thickness(10, 0, 10, 6), ColumnSpacing = 8 };
        navBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        navBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var navText = new TextBlock
        {
            Text = _searchHits.Count > 0
                ? L10n.T($"{_activeSearchHitIdx + 1} / {_searchHits.Count} 处匹配")
                : (string.IsNullOrWhiteSpace(_inBookSearchQuery) ? L10n.T("支持 F3 / Shift+F3 切换") : L10n.T("未找到匹配项")),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        Grid.SetColumn(navText, 0);
        navBar.Children.Add(navText);
        var stepBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right };
        Grid.SetColumn(stepBtns, 1);
        var prevBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Content = "↑", Padding = new Thickness(6, 0, 6, 0), MinHeight = 22 };
        prevBtn.Click += (_, _) => StepSearchHit(forward: false);
        var nextBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Content = "↓", Padding = new Thickness(6, 0, 6, 0), MinHeight = 22 };
        nextBtn.Click += (_, _) => StepSearchHit(forward: true);
        stepBtns.Children.Add(prevBtn);
        stepBtns.Children.Add(nextBtn);
        navBar.Children.Add(stepBtns);
        g.Children.Add(navBar);

        var stack = new StackPanel { Spacing = 6, Padding = new Thickness(10, 0, 10, 16) };
        var cardFill = ThemeHelper.Brush(p.Card);
        var cardLine = ThemeHelper.Brush(p.Line);
        var activeFill = ThemeHelper.Brush(tc.Soft);
        var activeLine = ThemeHelper.Brush(tc.Accent);
        for (int i = 0; i < Math.Min(_searchHits.Count, 120); i++)
        {
            var hit = _searchHits[i];
            int idxCap = i;
            bool isActive = i == _activeSearchHitIdx;
            var card = new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = isActive ? activeFill : cardFill,
                BorderBrush = isActive ? activeLine : cardLine,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 7, 10, 7),
                Child = L10n.Skip(new TextBlock
                {
                    Text = $"{hit.Before}{hit.Matched}…",
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 3,
                    TextWrapping = TextWrapping.Wrap,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }),
            };
            card.PointerPressed += (_, e) =>
            {
                if (e.GetCurrentPoint(card).Properties.IsLeftButtonPressed)
                    JumpToSearchHit(idxCap);
            };
            stack.Children.Add(card);
        }

        int selected = _activeSearchHitIdx;
        _selectSearchHit = index =>
        {
            if (selected >= 0 && selected < stack.Children.Count && stack.Children[selected] is Border previous)
            {
                previous.Background = cardFill;
                previous.BorderBrush = cardLine;
            }
            if (index < stack.Children.Count && stack.Children[index] is Border current)
            {
                current.Background = activeFill;
                current.BorderBrush = activeLine;
                current.StartBringIntoView();
            }
            selected = index;
            navText.Text = L10n.T($"{index + 1} / {_searchHits.Count} 处匹配");
        };

        var scroller = new ScrollViewer { Content = stack };
        Grid.SetRow(scroller, 1);
        g.Children.Add(scroller);
        return g;
    }

    private void FocusLeftSearchBox()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _leftSearchBox?.Focus(FocusState.Programmatic);
            _leftSearchBox?.SelectAll();
        });
    }

    private void RefreshSearchResults()
    {
        if (_leftPaneOpen && _leftPaneTab == "search" && _searchResultsHost is not null)
        {
            bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            _searchResultsHost.Child = BuildSearchResults(dark);
            UiTypography.ApplyTree(_searchResultsHost);
        }
    }

    private async Task RunInBookSearchAsync(string query)
    {
        query = query.Trim();
        int generation = ++_searchGeneration;
        long navigation = _sectionNavigation;
        _inBookSearchQuery = query;
        _searchHits = [];
        _activeSearchHitIdx = -1;
        _pendingSearchHighlight = null;
        _searching = query.Length > 0;
        if (_searching)
        {
            RefreshSearchResults();
            IReadOnlyList<SearchHit> hits;
            try { hits = await Task.Run(() => _library.SearchBook(_bookId, query)); }
            catch { hits = []; }
            if (_disposed || generation != _searchGeneration) return;
            _searching = false;
            _searchHits = hits;
            if (hits.Count > 0 && navigation == _sectionNavigation && _leftPaneOpen
                && _leftPaneTab == "search" && _leftSearchBox?.Text.Trim() == query)
            {
                JumpToSearchHit(0);
                RefreshSearchResults();
                return;
            }
        }
        if (_pager.IsInitialized) _ = _pager.Current.SetHitsAsync(null);
        RefreshSearchResults();
    }

    private void StepSearchHit(bool forward)
    {
        if (_searchHits.Count == 0) return;
        int next = forward
            ? (_activeSearchHitIdx + 1) % _searchHits.Count
            : (_activeSearchHitIdx <= 0 ? _searchHits.Count - 1 : _activeSearchHitIdx - 1);
        JumpToSearchHit(next);
    }

    private void JumpToSearchHit(int index)
    {
        if (index < 0 || index >= _searchHits.Count) return;
        _activeSearchHitIdx = index;
        var hit = _searchHits[index];
        _pendingSearchHighlight = _inBookSearchQuery;
        JumpTo(hit.Section, (int)hit.Sentence);
        if (hit.Section == _currentSection && _pager.IsInitialized)
            _ = _pager.Current.SetHitsAsync(_inBookSearchQuery, (int)hit.Sentence, (int)hit.Nth);
        // When paired with a human audiobook, seek to the exact matched word offset (parity with Apple ReaderNotes.swift)
        if (_audio.IsUsingPairedRecording && !string.IsNullOrEmpty(_pairedAudioBookId))
        {
            try
            {
                uint charAt = 0;
                var sents = _library.GetSentences(_bookId, hit.Section);
                if (hit.Sentence < sents.Count && !string.IsNullOrEmpty(_inBookSearchQuery))
                {
                    int pos = sents[(int)hit.Sentence].IndexOf(_inBookSearchQuery, StringComparison.OrdinalIgnoreCase);
                    if (pos >= 0) charAt = (uint)pos;
                }
                double? wordSec = _library.Core.AudiobookWordTime(_pairedAudioBookId, hit.Section, hit.Sentence, charAt);
                if (wordSec is double sec && sec >= 0)
                    _audio.SeekRecordingTo(sec);
            }
            catch { }
        }
        if (_leftPaneOpen && _leftPaneTab == "search") _selectSearchHit?.Invoke(index);
    }

    private void ShowCompanionFlyout(Flyout flyout, FrameworkElement anchor, bool rerenderOnCloseIfNeeded = false)
    {
        if (IsCompanionFloatingActive)
            flyout.ShouldConstrainToRootBounds = false;
        if (rerenderOnCloseIfNeeded)
            _pendingCompanionRerender = true;
        bool counted = false;
        flyout.Closed += (_, _) =>
        {
            if (counted)
            {
                counted = false;
                _openCompanionFlyoutCount = Math.Max(0, _openCompanionFlyoutCount - 1);
            }
            if (_openCompanionFlyoutCount == 0 && _pendingCompanionRerender)
            {
                _pendingCompanionRerender = false;
                if (!_disposed && _rightPaneOpen && _rightPaneTab == "companion")
                    RenderRightPane();
            }
        };
        try
        {
            _openCompanionFlyoutCount++;
            counted = true;
            UiTypography.ApplyFlyout(flyout);
            flyout.ShowAt(anchor);
        }
        catch
        {
            if (counted)
            {
                counted = false;
                _openCompanionFlyoutCount = Math.Max(0, _openCompanionFlyoutCount - 1);
            }
            throw;
        }
    }

    // ---------- 右侧停靠栏：本书笔记 / AI 书伴 / 演播 ----------
    private void RenderRightPane()
    {
        _pendingCompanionRerender = false;
        if (_rightPaneTab != "notes")
            ClearNotesPaneSelection(rerender: false);
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());

        if (IsCompanionFloatingActive)
        {
            RightPaneBody.Children.Clear();
            CompanionFloatBody.Children.Clear();
            var win = EnsureCompanionFloatingWindow();
            win.BodyHost.Children.Clear();
            win.BodyHost.Children.Add(BuildCompanionPane(dark));
            L10n.ApplyTree(win.BodyHost);
            UiTypography.ApplyTree(win.BodyHost);
            return;
        }

        CompanionFloatBody.Children.Clear();
        _companionWindow?.BodyHost.Children.Clear();
        RightPaneBody.Children.Clear();
        switch (_rightPaneTab)
        {
            case "companion":
                RightPaneBody.Children.Add(BuildCompanionPane(dark));
                break;
            case "cast":
                RightPaneBody.Children.Add(BuildCastPane(dark));
                break;
            default:
                RightPaneBody.Children.Add(BuildBookNotesPane(dark));
                break;
        }
        UiTypography.ApplyTree(RightPaneBody);
    }

    private MenuFlyout BuildCopyFlyout(Mark mark, bool dismissAfter = false, string? chapterTitle = null) =>
        FluentNoteUI.BuildCopyFlyout(mark.Text, mark.Note, (text, toast) =>
        {
            CopyTextToClipboard(text, toast);
            if (dismissAfter) DismissOverlays();
        }, _detail.Summary.Title, mark.Section, chapterTitle);

    private static bool IsNotesPaneCtrlOrShiftPressed(out bool shift)
    {
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        return ctrl || shift;
    }

    private void ClearNotesPaneNotice()
    {
        _notesPaneNoticeTimer?.Stop();
        _notesPaneNoticeTimer = null;
        _notesPaneNoticeText = null;
        _notesPaneNoticeUndo = null;
    }

    private void ShowNotesPaneNotice(string text, Action? undo = null)
    {
        _notesPaneNoticeTimer?.Stop();
        _notesPaneNoticeText = text;
        if (undo is not null)
        {
            bool fired = false;
            Action? wrapped = null;
            wrapped = () =>
            {
                if (fired) return;
                fired = true;
                if (ReferenceEquals(_lastMarkUndoAction, wrapped))
                    _lastMarkUndoAction = null;
                ClearNotesPaneNotice();
                undo();
            };
            _notesPaneNoticeUndo = wrapped;
            _lastMarkUndoAction = wrapped;
        }
        else
        {
            _notesPaneNoticeUndo = null;
        }

        if (_rightPaneOpen && _rightPaneTab == "notes")
            RefreshMarkViews();

        double seconds = undo is not null ? 6.5 : 2.6;
        _notesPaneNoticeTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(seconds) };
        _notesPaneNoticeTimer.Tick += (_, _) =>
        {
            ClearNotesPaneNotice();
            if (!_disposed && _rightPaneOpen && _rightPaneTab == "notes")
                RefreshMarkViews();
        };
        _notesPaneNoticeTimer.Start();
    }

    private void ClearNotesPaneSelection(bool rerender = true, bool clearNotice = false)
    {
        _notesPaneSelecting = false;
        _notesPaneSelectedIds.Clear();
        _notesPaneAnchorId = null;
        if (clearNotice || _rightPaneTab != "notes")
            ClearNotesPaneNotice();
        if (rerender && _rightPaneOpen && _rightPaneTab == "notes")
            RefreshMarkViews();
    }

    private void ToggleNotesPaneSelection(string markId, bool extendRange)
    {
        ClearNotesPaneNotice();
        _notesPaneSelecting = true;
        if (extendRange && !string.IsNullOrEmpty(_notesPaneAnchorId))
        {
            int a = _notesPaneVisibleEntries.FindIndex(e => string.Equals(e.Mark.Id, _notesPaneAnchorId, StringComparison.Ordinal));
            int b = _notesPaneVisibleEntries.FindIndex(e => string.Equals(e.Mark.Id, markId, StringComparison.Ordinal));
            if (a >= 0 && b >= 0)
            {
                int lo = Math.Min(a, b);
                int hi = Math.Max(a, b);
                for (int i = lo; i <= hi; i++)
                    _notesPaneSelectedIds.Add(_notesPaneVisibleEntries[i].Mark.Id);
                RefreshMarkViews();
                return;
            }
        }
        if (!_notesPaneSelectedIds.Add(markId))
            _notesPaneSelectedIds.Remove(markId);
        _notesPaneAnchorId = markId;
        RefreshMarkViews();
    }

    private void ToggleNotesPaneGroupSelection(IEnumerable<string> markIds)
    {
        var list = markIds.ToList();
        if (list.Count == 0) return;
        ClearNotesPaneNotice();
        _notesPaneSelecting = true;
        bool allSelected = list.All(id => _notesPaneSelectedIds.Contains(id));
        if (allSelected)
        {
            foreach (var id in list) _notesPaneSelectedIds.Remove(id);
        }
        else
        {
            foreach (var id in list) _notesPaneSelectedIds.Add(id);
        }
        RefreshMarkViews();
    }

    private void ToggleSelectAllNotesPane()
    {
        ToggleNotesPaneGroupSelection(_notesPaneVisibleEntries.Select(e => e.Mark.Id));
    }

    private List<IndexedMark> GetNotesPaneSelectedEntries() =>
        _notesPaneVisibleEntries.Where(e => _notesPaneSelectedIds.Contains(e.Mark.Id)).ToList();

    private void ApplyNotesPaneBatchStyle(MarkStyle style)
    {
        var picked = GetNotesPaneSelectedEntries();
        if (picked.Count == 0) return;
        var previous = picked.Select(e => (e.Mark.Id, e.Mark.Style)).ToList();
        var refs = picked.Select(e => new MarkRef(_bookId, e.Mark.Id)).ToArray();
        string styleName = FluentNoteUI.MarkStyleLabel(style);
        try
        {
            _library.SetMarksStyle(refs, style);
            ClearNotesPaneSelection(rerender: false);
            DismissOverlays();
            ShowNotesPaneNotice(
                L10n.Tr($"已将 {picked.Count} 条改为「{styleName}」", $"Changed {picked.Count} notes to {styleName}"),
                undo: () =>
                {
                    try
                    {
                        foreach (var grp in previous.GroupBy(x => x.Style))
                            _library.SetMarksStyle(grp.Select(x => new MarkRef(_bookId, x.Id)), grp.Key);
                        ShowNotesPaneNotice(L10n.T("已撤销样式更改"));
                    }
                    catch { }
                });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
        }
    }

    private async Task ConfirmAndDeleteNotesPaneSelectionAsync()
    {
        var picked = GetNotesPaneSelectedEntries();
        if (picked.Count == 0) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        int thoughts = picked.Count(e => !string.IsNullOrWhiteSpace(e.Mark.Note));
        bool confirmed = await FluentNoteUI.ShowBatchDeleteConfirmAsync(
            RootGrid.XamlRoot,
            dark,
            _library.Prefs.Tint,
            picked.Count,
            thoughts);
        if (!confirmed) return;

        var refs = picked.Select(e => new MarkRef(_bookId, e.Mark.Id)).ToArray();
        try
        {
            _library.DeleteMarks(refs);
            ClearNotesPaneSelection(rerender: false);
            DismissOverlays();
            ShowNotesPaneNotice(
                L10n.Tr($"已删除 {refs.Length} 条标注", $"Deleted {refs.Length} notes"),
                undo: () =>
                {
                    try
                    {
                        _library.RestoreMarks(refs);
                        ShowNotesPaneNotice(L10n.Tr($"已恢复 {refs.Length} 条标注", $"Restored {refs.Length} notes"));
                    }
                    catch { }
                });
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "删除失败，请重试"));
        }
    }

    private Grid BuildBookNotesPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var root = new Grid { Background = ThemeHelper.Brush(p.Bg) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var listStack = new StackPanel { Spacing = 10, Padding = new Thickness(12, 10, 12, 18) };
        var filterRowHost = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        var bottomBarHost = new Grid { Visibility = Visibility.Collapsed };
        var countLabel = new TextBlock
        {
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var topRightActions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var selectAllTopBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            FontSize = 11,
            Foreground = ThemeHelper.Brush(tc.Accent),
            MinHeight = 22,
            Padding = new Thickness(6, 0, 6, 0),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
        };
        selectAllTopBtn.Click += (_, _) => ToggleSelectAllNotesPane();

        var selectToggleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            FontSize = 11,
            Height = 24,
            MinHeight = 24,
            Padding = new Thickness(9, 0, 9, 0),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
        };
        topRightActions.Children.Add(selectAllTopBtn);
        topRightActions.Children.Add(selectToggleBtn);

        var searchBox = YYChrome.MakeSearchBox("筛选本书标注…", _notesPaneQuery, width: double.NaN);
        searchBox.HorizontalAlignment = HorizontalAlignment.Stretch;
        searchBox.Height = 30;
        searchBox.MinHeight = 30;

        void UpdateBottomSelectionBar()
        {
            var picked = GetNotesPaneSelectedEntries();
            int total = _notesPaneVisibleEntries.Count;
            bool allSelected = total > 0 && picked.Count == total;

            selectAllTopBtn.Visibility = _notesPaneSelecting && total > 0 ? Visibility.Visible : Visibility.Collapsed;
            selectAllTopBtn.Content = L10n.T(allSelected ? "取消全选" : "全选");

            selectToggleBtn.Visibility = (_notesPaneSelecting || total > 0) ? Visibility.Visible : Visibility.Collapsed;
            selectToggleBtn.Content = L10n.T(_notesPaneSelecting ? "完成" : "选择");
            selectToggleBtn.FontWeight = _notesPaneSelecting ? FontWeights.SemiBold : FontWeights.Normal;
            selectToggleBtn.Background = ThemeHelper.Brush(_notesPaneSelecting ? tc.AccentSoft : p.Card);
            selectToggleBtn.BorderBrush = ThemeHelper.Brush(_notesPaneSelecting ? tc.Accent : p.Line);
            selectToggleBtn.Foreground = ThemeHelper.Brush(_notesPaneSelecting ? tc.Accent : p.T1);

            bottomBarHost.Children.Clear();
            if (!_notesPaneSelecting)
            {
                if (!string.IsNullOrEmpty(_notesPaneNoticeText))
                {
                    bottomBarHost.Children.Add(FluentNoteUI.BuildMorphingUndoBar(
                        _notesPaneNoticeText,
                        L10n.T("撤销"),
                        _notesPaneNoticeUndo,
                        dark,
                        tc,
                        compact: true,
                        durationSeconds: 6.5));
                    bottomBarHost.Visibility = Visibility.Visible;
                }
                else
                {
                    bottomBarHost.Visibility = Visibility.Collapsed;
                }
                return;
            }

            // Prototype-exact compact single-row reader dock: [已选 N 条]  [换色] [删除 (N)]
            var dockRow = new Grid { ColumnSpacing = 8 };
            dockRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dockRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            dockRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = picked.Count > 0
                    ? L10n.Tr($"已选 {picked.Count} 条", $"{picked.Count} selected")
                    : L10n.T("点选笔记"),
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxLines = 1,
            }));

            var rightBtns = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Center,
            };

            var styleBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T("换色"),
                FontSize = 11.5,
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(9, 0, 9, 0),
                CornerRadius = new CornerRadius(6),
                IsEnabled = picked.Count > 0,
            };
            styleBtn.Flyout = FluentNoteUI.BuildBatchStylePickerFlyout(dark, _library.Prefs.Tint, ApplyNotesPaneBatchStyle);
            rightBtns.Children.Add(styleBtn);

            var delBp = ThemeHelper.ButtonPalette(_library.Prefs.Tint.Id, dark);
            var delBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(1),
                Background = ThemeHelper.Brush(picked.Count > 0 ? p.Card : p.Inset),
                BorderBrush = ThemeHelper.Brush(picked.Count > 0 ? delBp.DangerStroke : p.Line),
                Foreground = ThemeHelper.Brush(picked.Count > 0 ? delBp.DangerInk : p.T3),
                IsEnabled = picked.Count > 0,
                Content = L10n.Skip(new TextBlock
                {
                    Text = picked.Count == 0
                        ? L10n.T("删除")
                        : L10n.Tr($"删除 ({picked.Count})", $"Delete ({picked.Count})"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(picked.Count > 0 ? delBp.DangerInk : p.T3),
                }),
            };
            delBtn.Click += async (_, _) => await ConfirmAndDeleteNotesPaneSelectionAsync();
            rightBtns.Children.Add(delBtn);

            Grid.SetColumn(rightBtns, 1);
            dockRow.Children.Add(rightBtns);

            var dockWrap = new Border
            {
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0, 1, 0, 0),
                Background = ThemeHelper.Brush(p.Card),
                Padding = new Thickness(12, 8, 12, 8),
                Child = dockRow,
            };
            bottomBarHost.Children.Add(dockWrap);
            bottomBarHost.Visibility = Visibility.Visible;
            UiTypography.ApplyTree(bottomBarHost);
        }

        void RenderFilterChips()
        {
            filterRowHost.Children.Clear();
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
            foreach (var (key, label, st) in filters)
            {
                string capKey = key;
                bool active = _notesPaneFilter == key;
                var inner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                if (st is { } markSt)
                {
                    if (FluentNoteUI.IsLineMarkStyle(markSt))
                        inner.Children.Add(FluentNoteUI.BuildMarkStyleIndicator(markSt, tc));
                    else
                        inner.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse
                        {
                            Width = 7,
                            Height = 7,
                            Fill = ThemeHelper.Brush(FluentNoteUI.MarkStyleColor(markSt, tc)),
                            VerticalAlignment = VerticalAlignment.Center,
                        });
                }
                inner.Children.Add(new TextBlock
                {
                    Text = L10n.T(label),
                    FontSize = 11,
                    FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var activeBorder = dark
                    ? Color.FromArgb(46, 255, 255, 255)
                    : Color.FromArgb(28, 0, 0, 0);
                var pill = new Button
                {
                    Content = inner,
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(9, 0, 9, 0),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(active ? p.Card : p.Inset),
                    BorderBrush = active ? ThemeHelper.Brush(activeBorder) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(active ? 1 : 0),
                    UseSystemFocusVisuals = false,
                };
                pill.Click += (_, _) =>
                {
                    if (_notesPaneFilter == capKey) return;
                    _notesPaneFilter = capKey;
                    _notesPaneSelecting = false;
                    _notesPaneSelectedIds.Clear();
                    _notesPaneAnchorId = null;
                    RenderFilterChips();
                    PopulateBookNotesList();
                };
                filterRowHost.Children.Add(pill);
            }
            UiTypography.ApplyTree(filterRowHost);
        }

        void PopulateBookNotesList()
        {
            listStack.Children.Clear();
            var (styleFilter, noteFilter) = FluentNoteUI.ParseStyleFilter(_notesPaneFilter);
            string? query = string.IsNullOrWhiteSpace(_notesPaneQuery) ? null : _notesPaneQuery.Trim();

            MarkIndexPage page;
            try
            {
                page = _library.QueryMarkIndex(
                    query: query,
                    bookId: _bookId,
                    style: styleFilter,
                    noteFilter: noteFilter,
                    sort: MarkIndexSort.ReadingOrder,
                    limit: 0,
                    offset: 0);
            }
            catch
            {
                var fallback = _library.GetMarks(_bookId)
                    .OrderBy(m => m.Section)
                    .ThenBy(m => m.Start.Sentence)
                    .Select(m => new IndexedMark(_bookId, _detail.Summary.Title, _detail.Summary.Authors, null, m))
                    .ToArray();
                page = new MarkIndexPage(fallback, (uint)fallback.Length, fallback.Length > 0 ? 1u : 0u, (uint)fallback.Count(x => !string.IsNullOrWhiteSpace(x.Mark.Note)), false);
            }

            _notesPaneVisibleEntries = page.Items.ToList();
            var visibleIdSet = new HashSet<string>(_notesPaneVisibleEntries.Select(e => e.Mark.Id), StringComparer.Ordinal);
            _notesPaneSelectedIds.IntersectWith(visibleIdSet);
            UpdateBottomSelectionBar();

            bool isFiltered = !string.IsNullOrWhiteSpace(query) || _notesPaneFilter != "all";
            countLabel.Text = page.ThoughtCount > 0
                ? L10n.T($"{page.TotalCount} 条标注 · {page.ThoughtCount} 条想法")
                : L10n.T($"{page.TotalCount} 条标注");

            if (page.Items.Length == 0)
            {
                if (isFiltered)
                {
                    var emptyWrap = new StackPanel { Spacing = 8, Margin = new Thickness(4, 18, 4, 0) };
                    emptyWrap.Children.Add(new TextBlock
                    {
                        Text = L10n.T("未找到匹配的标注"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    var resetBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("清除筛选"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Padding = new Thickness(0),
                    };
                    resetBtn.Click += (_, _) =>
                    {
                        _notesPaneQuery = "";
                        _notesPaneFilter = "all";
                        _notesPaneSelecting = false;
                        _notesPaneSelectedIds.Clear();
                        _notesPaneAnchorId = null;
                        searchBox.Text = "";
                        RenderFilterChips();
                        PopulateBookNotesList();
                    };
                    emptyWrap.Children.Add(resetBtn);
                    listStack.Children.Add(emptyWrap);
                }
                else
                {
                    listStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T("暂无划线。选中文字后按 1–4 即可标注"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(4, 18, 4, 0),
                    });
                }
                UiTypography.ApplyTree(listStack);
                return;
            }

            // Group consecutively by real chapter title (or section/page fallback)
            var groups = new List<(string Label, bool HasCurrentSection, List<IndexedMark> Items)>();
            foreach (var entry in page.Items)
            {
                string label = FluentNoteUI.FormatLocationLabel(
                    entry.ChapterTitle,
                    _detail.Summary.Format,
                    entry.Mark.Section,
                    entry.Mark.Start.Sentence);
                bool isHere = entry.Mark.Section == _currentSection;
                if (groups.Count > 0 && string.Equals(groups[^1].Label, label, StringComparison.Ordinal))
                {
                    var prev = groups[^1];
                    prev.Items.Add(entry);
                    if (isHere && !prev.HasCurrentSection)
                        groups[^1] = (prev.Label, true, prev.Items);
                }
                else
                {
                    groups.Add((label, isHere, [entry]));
                }
            }

            for (int gi = 0; gi < groups.Count; gi++)
            {
                var (chapterLabel, hasHere, items) = groups[gi];
                var grpIds = items.Select(e => e.Mark.Id).ToList();
                int grpSel = _notesPaneSelecting ? grpIds.Count(id => _notesPaneSelectedIds.Contains(id)) : 0;
                bool grpAll = grpIds.Count > 0 && grpSel == grpIds.Count;
                bool grpPartial = grpSel > 0 && !grpAll;

                var chHead = new Grid { Margin = new Thickness(2, gi == 0 ? 0 : 8, 2, 0), ColumnSpacing = 6 };
                chHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                chHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var chLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
                if (_notesPaneSelecting)
                {
                    chLeft.Children.Add(FluentNoteUI.BuildSelectionIndicator(grpAll, grpPartial ? true : null, p, tc));
                }
                else if (hasHere)
                {
                    chLeft.Children.Add(new Microsoft.UI.Xaml.Shapes.Ellipse
                    {
                        Width = 6,
                        Height = 6,
                        Fill = ThemeHelper.Brush(tc.Accent),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                }
                var chTb = string.IsNullOrWhiteSpace(query)
                    ? new TextBlock
                    {
                        Text = chapterLabel,
                        FontSize = 11.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(hasHere ? tc.Accent : p.T2),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    }
                    : global::Yuyue.Shelf.QuickSearchDialog.BuildHighlightedBlock(chapterLabel, query, 11.5, FontWeights.SemiBold, hasHere ? tc.Accent : p.T2, tc.Accent);
                chTb.MaxLines = 1;
                L10n.Skip(chTb);
                chLeft.Children.Add(chTb);

                if (_notesPaneSelecting)
                {
                    var grpBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Padding = new Thickness(1, 2, 4, 2),
                        MinHeight = 22,
                        HorizontalAlignment = HorizontalAlignment.Left,
                        Content = chLeft,
                    };
                    ToolTipService.SetToolTip(grpBtn, L10n.T(grpAll ? "取消全选本组" : "全选本组"));
                    grpBtn.Click += (_, _) => ToggleNotesPaneGroupSelection(grpIds);
                    chHead.Children.Add(grpBtn);
                }
                else
                {
                    chHead.Children.Add(chLeft);
                }

                var chCount = L10n.Skip(new TextBlock
                {
                    Text = _notesPaneSelecting && grpSel > 0 ? $"{grpSel} / {items.Count}" : $"{items.Count}",
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(_notesPaneSelecting && grpSel > 0 ? p.T1 : p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(chCount, 1);
                chHead.Children.Add(chCount);
                listStack.Children.Add(chHead);

                foreach (var entry in items)
                {
                    var captured = entry.Mark;
                    var capturedChapter = entry.ChapterTitle;
                    bool isHere = captured.Section == _currentSection;
                    bool isSelected = _notesPaneSelecting && _notesPaneSelectedIds.Contains(captured.Id);

                    var card = new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        Background = ThemeHelper.Brush(isSelected ? tc.AccentSoft : p.Card),
                        BorderBrush = ThemeHelper.Brush(isSelected ? tc.Accent : p.Line),
                        BorderThickness = new Thickness(isSelected ? 1.5 : 1),
                    };
                    var cardStack = new StackPanel { Spacing = 0 };
                    var contentZone = new StackPanel { Spacing = 8, Padding = new Thickness(12, 10, 12, 10) };

                    var metaRow = new Grid { ColumnSpacing = 8 };
                    metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var metaLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
                    metaLeft.Children.Add(FluentNoteUI.BuildMarkStyleIndicator(captured.Style, tc));
                    if (captured.Heard)
                    {
                        var heardIcon = YYIcons.Make("headphones", 11, ThemeHelper.Brush(p.T3));
                        ToolTipService.SetToolTip(heardIcon, L10n.T("听书时标注"));
                        metaLeft.Children.Add(heardIcon);
                    }
                    if (_detail.Summary.Format == BookFormat.Pdf)
                    {
                        metaLeft.Children.Add(new TextBlock
                        {
                            Text = L10n.T($"第 {captured.Start.Sentence + 1} 页"),
                            FontSize = 11,
                            FontWeight = isHere ? FontWeights.SemiBold : FontWeights.Medium,
                            Foreground = ThemeHelper.Brush(isHere ? tc.Accent : p.T3),
                            VerticalAlignment = VerticalAlignment.Center,
                        });
                    }
                    if (!string.IsNullOrWhiteSpace(captured.Note))
                    {
                        metaLeft.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = L10n.T($"{captured.Note.Trim().Length} 字想法"),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            VerticalAlignment = VerticalAlignment.Center,
                        }));
                    }
                    metaRow.Children.Add(metaLeft);

                    string dateText = FluentNoteUI.FormatMarkShortDay(captured.At);
                    if (!string.IsNullOrEmpty(dateText))
                    {
                        var dateTb = new TextBlock
                        {
                            Text = dateText,
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            VerticalAlignment = VerticalAlignment.Center,
                        };
                        Grid.SetColumn(dateTb, 1);
                        metaRow.Children.Add(dateTb);
                    }
                    contentZone.Children.Add(metaRow);

                    var quoteContent = FluentNoteUI.BuildSearchHighlightedQuote(captured, query, p, tc, dark, 13.5);
                    if (_notesPaneSelecting)
                    {
                        contentZone.Children.Add(quoteContent);
                    }
                    else
                    {
                        var quote = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            Content = quoteContent,
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Stretch,
                            Padding = new Thickness(0),
                            UseSystemFocusVisuals = true,
                        };
                        AutomationProperties.SetName(quote, captured.Text);
                        AutomationProperties.SetHelpText(quote, L10n.T("跳转至原书页面"));
                        quote.Click += (_, _) =>
                        {
                            if (IsNotesPaneCtrlOrShiftPressed(out bool shift))
                                ToggleNotesPaneSelection(captured.Id, extendRange: shift);
                            else
                                JumpTo(captured.Section, (int)captured.Start.Sentence);
                        };
                        contentZone.Children.Add(quote);
                    }

                    if (!string.IsNullOrWhiteSpace(captured.Note))
                    {
                        bool expanded = _expandedNoteIds.Contains(captured.Id);
                        contentZone.Children.Add(FluentNoteUI.BuildFluentThoughtBlock(
                            captured.Note,
                            p,
                            tc,
                            expanded,
                            onToggleExpand: () =>
                            {
                                if (_notesPaneSelecting)
                                {
                                    IsNotesPaneCtrlOrShiftPressed(out bool shift);
                                    ToggleNotesPaneSelection(captured.Id, extendRange: shift);
                                    return;
                                }
                                if (!_expandedNoteIds.Add(captured.Id)) _expandedNoteIds.Remove(captured.Id);
                                RefreshMarkViews();
                            },
                            onDoubleTapEdit: () =>
                            {
                                if (!_notesPaneSelecting) _ = OpenThoughtEditorAsync(captured);
                            }));
                    }
                    if (!_notesPaneSelecting)
                    {
                        cardStack.Children.Add(contentZone);
                        cardStack.Children.Add(new Border
                        {
                            Height = 1,
                            Background = ThemeHelper.Brush(p.Line),
                            Opacity = 0.55,
                        });

                        Button CardFooterAction(string iconName, string label, Color fg, bool medium = false)
                        {
                            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                            row.Children.Add(YYIcons.Make(iconName, 11, ThemeHelper.Brush(fg)));
                            row.Children.Add(new TextBlock
                            {
                                Text = L10n.T(label),
                                FontSize = 11.5,
                                FontWeight = medium ? FontWeights.Medium : FontWeights.Normal,
                                Foreground = ThemeHelper.Brush(fg),
                                VerticalAlignment = VerticalAlignment.Center,
                            });
                            var btn = new Button
                            {
                                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                                Content = row,
                                MinHeight = 24,
                                Padding = new Thickness(7, 0, 7, 0),
                                CornerRadius = new CornerRadius(6),
                                UseSystemFocusVisuals = true,
                            };
                            AutomationProperties.SetName(btn, L10n.T(label));
                            return btn;
                        }

                        var editBtn = CardFooterAction("square.and.pencil", string.IsNullOrWhiteSpace(captured.Note) ? "写想法" : "编辑想法", tc.Accent, medium: true);
                        editBtn.Click += async (_, _) => await OpenThoughtEditorAsync(captured);

                        var copyBtn = CardFooterAction("copy", "复制", p.T2);
                        copyBtn.Click += (_, _) =>
                        {
                            if (!string.IsNullOrWhiteSpace(captured.Note))
                            {
                                BuildCopyFlyout(captured, chapterTitle: capturedChapter).ShowAt(copyBtn);
                            }
                            else
                            {
                                CopyTextToClipboard(captured.Text, "已复制原文");
                                var okRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                                okRow.Children.Add(YYIcons.Make("checkmark", 11, ThemeHelper.Brush(p.Ok)));
                                okRow.Children.Add(new TextBlock
                                {
                                    Text = L10n.T("已复制"),
                                    FontSize = 11.5,
                                    FontWeight = FontWeights.Medium,
                                    Foreground = ThemeHelper.Brush(p.Ok),
                                    VerticalAlignment = VerticalAlignment.Center,
                                });
                                copyBtn.Content = okRow;
                                _ = Task.Delay(1400).ContinueWith(_ =>
                                {
                                    DispatcherQueue.TryEnqueue(() =>
                                    {
                                        var origRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                                        origRow.Children.Add(YYIcons.Make("copy", 11, ThemeHelper.Brush(p.T2)));
                                        origRow.Children.Add(new TextBlock
                                        {
                                            Text = L10n.T("复制"),
                                            FontSize = 11.5,
                                            Foreground = ThemeHelper.Brush(p.T2),
                                            VerticalAlignment = VerticalAlignment.Center,
                                        });
                                        copyBtn.Content = origRow;
                                    });
                                });
                            }
                        };

                        var shareBtn = CardFooterAction("share", "书摘", p.T2);
                        shareBtn.Click += async (_, _) =>
                        {
                            if (RootGrid.XamlRoot is { } xr)
                                await QuoteShareDialog.ShowAsync(_ownerWindow, xr, captured.Text, captured.Note, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
                        };

                        var moreBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            Content = YYIcons.Make("more", 12, ThemeHelper.Brush(p.T3)),
                            MinWidth = 24,
                            MinHeight = 24,
                            Padding = new Thickness(5, 0, 5, 0),
                            CornerRadius = new CornerRadius(6),
                            UseSystemFocusVisuals = true,
                        };
                        AutomationProperties.SetName(moreBtn, L10n.T("更多"));
                        ToolTipService.SetToolTip(moreBtn, L10n.T("更多"));
                        moreBtn.Click += (_, _) => BuildNoteActions(captured, capturedChapter, styleAnchor: moreBtn).ShowAt(moreBtn);

                        var leftActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                        leftActions.Children.Add(editBtn);
                        leftActions.Children.Add(copyBtn);
                        leftActions.Children.Add(shareBtn);

                        var footer = new Grid { Padding = new Thickness(6, 5, 6, 5) };
                        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        footer.Children.Add(leftActions);
                        Grid.SetColumn(moreBtn, 1);
                        footer.Children.Add(moreBtn);
                        cardStack.Children.Add(footer);
                    }

                    card.PointerPressed += (_, args) =>
                    {
                        if (!args.GetCurrentPoint(card).Properties.IsLeftButtonPressed) return;
                        bool modifier = IsNotesPaneCtrlOrShiftPressed(out bool shift);
                        if (_notesPaneSelecting || modifier)
                        {
                            args.Handled = true;
                            ToggleNotesPaneSelection(captured.Id, extendRange: shift);
                        }
                    };

                    if (!_notesPaneSelecting)
                    {
                        Point? lastContextPos = null;
                        card.ContextRequested += (_, args) =>
                        {
                            lastContextPos = args.TryGetPosition(card, out Point pt) ? pt : null;
                        };
                        card.ContextFlyout = BuildNoteActions(
                            captured,
                            capturedChapter,
                            styleAnchor: card,
                            stylePositionProvider: () => lastContextPos,
                            stylePlacement: FlyoutPlacementMode.BottomEdgeAlignedLeft);
                    }

                    if (_notesPaneSelecting)
                    {
                        // Prototype-exact dedicated left checkbox column for reader note cards
                        var selGrid = new Grid { ColumnSpacing = 10, Padding = new Thickness(10, 10, 12, 10) };
                        selGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                        selGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                        var check = FluentNoteUI.BuildSelectionIndicator(isSelected, null, p, tc);
                        check.VerticalAlignment = VerticalAlignment.Top;
                        check.Margin = new Thickness(0, 2, 0, 0);
                        contentZone.Padding = new Thickness(0);
                        Grid.SetColumn(check, 0);
                        Grid.SetColumn(contentZone, 1);
                        selGrid.Children.Add(check);
                        selGrid.Children.Add(contentZone);
                        card.Child = selGrid;
                    }
                    else
                    {
                        card.Child = cardStack;
                    }
                    listStack.Children.Add(card);
                }
            }
            UiTypography.ApplyTree(listStack);
        }

        selectToggleBtn.Click += (_, _) =>
        {
            if (_notesPaneSelecting)
            {
                ClearNotesPaneSelection(rerender: false);
                PopulateBookNotesList();
            }
            else
            {
                ClearNotesPaneNotice();
                _notesPaneSelecting = true;
                PopulateBookNotesList();
            }
        };

        searchBox.TextChanged += (_, _) =>
        {
            _notesPaneQuery = searchBox.Text ?? "";
            _notesPaneSelecting = false;
            _notesPaneSelectedIds.Clear();
            _notesPaneAnchorId = null;
            PopulateBookNotesList();
        };

        var countRow = new Grid();
        countRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        countRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        countRow.Children.Add(countLabel);
        Grid.SetColumn(topRightActions, 1);
        countRow.Children.Add(topRightActions);

        var topControls = new StackPanel { Spacing = 8, Padding = new Thickness(12, 10, 12, 8) };
        topControls.Children.Add(searchBox);
        topControls.Children.Add(new ScrollViewer
        {
            HorizontalScrollMode = ScrollMode.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = filterRowHost,
        });
        topControls.Children.Add(countRow);

        var topHeaderBorder = new Border
        {
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 0, 0, 1),
            Child = topControls,
        };
        Grid.SetRow(topHeaderBorder, 0);
        root.Children.Add(topHeaderBorder);

        var scroller = new ScrollViewer
        {
            Background = ThemeHelper.Brush(p.Bg),
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listStack,
        };
        _notesPaneScroller = scroller;
        Grid.SetRow(scroller, 1);
        root.Children.Add(scroller);

        Grid.SetRow(bottomBarHost, 2);
        root.Children.Add(bottomBarHost);

        RenderFilterChips();
        PopulateBookNotesList();
        return root;
    }

    private MenuFlyout BuildNoteActions(
        Mark mark,
        string? chapterTitle = null,
        FrameworkElement? styleAnchor = null,
        Func<Point?>? stylePositionProvider = null,
        FlyoutPlacementMode stylePlacement = FlyoutPlacementMode.BottomEdgeAlignedRight)
    {
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        return FluentNoteUI.BuildNoteMenuFlyout(
            mark: mark,
            dark: dark,
            tint: _library.Prefs.Tint,
            onEdit: () => _ = OpenThoughtEditorAsync(mark),
            onCopy: (text, toast) => CopyTextToClipboard(text, toast),
            onChangeStyle: style =>
            {
                if (mark.Style == style) return;
                try
                {
                    _library.SetMarkStyle(_bookId, mark.Id, style);
                    DismissOverlays();
                    RefreshMarkViews();
                }
                catch (Exception ex)
                {
                    ShowReaderAlert(UserErrorFormatter.Format(ex, "保存失败，请重试"));
                }
            },
            onShare: async () =>
            {
                if (RootGrid.XamlRoot is { } xr)
                    await QuoteShareDialog.ShowAsync(_ownerWindow, xr, mark.Text, mark.Note, _detail.Summary.Title, _detail.Summary.Authors.FirstOrDefault(), _detail.Summary.CoverPath, library: _library);
            },
            onClearThought: () => ClearThoughtWithUndo(mark),
            onDelete: () => DeleteMarkWithUndo(mark),
            bookTitle: _detail.Summary.Title,
            onAdjustRange: () => _ = AdjustMarkRangeFromSidebarAsync(mark),
            chapterTitle: chapterTitle,
            onStartMultiSelect: () => ToggleNotesPaneSelection(mark.Id, extendRange: false),
            styleAnchor: styleAnchor,
            stylePositionProvider: stylePositionProvider,
            stylePlacement: stylePlacement);
    }

    private void RefreshMarkViews()
    {
        _ = RefreshSectionOverlaysAsync();
        if (!_rightPaneOpen || _rightPaneTab != "notes") return;

        var offset = _notesPaneScroller?.VerticalOffset ?? 0;
        var notes = BuildBookNotesPane(CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme()));
        if (offset > 0 && _notesPaneScroller is { } scroller)
            scroller.Loaded += (_, _) => scroller.ChangeView(null, offset, null, disableAnimation: true);
        RightPaneBody.Children.Clear();
        RightPaneBody.Children.Add(notes);
        UiTypography.ApplyTree(RightPaneBody);
    }

    private Grid BuildCompanionPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Action? openMentionPickerAction = null;

        var g = new Grid();
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        void ExitCompanionPicking()
        {
            _companionPicking = false;
            _companionPickedIds.Clear();
            _companionPreviewMerged = false;
            RenderRightPane();
        }

        if (_companionCoverageSummary is null && !_coverageRefreshInFlight)
            RefreshCompanionCoverageSummary();
        var summary = _companionCoverageSummary;
        bool isWholeNow = IsWholeScope(_companionScope);

        if (_companionPicking)
        {
            var selectableIds = _companionMessages.Where(m => !m.IsError && !m.IsIncomplete).Select(m => m.Id).ToList();
            bool allChosen = selectableIds.Count > 0 && selectableIds.All(id => _companionPickedIds.Contains(id));

            var pickHeader = new Grid { Height = 46, Padding = new Thickness(12, 0, 10, 0), ColumnSpacing = 6 };
            pickHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pickHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var pickCountTb = new TextBlock
            {
                Text = _companionPickedIds.Count > 0
                    ? L10n.T($"已选 {_companionPickedIds.Count} 条")
                    : L10n.T("多选存为想法"),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(tc.Accent),
                VerticalAlignment = VerticalAlignment.Center,
            };
            var pickRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            var selAllBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T(allChosen ? "取消全选" : "全选"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(tc.Accent),
                Padding = new Thickness(6, 2, 6, 2),
                MinHeight = 26,
            };
            selAllBtn.Click += (_, _) =>
            {
                if (allChosen)
                {
                    _companionPickedIds.Clear();
                    _companionPreviewMerged = false;
                }
                else
                {
                    foreach (var id in selectableIds) _companionPickedIds.Add(id);
                }
                RenderRightPane();
            };
            var cancelPickTopBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("取消"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
                Padding = new Thickness(6, 2, 6, 2),
                MinHeight = 26,
            };
            cancelPickTopBtn.Click += (_, _) => ExitCompanionPicking();
            pickRight.Children.Add(selAllBtn);
            pickRight.Children.Add(cancelPickTopBtn);
            Grid.SetColumn(pickCountTb, 0);
            Grid.SetColumn(pickRight, 1);
            pickHeader.Children.Add(pickCountTb);
            pickHeader.Children.Add(pickRight);

            var pickHeaderWrap = new StackPanel { Spacing = 0 };
            pickHeaderWrap.Children.Add(pickHeader);
            pickHeaderWrap.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.65 });
            Grid.SetRow(pickHeaderWrap, 0);
            g.Children.Add(pickHeaderWrap);
        }
        else
        {
            // Windows 11 Fluent 2 draggable Companion header: drag to dock/float, double-click to switch mode
            var headerBar = new Grid { MinHeight = 46, Padding = new Thickness(12, 4, 8, 4), ColumnSpacing = 6 };
            headerBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headerBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var headerDrag = new CompanionHeaderDragStrip { VerticalAlignment = VerticalAlignment.Stretch };
            headerDrag.DragInitiated += e => BeginCompanionHeaderDrag(headerDrag, e);
            if (_companionDragging && _companionDragMoved)
            {
                headerDrag.SetDraggingCursor(true);
                _companionActiveDragStrip = headerDrag;
            }
            ToolTipService.SetToolTip(headerDrag, L10n.Tr("拖动可切换停靠/悬浮 · 双击标题栏切换显示方式", "Drag to dock/float · Double-click header to switch mode"));

            var titleGrid = new Grid { ColumnSpacing = 6, VerticalAlignment = VerticalAlignment.Center };
            titleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            titleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            titleGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var sparkIc = YYIcons.Make("sparkle", 13.5, ThemeHelper.Brush(p.T2));
            sparkIc.VerticalAlignment = VerticalAlignment.Center;
            titleGrid.Children.Add(sparkIc);

            var titleTb = new TextBlock
            {
                Text = L10n.T("书伴"),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(titleTb, 1);
            titleGrid.Children.Add(titleTb);

            string chapterSub = ResolveCurrentChapterTitle();
            if (!string.IsNullOrWhiteSpace(chapterSub))
            {
                var subTb = L10n.Skip(new TextBlock
                {
                    Text = chapterSub,
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(2, 0, 4, 0),
                });
                Grid.SetColumn(subTb, 2);
                titleGrid.Children.Add(subTb);
            }
            headerDrag.Children.Add(titleGrid);

            var headerActions = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 2,
                VerticalAlignment = VerticalAlignment.Center,
            };

            bool canClear = _companionMessages.Count > 0 || _companionBusy;
            var clearBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                IsEnabled = canClear,
                Content = YYIcons.Make("trash", 13, ThemeHelper.Brush(p.T2)),
            };
            ToolTipService.SetToolTip(clearBtn, L10n.Tr("清空对话（可撤销）", "Clear chat (undoable)"));
            AutomationProperties.SetName(clearBtn, L10n.T("清空对话"));
            clearBtn.Click += (_, _) => ClearCompanionWithUndo();

            var modeInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            modeInner.Children.Add(YYIcons.Make(
                _companionMode == CompanionDisplayMode.Floating ? "panel-float" : "panel-right",
                15,
                ThemeHelper.Brush(p.T2)));
            modeInner.Children.Add(YYIcons.Make("chevron-down", 8.5, ThemeHelper.Brush(p.T3)));
            var modeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinWidth = 34,
                MinHeight = 28,
                Padding = new Thickness(6, 0, 5, 0),
                CornerRadius = new CornerRadius(6),
                VerticalAlignment = VerticalAlignment.Center,
                Content = modeInner,
            };
            ToolTipService.SetToolTip(modeBtn, L10n.Tr("显示方式（双击标题栏可切换）", "Display mode (double-click header to toggle)"));
            AutomationProperties.SetName(modeBtn, L10n.Tr("显示方式", "Display mode"));
            modeBtn.Click += (_, _) => ShowCompanionDisplayModeFlyout(modeBtn, dark);

            var moreMenuBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                VerticalAlignment = VerticalAlignment.Center,
                Content = YYIcons.Make("more", 13.5, ThemeHelper.Brush(p.T2)),
            };
            ToolTipService.SetToolTip(moreMenuBtn, L10n.T("更多"));
            AutomationProperties.SetName(moreMenuBtn, L10n.T("更多"));
            moreMenuBtn.Click += (_, _) => ShowCompanionMoreFlyout(moreMenuBtn, dark);

            var closeCompanionBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                VerticalAlignment = VerticalAlignment.Center,
                Content = YYIcons.Make("xmark", 11.5, ThemeHelper.Brush(p.T2)),
            };
            ToolTipService.SetToolTip(closeCompanionBtn, L10n.Tr("收起书伴 (Ctrl+J)", "Close Companion (Ctrl+J)"));
            AutomationProperties.SetName(closeCompanionBtn, L10n.T("收起"));
            closeCompanionBtn.Click += (_, _) =>
            {
                _rightPaneOpen = false;
                ApplyDockedPanesLayout();
            };

            headerActions.Children.Add(clearBtn);
            headerActions.Children.Add(modeBtn);
            headerActions.Children.Add(moreMenuBtn);
            headerActions.Children.Add(closeCompanionBtn);

            Grid.SetColumn(headerDrag, 0);
            Grid.SetColumn(headerActions, 1);
            headerBar.Children.Add(headerDrag);
            headerBar.Children.Add(headerActions);

            var topHeaderStack = new StackPanel { Spacing = 6 };
            var headerShell = new StackPanel { Spacing = 0 };
            headerShell.Children.Add(headerBar);
            headerShell.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Opacity = 0.65 });
            topHeaderStack.Children.Add(headerShell);

            // Secondary row: 只据原文 pill & 返回提问处 button (coverage details now live cleanly inside the access-permission flyout)
            bool showMetaRow = _companionStrictTextOnly || _companionReturnSpot is not null;
            if (showMetaRow)
            {
                var metaRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 8,
                    Padding = new Thickness(12, 0, 12, 2),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                if (_companionStrictTextOnly)
                {
                    metaRow.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(10),
                        Background = ThemeHelper.Brush(p.Inset),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(7, 2, 7, 2),
                        Child = new TextBlock
                        {
                            Text = L10n.Tr("只据原文", "Text only"),
                            FontSize = 10.5,
                            FontWeight = FontWeights.Medium,
                            Foreground = ThemeHelper.Brush(p.T2),
                        },
                    });
                }
                if (_companionReturnSpot is not null)
                {
                    var retBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.Tr("↩ 返回提问处", "↩ Return to question"),
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                        Padding = new Thickness(5, 1, 5, 1),
                        MinHeight = 20,
                    };
                    retBtn.Click += (_, _) => ReturnFromCompanionSource();
                    metaRow.Children.Add(retBtn);
                }
                topHeaderStack.Children.Add(metaRow);
            }

            if (summary is { HasConflict: true } && !isWholeNow)
            {
                var confStack = new StackPanel { Spacing = 6 };
                confStack.Children.Add(new TextBlock
                {
                    Text = L10n.Tr(
                        "检测到多设备并发校准阅读范围，当前已保守收窄为共同已读交集以防剧透。",
                        "Concurrent coverage branches detected; conservatively narrowed to shared intersection."),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                });
                var confBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                var unionBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.Tr("合并全部已读", "Merge all read"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    Padding = new Thickness(6, 2, 6, 2),
                    MinHeight = 22,
                };
                unionBtn.Click += (_, _) => MergeCompanionCoverageBranches("union");
                var keepBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.Tr("保留当前本机", "Keep this device"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    Padding = new Thickness(6, 2, 6, 2),
                    MinHeight = 22,
                };
                string? prefGen = summary.ConflictBranches.FirstOrDefault()?.Generation;
                keepBtn.Click += (_, _) => MergeCompanionCoverageBranches("prefer_branch", prefGen);
                confBtns.Children.Add(unionBtn);
                confBtns.Children.Add(keepBtn);
                confStack.Children.Add(confBtns);

                topHeaderStack.Children.Add(new Border
                {
                    Margin = new Thickness(12, 0, 12, 2),
                    Padding = new Thickness(9, 7, 9, 7),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(Color.FromArgb(26, p.Danger.R, p.Danger.G, p.Danger.B)),
                    Child = confStack,
                });
            }

            if (summary is { NeedsLegacyConfirm: true } && !isWholeNow)
            {
                var legGrid = new Grid { ColumnSpacing = 8 };
                legGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                legGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                legGrid.Children.Add(new TextBlock
                {
                    Text = L10n.Tr("检测到旧版阅读断点，尚未计入已读范围", "Legacy reading progress found; not yet included in read coverage"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var confirmBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.Tr("把开头到这里计入已读", "Mark up to here as read"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    Padding = new Thickness(6, 2, 6, 2),
                    MinHeight = 22,
                };
                confirmBtn.Click += (_, _) => ConfirmCompanionLegacyReadUpTo();
                Grid.SetColumn(confirmBtn, 1);
                legGrid.Children.Add(confirmBtn);

                topHeaderStack.Children.Add(new Border
                {
                    Margin = new Thickness(12, 0, 12, 2),
                    Padding = new Thickness(9, 7, 9, 7),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = legGrid,
                });
            }

            if (_companionPreviewSource is { } prevSrc)
            {
                var prevCap = prevSrc;
                bool isExternalSrc = IsExternalCompanionSource(prevSrc);
                var prevHead = new Grid { ColumnSpacing = 6 };
                prevHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                prevHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                prevHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                prevHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                string prevTitle = !string.IsNullOrWhiteSpace(prevSrc.Chapter)
                    ? prevSrc.Chapter!
                    : (!string.IsNullOrWhiteSpace(prevSrc.BookTitle) ? $"《{prevSrc.BookTitle}》" : L10n.Tr("原文出处", "Source passage"));
                prevHead.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = prevTitle,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                if (!isExternalSrc)
                {
                    var replayBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Content = L10n.Tr("回听这一句", "Replay audio"),
                        FontSize = 11,
                        Height = double.NaN,
                        MinHeight = 24,
                        Padding = new Thickness(8, 3, 8, 3),
                    };
                    replayBtn.Click += (_, _) => ReplayCompanionSourceAudio(prevCap);
                    Grid.SetColumn(replayBtn, 1);
                    prevHead.Children.Add(replayBtn);

                    var goSrcBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                        Content = L10n.Tr("到原文", "Go to text"),
                        FontSize = 11,
                        Height = double.NaN,
                        MinHeight = 24,
                        Padding = new Thickness(9, 3, 9, 3),
                    };
                    goSrcBtn.Click += (_, _) => JumpToCompanionSourceItem(prevCap);
                    Grid.SetColumn(goSrcBtn, 2);
                    prevHead.Children.Add(goSrcBtn);
                }

                var closePrevBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = YYIcons.Make("xmark", 9.5, ThemeHelper.Brush(p.T3)),
                    Width = 22,
                    Height = 22,
                    MinWidth = 22,
                    MinHeight = 22,
                    Padding = new Thickness(0),
                };
                closePrevBtn.Click += (_, _) => { _companionPreviewSource = null; RenderRightPane(); };
                Grid.SetColumn(closePrevBtn, 3);
                prevHead.Children.Add(closePrevBtn);

                var prevStack = new StackPanel { Spacing = 5 };
                prevStack.Children.Add(prevHead);
                if (!string.IsNullOrWhiteSpace(prevSrc.Snippet))
                {
                    prevStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = prevSrc.Snippet,
                        FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                        FontSize = 11.5,
                        LineHeight = 18,
                        Foreground = ThemeHelper.Brush(p.T1),
                        MaxLines = 5,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        TextWrapping = TextWrapping.Wrap,
                    }));
                }
                if (!string.IsNullOrWhiteSpace(prevSrc.NoteText))
                {
                    var noteGrid = new Grid { ColumnSpacing = 6 };
                    noteGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    noteGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    var noteIcon = YYIcons.Make("notes-edit", 11, ThemeHelper.Brush(tc.Accent));
                    noteIcon.Margin = new Thickness(0, 2, 0, 0);
                    noteIcon.VerticalAlignment = VerticalAlignment.Top;
                    noteGrid.Children.Add(noteIcon);
                    var noteTb = L10n.Skip(new TextBlock
                    {
                        Text = L10n.Tr($"你的想法：{prevSrc.NoteText}", $"Your thought: {prevSrc.NoteText}"),
                        FontSize = 11,
                        LineHeight = 16,
                        Foreground = ThemeHelper.Brush(p.T2),
                        MaxLines = 4,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        TextWrapping = TextWrapping.Wrap,
                    });
                    Grid.SetColumn(noteTb, 1);
                    noteGrid.Children.Add(noteTb);
                    prevStack.Children.Add(new Border
                    {
                        Padding = new Thickness(8, 5, 8, 5),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Inset),
                        Child = noteGrid,
                    });
                }

                topHeaderStack.Children.Add(new Border
                {
                    Margin = new Thickness(12, 0, 12, 4),
                    Padding = new Thickness(9, 7, 9, 7),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = prevStack,
                });
            }

            Grid.SetRow(topHeaderStack, 0);
            g.Children.Add(topHeaderStack);
        }

        // Chat transcript
        var chatStack = new StackPanel { Spacing = 10, Padding = new Thickness(12, 8, 12, 12) };
        if (_companionMessages.Count == 0)
        {
            chatStack.Children.Add(new TextBlock
            {
                Text = L10n.Tr(
                    "读到哪儿问到哪儿。支持 / 快捷指令与 @ 多书对照，只发送授权范围内的相关原文片段。",
                    "Ask as you read. Use / for commands or @ to compare across books — only authorized passages are sent."),
                FontSize = 12,
                LineHeight = 19,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            var quickRow = new StackPanel { Spacing = 7, Margin = new Thickness(0, 6, 0, 0) };
            var quickPrompts = new List<(string Label, string Prompt, string? DisplayTitle)>();
            var seenQuick = new HashSet<string>(StringComparer.Ordinal);
            foreach (var cp in CompanionPromptsHelper.GetItems(_library.Prefs))
                if (!string.IsNullOrWhiteSpace(cp.Prompt) && seenQuick.Add(cp.Prompt))
                    quickPrompts.Add((cp.DisplayTitle, cp.Prompt, cp.DisplayTitle));

            foreach (var qp in quickPrompts)
            {
                var qpCap = qp;
                var qGrid = new Grid { ColumnSpacing = 8 };
                qGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                qGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                qGrid.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = qpCap.Label,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                var chev = YYIcons.Make("chevron-right", 10.5, ThemeHelper.Brush(p.T3));
                chev.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(chev, 1);
                qGrid.Children.Add(chev);

                var qBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(12, 9, 10, 9),
                    CornerRadius = new CornerRadius(7),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    UseSystemFocusVisuals = false,
                    Content = qGrid,
                };
                qBtn.Click += (_, _) => _ = SendCompanionQuestionAsync(qpCap.Prompt, ConsumePendingQuoteAnchor(), displayQuestion: qpCap.DisplayTitle);
                quickRow.Children.Add(qBtn);
            }

            // Starter card for @ multi-book comparison
            var cmpGrid = new Grid { ColumnSpacing = 8 };
            cmpGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            cmpGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cmpGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var cmpIc = YYIcons.Make("book-open", 13, ThemeHelper.Brush(p.T2));
            cmpIc.VerticalAlignment = VerticalAlignment.Center;
            cmpGrid.Children.Add(cmpIc);
            var cmpTxt = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            cmpTxt.Children.Add(new TextBlock
            {
                Text = L10n.Tr("多书对照提问 (@)", "Compare with another book (@)"),
                FontSize = 12,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            cmpTxt.Children.Add(new TextBlock
            {
                Text = L10n.Tr("拉入书架里的其他书，一起对照主题与细节", "Mention books from your shelf to compare passages"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(cmpTxt, 1);
            cmpGrid.Children.Add(cmpTxt);
            var cmpChev = YYIcons.Make("chevron-right", 10.5, ThemeHelper.Brush(p.T3));
            cmpChev.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(cmpChev, 2);
            cmpGrid.Children.Add(cmpChev);

            var cmpBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(12, 9, 10, 9),
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = cmpGrid,
            };
            cmpBtn.Click += (_, _) => openMentionPickerAction?.Invoke();
            quickRow.Children.Add(cmpBtn);

            chatStack.Children.Add(quickRow);
        }
        else
        {
            for (int mi = 0; mi < _companionMessages.Count; mi++)
            {
                var msg = _companionMessages[mi];
                var msgCap = msg;
                if (!msg.IsUser && msg.CollapsedWhole && !_companionExpandedWholeIds.Contains(msg.Id))
                {
                    var collapsedBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Left,
                        Padding = new Thickness(10, 8, 10, 8),
                        CornerRadius = new CornerRadius(8),
                        Background = ThemeHelper.Brush(p.Inset),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Content = new TextBlock
                        {
                            Text = L10n.Tr("含全书内容 · 已在仅限已读模式折叠（点击查看）", "Contains whole-book content · Collapsed in read-only mode (click to view)"),
                            FontSize = 11.5,
                            Foreground = ThemeHelper.Brush(p.T3),
                            TextWrapping = TextWrapping.Wrap,
                        },
                    };
                    collapsedBtn.Click += (_, _) => { _companionExpandedWholeIds.Add(msgCap.Id); RenderRightPane(); };
                    chatStack.Children.Add(collapsedBtn);
                    continue;
                }

                bool pickable = _companionPicking && !msg.IsError && !msg.IsIncomplete;
                bool isPicked = pickable && _companionPickedIds.Contains(msg.Id);

                var bubble = new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(12, 9, 12, 9),
                    Background = ThemeHelper.Brush(msg.IsUser ? tc.Soft : p.Card),
                    BorderBrush = ThemeHelper.Brush(isPicked ? tc.Accent : (msg.IsUser ? tc.Edge : p.Line)),
                    BorderThickness = new Thickness(isPicked ? 1.5 : 1),
                };
                var bStack = new StackPanel { Spacing = 6 };
                if (msg.IsUser || msg.IsError || msg.IsIncomplete)
                {
                    if (msg.IsUser && msg.ReferencedBooks is { Count: > 0 } refBooks
                        && (refBooks.Count > 1 || !string.Equals(refBooks[0].Id, _bookId, StringComparison.Ordinal)))
                    {
                        var refScroll = new ScrollViewer
                        {
                            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
                            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                        };
                        var refRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                        foreach (var rb in refBooks)
                        {
                            var tagRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                            tagRow.Children.Add(YYIcons.Make("book-open", 10, ThemeHelper.Brush(tc.Accent)));
                            tagRow.Children.Add(L10n.Skip(new TextBlock
                            {
                                Text = $"《{rb.Title}》",
                                FontSize = 10.5,
                                FontWeight = FontWeights.Medium,
                                Foreground = ThemeHelper.Brush(p.T2),
                                MaxWidth = 140,
                                MaxLines = 1,
                                TextTrimming = TextTrimming.CharacterEllipsis,
                            }));
                            refRow.Children.Add(new Border
                            {
                                CornerRadius = new CornerRadius(5),
                                Background = ThemeHelper.Brush(p.Card),
                                BorderBrush = ThemeHelper.Brush(p.Line),
                                BorderThickness = new Thickness(1),
                                Padding = new Thickness(6, 2, 6, 2),
                                Child = tagRow,
                            });
                        }
                        refScroll.Content = refRow;
                        bStack.Children.Add(refScroll);
                    }

                    if (msg.IsUser && !string.IsNullOrWhiteSpace(msg.Quote))
                    {
                        var qWrap = new Border
                        {
                            BorderBrush = ThemeHelper.Brush(tc.Accent),
                            BorderThickness = new Thickness(2, 0, 0, 0),
                            Padding = new Thickness(7, 1, 0, 1),
                            Child = L10n.Skip(new TextBlock
                            {
                                Text = msg.Quote,
                                FontSize = 11.5,
                                Foreground = ThemeHelper.Brush(p.T2),
                                MaxLines = 2,
                                TextTrimming = TextTrimming.CharacterEllipsis,
                                TextWrapping = TextWrapping.Wrap,
                            }),
                        };
                        bStack.Children.Add(qWrap);
                    }

                    bool hasLongPrompt = msg.IsUser && (!string.IsNullOrWhiteSpace(msg.DisplayQuestion) || msg.Text.Length > 160);
                    bool promptExpanded = hasLongPrompt && _companionExpandedPrompts.Contains(msg.Id);
                    string shownUserText = !hasLongPrompt || promptExpanded
                        ? msg.Text
                        : (!string.IsNullOrWhiteSpace(msg.DisplayQuestion) ? msg.DisplayQuestion : msg.Text[..140] + "…");

                    if (!string.IsNullOrWhiteSpace(shownUserText))
                    {
                        bStack.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = shownUserText,
                            FontSize = 12.5,
                            LineHeight = 20,
                            Foreground = ThemeHelper.Brush(msg.IsError ? p.Danger : (msg.IsIncomplete ? p.T2 : p.T1)),
                            TextWrapping = TextWrapping.Wrap,
                            IsTextSelectionEnabled = !pickable,
                        }));
                    }

                    if (msg.IsIncomplete || msg.IsError)
                    {
                        var retryRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                        if (msg.IsIncomplete)
                        {
                            retryRow.Children.Add(new TextBlock
                            {
                                Text = L10n.Tr("已停止 · 未完成", "Stopped · Incomplete"),
                                FontSize = 11,
                                Foreground = ThemeHelper.Brush(p.T3),
                                VerticalAlignment = VerticalAlignment.Center,
                            });
                        }
                        if (!string.IsNullOrWhiteSpace(msg.OriginalQuestion))
                        {
                            var retryBtn = new Button
                            {
                                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                                Content = L10n.T("重试"),
                                FontSize = 11,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(tc.Accent),
                                Padding = new Thickness(6, 2, 6, 2),
                                MinHeight = 22,
                                IsEnabled = !_companionBusy,
                            };
                            retryBtn.Click += (_, _) =>
                            {
                                var safeScope = IsWholeScope(_companionScope) && IsWholeScope(msgCap.Scope)
                                    ? _companionScope
                                    : CompanionClient.CompanionUserScope.Read;
                                _ = SendCompanionQuestionAsync(
                                    msgCap.OriginalQuestion!,
                                    msgCap.Anchor,
                                    displayQuestion: msgCap.OriginalDisplayQuestion,
                                    scopeOverride: safeScope,
                                    actionKind: msgCap.ActionKind,
                                    retryOfTurnId: msgCap.TurnId,
                                    referencedBooksOverride: msgCap.ReferencedBooks ?? (msgCap.ActionKind == "recap" ? [] : null),
                                    readingPosition: msgCap.ActionKind == "recap" ? new Position(msgCap.AskedSection, (uint)Math.Max(0, msgCap.AskedSentence)) : null);
                            };
                            retryRow.Children.Add(retryBtn);
                        }
                        if (msg.IsModelUnavailable)
                        {
                            var switchModelBtn = new Button
                            {
                                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                                Content = L10n.T("切换模型"),
                                FontSize = 11,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(p.T1),
                                Padding = new Thickness(6, 2, 6, 2),
                                MinHeight = 22,
                                IsEnabled = !_companionBusy,
                            };
                            switchModelBtn.Click += async (_, _) =>
                            {
                                switchModelBtn.IsEnabled = false;
                                string? suggested = null;
                                try
                                {
                                    suggested = (await _library.Companion.FetchModelListAsync(_library.Prefs.AiProvider)).SuggestedModel;
                                }
                                catch { }
                                finally
                                {
                                    if (!_disposed)
                                    {
                                        switchModelBtn.IsEnabled = !_companionBusy;
                                        if (switchModelBtn.XamlRoot is not null)
                                            ShowCompanionModelSwitcherFlyout(switchModelBtn, dark, suggestedModel: suggested);
                                    }
                                }
                            };
                            retryRow.Children.Add(switchModelBtn);
                        }
                        bStack.Children.Add(retryRow);
                    }

                    if (hasLongPrompt && !pickable)
                    {
                        var togglePromptBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            Content = promptExpanded ? L10n.T("收起完整提问") : L10n.T($"查看完整提问（{msg.Text.Length} 字）"),
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(tc.Accent),
                            Padding = new Thickness(0, 2, 4, 0),
                            MinHeight = 20,
                            HorizontalAlignment = HorizontalAlignment.Left,
                        };
                        togglePromptBtn.Click += (_, _) =>
                        {
                            if (!_companionExpandedPrompts.Add(msgCap.Id))
                                _companionExpandedPrompts.Remove(msgCap.Id);
                            RenderRightPane();
                        };
                        bStack.Children.Add(togglePromptBtn);
                    }
                }
                else
                {
                    bStack.Children.Add(BuildCompanionRichContent(msg.Text, msg.Sources, p, tc, selectable: !pickable));
                    if (!string.IsNullOrWhiteSpace(msg.CoverageNote))
                    {
                        bStack.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = msg.CoverageNote,
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(p.T3),
                            TextWrapping = TextWrapping.Wrap,
                        }));
                    }
                    if (msg.OfferWholeOnce && !_companionPicking && !string.IsNullOrWhiteSpace(msg.OriginalQuestion))
                    {
                        var wholeOnceBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                            Height = double.NaN,
                            MinHeight = 26,
                            Padding = new Thickness(10, 4, 10, 4),
                            HorizontalAlignment = HorizontalAlignment.Left,
                            IsEnabled = !_companionBusy,
                            Content = L10n.Tr("这次查全书 · 可能剧透", "Search whole book once · May spoil"),
                            FontSize = 11,
                        };
                        wholeOnceBtn.Click += (_, _) => _ = SendCompanionQuestionAsync(
                            msgCap.OriginalQuestion!,
                            msgCap.Anchor,
                            displayQuestion: msgCap.OriginalDisplayQuestion,
                            scopeOverride: CompanionClient.CompanionUserScope.WholeOnce,
                            actionKind: msgCap.ActionKind);
                        bStack.Children.Add(wholeOnceBtn);
                    }
                }

                if (msg.Sources is { Count: > 0 })
                {
                    var cites = new StackPanel { Spacing = 4, Margin = new Thickness(0, 4, 0, 0) };
                    foreach (var src in msg.Sources.Take(4))
                    {
                        var sCap = src;
                        string citeLabel = IsExternalCompanionSource(src) && !string.IsNullOrWhiteSpace(src.BookTitle)
                            ? $"[e{src.Index}] 《{src.BookTitle}》 {src.Snippet}"
                            : $"[e{src.Index}] {src.Snippet}";
                        var cBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Left,
                            Padding = new Thickness(6, 3, 6, 3),
                            IsHitTestVisible = !pickable,
                            Content = L10n.Skip(new TextBlock
                            {
                                Text = citeLabel,
                                FontSize = 11,
                                Foreground = ThemeHelper.Brush(tc.Accent),
                                MaxLines = 1,
                                TextTrimming = TextTrimming.CharacterEllipsis,
                            }),
                        };
                        cBtn.Click += (_, _) => PreviewOrJumpCompanionSource(sCap);
                        cites.Children.Add(cBtn);
                    }
                    bStack.Children.Add(cites);
                }

                // Assistant answer action row: 存为想法 / 复制 / 多选 (1:1 macOS MacReaderCards.swift:1537)
                if (!msg.IsUser && !msg.IsError && !msg.IsIncomplete && !_companionPicking)
                {
                    var actRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(0, 2, 0, 0) };
                    bool isSaved = !string.IsNullOrEmpty(msg.SavedMarkId);

                    var saveInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                    saveInner.Children.Add(YYIcons.Make(isSaved ? "checkmark" : "square.and.pencil", 10.5, ThemeHelper.Brush(isSaved ? p.Ok : p.T2)));
                    saveInner.Children.Add(new TextBlock
                    {
                        Text = L10n.T(isSaved ? "已存想法" : "存为想法"),
                        FontSize = 11,
                        FontWeight = isSaved ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(isSaved ? p.Ok : p.T1),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var saveBtn = new Button
                    {
                        Height = double.NaN,
                        MinHeight = 25,
                        Padding = new Thickness(9, 3, 9, 3),
                        CornerRadius = new CornerRadius(5),
                        Background = isSaved ? ThemeHelper.Brush(Color.FromArgb(28, p.Ok.R, p.Ok.G, p.Ok.B)) : ThemeHelper.Brush(p.Inset),
                        BorderBrush = ThemeHelper.Brush(isSaved ? Color.FromArgb(90, p.Ok.R, p.Ok.G, p.Ok.B) : p.Line),
                        BorderThickness = new Thickness(1),
                        UseSystemFocusVisuals = false,
                        Content = saveInner,
                    };
                    ToolTipService.SetToolTip(saveBtn, L10n.T(isSaved ? "跳到这条想法" : "把这段回答存进划线想法"));
                    saveBtn.Click += (_, _) => SaveCompanionThought(msgCap);

                    var copyInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                    copyInner.Children.Add(YYIcons.Make("copy", 10, ThemeHelper.Brush(p.T2)));
                    copyInner.Children.Add(new TextBlock
                    {
                        Text = L10n.T("复制"),
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    var copyBtn = new Button
                    {
                        Height = double.NaN,
                        MinHeight = 25,
                        Padding = new Thickness(8, 3, 8, 3),
                        CornerRadius = new CornerRadius(5),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        UseSystemFocusVisuals = false,
                        Content = copyInner,
                    };
                    copyBtn.Click += (_, _) =>
                    {
                        try
                        {
                            var dp = new DataPackage();
                            dp.SetText(StripCompanionMarkdownForNote(msgCap.Text));
                            Clipboard.SetContent(dp);
                            ShowReaderAlert("已复制");
                        }
                        catch { }
                    };

                    var pickBtn = new Button
                    {
                        Height = double.NaN,
                        MinHeight = 25,
                        Padding = new Thickness(8, 3, 8, 3),
                        CornerRadius = new CornerRadius(5),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(1),
                        UseSystemFocusVisuals = false,
                        Content = new TextBlock
                        {
                            Text = L10n.T("多选"),
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(p.T2),
                            VerticalAlignment = VerticalAlignment.Center,
                        },
                    };
                    ToolTipService.SetToolTip(pickBtn, L10n.T("勾选多条对话合并存为想法"));
                    pickBtn.Click += (_, _) =>
                    {
                        _companionPicking = true;
                        _companionPickedIds.Clear();
                        _companionPickedIds.Add(msgCap.Id);
                        _companionPreviewMerged = false;
                        RenderRightPane();
                    };

                    actRow.Children.Add(saveBtn);
                    actRow.Children.Add(copyBtn);
                    actRow.Children.Add(pickBtn);
                    bStack.Children.Add(actRow);

                    if (msg.Context is { } ctx)
                    {
                        bool ctxOpen = _companionExpandedContexts.Contains(msg.Id);
                        string ctxLabel = L10n.T($"参考 {ctx.ExcerptCount} 段（{ctx.ExcerptChars} 字）· {CompanionUsageLedger.FormatCount(ctx.TotalInputTokens)}↑ {CompanionUsageLedger.FormatCount(ctx.OutputTokens)}↓{(ctx.Estimated ? " 估" : "")}");

                        var ctxToggleBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                            Padding = new Thickness(7, 2, 7, 2),
                            MinHeight = 22,
                            HorizontalAlignment = HorizontalAlignment.Left,
                            Background = ThemeHelper.Brush(p.Inset),
                            CornerRadius = new CornerRadius(6),
                            Content = L10n.Skip(new TextBlock
                            {
                                Text = $"{ctxLabel} {(ctxOpen ? "▴" : "▾")}",
                                FontSize = 10.5,
                                Foreground = ThemeHelper.Brush(p.T3),
                            }),
                        };
                        ctxToggleBtn.Click += (_, _) =>
                        {
                            if (!_companionExpandedContexts.Add(msgCap.Id))
                                _companionExpandedContexts.Remove(msgCap.Id);
                            RenderRightPane();
                        };
                        bStack.Children.Add(ctxToggleBtn);

                        if (ctxOpen)
                        {
                            var detailParts = new List<string>
                            {
                                ctx.Scope is "whole" ? L10n.T("全书范围") : ctx.Scope is "read" ? L10n.T("仅限已读（防剧透）") : ctx.Scope
                            };
                            if (!string.IsNullOrWhiteSpace(ctx.CoveredRanges)) detailParts.Add(ctx.CoveredRanges!);
                            if (ctx.ToolCallsUsed is > 0) detailParts.Add(L10n.Tr($"调用工具 {ctx.ToolCallsUsed} 次", $"{ctx.ToolCallsUsed} tool calls"));
                            if (ctx.StrictTextOnly) detailParts.Add(L10n.Tr("只据原文", "Text only"));
                            if (ctx.ExcerptCount > 0) detailParts.Add(L10n.T($"原文 {ctx.ExcerptCount} 段 / {ctx.ExcerptChars} 字"));
                            if (ctx.NoteCount is > 0) detailParts.Add(L10n.Tr($"含想法 {ctx.NoteCount} 条", $"{ctx.NoteCount} thoughts"));
                            if (ctx.QuoteChars > 0) detailParts.Add(L10n.T($"选文 {ctx.QuoteChars} 字"));
                            if (ctx.HistoryTurns > 0) detailParts.Add(L10n.T($"对话历史 {ctx.HistoryTurns} 轮"));
                            if (ctx.HasGlobalPrompt) detailParts.Add(L10n.T("已附全局提示词"));
                            if (ctx.CachedTokens > 0) detailParts.Add(L10n.T($"提示词缓存命中 {CompanionUsageLedger.FormatCount(ctx.CachedTokens)}"));

                            var detailStack = new StackPanel { Spacing = 5 };
                            detailStack.Children.Add(L10n.Skip(new TextBlock
                            {
                                Text = string.Join(" · ", detailParts),
                                FontSize = 10.5,
                                Foreground = ThemeHelper.Brush(p.T2),
                                TextWrapping = TextWrapping.Wrap,
                            }));
                            if (ctx.Excerpts.Count > 0)
                            {
                                foreach (var ex in ctx.Excerpts)
                                {
                                    var exCap = ex;
                                    var exStack = new StackPanel { Spacing = 2 };
                                    string head = $"[{ex.Index}]"
                                        + (!string.IsNullOrWhiteSpace(ex.Chapter) ? $" {ex.Chapter}" : "")
                                        + (ex.Later ? L10n.T(" · 未读") : "");
                                    exStack.Children.Add(L10n.Skip(new TextBlock
                                    {
                                        Text = head,
                                        FontSize = 10,
                                        FontWeight = FontWeights.SemiBold,
                                        Foreground = ThemeHelper.Brush(ex.Later ? p.Danger : tc.Accent),
                                    }));
                                    exStack.Children.Add(L10n.Skip(new TextBlock
                                    {
                                        Text = ex.Snippet,
                                        FontSize = 10.5,
                                        Foreground = ThemeHelper.Brush(p.T3),
                                        MaxLines = 2,
                                        TextTrimming = TextTrimming.CharacterEllipsis,
                                        TextWrapping = TextWrapping.Wrap,
                                    }));
                                    if (!string.IsNullOrWhiteSpace(ex.NoteText))
                                    {
                                        exStack.Children.Add(L10n.Skip(new TextBlock
                                        {
                                            Text = L10n.Tr($"想法：{ex.NoteText}", $"Thought: {ex.NoteText}"),
                                            FontSize = 10,
                                            Foreground = ThemeHelper.Brush(tc.Accent),
                                            MaxLines = 2,
                                            TextTrimming = TextTrimming.CharacterEllipsis,
                                            TextWrapping = TextWrapping.Wrap,
                                        }));
                                    }
                                    var exBtn = new Button
                                    {
                                        HorizontalAlignment = HorizontalAlignment.Stretch,
                                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                                        Padding = new Thickness(7, 4, 7, 4),
                                        CornerRadius = new CornerRadius(6),
                                        Background = ThemeHelper.Brush(p.Card),
                                        BorderThickness = new Thickness(0),
                                        UseSystemFocusVisuals = false,
                                        Content = exStack,
                                    };
                                    exBtn.Click += (_, _) => PreviewOrJumpCompanionSource(exCap);
                                    detailStack.Children.Add(exBtn);
                                }
                            }

                            bStack.Children.Add(new Border
                            {
                                CornerRadius = new CornerRadius(7),
                                Padding = new Thickness(8, 7, 8, 7),
                                Background = ThemeHelper.Brush(p.Inset),
                                BorderBrush = ThemeHelper.Brush(p.Line),
                                BorderThickness = new Thickness(1),
                                Child = detailStack,
                            });
                        }
                    }
                }

                bubble.Child = bStack;

                if (pickable)
                {
                    var pickRow = new Grid { ColumnSpacing = 8 };
                    pickRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    pickRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                    var ring = new Border
                    {
                        Width = 18,
                        Height = 18,
                        CornerRadius = new CornerRadius(9),
                        Margin = new Thickness(0, 8, 0, 0),
                        VerticalAlignment = VerticalAlignment.Top,
                        Background = isPicked ? ThemeHelper.Brush(tc.Accent) : new SolidColorBrush(Colors.Transparent),
                        BorderBrush = ThemeHelper.Brush(isPicked ? tc.Accent : p.T3),
                        BorderThickness = new Thickness(1.5),
                        Child = isPicked ? YYIcons.Make("checkmark", 10, ThemeHelper.Brush(Colors.White)) : null,
                    };
                    Grid.SetColumn(ring, 0);
                    Grid.SetColumn(bubble, 1);
                    pickRow.Children.Add(ring);
                    pickRow.Children.Add(bubble);

                    var pickWrap = new Border
                    {
                        CornerRadius = new CornerRadius(10),
                        Padding = new Thickness(4),
                        Background = isPicked ? ThemeHelper.Brush(Color.FromArgb(45, tc.Accent.R, tc.Accent.G, tc.Accent.B)) : new SolidColorBrush(Colors.Transparent),
                        Child = pickRow,
                    };
                    pickWrap.PointerPressed += (_, ev) =>
                    {
                        if (!ev.GetCurrentPoint(pickWrap).Properties.IsLeftButtonPressed) return;
                        if (!_companionPickedIds.Add(msgCap.Id))
                            _companionPickedIds.Remove(msgCap.Id);
                        RenderRightPane();
                    };
                    chatStack.Children.Add(pickWrap);
                }
                else
                {
                    chatStack.Children.Add(bubble);
                }

                // Follow-up chips under the latest assistant message
                if (!_companionPicking && !msg.IsUser && mi == _companionMessages.Count - 1 && !_companionBusy && msg.FollowUps is { Count: > 0 })
                {
                    var fuStack = new StackPanel { Spacing = 4, Margin = new Thickness(0, -2, 0, 0) };
                    foreach (var fu in msg.FollowUps.Take(3))
                    {
                        string fuCap = fu;
                        var fBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Left,
                            Height = double.NaN,
                            MinHeight = 28,
                            Padding = new Thickness(10, 5, 10, 5),
                            Content = L10n.Skip(new TextBlock
                            {
                                Text = $"↳ {fuCap}",
                                FontSize = 11.5,
                                Foreground = ThemeHelper.Brush(p.T2),
                                TextWrapping = TextWrapping.Wrap,
                            }),
                        };
                        fBtn.Click += (_, _) => _ = SendCompanionQuestionAsync(fuCap);
                        fuStack.Children.Add(fBtn);
                    }
                    chatStack.Children.Add(fuStack);
                }
            }
        }
        _companionStreamBubble = null;
        if (_companionBusy)
        {
            var streamBubble = new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(12, 9, 12, 9),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = BuildCompanionStreamingInner(_companionStreamText, _companionStreamThinking, p, tc),
            };
            _companionStreamBubble = streamBubble;
            chatStack.Children.Add(streamBubble);
        }

        var scroller = new ScrollViewer { Content = chatStack };
        _companionScroller = scroller;
        if (_companionMessages.Count > 0 || _companionBusy)
        {
            scroller.Loaded += (_, _) =>
            {
                DispatcherQueue.TryEnqueue(ScrollCompanionToBottom);
            };
        }
        Grid.SetRow(scroller, 1);
        g.Children.Add(scroller);

        if (_companionPicking)
        {
            var pickBarStack = new StackPanel { Spacing = 8 };
            var hintRow = new Grid { ColumnSpacing = 6 };
            hintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hintRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hintRow.Children.Add(new TextBlock
            {
                Text = L10n.T("可同时勾选提问与多条回答，合并存为 1 条想法"),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            });
            if (_companionPickedIds.Count > 0)
            {
                var prevBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T(_companionPreviewMerged ? "收起预览" : "预览合并"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    Padding = new Thickness(4, 0, 4, 0),
                    MinHeight = 20,
                };
                prevBtn.Click += (_, _) => { _companionPreviewMerged = !_companionPreviewMerged; RenderRightPane(); };
                Grid.SetColumn(prevBtn, 1);
                hintRow.Children.Add(prevBtn);
            }
            pickBarStack.Children.Add(hintRow);

            if (_companionPreviewMerged && _companionPickedIds.Count > 0)
            {
                string composed = ComposeCompanionThought(_companionPickedIds);
                if (!string.IsNullOrWhiteSpace(composed))
                {
                    pickBarStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        Background = ThemeHelper.Brush(p.Inset),
                        Padding = new Thickness(10, 7, 10, 7),
                        Child = new ScrollViewer
                        {
                            MaxHeight = 110,
                            Content = L10n.Skip(new TextBlock
                            {
                                Text = composed,
                                FontSize = 11.5,
                                LineHeight = 18,
                                Foreground = ThemeHelper.Brush(p.T2),
                                TextWrapping = TextWrapping.Wrap,
                                IsTextSelectionEnabled = true,
                            }),
                        },
                    });
                }
            }

            var pickFoot = new Grid { ColumnSpacing = 8 };
            pickFoot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            pickFoot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pickFoot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var cancelBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = double.NaN,
                MinHeight = 30,
                Padding = new Thickness(12, 4, 12, 4),
                Content = L10n.T("取消"),
            };
            cancelBtn.Click += (_, _) => ExitCompanionPicking();
            int nPick = _companionPickedIds.Count;
            var mergeSaveBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                Height = double.NaN,
                MinHeight = 30,
                Padding = new Thickness(12, 4, 12, 4),
                IsEnabled = nPick > 0,
                Content = nPick > 1 ? L10n.T($"合并存为想法 ({nPick})") : L10n.T($"存为想法 ({nPick})"),
            };
            mergeSaveBtn.Click += (_, _) =>
            {
                if (SaveCompanionPickedThoughts())
                    ExitCompanionPicking();
            };
            Grid.SetColumn(cancelBtn, 0);
            Grid.SetColumn(mergeSaveBtn, 2);
            pickFoot.Children.Add(cancelBtn);
            pickFoot.Children.Add(mergeSaveBtn);
            pickBarStack.Children.Add(pickFoot);

            var pickBar = new Border
            {
                Margin = new Thickness(12, 4, 12, 12),
                Padding = new Thickness(10),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Child = pickBarStack,
            };
            Grid.SetRow(pickBar, 3);
            g.Children.Add(pickBar);
            return g;
        }

        // Row 2: Undo toast (5s after clearing) + @ Book Mention Picker + / Slash Command Picker
        var row2Stack = new StackPanel { Spacing = 4 };

        if (_companionUndoSnapshot is { Count: > 0 })
        {
            var undoGrid = new Grid { ColumnSpacing = 8 };
            undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            undoGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var undoIc = YYIcons.Make("arrow-undo", 12, ThemeHelper.Brush(tc.Accent));
            undoIc.VerticalAlignment = VerticalAlignment.Center;
            undoGrid.Children.Add(undoIc);

            var undoText = new TextBlock
            {
                Text = L10n.Tr($"已清空 {_companionUndoRemovedTurns} 轮对话", $"Cleared {_companionUndoRemovedTurns} turns"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
            Grid.SetColumn(undoText, 1);
            undoGrid.Children.Add(undoText);

            var undoActBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("撤销"),
                FontSize = 11.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(tc.Accent),
                MinHeight = 24,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(5),
                VerticalAlignment = VerticalAlignment.Center,
            };
            undoActBtn.Click += (_, _) => RestoreCompanionClearedChat();
            Grid.SetColumn(undoActBtn, 2);
            undoGrid.Children.Add(undoActBtn);

            var dismissUndoBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = YYIcons.Make("xmark", 9.5, ThemeHelper.Brush(p.T3)),
                Width = 22,
                Height = 22,
                MinWidth = 22,
                MinHeight = 22,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center,
            };
            dismissUndoBtn.Click += (_, _) =>
            {
                _companionUndoTimer?.Stop();
                _companionUndoSnapshot = null;
                _companionUndoRemovedTurns = 0;
                RenderRightPane();
            };
            Grid.SetColumn(dismissUndoBtn, 3);
            undoGrid.Children.Add(dismissUndoBtn);

            row2Stack.Children.Add(new Border
            {
                Margin = new Thickness(12, 0, 12, 2),
                Padding = new Thickness(10, 6, 8, 6),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(tc.Edge),
                BorderThickness = new Thickness(1),
                Child = undoGrid,
            });
        }

        // @ Book Mention Picker popup card
        var mentionListStack = new StackPanel { Spacing = 2 };
        var mentionOuter = new StackPanel { Spacing = 4 };
        var mentionHeader = new Grid { Padding = new Thickness(6, 3, 6, 2) };
        mentionHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        mentionHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        mentionHeader.Children.Add(new TextBlock
        {
            Text = L10n.Tr("添加对照书籍", "Add books to compare"),
            FontSize = 10.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var mentionHintTb = new TextBlock
        {
            Text = L10n.Tr("↑↓ 选择 · Enter 添加", "↑↓ Select · Enter"),
            FontSize = 10,
            Foreground = ThemeHelper.Brush(p.T3),
            Opacity = 0.78,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(mentionHintTb, 1);
        mentionHeader.Children.Add(mentionHintTb);
        mentionOuter.Children.Add(mentionHeader);
        mentionOuter.Children.Add(new ScrollViewer { MaxHeight = 236, Content = mentionListStack });

        var mentionPopup = new Border
        {
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(12, 0, 12, 2),
            Padding = new Thickness(5),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = mentionOuter,
        };
        row2Stack.Children.Add(mentionPopup);

        // / Slash Command popup card
        var slashListStack = new StackPanel { Spacing = 2 };
        var slashPopup = new Border
        {
            Visibility = Visibility.Collapsed,
            Margin = new Thickness(12, 0, 12, 2),
            Padding = new Thickness(5),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = new ScrollViewer { MaxHeight = 230, Content = slashListStack },
        };
        row2Stack.Children.Add(slashPopup);

        Grid.SetRow(row2Stack, 2);
        g.Children.Add(row2Stack);

        // Unified Windows 11 Fluent 2 Composer Card (book chips + quote + borderless input + inline toolbar)
        var composerCard = new Border
        {
            Margin = new Thickness(12, 4, 12, 12),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
        };
        var composerStack = new StackPanel { Spacing = 0 };

        // Top Book Context Chips Strip (updated live without losing TextBox focus)
        var bookChipsPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var bookChipsScroller = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(8, 8, 8, 6),
            Content = bookChipsPanel,
        };
        var bookChipsDivider = new Border
        {
            Height = 1,
            Background = ThemeHelper.Brush(p.Line),
            Opacity = 0.48,
            Margin = new Thickness(10, 0, 10, 0),
        };
        var bookChipsOuter = new StackPanel { Spacing = 0 };
        bookChipsOuter.Children.Add(bookChipsScroller);
        bookChipsOuter.Children.Add(bookChipsDivider);
        composerStack.Children.Add(bookChipsOuter);

        if (!string.IsNullOrWhiteSpace(_companionQuote))
        {
            var quoteGrid = new Grid
            {
                Padding = new Thickness(10, 8, 6, 7),
                ColumnSpacing = 6,
            };
            quoteGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            quoteGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var quoteInner = new Border
            {
                BorderBrush = ThemeHelper.Brush(tc.Accent),
                BorderThickness = new Thickness(2, 0, 0, 0),
                Padding = new Thickness(8, 1, 0, 1),
                Child = L10n.Skip(new TextBlock
                {
                    Text = _companionQuote,
                    FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                    FontSize = 11.5,
                    LineHeight = 17,
                    Foreground = ThemeHelper.Brush(p.T2),
                    MaxLines = 2,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    TextWrapping = TextWrapping.Wrap,
                }),
            };
            var clearQuoteBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = YYIcons.Make("xmark", 9.5, ThemeHelper.Brush(p.T3)),
                Width = 22,
                Height = 22,
                MinWidth = 22,
                MinHeight = 22,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(4),
                VerticalAlignment = VerticalAlignment.Center,
            };
            ToolTipService.SetToolTip(clearQuoteBtn, L10n.T("不带这句"));
            clearQuoteBtn.Click += (_, _) =>
            {
                _companionQuote = null;
                _companionQuoteAnchor = null;
                RenderRightPane();
            };
            Grid.SetColumn(quoteInner, 0);
            Grid.SetColumn(clearQuoteBtn, 1);
            quoteGrid.Children.Add(quoteInner);
            quoteGrid.Children.Add(clearQuoteBtn);
            composerStack.Children.Add(quoteGrid);
            composerStack.Children.Add(new Border
            {
                Height = 1,
                Background = ThemeHelper.Brush(p.Line),
                Opacity = 0.55,
                Margin = new Thickness(10, 0, 10, 0),
            });
        }

        string ComputeInputPlaceholder()
        {
            if (_companionContextBookIds.Count > 1)
                return L10n.Tr($"对照这 {_companionContextBookIds.Count} 本书提问，或输入 / …", $"Compare these {_companionContextBookIds.Count} books, or type / …");
            return _companionMessages.Count == 0
                ? L10n.Tr("问问这本书… / 指令  @ 加书对照", "Ask about this book… / commands  @ compare")
                : L10n.Tr("继续问… / 指令  @ 加书对照", "Ask a follow-up… / commands  @ compare");
        }

        var inputBox = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            Text = YYChrome.NormalizeNewlines(_companionDraft),
            PlaceholderText = ComputeInputPlaceholder(),
            PlaceholderForeground = ThemeHelper.Brush(p.T3),
            Foreground = ThemeHelper.Brush(p.T1),
            MinHeight = 38,
            MaxHeight = 120,
            FontSize = 12.5,
            Padding = new Thickness(11, 8, 11, 4),
            VerticalAlignment = VerticalAlignment.Stretch,
            UseSystemFocusVisuals = false,
        };
        YYChrome.StripTextBoxChrome(inputBox);
        ScrollViewer.SetVerticalScrollBarVisibility(inputBox, ScrollBarVisibility.Auto);

        Color focusBorderColor = Color.FromArgb(dark ? (byte)195 : (byte)170, tc.Accent.R, tc.Accent.G, tc.Accent.B);
        inputBox.GotFocus += (_, _) => composerCard.BorderBrush = ThemeHelper.Brush(focusBorderColor);
        inputBox.LostFocus += (_, _) => composerCard.BorderBrush = ThemeHelper.Brush(p.Line);
        composerStack.Children.Add(inputBox);

        void RefreshBookChips()
        {
            bookChipsPanel.Children.Clear();
            var attached = ResolveCompanionContextBooks();
            bookChipsOuter.Visibility = attached.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            inputBox.PlaceholderText = ComputeInputPlaceholder();
            if (attached.Count == 0) return;

            if (attached.Count > 1)
            {
                bookChipsPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(5),
                    Background = ThemeHelper.Brush(tc.Soft),
                    BorderBrush = ThemeHelper.Brush(tc.Edge),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(7, 3, 7, 3),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock
                    {
                        Text = L10n.Tr($"{attached.Count} 本对照", $"{attached.Count} books"),
                        FontSize = 10.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    },
                });
            }

            foreach (var bk in attached)
            {
                var bkCap = bk;
                bool isCurrent = string.Equals(bk.Id, _bookId, StringComparison.Ordinal);
                int pct = (int)Math.Round(Math.Clamp(bk.Progress, 0f, 1f) * 100);
                string subLine = isCurrent
                    ? L10n.Tr($"本书 · {ResolveCurrentChapterTitle()}", $"Current · {ResolveCurrentChapterTitle()}")
                    : string.Join(" · ", new[]
                    {
                        bk.Authors.FirstOrDefault(),
                        pct >= 99 ? L10n.Tr("已读完", "Finished") : (pct > 0 ? L10n.Tr($"已读 {pct}%", $"{pct}% read") : L10n.Tr("未开始", "Unread")),
                    }.Where(s => !string.IsNullOrWhiteSpace(s)));

                var chipGrid = new Grid { ColumnSpacing = 6, VerticalAlignment = VerticalAlignment.Center };
                chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var cover = BookVisuals.CreateCoverView(bk, 20, 28, dark);
                cover.VerticalAlignment = VerticalAlignment.Center;
                chipGrid.Children.Add(cover);

                var metaStack = new StackPanel { Spacing = 0, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 148 };
                metaStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = bk.Title,
                    FontSize = 11.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                metaStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = subLine,
                    FontSize = 10,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                Grid.SetColumn(metaStack, 1);
                chipGrid.Children.Add(metaStack);

                var removeChipBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = YYIcons.Make("xmark", 8.5, ThemeHelper.Brush(p.T3)),
                    Width = 20,
                    Height = 20,
                    MinWidth = 20,
                    MinHeight = 20,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(4),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                ToolTipService.SetToolTip(removeChipBtn, L10n.Tr("移除这本书", "Remove book"));
                removeChipBtn.Click += (_, _) =>
                {
                    _companionContextBookIds.Remove(bkCap.Id);
                    RefreshBookChips();
                };
                Grid.SetColumn(removeChipBtn, 2);
                chipGrid.Children.Add(removeChipBtn);

                bookChipsPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(5, 4, 4, 4),
                    Child = chipGrid,
                });
            }
            UiTypography.ApplyTree(bookChipsPanel);
        }
        RefreshBookChips();

        // Inline bottom toolbar inside the composer card:
        // [@] [/] | [flat access-permission trigger ▾] [provider/model ▾] [↑ Send]
        var toolRow = new Grid
        {
            Padding = new Thickness(7, 2, 7, 7),
            ColumnSpacing = 3,
        };
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 0: @
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 1: /
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 2: hairline
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 3: access permission
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) }); // 4: model
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 5: offline voice mic
        toolRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto }); // 6: send

        var mentionGlyph = new TextBlock
        {
            Text = "@",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        var mentionBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Width = 26,
            MinWidth = 26,
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
            Content = mentionGlyph,
        };
        ToolTipService.SetToolTip(mentionBtn, L10n.Tr("拉入其他书对照 (@)", "Compare with another book (@)"));
        AutomationProperties.SetName(mentionBtn, L10n.Tr("添加对照书籍", "Add book to compare"));

        var slashGlyph = new TextBlock
        {
            Text = "/",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        var slashBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Width = 26,
            MinWidth = 26,
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
            Content = slashGlyph,
        };
        ToolTipService.SetToolTip(slashBtn, L10n.T("快捷指令 (/)"));
        AutomationProperties.SetName(slashBtn, L10n.T("快捷指令 (/)"));

        var toolDivider = new Border
        {
            Width = 1,
            Height = 13,
            Margin = new Thickness(2, 0, 2, 0),
            Background = ThemeHelper.Brush(p.Line),
            Opacity = 0.85,
            VerticalAlignment = VerticalAlignment.Center,
        };

        // Flat, borderless access-permission trigger (semantic amber-rust when elevated, no filled pill blob)
        Color amberColor = CompanionAmberColor(dark);
        bool isScopeElevated = IsWholeScope(_companionScope);
        Color scopeFgColor = isScopeElevated ? amberColor : p.T2;
        Color scopeChevColor = isScopeElevated
            ? Color.FromArgb(215, amberColor.R, amberColor.G, amberColor.B)
            : p.T3;
        string scopeIconKey = _companionScope switch
        {
            CompanionClient.CompanionUserScope.WholeOnce => "lock-open",
            CompanionClient.CompanionUserScope.Whole => "alert-triangle",
            _ => "shield",
        };
        string scopeTriggerLabel = _companionScope switch
        {
            CompanionClient.CompanionUserScope.WholeOnce => L10n.Tr("仅本次查全书", "Whole once"),
            CompanionClient.CompanionUserScope.Whole => L10n.Tr("本书查全书", "Whole book"),
            _ => summary is { CoveredSections: > 0 }
                ? L10n.Tr($"仅限已读 · {summary.CoveredSections} 节", $"Read only · {summary.CoveredSections} ch")
                : L10n.Tr("仅限已读", "Read only"),
        };

        var scopeTriggerInner = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 4,
            VerticalAlignment = VerticalAlignment.Center,
        };
        scopeTriggerInner.Children.Add(YYIcons.Make(scopeIconKey, 12, ThemeHelper.Brush(scopeFgColor)));
        scopeTriggerInner.Children.Add(L10n.Skip(new TextBlock
        {
            Text = scopeTriggerLabel,
            FontSize = 11.5,
            FontWeight = isScopeElevated ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = ThemeHelper.Brush(scopeFgColor),
            MaxWidth = 128,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        scopeTriggerInner.Children.Add(YYIcons.Make("chevron-down", 8.5, ThemeHelper.Brush(scopeChevColor)));

        var scopeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = double.NaN,
            MinHeight = 26,
            Padding = new Thickness(6, 3, 5, 3),
            CornerRadius = new CornerRadius(6),
            VerticalAlignment = VerticalAlignment.Center,
            Content = scopeTriggerInner,
        };
        ToolTipService.SetToolTip(scopeBtn, L10n.Tr("选择正文访问权限（防剧透 / 全书）", "Text access scope (spoiler guard / whole book)"));
        AutomationProperties.SetName(scopeBtn, scopeTriggerLabel);
        scopeBtn.Click += (_, _) => ShowCompanionScopeFlyout(scopeBtn, dark);

        string provName = CompanionClient.FindPreset(_library.Prefs.AiProvider)?.Name
            ?? (_library.Prefs.AiCustomProviderNames.TryGetValue(_library.Prefs.AiProvider, out var cn) && !string.IsNullOrWhiteSpace(cn) ? cn : _library.Prefs.AiProvider);
        string shortModel = string.IsNullOrWhiteSpace(_library.Prefs.AiModel) ? provName : _library.Prefs.AiModel.Split('/').Last();

        var modelInner = new Grid { ColumnSpacing = 5, VerticalAlignment = VerticalAlignment.Center };
        modelInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        modelInner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        modelInner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        FrameworkElement modelLead = ThemeHelper.CreateBrandLogoImage(_library.Prefs.AiProvider, dark, 12)
            ?? YYIcons.Make("sparkle", 11, ThemeHelper.Brush(tc.Accent));
        modelLead.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(modelLead, 0);
        modelInner.Children.Add(modelLead);

        var modelLabelTb = L10n.Skip(new TextBlock
        {
            Text = shortModel,
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T2),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(modelLabelTb, 1);
        modelInner.Children.Add(modelLabelTb);

        var modelChev = YYIcons.Make("chevron-down", 8.5, ThemeHelper.Brush(p.T3));
        modelChev.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(modelChev, 2);
        modelInner.Children.Add(modelChev);

        var modelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Height = double.NaN,
            MinHeight = 26,
            Padding = new Thickness(6, 3, 5, 3),
            CornerRadius = new CornerRadius(6),
            Content = modelInner,
        };
        ToolTipService.SetToolTip(modelBtn, L10n.T("切换服务商与模型"));
        AutomationProperties.SetName(modelBtn, L10n.T("切换服务商与模型"));
        modelBtn.Click += (_, _) => ShowCompanionModelSwitcherFlyout(modelBtn, dark);

        var sendTc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var sendOnAccent = ThemeHelper.OnAccentFill(sendTc.Fill);
        var sendBp = ThemeHelper.ButtonPalette(_library.Prefs.Tint.Id, dark);
        var sendIcon = _companionBusy
            ? (FrameworkElement)new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(sendBp.DangerInk) }
            : YYIcons.Make("arrow-up", 13, ThemeHelper.Brush(sendOnAccent));
        sendIcon.VerticalAlignment = VerticalAlignment.Center;
        var sendBtn = new Button
        {
            Style = (Style)Application.Current.Resources[_companionBusy ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"],
            Width = 28,
            MinWidth = 28,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(1),
            Background = ThemeHelper.Brush(_companionBusy ? p.Card : sendTc.Fill),
            BorderBrush = ThemeHelper.Brush(_companionBusy ? sendBp.DangerStroke : sendTc.Fill),
            VerticalAlignment = VerticalAlignment.Center,
            Content = sendIcon,
        };
        ToolTipService.SetToolTip(sendBtn, _companionBusy ? L10n.Tr("停止生成", "Stop generating") : L10n.T("Enter 发送 · Shift+Enter 换行"));
        AutomationProperties.SetName(sendBtn, _companionBusy ? L10n.Tr("停止生成", "Stop generating") : L10n.T("发送"));

        var matchedSlashCmds = new List<CompanionSlashCmd>();
        var slashItemButtons = new List<Button>();
        int slashSelectedIdx = 0;

        var matchedMentionBooks = new List<BookSummary>();
        var mentionItemButtons = new List<Button>();
        int mentionSelectedIdx = 0;
        CompanionMentionMatch? activeMentionMatch = null;
        bool suppressingInputChanged = false;

        static bool IsImmediateControlSlash(string raw)
        {
            string t = raw.Trim();
            if (!t.StartsWith('/') && !t.StartsWith('／')) return false;
            string body = t[1..].Trim();
            int sp = body.IndexOfAny([' ', '\t', '\r', '\n']);
            string token = (sp >= 0 ? body[..sp] : body).ToLowerInvariant();
            return token is "clear" or "settings" or "model" or "read" or "whole";
        }

        void SyncPopupButtonVisuals()
        {
            bool slashOpen = slashPopup.Visibility == Visibility.Visible;
            slashBtn.Background = slashOpen ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);
            slashGlyph.Foreground = ThemeHelper.Brush(slashOpen ? tc.Accent : p.T2);

            bool mentionOpen = mentionPopup.Visibility == Visibility.Visible;
            mentionBtn.Background = mentionOpen ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);
            mentionGlyph.Foreground = ThemeHelper.Brush(mentionOpen ? tc.Accent : p.T2);
        }

        void UpdateSendEnabled()
        {
            if (_companionBusy)
            {
                sendBtn.IsEnabled = true;
                return;
            }
            string q = (inputBox.Text ?? "").Trim();
            sendBtn.IsEnabled = !string.IsNullOrEmpty(q);
        }

        void RefreshSlashHighlight()
        {
            for (int i = 0; i < slashItemButtons.Count; i++)
            {
                bool active = i == slashSelectedIdx;
                slashItemButtons[i].Background = active ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);
            }
        }

        void RefreshMentionHighlight()
        {
            for (int i = 0; i < mentionItemButtons.Count; i++)
            {
                bool active = i == mentionSelectedIdx;
                mentionItemButtons[i].Background = active ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);
            }
        }

        void HideSlashPopup()
        {
            slashPopup.Visibility = Visibility.Collapsed;
            matchedSlashCmds.Clear();
            slashItemButtons.Clear();
            slashSelectedIdx = 0;
            SyncPopupButtonVisuals();
        }

        void HideMentionPopup()
        {
            mentionPopup.Visibility = Visibility.Collapsed;
            matchedMentionBooks.Clear();
            mentionItemButtons.Clear();
            mentionSelectedIdx = 0;
            activeMentionMatch = null;
            SyncPopupButtonVisuals();
        }

        void PickMentionBook(BookSummary book)
        {
            var matchToRemove = activeMentionMatch;
            HideMentionPopup();
            if (!_companionContextBookIds.Contains(book.Id, StringComparer.Ordinal))
                _companionContextBookIds.Add(book.Id);
            RefreshBookChips();

            if (matchToRemove is { } m)
            {
                string raw = inputBox.Text ?? "";
                var (nextText, nextCaret) = CompanionMention.RemoveMatch(raw, m);
                suppressingInputChanged = true;
                inputBox.Text = nextText;
                inputBox.SelectionStart = Math.Clamp(nextCaret, 0, nextText.Length);
                suppressingInputChanged = false;
                _companionDraft = YYChrome.GetNormalizedText(inputBox);
                UpdateSendEnabled();
            }
            inputBox.Focus(FocusState.Programmatic);
        }

        void PopulateMentionPopup(string query, CompanionMentionMatch? match)
        {
            HideSlashPopup();
            mentionListStack.Children.Clear();
            matchedMentionBooks.Clear();
            mentionItemButtons.Clear();
            mentionSelectedIdx = 0;
            activeMentionMatch = match;

            var shelf = _library.GetShelfBooks().ToList();
            if (_detail?.Summary is { } curSummary && shelf.All(b => !string.Equals(b.Id, curSummary.Id, StringComparison.Ordinal)))
                shelf.Insert(0, curSummary);

            var filtered = CompanionMention.FilterBooks(shelf, _bookId, query, limit: 16);
            if (filtered.Count == 0)
            {
                mentionListStack.Children.Add(new TextBlock
                {
                    Text = string.IsNullOrWhiteSpace(query)
                        ? L10n.Tr("书架中暂无其他可对照的电子书", "No other readable books on your shelf")
                        : L10n.Tr($"未找到匹配「{query}」的书", $"No books matching \"{query}\""),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(8, 8, 8, 8),
                });
                UiTypography.ApplyTree(mentionListStack);
                mentionPopup.Visibility = Visibility.Visible;
                SyncPopupButtonVisuals();
                return;
            }

            bool addedShelfHeader = false;
            for (int bi = 0; bi < filtered.Count; bi++)
            {
                var bookCap = filtered[bi];
                int idxCap = bi;
                bool isCurrent = string.Equals(bookCap.Id, _bookId, StringComparison.Ordinal);

                if (bi == 0 && isCurrent)
                {
                    mentionListStack.Children.Add(new TextBlock
                    {
                        Text = L10n.Tr("当前阅读", "Current book"),
                        FontSize = 10,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T3),
                        Margin = new Thickness(8, 2, 8, 2),
                    });
                }
                else if (!isCurrent && !addedShelfHeader)
                {
                    addedShelfHeader = true;
                    mentionListStack.Children.Add(new TextBlock
                    {
                        Text = L10n.Tr("书架", "Library"),
                        FontSize = 10,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T3),
                        Margin = new Thickness(8, bi > 0 ? 5 : 2, 8, 2),
                    });
                }

                matchedMentionBooks.Add(bookCap);
                bool alreadyAdded = _companionContextBookIds.Contains(bookCap.Id, StringComparer.Ordinal);
                int pct = (int)Math.Round(Math.Clamp(bookCap.Progress, 0f, 1f) * 100);
                string metaLine = string.Join(" · ", new[]
                {
                    bookCap.Authors.FirstOrDefault(),
                    pct >= 99 ? L10n.Tr("已读完", "Finished") : (pct > 0 ? L10n.Tr($"已读 {pct}%", $"{pct}% read") : L10n.Tr("未开始", "Unread")),
                }.Where(s => !string.IsNullOrWhiteSpace(s)));

                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var cov = BookVisuals.CreateCoverView(bookCap, 22, 30, dark);
                cov.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(cov);

                var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                meta.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = bookCap.Title,
                    FontSize = 12,
                    FontWeight = alreadyAdded ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                if (!string.IsNullOrWhiteSpace(metaLine))
                {
                    meta.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = metaLine,
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                }
                Grid.SetColumn(meta, 1);
                row.Children.Add(meta);

                if (alreadyAdded)
                {
                    var badge = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                    badge.Children.Add(YYIcons.Make("checkmark", 10.5, ThemeHelper.Brush(tc.Accent)));
                    badge.Children.Add(new TextBlock
                    {
                        Text = L10n.Tr("已加入", "Added"),
                        FontSize = 10.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(tc.Accent),
                    });
                    Grid.SetColumn(badge, 2);
                    row.Children.Add(badge);
                }

                var itemBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Background = idxCap == 0 ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(7, 5, 8, 5),
                    UseSystemFocusVisuals = false,
                    Content = row,
                };
                itemBtn.PointerEntered += (_, _) =>
                {
                    mentionSelectedIdx = idxCap;
                    RefreshMentionHighlight();
                };
                itemBtn.Click += (_, _) => PickMentionBook(bookCap);
                mentionItemButtons.Add(itemBtn);
                mentionListStack.Children.Add(itemBtn);
            }

            UiTypography.ApplyTree(mentionListStack);
            mentionPopup.Visibility = Visibility.Visible;
            SyncPopupButtonVisuals();
        }

        void ExecuteSlashItem(CompanionSlashCmd cmd)
        {
            HideSlashPopup();
            _companionDraft = "";
            inputBox.Text = "";
            UpdateSendEnabled();
            _ = ExecuteCompanionInputAsync("/" + cmd.Name, modelBtn, dark);
        }

        void PopulateSlashPopup(string filterText)
        {
            HideMentionPopup();
            slashListStack.Children.Clear();
            matchedSlashCmds.Clear();
            slashItemButtons.Clear();
            slashSelectedIdx = 0;

            string q = filterText.Trim().TrimStart('/', '／');
            int spIdx = q.IndexOfAny([' ', '\t']);
            if (spIdx >= 0) q = q[..spIdx];

            var allCmds = GetAllCompanionSlashCommands();
            var matched = string.IsNullOrEmpty(q)
                ? allCmds
                : allCmds.Where(c =>
                    c.Name.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || c.Title.Contains(q, StringComparison.OrdinalIgnoreCase)
                    || c.Keywords.Any(k => k.Contains(q, StringComparison.OrdinalIgnoreCase))).ToArray();

            if (matched.Length == 0)
            {
                HideSlashPopup();
                return;
            }

            for (int ci = 0; ci < matched.Length; ci++)
            {
                var cCap = matched[ci];
                int idxCap = ci;
                matchedSlashCmds.Add(cCap);

                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var ic = YYIcons.Make(cCap.Icon, 12.5, ThemeHelper.Brush(tc.Accent));
                ic.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(ic);

                var cmdNameTb = L10n.Skip(new TextBlock
                {
                    Text = $"/{cCap.Name}",
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(cmdNameTb, 1);
                row.Children.Add(cmdNameTb);

                var cmdDescTb = L10n.Skip(new TextBlock
                {
                    Text = cCap.CustomPrompt is not null
                        ? $"{cCap.Title} · {L10n.T(cCap.Subtitle)}"
                        : $"{L10n.T(cCap.Title)} · {L10n.T(cCap.Subtitle)}",
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(cmdDescTb, 2);
                row.Children.Add(cmdDescTb);

                var itemBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Background = idxCap == 0 ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(8, 5, 8, 5),
                    UseSystemFocusVisuals = false,
                    Content = row,
                };
                itemBtn.PointerEntered += (_, _) =>
                {
                    slashSelectedIdx = idxCap;
                    RefreshSlashHighlight();
                };
                itemBtn.Click += (_, _) => ExecuteSlashItem(cCap);
                slashItemButtons.Add(itemBtn);
                slashListStack.Children.Add(itemBtn);
            }
            UiTypography.ApplyTree(slashListStack);
            slashPopup.Visibility = Visibility.Visible;
            SyncPopupButtonVisuals();
        }

        openMentionPickerAction = () =>
        {
            PopulateMentionPopup("", null);
            inputBox.Focus(FocusState.Programmatic);
        };

        mentionBtn.Click += (_, _) =>
        {
            if (mentionPopup.Visibility == Visibility.Visible)
            {
                HideMentionPopup();
                return;
            }
            PopulateMentionPopup("", null);
            inputBox.Focus(FocusState.Programmatic);
        };

        slashBtn.Click += (_, _) =>
        {
            if (slashPopup.Visibility == Visibility.Visible)
            {
                HideSlashPopup();
                return;
            }
            PopulateSlashPopup("");
            inputBox.Focus(FocusState.Programmatic);
        };

        inputBox.TextChanged += (_, _) =>
        {
            if (suppressingInputChanged) return;
            _companionDraft = YYChrome.GetNormalizedText(inputBox);
            UpdateSendEnabled();

            string rawText = inputBox.Text ?? "";
            int caret = inputBox.SelectionStart;
            if (CompanionMention.FindActiveMatch(rawText, caret) is { } mentionMatch)
            {
                PopulateMentionPopup(mentionMatch.Query, mentionMatch);
                return;
            }
            if (mentionPopup.Visibility == Visibility.Visible)
                HideMentionPopup();

            string t = _companionDraft.TrimStart();
            if (t.StartsWith('/') || t.StartsWith('／'))
            {
                if (!t.Contains(' ') && !t.Contains('\n'))
                    PopulateSlashPopup(t);
                else
                    HideSlashPopup();
            }
            else
            {
                HideSlashPopup();
            }
        };

        void Submit()
        {
            string q = YYChrome.GetNormalizedText(inputBox).Trim();
            if (string.IsNullOrEmpty(q)) return;
            if (_companionBusy && !IsImmediateControlSlash(q)) return;
            HideMentionPopup();
            HideSlashPopup();
            _companionDraft = "";
            inputBox.Text = "";
            UpdateSendEnabled();
            _ = ExecuteCompanionInputAsync(q, modelBtn, dark);
        }

        sendBtn.Click += (_, _) =>
        {
            if (_companionBusy) CancelCompanionTurn();
            else Submit();
        };
        inputBox.PreviewKeyDown += (_, e) =>
        {
            if (mentionPopup.Visibility == Visibility.Visible)
            {
                if (e.Key == VirtualKey.Escape)
                {
                    HideMentionPopup();
                    e.Handled = true;
                    return;
                }
                if (matchedMentionBooks.Count > 0)
                {
                    if (e.Key == VirtualKey.Down)
                    {
                        mentionSelectedIdx = (mentionSelectedIdx + 1) % matchedMentionBooks.Count;
                        RefreshMentionHighlight();
                        e.Handled = true;
                        return;
                    }
                    if (e.Key == VirtualKey.Up)
                    {
                        mentionSelectedIdx = (mentionSelectedIdx - 1 + matchedMentionBooks.Count) % matchedMentionBooks.Count;
                        RefreshMentionHighlight();
                        e.Handled = true;
                        return;
                    }
                    if (e.Key == VirtualKey.Tab)
                    {
                        PickMentionBook(matchedMentionBooks[Math.Clamp(mentionSelectedIdx, 0, matchedMentionBooks.Count - 1)]);
                        e.Handled = true;
                        return;
                    }
                    if (e.Key == VirtualKey.Enter)
                    {
                        bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
                        if (!shift)
                        {
                            PickMentionBook(matchedMentionBooks[Math.Clamp(mentionSelectedIdx, 0, matchedMentionBooks.Count - 1)]);
                            e.Handled = true;
                            return;
                        }
                    }
                }
            }
            else if (slashPopup.Visibility == Visibility.Visible && matchedSlashCmds.Count > 0)
            {
                if (e.Key == VirtualKey.Down)
                {
                    slashSelectedIdx = (slashSelectedIdx + 1) % matchedSlashCmds.Count;
                    RefreshSlashHighlight();
                    e.Handled = true;
                    return;
                }
                if (e.Key == VirtualKey.Up)
                {
                    slashSelectedIdx = (slashSelectedIdx - 1 + matchedSlashCmds.Count) % matchedSlashCmds.Count;
                    RefreshSlashHighlight();
                    e.Handled = true;
                    return;
                }
                if (e.Key == VirtualKey.Tab)
                {
                    var picked = matchedSlashCmds[Math.Clamp(slashSelectedIdx, 0, matchedSlashCmds.Count - 1)];
                    inputBox.Text = picked.TakesArg ? $"/{picked.Name} " : $"/{picked.Name}";
                    inputBox.SelectionStart = inputBox.Text.Length;
                    HideSlashPopup();
                    e.Handled = true;
                    return;
                }
                if (e.Key == VirtualKey.Escape)
                {
                    HideSlashPopup();
                    e.Handled = true;
                    return;
                }
                if (e.Key == VirtualKey.Enter)
                {
                    bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
                    if (!shift)
                    {
                        var picked = matchedSlashCmds[Math.Clamp(slashSelectedIdx, 0, matchedSlashCmds.Count - 1)];
                        ExecuteSlashItem(picked);
                        e.Handled = true;
                        return;
                    }
                }
            }
            else if (e.Key == VirtualKey.Back
                && inputBox.SelectionStart == 0
                && inputBox.SelectionLength == 0
                && string.IsNullOrEmpty(inputBox.Text)
                && _companionContextBookIds.Count > 1)
            {
                _companionContextBookIds.RemoveAt(_companionContextBookIds.Count - 1);
                RefreshBookChips();
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Enter)
            {
                bool shift = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
                if (!shift)
                {
                    Submit();
                    e.Handled = true;
                }
            }
        };

        UpdateSendEnabled();

        var voiceMicBtn = OfflineVoiceControls.CreateMicButton(
            _library,
            _detail?.Summary?.Language ?? "auto",
            dark,
            spoken =>
            {
                string cur = inputBox.Text ?? "";
                inputBox.Text = string.IsNullOrWhiteSpace(cur)
                    ? spoken
                    : (cur.EndsWith(' ') || cur.EndsWith('\n') ? cur + spoken : $"{cur} {spoken}");
                inputBox.SelectionStart = inputBox.Text.Length;
                UpdateSendEnabled();
            },
            size: 26);
        voiceMicBtn.Visibility = _companionBusy ? Visibility.Collapsed : Visibility.Visible;

        Grid.SetColumn(mentionBtn, 0);
        Grid.SetColumn(slashBtn, 1);
        Grid.SetColumn(toolDivider, 2);
        Grid.SetColumn(scopeBtn, 3);
        Grid.SetColumn(modelBtn, 4);
        Grid.SetColumn(voiceMicBtn, 5);
        Grid.SetColumn(sendBtn, 6);
        toolRow.Children.Add(mentionBtn);
        toolRow.Children.Add(slashBtn);
        toolRow.Children.Add(toolDivider);
        toolRow.Children.Add(scopeBtn);
        toolRow.Children.Add(modelBtn);
        toolRow.Children.Add(voiceMicBtn);
        toolRow.Children.Add(sendBtn);
        composerStack.Children.Add(toolRow);

        composerCard.Child = composerStack;
        if (_library.Companion.IsCurrentProviderPaidCloud && !_library.Prefs.CompanionCloudDisclosed)
        {
            var bottomWrap = new StackPanel { Spacing = 4 };
            bottomWrap.Children.Add(composerCard);
            bottomWrap.Children.Add(new TextBlock
            {
                Text = L10n.Tr("首次使用云端模型提示：发送提问时仅会把本次授权范围内检索到的原文片段与获准查阅的划线和想法发往你所选服务商。", "First-time cloud notice: only passages and authorized highlights/thoughts retrieved within your scope are sent to your chosen provider."),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(14, 0, 14, 10),
            });
            composerCard.Margin = new Thickness(12, 4, 12, 2);
            Grid.SetRow(bottomWrap, 3);
            g.Children.Add(bottomWrap);
        }
        else
        {
            Grid.SetRow(composerCard, 3);
            g.Children.Add(composerCard);
        }

        return g;
    }

    private void ShowCompanionDisplayModeFlyout(FrameworkElement anchor, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Flyout? flyoutRef = null;

        var host = new StackPanel
        {
            Spacing = 2,
            Width = 236,
            Padding = new Thickness(6),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, dark, _library.Prefs.Tint);

        var head = new Grid { Padding = new Thickness(8, 5, 8, 6) };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(new TextBlock
        {
            Text = L10n.Tr("显示方式", "Display mode"),
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var dblHint = new TextBlock
        {
            Text = L10n.Tr("双击标题栏", "Double-click header"),
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(p.T3),
            Opacity = 0.78,
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(dblHint, 1);
        head.Children.Add(dblHint);
        host.Children.Add(head);

        Button BuildModeRow(string iconKey, string title, string desc, bool selected, CompanionDisplayMode targetMode)
        {
            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var ic = YYIcons.Make(iconKey, 16, ThemeHelper.Brush(selected ? tc.Accent : p.T2));
            ic.HorizontalAlignment = HorizontalAlignment.Center;
            ic.VerticalAlignment = VerticalAlignment.Center;
            rowGrid.Children.Add(ic);

            var txt = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(title),
                FontSize = 12.5,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(desc),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(txt, 1);
            rowGrid.Children.Add(txt);

            if (selected)
            {
                var chk = YYIcons.Make("checkmark", 12, ThemeHelper.Brush(tc.Accent));
                chk.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(chk, 2);
                rowGrid.Children.Add(chk);
            }

            Color restBg = selected
                ? Color.FromArgb(dark ? (byte)26 : (byte)18, tc.Accent.R, tc.Accent.G, tc.Accent.B)
                : Colors.Transparent;
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(9, 7, 9, 7),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(restBg),
                Content = rowGrid,
            };
            btn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                SetCompanionDisplayMode(targetMode);
            };
            return btn;
        }

        host.Children.Add(BuildModeRow(
            "panel-right",
            "侧边栏",
            "贴右停靠，正文自动让位",
            _companionMode == CompanionDisplayMode.Sidebar,
            CompanionDisplayMode.Sidebar));
        host.Children.Add(BuildModeRow(
            "panel-float",
            "悬浮窗口",
            "自由拖动，支持八向缩放",
            _companionMode == CompanionDisplayMode.Floating,
            CompanionDisplayMode.Floating));

        flyoutRef = new Flyout
        {
            Placement = FlyoutPlacementMode.BottomEdgeAlignedRight,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        ShowCompanionFlyout(flyoutRef, anchor);
    }

    private void ShowCompanionMoreFlyout(FrameworkElement anchor, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        Flyout? flyoutRef = null;

        var host = new StackPanel
        {
            Spacing = 2,
            Width = 188,
            Padding = new Thickness(5),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, dark, _library.Prefs.Tint);

        Button BuildActionItem(string iconKey, string label, bool enabled, Action onClick)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 9, VerticalAlignment = VerticalAlignment.Center };
            row.Children.Add(YYIcons.Make(iconKey, 13, ThemeHelper.Brush(enabled ? p.T2 : p.T3)));
            row.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 12.5,
                Foreground = ThemeHelper.Brush(enabled ? p.T1 : p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(9, 7, 9, 7),
                CornerRadius = new CornerRadius(6),
                IsEnabled = enabled,
                Content = row,
            };
            btn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                onClick();
            };
            return btn;
        }

        bool canPick = _companionMessages.Any(m => !m.IsError && !m.IsIncomplete);
        host.Children.Add(BuildActionItem("checklist", "多选存为想法", canPick, () =>
        {
            _companionPicking = true;
            _companionPickedIds.Clear();
            _companionPreviewMerged = false;
            RenderRightPane();
        }));
        host.Children.Add(new Border
        {
            Height = 1,
            Background = ThemeHelper.Brush(p.Line),
            Opacity = 0.65,
            Margin = new Thickness(6, 3, 6, 3),
        });
        host.Children.Add(BuildActionItem("gear", "书伴设置…", true, () => _ownerWindow.ShowSettings("companion")));

        flyoutRef = new Flyout
        {
            Placement = FlyoutPlacementMode.BottomEdgeAlignedRight,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        ShowCompanionFlyout(flyoutRef, anchor);
    }

    private void ShowCompanionScopeFlyout(FrameworkElement anchor, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Color amber = CompanionAmberColor(dark);
        var prevSummary = _companionCoverageSummary;
        try
        {
            var loaded = _library.Core.ReadCoverageSummary(_bookId, CompanionUiLang());
            ApplyCompanionCoverageSummary(loaded);
        }
        catch { }
        var summary = _companionCoverageSummary;
        bool summaryChanged = !CompanionStudioService.CoverageSummariesEqual(prevSummary, summary);
        Flyout? flyoutRef = null;

        var host = new StackPanel
        {
            Spacing = 2,
            Width = 276,
            Padding = new Thickness(6),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, dark, _library.Prefs.Tint);

        var head = new Grid { Padding = new Thickness(8, 5, 8, 6) };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(new TextBlock
        {
            Text = L10n.Tr("正文访问权限", "Text access scope"),
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (summary is { TotalSections: > 0 })
        {
            var covCountTb = L10n.Skip(new TextBlock
            {
                Text = L10n.Tr($"{summary.CoveredSections}/{summary.TotalSections} 节已读", $"{summary.CoveredSections}/{summary.TotalSections} read"),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                Opacity = 0.82,
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(covCountTb, 1);
            head.Children.Add(covCountTb);
        }
        host.Children.Add(head);

        Button BuildScopeRow(
            string iconKey,
            string title,
            string desc,
            bool selected,
            bool elevated,
            CompanionClient.CompanionUserScope targetScope)
        {
            Color accentForRow = elevated ? amber : tc.Accent;
            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var ic = YYIcons.Make(iconKey, 14, ThemeHelper.Brush(selected ? accentForRow : (elevated ? amber : p.T2)));
            ic.HorizontalAlignment = HorizontalAlignment.Center;
            ic.VerticalAlignment = VerticalAlignment.Center;
            rowGrid.Children.Add(ic);

            var txt = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(title),
                FontSize = 12.5,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(selected && elevated ? amber : p.T1),
            });
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(desc),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(txt, 1);
            rowGrid.Children.Add(txt);

            if (selected)
            {
                var chk = YYIcons.Make("checkmark", 12, ThemeHelper.Brush(accentForRow));
                chk.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(chk, 2);
                rowGrid.Children.Add(chk);
            }

            Color restBg = selected
                ? Color.FromArgb(dark ? (byte)26 : (byte)16, accentForRow.R, accentForRow.G, accentForRow.B)
                : Colors.Transparent;
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(9, 7, 9, 7),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(restBg),
                Content = rowGrid,
            };
            btn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                SelectCompanionScope(targetScope);
            };
            return btn;
        }

        host.Children.Add(BuildScopeRow(
            "shield",
            "仅限已读",
            "不剧透，只引用你读过的部分",
            _companionScope == CompanionClient.CompanionUserScope.Read,
            elevated: false,
            CompanionClient.CompanionUserScope.Read));
        host.Children.Add(BuildScopeRow(
            "lock-open",
            "仅本次查全书",
            "可能剧透，本轮回答后自动恢复",
            _companionScope == CompanionClient.CompanionUserScope.WholeOnce,
            elevated: true,
            CompanionClient.CompanionUserScope.WholeOnce));
        host.Children.Add(BuildScopeRow(
            "alert-triangle",
            "本书查全书",
            "可能剧透，之后在本书始终查全书",
            _companionScope == CompanionClient.CompanionUserScope.Whole,
            elevated: true,
            CompanionClient.CompanionUserScope.Whole));

        host.Children.Add(new Border
        {
            Height = 1,
            Background = ThemeHelper.Brush(p.Line),
            Opacity = 0.65,
            Margin = new Thickness(6, 4, 6, 4),
        });
        {
            bool notesOn = _library.Prefs.CompanionIncludeNotes;
            var noteRow = new Grid { ColumnSpacing = 10 };
            noteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            noteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            noteRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var nic = YYIcons.Make("notes-edit", 14, ThemeHelper.Brush(notesOn ? tc.Accent : p.T2));
            nic.HorizontalAlignment = HorizontalAlignment.Center;
            nic.VerticalAlignment = VerticalAlignment.Center;
            noteRow.Children.Add(nic);

            var ntxt = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            ntxt.Children.Add(new TextBlock
            {
                Text = L10n.T("查阅我的划线与想法"),
                FontSize = 12.5,
                FontWeight = notesOn ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            ntxt.Children.Add(new TextBlock
            {
                Text = L10n.T(notesOn ? "已开启 · 自动检索已授权范围内的想法与划线" : "已关闭 · 仅查正文，不读取你的划线与想法"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(ntxt, 1);
            noteRow.Children.Add(ntxt);

            if (notesOn)
            {
                var nchk = YYIcons.Make("checkmark", 12, ThemeHelper.Brush(tc.Accent));
                nchk.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(nchk, 2);
                noteRow.Children.Add(nchk);
            }

            Color nBg = notesOn
                ? Color.FromArgb(dark ? (byte)26 : (byte)16, tc.Accent.R, tc.Accent.G, tc.Accent.B)
                : Colors.Transparent;
            var noteToggleBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(9, 7, 9, 7),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(nBg),
                Content = noteRow,
            };
            noteToggleBtn.Click += (_, _) =>
            {
                bool next = !_library.Prefs.CompanionIncludeNotes;
                _library.Prefs.CompanionIncludeNotes = next;
                _library.SavePrefs();
                flyoutRef?.Hide();
                ShowReaderAlert(next ? "已允许书伴查阅划线与想法" : "已禁止书伴查阅划线与想法");
            };
            host.Children.Add(noteToggleBtn);
        }

        if (_companionScope == CompanionClient.CompanionUserScope.Read && summary is { CoveredSections: > 0 })
        {
            host.Children.Add(new Border
            {
                Height = 1,
                Background = ThemeHelper.Brush(p.Line),
                Opacity = 0.65,
                Margin = new Thickness(6, 4, 6, 4),
            });

            if (summary.Sections is { Length: > 0 })
            {
                bool detailExpanded = false;
                var detailChevronHost = new ContentPresenter
                {
                    Content = YYIcons.Make("chevron-down", 10, ThemeHelper.Brush(p.T3)),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                var secLabels = string.Join("、", summary.Sections.Take(8).Select(s => s.Full ? s.Label : $"{s.Label}（部分）"));
                if (summary.Sections.Length > 8)
                    secLabels += L10n.Tr($" 等 {summary.Sections.Length} 节", $" +{summary.Sections.Length - 8} more");

                var detailBox = new Border
                {
                    Visibility = Visibility.Collapsed,
                    Margin = new Thickness(9, 2, 9, 4),
                    Padding = new Thickness(9, 6, 9, 6),
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = L10n.Skip(new TextBlock
                    {
                        Text = secLabels,
                        FontSize = 11,
                        LineHeight = 17,
                        Foreground = ThemeHelper.Brush(p.T2),
                        TextWrapping = TextWrapping.Wrap,
                    }),
                };

                var detGrid = new Grid { ColumnSpacing = 10 };
                detGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
                detGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                detGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                detGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var detIc = YYIcons.Make("doc-lines", 13, ThemeHelper.Brush(p.T2));
                detIc.HorizontalAlignment = HorizontalAlignment.Center;
                detIc.VerticalAlignment = VerticalAlignment.Center;
                detGrid.Children.Add(detIc);

                var detLbl = new TextBlock
                {
                    Text = L10n.Tr("查看已读范围", "View read coverage"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T1),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(detLbl, 1);
                detGrid.Children.Add(detLbl);

                var detCount = L10n.Skip(new TextBlock
                {
                    Text = $"{summary.CoveredSections}/{Math.Max(1u, summary.TotalSections)}",
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(detCount, 2);
                detGrid.Children.Add(detCount);

                Grid.SetColumn(detailChevronHost, 3);
                detGrid.Children.Add(detailChevronHost);

                var detBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(9, 6, 9, 6),
                    CornerRadius = new CornerRadius(6),
                    Content = detGrid,
                };
                detBtn.Click += (_, _) =>
                {
                    detailExpanded = !detailExpanded;
                    detailBox.Visibility = detailExpanded ? Visibility.Visible : Visibility.Collapsed;
                    detailChevronHost.Content = YYIcons.Make(detailExpanded ? "chevron-up" : "chevron-down", 10, ThemeHelper.Brush(p.T3));
                };
                host.Children.Add(detBtn);
                host.Children.Add(detailBox);
            }

            var clearCovGrid = new Grid { ColumnSpacing = 10 };
            clearCovGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
            clearCovGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var clearCovIc = YYIcons.Make("trash", 13, ThemeHelper.Brush(p.Danger));
            clearCovIc.HorizontalAlignment = HorizontalAlignment.Center;
            clearCovIc.VerticalAlignment = VerticalAlignment.Center;
            clearCovGrid.Children.Add(clearCovIc);
            var clearCovLbl = new TextBlock
            {
                Text = L10n.Tr("清除已读范围", "Clear read coverage"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.Danger),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(clearCovLbl, 1);
            clearCovGrid.Children.Add(clearCovLbl);
            var clearCovBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(9, 6, 9, 6),
                CornerRadius = new CornerRadius(6),
                Content = clearCovGrid,
            };
            clearCovBtn.Click += (_, _) =>
            {
                flyoutRef?.Hide();
                ClearCompanionReadCoverage();
            };
            host.Children.Add(clearCovBtn);
        }

        flyoutRef = new Flyout
        {
            Placement = FlyoutPlacementMode.TopEdgeAlignedLeft,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        ShowCompanionFlyout(flyoutRef, anchor, rerenderOnCloseIfNeeded: summaryChanged);
    }

    private CompanionAnchor? ConsumePendingQuoteAnchor()
    {
        var anchor = _companionQuoteAnchor;
        _companionQuote = null;
        _companionQuoteAnchor = null;
        return anchor;
    }

    private List<(string ProviderId, string ProviderName, List<string> Models)> GetAvailableCompanionProviderModels(string? suggestedModel = null)
    {
        var prefs = _library.Prefs;
        var providerIds = new List<string>();

        void AddProviderIfAvailable(string pid)
        {
            if (string.IsNullOrWhiteSpace(pid) || providerIds.Contains(pid, StringComparer.OrdinalIgnoreCase))
                return;
            var preset = CompanionClient.FindPreset(pid);
            bool isCurrent = string.Equals(pid, prefs.AiProvider, StringComparison.OrdinalIgnoreCase);
            bool inConfigured = prefs.ConfiguredAiProviders.Contains(pid, StringComparer.OrdinalIgnoreCase);
            bool hasSavedKey = !string.IsNullOrWhiteSpace(_library.Secrets.Get($"ai.key.{pid}"));
            bool keylessReady = preset is { NeedsKey: false } && (inConfigured || isCurrent);

            if (isCurrent || hasSavedKey || keylessReady || (inConfigured && !string.IsNullOrWhiteSpace(preset?.DefaultKey)))
                providerIds.Add(pid);
        }

        AddProviderIfAvailable(prefs.AiProvider);
        foreach (var pid in prefs.ConfiguredAiProviders) AddProviderIfAvailable(pid);
        foreach (var preset in CompanionClient.Presets) AddProviderIfAvailable(preset.Id);

        var result = new List<(string ProviderId, string ProviderName, List<string> Models)>();
        foreach (var pid in providerIds)
        {
            var preset = CompanionClient.FindPreset(pid);
            string pName = preset?.Name
                ?? (prefs.AiCustomProviderNames.TryGetValue(pid, out var cn) && !string.IsNullOrWhiteSpace(cn) ? cn : pid);

            var models = new List<string>();
            void AddModel(string? m)
            {
                if (!string.IsNullOrWhiteSpace(m) && !models.Contains(m.Trim(), StringComparer.OrdinalIgnoreCase))
                    models.Add(m.Trim());
            }

            if (string.Equals(pid, prefs.AiProvider, StringComparison.OrdinalIgnoreCase))
            {
                AddModel(suggestedModel);
                AddModel(prefs.AiModel);
            }
            if (prefs.AiProviderModels.TryGetValue(pid, out var savedM)) AddModel(savedM);
            AddModel(preset?.DefaultModel);
            AddModel(preset?.DefaultFastModel);
            foreach (var starred in prefs.StarredAiModels)
            {
                string prefix = pid + ":";
                if (starred.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) AddModel(starred[prefix.Length..]);
            }
            if (prefs.AiRecentModels.TryGetValue(pid, out var recents))
                foreach (var rm in recents.Take(6)) AddModel(rm);
            foreach (var cached in _library.Companion.GetCachedModels(pid).Take(8)) AddModel(cached);

            if (models.Count > 0) result.Add((pid, pName, models));
        }
        return result;
    }

    private void SwitchCompanionModel(string providerId, string modelId)
    {
        var prefs = _library.Prefs;
        var preset = CompanionClient.FindPreset(providerId);
        bool sameProvider = string.Equals(prefs.AiProvider, providerId, StringComparison.OrdinalIgnoreCase);

        prefs.AiProvider = providerId;
        prefs.AiModel = modelId.Trim();
        prefs.AiProviderModels[providerId] = modelId.Trim();

        if (prefs.AiProviderUrls.TryGetValue(providerId, out var customUrl) && !string.IsNullOrWhiteSpace(customUrl))
            prefs.AiBaseUrl = customUrl;
        else if (!sameProvider && !string.IsNullOrWhiteSpace(preset?.BaseUrl))
            prefs.AiBaseUrl = preset.BaseUrl;
        else if (string.IsNullOrWhiteSpace(prefs.AiBaseUrl) && !string.IsNullOrWhiteSpace(preset?.BaseUrl))
            prefs.AiBaseUrl = preset.BaseUrl;

        if (!prefs.ConfiguredAiProviders.Contains(providerId, StringComparer.OrdinalIgnoreCase))
            prefs.ConfiguredAiProviders.Insert(0, providerId);

        _library.Companion.RecordModelUsed(providerId, modelId.Trim());
        _library.SavePrefs();
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
    }

    private void ShowCompanionModelSwitcherFlyout(FrameworkElement anchor, bool dark, string? suggestedModel = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        Flyout? flyoutRef = null;

        var host = new StackPanel
        {
            Spacing = 3,
            Width = 264,
            Padding = new Thickness(8, 8, 8, 8),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, dark, _library.Prefs.Tint);

        var groups = GetAvailableCompanionProviderModels(suggestedModel);
        if (groups.Count == 0 || !_library.Companion.IsConfigured)
        {
            host.Children.Add(new TextBlock
            {
                Text = L10n.T("尚未配置可用的书伴模型"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                Margin = new Thickness(6, 4, 6, 4),
            });
        }
        else
        {
            for (int gi = 0; gi < groups.Count; gi++)
            {
                var grp = groups[gi];
                if (gi > 0)
                    host.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(4, 4, 4, 2) });
                var grpHead = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    Margin = new Thickness(6, 3, 6, 2),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                if (ThemeHelper.CreateBrandLogoImage(grp.ProviderId, dark, 14) is { } brandLogo)
                    grpHead.Children.Add(brandLogo);
                grpHead.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = grp.ProviderName,
                    FontSize = 10.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                host.Children.Add(grpHead);

                foreach (var modelId in grp.Models)
                {
                    string pidCap = grp.ProviderId;
                    string pNameCap = grp.ProviderName;
                    string midCap = modelId;
                    bool active = string.Equals(_library.Prefs.AiProvider, pidCap, StringComparison.OrdinalIgnoreCase)
                        && string.Equals(_library.Prefs.AiModel, midCap, StringComparison.OrdinalIgnoreCase);

                    var mg = new Grid { ColumnSpacing = 6 };
                    mg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    mg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    mg.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = midCap,
                        FontSize = 12,
                        FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(active ? tc.Accent : p.T1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    }));
                    if (active)
                    {
                        var chk = new TextBlock { Text = "✓", FontSize = 11.5, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(tc.Accent), VerticalAlignment = VerticalAlignment.Center };
                        Grid.SetColumn(chk, 1);
                        mg.Children.Add(chk);
                    }

                    var mBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Background = active ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        CornerRadius = new CornerRadius(6),
                        Padding = new Thickness(8, 5, 8, 5),
                        UseSystemFocusVisuals = false,
                        Content = mg,
                    };
                    mBtn.Click += (_, _) =>
                    {
                        flyoutRef?.Hide();
                        SwitchCompanionModel(pidCap, midCap);
                        ShowReaderAlert($"已切换模型：{pNameCap} · {midCap}");
                    };
                    host.Children.Add(mBtn);
                }
            }
        }

        host.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(4, 4, 4, 2) });
        var manageBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(8, 5, 8, 5),
            Content = YYChrome.MakeOpenContent("管理服务商与密钥", ThemeHelper.Brush(tc.Accent), iconSize: 8.5, fontSize: 11.5, explicitTextBrush: true),
            Foreground = ThemeHelper.Brush(tc.Accent),
            FontSize = 11.5,
        };
        manageBtn.Click += (_, _) => { flyoutRef?.Hide(); _ownerWindow.ShowSettings("companion"); };
        host.Children.Add(manageBtn);

        flyoutRef = new Flyout
        {
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = new ScrollViewer { MaxHeight = 380, Content = host },
        };
        ShowCompanionFlyout(flyoutRef, anchor);
    }

    private async Task ExecuteCompanionInputAsync(string rawInput, FrameworkElement modelAnchor, bool dark)
    {
        string trimmed = rawInput.Trim();
        if (string.IsNullOrEmpty(trimmed)) return;

        if (trimmed.StartsWith('/') || trimmed.StartsWith('／'))
        {
            string body = trimmed[1..].Trim();
            int spIdx = body.IndexOfAny([' ', '\t', '\r', '\n']);
            string cmdToken = (spIdx >= 0 ? body[..spIdx] : body).Trim().ToLowerInvariant();
            string arg = spIdx >= 0 ? body[(spIdx + 1)..].Trim() : "";

            var allCmds = GetAllCompanionSlashCommands();
            var matched = allCmds.FirstOrDefault(c =>
                string.Equals(c.Name, cmdToken, StringComparison.OrdinalIgnoreCase)
                || string.Equals(c.Title, cmdToken, StringComparison.OrdinalIgnoreCase));
            if (matched?.CustomPrompt is string customPrompt)
            {
                string disp = string.IsNullOrWhiteSpace(arg) ? matched.Title : $"{matched.Title}：{arg}";
                await SendCompanionQuestionAsync(
                    string.IsNullOrWhiteSpace(arg) ? customPrompt : $"{customPrompt}\n{arg}",
                    ConsumePendingQuoteAnchor(),
                    displayQuestion: disp,
                    actionKind: "custom");
                return;
            }
            string cmdName = matched?.Name ?? cmdToken;

            switch (cmdName)
            {
                case "clear":
                    ClearCompanionWithUndo();
                    return;

                case "settings":
                    _ownerWindow.ShowSettings("companion");
                    return;

                case "read":
                    SelectCompanionScope(CompanionClient.CompanionUserScope.Read);
                    if (!string.IsNullOrWhiteSpace(arg))
                        await SendCompanionQuestionAsync(arg, ConsumePendingQuoteAnchor(), scopeOverride: CompanionClient.CompanionUserScope.Read);
                    else
                        ShowReaderAlert("书伴范围已切换为：仅限已读（防剧透）");
                    return;

                case "whole":
                    SelectCompanionScope(CompanionClient.CompanionUserScope.Whole);
                    if (!string.IsNullOrWhiteSpace(arg))
                        await SendCompanionQuestionAsync(arg, ConsumePendingQuoteAnchor(), scopeOverride: CompanionClient.CompanionUserScope.Whole);
                    else
                        ShowReaderAlert("书伴范围已切换为：全书范围");
                    return;

                case "model":
                    if (string.IsNullOrWhiteSpace(arg))
                    {
                        ShowCompanionModelSwitcherFlyout(modelAnchor, dark);
                    }
                    else
                    {
                        var groups = GetAvailableCompanionProviderModels();
                        foreach (var grp in groups)
                        {
                            var hit = grp.Models.FirstOrDefault(m => m.Contains(arg, StringComparison.OrdinalIgnoreCase));
                            if (hit is not null)
                            {
                                SwitchCompanionModel(grp.ProviderId, hit);
                                ShowReaderAlert($"已切换模型：{grp.ProviderName} · {hit}");
                                return;
                            }
                        }
                        ShowCompanionModelSwitcherFlyout(modelAnchor, dark);
                    }
                    return;

                case "recap":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"帮我回顾一下目前为止关于「{arg}」的情节。"
                        : "帮我回顾一下目前为止发生了什么？", ConsumePendingQuoteAnchor(), actionKind: "recap");
                    return;

                case "chapter":
                {
                    string chap = ResolveCurrentChapterTitle();
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"结合「{arg}」，总结一下这一章讲了什么？"
                        : $"总结一下「{chap}」这一章讲了什么？", ConsumePendingQuoteAnchor(), actionKind: "chapter");
                    return;
                }

                case "characters":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"介绍一下「{arg}」是谁，以及和其他人物的关系。"
                        : "梳理一下目前出场的主要人物和他们之间的关系。", ConsumePendingQuoteAnchor(), actionKind: "characters");
                    return;

                case "explain":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"解释一下「{arg}」在书里的意思和作用。"
                        : (_companionQuote is not null ? "这句是什么意思？结合上下文解释一下。" : "结合上下文，解释一下当前这一段的意思和用意。"), ConsumePendingQuoteAnchor(), actionKind: "explain");
                    return;

                case "quote":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"从已读内容里挑几句和「{arg}」相关的精彩句子，并标出出处。"
                        : "从目前读过的内容里，挑两三句值得回味的句子并简短点评。", ConsumePendingQuoteAnchor(), actionKind: "quote");
                    return;

                case "quiz":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"围绕「{arg}」，根据我已读的内容出两道思考题考考我。"
                        : "根据我目前读过的内容，出两道有意思的思考题考考我。", ConsumePendingQuoteAnchor(), actionKind: "quiz");
                    return;

                case "notes":
                    await SendCompanionQuestionAsync(!string.IsNullOrWhiteSpace(arg)
                        ? $"结合我在本书里写过的想法与划线，帮我梳理与「{arg}」相关的内容，并对照书中原文点评。"
                        : "帮我检索并梳理我在本书已读范围内写过的想法与划线，提炼重点并对照原文给出延伸思考。", ConsumePendingQuoteAnchor(), actionKind: "notes");
                    return;
            }
        }

        await SendCompanionQuestionAsync(trimmed, ConsumePendingQuoteAnchor());
    }

    private void ScrollCompanionToBottom()
    {
        if (_companionScroller is not { } sc) return;
        try
        {
            sc.UpdateLayout();
            sc.ChangeView(null, sc.ScrollableHeight, null, disableAnimation: true);
        }
        catch { }
    }

    private UIElement BuildCompanionStreamingInner(string visibleText, bool thinking, YYPalette p, YYTintColors tc)
    {
        if (string.IsNullOrWhiteSpace(visibleText))
        {
            string statusText = !string.IsNullOrWhiteSpace(_companionToolStatus)
                ? _companionToolStatus!
                : L10n.T(thinking ? "正在思考…" : "正在整理回答…");
            return L10n.Skip(new TextBlock
            {
                Text = statusText,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(tc.Accent),
            });
        }

        var stack = new StackPanel { Spacing = 4 };
        stack.Children.Add(BuildCompanionRichContent(visibleText, null, p, tc, selectable: false, streaming: true));
        string subStatus = !string.IsNullOrWhiteSpace(_companionToolStatus)
            ? _companionToolStatus!
            : L10n.T(thinking ? "正在思考…" : "生成中…");
        stack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = subStatus,
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(tc.Accent),
        }));
        return stack;
    }

    private StackPanel BuildCompanionRichContent(
        string rawText,
        IReadOnlyList<CompanionClient.CompanionSource>? sources,
        YYPalette p,
        YYTintColors tc,
        bool selectable,
        bool streaming = false)
    {
        var container = new StackPanel { Spacing = 4 };
        L10n.Skip(container);
        var companionFont = new FontFamily(UiTypography.ResolveCompanionFontFamily());
        string companionLang = UiTypography.ResolveCompanionLanguageTag();

        var segments = CompanionClient.ParseRichSegments(rawText, streaming);
        if (segments.Count == 0)
        {
            container.Children.Add(new TextBlock
            {
                Text = rawText,
                FontFamily = companionFont,
                Language = companionLang,
                FontSize = 12.5,
                LineHeight = 20,
                Foreground = ThemeHelper.Brush(p.T1),
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = selectable,
            });
            return container;
        }

        var sourceMap = new Dictionary<int, CompanionClient.CompanionSource>();
        if (sources is not null)
        {
            foreach (var s in sources)
                sourceMap[s.Index] = s;
        }

        // Split flat segments into lines separated by Newline
        var lines = new List<List<CompanionClient.CompanionRichSegment>>();
        var curLine = new List<CompanionClient.CompanionRichSegment>();
        foreach (var seg in segments)
        {
            if (seg.Kind == CompanionClient.CompanionRichKind.Newline)
            {
                lines.Add(curLine);
                curLine = new List<CompanionClient.CompanionRichSegment>();
            }
            else
            {
                curLine.Add(seg);
            }
        }
        lines.Add(curLine);

        RichTextBlock BuildInlineRichBlock(IReadOnlyList<CompanionClient.CompanionRichSegment> inlineSegs, Color fgColor)
        {
            var rtb = new RichTextBlock
            {
                FontFamily = companionFont,
                Language = companionLang,
                FontSize = 12.5,
                LineHeight = 20,
                Foreground = ThemeHelper.Brush(fgColor),
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = selectable,
            };
            var para = new Paragraph();
            foreach (var seg in inlineSegs)
            {
                switch (seg.Kind)
                {
                    case CompanionClient.CompanionRichKind.Text:
                        para.Inlines.Add(new Run { Text = seg.Text });
                        break;
                    case CompanionClient.CompanionRichKind.Bold:
                        // Use Bold (700) rather than SemiBold (600): Microsoft YaHei UI / JhengHei UI ship
                        // Regular (400) and Bold (700) faces, so 700 renders uniform strokes across all CJK & Latin glyphs.
                        para.Inlines.Add(new Run { Text = seg.Text, FontWeight = FontWeights.Bold });
                        break;
                    case CompanionClient.CompanionRichKind.BoldItalic:
                        para.Inlines.Add(new Run { Text = seg.Text, FontWeight = FontWeights.Bold, FontStyle = FontStyle.Italic });
                        break;
                    case CompanionClient.CompanionRichKind.Italic:
                        para.Inlines.Add(new Run { Text = seg.Text, FontStyle = FontStyle.Italic });
                        break;
                    case CompanionClient.CompanionRichKind.Strike:
                        para.Inlines.Add(new Run
                        {
                            Text = seg.Text,
                            TextDecorations = TextDecorations.Strikethrough,
                            Foreground = ThemeHelper.Brush(p.T3),
                        });
                        break;
                    case CompanionClient.CompanionRichKind.Code:
                        para.Inlines.Add(new Run
                        {
                            Text = $" {seg.Text} ",
                            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
                            FontSize = 11.5,
                            Foreground = ThemeHelper.Brush(tc.Accent),
                        });
                        break;
                    case CompanionClient.CompanionRichKind.Citation:
                        if (selectable && sourceMap.TryGetValue(seg.CitationIndex, out var srcCap))
                        {
                            var hl = new Hyperlink
                            {
                                UnderlineStyle = UnderlineStyle.None,
                                Foreground = ThemeHelper.Brush(tc.Accent),
                            };
                            hl.Inlines.Add(new Run
                            {
                                Text = $" [e{seg.CitationIndex}]",
                                FontSize = 11,
                                FontWeight = FontWeights.SemiBold,
                            });
                            var jumpTarget = srcCap;
                            hl.Click += (_, _) => PreviewOrJumpCompanionSource(jumpTarget);
                            para.Inlines.Add(hl);
                        }
                        else
                        {
                            para.Inlines.Add(new Run
                            {
                                Text = $" [e{seg.CitationIndex}]",
                                FontSize = 11,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(tc.Accent),
                            });
                        }
                        break;
                }
            }
            rtb.Blocks.Add(para);
            return rtb;
        }

        foreach (var lineSegs in lines)
        {
            if (lineSegs.Count == 0)
            {
                if (container.Children.Count > 0)
                    container.Children.Add(new Border { Height = 2 });
                continue;
            }

            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.Heading)
            {
                container.Children.Add(new TextBlock
                {
                    Text = lineSegs[0].Text,
                    FontFamily = companionFont,
                    Language = companionLang,
                    FontSize = 13.5,
                    FontWeight = FontWeights.Bold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, container.Children.Count > 0 ? 4 : 0, 0, 1),
                    IsTextSelectionEnabled = selectable,
                });
                continue;
            }

            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.Bullet)
            {
                var row = new Grid { ColumnSpacing = 6 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(new TextBlock
                {
                    Text = "•",
                    FontFamily = companionFont,
                    Language = companionLang,
                    FontSize = 12.5,
                    LineHeight = 20,
                    FontWeight = FontWeights.Bold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
                var body = BuildInlineRichBlock(lineSegs.Skip(1).ToList(), p.T1);
                Grid.SetColumn(body, 1);
                row.Children.Add(body);
                container.Children.Add(row);
                continue;
            }

            if (lineSegs[0].Kind == CompanionClient.CompanionRichKind.QuoteBar)
            {
                var row = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 1, 0, 1) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.5) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(tc.Edge),
                    CornerRadius = new CornerRadius(1.5),
                });
                var body = BuildInlineRichBlock(lineSegs.Skip(1).ToList(), p.T2);
                Grid.SetColumn(body, 1);
                row.Children.Add(body);
                container.Children.Add(row);
                continue;
            }

            container.Children.Add(BuildInlineRichBlock(lineSegs, p.T1));
        }

        return container;
    }

    private CompanionPriorTurn[] BuildCompanionPriorTurns()
    {
        var list = new List<CompanionPriorTurn>();
        for (int i = 0; i < _companionMessages.Count; i++)
        {
            var m = _companionMessages[i];
            if (!m.IsUser) continue;
            CompanionChatMsg? reply = (i + 1 < _companionMessages.Count && !_companionMessages[i + 1].IsUser)
                ? _companionMessages[i + 1]
                : null;
            bool completed = reply is not null && !reply.IsError && !reply.IsIncomplete;
            var citedSpans = reply?.Sources?
                .Select(s => s.ToTextSpan())
                .Where(sp => sp is not null)
                .Select(sp => sp!)
                .ToArray() ?? [];
            TextSpan? selSpan = m.Anchor is { } a ? new TextSpan(a.Section, a.Start, a.End) : null;
            list.Add(new CompanionPriorTurn(
                TurnId: reply?.TurnId ?? m.Id,
                ScopeIsWhole: IsWholeScope(reply?.Scope ?? m.Scope),
                Completed: completed,
                StrictTextOnly: reply?.StrictTextOnly ?? false,
                Question: m.Text,
                Answer: completed ? reply!.Text : "",
                SelectionText: m.Quote,
                SelectionSpan: selSpan,
                CitedSpans: citedSpans));
        }
        return list.ToArray();
    }

    private async Task SendCompanionQuestionAsync(
        string question,
        CompanionAnchor? anchor = null,
        string? displayQuestion = null,
        CompanionClient.CompanionUserScope? scopeOverride = null,
        string? actionKind = null,
        string? retryOfTurnId = null,
        IReadOnlyList<CompanionClient.CompanionReferencedBook>? referencedBooksOverride = null,
        Position? readingPosition = null)
    {
        if (_companionBusy) return;
        string cleanQ = question.Trim();
        if (string.IsNullOrEmpty(cleanQ)) return;

        // Clear any pending undo banner once the user starts a new turn
        if (_companionUndoSnapshot is not null)
        {
            _companionUndoTimer?.Stop();
            _companionUndoSnapshot = null;
            _companionUndoRemovedTurns = 0;
        }

        IReadOnlyList<CompanionClient.CompanionReferencedBook>? refBookRecords = referencedBooksOverride;
        if (refBookRecords is null)
        {
            var attachedBooks = ResolveCompanionContextBooks();
            bool multiAttached = attachedBooks.Count > 1
                || (attachedBooks.Count == 1 && !string.Equals(attachedBooks[0].Id, _bookId, StringComparison.Ordinal));
            if (multiAttached)
            {
                refBookRecords = attachedBooks
                    .Select(b => new CompanionClient.CompanionReferencedBook(b.Id, b.Title, b.Authors.FirstOrDefault()))
                    .ToList();
            }
        }
        bool useMultiBook = refBookRecords is { Count: > 0 }
            && (refBookRecords.Count > 1 || !string.Equals(refBookRecords[0].Id, _bookId, StringComparison.Ordinal));

        if (useMultiBook && referencedBooksOverride is null)
        {
            _companionContextBookIds.Clear();
            if (!string.IsNullOrWhiteSpace(_bookId))
                _companionContextBookIds.Add(_bookId);
        }

        var effectiveScope = actionKind == "recap" && anchor is null && !useMultiBook
            ? CompanionClient.CompanionUserScope.Read : scopeOverride ?? _companionScope;
        if (_companionScope == CompanionClient.CompanionUserScope.WholeOnce)
        {
            bool persistent = false;
            try { persistent = _library.Core.CompanionWholeBook(_bookId); } catch { }
            _companionScope = persistent ? CompanionClient.CompanionUserScope.Whole : CompanionClient.CompanionUserScope.Read;
        }

        if (_library.Companion.IsCurrentProviderPaidCloud && !_library.Prefs.CompanionCloudDisclosed)
        {
            _library.Prefs.CompanionCloudDisclosed = true;
            _library.SavePrefs();
        }

        var uiQueue = DispatcherQueue;
        var priorTurns = BuildCompanionPriorTurns();
        string attemptId = Guid.NewGuid().ToString("N");
        _companionActiveAttemptId = attemptId;
        _companionActiveTurnId = null;
        _companionTurnCts?.Dispose();
        _companionTurnCts = new CancellationTokenSource();
        var ct = _companionTurnCts.Token;

        _companionBusy = true;
        _companionStreamText = "";
        _companionStreamThinking = false;
        _companionToolStatus = null;

        uint askedSec = _currentSection;
        int askedSent = CurrentReadingSentence();
        var here = readingPosition ?? (anchor is null && _audio?.IsPlaying == true && _ttsFollowPage &&
            _lastHeardSpot is { } heard && heard.Section == askedSec && Math.Abs(_speakingSentence - (int)heard.Sentence) <= 1
            ? heard : new Position(askedSec, (uint)Math.Max(0, askedSent)));
        if (readingPosition is not null)
        {
            askedSec = here.Section;
            askedSent = (int)here.Sentence;
        }
        string? cleanDisplay = string.IsNullOrWhiteSpace(displayQuestion) ? null : displayQuestion.Trim();
        if (string.Equals(cleanDisplay, cleanQ, StringComparison.Ordinal)) cleanDisplay = null;
        _companionMessages.Add(new CompanionChatMsg
        {
            IsUser = true,
            Text = cleanQ,
            DisplayQuestion = cleanDisplay,
            Quote = anchor?.Text,
            Anchor = anchor,
            AskedSection = askedSec,
            AskedSentence = askedSent,
            Scope = effectiveScope,
            ActionKind = actionKind,
            ReferencedBooks = useMultiBook ? refBookRecords : null,
        });
        if (_rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();

        long lastUiTick = 0;
        void RefreshStreamBubble()
        {
            uiQueue.TryEnqueue(() =>
            {
                if (_disposed || !_companionBusy || _companionActiveAttemptId != attemptId || _companionStreamBubble is null) return;
                bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
                var p = ThemeHelper.Palette(dark);
                var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
                _companionStreamBubble.Child = BuildCompanionStreamingInner(_companionStreamText, _companionStreamThinking, p, tc);
                UiTypography.ApplyTree(_companionStreamBubble);
                ScrollCompanionToBottom();
            });
        }

        void OnStreamPreview(string visibleText, bool thinking)
        {
            if (_companionActiveAttemptId != attemptId) return;
            _companionStreamText = visibleText;
            _companionStreamThinking = thinking;
            if (!string.IsNullOrEmpty(visibleText)) _companionToolStatus = null;
            long now = Environment.TickCount64;
            if (now - lastUiTick < 55) return;
            lastUiTick = now;
            RefreshStreamBubble();
        }

        string? capturedTurnId = retryOfTurnId;
        bool capturedStrict = _companionStrictTextOnly;

        try
        {
            await FlushReadCoverageAsync();
            if (_disposed || _companionActiveAttemptId != attemptId) return;

            string globalPrompt = CompanionPromptsHelper.GetGlobalPrompt(_library.Prefs);
            TextSpan? selSpan = anchor is not null ? new TextSpan(anchor.Section, anchor.Start, anchor.End) : null;
            bool isCloud = _library.Companion.IsCurrentProviderPaidCloud;
            uint? charBudget = isCloud ? null : 1600u;
            string uiLang = CompanionUiLang();
            bool inheritedStrict = _companionStrictTextOnly;

            CompanionClient.CompanionAnswer ans;
            if (useMultiBook && refBookRecords is { Count: > 0 })
            {
                ans = await _library.Companion.AskMultiBookTurnAsync(
                    currentBookId: _bookId,
                    referencedBooks: refBookRecords,
                    question: cleanQ,
                    quote: anchor?.Text,
                    effectiveScope: effectiveScope,
                    here: here,
                    uiLang: uiLang,
                    onToolStatus: status =>
                    {
                        if (_companionActiveAttemptId != attemptId) return;
                        _companionToolStatus = status;
                        RefreshStreamBubble();
                    },
                    onStreamPreview: OnStreamPreview,
                    ct: ct);
            }
            else
            {
                ans = await _library.Companion.AskBookTurnAsync(
                    makeRequest: cap => new CompanionTurnRequest(
                        BookId: _bookId,
                        AttemptId: attemptId,
                        Question: cleanQ,
                        ActionKind: actionKind,
                        Scope: ToCoreScope(effectiveScope),
                        Capability: cap,
                        SelectionSpan: selSpan,
                        SelectionText: anchor?.Text,
                        Anchor: here,
                        StrictTextOnlyInherited: inheritedStrict,
                        PriorTurns: priorTurns,
                        UiLang: uiLang,
                        GlobalPrompt: string.IsNullOrWhiteSpace(globalPrompt) ? null : globalPrompt,
                        ContextCharBudget: charBudget,
                        IsCloudModel: isCloud,
                        RetryOfTurnId: retryOfTurnId,
                        AnchorMarkId: anchor?.MarkId,
                        IncludeNotes: _library.Prefs.CompanionIncludeNotes),
                    here: here,
                    onPlan: plan =>
                    {
                        if (_companionActiveAttemptId != attemptId) return;
                        capturedTurnId = plan.TurnId;
                        capturedStrict = plan.StrictTextOnly;
                        uiQueue.TryEnqueue(() =>
                        {
                            if (_disposed || _companionActiveAttemptId != attemptId) return;
                            _companionActiveTurnId = plan.TurnId;
                            _companionStrictTextOnly = plan.StrictTextOnly;
                            RefreshCompanionCoverageSummary();
                        });
                    },
                    onToolStatus: status =>
                    {
                        if (_companionActiveAttemptId != attemptId) return;
                        _companionToolStatus = status;
                        RefreshStreamBubble();
                    },
                    onStreamPreview: OnStreamPreview,
                    ct: ct,
                    usageSource: actionKind == "recap" ? UsageSource.Recap : UsageSource.Companion);
            }

            if (_disposed || _companionActiveAttemptId != attemptId) return;
            _companionMessages.Add(new CompanionChatMsg
            {
                IsUser = false,
                Text = ans.Text,
                Sources = ans.Sources,
                Context = ans.Context,
                FollowUps = ans.NextQuestions,
                Anchor = anchor,
                AskedSection = askedSec,
                AskedSentence = askedSent,
                Scope = effectiveScope,
                TurnId = capturedTurnId,
                ActionKind = actionKind,
                OfferWholeOnce = ans.OfferWholeOnce,
                CoverageNote = ans.CoverageNote,
                StrictTextOnly = ans.StrictTextOnly,
                OriginalQuestion = cleanQ,
                OriginalDisplayQuestion = cleanDisplay,
                OriginalQuote = anchor?.Text,
                ReferencedBooks = useMultiBook ? refBookRecords : null,
            });
            RefreshCompanionCoverageSummary();
        }
        catch (OperationCanceledException)
        {
            if (!_disposed)
            {
                _companionMessages.Add(new CompanionChatMsg
                {
                    IsUser = false,
                    Text = ct.IsCancellationRequested ? _companionStreamText : "",
                    Anchor = anchor,
                    AskedSection = askedSec,
                    AskedSentence = askedSent,
                    Scope = effectiveScope,
                    TurnId = capturedTurnId,
                    ActionKind = actionKind,
                    IsIncomplete = true,
                    StrictTextOnly = capturedStrict,
                    OriginalQuestion = cleanQ,
                    OriginalDisplayQuestion = cleanDisplay,
                    OriginalQuote = anchor?.Text,
                    ReferencedBooks = useMultiBook ? refBookRecords : null,
                });
            }
        }
        catch (Exception ex)
        {
            if (!_disposed && _companionActiveAttemptId == attemptId)
            {
                bool isModelUnavailable = ex is CompanionClient.HttpStatusException httpEx
                    && httpEx.Kind == CompanionClient.CompanionErrorKind.ModelUnavailable;
                _companionMessages.Add(new CompanionChatMsg
                {
                    IsUser = false,
                    Text = isModelUnavailable
                        ? CompanionClient.FormatErrorMessage(ex)
                        : $"书伴暂时无法回答：{CompanionClient.FormatErrorMessage(ex)}\n可在「设置 · 书伴」检查模型与密钥。",
                    Anchor = anchor,
                    AskedSection = askedSec,
                    AskedSentence = askedSent,
                    Scope = effectiveScope,
                    TurnId = capturedTurnId,
                    ActionKind = actionKind,
                    IsError = true,
                    IsModelUnavailable = isModelUnavailable,
                    OriginalQuestion = cleanQ,
                    OriginalDisplayQuestion = cleanDisplay,
                    OriginalQuote = anchor?.Text,
                    ReferencedBooks = useMultiBook ? refBookRecords : null,
                });
            }
        }
        finally
        {
            if (_companionActiveAttemptId == attemptId)
                _companionActiveAttemptId = null;
            _companionActiveTurnId = null;
            _companionBusy = false;
            _companionStreamText = "";
            _companionStreamThinking = false;
            _companionToolStatus = null;
            _companionStreamBubble = null;
            if (!_disposed && _rightPaneOpen && _rightPaneTab == "companion") RenderRightPane();
        }
    }

    private static string StripCompanionMarkdownForNote(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        string noCites = Regex.Replace(raw, @"[ \t\u00A0]*\[e?\d+\]", "", RegexOptions.IgnoreCase);
        var lines = noCites.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
        var cleaned = new List<string>(lines.Length);
        foreach (var rawLine in lines)
        {
            string line = rawLine;
            if (Regex.IsMatch(line, @"^\s*([-*_])\1{2,}\s*$"))
            {
                cleaned.Add("");
                continue;
            }
            var hm = Regex.Match(line, @"^\s{0,3}#{1,6}\s+(.*)$");
            if (hm.Success) line = hm.Groups[1].Value;
            else
            {
                var bm = Regex.Match(line, @"^\s*[-*•]\s+(.*)$");
                if (bm.Success) line = "• " + bm.Groups[1].Value;
                else
                {
                    var qm = Regex.Match(line, @"^\s*>\s?(.*)$");
                    if (qm.Success) line = qm.Groups[1].Value;
                }
            }
            line = Regex.Replace(line, @"\*\*(.+?)\*\*", "$1");
            line = Regex.Replace(line, @"__(.+?)__", "$1");
            line = Regex.Replace(line, @"`([^`\n]+)`", "$1");
            line = Regex.Replace(line, @"~~(.+?)~~", "$1");
            line = Regex.Replace(line, @"(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)", "$1");
            cleaned.Add(line);
        }
        return Regex.Replace(string.Join("\n", cleaned), @"\n{3,}", "\n\n").Trim();
    }

    private static string MergeCompanionNote(string? existing, string addition)
    {
        string old = (existing ?? "").Trim();
        if (string.IsNullOrEmpty(old)) return addition;
        if (old.Contains(addition, StringComparison.Ordinal)) return old;
        return $"{old}\n\n{addition}";
    }

    private string ComposeCompanionThought(HashSet<string> pickedIds)
    {
        if (pickedIds.Count == 0) return "";
        var picked = _companionMessages.Where(m => !m.IsError && pickedIds.Contains(m.Id)).ToList();
        if (picked.Count == 0) return "";
        bool hasQ = picked.Any(m => m.IsUser && !string.IsNullOrWhiteSpace(m.Text));
        bool hasA = picked.Any(m => !m.IsUser && !string.IsNullOrWhiteSpace(StripCompanionMarkdownForNote(m.Text)));
        bool labelBoth = hasQ && hasA;

        var blocks = new List<string>();
        foreach (var m in picked)
        {
            string body = m.IsUser ? m.Text.Trim() : StripCompanionMarkdownForNote(m.Text);
            if (string.IsNullOrEmpty(body)) continue;
            if (labelBoth)
                blocks.Add((m.IsUser ? L10n.T("问：") : L10n.T("答：")) + body);
            else
                blocks.Add(body);
        }
        return string.Join("\n\n", blocks);
    }

    private MarkStyle PreferredHighlightStyle() => _library.Prefs.LastHighlightStyle switch
    {
        "Blue" => MarkStyle.Blue,
        "Pink" => MarkStyle.Pink,
        "Wave" => MarkStyle.Wave,
        _ => MarkStyle.Yellow,
    };

    private void SaveCompanionThought(CompanionChatMsg answerMsg)
    {
        if (answerMsg.IsUser || answerMsg.IsError) return;
        if (!string.IsNullOrEmpty(answerMsg.SavedMarkId))
        {
            var existing = _library.GetMarks(_bookId).FirstOrDefault(m => m.Id == answerMsg.SavedMarkId);
            if (existing is not null)
            {
                JumpTo(existing.Section, (int)existing.Start.Sentence);
                return;
            }
        }
        string clean = StripCompanionMarkdownForNote(answerMsg.Text);
        if (string.IsNullOrEmpty(clean)) return;
        var firstCited = answerMsg.Sources?.OrderBy(s => s.Index).FirstOrDefault();
        PersistCompanionThought(
            clean,
            answerMsg.Anchor,
            firstCited,
            answerMsg.AskedSection,
            answerMsg.AskedSentence,
            [answerMsg],
            merged: false);
    }

    private bool SaveCompanionPickedThoughts()
    {
        string clean = ComposeCompanionThought(_companionPickedIds);
        if (string.IsNullOrEmpty(clean)) return false;
        var picked = _companionMessages.Where(m => !m.IsError && _companionPickedIds.Contains(m.Id)).ToList();
        if (picked.Count == 0) return false;
        var first = picked[0];
        var anchor = picked.Select(m => m.Anchor).FirstOrDefault(a => a?.MarkId is not null)
            ?? picked.Select(m => m.Anchor).FirstOrDefault(a => a is not null);
        var firstCited = picked
            .Where(m => !m.IsUser && m.Sources is { Count: > 0 })
            .Select(m => m.Sources!.OrderBy(s => s.Index).FirstOrDefault())
            .FirstOrDefault(s => s is not null);
        var answerTargets = picked.Where(m => !m.IsUser).ToList();
        return PersistCompanionThought(
            clean,
            anchor,
            firstCited,
            first.AskedSection,
            first.AskedSentence,
            answerTargets,
            merged: picked.Count > 1);
    }

    private bool PersistCompanionThought(
        string clean,
        CompanionAnchor? anchor,
        CompanionClient.CompanionSource? fallbackSource,
        uint askedSection,
        int askedSentence,
        List<CompanionChatMsg> stampTargets,
        bool merged)
    {
        string toastTitle = merged ? L10n.T("已合并存进想法") : L10n.T("已存进想法");
        var prevSaved = stampTargets.ToDictionary(m => m, m => m.SavedMarkId);
        void Stamp(string? markId) { foreach (var m in stampTargets) m.SavedMarkId = markId; }
        void RestoreStamp() { foreach (var kv in prevSaved) kv.Key.SavedMarkId = kv.Value; }

        try
        {
            var marks = _library.GetMarks(_bookId);

            // 1. Existing highlight tapped via 问: append/update its thought
            if (anchor?.MarkId is string mid && marks.FirstOrDefault(m => m.Id == mid) is { } targetMark)
            {
                string? prevNote = targetMark.Note;
                _library.SetMarkNote(_bookId, mid, MergeCompanionNote(prevNote, clean));
                Stamp(mid);
                _ = RefreshSectionOverlaysAsync();
                if (_rightPaneOpen) RenderRightPane();
                ShowReaderAlert(toastTitle, "撤销", () =>
                {
                    try { _library.SetMarkNote(_bookId, mid, prevNote); } catch { }
                    RestoreStamp();
                    _ = RefreshSectionOverlaysAsync();
                    if (_rightPaneOpen) RenderRightPane();
                });
                return true;
            }

            // 2. Fresh text selection handed via 问: highlight that exact span with the thought
            if (anchor is not null && !string.IsNullOrWhiteSpace(anchor.Text))
            {
                var created = _library.AddMark(_bookId, anchor.Section, anchor.Start, anchor.End, anchor.Text, PreferredHighlightStyle(), clean);
                Stamp(created.Id);
                _ = RefreshSectionOverlaysAsync();
                if (_rightPaneOpen) RenderRightPane();
                ShowReaderAlert(toastTitle, "撤销", () =>
                {
                    try { _library.DeleteMark(_bookId, created.Id); } catch { }
                    RestoreStamp();
                    _ = RefreshSectionOverlaysAsync();
                    if (_rightPaneOpen) RenderRightPane();
                });
                return true;
            }

            // 3. No selection quote: anchor to first cited sentence or the reading sentence where asked
            uint targetSec = fallbackSource?.Section ?? askedSection;
            int targetSent = (int)(fallbackSource?.Sentence ?? (uint)Math.Max(0, askedSentence));
            var all = _library.GetSentences(_bookId, targetSec);
            if (all.Count == 0) return false;
            int clamped = Math.Clamp(targetSent, 0, all.Count - 1);
            int chosen = -1;
            for (int i = clamped; i < all.Count; i++) { if (!string.IsNullOrWhiteSpace(all[i])) { chosen = i; break; } }
            if (chosen < 0)
                for (int i = clamped - 1; i >= 0; i--) { if (!string.IsNullOrWhiteSpace(all[i])) { chosen = i; break; } }
            if (chosen < 0) chosen = clamped;

            string raw = all[chosen];
            string trimmed = raw.Trim();
            if (string.IsNullOrEmpty(trimmed)) return false;
            int offsetStart = raw.IndexOf(trimmed, StringComparison.Ordinal);
            if (offsetStart < 0) offsetStart = 0;
            var start = new TextPoint((uint)chosen, (uint)offsetStart);
            var end = new TextPoint((uint)chosen, (uint)(offsetStart + trimmed.Length));

            var existingSame = marks.FirstOrDefault(m => m.Section == targetSec && m.Start == start && m.End == end);
            if (existingSame is not null)
            {
                string? prevNote = existingSame.Note;
                _library.SetMarkNote(_bookId, existingSame.Id, MergeCompanionNote(prevNote, clean));
                Stamp(existingSame.Id);
                _ = RefreshSectionOverlaysAsync();
                if (_rightPaneOpen) RenderRightPane();
                ShowReaderAlert(toastTitle, "撤销", () =>
                {
                    try { _library.SetMarkNote(_bookId, existingSame.Id, prevNote); } catch { }
                    RestoreStamp();
                    _ = RefreshSectionOverlaysAsync();
                    if (_rightPaneOpen) RenderRightPane();
                });
                return true;
            }

            var added = _library.AddMark(_bookId, targetSec, start, end, trimmed, PreferredHighlightStyle(), clean);
            Stamp(added.Id);
            _ = RefreshSectionOverlaysAsync();
            if (_rightPaneOpen) RenderRightPane();
            ShowReaderAlert(toastTitle, "撤销", () =>
            {
                try { _library.DeleteMark(_bookId, added.Id); } catch { }
                RestoreStamp();
                _ = RefreshSectionOverlaysAsync();
                if (_rightPaneOpen) RenderRightPane();
            });
            return true;
        }
        catch (Exception ex)
        {
            ShowReaderAlert(UserErrorFormatter.Format(ex, "保存想法失败，请重试"));
            return false;
        }
    }

    private ScrollViewer BuildCastPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var stack = new StackPanel { Spacing = 10, Padding = new Thickness(12, 10, 12, 22) };
        int gen = ++_castRenderGen;
        uint targetSection = _currentSection;
        string bookLang = string.IsNullOrWhiteSpace(_detail.Summary.Language) ? "zh" : _detail.Summary.Language;

        void RefreshCastAndAudio()
        {
            DramaSynthService.InvalidateCast(_bookId);
            _audio.InvalidateRolesAndSpeakers();
            _ = ApplySectionBubblesAsync();
            if (!_disposed && _rightPaneOpen && _rightPaneTab == "cast") RenderRightPane();
        }

        // 1. Drama Mode + Dialogue Bubbles + Narrator Voice Card
        var topCardStack = new StackPanel { Spacing = 8 };

        Grid MakeToggleRow(string title, string sub, bool value, Action<bool> onChanged, bool enabled = true, string? badge = null)
        {
            var g = new Grid { ColumnSpacing = 8 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var left = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            if (!string.IsNullOrEmpty(badge))
            {
                var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                titleRow.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(enabled ? p.T1 : p.T3), VerticalAlignment = VerticalAlignment.Center });
                titleRow.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(9),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(5, 1, 5, 1),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = L10n.T(badge), FontSize = 10, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) },
                });
                left.Children.Add(titleRow);
            }
            else
            {
                left.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(enabled ? p.T1 : p.T3) });
            }
            left.Children.Add(new TextBlock { Text = L10n.T(sub), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap });
            var sw = new ToggleSwitch { IsOn = value, IsEnabled = enabled, VerticalAlignment = VerticalAlignment.Center };
            sw.Toggled += (_, _) => onChanged(sw.IsOn);
            Grid.SetColumn(left, 0);
            Grid.SetColumn(sw, 1);
            g.Children.Add(left);
            g.Children.Add(sw);
            return g;
        }

        topCardStack.Children.Add(MakeToggleRow(
            "声剧模式",
            "实验性功能 · 按人物自动分声，带语气与场景音效",
            !DramaSynthService.TemporarilyUnavailable && _dramaModeOn,
            on =>
            {
                if (DramaSynthService.TemporarilyUnavailable)
                {
                    _dramaModeOn = false;
                    if (on)
                    {
                        RenderRightPane();
                        _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.DramaMode);
                    }
                    return;
                }
                _dramaModeOn = on;
                try { _library.Core.DramaSetEnabled(_bookId, on); } catch { }
                DramaSynthService.SetDramaMode(_library, _bookId, on);
                _audio.SetSectionContext(_currentSection, dramaMode: _dramaModeOn);
                RefreshCastAndAudio();
            },
            badge: "实验性"));

        topCardStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });

        topCardStack.Children.Add(MakeToggleRow(
            "对话气泡",
            "将人物台词排成聊天气泡，点气泡可改认说话人",
            !DramaSynthService.TemporarilyUnavailable && _bubblesOn,
            on =>
            {
                if (DramaSynthService.TemporarilyUnavailable)
                {
                    _bubblesOn = false;
                    if (on)
                    {
                        RenderRightPane();
                        _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.Bubbles);
                    }
                    return;
                }
                _bubblesOn = on;
                try { _library.Core.SetBookBubbles(_bookId, on); } catch { }
                _ = ApplySectionBubblesAsync();
            }));

        topCardStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });

        // Clickable Narrator Voice selector
        var narGrid = new Grid { ColumnSpacing = 8 };
        narGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        narGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var narMeta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
        narMeta.Children.Add(new TextBlock { Text = L10n.T("旁白"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
        narMeta.Children.Add(L10n.Skip(new TextBlock { Text = $"{_audio.VoiceName} · {_audio.Rate:0.##}×", FontSize = 11, Foreground = ThemeHelper.Brush(p.T2), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
        var pickNarBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(10, 0, 10, 0),
            FontSize = 11,
            Content = L10n.T("换声音"),
            VerticalAlignment = VerticalAlignment.Center,
        };
        pickNarBtn.Click += async (_, _) =>
        {
            string curVoicePref = _library.Prefs.GetVoiceForLanguage(bookLang);
            bool wasPlaying = _audio.IsPlaying;
            int resumeSent = _speakingSentence >= 0 ? _speakingSentence : CurrentReadingSentence();
            bool picked = false;
            await ShowVoicePickerSheetAsync(L10n.T("旁白的声音"), curVoicePref, vid =>
            {
                picked = true;
                _library.Prefs.SetVoiceForLanguage(bookLang, DramaSynthService.NormalizeVoiceId(vid) ?? vid);
                _library.SavePrefs();
                DramaSynthService.InvalidateCast(_bookId);
                ReloadVoicePrefs();
                RenderRightPane();
            });
            if (picked && wasPlaying && !_disposed) StartListenFromSentence(Math.Max(0, resumeSent));
        };
        Grid.SetColumn(narMeta, 0);
        Grid.SetColumn(pickNarBtn, 1);
        narGrid.Children.Add(narMeta);
        narGrid.Children.Add(pickNarBtn);
        topCardStack.Children.Add(narGrid);

        stack.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(12, 10, 12, 10),
            Child = topCardStack,
        });

        // Dynamic container populated off-UI thread with real Cast / SpeakerWorker / PreRender studio controls
        var dynamicHost = new StackPanel { Spacing = 10 };
        dynamicHost.Children.Add(new TextBlock { Text = L10n.T("正在读取本书角色与演播状态…"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), Margin = new Thickness(2, 4, 0, 4) });
        stack.Children.Add(dynamicHost);

        _ = PopulateCastDynamicAsync(
            dynamicHost,
            gen,
            targetSection,
            bookLang,
            dark,
            p,
            tc,
            (title, sub, value, onChanged, enabled) => MakeToggleRow(title, sub, value, onChanged, enabled),
            RefreshCastAndAudio);

        // Quick tools section
        Button MakeCastAction(string icon, string title, string subtitle, bool primary, Action onClick)
        {
            var g = new Grid { ColumnSpacing = 10 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var ic = YYIcons.Make(icon, 14.5, ThemeHelper.Brush(primary ? tc.Accent : p.T2));
            ic.HorizontalAlignment = HorizontalAlignment.Center;
            ic.VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(ic);

            var txt = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(title),
                FontSize = 12.5,
                FontWeight = primary ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(primary ? tc.Accent : p.T1),
            });
            txt.Children.Add(new TextBlock
            {
                Text = L10n.T(subtitle),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetColumn(txt, 1);
            g.Children.Add(txt);

            var chev = YYIcons.Make("chevron-right", 10.5, ThemeHelper.Brush(primary ? tc.Accent : p.T3));
            chev.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(chev, 2);
            g.Children.Add(chev);

            var b = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(12, 9, 10, 9),
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(primary ? tc.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(primary ? tc.Edge : p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = g,
            };
            b.Click += (_, _) => onClick();
            return b;
        }

        stack.Children.Add(MakeCastAction("cast", "待确认的台词", "逐句确认未写明说话人的台词", true, async () =>
        {
            if (RootGrid.XamlRoot is { } xr)
                await VoiceCloneAndDramaDialogs.ShowUnsureSpeakerReviewAsync(xr, _library, _bookId, _currentSection, RefreshCastAndAudio);
        }));
        stack.Children.Add(MakeCastAction("people", "角色台词", "搜索并查看全书已识别的所有人物", false, async () =>
        {
            if (RootGrid.XamlRoot is { } xr)
                await VoiceCloneAndDramaDialogs.ShowPeoplePickerDialogAsync(xr, _library, _bookId, _currentSection, "角色台词");
        }));
        stack.Children.Add(MakeCastAction("mic", "克隆一个声音", "录 10 秒自己的声音 · 不联网、不花钱", false, async () =>
        {
            if (RootGrid.XamlRoot is { } xr)
                await VoiceCloneAndDramaDialogs.ShowCloneVoiceDialogAsync(_ownerWindow, xr, _library, forBookId: _bookId);
        }));
        stack.Children.Add(MakeCastAction("pip", "迷你听书", "缩小为置顶浮窗，边办公边听书", false, OpenMiniPlayer));
        stack.Children.Add(MakeCastAction("headphones", "声音来源设置", "管理离线声音、云端声音与音效库", false, () => _ownerWindow.ShowSettings("listening")));

        return new ScrollViewer { Content = stack };
    }

    private async Task PopulateCastDynamicAsync(
        StackPanel dynamicHost,
        int gen,
        uint targetSection,
        string bookLang,
        bool dark,
        YYPalette p,
        YYTintColors tc,
        Func<string, string, bool, Action<bool>, bool, Grid> makeToggleRow,
        Action refreshCastAndAudio)
    {
        try
        {
            bool dramaOn = _dramaModeOn;
            var snap = await Task.Run(() =>
            {
                CastMember[] cast = [];
                Role[] roles = [];
                UnsureLine[] unsureLines = [];
                SameSuggestion[] suggestions = [];
                DramaProgress? prog = null;
                DramaSound? sound = null;
                DramaMade? made = null;
                var autoMap = new Dictionary<string, (string Voice, bool IsFallback)>(StringComparer.Ordinal);
                IReadOnlyList<SpeechVoiceOption> allVoices = [];
                int secLines = 0, secKnown = 0;

                var worker = VoiceCloneAndDramaDialogs.GetDramaWorkerStatus(_bookId);
                bool deferHeavyReview = targetSection >= 8;
                try { cast = _library.Core.BookCast(_bookId, targetSection); } catch { }
                try { roles = _library.Core.BookRoles(_bookId); } catch { }
                if (!deferHeavyReview)
                {
                    try { unsureLines = _library.Core.DramaReview(_bookId, targetSection); } catch { }
                    try { suggestions = _library.Core.DramaSameSuggestions(_bookId, targetSection); } catch { }
                }
                if (dramaOn || worker.Running)
                {
                    try { prog = _library.Core.DramaProgress(_bookId); } catch { }
                }
                try { allVoices = AudioPlayer.GetAllVoiceOptions(_library, _bookId); } catch { }
                try
                {
                    var play = _library.Core.DramaSection(_bookId, targetSection);
                    var seen = new HashSet<uint>();
                    foreach (var seg in play.Segments)
                    {
                        if (seg.Utterance is uint u && seen.Add(u) && seg.Kind != SegKind.Narration)
                        {
                            secLines++;
                            if (seg.Speaker is not DramaSpeaker.Unsure) secKnown++;
                        }
                    }
                }
                catch { }

                if (dramaOn)
                {
                    try { sound = _library.Core.DramaSound(_bookId); } catch { }
                    try { made = _library.Core.DramaMade(_bookId); } catch { }
                    try
                    {
                        DramaSynthService.EnsureCastPlan(_library, _bookId, bookLang);
                        foreach (var rv in _library.Core.DramaRoleVoices(_bookId))
                            autoMap[rv.Name] = (rv.Voice, rv.IsDialogueFallback);
                    }
                    catch { }
                }

                bool canAct = dramaOn && DramaSynthService.CanAct(_library, bookLang, bookId: _bookId);
                bool preRunning = dramaOn && DramaSynthService.IsPreRendering(_bookId);
                bool isPreparing = dramaOn && DramaSynthService.IsPreparing(_library, _bookId);
                DramaLayer secLayer = dramaOn ? DramaSynthService.GetSectionLayer(_library, _bookId, targetSection) : DramaLayer.Live;
                string? borrowedFrom = dramaOn ? DramaSynthService.GetBorrowedFrom(_library, _bookId) : null;
                int sectionSpeakerCount = DramaSynthService.GetSectionRoles(_library, _bookId, targetSection)
                    .Where(r => !string.IsNullOrWhiteSpace(r))
                    .Distinct(StringComparer.Ordinal)
                    .Count();
                return (cast, roles, unsureLines, suggestions, prog, sound, made, autoMap, allVoices, secLines, secKnown, worker, canAct, preRunning, isPreparing, secLayer, borrowedFrom, sectionSpeakerCount);
            });

            if (_disposed || gen != _castRenderGen || !_rightPaneOpen || _rightPaneTab != "cast") return;
            dynamicHost.Children.Clear();

        string CleanVoiceName(string? rawId)
        {
            string? norm = DramaSynthService.NormalizeVoiceId(rawId);
            if (string.IsNullOrEmpty(norm)) return L10n.T("跟随旁白");
            var hit = snap.allVoices.FirstOrDefault(v => v.Id == norm || v.Id == "sys:" + norm);
            if (hit is not null)
                return hit.Label.Replace("✦ ", "").Replace("☁ ", "").Split('（')[0].Trim();
            return norm.Length > 14 ? norm[..14] : norm;
        }

        // A. Background Speaker Recognition Worker Status Card
        var (running, _, lastErr) = snap.worker;
        if (snap.secLines > 0 || running || !string.IsNullOrWhiteSpace(lastErr) || snap.prog is not null)
        {
            var stGrid = new Grid { ColumnSpacing = 8 };
            stGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            stGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            stGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            stGrid.Children.Add(new Border
            {
                Width = 28,
                Height = 28,
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(p.Inset),
                Child = running
                    ? new ProgressRing { IsActive = true, Width = 14, Height = 14, Foreground = ThemeHelper.Brush(p.T2) }
                    : YYIcons.Make("sparkle", 12.5, ThemeHelper.Brush(p.T2)),
            });

            int missing = Math.Max(0, snap.secLines - snap.secKnown);
            string mainLine = running
                ? L10n.T("正在识别全书角色…")
                : (!string.IsNullOrWhiteSpace(lastErr) ? L10n.T("已暂停") : L10n.T($"本章台词 · {snap.secKnown} / {snap.secLines}"));
            string subLine = running && snap.prog is { } pr
                ? L10n.T($"第 {pr.SectionsDone} / {Math.Max(1u, pr.Sections)} 章")
                : (!string.IsNullOrWhiteSpace(lastErr)
                    ? lastErr!
                    : (snap.unsureLines.Length > 0
                        ? L10n.T($"截至当前共有 {snap.unsureLines.Length} 句待确认")
                        : (missing > 0 ? L10n.T($"余 {missing} 句未写明说话人") : L10n.T("当前进度内的台词已全部识别"))));

            var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            meta.Children.Add(new TextBlock { Text = mainLine, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            meta.Children.Add(new TextBlock { Text = subLine, FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap, MaxLines = 2 });
            Grid.SetColumn(meta, 1);
            stGrid.Children.Add(meta);

            var workerBtn = new Button
            {
                Style = (Style)Application.Current.Resources[running ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center,
                Content = L10n.T(running ? "暂停" : (_library.Companion.IsConfigured ? "识别全书角色" : "去设置")),
            };
            workerBtn.Click += (_, _) =>
            {
                if (running)
                {
                    VoiceCloneAndDramaDialogs.StopDramaWorker(_bookId);
                    RenderRightPane();
                }
                else if (!_library.Companion.IsConfigured)
                {
                    _ownerWindow.ShowSettings("companion");
                }
                else
                {
                    var weakSelf = new WeakReference<ReaderPaneView>(this);
                    VoiceCloneAndDramaDialogs.StartDramaSpeakerWorker(_library, _bookId, _currentSection, () =>
                    {
                        if (!weakSelf.TryGetTarget(out var self) || self._disposed) return;
                        self.DispatcherQueue.TryEnqueue(() =>
                        {
                            if (self._disposed) return;
                            self._audio.InvalidateRolesAndSpeakers();
                            if (self._bubblesOn) _ = self.ApplySectionBubblesAsync();
                            if (self._rightPaneOpen && self._rightPaneTab == "cast") self.RenderRightPane();
                        });
                    });
                    RenderRightPane();
                }
            };
            Grid.SetColumn(workerBtn, 2);
            stGrid.Children.Add(workerBtn);

            dynamicHost.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(11, 9, 11, 9),
                Child = stGrid,
            });
        }

        // B. Same-Character Merge Suggestions
        foreach (var sug in snap.suggestions.Take(2))
        {
            var sg = sug;
            var sgGrid = new Grid { ColumnSpacing = 6 };
            sgGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            sgGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            sgGrid.Children.Add(new TextBlock
            {
                Text = $"{sg.A} {L10n.T("和")} {sg.B} {L10n.T("可能是同一个人")}",
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });
            var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            var mergeBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"], Height = 24, MinHeight = 24, Padding = new Thickness(8, 0, 8, 0), FontSize = 10.5, Content = L10n.T("合并为同一角色") };
            mergeBtn.Click += (_, _) => { try { _library.Core.DramaEditCast(_bookId, new CastEdit.Merge(sg.A, sg.B)); } catch { } refreshCastAndAudio(); };
            var noBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Height = 24, MinHeight = 24, Padding = new Thickness(8, 0, 8, 0), FontSize = 10.5, Content = L10n.T("不是") };
            noBtn.Click += (_, _) => { try { _library.Core.DramaEditCast(_bookId, new CastEdit.NotSame(sg.A, sg.B)); } catch { } refreshCastAndAudio(); };
            acts.Children.Add(mergeBtn);
            acts.Children.Add(noBtn);
            Grid.SetColumn(acts, 1);
            sgGrid.Children.Add(acts);
            dynamicHost.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(tc.Edge),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                Child = sgGrid,
            });
        }

        // C. Clickable Character Cast List (click -> ShowRoleDetailDialogAsync, right-click -> merge/gender/remove)
        if (snap.cast.Length > 0)
        {
            var roleMap = snap.roles.ToDictionary(r => r.Name, r => r);
            var autoMap = snap.autoMap;

            Button BuildRoleRow(CastMember member)
            {
                Color avCol = CustomPaperDialog.ParseHexColor(member.Color, tc.Accent);
                roleMap.TryGetValue(member.Name, out var customRole);
                bool hasCustom = !string.IsNullOrEmpty(customRole?.Voice?.Voice);
                string badgeLabel = hasCustom
                    ? CleanVoiceName(customRole!.Voice!.Voice)
                    : (_dramaModeOn && autoMap.TryGetValue(member.Name, out var ai)
                        ? (ai.IsFallback ? L10n.T("自动 · 跟随旁白") : $"{CleanVoiceName(ai.Voice)} · {L10n.T("自动")}")
                        : L10n.T("跟随旁白"));

                var parts = new List<string>();
                if (member.Aliases is { Length: > 0 }) parts.Add(string.Join("、", member.Aliases.Take(2)));
                parts.Add($"{member.LinesSoFar} {L10n.T("句")}");

                var cg = new Grid { ColumnSpacing = 8 };
                cg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(26) });
                cg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                cg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                cg.Children.Add(new Border
                {
                    Width = 26,
                    Height = 26,
                    CornerRadius = new CornerRadius(13),
                    Background = ThemeHelper.Brush(Color.FromArgb(42, avCol.R, avCol.G, avCol.B)),
                    Child = new TextBlock { Text = member.Avatar, FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(avCol), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
                });

                var cm = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                cm.Children.Add(L10n.Skip(new TextBlock { Text = member.Name, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
                cm.Children.Add(new TextBlock { Text = string.Join(" · ", parts), FontSize = 10, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                Grid.SetColumn(cm, 1);
                cg.Children.Add(cm);

                var voiceTb = new TextBlock
                {
                    Text = $"{badgeLabel} ›",
                    FontSize = 10.5,
                    FontWeight = hasCustom ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(hasCustom ? tc.Accent : p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                    MaxWidth = 104,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                };
                Grid.SetColumn(voiceTb, 2);
                cg.Children.Add(voiceTb);

                string roleName = member.Name;
                var ctx = new MenuFlyout();
                var mergeMi = new MenuFlyoutItem { Text = L10n.T("合并到其他角色…") };
                mergeMi.Click += async (_, _) =>
                {
                    if (RootGrid.XamlRoot is not { } xr) return;
                    var picked = await VoiceCloneAndDramaDialogs.ShowPeoplePickerDialogAsync(xr, _library, _bookId, _currentSection, $"{roleName}{L10n.T("合并到")}", includeGroup: false);
                    if (!_disposed && picked is UserChoice.Person target && target.Name != roleName)
                    {
                        try { _library.Core.DramaEditCast(_bookId, new CastEdit.Merge(target.Name, roleName)); refreshCastAndAudio(); } catch { }
                    }
                };
                var fMi = new MenuFlyoutItem { Text = member.Gender == CharacterGender.F ? $"✓ {L10n.T("设为女性")}" : L10n.T("设为女性") };
                fMi.Click += (_, _) => { try { _library.Core.DramaEditCast(_bookId, new CastEdit.SetGender(roleName, CharacterGender.F)); refreshCastAndAudio(); } catch { } };
                var mMi = new MenuFlyoutItem { Text = member.Gender == CharacterGender.M ? $"✓ {L10n.T("设为男性")}" : L10n.T("设为男性") };
                mMi.Click += (_, _) => { try { _library.Core.DramaEditCast(_bookId, new CastEdit.SetGender(roleName, CharacterGender.M)); refreshCastAndAudio(); } catch { } };
                var rmMi = new MenuFlyoutItem { Text = L10n.T("并非人物（移除）"), Foreground = ThemeHelper.Brush(p.Danger) };
                rmMi.Click += (_, _) => { try { _library.Core.DramaEditCast(_bookId, new CastEdit.Remove(roleName)); refreshCastAndAudio(); } catch { } };
                ctx.Items.Add(mergeMi);
                ctx.Items.Add(new MenuFlyoutSeparator());
                ctx.Items.Add(fMi);
                ctx.Items.Add(mMi);
                ctx.Items.Add(new MenuFlyoutSeparator());
                ctx.Items.Add(rmMi);

                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(10, 7, 10, 7),
                    CornerRadius = new CornerRadius(6),
                    UseSystemFocusVisuals = false,
                    ContextFlyout = ctx,
                    Content = cg,
                };
                btn.Click += async (_, _) =>
                {
                    if (RootGrid.XamlRoot is { } xr)
                        await VoiceCloneAndDramaDialogs.ShowRoleDetailDialogAsync(
                            _ownerWindow, xr, _library, _bookId, roleName,
                            (vt, sel, cb) => ShowVoicePickerSheetAsync(vt, sel, cb, roleName),
                            refreshCastAndAudio);
                };
                return btn;
            }

            void AddRoleGroup(string title, CastMember[] items)
            {
                if (items.Length == 0) return;
                dynamicHost.Children.Add(new TextBlock
                {
                    Text = $"{L10n.T(title)}（{items.Length}）",
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(2, 2, 0, -4),
                });
                var listSp = new StackPanel { Spacing = 0 };
                for (int i = 0; i < items.Length; i++)
                {
                    if (i > 0) listSp.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(44, 0, 10, 0) });
                    listSp.Children.Add(BuildRoleRow(items[i]));
                }
                dynamicHost.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Child = listSp,
                });
            }

            AddRoleGroup("这一章", snap.cast.Where(m => m.LinesHere > 0).ToArray());
            AddRoleGroup("前面出场过", snap.cast.Where(m => m.LinesHere == 0).Take(12).ToArray());
        }

        // D. Drama Sound Effects & Background Pre-Render Studio Card (when drama mode is ON)
        if (_dramaModeOn)
        {
            var studioStack = new StackPanel { Spacing = 8 };
            if (snap.sound is { } initDs)
            {
                var ds = initDs;
                studioStack.Children.Add(makeToggleRow(
                    "带语气演绎",
                    snap.canAct ? "按原文语境表现笑、叹、低语等语气" : "需使用支持情感的云端音色或增强本地音色",
                    ds.Acting,
                    v => { try { ds = ds with { Acting = v }; _library.Core.DramaSetSound(_bookId, ds); _audio.InvalidateRolesAndSpeakers(); } catch { } },
                    snap.canAct));
                studioStack.Children.Add(makeToggleRow(
                    "环境音",
                    "随室内、雨夜、水边等场景铺垫氛围音",
                    ds.Beds,
                    v =>
                    {
                        try
                        {
                            ds = ds with { Beds = v };
                            _library.Core.DramaSetSound(_bookId, ds);
                            if (ds.Beds || ds.Spots) _ = SoundLibraryService.EnsureAsync(_library.Core, _library.DataDir);
                            _audio.InvalidateRolesAndSpeakers();
                        }
                        catch { }
                    },
                    true));
                studioStack.Children.Add(makeToggleRow(
                    "音效",
                    "随正文触发敲门、雷声、钟声等音效",
                    ds.Spots,
                    v =>
                    {
                        try
                        {
                            ds = ds with { Spots = v };
                            _library.Core.DramaSetSound(_bookId, ds);
                            if (ds.Beds || ds.Spots) _ = SoundLibraryService.EnsureAsync(_library.Core, _library.DataDir);
                            _audio.InvalidateRolesAndSpeakers();
                        }
                        catch { }
                    },
                    true));

                studioStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
            }

            string preHint = snap.made is { Sections: > 0 } md
                ? (snap.borrowedFrom is not null
                    ? L10n.T($"已完成 {md.Made} / {md.Sections} 章 · 来自「{snap.borrowedFrom}」")
                    : L10n.T($"已完成 {md.Made} / {md.Sections} 章"))
                : L10n.T("不开启也可边听边生成；开启后将在后台预先合成全书");
            _ = snap.secLayer;
            _ = snap.sectionSpeakerCount;
            studioStack.Children.Add(makeToggleRow(
                "后台预合成全书",
                preHint,
                !DramaSynthService.TemporarilyUnavailable && (snap.preRunning || snap.isPreparing),
                on =>
                {
                    if (DramaSynthService.TemporarilyUnavailable)
                    {
                        if (on)
                        {
                            RenderRightPane();
                            _ = ShowDramaUnavailableDialogAsync(DramaUnavailableFeature.DramaMode);
                        }
                        return;
                    }
                    DramaSynthService.SetPreparing(_library, _bookId, on);
                    if (on) DramaSynthService.StartPreRender(_library, _bookId, bookLang, _currentSection);
                    else DramaSynthService.StopPreRender(_bookId);
                    RenderRightPane();
                },
                true));

            var exportBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Height = 32,
                MinHeight = 32,
                Content = YYChrome.MakeOpenContent(
                    snap.made is { Made: > 0 } m2
                        ? $"导出成有声书（{m2.Made} 章）"
                        : "导出成有声书",
                    ThemeHelper.Brush(p.T1)),
            };
            exportBtn.Click += async (_, _) =>
            {
                string? path = await NativePickerHelper.PickSaveFileAsync(_ownerWindow, $"{_detail.Summary.Title}", [("M4B 有声书", [".m4b"])]);
                if (string.IsNullOrEmpty(path) || _disposed) return;
                exportBtn.IsEnabled = false;
                exportBtn.Content = L10n.T("正在混音与封装，每章约需数十秒…");
                bool ok = await DramaSynthService.ExportM4bAsync(_library, _bookId, path, (cur, tot) =>
                    DispatcherQueue.TryEnqueue(() => { if (!_disposed) exportBtn.Content = L10n.T($"正在导出（{cur}/{tot}）…"); }));
                if (_disposed) return;
                exportBtn.IsEnabled = true;
                ShowReaderAlert(ok ? "导出成功" : "当前还没有可导出的章节，请先开启声剧模式或预合成");
                if (_rightPaneOpen && _rightPaneTab == "cast") RenderRightPane();
            };
            studioStack.Children.Add(exportBtn);

            dynamicHost.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 10, 12, 10),
                Child = studioStack,
            });
        }
        }
        catch (Exception ex)
        {
            System.Diagnostics.Debug.WriteLine($"[ReaderPaneView] PopulateCastDynamicAsync failed: {ex}");
        }
    }
}
