using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Reader;
using Yuyue.UI.Shell;
using TimeSpan = System.TimeSpan;

namespace Yuyue.UI.Theatre;

/// <summary>
/// 07 Theatre Player Tab (<see cref="ITabContent"/> &amp; <see cref="IMiniPlayerSource"/>):
/// Dedicated native Windows 11 <c>TabView</c> tab with a <c>256 px</c> left scene/cast sidebar
/// (inline retake trigger, V1/V2 A/B take toggle &amp; commit, scene cues/speaker voice editing,
/// M4B export, delete episode) + centered <c>580 px</c> dialogue stream &amp; prose follow view
/// + playback transport bar.
/// </summary>
public sealed class TheatreTabView : UserControl, ITabContent, IMiniPlayerSource
{
    private MainWindow _ownerWindow;
    private readonly LibraryService _library;
    private readonly string _bookId;
    private readonly BookDetail _detail;

    private uint _section;
    private uint _activeSceneIdx;
    private string _mainTab = "stage"; // stage | text | scenes | cast
    private bool _isAmbient = true;
    private Color? _coverTintColor;
    private Dictionary<uint, TheatreEpisode> _episodesBySection = new();
    private Dictionary<string, string> _castColors = new(StringComparer.Ordinal);
    private string[] _proseSentences = [];
    private bool _disposed;

    // UI Hosts
    private readonly Grid _rootGrid = new();
    private readonly Grid _sideBodyHost = new();
    private readonly Grid _mainBodyHost = new();
    private readonly Grid _topBarHost = new();

    // ITabContent
    public string TabId { get; }
    public string TabTitle => $"{_detail.Summary.Title} · {L10n.T("声剧")}";
    public string? BookId => _bookId;
    public string TabKind => "theatre";
    public string TabIconName => "headphones";
    public bool IsPinned => false;
    public bool IsAudioPlaying => !_disposed && TheatreWorker.Shared.IsPlayingEpisode(_bookId, _section);
    public PaperChromeTheme? ActivePaperChrome => null;
    public UIElement ViewElement => this;
    public event Action? TabMetaChanged;

    // IMiniPlayerSource
    string IMiniPlayerSource.SourceId => $"theatre:{_bookId}";
    string IMiniPlayerSource.Title => _detail.Summary.Title;
    string IMiniPlayerSource.Subtitle => TheatreWorker.Shared.ActiveSubtitle is { Length: > 0 } sub
        ? sub
        : (CurrentScene?.Title ?? SectionTitle(_section));
    string? IMiniPlayerSource.CoverPath => _detail.Summary.CoverPath;
    bool IMiniPlayerSource.IsPlaying => IsAudioPlaying;
    double IMiniPlayerSource.ProgressRatio
    {
        get
        {
            var w = TheatreWorker.Shared;
            if (!string.Equals(w.PlayingBookId, _bookId, StringComparison.Ordinal) || w.PlayingSection != _section || w.Duration <= 0.1)
                return 0.0;
            return Math.Clamp(w.CurrentTime / w.Duration, 0.0, 1.0);
        }
    }
    double IMiniPlayerSource.PlaybackRate => TheatreWorker.Shared.PlaybackRate;
    public event Action? StateChanged;

    private TheatreEpisode? CurrentEpisode => _episodesBySection.TryGetValue(_section, out var ep) ? ep : null;
    private TheatreScene[] CurrentScenes => CurrentEpisode?.Scenes ?? [];
    private TheatreScene? CurrentScene =>
        CurrentScenes.FirstOrDefault(s => s.SceneIndex == _activeSceneIdx) ?? CurrentScenes.FirstOrDefault();

    public TheatreTabView(
        MainWindow ownerWindow,
        LibraryService library,
        string bookId,
        uint? initialSection = null,
        uint? initialSceneIndex = null,
        bool autoPlay = false)
    {
        _ownerWindow = ownerWindow;
        _library = library;
        _bookId = bookId;
        _detail = library.GetBookDetail(bookId);
        TabId = $"theatre:{bookId}";

        ReloadEpisodes();
        if (initialSection is uint initSec && _episodesBySection.ContainsKey(initSec))
            _section = initSec;
        else if (_episodesBySection.Values.FirstOrDefault(e => e.Status == TheatreStatus.Ready) is { } readyEp)
            _section = readyEp.Section;
        else if (_episodesBySection.Keys.Count > 0)
            _section = _episodesBySection.Keys.Min();
        else
            _section = initialSection ?? 0;

        _activeSceneIdx = initialSceneIndex ?? CurrentScenes.FirstOrDefault()?.SceneIndex ?? 0;
        _isAmbient = !string.Equals(_library.Prefs.TheatreSurface, "mist", StringComparison.OrdinalIgnoreCase);
        LoadSectionAux();

        BuildSkeleton();
        Content = _rootGrid;
        AutomationProperties.SetAutomationId(this, "yy.theatre.tab");

        TheatreWorker.Shared.Updated += OnWorkerUpdated;
        TheatreWorker.Shared.PlaybackChanged += OnPlaybackChanged;

        RenderAll();

        if (!string.IsNullOrEmpty(_detail.Summary.CoverPath) && System.IO.File.Exists(_detail.Summary.CoverPath))
        {
            var uiQueue = DispatcherQueue;
            _ = Task.Run(async () =>
            {
                try
                {
                    var c = await CoverColorHelper.LoadLeadCardColorAsync(_detail.Summary.CoverPath, dark: true);
                    uiQueue?.TryEnqueue(() =>
                    {
                        if (_disposed) return;
                        _coverTintColor = c;
                        if (_isAmbient) RenderLeftSidebar();
                    });
                }
                catch { }
            });
        }

        if (autoPlay && CurrentEpisode is { } ep)
        {
            TheatreWorker.Shared.Play(_library, ep, _activeSceneIdx, _detail.Summary.Title);
            App.CurrentApp?.SetActiveMiniPlayerSource(this);
        }
    }

    public void FocusEpisode(uint? section, uint? sceneIndex, bool autoPlay)
    {
        if (_disposed) return;
        ReloadEpisodes();
        if (section is uint s)
        {
            _section = s;
            LoadSectionAux();
        }
        if (sceneIndex is uint si) _activeSceneIdx = si;
        else _activeSceneIdx = CurrentScenes.FirstOrDefault()?.SceneIndex ?? 0;

        if (autoPlay && CurrentEpisode is { } ep)
        {
            TheatreWorker.Shared.Play(_library, ep, _activeSceneIdx, _detail.Summary.Title);
            App.CurrentApp?.SetActiveMiniPlayerSource(this);
        }
        RenderAll();
    }

