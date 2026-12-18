using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

public sealed record SleepReturnInfo(uint Section, int Sentence, string When, string Place);

/// <summary>
/// Reader helpers for
/// <c>ReaderFlag.swift</c> (<c>SleepReturnCard</c> <c>回到昨晚</c>), and
/// <c>BookFailure.swift</c> (pre-window book validation &amp; friendly recovery).
/// </summary>
public static class ReaderRecapAndSleepHelper
{
    public static void RememberSleepStop(LibraryService library, string bookId, uint armedSection, int armedSentence)
    {
        library.Prefs.SleepReturnSpots[bookId] =
        [
            armedSection,
            Math.Max(0, armedSentence),
            DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
        ];
        library.SavePrefs();
    }

    public static void ClearSleepReturn(LibraryService library, string bookId)
    {
        if (library.Prefs.SleepReturnSpots.Remove(bookId))
            library.SavePrefs();
    }

    public static SleepReturnInfo? TryGetSleepReturn(LibraryService library, string bookId, BookDetail? detail = null)
    {
        if (!library.Prefs.SleepReturnSpots.TryGetValue(bookId, out var v) || v is null || v.Length < 3)
            return null;

        long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (nowSec - v[2] >= 7 * 86400) return null;

        uint sec = (uint)Math.Max(0, v[0]);
        int sent = (int)Math.Max(0, v[1]);
        var dt = DateTimeOffset.FromUnixTimeSeconds(v[2]).LocalDateTime;

        string when;
        if (dt.Date == DateTime.Today)
            when = "刚才";
        else if (dt.Date == DateTime.Today.AddDays(-1))
            when = dt.Hour >= 18 ? "昨晚" : "昨天";
        else
            when = $"{dt.Month}月{dt.Day}日";

        string rawChap = detail is not null && sec < detail.Sections.Length ? (detail.Sections[sec].Title ?? "") : "";
        string chap = ShortChapterTitle(rawChap);
        string at = $"第 {sent + 1} 句";
        string place = string.IsNullOrWhiteSpace(chap) ? at : $"{chap} {at}";

        return new SleepReturnInfo(sec, sent, when, place);
    }

    private static string ShortChapterTitle(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "";
        string t = raw.Trim();
        var parts = t.Split([' ', '\u3000'], StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length > 1 && parts[0].Length <= 8) return parts[0];
        return t.Length <= 12 ? t : t[..12];
    }

