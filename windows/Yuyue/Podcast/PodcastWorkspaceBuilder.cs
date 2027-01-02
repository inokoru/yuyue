using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;
using WinRT.Interop;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.Reader;
using Yuyue.Shelf;
using Yuyue.Speech;
using Yuyue.UI.Controls;
using Yuyue.UI.Shell;
using TimeSpan = System.TimeSpan;
using XamlLine = Microsoft.UI.Xaml.Shapes.Line;

namespace Yuyue.Podcast;

/// <summary>
/// 1:1 implementation of macOS <c>MacPodcastView.swift</c>, <c>PodcastReaderView.swift</c>,
/// <c>PodcastSharedUI.swift</c> (<c>PodcastDrawerContentView</c>), <c>PodcastStudioSheet.swift</c>,
/// and <c>PodcastAddSheet.swift</c>:
/// - Asymmetric 2-column workspace (independent left station ScrollViewer + pinned right literary desk)
/// - Overlay 386px stationery right drawer with contextually paired tabs (<c>原声书摘 | 稍后听</c> vs <c>声音卡 | 本机整理</c>)
/// - Zero-button lightweight <see cref="TextBlock"/> / <see cref="Hyperlink"/> transcript rendering + in-place turn &amp; scrubber updates
/// - Single-row 44px slim player bar with dynamic-width segmented chapter/ad/clip scrubber + non-modal floating <c>插话</c> card
/// - Frameless warm-paper <c>PodcastStudioSheet</c> and <c>PodcastAddSheet</c> via <see cref="YYChrome.CreateFluentDialog"/> + <see cref="YYChrome.ShowSafeAsync"/>.
/// </summary>
public sealed partial class PodcastWorkspaceBuilder : IDisposable
{
    private sealed record ExternalShowEntry(string Key, string Title, string? ChannelId, string? ArtworkUrl);

    private sealed record PlayerSegment(
        int Id,
        int? TopicIndex,
        string Title,
        double StartSec,
        double EndSec,
        bool IsAd,
        bool HasBookMention,
        double[] ClipTimes)
    {
        public double Duration => Math.Max(1.0, EndSec - StartSec);
    }

    private sealed record SegLayout(PlayerSegment Seg, double X, double Width);

    /// <summary>Unified playback speed presets shared with Audiobook &amp; Reader (0.8×–3×).</summary>
    private static readonly double[] SupportedRates = [0.8, 1.0, 1.1, 1.2, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];
    private static readonly double[] CycleRates = [0.8, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0];
    private static readonly ReadHighlightStyle[] ReadHighlightStyles =
    [
        ReadHighlightStyle.Text,
        ReadHighlightStyle.Fill,
        ReadHighlightStyle.Sweep,
        ReadHighlightStyle.Focus,
        ReadHighlightStyle.Line,
    ];

    private sealed class TurnVisualMeta
    {
        public required int TurnIndex { get; init; }
        public required string SentenceId { get; init; }
        public required MagazineSentence Sentence { get; init; }
        public required string DisplayText { get; init; }
        public SubtitleWord[] Words { get; set; } = [];
        public required FontFamily Font { get; init; }
        public Dictionary<string, string>? CoachTerms { get; init; }
        public required HashSet<string> UnknownWords { get; init; }
        public required TextBlock MainTb { get; init; }
        public required Border Card { get; init; }
        public required TextBlock TimeTb { get; init; }
        public required StackPanel BodyPanel { get; init; }
        public TextBlock? ClippedBadge { get; init; }
        public Button? PeekButton { get; init; }
        public bool IsClipped { get; set; }
        public int LastActiveWordIndex { get; set; } = -1;
        public bool HighlightApplied { get; set; }
    }

    private readonly UI.Shell.ILibraryHost _shelf;
    private readonly LibraryService _library;
    private readonly AudioPlayer _ttsPlayer;
    private readonly MediaPlayer _mediaPlayer;
    private readonly MediaPlayer _clipPreviewPlayer;
    private readonly DispatcherTimer _mediaPosTimer;
    private readonly DispatcherTimer _ttsWordTimer;
    private readonly DispatcherTimer _eqPulseTimer;

    public string? OpenIssueId { get; set; }
    public bool IsPlaying => _playing;

    private string _selectedShowKey = "all"; // all | studio | show:<titleOrChannel>
    private bool _allCollapsed;
    private readonly HashSet<string> _collapsedGroups = [];
    private readonly HashSet<string> _expandedSkipIds = [];
    private readonly HashSet<int> _peekedTurnIndices = [];

    // Live discovery cache
    private IReadOnlyList<PodcastSearchHitDto>? _discoveredShows;
    private bool _loadingDiscovery;
    private readonly HashSet<string> _subscribingFeedUrls = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _loadingMoreChannelIds = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _exhaustedChannelIds = new(StringComparer.OrdinalIgnoreCase);

    // Right-edge 386px Stationery Overlay Drawer (clips | later | voices | local)
    private bool _drawerOpen;
    private string _drawerTab = "clips";
    private bool _hasNewClipDot;
    private string? _focusClipIdOnOpen;
    private string? _playingClipId;
    private (int AudioFiles, long AudioBytes, int ClipFiles, long ClipBytes)? _cachedStorageStats;
    private bool _loadingStorageStats;

    // Inline PodcastReaderView & Playback state (separated playing vs open reader!)
    private bool _disposed;
    private PodcastTrack _track = PodcastTrack.Original;
    private bool _blindListen;
    private int _playingTurnIdx;
    private MagazineSentence[] _playingSentences = [];
    private int _readerTurnIdx;
    private MagazineSentence[] _readerSentences = [];
    private bool _playing;
    private bool _usingExternalMedia;
    private double _rate = 1.0;
    private string? _playingIssueId;
    private string? _transcribingIssueId;
    private string _transcribeStatus = "";
    private CancellationTokenSource? _transcribeCts;
    private string? _fetchingTranscriptIssueId;
    private bool _stepMode;
    private SentencePlayState _sentencePlayState = SentencePlayState.Stopped;
    private bool _stepGuideOpen;
    private bool _listenCardOpen;
    private Flyout? _activeListenFlyout;
    private ScrollViewer? _transcriptScroll;
    private Flyout? _activeVocabFlyout;
    private (FrameworkElement Anchor, string Word)? _lastClosedVocab;
    private DateTime _lastClosedVocabUtc = DateTime.MinValue;
    private int _vocabLookupVersion;
    private string? _followSentenceId;
    private string? _loadedMediaSrc;
    private bool _mediaOpened;
    private bool _seekPending;
    private double? _pendingInitialSeekSec;
    private double _lastPausedMediaSec;
    private double? _seekGuardTargetSec;
    private DateTime _seekGuardUntilUtc = DateTime.MinValue;
    private DateTime _lastSavedPosUtc = DateTime.MinValue;
    private DateTime _lastInlineLinkClickUtc = DateTime.MinValue;
    private DateTime _ttsTurnStartUtc;
    private double _ttsTurnBaseSec;
    private Border? _followStripHost;
    private Button? _slimStepGuideBtn;
    private TextBox? _stationCmdBox;
    private Border? _commandDropdownHost;
    private StackPanel? _commandDropdownStack;
    private bool _isPreviewingInterruptAnswer;
    private bool _eqPulseToggle;
    private readonly List<Border[]> _liveEqBarSets = [];

    // Live in-place references for open InlineEpisodeReader (zero RefreshCurrentSubPage on ticks!)
    private readonly List<Border> _turnCardElements = [];
    private readonly Dictionary<int, TurnVisualMeta> _turnVisualByIndex = [];
    private bool _readerDarkTheme;
    private PodcastIssue? _renderedReaderIssue;
    private ContentPresenter? _slimPlayIconHost;
    private Grid? _slimCenterGrid;
    private TextBlock? _slimClockTb;
    private TextBlock? _slimChapterBtnLabel;
    private Action<double>? _redrawSlimScrubber;
    private StackPanel? _slimClipBtnContent;
    private StackPanel? _topClipBtnContent;
    private Button? _slimInterruptBtn;
    private Button? _slimShadowBtn;
    private Button? _slimVolumeBtn;
    private bool _clipFlashActive;

    // Live in-place references for Station Desk Tabletop Player
    private string? _renderedDeskIssueId;
    private ContentPresenter? _deskPlayIconHost;
    private TextBlock? _deskStatusMetaTb;
    private TextBlock? _deskSpeakerTb;
    private TextBlock? _deskExcerptTb;
    private TextBlock? _deskClockPosTb;
    private TextBlock? _deskClockDurTb;
    private Action<double>? _redrawDeskScrubber;
    private Button? _deskVolumeBtn;
    private readonly Dictionary<string, float> _lastNonZeroVolumes = new(StringComparer.Ordinal);
    private readonly HashSet<string> _autoTranscribeSkippedIds = new(StringComparer.Ordinal);
    private string? _autoStartingIssueId;
    private bool _suppressNextCancelToast;
    private bool _pendingDeferredRefresh;
    private TextBlock? _transcribeStatusHeadline;

    // Non-modal floating bottom 插话 (Cut-In Q&A) state
    private bool _interruptOpen;
    private bool _interruptSending;
    private bool _interruptListening;
    private bool _interruptVoiceBusy;
    private bool _interruptWasPlayingExternal;
    private bool _interruptWasPlayingTts;
    private string _interruptQuestion = "";
    private string? _interruptVoiceHint;
    private PodcastInterrupt? _latestInterruptReply;
    private CancellationTokenSource? _interruptMicCts;
    private OfflineMicCapture? _interruptOfflineCapture;
    private Border? _interruptCardHost;
    private TextBox? _interruptInputBox;

    // Unified focused 专注跟读 (Shadowing Practice) centered overlay state
    private bool _shadowingOpen;
    private Border? _shadowingCardHost;
    private Action? _shadowingDispose;
    private CancellationTokenSource? _shadowingClipCts;
    private double? _shadowingSavedRate;

    public PodcastWorkspaceBuilder(UI.Shell.ILibraryHost shelf, LibraryService library)
    {
        _shelf = shelf;
        _library = library;
        _rate = library.Prefs.PodcastRate > 0 ? Math.Clamp(library.Prefs.PodcastRate, 0.8, 3.0) : 1.0;
        _stepMode = library.Prefs.PodcastStepBySentence;
        _ttsPlayer = new AudioPlayer(library);
        try { App.CurrentApp.BindAudioClaimOwner(_ttsPlayer, _shelf); } catch { }
        _ttsPlayer.SentenceFinished += OnStudioTurnFinished;

        _mediaPlayer = new MediaPlayer { AudioCategory = MediaPlayerAudioCategory.Speech, AutoPlay = false };
        _mediaPlayer.CommandManager.IsEnabled = false;
        var smtc = _mediaPlayer.SystemMediaTransportControls;
        smtc.IsEnabled = true;
        smtc.IsPlayEnabled = true;
        smtc.IsPauseEnabled = true;
        smtc.IsNextEnabled = true;
        smtc.IsPreviousEnabled = true;
        smtc.ButtonPressed += OnSmtcButtonPressed;

        _mediaPlayer.MediaOpened += (_, _) => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _mediaOpened = true;
            if (_pendingInitialSeekSec is double targetSec)
            {
                _pendingInitialSeekSec = null;
                try { _mediaPlayer.PlaybackSession.PlaybackRate = _rate; } catch { }
                SeekExternalMedia(targetSec);
                if (_playing && _usingExternalMedia)
                {
                    try { _mediaPlayer.Play(); } catch { }
                }
            }
        });

        _mediaPlayer.PlaybackSession.SeekCompleted += (_, _) => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _seekPending = false;
        });

        _mediaPlayer.MediaFailed += (_, _) => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _loadedMediaSrc = null;
            _mediaOpened = false;
            _pendingInitialSeekSec = null;
            _seekPending = false;
            _seekGuardTargetSec = null;
        });

        _mediaPlayer.MediaEnded += (_, _) => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            string? endedId = _playingIssueId;
            _playing = false;
            _sentencePlayState = SentencePlayState.Stopped;
            _usingExternalMedia = false;
            _mediaPosTimer?.Stop();
            SyncEqTimer();
            _library.SystemIntegration.SetAudioPlaying(_shelf, false);
            UpdateSmtcState(null, playing: false);
            if (endedId is not null && OpenIssueId == endedId)
            {
                RefreshPlayButtonsInPlace();
            }
            else
            {
                _shelf.RefreshCurrentSubPage();
            }
        });

        _clipPreviewPlayer = new MediaPlayer { AudioCategory = MediaPlayerAudioCategory.Speech, AutoPlay = false };
        _clipPreviewPlayer.MediaEnded += (_, _) => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _playingClipId = null;
            if (_drawerOpen && _drawerTab == "clips")
                _shelf.RefreshCurrentSubPage();
        });

        _mediaPosTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(75) };
        _mediaPosTimer.Tick += OnMediaPosTick;

        _ttsWordTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(75) };
        _ttsWordTimer.Tick += OnTtsWordTick;

        _eqPulseTimer = new DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(360) };
        _eqPulseTimer.Tick += (_, _) =>
        {
            if (_disposed || !_playing || _liveEqBarSets.Count == 0 || YYMotion.IsReducedMotion())
            {
                _eqPulseTimer.Stop();
                return;
            }
            _eqPulseToggle = !_eqPulseToggle;
            foreach (var bars in _liveEqBarSets)
            {
                if (bars.Length < 3) continue;
                YYMotion.AnimateScaleY(bars[0], _eqPulseToggle ? 0.90f : 0.40f, YYDuration.StandardMs, reduced: false, anchorY: 1.0f);
                YYMotion.AnimateScaleY(bars[1], _eqPulseToggle ? 0.50f : 1.00f, YYDuration.StandardMs, reduced: false, anchorY: 1.0f);
                YYMotion.AnimateScaleY(bars[2], _eqPulseToggle ? 0.80f : 0.35f, YYDuration.StandardMs, reduced: false, anchorY: 1.0f);
            }
        };
    }

    private void SyncEqTimer()
    {
        if (!_disposed && _playing && _liveEqBarSets.Count > 0)
        {
            if (!_eqPulseTimer.IsEnabled) _eqPulseTimer.Start();
        }
        else
        {
            _eqPulseTimer.Stop();
        }
    }

    private void RequestSafeSubPageRefresh()
    {
        if (_disposed) return;
        if (_shadowingOpen || _interruptOpen)
        {
            _pendingDeferredRefresh = true;
            return;
        }
        _pendingDeferredRefresh = false;
        _shelf.RefreshCurrentSubPage();
    }

    private void FlushDeferredSubPageRefresh()
    {
        if (_disposed || !_pendingDeferredRefresh || _shadowingOpen || _interruptOpen) return;
        _pendingDeferredRefresh = false;
        _shelf.RefreshCurrentSubPage();
    }

    public void OpenIssueAt(string issueId, double? seekSec = null, bool autoPlay = false)
    {
        if (_shadowingOpen) CloseShadowing();
        if (_interruptOpen) CloseInterrupt(resumeAudio: false);
        OpenIssueId = issueId;
        var issue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == issueId);
        if (issue is not null)
        {
            var sents = _playingIssueId == issueId && _playingSentences.Length > 0
                ? _playingSentences
                : LoadOrSynthesizeTranscript(issue);
            _readerSentences = sents;

            if (seekSec is double sec && sec >= 0)
            {
                int idx = sents.Length > 0 ? Array.FindLastIndex(sents, s => sec >= s.T0) : 0;
                _readerTurnIdx = Math.Max(0, idx);
                if (_playingIssueId == issueId)
                {
                    _playingTurnIdx = _readerTurnIdx;
                    if (_usingExternalMedia)
                    {
                        SeekExternalMedia(sec);
                    }
                }
                try { _library.Core.PodcastSavePlayback(issueId, sec, null); } catch { }
            }
            else if (_playingIssueId == issueId)
            {
                _readerTurnIdx = sents.Length > 0 ? Math.Clamp(_playingTurnIdx, 0, sents.Length - 1) : 0;
            }
            else if (sents.Length > 0 && issue.PositionSec > 0)
            {
                int idx = Array.FindLastIndex(sents, s => issue.PositionSec >= s.T0);
                _readerTurnIdx = Math.Max(0, idx);
            }
            else
            {
                _readerTurnIdx = 0;
            }

            _track = SupportsTrackSwitch(issue, sents) ? issue.Track : PodcastTrack.Original;
            _followSentenceId = _stepMode && sents.Length > 0
                ? sents[Math.Clamp(_readerTurnIdx, 0, sents.Length - 1)].Id
                : null;
            if (sents.Length == 0 && issue.StudioKind is null)
            {
                _ = EnsureTranscriptIfNeededAsync(issue);
            }
            if (autoPlay)
            {
                PlayIssueAtTurn(issue, sents, sents.Length > 0 ? Math.Clamp(_readerTurnIdx, 0, sents.Length - 1) : 0, exactSeekSec: seekSec);
            }
        }
    }

    private void OnSmtcButtonPressed(SystemMediaTransportControls sender, SystemMediaTransportControlsButtonPressedEventArgs args)
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _playingIssueId is null) return;
            var issue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == _playingIssueId);
            if (issue is null) return;
            switch (args.Button)
            {
                case SystemMediaTransportControlsButton.Play:
                    if (!_playing)
                    {
                        PlayIssueAtTurn(issue, _playingSentences, _playingTurnIdx);
                        if (OpenIssueId == issue.Id) RefreshPlayButtonsInPlace();
                        else _shelf.RefreshCurrentSubPage();
                    }
                    break;
                case SystemMediaTransportControlsButton.Pause:
                    if (_playing)
                    {
                        StopPlayback();
                        if (OpenIssueId == issue.Id) RefreshPlayButtonsInPlace();
                        else _shelf.RefreshCurrentSubPage();
                    }
                    break;
                case SystemMediaTransportControlsButton.Next:
                    StepPlayback(issue, _playingSentences, forward: true);
                    break;
                case SystemMediaTransportControlsButton.Previous:
                    StepPlayback(issue, _playingSentences, forward: false);
                    break;
            }
        });
    }

    private void UpdateSmtcState(PodcastIssue? issue, bool playing)
    {
        try
        {
            var smtc = _mediaPlayer.SystemMediaTransportControls;
            smtc.PlaybackStatus = playing ? MediaPlaybackStatus.Playing : MediaPlaybackStatus.Paused;
            if (issue is not null)
            {
                var updater = smtc.DisplayUpdater;
                updater.Type = MediaPlaybackType.Music;
                updater.MusicProperties.Title = issue.Title;
                updater.MusicProperties.Artist = issue.ShowTitle;
                updater.Update();
            }
        }
        catch { }
    }

    public void Dispose()
    {
        _disposed = true;
        _mediaPosTimer.Stop();
        _ttsWordTimer.Stop();
        _eqPulseTimer.Stop();
        DisposePodcastMediaHost();
        AudioPlayer.StopActivePreview();
        try { _transcribeCts?.Cancel(); _transcribeCts?.Dispose(); } catch { }
        try { _interruptMicCts?.Cancel(); _interruptMicCts?.Dispose(); } catch { }
        try { _interruptOfflineCapture?.Dispose(); } catch { }
        try { _shadowingClipCts?.Cancel(); _shadowingClipCts?.Dispose(); } catch { }
        _shadowingClipCts = null;
        try { _shadowingDispose?.Invoke(); } catch { }
        _shadowingDispose = null;
        _shadowingOpen = false;
        _shadowingCardHost = null;
        _ttsPlayer.SentenceFinished -= OnStudioTurnFinished;
        _ttsPlayer.Dispose();
        _library.SystemIntegration.SetAudioPlaying(_shelf, false);
        try { DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Podcast); } catch { }
        try { _mediaPlayer.SystemMediaTransportControls.ButtonPressed -= OnSmtcButtonPressed; } catch { }
        try { _mediaPlayer.Pause(); _mediaPlayer.Source = null; _mediaPlayer.Dispose(); } catch { }
        try { _clipPreviewPlayer.Pause(); _clipPreviewPlayer.Source = null; _clipPreviewPlayer.Dispose(); } catch { }
    }

    private void StopDrawerAudioPreviews()
    {
        _playingClipId = null;
        try
        {
            _clipPreviewPlayer.Pause();
            _clipPreviewPlayer.Source = null;
        }
        catch { }
        AudioPlayer.StopActivePreview();
    }

    private void CloseDrawer()
    {
        _drawerOpen = false;
        StopDrawerAudioPreviews();
    }

    public bool SupportsTrackSwitch(PodcastIssue? issue, MagazineSentence[]? preloaded = null)
    {
        if (issue is null) return false;
        if (issue.StudioKind == StudioKind.VocabRadio || issue.Fidelity == PodcastFidelity.L3CrossLingual)
            return true;
        var sents = preloaded is { Length: > 0 } ? preloaded : LoadOrSynthesizeTranscript(issue);
        return sents.Any(s => !string.IsNullOrWhiteSpace(s.TextTrans) || !string.IsNullOrWhiteSpace(s.CoachNote));
    }

    public bool HandleKeyDown(VirtualKey key)
    {
        if (_shadowingOpen)
        {
            if (key != VirtualKey.Escape) return false;
            CloseShadowing();
            return true;
        }
        if (OpenIssueId is string issueId)
        {
            var issue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == issueId);
            if (issue is null)
            {
                if (key == VirtualKey.Escape)
                {
                    OpenIssueId = null;
                    _shelf.RefreshCurrentSubPage();
                    return true;
                }
                return false;
            }

            if (_interruptOpen && _interruptInputBox is not null && _interruptInputBox.FocusState != FocusState.Unfocused)
            {
                if (key == VirtualKey.Escape)
                {
                    CloseInterrupt(resumeAudio: true);
                    return true;
                }
                return false;
            }

            var sents = _readerSentences.Length > 0 && _renderedReaderIssue?.Id == issueId
                ? _readerSentences
                : (_playingIssueId == issueId && _playingSentences.Length > 0 ? _playingSentences : LoadOrSynthesizeTranscript(issue));

            switch (key)
            {
                case VirtualKey.Space:
                    if (_stepMode && sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.PlayPause);
                    }
                    else if (_playing && _playingIssueId == issue.Id)
                    {
                        StopPlayback();
                        RefreshPlayButtonsInPlace();
                    }
                    else
                    {
                        PlayIssueAtTurn(issue, sents, _readerTurnIdx);
                        RefreshPlayButtonsInPlace();
                    }
                    return true;
                case VirtualKey.Up:
                    if (_stepMode && sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.Previous);
                        return true;
                    }
                    return false;
                case VirtualKey.Down:
                    if (_stepMode && sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.Next);
                        return true;
                    }
                    return false;
                case VirtualKey.Left:
                    if (_stepMode && sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.ReplayCurrent);
                        return true;
                    }
                    return false;
                case VirtualKey.Right:
                    if (_stepMode && sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.FinishCurrent);
                        return true;
                    }
                    return false;
                case (VirtualKey)219: // '[' previous sentence
                    if (sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.Previous);
                        return true;
                    }
                    return false;
                case (VirtualKey)221: // ']' next sentence
                    if (sents.Length > 0)
                    {
                        HandleStepControl(issue, sents, StepControlInput.Next);
                        return true;
                    }
                    return false;
                case VirtualKey.H:
                    if (_stepMode && sents.Length > 0)
                    {
                        _ = ClipCurrentTurnAsync(issue.Id);
                        return true;
                    }
                    return false;
                case VirtualKey.I:
                    if (_interruptOpen) CloseInterrupt(resumeAudio: true);
                    else BeginInterrupt(issue);
                    return true;
                case VirtualKey.Number1:
                    if (SupportsTrackSwitch(issue, sents)) SwitchTrack(issue.Id, issue, PodcastTrack.Original);
                    return true;
                case VirtualKey.Number2:
                    if (SupportsTrackSwitch(issue, sents)) SwitchTrack(issue.Id, issue, PodcastTrack.Dub);
                    return true;
                case VirtualKey.Number3:
                    if (SupportsTrackSwitch(issue, sents)) SwitchTrack(issue.Id, issue, PodcastTrack.Coach);
                    return true;
                case VirtualKey.Escape:
                    if (HandlePodcastMediaEscape())
                        return true;
                    if (_interruptOpen)
                    {
                        CloseInterrupt(resumeAudio: true);
                        return true;
                    }
                    if (_drawerOpen)
                    {
                        CloseDrawer();
                        _shelf.RefreshCurrentSubPage();
                        return true;
                    }
                    OpenIssueId = null;
                    _shelf.RefreshCurrentSubPage();
                    return true;
                default:
                    return false;
            }
        }

        // Station desk shortcuts
        if (_stationCmdBox is not null && _stationCmdBox.FocusState != FocusState.Unfocused)
        {
            if (key == VirtualKey.Escape)
            {
                HideCommandDropdown();
                return true;
            }
            return false;
        }

        if (key == (VirtualKey)191 && _stationCmdBox is not null) // '/'
        {
            _stationCmdBox.Focus(FocusState.Programmatic);
            return true;
        }
        if (key == VirtualKey.Escape)
        {
            if (_commandDropdownHost is { Visibility: Visibility.Visible })
            {
                HideCommandDropdown();
                return true;
            }
            if (_drawerOpen)
            {
                CloseDrawer();
                _shelf.RefreshCurrentSubPage();
                return true;
            }
        }
        if (key == VirtualKey.Space)
        {
            var target = ResolveDeskActiveIssue(_library.Podcasts.GetIssues());
            if (target is not null)
            {
                ToggleDeskIssuePlayback(target);
                return true;
            }
        }
        if (key == VirtualKey.H)
        {
            var target = ResolveDeskActiveIssue(_library.Podcasts.GetIssues());
            if (target is not null)
            {
                _ = ClipCurrentTurnAsync(target.Id);
                return true;
            }
        }
        if (key == VirtualKey.I && _playingIssueId is string pid2)
        {
            var cur = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == pid2);
            if (cur is not null)
            {
                OpenIssueId = cur.Id;
                _shelf.RefreshCurrentSubPage();
                BeginInterrupt(cur);
                return true;
            }
        }
        return false;
    }

    // ---------- Distinct External Shows (Subscribed Channels + Standalone Imported Shows) ----------

    private List<ExternalShowEntry> GetExternalShows(IReadOnlyList<PodcastChannel> channels, IReadOnlyList<PodcastIssue> allIssues)
    {
        var list = new List<ExternalShowEntry>();
        var seenTitles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var ch in channels)
        {
            string title = string.IsNullOrWhiteSpace(ch.Title) ? L10n.T("播客频道") : ch.Title.Trim();
            if (seenTitles.Add(title))
            {
                list.Add(new ExternalShowEntry("show:" + title, title, ch.Id, ch.ArtworkUrl));
            }
        }

        string standaloneFallback = L10n.T("单集导入");
        foreach (var iss in allIssues.Where(i => i.StudioKind is null))
        {
            string title = string.IsNullOrWhiteSpace(iss.ShowTitle) ? standaloneFallback : iss.ShowTitle.Trim();
            if (seenTitles.Add(title))
            {
                list.Add(new ExternalShowEntry("show:" + title, title, iss.ChannelId, iss.ArtworkUrl));
            }
        }

        return list;
    }

    private static bool MatchesExternalShow(PodcastIssue issue, ExternalShowEntry show)
    {
        if (issue.StudioKind is not null) return false;
        if (!string.IsNullOrEmpty(show.ChannelId) && issue.ChannelId == show.ChannelId) return true;
        string title = string.IsNullOrWhiteSpace(issue.ShowTitle) ? L10n.T("单集导入") : issue.ShowTitle.Trim();
        return string.Equals(title, show.Title, StringComparison.OrdinalIgnoreCase);
    }

    // ---------- Top Header ----------

    public void PopulateTopHeader(Panel leftAfterToggleHost, Panel rightHost, bool dark)
    {
        _topClipBtnContent = null;
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        if (OpenIssueId is string issueId)
        {
            var curIssue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == issueId);

            // Left: < 返回收听台
            var backSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            backSp.Children.Add(YYIcons.Make("chevron-left", 11.5, ThemeHelper.Brush(p.T1)));
            backSp.Children.Add(new TextBlock { Text = L10n.T("返回收听台"), FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
            var backBtn = new Button
            {
                Height = 32,
                MinHeight = 32,
                Padding = new Thickness(10, 0, 12, 0),
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = backSp,
            };
            backBtn.Click += (_, _) =>
            {
                if (_shadowingOpen) CloseShadowing();
                if (_interruptOpen) CloseInterrupt(resumeAudio: false);
                OpenIssueId = null;
                _shelf.RefreshCurrentSubPage();
            };
            leftAfterToggleHost.Children.Add(backBtn);

            // Right: document-level controls only (`track switch` + `字幕` + `稍后听`);
            // playback modes (`逐句模式` / `盲听`) live in the bottom slim player bar, and `原声划线` is via `H` in step mode.
            var cachedSents = _readerSentences.Length > 0 && _renderedReaderIssue?.Id == issueId
                ? _readerSentences
                : (_playingIssueId == issueId && _playingSentences.Length > 0 ? _playingSentences : null);
            bool canSwitchTrack = SupportsTrackSwitch(curIssue, cachedSents);
            if (!canSwitchTrack && _track != PodcastTrack.Original)
            {
                _track = PodcastTrack.Original;
            }
            if (canSwitchTrack)
            {
                bool isEnglishEp = curIssue is null
                    || !(curIssue.Language ?? "").StartsWith("zh", StringComparison.OrdinalIgnoreCase)
                    || curIssue.StudioKind == StudioKind.VocabRadio
                    || curIssue.Fidelity == PodcastFidelity.L3CrossLingual;
                rightHost.Children.Add(BuildTrackSegmentedControl(_track, compact: false, p, tint, nextTr => SwitchTrack(issueId, curIssue, nextTr), isEnglishEp));
            }

            if (curIssue is not null)
            {
                PopulatePodcastPaperHeaderControls(rightHost, curIssue, hasTranscript: cachedSents is { Length: > 0 }, p, tint);

                bool hasAudio = !string.IsNullOrWhiteSpace(curIssue.LocalAudioPath) || !string.IsNullOrWhiteSpace(curIssue.AudioUrl);
                bool subBusy = _transcribingIssueId == issueId || _fetchingTranscriptIssueId == issueId;
                var subMenu = new MenuFlyout();
                if (hasAudio)
                {
                    if (_transcribingIssueId == issueId)
                    {
                        var cancelTrMi = new MenuFlyoutItem { Text = L10n.T("取消生成字幕") };
                        cancelTrMi.Click += (_, _) => CancelOnDeviceTranscribe();
                        subMenu.Items.Add(cancelTrMi);
                    }
                    else
                    {
                        var genSubMi = new MenuFlyoutItem
                        {
                            Text = _readerSentences.Length == 0 ? L10n.T("立即生成逐字字幕") : L10n.T("重新生成逐字字幕"),
                        };
                        genSubMi.Click += async (_, _) => await RunOnDeviceTranscribeAsync(issueId);
                        subMenu.Items.Add(genSubMi);
                    }
                }
                if (!string.IsNullOrWhiteSpace(curIssue.TranscriptUrl))
                {
                    var fetchSubMi = new MenuFlyoutItem { Text = L10n.T("拉取节目官方字幕") };
                    var issueRef = curIssue;
                    fetchSubMi.Click += async (_, _) => await FetchRemoteTranscriptForIssueAsync(issueRef, silentIfEmpty: false);
                    subMenu.Items.Add(fetchSubMi);
                }
                if (subMenu.Items.Count > 0)
                {
                    subMenu.Items.Add(new MenuFlyoutSeparator());
                }
                var importSubMi = new MenuFlyoutItem { Text = L10n.T("改用本地字幕文件 (.srt/.vtt/.lrc/.json)…") };
                importSubMi.Click += async (_, _) => await PickAndImportSubtitleAsync(issueId);
                subMenu.Items.Add(importSubMi);
                var subBtn = MakePaperPill(subBusy ? L10n.T("字幕生成中…") : L10n.T("字幕"), accent: subBusy, p, tint);
                subBtn.Height = 28;
                subBtn.Flyout = subMenu;
                rightHost.Children.Add(subBtn);

                bool hasDownloadedAudio = _library.Podcasts.IsAudioDownloaded(curIssue);
                bool hasCachedCopy = _library.Podcasts.HasCachedAudioCopy(curIssue.Id);
                bool hasTranscriptNow = cachedSents is { Length: > 0 };
                bool isDownloadingThis = string.Equals(_downloadingAudioIssueId, curIssue.Id, StringComparison.Ordinal);
                if (hasAudio || hasTranscriptNow)
                {
                    var audioExportMenu = new MenuFlyout();
                    var issueRef = curIssue;
                    if (!hasDownloadedAudio && !string.IsNullOrWhiteSpace(curIssue.AudioUrl))
                    {
                        var dlMi = new MenuFlyoutItem { Text = L10n.T("下载音频"), IsEnabled = !isDownloadingThis };
                        dlMi.Click += async (_, _) => await DownloadIssueAudioWithToastAsync(issueRef);
                        audioExportMenu.Items.Add(dlMi);
                    }
                    else if (hasDownloadedAudio)
                    {
                        audioExportMenu.Items.Add(new MenuFlyoutItem { Text = L10n.T("已下载离线音频"), IsEnabled = false });
                        if (hasCachedCopy)
                        {
                            var rmMi = new MenuFlyoutItem { Text = L10n.T("移除离线音频") };
                            rmMi.Click += (_, _) =>
                            {
                                _library.Podcasts.RemoveDownloadedAudio(issueRef.Id);
                                _shelf.ShowToast(L10n.T("已移除离线音频"), canUndo: false);
                                _shelf.RefreshCurrentSubPage();
                            };
                            audioExportMenu.Items.Add(rmMi);
                        }
                    }

                    if (audioExportMenu.Items.Count > 0)
                        audioExportMenu.Items.Add(new MenuFlyoutSeparator());

                    bool hasTranscriptCap = hasTranscriptNow;
                    var exportMi = new MenuFlyoutItem { Text = L10n.T("导出音频与字幕") };
                    exportMi.Click += async (_, _) => await ShowPodcastExportDialogAsync(issueRef, hasTranscriptCap);
                    audioExportMenu.Items.Add(exportMi);

                    audioExportMenu.Items.Add(new MenuFlyoutSeparator());
                    var mgrMi = new MenuFlyoutItem { Text = L10n.T("下载与字幕管理") };
                    mgrMi.Click += async (_, _) => await ShowPodcastDownloadsManagerDialogAsync();
                    audioExportMenu.Items.Add(mgrMi);

                    string audioPillLabel = isDownloadingThis
                        ? L10n.T("正在下载…")
                        : (hasDownloadedAudio ? L10n.T("已下载离线音频") : L10n.T("下载音频"));
                    var audioExpBtn = MakePaperPill(audioPillLabel, accent: hasDownloadedAudio || isDownloadingThis, p, tint);
                    audioExpBtn.Height = 28;
                    audioExpBtn.Flyout = audioExportMenu;
                    rightHost.Children.Add(audioExpBtn);
                }

                bool inLater = curIssue.Placement == PodcastPlacement.Archive;
                var laterBtn = MakePaperPill(inLater ? L10n.T("✓ 稍后听") : L10n.T("稍后听"), accent: inLater, p, tint);
                laterBtn.Height = 28;
                laterBtn.Click += (_, _) =>
                {
                    var nextPl = inLater ? PodcastPlacement.Desk : PodcastPlacement.Archive;
                    try { _library.Core.PodcastSetPlacement(issueId, nextPl); } catch { }
                    _shelf.ShowToast(inLater ? L10n.T("已移回收听台") : L10n.T("已存入稍后听"), canUndo: false);
                    _shelf.RefreshCurrentSubPage();
                };
                rightHost.Children.Add(laterBtn);
            }

            _topClipBtnContent = null;
            return;
        }

        // Workspace header (MacPodcastView.swift:383-477): Recessed matte bookplate tray with show artwork/monogram + expanded title on active show!
        var channels = _library.Podcasts.GetChannels();
        var allIssues = _library.Podcasts.GetIssues();
        var externalShows = GetExternalShows(channels, allIssues);
        if (_selectedShowKey != "all" && _selectedShowKey != "studio" && externalShows.All(s => s.Key != _selectedShowKey))
        {
            _selectedShowKey = "all";
        }

        var trayRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3 };

        // 1. All Shows Grid Button
        bool allOn = _selectedShowKey == "all";
        var allBtn = new Button
        {
            Width = 28,
            Height = 26,
            MinWidth = 28,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(4),
            Background = allOn ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
            BorderBrush = allOn ? ThemeHelper.Brush(dark ? Color.FromArgb(24, 255, 255, 255) : p.Line) : null,
            BorderThickness = new Thickness(allOn ? 1 : 0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("grid-all", 13.5, ThemeHelper.Brush(allOn ? p.T1 : p.T3)),
        };
        ToolTipService.SetToolTip(allBtn, L10n.T("全部节目"));
        allBtn.Click += (_, _) => { _selectedShowKey = "all"; _shelf.RefreshCurrentSubPage(); };
        trayRow.Children.Add(allBtn);

        void AddShowTrayButton(string key, string title, string? artworkUrl, bool isStudio, PodcastChannel? channel = null)
        {
            bool on = _selectedShowKey == key;
            var contentSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            contentSp.Children.Add(BuildShowMark(title, artworkUrl, isStudio, 19, p, tint));
            if (on)
            {
                contentSp.Children.Add(new TextBlock
                {
                    Text = title,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 1,
                    MaxWidth = 128,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 3, 0),
                });
            }

            var btn = new Button
            {
                MinWidth = 30,
                Height = 28,
                MinHeight = 28,
                Padding = new Thickness(5.5, 0, 5.5, 0),
                CornerRadius = new CornerRadius(8),
                Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                BorderBrush = on ? ThemeHelper.Brush(dark ? Color.FromArgb(24, 255, 255, 255) : p.Line) : null,
                BorderThickness = new Thickness(on ? 0.5 : 0),
                UseSystemFocusVisuals = false,
                Content = contentSp,
            };
            if (channel is not null)
            {
                btn.ContextFlyout = BuildChannelContextMenu(channel);
            }
            ToolTipService.SetToolTip(btn, title);
            string k = key;
            btn.Click += (_, _) =>
            {
                _selectedShowKey = _selectedShowKey == k ? "all" : k;
                _shelf.RefreshCurrentSubPage();
            };
            trayRow.Children.Add(btn);
        }

        AddShowTrayButton("studio", L10n.T("书房电台"), null, isStudio: true);
        foreach (var show in externalShows.Take(5))
        {
            var matchedCh = show.ChannelId is { Length: > 0 } cid
                ? channels.FirstOrDefault(c => c.Id == cid)
                : channels.FirstOrDefault(c => string.Equals(c.Title, show.Title, StringComparison.OrdinalIgnoreCase));
            AddShowTrayButton(show.Key, show.Title, show.ArtworkUrl, isStudio: false, channel: matchedCh);
        }

        var trayScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            MaxWidth = 520,
            Content = trayRow,
        };
        leftAfterToggleHost.Children.Add(new Border
        {
            Height = 32,
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            Padding = new Thickness(2),
            VerticalAlignment = VerticalAlignment.Center,
            Child = trayScroll,
        });

        if (channels.Count > 0)
        {
            var subsTip = Tr3($"已订阅频道（{channels.Count}）", $"已訂閱頻道（{channels.Count}）", $"Subscribed Shows ({channels.Count})");
            var subsBtn = MakeCircleIconButton("list", subsTip, p);
            AutomationProperties.SetAutomationId(subsBtn, "yy.podcast.allSubs");
            subsBtn.Flyout = BuildAllSubscriptionsFlyout(channels, allIssues, p, tint, dark);
            if (channels.Count > 1)
            {
                var hostGrid = new Grid { Width = 32, Height = 32 };
                hostGrid.Children.Add(subsBtn);
                hostGrid.Children.Add(new Border
                {
                    MinWidth = 15,
                    Height = 15,
                    Padding = new Thickness(3.5, 0, 3.5, 0),
                    CornerRadius = new CornerRadius(999),
                    Background = ThemeHelper.Brush(p.T1),
                    BorderBrush = ThemeHelper.Brush(p.Bg),
                    BorderThickness = new Thickness(1.5),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, -3, -3, 0),
                    IsHitTestVisible = false,
                    Child = new TextBlock
                    {
                        Text = channels.Count.ToString(),
                        FontSize = 9.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.Card),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center,
                    },
                });
                rightHost.Children.Add(hostGrid);
            }
            else
            {
                rightHost.Children.Add(subsBtn);
            }

            var refBtn = MakeCircleIconButton("refresh", L10n.T("刷新全部已订阅频道"), p);
            refBtn.Click += async (_, _) =>
            {
                refBtn.IsEnabled = false;
                int ok = 0;
                foreach (var c in channels)
                {
                    try { await _library.Podcasts.AddUrlOrFeedAsync(c.FeedUrl, putLatestOnDesk: false, isRefresh: true); ok++; } catch { }
                }
                _exhaustedChannelIds.Clear();
                refBtn.IsEnabled = true;
                _shelf.RefreshBooks();
                _shelf.ShowToast(
                    Tr3($"已刷新 {ok} 档订阅", $"已重新整理 {ok} 檔訂閱", ok == 1 ? "Refreshed 1 show" : $"Refreshed {ok} shows"),
                    canUndo: false);
            };
            rightHost.Children.Add(refBtn);
        }

        var downloadsMgrBtn = MakeCircleIconButton("drive", L10n.T("下载与字幕管理"), p);
        downloadsMgrBtn.Click += async (_, _) => await ShowPodcastDownloadsManagerDialogAsync();
        rightHost.Children.Add(downloadsMgrBtn);

        var addShowBtn = MakeCircleIconButton("plus", L10n.T("添加节目 · 粘贴链接 / OPML / 本地音频"), p);
        addShowBtn.Click += async (_, _) => await ShowAddPodcastSheetAsync();
        rightHost.Children.Add(addShowBtn);
    }

    private void OpenDrawer(string tab, string? focusClipId = null)
    {
        StopDrawerAudioPreviews();
        _drawerTab = tab;
        _drawerOpen = true;
        _focusClipIdOnOpen = focusClipId;
        if (tab is "clips" or "later") _hasNewClipDot = false;
        _shelf.RefreshCurrentSubPage();
    }

    public void RenderInto(StackPanel host, bool dark)
    {
        host.Children.Clear();
        _liveEqBarSets.Clear();
        SyncEqTimer();
        ClearLiveReaderRefs();
        ClearLiveDeskRefs();

        if (OpenIssueId is string iid)
        {
            var issue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == iid);
            if (issue is not null)
            {
                var readerBody = BuildInlineEpisodeReader(issue, dark);
                var wrappedReader = WrapWithOptionalDrawer(readerBody, dark);
                BindViewportHeight(wrappedReader, host);
                host.Children.Add(wrappedReader);
                return;
            }
            OpenIssueId = null;
        }

        if (_shadowingOpen) CloseShadowing();
        if (_interruptOpen) CloseInterrupt(resumeAudio: false);
        _shelf.SetBottomDock(null);
        var deskBody = BuildStationWorkspace(dark);
        var wrappedDesk = WrapWithOptionalDrawer(deskBody, dark);
        BindViewportHeight(wrappedDesk, host);
        host.Children.Add(wrappedDesk);
    }

    private void BindViewportHeight(FrameworkElement targetRoot, StackPanel host)
    {
        void SyncHeight()
        {
            var sv = host.Parent as ScrollViewer;
            double rawH = sv is not null && sv.ActualHeight > 120
                ? sv.ActualHeight - sv.Padding.Top - sv.Padding.Bottom - 2
                : ((_shelf.Content as FrameworkElement)?.ActualHeight ?? 760) - 92 - (sv?.Padding.Top ?? 4) - (sv?.Padding.Bottom ?? 40);
            double h = Math.Max(420, rawH);
            if (double.IsNaN(targetRoot.Height) || Math.Abs(targetRoot.Height - h) > 1.0)
                targetRoot.Height = h;
        }

        SyncHeight();
        SizeChangedEventHandler? onSvSize = null;
        if (host.Parent is ScrollViewer parentSv)
        {
            onSvSize = (_, _) => SyncHeight();
            parentSv.SizeChanged += onSvSize;
        }
        targetRoot.Loaded += (_, _) => SyncHeight();
        targetRoot.Unloaded += (_, _) =>
        {
            if (onSvSize is not null && host.Parent is ScrollViewer pSv)
                pSv.SizeChanged -= onSvSize;
        };
    }

    private void ClearLiveReaderRefs()
    {
        _turnCardElements.Clear();
        _turnVisualByIndex.Clear();
        _renderedReaderIssue = null;
        DetachPodcastMediaOverlays();
        _slimPlayIconHost = null;
        _slimCenterGrid = null;
        _slimClockTb = null;
        _slimChapterBtnLabel = null;
        _redrawSlimScrubber = null;
        _slimClipBtnContent = null;
        _slimInterruptBtn = null;
        _slimShadowBtn = null;
        _slimVolumeBtn = null;
        _interruptCardHost = null;
        _interruptInputBox = null;
        _shadowingCardHost = null;
        _transcribeStatusHeadline = null;
        if (OpenIssueId is null && _shadowingOpen)
        {
            _shadowingOpen = false;
            var disp = _shadowingDispose;
            _shadowingDispose = null;
            try { disp?.Invoke(); } catch { }
            StopPodcastShadowingPlayback();
        }
        _activeListenFlyout = null;
        _listenCardOpen = false;
        _transcriptScroll = null;
        if (_activeVocabFlyout is not null)
        {
            try { _activeVocabFlyout.Hide(); } catch { }
            _activeVocabFlyout = null;
        }
        _lastClosedVocab = null;
        _vocabLookupVersion++;
    }

    private void ClearLiveDeskRefs()
    {
        _renderedDeskIssueId = null;
        _deskPlayIconHost = null;
        _deskStatusMetaTb = null;
        _deskSpeakerTb = null;
        _deskExcerptTb = null;
        _deskClockPosTb = null;
        _deskClockDurTb = null;
        _redrawDeskScrubber = null;
        _deskVolumeBtn = null;
        _stationCmdBox = null;
        _commandDropdownHost = null;
        _commandDropdownStack = null;
    }

    // ---------- Overlay 386px Right Drawer (Never Squishes Main Layout!) ----------

    private FrameworkElement WrapWithOptionalDrawer(FrameworkElement mainBody, bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);

        var overlayRoot = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        overlayRoot.Children.Add(mainBody);

        if (!_drawerOpen)
        {
            // Detached right-edge 36px circular drawer triggers (MacPodcastView.swift:270-276)
            var floatRail = new StackPanel
            {
                Spacing = 10,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, -16, 0, 0),
            };
            var clipsBtn = MakeCircleIconButton("bookmark", L10n.T("原声书摘 · 稍后听"), p, _hasNewClipDot, tint);
            clipsBtn.Width = 36;
            clipsBtn.Height = 36;
            clipsBtn.CornerRadius = new CornerRadius(18);
            clipsBtn.Click += (_, _) => OpenDrawer("clips");
            floatRail.Children.Add(clipsBtn);

            var voicesBtn = MakeCircleIconButton("wave", L10n.T("声音卡 · 本机整理"), p);
            voicesBtn.Width = 36;
            voicesBtn.Height = 36;
            voicesBtn.CornerRadius = new CornerRadius(18);
            voicesBtn.Click += (_, _) => OpenDrawer("voices");
            floatRail.Children.Add(voicesBtn);

            overlayRoot.Children.Add(floatRail);
            return overlayRoot;
        }

        // Subtle clickable scrim + 386px floating stationery drawer above content
        var scrim = new Border
        {
            Background = new SolidColorBrush(dark ? Color.FromArgb(72, 0, 0, 0) : Color.FromArgb(22, 0, 0, 0)),
            CornerRadius = new CornerRadius(12),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        scrim.PointerPressed += (_, e) =>
        {
            e.Handled = true;
            CloseDrawer();
            _shelf.RefreshCurrentSubPage();
        };
        overlayRoot.Children.Add(scrim);

        var drawer = BuildRightDrawer(dark);
        drawer.Width = 386;
        drawer.HorizontalAlignment = HorizontalAlignment.Right;
        drawer.VerticalAlignment = VerticalAlignment.Stretch;
        drawer.Margin = new Thickness(0, 6, 4, 6);
        ThemeHelper.ApplyElevation(drawer, overlayRoot, 22f);
        overlayRoot.Children.Add(drawer);

        return overlayRoot;
    }

    // ---------- 1. 双栏收听台工作区（MacPodcastView.swift 1:1） ----------

    private PodcastIssue? ResolveDeskActiveIssue(IReadOnlyList<PodcastIssue> allIssues)
    {
        return (_playingIssueId is not null ? allIssues.FirstOrDefault(x => x.Id == _playingIssueId) : null)
            ?? allIssues.FirstOrDefault(x => x.PositionSec > 0)
            ?? allIssues.FirstOrDefault();
    }

    private FrameworkElement BuildStationWorkspace(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        Color leafSurface = dark ? Color.FromArgb(255, 31, 30, 28) : Color.FromArgb(255, 248, 245, 239);

        var allIssues = _library.Podcasts.GetIssues();
        var channels = _library.Podcasts.GetChannels();
        var externalShows = GetExternalShows(channels, allIssues);
        var clips = _library.Core.PodcastClips(null);

        if (_discoveredShows is null && !_loadingDiscovery && externalShows.Count == 0)
        {
            EnsureDiscoveryLoadedAsync();
        }

        var workspace = new Grid
        {
            ColumnSpacing = 32,
            Margin = new Thickness(4, 4, 48, 0),
            VerticalAlignment = VerticalAlignment.Stretch,
            Background = new SolidColorBrush(Colors.Transparent),
            IsTabStop = true,
        };
        workspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        workspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(376) });
        workspace.PointerPressed += (_, _) => HideCommandDropdown();

        // ===== 左栏：收听台（独立 ScrollViewer，滚动绝不带动右侧书桌） =====
        var leftCol = new StackPanel { Spacing = 12, Padding = new Thickness(0, 0, 6, 32) };

        // Build structured non-duplicating sections matching MacPodcastView.swift:481-584
        var sections = new List<(string Id, string Title, string Meta, Button? ActionPill, PodcastIssue[] Issues, bool IsStudioSection, bool IsPlayingGroup, PodcastChannel? Channel, PodcastChannel? LoadMoreChannel)>();

        if (_selectedShowKey == "all")
        {
            var inProgress = allIssues.Where(i => i.PositionSec > 5).ToArray();
            var inProgressIds = inProgress.Select(i => i.Id).ToHashSet(StringComparer.Ordinal);
            if (inProgress.Length > 0)
            {
                var resumeBtn = MakePaperPill(L10n.T("接着听"), accent: false, p, tint);
                var firstIp = inProgress[0];
                resumeBtn.Click += (_, _) => ToggleDeskIssuePlayback(firstIp, forcePlay: true);
                sections.Add(("playing-now", L10n.T("正在听"), $"{inProgress.Length} 期未完", resumeBtn, inProgress, false, true, null, null));
            }

            var studioAll = allIssues.Where(i => i.StudioKind is not null).ToArray();
            var studioRest = studioAll.Where(i => !inProgressIds.Contains(i.Id)).ToArray();
            if (studioAll.Length == 0 || studioRest.Length > 0)
            {
                string studioMeta = studioAll.Length == 0
                    ? L10n.T("由你的书架生成")
                    : (studioRest.Length < studioAll.Length
                        ? $"其余 {studioRest.Length} 期 · 由你的书架生成"
                        : $"{studioRest.Length} 期 · 由你的书架生成");
                var brewBtn = MakePaperPill(L10n.T("+ 生成一期"), accent: true, p, tint);
                brewBtn.Click += async (_, _) => await ShowStudioSheetAsync();
                sections.Add(("studio", L10n.T("书房电台"), studioMeta, brewBtn, studioRest, studioAll.Length == 0, false, null, null));
            }

            foreach (var show in externalShows)
            {
                var showAll = allIssues.Where(i => MatchesExternalShow(i, show)).OrderByDescending(i => i.PublishedAt).ToArray();
                var rest = showAll.Where(i => !inProgressIds.Contains(i.Id)).ToArray();
                if (rest.Length == 0) continue;
                string prefix = rest.Length < showAll.Length ? $"其余 {rest.Length} 期" : $"{rest.Length} 期";
                bool hasEnglish = rest.Any(i => (i.Language ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase));
                string suffix = hasEnglish ? L10n.T(" · 外语伴听就绪") : L10n.T(" · 原声访谈");
                var matchedCh = show.ChannelId is { Length: > 0 } cid
                    ? channels.FirstOrDefault(c => c.Id == cid)
                    : channels.FirstOrDefault(c => string.Equals(c.Title, show.Title, StringComparison.OrdinalIgnoreCase));
                Button? viewAllBtn = null;
                if (rest.Length > 6 || matchedCh is not null)
                {
                    var keyCapture = show.Key;
                    viewAllBtn = MakePaperPill(L10n.T("查看全部"), accent: false, p, tint);
                    viewAllBtn.Click += (_, _) => { _selectedShowKey = keyCapture; _shelf.RefreshCurrentSubPage(); };
                }
                sections.Add((show.Key, show.Title, prefix + suffix, viewAllBtn, rest.Take(6).ToArray(), false, false, matchedCh, null));
            }
        }
        else if (_selectedShowKey == "studio")
        {
            var studioAll = allIssues.Where(i => i.StudioKind is not null).ToArray();
            var brewBtn = MakePaperPill(L10n.T("+ 生成一期"), accent: true, p, tint);
            brewBtn.Click += async (_, _) => await ShowStudioSheetAsync();
            string meta = studioAll.Length == 0 ? L10n.T("由你的书架生成") : $"{studioAll.Length} 期 · 防剧透锁";
            sections.Add(("studio", L10n.T("书房电台"), meta, brewBtn, studioAll, studioAll.Length == 0, false, null, null));
        }
        else
        {
            var matchedShow = externalShows.FirstOrDefault(s => s.Key == _selectedShowKey);
            string showName = matchedShow?.Title ?? L10n.T("收听台");
            var list = matchedShow is not null
                ? allIssues.Where(i => MatchesExternalShow(i, matchedShow)).OrderByDescending(i => i.PublishedAt).ToArray()
                : [];
            var matchedChannel = matchedShow?.ChannelId is { Length: > 0 } cid
                ? channels.FirstOrDefault(c => c.Id == cid)
                : channels.FirstOrDefault(c => string.Equals(c.Title, showName, StringComparison.OrdinalIgnoreCase));
            sections.Add((_selectedShowKey, showName, $"{list.Length} 期", null, list, false, false, null, matchedChannel));
        }

        bool showDiscovery = _selectedShowKey == "all" && externalShows.Count == 0;
        var allGroupIds = sections.Select(s => s.Id).Concat(showDiscovery ? ["discovery"] : []).ToArray();
        _allCollapsed = allGroupIds.Length > 0 && allGroupIds.All(id => _collapsedGroups.Contains(id));

        bool isSingleShowView = _selectedShowKey != "all" && _selectedShowKey != "studio";
        var leftHead = new Grid { Height = 28 };
        if (isSingleShowView)
        {
            var matchedShow = externalShows.FirstOrDefault(s => s.Key == _selectedShowKey);
            string showName = matchedShow?.Title ?? L10n.T("收听台");
            var matchedChannel = matchedShow?.ChannelId is { Length: > 0 } cid
                ? channels.FirstOrDefault(c => c.Id == cid)
                : channels.FirstOrDefault(c => string.Equals(c.Title, showName, StringComparison.OrdinalIgnoreCase));

            var backSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            backSp.Children.Add(YYIcons.Make("arrow-left", 10.5, ThemeHelper.Brush(p.T2)));
            backSp.Children.Add(new TextBlock { Text = L10n.T("返回收听台"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T1) });
            var backBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = backSp,
            };
            backBtn.Click += (_, _) => { _selectedShowKey = "all"; _shelf.RefreshCurrentSubPage(); };
            leftHead.Children.Add(backBtn);

            if (matchedChannel is not null)
            {
                var subSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                subSp.Children.Add(new TextBlock { Text = L10n.T("已订阅"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T1) });
                subSp.Children.Add(YYIcons.Make("chevron-down", 9.5, ThemeHelper.Brush(p.T3)));
                var subBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(9, 0, 9, 0),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    UseSystemFocusVisuals = false,
                    Content = subSp,
                    Flyout = BuildChannelContextMenu(matchedChannel),
                };
                ToolTipService.SetToolTip(subBtn, L10n.T("频道操作"));
                AutomationProperties.SetAutomationId(subBtn, $"yy.podcast.channelMenu.{matchedChannel.Id}");
                leftHead.Children.Add(subBtn);
            }
        }
        else
        {
            var lhSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 9, VerticalAlignment = VerticalAlignment.Center };
            string stationTitle = _selectedShowKey == "studio" ? L10n.T("书房电台") : L10n.T("收听台");
            lhSp.Children.Add(new TextBlock { Text = stationTitle, FontFamily = serif, FontSize = 16.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            lhSp.Children.Add(new TextBlock { Text = $"{allGroupIds.Length} 组 · {allIssues.Count} 期", FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            leftHead.Children.Add(lhSp);

            var headRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            if (_selectedShowKey == "all" && channels.Count > 0)
            {
                var mgrBtn = MakePaperPill(L10n.T("管理订阅"), accent: false, p, tint);
                mgrBtn.Height = 26;
                mgrBtn.Flyout = BuildAllSubscriptionsFlyout(channels, allIssues, p, tint, dark);
                headRight.Children.Add(mgrBtn);
            }
            var foldSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            foldSp.Children.Add(YYIcons.Make(_allCollapsed ? "chevron-right" : "chevron-down", 9.5, ThemeHelper.Brush(p.T2)));
            foldSp.Children.Add(new TextBlock { Text = _allCollapsed ? L10n.T("全部展开") : L10n.T("全部折叠"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T2) });
            var foldBtn = new Button
            {
                Content = foldSp,
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
            };
            foldBtn.Click += (_, _) =>
            {
                if (_allCollapsed) _collapsedGroups.Clear();
                else foreach (var gid in allGroupIds) _collapsedGroups.Add(gid);
                _shelf.RefreshCurrentSubPage();
            };
            headRight.Children.Add(foldBtn);
            leftHead.Children.Add(headRight);
        }
        leftCol.Children.Add(leftHead);

        foreach (var sec in sections)
        {
            if (sec.IsStudioSection && sec.Issues.Length == 0 && sec.ActionPill is not null)
            {
                leftCol.Children.Add(BuildStudioGroupCard([], sec.ActionPill, p, tint, serif));
            }
            else
            {
                leftCol.Children.Add(BuildStationGroupCard(sec.Id, sec.Title, sec.Meta, sec.ActionPill, sec.Issues, sec.IsPlayingGroup, sec.Channel, sec.LoadMoreChannel, p, tint, serif));
            }
        }

        if (showDiscovery)
        {
            leftCol.Children.Add(BuildDiscoveryCard(p, tint, serif));
        }

        var leftScroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalAlignment = VerticalAlignment.Stretch,
            Content = leftCol,
        };
        Grid.SetColumn(leftScroll, 0);
        workspace.Children.Add(leftScroll);

        // ===== 右栏：留白书桌（固定贴顶，绝不随左栏滚动；含悬浮命令下拉层） =====
        var rightOverlayHost = new Grid { VerticalAlignment = VerticalAlignment.Top };
        var rightCol = new StackPanel { Spacing = 0, VerticalAlignment = VerticalAlignment.Top };

        var now = DateTime.Now;
        string greeting = now.Hour switch
        {
            >= 5 and < 11 => L10n.T("早上好"),
            >= 11 and < 13 => L10n.T("中午好"),
            >= 13 and < 18 => L10n.T("下午好"),
            _ => L10n.T("晚上好"),
        };
        var greetLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        greetLine.Children.Add(new TextBlock { Text = greeting, FontFamily = serif, FontSize = 30, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
        greetLine.Children.Add(new Border
        {
            Width = 4,
            Height = 4,
            CornerRadius = new CornerRadius(2),
            Background = ThemeHelper.Brush(p.T3),
            Opacity = 0.45,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 6, 0, 0),
        });
        greetLine.Children.Add(new TextBlock
        {
            Text = FormatChineseLiteraryDate(now),
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, 0, 6),
        });
        rightCol.Children.Add(greetLine);

        // Clickable clipped quote line -> opens `.clips` drawer (MacPodcastView.swift:1079-1108)
        var latestClip = clips.FirstOrDefault();
        var quoteTb = new TextBlock
        {
            FontFamily = serif,
            FontSize = 13.5,
            LineHeight = 20,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        if (latestClip is not null)
        {
            quoteTb.Inlines.Add(new Run { Text = $"「{latestClip.QuoteText}」" });
            quoteTb.Inlines.Add(new Run
            {
                Text = $"  {latestClip.ShowTitle} · {FormatClock(latestClip.T0)}",
                FontFamily = new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
            });
        }
        else
        {
            quoteTb.Inlines.Add(new Run { Text = L10n.T("「把声音读成一本书，把书架变成一档只属于你的私人电台。」") });
            quoteTb.Inlines.Add(new Run
            {
                Text = $"  {L10n.T("书房电台")}",
                FontFamily = new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI"),
                FontSize = 11.5,
                Foreground = ThemeHelper.Brush(p.T3),
            });
        }

        var quoteBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0, 2, 0, 2),
            Margin = new Thickness(0, 8, 0, 0),
            UseSystemFocusVisuals = false,
            Content = quoteTb,
        };
        ToolTipService.SetToolTip(quoteBtn, L10n.T("查看原声书摘"));
        quoteBtn.Click += (_, _) => OpenDrawer("clips");
        rightCol.Children.Add(quoteBtn);

        // Command search bar + floating dropdown
        var cmdBox = new TextBox
        {
            PlaceholderText = L10n.T("搜节目、听过的句子，或粘贴单集链接…"),
            FontSize = 12.5,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0, 6, 0, 4),
        };
        YYChrome.StripTextBoxChrome(cmdBox);
        _stationCmdBox = cmdBox;

        var leadIconHost = new ContentPresenter
        {
            VerticalAlignment = VerticalAlignment.Center,
            Content = YYIcons.Make("search", 13.5, ThemeHelper.Brush(p.T3)),
        };
        var trailSlot = new ContentControl { VerticalAlignment = VerticalAlignment.Center };
        var slashCap = YYChrome.MakeKeycap("/", dark);
        var clearCmdBtn = new Button
        {
            Width = 20,
            Height = 20,
            MinWidth = 20,
            MinHeight = 20,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(10),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("xmark", 9.5, ThemeHelper.Brush(p.T3)),
        };
        clearCmdBtn.Click += (_, _) =>
        {
            cmdBox.Text = "";
            cmdBox.Focus(FocusState.Programmatic);
        };
        trailSlot.Content = slashCap;

        var cmdBorder = new Border
        {
            CornerRadius = new CornerRadius(11),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Margin = new Thickness(0, 14, 0, 0),
        };
        var cmdGrid = new Grid { ColumnSpacing = 8, Padding = new Thickness(12, 0, 10, 0), Height = 40 };
        cmdGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        cmdGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        cmdGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        cmdGrid.Children.Add(leadIconHost);
        Grid.SetColumn(cmdBox, 1);
        cmdGrid.Children.Add(cmdBox);
        Grid.SetColumn(trailSlot, 2);
        cmdGrid.Children.Add(trailSlot);
        cmdBorder.Child = cmdGrid;
        cmdBorder.PointerPressed += (_, e) => e.Handled = true;
        rightCol.Children.Add(cmdBorder);

        var dropdownStack = new StackPanel { Spacing = 2, Padding = new Thickness(6) };
        var dropdownBorder = new Border
        {
            Visibility = Visibility.Collapsed,
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.75),
            VerticalAlignment = VerticalAlignment.Top,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Child = dropdownStack,
        };
        dropdownBorder.PointerPressed += (_, e) => e.Handled = true;
        ThemeHelper.ApplyElevation(dropdownBorder, rightOverlayHost, 18f);
        _commandDropdownHost = dropdownBorder;
        _commandDropdownStack = dropdownStack;

        void PositionAndRebuildDropdown()
        {
            string q = cmdBox.Text.Trim();
            bool isUrl = LooksLikePodcastUrl(q);
            leadIconHost.Content = YYIcons.Make(isUrl ? "link-chain" : "search", 13.5, ThemeHelper.Brush(isUrl ? tint.Accent : p.T3));
            trailSlot.Content = string.IsNullOrEmpty(q) ? slashCap : clearCmdBtn;

            try
            {
                var pt = cmdBorder.TransformToVisual(rightOverlayHost).TransformPoint(new Point(0, cmdBorder.ActualHeight + 6));
                if (pt.Y > 20) dropdownBorder.Margin = new Thickness(0, pt.Y, 0, 0);
                else dropdownBorder.Margin = new Thickness(0, 128, 0, 0);
            }
            catch
            {
                dropdownBorder.Margin = new Thickness(0, 128, 0, 0);
            }

            PopulateCommandDropdown(dropdownStack, q, allIssues, clips, p, tint);
        }

        cmdBox.GotFocus += (_, _) =>
        {
            cmdBorder.Background = ThemeHelper.Brush(p.Card);
            cmdBorder.BorderBrush = ThemeHelper.Brush(tint.Edge);
            cmdBorder.BorderThickness = new Thickness(1);
            PositionAndRebuildDropdown();
            dropdownBorder.Visibility = Visibility.Visible;
        };
        cmdBox.LostFocus += (_, _) =>
        {
            cmdBorder.Background = ThemeHelper.Brush(p.Inset);
            cmdBorder.BorderBrush = ThemeHelper.Brush(p.Line);
            cmdBorder.BorderThickness = new Thickness(0.5);
        };
        cmdBox.TextChanged += (_, _) =>
        {
            PositionAndRebuildDropdown();
            dropdownBorder.Visibility = Visibility.Visible;
        };
        cmdBox.KeyDown += async (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                e.Handled = true;
                HideCommandDropdown();
                return;
            }
            if (e.Key != VirtualKey.Enter || string.IsNullOrWhiteSpace(cmdBox.Text)) return;
            e.Handled = true;
            string q = cmdBox.Text.Trim();
            HideCommandDropdown();
            if (LooksLikePodcastUrl(q))
            {
                await ImportUrlDirectFromDeskAsync(q, cmdBox);
            }
            else
            {
                await ShowAddPodcastSheetAsync(q);
            }
        };

        // 5 Circular Quick-Launch Buttons (MacPodcastView.swift:1344-1392)
        var quickGrid = new Grid { ColumnSpacing = 6, Margin = new Thickness(0, 16, 0, 0) };
        (string Icon, string Label, Func<Task> Act)[] quicks =
        [
            ("plus", L10n.T("生成一期"), () => ShowStudioSheetAsync()),
            ("checklist-lines", L10n.T("书房周刊"), () => OpenOrBrewStudioAsync(StudioKind.WeeklyDigest)),
            ("circles-venn", L10n.T("跨书圆桌"), () => OpenOrBrewStudioAsync(StudioKind.Roundtable)),
            ("translate", L10n.T("生词伴听"), () => OpenOrBrewStudioAsync(StudioKind.VocabRadio)),
            ("link-chain", L10n.T("粘贴单集链接"), () => PasteLinkOrFocusSearchAsync(cmdBox)),
        ];
        for (int i = 0; i < quicks.Length; i++)
        {
            quickGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var (icon, lbl, act) = quicks[i];
            var sp = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
            var circle = new Button
            {
                Width = 42,
                Height = 42,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(21),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                HorizontalAlignment = HorizontalAlignment.Center,
                UseSystemFocusVisuals = false,
                Content = YYIcons.Make(icon, 15, ThemeHelper.Brush(p.T1)),
            };
            var fn = act;
            circle.Click += async (_, _) => await fn();
            sp.Children.Add(circle);
            sp.Children.Add(new TextBlock { Text = lbl, FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Center });
            Grid.SetColumn(sp, i);
            quickGrid.Children.Add(sp);
        }
        rightCol.Children.Add(quickGrid);

        // Single Compact Tabletop Listening Card (stale extra 原声书摘 card removed!)
        var activeIssue = ResolveDeskActiveIssue(allIssues);
        var tabletopCard = BuildTabletopPlayerCard(activeIssue, p, tint, serif, leafSurface);
        tabletopCard.Margin = new Thickness(0, 20, 0, 0);
        rightCol.Children.Add(tabletopCard);

        rightOverlayHost.Children.Add(rightCol);
        Canvas.SetZIndex(dropdownBorder, 40);
        rightOverlayHost.Children.Add(dropdownBorder);

        Grid.SetColumn(rightOverlayHost, 1);
        workspace.Children.Add(rightOverlayHost);
        return workspace;
    }

    private void HideCommandDropdown()
    {
        if (_commandDropdownHost is not null)
            _commandDropdownHost.Visibility = Visibility.Collapsed;
    }

    private void PopulateCommandDropdown(
        StackPanel stack,
        string rawQuery,
        IReadOnlyList<PodcastIssue> allIssues,
        PodcastClip[] clips,
        YYPalette p,
        YYTintColors tint)
    {
        stack.Children.Clear();
        string q = rawQuery.Trim();

        Button MakeDropRow(string icon, string title, string sub, string trailing, Action onClick)
        {
            var g = new Grid { ColumnSpacing = 9, Padding = new Thickness(9, 7, 9, 7) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            g.Children.Add(new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(p.Inset),
                Child = YYIcons.Make(icon, 11.5, ThemeHelper.Brush(p.T2)),
            });

            var m = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            m.Children.Add(new TextBlock { Text = title, FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
            m.Children.Add(new TextBlock { Text = sub, FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
            Grid.SetColumn(m, 1);
            g.Children.Add(m);

            var trailTb = new TextBlock { Text = trailing, FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(trailTb, 2);
            g.Children.Add(trailTb);

            var b = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(8),
                UseSystemFocusVisuals = false,
                Content = g,
            };
            b.Click += (_, _) => onClick();
            return b;
        }

        if (string.IsNullOrEmpty(q))
        {
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T("快捷直达"),
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T3),
                Margin = new Thickness(9, 4, 9, 2),
            });
            stack.Children.Add(MakeDropRow(
                "link-chain",
                L10n.T("粘贴单集链接或 RSS（免订阅直听）"),
                L10n.T("支持小宇宙、Apple Podcasts、单集网页或音频直链"),
                L10n.T("去导入"),
                async () => { HideCommandDropdown(); await ShowAddPodcastSheetAsync(); }));
            stack.Children.Add(MakeDropRow(
                "wave",
                L10n.T("导入本地音频文件"),
                L10n.T("把 .mp3 / .m4a 放进收听台，同名 .srt/.vtt/.lrc 字幕自动匹配"),
                L10n.T("选择"),
                async () => { HideCommandDropdown(); await PickAndImportLocalAudioAsync(); }));
            stack.Children.Add(MakeDropRow(
                "list",
                L10n.T("导入 OPML 订阅列表"),
                L10n.T("从其他播客应用一键迁入"),
                L10n.T("导入"),
                async () => { HideCommandDropdown(); await PickAndImportOpmlAsync(); }));
            return;
        }

        if (LooksLikePodcastUrl(q))
        {
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T("识别到链接"),
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T3),
                Margin = new Thickness(9, 4, 9, 2),
            });
            stack.Children.Add(MakeDropRow(
                "link-chain",
                L10n.T("直接导入此单集 / RSS"),
                q,
                L10n.T("导入"),
                async () => { HideCommandDropdown(); await ImportUrlDirectFromDeskAsync(q, _stationCmdBox); }));
            return;
        }

        var matchingIssues = allIssues
            .Where(i => i.Title.Contains(q, StringComparison.OrdinalIgnoreCase) || i.ShowTitle.Contains(q, StringComparison.OrdinalIgnoreCase))
            .Take(4)
            .ToArray();
        if (matchingIssues.Length > 0)
        {
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T("本地单集"),
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T3),
                Margin = new Thickness(9, 4, 9, 2),
            });
            foreach (var iss in matchingIssues)
            {
                var target = iss;
                stack.Children.Add(MakeDropRow(
                    target.StudioKind is not null ? "book-open" : "radio",
                    target.Title,
                    target.ShowTitle,
                    L10n.T("打开"),
                    () =>
                    {
                        HideCommandDropdown();
                        OpenIssueAt(target.Id);
                        _shelf.RefreshCurrentSubPage();
                    }));
            }
        }

        var matchingClips = clips
            .Where(c => c.QuoteText.Contains(q, StringComparison.OrdinalIgnoreCase))
            .Take(2)
            .ToArray();
        if (matchingClips.Length > 0)
        {
            stack.Children.Add(new TextBlock
            {
                Text = L10n.T("听过的书摘"),
                FontSize = 10.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T3),
                Margin = new Thickness(9, 4, 9, 2),
            });
            foreach (var cl in matchingClips)
            {
                var targetClip = cl;
                stack.Children.Add(MakeDropRow(
                    "bookmark",
                    $"「{targetClip.QuoteText}」",
                    $"{targetClip.ShowTitle} · {FormatClock(targetClip.T0)}",
                    L10n.T("听原处"),
                    () =>
                    {
                        HideCommandDropdown();
                        OpenIssueAt(targetClip.IssueId, targetClip.T0);
                        _shelf.RefreshCurrentSubPage();
                    }));
            }
        }

        string queryCopy = q;
        stack.Children.Add(MakeDropRow(
            "search",
            $"在公开播客目录搜索「{queryCopy}」",
            L10n.T("查找 RSS 订阅源并加入收听台"),
            L10n.T("搜索"),
            async () =>
            {
                HideCommandDropdown();
                await ShowAddPodcastSheetAsync(queryCopy);
            }));
    }

    private async Task OpenOrBrewStudioAsync(StudioKind kind)
    {
        var existing = _library.Podcasts.GetIssues().FirstOrDefault(i => i.StudioKind == kind);
        if (existing is not null)
        {
            OpenIssueAt(existing.Id);
            _shelf.RefreshCurrentSubPage();
            return;
        }
        await ShowStudioSheetAsync(kind);
    }

    private async Task PasteLinkOrFocusSearchAsync(TextBox cmdBox)
    {
        try
        {
            var dpv = Clipboard.GetContent();
            if (dpv.Contains(StandardDataFormats.Text))
            {
                string clip = (await dpv.GetTextAsync()).Trim();
                if (LooksLikePodcastUrl(clip) && !clip.Contains('\n') && clip.Length < 400)
                {
                    cmdBox.Text = clip;
                }
            }
        }
        catch { }
        cmdBox.Focus(FocusState.Programmatic);
    }

    private async Task ImportUrlDirectFromDeskAsync(string url, TextBox? cmdBox)
    {
        try
        {
            var (_, single) = await _library.Podcasts.AddUrlOrFeedAsync(url, putLatestOnDesk: true);
            if (cmdBox is not null) cmdBox.Text = "";
            if (single is not null) OpenIssueAt(single.Id);
            _shelf.RefreshBooks();
            _shelf.ShowToast(L10n.T("已导入并加入收听台"), canUndo: false);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "解析失败，请确认链接有效后重试"), canUndo: false);
        }
    }

    private async Task PickAndImportLocalAudioAsync()
    {
        string? path = await NativePickerHelper.PickSingleFileAsync(_shelf.OwnerWindow, [".mp3", ".m4a", ".wav", ".flac"]);
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            var iss = await _library.Podcasts.ImportLocalAudioAsync(path);
            _shelf.RefreshBooks();
            _shelf.ShowToast($"已将《{iss.Title}》加入收听台", canUndo: false);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "导入失败，请确认音频文件完整后重试"), canUndo: false);
        }
    }

    private async Task PickAndImportOpmlAsync()
    {
        string? path = await NativePickerHelper.PickSingleFileAsync(_shelf.OwnerWindow, [".opml", ".xml"]);
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            int cnt = await _library.Podcasts.ImportOpmlAsync(path);
            _shelf.RefreshBooks();
            _shelf.ShowToast($"已导入 {cnt} 档播客订阅", canUndo: false);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "OPML 导入失败，请确认文件格式完整"), canUndo: false);
        }
    }

    private void EnsureDiscoveryLoadedAsync()
    {
        if (_loadingDiscovery) return;
        _loadingDiscovery = true;
        _ = Task.Run(async () =>
        {
            try
            {
                var charts = await _library.Podcasts.FetchItunesTopChartsAsync();
                _shelf.DispatcherQueue.TryEnqueue(() =>
                {
                    if (_disposed) return;
                    _discoveredShows = charts;
                    _loadingDiscovery = false;
                    if (OpenIssueId is null) _shelf.RefreshCurrentSubPage();
                });
            }
            catch
            {
                _shelf.DispatcherQueue.TryEnqueue(() =>
                {
                    if (_disposed) return;
                    _loadingDiscovery = false;
                });
            }
        });
    }

    // ---------- 2. 右侧 386px 文房抽屉（1:1 PodcastDrawerContentView + 非破坏性内联随想框） ----------

    private Border BuildRightDrawer(bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        Color leafSurface = dark ? Color.FromArgb(255, 31, 30, 28) : Color.FromArgb(255, 248, 245, 239);

        var clips = _library.Core.PodcastClips(null);
        var laterList = _library.Podcasts.GetIssues(PodcastPlacement.Archive)
            .Concat(_library.Podcasts.GetIssues(PodcastPlacement.Newsstand))
            .DistinctBy(x => x.Id)
            .ToArray();
        int clonedCount = _library.LiveVoice.GetClonedCards().Count;
        int voiceCount = 4 + clonedCount;

        var outer = new Grid();
        outer.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        outer.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        outer.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // Contextually paired 2-tab capsule (PodcastSharedUI.swift:619-628):
        // Bookmark trigger opens `原声书摘 | 稍后听`; Wave trigger opens `声音卡 | 本机整理`
        bool isClipLaterPair = _drawerTab is "clips" or "later";
        (string Key, string Label)[] visibleTabs = isClipLaterPair
            ? [("clips", $"原声书摘 · {clips.Length}"), ("later", $"稍后听 · {laterList.Length}")]
            : [("voices", $"声音卡 · {voiceCount}"), ("local", L10n.T("本机整理"))];

        var topHeader = new Grid { Padding = new Thickness(16, 12, 14, 12), ColumnSpacing = 8 };
        topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var pairRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var (k, lbl) in visibleTabs)
        {
            bool on = _drawerTab == k;
            var tb = new Button
            {
                Content = lbl,
                Height = 25,
                MinHeight = 25,
                Padding = new Thickness(11, 0, 11, 0),
                FontSize = 11.5,
                FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(on ? p.T1 : p.T3),
                Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                BorderBrush = on ? ThemeHelper.Brush(p.Line) : null,
                BorderThickness = new Thickness(on ? 0.5 : 0),
                CornerRadius = new CornerRadius(12.5),
                UseSystemFocusVisuals = false,
            };
            string nextTab = k;
            tb.Click += (_, _) => { StopDrawerAudioPreviews(); _drawerTab = nextTab; _shelf.RefreshCurrentSubPage(); };
            pairRow.Children.Add(tb);
        }

        topHeader.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(15),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Padding = new Thickness(2.5),
            Child = pairRow,
        });

        // Subtle switch-pair icon button so user can jump between the two pairs without closing
        var switchPairBtn = MakeCircleIconButton(isClipLaterPair ? "wave" : "bookmark", isClipLaterPair ? L10n.T("切换到声音卡 · 本机整理") : L10n.T("切换到原声书摘 · 稍后听"), p);
        switchPairBtn.Width = 28;
        switchPairBtn.Height = 28;
        switchPairBtn.CornerRadius = new CornerRadius(14);
        switchPairBtn.Click += (_, _) =>
        {
            StopDrawerAudioPreviews();
            _drawerTab = isClipLaterPair ? "voices" : "clips";
            if (_drawerTab == "clips") _hasNewClipDot = false;
            _shelf.RefreshCurrentSubPage();
        };
        Grid.SetColumn(switchPairBtn, 2);
        topHeader.Children.Add(switchPairBtn);

        var closeBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("xmark", 12, ThemeHelper.Brush(p.T3)),
        };
        ToolTipService.SetToolTip(closeBtn, L10n.T("关闭"));
        closeBtn.Click += (_, _) => { CloseDrawer(); _shelf.RefreshCurrentSubPage(); };
        Grid.SetColumn(closeBtn, 3);
        topHeader.Children.Add(closeBtn);
        outer.Children.Add(topHeader);

        var divider = new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) };
        Grid.SetRow(divider, 1);
        outer.Children.Add(divider);

        var bodyStack = new StackPanel { Spacing = 10, Padding = new Thickness(16) };
        string? pendingFocusClip = _focusClipIdOnOpen;
        _focusClipIdOnOpen = null;

        switch (_drawerTab)
        {
            case "clips":
            {
                if (clips.Length == 0)
                {
                    var emptySp = new StackPanel { Spacing = 6 };
                    emptySp.Children.Add(new TextBlock { Text = L10n.T("暂无原声书摘"), FontFamily = serif, FontSize = 14.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                    emptySp.Children.Add(new TextBlock
                    {
                        Text = L10n.T("逐句模式下按 H，即可截取当前句子的原声片段永久留存，整集音频清理后也不丢失。"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                        LineHeight = 19,
                    });
                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(14),
                        Child = emptySp,
                    });
                }

                foreach (var cl in clips)
                {
                    var item = cl;
                    bool isPlayingClip = _playingClipId == item.Id;
                    double dur = Math.Max(1.0, item.T1 - item.T0);

                    var sp = new StackPanel { Spacing = 8 };
                    sp.Children.Add(new TextBlock
                    {
                        Text = $"「{item.QuoteText}」",
                        FontFamily = serif,
                        FontSize = 13.5,
                        Foreground = ThemeHelper.Brush(p.T1),
                        TextWrapping = TextWrapping.Wrap,
                        LineHeight = 21,
                    });

                    var metaRow = new Grid { ColumnSpacing = 6 };
                    metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    metaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    metaRow.Children.Add(new TextBlock
                    {
                        Text = $"{item.ShowTitle} · {FormatClock(item.T0)}",
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T3),
                        VerticalAlignment = VerticalAlignment.Center,
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                    });

                    string? clipPath = !string.IsNullOrWhiteSpace(item.AudioRelPath)
                        ? Path.Combine(_library.Core.PodcastClipsDir(), item.AudioRelPath)
                        : null;
                    var replayBtn = MakePaperPill(isPlayingClip ? L10n.T("播放中…") : $"▶ {dur:0.0}s", accent: isPlayingClip, p, tint);
                    replayBtn.Height = 23;
                    replayBtn.FontSize = 10.5;
                    replayBtn.Click += (_, _) =>
                    {
                        if (_playingClipId == item.Id)
                        {
                            StopDrawerAudioPreviews();
                            _shelf.RefreshCurrentSubPage();
                            return;
                        }
                        if (!string.IsNullOrEmpty(clipPath) && File.Exists(clipPath))
                        {
                            try
                            {
                                if (_playing) StopPlayback();
                                AudioPlayer.StopActivePreview();
                                App.CurrentApp.ClaimAudioPlayback(_clipPreviewPlayer, () => _shelf.DispatcherQueue.TryEnqueue(() =>
                                {
                                    if (_disposed) return;
                                    StopDrawerAudioPreviews();
                                    if (_drawerOpen && _drawerTab == "clips")
                                        _shelf.RefreshCurrentSubPage();
                                }));
                                _clipPreviewPlayer.Pause();
                                _clipPreviewPlayer.Source = MediaSource.CreateFromUri(new Uri(clipPath));
                                _clipPreviewPlayer.Play();
                                _playingClipId = item.Id;
                                _shelf.RefreshCurrentSubPage();
                            }
                            catch { }
                        }
                        else
                        {
                            CloseDrawer();
                            OpenIssueAt(item.IssueId, item.T0, autoPlay: true);
                            _shelf.RefreshCurrentSubPage();
                        }
                    };
                    Grid.SetColumn(replayBtn, 1);
                    metaRow.Children.Add(replayBtn);

                    var jumpBtn = new Button
                    {
                        Width = 24,
                        Height = 23,
                        MinWidth = 24,
                        MinHeight = 23,
                        Padding = new Thickness(0),
                        CornerRadius = new CornerRadius(6),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Content = YYIcons.Make("chevron-right", 10.5, ThemeHelper.Brush(p.T3)),
                    };
                    ToolTipService.SetToolTip(jumpBtn, L10n.T("回到原句"));
                    jumpBtn.Click += (_, _) =>
                    {
                        CloseDrawer();
                        OpenIssueAt(item.IssueId, item.T0);
                        _shelf.RefreshCurrentSubPage();
                    };
                    Grid.SetColumn(jumpBtn, 2);
                    metaRow.Children.Add(jumpBtn);
                    sp.Children.Add(metaRow);

                    // Non-destructive inline dashed rule + `添一句随想…` TextBox (PodcastSharedUI.swift:761-775)
                    var dashRule = new XamlLine
                    {
                        X1 = 0,
                        X2 = 310,
                        Y1 = 0,
                        Y2 = 0,
                        Stroke = ThemeHelper.Brush(p.Line),
                        StrokeThickness = 0.75,
                        StrokeDashArray = new DoubleCollection { 3, 3 },
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        Margin = new Thickness(0, 2, 0, 0),
                    };
                    sp.SizeChanged += (_, se) => { if (se.NewSize.Width > 8) dashRule.X2 = se.NewSize.Width; };
                    sp.Children.Add(dashRule);

                    string cid = item.Id;
                    var noteBox = new TextBox
                    {
                        Text = _library.Podcasts.GetClipThought(item),
                        PlaceholderText = L10n.T("添一句随想…"),
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T2),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        Padding = new Thickness(0, 2, 0, 2),
                    };
                    YYChrome.StripTextBoxChrome(noteBox);
                    noteBox.LostFocus += (_, _) => _library.Podcasts.SetClipThought(cid, noteBox.Text);
                    noteBox.KeyDown += (_, ke) =>
                    {
                        if (ke.Key == VirtualKey.Enter)
                        {
                            ke.Handled = true;
                            _library.Podcasts.SetClipThought(cid, noteBox.Text);
                            _shelf.ShowToast(L10n.T("已记下随想"), canUndo: false);
                        }
                    };
                    if (pendingFocusClip == cid)
                    {
                        noteBox.Loaded += (_, _) => noteBox.Focus(FocusState.Programmatic);
                    }
                    sp.Children.Add(noteBox);

                    var ctx = YYContextMenu.CreateLazy(
                        () => ThemeHelper.IsDark(_library.Prefs.ToElementTheme()),
                        () => _library.Prefs.Tint,
                        m =>
                        {
                            m.AddItem("跳到原句", "arrow-up-right", () =>
                            {
                                CloseDrawer();
                                OpenIssueAt(item.IssueId, item.T0);
                                _shelf.RefreshCurrentSubPage();
                            });
                            m.AddItem("删除书摘", "trash", () =>
                            {
                                try { _library.Core.PodcastDeleteClip(cid); } catch { }
                                _shelf.RefreshCurrentSubPage();
                            }, danger: true);
                        });

                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(13, 12, 13, 10),
                        ContextFlyout = ctx,
                        Child = sp,
                    });
                }
                break;
            }
            case "later":
            {
                if (laterList.Length == 0)
                {
                    bodyStack.Children.Add(new TextBlock
                    {
                        Text = L10n.T("「稍后听」暂无内容 · 在搜索栏粘贴单集链接或点击书签即可收藏"),
                        FontSize = 12.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                        TextAlignment = TextAlignment.Center,
                        Margin = new Thickness(8, 32, 8, 32),
                    });
                }
                else
                {
                    var listStack = new StackPanel { Spacing = 0 };
                    for (int idx = 0; idx < Math.Min(24, laterList.Length); idx++)
                    {
                        if (idx > 0) listStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
                        var target = laterList[idx];
                        var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(2, 10, 2, 10) };
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                        var mark = BuildShowMark(target.ShowTitle, target.ArtworkUrl, target.StudioKind is not null, 22, p, tint);
                        mark.VerticalAlignment = VerticalAlignment.Top;
                        row.Children.Add(mark);

                        var metaSp = new StackPanel { Spacing = 2 };
                        metaSp.Children.Add(new TextBlock { Text = target.Title, FontSize = 13, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis });
                        metaSp.Children.Add(new TextBlock { Text = $"{target.ShowTitle} · {Math.Max(1, (int)Math.Round(target.DurationSec / 60.0))} 分钟", FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                        var openBtn = new Button
                        {
                            HorizontalAlignment = HorizontalAlignment.Stretch,
                            HorizontalContentAlignment = HorizontalAlignment.Left,
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                            Padding = new Thickness(0),
                            UseSystemFocusVisuals = false,
                            Content = metaSp,
                        };
                        openBtn.Click += (_, _) =>
                        {
                            CloseDrawer();
                            OpenIssueAt(target.Id);
                            _shelf.RefreshCurrentSubPage();
                        };
                        Grid.SetColumn(openBtn, 1);
                        row.Children.Add(openBtn);

                        var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
                        var playNowBtn = new Button
                        {
                            Width = 24,
                            Height = 24,
                            Padding = new Thickness(0),
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                            UseSystemFocusVisuals = false,
                            Content = YYIcons.Make("play", 10, ThemeHelper.Brush(p.T3), filled: true),
                        };
                        ToolTipService.SetToolTip(playNowBtn, L10n.T("立即收听"));
                        playNowBtn.Click += (_, _) =>
                        {
                            try { _library.Core.PodcastSetPlacement(target.Id, PodcastPlacement.Desk); } catch { }
                            CloseDrawer();
                            ToggleDeskIssuePlayback(target, forcePlay: true);
                        };
                        acts.Children.Add(playNowBtn);

                        var moveDeskBtn = new Button
                        {
                            Width = 24,
                            Height = 24,
                            Padding = new Thickness(0),
                            Background = new SolidColorBrush(Colors.Transparent),
                            BorderThickness = new Thickness(0),
                            UseSystemFocusVisuals = false,
                            Content = YYIcons.Make("xmark", 10.5, ThemeHelper.Brush(p.T3)),
                        };
                        ToolTipService.SetToolTip(moveDeskBtn, L10n.T("移出稍后听"));
                        moveDeskBtn.Click += (_, _) =>
                        {
                            try { _library.Core.PodcastSetPlacement(target.Id, PodcastPlacement.Desk); } catch { }
                            _shelf.ShowToast(L10n.T("已移回收听台"), canUndo: false);
                            _shelf.RefreshCurrentSubPage();
                        };
                        acts.Children.Add(moveDeskBtn);
                        Grid.SetColumn(acts, 2);
                        row.Children.Add(acts);

                        listStack.Children.Add(row);
                    }
                    bodyStack.Children.Add(listStack);
                }
                break;
            }
            case "voices":
            {
                (string Id, string Name, string Role, string Sample)[] studioVoices =
                [
                    ("linshen", L10n.T("林深 · 书房主播"), L10n.T("本地声卡 · 沉静温和 · 书房电台默认主讲"), L10n.T("欢迎回到书房电台，所有内容都严格停在你读到的页码之前。")),
                    ("suwan", L10n.T("苏晚 · 理性对谈"), L10n.T("本地声卡 · 清晰克制 · 跨书圆桌搭档"), L10n.T("把同一件事放进另一本书的语境里重说一遍，理解才会真正立体起来。")),
                    ("clara", "Clara", L10n.T("本地声卡 · 温和英音 · 生词外语主讲"), "Let us revisit the words you highlighted this week."),
                    ("david", "David", L10n.T("本地声卡 · 沉稳英音 · 生词外语搭档"), "Every unfamiliar word makes more sense inside a living story."),
                ];
                foreach (var v in studioVoices)
                {
                    bool on = !_library.Prefs.PodcastRememberedVoices.TryGetValue(v.Id, out var rem) || rem;
                    var row = new Grid { ColumnSpacing = 8 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    row.Children.Add(BuildShowMark(v.Name, null, isStudio: true, 22, p, tint));
                    var meta = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                    meta.Children.Add(new TextBlock { Text = v.Name, FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                    meta.Children.Add(new TextBlock { Text = v.Role, FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    Grid.SetColumn(meta, 1);
                    row.Children.Add(meta);

                    var tryBtn = MakePaperPill(L10n.T("试听"), accent: false, p, tint);
                    tryBtn.Height = 24;
                    tryBtn.FontSize = 11;
                    string sample = v.Sample;
                    bool isEn = v.Id is "clara" or "david";
                    bool isFemale = v.Id is "suwan" or "clara";
                    tryBtn.Click += async (_, _) =>
                    {
                        string? vid = PickHostVoiceId(isFemale, isEn);
                        _isPreviewingInterruptAnswer = true;
                        try
                        {
                            await AudioPlayer.PreviewVoiceAsync(_library, vid, 1.0, sample);
                        }
                        finally
                        {
                            _isPreviewingInterruptAnswer = false;
                            if (_playing) App.CurrentApp.ClaimAudioPlayback(_shelf, CreateShelfPauseCallback());
                        }
                    };
                    Grid.SetColumn(tryBtn, 2);
                    row.Children.Add(tryBtn);

                    string vKey = v.Id;
                    var sw = new ToggleSwitch { IsOn = on, MinWidth = 0, OnContent = "", OffContent = "", VerticalAlignment = VerticalAlignment.Center };
                    sw.Toggled += (_, _) =>
                    {
                        _library.Prefs.PodcastRememberedVoices[vKey] = sw.IsOn;
                        _library.SavePrefs();
                    };
                    Grid.SetColumn(sw, 3);
                    row.Children.Add(sw);
                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(11, 9, 11, 9),
                        Child = row,
                    });
                }

                foreach (var cloned in _library.LiveVoice.GetClonedCards())
                {
                    var cc = cloned;
                    var cRow = new Grid { ColumnSpacing = 8 };
                    cRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    cRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var cm = new StackPanel { Spacing = 1 };
                    cm.Children.Add(new TextBlock { Text = cc.Name, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(tint.Accent) });
                    cm.Children.Add(new TextBlock { Text = L10n.T("嘉宾声纹 · 本机提取"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
                    cRow.Children.Add(cm);
                    bool isActiveCard = _library.Prefs.PodcastStudioVoiceStyle == "card:" + cc.Id;
                    var useBtn = MakePaperPill(isActiveCard ? L10n.T("当前主播") : L10n.T("设为主播"), accent: true, p, tint);
                    useBtn.Height = 24;
                    useBtn.Click += (_, _) =>
                    {
                        _library.Prefs.PodcastStudioVoiceStyle = "card:" + cc.Id;
                        _library.SavePrefs();
                        _shelf.RefreshCurrentSubPage();
                    };
                    Grid.SetColumn(useBtn, 1);
                    cRow.Children.Add(useBtn);
                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(11, 9, 11, 9),
                        Child = cRow,
                    });
                }

                var cloneBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Content = YYChrome.MakeOpenContent("克隆一个声音", ThemeHelper.Brush(p.T1), iconSize: 8.5, fontSize: 11.5),
                    FontSize = 11.5,
                };
                cloneBtn.Click += async (_, _) =>
                {
                    if (_shelf.WindowXamlRoot is { } xr)
                    {
                        var saved = await VoiceCloneAndDramaDialogs.ShowCloneVoiceDialogAsync(_shelf.OwnerWindow, xr, _library);
                        if (saved is not null) _shelf.RefreshCurrentSubPage();
                    }
                };
                bodyStack.Children.Add(cloneBtn);
                break;
            }
            default:
            {
                int chCnt = _library.Podcasts.GetChannels().Count;
                int issCnt = _library.Podcasts.GetIssues().Count;
                int clipCnt = clips.Length;
                var stats = _cachedStorageStats ?? (0, 0L, 0, 0L);
                string FormatStorageSummary((int AudioFiles, long AudioBytes, int ClipFiles, long ClipBytes) st) =>
                    $"单集缓存：{st.AudioFiles} 个文件 · {st.AudioBytes / (1024.0 * 1024.0):F1} MB\n原声书摘片段：{st.ClipFiles} 段音频 · {st.ClipBytes / (1024.0 * 1024.0):F1} MB";

                var transcribable = (OpenIssueId is not null
                    ? _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == OpenIssueId)
                    : null)
                    ?? _library.Podcasts.GetIssues().FirstOrDefault(x => x.StudioKind is null && (!string.IsNullOrEmpty(x.LocalAudioPath) || !string.IsNullOrEmpty(x.AudioUrl)));

                if (transcribable is not null && transcribable.StudioKind is null)
                {
                    var trSp = new StackPanel { Spacing = 6 };
                    trSp.Children.Add(new TextBlock { Text = L10n.T("本机语音转逐字稿"), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                    trSp.Children.Add(new TextBlock
                    {
                        Text = $"当前目标：《{transcribable.Title}》（支持 Cohere 2.0 离线模型、本机 Whisper / 已配置转写 API）",
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T3),
                        TextWrapping = TextWrapping.Wrap,
                    });
                    bool busy = _transcribingIssueId == transcribable.Id;
                    if (busy && !string.IsNullOrEmpty(_transcribeStatus))
                        trSp.Children.Add(new TextBlock { Text = _transcribeStatus, FontSize = 11, Foreground = ThemeHelper.Brush(tint.Accent), TextWrapping = TextWrapping.Wrap });

                    var trBtn = MakePaperPill(busy ? L10n.T("转写中…") : L10n.T("本机转文字"), accent: true, p, tint);
                    trBtn.IsEnabled = !busy;
                    string targetId = transcribable.Id;
                    trBtn.Click += async (_, _) => await RunOnDeviceTranscribeAsync(targetId);
                    trSp.Children.Add(trBtn);
                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(12, 10, 12, 10),
                        Child = trSp,
                    });
                }

                var cacheSp = new StackPanel { Spacing = 6 };
                cacheSp.Children.Add(new TextBlock { Text = L10n.T("缓存与离线音频空间"), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                var cacheSummaryTb = new TextBlock
                {
                    Text = _cachedStorageStats is not null ? FormatStorageSummary(stats) : L10n.T("正在统计缓存空间…"),
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T3),
                    LineHeight = 17,
                };
                cacheSp.Children.Add(cacheSummaryTb);

                var clearBtn = MakePaperPill(L10n.T("清理单集音频缓存"), accent: false, p, tint);
                clearBtn.Visibility = stats.AudioBytes > 0 ? Visibility.Visible : Visibility.Collapsed;
                clearBtn.Click += async (_, _) =>
                {
                    clearBtn.IsEnabled = false;
                    clearBtn.Content = L10n.T("清理中…");
                    long freed = await Task.Run(() => _library.Podcasts.ClearAudioCache());
                    var nextStats = await Task.Run(() => _library.Podcasts.GetStorageStats());
                    if (_disposed) return;
                    _cachedStorageStats = nextStats;
                    _shelf.ShowToast($"已清理 {freed / (1024.0 * 1024.0):F1} MB 缓存（原声书摘保留不受影响）", canUndo: false);
                    _shelf.RefreshCurrentSubPage();
                };
                cacheSp.Children.Add(clearBtn);

                if (!_loadingStorageStats)
                {
                    _loadingStorageStats = true;
                    _ = Task.Run(() => _library.Podcasts.GetStorageStats()).ContinueWith(t =>
                    {
                        _shelf.DispatcherQueue.TryEnqueue(() =>
                        {
                            _loadingStorageStats = false;
                            if (_disposed || !t.IsCompletedSuccessfully) return;
                            _cachedStorageStats = t.Result;
                            cacheSummaryTb.Text = FormatStorageSummary(t.Result);
                            clearBtn.Visibility = t.Result.AudioBytes > 0 ? Visibility.Visible : Visibility.Collapsed;
                        });
                    }, TaskScheduler.Default);
                }
                bodyStack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(11),
                    Background = ThemeHelper.Brush(leafSurface),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.5),
                    Padding = new Thickness(12, 10, 12, 10),
                    Child = cacheSp,
                });

                (string Title, string Detail)[] items =
                [
                    (L10n.T("防剧透保护"), L10n.T("书房电台默认仅读取你已翻阅到的章节与划线，未读后文不会发送给模型")),
                    (L10n.T("本机离线语音合成"), _library.Kokoro.IsInstalled ? L10n.T("已安装 Kokoro 离线自然人声，双人交替演绎无需云端费用") : L10n.T("可在「设置 · 朗读」下载离线自然人声模型")),
                    (L10n.T("订阅列表零红点"), $"已订阅 {chCnt} 档节目 · 共 {issCnt} 期单集 · 已收 {clipCnt} 条原声书摘"),
                ];
                foreach (var (itTitle, itDetail) in items)
                {
                    var sp = new StackPanel { Spacing = 3 };
                    sp.Children.Add(new TextBlock { Text = itTitle, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                    sp.Children.Add(new TextBlock { Text = itDetail, FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap, LineHeight = 17 });
                    bodyStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(11),
                        Background = ThemeHelper.Brush(leafSurface),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        Padding = new Thickness(12, 10, 12, 10),
                        Child = sp,
                    });
                }
                break;
            }
        }

        var scroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
            Content = bodyStack,
        };
        Grid.SetRow(scroll, 2);
        outer.Children.Add(scroll);

        return new Border
        {
            CornerRadius = new CornerRadius(15),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(dark ? Color.FromArgb(32, 255, 255, 255) : p.Line),
            BorderThickness = new Thickness(0.5),
            Child = outer,
        };
    }

    private async Task PickAndImportSubtitleAsync(string issueId)
    {
        string? path = await NativePickerHelper.PickSingleFileAsync(_shelf.OwnerWindow, [".srt", ".vtt", ".lrc", ".json"]);
        if (string.IsNullOrEmpty(path)) return;
        try
        {
            _autoTranscribeSkippedIds.Add(issueId);
            if (_transcribingIssueId == issueId)
            {
                _suppressNextCancelToast = true;
                CancelOnDeviceTranscribe();
            }
            int count = await _library.Podcasts.ImportSubtitleFileAsync(issueId, path);
            if (_disposed) return;
            var refreshed = _library.Core.PodcastTranscript(issueId);
            if (OpenIssueId == issueId) _readerSentences = refreshed;
            if (_playingIssueId == issueId) _playingSentences = refreshed;
            _shelf.ShowToast($"已导入字幕：共 {count} 句，支持逐字跟读", canUndo: false);
            _shelf.RefreshCurrentSubPage();
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "字幕导入失败，请确认文件格式有效"), canUndo: false);
        }
    }

    private async Task EnsureTranscriptIfNeededAsync(PodcastIssue issue)
    {
        if (issue.StudioKind is not null) return;
        if (_autoStartingIssueId == issue.Id) return;
        if (_library.Core.PodcastTranscript(issue.Id).Length > 0) return;
        _autoStartingIssueId = issue.Id;
        try
        {
            if (!string.IsNullOrWhiteSpace(issue.TranscriptUrl))
            {
                await FetchRemoteTranscriptForIssueAsync(issue, silentIfEmpty: true);
            }
            if (_disposed) return;
            if (_library.Core.PodcastTranscript(issue.Id).Length > 0) return;
            if (!_library.Podcasts.CanAutoTranscribe(issue)) return;
            if (_autoTranscribeSkippedIds.Contains(issue.Id) || _transcribingIssueId is not null) return;
            _autoTranscribeSkippedIds.Add(issue.Id);
            await RunOnDeviceTranscribeAsync(issue.Id, automatic: true);
        }
        finally
        {
            if (_autoStartingIssueId == issue.Id)
            {
                _autoStartingIssueId = null;
                if (!_disposed && OpenIssueId == issue.Id && _transcribingIssueId != issue.Id)
                    RequestSafeSubPageRefresh();
            }
        }
    }

    private async Task FetchRemoteTranscriptForIssueAsync(PodcastIssue issue, bool silentIfEmpty)
    {
        if (string.IsNullOrWhiteSpace(issue.TranscriptUrl)) return;
        if (_fetchingTranscriptIssueId == issue.Id) return;
        _fetchingTranscriptIssueId = issue.Id;
        if (!silentIfEmpty) _shelf.RefreshCurrentSubPage();
        try
        {
            int count = await _library.Podcasts.FetchRemoteTranscriptAsync(issue.Id, issue.TranscriptUrl, issue.TranscriptMime);
            if (_disposed) return;
            if (count > 0)
            {
                _autoTranscribeSkippedIds.Add(issue.Id);
                if (_transcribingIssueId == issue.Id)
                {
                    _suppressNextCancelToast = true;
                    CancelOnDeviceTranscribe();
                }
                var refreshed = _library.Core.PodcastTranscript(issue.Id);
                if (OpenIssueId == issue.Id) _readerSentences = refreshed;
                if (_playingIssueId == issue.Id) _playingSentences = refreshed;
                _shelf.ShowToast($"已拉取官方字幕：共 {count} 句", canUndo: false);
                _shelf.RefreshCurrentSubPage();
            }
            else if (!silentIfEmpty)
            {
                _shelf.ShowToast(L10n.T("未在节目官方字幕链接中解析出有效字幕"), canUndo: false);
            }
        }
        catch (Exception ex)
        {
            if (!silentIfEmpty)
                _shelf.ShowToast(UserErrorFormatter.Format(ex, "拉取字幕失败，请稍后重试"), canUndo: false);
        }
        finally
        {
            if (_fetchingTranscriptIssueId == issue.Id)
                _fetchingTranscriptIssueId = null;
            if (!_disposed && !silentIfEmpty && OpenIssueId == issue.Id)
                _shelf.RefreshCurrentSubPage();
        }
    }

    private void CancelOnDeviceTranscribe()
    {
        if (_transcribingIssueId is string activeId)
            _autoTranscribeSkippedIds.Add(activeId);
        try { _transcribeCts?.Cancel(); } catch { }
    }

    private async Task RunOnDeviceTranscribeAsync(string issueId, bool automatic = false)
    {
        if (_transcribingIssueId == issueId) return;
        if (!automatic)
        {
            _autoTranscribeSkippedIds.Remove(issueId);
            if (_transcribingIssueId is string otherId && otherId != issueId)
            {
                _autoTranscribeSkippedIds.Add(otherId);
                _suppressNextCancelToast = true;
            }
        }
        else if (_transcribingIssueId is not null)
        {
            return;
        }
        var prevCts = _transcribeCts;
        var cts = new CancellationTokenSource();
        _transcribeCts = cts;
        try { prevCts?.Cancel(); } catch { }
        var ct = cts.Token;
        _transcribingIssueId = issueId;
        _transcribeStatus = automatic ? L10n.T("正在自动准备字幕…") : L10n.T("正在准备单集音频…");
        RequestSafeSubPageRefresh();
        try
        {
            double? focusSec = _playingIssueId == issueId && _usingExternalMedia && _mediaOpened
                ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                : (double?)null;
            int count = await _library.Podcasts.TranscribeIssueOnDeviceAsync(
                issueId,
                msg =>
                {
                    if (_transcribingIssueId != issueId || !ReferenceEquals(_transcribeCts, cts)) return;
                    if (string.Equals(_transcribeStatus, msg, StringComparison.Ordinal)) return;
                    _transcribeStatus = msg;
                    _shelf.DispatcherQueue.TryEnqueue(() =>
                    {
                        if (_disposed || _transcribingIssueId != issueId || !ReferenceEquals(_transcribeCts, cts)) return;
                        if (_shadowingOpen || _interruptOpen)
                        {
                            if (_transcribeStatusHeadline is not null)
                                _transcribeStatusHeadline.Text = msg;
                            _pendingDeferredRefresh = true;
                            return;
                        }
                        if (OpenIssueId == issueId || _drawerOpen)
                            _shelf.RefreshCurrentSubPage();
                    });
                },
                ct,
                focusSec: focusSec,
                onChunkUpdated: _ =>
                {
                    _shelf.DispatcherQueue.TryEnqueue(() =>
                    {
                        if (_disposed || !ReferenceEquals(_transcribeCts, cts)) return;
                        var partial = _library.Core.PodcastTranscript(issueId);
                        if (OpenIssueId == issueId) _readerSentences = partial;
                        if (_playingIssueId == issueId) _playingSentences = partial;
                        if (OpenIssueId == issueId && TrySyncPodcastMediaTranscriptInPlace(issueId, partial))
                            return;
                        if (OpenIssueId == issueId || _drawerOpen)
                            RequestSafeSubPageRefresh();
                    });
                });
            if (_disposed || _transcribingIssueId != issueId || !ReferenceEquals(_transcribeCts, cts)) return;
            _transcribingIssueId = null;
            _transcribeStatus = "";
            var refreshed = _library.Core.PodcastTranscript(issueId);
            if (OpenIssueId == issueId) _readerSentences = refreshed;
            if (_playingIssueId == issueId) _playingSentences = refreshed;
            if (OpenIssueId is null) OpenIssueId = issueId;
            _shelf.ShowToast($"逐字字幕已生成：共 {count} 句", canUndo: false);
            RequestSafeSubPageRefresh();
        }
        catch (OperationCanceledException)
        {
            bool isCurrent = _transcribingIssueId == issueId && ReferenceEquals(_transcribeCts, cts);
            if (isCurrent)
            {
                _transcribingIssueId = null;
                _transcribeStatus = "";
            }
            bool suppress = _suppressNextCancelToast;
            _suppressNextCancelToast = false;
            if (!_disposed && isCurrent)
            {
                if (!suppress)
                    _shelf.ShowToast(L10n.T("已取消生成字幕"), canUndo: false);
                RequestSafeSubPageRefresh();
            }
        }
        catch (Exception ex)
        {
            bool isCurrent = _transcribingIssueId == issueId && ReferenceEquals(_transcribeCts, cts);
            if (isCurrent)
            {
                _transcribingIssueId = null;
                _transcribeStatus = "";
            }
            if (!_disposed && isCurrent)
            {
                _shelf.ShowToast(UserErrorFormatter.Format(ex, "转写未完成，请重试以继续"), canUndo: false);
                RequestSafeSubPageRefresh();
            }
        }
        finally
        {
            if (ReferenceEquals(_transcribeCts, cts))
                _transcribeCts = null;
            try { cts.Dispose(); } catch { }
        }
    }

    // ---------- Station Cards & Un-nested Episode Rows ----------

    private FrameworkElement BuildStudioGroupCard(PodcastIssue[] studioIssues, Button brewBtn, YYPalette p, YYTintColors tint, FontFamily serif)
    {
        bool collapsed = _collapsedGroups.Contains("studio");
        var stack = new StackPanel { Spacing = 0 };
        stack.Children.Add(BuildGroupHeader("studio", L10n.T("书房电台"), L10n.T("由你的书架生成"), brewBtn, collapsed, p, serif));

        if (!collapsed)
        {
            stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
            if (studioIssues.Length > 0)
            {
                for (int i = 0; i < studioIssues.Length; i++)
                {
                    if (i > 0) stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                    stack.Children.Add(BuildEpisodeRow(studioIssues[i], showProgress: studioIssues[i].PositionSec > 0, p, tint));
                }
            }
            else
            {
                var readingBook = _library.GetKeptBooks().FirstOrDefault(b => b.Status == ReadingStatus.Reading && b.Format != BookFormat.Audio)
                    ?? _library.GetKeptBooks().FirstOrDefault(b => b.Format != BookFormat.Audio);
                (StudioKind Kind, string Title, string Tag, string Meta)[] starters =
                [
                    (StudioKind.WeeklyDigest, readingBook is not null ? $"本周书房周刊：重读《{readingBook.Title}》与近期划线" : L10n.T("本周书房周刊：串联本周阅读与夜间划线"), L10n.T("不剧透锁"), L10n.T("10 分 · 本机生成")),
                    (StudioKind.Roundtable, L10n.T("跨书圆桌：挑两三本在读书同桌对谈"), L10n.T("跨书对谈"), L10n.T("15 分 · 防剧透")),
                    (StudioKind.BookGuide, readingBook is not null ? $"难书导读：《{readingBook.Title}》直觉热身精讲" : L10n.T("难书与论文导读：晦涩章节直觉精讲"), L10n.T("读前热身"), L10n.T("8 分 · 附原文锚点")),
                    (StudioKind.VocabRadio, L10n.T("生词伴听 · 通勤外语台（融入本周生词）"), L10n.T("生词本联动"), L10n.T("12 分 · 语速 0.9×")),
                ];
                for (int i = 0; i < starters.Length; i++)
                {
                    if (i > 0) stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                    var (kind, title, tag, meta) = starters[i];
                    var r = new Grid { ColumnSpacing = 10, Padding = new Thickness(14, 10, 14, 10) };
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    r.Children.Add(YYIcons.Make("play", 9.5, ThemeHelper.Brush(p.T3), filled: true));
                    var badge = BuildShowMark(L10n.T("书房电台"), null, isStudio: true, 22, p, tint);
                    Grid.SetColumn(badge, 1);
                    r.Children.Add(badge);

                    var m = new StackPanel { Spacing = 2 };
                    m.Children.Add(new TextBlock { Text = title, FontSize = 13.5, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    var subTb = new TextBlock { FontSize = 11.5, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis };
                    subTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = tag, Foreground = ThemeHelper.Brush(p.T2) });
                    subTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = $" · {meta}", Foreground = ThemeHelper.Brush(p.T3) });
                    m.Children.Add(subTb);
                    Grid.SetColumn(m, 2);
                    r.Children.Add(m);

                    var trail = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Opacity = 0.35 };
                    trail.Children.Add(YYIcons.Make("doc-lines", 12, ThemeHelper.Brush(p.T3)));
                    trail.Children.Add(YYIcons.Make("bookmark", 12, ThemeHelper.Brush(p.T3)));
                    Grid.SetColumn(trail, 3);
                    r.Children.Add(trail);

                    var btn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        Padding = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Content = r,
                    };
                    var sk = kind;
                    string? preBookId = (sk is StudioKind.BookGuide or StudioKind.WeeklyDigest) ? readingBook?.Id : null;
                    btn.Click += async (_, _) => await ShowStudioSheetAsync(sk, preBookId);
                    stack.Children.Add(btn);
                }
            }
        }

        return new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = stack,
        };
    }

    private FrameworkElement BuildStationGroupCard(
        string groupKey,
        string title,
        string sub,
        Button? actionPill,
        PodcastIssue[] issues,
        bool isPlayingGroup,
        PodcastChannel? channel,
        PodcastChannel? loadMoreChannel,
        YYPalette p,
        YYTintColors tint,
        FontFamily serif)
    {
        bool collapsed = _collapsedGroups.Contains(groupKey);
        var stack = new StackPanel { Spacing = 0 };
        bool isSingleShow = _selectedShowKey != "all" && _selectedShowKey != "studio";
        stack.Children.Add(BuildGroupHeader(groupKey, title, sub, actionPill, collapsed, p, serif, channel, isSingleShow));

        if (!collapsed && issues.Length > 0)
        {
            stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
            for (int i = 0; i < issues.Length; i++)
            {
                bool cur = _playingIssueId == issues[i].Id;
                bool prevCur = i > 0 && _playingIssueId == issues[i - 1].Id;
                if (i > 0 && !cur && !prevCur)
                    stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                stack.Children.Add(BuildEpisodeRow(issues[i], showProgress: isPlayingGroup || issues[i].PositionSec > 0, p, tint));
            }
            if (loadMoreChannel is not null && !_exhaustedChannelIds.Contains(loadMoreChannel.Id))
            {
                bool loading = _loadingMoreChannelIds.Contains(loadMoreChannel.Id);
                stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                var moreBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Center,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(0, 10, 0, 10),
                    IsEnabled = !loading,
                    UseSystemFocusVisuals = false,
                    Content = new TextBlock
                    {
                        Text = loading ? L10n.T("正在加载往期…") : L10n.T("加载更多往期"),
                        FontSize = 12,
                        FontWeight = FontWeights.Medium,
                        Foreground = ThemeHelper.Brush(loading ? p.T3 : p.T2),
                    },
                };
                var chCapture = loadMoreChannel;
                moreBtn.Click += async (_, _) =>
                {
                    if (!_loadingMoreChannelIds.Add(chCapture.Id)) return;
                    _shelf.RefreshCurrentSubPage();
                    try
                    {
                        var (added, exhausted) = await _library.Podcasts.LoadMoreEpisodesAsync(chCapture);
                        if (exhausted) _exhaustedChannelIds.Add(chCapture.Id);
                        _shelf.ShowToast(added > 0 ? $"已加载 {added} 期往期节目" : L10n.T("已加载该节目全部往期"));
                    }
                    catch (Exception ex)
                    {
                        _shelf.ShowToast(UserErrorFormatter.Format(ex, "加载往期节目失败，请稍后重试"));
                    }
                    finally
                    {
                        _loadingMoreChannelIds.Remove(chCapture.Id);
                        _shelf.RefreshCurrentSubPage();
                    }
                };
                stack.Children.Add(moreBtn);
            }
        }

        return new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = stack,
        };
    }

    private FrameworkElement BuildGroupHeader(
        string groupKey,
        string title,
        string sub,
        Button? rightBtn,
        bool collapsed,
        YYPalette p,
        FontFamily serif,
        PodcastChannel? channel = null,
        bool isSingleShow = false)
    {
        var g = new Grid { Padding = new Thickness(16, 12, 12, 10), ColumnSpacing = 8 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var leftGrid = new Grid { ColumnSpacing = 8, VerticalAlignment = VerticalAlignment.Center };
        leftGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        leftGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        leftGrid.Children.Add(new TextBlock { Text = title, FontFamily = serif, FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1 });
        var subHeaderTb = new TextBlock { Text = sub, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis };
        Grid.SetColumn(subHeaderTb, 1);
        leftGrid.Children.Add(subHeaderTb);
        var titleToggleBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = leftGrid,
        };
        string gk = groupKey;
        titleToggleBtn.Click += (_, _) =>
        {
            if (!_collapsedGroups.Remove(gk)) _collapsedGroups.Add(gk);
            _shelf.RefreshCurrentSubPage();
        };
        g.Children.Add(titleToggleBtn);

        var rightSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (rightBtn is not null) rightSp.Children.Add(rightBtn);
        if (channel is not null)
        {
            var chMenu = BuildChannelContextMenu(channel);
            Button chMenuBtn;
            if (isSingleShow)
            {
                var subSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
                subSp.Children.Add(new TextBlock { Text = L10n.T("已订阅"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T1) });
                subSp.Children.Add(YYIcons.Make("chevron-down", 9.5, ThemeHelper.Brush(p.T3)));
                chMenuBtn = new Button
                {
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(9, 0, 9, 0),
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    UseSystemFocusVisuals = false,
                    Content = subSp,
                    Flyout = chMenu,
                };
            }
            else
            {
                chMenuBtn = new Button
                {
                    Width = 24,
                    Height = 24,
                    Padding = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = YYIcons.Make("more", 13, ThemeHelper.Brush(p.T3)),
                    Flyout = chMenu,
                };
            }
            ToolTipService.SetToolTip(chMenuBtn, L10n.T("频道操作"));
            AutomationProperties.SetAutomationId(chMenuBtn, $"yy.podcast.channelMenu.{channel.Id}");
            rightSp.Children.Add(chMenuBtn);
        }
        var chevBtn = new Button
        {
            Width = 26,
            Height = 24,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make(collapsed ? "chevron-right" : "chevron-down", 10.5, ThemeHelper.Brush(p.T3)),
        };
        chevBtn.Click += (_, _) =>
        {
            if (!_collapsedGroups.Remove(gk)) _collapsedGroups.Add(gk);
            _shelf.RefreshCurrentSubPage();
        };
        rightSp.Children.Add(chevBtn);
        Grid.SetColumn(rightSp, 1);
        g.Children.Add(rightSp);
        return g;
    }

    private void ToggleDeskIssuePlayback(PodcastIssue issue, bool forcePlay = false)
    {
        bool isPlayingThis = _playing && _playingIssueId == issue.Id;
        if (isPlayingThis && !forcePlay)
        {
            StopPlayback();
            _shelf.RefreshCurrentSubPage();
            return;
        }
        var sents = LoadOrSynthesizeTranscript(issue);
        int startIdx = sents.Length > 0 ? Math.Max(0, Array.FindLastIndex(sents, s => s.T0 <= issue.PositionSec + 1.0)) : 0;
        _track = SupportsTrackSwitch(issue, sents) ? issue.Track : PodcastTrack.Original;
        PlayIssueAtTurn(issue, sents, startIdx);
        _shelf.RefreshCurrentSubPage();
    }

    /// <summary>
    /// Un-nested 4-column episode row (<c>MacPodcastView.swift:702-836</c>):
    /// - Left play circle <see cref="Button"/> toggles inline desk playback (with live equalizer bars)
    /// - Center title/meta <see cref="Button"/> opens the inline episode reader
    /// - Right doc-lines &amp; bookmark <see cref="Button"/>s act independently with zero illegal nested buttons!
    /// </summary>
    private FrameworkElement BuildEpisodeRow(PodcastIssue issue, bool showProgress, YYPalette p, YYTintColors tint)
    {
        bool isCurrent = _playingIssueId == issue.Id;
        bool isPlayingThis = _playing && isCurrent;
        string iid = issue.Id;
        bool inLater = issue.Placement == PodcastPlacement.Archive;

        double dur = Math.Max(1.0, issue.DurationSec);
        double pos = isCurrent && _usingExternalMedia
            ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
            : issue.PositionSec;

        var r = new Grid { ColumnSpacing = 9, Padding = new Thickness(10, 8, 10, 8) };
        r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
        r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        r.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // 1. Play / Equalizer toggle button
        UIElement playVisual = isPlayingThis
            ? BuildEqualizerBars(tint.Accent)
            : YYIcons.Make("play", 9.5, ThemeHelper.Brush(isCurrent ? tint.Accent : p.T3), filled: true);
        var playBtn = new Button
        {
            Width = 24,
            Height = 26,
            MinWidth = 24,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(12),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = playVisual,
        };
        ToolTipService.SetToolTip(playBtn, isPlayingThis ? L10n.T("暂停") : L10n.T("在桌面直接收听"));
        playBtn.Click += (_, _) => ToggleDeskIssuePlayback(issue);
        r.Children.Add(playBtn);

        // 2. Show artwork / monogram mark
        var badge = BuildShowMark(issue.StudioKind is not null ? L10n.T("书房电台") : issue.ShowTitle, issue.ArtworkUrl, issue.StudioKind is not null, 22, p, tint);
        Grid.SetColumn(badge, 1);
        r.Children.Add(badge);

        // 3. Center title + metadata + mini progress bar button (opens episode reader)
        var mid = new StackPanel { Spacing = 2 };
        mid.Children.Add(new TextBlock
        {
            Text = issue.Title,
            FontSize = 13.5,
            FontWeight = isCurrent ? FontWeights.Medium : FontWeights.Normal,
            Foreground = ThemeHelper.Brush(isCurrent ? tint.Accent : p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        string noteText = issue.StudioKind is StudioKind sk
            ? $"{StudioKindTitle(sk)} · 防剧透"
            : ((issue.Language ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase) ? TrackLabel(issue.Track) : L10n.T("中文原声"));

        int durMin = Math.Max(1, (int)Math.Round(dur / 60.0));
        var dt = DateTimeOffset.FromUnixTimeMilliseconds(issue.PublishedAt > 0 ? issue.PublishedAt : issue.AddedAt).LocalDateTime;
        string tailMeta;
        if (showProgress && dur > 0)
        {
            int remMin = Math.Max(1, (int)Math.Ceiling(Math.Max(0, dur - pos) / 60.0));
            tailMeta = pos >= dur - 5 ? L10n.T("已听完") : $"还剩 {remMin} 分";
        }
        else
        {
            string fidBadge = issue.Fidelity == PodcastFidelity.L2Magazine ? " · 逐字稿" : "";
            tailMeta = $"{durMin} 分钟 · {dt.Month}月{dt.Day}日{fidBadge}";
        }

        var metaTb = new TextBlock { FontSize = 11.5, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis };
        if (showProgress && !string.IsNullOrWhiteSpace(issue.ShowTitle))
        {
            metaTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = $"{issue.ShowTitle} · ", Foreground = ThemeHelper.Brush(p.T3) });
        }
        metaTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = noteText, Foreground = ThemeHelper.Brush(p.T2) });
        metaTb.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = $" · {tailMeta}", Foreground = ThemeHelper.Brush(p.T3) });
        mid.Children.Add(metaTb);

        if (showProgress && dur > 0)
        {
            double frac = Math.Clamp(pos / dur, 0.04, 1.0);
            var miniProg = new Grid
            {
                Width = 108,
                Height = 2.5,
                HorizontalAlignment = HorizontalAlignment.Left,
                CornerRadius = new CornerRadius(1.25),
                Background = ThemeHelper.Brush(p.Inset),
                Margin = new Thickness(0, 3, 0, 0),
            };
            miniProg.Children.Add(new Border
            {
                Width = 108 * frac,
                Height = 2.5,
                HorizontalAlignment = HorizontalAlignment.Left,
                CornerRadius = new CornerRadius(1.25),
                Background = ThemeHelper.Brush(tint.Accent),
            });
            mid.Children.Add(miniProg);
        }

        var openBodyBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(2, 2, 2, 2),
            UseSystemFocusVisuals = false,
            Content = mid,
        };
        openBodyBtn.Click += (_, _) =>
        {
            OpenIssueAt(iid);
            _shelf.RefreshCurrentSubPage();
        };
        Grid.SetColumn(openBodyBtn, 2);
        r.Children.Add(openBodyBtn);

        // 4. Independent trailing glyph buttons (Transcript + Bookmark)
        var trailActs = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 2,
            VerticalAlignment = VerticalAlignment.Center,
            Opacity = isCurrent || inLater ? 1.0 : 0.42,
        };
        var openDocBtn = new Button
        {
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("doc-lines", 12, ThemeHelper.Brush(p.T3)),
        };
        ToolTipService.SetToolTip(openDocBtn, L10n.T("展开访谈书页"));
        openDocBtn.Click += (_, _) =>
        {
            OpenIssueAt(iid);
            _shelf.RefreshCurrentSubPage();
        };
        trailActs.Children.Add(openDocBtn);

        var bmBtn = new Button
        {
            Width = 26,
            Height = 26,
            MinWidth = 26,
            MinHeight = 26,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = YYIcons.Make("bookmark", 12, ThemeHelper.Brush(inLater ? tint.Accent : p.T3), filled: inLater),
        };
        ToolTipService.SetToolTip(bmBtn, inLater ? L10n.T("已在稍后听") : L10n.T("存入稍后听"));
        bmBtn.Click += (_, _) =>
        {
            try
            {
                _library.Core.PodcastSetPlacement(iid, inLater ? PodcastPlacement.Desk : PodcastPlacement.Archive);
                _shelf.ShowToast(inLater ? L10n.T("已移回收听台") : L10n.T("已存入稍后听"), canUndo: false);
                _shelf.RefreshBooks();
            }
            catch { }
        };
        trailActs.Children.Add(bmBtn);
        Grid.SetColumn(trailActs, 3);
        r.Children.Add(trailActs);

        var ctx = YYContextMenu.CreateLazy(
            () => ThemeHelper.IsDark(_library.Prefs.ToElementTheme()),
            () => _library.Prefs.Tint,
            m =>
            {
                m.AddItem("展开访谈书页", "book-open", () => { OpenIssueAt(iid); _shelf.RefreshCurrentSubPage(); });
                m.AddItem(isPlayingThis ? "暂停" : "播放", isPlayingThis ? "pause" : "play", () => ToggleDeskIssuePlayback(issue));
                m.AddItem(inLater ? "移回在听" : "存入稍后听", "bookmark", () =>
                {
                    try { _library.Core.PodcastSetPlacement(iid, inLater ? PodcastPlacement.Desk : PodcastPlacement.Archive); _shelf.RefreshBooks(); } catch { }
                }, iconFilled: inLater);
                m.AddSeparator();
                m.AddItem("删除", "trash", () => { try { _library.Core.PodcastDeleteIssue(iid); _shelf.RefreshBooks(); } catch { } }, danger: true);
            });

        var rowWrap = new Border
        {
            Margin = new Thickness(4, 2, 4, 2),
            CornerRadius = new CornerRadius(9),
            Background = isCurrent ? ThemeHelper.Brush(tint.Soft) : new SolidColorBrush(Colors.Transparent),
            ContextFlyout = ctx,
            Child = r,
        };
        rowWrap.PointerEntered += (_, _) =>
        {
            trailActs.Opacity = 1.0;
            if (!isCurrent) rowWrap.Background = ThemeHelper.Brush(Color.FromArgb(140, p.Inset.R, p.Inset.G, p.Inset.B));
        };
        rowWrap.PointerExited += (_, _) =>
        {
            trailActs.Opacity = isCurrent || inLater ? 1.0 : 0.42;
            rowWrap.Background = isCurrent ? ThemeHelper.Brush(tint.Soft) : new SolidColorBrush(Colors.Transparent);
        };
        return rowWrap;
    }

    private FrameworkElement BuildEqualizerBars(Color accent)
    {
        var sp = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 1.5,
            Height = 11,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        float[] initialScales = [_eqPulseToggle ? 0.90f : 0.40f, _eqPulseToggle ? 0.50f : 1.00f, _eqPulseToggle ? 0.80f : 0.35f];
        var bars = new Border[3];
        for (int i = 0; i < 3; i++)
        {
            bars[i] = new Border
            {
                Width = 2,
                Height = 10,
                CornerRadius = new CornerRadius(1),
                Background = ThemeHelper.Brush(accent),
                VerticalAlignment = VerticalAlignment.Bottom,
            };
            YYMotion.AnimateScaleY(bars[i], initialScales[i], durationMs: 0, reduced: true, anchorY: 1.0f);
            sp.Children.Add(bars[i]);
        }
        _liveEqBarSets.Add(bars);
        SyncEqTimer();
        return sp;
    }

    private FrameworkElement BuildDiscoveryCard(YYPalette p, YYTintColors tint, FontFamily serif)
    {
        bool collapsed = _collapsedGroups.Contains("discovery");
        var subscribedFeeds = _library.Podcasts.GetChannels().Select(c => c.FeedUrl).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var stack = new StackPanel { Spacing = 0 };
        var moreBtn = MakePaperPill(L10n.T("搜更多"), accent: false, p, tint);
        moreBtn.Click += async (_, _) => await ShowAddPodcastSheetAsync();
        stack.Children.Add(BuildGroupHeader("discovery", L10n.T("精选播客"), L10n.T("公开目录 · 一键订阅"), moreBtn, collapsed, p, serif));

        if (!collapsed)
        {
            stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
            var picks = (_discoveredShows is { Count: > 0 } ? _discoveredShows :
            [
                new PodcastSearchHitDto("storyfm", "故事FM", "爱哲", "https://storyfm.cn/feed/episodes/", null, "社会与文化"),
                new PodcastSearchHitDto("leftright", "忽左忽右", "JustPod", "https://feeds.fireside.fm/left-right/rss", null, "历史与文化"),
                new PodcastSearchHitDto("lex", "Lex Fridman Podcast", "Lex Fridman", "https://lexfridman.com/feed/podcast/", null, "科技与哲学"),
                new PodcastSearchHitDto("dwarkesh", "Dwarkesh Podcast", "Dwarkesh Patel", "https://apple.dwarkesh-patel.com/feed.xml", null, "深度访谈"),
            ]).Take(4).ToArray();

            if (_loadingDiscovery && _discoveredShows is null)
            {
                var loadSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(16, 12, 16, 12) };
                loadSp.Children.Add(new ProgressRing { Width = 14, Height = 14, IsActive = true });
                loadSp.Children.Add(new TextBlock { Text = L10n.T("正在连接公开播客目录…"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
                stack.Children.Add(loadSp);
            }
            else
            {
                for (int i = 0; i < picks.Length; i++)
                {
                    if (i > 0) stack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                    var hit = picks[i];
                    bool isSub = subscribedFeeds.Contains(hit.FeedUrl);
                    bool busy = _subscribingFeedUrls.Contains(hit.FeedUrl);

                    var r = new Grid { ColumnSpacing = 11, Padding = new Thickness(16, 10, 14, 10) };
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(26) });
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    r.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    r.Children.Add(BuildShowMark(hit.Title, hit.ArtworkUrl, isStudio: false, 26, p, tint));

                    var m = new StackPanel { Spacing = 1.5, VerticalAlignment = VerticalAlignment.Center };
                    m.Children.Add(new TextBlock { Text = hit.Title, FontSize = 13, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    string desc = string.Join(" · ", new[] { hit.Author, hit.Genre }.Where(x => !string.IsNullOrWhiteSpace(x)));
                    m.Children.Add(new TextBlock { Text = desc, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    Grid.SetColumn(m, 1);
                    r.Children.Add(m);

                    if (isSub)
                    {
                        var subLabel = new TextBlock { Text = L10n.T("已订阅"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                        Grid.SetColumn(subLabel, 2);
                        r.Children.Add(subLabel);
                    }
                    else
                    {
                        var subBtn = MakePaperPill(busy ? L10n.T("订阅中") : L10n.T("订阅"), accent: false, p, tint);
                        subBtn.Height = 24;
                        subBtn.IsEnabled = !busy;
                        string feedUrl = hit.FeedUrl;
                        string showName = hit.Title;
                        subBtn.Click += async (_, _) =>
                        {
                            _subscribingFeedUrls.Add(feedUrl);
                            subBtn.IsEnabled = false;
                            subBtn.Content = L10n.T("订阅中");
                            try
                            {
                                await _library.Podcasts.SubscribeRssAsync(feedUrl);
                                _subscribingFeedUrls.Remove(feedUrl);
                                _shelf.RefreshBooks();
                                _shelf.ShowToast($"已订阅《{showName}》", canUndo: false);
                            }
                            catch (Exception ex)
                            {
                                _subscribingFeedUrls.Remove(feedUrl);
                                subBtn.IsEnabled = true;
                                subBtn.Content = L10n.T("订阅");
                                _shelf.ShowToast(UserErrorFormatter.Format(ex, "订阅失败，请检查网络或链接后重试"), canUndo: false);
                            }
                        };
                        Grid.SetColumn(subBtn, 2);
                        r.Children.Add(subBtn);
                    }
                    stack.Children.Add(r);
                }
            }
        }

        return new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = stack,
        };
    }

    // ---------- Dynamic Tabletop Player Card (MacPodcastView.swift:1396-1774) ----------

    private Border BuildTabletopPlayerCard(PodcastIssue? active, YYPalette p, YYTintColors tint, FontFamily serif, Color leafSurface)
    {
        bool dark = ThemeHelper.IsDark((_shelf.Content as FrameworkElement)?.ActualTheme ?? ElementTheme.Light);
        var outer = new StackPanel { Spacing = 0 };
        var upper = new StackPanel { Spacing = 11, Padding = new Thickness(16, 15, 16, 13) };

        bool isStudio = active is null || active.StudioKind is not null;
        bool isPlayingActive = active is not null && _playing && _playingIssueId == active.Id;
        var sentsForActive = active is not null
            ? (_playingIssueId == active.Id && _playingSentences.Length > 0 ? _playingSentences : LoadOrSynthesizeTranscript(active))
            : [];
        bool canSwitchTrack = active is not null && SupportsTrackSwitch(active, sentsForActive);

        var readingBook = _library.GetKeptBooks().FirstOrDefault(b => b.Status == ReadingStatus.Reading && b.Format != BookFormat.Audio)
            ?? _library.GetKeptBooks().FirstOrDefault(b => b.Format != BookFormat.Audio);

        var topRow = new Grid { ColumnSpacing = 11 };
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(32) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        topRow.Children.Add(BuildShowMark(
            active is not null ? (isStudio ? L10n.T("书房电台") : active.ShowTitle) : L10n.T("书房电台"),
            active?.ArtworkUrl,
            isStudio,
            32,
            p,
            tint));

        double maxDur = Math.Max(1.0, active?.DurationSec ?? 480.0);
        double curPos = active is not null
            ? (isPlayingActive && _usingExternalMedia
                ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                : (isPlayingActive && _playingTurnIdx < sentsForActive.Length ? sentsForActive[_playingTurnIdx].T0 : active.PositionSec))
            : 0.0;

        string statusSub;
        if (active is not null)
        {
            string st = isPlayingActive ? L10n.T("正在播放") : L10n.T("暂停中");
            int remMin = Math.Max(1, (int)Math.Ceiling(Math.Max(0, maxDur - curPos) / 60.0));
            string rem = curPos >= maxDur - 5 ? L10n.T("已听完") : $"还剩 {remMin} 分";
            statusSub = string.Join(" · ", new[] { active.ShowTitle, st, rem }.Where(x => !string.IsNullOrWhiteSpace(x)));
        }
        else if (readingBook is not null)
        {
            int pct = (int)Math.Round(readingBook.Progress * 100);
            statusSub = pct > 0 ? $"书房电台 · 已读 {pct}% · 绝不剧透" : L10n.T("书房电台 · 读前 8 分钟热身");
        }
        else
        {
            statusSub = L10n.T("书房电台 · 本机整理 · 防剧透");
        }

        var meta = new StackPanel { Spacing = 1.5, VerticalAlignment = VerticalAlignment.Center };
        meta.Children.Add(new TextBlock
        {
            Text = active?.Title ?? (readingBook is not null ? $"《{readingBook.Title}》· 导读待生成" : L10n.T("书房电台 · 准备就绪")),
            FontSize = 13.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        var metaSubTb = new TextBlock
        {
            Text = statusSub,
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        meta.Children.Add(metaSubTb);
        Grid.SetColumn(meta, 1);
        topRow.Children.Add(meta);

        var actBtn = MakePaperPill(active is not null ? L10n.T("展开书页") : L10n.T("生成一期"), accent: true, p, tint);
        actBtn.Click += async (_, _) =>
        {
            if (active is not null)
            {
                OpenIssueAt(active.Id);
                _shelf.RefreshCurrentSubPage();
            }
            else
            {
                await ShowStudioSheetAsync(readingBook is not null ? StudioKind.BookGuide : StudioKind.WeeklyDigest, readingBook?.Id);
            }
        };
        Grid.SetColumn(actBtn, 2);
        topRow.Children.Add(actBtn);
        upper.Children.Add(topRow);

        // Dynamic live sentence / summary preview (NEVER hardcodes "林深 · 书房主播" or "防剧透锁" on external RSS!)
        MagazineSentence? curSent = null;
        if (active is not null && sentsForActive.Length > 0)
        {
            int idx = Math.Max(0, Array.FindLastIndex(sentsForActive, s => curPos >= s.T0));
            curSent = sentsForActive[Math.Clamp(idx, 0, sentsForActive.Length - 1)];
        }

        string speakerLabel = active is null
            ? L10n.T("林深 · 书房主播")
            : (!string.IsNullOrWhiteSpace(curSent?.Speaker)
                ? curSent.Speaker
                : (active.StudioKind is not null ? L10n.T("林深 · 书房主播") : active.ShowTitle));

        string rightBadgeLabel = active is null || active.StudioKind is not null
            ? L10n.T("本地声卡 · 不剧透锁")
            : TrackLabel(active.Track, active);

        string excerpt;
        if (active is not null)
        {
            if (curSent is not null)
            {
                excerpt = active.Track == PodcastTrack.Dub && !string.IsNullOrWhiteSpace(curSent.TextTrans)
                    ? curSent.TextTrans!
                    : curSent.TextOrig;
            }
            else if (!string.IsNullOrWhiteSpace(active.Summary))
            {
                excerpt = active.Summary;
            }
            else
            {
                excerpt = L10n.T("点击展开访谈书页，查看文稿、章节或一键本机转文字。");
            }
        }
        else
        {
            excerpt = readingBook is not null
                ? $"点右上角「生成一期」或下方播放键，将《{readingBook.Title}》已读章节与划线生成一期私人电台；或在上方粘贴任意单集链接收听。"
                : L10n.T("在上方粘贴单集链接、搜索公开播客目录，或点「生成一期」把你的书架生成不剧透的私人电台。");
        }

        var quoteBox = new StackPanel { Spacing = 5 };
        var qHead = new Grid();
        var spkTb = new TextBlock { Text = speakerLabel, FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis };
        qHead.Children.Add(spkTb);
        qHead.Children.Add(new TextBlock { Text = rightBadgeLabel, FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right });
        quoteBox.Children.Add(qHead);
        var excerptTb = new TextBlock
        {
            Text = excerpt,
            FontFamily = serif,
            FontSize = 13.5,
            LineHeight = 20,
            Foreground = ThemeHelper.Brush(p.T1),
            MaxLines = 2,
            TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = TextWrapping.Wrap,
        };
        quoteBox.Children.Add(excerptTb);

        var quoteLeafBtn = new Button
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(13, 10, 13, 10),
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(leafSurface),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            UseSystemFocusVisuals = false,
            Content = quoteBox,
        };
        quoteLeafBtn.Click += async (_, _) =>
        {
            if (active is not null)
            {
                OpenIssueAt(active.Id);
                _shelf.RefreshCurrentSubPage();
            }
            else
            {
                await ShowStudioSheetAsync(readingBook is not null ? StudioKind.BookGuide : StudioKind.WeeklyDigest, readingBook?.Id);
            }
        };
        upper.Children.Add(quoteLeafBtn);

        // Interactive click/drag seek scrubber + live clock labels
        var progStack = new StackPanel { Spacing = 3, Margin = new Thickness(0, 1, 0, 0) };
        var scrubHit = new Grid
        {
            Height = 14,
            Background = new SolidColorBrush(Colors.Transparent),
        };
        var trackBg = new Border
        {
            Height = 2.5,
            CornerRadius = new CornerRadius(1.25),
            Background = ThemeHelper.Brush(p.Inset),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var trackFill = new Border
        {
            Height = 2.5,
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            CornerRadius = new CornerRadius(1.25),
            Background = ThemeHelper.Brush(active is not null ? p.T1 : Color.FromArgb(64, p.T1.R, p.T1.G, p.T1.B)),
        };
        scrubHit.Children.Add(trackBg);
        scrubHit.Children.Add(trackFill);

        var posClockTb = new TextBlock { Text = FormatClock(curPos), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3) };
        var durClockTb = new TextBlock { Text = FormatClock(maxDur), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right };

        void DrawDeskScrub(double sec)
        {
            double w = scrubHit.ActualWidth > 4 ? scrubHit.ActualWidth : 340;
            double ratio = active is not null ? Math.Clamp(sec / maxDur, 0, 1) : 0.07;
            trackFill.Width = Math.Max(3, w * ratio);
            posClockTb.Text = FormatClock(sec);
            durClockTb.Text = FormatClock(maxDur);
        }

        scrubHit.SizeChanged += (_, _) => DrawDeskScrub(curPos);
        if (active is not null)
        {
            bool draggingDesk = false;
            void SeekFromX(double x, bool commit)
            {
                double w = Math.Max(1.0, scrubHit.ActualWidth);
                double target = Math.Clamp(x / w, 0, 1) * maxDur;
                DrawDeskScrub(target);
                if (commit)
                {
                    curPos = target;
                    SeekIssueToSeconds(active, sentsForActive, target);
                }
            }
            scrubHit.PointerPressed += (_, pe) =>
            {
                draggingDesk = true;
                scrubHit.CapturePointer(pe.Pointer);
                SeekFromX(pe.GetCurrentPoint(scrubHit).Position.X, commit: false);
            };
            scrubHit.PointerMoved += (_, pe) =>
            {
                if (!draggingDesk) return;
                SeekFromX(pe.GetCurrentPoint(scrubHit).Position.X, commit: false);
            };
            scrubHit.PointerReleased += (_, pe) =>
            {
                if (!draggingDesk) return;
                draggingDesk = false;
                scrubHit.ReleasePointerCapture(pe.Pointer);
                SeekFromX(pe.GetCurrentPoint(scrubHit).Position.X, commit: true);
            };
        }
        progStack.Children.Add(scrubHit);

        var timeRow = new Grid();
        timeRow.Children.Add(posClockTb);
        timeRow.Children.Add(durClockTb);
        progStack.Children.Add(timeRow);
        upper.Children.Add(progStack);

        outer.Children.Add(upper);
        outer.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

        // Footer bar on leafSurface: Transport + Track segments (or dynamic note) + 划线 [H]
        var footGrid = new Grid { Padding = new Thickness(13, 9, 13, 9), Background = ThemeHelper.Brush(leafSurface), CornerRadius = new CornerRadius(0, 0, 14, 14), ColumnSpacing = 4 };
        footGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        var back15 = MakeCompactTextButton("-15s", p);
        back15.Click += (_, _) =>
        {
            if (active is not null) StepPlayback(active, sentsForActive, forward: false, deltaSec: 15);
            else _shelf.ShowToast(L10n.T("生成一期书房电台或订阅节目后即可收听"), canUndo: false);
        };
        controls.Children.Add(back15);

        var playIconHost = new ContentPresenter { Content = YYIcons.Make(isPlayingActive ? "pause" : "play", 10.5, ThemeHelper.Brush(p.Card), filled: true) };
        var playBtn = new Button
        {
            Width = 30,
            Height = 30,
            MinWidth = 30,
            MinHeight = 30,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(15),
            Background = ThemeHelper.Brush(p.T1),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Margin = new Thickness(2, 0, 2, 0),
            Content = playIconHost,
        };
        playBtn.Click += async (_, _) =>
        {
            if (active is not null)
            {
                ToggleDeskIssuePlayback(active);
            }
            else
            {
                await ShowStudioSheetAsync(readingBook is not null ? StudioKind.BookGuide : StudioKind.WeeklyDigest, readingBook?.Id);
            }
        };
        controls.Children.Add(playBtn);

        var fwd15 = MakeCompactTextButton("+15s", p);
        fwd15.Click += (_, _) =>
        {
            if (active is not null) StepPlayback(active, sentsForActive, forward: true, deltaSec: 15);
            else _shelf.ShowToast(L10n.T("生成一期书房电台或订阅节目后即可收听"), canUndo: false);
        };
        controls.Children.Add(fwd15);

        var miniRateBtn = MakeCompactTextButton(FormatRateLabel(_rate), p);
        miniRateBtn.Click += (_, _) =>
        {
            CyclePlaybackRate();
            miniRateBtn.Content = FormatRateLabel(_rate);
            _shelf.ShowToast($"{L10n.T("倍速")} {FormatRateLabel(_rate)}", canUndo: false);
        };
        controls.Children.Add(miniRateBtn);
        Button? deskVolumeBtn = null;
        if (active is not null)
        {
            string activeIdCap = active.Id;
            deskVolumeBtn = new Button
            {
                Height = 26,
                MinHeight = 26,
                MinWidth = 28,
                Padding = new Thickness(6, 0, 6, 0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Flyout = BookVolumeControlBuilder.CreateFlyout(
                    getTheme: () => (ThemeHelper.IsDark((_shelf.Content as FrameworkElement)?.ActualTheme ?? ElementTheme.Light), _library.Prefs.Tint),
                    getState: () => GetIssueVolumeState(activeIdCap),
                    setFollowSystem: follow => SetIssueFollowSystemVolume(activeIdCap, follow),
                    setVolume: vol => SetIssueVolume(activeIdCap, vol),
                    toggleMute: () => ToggleIssueMute(activeIdCap)),
            };
            ToolTipService.SetToolTip(deskVolumeBtn, L10n.T("单集独立音量 (0%–150%)"));
            BookVolumeControlBuilder.UpdateToolbarButton(
                deskVolumeBtn,
                GetIssueVolumeState(active.Id),
                dark,
                _library.Prefs.Tint,
                ThemeHelper.Brush(p.T2));
            controls.Children.Add(deskVolumeBtn);
        }
        footGrid.Children.Add(controls);

        var midSlot = new Border { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) };
        if (active is not null && canSwitchTrack)
        {
            midSlot.Child = BuildTrackSegmentedControl(active.Track, compact: true, p, tint, nextTr =>
            {
                SwitchTrack(active.Id, active, nextTr);
            });
        }
        else
        {
            string dynamicFootNote = active is null
                ? L10n.T("防剧透锁 · 仅基于已读进度")
                : (active.StudioKind is StudioKind sk2
                    ? $"{StudioKindTitle(sk2)} · 防剧透锁"
                    : L10n.T("原声 · 书摘与插话就绪"));
            midSlot.Child = new TextBlock
            {
                Text = dynamicFootNote,
                FontSize = 10.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            };
        }
        Grid.SetColumn(midSlot, 1);
        footGrid.Children.Add(midSlot);

        var clipWrap = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        clipWrap.Children.Add(new TextBlock { Text = L10n.T("划线"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
        clipWrap.Children.Add(YYChrome.MakeKeycap("H", dark));
        var clipQuickBtn = new Button
        {
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            Padding = new Thickness(4, 2, 2, 2),
            UseSystemFocusVisuals = false,
            Content = clipWrap,
        };
        clipQuickBtn.Click += async (_, _) =>
        {
            if (active is not null) await ClipCurrentTurnAsync(active.Id);
            else OpenDrawer("clips");
        };
        Grid.SetColumn(clipQuickBtn, 2);
        footGrid.Children.Add(clipQuickBtn);

        outer.Children.Add(footGrid);

        if (active is not null)
        {
            _renderedDeskIssueId = active.Id;
            _deskPlayIconHost = playIconHost;
            _deskStatusMetaTb = metaSubTb;
            _deskSpeakerTb = spkTb;
            _deskExcerptTb = excerptTb;
            _deskClockPosTb = posClockTb;
            _deskClockDurTb = durClockTb;
            _redrawDeskScrubber = DrawDeskScrub;
            _deskVolumeBtn = deskVolumeBtn;
        }

        return new Border
        {
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = outer,
        };
    }

    // ---------- 3. 内联「访谈书页」阅读器（PodcastReaderView.swift 1:1） ----------

    /// <summary>
    /// Loads real persisted transcript sentences for <paramref name="issue"/>.
    /// NEVER splits <see cref="PodcastIssue.Shownotes"/> into fake 12-second sentences!
    /// </summary>
    private MagazineSentence[] LoadOrSynthesizeTranscript(PodcastIssue issue)
    {
        try { return _library.Core.PodcastTranscript(issue.Id); }
        catch { return []; }
    }

    private FrameworkElement BuildInlineEpisodeReader(PodcastIssue issue, bool dark)
    {
        _readerDarkTheme = dark;
        _renderedReaderIssue = issue;
        _turnCardElements.Clear();
        _turnVisualByIndex.Clear();

        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        var geoSerif = new FontFamily(YYFontFamily.LatinSerif.WindowsFamily());

        var sentences = _playingIssueId == issue.Id && _playingSentences.Length > 0
            ? _playingSentences
            : LoadOrSynthesizeTranscript(issue);
        _readerSentences = sentences;
        if (_playingIssueId == issue.Id)
            _readerTurnIdx = sentences.Length > 0 ? Math.Clamp(_playingTurnIdx, 0, sentences.Length - 1) : 0;
        else if (sentences.Length > 0)
            _readerTurnIdx = Math.Clamp(_readerTurnIdx, 0, sentences.Length - 1);
        else
            _readerTurnIdx = 0;

        HashSet<string> highlightedIds;
        try { highlightedIds = _library.Core.PodcastHighlightSentenceIds(issue.Id).ToHashSet(StringComparer.Ordinal); }
        catch { highlightedIds = []; }

        PodcastInterrupt[] interrupts;
        try { interrupts = _library.Core.PodcastInterrupts(issue.Id); }
        catch { interrupts = []; }

        var unknownWords = _library.GetWords().Where(w => !w.Known).Select(w => w.Word).ToHashSet(StringComparer.OrdinalIgnoreCase);

        var sheet = new StackPanel
        {
            MaxWidth = 650,
            Spacing = 14,
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 14, 0, 136),
            IsTabStop = true,
            UseSystemFocusVisuals = false,
        };

        // 1. Kicker: ShowMark + ShowTitle · Duration
        var kicker = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
        kicker.Children.Add(BuildShowMark(issue.StudioKind is not null ? L10n.T("书房电台") : issue.ShowTitle, issue.ArtworkUrl, issue.StudioKind is not null, 19, p, tint));
        int mins = Math.Max(1, (int)Math.Round(issue.DurationSec / 60.0));
        kicker.Children.Add(new TextBlock
        {
            Text = $"{issue.ShowTitle} · {mins} 分",
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        });
        sheet.Children.Add(kicker);

        // 2. 25pt Songti serif title
        sheet.Children.Add(new TextBlock
        {
            Text = issue.Title,
            FontFamily = serif,
            FontSize = 25,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 35,
        });

        // 3. Meta bar + 0.5pt hairline (PodcastReaderView.swift:597-619)
        bool canDub = SupportsTrackSwitch(issue, sentences);
        string metaLeft = canDub
            ? $"当前声轨：{TrackLabel(_track, issue)}"
            : (issue.StudioKind is StudioKind sk ? $"{StudioKindTitle(sk)} · 防剧透锁" : L10n.T("原声播放中"));
        string metaRight = canDub
            ? L10n.T("点击任意句子或字词即刻跳播跟读，点击虚线词查词并加入生词本")
            : L10n.T("点任意句子或字词即刻跳播跟读，无字幕时默认自动生成");
        sheet.Children.Add(new TextBlock
        {
            Text = $"{metaLeft}  ·  {metaRight}",
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        sheet.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(0, 2, 0, 6) });

        // Live progress banner when regenerating subtitles on an issue that already has transcript lines
        if (sentences.Length > 0 && (_transcribingIssueId == issue.Id || _fetchingTranscriptIssueId == issue.Id))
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
                FontSize = 12,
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
            sheet.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                Padding = new Thickness(12, 8, 12, 8),
                Child = progRow,
            });
        }

        // 4. Transcript turns OR clean L0 Shownotes + one-click 本机转文字 fallback
        if (sentences.Length == 0)
        {
            sheet.Children.Add(BuildL0ShownotesFallback(issue, p, tint, serif));
        }
        else
        {
            var hlSpec = ResolvePodcastReadHighlight(dark);
            Dictionary<string, BookSummary>? keptBooksById = null;
            var speakerSlots = new Dictionary<string, int>(StringComparer.Ordinal);
            string? prevSpeaker = null;
            var turnsStack = new StackPanel { Spacing = 6 };
            for (int i = 0; i < sentences.Length; i++)
            {
                int idx = i;
                var s = sentences[i];
                if (!string.IsNullOrEmpty(s.SkipReason))
                {
                    string skipKey = $"{issue.Id}:{s.Id}";
                    bool expanded = _expandedSkipIds.Contains(skipKey);
                    double skipDur = Math.Max(1.0, s.T1 - s.T0);
                    string summaryText = !string.IsNullOrWhiteSpace(s.TextTrans)
                        ? s.TextTrans!
                        : $"已静默折叠 1 段赞助口播（{FormatClock(skipDur)}）";

                    var skipWrap = new StackPanel { Spacing = 6 };
                    var skipHead = new Grid();
                    skipHead.Children.Add(new TextBlock
                    {
                        Text = summaryText,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        VerticalAlignment = VerticalAlignment.Center,
                        TextWrapping = TextWrapping.Wrap,
                    });
                    var toggleSkipBtn = new TextBlock
                    {
                        Text = expanded ? L10n.T("收起") : L10n.T("展开"),
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        HorizontalAlignment = HorizontalAlignment.Right,
                        VerticalAlignment = VerticalAlignment.Top,
                    };
                    skipHead.Children.Add(toggleSkipBtn);
                    skipWrap.Children.Add(skipHead);

                    if (expanded)
                    {
                        skipWrap.Children.Add(new TextBlock
                        {
                            Text = s.TextOrig,
                            FontFamily = serif,
                            FontSize = 13,
                            LineHeight = 20,
                            Foreground = ThemeHelper.Brush(p.T3),
                            TextWrapping = TextWrapping.Wrap,
                        });
                    }

                    var adBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        CornerRadius = new CornerRadius(9),
                        Background = ThemeHelper.Brush(p.Inset),
                        BorderThickness = new Thickness(0),
                        Padding = new Thickness(12, 8.5, 12, 8.5),
                        Margin = new Thickness(0, 6, 0, 6),
                        UseSystemFocusVisuals = false,
                        Content = skipWrap,
                    };
                    adBtn.Click += (_, _) =>
                    {
                        if (!_expandedSkipIds.Remove(skipKey)) _expandedSkipIds.Add(skipKey);
                        _shelf.RefreshCurrentSubPage();
                    };
                    turnsStack.Children.Add(adBtn);
                    prevSpeaker = null;
                    continue;
                }

                bool active = idx == _readerTurnIdx;
                bool isClipped = highlightedIds.Contains(s.Id);
                bool peeked = _peekedTurnIndices.Contains(idx);
                var activeHaloFg = dark ? Color.FromArgb(255, 127, 208, 181) : Color.FromArgb(255, 36, 104, 88);
                var activeHaloEdge = dark ? Color.FromArgb(72, 127, 208, 181) : Color.FromArgb(62, 36, 104, 88);

                var row = new StackPanel { Spacing = 6, Padding = new Thickness(14, 11, 14, 11) };

                // Airy Editorial Transcript (清透访谈录 · 柔和声部标):
                // Soft mineral pastel speaker pill on left + quiet tabular timestamp on right
                var metaHeader = new Grid { ColumnSpacing = 8 };
                metaHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                metaHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var spLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
                TextBlock? clippedBadge = null;
                Button? peekPill = null;

                if (!string.IsNullOrWhiteSpace(s.Speaker))
                {
                    string spKey = s.Speaker.Trim();
                    if (!speakerSlots.TryGetValue(spKey, out int slot))
                    {
                        slot = speakerSlots.Count;
                        speakerSlots[spKey] = slot;
                    }
                    if (!string.Equals(spKey, prevSpeaker, StringComparison.Ordinal))
                    {
                        var (pillBg, pillFg) = ResolveMineralSpeakerPillColors(slot, dark);
                        spLine.Children.Add(new Border
                        {
                            CornerRadius = new CornerRadius(999),
                            Background = ThemeHelper.Brush(pillBg),
                            Padding = new Thickness(9, 2.5, 9, 2.5),
                            Child = new TextBlock
                            {
                                Text = spKey,
                                FontSize = 11.5,
                                FontWeight = FontWeights.SemiBold,
                                Foreground = ThemeHelper.Brush(pillFg),
                            },
                        });
                    }
                    prevSpeaker = spKey;
                }
                else
                {
                    prevSpeaker = null;
                }

                clippedBadge = new TextBlock
                {
                    Text = L10n.T("· 已收书摘"),
                    FontSize = 10.5,
                    Foreground = ThemeHelper.Brush(activeHaloFg),
                    VerticalAlignment = VerticalAlignment.Center,
                    Visibility = isClipped ? Visibility.Visible : Visibility.Collapsed,
                };
                spLine.Children.Add(clippedBadge);

                if (_blindListen)
                {
                    peekPill = new Button
                    {
                        Content = peeked ? L10n.T("收起") : L10n.T("查看原文"),
                        Height = 20,
                        MinHeight = 20,
                        Padding = new Thickness(7, 0, 7, 0),
                        CornerRadius = new CornerRadius(10),
                        FontSize = 10.5,
                        Foreground = ThemeHelper.Brush(activeHaloFg),
                        Background = ThemeHelper.Brush(Color.FromArgb(dark ? (byte)36 : (byte)26, activeHaloFg.R, activeHaloFg.G, activeHaloFg.B)),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Visibility = active ? Visibility.Collapsed : Visibility.Visible,
                    };
                    peekPill.Click += (_, _) =>
                    {
                        bool nowPeeked = !_peekedTurnIndices.Remove(idx);
                        if (nowPeeked) _peekedTurnIndices.Add(idx);
                        if (_turnVisualByIndex.TryGetValue(idx, out var vm))
                        {
                            if (vm.PeekButton is not null) vm.PeekButton.Content = nowPeeked ? L10n.T("收起") : L10n.T("查看原文");
                            var curHl = ResolvePodcastReadHighlight(_readerDarkTheme);
                            vm.BodyPanel.Opacity = (_blindListen && idx != _readerTurnIdx && !nowPeeked)
                                ? 0.14
                                : (curHl.Style == ReadHighlightStyle.Focus && idx != _readerTurnIdx ? 0.36 : 1.0);
                        }
                    };
                    spLine.Children.Add(peekPill);
                }

                metaHeader.Children.Add(spLine);
                var timeTb = new TextBlock
                {
                    Text = FormatClock(s.T0),
                    FontSize = 11,
                    FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(active ? activeHaloFg : p.T3),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                Grid.SetColumn(timeTb, 1);
                metaHeader.Children.Add(timeTb);
                row.Children.Add(metaHeader);

                double initOpacity = (_blindListen && !active && !peeked)
                    ? 0.14
                    : (hlSpec.Style == ReadHighlightStyle.Focus && !active ? 0.36 : 1.0);
                var body = new StackPanel { Spacing = 5, Opacity = initOpacity };

                string primaryText = (_track == PodcastTrack.Dub && !string.IsNullOrWhiteSpace(s.TextTrans)) ? s.TextTrans! : s.TextOrig;
                bool isLatin = primaryText.Take(24).Count(c => c < 128 && char.IsLetter(c)) > 8;
                var rowFont = isLatin ? geoSerif : serif;
                var coachTerms = ParseCoachNoteTerms(s.CoachNote);
                var mainTb = BuildRichPodcastText(primaryText, rowFont, unknownWords, coachTerms, issue.Id, s.T0, p, tint);
                body.Children.Add(mainTb);

                if (_track == PodcastTrack.Coach && (!string.IsNullOrWhiteSpace(s.TextTrans) || !string.IsNullOrWhiteSpace(s.CoachNote)))
                {
                    if (!string.IsNullOrWhiteSpace(s.TextTrans))
                    {
                        body.Children.Add(new TextBlock
                        {
                            Text = s.TextTrans,
                            FontFamily = serif,
                            FontSize = 13.5,
                            LineHeight = 21,
                            Foreground = ThemeHelper.Brush(p.T2),
                            TextWrapping = TextWrapping.Wrap,
                        });
                    }
                    if (!string.IsNullOrWhiteSpace(s.CoachNote))
                    {
                        body.Children.Add(BuildCoachNoteLine(s.CoachNote!, coachTerms, s.TextOrig, issue.Id, s.T0, p, tint));
                    }
                }

                if (!string.IsNullOrEmpty(s.BookId))
                {
                    string targetBookId = s.BookId;
                    if (keptBooksById is null)
                    {
                        keptBooksById = new Dictionary<string, BookSummary>(StringComparer.Ordinal);
                        foreach (var kb in _library.GetKeptBooks())
                            keptBooksById.TryAdd(kb.Id, kb);
                    }
                    keptBooksById.TryGetValue(targetBookId, out var srcBook);
                    if (srcBook is not null)
                    {
                        var srcBtn = new Button
                        {
                            Content = $"《{srcBook.Title}》",
                            Height = 22,
                            MinHeight = 22,
                            Padding = new Thickness(8, 0, 8, 0),
                            CornerRadius = new CornerRadius(11),
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T2),
                            Background = ThemeHelper.Brush(p.Inset),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.5),
                            HorizontalAlignment = HorizontalAlignment.Left,
                            UseSystemFocusVisuals = false,
                        };
                        if (!string.IsNullOrWhiteSpace(s.BookQuote))
                        {
                            var flyout = new Flyout();
                            var pop = new StackPanel { Width = 310, Spacing = 8 };
                            pop.Children.Add(new TextBlock { Text = $"原书锚点 · {srcBook.Title}", FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                            pop.Children.Add(new TextBlock { Text = $"“{s.BookQuote}”", FontFamily = serif, FontSize = 13, LineHeight = 20, Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap });
                            var openOrigBtn = MakePaperPill(L10n.T("打开原书 →"), accent: true, p, tint);
                            openOrigBtn.HorizontalAlignment = HorizontalAlignment.Right;
                            openOrigBtn.Click += (_, _) => { flyout.Hide(); App.CurrentApp.OpenBook(targetBookId, section: s.BookSection, sentence: (int?)s.BookSentence); };
                            pop.Children.Add(openOrigBtn);
                            flyout.Content = pop;
                            srcBtn.Flyout = flyout;
                        }
                        else
                        {
                            srcBtn.Click += (_, _) => App.CurrentApp.OpenBook(targetBookId, section: s.BookSection, sentence: (int?)s.BookSentence);
                        }
                        body.Children.Add(srcBtn);
                    }
                }

                // Inline saved cut-in Q&A notes anchored in this turn's [T0, T1]
                if (interrupts.Length > 0)
                {
                    foreach (var intr in interrupts)
                    {
                        if (intr.AtSec >= s.T0 - 0.5 && intr.AtSec < s.T1 + 0.5)
                            body.Children.Add(BuildSavedInterruptInlineCard(intr, p, tint));
                    }
                }

                row.Children.Add(body);

                var turnCtx = YYContextMenu.CreateLazy(
                    () => ThemeHelper.IsDark(_library.Prefs.ToElementTheme()),
                    () => _library.Prefs.Tint,
                    m =>
                    {
                        m.AddItem("原声划线并写随想…", "highlighter", async () =>
                        {
                            SetActiveTurnInPlace(idx, bringIntoView: false);
                            await ClipCurrentTurnAsync(issue.Id, promptThought: true);
                        });
                        m.AddItem("在这里插话提问…", "bubble-lines", () =>
                        {
                            SetActiveTurnInPlace(idx, bringIntoView: false);
                            BeginInterrupt(issue);
                        });

                        if (isLatin)
                        {
                            var candWords = ExtractLookupCandidateWords(primaryText);
                            if (candWords.Length > 0)
                            {
                                m.AddSeparator();
                                m.AddSubMenu("查词…", "char-book", sub =>
                                {
                                    foreach (var cw in candWords)
                                    {
                                        string wCopy = cw;
                                        string? cHint = coachTerms.TryGetValue(wCopy, out var gh) ? gh : null;
                                        sub.AddItem(wCopy, "char-book", () => ShowVocabPopover(mainTb, wCopy, cHint, primaryText, issue.Id, s.T0, p, tint), rawText: true);
                                    }
                                });
                            }
                        }
                    });

                var turnCard = new Border
                {
                    CornerRadius = new CornerRadius(14),
                    Background = ComputeTurnBackground(active, isClipped, dark, tint, hlSpec),
                    BorderBrush = active ? ThemeHelper.Brush(activeHaloEdge) : null,
                    BorderThickness = new Thickness(active ? 0.5 : 0),
                    ContextFlyout = turnCtx,
                    Child = row,
                };
                turnCard.Tapped += (_, te) =>
                {
                    if ((DateTime.UtcNow - _lastInlineLinkClickUtc).TotalMilliseconds < 250)
                        return;
                    // Do not hijack taps that originated inside child Buttons/Hyperlinks
                    if (te.OriginalSource is DependencyObject src && IsInsideInteractiveChild(src, turnCard))
                        return;
                    int prevIdx = _readerTurnIdx;
                    _readerTurnIdx = idx;
                    _followSentenceId = _stepMode ? s.Id : null;
                    PlayIssueAtTurn(issue, sentences, idx, exactSeekSec: s.T0);
                    UpdateActiveTurnVisualsInPlace(prevIdx, idx, bringIntoView: false);
                    UpdateActiveWordHighlightInPlace(idx, s.T0);
                    UpdateLiveProgressInPlace(s.T0);
                    RefreshPlayButtonsInPlace();
                    RebuildFollowStripInPlace();
                };

                var rowWords = primaryText == s.TextOrig && s.Words is { Length: > 0 } ? s.Words : [];
                var meta = new TurnVisualMeta
                {
                    TurnIndex = idx,
                    SentenceId = s.Id,
                    Sentence = s,
                    DisplayText = primaryText,
                    Words = rowWords,
                    Font = rowFont,
                    CoachTerms = coachTerms,
                    UnknownWords = unknownWords,
                    MainTb = mainTb,
                    Card = turnCard,
                    TimeTb = timeTb,
                    BodyPanel = body,
                    ClippedBadge = clippedBadge,
                    PeekButton = peekPill,
                    IsClipped = isClipped,
                };
                _turnCardElements.Add(turnCard);
                _turnVisualByIndex[idx] = meta;
                turnsStack.Children.Add(turnCard);
            }
            sheet.Children.Add(turnsStack);
            if (_turnVisualByIndex.TryGetValue(_readerTurnIdx, out var initialActiveVm))
            {
                double initSec = _playing && _playingIssueId == issue.Id && _usingExternalMedia
                    ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                    : initialActiveVm.Sentence.T0;
                UpdateActiveWordHighlightInPlace(_readerTurnIdx, initSec);
            }
        }

        var transcriptScroll = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Padding = new Thickness(12, 0, 36, 0),
            Content = sheet,
        };
        _transcriptScroll = transcriptScroll;
        transcriptScroll.Loaded += (_, _) =>
        {
            if (_turnVisualByIndex.TryGetValue(_readerTurnIdx, out var activeVm) && _readerTurnIdx > 0)
            {
                try { activeVm.Card.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false, VerticalAlignmentRatio = 0.35 }); }
                catch { try { activeVm.Card.StartBringIntoView(); } catch { } }
            }
            if (!_interruptOpen && !_drawerOpen)
            {
                try { sheet.Focus(FocusState.Programmatic); } catch { }
                _shelf.DispatcherQueue.TryEnqueue(() =>
                {
                    if (!_disposed && !_interruptOpen && !_drawerOpen && !_listenCardOpen && OpenIssueId == issue.Id)
                    {
                        try { sheet.Focus(FocusState.Programmatic); } catch { }
                    }
                });
            }
        };

        var readerViewport = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
        };
        if (sentences.Length > 0)
        {
            readerViewport.Children.Add(BuildPodcastPaperReaderViewport(issue, sentences, dark));
        }
        else
        {
            readerViewport.Children.Add(transcriptScroll);
        }

        // Floating follow-along status strip right above the 44px slim player bar
        var followStripHost = new Border
        {
            MaxWidth = 700,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(16, 0, 16, 8),
            Visibility = Visibility.Collapsed,
        };
        ThemeHelper.ApplyElevation(followStripHost, readerViewport, 12f);
        _followStripHost = followStripHost;
        readerViewport.Children.Add(followStripHost);

        // Non-modal floating bottom 插话 card anchored right above the 44px slim player bar!
        var interruptHost = new Border
        {
            MaxWidth = 676,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(16, 0, 16, 0),
            Visibility = _interruptOpen ? Visibility.Visible : Visibility.Collapsed,
        };
        ThemeHelper.ApplyElevation(interruptHost, readerViewport, 18f);
        _interruptCardHost = interruptHost;
        if (_interruptOpen)
        {
            RebuildFloatingInterruptCard(issue);
        }
        readerViewport.Children.Add(interruptHost);

        // Share the reader’s Fluent practice overlay.
        var shadowingHost = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            Visibility = _shadowingOpen && !_interruptOpen && sentences.Length > 0 ? Visibility.Visible : Visibility.Collapsed,
        };
        _shadowingCardHost = shadowingHost;
        if (_shadowingOpen && !_interruptOpen && sentences.Length > 0)
        {
            MountShadowingPracticeOverlay(issue, sentences);
        }
        readerViewport.Children.Add(shadowingHost);

        // Single-row 44px bottom slim player bar mounted in ShelfWindow's BottomDock
        var slimDock = BuildSlimPlayerBar(issue, sentences, dark, p, tint);
        _shelf.SetBottomDock(slimDock);
        RebuildFollowStripInPlace();

        return readerViewport;
    }

    private FrameworkElement BuildL0ShownotesFallback(PodcastIssue issue, YYPalette p, YYTintColors tint, FontFamily serif)
    {
        var wrap = new StackPanel { Spacing = 14, Margin = new Thickness(0, 6, 0, 0) };

        var bannerGrid = new Grid { ColumnSpacing = 10 };
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bannerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var waveIcon = YYIcons.Make("wave", 14, ThemeHelper.Brush(p.T2));
        waveIcon.VerticalAlignment = VerticalAlignment.Center;
        bannerGrid.Children.Add(waveIcon);

        bool hasAudio = !string.IsNullOrWhiteSpace(issue.LocalAudioPath) || !string.IsNullOrWhiteSpace(issue.AudioUrl);
        bool busy = _transcribingIssueId == issue.Id;
        bool fetchingRemote = _fetchingTranscriptIssueId == issue.Id;
        bool canAuto = _library.Podcasts.CanAutoTranscribe(issue);
        bool autoStarting = _autoStartingIssueId == issue.Id;
        if (hasAudio && !busy && !fetchingRemote && !autoStarting && canAuto
            && !_autoTranscribeSkippedIds.Contains(issue.Id) && _transcribingIssueId is null)
        {
            autoStarting = true;
            _ = EnsureTranscriptIfNeededAsync(issue);
        }
        bool isWorking = busy || fetchingRemote || autoStarting;
        string headline = busy
            ? (string.IsNullOrWhiteSpace(_transcribeStatus) ? L10n.T("正在自动生成逐字字幕…") : _transcribeStatus)
            : (fetchingRemote
                ? L10n.T("正在拉取节目官方字幕…")
                : (autoStarting
                    ? L10n.T("正在自动准备字幕…")
                    : (hasAudio && !canAuto
                        ? L10n.T("准备离线模型后将自动生成字幕")
                        : (_autoTranscribeSkippedIds.Contains(issue.Id)
                            ? L10n.T("已暂停自动生成字幕")
                            : L10n.T("原声播放中 · 字幕尚未就绪")))));
        string subline = isWorking
            ? L10n.T("无字幕时默认自动生成，首屏片刻即出；如需使用外部字幕可随时替换。")
            : (hasAudio && !canAuto
                ? L10n.T("完成一次准备后，打开无字幕节目会自动生成；少数场景也可手动导入替换。")
                : L10n.T("可随时重新生成逐字字幕，或手动导入外部字幕文件（SRT / VTT / LRC / JSON）替换。"));

        var textCol = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var headlineTb = new TextBlock
        {
            Text = headline,
            FontSize = 12.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
        };
        _transcribeStatusHeadline = headlineTb;
        textCol.Children.Add(headlineTb);
        textCol.Children.Add(new TextBlock
        {
            Text = subline,
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        Grid.SetColumn(textCol, 1);
        bannerGrid.Children.Add(textCol);

        var actionsRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        string targetId = issue.Id;
        if (hasAudio)
        {
            if (busy)
            {
                var cancelBtn = MakePaperPill(L10n.T("取消"), accent: false, p, tint);
                cancelBtn.Height = 26;
                cancelBtn.Click += (_, _) => CancelOnDeviceTranscribe();
                actionsRow.Children.Add(cancelBtn);
            }
            else if (!isWorking)
            {
                var trBtn = MakePaperPill(!canAuto ? L10n.T("下载并生成字幕") : L10n.T("重新生成字幕"), accent: true, p, tint);
                trBtn.Height = 26;
                trBtn.Click += async (_, _) => await RunOnDeviceTranscribeAsync(targetId);
                actionsRow.Children.Add(trBtn);
            }
        }

        var importLink = new Button
        {
            Content = L10n.T("改用导入字幕"),
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(4, 0, 4, 0),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
        };
        importLink.Click += async (_, _) => await PickAndImportSubtitleAsync(targetId);
        actionsRow.Children.Add(importLink);
        Grid.SetColumn(actionsRow, 2);
        bannerGrid.Children.Add(actionsRow);

        wrap.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Padding = new Thickness(14, 11, 14, 11),
            Child = bannerGrid,
        });

        if (!string.IsNullOrWhiteSpace(issue.Shownotes))
        {
            wrap.Children.Add(new TextBlock
            {
                Text = issue.Shownotes,
                FontFamily = serif,
                FontSize = 14.5,
                Foreground = ThemeHelper.Brush(p.T2),
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 25,
                Margin = new Thickness(0, 4, 0, 0),
            });
        }

        return wrap;
    }

    private static Border BuildSavedInterruptInlineCard(PodcastInterrupt intr, YYPalette p, YYTintColors tint)
    {
        var intrCard = new StackPanel { Spacing = 3 };
        intrCard.Children.Add(new TextBlock
        {
            Text = $"🎙 插话：{intr.Question}",
            FontSize = 11.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        });
        intrCard.Children.Add(new TextBlock
        {
            Text = intr.Answer,
            FontSize = 12,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            LineHeight = 18,
        });
        return new Border
        {
            CornerRadius = new CornerRadius(9),
            Background = ThemeHelper.Brush(p.Inset),
            Padding = new Thickness(10, 7, 10, 7),
            Margin = new Thickness(0, 4, 0, 0),
            Child = intrCard,
        };
    }

    // ---------- Single-Row 44px Bottom Slim Player Bar & Dynamic Segmented Scrubber ----------

    internal static bool IsSecondStudioSpeaker(MagazineSentence[] sentences, int turnIndex, string? explicitSpeaker = null)
    {
        string target = (explicitSpeaker ?? (turnIndex >= 0 && turnIndex < sentences.Length ? sentences[turnIndex].Speaker : null) ?? "").Trim();
        if (string.IsNullOrEmpty(target))
            return turnIndex >= 0 && turnIndex % 2 == 1;

        var seen = new List<string>(4);
        foreach (var sent in sentences)
        {
            string name = (sent.Speaker ?? "").Trim();
            if (name.Length == 0) continue;
            int idx = seen.FindIndex(x => string.Equals(x, name, StringComparison.OrdinalIgnoreCase));
            if (idx < 0)
            {
                idx = seen.Count;
                seen.Add(name);
            }
            if (string.Equals(name, target, StringComparison.OrdinalIgnoreCase))
                return idx % 2 == 1;
        }
        return turnIndex >= 0 && turnIndex % 2 == 1;
    }

    private List<PlayerSegment> BuildPlayerSegments(PodcastIssue issue, MagazineSentence[] sentences, double totalDur)
    {
        double total = Math.Max(1.0, totalDur);
        PodcastClip[] issueClips;
        try { issueClips = _library.Core.PodcastClips(issue.Id); }
        catch { issueClips = []; }

        var sortedChapters = (issue.Chapters ?? []).OrderBy(c => c.StartSec).ToArray();
        if (sortedChapters.Length > 0)
        {
            var raw = new List<(string Title, double Start, double End)>();
            if (sortedChapters[0].StartSec > 15)
                raw.Add((L10n.T("开场"), 0, sortedChapters[0].StartSec));
            for (int i = 0; i < sortedChapters.Length; i++)
            {
                double start = Math.Max(0, sortedChapters[i].StartSec);
                double nextStart = i + 1 < sortedChapters.Length ? sortedChapters[i + 1].StartSec : total;
                double end = Math.Min(total, Math.Max(start + 1.0, sortedChapters[i].EndSec ?? nextStart));
                raw.Add((sortedChapters[i].Title, start, end));
            }
            int topicCounter = 0;
            var result = new List<PlayerSegment>(raw.Count);
            for (int idx = 0; idx < raw.Count; idx++)
            {
                var item = raw[idx];
                var spanSents = sentences.Where(s => s.T0 >= item.Start - 1.0 && s.T0 < item.End).ToArray();
                bool isAd = spanSents.Length > 0 && spanSents.All(s => !string.IsNullOrEmpty(s.SkipReason));
                bool hasBook = spanSents.Any(s => !string.IsNullOrEmpty(s.BookId));
                var clipsInSpan = issueClips.Where(c => c.T0 >= item.Start && c.T0 <= item.End).Select(c => c.T0).ToArray();
                int? tIdx = isAd ? null : ++topicCounter;
                result.Add(new PlayerSegment(idx, tIdx, item.Title, item.Start, item.End, isAd, hasBook, clipsInSpan));
            }
            return result;
        }

        var firstAd = sentences.FirstOrDefault(s => !string.IsNullOrEmpty(s.SkipReason));
        if (firstAd is not null && firstAd.T1 < total - 15)
        {
            double split = Math.Max(12.0, firstAd.T1);
            return
            [
                new PlayerSegment(0, null, L10n.T("寒暄与赞助"), 0, split, true, false, issueClips.Where(c => c.T0 < split).Select(c => c.T0).ToArray()),
                new PlayerSegment(1, 1, issue.ShowTitle, split, total, false, sentences.Any(s => !string.IsNullOrEmpty(s.BookId)), issueClips.Where(c => c.T0 >= split).Select(c => c.T0).ToArray()),
            ];
        }

        return
        [
            new PlayerSegment(0, 1, issue.ShowTitle, 0, total, false, sentences.Any(s => !string.IsNullOrEmpty(s.BookId)), issueClips.Select(c => c.T0).ToArray()),
        ];
    }

    private static SegLayout[] ComputeSegLayouts(IReadOnlyList<PlayerSegment> segments, double totalWidth, double gap)
    {
        if (segments.Count == 0) return [];
        double usable = Math.Max(1.0, totalWidth - gap * Math.Max(0, segments.Count - 1));
        double totalDur = Math.Max(1.0, segments.Sum(s => s.Duration));
        double minWeight = segments.Count > 1 ? totalDur * 0.065 : totalDur;
        double[] weights = segments.Select(s => Math.Max(s.Duration, minWeight)).ToArray();
        double weightSum = Math.Max(1.0, weights.Sum());

        var layouts = new SegLayout[segments.Count];
        double cursor = 0;
        for (int i = 0; i < segments.Count; i++)
        {
            double w = usable * (weights[i] / weightSum);
            layouts[i] = new SegLayout(segments[i], cursor, Math.Max(4.0, w));
            cursor += w + gap;
        }
        return layouts;
    }

    private static double XPositionForTime(double sec, SegLayout[] layouts)
    {
        if (layouts.Length == 0) return 0;
        for (int i = 0; i < layouts.Length; i++)
        {
            var item = layouts[i];
            if (sec <= item.Seg.EndSec || i == layouts.Length - 1)
            {
                double frac = Math.Clamp((sec - item.Seg.StartSec) / item.Seg.Duration, 0, 1);
                return item.X + item.Width * frac;
            }
        }
        return layouts[0].X;
    }

    private static double TimeForXPosition(double x, SegLayout[] layouts)
    {
        if (layouts.Length == 0) return 0;
        var target = layouts[0];
        for (int i = 0; i < layouts.Length; i++)
        {
            if (x >= layouts[i].X - 1.5) target = layouts[i];
            else break;
        }
        double frac = Math.Clamp((x - target.X) / Math.Max(1.0, target.Width), 0, 1);
        return target.Seg.StartSec + target.Seg.Duration * frac;
    }

    private Border BuildSlimPlayerBar(PodcastIssue issue, MagazineSentence[] sentences, bool dark, YYPalette p, YYTintColors tint)
    {
        bool isPlayingNow = _playing && _playingIssueId == issue.Id;
        double totalDur = Math.Max(1.0, Math.Max(issue.DurationSec, sentences.Length > 0 ? sentences[^1].T1 : 1.0));
        double curSec = isPlayingNow && _usingExternalMedia
            ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
            : (isPlayingNow && _playingTurnIdx < _playingSentences.Length
                ? _playingSentences[_playingTurnIdx].T0
                : (_readerTurnIdx < sentences.Length ? sentences[_readerTurnIdx].T0 : issue.PositionSec));

        var segments = BuildPlayerSegments(issue, sentences, totalDur);
        int topicCount = segments.Count(s => !s.IsAd);

        // Single-row 44px bar (PodcastReaderView.swift:1888-2063)
        var row = new Grid { Height = 44, Padding = new Thickness(10, 0, 10, 0), ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // 1. Left typographic transport (`-15s · 28px ▶ · +15s`)
        var leftTrans = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        var backBtn = MakeCompactTextButton("-15s", p);
        backBtn.Click += (_, _) => StepPlayback(issue, sentences, forward: false, deltaSec: 15);
        leftTrans.Children.Add(backBtn);

        var playIconHost = new ContentPresenter
        {
            Content = YYIcons.Make(isPlayingNow ? "pause" : "play", 10, ThemeHelper.Brush(p.Card), filled: true),
        };
        var mainPlayBtn = new Button
        {
            Width = 28,
            Height = 28,
            MinWidth = 28,
            MinHeight = 28,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(14),
            Background = ThemeHelper.Brush(p.T1),
            BorderThickness = new Thickness(0),
            Margin = new Thickness(2, 0, 2, 0),
            UseSystemFocusVisuals = false,
            Content = playIconHost,
        };
        ToolTipService.SetToolTip(mainPlayBtn, L10n.T("播放 / 暂停 (Space)"));
        mainPlayBtn.Click += (_, _) =>
        {
            if (_stepMode && sentences.Length > 0)
            {
                HandleStepControl(issue, sentences, StepControlInput.PlayPause);
            }
            else if (_playing && _playingIssueId == issue.Id)
            {
                StopPlayback();
                RefreshPlayButtonsInPlace();
            }
            else
            {
                PlayIssueAtTurn(issue, sentences, _readerTurnIdx);
                RefreshPlayButtonsInPlace();
            }
        };
        leftTrans.Children.Add(mainPlayBtn);

        var fwdBtn = MakeCompactTextButton("+15s", p);
        fwdBtn.Click += (_, _) => StepPlayback(issue, sentences, forward: true, deltaSec: 15);
        leftTrans.Children.Add(fwdBtn);
        row.Children.Add(leftTrans);

        // 2. Center stretch: Chapter menu + Dynamic-width Segmented Scrubber + Clock
        var centerGrid = new Grid
        {
            ColumnSpacing = 7,
            VerticalAlignment = VerticalAlignment.Center,
            Opacity = _interruptOpen ? 0.45 : 1.0,
            IsHitTestVisible = !_interruptOpen,
        };
        centerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        centerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        centerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        TextBlock? chapterLbl = null;
        if (segments.Count > 1)
        {
            var curSeg = segments.LastOrDefault(s => curSec >= s.StartSec) ?? segments[0];
            chapterLbl = new TextBlock
            {
                Text = curSeg.IsAd ? L10n.T("赞助") : $"{curSeg.TopicIndex ?? 1:D2}/{Math.Max(1, topicCount):D2}",
                FontSize = 10.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(curSeg.IsAd ? p.T3 : tint.Accent),
                VerticalAlignment = VerticalAlignment.Center,
            };
            var chapSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            chapSp.Children.Add(chapterLbl);
            chapSp.Children.Add(YYIcons.Make("chevron-down", 8.5, ThemeHelper.Brush(p.T3)));

            var chapMenu = new MenuFlyout();
            foreach (var seg in segments)
            {
                var targetSeg = seg;
                string prefix = targetSeg.IsAd ? L10n.T("[赞助]") : (targetSeg.TopicIndex is int ti ? $"{ti:D2}" : "");
                string bookMark = targetSeg.HasBookMention ? " · 📖" : "";
                var mi = new MenuFlyoutItem { Text = $"{FormatClock(targetSeg.StartSec)}  {prefix} {targetSeg.Title}{bookMark}" };
                mi.Click += (_, _) => SeekIssueToSeconds(issue, sentences, targetSeg.StartSec);
                chapMenu.Items.Add(mi);
            }

            var chapBtn = new Button
            {
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(5, 0, 5, 0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = chapSp,
                Flyout = chapMenu,
            };
            ToolTipService.SetToolTip(chapBtn, curSeg.Title);
            centerGrid.Children.Add(chapBtn);
        }

        // Dynamic-width Segmented Scrubber (SizeChanged-driven, NEVER hardcoded 584px!)
        var scrubHost = new Grid
        {
            Height = 22,
            MinWidth = 140,
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var scrubCanvas = new Canvas { Height = 22, IsHitTestVisible = false };
        scrubHost.Children.Add(scrubCanvas);

        double? hoverSec = null;
        bool isDraggingScrub = false;
        double liveDisplayedSec = curSec;
        Color clipGold = Color.FromArgb(255, 201, 154, 59);
        Color idleTrack = dark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(34, 38, 34, 28);

        void RenderSegmentedScrubber(double activeSec)
        {
            liveDisplayedSec = activeSec;
            double w = scrubHost.ActualWidth;
            if (w < 16) return;
            scrubCanvas.Children.Clear();

            double gap = segments.Count > 1 ? 3.5 : 0;
            var layouts = ComputeSegLayouts(segments, w, gap);
            var curSeg = segments.LastOrDefault(s => activeSec >= s.StartSec) ?? segments[0];
            if (chapterLbl is not null)
            {
                chapterLbl.Text = curSeg.IsAd ? L10n.T("赞助") : $"{curSeg.TopicIndex ?? 1:D2}/{Math.Max(1, topicCount):D2}";
                chapterLbl.Foreground = ThemeHelper.Brush(curSeg.IsAd ? p.T3 : tint.Accent);
            }

            double midY = 11.0;
            foreach (var item in layouts)
            {
                bool isCurSeg = item.Seg.Id == curSeg.Id;
                double barH = item.Seg.IsAd ? 2.6 : (isCurSeg ? 4.8 : 3.6);
                double fillFrac = activeSec >= item.Seg.EndSec
                    ? 1.0
                    : (activeSec <= item.Seg.StartSec ? 0.0 : (activeSec - item.Seg.StartSec) / item.Seg.Duration);

                var bgBar = new Border
                {
                    Width = item.Width,
                    Height = barH,
                    CornerRadius = new CornerRadius(barH / 2),
                    Background = ThemeHelper.Brush(idleTrack),
                    Opacity = item.Seg.IsAd ? 0.45 : 1.0,
                };
                Canvas.SetLeft(bgBar, item.X);
                Canvas.SetTop(bgBar, midY - barH / 2);
                scrubCanvas.Children.Add(bgBar);

                if (fillFrac > 0.002)
                {
                    var fillBar = new Border
                    {
                        Width = Math.Max(barH, item.Width * fillFrac),
                        Height = barH,
                        CornerRadius = new CornerRadius(barH / 2),
                        Background = ThemeHelper.Brush(item.Seg.IsAd ? p.T3 : (isCurSeg ? tint.Accent : p.T1)),
                        Opacity = item.Seg.IsAd ? 0.55 : (isCurSeg ? 1.0 : 0.72),
                    };
                    Canvas.SetLeft(fillBar, item.X);
                    Canvas.SetTop(fillBar, midY - barH / 2);
                    scrubCanvas.Children.Add(fillBar);
                }

                foreach (double clipSec in item.Seg.ClipTimes)
                {
                    double cFrac = Math.Clamp((clipSec - item.Seg.StartSec) / item.Seg.Duration, 0, 1);
                    var tick = new Border
                    {
                        Width = 2.5,
                        Height = barH + 3,
                        CornerRadius = new CornerRadius(1.25),
                        Background = ThemeHelper.Brush(clipGold),
                    };
                    Canvas.SetLeft(tick, item.X + Math.Clamp(item.Width * cFrac - 1.25, 0, Math.Max(0, item.Width - 2.5)));
                    Canvas.SetTop(tick, midY - (barH + 3) / 2);
                    scrubCanvas.Children.Add(tick);
                }
            }

            double knobSize = isDraggingScrub ? 11.0 : 9.0;
            double knobX = Math.Clamp(XPositionForTime(activeSec, layouts), knobSize / 2, Math.Max(knobSize / 2, w - knobSize / 2));
            var knob = new Border
            {
                Width = knobSize,
                Height = knobSize,
                CornerRadius = new CornerRadius(knobSize / 2),
                Background = ThemeHelper.Brush(isDraggingScrub ? tint.Accent : p.T1),
                BorderBrush = ThemeHelper.Brush(p.Card),
                BorderThickness = new Thickness(1.5),
            };
            Canvas.SetLeft(knob, knobX - knobSize / 2);
            Canvas.SetTop(knob, midY - knobSize / 2);
            scrubCanvas.Children.Add(knob);

            if (hoverSec is double pSec)
            {
                var pSeg = segments.LastOrDefault(s => pSec >= s.StartSec) ?? segments[0];
                string tip = segments.Count > 1 ? $"{pSeg.Title} · {FormatClock(pSec)}" : FormatClock(pSec);
                ToolTipService.SetToolTip(scrubHost, tip);
            }
        }

        scrubHost.SizeChanged += (_, _) => RenderSegmentedScrubber(liveDisplayedSec);
        scrubHost.PointerMoved += (_, pe) =>
        {
            double w = Math.Max(1.0, scrubHost.ActualWidth);
            var layouts = ComputeSegLayouts(segments, w, segments.Count > 1 ? 3.5 : 0);
            double sec = TimeForXPosition(pe.GetCurrentPoint(scrubHost).Position.X, layouts);
            hoverSec = sec;
            if (isDraggingScrub)
            {
                RenderSegmentedScrubber(sec);
                if (_slimClockTb is not null) _slimClockTb.Text = FormatClock(sec);
            }
        };
        scrubHost.PointerExited += (_, _) => hoverSec = null;
        scrubHost.PointerPressed += (_, pe) =>
        {
            isDraggingScrub = true;
            scrubHost.CapturePointer(pe.Pointer);
            double w = Math.Max(1.0, scrubHost.ActualWidth);
            var layouts = ComputeSegLayouts(segments, w, segments.Count > 1 ? 3.5 : 0);
            double sec = TimeForXPosition(pe.GetCurrentPoint(scrubHost).Position.X, layouts);
            RenderSegmentedScrubber(sec);
            if (_slimClockTb is not null) _slimClockTb.Text = FormatClock(sec);
        };
        scrubHost.PointerReleased += (_, pe) =>
        {
            if (!isDraggingScrub) return;
            isDraggingScrub = false;
            scrubHost.ReleasePointerCapture(pe.Pointer);
            double w = Math.Max(1.0, scrubHost.ActualWidth);
            var layouts = ComputeSegLayouts(segments, w, segments.Count > 1 ? 3.5 : 0);
            double target = TimeForXPosition(pe.GetCurrentPoint(scrubHost).Position.X, layouts);
            RenderSegmentedScrubber(target);
            SeekIssueToSeconds(issue, sentences, target);
        };

        Grid.SetColumn(scrubHost, 1);
        centerGrid.Children.Add(scrubHost);

        var clockTb = new TextBlock
        {
            Text = FormatClock(curSec),
            FontSize = 10.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
        };
        Grid.SetColumn(clockTb, 2);
        centerGrid.Children.Add(clockTb);

        Grid.SetColumn(centerGrid, 1);
        row.Children.Add(centerGrid);

        // 3. Book-Reader-matched quiet popover trigger (no speed clutter) · `🎙 插话`
        //    (The `?` step-guide orb is detached outside to the right, matching Book Reader 1:1.)
        var rightTools = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };

        bool stepOn = _stepMode && sentences.Length > 0;
        string triggerIcon = stepOn ? "arrow-down-circle" : (_blindListen ? "eye-slash" : "headphones");
        string triggerLabel = stepOn && _blindListen
            ? $"{L10n.T("逐句")} · {L10n.T("盲听")}"
            : (stepOn ? L10n.T("逐句模式") : (_blindListen ? L10n.T("盲听") : L10n.T("播客")));

        var triggerSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        triggerSp.Children.Add(YYIcons.Make(triggerIcon, 11, ThemeHelper.Brush(stepOn || _blindListen ? tint.Accent : p.T2)));
        triggerSp.Children.Add(new TextBlock
        {
            Text = triggerLabel,
            FontSize = 11.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        triggerSp.Children.Add(YYIcons.Make("chevron-up", 8.5, ThemeHelper.Brush(p.T3)));

        // Custom Popover Card (1:1 with macOS `PodcastListenCard` & Book Reader `ListenCard`)
        var listenPresenterStyle = new Style(typeof(FlyoutPresenter))
        {
            BasedOn = Application.Current.Resources["YYFloatFlyoutPresenterStyle"] as Style,
        };
        listenPresenterStyle.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, 520.0));
        var listenFlyout = new Flyout
        {
            Placement = FlyoutPlacementMode.Top,
            ShouldConstrainToRootBounds = true,
            FlyoutPresenterStyle = listenPresenterStyle,
        };
        var cardContentHost = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        var cardWrapper = new Border
        {
            Width = 460,
            Padding = new Thickness(16, 14, 16, 14),
            Background = ThemeHelper.Brush(p.Card),
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Child = cardContentHost,
        };
        ThemeHelper.ApplyControlThemeResources(cardWrapper.Resources, dark, _library.Prefs.Tint);
        listenFlyout.Content = cardWrapper;

        void RenderListenCardMain()
        {
            var mainStack = new StackPanel { Spacing = 12 };

            // Header row: `播客` + complete key hints matching macOS PodcastReaderView.swift:3439-3467
            var head = new Grid();
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.Children.Add(new TextBlock
            {
                Text = L10n.T("播客"),
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            });
            var hintSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            if (_stepMode && sentences.Length > 0)
            {
                hintSp.Children.Add(YYChrome.MakeKeycap("↑", dark));
                hintSp.Children.Add(YYChrome.MakeKeycap("↓", dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("上下句"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 3, 0) });
                hintSp.Children.Add(YYChrome.MakeKeycap("←", dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("重播"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 3, 0) });
                hintSp.Children.Add(YYChrome.MakeKeycap("→", dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("句末停"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 3, 0) });
                hintSp.Children.Add(YYChrome.MakeKeycap("H", dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("原声划线"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            }
            else
            {
                hintSp.Children.Add(YYChrome.MakeKeycap(L10n.T("空格"), dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("播停"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) });
                hintSp.Children.Add(YYChrome.MakeKeycap("[", dark));
                hintSp.Children.Add(YYChrome.MakeKeycap("]", dark));
                hintSp.Children.Add(new TextBlock { Text = L10n.T("上一句 / 下一句"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            }
            Grid.SetColumn(hintSp, 2);
            head.Children.Add(hintSp);
            mainStack.Children.Add(head);

            // Speed section (`速度` · `1.0×` · `不变调` + Slider `0.8..3.0` + tick marks)
            var speedWrap = new StackPanel { Spacing = 6 };
            var speedHead = new Grid();
            speedHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            speedHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            speedHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var speedLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            speedLeft.Children.Add(new TextBlock { Text = L10n.T("速度"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Bottom });
            var bigRateTb = new TextBlock { Text = FormatRateLabel(_rate), FontSize = 17, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Bottom };
            speedLeft.Children.Add(bigRateTb);
            speedLeft.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(5),
                Background = ThemeHelper.Brush(p.Inset),
                Padding = new Thickness(6, 2, 6, 2),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock { Text = L10n.T("不变调"), FontSize = 10, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) },
            });
            speedHead.Children.Add(speedLeft);

            int remMin = Math.Max(1, (int)Math.Round(Math.Max(0, totalDur - liveDisplayedSec) / Math.Max(0.5, _rate) / 60.0));
            var remTb = new TextBlock
            {
                Text = L10n.T($"本集约剩 {remMin} 分钟"),
                FontSize = 10.5,
                Foreground = ThemeHelper.Brush(p.T3),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(remTb, 2);
            speedHead.Children.Add(remTb);
            speedWrap.Children.Add(speedHead);

            double[] sliderMarks = [0.8, 1.0, 1.5, 2.0, 2.5, 3.0];
            var markButtons = new List<(double Mark, TextBlock Tb)>();
            var rateSlider = new Slider
            {
                Minimum = 0.8,
                Maximum = 3.0,
                StepFrequency = 0.1,
                Value = Math.Clamp(_rate, 0.8, 3.0),
                IsThumbToolTipEnabled = false,
            };
            void SyncRateVisuals(double r)
            {
                bigRateTb.Text = FormatRateLabel(r);
                int m = Math.Max(1, (int)Math.Round(Math.Max(0, totalDur - liveDisplayedSec) / Math.Max(0.5, r) / 60.0));
                remTb.Text = L10n.T($"本集约剩 {m} 分钟");
                foreach (var (mk, tb) in markButtons)
                {
                    bool hit = Math.Abs(r - mk) < 0.05;
                    tb.FontWeight = hit ? FontWeights.Bold : FontWeights.Normal;
                    tb.Foreground = ThemeHelper.Brush(hit ? p.T1 : p.T3);
                }
            }
            rateSlider.ValueChanged += (_, args) =>
            {
                double snapped = Math.Round(args.NewValue * 10.0) / 10.0;
                if (Math.Abs(snapped - _rate) >= 0.01) SetPlaybackRate(snapped);
                SyncRateVisuals(_rate);
            };
            speedWrap.Children.Add(rateSlider);

            var marksGrid = new Grid();
            for (int mi = 0; mi < sliderMarks.Length; mi++)
            {
                marksGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                double mkVal = sliderMarks[mi];
                string mkText = Math.Abs(mkVal - Math.Round(mkVal)) < 0.01 ? $"{(int)Math.Round(mkVal)}" : $"{mkVal:0.0}";
                var mkTb = new TextBlock
                {
                    Text = mkText,
                    FontSize = 10.5,
                    FontWeight = Math.Abs(_rate - mkVal) < 0.05 ? FontWeights.Bold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(Math.Abs(_rate - mkVal) < 0.05 ? p.T1 : p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                };
                markButtons.Add((mkVal, mkTb));
                var mkBtn = new Button
                {
                    Content = mkTb,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(4, 2, 4, 2),
                    MinWidth = 0,
                    MinHeight = 20,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    UseSystemFocusVisuals = false,
                };
                mkBtn.Click += (_, _) =>
                {
                    SetPlaybackRate(mkVal);
                    rateSlider.Value = mkVal;
                    SyncRateVisuals(_rate);
                };
                Grid.SetColumn(mkBtn, mi);
                marksGrid.Children.Add(mkBtn);
            }
            speedWrap.Children.Add(marksGrid);
            mainStack.Children.Add(speedWrap);

            // Embedded 16-segment 0–150% independent volume control (parity with Book Reader / PDF / Audiobook)
            mainStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
            string volIssueId = issue.Id;
            mainStack.Children.Add(BookVolumeControlBuilder.BuildPanel(
                dark: dark,
                tintId: _library.Prefs.Tint,
                getState: () => GetIssueVolumeState(volIssueId),
                setFollowSystem: follow => SetIssueFollowSystemVolume(volIssueId, follow),
                setVolume: vol => SetIssueVolume(volIssueId, vol),
                toggleMute: () => ToggleIssueMute(volIssueId)));
            mainStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

            // `朗读高亮` row -> slides in-card to Book Reader's `ColorRulesDialog.BuildReadHighlightSettingsPanel`
            if (sentences.Length > 0)
            {
                var rs = _library.GetReaderSettings();
                var curHlStyle = rs.ReadHighlight ?? ReadHighlightStyle.Text;
                var hlDotColor = ColorRulesDialog.ResolveReadHighlightDot(rs.ReadHighlightColor, curHlStyle, dark);
                var hlRowGrid = new Grid { ColumnSpacing = 8 };
                hlRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                hlRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                hlRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                hlRowGrid.Children.Add(YYIcons.Make("highlighter", 12, ThemeHelper.Brush(p.T2)));
                var hlTitle = new TextBlock { Text = L10n.T("朗读高亮"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(hlTitle, 1);
                hlRowGrid.Children.Add(hlTitle);

                var hlRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                hlRight.Children.Add(new Border { Width = 8.5, Height = 8.5, CornerRadius = new CornerRadius(4.25), Background = ThemeHelper.Brush(hlDotColor) });
                hlRight.Children.Add(new TextBlock
                {
                    Text = $"{ColorRulesDialog.ReadHighlightLabel(curHlStyle)} · {ColorRulesDialog.ReadHighlightColorLabel(rs.ReadHighlightColor)}",
                    FontSize = 11,
                    Foreground = ThemeHelper.Brush(p.T2),
                    VerticalAlignment = VerticalAlignment.Center,
                });
                hlRight.Children.Add(YYIcons.Make("chevron-right", 10, ThemeHelper.Brush(p.T3)));
                Grid.SetColumn(hlRight, 2);
                hlRowGrid.Children.Add(hlRight);

                var hlRowBtn = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Height = 32,
                    MinHeight = 32,
                    Padding = new Thickness(6, 0, 6, 0),
                    CornerRadius = new CornerRadius(8),
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = hlRowGrid,
                };
                hlRowBtn.Click += (_, _) => RenderListenCardHighlightSubpage();
                mainStack.Children.Add(hlRowBtn);
            }

            // Mode tiles (`逐句模式` · `盲听`, matching `ListenCard.tiles` unified jade green active state)
            var tilesGrid = new Grid { ColumnSpacing = 6 };
            var jadeFg = dark ? Windows.UI.Color.FromArgb(255, 110, 208, 154) : Windows.UI.Color.FromArgb(255, 45, 130, 86);
            var jadeBg = dark ? Windows.UI.Color.FromArgb(41, 93, 187, 136) : Windows.UI.Color.FromArgb(255, 234, 245, 239);
            Button MakeModeTile(string iconName, string title, string detail, bool on, Action onClick)
            {
                var fgBrush = ThemeHelper.Brush(on ? jadeFg : p.T1);
                var subBrush = ThemeHelper.Brush(p.T2);
                var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
                sp.Children.Add(YYIcons.Make(iconName, 13.5, fgBrush));
                var txt = new StackPanel { Spacing = 1 };
                txt.Children.Add(new TextBlock { Text = title, FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = fgBrush });
                txt.Children.Add(new TextBlock { Text = detail, FontSize = 10, Foreground = subBrush });
                sp.Children.Add(txt);
                var tb = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                    Height = 44,
                    MinHeight = 44,
                    Padding = new Thickness(10, 0, 10, 0),
                    CornerRadius = new CornerRadius(12),
                    Background = ThemeHelper.Brush(on ? jadeBg : p.Inset),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = sp,
                };
                tb.Click += (_, _) => onClick();
                return tb;
            }

            tilesGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tilesGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            string stepDetail = sentences.Length > 0
                ? (_stepMode ? L10n.T("每句停下") : L10n.T("关"))
                : (_stepMode ? L10n.T("待字幕就绪") : L10n.T("需先有字幕"));
            var stepTile = MakeModeTile("arrow-down-circle", L10n.T("逐句模式"), stepDetail, _stepMode, () =>
            {
                _activeListenFlyout = null;
                _listenCardOpen = false;
                listenFlyout.Hide();
                ToggleStepModeFromUi(sentences.Length > 0);
            });
            ToolTipService.SetToolTip(stepTile, L10n.T("逐句模式：每句播完自动停下，按 ↑/↓ 切换上下句，按 H 记原声划线"));
            Grid.SetColumn(stepTile, 0);
            tilesGrid.Children.Add(stepTile);

            var blindTile = MakeModeTile("eye-slash", L10n.T("盲听"), _blindListen ? L10n.T("已隐藏正文") : L10n.T("隐藏正文"), _blindListen, () =>
            {
                _activeListenFlyout = null;
                _listenCardOpen = false;
                listenFlyout.Hide();
                _blindListen = !_blindListen;
                _peekedTurnIndices.Clear();
                _mediaHost?.SetBlindBlur(_blindListen);
                if (_podcastListenOnly || _readerSentences.Length == 0)
                    _shelf.RefreshCurrentSubPage();
                else
                    RefreshPlayButtonsInPlace();
            });
            Grid.SetColumn(blindTile, 1);
            tilesGrid.Children.Add(blindTile);

            if (OfflineVoiceControls.ShadowingFeatureEnabled && sentences.Length > 0)
            {
                tilesGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                tilesGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                tilesGrid.RowSpacing = 6;
                var shadowTile = MakeModeTile("waveform", L10n.T("跟读"), L10n.T("专注练句"), _shadowingOpen, () =>
                {
                    _activeListenFlyout = null;
                    _listenCardOpen = false;
                    listenFlyout.Hide();
                    OpenShadowing(issue, sentences);
                });
                Grid.SetRow(shadowTile, 1);
                Grid.SetColumn(shadowTile, 0);
                Grid.SetColumnSpan(shadowTile, 2);
                tilesGrid.Children.Add(shadowTile);
            }

            mainStack.Children.Add(tilesGrid);
            cardContentHost.Content = mainStack;
        }

        void RenderListenCardHighlightSubpage()
        {
            var subStack = new StackPanel { Spacing = 10 };
            var navGrid = new Grid();
            var backSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            backSp.Children.Add(YYIcons.Make("chevron-left", 11, ThemeHelper.Brush(p.T2)));
            backSp.Children.Add(new TextBlock { Text = L10n.T("播客"), FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) });
            var backBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Left,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(2, 4, 6, 4),
                UseSystemFocusVisuals = false,
                Content = backSp,
            };
            backBtn.Click += (_, _) => RenderListenCardMain();
            navGrid.Children.Add(backBtn);
            navGrid.Children.Add(new TextBlock
            {
                Text = L10n.T("朗读高亮"),
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            });
            subStack.Children.Add(navGrid);

            var hlPanel = ColorRulesDialog.BuildReadHighlightSettingsPanel(
                _library,
                dark,
                onChanged: () =>
                {
                    App.CurrentApp.BroadcastReaderSettingsChanged();
                    ApplyReadHighlightAcrossTurnsInPlace();
                },
                compact: true);
            subStack.Children.Add(hlPanel);
            cardContentHost.Content = subStack;
        }

        listenFlyout.Opening += (_, _) =>
        {
            _activeListenFlyout = listenFlyout;
            _listenCardOpen = true;
            RenderListenCardMain();
            RebuildFollowStripInPlace();
        };
        listenFlyout.Closed += (_, _) =>
        {
            if (ReferenceEquals(_activeListenFlyout, listenFlyout))
            {
                _activeListenFlyout = null;
                _listenCardOpen = false;
                RebuildFollowStripInPlace();
            }
        };

        string slimVolIssueId = issue.Id;
        var slimVolumeBtn = new Button
        {
            Height = 28,
            MinHeight = 28,
            MinWidth = 28,
            Padding = new Thickness(7, 0, 7, 0),
            CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Flyout = BookVolumeControlBuilder.CreateFlyout(
                getTheme: () => (_readerDarkTheme, _library.Prefs.Tint),
                getState: () => GetIssueVolumeState(slimVolIssueId),
                setFollowSystem: follow => SetIssueFollowSystemVolume(slimVolIssueId, follow),
                setVolume: vol => SetIssueVolume(slimVolIssueId, vol),
                toggleMute: () => ToggleIssueMute(slimVolIssueId)),
        };
        ToolTipService.SetToolTip(slimVolumeBtn, L10n.T("单集独立音量 (0%–150%)"));
        BookVolumeControlBuilder.UpdateToolbarButton(
            slimVolumeBtn,
            GetIssueVolumeState(issue.Id),
            dark,
            _library.Prefs.Tint,
            ThemeHelper.Brush(p.T2));
        rightTools.Children.Add(slimVolumeBtn);

        var listenCardBtn = new Button
        {
            Height = 28,
            MinHeight = 28,
            Padding = new Thickness(9, 0, 9, 0),
            CornerRadius = new CornerRadius(9),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            UseSystemFocusVisuals = false,
            Content = triggerSp,
            Flyout = listenFlyout,
        };
        ToolTipService.SetToolTip(listenCardBtn, L10n.T("播客：速度、音量、朗读高亮、逐句模式、盲听"));
        rightTools.Children.Add(listenCardBtn);

        Button? shadowBtnRef = null;
        if (OfflineVoiceControls.ShadowingFeatureEnabled && sentences.Length > 0)
        {
            var shadowBtn = new Button
            {
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(9, 0, 9, 0),
                CornerRadius = new CornerRadius(13),
                UseSystemFocusVisuals = false,
            };
            StyleSlimShadowButton(shadowBtn, _shadowingOpen, p, tint);
            ToolTipService.SetToolTip(shadowBtn, L10n.T("跟读当前句，离线评估准确度与语速"));
            shadowBtn.Click += (_, _) =>
            {
                if (_shadowingOpen)
                {
                    CloseShadowing();
                }
                else
                {
                    OpenShadowing(issue, sentences);
                }
            };
            shadowBtnRef = shadowBtn;
            rightTools.Children.Add(shadowBtn);
        }

        var interBtn = new Button
        {
            Height = 26,
            MinHeight = 26,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(13),
            UseSystemFocusVisuals = false,
        };
        StyleSlimInterruptButton(interBtn, _interruptOpen, p, tint);
        ToolTipService.SetToolTip(interBtn, L10n.T("压低节目声，语音或打字插话提问 (I)"));
        interBtn.Click += (_, _) =>
        {
            if (_interruptOpen) CloseInterrupt(resumeAudio: true);
            else BeginInterrupt(issue);
        };
        rightTools.Children.Add(interBtn);

        Grid.SetColumn(rightTools, 2);
        row.Children.Add(rightTools);

        // Detached floating `?` step-guide orb placed 10px outside the player bar to the right (1:1 Book Reader)
        bool guideActive = _stepMode && sentences.Length > 0 && !_listenCardOpen && (!_library.Prefs.PodcastStepGuideSeen || _stepGuideOpen);
        var stepGuideBtn = new Button
        {
            Content = "?",
            Width = 38,
            Height = 38,
            MinWidth = 38,
            MinHeight = 38,
            Padding = new Thickness(0),
            FontSize = 13,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(guideActive ? tint.Accent : p.T2),
            Background = ThemeHelper.Brush(guideActive ? tint.Soft : p.Card),
            BorderBrush = ThemeHelper.Brush(guideActive ? tint.Edge : p.Line),
            BorderThickness = new Thickness(0.5),
            CornerRadius = new CornerRadius(19),
            UseSystemFocusVisuals = false,
            Visibility = _stepMode && sentences.Length > 0 ? Visibility.Visible : Visibility.Collapsed,
        };
        ToolTipService.SetToolTip(stepGuideBtn, L10n.T("逐句朗读"));
        stepGuideBtn.Click += (_, _) =>
        {
            bool currentlyShown = _stepMode && !_listenCardOpen && (!_library.Prefs.PodcastStepGuideSeen || _stepGuideOpen);
            if (currentlyShown)
            {
                _stepGuideOpen = false;
                if (!_library.Prefs.PodcastStepGuideSeen)
                {
                    _library.Prefs.PodcastStepGuideSeen = true;
                    _library.SavePrefs();
                }
            }
            else
            {
                if (!_library.Prefs.PodcastStepGuideSeen)
                {
                    _library.Prefs.PodcastStepGuideSeen = true;
                    _library.SavePrefs();
                }
                _stepGuideOpen = true;
            }
            RebuildFollowStripInPlace();
        };
        _slimStepGuideBtn = stepGuideBtn;

        _slimPlayIconHost = playIconHost;
        _slimCenterGrid = centerGrid;
        _slimClockTb = clockTb;
        _slimChapterBtnLabel = chapterLbl;
        _redrawSlimScrubber = RenderSegmentedScrubber;
        _slimClipBtnContent = null;
        _slimInterruptBtn = interBtn;
        _slimShadowBtn = shadowBtnRef;
        _slimVolumeBtn = slimVolumeBtn;

        var playerCard = new Border
        {
            Width = 676,
            MaxWidth = 710,
            Height = 44,
            CornerRadius = new CornerRadius(12),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = row,
        };

        var dockRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        dockRow.Children.Add(playerCard);
        dockRow.Children.Add(stepGuideBtn);

        return new Border
        {
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            HorizontalAlignment = HorizontalAlignment.Center,
            Child = dockRow,
        };
    }

    private static void PopulateTopClipButtonContent(StackPanel sp, bool flashed, YYPalette p, YYTintColors tint)
    {
        sp.Children.Clear();
        if (flashed)
        {
            sp.Children.Add(YYIcons.Make("checkmark", 10, ThemeHelper.Brush(tint.Accent)));
            sp.Children.Add(new TextBlock { Text = L10n.T("已记原声"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(tint.Accent), VerticalAlignment = VerticalAlignment.Center });
        }
        else
        {
            sp.Children.Add(YYIcons.Make("bookmark", 11, ThemeHelper.Brush(tint.Accent), filled: true));
            sp.Children.Add(new TextBlock { Text = L10n.T("原声划线"), FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
        }
    }

    private static void PopulateSlimClipButtonContent(StackPanel sp, bool flashed, bool dark, YYPalette p, YYTintColors tint)
    {
        sp.Children.Clear();
        if (flashed)
        {
            sp.Children.Add(YYIcons.Make("checkmark", 9.5, ThemeHelper.Brush(tint.Accent)));
            sp.Children.Add(new TextBlock { Text = L10n.T("已记原声"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(tint.Accent), VerticalAlignment = VerticalAlignment.Center });
        }
        else
        {
            sp.Children.Add(new TextBlock { Text = L10n.T("划线"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
            sp.Children.Add(YYChrome.MakeKeycap("H", dark));
        }
    }

    private static void StyleSlimShadowButton(Button btn, bool active, YYPalette p, YYTintColors tint)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(YYIcons.Make("waveform", 10.5, ThemeHelper.Brush(active ? tint.Accent : p.T2)));
        sp.Children.Add(new TextBlock
        {
            Text = active ? L10n.T("跟读中") : L10n.T("跟读"),
            FontSize = 11,
            FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = ThemeHelper.Brush(active ? tint.Accent : p.T1),
        });
        btn.Content = sp;
        btn.Background = ThemeHelper.Brush(active ? tint.Soft : p.Card);
        btn.BorderBrush = ThemeHelper.Brush(active ? tint.Edge : p.Line);
        btn.BorderThickness = new Thickness(active ? 0.75 : 0.5);
    }

    private static void StyleSlimInterruptButton(Button btn, bool active, YYPalette p, YYTintColors tint)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        sp.Children.Add(YYIcons.Make("mic", 10.5, ThemeHelper.Brush(active ? tint.Accent : p.T2)));
        sp.Children.Add(new TextBlock
        {
            Text = active ? L10n.T("插话中") : L10n.T("插话"),
            FontSize = 11,
            FontWeight = active ? FontWeights.SemiBold : FontWeights.Medium,
            Foreground = ThemeHelper.Brush(active ? tint.Accent : p.T1),
        });
        btn.Content = sp;
        btn.Background = ThemeHelper.Brush(active ? tint.Soft : p.Card);
        btn.BorderBrush = ThemeHelper.Brush(active ? tint.Edge : p.Line);
        btn.BorderThickness = new Thickness(active ? 0.75 : 0.5);
    }

    // ---------- Lightweight Transcript Word Rendering (ZERO Button-per-word!) ----------

    private static Dictionary<string, string> ParseCoachNoteTerms(string? coachNote)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (string.IsNullOrWhiteSpace(coachNote)) return map;
        char[] segSeps = ['\n', '\r', '；', ';', '|', '·'];
        char[] kvSeps = ['：', ':', '—'];
        foreach (var rawSeg in coachNote.Split(segSeps, StringSplitOptions.RemoveEmptyEntries))
        {
            string seg = rawSeg.Trim();
            if (seg.StartsWith("💡", StringComparison.Ordinal)) seg = seg[2..];
            seg = seg.TrimStart('•', '*', '-', ' ');
            int sepIdx = seg.IndexOfAny(kvSeps);
            if (sepIdx <= 0 || sepIdx >= seg.Length - 1) continue;
            string term = seg[..sepIdx].Trim(' ', '"', '\'', '“', '”', '「', '」', '*', '`');
            string gloss = seg[(sepIdx + 1)..].Trim();
            if (term.Length is >= 2 and <= 36 && !string.IsNullOrEmpty(gloss))
            {
                map[term] = gloss;
            }
        }
        return map;
    }

    private FrameworkElement BuildCoachNoteLine(
        string coachNote,
        Dictionary<string, string> coachTerms,
        string contextText,
        string issueId,
        double turnT0,
        YYPalette p,
        YYTintColors tint)
    {
        var tb = new TextBlock
        {
            FontSize = 11.5,
            LineHeight = 19,
            Foreground = ThemeHelper.Brush(tint.Accent),
            TextWrapping = TextWrapping.Wrap,
        };
        if (coachTerms.Count == 0)
        {
            tb.Text = $"💡 {coachNote}";
            return tb;
        }

        tb.Inlines.Add(new Run { Text = "💡 " });
        int idx = 0;
        foreach (var kv in coachTerms)
        {
            if (idx > 0) tb.Inlines.Add(new Run { Text = "  ·  " });
            string term = kv.Key;
            string gloss = kv.Value;
            var link = new Hyperlink
            {
                UnderlineStyle = UnderlineStyle.Single,
                Foreground = ThemeHelper.Brush(tint.Accent),
                FontWeight = FontWeights.SemiBold,
            };
            link.Inlines.Add(new Run { Text = term });
            link.Click += (_, _) => ShowVocabPopover(tb, term, gloss, contextText, issueId, turnT0, p, tint);
            tb.Inlines.Add(link);
            tb.Inlines.Add(new Run { Text = $"：{gloss}" });
            idx++;
        }
        return tb;
    }

    /// <summary>
    /// Renders an entire turn sentence inside a SINGLE <see cref="TextBlock"/>:
    /// plain contiguous <see cref="Run"/>s for normal words and lightweight <see cref="Hyperlink"/>s
    /// ONLY on saved vocabulary / coach terms. Zero <see cref="InlineUIContainer"/> or <see cref="Button"/> allocations!
    /// </summary>
    private static readonly char[] TrimPunctChars = [',', '.', ';', ':', '!', '?', '"', '\'', '“', '”', '(', ')', '[', ']', '—', '…', '，', '。', '、', '！', '？'];

    private static string FormatRateLabel(double r)
    {
        if (Math.Abs(r - Math.Round(r)) < 0.001) return $"{(int)Math.Round(r)}×";
        if (Math.Abs(r * 10 - Math.Round(r * 10)) < 0.001) return $"{r:0.0}×";
        return $"{r:0.00}×";
    }

    private TextBlock BuildRichPodcastText(
        string text,
        FontFamily font,
        HashSet<string> vocabWords,
        Dictionary<string, string>? coachTerms,
        string issueId,
        double turnT0,
        YYPalette p,
        YYTintColors tint)
    {
        var tb = new TextBlock
        {
            FontFamily = font,
            FontSize = 16,
            LineHeight = 26,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        };
        PopulatePlainPodcastInlines(tb, text, vocabWords, coachTerms, issueId, turnT0, p, tint);
        return tb;
    }

    private void PopulatePlainPodcastInlines(
        TextBlock tb,
        string text,
        HashSet<string> vocabWords,
        Dictionary<string, string>? coachTerms,
        string issueId,
        double turnT0,
        YYPalette p,
        YYTintColors tint)
    {
        tb.Inlines.Clear();
        bool hasLatin = text.Any(c => c < 128 && char.IsLetter(c));
        bool hasCoachInText = coachTerms is { Count: > 0 } && coachTerms.Keys.Any(k => text.Contains(k, StringComparison.OrdinalIgnoreCase));
        if ((!hasLatin || (vocabWords.Count == 0 && (coachTerms is null || coachTerms.Count == 0))) && !hasCoachInText)
        {
            tb.Text = text;
            return;
        }

        if (!hasLatin && coachTerms is { Count: > 0 })
        {
            int pos = 0;
            while (pos < text.Length)
            {
                int bestIdx = -1;
                string? bestTerm = null;
                foreach (var k in coachTerms.Keys)
                {
                    int found = text.IndexOf(k, pos, StringComparison.OrdinalIgnoreCase);
                    if (found >= 0 && (bestIdx < 0 || found < bestIdx || (found == bestIdx && k.Length > (bestTerm?.Length ?? 0))))
                    {
                        bestIdx = found;
                        bestTerm = k;
                    }
                }
                if (bestIdx < 0 || bestTerm is null)
                {
                    tb.Inlines.Add(new Run { Text = text[pos..] });
                    break;
                }
                if (bestIdx > pos)
                {
                    tb.Inlines.Add(new Run { Text = text[pos..bestIdx] });
                }
                string surface = text.Substring(bestIdx, bestTerm.Length);
                string hint = coachTerms[bestTerm];
                string w = bestTerm;
                string sentenceCtx = text;
                var link = new Hyperlink
                {
                    UnderlineStyle = UnderlineStyle.Single,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                };
                link.Inlines.Add(new Run { Text = surface });
                link.Click += (_, _) =>
                {
                    _lastInlineLinkClickUtc = DateTime.UtcNow;
                    ShowVocabPopover(tb, w, hint, sentenceCtx, issueId, turnT0, p, tint);
                };
                tb.Inlines.Add(link);
                pos = bestIdx + bestTerm.Length;
            }
            return;
        }

        // Latin sentence: coalesce plain tokens into contiguous StringBuilder runs, only creating Hyperlink on vocab/coach words
        var parts = text.Split(' ');
        var plainBuf = new System.Text.StringBuilder();
        bool anySpecial = false;

        void FlushPlain()
        {
            if (plainBuf.Length > 0)
            {
                tb.Inlines.Add(new Run { Text = plainBuf.ToString() });
                plainBuf.Clear();
            }
        }

        for (int i = 0; i < parts.Length; i++)
        {
            if (i > 0) plainBuf.Append(' ');
            string rawToken = parts[i];
            if (string.IsNullOrEmpty(rawToken)) continue;

            int start = 0;
            while (start < rawToken.Length && Array.IndexOf(TrimPunctChars, rawToken[start]) >= 0) start++;
            int end = rawToken.Length;
            while (end > start && Array.IndexOf(TrimPunctChars, rawToken[end - 1]) >= 0) end--;

            string clean = start < end ? rawToken[start..end] : "";
            bool isVocab = !string.IsNullOrEmpty(clean) && vocabWords.Contains(clean);
            string? coachHint = null;
            bool isCoach = !string.IsNullOrEmpty(clean) && coachTerms is not null && coachTerms.TryGetValue(clean, out coachHint);

            if (isVocab || isCoach)
            {
                anySpecial = true;
                if (start > 0) plainBuf.Append(rawToken.AsSpan(0, start));
                FlushPlain();

                string w = clean;
                string? hint = coachHint;
                string sentenceCtx = text;
                var link = new Hyperlink
                {
                    UnderlineStyle = UnderlineStyle.Single,
                    Foreground = ThemeHelper.Brush(tint.Accent),
                };
                link.Inlines.Add(new Run { Text = clean });
                link.Click += (_, _) =>
                {
                    _lastInlineLinkClickUtc = DateTime.UtcNow;
                    ShowVocabPopover(tb, w, hint, sentenceCtx, issueId, turnT0, p, tint);
                };
                tb.Inlines.Add(link);

                if (end < rawToken.Length) plainBuf.Append(rawToken.AsSpan(end));
            }
            else
            {
                plainBuf.Append(rawToken);
            }
        }

        if (!anySpecial)
        {
            tb.Text = text;
            return;
        }
        FlushPlain();
    }

    private static string[] ExtractLookupCandidateWords(string text)
    {
        char[] seps = [' ', ',', '.', ';', ':', '!', '?', '"', '\'', '“', '”', '(', ')', '[', ']', '—', '…', '\t', '\r', '\n'];
        return text
            .Split(seps, StringSplitOptions.RemoveEmptyEntries)
            .Where(w => w.Length >= 4 && w.All(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-'))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .Take(8)
            .ToArray();
    }

    private static bool IsInsideInteractiveChild(DependencyObject? src, DependencyObject stopAt)
    {
        var cur = src;
        while (cur is not null && !ReferenceEquals(cur, stopAt))
        {
            if (cur is ButtonBase) return true;
            try { cur = VisualTreeHelper.GetParent(cur); }
            catch { break; }
        }
        return false;
    }

    private async void ShowVocabPopover(
        FrameworkElement anchor,
        string word,
        string? coachHint,
        string context,
        string issueId,
        double turnT0,
        YYPalette p,
        YYTintColors tint)
    {
        // Clicking the exact same word whose popover just light-dismissed on pointer-down toggles it off.
        if (_lastClosedVocab is { } prev
            && ReferenceEquals(prev.Anchor, anchor)
            && string.Equals(prev.Word, word, StringComparison.OrdinalIgnoreCase)
            && (DateTime.UtcNow - _lastClosedVocabUtc).TotalMilliseconds < 250)
        {
            _lastClosedVocab = null;
            return;
        }
        int version = ++_vocabLookupVersion;
        if (_activeVocabFlyout is { } openFlyout)
        {
            _activeVocabFlyout = null;
            try { openFlyout.Hide(); } catch { }
        }
        var (hit, savedWords) = await Task.Run(() =>
        {
            try { return (_library.LookUpWordRich(word), _library.GetWords()); }
            catch { return ((WordLookupResult?)null, (IReadOnlyList<VocabWord>)Array.Empty<VocabWord>()); }
        });
        if (_disposed || version != _vocabLookupVersion || !anchor.IsLoaded) return;

        string headword = hit?.Headword ?? word.ToLowerInvariant();
        bool alreadySaved = savedWords.Any(x => x.Word.Equals(headword, StringComparison.OrdinalIgnoreCase) && !x.Known);

        string? combinedMeaning = hit?.Summary;
        if (!string.IsNullOrWhiteSpace(coachHint))
        {
            combinedMeaning = string.IsNullOrWhiteSpace(combinedMeaning)
                ? coachHint
                : $"{coachHint}\n{combinedMeaning}";
        }

        var pop = new StackPanel { Width = 280, Spacing = 7 };
        var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        top.Children.Add(new TextBlock { Text = headword, FontFamily = new FontFamily("Georgia"), FontSize = 16, FontWeight = FontWeights.Bold, Foreground = ThemeHelper.Brush(p.T1) });
        if (!string.IsNullOrWhiteSpace(hit?.Phonetic))
            top.Children.Add(new TextBlock { Text = $"/{hit.Phonetic}/", FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 1) });
        pop.Children.Add(top);

        pop.Children.Add(new TextBlock
        {
            Text = !string.IsNullOrWhiteSpace(combinedMeaning) ? combinedMeaning : L10n.T("词典中未查到该词，仍可加入生词本稍后复习。"),
            FontSize = 12,
            LineHeight = 18,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 5,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var pronBtn = MakePaperPill(L10n.T("▶ 读一遍"), accent: false, p, tint);
        pronBtn.Height = 24;
        pronBtn.FontSize = 11;
        pronBtn.Click += async (_, _) =>
        {
            bool wordIsEn = headword.Any(c => c < 128 && char.IsLetter(c));
            _isPreviewingInterruptAnswer = true;
            try
            {
                await AudioPlayer.SpeakForeignWordAsync(_library, headword, wordIsEn ? "en" : "zh-CN");
            }
            finally
            {
                _isPreviewingInterruptAnswer = false;
                if (_playing)
                    App.CurrentApp.ClaimAudioPlayback(_shelf, CreateShelfPauseCallback());
            }
        };

        var flyout = new Flyout
        {
            Content = pop,
            OverlayInputPassThroughElement = _transcriptScroll,
        };
        flyout.Closed += (_, _) =>
        {
            if (ReferenceEquals(_activeVocabFlyout, flyout))
                _activeVocabFlyout = null;
            _lastClosedVocab = (anchor, word);
            _lastClosedVocabUtc = DateTime.UtcNow;
        };
        var saveBtn = MakePaperPill(alreadySaved ? L10n.T("✓ 已加入生词本") : L10n.T("加入生词本"), accent: !alreadySaved, p, tint);
        saveBtn.Height = 24;
        saveBtn.FontSize = 11;
        saveBtn.Click += (_, _) =>
        {
            try
            {
                if (alreadySaved)
                {
                    _library.Core.DeleteWord(headword);
                    alreadySaved = false;
                    saveBtn.Content = L10n.T("加入生词本");
                    _shelf.ShowToast(L10n.T("已从生词本移除"), canUndo: false);
                }
                else
                {
                    string podcastBookKey = "podcast:" + issueId;
                    uint sentSec = (uint)Math.Max(0, (int)Math.Round(turnT0));
                    _library.Core.AddWord(headword, hit?.Phonetic, combinedMeaning, podcastBookKey, 0, sentSec, context);
                    _library.Core.SetWordKnown(headword, false);
                    alreadySaved = true;
                    saveBtn.Content = L10n.T("✓ 已加入生词本");
                    _shelf.ShowToast(L10n.T("已加入生词本 · 下期生词伴听自动融入"), canUndo: false);
                }
            }
            catch { }
        };
        actions.Children.Add(pronBtn);
        actions.Children.Add(saveBtn);
        pop.Children.Add(actions);

        _activeVocabFlyout = flyout;
        flyout.ShowAt(anchor);
    }

    // ---------- In-Place Turn & Scrubber Visual Updates (ZERO Scroll-Reset!) ----------

    private readonly record struct PodcastHighlightColors(
        ReadHighlightStyle Style,
        Color Fg,
        Color Bg,
        bool HasCustomColor);

    private PodcastHighlightColors ResolvePodcastReadHighlight(bool dark)
    {
        var rs = _library.GetReaderSettings();
        var style = rs.ReadHighlight ?? ReadHighlightStyle.Text;
        string? spec = rs.ReadHighlightColor;
        bool hasCustom = !string.IsNullOrWhiteSpace(spec);
        Color fg = ColorRulesDialog.ResolveReadHighlightDot(spec, style, dark);
        Color bg;
        if (!hasCustom && style is ReadHighlightStyle.Fill or ReadHighlightStyle.Sweep or ReadHighlightStyle.Focus)
        {
            bg = dark
                ? Color.FromArgb(62, 233, 210, 140)
                : Color.FromArgb(148, 239, 227, 184);
        }
        else
        {
            bg = Color.FromArgb(dark ? (byte)64 : (byte)48, fg.R, fg.G, fg.B);
        }
        return new PodcastHighlightColors(style, fg, bg, hasCustom);
    }

    private void SetReadHighlightStyle(ReadHighlightStyle style)
    {
        var cur = _library.GetReaderSettings();
        if ((cur.ReadHighlight ?? ReadHighlightStyle.Text) == style) return;
        _library.SaveReaderSettings(cur with { ReadHighlight = style });
        App.CurrentApp.BroadcastReaderSettingsChanged();
        ApplyReadHighlightAcrossTurnsInPlace();
        _shelf.RefreshCurrentSubPage();
    }

    private void ApplyReadHighlightAcrossTurnsInPlace()
    {
        var hl = ResolvePodcastReadHighlight(_readerDarkTheme);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
        foreach (var (idx, vm) in _turnVisualByIndex)
        {
            bool active = idx == _readerTurnIdx;
            bool peeked = _peekedTurnIndices.Contains(idx);
            vm.Card.Background = ComputeTurnBackground(active, vm.IsClipped, _readerDarkTheme, tint, hl);
            vm.BodyPanel.Opacity = (_blindListen && !active && !peeked)
                ? 0.14
                : (hl.Style == ReadHighlightStyle.Focus && !active ? 0.36 : 1.0);
        }
        if (_turnVisualByIndex.TryGetValue(_readerTurnIdx, out var curVm))
        {
            curVm.LastActiveWordIndex = -2;
            double pos = _playing && _usingExternalMedia
                ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                : curVm.Sentence.T0;
            UpdateActiveWordHighlightInPlace(_readerTurnIdx, pos);
        }
    }

    private static (Color Bg, Color Fg) ResolveMineralSpeakerPillColors(int slot, bool dark) => (Math.Abs(slot) % 4) switch
    {
        0 => dark ? (Color.FromArgb(38, 136, 198, 220), Color.FromArgb(255, 147, 201, 220))
                  : (Color.FromArgb(28, 62, 110, 128), Color.FromArgb(255, 59, 107, 125)),
        1 => dark ? (Color.FromArgb(38, 127, 208, 181), Color.FromArgb(255, 130, 206, 181))
                  : (Color.FromArgb(28, 36, 104, 88), Color.FromArgb(255, 36, 104, 88)),
        2 => dark ? (Color.FromArgb(38, 184, 172, 232), Color.FromArgb(255, 184, 172, 232))
                  : (Color.FromArgb(28, 102, 91, 150), Color.FromArgb(255, 102, 91, 150)),
        _ => dark ? (Color.FromArgb(38, 226, 146, 152), Color.FromArgb(255, 230, 163, 168))
                  : (Color.FromArgb(28, 157, 90, 95), Color.FromArgb(255, 157, 90, 95)),
    };

    private static Brush ComputeTurnBackground(
        bool active,
        bool isClipped,
        bool dark,
        YYTintColors tint,
        PodcastHighlightColors? hl = null)
    {
        if (active)
        {
            if (hl is PodcastHighlightColors h && h.Style is ReadHighlightStyle.Fill or ReadHighlightStyle.Sweep or ReadHighlightStyle.Focus)
            {
                byte alpha = h.Style == ReadHighlightStyle.Fill
                    ? (dark ? (byte)56 : (byte)112)
                    : (dark ? (byte)40 : (byte)76);
                return ThemeHelper.Brush(Color.FromArgb(alpha, h.Bg.R, h.Bg.G, h.Bg.B));
            }
            var halo = dark ? Color.FromArgb(28, 127, 208, 181) : Color.FromArgb(19, 36, 104, 88);
            return ThemeHelper.Brush(halo);
        }
        if (isClipped) return ThemeHelper.Brush(Color.FromArgb(dark ? (byte)32 : (byte)42, 245, 206, 98));
        return new SolidColorBrush(Colors.Transparent);
    }

    private void SetActiveTurnInPlace(int newIdx, bool bringIntoView)
    {
        int oldIdx = _readerTurnIdx;
        _readerTurnIdx = newIdx;
        if (_playingIssueId == OpenIssueId)
            _playingTurnIdx = newIdx;
        UpdateActiveTurnVisualsInPlace(oldIdx, newIdx, bringIntoView);
    }

    private void UpdateActiveTurnVisualsInPlace(int oldIdx, int newIdx, bool bringIntoView)
    {
        var p = ThemeHelper.Palette(_readerDarkTheme);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
        var hl = ResolvePodcastReadHighlight(_readerDarkTheme);

        if (oldIdx != newIdx && _turnVisualByIndex.TryGetValue(oldIdx, out var oldVm))
        {
            oldVm.Card.Background = ComputeTurnBackground(false, oldVm.IsClipped, _readerDarkTheme, tint, hl);
            oldVm.Card.BorderBrush = null;
            oldVm.Card.BorderThickness = new Thickness(0);
            oldVm.TimeTb.Foreground = ThemeHelper.Brush(p.T3);
            oldVm.TimeTb.FontWeight = FontWeights.Normal;
            bool oldPeeked = _peekedTurnIndices.Contains(oldIdx);
            oldVm.BodyPanel.Opacity = (_blindListen && !oldPeeked)
                ? 0.14
                : (hl.Style == ReadHighlightStyle.Focus ? 0.36 : 1.0);
            if (oldVm.PeekButton is not null)
                oldVm.PeekButton.Visibility = _blindListen ? Visibility.Visible : Visibility.Collapsed;
            RestorePlainTurnInlines(oldVm);
        }

        if (_turnVisualByIndex.TryGetValue(newIdx, out var newVm))
        {
            var activeHaloFg = _readerDarkTheme ? Color.FromArgb(255, 127, 208, 181) : Color.FromArgb(255, 36, 104, 88);
            var activeHaloEdge = _readerDarkTheme ? Color.FromArgb(72, 127, 208, 181) : Color.FromArgb(62, 36, 104, 88);
            newVm.Card.Background = ComputeTurnBackground(true, newVm.IsClipped, _readerDarkTheme, tint, hl);
            newVm.Card.BorderBrush = ThemeHelper.Brush(activeHaloEdge);
            newVm.Card.BorderThickness = new Thickness(0.5);
            newVm.TimeTb.Foreground = ThemeHelper.Brush(activeHaloFg);
            newVm.TimeTb.FontWeight = FontWeights.SemiBold;
            newVm.BodyPanel.Opacity = 1.0;
            if (newVm.PeekButton is not null)
                newVm.PeekButton.Visibility = Visibility.Collapsed;

            if (bringIntoView)
            {
                try
                {
                    newVm.Card.StartBringIntoView(new BringIntoViewOptions
                    {
                        AnimationDesired = true,
                        VerticalAlignmentRatio = 0.35,
                    });
                }
                catch
                {
                    try { newVm.Card.StartBringIntoView(); } catch { }
                }
            }
        }
    }

    private static SubtitleWord[] EnsureTurnWords(TurnVisualMeta vm) => vm.Words;

    private static int FindActiveWordIndex(SubtitleWord[] words, double posSec)
    {
        if (words.Length == 0) return -1;
        int active = -1;
        for (int i = 0; i < words.Length; i++)
        {
            if (posSec >= words[i].T0 - 0.03)
                active = i;
            else
                break;
        }
        return active;
    }

    private void RestorePlainTurnInlines(TurnVisualMeta vm)
    {
        if (!vm.HighlightApplied) return;
        vm.HighlightApplied = false;
        vm.LastActiveWordIndex = -1;
        var p = ThemeHelper.Palette(_readerDarkTheme);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
        PopulatePlainPodcastInlines(vm.MainTb, vm.DisplayText, vm.UnknownWords, vm.CoachTerms, _renderedReaderIssue?.Id ?? "", vm.Sentence.T0, p, tint);
    }

    private void UpdateActiveWordHighlightInPlace(int turnIdx, double posSec)
    {
        if (_renderedReaderIssue is not PodcastIssue issue) return;
        SyncPodcastMediaPlayback(turnIdx, posSec, _playing && _playingIssueId == issue.Id);
        if (!_turnVisualByIndex.TryGetValue(turnIdx, out var vm)) return;
        var words = EnsureTurnWords(vm);
        if (words.Length == 0) return;

        int activeIdx = FindActiveWordIndex(words, posSec);
        if (vm.HighlightApplied && activeIdx == vm.LastActiveWordIndex) return;

        vm.LastActiveWordIndex = activeIdx;
        vm.HighlightApplied = true;

        var p = ThemeHelper.Palette(_readerDarkTheme);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
        var hl = ResolvePodcastReadHighlight(_readerDarkTheme);
        var inkBrush = ThemeHelper.Brush(p.T1);
        var spokenBrush = hl.Style switch
        {
            ReadHighlightStyle.Text => ThemeHelper.Brush(hl.Fg),
            ReadHighlightStyle.Fill => ThemeHelper.Brush(hl.HasCustomColor ? hl.Fg : p.T1),
            ReadHighlightStyle.Sweep => ThemeHelper.Brush(hl.Fg),
            ReadHighlightStyle.Focus => ThemeHelper.Brush(hl.HasCustomColor ? hl.Fg : p.T1),
            ReadHighlightStyle.Line => inkBrush,
            _ => ThemeHelper.Brush(hl.Fg),
        };
        var activeBrush = hl.Style == ReadHighlightStyle.Line ? inkBrush : ThemeHelper.Brush(hl.Fg);
        var upcomingBrush = hl.Style is ReadHighlightStyle.Text or ReadHighlightStyle.Line
            ? inkBrush
            : ThemeHelper.Brush(p.T2);
        bool lineMode = hl.Style == ReadHighlightStyle.Line;
        string text = vm.DisplayText;
        var tb = vm.MainTb;
        tb.Inlines.Clear();

        if (words.Length <= 80)
        {
            int cursor = 0;
            for (int i = 0; i < words.Length; i++)
            {
                var w = words[i];
                int start = Math.Clamp((int)w.StartU16, cursor, text.Length);
                int end = Math.Clamp((int)w.EndU16, start, text.Length);
                if (end <= start) continue;

                if (start > cursor)
                {
                    bool gapSpoken = i <= activeIdx;
                    var gapRun = new Run
                    {
                        Text = text[cursor..start],
                        Foreground = gapSpoken ? spokenBrush : upcomingBrush,
                    };
                    if (lineMode && gapSpoken)
                        gapRun.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
                    tb.Inlines.Add(gapRun);
                }

                string slice = text[start..end];
                string clean = slice.Trim(TrimPunctChars);
                bool isVocab = !string.IsNullOrEmpty(clean) && vm.UnknownWords.Contains(clean);
                string? coachHint = null;
                bool isCoach = !string.IsNullOrEmpty(clean) && vm.CoachTerms is not null && vm.CoachTerms.TryGetValue(clean, out coachHint);

                double wordT0 = w.T0;
                int wordTurnIdx = vm.TurnIndex;
                bool isSpoken = i <= activeIdx;
                bool isLead = i == activeIdx;
                bool showUnderline = isVocab || isCoach || (lineMode && isSpoken) || (hl.Style == ReadHighlightStyle.Sweep && isLead);
                var link = new Hyperlink
                {
                    UnderlineStyle = showUnderline ? UnderlineStyle.Single : UnderlineStyle.None,
                    Foreground = isLead ? activeBrush : (isSpoken ? spokenBrush : upcomingBrush),
                };
                var wordWeight = isLead
                    ? (hl.Style == ReadHighlightStyle.Text ? FontWeights.Normal : FontWeights.SemiBold)
                    : (isSpoken && hl.Style == ReadHighlightStyle.Focus ? FontWeights.Medium : FontWeights.Normal);
                link.Inlines.Add(new Run
                {
                    Text = slice,
                    FontWeight = wordWeight,
                });
                link.Click += (_, _) =>
                {
                    _lastInlineLinkClickUtc = DateTime.UtcNow;
                    if (isVocab || isCoach)
                    {
                        ShowVocabPopover(tb, clean, coachHint, text, issue.Id, wordT0, p, tint);
                    }
                    else
                    {
                        JumpToSentenceWord(issue, _readerSentences, wordTurnIdx, wordT0);
                    }
                };
                tb.Inlines.Add(link);
                cursor = end;
            }
            if (cursor < text.Length)
            {
                bool tailSpoken = activeIdx >= words.Length - 1;
                var tailRun = new Run
                {
                    Text = text[cursor..],
                    Foreground = tailSpoken ? spokenBrush : upcomingBrush,
                };
                if (lineMode && tailSpoken)
                    tailRun.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
                tb.Inlines.Add(tailRun);
            }
        }
        else
        {
            int aStart = activeIdx >= 0 ? Math.Clamp((int)words[activeIdx].StartU16, 0, text.Length) : 0;
            int aEnd = activeIdx >= 0 ? Math.Clamp((int)words[activeIdx].EndU16, aStart, text.Length) : 0;
            if (aStart > 0)
            {
                var pre = new Run { Text = text[..aStart], Foreground = spokenBrush };
                if (lineMode) pre.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
                tb.Inlines.Add(pre);
            }
            if (aEnd > aStart)
            {
                var lead = new Run
                {
                    Text = text[aStart..aEnd],
                    Foreground = activeBrush,
                    FontWeight = hl.Style == ReadHighlightStyle.Text ? FontWeights.Normal : FontWeights.SemiBold,
                };
                if (lineMode || hl.Style == ReadHighlightStyle.Sweep)
                    lead.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
                tb.Inlines.Add(lead);
            }
            if (aEnd < text.Length)
                tb.Inlines.Add(new Run { Text = text[aEnd..], Foreground = upcomingBrush });
        }
    }

    private void RebuildFollowStripInPlace()
    {
        bool showStepGuide = !_interruptOpen
            && !_shadowingOpen
            && !_listenCardOpen
            && _renderedReaderIssue is not null
            && _readerSentences.Length > 0
            && _stepMode
            && (!_library.Prefs.PodcastStepGuideSeen || _stepGuideOpen);

        if (_slimStepGuideBtn is not null)
        {
            var sp = ThemeHelper.Palette(_readerDarkTheme);
            var st = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            _slimStepGuideBtn.Visibility = _stepMode && _readerSentences.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            _slimStepGuideBtn.Foreground = ThemeHelper.Brush(showStepGuide ? st.Accent : sp.T2);
            _slimStepGuideBtn.Background = ThemeHelper.Brush(showStepGuide ? st.Soft : sp.Card);
            _slimStepGuideBtn.BorderBrush = ThemeHelper.Brush(showStepGuide ? st.Edge : sp.Line);
        }

        if (_followStripHost is null) return;

        if (!showStepGuide)
        {
            _followStripHost.Visibility = Visibility.Collapsed;
            _followStripHost.Child = null;
            return;
        }

        var p = ThemeHelper.Palette(_readerDarkTheme);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);

        {
            // Unified Book Reader `逐句朗读 · 每句读完自动停下` keycap guide ribbon (1:1 ReaderPaneView.Audio.cs)
            var root = new StackPanel { Spacing = 8 };
            var header = new Grid { ColumnSpacing = 6 };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var badge = new Border
            {
                Width = 22,
                Height = 22,
                CornerRadius = new CornerRadius(6),
                Background = ThemeHelper.Brush(tint.Soft),
                VerticalAlignment = VerticalAlignment.Center,
                Child = YYIcons.Make("arrow-down-circle", 13, ThemeHelper.Brush(tint.Accent)),
            };
            Grid.SetColumn(badge, 0);
            header.Children.Add(badge);

            var titleTb = new TextBlock
            {
                Text = L10n.T("逐句朗读"),
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(titleTb, 1);
            header.Children.Add(titleTb);

            var subTb = new TextBlock
            {
                Text = L10n.T("· 每句读完自动停下"),
                FontSize = 12,
                Foreground = ThemeHelper.Brush(p.T2),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 14, 0),
            };
            Grid.SetColumn(subTb, 2);
            header.Children.Add(subTb);

            var closeBtn = new Button
            {
                Content = YYIcons.Make("xmark", 10.5, ThemeHelper.Brush(p.T2)),
                Width = 24,
                Height = 24,
                MinWidth = 24,
                MinHeight = 24,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(6),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                UseSystemFocusVisuals = false,
            };
            ToolTipService.SetToolTip(closeBtn, L10n.T("关闭提示"));
            closeBtn.Click += (_, _) =>
            {
                _stepGuideOpen = false;
                if (!_library.Prefs.PodcastStepGuideSeen)
                {
                    _library.Prefs.PodcastStepGuideSeen = true;
                    _library.SavePrefs();
                }
                RebuildFollowStripInPlace();
            };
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
                foreach (var k in keys)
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
                            Text = k,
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
            AddKeyPair(["H"], L10n.T("原声划线"));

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

            _followStripHost.Child = new Border
            {
                CornerRadius = new CornerRadius(10),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 10, 12, 11),
                Child = root,
            };
            _followStripHost.Visibility = Visibility.Visible;
        }
    }

    private void ToggleStepModeFromUi(bool hasTranscript)
    {
        bool next = !_stepMode;
        SetStepMode(next);
        if (next && !hasTranscript)
        {
            _shelf.ShowToast(L10n.T("已开启逐句模式 · 字幕生成就绪后自动生效"), canUndo: false);
        }
    }

    private BookVolumeState GetIssueVolumeState(string? issueId) =>
        BookVolumeStore.Load(_library.Prefs, issueId);

    private void ApplyCurrentPodcastVolume()
    {
        string? issueId = _playingIssueId ?? OpenIssueId ?? _renderedDeskIssueId;
        var state = GetIssueVolumeState(issueId);
        double baseVol = _interruptOpen ? 0.063 : 1.0;
        try { _mediaPlayer.Volume = BookVolumeStore.EffectivePlaybackVolume(baseVol, state); }
        catch { }
        if (_playingIssueId is not null && !_usingExternalMedia)
        {
            if (state.FollowSystem) _ttsPlayer.SetFollowSystemVolume(true);
            else _ttsPlayer.SetBookVolume(state.ClampedVolume);
        }
        RefreshVolumeButtonsInPlace();
    }

    private void SetIssueFollowSystemVolume(string issueId, bool follow)
    {
        var cur = GetIssueVolumeState(issueId);
        if (cur.FollowSystem == follow) return;
        BookVolumeStore.Save(_library.Prefs, issueId, new BookVolumeState(follow, cur.ClampedVolume));
        _library.SavePrefs();
        ApplyCurrentPodcastVolume();
    }

    private void SetIssueVolume(string issueId, float volume)
    {
        float clamped = BookVolumeStore.Clamp(volume);
        if (clamped >= BookVolumeStore.MinRestoreVolume) _lastNonZeroVolumes[issueId] = clamped;
        BookVolumeStore.Save(_library.Prefs, issueId, new BookVolumeState(FollowSystem: false, Volume: clamped));
        _library.SavePrefs();
        ApplyCurrentPodcastVolume();
    }

    private void ToggleIssueMute(string issueId)
    {
        var cur = GetIssueVolumeState(issueId);
        float last = _lastNonZeroVolumes.TryGetValue(issueId, out float saved) ? saved : BookVolumeStore.DefaultRestoreVolume;
        var (next, remembered) = BookVolumeStore.ToggleMute(cur, last);
        _lastNonZeroVolumes[issueId] = remembered;
        BookVolumeStore.Save(_library.Prefs, issueId, next);
        _library.SavePrefs();
        ApplyCurrentPodcastVolume();
    }

    private void RefreshVolumeButtonsInPlace()
    {
        if (_slimVolumeBtn is not null && _renderedReaderIssue is not null)
        {
            var p = ThemeHelper.Palette(_readerDarkTheme);
            BookVolumeControlBuilder.UpdateToolbarButton(
                _slimVolumeBtn,
                GetIssueVolumeState(_renderedReaderIssue.Id),
                _readerDarkTheme,
                _library.Prefs.Tint,
                ThemeHelper.Brush(p.T2));
        }
        if (_deskVolumeBtn is not null && _renderedDeskIssueId is not null)
        {
            bool deskDark = ThemeHelper.IsDark((_shelf.Content as FrameworkElement)?.ActualTheme ?? ElementTheme.Light);
            var dp = ThemeHelper.Palette(deskDark);
            BookVolumeControlBuilder.UpdateToolbarButton(
                _deskVolumeBtn,
                GetIssueVolumeState(_renderedDeskIssueId),
                deskDark,
                _library.Prefs.Tint,
                ThemeHelper.Brush(dp.T2));
        }
    }

    private void SetStepMode(bool on)
    {
        _stepMode = on;
        _library.Prefs.PodcastStepBySentence = on;
        _library.SavePrefs();
        if (on)
        {
            int curIdx = _playingIssueId == OpenIssueId && _playingSentences.Length > 0
                ? Math.Clamp(_playingTurnIdx, 0, _playingSentences.Length - 1)
                : Math.Clamp(_readerTurnIdx, 0, Math.Max(0, _readerSentences.Length - 1));
            if (curIdx >= 0 && curIdx < _readerSentences.Length)
            {
                _readerTurnIdx = curIdx;
                if (_playingIssueId == OpenIssueId) _playingTurnIdx = curIdx;
                _followSentenceId = _readerSentences[curIdx].Id;
            }
            else
            {
                _followSentenceId = null;
            }
        }
        else
        {
            _stepGuideOpen = false;
            _followSentenceId = null;
            if (_sentencePlayState == SentencePlayState.PausedAtEnd)
                _sentencePlayState = SentencePlayState.PausedMid;
        }
        RebuildFollowStripInPlace();
        _shelf.RefreshCurrentSubPage();
    }

    /// <summary>Unified sentence-level control matching Book Reader (<c>AudioPlayer.cs</c>) via core <c>PlaybackControlAction</c>.</summary>
    private void HandleStepControl(PodcastIssue issue, MagazineSentence[] sentences, StepControlInput input)
    {
        var curState = _playingIssueId == issue.Id ? _sentencePlayState : SentencePlayState.Stopped;
        if (curState == SentencePlayState.Stopped)
        {
            if (input == StepControlInput.Next)
            {
                StepSentenceFollow(issue, sentences, +1, play: _stepMode);
                return;
            }
            if (input is StepControlInput.Previous or StepControlInput.MediaPrevious)
            {
                StepSentenceFollow(issue, sentences, -1, play: _stepMode);
                return;
            }
        }
        var action = YuyueCoreMethods.PlaybackControlAction(curState, _stepMode, input, false);
        switch (action)
        {
            case StepControlAction.NoOp:
            case StepControlAction.MarkHeard:
                break;
            case StepControlAction.PauseMid:
                StopPlayback(asEndOfSentence: false);
                RefreshPlayButtonsInPlace();
                break;
            case StepControlAction.ResumeMid:
                if (_playingIssueId == issue.Id && sentences.Length > 0)
                {
                    int idx = Math.Clamp(_playingTurnIdx, 0, sentences.Length - 1);
                    double resumeSec = _lastPausedMediaSec > 0
                        ? Math.Clamp(_lastPausedMediaSec, sentences[idx].T0, Math.Max(sentences[idx].T0, sentences[idx].T1 - 0.1))
                        : sentences[idx].T0;
                    PlayIssueAtTurn(issue, sentences, idx, exactSeekSec: resumeSec);
                }
                else
                {
                    PlayIssueAtTurn(issue, sentences, _readerTurnIdx);
                }
                RefreshPlayButtonsInPlace();
                break;
            case StepControlAction.StartFromScreen:
                PlayIssueAtTurn(issue, sentences, _readerTurnIdx);
                RefreshPlayButtonsInPlace();
                break;
            case StepControlAction.ReplayCurrent:
                ReplayCurrentSentence(issue, sentences);
                break;
            case StepControlAction.FinishCurrent:
                FinishCurrentSentence(issue, sentences);
                break;
            case StepControlAction.NextAndPlay:
                StepSentenceFollow(issue, sentences, +1, play: true);
                break;
            case StepControlAction.NextStayPaused:
                StepSentenceFollow(issue, sentences, +1, play: false);
                break;
            case StepControlAction.PreviousAndPlay:
                StepSentenceFollow(issue, sentences, -1, play: true);
                break;
            case StepControlAction.PreviousStayPaused:
                StepSentenceFollow(issue, sentences, -1, play: false);
                break;
        }
    }

    private void FinishCurrentSentence(PodcastIssue issue, MagazineSentence[] sentences)
    {
        if (sentences.Length == 0)
        {
            StopPlayback(asEndOfSentence: false);
            RefreshPlayButtonsInPlace();
            return;
        }
        int idx = Math.Clamp(_playingIssueId == issue.Id ? _playingTurnIdx : _readerTurnIdx, 0, sentences.Length - 1);
        var sent = sentences[idx];
        _playingIssueId = issue.Id;
        _playingTurnIdx = idx;
        _readerTurnIdx = idx;
        _followSentenceId = _stepMode ? sent.Id : null;
        StopPlayback(asEndOfSentence: true);
        if (_loadedMediaSrc is not null && _mediaOpened)
        {
            try { _mediaPlayer.PlaybackSession.Position = TimeSpan.FromSeconds(sent.T1); } catch { }
        }
        try { _library.Core.PodcastSavePlayback(issue.Id, sent.T1, null); } catch { }
        if (OpenIssueId == issue.Id)
        {
            UpdateActiveWordHighlightInPlace(idx, sent.T1);
            UpdateLiveProgressInPlace(sent.T1);
            RefreshPlayButtonsInPlace();
            RebuildFollowStripInPlace();
        }
    }

    private void ReplayCurrentSentence(PodcastIssue issue, MagazineSentence[] sentences)
    {
        if (sentences.Length == 0)
        {
            StepPlayback(issue, sentences, forward: false, deltaSec: 15);
            return;
        }
        int idx = Math.Clamp(_playingIssueId == issue.Id ? _playingTurnIdx : _readerTurnIdx, 0, sentences.Length - 1);
        int prevIdx = _readerTurnIdx;
        _readerTurnIdx = idx;
        _followSentenceId = _stepMode ? sentences[idx].Id : null;
        PlayIssueAtTurn(issue, sentences, idx, exactSeekSec: sentences[idx].T0);
        if (OpenIssueId == issue.Id)
        {
            UpdateActiveTurnVisualsInPlace(prevIdx, idx, bringIntoView: true);
            UpdateActiveWordHighlightInPlace(idx, sentences[idx].T0);
            UpdateLiveProgressInPlace(sentences[idx].T0);
            RefreshPlayButtonsInPlace();
            RebuildFollowStripInPlace();
        }
    }

    private void StepSentenceFollow(PodcastIssue issue, MagazineSentence[] sentences, int delta, bool play = true)
    {
        if (sentences.Length == 0)
        {
            StepPlayback(issue, sentences, forward: delta > 0, deltaSec: 15);
            return;
        }
        int baseIdx = _playingIssueId == issue.Id ? _playingTurnIdx : _readerTurnIdx;
        int next = baseIdx + delta;
        while (next >= 0 && next < sentences.Length && !string.IsNullOrEmpty(sentences[next].SkipReason))
            next += delta > 0 ? 1 : -1;
        if (next < 0 || next >= sentences.Length) return;

        int prevIdx = _readerTurnIdx;
        _readerTurnIdx = next;
        _followSentenceId = _stepMode ? sentences[next].Id : null;
        if (play)
        {
            PlayIssueAtTurn(issue, sentences, next, exactSeekSec: sentences[next].T0);
        }
        else
        {
            _playingIssueId = issue.Id;
            _playingTurnIdx = next;
            _sentencePlayState = SentencePlayState.PausedMid;
            _lastPausedMediaSec = sentences[next].T0;
            try { _library.Core.PodcastSavePlayback(issue.Id, sentences[next].T0, null); } catch { }
            if (_loadedMediaSrc is not null && _mediaOpened)
            {
                try { _mediaPlayer.PlaybackSession.Position = TimeSpan.FromSeconds(sentences[next].T0); } catch { }
            }
        }
        if (OpenIssueId == issue.Id)
        {
            UpdateActiveTurnVisualsInPlace(prevIdx, next, bringIntoView: true);
            UpdateActiveWordHighlightInPlace(next, sentences[next].T0);
            UpdateLiveProgressInPlace(sentences[next].T0);
            RefreshPlayButtonsInPlace();
            RebuildFollowStripInPlace();
        }
    }

    private void JumpToSentenceWord(PodcastIssue issue, MagazineSentence[] sentences, int idx, double exactSec)
    {
        if (idx < 0 || idx >= sentences.Length) return;
        int prevIdx = _readerTurnIdx;
        _readerTurnIdx = idx;
        _followSentenceId = _stepMode ? sentences[idx].Id : null;

        if (_playing && _usingExternalMedia && _playingIssueId == issue.Id)
        {
            _playingTurnIdx = idx;
            _sentencePlayState = SentencePlayState.Playing;
            SeekExternalMedia(exactSec);
        }
        else
        {
            PlayIssueAtTurn(issue, sentences, idx, exactSeekSec: exactSec);
        }

        if (OpenIssueId == issue.Id)
        {
            UpdateActiveTurnVisualsInPlace(prevIdx, idx, bringIntoView: false);
            UpdateActiveWordHighlightInPlace(idx, exactSec);
            UpdateLiveProgressInPlace(exactSec);
            RefreshPlayButtonsInPlace();
            RebuildFollowStripInPlace();
        }
    }

    private void OnTtsWordTick(object? sender, object e)
    {
        if (_disposed || !_playing || _usingExternalMedia || _playingIssueId is null)
        {
            _ttsWordTimer.Stop();
            return;
        }
        if (OpenIssueId != _playingIssueId || _playingTurnIdx < 0 || _playingTurnIdx >= _playingSentences.Length)
            return;
        var s = _playingSentences[_playingTurnIdx];
        double elapsed = (DateTime.UtcNow - _ttsTurnStartUtc).TotalSeconds * _rate;
        double estPos = Math.Min(s.T1, _ttsTurnBaseSec + Math.Max(0, elapsed));
        UpdateActiveWordHighlightInPlace(_readerTurnIdx, estPos);
    }

    private void RefreshPlayButtonsInPlace()
    {
        bool dark = ThemeHelper.IsDark((_shelf.Content as FrameworkElement)?.ActualTheme ?? ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);

        if (_slimPlayIconHost is not null && _renderedReaderIssue is not null)
        {
            bool playingReader = _playing && _playingIssueId == _renderedReaderIssue.Id;
            _slimPlayIconHost.Content = YYIcons.Make(playingReader ? "pause" : "play", 10, ThemeHelper.Brush(p.Card), filled: true);
        }

        if (_deskPlayIconHost is not null && _renderedDeskIssueId is not null)
        {
            bool playingDesk = _playing && _playingIssueId == _renderedDeskIssueId;
            _deskPlayIconHost.Content = YYIcons.Make(playingDesk ? "pause" : "play", 10.5, ThemeHelper.Brush(p.Card), filled: true);
        }
    }

    private void UpdateLiveProgressInPlace(double posSec)
    {
        if (OpenIssueId is string openId && _playingIssueId == openId)
        {
            _slimClockTb?.SetValue(TextBlock.TextProperty, FormatClock(posSec));
            _redrawSlimScrubber?.Invoke(posSec);
            return;
        }

        if (OpenIssueId is null && _renderedDeskIssueId is not null && _playingIssueId == _renderedDeskIssueId)
        {
            _redrawDeskScrubber?.Invoke(posSec);
            if (_playingSentences.Length > 0)
            {
                int idx = Math.Max(0, Array.FindLastIndex(_playingSentences, s => posSec >= s.T0));
                var s = _playingSentences[Math.Clamp(idx, 0, _playingSentences.Length - 1)];
                if (_deskSpeakerTb is not null && !string.IsNullOrWhiteSpace(s.Speaker))
                    _deskSpeakerTb.Text = s.Speaker;
                if (_deskExcerptTb is not null)
                    _deskExcerptTb.Text = _track == PodcastTrack.Dub && !string.IsNullOrWhiteSpace(s.TextTrans) ? s.TextTrans! : s.TextOrig;
            }
        }
    }

    // ---------- Dual-Voice Studio Playback & Media Tracking ----------

    private void SwitchTrack(string issueId, PodcastIssue? issue, PodcastTrack nextTr)
    {
        if (_track == nextTr) return;
        PodcastTrack prevTr = _track;

        double? preserveSec = null;
        if (_playingIssueId == issueId && issue is not null)
        {
            if (_usingExternalMedia)
            {
                try { preserveSec = _mediaPlayer.PlaybackSession.Position.TotalSeconds; } catch { }
            }
            else if (_playingTurnIdx >= 0 && _playingTurnIdx < _playingSentences.Length)
            {
                preserveSec = _playingSentences[_playingTurnIdx].T0;
            }
        }

        _track = nextTr;
        try { _library.Core.PodcastSetViewMode(issueId, PodcastEdition.Full, nextTr); } catch { }

        if (_playing && _playingIssueId == issueId && issue is not null)
        {
            var sents = _playingSentences.Length > 0 ? _playingSentences : LoadOrSynthesizeTranscript(issue);
            bool hasAudioStream = _library.Podcasts.IsAudioDownloaded(issue)
                || !string.IsNullOrEmpty(issue.AudioUrl);
            bool prevUsedStream = prevTr != PodcastTrack.Dub && hasAudioStream;
            bool nextUsesStream = nextTr != PodcastTrack.Dub && hasAudioStream;

            if (prevUsedStream && nextUsesStream && _usingExternalMedia)
            {
                // Keep real human audio stream playing seamlessly without recreating MediaSource!
            }
            else
            {
                PlayIssueAtTurn(issue, sents, _playingTurnIdx, exactSeekSec: preserveSec);
            }
        }

        _shelf.ShowToast(L10n.T($"同句无缝切换：{TrackLabel(nextTr, issue)}"), canUndo: false);
        _shelf.RefreshCurrentSubPage();
    }

    private void SetPlaybackRate(double nextRate)
    {
        _rate = Math.Clamp(nextRate, 0.8, 3.0);
        _library.Prefs.PodcastRate = _rate;
        _library.SavePrefs();
        _ttsPlayer.SetRate(_rate);
        try { _mediaPlayer.PlaybackSession.PlaybackRate = _rate; } catch { }
    }

    private void CyclePlaybackRate()
    {
        int rIdx = Array.FindIndex(CycleRates, x => Math.Abs(x - _rate) < 0.04);
        SetPlaybackRate(CycleRates[(rIdx + 1) % CycleRates.Length]);
    }

    private void SeekIssueToSeconds(PodcastIssue issue, MagazineSentence[] sentences, double targetSec)
    {
        double totalDur = Math.Max(1.0, Math.Max(issue.DurationSec, sentences.Length > 0 ? sentences[^1].T1 : 1.0));
        double clamped = Math.Clamp(targetSec, 0, totalDur);
        try { _library.Core.PodcastSavePlayback(issue.Id, clamped, null); } catch { }

        int prevReaderIdx = _readerTurnIdx;
        int newIdx = sentences.Length > 0 ? Math.Max(0, Array.FindLastIndex(sentences, s => clamped >= s.T0)) : 0;

        if (OpenIssueId == issue.Id)
        {
            _readerSentences = sentences;
            _readerTurnIdx = newIdx;
        }
        if (_playingIssueId == issue.Id)
        {
            _playingSentences = sentences;
            _playingTurnIdx = newIdx;
        }

        if (_usingExternalMedia && _playing && _playingIssueId == issue.Id)
        {
            SeekExternalMedia(clamped);
        }
        else if (_playing && _playingIssueId == issue.Id && sentences.Length > 0)
        {
            PlayIssueAtTurn(issue, sentences, newIdx, exactSeekSec: clamped);
        }
        else if (_playingIssueId == issue.Id)
        {
            _lastPausedMediaSec = clamped;
            if (_loadedMediaSrc is not null && _mediaOpened)
            {
                try { _mediaPlayer.PlaybackSession.Position = TimeSpan.FromSeconds(clamped); } catch { }
            }
        }

        if (sentences.Length > 0 && _stepMode)
            _followSentenceId = sentences[Math.Clamp(newIdx, 0, sentences.Length - 1)].Id;

        if (OpenIssueId == issue.Id)
        {
            UpdateActiveTurnVisualsInPlace(prevReaderIdx, _readerTurnIdx, bringIntoView: true);
            UpdateActiveWordHighlightInPlace(_readerTurnIdx, clamped);
            UpdateLiveProgressInPlace(clamped);
            RefreshPlayButtonsInPlace();
            RebuildFollowStripInPlace();
        }
        else
        {
            UpdateLiveProgressInPlace(clamped);
        }
    }

    private void StepPlayback(PodcastIssue issue, MagazineSentence[] sentences, bool forward, double deltaSec = 15)
    {
        if (_usingExternalMedia && _playing && _playingIssueId == issue.Id)
        {
            double cur = _mediaPlayer.PlaybackSession.Position.TotalSeconds;
            SeekIssueToSeconds(issue, sentences, cur + (forward ? deltaSec : -deltaSec));
            return;
        }

        if (sentences.Length == 0)
        {
            double nextPos = Math.Clamp(issue.PositionSec + (forward ? deltaSec : -deltaSec), 0, Math.Max(1.0, issue.DurationSec));
            SeekIssueToSeconds(issue, sentences, nextPos);
            return;
        }

        int baseIdx = _playingIssueId == issue.Id ? _playingTurnIdx : (OpenIssueId == issue.Id ? _readerTurnIdx : 0);
        int prevReaderIdx = _readerTurnIdx;
        int step = forward ? 1 : -1;
        int next = Math.Clamp(baseIdx + step, 0, Math.Max(0, sentences.Length - 1));
        if (OpenIssueId == issue.Id) _readerTurnIdx = next;
        PlayIssueAtTurn(issue, sentences, next);

        if (OpenIssueId == issue.Id)
        {
            UpdateActiveTurnVisualsInPlace(prevReaderIdx, _readerTurnIdx, bringIntoView: true);
            UpdateLiveProgressInPlace(sentences[next].T0);
            RefreshPlayButtonsInPlace();
        }
        else
        {
            _shelf.RefreshCurrentSubPage();
        }
    }

    private Action CreateShelfPauseCallback() => () =>
    {
        if (_disposed || _isPreviewingInterruptAnswer) return;
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || _isPreviewingInterruptAnswer) return;
            StopPlayback();
            if (OpenIssueId is not null) RefreshPlayButtonsInPlace();
            else _shelf.RefreshCurrentSubPage();
        });
    };

    private string? PickHostVoiceId(bool secondHost, bool english)
    {
        string style = _library.Prefs.PodcastStudioVoiceStyle ?? "studio-duo-zh";
        bool useEn = english || style == "studio-duo-en";
        string langPrefix = useEn ? "en" : "zh";

        string? clonedId = null;
        if (style.StartsWith("card:", StringComparison.Ordinal))
            clonedId = style[5..];
        else if (style.StartsWith("cloned:", StringComparison.Ordinal))
            clonedId = "cloned." + style[7..];
        else if (style.StartsWith("cloned.", StringComparison.Ordinal))
            clonedId = style;

        VoiceCard? clonedCard = null;
        if (!string.IsNullOrEmpty(clonedId))
        {
            clonedCard = _library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == clonedId);
            if (!secondHost)
                return clonedCard is not null ? clonedCard.Id : clonedId;
        }

        if (style == "studio-solo-zh") secondHost = false;

        if (string.IsNullOrEmpty(clonedId))
        {
            string firstKey = useEn ? "david" : "linshen";
            string secondKey = useEn ? "clara" : "suwan";
            bool allowFirst = !_library.Prefs.PodcastRememberedVoices.TryGetValue(firstKey, out var fOn) || fOn;
            bool allowSecond = !_library.Prefs.PodcastRememberedVoices.TryGetValue(secondKey, out var sOn) || sOn;
            if (secondHost && !allowSecond && allowFirst) secondHost = false;
            else if (!secondHost && !allowFirst && allowSecond) secondHost = true;
        }

        CharacterGender wantGender = secondHost
            ? (clonedCard?.Gender == CharacterGender.F ? CharacterGender.M : CharacterGender.F)
            : CharacterGender.M;

        if (_library.Kokoro.IsInstalled)
        {
            var spks = _library.Kokoro.GetSpeakers(langPrefix)
                .Where(s => s.Id != clonedId)
                .ToArray();
            if (spks.Length > 0)
            {
                var hostA = spks.FirstOrDefault(s => s.Gender == CharacterGender.M && s.Narrator)
                    ?? spks.FirstOrDefault(s => s.Gender == CharacterGender.M)
                    ?? spks[0];
                if (!secondHost) return hostA.Id;

                var hostB = spks.FirstOrDefault(s => s.Id != hostA.Id && s.Gender == wantGender && s.Narrator)
                    ?? spks.FirstOrDefault(s => s.Id != hostA.Id && s.Gender == wantGender)
                    ?? spks.FirstOrDefault(s => s.Id != hostA.Id)
                    ?? hostA;
                return hostB.Id;
            }
        }

        if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Edge))
        {
            if (useEn)
            {
                return secondHost
                    ? (wantGender == CharacterGender.M ? "cloud.edge.en-US-AndrewMultilingualNeural" : "cloud.edge.en-US-AvaMultilingualNeural")
                    : "cloud.edge.en-US-AndrewMultilingualNeural";
            }
            return secondHost
                ? (wantGender == CharacterGender.M ? "cloud.edge.zh-CN-YunxiNeural" : "cloud.edge.zh-CN-XiaoxiaoNeural")
                : "cloud.edge.zh-CN-YunxiNeural";
        }

        var sysVoices = AudioPlayer.GetSystemVoicesForLanguage(useEn ? "en-US" : "zh-CN");
        if (sysVoices.Count > 0)
        {
            var wantSysGender = wantGender == CharacterGender.F
                ? Windows.Media.SpeechSynthesis.VoiceGender.Female
                : Windows.Media.SpeechSynthesis.VoiceGender.Male;
            var hostA = sysVoices.FirstOrDefault(v => v.Gender == Windows.Media.SpeechSynthesis.VoiceGender.Male) ?? sysVoices[0];
            if (!secondHost) return "sys:" + hostA.Id;

            var hostB = sysVoices.FirstOrDefault(v => v.Id != hostA.Id && v.Gender == wantSysGender)
                ?? sysVoices.FirstOrDefault(v => v.Id != hostA.Id)
                ?? hostA;
            return "sys:" + hostB.Id;
        }

        return _library.Prefs.GetVoiceForLanguage(useEn ? "en-US" : "zh-Hans");
    }

    private void PushPodcastCaption(PodcastIssue issue, MagazineSentence[] sentences, int idx, double posSec, bool playing)
    {
        if (_disposed) return;
        var cap = DesktopCaptionService.Shared;
        cap.OnMarkHeard = () =>
        {
            if (!_disposed && _playingIssueId is string pid)
                _ = ClipCurrentTurnAsync(pid);
        };
        cap.OnTogglePlayPause = () => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            if (_playing) StopPlayback();
            else if (_playingIssueId is string pid && _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == pid) is { } cur)
                PlayIssueAtTurn(cur, _playingSentences, _playingTurnIdx);
            if (OpenIssueId == issue.Id) RefreshPlayButtonsInPlace();
        });
        cap.OnSkipPrevious = () => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed && _playingIssueId is string pid && _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == pid) is { } cur)
                StepPlayback(cur, _playingSentences, forward: false);
        });
        cap.OnSkipNext = () => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (!_disposed && _playingIssueId is string pid && _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == pid) is { } cur)
                StepPlayback(cur, _playingSentences, forward: true);
        });
        cap.OnSetRate = r => _shelf.DispatcherQueue.TryEnqueue(() => { if (!_disposed) SetPlaybackRate(r); });
        cap.OnJumpToSource = () => _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            App.CurrentApp?.ActivateActiveAudioSurface();
            if (OpenIssueId != issue.Id) _shelf.OpenPodcastInline(issue.Id);
        });

        double effRate = Math.Max(0.5, _rate);
        if (sentences.Length > 0 && idx >= 0 && idx < sentences.Length)
        {
            var s = sentences[idx];
            string prevTxt = idx > 0 ? sentences[idx - 1].TextOrig : "";
            string nextTxt = idx + 1 < sentences.Length ? sentences[idx + 1].TextOrig : "";
            double rawSpanSec = Math.Max(0.6, s.T1 - s.T0);
            double durWallMs = Math.Max(600.0, rawSpanSec * 1000.0 / effRate);
            double elWallMs = Math.Clamp((posSec - s.T0) * 1000.0 / effRate, 0.0, durWallMs);
            cap.UpdatePlayback(
                new CaptionLiveLine(
                    Source: CaptionSourceKind.Podcast,
                    BookId: issue.Id,
                    BookTitle: issue.Title,
                    ChapterTitle: issue.ShowTitle,
                    Text: s.TextOrig,
                    PrevText: prevTxt,
                    NextText: nextTxt,
                    Translation: s.TextTrans ?? "",
                    Speaker: s.Speaker ?? "",
                    TimeLabel: FormatClock(posSec),
                    SeqLabel: $"{idx + 1:00} / {sentences.Length:00}",
                    LineIndex: idx,
                    Author: issue.ShowTitle,
                    CoverPath: null),
                durationMs: durWallMs,
                elapsedMs: elWallMs,
                playing: playing,
                rate: _rate);
        }
        else
        {
            double durWallMs = Math.Max(1000.0, Math.Max(1.0, issue.DurationSec) * 1000.0 / effRate);
            double elWallMs = Math.Clamp(posSec * 1000.0 / effRate, 0.0, durWallMs);
            cap.UpdatePlayback(
                new CaptionLiveLine(
                    Source: CaptionSourceKind.Podcast,
                    BookId: issue.Id,
                    BookTitle: issue.Title,
                    ChapterTitle: issue.ShowTitle,
                    Text: issue.Title,
                    TimeLabel: FormatClock(posSec),
                    Author: issue.ShowTitle,
                    CoverPath: null),
                durationMs: durWallMs,
                elapsedMs: elWallMs,
                playing: playing,
                rate: _rate);
        }
    }

    private void PlayIssueAtTurn(PodcastIssue issue, MagazineSentence[] sentences, int idx, double? exactSeekSec = null, bool fromAutoAdvance = false)
    {
        StopDrawerAudioPreviews();
        bool wasPlaying = _playing;
        string? prevIssueId = _playingIssueId;
        bool wasExternalMedia = _usingExternalMedia;

        App.CurrentApp.ClaimAudioPlayback(_shelf, CreateShelfPauseCallback());

        _playing = true;
        _sentencePlayState = SentencePlayState.Playing;
        _playingIssueId = issue.Id;
        _playingSentences = sentences;
        _playingTurnIdx = sentences.Length > 0 ? Math.Clamp(idx, 0, sentences.Length - 1) : 0;
        _followSentenceId = _stepMode && sentences.Length > 0 ? sentences[_playingTurnIdx].Id : null;
        if (OpenIssueId == issue.Id)
        {
            _readerSentences = sentences;
            _readerTurnIdx = _playingTurnIdx;
        }
        SyncEqTimer();
        RebuildFollowStripInPlace();

        bool isNewPlayStart = !fromAutoAdvance && (!wasPlaying || prevIssueId != issue.Id);
        if (isNewPlayStart)
            _library.Analytics.TrackAudioFeatureUsed("podcast_play");

        _library.SystemIntegration.SetAudioPlaying(_shelf, true, issue.Title, () =>
            _shelf.DispatcherQueue.TryEnqueue(() =>
            {
                if (_disposed) return;
                if (_playing) StopPlayback();
                else PlayIssueAtTurn(issue, _playingSentences, _playingTurnIdx);
                if (OpenIssueId == issue.Id) RefreshPlayButtonsInPlace();
                else _shelf.RefreshCurrentSubPage();
            }));
        App.CurrentApp?.ClearActiveMiniPlayerSource(null);
        UpdateSmtcState(issue, playing: true);

        string? cachedLocalPath = _library.Podcasts.GetDownloadedAudioPath(issue);
        bool hasAudioStream = !string.IsNullOrEmpty(cachedLocalPath)
            || !string.IsNullOrEmpty(issue.AudioUrl);
        // 1:1 PodcastHub.swift:203-206: Coach ("双语助教") keeps playing the real human podcast audio stream!
        // Only PodcastTrack.Dub ("原声线中文") switches to synthesized translated narration.
        bool wantsTranslatedDub = _track == PodcastTrack.Dub && sentences.Any(s => !string.IsNullOrWhiteSpace(s.TextTrans));

        if (hasAudioStream && !wantsTranslatedDub)
        {
            try
            {
                _ttsPlayer.Stop();
                string src = !string.IsNullOrEmpty(cachedLocalPath)
                    ? cachedLocalPath
                    : issue.AudioUrl!;
                double seekSec = exactSeekSec is double es && es >= 0
                    ? es
                    : (_playingTurnIdx < sentences.Length ? Math.Max(0, sentences[_playingTurnIdx].T0) : Math.Max(0, issue.PositionSec));
                bool sameSource = string.Equals(_loadedMediaSrc, src, StringComparison.Ordinal) && _mediaPlayer.Source is not null;
                if (!sameSource)
                {
                    _loadedMediaSrc = src;
                    _mediaOpened = false;
                    _pendingInitialSeekSec = seekSec > 0.01 ? seekSec : null;
                    _seekPending = seekSec > 0.01;
                    _seekGuardTargetSec = seekSec;
                    _seekGuardUntilUtc = DateTime.UtcNow.AddMilliseconds(2500);
                    _mediaPlayer.Source = MediaSource.CreateFromUri(new Uri(src));
                }
                else if (_mediaOpened)
                {
                    _pendingInitialSeekSec = null;
                    SeekExternalMedia(seekSec);
                }
                else
                {
                    _pendingInitialSeekSec = seekSec > 0.01 ? seekSec : null;
                    _seekPending = seekSec > 0.01;
                    _seekGuardTargetSec = seekSec;
                    _seekGuardUntilUtc = DateTime.UtcNow.AddMilliseconds(2500);
                }
                _mediaPlayer.Volume = BookVolumeStore.EffectivePlaybackVolume(_interruptOpen ? 0.063 : 1.0, GetIssueVolumeState(issue.Id));
                _mediaPlayer.PlaybackSession.PlaybackRate = _rate;
                _mediaPlayer.Play();
                _usingExternalMedia = true;
                _ttsWordTimer.Stop();
                _mediaPosTimer.Start();
                UpdateLiveProgressInPlace(seekSec);
                if (OpenIssueId == issue.Id)
                    UpdateActiveWordHighlightInPlace(_readerTurnIdx, seekSec);
                PushPodcastCaption(issue, sentences, _playingTurnIdx, seekSec, playing: true);
                return;
            }
            catch { }
        }

        _usingExternalMedia = false;
        _mediaPosTimer.Stop();
        try { _mediaPlayer.Pause(); } catch { }

        if (_playingTurnIdx >= 0 && _playingTurnIdx < sentences.Length)
        {
            var s = sentences[_playingTurnIdx];
            bool secondHost = IsSecondStudioSpeaker(sentences, _playingTurnIdx);
            bool isEn = (issue.Language ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase) && _track != PodcastTrack.Dub;
            string targetLang = isEn ? "en-US" : "zh-Hans";

            string? hostVid = PickHostVoiceId(secondHost, isEn);
            _ttsPlayer.SetBookContext(issue.Id, targetLang);
            _ttsPlayer.SetVoice(hostVid);
            _ttsPlayer.SetRate(_rate);
            if (!fromAutoAdvance && (isNewPlayStart || wasExternalMedia))
                _library.Analytics.TrackTtsStarted(_ttsPlayer.ActiveTtsEngineKey, "podcast");

            string text = _track == PodcastTrack.Dub && !string.IsNullOrWhiteSpace(s.TextTrans)
                ? s.TextTrans!
                : s.TextOrig;
            try { _library.Core.PodcastSavePlayback(issue.Id, s.T0, issue.DurationSec); } catch { }
            _ttsTurnStartUtc = DateTime.UtcNow;
            _ttsTurnBaseSec = s.T0;
            _ttsWordTimer.Start();
            UpdateLiveProgressInPlace(s.T0);
            if (OpenIssueId == issue.Id)
                UpdateActiveWordHighlightInPlace(_readerTurnIdx, s.T0);
            PushPodcastCaption(issue, sentences, _playingTurnIdx, s.T0, playing: true);
            _ = _ttsPlayer.SpeakSentenceAsync(text, issue.Title, issue.ShowTitle, issue.Id, targetLang);
        }
    }

    /// <summary>
    /// Advances Studio TTS turn-by-turn IN-PLACE without calling <c>_shelf.RefreshCurrentSubPage()</c>!
    /// </summary>
    private void OnStudioTurnFinished()
    {
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed || !_playing || _usingExternalMedia || _playingIssueId is null) return;
            var issue = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == _playingIssueId);
            if (issue is null) { StopPlayback(); return; }

            var outcome = YuyueCoreMethods.PlaybackAfterSentenceEnd(_stepMode, false, false, false);
            if (outcome is StepEndOutcome.PauseAtDone or StepEndOutcome.SleepAtDone or StepEndOutcome.SleepAtLoop or StepEndOutcome.SleepAtNext)
            {
                StopPlayback(asEndOfSentence: true);
                if (OpenIssueId == issue.Id)
                {
                    if (_playingTurnIdx >= 0 && _playingTurnIdx < _playingSentences.Length)
                        UpdateActiveWordHighlightInPlace(_readerTurnIdx, _playingSentences[_playingTurnIdx].T1);
                    RefreshPlayButtonsInPlace();
                    RebuildFollowStripInPlace();
                }
                return;
            }

            int prevIdx = _playingTurnIdx;
            int next = _playingTurnIdx + 1;
            while (next < _playingSentences.Length && !string.IsNullOrEmpty(_playingSentences[next].SkipReason))
                next++;

            if (next < _playingSentences.Length)
            {
                _playingTurnIdx = next;
                PlayIssueAtTurn(issue, _playingSentences, next, fromAutoAdvance: true);
                if (OpenIssueId == issue.Id)
                {
                    _readerTurnIdx = next;
                    UpdateActiveTurnVisualsInPlace(prevIdx, next, bringIntoView: true);
                    UpdateActiveWordHighlightInPlace(next, _playingSentences[next].T0);
                    UpdateLiveProgressInPlace(_playingSentences[next].T0);
                }
                else
                {
                    UpdateLiveProgressInPlace(_playingSentences[next].T0);
                }
            }
            else
            {
                StopPlayback();
                DesktopCaptionService.Shared.EndPlayback(CaptionSourceKind.Podcast);
                _sentencePlayState = SentencePlayState.Stopped;
                try { _library.Core.PodcastSavePlayback(issue.Id, issue.DurationSec, issue.DurationSec); } catch { }
                if (OpenIssueId == issue.Id)
                {
                    UpdateLiveProgressInPlace(issue.DurationSec);
                    RefreshPlayButtonsInPlace();
                }
                else
                {
                    _shelf.RefreshCurrentSubPage();
                }
            }
        });
    }

    /// <summary>
    /// Updates active turn highlight, word-by-word follow highlight, scroll-into-view, and scrubber clock IN-PLACE on external media ticks —
    /// NEVER calls <c>_shelf.RefreshCurrentSubPage()</c>!
    /// </summary>
    internal static bool ShouldHoldExternalSeekGuard(
        bool mediaOpened,
        bool seekPending,
        double? guardTargetSec,
        double currentPosSec,
        DateTime nowUtc,
        DateTime guardUntilUtc)
    {
        if (!mediaOpened) return true;
        if (guardTargetSec is not double guardSec) return false;
        if (nowUtc >= guardUntilUtc) return false;
        return seekPending || Math.Abs(currentPosSec - guardSec) > 1.2;
    }

    private void SeekExternalMedia(double targetSec)
    {
        double clamped = Math.Max(0, targetSec);
        _seekPending = true;
        _seekGuardTargetSec = clamped;
        _seekGuardUntilUtc = DateTime.UtcNow.AddMilliseconds(2500);
        try { _mediaPlayer.PlaybackSession.Position = TimeSpan.FromSeconds(clamped); }
        catch { _seekPending = false; }
    }

    private void OnMediaPosTick(object? sender, object e)
    {
        if (_disposed || !_playing || !_usingExternalMedia || _playingIssueId is null) return;
        double pos = _mediaOpened ? _mediaPlayer.PlaybackSession.Position.TotalSeconds : 0;
        var nowUtc = DateTime.UtcNow;
        if (ShouldHoldExternalSeekGuard(_mediaOpened, _seekPending, _seekGuardTargetSec, pos, nowUtc, _seekGuardUntilUtc))
        {
            // Async MediaPlayer open/seek is still settling; do not misfire end-of-sentence stop or snap back.
            return;
        }
        _seekPending = false;
        _seekGuardTargetSec = null;

        if ((nowUtc - _lastSavedPosUtc).TotalSeconds >= 3.0)
        {
            _lastSavedPosUtc = nowUtc;
            try { _library.Core.PodcastSavePlayback(_playingIssueId, pos, null); } catch { }
        }

        UpdateLiveProgressInPlace(pos);

        if (_playingSentences.Length > 0)
        {
            if (_stepMode)
            {
                int targetIdx = _followSentenceId is not null
                    ? Array.FindIndex(_playingSentences, s => s.Id == _followSentenceId)
                    : -1;
                if (targetIdx < 0) targetIdx = Math.Clamp(_playingTurnIdx, 0, _playingSentences.Length - 1);
                _playingTurnIdx = targetIdx;
                if (OpenIssueId == _playingIssueId) _readerTurnIdx = targetIdx;
                var target = _playingSentences[targetIdx];
                double endBoundary = Math.Max(target.T0 + 0.25, target.T1 - 0.04);
                if (pos >= endBoundary)
                {
                    var outcome = YuyueCoreMethods.PlaybackAfterSentenceEnd(_stepMode, false, false, false);
                    if (outcome is StepEndOutcome.PauseAtDone or StepEndOutcome.SleepAtDone or StepEndOutcome.SleepAtLoop or StepEndOutcome.SleepAtNext)
                    {
                        StopPlayback(asEndOfSentence: true);
                        if (OpenIssueId == _playingIssueId)
                        {
                            UpdateActiveWordHighlightInPlace(targetIdx, target.T1);
                            UpdateLiveProgressInPlace(target.T1);
                            RefreshPlayButtonsInPlace();
                            RebuildFollowStripInPlace();
                        }
                        return;
                    }
                }
                // In step mode, stay locked onto `target` even if MP3/AAC keyframe seeking lands slightly before `target.T0`.
                if (OpenIssueId == _playingIssueId)
                {
                    UpdateActiveWordHighlightInPlace(targetIdx, Math.Clamp(pos, target.T0, target.T1));
                }
                return;
            }

            int idx = Array.FindLastIndex(_playingSentences, s => pos >= s.T0);
            if (idx >= 0 && idx != _playingTurnIdx)
            {
                int prevIdx = _playingTurnIdx;
                _playingTurnIdx = idx;
                _followSentenceId = null;
                if (OpenIssueId == _playingIssueId)
                {
                    _readerTurnIdx = idx;
                    UpdateActiveTurnVisualsInPlace(prevIdx, idx, bringIntoView: true);
                }
                if (_library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == _playingIssueId) is { } liveIss)
                    PushPodcastCaption(liveIss, _playingSentences, idx, pos, playing: true);
            }
            else if (_playingTurnIdx >= 0 && _playingTurnIdx < _playingSentences.Length)
            {
                var curS = _playingSentences[_playingTurnIdx];
                double effRate = Math.Max(0.5, _rate);
                double durWallMs = Math.Max(600.0, Math.Max(0.6, curS.T1 - curS.T0) * 1000.0 / effRate);
                double elWallMs = Math.Clamp((pos - curS.T0) * 1000.0 / effRate, 0.0, durWallMs);
                DesktopCaptionService.Shared.SyncProgress(CaptionSourceKind.Podcast, durWallMs, elWallMs, playing: true, rate: _rate);
            }
            if (OpenIssueId == _playingIssueId)
            {
                UpdateActiveWordHighlightInPlace(_readerTurnIdx, pos);
            }
        }
    }

    private void StopPlayback(bool asEndOfSentence = false)
    {
        if (_usingExternalMedia && _playingIssueId is string pid)
        {
            try
            {
                double pos = _mediaOpened
                    ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                    : (_pendingInitialSeekSec ?? _lastPausedMediaSec);
                _lastPausedMediaSec = asEndOfSentence ? 0 : pos;
                _lastSavedPosUtc = DateTime.UtcNow;
                _library.Core.PodcastSavePlayback(pid, pos, null);
            }
            catch { }
        }
        else if (asEndOfSentence)
        {
            _lastPausedMediaSec = 0;
        }
        _seekPending = false;
        _seekGuardTargetSec = null;
        _playing = false;
        _sentencePlayState = asEndOfSentence ? SentencePlayState.PausedAtEnd : SentencePlayState.PausedMid;
        _usingExternalMedia = false;
        _mediaPosTimer.Stop();
        _ttsWordTimer.Stop();
        SyncEqTimer();
        _ttsPlayer.Stop();
        try { _mediaPlayer.Pause(); } catch { }
        if (OpenIssueId is not null && _renderedReaderIssue is not null)
        {
            double curPos = _readerSentences.ElementAtOrDefault(_readerTurnIdx)?.T0 ?? _renderedReaderIssue.PositionSec;
            SyncPodcastMediaPlayback(_readerTurnIdx, curPos, playing: false);
        }
        _library.SystemIntegration.SetAudioPlaying(_shelf, false);
        DesktopCaptionService.Shared.SetPlaying(false, CaptionSourceKind.Podcast);
        UpdateSmtcState(null, playing: false);
    }

    // ---------- 原声划线 & 非模态底部悬浮「插话」卡 (PodcastReaderView.swift:1672-1881) ----------

    private async Task ClipCurrentTurnAsync(string issueId, bool promptThought = false)
    {
        var issue = _library.Podcasts.GetIssues().FirstOrDefault(i => i.Id == issueId);
        if (issue is null) return;

        bool isPlayingTarget = _playingIssueId == issueId;
        bool isReaderTarget = OpenIssueId == issueId && _renderedReaderIssue?.Id == issueId;
        var sents = isPlayingTarget && _playingSentences.Length > 0
            ? _playingSentences
            : (isReaderTarget && _readerSentences.Length > 0 ? _readerSentences : LoadOrSynthesizeTranscript(issue));
        int targetTurnIdx = isPlayingTarget ? _playingTurnIdx : (isReaderTarget ? _readerTurnIdx : 0);

        double curSec = isPlayingTarget && _usingExternalMedia
            ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
            : (sents.ElementAtOrDefault(targetTurnIdx)?.T0 ?? issue.PositionSec);

        var win = YuyueCoreMethods.ResolveClipWindow(sents, curSec, Math.Max(10.0, issue.DurationSec));
        string quote = !string.IsNullOrWhiteSpace(win.QuoteText)
            ? win.QuoteText
            : (sents.ElementAtOrDefault(targetTurnIdx)?.TextOrig ?? $"原声片段 {FormatClock(win.T0)} – {FormatClock(win.T1)}");

        try
        {
            var existingClips = _library.Core.PodcastClips(issueId);
            if (existingClips.Any(c => MediaReaderHTMLBuilder.IsDuplicatePodcastClip(c.T0, c.T1, c.QuoteText, win.T0, win.T1, quote)))
            {
                _shelf.ShowToast(L10n.T("该原声片段已在「原声书摘」中"), canUndo: false);
                return;
            }
        }
        catch { }

        bool clipSecondHost = IsSecondStudioSpeaker(sents, targetTurnIdx, win.Speaker);
        bool clipIsEn = (issue.Language ?? "").StartsWith("en", StringComparison.OrdinalIgnoreCase);
        string? clipVoiceId = PickHostVoiceId(clipSecondHost, clipIsEn);

        string? audioRelPath = await _library.Podcasts.SliceLocalAudioClipAsync(issue, win.T0, win.T1, default, quote, clipVoiceId);
        if (_disposed) return;
        try
        {
            var saved = _library.Core.PodcastAddClip(issueId, win.T0, win.T1, win.Speaker, quote, null, audioRelPath);
            if (!_drawerOpen) _hasNewClipDot = true;

            int clippedIdx = sents.Length > 0
                ? Math.Max(0, Array.FindLastIndex(sents, s => win.T0 >= s.T0 - 0.1))
                : targetTurnIdx;

            // Update turn badge & BOTH top and bottom clip button flash in-place without resetting scroll!
            if (OpenIssueId == issueId && _turnVisualByIndex.TryGetValue(clippedIdx, out var vm))
            {
                vm.IsClipped = true;
                if (vm.ClippedBadge is not null) vm.ClippedBadge.Visibility = Visibility.Visible;
                var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
                vm.Card.Background = ComputeTurnBackground(_readerTurnIdx == vm.TurnIndex, true, _readerDarkTheme, tint, ResolvePodcastReadHighlight(_readerDarkTheme));
            }

            if (_slimClipBtnContent is not null || _topClipBtnContent is not null)
            {
                _clipFlashActive = true;
                var p = ThemeHelper.Palette(_readerDarkTheme);
                var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
                if (_slimClipBtnContent is not null)
                    PopulateSlimClipButtonContent(_slimClipBtnContent, true, _readerDarkTheme, p, tint);
                if (_topClipBtnContent is not null)
                    PopulateTopClipButtonContent(_topClipBtnContent, true, p, tint);
                _ = ResetClipFlashLaterAsync();
            }

            _shelf.ShowToast(audioRelPath is not null ? L10n.T("已裁切原声音频并收入「原声书摘」") : L10n.T("已记下原声片段，收入「原声书摘」"), canUndo: false);
            if (promptThought)
            {
                OpenDrawer("clips", focusClipId: saved.Id);
            }
            else if (_drawerOpen && _drawerTab == "clips")
            {
                _shelf.RefreshCurrentSubPage();
            }
        }
        catch { }
    }

    private async Task ResetClipFlashLaterAsync()
    {
        await Task.Delay(1500);
        _shelf.DispatcherQueue.TryEnqueue(() =>
        {
            if (_disposed) return;
            _clipFlashActive = false;
            var p = ThemeHelper.Palette(_readerDarkTheme);
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            if (_slimClipBtnContent is not null)
                PopulateSlimClipButtonContent(_slimClipBtnContent, false, _readerDarkTheme, p, tint);
            if (_topClipBtnContent is not null)
                PopulateTopClipButtonContent(_topClipBtnContent, false, p, tint);
        });
    }

    private void BeginInterrupt(PodcastIssue issue)
    {
        _latestInterruptReply = null;
        _interruptQuestion = "";
        _interruptVoiceHint = null;
        _interruptSending = false;
        _interruptListening = false;
        _interruptOpen = true;

        _interruptWasPlayingExternal = _playing && _usingExternalMedia && _playingIssueId == issue.Id;
        _interruptWasPlayingTts = _playing && !_usingExternalMedia && _playingIssueId == issue.Id;
        if (_shadowingOpen) CloseShadowing();
        if (_interruptWasPlayingExternal)
        {
            ApplyCurrentPodcastVolume();
        }
        else if (_interruptWasPlayingTts)
        {
            _ttsPlayer.Pause();
        }

        if (_slimCenterGrid is not null)
        {
            _slimCenterGrid.Opacity = 0.45;
            _slimCenterGrid.IsHitTestVisible = false;
        }

        if (_slimInterruptBtn is not null)
        {
            var p = ThemeHelper.Palette(_readerDarkTheme);
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            StyleSlimInterruptButton(_slimInterruptBtn, true, p, tint);
        }

        if (_interruptCardHost is not null)
        {
            RebuildFloatingInterruptCard(issue);
            _interruptCardHost.Visibility = Visibility.Visible;
            _interruptInputBox?.Focus(FocusState.Programmatic);
        }
        RebuildFollowStripInPlace();
    }

    private void CloseInterrupt(bool resumeAudio)
    {
        AudioPlayer.StopActivePreview();
        try { _interruptMicCts?.Cancel(); _interruptMicCts?.Dispose(); } catch { }
        _interruptMicCts = null;
        try { _interruptOfflineCapture?.Dispose(); } catch { }
        _interruptOfflineCapture = null;
        _interruptListening = false;
        _interruptSending = false;
        _interruptOpen = false;
        _latestInterruptReply = null;
        _interruptQuestion = "";
        _interruptVoiceHint = null;
        _isPreviewingInterruptAnswer = false;

        if (resumeAudio)
        {
            if (_interruptWasPlayingExternal)
            {
                try
                {
                    double cur = _mediaPlayer.PlaybackSession.Position.TotalSeconds;
                    double rewound = Math.Max(0, cur - 3.0);
                    _mediaPlayer.PlaybackSession.Position = TimeSpan.FromSeconds(rewound);
                    ApplyCurrentPodcastVolume();
                    if (_playingIssueId is not null)
                    {
                        try { _library.Core.PodcastSavePlayback(_playingIssueId, rewound, null); } catch { }
                        UpdateLiveProgressInPlace(rewound);
                    }
                }
                catch { }
            }
            else if (_interruptWasPlayingTts)
            {
                _ttsPlayer.Resume();
                if (!_ttsPlayer.IsPlaying && _playingIssueId is string pid)
                {
                    var curIss = _library.Podcasts.GetIssues().FirstOrDefault(x => x.Id == pid);
                    if (curIss is not null)
                        PlayIssueAtTurn(curIss, _playingSentences, _playingTurnIdx);
                }
            }
            else if (_renderedReaderIssue is PodcastIssue pausedIss)
            {
                // Rewind 3s even when paused before 插话 (PodcastHub.swift:799-800)
                try
                {
                    double baseSec = (_playingIssueId == pausedIss.Id && _mediaPlayer.Source is not null)
                        ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
                        : (_readerTurnIdx < _readerSentences.Length ? _readerSentences[_readerTurnIdx].T0 : pausedIss.PositionSec);
                    double rewound = Math.Max(0, baseSec - 3.0);
                    SeekIssueToSeconds(pausedIss, _readerSentences, rewound);
                }
                catch { }
            }
        }
        else
        {
            if (_interruptWasPlayingExternal)
            {
                ApplyCurrentPodcastVolume();
            }
            else if (_interruptWasPlayingTts)
            {
                StopPlayback();
            }
        }

        _interruptWasPlayingExternal = false;
        _interruptWasPlayingTts = false;

        if (_slimCenterGrid is not null)
        {
            _slimCenterGrid.Opacity = 1.0;
            _slimCenterGrid.IsHitTestVisible = true;
        }

        if (_interruptCardHost is not null)
        {
            _interruptCardHost.Visibility = Visibility.Collapsed;
            _interruptCardHost.Child = null;
        }
        if (_slimInterruptBtn is not null)
        {
            var p = ThemeHelper.Palette(_readerDarkTheme);
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            StyleSlimInterruptButton(_slimInterruptBtn, false, p, tint);
        }
        RefreshPlayButtonsInPlace();
        RebuildFollowStripInPlace();
        FlushDeferredSubPageRefresh();
    }

    private void RebuildFloatingInterruptCard(PodcastIssue issue)
    {
        if (_interruptCardHost is null) return;
        bool dark = _readerDarkTheme;
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        Color leafSurface = dark ? Color.FromArgb(255, 31, 30, 28) : Color.FromArgb(255, 248, 245, 239);

        var sents = _readerSentences.Length > 0 && OpenIssueId == issue.Id
            ? _readerSentences
            : (_playingIssueId == issue.Id && _playingSentences.Length > 0 ? _playingSentences : LoadOrSynthesizeTranscript(issue));
        string? linkedBookTitle = sents.FirstOrDefault(s => !string.IsNullOrWhiteSpace(s.BookTitle))?.BookTitle;
        bool showingReply = _latestInterruptReply is not null && !_interruptListening && string.IsNullOrWhiteSpace(_interruptQuestion) && !_interruptSending;

        var cardStack = new StackPanel { Spacing = 0 };

        if (showingReply && _latestInterruptReply is PodcastInterrupt reply)
        {
            // Upper pure-white answer zone
            var upper = new StackPanel { Spacing = 7, Padding = new Thickness(16, 12, 16, 12), Background = ThemeHelper.Brush(p.Card), CornerRadius = new CornerRadius(14, 14, 0, 0) };
            var headRow = new Grid { ColumnSpacing = 6 };
            headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var headLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            headLeft.Children.Add(new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(3), Background = ThemeHelper.Brush(p.Ok) });
            headLeft.Children.Add(new TextBlock { Text = L10n.T("书伴已答"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            headLeft.Children.Add(new TextBlock { Text = L10n.T("· 已存入当前句旁"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T3) });
            headRow.Children.Add(headLeft);

            var speakBtn = MakePaperPill(_isPreviewingInterruptAnswer ? L10n.T("停止朗读") : L10n.T("听回答"), accent: _isPreviewingInterruptAnswer, p, tint);
            speakBtn.Height = 24;
            speakBtn.FontSize = 11;
            speakBtn.Click += async (_, _) =>
            {
                if (_isPreviewingInterruptAnswer) return;
                bool replyEn = !reply.Answer.Any(ch => ch >= 0x4E00 && ch <= 0x9FFF);
                _isPreviewingInterruptAnswer = true;
                speakBtn.Content = L10n.T("停止朗读");
                try
                {
                    string? replyVoice = PickHostVoiceId(false, replyEn);
                    _library.Analytics.TrackTtsStarted(
                        AudioPlayer.ResolveTtsEngineKey(_library, replyVoice, replyEn ? "en-US" : "zh-Hans"),
                        "podcast");
                    await AudioPlayer.PreviewVoiceAsync(_library, replyVoice, 1.0, reply.Answer);
                }
                finally
                {
                    _isPreviewingInterruptAnswer = false;
                    speakBtn.Content = L10n.T("听回答");
                    if (_playing)
                        App.CurrentApp.ClaimAudioPlayback(_shelf, CreateShelfPauseCallback());
                }
            };
            Grid.SetColumn(speakBtn, 1);
            headRow.Children.Add(speakBtn);
            upper.Children.Add(headRow);

            upper.Children.Add(new TextBlock { Text = $"你问：{reply.Question}", FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
            upper.Children.Add(new TextBlock { Text = reply.Answer, FontFamily = serif, FontSize = 14, LineHeight = 22, Foreground = ThemeHelper.Brush(p.T1), TextWrapping = TextWrapping.Wrap });
            cardStack.Children.Add(upper);
            cardStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

            // Lower warm-leaf action bar (`语音追问` · `打字追问` · `明白了，继续 -3s`)
            var lower = new Grid { Height = 40, Padding = new Thickness(16, 0, 16, 0), Background = ThemeHelper.Brush(leafSurface), CornerRadius = new CornerRadius(0, 0, 14, 14) };
            var leftActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7, VerticalAlignment = VerticalAlignment.Center };
            var micFollowBtn = MakePaperPill(L10n.T("语音追问"), accent: true, p, tint);
            micFollowBtn.Height = 26;
            micFollowBtn.Click += (_, _) =>
            {
                _latestInterruptReply = null;
                RebuildFloatingInterruptCard(issue);
                _ = ToggleInterruptVoiceDictationAsync(issue);
            };
            var typeFollowBtn = MakePaperPill(L10n.T("打字追问"), accent: false, p, tint);
            typeFollowBtn.Height = 26;
            typeFollowBtn.Click += (_, _) =>
            {
                _latestInterruptReply = null;
                RebuildFloatingInterruptCard(issue);
                _interruptInputBox?.Focus(FocusState.Programmatic);
            };
            leftActs.Children.Add(micFollowBtn);
            leftActs.Children.Add(typeFollowBtn);
            lower.Children.Add(leftActs);

            var resumeBtn = YYChrome.MakeDialogButton(L10n.T("明白了，继续 -3s"), () => CloseInterrupt(resumeAudio: true), dark, _library.Prefs.Tint, "dark", height: 26, horizontalPadding: 13);
            resumeBtn.FontSize = 11.5;
            resumeBtn.HorizontalAlignment = HorizontalAlignment.Right;
            resumeBtn.VerticalAlignment = VerticalAlignment.Center;
            lower.Children.Add(resumeBtn);
            cardStack.Children.Add(lower);
        }
        else
        {
            // Upper pure-white voice + text composer row
            var composerGrid = new Grid { Height = 44, Padding = new Thickness(14, 0, 14, 0), ColumnSpacing = 9, Background = ThemeHelper.Brush(p.Card), CornerRadius = new CornerRadius(14, 14, 0, 0) };
            composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            composerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var micSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
            micSp.Children.Add(YYIcons.Make("mic", 10.5, ThemeHelper.Brush(_interruptListening ? tint.Accent : p.T2)));
            micSp.Children.Add(new TextBlock
            {
                Text = _interruptListening
                    ? (_interruptOfflineCapture is not null
                        ? L10n.T("停止并发送")
                        : (!string.IsNullOrWhiteSpace(_interruptQuestion) ? L10n.T("说完发送") : L10n.T("聆听中…")))
                    : L10n.T("语音说"),
                FontSize = 11.5,
                FontWeight = _interruptListening ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(_interruptListening ? tint.Accent : p.T1),
            });
            var micBtn = new Button
            {
                Height = 26,
                MinHeight = 26,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(13),
                Background = ThemeHelper.Brush(_interruptListening ? tint.Soft : p.Card),
                BorderBrush = ThemeHelper.Brush(_interruptListening ? tint.Edge : p.Line),
                BorderThickness = new Thickness(_interruptListening ? 0.75 : 0.5),
                UseSystemFocusVisuals = false,
                Content = micSp,
            };
            micBtn.Click += async (_, _) => await ToggleInterruptVoiceDictationAsync(issue);
            composerGrid.Children.Add(micBtn);

            var qBox = new TextBox
            {
                Text = _interruptQuestion,
                PlaceholderText = _interruptListening ? L10n.T("正在收音，请直接开口说…") : L10n.T("点「语音说」直接开口，或直接打字追问…"),
                FontSize = 12.5,
                BorderThickness = new Thickness(0),
                Background = new SolidColorBrush(Colors.Transparent),
                VerticalAlignment = VerticalAlignment.Center,
                Padding = new Thickness(0, 6, 0, 4),
            };
            YYChrome.StripTextBoxChrome(qBox);
            _interruptInputBox = qBox;
            Grid.SetColumn(qBox, 1);
            composerGrid.Children.Add(qBox);

            var rightBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            if (_interruptSending)
            {
                rightBtns.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true, Margin = new Thickness(8, 0, 8, 0) });
            }
            else
            {
                var sendTc = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
                var sendOnAccent = ThemeHelper.OnAccentFill(sendTc.Fill);
                var sendBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                    Content = L10n.T("发送"),
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(12, 0, 12, 0),
                    CornerRadius = new CornerRadius(6),
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    UseSystemFocusVisuals = false,
                };
                void StyleSendBtn()
                {
                    bool canSend = !string.IsNullOrWhiteSpace(qBox.Text);
                    sendBtn.IsEnabled = canSend;
                    sendBtn.Background = ThemeHelper.Brush(canSend ? sendTc.Fill : p.Inset);
                    sendBtn.BorderBrush = ThemeHelper.Brush(canSend ? sendTc.Fill : p.Line);
                    sendBtn.BorderThickness = new Thickness(canSend ? 1 : 0.5);
                    sendBtn.Foreground = ThemeHelper.Brush(canSend ? sendOnAccent : p.T3);
                }
                StyleSendBtn();
                qBox.TextChanged += (_, _) =>
                {
                    _interruptQuestion = qBox.Text;
                    StyleSendBtn();
                };
                qBox.KeyDown += async (_, ke) =>
                {
                    if (ke.Key == VirtualKey.Enter && !string.IsNullOrWhiteSpace(qBox.Text))
                    {
                        ke.Handled = true;
                        await SubmitInterruptAsync(issue);
                    }
                    else if (ke.Key == VirtualKey.Escape)
                    {
                        ke.Handled = true;
                        CloseInterrupt(resumeAudio: true);
                    }
                };
                sendBtn.Click += async (_, _) => await SubmitInterruptAsync(issue);
                rightBtns.Children.Add(sendBtn);
            }

            var contBtn = MakePaperPill(L10n.T("继续 -3s"), accent: false, p, tint);
            contBtn.Height = 26;
            contBtn.Click += (_, _) => CloseInterrupt(resumeAudio: true);
            rightBtns.Children.Add(contBtn);

            Grid.SetColumn(rightBtns, 2);
            composerGrid.Children.Add(rightBtns);
            cardStack.Children.Add(composerGrid);
            cardStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

            // Lower warm-leaf status & quick-ask chips strip
            var lowerStrip = new Grid { Height = 34, Padding = new Thickness(14, 0, 14, 0), Background = ThemeHelper.Brush(leafSurface), CornerRadius = new CornerRadius(0, 0, 14, 14) };
            var hintLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            hintLeft.Children.Add(new Border { Width = 5, Height = 5, CornerRadius = new CornerRadius(2.5), Background = ThemeHelper.Brush(_interruptListening ? tint.Accent : p.T3) });
            hintLeft.Children.Add(new TextBlock
            {
                Text = _interruptVoiceHint ?? (_interruptListening ? L10n.T("节目已压低 · 端侧实时转写中") : L10n.T("已压低声 · 语音或一键追问")),
                FontSize = 11,
                Foreground = ThemeHelper.Brush(_interruptVoiceHint is not null ? p.T2 : p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            lowerStrip.Children.Add(hintLeft);

            if (!_interruptListening && string.IsNullOrWhiteSpace(_interruptQuestion))
            {
                var chipsRight = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
                string[] quickPrompts =
                [
                    L10n.T("用大白话再讲一遍"),
                    !string.IsNullOrWhiteSpace(linkedBookTitle) ? $"和《{linkedBookTitle}》有何关联？" : L10n.T("这个观点有什么局限？"),
                ];
                foreach (var qp in quickPrompts)
                {
                    string promptCopy = qp;
                    var chip = MakePaperPill(promptCopy, accent: false, p, tint);
                    chip.Height = 22;
                    chip.FontSize = 10.5;
                    chip.Padding = new Thickness(9, 0, 9, 0);
                    chip.Click += async (_, _) =>
                    {
                        _interruptQuestion = promptCopy;
                        await SubmitInterruptAsync(issue);
                    };
                    chipsRight.Children.Add(chip);
                }
                lowerStrip.Children.Add(chipsRight);
            }
            cardStack.Children.Add(lowerStrip);
        }

        _interruptCardHost.CornerRadius = new CornerRadius(14);
        _interruptCardHost.Background = ThemeHelper.Brush(p.Card);
        _interruptCardHost.BorderBrush = ThemeHelper.Brush(p.Line);
        _interruptCardHost.BorderThickness = new Thickness(0.75);
        _interruptCardHost.Child = cardStack;
    }

    private async Task ToggleInterruptVoiceDictationAsync(PodcastIssue issue)
    {
        if (_disposed || !_interruptOpen || _interruptVoiceBusy) return;

        // If already recording with offline Cohere capture, stop & transcribe in Clean mode.
        if (_interruptListening && _interruptOfflineCapture is { IsRecording: true } activeCap)
        {
            _interruptVoiceBusy = true;
            _interruptOfflineCapture = null;
            _interruptListening = false;
            _interruptVoiceHint = L10n.T("正在离线整理语音…");
            RebuildFloatingInterruptCard(issue);
            try
            {
                var captured = await activeCap.StopAsync();
                if (!_interruptOpen || _disposed) return;
                string lang = CohereListener.NormalizeRequestLanguage(issue.Language);
                if (captured is { } cap && cap.Samples.Length > 0)
                {
                    string? text = await CohereListener.TranscribeBufferTextAsync(
                        _library.DataDir, cap.Samples, cap.SampleRate, lang, AsrTranscriptStyle.Clean);
                    if (!_interruptOpen || _disposed) return;
                    if (!string.IsNullOrWhiteSpace(text))
                    {
                        _interruptQuestion = string.IsNullOrWhiteSpace(_interruptQuestion) ? text.Trim() : $"{_interruptQuestion.Trim()} {text.Trim()}";
                        _interruptVoiceHint = null;
                        await SubmitInterruptAsync(issue);
                        return;
                    }
                }
                _interruptVoiceHint = L10n.T("未识别到清晰语音，请重试或改用文字提问");
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                if (_interruptOpen && !_disposed)
                    _interruptVoiceHint = UserErrorFormatter.Format(ex, "语音识别失败，请重试或改用文字提问");
            }
            finally
            {
                _interruptVoiceBusy = false;
                activeCap.Dispose();
                if (_interruptOpen && !_disposed) RebuildFloatingInterruptCard(issue);
            }
            return;
        }

        if (_interruptListening)
        {
            try { _interruptMicCts?.Cancel(); } catch { }
            return;
        }

        string normLang = CohereListener.NormalizeRequestLanguage(issue.Language);
        if (CohereListener.ShouldUse(_library, normLang))
        {
            _interruptVoiceBusy = true;
            var cap = new OfflineMicCapture();
            try
            {
                bool started = await cap.StartAsync();
                if (started && _interruptOpen && !_disposed)
                {
                    _interruptOfflineCapture = cap;
                    _interruptListening = true;
                    _interruptVoiceHint = L10n.T("离线录音中，再点「停止并发送」结束并转文字…");
                    RebuildFloatingInterruptCard(issue);
                    return;
                }
                cap.Dispose();
                if (!_interruptOpen || _disposed) return;
            }
            catch (OperationCanceledException)
            {
                cap.Dispose();
                return;
            }
            catch (Exception ex)
            {
                cap.Dispose();
                if (_interruptOpen && !_disposed)
                {
                    _interruptVoiceHint = UserErrorFormatter.Format(ex, "无法打开麦克风，请检查系统麦克风权限");
                    RebuildFloatingInterruptCard(issue);
                }
                return;
            }
            finally
            {
                _interruptVoiceBusy = false;
            }
        }

        _interruptMicCts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        _interruptListening = true;
        _interruptVoiceHint = L10n.T("正在聆听你的提问…");
        RebuildFloatingInterruptCard(issue);

        try
        {
            string lang = string.IsNullOrWhiteSpace(issue.Language) || issue.Language == "auto" ? "zh-CN" : issue.Language;
            var (text, err) = await WindowsTranscriber.RecognizeMicrophoneOnceAsync(lang, _interruptMicCts.Token);
            _interruptListening = false;
            if (!_interruptOpen || _disposed) return;
            if (!string.IsNullOrWhiteSpace(text))
            {
                _interruptQuestion = string.IsNullOrWhiteSpace(_interruptQuestion) ? text.Trim() : $"{_interruptQuestion.Trim()} {text.Trim()}";
                _interruptVoiceHint = null;
                await SubmitInterruptAsync(issue);
                return;
            }
            if (!string.IsNullOrWhiteSpace(err))
            {
                _interruptVoiceHint = err;
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            if (_interruptOpen && !_disposed)
                _interruptVoiceHint = UserErrorFormatter.Format(ex, "语音识别失败，请重试或改用文字提问");
        }
        finally
        {
            try { _interruptMicCts?.Dispose(); } catch { }
            _interruptMicCts = null;
            _interruptListening = false;
            if (_interruptOpen && !_disposed) RebuildFloatingInterruptCard(issue);
        }
    }

    private void StopPodcastShadowingPlayback()
    {
        try { _shadowingClipCts?.Cancel(); } catch { }
        try { _shadowingClipCts?.Dispose(); } catch { }
        _shadowingClipCts = null;
        AudioPlayer.StopActivePreview();
        if (_shadowingSavedRate is double saved)
        {
            _shadowingSavedRate = null;
            SetPlaybackRate(saved);
        }
        if (_playing)
        {
            if (_usingExternalMedia) _mediaPlayer.Pause();
            else _ttsPlayer.Pause();
            _playing = false;
        }
    }

    private void OpenShadowing(PodcastIssue issue, MagazineSentence[] sentences)
    {
        if (sentences.Length == 0) return;
        if (_interruptOpen) CloseInterrupt(resumeAudio: false);
        StopPodcastShadowingPlayback();
        _shadowingOpen = true;
        if (_slimShadowBtn is not null)
        {
            var curP = ThemeHelper.Palette(_readerDarkTheme);
            var curTint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            StyleSlimShadowButton(_slimShadowBtn, true, curP, curTint);
        }
        RebuildFollowStripInPlace();
        if (_shadowingCardHost is not null)
        {
            MountShadowingPracticeOverlay(issue, sentences);
            _shadowingCardHost.Visibility = Visibility.Visible;
        }
    }

    private void CloseShadowing()
    {
        _shadowingOpen = false;
        var dispose = _shadowingDispose;
        _shadowingDispose = null;
        try { dispose?.Invoke(); } catch { }
        StopPodcastShadowingPlayback();
        if (_shadowingCardHost is not null)
        {
            _shadowingCardHost.Visibility = Visibility.Collapsed;
            _shadowingCardHost.Child = null;
        }
        if (_slimShadowBtn is not null)
        {
            var p = ThemeHelper.Palette(_readerDarkTheme);
            var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
            StyleSlimShadowButton(_slimShadowBtn, false, p, tint);
        }
        RebuildFollowStripInPlace();
        FlushDeferredSubPageRefresh();
    }

    private void MountShadowingPracticeOverlay(PodcastIssue issue, MagazineSentence[] sentences)
    {
        if (_shadowingCardHost is null || sentences.Length == 0) return;
        var prevDispose = _shadowingDispose;
        _shadowingDispose = null;
        try { prevDispose?.Invoke(); } catch { }

        int startIdx = Math.Clamp(_readerTurnIdx, 0, sentences.Length - 1);
        var indexById = new Dictionary<string, int>(StringComparer.Ordinal);
        var items = new List<ShadowingPracticeItem>(sentences.Length);
        for (int i = 0; i < sentences.Length; i++)
        {
            var s = sentences[i];
            indexById[s.Id] = i;
            string sub = string.IsNullOrWhiteSpace(s.Speaker)
                ? FormatClock(s.T0)
                : $"{FormatClock(s.T0)} · {s.Speaker.Trim()}";
            items.Add(new ShadowingPracticeItem(s.Id, s.TextOrig, Math.Max(0.0, s.T1 - s.T0), sub, s.TextTrans));
        }

        var request = new ShadowingPracticeRequest
        {
            Library = _library,
            Mode = ShadowingPracticeMode.Stream,
            Items = items,
            InitialIndex = startIdx,
            FullText = items[startIdx].Text,
            Language = issue.Language,
            ReadOriginalProgress = (item, isWordDrill) =>
            {
                if (isWordDrill) return AudioPlayer.PreviewProgress;
                if (!_playing || _disposed || !indexById.TryGetValue(item.Id, out int idx)) return null;
                if (!_usingExternalMedia) return _ttsPlayer.CurrentSpeechProgress;
                var seg = sentences[idx];
                if (!_mediaOpened || seg.T1 <= seg.T0) return null;
                double position = _mediaPlayer.PlaybackSession.Position.TotalSeconds;
                return position >= seg.T0 && position <= seg.T1 ? (position - seg.T0) / (seg.T1 - seg.T0) : null;
            },
            OnPlayOriginal = (item, rate, isWordDrill, onFinish) =>
            {
                try { _shadowingClipCts?.Cancel(); } catch { }
                try { _shadowingClipCts?.Dispose(); } catch { }
                _shadowingClipCts = null;
                AudioPlayer.StopActivePreview();
                if (isWordDrill)
                {
                    if (_playing)
                    {
                        if (_usingExternalMedia) _mediaPlayer.Pause();
                        else _ttsPlayer.Pause();
                        _playing = false;
                    }
                    string effLang = ShadowingTextSplitter.EffectiveLanguage(issue.Language, item.Text);
                    string? voiceId = _library.Prefs.GetVoiceForLanguage(effLang);
                    _ = Task.Run(async () =>
                    {
                        bool completed = false;
                        try { completed = await AudioPlayer.PlayPreviewToEndAsync(_library, voiceId, rate, item.Text); }
                        catch { }
                        finally { onFinish(completed); }
                    });
                    return;
                }
                if (!indexById.TryGetValue(item.Id, out int segIdx))
                {
                    onFinish(false);
                    return;
                }
                var seg = sentences[segIdx];
                _shadowingSavedRate ??= _rate;
                SetPlaybackRate(rate);
                PlayIssueAtTurn(issue, sentences, segIdx);
                double span = Math.Max(0.35, seg.T1 - seg.T0);
                int maxWaitMs = Math.Max((int)(span / Math.Max(0.5, rate) * 1000.0) + 5000, 12000);
                var cts = new CancellationTokenSource();
                _shadowingClipCts = cts;
                var dq = _shadowingCardHost.DispatcherQueue;
                var startUtc = DateTime.UtcNow;
                bool usingExt = _usingExternalMedia;
                double endSec = seg.T1;
                double startSec = seg.T0;
                _ = Task.Run(async () =>
                {
                    try
                    {
                        bool completed = false;
                        bool sawPlaybackReachStart = !usingExt;
                        while (!cts.IsCancellationRequested && !_disposed)
                        {
                            await Task.Delay(40, cts.Token);
                            if (cts.IsCancellationRequested || _disposed) return;
                            double elapsedWallMs = (DateTime.UtcNow - startUtc).TotalMilliseconds;
                            if (elapsedWallMs >= maxWaitMs) break;
                            if (!_playing) break;
                            if (usingExt)
                            {
                                double posNow = -1;
                                try
                                {
                                    if (_mediaOpened && _mediaPlayer.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
                                        posNow = _mediaPlayer.PlaybackSession.Position.TotalSeconds;
                                }
                                catch { }
                                if (posNow >= 0)
                                {
                                    if (!sawPlaybackReachStart && posNow >= Math.Max(0.0, startSec - 0.6))
                                        sawPlaybackReachStart = true;
                                    if (sawPlaybackReachStart && posNow >= endSec - 0.03)
                                    {
                                        completed = true;
                                        break;
                                    }
                                }
                            }
                            else if (_playingTurnIdx != segIdx)
                            {
                                completed = true;
                                break;
                            }
                        }
                        if (cts.IsCancellationRequested || _disposed) return;
                        if (dq is not null)
                        {
                            dq.TryEnqueue(() =>
                            {
                                if (cts.IsCancellationRequested || _disposed) return;
                                if (_playing)
                                {
                                    if (_usingExternalMedia) _mediaPlayer.Pause();
                                    else _ttsPlayer.Pause();
                                    _playing = false;
                                }
                                onFinish(completed);
                            });
                        }
                        else
                        {
                            onFinish(completed);
                        }
                    }
                    catch (OperationCanceledException) { }
                });
            },
            OnStopOriginal = StopPodcastShadowingPlayback,
            OnLookupWord = word =>
            {
                string clean = ShadowingTextSplitter.CleanLookupToken(word);
                if (string.IsNullOrEmpty(clean)) return null;
                var hit = _library.LookUpWordRich(clean);
                return hit is null ? null : new ShadowingWordInfo(hit.Phonetic, hit.Summary);
            },
        };

        var (overlay, dispose) = OfflineVoiceControls.CreateShadowingPracticeOverlay(request, _readerDarkTheme, CloseShadowing);
        _shadowingDispose = dispose;
        _shadowingCardHost.Child = overlay;
    }

    private async Task SubmitInterruptAsync(PodcastIssue issue)
    {
        try { _interruptMicCts?.Cancel(); } catch { }
        string q = _interruptQuestion.Trim();
        if (string.IsNullOrEmpty(q) || _interruptSending) return;

        bool isPlayingTarget = _playingIssueId == issue.Id;
        var sents = isPlayingTarget && _playingSentences.Length > 0
            ? _playingSentences
            : (OpenIssueId == issue.Id && _readerSentences.Length > 0 ? _readerSentences : LoadOrSynthesizeTranscript(issue));
        int askTurnIdx = isPlayingTarget ? _playingTurnIdx : _readerTurnIdx;
        double atSec = isPlayingTarget && _usingExternalMedia
            ? _mediaPlayer.PlaybackSession.Position.TotalSeconds
            : (sents.ElementAtOrDefault(askTurnIdx)?.T0 ?? issue.PositionSec);
        string? contextLine = sents.ElementAtOrDefault(askTurnIdx)?.TextOrig;

        _interruptSending = true;
        _interruptVoiceHint = L10n.T("书伴正在结合上下文思考…");
        RebuildFloatingInterruptCard(issue);

        try
        {
            string reply = _library.Companion.IsConfigured
                ? await _library.Companion.ChatAsync(
                    $"播客《{issue.Title}》听众在 {FormatClock(atSec)} 处插话问：{q}\n当前原文：{contextLine}",
                    "你是语阅书房电台的主播，请简明亲切地回答听众插话（120字以内），绝不剧透未读后文。",
                    source: UsageSource.Podcast)
                : L10n.T("请先在「设置 · 书伴」中配置模型密钥或本地 Ollama，即可开启实时插话问答。");

            if (_disposed) return;
            string cleanReply = reply.Trim();
            PodcastInterrupt savedObj;
            if (_library.Companion.IsConfigured)
            {
                savedObj = _library.Core.PodcastAddInterrupt(issue.Id, atSec, q, cleanReply);
                // Append inline right inside the asked turn (captured before await!) without resetting scroll!
                if (OpenIssueId == issue.Id && _turnVisualByIndex.TryGetValue(askTurnIdx, out var vm))
                {
                    var p = ThemeHelper.Palette(_readerDarkTheme);
                    var tint = ThemeHelper.TintColors(_library.Prefs.Tint, _readerDarkTheme);
                    vm.BodyPanel.Children.Add(BuildSavedInterruptInlineCard(savedObj, p, tint));
                }
            }
            else
            {
                savedObj = new PodcastInterrupt("preview", issue.Id, atSec, q, cleanReply, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
            }

            _interruptQuestion = "";
            _interruptVoiceHint = null;
            _latestInterruptReply = savedObj;
        }
        catch (Exception ex)
        {
            _interruptVoiceHint = UserErrorFormatter.Format(ex, "提问失败，请稍后重试");
        }
        finally
        {
            _interruptSending = false;
            if (_interruptOpen) RebuildFloatingInterruptCard(issue);
        }
    }

    // ---------- 4. PodcastStudioSheet（720px 酿一期书房电台 1:1，含分段时长与实时酿制开场） ----------

    public async Task ShowStudioSheetAsync(StudioKind initialKind = StudioKind.WeeklyDigest, string? preselectedBookId = null)
    {
        bool dark = ThemeHelper.IsDark(_shelf.WindowXamlRoot?.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());
        Color leafSurface = dark ? Color.FromArgb(255, 31, 30, 28) : Color.FromArgb(255, 248, 245, 239);

        StudioKind chosenKind = initialKind;
        uint durationMin = initialKind == StudioKind.Roundtable ? 15u : 10u;
        bool noSpoiler = true;
        string bookFilter = "all"; // reading | finished | all
        string bookSearch = "";
        string voiceStyle = _library.Prefs.PodcastStudioVoiceStyle;
        bool isBrewing = false;
        ContentDialog? dlgRef = null;

        var allBooks = _library.GetKeptBooks().Where(b => b.Format != BookFormat.Audio).ToArray();
        if (allBooks.Any(b => b.Status == ReadingStatus.Reading)) bookFilter = "reading";

        var selectedBookIds = new List<string>();
        if (!string.IsNullOrEmpty(preselectedBookId))
        {
            selectedBookIds.Add(preselectedBookId);
        }
        else
        {
            foreach (var b in allBooks.Where(b => b.Status == ReadingStatus.Reading).Take(initialKind == StudioKind.Roundtable ? 2 : 1))
                selectedBookIds.Add(b.Id);
            if (selectedBookIds.Count == 0 && allBooks.Length > 0)
                selectedBookIds.Add(allBooks[0].Id);
        }

        var headerSubtitle = new TextBlock
        {
            FontSize = 12.5,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(4, 2, 0, 0),
        };
        var leftFormats = new StackPanel { Spacing = 3, Padding = new Thickness(6) };
        var spoilerSegHost = new Grid { ColumnSpacing = 2 };
        spoilerSegHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        spoilerSegHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var refScopeSub = new TextBlock { FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
        var refRightPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        var selectedTokenHost = new ContentControl { Visibility = Visibility.Collapsed };

        var searchBox = new TextBox
        {
            PlaceholderText = $"搜书名、作者（共 {allBooks.Length} 本）…",
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            FontSize = 12,
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0, 4, 0, 4),
        };
        YYChrome.StripTextBoxChrome(searchBox);
        var searchPill = new Grid
        {
            Height = 28,
            Padding = new Thickness(9, 0, 9, 0),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Inset),
            ColumnSpacing = 6,
        };
        searchPill.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchPill.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        searchPill.Children.Add(YYIcons.Make("search", 11.5, ThemeHelper.Brush(p.T3)));
        Grid.SetColumn(searchBox, 1);
        searchPill.Children.Add(searchBox);

        var filterSegGrid = new Grid { ColumnSpacing = 2 };
        for (int c = 0; c < 3; c++) filterSegGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var filterSegWrap = new Border { CornerRadius = new CornerRadius(8), Background = ThemeHelper.Brush(p.Inset), Padding = new Thickness(2), Child = filterSegGrid };

        var booksSectionHost = new ContentControl();
        var topicBox = new TextBox
        {
            PlaceholderText = L10n.T("选填 · 留空则按最近划线自动拟题"),
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            FontSize = 12.5,
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0, 6, 0, 6),
        };
        YYChrome.StripTextBoxChrome(topicBox);

        // Gapped Segmented Duration Scrubber (`5–10–15–30–45–60`, extending to `3` / `90` when custom) + Click-to-edit Pill!
        var durScrubHost = new Grid { Height = 38, Background = new SolidColorBrush(Colors.Transparent), VerticalAlignment = VerticalAlignment.Center };
        var durCanvas = new Canvas { Height = 38, IsHitTestVisible = false };
        durScrubHost.Children.Add(durCanvas);

        var durPillHost = new ContentControl { Width = 74, Height = 28, VerticalAlignment = VerticalAlignment.Center };
        bool editingCustomDur = false;

        uint[] GetActiveStops()
        {
            var stops = new List<uint> { durationMin < 5 ? 3u : 5u, 10u, 15u, 30u, 45u, 60u };
            if (durationMin > 60) stops.Add(90u);
            return stops.ToArray();
        }

        const double durInset = 8.0;
        const double durGap = 7.0;
        const double durTrackH = 6.0;
        const double durTrackY = 13.5;

        double StopX(int idx, int segCount, double segW)
        {
            if (idx <= 0) return durInset;
            if (idx >= segCount) return durInset + segCount * segW + (segCount - 1) * durGap;
            double prevRight = durInset + idx * segW + (idx - 1) * durGap;
            return prevRight + durGap / 2.0;
        }

        double KnobXForMinutes(uint val, uint[] stops, double segW)
        {
            int segCount = Math.Max(1, stops.Length - 1);
            if (val <= stops[0]) return StopX(0, segCount, segW);
            if (val >= stops[^1]) return StopX(segCount, segCount, segW);
            for (int i = 0; i < segCount; i++)
            {
                uint s0 = stops[i];
                uint s1 = stops[i + 1];
                if (val == s1 && i < segCount - 1) return StopX(i + 1, segCount, segW);
                if (val >= s0 && val <= s1)
                {
                    double segLeft = durInset + i * (segW + durGap);
                    double t = (double)(val - s0) / Math.Max(1u, s1 - s0);
                    return segLeft + segW * t;
                }
            }
            return StopX(0, segCount, segW);
        }

        uint MinutesFromX(double x, uint[] stops, double segW, double snapPx)
        {
            int segCount = Math.Max(1, stops.Length - 1);
            for (int idx = 0; idx < stops.Length; idx++)
            {
                if (Math.Abs(x - StopX(idx, segCount, segW)) <= snapPx)
                    return stops[idx];
            }
            if (x <= StopX(0, segCount, segW)) return stops[0];
            if (x >= StopX(segCount, segCount, segW)) return stops[^1];
            for (int i = 0; i < segCount; i++)
            {
                double segLeft = durInset + i * (segW + durGap);
                double segRight = segLeft + segW;
                if (x >= segLeft && x <= segRight)
                {
                    double t = (x - segLeft) / Math.Max(1.0, segW);
                    double raw = stops[i] + t * (stops[i + 1] - stops[i]);
                    return (uint)Math.Clamp((int)Math.Round(raw), 3, 90);
                }
                if (i < segCount - 1 && x > segRight && x < segRight + durGap)
                    return stops[i + 1];
            }
            return durationMin;
        }

        void RenderDurationScrubber()
        {
            double w = durScrubHost.ActualWidth;
            if (w < 40) return;
            durCanvas.Children.Clear();

            var stops = GetActiveStops();
            int segCount = Math.Max(1, stops.Length - 1);
            double span = Math.Max(1.0, w - durInset * 2);
            double segW = Math.Max(6.0, (span - durGap * (segCount - 1)) / segCount);
            Color unfilled = dark ? Color.FromArgb(42, 255, 255, 255) : Color.FromArgb(42, 45, 40, 34);

            for (int i = 0; i < segCount; i++)
            {
                uint s0 = stops[i];
                uint s1 = stops[i + 1];
                double segLeft = durInset + i * (segW + durGap);
                double fillFrac = durationMin >= s1 ? 1.0 : (durationMin <= s0 ? 0.0 : (double)(durationMin - s0) / Math.Max(1u, s1 - s0));

                var bgSeg = new Border
                {
                    Width = segW,
                    Height = durTrackH,
                    CornerRadius = new CornerRadius(durTrackH / 2),
                    Background = ThemeHelper.Brush(unfilled),
                };
                Canvas.SetLeft(bgSeg, segLeft);
                Canvas.SetTop(bgSeg, durTrackY - durTrackH / 2);
                durCanvas.Children.Add(bgSeg);

                if (fillFrac > 0.001)
                {
                    var fgSeg = new Border
                    {
                        Width = Math.Max(durTrackH, segW * fillFrac),
                        Height = durTrackH,
                        CornerRadius = new CornerRadius(durTrackH / 2),
                        Background = ThemeHelper.Brush(tint.Accent),
                    };
                    Canvas.SetLeft(fgSeg, segLeft);
                    Canvas.SetTop(fgSeg, durTrackY - durTrackH / 2);
                    durCanvas.Children.Add(fgSeg);
                }
            }

            // Porcelain-ringed dark-ink bead knob
            double kx = KnobXForMinutes(durationMin, stops, segW);
            var halo = new Border
            {
                Width = 14,
                Height = 14,
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                Child = new Border
                {
                    Width = 8.5,
                    Height = 8.5,
                    CornerRadius = new CornerRadius(4.25),
                    Background = ThemeHelper.Brush(p.T1),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                },
            };
            Canvas.SetLeft(halo, kx - 7);
            Canvas.SetTop(halo, durTrackY - 7);
            durCanvas.Children.Add(halo);

            // Boundary stop labels (`5  10  15  30  45  60`)
            for (int idx = 0; idx < stops.Length; idx++)
            {
                double lx = StopX(idx, segCount, segW);
                bool activeStop = durationMin == stops[idx];
                var lbl = new TextBlock
                {
                    Text = stops[idx].ToString(),
                    FontSize = 10,
                    FontWeight = activeStop ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(activeStop ? p.T1 : p.T3),
                };
                Canvas.SetLeft(lbl, lx - (stops[idx] >= 10 ? 6 : 3));
                Canvas.SetTop(lbl, 22);
                durCanvas.Children.Add(lbl);
            }
        }

        void RenderDurationPill()
        {
            if (editingCustomDur)
            {
                var editBox = new TextBox
                {
                    Text = durationMin.ToString(),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    BorderThickness = new Thickness(0),
                    Background = new SolidColorBrush(Colors.Transparent),
                    Padding = new Thickness(4, 2, 2, 2),
                    VerticalAlignment = VerticalAlignment.Center,
                };
                YYChrome.StripTextBoxChrome(editBox);
                void CommitCustomDur()
                {
                    string digits = new string(editBox.Text.Where(char.IsDigit).ToArray());
                    if (uint.TryParse(digits, out uint parsed))
                        durationMin = Math.Clamp(parsed, 3u, 90u);
                    editingCustomDur = false;
                    RenderDurationPill();
                    RenderDurationScrubber();
                }
                editBox.LostFocus += (_, _) => { if (editingCustomDur) CommitCustomDur(); };
                editBox.KeyDown += (_, ke) =>
                {
                    if (ke.Key == VirtualKey.Enter) { ke.Handled = true; CommitCustomDur(); }
                    else if (ke.Key == VirtualKey.Escape) { ke.Handled = true; editingCustomDur = false; RenderDurationPill(); }
                };
                editBox.Loaded += (_, _) => { editBox.Focus(FocusState.Programmatic); editBox.SelectAll(); };

                var editGrid = new Grid { Padding = new Thickness(6, 0, 6, 0), ColumnSpacing = 2 };
                editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                editGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                editGrid.Children.Add(editBox);
                var unitTb = new TextBlock { Text = L10n.T("分钟"), FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(unitTb, 1);
                editGrid.Children.Add(unitTb);

                durPillHost.Content = new Border
                {
                    Height = 28,
                    CornerRadius = new CornerRadius(8),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(tint.Accent),
                    BorderThickness = new Thickness(1),
                    Child = editGrid,
                };
                return;
            }

            var pillSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2.5, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            pillSp.Children.Add(new TextBlock { Text = durationMin.ToString(), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            pillSp.Children.Add(new TextBlock { Text = L10n.T("分钟"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 1) });

            var pillBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                VerticalAlignment = VerticalAlignment.Stretch,
                Padding = new Thickness(0),
                CornerRadius = new CornerRadius(8),
                Background = ThemeHelper.Brush(leafSurface),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                UseSystemFocusVisuals = false,
                Content = pillSp,
            };
            ToolTipService.SetToolTip(pillBtn, L10n.T("点击可直接输入 3–90 分钟"));
            pillBtn.Click += (_, _) =>
            {
                if (isBrewing) return;
                editingCustomDur = true;
                RenderDurationPill();
            };
            durPillHost.Content = pillBtn;
        }

        bool draggingDur = false;
        uint[]? frozenStops = null;
        void UpdateDurFromPointer(double x, double snapPx)
        {
            double w = Math.Max(40.0, durScrubHost.ActualWidth);
            var stops = frozenStops ?? GetActiveStops();
            int segCount = Math.Max(1, stops.Length - 1);
            double segW = Math.Max(6.0, (w - durInset * 2 - durGap * (segCount - 1)) / segCount);
            uint next = MinutesFromX(x, stops, segW, snapPx);
            if (next != durationMin)
            {
                durationMin = next;
                if (!editingCustomDur) RenderDurationPill();
                RenderDurationScrubber();
            }
        }

        durScrubHost.SizeChanged += (_, _) => RenderDurationScrubber();
        durScrubHost.PointerPressed += (_, pe) =>
        {
            if (isBrewing) return;
            if (editingCustomDur) { editingCustomDur = false; RenderDurationPill(); }
            draggingDur = true;
            frozenStops = GetActiveStops();
            durScrubHost.CapturePointer(pe.Pointer);
            UpdateDurFromPointer(pe.GetCurrentPoint(durScrubHost).Position.X, snapPx: 10);
        };
        durScrubHost.PointerMoved += (_, pe) =>
        {
            if (!draggingDur) return;
            UpdateDurFromPointer(pe.GetCurrentPoint(durScrubHost).Position.X, snapPx: 5.5);
        };
        durScrubHost.PointerReleased += (_, pe) =>
        {
            if (!draggingDur) return;
            draggingDur = false;
            durScrubHost.ReleasePointerCapture(pe.Pointer);
            UpdateDurFromPointer(pe.GetCurrentPoint(durScrubHost).Position.X, snapPx: 6.5);
            frozenStops = null;
            RenderDurationScrubber();
        };

        var voiceOptions = new List<(string Id, string ShortLabel, string FullLabel)>
        {
            ("studio-duo-zh", L10n.T("林深 · 苏晚"), L10n.T("林深 · 苏晚（书房双人对谈）")),
            ("studio-duo-en", "Clara & David", L10n.T("Clara & David（自然英语对谈）")),
            ("studio-solo-zh", L10n.T("林深 · 单人"), L10n.T("林深（单人沉静导读）")),
        };
        foreach (var cc in _library.LiveVoice.GetClonedCards())
            voiceOptions.Add(("card:" + cc.Id, cc.Name, cc.Name));

        var refHeadTitleTb = new TextBlock { Text = L10n.T("参考书目"), FontFamily = serif, FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) };

        string ShortHostName(string id) => voiceOptions.FirstOrDefault(v => v.Id == id).ShortLabel ?? L10n.T("林深 · 苏晚");
        var hostVoiceLabel = new TextBlock { Text = ShortHostName(voiceStyle), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };

        var booksCard = new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
        };

        var topFilterBar = new Grid
        {
            Height = 42,
            Padding = new Thickness(10, 0, 10, 0),
            ColumnSpacing = 8,
            Background = ThemeHelper.Brush(leafSurface),
            CornerRadius = new CornerRadius(13, 13, 0, 0),
        };
        topFilterBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topFilterBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topFilterBar.Children.Add(searchPill);
        Grid.SetColumn(filterSegWrap, 1);
        topFilterBar.Children.Add(filterSegWrap);

        var booksListHost = new ContentControl
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        var booksPickerInner = new StackPanel
        {
            Spacing = 0,
            Children =
            {
                topFilterBar,
                new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) },
                booksListHost,
            },
        };

        void RebuildForm()
        {
            refHeadTitleTb.Text = chosenKind == StudioKind.VocabRadio ? L10n.T("生词素材") : L10n.T("参考书目");
            headerSubtitle.Text = chosenKind switch
            {
                StudioKind.BookGuide => L10n.T("·  读前热身精讲 · 拆解核心脉络"),
                StudioKind.Roundtable => L10n.T("·  挑 2–3 本在读书同桌对谈"),
                StudioKind.VocabRadio => L10n.T("·  本周生词编进自然对谈"),
                _ => L10n.T("·  串联本周划线、想法与听过的播客线索"),
            };

            leftFormats.Children.Clear();
            (StudioKind K, string Icon, string Name, string Sub)[] kinds =
            [
                (StudioKind.WeeklyDigest, "checklist-lines", L10n.T("书房周刊"), L10n.T("串起本周划线")),
                (StudioKind.BookGuide, "book-open", L10n.T("难书导读"), L10n.T("精讲难懂章节")),
                (StudioKind.Roundtable, "circles-venn", L10n.T("跨书圆桌"), L10n.T("多书观点对谈")),
                (StudioKind.VocabRadio, "translate", L10n.T("生词外语"), L10n.T("生词自然伴听")),
            ];
            foreach (var (k, ic, nm, sub) in kinds)
            {
                bool on = chosenKind == k;
                var row = new Grid { ColumnSpacing = 9 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(18) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.Children.Add(YYIcons.Make(ic, 13.5, ThemeHelper.Brush(on ? p.T1 : p.T2)));
                var sp = new StackPanel { Spacing = 1.5 };
                sp.Children.Add(new TextBlock { Text = nm, FontSize = 12.5, FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(p.T1) });
                sp.Children.Add(new TextBlock { Text = sub, FontSize = 10, Foreground = ThemeHelper.Brush(p.T3) });
                Grid.SetColumn(sp, 1);
                row.Children.Add(sp);
                var b = new Button
                {
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    Height = 44,
                    Padding = new Thickness(10, 0, 10, 0),
                    CornerRadius = new CornerRadius(8.5),
                    Background = on ? ThemeHelper.Brush(p.Inset) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    UseSystemFocusVisuals = false,
                    Content = row,
                };
                var nextK = k;
                b.Click += (_, _) =>
                {
                    if (isBrewing) return;
                    chosenKind = nextK;
                    if (chosenKind == StudioKind.BookGuide && selectedBookIds.Count > 1)
                    {
                        string keep = selectedBookIds[0];
                        selectedBookIds.Clear();
                        selectedBookIds.Add(keep);
                    }
                    RebuildForm();
                };
                leftFormats.Children.Add(b);
            }

            // Spoiler control: 🔒 仅已读 | 全书
            spoilerSegHost.Children.Clear();
            foreach (var (col, isSafe, lbl) in new[] { (0, true, L10n.T("仅已读")), (1, false, L10n.T("全书")) })
            {
                bool on = noSpoiler == isSafe;
                var sp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3.5, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                if (isSafe) sp.Children.Add(YYIcons.Make("lock", 10, ThemeHelper.Brush(on ? p.T1 : p.T3)));
                sp.Children.Add(new TextBlock { Text = lbl, FontSize = 11, FontWeight = on ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(on ? p.T1 : p.T3) });
                var sb = new Button
                {
                    Content = sp,
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    Height = 23,
                    MinHeight = 23,
                    Padding = new Thickness(0),
                    Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6),
                    UseSystemFocusVisuals = false,
                };
                bool nextSafe = isSafe;
                sb.Click += (_, _) => { if (!isBrewing) { noSpoiler = nextSafe; RebuildForm(); } };
                Grid.SetColumn(sb, col);
                spoilerSegHost.Children.Add(sb);
            }

            if (chosenKind == StudioKind.VocabRadio)
            {
                var words = _library.GetWords().Where(w => !w.Known).ToArray();
                refScopeSub.Text = words.Length == 0 ? L10n.T("通用英语精听") : L10n.T("自动编入自然对话");
                refRightPanel.Children.Clear();
                if (words.Length > 0)
                {
                    refRightPanel.Children.Add(new TextBlock { Text = $"共 {Math.Min(15, words.Length)} 词", FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) });
                }
                selectedTokenHost.Visibility = Visibility.Collapsed;

                var vStack = new StackPanel { Spacing = 8, Padding = new Thickness(14), MinHeight = 248 };
                vStack.Children.Add(new TextBlock
                {
                    Text = words.Length == 0
                        ? L10n.T("生词本目前为空，将生成一期通用英语精听")
                        : $"待复习 {Math.Min(15, words.Length)} 个生词将自然编入双人对话",
                    FontSize = 13,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T1),
                });
                vStack.Children.Add(new TextBlock
                {
                    Text = words.Length == 0
                        ? L10n.T("阅读书页或收听英文播客时点词收藏，待复习生词会自动汇入这里，在真实语境里反复复现。")
                        : string.Join(" · ", words.Take(14).Select(w => w.Word)),
                    FontFamily = words.Length > 0 ? new FontFamily("Georgia") : new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(words.Length > 0 ? p.T2 : p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    LineHeight = 20,
                });
                booksCard.Child = vStack;
                return;
            }

            refScopeSub.Text = chosenKind == StudioKind.BookGuide ? L10n.T("单选精讲") : L10n.T("可多选");
            refRightPanel.Children.Clear();
            if (selectedBookIds.Count > 0)
            {
                refRightPanel.Children.Add(new TextBlock { Text = $"已选 {selectedBookIds.Count} 本", FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
                if (selectedBookIds.Count > 1 || chosenKind != StudioKind.BookGuide)
                {
                    var clearBtn = new Button
                    {
                        Content = L10n.T("清空"),
                        Padding = new Thickness(2, 0, 2, 0),
                        MinWidth = 0,
                        MinHeight = 0,
                        FontSize = 11,
                        Foreground = ThemeHelper.Brush(p.T3),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                    };
                    clearBtn.Click += (_, _) => { if (!isBrewing) { selectedBookIds.Clear(); RebuildForm(); } };
                    refRightPanel.Children.Add(clearBtn);
                }
            }

            filterSegGrid.Children.Clear();
            var fOpts = new[] { ("reading", L10n.T("在读")), ("finished", L10n.T("读过")), ("all", L10n.T("全部")) };
            for (int fi = 0; fi < fOpts.Length; fi++)
            {
                var (fk, fl) = fOpts[fi];
                bool on = bookFilter == fk && string.IsNullOrWhiteSpace(bookSearch);
                var fb = new Button
                {
                    Content = fl,
                    Height = 24,
                    MinHeight = 24,
                    Padding = new Thickness(8, 0, 8, 0),
                    FontSize = 11,
                    FontWeight = on ? FontWeights.Medium : FontWeights.Normal,
                    Foreground = ThemeHelper.Brush(on ? p.T1 : p.T3),
                    Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0),
                    CornerRadius = new CornerRadius(6.5),
                    UseSystemFocusVisuals = false,
                };
                string key = fk;
                fb.Click += (_, _) =>
                {
                    if (isBrewing) return;
                    searchBox.Text = "";
                    bookSearch = "";
                    bookFilter = key;
                    RebuildForm();
                };
                Grid.SetColumn(fb, fi);
                filterSegGrid.Children.Add(fb);
            }

            string q = bookSearch.Trim();
            var filtered = !string.IsNullOrEmpty(q)
                ? allBooks.Where(b => b.Title.Contains(q, StringComparison.OrdinalIgnoreCase) || b.Authors.Any(a => a.Contains(q, StringComparison.OrdinalIgnoreCase))).ToArray()
                : bookFilter switch
                {
                    "reading" => allBooks.Where(b => b.Status == ReadingStatus.Reading).ToArray() is { Length: > 0 } rd ? rd : allBooks,
                    "finished" => allBooks.Where(b => b.Status == ReadingStatus.Finished).ToArray(),
                    _ => allBooks,
                };

            var visibleIds = filtered.Select(b => b.Id).ToHashSet(StringComparer.Ordinal);
            bool showPinnedTokens = selectedBookIds.Count > 0 && (allBooks.Length > 6 || !string.IsNullOrEmpty(q) || selectedBookIds.Any(id => !visibleIds.Contains(id)));
            if (showPinnedTokens)
            {
                var tokenRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Padding = new Thickness(0, 1, 0, 1) };
                foreach (var sid in selectedBookIds.ToArray())
                {
                    var sbk = allBooks.FirstOrDefault(b => b.Id == sid);
                    if (sbk is null) continue;
                    int pct = (int)Math.Round(sbk.Progress * 100);
                    var chipSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
                    chipSp.Children.Add(new TextBlock { Text = sbk.Title, FontSize = 11.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), MaxWidth = 140, MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    if (pct > 0) chipSp.Children.Add(new TextBlock { Text = $"{pct}%", FontSize = 10, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
                    var rmBtn = new Button
                    {
                        Width = 14,
                        Height = 14,
                        MinWidth = 14,
                        MinHeight = 14,
                        Padding = new Thickness(0),
                        Background = new SolidColorBrush(Colors.Transparent),
                        BorderThickness = new Thickness(0),
                        UseSystemFocusVisuals = false,
                        Content = YYIcons.Make("xmark", 8.5, ThemeHelper.Brush(p.T3)),
                    };
                    string removeId = sid;
                    rmBtn.Click += (_, _) => { if (!isBrewing) { selectedBookIds.Remove(removeId); RebuildForm(); } };
                    chipSp.Children.Add(rmBtn);

                    tokenRow.Children.Add(new Border
                    {
                        Height = 24,
                        CornerRadius = new CornerRadius(12),
                        Background = ThemeHelper.Brush(p.Card),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.75),
                        Padding = new Thickness(10, 0, 6, 0),
                        Child = chipSp,
                    });
                }
                selectedTokenHost.Content = new ScrollViewer
                {
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    Content = tokenRow,
                };
                selectedTokenHost.Visibility = Visibility.Visible;
            }
            else
            {
                selectedTokenHost.Visibility = Visibility.Collapsed;
            }

            if (allBooks.Length == 0)
            {
                booksListHost.Content = new TextBlock
                {
                    Text = L10n.T("书架里还没有书，将根据你的选题直接生成。"),
                    FontSize = 12,
                    Foreground = ThemeHelper.Brush(p.T3),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(14, 96, 14, 96),
                };
            }
            else if (filtered.Length == 0)
            {
                var emptyFiltered = new StackPanel { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(14, 82, 14, 82) };
                emptyFiltered.Children.Add(new TextBlock { Text = string.IsNullOrEmpty(q) ? L10n.T("当前分组暂时没有书") : $"没有找到「{q}」", FontSize = 12, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Center });
                var showAllBtn = MakePaperPill(L10n.T("看全部书目"), accent: false, p, tint);
                showAllBtn.HorizontalAlignment = HorizontalAlignment.Center;
                showAllBtn.Click += (_, _) => { searchBox.Text = ""; bookSearch = ""; bookFilter = "all"; RebuildForm(); };
                emptyFiltered.Children.Add(showAllBtn);
                booksListHost.Content = emptyFiltered;
            }
            else
            {
                var bGrid = new Grid { ColumnSpacing = 8, RowSpacing = 8, Padding = new Thickness(10) };
                bGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                bGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int shownCount = filtered.Length;
                int bRows = (shownCount + 1) / 2;
                for (int r = 0; r < bRows; r++) bGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

                for (int i = 0; i < shownCount; i++)
                {
                    var bk = filtered[i];
                    bool checkedOn = selectedBookIds.Contains(bk.Id);
                    var cell = new Grid { ColumnSpacing = 9 };
                    cell.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
                    cell.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    cell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    UIElement miniCover;
                    if (!string.IsNullOrEmpty(bk.CoverPath) && File.Exists(bk.CoverPath))
                    {
                        miniCover = new Border
                        {
                            Width = 22,
                            Height = 30,
                            CornerRadius = new CornerRadius(3),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.5),
                            Child = new Image { Source = new BitmapImage(new Uri(bk.CoverPath)) { DecodePixelWidth = 48 }, Stretch = Stretch.UniformToFill },
                        };
                    }
                    else
                    {
                        miniCover = new Border
                        {
                            Width = 22,
                            Height = 30,
                            CornerRadius = new CornerRadius(3),
                            Background = ThemeHelper.Brush(p.Inset),
                            BorderBrush = ThemeHelper.Brush(p.Line),
                            BorderThickness = new Thickness(0.5),
                            Child = new TextBlock { Text = bk.Title.Length > 0 ? bk.Title[..1] : "书", FontFamily = serif, FontSize = 9, Foreground = ThemeHelper.Brush(p.T2), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
                        };
                    }
                    cell.Children.Add(miniCover);

                    int pct = (int)Math.Round(bk.Progress * 100);
                    string stName = bk.Status == ReadingStatus.Finished ? L10n.T("读过") : (pct > 0 ? $"{pct}%" : (bk.Status == ReadingStatus.Want ? L10n.T("想读") : L10n.T("未读")));
                    string authorPrefix = bk.Authors.FirstOrDefault() is { Length: > 0 } au ? $"{au} · {stName}" : stName;
                    var bMeta = new StackPanel { Spacing = 1.5, VerticalAlignment = VerticalAlignment.Center };
                    bMeta.Children.Add(new TextBlock { Text = bk.Title, FontSize = 12.5, FontWeight = checkedOn ? FontWeights.SemiBold : FontWeights.Normal, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    bMeta.Children.Add(new TextBlock { Text = authorPrefix, FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                    Grid.SetColumn(bMeta, 1);
                    cell.Children.Add(bMeta);

                    if (checkedOn)
                    {
                        var chk = YYIcons.Make("checkmark", 10.5, ThemeHelper.Brush(p.T1));
                        Grid.SetColumn(chk, 2);
                        cell.Children.Add(chk);
                    }

                    var bBtn = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Height = 46,
                        Padding = new Thickness(9, 0, 9, 0),
                        CornerRadius = new CornerRadius(10),
                        Background = ThemeHelper.Brush(checkedOn ? p.Inset : leafSurface),
                        BorderBrush = ThemeHelper.Brush(checkedOn ? p.PillLine : p.Line),
                        BorderThickness = new Thickness(checkedOn ? 0.75 : 0.5),
                        UseSystemFocusVisuals = false,
                        Content = cell,
                    };
                    string bid = bk.Id;
                    bBtn.Click += (_, _) =>
                    {
                        if (isBrewing) return;
                        if (selectedBookIds.Contains(bid))
                        {
                            selectedBookIds.Remove(bid);
                        }
                        else if (chosenKind == StudioKind.BookGuide)
                        {
                            selectedBookIds.Clear();
                            selectedBookIds.Add(bid);
                        }
                        else
                        {
                            selectedBookIds.Add(bid);
                        }
                        RebuildForm();
                    };
                    Grid.SetRow(bBtn, i / 2);
                    Grid.SetColumn(bBtn, i % 2);
                    bGrid.Children.Add(bBtn);
                }

                booksListHost.Content = new ScrollViewer
                {
                    MinHeight = 220,
                    MaxHeight = showPinnedTokens ? 240 : 272,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
                    Content = bGrid,
                };
            }

            if (!ReferenceEquals(booksCard.Child, booksPickerInner))
                booksCard.Child = booksPickerInner;
        }

        searchBox.TextChanged += (_, _) => { bookSearch = searchBox.Text; RebuildForm(); };
        RenderDurationPill();
        RebuildForm();

        // Top Header
        var topHead = new Grid { Padding = new Thickness(20, 16, 20, 12) };
        var topLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        topLeft.Children.Add(new TextBlock { Text = L10n.T("生成一期书房电台"), FontFamily = serif, FontSize = 19, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
        topLeft.Children.Add(headerSubtitle);
        topHead.Children.Add(topLeft);
        var closeBtn = YYChrome.MakeDialogCloseButton(() => { if (!isBrewing) dlgRef?.Hide(); }, dark);
        closeBtn.HorizontalAlignment = HorizontalAlignment.Right;
        topHead.Children.Add(closeBtn);

        // Left rail card
        var leftGrid = new Grid();
        leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        leftGrid.Children.Add(leftFormats);
        var leftDiv = new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) };
        Grid.SetRow(leftDiv, 1);
        leftGrid.Children.Add(leftDiv);
        var spoilerBox = new StackPanel
        {
            Spacing = 6,
            Padding = new Thickness(10),
            Background = ThemeHelper.Brush(leafSurface),
            CornerRadius = new CornerRadius(0, 0, 13, 13),
            Children =
            {
                new TextBlock { Text = L10n.T("防剧透范围"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2) },
                new Border { CornerRadius = new CornerRadius(8), Background = ThemeHelper.Brush(p.Inset), Padding = new Thickness(2), Child = spoilerSegHost },
            },
        };
        Grid.SetRow(spoilerBox, 2);
        leftGrid.Children.Add(spoilerBox);

        var leftCard = new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = leftGrid,
        };

        // Right column
        var refHead = new Grid();
        var refHeadLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        refHeadLeft.Children.Add(refHeadTitleTb);
        refHeadLeft.Children.Add(refScopeSub);
        refHead.Children.Add(refHeadLeft);
        refHead.Children.Add(refRightPanel);

        var topicRow = new Grid { ColumnSpacing = 10, Padding = new Thickness(14, 0, 14, 0), Height = 39 };
        topicRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });
        topicRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topicRow.Children.Add(new TextBlock { Text = L10n.T("选题"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(topicBox, 1);
        topicRow.Children.Add(topicBox);

        var durGrid = new Grid { ColumnSpacing = 10, Padding = new Thickness(14, 6, 14, 6), Height = 50 };
        durGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(36) });
        durGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        durGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        durGrid.Children.Add(new TextBlock { Text = L10n.T("时长"), FontSize = 12, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(durScrubHost, 1);
        durGrid.Children.Add(durScrubHost);
        Grid.SetColumn(durPillHost, 2);
        durGrid.Children.Add(durPillHost);

        var metaCard = new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = new StackPanel
            {
                Spacing = 0,
                Children =
                {
                    topicRow,
                    new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 0, 0) },
                    durGrid,
                },
            },
        };

        var rightColStack = new StackPanel { Spacing = 8, Children = { refHead, selectedTokenHost, booksCard, metaCard } };
        booksSectionHost.Content = rightColStack;

        var columnsGrid = new Grid { ColumnSpacing = 14, Padding = new Thickness(20, 0, 20, 12) };
        columnsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(176) });
        columnsGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        columnsGrid.Children.Add(leftCard);
        Grid.SetColumn(booksSectionHost, 1);
        columnsGrid.Children.Add(booksSectionHost);

        // Unified Footer with live brewing status (keeps sheet open while generating, then auto-opens & plays!)
        var voiceMenu = new MenuFlyout();
        foreach (var vo in voiceOptions)
        {
            string vid = vo.Id;
            string vShort = vo.ShortLabel;
            var mi = new MenuFlyoutItem { Text = vo.FullLabel };
            mi.Click += (_, _) => { voiceStyle = vid; hostVoiceLabel.Text = vShort; };
            voiceMenu.Items.Add(mi);
        }
        var hostSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        hostSp.Children.Add(YYIcons.Make("wave", 12, ThemeHelper.Brush(p.T2)));
        hostSp.Children.Add(hostVoiceLabel);
        hostSp.Children.Add(YYIcons.Make("chevron-down", 9.5, ThemeHelper.Brush(p.T3)));
        var hostVoiceBtn = new Button
        {
            Height = 30,
            MinHeight = 30,
            Padding = new Thickness(11, 0, 10, 0),
            CornerRadius = new CornerRadius(15),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            UseSystemFocusVisuals = false,
            Content = hostSp,
            Flyout = voiceMenu,
        };

        var brewRing = new ProgressRing { Width = 14, Height = 14, IsActive = false, Visibility = Visibility.Collapsed };
        var statusNote = new TextBlock
        {
            Text = _library.Companion.IsConfigured ? L10n.T("已连接书伴模型 · 生成双人对谈文稿") : L10n.T("未接书伴模型 · 将用本机离线摘要成稿"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            VerticalAlignment = VerticalAlignment.Center,
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var footerLeft = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center, Children = { hostVoiceBtn, brewRing, statusNote } };

        Button? cancelBtn = null;
        Button? startBtn = null;

        async Task RunGenerateInsideSheetAsync()
        {
            if (isBrewing) return;
            if (selectedBookIds.Count == 0 && chosenKind != StudioKind.VocabRadio && allBooks.Length > 0)
            {
                statusNote.Text = L10n.T("请先点选至少一本参考书");
                statusNote.Foreground = ThemeHelper.Brush(p.Danger);
                return;
            }

            isBrewing = true;
            _library.Prefs.PodcastStudioVoiceStyle = voiceStyle;
            _library.SavePrefs();

            hostVoiceBtn.Visibility = Visibility.Collapsed;
            brewRing.Visibility = Visibility.Visible;
            brewRing.IsActive = true;
            statusNote.Foreground = ThemeHelper.Brush(p.T2);
            statusNote.Text = _library.Companion.IsConfigured
                ? L10n.T("正在提取已读章节与划线，生成双人对谈文稿…")
                : L10n.T("正在整理已读内容，生成本机书房电台文稿…");
            if (cancelBtn is not null) cancelBtn.IsEnabled = false;
            if (startBtn is not null)
            {
                startBtn.IsEnabled = false;
                startBtn.Content = L10n.T("正在生成…");
            }

            try
            {
                var created = await _library.Podcasts.GenerateStudioIssueAsync(
                    chosenKind,
                    selectedBookIds.ToArray(),
                    durationMin,
                    string.IsNullOrWhiteSpace(topicBox.Text) ? null : topicBox.Text.Trim(),
                    noSpoiler: noSpoiler,
                    voiceStyle: voiceStyle);

                dlgRef?.Hide();
                OpenIssueAt(created.Id, 0, autoPlay: true);
                _shelf.RefreshBooks();
            }
            catch (Exception ex)
            {
                isBrewing = false;
                brewRing.IsActive = false;
                brewRing.Visibility = Visibility.Collapsed;
                hostVoiceBtn.Visibility = Visibility.Visible;
                statusNote.Text = UserErrorFormatter.Format(ex, "生成失败，请稍后重试");
                statusNote.Foreground = ThemeHelper.Brush(p.Danger);
                if (cancelBtn is not null) cancelBtn.IsEnabled = true;
                if (startBtn is not null)
                {
                    startBtn.IsEnabled = true;
                    startBtn.Content = L10n.T("开始生成");
                }
            }
        }

        cancelBtn = YYChrome.MakeDialogButton(L10n.T("取消"), () => { if (!isBrewing) dlgRef?.Hide(); }, dark, _library.Prefs.Tint, "secondary", height: 30, horizontalPadding: 14);
        startBtn = YYChrome.MakeDialogButton(L10n.T("开始生成"), () => _ = RunGenerateInsideSheetAsync(), dark, _library.Prefs.Tint, "dark", height: 30, horizontalPadding: 16);

        var bottomBar = new Grid { Padding = new Thickness(20, 2, 20, 16), ColumnSpacing = 10 };
        bottomBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bottomBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        bottomBar.Children.Add(footerLeft);
        var rightActs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { cancelBtn, startBtn } };
        Grid.SetColumn(rightActs, 1);
        bottomBar.Children.Add(rightActs);

        var sheetStack = new StackPanel { Spacing = 0, Children = { topHead, columnsGrid, bottomBar } };
        if (_shelf.WindowXamlRoot is not { } xr) return;
        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 720, sheetStack, maxHeight: 760, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    // ---------- 5. PodcastAddSheet（500×420 无框暖纸弹窗 1:1 PodcastAddSheet.swift） ----------

    public async Task ShowAddPodcastSheetAsync(string initialQuery = "")
    {
        bool dark = ThemeHelper.IsDark(_shelf.WindowXamlRoot?.Content is FrameworkElement fe ? fe.ActualTheme : ElementTheme.Light);
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily(YYFontFamily.Serif.WindowsFamily());

        var subscribedFeeds = _library.Podcasts.GetChannels().Select(c => c.FeedUrl).ToHashSet(StringComparer.OrdinalIgnoreCase);
        ContentDialog? dlgRef = null;
        bool busyAdding = false;

        var root = new StackPanel { Spacing = 0 };

        // 1. Songti Header + Subtitle + aligned porcelain × button
        var topHead = new Grid { Padding = new Thickness(20, 16, 20, 12), ColumnSpacing = 8 };
        topHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var headTitles = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        headTitles.Children.Add(new TextBlock { Text = L10n.T("添加节目"), FontFamily = serif, FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
        headTitles.Children.Add(new TextBlock { Text = L10n.T("搜索播客目录、粘贴单集链接或导入本地音频"), FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(0, 0, 0, 2) });
        topHead.Children.Add(headTitles);

        var closeBtn = YYChrome.MakeDialogCloseButton(() => dlgRef?.Hide(), dark);
        Grid.SetColumn(closeBtn, 1);
        topHead.Children.Add(closeBtn);
        root.Children.Add(topHead);

        // 2. Recessed matte command input with clear button + `Ctrl+V` / `放入收听台` dark pill
        var queryBox = new TextBox
        {
            Text = initialQuery,
            PlaceholderText = L10n.T("搜节目名，或贴 RSS / 单集网页 / 音频链接…"),
            FontSize = 13,
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            VerticalAlignment = VerticalAlignment.Center,
            Padding = new Thickness(0, 6, 0, 4),
        };
        YYChrome.StripTextBoxChrome(queryBox);

        if (string.IsNullOrWhiteSpace(initialQuery))
        {
            try
            {
                var dpv = Clipboard.GetContent();
                if (dpv.Contains(StandardDataFormats.Text))
                {
                    string clip = (await dpv.GetTextAsync()).Trim();
                    if (LooksLikePodcastUrl(clip) && !clip.Contains('\n') && clip.Length < 400)
                    {
                        queryBox.Text = clip;
                    }
                }
            }
            catch { }
        }

        var leadIcon = new ContentPresenter
        {
            VerticalAlignment = VerticalAlignment.Center,
            Content = YYIcons.Make(LooksLikePodcastUrl(queryBox.Text) ? "link-chain" : "search", 12.5, ThemeHelper.Brush(p.T3)),
        };
        var clearBtn = new Button
        {
            Width = 18,
            Height = 18,
            MinWidth = 18,
            MinHeight = 18,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(9),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Visibility = string.IsNullOrEmpty(queryBox.Text) ? Visibility.Collapsed : Visibility.Visible,
            Content = YYIcons.Make("xmark", 9, ThemeHelper.Brush(p.T3)),
        };

        var rightActionHost = new ContentControl { VerticalAlignment = VerticalAlignment.Center };
        var statusTb = new TextBlock
        {
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(tint.Accent),
            Visibility = Visibility.Collapsed,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(22, 8, 22, 0),
        };
        var resultsStack = new StackPanel { Spacing = 0 };

        void RenderHitRows(IReadOnlyList<PodcastSearchHitDto> hits)
        {
            for (int i = 0; i < hits.Count; i++)
            {
                if (i > 0) resultsStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line), Margin = new Thickness(14, 0, 14, 0) });
                var hit = hits[i];
                bool added = subscribedFeeds.Contains(hit.FeedUrl);

                var row = new Grid { Padding = new Thickness(14, 9, 14, 9), ColumnSpacing = 11 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                row.Children.Add(BuildShowMark(hit.Title, hit.ArtworkUrl, isStudio: false, 34, p, tint));

                var meta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
                meta.Children.Add(new TextBlock { Text = hit.Title, FontSize = 13, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                string sub = string.Join(" · ", new[] { hit.Author, hit.Genre }.Where(x => !string.IsNullOrWhiteSpace(x)));
                meta.Children.Add(new TextBlock { Text = sub, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), MaxLines = 1, TextTrimming = TextTrimming.CharacterEllipsis });
                Grid.SetColumn(meta, 1);
                row.Children.Add(meta);

                if (added)
                {
                    var addedTb = new TextBlock { Text = L10n.T("已订阅"), FontSize = 11, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                    Grid.SetColumn(addedTb, 2);
                    row.Children.Add(addedTb);
                }
                else
                {
                    var subBtn = MakePaperPill(L10n.T("订阅"), accent: false, p, tint);
                    subBtn.Height = 25;
                    string feedUrl = hit.FeedUrl;
                    string showTitle = hit.Title;
                    subBtn.Click += async (_, _) =>
                    {
                        subBtn.IsEnabled = false;
                        subBtn.Content = L10n.T("订阅中…");
                        try
                        {
                            await _library.Podcasts.AddUrlOrFeedAsync(feedUrl, putLatestOnDesk: true);
                            subscribedFeeds.Add(feedUrl);
                            subBtn.Content = L10n.T("已订阅");
                            statusTb.Text = $"已订阅《{showTitle}》，最新一期已加入收听台";
                            statusTb.Foreground = ThemeHelper.Brush(p.Ok);
                            statusTb.Visibility = Visibility.Visible;
                            _shelf.RefreshBooks();
                        }
                        catch (Exception ex)
                        {
                            subBtn.IsEnabled = true;
                            subBtn.Content = L10n.T("订阅");
                            statusTb.Text = UserErrorFormatter.Format(ex, "订阅失败，请检查网络后重试");
                            statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                            statusTb.Visibility = Visibility.Visible;
                        }
                    };
                    Grid.SetColumn(subBtn, 2);
                    row.Children.Add(subBtn);
                }
                resultsStack.Children.Add(row);
            }
        }

        void RenderEmptyGuide()
        {
            resultsStack.Children.Clear();
            var guide = new StackPanel { Spacing = 10, Padding = new Thickness(16, 14, 16, 12) };
            guide.Children.Add(new TextBlock { Text = L10n.T("三种添加方式"), FontFamily = serif, FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });

            (string Icon, string Lead, string Detail)[] hints =
            [
                ("grid-all", L10n.T("搜节目名"), L10n.T("直连公开播客目录找到 RSS，回车即可搜索并一键订阅。")),
                ("link-chain", L10n.T("粘贴单集链接"), L10n.T("支持小宇宙、Apple Podcasts、网页或音频直链，不强迫订阅整档节目。")),
                ("wave", L10n.T("导入 OPML / 音频"), L10n.T("一键迁入现有订阅或本地 .mp3 / .m4a 讲座录音，零未读红点焦虑。")),
            ];
            foreach (var (ic, lead, det) in hints)
            {
                var hr = new Grid { ColumnSpacing = 10 };
                hr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
                hr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                hr.Children.Add(new Border
                {
                    Width = 24,
                    Height = 24,
                    CornerRadius = new CornerRadius(7),
                    Background = ThemeHelper.Brush(p.Inset),
                    VerticalAlignment = VerticalAlignment.Top,
                    Child = YYIcons.Make(ic, 12.5, ThemeHelper.Brush(p.T2)),
                });
                var hText = new StackPanel { Spacing = 2 };
                hText.Children.Add(new TextBlock { Text = lead, FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = ThemeHelper.Brush(p.T1) });
                hText.Children.Add(new TextBlock { Text = det, FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3), TextWrapping = TextWrapping.Wrap, LineHeight = 17 });
                Grid.SetColumn(hText, 1);
                hr.Children.Add(hText);
                guide.Children.Add(hr);
            }
            resultsStack.Children.Add(guide);

            _ = Task.Run(async () =>
            {
                var charts = await _library.Podcasts.FetchItunesTopChartsAsync();
                _shelf.DispatcherQueue.TryEnqueue(() =>
                {
                    if (_disposed) return;
                    if (!string.IsNullOrWhiteSpace(queryBox.Text) && !LooksLikePodcastUrl(queryBox.Text)) return;
                    if (resultsStack.Children.Count <= 1 && charts.Count > 0)
                    {
                        resultsStack.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });
                        var chartHead = new Grid { Padding = new Thickness(14, 10, 14, 4) };
                        chartHead.Children.Add(new TextBlock { Text = L10n.T("公开精选榜"), FontFamily = serif, FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
                        resultsStack.Children.Add(chartHead);
                        RenderHitRows(charts.Take(4).ToArray());
                    }
                });
            });
        }

        async Task SubmitQueryAsync()
        {
            string q = queryBox.Text.Trim();
            if (string.IsNullOrEmpty(q) || busyAdding) { RenderEmptyGuide(); return; }

            if (LooksLikePodcastUrl(q))
            {
                busyAdding = true;
                UpdateCommandRightSlot();
                statusTb.Text = L10n.T("正在解析链接并获取节目…");
                statusTb.Foreground = ThemeHelper.Brush(tint.Accent);
                statusTb.Visibility = Visibility.Visible;
                try
                {
                    var (_, single) = await _library.Podcasts.AddUrlOrFeedAsync(q, putLatestOnDesk: true);
                    if (single is not null) OpenIssueAt(single.Id);
                    _shelf.RefreshBooks();
                    _shelf.ShowToast(L10n.T("已加入收听台"), canUndo: false);
                    dlgRef?.Hide();
                }
                catch (Exception ex)
                {
                    statusTb.Text = UserErrorFormatter.Format(ex, "解析失败，请确认链接有效后重试");
                    statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                }
                finally
                {
                    busyAdding = false;
                    UpdateCommandRightSlot();
                }
                return;
            }

            resultsStack.Children.Clear();
            var searchingSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 72, 0, 72) };
            searchingSp.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true });
            searchingSp.Children.Add(new TextBlock { Text = L10n.T("正在搜索播客目录…"), FontSize = 12.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center });
            resultsStack.Children.Add(searchingSp);

            var hits = await _library.Podcasts.SearchItunesAsync(q);
            resultsStack.Children.Clear();
            if (hits.Count == 0)
            {
                statusTb.Text = L10n.T("未找到匹配的公开播客，也可以直接粘贴节目的 RSS 链接。");
                statusTb.Foreground = ThemeHelper.Brush(p.T3);
                statusTb.Visibility = Visibility.Visible;
                RenderEmptyGuide();
                return;
            }

            statusTb.Visibility = Visibility.Collapsed;
            var hitHead = new Grid { Padding = new Thickness(14, 11, 14, 5) };
            hitHead.Children.Add(new TextBlock { Text = L10n.T("搜索结果"), FontFamily = serif, FontSize = 13.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1) });
            hitHead.Children.Add(new TextBlock { Text = $"{hits.Count} 档节目", FontSize = 11, Foreground = ThemeHelper.Brush(p.T3), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center });
            resultsStack.Children.Add(hitHead);
            RenderHitRows(hits);
        }

        void UpdateCommandRightSlot()
        {
            string q = queryBox.Text.Trim();
            bool isUrl = LooksLikePodcastUrl(q);
            leadIcon.Content = YYIcons.Make(isUrl ? "link-chain" : "search", 12.5, ThemeHelper.Brush(isUrl ? tint.Accent : p.T3));
            clearBtn.Visibility = string.IsNullOrEmpty(q) ? Visibility.Collapsed : Visibility.Visible;

            if (isUrl)
            {
                var putBtn = YYChrome.MakeDialogButton(busyAdding ? L10n.T("解析中…") : L10n.T("加入收听台"), () => _ = SubmitQueryAsync(), dark, _library.Prefs.Tint, "dark", height: 24, horizontalPadding: 11);
                putBtn.FontSize = 11.5;
                putBtn.IsEnabled = !busyAdding;
                rightActionHost.Content = putBtn;
            }
            else
            {
                var pasteBtn = new Button
                {
                    Content = "Ctrl+V",
                    Height = 20,
                    MinHeight = 20,
                    Padding = new Thickness(6, 0, 6, 0),
                    CornerRadius = new CornerRadius(5),
                    FontSize = 10,
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Background = ThemeHelper.Brush(p.Card),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(0.5),
                    UseSystemFocusVisuals = false,
                };
                ToolTipService.SetToolTip(pasteBtn, L10n.T("粘贴剪贴板链接"));
                pasteBtn.Click += async (_, _) =>
                {
                    try
                    {
                        var dpv = Clipboard.GetContent();
                        if (dpv.Contains(StandardDataFormats.Text))
                        {
                            queryBox.Text = (await dpv.GetTextAsync()).Trim();
                            queryBox.Focus(FocusState.Programmatic);
                        }
                    }
                    catch { }
                };
                rightActionHost.Content = pasteBtn;
            }
        }

        clearBtn.Click += (_, _) =>
        {
            queryBox.Text = "";
            statusTb.Visibility = Visibility.Collapsed;
            RenderEmptyGuide();
            queryBox.Focus(FocusState.Programmatic);
        };
        queryBox.TextChanged += (_, _) => UpdateCommandRightSlot();
        queryBox.KeyDown += async (_, ke) =>
        {
            if (ke.Key == VirtualKey.Enter) { ke.Handled = true; await SubmitQueryAsync(); }
        };
        UpdateCommandRightSlot();

        var searchBarGrid = new Grid { Height = 36, Padding = new Thickness(12, 0, 10, 0), ColumnSpacing = 8 };
        searchBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        searchBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchBarGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        searchBarGrid.Children.Add(leadIcon);
        Grid.SetColumn(queryBox, 1);
        searchBarGrid.Children.Add(queryBox);
        Grid.SetColumn(clearBtn, 2);
        searchBarGrid.Children.Add(clearBtn);
        Grid.SetColumn(rightActionHost, 3);
        searchBarGrid.Children.Add(rightActionHost);

        var searchBarBorder = new Border
        {
            Margin = new Thickness(20, 0, 20, 0),
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(dark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(255, 236, 234, 227)),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = searchBarGrid,
        };
        queryBox.GotFocus += (_, _) => { searchBarBorder.BorderBrush = ThemeHelper.Brush(tint.Edge); searchBarBorder.BorderThickness = new Thickness(0.75); };
        queryBox.LostFocus += (_, _) => { searchBarBorder.BorderBrush = ThemeHelper.Brush(p.Line); searchBarBorder.BorderThickness = new Thickness(0.5); };
        root.Children.Add(searchBarBorder);
        root.Children.Add(statusTb);

        // 3. Pure-white PodcastStationeryCard results / empty guide
        RenderEmptyGuide();
        root.Children.Add(new Border
        {
            Margin = new Thickness(20, 12, 20, 0),
            Height = 236,
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Child = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
                Content = resultsStack,
            },
        });

        // 4. Quiet Homepage-matched footer pills
        var footGrid = new Grid { Padding = new Thickness(20, 12, 20, 16) };
        var footPills = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };

        var opmlBtn = MakePaperPill(L10n.T("导入 OPML"), accent: false, p, tint);
        opmlBtn.Height = 28;
        opmlBtn.Click += async (_, _) =>
        {
            string? path = await NativePickerHelper.PickSingleFileAsync(_shelf.OwnerWindow, [".opml", ".xml"]);
            if (string.IsNullOrEmpty(path)) return;
            statusTb.Text = L10n.T("正在批量导入 OPML 订阅源…");
            statusTb.Foreground = ThemeHelper.Brush(tint.Accent);
            statusTb.Visibility = Visibility.Visible;
            try
            {
                int cnt = await _library.Podcasts.ImportOpmlAsync(path);
                statusTb.Text = $"已导入 {cnt} 档播客订阅";
                _shelf.RefreshBooks();
            }
            catch (Exception ex)
            {
                statusTb.Text = UserErrorFormatter.Format(ex, "OPML 导入失败，请确认文件格式完整");
                statusTb.Foreground = ThemeHelper.Brush(p.Danger);
            }
        };

        var localAudioBtn = MakePaperPill(L10n.T("本地音频"), accent: false, p, tint);
        localAudioBtn.Height = 28;
        localAudioBtn.Click += async (_, _) =>
        {
            string? path = await NativePickerHelper.PickSingleFileAsync(_shelf.OwnerWindow, [".mp3", ".m4a", ".wav", ".flac"]);
            if (string.IsNullOrEmpty(path)) return;
            try
            {
                var iss = await _library.Podcasts.ImportLocalAudioAsync(path);
                dlgRef?.Hide();
                OpenIssueAt(iss.Id);
                _shelf.RefreshBooks();
            }
            catch (Exception ex)
            {
                statusTb.Text = UserErrorFormatter.Format(ex, "导入本地音频失败，请确认文件完整后重试");
                statusTb.Foreground = ThemeHelper.Brush(p.Danger);
                statusTb.Visibility = Visibility.Visible;
            }
        };

        footPills.Children.Add(opmlBtn);
        footPills.Children.Add(localAudioBtn);
        footGrid.Children.Add(footPills);
        footGrid.Children.Add(new TextBlock
        {
            Text = L10n.T("粘贴链接收单集 · 本地音频自动匹配同名 .srt/.vtt/.lrc 字幕"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        });
        root.Children.Add(footGrid);

        if (_shelf.WindowXamlRoot is not { } xr) return;
        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 500, root, maxHeight: 460, tint: _library.Prefs.Tint);
        if (!string.IsNullOrWhiteSpace(initialQuery) && !LooksLikePodcastUrl(initialQuery))
            _ = SubmitQueryAsync();

        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
    }

    // ---------- Shared Visual & Literary Formatting Helpers ----------

    private static bool LooksLikePodcastUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return false;
        string t = raw.Trim();
        return t.StartsWith("http://", StringComparison.OrdinalIgnoreCase)
            || t.StartsWith("https://", StringComparison.OrdinalIgnoreCase)
            || t.Contains("xiaoyuzhou", StringComparison.OrdinalIgnoreCase)
            || t.Contains("podcasts.apple.com", StringComparison.OrdinalIgnoreCase)
            || t.Contains(".xml", StringComparison.OrdinalIgnoreCase)
            || t.Contains("/feed", StringComparison.OrdinalIgnoreCase);
    }

    private static string StudioKindTitle(StudioKind kind) => kind switch
    {
        StudioKind.WeeklyDigest => L10n.T("书房周刊"),
        StudioKind.BookGuide => L10n.T("难书导读"),
        StudioKind.Roundtable => L10n.T("跨书圆桌"),
        StudioKind.VocabRadio => L10n.T("生词外语"),
        _ => L10n.T("书房电台"),
    };

    private static string TrackLabel(PodcastTrack track, PodcastIssue? issue = null)
    {
        bool isEnglish = issue is null
            || !(issue.Language ?? "").StartsWith("zh", StringComparison.OrdinalIgnoreCase)
            || issue.StudioKind == StudioKind.VocabRadio
            || issue.Fidelity == PodcastFidelity.L3CrossLingual;
        return track switch
        {
            PodcastTrack.Dub => L10n.T("原声线中文"),
            PodcastTrack.Coach => L10n.T("双语助教"),
            _ => isEnglish ? L10n.T("英文原声") : L10n.T("原声"),
        };
    }

    private static Border BuildTrackSegmentedControl(
        PodcastTrack current,
        bool compact,
        YYPalette p,
        YYTintColors tint,
        Action<PodcastTrack> onSelect,
        bool isEnglish = true)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        (PodcastTrack Tr, string Label)[] opts =
        [
            (PodcastTrack.Original, compact ? L10n.T("原声") : (isEnglish ? L10n.T("英文原声") : L10n.T("原声"))),
            (PodcastTrack.Dub, L10n.T("原声线中文")),
            (PodcastTrack.Coach, compact ? L10n.T("双语") : L10n.T("双语助教")),
        ];
        foreach (var (tr, lbl) in opts)
        {
            bool on = current == tr;
            var b = new Button
            {
                Content = lbl,
                Height = 22,
                MinHeight = 22,
                Padding = new Thickness(compact ? 7 : 8.5, 0, compact ? 7 : 8.5, 0),
                CornerRadius = new CornerRadius(11),
                FontSize = compact ? 10.5 : 11,
                FontWeight = on ? FontWeights.SemiBold : FontWeights.Medium,
                Foreground = ThemeHelper.Brush(on ? p.T1 : p.T3),
                Background = on ? ThemeHelper.Brush(p.Card) : new SolidColorBrush(Colors.Transparent),
                BorderBrush = on ? ThemeHelper.Brush(p.Line) : null,
                BorderThickness = new Thickness(on ? 0.5 : 0),
                UseSystemFocusVisuals = false,
            };
            var next = tr;
            b.Click += (_, _) => onSelect(next);
            row.Children.Add(b);
        }

        return new Border
        {
            CornerRadius = new CornerRadius(13),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Padding = new Thickness(2),
            Child = row,
        };
    }

    private static Border BuildShowMark(string title, string? artworkUrl, bool isStudio, double size, YYPalette p, YYTintColors tint)
    {
        double radius = Math.Round(size * 0.26, 1);
        if (isStudio)
        {
            return new Border
            {
                Width = size,
                Height = size,
                CornerRadius = new CornerRadius(radius),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                Child = YYIcons.Make("book-open", Math.Max(10, size * 0.5), ThemeHelper.Brush(p.T2)),
            };
        }

        if (!string.IsNullOrWhiteSpace(artworkUrl) && Uri.TryCreate(artworkUrl, UriKind.Absolute, out var artUri))
        {
            return new Border
            {
                Width = size,
                Height = size,
                CornerRadius = new CornerRadius(radius),
                Background = ThemeHelper.Brush(p.Inset),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(0.5),
                Child = new Image
                {
                    Source = new BitmapImage(artUri) { DecodePixelWidth = Math.Max(36, (int)Math.Ceiling(size * 2)) },
                    Stretch = Stretch.UniformToFill,
                },
            };
        }

        Color[] palette =
        [
            Color.FromArgb(255, 198, 126, 58),
            Color.FromArgb(255, 74, 118, 92),
            Color.FromArgb(255, 86, 98, 142),
            Color.FromArgb(255, 168, 84, 78),
            Color.FromArgb(255, 124, 102, 78),
        ];
        int hash = 0;
        foreach (char ch in title) hash = unchecked(hash * 31 + ch);
        var bg = palette[Math.Abs(hash) % palette.Length];
        string glyph = ExtractMonogram(title);

        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(radius),
            Background = ThemeHelper.Brush(bg),
            Child = new TextBlock
            {
                Text = glyph,
                FontSize = Math.Max(9.5, size * (glyph.Length > 1 ? 0.38 : 0.46)),
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(Colors.White),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            },
        };
    }

    private static string ExtractMonogram(string title)
    {
        string trimmed = (title ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return "播";
        foreach (char ch in trimmed)
        {
            if (ch >= 0x4E00 && ch <= 0x9FFF) return ch.ToString();
        }
        var words = trimmed.Split([' ', '-', '_'], StringSplitOptions.RemoveEmptyEntries);
        if (words.Length >= 2 && char.IsLetter(words[0][0]) && char.IsLetter(words[1][0]))
            return $"{char.ToUpperInvariant(words[0][0])}{char.ToUpperInvariant(words[1][0])}";
        return char.ToUpperInvariant(trimmed[0]).ToString();
    }

    /// <summary>
    /// Formats a Chinese literary date matching <c>PodcastFormat.editorialDate()</c>
    /// (e.g. <c>十一月廿五日 · 星期三</c>).
    /// </summary>
    private static string FormatChineseLiteraryDate(DateTime dt)
    {
        string[] months = ["", "一月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "十一月", "十二月"];
        string[] digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"];
        int d = Math.Clamp(dt.Day, 1, 31);
        string dayStr = d switch
        {
            10 => "十",
            20 => "二十",
            30 => "三十",
            < 10 => digits[d],
            < 20 => "十" + digits[d - 10],
            < 30 => "廿" + digits[d - 20],
            _ => "卅" + digits[d - 30],
        };
        string[] wkNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"];
        return $"{months[Math.Clamp(dt.Month, 1, 12)]}{dayStr}日 · {wkNames[(int)dt.DayOfWeek]}";
    }

    private static Button MakeCompactTextButton(string label, YYPalette p) => new()
    {
        Content = label,
        Height = 26,
        MinHeight = 26,
        MinWidth = 0,
        Padding = new Thickness(5, 0, 5, 0),
        CornerRadius = new CornerRadius(6),
        FontSize = 11,
        FontWeight = FontWeights.Medium,
        Foreground = ThemeHelper.Brush(p.T2),
        Background = new SolidColorBrush(Colors.Transparent),
        BorderThickness = new Thickness(0),
        UseSystemFocusVisuals = false,
    };

    private static Button MakeCircleIconButton(string icon, string tooltip, YYPalette p, bool showDot = false, YYTintColors? tint = null)
    {
        var grid = new Grid();
        grid.Children.Add(YYIcons.Make(icon, 13, ThemeHelper.Brush(p.T1)));
        if (showDot && tint is YYTintColors tc)
        {
            grid.Children.Add(new Border
            {
                Width = 6,
                Height = 6,
                CornerRadius = new CornerRadius(3),
                Background = ThemeHelper.Brush(tc.Accent),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(0, 4, 4, 0),
            });
        }

        var b = new Button
        {
            Width = 32,
            Height = 32,
            Padding = new Thickness(0),
            CornerRadius = new CornerRadius(6),
            Background = ThemeHelper.Brush(p.Card),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(1),
            UseSystemFocusVisuals = false,
            Content = grid,
        };
        ToolTipService.SetToolTip(b, tooltip);
        return b;
    }

    private static Button MakePaperPill(string text, bool accent, YYPalette p, YYTintColors tint) => new()
    {
        Style = (Style)Application.Current.Resources[accent ? "YYFluentAccentButtonStyle" : "YYFluentButtonStyle"],
        Content = text,
        Height = 28,
        MinHeight = 28,
        Padding = new Thickness(11, 0, 11, 0),
        CornerRadius = new CornerRadius(8),
        FontSize = 11.5,
        FontWeight = accent ? FontWeights.Medium : FontWeights.Normal,
        Foreground = ThemeHelper.Brush(accent ? tint.Accent : p.T1),
        Background = ThemeHelper.Brush(p.Card),
        BorderBrush = ThemeHelper.Brush(accent ? tint.Edge : p.Line),
        BorderThickness = new Thickness(1),
        UseSystemFocusVisuals = false,
    };

    private string? _downloadingAudioIssueId;

    private async Task DownloadIssueAudioWithToastAsync(PodcastIssue issue)
    {
        if (string.Equals(_downloadingAudioIssueId, issue.Id, StringComparison.Ordinal)) return;
        _downloadingAudioIssueId = issue.Id;
        _shelf.RefreshCurrentSubPage();
        try
        {
            await _library.Podcasts.DownloadEpisodeAudioAsync(issue);
            _shelf.ShowToast(L10n.T("已下载离线音频"), canUndo: false);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "下载音频失败，请检查网络后重试"), canUndo: false);
        }
        finally
        {
            if (string.Equals(_downloadingAudioIssueId, issue.Id, StringComparison.Ordinal))
                _downloadingAudioIssueId = null;
            _shelf.RefreshCurrentSubPage();
        }
    }

    private async Task ShowPodcastExportDialogAsync(PodcastIssue issue, bool hasTranscriptHint)
    {
        if (_shelf.WindowXamlRoot is not { } xr) return;
        bool hasDownloadedAudio = _library.Podcasts.IsAudioDownloaded(issue);
        bool hasAudio = hasDownloadedAudio || !string.IsNullOrWhiteSpace(issue.AudioUrl);
        bool hasSub = hasTranscriptHint;
        if (!hasSub)
        {
            try { hasSub = _library.Core.PodcastTranscript(issue.Id).Length > 0; } catch { }
        }
        if (!hasAudio && !hasSub) return;

        bool audioNeedsDownload = hasAudio && !hasDownloadedAudio;
        bool canBoth = hasAudio && hasSub;
        bool canAudioOnly = hasAudio;
        bool canLrcOnly = hasSub;

        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var uiQueue = _shelf.OwnerWindow.DispatcherQueue;

        Color jadeFg = dark ? Color.FromArgb(255, 110, 208, 154) : Color.FromArgb(255, 45, 130, 86);
        Color jadeBg = dark ? Color.FromArgb(41, 93, 187, 136) : Color.FromArgb(255, 234, 245, 239);
        Color jadeBorder = Color.FromArgb(115, jadeFg.R, jadeFg.G, jadeFg.B);
        Color ringIdleColor = Color.FromArgb(115, p.T3.R, p.T3.G, p.T3.B);

        using var cts = new CancellationTokenSource();
        ContentDialog? dlgRef = null;
        Task<(string? AudioPath, string? LrcPath)>? exportTask = null;
        bool exportFinished = false;

        ChapterExportContent selectedContent = canBoth
            ? ChapterExportContent.AudioAndLrc
            : (canAudioOnly ? ChapterExportContent.AudioOnly : ChapterExportContent.LrcOnly);

        string audioExt = _library.Podcasts.ResolveAudioExtension(issue);
        string audioBadge = audioExt.TrimStart('.').ToUpperInvariant();
        if (string.IsNullOrWhiteSpace(audioBadge)) audioBadge = "MP3";
        string previewBase = ChapterAudioExporter.SanitizeFileName(issue.Title, issue.Id);

        string FormatPreviewNames(ChapterExportContent c) => c switch
        {
            ChapterExportContent.AudioOnly => previewBase + audioExt,
            ChapterExportContent.LrcOnly => previewBase + ".lrc",
            _ => $"{previewBase}{audioExt} · {previewBase}.lrc",
        };

        var previewFilesTb = new TextBlock
        {
            Text = FormatPreviewNames(selectedContent),
            FontSize = 11,
            FontFamily = new FontFamily("Consolas"),
            Foreground = ThemeHelper.Brush(p.T2),
            TextTrimming = TextTrimming.CharacterEllipsis,
            HorizontalAlignment = HorizontalAlignment.Right,
        };

        var optionSpecs = new (ChapterExportContent Kind, string Title, string Summary, bool Enabled, bool HasAudioBadge, bool HasLrcBadge)[]
        {
            (
                ChapterExportContent.AudioAndLrc,
                L10n.T("音频与字幕"),
                !canBoth
                    ? L10n.T("需同时有音频与字幕")
                    : (audioNeedsDownload ? L10n.T("将先下载音频后导出") : L10n.T("同时导出离线音频与同步字幕")),
                canBoth,
                true,
                true),
            (
                ChapterExportContent.AudioOnly,
                L10n.T("仅音频"),
                !canAudioOnly
                    ? L10n.T("该单集暂无音频")
                    : (audioNeedsDownload ? L10n.T("将先下载音频后导出") : L10n.T("仅导出本集音频文件")),
                canAudioOnly,
                true,
                false),
            (
                ChapterExportContent.LrcOnly,
                L10n.T("仅字幕"),
                !canLrcOnly ? L10n.T("尚无字幕") : L10n.T("仅导出带时间轴的同步字幕"),
                canLrcOnly,
                false,
                true),
        };

        var optionCards = new List<(ChapterExportContent Kind, Border Card, Border Radio, UIElement CheckIcon, List<TextBlock> BadgeTexts)>();

        void RefreshOptionCards()
        {
            foreach (var item in optionCards)
            {
                bool on = item.Kind == selectedContent;
                item.Card.Background = ThemeHelper.Brush(on ? jadeBg : p.Card);
                item.Card.BorderBrush = ThemeHelper.Brush(on ? jadeBorder : p.Line);
                item.Card.BorderThickness = new Thickness(on ? 1.0 : 0.5);
                item.Radio.Background = on ? ThemeHelper.Brush(jadeFg) : new SolidColorBrush(Colors.Transparent);
                item.Radio.BorderBrush = ThemeHelper.Brush(on ? jadeFg : ringIdleColor);
                item.CheckIcon.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
                foreach (var bt in item.BadgeTexts)
                    bt.Foreground = ThemeHelper.Brush(on ? jadeFg : p.T2);
            }
            previewFilesTb.Text = FormatPreviewNames(selectedContent);
        }

        var optionsStack = new StackPanel { Spacing = 8 };
        foreach (var spec in optionSpecs)
        {
            var checkGlyph = YYIcons.Make("checkmark", 10, new SolidColorBrush(Colors.White));
            checkGlyph.HorizontalAlignment = HorizontalAlignment.Center;
            checkGlyph.VerticalAlignment = VerticalAlignment.Center;
            var radioCircle = new Border
            {
                Width = 17,
                Height = 17,
                CornerRadius = new CornerRadius(9),
                BorderThickness = new Thickness(1.25),
                Child = checkGlyph,
                VerticalAlignment = VerticalAlignment.Center,
            };

            var textCol = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
            textCol.Children.Add(new TextBlock
            {
                Text = spec.Title,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = ThemeHelper.Brush(p.T1),
            });
            textCol.Children.Add(new TextBlock
            {
                Text = spec.Summary,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T2),
                TextTrimming = TextTrimming.CharacterEllipsis,
            });

            var badgesPanel = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                VerticalAlignment = VerticalAlignment.Center,
            };
            var badgeTexts = new List<TextBlock>();
            if (spec.HasAudioBadge)
            {
                var abTb = new TextBlock
                {
                    Text = audioBadge,
                    FontSize = 10,
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                };
                badgeTexts.Add(abTb);
                badgesPanel.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(p.Inset),
                    CornerRadius = new CornerRadius(5),
                    Padding = new Thickness(6, 2, 6, 2),
                    Child = abTb,
                });
            }
            if (spec.HasLrcBadge)
            {
                var lrcTb = new TextBlock
                {
                    Text = "LRC",
                    FontSize = 10,
                    FontFamily = new FontFamily("Consolas"),
                    FontWeight = FontWeights.Medium,
                    Foreground = ThemeHelper.Brush(p.T2),
                };
                badgeTexts.Add(lrcTb);
                badgesPanel.Children.Add(new Border
                {
                    Background = ThemeHelper.Brush(p.Inset),
                    CornerRadius = new CornerRadius(5),
                    Padding = new Thickness(6, 2, 6, 2),
                    Child = lrcTb,
                });
            }

            var rowGrid = new Grid { ColumnSpacing = 10 };
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(radioCircle, 0);
            Grid.SetColumn(textCol, 1);
            Grid.SetColumn(badgesPanel, 2);
            rowGrid.Children.Add(radioCircle);
            rowGrid.Children.Add(textCol);
            rowGrid.Children.Add(badgesPanel);

            var cardBorder = new Border
            {
                Background = ThemeHelper.Brush(p.Card),
                CornerRadius = new CornerRadius(11),
                Padding = new Thickness(12, 10, 12, 10),
                Opacity = spec.Enabled ? 1.0 : 0.45,
                Child = rowGrid,
            };

            var capturedKind = spec.Kind;
            var cardBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                IsEnabled = spec.Enabled,
                UseSystemFocusVisuals = false,
                Content = cardBorder,
            };
            cardBtn.Click += (_, _) =>
            {
                selectedContent = capturedKind;
                RefreshOptionCards();
            };

            optionCards.Add((spec.Kind, cardBorder, radioCircle, checkGlyph, badgeTexts));
            optionsStack.Children.Add(cardBtn);
        }
        RefreshOptionCards();

        var previewRowGrid = new Grid { ColumnSpacing = 8, Margin = new Thickness(2, 0, 2, 0) };
        previewRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        previewRowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var previewLabelTb = new TextBlock
        {
            Text = L10n.T("将保存为"),
            FontSize = 11,
            Foreground = ThemeHelper.Brush(p.T3),
        };
        Grid.SetColumn(previewLabelTb, 0);
        Grid.SetColumn(previewFilesTb, 1);
        previewRowGrid.Children.Add(previewLabelTb);
        previewRowGrid.Children.Add(previewFilesTb);

        var statusTb = new TextBlock
        {
            Text = L10n.T("正在导出…"),
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        };
        var bar = new ProgressBar
        {
            Minimum = 0,
            Maximum = 100,
            Value = 0,
            IsIndeterminate = true,
            Foreground = ThemeHelper.Brush(jadeFg),
            Background = ThemeHelper.Brush(p.Inset),
            HorizontalAlignment = HorizontalAlignment.Stretch,
        };

        var setupPanel = new StackPanel { Spacing = 12 };
        var progressPanel = new StackPanel { Spacing = 12, Visibility = Visibility.Collapsed };

        var setupCancelBtn = YYChrome.MakeDialogButton("取消", () =>
        {
            dlgRef?.Hide();
        }, dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 16);

        Button? startExportBtn = null;
        async Task BeginPickAndExportAsync()
        {
            if (startExportBtn is not null) startExportBtn.IsEnabled = false;
            try
            {
                string? folder = await NativePickerHelper.PickSingleFolderAsync(_shelf.OwnerWindow);
                if (string.IsNullOrWhiteSpace(folder) || cts.IsCancellationRequested)
                {
                    if (startExportBtn is not null) startExportBtn.IsEnabled = true;
                    return;
                }

                ChapterExportContent chosen = selectedContent;
                bool doAudio = chosen != ChapterExportContent.LrcOnly;
                bool doLrc = chosen != ChapterExportContent.AudioOnly;
                bool willDownload = doAudio && audioNeedsDownload;

                statusTb.Text = willDownload
                    ? L10n.T("正在下载并导出音频…")
                    : L10n.T("正在导出…");
                bar.IsIndeterminate = true;
                bar.Value = 0;
                setupPanel.Visibility = Visibility.Collapsed;
                progressPanel.Visibility = Visibility.Visible;

                IProgress<double>? dlProgress = willDownload
                    ? new Progress<double>(frac =>
                    {
                        uiQueue?.TryEnqueue(() =>
                        {
                            int pct = Math.Clamp((int)Math.Round(frac * 100), 0, 100);
                            statusTb.Text = L10n.Tr($"正在下载音频（{pct}%）…", $"Downloading audio ({pct}%)…");
                            bar.IsIndeterminate = false;
                            bar.Value = pct;
                        });
                    })
                    : null;

                exportTask = _library.Podcasts.ExportEpisodeToFolderAsync(
                    issue,
                    folder,
                    exportAudio: doAudio,
                    exportLrc: doLrc,
                    includeSpeaker: true,
                    includeTranslation: true,
                    enhanced: false,
                    downloadProgress: dlProgress,
                    ct: cts.Token);

                _ = exportTask.ContinueWith(t =>
                {
                    uiQueue?.TryEnqueue(() =>
                    {
                        exportFinished = true;
                        bool canceled = t.IsCanceled || cts.IsCancellationRequested;
                        try { dlgRef?.Hide(); } catch { }
                        if (canceled) return;
                        if (t.IsFaulted)
                        {
                            var ex = t.Exception?.GetBaseException() ?? t.Exception;
                            _shelf.ShowToast(UserErrorFormatter.Format(ex ?? new Exception(), "导出失败，请稍后重试"), canUndo: false);
                        }
                        else
                        {
                            string toast = chosen switch
                            {
                                ChapterExportContent.AudioOnly => L10n.T("已导出音频"),
                                ChapterExportContent.LrcOnly => L10n.T("已导出 LRC 字幕"),
                                _ => L10n.T("已导出音频与 LRC 字幕"),
                            };
                            _shelf.ShowToast(toast, canUndo: false);
                            if (willDownload)
                                _shelf.RefreshCurrentSubPage();
                        }
                    });
                }, TaskScheduler.Default);
            }
            catch (Exception ex)
            {
                if (startExportBtn is not null) startExportBtn.IsEnabled = true;
                _shelf.ShowToast(UserErrorFormatter.Format(ex, "导出失败，请稍后重试"), canUndo: false);
            }
        }

        startExportBtn = YYChrome.MakeDialogButton("选择文件夹并导出", () =>
        {
            _ = BeginPickAndExportAsync();
        }, dark, _library.Prefs.Tint, "primary", height: 32, horizontalPadding: 16);

        setupPanel.Children.Add(optionsStack);
        setupPanel.Children.Add(previewRowGrid);
        setupPanel.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 4, 0, 0),
            Children = { setupCancelBtn, startExportBtn },
        });

        var progressCancelBtn = YYChrome.MakeDialogButton("取消", () =>
        {
            try { cts.Cancel(); } catch { }
            dlgRef?.Hide();
        }, dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 18);

        progressPanel.Children.Add(statusTb);
        progressPanel.Children.Add(bar);
        progressPanel.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { progressCancelBtn },
        });

        var body = new StackPanel { Spacing = 12, Padding = new Thickness(20, 16, 20, 16) };
        body.Children.Add(YYChrome.MakeDialogHeader("导出音频与字幕", issue.Title, () =>
        {
            if (!exportFinished)
                try { cts.Cancel(); } catch { }
            dlgRef?.Hide();
        }, dark, titleSize: 15));
        body.Children.Add(setupPanel);
        body.Children.Add(progressPanel);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 440, body, tint: _library.Prefs.Tint);
        dlgRef.Closed += (_, _) =>
        {
            if (!exportFinished)
                try { cts.Cancel(); } catch { }
        };

        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
        if (exportTask is not null)
        {
            try { await exportTask; } catch { }
        }
    }

    private static string FormatBytesBrief(long bytes)
    {
        if (bytes < 1024) return $"{bytes} B";
        if (bytes < 1024 * 1024) return $"{bytes / 1024.0:0.0} KB";
        if (bytes < 1024L * 1024 * 1024) return $"{bytes / (1024.0 * 1024):0.1} MB";
        return $"{bytes / (1024.0 * 1024 * 1024):0.2} GB";
    }

    private async Task ShowPodcastDownloadsManagerDialogAsync()
    {
        if (_shelf.WindowXamlRoot is not { } xr) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        Color jadeFg = dark ? Color.FromArgb(255, 110, 208, 154) : Color.FromArgb(255, 45, 130, 86);
        Color jadeBg = dark ? Color.FromArgb(41, 93, 187, 136) : Color.FromArgb(255, 234, 245, 239);
        ContentDialog? dlgRef = null;
        (PodcastIssue Issue, bool HasTranscript)? exportAfterClose = null;

        var listHost = new StackPanel { Spacing = 8 };
        var summaryTb = new TextBlock { FontSize = 11.5, Foreground = ThemeHelper.Brush(p.T3) };

        void RebuildList()
        {
            listHost.Children.Clear();
            var items = _library.Podcasts.ListDownloadedEpisodes();
            int audioCount = items.Count(x => x.HasAudio);
            long totalBytes = items.Where(x => x.HasAudio).Sum(x => x.Bytes);
            int transcriptCount = items.Count(x => x.HasTranscript);

            if (items.Count == 0)
            {
                summaryTb.Text = L10n.T("暂无已下载音频或转写字幕");
                listHost.Children.Add(new TextBlock
                {
                    Text = L10n.T("暂无已下载音频或转写字幕"),
                    FontSize = 13,
                    Foreground = ThemeHelper.Brush(p.T3),
                    Margin = new Thickness(0, 12, 0, 12),
                    HorizontalAlignment = HorizontalAlignment.Center,
                });
                return;
            }

            var summaryParts = new List<string>(2);
            if (audioCount > 0)
                summaryParts.Add(L10n.Tr($"{audioCount} 集离线音频 · 共 {FormatBytesBrief(totalBytes)}", $"{audioCount} offline audio · {FormatBytesBrief(totalBytes)}"));
            if (transcriptCount > 0)
                summaryParts.Add(L10n.Tr($"{transcriptCount} 集转写字幕", $"{transcriptCount} transcripts"));
            summaryTb.Text = string.Join(" · ", summaryParts);

            foreach (var ep in items)
            {
                var card = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = ThemeHelper.Brush(p.Inset),
                    BorderBrush = ThemeHelper.Brush(p.Line),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(12, 10, 12, 10),
                };
                var col = new StackPanel { Spacing = 6 };
                col.Children.Add(L10n.Skip(new TextBlock
                {
                    Text = ep.Issue.Title,
                    FontSize = 13,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = ThemeHelper.Brush(p.T1),
                    MaxLines = 2,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                }));

                var pillsStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                if (ep.HasAudio)
                {
                    pillsStack.Children.Add(new Border
                    {
                        Background = ThemeHelper.Brush(jadeBg),
                        CornerRadius = new CornerRadius(5),
                        Padding = new Thickness(6, 2, 6, 2),
                        VerticalAlignment = VerticalAlignment.Center,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = L10n.Tr($"离线音频 · {FormatBytesBrief(ep.Bytes)}", $"Offline audio · {FormatBytesBrief(ep.Bytes)}"),
                            FontSize = 10.5,
                            FontWeight = FontWeights.Medium,
                            Foreground = ThemeHelper.Brush(jadeFg),
                        }),
                    });
                }
                if (ep.HasTranscript)
                {
                    pillsStack.Children.Add(new Border
                    {
                        Background = ThemeHelper.Brush(p.Card),
                        BorderBrush = ThemeHelper.Brush(p.Line),
                        BorderThickness = new Thickness(0.5),
                        CornerRadius = new CornerRadius(5),
                        Padding = new Thickness(6, 2, 6, 2),
                        VerticalAlignment = VerticalAlignment.Center,
                        Child = L10n.Skip(new TextBlock
                        {
                            Text = $"LRC · {L10n.T("已有字幕")}",
                            FontSize = 10.5,
                            Foreground = ThemeHelper.Brush(p.T2),
                        }),
                    });
                }
                if (!string.IsNullOrWhiteSpace(ep.Issue.ShowTitle))
                {
                    var metaGrid = new Grid { ColumnSpacing = 8 };
                    metaGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    metaGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var showTb = L10n.Skip(new TextBlock
                    {
                        Text = ep.Issue.ShowTitle,
                        FontSize = 11.5,
                        Foreground = ThemeHelper.Brush(p.T3),
                        MaxLines = 1,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center,
                    });
                    Grid.SetColumn(showTb, 0);
                    Grid.SetColumn(pillsStack, 1);
                    metaGrid.Children.Add(showTb);
                    metaGrid.Children.Add(pillsStack);
                    col.Children.Add(metaGrid);
                }
                else
                {
                    col.Children.Add(pillsStack);
                }

                var acts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                var issueCap = ep.Issue;
                bool hasTranscriptCap = ep.HasTranscript;

                var exportBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = L10n.T("导出"),
                    Height = 26,
                    MinHeight = 26,
                    Padding = new Thickness(10, 0, 10, 0),
                    FontSize = 11.5,
                };
                exportBtn.Click += (_, _) =>
                {
                    exportAfterClose = (issueCap, hasTranscriptCap);
                    dlgRef?.Hide();
                };
                acts.Children.Add(exportBtn);

                if (!ep.HasAudio && ep.HasRemoteAudio)
                {
                    var dlBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                        Content = L10n.T("下载音频"),
                        Height = 26,
                        MinHeight = 26,
                        Padding = new Thickness(10, 0, 10, 0),
                        FontSize = 11.5,
                    };
                    dlBtn.Click += async (_, _) =>
                    {
                        dlBtn.IsEnabled = false;
                        dlBtn.Content = L10n.T("正在下载…");
                        try
                        {
                            await _library.Podcasts.DownloadEpisodeAudioAsync(issueCap);
                            _shelf.ShowToast(L10n.T("已下载离线音频"), canUndo: false);
                            RebuildList();
                            _shelf.RefreshCurrentSubPage();
                        }
                        catch (Exception ex)
                        {
                            dlBtn.IsEnabled = true;
                            dlBtn.Content = L10n.T("下载音频");
                            _shelf.ShowToast(UserErrorFormatter.Format(ex, "下载音频失败，请检查网络后重试"), canUndo: false);
                        }
                    };
                    acts.Children.Add(dlBtn);
                }

                if (ep.IsCachedCopy)
                {
                    var rmBtn = new Button
                    {
                        Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                        Content = L10n.T("移除离线音频"),
                        Foreground = ThemeHelper.Brush(p.Danger),
                        Height = 26,
                        MinHeight = 26,
                        Padding = new Thickness(8, 0, 8, 0),
                        FontSize = 11.5,
                    };
                    rmBtn.Click += (_, _) =>
                    {
                        _library.Podcasts.RemoveDownloadedAudio(issueCap.Id);
                        RebuildList();
                        _shelf.RefreshCurrentSubPage();
                    };
                    acts.Children.Add(rmBtn);
                }

                col.Children.Add(acts);
                card.Child = col;
                listHost.Children.Add(card);
            }
        }

        RebuildList();

        var body = new StackPanel { Spacing = 10, Padding = new Thickness(20, 16, 20, 16) };
        body.Children.Add(YYChrome.MakeDialogHeader("下载与字幕管理", null, () => dlgRef?.Hide(), dark, titleSize: 16));
        body.Children.Add(summaryTb);
        body.Children.Add(new ScrollViewer
        {
            MaxHeight = 420,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listHost,
        });
        body.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { YYChrome.MakeDialogButton("完成", () => dlgRef?.Hide(), dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 18) },
        });

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 540, body, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);

        if (exportAfterClose is { } target)
        {
            await ShowPodcastExportDialogAsync(target.Issue, target.HasTranscript);
            await ShowPodcastDownloadsManagerDialogAsync();
        }
    }

    private static string Tr3(string zhHans, string zhHant, string en)
        => L10n.IsEnglish ? en : L10n.IsTraditional ? zhHant : zhHans;

    private MenuFlyout BuildChannelContextMenu(PodcastChannel channel)
    {
        var ch = channel;
        string showTitle = string.IsNullOrWhiteSpace(ch.Title) ? ch.Id : ch.Title;
        return YYContextMenu.CreateLazy(
            () => ThemeHelper.IsDark(_library.Prefs.ToElementTheme()),
            () => _library.Prefs.Tint,
            m =>
            {
                m.AddItem("立即刷新频道", "refresh", () =>
                {
                    _ = RefreshSingleChannelWithToastAsync(ch);
                });
                m.AddItem("复制 RSS 链接", "link-chain", () =>
                {
                    try
                    {
                        var dp = new DataPackage();
                        dp.SetText(ch.FeedUrl);
                        Clipboard.SetContent(dp);
                        _shelf.ShowToast(
                            Tr3($"已复制《{showTitle}》的 RSS 链接", $"已複製《{showTitle}》的 RSS 連結", $"Copied RSS link for \"{showTitle}\""),
                            canUndo: false);
                    }
                    catch { }
                });
                m.AddSeparator();
                m.AddItem("取消订阅", "trash", () =>
                {
                    _ = ShowUnsubscribeConfirmDialogAsync(ch);
                }, danger: true);
            });
    }

    private async Task RefreshSingleChannelWithToastAsync(PodcastChannel channel)
    {
        string showTitle = string.IsNullOrWhiteSpace(channel.Title) ? channel.Id : channel.Title;
        try
        {
            await _library.Podcasts.AddUrlOrFeedAsync(channel.FeedUrl, putLatestOnDesk: false, isRefresh: true);
            _exhaustedChannelIds.Remove(channel.Id);
            _shelf.RefreshBooks();
            _shelf.ShowToast(
                Tr3($"已刷新《{showTitle}》", $"已重新整理《{showTitle}》", $"Refreshed \"{showTitle}\""),
                canUndo: false);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "刷新频道失败，请检查网络后重试"), canUndo: false);
        }
    }

    private Flyout BuildAllSubscriptionsFlyout(
        IReadOnlyList<PodcastChannel> channels,
        IReadOnlyList<PodcastIssue> allIssues,
        YYPalette p,
        YYTintColors tint,
        bool dark)
    {
        var flyout = new Flyout { Placement = FlyoutPlacementMode.BottomEdgeAlignedRight };
        var serif = new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI");
        var root = new StackPanel { Width = 336, Spacing = 0 };

        var header = new Grid { Padding = new Thickness(14, 11, 12, 9) };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(new TextBlock
        {
            Text = Tr3($"已订阅频道（{channels.Count}）", $"已訂閱頻道（{channels.Count}）", $"Subscribed Shows ({channels.Count})"),
            FontFamily = serif,
            FontSize = 14.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            VerticalAlignment = VerticalAlignment.Center,
        });
        var refAllBtn = MakePaperPill(L10n.T("全部刷新"), accent: false, p, tint);
        refAllBtn.Height = 24;
        refAllBtn.Click += async (_, _) =>
        {
            flyout.Hide();
            int ok = 0;
            foreach (var c in channels)
            {
                try { await _library.Podcasts.AddUrlOrFeedAsync(c.FeedUrl, putLatestOnDesk: false, isRefresh: true); ok++; } catch { }
            }
            _exhaustedChannelIds.Clear();
            _shelf.RefreshBooks();
            _shelf.ShowToast(
                Tr3($"已刷新 {ok} 档订阅", $"已重新整理 {ok} 檔訂閱", ok == 1 ? "Refreshed 1 show" : $"Refreshed {ok} shows"),
                canUndo: false);
        };
        Grid.SetColumn(refAllBtn, 1);
        header.Children.Add(refAllBtn);
        root.Children.Add(header);
        root.Children.Add(new Border { Height = 0.5, Background = ThemeHelper.Brush(p.Line) });

        var listSp = new StackPanel { Spacing = 2, Padding = new Thickness(8, 4, 8, 8) };
        for (int i = 0; i < channels.Count; i++)
        {
            var ch = channels[i];
            string showTitle = string.IsNullOrWhiteSpace(ch.Title) ? L10n.T("播客频道") : ch.Title.Trim();
            string showKey = "show:" + showTitle;
            bool isActive = string.Equals(_selectedShowKey, showKey, StringComparison.OrdinalIgnoreCase);
            int epCount = allIssues.Count(x => x.ChannelId == ch.Id);
            string syncedText = Tr3($"已同步 {epCount} 期", $"已同步 {epCount} 期", epCount == 1 ? "1 episode synced" : $"{epCount} episodes synced");
            string meta = string.IsNullOrWhiteSpace(ch.Author)
                ? syncedText
                : $"{ch.Author.Trim()} · {syncedText}";

            var row = new Grid { ColumnSpacing = 6, Padding = new Thickness(8, 7, 8, 7) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var mainSp = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 9, VerticalAlignment = VerticalAlignment.Center };
            mainSp.Children.Add(BuildShowMark(showTitle, ch.ArtworkUrl, isStudio: false, 26, p, tint));
            var txtSp = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
            txtSp.Children.Add(new TextBlock
            {
                Text = showTitle,
                FontSize = 12.5,
                FontWeight = FontWeights.Medium,
                Foreground = ThemeHelper.Brush(p.T1),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            txtSp.Children.Add(new TextBlock
            {
                Text = meta,
                FontSize = 11,
                Foreground = ThemeHelper.Brush(p.T3),
                MaxLines = 1,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            mainSp.Children.Add(txtSp);

            var selectBtn = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                Padding = new Thickness(0),
                UseSystemFocusVisuals = false,
                Content = mainSp,
            };
            selectBtn.Click += (_, _) =>
            {
                flyout.Hide();
                _selectedShowKey = showKey;
                _shelf.RefreshCurrentSubPage();
            };
            row.Children.Add(selectBtn);

            var viewBtn = new Button
            {
                Height = 23,
                MinHeight = 23,
                Padding = new Thickness(8.5, 0, 8.5, 0),
                CornerRadius = new CornerRadius(7),
                Background = ThemeHelper.Brush(p.Card),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = new TextBlock { Text = L10n.T("查看"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T1) },
            };
            viewBtn.Click += (_, _) =>
            {
                flyout.Hide();
                _selectedShowKey = showKey;
                _shelf.RefreshCurrentSubPage();
            };
            Grid.SetColumn(viewBtn, 1);
            row.Children.Add(viewBtn);

            var unsubBtn = new Button
            {
                Height = 23,
                MinHeight = 23,
                Padding = new Thickness(8.5, 0, 8.5, 0),
                CornerRadius = new CornerRadius(7),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderBrush = ThemeHelper.Brush(p.Line),
                BorderThickness = new Thickness(1),
                UseSystemFocusVisuals = false,
                Content = new TextBlock { Text = L10n.T("退订"), FontSize = 11, Foreground = ThemeHelper.Brush(p.T2) },
            };
            AutomationProperties.SetAutomationId(unsubBtn, $"yy.podcast.unsubscribe.{ch.Id}");
            unsubBtn.Click += (_, _) =>
            {
                flyout.Hide();
                _ = ShowUnsubscribeConfirmDialogAsync(ch);
            };
            Grid.SetColumn(unsubBtn, 2);
            row.Children.Add(unsubBtn);

            listSp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Background = isActive ? ThemeHelper.Brush(p.Inset) : new SolidColorBrush(Colors.Transparent),
                Child = row,
            });
        }

        root.Children.Add(new ScrollViewer
        {
            MaxHeight = 320,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = listSp,
        });

        flyout.Content = new Border
        {
            Background = ThemeHelper.Brush(p.Card),
            CornerRadius = new CornerRadius(10),
            Child = root,
        };
        return flyout;
    }

    private static string BuildUnsubscribeImpactText(PodcastUnsubscribeImpact impact)
    {
        uint removable = impact.RemovableEpisodes;
        uint clips = impact.PreservedClips;
        if (removable > 0 && clips > 0)
            return Tr3(
                $"取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 {removable} 期未收听的单集。已保存的 {clips} 条「原声书摘」将始终保留。",
                $"取消訂閱後，不再自動取得該頻道的新節目，並從「收聽台」移除 {removable} 期未收聽的單集。已儲存的 {clips} 則「原聲書摘」將始終保留。",
                $"New episodes will no longer sync automatically, and {removable} unplayed {(removable == 1 ? "episode" : "episodes")} will be removed from Listening Desk. Your {clips} saved {(clips == 1 ? "Audio Clip" : "Audio Clips")} will always be kept.");
        if (removable > 0)
            return Tr3(
                $"取消订阅后，不再自动获取该频道的新节目，并从「收听台」移除 {removable} 期未收听的单集。",
                $"取消訂閱後，不再自動取得該頻道的新節目，並從「收聽台」移除 {removable} 期未收聽的單集。",
                $"New episodes will no longer sync automatically, and {removable} unplayed {(removable == 1 ? "episode" : "episodes")} will be removed from Listening Desk.");
        if (clips > 0)
            return Tr3(
                $"取消订阅后，不再自动获取该频道的新节目。已保存的 {clips} 条「原声书摘」将始终保留。",
                $"取消訂閱後，不再自動取得該頻道的新節目。已儲存的 {clips} 則「原聲書摘」將始終保留。",
                $"New episodes will no longer sync automatically. Your {clips} saved {(clips == 1 ? "Audio Clip" : "Audio Clips")} will always be kept.");
        return L10n.T("取消订阅后，不再自动获取该频道的新节目。");
    }

    private static string BuildUnsubscribeToastDetail(PodcastUnsubscribeReceipt receipt)
    {
        uint clips = receipt.PreservedClipCount;
        uint kept = receipt.KeptEpisodeCount;
        if (clips > 0 && kept > 0)
            return Tr3(
                $"已保留 {clips} 条原声书摘与 {kept} 期已存单集",
                $"已保留 {clips} 則原聲書摘與 {kept} 期已存單集",
                $"Kept {clips} audio {(clips == 1 ? "clip" : "clips")} and {kept} saved {(kept == 1 ? "episode" : "episodes")}");
        if (clips > 0)
            return Tr3(
                $"已保留 {clips} 条原声书摘",
                $"已保留 {clips} 則原聲書摘",
                $"Kept {clips} audio {(clips == 1 ? "clip" : "clips")}");
        if (kept > 0)
            return Tr3(
                $"已保留 {kept} 期已存单集",
                $"已保留 {kept} 期已存單集",
                $"Kept {kept} saved {(kept == 1 ? "episode" : "episodes")}");
        return "";
    }

    private async Task ShowUnsubscribeConfirmDialogAsync(PodcastChannel channel)
    {
        if (_shelf.WindowXamlRoot is not { } xr) return;
        bool dark = ThemeHelper.IsDark(_library.Prefs.ToElementTheme());
        var p = ThemeHelper.Palette(dark);
        var tint = ThemeHelper.TintColors(_library.Prefs.Tint, dark);
        var serif = new FontFamily("Segoe UI Variable Text, Microsoft YaHei UI");
        var impact = _library.Podcasts.GetUnsubscribeImpact(channel.Id);
        string showTitle = string.IsNullOrWhiteSpace(channel.Title) ? channel.Id : channel.Title.Trim();
        string syncedSub = Tr3(
            $"已同步 {impact.TotalEpisodes} 期",
            $"已同步 {impact.TotalEpisodes} 期",
            impact.TotalEpisodes == 1 ? "1 episode synced" : $"{impact.TotalEpisodes} episodes synced");
        string subtitle = string.IsNullOrWhiteSpace(channel.Author)
            ? syncedSub
            : $"{channel.Author.Trim()} · {syncedSub}";

        ContentDialog? dlgRef = null;
        bool confirmed = false;
        bool keepSaved = true;

        var body = new StackPanel { Spacing = 12, Padding = new Thickness(20, 18, 20, 16) };

        var headRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Center };
        headRow.Children.Add(BuildShowMark(showTitle, channel.ArtworkUrl, isStudio: false, 38, p, tint));
        var headMeta = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        headMeta.Children.Add(new TextBlock
        {
            Text = Tr3($"取消订阅《{showTitle}》", $"取消訂閱《{showTitle}》", $"Unsubscribe from \"{showTitle}\""),
            FontFamily = serif,
            FontSize = 16.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
            MaxLines = 2,
        });
        headMeta.Children.Add(new TextBlock
        {
            Text = subtitle,
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            MaxLines = 1,
            TextTrimming = TextTrimming.CharacterEllipsis,
        });
        headRow.Children.Add(headMeta);
        body.Children.Add(headRow);

        body.Children.Add(new TextBlock
        {
            Text = BuildUnsubscribeImpactText(impact),
            FontSize = 12.5,
            LineHeight = 20,
            Foreground = ThemeHelper.Brush(p.T2),
            TextWrapping = TextWrapping.Wrap,
        });

        var keepLabelSp = new StackPanel { Spacing = 2 };
        keepLabelSp.Children.Add(new TextBlock
        {
            Text = L10n.T("保留已下载音频、有进度及「稍后听」单集"),
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = ThemeHelper.Brush(p.T1),
            TextWrapping = TextWrapping.Wrap,
        });
        keepLabelSp.Children.Add(new TextBlock
        {
            Text = impact.KeptSavedEpisodes > 0
                ? Tr3(
                    $"当前有 {impact.KeptSavedEpisodes} 期符合条件，取消订阅后仍可在本地继续收听",
                    $"目前有 {impact.KeptSavedEpisodes} 期符合條件，取消訂閱後仍可在本機繼續收聽",
                    $"{impact.KeptSavedEpisodes} {(impact.KeptSavedEpisodes == 1 ? "episode matches" : "episodes match")} and will remain playable locally")
                : L10n.T("当前暂无已下载或「稍后听」单集"),
            FontSize = 11.5,
            Foreground = ThemeHelper.Brush(p.T3),
            TextWrapping = TextWrapping.Wrap,
        });
        var keepCheck = new CheckBox
        {
            IsChecked = true,
            Content = keepLabelSp,
            VerticalAlignment = VerticalAlignment.Top,
        };
        AutomationProperties.SetAutomationId(keepCheck, "yy.podcast.unsubscribe.keepSaved");
        keepCheck.Checked += (_, _) => keepSaved = true;
        keepCheck.Unchecked += (_, _) => keepSaved = false;

        body.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(10),
            Background = ThemeHelper.Brush(p.Inset),
            BorderBrush = ThemeHelper.Brush(p.Line),
            BorderThickness = new Thickness(0.5),
            Padding = new Thickness(12, 10, 12, 10),
            Child = keepCheck,
        });

        var btnRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            HorizontalAlignment = HorizontalAlignment.Right,
            Spacing = 8,
            Margin = new Thickness(0, 4, 0, 0),
        };
        var cancelBtn = YYChrome.MakeDialogButton("取消", () => dlgRef?.Hide(), dark, _library.Prefs.Tint, "secondary", height: 32, horizontalPadding: 16);
        var confirmBtn = new Button
        {
            Height = 32,
            MinHeight = 32,
            Padding = new Thickness(16, 0, 16, 0),
            CornerRadius = new CornerRadius(8),
            Background = ThemeHelper.Brush(p.Danger),
            BorderThickness = new Thickness(0),
            UseSystemFocusVisuals = false,
            Content = new TextBlock { Text = L10n.T("取消订阅"), FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(Colors.White) },
        };
        AutomationProperties.SetAutomationId(confirmBtn, "yy.podcast.unsubscribe.confirm");
        confirmBtn.Click += (_, _) => { confirmed = true; dlgRef?.Hide(); };
        btnRow.Children.Add(cancelBtn);
        btnRow.Children.Add(confirmBtn);
        body.Children.Add(btnRow);

        dlgRef = YYChrome.CreateFluentDialog(xr, dark, 424, body, tint: _library.Prefs.Tint);
        await dlgRef.ShowSafeAsync(_library.Prefs.Tint);
        if (!confirmed) return;

        string prevShowKey = _selectedShowKey;
        string removedShowKey = "show:" + showTitle;
        try
        {
            var receipt = _library.Podcasts.UnsubscribeChannel(channel.Id, keepSaved);
            var removedSet = new HashSet<string>(receipt.RemovedIssueIds, StringComparer.Ordinal);
            if (_playingIssueId is not null && removedSet.Contains(_playingIssueId))
            {
                StopPlayback();
                _playingIssueId = null;
            }
            if (OpenIssueId is not null && removedSet.Contains(OpenIssueId))
            {
                OpenIssueId = null;
            }
            if (string.Equals(_selectedShowKey, removedShowKey, StringComparison.OrdinalIgnoreCase))
            {
                _selectedShowKey = "all";
            }
            _exhaustedChannelIds.Remove(channel.Id);
            _loadingMoreChannelIds.Remove(channel.Id);
            _shelf.RefreshBooks();

            string detail = BuildUnsubscribeToastDetail(receipt);
            _shelf.ShowToast(
                Tr3($"已取消订阅《{receipt.ChannelTitle}》", $"已取消訂閱《{receipt.ChannelTitle}》", $"Unsubscribed from \"{receipt.ChannelTitle}\""),
                canUndo: true,
                isDelete: true,
                undo: () =>
                {
                    try
                    {
                        _library.Podcasts.RestoreChannel(receipt.ChannelId, receipt.RemovedIssueIds);
                        if (string.Equals(prevShowKey, removedShowKey, StringComparison.OrdinalIgnoreCase))
                        {
                            _selectedShowKey = prevShowKey;
                        }
                        _shelf.RefreshBooks();
                        _shelf.ShowToast(
                            Tr3($"已恢复订阅《{receipt.ChannelTitle}》", $"已恢復訂閱《{receipt.ChannelTitle}》", $"Resubscribed to \"{receipt.ChannelTitle}\""),
                            canUndo: false);
                    }
                    catch { }
                },
                detail: string.IsNullOrEmpty(detail) ? null : detail);
        }
        catch (Exception ex)
        {
            _shelf.ShowToast(UserErrorFormatter.Format(ex, "取消订阅失败，请稍后重试"), canUndo: false);
        }
    }

    private static string FormatClock(double sec)
    {
        var ts = TimeSpan.FromSeconds(Math.Max(0, sec));
        return ts.TotalHours >= 1 ? $"{(int)ts.TotalHours}:{ts.Minutes:D2}:{ts.Seconds:D2}" : $"{ts.Minutes:D2}:{ts.Seconds:D2}";
    }
}