    private void BuildSkeleton()
    {
        // 330px left column hosts the floating 316px rounded cover theater card (14px outer margin),
        // keeping the top edge seamlessly unified with the Canvas window tab strip.
        _rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(330) });
        _rootGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        Grid.SetColumn(_sideBodyHost, 0);
        _rootGrid.Children.Add(_sideBodyHost);

        var rightPane = new Grid();
        rightPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        Grid.SetRow(_topBarHost, 0);
        Grid.SetRow(_mainBodyHost, 1);
        rightPane.Children.Add(_topBarHost);
        rightPane.Children.Add(_mainBodyHost);

        Grid.SetColumn(rightPane, 1);
        _rootGrid.Children.Add(rightPane);
    }

    private static Grid WrapEditorialColumn(UIElement child, Thickness padding)
    {
        // Three-column [1*, (1000*, MaxWidth=680), 1*] centering grid guarantees TopBar and all 4
        // editorial body tabs (Script / Prose / Scenes / Cast) share the exact same 680px column
        // alignment regardless of child intrinsic width.
        var outer = new Grid { HorizontalAlignment = HorizontalAlignment.Stretch };
        outer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        outer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1000, GridUnitType.Star), MaxWidth = 680 });
        outer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var inner = new Border
        {
            Padding = padding,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Child = child,
        };
        Grid.SetColumn(inner, 1);
        outer.Children.Add(inner);
        return outer;
    }

    private static ScrollViewer MakeEditorialScrollViewer(UIElement content, Thickness padding) =>
        new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = WrapEditorialColumn(content, padding),
        };

    private void ReloadEpisodes()
    {
        var map = new Dictionary<uint, TheatreEpisode>();
        try
        {
            foreach (var ep in _library.Core.TheatreListEpisodes(_bookId))
                map[ep.Section] = ep;
        }
        catch { }
        _episodesBySection = map;
    }

    private void LoadSectionAux()
    {
        try { _proseSentences = _library.Core.Sentences(_bookId, _section); }
        catch { _proseSentences = []; }

        var cmap = new Dictionary<string, string>(StringComparer.Ordinal);
        try
        {
            foreach (var c in _library.Core.CastCharacters(_bookId, _section))
            {
                cmap[c.Id] = c.Color;
                cmap[c.Name] = c.Color;
            }
        }
        catch { }
        _castColors = cmap;
    }

    private string SectionTitle(uint sec)
    {
        if (sec < _detail.Sections.Length && !string.IsNullOrWhiteSpace(_detail.Sections[sec].Title))
            return _detail.Sections[sec].Title!.Trim();
        var toc = _detail.Toc.FirstOrDefault(t => t.Section == sec && !string.IsNullOrWhiteSpace(t.Title));
        if (toc is not null) return toc.Title.Trim();
        return L10n.Tr($"第 {sec + 1} 章", $"Chapter {sec + 1}");
    }

    private string DefaultNarratorId() =>
        _library.Prefs.GetVoiceForLanguage(_detail.Summary.Language) ?? "";

    private string BookLanguage() =>
        string.IsNullOrWhiteSpace(_detail.Summary.Language) ? "zh-Hans" : _detail.Summary.Language;

    private void OnWorkerUpdated(string _)
    {
        if (_disposed) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (_disposed) return;
            ReloadEpisodes();
            if (!_episodesBySection.ContainsKey(_section) && _episodesBySection.Count > 0)
            {
                _section = _episodesBySection.Keys.Min();
                _activeSceneIdx = CurrentScenes.FirstOrDefault()?.SceneIndex ?? 0;
                LoadSectionAux();
            }
            RenderAll();
            TabMetaChanged?.Invoke();
        });
    }

    private void OnPlaybackChanged()
    {
        if (_disposed) return;
        DispatcherQueue?.TryEnqueue(() =>
        {
            if (_disposed) return;
            var w = TheatreWorker.Shared;
            if (string.Equals(w.PlayingBookId, _bookId, StringComparison.Ordinal) &&
                w.PlayingSection == _section &&
                w.PlayingSceneIndex is uint playingSc)
            {
                _activeSceneIdx = playingSc;
            }
            if (IsAudioPlaying) App.CurrentApp?.SetActiveMiniPlayerSource(this);
            RenderLeftSidebar();
            RenderMainBody();
            TabMetaChanged?.Invoke();
            StateChanged?.Invoke();
        });
    }

    private void RenderAll()
    {
        if (_disposed) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        // Match MainWindow ActiveTabSurfaceKind.Canvas exactly (#F9F7F3 light / #1C1A18 dark)
        // so the active top tab fuses seamlessly into the page canvas with zero color seam.
        Color canvasBg = dark
            ? Color.FromArgb(255, 28, 26, 24)
            : Color.FromArgb(255, 249, 247, 243);
        _rootGrid.Background = ThemeHelper.Brush(canvasBg);
        _rootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;

        RenderLeftSidebar();
        RenderTopBar();
        RenderMainBody();
        UiTypography.ApplyTree(_rootGrid);
    }

    private Brush BuildAmbientBrush(bool dark)
    {
        if (!_isAmbient)
        {
            Color mist = dark ? Color.FromArgb(255, 25, 26, 29) : Color.FromArgb(255, 235, 236, 235);
            return ThemeHelper.Brush(mist);
        }
        Color baseCol = _coverTintColor ?? Color.FromArgb(255, 90, 100, 84);
        Color c0 = Color.FromArgb(255, (byte)Math.Clamp((int)(baseCol.R * 0.62 + 24), 48, 122), (byte)Math.Clamp((int)(baseCol.G * 0.62 + 24), 52, 124), (byte)Math.Clamp((int)(baseCol.B * 0.62 + 22), 46, 118));
        Color c1 = Color.FromArgb(255, (byte)Math.Clamp((int)(c0.R * 0.80), 36, 98), (byte)Math.Clamp((int)(c0.G * 0.80), 40, 100), (byte)Math.Clamp((int)(c0.B * 0.80), 34, 96));
        Color c2 = Color.FromArgb(255, (byte)Math.Clamp((int)(c0.R * 0.64), 28, 80), (byte)Math.Clamp((int)(c0.G * 0.64), 30, 82), (byte)Math.Clamp((int)(c0.B * 0.64), 26, 78));
        return new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0.5, 0),
            EndPoint = new Windows.Foundation.Point(0.5, 1),
            GradientStops =
            {
                new GradientStop { Color = c0, Offset = 0.0 },
                new GradientStop { Color = c1, Offset = 0.52 },
                new GradientStop { Color = c2, Offset = 1.0 },
            },
        };
    }

    // ── Direction I Left 316px Ambient Cover + Integrated Playback Deck ──

    private void RenderLeftSidebar()
    {
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var worker = TheatreWorker.Shared;
        var sc = CurrentScene;
        var job = worker.GetJobState(_bookId, _section);
        bool isRetaking = sc is not null && job.Phase == TheatreJobPhase.Retaking && job.TargetSceneIndex == sc.SceneIndex;
        bool hasBackup = !string.IsNullOrWhiteSpace(sc?.PrevAudioRelPath);
        bool isThisEp = string.Equals(worker.PlayingBookId, _bookId, StringComparison.Ordinal) && worker.PlayingSection == _section;
        double curDur = Math.Max(1.0, isThisEp ? worker.Duration : (sc?.DurationMs ?? 180_000) / 1000.0);
        double curTime = isThisEp ? worker.CurrentTime : 0.0;

        bool lightText = _isAmbient || dark;
        Color fg1 = lightText ? Color.FromArgb(255, 248, 248, 246) : Color.FromArgb(255, 30, 32, 36);
        Color fg2 = lightText ? Color.FromArgb(196, 255, 255, 255) : Color.FromArgb(255, 92, 95, 102);
        Color fg3 = lightText ? Color.FromArgb(136, 255, 255, 255) : Color.FromArgb(255, 133, 136, 144);
        Color secFill = _isAmbient
            ? Color.FromArgb(36, 255, 255, 255)
            : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(18, 24, 26, 32));
        Color rowDiv = lightText ? Color.FromArgb(32, 255, 255, 255) : Color.FromArgb(18, 0, 0, 0);
        Color trkCol = lightText ? Color.FromArgb(46, 255, 255, 255) : Color.FromArgb(30, 24, 26, 32);
        Color doneCol = lightText ? Color.FromArgb(132, 255, 255, 255) : Color.FromArgb(108, 24, 26, 32);
        Color curCol = lightText ? Colors.White : Color.FromArgb(255, 31, 33, 37);

        _sideBodyHost.Children.Clear();
        _sideBodyHost.Background = null;

        var sideGrid = new Grid { Padding = new Thickness(20, 14, 20, 16) };
        sideGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sideGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        sideGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // Top row: Chapter selector pill + ✨ surface toggle + ⋯ more
        var topRow = new Grid { ColumnSpacing = 6 };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var orderedEps = _episodesBySection.Values.OrderBy(e => e.Section).ToArray();
        var chapInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        chapInner.Children.Add(L10n.Skip(new TextBlock
        {
            Text = SectionTitle(_section),
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(fg1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = 166,
        }));
        chapInner.Children.Add(YYIcons.Make("chevron-down", 9.5, ThemeHelper.Brush(fg2)));
        var chapBtn = new Button
        {
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(10, 0, 9, 0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(secFill),
            BorderThickness = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Left,
            UseSystemFocusVisuals = false,
            Content = chapInner,
        };
        if (orderedEps.Length > 0)
        {
            chapBtn.Flyout = YYContextMenu.Build(dark, _library.Prefs.Tint, m =>
            {
                foreach (var ep in orderedEps)
                {
                    uint secCap = ep.Section;
                    bool isCur = secCap == _section;
                    m.AddItem(SectionTitle(secCap), isCur ? "checkmark" : "headphones", () =>
                    {
                        _section = secCap;
                        _activeSceneIdx = _episodesBySection.TryGetValue(secCap, out var nextEp)
                            ? (nextEp.Scenes.FirstOrDefault()?.SceneIndex ?? 0)
                            : 0;
                        LoadSectionAux();
                        RenderAll();
                    }, isBold: isCur, rawText: true);
                }
            });
        }
        topRow.Children.Add(chapBtn);

        var surfBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(secFill),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("sparkles", 11.5, ThemeHelper.Brush(fg1)),
        };
        ToolTipService.SetToolTip(surfBtn, L10n.T("切换封面氛围与素白浅雾背景"));
        surfBtn.Click += (_, _) =>
        {
            _isAmbient = !_isAmbient;
            _library.Prefs.TheatreSurface = _isAmbient ? "ambient" : "mist";
            _library.SavePrefsDebounced();
            RenderLeftSidebar();
        };
        Grid.SetColumn(surfBtn, 1);
        topRow.Children.Add(surfBtn);

        var epMoreBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(secFill),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("more", 12, ThemeHelper.Brush(fg1)),
        };
        epMoreBtn.Flyout = YYContextMenu.Build(dark, _library.Prefs.Tint, m =>
        {
            if (CurrentScene is not null)
                m.AddItem("编辑场景声场与配乐", "sliders", () => _ = ShowSceneCuesDialogAsync(_activeSceneIdx));
            m.AddItem("生成更多章节", "plus", () => _ = OpenStudioForMoreAsync());
            m.AddSeparator();
            m.AddItem("删除本章声剧", "trash", () => _ = ConfirmDeleteEpisodeAsync(), danger: true);
        });
        Grid.SetColumn(epMoreBtn, 2);
        topRow.Children.Add(epMoreBtn);
        sideGrid.Children.Add(topRow);

        // Center Cover + Scene Title + Ambience + V1/V2 Pills
        var heroStack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Spacing = 0 };
        var coverView = BookVisuals.CreateCoverView(_detail.Summary, 132, 178, dark);
        coverView.HorizontalAlignment = HorizontalAlignment.Center;
        heroStack.Children.Add(coverView);

        int activePos = Math.Max(1, Array.FindIndex(CurrentScenes, s => s.SceneIndex == _activeSceneIdx) + 1);
        heroStack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr($"第 {activePos} / {Math.Max(1, CurrentScenes.Length)} 段", $"Scene {activePos} / {Math.Max(1, CurrentScenes.Length)}"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(fg3),
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 14, 0, 0),
        }));
        heroStack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = sc?.Title ?? SectionTitle(_section),
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 17.5,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(fg1),
            HorizontalAlignment = HorizontalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(0, 3, 0, 0),
        }));
        if (sc is not null)
        {
            string cue = string.IsNullOrWhiteSpace(sc.AmbienceCue) ? sc.AcousticSpace : sc.AmbienceCue;
            heroStack.Children.Add(L10n.Skip(new TextBlock
            {
                Text = cue,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(fg2),
                HorizontalAlignment = HorizontalAlignment.Center,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 3, 0, 0),
            }));
        }

        if (hasBackup && !isRetaking && sc is not null)
        {
            bool showingV2 = sc.AudioRelPath?.Contains("_v2", StringComparison.Ordinal) == true;
            var abRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 10, 0, 0) };
            var swapBtn = new Button
            {
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(secFill),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = new TextBlock { Text = L10n.T(showingV2 ? "第 2 版 · 切原版" : "原版 · 切第 2 版"), FontSize = 11, Foreground = ThemeHelper.Brush(fg1) },
            };
            AutomationProperties.SetAutomationId(swapBtn, "yy.theatre.swapTake");
            swapBtn.Click += (_, _) =>
            {
                worker.SwapSceneTake(_library, _bookId, _section, sc.SceneIndex);
                ReloadEpisodes();
                RenderAll();
            };
            abRow.Children.Add(swapBtn);

            var keepBtn = CastUiHelper.CreateLiftedWhitePillButton(
                new TextBlock { Text = L10n.T("采用"), FontSize = 11, FontWeight = FontWeights.SemiBold },
                24, ambientSurface: _isAmbient, dark: dark, stretch: false);
            AutomationProperties.SetAutomationId(keepBtn, "yy.theatre.keepTake");
            keepBtn.Click += (_, _) =>
            {
                worker.KeepSceneTake(_library, _bookId, _section, sc.SceneIndex);
                ReloadEpisodes();
                RenderAll();
            };
            abRow.Children.Add(keepBtn);
            heroStack.Children.Add(abRow);
        }
        else if (isRetaking)
        {
            var rtRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            rtRow.Children.Add(new ProgressRing { IsActive = true, Width = 12, Height = 12, Foreground = ThemeHelper.Brush(fg1) });
            rtRow.Children.Add(new TextBlock { Text = L10n.T("正在生成第 2 版"), FontSize = 11, Foreground = ThemeHelper.Brush(fg2) });
            heroStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(secFill),
                Padding = new Thickness(10, 4, 10, 4),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 10, 0, 0),
                Child = rtRow,
            });
        }
        Grid.SetRow(heroStack, 1);
        sideGrid.Children.Add(heroStack);

        // Integrated Bottom Playback Deck + Quiet Utility Row (1.0× | ↺ 重做这段 | ↑ 导出)
        var deck = new StackPanel { Spacing = 0 };
        if (CurrentScenes.Length > 0)
        {
            var segGrid = new Grid { ColumnSpacing = 4 };
            for (int i = 0; i < CurrentScenes.Length; i++)
            {
                segGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var item = CurrentScenes[i];
                bool playable = TheatreWorker.PlayableRelPath(item) is not null;
                double fill = item.SceneIndex < _activeSceneIdx ? 1.0
                    : item.SceneIndex > _activeSceneIdx ? 0.0
                    : Math.Clamp(curTime / curDur, 0.0, 1.0);

                var barTrack = new Grid
                {
                    Height = item.SceneIndex == _activeSceneIdx ? 4 : 3,
                    CornerRadius = new CornerRadius(2),
                    Background = ThemeHelper.Brush(trkCol),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                if (fill > 0.005)
                {
                    var fg = new Grid();
                    fg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(fill, GridUnitType.Star) });
                    fg.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(0.0001, 1.0 - fill), GridUnitType.Star) });
                    fg.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(2),
                        Background = ThemeHelper.Brush(item.SceneIndex == _activeSceneIdx ? curCol : doneCol),
                    });
                    barTrack.Children.Add(fg);
                }

                uint scCap = item.SceneIndex;
                var segBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Padding = new Thickness(0, 5, 0, 5),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    IsEnabled = playable,
                    Opacity = playable ? 1.0 : 0.35,
                    UseSystemFocusVisuals = false,
                    Content = barTrack,
                };
                segBtn.Click += (_, _) =>
                {
                    if (CurrentEpisode is { } ep)
                    {
                        _activeSceneIdx = scCap;
                        worker.Play(_library, ep, scCap, _detail.Summary.Title);
                        App.CurrentApp?.SetActiveMiniPlayerSource(this);
                        RenderAll();
                    }
                };
                Grid.SetColumn(segBtn, i);
                segGrid.Children.Add(segBtn);
            }
            deck.Children.Add(segGrid);
        }

        var clockGrid = new Grid { Margin = new Thickness(0, 0, 0, 8) };
        clockGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        clockGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        clockGrid.Children.Add(L10n.Skip(new TextBlock { Text = FormatClock(curTime), FontSize = 10.5, Foreground = ThemeHelper.Brush(fg3) }));
        var remTb = L10n.Skip(new TextBlock { Text = "-" + FormatClock(Math.Max(0, curDur - curTime)), FontSize = 10.5, Foreground = ThemeHelper.Brush(fg3) });
        Grid.SetColumn(remTb, 1);
        clockGrid.Children.Add(remTb);
        deck.Children.Add(clockGrid);

        var tpRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14, HorizontalAlignment = HorizontalAlignment.Center };
        Button MakeDeckIcon(string iconName, double iconSize, string tip, Action onClick)
        {
            var b = new Button
            {
                Width = 30,
                Height = 30,
                MinWidth = 30,
                MinHeight = 30,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(15),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = YYIcons.Make(iconName, iconSize, ThemeHelper.Brush(fg2)),
            };
            ToolTipService.SetToolTip(b, L10n.T(tip));
            b.Click += (_, _) => onClick();
            return b;
        }
        tpRow.Children.Add(MakeDeckIcon("backward-end", 13.5, "上一段", () => StepScene(-1)));
        tpRow.Children.Add(MakeDeckIcon("goback-15", 16, "后退 15 秒", () => worker.Seek(curTime - 15)));
        var playBtn = CastUiHelper.CreateLiftedWhitePillButton(
            YYIcons.Make(IsAudioPlaying ? "pause" : "play", 16, ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22)), filled: true),
            44, ambientSurface: _isAmbient, dark: dark, stretch: false);
        playBtn.Width = 44;
        playBtn.Padding = new Thickness(0);
        AutomationProperties.SetAutomationId(playBtn, "yy.theatre.playPause");
        ToolTipService.SetToolTip(playBtn, L10n.T(IsAudioPlaying ? "暂停" : "播放"));
        playBtn.Click += (_, _) => TogglePlayPauseInternal();
        tpRow.Children.Add(playBtn);
        tpRow.Children.Add(MakeDeckIcon("goforward-30", 16, "前进 30 秒", () => worker.Seek(curTime + 30)));
        tpRow.Children.Add(MakeDeckIcon("forward-end", 13.5, "下一段", () => StepScene(1)));
        deck.Children.Add(tpRow);

        deck.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(rowDiv), Margin = new Thickness(0, 14, 0, 10) });

        var utilGrid = new Grid();
        utilGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        utilGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        utilGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        Button MakeUtilBtn(FrameworkElement content, string? autoId, bool enabled, Action onClick)
        {
            var b = new Button
            {
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(7, 0, 7, 0),
                CornerRadius = new CornerRadius(13),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                IsEnabled = enabled,
                Content = content,
            };
            if (!string.IsNullOrEmpty(autoId)) AutomationProperties.SetAutomationId(b, autoId);
            b.Click += (_, _) => onClick();
            return b;
        }

        var rateBtn = MakeUtilBtn(L10n.Skip(new TextBlock { Text = $"{worker.PlaybackRate:0.#}×", FontSize = 11.5, Foreground = ThemeHelper.Brush(fg2) }), null, true, () =>
        {
            worker.CyclePlaybackRate();
            RenderLeftSidebar();
        });
        utilGrid.Children.Add(rateBtn);

        var rtContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        rtContent.Children.Add(YYIcons.Make("arrow-undo", 11, ThemeHelper.Brush(fg2)));
        rtContent.Children.Add(new TextBlock { Text = L10n.T("重做这段"), FontSize = 11.5, Foreground = ThemeHelper.Brush(fg2) });
        var retakeBtn = MakeUtilBtn(rtContent, "yy.theatre.retake", CurrentScene is not null, () => _ = ShowRetakeDialogAsync(_activeSceneIdx));
        retakeBtn.HorizontalAlignment = HorizontalAlignment.Center;
        Grid.SetColumn(retakeBtn, 1);
        utilGrid.Children.Add(retakeBtn);

        var expContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        expContent.Children.Add(YYIcons.Make("share", 11, ThemeHelper.Brush(fg2)));
        expContent.Children.Add(new TextBlock { Text = L10n.T("导出"), FontSize = 11.5, Foreground = ThemeHelper.Brush(fg2) });
        var exportBtn = MakeUtilBtn(expContent, "yy.theatre.exportM4b", CurrentEpisode is not null, () => _ = ShowExportM4bDialogAsync());
        Grid.SetColumn(exportBtn, 2);
        utilGrid.Children.Add(exportBtn);

        deck.Children.Add(utilGrid);
        Grid.SetRow(deck, 2);
        sideGrid.Children.Add(deck);

        var cardBorder = new Border
        {
            Margin = new Thickness(14, 10, 0, 14),
            CornerRadius = new CornerRadius(14),
            Background = BuildAmbientBrush(dark),
            BorderThickness = new Thickness(1),
            BorderBrush = ThemeHelper.Brush(_isAmbient
                ? Color.FromArgb(24, 255, 255, 255)
                : (dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(20, 42, 43, 46))),
            Child = sideGrid,
        };
        _sideBodyHost.Children.Add(cardBorder);
    }

    // ── Direction I Right Editorial Top Bar (台词 | 原文 | 段落 | 演员) ──

    private void RenderTopBar()
    {
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        double totalSecs = CurrentScenes.Sum(s => s.DurationMs / 1000.0);

        _topBarHost.Children.Clear();
        var bar = new Grid
        {
            ColumnSpacing = 12,
        };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var seg = YYChrome.MakeSegmentedBar(
            [("stage", "台词"), ("text", "原文"), ("scenes", "段落"), ("cast", "演员")],
            _mainTab,
            t => { _mainTab = t; RenderTopBar(); RenderMainBody(); },
            dark,
            fontSize: 12,
            height: 32,
            stretch: false);
        AutomationProperties.SetAutomationId(seg, "yy.theatre.mainTab");
        bar.Children.Add(seg);

        if (_mainTab == "text")
        {
            var jumpBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(12, 0, 12, 0),
                CornerRadius = new CornerRadius(15),
                Content = L10n.T("定位原文"),
                FontSize = 11.5,
                VerticalAlignment = VerticalAlignment.Center,
            };
            AutomationProperties.SetAutomationId(jumpBtn, "yy.theatre.jumpProse");
            jumpBtn.Click += (_, _) =>
            {
                int targetSentence = TheatreWorker.Shared.ActiveSourceSentence ?? (int)(CurrentScene?.FirstSentence ?? 0);
                App.CurrentApp?.OpenBook(_bookId, section: _section, sentence: targetSentence);
            };
            Grid.SetColumn(jumpBtn, 2);
            bar.Children.Add(jumpBtn);
        }
        else
        {
            string hint = _mainTab == "stage"
                ? L10n.T("点击任意句跳播")
                : (totalSecs > 0 ? $"{SectionTitle(_section)} · {FormatClock(totalSecs)}" : SectionTitle(_section));
            var hintTb = L10n.Skip(new TextBlock
            {
                Text = hint,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            });
            Grid.SetColumn(hintTb, 2);
            bar.Children.Add(hintTb);
        }

        _topBarHost.Children.Add(WrapEditorialColumn(bar, new Thickness(28, 12, 28, 10)));
    }

    // ── Direction I Right Editorial Stage / Prose / Clean Scenes / Clean Cast ──

    private void RenderMainBody()
    {
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var green = CastUiHelper.SemanticGreen(dark);

        _mainBodyHost.Children.Clear();
        if (_mainTab == "text")
        {
            RenderProseBody(dark, p, tc);
            return;
        }
        if (_mainTab == "scenes")
        {
            RenderCleanScenesBody(dark, p, green);
            return;
        }
        if (_mainTab == "cast")
        {
            RenderCleanCastBody(dark, p);
            return;
        }

        var sc = CurrentScene;
        if (sc is null)
        {
            var emptyStack = new StackPanel { Spacing = 10, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            emptyStack.Children.Add(new TextBlock { Text = L10n.T("暂无可播放段落"), FontSize = 13.5, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Center });
            var genBtn = CastUiHelper.CreateLiftedWhitePillButton(new TextBlock { Text = L10n.T("生成本章声剧"), FontSize = 12.5, FontWeight = FontWeights.SemiBold }, 34, ambientSurface: false, dark: dark, stretch: false);
            genBtn.HorizontalAlignment = HorizontalAlignment.Center;
            genBtn.Click += async (_, _) => await OpenStudioForMoreAsync();
            emptyStack.Children.Add(genBtn);
            _mainBodyHost.Children.Add(emptyStack);
            return;
        }

        var worker = TheatreWorker.Shared;
        uint? liveEvIdx = (string.Equals(worker.PlayingBookId, _bookId, StringComparison.Ordinal)
            && worker.PlayingSection == _section
            && worker.PlayingSceneIndex == sc.SceneIndex)
            ? worker.ActiveEventIndex
            : null;
        uint? focusEvIdx = liveEvIdx ?? sc.Events.FirstOrDefault(e => e.Kind == TheatreEventKind.Dialogue)?.EventIndex ?? sc.Events.FirstOrDefault()?.EventIndex;

        var container = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Spacing = 22,
        };

        // Unboxed Editorial Script Lines (Apple Music Lyrics style)
        foreach (var ev in sc.Events)
        {
            if (ev.Kind == TheatreEventKind.Pause || string.IsNullOrWhiteSpace(ev.Text)) continue;
            bool isActive = focusEvIdx == ev.EventIndex;
            int delta = focusEvIdx is uint act ? (int)ev.EventIndex - (int)act : 0;
            double rowOpacity = isActive ? 1.0 : (delta < 0 ? 0.42 : (delta == 1 ? 0.50 : 0.28));

            if (ev.Kind == TheatreEventKind.Sfx)
            {
                container.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(10, 4, 10, 4),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Margin = new Thickness(16, 0, 0, 0),
                    Opacity = isActive ? 1.0 : 0.62,
                    Child = L10n.Skip(new TextBlock { Text = ev.Text, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3) }),
                });
                continue;
            }

            var spk = sc.Speakers.FirstOrDefault(s => s.Id == ev.SpeakerId);
            string spName = spk?.Name ?? L10n.T("旁白");
            string glyph = string.IsNullOrEmpty(spName) ? "旁" : spName[..1];
            string hex = CastUiHelper.DeterministicSpeakerHex(spk?.CharId ?? ev.SpeakerId, spName, _castColors);
            Color spCol = CastUiHelper.ParseHexColor(hex, p.T2);
            bool isNar = spName == L10n.T("旁白") || string.Equals(ev.SpeakerId, "narrator", StringComparison.OrdinalIgnoreCase);
            bool isInner = ev.Kind == TheatreEventKind.InnerOs;

            var evGrid = new Grid { ColumnSpacing = 12, Opacity = rowOpacity };
            evGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
            evGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var accentRail = new Border
            {
                Width = 2.5,
                CornerRadius = new CornerRadius(1.5),
                Background = ThemeHelper.Brush(isActive ? (isNar ? p.T2 : spCol) : Colors.Transparent),
                Margin = new Thickness(0, 3, 0, 2),
            };
            evGrid.Children.Add(accentRail);

            var col = new StackPanel { Spacing = 5 };
            var metaRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            metaRow.Children.Add(isNar
                ? CastUiHelper.CreateGhostAvatar(glyph, 22, false, p)
                : CastUiHelper.CreateAvatarCircle(glyph, hex, 22, false, dark));
            metaRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = spName,
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(isNar ? p.T2 : spCol),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            string dirMeta = (isInner ? $"· {L10n.T("内心")}" : "")
                + (string.IsNullOrWhiteSpace(ev.Direction) ? "" : $" · {ev.Direction}");
            if (!string.IsNullOrWhiteSpace(dirMeta))
            {
                metaRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = dirMeta.Trim(),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
            }
            col.Children.Add(metaRow);

            var txtTb = L10n.Skip(new TextBlock
            {
                Text = ev.Text,
                FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                FontSize = isActive ? 20 : 15.5,
                FontWeight = isActive ? FontWeights.Medium : FontWeights.Normal,
                FontStyle = isInner ? Windows.UI.Text.FontStyle.Italic : Windows.UI.Text.FontStyle.Normal,
                Foreground = ThemeHelper.Brush(isActive ? p.T1 : (isInner ? p.T2 : CastUiHelper.WithAlpha(p.T1, 224))),
                TextWrapping = TextWrapping.Wrap,
                LineHeight = isActive ? 32 : 26,
            });
            col.Children.Add(txtTb);
            Grid.SetColumn(col, 1);
            evGrid.Children.Add(col);

            var evBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = double.NaN,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(4, 2, 4, 2),
                Content = evGrid,
            };
            var evCap = ev;
            uint scCap = sc.SceneIndex;
            evBtn.Click += (_, _) =>
            {
                if (CurrentEpisode is { } ep)
                {
                    TheatreWorker.Shared.SeekToEvent(_library, ep, scCap, evCap, _detail.Summary.Title);
                    App.CurrentApp?.SetActiveMiniPlayerSource(this);
                }
            };
            container.Children.Add(evBtn);
        }

        _mainBodyHost.Children.Add(MakeEditorialScrollViewer(container, new Thickness(28, 12, 28, 36)));
    }

    private void RenderCleanScenesBody(bool dark, YYPalette p, Color green)
    {
        var list = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var sc in CurrentScenes)
        {
            bool playable = TheatreWorker.PlayableRelPath(sc) is not null;
            bool isCur = sc.SceneIndex == _activeSceneIdx;
            string cueText = string.IsNullOrWhiteSpace(sc.AmbienceCue) ? sc.AcousticSpace : sc.AmbienceCue;
            if (!string.IsNullOrWhiteSpace(sc.BgmCue)) cueText = $"{cueText} · {sc.BgmCue}";

            var rowG = new Grid { ColumnSpacing = 10 };
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var mainG = new Grid { ColumnSpacing = 12 };
            mainG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            mainG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            FrameworkElement lead = isCur
                ? YYIcons.Make("waveform", 13, ThemeHelper.Brush(green))
                : L10n.Skip(new TextBlock
                {
                    Text = (sc.SceneIndex + 1).ToString(),
                    FontSize = 12.5,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
            lead.VerticalAlignment = VerticalAlignment.Center;
            mainG.Children.Add(lead);

            var meta = new StackPanel { Spacing = 2 };
            meta.Children.Add(L10n.Skip(new TextBlock
            {
                Text = sc.Title,
                FontSize = 13.5,
                FontWeight = isCur ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            meta.Children.Add(L10n.Skip(new TextBlock
            {
                Text = cueText,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            Grid.SetColumn(meta, 1);
            mainG.Children.Add(meta);

            uint capSceneIdx = sc.SceneIndex;
            var selBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = double.NaN,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(6, 8, 6, 8),
                IsEnabled = playable,
                Content = mainG,
            };
            selBtn.Click += (_, _) =>
            {
                _activeSceneIdx = capSceneIdx;
                if (CurrentEpisode is { } ep)
                {
                    TheatreWorker.Shared.Play(_library, ep, capSceneIdx, _detail.Summary.Title);
                    App.CurrentApp?.SetActiveMiniPlayerSource(this);
                }
                RenderAll();
            };
            rowG.Children.Add(selBtn);

            var retakeInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            retakeInner.Children.Add(YYIcons.Make("arrow-undo", 10.5, ThemeHelper.Brush(p.T2)));
            retakeInner.Children.Add(new TextBlock { Text = L10n.T("重做"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T2) });
            var retakeIconBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(8, 0, 8, 0),
                CornerRadius = new CornerRadius(13),
                VerticalAlignment = VerticalAlignment.Center,
                Opacity = isCur ? 1.0 : 0.0,
                Content = retakeInner,
            };
            AutomationProperties.SetAutomationId(retakeIconBtn, $"yy.theatre.scene.retake.{capSceneIdx}");
            retakeIconBtn.Click += (_, _) => _ = ShowRetakeDialogAsync(capSceneIdx);
            Grid.SetColumn(retakeIconBtn, 1);
            rowG.Children.Add(retakeIconBtn);

            if (sc.DurationMs > 0)
            {
                var durTb = L10n.Skip(new TextBlock
                {
                    Text = FormatClock(sc.DurationMs / 1000.0),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                Grid.SetColumn(durTb, 2);
                rowG.Children.Add(durTb);
            }

            var rowBorder = new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = ThemeHelper.Brush(isCur ? CastUiHelper.WithAlpha(p.T1, 15) : Colors.Transparent),
                Padding = new Thickness(8, 3, 12, 3),
                Opacity = playable ? 1.0 : 0.45,
                Child = rowG,
            };
            if (!isCur)
            {
                rowBorder.PointerEntered += (_, _) => retakeIconBtn.Opacity = 1.0;
                rowBorder.PointerExited += (_, _) => retakeIconBtn.Opacity = 0.0;
            }
            list.Children.Add(rowBorder);
        }
        _mainBodyHost.Children.Add(MakeEditorialScrollViewer(list, new Thickness(28, 6, 28, 28)));
    }

    private void RenderCleanCastBody(bool dark, YYPalette p)
    {
        var list = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Stretch };
        if (CurrentScene is { } sc)
        {
            var allVoices = AudioPlayer.GetAllVoiceOptions(_library, _bookId);
            foreach (var sp in sc.Speakers)
            {
                string hex = CastUiHelper.DeterministicSpeakerHex(sp.CharId ?? sp.Id, sp.Name, _castColors);
                var voiceOpt = CastUiHelper.FindVoiceOption(allVoices, sp.VoiceId);

                var spG = new Grid { ColumnSpacing = 12, HorizontalAlignment = HorizontalAlignment.Stretch };
                spG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                spG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                spG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                spG.Children.Add(CastUiHelper.CreateAvatarCircle(string.IsNullOrEmpty(sp.Name) ? "?" : sp.Name[..1], hex, 28, false, dark));
                var meta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                meta.Children.Add(L10n.Skip(new TextBlock { Text = sp.Name, FontSize = 13.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) }));
                meta.Children.Add(L10n.Skip(new TextBlock { Text = CastUiHelper.CleanVoiceTitle(voiceOpt), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
                Grid.SetColumn(meta, 1);
                spG.Children.Add(meta);
                var chev = YYIcons.Make("chevron-right", 11, ThemeHelper.Brush(p.T3));
                chev.VerticalAlignment = VerticalAlignment.Center;
                Grid.SetColumn(chev, 2);
                spG.Children.Add(chev);

                var spBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Height = double.NaN,
                    MinHeight = 0,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    VerticalContentAlignment = VerticalAlignment.Stretch,
                    Padding = new Thickness(10, 10, 10, 10),
                    CornerRadius = new CornerRadius(12),
                    Content = spG,
                };
                string speakerIdCap = sp.Id;
                string speakerNameCap = sp.Name;
                string? curVoiceCap = sp.VoiceId;
                uint sceneIdxCap = sc.SceneIndex;
                spBtn.Click += async (_, _) =>
                {
                    if (XamlRoot is not { } xr) return;
                    await ReaderPaneView.ShowVoicePickerDialogAsync(
                        xr,
                        _library,
                        L10n.Tr($"为本段「{speakerNameCap}」选择声音", $"Voice for {speakerNameCap}"),
                        curVoiceCap,
                        pickedVoiceId =>
                        {
                            TheatreWorker.Shared.UpdateSceneSpeaker(_library, _bookId, _section, sceneIdxCap, speakerIdCap, pickedVoiceId);
                            TheatreWorker.Shared.RerenderScene(_library, _bookId, _section, sceneIdxCap, BookLanguage(), DefaultNarratorId(), CurrentEpisode?.Engine);
                        },
                        bookId: _bookId,
                        roleName: speakerNameCap,
                        languageFilter: DevicePrefs.VoiceLanguage(BookLanguage()));
                };
                list.Children.Add(spBtn);
            }
        }
        _mainBodyHost.Children.Add(MakeEditorialScrollViewer(list, new Thickness(28, 6, 28, 28)));
    }

    private void RenderProseBody(bool dark, YYPalette p, YYTintColors tc)
    {
        var green = CastUiHelper.SemanticGreen(dark);
        int? activeSent = TheatreWorker.Shared.ActiveSourceSentence
            ?? (CurrentScene?.Events.FirstOrDefault(e => e.Kind == TheatreEventKind.Dialogue)?.SourceSentence is uint ss ? (int)ss : null);
        var container = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Spacing = 12,
        };

        for (int i = 0; i < _proseSentences.Length; i++)
        {
            int idxCap = i;
            bool isCur = activeSent == i;
            bool inScene = CurrentScene is { } sc && i >= (int)sc.FirstSentence && i <= (int)sc.LastSentence;

            var rowG = new Grid { ColumnSpacing = 12 };
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2) });
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            rowG.Children.Add(new Border
            {
                Width = 2,
                CornerRadius = new CornerRadius(1),
                Background = ThemeHelper.Brush(inScene ? CastUiHelper.WithAlpha(green, 120) : CastUiHelper.WithAlpha(p.Line, 180)),
            });

            var txtHost = new Border
            {
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(8, 3, 8, 3),
                Background = ThemeHelper.Brush(isCur ? CastUiHelper.WithAlpha(green, dark ? (byte)40 : (byte)32) : Colors.Transparent),
                Child = L10n.Skip(new TextBlock
                {
                    Text = _proseSentences[i],
                    FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
                    FontSize = 15.5,
                    Foreground = ThemeHelper.Brush(p.T1),
                    TextWrapping = TextWrapping.Wrap,
                    LineHeight = 27,
                }),
            };
            Grid.SetColumn(txtHost, 1);
            rowG.Children.Add(txtHost);

            var sBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = double.NaN,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(2, 2, 2, 2),
                Content = rowG,
            };
            sBtn.Click += (_, _) => App.CurrentApp?.OpenBook(_bookId, section: _section, sentence: idxCap);
            container.Children.Add(sBtn);
        }

        _mainBodyHost.Children.Add(MakeEditorialScrollViewer(container, new Thickness(28, 10, 28, 32)));
    }

    // ── Dialogs: Retake, Scene Cues, M4B Export, Delete ──

    private async Task ShowRetakeDialogAsync(uint targetSceneIdx)
    {
        if (XamlRoot is not { } xr) return;
        var sc = CurrentScenes.FirstOrDefault(s => s.SceneIndex == targetSceneIdx) ?? CurrentScene;
        if (sc is null) return;

        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var green = CastUiHelper.SemanticGreen(dark);
        var engOpt = TheatreEngineOption.ForEngine(CurrentEpisode?.Engine ?? TheatreEngine.L2Sequential);
        bool showBgm = engOpt.SupportsBgm && !string.IsNullOrWhiteSpace(sc.BgmCue);
        bool dropBgm = false;

        ContentDialog? dlgRef = null;
        var root = new StackPanel { Spacing = 12, Padding = new Thickness(20, 16, 20, 18) };

        var headRow = new Grid { ColumnSpacing = 8 };
        headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var titleStack = new StackPanel { Spacing = 3 };
        var titleLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        titleLine.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr($"重做第 {targetSceneIdx + 1} 段", $"Retake Scene {targetSceneIdx + 1}"),
            FontSize = 16,
            FontWeight = FontWeights.Bold,
            Foreground = ThemeHelper.Brush(p.T1),
        }));
        titleLine.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(5),
            Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, dark ? (byte)36 : (byte)26)),
            Padding = new Thickness(6, 2, 6, 2),
            Child = new TextBlock { Text = L10n.T("保留原版"), FontSize = 10.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(green) },
        });
        titleStack.Children.Add(titleLine);
        titleStack.Children.Add(L10n.Skip(new TextBlock
        {
            Text = $"{sc.Title} · {L10n.T("完成前原版照常播放")}",
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
        }));
        headRow.Children.Add(titleStack);
        var closeBtn = YYChrome.MakeDialogCloseButton(() => dlgRef?.Hide(), dark, 28);
        Grid.SetColumn(closeBtn, 1);
        headRow.Children.Add(closeBtn);
        root.Children.Add(headRow);

        if (showBgm)
        {
            var bgmCardG = new Grid { ColumnSpacing = 10 };
            bgmCardG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            bgmCardG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var bgmSub = new TextBlock { Text = L10n.T("第 2 版保留当前配乐"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3) };
            var bgmStack = new StackPanel { Spacing = 2 };
            bgmStack.Children.Add(L10n.Skip(new TextBlock { Text = $"{L10n.T("本场配乐")} · {sc.BgmCue}", FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) }));
            bgmStack.Children.Add(bgmSub);
            bgmCardG.Children.Add(bgmStack);

            var bgmSw = new ToggleSwitch { IsOn = true, MinWidth = 0, OnContent = "", OffContent = "" };
            bgmSw.Toggled += (_, _) =>
            {
                dropBgm = !bgmSw.IsOn;
                bgmSub.Text = L10n.T(dropBgm ? "第 2 版将去掉配乐，仅保留人声与环境声" : "第 2 版保留当前配乐");
            };
            Grid.SetColumn(bgmSw, 1);
            bgmCardG.Children.Add(bgmSw);
            root.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(12, 10, 10, 10),
                Child = bgmCardG,
            });
        }

        var noteBox = new TextBox
        {
            PlaceholderText = L10n.T("补充调整说明，例如调整某位角色的语气或停顿节奏（可选）"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 84,
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 13.5,
        };
        root.Children.Add(noteBox);

        root.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.Tr($"当前服务：{L10n.T(engOpt.Name)} · 预计 1–2 分钟", $"Service: {L10n.T(engOpt.Name)} · ~1–2 min"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            HorizontalAlignment = HorizontalAlignment.Center,
        }));

        var submitInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        submitInner.Children.Add(YYIcons.Make("arrow-undo", 13, ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22))));
        submitInner.Children.Add(new TextBlock { Text = L10n.T("重新生成"), FontSize = 13.5, FontWeight = FontWeights.SemiBold });
        var submitBtn = CastUiHelper.CreateLiftedWhitePillButton(submitInner, 38, ambientSurface: false, dark: dark, stretch: true);
        submitBtn.Click += (_, _) =>
        {
            var parts = new List<string>();
            if (showBgm && dropBgm) parts.Add("去掉背景配乐，只保留人声与环境声");
            string trimmed = (noteBox.Text ?? "").Trim();
            if (!string.IsNullOrEmpty(trimmed)) parts.Add(trimmed);
            string finalNote = parts.Count == 0 ? "微调表演节奏与语气自然度" : string.Join("；", parts);
            TheatreWorker.Shared.RetakeScene(
                _library,
                _bookId,
                _section,
                targetSceneIdx,
                BookLanguage(),
                DefaultNarratorId(),
                finalNote);
            dlgRef?.Hide();
        };
        root.Children.Add(submitBtn);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 420, root, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    private async Task ShowSceneCuesDialogAsync(uint targetSceneIdx)
    {
        if (XamlRoot is not { } xr) return;
        var sc = CurrentScenes.FirstOrDefault(s => s.SceneIndex == targetSceneIdx);
        if (sc is null) return;

        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        ContentDialog? dlgRef = null;

        var root = new StackPanel { Spacing = 10, Padding = new Thickness(20, 16, 20, 18) };
        root.Children.Add(YYChrome.MakeDialogHeader(
            L10n.T("场景声场与配乐"),
            sc.Title,
            () => dlgRef?.Hide(),
            dark,
            titleSize: 15));

        var spaceBox = new TextBox { Header = L10n.T("声学空间"), Text = sc.AcousticSpace ?? "" };
        var ambBox = new TextBox { Header = L10n.T("环境声提示"), Text = sc.AmbienceCue ?? "" };
        var bgmBox = new TextBox { Header = L10n.T("背景配乐（留空表示无配乐）"), Text = sc.BgmCue ?? "" };
        root.Children.Add(spaceBox);
        root.Children.Add(ambBox);
        root.Children.Add(bgmBox);

        var btnRow = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 4, 0, 0) };
        btnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        btnRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.28, GridUnitType.Star) });

        var cancelBtn = CastUiHelper.CreateFrostedSecondaryPillButton(
            new TextBlock { Text = L10n.T("取消"), FontSize = 12.5 }, 34, false, dark, true);
        cancelBtn.Click += (_, _) => dlgRef?.Hide();
        btnRow.Children.Add(cancelBtn);

        var saveBtn = CastUiHelper.CreateLiftedWhitePillButton(
            new TextBlock { Text = L10n.T("保存并重渲本段"), FontSize = 12.5, FontWeight = FontWeights.SemiBold }, 34, false, dark, true);
        saveBtn.Click += (_, _) =>
        {
            string? bgm = string.IsNullOrWhiteSpace(bgmBox.Text) ? null : bgmBox.Text.Trim();
            TheatreWorker.Shared.UpdateSceneCues(
                _library,
                _bookId,
                _section,
                targetSceneIdx,
                (spaceBox.Text ?? "").Trim(),
                (ambBox.Text ?? "").Trim(),
                bgm);
            TheatreWorker.Shared.RerenderScene(
                _library,
                _bookId,
                _section,
                targetSceneIdx,
                BookLanguage(),
                DefaultNarratorId(),
                CurrentEpisode?.Engine);
            dlgRef?.Hide();
        };
        Grid.SetColumn(saveBtn, 1);
        btnRow.Children.Add(saveBtn);
        root.Children.Add(btnRow);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 420, root, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    private async Task ShowExportM4bDialogAsync()
    {
        if (XamlRoot is not { } xr) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var readyEps = _episodesBySection.Values.Where(e => e.Status == TheatreStatus.Ready).OrderBy(e => e.Section).ToArray();
        bool exportAll = false;
        bool exporting = false;
        string? errMsg = null;

        ContentDialog? dlgRef = null;
        var host = new StackPanel { Spacing = 12, Padding = new Thickness(20, 16, 20, 18) };

        void RebuildExport()
        {
            host.Children.Clear();
            host.Children.Add(YYChrome.MakeDialogHeader(
                L10n.T("导出 M4B"),
                $"{_detail.Summary.Title} · {(exportAll ? L10n.Tr($"共 {readyEps.Length} 章", $"{readyEps.Length} ch.") : SectionTitle(_section))}.m4b",
                () => { if (!exporting) dlgRef?.Hide(); },
                dark,
                titleSize: 15));

            var optCard = new StackPanel { Spacing = 0 };
            Button MakeOptRow(string title, string sub, bool selected, Action onPick)
            {
                var g = new Grid();
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var st = new StackPanel { Spacing = 2 };
                st.Children.Add(new TextBlock { Text = L10n.T(title), FontSize = 13, FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(p.T1) });
                st.Children.Add(L10n.Skip(new TextBlock { Text = sub, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3) }));
                g.Children.Add(st);
                if (selected)
                {
                    var chk = YYIcons.Make("checkmark", 13, ThemeHelper.Brush(p.T1));
                    chk.VerticalAlignment = VerticalAlignment.Center;
                    Grid.SetColumn(chk, 1);
                    g.Children.Add(chk);
                }
                var b = new Button
                {
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Height = double.NaN,
                    MinHeight = 0,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    VerticalContentAlignment = VerticalAlignment.Stretch,
                    Padding = new Thickness(12, 10, 12, 10),
                    Content = g,
                };
                b.Click += (_, _) => onPick();
                return b;
            }

            optCard.Children.Add(MakeOptRow("仅导出本章", $"{SectionTitle(_section)} · {L10n.Tr($"{CurrentScenes.Length} 段", $"{CurrentScenes.Length} scenes")}", !exportAll, () => { exportAll = false; RebuildExport(); }));
            if (readyEps.Length > 1)
            {
                optCard.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(12, 0, 12, 0) });
                optCard.Children.Add(MakeOptRow("已生成的全部章节", L10n.Tr($"共 {readyEps.Length} 章", $"{readyEps.Length} chapters"), exportAll, () => { exportAll = true; RebuildExport(); }));
            }
            host.Children.Add(new Border { CornerRadius = new CornerRadius(12), Background = ThemeHelper.Brush(p.Inset), Child = optCard });

            if (!string.IsNullOrEmpty(errMsg))
                host.Children.Add(L10n.Skip(new TextBlock { Text = errMsg, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.Danger), TextWrapping = TextWrapping.Wrap }));

            var expInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            if (exporting) expInner.Children.Add(new ProgressRing { IsActive = true, Width = 14, Height = 14, Foreground = ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22)) });
            else expInner.Children.Add(YYIcons.Make("share-up", 13, ThemeHelper.Brush(Color.FromArgb(255, 0x1C, 0x1E, 0x22))));
            expInner.Children.Add(new TextBlock { Text = L10n.T(exporting ? "正在导出" : "导出 M4B"), FontSize = 13.5, FontWeight = FontWeights.SemiBold });

            var goBtn = CastUiHelper.CreateLiftedWhitePillButton(expInner, 38, false, dark, true);
            goBtn.IsEnabled = !exporting;
            goBtn.Click += async (_, _) =>
            {
                string safe = ChapterAudioExporter.SanitizeFileName(_detail.Summary.Title, "drama");
                string? dest = await NativePickerHelper.PickSaveFileAsync(
                    _ownerWindow,
                    safe,
                    [("M4B Audiobook (*.m4b)", [".m4b"])],
                    PickerLocationId.DocumentsLibrary);
                if (string.IsNullOrWhiteSpace(dest)) return;

                exporting = true;
                errMsg = null;
                RebuildExport();
                try
                {
                    if (exportAll && readyEps.Length > 1)
                        await TheatreWorker.Shared.ExportBookM4bAsync(_library, _bookId, readyEps.Select(e => e.Section).ToArray(), dest);
                    else
                        await TheatreWorker.Shared.ExportM4bAsync(_library, _bookId, _section, dest);
                    dlgRef?.Hide();
                    _ownerWindow.ShowToast(L10n.T("已导出 M4B"));
                }
                catch (Exception ex)
                {
                    exporting = false;
                    errMsg = UserErrorFormatter.Format(ex, "导出 M4B 失败，请重试");
                    RebuildExport();
                }
            };
            host.Children.Add(goBtn);
        }

        RebuildExport();
        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 410, host, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    private async Task ConfirmDeleteEpisodeAsync()
    {
        if (XamlRoot is not { } xr) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        bool ok = await YYChrome.ShowConfirmAsync(
            xr,
            dark,
            L10n.T("删除本章声剧"),
            L10n.Tr($"删除「{SectionTitle(_section)}」的声剧分镜与本地音频文件？", $"Delete Audio Drama storyboard and local audio for \"{SectionTitle(_section)}\"?"),
            confirmText: L10n.T("删除"),
            cancelText: L10n.T("取消"),
            destructive: true,
            tint: _library.Prefs.Tint);
        if (!ok) return;
        TheatreWorker.Shared.DeleteEpisode(_library, _bookId, _section);
        ReloadEpisodes();
        RenderAll();
    }

    private async Task OpenStudioForMoreAsync()
    {
        if (XamlRoot is not { } xr) return;
        await TheatreStudioDialog.ShowAsync(
            xr,
            _ownerWindow,
            _library,
            _detail,
            _section,
            DefaultNarratorId(),
            onOpenCastPane: () => App.CurrentApp?.OpenBook(_bookId, section: _section),
            onOpenTheatreTab: (sec, scIdx) => FocusEpisode(sec, scIdx, autoPlay: true));
    }

    private void TogglePlayPauseInternal()
    {
        if (CurrentEpisode is not { } ep) return;
        TheatreWorker.Shared.TogglePlayPause(_library, ep, _detail.Summary.Title);
        if (IsAudioPlaying) App.CurrentApp?.SetActiveMiniPlayerSource(this);
    }

    private void StepScene(int delta)
    {
        if (CurrentEpisode is not { } ep) return;
        int pos = Array.FindIndex(CurrentScenes, s => s.SceneIndex == _activeSceneIdx);
        int nextPos = pos + delta;
        if (pos < 0 || nextPos < 0 || nextPos >= CurrentScenes.Length) return;
        var target = CurrentScenes[nextPos];
        if (TheatreWorker.PlayableRelPath(target) is null) return;
        _activeSceneIdx = target.SceneIndex;
        TheatreWorker.Shared.Play(_library, ep, target.SceneIndex, _detail.Summary.Title);
        App.CurrentApp?.SetActiveMiniPlayerSource(this);
        RenderAll();
    }

    private static string FormatClock(double seconds)
    {
        int s = Math.Max(0, (int)Math.Round(seconds));
        return $"{s / 60}:{s % 60:D2}";
    }

    // ── ITabContent & IMiniPlayerSource Implementation ──

    public void OnTabActivated() => RenderAll();
    public void OnTabDeactivated() { }
    public void OnAppearanceChanged() => RenderAll();
    public void OnReaderSettingsChanged() { }
    public void OnVoiceChanged() => RenderLeftSidebar();
    public void OnForeignPrefsChanged() { }
    public void OnSnapshotRestored() { ReloadEpisodes(); RenderAll(); }
    public void SetFullScreenChrome(bool isFullScreen) { }
    public void SetOwnerWindow(MainWindow owner) => _ownerWindow = owner;

    public bool HandleWindowKeyDown(VirtualKey key, bool ctrl, bool shift, bool alt)
    {
        if (ctrl || alt) return false;
        switch (key)
        {
            case VirtualKey.Space:
                TogglePlayPauseInternal();
                return true;
            case VirtualKey.Left:
                TheatreWorker.Shared.Seek(TheatreWorker.Shared.CurrentTime - 15);
                return true;
            case VirtualKey.Right:
                TheatreWorker.Shared.Seek(TheatreWorker.Shared.CurrentTime + 30);
                return true;
            default:
                return false;
        }
    }

    public bool HandleMouseBackForward(bool isBack) => false;
    public bool ContainsBookId(string bookId) => false;
    public SavedTabEntry? SerializeTabState() => new(_bookId, "theatre");
    public Task<bool> PrepareCloseAsync() => Task.FromResult(true);
    public async Task<bool> SaveCompositeScreenshotAsync(string path)
    {
        try
        {
            await QuoteShareDialog.SaveElementPngAsync(_rootGrid, path);
            return File.Exists(path);
        }
        catch { return false; }
    }

    void IMiniPlayerSource.TogglePlayPause() => TogglePlayPauseInternal();
    void IMiniPlayerSource.SkipPrevious() => StepScene(-1);
    void IMiniPlayerSource.SkipNext() => StepScene(1);
    void IMiniPlayerSource.CycleRate() => TheatreWorker.Shared.CyclePlaybackRate();
    void IMiniPlayerSource.SetRate(double rate) => TheatreWorker.Shared.SetPlaybackRate(rate);
    void IMiniPlayerSource.JumpToSource() => App.CurrentApp?.RestoreAndSelectTab(_ownerWindow, this);

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        TheatreWorker.Shared.Updated -= OnWorkerUpdated;
        TheatreWorker.Shared.PlaybackChanged -= OnPlaybackChanged;
        try { App.CurrentApp?.ClearActiveMiniPlayerSource(this); } catch { }
    }
}
