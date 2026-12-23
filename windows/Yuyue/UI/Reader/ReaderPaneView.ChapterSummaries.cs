using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.UI.Reader;

/// <summary>
/// CRDT-synced per-chapter AI summaries on Windows: loads from Rust core, streams single-chapter
/// or batch generation via <see cref="CompanionClient"/>, pushes chapter-top headnote state into
/// <see cref="ReaderWebViewHost.SetChapterSummaryAsync"/>, and builds the left-pane TOC "摘要" view.
/// </summary>
public sealed partial class ReaderPaneView
{
    private readonly Dictionary<uint, ChapterSummaryRecord> _chapterSummaries = new();
    private readonly Dictionary<uint, string> _chapterSummaryErrors = new();
    private readonly HashSet<uint> _collapsedChapterSummaries = new();
    private uint? _generatingSummarySection;
    private string _streamingSummaryText = "";
    private bool _summaryBatchActive;
    private int _summaryBatchCompleted;
    private int _summaryBatchTotal;
    private CancellationTokenSource? _summaryCts;
    private int _summaryGenId;
    private long _lastSummaryStreamPushTicks;

    private bool IsChapterSummarySupported()
    {
        var fmt = _detail.Summary.Format;
        return fmt != BookFormat.Pdf && fmt != BookFormat.Podcast && fmt != BookFormat.Audio;
    }

    private (bool Enabled, string? Text, bool Loading, bool Collapsed, string? Error) BuildChapterSummaryState(uint section)
    {
        if (!IsChapterSummarySupported() || !_library.Prefs.ReaderChapterSummaryAtTop)
            return (false, null, false, false, null);
        if (section < _detail.Sections.Length && _detail.Sections[section].Kind != SectionKind.Text)
            return (false, null, false, false, null);

        if (_generatingSummarySection == section)
        {
            string live = _streamingSummaryText.Trim();
            return (true, live.Length == 0 ? null : live, true, false, null);
        }
        if (_chapterSummaryErrors.TryGetValue(section, out var err) && !string.IsNullOrWhiteSpace(err))
            return (true, null, false, false, err);
        if (_chapterSummaries.TryGetValue(section, out var rec))
            return (true, rec.Summary, false, _collapsedChapterSummaries.Contains(section), null);
        return (true, null, false, false, null);
    }

    private Task PushChapterSummaryToHostAsync(ReaderWebViewHost host, uint section)
    {
        var st = BuildChapterSummaryState(section);
        return host.SetChapterSummaryAsync(st.Enabled, st.Text, st.Loading, st.Collapsed, st.Error);
    }

    private async Task RefreshAllChapterSummariesAsync()
    {
        if (_disposed || !_pager.IsInitialized) return;
        try
        {
            await _pager.ForEachReadySlotAsync((host, sec) => PushChapterSummaryToHostAsync(host, sec));
        }
        catch { }
    }

    private async Task RefreshChapterSummarySectionAsync(uint section)
    {
        if (_disposed || !_pager.IsInitialized) return;
        try
        {
            await _pager.ForEachReadySlotAsync((host, sec) =>
                sec == section ? PushChapterSummaryToHostAsync(host, sec) : Task.CompletedTask);
        }
        catch { }
    }

    private void RefreshSummariesLeftPaneIfVisible()
    {
        if (_leftPaneOpen && _leftPaneTab == "summaries")
            RenderLeftPane();
    }

    private async Task LoadChapterSummariesAsync()
    {
        if (_disposed || !IsChapterSummarySupported()) return;
        string bookId = _bookId;
        string uiLang = CompanionUiLang();
        ChapterSummaryRecord[]? list = null;
        try
        {
            list = await Task.Run(() => _library.Core.ChapterSummaries(bookId, uiLang));
        }
        catch { }
        if (_disposed || list is null) return;

        _chapterSummaries.Clear();
        foreach (var rec in list)
            _chapterSummaries[rec.Section] = rec;

        await RefreshAllChapterSummariesAsync();
        RefreshSummariesLeftPaneIfVisible();
    }

