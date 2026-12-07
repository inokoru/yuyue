using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;
using Yuyue.Audiobook;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Shelf;

namespace Yuyue.UI.Library;

public sealed partial class LibraryView
{
    private async Task<XamlRoot?> WaitForXamlRootAsync(int timeoutMs = 4000)
    {
        if (RootGrid.XamlRoot is { } existing)
            return existing;

        var tcs = new TaskCompletionSource<XamlRoot?>(TaskCreationOptions.RunContinuationsAsynchronously);
        void OnLoaded(object sender, RoutedEventArgs e)
        {
            if (RootGrid.XamlRoot is { } xr)
                tcs.TrySetResult(xr);
        }

        RootGrid.Loaded += OnLoaded;
        try
        {
            if (RootGrid.XamlRoot is { } immediate)
                return immediate;

            long deadline = Environment.TickCount64 + timeoutMs;
            while (Environment.TickCount64 < deadline)
            {
                if (RootGrid.XamlRoot is { } xr)
                    return xr;
                var completed = await Task.WhenAny(tcs.Task, Task.Delay(50));
                if (completed == tcs.Task && tcs.Task.Result is { } loadedXr)
                    return loadedXr;
            }
            return RootGrid.XamlRoot;
        }
        finally
        {
            RootGrid.Loaded -= OnLoaded;
        }
    }

    private void ConfigureDialogTheme(ContentDialog dlg)
    {
        var theme = _library.Prefs.ToElementTheme();
        bool dark = ThemeHelper.IsDark(theme);
        dlg.RequestedTheme = theme;
        ThemeHelper.ApplyControlThemeResources(dlg.Resources, dark, _library.Prefs.Tint);
    }

    private static string FormatImportError(Exception ex) => ex switch
    {
        CoreException.Protected => L10n.T("此书受 DRM 版权保护，暂无法打开"),
        CoreException.Unsupported => L10n.T("不支持这种文件，目前能打开 EPUB、PDF、MOBI、AZW3、TXT、MD"),
        CoreException.BadBook bad => FormatBadBookError(bad.detail),
        CoreException.NotFound => L10n.T("找不到此书文件，可能已被移动或删除"),
        CoreException.Io io => string.IsNullOrWhiteSpace(io.detail) ? L10n.T("无法读取文件") : L10n.T($"出错了（{io.detail}）"),
        CoreException.Invalid inv => string.IsNullOrWhiteSpace(inv.detail) ? L10n.T("文件参数无效") : inv.detail,
        CoreException.Db db => string.IsNullOrWhiteSpace(db.detail) ? L10n.T("出错了") : L10n.T($"出错了（{db.detail}）"),
        _ => string.IsNullOrWhiteSpace(ex.Message) ? L10n.T("未知错误") : ex.Message,
    };

    private static string FormatBadBookError(string? detail)
    {
        if (string.IsNullOrWhiteSpace(detail))
            return L10n.T("无法读取此书，文件可能已损坏或格式不匹配");
        if (detail.Contains("empty", StringComparison.OrdinalIgnoreCase))
            return L10n.T("这个文件是空的，里面没有内容");
        if (detail.Contains("too large", StringComparison.OrdinalIgnoreCase))
            return L10n.T("这本书太大了，读不进来");
        return L10n.T("无法读取此书，文件可能已损坏或格式不匹配");
    }

    private sealed class ImportRowState
    {
        public string FileName { get; init; } = "";
        public string Status { get; set; } = "pending"; // pending | importing | imported | exists | failed
        public string? Detail { get; set; }
    }

    private sealed record PendingBookImport(
        string DisplayName,
        string? FilePath,
        string? ResourceDir,
        bool LinkSource,
        string? ZipArchivePath = null,
        string? ZipEntryName = null,
        uint ZipEntryIndex = 0);

    public async Task ImportPathsAsync(IReadOnlyList<string> rawPaths, bool openFirst = false, string source = "picker", string? targetCollectionId = null, bool linkSource = false)
    {
        if (rawPaths.Count == 0) return;

        string archiveScratch = Path.Combine(_library.DataDir, "cache", $"import-{Guid.NewGuid():N}");
        try
        {
            await ImportPathsCoreAsync(rawPaths, openFirst, targetCollectionId, linkSource, archiveScratch);
        }
        finally
        {
            try { if (Directory.Exists(archiveScratch)) Directory.Delete(archiveScratch, recursive: true); } catch { }
        }
    }

