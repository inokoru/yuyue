using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.Web.WebView2.Core;
using Windows.Storage.Pickers;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.UI.Controls;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Settings;

public sealed partial class SettingsView
{
    private WebView2? _captionPreviewWeb;
    private bool _captionPreviewReady;
    private bool _isTabActive = true;
    private bool _hostWindowHidden;
    private bool? _captionLightPreview;
    private string _captionTab = "style";
    private bool _captionPickerExpanded;
    private string _captionPickerQuery = "";
    private CaptionBookFilter _captionPickerFilter = CaptionBookFilter.All;
    private string? _captionLastPreviewImgKey;

    private static readonly (string Name, string Hex)[] CaptionCustomBgSwatches =
    [
        ("夜墨", "#181B24"),
        ("深黛", "#243242"),
        ("松青", "#1D3127"),
        ("暮紫", "#2C2338"),
        ("陶褐", "#3A2B24"),
        ("暖笺", "#F6EFE2"),
        ("月白", "#EEF2F7"),
        ("竹素", "#E7EFE8"),
    ];

    private static readonly (string Name, string Hex)[] CaptionAccentSwatches =
    [
        ("默认", ""),
        ("烟青", "#3D566E"),
        ("松翠", "#31C27C"),
        ("天青", "#5B9BD5"),
        ("琥珀", "#D99B43"),
        ("梅红", "#C76B7E"),
        ("素银", "#8FA9C2"),
    ];

    private void UpdateCaptionPreviewVisibility()
    {
        if (_captionPreviewWeb is null) return;
        bool hidden = _hostWindowHidden || !_isTabActive;
        _captionPreviewWeb.Visibility = hidden ? Visibility.Collapsed : Visibility.Visible;
    }

    private void DisposeCaptionPreview()
    {
        var web = _captionPreviewWeb;
        bool ready = _captionPreviewReady;
        _captionPreviewWeb = null;
        _captionPreviewReady = false;
        _captionLastPreviewImgKey = null;
        if (web is null) return;
        if (ready)
        {
            try { _ = web.CoreWebView2?.ExecuteScriptAsync("window.yyCaption&&window.yyCaption.setDemo(false);"); } catch { }
        }
        try { web.Close(); } catch { }
    }

    private void BuildToolsCaptionPage(bool dark)
    {
        DisposeCaptionPreview();
        var service = DesktopCaptionService.Shared;
        service.RefreshCatalogInBackground();
        bool isIsland = service.PresentationMode == CaptionPresentationMode.Island;
        if (_captionTab is not ("style" or "typography" or "behavior"))
            _captionTab = "style";
        var p = ThemeHelper.Palette(dark);
        var accent = service.AppAccent(dark);
        bool lightPreview = _captionLightPreview ?? !dark;

        string ToggleCaptionLabel() => L10n.T(isIsland
            ? (App.CurrentApp.IsDesktopCaptionOpen ? "隐藏灵动岛" : "显示灵动岛")
            : (App.CurrentApp.IsDesktopCaptionOpen ? "隐藏桌面浮窗" : "在桌面显示浮窗"));

        // Top navigation bar (VoiceSource-aligned): back + [自由浮卡 | 顶部灵动岛] + quick overlay toggle & master switch
        var topBar = new Grid { Margin = new Thickness(0, 0, 0, 2) };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var backBtn = MakeToolsBackButton();
        backBtn.Margin = new Thickness(0);
        var topLeft = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
        };
        topLeft.Children.Add(backBtn);
        topLeft.Children.Add(BuildCaptionPresentationTabs(service, dark));
        topBar.Children.Add(topLeft);

