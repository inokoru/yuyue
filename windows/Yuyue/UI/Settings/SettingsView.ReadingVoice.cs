using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Settings;

public sealed partial class SettingsView
{
    private void BuildReadingPage(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var rs = _library.GetReaderSettings();
        var activeRes = PaperAppearance.Resolve(_library, rs);

        var paperRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var (preset, name, bg, ink) in new[]
        {
            (Paper.Plain, "素白", YYPapers.Plain.Bg, YYPapers.Plain.Ink),
            (Paper.Kami, "纸本", YYPapers.Kami.Bg, YYPapers.Kami.Ink),
            (Paper.Sage, "芦苇", YYPapers.Sage.Bg, YYPapers.Sage.Ink),
            (Paper.Eink, "铅纸", YYPapers.Eink.Bg, YYPapers.Eink.Ink),
            (Paper.Dark, "暗黑", YYPapers.Dark.Bg, YYPapers.Dark.Ink),
            (Paper.KamiNight, "纸本 · 夜", YYPapers.Kaminight.Bg, YYPapers.Kaminight.Ink),
        })
        {
            bool sel = activeRes.Custom is null && activeRes.Preset == preset;
            var prCap = preset;
            var btn = new Button
            {
                MinWidth = 50,
                Height = 32,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(bg),
                BorderBrush = ThemeHelper.Brush(sel ? tc.Accent : p.Line),
                BorderThickness = new Thickness(sel ? 2 : 1),
                Content = new TextBlock { Text = L10n.T(name), FontSize = 11, Foreground = ThemeHelper.Brush(ink), FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal },
                UseSystemFocusVisuals = false,
            };
            btn.Click += (_, _) =>
            {
                if (PaperAppearance.PickPreset(_library, prCap, _library.GetReaderSettings(), out var updated))
                    _library.SaveReaderSettings(updated);
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderActivePage();
            };
            paperRow.Children.Add(btn);
        }
        PageBodyStack.Children.Add(new FluentSettingsCard("纸色", null, "book-open", paperRow, dark: dark));