    private async Task ImportPathsCoreAsync(IReadOnlyList<string> rawPaths, bool openFirst, string? targetCollectionId, bool linkSource, string archiveScratch)
    {
        string? targetColName = !string.IsNullOrWhiteSpace(targetCollectionId)
            ? _collections.FirstOrDefault(c => string.Equals(c.Id, targetCollectionId, StringComparison.OrdinalIgnoreCase))?.Name
            : null;

        var audioCandidates = new List<string>();
        var bookItems = new List<PendingBookImport>();
        var seenBookKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var failures = new List<(string FileName, string Reason)>();
        string? snapshotPath = null;

        void AddBookFile(string filePath, string? resourceDir = null, bool link = false)
        {
            if (seenBookKeys.Add("file:" + filePath))
            {
                bookItems.Add(new PendingBookImport(
                    DisplayName: Path.GetFileName(filePath),
                    FilePath: filePath,
                    ResourceDir: string.IsNullOrWhiteSpace(resourceDir) ? null : resourceDir,
                    LinkSource: link));
            }
        }

        void AddZipEntryLink(string archivePath, BookArchiveEntry entry)
        {
            string key = $"zip:{archivePath}|{entry.Entry}";
            if (seenBookKeys.Add(key))
            {
                bookItems.Add(new PendingBookImport(
                    DisplayName: entry.Name,
                    FilePath: null,
                    ResourceDir: null,
                    LinkSource: true,
                    ZipArchivePath: archivePath,
                    ZipEntryName: entry.Entry,
                    ZipEntryIndex: entry.Index));
            }
        }

        async Task HandleZipArchiveAsync(string zipPath)
        {
            try
            {
                if (linkSource)
                {
                    var inspected = await Task.Run(() => _library.Core.InspectBookArchive(zipPath));
                    if (inspected.HasAudio)
                        audioCandidates.Add(zipPath);
                    else if (inspected.Entries.Length == 0 && inspected.Failures.Length == 0)
                        AddBookFile(zipPath, link: true);
                    foreach (var entry in inspected.Entries)
                        AddZipEntryLink(zipPath, entry);
                    foreach (var failure in inspected.Failures)
                        failures.Add((failure.Name, failure.Reason));
                }
                else
                {
                    string into = Path.Combine(archiveScratch, Guid.NewGuid().ToString("N"));
                    var archive = await Task.Run(() => _library.Core.UnzipBooks(zipPath, into));
                    if (archive.HasAudio)
                        audioCandidates.Add(zipPath);
                    else if (archive.Files.Length == 0 && archive.Failures.Length == 0)
                        AddBookFile(zipPath, link: false);
                    foreach (var book in archive.Files)
                        AddBookFile(book, link: false);
                    foreach (var failure in archive.Failures)
                        failures.Add((failure.Name, failure.Reason));
                }
            }
            catch (Exception ex)
            {
                failures.Add((Path.GetFileName(zipPath), FormatImportError(ex)));
            }
        }

        foreach (var path in rawPaths)
        {
            if (string.IsNullOrWhiteSpace(path)) continue;
            if (path.EndsWith(".yuyue", StringComparison.OrdinalIgnoreCase) && File.Exists(path))
            {
                snapshotPath = path;
                continue;
            }
            if (Directory.Exists(path))
            {
                try
                {
                    var dirFiles = Directory.EnumerateFiles(path, "*.*", SearchOption.AllDirectories).ToList();
                    var dirEbooks = dirFiles
                        .Where(f => LibraryService.SupportedExtensions.Contains(Path.GetExtension(f).ToLowerInvariant()))
                        .ToList();
                    var dirZips = dirFiles
                        .Where(f => string.Equals(Path.GetExtension(f), ".zip", StringComparison.OrdinalIgnoreCase))
                        .ToList();
                    bool hasAudio = dirFiles.Any(f =>
                    {
                        string fExt = Path.GetExtension(f).ToLowerInvariant();
                        return AudiobookImporter.Extensions.Contains(fExt) || AudiobookImporter.DrmExtensions.Contains(fExt);
                    });
                    if (hasAudio)
                    {
                        audioCandidates.Add(path);
                        foreach (var eb in dirEbooks)
                        {
                            if (Path.GetExtension(eb).ToLowerInvariant() is not (".txt" or ".md" or ".markdown"))
                                AddBookFile(eb, path, link: linkSource);
                        }
                    }
                    else
                    {
                        foreach (var eb in dirEbooks)
                            AddBookFile(eb, path, link: linkSource);
                        foreach (var zip in dirZips)
                            await HandleZipArchiveAsync(zip);
                    }
                }
                catch (Exception ex)
                {
                    string dirName = Path.GetFileName(path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
                    failures.Add((string.IsNullOrEmpty(dirName) ? path : dirName, FormatImportError(ex)));
                }
                continue;
            }
            if (!File.Exists(path)) continue;
            string ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext == ".zip")
            {
                await HandleZipArchiveAsync(path);
                continue;
            }
            if (AudiobookImporter.IsAudiobookOrArchivePath(path))
            {
                audioCandidates.Add(path);
                continue;
            }
            if (LibraryService.SupportedExtensions.Contains(ext))
                AddBookFile(path, link: linkSource);
        }

        if (snapshotPath is null && audioCandidates.Count == 0 && bookItems.Count == 0)
        {
            if (failures.Count > 0)
            {
                var firstFail = failures[0];
                ShowToast(L10n.T($"导入失败 ({firstFail.FileName})：{firstFail.Reason}"));
            }
            else
            {
                ShowToast(L10n.T("未找到可导入的书籍或有声书（支持 EPUB / PDF / TXT / MD / MOBI / 有声书 / .yuyue 快照）"));
            }
            return;
        }

        if (snapshotPath is not null)
        {
            var snapXr = await WaitForXamlRootAsync();
            if (snapXr is not null)
            {
                try
                {
                    await SnapshotAndConflictDialogs.ShowSnapshotImportDialogAsync(_ownerWindow, snapXr, _library, snapshotPath);
                }
                catch (Exception ex)
                {
                    ShowToast(L10n.T($"恢复快照失败：{FormatImportError(ex)}"));
                }
            }
            else
            {
                ShowToast(L10n.T("窗口尚未就绪，请重试导入快照"));
            }
            return;
        }

        if (audioCandidates.Count > 0)
        {
            var audXr = await WaitForXamlRootAsync();
            if (audXr is not null)
            {
                try
                {
                    var importedAudio = await AudiobookImporter.ShowImportSheetAsync(_ownerWindow, audXr, _library, audioCandidates);
                    if (importedAudio is not null)
                    {
                        if (!string.IsNullOrWhiteSpace(targetCollectionId))
                        {
                            try { _library.SetInCollection(targetCollectionId, importedAudio.Id, true); } catch { }
                        }
                        RefreshBooks();
                        ShowToast(!string.IsNullOrWhiteSpace(targetColName)
                            ? L10n.T($"已导入《{importedAudio.Title}》并加入「{targetColName}」")
                            : L10n.T($"已导入《{importedAudio.Title}》"));
                        if (openFirst) TryOpenBook(importedAudio);
                    }
                }
                catch (Exception ex)
                {
                    string reason = FormatImportError(ex);
                    if (bookItems.Count > 0)
                        failures.Add((L10n.T("有声书"), reason));
                    else
                        ShowToast(L10n.T($"有声书导入失败：{reason}"));
                }
            }
            else
            {
                ShowToast(L10n.T("窗口尚未就绪，请重试导入有声书"));
            }
        }

        if (bookItems.Count == 0)
        {
            if (failures.Count > 0)
            {
                var firstFail = failures[0];
                ShowToast(L10n.T($"导入失败 ({firstFail.FileName})：{firstFail.Reason}"));
            }
            return;
        }

        var existingIds = new HashSet<string>(_library.GetBooks().Select(b => b.Id), StringComparer.OrdinalIgnoreCase);
        var rows = bookItems.Select(item => new ImportRowState { FileName = item.DisplayName, Status = "pending" }).ToList();
        foreach (var (fn, reason) in failures)
            rows.Add(new ImportRowState { FileName = fn, Status = "failed", Detail = reason });

        _importCardAutoHideTimer?.Stop();
        BookSummary? firstImported = null;
        BookSummary? firstExisted = null;
        string? firstImportNotice = null;
        int newlyImported = 0;
        int alreadyExisted = 0;

        for (int i = 0; i < bookItems.Count; i++)
        {
            var item = bookItems[i];
            rows[i].Status = "importing";
            RenderImportProgressCard(rows, done: i, total: bookItems.Count, newlyImported, alreadyExisted, failures.Count, targetColName, targetCollectionId, revealBook: null, finished: false);
            try
            {
                BookSummary imported;
                if (item.ZipArchivePath is not null)
                {
                    imported = await _library.LinkZipEntryWithExtrasAsync(
                        item.ZipArchivePath,
                        item.ZipEntryName!,
                        item.ZipEntryIndex);
                }
                else
                {
                    // Extracted archive entries must be copied into the library before their scratch files go away.
                    bool link = item.LinkSource && !item.FilePath!.StartsWith(archiveScratch + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase);
                    imported = await _library.ImportBookWithExtrasAsync(item.FilePath!, linkSource: link, resourceDir: item.ResourceDir);
                }
                if (firstImportNotice is null)
                {
                    var notice = _library.TakeImportNotice(imported.Id);
                    if (!string.IsNullOrWhiteSpace(notice)) firstImportNotice = notice;
                }
                else
                {
                    _ = _library.TakeImportNotice(imported.Id);
                }
                bool existed = !existingIds.Add(imported.Id);
                if (!string.IsNullOrWhiteSpace(targetCollectionId))
                {
                    try { _library.SetInCollection(targetCollectionId, imported.Id, true); } catch { }
                }
                if (existed)
                {
                    alreadyExisted++;
                    firstExisted ??= imported;
                    rows[i].Status = "exists";
                    rows[i].Detail = !string.IsNullOrWhiteSpace(targetColName)
                        ? L10n.T($"已在书库中，已加入「{targetColName}」")
                        : L10n.T("已在书库中");
                }
                else
                {
                    newlyImported++;
                    firstImported ??= imported;
                    rows[i].Status = "imported";
                    rows[i].Detail = imported.Title;
                }
            }
            catch (Exception ex)
            {
                string reason = FormatImportError(ex);
                failures.Add((item.DisplayName, reason));
                rows[i].Status = "failed";
                rows[i].Detail = reason;
            }
        }

        if (newlyImported > 0 || alreadyExisted > 0)
            RefreshBooks();

        var revealBook = firstImported ?? firstExisted;
        RenderImportProgressCard(rows, done: bookItems.Count, total: bookItems.Count, newlyImported, alreadyExisted, failures.Count, targetColName, targetCollectionId, revealBook, finished: true);
        if (!string.IsNullOrWhiteSpace(firstImportNotice))
            ShowToast(L10n.T(firstImportNotice));

        if (openFirst && firstImported is not null)
            TryOpenBook(firstImported);

        if (failures.Count == 0 && !_disposed)
        {
            _importCardAutoHideTimer?.Stop();
            _importCardAutoHideTimer = new DispatcherTimer { Interval = System.TimeSpan.FromSeconds(8) };
            _importCardAutoHideTimer.Tick += (_, _) =>
            {
                _importCardAutoHideTimer.Stop();
                if (!_disposed) ImportProgressCard.Visibility = Visibility.Collapsed;
            };
            _importCardAutoHideTimer.Start();
        }
    }

