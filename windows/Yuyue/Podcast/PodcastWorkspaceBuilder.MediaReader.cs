using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.System;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;

namespace Yuyue.Podcast;

/// <summary>
/// Unified Media Paper Reader (「清透访谈录 · 柔和声部标」) WebView2 integration for
/// <see cref="PodcastWorkspaceBuilder"/>:
/// renders synced podcast transcripts inside <see cref="MediaReaderWebViewHost"/> powered by
/// <c>reader/dist/reader.js</c> + <c>reader.css</c>, with Listen-Only cover toggle, shared <c>Aa</c>
/// typography/paper/audio-focus/clean-fillers flyout, blind blur, inline <c>Ctrl+F</c> search,
/// bilingual translation, audio-bound highlights, dictionary lookup, elastic <c>回声条</c>, and
/// transcript-grounded <c>问书伴</c>.
/// </summary>
public sealed partial class PodcastWorkspaceBuilder
{
    private MediaReaderWebViewHost? _mediaHost;
    private bool _podcastListenOnly;
    private bool _hostWindowHidden;

    private readonly List<int> _mediaLineToSentenceIndex = [];
    private readonly Dictionary<int, int> _sentenceIndexToMediaLine = [];

    private List<MediaReaderMark> _podcastMarks = [];
    private ReaderMessage? _podcastActiveSelection;
    private MediaReaderMark? _podcastActiveMark;

    private bool _podcastSearchShown;
    private string _podcastSearchQuery = "";
    private List<MediaReaderSearchHit> _podcastSearchHits = [];
    private int? _podcastActiveHitIndex;
    private TextBox? _podcastSearchInputBox;
    private TextBlock? _podcastSearchCounterTb;

    private Grid? _podcastReaderViewport;
    private ContentPresenter? _podcastSearchBarHost;
    private ContentPresenter? _podcastSelectionBarHost;
    private ContentPresenter? _podcastWordCardHost;
    private ContentPresenter? _podcastReturnPillHost;
    private TextBlock? _podcastCoverActiveLineTb;
    private Button? _podcastSearchBtn;
    private Button? _podcastTranslateBtn;

    public void SetHostWindowHidden(bool hidden)
    {
        _hostWindowHidden = hidden;
        _mediaHost?.SetHostWindowHidden(hidden);
    }

    public void OnReaderSettingsChanged()
    {
        if (_disposed) return;
        _ = _mediaHost?.SyncAppearanceAsync();
    }

    public void OnForeignPrefsChanged()
    {
        if (_disposed) return;
        _ = _mediaHost?.SyncVocabAsync();
    }

    public bool HandleCtrlF()
    {
        if (_disposed || OpenIssueId is null || _podcastListenOnly || _readerSentences.Length == 0)
            return false;
        OpenPodcastSearch();
        return true;
    }

    private bool HandlePodcastMediaEscape()
    {
        if (_podcastSelectionBarHost is { Visibility: Visibility.Visible }
            || _podcastWordCardHost is { Visibility: Visibility.Visible })
        {
            DismissPodcastMediaCards();
            return true;
        }
        if (_podcastSearchShown)
        {
            ClosePodcastSearch();
            return true;
        }
        return false;
    }