        var followSw = new ToggleSwitch { IsOn = _library.Prefs.PaperFollowAppearance };
        followSw.Toggled += (_, _) =>
        {
            var curRs = _library.GetReaderSettings();
            if (PaperAppearance.SetFollow(_library, followSw.IsOn, curRs, out var updated))
                _library.SaveReaderSettings(updated);
            BroadcastReaderSettingsWithoutSelfRefresh();
            RenderPaperLivePreview(dark);
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "纸色跟随外观",
            "浅色与深色模式切换时自动配对日间与夜间阅读纸",
            "moon",
            followSw,
            dark: dark));

        var newPaperBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = YYChrome.MakeOpenContent("自定义纸张", dark),
        };
        newPaperBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            var created = await global::Yuyue.Reader.CustomPaperDialog.ShowEditorAsync(xr, _library, existing: null, currentSettings: _library.GetReaderSettings());
            if (created is not null)
            {
                if (PaperAppearance.PickCustom(_library, created, _library.GetReaderSettings(), out var updated))
                    _library.SaveReaderSettings(updated);
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderActivePage();
            }
        };
        var customPapers = _library.Core.CustomPapers();
        PageBodyStack.Children.Add(new FluentSettingsCard(
            $"我的纸张 ({customPapers.Length})",
            customPapers.Length == 0 ? "调配专属纸底色、墨色与纸纹" : "点击下方自定义纸张可应用、调整颜色、复制或删除",
            "book-open",
            newPaperBtn,
            dark: dark));
        foreach (var cp in customPapers)
        {
            var cpCap = cp;
            var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            var swatchBg = global::Yuyue.Reader.CustomPaperDialog.BuildPaperImageBackdrop(_library, cpCap.BgImage, cpCap.BgImageMode, cpCap.BgImageOpacity, decodeWidth: 64);
            var swatch = new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(5),
                Background = ThemeHelper.Brush(global::Yuyue.Reader.CustomPaperDialog.ParseHexColor(cpCap.Bg, YYPapers.Kami.Bg)),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                VerticalAlignment = VerticalAlignment.Center,
                Child = swatchBg,
            };
            var applyBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("选用") };
            applyBtn.Click += (_, _) =>
            {
                if (PaperAppearance.PickCustom(_library, cpCap, _library.GetReaderSettings(), out var updated))
                    _library.SaveReaderSettings(updated);
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderPaperLivePreview(dark);
                _ownerWindow.ShowToast($"已选用「{cpCap.Name}」");
            };
            var editBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("调整颜色") };
            editBtn.Click += async (_, _) =>
            {
                if (RootGrid.XamlRoot is not { } xr) return;
                if (await global::Yuyue.Reader.CustomPaperDialog.ShowEditorAsync(xr, _library, existing: cpCap, currentSettings: _library.GetReaderSettings()) is not null)
                {
                    BroadcastReaderSettingsWithoutSelfRefresh();
                    RenderActivePage();
                }
            };
            var dupBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("复制纸张") };
            dupBtn.Click += (_, _) =>
            {
                global::Yuyue.Reader.CustomPaperDialog.DuplicateCustomPaper(_library, cpCap);
                RenderActivePage();
            };
            var delBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("删除"), Foreground = ThemeHelper.Brush(p.Danger) };
            delBtn.Click += (_, _) =>
            {
                try { _library.Core.DeleteCustomPaper(cpCap.Id); } catch { }
                PaperAppearance.Forget(_library, cpCap.Id);
                var curRs = _library.GetReaderSettings();
                if (string.Equals(curRs.CustomPaper, cpCap.Id, StringComparison.Ordinal))
                    _library.SaveReaderSettings(curRs with { CustomPaper = null });
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderActivePage();
            };
            acts.Children.Add(swatch);
            acts.Children.Add(applyBtn);
            acts.Children.Add(editBtn);
            acts.Children.Add(dupBtn);
            acts.Children.Add(delBtn);
            string cardDesc = !string.IsNullOrEmpty(cpCap.BgImage)
                ? $"{L10n.T("背景图片")} · {cpCap.Bg}"
                : cpCap.Bg;
            PageBodyStack.Children.Add(new FluentSettingsCard(cpCap.Name, cardDesc, "book-open", acts, dark: dark));
        }

        string activeReadingFont = FontShelfService.ResolveReaderFontId(rs, activeRes.Preset);
        _readingPreviewFontId = activeReadingFont;
        _readingPreviewFontReady = _library.Fonts.IsReady(activeReadingFont);
        _fontTilesCard = WindowsFontPicker.BuildFontTilesCardHandle(
            _ownerWindow,
            _library,
            () => RootGrid.XamlRoot,
            title: "字体",
            description: "内置字体、开源字样册、本机中文字体与导入 .ttf / .otf",
            selectedId: activeReadingFont,
            dark: dark,
            onChoose: faceId =>
            {
                var cur = _library.GetReaderSettings();
                var updated = _library.Fonts.ApplyToReaderSettings(faceId, cur);
                if (updated != cur)
                {
                    _library.SaveReaderSettings(updated);
                    BroadcastReaderSettingsWithoutSelfRefresh();
                }
                if (!_library.Fonts.IsReady(faceId) && !_library.Fonts.IsDownloading(faceId) && _library.Fonts.FindPack(faceId) is { } pack)
                {
                    _ = _library.Fonts.DownloadPackAsync(pack.Id);
                    _ownerWindow.ShowToast($"正在下载开源字体：{pack.Name}…");
                }
                RefreshActiveFontCard(forcePreviewRefresh: true);
            },
            onRemoveFromRow: faceId =>
            {
                if (FontShelfService.RemoveFromFontRow(_library.Prefs, faceId))
                    _library.SavePrefs();
                var cur = _library.GetReaderSettings();
                var curRes = PaperAppearance.Resolve(_library, cur);
                if (string.Equals(FontShelfService.ResolveReaderFontId(cur, curRes.Preset), faceId, StringComparison.OrdinalIgnoreCase))
                {
                    string fb = FontShelfService.FallbackIdForKind(_library.Fonts.GetFontKind(faceId));
                    _library.SaveReaderSettings(_library.Fonts.ApplyToReaderSettings(fb, cur));
                    BroadcastReaderSettingsWithoutSelfRefresh();
                }
                RefreshActiveFontCard(forcePreviewRefresh: true);
            },
            onDeleteFont: DeleteFontAndFallback,
            onRefreshPage: () => RefreshActiveFontCard(forcePreviewRefresh: true));
        PageBodyStack.Children.Add(_fontTilesCard.Root);

        var szSlider = new Slider { Width = 180, Minimum = 12, Maximum = 32, StepFrequency = 1, Value = rs.FontSize };
        var szCard = new FluentSettingsCard("字号", $"{Math.Round(rs.FontSize)}", "sliders", szSlider, dark: dark);
        szSlider.ValueChanged += (_, args) =>
        {
            double nv = Math.Round(args.NewValue);
            _library.SaveReaderSettings(_library.GetReaderSettings() with { FontSize = nv });
            szCard.Description = $"{nv}";
            BroadcastReaderSettingsWithoutSelfRefresh();
            RenderPaperLivePreview(dark);
        };
        PageBodyStack.Children.Add(szCard);

        string fwKey = rs.FontWeight switch
        {
            < 350 => "300",
            >= 450 and < 550 => "500",
            >= 550 and < 650 => "600",
            >= 650 => "700",
            _ => "auto",
        };
        var fwSeg = YYChrome.MakeSegmentedBar(
            [("300", "细"), ("auto", "常规"), ("500", "中"), ("600", "偏粗"), ("700", "粗")],
            fwKey,
            cap =>
            {
                ushort? fw = cap switch { "300" => 300, "500" => 500, "600" => 600, "700" => 700, _ => null };
                _library.SaveReaderSettings(_library.GetReaderSettings() with { FontWeight = fw });
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderPaperLivePreview(dark);
            },
            dark,
            fontSize: 12,
            height: 32);
        PageBodyStack.Children.Add(new FluentSettingsCard("字重", "调整正文字体粗细", "sliders", fwSeg, dark: dark));

        Script? curDefault = null;
        try { curDefault = _library.Core.DefaultScript(); } catch { }
        string scriptKey = curDefault switch { Script.Simplified => "simp", Script.Traditional => "trad", _ => "orig" };
        var scriptSeg = YYChrome.MakeSegmentedBar(
            [("orig", "原样"), ("simp", "简体"), ("trad", "繁體")],
            scriptKey,
            cap =>
            {
                Script? next = cap switch { "simp" => Script.Simplified, "trad" => Script.Traditional, _ => null };
                try { _library.Core.SetDefaultScript(next); } catch { }
                App.CurrentApp.BroadcastReaderSettingsChanged();
            },
            dark,
            fontSize: 12,
            height: 32);
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "书籍的简繁",
            "已有的书和新加入的书都会按此显示，单本书可在阅读页 Aa 里单独调整",
            "a-wen",
            scriptSeg,
            dark: dark));

        var lhSlider = new Slider { Width = 180, Minimum = 1.4, Maximum = 2.6, StepFrequency = 0.1, Value = rs.LineHeight ?? 1.9 };
        var lhCard = new FluentSettingsCard("行距", $"{(rs.LineHeight ?? 1.9):0.0}", "list", lhSlider, dark: dark);
        lhSlider.ValueChanged += (_, args) =>
        {
            double nv = Math.Round(args.NewValue, 1);
            _library.SaveReaderSettings(_library.GetReaderSettings() with { LineHeight = nv });
            lhCard.Description = $"{nv:0.0}";
            BroadcastReaderSettingsWithoutSelfRefresh();
            RenderPaperLivePreview(dark);
        };
        PageBodyStack.Children.Add(lhCard);

        string bwKey = rs.Insets?.Left != null ? "" : rs.BodyWidth switch { >= 0.75 => "1.0", <= 0.25 => "0.0", _ => "0.5" };
        var bwSeg = YYChrome.MakeSegmentedBar(
            [("1.0", "窄"), ("0.5", "适中"), ("0.0", "宽")],
            bwKey,
            cap =>
            {
                double bw = cap switch { "1.0" => 1.0, "0.0" => 0.0, _ => 0.5 };
                var settings = _library.GetReaderSettings();
                _library.SaveReaderSettings(settings with
                {
                    BodyWidth = bw,
                    Insets = settings.Insets is { } edges ? edges with { Left = null, Right = null } : null,
                });
                BroadcastReaderSettingsWithoutSelfRefresh();
                RenderPaperLivePreview(dark);
            },
            dark,
            fontSize: 12,
            height: 32);
        PageBodyStack.Children.Add(new FluentSettingsCard("边距", "窄、适中或宽的页面左右留白", "sliders", bwSeg, dark: dark));

        var twoColSw = new ToggleSwitch { IsOn = _library.Prefs.TwoColumns };
        twoColSw.Toggled += (_, _) =>
        {
            _library.Prefs.TwoColumns = twoColSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
            RenderPaperLivePreview(dark);
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("宽窗口下双栏显示", "左右并排显示两页", "col-2", twoColSw, dark: dark));

        bool isDockedBar = string.Equals(_library.Prefs.ReaderBottomBarMode, "docked", StringComparison.OrdinalIgnoreCase);
        var pinBarSw = new ToggleSwitch { IsOn = _library.Prefs.ReaderFloatingBarPinned };
        pinBarSw.Toggled += (_, _) =>
        {
            _library.Prefs.ReaderFloatingBarPinned = pinBarSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        var pinBarCard = new FluentSettingsCard(
            "锁定底部胶囊",
            "开启后底部胶囊始终保持可见，不再随鼠标移开自动隐藏",
            "pin",
            pinBarSw,
            dark: dark)
        {
            Visibility = isDockedBar ? Visibility.Collapsed : Visibility.Visible,
        };
        var bottomBarSeg = YYChrome.MakeSegmentedBar(
            [("floating", "悬浮胶囊"), ("docked", "经典固定")],
            isDockedBar ? "docked" : "floating",
            v =>
            {
                _library.Prefs.ReaderBottomBarMode = v == "docked" ? "docked" : "floating";
                _library.SavePrefs();
                pinBarCard.Visibility = v == "docked" ? Visibility.Collapsed : Visibility.Visible;
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30);
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "底部控制栏",
            "悬浮胶囊在鼠标移开时自动隐藏，为正文留出更多纵向阅读空间；随时可切回经典固定底栏",
            "sliders",
            bottomBarSeg,
            dark: dark));
        PageBodyStack.Children.Add(pinBarCard);

        var showChapterMetaSw = new ToggleSwitch { IsOn = !_library.Prefs.HideChapterMeta, MinWidth = 0 };
        showChapterMetaSw.Toggled += (_, _) =>
        {
            _library.Prefs.HideChapterMeta = !showChapterMetaSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "显示章首读/听时长",
            "在章节标题下方显示预计读、听分钟数",
            "doc-lines",
            showChapterMetaSw,
            dark: dark));

        var showFooterSw = new ToggleSwitch { IsOn = !_library.Prefs.HideReaderFooter, MinWidth = 0 };
        showFooterSw.Toggled += (_, _) =>
        {
            _library.Prefs.HideReaderFooter = !showFooterSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "显示底部章节与页码",
            "在页面底部显示章节标题与阅读进度",
            "eye-slash",
            showFooterSw,
            dark: dark));

        var showHairlineSw = new ToggleSwitch { IsOn = _library.Prefs.ShowProgressHairline, MinWidth = 0 };
        showHairlineSw.Toggled += (_, _) =>
        {
            _library.Prefs.ShowProgressHairline = showHairlineSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "显示底部进度细线",
            "在页面底边显示一条极细进度线",
            "minus",
            showHairlineSw,
            dark: dark));

        var footerModeSeg = YYChrome.MakeSegmentedBar(
            [("bookPage", "页数"), ("chapterRemain", "本章"), ("bookRemain", "剩余")],
            Yuyue.Reader.ReaderFooterModeHelper.Parse(_library.Prefs.ReaderFooterMode).ToKey(),
            v =>
            {
                _library.Prefs.ReaderFooterMode = Yuyue.Reader.ReaderFooterModeHelper.Parse(v).ToKey();
                _library.SavePrefs();
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30,
            stretch: true);
        footerModeSeg.Width = 192;
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "底栏显示",
            "页面底部的阅读进度展示方式",
            "doc-lines",
            footerModeSeg,
            dark: dark));

        var chapterSummarySw = new ToggleSwitch { IsOn = _library.Prefs.ReaderChapterSummaryAtTop, MinWidth = 0 };
        chapterSummarySw.Toggled += (_, _) =>
        {
            _library.Prefs.ReaderChapterSummaryAtTop = chapterSummarySw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "章首显示摘要",
            "在每章开头显示 AI 生成的章节梗概",
            "doc-lines",
            chapterSummarySw,
            dark: dark));

        string writingKey = rs.Writing switch
        {
            WritingDirection.Horizontal => "horizontal",
            WritingDirection.Vertical => "vertical",
            _ => "auto",
        };
        var writingSeg = YYChrome.MakeSegmentedBar(
            [("auto", "跟随原书"), ("horizontal", "横排"), ("vertical", "竖排")],
            writingKey,
            v =>
            {
                WritingDirection? next = v switch
                {
                    "horizontal" => WritingDirection.Horizontal,
                    "vertical" => WritingDirection.Vertical,
                    _ => null,
                };
                _library.SaveReaderSettings(_library.GetReaderSettings() with { Writing = next });
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30,
            stretch: true);
        writingSeg.Width = 220;
        PageBodyStack.Children.Add(new FluentSettingsCard("排版方向", "竖排书自动从右向左翻页", "doc-lines", writingSeg, dark: dark));

        var modeCombo = new ComboBox { Width = 160 };
        modeCombo.Items.Add(L10n.T("左右翻页"));
        modeCombo.Items.Add(L10n.T("上下滚动"));
        modeCombo.SelectedIndex = rs.Mode == LayoutMode.Scrolled ? 1 : 0;
        modeCombo.SelectionChanged += (_, _) =>
        {
            _library.SaveReaderSettings(_library.GetReaderSettings() with { Mode = modeCombo.SelectedIndex == 1 ? LayoutMode.Scrolled : LayoutMode.Paginated });
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("翻页方式", "左右翻页更似纸书，上下滚动适合长文扫读", "col-scroll", modeCombo, dark: dark));

        var pageTurnSeg = YYChrome.MakeSegmentedBar(
            [("slide", "滑动"), ("cover", "覆盖"), ("curl", "仿真"), ("none", "无动画")],
            _library.Prefs.EffectivePageTurnStyle().Key(),
            v =>
            {
                _library.Prefs.SetPageTurnStyle(PageTurnStyleHelper.Parse(v));
                _library.SavePrefs();
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30,
            stretch: true);
        pageTurnSeg.Width = 236;
        PageBodyStack.Children.Add(new FluentSettingsCard("翻页动画", "滑动、覆盖、仿真或无动画", "sparkle", pageTurnSeg, dark: dark));

        var tapSwapSw = new ToggleSwitch { IsOn = _library.Prefs.TapTurnSwap, MinWidth = 0 };
        tapSwapSw.Toggled += (_, _) =>
        {
            _library.Prefs.TapTurnSwap = tapSwapSw.IsOn;
            _library.SavePrefs();
        };
        var tapSwapCard = new FluentSettingsCard(
            "左右点击互换",
            "点击左侧翻到下一页，适合左手阅读",
            "arrow-left-right",
            tapSwapSw,
            dark: dark)
        {
            Visibility = _library.Prefs.EffectiveTapTurnZone() != Yuyue.Reader.TapTurnZone.Vertical
                ? Visibility.Visible
                : Visibility.Collapsed,
        };

        var tapZoneSeg = YYChrome.MakeSegmentedBar(
            [("horizontal", "左右"), ("vertical", "上下"), ("both", "上下左右")],
            Yuyue.Reader.TapTurnZoneHelper.Key(_library.Prefs.EffectiveTapTurnZone()),
            v =>
            {
                var nextZone = Yuyue.Reader.TapTurnZoneHelper.Parse(v);
                _library.Prefs.SetTapTurnZone(nextZone);
                _library.SavePrefs();
                tapSwapCard.Visibility = nextZone != Yuyue.Reader.TapTurnZone.Vertical
                    ? Visibility.Visible
                    : Visibility.Collapsed;
            },
            dark,
            fontSize: 12,
            height: 30,
            stretch: true);
        tapZoneSeg.Width = 220;
        PageBodyStack.Children.Add(new FluentSettingsCard("点击翻页", "选择在页面边缘点击翻页的区域", "tap-zone", tapZoneSeg, dark: dark));
        PageBodyStack.Children.Add(tapSwapCard);

        // 翻页音效（1:1 对齐 macOS ReadingSettings：开关 + 6 内置声学预设/自定义音效网格 + 音量滑块）
        var sfxCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 12, 16, 12),
        };
        var sfxStack = new StackPanel { Spacing = 10 };
        var sfxHeader = new Grid { ColumnSpacing = 14 };
        sfxHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        sfxHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        sfxHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var sfxIcon = YYIcons.Make("speaker", 16, ThemeHelper.Brush(p.T2));
        sfxIcon.VerticalAlignment = VerticalAlignment.Center;
        sfxHeader.Children.Add(sfxIcon);

        var sfxTextStack = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        sfxTextStack.Children.Add(new TextBlock
        {
            Text = L10n.T("翻页音效"),
            FontSize = 13.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        sfxTextStack.Children.Add(new TextBlock
        {
            Text = L10n.T("左右翻页时轻声模拟翻纸声，朗读时自动静音"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        Grid.SetColumn(sfxTextStack, 1);
        sfxHeader.Children.Add(sfxTextStack);

        var sfxDivider = new Border
        {
            Height = 1,
            Background = ThemeHelper.Brush(p.Line),
            Visibility = _library.Prefs.PageTurnSound ? Visibility.Visible : Visibility.Collapsed,
        };
        var sfxPickerHost = new Border
        {
            Visibility = _library.Prefs.PageTurnSound ? Visibility.Visible : Visibility.Collapsed,
            Child = Yuyue.UI.Reader.PageTurnSoundUi.BuildSoundPicker(
                _library,
                dark,
                showSubtitle: true,
                compact: false,
                showVolume: true,
                onChanged: () => BroadcastReaderSettingsWithoutSelfRefresh(),
                getXamlRoot: () => XamlRoot),
        };

        var sfxSw = new ToggleSwitch { IsOn = _library.Prefs.PageTurnSound, MinWidth = 0 };
        sfxSw.Toggled += (_, _) =>
        {
            _library.Prefs.PageTurnSound = sfxSw.IsOn;
            _library.SavePrefs();
            var vis = sfxSw.IsOn ? Visibility.Visible : Visibility.Collapsed;
            sfxDivider.Visibility = vis;
            sfxPickerHost.Visibility = vis;
            if (sfxSw.IsOn) _library.PageTurnSounds.PreviewSelection(_library.Prefs.PageTurnSoundStyle);
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        Grid.SetColumn(sfxSw, 2);
        sfxHeader.Children.Add(sfxSw);

        sfxStack.Children.Add(sfxHeader);
        sfxStack.Children.Add(sfxDivider);
        sfxStack.Children.Add(sfxPickerHost);
        sfxCard.Child = sfxStack;
        PageBodyStack.Children.Add(sfxCard);

        // Advanced typography defaults expander
        var advExp = new FluentSettingsExpander("更多排版", "段距、首行缩进两字、两端对齐与中文标点挤压", "sliders", dark: dark);

        var paraSeg = YYChrome.MakeSegmentedBar(
            [("0", "无"), ("auto", "适中"), ("1.6", "宽")],
            rs.ParagraphSpacing switch { <= 0.1 => "0", >= 1.4 => "1.6", _ => "auto" },
            val =>
            {
                double? ps = val switch { "0" => 0.0, "1.6" => 1.6, _ => null };
                _library.SaveReaderSettings(_library.GetReaderSettings() with { ParagraphSpacing = ps });
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30);
        advExp.AddKeyValueRow("段距", "控制相邻段落之间的留白距离", paraSeg);

        var indentSeg = YYChrome.MakeSegmentedBar(
            [("auto", "跟随原书"), ("on", "缩进"), ("off", "不缩进")],
            rs.Indent is null ? "auto" : (rs.Indent.Value ? "on" : "off"),
            val =>
            {
                bool? ind = val switch { "on" => true, "off" => false, _ => null };
                _library.SaveReaderSettings(_library.GetReaderSettings() with { Indent = ind });
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30);
        advExp.AddKeyValueRow("首行缩进两字", "中文书籍通常首行缩进两字，可按个人偏好覆盖", indentSeg);

        var justSeg = YYChrome.MakeSegmentedBar(
            [("auto", "跟随原书"), ("on", "两端对齐"), ("off", "左对齐")],
            rs.Justify is null ? "auto" : (rs.Justify.Value ? "on" : "off"),
            val =>
            {
                bool? jst = val switch { "on" => true, "off" => false, _ => null };
                _library.SaveReaderSettings(_library.GetReaderSettings() with { Justify = jst });
                BroadcastReaderSettingsWithoutSelfRefresh();
            },
            dark,
            fontSize: 12,
            height: 30);
        advExp.AddKeyValueRow("两端对齐", "控制左右两端对齐或自然左对齐", justSeg);

        var compSw = new ToggleSwitch { IsOn = rs.Compress };
        compSw.Toggled += (_, _) =>
        {
            _library.SaveReaderSettings(_library.GetReaderSettings() with { Compress = compSw.IsOn });
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        advExp.AddKeyValueRow("中文标点挤压", "收紧连续标点的留白", compSw);
        PageBodyStack.Children.Add(advExp);

        // 着色规则（全局）
        int globalColorCount = 0;
        try { globalColorCount = _library.Core.ColorRules(null).Count(r => r.Enabled); } catch { }
        var colorRulesBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = YYChrome.MakeOpenContent("管理规则", dark),
        };
        colorRulesBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            await global::Yuyue.Reader.ColorRulesDialog.ShowColorRulesDialogAsync(
                xr,
                _library,
                bookId: null,
                bookTitle: null,
                onChanged: () => BroadcastReaderSettingsWithoutSelfRefresh());
            RenderActivePage();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "着色规则",
            globalColorCount > 0 ? $"已启用 {globalColorCount} 条全局着色规则（如给引号对话、书名或词句上色）" : "按符号包裹、词句或正则给正文上色，不改动原文",
            "drop.halffull",
            colorRulesBtn,
            dark: dark));

        // 替换规则（全局）
        int globalReplaceCount = 0;
        try { globalReplaceCount = _library.Core.ReplaceRules(null).Count(r => r.Enabled); } catch { }
        var replaceRulesBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Content = YYChrome.MakeOpenContent("管理规则", dark),
        };
        replaceRulesBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            await global::Yuyue.Reader.BookToolsDialogs.ShowReplaceRulesDialogAsync(
                xr,
                _library,
                bookId: null,
                bookTitle: null,
                onRulesChanged: () => BroadcastReaderSettingsWithoutSelfRefresh());
            RenderActivePage();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "替换规则",
            globalReplaceCount > 0 ? $"已启用 {globalReplaceCount} 条全局替换规则（净化文字或修正朗读读音）" : "按词句或正则净化正文，或只改朗读读音，不动原书文件",
            "filter",
            replaceRulesBtn,
            dark: dark));
    }

    private void BuildForeignPage(bool dark)
    {
        var fp = ThemeHelper.Palette(dark);
        var ftc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        PageBodyStack.Children.Add(MakeSectionHeader("查词", dark, first: true));

        var lookupSw = new ToggleSwitch { IsOn = _library.Prefs.ForeignLookup };
        lookupSw.Toggled += (_, _) => { _library.Prefs.ForeignLookup = lookupSw.IsOn; _library.SavePrefs(); BroadcastForeignPrefsWithoutSelfRefresh(); };
        PageBodyStack.Children.Add(new FluentSettingsCard("点词查词", "内置 70 万词条离线简明英汉词典（ECDICT），断网可用", "a-wen", lookupSw, dark: dark));

        var speakLookupSw = new ToggleSwitch { IsOn = _library.Prefs.ForeignSpeakOnLookup };
        speakLookupSw.Toggled += (_, _) => { _library.Prefs.ForeignSpeakOnLookup = speakLookupSw.IsOn; _library.SavePrefs(); BroadcastForeignPrefsWithoutSelfRefresh(); };
        PageBodyStack.Children.Add(new FluentSettingsCard("查词自动发音", "点击单词查词时自动朗读一遍标准读音", "wave", speakLookupSw, dark: dark));

        // 查词发音音色（跟随朗读设置 / 系统自带语音 / 指定音色，带试听）
        var enFollowInfo = ResolveBookVoiceDisplay(_library.Prefs.GetVoiceForLanguage("en"), isEnglish: true, language: "en");
        string foreignVoicePref = (_library.Prefs.ForeignVoiceId ?? "").Trim();
        var foreignVoiceMode = AudioPlayer.ClassifyForeignWordVoicePref(foreignVoicePref);
        string foreignVoiceDesc = foreignVoiceMode switch
        {
            AudioPlayer.ForeignWordVoiceMode.FollowReading =>
                $"{L10n.T("跟随朗读设置")} · {enFollowInfo.DisplayLabel}",
            AudioPlayer.ForeignWordVoiceMode.System =>
                $"{L10n.T("系统自带语音")}（{L10n.T(string.Equals(_library.Prefs.ForeignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "美音 (US)" : "英音 (UK)")}）",
            _ => AudioPlayer.FormatForeignWordVoiceLabel(_library, foreignVoicePref),
        };

        var foreignVoiceActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        bool isForeignPrev = _settingsPreviewingLang == "foreign";
        var foreignOnAccent = ThemeHelper.OnAccentFill(ftc.Fill);
        var foreignPrevInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        foreignPrevInner.Children.Add(YYIcons.Make(isForeignPrev ? "stop" : "play", 10, ThemeHelper.Brush(isForeignPrev ? foreignOnAccent : fp.T1), filled: true));
        foreignPrevInner.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.T(isForeignPrev ? "停止" : "试听"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(isForeignPrev ? foreignOnAccent : fp.T1),
            VerticalAlignment = VerticalAlignment.Center,
        }));
        var foreignPrevBtn = new Button
        {
            Style = (Style)Application.Current.Resources[isForeignPrev ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 10, 0),
            Content = foreignPrevInner,
        };
        foreignPrevBtn.Click += async (_, _) =>
        {
            if (_settingsPreviewingLang == "foreign")
            {
                _settingsPreviewSeq++;
                _settingsPreviewingLang = null;
                AudioPlayer.StopActivePreview();
                RenderActivePage();
                return;
            }
            int mySeq = ++_settingsPreviewSeq;
            _settingsPreviewingLang = "foreign";
            RenderActivePage();
            try
            {
                string wantLang = string.Equals(_library.Prefs.ForeignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "en-US" : "en-GB";
                await AudioPlayer.SpeakForeignWordAsync(
                    _library,
                    "acknowledged",
                    wantLang,
                    onError: msg => DispatcherQueue?.TryEnqueue(() => _ownerWindow.ShowToast(msg)));
            }
            catch { }
            finally
            {
                if (!_disposed && _settingsPreviewSeq == mySeq && _settingsPreviewingLang == "foreign")
                {
                    _settingsPreviewingLang = null;
                    if (_activePage == "foreign") RenderActivePage();
                }
            }
        };
        foreignVoiceActs.Children.Add(foreignPrevBtn);

        var foreignVoiceBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("换声音"),
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(foreignVoiceBtn, "yy.settings.foreignVoice");
        foreignVoiceBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            _settingsPreviewSeq++;
            _settingsPreviewingLang = null;
            AudioPlayer.StopActivePreview();

            string wantLang = string.Equals(_library.Prefs.ForeignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "en-US" : "en-GB";
            string systemAccentBadge = string.Equals(_library.Prefs.ForeignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "en-US" : "en-GB";
            var quickOptions = new List<Yuyue.UI.Reader.ReaderPaneView.VoicePickerQuickOption>
            {
                new(
                    Id: "",
                    Title: L10n.T("跟随朗读设置"),
                    Subtitle: $"{L10n.T("当前跟随")}：{enFollowInfo.DisplayLabel}",
                    Badge: L10n.T("推荐"),
                    SearchKeywords: "follow reading 推荐 默认",
                    IsSelected: foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.FollowReading,
                    PreviewAsync: () => AudioPlayer.SpeakForeignWordAsync(
                        _library,
                        "acknowledged",
                        wantLang,
                        prefOverride: "",
                        onError: msg => DispatcherQueue?.TryEnqueue(() => _ownerWindow.ShowToast(msg)))
                ),
                new(
                    Id: AudioPlayer.ForeignVoiceSystemSentinel,
                    Title: L10n.T("系统自带语音"),
                    Subtitle: L10n.T("始终使用本机系统语音朗读单词"),
                    Badge: systemAccentBadge,
                    SearchKeywords: $"system windows {systemAccentBadge} 英音 美音 uk us",
                    IsSelected: foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.System,
                    PreviewAsync: () => AudioPlayer.SpeakForeignWordAsync(
                        _library,
                        "acknowledged",
                        wantLang,
                        prefOverride: AudioPlayer.ForeignVoiceSystemSentinel,
                        onError: msg => DispatcherQueue?.TryEnqueue(() => _ownerWindow.ShowToast(msg)))
                ),
            };

            await Yuyue.UI.Reader.ReaderPaneView.ShowVoicePickerDialogAsync(
                xr,
                _library,
                L10n.T("查词发音音色"),
                foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.Explicit ? foreignVoicePref : "",
                vid =>
                {
                    string nextPref = string.IsNullOrWhiteSpace(vid)
                        ? ""
                        : (string.Equals(vid, AudioPlayer.ForeignVoiceSystemSentinel, StringComparison.OrdinalIgnoreCase)
                            ? AudioPlayer.ForeignVoiceSystemSentinel
                            : (CastScriptWorker.NormalizeVoiceId(vid) ?? vid));
                    _library.Prefs.ForeignVoiceId = nextPref;
                    _library.SavePrefs();
                    BroadcastForeignPrefsWithoutSelfRefresh();
                    RenderActivePage();
                },
                darkOverride: dark,
                languageFilter: "en",
                quickOptions: quickOptions);
        };
        foreignVoiceActs.Children.Add(foreignVoiceBtn);

        var foreignVoiceCard = new FluentSettingsCard("查词发音音色", foreignVoiceDesc, "headphones", foreignVoiceActs, dark: dark);
        L10n.Skip(foreignVoiceCard);
        PageBodyStack.Children.Add(foreignVoiceCard);

        var accentSeg = YYChrome.MakeSegmentedBar(
            [("uk", "英音 (UK)"), ("us", "美音 (US)")],
            string.Equals(_library.Prefs.ForeignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "us" : "uk",
            val =>
            {
                _library.Prefs.ForeignAccent = val;
                _library.SavePrefs();
                BroadcastForeignPrefsWithoutSelfRefresh();
                RenderActivePage();
            },
            dark,
            fontSize: 12,
            height: 30);
        PageBodyStack.Children.Add(new FluentSettingsCard("英语发音口音", "用于查词读音与生词本发声", "headphones", accentSeg, dark: dark));

        PageBodyStack.Children.Add(MakeSectionHeader("难词注释", dark));

        TextBlock? previewGlossTb = null;
        void RefreshGlossPreview()
        {
            if (previewGlossTb is null) return;
            bool showGloss = _library.Prefs.ForeignGlossEnabled && !_library.Prefs.GlossVocabOnly && _library.Prefs.GlossLevel <= 4;
            previewGlossTb.FontSize = ColorRulesDialog.GlossPreviewFontSize(_library.Prefs.GlossSize);
            var glossColor = ColorRulesDialog.ResolveGlossPreviewColor(_library.Prefs.GlossColor, dark, fp.T2);
            previewGlossTb.Foreground = ThemeHelper.Brush(glossColor);
            previewGlossTb.Opacity = showGloss ? 1.0 : 0.0;
        }

        var glossSw = new ToggleSwitch { IsOn = _library.Prefs.ForeignGlossEnabled };
        glossSw.Toggled += (_, _) =>
        {
            _library.Prefs.ForeignGlossEnabled = glossSw.IsOn;
            _library.SavePrefs();
            BroadcastForeignPrefsWithoutSelfRefresh();
            RefreshGlossPreview();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("难词行间释义", "阅读英文书时，在较难词汇上方标注简短中文词义", "translate", glossSw, dark: dark));

        var levelCombo = new ComboBox { Width = 140 };
        (byte Val, string Lbl)[] levels = [(2, "四级"), (3, "六级"), (4, "考研"), (5, "雅思"), (6, "GRE")];
        foreach (var (_, l) in levels) levelCombo.Items.Add(L10n.T(l));
        levelCombo.SelectedIndex = Math.Max(0, Array.FindIndex(levels, x => x.Val == _library.Prefs.GlossLevel));
        levelCombo.SelectionChanged += (_, _) =>
        {
            if (levelCombo.SelectedIndex >= 0)
            {
                _library.Prefs.GlossLevel = levels[levelCombo.SelectedIndex].Val;
                _library.SavePrefs();
                BroadcastForeignPrefsWithoutSelfRefresh();
                RefreshGlossPreview();
            }
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("词汇难度", "等级越高，仅标注更生僻的词", "filter", levelCombo, dark: dark));

        var glossVocabSw = new ToggleSwitch { IsOn = _library.Prefs.GlossVocabOnly };
        glossVocabSw.Toggled += (_, _) =>
        {
            _library.Prefs.GlossVocabOnly = glossVocabSw.IsOn;
            _library.SavePrefs();
            BroadcastForeignPrefsWithoutSelfRefresh();
            RefreshGlossPreview();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("仅标注生词本中的词", "减少页面干扰，只为收藏过的生词显示行间提示", "filter", glossVocabSw, dark: dark));

        // 注释大小（保留 5 档预设 + 连续比例滑块 70%–160%）
        var glossTint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var glossSizeCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(fp.Card),
            BorderBrush = ThemeHelper.Brush(fp.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 13, 16, 13),
        };
        var glossSizeRoot = new StackPanel { Spacing = 10 };
        var glossSizeTop = new Grid { ColumnSpacing = 14 };
        glossSizeTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
        glossSizeTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        glossSizeTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var glossSizeIcon = YYIcons.Make("a-wen", 17, ThemeHelper.Brush(fp.T2));
        glossSizeIcon.HorizontalAlignment = HorizontalAlignment.Center;
        glossSizeIcon.VerticalAlignment = VerticalAlignment.Center;
        glossSizeTop.Children.Add(glossSizeIcon);
        var glossSizeText = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        glossSizeText.Children.Add(new TextBlock
        {
            Text = L10n.T("注释大小"),
            FontSize = 13.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(fp.T1),
        });
        glossSizeText.Children.Add(new TextBlock
        {
            Text = L10n.T("调整单词上方释义文字的大小，跟随正文比例缩放"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(fp.T2),
            TextWrapping = TextWrapping.Wrap,
        });
        Grid.SetColumn(glossSizeText, 1);
        glossSizeTop.Children.Add(glossSizeText);

        var glossSizeRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        var glossSizeResetBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("恢复标准"),
            FontSize = 11.5,
            MinHeight = 22,
            Padding = new Thickness(4, 0, 4, 0),
            Foreground = ThemeHelper.Brush(glossTint.Accent),
            Visibility = ColorRulesDialog.GlossPercent(_library.Prefs.GlossSize) != ColorRulesDialog.DefaultGlossPercent
                ? Visibility.Visible
                : Visibility.Collapsed,
        };
        var glossSizeValueTb = L10n.Skip(new TextBlock
        {
            Text = ColorRulesDialog.GlossSizeLabel(_library.Prefs.GlossSize),
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(fp.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });
        glossSizeRight.Children.Add(glossSizeResetBtn);
        glossSizeRight.Children.Add(glossSizeValueTb);
        Grid.SetColumn(glossSizeRight, 2);
        glossSizeTop.Children.Add(glossSizeRight);
        glossSizeRoot.Children.Add(glossSizeTop);

        bool syncingGlossSize = false;
        var glossSizeSegHost = new Border();
        var glossSizeSlider = new Slider
        {
            Minimum = ColorRulesDialog.GlossPercentMin,
            Maximum = ColorRulesDialog.GlossPercentMax,
            StepFrequency = ColorRulesDialog.GlossPercentStep,
            SmallChange = ColorRulesDialog.GlossPercentStep,
            LargeChange = ColorRulesDialog.GlossPercentStep * 2,
            TickFrequency = 15,
            TickPlacement = Microsoft.UI.Xaml.Controls.Primitives.TickPlacement.BottomRight,
            IsThumbToolTipEnabled = false,
            Value = ColorRulesDialog.GlossPercent(_library.Prefs.GlossSize),
            VerticalAlignment = VerticalAlignment.Center,
        };

        void ApplyGlossSizeValue(string nextVal, bool rebuildSeg, bool updateSlider)
        {
            string norm = ColorRulesDialog.NormalizeGlossSize(nextVal);
            _library.Prefs.GlossSize = norm;
            _library.SavePrefs();
            int pct = ColorRulesDialog.GlossPercent(norm);
            glossSizeValueTb.Text = ColorRulesDialog.GlossSizeLabel(norm);
            glossSizeResetBtn.Visibility = pct != ColorRulesDialog.DefaultGlossPercent
                ? Visibility.Visible
                : Visibility.Collapsed;
            if (updateSlider)
            {
                syncingGlossSize = true;
                glossSizeSlider.Value = pct;
                syncingGlossSize = false;
            }
            if (rebuildSeg)
                glossSizeSegHost.Child = BuildGlossSizeSeg();
            BroadcastForeignPrefsWithoutSelfRefresh();
            RefreshGlossPreview();
        }

        Border BuildGlossSizeSeg() => YYChrome.MakeSegmentedBar(
            [("sm", "偏小"), ("md", "标准"), ("lg", "偏大"), ("xl", "大号"), ("xxl", "特大")],
            ColorRulesDialog.GlossPresetKey(_library.Prefs.GlossSize),
            val => ApplyGlossSizeValue(val, rebuildSeg: false, updateSlider: true),
            dark,
            fontSize: 11.5,
            height: 30,
            stretch: true);

        glossSizeSegHost.Child = BuildGlossSizeSeg();
        glossSizeRoot.Children.Add(glossSizeSegHost);

        glossSizeSlider.ValueChanged += (_, e) =>
        {
            if (syncingGlossSize) return;
            string next = ColorRulesDialog.FormatGlossStorage((int)Math.Round(e.NewValue, MidpointRounding.AwayFromZero));
            if (string.Equals(next, ColorRulesDialog.NormalizeGlossSize(_library.Prefs.GlossSize), StringComparison.Ordinal))
                return;
            ApplyGlossSizeValue(next, rebuildSeg: true, updateSlider: false);
        };
        glossSizeResetBtn.Click += (_, _) => ApplyGlossSizeValue("md", rebuildSeg: true, updateSlider: true);

        var glossSliderGrid = new Grid { ColumnSpacing = 10 };
        glossSliderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        glossSliderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        glossSliderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var glossMinLbl = new TextBlock { Text = L10n.T("小"), FontSize = 11, Foreground = ThemeHelper.Brush(fp.T3), VerticalAlignment = VerticalAlignment.Center };
        var glossMaxLbl = new TextBlock { Text = L10n.T("大"), FontSize = 11, Foreground = ThemeHelper.Brush(fp.T3), VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(glossMinLbl, 0);
        Grid.SetColumn(glossSizeSlider, 1);
        Grid.SetColumn(glossMaxLbl, 2);
        glossSliderGrid.Children.Add(glossMinLbl);
        glossSliderGrid.Children.Add(glossSizeSlider);
        glossSliderGrid.Children.Add(glossMaxLbl);
        glossSizeRoot.Children.Add(glossSliderGrid);

        glossSizeCard.Child = glossSizeRoot;
        PageBodyStack.Children.Add(glossSizeCard);

        // 注释颜色（预设色板 + 原生自定义取色器 + 自动跟随纸色）
        var glossColorCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(fp.Card),
            BorderBrush = ThemeHelper.Brush(fp.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 13, 16, 13),
        };
        var glossColorRoot = new StackPanel { Spacing = 10 };
        var glossColorTop = new Grid { ColumnSpacing = 14 };
        glossColorTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
        glossColorTop.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        glossColorTop.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var glossColorIcon = YYIcons.Make("highlighter", 17, ThemeHelper.Brush(fp.T2));
        glossColorIcon.HorizontalAlignment = HorizontalAlignment.Center;
        glossColorIcon.VerticalAlignment = VerticalAlignment.Center;
        glossColorTop.Children.Add(glossColorIcon);
        var glossColorText = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        glossColorText.Children.Add(new TextBlock
        {
            Text = L10n.T("注释颜色"),
            FontSize = 13.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(fp.T1),
        });
        glossColorText.Children.Add(new TextBlock
        {
            Text = L10n.T("自定义单词上方注释文字颜色，深色纸张自动适配亮度"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(fp.T2),
            TextWrapping = TextWrapping.Wrap,
        });
        Grid.SetColumn(glossColorText, 1);
        glossColorTop.Children.Add(glossColorText);
        var glossColorValueTb = L10n.Skip(new TextBlock
        {
            Text = ColorRulesDialog.ReadHighlightColorLabel(_library.Prefs.GlossColor),
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(fp.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(glossColorValueTb, 2);
        glossColorTop.Children.Add(glossColorValueTb);
        glossColorRoot.Children.Add(glossColorTop);

        var glossPalette = YuyueCoreMethods.ColorPalette();
        var glossSwatchHost = new Grid { Margin = new Thickness(36, 0, 0, 0) };
        void RebuildGlossSwatches()
        {
            glossSwatchHost.Children.Clear();
            glossSwatchHost.Children.Add(ColorRulesDialog.BuildColorSwatchStrip(
                glossPalette,
                string.IsNullOrWhiteSpace(_library.Prefs.GlossColor) ? null : _library.Prefs.GlossColor,
                allowAuto: true,
                dark: dark,
                tint: _library.Prefs.Tint,
                onPick: picked =>
                {
                    _library.Prefs.GlossColor = picked ?? "";
                    _library.SavePrefs();
                    glossColorValueTb.Text = ColorRulesDialog.ReadHighlightColorLabel(_library.Prefs.GlossColor);
                    BroadcastForeignPrefsWithoutSelfRefresh();
                    RebuildGlossSwatches();
                    RefreshGlossPreview();
                }));
        }
        RebuildGlossSwatches();
        glossColorRoot.Children.Add(glossSwatchHost);
        glossColorCard.Child = glossColorRoot;
        PageBodyStack.Children.Add(glossColorCard);

        // 实时预览卡片
        var previewCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(fp.Inset),
            BorderBrush = ThemeHelper.Brush(fp.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(16, 12, 16, 12),
        };
        var previewStack = new StackPanel { Spacing = 6 };
        previewStack.Children.Add(new TextBlock
        {
            Text = L10n.T("预览"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(fp.T3),
        });
        var latinSerif = new FontFamily(YYFontFamily.LatinSerif.WindowsFamily());
        var previewLines = new StackPanel { Spacing = 2 };
        previewLines.Children.Add(L10n.Skip(new TextBlock
        {
            Text = "It is a truth universally known among readers,",
            FontFamily = latinSerif,
            FontSize = 15,
            Foreground = ThemeHelper.Brush(fp.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 1,
        }));
        var previewLine = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Bottom };
        previewLine.Children.Add(L10n.Skip(new TextBlock
        {
            Text = "universally ",
            FontFamily = latinSerif,
            FontSize = 15,
            Foreground = ThemeHelper.Brush(fp.T1),
            VerticalAlignment = VerticalAlignment.Bottom,
        }));
        var glossCol = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Spacing = 1 };
        previewGlossTb = new TextBlock
        {
            Text = L10n.T("公认"),
            FontFamily = new FontFamily(UiTypography.ResolveCompanionFontFamily()),
            Language = UiTypography.ResolveCompanionLanguageTag(),
            FontSize = ColorRulesDialog.GlossPreviewFontSize(_library.Prefs.GlossSize),
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        glossCol.Children.Add(previewGlossTb);
        glossCol.Children.Add(L10n.Skip(new TextBlock
        {
            Text = "acknowledged",
            FontFamily = latinSerif,
            FontSize = 15,
            Foreground = ThemeHelper.Brush(fp.T1),
            HorizontalAlignment = HorizontalAlignment.Center,
        }));
        previewLine.Children.Add(glossCol);
        previewLine.Children.Add(L10n.Skip(new TextBlock
        {
            Text = ", that a single man in possession of a good fortune…",
            FontFamily = latinSerif,
            FontSize = 15,
            Foreground = ThemeHelper.Brush(fp.T1),
            VerticalAlignment = VerticalAlignment.Bottom,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 1,
        }));
        previewLines.Children.Add(previewLine);
        UiTypography.PreserveAll(previewLines);
        previewStack.Children.Add(previewLines);
        previewCard.Child = previewStack;
        RefreshGlossPreview();
        PageBodyStack.Children.Add(previewCard);

        PageBodyStack.Children.Add(MakeSectionHeader("生词", dark));

        var markVocabSw = new ToggleSwitch { IsOn = _library.Prefs.ForeignMarkVocab };
        markVocabSw.Toggled += (_, _) => { _library.Prefs.ForeignMarkVocab = markVocabSw.IsOn; _library.SavePrefs(); BroadcastForeignPrefsWithoutSelfRefresh(); };
        PageBodyStack.Children.Add(new FluentSettingsCard("在书中标记生词", "「在学」生词在所有书中以虚线标出，标为「已掌握」后不再标记", "bookmark", markVocabSw, dark: dark));

        PageBodyStack.Children.Add(MakeSectionHeader("MDict 词典", dark));
        var p = ThemeHelper.Palette(dark);
        var impDictBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Content = YYChrome.MakeOpenContent("选择文件", dark) };
        impDictBtn.Click += async (_, _) =>
        {
            var files = await NativePickerHelper.PickMultipleFilesAsync(_ownerWindow, [".mdx", ".css"]);
            var dictionaries = files.Where(p => System.IO.Path.GetExtension(p).Equals(".mdx", StringComparison.OrdinalIgnoreCase)).ToArray();
            var styles = files.Where(p => System.IO.Path.GetExtension(p).Equals(".css", StringComparison.OrdinalIgnoreCase)).ToArray();
            if (dictionaries.Length == 0) return;
            impDictBtn.IsEnabled = false;
            try
            {
                foreach (string path in dictionaries)
                {
                    string? css = styles.FirstOrDefault(p => string.Equals(
                        System.IO.Path.GetFileNameWithoutExtension(p), System.IO.Path.GetFileNameWithoutExtension(path), StringComparison.OrdinalIgnoreCase));
                    if (css is null && styles.Length == 1 && dictionaries.Length == 1)
                        css = styles[0];
                    await Task.Run(() => _library.ImportDictionary(path, css));
                }
                _ownerWindow.ShowToast("已导入 MDict 词典");
            }
            catch (Exception ex) { _ownerWindow.ShowToast(UserErrorFormatter.Format(ex, "导入词典失败，请确认词典文件完整后重试")); }
            finally
            {
                impDictBtn.IsEnabled = true;
                RenderActivePage();
            }
        };
        var dicts = _library.GetDictionaries();
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "导入词典（.mdx / .css）",
            dicts.Count == 0 ? "导入牛津、朗文等 .mdx 词典后优先展示完整词条" : $"已导入 {dicts.Count} 本 · 按列表顺序优先查词，可调整先后或移除",
            "char-book",
            impDictBtn,
            dark: dark));

        var expandDefinition = new ToggleSwitch { IsOn = _library.Prefs.ForeignExpandDefinition };
        expandDefinition.Toggled += (_, _) => { _library.Prefs.ForeignExpandDefinition = expandDefinition.IsOn; _library.SavePrefs(); };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "点词时展开完整释义",
            "查词命中导入词典时直接显示完整词条，可在弹窗底边拖动调高",
            "a-wen",
            expandDefinition,
            dark: dark));

        for (int di = 0; di < dicts.Count; di++)
        {
            var d = dicts[di];
            int idxCap = di;
            var dActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            if (di > 0)
            {
                var upBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↑" };
                ToolTipService.SetToolTip(upBtn, L10n.T("上移优先级"));
                upBtn.Click += (_, _) =>
                {
                    var ids = dicts.Select(x => x.Id).ToList();
                    (ids[idxCap - 1], ids[idxCap]) = (ids[idxCap], ids[idxCap - 1]);
                    _library.OrderDictionaries([.. ids]);
                    RenderActivePage();
                };
                dActs.Children.Add(upBtn);
            }
            if (di < dicts.Count - 1)
            {
                var dnBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↓" };
                ToolTipService.SetToolTip(dnBtn, L10n.T("下移优先级"));
                dnBtn.Click += (_, _) =>
                {
                    var ids = dicts.Select(x => x.Id).ToList();
                    (ids[idxCap + 1], ids[idxCap]) = (ids[idxCap], ids[idxCap + 1]);
                    _library.OrderDictionaries([.. ids]);
                    RenderActivePage();
                };
                dActs.Children.Add(dnBtn);
            }
            var enSw = new ToggleSwitch { IsOn = d.Enabled };
            enSw.Toggled += (_, _) => _library.SetDictionaryEnabled(d.Id, enSw.IsOn);
            var delBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = L10n.T("移除"),
                Foreground = ThemeHelper.Brush(p.Danger),
            };
            delBtn.Click += (_, _) => { _library.RemoveDictionary(d.Id); RenderActivePage(); };
            dActs.Children.Add(enSw);
            dActs.Children.Add(delBtn);
            PageBodyStack.Children.Add(new FluentSettingsCard(d.Title, d.Enabled ? "已启用" : "已停用", "book", dActs, dark: dark));
        }
    }

    private void BuildToolsPage(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        int trEnabled = _library.GetTranslateProviders().Count(x => x.Enabled);
        int wsEnabled = _library.GetWebSearchEngines().Count(x => x.Enabled);

        PageBodyStack.Children.Add(MakeSectionHeader("查译与检索", dark, first: true));

        var trBadge = new TextBlock
        {
            Text = L10n.IsEnglish ? $"{trEnabled} enabled" : L10n.IsTraditional ? $"已開啟 {trEnabled} 個" : $"已开启 {trEnabled} 个",
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "多引擎翻译",
            "微软、Google、bilibili 翻译与免费大模型并发互译",
            "translate",
            action: trBadge,
            onClick: () => NavigateTo("tools/translate"),
            dark: dark));

        bool wsOn = !string.Equals(_library.Prefs.WebSearchPlacement, "off", StringComparison.OrdinalIgnoreCase);
        var wsRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        var wsBadge = new TextBlock
        {
            Text = L10n.IsEnglish ? $"{wsEnabled} enabled" : L10n.IsTraditional ? $"已開啟 {wsEnabled} 個" : $"已开启 {wsEnabled} 个",
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = wsOn ? Visibility.Visible : Visibility.Collapsed,
        };
        var wsSw = new ToggleSwitch { IsOn = wsOn, MinWidth = 0, OnContent = null, OffContent = null };
        wsSw.Toggled += (_, _) =>
        {
            if (wsSw.IsOn)
            {
                var saved = _library.Prefs.WebSearchLastActivePlacement;
                _library.Prefs.WebSearchPlacement = string.Equals(saved, "drawer", StringComparison.OrdinalIgnoreCase) ? "drawer" : "rail";
            }
            else
            {
                if (!string.Equals(_library.Prefs.WebSearchPlacement, "off", StringComparison.OrdinalIgnoreCase))
                    _library.Prefs.WebSearchLastActivePlacement = _library.Prefs.WebSearchPlacement;
                _library.Prefs.WebSearchPlacement = "off";
            }
            _library.SavePrefs();
            wsBadge.Visibility = wsSw.IsOn ? Visibility.Visible : Visibility.Collapsed;
        };
        var wsSwWrap = new Border
        {
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            Padding = new Thickness(4, 2, 0, 2),
            Child = wsSw,
        };
        wsSwWrap.PointerPressed += (_, e) => e.Handled = true;
        wsRight.Children.Add(wsBadge);
        wsRight.Children.Add(wsSwWrap);
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "搜索引擎",
            "选词栏品牌圆点快捷搜索，中英文书通用",
            "search",
            action: wsRight,
            onClick: () => NavigateTo("tools/search"),
            dark: dark));

        PageBodyStack.Children.Add(MakeSectionHeader("桌面与悬浮", dark));

        // 桌面书词（导航子页入口 + 快捷开关，与多引擎翻译/搜索引擎及 macOS 工具页保持一致）
        var capSvc = global::Yuyue.UI.Shell.DesktopCaptionService.Shared;
        var capCfg = capSvc.Settings;
        var capMeta = global::Yuyue.UI.Shell.DesktopCaptionService.GetStyleMeta(capCfg.Style);
        bool capIsland = capSvc.PresentationMode == global::Yuyue.UI.Shell.CaptionPresentationMode.Island;
        string capSummary = capCfg.Enabled
            ? (capIsland ? L10n.T("顶部胶囊 · 贴顶悬浮与快捷调速") : $"{L10n.T(capMeta.Name)} · {L10n.T(capMeta.Tag)}")
            : L10n.T("自由浮卡与顶部胶囊，支持 17 款同步书词样式");
        var capSw = new ToggleSwitch { IsOn = capCfg.Enabled, MinWidth = 0, OnContent = null, OffContent = null };
        capSw.Toggled += (_, _) =>
        {
            capSvc.UpdateSettings(s => s with { Enabled = capSw.IsOn });
            if (capSw.IsOn)
            {
                if (!App.CurrentApp.IsDesktopCaptionOpen) App.CurrentApp.ShowDesktopCaption();
            }
            else
            {
                App.CurrentApp.CloseDesktopCaption();
            }
        };
        var capSwWrap = new Border
        {
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            Padding = new Thickness(4, 2, 0, 2),
            Child = capSw,
        };
        capSwWrap.PointerPressed += (_, e) => e.Handled = true;
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "桌面书词",
            capSummary,
            "text-quote",
            action: capSwWrap,
            onClick: () => NavigateTo("tools/caption"),
            dark: dark));

        PageBodyStack.Children.Add(new TextBlock
        {
            Text = L10n.T("工具引擎列表与顺序会跨设备同步；API 密钥仅保存在本机加密存储，不会同步到云端。"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(2, 4, 2, 0),
        });
    }

    private Button MakeToolsBackButton()
    {
        var backBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(2, 2, 8, 2),
            Margin = new Thickness(0, 0, 0, 4),
            Content = $"‹ {L10n.T("返回工具")}",
        };
        backBtn.Click += (_, _) => NavigateTo("tools");
        return backBtn;
    }

    private void BuildToolsSearchPage(bool dark)
    {
        PageBodyStack.Children.Add(MakeToolsBackButton());
        PageBodyStack.Children.Add(MakeSectionHeader("选词栏设置", dark, first: true));

        var wsPlaceSeg = YYChrome.MakeSegmentedBar(
            [("rail", "底栏"), ("drawer", "抽屉"), ("off", "关闭")],
            _library.Prefs.WebSearchPlacement,
            val =>
            {
                _library.Prefs.WebSearchPlacement = val;
                if (!string.Equals(val, "off", StringComparison.OrdinalIgnoreCase))
                    _library.Prefs.WebSearchLastActivePlacement = val;
                _library.SavePrefs();
            },
            dark,
            fontSize: 12,
            height: 30);
        PageBodyStack.Children.Add(new FluentSettingsCard("选词栏入口", "选中文字时显示品牌圆点快捷查词，保持原有 5 个主按钮不变", "search", wsPlaceSeg, dark: dark));

        var wsOpenSeg = YYChrome.MakeSegmentedBar(
            [("inApp", "应用内浮窗"), ("external", "外部浏览器")],
            _library.Prefs.WebSearchOpenMode,
            val => { _library.Prefs.WebSearchOpenMode = val; _library.SavePrefs(); },
            dark,
            fontSize: 12,
            height: 30);
        PageBodyStack.Children.Add(new FluentSettingsCard("打开方式", "应用内浮窗支持顶部品牌圆点一键切换搜索引擎并摘录链接", "globe", wsOpenSeg, dark: dark));

        var wsSmartSw = new ToggleSwitch { IsOn = _library.Prefs.WebSearchSmartLang };
        wsSmartSw.Toggled += (_, _) => { _library.Prefs.WebSearchSmartLang = wsSmartSw.IsOn; _library.SavePrefs(); };
        PageBodyStack.Children.Add(new FluentSettingsCard("按选词语言智能排序", "选英文优先显示词典，选中文优先显示百科与社区", "sliders", wsSmartSw, dark: dark));

        PageBodyStack.Children.Add(MakeSectionHeader("搜索引擎列表", dark));
        var wsEngines = _library.GetWebSearchEngines();
        for (int wi = 0; wi < wsEngines.Length; wi++)
        {
            var eng = wsEngines[wi];
            int idxCap = wi;
            var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            if (wsEngines.Length > 1)
            {
                var upBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↑", IsEnabled = wi > 0 };
                ToolTipService.SetToolTip(upBtn, L10n.T("上移顺序"));
                upBtn.Click += (_, _) =>
                {
                    if (idxCap <= 0) return;
                    var ids = wsEngines.Select(x => x.Id).ToList();
                    (ids[idxCap - 1], ids[idxCap]) = (ids[idxCap], ids[idxCap - 1]);
                    _library.OrderWebSearchEngines([.. ids]);
                    RenderActivePage();
                };
                var downBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↓", IsEnabled = wi < wsEngines.Length - 1 };
                ToolTipService.SetToolTip(downBtn, L10n.T("下移顺序"));
                downBtn.Click += (_, _) =>
                {
                    if (idxCap >= wsEngines.Length - 1) return;
                    var ids = wsEngines.Select(x => x.Id).ToList();
                    (ids[idxCap], ids[idxCap + 1]) = (ids[idxCap + 1], ids[idxCap]);
                    _library.OrderWebSearchEngines([.. ids]);
                    RenderActivePage();
                };
                acts.Children.Add(upBtn);
                acts.Children.Add(downBtn);
            }
            var editBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("编辑") };
            editBtn.Click += async (_, _) =>
            {
                if (XamlRoot is { } xr && await WebSearchUI.ShowEditorDialogAsync(xr, _library, eng, dark))
                    RenderActivePage();
            };
            var enSw = new ToggleSwitch { IsOn = eng.Enabled };
            enSw.Toggled += (_, _) => _library.SaveWebSearchEngine(eng with { Enabled = enSw.IsOn });
            acts.Children.Add(editBtn);
            acts.Children.Add(enSw);
            PageBodyStack.Children.Add(new FluentSettingsCard(
                eng.Name,
                $"{WebSearchUI.ScopeLabel(eng.Scope)} · {WebSearchUI.TryGetHost(eng.UrlTemplate)}",
                "search",
                acts,
                dark: dark,
                customIcon: WebSearchUI.CreateBrandOrb(eng, dark, size: 22)));
        }

        var addWsBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("添加") };
        addWsBtn.Click += async (_, _) =>
        {
            if (XamlRoot is { } xr && await WebSearchUI.ShowEditorDialogAsync(xr, _library, null, dark))
                RenderActivePage();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("添加搜索引擎", "汉典、豆瓣、韦氏词典，或自定义链接…", "plus", addWsBtn, dark: dark));
    }

    private void BuildToolsTranslatePage(bool dark)
    {
        PageBodyStack.Children.Add(MakeToolsBackButton());

        var trProviders = _library.GetTranslateProviders();
        var trHeaderRow = new Grid();
        trHeaderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        trHeaderRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        trHeaderRow.Children.Add(MakeSectionHeader("翻译引擎", dark, first: true));
        var statusBadges = new Dictionary<string, TextBlock>();
        var testAllBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 26,
            MinHeight = 26,
            VerticalAlignment = VerticalAlignment.Bottom,
            Content = L10n.T("全部检查"),
        };
        var okBrushWin = ThemeHelper.Brush(ThemeHelper.Palette(dark).Ok);
        var dangerBrushWin = ThemeHelper.Brush(ThemeHelper.Palette(dark).Danger);
        var t3BrushWin = ThemeHelper.Brush(ThemeHelper.Palette(dark).T3);
        testAllBtn.Click += async (_, _) =>
        {
            testAllBtn.IsEnabled = false;
            var tasks = trProviders.Select(async prov =>
            {
                if (statusBadges.TryGetValue(prov.Id, out var tb))
                {
                    tb.Foreground = t3BrushWin;
                    tb.Text = L10n.T("测试中…");
                }
                var res = await MultiTranslateClient.Shared.ExecuteAsync(_library.Core, prov, _library.GetTranslateCredentials(prov.Id), ["Hello world"], "en", "zh-Hans");
                if (statusBadges.TryGetValue(prov.Id, out var tbDone))
                {
                    if (res.Ok && res.Translations.Length > 0)
                    {
                        tbDone.Foreground = okBrushWin;
                        tbDone.Text = $"{res.LatencyMs} ms";
                    }
                    else
                    {
                        tbDone.Foreground = dangerBrushWin;
                        tbDone.Text = res.ErrorMessage ?? L10n.T("连接失败");
                    }
                }
            });
            await Task.WhenAll(tasks);
            testAllBtn.IsEnabled = true;
        };
        Grid.SetColumn(testAllBtn, 1);
        trHeaderRow.Children.Add(testAllBtn);
        PageBodyStack.Children.Add(trHeaderRow);

        for (int ti = 0; ti < trProviders.Length; ti++)
        {
            var prov = trProviders[ti];
            int idxCap = ti;
            var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            acts.Children.Add(TranslateUI.CreatePricingBadge(YuyueCoreMethods.TranslateProviderPricing(prov.Kind), dark, compact: false));
            var latencyLabel = new TextBlock
            {
                FontSize = 11,
                Foreground = t3BrushWin,
                VerticalAlignment = VerticalAlignment.Center,
                MaxWidth = 140,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(4, 0, 4, 0),
            };
            statusBadges[prov.Id] = latencyLabel;
            acts.Children.Add(latencyLabel);
            if (trProviders.Length > 1)
            {
                var upBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↑", IsEnabled = ti > 0 };
                ToolTipService.SetToolTip(upBtn, L10n.T("上移优先级"));
                upBtn.Click += (_, _) =>
                {
                    if (idxCap <= 0) return;
                    var ids = trProviders.Select(x => x.Id).ToList();
                    (ids[idxCap - 1], ids[idxCap]) = (ids[idxCap], ids[idxCap - 1]);
                    _library.OrderTranslateProviders([.. ids]);
                    RenderActivePage();
                };
                var downBtn = new Button { Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"], Content = "↓", IsEnabled = ti < trProviders.Length - 1 };
                ToolTipService.SetToolTip(downBtn, L10n.T("下移优先级"));
                downBtn.Click += (_, _) =>
                {
                    if (idxCap >= trProviders.Length - 1) return;
                    var ids = trProviders.Select(x => x.Id).ToList();
                    (ids[idxCap], ids[idxCap + 1]) = (ids[idxCap + 1], ids[idxCap]);
                    _library.OrderTranslateProviders([.. ids]);
                    RenderActivePage();
                };
                acts.Children.Add(upBtn);
                acts.Children.Add(downBtn);
            }
            var cfgBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("配置") };
            cfgBtn.Click += async (_, _) =>
            {
                if (XamlRoot is { } xr && await TranslateUI.ShowProviderEditorDialogAsync(xr, _library, prov, dark))
                    RenderActivePage();
            };
            var enSw = new ToggleSwitch { IsOn = prov.Enabled };
            enSw.Toggled += (_, _) => _library.SaveTranslateProvider(prov with { Enabled = enSw.IsOn });
            acts.Children.Add(cfgBtn);
            acts.Children.Add(enSw);
            PageBodyStack.Children.Add(new FluentSettingsCard(
                prov.Name,
                TranslateUI.ProviderSubtitle(_library, prov),
                "translate",
                acts,
                dark: dark,
                customIcon: TranslateUI.CreateProviderOrb(prov.Kind, dark, size: 22)));
        }

        var addTrBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("添加") };
        addTrBtn.Click += async (_, _) =>
        {
            if (XamlRoot is { } xr && await TranslateUI.ShowProviderEditorDialogAsync(xr, _library, null, dark))
                RenderActivePage();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard("添加翻译引擎", "bilibili 翻译、智谱 GLM、硅基流动、小米 MiMo、腾讯云、火山、百度、DeepL…", "plus", addTrBtn, dark: dark));

        PageBodyStack.Children.Add(MakeSectionHeader("目标语言与 AI 精翻", dark));

        var supportedLangs = YuyueCoreMethods.TranslateSupportedLanguages();
        var langPrefs = _library.GetTranslateLanguagePrefs(!L10n.IsEnglish, L10n.IsTraditional);
        var primaryLangCombo = new ComboBox { MinWidth = 148 };
        var secondaryLangCombo = new ComboBox { MinWidth = 148 };
        foreach (var lang in supportedLangs)
        {
            primaryLangCombo.Items.Add(lang.NativeName);
            secondaryLangCombo.Items.Add(lang.NativeName);
        }
        bool suppressLangPrefEvents = true;
        primaryLangCombo.SelectedIndex = Math.Max(0, Array.FindIndex(supportedLangs, x => string.Equals(x.Code, langPrefs.PrimaryTarget, StringComparison.OrdinalIgnoreCase)));
        secondaryLangCombo.SelectedIndex = Math.Max(0, Array.FindIndex(supportedLangs, x => string.Equals(x.Code, langPrefs.SecondaryTarget, StringComparison.OrdinalIgnoreCase)));
        suppressLangPrefEvents = false;
        void SaveLangPrefs()
        {
            if (suppressLangPrefEvents || supportedLangs.Length == 0) return;
            string pCode = supportedLangs[Math.Clamp(primaryLangCombo.SelectedIndex, 0, supportedLangs.Length - 1)].Code;
            string sCode = supportedLangs[Math.Clamp(secondaryLangCombo.SelectedIndex, 0, supportedLangs.Length - 1)].Code;
            var saved = _library.SetTranslateLanguagePrefs(new TranslateLanguagePrefs(pCode, sCode));
            suppressLangPrefEvents = true;
            primaryLangCombo.SelectedIndex = Math.Max(0, Array.FindIndex(supportedLangs, x => string.Equals(x.Code, saved.PrimaryTarget, StringComparison.OrdinalIgnoreCase)));
            secondaryLangCombo.SelectedIndex = Math.Max(0, Array.FindIndex(supportedLangs, x => string.Equals(x.Code, saved.SecondaryTarget, StringComparison.OrdinalIgnoreCase)));
            suppressLangPrefEvents = false;
        }
        primaryLangCombo.SelectionChanged += (_, _) => SaveLangPrefs();
        secondaryLangCombo.SelectionChanged += (_, _) => SaveLangPrefs();
        PageBodyStack.Children.Add(new FluentSettingsCard("首选目标语言", "翻译外文时的默认目标语言（自动互译）", "translate", primaryLangCombo, dark: dark));
        PageBodyStack.Children.Add(new FluentSettingsCard("第二目标语言", "选中文字已是首选语言时，自动互译为此语言", "translate", secondaryLangCombo, dark: dark));

        var aiModeSeg = YYChrome.MakeSegmentedBar(
            [("onDemand", "按需点击"), ("auto", "自动并发"), ("off", "关闭")],
            _library.Prefs.TranslateAiMode,
            val => { _library.Prefs.TranslateAiMode = val; _library.SavePrefs(); },
            dark,
            fontSize: 12,
            height: 30);
        PageBodyStack.Children.Add(new FluentSettingsCard("书伴 AI 精翻", "查词 / 划句翻译卡片中如何调用书伴大模型", "translate", aiModeSeg, dark: dark));
    }

    private void UpdateVoiceModelCards()
    {
        if (_miliCard is not null && _miliBtn is not null)
        {
            bool miliOk = _library.Mili.IsInstalled;
            bool miliDl = _library.Mili.State == MiliStateKind.Downloading;
            bool miliFail = _library.Mili.State == MiliStateKind.Failed;
            var desiredMiliStyle = (Style)Application.Current.Resources[(miliOk || miliDl) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_miliBtn.Style, desiredMiliStyle))
                _miliBtn.Style = desiredMiliStyle;

            _miliBtn.Visibility = miliOk ? Visibility.Collapsed : Visibility.Visible;
            _miliBtn.Content = miliDl
                ? $"{L10n.T("下载中")} {(int)Math.Round(_library.Mili.DownloadProgress * 100)}%"
                : miliFail
                    ? L10n.Tr("重试下载（8.5 MB）", "Retry (8.5 MB)")
                    : L10n.Tr("下载离线模型（8.5 MB）", "Download Offline Model (8.5 MB)");
            _miliBtn.IsEnabled = !miliOk && !miliDl;
            if (_miliListenBtn is not null)
                _miliListenBtn.Visibility = miliOk ? Visibility.Visible : Visibility.Collapsed;
            if (_miliCancelBtn is not null)
                _miliCancelBtn.Visibility = miliDl ? Visibility.Visible : Visibility.Collapsed;
            if (_miliRemoveBtn is not null)
                _miliRemoveBtn.Visibility = miliOk ? Visibility.Visible : Visibility.Collapsed;

            _miliCard.Description = miliOk
                ? L10n.T("已下载 · 中英双语 3 个音色 · 离线可用")
                : (miliDl || miliFail) && !string.IsNullOrWhiteSpace(_library.Mili.StatusMessage)
                    ? _library.Mili.StatusMessage
                    : L10n.T("中英双语 3 个音色（约 8.5 MB）· 含多音字与停顿模型");
        }

        if (_pokkaCard is not null && _pokkaBtn is not null)
        {
            var selTier = _library.Pokka.PreferredTier;
            bool isStd = selTier == PokkaTier.Standard;
            bool selOk = _library.Pokka.IsInstalled(selTier);
            bool anyOk = _library.Pokka.IsAnyInstalled;
            bool dlThis = _library.Pokka.IsDownloading(selTier);
            bool dlOther = _library.Pokka.State == PokkaStateKind.Downloading && !dlThis;
            bool fail = _library.Pokka.State == PokkaStateKind.Failed;
            var desiredPokkaStyle = (Style)Application.Current.Resources[(selOk || dlThis || dlOther) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_pokkaBtn.Style, desiredPokkaStyle))
                _pokkaBtn.Style = desiredPokkaStyle;

            int pokkaTotal = _library.Pokka.GetAllSpeakers(selTier).Count;
            if (pokkaTotal <= 0) pokkaTotal = isStd ? 40 : 30;
            string sizeLabel = isStd ? "497 MB" : "162 MB";
            _pokkaBtn.Visibility = selOk ? Visibility.Collapsed : Visibility.Visible;
            _pokkaBtn.Content = dlThis
                ? $"{L10n.T("下载中")} {(int)Math.Round(_library.Pokka.DownloadProgress * 100)}%"
                : dlOther
                    ? L10n.T("另一档位下载中…")
                    : fail
                        ? L10n.Tr($"重试下载（{sizeLabel}）", $"Retry ({sizeLabel})")
                        : L10n.Tr($"下载离线模型（{sizeLabel}）", $"Download Offline Model ({sizeLabel})");
            _pokkaBtn.IsEnabled = !selOk && !dlThis && !dlOther;
            if (_pokkaListenBtn is not null)
                _pokkaListenBtn.Visibility = anyOk ? Visibility.Visible : Visibility.Collapsed;
            if (_pokkaCancelBtn is not null)
                _pokkaCancelBtn.Visibility = dlThis ? Visibility.Visible : Visibility.Collapsed;
            if (_pokkaRemoveBtn is not null)
                _pokkaRemoveBtn.Visibility = selOk ? Visibility.Visible : Visibility.Collapsed;

            string computeSuffix = _library.Pokka.LastCompute == PokkaCompute.Cuda ? " · CUDA" : "";
            _pokkaCard.Description = selOk
                ? (isStd
                    ? L10n.Tr($"已就绪 · 25 语（含粤语）{pokkaTotal} 个离线音色，支持本地音色克隆{computeSuffix}", $"Ready · {pokkaTotal} offline voices across 25 languages (incl. Cantonese), with local voice cloning{computeSuffix}")
                    : L10n.Tr($"已就绪 · 15 语 {pokkaTotal} 个离线音色，支持本地音色克隆{computeSuffix}", $"Ready · {pokkaTotal} offline voices across 15 languages, with local voice cloning{computeSuffix}"))
                : (dlThis || dlOther || fail) && !string.IsNullOrWhiteSpace(_library.Pokka.StatusMessage)
                    ? _library.Pokka.StatusMessage
                    : (isStd
                        ? L10n.T("25 语 40 个离线音色（含粤语 · 约 497 MB），支持免逐字稿本地音色克隆")
                        : L10n.T("15 语 30 个离线音色（中/英/日/韩/法/德/西/俄等 · 约 162 MB），支持免逐字稿本地音色克隆"));
        }

        if (_neuTtsCard is not null && _neuTtsBtn is not null)
        {
            bool unsupported = !NeuTtsVoiceModel.RuntimeAvailable() || _library.NeuTts.State == NeuTtsStateKind.Unsupported;
            bool neuOk = _library.NeuTts.IsReadyToSpeak;
            bool neuDl = _library.NeuTts.State == NeuTtsStateKind.Downloading;
            bool neuFail = _library.NeuTts.State == NeuTtsStateKind.Failed;
            var desiredNeuStyle = (Style)Application.Current.Resources[(neuOk || neuDl || unsupported) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_neuTtsBtn.Style, desiredNeuStyle))
                _neuTtsBtn.Style = desiredNeuStyle;
            int neuTotal = Math.Max(22, _library.NeuTts.GetAllSpeakers().Count);
            _neuTtsBtn.Visibility = neuOk ? Visibility.Collapsed : Visibility.Visible;
            _neuTtsBtn.Content = unsupported
                ? L10n.T("当前环境不支持")
                : neuDl
                    ? $"{L10n.T("下载中")} {(int)Math.Round(_library.NeuTts.DownloadProgress * 100)}%"
                    : neuFail
                        ? L10n.T("重试下载（67 MB）")
                        : L10n.T("下载离线模型（67 MB）");
            _neuTtsBtn.IsEnabled = !unsupported && !neuOk && !neuDl;
            if (_neuTtsListenBtn is not null)
                _neuTtsListenBtn.Visibility = neuOk ? Visibility.Visible : Visibility.Collapsed;
            if (_neuTtsCancelBtn is not null)
                _neuTtsCancelBtn.Visibility = neuDl ? Visibility.Visible : Visibility.Collapsed;
            if (_neuTtsRemoveBtn is not null)
                _neuTtsRemoveBtn.Visibility = neuOk ? Visibility.Visible : Visibility.Collapsed;
            _neuTtsCard.Description = unsupported
                ? L10n.T("当前设备暂不支持 NeuTTS 离线语音引擎（需 x64 AVX2）")
                : neuOk
                    ? L10n.Tr($"已就绪 · 9 语 {neuTotal} 个离线音色，断网可用", $"Ready · {neuTotal} offline voices across 9 languages")
                    : (neuDl || neuFail) && !string.IsNullOrWhiteSpace(_library.NeuTts.StatusMessage)
                        ? _library.NeuTts.StatusMessage
                        : L10n.T("9 语 22 个离线音色（中/英/日/韩/法/德/西/意/葡 · 67 MB）");
        }

        if (_kokoroCard is not null && _kokoroBtn is not null)
        {
            bool kokoroOk = _library.Kokoro.IsInstalled;
            bool kokoroDl = _library.Kokoro.State == KokoroStateKind.Downloading;
            bool kokoroFail = _library.Kokoro.State == KokoroStateKind.Failed;
            var desiredKokoroStyle = (Style)Application.Current.Resources[(kokoroOk || kokoroDl) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_kokoroBtn.Style, desiredKokoroStyle))
                _kokoroBtn.Style = desiredKokoroStyle;
            var kokoroSpeakers = _library.Kokoro.GetAllSpeakers();
            int kokoroTotal = kokoroSpeakers.Count;
            int kokoroZh = kokoroSpeakers.Count(s => s.Lang.StartsWith("zh", StringComparison.OrdinalIgnoreCase));
            int kokoroEn = kokoroSpeakers.Count(s => s.Lang.StartsWith("en", StringComparison.OrdinalIgnoreCase));
            _kokoroBtn.Content = kokoroOk
                ? L10n.Tr($"已就绪（{kokoroTotal} 个离线音色）", $"Ready ({kokoroTotal} offline voices)")
                : kokoroDl
                    ? $"{L10n.T("下载中")} {(int)Math.Round(_library.Kokoro.DownloadProgress * 100)}%"
                    : kokoroFail
                        ? L10n.T("重试下载（125 MB）")
                        : L10n.T("下载离线模型（125 MB）");
            _kokoroBtn.IsEnabled = !kokoroOk && !kokoroDl;
            if (_kokoroCancelBtn is not null)
                _kokoroCancelBtn.Visibility = kokoroDl ? Visibility.Visible : Visibility.Collapsed;
            _kokoroCard.Description = kokoroOk
                ? L10n.Tr($"已就绪 · {kokoroZh} 个中文 + {kokoroEn} 个英文离线音色，断网可用", $"Ready · {kokoroZh} Chinese + {kokoroEn} English offline voices")
                : (kokoroDl || kokoroFail) && !string.IsNullOrWhiteSpace(_library.Kokoro.StatusMessage)
                    ? _library.Kokoro.StatusMessage
                    : L10n.Tr($"中英 {kokoroTotal} 个离线音色 · 免费、断网可用", $"{kokoroTotal} Chinese & English offline voices · Free, works offline");
        }

        if (_cohereCard is not null && _cohereBtn is not null)
        {
            var activeTier = Speech.CohereListener.ActiveTier(_library);
            var spec = Speech.CohereListener.SpecFor(activeTier);
            bool unsupported = !Speech.CohereListener.RuntimeAvailable() || Speech.CohereListener.State == Speech.CohereStateKind.Unsupported;
            bool cohereOk = Speech.CohereListener.IsInstalled(_library.DataDir, activeTier);
            bool cohereDl = Speech.CohereListener.IsDownloading(activeTier);
            bool cohereOtherDl = Speech.CohereListener.State == Speech.CohereStateKind.Downloading && !cohereDl;
            bool cohereFail = Speech.CohereListener.State == Speech.CohereStateKind.Failed;
            var desiredCohereStyle = (Style)Application.Current.Resources[(cohereOk || cohereDl || cohereOtherDl || unsupported) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_cohereBtn.Style, desiredCohereStyle))
                _cohereBtn.Style = desiredCohereStyle;
            string? cohereBackend = Speech.CohereListener.LastBackend;
            string sizeLabel = activeTier == Speech.AsrModelTier.Full ? "1.3 GB" : $"{spec.TotalMb} MB";
            _cohereBtn.Content = unsupported
                ? L10n.T("当前环境不支持")
                : cohereOk
                    ? (!string.IsNullOrWhiteSpace(cohereBackend) ? $"{L10n.T("已就绪")} · {cohereBackend}" : L10n.T("已就绪"))
                    : cohereDl
                        ? $"{L10n.T("下载中")} {(int)Math.Round(Speech.CohereListener.DownloadProgress * 100)}%"
                        : cohereOtherDl
                            ? L10n.T("另一档位下载中…")
                            : cohereFail
                                ? $"{L10n.T("重试下载")} ({sizeLabel})"
                                : $"{L10n.T("下载离线模型")} ({sizeLabel})";
            _cohereBtn.IsEnabled = !unsupported && !cohereOk && !cohereDl && !cohereOtherDl;
            if (_cohereCancelBtn is not null)
                _cohereCancelBtn.Visibility = cohereDl ? Visibility.Visible : Visibility.Collapsed;
            if (_cohereRemoveBtn is not null)
                _cohereRemoveBtn.Visibility = cohereOk ? Visibility.Visible : Visibility.Collapsed;
            _cohereCard.Description = unsupported
                ? "当前设备暂不支持离线语音识别引擎"
                : cohereOk
                    ? $"14 语通用离线识别模型已就绪（约 {sizeLabel}）"
                    : (cohereDl || cohereFail) && !string.IsNullOrWhiteSpace(Speech.CohereListener.StatusMessage)
                        ? Speech.CohereListener.StatusMessage
                        : $"14 语通用离线识别模型，用于播客秒出字幕、离线语音笔记、开口跟读与有声书转写（约 {sizeLabel}）";
        }

        if (_cohereVadCard is not null && _cohereVadBtn is not null)
        {
            bool unsupported = Speech.CohereListener.VadState == Speech.CohereStateKind.Unsupported;
            bool vadOk = Speech.CohereListener.IsVadInstalled(_library.DataDir);
            bool vadDl = Speech.CohereListener.VadState == Speech.CohereStateKind.Downloading;
            bool vadFail = Speech.CohereListener.VadState == Speech.CohereStateKind.Failed;
            _cohereVadBtn.Content = unsupported
                ? L10n.T("不可用")
                : vadOk
                    ? L10n.T("已开启")
                    : vadDl
                        ? $"{L10n.T("下载中")} {(int)Math.Round(Speech.CohereListener.VadDownloadProgress * 100)}%"
                        : vadFail ? L10n.T("重试 (1.2 MB)") : L10n.T("下载 (1.2 MB)");
            _cohereVadBtn.IsEnabled = !unsupported && !vadOk && !vadDl;
            if (_cohereVadRemoveBtn is not null)
                _cohereVadRemoveBtn.Visibility = vadOk ? Visibility.Visible : Visibility.Collapsed;
        }

        if (_cohereDiarizeCard is not null && _cohereDiarizeBtn is not null)
        {
            bool unsupported = Speech.CohereListener.DiarizeState == Speech.CohereStateKind.Unsupported;
            bool diarOk = Speech.CohereListener.IsDiarizeInstalled(_library.DataDir);
            bool diarDl = Speech.CohereListener.DiarizeState == Speech.CohereStateKind.Downloading;
            bool diarFail = Speech.CohereListener.DiarizeState == Speech.CohereStateKind.Failed;
            _cohereDiarizeBtn.Visibility = diarOk ? Visibility.Collapsed : Visibility.Visible;
            _cohereDiarizeBtn.Content = unsupported
                ? L10n.T("不可用")
                : diarDl
                    ? $"{L10n.T("下载中")} {(int)Math.Round(Speech.CohereListener.DiarizeDownloadProgress * 100)}%"
                    : diarFail ? L10n.T("重试 (133 MB)") : L10n.T("下载 (133 MB)");
            _cohereDiarizeBtn.IsEnabled = !unsupported && !diarDl;
            if (_cohereDiarizeSwitch is not null)
                _cohereDiarizeSwitch.Visibility = diarOk ? Visibility.Visible : Visibility.Collapsed;
            if (_cohereDiarizeRemoveBtn is not null)
                _cohereDiarizeRemoveBtn.Visibility = diarOk ? Visibility.Visible : Visibility.Collapsed;
        }

        if (_storageModelsCard is not null)
        {
            string miliStatus = _library.Mili.IsInstalled
                ? "已安装（约 8.5 MB）"
                : _library.Mili.State == MiliStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.Mili.DownloadProgress * 100)}%"
                    : "未下载";
            bool pokkaMini = _library.Pokka.IsInstalled(PokkaTier.Mini);
            bool pokkaStd = _library.Pokka.IsInstalled(PokkaTier.Standard);
            string pokkaStatus = (pokkaMini, pokkaStd) switch
            {
                (true, true) => "已安装（精简版 + 标准版，约 659 MB）",
                (false, true) => "已安装（标准版，约 497 MB）",
                (true, false) => "已安装（精简版，约 162 MB）",
                _ => _library.Pokka.State == PokkaStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.Pokka.DownloadProgress * 100)}%"
                    : "未下载",
            };
            string neuStatus = _library.NeuTts.IsInstalled
                ? "已安装（67 MB）"
                : _library.NeuTts.State == NeuTtsStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.NeuTts.DownloadProgress * 100)}%"
                    : "未下载";
            string kokoroStatus = _library.Kokoro.IsInstalled
                ? "已安装（125 MB）"
                : _library.Kokoro.State == KokoroStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.Kokoro.DownloadProgress * 100)}%"
                    : "未下载";
            long cohereInstalledBytes = Speech.CohereListener.InstalledTotalBytes(_library.DataDir);
            string cohereSizeText = cohereInstalledBytes >= 1024L * 1024L * 1024L
                ? $"{cohereInstalledBytes / (1024.0 * 1024.0 * 1024.0):0.0} GB"
                : $"{Math.Max(1, (int)Math.Round(cohereInstalledBytes / (1024.0 * 1024.0)))} MB";
            string cohereStatus = cohereInstalledBytes > 0
                ? $"已安装（{cohereSizeText}）"
                : Speech.CohereListener.State == Speech.CohereStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(Speech.CohereListener.DownloadProgress * 100)}%"
                    : "未下载";
            _storageModelsCard.Description = $"米粒离线语音：{miliStatus} · Pokka 离线语音：{pokkaStatus} · NeuTTS 离线语音：{neuStatus} · Kokoro 离线语音：{kokoroStatus} · Cohere 2.0 识别：{cohereStatus}";
        }
    }

    private string? _settingsPreviewingLang;
    private int _settingsPreviewSeq;

    private (string DisplayLabel, string? BrandId, string FallbackIcon, string EffectiveVoiceId, string? ActiveSourceKey) ResolveBookVoiceDisplay(string? prefVoiceId, bool isEnglish, string? language = null)
    {
        string raw = (prefVoiceId ?? "").Trim();
        string norm = CastScriptWorker.NormalizeVoiceId(raw) ?? raw;
        var allOpts = AudioPlayer.GetAllVoiceOptions(_library);

        if (!string.IsNullOrEmpty(norm))
        {
            var hit = allOpts.FirstOrDefault(v =>
                string.Equals(v.Id, raw, StringComparison.OrdinalIgnoreCase)
                || string.Equals(CastScriptWorker.NormalizeVoiceId(v.Id) ?? v.Id, norm, StringComparison.OrdinalIgnoreCase));
            if (hit is not null)
            {
                string? brand = hit.Kind == SpeechVoiceKind.Cloud && CloudVoiceService.TryParseFullId(hit.Id, out var cp, out _)
                    ? CloudVoiceEntry.ProviderKey(cp)
                    : null;
                string srcKey = hit.Kind == SpeechVoiceKind.Mili
                    ? "mili"
                    : hit.Kind == SpeechVoiceKind.Pokka
                        ? "pokka"
                    : hit.Kind == SpeechVoiceKind.NeuTts
                        ? "neutts"
                        : hit.Kind is SpeechVoiceKind.Kokoro or SpeechVoiceKind.BuiltinCard or SpeechVoiceKind.BookCard
                            ? "kokoro"
                            : hit.Kind == SpeechVoiceKind.ClonedCard
                                ? "cloned"
                                : brand is not null ? $"cloud.{brand}" : "system";
                string glyph = hit.Kind == SpeechVoiceKind.ClonedCard ? "mic" : (brand is not null ? "cloud" : "wave");
                return (hit.Label.TrimStart('✦', '☁', ' '), brand, glyph, hit.Id, srcKey);
            }
        }

        // Auto fallback resolution matching AudioPlayer.SetVoice("") exact priority: Pokka -> Mili -> NeuTTS -> Kokoro -> Free -> Edge -> System
        string lang = language ?? (isEnglish ? "en" : "zh-Hans");
        string normalizedLang = DevicePrefs.VoiceLanguage(lang);
        bool isEnLang = normalizedLang == "en";
        if (_library.Pokka.IsReadyToSpeak && _library.Pokka.DefaultNarrator(lang) is { } pDef)
            return ($"{L10n.T("自动")} · {pDef.Name}（Pokka 离线）", null, "wave", pDef.Id, "pokka");
        if (_library.Mili.IsReadyToSpeak && _library.Mili.DefaultNarrator(lang) is { } mDef)
            return ($"{L10n.T("自动")} · {mDef.Name}（米粒离线）", null, "wave", mDef.Id, "mili");
        if (_library.NeuTts.IsReadyToSpeak && _library.NeuTts.DefaultNarrator(lang) is { } nDef)
            return ($"{L10n.T("自动")} · {nDef.Name}（NeuTTS 离线）", null, "wave", nDef.Id, "neutts");
        if (_library.Kokoro.IsInstalled && _library.Kokoro.DefaultNarrator(lang) is { } kDef)
            return ($"{L10n.T("自动")} · {kDef.Name}（Kokoro 离线）", null, "wave", kDef.Id, "kokoro");
        if (normalizedLang is "zh" or "en")
        {
            if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Free))
            {
                bool preferUk = isEnLang && string.Equals(_library.Prefs.ForeignAccent, "uk", StringComparison.OrdinalIgnoreCase);
                string freeId = isEnLang ? (preferUk ? "en_uk" : "en_us") : "zh_baidu";
                string defFree = $"cloud.free.{freeId}";
                string fullName = CloudVoiceService.FreeBuiltinVoices
                    .FirstOrDefault(v => string.Equals(v.Id, freeId, StringComparison.OrdinalIgnoreCase)).Name;
                string defName = !string.IsNullOrEmpty(fullName) ? fullName.Split(" · ")[0] : freeId;
                return ($"{L10n.T("自动")} · {defName}（{L10n.T("百度在线语音")}）", null, "wave", defFree, "cloud.free");
            }
            if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Edge))
            {
                string defEdge = isEnLang ? "cloud.edge.en-US-AvaMultilingualNeural" : "cloud.edge.zh-CN-XiaoxiaoNeural";
                string defName = isEnLang ? "Ava · Natural Multilingual" : "晓晓 · 温暖自然女声";
                return ($"{L10n.T("自动")} · {defName}（{L10n.T("微软 Edge")}）", "edge", "cloud", defEdge, "cloud.edge");
            }
        }
        return ($"{L10n.T("自动")} · {L10n.T("系统语音")}", null, "headphones", "", "system");
    }

    private static string VoiceBookCardTitle(string langCode) => langCode switch
    {
        "zh" => "中文书",
        "en" => "英文书",
        "ja" => "日文书",
        "fr" => "法文书",
        "ko" => "韩文书",
        "de" => "德文书",
        "es" => "西班牙文书",
        "it" => "意大利文书",
        "pt" => "葡萄牙文书",
        "ru" => "俄文书",
        _ => langCode.ToUpperInvariant(),
    };

    private static readonly (string Code, string Title, string Native)[] OptionalVoiceLanguages =
    [
        ("ko", "韩文书", "한국어"),
        ("de", "德文书", "Deutsch"),
        ("es", "西班牙文书", "Español"),
        ("it", "意大利文书", "Italiano"),
        ("pt", "葡萄牙文书", "Português"),
        ("ru", "俄文书", "Русский"),
    ];

    private void BuildListeningPage(bool dark)
    {
        var pVoice = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        // 1. Default Book Voices & Speech Rate
        var defaultLangCodes = new List<string> { "zh", "en", "ja", "fr" };
        if (_library.Prefs.ExtraVoiceLanguages is { Count: > 0 })
        {
            foreach (string extra in _library.Prefs.ExtraVoiceLanguages)
            {
                string norm = DevicePrefs.VoiceLanguage(extra);
                if (!defaultLangCodes.Contains(norm, StringComparer.OrdinalIgnoreCase))
                    defaultLangCodes.Add(norm);
            }
        }
        if (_library.Prefs.VoiceIdsByLanguage is { Count: > 0 })
        {
            foreach (var kv in _library.Prefs.VoiceIdsByLanguage)
            {
                if (string.IsNullOrWhiteSpace(kv.Value)) continue;
                string norm = DevicePrefs.VoiceLanguage(kv.Key);
                if (!defaultLangCodes.Contains(norm, StringComparer.OrdinalIgnoreCase))
                    defaultLangCodes.Add(norm);
            }
        }

        var langSectionHead = new Grid { Margin = new Thickness(0, 0, 0, 2) };
        langSectionHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        langSectionHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        langSectionHead.Children.Add(MakeSectionHeader("默认声音与语速", dark, first: true));

        var remainingLangs = OptionalVoiceLanguages
            .Where(x => !defaultLangCodes.Contains(x.Code, StringComparer.OrdinalIgnoreCase))
            .ToArray();
        if (remainingLangs.Length > 0)
        {
            var addLangMenu = new MenuFlyout();
            foreach (var (code, label, native) in remainingLangs)
            {
                string cCap = code;
                var mi = new MenuFlyoutItem { Text = $"{L10n.T(label)} · {native}" };
                mi.Click += (_, _) =>
                {
                    _library.Prefs.ExtraVoiceLanguages ??= [];
                    if (!_library.Prefs.ExtraVoiceLanguages.Contains(cCap, StringComparer.OrdinalIgnoreCase))
                        _library.Prefs.ExtraVoiceLanguages.Add(cCap);
                    _library.SavePrefs();
                    RenderActivePage();
                };
                addLangMenu.Items.Add(mi);
            }
            var addLangBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                FontSize = 11.5,
                Content = L10n.T("添加语种"),
                Flyout = addLangMenu,
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(addLangBtn, 1);
            langSectionHead.Children.Add(addLangBtn);
        }
        PageBodyStack.Children.Add(langSectionHead);

        var langVoiceInfos = new List<(string Code, string Title, (string DisplayLabel, string? BrandId, string FallbackIcon, string EffectiveVoiceId, string? ActiveSourceKey) Info)>();
        foreach (string code in defaultLangCodes)
        {
            string curPref = _library.Prefs.GetVoiceForLanguage(code);
            var info = ResolveBookVoiceDisplay(curPref, isEnglish: code == "en", language: code);
            langVoiceInfos.Add((code, VoiceBookCardTitle(code), info));
        }

        FluentSettingsCard MakeDefaultBookVoiceCard(
            string cardTitle,
            string langTag,
            (string DisplayLabel, string? BrandId, string FallbackIcon, string EffectiveVoiceId, string? ActiveSourceKey) info,
            string? curPrefId,
            Action<string> onSaveVoice)
        {
            bool isPrev = _settingsPreviewingLang == langTag;

            var rowActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };

            var voiceTc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
            var voiceOnAccent = ThemeHelper.OnAccentFill(voiceTc.Fill);
            var prevInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            prevInner.Children.Add(YYIcons.Make(isPrev ? "stop" : "play", 10, ThemeHelper.Brush(isPrev ? voiceOnAccent : pVoice.T1), filled: true));
            prevInner.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.T(isPrev ? "停止" : "试听"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(isPrev ? voiceOnAccent : pVoice.T1),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            var prevBtn = new Button
            {
                Style = (Style)Application.Current.Resources[isPrev ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(10, 0, 10, 0),
                Content = prevInner,
            };
            prevBtn.Click += async (_, _) =>
            {
                if (_settingsPreviewingLang == langTag)
                {
                    _settingsPreviewSeq++;
                    _settingsPreviewingLang = null;
                    AudioPlayer.StopActivePreview();
                    RenderActivePage();
                    return;
                }
                int mySeq = ++_settingsPreviewSeq;
                _settingsPreviewingLang = langTag;
                RenderActivePage();
                try
                {
                    string sample = Yuyue.UI.Reader.ReaderPaneView.PickDailyAuditionQuote(langTag);
                    await AudioPlayer.PreviewVoiceAsync(_library, info.EffectiveVoiceId, _library.Prefs.SpeechRate, sample);
                }
                catch { }
                finally
                {
                    if (!_disposed && _settingsPreviewSeq == mySeq && _settingsPreviewingLang == langTag)
                    {
                        _settingsPreviewingLang = null;
                        if (_activePage == "listening") RenderActivePage();
                    }
                }
            };
            rowActs.Children.Add(prevBtn);

            var changeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = YYChrome.MakeOpenContent("换声音", dark),
            };
            async Task OpenPicker()
            {
                if (RootGrid.XamlRoot is not { } xr) return;
                _settingsPreviewSeq++;
                _settingsPreviewingLang = null;
                AudioPlayer.StopActivePreview();
                await Yuyue.UI.Reader.ReaderPaneView.ShowVoicePickerDialogAsync(
                    xr,
                    _library,
                    L10n.T(cardTitle),
                    curPrefId,
                    vid =>
                    {
                        onSaveVoice(CastScriptWorker.NormalizeVoiceId(vid) ?? vid);
                        _library.SavePrefs();
                        BroadcastVoiceWithoutSelfRefresh();
                        RenderActivePage();
                    },
                    darkOverride: dark,
                    languageFilter: langTag);
            }
            changeBtn.Click += async (_, _) => await OpenPicker();
            rowActs.Children.Add(changeBtn);

            return new FluentSettingsCard(
                cardTitle,
                info.DisplayLabel,
                info.FallbackIcon,
                rowActs,
                dark: dark,
                customIcon: ThemeHelper.CreateBrandLogoImage(info.BrandId, dark, 20));
        }

        foreach (var (code, cardTitle, info) in langVoiceInfos)
        {
            string cCap = code;
            PageBodyStack.Children.Add(MakeDefaultBookVoiceCard(
                cardTitle,
                cCap,
                info,
                _library.Prefs.GetVoiceForLanguage(cCap),
                vid => _library.Prefs.SetVoiceForLanguage(cCap, vid)));
        }

        // Speech Rate with Slider + Quick Speed Preset Flyout
        var rateRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var rateSlider = new Slider { Width = 160, Minimum = 0.7, Maximum = 3.0, StepFrequency = 0.05, Value = Math.Clamp(_library.Prefs.SpeechRate, 0.7, 3.0) };
        var rateMenuBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            MinWidth = 66,
            Content = $"{_library.Prefs.SpeechRate:0.##}× ▾",
        };
        var rateCard = new FluentSettingsCard("语速", "读书窗口里调的也是这一个", "sliders", rateRow, dark: dark);
        void RebuildRateMenu()
        {
            var menu = new MenuFlyout();
            var choices = new List<double> { 0.8, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0 };
            double curRate = Math.Clamp(_library.Prefs.SpeechRate, 0.7, 3.0);
            if (!choices.Any(r => Math.Abs(r - curRate) < 0.04))
            {
                choices.Add(Math.Round(curRate, 2));
                choices.Sort();
            }
            foreach (double r in choices)
            {
                double rCap = r;
                var mi = new ToggleMenuFlyoutItem
                {
                    Text = $"{rCap:0.##}×",
                    IsChecked = Math.Abs(rCap - _library.Prefs.SpeechRate) < 0.04,
                };
                mi.Click += (_, _) =>
                {
                    _library.Prefs.SpeechRate = rCap;
                    _library.SavePrefs();
                    rateSlider.Value = rCap;
                    rateMenuBtn.Content = $"{rCap:0.##}× ▾";
                    BroadcastVoiceWithoutSelfRefresh();
                    RebuildRateMenu();
                };
                menu.Items.Add(mi);
            }
            rateMenuBtn.Flyout = menu;
        }
        RebuildRateMenu();
        rateSlider.ValueChanged += (_, args) =>
        {
            double nv = Math.Round(args.NewValue, 2);
            if (Math.Abs(nv - _library.Prefs.SpeechRate) < 0.005) return;
            _library.Prefs.SpeechRate = nv;
            _library.SavePrefs();
            rateMenuBtn.Content = $"{nv:0.##}× ▾";
            BroadcastVoiceWithoutSelfRefresh();
            RebuildRateMenu();
        };
        rateRow.Children.Add(rateSlider);
        rateRow.Children.Add(rateMenuBtn);
        PageBodyStack.Children.Add(rateCard);

        // 朗读高亮（单行紧凑入口，点击弹出完整设置窗，不占声音页篇幅）
        var hlRs = _library.GetReaderSettings();
        var hlDotCol = global::Yuyue.Reader.ColorRulesDialog.ResolveReadHighlightDot(hlRs.ReadHighlightColor, hlRs.ReadHighlight, dark);
        string hlStyleLabel = global::Yuyue.Reader.ColorRulesDialog.ReadHighlightLabel(hlRs.ReadHighlight);
        string hlColorLabel = global::Yuyue.Reader.ColorRulesDialog.ReadHighlightColorLabel(hlRs.ReadHighlightColor);
        string hlSummary = $"{hlStyleLabel} · {hlColorLabel}";
        var hlRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        hlRight.Children.Add(new Border
        {
            Width = 9,
            Height = 9,
            CornerRadius = new CornerRadius(4.5),
            Background = ThemeHelper.Brush(hlDotCol),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var hlOpenBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = YYChrome.MakeOpenContent("调整", dark),
        };
        hlOpenBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            await global::Yuyue.Reader.ColorRulesDialog.ShowReadHighlightDialogAsync(
                xr,
                _library,
                onChanged: () => BroadcastReaderSettingsWithoutSelfRefresh());
            RenderActivePage();
        };
        hlRight.Children.Add(hlOpenBtn);
        PageBodyStack.Children.Add(new FluentSettingsCard("朗读高亮", hlSummary, "highlighter", hlRight, dark: dark));

        // 2. Unified Voice Sources Section (Offline Kokoro + Active Cloud/Local + Add Catalog)
        var activeSources = CloudVoiceService.AllProviders
            .Where(pr => _library.CloudVoices.IsConfigured(pr) || (CloudVoiceService.IsLocalProvider(pr) && LocalVoiceProbe.Shared.IsLive(pr)))
            .ToList();

        var voiceHeadRow = new Grid { Margin = new Thickness(2, 12, 0, 2) };
        voiceHeadRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        voiceHeadRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        voiceHeadRow.Children.Add(new TextBlock
        {
            Text = $"{L10n.T("声音来源")} ({activeSources.Count + 2})",
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(pVoice.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });

        var headRightActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        bool anyFreeHidden = !_library.CloudVoices.IsConfigured(CloudTtsProvider.Edge)
            || !_library.CloudVoices.IsConfigured(CloudTtsProvider.Free);
        if (anyFreeHidden)
        {
            var restoreFreeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("恢复在线声音"),
                FontSize = 11.5,
                MinHeight = 24,
                Padding = new Thickness(8, 0, 8, 0),
                Foreground = ThemeHelper.Brush(tc.Accent),
            };
            restoreFreeBtn.Click += (_, _) =>
            {
                _library.Secrets.Set("tts.edge.dismissed", "");
                _library.Secrets.Set("tts.free.dismissed", "");
                _library.SavePrefs();
                BroadcastVoiceWithoutSelfRefresh();
                ShowSettingsSavedToast("已恢复微软 Edge 与百度在线语音");
                RenderActivePage();
            };
            headRightActs.Children.Add(restoreFreeBtn);
        }

        var scanVoiceBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("扫描本机声音"),
            FontSize = 11.5,
            MinHeight = 24,
            Padding = new Thickness(8, 0, 8, 0),
        };
        scanVoiceBtn.Click += async (_, _) =>
        {
            scanVoiceBtn.IsEnabled = false;
            try
            {
                await LocalVoiceProbe.Shared.ScanAllAsync(_library);
                if (_disposed) return;
                int found = CloudVoiceService.AllProviders.Count(pr => CloudVoiceService.IsLocalProvider(pr) && LocalVoiceProbe.Shared.IsLive(pr));
                _ownerWindow.ShowToast(found > 0 ? $"已探测到 {found} 个本机声音来源" : "未探测到运行中的本机声音来源（支持 VoiceStudio / Voicebox / Speaches / mlx-audio）");
                RenderActivePage();
            }
            finally
            {
                scanVoiceBtn.IsEnabled = true;
            }
        };
        headRightActs.Children.Add(scanVoiceBtn);
        Grid.SetColumn(headRightActs, 1);
        voiceHeadRow.Children.Add(headRightActs);
        PageBodyStack.Children.Add(voiceHeadRow);

        string FormatUsedByBooks(string sourceKey)
        {
            var used = new List<string>();
            foreach (var (_, title, info) in langVoiceInfos)
            {
                if (info.ActiveSourceKey == sourceKey) used.Add(L10n.T(title));
            }
            return used.Count > 0 ? $" · {L10n.T("当前用于")} {string.Join(" / ", used)}" : "";
        }

        async Task OpenSourceAuditionAsync(string sourceKey, string sourceTitle)
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            await Yuyue.UI.Reader.ReaderPaneView.ShowVoicePickerDialogAsync(
                xr,
                _library,
                $"{sourceTitle} · {L10n.T("试听音色")}",
                _library.Prefs.GetVoiceForLanguage("zh"),
                vid =>
                {
                    string norm = CastScriptWorker.NormalizeVoiceId(vid) ?? vid;
                    var hit = AudioPlayer.GetAllVoiceOptions(_library).FirstOrDefault(x => string.Equals(x.Id, vid, StringComparison.OrdinalIgnoreCase));
                    string language = DevicePrefs.VoiceLanguage(hit?.Language);
                    _library.Prefs.SetVoiceForLanguage(language, norm);
                    _library.SavePrefs();
                    BroadcastVoiceWithoutSelfRefresh();
                    ShowSettingsSavedToast(language switch { "zh" => "已设为中文书默认声音", "en" => "已设为英文书默认声音", _ => "已保存" });
                    RenderActivePage();
                },
                darkOverride: dark,
                languageFilter: "all",
                initialSourceFilter: sourceKey);
        }

        // Mili (米粒) v0.3.1 ultra-compact ZH/EN bilingual offline neural voice source card
        var miliActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var miliListenBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("试听音色"),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(miliListenBtn, "yy.settings.mili.audition");
        miliListenBtn.Click += async (_, _) => await OpenSourceAuditionAsync("mili", L10n.T("米粒离线语音"));
        var miliBtn = new Button();
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(miliBtn, "yy.settings.mili.download");
        miliBtn.Click += (_, _) =>
        {
            _ = _library.Mili.DownloadAsync();
            _ownerWindow.ShowToast("正在后台下载米粒离线语音…");
            UpdateVoiceModelCards();
        };
        var miliCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(miliCancelBtn, "yy.settings.mili.cancel");
        miliCancelBtn.Click += (_, _) =>
        {
            _library.Mili.CancelDownload();
            UpdateVoiceModelCards();
        };
        var miliRemoveBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("清理"),
            Foreground = ThemeHelper.Brush(pVoice.Danger),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(miliRemoveBtn, "yy.settings.mili.remove");
        miliRemoveBtn.Click += (_, _) =>
        {
            _library.Mili.DeleteInstalledModel();
            ShowSettingsSavedToast("已移除米粒离线语音模型");
            RenderActivePage();
        };
        miliActs.Children.Add(miliListenBtn);
        miliActs.Children.Add(miliBtn);
        miliActs.Children.Add(miliCancelBtn);
        miliActs.Children.Add(miliRemoveBtn);

        var miliCard = new FluentSettingsCard(
            "米粒离线语音",
            "中英双语 3 个音色（约 8.5 MB）· 含多音字与停顿模型",
            "wave",
            miliActs,
            onClick: null,
            dark: dark);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(miliCard, "yy.settings.mili.card");

        _miliCard = miliCard;
        _miliBtn = miliBtn;
        _miliListenBtn = miliListenBtn;
        _miliCancelBtn = miliCancelBtn;
        _miliRemoveBtn = miliRemoveBtn;
        PageBodyStack.Children.Add(miliCard);

        // Pokka 1.1 offline multilingual neural voice & local voice cloning source card
        var pokkaActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var pokkaListenBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("试听音色"),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaListenBtn, "yy.settings.pokka.audition");
        pokkaListenBtn.Click += async (_, _) => await OpenSourceAuditionAsync("pokka", L10n.T("Pokka 离线语音"));
        var pokkaBtn = new Button();
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaBtn, "yy.settings.pokka.download");
        pokkaBtn.Click += (_, _) =>
        {
            _ = _library.Pokka.DownloadAsync(_library.Pokka.PreferredTier);
            _ownerWindow.ShowToast("正在后台下载 Pokka 离线语音…");
            UpdateVoiceModelCards();
        };
        var pokkaCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaCancelBtn, "yy.settings.pokka.cancel");
        pokkaCancelBtn.Click += (_, _) =>
        {
            _library.Pokka.CancelDownload();
            UpdateVoiceModelCards();
        };
        var pokkaRemoveBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("清理"),
            Foreground = ThemeHelper.Brush(pVoice.Danger),
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaRemoveBtn, "yy.settings.pokka.remove");
        pokkaRemoveBtn.Click += (_, _) =>
        {
            _library.Pokka.DeleteInstalledModel(_library.Pokka.PreferredTier);
            ShowSettingsSavedToast("已移除 Pokka 离线语音模型");
            RenderActivePage();
        };
        pokkaActs.Children.Add(pokkaListenBtn);
        pokkaActs.Children.Add(pokkaBtn);
        pokkaActs.Children.Add(pokkaCancelBtn);
        pokkaActs.Children.Add(pokkaRemoveBtn);

        var pokkaCard = new FluentSettingsCard(
            "Pokka 离线语音",
            "15 语 30 个离线音色（中/英/日/韩/法/德/西/俄等 · 约 162 MB），支持免逐字稿本地音色克隆",
            "wave",
            pokkaActs,
            onClick: null,
            dark: dark);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaCard, "yy.settings.pokka.card");

        var pokkaTierSeg = YYChrome.MakeSegmentedBar(
            [
                ("mini", "精简版（Mini · 约 162 MB · 15 语）"),
                ("standard", "标准版（约 497 MB · 25 语含粤语）"),
            ],
            PokkaVoiceModel.TierKey(_library.Pokka.PreferredTier),
            s =>
            {
                _library.Pokka.SetPreferredTier(PokkaVoiceModel.ParseTier(s));
                RenderActivePage();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(pokkaTierSeg, "yy.settings.pokka.tier");
        pokkaCard.SetBelow(pokkaTierSeg);

        _pokkaCard = pokkaCard;
        _pokkaBtn = pokkaBtn;
        _pokkaListenBtn = pokkaListenBtn;
        _pokkaCancelBtn = pokkaCancelBtn;
        _pokkaRemoveBtn = pokkaRemoveBtn;
        PageBodyStack.Children.Add(pokkaCard);

        // NeuTTS Mini 1 offline 9-language neural voice source card
        var neuTtsActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var neuTtsListenBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("试听音色"),
            Visibility = Visibility.Collapsed,
        };
        neuTtsListenBtn.Click += async (_, _) => await OpenSourceAuditionAsync("neutts", L10n.T("NeuTTS 离线语音"));
        var neuTtsBtn = new Button();
        neuTtsBtn.Click += (_, _) =>
        {
            _ = _library.NeuTts.DownloadAsync();
            _ownerWindow.ShowToast("正在后台下载 NeuTTS 离线语音…");
            UpdateVoiceModelCards();
        };
        var neuTtsCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            Visibility = Visibility.Collapsed,
        };
        neuTtsCancelBtn.Click += (_, _) =>
        {
            _library.NeuTts.CancelDownload();
            UpdateVoiceModelCards();
        };
        var neuTtsRemoveBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("清理"),
            Foreground = ThemeHelper.Brush(pVoice.Danger),
            Visibility = Visibility.Collapsed,
        };
        neuTtsRemoveBtn.Click += (_, _) =>
        {
            _library.NeuTts.DeleteInstalledModel();
            ShowSettingsSavedToast("已移除 NeuTTS 离线语音模型");
            RenderActivePage();
        };
        neuTtsActs.Children.Add(neuTtsListenBtn);
        neuTtsActs.Children.Add(neuTtsBtn);
        neuTtsActs.Children.Add(neuTtsCancelBtn);
        neuTtsActs.Children.Add(neuTtsRemoveBtn);
        var neuTtsCard = new FluentSettingsCard(
            "NeuTTS 离线语音",
            "9 语 22 个离线音色（中/英/日/韩/法/德/西/意/葡 · 67 MB）",
            "wave",
            neuTtsActs,
            onClick: _library.NeuTts.IsReadyToSpeak ? () => _ = OpenSourceAuditionAsync("neutts", L10n.T("NeuTTS 离线语音")) : null,
            dark: dark);
        _neuTtsCard = neuTtsCard;
        _neuTtsBtn = neuTtsBtn;
        _neuTtsListenBtn = neuTtsListenBtn;
        _neuTtsCancelBtn = neuTtsCancelBtn;
        _neuTtsRemoveBtn = neuTtsRemoveBtn;
        PageBodyStack.Children.Add(neuTtsCard);

        // Kokoro offline voice source card
        var kokoroActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var kokoroBtn = new Button();
        kokoroBtn.Click += (_, _) =>
        {
            _ = _library.Kokoro.DownloadAsync();
            _ownerWindow.ShowToast("正在后台下载 Kokoro 离线语音…");
            UpdateVoiceModelCards();
        };
        var kokoroCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            Visibility = Visibility.Collapsed,
        };
        kokoroCancelBtn.Click += (_, _) =>
        {
            _library.Kokoro.CancelDownload();
            UpdateVoiceModelCards();
        };
        kokoroActs.Children.Add(kokoroBtn);
        kokoroActs.Children.Add(kokoroCancelBtn);
        var kokoroCard = new FluentSettingsCard(
            "Kokoro 离线语音",
            "中英 32 个离线音色 · 免费、断网可用",
            "wave",
            kokoroActs,
            onClick: _library.Kokoro.IsInstalled ? () => _ = OpenSourceAuditionAsync("kokoro", L10n.T("Kokoro 离线语音")) : null,
            dark: dark);
        _kokoroCard = kokoroCard;
        _kokoroBtn = kokoroBtn;
        _kokoroCancelBtn = kokoroCancelBtn;
        PageBodyStack.Children.Add(kokoroCard);

        // Active Cloud & Local Voice Sources
        foreach (var prov in activeSources)
        {
            var prCap = prov;
            string pKey = CloudVoiceEntry.ProviderKey(prCap);
            string sKey = $"cloud.{pKey}";
            string pName = CloudVoiceService.ProviderDisplayName(prCap, _library.Prefs);
            bool isCfg = _library.CloudVoices.IsConfigured(prCap);
            bool isLocal = CloudVoiceService.IsLocalProvider(prCap);
            bool isFree = CloudVoiceService.IsFreeOnline(prCap);
            int voiceCnt = _library.CloudVoices.GetVoices(prCap).Count;
            string badge = CloudVoiceService.ProviderBadge(prCap) is { Length: > 0 } b ? $" · {L10n.T(b)}" : "";
            string usedSuffix = FormatUsedByBooks(sKey);
            string sub = isCfg
                ? $"{L10n.T("已就绪")} · {voiceCnt} {L10n.T("个可用音色")}{badge}{usedSuffix}"
                : $"{L10n.T("本机探测运行中")}{badge}{usedSuffix}";

            var rowActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            var listenBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = L10n.T("试听音色"),
            };
            listenBtn.Click += async (_, _) => await OpenSourceAuditionAsync(sKey, pName);
            rowActs.Children.Add(listenBtn);

            var manageBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = YYChrome.MakeOpenContent("管理", dark),
            };
            manageBtn.Click += async (_, _) => await ShowVoiceProviderConfigDialogAsync(prCap, dark);
            rowActs.Children.Add(manageBtn);

            var disconnectBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = L10n.T(isFree ? "隐藏" : "断开"),
                Foreground = ThemeHelper.Brush(pVoice.T3),
            };
            disconnectBtn.Click += (_, _) =>
            {
                DisconnectVoiceProvider(prCap);
                ShowSettingsSavedToast(isFree
                    ? $"已隐藏「{pName}」，随时可在添加列表重新开启"
                    : $"已断开「{pName}」");
                RenderActivePage();
            };
            rowActs.Children.Add(disconnectBtn);

            string fallbackIcon = isLocal ? "server" : (isFree ? "wave" : "cloud");
            PageBodyStack.Children.Add(new FluentSettingsCard(
                pName,
                sub,
                fallbackIcon,
                rowActs,
                dark: dark,
                customIcon: ThemeHelper.CreateBrandLogoImage(pKey, dark, 20)));
        }

        // Single scalable trigger card opening the searchable, grouped 3-column Voice Source Catalog
        var voiceCatalogHint = L10n.Skip(new TextBlock
        {
            Text = $"{CloudVoiceService.AllProviders.Length}",
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(pVoice.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "添加声音来源…",
            "按分类搜索微软 Edge、火山豆包、Azure、硅基流动、阿里百炼、MiniMax、OpenAI、本机与自定义接口",
            "plus",
            voiceCatalogHint,
            onClick: () => _ = ShowVoiceSourceCatalogDialogAsync(dark),
            dark: dark));

        // 3. Reference Voice Cards & Clones Section
        PageBodyStack.Children.Add(MakeSectionHeader("参考音色与克隆", dark));
        UpdateVoiceModelCards();

        var cloneBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Content = YYChrome.MakeOpenContent("克隆一个声音", dark) };
        cloneBtn.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is { } xr)
            {
                await VoiceCloneAndDramaDialogs.ShowCloneVoiceDialogAsync(_ownerWindow, xr, _library);
                RenderActivePage();
            }
        };
        var clonedCards = _library.Core.CardsCloned();
        PageBodyStack.Children.Add(new FluentSettingsCard(
            $"我的克隆 ({clonedCards.Length})",
            "录制 8 秒人声，全程本地处理",
            "mic",
            cloneBtn,
            dark: dark));

        foreach (var vc in clonedCards)
        {
            var vcCap = vc;
            var detBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Height = 28, MinHeight = 28, Content = L10n.T("管理") };
            detBtn.Click += async (_, _) =>
            {
                if (RootGrid.XamlRoot is { } xr)
                    await VoiceCloneAndDramaDialogs.ShowClonedCardDetailDialogAsync(_ownerWindow, xr, _library, vcCap.Id, () => RenderActivePage());
            };
            string cardDesc = PokkaEngineHost.HasLocalPokkaVoice(_library.DataDir, vcCap.Id)
                ? L10n.T("Pokka 本地离线音色已就绪")
                : (string.IsNullOrWhiteSpace(vcCap.Description) ? vcCap.Lang : vcCap.Description);
            PageBodyStack.Children.Add(new FluentSettingsCard(vcCap.Name, cardDesc, "wave", detBtn, dark: dark));
        }

        // 3.5 Offline ASR (Cohere Transcribe 2.0 Nano/Full + Silero VAD + Sortformer Diarize)
        var curTier = Speech.CohereListener.ActiveTier(_library);
        Speech.CohereListener.RefreshState(_library.DataDir, curTier);
        PageBodyStack.Children.Add(MakeSectionHeader("离线语音识别", dark));

        if (Speech.CohereListener.RuntimeAvailable() && Speech.CohereListener.FullTierSupported)
        {
            string curTierKey = curTier == Speech.AsrModelTier.Full ? "full" : "nano";
            var asrTierSeg = YYChrome.MakeSegmentedBar(
                [("nano", "轻量 Nano (319 MB)"), ("full", "高清 2.0 Full (1.3 GB)")],
                curTierKey,
                s =>
                {
                    _library.Prefs.AsrModelTier = s;
                    _library.SavePrefs();
                    Speech.CohereListener.RefreshState(_library.DataDir, Speech.CohereListener.ActiveTier(_library));
                    RenderActivePage();
                },
                dark,
                fontSize: 11.5,
                height: 28);
            PageBodyStack.Children.Add(new FluentSettingsCard(
                "识别模型档位",
                curTier == Speech.AsrModelTier.Full
                    ? "2B 旗舰模型：中英混讲与外语精听误差降低过半，建议 ≥ 8 GB 内存设备使用"
                    : "450M 轻量模型：启动快、占内存少，适合日常播客与有声书",
                "sliders",
                asrTierSeg,
                dark: dark));
        }

        var cleanModeSw = new ToggleSwitch { IsOn = _library.Prefs.AsrCleanMode };
        cleanModeSw.Toggled += (_, _) =>
        {
            _library.Prefs.AsrCleanMode = cleanModeSw.IsOn;
            _library.SavePrefs();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "去除语气词与重复（纯净转写）",
            "关闭后按逐字原声保留“嗯、啊”与口吃重复；声音克隆与开口跟读始终逐字原样",
            "sliders",
            cleanModeSw,
            dark: dark));

        var cohereActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        _cohereBtn = new Button { Height = 28, MinHeight = 28 };
        _cohereBtn.Click += (_, _) =>
        {
            _ = Speech.CohereListener.DownloadAsync(_library.DataDir, Speech.CohereListener.ActiveTier(_library));
        };
        _cohereCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("取消"),
        };
        _cohereCancelBtn.Click += (_, _) => Speech.CohereListener.CancelDownload();
        _cohereRemoveBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = L10n.T("清理"),
            Foreground = ThemeHelper.Brush(pVoice.Danger),
        };
        _cohereRemoveBtn.Click += (_, _) =>
        {
            Speech.CohereListener.DeleteModel(_library.DataDir, Speech.CohereListener.ActiveTier(_library));
            RenderActivePage();
        };
        cohereActs.Children.Add(_cohereBtn);
        cohereActs.Children.Add(_cohereCancelBtn);
        cohereActs.Children.Add(_cohereRemoveBtn);
        _cohereCard = new FluentSettingsCard(
            curTier == Speech.AsrModelTier.Full ? "Cohere Transcribe 2.0 Full" : "Cohere Transcribe 2.0 Nano",
            "",
            "waveform",
            cohereActs,
            dark: dark);
        PageBodyStack.Children.Add(_cohereCard);

        if (Speech.CohereListener.RuntimeAvailable())
        {
            var vadActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            _cohereVadBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
            };
            _cohereVadBtn.Click += (_, _) => _ = Speech.CohereListener.DownloadVadAsync(_library.DataDir);
            _cohereVadRemoveBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = L10n.T("清理"),
                Foreground = ThemeHelper.Brush(pVoice.Danger),
            };
            _cohereVadRemoveBtn.Click += (_, _) =>
            {
                Speech.CohereListener.DeleteVad(_library.DataDir);
                RenderActivePage();
            };
            vadActs.Children.Add(_cohereVadBtn);
            vadActs.Children.Add(_cohereVadRemoveBtn);
            _cohereVadCard = new FluentSettingsCard(
                "神经静音降噪（Silero VAD · 1.2 MB）",
                "精准剔除播客片头音乐与背景噪音，减少静音误识别",
                "waveform",
                vadActs,
                dark: dark);
            PageBodyStack.Children.Add(_cohereVadCard);

            var diarActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            _cohereDiarizeSwitch = new ToggleSwitch { IsOn = _library.Prefs.AsrDiarizeEnabled };
            _cohereDiarizeSwitch.Toggled += (_, _) =>
            {
                _library.Prefs.AsrDiarizeEnabled = _cohereDiarizeSwitch.IsOn;
                _library.SavePrefs();
            };
            _cohereDiarizeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
            };
            _cohereDiarizeBtn.Click += (_, _) => _ = Speech.CohereListener.DownloadDiarizeAsync(_library.DataDir);
            _cohereDiarizeRemoveBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Content = L10n.T("清理"),
                Foreground = ThemeHelper.Brush(pVoice.Danger),
            };
            _cohereDiarizeRemoveBtn.Click += (_, _) =>
            {
                Speech.CohereListener.DeleteDiarize(_library.DataDir);
                RenderActivePage();
            };
            diarActs.Children.Add(_cohereDiarizeSwitch);
            diarActs.Children.Add(_cohereDiarizeBtn);
            diarActs.Children.Add(_cohereDiarizeRemoveBtn);
            _cohereDiarizeCard = new FluentSettingsCard(
                "播客多人说话人分离（Sortformer · 133 MB）",
                "自动区分访谈播客中的最多 4 位主播/嘉宾并标注说话人",
                "people",
                diarActs,
                dark: dark);
            PageBodyStack.Children.Add(_cohereDiarizeCard);
        }

        UpdateVoiceModelCards();

        // 4. Cloud TTS Daily Budget Cap
        PageBodyStack.Children.Add(MakeSectionHeader("云端用量保护", dark));
        var ttsCapSeg = YYChrome.MakeSegmentedBar(
            [("0", "不限"), ("20000", "2 万字"), ("50000", "5 万字"), ("100000", "10 万字")],
            _library.Prefs.AiDailyTtsCharCap.ToString(),
            s =>
            {
                _library.Prefs.AiDailyTtsCharCap = long.TryParse(s, out long v) ? v : 0;
                _library.SavePrefs();
                RenderActivePage();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "每日云端语音字数上限",
            "达到后自动暂停付费云端 TTS 后台预合成，避免意外超额扣费",
            "sliders",
            ttsCapSeg,
            dark: dark));
    }

    private async Task ShowVoiceProviderConfigDialogAsync(CloudTtsProvider prov, bool dark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var p = ThemeHelper.Palette(dark);
        ContentDialog? dlgRef = null;

        string pKey = CloudVoiceEntry.ProviderKey(prov);
        string title = CloudVoiceService.ProviderDisplayName(prov, _library.Prefs);
        bool isLocal = CloudVoiceService.IsLocalProvider(prov);
        bool isFree = CloudVoiceService.IsFreeOnline(prov);

        var body = new StackPanel { Spacing = 10, Padding = new Thickness(20, 16, 20, 16) };
        body.Children.Add(YYChrome.MakeDialogHeader(title, CloudVoiceService.ProviderHelp(prov), () => dlgRef?.Hide(), dark, leading: ThemeHelper.CreateBrandLogoImage(pKey, dark, 20), titleSize: 16));

        TextBox? customNameBox = null, urlBox = null, mdlBox = null, appBox = null, regionBox = null;
        ComboBox? fishModelCombo = null;
        PasswordBox? keyBox = null;

        if (!isFree)
        {
            if (isLocal)
            {
                if (prov == CloudTtsProvider.Local)
                {
                    body.Children.Add(new TextBlock { Text = L10n.T("显示名称"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                    customNameBox = new TextBox
                    {
                        Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                        Text = _library.Prefs.CloudVoiceCustomNames.TryGetValue("local", out var cn) ? cn : "",
                        PlaceholderText = L10n.T("例如：家里的 Kokoro"),
                    };
                    body.Children.Add(customNameBox);
                }
                body.Children.Add(new TextBlock { Text = L10n.T("服务地址 (OpenAI /v1 或 Fish /v1/tts)"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                urlBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    Text = _library.CloudVoices.GetSavedUrl(prov),
                    PlaceholderText = CloudVoiceService.DefaultLocalUrl(prov),
                };
                body.Children.Add(urlBox);

                body.Children.Add(new TextBlock { Text = L10n.T("模型名"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                mdlBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    Text = _library.CloudVoices.GetSavedModel(prov),
                    PlaceholderText = CloudVoiceService.IsFishTtsEndpoint(urlBox.Text) ? CloudVoiceService.DefaultFishModel : CloudVoiceService.DefaultLocalModel(prov),
                };
                urlBox.TextChanged += (_, _) =>
                {
                    mdlBox.PlaceholderText = CloudVoiceService.IsFishTtsEndpoint(urlBox.Text)
                        ? CloudVoiceService.DefaultFishModel
                        : CloudVoiceService.DefaultLocalModel(prov);
                };
                body.Children.Add(mdlBox);
            }

            if (prov == CloudTtsProvider.Volcengine)
            {
                body.Children.Add(new TextBlock { Text = L10n.T("火山引擎 AppID"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                appBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    Text = _library.Secrets.Get("tts.volcengine.appid") ?? "",
                    PlaceholderText = L10n.T("填写应用 AppID…"),
                };
                body.Children.Add(appBox);
            }

            if (prov == CloudTtsProvider.Fish)
            {
                body.Children.Add(new TextBlock { Text = L10n.T("TTS 模型（可下拉选择或直接输入最新模型 ID）"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                fishModelCombo = new ComboBox
                {
                    IsEditable = true,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    PlaceholderText = CloudVoiceService.DefaultFishModel,
                };
                foreach (string m in _library.CloudVoices.GetAvailableFishModels(CloudTtsProvider.Fish))
                    fishModelCombo.Items.Add(m);
                fishModelCombo.Text = _library.CloudVoices.ResolveFishTtsModel(CloudTtsProvider.Fish);
                body.Children.Add(fishModelCombo);
            }

            if (prov == CloudTtsProvider.Azure)
            {
                body.Children.Add(new TextBlock { Text = L10n.T("Azure 服务区域 (Region)"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
                regionBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    Text = _library.Prefs.CloudVoiceAzureRegion,
                    PlaceholderText = "eastasia / eastus",
                };
                body.Children.Add(regionBox);
            }

            body.Children.Add(new TextBlock
            {
                Text = L10n.T(isLocal ? "API 密钥（局域网可选，本机可留空）" : (prov == CloudTtsProvider.Volcengine ? "访问令牌（本机加密保存）" : "API 密钥（本机加密保存）")),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T2),
            });
            keyBox = new PasswordBox
            {
                Style = (Style)Application.Current.Resources["YYCompactPasswordBoxStyle"],
                Password = _library.CloudVoices.GetApiKey(prov),
                PlaceholderText = CloudVoiceService.ProviderKeyHint(prov),
            };
            body.Children.Add(keyBox);

            if (!isLocal && string.IsNullOrEmpty(keyBox.Password) && _library.CloudVoices.GetCompanionSharedKey(prov) is { Length: > 0 } sharedKey)
            {
                var reuseBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Content = L10n.T("一键复用「书伴」的同厂 API 密钥"),
                };
                reuseBtn.Click += (_, _) => { keyBox.Password = sharedKey; };
                body.Children.Add(reuseBtn);
            }
        }

        var statusTb = new TextBlock { FontSize = 12, Foreground = ThemeHelper.Brush(p.T2), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        body.Children.Add(statusTb);

        void PersistFields()
        {
            if (prov == CloudTtsProvider.Edge) _library.Secrets.Set("tts.edge.dismissed", "");
            if (prov == CloudTtsProvider.Free) _library.Secrets.Set("tts.free.dismissed", "");
            if (customNameBox is not null) _library.Prefs.CloudVoiceCustomNames["local"] = (customNameBox.Text ?? "").Trim();
            if (urlBox is not null) _library.Prefs.CloudVoiceBaseUrls[pKey] = (urlBox.Text ?? "").Trim();
            if (mdlBox is not null)
            {
                string rawModel = (mdlBox.Text ?? "").Trim();
                if (urlBox is not null && CloudVoiceService.IsFishTtsEndpoint(urlBox.Text) &&
                    (string.IsNullOrEmpty(rawModel) || string.Equals(rawModel, "kokoro", StringComparison.OrdinalIgnoreCase)))
                    _library.Prefs.CloudVoiceModels.Remove(pKey);
                else
                    _library.Prefs.CloudVoiceModels[pKey] = rawModel;
            }
            if (fishModelCombo is not null)
                _library.Prefs.CloudVoiceModels[pKey] = CloudVoiceService.NormalizeFishTtsModel(fishModelCombo.Text);
            if (appBox is not null) _library.Secrets.Set("tts.volcengine.appid", (appBox.Text ?? "").Trim());
            if (regionBox is not null) _library.Prefs.CloudVoiceAzureRegion = (regionBox.Text ?? "").Trim();
            if (keyBox is not null) _library.CloudVoices.SetApiKey(prov, (keyBox.Password ?? "").Trim());
            _library.Prefs.CloudVoiceEnabled.Add(pKey);
            _library.Prefs.CloudVoiceDismissed.Remove(pKey);
            _library.SavePrefs();
        }

        // Fish Audio pagination + custom reference_id management (supports both Fish Audio and custom /v1/tts endpoints)
        bool IsCurrentFishTarget() =>
            prov == CloudTtsProvider.Fish ||
            (isLocal && CloudVoiceService.IsFishTtsEndpoint(urlBox?.Text ?? _library.CloudVoices.GetSavedUrl(prov)));

        var fishPanel = new StackPanel
        {
            Spacing = 8,
            Visibility = IsCurrentFishTarget() ? Visibility.Visible : Visibility.Collapsed,
        };
        var loadMoreFishBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 32,
            Visibility = Visibility.Collapsed,
        };
        var fishCustomListHost = new StackPanel { Spacing = 4 };
        var fishRefStatusTb = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
        };

        void RefreshFishExtrasUi()
        {
            bool showFish = IsCurrentFishTarget();
            fishPanel.Visibility = showFish ? Visibility.Visible : Visibility.Collapsed;
            if (!showFish) return;

            var meta = _library.CloudVoices.GetFishCatalogMeta(prov);
            int loadedCount = _library.CloudVoices.GetVoices(prov).Count;
            if (meta.HasMore)
            {
                loadMoreFishBtn.Content = meta.Total > 0
                    ? L10n.T($"加载更多社区音色（已加载 {loadedCount} / {meta.Total}）")
                    : L10n.T($"加载更多社区音色（第 {meta.PageNumber + 1} 页）");
                loadMoreFishBtn.Visibility = Visibility.Visible;
            }
            else
            {
                loadMoreFishBtn.Visibility = Visibility.Collapsed;
            }

            fishCustomListHost.Children.Clear();
            foreach (var cv in _library.CloudVoices.GetCustomFishVoices(prov))
            {
                var cvCap = cv;
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var infoStack = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                infoStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = cvCap.Name,
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                infoStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = cvCap.Id,
                    FontSize = 10.5,
                    FontFamily = new FontFamily("Consolas"),
                    Foreground = ThemeHelper.Brush(p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
                Grid.SetColumn(infoStack, 0);
                row.Children.Add(infoStack);

                var removeBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(6, 0, 6, 0),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Content = L10n.T("移除"),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                removeBtn.Click += (_, _) =>
                {
                    _library.CloudVoices.RemoveCustomFishVoice(prov, cvCap.Id);
                    BroadcastVoiceWithoutSelfRefresh();
                    RefreshFishExtrasUi();
                };
                Grid.SetColumn(removeBtn, 1);
                row.Children.Add(removeBtn);

                fishCustomListHost.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(8, 5, 6, 5),
                    Child = row,
                });
            }
        }

        loadMoreFishBtn.Click += async (_, _) =>
        {
            PersistFields();
            loadMoreFishBtn.IsEnabled = false;
            statusTb.Text = L10n.T("正在加载下一页社区音色…");
            statusTb.Foreground = ThemeHelper.Brush(p.T2);
            statusTb.Visibility = Visibility.Visible;
            try
            {
                var (ok, added, totalLoaded, _, err) = await _library.CloudVoices.LoadMoreFishVoicesAsync(prov);
                if (_disposed) return;
                if (ok)
                {
                    statusTb.Text = L10n.T($"新增 {added} 个社区音色，当前共 {totalLoaded} 个");
                    statusTb.Foreground = ThemeHelper.Brush(p.T1);
                    BroadcastVoiceWithoutSelfRefresh();
                }
                else
                {
                    statusTb.Text = $"{L10n.T("加载失败：")}{err}";
                    statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
                RefreshFishExtrasUi();
            }
            catch (Exception ex)
            {
                if (!_disposed)
                {
                    statusTb.Text = $"{L10n.T("加载失败：")}{UserErrorFormatter.Format(ex, "加载社区音色失败，请检查网络后重试")}";
                    statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            finally
            {
                loadMoreFishBtn.IsEnabled = true;
            }
        };
        fishPanel.Children.Add(loadMoreFishBtn);

        fishPanel.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(0, 2, 0, 2) });
        fishPanel.Children.Add(new TextBlock
        {
            Text = L10n.T("自定义音色（音色 ID）"),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
        });

        var refInputGrid = new Grid { ColumnSpacing = 6 };
        refInputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        refInputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var fishRefBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("粘贴音色 ID 或 fish.audio 音色链接"),
        };
        var fishRefNameBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("音色名称（可选，留空自动获取）"),
        };
        var addRefBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(12, 0, 12, 0),
            Content = L10n.T("添加"),
        };
        addRefBtn.Click += async (_, _) =>
        {
            string rawRef = (fishRefBox.Text ?? "").Trim();
            if (string.IsNullOrEmpty(rawRef)) return;
            PersistFields();
            addRefBtn.IsEnabled = false;
            fishRefStatusTb.Text = L10n.T("正在识别并添加自定义音色…");
            fishRefStatusTb.Foreground = ThemeHelper.Brush(p.T2);
            fishRefStatusTb.Visibility = Visibility.Visible;
            try
            {
                var (ok, voice, err) = await _library.CloudVoices.AddCustomFishVoiceAsync(prov, rawRef, fishRefNameBox.Text);
                if (_disposed) return;
                if (ok && voice is not null)
                {
                    fishRefBox.Text = "";
                    fishRefNameBox.Text = "";
                    fishRefStatusTb.Text = L10n.T($"已添加「{voice.Name}」");
                    fishRefStatusTb.Foreground = ThemeHelper.Brush(p.Ok);
                    BroadcastVoiceWithoutSelfRefresh();
                    RefreshFishExtrasUi();
                }
                else
                {
                    fishRefStatusTb.Text = err;
                    fishRefStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            catch (Exception ex)
            {
                if (!_disposed)
                {
                    fishRefStatusTb.Text = UserErrorFormatter.Format(ex, "添加自定义音色失败，请检查音色 ID 或网络后重试");
                    fishRefStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            finally
            {
                addRefBtn.IsEnabled = true;
            }
        };
        Grid.SetColumn(fishRefBox, 0);
        Grid.SetColumn(addRefBtn, 1);
        refInputGrid.Children.Add(fishRefBox);
        refInputGrid.Children.Add(addRefBtn);
        fishPanel.Children.Add(refInputGrid);
        fishPanel.Children.Add(fishRefNameBox);
        fishPanel.Children.Add(fishRefStatusTb);
        fishPanel.Children.Add(new ScrollViewer
        {
            MaxHeight = 132,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = fishCustomListHost,
        });
        fishPanel.Children.Add(new TextBlock
        {
            Text = L10n.T("从 fish.audio 复制音色 ID 或详情页链接粘贴即可；刷新列表不会清除已添加的自定义音色。"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });

        if (urlBox is not null)
            urlBox.TextChanged += (_, _) => RefreshFishExtrasUi();
        RefreshFishExtrasUi();
        body.Children.Add(fishPanel);

        // Tier 1 (Local/Custom OpenAI-compatible) & Tier 2 (Paid JSON Cloud): Quiet Custom Voices, Voice Preferences & Advanced Request Params (#205)
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        bool isCloudCustomAdv = CloudVoiceService.SupportsCloudCustomAndAdvanced(prov);
        bool showCustomAndAdv = isLocal || isCloudCustomAdv;
        bool openAdvancedAfterClose = false;
        TextBox? advModelOverrideBox = null;
        TextBox? advInstructionsBox = null;
        StackPanel? localExtrasPanel = null;

        if (showCustomAndAdv)
        {
            localExtrasPanel = new StackPanel
            {
                Spacing = 12,
                Visibility = (isLocal && IsCurrentFishTarget()) ? Visibility.Collapsed : Visibility.Visible,
            };

            // 1. Quiet Custom Voices section (自定义音色)
            var cvSection = new StackPanel { Spacing = 6 };
            cvSection.Children.Add(new TextBlock
            {
                Text = L10n.T("自定义音色"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            });

            var cvListHost = new StackPanel { Spacing = 4 };
            var cvAddForm = new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 8, 10, 8),
                Visibility = Visibility.Collapsed,
            };
            var cvAddStack = new StackPanel { Spacing = 6 };
            var cvIdBox = new TextBox
            {
                Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                PlaceholderText = L10n.T("音色 ID"),
            };
            var cvMetaRow = new Grid { ColumnSpacing = 6 };
            cvMetaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cvMetaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var cvNameBox = new TextBox
            {
                Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                PlaceholderText = L10n.T("显示名称（可选）"),
            };
            var cvLangBox = new TextBox
            {
                Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                PlaceholderText = L10n.T("语种（留空表示多语言，如 ja / fr）"),
            };
            Grid.SetColumn(cvNameBox, 0);
            Grid.SetColumn(cvLangBox, 1);
            cvMetaRow.Children.Add(cvNameBox);
            cvMetaRow.Children.Add(cvLangBox);

            var toggleAddVoiceContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            toggleAddVoiceContent.Children.Add(YYIcons.Make("plus", 12, ThemeHelper.Brush(p.T2)));
            toggleAddVoiceContent.Children.Add(new TextBlock { Text = L10n.T("添加自定义音色"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
            var toggleAddVoiceBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Left,
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(10, 0, 12, 0),
                Content = toggleAddVoiceContent,
            };

            void RefreshLocalCustomVoicesUi()
            {
                cvListHost.Children.Clear();
                var saved = _library.CloudVoices.GetCustomVoices(prov);
                cvListHost.Visibility = saved.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
                foreach (var item in saved)
                {
                    var row = new Grid
                    {
                        ColumnSpacing = 8,
                        Padding = new Thickness(8, 5, 6, 5),
                        CornerRadius = new CornerRadius(6),
                        Background = ThemeHelper.Brush(p.Inset),
                    };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                    string langBadge = string.IsNullOrWhiteSpace(item.Language) ? L10n.T("全部语言") : item.Language;
                    meta.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = item.Name,
                        FontSize = 12,
                        FontWeight = FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(p.T1),
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    meta.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = $"{item.Id} · {langBadge}",
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    }));
                    row.Children.Add(meta);

                    string rmId = item.Id;
                    var rmBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("移除"),
                        FontSize = 11.5,
                        MinHeight = 24,
                        Padding = new Thickness(6, 0, 6, 0),
                    };
                    rmBtn.Click += (_, _) =>
                    {
                        _library.CloudVoices.RemoveCustomVoice(prov, rmId);
                        BroadcastVoiceWithoutSelfRefresh();
                        RefreshLocalCustomVoicesUi();
                    };
                    Grid.SetColumn(rmBtn, 1);
                    row.Children.Add(rmBtn);
                    cvListHost.Children.Add(row);
                }
            }

            void SetCustomVoiceFormOpen(bool open)
            {
                cvAddForm.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
                toggleAddVoiceBtn.Visibility = open ? Visibility.Collapsed : Visibility.Visible;
                if (open) cvIdBox.Focus(FocusState.Programmatic);
            }

            toggleAddVoiceBtn.Click += (_, _) => SetCustomVoiceFormOpen(true);

            var cvFormActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
            var cvCancelBtn = YYChrome.MakeDialogButton(
                L10n.T("取消"),
                () =>
                {
                    cvIdBox.Text = "";
                    cvNameBox.Text = "";
                    cvLangBox.Text = "";
                    SetCustomVoiceFormOpen(false);
                },
                dark,
                _library.Prefs.Tint,
                kind: "secondary",
                height: 28,
                horizontalPadding: 12);
            var cvSaveBtn = YYChrome.MakeDialogButton(
                L10n.T("保存"),
                () =>
                {
                    string vid = (cvIdBox.Text ?? "").Trim();
                    if (string.IsNullOrEmpty(vid)) return;
                    _library.CloudVoices.SaveCustomVoice(prov, vid, cvNameBox.Text, cvLangBox.Text);
                    cvIdBox.Text = "";
                    cvNameBox.Text = "";
                    cvLangBox.Text = "";
                    BroadcastVoiceWithoutSelfRefresh();
                    RefreshLocalCustomVoicesUi();
                    SetCustomVoiceFormOpen(false);
                },
                dark,
                _library.Prefs.Tint,
                kind: "primary",
                height: 28,
                horizontalPadding: 12);
            cvFormActions.Children.Add(cvCancelBtn);
            cvFormActions.Children.Add(cvSaveBtn);

            cvAddStack.Children.Add(cvIdBox);
            cvAddStack.Children.Add(cvMetaRow);
            cvAddStack.Children.Add(cvFormActions);
            cvAddForm.Child = cvAddStack;

            cvSection.Children.Add(cvListHost);
            cvSection.Children.Add(toggleAddVoiceBtn);
            cvSection.Children.Add(cvAddForm);
            RefreshLocalCustomVoicesUi();
            localExtrasPanel.Children.Add(cvSection);

            // 2. Voice Preferences section (声音偏好)
            var curAdv = _library.CloudVoices.GetAdvancedParams(prov);
            bool showModelPref = isCloudCustomAdv;
            bool showInstructionsPref = isLocal || CloudVoiceService.SupportsCloudInstructions(prov);

            if (showModelPref || showInstructionsPref)
            {
                var prefSection = new StackPanel { Spacing = 8 };
                prefSection.Children.Add(new TextBlock
                {
                    Text = L10n.T("声音偏好"),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                });

                if (showModelPref)
                {
                    string[] modelPresets = CloudVoiceService.GetModelPresets(prov);
                    string savedModel = (curAdv.ModelOverride ?? "").Trim();
                    prefSection.Children.Add(new TextBlock { Text = L10n.T("模型"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) });

                    advModelOverrideBox = new TextBox
                    {
                        Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                        Text = savedModel,
                        PlaceholderText = modelPresets.Length > 0 ? modelPresets[0] : L10n.T("留空使用默认模型"),
                    };

                    if (modelPresets.Length > 1)
                    {
                        var modelCombo = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
                        modelCombo.Items.Add(L10n.Tr($"{modelPresets[0]}（默认）", $"{modelPresets[0]} (Default)"));
                        for (int mi = 1; mi < modelPresets.Length; mi++)
                            modelCombo.Items.Add(modelPresets[mi]);
                        modelCombo.Items.Add(L10n.T("自定义模型 ID…"));

                        int initialModelIdx;
                        if (string.IsNullOrEmpty(savedModel) || string.Equals(savedModel, modelPresets[0], StringComparison.OrdinalIgnoreCase))
                        {
                            initialModelIdx = 0;
                            advModelOverrideBox.Text = "";
                            advModelOverrideBox.Visibility = Visibility.Collapsed;
                        }
                        else
                        {
                            int presetHit = Array.FindIndex(modelPresets, m => string.Equals(m, savedModel, StringComparison.OrdinalIgnoreCase));
                            if (presetHit > 0)
                            {
                                initialModelIdx = presetHit;
                                advModelOverrideBox.Text = modelPresets[presetHit];
                                advModelOverrideBox.Visibility = Visibility.Collapsed;
                            }
                            else
                            {
                                initialModelIdx = modelPresets.Length;
                                advModelOverrideBox.Visibility = Visibility.Visible;
                            }
                        }

                        modelCombo.SelectedIndex = initialModelIdx;
                        modelCombo.SelectionChanged += (_, _) =>
                        {
                            int idx = modelCombo.SelectedIndex;
                            if (idx == 0)
                            {
                                advModelOverrideBox.Text = "";
                                advModelOverrideBox.Visibility = Visibility.Collapsed;
                            }
                            else if (idx > 0 && idx < modelPresets.Length)
                            {
                                advModelOverrideBox.Text = modelPresets[idx];
                                advModelOverrideBox.Visibility = Visibility.Collapsed;
                            }
                            else
                            {
                                advModelOverrideBox.Visibility = Visibility.Visible;
                                advModelOverrideBox.Focus(FocusState.Programmatic);
                            }
                        };

                        prefSection.Children.Add(modelCombo);
                        prefSection.Children.Add(advModelOverrideBox);
                    }
                    else
                    {
                        prefSection.Children.Add(advModelOverrideBox);
                    }
                }

                if (showInstructionsPref)
                {
                    prefSection.Children.Add(new TextBlock { Text = L10n.T("朗读语气"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) });
                    var tonePresets = new (string Label, string Prompt)[]
                    {
                        ("平和旁白", "语速平稳，用温和克制的旁白口吻朗读"),
                        ("深夜轻读", "声音轻柔舒缓，句尾略作停顿"),
                        ("明快清晰", "吐字清晰，节奏轻快"),
                    };
                    string savedInst = (curAdv.DefaultInstructions ?? "").Trim();

                    var toneCombo = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
                    toneCombo.Items.Add(L10n.T("默认"));
                    foreach (var (label, _) in tonePresets)
                        toneCombo.Items.Add(L10n.T(label));
                    toneCombo.Items.Add(L10n.T("自定义"));

                    advInstructionsBox = new TextBox
                    {
                        AcceptsReturn = true,
                        TextWrapping = TextWrapping.Wrap,
                        MinHeight = 68,
                        MaxHeight = 110,
                        FontSize = 12,
                        Text = savedInst,
                        PlaceholderText = L10n.T("默认朗读指令（可选）"),
                    };

                    int initialToneIdx;
                    if (string.IsNullOrEmpty(savedInst))
                    {
                        initialToneIdx = 0;
                        advInstructionsBox.Visibility = Visibility.Collapsed;
                    }
                    else
                    {
                        int toneHit = Array.FindIndex(tonePresets, t => string.Equals(t.Prompt, savedInst, StringComparison.Ordinal));
                        if (toneHit >= 0)
                        {
                            initialToneIdx = toneHit + 1;
                            advInstructionsBox.Visibility = Visibility.Collapsed;
                        }
                        else
                        {
                            initialToneIdx = tonePresets.Length + 1;
                            advInstructionsBox.Visibility = Visibility.Visible;
                        }
                    }

                    toneCombo.SelectedIndex = initialToneIdx;
                    toneCombo.SelectionChanged += (_, _) =>
                    {
                        int idx = toneCombo.SelectedIndex;
                        if (idx == 0)
                        {
                            advInstructionsBox.Text = "";
                            advInstructionsBox.Visibility = Visibility.Collapsed;
                        }
                        else if (idx >= 1 && idx <= tonePresets.Length)
                        {
                            advInstructionsBox.Text = tonePresets[idx - 1].Prompt;
                            advInstructionsBox.Visibility = Visibility.Collapsed;
                        }
                        else
                        {
                            advInstructionsBox.Visibility = Visibility.Visible;
                            advInstructionsBox.Focus(FocusState.Programmatic);
                        }
                    };

                    prefSection.Children.Add(toneCombo);
                    prefSection.Children.Add(advInstructionsBox);
                }

                localExtrasPanel.Children.Add(prefSection);
            }

            // 3. Quiet 1-line entry row to spacious Advanced Request Parameters dialog (高级请求参数)
            int advCount = CountAdvancedRequestItems(prov, curAdv);
            var advRowGrid = new Grid { ColumnSpacing = 8 };
            advRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            advRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            advRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            advRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var advIcon = YYIcons.Make("sliders", 13, ThemeHelper.Brush(p.T2));
            Grid.SetColumn(advIcon, 0);
            advRowGrid.Children.Add(advIcon);

            var advTitleTb = new TextBlock
            {
                Text = L10n.T("高级请求参数"),
                FontSize = 12.5,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(advTitleTb, 1);
            advRowGrid.Children.Add(advTitleTb);

            var advBadgeTb = new TextBlock
            {
                Text = advCount == 0 ? L10n.T("默认") : L10n.Tr($"已设 {advCount} 项", $"{advCount} custom"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(advCount > 0 ? tc.Accent : p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(advBadgeTb, 2);
            advRowGrid.Children.Add(advBadgeTb);

            var advChevron = YYIcons.Make("chevron-right", 12, ThemeHelper.Brush(p.T3));
            Grid.SetColumn(advChevron, 3);
            advRowGrid.Children.Add(advChevron);

            var openAdvBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Height = 38,
                MinHeight = 38,
                Padding = new Thickness(12, 0, 10, 0),
                Content = advRowGrid,
            };
            openAdvBtn.Click += (_, _) =>
            {
                PersistFields();
                PersistVoicePreferences();
                openAdvancedAfterClose = true;
                dlgRef?.Hide();
            };
            localExtrasPanel.Children.Add(openAdvBtn);
            body.Children.Add(localExtrasPanel);

            if (isLocal && urlBox is not null)
            {
                urlBox.TextChanged += (_, _) =>
                {
                    if (localExtrasPanel is not null)
                        localExtrasPanel.Visibility = IsCurrentFishTarget() ? Visibility.Collapsed : Visibility.Visible;
                };
            }
        }

        void PersistVoicePreferences()
        {
            if (!showCustomAndAdv || (isLocal && IsCurrentFishTarget()))
                return;
            var existing = _library.CloudVoices.GetAdvancedParams(prov);
            if (advModelOverrideBox is not null)
                existing.ModelOverride = (advModelOverrideBox.Text ?? "").Trim();
            if (advInstructionsBox is not null)
                existing.DefaultInstructions = (advInstructionsBox.Text ?? "").Trim();
            _library.CloudVoices.SaveAdvancedParams(prov, existing);
        }

        var foot = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 6, 0, 0) };
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var testBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 34,
            Content = L10n.T("测试并刷新音色"),
        };
        testBtn.Click += async (_, _) =>
        {
            PersistFields();
            PersistVoicePreferences();
            testBtn.IsEnabled = false;
            statusTb.Text = L10n.T("正在探测并拉取可用音色…");
            statusTb.Foreground = ThemeHelper.Brush(p.T2);
            statusTb.Visibility = Visibility.Visible;
            try
            {
                var (ok, count, msg) = await _library.CloudVoices.RefreshVoicesAsync(prov);
                if (_disposed) return;
                if (ok && fishModelCombo is not null)
                {
                    string cur = CloudVoiceService.NormalizeFishTtsModel(fishModelCombo.Text);
                    fishModelCombo.Items.Clear();
                    foreach (string m in _library.CloudVoices.GetAvailableFishModels(CloudTtsProvider.Fish))
                        fishModelCombo.Items.Add(m);
                    fishModelCombo.Text = cur;
                }
                if (ok && mdlBox is not null)
                    mdlBox.Text = _library.CloudVoices.GetSavedModel(prov);
                statusTb.Text = ok ? L10n.T($"连接成功：已就绪 {count} 个音色") : $"{L10n.T("测试失败：")}{msg}";
                statusTb.Foreground = ThemeHelper.Brush(ok ? p.T1 : p.Danger);
                RefreshFishExtrasUi();
            }
            catch (Exception ex)
            {
                if (!_disposed)
                {
                    statusTb.Text = $"{L10n.T("测试失败：")}{UserErrorFormatter.Format(ex, "连接测试失败，请检查密钥与网络后重试")}";
                    statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            finally
            {
                testBtn.IsEnabled = true;
            }
        };

        var saveBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Height = 34,
            Content = L10n.T("保存"),
        };
        saveBtn.Click += (_, _) =>
        {
            PersistFields();
            PersistVoicePreferences();
            BroadcastVoiceWithoutSelfRefresh();
            dlgRef?.Hide();
            RenderActivePage();
        };

        Grid.SetColumn(testBtn, 0);
        Grid.SetColumn(saveBtn, 1);
        foot.Children.Add(testBtn);
        foot.Children.Add(saveBtn);
        body.Children.Add(foot);

        FrameworkElement dialogContent = showCustomAndAdv
            ? new ScrollViewer { MaxHeight = 600, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = body }
            : body;
        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 480, dialogContent, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);

        if (openAdvancedAfterClose && !_disposed)
        {
            await ShowAdvancedRequestParamsDialogAsync(prov, dark);
            if (!_disposed)
                await ShowVoiceProviderConfigDialogAsync(prov, dark);
        }
    }

    private static int CountAdvancedRequestItems(CloudTtsProvider prov, CustomTtsAdvancedParams adv)
    {
        int count = 0;
        if (CloudVoiceService.IsLocalProvider(prov))
        {
            if (CloudVoiceService.NormalizeResponseFormat(adv.ResponseFormat) != "auto") count++;
            if (CloudVoiceService.NormalizeLanguageParamMode(adv.LanguageParamMode) != "off") count++;
            count += CloudVoiceService.ParseHeaderRows(adv.CustomHeadersJson).Count;
        }
        var extra = CloudVoiceService.ParseExtraParamRows(adv.ExtraBodyJson);
        if (extra is not null) count += extra.Count;
        else if (!string.IsNullOrWhiteSpace(adv.ExtraBodyJson)) count++;
        return count;
    }

    private async Task ShowAdvancedRequestParamsDialogAsync(CloudTtsProvider prov, bool dark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var p = ThemeHelper.Palette(dark);
        string pKey = CloudVoiceEntry.ProviderKey(prov);
        bool isLocal = CloudVoiceService.IsLocalProvider(prov);
        var protectedKeys = CloudVoiceService.GetProtectedExtraKeys(prov);

        var savedAdv = _library.CloudVoices.GetAdvancedParams(prov);
        string draftModelOverride = savedAdv.ModelOverride;
        string draftInstructions = savedAdv.DefaultInstructions;
        string draftResponseFormat = CloudVoiceService.NormalizeResponseFormat(savedAdv.ResponseFormat);
        string draftLangMode = CloudVoiceService.NormalizeLanguageParamMode(savedAdv.LanguageParamMode);
        string draftCustomLang = savedAdv.CustomLanguageTag;
        var headerRows = CloudVoiceService.ParseHeaderRows(savedAdv.CustomHeadersJson);
        var parsedExtra = CloudVoiceService.ParseExtraParamRows(savedAdv.ExtraBodyJson);
        var extraRows = parsedExtra ?? new List<ExtraParamRow>();
        string rawJsonText = savedAdv.ExtraBodyJson;
        bool jsonMode = !string.IsNullOrWhiteSpace(savedAdv.ExtraBodyJson) && parsedExtra is null;

        ContentDialog? dlgRef = null;
        CancellationTokenSource? previewCts = null;
        Button? resetBtnRef = null;

        bool CanResetAdvancedDraft()
        {
            if (isLocal)
            {
                if (draftResponseFormat != "auto") return true;
                if (draftLangMode != "off") return true;
                if (!string.IsNullOrWhiteSpace(draftCustomLang)) return true;
                if (headerRows.Any(h => !string.IsNullOrWhiteSpace(h.Key) || !string.IsNullOrWhiteSpace(h.Value))) return true;
            }
            if (jsonMode)
                return !string.IsNullOrWhiteSpace(rawJsonText);
            return extraRows.Any(r => !string.IsNullOrWhiteSpace(r.Key) || !string.IsNullOrWhiteSpace(r.Value));
        }

        void UpdateResetVisibility()
        {
            if (resetBtnRef is not null)
                resetBtnRef.Visibility = CanResetAdvancedDraft() ? Visibility.Visible : Visibility.Collapsed;
        }

        var monoFont = new FontFamily("Consolas");
        string[] fmtKeys = ["auto", "mp3", "wav", "opus", "aac"];
        string[] langModeKeys = ["off", "auto", "custom"];

        var scrollBody = new StackPanel { Spacing = 14, Padding = new Thickness(0, 2, 10, 4) };

        // 1. Collapsible Expander: Import from cURL / JSON (从 cURL / JSON 导入)
        var curlBox = new TextBox
        {
            FontFamily = monoFont,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 72,
            MaxHeight = 130,
            FontSize = 12,
            PlaceholderText = L10n.T("粘贴 cURL 命令或 JSON 对象"),
        };
        var curlErrTb = new TextBlock
        {
            Text = L10n.T("未解析出有效的 cURL 或 JSON 对象"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.Danger),
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
        };
        var curlActionRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var curlApplyBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 30,
            MinHeight = 30,
            Padding = new Thickness(12, 0, 12, 0),
            Content = L10n.T("解析并填入"),
        };
        curlActionRow.Children.Add(curlApplyBtn);
        var curlContent = new StackPanel { Spacing = 8, Padding = new Thickness(0, 6, 0, 2) };
        curlContent.Children.Add(curlBox);
        curlContent.Children.Add(curlActionRow);
        curlContent.Children.Add(curlErrTb);
        var curlExpander = new Expander
        {
            Header = L10n.T("从 cURL / JSON 导入"),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Content = curlContent,
        };
        scrollBody.Children.Add(curlExpander);

        // 2. Tier 1 Local Only: Audio Format, Language Param & Custom Headers
        ComboBox? fmtCombo = null;
        ComboBox? langModeCombo = null;
        TextBox? customLangBox = null;
        StackPanel? headerRowsHost = null;

        void RebuildHeaderRows()
        {
            if (headerRowsHost is null) return;
            headerRowsHost.Children.Clear();
            foreach (var row in headerRows)
            {
                var rowCap = row;
                var grid = new Grid { ColumnSpacing = 6 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.3, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var kBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    FontFamily = monoFont,
                    FontSize = 12,
                    Text = rowCap.Key,
                    PlaceholderText = L10n.T("请求头名"),
                };
                kBox.TextChanged += (_, _) =>
                {
                    rowCap.Key = kBox.Text ?? "";
                    UpdateResetVisibility();
                };

                var vBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    FontFamily = monoFont,
                    FontSize = 12,
                    Text = rowCap.Value,
                    PlaceholderText = L10n.T("参数值"),
                };
                vBox.TextChanged += (_, _) =>
                {
                    rowCap.Value = vBox.Text ?? "";
                    UpdateResetVisibility();
                };

                var rmBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Width = 30,
                    Height = 30,
                    MinWidth = 30,
                    MinHeight = 30,
                    Padding = new Thickness(0),
                    Content = YYIcons.Make("trash", 13, ThemeHelper.Brush(p.T3)),
                };
                rmBtn.Click += (_, _) =>
                {
                    headerRows.Remove(rowCap);
                    RebuildHeaderRows();
                    UpdateResetVisibility();
                };

                Grid.SetColumn(kBox, 0);
                Grid.SetColumn(vBox, 1);
                Grid.SetColumn(rmBtn, 2);
                grid.Children.Add(kBox);
                grid.Children.Add(vBox);
                grid.Children.Add(rmBtn);
                headerRowsHost.Children.Add(grid);
            }
        }

        if (isLocal)
        {
            var localFormatGrid = new Grid { ColumnSpacing = 10 };
            localFormatGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            localFormatGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var fmtStack = new StackPanel { Spacing = 5 };
            fmtStack.Children.Add(new TextBlock { Text = L10n.T("返回音频格式"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
            fmtCombo = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (string fk in fmtKeys) fmtCombo.Items.Add(fk == "auto" ? L10n.T("自动") : fk.ToUpperInvariant());
            fmtCombo.SelectedIndex = Math.Max(0, Array.IndexOf(fmtKeys, draftResponseFormat));
            fmtCombo.SelectionChanged += (_, _) =>
            {
                int idx = Math.Clamp(fmtCombo.SelectedIndex, 0, fmtKeys.Length - 1);
                draftResponseFormat = fmtKeys[idx];
                UpdateResetVisibility();
            };
            fmtStack.Children.Add(fmtCombo);

            var langStack = new StackPanel { Spacing = 5 };
            langStack.Children.Add(new TextBlock { Text = L10n.T("请求语言参数"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2) });
            langModeCombo = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
            langModeCombo.Items.Add(L10n.T("不发送"));
            langModeCombo.Items.Add(L10n.T("跟随当前书籍"));
            langModeCombo.Items.Add(L10n.T("自定义"));
            langModeCombo.SelectedIndex = Math.Max(0, Array.IndexOf(langModeKeys, draftLangMode));
            langStack.Children.Add(langModeCombo);

            Grid.SetColumn(fmtStack, 0);
            Grid.SetColumn(langStack, 1);
            localFormatGrid.Children.Add(fmtStack);
            localFormatGrid.Children.Add(langStack);
            scrollBody.Children.Add(localFormatGrid);

            customLangBox = new TextBox
            {
                Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                Text = draftCustomLang,
                PlaceholderText = "ja / fr / en-US",
                Visibility = draftLangMode == "custom" ? Visibility.Visible : Visibility.Collapsed,
            };
            customLangBox.TextChanged += (_, _) =>
            {
                draftCustomLang = customLangBox.Text ?? "";
                UpdateResetVisibility();
            };
            langModeCombo.SelectionChanged += (_, _) =>
            {
                int idx = Math.Clamp(langModeCombo.SelectedIndex, 0, langModeKeys.Length - 1);
                draftLangMode = langModeKeys[idx];
                customLangBox.Visibility = draftLangMode == "custom" ? Visibility.Visible : Visibility.Collapsed;
                UpdateResetVisibility();
            };
            scrollBody.Children.Add(customLangBox);

            var hdrSection = new StackPanel { Spacing = 6 };
            hdrSection.Children.Add(new TextBlock
            {
                Text = L10n.T("自定义请求头"),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            headerRowsHost = new StackPanel { Spacing = 6 };
            hdrSection.Children.Add(headerRowsHost);

            var hdrActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var addHdrContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            addHdrContent.Children.Add(YYIcons.Make("plus", 12, ThemeHelper.Brush(p.T2)));
            addHdrContent.Children.Add(new TextBlock { Text = L10n.T("添加请求头"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
            var addHdrBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(10, 0, 12, 0),
                Content = addHdrContent,
            };
            addHdrBtn.Click += (_, _) =>
            {
                headerRows.Add(new HeaderRow());
                RebuildHeaderRows();
            };
            var quickApiKeyBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(10, 0, 10, 0),
                FontSize = 11.5,
                Content = L10n.Skip(new TextBlock { Text = "+ X-API-Key", FontSize = 11.5 }),
            };
            quickApiKeyBtn.Click += (_, _) =>
            {
                if (!headerRows.Any(h => string.Equals(h.Key.Trim(), "X-API-Key", StringComparison.OrdinalIgnoreCase)))
                {
                    headerRows.Add(new HeaderRow { Key = "X-API-Key", Value = "" });
                    RebuildHeaderRows();
                    UpdateResetVisibility();
                }
            };
            hdrActions.Children.Add(addHdrBtn);
            hdrActions.Children.Add(quickApiKeyBtn);
            hdrSection.Children.Add(hdrActions);
            scrollBody.Children.Add(hdrSection);
            RebuildHeaderRows();
        }

        // 3. Both Tier 1 & Tier 2: Extra Request Params (附加请求参数: 键值 / JSON)
        var extraSection = new StackPanel { Spacing = 8 };
        var extraHeaderGrid = new Grid { ColumnSpacing = 8 };
        extraHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        extraHeaderGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        extraHeaderGrid.Children.Add(new TextBlock
        {
            Text = L10n.T("附加请求参数"),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var modeToggleHost = new Border { VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(modeToggleHost, 1);
        extraHeaderGrid.Children.Add(modeToggleHost);
        extraSection.Children.Add(extraHeaderGrid);

        var extraRowsHost = new StackPanel { Spacing = 6 };
        var addParamContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        addParamContent.Children.Add(YYIcons.Make("plus", 12, ThemeHelper.Brush(p.T2)));
        addParamContent.Children.Add(new TextBlock { Text = L10n.T("添加参数"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        var addParamBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 12, 0),
            Content = addParamContent,
        };
        var kvContainer = new StackPanel
        {
            Spacing = 8,
            Visibility = jsonMode ? Visibility.Collapsed : Visibility.Visible,
        };
        kvContainer.Children.Add(extraRowsHost);
        kvContainer.Children.Add(addParamBtn);

        var jsonBox = new TextBox
        {
            FontFamily = monoFont,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 120,
            MaxHeight = 220,
            FontSize = 12,
            Text = rawJsonText,
            PlaceholderText = "{\n  \"speed\": 1.0\n}",
        };
        var jsonErrTb = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.Danger),
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
        };
        jsonBox.TextChanged += (_, _) =>
        {
            rawJsonText = jsonBox.Text ?? "";
            if (jsonErrTb.Visibility == Visibility.Visible && CloudVoiceService.TryValidateJsonObject(rawJsonText, out _))
                jsonErrTb.Visibility = Visibility.Collapsed;
            UpdateResetVisibility();
        };
        jsonBox.LostFocus += (_, _) =>
        {
            if (!CloudVoiceService.TryValidateJsonObject(rawJsonText, out string? err))
            {
                jsonErrTb.Text = L10n.T(err ?? "附加 JSON 参数格式有误，需为 JSON 对象");
                jsonErrTb.Visibility = Visibility.Visible;
            }
            else
            {
                jsonErrTb.Visibility = Visibility.Collapsed;
            }
        };
        var jsonContainer = new StackPanel
        {
            Spacing = 6,
            Visibility = jsonMode ? Visibility.Visible : Visibility.Collapsed,
        };
        jsonContainer.Children.Add(jsonBox);
        jsonContainer.Children.Add(jsonErrTb);

        void RebuildExtraRows()
        {
            extraRowsHost.Children.Clear();
            foreach (var row in extraRows)
            {
                var rowCap = row;
                var wrap = new StackPanel { Spacing = 3 };
                var grid = new Grid { ColumnSpacing = 6 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.3, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var kBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    FontFamily = monoFont,
                    FontSize = 12,
                    Text = rowCap.Key,
                    PlaceholderText = L10n.T("参数名"),
                };
                var vBox = new TextBox
                {
                    Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
                    FontFamily = monoFont,
                    FontSize = 12,
                    Text = rowCap.Value,
                    PlaceholderText = L10n.T("参数值"),
                };

                var autoTypeItem = new ComboBoxItem();
                var typeCombo = new ComboBox
                {
                    Width = 104,
                    MinWidth = 96,
                    Height = 30,
                    MinHeight = 30,
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                typeCombo.Items.Add(autoTypeItem);
                typeCombo.Items.Add(new ComboBoxItem { Content = L10n.T("文本") });
                typeCombo.Items.Add(new ComboBoxItem { Content = L10n.T("数字") });
                typeCombo.Items.Add(new ComboBoxItem { Content = L10n.T("布尔") });

                void RefreshAutoTypeLabel()
                {
                    var (lbl, _) = CloudVoiceService.InferExtraParamValue(rowCap.Value, ExtraParamValueType.Auto);
                    autoTypeItem.Content = L10n.Tr($"自动 · {lbl}", $"Auto · {L10n.T(lbl)}");
                }
                RefreshAutoTypeLabel();

                typeCombo.SelectedIndex = rowCap.ValueType switch
                {
                    ExtraParamValueType.String => 1,
                    ExtraParamValueType.Number => 2,
                    ExtraParamValueType.Boolean => 3,
                    _ => 0,
                };
                typeCombo.SelectionChanged += (_, _) =>
                {
                    rowCap.ValueType = typeCombo.SelectedIndex switch
                    {
                        1 => ExtraParamValueType.String,
                        2 => ExtraParamValueType.Number,
                        3 => ExtraParamValueType.Boolean,
                        _ => ExtraParamValueType.Auto,
                    };
                };

                var warnTb = new TextBlock
                {
                    Text = L10n.T("核心字段由语阅自动填写，保存时将忽略"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.Warn),
                    TextWrapping = TextWrapping.Wrap,
                    Visibility = protectedKeys.Contains(rowCap.Key.Trim()) ? Visibility.Visible : Visibility.Collapsed,
                };

                kBox.TextChanged += (_, _) =>
                {
                    rowCap.Key = kBox.Text ?? "";
                    warnTb.Visibility = protectedKeys.Contains(rowCap.Key.Trim()) ? Visibility.Visible : Visibility.Collapsed;
                    UpdateResetVisibility();
                };
                vBox.TextChanged += (_, _) =>
                {
                    rowCap.Value = vBox.Text ?? "";
                    RefreshAutoTypeLabel();
                    UpdateResetVisibility();
                };

                var rmBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Width = 30,
                    Height = 30,
                    MinWidth = 30,
                    MinHeight = 30,
                    Padding = new Thickness(0),
                    Content = YYIcons.Make("trash", 13, ThemeHelper.Brush(p.T3)),
                };
                rmBtn.Click += (_, _) =>
                {
                    extraRows.Remove(rowCap);
                    RebuildExtraRows();
                    UpdateResetVisibility();
                };

                Grid.SetColumn(kBox, 0);
                Grid.SetColumn(vBox, 1);
                Grid.SetColumn(typeCombo, 2);
                Grid.SetColumn(rmBtn, 3);
                grid.Children.Add(kBox);
                grid.Children.Add(vBox);
                grid.Children.Add(typeCombo);
                grid.Children.Add(rmBtn);
                wrap.Children.Add(grid);
                wrap.Children.Add(warnTb);
                extraRowsHost.Children.Add(wrap);
            }
        }

        addParamBtn.Click += (_, _) =>
        {
            extraRows.Add(new ExtraParamRow());
            RebuildExtraRows();
        };

        void RebuildModeToggle()
        {
            modeToggleHost.Child = YYChrome.MakeSegmentedBar(
                [("kv", "键值"), ("json", "JSON")],
                jsonMode ? "json" : "kv",
                sel =>
                {
                    bool wantJson = sel == "json";
                    if (wantJson == jsonMode) return;
                    if (wantJson)
                    {
                        rawJsonText = CloudVoiceService.EncodeExtraParamRows(extraRows);
                        jsonBox.Text = rawJsonText;
                        jsonErrTb.Visibility = Visibility.Collapsed;
                        jsonMode = true;
                        kvContainer.Visibility = Visibility.Collapsed;
                        jsonContainer.Visibility = Visibility.Visible;
                        UpdateResetVisibility();
                    }
                    else
                    {
                        var parsed = CloudVoiceService.ParseExtraParamRows(rawJsonText);
                        if (parsed is null)
                        {
                            jsonErrTb.Text = L10n.T("附加 JSON 参数格式有误，需为 JSON 对象");
                            jsonErrTb.Visibility = Visibility.Visible;
                            RebuildModeToggle();
                            return;
                        }
                        extraRows.Clear();
                        extraRows.AddRange(parsed);
                        RebuildExtraRows();
                        jsonErrTb.Visibility = Visibility.Collapsed;
                        jsonMode = false;
                        kvContainer.Visibility = Visibility.Visible;
                        jsonContainer.Visibility = Visibility.Collapsed;
                        UpdateResetVisibility();
                    }
                },
                dark,
                fontSize: 11.5,
                height: 26);
        }

        RebuildModeToggle();
        RebuildExtraRows();
        extraSection.Children.Add(kvContainer);
        extraSection.Children.Add(jsonContainer);
        extraSection.Children.Add(new TextBlock
        {
            Text = L10n.T("修改参数后将自动跳过旧缓存重新合成。"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        scrollBody.Children.Add(extraSection);

        curlApplyBtn.Click += (_, _) =>
        {
            var imported = CloudVoiceService.ParseCurlOrJson(curlBox.Text ?? "", prov);
            if (imported is null)
            {
                curlErrTb.Visibility = Visibility.Visible;
                return;
            }
            curlErrTb.Visibility = Visibility.Collapsed;
            if (!string.IsNullOrWhiteSpace(imported.ModelOverride))
                draftModelOverride = imported.ModelOverride;
            if (!string.IsNullOrWhiteSpace(imported.Instructions))
                draftInstructions = imported.Instructions;
            if (isLocal && !string.IsNullOrWhiteSpace(imported.ResponseFormat))
            {
                draftResponseFormat = CloudVoiceService.NormalizeResponseFormat(imported.ResponseFormat);
                if (fmtCombo is not null)
                    fmtCombo.SelectedIndex = Math.Max(0, Array.IndexOf(fmtKeys, draftResponseFormat));
            }
            if (isLocal && imported.Headers.Count > 0)
            {
                foreach (var h in imported.Headers)
                {
                    headerRows.RemoveAll(x => string.Equals(x.Key.Trim(), h.Key, StringComparison.OrdinalIgnoreCase));
                    headerRows.Add(new HeaderRow { Key = h.Key, Value = h.Value });
                }
                RebuildHeaderRows();
            }
            if (imported.ExtraRows.Count > 0)
            {
                if (jsonMode)
                {
                    var curParsed = CloudVoiceService.ParseExtraParamRows(rawJsonText);
                    if (curParsed is not null)
                    {
                        extraRows.Clear();
                        extraRows.AddRange(curParsed);
                    }
                }
                foreach (var r in imported.ExtraRows)
                {
                    extraRows.RemoveAll(x => string.Equals(x.Key.Trim(), r.Key, StringComparison.OrdinalIgnoreCase));
                    extraRows.Add(new ExtraParamRow { Key = r.Key, Value = r.Value, ValueType = r.ValueType });
                }
                rawJsonText = CloudVoiceService.EncodeExtraParamRows(extraRows);
                jsonBox.Text = rawJsonText;
                jsonErrTb.Visibility = Visibility.Collapsed;
                RebuildExtraRows();
            }
            curlBox.Text = "";
            curlExpander.IsExpanded = false;
            UpdateResetVisibility();
        };

        CustomTtsAdvancedParams? BuildDraftParams(out string? err)
        {
            err = null;
            string extraJson;
            if (jsonMode)
            {
                if (!CloudVoiceService.TryValidateJsonObject(rawJsonText, out err))
                {
                    jsonErrTb.Text = L10n.T(err ?? "附加 JSON 参数格式有误，需为 JSON 对象");
                    jsonErrTb.Visibility = Visibility.Visible;
                    return null;
                }
                jsonErrTb.Visibility = Visibility.Collapsed;
                extraJson = (rawJsonText ?? "").Trim();
            }
            else
            {
                var safeRows = extraRows.Where(r => !string.IsNullOrWhiteSpace(r.Key) && !protectedKeys.Contains(r.Key.Trim()));
                extraJson = CloudVoiceService.EncodeExtraParamRows(safeRows);
            }

            return new CustomTtsAdvancedParams
            {
                ModelOverride = draftModelOverride.Trim(),
                DefaultInstructions = draftInstructions.Trim(),
                ResponseFormat = isLocal ? draftResponseFormat : "auto",
                LanguageParamMode = isLocal ? draftLangMode : "off",
                CustomLanguageTag = isLocal ? draftCustomLang.Trim() : "",
                ExtraBodyJson = extraJson,
                CustomHeadersJson = isLocal ? CloudVoiceService.EncodeHeaderRows(headerRows) : "",
            };
        }

        // 4. Live Preview & Conditional Reset inside scrollable body
        var previewStatusTb = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed,
        };

        var previewBtnContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        previewBtnContent.Children.Add(YYIcons.Make("play", 11, ThemeHelper.Brush(p.T1)));
        previewBtnContent.Children.Add(new TextBlock { Text = L10n.T("试听测试"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });

        Button? previewBtnRef = null;
        async Task RunDraftPreviewAsync()
        {
            var draft = BuildDraftParams(out string? err);
            if (draft is null)
            {
                previewStatusTb.Text = L10n.T(err ?? "附加 JSON 参数格式有误，需为 JSON 对象");
                previewStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                previewStatusTb.Visibility = Visibility.Visible;
                return;
            }

            try { previewCts?.Cancel(); previewCts?.Dispose(); } catch { }
            var cts = new CancellationTokenSource();
            previewCts = cts;

            if (previewBtnRef is not null) previewBtnRef.IsEnabled = false;
            previewStatusTb.Text = L10n.T("正在试听合成…");
            previewStatusTb.Foreground = ThemeHelper.Brush(p.T2);
            previewStatusTb.Visibility = Visibility.Visible;

            try
            {
                var (audioBytes, ext, elapsedMs) = await CloudVoiceService.TestDraftPreviewAsync(_library, prov, draft, cts.Token);
                if (_disposed || cts.IsCancellationRequested) return;
                string fmtLabel = ext.ToUpperInvariant();
                previewStatusTb.Text = L10n.Tr($"试听通过 · {fmtLabel} · {elapsedMs} ms", $"Preview OK · {fmtLabel} · {elapsedMs} ms");
                previewStatusTb.Foreground = ThemeHelper.Brush(p.Ok);

                byte[] wavBytes = await CloudVoiceService.EnsureWavBytesAsync(audioBytes, cts.Token);
                if (!_disposed && !cts.IsCancellationRequested && wavBytes.Length > 44)
                    _ = VoiceCloneAndDramaDialogs.PlayWavBytesOnceAsync(wavBytes);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!_disposed && !cts.IsCancellationRequested)
                {
                    previewStatusTb.Text = UserErrorFormatter.Format(ex, "试听失败，请检查参数与网络后重试");
                    previewStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            finally
            {
                if (previewBtnRef is not null) previewBtnRef.IsEnabled = true;
            }
        }

        previewBtnRef = YYChrome.MakeDialogButton(
            previewBtnContent,
            () => { _ = RunDraftPreviewAsync(); },
            dark,
            _library.Prefs.Tint,
            kind: "secondary",
            height: 32,
            horizontalPadding: 14);

        resetBtnRef = YYChrome.MakeDialogButton(
            L10n.T("恢复默认"),
            () =>
            {
                draftResponseFormat = "auto";
                draftLangMode = "off";
                draftCustomLang = "";
                if (fmtCombo is not null) fmtCombo.SelectedIndex = 0;
                if (langModeCombo is not null) langModeCombo.SelectedIndex = 0;
                if (customLangBox is not null)
                {
                    customLangBox.Text = "";
                    customLangBox.Visibility = Visibility.Collapsed;
                }
                headerRows.Clear();
                RebuildHeaderRows();
                extraRows.Clear();
                RebuildExtraRows();
                rawJsonText = "";
                jsonBox.Text = "";
                jsonErrTb.Visibility = Visibility.Collapsed;
                previewStatusTb.Visibility = Visibility.Collapsed;
                UpdateResetVisibility();
            },
            dark,
            _library.Prefs.Tint,
            kind: "danger",
            height: 32,
            horizontalPadding: 14);
        resetBtnRef.HorizontalAlignment = HorizontalAlignment.Left;
        UpdateResetVisibility();

        var previewRow = new Grid { ColumnSpacing = 10 };
        previewRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        previewRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(previewBtnRef, 0);
        Grid.SetColumn(previewStatusTb, 1);
        previewRow.Children.Add(previewBtnRef);
        previewRow.Children.Add(previewStatusTb);

        var bodyActions = new StackPanel { Spacing = 8 };
        bodyActions.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        bodyActions.Children.Add(previewRow);
        bodyActions.Children.Add(resetBtnRef);
        scrollBody.Children.Add(bodyActions);

        // Clean bottom footer: Cancel + Save only
        var cancelBtn = YYChrome.MakeDialogButton(
            L10n.T("取消"),
            () => dlgRef?.Hide(),
            dark,
            _library.Prefs.Tint,
            kind: "secondary",
            height: 32,
            horizontalPadding: 16);

        var saveAdvBtn = YYChrome.MakeDialogButton(
            L10n.T("保存"),
            () =>
            {
                var draft = BuildDraftParams(out _);
                if (draft is null) return;
                _library.CloudVoices.SaveAdvancedParams(prov, draft);
                BroadcastVoiceWithoutSelfRefresh();
                dlgRef?.Hide();
            },
            dark,
            _library.Prefs.Tint,
            kind: "primary",
            height: 32,
            horizontalPadding: 18);

        var footBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
        };
        footBar.Children.Add(cancelBtn);
        footBar.Children.Add(saveAdvBtn);

        var root = new StackPanel { Spacing = 10, Padding = new Thickness(20, 16, 20, 16) };
        root.Children.Add(YYChrome.MakeDialogHeader(
            L10n.T("高级请求参数"),
            CloudVoiceService.ProviderDisplayName(prov, _library.Prefs),
            () => dlgRef?.Hide(),
            dark,
            leading: ThemeHelper.CreateBrandLogoImage(pKey, dark, 18),
            titleSize: 16));
        root.Children.Add(new ScrollViewer
        {
            MaxHeight = 460,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = scrollBody,
        });
        root.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        root.Children.Add(footBar);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 580, root, tint: _library.Prefs.Tint);
        dlgRef.Closed += (_, _) =>
        {
            try { previewCts?.Cancel(); previewCts?.Dispose(); previewCts = null; } catch { }
            VoiceCloneAndDramaDialogs.StopClonePreview();
        };
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    private void DisconnectVoiceProvider(CloudTtsProvider prov)
    {
        string pKey = CloudVoiceEntry.ProviderKey(prov);
        if (prov == CloudTtsProvider.Edge)
        {
            _library.Secrets.Set("tts.edge.dismissed", "1");
        }
        else if (prov == CloudTtsProvider.Free)
        {
            _library.Secrets.Set("tts.free.dismissed", "1");
        }
        else if (CloudVoiceService.IsLocalProvider(prov))
        {
            _library.Prefs.CloudVoiceEnabled.Remove(pKey);
            _library.Prefs.CloudVoiceDismissed.Add(pKey);
            _library.Prefs.CachedCloudModels.Remove(pKey);
            _library.Prefs.CustomCloudVoices.Remove(pKey);
            _library.Prefs.CloudVoiceAdvancedParams.Remove(pKey);
            _library.Prefs.FishCatalogMeta.Remove(pKey);
        }
        else
        {
            _library.CloudVoices.SetApiKey(prov, "");
            if (prov == CloudTtsProvider.Volcengine)
                _library.Secrets.Set("tts.volcengine.appid", "");
            _library.Prefs.CloudVoiceEnabled.Remove(pKey);
            _library.Prefs.CachedCloudModels.Remove(pKey);
            _library.Prefs.CloudVoiceModels.Remove(pKey);
            _library.Prefs.CustomCloudVoices.Remove(pKey);
            _library.Prefs.CloudVoiceAdvancedParams.Remove(pKey);
            _library.Prefs.FishCatalogMeta.Remove(pKey);
        }
        string cloudPrefix = $"cloud.{pKey}.";
        _library.Prefs.ClearVoicesMatching(v =>
        {
            string norm = CastScriptWorker.NormalizeVoiceId(v) ?? (v ?? "");
            return norm.StartsWith(cloudPrefix, StringComparison.OrdinalIgnoreCase);
        });
        _library.SavePrefs();
        BroadcastVoiceWithoutSelfRefresh();
    }

    private static string VoiceProviderSearchAliases(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge => "microsoft 微软 edge 晓晓 云希 免费 免key",
        CloudTtsProvider.Free => "baidu 百度 fanyi 翻译 free 在线 免费 公共 免key",
        CloudTtsProvider.Volcengine => "volcengine doubao 豆包 火山 字节 bytedance seed",
        CloudTtsProvider.Xiaomi => "xiaomi mimo 小米 限时免费 导演",
        CloudTtsProvider.Moss => "moss mosi openmoss 2.0 复旦 48khz 导演",
        CloudTtsProvider.SiliconFlow => "siliconflow 硅基 cosyvoice",
        CloudTtsProvider.DashScope => "dashscope 阿里 百炼 千问 qwen aliyun",
        CloudTtsProvider.MiniMax => "minimax 海螺 稀宇 2.8",
        CloudTtsProvider.Fish => "fish audio fishspeech openaudio s1 s2 s3 drama",
        CloudTtsProvider.Gemini => "google gemini flash tts 谷歌 多角色 导演",
        CloudTtsProvider.Azure => "microsoft azure 微软",
        CloudTtsProvider.OpenAi => "openai gpt chatgpt",
        CloudTtsProvider.ElevenLabs => "elevenlabs 11labs",
        CloudTtsProvider.Deepgram => "deepgram aura",
        CloudTtsProvider.VoiceStudio => "voicestudio omnivoice 本机 克隆",
        CloudTtsProvider.Voicebox => "voicebox 本机",
        CloudTtsProvider.MlxAudio => "mlx audio apple 本机 局域网",
        CloudTtsProvider.Speaches => "speaches docker kokoro 本机 局域网 nas",
        CloudTtsProvider.Local => "custom local gpt-sovits kokoro localai 自定义 本机 局域网",
        _ => "",
    };

    private async Task ShowVoiceSourceCatalogDialogAsync(bool dark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        ContentDialog? dlgRef = null;
        bool dialogOpen = true;
        CloudTtsProvider? chosenAfterClose = null;

        var searchBox = YYChrome.MakeSearchBox("搜索声音来源，如 Edge、火山、豆包、Azure、硅基、MiniMax、本机…");
        var catalogStack = new StackPanel { Spacing = 8, Padding = new Thickness(0, 2, 10, 4) };

        bool Matches(CloudTtsProvider prov, string[] terms)
        {
            if (terms.Length == 0) return true;
            string hay = $"{CloudVoiceService.ProviderDisplayName(prov, _library.Prefs)} {CloudVoiceEntry.ProviderKey(prov)} {CloudVoiceService.ProviderBadge(prov) ?? ""} {VoiceProviderSearchAliases(prov)} {CloudVoiceService.ProviderHelp(prov)}";
            return terms.All(t => hay.Contains(t, StringComparison.OrdinalIgnoreCase));
        }

        Button MakeTile(CloudTtsProvider prov)
        {
            var prCap = prov;
            string pKey = CloudVoiceEntry.ProviderKey(prCap);
            bool isCfg = _library.CloudVoices.IsConfigured(prCap);
            bool isFree = CloudVoiceService.IsFreeOnline(prCap);
            bool isLocal = CloudVoiceService.IsLocalProvider(prCap);
            bool isLive = isLocal && LocalVoiceProbe.Shared.IsLive(prCap);
            bool canReuseKey = !isLocal && !isFree && !isCfg && !string.IsNullOrEmpty(_library.CloudVoices.GetCompanionSharedKey(prCap));
            bool hasGreenDot = isCfg || isLive || canReuseKey;

            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            string fallbackGlyph = isLocal ? "server" : (isFree ? "wave" : "cloud");
            FrameworkElement icon = (FrameworkElement?)ThemeHelper.CreateBrandLogoImage(pKey, dark, 18)
                ?? YYIcons.Make(fallbackGlyph, 14, ThemeHelper.Brush(p.T2));
            Grid.SetColumn(icon, 0);
            row.Children.Add(icon);

            var nameStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            nameStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = CloudVoiceService.ProviderDisplayName(prCap, _library.Prefs),
                FontSize = 12,
                FontWeight = isCfg ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));

            string? subTag = isCfg
                ? L10n.T("已就绪")
                : isFree
                    ? L10n.T("已隐藏 · 点此开启")
                    : isLive
                        ? L10n.T("本机运行中")
                        : canReuseKey
                            ? L10n.T("可复用书伴密钥")
                            : CloudVoiceService.ProviderBadge(prCap) is { Length: > 0 } b ? L10n.T(b) : null;
            if (!string.IsNullOrEmpty(subTag))
            {
                nameStack.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = subTag,
                    FontSize = 10,
                    Foreground = ThemeHelper.Brush(isCfg || isLive || canReuseKey ? p.Ok : (isFree ? tc.Accent : p.T3)),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
            }
            Grid.SetColumn(nameStack, 1);
            row.Children.Add(nameStack);

            if (hasGreenDot)
            {
                var dot = new Ellipse
                {
                    Width = 6,
                    Height = 6,
                    Fill = ThemeHelper.Brush(p.Ok),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(dot, 2);
                row.Children.Add(dot);
            }

            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Height = 42,
                MinHeight = 42,
                Padding = new Thickness(10, 0, 10, 0),
                Content = row,
            };
            if (isCfg)
            {
                btn.Background = ThemeHelper.Brush(tc.Soft);
                btn.BorderBrush = ThemeHelper.Brush(tc.Edge);
            }
            ToolTipService.SetToolTip(btn, L10n.T(CloudVoiceService.ProviderHelp(prCap)));
            btn.Click += (_, _) =>
            {
                if (isFree && !isCfg)
                {
                    if (prCap == CloudTtsProvider.Edge) _library.Secrets.Set("tts.edge.dismissed", "");
                    if (prCap == CloudTtsProvider.Free) _library.Secrets.Set("tts.free.dismissed", "");
                    _library.SavePrefs();
                    BroadcastVoiceWithoutSelfRefresh();
                    dialogOpen = false;
                    dlgRef?.Hide();
                    ShowSettingsSavedToast($"已重新开启「{CloudVoiceService.ProviderDisplayName(prCap, _library.Prefs)}」");
                    RenderActivePage();
                    return;
                }
                chosenAfterClose = prCap;
                dialogOpen = false;
                dlgRef?.Hide();
            };
            return btn;
        }

        void RebuildCatalog()
        {
            if (!dialogOpen) return;
            catalogStack.Children.Clear();
            string[] terms = (searchBox.Text ?? "").Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries);

            CloudTtsProvider[] domesticGroup =
            [
                CloudTtsProvider.Edge,
                CloudTtsProvider.Free,
                CloudTtsProvider.Volcengine,
                CloudTtsProvider.Xiaomi,
                CloudTtsProvider.Moss,
                CloudTtsProvider.SiliconFlow,
                CloudTtsProvider.DashScope,
                CloudTtsProvider.MiniMax,
            ];
            CloudTtsProvider[] globalGroup =
            [
                CloudTtsProvider.Fish,
                CloudTtsProvider.Gemini,
                CloudTtsProvider.Azure,
                CloudTtsProvider.OpenAi,
                CloudTtsProvider.ElevenLabs,
                CloudTtsProvider.Deepgram,
            ];
            CloudTtsProvider[] localGroup =
            [
                CloudTtsProvider.VoiceStudio,
                CloudTtsProvider.Voicebox,
                CloudTtsProvider.MlxAudio,
                CloudTtsProvider.Speaches,
            ];

            int totalRendered = 0;
            void AddGridGroup(string title, CloudTtsProvider[] group)
            {
                var matched = group.Where(x => Matches(x, terms)).ToList();
                if (matched.Count == 0) return;
                totalRendered += matched.Count;

                catalogStack.Children.Add(new TextBlock
                {
                    Text = L10n.T(title),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(2, catalogStack.Children.Count == 0 ? 0 : 2, 0, -2),
                });

                var grid = new Grid { ColumnSpacing = 7, RowSpacing = 6 };
                for (int c = 0; c < 3; c++)
                    grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int rows = (matched.Count + 2) / 3;
                for (int r = 0; r < rows; r++)
                    grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                for (int i = 0; i < matched.Count; i++)
                {
                    var tile = MakeTile(matched[i]);
                    Grid.SetRow(tile, i / 3);
                    Grid.SetColumn(tile, i % 3);
                    grid.Children.Add(tile);
                }
                catalogStack.Children.Add(grid);
            }

            AddGridGroup("免费在线与国内云端", domesticGroup);
            AddGridGroup("海外云端", globalGroup);
            AddGridGroup("本机与局域网", localGroup);

            if (totalRendered == 0)
            {
                catalogStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("没找到匹配的声音来源。点下方「自定义语音接口」可接任意 OpenAI 兼容语音服务"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 28, 0, 28),
                    TextWrapping = TextWrapping.Wrap,
                });
            }
        }

        searchBox.TextChanged += (_, _) => RebuildCatalog();
        RebuildCatalog();

        var customFooterRow = new Grid { ColumnSpacing = 8 };
        customFooterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        customFooterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        customFooterRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var plusIcon = YYIcons.Make("plus", 14, ThemeHelper.Brush(tc.Accent));
        Grid.SetColumn(plusIcon, 0);
        customFooterRow.Children.Add(plusIcon);

        var customLbl = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        customLbl.Children.Add(new TextBlock
        {
            Text = L10n.T("自定义语音接口"),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        });
        customLbl.Children.Add(new TextBlock
        {
            Text = L10n.T("GPT-SoVITS、Kokoro、Fish /v1/tts 或局域网 /v1/audio/speech"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        Grid.SetColumn(customLbl, 1);
        customFooterRow.Children.Add(customLbl);

        var chevron = YYIcons.Make("chevron-right", 12, ThemeHelper.Brush(p.T3));
        Grid.SetColumn(chevron, 2);
        customFooterRow.Children.Add(chevron);

        var customBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Height = 40,
            MinHeight = 40,
            Padding = new Thickness(12, 0, 12, 0),
            Content = customFooterRow,
        };
        customBtn.Click += (_, _) =>
        {
            chosenAfterClose = CloudTtsProvider.Local;
            dialogOpen = false;
            dlgRef?.Hide();
        };

        var root = new StackPanel { Spacing = 8, Padding = new Thickness(20, 14, 20, 14) };
        root.Children.Add(YYChrome.MakeDialogHeader(
            L10n.T("添加声音来源"),
            L10n.T("绿点表示免密钥、已就绪、本机运行或可复用书伴密钥"),
            () => { dialogOpen = false; dlgRef?.Hide(); },
            dark,
            titleSize: 16));
        root.Children.Add(searchBox);
        root.Children.Add(new ScrollViewer
        {
            MaxHeight = 430,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = catalogStack,
        });
        root.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        root.Children.Add(customBtn);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 560, root, tint: _library.Prefs.Tint);
        dlgRef.Closed += (_, _) => dialogOpen = false;
        dlgRef.Opened += (_, _) =>
        {
            searchBox.Focus(FocusState.Programmatic);
            _ = Task.Run(async () =>
            {
                try
                {
                    bool changed = await LocalVoiceProbe.Shared.ScanAllAsync(_library);
                    if (changed && !_disposed)
                    {
                        _uiQueue.TryEnqueue(() =>
                        {
                            if (!dialogOpen || _disposed) return;
                            RebuildCatalog();
                        });
                    }
                }
                catch { }
            });
        };
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);

        if (chosenAfterClose is { } picked && !_disposed)
            await ShowVoiceProviderConfigDialogAsync(picked, dark);
    }
}