    private void RenderImportProgressCard(
        List<ImportRowState> rows,
        int done,
        int total,
        int newlyImported,
        int alreadyExisted,
        int failCount,
        string? targetColName,
        string? targetCollectionId,
        BookSummary? revealBook,
        bool finished)
    {
        if (_disposed) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        ImportProgressContent.Children.Clear();

        // Header row: status indicator + summary title + close button
        var head = new Grid { ColumnSpacing = 8 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        if (!finished)
        {
            head.Children.Add(new ProgressRing { Width = 15, Height = 15, IsActive = true, VerticalAlignment = VerticalAlignment.Center });
        }
        else
        {
            var iconColor = (newlyImported > 0 || alreadyExisted > 0) ? p.Ok : p.Danger;
            head.Children.Add(YYIcons.Make((newlyImported > 0 || alreadyExisted > 0) ? "check-circle" : "info-circle", 15, ThemeHelper.Brush(iconColor)));
        }

        string titleText;
        if (!finished)
        {
            titleText = !string.IsNullOrWhiteSpace(targetColName)
                ? L10n.T($"正在导入「{targetColName}」({done + 1} / {total})…")
                : L10n.T($"正在导入 {done + 1} / {total}…");
        }
        else
        {
            var parts = new List<string>();
            if (newlyImported > 0) parts.Add(L10n.T($"已导入 {newlyImported} 本"));
            if (alreadyExisted > 0) parts.Add(L10n.T($"已存在 {alreadyExisted} 本"));
            if (failCount > 0) parts.Add(L10n.T($"{failCount} 本失败"));
            titleText = parts.Count > 0 ? string.Join(" · ", parts) : L10n.T("导入完成");
            if (!string.IsNullOrWhiteSpace(targetColName) && (newlyImported > 0 || alreadyExisted > 0))
                titleText += $" · {targetColName}";
        }

        var titleTb = L10n.Skip(new TextBlock
        {
            Text = titleText,
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(titleTb, 1);
        head.Children.Add(titleTb);

        var closeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Width = 22,
            Height = 22,
            MinWidth = 22,
            MinHeight = 22,
            Padding = new Thickness(0),
            Content = YYIcons.Make("xmark", 10.5, ThemeHelper.Brush(p.T3)),
        };
        closeBtn.Click += (_, _) =>
        {
            _importCardAutoHideTimer?.Stop();
            ImportProgressCard.Visibility = Visibility.Collapsed;
        };
        Grid.SetColumn(closeBtn, 2);
        head.Children.Add(closeBtn);
        ImportProgressContent.Children.Add(head);

        if (!finished)
        {
            ImportProgressContent.Children.Add(new ProgressBar
            {
                Minimum = 0,
                Maximum = Math.Max(1, total),
                Value = Math.Clamp(done, 0, Math.Max(1, total)),
                Height = 3,
            });
        }

        // Per-file rows
        var listStack = new StackPanel { Spacing = 4 };
        foreach (var r in rows)
        {
            var rg = new Grid { ColumnSpacing = 8 };
            rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var fnTb = L10n.Skip(new TextBlock
            {
                Text = r.FileName,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(r.Status == "failed" ? p.Danger : p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            });
            if (!string.IsNullOrWhiteSpace(r.Detail))
                ToolTipService.SetToolTip(fnTb, r.Detail);
            rg.Children.Add(fnTb);

            var (stLabel, stColor) = r.Status switch
            {
                "importing" => (L10n.T("导入中…"), tc.Accent),
                "imported" => (L10n.T("已导入"), p.Ok),
                "exists" => (L10n.T("已存在"), p.T2),
                "failed" => (L10n.T("失败"), p.Danger),
                _ => (L10n.T("等待中"), p.T3),
            };
            var stTb = L10n.Skip(new TextBlock
            {
                Text = stLabel,
                FontSize = 11,
                FontWeight = r.Status is "importing" or "imported" ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(stColor),
                VerticalAlignment = VerticalAlignment.Center,
            });
            if (!string.IsNullOrWhiteSpace(r.Detail))
                ToolTipService.SetToolTip(stTb, r.Detail);
            Grid.SetColumn(stTb, 1);
            rg.Children.Add(stTb);
            listStack.Children.Add(rg);

            if (r.Status == "failed" && !string.IsNullOrWhiteSpace(r.Detail))
            {
                listStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = r.Detail,
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 2,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, -2, 0, 2),
                }));
            }
        }
        ImportProgressContent.Children.Add(new ScrollViewer
        {
            MaxHeight = 148,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listStack,
        });

