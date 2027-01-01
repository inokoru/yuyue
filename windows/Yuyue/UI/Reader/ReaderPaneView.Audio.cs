using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Speech;
using Yuyue.UI.Controls;
using Yuyue.UI.Shell;
using Yuyue.UI.Theatre;

namespace Yuyue.UI.Reader;

public sealed partial class ReaderPaneView : IMiniPlayerSource
{
    private int _speakingSentence = -1;
    private (uint Section, int Sentence, int DurMs, int ElapsedMs, bool Playing, int[]? Words)? _pendingPairedActive;
    private (uint Section, int Sentence)? _sleepArmedSpot;
    private bool _sleepStopAtPageEnd;
    private int _sleepEndPageTarget = -1;
    private string? _pairedTimelineSignature;

    // IMiniPlayerSource implementation
    string IMiniPlayerSource.SourceId => $"reader:{_bookId}";
    string IMiniPlayerSource.Title => _detail?.Summary.Title ?? "";
    string IMiniPlayerSource.Subtitle => _speakingSentence >= 0 && _speakingSentence < _currentSentences.Count
        ? _currentSentences[_speakingSentence]
        : ResolveCurrentChapterTitle();
    string? IMiniPlayerSource.CoverPath => _detail?.Summary.CoverPath;
    bool IMiniPlayerSource.IsPlaying => _audio?.IsPlaying == true;
    double IMiniPlayerSource.ProgressRatio => _currentSentences.Count > 0
        ? Math.Clamp((double)(_speakingSentence + 1) / _currentSentences.Count, 0.0, 1.0)
        : 0.0;
    double IMiniPlayerSource.PlaybackRate => _audio?.Rate ?? 1.0;

    public event Action? StateChanged;

    private void InitAudioPlayer()
    {
        _audio = new AudioPlayer(_library);
        _audio.SetBookContext(_bookId, _detail.Summary.Language);
        _audio.SetVoice(_library.Prefs.GetVoiceForLanguage(_detail.Summary.Language));
        _audio.SetRate(_library.Prefs.SpeechRate);
        _audio.StepBySentence = _library.Prefs.StepBySentence;
        App.CurrentApp.BindAudioClaimOwner(_audio, this);

        _audio.SentenceStarted += OnAudioSentenceStarted;
        _audio.SentenceCompleted += OnAudioSentenceCompleted;
        _audio.SentenceProgressSynced += OnAudioSentenceProgressSynced;
        _audio.PlayStateChanged += OnAudioPlayStateChanged;
        _audio.SectionFinished += OnAudioSectionFinished;
        _audio.PreviousSectionRequested += OnAudioPreviousSectionRequested;
        _audio.SynthesisError += OnAudioSynthesisError;
        _audio.SleepStateChanged += OnAudioSleepStateChanged;
        _audio.SleepStopped += OnAudioSleepStopped;
        _audio.PairedSentenceActive += OnAudioPairedSentenceActive;
        _audio.MarkHeardRequested += OnAudioMarkHeardRequested;
        _audio.SmartRewound += OnAudioSmartRewound;
        _audio.VolumeChanged += OnAudioVolumeChanged;
        BuildRateFlyout();
        BuildVolumeFlyout();

        // Attach paired human audiobook if configured (locally aligned or synced via Core.Listening)
        RefreshPairedRecording(pushOverlays: false);
        _library.Sync.LibraryChanged += OnSyncLibraryChanged;
        _library.Kosync.ProgressChanged += OnKosyncProgressChanged;
        _library.AudiobookWork.StatusChanged += OnAudiobookWorkStatusChanged;
        _library.AudiobookWork.TimingsChanged += OnAudiobookTimingsChanged;
        TheatreWorker.Shared.Updated += OnTheatreWorkerUpdated;
    }

