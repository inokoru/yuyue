using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Shell;

namespace Yuyue.UI.Audiobook;

/// <summary>
/// Unified Media Paper Reader integration for <see cref="AudiobookTabView"/>:
/// renders paired e-book aligned sentences OR live chapter transcription ("边听边转") inside
/// <see cref="MediaReaderWebViewHost"/> with seamless toggle to Listen-Only cover stage,
/// shared <c>Aa</c> typography/paper/audio-focus flyout, bilingual translation, inline search,
/// floating selection &amp; word lookup cards, audio-bound highlights, elastic <c>回声条</c>,
/// and transcript-grounded <c>问书伴</c>.
/// </summary>
public sealed partial class AudiobookTabView
{
    private MediaReaderWebViewHost? _mediaHost;
    private PaperChromeTheme? _paperChrome;
    private bool _listenOnly = true;
    private bool _hasInitializedMode;
    private List<AudiobookTranscriptLine> _displayedLines = [];
    private List<MediaReaderMark> _mediaMarks = [];

    private ReaderMessage? _activeSelection;
    private MediaReaderMark? _activeMark;
    private bool _searchShown;
    private string _searchQuery = "";
    private List<MediaReaderSearchHit> _searchHits = [];
    private int? _activeHitIndex;
    private TextBox? _searchInputBox;
    private TextBlock? _searchCounterTb;

    private bool _suppressPaperSlider;
    private bool _isScrubbingPaperSlider;
    private bool _paperScrubDirty;
    private double _paperScrubPendingValue;
    private int _lastSyncedChapter = -1;