        if (finished && revealBook is not null)
        {
            var footRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 2, 0, 0) };
            var bookCap = revealBook;
            var colCap = targetCollectionId;
            var revealBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                FontSize = 11.5,
                Content = L10n.T("在书架里显示"),
            };
            revealBtn.Click += (_, _) =>
            {
                _importCardAutoHideTimer?.Stop();
                ImportProgressCard.Visibility = Visibility.Collapsed;
                RevealBookInShelf(bookCap.Id, colCap);
            };
            footRow.Children.Add(revealBtn);

            if (newlyImported + alreadyExisted == 1)
            {
                var openBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                    Height = 28,
                    MinHeight = 28,
                    FontSize = 11.5,
                    Content = L10n.T("打开"),
                };
                openBtn.Click += (_, _) =>
                {
                    _importCardAutoHideTimer?.Stop();
                    ImportProgressCard.Visibility = Visibility.Collapsed;
                    TryOpenBook(bookCap);
                };
                footRow.Children.Add(openBtn);
            }
            ImportProgressContent.Children.Add(footRow);
        }

        ImportProgressCard.Visibility = Visibility.Visible;
    }

    private void LibraryFileDrag_Over(object sender, DragEventArgs e)
    {
        if (e.Handled || !e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        _ownerWindow.ShowFileDropHint(ActiveCollectionName);
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.Handled = true;
    }

    private void LibraryFileDrag_Leave(object sender, DragEventArgs e) => _ownerWindow.HideFileDropHint();

    private async void LibraryFileDrag_Drop(object sender, DragEventArgs e)
    {
        _ownerWindow.HideFileDropHint();
        if (e.Handled || !e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.Handled = true;
        var deferral = e.GetDeferral();
        var collection = ActiveCollectionId;
        IReadOnlyList<string> paths;
        try
        {
            var items = await e.DataView.GetStorageItemsAsync();
            paths = items.Select(item => item.Path).Where(path => !string.IsNullOrWhiteSpace(path)).ToArray();
        }
        catch (Exception ex)
        {
            ShowToast(L10n.T($"导入失败：{FormatImportError(ex)}"));
            return;
        }
        finally
        {
            deferral.Complete();
        }
        await ImportPathsAsync(paths, source: "drag_drop", targetCollectionId: collection);
    }

    private async Task PickAndImportBooksAsync(bool linkSource = false)
    {
        try
        {
            var files = await NativePickerHelper.PickMultipleFilesAsync(_ownerWindow, linkSource
                ? [.. LibraryService.SupportedExtensions, ".zip"]
                : [.. LibraryService.SupportedExtensions, ".mp3", ".m4b", ".m4a", ".zip"]);
            if (files.Count > 0)
                await ImportPathsAsync(files, openFirst: false, targetCollectionId: ActiveCollectionId, linkSource: linkSource);
        }
        catch (Exception ex)
        {
            ShowToast(L10n.T($"导入失败：{FormatImportError(ex)}"));
        }
    }

    private async Task PickAndImportAudiobookAsync()
    {
        try
        {
            string? folder = await NativePickerHelper.PickSingleFolderAsync(_ownerWindow);
            if (!string.IsNullOrEmpty(folder))
            {
                await ImportPathsAsync([folder], openFirst: false, targetCollectionId: ActiveCollectionId);
            }
        }
        catch (Exception ex)
        {
            ShowToast(L10n.T($"有声书导入失败：{FormatImportError(ex)}"));
        }
    }

    private void ShowWifiTransfer()
    {
        if (RootGrid.XamlRoot is { } xr)
            _ = ShelfFeaturesDialogs.ShowWifiTransferDialogAsync(xr, _library, () => DispatcherQueue.TryEnqueue(RefreshBooks));
    }

    private void ShowRemoteLibrary()
    {
        if (RootGrid.XamlRoot is { } xr)
            _ = _library.RemoteLibraries.ShowRemoteLibraryModalAsync(xr, () => DispatcherQueue.TryEnqueue(RefreshBooks));
    }

    private async Task ImportSnapshotAsync()
    {
        try
        {
            var xr = await WaitForXamlRootAsync();
            if (xr is null) return;
            await SnapshotAndConflictDialogs.ShowSnapshotImportDialogAsync(_ownerWindow, xr, _library);
        }
        catch (Exception ex)
        {
            ShowToast(L10n.T($"恢复快照失败：{FormatImportError(ex)}"));
        }
    }

    public async Task PromptAddRecordBookAsync(ReadingStatus defaultStatus)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var titleBox = new TextBox { Header = L10n.T("书名"), PlaceholderText = L10n.T("书名") };
        var authorBox = new TextBox { Header = L10n.T("作者（可选）"), PlaceholderText = L10n.T("几位作者用顿号隔开") };
        var hint = new TextBlock
        {
            Text = L10n.T("作者、页数、封面以后在书的页面里补，不补也行。"),
            FontSize = 11.5,
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap,
        };

        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = L10n.T("添加书籍"),
            PrimaryButtonText = L10n.T("加入"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = new StackPanel { Spacing = 12, MinWidth = 340, Children = { titleBox, authorBox, hint } },
        };
        ConfigureDialogTheme(dlg);
        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary) return;
        string title = (titleBox.Text ?? "").Trim();
        if (string.IsNullOrEmpty(title)) return;
        string[] authors = (authorBox.Text ?? "")
            .Split(['、', ',', '，', ';', '；'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

        try
        {
            var added = _library.Core.AddRecordBook(title, authors, defaultStatus);
            RefreshBooks();
            ShowToast($"已加入《{added.Title}》");
        }
        catch (Exception ex)
        {
            ShowToast($"记录失败：{ex.Message}");
        }
    }

    private async Task ShowEditBookDialogAsync(BookSummary book)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var titleBox = new TextBox { Header = L10n.T("书名"), Text = book.Title, PlaceholderText = L10n.T("留空则使用文件自带信息") };
        var authorBox = new TextBox { Header = L10n.T("作者"), Text = string.Join("、", book.Authors), PlaceholderText = L10n.T("几位作者用顿号隔开") };
        byte[]? pickedCoverBytes = null;
        var coverStatus = new TextBlock { Text = L10n.T("保持当前封面"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
        var pickCoverBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("换封面"),
        };
        pickCoverBtn.Click += async (_, _) =>
        {
            try
            {
                string? img = await NativePickerHelper.PickSingleFileAsync(_ownerWindow, [".png", ".jpg", ".jpeg", ".webp"]);
                if (!string.IsNullOrEmpty(img) && File.Exists(img))
                {
                    pickedCoverBytes = await File.ReadAllBytesAsync(img);
                    coverStatus.Text = Path.GetFileName(img);
                }
            }
            catch (Exception ex)
            {
                ShowToast($"读取封面失败：{ex.Message}");
            }
        };

        var coverRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { pickCoverBtn, coverStatus } };
        var noteTb = new TextBlock
        {
            Text = L10n.T("仅修改书架显示信息，不会改动原文件。"),
            FontSize = 11.5,
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap,
        };
        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = L10n.T("编辑信息"),
            PrimaryButtonText = L10n.T("确定"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = new StackPanel { Spacing = 12, MinWidth = 360, Children = { titleBox, authorBox, coverRow, noteTb } },
        };
        ConfigureDialogTheme(dlg);

        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary) return;
        string newTitle = (titleBox.Text ?? "").Trim();
        if (string.IsNullOrEmpty(newTitle)) return;
        string[] newAuthors = (authorBox.Text ?? "")
            .Split(['、', ',', '，', ';', '；'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

        try
        {
            _library.EditBookInfo(book.Id, newTitle, newAuthors);
            if (pickedCoverBytes is { Length: > 0 })
            {
                BookVisuals.InvalidateCoverCache(book.CoverPath);
                _library.SetCover(book.Id, pickedCoverBytes);
            }
            RefreshBooks();
            ShowToast("已保存书籍信息");
        }
        catch (Exception ex)
        {
            ShowToast($"保存失败：{ex.Message}");
        }
    }

    private async Task ShowPickCollectionDialogAsync(IReadOnlyList<BookSummary> books)
    {
        if (RootGrid.XamlRoot is not { } xr || books.Count == 0) return;
        var listStack = new StackPanel { Spacing = 8 };
        var checks = new List<(BookCollection Col, CheckBox Box)>();

        foreach (var col in _collections)
        {
            bool allIn = books.All(b => b.Collections.Contains(col.Id, StringComparer.OrdinalIgnoreCase));
            bool anyIn = books.Any(b => b.Collections.Contains(col.Id, StringComparer.OrdinalIgnoreCase));
            var cb = new CheckBox
            {
                Content = col.Name,
                IsThreeState = anyIn && !allIn,
                IsChecked = allIn ? true : (anyIn ? null : false),
            };
            checks.Add((col, cb));
            listStack.Children.Add(cb);
        }

        var newColBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("搜索或新建合集"),
            Margin = new Thickness(0, 6, 0, 0),
        };
        var body = new StackPanel { Spacing = 8, MinWidth = 320 };
        body.Children.Add(new ScrollViewer { MaxHeight = 240, Content = listStack });
        body.Children.Add(newColBox);

        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = books.Count == 1 ? L10n.T("加入合集") : L10n.T($"将 {books.Count} 本书加入合集"),
            PrimaryButtonText = L10n.T("确定"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = body,
        };
        ConfigureDialogTheme(dlg);
        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary) return;

        try
        {
            foreach (var (col, cb) in checks)
            {
                if (cb.IsChecked is null) continue;
                bool inside = cb.IsChecked == true;
                foreach (var b in books)
                    _library.SetInCollection(col.Id, b.Id, inside);
            }

            string newName = (newColBox.Text ?? "").Trim();
            if (!string.IsNullOrEmpty(newName))
            {
                var created = _library.CreateCollection(newName, books[0].Id);
                for (int i = 1; i < books.Count; i++)
                    _library.SetInCollection(created.Id, books[i].Id, true);
            }
            RefreshBooks();
            ShowToast("已加入合集");
        }
        catch (Exception ex)
        {
            ShowToast($"更新合集失败：{ex.Message}");
        }
    }

    private async Task CreateNewCollectionDialogAsync()
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var nameBox = new TextBox { Header = L10n.T("输入合集名称，创建后可直接拖入书籍。"), PlaceholderText = L10n.T("合集名称") };
        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = L10n.T("新建合集"),
            PrimaryButtonText = L10n.T("创建"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = nameBox,
        };
        ConfigureDialogTheme(dlg);
        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary) return;
        string name = (nameBox.Text ?? "").Trim();
        if (string.IsNullOrEmpty(name)) return;
        try
        {
            _library.CreateCollection(name);
            RefreshBooks();
            ShowToast($"已创建合集「{name}」");
        }
        catch (Exception ex)
        {
            ShowToast($"创建合集失败：{ex.Message}");
        }
    }

    private async Task ShowPairAudiobookDialogAsync(BookSummary book)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var audios = _shelfBooks.Where(b => b.Format == BookFormat.Audio).ToList();
        if (audios.Count == 0)
        {
            ShowToast("书架上还没有有声书，可以先导入 .m4b / .mp3 文件或文件夹后再配对。");
            return;
        }
        var combo = new ComboBox
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            ItemsSource = audios.Select(a => a.Title).ToList(),
            SelectedIndex = 0,
        };
        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = L10n.T($"合成听读书 · 《{book.Title}》"),
            PrimaryButtonText = L10n.T("开始合成"),
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Primary,
            Content = new StackPanel
            {
                Spacing = 10,
                MinWidth = 340,
                Children =
                {
                    new TextBlock { Text = L10n.T("合成以后听到哪句，书页就走到哪句。"), TextWrapping = TextWrapping.Wrap, FontSize = 12.5 },
                    combo,
                },
            },
        };
        ConfigureDialogTheme(dlg);
        if (await dlg.ShowSafeAsync(_library.Prefs.Tint) != ContentDialogResult.Primary || combo.SelectedIndex < 0) return;
        var picked = audios[combo.SelectedIndex];
        try
        {
            _library.Core.AudiobookPair(picked.Id, book.Id);
            RefreshBooks();
            ShowToast($"已配上《{picked.Title}》");
        }
        catch (Exception ex)
        {
            ShowToast($"配对失败：{ex.Message}");
        }
    }

    private async Task HandleDeleteBooksAsync(IReadOnlyList<BookSummary> books)
    {
        if (RootGrid.XamlRoot is not { } xr || books.Count == 0) return;

        // 1:1 macOS deletingRecord (BookRecord.swift:318): offer "只删文件，留下记录" when deleting a single
        // digital book that already carries progress, rating, comment, or highlights.
        bool canKeepRecordOnly = books.Count == 1
            && !books[0].Record
            && (books[0].Progress > 0.001f
                || books[0].Status == ReadingStatus.Finished
                || books[0].Rating is > 0
                || !string.IsNullOrWhiteSpace(books[0].Comment)
                || (_markCounts.TryGetValue(books[0].Id, out var mc) && mc > 0));
        bool isSinglePaper = books.Count == 1 && books[0].Record;

        bool anyLinked = books.Any(b => _library.IsLinkedBook(b.Id));
        string title = books.Count == 1
            ? L10n.T($"删除《{books[0].Title}》")
            : L10n.T($"删除这 {books.Count} 本书？");
        string msg = canKeepRecordOnly
            ? L10n.T("留下记录的话，评分、短评、笔记和读到哪都还在「进度」里。")
            : isSinglePaper
                ? L10n.T("评分、短评与阅读记录将一并删除。")
                : L10n.T("删除后可以立即点击撤销恢复。");
        if (anyLinked)
            msg += "\n" + L10n.T("关联的原文件不会被删除，仅从语阅书架移除。");

        var dlg = new ContentDialog
        {
            XamlRoot = xr,
            Title = title,
            Content = msg,
            PrimaryButtonText = (canKeepRecordOnly || isSinglePaper) ? L10n.T("彻底删除（含阅读记录）") : L10n.T("删除"),
            SecondaryButtonText = canKeepRecordOnly ? L10n.T("仅删除文件，保留阅读记录") : null,
            CloseButtonText = L10n.T("取消"),
            DefaultButton = ContentDialogButton.Close,
        };
        ConfigureDialogTheme(dlg);
        var result = await dlg.ShowSafeAsync(_library.Prefs.Tint);
        if (result == ContentDialogResult.Secondary && canKeepRecordOnly)
        {
            var target = books[0];
            App.CurrentApp.CloseBookWindows(target.Id);
            try
            {
                _library.KeepRecordOnly(target.Id);
                _selectedBookIds.Remove(target.Id);
                RefreshBooks();
                ShowToast($"已删除《{target.Title}》", detail: "笔记和进度都留着");
            }
            catch (Exception ex)
            {
                ShowToast($"操作失败：{ex.Message}");
            }
            return;
        }
        if (result != ContentDialogResult.Primary) return;

        var deletedIds = books.Select(b => b.Id).ToList();
        foreach (var id in deletedIds)
        {
            App.CurrentApp.CloseBookWindows(id);
            try { _library.DeleteBook(id); } catch { }
            _selectedBookIds.Remove(id);
        }
        RefreshBooks();
        ShowToast(
            deletedIds.Count == 1 ? $"已删除《{books[0].Title}》" : $"已删除 {deletedIds.Count} 本书",
            canUndo: true,
            isDelete: true,
            undo: () =>
            {
                foreach (var id in deletedIds)
                    try { _library.RestoreBook(id); } catch { }
                RefreshBooks();
            });
    }

    private void RevealInExplorer(BookSummary book)
    {
        string? orig = _library.TrySourceFile(book.Id) ?? _library.TryOriginalFile(book.Id);
        if (!string.IsNullOrEmpty(orig) && File.Exists(orig))
        {
            try { Process.Start("explorer.exe", $"/select,\"{orig}\""); } catch { }
        }
    }

    private async Task ExportAnnotatedEpubAsync(BookSummary book)
    {
        try
        {
            string? path = await NativePickerHelper.PickSaveFileAsync(_ownerWindow, $"{book.Title}（带笔记）", [("EPUB", [".epub"])]);
            if (string.IsNullOrEmpty(path)) return;
            await _library.NoteExports.ExportAnnotatedEpubAsync(book.Id, path);
            ShowToast("导出成功", detail: Path.GetFileName(path));
        }
        catch (Exception ex)
        {
            ShowToast($"导出失败：{ex.Message}");
        }
    }
}