    private void HandleChapterSummaryWebAction(string action, uint section)
    {
        switch (action)
        {
            case "generate":
            case "regenerate":
                _ = GenerateSingleChapterSummaryAsync(section);
                break;
            case "delete":
                _ = DeleteChapterSummaryAsync(section);
                break;
            case "collapse":
                _chapterSummaryErrors.Remove(section);
                _collapsedChapterSummaries.Add(section);
                _ = RefreshChapterSummarySectionAsync(section);
                break;
            case "expand":
                _collapsedChapterSummaries.Remove(section);
                _ = RefreshChapterSummarySectionAsync(section);
                break;
            case "hideAll":
                _library.Prefs.ReaderChapterSummaryAtTop = false;
                _library.SavePrefs();
                App.CurrentApp.BroadcastReaderSettingsChanged();
                ShowReaderAlert($"{L10n.T("已隐藏所有章首摘要")} · {L10n.T("可在「设置 › 阅读」重新开启")}");
                break;
            case "cancel":
                CancelChapterSummaryTasks();
                break;
        }
    }

    private void CancelChapterSummaryTasks()
    {
        ++_summaryGenId;
        try { _summaryCts?.Cancel(); _summaryCts?.Dispose(); } catch { }
        _summaryCts = null;
        uint? prev = _generatingSummarySection;
        _summaryBatchActive = false;
        _generatingSummarySection = null;
        _streamingSummaryText = "";
        if (!_disposed)
        {
            if (prev is uint p)
                _ = RefreshChapterSummarySectionAsync(p);
            else
                _ = RefreshAllChapterSummariesAsync();
            RefreshSummariesLeftPaneIfVisible();
        }
    }

    private async Task GenerateSingleChapterSummaryAsync(uint section)
    {
        if (_disposed || !IsChapterSummarySupported()) return;
        CancelChapterSummaryTasks();
        int genId = _summaryGenId;
        var cts = new CancellationTokenSource();
        _summaryCts = cts;
        await RunChapterSummaryGenerationAsync(section, genId, cts.Token);
    }

    private async Task FillMissingChapterSummariesAsync()
    {
        if (_disposed || !IsChapterSummarySupported()) return;
        CancelChapterSummaryTasks();
        int genId = _summaryGenId;
        var cts = new CancellationTokenSource();
        _summaryCts = cts;
        _summaryBatchActive = true;
        _summaryBatchCompleted = 0;

        var targets = ResolveSummaryTargetEntries()
            .Where(e => !_chapterSummaries.ContainsKey(e.Section))
            .Select(e => e.Section)
            .ToList();
        _summaryBatchTotal = targets.Count;
        RefreshSummariesLeftPaneIfVisible();

        try
        {
            foreach (uint sec in targets)
            {
                if (_disposed || genId != _summaryGenId || cts.IsCancellationRequested) break;
                bool ok = await RunChapterSummaryGenerationAsync(sec, genId, cts.Token);
                if (_disposed || genId != _summaryGenId || cts.IsCancellationRequested) break;
                if (ok)
                {
                    _summaryBatchCompleted++;
                    RefreshSummariesLeftPaneIfVisible();
                }
                else
                {
                    break;
                }
            }
            if (!_disposed && genId == _summaryGenId && !cts.IsCancellationRequested && _summaryBatchCompleted > 0)
            {
                ShowReaderAlert(L10n.Tr($"已生成 {_summaryBatchCompleted} 章摘要", $"Generated {_summaryBatchCompleted} chapter summaries"));
            }
        }
        finally
        {
            if (genId == _summaryGenId)
            {
                _summaryBatchActive = false;
                _generatingSummarySection = null;
                _streamingSummaryText = "";
                if (!_disposed)
                {
                    _ = RefreshAllChapterSummariesAsync();
                    RefreshSummariesLeftPaneIfVisible();
                }
            }
        }
    }

