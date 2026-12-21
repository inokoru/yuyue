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

        var keepHairlineSw = new ToggleSwitch { IsOn = _library.Prefs.KeepProgressHairline, MinWidth = 0 };
        keepHairlineSw.Toggled += (_, _) =>
        {
            _library.Prefs.KeepProgressHairline = keepHairlineSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        var keepHairlineCard = new FluentSettingsCard(
            "底部保留进度细线",
            "隐藏底部进度后，在页面底边保留一条极细的进度线",
            "minus",
            keepHairlineSw,
            dark: dark)
        {
            Visibility = _library.Prefs.HideReaderFooter ? Visibility.Visible : Visibility.Collapsed,
        };

        var hideFooterSw = new ToggleSwitch { IsOn = _library.Prefs.HideReaderFooter, MinWidth = 0 };
        hideFooterSw.Toggled += (_, _) =>
        {
            _library.Prefs.HideReaderFooter = hideFooterSw.IsOn;
            _library.SavePrefs();
            keepHairlineCard.Visibility = hideFooterSw.IsOn ? Visibility.Visible : Visibility.Collapsed;
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "隐藏底部进度",
            "隐藏底栏与右下角进度角标，只保留纯粹书页",
            "eye-slash",
            hideFooterSw,
            dark: dark));
        PageBodyStack.Children.Add(keepHairlineCard);

        var hideChapterMetaSw = new ToggleSwitch { IsOn = _library.Prefs.HideChapterMeta, MinWidth = 0 };
        hideChapterMetaSw.Toggled += (_, _) =>
        {
            _library.Prefs.HideChapterMeta = hideChapterMetaSw.IsOn;
            _library.SavePrefs();
            BroadcastReaderSettingsWithoutSelfRefresh();
        };
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "隐藏每章读/听时间",
            "隐藏章节标题下方的“约 X 分钟读完 / 听完”估算",
            "doc-lines",
            hideChapterMetaSw,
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
            "highlighter",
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
        var enFollowInfo = ResolveBookVoiceDisplay(_library.Prefs.VoiceIdEn, isEnglish: true);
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

        var foreignVoiceMenu = new MenuFlyout();
        var followItem = new ToggleMenuFlyoutItem
        {
            Text = L10n.T("跟随朗读设置"),
            IsChecked = foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.FollowReading,
        };
        followItem.Click += (_, _) =>
        {
            _library.Prefs.ForeignVoiceId = "";
            _library.SavePrefs();
            BroadcastForeignPrefsWithoutSelfRefresh();
            RenderActivePage();
        };
        foreignVoiceMenu.Items.Add(followItem);

        var systemItem = new ToggleMenuFlyoutItem
        {
            Text = L10n.T("系统自带语音"),
            IsChecked = foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.System,
        };
        systemItem.Click += (_, _) =>
        {
            _library.Prefs.ForeignVoiceId = AudioPlayer.ForeignVoiceSystemSentinel;
            _library.SavePrefs();
            BroadcastForeignPrefsWithoutSelfRefresh();
            RenderActivePage();
        };
        foreignVoiceMenu.Items.Add(systemItem);
        foreignVoiceMenu.Items.Add(new MenuFlyoutSeparator());

        var pickSpecificItem = new MenuFlyoutItem
        {
            Text = L10n.T("指定其他音色…"),
        };
        pickSpecificItem.Click += async (_, _) =>
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            _settingsPreviewSeq++;
            _settingsPreviewingLang = null;
            AudioPlayer.StopActivePreview();
            await Yuyue.UI.Reader.ReaderPaneView.ShowVoicePickerDialogAsync(
                xr,
                _library,
                L10n.T("查词发音音色"),
                foreignVoiceMode == AudioPlayer.ForeignWordVoiceMode.Explicit ? foreignVoicePref : "",
                vid =>
                {
                    _library.Prefs.ForeignVoiceId = DramaSynthService.NormalizeVoiceId(vid) ?? vid;
                    _library.SavePrefs();
                    BroadcastForeignPrefsWithoutSelfRefresh();
                    RenderActivePage();
                },
                darkOverride: dark,
                languageFilter: "en");
        };
        foreignVoiceMenu.Items.Add(pickSpecificItem);
        UiTypography.ApplyFlyout(foreignVoiceMenu);

        var foreignVoiceBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            Content = $"{L10n.T("换声音")} ▾",
            Flyout = foreignVoiceMenu,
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
            ? (capIsland ? L10n.T("刘海灵动岛 · 贴顶悬浮与快捷调速") : $"{L10n.T(capMeta.Name)} · {L10n.T(capMeta.Tag)}")
            : L10n.T("自由浮卡与刘海灵动岛，支持 17 款同步书词样式");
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
                var res = await MultiTranslateClient.Shared.ExecuteAsync(prov, _library.GetTranslateCredentials(prov.Id), ["Hello world"], "en", "zh-Hans");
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
                ? L10n.Tr($"已就绪（{kokoroTotal} 款离线音色）", $"Ready ({kokoroTotal} offline voices)")
                : kokoroDl
                    ? $"{L10n.T("下载中")} {(int)Math.Round(_library.Kokoro.DownloadProgress * 100)}%"
                    : kokoroFail
                        ? L10n.T("重试下载 (125 MB)")
                        : L10n.T("下载离线模型 (125 MB)");
            _kokoroBtn.IsEnabled = !kokoroOk && !kokoroDl;
            if (_kokoroCancelBtn is not null)
                _kokoroCancelBtn.Visibility = kokoroDl ? Visibility.Visible : Visibility.Collapsed;
            _kokoroCard.Description = kokoroOk
                ? L10n.Tr($"已完成安装，{kokoroZh} 款中文 + {kokoroEn} 款英文高自然度音色断网直用", $"Installed — {kokoroZh} Chinese + {kokoroEn} English natural voices ready offline")
                : (kokoroDl || kokoroFail) && !string.IsNullOrWhiteSpace(_library.Kokoro.StatusMessage)
                    ? _library.Kokoro.StatusMessage
                    : "免费、离线、接近真人的本地神经网络朗读模型";
        }

        if (_liveVoiceCard is not null && _liveVoiceBtn is not null)
        {
            bool liveOk = _library.LiveVoice.IsReady;
            bool liveDl = _library.LiveVoice.State == LiveVoiceStateKind.Downloading;
            bool liveFail = _library.LiveVoice.State == LiveVoiceStateKind.Failed;
            var desiredLiveStyle = (Style)Application.Current.Resources[(liveOk || liveDl) ? "YYFluentButtonStyle" : "YYFluentAccentButtonStyle"];
            if (!ReferenceEquals(_liveVoiceBtn.Style, desiredLiveStyle))
                _liveVoiceBtn.Style = desiredLiveStyle;
            _liveVoiceBtn.Content = liveOk
                ? L10n.T("已就绪")
                : liveDl
                    ? $"{L10n.T("下载中")} {(int)Math.Round(_library.LiveVoice.DownloadProgress * 100)}%"
                    : liveFail
                        ? L10n.T("重试下载 (163 MB)")
                        : L10n.T("下载离线模型 (163 MB)");
            _liveVoiceBtn.IsEnabled = !liveOk && !liveDl;
            if (_liveVoiceCancelBtn is not null)
                _liveVoiceCancelBtn.Visibility = liveDl ? Visibility.Visible : Visibility.Collapsed;
            _liveVoiceCard.Description = liveOk
                ? "已完成安装，支持本地离线声音克隆合成与内置情感音色包"
                : (liveDl || liveFail) && !string.IsNullOrWhiteSpace(_library.LiveVoice.StatusMessage)
                    ? _library.LiveVoice.StatusMessage
                    : "免费、离线驱动声音克隆与高表现力情感朗读（模型 + 音色包共约 163 MB）";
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
                ? "当前设备暂不支持该高精度识别引擎，将自动使用轻量离线识别"
                : cohereOk
                    ? $"14 语通用离线识别模型已就绪（约 {sizeLabel} · 粤语自动回退 SenseVoice）"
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
            string kokoroStatus = _library.Kokoro.IsInstalled
                ? "已安装 (125 MB)"
                : _library.Kokoro.State == KokoroStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.Kokoro.DownloadProgress * 100)}%"
                    : "未下载";
            string liveStatus = _library.LiveVoice.IsReady
                ? "已安装 (163 MB)"
                : _library.LiveVoice.State == LiveVoiceStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(_library.LiveVoice.DownloadProgress * 100)}%"
                    : "未下载";
            long cohereInstalledBytes = Speech.CohereListener.InstalledTotalBytes(_library.DataDir);
            string cohereSizeText = cohereInstalledBytes >= 1024L * 1024L * 1024L
                ? $"{cohereInstalledBytes / (1024.0 * 1024.0 * 1024.0):0.0} GB"
                : $"{Math.Max(1, (int)Math.Round(cohereInstalledBytes / (1024.0 * 1024.0)))} MB";
            string cohereStatus = cohereInstalledBytes > 0
                ? $"已安装 ({cohereSizeText})"
                : Speech.CohereListener.State == Speech.CohereStateKind.Downloading
                    ? $"下载中 {(int)Math.Round(Speech.CohereListener.DownloadProgress * 100)}%"
                    : "未下载";
            _storageModelsCard.Description = $"语阅离线语音：{kokoroStatus} · 角色与克隆：{liveStatus} · Cohere 2.0 识别：{cohereStatus} · 音效库：{(SoundLibraryService.IsInstalled(_library.DataDir) ? "已安装" : "未安装")}";
        }
    }

    private string? _settingsPreviewingLang;
    private int _settingsPreviewSeq;

    private (string DisplayLabel, string? BrandId, string FallbackIcon, string EffectiveVoiceId, string? ActiveSourceKey) ResolveBookVoiceDisplay(string? prefVoiceId, bool isEnglish)
    {
        string raw = (prefVoiceId ?? "").Trim();
        string norm = DramaSynthService.NormalizeVoiceId(raw) ?? raw;
        var allOpts = AudioPlayer.GetAllVoiceOptions(_library);

        if (!string.IsNullOrEmpty(norm))
        {
            var hit = allOpts.FirstOrDefault(v =>
                string.Equals(v.Id, raw, StringComparison.OrdinalIgnoreCase)
                || string.Equals(DramaSynthService.NormalizeVoiceId(v.Id) ?? v.Id, norm, StringComparison.OrdinalIgnoreCase));
            if (hit is not null)
            {
                string? brand = hit.Kind == SpeechVoiceKind.Cloud && CloudVoiceService.TryParseFullId(hit.Id, out var cp, out _)
                    ? CloudVoiceEntry.ProviderKey(cp)
                    : null;
                string srcKey = hit.Kind is SpeechVoiceKind.Kokoro or SpeechVoiceKind.BuiltinCard or SpeechVoiceKind.BookCard
                    ? "kokoro"
                    : hit.Kind == SpeechVoiceKind.ClonedCard
                        ? "cloned"
                        : brand is not null ? $"cloud.{brand}" : "system";
                string glyph = hit.Kind == SpeechVoiceKind.ClonedCard ? "mic" : (brand is not null ? "cloud" : "wave");
                return (hit.Label.TrimStart('✦', '☁', ' '), brand, glyph, hit.Id, srcKey);
            }
        }

        // Auto fallback resolution matching AudioPlayer.SetVoice("") exact priority: Kokoro -> LiveVoice -> Free -> Edge -> System
        string lang = isEnglish ? "en" : "zh-Hans";
        if (_library.Kokoro.IsInstalled && _library.Kokoro.DefaultNarrator(lang) is { } kDef)
            return ($"{L10n.T("自动")} · {kDef.Name}（Kokoro 离线）", null, "wave", kDef.Id, "kokoro");
        if (_library.LiveVoice.IsReady && DramaSynthService.DefaultNarratorCard(_library, lang) is { } liveDef)
            return ($"{L10n.T("自动")} · {liveDef.Name}（{L10n.T("离线人声")}）", null, "wave", liveDef.Id, "kokoro");
        if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Free))
        {
            bool preferUk = isEnglish && string.Equals(_library.Prefs.ForeignAccent, "uk", StringComparison.OrdinalIgnoreCase);
            string freeId = isEnglish ? (preferUk ? "en_uk" : "en_us") : "zh_baidu";
            string defFree = $"cloud.free.{freeId}";
            string fullName = CloudVoiceService.FreeBuiltinVoices
                .FirstOrDefault(v => string.Equals(v.Id, freeId, StringComparison.OrdinalIgnoreCase)).Name;
            string defName = !string.IsNullOrEmpty(fullName) ? fullName.Split(" · ")[0] : freeId;
            return ($"{L10n.T("自动")} · {defName}（{L10n.T("百度在线语音")}）", null, "wave", defFree, "cloud.free");
        }
        if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Edge))
        {
            string defEdge = isEnglish ? "cloud.edge.en-US-JennyNeural" : "cloud.edge.zh-CN-XiaoxiaoNeural";
            string defName = isEnglish ? "Jenny (US Natural)" : "晓晓 · 温暖自然女声";
            return ($"{L10n.T("自动")} · {defName}（{L10n.T("微软 Edge")}）", "edge", "cloud", defEdge, "cloud.edge");
        }
        return ($"{L10n.T("自动")} · {L10n.T("系统语音")}", null, "headphones", "", "system");
    }

    private void BuildListeningPage(bool dark)
    {
        var pVoice = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        // 1. Default Book Voices & Speech Rate
        PageBodyStack.Children.Add(MakeSectionHeader("默认声音与语速", dark, first: true));

        var zhInfo = ResolveBookVoiceDisplay(_library.Prefs.VoiceId, isEnglish: false);
        var enInfo = ResolveBookVoiceDisplay(_library.Prefs.VoiceIdEn, isEnglish: true);

        FluentSettingsCard MakeDefaultBookVoiceCard(
            string cardTitle,
            bool isEnglish,
            (string DisplayLabel, string? BrandId, string FallbackIcon, string EffectiveVoiceId, string? ActiveSourceKey) info,
            string? curPrefId,
            Action<string> onSaveVoice)
        {
            string langTag = isEnglish ? "en" : "zh";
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
                    string sample = Yuyue.UI.Reader.ReaderPaneView.PickDailyAuditionQuote(isEnglish);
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
                    L10n.T(isEnglish ? "英文书声音" : "中文书声音"),
                    curPrefId,
                    vid =>
                    {
                        onSaveVoice(DramaSynthService.NormalizeVoiceId(vid) ?? vid);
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

        PageBodyStack.Children.Add(MakeDefaultBookVoiceCard(
            "中文书",
            isEnglish: false,
            zhInfo,
            _library.Prefs.VoiceId,
            vid => _library.Prefs.VoiceId = vid));

        PageBodyStack.Children.Add(MakeDefaultBookVoiceCard(
            "英文书",
            isEnglish: true,
            enInfo,
            _library.Prefs.VoiceIdEn,
            vid => _library.Prefs.VoiceIdEn = vid));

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
            Text = $"{L10n.T("声音来源")} ({activeSources.Count + 1})",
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
            if (zhInfo.ActiveSourceKey == sourceKey) used.Add(L10n.T("中文书"));
            if (enInfo.ActiveSourceKey == sourceKey) used.Add(L10n.T("英文书"));
            return used.Count > 0 ? $" · {L10n.T("当前用于")} {string.Join(" / ", used)}" : "";
        }

        async Task OpenSourceAuditionAsync(string sourceKey, string sourceTitle)
        {
            if (RootGrid.XamlRoot is not { } xr) return;
            await Yuyue.UI.Reader.ReaderPaneView.ShowVoicePickerDialogAsync(
                xr,
                _library,
                $"{sourceTitle} · {L10n.T("试听音色")}",
                _library.Prefs.VoiceId,
                vid =>
                {
                    string norm = DramaSynthService.NormalizeVoiceId(vid) ?? vid;
                    var hit = AudioPlayer.GetAllVoiceOptions(_library).FirstOrDefault(x => string.Equals(x.Id, vid, StringComparison.OrdinalIgnoreCase));
                    bool isEnVoice = (hit?.Language ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase);
                    if (isEnVoice) _library.Prefs.VoiceIdEn = norm;
                    else _library.Prefs.VoiceId = norm;
                    _library.SavePrefs();
                    BroadcastVoiceWithoutSelfRefresh();
                    ShowSettingsSavedToast(isEnVoice ? "已设为英文书默认声音" : "已设为中文书默认声音");
                    RenderActivePage();
                },
                darkOverride: dark,
                languageFilter: "all",
                initialSourceFilter: sourceKey);
        }

        // Kokoro offline neural voice source card
        var kokoroActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var kokoroBtn = new Button();
        kokoroBtn.Click += (_, _) =>
        {
            _ = _library.Kokoro.DownloadAsync();
            _ownerWindow.ShowToast("正在后台下载语阅离线语音…");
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
            "语阅离线语音（Kokoro）",
            "免费、离线、接近真人的本地神经网络朗读模型",
            "wave",
            kokoroActs,
            onClick: _library.Kokoro.IsInstalled ? () => _ = OpenSourceAuditionAsync("kokoro", L10n.T("语阅离线语音")) : null,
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

        // 3. Clones & Drama Cast Section
        PageBodyStack.Children.Add(MakeSectionHeader("克隆与演播", dark));

        var liveActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var liveBtn = new Button();
        liveBtn.Click += (_, _) =>
        {
            _ = _library.LiveVoice.DownloadAsync();
            _ownerWindow.ShowToast("正在后台下载角色与克隆语音包…");
            UpdateVoiceModelCards();
        };
        var liveCancelBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Content = L10n.T("取消"),
            Visibility = Visibility.Collapsed,
        };
        liveCancelBtn.Click += (_, _) =>
        {
            _library.LiveVoice.CancelDownload();
            UpdateVoiceModelCards();
        };
        liveActs.Children.Add(liveBtn);
        liveActs.Children.Add(liveCancelBtn);
        var liveCard = new FluentSettingsCard(
            "角色与克隆模型",
            "免费、离线驱动声音克隆与高表现力情感朗读（模型 + 音色包共约 163 MB）",
            "mic",
            liveActs,
            dark: dark);
        _liveVoiceCard = liveCard;
        _liveVoiceBtn = liveBtn;
        _liveVoiceCancelBtn = liveCancelBtn;
        PageBodyStack.Children.Add(liveCard);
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
            PageBodyStack.Children.Add(new FluentSettingsCard(vcCap.Name, string.IsNullOrWhiteSpace(vcCap.Description) ? vcCap.Lang : vcCap.Description, "wave", detBtn, dark: dark));
        }

        // Drama Sound Effects Library card
        bool sfxOk = SoundLibraryService.IsInstalled(_library.DataDir);
        var sfxPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var sfxImportBtn = new Button { Style = (Style)Application.Current.Resources["YYFluentButtonStyle"], Content = YYChrome.MakeOpenContent("导入本地音效包", dark) };
        sfxImportBtn.Click += async (_, _) =>
        {
            if (DramaSynthService.TemporarilyUnavailable)
            {
                var (title, message) = DramaSynthService.GetUnavailableNotice(DramaUnavailableFeature.DramaMode);
                await YYChrome.ShowNoticeAsync(RootGrid.XamlRoot, dark, title, message, tint: _library.Prefs.Tint);
                return;
            }
            string? zip = await NativePickerHelper.PickSingleFileAsync(_ownerWindow, [".zip"]);
            if (!string.IsNullOrEmpty(zip))
            {
                try
                {
                    uint cnt = await SoundLibraryService.ImportLocalZipAsync(_library.Core, _library.DataDir, zip);
                    _ownerWindow.ShowToast($"已导入声剧音效库（{cnt} 条音效）");
                    RenderActivePage();
                }
                catch (Exception ex) { _ownerWindow.ShowToast(UserErrorFormatter.Format(ex, "导入音效包失败，请确认压缩包完整后重试")); }
            }
        };
        sfxPanel.Children.Add(sfxImportBtn);
        if (sfxOk)
        {
            var sfxDelBtn = new Button { Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"], Content = L10n.T("清理"), Foreground = ThemeHelper.Brush(pVoice.Danger) };
            sfxDelBtn.Click += (_, _) => { SoundLibraryService.DeleteLibrary(_library.DataDir); RenderActivePage(); };
            sfxPanel.Children.Add(sfxDelBtn);
        }
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "声剧环境音效库",
            sfxOk ? "已安装环境拟音库，多人演播时自动配声" : "可选扩展包：为声剧演播提供翻书、雨声、风声等拟音",
            "cast",
            sfxPanel,
            dark: dark));

        // 3.5 Offline ASR (Cohere Transcribe 2.0 Nano/Full + Silero VAD + Sortformer Diarize + SenseVoice)
        var curTier = Speech.CohereListener.ActiveTier(_library);
        Speech.CohereListener.RefreshState(_library.DataDir, curTier);
        PageBodyStack.Children.Add(MakeSectionHeader("离线语音识别", dark));
        string curAsrEngine = string.IsNullOrWhiteSpace(_library.Prefs.AsrEngine) ? "auto" : _library.Prefs.AsrEngine;
        var asrEngineSeg = YYChrome.MakeSegmentedBar(
            [("auto", "自动"), ("cohere", "Cohere 2.0"), ("sensevoice", "SenseVoice")],
            curAsrEngine,
            s =>
            {
                _library.Prefs.AsrEngine = s;
                _library.SavePrefs();
                RenderActivePage();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        PageBodyStack.Children.Add(new FluentSettingsCard(
            "识别引擎",
            "自动模式下优先使用 Cohere 2.0（首次按需下载；粤语与 ARM64 设备自动使用 SenseVoice）",
            "waveform",
            asrEngineSeg,
            dark: dark));

        if (Speech.CohereListener.RuntimeAvailable() && Speech.CohereListener.FullTierSupported && !string.Equals(curAsrEngine, "sensevoice", StringComparison.OrdinalIgnoreCase))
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
            BroadcastVoiceWithoutSelfRefresh();
            dlgRef?.Hide();
            RenderActivePage();
        };

        Grid.SetColumn(testBtn, 0);
        Grid.SetColumn(saveBtn, 1);
        foot.Children.Add(testBtn);
        foot.Children.Add(saveBtn);
        body.Children.Add(foot);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 460, body, tint: _library.Prefs.Tint);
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
            _library.Prefs.FishCatalogMeta.Remove(pKey);
        }
        _library.SavePrefs();
        BroadcastVoiceWithoutSelfRefresh();
    }

    private static string VoiceProviderSearchAliases(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Edge => "microsoft 微软 edge 晓晓 云希 免费 免key",
        CloudTtsProvider.Free => "baidu 百度 fanyi 翻译 free 在线 免费 公共 免key",
        CloudTtsProvider.Volcengine => "volcengine doubao 豆包 火山 字节 bytedance",
        CloudTtsProvider.Xiaomi => "xiaomi mimo 小米 限时免费",
        CloudTtsProvider.SiliconFlow => "siliconflow 硅基 cosyvoice",
        CloudTtsProvider.DashScope => "dashscope 阿里 百炼 千问 qwen aliyun",
        CloudTtsProvider.MiniMax => "minimax 海螺 稀宇",
        CloudTtsProvider.Fish => "fish audio fishspeech openaudio s1 s2 s3 drama",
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
                CloudTtsProvider.SiliconFlow,
                CloudTtsProvider.DashScope,
                CloudTtsProvider.MiniMax,
            ];
            CloudTtsProvider[] globalGroup =
            [
                CloudTtsProvider.Fish,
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
