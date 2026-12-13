using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Web.WebView2.Core;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Settings;

/// <summary>
/// Windows 11 Desktop Book-Lyrics Studio Dialog (素宣 · 松烟 palette, zero warm-paper yellow).
/// Provides live 60fps <see cref="WebView2"/> <c>样张</c> preview, all 17 styles, native font choices,
/// typography/trigger/sub-line/double-click/source/pass-through controls, and 4 curated literary presets.
/// </summary>
internal static class DesktopCaptionDialog
{
    public static async Task ShowAsync(XamlRoot xamlRoot, LibraryService library, bool dark)
    {
        var service = DesktopCaptionService.Shared;
        service.RefreshCatalog();
        var p = ThemeHelper.Palette(dark);
        var accent = service.AppAccent(dark);
        bool lightPreview = !dark;
        bool dialogClosed = false;
        bool syncing = false;

        var previewWeb = new WebView2
        {
            Height = 140,
            DefaultBackgroundColor = Colors.Transparent,
        };
        bool previewReady = false;

        Color PreviewSceneBg(bool light) =>
            light ? Color.FromArgb(255, 233, 238, 244) : Color.FromArgb(255, 19, 22, 29);

        Color PreviewCardBorder(CaptionBackdropPreset preset, bool sysDark) => preset switch
        {
            CaptionBackdropPreset.Paper => Color.FromArgb(42, 124, 90, 56),
            CaptionBackdropPreset.Pine => Color.FromArgb(40, 214, 236, 224),
            CaptionBackdropPreset.Indigo => Color.FromArgb(40, 186, 216, 255),
            CaptionBackdropPreset.Obsidian => Color.FromArgb(32, 255, 255, 255),
            _ => sysDark ? Color.FromArgb(32, 255, 255, 255) : Color.FromArgb(24, 24, 24, 27),
        };

        var root = new StackPanel { Spacing = 14, Width = 580 };

        // Live 样张 container showing chosen backdrop material & opacity over day/night desktop scene
        var previewCard = new Border
        {
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(10, 6, 10, 6),
            BorderThickness = new Thickness(1),
            Child = previewWeb,
        };
        var previewFrame = new Border
        {
            CornerRadius = new CornerRadius(16),
            Padding = new Thickness(10),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = new SolidColorBrush(PreviewSceneBg(lightPreview)),
            Child = previewCard,
        };

        void SyncPreviewSurface()
        {
            bool sysDark = !lightPreview;
            previewFrame.Background = new SolidColorBrush(PreviewSceneBg(lightPreview));
            previewCard.Background = new SolidColorBrush(DesktopCaptionService.BackdropSurfaceColor(service.Backdrop, sysDark, service.BackdropOpacity));
            previewCard.BorderBrush = new SolidColorBrush(PreviewCardBorder(service.Backdrop, sysDark));
        }

        async Task RefreshPreviewAsync()
        {
            SyncPreviewSurface();
            if (!previewReady || dialogClosed) return;
            bool backdropDark = DesktopCaptionService.IsBackdropDark(service.Backdrop, systemDark: !lightPreview);
            string json = service.BuildBridgeJson(
                lightBg: !backdropDark,
                lit: false,
                previewMode: true,
                overridePlaying: true);
            try
            {
                await previewWeb.CoreWebView2.ExecuteScriptAsync(
                    $"window.yyCaption&&window.yyCaption.updateState({json});window.yyCaption&&window.yyCaption.setDemo(true);");
            }
            catch { }
        }

        SyncPreviewSurface();
        root.Children.Add(previewFrame);

        var previewActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var toggleBgBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T(lightPreview ? "日间桌面" : "夜间桌面"),
        };
        toggleBgBtn.Click += (_, _) =>
        {
            lightPreview = !lightPreview;
            toggleBgBtn.Content = L10n.T(lightPreview ? "日间桌面" : "夜间桌面");
            _ = RefreshPreviewAsync();
        };
        var floatBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("显示 / 隐藏桌面浮窗"),
        };
        floatBtn.Click += (_, _) => App.CurrentApp.ToggleDesktopCaption();
        var resetBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = L10n.T("恢复本样式默认参数"),
        };
        previewActions.Children.Add(toggleBgBtn);
        previewActions.Children.Add(floatBtn);
        previewActions.Children.Add(resetBtn);
        root.Children.Add(previewActions);

        // Section 0: Companion active book + inline Book & Booklist Switcher
        bool pickerExpanded = false;
        string pickerQuery = "";
        var pickerFilter = CaptionBookFilter.All;

        var activeBookTitle = new TextBlock
        {
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var activeBookSub = new TextBlock
        {
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var togglePickerBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
        };
        var pickerBody = new StackPanel { Spacing = 8, Visibility = Visibility.Collapsed };
        var pickerChips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var pickerChipsScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = pickerChips,
        };
        var pickerList = new StackPanel { Spacing = 4 };
        var pickerSearch = new TextBox { PlaceholderText = L10n.T("搜索书名或作者…"), FontSize = 12 };

        void SyncActiveBookHeader()
        {
            activeBookTitle.Text = service.IsSessionActive ? service.Line.BookTitle : L10n.T("暂未朗读");
            activeBookSub.Text = service.IsSessionActive
                ? (service.IsPlaying ? L10n.T("正在后台伴听") : L10n.T("已暂停伴听"))
                : L10n.T("从书单挑一本书，直接开始后台伴听");
            togglePickerBtn.Content = pickerExpanded
                ? L10n.T("收起书单")
                : (service.IsSessionActive ? L10n.T("换书") : L10n.T("选书听书"));
        }

        void PopulateDialogPicker()
        {
            var allBooks = service.CatalogBooks;
            var collections = service.CatalogCollections;
            int total = allBooks.Count;
            int readingCount = allBooks.Count(b => b.Status == ReadingStatus.Reading);
            int audioCount = allBooks.Count(b => b.Format == BookFormat.Audio);

            pickerSearch.Visibility = (total > 0 || !string.IsNullOrEmpty(pickerQuery))
                ? Visibility.Visible
                : Visibility.Collapsed;

            pickerChips.Children.Clear();
            pickerChipsScroll.Visibility = total > 0 ? Visibility.Visible : Visibility.Collapsed;

            if (total > 0)
            {
                var statusChips = new List<(string Label, int Count, CaptionBookFilter Filter)>
                {
                    (L10n.T("全部"), total, CaptionBookFilter.All),
                };
                if (readingCount > 0) statusChips.Add((L10n.T("在读"), readingCount, CaptionBookFilter.Reading));
                if (audioCount > 0) statusChips.Add((L10n.T("有声书"), audioCount, CaptionBookFilter.Audiobook));

                var selectedBorder = dark ? Color.FromArgb(24, 255, 255, 255) : p.Line;
                var idleFill = dark ? Color.FromArgb(12, 255, 255, 255) : Color.FromArgb(11, 42, 43, 46);
                var countBadgeBg = dark ? Color.FromArgb(24, 255, 255, 255) : Color.FromArgb(255, 241, 239, 234);
                var countBadgeFg = dark ? Color.FromArgb(255, 189, 185, 180) : Color.FromArgb(255, 94, 91, 87);

                void AddPorcelainChip(string label, int count, CaptionBookFilter flt)
                {
                    bool active = pickerFilter == flt;
                    var tabRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                    tabRow.Children.Add(new TextBlock
                    {
                        Text = label,
                        FontSize = 11.5,
                        FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                        Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    tabRow.Children.Add(new Border
                    {
                        MinWidth = 17,
                        MinHeight = 16,
                        Padding = new Thickness(5, 0, 5, 0),
                        CornerRadius = new CornerRadius(8),
                        Background = active ? new SolidColorBrush(countBadgeBg) : new SolidColorBrush(Colors.Transparent),
                        Child = new TextBlock
                        {
                            Text = count.ToString(),
                            FontSize = 10,
                            FontWeight = active ? FontWeights.Medium : FontWeights.Normal,
                            Foreground = new SolidColorBrush(active ? countBadgeFg : p.T3),
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center,
                        },
                    });
                    var chip = new Button
                    {
                        Height = 27,
                        MinHeight = 27,
                        Padding = new Thickness(12, 0, 8, 0),
                        CornerRadius = new CornerRadius(14),
                        Background = active ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(idleFill),
                        BorderBrush = active ? new SolidColorBrush(selectedBorder) : new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(active ? 0.75 : 0),
                        UseSystemFocusVisuals = false,
                        Content = tabRow,
                    };
                    chip.Click += (_, _) =>
                    {
                        pickerFilter = active && flt != CaptionBookFilter.All ? CaptionBookFilter.All : flt;
                        PopulateDialogPicker();
                    };
                    pickerChips.Children.Add(chip);
                }

                foreach (var (label, count, flt) in statusChips)
                    AddPorcelainChip(label, count, flt);

                if (collections.Count > 0)
                {
                    pickerChips.Children.Add(new Border
                    {
                        Width = 1,
                        Height = 16,
                        Margin = new Thickness(2, 0, 2, 0),
                        VerticalAlignment = VerticalAlignment.Center,
                        Background = ThemeHelper.Brush(p.Line),
                    });
                    foreach (var col in collections)
                        AddPorcelainChip(col.Name, col.Count, CaptionBookFilter.ForCollection(col.Id));
                }
            }

            pickerList.Children.Clear();
            var filtered = DesktopCaptionService.FilterCatalog(allBooks, pickerFilter, pickerQuery);
            if (filtered.Count == 0)
            {
                pickerList.Children.Add(new TextBlock
                {
                    Text = allBooks.Count == 0 ? L10n.T("书架还没有可朗读的书") : L10n.T("没有找到匹配的书籍"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(0, 8, 0, 8),
                });
                return;
            }
            string? activeId = service.ActiveBookId;
            foreach (var b in filtered)
            {
                var book = b;
                bool isActive = !string.IsNullOrEmpty(activeId) && string.Equals(activeId, book.Id, StringComparison.Ordinal);
                bool isPlaying = isActive && service.IsPlaying;
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var col = new StackPanel { Spacing = 1 };
                col.Children.Add(new TextBlock
                {
                    Text = isActive ? $"{book.Title} · {(isPlaying ? L10n.T("正在朗读") : L10n.T("已暂停"))}" : book.Title,
                    FontSize = 12,
                    FontWeight = isActive ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = isActive ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.T1),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                });
                col.Children.Add(new TextBlock
                {
                    Text = book.MetaLabel(),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                });
                row.Children.Add(col);
                var glyph = new TextBlock
                {
                    Text = isPlaying ? "❚❚" : "▶",
                    FontSize = 11,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = isActive ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.T2),
                };
                Grid.SetColumn(glyph, 1);
                row.Children.Add(glyph);

                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(8, 5, 8, 5),
                    CornerRadius = new CornerRadius(8),
                    Background = new SolidColorBrush(isActive ? Color.FromArgb(22, accent.R, accent.G, accent.B) : Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Content = row,
                };
                btn.Click += (_, _) =>
                {
                    service.SwitchToBook(book.Id);
                    if (service.Settings.Enabled && !App.CurrentApp.IsDesktopCaptionOpen)
                        App.CurrentApp.ShowDesktopCaption();
                    pickerExpanded = false;
                    pickerBody.Visibility = Visibility.Collapsed;
                    SyncActiveBookHeader();
                    _ = RefreshPreviewAsync();
                };
                pickerList.Children.Add(btn);
            }
        }

        pickerSearch.TextChanged += (_, _) =>
        {
            pickerQuery = pickerSearch.Text ?? "";
            PopulateDialogPicker();
        };
        pickerBody.Children.Add(pickerSearch);
        pickerBody.Children.Add(pickerChipsScroll);
        pickerBody.Children.Add(new ScrollViewer
        {
            MaxHeight = 200,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = pickerList,
        });

        togglePickerBtn.Click += (_, _) =>
        {
            pickerExpanded = !pickerExpanded;
            if (pickerExpanded)
            {
                service.RefreshCatalog();
                PopulateDialogPicker();
            }
            pickerBody.Visibility = pickerExpanded ? Visibility.Visible : Visibility.Collapsed;
            SyncActiveBookHeader();
        };

        var bookCardTop = new Grid { ColumnSpacing = 10 };
        bookCardTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bookCardTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bookCardTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var shelfBadge = new Border
        {
            Width = 28,
            Height = 28,
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(Color.FromArgb(28, accent.R, accent.G, accent.B)),
            Child = YYIcons.Make("shelf", size: 14, stroke: new SolidColorBrush(accent), filled: false),
        };
        bookCardTop.Children.Add(shelfBadge);
        var bookCardCopy = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        bookCardCopy.Children.Add(activeBookTitle);
        bookCardCopy.Children.Add(activeBookSub);
        Grid.SetColumn(bookCardCopy, 1);
        bookCardTop.Children.Add(bookCardCopy);
        Grid.SetColumn(togglePickerBtn, 2);
        bookCardTop.Children.Add(togglePickerBtn);

        var bookCardStack = new StackPanel { Spacing = 10 };
        bookCardStack.Children.Add(bookCardTop);
        bookCardStack.Children.Add(pickerBody);
        SyncActiveBookHeader();

        root.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(12),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = ThemeHelper.Brush(p.Card),
            Child = bookCardStack,
        });

        // Section 1: all styles in one 4-column grid (shared with the quick sheet)
        root.Children.Add(SectionLabel(L10n.T("样式"), p));
        var styleHost = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        Action syncControls = () => { };
        void RebuildStyleGrid()
        {
            styleHost.Content = CaptionStylePicker.Build(dark, columns: 4, () =>
            {
                RebuildStyleGrid();
                syncControls();
                _ = RefreshPreviewAsync();
            });
            // 竖排 needs a taller sample; the canvas relays out at the new size.
            previewWeb.Height = DesktopCaptionService.GetStyleMeta(service.Settings.Style).IsVertical ? 210 : 140;
        }
        RebuildStyleGrid();
        root.Children.Add(styleHost);

        // Section 1b: Card Backdrop Material, Opacity, and Standing Cover Toggle
        root.Children.Add(SectionLabel(L10n.T("卡片背景"), p));
        CaptionBackdropPreset[] backdropPresets =
        [
            CaptionBackdropPreset.Frost,
            CaptionBackdropPreset.Obsidian,
            CaptionBackdropPreset.Paper,
            CaptionBackdropPreset.Pine,
            CaptionBackdropPreset.Indigo,
        ];
        var backdropButtons = new List<(CaptionBackdropPreset Preset, Button Btn, TextBlock Label)>();
        var backdropGrid = new Grid { ColumnSpacing = 6 };
        for (int i = 0; i < backdropPresets.Length; i++)
        {
            backdropGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var presetCap = backdropPresets[i];
            var stack = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
            stack.Children.Add(new Border
            {
                Width = 36,
                Height = 18,
                CornerRadius = new CornerRadius(5),
                Background = new SolidColorBrush(DesktopCaptionService.BackdropSwatchColor(presetCap)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(44, 128, 128, 128)),
                BorderThickness = new Thickness(0.75),
            });
            var lbl = new TextBlock
            {
                Text = DesktopCaptionService.BackdropName(presetCap),
                FontSize = 11,
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            stack.Children.Add(lbl);
            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(4, 6, 4, 6),
                CornerRadius = new CornerRadius(9),
                Content = stack,
            };
            btn.Click += (_, _) =>
            {
                service.SetBackdrop(presetCap);
                syncControls();
                _ = RefreshPreviewAsync();
            };
            backdropButtons.Add((presetCap, btn, lbl));
            Grid.SetColumn(btn, i);
            backdropGrid.Children.Add(btn);
        }
        root.Children.Add(backdropGrid);

        var backdropOpSlider = new Slider
        {
            Minimum = 45,
            Maximum = 96,
            StepFrequency = 1,
            Value = Math.Round(service.BackdropOpacity * 100),
            Header = L10n.T("背景透明度 (%)"),
        };
        backdropOpSlider.ValueChanged += (_, e) =>
        {
            if (syncing) return;
            service.SetBackdropOpacity(e.NewValue / 100.0);
            _ = RefreshPreviewAsync();
        };
        root.Children.Add(backdropOpSlider);

        var showCoverCb = new CheckBox { Content = L10n.T("显示立体书封（关闭时居中显示纯书词）"), IsChecked = service.ShowCover };
        showCoverCb.Checked += (_, _) => { if (!syncing) service.SetShowCover(true); };
        showCoverCb.Unchecked += (_, _) => { if (!syncing) service.SetShowCover(false); };
        root.Children.Add(showCoverCb);

        // Section 2: Typography & Layout
        root.Children.Add(SectionLabel(L10n.T("字形与光学"), p));
        var fontButtons = new List<(string Id, Button Btn)>();
        var fontRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (fid, fname) in new[] { ("system", "系统"), ("serif", "宋体"), ("kai", "楷体"), ("wenkai", "霞鹜文楷") })
        {
            var fidCap = fid;
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T(fname),
            };
            btn.Click += (_, _) =>
            {
                service.UpdateSettings(s => s with { FontId = fidCap });
                syncControls();
                _ = RefreshPreviewAsync();
            };
            fontButtons.Add((fidCap, btn));
            fontRow.Children.Add(btn);
        }
        root.Children.Add(fontRow);

        var sizeSlider = new Slider { Minimum = 14, Maximum = 56, Value = service.Settings.FontSize, Header = L10n.T("字号") };
        sizeSlider.ValueChanged += (_, e) =>
        {
            if (syncing) return;
            service.UpdateSettings(s => s with { FontSize = (ushort)Math.Clamp((int)Math.Round(e.NewValue), 14, 56) });
            _ = RefreshPreviewAsync();
        };
        root.Children.Add(sizeSlider);

        var widthSlider = new Slider { Minimum = 556, Maximum = 860, StepFrequency = 10, Value = Math.Clamp((int)service.Settings.WidthPx, 556, 860), Header = L10n.T("书词宽度") };
        widthSlider.ValueChanged += (_, e) =>
        {
            if (syncing) return;
            service.UpdateSettings(s => s with { WidthPx = (ushort)Math.Clamp((int)Math.Round(e.NewValue), 556, 860) });
            _ = RefreshPreviewAsync();
        };
        root.Children.Add(widthSlider);

        var unreadSlider = new Slider { Minimum = 15, Maximum = 88, Value = Math.Clamp((int)service.Settings.UnreadOpacity, 15, 88), Header = L10n.T("未读字透明度 (%)") };
        unreadSlider.ValueChanged += (_, e) =>
        {
            if (syncing) return;
            service.UpdateSettings(s => s with { UnreadOpacity = (byte)Math.Clamp((int)Math.Round(e.NewValue), 15, 88) });
            _ = RefreshPreviewAsync();
        };
        root.Children.Add(unreadSlider);

        var subRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        var dualRowCb = new CheckBox { Content = L10n.T("双行显示（译文 / 下句）"), IsChecked = service.Settings.Rows >= 2, VerticalAlignment = VerticalAlignment.Center };
        dualRowCb.Checked += (_, _) => { if (syncing) return; service.UpdateSettings(s => s with { Rows = 2 }); _ = RefreshPreviewAsync(); };
        dualRowCb.Unchecked += (_, _) => { if (syncing) return; service.UpdateSettings(s => s with { Rows = 1 }); _ = RefreshPreviewAsync(); };

        (CaptionSubMode Mode, string Label)[] subModeOptions =
        [
            (CaptionSubMode.Auto, "自动（外文译文 / 中文下句）"),
            (CaptionSubMode.Translation, "优先显示译文"),
            (CaptionSubMode.NextLine, "始终预告下一句"),
            (CaptionSubMode.Meta, "显示书名与章节"),
        ];
        var subModeCombo = new ComboBox { Header = L10n.T("副行内容"), MinWidth = 220 };
        foreach (var (_, lbl) in subModeOptions) subModeCombo.Items.Add(L10n.T(lbl));
        subModeCombo.SelectionChanged += (_, _) =>
        {
            if (syncing || subModeCombo.SelectedIndex < 0 || subModeCombo.SelectedIndex >= subModeOptions.Length) return;
            var picked = subModeOptions[subModeCombo.SelectedIndex].Mode;
            service.UpdateSettings(s => s with { SubMode = picked });
            _ = RefreshPreviewAsync();
        };
        subRow.Children.Add(dualRowCb);
        subRow.Children.Add(subModeCombo);
        root.Children.Add(subRow);

        // Section 3: Companion, Trigger & Pass-Through
        root.Children.Add(SectionLabel(L10n.T("伴听与穿透"), p));
        var triggerAndClickRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };

        (CaptionTriggerMode Mode, string Label)[] triggerOptions =
        [
            (CaptionTriggerMode.WhenReaderBackground, "离开书页时自动浮现"),
            (CaptionTriggerMode.AlwaysWhilePlaying, "播放时始终显示"),
            (CaptionTriggerMode.ManualOnly, "仅手动开关显示"),
        ];
        var triggerCombo = new ComboBox { Header = L10n.T("触发时机"), MinWidth = 220 };
        foreach (var (_, lbl) in triggerOptions) triggerCombo.Items.Add(L10n.T(lbl));
        triggerCombo.SelectionChanged += (_, _) =>
        {
            if (syncing || triggerCombo.SelectedIndex < 0 || triggerCombo.SelectedIndex >= triggerOptions.Length) return;
            var picked = triggerOptions[triggerCombo.SelectedIndex].Mode;
            service.UpdateSettings(s => s with { TriggerMode = picked });
        };

        (CaptionDoubleClickAction Action, string Label)[] dblClickOptions =
        [
            (CaptionDoubleClickAction.JumpToBook, "回到原书当前句"),
            (CaptionDoubleClickAction.MarkHeard, "金句划线收藏"),
            (CaptionDoubleClickAction.PlayPause, "播放 / 暂停"),
        ];
        var dblClickCombo = new ComboBox { Header = L10n.T("双击书词动作"), MinWidth = 200 };
        foreach (var (_, lbl) in dblClickOptions) dblClickCombo.Items.Add(L10n.T(lbl));
        dblClickCombo.SelectionChanged += (_, _) =>
        {
            if (syncing || dblClickCombo.SelectedIndex < 0 || dblClickCombo.SelectedIndex >= dblClickOptions.Length) return;
            var picked = dblClickOptions[dblClickCombo.SelectedIndex].Action;
            service.UpdateSettings(s => s with { DoubleClick = picked });
        };

        triggerAndClickRow.Children.Add(triggerCombo);
        triggerAndClickRow.Children.Add(dblClickCombo);
        root.Children.Add(triggerAndClickRow);

        var behRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        var pauseHideCb = new CheckBox { Content = L10n.T("暂停 8 秒自动淡隐"), IsChecked = service.Settings.HideOnPause };
        pauseHideCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { HideOnPause = true }); };
        pauseHideCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { HideOnPause = false }); };
        var dodgeCb = new CheckBox { Content = L10n.T("穿透时鼠标避让"), IsChecked = service.Settings.CursorDodge };
        dodgeCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { CursorDodge = true }); };
        dodgeCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { CursorDodge = false }); };
        var lockCb = new CheckBox { Content = L10n.T("锁定鼠标穿透 (Alt+Shift+L)"), IsChecked = service.Locked };
        lockCb.Checked += (_, _) => { if (!syncing) service.SetLocked(true); };
        lockCb.Unchecked += (_, _) => { if (!syncing) service.SetLocked(false); };
        behRow.Children.Add(pauseHideCb);
        behRow.Children.Add(dodgeCb);
        behRow.Children.Add(lockCb);
        root.Children.Add(behRow);

        // Section 4: Audio Sources
        root.Children.Add(SectionLabel(L10n.T("启用音源"), p));
        var srcRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        var srcBookCb = new CheckBox { Content = L10n.T("电子书朗读"), IsChecked = service.Settings.SourceBook };
        srcBookCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourceBook = true }); };
        srcBookCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourceBook = false }); };
        var srcAudioCb = new CheckBox { Content = L10n.T("有声书"), IsChecked = service.Settings.SourceAudiobook };
        srcAudioCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourceAudiobook = true }); };
        srcAudioCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourceAudiobook = false }); };
        var srcPodcastCb = new CheckBox { Content = L10n.T("播客"), IsChecked = service.Settings.SourcePodcast };
        srcPodcastCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourcePodcast = true }); };
        srcPodcastCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourcePodcast = false }); };
        var srcPdfCb = new CheckBox { Content = L10n.T("PDF 朗读"), IsChecked = service.Settings.SourcePdf };
        srcPdfCb.Checked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourcePdf = true }); };
        srcPdfCb.Unchecked += (_, _) => { if (!syncing) service.UpdateSettings(s => s with { SourcePdf = false }); };
        srcRow.Children.Add(srcBookCb);
        srcRow.Children.Add(srcAudioCb);
        srcRow.Children.Add(srcPodcastCb);
        srcRow.Children.Add(srcPdfCb);
        root.Children.Add(srcRow);

        syncControls = () =>
        {
            syncing = true;
            try
            {
                var cur = service.Settings;
                foreach (var (preset, btn, lbl) in backdropButtons)
                {
                    bool active = service.Backdrop == preset;
                    btn.Background = new SolidColorBrush(active ? Color.FromArgb(20, accent.R, accent.G, accent.B) : p.Inset);
                    btn.BorderBrush = new SolidColorBrush(active ? accent : p.Line);
                    btn.BorderThickness = new Thickness(active ? 1.5 : 0.75);
                    lbl.FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                    lbl.Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2);
                }
                backdropOpSlider.Value = Math.Round(Math.Clamp(service.BackdropOpacity, 0.45, 0.96) * 100);
                showCoverCb.IsChecked = service.ShowCover;
                foreach (var (fid, btn) in fontButtons)
                {
                    bool active = string.Equals(cur.FontId, fid, StringComparison.OrdinalIgnoreCase);
                    btn.Style = (Style)Application.Current.Resources[active ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"];
                }
                sizeSlider.Value = Math.Clamp((int)cur.FontSize, 14, 56);
                widthSlider.Value = Math.Clamp((int)cur.WidthPx, 556, 860);
                unreadSlider.Value = Math.Clamp((int)cur.UnreadOpacity, 15, 88);
                dualRowCb.IsChecked = cur.Rows >= 2;
                int subIdx = Array.FindIndex(subModeOptions, x => x.Mode == cur.SubMode);
                subModeCombo.SelectedIndex = subIdx >= 0 ? subIdx : 0;
                int trigIdx = Array.FindIndex(triggerOptions, x => x.Mode == cur.TriggerMode);
                triggerCombo.SelectedIndex = trigIdx >= 0 ? trigIdx : 0;
                int dblIdx = Array.FindIndex(dblClickOptions, x => x.Action == cur.DoubleClick);
                dblClickCombo.SelectedIndex = dblIdx >= 0 ? dblIdx : 0;
                pauseHideCb.IsChecked = cur.HideOnPause;
                dodgeCb.IsChecked = cur.CursorDodge;
                lockCb.IsChecked = service.Locked;
                srcBookCb.IsChecked = cur.SourceBook;
                srcAudioCb.IsChecked = cur.SourceAudiobook;
                srcPodcastCb.IsChecked = cur.SourcePodcast;
                srcPdfCb.IsChecked = cur.SourcePdf;
            }
            finally
            {
                syncing = false;
            }
        };
        syncControls();

        resetBtn.Click += (_, _) =>
        {
            var def = YuyueCoreMethods.CaptionDefaultSettings();
            service.UpdateSettings(s => s with
            {
                FontId = def.FontId,
                FontSize = def.FontSize,
                WeightMode = def.WeightMode,
                Tracking = def.Tracking,
                WidthPx = def.WidthPx,
                Rows = def.Rows,
                SubMode = def.SubMode,
                UnreadOpacity = def.UnreadOpacity,
                AccentHex = def.AccentHex,
                StyleParamsJson = def.StyleParamsJson,
            });
            RebuildStyleGrid();
            syncControls();
            _ = RefreshPreviewAsync();
        };

        // Section 5: 4 Presets + Shortcuts
        root.Children.Add(SectionLabel(L10n.T("书斋预设与快捷键"), p));
        var presetRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var pr in DesktopCaptionService.Presets)
        {
            var prCap = pr;
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T(prCap.Name),
            };
            btn.Click += (_, _) =>
            {
                service.UpdateSettings(prCap.Apply);
                RebuildStyleGrid();
                syncControls();
                _ = RefreshPreviewAsync();
            };
            presetRow.Children.Add(btn);
        }
        root.Children.Add(presetRow);
        root.Children.Add(new TextBlock
        {
            Text = L10n.T("快捷键：Alt+Shift+D 显示/隐藏 · Alt+Shift+L 锁定穿透 · Alt+Shift+M 金句划线 · Alt+Shift+B 回原书 · 按住 Alt 双语破雾"),
            FontSize = 11,
            TextWrapping = TextWrapping.Wrap,
            Foreground = ThemeHelper.Brush(p.T3),
        });

        var scroll = new ScrollViewer { Content = root, MaxHeight = 620 };
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            Title = L10n.T("桌面书词"),
            Content = scroll,
            CloseButtonText = L10n.T("完成"),
            DefaultButton = ContentDialogButton.Close,
        };

        dialog.Opened += async (_, _) =>
        {
            try
            {
                var core = await ReaderWebViewHost.EnsureInitializedCoreWebView2Async(previewWeb, library.DataDir);
                if (dialogClosed) return;
                string readerDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Reader");
                core.SetVirtualHostNameToFolderMapping(
                    "yuyue-caption-preview.local",
                    readerDir,
                    CoreWebView2HostResourceAccessKind.Allow);
                core.NavigationCompleted += (_, _) =>
                {
                    if (dialogClosed) return;
                    previewReady = true;
                    _ = RefreshPreviewAsync();
                };
                core.Navigate("https://yuyue-caption-preview.local/caption.html");
            }
            catch { }
        };

        try
        {
            await dialog.ShowAsync();
        }
        finally
        {
            dialogClosed = true;
            if (previewReady)
            {
                try { _ = previewWeb.CoreWebView2?.ExecuteScriptAsync("window.yyCaption&&window.yyCaption.setDemo(false);"); } catch { }
            }
            previewReady = false;
            try { previewWeb.Close(); } catch { }
        }
    }

    private static TextBlock SectionLabel(string title, YYPalette p) => new()
    {
        Text = title,
        FontSize = 12.5,
        FontWeight = FontWeights.SemiBold,
        Foreground = ThemeHelper.Brush(p.T1),
        Margin = new Thickness(0, 4, 0, 0),
    };
}