    private async Task<bool> RunChapterSummaryGenerationAsync(uint section, int genId, CancellationToken ct)
    {
        if (_disposed || genId != _summaryGenId || ct.IsCancellationRequested) return false;
        string bookId = _bookId;
        string uiLang = CompanionUiLang();

        ChapterSummaryPromptPlan? plan;
        try
        {
            plan = await Task.Run(() =>
                _library.Core.CompanionPrepareChapterSummary(bookId, section, false, uiLang), ct);
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        catch (Exception ex)
        {
            if (_disposed || genId != _summaryGenId) return false;
            _chapterSummaryErrors[section] = UserErrorFormatter.Format(ex, "读取本章正文失败，请稍后重试");
            _collapsedChapterSummaries.Remove(section);
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
            return false;
        }

        if (_disposed || genId != _summaryGenId || ct.IsCancellationRequested) return false;
        if (plan is null)
        {
            _chapterSummaryErrors[section] = L10n.T("本章暂无可总结的正文");
            _collapsedChapterSummaries.Remove(section);
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
            return false;
        }

        _chapterSummaryErrors.Remove(section);
        _collapsedChapterSummaries.Remove(section);
        _generatingSummarySection = section;
        _streamingSummaryText = "";
        _lastSummaryStreamPushTicks = 0;
        await RefreshChapterSummarySectionAsync(section);
        RefreshSummariesLeftPaneIfVisible();

        int maxTokens = (int)Math.Clamp(plan.MaxOutputTokens, 256u, 768u);
        var uiQueue = DispatcherQueue;
        try
        {
            string raw = await _library.Companion.ChatAsync(
                userPrompt: plan.UserPrompt,
                systemPrompt: plan.SystemPrompt,
                maxTokens: maxTokens,
                fast: true,
                source: UsageSource.Companion,
                ct: ct,
                onStreamRaw: partial =>
                {
                    var (preview, _) = CompanionClient.FormatStreamingPreview(partial);
                    if (string.IsNullOrEmpty(preview)) return;
                    uiQueue.TryEnqueue(() =>
                    {
                        if (_disposed || genId != _summaryGenId || _generatingSummarySection != section) return;
                        _streamingSummaryText = preview;
                        long now = Environment.TickCount64;
                        if (now - _lastSummaryStreamPushTicks >= 80)
                        {
                            _lastSummaryStreamPushTicks = now;
                            _ = RefreshChapterSummarySectionAsync(section);
                        }
                    });
                });

            ct.ThrowIfCancellationRequested();
            if (_disposed || genId != _summaryGenId) return false;

            string clean = ChapterSummaryFormat.CleanOutput(raw);
            if (string.IsNullOrWhiteSpace(clean))
                throw new UserFacingException("模型未返回内容，请调整提问方式后重试");

            var saved = await Task.Run(() => _library.Core.SaveChapterSummary(
                bookId,
                section,
                clean,
                ChapterSummarySource.Ai,
                plan.RevisionDigest,
                plan.CoveredSpans,
                uiLang), ct);

            if (_disposed || genId != _summaryGenId) return false;
            _chapterSummaries[section] = saved;
            _chapterSummaryErrors.Remove(section);
            _generatingSummarySection = null;
            _streamingSummaryText = "";
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
            return true;
        }
        catch (OperationCanceledException)
        {
            if (!_disposed && genId == _summaryGenId && _generatingSummarySection == section)
            {
                _generatingSummarySection = null;
                _streamingSummaryText = "";
                await RefreshChapterSummarySectionAsync(section);
                RefreshSummariesLeftPaneIfVisible();
            }
            return false;
        }
        catch (Exception ex)
        {
            if (_disposed || genId != _summaryGenId) return false;
            if (_generatingSummarySection == section)
            {
                _generatingSummarySection = null;
                _streamingSummaryText = "";
            }
            _chapterSummaryErrors[section] = UserErrorFormatter.Format(ex, "请求未能完成，请稍后重试");
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
            return false;
        }
    }

    private async Task DeleteChapterSummaryAsync(uint section)
    {
        if (_disposed) return;
        if (_generatingSummarySection == section)
            CancelChapterSummaryTasks();
        string bookId = _bookId;
        try
        {
            await Task.Run(() => _library.Core.DeleteChapterSummary(bookId, section));
            if (_disposed) return;
            _chapterSummaries.Remove(section);
            _chapterSummaryErrors.Remove(section);
            _collapsedChapterSummaries.Remove(section);
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
            ShowReaderAlert(L10n.T("已移除本章摘要"));
        }
        catch (Exception ex)
        {
            if (_disposed) return;
            _chapterSummaryErrors[section] = UserErrorFormatter.Format(ex, "移除摘要失败，请稍后重试");
            await RefreshChapterSummarySectionAsync(section);
            RefreshSummariesLeftPaneIfVisible();
        }
    }

    private sealed record SummaryTocEntry(uint Section, string Title, string? Anchor);

    private List<SummaryTocEntry> ResolveSummaryTargetEntries()
    {
        var outList = new List<SummaryTocEntry>();
        var seen = new HashSet<uint>();
        if (_detail.Toc.Length > 0)
        {
            foreach (var item in _detail.Toc)
            {
                if (item.Section >= _detail.Sections.Length) continue;
                if (_detail.Sections[item.Section].Kind != SectionKind.Text) continue;
                if (!seen.Add(item.Section)) continue;
                outList.Add(new SummaryTocEntry(item.Section, item.Title, item.Anchor));
            }
        }
        if (outList.Count == 0)
        {
            for (uint i = 0; i < _detail.Sections.Length; i++)
            {
                if (_detail.Sections[i].Kind != SectionKind.Text) continue;
                string title = _detail.Sections[i].Title ?? L10n.Tr($"第 {i + 1} 节", $"Section {i + 1}");
                outList.Add(new SummaryTocEntry(i, title, null));
            }
        }
        return outList;
    }

    private Grid BuildChapterSummariesPane(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var entries = ResolveSummaryTargetEntries();
        int summarizedCount = entries.Count(e => _chapterSummaries.ContainsKey(e.Section));
        int missingCount = Math.Max(0, entries.Count - summarizedCount);

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Top action strip: progress count + batch fill / stop
        var strip = new Grid { Padding = new Thickness(12, 4, 12, 8), ColumnSpacing = 6 };
        strip.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        strip.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        strip.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var ic = YYIcons.Make("doc-lines", 12, ThemeHelper.Brush(p.T2));
        ic.VerticalAlignment = VerticalAlignment.Center;
        strip.Children.Add(ic);

        var statusTb = L10n.Skip(new TextBlock
        {
            Text = _summaryBatchActive
                ? L10n.Tr($"生成中 {_summaryBatchCompleted}/{_summaryBatchTotal}", $"Generating {_summaryBatchCompleted}/{_summaryBatchTotal}")
                : L10n.Tr($"已生成 {summarizedCount} / {entries.Count} 章", $"{summarizedCount} / {entries.Count} summarized"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(_summaryBatchActive ? p.T2 : p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(statusTb, 1);
        strip.Children.Add(statusTb);

        if (_summaryBatchActive)
        {
            var stopBtn = new Button
            {
                Content = L10n.T("停止"),
                FontSize = 11,
                Padding = new Thickness(8, 2, 8, 2),
                CornerRadius = new CornerRadius(10),
                BorderThickness = new Thickness(0),
                Background = ThemeHelper.Brush(p.Inset),
                Foreground = ThemeHelper.Brush(p.T2),
            };
            stopBtn.Click += (_, _) => CancelChapterSummaryTasks();
            Grid.SetColumn(stopBtn, 2);
            strip.Children.Add(stopBtn);
        }
        else if (missingCount > 0)
        {
            var fillBtn = new Button
            {
                Content = L10n.Tr($"补齐 {missingCount} 章", $"Fill {missingCount}"),
                FontSize = 11,
                Padding = new Thickness(8, 2, 8, 2),
                CornerRadius = new CornerRadius(10),
                BorderThickness = new Thickness(0),
                Background = ThemeHelper.Brush(p.Inset),
                Foreground = ThemeHelper.Brush(p.T2),
            };
            fillBtn.Click += (_, _) => _ = FillMissingChapterSummariesAsync();
            Grid.SetColumn(fillBtn, 2);
            strip.Children.Add(fillBtn);
        }
        root.Children.Add(strip);

        if (entries.Count == 0)
        {
            var empty = new TextBlock
            {
                Text = L10n.T("这本书没有可总结的正文章节"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T3),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(16, 48, 16, 0),
            };
            Grid.SetRow(empty, 1);
            root.Children.Add(empty);
            return root;
        }

        var list = new StackPanel { Spacing = 2, Padding = new Thickness(8, 0, 8, 24) };
        foreach (var entry in entries)
        {
            uint sec = entry.Section;
            bool isCurrent = sec == _currentSection;
            _chapterSummaries.TryGetValue(sec, out var rec);
            bool isGen = _generatingSummarySection == sec;
            _chapterSummaryErrors.TryGetValue(sec, out var err);

            var rowStack = new StackPanel { Spacing = 4 };
            var head = new Grid { ColumnSpacing = 6 };
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var titleTb = L10n.Skip(new TextBlock
            {
                Text = entry.Title,
                FontSize = isCurrent ? 12.5 : 12,
                FontWeight = isCurrent ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(isCurrent ? tc.Accent : p.T1),
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            });
            head.Children.Add(titleTb);

            if (isGen)
            {
                var stopSmall = new Button
                {
                    Content = L10n.T("停止"),
                    FontSize = 11,
                    Padding = new Thickness(6, 1, 6, 1),
                    CornerRadius = new CornerRadius(8),
                    BorderThickness = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    Foreground = ThemeHelper.Brush(p.T3),
                };
                stopSmall.Click += (_, _) => CancelChapterSummaryTasks();
                Grid.SetColumn(stopSmall, 1);
                head.Children.Add(stopSmall);
            }
            else if (rec is null)
            {
                var genSmall = new Button
                {
                    Content = err is null ? L10n.T("生成") : L10n.T("重试"),
                    FontSize = 11,
                    Padding = new Thickness(7, 1, 7, 1),
                    CornerRadius = new CornerRadius(9),
                    BorderThickness = new Thickness(0),
                    Background = ThemeHelper.Brush(p.Inset),
                    Foreground = ThemeHelper.Brush(p.T2),
                };
                genSmall.Click += (_, _) => _ = GenerateSingleChapterSummaryAsync(sec);
                Grid.SetColumn(genSmall, 1);
                head.Children.Add(genSmall);
            }
            rowStack.Children.Add(head);

            string bodyText = isGen
                ? (!string.IsNullOrWhiteSpace(_streamingSummaryText)
                    ? ChapterSummaryFormat.PreviewLine(_streamingSummaryText)
                    : L10n.T("正在梳理本章…"))
                : !string.IsNullOrWhiteSpace(err)
                    ? err
                    : rec is not null
                        ? ChapterSummaryFormat.PreviewLine(rec.Summary)
                        : L10n.Tr("暂无摘要", "No summary yet");

            var bodyTb = L10n.Skip(new TextBlock
            {
                Text = bodyText,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(rec is not null || (isGen && !string.IsNullOrWhiteSpace(_streamingSummaryText)) ? p.T2 : p.T3),
                TextWrapping = TextWrapping.Wrap,
                MaxLines = 2,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            rowStack.Children.Add(bodyTb);

            var ctx = new MenuFlyout();
            if (rec is not null)
            {
                var redoItem = new MenuFlyoutItem { Text = L10n.T("重写摘要") };
                redoItem.Click += (_, _) => _ = GenerateSingleChapterSummaryAsync(sec);
                ctx.Items.Add(redoItem);

                var delItem = new MenuFlyoutItem { Text = L10n.T("移除摘要") };
                delItem.Click += (_, _) => _ = DeleteChapterSummaryAsync(sec);
                ctx.Items.Add(delItem);
            }
            else
            {
                var genItem = new MenuFlyoutItem { Text = L10n.T("生成摘要") };
                genItem.Click += (_, _) => _ = GenerateSingleChapterSummaryAsync(sec);
                ctx.Items.Add(genItem);
            }

            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(10, 8, 10, 8),
                CornerRadius = new CornerRadius(8),
                BorderThickness = new Thickness(0),
                Background = isCurrent ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent),
                UseSystemFocusVisuals = false,
                Content = rowStack,
                ContextFlyout = ctx,
            };
            btn.Click += async (_, _) =>
            {
                PushHistoryPoint();
                RecordReturnOrigin();
                await JumpToTocAsync(sec, entry.Anchor);
            };
            list.Children.Add(btn);
        }

        var scroller = new ScrollViewer
        {
            Content = list,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        Grid.SetRow(scroller, 1);
        root.Children.Add(scroller);
        return root;
    }
}