    private MediaReaderWebViewHost EnsurePodcastMediaHost()
    {
        if (_mediaHost is not null) return _mediaHost;

        var host = new MediaReaderWebViewHost(
            _library,
            topInset: 20.0,
            bottomInset: 72.0,
            audioFocus: _library.Prefs.PodcastAudioFocus,
            cleanFillers: _library.Prefs.PodcastCleanFillers,
            blindBlur: _blindListen);
        host.SetHostWindowHidden(_hostWindowHidden);

        host.Ready += OnPodcastMediaReady;
        host.DetachStateChanged += OnPodcastMediaDetachChanged;
        host.SelectionChanged += OnPodcastMediaSelectionChanged;
        host.SentenceTapped += OnPodcastMediaSentenceTapped;
        host.SentenceDoubleTapped += OnPodcastMediaSentenceDoubleTapped;
        host.MarkTapped += OnPodcastMediaMarkTapped;
        host.WordTapped += OnPodcastMediaWordTapped;
        host.MarkRangeUpdated += OnPodcastMediaMarkRangeUpdated;
        host.KeyForwarded += OnPodcastMediaKeyForwarded;
        host.CtrlWheelZoom += OnPodcastMediaCtrlWheelZoom;
        host.TranslationStateChanged += OnPodcastMediaTranslationStateChanged;
        host.StatusNotice += msg => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed && !string.IsNullOrWhiteSpace(msg))
                _shelf.ShowToast(msg, canUndo: false);
        });

        _mediaHost = host;
        return host;
    }

    private void DisposePodcastMediaHost()
    {
        if (_mediaHost is null) return;
        var host = _mediaHost;
        _mediaHost = null;
        try
        {
            host.Ready -= OnPodcastMediaReady;
            host.DetachStateChanged -= OnPodcastMediaDetachChanged;
            host.SelectionChanged -= OnPodcastMediaSelectionChanged;
            host.SentenceTapped -= OnPodcastMediaSentenceTapped;
            host.SentenceDoubleTapped -= OnPodcastMediaSentenceDoubleTapped;
            host.MarkTapped -= OnPodcastMediaMarkTapped;
            host.WordTapped -= OnPodcastMediaWordTapped;
            host.MarkRangeUpdated -= OnPodcastMediaMarkRangeUpdated;
            host.KeyForwarded -= OnPodcastMediaKeyForwarded;
            host.CtrlWheelZoom -= OnPodcastMediaCtrlWheelZoom;
            host.TranslationStateChanged -= OnPodcastMediaTranslationStateChanged;
            if (host.WebView.Parent is Panel parent)
                parent.Children.Remove(host.WebView);
            host.Dispose();
        }
        catch { }
    }

    private void DetachPodcastMediaOverlays()
    {
        _podcastReaderViewport = null;
        _podcastSearchBarHost = null;
        _podcastSelectionBarHost = null;
        _podcastWordCardHost = null;
        _podcastReturnPillHost = null;
        _podcastCoverActiveLineTb = null;
        _podcastSearchInputBox = null;
        _podcastSearchCounterTb = null;
        _podcastActiveSelection = null;
        _podcastActiveMark = null;
        if (OpenIssueId is null)
        {
            _podcastSearchShown = false;
            _podcastSearchQuery = "";
            _podcastSearchHits = [];
            _podcastActiveHitIndex = null;
            _mediaHost?.SetTabHidden(true);
        }
    }

    // ---------- Top Header Paper Reader Controls ----------

    private void PopulatePodcastPaperHeaderControls(
        Panel rightHost,
        PodcastIssue curIssue,
        bool hasTranscript,
        YYPalette p,
        YYTintColors tint)
    {
        _podcastSearchBtn = null;
        _podcastTranslateBtn = null;

        if (!hasTranscript) return;

        // 纸页 / 只听 toggle
        var modeBtn = MakePaperPill(_podcastListenOnly ? L10n.T("看书页") : L10n.T("只听"), accent: _podcastListenOnly, p, tint);
        modeBtn.Height = 28;
        modeBtn.Click += (_, _) =>
        {
            _podcastListenOnly = !_podcastListenOnly;
            if (_podcastListenOnly && _podcastSearchShown) ClosePodcastSearch();
            _shelf.RefreshCurrentSubPage();
        };
        rightHost.Children.Add(modeBtn);

        if (_podcastListenOnly) return;

        // 搜索 (Ctrl+F)
        var searchBtn = MakeCircleIconButton("search", L10n.T("搜索文稿 (Ctrl+F)"), p);
        searchBtn.Width = 28;
        searchBtn.Height = 28;
        if (_podcastSearchShown)
            searchBtn.Content = YYIcons.Make("search", 13, ThemeHelper.Brush(tint.Accent));
        searchBtn.Click += (_, _) =>
        {
            if (_podcastSearchShown) ClosePodcastSearch();
            else OpenPodcastSearch();
        };
        _podcastSearchBtn = searchBtn;
        rightHost.Children.Add(searchBtn);

        // Aa 纸张/排版/聚焦朗读/去口水
        var aaBtn = MakePaperPill("Aa", accent: false, p, tint);
        aaBtn.Height = 28;
        aaBtn.Padding = new Thickness(9, 0, 9, 0);
        ToolTipService.SetToolTip(aaBtn, L10n.T("纸色、字体、音频聚焦与去口水"));
        aaBtn.Flyout = MediaReaderUiHelper.BuildTypographyFlyout(
            _library,
            getAudioFocus: () => _library.Prefs.PodcastAudioFocus,
            setAudioFocus: on =>
            {
                if (_library.Prefs.PodcastAudioFocus == on) return;
                _library.Prefs.PodcastAudioFocus = on;
                _library.SavePrefsDebounced();
                _mediaHost?.SetAudioFocus(on);
            },
            onSettingsChanged: () =>
            {
                if (!_disposed) _ = _mediaHost?.SyncAppearanceAsync();
            },
            getCleanFillers: () => _library.Prefs.PodcastCleanFillers,
            setCleanFillers: on =>
            {
                if (_library.Prefs.PodcastCleanFillers == on) return;
                _library.Prefs.PodcastCleanFillers = on;
                _library.SavePrefsDebounced();
                _mediaHost?.SetCleanFillers(on);
            });
        rightHost.Children.Add(aaBtn);

        // 译（双语对照翻译）
        bool trOn = _mediaHost?.IsBilingualActive == true || _mediaHost?.IsTranslating == true;
        var trBtn = MakePaperPill(L10n.T("译"), accent: trOn, p, tint);
        trBtn.Height = 28;
        trBtn.Padding = new Thickness(9, 0, 9, 0);
        ToolTipService.SetToolTip(trBtn, L10n.T("双语对照翻译"));
        trBtn.Click += (_, _) =>
        {
            if (_mediaHost is not null) _ = _mediaHost.ToggleBilingualTranslationAsync();
        };
        _podcastTranslateBtn = trBtn;
        rightHost.Children.Add(trBtn);

        // 问书伴
        var compSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        compSp.Children.Add(YYIcons.Make("sparkle", 12, ThemeHelper.Brush(p.T1)));
        compSp.Children.Add(new TextBlock { Text = L10n.T("问书伴"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
        var compBtn = MakePaperPill("", accent: false, p, tint);
        compBtn.Height = 28;
        compBtn.Padding = new Thickness(9, 0, 9, 0);
        compBtn.Content = compSp;
        compBtn.Click += (_, _) => _ = OpenPodcastCompanionDialogAsync(null);
        rightHost.Children.Add(compBtn);
    }

    // ---------- MediaReaderDocument Builder (Contract-Exact Match to Apple) ----------

    private MediaReaderDocument BuildPodcastMediaDocument(PodcastIssue issue, MagazineSentence[] sentences)
    {
        _mediaLineToSentenceIndex.Clear();
        _sentenceIndexToMediaLine.Clear();

        var keptBooksById = new Dictionary<string, BookSummary>(StringComparer.Ordinal);
        foreach (var kb in _library.GetKeptBooks())
            keptBooksById.TryAdd(kb.Id, kb);

        var speakerSlots = new Dictionary<string, int>(StringComparer.Ordinal);
        var distinctSpeakers = new HashSet<string>(StringComparer.Ordinal);
        foreach (var s in sentences)
        {
            if (!string.IsNullOrEmpty(s.SkipReason)) continue;
            string sp = (s.Speaker ?? "").Trim();
            if (sp.Length > 0) distinctSpeakers.Add(sp);
        }
        bool isSolo = distinctSpeakers.Count <= 1;

        var lines = new List<MediaReaderLine>(sentences.Length);
        string? pendingAdNotice = null;
        double? prevEnd = null;
        int soloBlockCount = 0;

        for (int i = 0; i < sentences.Length; i++)
        {
            var s = sentences[i];
            if (!string.IsNullOrEmpty(s.SkipReason))
            {
                double skipDur = Math.Max(1.0, s.T1 - s.T0);
                pendingAdNotice = !string.IsNullOrWhiteSpace(s.TextTrans)
                    ? s.TextTrans!.Trim()
                    : L10n.Tr($"已静默折叠赞助口播（{FormatClock(skipDur)}）", $"Collapsed sponsor segment ({FormatClock(skipDur)})");
                continue;
            }

            string text = (_track == PodcastTrack.Dub && !string.IsNullOrWhiteSpace(s.TextTrans))
                ? s.TextTrans!.Trim()
                : (s.TextOrig ?? "").Trim();
            if (text.Length == 0) continue;

            string? speaker = string.IsNullOrWhiteSpace(s.Speaker) ? null : s.Speaker.Trim();
            int? slot = null;
            if (speaker is not null)
            {
                if (!speakerSlots.TryGetValue(speaker, out int existing))
                {
                    existing = speakerSlots.Count;
                    speakerSlots[speaker] = existing;
                }
                slot = existing;
            }

            double gap = prevEnd.HasValue ? s.T0 - prevEnd.Value : 0.0;
            bool breakBefore = lines.Count == 0 || pendingAdNotice is not null || gap >= 2.2;
            if (isSolo && !breakBefore && soloBlockCount >= 4)
            {
                breakBefore = true;
            }
            if (breakBefore) soloBlockCount = 0;

            string? bookRefTitle = null;
            if (!string.IsNullOrEmpty(s.BookId) && keptBooksById.TryGetValue(s.BookId, out var refBook))
                bookRefTitle = refBook.Title;

            string? transText = _track == PodcastTrack.Coach && !string.IsNullOrWhiteSpace(s.TextTrans)
                ? s.TextTrans!.Trim()
                : null;
            string? coachNote = _track == PodcastTrack.Coach && !string.IsNullOrWhiteSpace(s.CoachNote)
                ? s.CoachNote!.Trim()
                : null;

            int lineIdx = lines.Count;
            _mediaLineToSentenceIndex.Add(i);
            _sentenceIndexToMediaLine[i] = lineIdx;

            lines.Add(new MediaReaderLine(
                Index: lineIdx,
                Id: s.Id,
                StartSec: s.T0,
                EndSec: Math.Max(s.T0 + 0.15, s.T1),
                Text: text,
                Speaker: speaker,
                SpeakerSlot: slot,
                SpeakerRole: null,
                SectionTitle: null,
                ParagraphBreakBefore: breakBefore,
                AdNoticeBefore: pendingAdNotice,
                MarkFillers: true,
                TranslationText: transText,
                CoachNote: coachNote,
                BookRefTitle: bookRefTitle));

            pendingAdNotice = null;
            prevEnd = s.T1;
            soloBlockCount++;
        }

        int mins = Math.Max(1, (int)Math.Round(issue.DurationSec / 60.0));
        string showName = issue.StudioKind is not null ? L10n.T("书房电台") : (issue.ShowTitle ?? "");
        string kicker = string.IsNullOrWhiteSpace(showName) ? $"{mins} 分" : $"{showName} · {mins} 分";
        string subtitle = SupportsTrackSwitch(issue, sentences)
            ? $"{L10n.T("当前声轨")}：{TrackLabel(_track, issue)}"
            : (issue.StudioKind is StudioKind sk ? $"{StudioKindTitle(sk)} · {L10n.T("防剧透锁")}" : L10n.T("原声播放中 · 点击任意句子跳播跟读"));
        string lang = string.IsNullOrWhiteSpace(issue.Language)
            ? (MediaReaderHTMLBuilder.LooksMostlyChinese(issue.Title) ? "zh-Hans" : "en")
            : issue.Language;

        return new MediaReaderDocument(
            DocKey: $"podcast-{issue.Id}-{(int)_track}-{(int)issue.Edition}",
            Kind: MediaReaderKind.Podcast,
            Section: 0,
            Lang: lang,
            Kicker: kicker,
            Title: issue.Title,
            Subtitle: subtitle,
            IsSoloPodcast: isSolo,
            Lines: lines,
            ShowMonogram: showName);
    }

    // ---------- Paper Reader & Listen-Only Viewport ----------

    private Grid BuildPodcastPaperReaderViewport(PodcastIssue issue, MagazineSentence[] sentences, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var chrome = MediaReaderUiHelper.ComputePaperChrome(_library);

        var viewport = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            Background = ThemeHelper.Brush(chrome.PaperBg),
        };
        _podcastReaderViewport = viewport;

        if (_podcastListenOnly)
        {
            _mediaHost?.SetTabHidden(true);
            viewport.Children.Add(BuildPodcastListenOnlyStage(issue, sentences, dark, p, tint));
            return viewport;
        }

        var host = EnsurePodcastMediaHost();
        host.SetTabHidden(false);
        host.SetBlindBlur(_blindListen);
        host.SetAudioFocus(_library.Prefs.PodcastAudioFocus);
        host.SetCleanFillers(_library.Prefs.PodcastCleanFillers);

        if (host.WebView.Parent is Panel prevParent)
            prevParent.Children.Remove(host.WebView);

        viewport.Children.Add(host.WebView);
        viewport.SizeChanged += (_, e) =>
        {
            if (!_disposed && e.NewSize.Width > 100)
                host.UpdateViewportWidth(e.NewSize.Width);
        };

        // Live transcription progress strip when regenerating/streaming sentences
        if (_transcribingIssueId == issue.Id || _fetchingTranscriptIssueId == issue.Id)
        {
            var progRow = new Grid { ColumnSpacing = 10 };
            progRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            progRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            string progMsg = _transcribingIssueId == issue.Id
                ? (string.IsNullOrWhiteSpace(_transcribeStatus) ? L10n.T("正在本机识别语音并生成逐字字幕…") : _transcribeStatus)
                : L10n.T("正在拉取节目官方字幕…");
            progRow.Children.Add(new TextBlock
            {
                Text = progMsg,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
            });
            if (_transcribingIssueId == issue.Id)
            {
                var cancelBtn = MakePaperPill(L10n.T("取消"), accent: false, p, tint);
                cancelBtn.Height = 24;
                cancelBtn.FontSize = 11;
                cancelBtn.Click += (_, _) => CancelOnDeviceTranscribe();
                Grid.SetColumn(cancelBtn, 1);
                progRow.Children.Add(cancelBtn);
            }
            var banner = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                MaxWidth = 560,
                Margin = new Thickness(16, 10, 16, 0),
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 7, 12, 7),
                Child = progRow,
            };
            ThemeHelper.ApplyElevation(banner, viewport, 10f);
            viewport.Children.Add(banner);
        }

        // Overlays: Search bar, Return-to-voice pill, Selection action bar, Word lookup card
        var searchHost = new ContentPresenter
        {
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 12, 18, 0),
        };
        _podcastSearchBarHost = searchHost;
        viewport.Children.Add(searchHost);

        var returnHost = new ContentPresenter
        {
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 14, 0, 0),
        };
        _podcastReturnPillHost = returnHost;
        viewport.Children.Add(returnHost);

        var selHost = new ContentPresenter
        {
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(16, 0, 16, 22),
        };
        _podcastSelectionBarHost = selHost;
        viewport.Children.Add(selHost);

        var wordHost = new ContentPresenter
        {
            Visibility = Visibility.Collapsed,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(16, 0, 16, 22),
        };
        _podcastWordCardHost = wordHost;
        viewport.Children.Add(wordHost);

        LoadPodcastMediaMarks(issue.Id);
        var doc = BuildPodcastMediaDocument(issue, sentences);
        double width = _shelf.SubPageAvailableWidth > 200 ? _shelf.SubPageAvailableWidth : 760.0;
        _ = host.SyncDocumentAsync(doc, width);

        double initPos = _playing && _playingIssueId == issue.Id && _usingExternalMedia
            ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
            : (sentences.ElementAtOrDefault(_readerTurnIdx)?.T0 ?? issue.PositionSec);
        SyncPodcastMediaPlayback(_readerTurnIdx, initPos, _playing && _playingIssueId == issue.Id);

        if (_podcastSearchShown)
            OpenPodcastSearch();

        return viewport;
    }

    private FrameworkElement BuildPodcastListenOnlyStage(
        PodcastIssue issue,
        MagazineSentence[] sentences,
        bool dark,
        YYPalette p,
        YYTintColors tint)
    {
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        var stack = new StackPanel
        {
            MaxWidth = 440,
            Spacing = 16,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(24, 16, 24, 72),
        };

        string showTitle = issue.StudioKind is not null ? L10n.T("书房电台") : (issue.ShowTitle ?? "");
        var emblem = BuildShowMark(showTitle, issue.ArtworkUrl, issue.StudioKind is not null, 112, p, tint);
        emblem.HorizontalAlignment = HorizontalAlignment.Center;
        stack.Children.Add(emblem);

        stack.Children.Add(new TextBlock
        {
            Text = issue.Title,
            FontFamily = serif,
            FontSize = 20,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextAlignment = TextAlignment.Center,
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        stack.Children.Add(new TextBlock
        {
            Text = showTitle,
            FontSize = 12.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextAlignment = TextAlignment.Center,
        });

        string activeText = sentences.ElementAtOrDefault(_readerTurnIdx)?.TextOrig ?? "";
        var lineTb = new TextBlock
        {
            Text = _blindListen ? L10n.T("盲听模式 · 已隐藏当前文本") : activeText,
            FontFamily = serif,
            FontSize = 14.5,
            LineHeight = 24,
            Foreground = ThemeHelper.Brush(p.T2),
            TextAlignment = TextAlignment.Center,
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 3,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        _podcastCoverActiveLineTb = lineTb;
        stack.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(18, 14, 18, 14),
            Child = lineTb,
        });

        var backToPaper = MakePaperPill(L10n.T("切回访谈书页"), accent: true, p, tint);
        backToPaper.HorizontalAlignment = HorizontalAlignment.Center;
        backToPaper.Click += (_, _) =>
        {
            _podcastListenOnly = false;
            _shelf.RefreshCurrentSubPage();
        };
        stack.Children.Add(backToPaper);

        return stack;
    }

    // ---------- Zero-Flash Live Transcription & Playback Sync ----------

    private bool TrySyncPodcastMediaTranscriptInPlace(string issueId, MagazineSentence[] updated)
    {
        if (_disposed || OpenIssueId != issueId || _podcastListenOnly || _mediaHost is null)
            return false;
        if (_renderedReaderIssue is not PodcastIssue issue || issue.Id != issueId)
            return false;
        if (updated.Length == 0 || _mediaHost.Document is null)
            return false;

        var doc = BuildPodcastMediaDocument(issue, updated);
        if (!string.Equals(doc.DocKey, _mediaHost.Document.DocKey, StringComparison.Ordinal))
            return false;

        double width = _shelf.SubPageAvailableWidth > 200 ? _shelf.SubPageAvailableWidth : 760.0;
        _ = _mediaHost.SyncDocumentAsync(doc, width);
        return true;
    }

    private void SyncPodcastMediaPlayback(int turnIdx, double posSec, bool playing)
    {
        if (_disposed || _renderedReaderIssue is not PodcastIssue issue || OpenIssueId != issue.Id)
            return;

        if (_podcastCoverActiveLineTb is not null && !_blindListen)
        {
            string lineText = _readerSentences.ElementAtOrDefault(turnIdx)?.TextOrig ?? "";
            if (_podcastCoverActiveLineTb.Text != lineText)
                _podcastCoverActiveLineTb.Text = lineText;
        }

        if (_podcastListenOnly || _mediaHost is null) return;
        if (!_sentenceIndexToMediaLine.TryGetValue(turnIdx, out int mediaIdx))
        {
            _ = _mediaHost.SyncPlaybackAsync(null, 0, 0, false);
            return;
        }

        double effRate = Math.Max(0.5, _rate);
        double elapsedMs = 0.0;
        double durationMs = 1500.0;
        if (turnIdx >= 0 && turnIdx < _readerSentences.Length)
        {
            var s = _readerSentences[turnIdx];
            durationMs = Math.Max(800.0, Math.Max(0.4, s.T1 - s.T0) * 1000.0 / effRate);
            elapsedMs = Math.Max(0.0, (posSec - s.T0) * 1000.0 / effRate);
        }

        _ = _mediaHost.SyncPlaybackAsync(mediaIdx, elapsedMs, durationMs, playing);
        if (_mediaHost.IsUserDetached)
            UpdatePodcastReturnToVoicePill();
    }

    // ---------- Podcast Audio-Bound Marks Persistence ----------

    private string PodcastMarksPath(string issueId)
    {
        string dir = Path.Combine(_library.DataDir, "podcasts");
        Directory.CreateDirectory(dir);
        string safe = string.Concat(issueId.Select(ch => char.IsLetterOrDigit(ch) || ch is '-' or '_' ? ch : '_'));
        return Path.Combine(dir, $"{safe}.media_marks.json");
    }

    private void LoadPodcastMediaMarks(string issueId)
    {
        try
        {
            string path = PodcastMarksPath(issueId);
            _podcastMarks = File.Exists(path)
                ? MediaReaderHTMLBuilder.DeserializeMarksJson(File.ReadAllText(path))
                : [];
        }
        catch
        {
            _podcastMarks = [];
        }
        _ = _mediaHost?.SyncMarksAsync(_podcastMarks);
    }

    private void SavePodcastMediaMarks(string issueId)
    {
        try
        {
            File.WriteAllText(PodcastMarksPath(issueId), MediaReaderHTMLBuilder.SerializeMarksJson(_podcastMarks));
        }
        catch { }
        _ = _mediaHost?.SyncMarksAsync(_podcastMarks);
    }

    // ---------- MediaReaderWebViewHost Callbacks ----------

    private void OnPodcastMediaReady()
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _renderedReaderIssue is not PodcastIssue issue) return;
            _ = _mediaHost?.SyncMarksAsync(_podcastMarks);
            double pos = _playing && _playingIssueId == issue.Id && _usingExternalMedia
                ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                : (_readerSentences.ElementAtOrDefault(_readerTurnIdx)?.T0 ?? issue.PositionSec);
            SyncPodcastMediaPlayback(_readerTurnIdx, pos, _playing && _playingIssueId == issue.Id);
        });
    }

    private void OnPodcastMediaDetachChanged()
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) UpdatePodcastReturnToVoicePill();
        });
    }

    private void UpdatePodcastReturnToVoicePill()
    {
        if (_podcastReturnPillHost is null || _mediaHost is null || _podcastListenOnly) return;
        if (!_mediaHost.IsUserDetached || _mediaHost.ActiveIndex is not int activeMediaIdx
            || _mediaHost.Document is null || activeMediaIdx < 0 || activeMediaIdx >= _mediaHost.Document.Lines.Count)
        {
            _podcastReturnPillHost.Content = null;
            _podcastReturnPillHost.Visibility = Visibility.Collapsed;
            return;
        }

        var line = _mediaHost.Document.Lines[activeMediaIdx];
        var pill = MediaReaderUiHelper.BuildReturnToVoicePill(
            _mediaHost.DetachDirection,
            MediaReaderHTMLBuilder.FormatClock(line.StartSec),
            line.Text,
            _playing && _playingIssueId == OpenIssueId,
            _readerDarkTheme,
            _library.Prefs.Tint,
            onReturn: () =>
            {
                _ = _mediaHost?.ReturnToVoiceAsync();
                UpdatePodcastReturnToVoicePill();
            });
        if (_podcastReaderViewport is not null)
            ThemeHelper.ApplyElevation(pill, _podcastReaderViewport, 12f);

        _podcastReturnPillHost.VerticalAlignment = _mediaHost.DetachDirection == MediaDetachDirection.Above
            ? VerticalAlignment.Top
            : VerticalAlignment.Bottom;
        _podcastReturnPillHost.Margin = _mediaHost.DetachDirection == MediaDetachDirection.Above
            ? new Thickness(0, 14, 0, 0)
            : new Thickness(0, 0, 0, 16);
        _podcastReturnPillHost.Content = pill;
        _podcastReturnPillHost.Visibility = Visibility.Visible;
    }

    private void DismissPodcastMediaCards()
    {
        _podcastActiveSelection = null;
        _podcastActiveMark = null;
        if (_podcastSelectionBarHost is not null)
        {
            _podcastSelectionBarHost.Content = null;
            _podcastSelectionBarHost.Visibility = Visibility.Collapsed;
        }
        if (_podcastWordCardHost is not null)
        {
            _podcastWordCardHost.Content = null;
            _podcastWordCardHost.Visibility = Visibility.Collapsed;
        }
        _ = _mediaHost?.ClearSelectionAsync();
        _ = _mediaHost?.SetActiveMarkAsync(null);
    }

    private void OnPodcastMediaSelectionChanged(ReaderMessage msg)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _podcastSelectionBarHost is null || _renderedReaderIssue is not PodcastIssue issue) return;
            string text = (msg.Text ?? "").Trim();
            if (text.Length == 0 || msg.Start is null || msg.End is null)
            {
                _podcastActiveSelection = null;
                if (_podcastActiveMark is null)
                {
                    _podcastSelectionBarHost.Content = null;
                    _podcastSelectionBarHost.Visibility = Visibility.Collapsed;
                }
                return;
            }

            _podcastActiveSelection = msg;
            _podcastActiveMark = null;
            if (_podcastWordCardHost is not null)
            {
                _podcastWordCardHost.Content = null;
                _podcastWordCardHost.Visibility = Visibility.Collapsed;
            }

            var bar = MediaReaderUiHelper.BuildSelectionActionBar(
                _readerDarkTheme,
                _library.Prefs.Tint,
                onListenFromHere: () =>
                {
                    int mediaIdx = msg.Start.S;
                    DismissPodcastMediaCards();
                    JumpToPodcastMediaLine(issue, mediaIdx);
                },
                onHighlight: style => SavePodcastSelectionMark(issue, msg, style, null),
                onWriteThought: () => _ = PromptPodcastSelectionThoughtAsync(issue, msg),
                onLookUpWord: () =>
                {
                    int mediaIdx = msg.Start.S;
                    string ctx = _mediaHost?.Document?.Lines.ElementAtOrDefault(mediaIdx)?.Text ?? text;
                    ShowPodcastWordLookup(issue.Id, text, ctx, (uint)Math.Max(0, mediaIdx));
                },
                onTranslate: () =>
                {
                    DismissPodcastMediaCards();
                    if (_mediaHost is not null) _ = _mediaHost.SetBilingualTranslationAsync(true);
                },
                onAskCompanion: () =>
                {
                    DismissPodcastMediaCards();
                    _ = OpenPodcastCompanionDialogAsync(text);
                },
                onCopy: () =>
                {
                    MediaReaderUiHelper.CopyToClipboard(text);
                    DismissPodcastMediaCards();
                    _shelf.ShowToast(L10n.T("已复制所选文字"), canUndo: false);
                },
                onDismiss: DismissPodcastMediaCards);
            if (_podcastReaderViewport is not null)
                ThemeHelper.ApplyElevation(bar, _podcastReaderViewport, 14f);

            _podcastSelectionBarHost.Content = bar;
            _podcastSelectionBarHost.Visibility = Visibility.Visible;
        });
    }

    private void SavePodcastSelectionMark(PodcastIssue issue, ReaderMessage msg, MarkStyle style, string? note)
    {
        if (msg.Start is null || msg.End is null) return;
        string text = (msg.Text ?? "").Trim();
        if (text.Length == 0) return;
        var line = _mediaHost?.Document?.Lines.ElementAtOrDefault(msg.Start.S);
        var created = new MediaReaderMark(
            Id: Guid.NewGuid().ToString("N"),
            Section: 0,
            Start: new TextPoint((uint)Math.Max(0, msg.Start.S), (uint)Math.Max(0, msg.Start.O)),
            End: new TextPoint((uint)Math.Max(0, msg.End.S), (uint)Math.Max(0, msg.End.O)),
            Text: text,
            Style: style,
            Note: string.IsNullOrWhiteSpace(note) ? null : note.Trim(),
            StartSec: line?.StartSec,
            EndSec: line?.EndSec,
            CreatedAt: DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        _podcastMarks.Add(created);
        SavePodcastMediaMarks(issue.Id);
        DismissPodcastMediaCards();
        _shelf.ShowToast(string.IsNullOrWhiteSpace(note) ? L10n.T("已添加划线") : L10n.T("已保存想法"), canUndo: false);
    }

    private async Task PromptPodcastSelectionThoughtAsync(PodcastIssue issue, ReaderMessage msg)
    {
        if (_disposed || _shelf.WindowXamlRoot is not { } xr) return;
        string quote = (msg.Text ?? "").Trim();
        string? note = await YYChrome.ShowPromptAsync(
            xr,
            _readerDarkTheme,
            "写想法",
            placeholder: "记下此刻的感受或思考…",
            initialText: "",
            confirmText: "保存",
            cancelText: "取消",
            subtitle: quote.Length > 60 ? quote[..60] + "…" : quote,
            tint: _library.Prefs.Tint);
        if (note is null || _disposed) return;
        SavePodcastSelectionMark(issue, msg, MarkStyle.Yellow, note);
    }

    private void JumpToPodcastMediaLine(PodcastIssue issue, int mediaIdx)
    {
        if (mediaIdx < 0 || mediaIdx >= _mediaLineToSentenceIndex.Count) return;
        int sentIdx = _mediaLineToSentenceIndex[mediaIdx];
        if (sentIdx < 0 || sentIdx >= _readerSentences.Length) return;
        var s = _readerSentences[sentIdx];
        int prevIdx = _readerTurnIdx;
        _readerTurnIdx = sentIdx;
        _followSentenceId = _stepMode ? s.Id : null;
        PlayIssueAtTurn(issue, _readerSentences, sentIdx, exactSeekSec: s.T0);
        UpdateActiveTurnVisualsInPlace(prevIdx, sentIdx, bringIntoView: false);
        UpdateActiveWordHighlightInPlace(sentIdx, s.T0);
        UpdateLiveProgressInPlace(s.T0);
        RefreshPlayButtonsInPlace();
        RebuildFollowStripInPlace();
    }

    private void OnPodcastMediaSentenceTapped(int mediaIdx)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _renderedReaderIssue is not PodcastIssue issue) return;
            DismissPodcastMediaCards();
            JumpToPodcastMediaLine(issue, mediaIdx);
        });
    }

    private void OnPodcastMediaSentenceDoubleTapped(int mediaIdx, double? x, double? y)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _mediaHost is null) return;
            _ = _mediaHost.ToggleBilingualTranslationAsync();
        });
    }

    private void OnPodcastMediaMarkTapped(string markId, double x, double y)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _podcastSelectionBarHost is null || _renderedReaderIssue is not PodcastIssue issue) return;
            var hit = _podcastMarks.FirstOrDefault(m => string.Equals(m.Id, markId, StringComparison.Ordinal));
            if (hit is null) return;

            _podcastActiveSelection = null;
            _podcastActiveMark = hit;
            if (_podcastWordCardHost is not null)
            {
                _podcastWordCardHost.Content = null;
                _podcastWordCardHost.Visibility = Visibility.Collapsed;
            }
            _ = _mediaHost?.SetActiveMarkAsync(markId);

            var bar = MediaReaderUiHelper.BuildMarkEditBar(
                hit,
                _readerDarkTheme,
                _library.Prefs.Tint,
                onChangeStyle: nextStyle =>
                {
                    int idx = _podcastMarks.FindIndex(m => m.Id == hit.Id);
                    if (idx >= 0)
                    {
                        _podcastMarks[idx] = _podcastMarks[idx] with { Style = nextStyle };
                        SavePodcastMediaMarks(issue.Id);
                    }
                    DismissPodcastMediaCards();
                },
                onEditNote: () => _ = PromptEditPodcastMarkNoteAsync(issue, hit),
                onAskCompanion: () =>
                {
                    DismissPodcastMediaCards();
                    _ = OpenPodcastCompanionDialogAsync(hit.Text);
                },
                onCopy: () =>
                {
                    string outText = string.IsNullOrWhiteSpace(hit.Note) ? hit.Text : $"{hit.Text}\n\n{hit.Note}";
                    MediaReaderUiHelper.CopyToClipboard(outText);
                    DismissPodcastMediaCards();
                    _shelf.ShowToast(L10n.T("已复制原文与想法"), canUndo: false);
                },
                onDelete: () =>
                {
                    _podcastMarks.RemoveAll(m => m.Id == hit.Id);
                    SavePodcastMediaMarks(issue.Id);
                    DismissPodcastMediaCards();
                },
                onDismiss: DismissPodcastMediaCards);
            if (_podcastReaderViewport is not null)
                ThemeHelper.ApplyElevation(bar, _podcastReaderViewport, 14f);

            _podcastSelectionBarHost.Content = bar;
            _podcastSelectionBarHost.Visibility = Visibility.Visible;
        });
    }

    private async Task PromptEditPodcastMarkNoteAsync(PodcastIssue issue, MediaReaderMark mark)
    {
        if (_disposed || _shelf.WindowXamlRoot is not { } xr) return;
        string? next = await YYChrome.ShowPromptAsync(
            xr,
            _readerDarkTheme,
            "编辑想法",
            placeholder: "写下你的想法…",
            initialText: mark.Note ?? "",
            confirmText: "保存",
            cancelText: "取消",
            tint: _library.Prefs.Tint);
        if (next is null || _disposed) return;
        int idx = _podcastMarks.FindIndex(m => m.Id == mark.Id);
        if (idx >= 0)
        {
            _podcastMarks[idx] = _podcastMarks[idx] with { Note = string.IsNullOrWhiteSpace(next) ? null : next.Trim() };
            SavePodcastMediaMarks(issue.Id);
        }
        DismissPodcastMediaCards();
    }

    private void OnPodcastMediaWordTapped(ReaderWord word)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _renderedReaderIssue is not PodcastIssue issue) return;
            string w = (word.Text ?? "").Trim();
            if (w.Length == 0) return;
            string ctx = (word.Sentence ?? "").Trim();
            uint sentence = (uint)Math.Max(0, word.Start?.S ?? 0);
            ShowPodcastWordLookup(issue.Id, w, ctx, sentence);
        });
    }

    private void ShowPodcastWordLookup(string issueId, string rawWord, string contextSentence, uint sentence)
    {
        if (_podcastWordCardHost is null) return;
        _podcastActiveSelection = null;
        _podcastActiveMark = null;
        if (_podcastSelectionBarHost is not null)
        {
            _podcastSelectionBarHost.Content = null;
            _podcastSelectionBarHost.Visibility = Visibility.Collapsed;
        }
        var card = MediaReaderUiHelper.BuildWordLookupCard(
            _library,
            rawWord,
            contextSentence,
            bookId: issueId,
            section: 0,
            sentence: sentence,
            dark: _readerDarkTheme,
            onVocabChanged: () => _ = _mediaHost?.SyncVocabAsync(),
            onClose: DismissPodcastMediaCards);
        if (_podcastReaderViewport is not null)
            ThemeHelper.ApplyElevation(card, _podcastReaderViewport, 16f);

        _podcastWordCardHost.Content = card;
        _podcastWordCardHost.Visibility = Visibility.Visible;
    }

    private void OnPodcastMediaMarkRangeUpdated(ReaderMessage msg)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _renderedReaderIssue is not PodcastIssue issue) return;
            if (string.IsNullOrEmpty(msg.Id) || msg.Start is null || msg.End is null || string.IsNullOrWhiteSpace(msg.Text))
                return;
            int idx = _podcastMarks.FindIndex(m => m.Id == msg.Id);
            if (idx < 0) return;
            _podcastMarks[idx] = _podcastMarks[idx] with
            {
                Start = new TextPoint((uint)Math.Max(0, msg.Start.S), (uint)Math.Max(0, msg.Start.O)),
                End = new TextPoint((uint)Math.Max(0, msg.End.S), (uint)Math.Max(0, msg.End.O)),
                Text = msg.Text.Trim(),
            };
            SavePodcastMediaMarks(issue.Id);
        });
    }

    private void OnPodcastMediaKeyForwarded(ReaderMessage msg)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            bool ctrl = msg.Ctrl == true;
            string k = msg.Key ?? "";
            if (ctrl && (k is "f" or "F"))
            {
                OpenPodcastSearch();
                return;
            }
            if (!ctrl && k == "Escape")
            {
                if (HandlePodcastMediaEscape()) return;
                HandleKeyDown(VirtualKey.Escape);
                return;
            }
            if (!ctrl && (k == " " || msg.Code == "Space"))
            {
                HandleKeyDown(VirtualKey.Space);
                return;
            }
            if (!ctrl && k is "h" or "H")
            {
                if (OpenIssueId is string iid) _ = ClipCurrentTurnAsync(iid);
                return;
            }
            if (!ctrl && k is "i" or "I")
            {
                HandleKeyDown(VirtualKey.I);
                return;
            }
            if (!ctrl && k is "1" or "2" or "3" or "4" && _podcastActiveSelection is not null && _renderedReaderIssue is PodcastIssue iss)
            {
                MarkStyle[] styles = [MarkStyle.Yellow, MarkStyle.Blue, MarkStyle.Pink, MarkStyle.Wave];
                int idx = k[0] - '1';
                if (idx >= 0 && idx < styles.Length)
                    SavePodcastSelectionMark(iss, _podcastActiveSelection, styles[idx], null);
            }
        });
    }

    private void OnPodcastMediaCtrlWheelZoom(double deltaY)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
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

    private void OnPodcastMediaTranslationStateChanged()
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _podcastTranslateBtn is null) return;
            var p = ThemeHelper.Palette(_readerDarkTheme);
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            bool trOn = _mediaHost?.IsBilingualActive == true || _mediaHost?.IsTranslating == true;
            _podcastTranslateBtn.Foreground = ThemeHelper.Brush(trOn ? tint.Accent : p.T1);
            _podcastTranslateBtn.BorderBrush = ThemeHelper.Brush(trOn ? tint.Edge : p.Line);
        });
    }

    // ---------- Inline Search (`Ctrl+F`) ----------

    private void OpenPodcastSearch()
    {
        if (_disposed || _podcastListenOnly || _podcastSearchBarHost is null) return;
        _podcastSearchShown = true;
        if (_podcastSearchBarHost.Content is null)
        {
            var (bar, box, counter) = MediaReaderUiHelper.BuildSearchBar(
                _readerDarkTheme,
                _library.Prefs.Tint,
                onQueryChanged: q =>
                {
                    _podcastSearchQuery = q;
                    RecomputePodcastSearchHits();
                },
                onPrev: () => StepPodcastSearchHit(forward: false),
                onNext: () => StepPodcastSearchHit(forward: true),
                onClose: ClosePodcastSearch);
            if (_podcastReaderViewport is not null)
                ThemeHelper.ApplyElevation(bar, _podcastReaderViewport, 14f);
            _podcastSearchInputBox = box;
            _podcastSearchCounterTb = counter;
            _podcastSearchBarHost.Content = bar;
        }
        _podcastSearchBarHost.Visibility = Visibility.Visible;
        if (_podcastSearchBtn is not null)
        {
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            _podcastSearchBtn.Content = YYIcons.Make("search", 13, ThemeHelper.Brush(tint.Accent));
        }
        _podcastSearchInputBox?.Focus(FocusState.Programmatic);
        _podcastSearchInputBox?.SelectAll();
    }

    private void ClosePodcastSearch()
    {
        _podcastSearchShown = false;
        _podcastSearchQuery = "";
        _podcastSearchHits = [];
        _podcastActiveHitIndex = null;
        if (_podcastSearchBarHost is not null)
        {
            _podcastSearchBarHost.Content = null;
            _podcastSearchBarHost.Visibility = Visibility.Collapsed;
        }
        _podcastSearchInputBox = null;
        _podcastSearchCounterTb = null;
        _ = _mediaHost?.SetHitsAsync(null);
        if (_podcastSearchBtn is not null)
        {
            var p = ThemeHelper.Palette(_readerDarkTheme);
            _podcastSearchBtn.Content = YYIcons.Make("search", 13, ThemeHelper.Brush(p.T1));
        }
    }

    private void RecomputePodcastSearchHits()
    {
        string q = _podcastSearchQuery.Trim();
        if (q.Length == 0 || _mediaHost?.Document is null)
        {
            _podcastSearchHits = [];
            _podcastActiveHitIndex = null;
            if (_podcastSearchCounterTb is not null) _podcastSearchCounterTb.Text = "";
            _ = _mediaHost?.SetHitsAsync(null);
            return;
        }
        _podcastSearchHits = MediaReaderHTMLBuilder.FindSearchHits(_mediaHost.Document.Lines, q);
        if (_podcastSearchHits.Count == 0)
        {
            _podcastActiveHitIndex = null;
            if (_podcastSearchCounterTb is not null) _podcastSearchCounterTb.Text = "0/0";
            _ = _mediaHost.SetHitsAsync(q, null, null);
        }
        else
        {
            SelectPodcastSearchHit(0, seekAudio: false);
        }
    }

    private void SelectPodcastSearchHit(int index, bool seekAudio)
    {
        if (index < 0 || index >= _podcastSearchHits.Count || _mediaHost is null) return;
        _podcastActiveHitIndex = index;
        var hit = _podcastSearchHits[index];
        if (_podcastSearchCounterTb is not null)
            _podcastSearchCounterTb.Text = $"{index + 1}/{_podcastSearchHits.Count}";
        _ = _mediaHost.SetHitsAsync(_podcastSearchQuery.Trim(), hit.LineIndex, hit.Nth);
        _ = _mediaHost.ScrollToSentenceAsync(hit.LineIndex, animated: true, align: "third", markAuto: true);
        if (seekAudio && _renderedReaderIssue is PodcastIssue issue)
            JumpToPodcastMediaLine(issue, hit.LineIndex);
    }

    private void StepPodcastSearchHit(bool forward)
    {
        if (_podcastSearchHits.Count == 0) return;
        int cur = _podcastActiveHitIndex ?? (forward ? -1 : _podcastSearchHits.Count);
        int next = (cur + (forward ? 1 : -1) + _podcastSearchHits.Count) % _podcastSearchHits.Count;
        SelectPodcastSearchHit(next, seekAudio: true);
    }

    // ---------- Transcript-Grounded Companion Q&A ----------

    private string CurrentPodcastTranscriptWindow()
    {
        if (_readerSentences.Length == 0)
            return _renderedReaderIssue?.Title ?? "";
        int idx = Math.Clamp(_readerTurnIdx, 0, _readerSentences.Length - 1);
        int lo = Math.Max(0, idx - 5);
        int hi = Math.Min(_readerSentences.Length - 1, idx + 5);
        var sb = new System.Text.StringBuilder();
        for (int i = lo; i <= hi; i++)
        {
            var s = _readerSentences[i];
            if (!string.IsNullOrEmpty(s.SkipReason)) continue;
            if (!string.IsNullOrWhiteSpace(s.Speaker))
                sb.Append(s.Speaker.Trim()).Append("：");
            sb.AppendLine((s.TextOrig ?? "").Trim());
        }
        return sb.ToString().Trim();
    }

    private async Task OpenPodcastCompanionDialogAsync(string? initialQuote)
    {
        if (_disposed || _shelf.WindowXamlRoot is not { } xr || _renderedReaderIssue is not PodcastIssue issue)
            return;
        await MediaReaderUiHelper.ShowCompanionDialogAsync(
            xr,
            _library,
            mediaTitle: issue.Title,
            subtitle: issue.ShowTitle,
            transcriptWindow: CurrentPodcastTranscriptWindow(),
            initialQuote: initialQuote,
            usageSource: UsageSource.Companion,
            dark: _readerDarkTheme);
    }
}