    private void InitializeMediaReader()
    {
        PaperChapterSlider.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(PaperChapterSlider_PointerPressed), true);
        PaperChapterSlider.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(PaperChapterSlider_PointerReleasedOrLost), true);
        PaperChapterSlider.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler(PaperChapterSlider_PointerReleasedOrLost), true);
        PaperChapterSlider.AddHandler(UIElement.PointerCanceledEvent, new PointerEventHandler(PaperChapterSlider_PointerReleasedOrLost), true);

        _mediaHost = new MediaReaderWebViewHost(
            _library,
            topInset: 24.0,
            bottomInset: 68.0,
            audioFocus: _library.Prefs.AudiobookAudioFocus,
            cleanFillers: false,
            blindBlur: false);
        _mediaHost.SetHostWindowHidden(_ownerWindow.IsHostOccluded);

        _mediaHost.Ready += OnMediaReaderReady;
        _mediaHost.DetachStateChanged += OnMediaReaderDetachChanged;
        _mediaHost.SelectionChanged += OnMediaReaderSelectionChanged;
        _mediaHost.SentenceTapped += OnMediaReaderSentenceTapped;
        _mediaHost.SentenceDoubleTapped += OnMediaReaderSentenceDoubleTapped;
        _mediaHost.MarkTapped += OnMediaReaderMarkTapped;
        _mediaHost.WordTapped += OnMediaReaderWordTapped;
        _mediaHost.MarkRangeUpdated += OnMediaReaderMarkRangeUpdated;
        _mediaHost.KeyForwarded += OnMediaReaderKeyForwarded;
        _mediaHost.CtrlWheelZoom += OnMediaReaderCtrlWheelZoom;
        _mediaHost.TranslationStateChanged += OnMediaReaderTranslationStateChanged;
        _mediaHost.StatusNotice += msg => DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed && !string.IsNullOrWhiteSpace(msg))
                _ownerWindow.ShowToast(msg);
        });

        MediaWebViewContainer.Children.Add(_mediaHost.WebView);
        _library.AudiobookLiveTranscript.Changed += OnLiveTranscriptChanged;

        TypographyBtn.Flyout = MediaReaderUiHelper.BuildTypographyFlyout(
            _library,
            getAudioFocus: () => _library.Prefs.AudiobookAudioFocus,
            setAudioFocus: on =>
            {
                if (_library.Prefs.AudiobookAudioFocus == on) return;
                _library.Prefs.AudiobookAudioFocus = on;
                _library.SavePrefsDebounced();
                _mediaHost?.SetAudioFocus(on);
            },
            onSettingsChanged: () =>
            {
                if (_disposed) return;
                _ = _mediaHost?.SyncAppearanceAsync();
                ApplyAppearance();
            });

        BuildLiveTranscribeFlyout();
        BuildSleepMenuFor(PaperSleepBtn);
    }

    private void DisposeMediaReader()
    {
        try { _library.AudiobookLiveTranscript.Changed -= OnLiveTranscriptChanged; } catch { }
        if (_mediaHost is not null)
        {
            _mediaHost.Ready -= OnMediaReaderReady;
            _mediaHost.DetachStateChanged -= OnMediaReaderDetachChanged;
            _mediaHost.SelectionChanged -= OnMediaReaderSelectionChanged;
            _mediaHost.SentenceTapped -= OnMediaReaderSentenceTapped;
            _mediaHost.SentenceDoubleTapped -= OnMediaReaderSentenceDoubleTapped;
            _mediaHost.MarkTapped -= OnMediaReaderMarkTapped;
            _mediaHost.WordTapped -= OnMediaReaderWordTapped;
            _mediaHost.MarkRangeUpdated -= OnMediaReaderMarkRangeUpdated;
            _mediaHost.KeyForwarded -= OnMediaReaderKeyForwarded;
            _mediaHost.CtrlWheelZoom -= OnMediaReaderCtrlWheelZoom;
            _mediaHost.TranslationStateChanged -= OnMediaReaderTranslationStateChanged;
            _mediaHost.Dispose();
            _mediaHost = null;
        }
    }

    private bool HasPairedAlignedText => !string.IsNullOrEmpty(_heardBookId) && _captionAlignedRows.Length > 0;

    private List<AudiobookTranscriptLine> BuildPairedChapterLines(int chapterIdx)
    {
        var result = new List<AudiobookTranscriptLine>();
        if (!HasPairedAlignedText || _recording is null) return result;

        double chStartMs = 0.0;
        double chEndMs = _recording.Seconds * 1000.0;
        if (_recording.Chapters.Length > 0 && chapterIdx >= 0 && chapterIdx < _recording.Chapters.Length)
        {
            var ch = _recording.Chapters[chapterIdx];
            chStartMs = ch.Start * 1000.0;
            chEndMs = (ch.Start + Math.Max(0.1, ch.Seconds)) * 1000.0;
        }

        var sectionCache = new Dictionary<uint, string[]>();
        foreach (var row in _captionAlignedRows)
        {
            double midMs = (row.T0Ms + row.T1Ms) * 0.5;
            if (_recording.Chapters.Length > 1 && (midMs < chStartMs - 150.0 || midMs > chEndMs + 150.0))
                continue;
            if (!sectionCache.TryGetValue(row.Section, out var sents))
            {
                try { sents = _library.Core.Sentences(_heardBookId!, row.Section); }
                catch { sents = []; }
                sectionCache[row.Section] = sents;
            }
            int sIdx = (int)row.Sentence;
            if (sIdx < 0 || sIdx >= sents.Length) continue;
            string text = (sents[sIdx] ?? "").Trim();
            if (text.Length == 0) continue;
            double t0 = row.T0Ms / 1000.0;
            double t1 = Math.Max(t0 + 0.15, row.T1Ms / 1000.0);
            result.Add(new AudiobookTranscriptLine($"map-{row.Section}-{row.Sentence}", t0, t1, text));
        }
        return result;
    }

    private void RefreshChapterTranscriptAndDocument(bool allowInitialModeChoice = false)
    {
        if (_disposed || _recording is null) return;
        int chIdx = Math.Clamp(_currentChapterIdx, 0, Math.Max(0, _recording.Chapters.Length - 1));
        _lastSyncedChapter = chIdx;

        if (HasPairedAlignedText)
        {
            _displayedLines = BuildPairedChapterLines(chIdx);
        }
        else
        {
            _library.AudiobookLiveTranscript.LoadIfCached(_bookId, chIdx);
            _displayedLines = [.. _library.AudiobookLiveTranscript.GetLines(_bookId, chIdx)];
        }

        bool isLive = _library.AudiobookLiveTranscript.IsTranscribing(_bookId, chIdx);
        if (allowInitialModeChoice && !_hasInitializedMode)
        {
            _hasInitializedMode = true;
            _listenOnly = _displayedLines.Count == 0 && !isLive;
        }

        ReloadMediaMarks();
        SyncStageVisibilityAndBanners();

        if (!_listenOnly && _displayedLines.Count > 0 && _mediaHost is not null)
        {
            var mediaLines = MediaReaderHTMLBuilder.BuildAudiobookLines(_displayedLines);
            string kicker = _detail.Summary.Authors.Length > 0
                ? $"{_detail.Summary.Title} · {string.Join("、", _detail.Summary.Authors)}"
                : _detail.Summary.Title;
            var chap = _recording.Chapters.Length > 0 ? _recording.Chapters[chIdx] : null;
            string chTitle = !string.IsNullOrWhiteSpace(chap?.Title) ? chap!.Title! : L10n.T($"第 {chIdx + 1} 集");
            string? chNum = _recording.Chapters.Length > 1 ? $"{chIdx + 1:D2}" : null;
            string lang = string.IsNullOrWhiteSpace(_detail.Summary.Language) ? "zh-CN" : _detail.Summary.Language;

            var doc = new MediaReaderDocument(
                DocKey: $"ab-{_bookId}-ch{chIdx}-{(HasPairedAlignedText ? "map" : "asr")}",
                Kind: MediaReaderKind.Audiobook,
                Section: (uint)Math.Max(0, chIdx),
                Lang: lang,
                Kicker: kicker,
                Title: chTitle,
                Subtitle: "",
                IsSoloPodcast: false,
                Lines: mediaLines,
                ChapterNumber: chNum);

            double vw = LeftStageGrid.ActualWidth > 100 ? LeftStageGrid.ActualWidth : 760.0;
            _ = _mediaHost.SyncDocumentAsync(doc, vw);
            SyncMediaReaderPlayback(GetGlobalPositionSeconds());
            if (_searchShown && !string.IsNullOrWhiteSpace(_searchQuery))
                RecomputeMediaSearchHits();
        }
        else if (_mediaHost is not null)
        {
            _ = _mediaHost.SyncPlaybackAsync(null, 0, 0, false);
        }

        UpdatePaperChromeAndToolbar();
    }

    private void SyncStageVisibilityAndBanners()
    {
        if (_disposed) return;
        bool dark = EffectiveAudiobookDark();
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        int chIdx = Math.Max(0, _currentChapterIdx);
        bool isLive = _library.AudiobookLiveTranscript.IsTranscribing(_bookId, chIdx);
        string? status = _library.AudiobookLiveTranscript.GetStatus(_bookId, chIdx);
        double frac = _library.AudiobookLiveTranscript.GetFraction(_bookId, chIdx);
        string? err = _library.AudiobookLiveTranscript.GetError(_bookId, chIdx);
        bool hasLines = _displayedLines.Count > 0;

        PaperStageGrid.Visibility = _listenOnly ? Visibility.Collapsed : Visibility.Visible;
        CoverStageGrid.Visibility = _listenOnly ? Visibility.Visible : Visibility.Collapsed;
        MediaWebViewContainer.Visibility = !_listenOnly && hasLines ? Visibility.Visible : Visibility.Collapsed;
        PaperEmptyOverlay.Visibility = !_listenOnly && !hasLines ? Visibility.Visible : Visibility.Collapsed;

        // 1. Live streaming progress banner when lines are already visible and more chunks are transcribing
        if (!_listenOnly && hasLines && isLive)
        {
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            row.Children.Add(YYIcons.Make("wave", 13, ThemeHelper.Brush(tc.Accent)));
            var stTb = new TextBlock
            {
                Text = status ?? L10n.T("正在后台继续转写本章其余部分…"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
            Grid.SetColumn(stTb, 1);
            row.Children.Add(stTb);

            var cancelBtn = new Button
            {
                Content = L10n.T("取消"),
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(8, 0, 8, 0),
                CornerRadius = new CornerRadius(6),
                FontSize = 11,
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Foreground = ThemeHelper.Brush(p.T2),
                UseSystemFocusVisuals = false,
            };
            cancelBtn.Click += (_, _) => _library.AudiobookLiveTranscript.CancelChapter(_bookId, chIdx);
            Grid.SetColumn(cancelBtn, 2);
            row.Children.Add(cancelBtn);

            LiveBannerHost.Content = new Border
            {
                Padding = new Thickness(16, 6, 16, 6),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0, 0, 0, 1),
                Child = row,
            };
            LiveBannerHost.Visibility = Visibility.Visible;
        }
        else
        {
            LiveBannerHost.Content = null;
            LiveBannerHost.Visibility = Visibility.Collapsed;
        }

        // 2. Paper empty / initial-transcribing card
        if (!_listenOnly && !hasLines)
        {
            PaperEmptyStack.Children.Clear();
            PaperEmptyStack.Children.Add(YYIcons.Make("wave", 28, ThemeHelper.Brush(isLive ? tc.Accent : p.T3)));
            PaperEmptyStack.Children.Add(new TextBlock
            {
                Text = isLive
                    ? (status ?? L10n.T("正在识别首屏文字…"))
                    : L10n.T("这一集还没有可跟读的文稿"),
                FontSize = 14.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });
            PaperEmptyStack.Children.Add(new TextBlock
            {
                Text = !string.IsNullOrWhiteSpace(err)
                    ? err
                    : (isLive
                        ? L10n.T("优先识别当前位置附近 25 秒，文字片刻即出，随后自动续转全章。")
                        : L10n.T("点击下方「边听边转」在本机实时生成逐字文稿，或在右侧配对电子书同步阅读。")),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(!string.IsNullOrWhiteSpace(err) ? p.Danger : p.T2),
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });

            if (isLive)
            {
                PaperEmptyStack.Children.Add(new ProgressBar
                {
                    Width = 240,
                    Minimum = 0,
                    Maximum = 1,
                    Value = Math.Clamp(frac, 0.02, 1.0),
                    IsIndeterminate = frac <= 0.03,
                });
                var stopBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = L10n.T("取消转写"),
                    HorizontalAlignment = HorizontalAlignment.Center,
                };
                stopBtn.Click += (_, _) => _library.AudiobookLiveTranscript.CancelChapter(_bookId, chIdx);
                PaperEmptyStack.Children.Add(stopBtn);
            }
            else
            {
                var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center };
                var startBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                    Content = L10n.T("开始边听边转"),
                };
                startBtn.Click += (_, _) => StartLiveTranscriptForCurrentChapter(forceRestart: false);
                btnRow.Children.Add(startBtn);

                var langBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = $"{L10n.T("语言")}：{_library.AudiobookLiveTranscript.GetTranscriptLanguageLabel(_bookId)}",
                    Flyout = BuildLanguagePickerFlyout(),
                };
                btnRow.Children.Add(langBtn);
                PaperEmptyStack.Children.Add(btnRow);
            }
        }

        // 3. Cover stage quick prompt pill when in Listen-Only mode
        if (_listenOnly && !HasPairedAlignedText)
        {
            var promptBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(12, 0, 12, 0),
                FontSize = 12,
                Content = hasLines
                    ? L10n.T("切到纸页跟读")
                    : (isLive ? (status ?? L10n.T("边听边转中…")) : L10n.T("边听边转 · 纸页跟读")),
            };
            promptBtn.Click += (_, _) =>
            {
                _listenOnly = false;
                if (!hasLines && !isLive)
                    StartLiveTranscriptForCurrentChapter(forceRestart: false);
                else
                    RefreshChapterTranscriptAndDocument();
            };
            CoverLivePromptHost.Content = promptBtn;
            CoverLivePromptHost.Visibility = Visibility.Visible;
        }
        else if (_listenOnly && HasPairedAlignedText)
        {
            var paperBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(12, 0, 12, 0),
                FontSize = 12,
                Content = L10n.T("切到纸页跟读"),
            };
            paperBtn.Click += (_, _) =>
            {
                _listenOnly = false;
                RefreshChapterTranscriptAndDocument();
            };
            CoverLivePromptHost.Content = paperBtn;
            CoverLivePromptHost.Visibility = Visibility.Visible;
        }
        else
        {
            CoverLivePromptHost.Content = null;
            CoverLivePromptHost.Visibility = Visibility.Collapsed;
        }
    }

    private void StartLiveTranscriptForCurrentChapter(bool forceRestart)
    {
        if (_disposed || _recording is null) return;
        int chIdx = Math.Clamp(_currentChapterIdx, 0, Math.Max(0, _recording.Chapters.Length - 1));
        double globalSec = GetGlobalPositionSeconds();
        double chStart = GetChapterStartSeconds(chIdx);
        double anchorInChapter = Math.Max(0.0, globalSec - chStart);
        _listenOnly = false;
        _library.AudiobookLiveTranscript.StartChapter(_bookId, chIdx, anchorInChapter, forceRestart);
        RefreshChapterTranscriptAndDocument();
    }

    private void BuildLiveTranscribeFlyout()
    {
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            int chIdx = Math.Max(0, _currentChapterIdx);
            bool running = _library.AudiobookLiveTranscript.IsTranscribing(_bookId, chIdx);

            if (running)
            {
                var cancelMi = new MenuFlyoutItem { Text = L10n.T("取消本章边听边转") };
                cancelMi.Click += (_, _) => _library.AudiobookLiveTranscript.CancelChapter(_bookId, chIdx);
                menu.Items.Add(cancelMi);
            }
            else
            {
                var startMi = new MenuFlyoutItem
                {
                    Text = _displayedLines.Count > 0 ? L10n.T("重新转写本章文稿") : L10n.T("开始边听边转（本章）"),
                };
                startMi.Click += (_, _) => StartLiveTranscriptForCurrentChapter(forceRestart: _displayedLines.Count > 0);
                menu.Items.Add(startMi);
            }

            menu.Items.Add(new MenuFlyoutSeparator());
            var langSub = new MenuFlyoutSubItem
            {
                Text = $"{L10n.T("识别语言")}：{_library.AudiobookLiveTranscript.GetTranscriptLanguageLabel(_bookId)}",
            };
            string currentCode = _library.AudiobookLiveTranscript.GetTranscriptLanguage(_bookId);
            foreach (var opt in AudiobookLiveTranscriptService.LanguageOptions)
            {
                string codeCap = opt.Code;
                bool sel = string.Equals(currentCode, codeCap, StringComparison.OrdinalIgnoreCase);
                var li = new ToggleMenuFlyoutItem { Text = opt.Label, IsChecked = sel };
                li.Click += (_, _) =>
                {
                    _library.AudiobookLiveTranscript.SetTranscriptLanguage(_bookId, codeCap);
                    if (_displayedLines.Count > 0 && !HasPairedAlignedText)
                        StartLiveTranscriptForCurrentChapter(forceRestart: true);
                    else
                        SyncStageVisibilityAndBanners();
                };
                langSub.Items.Add(li);
            }
            menu.Items.Add(langSub);
        };
        LiveTranscribeBtn.Flyout = menu;
    }

    private MenuFlyout BuildLanguagePickerFlyout()
    {
        var menu = new MenuFlyout();
        string currentCode = _library.AudiobookLiveTranscript.GetTranscriptLanguage(_bookId);
        foreach (var opt in AudiobookLiveTranscriptService.LanguageOptions)
        {
            string codeCap = opt.Code;
            var li = new ToggleMenuFlyoutItem
            {
                Text = opt.Label,
                IsChecked = string.Equals(currentCode, codeCap, StringComparison.OrdinalIgnoreCase),
            };
            li.Click += (_, _) =>
            {
                _library.AudiobookLiveTranscript.SetTranscriptLanguage(_bookId, codeCap);
                SyncStageVisibilityAndBanners();
            };
            menu.Items.Add(li);
        }
        return menu;
    }

    private void OnLiveTranscriptChanged(string bookId, int chapter)
    {
        if (_disposed || !string.Equals(bookId, _bookId, StringComparison.Ordinal)) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (chapter == _currentChapterIdx)
                RefreshChapterTranscriptAndDocument();
        });
    }

    private int? FindActiveLineIndex(double globalSec)
    {
        if (_displayedLines.Count == 0) return null;
        for (int i = 0; i < _displayedLines.Count; i++)
        {
            var l = _displayedLines[i];
            if (globalSec >= l.StartSec - 0.08 && globalSec <= l.EndSec + 0.12)
                return i;
        }
        for (int i = _displayedLines.Count - 1; i >= 0; i--)
        {
            if (globalSec >= _displayedLines[i].StartSec)
                return i;
        }
        return 0;
    }

    private void SyncMediaReaderPlayback(double globalSec)
    {
        if (_disposed || _mediaHost is null || _listenOnly) return;
        if (_displayedLines.Count == 0)
        {
            _ = _mediaHost.SyncPlaybackAsync(null, 0, 0, false);
            return;
        }
        int? idx = FindActiveLineIndex(globalSec);
        double elapsedMs = 0.0;
        double durationMs = 1500.0;
        if (idx is int i && i >= 0 && i < _displayedLines.Count)
        {
            var line = _displayedLines[i];
            double effRate = Math.Max(0.5, _rate);
            durationMs = Math.Max(800.0, (line.EndSec - line.StartSec) * 1000.0 / effRate);
            elapsedMs = Math.Max(0.0, (globalSec - line.StartSec) * 1000.0 / effRate);
        }
        _ = _mediaHost.SyncPlaybackAsync(idx, elapsedMs, durationMs, _playing);
        if (_mediaHost.IsUserDetached)
            UpdateReturnToVoicePill();
    }

    private void UpdatePaperTransportUI(double chapElapsed, double chapDur)
    {
        if (_disposed) return;
        string durText = FormatClock(chapDur);
        if (PaperDurationText.Text != durText) PaperDurationText.Text = durText;
        if (!_isScrubbingPaperSlider)
        {
            string elText = FormatClock(chapElapsed);
            if (PaperElapsedText.Text != elText) PaperElapsedText.Text = elText;
            _suppressPaperSlider = true;
            if (Math.Abs(PaperChapterSlider.Maximum - chapDur) > 0.05) PaperChapterSlider.Maximum = chapDur;
            if (Math.Abs(PaperChapterSlider.Value - chapElapsed) > 0.05) PaperChapterSlider.Value = chapElapsed;
            _suppressPaperSlider = false;
        }
    }

    private bool EffectiveAudiobookDark() =>
        (!_listenOnly && _paperChrome is not null)
            ? _paperChrome.IsDark
            : ThemeHelper.IsDark(_library.Prefs.ToElementTheme());

    private void UpdatePaperChromeAndToolbar()
    {
        if (_disposed) return;
        var prevChrome = _paperChrome;
        _paperChrome = !_listenOnly ? MediaReaderUiHelper.ComputePaperChrome(_library) : null;

        bool dark = EffectiveAudiobookDark();
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        if (_paperChrome is { } chrome)
        {
            RootGrid.RequestedTheme = chrome.IsDark ? ElementTheme.Dark : ElementTheme.Light;
            ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, chrome.IsDark, _library.Prefs.Tint);
            RootGrid.Background = ThemeHelper.Brush(chrome.PaperBg);
            TopBarGrid.BorderBrush = ThemeHelper.Brush(chrome.Line);
            PaperTransportBar.Background = ThemeHelper.Brush(chrome.TabStripBg);
            PaperTransportBar.BorderBrush = ThemeHelper.Brush(chrome.Line);
            StatusBarBorder.Background = ThemeHelper.Brush(chrome.PaperBg);
            StatusBarBorder.BorderBrush = ThemeHelper.Brush(chrome.Line);
            RightPaneGrid.BorderBrush = ThemeHelper.Brush(chrome.Line);
        }
        else
        {
            RootGrid.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
            ThemeHelper.ApplyControlThemeResources(RootGrid.Resources, dark, _library.Prefs.Tint);
            RootGrid.Background = ThemeHelper.Brush(p.Bg);
            TopBarGrid.BorderBrush = ThemeHelper.Brush(p.Line);
            StatusBarBorder.Background = ThemeHelper.Brush(p.Card);
            StatusBarBorder.BorderBrush = ThemeHelper.Brush(p.Line);
            RightPaneGrid.BorderBrush = ThemeHelper.Brush(p.Line);
        }

        var fg1 = ThemeHelper.Brush(_paperChrome?.Ink1 ?? p.T1);
        var fg2 = ThemeHelper.Brush(_paperChrome?.Ink2 ?? p.T2);
        var accent = ThemeHelper.Brush(tc.Accent);

        ModeToggleBtn.Content = _listenOnly ? L10n.T("纸页") : L10n.T("只听");
        int chIdx = Math.Max(0, _currentChapterIdx);
        bool liveRunning = _library.AudiobookLiveTranscript.IsTranscribing(_bookId, chIdx);
        if (HasPairedAlignedText)
        {
            LiveTranscribeBtn.Visibility = Visibility.Collapsed;
        }
        else
        {
            LiveTranscribeBtn.Visibility = Visibility.Visible;
            if (liveRunning)
            {
                int pct = Math.Clamp((int)Math.Round(_library.AudiobookLiveTranscript.GetFraction(_bookId, chIdx) * 100.0), 1, 99);
                LiveTranscribeBtn.Content = L10n.Tr($"转写 {pct}%", $"ASR {pct}%");
            }
            else
            {
                LiveTranscribeBtn.Content = L10n.T("边听边转");
            }
        }

        bool paperToolsVisible = !_listenOnly;
        SearchBtn.Visibility = paperToolsVisible ? Visibility.Visible : Visibility.Collapsed;
        TypographyBtn.Visibility = paperToolsVisible ? Visibility.Visible : Visibility.Collapsed;
        TranslateBtn.Visibility = paperToolsVisible ? Visibility.Visible : Visibility.Collapsed;
        CompanionBtn.Visibility = paperToolsVisible ? Visibility.Visible : Visibility.Collapsed;

        SearchBtn.Content = YYIcons.Make("search", 14, _searchShown ? accent : fg2);
        TypographyBtn.Foreground = fg2;
        bool trOn = _mediaHost?.IsBilingualActive == true || _mediaHost?.IsTranslating == true;
        TranslateBtn.Foreground = trOn ? accent : fg2;
        TranslateBtn.Background = trOn ? ThemeHelper.Brush(tc.Soft) : new SolidColorBrush(Colors.Transparent);

        var compSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        compSp.Children.Add(YYIcons.Make("sparkle", 13, fg2));
        compSp.Children.Add(new TextBlock { Text = L10n.T("问书伴"), FontSize = 11.5, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center });
        CompanionBtn.Content = compSp;

        PaperRewindBtn.Content = YYIcons.Make("goback-15", 15, fg1);
        PaperForwardBtn.Content = YYIcons.Make("goforward-30", 15, fg1);
        PaperSleepBtn.Content = YYIcons.Make("moon", 14, ThemeHelper.Brush(_sleepDeadlineUtc is not null ? tc.Accent : p.T2));
        PaperRateBtn.Content = $"{_rate:0.##}×";
        PaperPlayPauseBtn.Background = ThemeHelper.Brush(tc.Fill);
        PaperPlayPauseBtn.Content = YYIcons.Make(_playing ? "pause" : "play", 14, ThemeHelper.Brush(Colors.White), filled: true);

        if (prevChrome != _paperChrome)
            TabMetaChanged?.Invoke();
    }

    private void ReloadMediaMarks()
    {
        uint chapterSec = (uint)Math.Max(0, _currentChapterIdx);
        var list = new List<MediaReaderMark>();
        try
        {
            var rawMarks = _library.GetMarks(_bookId);
            foreach (var m in rawMarks)
            {
                AudiobookTranscriptLine? line = m.Section == chapterSec && (int)m.Start.Sentence < _displayedLines.Count
                    ? _displayedLines[(int)m.Start.Sentence]
                    : null;
                list.Add(new MediaReaderMark(
                    Id: m.Id,
                    Section: m.Section,
                    Start: m.Start,
                    End: m.End,
                    Text: m.Text,
                    Style: m.Style,
                    Note: m.Note,
                    StartSec: line?.StartSec,
                    EndSec: line?.EndSec,
                    CreatedAt: m.At));
            }
        }
        catch { }

        _mediaMarks = list;
        var chapterMarks = list.Where(m => m.Section == chapterSec).ToList();
        _ = _mediaHost?.SyncMarksAsync(chapterMarks);
    }

    private void DismissMediaCards()
    {
        _activeSelection = null;
        _activeMark = null;
        SelectionBarHost.Content = null;
        SelectionBarHost.Visibility = Visibility.Collapsed;
        WordCardHost.Content = null;
        WordCardHost.Visibility = Visibility.Collapsed;
        _ = _mediaHost?.ClearSelectionAsync();
        _ = _mediaHost?.SetActiveMarkAsync(null);
    }

    private string CurrentTranscriptWindow()
    {
        if (_displayedLines.Count == 0) return _detail.Summary.Title;
        int idx = FindActiveLineIndex(GetGlobalPositionSeconds()) ?? 0;
        int lo = Math.Max(0, idx - 5);
        int hi = Math.Min(_displayedLines.Count - 1, idx + 5);
        return string.Join("\n", _displayedLines.GetRange(lo, hi - lo + 1).Select(l => l.Text));
    }

    // ---------- MediaReaderWebViewHost Event Handlers ----------

    private void OnMediaReaderReady()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            ReloadMediaMarks();
            SyncMediaReaderPlayback(GetGlobalPositionSeconds());
        });
    }

    private void OnMediaReaderDetachChanged()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) UpdateReturnToVoicePill();
        });
    }

    private void UpdateReturnToVoicePill()
    {
        if (_disposed || _mediaHost is null || _listenOnly || !_mediaHost.IsUserDetached)
        {
            ReturnToVoiceHost.Content = null;
            ReturnToVoiceHost.Visibility = Visibility.Collapsed;
            return;
        }
        int? idx = _mediaHost.ActiveIndex ?? FindActiveLineIndex(GetGlobalPositionSeconds());
        AudiobookTranscriptLine? line = idx is int i && i >= 0 && i < _displayedLines.Count ? _displayedLines[i] : null;
        string clock = line is not null ? MediaReaderHTMLBuilder.FormatClock(line.StartSec) : FormatClock(GetGlobalPositionSeconds());
        string snippet = line?.Text ?? "";
        bool dark = EffectiveAudiobookDark();
        var pill = MediaReaderUiHelper.BuildReturnToVoicePill(
            _mediaHost.DetachDirection,
            clock,
            snippet,
            _playing,
            dark,
            _library.Prefs.Tint,
            onReturn: () => _ = _mediaHost.ReturnToVoiceAsync());
        ThemeHelper.ApplyElevation(pill, PaperStageGrid, 14f);
        ReturnToVoiceHost.Content = pill;
        ReturnToVoiceHost.Visibility = Visibility.Visible;
    }

    private void OnMediaReaderSelectionChanged(ReaderMessage msg)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            string text = (msg.Text ?? "").Trim();
            if (msg.Start is null || msg.End is null || text.Length == 0)
            {
                _activeSelection = null;
                if (_activeMark is null)
                {
                    SelectionBarHost.Content = null;
                    SelectionBarHost.Visibility = Visibility.Collapsed;
                }
                return;
            }

            _activeSelection = msg;
            _activeMark = null;
            WordCardHost.Content = null;
            WordCardHost.Visibility = Visibility.Collapsed;

            bool dark = EffectiveAudiobookDark();
            var bar = MediaReaderUiHelper.BuildSelectionActionBar(
                dark,
                _library.Prefs.Tint,
                onListenFromHere: () =>
                {
                    if (_activeSelection?.Start is { } st && st.S >= 0 && st.S < _displayedLines.Count)
                        SeekGlobalSeconds(_displayedLines[st.S].StartSec, autoPlay: true);
                    DismissMediaCards();
                },
                onHighlight: style => SaveSelectionMark(style, note: null),
                onWriteThought: () => _ = SaveSelectionWithThoughtAsync(),
                onLookUpWord: () =>
                {
                    if (_activeSelection is null) return;
                    string ctx = _activeSelection.Start is { } st && st.S >= 0 && st.S < _displayedLines.Count
                        ? _displayedLines[st.S].Text
                        : text;
                    uint sIdx = (uint)Math.Max(0, _activeSelection.Start?.S ?? 0);
                    ShowWordLookupCard(text, ctx, sIdx);
                },
                onTranslate: () =>
                {
                    string q = text;
                    DismissMediaCards();
                    if (RootGrid.XamlRoot is { } xr)
                    {
                        _ = TranslateUI.ShowMultiTranslateDialogAsync(
                            xr, _library, q, _detail.Summary.Language, _bookId,
                            (uint)Math.Max(0, _currentChapterIdx), dark,
                            showFeedback: m => _ownerWindow.ShowToast(m));
                    }
                },
                onAskCompanion: () =>
                {
                    string q = text;
                    DismissMediaCards();
                    _ = OpenCompanionDialogAsync(q);
                },
                onCopy: () =>
                {
                    MediaReaderUiHelper.CopyToClipboard(text);
                    DismissMediaCards();
                    _ownerWindow.ShowToast("已复制所选文字");
                },
                onDismiss: DismissMediaCards);

            ThemeHelper.ApplyElevation(bar, PaperStageGrid, 16f);
            SelectionBarHost.Content = bar;
            SelectionBarHost.Visibility = Visibility.Visible;
        });
    }

    private void SaveSelectionMark(MarkStyle style, string? note)
    {
        if (_activeSelection?.Start is not { } st || _activeSelection.End is not { } en) return;
        string text = (_activeSelection.Text ?? "").Trim();
        if (text.Length == 0) return;

        try
        {
            _library.AddMark(
                _bookId,
                (uint)Math.Max(0, _currentChapterIdx),
                new TextPoint((uint)Math.Max(0, st.S), (uint)Math.Max(0, st.O)),
                new TextPoint((uint)Math.Max(0, en.S), (uint)Math.Max(0, en.O)),
                text,
                style,
                string.IsNullOrWhiteSpace(note) ? null : note.Trim());
            ReloadMediaMarks();
            if (_rightTab == "bookmarks") RenderRightPane();
            _ownerWindow.ShowToast("已划线并绑定原声");
        }
        catch { }
        DismissMediaCards();
    }

    private async Task SaveSelectionWithThoughtAsync()
    {
        if (_activeSelection?.Start is not { } st || _activeSelection.End is not { } en || RootGrid.XamlRoot is not { } xr)
            return;
        string text = (_activeSelection.Text ?? "").Trim();
        if (text.Length == 0) return;
        bool dark = EffectiveAudiobookDark();
        var captured = _activeSelection;
        DismissMediaCards();

        var res = await FluentNoteUI.ShowThoughtEditorDialogAsync(
            xr, dark, _library.Prefs.Tint, text, null, MarkStyle.Yellow,
            subtitle: ChapterTitleText.Text, allowStyleSwitch: true);
        if (!res.Saved || _disposed) return;

        try
        {
            _library.AddMark(
                _bookId,
                (uint)Math.Max(0, _currentChapterIdx),
                new TextPoint((uint)Math.Max(0, captured.Start!.S), (uint)Math.Max(0, captured.Start.O)),
                new TextPoint((uint)Math.Max(0, captured.End!.S), (uint)Math.Max(0, captured.End.O)),
                text,
                res.Style,
                string.IsNullOrWhiteSpace(res.Note) ? null : res.Note.Trim());
            ReloadMediaMarks();
            if (_rightTab == "bookmarks") RenderRightPane();
            _ownerWindow.ShowToast("已保存书摘与想法");
        }
        catch { }
    }

    private void OnMediaReaderSentenceTapped(int sentenceIndex)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            DismissMediaCards();
            if (sentenceIndex >= 0 && sentenceIndex < _displayedLines.Count)
            {
                SeekGlobalSeconds(_displayedLines[sentenceIndex].StartSec, autoPlay: true);
            }
        });
    }

    private void OnMediaReaderSentenceDoubleTapped(int sentenceIndex, double? x, double? y)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || sentenceIndex < 0 || sentenceIndex >= _displayedLines.Count) return;
            if (RootGrid.XamlRoot is not { } xr) return;
            _ = TranslateUI.ShowMultiTranslateDialogAsync(
                xr,
                _library,
                _displayedLines[sentenceIndex].Text,
                _detail.Summary.Language,
                _bookId,
                (uint)Math.Max(0, _currentChapterIdx),
                EffectiveAudiobookDark(),
                showFeedback: m => _ownerWindow.ShowToast(m));
        });
    }

    private void OnMediaReaderMarkTapped(string markId, double x, double y)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            var hit = _mediaMarks.FirstOrDefault(m => string.Equals(m.Id, markId, StringComparison.Ordinal));
            if (hit is null) return;
            _activeMark = hit;
            _activeSelection = null;
            WordCardHost.Content = null;
            WordCardHost.Visibility = Visibility.Collapsed;

            bool dark = EffectiveAudiobookDark();
            var bar = MediaReaderUiHelper.BuildMarkEditBar(
                hit,
                dark,
                _library.Prefs.Tint,
                onChangeStyle: style =>
                {
                    try { _library.SetMarkStyle(_bookId, hit.Id, style); } catch { }
                    ReloadMediaMarks();
                    if (_rightTab == "bookmarks") RenderRightPane();
                    DismissMediaCards();
                },
                onEditNote: () => _ = EditExistingMarkNoteAsync(hit),
                onAskCompanion: () =>
                {
                    string q = hit.Text;
                    DismissMediaCards();
                    _ = OpenCompanionDialogAsync(q);
                },
                onCopy: () =>
                {
                    string outText = string.IsNullOrWhiteSpace(hit.Note) ? hit.Text : $"{hit.Text}\n\n{hit.Note}";
                    MediaReaderUiHelper.CopyToClipboard(outText);
                    DismissMediaCards();
                    _ownerWindow.ShowToast("已复制原文与想法");
                },
                onDelete: () =>
                {
                    try { _library.DeleteMark(_bookId, hit.Id); } catch { }
                    ReloadMediaMarks();
                    if (_rightTab == "bookmarks") RenderRightPane();
                    DismissMediaCards();
                    _ownerWindow.ShowToast("已删除划线");
                },
                onDismiss: DismissMediaCards);

            ThemeHelper.ApplyElevation(bar, PaperStageGrid, 16f);
            SelectionBarHost.Content = bar;
            SelectionBarHost.Visibility = Visibility.Visible;
        });
    }

    private async Task EditExistingMarkNoteAsync(MediaReaderMark mark)
    {
        if (RootGrid.XamlRoot is not { } xr) return;
        bool dark = EffectiveAudiobookDark();
        DismissMediaCards();

        var res = await FluentNoteUI.ShowThoughtEditorDialogAsync(
            xr, dark, _library.Prefs.Tint, mark.Text, mark.Note, mark.Style,
            subtitle: ChapterTitleText.Text, allowStyleSwitch: true);
        if (!res.Saved || _disposed) return;

        try
        {
            if (res.Style != mark.Style) _library.SetMarkStyle(_bookId, mark.Id, res.Style);
            _library.SetMarkNote(_bookId, mark.Id, string.IsNullOrWhiteSpace(res.Note) ? null : res.Note.Trim());
            ReloadMediaMarks();
            if (_rightTab == "bookmarks") RenderRightPane();
            _ownerWindow.ShowToast("已更新想法");
        }
        catch { }
    }

    private void OnMediaReaderWordTapped(ReaderWord word)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || string.IsNullOrWhiteSpace(word.Text)) return;
            ShowWordLookupCard(word.Text, word.Sentence, (uint)Math.Max(0, word.Start.S));
        });
    }

    private void ShowWordLookupCard(string word, string context, uint sentence)
    {
        _activeSelection = null;
        _activeMark = null;
        SelectionBarHost.Content = null;
        SelectionBarHost.Visibility = Visibility.Collapsed;

        bool dark = EffectiveAudiobookDark();
        var card = MediaReaderUiHelper.BuildWordLookupCard(
            _library,
            word,
            context,
            _bookId,
            (uint)Math.Max(0, _currentChapterIdx),
            sentence,
            dark,
            onVocabChanged: () => _ = _mediaHost?.SyncVocabAsync(),
            onClose: () =>
            {
                WordCardHost.Content = null;
                WordCardHost.Visibility = Visibility.Collapsed;
            });
        ThemeHelper.ApplyElevation(card, PaperStageGrid, 18f);
        WordCardHost.Content = card;
        WordCardHost.Visibility = Visibility.Visible;
    }

    private void OnMediaReaderMarkRangeUpdated(ReaderMessage msg)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || string.IsNullOrEmpty(msg.Id) || msg.Start is null || msg.End is null || string.IsNullOrEmpty(msg.Text))
                return;
            try
            {
                _library.SetMarkRange(
                    _bookId,
                    msg.Id,
                    new TextPoint((uint)Math.Max(0, msg.Start.S), (uint)Math.Max(0, msg.Start.O)),
                    new TextPoint((uint)Math.Max(0, msg.End.S), (uint)Math.Max(0, msg.End.O)),
                    msg.Text);
                ReloadMediaMarks();
                if (_rightTab == "bookmarks") RenderRightPane();
            }
            catch { }
        });
    }

    private void OnMediaReaderKeyForwarded(ReaderMessage msg)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            bool ctrl = msg.Ctrl == true;
            string k = msg.Key ?? "";
            if (ctrl && (k is "f" or "F"))
            {
                OpenMediaSearch();
                return;
            }
            if (!ctrl && k == "Escape")
            {
                if (SelectionBarHost.Visibility == Visibility.Visible || WordCardHost.Visibility == Visibility.Visible)
                {
                    DismissMediaCards();
                    return;
                }
                if (_searchShown)
                {
                    CloseMediaSearch();
                    return;
                }
            }
            if (!ctrl && (k == " " || msg.Code == "Space"))
            {
                TogglePlayPause();
                return;
            }
            if (!ctrl && k == "ArrowLeft")
            {
                SeekGlobalSeconds(GetGlobalPositionSeconds() - 15.0, _playing || _pendingAutoPlay);
                return;
            }
            if (!ctrl && k == "ArrowRight")
            {
                SeekGlobalSeconds(GetGlobalPositionSeconds() + 30.0, _playing || _pendingAutoPlay);
                return;
            }
            if (!ctrl && k is "1" or "2" or "3" or "4" && _activeSelection is not null)
            {
                MarkStyle[] styles = [MarkStyle.Yellow, MarkStyle.Blue, MarkStyle.Pink, MarkStyle.Wave];
                int idx = k[0] - '1';
                if (idx >= 0 && idx < styles.Length)
                    SaveSelectionMark(styles[idx], null);
            }
        });
    }

    private void OnMediaReaderCtrlWheelZoom(double deltaY)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            var cur = _library.GetReaderSettings();
            double step = deltaY < 0 ? 1.0 : -1.0;
            double next = Math.Clamp(cur.FontSize + step, 14.0, 32.0);
            if (Math.Abs(next - cur.FontSize) >= 0.5)
            {
                _library.SaveReaderSettings(cur with { FontSize = next });
                App.CurrentApp.BroadcastReaderSettingsChanged();
                _ = _mediaHost?.SyncAppearanceAsync();
            }
        });
    }

    private void OnMediaReaderTranslationStateChanged()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) UpdatePaperChromeAndToolbar();
        });
    }

    // ---------- Inline Search (`Ctrl+F`) ----------

    private void OpenMediaSearch()
    {
        if (_disposed || _listenOnly) return;
        _searchShown = true;
        if (SearchBarHost.Content is null)
        {
            var (bar, box, counter) = MediaReaderUiHelper.BuildSearchBar(
                EffectiveAudiobookDark(),
                _library.Prefs.Tint,
                onQueryChanged: q =>
                {
                    _searchQuery = q;
                    RecomputeMediaSearchHits();
                },
                onPrev: () => StepMediaSearchHit(forward: false),
                onNext: () => StepMediaSearchHit(forward: true),
                onClose: CloseMediaSearch);
            ThemeHelper.ApplyElevation(bar, PaperStageGrid, 14f);
            _searchInputBox = box;
            _searchCounterTb = counter;
            SearchBarHost.Content = bar;
        }
        SearchBarHost.Visibility = Visibility.Visible;
        UpdatePaperChromeAndToolbar();
        _searchInputBox?.Focus(FocusState.Programmatic);
        _searchInputBox?.SelectAll();
    }

    private void CloseMediaSearch()
    {
        _searchShown = false;
        _searchQuery = "";
        _searchHits = [];
        _activeHitIndex = null;
        SearchBarHost.Content = null;
        SearchBarHost.Visibility = Visibility.Collapsed;
        _searchInputBox = null;
        _searchCounterTb = null;
        _ = _mediaHost?.SetHitsAsync(null);
        UpdatePaperChromeAndToolbar();
    }

    private void RecomputeMediaSearchHits()
    {
        string q = _searchQuery.Trim();
        if (q.Length == 0 || _mediaHost?.Document is null)
        {
            _searchHits = [];
            _activeHitIndex = null;
            if (_searchCounterTb is not null) _searchCounterTb.Text = "";
            _ = _mediaHost?.SetHitsAsync(null);
            return;
        }
        _searchHits = MediaReaderHTMLBuilder.FindSearchHits(_mediaHost.Document.Lines, q);
        if (_searchHits.Count == 0)
        {
            _activeHitIndex = null;
            if (_searchCounterTb is not null) _searchCounterTb.Text = "0/0";
            _ = _mediaHost.SetHitsAsync(q, null, null);
        }
        else
        {
            SelectMediaSearchHit(0, seekAudio: false);
        }
    }

    private void SelectMediaSearchHit(int index, bool seekAudio)
    {
        if (index < 0 || index >= _searchHits.Count || _mediaHost is null) return;
        _activeHitIndex = index;
        var hit = _searchHits[index];
        if (_searchCounterTb is not null)
            _searchCounterTb.Text = $"{index + 1}/{_searchHits.Count}";
        _ = _mediaHost.SetHitsAsync(_searchQuery.Trim(), hit.LineIndex, hit.Nth);
        _ = _mediaHost.ScrollToSentenceAsync(hit.LineIndex, animated: true, align: "third", markAuto: true);
        if (seekAudio && hit.LineIndex >= 0 && hit.LineIndex < _displayedLines.Count)
            SeekGlobalSeconds(_displayedLines[hit.LineIndex].StartSec, autoPlay: _playing);
    }

    private void StepMediaSearchHit(bool forward)
    {
        if (_searchHits.Count == 0) return;
        int cur = _activeHitIndex ?? (forward ? -1 : _searchHits.Count);
        int next = (cur + (forward ? 1 : -1) + _searchHits.Count) % _searchHits.Count;
        SelectMediaSearchHit(next, seekAudio: true);
    }

    // ---------- Companion Q&A Dialog ----------

    private async Task OpenCompanionDialogAsync(string? initialQuote = null)
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr) return;
        await MediaReaderUiHelper.ShowCompanionDialogAsync(
            xr,
            _library,
            mediaTitle: _detail.Summary.Title,
            subtitle: ChapterTitleText.Text,
            transcriptWindow: CurrentTranscriptWindow(),
            initialQuote: initialQuote,
            usageSource: UsageSource.Companion,
            dark: EffectiveAudiobookDark());
    }

    // ---------- Toolbar & Paper Slider Event Handlers ----------

    private void ModeToggle_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        _listenOnly = !_listenOnly;
        DismissMediaCards();
        if (_listenOnly && _searchShown) CloseMediaSearch();
        RefreshChapterTranscriptAndDocument();
    }

    private void ToggleSearch_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed || _listenOnly) return;
        if (_searchShown) CloseMediaSearch();
        else OpenMediaSearch();
    }

    private void ToggleTranslate_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed || _mediaHost is null || _listenOnly) return;
        _ = _mediaHost.ToggleBilingualTranslationAsync();
    }

    private void OpenCompanion_Click(object sender, RoutedEventArgs e)
    {
        if (_disposed) return;
        _ = OpenCompanionDialogAsync(null);
    }

    private void LeftStageGrid_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (!_disposed && e.NewSize.Width > 100)
            _mediaHost?.UpdateViewportWidth(e.NewSize.Width);
    }

    private void PaperChapterSlider_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (_disposed || _recording is null) return;
        _isScrubbingPaperSlider = true;
        _paperScrubDirty = false;
        _paperScrubPendingValue = PaperChapterSlider.Value;
    }

    private void PaperChapterSlider_PointerReleasedOrLost(object sender, PointerRoutedEventArgs e)
    {
        if (!_isScrubbingPaperSlider) return;
        _isScrubbingPaperSlider = false;
        if (_disposed || _recording is null) return;
        if (_paperScrubDirty)
        {
            _paperScrubDirty = false;
            double chapStart = GetChapterStartSeconds(_currentChapterIdx);
            SeekGlobalSeconds(chapStart + _paperScrubPendingValue, _playing || _pendingAutoPlay);
        }
    }

    private void PaperChapterSlider_ValueChanged(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (_suppressPaperSlider || _disposed || _recording is null) return;
        if (_isScrubbingPaperSlider)
        {
            _paperScrubDirty = true;
            _paperScrubPendingValue = e.NewValue;
            PaperElapsedText.Text = FormatClock(e.NewValue);
            return;
        }
        double chapStart = GetChapterStartSeconds(_currentChapterIdx);
        SeekGlobalSeconds(chapStart + e.NewValue, _playing || _pendingAutoPlay);
    }

    // ---------- Right Pane: Audio-Bound Highlights Section inside "书摘与书签" ----------

    private void RenderAudioMarksInRightPane(bool dark, YYPalette p, YYTintColors tc)
    {
        var headGrid = new Grid { Margin = new Thickness(2, 2, 2, 4) };
        headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        headGrid.Children.Add(new TextBlock
        {
            Text = $"{L10n.T("原声书摘")} ({_mediaMarks.Count})",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });
        if (_mediaMarks.Count > 0)
        {
            var exportBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("导出笔记"),
                FontSize = 11,
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(6, 0, 6, 0),
                Foreground = ThemeHelper.Brush(tc.Accent),
            };
            exportBtn.Click += async (_, _) => await ExportAudiobookNotesMarkdownAsync();
            Grid.SetColumn(exportBtn, 1);
            headGrid.Children.Add(exportBtn);
        }
        RightPaneStack.Children.Add(headGrid);

        if (_mediaMarks.Count == 0)
        {
            RightPaneStack.Children.Add(new TextBlock
            {
                Text = L10n.T("在纸页跟读中选中文字即可划线并绑定原声时间。"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(4, 2, 4, 8),
            });
            return;
        }

        foreach (var mark in _mediaMarks.OrderByDescending(m => m.CreatedAt))
        {
            var cap = mark;
            var cardGrid = new Grid { ColumnSpacing = 8 };
            cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            cardGrid.Children.Add(new Border
            {
                Width = 3,
                CornerRadius = new CornerRadius(1.5),
                Background = ThemeHelper.Brush(FluentNoteUI.MarkStyleColor(cap.Style, tc)),
                VerticalAlignment = VerticalAlignment.Stretch,
            });

            var bodyCol = new StackPanel { Spacing = 3 };
            string meta = cap.StartSec is double s
                ? $"{L10n.T($"第 {cap.Section + 1} 集")} · {MediaReaderHTMLBuilder.FormatClock(s)}"
                : L10n.T($"第 {cap.Section + 1} 集");
            bodyCol.Children.Add(new TextBlock { Text = meta, FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3) });
            bodyCol.Children.Add(L10n.Skip(new TextBlock
            {
                Text = cap.Text,
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T1),
                TextWrapping = TextWrapping.Wrap,
                MaxLines = 3,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            if (!string.IsNullOrWhiteSpace(cap.Note))
            {
                bodyCol.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = cap.Note,
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                    MaxLines = 3,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
            }

            var jumpBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(2, 4, 2, 4),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = bodyCol,
            };
            jumpBtn.Click += (_, _) =>
            {
                if (cap.StartSec is double sec)
                {
                    SeekGlobalSeconds(sec, autoPlay: true);
                }
                else if (_recording is not null && (int)cap.Section < _recording.Chapters.Length)
                {
                    SeekGlobalSeconds(_recording.Chapters[(int)cap.Section].Start, autoPlay: true);
                }
            };
            Grid.SetColumn(jumpBtn, 1);
            cardGrid.Children.Add(jumpBtn);

            var delBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Width = 26,
                Height = 26,
                MinWidth = 26,
                MinHeight = 26,
                Padding = new Thickness(0),
                VerticalAlignment = VerticalAlignment.Top,
                Content = YYIcons.Make("trash", 12, ThemeHelper.Brush(p.T3)),
            };
            ToolTipService.SetToolTip(delBtn, L10n.T("删除"));
            delBtn.Click += (_, _) =>
            {
                try { _library.DeleteMark(_bookId, cap.Id); } catch { }
                ReloadMediaMarks();
                RenderRightPane();
            };
            Grid.SetColumn(delBtn, 2);
            cardGrid.Children.Add(delBtn);

            RightPaneStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(8, 6, 6, 6),
                Child = cardGrid,
            });
        }

        RightPaneStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(0, 6, 0, 6) });
        RightPaneStack.Children.Add(new TextBlock
        {
            Text = L10n.T("音频书签"),
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T2),
            Margin = new Thickness(2, 0, 2, 2),
        });
    }

    private async Task ExportAudiobookNotesMarkdownAsync()
    {
        if (_mediaMarks.Count == 0) return;
        string md = MediaReaderHTMLBuilder.FormatNotesMarkdown(
            _detail.Summary.Title,
            _detail.Summary.Authors.Length > 0 ? string.Join("、", _detail.Summary.Authors) : null,
            _mediaMarks);
        try
        {
            string? path = await NativePickerHelper.PickSaveFileAsync(_ownerWindow, $"{_detail.Summary.Title} 笔记", [("Markdown", [".md"])]);
            if (!string.IsNullOrEmpty(path))
            {
                await File.WriteAllTextAsync(path, md);
                if (!_disposed) _ownerWindow.ShowToast("已导出 Markdown 笔记", Path.GetFileName(path));
                return;
            }
        }
        catch { }
        MediaReaderUiHelper.CopyToClipboard(md);
        if (!_disposed) _ownerWindow.ShowToast("已复制 Markdown 笔记");
    }
}