        var topRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        var toggleFloatBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 30,
            MinHeight = 30,
            Padding = new Thickness(12, 0, 12, 0),
            Content = ToggleCaptionLabel(),
        };
        toggleFloatBtn.Click += (_, _) =>
        {
            App.CurrentApp.ToggleDesktopCaption();
            toggleFloatBtn.Content = ToggleCaptionLabel();
        };
        var enableSw = new ToggleSwitch
        {
            IsOn = service.Settings.Enabled,
            MinWidth = 0,
            OnContent = null,
            OffContent = null,
            VerticalAlignment = VerticalAlignment.Center,
        };
        enableSw.Toggled += (_, _) =>
        {
            service.UpdateSettings(s => s with { Enabled = enableSw.IsOn });
            if (enableSw.IsOn)
            {
                if (!App.CurrentApp.IsDesktopCaptionOpen) App.CurrentApp.ShowDesktopCaption();
            }
            else
            {
                App.CurrentApp.CloseDesktopCaption();
            }
            toggleFloatBtn.Content = ToggleCaptionLabel();
        };
        topRight.Children.Add(toggleFloatBtn);
        topRight.Children.Add(enableSw);
        Grid.SetColumn(topRight, 2);
        topBar.Children.Add(topRight);
        PageBodyStack.Children.Add(topBar);

        // Live 样张 Preview Card
        var previewWeb = new WebView2
        {
            Height = DesktopCaptionService.GetStyleMeta(service.Settings.Style).IsVertical ? 210 : 142,
            DefaultBackgroundColor = Colors.Transparent,
        };
        _captionPreviewWeb = previewWeb;
        _captionPreviewReady = false;
        UpdateCaptionPreviewVisibility();

        var previewBgImageHost = new Grid { IsHitTestVisible = false };
        var previewBgVeil = new Border { IsHitTestVisible = false };
        var previewLayers = new Grid();
        previewLayers.Children.Add(previewBgImageHost);
        previewLayers.Children.Add(previewBgVeil);
        var previewWebWrap = new Border
        {
            Padding = new Thickness(12, 8, 12, 8),
            Child = previewWeb,
        };
        previewLayers.Children.Add(previewWebWrap);

        var previewCard = new Border
        {
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Child = previewLayers,
        };
        var previewScene = new Border
        {
            CornerRadius = new CornerRadius(10, 10, 0, 0),
            Padding = new Thickness(14),
            Child = previewCard,
        };

        var previewMetaText = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };

        Color PreviewSceneBg(bool light) =>
            light ? ThemeHelper.Palette(false).Inset : Color.FromArgb(255, 22, 20, 18);

        Color BlendOver(Color fg, Color bg)
        {
            double a = fg.A / 255.0;
            byte r = (byte)Math.Clamp((int)Math.Round(fg.R * a + bg.R * (1.0 - a)), 0, 255);
            byte g = (byte)Math.Clamp((int)Math.Round(fg.G * a + bg.G * (1.0 - a)), 0, 255);
            byte b = (byte)Math.Clamp((int)Math.Round(fg.B * a + bg.B * (1.0 - a)), 0, 255);
            return Color.FromArgb(255, r, g, b);
        }

        Color PreviewCardBorder(bool sysDark, bool backdropDark) => service.Backdrop switch
        {
            CaptionBackdropPreset.Paper => Color.FromArgb(46, 124, 90, 56),
            CaptionBackdropPreset.Pine => Color.FromArgb(44, 214, 236, 224),
            CaptionBackdropPreset.Indigo => Color.FromArgb(44, 186, 216, 255),
            CaptionBackdropPreset.Obsidian => Color.FromArgb(34, 255, 255, 255),
            CaptionBackdropPreset.Custom => backdropDark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(34, 24, 24, 27),
            _ => ThemeHelper.Palette(sysDark).Line,
        };

        Color SyncPreviewSurface()
        {
            bool sysDark = !lightPreview;
            var scene = PreviewSceneBg(lightPreview);
            var rawSurf = DesktopCaptionService.BackdropSurfaceColor(service.Backdrop, sysDark, service.BackdropOpacity, service.CustomBgColorHex);
            var surface = BlendOver(rawSurf, scene);
            bool backdropDark = service.IsEffectiveBackdropDark(sysDark);

            previewScene.Background = new SolidColorBrush(scene);
            previewCard.Background = new SolidColorBrush(surface);
            previewCard.BorderBrush = new SolidColorBrush(PreviewCardBorder(sysDark, backdropDark));

            bool hasImg = service.HasBgImage;
            if (hasImg)
            {
                string imgKey = $"{service.BgImage}|{service.BgImageMode}|{service.BgImageOpacity:0.00}";
                if (!string.Equals(_captionLastPreviewImgKey, imgKey, StringComparison.Ordinal))
                {
                    _captionLastPreviewImgKey = imgKey;
                    previewBgImageHost.Children.Clear();
                    var el = CustomPaperDialog.BuildPaperImageBackdrop(_library, service.BgImage, service.BgImageMode, service.BgImageOpacity, decodeWidth: 720);
                    if (el is not null) previewBgImageHost.Children.Add(el);
                }
                previewBgImageHost.Visibility = Visibility.Visible;
                previewBgVeil.Background = new SolidColorBrush(backdropDark
                    ? Color.FromArgb(68, 12, 14, 18)
                    : Color.FromArgb(68, 252, 250, 246));
                previewBgVeil.Visibility = Visibility.Visible;
                if (previewWeb.DefaultBackgroundColor != Colors.Transparent)
                    previewWeb.DefaultBackgroundColor = Colors.Transparent;
            }
            else
            {
                if (_captionLastPreviewImgKey is not null)
                {
                    _captionLastPreviewImgKey = null;
                    previewBgImageHost.Children.Clear();
                }
                previewBgImageHost.Visibility = Visibility.Collapsed;
                previewBgVeil.Visibility = Visibility.Collapsed;
                if (previewWeb.DefaultBackgroundColor != surface)
                    previewWeb.DefaultBackgroundColor = surface;
            }

            var styleMeta = DesktopCaptionService.GetStyleMeta(service.Settings.Style);
            string bgName = hasImg
                ? $"{DesktopCaptionService.BackdropName(service.Backdrop)} + {L10n.T("图片")}"
                : DesktopCaptionService.BackdropName(service.Backdrop);
            previewMetaText.Text = isIsland
                ? $"{L10n.T("顶部灵动岛")} · {bgName}"
                : $"{L10n.T(styleMeta.Name)} · {bgName} · {service.Settings.FontSize}px";
            previewWeb.Height = styleMeta.IsVertical ? 210 : 142;
            return surface;
        }

        async Task RefreshPreviewAsync()
        {
            if (_disposed || !ReferenceEquals(_captionPreviewWeb, previewWeb)) return;
            var surface = SyncPreviewSurface();
            if (!_captionPreviewReady) return;
            bool backdropDark = service.IsEffectiveBackdropDark(systemDark: !lightPreview);
            string json = service.BuildBridgeJson(
                lightBg: !backdropDark,
                lit: false,
                previewMode: true,
                overridePlaying: true);
            string bgCss = service.HasBgImage
                ? "transparent"
                : $"#{surface.R:X2}{surface.G:X2}{surface.B:X2}";
            try
            {
                await previewWeb.CoreWebView2.ExecuteScriptAsync(
                    $"document.documentElement.style.backgroundColor='{bgCss}';if(document.body)document.body.style.backgroundColor='{bgCss}';window.yyCaption&&window.yyCaption.updateState({json});window.yyCaption&&window.yyCaption.setDemo(true);");
            }
            catch { }
        }

        SyncPreviewSurface();

        // Attached preview footer bar
        var previewBar = new Grid
        {
            Padding = new Thickness(12, 8, 12, 8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0, 1, 0, 0),
        };
        previewBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        previewBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        previewBar.Children.Add(previewMetaText);

        var previewBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var dayNightBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
            Padding = new Thickness(10, 0, 10, 0),
            Content = L10n.T(lightPreview ? "日间桌面" : "夜间桌面"),
        };
        dayNightBtn.Click += (_, _) =>
        {
            lightPreview = !lightPreview;
            _captionLightPreview = lightPreview;
            dayNightBtn.Content = L10n.T(lightPreview ? "日间桌面" : "夜间桌面");
            _ = RefreshPreviewAsync();
        };
        var resetStyleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
            Padding = new Thickness(10, 0, 10, 0),
            Content = L10n.T("恢复本样式默认"),
        };
        resetStyleBtn.Click += (_, _) =>
        {
            service.ResetCurrentStyleDefaults();
            RenderActivePage();
        };
        previewBtns.Children.Add(dayNightBtn);
        if (!isIsland)
            previewBtns.Children.Add(resetStyleBtn);
        Grid.SetColumn(previewBtns, 1);
        previewBar.Children.Add(previewBtns);

        var previewOuterStack = new StackPanel();
        previewOuterStack.Children.Add(previewScene);
        previewOuterStack.Children.Add(previewBar);
        PageBodyStack.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(10),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = ThemeHelper.Brush(p.Card),
            Child = previewOuterStack,
        });

        // Init preview WebView2 asynchronously
        _ = InitCaptionPreviewWebViewAsync(previewWeb, () => RefreshPreviewAsync());

        // Companion active book bar + expandable booklist picker
        PageBodyStack.Children.Add(BuildCaptionBookPickerCard(service, dark, accent, () => _ = RefreshPreviewAsync()));

        // Unified 3-tab sub-navigation (外观 / 文字 / 行为) aligned across all platforms
        var tabHost = new StackPanel { Spacing = 8 };
        void RebuildTabBody()
        {
            tabHost.Children.Clear();
            switch (_captionTab)
            {
                case "typography":
                    BuildCaptionTypographyTab(tabHost, service, dark, () => _ = RefreshPreviewAsync());
                    break;
                case "behavior":
                    BuildCaptionBehaviorTab(tabHost, service, dark);
                    break;
                default:
                    BuildCaptionStyleTab(tabHost, service, dark, accent, () => _ = RefreshPreviewAsync(), RebuildTabBody, () => RenderActivePage());
                    break;
            }
            UiTypography.ApplyTree(tabHost);
        }

        (string Id, string Label)[] tabItems =
        [
            ("style", L10n.T("外观")),
            ("typography", L10n.T("文字")),
            ("behavior", L10n.T("行为")),
        ];

        var tabSeg = YYChrome.MakeSegmentedBar(
            tabItems,
            _captionTab,
            next =>
            {
                _captionTab = next;
                RebuildTabBody();
            },
            dark,
            fontSize: 11.5,
            height: 28);
        tabSeg.HorizontalAlignment = HorizontalAlignment.Left;
        PageBodyStack.Children.Add(tabSeg);
        PageBodyStack.Children.Add(tabHost);
        RebuildTabBody();
    }

    private Border BuildCaptionPresentationTabs(DesktopCaptionService service, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        bool isIsland = service.PresentationMode == CaptionPresentationMode.Island;
        var cardTint = Color.FromArgb(255, 46, 139, 110);
        Color activeBorderColor = dark ? Color.FromArgb(26, 255, 255, 255) : Color.FromArgb(20, 42, 43, 46);
        Color inactiveHoverColor = dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(12, 42, 43, 46);

        FrameworkElement MakeModeTile(CaptionPresentationMode mode, bool selected)
        {
            if (mode == CaptionPresentationMode.Card)
            {
                var tileBg = selected
                    ? Color.FromArgb((byte)(dark ? 60 : 38), cardTint.R, cardTint.G, cardTint.B)
                    : Color.FromArgb((byte)(dark ? 20 : 18), p.T1.R, p.T1.G, p.T1.B);
                var iconBrush = new SolidColorBrush(selected ? cardTint : p.T2);
                return new Border
                {
                    Width = 18,
                    Height = 18,
                    CornerRadius = new CornerRadius(5),
                    Background = new SolidColorBrush(tileBg),
                    Child = new Grid
                    {
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                        Children = { YYIcons.Make("text-quote", 10, iconBrush) },
                    },
                };
            }
            else
            {
                var tileBg = selected
                    ? Color.FromArgb((byte)(dark ? 44 : 28), p.T1.R, p.T1.G, p.T1.B)
                    : Color.FromArgb((byte)(dark ? 20 : 18), p.T1.R, p.T1.G, p.T1.B);
                var glyphBrush = new SolidColorBrush(selected ? p.T1 : p.T2);
                var screen = new Grid
                {
                    Width = 11,
                    Height = 9,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                screen.Children.Add(new Border
                {
                    Width = 11,
                    Height = 9,
                    CornerRadius = new CornerRadius(2.2),
                    BorderBrush = glyphBrush,
                    BorderThickness = new Thickness(1.1),
                });
                screen.Children.Add(new Border
                {
                    Width = 5.5,
                    Height = 3,
                    CornerRadius = new CornerRadius(0, 0, 1.8, 1.8),
                    Background = glyphBrush,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Top,
                });
                return new Border
                {
                    Width = 18,
                    Height = 18,
                    CornerRadius = new CornerRadius(5),
                    Background = new SolidColorBrush(tileBg),
                    Child = screen,
                };
            }
        }

        Button MakeModeButton(CaptionPresentationMode mode, string label, bool selected)
        {
            var bgBrush = new SolidColorBrush(selected ? p.Card : Colors.Transparent);
            var hoverBgBrush = new SolidColorBrush(selected ? p.Card : inactiveHoverColor);
            var fgBrush = new SolidColorBrush(selected ? p.T1 : p.T2);
            var hoverFgBrush = new SolidColorBrush(p.T1);

            var content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                VerticalAlignment = VerticalAlignment.Center,
            };
            content.Children.Add(MakeModeTile(mode, selected));
            content.Children.Add(new TextBlock
            {
                Text = L10n.T(label),
                FontSize = 12,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = fgBrush,
                VerticalAlignment = VerticalAlignment.Center,
            });

            var btn = new Button
            {
                Content = content,
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(5, 0, 9, 0),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(selected ? 1 : 0),
                BorderBrush = selected ? ThemeHelper.Brush(activeBorderColor) : null,
                Background = bgBrush,
                Foreground = fgBrush,
                UseSystemFocusVisuals = false,
            };
            btn.Resources["ButtonBackground"] = bgBrush;
            btn.Resources["ButtonBackgroundPointerOver"] = hoverBgBrush;
            btn.Resources["ButtonBackgroundPressed"] = hoverBgBrush;
            btn.Resources["ButtonForeground"] = fgBrush;
            btn.Resources["ButtonForegroundPointerOver"] = hoverFgBrush;
            btn.Resources["ButtonForegroundPressed"] = hoverFgBrush;

            btn.Click += (_, _) =>
            {
                if (service.PresentationMode == mode) return;
                service.SetPresentationMode(mode);
                RenderActivePage();
            };
            return btn;
        }

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        row.Children.Add(MakeModeButton(CaptionPresentationMode.Card, "自由浮卡", !isIsland));
        row.Children.Add(MakeModeButton(CaptionPresentationMode.Island, "顶部灵动岛", isIsland));

        return new Border
        {
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(2),
            VerticalAlignment = VerticalAlignment.Center,
            Child = row,
        };
    }

    private async Task InitCaptionPreviewWebViewAsync(WebView2 previewWeb, Func<Task> refresh)
    {
        try
        {
            var core = await ReaderWebViewHost.EnsureInitializedCoreWebView2Async(previewWeb, _library.DataDir);
            if (_disposed || !ReferenceEquals(_captionPreviewWeb, previewWeb)) return;
            string readerDir = Path.Combine(AppContext.BaseDirectory, "Assets", "Reader");
            core.SetVirtualHostNameToFolderMapping(
                "yuyue-caption-preview.local",
                readerDir,
                CoreWebView2HostResourceAccessKind.Allow);
            core.NavigationCompleted += (_, _) =>
            {
                if (_disposed || !ReferenceEquals(_captionPreviewWeb, previewWeb)) return;
                _captionPreviewReady = true;
                _ = refresh();
            };
            core.Navigate("https://yuyue-caption-preview.local/caption.html");
        }
        catch { }
    }

    private Border BuildCaptionBookPickerCard(DesktopCaptionService service, bool dark, Color accent, Action onChanged)
    {
        var p = ThemeHelper.Palette(dark);
        var activeBookTitle = new TextBlock
        {
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var activeBookSub = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var togglePickerBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 28,
            MinHeight = 28,
            FontSize = 11.5,
            Padding = new Thickness(12, 0, 12, 0),
        };
        var pickerBody = new StackPanel
        {
            Spacing = 8,
            Visibility = _captionPickerExpanded ? Visibility.Visible : Visibility.Collapsed,
        };
        var pickerChips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        var pickerChipsScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = pickerChips,
        };
        var pickerList = new StackPanel { Spacing = 4 };
        var pickerSearch = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("搜索书名或作者…"),
            Text = _captionPickerQuery,
            FontSize = 12,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };

        void SyncHeader()
        {
            activeBookTitle.Text = service.IsSessionActive ? service.Line.BookTitle : L10n.T("暂未朗读");
            activeBookSub.Text = service.IsSessionActive
                ? (service.IsPlaying ? L10n.T("正在后台伴听") : L10n.T("已暂停伴听"))
                : L10n.T("从书单挑一本书，直接开始后台伴听");
            togglePickerBtn.Content = _captionPickerExpanded
                ? L10n.T("收起书单")
                : (service.IsSessionActive ? L10n.T("换书") : L10n.T("选书听书"));
        }

        void PopulateList()
        {
            var allBooks = service.CatalogBooks;
            var collections = service.CatalogCollections;
            int total = allBooks.Count;
            int readingCount = allBooks.Count(b => b.Status == ReadingStatus.Reading);
            int audioCount = allBooks.Count(b => b.Format == BookFormat.Audio);

            pickerSearch.Visibility = (total > 0 || !string.IsNullOrEmpty(_captionPickerQuery)) ? Visibility.Visible : Visibility.Collapsed;
            pickerChips.Children.Clear();
            pickerChipsScroll.Visibility = total > 0 ? Visibility.Visible : Visibility.Collapsed;

            if (total > 0)
            {
                var chips = new List<(string Label, int Count, CaptionBookFilter Filter)> { (L10n.T("全部"), total, CaptionBookFilter.All) };
                if (readingCount > 0) chips.Add((L10n.T("在读"), readingCount, CaptionBookFilter.Reading));
                if (audioCount > 0) chips.Add((L10n.T("有声书"), audioCount, CaptionBookFilter.Audiobook));
                foreach (var col in collections)
                    chips.Add((col.Name, col.Count, CaptionBookFilter.ForCollection(col.Id)));

                foreach (var (label, count, flt) in chips)
                {
                    bool active = _captionPickerFilter == flt;
                    var fltCap = flt;
                    var chip = new Button
                    {
                        Height = 26,
                        MinHeight = 26,
                        Padding = new Thickness(10, 0, 10, 0),
                        CornerRadius = new CornerRadius(6),
                        Background = active ? ThemeHelper.Brush(p.Card) : ThemeHelper.Brush(p.Inset),
                        BorderBrush = active ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(active ? 1.2 : 0.75),
                        UseSystemFocusVisuals = false,
                        Content = new TextBlock
                        {
                            Text = $"{label} {count}",
                            FontSize = 11.5,
                            FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                            Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                        },
                    };
                    chip.Click += (_, _) =>
                    {
                        _captionPickerFilter = active && fltCap != CaptionBookFilter.All ? CaptionBookFilter.All : fltCap;
                        PopulateList();
                    };
                    pickerChips.Children.Add(chip);
                }
            }

            pickerList.Children.Clear();
            var filtered = DesktopCaptionService.FilterCatalog(allBooks, _captionPickerFilter, _captionPickerQuery);
            if (filtered.Count == 0)
            {
                pickerList.Children.Add(new TextBlock
                {
                    Text = allBooks.Count == 0 ? L10n.T("书架还没有可朗读的书") : L10n.T("没有找到匹配的书籍"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(0, 6, 0, 6),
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
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextTrimming = TextTrimming.CharacterEllipsis,
                });
                row.Children.Add(col);
                var glyph = YYIcons.Make(isPlaying ? "pause" : "play", 11, isActive ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.T2), filled: true);
                Grid.SetColumn(glyph, 1);
                row.Children.Add(glyph);

                var btn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(8, 5, 8, 5),
                    CornerRadius = new CornerRadius(6),
                    Background = new SolidColorBrush(isActive ? Color.FromArgb(22, accent.R, accent.G, accent.B) : Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Content = row,
                };
                btn.Click += (_, _) =>
                {
                    service.SwitchToBook(book.Id);
                    if (service.Settings.Enabled && !App.CurrentApp.IsDesktopCaptionOpen)
                        App.CurrentApp.ShowDesktopCaption();
                    _captionPickerExpanded = false;
                    pickerBody.Visibility = Visibility.Collapsed;
                    SyncHeader();
                    onChanged();
                };
                pickerList.Children.Add(btn);
            }
        }

        pickerSearch.TextChanged += (_, _) =>
        {
            _captionPickerQuery = pickerSearch.Text ?? "";
            PopulateList();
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
            _captionPickerExpanded = !_captionPickerExpanded;
            if (_captionPickerExpanded)
            {
                service.RefreshCatalog();
                PopulateList();
            }
            pickerBody.Visibility = _captionPickerExpanded ? Visibility.Visible : Visibility.Collapsed;
            SyncHeader();
        };
        if (_captionPickerExpanded) PopulateList();

        var top = new Grid { ColumnSpacing = 10 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(new Border
        {
            Width = 28,
            Height = 28,
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Color.FromArgb(26, accent.R, accent.G, accent.B)),
            Child = YYIcons.Make("shelf", size: 14, stroke: new SolidColorBrush(accent), filled: false),
        });
        var copy = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        copy.Children.Add(activeBookTitle);
        copy.Children.Add(activeBookSub);
        Grid.SetColumn(copy, 1);
        top.Children.Add(copy);
        Grid.SetColumn(togglePickerBtn, 2);
        top.Children.Add(togglePickerBtn);
        SyncHeader();

        var stack = new StackPanel { Spacing = 10 };
        stack.Children.Add(top);
        stack.Children.Add(pickerBody);
        return new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14, 10, 14, 10),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = ThemeHelper.Brush(p.Card),
            Child = stack,
        };
    }

    private void BuildCaptionStyleTab(
        StackPanel host,
        DesktopCaptionService service,
        bool dark,
        Color accent,
        Action refreshPreview,
        Action rebuildTab,
        Action onPresetApplied)
    {
        var p = ThemeHelper.Palette(dark);
        bool isIsland = service.PresentationMode == CaptionPresentationMode.Island;

        if (isIsland)
        {
            host.Children.Add(MakeSectionHeader("形态与展开", dark, first: true));

            var shapeSeg = YYChrome.MakeSegmentedBar(
                [("notch", L10n.T("贴合刘海")), ("floating", L10n.T("悬浮胶囊"))],
                service.IslandShape == CaptionIslandShape.Floating ? "floating" : "notch",
                val => service.SetIslandShape(val == "floating" ? CaptionIslandShape.Floating : CaptionIslandShape.Notch),
                dark,
                fontSize: 12,
                height: 30);
            host.Children.Add(new FluentSettingsCard("顶部样式", "贴合刘海紧贴屏幕上缘，悬浮胶囊保留轻微留白", "sliders", shapeSeg, dark: dark));

            var compactSeg = YYChrome.MakeSegmentedBar(
                [("lyrics", L10n.T("单行书词")), ("minimal", L10n.T("仅封面与声波"))],
                service.IslandCompact == CaptionIslandCompactMode.Minimal ? "minimal" : "lyrics",
                val => service.SetIslandCompact(val == "minimal" ? CaptionIslandCompactMode.Minimal : CaptionIslandCompactMode.Lyrics),
                dark,
                fontSize: 12,
                height: 30);
            host.Children.Add(new FluentSettingsCard("收起时显示", "单行书词会持续显示当前句，仅封面与声波更省空间", "wave", compactSeg, dark: dark));

            var hoverSw = new ToggleSwitch { IsOn = service.IslandHoverExpand, MinWidth = 0, OnContent = null, OffContent = null };
            hoverSw.Toggled += (_, _) => service.SetIslandHoverExpand(hoverSw.IsOn);
            host.Children.Add(new FluentSettingsCard("悬停自动展开", "关闭后仅点击展开完整面板与倍速条", "eye", hoverSw, dark: dark));

            var dodgeSw = new ToggleSwitch { IsOn = service.IslandMaxDodge, MinWidth = 0, OnContent = null, OffContent = null };
            dodgeSw.Toggled += (_, _) => service.SetIslandMaxDodge(dodgeSw.IsOn);
            host.Children.Add(new FluentSettingsCard("最大化窗口自动避让", "当前显示器前台窗口最大化时自动缩为顶部极细提示条，悬停即唤出", "lock", dodgeSw, dark: dark));

            host.Children.Add(MakeSectionHeader("背景", dark));
        }
        else
        {
            host.Children.Add(MakeSectionHeader("样式", dark, first: true));
            host.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(12),
                BorderThickness = new Thickness(1),
                BorderBrush = ThemeHelper.Brush(p.Line),
                Background = ThemeHelper.Brush(p.Card),
                Child = CaptionStylePicker.Build(dark, columns: 4, () =>
                {
                    refreshPreview();
                    rebuildTab();
                }),
            });

            // Card Backdrop & Custom Color / Image
            host.Children.Add(MakeSectionHeader("背景", dark));
        }

        var bgCardStack = new StackPanel { Spacing = 12 };

        // 6-column backdrop material presets (including 自选)
        var matHeader = new Grid();
        matHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        matHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        matHeader.Children.Add(new TextBlock { Text = L10n.T("背景材质与底色"), FontSize = 13, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
        var matHint = new TextBlock
        {
            Text = service.Backdrop == CaptionBackdropPreset.Custom
                ? $"{L10n.T("自选")} {service.CustomBgColorHex}"
                : (service.Backdrop == CaptionBackdropPreset.Frost ? L10n.T("随系统深浅自适应") : DesktopCaptionService.BackdropName(service.Backdrop)),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(matHint, 1);
        matHeader.Children.Add(matHint);
        bgCardStack.Children.Add(matHeader);

        CaptionBackdropPreset[] backdropPresets =
        [
            CaptionBackdropPreset.Frost,
            CaptionBackdropPreset.Obsidian,
            CaptionBackdropPreset.Paper,
            CaptionBackdropPreset.Pine,
            CaptionBackdropPreset.Indigo,
            CaptionBackdropPreset.Custom,
        ];
        var backdropGrid = new Grid { ColumnSpacing = 6 };
        for (int i = 0; i < backdropPresets.Length; i++)
        {
            backdropGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var presetCap = backdropPresets[i];
            bool active = service.Backdrop == presetCap;
            var stack = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
            stack.Children.Add(new Border
            {
                Width = 36,
                Height = 18,
                CornerRadius = new CornerRadius(5),
                Background = new SolidColorBrush(DesktopCaptionService.BackdropSwatchColor(presetCap, service.CustomBgColorHex)),
                BorderBrush = new SolidColorBrush(Color.FromArgb(48, 128, 128, 128)),
                BorderThickness = new Thickness(0.75),
            });
            stack.Children.Add(new TextBlock
            {
                Text = DesktopCaptionService.BackdropName(presetCap),
                FontSize = 11,
                FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(active ? p.T1 : p.T2),
                HorizontalAlignment = HorizontalAlignment.Center,
            });
            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(4, 6, 4, 6),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(active ? Color.FromArgb(20, accent.R, accent.G, accent.B) : p.Inset),
                BorderBrush = new SolidColorBrush(active ? accent : p.Line),
                BorderThickness = new Thickness(active ? 1.5 : 0.75),
                UseSystemFocusVisuals = false,
                Content = stack,
            };
            btn.Click += (_, _) =>
            {
                service.SetBackdrop(presetCap);
                refreshPreview();
                rebuildTab();
            };
            Grid.SetColumn(btn, i);
            backdropGrid.Children.Add(btn);
        }
        bgCardStack.Children.Add(backdropGrid);

        // Custom color swatches + native ColorPicker flyout when 自选 is active
        if (service.Backdrop == CaptionBackdropPreset.Custom)
        {
            var customColorRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            foreach (var (name, hex) in CaptionCustomBgSwatches)
            {
                var hexCap = hex;
                bool sel = string.Equals(service.CustomBgColorHex, hexCap, StringComparison.OrdinalIgnoreCase);
                var swColor = DesktopCaptionService.ParseHexColor(hexCap, Colors.SlateGray);
                var dotBtn = new Button
                {
                    Width = 26,
                    Height = 26,
                    MinWidth = 26,
                    MinHeight = 26,
                    Padding = new Thickness(2),
                    CornerRadius = new CornerRadius(13),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderBrush = sel ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(sel ? 2 : 1),
                    UseSystemFocusVisuals = false,
                    Content = new Border
                    {
                        Width = 18,
                        Height = 18,
                        CornerRadius = new CornerRadius(9),
                        Background = new SolidColorBrush(swColor),
                    },
                };
                ToolTipService.SetToolTip(dotBtn, $"{L10n.T(name)} {hexCap}");
                dotBtn.Click += (_, _) =>
                {
                    service.SetCustomBgColor(hexCap);
                    refreshPreview();
                    rebuildTab();
                };
                customColorRow.Children.Add(dotBtn);
            }

            var pickColorBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 28,
                MinHeight = 28,
                FontSize = 11.5,
                Padding = new Thickness(10, 0, 10, 0),
                Content = $"{L10n.T("调色板")} {service.CustomBgColorHex}",
            };
            pickColorBtn.Click += (_, _) =>
            {
                Flyout? fly = null;
                var startColor = DesktopCaptionService.ParseHexColor(service.CustomBgColorHex, Color.FromArgb(255, 36, 50, 66));
                var picker = new ColorPicker
                {
                    Color = startColor,
                    ColorSpectrumShape = ColorSpectrumShape.Ring,
                    IsAlphaEnabled = false,
                    IsColorSliderVisible = true,
                    IsColorChannelTextInputVisible = false,
                    IsHexInputVisible = true,
                    IsMoreButtonVisible = false,
                    MinWidth = 240,
                };
                var applyBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Content = L10n.T("应用颜色"),
                };
                applyBtn.Click += (_, _) =>
                {
                    var c = picker.Color;
                    service.SetCustomBgColor($"#{c.R:X2}{c.G:X2}{c.B:X2}");
                    fly?.Hide();
                    refreshPreview();
                    rebuildTab();
                };
                var flyStack = new StackPanel { Spacing = 10, Padding = new Thickness(4) };
                flyStack.Children.Add(picker);
                flyStack.Children.Add(applyBtn);
                fly = new Flyout { Content = flyStack };
                fly.ShowAt(pickColorBtn);
            };
            customColorRow.Children.Add(pickColorBtn);
            bgCardStack.Children.Add(customColorRow);
        }

        host.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14, 12, 14, 12),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = ThemeHelper.Brush(p.Card),
            Child = bgCardStack,
        });

        // Custom Background Image Card
        bool hasImg = service.HasBgImage;
        var imgActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (hasImg)
        {
            var thumbGrid = new Grid();
            var thumb = CustomPaperDialog.BuildPaperImageBackdrop(_library, service.BgImage, service.BgImageMode, service.BgImageOpacity, decodeWidth: 96);
            if (thumb is not null) thumbGrid.Children.Add(thumb);
            imgActions.Children.Add(new Border
            {
                Width = 42,
                Height = 28,
                CornerRadius = new CornerRadius(6),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Background = new SolidColorBrush(DesktopCaptionService.BackdropSwatchColor(service.Backdrop, service.CustomBgColorHex)),
                Child = thumbGrid,
            });
        }
        var pickImgBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 30,
            MinHeight = 30,
            FontSize = 12,
            Padding = new Thickness(12, 0, 12, 0),
            Content = L10n.T(hasImg ? "更换图片" : "选择图片"),
        };
        pickImgBtn.Click += async (_, _) =>
        {
            pickImgBtn.IsEnabled = false;
            try
            {
                string? picked = await NativePickerHelper.PickSingleFileAsync(
                    _ownerWindow,
                    [".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif"],
                    PickerLocationId.PicturesLibrary,
                    PickerViewMode.Thumbnail);
                if (string.IsNullOrEmpty(picked)) return;
                var prepared = await CustomPaperDialog.PreparePaperImageAsync(picked);
                if (prepared is null) return;
                string file = _library.ImportPaperImage(prepared.Value.Data);
                service.SetBgImage(file, service.BgImageMode, service.BgImageOpacity);
                refreshPreview();
                rebuildTab();
            }
            catch { }
            finally
            {
                pickImgBtn.IsEnabled = true;
            }
        };
        imgActions.Children.Add(pickImgBtn);
        if (hasImg)
        {
            var removeImgBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Height = 30,
                MinHeight = 30,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T2),
                Content = L10n.T("移除"),
            };
            removeImgBtn.Click += (_, _) =>
            {
                service.SetBgImage(null);
                refreshPreview();
                rebuildTab();
            };
            imgActions.Children.Add(removeImgBtn);
        }
        host.Children.Add(new FluentSettingsCard(
            "背景图片",
            hasImg ? "已叠加自定义图片，可调整铺满方式、浓度与文字明暗" : "选择本地 PNG / JPG / WebP / GIF 作为桌面书词卡片背景，支持跨端同步",
            "photo",
            imgActions,
            dark: dark));

        if (hasImg)
        {
            var modeSeg = YYChrome.MakeSegmentedBar(
                [("cover", L10n.T("铺满")), ("stretch", L10n.T("拉伸")), ("tile", L10n.T("平铺"))],
                service.BgImageMode switch { PaperImageMode.Stretch => "stretch", PaperImageMode.Tile => "tile", _ => "cover" },
                val =>
                {
                    service.SetBgImageMode(val switch { "stretch" => PaperImageMode.Stretch, "tile" => PaperImageMode.Tile, _ => PaperImageMode.Cover });
                    refreshPreview();
                },
                dark,
                fontSize: 12,
                height: 30);
            host.Children.Add(new FluentSettingsCard("图片显示方式", "铺满按比例裁剪，拉伸填满容器，平铺重复纹理", "grid-all", modeSeg, dark: dark));

            host.Children.Add(MakeCaptionSliderCard(
                "图片浓度",
                "降低浓度可与底色自然融合，提高读词对比度",
                10,
                100,
                1,
                Math.Round(service.BgImageOpacity * 100),
                v => $"{(int)Math.Round(v)}%",
                v => { service.SetBgImageOpacity(v / 100.0); refreshPreview(); },
                dark));
        }

        if (hasImg || service.Backdrop == CaptionBackdropPreset.Custom)
        {
            var polaritySeg = YYChrome.MakeSegmentedBar(
                [("auto", L10n.T("自动")), ("light", L10n.T("浅色字")), ("dark", L10n.T("深色字"))],
                service.BgTextTheme,
                val =>
                {
                    service.SetBgTextTheme(val);
                    refreshPreview();
                },
                dark,
                fontSize: 12,
                height: 30);
            host.Children.Add(new FluentSettingsCard("文字明暗", "自动根据底色亮度判断；叠加亮图或暗图时可手动指定", "sun", polaritySeg, dark: dark));
        }

        host.Children.Add(MakeCaptionSliderCard(
            "背景透明度",
            "清透保留桌面呼吸感，凝实增强阅读对比度",
            45,
            96,
            1,
            Math.Round(service.BackdropOpacity * 100),
            v => $"{(int)Math.Round(v)}%",
            v => { service.SetBackdropOpacity(v / 100.0); refreshPreview(); },
            dark));

        if (!isIsland)
        {
            var coverSw = new ToggleSwitch { IsOn = service.ShowCover, MinWidth = 0, OnContent = null, OffContent = null };
            coverSw.Toggled += (_, _) => service.SetShowCover(coverSw.IsOn);
            host.Children.Add(new FluentSettingsCard("显示书封", "关闭时居中显示纯书词，卡片更紧凑", "book", coverSw, dark: dark));

            BuildCaptionPresetsSection(host, service, dark, onPresetApplied);
        }
    }

    private void BuildCaptionTypographyTab(
        StackPanel host,
        DesktopCaptionService service,
        bool dark,
        Action refreshPreview)
    {
        var p = ThemeHelper.Palette(dark);
        var cur = service.Settings;
        var accent = service.AppAccent(dark);
        bool isIsland = service.PresentationMode == CaptionPresentationMode.Island;

        host.Children.Add(MakeSectionHeader(isIsland ? "字体与粗细" : "字体与大小", dark, first: true));

        var fontSeg = YYChrome.MakeSegmentedBar(
            [("system", L10n.T("系统")), ("serif", L10n.T("宋体")), ("kai", L10n.T("楷体")), ("wenkai", L10n.T("霞鹜文楷"))],
            cur.FontId,
            val => { service.UpdateSettings(s => s with { FontId = val }); refreshPreview(); },
            dark,
            fontSize: 12,
            height: 30);
        host.Children.Add(new FluentSettingsCard("字体", "独立于正文排版字体，支持跨设备同步", "doc-lines", fontSeg, dark: dark));

        if (!isIsland)
        {
            host.Children.Add(MakeCaptionSliderCard(
                "字号",
                null,
                14,
                56,
                1,
                cur.FontSize,
                v => $"{(int)Math.Round(v)} px",
                v => { service.UpdateSettings(s => s with { FontSize = (ushort)Math.Clamp((int)Math.Round(v), 14, 56) }); refreshPreview(); },
                dark));
        }

        var weightSeg = YYChrome.MakeSegmentedBar(
            [
                ("auto", L10n.T("自动")),
                ("regular", L10n.T("常规")),
                ("medium", L10n.T("中等")),
                ("semibold", L10n.T("半粗")),
                ("bold", L10n.T("粗体")),
            ],
            DesktopCaptionService.WeightModeJsKey(cur.WeightMode),
            val =>
            {
                var wm = val switch
                {
                    "regular" => CaptionWeightMode.Regular,
                    "medium" => CaptionWeightMode.Medium,
                    "semibold" => CaptionWeightMode.Semibold,
                    "bold" => CaptionWeightMode.Bold,
                    _ => CaptionWeightMode.Auto,
                };
                service.UpdateSettings(s => s with { WeightMode = wm });
                refreshPreview();
            },
            dark,
            fontSize: 11.5,
            height: 30);
        host.Children.Add(new FluentSettingsCard("粗细", "自动按当前样式匹配合适粗细", "sliders", weightSeg, dark: dark));

        if (!isIsland)
        {
            host.Children.Add(MakeCaptionSliderCard(
                "字距",
                null,
                -4,
                24,
                1,
                cur.Tracking,
                v =>
                {
                    int iv = (int)Math.Round(v);
                    return iv == 0 ? "0" : $"{(iv > 0 ? "+" : "")}{iv / 100.0:0.00}em";
                },
                v => { service.UpdateSettings(s => s with { Tracking = (short)Math.Clamp((int)Math.Round(v), -4, 24) }); refreshPreview(); },
                dark));

            if (!DesktopCaptionService.GetStyleMeta(cur.Style).IsVertical)
            {
                host.Children.Add(MakeCaptionSliderCard(
                    "卡片宽度",
                    "横排悬浮窗的默认宽度",
                    556,
                    860,
                    10,
                    Math.Clamp((int)cur.WidthPx, 556, 860),
                    v => $"{(int)Math.Round(v)} px",
                    v => { service.UpdateSettings(s => s with { WidthPx = (ushort)Math.Clamp((int)Math.Round(v), 556, 860) }); refreshPreview(); },
                    dark));
            }
        }

        host.Children.Add(MakeSectionHeader("行数与高亮", dark));

        FluentSettingsCard? subModeCard = null;
        var rowsSeg = YYChrome.MakeSegmentedBar(
            [("1", L10n.T("单行")), ("2", L10n.T("双行"))],
            cur.Rows >= 2 ? "2" : "1",
            val =>
            {
                byte rows = val == "2" ? (byte)2 : (byte)1;
                service.UpdateSettings(s => s with { Rows = rows });
                if (subModeCard is not null)
                    subModeCard.Visibility = rows >= 2 ? Visibility.Visible : Visibility.Collapsed;
                refreshPreview();
            },
            dark,
            fontSize: 12,
            height: 30);
        host.Children.Add(new FluentSettingsCard("显示行数", "双行可同时显示外文译文或下一句", "text-quote", rowsSeg, dark: dark));

        var subModeSeg = YYChrome.MakeSegmentedBar(
            [
                ("auto", L10n.T("智能")),
                ("translation", L10n.T("译文")),
                ("next_line", L10n.T("下句")),
                ("meta", L10n.T("出处")),
            ],
            DesktopCaptionService.SubModeJsKey(cur.SubMode),
            val =>
            {
                var sm = val switch
                {
                    "translation" => CaptionSubMode.Translation,
                    "next_line" => CaptionSubMode.NextLine,
                    "meta" => CaptionSubMode.Meta,
                    _ => CaptionSubMode.Auto,
                };
                service.UpdateSettings(s => s with { SubMode = sm });
                refreshPreview();
            },
            dark,
            fontSize: 12,
            height: 30);
        subModeCard = new FluentSettingsCard(
            "第二行显示",
            "「智能」优先显示译文，没有译文时显示下一句",
            "globe",
            subModeSeg,
            dark: dark);
        subModeCard.Visibility = cur.Rows >= 2 ? Visibility.Visible : Visibility.Collapsed;
        host.Children.Add(subModeCard);

        host.Children.Add(MakeCaptionSliderCard(
            "未读文字变淡",
            null,
            15,
            88,
            1,
            Math.Clamp((int)cur.UnreadOpacity, 15, 88),
            v => $"{(int)Math.Round(v)}%",
            v => { service.UpdateSettings(s => s with { UnreadOpacity = (byte)Math.Clamp((int)Math.Round(v), 15, 88) }); refreshPreview(); },
            dark));

        // Accent color swatches
        var accentRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        void RebuildAccentSwatches()
        {
            accentRow.Children.Clear();
            string curAccent = service.Settings.AccentHex ?? "";
            foreach (var (name, hex) in CaptionAccentSwatches)
            {
                var hexCap = hex;
                bool sel = string.Equals(curAccent, hexCap, StringComparison.OrdinalIgnoreCase);
                UIElement dotContent = string.IsNullOrEmpty(hexCap)
                    ? new TextBlock { Text = L10n.T("默认"), FontSize = 10.5, Foreground = ThemeHelper.Brush(sel ? p.T1 : p.T2) }
                    : new Border
                    {
                        Width = 16,
                        Height = 16,
                        CornerRadius = new CornerRadius(8),
                        Background = new SolidColorBrush(DesktopCaptionService.ParseHexColor(hexCap, accent)),
                    };
                var btn = new Button
                {
                    Height = 26,
                    MinHeight = 26,
                    MinWidth = string.IsNullOrEmpty(hexCap) ? 40 : 26,
                    Padding = string.IsNullOrEmpty(hexCap) ? new Thickness(8, 0, 8, 0) : new Thickness(3),
                    CornerRadius = new CornerRadius(13),
                    Background = new SolidColorBrush(sel ? Color.FromArgb(22, accent.R, accent.G, accent.B) : Colors.Transparent),
                    BorderBrush = sel ? new SolidColorBrush(accent) : ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(sel ? 1.5 : 1),
                    UseSystemFocusVisuals = false,
                    Content = dotContent,
                };
                ToolTipService.SetToolTip(btn, string.IsNullOrEmpty(hexCap) ? L10n.T("跟随样式默认高亮色") : $"{L10n.T(name)} {hexCap}");
                btn.Click += (_, _) =>
                {
                    service.UpdateSettings(s => s with { AccentHex = hexCap });
                    RebuildAccentSwatches();
                    refreshPreview();
                };
                accentRow.Children.Add(btn);
            }
        }
        RebuildAccentSwatches();
        host.Children.Add(new FluentSettingsCard("高亮色", "默认跟随样式配色，也可统一指定高亮颜色", "sparkles", accentRow, dark: dark));
    }

    private void BuildCaptionBehaviorTab(StackPanel host, DesktopCaptionService service, bool dark)
    {
        var cur = service.Settings;
        bool isIsland = service.PresentationMode == CaptionPresentationMode.Island;

        host.Children.Add(MakeSectionHeader("显示时机", dark, first: true));

        var triggerSeg = YYChrome.MakeSegmentedBar(
            [
                ("bg", L10n.T("切出阅读窗")),
                ("always", L10n.T("始终显示")),
                ("manual", L10n.T("仅手动")),
            ],
            cur.TriggerMode switch
            {
                CaptionTriggerMode.AlwaysWhilePlaying => "always",
                CaptionTriggerMode.ManualOnly => "manual",
                _ => "bg",
            },
            val =>
            {
                var tm = val switch
                {
                    "always" => CaptionTriggerMode.AlwaysWhilePlaying,
                    "manual" => CaptionTriggerMode.ManualOnly,
                    _ => CaptionTriggerMode.WhenReaderBackground,
                };
                service.UpdateSettings(s => s with { TriggerMode = tm });
            },
            dark,
            fontSize: 12,
            height: 30);
        host.Children.Add(new FluentSettingsCard("何时显示", "默认切离阅读窗后自动出现，回到书页自动隐藏", "sparkles", triggerSeg, dark: dark));

        var pauseSw = new ToggleSwitch { IsOn = cur.HideOnPause, MinWidth = 0, OnContent = null, OffContent = null };
        pauseSw.Toggled += (_, _) => service.UpdateSettings(s => s with { HideOnPause = pauseSw.IsOn });
        host.Children.Add(new FluentSettingsCard("暂停朗读 8 秒后自动隐藏", "避免暂停后停留在其他窗口上；恢复播放自动重现", "clock", pauseSw, dark: dark));

        if (!isIsland)
        {
            host.Children.Add(MakeSectionHeader("鼠标操作", dark));

            var lockSw = new ToggleSwitch { IsOn = service.Locked, MinWidth = 0, OnContent = null, OffContent = null };
            lockSw.Toggled += (_, _) => service.SetLocked(lockSw.IsOn);
            host.Children.Add(new FluentSettingsCard("点击穿透", "点击与滚轮直接操作底层软件，按 Alt+Shift+L 恢复", "lock", lockSw, dark: dark));

            var dodgeSw = new ToggleSwitch { IsOn = cur.CursorDodge, MinWidth = 0, OnContent = null, OffContent = null };
            dodgeSw.Toggled += (_, _) => service.UpdateSettings(s => s with { CursorDodge = dodgeSw.IsOn });
            host.Children.Add(new FluentSettingsCard("鼠标经过时自动避让", "穿透状态下光标移到书词上方时自动变淡，不遮挡内容", "eye", dodgeSw, dark: dark));

            var dblSeg = YYChrome.MakeSegmentedBar(
                [
                    ("jump", L10n.T("回原书")),
                    ("mark", L10n.T("金句划线")),
                    ("play", L10n.T("播 / 停")),
                ],
                cur.DoubleClick switch
                {
                    CaptionDoubleClickAction.MarkHeard => "mark",
                    CaptionDoubleClickAction.PlayPause => "play",
                    _ => "jump",
                },
                val =>
                {
                    var act = val switch
                    {
                        "mark" => CaptionDoubleClickAction.MarkHeard,
                        "play" => CaptionDoubleClickAction.PlayPause,
                        _ => CaptionDoubleClickAction.JumpToBook,
                    };
                    service.UpdateSettings(s => s with { DoubleClick = act });
                },
                dark,
                fontSize: 12,
                height: 30);
            host.Children.Add(new FluentSettingsCard("双击操作", "未开启点击穿透时生效：回原书、划线收藏或播停", "sliders", dblSeg, dark: dark));
        }

        host.Children.Add(MakeSectionHeader("适用内容", dark));

        var srcBookSw = new ToggleSwitch { IsOn = cur.SourceBook, MinWidth = 0, OnContent = null, OffContent = null };
        srcBookSw.Toggled += (_, _) => service.UpdateSettings(s => s with { SourceBook = srcBookSw.IsOn });
        host.Children.Add(new FluentSettingsCard("电子书与分角色声剧", "支持句长推进、角色头像与逐句模式", "book", srcBookSw, dark: dark));

        var srcAudioSw = new ToggleSwitch { IsOn = cur.SourceAudiobook, MinWidth = 0, OnContent = null, OffContent = null };
        srcAudioSw.Toggled += (_, _) => service.UpdateSettings(s => s with { SourceAudiobook = srcAudioSw.IsOn });
        host.Children.Add(new FluentSettingsCard("有声书", "支持与原文时间轴对齐的伴听书词", "headphones", srcAudioSw, dark: dark));

        var srcPodSw = new ToggleSwitch { IsOn = cur.SourcePodcast, MinWidth = 0, OnContent = null, OffContent = null };
        srcPodSw.Toggled += (_, _) => service.UpdateSettings(s => s with { SourcePodcast = srcPodSw.IsOn });
        host.Children.Add(new FluentSettingsCard("播客", "播客词级字幕同步显示", "mic", srcPodSw, dark: dark));

        var srcPdfSw = new ToggleSwitch { IsOn = cur.SourcePdf, MinWidth = 0, OnContent = null, OffContent = null };
        srcPdfSw.Toggled += (_, _) => service.UpdateSettings(s => s with { SourcePdf = srcPdfSw.IsOn });
        host.Children.Add(new FluentSettingsCard("PDF 朗读", "朗读 PDF 文档时显示当前句", "doc-lines", srcPdfSw, dark: dark));

        BuildCaptionShortcutsSection(host, dark, includeClickThrough: !isIsland);
    }

    private void BuildCaptionPresetsSection(StackPanel host, DesktopCaptionService service, bool dark, Action onApplied)
    {
        var p = ThemeHelper.Palette(dark);
        host.Children.Add(MakeSectionHeader("推荐搭配", dark));

        var grid = new Grid { ColumnSpacing = 10, RowSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        int rows = (DesktopCaptionService.Presets.Count + 1) / 2;
        for (int r = 0; r < rows; r++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        for (int i = 0; i < DesktopCaptionService.Presets.Count; i++)
        {
            var preset = DesktopCaptionService.Presets[i];
            var stack = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Left };
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T(preset.Name),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T(preset.Subtitle),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
            });
            var btn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(14, 12, 14, 12),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = stack,
            };
            btn.Click += (_, _) =>
            {
                service.ApplyPresetPreservingShell(preset);
                onApplied();
            };
            Grid.SetRow(btn, i / 2);
            Grid.SetColumn(btn, i % 2);
            grid.Children.Add(btn);
        }
        host.Children.Add(grid);
    }

    private void BuildCaptionShortcutsSection(StackPanel host, bool dark, bool includeClickThrough)
    {
        var p = ThemeHelper.Palette(dark);
        host.Children.Add(MakeSectionHeader("快捷键", dark));
        var shortcuts = includeClickThrough
            ? new (string Key, string Label)[]
            {
                ("Alt + Shift + D", "显示 / 隐藏桌面书词"),
                ("Alt + Shift + L", "开启 / 关闭点击穿透"),
                ("Alt + Shift + M", "收藏当前句到笔记"),
                ("Alt + Shift + B", "跳回原书当前句"),
                ("按住 Alt", "按住临时查看译文"),
            }
            : new (string Key, string Label)[]
            {
                ("Alt + Shift + D", "显示 / 隐藏桌面书词"),
                ("Alt + Shift + M", "收藏当前句到笔记"),
                ("Alt + Shift + B", "跳回原书当前句"),
                ("按住 Alt", "按住临时查看译文"),
            };
        var scList = new StackPanel { Spacing = 8 };
        foreach (var (key, label) in shortcuts)
        {
            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock { Text = L10n.T(label), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
            var badge = new Border
            {
                CornerRadius = new CornerRadius(5),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.75),
                Padding = new Thickness(8, 3, 8, 3),
                Child = new TextBlock { Text = L10n.T(key), FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) },
            };
            Grid.SetColumn(badge, 1);
            row.Children.Add(badge);
            scList.Children.Add(row);
        }
        host.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(14, 12, 14, 12),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(p.Line),
            Background = ThemeHelper.Brush(p.Card),
            Child = scList,
        });
    }

    private FluentSettingsCard MakeCaptionSliderCard(
        string title,
        string? description,
        double min,
        double max,
        double step,
        double initial,
        Func<double, string> format,
        Action<double> onChanged,
        bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        double clamped = Math.Clamp(initial, min, max);
        var valText = new TextBlock
        {
            Text = format(clamped),
            FontSize = 12,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T2),
            MinWidth = 48,
            TextAlignment = TextAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var slider = new Slider
        {
            Minimum = min,
            Maximum = max,
            StepFrequency = step,
            Value = clamped,
            Width = 176,
            IsThumbToolTipEnabled = false,
            VerticalAlignment = VerticalAlignment.Center,
        };
        slider.ValueChanged += (_, e) =>
        {
            valText.Text = format(e.NewValue);
            onChanged(e.NewValue);
        };
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(slider);
        right.Children.Add(valText);
        return new FluentSettingsCard(title, description, "sliders", right, dark: dark);
    }
}