    private void OnTheatreWorkerUpdated(string _)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            UpdateFloatingBarContent();
        });
    }

    private (string Avatar, string ColorHex, string Name, string Direction)? ResolveActiveCastSpeakerInfo()
    {
        if (_disposed || _audio is null || _speakingSentence < 0) return null;
        CastConfig cfg;
        try { cfg = _library.Core.CastConfig(_bookId); }
        catch { return null; }
        if (!cfg.Enabled || cfg.Mode == CastMode.Off) return null;

        string? audioRole = _audio.SpeakerForSentence(_speakingSentence);
        BubbleLine? bubble = null;
        foreach (var b in _sectionBubbles)
        {
            if ((int)b.First <= _speakingSentence && _speakingSentence <= (int)b.Last)
            {
                bubble = b;
                break;
            }
        }

        string? roleName = !string.IsNullOrWhiteSpace(audioRole) ? audioRole : bubble?.Who;
        if (string.IsNullOrWhiteSpace(roleName))
        {
            if (cfg.Mode == CastMode.DualVoice)
                return ("旁", "#797B82", L10n.T("旁白"), "");
            return null;
        }

        string avatar = !string.IsNullOrWhiteSpace(bubble?.Avatar) ? bubble!.Avatar : roleName[..1];
        string hex = !string.IsNullOrWhiteSpace(bubble?.Color)
            ? bubble!.Color
            : CastUiHelper.DeterministicSpeakerHex(bubble?.RoleId, roleName);
        string dir = bubble?.Direction ?? "";
        return (avatar, hex, roleName, dir);
    }

    private async Task OpenTheatreExperienceAsync()
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr) return;
        var worker = TheatreWorker.Shared;
        if (!worker.IsBusy(_bookId, _currentSection))
        {
            try
            {
                if (_library.Core.TheatreEpisode(_bookId, _currentSection) is { Status: TheatreStatus.Ready })
                {
                    App.CurrentApp.OpenTheatreTab(_bookId, _currentSection, 0, autoPlay: false);
                    return;
                }
            }
            catch { }
        }

        string defaultNar = _library.Prefs.GetVoiceForLanguage(_detail.Summary.Language) ?? "";
        await TheatreStudioDialog.ShowAsync(
            xr,
            _ownerWindow,
            _library,
            _detail,
            _currentSection,
            defaultNar,
            onOpenCastPane: () => OpenRightPane("cast"),
            onOpenTheatreTab: (sec, scIdx) => App.CurrentApp.OpenTheatreTab(_bookId, sec, scIdx, autoPlay: true));
    }

    private StackPanel BuildListenCastAndTheatreCard(
        bool pDark,
        YYPalette p,
        YYTintColors tc,
        Action closeFlyout,
        Action requestRefresh)
    {
        var wrap = new StackPanel { Spacing = 8 };
        var fg1 = ThemeHelper.Brush(p.T1);
        var fg2 = ThemeHelper.Brush(p.T2);
        var fg3 = ThemeHelper.Brush(p.T3);
        var green = CastUiHelper.SemanticGreen(pDark);

        CastConfig castCfg;
        try { castCfg = _library.Core.CastConfig(_bookId); }
        catch { castCfg = new CastConfig(false, CastMode.Off, "cloud_director", null, null, false); }

        CastCharacter[] castChars;
        try { castChars = _library.Core.CastCharacters(_bookId, _currentSection); }
        catch { castChars = []; }

        string lang = string.IsNullOrWhiteSpace(_detail.Summary.Language) ? "zh-Hans" : _detail.Summary.Language;
        var allVoices = AudioPlayer.GetAllVoiceOptions(_library, _bookId);

        // 1. Cast card container (3-mode segmented bar + active mode summary / live attribution)
        var castCardStack = new StackPanel { Spacing = 8 };

        string curModeKey = castCfg.Mode switch
        {
            CastMode.DualVoice => "dual",
            CastMode.Troupe => "troupe",
            _ => "off",
        };
        var modeSeg = YYChrome.MakeSegmentedBar(
            [("off", "单声"), ("dual", "旁白对白"), ("troupe", "全角色")],
            curModeKey,
            key =>
            {
                var nextMode = key switch
                {
                    "dual" => CastMode.DualVoice,
                    "troupe" => CastMode.Troupe,
                    _ => CastMode.Off,
                };
                var nextCfg = castCfg with { Mode = nextMode, Enabled = nextMode != CastMode.Off };
                try { _library.Core.CastSetConfig(_bookId, nextCfg); } catch { }
                if (nextMode == CastMode.Troupe)
                    CastScriptWorker.EnsureAttributed(_library, _bookId, _currentSection, prefetchNext: true, userInitiated: true);
                _audio.InvalidateRolesAndSpeakers();
                CastScriptWorker.NotifyUpdated(_bookId);
                UpdateTtsBarVisuals();
                UpdateFloatingBarContent();
                requestRefresh();
            },
            pDark,
            fontSize: 11,
            height: 26,
            stretch: true);
        AutomationProperties.SetAutomationId(modeSeg, "yy.listen.castMode");
        castCardStack.Children.Add(modeSeg);

        if (castCfg.Mode == CastMode.DualVoice)
        {
            var narV = CastUiHelper.ResolveVoice(_library, allVoices, "nar", lang, castCfg, castChars);
            var dlgV = CastUiHelper.ResolveVoice(_library, allVoices, "__dual__", lang, castCfg, castChars);
            var rowG = new Grid { ColumnSpacing = 8 };
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var txtS = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            txtS.Children.Add(new TextBlock { Text = L10n.T("旁白与对白"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = fg1 });
            txtS.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.Tr(
                    $"旁白 {CastUiHelper.CleanVoiceTitle(narV)} · 对白 {CastUiHelper.CleanVoiceTitle(dlgV)}",
                    $"Narrator {CastUiHelper.CleanVoiceTitle(narV)} · Dialogue {CastUiHelper.CleanVoiceTitle(dlgV)}"),
                FontSize = 10.5,
                Foreground = fg2,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            rowG.Children.Add(txtS);

            var rightC = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            rightC.Children.Add(new TextBlock { Text = L10n.T("演员表"), FontSize = 11, Foreground = fg2 });
            rightC.Children.Add(YYIcons.Make("chevron-right", 10, fg3));
            Grid.SetColumn(rightC, 1);
            rowG.Children.Add(rightC);

            var dualBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = double.NaN,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(4, 6, 4, 6),
                Content = rowG,
            };
            AutomationProperties.SetAutomationId(dualBtn, "yy.listen.openCast");
            dualBtn.Click += (_, _) => { closeFlyout(); OpenRightPane("cast"); };
            castCardStack.Children.Add(dualBtn);
        }
        else if (castCfg.Mode == CastMode.Troupe)
        {
            var active = castChars.Where(c => c.LinesHere > 0).OrderByDescending(c => c.LinesHere).ToArray();
            string names = string.Join("、", active.Take(4).Select(c => c.Name)) + (active.Length > 4 ? L10n.T(" 等") : "");
            var st = CastScriptWorker.GetState(_bookId);
            bool running = st.Running;
            string? errMsg = !running && !string.IsNullOrWhiteSpace(st.ErrorMessage) ? st.ErrorMessage : null;
            string? runDetail = running
                ? (active.Length == 0
                    ? L10n.T("正在分析本章对白，角色将逐一出现")
                    : st.TotalQuotes > 0
                        ? L10n.Tr($"已发现 {active.Length} 位 · 匹配 {st.AppliedQuotes} / {st.TotalQuotes} 句", $"Found {active.Length} · {st.AppliedQuotes} / {st.TotalQuotes} lines")
                        : names)
                : null;

            var outerRow = new Grid { ColumnSpacing = 6 };
            outerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            outerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var mainG = new Grid { ColumnSpacing = 8 };
            mainG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            mainG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            mainG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            if (running && active.Length == 0)
            {
                mainG.Children.Add(new ProgressRing { IsActive = true, Width = 18, Height = 18, Foreground = fg2, VerticalAlignment = VerticalAlignment.Center });
            }
            else
            {
                var avStrip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = -5, VerticalAlignment = VerticalAlignment.Center };
                if (active.Length == 0)
                    avStrip.Children.Add(CastUiHelper.CreateGhostAvatar("旁", 24, false, p));
                else
                    foreach (var ch in active.Take(4))
                        avStrip.Children.Add(CastUiHelper.CreateAvatarCircle(ch.Avatar, ch.Color, 24, false, pDark));
                mainG.Children.Add(avStrip);
            }

            var txtS = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            string headline = running
                ? (active.Length == 0
                    ? L10n.T("正在识别本章角色…")
                    : L10n.Tr($"识别中 · 已发现 {active.Length} 位角色", $"Identifying · {active.Length} roles"))
                : (active.Length == 0
                    ? L10n.T("全角色朗读")
                    : L10n.Tr($"本章 {active.Length} 位出场角色", $"{active.Length} roles in chapter"));
            txtS.Children.Add(L10n.Skip(new TextBlock { Text = headline, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = fg1, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
            txtS.Children.Add(L10n.Skip(new TextBlock
            {
                Text = errMsg ?? runDetail ?? (active.Length == 0 ? L10n.T("点右侧查看或分配角色声音") : names),
                FontSize = 10.5,
                Foreground = errMsg is not null ? ThemeHelper.Brush(p.Danger) : fg2,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            Grid.SetColumn(txtS, 1);
            mainG.Children.Add(txtS);

            if (errMsg is null)
            {
                var rightC = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                rightC.Children.Add(new TextBlock { Text = L10n.T("演员表"), FontSize = 11, Foreground = fg2 });
                rightC.Children.Add(YYIcons.Make("chevron-right", 10, fg3));
                Grid.SetColumn(rightC, 2);
                mainG.Children.Add(rightC);
            }

            var troupeBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                Height = double.NaN,
                MinHeight = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                VerticalContentAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(4, 6, 4, 6),
                Content = mainG,
            };
            AutomationProperties.SetAutomationId(troupeBtn, "yy.listen.openCast");
            troupeBtn.Click += (_, _) => { closeFlyout(); OpenRightPane("cast"); };
            outerRow.Children.Add(troupeBtn);

            if (errMsg is not null)
            {
                var retryBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("重试"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.Danger),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                retryBtn.Click += (_, _) =>
                {
                    CastScriptWorker.EnsureAttributed(_library, _bookId, _currentSection, prefetchNext: true, userInitiated: true);
                    requestRefresh();
                };
                Grid.SetColumn(retryBtn, 1);
                outerRow.Children.Add(retryBtn);
            }

            castCardStack.Children.Add(outerRow);
        }
        else
        {
            string curVoiceName = _audio?.VoiceName ?? L10n.T("默认");
            var voiceRowG = new Grid { ColumnSpacing = 8 };
            voiceRowG.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            voiceRowG.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            voiceRowG.Children.Add(new TextBlock
            {
                Text = L10n.T("朗读声音"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = fg1,
                VerticalAlignment = VerticalAlignment.Center,
            });
            var vr = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            vr.Children.Add(L10n.Skip(new TextBlock
            {
                Text = string.IsNullOrWhiteSpace(curVoiceName) ? L10n.T("默认") : curVoiceName,
                FontSize = 11.5,
                FontWeight = FontWeights.Medium,
                Foreground = fg2,
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 140,
            }));
            vr.Children.Add(YYIcons.Make("chevron-right", 10, fg3));
            Grid.SetColumn(vr, 1);
            voiceRowG.Children.Add(vr);

            var vBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Height = 30,
                MinHeight = 30,
                Padding = new Thickness(4, 0, 4, 0),
                Content = voiceRowG,
            };
            vBtn.Click += (_, _) =>
            {
                closeFlyout();
                DispatcherQueue.TryEnqueue(() =>
                {
                    if (!_disposed) TtsVoice_Click(FloatMoreBtn, new RoutedEventArgs());
                });
            };
            castCardStack.Children.Add(vBtn);
        }

        wrap.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Inset),
            Padding = new Thickness(8, 7, 8, 7),
            Child = castCardStack,
        });

        // 2. Standalone 声剧 (Audio Drama) entry card
        TheatreEpisode? curEp = null;
        try { curEp = _library.Core.TheatreEpisode(_bookId, _currentSection); } catch { }
        string? busyText = TheatreWorker.Shared.BackgroundStatusText(_bookId, _currentSection);
        bool isReady = curEp?.Status == TheatreStatus.Ready;
        int sceneCnt = curEp?.Scenes.Length ?? 0;

        string subText = busyText is not null
            ? L10n.Tr($"后台生成中 · {busyText}", $"Generating · {busyText}")
            : isReady
                ? L10n.Tr($"已就绪 · {sceneCnt} 段", $"Ready · {sceneCnt} scenes")
                : L10n.T("本章未生成 · 改编为多人演绎");
        string actText = busyText is not null ? L10n.T("看进度") : isReady ? L10n.T("去收听") : L10n.T("生成");

        var thGrid = new Grid { ColumnSpacing = 9 };
        thGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        thGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        thGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        thGrid.Children.Add(new Border
        {
            Width = 30,
            Height = 30,
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Child = YYIcons.Make("headphones", 13.5, fg1),
        });

        var thTxt = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var thTitleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        thTitleRow.Children.Add(new TextBlock { Text = L10n.T("声剧"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = fg1 });
        if (isReady)
        {
            thTitleRow.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(4),
                Background = ThemeHelper.Brush(CastUiHelper.WithAlpha(green, pDark ? (byte)36 : (byte)26)),
                Padding = new Thickness(5, 1, 5, 1),
                Child = new TextBlock { Text = L10n.T("已就绪"), FontSize = 9.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(green) },
            });
        }
        thTxt.Children.Add(thTitleRow);
        thTxt.Children.Add(L10n.Skip(new TextBlock { Text = subText, FontSize = 10.5, Foreground = fg2, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis }));
        Grid.SetColumn(thTxt, 1);
        thGrid.Children.Add(thTxt);

        var thAct = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        thAct.Children.Add(L10n.Skip(new TextBlock { Text = actText, FontSize = 11, FontWeight = FontWeights.Medium, Foreground = fg1 }));
        thAct.Children.Add(YYIcons.Make("chevron-right", 10, fg3));
        Grid.SetColumn(thAct, 2);
        thGrid.Children.Add(thAct);

        var thBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(9, 7, 9, 7),
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Inset),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = thGrid,
        };
        AutomationProperties.SetAutomationId(thBtn, "yy.listen.openTheatre");
        thBtn.Click += (_, _) =>
        {
            closeFlyout();
            _ = OpenTheatreExperienceAsync();
        };
        wrap.Children.Add(thBtn);

        return wrap;
    }

    private void OnSyncLibraryChanged()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) RefreshPairedRecording(pushOverlays: true);
        });
    }

    private void OnKosyncProgressChanged()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var p = ThemeHelper.Palette(dark);
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
            CheckElsewhereProgress(p, tc);
        });
    }

    private void OnAudiobookWorkStatusChanged(AudiobookWorkStatus status)
    {
        if (_disposed || status.Phase != AudiobookWorkPhase.Done) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) RefreshPairedRecording(pushOverlays: true);
        });
    }

    private void OnAudiobookTimingsChanged(string recordingId)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) RefreshPairedRecording(pushOverlays: true);
        });
    }

    private void RefreshPairedRecording(bool pushOverlays)
    {
        if (_disposed || _audio is null) return;
        try
        {
            var (pair, synced, map) = AudiobookWork.ResolvePairedTimelineForBook(_library.Core, _bookId);
            if (pair is null)
            {
                if (_pairedTimelineSignature == "none") return;
                _pairedTimelineSignature = "none";
                _pairedAudioBookId = null;
                _pairedMap = null;
                _audio.SetPairedRecording(null, null, null, useRecording: false);
                if (pushOverlays && _pager.IsInitialized)
                {
                    _ = _pager.Current.SetUnreadAsync(null, null);
                    _ = _pager.Current.SetFlagAsync(null);
                }
                return;
            }

            AudioRecording? rec = null;
            try { rec = _library.Core.AudioRecording(pair.Recording); } catch { }

            string sig = rec is { Files.Length: > 0 }
                ? $"{rec.Files.Length}|{AudiobookWork.BuildTimelineFingerprint(pair.Recording, synced, map)}"
                : "none";
            if (sig == _pairedTimelineSignature) return;
            _pairedTimelineSignature = sig;

            if (rec is not null && rec.Files.Length > 0)
            {
                _pairedAudioBookId = pair.Recording;
                _pairedMap = map;
                bool hasTimeline = map is not null && (map.Rows.Length > 0 || synced is { Sentences.Length: > 0 });
                _audio.SetPairedRecording(pair.Recording, rec, map, useRecording: hasTimeline);
                if (pushOverlays && _pager.IsInitialized)
                {
                    if (_pairedMap is not null)
                    {
                        var secRows = _pairedMap.Rows.Where(r => r.Section == _currentSection).ToArray();
                        var unread = secRows.Where(r => r.By == SyncBy.Unread).Select(r => (int)r.Sentence).ToArray();
                        _ = _pager.Current.SetUnreadAsync(unread.Length > 0 ? unread : null, unread.Length > 0 ? L10n.Tr("录音略过", "Unread in audio") : null);
                        var unsure = secRows.Where(r => r.By == SyncBy.Spread || r.Conf < 90).Select(r => (int)r.Sentence).OrderBy(x => x).ToArray();
                        _ = unsure.Length > 0 ? _pager.Current.SetFlagAsync(unsure[0], unsure[^1]) : _pager.Current.SetFlagAsync(null);
                    }
                    else
                    {
                        _ = _pager.Current.SetUnreadAsync(null, null);
                        _ = _pager.Current.SetFlagAsync(null);
                    }
                }
            }
            else
            {
                _pairedAudioBookId = null;
                _pairedMap = null;
                _audio.SetPairedRecording(null, null, null, useRecording: false);
            }
        }
        catch { }
    }

    private uint _captionTransSection = uint.MaxValue;
    private List<(int Last, string Text)> _captionSectionTranslations = [];

    private void CacheSectionTranslationsForCaption(uint section, IEnumerable<(int Last, string Text)> items)
    {
        _captionTransSection = section;
        _captionSectionTranslations = items.OrderBy(x => x.Last).ToList();
    }

    private string ResolveSentenceTranslationForCaption(int sentenceIdx)
    {
        if (_captionTransSection != _currentSection || _captionSectionTranslations.Count == 0)
            return "";
        foreach (var (last, text) in _captionSectionTranslations)
        {
            if (sentenceIdx <= last)
                return text;
        }
        return "";
    }

    private void OnAudioSentenceStarted(int idx, int durMs, bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || idx != _audio.CurrentSentence) return;
            if (_sleepStopAtPageEnd && _sleepEndPageTarget >= 0 && _layout is not null && _layout.PageOf(idx) > _sleepEndPageTarget)
            {
                _sleepStopAtPageEnd = false;
                _sleepEndPageTarget = -1;
                var armed = _sleepArmedSpot ?? (_currentSection, CurrentReadingSentence());
                _sleepArmedSpot = null;
                _audio.Pause();
                ReaderRecapAndSleepHelper.RememberSleepStop(_library, _bookId, armed.Section, armed.Sentence);
                try { _library.AddBookmark(_bookId, _currentSection, (uint)Math.Max(0, CurrentReadingSentence())); } catch { }
                ShowReaderAlert("本页读完已自动暂停");
                ApplyPaperAndChrome();
                return;
            }
            bool sentenceChanged = _speakingSentence != idx;
            _speakingSentence = idx;
            if (_pager.IsInitialized)
            {
                _ = _pager.Current.SetActiveAsync(idx, durMs, 0, playing);
                if (_ttsFollowPage && EffectiveLayoutMode == LayoutMode.Scrolled && sentenceChanged)
                    _ = _pager.Current.ScrollToSentenceAsync(idx, animated: !_library.Prefs.GlobalEinkMode, align: "third");
            }
            if (idx >= 0 && idx < _currentSentences.Count)
            {
                var speakerInfo = ResolveActiveCastSpeakerInfo();
                string rawSent = _currentSentences[idx];
                if (speakerInfo is { } spInfo)
                {
                    string dirPart = string.IsNullOrWhiteSpace(spInfo.Direction) ? "" : $" · {spInfo.Direction}";
                    TtsLiveSentenceText.Text = $"「{spInfo.Name}{dirPart}」{rawSent}";
                }
                else
                {
                    TtsLiveSentenceText.Text = rawSent;
                }
                string prevTxt = idx > 0 ? _currentSentences[idx - 1] : "";
                string nextTxt = idx + 1 < _currentSentences.Count ? _currentSentences[idx + 1] : "";
                var cap = DesktopCaptionService.Shared;
                cap.ClearSourceActions();
                cap.OnMarkHeard = () => { if (!_disposed) MarkHeardSentence(idx); };
                cap.OnSeekLine = targetIdx =>
                {
                    if (_disposed || targetIdx < 0 || targetIdx >= _currentSentences.Count) return;
                    StartListenFromSentence(targetIdx);
                };
                double effRate = Math.Max(0.5, _audio?.Rate ?? 1.0);
                int remChars = 0;
                for (int ri = idx; ri < _currentSentences.Count; ri++)
                    remChars += Math.Max(4, _currentSentences[ri].Length);
                int remSec = Math.Max(1, (int)Math.Round(remChars * 0.21 / effRate));
                cap.UpdatePlayback(
                    new CaptionLiveLine(
                        Source: CaptionSourceKind.Book,
                        BookId: _bookId,
                        BookTitle: _detail?.Summary.Title ?? "",
                        ChapterTitle: ResolveCurrentChapterTitle(),
                        Text: _currentSentences[idx],
                        PrevText: prevTxt,
                        NextText: nextTxt,
                        Translation: ResolveSentenceTranslationForCaption(idx),
                        SeqLabel: $"{idx + 1:00} / {Math.Max(1, _currentSentences.Count):00}",
                        LineIndex: idx,
                        Author: _detail?.Summary.Authors.FirstOrDefault() ?? "",
                        CoverPath: _detail?.Summary.CoverPath,
                        TotalLines: _currentSentences.Count,
                        RemainingSeconds: remSec),
                    durationMs: durMs > 0 ? durMs : Math.Max(1200.0, _currentSentences[idx].Length * 210.0),
                    elapsedMs: 0,
                    playing: playing,
                    rate: effRate);
            }
            RefreshSleepCountdown();
            UpdateFloatingBarContent();
            StateChanged?.Invoke();
        });
    }

    private void OnAudioSentenceCompleted(uint sec, int idx)
    {
        if (_disposed || _companionReturnSpot is not null || idx < 0) return;
        _lastHeardSpot = new Position(sec, (uint)idx);
        int epoch = Volatile.Read(ref _textRevisionEpoch);
        string bookId = _bookId;
        var uiQueue = DispatcherQueue;
        ChainFlushWork(() =>
        {
            if (Volatile.Read(ref _textRevisionEpoch) != epoch) return;
            string rev = _library.Core.BookTextRevision(bookId).Digest;
            if (string.IsNullOrEmpty(rev)) return;
            var sents = _library.Core.Sentences(bookId, sec);
            if (idx >= sents.Length) return;
            string text = sents[idx];
            if (string.IsNullOrEmpty(text) || Volatile.Read(ref _textRevisionEpoch) != epoch) return;
            var span = new TextSpan(sec, new TextPoint((uint)idx, 0), new TextPoint((uint)idx, (uint)text.Length));
            _library.Core.RecordHeardSpans(bookId, rev, [span]);
            uiQueue.TryEnqueue(() =>
            {
                if (!_disposed && Volatile.Read(ref _textRevisionEpoch) == epoch && string.IsNullOrEmpty(_textRevisionDigest))
                    _textRevisionDigest = rev;
            });
        });
    }

    private void OnAudioSentenceProgressSynced(int idx, int durMs, int elapsedMs, bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || idx != _audio.CurrentSentence) return;
            _speakingSentence = idx;
            if (_pager.IsInitialized)
                _ = _pager.Current.SetActiveAsync(idx, durMs, elapsedMs, playing);
            double fallbackDur = idx >= 0 && idx < _currentSentences.Count
                ? Math.Max(1200.0, _currentSentences[idx].Length * 210.0)
                : 1500.0;
            DesktopCaptionService.Shared.SyncProgress(
                CaptionSourceKind.Book,
                durationMs: durMs > 0 ? durMs : fallbackDur,
                elapsedMs: elapsedMs,
                playing: playing,
                rate: _audio?.Rate);
        });
    }

    private void OnAudioPairedSentenceActive(uint sec, int idx, int durMs, int elapsedMs, bool playing, int[]? words)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (sec != _currentSection)
            {
                if (!_ttsFollowPage) return;
                _speakingSentence = idx;
                _pendingPairedActive = (sec, idx, durMs, elapsedMs, playing, words);
                _pendingJumpSentence = Math.Max(0, idx);
                _pendingEndOfSection = false;
                LoadSection(sec);
                StateChanged?.Invoke();
                return;
            }
            bool sentenceChanged = _speakingSentence != idx;
            _pendingPairedActive = null;
            _speakingSentence = idx;
            if (_pager.IsInitialized)
            {
                _ = _pager.Current.SetActiveAsync(idx, durMs, elapsedMs, playing, words);
                if (_ttsFollowPage && EffectiveLayoutMode == LayoutMode.Scrolled && sentenceChanged)
                    _ = _pager.Current.ScrollToSentenceAsync(idx, animated: !_library.Prefs.GlobalEinkMode, align: "third");
            }
            if (idx >= 0 && idx < _currentSentences.Count)
            {
                var speakerInfo = ResolveActiveCastSpeakerInfo();
                string rawSent = _currentSentences[idx];
                if (speakerInfo is { } spInfo)
                {
                    string dirPart = string.IsNullOrWhiteSpace(spInfo.Direction) ? "" : $" · {spInfo.Direction}";
                    TtsLiveSentenceText.Text = $"「{spInfo.Name}{dirPart}」{rawSent}";
                }
                else
                {
                    TtsLiveSentenceText.Text = rawSent;
                }
                string prevTxt = idx > 0 ? _currentSentences[idx - 1] : "";
                string nextTxt = idx + 1 < _currentSentences.Count ? _currentSentences[idx + 1] : "";
                var cap = DesktopCaptionService.Shared;
                cap.ClearSourceActions();
                cap.OnMarkHeard = () => { if (!_disposed) MarkHeardSentence(idx); };
                cap.OnSeekLine = targetIdx =>
                {
                    if (_disposed || targetIdx < 0 || targetIdx >= _currentSentences.Count) return;
                    StartListenFromSentence(targetIdx);
                };
                double effRate = Math.Max(0.5, _audio?.Rate ?? 1.0);
                int remChars = 0;
                for (int ri = idx; ri < _currentSentences.Count; ri++)
                    remChars += Math.Max(4, _currentSentences[ri].Length);
                int remSec = Math.Max(1, (int)Math.Round(remChars * 0.21 / effRate));
                cap.UpdatePlayback(
                    new CaptionLiveLine(
                        Source: CaptionSourceKind.Book,
                        BookId: _bookId,
                        BookTitle: _detail?.Summary.Title ?? "",
                        ChapterTitle: ResolveCurrentChapterTitle(),
                        Text: _currentSentences[idx],
                        PrevText: prevTxt,
                        NextText: nextTxt,
                        Translation: ResolveSentenceTranslationForCaption(idx),
                        SeqLabel: $"{idx + 1:00} / {Math.Max(1, _currentSentences.Count):00}",
                        LineIndex: idx,
                        Author: _detail?.Summary.Authors.FirstOrDefault() ?? "",
                        CoverPath: _detail?.Summary.CoverPath,
                        TotalLines: _currentSentences.Count,
                        RemainingSeconds: remSec),
                    durationMs: durMs > 0 ? durMs : Math.Max(1200.0, _currentSentences[idx].Length * 210.0),
                    elapsedMs: elapsedMs,
                    playing: playing,
                    rate: effRate);
            }
            RefreshSleepCountdown();
            UpdateFloatingBarContent();
            StateChanged?.Invoke();
        });
    }

    private void OnAudioPlayStateChanged(bool playing)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (playing)
            {
                _autoPage.Stop();
                if (_alertIsPersistentAudioError) DismissReaderAlert();
                App.CurrentApp.ClaimAudioPlayback(this, () => _audio.Pause());
                App.CurrentApp.SetActiveMiniPlayerSource(this);
            }
            _library.SystemIntegration.SetAudioPlaying(this, playing, _detail.Summary.Title, ToggleListenPlayback);
            DesktopCaptionService.Shared.SetPlaying(playing, CaptionSourceKind.Book);
            if (_pager.IsInitialized && _speakingSentence >= 0 && !_audio.PausedAtSentenceEnd)
                _ = _pager.Current.SetPlayingAsync(playing);
            bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
            ListenBtn.Content = YYIcons.Make("headphones", 14.5, IsAudioPlaying ? ThemeHelper.Brush(tc.Accent) : ThemeHelper.Brush(CurrentPaperChrome?.Ink2 ?? ThemeHelper.Palette(pDark).T2));
            UpdateTtsPlayPauseButton();
            TtsVoiceLabel.Text = _audio.VoiceName;
            RefreshSleepCountdown();
            UpdateFloatingBarContent();
            StateChanged?.Invoke();
        });
    }

    private void OnAudioSectionFinished()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (_sleepStopAtPageEnd)
            {
                _sleepStopAtPageEnd = false;
                _sleepEndPageTarget = -1;
                var armed = _sleepArmedSpot ?? (_currentSection, CurrentReadingSentence());
                _sleepArmedSpot = null;
                ReaderRecapAndSleepHelper.RememberSleepStop(_library, _bookId, armed.Section, armed.Sentence);
                try { _library.AddBookmark(_bookId, _currentSection, (uint)Math.Max(0, CurrentReadingSentence())); } catch { }
                ShowReaderAlert("本页读完已自动暂停");
                ApplyPaperAndChrome();
                return;
            }
            if (_library.NextSection(_bookId, _currentSection, speech: true) is uint next)
            {
                _autoListenOnReady = true;
                _ttsFollowPage = true;
                _pendingEndOfSection = false;
                LoadSection(next);
            }
            else
            {
                ShowReaderAlert("本书已朗读完毕");
                _ttsSessionActive = false;
                DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Book);
                SyncBottomChromeMode();
                SyncReaderStepMode();
                UpdateFloatingBarContent();
            }
        });
    }

    private void OnAudioPreviousSectionRequested()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (_library.PreviousSection(_bookId, _currentSection, speech: true) is uint prev)
            {
                _autoListenOnReady = true;
                _ttsFollowPage = true;
                _pendingEndOfSection = false;
                LoadSection(prev);
            }
        });
    }

    private void OnAudioSynthesisError(string err)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            ShowReaderAlert(
                $"朗读遇到问题：{err}",
                actionLabel: "重试",
                action: () =>
                {
                    if (_disposed) return;
                    if (_audio.IsUsingPairedRecording) _audio.Resume();
                    else if (_audio.CurrentSentence >= 0) _audio.ReplayCurrent();
                    else StartListenFromCurrentPage();
                },
                seconds: 0);
            _alertIsPersistentAudioError = true;
        });
    }

    private void OnAudioSmartRewound(int sentenceIndex)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            ShowReaderAlert("已为你回退一句，接上暂停前的语境");
        });
    }

    private void OnAudioSleepStateChanged()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            string? sleepTag = FormatActiveSleepTag();
            if (sleepTag is not null && _sleepTagText is not null)
            {
                if (_sleepTagText.Text != sleepTag)
                    _sleepTagText.Text = sleepTag;
                UpdateFloatingBarContent();
            }
            else
            {
                ApplyPaperAndChrome();
            }
        });
    }

    private void OnAudioSleepStopped(string msg)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            var armed = _sleepArmedSpot ?? (_currentSection, CurrentReadingSentence());
            _sleepArmedSpot = null;
            ReaderRecapAndSleepHelper.RememberSleepStop(_library, _bookId, armed.Section, armed.Sentence);
            try { _library.AddBookmark(_bookId, _currentSection, (uint)Math.Max(0, CurrentReadingSentence())); } catch { }
            ShowReaderAlert(msg);
            ApplyPaperAndChrome();
        });
    }

    public void TriggerListen() => StartListenFromCurrentPage();
    public void TriggerToggleListen() => ToggleListenPlayback();

    private void StartListenFromCurrentPage()
    {
        int startIdx = CurrentReadingSentence();
        StartListenFromSentence(startIdx);
    }

    private void StartListenFromSentence(int startIdx)
    {
        _autoPage.Stop();
        if (_currentSentences.Count == 0)
        {
            try { _currentSentences = _library.GetSpokenSentences(_bookId, _currentSection); }
            catch { _currentSentences = []; }
        }
        int index = -1;
        if (_currentSentences.Count > 0)
        {
            int from = Math.Clamp(startIdx, 0, _currentSentences.Count - 1);
            for (int i = from; i < _currentSentences.Count; i++)
            {
                if (!string.IsNullOrWhiteSpace(_currentSentences[i]))
                {
                    index = i;
                    break;
                }
            }
        }
        if (index < 0)
        {
            if (_library.NextSection(_bookId, _currentSection, speech: true) is uint nextSec)
            {
                _autoListenOnReady = true;
                _ttsFollowPage = true;
                _pendingEndOfSection = false;
                LoadSection(nextSec);
                return;
            }
            ShowReaderAlert("本节没有可朗读的正文内容");
            return;
        }

        SleepReturnHost.Visibility = Visibility.Collapsed;
        ReaderRecapAndSleepHelper.ClearSleepReturn(_library, _bookId);

        _ttsFollowPage = true;
        if (_ttsSessionActive &&
            _audio.TrySeekStepSentence(_currentSection, _dramaModeOn, _currentSentences, index))
        {
            PeekFloatingBar();
            return;
        }

        _ttsSessionActive = true;
        SyncBottomChromeMode();
        _audio.SetSectionContext(_currentSection, dramaMode: _dramaModeOn);
        _audio.SetMetadata(_detail.Summary.Title, ResolveCurrentChapterTitle(), _detail.Summary.CoverPath);
        _audio.Start(_currentSentences, index);
        App.CurrentApp.SetActiveMiniPlayerSource(this);
        if (_audio.StepBySentence && !_library.Prefs.StepGuideSeen && StepGuideHost.Visibility != Visibility.Visible)
            ShowStepGuideRibbon();
        UpdateTtsBarVisuals();
        PeekFloatingBar();
    }

    private void ToggleListenPlayback()
    {
        if (!_ttsSessionActive)
        {
            StartListenFromCurrentPage();
            return;
        }
        if (_audio.IsPlaying) _audio.Pause();
        else if (_speakingSentence >= 0)
        {
            SleepReturnHost.Visibility = Visibility.Collapsed;
            ReaderRecapAndSleepHelper.ClearSleepReturn(_library, _bookId);
            _ttsFollowPage = true;
            _audio.Resume();
        }
        else StartListenFromCurrentPage();
    }

    private void UpdateTtsPlayPauseButton()
    {
        bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        TtsPlayPauseBtn.Background = ThemeHelper.Brush(tc.Fill);
        TtsPlayPauseBtn.BorderThickness = new Thickness(0);
        TtsPlayPauseBtn.Content = YYIcons.Make(_audio?.IsPlaying == true ? "pause" : "play", 12, ThemeHelper.Brush(Colors.White), filled: true);
    }

    private void SyncReaderStepMode()
    {
        if (_pager.IsInitialized)
            _ = _pager.Current.SetStepModeAsync(_audio.StepBySentence && _ttsSessionActive);
    }

    private void UpdateTtsBarVisuals()
    {
        SyncReaderStepMode();
        UpdateTtsPlayPauseButton();
        bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var speakerInfo = ResolveActiveCastSpeakerInfo();
        if (speakerInfo is { } spInfo)
        {
            string dirTag = string.IsNullOrWhiteSpace(spInfo.Direction) ? "" : $" · {spInfo.Direction}";
            TtsVoiceLabel.Text = $"{spInfo.Name}{dirTag}";
            if (TtsVoiceBtn.Content is StackPanel vsp)
            {
                if (vsp.Children.FirstOrDefault() is Border prevAv && Equals(prevAv.Tag, "castAvatar"))
                    vsp.Children.RemoveAt(0);
                var av = CastUiHelper.CreateAvatarCircle(spInfo.Avatar, spInfo.ColorHex, 16, false, pDark);
                av.Tag = "castAvatar";
                vsp.Children.Insert(0, av);
            }
        }
        else
        {
            TtsVoiceLabel.Text = _audio?.VoiceName ?? L10n.T("朗读");
            if (TtsVoiceBtn.Content is StackPanel vsp && vsp.Children.FirstOrDefault() is Border prevAv && Equals(prevAv.Tag, "castAvatar"))
                vsp.Children.RemoveAt(0);
        }
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
        var accent = ThemeHelper.Brush(tc.Accent);
        var fg2 = ThemeHelper.Brush(CurrentPaperChrome?.Ink2 ?? ThemeHelper.Palette(pDark).T2);
        var hlDot = ColorRulesDialog.ResolveReadHighlightDot(_settings.ReadHighlightColor, _settings.ReadHighlight, pDark);
        var hlBtnInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        hlBtnInner.Children.Add(new Border
        {
            Width = 8,
            Height = 8,
            CornerRadius = new CornerRadius(4),
            Background = ThemeHelper.Brush(hlDot),
            VerticalAlignment = VerticalAlignment.Center,
        });
        hlBtnInner.Children.Add(L10n.Skip(new TextBlock
        {
            Text = ColorRulesDialog.ReadHighlightLabel(_settings.ReadHighlight),
            FontSize = 11.5,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        TtsHighlightBtn.Content = hlBtnInner;
        TtsRateBtn.Content = $"{(_audio?.Rate ?? 1.0):0.##}×";
        UpdateTtsVolumeButton(pDark, fg2);
        bool stepOn = _audio?.StepBySentence == true;
        var stepInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        if (stepOn)
        {
            stepInner.Children.Add(new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                Background = accent,
                VerticalAlignment = VerticalAlignment.Center,
            });
        }
        stepInner.Children.Add(L10n.Skip(new TextBlock
        {
            Text = L10n.T("逐句模式"),
            FontSize = 11.5,
            FontWeight = stepOn ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = stepOn ? accent : fg2,
            VerticalAlignment = VerticalAlignment.Center,
        }));
        TtsStepBtn.Content = stepInner;
        TtsStepBtn.Foreground = stepOn ? accent : fg2;
        TtsStepBtn.Background = stepOn ? ThemeHelper.Brush(tc.AccentSoft) : ThemeHelper.Brush(Colors.Transparent);
        ToolTipService.SetToolTip(TtsStepBtn, L10n.T("每句朗读完毕自动暂停，按下一句继续"));
        bool guideVisible = StepGuideHost.Visibility == Visibility.Visible;
        TtsStepGuideBtn.Visibility = stepOn ? Visibility.Visible : Visibility.Collapsed;
        TtsStepGuideBtn.Foreground = guideVisible ? accent : fg2;
        TtsStepGuideBtn.Background = guideVisible ? ThemeHelper.Brush(tc.AccentSoft) : ThemeHelper.Brush(Colors.Transparent);
        ToolTipService.SetToolTip(TtsStepGuideBtn, L10n.T("逐句朗读"));
        string? sleepTag = FormatActiveSleepTag();
        string? restTag = FormatActiveRestTag();
        string? activeTag = sleepTag ?? restTag;
        bool timerOn = activeTag is not null || RestReminderService.Shared.Clock.Enabled;
        string iconName = sleepTag is not null ? "moon" : (restTag is not null ? "cup.and.saucer" : "clock");
        var sleepIcon = YYIcons.Make(iconName, 13.5, timerOn ? accent : fg2);
        if (activeTag is not null)
        {
            var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            sp.Children.Add(sleepIcon);
            _sleepTagText = L10n.Skip(new TextBlock
            {
                Text = activeTag,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Foreground = accent,
                VerticalAlignment = VerticalAlignment.Center,
            });
            sp.Children.Add(_sleepTagText);
            TtsSleepBtn.Content = sp;
        }
        else
        {
            _sleepTagText = null;
            TtsSleepBtn.Content = sleepIcon;
        }

        if (string.IsNullOrWhiteSpace(TtsLiveSentenceText.Text))
        {
            string ch = ResolveCurrentChapterTitle();
            TtsLiveSentenceText.Text = string.IsNullOrWhiteSpace(ch)
                ? L10n.T("按空格开始或暂停朗读 · 支持边听边翻页")
                : $"{ch} · {L10n.T("按空格开始朗读")}";
        }
        UpdateFloatingBarContent();
    }

    private TextBlock? _sleepTagText;

    private void RefreshSleepCountdown()
    {
        if (_audio.SleepMode == 1)
        {
            if (_sleepTagText is not null)
                _sleepTagText.Text = FormatActiveSleepTag();
            UpdateFloatingBarContent();
            RefreshTimerChrome();
        }
    }

    private string? FormatActiveSleepTag()
    {
        if (_sleepStopAtPageEnd) return L10n.T("本页完");
        if (_audio is null) return null;
        return _audio.SleepMode switch
        {
            1 => FormatCountdown(_audio.SleepSecondsRemaining),
            2 => L10n.T("本章完"),
            3 => L10n.T("本句完"),
            _ => null,
        };
    }

    private static string FormatCountdown(double seconds)
    {
        int total = Math.Max(0, (int)Math.Ceiling(seconds));
        int m = total / 60;
        int s = total % 60;
        return $"{m:D2}:{s:D2}";
    }

    private void BuildRateFlyout()
    {
        var fly = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
        };
        fly.Opening += (_, _) =>
        {
            bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var p = ThemeHelper.Palette(pDark);
            var tc = ThemeHelper.TintColors(_library.Prefs.Tint, pDark);
            double cur = Math.Clamp(_audio?.Rate ?? _library.Prefs.SpeechRate, 0.8, 3.0);

            var root = new StackPanel
            {
                Width = 248,
                Spacing = 8,
                Padding = new Thickness(14, 12, 14, 12),
                Background = ThemeHelper.Brush(p.Card),
                RequestedTheme = pDark ? ElementTheme.Dark : ElementTheme.Light,
            };
            ThemeHelper.ApplyControlThemeResources(root.Resources, pDark, _library.Prefs.Tint);

            var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            header.Children.Add(new TextBlock
            {
                Text = L10n.T("语速"),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var valTb = L10n.Skip(new TextBlock
            {
                Text = $"{cur:0.##}×",
                FontSize = 16,
                FontWeight = FontWeights.Bold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            header.Children.Add(valTb);
            header.Children.Add(new Border
            {
                Background = ThemeHelper.Brush(p.Inset),
                CornerRadius = new CornerRadius(5),
                Padding = new Thickness(6, 2, 6, 2),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = L10n.T("不变调"),
                    FontSize = 10,
                    Foreground = ThemeHelper.Brush(p.T2),
                },
            });
            root.Children.Add(header);

            var slider = new Slider
            {
                Minimum = 0.8,
                Maximum = 3.0,
                StepFrequency = 0.1,
                Value = cur,
                IsThumbToolTipEnabled = false,
            };
            root.Children.Add(slider);

            double[] presets = [0.8, 1.0, 1.5, 2.0, 2.5, 3.0];
            var presetButtons = new List<(double Rate, Button Btn)>(presets.Length);
            var presetGrid = new Grid { ColumnSpacing = 4 };
            for (int i = 0; i < presets.Length; i++)
            {
                presetGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                double rCap = presets[i];
                var btn = new Button
                {
                    Content = L10n.Skip(new TextBlock { Text = $"{rCap:0.#}", FontSize = 11 }),
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Center,
                    MinWidth = 0,
                    MinHeight = 26,
                    Height = 26,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                };
                btn.Click += (_, _) =>
                {
                    if (Math.Abs(slider.Value - rCap) < 0.005) ApplyTtsRate(rCap);
                    else slider.Value = rCap;
                };
                Grid.SetColumn(btn, i);
                presetGrid.Children.Add(btn);
                presetButtons.Add((rCap, btn));
            }
            root.Children.Add(presetGrid);

            void SyncVisuals(double r)
            {
                valTb.Text = $"{r:0.##}×";
                foreach (var (pr, btn) in presetButtons)
                {
                    bool on = Math.Abs(pr - r) < 0.04;
                    btn.Background = ThemeHelper.Brush(on ? tc.AccentSoft : Colors.Transparent);
                    if (btn.Content is TextBlock tb)
                    {
                        tb.FontWeight = on ? FontWeights.Bold : FontWeights.Normal;
                        tb.Foreground = ThemeHelper.Brush(on ? tc.Accent : p.T3);
                    }
                }
            }

            SyncVisuals(cur);
            slider.ValueChanged += (_, args) =>
            {
                double nv = Math.Round(args.NewValue, 1);
                SyncVisuals(nv);
                if (Math.Abs(nv - (_audio?.Rate ?? _library.Prefs.SpeechRate)) < 0.005) return;
                ApplyTtsRate(nv);
            };

            fly.Content = root;
        };
        TtsRateBtn.Flyout = fly;
    }

    private void BuildVolumeFlyout()
    {
        TtsVolumeBtn.Flyout = BookVolumeControlBuilder.CreateFlyout(
            getTheme: () => (CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme()), _library.Prefs.Tint),
            getState: () => _audio?.VolumeState ?? new BookVolumeState(),
            setFollowSystem: follow => _audio?.SetFollowSystemVolume(follow),
            setVolume: vol => _audio?.SetBookVolume(vol),
            toggleMute: () => _audio?.ToggleMute());
    }

    private void OnAudioVolumeChanged()
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
            var fg2 = ThemeHelper.Brush(CurrentPaperChrome?.Ink2 ?? ThemeHelper.Palette(pDark).T2);
            UpdateTtsVolumeButton(pDark, fg2);
        });
    }

    private void UpdateTtsVolumeButton(bool pDark, Brush defaultBrush)
    {
        if (TtsVolumeBtn is null) return;
        BookVolumeControlBuilder.UpdateToolbarButton(
            TtsVolumeBtn,
            _audio?.VolumeState ?? new BookVolumeState(),
            pDark,
            _library.Prefs.Tint,
            defaultBrush);
    }

    private void ApplyTtsRate(double rate)
    {
        _audio.SetRate(rate);
        _library.Prefs.SpeechRate = rate;
        _library.SavePrefs();
        UpdateTtsBarVisuals();
        StateChanged?.Invoke();
    }

    private void TtsHighlight_Click(object sender, RoutedEventArgs e)
    {
        bool pDark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(pDark);
        var panel = ColorRulesDialog.BuildReadHighlightSettingsPanel(
            _library,
            pDark,
            onChanged: () =>
            {
                var updated = _library.GetReaderSettings();
                _settings = _settings with
                {
                    ReadHighlight = updated.ReadHighlight,
                    ReadHighlightColor = updated.ReadHighlightColor,
                };
                if (_ownSettings) _library.SetBookReaderSettings(_bookId, _settings);
                App.CurrentApp.BroadcastReaderSettingsChanged();
                PushSettingsToReader(save: false);
                UpdateTtsBarVisuals();
            },
            compact: true);
        var host = new StackPanel
        {
            Width = 340,
            Padding = new Thickness(14, 12, 14, 12),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = pDark ? ElementTheme.Dark : ElementTheme.Light,
            Children = { panel },
        };
        ThemeHelper.ApplyControlThemeResources(host.Resources, pDark, _library.Prefs.Tint);
        var fly = new Flyout
        {
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = (Style)Application.Current.Resources["YYFloatFlyoutPresenterStyle"],
            Content = host,
        };
        fly.ShowAt(TtsHighlightBtn);
    }

    private void BuildSleepTimerFlyout()
    {
        // TtsSleepBtn now opens the unified「定时」Flyout (睡眠定时 + 休息提醒) on Click via TtsSleepBtn_Click.
        ToolTipService.SetToolTip(TtsSleepBtn, L10n.T("定时：睡眠定时与休息提醒"));
    }

    private async void TtsVoice_Click(object sender, RoutedEventArgs e)
    {
        if (ReferenceEquals(sender, TtsVoiceBtn))
        {
            CastConfig? cfg = null;
            try { cfg = _library.Core.CastConfig(_bookId); } catch { }
            if (cfg is { Enabled: true } && cfg.Mode != CastMode.Off)
            {
                OpenRightPane("cast");
                return;
            }
        }
        string langTag = DevicePrefs.VoiceLanguage(_detail?.Summary.Language);
        string curVoice = _library.Prefs.GetVoiceForLanguage(_detail?.Summary.Language);
        bool wasPlayingBeforeDialog = _audio.IsPlaying;
        bool barWasVisible = _ttsSessionActive;
        bool picked = false;
        _floatingOpenFlyoutCount++;
        OnFloatingPointerSignalChanged();
        try
        {
            await ShowVoicePickerSheetAsync(
                L10n.T("选择朗读声音"),
                curVoice,
                vid =>
                {
                    picked = true;
                    string norm = CastScriptWorker.NormalizeVoiceId(vid) ?? vid;
                    _library.Prefs.SetVoiceForLanguage(_detail?.Summary.Language, norm);
                    _library.SavePrefs();
                    int resumeIdx = _speakingSentence >= 0 ? _speakingSentence : CurrentReadingSentence();
                    // BroadcastVoiceChanged calls ReloadVoicePrefs() -> _audio.SetVoice(norm) once across all open panes
                    App.CurrentApp.BroadcastVoiceChanged();
                    UpdateTtsBarVisuals();
                    if (wasPlayingBeforeDialog && !_audio.IsPlaying && barWasVisible && _currentSentences.Count > 0)
                    {
                        _audio.Start(_currentSentences, Math.Clamp(resumeIdx, 0, _currentSentences.Count - 1));
                    }
                },
                languageFilter: langTag);
        }
        finally
        {
            _floatingOpenFlyoutCount = Math.Max(0, _floatingOpenFlyoutCount - 1);
            if (picked) PeekFloatingBar(1800);
            else OnFloatingPointerSignalChanged();
        }
    }

    public Task ShowVoicePickerSheetAsync(
        string title,
        string? currentVoiceId,
        Action<string> onPicked,
        string? roleName = null,
        string? languageFilter = null,
        string? initialSourceFilter = null)
    {
        if (RootGrid.XamlRoot is not { } xr) return Task.CompletedTask;
        return ShowVoicePickerDialogAsync(
            xr,
            _library,
            title,
            currentVoiceId,
            onPicked,
            bookId: _bookId,
            roleName: roleName,
            darkOverride: CurrentPaperChrome?.IsDark,
            languageFilter: languageFilter,
            initialSourceFilter: initialSourceFilter);
    }

    internal static readonly (string Text, string Source)[] AuditionQuotesZh =
    [
        ("江上之清风，与山间之明月，耳得之而为声，目遇之而成色。", "苏轼《赤壁赋》"),
        ("月光如流水一般，静静地泻在这一片叶子和花上。", "朱自清《荷塘月色》"),
        ("行到水穷处，坐看云起时。偶然值林叟，谈笑无还期。", "王维《终南别业》"),
        ("一个人只拥有此生此世是不够的，他还应该拥有诗意的世界。", "王小波《万寿寺》"),
        ("太阳，它每时每刻都是夕阳也都是旭日。", "史铁生《我与地坛》"),
        ("花开了，就像睡醒了似的。鸟飞了，就像在天上逛似的。", "萧红《呼兰河传》"),
        ("雾凇沆砀，天与云与山与水，上下一白。", "张岱《湖心亭看雪》"),
    ];

    internal static readonly (string Text, string Source)[] AuditionQuotesEn =
    [
        ("Reading is a quiet conversation across time, carried by a single human voice.", "Yuyue"),
        ("I declare after all there is no enjoyment like reading!", "Jane Austen"),
        ("So we beat on, boats against the current, borne back ceaselessly into the past.", "F. Scott Fitzgerald"),
        ("We are all in the gutter, but some of us are looking at the stars.", "Oscar Wilde"),
        ("Only that day dawns to which we are awake. There is more day to dawn.", "Henry David Thoreau"),
        ("Hope is the thing with feathers that perches in the soul.", "Emily Dickinson"),
    ];

    internal static string PickDailyAuditionQuote(string language, int offset = 0) => DevicePrefs.VoiceLanguage(language) switch
    {
        "ja" => offset % 2 == 0 ? "朝の光が窓から差し込みます。" : "静かな図書館で本を読みます。",
        "fr" => offset % 2 == 0 ? "La lumière du matin entre par la fenêtre." : "Je lis un livre au calme dans la bibliothèque.",
        "ko" => offset % 2 == 0 ? "아침 햇살이 창문으로 스며듭니다." : "조용한 도서관에서 책을 읽습니다.",
        "de" => offset % 2 == 0 ? "Das Morgenlicht fällt durch das Fenster." : "Ich lese in Ruhe ein Buch in der Bibliothek.",
        "es" => offset % 2 == 0 ? "La luz de la mañana entra por la ventana." : "Leo un libro con calma en la biblioteca.",
        "it" => offset % 2 == 0 ? "La luce del mattino entra dalla finestra." : "Leggo un libro in silenzio in biblioteca.",
        "pt" => offset % 2 == 0 ? "A luz da manhã entra pela janela." : "Leio um livro em silêncio na biblioteca.",
        "ru" => offset % 2 == 0 ? "Утренний свет проникает через окно." : "Я спокойно читаю книгу в библиотеке.",
        "en" => PickDailyAuditionQuote(english: true, offset),
        _ => PickDailyAuditionQuote(english: false, offset),
    };

    internal static string PickDailyAuditionQuote(bool english, int offset = 0)
    {
        var pool = english ? AuditionQuotesEn : AuditionQuotesZh;
        int day = DateTime.Now.DayOfYear + offset;
        int idx = ((day % pool.Length) + pool.Length) % pool.Length;
        return pool[idx].Text;
    }

    private static string ResolveVoiceSourceFilterKey(SpeechVoiceOption v)
    {
        if (v.Kind == SpeechVoiceKind.Mili) return "mili";
        if (v.Kind == SpeechVoiceKind.Pokka) return "pokka";
        if (v.Kind == SpeechVoiceKind.NeuTts) return "neutts";
        if (v.Kind is SpeechVoiceKind.Kokoro or SpeechVoiceKind.BuiltinCard or SpeechVoiceKind.BookCard) return "kokoro";
        if (v.Kind == SpeechVoiceKind.ClonedCard) return "cloned";
        if (v.Kind == SpeechVoiceKind.Cloud && CloudVoiceService.TryParseFullId(v.Id, out var cp, out _))
            return $"cloud.{CloudVoiceEntry.ProviderKey(cp)}";
        if (v.Kind == SpeechVoiceKind.System) return "system";
        return "other";
    }

    private static string? ResolveVoiceBrandKey(SpeechVoiceOption v)
    {
        if (v.Kind == SpeechVoiceKind.Cloud && CloudVoiceService.TryParseFullId(v.Id, out var cp, out _))
            return CloudVoiceEntry.ProviderKey(cp);
        return null;
    }

    private static bool MatchesLanguageTag(SpeechVoiceOption v, string langFilter)
    {
        if (string.IsNullOrEmpty(langFilter) || langFilter == "all") return true;
        if (string.IsNullOrWhiteSpace(v.Language)) return true; // multilingual cloud voices speak any language
        string[] subtags = v.Language.ToLowerInvariant().Split(['-', '_'], StringSplitOptions.RemoveEmptyEntries);
        if (subtags.Length == 0) return true;
        string want = DevicePrefs.VoiceLanguage(langFilter);
        if (want == "zh")
            return subtags[0] is "zh" or "cmn" or "yue"
                || subtags.Skip(1).Any(t => t is "cn" or "tw" or "hk");
        return subtags[0] == want;
    }

    public sealed record VoicePickerQuickOption(
        string Id,
        string Title,
        string Subtitle,
        string? Badge,
        string SearchKeywords,
        bool IsSelected,
        System.Func<System.Threading.Tasks.Task>? PreviewAsync = null);

    public static async Task ShowVoicePickerDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string title,
        string? currentVoiceId,
        Action<string> onPicked,
        string? bookId = null,
        string? roleName = null,
        bool? darkOverride = null,
        string? languageFilter = null,
        string? initialSourceFilter = null,
        System.Collections.Generic.IReadOnlyList<VoicePickerQuickOption>? quickOptions = null)
    {
        bool dark = darkOverride ?? ThemeHelper.IsDark(library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        ContentDialog? dlgRef = null;
        bool dialogOpen = true;

        var allVoices = new List<SpeechVoiceOption>(AudioPlayer.GetAllVoiceOptions(library, bookId));
        string normCurrent = CastScriptWorker.NormalizeVoiceId(currentVoiceId) ?? (currentVoiceId ?? "");

        string activeLang = string.IsNullOrWhiteSpace(languageFilter) || string.Equals(languageFilter, "all", StringComparison.OrdinalIgnoreCase)
            ? "all"
            : DevicePrefs.VoiceLanguage(languageFilter);
        string activeSource = string.IsNullOrWhiteSpace(initialSourceFilter) ? "all" : initialSourceFilter;
        string activeGender = "all";
        int quoteOffset = 0;
        bool userEditedSample = false;
        string? previewingVoiceId = null;
        int previewSeq = 0;
        string? fishSearchActiveQuery = null;
        CloudTtsProvider? fishSearchProvider = null;
        var fishSearchResults = new List<SpeechVoiceOption>();
        int fishSearchPage = 0;
        int fishSearchTotal = 0;
        bool fishSearchHasMore = false;
        bool fishSearching = false;
        string? fishSearchError = null;
        bool fishLoadingMore = false;
        string? fishLoadMoreError = null;
        bool fishAddOpen = false;

        CloudTtsProvider? ResolveActiveFishProvider()
        {
            if (activeSource.StartsWith("cloud.", StringComparison.Ordinal) &&
                CloudVoiceEntry.TryParseProviderKey(activeSource["cloud.".Length..], out var cp) &&
                library.CloudVoices.IsFishProvider(cp) &&
                library.CloudVoices.IsConfigured(cp))
            {
                return cp;
            }
            return null;
        }

        void ClearFishOnlineSearch()
        {
            fishSearchActiveQuery = null;
            fishSearchProvider = null;
            fishSearchResults.Clear();
            fishSearchPage = 0;
            fishSearchTotal = 0;
            fishSearchHasMore = false;
            fishSearching = false;
            fishSearchError = null;
        }

        Action? refreshFishBarRef = null;

        var sourceTabs = new List<(string Key, string Label, string? BrandId)>();
        var sourceTrack = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(2),
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        var sourceTabsHost = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        sourceTrack.Child = sourceTabsHost;
        var sourceScroller = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = sourceTrack,
        };

        var searchBox = YYChrome.MakeSearchBox("搜声音、来源、音色气质（温暖、沉稳、男声、女声…）");
        var listStack = new StackPanel { Spacing = 6, Padding = new Thickness(0, 2, 10, 8) };

        // Calm warm-stationery audition quote strip (distinct from search TextBox below)
        var sampleBox = new TextBox
        {
            Text = PickDailyAuditionQuote(activeLang, quoteOffset),
            PlaceholderText = L10n.T("输入任意一句话，点下方音色即可试听对比…"),
            FontFamily = new FontFamily(YYFontFamily.Serif.WindowsFamily()),
            FontSize = 12.5,
            Foreground = ThemeHelper.Brush(p.T1),
            Padding = new Thickness(2, 5, 2, 5),
            MinHeight = 28,
            VerticalAlignment = VerticalAlignment.Center,
        };
        YYChrome.StripTextBoxChrome(sampleBox);
        sampleBox.TextChanged += (_, _) =>
        {
            if (sampleBox.FocusState != FocusState.Unfocused)
                userEditedSample = !string.IsNullOrWhiteSpace(sampleBox.Text);
        };

        string ResolveSampleText(SpeechVoiceOption v)
        {
            string typed = (sampleBox.Text ?? "").Trim();
            if (!string.IsNullOrEmpty(typed)) return typed;
            return PickDailyAuditionQuote(activeLang == "all" ? DevicePrefs.VoiceLanguage(v.Language) : activeLang, quoteOffset);
        }

        Action? rebuildListRef = null;

        void RebuildSourceTabsData()
        {
            sourceTabs.Clear();
            sourceTabs.Add(("all", L10n.T("全部"), null));
            if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == "mili"))
                sourceTabs.Add(("mili", L10n.T("米粒离线"), null));
            if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == "pokka"))
                sourceTabs.Add(("pokka", L10n.T("Pokka 离线"), null));
            if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == "neutts"))
                sourceTabs.Add(("neutts", L10n.T("NeuTTS 离线"), null));
            if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == "kokoro"))
                sourceTabs.Add(("kokoro", L10n.T("Kokoro 离线"), null));
            if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == "cloned"))
                sourceTabs.Add(("cloned", L10n.T("我的克隆"), null));
            foreach (var prov in CloudVoiceService.AllProviders)
            {
                string sKey = $"cloud.{CloudVoiceEntry.ProviderKey(prov)}";
                if (allVoices.Any(v => ResolveVoiceSourceFilterKey(v) == sKey))
                    sourceTabs.Add((sKey, CloudVoiceService.ProviderDisplayName(prov, library.Prefs), CloudVoiceEntry.ProviderKey(prov)));
            }
            if (allVoices.Any(v => v.Kind == SpeechVoiceKind.System))
                sourceTabs.Add(("system", L10n.T("系统自带"), null));
            if (!sourceTabs.Any(t => t.Key == activeSource))
                activeSource = "all";
        }

        async Task TogglePreviewAsync(SpeechVoiceOption v)
        {
            if (string.Equals(previewingVoiceId, v.Id, StringComparison.OrdinalIgnoreCase))
            {
                previewSeq++;
                previewingVoiceId = null;
                AudioPlayer.StopActivePreview();
                rebuildListRef?.Invoke();
                return;
            }

            int mySeq = ++previewSeq;
            previewingVoiceId = v.Id;
            rebuildListRef?.Invoke();
            try
            {
                await AudioPlayer.PreviewVoiceAsync(library, v.Id, library.Prefs.SpeechRate, ResolveSampleText(v));
            }
            catch { }
            finally
            {
                if (dialogOpen && previewSeq == mySeq && string.Equals(previewingVoiceId, v.Id, StringComparison.OrdinalIgnoreCase))
                {
                    previewingVoiceId = null;
                    rebuildListRef?.Invoke();
                }
            }
        }

        void RefreshSourcePills()
        {
            // Only show the segmented source switcher when >= 2 actual sources exist (no redundant "全部 | 系统自带")
            if (sourceTabs.Count <= 2)
            {
                sourceScroller.Visibility = Visibility.Collapsed;
                return;
            }
            sourceScroller.Visibility = Visibility.Visible;
            sourceTabsHost.Children.Clear();

            Windows.UI.Color activeBorderColor = dark ? Windows.UI.Color.FromArgb(26, 255, 255, 255) : Windows.UI.Color.FromArgb(20, 42, 43, 46);
            Windows.UI.Color inactiveHoverColor = dark ? Windows.UI.Color.FromArgb(18, 255, 255, 255) : Windows.UI.Color.FromArgb(12, 42, 43, 46);

            foreach (var (sKey, sLabel, brandId) in sourceTabs)
            {
                string keyCap = sKey;
                bool sel = activeSource == keyCap;
                var bgBrush = new SolidColorBrush(sel ? p.Card : Colors.Transparent);
                var hoverBg = new SolidColorBrush(sel ? p.Card : inactiveHoverColor);

                var tabInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                if (!string.IsNullOrEmpty(brandId) && ThemeHelper.CreateBrandLogoImage(brandId, dark, 14) is { } img)
                    tabInner.Children.Add(img);
                tabInner.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = sLabel,
                    FontSize = 11.5,
                    FontWeight = sel ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(sel ? p.T1 : p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                }));

                var tabBtn = new Button
                {
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(10, 0, 10, 0),
                    CornerRadius = new CornerRadius(4),
                    Background = bgBrush,
                    BorderBrush = sel ? ThemeHelper.Brush(activeBorderColor) : null,
                    BorderThickness = new Thickness(sel ? 1 : 0),
                    UseSystemFocusVisuals = false,
                    Content = tabInner,
                };
                tabBtn.Resources["ButtonBackground"] = bgBrush;
                tabBtn.Resources["ButtonBackgroundPointerOver"] = hoverBg;
                tabBtn.Resources["ButtonBackgroundPressed"] = hoverBg;
                tabBtn.Click += (_, _) =>
                {
                    activeSource = keyCap;
                    ClearFishOnlineSearch();
                    fishAddOpen = false;
                    fishLoadMoreError = null;
                    RefreshSourcePills();
                    refreshFishBarRef?.Invoke();
                    rebuildListRef?.Invoke();
                };
                sourceTabsHost.Children.Add(tabBtn);
            }
        }

        Border MakeQuickOptionCard(VoicePickerQuickOption opt)
        {
            var optCap = opt;
            string previewKey = $"__quick__:{optCap.Id}";
            bool isSel = optCap.IsSelected;
            bool isPlaying = string.Equals(previewingVoiceId, previewKey, StringComparison.Ordinal);

            var row = new Grid { ColumnSpacing = 9 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            string glyph = string.IsNullOrEmpty(optCap.Id) ? "headphones" : "laptop";
            var icon = YYIcons.Make(glyph, 14, ThemeHelper.Brush(isSel || isPlaying ? tc.Accent : p.T2));
            Grid.SetColumn(icon, 0);
            row.Children.Add(icon);

            var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            titleRow.Children.Add(L10n.Skip(new TextBlock
            {
                Text = optCap.Title,
                FontSize = 12.5,
                FontWeight = (isSel || isPlaying) ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(isSel || isPlaying ? tc.Accent : p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            if (!string.IsNullOrWhiteSpace(optCap.Badge))
            {
                titleRow.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(4),
                    Background = ThemeHelper.Brush(p.Inset),
                    Padding = new Thickness(5, 1, 5, 1),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = L10n.Skip(new TextBlock
                    {
                        Text = optCap.Badge,
                        FontSize = 10,
                        Foreground = ThemeHelper.Brush(p.T2),
                    }),
                });
            }
            meta.Children.Add(titleRow);
            if (!string.IsNullOrWhiteSpace(optCap.Subtitle))
            {
                meta.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = optCap.Subtitle,
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(isPlaying ? tc.Accent : p.T3),
                    MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));
            }
            Grid.SetColumn(meta, 1);
            row.Children.Add(meta);

            if (optCap.PreviewAsync is not null)
            {
                var onAccent = ThemeHelper.OnAccentFill(tc.Fill);
                var previewInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                previewInner.Children.Add(YYIcons.Make(isPlaying ? "stop" : "play", 10, ThemeHelper.Brush(isPlaying ? onAccent : p.T1), filled: true));
                previewInner.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = L10n.T(isPlaying ? "停止" : "试听"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(isPlaying ? onAccent : p.T1),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                var previewBtn = new Button
                {
                    Style = (Style)Application.Current.Resources[isPlaying ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"],
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(9, 0, 9, 0),
                    Content = previewInner,
                    VerticalAlignment = VerticalAlignment.Center,
                };
                previewBtn.Click += async (_, _) =>
                {
                    if (string.Equals(previewingVoiceId, previewKey, StringComparison.Ordinal))
                    {
                        previewSeq++;
                        previewingVoiceId = null;
                        AudioPlayer.StopActivePreview();
                        rebuildListRef?.Invoke();
                        return;
                    }
                    int mySeq = ++previewSeq;
                    previewingVoiceId = previewKey;
                    rebuildListRef?.Invoke();
                    try
                    {
                        await optCap.PreviewAsync();
                    }
                    catch { }
                    finally
                    {
                        if (dialogOpen && previewSeq == mySeq && string.Equals(previewingVoiceId, previewKey, StringComparison.Ordinal))
                        {
                            previewingVoiceId = null;
                            rebuildListRef?.Invoke();
                        }
                    }
                };
                Grid.SetColumn(previewBtn, 2);
                row.Children.Add(previewBtn);
            }

            var pickBtn = new Button
            {
                Style = (Style)Application.Current.Resources[isSel ? "YYFluentSoftAccentButtonStyle" : "YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                FontSize = 11,
                Content = L10n.T(isSel ? "当前" : "选用"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            pickBtn.Click += (_, _) =>
            {
                previewSeq++;
                previewingVoiceId = null;
                AudioPlayer.StopActivePreview();
                onPicked(optCap.Id);
                dialogOpen = false;
                dlgRef?.Hide();
            };
            Grid.SetColumn(pickBtn, 3);
            row.Children.Add(pickBtn);

            return new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(isSel || isPlaying ? tc.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(isSel || isPlaying ? tc.Edge : p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 7, 10, 7),
                Child = row,
            };
        }

        Border MakeVoiceRowCard(SpeechVoiceOption v, bool isPinnedCurrent)
        {
            var vCap = v;
            string normV = CastScriptWorker.NormalizeVoiceId(vCap.Id) ?? vCap.Id;
            bool isSel = !string.IsNullOrEmpty(normCurrent)
                && (string.Equals(normV, normCurrent, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(vCap.Id, currentVoiceId, StringComparison.OrdinalIgnoreCase));
            bool isPlaying = string.Equals(previewingVoiceId, vCap.Id, StringComparison.OrdinalIgnoreCase);

            var row = new Grid { ColumnSpacing = 9 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            string? brandKey = ResolveVoiceBrandKey(vCap);
            string fallbackGlyph = vCap.Kind switch
            {
                SpeechVoiceKind.ClonedCard => "mic",
                SpeechVoiceKind.System => "laptop",
                SpeechVoiceKind.Cloud => "cloud",
                _ => "wave",
            };
            FrameworkElement icon = (FrameworkElement?)ThemeHelper.CreateBrandLogoImage(brandKey, dark, 18)
                ?? YYIcons.Make(fallbackGlyph, 14, ThemeHelper.Brush(isSel || isPlaying ? tc.Accent : p.T2));
            Grid.SetColumn(icon, 0);
            row.Children.Add(icon);

            var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            string cleanLabel = vCap.Label.TrimStart('✦', '☁', ' ');
            meta.Children.Add(L10n.Skip(new TextBlock
            {
                Text = cleanLabel,
                FontSize = 12.5,
                FontWeight = (isSel || isPlaying) ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = ThemeHelper.Brush(isSel || isPlaying ? tc.Accent : p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            }));
            string genderZh = vCap.Gender?.ToLowerInvariant() switch
            {
                "female" => L10n.T("女声"),
                "male" => L10n.T("男声"),
                _ => "",
            };
            string sub = string.Join(" · ", new[] { isPinnedCurrent ? L10n.T("当前默认") : null, vCap.Language, genderZh }.Where(s => !string.IsNullOrWhiteSpace(s)));
            if (!string.IsNullOrEmpty(sub))
            {
                meta.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = sub,
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(isPlaying ? tc.Accent : p.T3),
                }));
            }
            Grid.SetColumn(meta, 1);
            row.Children.Add(meta);

            var onAccent = ThemeHelper.OnAccentFill(tc.Fill);
            var previewInner = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            previewInner.Children.Add(YYIcons.Make(isPlaying ? "stop" : "play", 10, ThemeHelper.Brush(isPlaying ? onAccent : p.T1), filled: true));
            previewInner.Children.Add(L10n.Skip(new TextBlock
            {
                Text = L10n.T(isPlaying ? "停止" : "试听"),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(isPlaying ? onAccent : p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            }));
            var previewBtn = new Button
            {
                Style = (Style)Application.Current.Resources[isPlaying ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(9, 0, 9, 0),
                Content = previewInner,
                VerticalAlignment = VerticalAlignment.Center,
            };
            previewBtn.Click += async (_, _) => await TogglePreviewAsync(vCap);
            Grid.SetColumn(previewBtn, 2);
            row.Children.Add(previewBtn);

            var pickBtn = new Button
            {
                Style = (Style)Application.Current.Resources[isSel ? "YYFluentSoftAccentButtonStyle" : "YYFluentButtonStyle"],
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                FontSize = 11,
                Content = L10n.T(isSel ? "当前" : "选用"),
                VerticalAlignment = VerticalAlignment.Center,
            };
            pickBtn.Click += (_, _) =>
            {
                if (vCap.Kind == SpeechVoiceKind.Cloud &&
                    CloudVoiceService.TryParseFullId(vCap.Id, out var fProv, out var fVid) &&
                    library.CloudVoices.IsFishProvider(fProv) &&
                    !string.Equals(fVid, "default", StringComparison.Ordinal) &&
                    !library.CloudVoices.GetVoices(fProv).Any(x => string.Equals(x.VoiceId, fVid, StringComparison.Ordinal)))
                {
                    string cleanName = vCap.Label.TrimStart('✦', '☁', ' ');
                    int parenIdx = cleanName.LastIndexOf('（');
                    if (parenIdx > 0) cleanName = cleanName[..parenIdx].Trim();
                    library.CloudVoices.SaveCustomFishVoice(fProv, fVid, cleanName);
                    App.CurrentApp?.BroadcastVoiceChanged();
                }
                previewSeq++;
                previewingVoiceId = null;
                AudioPlayer.StopActivePreview();
                onPicked(vCap.Id);
                dialogOpen = false;
                dlgRef?.Hide();
            };
            Grid.SetColumn(pickBtn, 3);
            row.Children.Add(pickBtn);

            return new Border
            {
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(isSel || isPlaying ? tc.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(isSel || isPlaying ? tc.Edge : p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 7, 10, 7),
                Child = row,
            };
        }

        async Task RunFishOnlineSearchAsync(CloudTtsProvider fishProv, string query, int page, bool append)
        {
            string trimmed = (query ?? "").Trim();
            if (string.IsNullOrEmpty(trimmed) || fishSearching) return;
            fishSearchProvider = fishProv;
            fishSearchActiveQuery = trimmed;
            fishSearching = true;
            fishSearchError = null;
            if (!append)
            {
                fishSearchResults.Clear();
                fishSearchPage = 0;
                fishSearchTotal = 0;
                fishSearchHasMore = false;
            }
            refreshFishBarRef?.Invoke();
            rebuildListRef?.Invoke();

            var (ok, voices, total, pageNum, hasMore, err) = await library.CloudVoices.SearchFishVoicesAsync(fishProv, trimmed, page);
            if (!dialogOpen || fishSearchActiveQuery != trimmed || fishSearchProvider != fishProv) return;
            fishSearching = false;
            if (ok)
            {
                string pLabel = CloudVoiceService.ProviderDisplayName(fishProv, library.Prefs);
                var seen = new HashSet<string>(fishSearchResults.Select(x => x.Id), StringComparer.Ordinal);
                foreach (var cv in voices)
                {
                    if (seen.Add(cv.FullId))
                    {
                        fishSearchResults.Add(new SpeechVoiceOption(
                            cv.FullId,
                            $"☁ {cv.DisplayName}（{pLabel}）",
                            true,
                            SpeechVoiceKind.Cloud,
                            cv.Gender,
                            cv.Language));
                    }
                }
                fishSearchPage = pageNum;
                fishSearchTotal = total > 0 ? total : fishSearchResults.Count;
                fishSearchHasMore = hasMore;
            }
            else
            {
                fishSearchError = err;
            }
            refreshFishBarRef?.Invoke();
            rebuildListRef?.Invoke();
        }

        void RebuildList()
        {
            if (!dialogOpen) return;
            listStack.Children.Clear();

            string query = (searchBox.Text ?? "").Trim();
            string[] terms = query.Split(' ', StringSplitOptions.RemoveEmptyEntries);

            if (fishSearchActiveQuery is { Length: > 0 } activeQ && fishSearchProvider is { } searchProv)
            {
                var headGrid = new Grid { ColumnSpacing = 8, Margin = new Thickness(2, 0, 0, 2) };
                headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                headGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                headGrid.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = fishSearchTotal > 0
                        ? L10n.T($"在线搜索「{activeQ}」· 共 {fishSearchTotal} 个")
                        : L10n.T($"在线搜索「{activeQ}」"),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                var backBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(8, 0, 8, 0),
                    FontSize = 11,
                    Content = L10n.T("返回全部"),
                };
                backBtn.Click += (_, _) =>
                {
                    ClearFishOnlineSearch();
                    searchBox.Text = "";
                    refreshFishBarRef?.Invoke();
                    RebuildList();
                };
                Grid.SetColumn(backBtn, 1);
                headGrid.Children.Add(backBtn);
                listStack.Children.Add(headGrid);

                if (fishSearching && fishSearchResults.Count == 0)
                {
                    listStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T("正在搜索 Fish 社区音色…"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(4, 22, 4, 22),
                    });
                    return;
                }
                if (!string.IsNullOrEmpty(fishSearchError) && fishSearchResults.Count == 0)
                {
                    listStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = fishSearchError,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.Danger),
                        TextWrapping = TextWrapping.Wrap,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(4, 16, 4, 16),
                    }));
                    return;
                }
                if (fishSearchResults.Count == 0)
                {
                    listStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T("未找到匹配的 Fish 音色，也可点击上方「+ 音色 ID」直接添加"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(4, 22, 4, 22),
                    });
                    return;
                }

                foreach (var v in fishSearchResults)
                    listStack.Children.Add(MakeVoiceRowCard(v, isPinnedCurrent: false));

                if (!string.IsNullOrEmpty(fishSearchError))
                {
                    listStack.Children.Add(L10n.Skip(new TextBlock
                    {
                        Text = fishSearchError,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.Danger),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(4, 4, 4, 4),
                    }));
                }
                if (fishSearchHasMore)
                {
                    var moreSearchBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Height = 30,
                        MinHeight = 30,
                        Padding = new Thickness(14, 0, 14, 0),
                        Margin = new Thickness(0, 6, 0, 4),
                        IsEnabled = !fishSearching,
                        Content = L10n.T(fishSearching ? "正在加载…" : "加载更多搜索结果"),
                    };
                    moreSearchBtn.Click += async (_, _) => await RunFishOnlineSearchAsync(searchProv, activeQ, fishSearchPage + 1, append: true);
                    listStack.Children.Add(moreSearchBtn);
                }
                return;
            }

            // Pinned currently active voice (when no search query filtering it out)
            SpeechVoiceOption? currentOpt = !string.IsNullOrEmpty(normCurrent)
                ? allVoices.FirstOrDefault(v =>
                    string.Equals(CastScriptWorker.NormalizeVoiceId(v.Id) ?? v.Id, normCurrent, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(v.Id, currentVoiceId, StringComparison.OrdinalIgnoreCase))
                : null;

            var filtered = allVoices.Where(v =>
            {
                if (activeSource != "all" && ResolveVoiceSourceFilterKey(v) != activeSource) return false;
                if (!MatchesLanguageTag(v, activeLang)) return false;
                if (activeGender != "all" && !string.Equals(v.Gender, activeGender, StringComparison.OrdinalIgnoreCase)) return false;
                if (terms.Length > 0)
                {
                    string hay = $"{v.Label} {v.Id} {v.Language ?? ""} {v.Gender ?? ""} {(v.Gender == "female" ? "女声" : v.Gender == "male" ? "男声" : "")}";
                    if (!terms.All(t => hay.Contains(t, StringComparison.OrdinalIgnoreCase))) return false;
                }
                return true;
            }).ToList();

            var matchingQuick = quickOptions is { Count: > 0 } && activeSource == "all" && activeGender == "all"
                ? quickOptions.Where(q => AudioPlayer.MatchesForeignVoiceQuickOption(
                    q.Title, q.Subtitle, q.Badge, q.SearchKeywords, query)).ToList()
                : new List<VoicePickerQuickOption>();

            if (matchingQuick.Count > 0)
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("发音方式"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(2, 0, 0, 0),
                });
                foreach (var q in matchingQuick)
                    listStack.Children.Add(MakeQuickOptionCard(q));
            }

            if (currentOpt is not null && terms.Length == 0 && (activeSource == "all" || ResolveVoiceSourceFilterKey(currentOpt) == activeSource))
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("当前正在用"),
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(tc.Accent),
                    Margin = new Thickness(2, listStack.Children.Count == 0 ? 0 : 6, 0, 0),
                });
                listStack.Children.Add(MakeVoiceRowCard(currentOpt, isPinnedCurrent: true));
            }

            if (filtered.Count == 0 && matchingQuick.Count == 0)
            {
                listStack.Children.Add(new TextBlock
                {
                    Text = L10n.T("没有匹配的声音，试试切换上方来源或清空搜索词"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(4, 22, 4, 22),
                });
                return;
            }

            void AddSection(string heading, List<SpeechVoiceOption> items, string? brandKey = null)
            {
                var shown = currentOpt is not null && terms.Length == 0
                    ? items.Where(x => !string.Equals(x.Id, currentOpt.Id, StringComparison.OrdinalIgnoreCase)).ToList()
                    : items;
                if (shown.Count == 0) return;

                var headRow = new StackPanel
                {
                    Orientation = Orientation.Horizontal,
                    Spacing = 6,
                    Margin = new Thickness(2, listStack.Children.Count == 0 ? 0 : 6, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                if (!string.IsNullOrEmpty(brandKey) && ThemeHelper.CreateBrandLogoImage(brandKey, dark, 14) is { } bImg)
                    headRow.Children.Add(bImg);
                headRow.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = $"{heading} ({shown.Count})",
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                }));
                listStack.Children.Add(headRow);

                foreach (var v in shown)
                    listStack.Children.Add(MakeVoiceRowCard(v, isPinnedCurrent: false));
            }

            if (allVoices.All(v => v.Kind == SpeechVoiceKind.System) && terms.Length == 0)
            {
                var hintGrid = new Grid { ColumnSpacing = 10 };
                hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                hintGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                hintGrid.Children.Add(new TextBlock
                {
                    Text = L10n.T("当前仅启用系统自带合成音，可一键恢复免密钥在线语音"),
                    FontSize = 11.5,
                    Foreground = ThemeHelper.Brush(p.T2),
                    TextWrapping = TextWrapping.Wrap,
                    VerticalAlignment = VerticalAlignment.Center,
                });
                var restoreBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(10, 0, 10, 0),
                    FontSize = 11,
                    Content = L10n.T("恢复在线声音"),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                restoreBtn.Click += (_, _) =>
                {
                    library.Secrets.Set("tts.edge.dismissed", "");
                    library.Secrets.Set("tts.free.dismissed", "");
                    library.SavePrefs();
                    App.CurrentApp?.BroadcastVoiceChanged();
                    allVoices.Clear();
                    allVoices.AddRange(AudioPlayer.GetAllVoiceOptions(library, bookId));
                    RebuildSourceTabsData();
                    RefreshSourcePills();
                    RebuildList();
                };
                Grid.SetColumn(restoreBtn, 1);
                hintGrid.Children.Add(restoreBtn);
                listStack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Background = ThemeHelper.Brush(tc.Soft),
                    BorderBrush = ThemeHelper.Brush(tc.Edge),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(12, 8, 10, 8),
                    Margin = new Thickness(0, 0, 0, 4),
                    Child = hintGrid,
                });
            }

            AddSection(L10n.T("本机离线 · 米粒离线语音"), filtered.Where(v => v.Kind == SpeechVoiceKind.Mili).ToList());
            AddSection(L10n.T("本机离线 · Pokka 离线语音"), filtered.Where(v => v.Kind == SpeechVoiceKind.Pokka).ToList());
            AddSection(L10n.T("本机离线 · NeuTTS 离线语音"), filtered.Where(v => v.Kind == SpeechVoiceKind.NeuTts).ToList());
            AddSection(L10n.T("本机离线 · Kokoro 离线语音"), filtered.Where(v => v.Kind == SpeechVoiceKind.Kokoro).ToList());
            AddSection(L10n.T("我的 · 克隆声音"), filtered.Where(v => v.Kind == SpeechVoiceKind.ClonedCard).ToList());
            AddSection(L10n.T("我的 · 本书角色"), filtered.Where(v => v.Kind == SpeechVoiceKind.BookCard).ToList());
            AddSection(L10n.T("本机离线 · 角色声音"), filtered.Where(v => v.Kind == SpeechVoiceKind.BuiltinCard).ToList());

            // Group cloud & local voices cleanly by each individual provider with brand logo!
            foreach (var prov in CloudVoiceService.AllProviders)
            {
                var provCap = prov;
                string pKey = CloudVoiceEntry.ProviderKey(provCap);
                var provItems = filtered.Where(v => v.Kind == SpeechVoiceKind.Cloud
                    && CloudVoiceService.TryParseFullId(v.Id, out var cp, out _) && cp == provCap).ToList();
                if (provItems.Count > 0)
                {
                    AddSection(CloudVoiceService.ProviderDisplayName(provCap, library.Prefs), provItems, brandKey: pKey);
                    if (terms.Length == 0 && library.CloudVoices.IsFishProvider(provCap) && library.CloudVoices.IsConfigured(provCap))
                    {
                        var meta = library.CloudVoices.GetFishCatalogMeta(provCap);
                        if (meta.HasMore)
                        {
                            int loadedCnt = library.CloudVoices.GetVoices(provCap).Count;
                            var loadMoreBtn = new Button
                            {
                                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                                HorizontalAlignment = HorizontalAlignment.Center,
                                Height = 30,
                                MinHeight = 30,
                                Padding = new Thickness(14, 0, 14, 0),
                                Margin = new Thickness(0, 6, 0, 4),
                                IsEnabled = !fishLoadingMore,
                                Content = fishLoadingMore
                                    ? L10n.T("正在加载下一页社区音色…")
                                    : (meta.Total > 0
                                        ? L10n.T($"加载更多社区音色（已加载 {loadedCnt} / {meta.Total}）")
                                        : L10n.T($"加载更多社区音色（第 {meta.PageNumber + 1} 页）")),
                            };
                            loadMoreBtn.Click += async (_, _) =>
                            {
                                if (fishLoadingMore) return;
                                fishLoadingMore = true;
                                fishLoadMoreError = null;
                                RebuildList();
                                var (ok, _, _, _, err) = await library.CloudVoices.LoadMoreFishVoicesAsync(provCap);
                                if (!dialogOpen) return;
                                fishLoadingMore = false;
                                if (ok)
                                {
                                    App.CurrentApp?.BroadcastVoiceChanged();
                                    allVoices.Clear();
                                    allVoices.AddRange(AudioPlayer.GetAllVoiceOptions(library, bookId));
                                    RebuildSourceTabsData();
                                    RefreshSourcePills();
                                }
                                else
                                {
                                    fishLoadMoreError = err;
                                }
                                RebuildList();
                            };
                            listStack.Children.Add(loadMoreBtn);
                            if (!string.IsNullOrEmpty(fishLoadMoreError))
                            {
                                listStack.Children.Add(L10n.Skip(new TextBlock
                                {
                                    Text = fishLoadMoreError,
                                    FontSize = 11,
                                    Foreground = ThemeHelper.Brush(p.Danger),
                                    HorizontalAlignment = HorizontalAlignment.Center,
                                    Margin = new Thickness(4, 2, 4, 4),
                                }));
                            }
                        }
                        else if (meta.Total > 0)
                        {
                            listStack.Children.Add(new TextBlock
                            {
                                Text = L10n.T($"已加载全部 {meta.Total} 个社区音色"),
                                FontSize = 11,
                                Foreground = ThemeHelper.Brush(p.T3),
                                HorizontalAlignment = HorizontalAlignment.Center,
                                Margin = new Thickness(0, 6, 0, 4),
                            });
                        }
                    }
                }
            }

            AddSection(L10n.T("本机离线 · 系统自带"), filtered.Where(v => v.Kind == SpeechVoiceKind.System).ToList());
        }

        rebuildListRef = RebuildList;

        // Language toggle + gender filter + search row
        var searchLangGrid = new Grid { ColumnSpacing = 8 };
        searchLangGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        searchLangGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchLangGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(searchBox, 0);
        searchLangGrid.Children.Add(searchBox);

        var genderSeg = YYChrome.MakeSegmentedBar(
            [("all", L10n.T("全部")), ("female", L10n.T("女声")), ("male", L10n.T("男声"))],
            activeGender,
            val =>
            {
                activeGender = val;
                RebuildList();
            },
            dark,
            fontSize: 11.5,
            height: 32);
        Grid.SetColumn(genderSeg, 1);
        searchLangGrid.Children.Add(genderSeg);

        var langChoices = new List<(string Code, string Label)>
        {
            ("all", L10n.T("全部语言")),
            ("zh", L10n.T("中文")),
            ("en", L10n.T("英文")),
            ("ja", "日本語 (ja)"),
            ("fr", "Français (fr)"),
            ("ko", "한국어 (ko)"),
            ("de", "Deutsch (de)"),
            ("es", "Español (es)"),
            ("it", "Italiano (it)"),
            ("pt", "Português (pt)"),
            ("ru", "Русский (ru)"),
        };
        if (activeLang != "all" && !langChoices.Any(x => string.Equals(x.Code, activeLang, StringComparison.OrdinalIgnoreCase)))
            langChoices.Add((activeLang, activeLang.ToUpperInvariant()));

        var langCombo = new ComboBox
        {
            MinWidth = 108,
            Height = 32,
            FontSize = 11.5,
            VerticalAlignment = VerticalAlignment.Center,
        };
        foreach (var (_, lbl) in langChoices) langCombo.Items.Add(lbl);
        langCombo.SelectedIndex = Math.Max(0, langChoices.FindIndex(x => string.Equals(x.Code, activeLang, StringComparison.OrdinalIgnoreCase)));
        langCombo.SelectionChanged += (_, _) =>
        {
            int idx = langCombo.SelectedIndex;
            if (idx < 0 || idx >= langChoices.Count) return;
            activeLang = langChoices[idx].Code;
            if (!userEditedSample)
                sampleBox.Text = PickDailyAuditionQuote(activeLang, quoteOffset);
            RebuildList();
        };
        Grid.SetColumn(langCombo, 2);
        searchLangGrid.Children.Add(langCombo);

        // Calm warm-stationery audition quote strip: label + borderless serif line + subtle actions
        var auditionRow = new Grid { ColumnSpacing = 4 };
        auditionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        auditionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        auditionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        auditionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var quoteTag = new TextBlock
        {
            Text = L10n.T("试听句"),
            FontSize = 11,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(2, 0, 4, 0),
        };
        Grid.SetColumn(quoteTag, 0);
        auditionRow.Children.Add(quoteTag);

        Grid.SetColumn(sampleBox, 1);
        auditionRow.Children.Add(sampleBox);

        var cycleQuoteBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(7, 0, 7, 0),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            Content = L10n.T("换一句"),
        };
        cycleQuoteBtn.Click += (_, _) =>
        {
            quoteOffset++;
            userEditedSample = false;
            sampleBox.Text = PickDailyAuditionQuote(activeLang, quoteOffset);
        };
        Grid.SetColumn(cycleQuoteBtn, 2);
        auditionRow.Children.Add(cycleQuoteBtn);

        var scenesBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(7, 0, 7, 0),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            Content = L10n.T("场景 ▾"),
        };
        var scenesMenu = new MenuFlyout();
        void AddScene(string label, Func<string> getLine)
        {
            var mi = new MenuFlyoutItem { Text = L10n.T(label) };
            mi.Click += (_, _) =>
            {
                userEditedSample = true;
                sampleBox.Text = getLine();
            };
            scenesMenu.Items.Add(mi);
        }
        AddScene("每日一言", () => { userEditedSample = false; return PickDailyAuditionQuote(activeLang, ++quoteOffset); });
        AddScene("人物对话", () => activeLang == "en"
            ? "\"Is it you?\" she asked softly. \"Of course it is,\" he replied."
            : "“这是谁？”我轻声问。“是我呀，你忘了么？”");
        AddScene("数字与日期", () => activeLang == "en"
            ? "Chapter 12, page 304: the year was 1859, at 3:40 PM."
            : "第 12 章，1986 年 3 月 4 日，下午 3 点 40 分。");
        AddScene("中英夹杂", () => "Hello，今天读到 Chapter 3 了，这段节奏很舒服。");
        scenesBtn.Flyout = scenesMenu;
        Grid.SetColumn(scenesBtn, 3);
        auditionRow.Children.Add(scenesBtn);

        var auditionStrip = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8, 2, 6, 2),
            Child = auditionRow,
        };

        // Fish Audio online search + quick reference_id bar (shown on Fish source tabs)
        var fishToolsPanel = new StackPanel { Spacing = 6, Visibility = Visibility.Collapsed };
        var fishActionRow = new Grid { ColumnSpacing = 8 };
        fishActionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        fishActionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        fishActionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var fishHintTb = new TextBlock
        {
            Text = L10n.T("在上方输入关键词点击「搜索 Fish 音色」可检索社区音色，或直接添加音色 ID"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        Grid.SetColumn(fishHintTb, 0);
        fishActionRow.Children.Add(fishHintTb);

        var fishOnlineSearchBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(10, 0, 10, 0),
            FontSize = 11,
            Content = L10n.T("搜索 Fish 音色"),
        };
        fishOnlineSearchBtn.Click += async (_, _) =>
        {
            if (ResolveActiveFishProvider() is { } fp)
                await RunFishOnlineSearchAsync(fp, searchBox.Text ?? "", 1, append: false);
        };
        Grid.SetColumn(fishOnlineSearchBtn, 1);
        fishActionRow.Children.Add(fishOnlineSearchBtn);

        var fishQuickAddToggleBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(10, 0, 10, 0),
            FontSize = 11,
            Content = L10n.T("+ 音色 ID"),
        };
        Grid.SetColumn(fishQuickAddToggleBtn, 2);
        fishActionRow.Children.Add(fishQuickAddToggleBtn);
        fishToolsPanel.Children.Add(fishActionRow);

        var fishQuickAddCard = new Border
        {
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(8),
            Visibility = Visibility.Collapsed,
        };
        var fishQuickAddStack = new StackPanel { Spacing = 6 };
        var fishQuickInputGrid = new Grid { ColumnSpacing = 6 };
        fishQuickInputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        fishQuickInputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        fishQuickInputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var fishQuickRefBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("粘贴音色 ID 或 fish.audio 音色链接"),
        };
        var fishQuickNameBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            PlaceholderText = L10n.T("名称（可选）"),
        };
        var fishQuickAddBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(12, 0, 12, 0),
            Content = L10n.T("添加"),
        };
        var fishQuickStatusTb = new TextBlock
        {
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed,
        };
        fishQuickAddBtn.Click += async (_, _) =>
        {
            if (ResolveActiveFishProvider() is not { } fp) return;
            string rawRef = (fishQuickRefBox.Text ?? "").Trim();
            if (string.IsNullOrEmpty(rawRef)) return;
            fishQuickAddBtn.IsEnabled = false;
            fishQuickStatusTb.Text = L10n.T("正在识别并添加自定义音色…");
            fishQuickStatusTb.Foreground = ThemeHelper.Brush(p.T2);
            fishQuickStatusTb.Visibility = Visibility.Visible;
            try
            {
                var (ok, voice, err) = await library.CloudVoices.AddCustomFishVoiceAsync(fp, rawRef, fishQuickNameBox.Text);
                if (!dialogOpen) return;
                if (ok && voice is not null)
                {
                    fishQuickRefBox.Text = "";
                    fishQuickNameBox.Text = "";
                    fishQuickStatusTb.Text = L10n.T($"已添加「{voice.Name}」");
                    fishQuickStatusTb.Foreground = ThemeHelper.Brush(p.Ok);
                    ClearFishOnlineSearch();
                    App.CurrentApp?.BroadcastVoiceChanged();
                    allVoices.Clear();
                    allVoices.AddRange(AudioPlayer.GetAllVoiceOptions(library, bookId));
                    RebuildSourceTabsData();
                    RefreshSourcePills();
                    RebuildList();
                }
                else
                {
                    fishQuickStatusTb.Text = err;
                    fishQuickStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            catch (Exception ex)
            {
                if (dialogOpen)
                {
                    fishQuickStatusTb.Text = UserErrorFormatter.Format(ex, "添加音色失败，请检查音色 ID 或网络后重试");
                    fishQuickStatusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
            }
            finally
            {
                fishQuickAddBtn.IsEnabled = true;
            }
        };
        Grid.SetColumn(fishQuickRefBox, 0);
        Grid.SetColumn(fishQuickNameBox, 1);
        Grid.SetColumn(fishQuickAddBtn, 2);
        fishQuickInputGrid.Children.Add(fishQuickRefBox);
        fishQuickInputGrid.Children.Add(fishQuickNameBox);
        fishQuickInputGrid.Children.Add(fishQuickAddBtn);
        fishQuickAddStack.Children.Add(fishQuickInputGrid);
        fishQuickAddStack.Children.Add(fishQuickStatusTb);
        fishQuickAddCard.Child = fishQuickAddStack;
        fishToolsPanel.Children.Add(fishQuickAddCard);

        void RefreshFishToolsBar()
        {
            var fp = ResolveActiveFishProvider();
            fishToolsPanel.Visibility = fp is not null ? Visibility.Visible : Visibility.Collapsed;
            if (fp is null) return;
            bool hasQuery = !string.IsNullOrWhiteSpace(searchBox.Text);
            fishOnlineSearchBtn.IsEnabled = hasQuery && !fishSearching;
            fishOnlineSearchBtn.Content = L10n.T(fishSearching ? "搜索中…" : "在线搜 Fish");
            fishQuickAddCard.Visibility = fishAddOpen ? Visibility.Visible : Visibility.Collapsed;
        }
        refreshFishBarRef = RefreshFishToolsBar;

        fishQuickAddToggleBtn.Click += (_, _) =>
        {
            fishAddOpen = !fishAddOpen;
            fishQuickStatusTb.Visibility = Visibility.Collapsed;
            RefreshFishToolsBar();
        };

        searchBox.TextChanged += (_, _) =>
        {
            if (string.IsNullOrWhiteSpace(searchBox.Text) && fishSearchActiveQuery is not null)
                ClearFishOnlineSearch();
            RefreshFishToolsBar();
            RebuildList();
        };
        searchBox.KeyDown += async (_, e) =>
        {
            if (e.Key == global::Windows.System.VirtualKey.Enter &&
                ResolveActiveFishProvider() is { } fp &&
                !string.IsNullOrWhiteSpace(searchBox.Text))
            {
                e.Handled = true;
                await RunFishOnlineSearchAsync(fp, searchBox.Text ?? "", 1, append: false);
            }
        };
        RebuildSourceTabsData();
        RefreshSourcePills();
        RefreshFishToolsBar();
        RebuildList();

        var root = new StackPanel
        {
            Spacing = 9,
            Padding = new Thickness(20, 14, 20, 14),
        };
        root.Children.Add(YYChrome.MakeDialogHeader(
            title,
            string.IsNullOrWhiteSpace(roleName)
                ? L10n.T($"共 {allVoices.Count} 个可用音色 · 点「试听」即时对比")
                : L10n.T($"为「{roleName}」挑选专属声音"),
            () => { dialogOpen = false; AudioPlayer.StopActivePreview(); dlgRef?.Hide(); },
            dark,
            titleSize: 16));
        root.Children.Add(sourceScroller);
        root.Children.Add(auditionStrip);
        root.Children.Add(searchLangGrid);
        root.Children.Add(fishToolsPanel);
        root.Children.Add(new ScrollViewer
        {
            MaxHeight = 350,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listStack,
        });

        dlgRef = YYChrome.CreateFluentDialog(xamlRoot, dark, 560, root, tint: library.Prefs.Tint);
        dlgRef.Opened += (_, _) => searchBox.Focus(FocusState.Programmatic);
        dlgRef.Closed += (_, _) =>
        {
            dialogOpen = false;
            previewSeq++;
            previewingVoiceId = null;
            AudioPlayer.StopActivePreview();
        };
        await dlgRef.ShowSafeAsync(library.Prefs.Tint);
    }

    private void OpenMiniPlayer()
    {
        App.CurrentApp.ShowMiniPlayer(this);
    }

    // Event handlers
    private void ListenBtn_Click(object sender, RoutedEventArgs e) => ToggleListenPlayback();

    private async Task ExportCurrentChapterAudioAsync()
    {
        if (_disposed || RootGrid.XamlRoot is not { } xr) return;
        string chapTitle = ResolveCurrentChapterTitle();
        await ChapterAudioExporter.ShowExportChapterDialogAsync(
            xr,
            _ownerWindow,
            _library,
            _audio,
            _bookId,
            _currentSection,
            _detail.Summary.Title,
            chapTitle,
            _detail.Summary.Language,
            msg => ShowReaderAlert(msg));
    }
    private void TtsPlayPause_Click(object sender, RoutedEventArgs e) => ToggleListenPlayback();
    private void TtsPrev_Click(object sender, RoutedEventArgs e) { _ttsFollowPage = true; _audio.Previous(); }
    private void TtsNext_Click(object sender, RoutedEventArgs e) { _ttsFollowPage = true; _audio.Next(); }
    private void TtsStepMode_Click(object sender, RoutedEventArgs e)
    {
        bool next = !_audio.StepBySentence;
        _audio.StepBySentence = next;
        _library.Prefs.StepBySentence = next;
        _library.SavePrefs();
        if (next)
        {
            if (!_library.Prefs.StepGuideSeen)
            {
                ShowStepGuideRibbon();
            }
            else
            {
                ShowReaderAlert($"{L10n.T("逐句模式")} · {L10n.T("每句停下")}");
            }
        }
        else
        {
            StepGuideHost.Visibility = Visibility.Collapsed;
            ShowReaderAlert(L10n.T("已切回连播模式"));
        }
        UpdateTtsBarVisuals();
    }

    private void TtsStepGuide_Click(object sender, RoutedEventArgs e)
    {
        if (StepGuideHost.Visibility == Visibility.Visible)
        {
            DismissStepGuide();
        }
        else
        {
            ShowStepGuideRibbon();
            UpdateTtsBarVisuals();
        }
    }

    private void DismissStepGuide()
    {
        if (StepGuideHost.Visibility != Visibility.Visible) return;
        StepGuideHost.Visibility = Visibility.Collapsed;
        if (!_library.Prefs.StepGuideSeen)
        {
            _library.Prefs.StepGuideSeen = true;
            _library.SavePrefs();
        }
        UpdateTtsBarVisuals();
    }

    private void ShowStepGuideRibbon()
    {
        if (_disposed) return;
        bool dark = CurrentPaperChrome?.IsDark ?? ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var root = new StackPanel { Spacing = 8 };

        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var badge = new Border
        {
            Width = 22,
            Height = 22,
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(tc.AccentSoft),
            VerticalAlignment = VerticalAlignment.Center,
            Child = YYIcons.Make("arrow-down-circle", 13, ThemeHelper.Brush(tc.Accent)),
        };
        Grid.SetColumn(badge, 0);
        header.Children.Add(badge);

        var title = new TextBlock
        {
            Text = L10n.T("逐句朗读"),
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(title, 1);
        header.Children.Add(title);

        var sub = new TextBlock
        {
            Text = L10n.T("· 每句读完自动停下"),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 14, 0),
        };
        Grid.SetColumn(sub, 2);
        header.Children.Add(sub);

        var closeBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("xmark", 10.5, ThemeHelper.Brush(p.T2)),
            Width = 24,
            Height = 24,
            MinWidth = 24,
            MinHeight = 24,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            UseSystemFocusVisuals = false,
        };
        ToolTipService.SetToolTip(closeBtn, L10n.T("关闭提示"));
        closeBtn.Click += (_, _) => DismissStepGuide();
        Grid.SetColumn(closeBtn, 3);
        header.Children.Add(closeBtn);
        root.Children.Add(header);

        var keysRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 12,
            VerticalAlignment = VerticalAlignment.Center,
        };

        void AddKeyPair(string[] keys, string label)
        {
            var pair = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var kbdGroup = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 3,
                VerticalAlignment = VerticalAlignment.Center,
            };
            foreach (var key in keys)
            {
                kbdGroup.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(5),
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1, 1, 1, 2),
                    Padding = new Thickness(6, 1, 6, 1),
                    MinWidth = 22,
                    MinHeight = 22,
                    Child = new TextBlock
                    {
                        Text = key,
                        FontSize = 11,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                    },
                });
            }
            pair.Children.Add(kbdGroup);
            pair.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
            });
            keysRow.Children.Add(pair);
        }

        AddKeyPair(["↑", "↓"], L10n.T("上下句"));
        AddKeyPair(["←"], L10n.T("重播"));
        AddKeyPair(["→"], L10n.T("句末停"));
        AddKeyPair([L10n.T("空格")], L10n.T("播停"));
        AddKeyPair(["H"], L10n.T("划线"));

        keysRow.Children.Add(new Border
        {
            Width = 1,
            Height = 12,
            Background = ThemeHelper.Brush(p.Line),
            VerticalAlignment = VerticalAlignment.Center,
        });

        keysRow.Children.Add(new TextBlock
        {
            Text = L10n.T("点正文任意句直达"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T2),
            VerticalAlignment = VerticalAlignment.Center,
        });

        root.Children.Add(keysRow);

        var card = L10n.Skip(new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(14, 10, 12, 11),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Child = root,
        });
        ThemeHelper.ApplyControlThemeResources(card.Resources, dark, _library.Prefs.Tint);

        StepGuideHost.Content = card;
        StepGuideHost.Visibility = Visibility.Visible;
    }

    private bool IsStepModeArrowActive() =>
        _audio is not null
        && _audio.StepBySentence
        && (_ttsSessionActive || _audio.IsPlaying || _speakingSentence >= 0);

    private bool TryHandleStepModeArrowKey(string direction)
    {
        if (!IsStepModeArrowActive()) return false;
        switch (direction)
        {
            case "down":
                _ttsFollowPage = true;
                if (_speakingSentence < 0) StartListenFromCurrentPage();
                else _audio.Next();
                return true;
            case "up":
                _ttsFollowPage = true;
                if (_speakingSentence < 0) StartListenFromCurrentPage();
                else _audio.Previous();
                return true;
            case "left":
                _ttsFollowPage = true;
                if (_speakingSentence < 0) StartListenFromCurrentPage();
                else _audio.ReplayCurrent();
                return true;
            case "right":
                _audio.FinishCurrentSentence();
                return true;
            default:
                return false;
        }
    }

    private bool TryHandleStepModeHighlightKey()
    {
        if (!IsStepModeArrowActive()) return false;
        int target = _speakingSentence >= 0 ? _speakingSentence : _audio.CurrentSentence;
        if (target < 0 || target >= _currentSentences.Count) return false;
        MarkHeardSentence(target);
        return true;
    }

    private void OnAudioMarkHeardRequested(int sentenceIdx)
    {
        if (_disposed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed) MarkHeardSentence(sentenceIdx);
        });
    }

    private void MarkHeardSentence(int sentenceIdx)
    {
        if (sentenceIdx < 0 || sentenceIdx >= _currentSentences.Count) return;
        string raw = _currentSentences[sentenceIdx];
        string trimmed = raw.Trim();
        if (string.IsNullOrEmpty(trimmed)) return;
        int startOff = raw.IndexOf(trimmed, StringComparison.Ordinal);
        if (startOff < 0) startOff = 0;
        int endOff = startOff + trimmed.Length;
        try
        {
            var known = _library.GetMarks(_bookId).Select(m => m.Id).ToHashSet(StringComparer.Ordinal);
            var made = _library.Core.MarkHeard(
                _bookId,
                _currentSection,
                new TextPoint((uint)sentenceIdx, (uint)startOff),
                new TextPoint((uint)sentenceIdx, (uint)endOff),
                trimmed,
                PreferredHighlightStyle());
            bool isNew = !known.Contains(made.Id);
            _ = RefreshSectionOverlaysAsync();
            if (_rightPaneOpen) RenderRightPane();
            ShowReaderAlert(
                isNew ? L10n.T("已标注刚听到的句子") : L10n.T("该句已有划线"),
                isNew ? L10n.T("撤销") : null,
                isNew
                    ? () =>
                    {
                        try { _library.DeleteMark(_bookId, made.Id); } catch { }
                        _ = RefreshSectionOverlaysAsync();
                        if (_rightPaneOpen) RenderRightPane();
                    }
                    : null);
        }
        catch { }
    }

    private void TtsRate_Click(object sender, RoutedEventArgs e)
    {
        double[] rates = [0.8, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];
        int idx = Array.FindIndex(rates, r => Math.Abs(r - _audio.Rate) < 0.05);
        ApplyTtsRate(rates[(idx + 1) % rates.Length]);
    }

    private void TtsPureListen_Click(object sender, RoutedEventArgs e)
    {
        bool entering = ListenOnlyCover.Visibility != Visibility.Visible;
        if (entering) SetListenOnlyLyricsVisible(false);
        ListenOnlyCover.Visibility = entering ? Visibility.Visible : Visibility.Collapsed;
        UpdateListenOnlyContent();
        ApplyPaperAndChrome();
        if (entering) PeekFloatingBar(2600);
    }

    private void TtsOpenMiniPlayer_Click(object sender, RoutedEventArgs e) => OpenMiniPlayer();

    private void TtsStop_Click(object sender, RoutedEventArgs e)
    {
        StepGuideHost.Visibility = Visibility.Collapsed;
        _audio.Pause();
        _ttsSessionActive = false;
        DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Book);
        SetListenOnlyLyricsVisible(false);
        ListenOnlyCover.Visibility = Visibility.Collapsed;
        SyncBottomChromeMode();
        SyncReaderStepMode();
        if (_pager.IsInitialized) _ = _pager.Current.SetActiveAsync(null);
        ApplyPaperAndChrome();
        StateChanged?.Invoke();
    }

    // IMiniPlayerSource methods
    void IMiniPlayerSource.TogglePlayPause() { if (!_disposed) ToggleListenPlayback(); }
    void IMiniPlayerSource.SkipPrevious() { if (_disposed) return; _ttsFollowPage = true; _audio.Previous(); }
    void IMiniPlayerSource.SkipNext() { if (_disposed) return; _ttsFollowPage = true; _audio.Next(); }
    void IMiniPlayerSource.CycleRate() { if (!_disposed) TtsRate_Click(this, new RoutedEventArgs()); }
    void IMiniPlayerSource.SetRate(double rate) { if (!_disposed) ApplyTtsRate(Math.Clamp(rate, 0.5, 3.0)); }
    void IMiniPlayerSource.JumpToSource()
    {
        if (_disposed) return;
        var tab = _ownerTab ?? _ownerWindow.FindTabByBookId(_bookId);
        if (tab is not null)
        {
            App.CurrentApp.RestoreAndSelectTab(_ownerWindow, tab);
        }
        else
        {
            App.CurrentApp.ShowShelf();
        }
    }

    private void DisposeAudioPlayer()
    {
        try
        {
            _library.Sync.LibraryChanged -= OnSyncLibraryChanged;
            _library.Kosync.ProgressChanged -= OnKosyncProgressChanged;
            _library.AudiobookWork.StatusChanged -= OnAudiobookWorkStatusChanged;
            _library.AudiobookWork.TimingsChanged -= OnAudiobookTimingsChanged;
            TheatreWorker.Shared.Updated -= OnTheatreWorkerUpdated;
        }
        catch { }
        try
        {
            if (_audio is not null)
            {
                _audio.SentenceStarted -= OnAudioSentenceStarted;
                _audio.SentenceProgressSynced -= OnAudioSentenceProgressSynced;
                _audio.PlayStateChanged -= OnAudioPlayStateChanged;
                _audio.SectionFinished -= OnAudioSectionFinished;
                _audio.PreviousSectionRequested -= OnAudioPreviousSectionRequested;
                _audio.SynthesisError -= OnAudioSynthesisError;
                _audio.SleepStateChanged -= OnAudioSleepStateChanged;
                _audio.SleepStopped -= OnAudioSleepStopped;
                _audio.PairedSentenceActive -= OnAudioPairedSentenceActive;
                _audio.MarkHeardRequested -= OnAudioMarkHeardRequested;
                _audio.SmartRewound -= OnAudioSmartRewound;
                _audio.Pause();
                _audio.Dispose();
            }
        }
        catch { }
        try { App.CurrentApp.ClearActiveMiniPlayerSource(this); } catch { }
        try { App.CurrentApp.ReleaseAudioClaim(this); } catch { }
        try { _library.SystemIntegration.ClearAudioSource(this); } catch { }
    }
}
