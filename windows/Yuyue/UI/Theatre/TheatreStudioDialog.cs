using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Speech;
using Yuyue.UI.Reader;
using TimeSpan = System.TimeSpan;

namespace Yuyue.UI.Theatre;

/// <summary>
/// 05 / 05b / 06 Theatre Studio &amp; Progress Split Dialog (<c>732 × 512</c>):
/// Left <c>318 px</c> cover + audition strip + 1 : 1.28 [演员表] &amp; pure-white lifted [开始生成] pills +
/// settings card; Right <c>414 px</c> 5-column Chapter Grid / List picker or Engine picker, switching
/// cleanly in-place to the 06 Progress stage.
/// </summary>
public static class TheatreStudioDialog
{
    private const int ChapterPageSize = 20;

    private static int EstimateMinutes(SectionSummary summary)
    {
        if (summary.Units > 0) return Math.Max(1, (int)Math.Round(summary.Units / 260.0));
        if (summary.Sentences > 0) return Math.Max(1, (int)Math.Round(summary.Sentences / 12.0));
        return 10;
    }

    public static async Task ShowAsync(
        XamlRoot xamlRoot,
        Window ownerWindow,
        LibraryService library,
        BookDetail detail,
        uint currentSection,
        string defaultNarratorId,
        Action onOpenCastPane,
        Action<uint, uint> onOpenTheatreTab)
    {
        bool dark = ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        var green = CastUiHelper.SemanticGreen(dark);
        var uiQueue = ownerWindow.DispatcherQueue;

        string bookId = detail.Summary.Id;
        string bookTitle = detail.Summary.Title;
        string language = string.IsNullOrWhiteSpace(detail.Summary.Language) ? "zh-Hans" : detail.Summary.Language;
        var sections = detail.Sections;
        var tocTitles = new Dictionary<uint, string>();
        foreach (var item in detail.Toc)
        {
            string t = (item.Title ?? "").Trim();
            if (!string.IsNullOrEmpty(t) && !tocTitles.ContainsKey(item.Section))
                tocTitles[item.Section] = t;
        }

        string SectionTitle(uint sec)
        {
            if (sec < sections.Length)
            {
                string? t = sections[sec].Title?.Trim();
                if (!string.IsNullOrEmpty(t)) return t;
            }
            if (tocTitles.TryGetValue(sec, out var tt) && !string.IsNullOrEmpty(tt)) return tt;
            return L10n.Tr($"第 {sec + 1} 章", $"Chapter {sec + 1}");
        }

        // State
        bool isAmbient = !string.Equals(library.Prefs.TheatreSurface, "mist", StringComparison.OrdinalIgnoreCase);
        string stage = "make"; // make | progress
        uint progressSection = currentSection;
        string rightTab = "chapters"; // chapters | engines
        var pickedSections = new SortedSet<uint> { currentSection };
        TheatreEngine selectedEngine = TheatreWorker.RecommendedEngine(library);
        bool bgmOn = true;
        bool auditionOpen = false;
        string? auditionCharId = null;
        int auditionSeq = 0;

        // 05b Chapter picker state
        string chapterQuery = "";
        bool gridView = true;
        string pickMode = "range"; // range | multi
        bool skipDone = true;
        int pageIndex = (int)currentSection / ChapterPageSize;
        uint? rangeAnchor = null;
        uint focusSection = currentSection;

        var episodesBySection = new Dictionary<uint, TheatreEpisode>();
        CastCharacter[] characters = [];
        CastConfig castConfig = new(false, CastMode.Off, "cloud_director", null, null, false);
        Color? coverTintColor = null;

        void ReloadCoreData()
        {
            episodesBySection.Clear();
            try
            {
                foreach (var ep in library.Core.TheatreListEpisodes(bookId))
                    episodesBySection[ep.Section] = ep;
            }
            catch { }
            try { characters = library.Core.CastCharacters(bookId, currentSection); }
            catch { characters = []; }
            try { castConfig = library.Core.CastConfig(bookId); }
            catch { }
        }

        ReloadCoreData();
        if (TheatreWorker.Shared.IsBusy(bookId, currentSection) ||
            TheatreWorker.Shared.GetJobState(bookId, currentSection).Phase == TheatreJobPhase.Failed)
        {
            stage = "progress";
            progressSection = currentSection;
        }
        if (!characters.Any(c => c.LinesHere > 0))
        {
            CastScriptWorker.EnsureAttributed(library, bookId, currentSection, prefetchNext: false, userInitiated: false);
        }

        ContentDialog? dlgRef = null;
        bool dialogOpen = true;
        var rootHost = new Grid
        {
            Width = 732,
            Height = 512,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
        };
        AutomationProperties.SetAutomationId(rootHost, "yy.theatre.studio");

        Brush BuildAmbientBrush()
        {
            if (!isAmbient)
            {
                Color mist = dark ? Color.FromArgb(255, 25, 26, 29) : Color.FromArgb(255, 235, 235, 237);
                return ThemeHelper.Brush(mist);
            }
            Color baseCol = coverTintColor ?? Color.FromArgb(255, 76, 82, 88);
            Color c0 = Color.FromArgb(255, (byte)Math.Clamp((int)(baseCol.R * 0.56 + 22), 38, 118), (byte)Math.Clamp((int)(baseCol.G * 0.56 + 22), 40, 118), (byte)Math.Clamp((int)(baseCol.B * 0.56 + 24), 42, 122));
            Color c1 = Color.FromArgb(255, (byte)Math.Clamp((int)(c0.R * 0.80), 30, 96), (byte)Math.Clamp((int)(c0.G * 0.80), 32, 96), (byte)Math.Clamp((int)(c0.B * 0.80), 34, 100));
            Color c2 = Color.FromArgb(255, (byte)Math.Clamp((int)(c0.R * 0.62), 24, 78), (byte)Math.Clamp((int)(c0.G * 0.62), 26, 78), (byte)Math.Clamp((int)(c0.B * 0.62), 28, 82));
            return new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0),
                EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops =
                {
                    new GradientStop { Color = c0, Offset = 0.0 },
                    new GradientStop { Color = c1, Offset = 0.55 },
                    new GradientStop { Color = c2, Offset = 1.0 },
                },
            };
        }

        (string HeroTitle, string RowValue, string ShortTitle, string CompactMeta, string MetaLine, string PrimaryBtnTitle) ComputeRangeSummary()
        {
            var sorted = pickedSections.ToList();
            int count = sorted.Count;
            var eng = TheatreEngineOption.ForEngine(selectedEngine);
            int mins = 0;
            foreach (uint s in sorted)
                mins += s < sections.Length ? EstimateMinutes(sections[s]) : 10;

            string durStr = count == 0
                ? "—"
                : (mins >= 60
                    ? L10n.Tr($"约 {mins / 60} 小时 {mins % 60} 分", $"~{mins / 60}h {mins % 60}m")
                    : L10n.Tr($"约 {mins} 分钟", $"~{mins} min"));
            string waitStr = count == 0
                ? "—"
                : (count == 1 ? L10n.T("3–5 分钟") : L10n.Tr($"约 {count * 3} 分钟", $"~{count * 3} min"));
            string costStr = count == 0
                ? "—"
                : (eng.PerChapterYuan is double per
                    ? (per == 0 ? L10n.T("不额外计费") : L10n.Tr($"约 ¥{per * count:0.0}", $"~¥{per * count:0.0}"))
                    : L10n.T(eng.Price));
            int regenCount = sorted.Count(s => episodesBySection.TryGetValue(s, out var ep) && ep.Status == TheatreStatus.Ready);
            string regenSuffix = regenCount > 0 ? L10n.Tr($" · 含 {regenCount} 章重做", $" · {regenCount} remake") : "";

            if (count == 0)
            {
                return (
                    L10n.T("请选择章节"),
                    L10n.T("尚未选择"),
                    L10n.T("未选章节"),
                    L10n.T("未选章节"),
                    L10n.T("请先选择要生成的章节"),
                    L10n.T("先选章节"));
            }
            if (count == 1)
            {
                uint only = sorted[0];
                string t = SectionTitle(only);
                return (
                    t,
                    only == currentSection ? L10n.T("仅本章") : t,
                    t,
                    $"{t} · {durStr}",
                    L10n.Tr($"成品{durStr} · 耗时 {waitStr} · {costStr}{regenSuffix}", $"{durStr} · {waitStr} · {costStr}{regenSuffix}"),
                    L10n.T("开始生成"));
            }

            bool contig = true;
            for (int i = 1; i < sorted.Count; i++)
            {
                if (sorted[i] != sorted[i - 1] + 1) { contig = false; break; }
            }
            string span = contig
                ? L10n.Tr($"第 {sorted[0] + 1}–{sorted[^1] + 1} 章", $"Ch. {sorted[0] + 1}–{sorted[^1] + 1}")
                : L10n.Tr($"已选 {count} 章", $"{count} chapters");
            return (
                contig ? L10n.Tr($"{span} · 共 {count} 章", $"{span} · {count} ch.") : span,
                $"{span}（{count} 章）",
                span,
                $"{span} · {durStr}",
                L10n.Tr($"成品{durStr} · 耗时 {waitStr} · {costStr}{regenSuffix}", $"{durStr} · {waitStr} · {costStr}{regenSuffix}"),
                L10n.Tr($"生成 {count} 章", $"Generate {count} ch."));
        }

        List<(string Id, string Name, string Glyph, string Hex)> AuditionCharacters()
        {
            var list = new List<(string, string, string, string)> { ("nar", L10n.T("旁白"), "旁", "#797B82") };
            var ordered = characters.Where(c => c.LinesHere > 0).OrderByDescending(c => c.LinesHere)
                .Concat(characters.Where(c => c.LinesHere == 0).OrderByDescending(c => c.LinesSoFar))
                .Take(7);
            foreach (var c in ordered)
                list.Add((c.Id, c.Name, c.Avatar, c.Color));
            return list;
        }

        void ApplyRange(uint a, uint b)
        {
            uint lo = Math.Min(a, b);
            uint hi = Math.Max(a, b);
            pickedSections.Clear();
            for (uint id = lo; id <= hi; id++)
            {
                if (skipDone && episodesBySection.TryGetValue(id, out var ep) && ep.Status == TheatreStatus.Ready)
                    continue;
                pickedSections.Add(id);
            }
            if (pickedSections.Count == 0) pickedSections.Add(b);
        }

        Action? rebuildRef = null;

        void BeginGeneration()
        {
            if (pickedSections.Count == 0) return;
            var sorted = pickedSections.ToArray();
            var engOpt = TheatreEngineOption.ForEngine(selectedEngine);
            string? note = (engOpt.SupportsBgm && !bgmOn) ? "不要背景配乐，只保留人声与自然环境声。" : null;
            TheatreWorker.Shared.GenerateChapters(
                library,
                bookId,
                sorted,
                language,
                defaultNarratorId,
                selectedEngine,
                note);
            progressSection = sorted[0];
            stage = "progress";
            rebuildRef?.Invoke();
        }

        void Rebuild()
        {
            if (!dialogOpen) return;
            rootHost.Children.Clear();
            if (stage == "progress")
            {
                rootHost.Children.Add(BuildProgressView());
                return;
            }
            rootHost.Children.Add(BuildSplitStudioView());
        }

        Grid BuildSplitStudioView()
        {
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(318) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            bool lightText = isAmbient || dark;
            Color fg1 = lightText ? Color.FromArgb(255, 247, 247, 245) : Color.FromArgb(255, 30, 32, 36);
            Color fg2 = lightText ? Color.FromArgb(196, 255, 255, 255) : Color.FromArgb(255, 92, 95, 102);
            Color fg3 = lightText ? Color.FromArgb(136, 255, 255, 255) : Color.FromArgb(255, 133, 136, 144);
            Color cardFill = isAmbient
                ? Color.FromArgb(30, 255, 255, 255)
                : (dark ? Color.FromArgb(20, 255, 255, 255) : Color.FromArgb(166, 255, 255, 255));
            Color cardStroke = isAmbient
                ? Color.FromArgb(36, 255, 255, 255)
                : (dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(16, 0, 0, 0));
            Color secFill = isAmbient
                ? Color.FromArgb(36, 255, 255, 255)
                : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 24, 26, 32));
            Color rowDiv = lightText ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 0, 0, 0);

            // ── Left 318px Summary Column ──
            var leftGrid = new Grid { Background = BuildAmbientBrush() };
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var topBar = new Grid { Padding = new Thickness(12, 10, 12, 2) };
            topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            Button MakeRoundTopBtn(string iconName, string tip, string autoId, Action onClick)
            {
                var b = new Button
                {
                    Width = 26,
                    Height = 26,
                    MinWidth = 26,
                    MinHeight = 26,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(13),
                    Background = ThemeHelper.Brush(secFill),
                    BorderBrush = ThemeHelper.Brush(cardStroke),
                    BorderThickness = new Thickness(1),
                    UseSystemFocusVisuals = false,
                    Content = YYIcons.Make(iconName, 10.5, ThemeHelper.Brush(fg1)),
                };
                AutomationProperties.SetAutomationId(b, autoId);
                ToolTipService.SetToolTip(b, L10n.T(tip));
                b.Click += (_, _) => onClick();
                return b;
            }

            topBar.Children.Add(MakeRoundTopBtn("xmark", "关闭", "yy.theatre.studio.close", () =>
            {
                dialogOpen = false;
                AudioPlayer.StopActivePreview();
                dlgRef?.Hide();
            }));
            var surfaceBtn = MakeRoundTopBtn("sparkles", "切换封面氛围与素白浅雾背景", "yy.theatre.studio.surface", () =>
            {
                isAmbient = !isAmbient;
                library.Prefs.TheatreSurface = isAmbient ? "ambient" : "mist";
                library.SavePrefsDebounced();
                Rebuild();
            });
            Grid.SetColumn(surfaceBtn, 2);
            topBar.Children.Add(surfaceBtn);
            leftGrid.Children.Add(topBar);

            var stats = ComputeRangeSummary();
            var engOpt = TheatreEngineOption.ForEngine(selectedEngine);
            var castList = AuditionCharacters();
            bool castBusy = CastScriptWorker.IsRunning(bookId);

            var leftStack = new StackPanel { Spacing = 10, Padding = new Thickness(16, 4, 16, 16) };

            // Centered Cover + Title + Meta + Audition Pill
            var heroStack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Spacing = 4 };
            var coverView = BookVisuals.CreateCoverView(detail.Summary, 64, 86, dark);
            coverView.HorizontalAlignment = HorizontalAlignment.Center;
            heroStack.Children.Add(coverView);

            heroStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = pickedSections.Count == 0
                    ? L10n.T("同步声剧 · 待选章节")
                    : L10n.Tr($"同步声剧 · {pickedSections.Count} 章", $"Audio Drama · {pickedSections.Count} ch."),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(fg3),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 6, 0, 0),
            }));
            heroStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = stats.HeroTitle,
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = 16,
                FontWeight = FontWeights.Bold,
                Foreground = ThemeHelper.Brush(fg1),
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
                MaxLines = 2,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            heroStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = stats.MetaLine,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(fg2),
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            }));

            // Character Audition Pill
            var audInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            if (castBusy && castList.Count <= 1)
            {
                audInner.Children.Add(new ProgressRing { IsActive = true, Width = 14, Height = 14, Foreground = ThemeHelper.Brush(fg2) });
            }
            else
            {
                var avStrip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = -4 };
                foreach (var item in castList.Take(5))
                    avStrip.Children.Add(CastUiHelper.CreateAvatarCircle(item.Glyph, item.Hex, 19, false, isAmbient || dark));
                audInner.Children.Add(avStrip);
            }
            string audLabel = castBusy
                ? L10n.Tr($"正在识别角色（已发现 {castList.Count} 位）…", $"Identifying roles ({castList.Count})…")
                : L10n.Tr(
                    $"共 {castList.Count} 位角色 · {(auditionOpen ? "收起试听" : "试听台词")}",
                    $"{castList.Count} roles · {(auditionOpen ? "Hide audition" : "Audition lines")}");
            audInner.Children.Add(L10n.Skip(new TextBlock { Text = audLabel, FontSize = 11, Foreground = ThemeHelper.Brush(fg2), VerticalAlignment = VerticalAlignment.Center }));
            audInner.Children.Add(YYIcons.Make(auditionOpen ? "chevron-up" : "chevron-down", 9.5, ThemeHelper.Brush(fg3)));

            var audBtn = CastUiHelper.CreateFrostedSecondaryPillButton(audInner, 28, isAmbient, dark, stretch: false);
            audBtn.HorizontalAlignment = HorizontalAlignment.Center;
            audBtn.Margin = new Thickness(0, 4, 0, 0);
            audBtn.Click += (_, _) =>
            {
                auditionOpen = !auditionOpen;
                if (!auditionOpen)
                {
                    AudioPlayer.StopActivePreview();
                    auditionCharId = null;
                }
                Rebuild();
            };
            heroStack.Children.Add(audBtn);
            leftStack.Children.Add(heroStack);

            // Expandable inline audition drawer
            if (auditionOpen)
            {
                var allVoices = AudioPlayer.GetAllVoiceOptions(library, bookId);
                var drawStack = new StackPanel { Spacing = 8 };
                if (auditionCharId is not null && castList.FirstOrDefault(x => x.Id == auditionCharId) is var activeItem && !string.IsNullOrEmpty(activeItem.Id))
                {
                    string quote = CastUiHelper.SampleQuotes(library.Core, bookId, currentSection, auditionCharId).FirstOrDefault().Text ?? "";
                    var playRow = new Grid { ColumnSpacing = 6 };
                    playRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    playRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    playRow.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = $"{activeItem.Name}：{quote}",
                        FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(fg1),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    }));
                    var stopAudBtn = CastUiHelper.CreateLiftedWhitePillButton(
                        new TextBlock { Text = L10n.T("停止"), FontSize = 11, FontWeight = FontWeights.SemiBold },
                        22, isAmbient, dark, stretch: false);
                    stopAudBtn.Padding = new Thickness(9, 0, 9, 0);
                    stopAudBtn.Click += (_, _) =>
                    {
                        auditionSeq++;
                        AudioPlayer.StopActivePreview();
                        auditionCharId = null;
                        Rebuild();
                    };
                    Grid.SetColumn(stopAudBtn, 1);
                    playRow.Children.Add(stopAudBtn);
                    drawStack.Children.Add(playRow);
                }
                else
                {
                    drawStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T("点击任意角色试听一句真台词"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(fg2),
                    });
                }

                var chipGrid = new Grid { ColumnSpacing = 6, RowSpacing = 6 };
                chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                chipGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                for (int idx = 0; idx < castList.Count; idx++)
                {
                    if (idx % 2 == 0) chipGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    var item = castList[idx];
                    bool playing = auditionCharId == item.Id;
                    var chipInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                    chipInner.Children.Add(CastUiHelper.CreateAvatarCircle(item.Glyph, item.Hex, 19, playing, !playing && (isAmbient || dark)));
                    chipInner.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = item.Name,
                        FontSize = 11.5,
                        FontWeight = playing ? FontWeights.SemiBold : FontWeights.Normal,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));

                    Button chipBtn = playing
                        ? CastUiHelper.CreateLiftedWhitePillButton(chipInner, 28, isAmbient, dark, stretch: true)
                        : CastUiHelper.CreateFrostedSecondaryPillButton(chipInner, 28, isAmbient, dark, stretch: true);
                    chipBtn.HorizontalContentAlignment = HorizontalAlignment.Left;
                    chipBtn.Padding = new Thickness(5, 0, 8, 0);
                    string capId = item.Id;
                    chipBtn.Click += async (_, _) =>
                    {
                        if (auditionCharId == capId)
                        {
                            auditionSeq++;
                            AudioPlayer.StopActivePreview();
                            auditionCharId = null;
                            Rebuild();
                            return;
                        }
                        var v = CastUiHelper.ResolveVoice(library, allVoices, capId, language, castConfig, characters);
                        if (v is null) return;
                        var sample = CastUiHelper.SampleQuotes(library.Core, bookId, currentSection, capId).FirstOrDefault();
                        int mySeq = ++auditionSeq;
                        auditionCharId = capId;
                        Rebuild();
                        try
                        {
                            var acting = CloudVoiceActing.FromParts(sample.Direction, sample.Mood, UtteranceKind.Dialogue);
                            await AudioPlayer.PreviewVoiceWithActingAsync(library, v.Id, language, library.Prefs.SpeechRate, sample.Text ?? "你好，这一段由我来读。", acting);
                        }
                        catch { }
                        finally
                        {
                            if (dialogOpen && auditionSeq == mySeq && auditionCharId == capId)
                            {
                                auditionCharId = null;
                                uiQueue?.TryEnqueue(Rebuild);
                            }
                        }
                    };
                    Grid.SetRow(chipBtn, idx / 2);
                    Grid.SetColumn(chipBtn, idx % 2);
                    chipGrid.Children.Add(chipBtn);
                }
                drawStack.Children.Add(chipGrid);

                leftStack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Background = ThemeHelper.Brush(cardFill),
                    BorderBrush = ThemeHelper.Brush(cardStroke),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(10),
                    Child = drawStack,
                });
            }

            // Core Production Card: [ 演员表 ] + [ 🎧 开始生成 ] in exact 1 : 1.28 ratio
            var prodStack = new StackPanel { Spacing = 10 };
            var prodTxt = new StackPanel { Spacing = 2 };
            prodTxt.Children.Add(new TextBlock { Text = L10n.T("声剧制作"), FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(fg1) });
            prodTxt.Children.Add(L10n.Skip(new TextBlock
            {
                Text = pickedSections.Count == 0
                    ? L10n.T("选择章节后即可开始后台生成")
                    : L10n.Tr($"{stats.ShortTitle} · 后台生成期间可照常阅读", $"{stats.ShortTitle} · keep reading while generating"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(fg2),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            prodStack.Children.Add(prodTxt);

            var twinGrid = new Grid { ColumnSpacing = 8 };
            twinGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            twinGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.28, GridUnitType.Star) });

            var castBtnInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            castBtnInner.Children.Add(YYIcons.Make("people", 12.5, ThemeHelper.Brush(fg1)));
            castBtnInner.Children.Add(new TextBlock { Text = L10n.T("演员表"), FontSize = 12, FontWeight = FontWeights.Medium, VerticalAlignment = VerticalAlignment.Center });
            var castBtn = CastUiHelper.CreateFrostedSecondaryPillButton(castBtnInner, 34, isAmbient, dark, stretch: true);
            AutomationProperties.SetAutomationId(castBtn, "yy.theatre.studio.cast");
            castBtn.Click += (_, _) =>
            {
                dialogOpen = false;
                AudioPlayer.StopActivePreview();
                dlgRef?.Hide();
                onOpenCastPane();
            };
            Grid.SetColumn(castBtn, 0);
            twinGrid.Children.Add(castBtn);

            var startBtnInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            startBtnInner.Children.Add(YYIcons.Make("headphones", 12.5, ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22))));
            startBtnInner.Children.Add(L10n.Skip(new TextBlock { Text = stats.PrimaryBtnTitle, FontSize = 12.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center }));
            var startBtn = CastUiHelper.CreateLiftedWhitePillButton(startBtnInner, 34, isAmbient, dark, stretch: true);
            AutomationProperties.SetAutomationId(startBtn, "yy.theatre.studio.start");
            startBtn.IsEnabled = pickedSections.Count > 0;
            startBtn.Opacity = pickedSections.Count > 0 ? 1.0 : 0.42;
            startBtn.Click += (_, _) => BeginGeneration();
            Grid.SetColumn(startBtn, 1);
            twinGrid.Children.Add(startBtn);

            prodStack.Children.Add(twinGrid);
            leftStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(14),
                Background = ThemeHelper.Brush(cardFill),
                BorderBrush = ThemeHelper.Brush(cardStroke),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12),
                Child = prodStack,
            });

            // Settings Card: 章节范围 / 语音服务 / 背景配乐
            var settingsStack = new StackPanel { Spacing = 2 };

            Button MakeSettingsRow(string title, string value, bool highlighted, Action onClick)
            {
                var rg = new Grid { ColumnSpacing = 8 };
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rg.Children.Add(new TextBlock
                {
                    Text = L10n.T(title),
                    FontSize = 12.5,
                    FontWeight = highlighted ? FontWeights.SemiBold : FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(fg1),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var vTb = L10n.Skip(new TextBlock
                {
                    Text = value,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(fg2),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(vTb, 1);
                rg.Children.Add(vTb);
                var chev = YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(fg3));
                Grid.SetColumn(chev, 2);
                rg.Children.Add(chev);

                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    MinHeight = 36,
                    Padding = new Thickness(10, 6, 10, 6),
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(highlighted ? secFill : Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = rg,
                };
                btn.Click += (_, _) => onClick();
                return btn;
            }

            settingsStack.Children.Add(MakeSettingsRow("章节范围", stats.RowValue, rightTab == "chapters", () =>
            {
                rightTab = "chapters";
                Rebuild();
            }));
            settingsStack.Children.Add(MakeSettingsRow("语音服务", L10n.T(engOpt.Name), rightTab == "engines", () =>
            {
                rightTab = "engines";
                Rebuild();
            }));

            if (engOpt.SupportsBgm)
            {
                settingsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(rowDiv), Margin = new Thickness(10, 2, 10, 2) });
                var bgmGrid = new Grid { ColumnSpacing = 8, Padding = new Thickness(10, 6, 8, 6) };
                bgmGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                bgmGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var bgmTxt = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                bgmTxt.Children.Add(new TextBlock { Text = L10n.T("背景配乐"), FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(fg1) });
                bgmTxt.Children.Add(new TextBlock { Text = L10n.T("仅在情绪转折处克制加入"), FontSize = 10.5, Foreground = ThemeHelper.Brush(fg3) });
                bgmGrid.Children.Add(bgmTxt);

                var bgmSw = new ToggleSwitch { IsOn = bgmOn, MinWidth = 0, OnContent = "", OffContent = "", VerticalAlignment = VerticalAlignment.Center };
                bgmSw.Toggled += (_, _) => bgmOn = bgmSw.IsOn;
                Grid.SetColumn(bgmSw, 1);
                bgmGrid.Children.Add(bgmSw);
                settingsStack.Children.Add(bgmGrid);
            }

            leftStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(14),
                Background = ThemeHelper.Brush(cardFill),
                BorderBrush = ThemeHelper.Brush(cardStroke),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(4),
                Child = settingsStack,
            });

            var leftScroller = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = leftStack,
            };
            Grid.SetRow(leftScroller, 1);
            leftGrid.Children.Add(leftScroller);
            Grid.SetColumn(leftGrid, 0);
            split.Children.Add(leftGrid);

            var divider = new Border { Width = 1, Background = ThemeHelper.Brush(p.Line) };
            Grid.SetColumn(divider, 1);
            split.Children.Add(divider);

            // ── Right 414px Chapters / Engines Column ──
            var rightGrid = new Grid { Background = ThemeHelper.Brush(p.Card) };
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var rHead = new Grid { Padding = new Thickness(16, 12, 16, 6), ColumnSpacing = 8 };
            rHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rHead.Children.Add(L10n.Skip(new TextBlock
            {
                Text = rightTab == "engines"
                    ? L10n.T("选择语音服务")
                    : L10n.Tr($"选择章节（全书 {sections.Length} 章）", $"Select Chapters ({sections.Length} total)"),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            var rMeta = L10n.Skip(new TextBlock
            {
                Text = rightTab == "engines" ? L10n.T(engOpt.Price) : stats.CompactMeta,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(rMeta, 1);
            rHead.Children.Add(rMeta);
            rightGrid.Children.Add(rHead);

            var rBody = new StackPanel { Spacing = 8, Padding = new Thickness(16, 2, 16, 16) };
            if (rightTab == "engines")
                BuildEnginePickerInto(rBody);
            else
                BuildChapterPickerInto(rBody);

            var rScroller = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = rBody,
            };
            Grid.SetRow(rScroller, 1);
            rightGrid.Children.Add(rScroller);
            Grid.SetColumn(rightGrid, 2);
            split.Children.Add(rightGrid);

            return split;
        }

        void BuildChapterPickerInto(StackPanel host)
        {
            // Search + Grid/List Toggle
            var searchRow = new Grid { ColumnSpacing = 6 };
            searchRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            searchRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var searchBox = YYChrome.MakeSearchBox("搜章节名或数字", chapterQuery, height: 30, fontSize: 12);
            searchBox.TextChanged += (_, _) =>
            {
                chapterQuery = searchBox.Text ?? "";
                Rebuild();
            };
            searchRow.Children.Add(searchBox);

            bool effectiveGrid = gridView && string.IsNullOrWhiteSpace(chapterQuery);
            var viewTrack = new Border
            {
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(2),
                Child = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 2,
                    Children =
                    {
                        MakeViewToggle("grid-all", effectiveGrid, () => { chapterQuery = ""; gridView = true; Rebuild(); }),
                        MakeViewToggle("list", !effectiveGrid, () => { gridView = false; Rebuild(); }),
                    },
                },
            };
            Grid.SetColumn(viewTrack, 1);
            searchRow.Children.Add(viewTrack);
            host.Children.Add(searchRow);

            Button MakeViewToggle(string iconName, bool active, Action onClick)
            {
                var btn = new Button
                {
                    Width = 27,
                    Height = 26,
                    MinWidth = 27,
                    MinHeight = 26,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(5),
                    Background = ThemeHelper.Brush(active ? p.Card : Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = YYIcons.Make(iconName, 12, ThemeHelper.Brush(active ? p.T1 : p.T3)),
                };
                btn.Click += (_, _) => onClick();
                return btn;
            }

            // Pick Mode + Skip Done
            var modeRow = new Grid { ColumnSpacing = 8 };
            modeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            modeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            modeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var modeSeg = YYChrome.MakeSegmentedBar(
                [("range", "连选区间"), ("multi", "逐章多选")],
                pickMode,
                m =>
                {
                    pickMode = m;
                    rangeAnchor = null;
                    Rebuild();
                },
                dark,
                fontSize: 11.5,
                height: 30,
                stretch: false);
            modeRow.Children.Add(modeSeg);

            var skipCb = new CheckBox
            {
                IsChecked = skipDone,
                MinWidth = 0,
                Padding = new Thickness(6, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Content = new TextBlock { Text = L10n.T("跳过已生成"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) },
            };
            skipCb.Click += (_, _) => { skipDone = skipCb.IsChecked == true; Rebuild(); };
            Grid.SetColumn(skipCb, 2);
            modeRow.Children.Add(skipCb);
            host.Children.Add(modeRow);

            // Focused chapter hint + 仅本章 / 清空
            string hintText;
            if (pickMode == "range" && rangeAnchor is uint anc)
                hintText = L10n.Tr($"已定起点第 {anc + 1} 章，再点终点即可连选", $"Start set at Ch. {anc + 1}; click end chapter");
            else if (focusSection < sections.Length)
                hintText = $"{SectionTitle(focusSection)}（{EstimateMinutes(sections[focusSection])} {L10n.T("分")}）";
            else
                hintText = L10n.T("点起止连选或逐章勾选");

            var hintGrid = new Grid { ColumnSpacing = 8 };
            hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hintGrid.Children.Add(L10n.Skip(new TextBlock
            {
                Text = hintText,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center,
            }));

            var onlyBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("仅本章"),
                FontSize = 11,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T1),
                MinHeight = 22,
                Padding = new Thickness(4, 0, 4, 0),
            };
            onlyBtn.Click += (_, _) =>
            {
                pickedSections.Clear();
                pickedSections.Add(currentSection);
                rangeAnchor = null;
                focusSection = currentSection;
                pageIndex = (int)currentSection / ChapterPageSize;
                Rebuild();
            };
            Grid.SetColumn(onlyBtn, 1);
            hintGrid.Children.Add(onlyBtn);

            if (pickedSections.Count > 0)
            {
                var clearBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("清空"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    MinHeight = 22,
                    Padding = new Thickness(4, 0, 4, 0),
                };
                clearBtn.Click += (_, _) =>
                {
                    pickedSections.Clear();
                    rangeAnchor = null;
                    Rebuild();
                };
                Grid.SetColumn(clearBtn, 2);
                hintGrid.Children.Add(clearBtn);
            }

            host.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(10, 5, 8, 5),
                Child = hintGrid,
            });

            // 20-chapter pagination tabs
            int totalPages = Math.Max(1, (sections.Length + ChapterPageSize - 1) / ChapterPageSize);
            if (string.IsNullOrWhiteSpace(chapterQuery) && totalPages > 1)
            {
                var pageRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                for (int pg = 0; pg < totalPages; pg++)
                {
                    int pgCap = pg;
                    uint lo = (uint)(pg * ChapterPageSize);
                    uint hi = (uint)Math.Min(sections.Length, (pg + 1) * ChapterPageSize);
                    bool hasSel = pickedSections.Any(s => s >= lo && s < hi);
                    bool active = pg == pageIndex;
                    var pInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                    pInner.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = $"{lo + 1}–{hi}",
                        FontSize = 11,
                        FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                    }));
                    if (hasSel)
                    {
                        pInner.Children.Add(new Border
                        {
                            Width = 4.5,
                            Height = 4.5,
                            CornerRadius = new CornerRadius(2.25),
                            Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(p.T1, 170)),
                            VerticalAlignment = VerticalAlignment.Center,
                        });
                    }
                    var pgBtn = new Button
                    {
                        Height = 24,
                        MinHeight = 24,
                        Padding = new Thickness(8, 0, 8, 0),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(active ? p.Card : p.Inset),
                        BorderBrush = ThemeHelper.Brush(active ? p.Line : Colors.Transparent),
                        BorderThickness = new Thickness(active ? 1 : 0),
                        UseSystemFocusVisuals = false,
                        Content = pInner,
                    };
                    pgBtn.Click += (_, _) => { pageIndex = pgCap; Rebuild(); };
                    pageRow.Children.Add(pgBtn);
                }
                host.Children.Add(new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    Content = pageRow,
                });
            }

            // Visible chapter slice
            var visible = new List<uint>();
            string q = chapterQuery.Trim();
            if (!string.IsNullOrEmpty(q))
            {
                for (uint i = 0; i < sections.Length; i++)
                {
                    if ((i + 1).ToString() == q || SectionTitle(i).Contains(q, StringComparison.OrdinalIgnoreCase))
                        visible.Add(i);
                }
            }
            else
            {
                int start = Math.Min(pageIndex * ChapterPageSize, sections.Length);
                int end = Math.Min(start + ChapterPageSize, sections.Length);
                for (int i = start; i < end; i++) visible.Add((uint)i);
            }

            void HandleTap(uint id)
            {
                focusSection = id;
                if (pickMode == "range")
                {
                    if (rangeAnchor is uint anc)
                    {
                        if (anc == id) rangeAnchor = null;
                        else { ApplyRange(anc, id); rangeAnchor = null; }
                    }
                    else
                    {
                        rangeAnchor = id;
                        pickedSections.Clear();
                        pickedSections.Add(id);
                    }
                }
                else
                {
                    if (!pickedSections.Remove(id)) pickedSections.Add(id);
                }
                Rebuild();
            }

            if (effectiveGrid)
            {
                // 5-column neutral charcoal Chapter Grid
                const int cols = 5;
                var grid = new Grid { ColumnSpacing = 6, RowSpacing = 6 };
                for (int c = 0; c < cols; c++)
                    grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                uint? selLo = pickedSections.Count > 0 ? pickedSections.Min : null;
                uint? selHi = pickedSections.Count > 0 ? pickedSections.Max : null;

                for (int i = 0; i < visible.Count; i++)
                {
                    if (i % cols == 0) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    uint secId = visible[i];
                    bool on = pickedSections.Contains(secId);
                    bool done = episodesBySection.TryGetValue(secId, out var ep) && ep.Status == TheatreStatus.Ready;
                    bool isCur = secId == currentSection;
                    bool isEdge = pickMode == "range" && on && (secId == selLo || secId == selHi);

                    Color cellBg = isEdge
                        ? CastUiHelper.WithAlpha(p.T1, dark ? (byte)42 : (byte)30)
                        : on
                            ? CastUiHelper.WithAlpha(p.T1, dark ? (byte)24 : (byte)18)
                            : done
                                ? CastUiHelper.WithAlpha(green, dark ? (byte)32 : (byte)22)
                                : p.Inset;
                    Color cellBorder = isEdge
                        ? CastUiHelper.WithAlpha(p.T1, 175)
                        : on
                            ? CastUiHelper.WithAlpha(p.T1, 86)
                            : isCur
                                ? CastUiHelper.WithAlpha(p.T1, 64)
                                : Colors.Transparent;

                    var cellInner = new Grid { Height = 42 };
                    var txtStack = new StackPanel
                    {
                        VerticalAlignment = VerticalAlignment.Center,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Spacing = 1,
                    };
                    txtStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = (secId + 1).ToString(),
                        FontSize = 13,
                        FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(p.T1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                    }));
                    txtStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = done
                            ? L10n.T("已生成")
                            : (isCur ? L10n.T("当前") : $"{EstimateMinutes(sections[secId])}{L10n.T("分")}"),
                        FontSize = 9.5,
                        Foreground = ThemeHelper.Brush(done ? green : (on ? p.T2 : p.T3)),
                        HorizontalAlignment = HorizontalAlignment.Center,
                    }));
                    cellInner.Children.Add(txtStack);

                    // Accent ONLY on current reading dot
                    if (isCur)
                    {
                        cellInner.Children.Add(new Border
                        {
                            Width = 4.5,
                            Height = 4.5,
                            CornerRadius = new CornerRadius(2.25),
                            Background = ThemeHelper.Brush(tc.Accent),
                            HorizontalAlignment = HorizontalAlignment.Right,
                            VerticalAlignment = VerticalAlignment.Top,
                            Margin = new Thickness(0, 4, 4, 0),
                        });
                    }

                    var cellBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(0),
                        CornerRadius = new CornerRadius(8),
                        Background = ThemeHelper.Brush(cellBg),
                        BorderBrush = ThemeHelper.Brush(cellBorder),
                        BorderThickness = new Thickness(isEdge ? 1.3 : (on || isCur ? 1.0 : 0.0)),
                        UseSystemFocusVisuals = false,
                        Content = cellInner,
                    };
                    uint capId = secId;
                    cellBtn.Click += (_, _) => HandleTap(capId);
                    cellBtn.PointerEntered += (_, _) => focusSection = capId;
                    Grid.SetRow(cellBtn, i / cols);
                    Grid.SetColumn(cellBtn, i % cols);
                    grid.Children.Add(cellBtn);
                }
                host.Children.Add(grid);

                // Legend Row
                var legGrid = new Grid { Margin = new Thickness(0, 2, 0, 0) };
                legGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                legGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var legLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center };
                void AddLegend(Color col, string lbl, bool circle)
                {
                    var item = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                    item.Children.Add(new Border
                    {
                        Width = circle ? 7 : 8,
                        Height = circle ? 7 : 8,
                        CornerRadius = new CornerRadius(circle ? 3.5 : 2),
                        Background = ThemeHelper.Brush(circle ? col : CastUiHelper.WithAlpha(col, 48)),
                        BorderBrush = circle ? null : ThemeHelper.Brush(col),
                        BorderThickness = new Thickness(circle ? 0 : 1),
                    });
                    item.Children.Add(new TextBlock { Text = L10n.T(lbl), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
                    legLeft.Children.Add(item);
                }
                AddLegend(tc.Accent, "当前阅读", true);
                AddLegend(green, "已生成", false);
                AddLegend(CastUiHelper.WithAlpha(p.T1, 150), "已选", false);
                legGrid.Children.Add(legLeft);
                var tipTb = new TextBlock
                {
                    Text = L10n.T(pickMode == "range" ? "点起止连选" : "逐章点选"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(tipTb, 1);
                legGrid.Children.Add(tipTb);
                host.Children.Add(legGrid);
            }
            else
            {
                // List view
                var listStack = new StackPanel { Spacing = 0 };
                if (visible.Count == 0)
                {
                    listStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = L10n.Tr($"未找到包含「{chapterQuery}」的章节", $"No chapters matching \"{chapterQuery}\""),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(0, 24, 0, 24),
                    }));
                }
                else
                {
                    for (int i = 0; i < visible.Count; i++)
                    {
                        if (i > 0) listStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                        uint secId = visible[i];
                        bool on = pickedSections.Contains(secId);
                        bool done = episodesBySection.TryGetValue(secId, out var ep) && ep.Status == TheatreStatus.Ready;
                        bool isCur = secId == currentSection;

                        var rowG = new Grid { ColumnSpacing = 8 };
                        rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                        var meta = new StackPanel { Spacing = 2 };
                        var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                        titleRow.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = SectionTitle(secId),
                            FontSize = 12.5,
                            FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium,
                            Foreground = ThemeHelper.Brush(p.T1),
                            MaxLines = 1,
                            TextTrimming = TextTrimming.CharacterEllipsis,
                        }));
                        if (isCur)
                        {
                            var curBadge = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                            curBadge.Children.Add(new Border { Width = 4.5, Height = 4.5, CornerRadius = new CornerRadius(2.25), Background = ThemeHelper.Brush(tc.Accent) });
                            curBadge.Children.Add(new TextBlock { Text = L10n.T("当前阅读"), FontSize = 10, Foreground = ThemeHelper.Brush(p.T2) });
                            titleRow.Children.Add(new Border
                            {
                                CornerRadius = new CornerRadius(4),
                                Background = ThemeHelper.Brush(p.Card),
                                BorderBrush = ThemeHelper.Brush(p.Line),
                                BorderThickness = new Thickness(1),
                                Padding = new Thickness(5, 1, 5, 1),
                                Child = curBadge,
                            });
                        }
                        if (done)
                        {
                            titleRow.Children.Add(new Border
                            {
                                CornerRadius = new CornerRadius(4),
                                Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, dark ? (byte)36 : (byte)24)),
                                Padding = new Thickness(5, 1, 5, 1),
                                Child = new TextBlock { Text = L10n.T("已生成"), FontSize = 10, Foreground = ThemeHelper.Brush(green) },
                            });
                        }
                        meta.Children.Add(titleRow);
                        meta.Children.Add(L10n.Skip(new TextBlock
                        {
                            Text = L10n.Tr($"第 {secId + 1} 章 · 约 {EstimateMinutes(sections[secId])} 分钟", $"Ch. {secId + 1} · ~{EstimateMinutes(sections[secId])} min"),
                            FontSize = 11,
                            Foreground = ThemeHelper.Brush(p.T3),
                        }));
                        rowG.Children.Add(meta);

                        FrameworkElement mark = on
                            ? YYIcons.Make("check-circle", 15, ThemeHelper.Brush(p.T1))
                            : new Border
                            {
                                Width = 14,
                                Height = 14,
                                CornerRadius = new CornerRadius(7),
                                BorderBrush = ThemeHelper.Brush(CastUiHelper.WithAlpha(p.T3, 120)),
                                BorderThickness = new Thickness(1.4),
                            };
                        mark.VerticalAlignment = VerticalAlignment.Center;
                        Grid.SetColumn(mark, 1);
                        rowG.Children.Add(mark);

                        var rBtn = new Button
                        {
                            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                            Height = double.NaN,
                            MinHeight = 0,
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Stretch,
                            VerticalContentAlignment = VerticalAlignment.Stretch,
                            Padding = new Thickness(12, 8, 12, 8),
                            Background = ThemeHelper.Brush(on ? CastUiHelper.WithAlpha(p.T1, 14) : Colors.Transparent),
                            Content = rowG,
                        };
                        uint capId = secId;
                        rBtn.Click += (_, _) => HandleTap(capId);
                        listStack.Children.Add(rBtn);
                    }
                }
                host.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = listStack,
                });
            }

            int regenCnt = pickedSections.Count(s => episodesBySection.TryGetValue(s, out var ep) && ep.Status == TheatreStatus.Ready);
            if (regenCnt > 0)
            {
                host.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = L10n.Tr($"已选含 {regenCnt} 章已生成，确认后将重新制作。", $"{regenCnt} selected chapters already exist and will be remade."),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.Warn),
                    Margin = new Thickness(0, 2, 0, 0),
                }));
            }
        }

        void BuildEnginePickerInto(StackPanel host)
        {
            var avail = TheatreEngineOption.All.Where(o => TheatreWorker.IsEngineConfigured(library, o.Engine)).ToArray();
            var unavail = TheatreEngineOption.All.Where(o => !TheatreWorker.IsEngineConfigured(library, o.Engine)).ToArray();

            void AddGroup(string heading, string? hint, TheatreEngineOption[] opts, bool enabled)
            {
                if (opts.Length == 0) return;
                var hGrid = new Grid();
                hGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                hGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                hGrid.Children.Add(new TextBlock { Text = L10n.T(heading), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T2) });
                if (!string.IsNullOrEmpty(hint))
                {
                    var hTb = new TextBlock { Text = L10n.T(hint), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) };
                    Grid.SetColumn(hTb, 1);
                    hGrid.Children.Add(hTb);
                }
                host.Children.Add(hGrid);

                var cardStack = new StackPanel { Spacing = 0 };
                for (int i = 0; i < opts.Length; i++)
                {
                    if (i > 0) cardStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(54, 0, 12, 0) });
                    var opt = opts[i];
                    bool sel = opt.Engine == selectedEngine;

                    var rg = new Grid { ColumnSpacing = 10 };
                    rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var iconBox = new Border
                    {
                        Width = 34,
                        Height = 34,
                        CornerRadius = new CornerRadius(9),
                        Background = ThemeHelper.Brush(p.Card),
                        Child = YYIcons.Make(opt.Icon, 15, ThemeHelper.Brush(enabled ? p.T1 : p.T3)),
                    };
                    rg.Children.Add(iconBox);

                    var meta = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                    var topRow = new Grid();
                    topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    topRow.Children.Add(new TextBlock
                    {
                        Text = L10n.T(opt.Name),
                        FontSize = 13,
                        FontWeight = sel ? FontWeights.SemiBold : FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(enabled ? p.T1 : p.T2),
                    });
                    var priceTb = new TextBlock { Text = L10n.T(opt.Price), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) };
                    Grid.SetColumn(priceTb, 1);
                    topRow.Children.Add(priceTb);
                    meta.Children.Add(topRow);

                    var tagsRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
                    foreach (string tg in opt.Tags)
                    {
                        tagsRow.Children.Add(new Border
                        {
                            CornerRadius = new CornerRadius(5),
                            Background = ThemeHelper.Brush(p.Card),
                            Padding = new Thickness(6, 2, 6, 2),
                            Child = new TextBlock { Text = L10n.T(tg), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T2) },
                        });
                    }
                    meta.Children.Add(tagsRow);
                    Grid.SetColumn(meta, 1);
                    rg.Children.Add(meta);

                    if (enabled && sel)
                    {
                        var chk = YYIcons.Make("checkmark", 13, ThemeHelper.Brush(p.T1));
                        chk.VerticalAlignment = VerticalAlignment.Center;
                        Grid.SetColumn(chk, 2);
                        rg.Children.Add(chk);
                    }

                    var btn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                        Height = double.NaN,
                        MinHeight = 0,
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        VerticalContentAlignment = VerticalAlignment.Stretch,
                        Padding = new Thickness(12, 10, 12, 10),
                        IsEnabled = enabled,
                        Opacity = enabled ? 1.0 : 0.65,
                        Content = rg,
                    };
                    var engCap = opt.Engine;
                    btn.Click += (_, _) => { selectedEngine = engCap; Rebuild(); };
                    cardStack.Children.Add(btn);
                }
                host.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Inset),
                    Child = cardStack,
                });
            }

            AddGroup("当前可用", null, avail, true);
            AddGroup("更多可接入服务", "需在设置中填密钥", unavail, false);

            // Inline fal.ai Seed Audio 1.5 key setup
            var falRow = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 4, 0, 0) };
            falRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            falRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var falBox = new PasswordBox
            {
                Password = TheatreWorker.GetSeedAudioKey(library) ?? "",
                PlaceholderText = L10n.T("Seed Audio 1.5（fal.ai）密钥"),
            };
            var falSave = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T("保存密钥"),
                Height = 32,
            };
            falSave.Click += (_, _) =>
            {
                TheatreWorker.SetSeedAudioKey(library, falBox.Password);
                if (TheatreWorker.IsEngineConfigured(library, TheatreEngine.SeedAudio15))
                    selectedEngine = TheatreEngine.SeedAudio15;
                Rebuild();
            };
            falRow.Children.Add(falBox);
            Grid.SetColumn(falSave, 1);
            falRow.Children.Add(falSave);
            host.Children.Add(falRow);
        }

        Grid BuildProgressView()
        {
            var worker = TheatreWorker.Shared;
            var batch = worker.GetBatchProgress(bookId);
            uint activeSec = batch?.ActiveSection ?? progressSection;
            var job = worker.GetJobState(bookId, activeSec);
            episodesBySection.TryGetValue(activeSec, out var ep);
            var scenes = ep?.Scenes ?? [];
            var readyScenes = scenes.Where(s => TheatreWorker.PlayableRelPath(s) is not null).ToArray();
            var engOpt = TheatreEngineOption.ForEngine(selectedEngine);

            int percent = job.Phase switch
            {
                TheatreJobPhase.Scripting => Math.Min(24, (int)(Math.Max(1, job.Step) / (double)Math.Max(1, job.Total) * 22.0)),
                TheatreJobPhase.Rendering => Math.Min(96, 24 + (int)((job.Step + 0.45) / Math.Max(1, job.Total) * 70.0)),
                TheatreJobPhase.Retaking => 80,
                TheatreJobPhase.Failed => Math.Max(15, (int)(readyScenes.Length / (double)Math.Max(1, scenes.Length > 0 ? scenes.Length : 4) * 90.0)),
                _ => ep?.Status == TheatreStatus.Ready ? 100 : 12,
            };

            bool lightText = isAmbient || dark;
            Color fg1 = lightText ? Color.FromArgb(255, 247, 247, 245) : Color.FromArgb(255, 30, 32, 36);
            Color fg2 = lightText ? Color.FromArgb(196, 255, 255, 255) : Color.FromArgb(255, 92, 95, 102);
            Color fg3 = lightText ? Color.FromArgb(136, 255, 255, 255) : Color.FromArgb(255, 133, 136, 144);
            Color cardFill = isAmbient
                ? Color.FromArgb(30, 255, 255, 255)
                : (dark ? Color.FromArgb(20, 255, 255, 255) : Color.FromArgb(166, 255, 255, 255));
            Color cardStroke = isAmbient
                ? Color.FromArgb(36, 255, 255, 255)
                : (dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(16, 0, 0, 0));
            Color secFill = isAmbient
                ? Color.FromArgb(38, 255, 255, 255)
                : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 24, 26, 32));
            Color rowDiv = lightText ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 0, 0, 0);

            // 06 Option A: StoryWeave Split Studio (304px Ambient Cover/Pipeline Left | Full-Width Scene Track List Right)
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(304) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            // ── Left Ambient Column ──
            var leftGrid = new Grid
            {
                Background = BuildAmbientBrush(),
                Padding = new Thickness(18, 14, 18, 16),
                RowSpacing = 10,
            };
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var leftTop = new Grid();
            leftTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            leftTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            leftTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var minInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            minInner.Children.Add(YYIcons.Make("chevron-left", 10.5, ThemeHelper.Brush(fg1)));
            minInner.Children.Add(new TextBlock { Text = L10n.T("收起"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(fg1) });
            var minBtn = new Button
            {
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(10, 0, 11, 0),
                CornerRadius = new CornerRadius(14),
                Background = ThemeHelper.Brush(secFill),
                BorderBrush = ThemeHelper.Brush(cardStroke),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = minInner,
            };
            AutomationProperties.SetAutomationId(minBtn, "yy.theatre.progress.minimize");
            minBtn.Click += (_, _) =>
            {
                dialogOpen = false;
                dlgRef?.Hide();
            };
            leftTop.Children.Add(minBtn);

            var moreBtn = new Button
            {
                Width = 28,
                Height = 28,
                MinWidth = 28,
                MinHeight = 28,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(14),
                Background = ThemeHelper.Brush(secFill),
                BorderBrush = ThemeHelper.Brush(cardStroke),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = YYIcons.Make("more", 12, ThemeHelper.Brush(fg1)),
            };
            moreBtn.Flyout = YYContextMenu.Build(dark, library.Prefs.Tint, m =>
            {
                m.AddItem(isAmbient ? "切至素白浅雾背景" : "切至封面氛围背景", "sparkles", () =>
                {
                    isAmbient = !isAmbient;
                    library.Prefs.TheatreSurface = isAmbient ? "ambient" : "mist";
                    library.SavePrefsDebounced();
                    Rebuild();
                });
                m.AddSeparator();
                m.AddItem("取消生成", "xmark", () =>
                {
                    worker.Cancel(bookId, activeSec);
                    dialogOpen = false;
                    dlgRef?.Hide();
                }, danger: true);
            });
            Grid.SetColumn(moreBtn, 2);
            leftTop.Children.Add(moreBtn);
            leftGrid.Children.Add(leftTop);

            var leftMid = new StackPanel { Spacing = 0, VerticalAlignment = VerticalAlignment.Top };
            var coverView = BookVisuals.CreateCoverView(detail.Summary, 64, 86, dark);
            coverView.HorizontalAlignment = HorizontalAlignment.Center;
            leftMid.Children.Add(coverView);

            var pctRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Spacing = 2, Margin = new Thickness(0, 10, 0, 0) };
            pctRow.Children.Add(L10n.Skip(new TextBlock { Text = percent.ToString(), FontSize = 38, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(fg1) }));
            pctRow.Children.Add(L10n.Skip(new TextBlock { Text = "%", FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(fg2), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 6) }));
            leftMid.Children.Add(pctRow);

            leftMid.Children.Add(L10n.Skip(new TextBlock
            {
                Text = SectionTitle(activeSec),
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(fg1),
                HorizontalAlignment = HorizontalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 4, 0, 0),
            }));

            string subTxt = job.Phase switch
            {
                TheatreJobPhase.Scripting => L10n.T("正在编排声音导演分镜"),
                TheatreJobPhase.Rendering => L10n.Tr($"预计还需约 {Math.Max(1, job.Total - job.Step)} 分钟", $"About {Math.Max(1, job.Total - job.Step)} min remaining"),
                TheatreJobPhase.Retaking => L10n.Tr($"正在重做第 {job.TargetSceneIndex + 1} 段", $"Retaking scene {job.TargetSceneIndex + 1}"),
                TheatreJobPhase.Failed => L10n.T("部分段落暂时生成失败"),
                _ => ep?.Status == TheatreStatus.Ready ? L10n.T("全部段落已就绪") : L10n.T("正在准备任务"),
            };
            leftMid.Children.Add(L10n.Skip(new TextBlock
            {
                Text = subTxt,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(fg2),
                HorizontalAlignment = HorizontalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 2, 0, 0),
            }));

            Color barColor = job.Phase == TheatreJobPhase.Failed ? p.Danger : (isAmbient ? Colors.White : green);
            var barTrack = new Grid { Height = 3.5, Margin = new Thickness(0, 11, 0, 0), CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(secFill) };
            var barFillGrid = new Grid();
            double frac = Math.Clamp(percent / 100.0, 0.03, 1.0);
            barFillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(frac, GridUnitType.Star) });
            barFillGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.001, 1.0 - frac), GridUnitType.Star) });
            barFillGrid.Children.Add(new Border { CornerRadius = new CornerRadius(2), Background = ThemeHelper.Brush(barColor) });
            barTrack.Children.Add(barFillGrid);
            leftMid.Children.Add(barTrack);

            // Compact frosted 4-step pipeline
            int curStep = job.Phase switch
            {
                TheatreJobPhase.Scripting => 1,
                TheatreJobPhase.Rendering or TheatreJobPhase.Retaking or TheatreJobPhase.Failed => 2,
                _ => ep?.Status == TheatreStatus.Ready ? 4 : 0,
            };
            string renderCount = job.Phase == TheatreJobPhase.Rendering
                ? $"{Math.Min(job.Total, job.Step + 1)} / {job.Total}"
                : (scenes.Length > 0 ? $"{readyScenes.Length} / {scenes.Length}" : "");

            var pipeStack = new StackPanel { Spacing = 0 };
            void AddStageRow(int idx, string title, string val)
            {
                if (idx > 0) pipeStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(rowDiv), Margin = new Thickness(32, 0, 10, 0) });
                var rg = new Grid { Height = 34, Padding = new Thickness(11, 0, 11, 0), ColumnSpacing = 9 };
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rg.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                bool fail = idx == 2 && job.Phase == TheatreJobPhase.Failed;
                FrameworkElement icon = fail
                    ? YYIcons.Make("xmark-circle", 14, ThemeHelper.Brush(p.Danger))
                    : curStep > idx
                        ? new Border
                        {
                            Width = 15,
                            Height = 15,
                            CornerRadius = new CornerRadius(7.5),
                            Background = ThemeHelper.Brush(isAmbient ? Color.FromArgb(62, 255, 255, 255) : green),
                            Child = YYIcons.Make("checkmark", 9, ThemeHelper.Brush(Colors.White)),
                        }
                        : curStep == idx
                            ? new ProgressRing { IsActive = true, Width = 14, Height = 14, Foreground = ThemeHelper.Brush(isAmbient ? Colors.White : green) }
                            : new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(7), BorderBrush = ThemeHelper.Brush(rowDiv), BorderThickness = new Thickness(1.3) };
                icon.VerticalAlignment = VerticalAlignment.Center;
                rg.Children.Add(icon);

                var tTb = new TextBlock
                {
                    Text = L10n.T(title),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(curStep < idx && !fail ? fg3 : fg1),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(tTb, 1);
                rg.Children.Add(tTb);

                if (!string.IsNullOrEmpty(val))
                {
                    var vTb = L10n.Skip(new TextBlock
                    {
                        Text = val,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(fg3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        MaxWidth = 96,
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    Grid.SetColumn(vTb, 2);
                    rg.Children.Add(vTb);
                }
                pipeStack.Children.Add(rg);
            }
            AddStageRow(0, "读取章节", SectionTitle(activeSec));
            AddStageRow(1, "拆分段落", scenes.Length > 0 ? L10n.Tr($"{scenes.Length} 段", $"{scenes.Length} scenes") : "");
            AddStageRow(2, "逐段生成", renderCount);
            AddStageRow(3, "整理完成", "");

            leftMid.Children.Add(new Border
            {
                Margin = new Thickness(0, 12, 0, 0),
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(cardFill),
                BorderBrush = ThemeHelper.Brush(cardStroke),
                BorderThickness = new Thickness(1),
                Child = pipeStack,
            });
            Grid.SetRow(leftMid, 1);
            leftGrid.Children.Add(leftMid);

            var leftFoot = new StackPanel { Spacing = 6 };
            if (readyScenes.FirstOrDefault() is { } firstReady)
            {
                var playFirstInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                playFirstInner.Children.Add(YYIcons.Make("play", 10, ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22)), filled: true));
                playFirstInner.Children.Add(new TextBlock { Text = L10n.T(percent >= 100 ? "进入声剧舞台" : "从第 1 段听起"), FontSize = 12.5, FontWeight = FontWeights.SemiBold });
                var playFirstBtn = CastUiHelper.CreateLiftedWhitePillButton(playFirstInner, 36, ambientSurface: isAmbient, dark: dark, stretch: true);
                AutomationProperties.SetAutomationId(playFirstBtn, "yy.theatre.progress.playFirst");
                playFirstBtn.Click += (_, _) =>
                {
                    dialogOpen = false;
                    dlgRef?.Hide();
                    onOpenTheatreTab(activeSec, firstReady.SceneIndex);
                };
                leftFoot.Children.Add(playFirstBtn);
            }
            leftFoot.Children.Add(new TextBlock
            {
                Text = L10n.T("收起后可照常阅读，完成后保存在「有声」"),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(fg3),
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });
            Grid.SetRow(leftFoot, 2);
            leftGrid.Children.Add(leftFoot);

            Grid.SetColumn(leftGrid, 0);
            split.Children.Add(leftGrid);

            var sep = new Border { Width = 1, Background = ThemeHelper.Brush(p.Line) };
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);

            // ── Right Pure-White Full-Width Scene Track List ──
            var rightGrid = new Grid { Background = ThemeHelper.Brush(p.Card) };
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            var rHead = new Grid { Padding = new Thickness(18, 15, 18, 10), ColumnSpacing = 8 };
            rHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rHead.Children.Add(new TextBlock
            {
                Text = L10n.T("段落进度"),
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var readyInfo = L10n.Skip(new TextBlock
            {
                Text = L10n.Tr($"已有 {readyScenes.Length} / {Math.Max(1, scenes.Length)} 段可点听", $"{readyScenes.Length} / {Math.Max(1, scenes.Length)} ready"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(readyInfo, 1);
            rHead.Children.Add(readyInfo);
            var engTb = L10n.Skip(new TextBlock
            {
                Text = L10n.T(engOpt.Name),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(engTb, 2);
            rHead.Children.Add(engTb);
            rightGrid.Children.Add(rHead);

            var rList = new StackPanel { Spacing = 6, Padding = new Thickness(14, 0, 14, 16) };

            if (batch is not null && batch.TotalChapters > 1)
            {
                var bGrid = new Grid { ColumnSpacing = 8 };
                bGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                bGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                bGrid.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = L10n.Tr(
                        $"正在处理第 {batch.DoneChapters + 1} / {batch.TotalChapters} 章 · {SectionTitle(activeSec)}",
                        $"Chapter {batch.DoneChapters + 1} / {batch.TotalChapters} · {SectionTitle(activeSec)}"),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                }));
                var qTb = L10n.Skip(new TextBlock
                {
                    Text = L10n.Tr($"后续 {Math.Max(0, batch.TotalChapters - batch.DoneChapters - 1)} 章排队中", $"{Math.Max(0, batch.TotalChapters - batch.DoneChapters - 1)} queued"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                });
                Grid.SetColumn(qTb, 1);
                bGrid.Children.Add(qTb);
                rList.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(12, 8, 12, 8),
                    Child = bGrid,
                });
            }

            if (job.Phase == TheatreJobPhase.Failed)
            {
                var errG = new Grid { ColumnSpacing = 10 };
                errG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                errG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                errG.Children.Add(L10n.Skip(new TextBlock { Text = job.Detail, FontSize = 12, Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center }));
                var retryBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("重试"),
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.Danger),
                };
                retryBtn.Click += (_, _) =>
                {
                    if (scenes.Length > 0)
                        worker.RenderMissingScenes(library, bookId, activeSec, language, defaultNarratorId, selectedEngine);
                    else
                        worker.GenerateChapter(library, bookId, activeSec, language, defaultNarratorId, selectedEngine, null);
                };
                Grid.SetColumn(retryBtn, 1);
                errG.Children.Add(retryBtn);
                rList.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(p.Danger, dark ? (byte)36 : (byte)24)),
                    Padding = new Thickness(12, 10, 12, 10),
                    Child = errG,
                });
            }

            foreach (var sc in scenes)
            {
                bool ready = TheatreWorker.PlayableRelPath(sc) is not null;
                bool active = (job.Phase == TheatreJobPhase.Rendering && (uint)job.Step == sc.SceneIndex)
                    || (job.Phase == TheatreJobPhase.Retaking && job.TargetSceneIndex == sc.SceneIndex);
                string cueBase = string.IsNullOrWhiteSpace(sc.AmbienceCue) ? sc.AcousticSpace : sc.AmbienceCue;
                string durText = sc.DurationMs > 0 ? $"{sc.DurationMs / 60000}:{(sc.DurationMs / 1000) % 60:D2}" : "";

                var rowG = new Grid { ColumnSpacing = 11 };
                rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                FrameworkElement leadCircle = ready
                    ? new Border
                    {
                        Width = 30,
                        Height = 30,
                        CornerRadius = new CornerRadius(15),
                        Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, dark ? (byte)38 : (byte)26)),
                        Child = YYIcons.Make("play", 10, ThemeHelper.Brush(green), filled: true),
                    }
                    : active
                        ? new Border
                        {
                            Width = 30,
                            Height = 30,
                            CornerRadius = new CornerRadius(15),
                            Background = ThemeHelper.Brush(p.Card),
                            BorderBrush = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, 98)),
                            BorderThickness = new Thickness(1),
                            Child = new ProgressRing { IsActive = true, Width = 14, Height = 14, Foreground = ThemeHelper.Brush(green) },
                        }
                        : new Border
                        {
                            Width = 30,
                            Height = 30,
                            CornerRadius = new CornerRadius(15),
                            Background = ThemeHelper.Brush(p.Inset),
                            Child = L10n.Skip(new TextBlock
                            {
                                Text = (sc.SceneIndex + 1).ToString(),
                                FontSize = 12,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(p.T3),
                                HorizontalAlignment = HorizontalAlignment.Center,
                                VerticalAlignment = VerticalAlignment.Center,
                            }),
                        };
                leadCircle.VerticalAlignment = VerticalAlignment.Center;
                rowG.Children.Add(leadCircle);

                var midStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
                titleRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = $"{sc.SceneIndex + 1}. {sc.Title}",
                    FontSize = 13,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                if (ready && !string.IsNullOrEmpty(durText))
                {
                    titleRow.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = durText,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        VerticalAlignment = VerticalAlignment.Center,
                    }));
                }
                midStack.Children.Add(titleRow);

                midStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = active ? $"{L10n.T("正在合成配音与环境声")}{(string.IsNullOrWhiteSpace(cueBase) ? "" : $" · {cueBase}")}" : cueBase,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(active ? green : p.T2),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                if (active)
                {
                    var inBar = new Grid { Height = 2.5, Margin = new Thickness(0, 4, 0, 0), CornerRadius = new CornerRadius(1.5), Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, 45)) };
                    var inFill = new Grid();
                    inFill.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.5, GridUnitType.Star) });
                    inFill.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.5, GridUnitType.Star) });
                    inFill.Children.Add(new Border { CornerRadius = new CornerRadius(1.5), Background = ThemeHelper.Brush(green) });
                    inBar.Children.Add(inFill);
                    midStack.Children.Add(inBar);
                }
                Grid.SetColumn(midStack, 1);
                rowG.Children.Add(midStack);

                FrameworkElement tail;
                if (ready)
                {
                    var tp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                    tp.Children.Add(new TextBlock { Text = L10n.T("试听"), FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(green) });
                    tp.Children.Add(YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(green)));
                    tail = tp;
                }
                else if (active)
                {
                    tail = new TextBlock { Text = L10n.T("生成中"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(green), VerticalAlignment = VerticalAlignment.Center };
                }
                else
                {
                    tail = new TextBlock { Text = L10n.T("等待中"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                }
                Grid.SetColumn(tail, 2);
                rowG.Children.Add(tail);

                var scBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Height = double.NaN,
                    MinHeight = 0,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    VerticalContentAlignment = VerticalAlignment.Stretch,
                    Padding = new Thickness(11, 10, 11, 10),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(active ? CastUiHelper.WithAlpha(green, dark ? (byte)34 : (byte)22) : Colors.Transparent),
                    BorderBrush = ThemeHelper.Brush(active ? CastUiHelper.WithAlpha(green, 98) : Colors.Transparent),
                    BorderThickness = new Thickness(active ? 1 : 0),
                    IsHitTestVisible = ready,
                    Opacity = (!ready && !active) ? 0.62 : 1.0,
                    Content = rowG,
                };
                uint capSceneIdx = sc.SceneIndex;
                scBtn.Click += (_, _) =>
                {
                    dialogOpen = false;
                    dlgRef?.Hide();
                    onOpenTheatreTab(activeSec, capSceneIdx);
                };
                rList.Children.Add(scBtn);
            }

            var scroller = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Content = rList,
            };
            Grid.SetRow(scroller, 1);
            rightGrid.Children.Add(scroller);
            Grid.SetColumn(rightGrid, 2);
            split.Children.Add(rightGrid);
            return split;
        }

        rebuildRef = Rebuild;
        Rebuild();

        // Load cover tone asynchronously for ambient surface
        if (!string.IsNullOrEmpty(detail.Summary.CoverPath) && File.Exists(detail.Summary.CoverPath))
        {
            _ = Task.Run(async () =>
            {
                try
                {
                    var c = await CoverColorHelper.LoadLeadCardColorAsync(detail.Summary.CoverPath, dark: true);
                    uiQueue?.TryEnqueue(() =>
                    {
                        if (!dialogOpen) return;
                        coverTintColor = c;
                        if (stage == "make" && isAmbient) Rebuild();
                    });
                }
                catch { }
            });
        }

        void OnTheatreUpdated(string _)
        {
            uiQueue?.TryEnqueue(() =>
            {
                if (!dialogOpen) return;
                ReloadCoreData();
                if (stage == "progress" &&
                    episodesBySection.TryGetValue(progressSection, out var readyEp) &&
                    readyEp.Status == TheatreStatus.Ready &&
                    !TheatreWorker.Shared.IsBusy(bookId, progressSection))
                {
                    dialogOpen = false;
                    dlgRef?.Hide();
                    onOpenTheatreTab(progressSection, 0);
                    return;
                }
                Rebuild();
            });
        }

        void OnCastUpdated(string updatedBookId)
        {
            if (!string.Equals(updatedBookId, bookId, StringComparison.Ordinal)) return;
            uiQueue?.TryEnqueue(() =>
            {
                if (!dialogOpen) return;
                ReloadCoreData();
                if (stage == "make") Rebuild();
            });
        }

        TheatreWorker.Shared.Updated += OnTheatreUpdated;
        CastScriptWorker.Updated += OnCastUpdated;

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 732, rootHost, tint: library.Prefs.Tint);
        dlgRef.Closed += (_, _) =>
        {
            dialogOpen = false;
            TheatreWorker.Shared.Updated -= OnTheatreUpdated;
            CastScriptWorker.Updated -= OnCastUpdated;
            AudioPlayer.StopActivePreview();
        };
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
    }
}