    public static Border BuildSleepReturnCard(SleepReturnInfo info, YYPalette p, YYTintColors tint, Action<bool> onAnswer)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };

        var tb = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 4, 0),
        };
        tb.Inlines.Add(new Run { Text = $"{info.When}定时从 " });
        tb.Inlines.Add(new Run { Text = info.Place, FontWeight = FontWeights.SemiBold });
        tb.Inlines.Add(new Run { Text = " 开始，之后睡着了？" });
        row.Children.Add(tb);

        var goBtn = new Button
        {
            Content = "回到上次位置",
            Height = 25,
            MinHeight = 25,
            Padding = new Thickness(11, 0, 11, 0),
            CornerRadius = new CornerRadius(12.5),
            Background = ThemeHelper.Brush(tint.Black),
            Foreground = ThemeHelper.Brush(tint.OnBlack),
            BorderThickness = new Thickness(0),
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            UseSystemFocusVisuals = false,
        };
        goBtn.Click += (_, _) => onAnswer(true);

        var dismissBtn = new Button
        {
            Content = "忽略",
            Height = 25,
            MinHeight = 25,
            Padding = new Thickness(9, 0, 9, 0),
            CornerRadius = new CornerRadius(12.5),
            Background = ThemeHelper.Brush(p.Inset),
            Foreground = ThemeHelper.Brush(p.T2),
            BorderThickness = new Thickness(0),
            FontSize = 11,
            UseSystemFocusVisuals = false,
        };
        dismissBtn.Click += (_, _) => onAnswer(false);

        row.Children.Add(goBtn);
        row.Children.Add(dismissBtn);

        return new Border
        {
            CornerRadius = new CornerRadius(18),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 5, 6, 5),
            Child = row,
        };
    }

    // ---------- 3. 打开书籍前校验与友好恢复卡片 (BookFailure.swift) ----------

    public static bool TryValidateBookOpen(LibraryService library, string bookId, BookFormat format, out string title, out string detail)
    {
        title = "";
        detail = "";
        try
        {
            if (format == BookFormat.Pdf)
            {
                string? orig = library.TryOriginalFile(bookId);
                if (string.IsNullOrWhiteSpace(orig) || !File.Exists(orig))
                {
                    title = "找不到这本书的文件";
                    detail = "PDF 原文件不在本机书库中（如果是从另一台设备同步过来的进度，请把原文件重新拖入书架或开启「同步书文件」）。";
                    return false;
                }
                return true;
            }

            if (format == BookFormat.Audio)
            {
                var rec = library.Core.AudioRecording(bookId);
                if (rec.Files.Length == 0 || rec.Files.All(f => !File.Exists(f.Path)))
                {
                    title = "找不到有声书的音频文件";
                    detail = "本机还没有这本书的录音音频文件，请重新选择音频文件夹或 .m4b 文件导入。";
                    return false;
                }
                return true;
            }

            var d = library.GetBookDetail(bookId);
            if (d.Sections.Length == 0)
            {
                title = "无法解析本书正文";
                detail = "文件中未解析出可读章节，请尝试重新导入其他版本。";
                return false;
            }
            return true;
        }
        catch (CoreException.NotFound)
        {
            title = "找不到此书文件";
            detail = "原书文件不在本机书库中（若来自多端仅进度同步，请在本机重新导入同名电子书自动合并进度）。";
            return false;
        }
        catch (CoreException.Protected)
        {
            title = "此书受 DRM 版权保护";
            detail = "文件带有 DRM 数字版权保护，暂无法打开。请使用未加密的电子书文件。";
            return false;
        }
        catch (CoreException.Unsupported)
        {
            title = "暂不支持此文件格式";
            detail = "暂不支持该电子书的内部封装格式，建议转换为标准 EPUB 或 PDF 后重新导入。";
            return false;
        }
        catch (CoreException.Empty)
        {
            title = "文件内容为空";
            detail = "这个文件是空的，里面没有内容。";
            return false;
        }
        catch (CoreException.TooLarge)
        {
            title = "文件体积过大";
            detail = "文件体积过大，暂无法导入。";
            return false;
        }
        catch (CoreException.PasswordProtected)
        {
            title = "文件受密码保护";
            detail = "此文件受密码保护，无法打开。";
            return false;
        }
        catch (CoreException.PermissionDenied)
        {
            title = "没有访问权限";
            detail = "没有权限读取该文件，请检查权限后重试。";
            return false;
        }
        catch (CoreException.OutOfSpace)
        {
            title = "磁盘空间不足";
            detail = "磁盘空间不足，请清理空间后重试。";
            return false;
        }
        catch (CoreException.BadBook)
        {
            title = "无法读取此文件";
            detail = "无法读取此书，文件可能已损坏或格式不匹配。";
            return false;
        }
        catch (Exception ex)
        {
            title = "无法打开此书";
            detail = UserErrorFormatter.Format(ex, "无法读取此书，文件可能已损坏或格式不受支持。");
            return false;
        }
    }

    public static async Task ShowBookOpenFailureAsync(
        Window ownerWindow,
        XamlRoot xamlRoot,
        LibraryService library,
        string bookTitle,
        string failTitle,
        string failDetail,
        Func<string, Task>? onReimported = null)
    {
        bool dark = xamlRoot.Content is FrameworkElement fe && ThemeHelper.IsDark(fe.ActualTheme);
        var p = ThemeHelper.Palette(dark);
        ContentDialog? dlgRef = null;
        bool wantReimport = false;

        var foot = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 6, 0, 0) };
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var stayBtn = YYChrome.MakeDialogButton(L10n.T("暂不处理"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, "secondary", height: 36, stretch: true);
        var reimportBtn = YYChrome.MakeDialogButton(L10n.T("重新导入"), () => { wantReimport = true; dlgRef?.Hide(); }, dark, library.Prefs.Tint, "warm", height: 36, stretch: true, opens: true);
        Grid.SetColumn(stayBtn, 0);
        Grid.SetColumn(reimportBtn, 1);
        foot.Children.Add(stayBtn);
        foot.Children.Add(reimportBtn);

        var body = new StackPanel
        {
            Spacing = 10,
            Padding = new Thickness(22, 18, 22, 18),
            Children =
            {
                YYChrome.MakeDialogHeader(failTitle, $"《{bookTitle}》", () => dlgRef?.Hide(), dark, titleSize: 17),
                new TextBlock
                {
                    Text = failDetail,
                    FontSize = 12.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                    LineHeight = 20,
                },
                foot,
            },
        };

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 400, body, tint: library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
        if (!wantReimport) return;

        var allExts = LibraryService.SupportedExtensions
            .Concat(Yuyue.Audiobook.AudiobookImporter.Extensions)
            .Concat([".zip"])
            .ToArray();
        string? pickedPath = await NativePickerHelper.PickSingleFileAsync(ownerWindow, allExts);
        if (string.IsNullOrEmpty(pickedPath)) return;

        try
        {
            var imported = Yuyue.Audiobook.AudiobookImporter.IsAudiobookOrArchivePath(pickedPath)
                ? await Yuyue.Audiobook.AudiobookImporter.ImportFilesAsync(library, [pickedPath])
                : await library.ImportBookWithExtrasAsync(pickedPath);
            library.Analytics.TrackBookImported(imported.Format.ToString(), "file_picker", pickedPath);
            if (onReimported is not null) await onReimported(imported.Id);
        }
        catch (Exception ex)
        {
            await YYChrome.ShowNoticeAsync(xamlRoot, dark, L10n.T("导入失败"), UserErrorFormatter.Format(ex, "导入失败，请确认文件完整后重试"), L10n.T("知道了"), library.Prefs.Tint);
        }
    }

    // ---------- 4. 异地进度冲突卡片 ElsewhereCard (ReaderReturn.swift) ----------

    public static Border BuildElsewhereCard(
        Progress latest,
        double hereFraction,
        string? chapterTitle,
        string? excerpt,
        YYPalette p,
        YYTintColors tint,
        Action onStay,
        Action onJump)
    {
        string devName = string.IsNullOrWhiteSpace(latest.DeviceName) ? "另一台设备" : latest.DeviceName;
        var atDt = DateTimeOffset.FromUnixTimeMilliseconds(latest.At).LocalDateTime;
        var delta = DateTime.Now - atDt;
        string ago = delta.TotalMinutes < 1 ? "刚刚"
            : delta.TotalMinutes < 60 ? $"{(int)delta.TotalMinutes} 分钟前"
            : atDt.Date == DateTime.Today ? $"今天 {atDt:HH:mm}"
            : atDt.Date == DateTime.Today.AddDays(-1) ? $"昨天 {atDt:HH:mm}"
            : $"{atDt.Month}月{atDt.Day}日";

        var root = new StackPanel { Spacing = 8 };
        var head = new Grid();
        var hLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        hLeft.Children.Add(YYIcons.Make("laptop", 12, ThemeHelper.Brush(p.T2)));
        hLeft.Children.Add(new TextBlock
        {
            Text = latest.Fraction >= hereFraction ? $"{devName} 上读到了更后面" : $"{devName} 上改到了更前面",
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        head.Children.Add(hLeft);
        head.Children.Add(new TextBlock
        {
            Text = ago,
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(p.T3),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        });
        root.Children.Add(head);

        if (!string.IsNullOrWhiteSpace(excerpt))
        {
            var exGrid = new Grid { ColumnSpacing = 8 };
            exGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2) });
            exGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            exGrid.Children.Add(new Border { Background = ThemeHelper.Brush(p.Line), CornerRadius = new CornerRadius(1) });
            var exTb = new TextBlock
            {
                Text = excerpt,
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = 12.5,
                LineHeight = 19,
                Foreground = ThemeHelper.Brush(p.T1),
                MaxLines = 2,
                TextTrimming = TextTrimming.CharacterEllipsis,
                TextWrapping = TextWrapping.Wrap,
            };
            Grid.SetColumn(exTb, 1);
            exGrid.Children.Add(exTb);
            root.Children.Add(exGrid);
        }

        root.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

        var foot = new Grid();
        int latestPct = Math.Clamp((int)Math.Round(latest.Fraction * 100), 1, 100);
        int herePct = Math.Clamp((int)Math.Round(hereFraction * 100), 0, 100);
        string meta = $"{(string.IsNullOrWhiteSpace(chapterTitle) ? "" : chapterTitle + " · ")}{latestPct}% · 这台在 {herePct}%";
        foot.Children.Add(new TextBlock
        {
            Text = meta,
            FontSize = 10.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(0, 0, 130, 0),
        });

        var btns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
        var stayBtn = new Button
        {
            Content = "保持当前位置",
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            Foreground = ThemeHelper.Brush(p.T2),
            BorderThickness = new Thickness(0),
            FontSize = 11.5,
            UseSystemFocusVisuals = false,
        };
        stayBtn.Click += (_, _) => onStay();

        var jumpBtn = new Button
        {
            Content = "跳转至最新进度",
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(tint.Black),
            Foreground = ThemeHelper.Brush(tint.OnBlack),
            BorderThickness = new Thickness(0),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            UseSystemFocusVisuals = false,
        };
        jumpBtn.Click += (_, _) => onJump();

        btns.Children.Add(stayBtn);
        btns.Children.Add(jumpBtn);
        foot.Children.Add(btns);
        root.Children.Add(foot);

        return new Border
        {
            Width = 372,
            CornerRadius = new CornerRadius(16),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 14, 16, 12),
            Child = root,
        };
    }

    // ---------- 5. 读完归档卡片 FinishedSheet (1:1 BookRecord.swift:1343-1412) ----------

    public static async Task ShowFinishedSheetAsync(XamlRoot xamlRoot, LibraryService library, BookDetail detail)
    {
        bool dark = xamlRoot.Content is FrameworkElement fe
            ? ThemeHelper.IsDark(fe.ActualTheme)
            : ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        ContentDialog? dlgRef = null;
        bool markFinished = false;

        var book = library.GetBooks().FirstOrDefault(b => b.Id == detail.Summary.Id) ?? detail.Summary;
        byte? pickedRating = book.Rating;

        // Reading stats subtitle: "12 天 · 9 小时 20 分 · 21 条笔记"
        var statParts = new List<string>();
        if (book.StartedAt is long startedMs && startedMs > 0)
        {
            long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            int days = Math.Max(1, (int)((nowMs - startedMs) / 86_400_000L) + 1);
            statParts.Add($"{days} {L10n.T("天")}");
        }
        uint totalMins = book.ReadMinutes + book.ListenMinutes;
        if (totalMins > 0)
        {
            if (totalMins >= 60)
            {
                uint h = totalMins / 60;
                uint m = totalMins % 60;
                statParts.Add(m > 0 ? $"{h} {L10n.T("小时")} {m} {L10n.T("分")}" : $"{h} {L10n.T("小时")}");
            }
            else
            {
                statParts.Add($"{totalMins} {L10n.T("分钟")}");
            }
        }
        try
        {
            int noteCount = library.GetMarks(book.Id).Count;
            if (noteCount > 0)
                statParts.Add($"{noteCount} {L10n.T("条笔记")}");
        }
        catch { }

        var starsPanel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 12,
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 6, 0, 2),
        };
        var starBtns = new List<Button>();

        void RefreshStars()
        {
            for (int i = 0; i < starBtns.Count; i++)
            {
                bool lit = pickedRating is byte r && (i + 1) <= r;
                starBtns[i].Foreground = ThemeHelper.Brush(lit ? Windows.UI.Color.FromArgb(255, 226, 160, 38) : p.T3);
                starBtns[i].Content = lit ? "★" : "☆";
            }
        }

        for (int s = 1; s <= 5; s++)
        {
            byte val = (byte)s;
            var sb = new Button
            {
                FontSize = 28,
                Width = 38,
                Height = 38,
                Padding = new Thickness(0),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
            };
            sb.Click += (_, _) =>
            {
                pickedRating = pickedRating == val ? null : val;
                RefreshStars();
            };
            starBtns.Add(sb);
            starsPanel.Children.Add(sb);
        }
        RefreshStars();

        var commentBox = new TextBox
        {
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            PlaceholderText = L10n.T("写一句短评（选填）"),
            Text = YYChrome.NormalizeNewlines(book.Comment),
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 13.5,
            MinHeight = 76,
            CornerRadius = new CornerRadius(12),
        };

        var foot = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 4, 0, 0) };
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var notYetBtn = YYChrome.MakeDialogButton(L10n.T("暂未读完"), () => dlgRef?.Hide(), dark, library.Prefs.Tint, "secondary", height: 38, stretch: true);
        var confirmBtn = YYChrome.MakeDialogButton(L10n.T("记为读过"), () => { markFinished = true; dlgRef?.Hide(); }, dark, library.Prefs.Tint, "dark", height: 38, stretch: true);
        Grid.SetColumn(notYetBtn, 0);
        Grid.SetColumn(confirmBtn, 1);
        foot.Children.Add(notYetBtn);
        foot.Children.Add(confirmBtn);

        var body = new StackPanel
        {
            Spacing = 12,
            Padding = new Thickness(20),
            Children =
            {
                new TextBlock
                {
                    Text = $"{L10n.T("读完了")}《{book.Title}》",
                    FontSize = 17,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextAlignment = TextAlignment.Center,
                    TextWrapping = TextWrapping.Wrap,
                    HorizontalAlignment = HorizontalAlignment.Center,
                },
            },
        };
        if (statParts.Count > 0)
        {
            body.Children.Add(new TextBlock
            {
                Text = string.Join(" · ", statParts),
                FontSize = 12.5,
                Foreground = ThemeHelper.Brush(p.T2),
                TextAlignment = TextAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, -6, 0, 0),
            });
        }
        body.Children.Add(starsPanel);
        body.Children.Add(commentBox);
        body.Children.Add(foot);

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 420, body, tint: library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);

        if (markFinished)
        {
            try
            {
                library.SetStatus(book.Id, ReadingStatus.Finished);
                if (pickedRating is not null)
                    library.Core.SetRating(book.Id, pickedRating);
                string cmt = YYChrome.GetNormalizedText(commentBox).Trim();
                if (!string.IsNullOrEmpty(cmt))
                    library.Core.SetComment(book.Id, cmt);
                App.CurrentApp.NotifyShelfRefresh();
            }
            catch { }
        }
    }
}
