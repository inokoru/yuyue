using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Net.WebSockets;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Media.SpeechSynthesis;
using Windows.Storage.Streams;
using Yuyue.Core;

namespace Yuyue.Speech;

public enum SpeechVoiceKind
{
    Mili,
    Pokka,
    NeuTts,
    Kokoro,
    BuiltinCard,
    ClonedCard,
    BookCard,
    Cloud,
    System,
}

public sealed record SpeechVoiceOption(
    string Id,
    string Label,
    bool IsNeural,
    SpeechVoiceKind Kind = SpeechVoiceKind.System,
    string? Gender = null,
    string? Language = null);

/// <summary>
/// Unified sentence &amp; paired-audiobook audio player (1:1 <c>apple/Yuyue/Speech/Player.swift</c>):
/// <list type="bullet">
///   <item>Saved reference <see cref="VoiceCard"/> voices (routed to ElevenLabs cloud clone when linked)</item>
///   <item>Cloud &amp; local-LAN TTS voices (<see cref="CloudVoiceService"/>)</item>
///   <item>Windows system voices with <c>SpokenLanguage</c> regional fallback</item>
///   <item>Multi-voice casting playback with acting pass-through (<see cref="CastScriptWorker"/>)</item>
///   <item>Paired human audiobook recording (<c>原声 / 听读书</c>) with word-by-word karaoke, <c>VoiceTapDsp</c>,
///     <c>FillUnread</c>, <c>AudiobookResumeAt</c>, and skip notices</item>
///   <item>20-second linear sleep fade-out, <c>ExtendSleep</c> (+10 min), between-sentence stop, step-by-sentence mode,
///     SMTC <c>MarkHeard</c>, cancellable singleton previews, and error-recovery fallback</item>
/// </list>
/// </summary>
public sealed class AudioPlayer : IDisposable
{
    private const double SleepFadeSeconds = 20.0;

    private static readonly object PreviewGate = new();
    private static CancellationTokenSource? ActivePreviewCts;
    private static AudioPlayer? ActivePreviewPlayer;
    private static readonly object ActivePlayersGate = new();
    private static readonly HashSet<AudioPlayer> ActivePlayers = [];

    public static bool IsAnyActivelyPlaying
    {
        get
        {
            lock (ActivePlayersGate)
                return ActivePlayers.Count > 0;
        }
    }

    private readonly LibraryService? _library;
    private readonly MediaPlayer _player;
    private readonly SpeechSynthesizer _synth;
    private readonly SemaphoreSlim _synthLock = new(1, 1);
    private VoiceInformation? _selectedSystemVoice;
    private readonly Microsoft.UI.Dispatching.DispatcherQueue? _uiQueue;
    private readonly Microsoft.UI.Xaml.DispatcherTimer? _tickTimer;
    private CancellationTokenSource? _cts;
    private CancellationTokenSource? _cloudPrefetchCts;
    private CancellationTokenSource? _lookaheadDelayCts;
    private readonly Dictionary<int, PrefetchedClip<PreparedClip>> _prefetchTasks = new();
    private readonly object _prefetchLock = new();
    private const int RecentAudioCacheCapacity = 8;
    private readonly Dictionary<string, CachedAudioBytes> _recentAudioCache = new(StringComparer.Ordinal);
    private readonly LinkedList<string> _recentAudioOrder = new();
    private readonly object _recentAudioLock = new();
    private int _recentAudioGeneration;
    private double _currentRawDurationMs;
    private string? _coverPath;
    private (string Book, string Chapter, string? Cover)? _publishedMetadata;

    private IReadOnlyList<string> _sentences = [];
    private int _currentIndex = -1;
    private DateTime _sentenceStartedUtc = DateTime.UtcNow;
    private int _lastSyncedSentence = -1;
    private int _lastSyncedElapsedMs;
    private DateTime _lastSyncedAtUtc = DateTime.UtcNow;
    private bool _singleSentenceMode;
    private bool _stepBySentence;
    private bool _pausedAtSentenceEnd;
    private DateTime? _ttsPausedUtc;
    private double _ttsPausedHeardSec;
    private int _lastCompletedDurationMs;
    private bool _stopAfterSentence;
    private double _rate = 1.0;
    private bool _followSystemVolume = true;
    private float _bookVolume = BookVolumeStore.DefaultVolume;
    private float _lastNonZeroVolume = BookVolumeStore.DefaultRestoreVolume;
    private bool _playing;
    private string _bookTitle = "语阅";
    private string _chapterTitle = "";
    private string? _bookId;
    private uint? _sectionIndex;
    private bool _dramaMode;
    private readonly Dictionary<int, string> _speakerNames = new();
    public string? SpeakerForSentence(int sentenceIdx) => _speakerNames.TryGetValue(sentenceIdx, out var s) ? s : null;
    private string? _configuredVoiceSpec;
    private int _loadedPlayerSentence = -1;
    private string? _loadedPlayerAudioKey;
    private MediaSource? _mountedSource;
    private long _mediaGeneration;
    private bool _mediaOpenedForGeneration;
    private bool _pendingAutoPlayOnOpen;
    private double? _pendingPairedSeekSec;
    private DateTime _sourceMountedUtc = DateTime.UtcNow;
    private DateTime? _mediaOpenedUtc;
    private double _watchdogLastPositionMs = -1;
    private DateTime? _watchdogStallSinceUtc;
    private bool _watchdogNudged;
    private int _mediaRecoveryAttempts;
    private bool _disposed;
    private const int MaxMediaRecoveryAttempts = 2;
    internal static readonly int[] TransientSynthesisRetryDelaysMs = [1000, 2500];
    private string _language = "zh-Hans";
    private string? _selectedMiliId;
    private string? _selectedPokkaId;
    private string? _selectedNeuTtsId;
    private string? _selectedKokoroId;
    private string? _selectedCardId;
    private string? _selectedCloudId;
    internal string? ActiveCloudVoiceId => _selectedCloudId;
    private string _voiceDisplayName = "系统语音";

    // Sleep timer with 20s linear volume fade & wall-clock deadline (#28)
    private int _sleepMode; // 0=off, 1=timed, 2=endOfChapter, 3=afterSentence
    private int _sleepSelectedMinutes;
    private double _sleepRemainingSec;
    private int _lastSleepDisplayedMin = -1;
    private DateTime? _sleepDeadlineUtc;
    private DateTime _sleepLastTickUtc = DateTime.UtcNow;
    private bool _isSleepFading;
    private bool _sleepTriggeredStop;

    // Paired human audiobook recording state ("原声" inside ReaderWindow)
    private string? _pairedAudioBookId;
    private AudioRecording? _pairedRecording;
    private SyncMap? _pairedMap;
    private bool _usePairedRecording;
    private int _pairedFileIndex = -1;
    private double _pairedGlobalPosSec;
    private double[] _pairedFileOffsets = [];
    private DateTime? _pairedPausedUtc;
    private double _pairedLastMomentSkipTarget = -1;
    private double _pairedIgnoreExtraUntilSec = -1;
    private bool _pairedSpeakingUnread;
    private AudioPlayer? _pairedFillTtsPlayer;
    private int _pairedLastReportedSentence = -1;
    private uint _pairedLastReportedSection = uint.MaxValue;
    private AlignedPlaybackCoverage _pairedHeardCoverage = new(null);
    private double _pairedLastHeardGlobalSec = -1;
    private double _pairedSentenceEndStopSec = -1;
    private double _pairedBaseVolume = 1.0;
    private DateTime _pairedSkippedHeadUntilUtc = DateTime.MinValue;
    private bool _pairedHasActiveExtraNotice;
    private int _lastCloudPrefetchIndex = -100;
    private string? _lastCloudPrefetchVoice;
    private uint? _lastCloudPrefetchSection;

    private sealed record PreparedClip(MediaSource Source, double RawDurationMs) : IDisposable
    {
        public void Dispose() => Source.Dispose();
    }
    private sealed record CachedAudioBytes(byte[] Bytes, string ContentType);

    public event Action<int, int, bool>? SentenceStarted;
    public event Action<int, int, int, bool>? SentenceProgressSynced;
    public event Action<bool>? PlayStateChanged;
    public event Action? SectionFinished;
    public event Action? PreviousSectionRequested;
    public event Action? SentenceFinished;
    public event Action<uint, int>? SentenceCompleted;
    public event Action<int>? MarkHeardRequested;
    public event Action<int>? SmartRewound;
    public event Action<string>? SynthesisError;
    public event Action? SleepStateChanged;
    public event Action<string>? SleepStopped;
    public event Action<uint, int, int, int, bool, int[]?>? PairedSentenceActive;
    public event Action<string?, string?, Action?>? ExtraNoticeChanged;
    public event Action<string?>? ReadyOfflineVoiceChanged;

    public string? ReadyOfflineVoice { get; private set; }
    public bool HasReadyOfflineVoice => !string.IsNullOrEmpty(ReadyOfflineVoice);

    public bool IsPlaying => _playing;
    public int CurrentSentence => _currentIndex;
    public double Rate => _rate;
    public string VoiceName => IsUsingPairedRecording ? "原声录音" : _voiceDisplayName;
    private int CurrentSentenceDurationMs => Math.Max(1, (int)Math.Round(_currentRawDurationMs / _rate));

    public string ActiveTtsEngineKey
    {
        get
        {
            if (!string.IsNullOrEmpty(_selectedMiliId))
                return "local_mili";
            if (!string.IsNullOrEmpty(_selectedPokkaId))
                return "local_pokka";
            if (!string.IsNullOrEmpty(_selectedNeuTtsId))
                return "local_neutts";
            if (!string.IsNullOrEmpty(_selectedKokoroId))
                return "local_kokoro";
            if (!string.IsNullOrEmpty(_selectedCloudId) &&
                CloudVoiceService.TryParseFullId(_selectedCloudId, out var cp, out _))
            {
                return CloudVoiceEntry.ProviderKey(cp);
            }
            if (!string.IsNullOrEmpty(_selectedCardId))
            {
                if (_library is not null &&
                    _selectedCardId.StartsWith("cloned.", StringComparison.Ordinal) &&
                    _library.Pokka.IsReadyToSpeak &&
                    PokkaEngineHost.HasLocalPokkaVoice(_library.DataDir, _selectedCardId))
                {
                    return "local_pokka";
                }
                if (_library is not null &&
                    _selectedCardId.StartsWith("cloned.", StringComparison.Ordinal) &&
                    _library.Prefs.ClonedElevenLabsVoiceIds.TryGetValue(_selectedCardId, out var remoteElevenId) &&
                    !string.IsNullOrEmpty(remoteElevenId) &&
                    _library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
                {
                    return "elevenlabs";
                }
                if (_library is not null && _library.CloudVoices.IsConfigured(CloudTtsProvider.Fish))
                    return "fish";
                return "other";
            }
            return "system";
        }
    }

    public static string ResolveTtsEngineKey(LibraryService? library, string? voiceId, string? language = null)
    {
        string raw = CastScriptWorker.NormalizeVoiceId(voiceId) ?? "";
        string lang = string.IsNullOrWhiteSpace(language) ? "zh-Hans" : language;

        if (CloudVoiceService.TryParseFullId(raw, out var cp, out _))
            return CloudVoiceEntry.ProviderKey(cp);
        if (raw.StartsWith("mili.", StringComparison.Ordinal))
            return "local_mili";
        if (raw.StartsWith("pokka.", StringComparison.Ordinal))
            return "local_pokka";
        if (raw.StartsWith("neutts.", StringComparison.Ordinal))
            return "local_neutts";
        if (raw.StartsWith("kokoro.", StringComparison.Ordinal))
            return "local_kokoro";
        if (raw.StartsWith("card.", StringComparison.Ordinal) || raw.StartsWith("cloned.", StringComparison.Ordinal))
        {
            if (library is not null &&
                raw.StartsWith("cloned.", StringComparison.Ordinal) &&
                library.Pokka.IsReadyToSpeak &&
                PokkaEngineHost.HasLocalPokkaVoice(library.DataDir, raw))
            {
                return "local_pokka";
            }
            if (library is not null &&
                raw.StartsWith("cloned.", StringComparison.Ordinal) &&
                library.Prefs.ClonedElevenLabsVoiceIds.TryGetValue(raw, out var remoteElevenId) &&
                !string.IsNullOrEmpty(remoteElevenId) &&
                library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
            {
                return "elevenlabs";
            }
            if (library is not null && library.CloudVoices.IsConfigured(CloudTtsProvider.Fish))
                return "fish";
            return "other";
        }
        if (string.IsNullOrWhiteSpace(raw) && library is not null)
        {
            if (library.Pokka.IsReadyToSpeak && library.Pokka.DefaultNarrator(lang) is not null)
                return "local_pokka";
            if (library.Mili.IsReadyToSpeak && library.Mili.DefaultNarrator(lang) is not null)
                return "local_mili";
            if (library.NeuTts.IsReadyToSpeak && library.NeuTts.DefaultNarrator(lang) is not null)
                return "local_neutts";
            if (library.Kokoro.IsInstalled && CardVoiceEngine.SpeaksLanguage(lang) && library.Kokoro.DefaultNarrator(lang) is not null)
                return "local_kokoro";
            if (library.CloudVoices.IsConfigured(CloudTtsProvider.Free))
                return "free";
        }
        return "system";
    }
    public bool StepBySentence
    {
        get => _stepBySentence;
        set
        {
            if (_stepBySentence == value) return;
            _stepBySentence = value;
            if (value)
            {
                PruneLookaheadKeeping(_currentIndex + 1);
                if (_playing && _currentRawDurationMs > 0)
                    ScheduleLookaheadDebounced(_currentIndex + 1, overrideDelayMs: 0);
            }
            else if (_playing && _currentRawDurationMs > 0)
            {
                ScheduleLookaheadDebounced(_currentIndex + 1);
            }
        }
    }
    public bool PausedAtSentenceEnd => _pausedAtSentenceEnd;
    public SentencePlayState ControlPlayState =>
        _currentIndex < 0
            ? SentencePlayState.Stopped
            : _playing
                ? SentencePlayState.Playing
                : (_pausedAtSentenceEnd ? SentencePlayState.PausedAtEnd : SentencePlayState.PausedMid);

    public bool StopAfterCurrentSentence { get => _stopAfterSentence; set => _stopAfterSentence = value; }
    public bool HeadphoneMarkMode { get; set; } = true;

    public static StepEndOutcome EvaluateSentenceEnd(bool stepMode, bool sleepTriggered, bool loopEnabled, bool loopWraps) =>
        YuyueCoreMethods.PlaybackAfterSentenceEnd(stepMode, sleepTriggered, loopEnabled, loopWraps);

    public static StepControlAction EvaluateControl(SentencePlayState state, bool stepMode, StepControlInput input, bool headphoneMarksHeard) =>
        YuyueCoreMethods.PlaybackControlAction(state, stepMode, input, headphoneMarksHeard);

    public const double SmartRewindThresholdSeconds = 90.0;
    public const double SmartRewindStayOnCurrentSeconds = 2.0;

    public enum SmartRewindTarget
    {
        None,
        ReplayCurrent,
        PreviousSentence,
    }

    public static bool EvaluateShouldSmartRewind(
        bool stepMode,
        bool enabled,
        double pausedSeconds,
        double thresholdSeconds = SmartRewindThresholdSeconds) =>
        YuyueCoreMethods.PlaybackShouldSmartRewind(stepMode, enabled, pausedSeconds, thresholdSeconds);

    public static SmartRewindTarget EvaluateSmartRewindTarget(
        bool stepMode,
        bool enabled,
        double pausedSeconds,
        double heardSeconds,
        double thresholdSeconds = SmartRewindThresholdSeconds)
    {
        if (!EvaluateShouldSmartRewind(stepMode, enabled, pausedSeconds, thresholdSeconds))
            return SmartRewindTarget.None;
        return heardSeconds >= SmartRewindStayOnCurrentSeconds
            ? SmartRewindTarget.ReplayCurrent
            : SmartRewindTarget.PreviousSentence;
    }

    internal enum PlaybackWatchdogAction
    {
        None,
        NudgePlay,
        ReloadSentence,
        CompleteAsEnded,
    }

    internal static PlaybackWatchdogAction EvaluatePlaybackWatchdog(
        bool mediaOpened,
        double secondsSinceMount,
        double secondsSinceOpen,
        bool isPlaybackPlaying,
        bool isPlaybackOpeningOrBuffering,
        double positionMs,
        double rawDurationMs,
        double secondsPositionStuck,
        bool alreadyNudged)
    {
        if (!mediaOpened)
        {
            return secondsSinceMount >= 2.5
                ? PlaybackWatchdogAction.ReloadSentence
                : PlaybackWatchdogAction.None;
        }

        if (rawDurationMs > 0
            && positionMs > 0
            && positionMs >= rawDurationMs - Math.Min(150.0, rawDurationMs * 0.25)
            && ((!isPlaybackPlaying && !isPlaybackOpeningOrBuffering && secondsSinceOpen >= 0.3)
                || secondsPositionStuck >= 1.2))
        {
            return PlaybackWatchdogAction.CompleteAsEnded;
        }

        if (!isPlaybackPlaying && !isPlaybackOpeningOrBuffering && secondsSinceOpen >= 0.45)
        {
            if (!alreadyNudged)
                return PlaybackWatchdogAction.NudgePlay;
            if (secondsPositionStuck >= 1.5)
                return PlaybackWatchdogAction.ReloadSentence;
            return PlaybackWatchdogAction.None;
        }

        if (secondsPositionStuck >= 3.0)
            return PlaybackWatchdogAction.ReloadSentence;

        return PlaybackWatchdogAction.None;
    }

    internal static bool IsTransientSynthesisFailure(Exception? ex)
    {
        var cur = ex;
        for (int depth = 0; depth < 8 && cur is not null; depth++)
        {
            if (cur is BudgetExceededException or UnauthorizedAccessException)
                return false;
            if (cur is CompanionClient.HttpStatusException http)
                return http.StatusCode is 408 or 429 or >= 500;
            if (cur is UserFacingException ufe)
            {
                if (ufe.IsTransient) return true;
                if (ufe.InnerException is null) return false;
                cur = ufe.InnerException;
                continue;
            }
            if (cur is TimeoutException
                or HttpRequestException
                or WebSocketException
                or IOException
                or TaskCanceledException)
            {
                return true;
            }
            if (cur is AggregateException agg)
            {
                var flat = agg.Flatten();
                cur = flat.InnerExceptions.Count > 0 ? flat.InnerExceptions[0] : null;
                continue;
            }
            cur = cur.InnerException;
        }
        return false;
    }

    public int SleepMode => _sleepMode;
    public int SleepSelectedMinutes => _sleepSelectedMinutes;
    public bool FollowSystemVolume => _followSystemVolume;
    public float BookVolume => _bookVolume;
    public BookVolumeState VolumeState => new(_followSystemVolume, _bookVolume);
    public event Action? VolumeChanged;
    public double SleepSecondsRemaining => _sleepMode == 1 && _sleepDeadlineUtc is DateTime dl
        ? Math.Max(0, (dl - DateTime.UtcNow).TotalSeconds)
        : _sleepRemainingSec;
    public bool IsSleepFading => _isSleepFading;

    public bool HasPairedRecording => _pairedRecording is not null && !string.IsNullOrEmpty(_pairedAudioBookId);
    public bool IsUsingPairedRecording => HasPairedRecording && _usePairedRecording;
    public string? PairedAudioBookId => _pairedAudioBookId;
    public double CurrentRecordingSeconds => _pairedGlobalPosSec;

    private static readonly Lazy<IReadOnlyList<VoiceInformation>> CachedAvailableVoices = new(() =>
    {
        try { return SpeechSynthesizer.AllVoices.ToArray(); }
        catch { return []; }
    });

    public static IReadOnlyList<VoiceInformation> AvailableVoices => CachedAvailableVoices.Value;

    public static void PrewarmVoicesAsync()
    {
        if (!CachedAvailableVoices.IsValueCreated)
            _ = Task.Run(() => _ = CachedAvailableVoices.Value);
    }

    public static IReadOnlyList<VoiceInformation> GetSystemVoicesForLanguage(string? language)
    {
        var all = AvailableVoices;
        if (all.Count == 0) return [];
        string norm = (language ?? "zh-Hans").Replace('_', '-').Trim().ToLowerInvariant();

        string[] prefixes = norm switch
        {
            var s when s.StartsWith("zh-hk") || s.StartsWith("zh-mo") || s == "yue" => ["zh-hk", "zh-tw", "zh"],
            var s when s.StartsWith("zh-tw") || s.StartsWith("zh-hant") => ["zh-tw", "zh-cn", "zh"],
            var s when s.StartsWith("zh") || s == "cmn" => ["zh-cn", "zh-hans", "zh"],
            var s when s.StartsWith("en-gb") => ["en-gb", "en-us", "en"],
            var s when s.StartsWith("en") => ["en-us", "en-gb", "en"],
            var s when s.StartsWith("ja") => ["ja-jp", "ja"],
            var s when s.StartsWith("ko") => ["ko-kr", "ko"],
            var s when s.StartsWith("fr") => ["fr-fr", "fr"],
            var s when s.StartsWith("de") => ["de-de", "de"],
            var s when s.StartsWith("es") => ["es-es", "es"],
            _ => [norm.Split('-')[0], "en", "zh"],
        };

        var matched = new List<VoiceInformation>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (string pfx in prefixes)
        {
            foreach (var v in all)
            {
                if (v.Language.StartsWith(pfx, StringComparison.OrdinalIgnoreCase) && seen.Add(v.Id))
                    matched.Add(v);
            }
            if (matched.Count > 0) break;
        }

        if (matched.Count == 0) matched.AddRange(all);
        return matched
            .OrderByDescending(v => v.DisplayName.Contains("Natural", StringComparison.OrdinalIgnoreCase))
            .ToArray();
    }

    public static async Task<byte[]?> SynthesizeSystemVoiceToWavAsync(string text, string? sysVoiceId, string? language, CancellationToken ct = default)
    {
        string plain = CardVoiceEngine.PlainSpokenText(text);
        if (!plain.Any(char.IsLetterOrDigit)) return null;
        try
        {
            using var synth = new SpeechSynthesizer();
            var match = !string.IsNullOrEmpty(sysVoiceId)
                ? AvailableVoices.FirstOrDefault(v => v.Id == sysVoiceId)
                : BestSystemVoice(language);
            if (match is not null) synth.Voice = match;
            using var stream = await synth.SynthesizeTextToStreamAsync(plain).AsTask(ct);
            byte[] bytes = new byte[stream.Size];
            using var reader = new Windows.Storage.Streams.DataReader(stream.GetInputStreamAt(0));
            await reader.LoadAsync((uint)bytes.Length).AsTask(ct);
            reader.ReadBytes(bytes);
            return bytes;
        }
        catch { return null; }
    }

    public static VoiceInformation? BestSystemVoice(string? language) =>
        GetSystemVoicesForLanguage(language).FirstOrDefault();

    public static IReadOnlyList<SpeechVoiceOption> GetAllVoiceOptions(LibraryService library, string? bookId = null)
    {
        var list = new List<SpeechVoiceOption>();

        if (library.Mili.IsReadyToSpeak)
        {
            foreach (var s in library.Mili.GetAllSpeakers())
            {
                string? g = s.Gender == CharacterGender.M ? "male" : (s.Gender == CharacterGender.F ? "female" : null);
                list.Add(new SpeechVoiceOption(s.Id, $"✦ {s.Name}（米粒离线 · {s.Summary}）", true, SpeechVoiceKind.Mili, g, s.Lang));
            }
        }

        if (library.Pokka.IsReadyToSpeak)
        {
            foreach (var s in library.Pokka.GetAllSpeakers())
            {
                string? g = s.Gender == CharacterGender.M ? "male" : (s.Gender == CharacterGender.F ? "female" : null);
                string langTag = !string.IsNullOrWhiteSpace(s.Variety) ? s.Variety : s.Lang;
                list.Add(new SpeechVoiceOption(s.Id, $"✦ {s.Name}（Pokka 离线 · {s.Summary}）", true, SpeechVoiceKind.Pokka, g, langTag));
            }
        }

        if (library.NeuTts.IsReadyToSpeak)
        {
            foreach (var s in library.NeuTts.GetAllSpeakers())
            {
                string? g = s.Gender == CharacterGender.M ? "male" : (s.Gender == CharacterGender.F ? "female" : null);
                list.Add(new SpeechVoiceOption(s.Id, $"✦ {s.Name}（NeuTTS 离线 · {s.Summary}）", true, SpeechVoiceKind.NeuTts, g, s.Lang));
            }
        }

        if (library.Kokoro.IsInstalled)
        {
            foreach (var s in library.Kokoro.GetAllSpeakers())
            {
                string? g = s.Gender == CharacterGender.M ? "male" : (s.Gender == CharacterGender.F ? "female" : null);
                list.Add(new SpeechVoiceOption(s.Id, $"✦ {s.Name}（Kokoro 离线 · {s.Summary}）", true, SpeechVoiceKind.Kokoro, g, s.Lang));
            }
        }

        // Cloned cards (playable when linked to ElevenLabs cloud clone)
        foreach (var c in library.LiveVoice.GetClonedCards())
        {
            string? g = c.Gender == CharacterGender.M ? "male" : (c.Gender == CharacterGender.F ? "female" : null);
            list.Add(new SpeechVoiceOption(c.Id, $"✦ {c.Name}（克隆声音）", true, SpeechVoiceKind.ClonedCard, g, c.Lang));
        }

        foreach (var cv in library.CloudVoices.GetAllConfiguredVoices())
        {
            string pLabel = CloudVoiceService.ProviderDisplayName(cv.Provider, library.Prefs);
            bool recommended = cv.Provider is CloudTtsProvider.Edge or CloudTtsProvider.Free or CloudTtsProvider.Volcengine or CloudTtsProvider.Fish;
            list.Add(new SpeechVoiceOption(cv.FullId, $"☁ {cv.DisplayName}（{pLabel}）", recommended, SpeechVoiceKind.Cloud, cv.Gender, cv.Language));
        }

        foreach (var v in AvailableVoices)
        {
            string g = v.Gender == VoiceGender.Male ? "male" : "female";
            list.Add(new SpeechVoiceOption($"sys:{v.Id}", $"{v.DisplayName} ({v.Language}) · 本机离线", false, SpeechVoiceKind.System, g, v.Language));
        }
        return list;
    }

    public AudioPlayer(LibraryService library) : this(library, library.Prefs.VoiceId) { }

    public AudioPlayer(string? preferredVoiceId = null) : this(null, preferredVoiceId) { }

    internal AudioPlayer(LibraryService? library, string? preferredVoiceId, string? language = null)
    {
        _library = library;
        if (!string.IsNullOrWhiteSpace(language))
            _language = language.Trim();
        _uiQueue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        _synth = new SpeechSynthesizer();
        SetVoice(preferredVoiceId);

        _player = new MediaPlayer
        {
            AudioCategory = MediaPlayerAudioCategory.Speech,
            AutoPlay = false,
        };
        _player.CommandManager.IsEnabled = false;
        _player.MediaOpened += OnMediaOpened;
        _player.MediaFailed += OnMediaFailed;
        _player.MediaEnded += OnMediaEnded;

        var smtc = _player.SystemMediaTransportControls;
        smtc.IsEnabled = true;
        smtc.IsPlayEnabled = true;
        smtc.IsPauseEnabled = true;
        smtc.IsNextEnabled = true;
        smtc.IsPreviousEnabled = true;
        smtc.PlaybackStatus = MediaPlaybackStatus.Closed;
        smtc.ButtonPressed += OnSmtcButtonPressed;

        if (_uiQueue is not null)
        {
            _tickTimer = new Microsoft.UI.Xaml.DispatcherTimer { Interval = System.TimeSpan.FromMilliseconds(100) };
            _tickTimer.Tick += OnTickTimer;
        }

        if (_library is not null)
        {
            _library.Mili.Ready += OnOfflineModelReady;
            _library.Pokka.Ready += OnOfflineModelReady;
            _library.NeuTts.Ready += OnOfflineModelReady;
            _library.Kokoro.Ready += OnOfflineModelReady;
        }
    }

    private void OnOfflineModelReady()
    {
        void Handle()
        {
            if (_library is null || IsUsingPairedRecording) return;
            if (!_playing && _currentIndex < 0)
            {
                ReadyOfflineVoice = null;
                if (string.IsNullOrWhiteSpace(_library.Prefs.GetVoiceForLanguage(_language)))
                {
                    _configuredVoiceSpec = null;
                    SetVoice(null);
                }
                return;
            }
            if (!string.IsNullOrWhiteSpace(_library.Prefs.GetVoiceForLanguage(_language))
                && _library.Mili.ReadyOfflineVoice is null
                && _library.Pokka.ReadyOfflineVoice is null
                && _library.NeuTts.ReadyOfflineVoice is null
                && _library.Kokoro.ReadyOfflineVoice is null)
                return;
            if (_selectedMiliId is not null || _selectedPokkaId is not null || _selectedNeuTtsId is not null || _selectedKokoroId is not null || _selectedCardId is not null)
                return;

            string? candidate = _library.Mili.ReadyOfflineVoice
                ?? _library.Pokka.ReadyOfflineVoice
                ?? _library.NeuTts.ReadyOfflineVoice
                ?? _library.Kokoro.ReadyOfflineVoice
                ?? (_library.Pokka.IsReadyToSpeak ? _library.Pokka.DefaultNarrator(_language)?.Id : null)
                ?? (_library.Mili.IsReadyToSpeak ? _library.Mili.DefaultNarrator(_language)?.Id : null)
                ?? (_library.NeuTts.IsReadyToSpeak ? _library.NeuTts.DefaultNarrator(_language)?.Id : null)
                ?? (_library.Kokoro.IsInstalled ? _library.Kokoro.DefaultNarrator(_language)?.Id : null);
            if (!string.IsNullOrEmpty(candidate) && ReadyOfflineVoice != candidate)
            {
                ReadyOfflineVoice = candidate;
                ReadyOfflineVoiceChanged?.Invoke(ReadyOfflineVoice);
            }
        }
        if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(Handle);
        else Handle();
    }

    public void AcceptReadyOfflineVoice()
    {
        string? next = ReadyOfflineVoice;
        ReadyOfflineVoice = null;
        _library?.Mili.AcceptReadyOfflineVoice();
        _library?.Pokka.AcceptReadyOfflineVoice();
        _library?.NeuTts.AcceptReadyOfflineVoice();
        _library?.Kokoro.AcceptReadyOfflineVoice();
        ReadyOfflineVoiceChanged?.Invoke(null);
        if (!string.IsNullOrEmpty(next))
        {
            _configuredVoiceSpec = null;
            SetVoice(next);
        }
    }

    public void DismissReadyOfflineVoice()
    {
        ReadyOfflineVoice = null;
        _library?.Mili.DismissReadyOfflineVoice();
        _library?.Pokka.DismissReadyOfflineVoice();
        _library?.NeuTts.DismissReadyOfflineVoice();
        _library?.Kokoro.DismissReadyOfflineVoice();
        ReadyOfflineVoiceChanged?.Invoke(null);
    }

    public void SetBookContext(string? bookId, string? language)
    {
        _bookId = bookId;
        _language = string.IsNullOrWhiteSpace(language) ? "zh-Hans" : language;
        _sectionIndex = null;
        _speakerNames.Clear();
        _configuredVoiceSpec = null;
        var vol = BookVolumeStore.Load(_library?.Prefs, bookId);
        _followSystemVolume = vol.FollowSystem;
        _bookVolume = vol.ClampedVolume;
        _lastNonZeroVolume = vol.ClampedVolume >= BookVolumeStore.MinRestoreVolume
            ? vol.ClampedVolume
            : BookVolumeStore.DefaultRestoreVolume;
        ApplyCurrentVolume();
        VolumeChanged?.Invoke();
        if (_library is not null)
            SetVoice(_library.Prefs.GetVoiceForLanguage(_language));
    }

    private float _lastAppliedBoostGain = 1.0f;

    public void SetFollowSystemVolume(bool follow)
    {
        if (_followSystemVolume == follow) return;
        _followSystemVolume = follow;
        PersistAndApplyBookVolume();
    }

    public void SetBookVolume(float volume)
    {
        float clamped = BookVolumeStore.Clamp(volume);
        if (!_followSystemVolume && Math.Abs(_bookVolume - clamped) < 0.001f) return;
        _followSystemVolume = false;
        _bookVolume = clamped;
        if (clamped >= BookVolumeStore.MinRestoreVolume) _lastNonZeroVolume = clamped;
        PersistAndApplyBookVolume();
    }

    public void ToggleMute()
    {
        var (next, remembered) = BookVolumeStore.ToggleMute(VolumeState, _lastNonZeroVolume);
        _followSystemVolume = next.FollowSystem;
        _bookVolume = next.ClampedVolume;
        _lastNonZeroVolume = remembered;
        PersistAndApplyBookVolume();
    }

    private void PersistAndApplyBookVolume()
    {
        if (_library is not null && !string.IsNullOrWhiteSpace(_bookId))
        {
            BookVolumeStore.Save(_library.Prefs, _bookId, VolumeState);
            _library.SavePrefsDebounced();
        }
        ApplyCurrentVolume();
        // Refresh prefetched WAV clips ONLY when boost gain (> 1.0) actually changed;
        // adjustments within 0..100% apply instantaneously via _player.Volume with zero re-synthesis.
        float nextBoost = _followSystemVolume ? 1.0f : Math.Max(1.0f, _bookVolume);
        bool boostChanged = Math.Abs(nextBoost - _lastAppliedBoostGain) > 0.005f;
        _lastAppliedBoostGain = nextBoost;
        if (boostChanged && !IsUsingPairedRecording)
            ClearPrefetch();
        if (_pairedFillTtsPlayer is { } fill)
        {
            if (_followSystemVolume) fill.SetFollowSystemVolume(true);
            else fill.SetBookVolume(_bookVolume);
        }
        VolumeChanged?.Invoke();
    }

    private double CurrentFadeFactor() =>
        _isSleepFading ? Math.Clamp(_sleepRemainingSec / SleepFadeSeconds, 0.05, 1.0) : 1.0;

    private void ApplyCurrentVolume(double? fadeFactor = null)
    {
        double baseVol = IsUsingPairedRecording ? _pairedBaseVolume : 1.0;
        double eff = BookVolumeStore.EffectivePlaybackVolume(baseVol, VolumeState, fadeFactor ?? CurrentFadeFactor());
        try { _player.Volume = eff; }
        catch { }
    }

    public void SetSectionContext(uint sectionIndex, bool dramaMode)
    {
        if (_sectionIndex != sectionIndex || _dramaMode != dramaMode)
        {
            _sectionIndex = sectionIndex;
            _dramaMode = dramaMode;
            _speakerNames.Clear();
            ClearPrefetch();
        }
    }

    public void InvalidateRolesAndSpeakers()
    {
        _speakerNames.Clear();
        ClearPrefetch();
        if (_playing && !_usePairedRecording) ScheduleLookaheadDebounced(_currentIndex + 1);
    }

    public void UpdateSentencesInPlace(IReadOnlyList<string> sentences)
    {
        _sentences = sentences;
        ClearPrefetch();
        if (_playing && !_usePairedRecording) ScheduleLookahead(_currentIndex + 1);
    }

    // ---------- 20-Second Linear Sleep Fade-Out & ExtendSleep (1:1 Player.swift) ----------

    public void StartSleepTimer(int minutes)
    {
        int clamped = Math.Max(1, minutes);
        double secs = clamped * 60.0;
        _sleepMode = 1;
        _sleepSelectedMinutes = clamped;
        _sleepRemainingSec = secs;
        _lastSleepDisplayedMin = (int)Math.Ceiling(secs / 60.0);
        _sleepDeadlineUtc = DateTime.UtcNow.AddSeconds(secs);
        _sleepLastTickUtc = DateTime.UtcNow;
        _isSleepFading = false;
        _stopAfterSentence = false;
        _sleepTriggeredStop = false;
        _pairedSentenceEndStopSec = -1;
        RestoreVolume();
        EnsureTickTimer();
        SleepStateChanged?.Invoke();
    }

    public void SetSleepEndOfChapter()
    {
        _sleepMode = 2;
        _sleepSelectedMinutes = 0;
        _sleepRemainingSec = 0;
        _lastSleepDisplayedMin = -1;
        _sleepDeadlineUtc = null;
        _isSleepFading = false;
        _stopAfterSentence = false;
        _sleepTriggeredStop = false;
        _pairedSentenceEndStopSec = -1;
        RestoreVolume();
        SleepStateChanged?.Invoke();
    }

    public void SetSleepAfterSentence()
    {
        _sleepMode = 3;
        _sleepSelectedMinutes = 0;
        _sleepRemainingSec = 0;
        _lastSleepDisplayedMin = -1;
        _sleepDeadlineUtc = null;
        _isSleepFading = false;
        _stopAfterSentence = true;
        _sleepTriggeredStop = true;
        RestoreVolume();
        if (IsUsingPairedRecording && _library is not null && !string.IsNullOrEmpty(_pairedAudioBookId))
        {
            try
            {
                var bounds = _library.Core.AudiobookSentenceBounds(_pairedAudioBookId, _pairedGlobalPosSec);
                _pairedSentenceEndStopSec = bounds is not null ? bounds.T1 : _pairedGlobalPosSec + 0.5;
            }
            catch { _pairedSentenceEndStopSec = _pairedGlobalPosSec + 0.5; }
        }
        SleepStateChanged?.Invoke();
    }

    public void ExtendSleep(int addMinutes = 10)
    {
        double baseRem = _sleepDeadlineUtc is DateTime dl
            ? Math.Max(0, (dl - DateTime.UtcNow).TotalSeconds)
            : Math.Max(0, _sleepRemainingSec);
        double nextSec = baseRem + addMinutes * 60.0;
        _sleepMode = 1;
        _sleepSelectedMinutes = (int)Math.Ceiling(nextSec / 60.0);
        _sleepRemainingSec = nextSec;
        _lastSleepDisplayedMin = (int)Math.Ceiling(nextSec / 60.0);
        _sleepDeadlineUtc = DateTime.UtcNow.AddSeconds(nextSec);
        _sleepLastTickUtc = DateTime.UtcNow;
        _isSleepFading = false;
        _stopAfterSentence = false;
        _sleepTriggeredStop = false;
        _pairedSentenceEndStopSec = -1;
        RestoreVolume();
        EnsureTickTimer();
        SleepStateChanged?.Invoke();
    }

    public void CancelSleepTimer()
    {
        _sleepMode = 0;
        _sleepSelectedMinutes = 0;
        _sleepRemainingSec = 0;
        _lastSleepDisplayedMin = -1;
        _sleepDeadlineUtc = null;
        _isSleepFading = false;
        _stopAfterSentence = false;
        _sleepTriggeredStop = false;
        _pairedSentenceEndStopSec = -1;
        RestoreVolume();
        SleepStateChanged?.Invoke();
    }

    private void ExpireSleepTimerIfPastDeadline()
    {
        if (_sleepMode == 1 && _sleepDeadlineUtc is DateTime dl && DateTime.UtcNow >= dl)
        {
            _sleepMode = 0;
            _sleepRemainingSec = 0;
            _lastSleepDisplayedMin = -1;
            _sleepDeadlineUtc = null;
            _isSleepFading = false;
            _stopAfterSentence = false;
            _sleepTriggeredStop = false;
            RestoreVolume();
            SleepStateChanged?.Invoke();
        }
    }

    private void StopPairedFillTts()
    {
        var fill = Interlocked.Exchange(ref _pairedFillTtsPlayer, null);
        if (fill is not null)
        {
            try { fill.Stop(); fill.Dispose(); } catch { }
        }
        _pairedSpeakingUnread = false;
    }

    private void RestoreVolume()
    {
        ApplyCurrentVolume(fadeFactor: 1.0);
    }

    private void EnsureTickTimer()
    {
        if (_tickTimer is not null && !_tickTimer.IsEnabled)
            _tickTimer.Start();
    }

    // ---------- Paired Audiobook Recording Mode ("原声 / 听读书") ----------

    public void SetPairedRecording(string? audioBookId, AudioRecording? recording, SyncMap? map, bool useRecording)
    {
        bool wasPlaying = _playing;
        int curSent = Math.Max(0, _currentIndex);
        if (wasPlaying) Pause();
        StopPairedFillTts();

        _pairedAudioBookId = audioBookId;
        _pairedRecording = recording;
        _pairedMap = map;
        _usePairedRecording = useRecording && recording is not null && !string.IsNullOrEmpty(audioBookId);
        _pairedFileIndex = -1;
        _pairedLastReportedSentence = -1;
        _pairedLastReportedSection = uint.MaxValue;
        _pairedHeardCoverage = new AlignedPlaybackCoverage(map?.Rows);
        _pairedLastHeardGlobalSec = -1;
        _pairedLastMomentSkipTarget = -1;
        _pairedIgnoreExtraUntilSec = -1;
        _pairedSkippedHeadUntilUtc = DateTime.MinValue;
        _pairedHasActiveExtraNotice = false;
        _pairedSpeakingUnread = false;

        if (recording is not null && recording.Files.Length > 0)
        {
            _pairedFileOffsets = new double[recording.Files.Length];
            double acc = 0;
            for (int i = 0; i < recording.Files.Length; i++)
            {
                _pairedFileOffsets[i] = acc;
                acc += Math.Max(0.1, recording.Files[i].Seconds);
            }
            if (_library is not null && !string.IsNullOrEmpty(audioBookId) &&
                _library.Prefs.AudiobookLoudnessGain.TryGetValue(audioBookId, out float gain))
            {
                _pairedBaseVolume = Math.Clamp(gain, 0.35, 1.0);
            }
            else
            {
                _pairedBaseVolume = 1.0;
            }
        }
        else
        {
            _pairedFileOffsets = [];
            _pairedBaseVolume = 1.0;
        }

        if (wasPlaying && _sentences.Count > 0)
            Start(_sentences, curSent);
    }

    public double? LookupPairedTimeForSentence(uint section, int sentence)
    {
        if (_pairedMap is null) return null;
        var exact = _pairedMap.Rows.FirstOrDefault(r => r.Section == section && r.Sentence == (uint)sentence && r.By != SyncBy.Unread);
        if (exact is not null) return exact.T0Ms / 1000.0;

        var nearby = _pairedMap.Rows
            .Where(r => r.Section == section && r.By != SyncBy.Unread)
            .OrderBy(r => Math.Abs((int)r.Sentence - sentence))
            .FirstOrDefault();
        if (nearby is not null) return nearby.T0Ms / 1000.0;

        var ch = _pairedMap.Chapters.FirstOrDefault(c => c.BookSection == section);
        return ch?.T0;
    }

    public void SeekRecordingTo(double globalSeconds)
    {
        if (!IsUsingPairedRecording || _pairedRecording is null || _pairedFileOffsets.Length == 0) return;
        StopPairedFillTts();
        _pairedHeardCoverage.Reset();
        _pairedLastHeardGlobalSec = -1;
        _pairedLastReportedSection = uint.MaxValue;
        _pairedLastReportedSentence = -1;
        double total = _pairedRecording.Files.Sum(f => Math.Max(0.1, f.Seconds));
        double target = Math.Clamp(globalSeconds, 0, Math.Max(0, total - 0.1));
        _pairedGlobalPosSec = target;

        int fileIdx = 0;
        for (int i = 0; i < _pairedFileOffsets.Length && i < _pairedRecording.Files.Length; i++)
        {
            if (target >= _pairedFileOffsets[i]) fileIdx = i;
            else break;
        }
        double localSec = Math.Max(0, target - _pairedFileOffsets[fileIdx]);
        LoadAndPlayPairedFile(fileIdx, localSec, autoPlay: _playing);

        if (!_playing && _library is not null && !string.IsNullOrEmpty(_pairedAudioBookId))
        {
            try
            {
                var m = _library.Core.AudiobookMoment(_pairedAudioBookId, target);
                if (m.Hit is SyncHit.Sentence sh)
                {
                    _pairedLastReportedSection = sh.Section;
                    _pairedLastReportedSentence = (int)sh.SentenceValue;
                    _currentIndex = (int)sh.SentenceValue;
                    _sentenceStartedUtc = DateTime.UtcNow;
                    PairedSentenceActive?.Invoke(sh.Section, _currentIndex, 0, 0, false, null);
                    SentenceStarted?.Invoke(_currentIndex, 0, false);
                }
            }
            catch { }
        }
    }

    public void SkipExtraNow()
    {
        if (!IsUsingPairedRecording || _library is null || string.IsNullOrEmpty(_pairedAudioBookId)) return;
        try
        {
            var m = _library.Core.AudiobookMoment(_pairedAudioBookId, _pairedGlobalPosSec);
            if (m.Extra is { } ex)
            {
                _pairedIgnoreExtraUntilSec = -1;
                _pairedSkippedHeadUntilUtc = DateTime.MinValue;
                _pairedHasActiveExtraNotice = false;
                SeekRecordingTo(ex.T1 + 0.05);
                ExtraNoticeChanged?.Invoke(null, null, null);
            }
        }
        catch { }
    }

    public void PlaySkippedHeadNow(double fromSeconds)
    {
        if (!IsUsingPairedRecording || _library is null || string.IsNullOrEmpty(_pairedAudioBookId)) return;
        try
        {
            var m = _library.Core.AudiobookMoment(_pairedAudioBookId, fromSeconds);
            _pairedIgnoreExtraUntilSec = m.Extra?.T1 ?? (fromSeconds + 30.0);
        }
        catch { _pairedIgnoreExtraUntilSec = fromSeconds + 30.0; }
        _pairedSkippedHeadUntilUtc = DateTime.MinValue;
        _pairedHasActiveExtraNotice = false;
        SeekRecordingTo(fromSeconds);
        ExtraNoticeChanged?.Invoke(null, null, null);
    }

    private void LoadAndPlayPairedFile(int fileIdx, double localSec, bool autoPlay)
    {
        if (_pairedRecording is null || fileIdx < 0 || fileIdx >= _pairedRecording.Files.Length || _library is null)
            return;

        string rel = _pairedRecording.Files[fileIdx].Path;
        string fullPath = Path.IsPathRooted(rel) ? rel : Path.Combine(_library.DataDir, rel);
        if (!File.Exists(fullPath))
        {
            SynthesisError?.Invoke("找不到已配对的有声书音频文件，将改用朗读继续。");
            _usePairedRecording = false;
            _ = SpeakCurrentAsync();
            return;
        }

        try
        {
            bool clearer = false;
            try { clearer = _library.Core.AudiobookSkipSettings(_pairedAudioBookId!).ClearerVoice; } catch { }

            string playPath = fullPath;
            if (clearer)
            {
                string dspPath = Path.Combine(_library.DataDir, "audiobooks", _pairedAudioBookId!, $"clear-{fileIdx}.wav");
                if (File.Exists(dspPath))
                {
                    playPath = dspPath;
                }
                else
                {
                    // Kick off background VoiceTapDsp clearer-voice WAV render for seamless upgrade
                    string srcCapture = fullPath;
                    string bookCapture = _pairedAudioBookId!;
                    int idxCapture = fileIdx;
                    _ = Task.Run(async () =>
                    {
                        try
                        {
                            string scratch = Path.Combine(_library.DataDir, "audiobooks", bookCapture, "pcm-cache");
                            string pcm = await Aligner.EnsurePcm16kWavAsync(srcCapture, scratch, idxCapture, CancellationToken.None);
                            float gain = VoiceTapDsp.MeasureLoudnessFromWav(pcm);
                            _library.Prefs.AudiobookLoudnessGain[bookCapture] = gain;
                            VoiceTapDsp.ProcessWavFile(pcm, dspPath, gain, clearer: true);
                        }
                        catch { }
                    });
                }
            }

            if (_pairedFileIndex != fileIdx || _mountedSource is null)
            {
                _pairedFileIndex = fileIdx;
                MountPlayerSource(MediaSource.CreateFromUri(new Uri(playPath)), autoPlay: autoPlay, pairedSeekSec: localSec);
            }
            else if (_mediaOpenedForGeneration)
            {
                ApplyCurrentVolume();
                try { _player.PlaybackSession.PlaybackRate = _rate; } catch { }
                try { _player.PlaybackSession.Position = System.TimeSpan.FromSeconds(localSec); } catch { }
                if (autoPlay) _player.Play();
            }
            else
            {
                _pendingPairedSeekSec = localSec;
                _pendingAutoPlayOnOpen = autoPlay;
            }
            EnsureTickTimer();
        }
        catch (Exception ex)
        {
            SynthesisError?.Invoke(UserErrorFormatter.Format(ex, "音频播放失败，请检查文件或播放设备后重试"));
        }
    }

    private void OnTickTimer(object? sender, object e)
    {
        // 1. Sleep timer with 20s linear fade-out & wall-clock deadline (#28)
        if (_sleepMode == 1)
        {
            var now = DateTime.UtcNow;
            if (_sleepDeadlineUtc is DateTime dl)
            {
                _sleepRemainingSec = Math.Max(0, (dl - now).TotalSeconds);
            }
            else if (_playing)
            {
                double dt = Math.Clamp((now - _sleepLastTickUtc).TotalSeconds, 0, 2.0);
                _sleepRemainingSec = Math.Max(0, _sleepRemainingSec - dt);
            }
            _sleepLastTickUtc = now;

            if (!_playing)
            {
                if (_isSleepFading)
                {
                    _isSleepFading = false;
                    RestoreVolume();
                }
                if (_sleepRemainingSec <= 0)
                {
                    _sleepMode = 0;
                    _sleepDeadlineUtc = null;
                    _sleepRemainingSec = 0;
                    _lastSleepDisplayedMin = -1;
                    _stopAfterSentence = false;
                    _sleepTriggeredStop = false;
                    RestoreVolume();
                    SleepStateChanged?.Invoke();
                    return;
                }
                int pausedMin = (int)Math.Ceiling(_sleepRemainingSec / 60.0);
                if (pausedMin != _lastSleepDisplayedMin)
                {
                    _lastSleepDisplayedMin = pausedMin;
                    SleepStateChanged?.Invoke();
                }
            }
            else if (_sleepRemainingSec <= 0)
            {
                _sleepMode = 0;
                _sleepDeadlineUtc = null;
                _sleepRemainingSec = 0;
                _lastSleepDisplayedMin = -1;
                _isSleepFading = false;
                if (IsUsingPairedRecording)
                {
                    Pause();
                    RestoreVolume();
                    SleepStateChanged?.Invoke();
                    SleepStopped?.Invoke("睡眠定时已结束，已暂停并记住位置");
                }
                else
                {
                    bool activelyPlayingMedia = false;
                    try
                    {
                        activelyPlayingMedia = _player.Source is not null &&
                            _player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;
                    }
                    catch { }

                    if (!activelyPlayingMedia)
                    {
                        Pause();
                        RestoreVolume();
                        SleepStateChanged?.Invoke();
                        SleepStopped?.Invoke("睡眠定时已结束，已暂停并记住位置");
                    }
                    else
                    {
                        // Clean between-sentence stop for TTS (1:1 Player.swift)
                        _stopAfterSentence = true;
                        _sleepTriggeredStop = true;
                        SleepStateChanged?.Invoke();
                    }
                }
                return;
            }
            else
            {
                int curMin = (int)Math.Ceiling(_sleepRemainingSec / 60.0);
                if (curMin != _lastSleepDisplayedMin)
                {
                    _lastSleepDisplayedMin = curMin;
                    SleepStateChanged?.Invoke();
                }
                if (_sleepRemainingSec <= SleepFadeSeconds)
                {
                    _isSleepFading = true;
                    double frac = Math.Clamp(_sleepRemainingSec / SleepFadeSeconds, 0.05, 1.0);
                    ApplyCurrentVolume(fadeFactor: frac);
                }
            }
        }

        // 2. Standard TTS hardware playback-head drift sync + WinRT MediaPlayer stall recovery watchdog
        if (!IsUsingPairedRecording && _playing && _currentIndex >= 0 && _currentRawDurationMs > 0 && _mountedSource is not null)
        {
            try
            {
                var nowUtc = DateTime.UtcNow;
                var session = _player.PlaybackSession;
                var state = session.PlaybackState;
                double rawPosMs = Math.Max(0, session.Position.TotalMilliseconds);

                if (_mediaOpenedForGeneration)
                {
                    if (_watchdogLastPositionMs < 0 || Math.Abs(rawPosMs - _watchdogLastPositionMs) >= 10.0)
                    {
                        _watchdogLastPositionMs = rawPosMs;
                        _watchdogStallSinceUtc = nowUtc;
                        if (rawPosMs >= 150.0)
                            _mediaRecoveryAttempts = 0;
                    }

                    int totalMs = CurrentSentenceDurationMs;
                    int actualMs = Math.Clamp((int)(rawPosMs / Math.Max(0.5, _rate)), 0, totalMs);
                    double predictedMs = _lastSyncedSentence == _currentIndex
                        ? Math.Min(totalMs, _lastSyncedElapsedMs + (nowUtc - _lastSyncedAtUtc).TotalMilliseconds)
                        : -1_000.0;
                    if (Math.Abs(actualMs - predictedMs) >= 45.0)
                    {
                        _lastSyncedSentence = _currentIndex;
                        _lastSyncedElapsedMs = actualMs;
                        _lastSyncedAtUtc = nowUtc;
                        SentenceProgressSynced?.Invoke(_currentIndex, totalMs, actualMs, true);
                    }
                }

                double secSinceMount = (nowUtc - _sourceMountedUtc).TotalSeconds;
                double secSinceOpen = _mediaOpenedUtc is DateTime openedAt ? (nowUtc - openedAt).TotalSeconds : 0;
                double secStuck = _watchdogStallSinceUtc is DateTime stuckAt ? (nowUtc - stuckAt).TotalSeconds : 0;
                var action = EvaluatePlaybackWatchdog(
                    mediaOpened: _mediaOpenedForGeneration,
                    secondsSinceMount: secSinceMount,
                    secondsSinceOpen: secSinceOpen,
                    isPlaybackPlaying: state == MediaPlaybackState.Playing,
                    isPlaybackOpeningOrBuffering: state is MediaPlaybackState.Opening or MediaPlaybackState.Buffering,
                    positionMs: rawPosMs,
                    rawDurationMs: _currentRawDurationMs,
                    secondsPositionStuck: secStuck,
                    alreadyNudged: _watchdogNudged);

                switch (action)
                {
                    case PlaybackWatchdogAction.NudgePlay:
                        _watchdogNudged = true;
                        _watchdogStallSinceUtc = nowUtc;
                        ApplyCurrentVolume();
                        try { session.PlaybackRate = _rate; } catch { }
                        try { _player.Play(); } catch { }
                        break;
                    case PlaybackWatchdogAction.ReloadSentence:
                        TriggerMediaRecovery();
                        return;
                    case PlaybackWatchdogAction.CompleteAsEnded:
                        HandleMediaEndedCore(Volatile.Read(ref _mediaGeneration));
                        return;
                }
            }
            catch { }
        }

        // 3. Paired human-recording live tracking (words, moments, FillUnread, sentence-end stop)
        if (!IsUsingPairedRecording || !_playing || _pairedSpeakingUnread || _pairedRecording is null || _library is null || string.IsNullOrEmpty(_pairedAudioBookId))
            return;

        if (_pairedFileIndex < 0 || _pairedFileIndex >= _pairedFileOffsets.Length) return;

        double localSec = _player.PlaybackSession.Position.TotalSeconds;
        double prevHeardSec = _pairedLastHeardGlobalSec;
        _pairedGlobalPosSec = _pairedFileOffsets[_pairedFileIndex] + localSec;

        if (_pairedSentenceEndStopSec > 0 && _pairedGlobalPosSec >= _pairedSentenceEndStopSec)
        {
            if (prevHeardSec >= 0)
            {
                foreach (var row in _pairedHeardCoverage.Completed(prevHeardSec, _pairedGlobalPosSec, Math.Max(1.2, _rate * 0.5 + 0.4)))
                    SentenceCompleted?.Invoke(row.Section, (int)row.Sentence);
            }
            _pairedLastHeardGlobalSec = -1;
            _pairedSentenceEndStopSec = -1;
            _sleepMode = 0;
            Pause();
            SleepStateChanged?.Invoke();
            SleepStopped?.Invoke("本句已朗读完毕并暂停");
            return;
        }

        try
        {
            var moment = _library.Core.AudiobookMoment(_pairedAudioBookId, _pairedGlobalPosSec);

            // Handle skips (pauses, head/tail, middle)
            if (moment.SkipTo is double skipTarget && skipTarget > _pairedGlobalPosSec + 0.15)
            {
                bool blockedByUserOverride = moment.Extra is not null && _pairedGlobalPosSec < _pairedIgnoreExtraUntilSec;
                if (!blockedByUserOverride && Math.Abs(skipTarget - _pairedLastMomentSkipTarget) > 0.25)
                {
                    _pairedLastMomentSkipTarget = skipTarget;
                    double delta = skipTarget - _pairedGlobalPosSec;

                    // 1:1 AudiobookPlayer.swift: ONLY count pause cuts (Extra == null) into AudiobookAddSaved
                    if (moment.Extra is null && delta > 0.1 && delta < 30.0)
                    {
                        string abId = _pairedAudioBookId;
                        double savedDelta = delta;
                        _ = Task.Run(() =>
                        {
                            try { _library.Core.AudiobookAddSaved(abId, savedDelta); } catch { }
                        });
                    }
                    else if (moment.Extra is { } ex)
                    {
                        if (ex.Place == ExtraPlace.Tail)
                        {
                            Pause();
                            _pairedSkippedHeadUntilUtc = DateTime.MinValue;
                            _pairedHasActiveExtraNotice = true;
                            ExtraNoticeChanged?.Invoke("正文已播完，已跳过片尾", null, null);
                            return;
                        }
                        if (ex.Place == ExtraPlace.Head)
                        {
                            double headStart = ex.T0;
                            _pairedSkippedHeadUntilUtc = DateTime.UtcNow.AddSeconds(8.0);
                            _pairedHasActiveExtraNotice = true;
                            ExtraNoticeChanged?.Invoke($"跳过了片头（{(int)Math.Round(delta)} 秒）", "点这里听", () => PlaySkippedHeadNow(headStart));
                        }
                    }

                    SeekRecordingTo(skipTarget);
                    return;
                }
            }
            else if (moment.Extra is { } curEx && curEx.Place == ExtraPlace.Middle && _pairedGlobalPosSec >= _pairedIgnoreExtraUntilSec)
            {
                _pairedSkippedHeadUntilUtc = DateTime.MinValue;
                _pairedHasActiveExtraNotice = true;
                ExtraNoticeChanged?.Invoke("非正文片段", "跳过", SkipExtraNow);
            }
            else if (_pairedHasActiveExtraNotice && DateTime.UtcNow >= _pairedSkippedHeadUntilUtc)
            {
                _pairedHasActiveExtraNotice = false;
                ExtraNoticeChanged?.Invoke(null, null, null);
            }

            if (prevHeardSec >= 0)
            {
                foreach (var row in _pairedHeardCoverage.Completed(prevHeardSec, _pairedGlobalPosSec, Math.Max(1.2, _rate * 0.5 + 0.4)))
                    SentenceCompleted?.Invoke(row.Section, (int)row.Sentence);
            }
            _pairedLastHeardGlobalSec = _pairedGlobalPosSec;

            if (moment.Hit is SyncHit.Sentence sh)
            {
                int sentIdx = (int)sh.SentenceValue;
                if (sh.Section != _pairedLastReportedSection || sentIdx != _pairedLastReportedSentence)
                {
                    if (_sleepMode == 2 && _pairedLastReportedSection != uint.MaxValue && sh.Section != _pairedLastReportedSection)
                    {
                        _sleepMode = 0;
                        _sleepDeadlineUtc = null;
                        _sleepRemainingSec = 0;
                        Pause();
                        RestoreVolume();
                        SleepStateChanged?.Invoke();
                        SleepStopped?.Invoke("本章播完，已暂停并记住位置");
                        return;
                    }

                    // Check FillUnread: did the narrator skip any unread sentences right before this one?
                    bool fillUnread = false;
                    try { fillUnread = _library.Core.AudiobookSkipSettings(_pairedAudioBookId).FillUnread; } catch { }
                    if (fillUnread && _pairedLastReportedSection == sh.Section && sentIdx > _pairedLastReportedSentence + 1 && _pairedMap is not null)
                    {
                        var unreadRun = _pairedMap.Rows
                            .Where(r => r.Section == sh.Section && r.Sentence > (uint)_pairedLastReportedSentence && r.Sentence < sh.SentenceValue && r.By == SyncBy.Unread)
                            .OrderBy(r => r.Sentence)
                            .Select(r => (int)r.Sentence)
                            .ToArray();
                        if (unreadRun.Length > 0)
                        {
                            _pairedLastReportedSentence = sentIdx;
                            _ = SpeakPairedUnreadRunAsync(sh.Section, unreadRun);
                            return;
                        }
                    }

                    _pairedLastReportedSection = sh.Section;
                    _pairedLastReportedSentence = sentIdx;
                    _currentIndex = sentIdx;
                    _sentenceStartedUtc = DateTime.UtcNow;

                    int durMs = 2500;
                    int elapsedMs = 0;
                    int[]? wordPayload = null;
                    try
                    {
                        var bounds = _library.Core.AudiobookSentenceBounds(_pairedAudioBookId, _pairedGlobalPosSec);
                        double t0 = bounds?.T0 ?? _pairedGlobalPosSec;
                        double t1 = bounds?.T1 ?? (_pairedGlobalPosSec + 2.5);
                        durMs = Math.Max(300, (int)Math.Round((t1 - t0) * 1000.0 / Math.Max(0.5, _rate)));
                        elapsedMs = Math.Clamp((int)Math.Round((_pairedGlobalPosSec - t0) * 1000.0 / Math.Max(0.5, _rate)), 0, durMs);

                        bool wordFollow = _library.Core.AudiobookSkipSettings(_pairedAudioBookId).WordFollow;
                        if (wordFollow)
                        {
                            var units = _library.Core.AudiobookUnits(_pairedAudioBookId, sh.Section, sh.SentenceValue);
                            if (units.Length >= 2)
                            {
                                wordPayload = new int[units.Length * 2];
                                for (int i = 0; i < units.Length; i++)
                                {
                                    wordPayload[i * 2] = (int)units[i].At;
                                    wordPayload[i * 2 + 1] = Math.Max(0, (int)Math.Round((units[i].Seconds - t0) * 1000.0 / Math.Max(0.5, _rate)));
                                }
                            }
                        }
                    }
                    catch { }

                    PairedSentenceActive?.Invoke(sh.Section, sentIdx, durMs, elapsedMs, true, wordPayload);
                }
            }
        }
        catch { }
    }

    private async Task SpeakPairedUnreadRunAsync(uint section, int[] unreadSentenceIndices)
    {
        if (_library is null) return;
        StopPairedFillTts();
        _pairedSpeakingUnread = true;
        var tts = new AudioPlayer(_library);
        try { App.CurrentApp?.BindAudioClaimOwner(tts, this); } catch { }
        _pairedFillTtsPlayer = tts;
        try
        {
            _player.Pause();
            ExtraNoticeChanged?.Invoke("原声跳过了几句，正用朗读补上…", null, null);
            tts.SetBookContext(_bookId, _language);
            tts.SetRate(_rate);
            if (unreadSentenceIndices.Length > 0)
                _library.Analytics.TrackTtsStarted(tts.ActiveTtsEngineKey, "audiobook");
            foreach (int idx in unreadSentenceIndices)
            {
                if (!_playing || !ReferenceEquals(_pairedFillTtsPlayer, tts)) return;
                if (idx >= 0 && idx < _sentences.Count)
                {
                    string txt = _sentences[idx];
                    if (!string.IsNullOrWhiteSpace(txt))
                    {
                        PairedSentenceActive?.Invoke(section, idx, Math.Max(800, txt.Length * 180), 0, true, null);
                        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                        void OnDone() => done.TrySetResult();
                        void OnState(bool p) { if (!p) done.TrySetResult(); }
                        tts.SentenceFinished += OnDone;
                        tts.PlayStateChanged += OnState;
                        try
                        {
                            await tts.SpeakSentenceAsync(txt, _bookTitle, _chapterTitle, _bookId, _language);
                            await Task.WhenAny(done.Task, Task.Delay(20_000));
                        }
                        finally
                        {
                            tts.SentenceFinished -= OnDone;
                            tts.PlayStateChanged -= OnState;
                        }
                    }
                }
            }
        }
        catch { }
        finally
        {
            if (ReferenceEquals(Interlocked.CompareExchange(ref _pairedFillTtsPlayer, null, tts), tts))
            {
                try { tts.Stop(); tts.Dispose(); } catch { }
                _pairedSpeakingUnread = false;
                ExtraNoticeChanged?.Invoke(null, null, null);
                if (_playing) _player.Play();
            }
        }
    }

    public void SetVoice(string? voiceId)
    {
        string raw = CastScriptWorker.NormalizeVoiceId(voiceId) ?? "";
        string spec = $"{_language}|{raw}";
        if (_configuredVoiceSpec is not null
            && string.Equals(_configuredVoiceSpec, spec, StringComparison.Ordinal)
            && (_selectedMiliId is not null || _selectedPokkaId is not null || _selectedNeuTtsId is not null || _selectedKokoroId is not null || _selectedCardId is not null || _selectedCloudId is not null || _selectedSystemVoice is not null))
        {
            return;
        }
        _configuredVoiceSpec = spec;

        ClearPrefetch();
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        _selectedMiliId = null;
        _selectedPokkaId = null;
        _selectedNeuTtsId = null;
        _selectedKokoroId = null;
        _selectedCardId = null;
        _selectedCloudId = null;

        if (CloudVoiceService.TryParseFullId(raw, out var cp, out var cvId))
        {
            if (cp == CloudTtsProvider.Free &&
                (_library is null || !_library.Prefs.CloudVoiceBaseUrls.TryGetValue("free", out var cfUrl) || string.IsNullOrWhiteSpace(cfUrl)))
            {
                cvId = CloudVoiceService.NormalizeFreeVoiceId(cvId, _language);
                raw = $"cloud.free.{cvId}";
            }
            _selectedCloudId = raw;
            var entry = _library?.CloudVoices.GetVoices(cp).FirstOrDefault(x => x.VoiceId == cvId);
            _voiceDisplayName = entry is not null ? $"{entry.DisplayName} · 云端语音" : $"{cvId} · 云端语音";
        }
        else if (raw.StartsWith("mili.", StringComparison.Ordinal))
        {
            var speaker = _library?.Mili.FindSpeaker(raw);
            _selectedMiliId = speaker?.Id ?? raw;
            _voiceDisplayName = speaker is not null ? $"{speaker.Name} · 米粒离线" : "米粒离线";
        }
        else if (raw.StartsWith("pokka.", StringComparison.Ordinal))
        {
            var speaker = _library?.Pokka.FindSpeaker(raw);
            _selectedPokkaId = speaker?.Id ?? raw;
            _voiceDisplayName = speaker is not null ? $"{speaker.Name} · Pokka 离线" : "Pokka 离线";
        }
        else if (raw.StartsWith("neutts.", StringComparison.Ordinal))
        {
            var speaker = _library?.NeuTts.FindSpeaker(raw);
            _selectedNeuTtsId = speaker?.Id ?? raw;
            _voiceDisplayName = speaker is not null ? $"{speaker.Name} · NeuTTS 离线" : "NeuTTS 离线";
        }
        else if (raw.StartsWith("kokoro.", StringComparison.Ordinal))
        {
            var speaker = _library?.Kokoro.FindSpeaker(raw);
            _selectedKokoroId = speaker?.Id ?? raw;
            _voiceDisplayName = speaker is not null ? $"{speaker.Name} · Kokoro 离线" : "Kokoro 离线";
        }
        else if (raw.StartsWith("card.", StringComparison.Ordinal) || raw.StartsWith("cloned.", StringComparison.Ordinal))
        {
            var card = FindCard(raw);
            _selectedCardId = card?.Id ?? raw;
            _voiceDisplayName = card is not null ? $"{card.Name} · 离线人声" : "离线人声";
        }
        else if (string.IsNullOrWhiteSpace(raw) && _library?.Pokka.IsReadyToSpeak == true && _library.Pokka.DefaultNarrator(_language) is { } pNarrator)
        {
            _selectedPokkaId = pNarrator.Id;
            _voiceDisplayName = $"{pNarrator.Name} · Pokka 离线";
        }
        else if (string.IsNullOrWhiteSpace(raw) && _library?.Mili.IsReadyToSpeak == true && _library.Mili.DefaultNarrator(_language) is { } mNarrator)
        {
            _selectedMiliId = mNarrator.Id;
            _voiceDisplayName = $"{mNarrator.Name} · 米粒离线";
        }
        else if (string.IsNullOrWhiteSpace(raw) && _library?.NeuTts.IsReadyToSpeak == true && NeuTtsVoiceModel.SupportsLanguage(_language))
        {
            var nNarrator = _library.NeuTts.DefaultNarrator(_language);
            if (nNarrator is not null)
            {
                _selectedNeuTtsId = nNarrator.Id;
                _voiceDisplayName = $"{nNarrator.Name} · NeuTTS 离线";
            }
        }
        else if (string.IsNullOrWhiteSpace(raw) && _library?.Kokoro.IsInstalled == true && CardVoiceEngine.SpeaksLanguage(_language))
        {
            var kNarrator = _library.Kokoro.DefaultNarrator(_language);
            if (kNarrator is not null)
            {
                _selectedKokoroId = kNarrator.Id;
                _voiceDisplayName = $"{kNarrator.Name} · Kokoro 离线";
            }
        }
        else if (string.IsNullOrWhiteSpace(raw) && DevicePrefs.VoiceLanguage(_language) is "zh" or "en"
            && _library?.CloudVoices.IsConfigured(CloudTtsProvider.Free) == true)
        {
            bool isEn = _language.StartsWith("en", StringComparison.OrdinalIgnoreCase);
            bool preferUk = isEn && (_language.StartsWith("en-GB", StringComparison.OrdinalIgnoreCase) || _library.Prefs.ForeignAccent == "uk");
            string freeId = isEn ? (preferUk ? "en_uk" : "en_us") : "zh_baidu";
            _selectedCloudId = $"cloud.free.{freeId}";
            string freeName = CloudVoiceService.FreeBuiltinVoices
                .FirstOrDefault(v => string.Equals(v.Id, freeId, StringComparison.OrdinalIgnoreCase)).Name;
            string shortName = !string.IsNullOrEmpty(freeName) ? freeName.Split(" · ")[0] : freeId;
            _voiceDisplayName = $"{shortName} · 免密钥在线";
        }

        if (_selectedKokoroId is not null && _library is not null)
        {
            KokoroEngine.Instance.Prewarm(_library.Core, _library.Kokoro);
        }

        if (_selectedMiliId is null && _selectedPokkaId is null && _selectedNeuTtsId is null && _selectedKokoroId is null && _selectedCardId is null && _selectedCloudId is null)
        {
            string sysId = raw.StartsWith("sys:", StringComparison.Ordinal) ? raw[4..] : raw;
            var voices = AvailableVoices;
            VoiceInformation? chosen = !string.IsNullOrWhiteSpace(sysId)
                ? voices.FirstOrDefault(v => v.Id == sysId)
                : null;
            chosen ??= BestSystemVoice(_language);
            _selectedSystemVoice = chosen;

            if (chosen is not null && _synthLock.Wait(0))
            {
                try { _synth.Voice = chosen; }
                finally { _synthLock.Release(); }
            }
            _voiceDisplayName = chosen?.DisplayName ?? "系统语音";
        }

        if (_playing && !IsUsingPairedRecording)
        {
            _ = SpeakCurrentAsync();
        }
        else if (!_playing && !IsUsingPairedRecording && _sentences.Count > 0)
        {
            _currentRawDurationMs = 0;
            ClearMountedSource(pauseFirst: true);
        }
    }

    public void FallbackToSystemVoice()
    {
        _configuredVoiceSpec = null;
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        _selectedMiliId = null;
        _selectedPokkaId = null;
        _selectedNeuTtsId = null;
        _selectedKokoroId = null;
        _selectedCardId = null;
        _selectedCloudId = null;
        var sys = BestSystemVoice(_language);
        _selectedSystemVoice = sys;
        if (sys is not null && _library is not null)
        {
            _library.Prefs.SetVoiceForLanguage(_language, $"sys:{sys.Id}");
            _library.SavePrefs();
        }
        if (sys is not null && _synthLock.Wait(0))
        {
            try { _synth.Voice = sys; }
            finally { _synthLock.Release(); }
        }
        _voiceDisplayName = sys?.DisplayName ?? "系统语音";
        ClearPrefetch();
        if (_playing) _ = SpeakCurrentAsync();
        else if (_currentIndex >= 0 && _currentIndex < _sentences.Count) Resume();
    }

    private VoiceCard? FindCard(string? cardId)
    {
        string? norm = CastScriptWorker.NormalizeVoiceId(cardId);
        if (string.IsNullOrEmpty(norm) || _library is null) return null;
        var local = _library.LiveVoice.GetClonedCards().FirstOrDefault(c => c.Id == norm);
        if (local is not null) return local;
        try { return _library.Core.CardFind(_bookId, norm); }
        catch { return null; }
    }

    // ---------- Cancellable Singleton Voice Preview (1:1 Voice.swift Previewer) ----------

    public static void StopActivePreview()
    {
        lock (PreviewGate)
        {
            try { ActivePreviewCts?.Cancel(); } catch { }
            try { ActivePreviewCts?.Dispose(); } catch { }
            ActivePreviewCts = null;
            try { ActivePreviewPlayer?.Dispose(); } catch { }
            ActivePreviewPlayer = null;
        }
    }

    public static Task PreviewVoiceAsync(LibraryService library, string? voiceId, double rate, string sampleText) =>
        PlayPreviewToEndAsync(library, voiceId, rate, sampleText, 12000);

    public static async Task<bool> PreviewVoiceWithActingAsync(
        LibraryService library,
        string? voiceId,
        string? language,
        double rate,
        string sampleText,
        CloudVoiceActing? acting,
        int timeoutMs = 15000)
    {
        if (acting is null || acting.IsFlat)
            return await PlayPreviewToEndAsync(library, voiceId, rate, sampleText, timeoutMs, language);

        StopActivePreview();
        var cts = new CancellationTokenSource();
        var preview = new AudioPlayer(library, voiceId, language);
        lock (PreviewGate)
        {
            ActivePreviewCts = cts;
            ActivePreviewPlayer = preview;
        }

        try
        {
            try { App.CurrentApp?.ClaimAudioPlayback(preview, StopActivePreview); } catch { }
            byte[]? wav = await preview.SynthesizeVoiceWavAsync(sampleText, voiceId, acting, cts.Token);
            if (wav is not { Length: > 44 } || cts.IsCancellationRequested)
                return false;

            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(wav.AsBuffer()).AsTask(cts.Token);
            stream.Seek(0);
            var source = MediaSource.CreateFromStream(stream, "audio/wav");
            var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            void OnEnded(MediaPlayer _, object __) => tcs.TrySetResult(true);
            void OnFailed(MediaPlayer _, MediaPlayerFailedEventArgs __) => tcs.TrySetResult(false);

            preview._player.MediaEnded += OnEnded;
            preview._player.MediaFailed += OnFailed;
            try
            {
                preview._player.PlaybackSession.PlaybackRate = Math.Clamp(rate, 0.5, 3.0);
                preview._player.Source = source;
                preview._player.Play();
                using var reg = cts.Token.Register(() => tcs.TrySetResult(false));
                var done = await Task.WhenAny(tcs.Task, Task.Delay(timeoutMs, cts.Token));
                return done == tcs.Task && !cts.IsCancellationRequested && await tcs.Task;
            }
            finally
            {
                preview._player.MediaEnded -= OnEnded;
                preview._player.MediaFailed -= OnFailed;
                try { preview._player.Pause(); } catch { }
                try { preview._player.Source = null; } catch { }
                try { source.Dispose(); } catch { }
            }
        }
        catch (OperationCanceledException) { return false; }
        catch { return false; }
        finally
        {
            lock (PreviewGate)
            {
                if (ReferenceEquals(ActivePreviewPlayer, preview))
                {
                    ActivePreviewPlayer = null;
                    ActivePreviewCts = null;
                }
            }
            try { preview.Dispose(); } catch { }
            try { cts.Dispose(); } catch { }
        }
    }

    internal double? CurrentSpeechProgress
    {
        get
        {
            if (!_playing || _currentRawDurationMs <= 0) return null;
            try { return _player.PlaybackSession.Position.TotalMilliseconds / _currentRawDurationMs; }
            catch (ObjectDisposedException) { return null; }
            catch (System.Runtime.InteropServices.COMException) { return null; }
        }
    }

    internal static double? PreviewProgress
    {
        get
        {
            AudioPlayer? preview;
            lock (PreviewGate) preview = ActivePreviewPlayer;
            return preview?.CurrentSpeechProgress;
        }
    }

    public const string ForeignVoiceSystemSentinel = "system";

    public enum ForeignWordVoiceMode
    {
        FollowReading,
        System,
        Explicit,
    }

    internal static ForeignWordVoiceMode ClassifyForeignWordVoicePref(string? pref) => (pref ?? "").Trim() switch
    {
        "" => ForeignWordVoiceMode.FollowReading,
        ForeignVoiceSystemSentinel => ForeignWordVoiceMode.System,
        _ => ForeignWordVoiceMode.Explicit,
    };

    internal static string EffectiveForeignWordLanguage(string? language, string? foreignAccent)
    {
        string lang = string.IsNullOrWhiteSpace(language) ? "en" : language.Trim();
        if (lang.StartsWith("en", StringComparison.OrdinalIgnoreCase))
            return string.Equals(foreignAccent, "us", StringComparison.OrdinalIgnoreCase) ? "en-US" : "en-GB";
        return lang;
    }

    private static bool IsExplicitVoiceAvailable(LibraryService library, string rawVoiceId, out string resolvedId)
    {
        string norm = CastScriptWorker.NormalizeVoiceId(rawVoiceId) ?? rawVoiceId.Trim();
        resolvedId = norm;
        if (string.IsNullOrWhiteSpace(norm)) return false;

        if (CloudVoiceService.TryParseFullId(norm, out var cp, out _))
            return library.CloudVoices.IsConfigured(cp);

        if (norm.StartsWith("mili.", StringComparison.Ordinal))
            return library.Mili.IsReadyToSpeak && library.Mili.FindSpeaker(norm) is not null;

        if (norm.StartsWith("pokka.", StringComparison.Ordinal))
            return library.Pokka.IsReadyToSpeak && library.Pokka.FindSpeakerInInstalledTiers(norm, out _) is not null;

        if (norm.StartsWith("neutts.", StringComparison.Ordinal))
            return library.NeuTts.IsReadyToSpeak && library.NeuTts.FindSpeaker(norm) is not null;

        if (norm.StartsWith("kokoro.", StringComparison.Ordinal))
            return library.Kokoro.IsInstalled && library.Kokoro.FindSpeaker(norm) is not null;

        if (norm.StartsWith("card.", StringComparison.Ordinal) || norm.StartsWith("cloned.", StringComparison.Ordinal))
        {
            return library.LiveVoice.GetClonedCards().Any(c => c.Id == norm);
        }

        string sysId = norm.StartsWith("sys:", StringComparison.Ordinal) ? norm[4..] : norm;
        var sysVoice = AvailableVoices.FirstOrDefault(v => v.Id == sysId);
        if (sysVoice is not null)
        {
            resolvedId = $"sys:{sysVoice.Id}";
            return true;
        }
        return false;
    }

    public static bool MatchesForeignVoiceQuickOption(
        string title,
        string subtitle,
        string? badge,
        string searchKeywords,
        string? query)
    {
        string trimmed = (query ?? "").Trim();
        if (trimmed.Length == 0) return true;
        string[] terms = trimmed.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        string hay = $"{title} {subtitle} {badge ?? ""} {searchKeywords}";
        return terms.All(t => hay.Contains(t, StringComparison.OrdinalIgnoreCase));
    }

    public static string FormatForeignWordVoiceLabel(LibraryService library, string? prefOverride = null)
    {
        string pref = (prefOverride ?? library.Prefs.ForeignVoiceId ?? "").Trim();
        return ClassifyForeignWordVoicePref(pref) switch
        {
            ForeignWordVoiceMode.FollowReading => L10n.T("跟随朗读设置"),
            ForeignWordVoiceMode.System => L10n.T("系统自带语音"),
            ForeignWordVoiceMode.Explicit => FormatExplicitVoiceName(library, pref),
            _ => L10n.T("跟随朗读设置"),
        };
    }

    private static string FormatExplicitVoiceName(LibraryService library, string rawVoiceId)
    {
        string norm = CastScriptWorker.NormalizeVoiceId(rawVoiceId) ?? rawVoiceId.Trim();
        var hit = GetAllVoiceOptions(library).FirstOrDefault(v =>
            string.Equals(v.Id, rawVoiceId, StringComparison.OrdinalIgnoreCase)
            || string.Equals(CastScriptWorker.NormalizeVoiceId(v.Id) ?? v.Id, norm, StringComparison.OrdinalIgnoreCase));
        if (hit is not null) return hit.Label.TrimStart('✦', '☁', ' ');
        if (CloudVoiceService.TryParseFullId(norm, out var cp, out var cvId))
            return $"{cvId}（{CloudVoiceService.ProviderDisplayName(cp, library.Prefs)}）";
        return norm;
    }

    public static async Task<bool> PlayPreviewToEndAsync(
        LibraryService library,
        string? voiceId,
        double rate,
        string sampleText,
        int timeoutMs = 90000,
        string? language = null,
        Action<string>? onError = null)
    {
        StopActivePreview();
        var cts = new CancellationTokenSource();
        var preview = new AudioPlayer(library, voiceId, language);
        lock (PreviewGate)
        {
            ActivePreviewCts = cts;
            ActivePreviewPlayer = preview;
        }

        try
        {
            try { App.CurrentApp?.ClaimAudioPlayback(preview, StopActivePreview); } catch { }
            preview.SetRate(rate);
            var tcs = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            preview.SectionFinished += () => tcs.TrySetResult(true);
            preview.SentenceFinished += () => tcs.TrySetResult(true);
            preview.SynthesisError += err =>
            {
                onError?.Invoke(err);
                tcs.TrySetResult(false);
            };
            using var reg = cts.Token.Register(() => tcs.TrySetResult(false));
            preview.Start([sampleText], 0);
            var ended = await Task.WhenAny(tcs.Task, Task.Delay(timeoutMs, cts.Token));
            return ended == tcs.Task && !cts.IsCancellationRequested && await tcs.Task;
        }
        catch (OperationCanceledException) { return false; }
        finally
        {
            lock (PreviewGate)
            {
                if (ReferenceEquals(ActivePreviewPlayer, preview))
                {
                    ActivePreviewPlayer = null;
                    ActivePreviewCts = null;
                }
            }
            try { preview.Dispose(); } catch { }
            try { cts.Dispose(); } catch { }
        }
    }

    public static Task PreviewVoiceAsync(string? voiceId, double rate, string sampleText) =>
        PreviewVoiceRawAsync(voiceId, rate, sampleText);

    internal static Task PreviewWavBytesAsync(byte[] wav) =>
        VoiceCloneAndDramaDialogs.PlayWavBytesOnceAsync(wav);

    public static async Task SpeakForeignWordAsync(
        LibraryService library,
        string word,
        string? language = null,
        string? prefOverride = null,
        Action<string>? onError = null)
    {
        if (string.IsNullOrWhiteSpace(word)) return;
        string wantLang = EffectiveForeignWordLanguage(language, library.Prefs.ForeignAccent);
        string pref = (prefOverride ?? library.Prefs.ForeignVoiceId ?? "").Trim();

        switch (ClassifyForeignWordVoicePref(pref))
        {
            case ForeignWordVoiceMode.System:
            {
                var chosen = AvailableVoices.FirstOrDefault(v => string.Equals(v.Language, wantLang, StringComparison.OrdinalIgnoreCase))
                    ?? BestSystemVoice(wantLang);
                if (chosen is null)
                {
                    onError?.Invoke(L10n.T("系统语音暂不可用，请重试或切换其他声音"));
                    return;
                }
                await PlayPreviewToEndAsync(library, "sys:" + chosen.Id, 0.9, word, timeoutMs: 12000, language: wantLang, onError: onError);
                return;
            }
            case ForeignWordVoiceMode.Explicit:
            {
                if (!IsExplicitVoiceAvailable(library, pref, out string resolvedId))
                {
                    onError?.Invoke(L10n.T("当前所选查词声音不可用，请在「设置 · 外文」中重新选择"));
                    return;
                }
                await PlayPreviewToEndAsync(library, resolvedId, 0.9, word, timeoutMs: 12000, language: wantLang, onError: onError);
                return;
            }
            case ForeignWordVoiceMode.FollowReading:
            default:
            {
                string savedReading = (library.Prefs.GetVoiceForLanguage(wantLang) ?? "").Trim();
                if (!string.IsNullOrEmpty(savedReading))
                {
                    if (!IsExplicitVoiceAvailable(library, savedReading, out string resolvedId))
                    {
                        onError?.Invoke(L10n.T("当前朗读声音不可用，请在「设置 · 朗读」或「设置 · 外文」中重新选择"));
                        return;
                    }
                    await PlayPreviewToEndAsync(library, resolvedId, 0.9, word, timeoutMs: 12000, language: wantLang, onError: onError);
                }
                else
                {
                    await PlayPreviewToEndAsync(library, "", 0.9, word, timeoutMs: 12000, language: wantLang, onError: onError);
                }
                return;
            }
        }
    }

    private static async Task PreviewVoiceRawAsync(string? voiceId, double rate, string sampleText)
    {
        StopActivePreview();
        var cts = new CancellationTokenSource();
        var preview = new AudioPlayer(voiceId);
        lock (PreviewGate)
        {
            ActivePreviewCts = cts;
            ActivePreviewPlayer = preview;
        }
        try
        {
            try { App.CurrentApp?.ClaimAudioPlayback(preview, StopActivePreview); } catch { }
            preview.SetRate(rate);
            var tcs = new TaskCompletionSource();
            preview.SectionFinished += () => tcs.TrySetResult();
            using var reg = cts.Token.Register(() => tcs.TrySetResult());
            preview.Start([sampleText], 0);
            await Task.WhenAny(tcs.Task, Task.Delay(8000, cts.Token));
        }
        catch (OperationCanceledException) { }
        finally
        {
            lock (PreviewGate)
            {
                if (ReferenceEquals(ActivePreviewPlayer, preview))
                {
                    ActivePreviewPlayer = null;
                    ActivePreviewCts = null;
                }
            }
            try { preview.Dispose(); } catch { }
            try { cts.Dispose(); } catch { }
        }
    }

    public void SetMetadata(string bookTitle, string chapterTitle, string? coverPath = null)
    {
        _bookTitle = bookTitle;
        _chapterTitle = chapterTitle;
        if (coverPath is not null) _coverPath = coverPath;
        UpdateSmtcMetadata();
    }

    public void SetRate(double rate)
    {
        _rate = Math.Clamp(rate, 0.5, 3.0);
        if (_mediaOpenedForGeneration)
        {
            try { _player.PlaybackSession.PlaybackRate = _rate; } catch { }
        }
        if (_playing && !IsUsingPairedRecording && _currentIndex >= 0 && _currentRawDurationMs > 0 && _mediaOpenedForGeneration)
        {
            int totalMs = CurrentSentenceDurationMs;
            int elapsedMs = Math.Clamp((int)(_player.PlaybackSession.Position.TotalMilliseconds / _rate), 0, totalMs);
            _lastSyncedSentence = _currentIndex;
            _lastSyncedElapsedMs = elapsedMs;
            _lastSyncedAtUtc = DateTime.UtcNow;
            SentenceProgressSynced?.Invoke(_currentIndex, totalMs, elapsedMs, true);
        }
    }

    internal bool TrySeekStepSentence(uint section, bool dramaMode, IReadOnlyList<string> sentences, int index)
    {
        if (!_stepBySentence || _singleSentenceMode || IsUsingPairedRecording ||
            _sectionIndex != section || _dramaMode != dramaMode || sentences.Count == 0)
            return false;

        if (!ReferenceEquals(sentences, _sentences))
            _sentences = sentences;
        ExpireSleepTimerIfPastDeadline();
        _isSleepFading = false;
        RestoreVolume();
        _currentIndex = Math.Clamp(index, 0, _sentences.Count - 1);
        ReplayCurrent();
        return true;
    }

    public void Start(IReadOnlyList<string> sentences, int startIndex)
    {
        StopInternal(notify: false, clearAudioCache: _singleSentenceMode);
        ExpireSleepTimerIfPastDeadline();
        _singleSentenceMode = false;
        _sentences = sentences;
        if (_sentences.Count == 0) return;

        int clamped = Math.Clamp(startIndex, 0, _sentences.Count - 1);
        int speakable = -1;
        for (int i = clamped; i < _sentences.Count; i++)
        {
            if (!string.IsNullOrWhiteSpace(_sentences[i]))
            {
                speakable = i;
                break;
            }
        }
        if (speakable < 0) return;

        _currentIndex = speakable;
        _playing = true;
        _sleepLastTickUtc = DateTime.UtcNow;
        NotifyPlayingState(true);

        if (IsUsingPairedRecording && _sectionIndex is uint sec)
        {
            double? t = LookupPairedTimeForSentence(sec, _currentIndex);
            if (t is double secTime)
            {
                _pairedLastReportedSentence = -1;
                SeekRecordingTo(secTime);
                return;
            }
        }

        _ = SpeakCurrentAsync();
    }

    /// <summary>Replaces the active section's spoken sentences (e.g. after 简繁 or 替换规则 changed).</summary>
    public void UpdateSentences(IReadOnlyList<string> sentences)
    {
        if (_singleSentenceMode) return;
        _sentences = sentences;
        ClearPrefetch();
        if (_sentences.Count == 0)
        {
            if (_playing && !IsUsingPairedRecording) StopInternal(notify: true);
            return;
        }
        if (_currentIndex >= 0)
            _currentIndex = Math.Clamp(_currentIndex, 0, _sentences.Count - 1);
        if (_playing && !IsUsingPairedRecording && _currentIndex >= 0)
        {
            _cts?.Cancel();
            _ = SpeakCurrentAsync();
        }
        else if (!IsUsingPairedRecording)
        {
            _loadedPlayerSentence = -1;
            _loadedPlayerAudioKey = null;
            ClearMountedSource(pauseFirst: false);
        }
    }

    public async Task SpeakSentenceAsync(string text, string bookTitle, string chapterTitle, string? bookId = null, string? language = null)
    {
        StopInternal(notify: false);
        _singleSentenceMode = true;
        _bookTitle = bookTitle;
        _chapterTitle = chapterTitle;
        if (bookId is not null) _bookId = bookId;
        if (!string.IsNullOrWhiteSpace(language)) _language = language;
        _sentences = [text];
        _currentIndex = 0;
        _playing = true;
        NotifyPlayingState(true);
        await SpeakCurrentAsync();
    }

    public void TogglePause()
    {
        if (_isSleepFading)
        {
            ExtendSleep(10);
            return;
        }
        if (_playing) Pause();
        else Resume();
    }

    public void Pause()
    {
        if (!_playing) return;
        _playing = false;
        _pendingAutoPlayOnOpen = false;
        _pausedAtSentenceEnd = false;
        _cts?.Cancel();
        if (_stepBySentence) PruneLookaheadForStepPause(_currentIndex + 1);
        else ClearLookahead();
        StopPairedFillTts();
        if (IsUsingPairedRecording)
        {
            _pairedPausedUtc = DateTime.UtcNow;
            _pairedLastHeardGlobalSec = -1;
        }
        else if (!_singleSentenceMode && _currentIndex >= 0)
        {
            double heardSec = 0;
            if (_currentRawDurationMs > 0 && _mountedSource is not null && _mediaOpenedForGeneration)
            {
                try { heardSec = Math.Max(0, _player.PlaybackSession.Position.TotalSeconds / Math.Max(0.25, _rate)); }
                catch { heardSec = 0; }
            }
            else if (_lastSyncedSentence == _currentIndex && _lastSyncedElapsedMs > 0)
            {
                heardSec = _lastSyncedElapsedMs / 1000.0;
            }
            _ttsPausedHeardSec = heardSec;
            _ttsPausedUtc = DateTime.UtcNow;
        }
        _isSleepFading = false;
        RestoreVolume();
        try { _player.Pause(); } catch { }
        NotifyPlayingState(false);
    }

    public void Resume()
    {
        if (_playing) return;
        if (_currentIndex < 0 || (_sentences.Count > 0 && _currentIndex >= _sentences.Count)) return;
        ExpireSleepTimerIfPastDeadline();
        RestoreVolume();
        DateTime? ttsPausedUtc = _ttsPausedUtc;
        double ttsPausedHeardSec = _ttsPausedHeardSec;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        if (_pausedAtSentenceEnd && !IsUsingPairedRecording)
        {
            ReplayCurrent();
            return;
        }
        // Smart Rewind: after pausing ≥ 90s in continuous TTS mode, gently reconnect with the narrative.
        // Disabled in step-by-sentence mode (Core Layer 0 rule).
        if (!IsUsingPairedRecording && !_singleSentenceMode && ttsPausedUtc is DateTime pausedUtc)
        {
            double pausedSec = (DateTime.UtcNow - pausedUtc).TotalSeconds;
            bool enabled = _library?.Prefs.SmartRewind ?? true;
            var rewindTarget = EvaluateSmartRewindTarget(_stepBySentence, enabled, pausedSec, ttsPausedHeardSec);
            if (rewindTarget == SmartRewindTarget.ReplayCurrent)
            {
                SmartRewound?.Invoke(_currentIndex);
                ReplayCurrent();
                return;
            }
            if (rewindTarget == SmartRewindTarget.PreviousSentence)
            {
                int prevIdx = _currentIndex - 1;
                while (prevIdx >= 0 && string.IsNullOrWhiteSpace(_sentences[prevIdx]))
                    prevIdx--;
                if (prevIdx >= 0)
                {
                    _currentIndex = prevIdx;
                    SmartRewound?.Invoke(_currentIndex);
                    _cts?.Cancel();
                    _pausedAtSentenceEnd = false;
                    _playing = true;
                    _sleepLastTickUtc = DateTime.UtcNow;
                    NotifyPlayingState(true);
                    _ = SpeakCurrentAsync();
                    return;
                }
                SmartRewound?.Invoke(_currentIndex);
                ReplayCurrent();
                return;
            }
        }
        _playing = true;
        _sleepLastTickUtc = DateTime.UtcNow;
        NotifyPlayingState(true);

        if (IsUsingPairedRecording)
        {
            if (_pairedPausedUtc is DateTime pausedAt && _library is not null && !string.IsNullOrEmpty(_pairedAudioBookId))
            {
                double pausedSec = (DateTime.UtcNow - pausedAt).TotalSeconds;
                _pairedPausedUtc = null;
                if (pausedSec >= 5.0)
                {
                    try
                    {
                        double resumeAt = _library.Core.AudiobookResumeAt(_pairedAudioBookId, _pairedGlobalPosSec, pausedSec);
                        if (Math.Abs(resumeAt - _pairedGlobalPosSec) > 0.3)
                        {
                            SeekRecordingTo(resumeAt);
                            return;
                        }
                    }
                    catch { }
                }
            }
            if (_mountedSource is null && _pairedRecording is not null)
            {
                SeekRecordingTo(Math.Max(0, _pairedGlobalPosSec));
                EnsureTickTimer();
                return;
            }
            if (_mediaOpenedForGeneration)
            {
                ApplyCurrentVolume();
                try { _player.PlaybackSession.PlaybackRate = _rate; } catch { }
                try { _player.Play(); } catch { }
            }
            else
            {
                _pendingAutoPlayOnOpen = true;
            }
            EnsureTickTimer();
            return;
        }

        if (_mountedSource is null || _currentRawDurationMs <= 0)
        {
            _ = SpeakCurrentAsync();
            return;
        }
        if (_mediaOpenedForGeneration)
        {
            ApplyCurrentVolume();
            try { _player.PlaybackSession.PlaybackRate = _rate; } catch { }
            try { _player.Play(); } catch { }
            _mediaOpenedUtc ??= DateTime.UtcNow;
            _watchdogLastPositionMs = -1;
            _watchdogStallSinceUtc = null;
            _watchdogNudged = false;
            if (_currentRawDurationMs > 0)
            {
                int totalMs = CurrentSentenceDurationMs;
                int elapsedMs = Math.Clamp((int)(_player.PlaybackSession.Position.TotalMilliseconds / _rate), 0, totalMs);
                _lastSyncedSentence = _currentIndex;
                _lastSyncedElapsedMs = elapsedMs;
                _lastSyncedAtUtc = DateTime.UtcNow;
                SentenceProgressSynced?.Invoke(_currentIndex, totalMs, elapsedMs, true);
            }
        }
        else
        {
            _pendingAutoPlayOnOpen = true;
        }
        ScheduleLookaheadDebounced(_currentIndex + 1);
    }

    /// <summary>Replays the current sentence from its beginning immediately (← shortcut / Play at sentence end).</summary>
    public void ReplayCurrent()
    {
        if (_currentIndex < 0 || _sentences.Count == 0) return;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;

        // 0ms fast replay when the current sentence's MediaSource is still mounted and opened on _player (e.g. PausedAtEnd / ←)
        if (!IsUsingPairedRecording
            && _currentIndex < _sentences.Count
            && _mountedSource is not null
            && _mediaOpenedForGeneration
            && _loadedPlayerSentence == _currentIndex
            && _currentRawDurationMs > 0)
        {
            string curText = _sentences[_currentIndex]?.Trim() ?? "";
            if (_loadedPlayerAudioKey == BuildRecentAudioKey(_currentIndex, curText))
            {
                _cts?.Cancel();
                _cts?.Dispose();
                _cts = new CancellationTokenSource();
                _pausedAtSentenceEnd = false;
                bool wasPlayingFast = _playing;
                _playing = true;
                _sleepLastTickUtc = DateTime.UtcNow;
                _sentenceStartedUtc = DateTime.UtcNow;
                _mediaOpenedUtc = _sentenceStartedUtc;
                _watchdogLastPositionMs = -1;
                _watchdogStallSinceUtc = null;
                _watchdogNudged = false;
                int durMs = CurrentSentenceDurationMs;
                _lastSyncedSentence = _currentIndex;
                _lastSyncedElapsedMs = 0;
                _lastSyncedAtUtc = _sentenceStartedUtc;
                if (!wasPlayingFast) NotifyPlayingState(true);
                try
                {
                    ApplyCurrentVolume();
                    _player.PlaybackSession.Position = System.TimeSpan.Zero;
                    _player.PlaybackSession.PlaybackRate = _rate;
                    _player.Play();
                    SentenceStarted?.Invoke(_currentIndex, durMs, true);
                    ScheduleLookaheadDebounced(_currentIndex + 1);
                    return;
                }
                catch
                {
                    // Fall through to SpeakCurrentAsync if session state could not rewind
                }
            }
        }

        _cts?.Cancel();
        _pausedAtSentenceEnd = false;
        bool wasPlaying = _playing;
        _playing = true;
        _sleepLastTickUtc = DateTime.UtcNow;
        if (!wasPlaying) NotifyPlayingState(true);
        _ = SpeakCurrentAsync();
    }

    /// <summary>Ends the current sentence immediately and rests at PausedAtEnd keeping highlight on sentence N (→ shortcut).</summary>
    public void FinishCurrentSentence()
    {
        if (EvaluateControl(ControlPlayState, _stepBySentence, StepControlInput.FinishCurrent, false) != StepControlAction.FinishCurrent)
            return;
        int durMs = Math.Max(1, _currentRawDurationMs > 0 ? CurrentSentenceDurationMs : _lastCompletedDurationMs);
        PauseAtSentenceEnd(durMs);
    }

    /// <summary>Pauses in place at the end of sentence N without advancing, keeping the full ink highlight on N.</summary>
    private void PauseAtSentenceEnd(int durMs)
    {
        _cts?.Cancel();
        StopPairedFillTts();
        _playing = false;
        _pausedAtSentenceEnd = true;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        _lastCompletedDurationMs = Math.Max(1, durMs);
        _isSleepFading = false;
        RestoreVolume();
        try
        {
            // Keep _player.Source mounted so ReplayCurrent (← / Space at sentence end) rewinds in 0ms.
            _player.Pause();
        }
        catch { }
        NotifyPlayingState(false);
        if (_currentIndex >= 0)
            SentenceProgressSynced?.Invoke(_currentIndex, _lastCompletedDurationMs, _lastCompletedDurationMs, false);
        SentenceFinished?.Invoke();
    }

    /// <summary>Dispatches a logical control input using the shared Core Layer 0 state machine.</summary>
    public void HandleControl(StepControlInput input)
    {
        if (_isSleepFading)
        {
            ExtendSleep(10);
            return;
        }
        bool marksHeard = HeadphoneMarkMode && MarkHeardRequested is not null;
        switch (EvaluateControl(ControlPlayState, _stepBySentence, input, marksHeard))
        {
            case StepControlAction.PauseMid: Pause(); break;
            case StepControlAction.ResumeMid: Resume(); break;
            case StepControlAction.ReplayCurrent: ReplayCurrent(); break;
            case StepControlAction.FinishCurrent: FinishCurrentSentence(); break;
            case StepControlAction.NextAndPlay: Next(forcePlay: true); break;
            case StepControlAction.NextStayPaused: Next(forcePlay: false); break;
            case StepControlAction.PreviousAndPlay: Previous(forcePlay: true); break;
            case StepControlAction.PreviousStayPaused: Previous(forcePlay: false); break;
            case StepControlAction.MarkHeard: TriggerMarkHeard(); break;
        }
    }

    public void SetPausedPosition(int index, IReadOnlyList<string>? sentences = null)
    {
        if (sentences is not null) _sentences = sentences;
        _cts?.Cancel();
        ClearPrefetch();
        StopPairedFillTts();
        _playing = false;
        _pausedAtSentenceEnd = false;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        _isSleepFading = false;
        _currentRawDurationMs = 0;
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        _currentIndex = _sentences.Count > 0
            ? Math.Clamp(index, 0, _sentences.Count - 1)
            : Math.Max(0, index);
        _sentenceStartedUtc = DateTime.UtcNow;
        RestoreVolume();
        ClearMountedSource(pauseFirst: true);
        SentenceStarted?.Invoke(_currentIndex, 0, false);
        NotifyPlayingState(false);
    }

    public void Next(bool? forcePlay = null)
    {
        if (_isSleepFading) { ExtendSleep(10); return; }
        bool shouldPlay = forcePlay ?? (_stepBySentence || _playing || _currentIndex < 0);
        bool stayPaused = !shouldPlay && _currentIndex >= 0;
        _pausedAtSentenceEnd = false;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        if (IsUsingPairedRecording && _library is not null && !string.IsNullOrEmpty(_pairedAudioBookId))
        {
            try
            {
                double? nextSec = _library.Core.AudiobookStep(_pairedAudioBookId, _pairedGlobalPosSec, true);
                if (nextSec is double ns) { SeekRecordingTo(ns); return; }
            }
            catch { }
        }
        if (_sentences.Count == 0) return;

        int nextIdx = _currentIndex + 1;
        while (nextIdx < _sentences.Count && string.IsNullOrWhiteSpace(_sentences[nextIdx]))
            nextIdx++;

        if (nextIdx < _sentences.Count)
        {
            _currentIndex = nextIdx;
            if (stayPaused)
            {
                _cts?.Cancel();
                ClearLookahead();
                _currentRawDurationMs = 0;
                _loadedPlayerSentence = -1;
                _loadedPlayerAudioKey = null;
                _sentenceStartedUtc = DateTime.UtcNow;
                ClearMountedSource(pauseFirst: true);
                SentenceStarted?.Invoke(_currentIndex, 0, false);
                return;
            }
            bool wasPlaying = _playing;
            _playing = true;
            if (!wasPlaying) NotifyPlayingState(true);
            _ = SpeakCurrentAsync();
        }
        else
        {
            SectionFinished?.Invoke();
        }
    }

    public void Previous(bool? forcePlay = null)
    {
        if (_isSleepFading) { ExtendSleep(10); return; }
        bool shouldPlay = forcePlay ?? (_stepBySentence || _playing || _currentIndex < 0);
        bool stayPaused = !shouldPlay && _currentIndex >= 0;
        _pausedAtSentenceEnd = false;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        if (IsUsingPairedRecording && _library is not null && !string.IsNullOrEmpty(_pairedAudioBookId))
        {
            try
            {
                double? prevSec = _library.Core.AudiobookStep(_pairedAudioBookId, _pairedGlobalPosSec, false);
                if (prevSec is double ps) { SeekRecordingTo(ps); return; }
            }
            catch { }
        }
        if (_sentences.Count == 0) return;

        int prevIdx = _currentIndex - 1;
        while (prevIdx >= 0 && string.IsNullOrWhiteSpace(_sentences[prevIdx]))
            prevIdx--;

        if (prevIdx < 0)
        {
            if (PreviousSectionRequested is not null)
            {
                PreviousSectionRequested.Invoke();
                return;
            }
            prevIdx = 0;
            while (prevIdx < _sentences.Count && string.IsNullOrWhiteSpace(_sentences[prevIdx]))
                prevIdx++;
            if (prevIdx >= _sentences.Count) return;
        }

        _currentIndex = prevIdx;
        if (stayPaused)
        {
            _cts?.Cancel();
            ClearLookahead();
            _currentRawDurationMs = 0;
            _loadedPlayerSentence = -1;
            _loadedPlayerAudioKey = null;
            _sentenceStartedUtc = DateTime.UtcNow;
            ClearMountedSource(pauseFirst: true);
            SentenceStarted?.Invoke(_currentIndex, 0, false);
            return;
        }
        bool wasPlaying = _playing;
        _playing = true;
        if (!wasPlaying) NotifyPlayingState(true);
        _ = SpeakCurrentAsync();
    }

    /// <summary>
    /// 1:1 <c>Player.swift:361-364</c>: marks the sentence just heard (previous sentence if &lt; 1s into current).
    /// </summary>
    public void TriggerMarkHeard()
    {
        if (_currentIndex < 0) return;
        int target = _currentIndex;
        if ((DateTime.UtcNow - _sentenceStartedUtc).TotalSeconds < 1.0 && target > 0)
            target--;
        MarkHeardRequested?.Invoke(target);
    }

    public void Stop() => StopInternal(notify: true);

    private void NotifyPlayingState(bool playing)
    {
        if (playing)
        {
            lock (ActivePlayersGate) ActivePlayers.Add(this);
            try { App.CurrentApp.ClaimAudioPlayback(this, Pause); } catch { }
            SyncAmbientPlayback(true);
            EnsureTickTimer();
        }
        else
        {
            lock (ActivePlayersGate) ActivePlayers.Remove(this);
            _library?.Mili.FlushDeferredVoiceIfIdle();
            _library?.Pokka.FlushDeferredVoiceIfIdle();
            _library?.NeuTts.FlushDeferredVoiceIfIdle();
            _library?.Kokoro.FlushDeferredVoiceIfIdle();
            SyncAmbientPlayback(false);
        }
        try
        {
            _player.SystemMediaTransportControls.PlaybackStatus = playing
                ? MediaPlaybackStatus.Playing
                : (_player.Source is null ? MediaPlaybackStatus.Stopped : MediaPlaybackStatus.Paused);
        }
        catch { }
        _library?.SystemIntegration.SetAudioPlaying(this, playing, _bookTitle, TogglePause);
        PlayStateChanged?.Invoke(playing);
    }

    private MediaPlayer? _ambientPlayer;
    private string _loadedAmbientId = "";

    public void RefreshAmbientSound() => SyncAmbientPlayback(_playing);

    private void SyncAmbientPlayback(bool shouldPlay)
    {
        string ambId = _library?.Prefs.AmbientSoundId ?? "";
        double vol = Math.Clamp(_library?.Prefs.AmbientSoundVolume ?? 0.25, 0.05, 0.8);

        if (!shouldPlay || string.IsNullOrEmpty(ambId))
        {
            try { _ambientPlayer?.Pause(); } catch { }
            return;
        }

        try
        {
            _ambientPlayer ??= new MediaPlayer { IsLoopingEnabled = true, AutoPlay = false };
            _ambientPlayer.Volume = vol;
            if (_loadedAmbientId != ambId)
            {
                byte[] wav = BuildProceduralAmbientWav(ambId);
                var ms = new InMemoryRandomAccessStream();
                using (var dw = new DataWriter(ms.GetOutputStreamAt(0)))
                {
                    dw.WriteBytes(wav);
                    dw.StoreAsync().GetAwaiter().GetResult();
                    dw.DetachStream();
                }
                ms.Seek(0);
                _ambientPlayer.Source = MediaSource.CreateFromStream(ms, "audio/wav");
                _loadedAmbientId = ambId;
            }
            _ambientPlayer.Play();
        }
        catch { }
    }

    private static byte[] BuildProceduralAmbientWav(string kind)
    {
        const int sr = 24000;
        const int secs = 8;
        int n = sr * secs;
        var samples = new float[n];
        uint seed = 2_166_136_261u;
        foreach (char ch in kind) seed = (seed ^ ch) * 16_777_619u;
        var rng = new Random((int)(seed & 0x7FFF_FFFFu));
        double lp1 = 0, lp2 = 0;

        for (int i = 0; i < n; i++)
        {
            double white = rng.NextDouble() * 2.0 - 1.0;
            switch (kind)
            {
                case "fire":
                    lp1 = 0.985 * lp1 + 0.015 * white;
                    double crackle = rng.NextDouble() > 0.9993 ? (rng.NextDouble() * 0.45) : 0;
                    samples[i] = (float)(lp1 * 0.55 + crackle);
                    break;
                case "stream":
                    lp1 = 0.92 * lp1 + 0.08 * white;
                    lp2 = 0.992 * lp2 + 0.008 * white;
                    double lfo = 0.78 + 0.22 * Math.Sin(2.0 * Math.PI * i / (sr * 2.0));
                    samples[i] = (float)((lp1 - lp2) * 0.42 * lfo);
                    break;
                case "night":
                    lp1 = 0.96 * lp1 + 0.04 * white;
                    double env = Math.Max(0, Math.Sin(2.0 * Math.PI * i / (sr * 1.6)));
                    double cricket = Math.Sin(2.0 * Math.PI * 4180.0 * i / sr) * (env > 0.75 ? 0.018 : 0);
                    samples[i] = (float)(lp1 * 0.25 + cricket);
                    break;
                default:
                    lp1 = 0.88 * lp1 + 0.12 * white;
                    double drop = rng.NextDouble() > 0.9988 ? (rng.NextDouble() * 0.16) : 0;
                    samples[i] = (float)(lp1 * 0.34 + drop);
                    break;
            }

            int fadeFrames = sr / 5;
            if (i < fadeFrames) samples[i] *= (float)i / fadeFrames;
            else if (i > n - fadeFrames) samples[i] *= (float)(n - i) / fadeFrames;
        }

        using var mem = new MemoryStream(44 + n * 2);
        using var bw = new BinaryWriter(mem);
        bw.Write("RIFF"u8);
        bw.Write(36 + n * 2);
        bw.Write("WAVEfmt "u8);
        bw.Write(16);
        bw.Write((short)1);
        bw.Write((short)1);
        bw.Write(sr);
        bw.Write(sr * 2);
        bw.Write((short)2);
        bw.Write((short)16);
        bw.Write("data"u8);
        bw.Write(n * 2);
        for (int i = 0; i < n; i++)
        {
            short pcm = (short)Math.Clamp(samples[i] * 32767f, short.MinValue, short.MaxValue);
            bw.Write(pcm);
        }
        return mem.ToArray();
    }

    private string BuildRecentAudioKey(int sentenceIdx, string text) =>
        $"{Volatile.Read(ref _recentAudioGeneration)}|{_sectionIndex}|{(_dramaMode ? "1" : "0")}|{_selectedCloudId}|{_selectedKokoroId}|{_selectedCardId}|{_selectedSystemVoice?.Id}|{sentenceIdx}|{text}";

    private bool TryGetRecentAudio(string key, out CachedAudioBytes cached)
    {
        lock (_recentAudioLock)
        {
            return _recentAudioCache.TryGetValue(key, out cached!);
        }
    }

    private void PutRecentAudio(string key, int generation, byte[] bytes, string contentType)
    {
        if (bytes.Length <= 44 || bytes.Length > 4 * 1024 * 1024) return;
        lock (_recentAudioLock)
        {
            if (generation != _recentAudioGeneration) return;
            if (_recentAudioCache.ContainsKey(key))
            {
                _recentAudioCache[key] = new CachedAudioBytes(bytes, contentType);
                return;
            }
            _recentAudioCache[key] = new CachedAudioBytes(bytes, contentType);
            _recentAudioOrder.AddLast(key);
            while (_recentAudioOrder.Count > RecentAudioCacheCapacity && _recentAudioOrder.First is { } oldest)
            {
                _recentAudioOrder.RemoveFirst();
                _recentAudioCache.Remove(oldest.Value);
            }
        }
    }

    private void ClearPrefetch()
    {
        lock (_recentAudioLock)
        {
            _recentAudioGeneration++;
            _recentAudioCache.Clear();
            _recentAudioOrder.Clear();
        }
        ClearLookahead();
    }

    private void CancelLookaheadDelayLocked()
    {
        _lookaheadDelayCts?.Cancel();
        _lookaheadDelayCts?.Dispose();
        _lookaheadDelayCts = null;
    }

    private void ClearLookahead()
    {
        lock (_prefetchLock)
        {
            CancelLookaheadDelayLocked();
            _cloudPrefetchCts?.Cancel();
            _cloudPrefetchCts?.Dispose();
            _cloudPrefetchCts = null;
            foreach (var pending in _prefetchTasks.Values)
                _ = pending.DiscardAsync();
            _prefetchTasks.Clear();
        }
    }

    private void PruneLookaheadKeeping(int keepSentenceIdx)
    {
        lock (_prefetchLock)
        {
            CancelLookaheadDelayLocked();
            _cloudPrefetchCts?.Cancel();
            _cloudPrefetchCts?.Dispose();
            _cloudPrefetchCts = null;
            foreach (int k in _prefetchTasks.Keys.Where(k => k != keepSentenceIdx).ToArray())
            {
                if (_prefetchTasks.Remove(k, out var pending))
                    _ = pending.DiscardAsync();
            }
        }
    }

    private void PruneLookaheadForStepPause(int nextSentenceIdx)
    {
        lock (_prefetchLock)
        {
            CancelLookaheadDelayLocked();
            _cloudPrefetchCts?.Cancel();
            _cloudPrefetchCts?.Dispose();
            _cloudPrefetchCts = null;
            foreach (var kv in _prefetchTasks.ToArray())
            {
                if (kv.Key == nextSentenceIdx && kv.Value.IsReady)
                    continue;
                if (_prefetchTasks.Remove(kv.Key, out var pending))
                    _ = pending.DiscardAsync();
            }
        }
    }

    private void ScheduleLookaheadDebounced(int fromIndex, int? overrideDelayMs = null)
    {
        if (_singleSentenceMode || !_playing || IsUsingPairedRecording || _sentences.Count == 0) return;

        int delayMs = overrideDelayMs
            ?? ((_selectedMiliId is not null || _selectedPokkaId is not null || _selectedNeuTtsId is not null || _selectedKokoroId is not null || _selectedCardId is not null) ? 140 : 0);

        if (delayMs <= 0)
        {
            lock (_prefetchLock) CancelLookaheadDelayLocked();
            ScheduleLookahead(fromIndex);
            return;
        }

        CancellationToken token;
        lock (_prefetchLock)
        {
            CancelLookaheadDelayLocked();
            var cts = new CancellationTokenSource();
            _lookaheadDelayCts = cts;
            token = cts.Token;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(delayMs, token);
                if (token.IsCancellationRequested || !_playing || fromIndex != _currentIndex + 1) return;
                if (_uiQueue is not null)
                {
                    _uiQueue.TryEnqueue(() =>
                    {
                        if (!token.IsCancellationRequested && _playing && fromIndex == _currentIndex + 1)
                            ScheduleLookahead(fromIndex);
                    });
                }
                else
                {
                    ScheduleLookahead(fromIndex);
                }
            }
            catch (OperationCanceledException) { }
        }, token);
    }

    private void ScheduleLookahead(int fromIndex)
    {
        if (_singleSentenceMode || !_playing || IsUsingPairedRecording || _sentences.Count == 0) return;
        // Step mode pre-renders at most the single next sentence (N+1) so pressing Next speaks instantly without queuing ahead.
        // Continuous mode uses a larger lookahead for local neural voices (Kokoro / CardVoice) to keep 15–60s buffered (1:1 Player.swift).
        int lookaheadCount = _stepBySentence ? 1 : ((_selectedMiliId is not null || _selectedPokkaId is not null || _selectedNeuTtsId is not null || _selectedKokoroId is not null || _selectedCardId is not null) ? 4 : 2);

        lock (_prefetchLock)
        {
            var stale = _prefetchTasks.Keys
                .Where(k => _stepBySentence ? k != fromIndex : (k < fromIndex || k > fromIndex + lookaheadCount + 1))
                .ToArray();
            foreach (var k in stale)
            {
                if (_prefetchTasks.Remove(k, out var pending))
                    _ = pending.DiscardAsync();
            }

            Task? prevCompletion = null;
            int queued = 0;
            for (int idx = fromIndex; idx < _sentences.Count && queued < lookaheadCount; idx++)
            {
                string txt = _sentences[idx]?.Trim() ?? "";
                if (string.IsNullOrWhiteSpace(txt) || !CardVoiceEngine.PlainSpokenText(txt).Any(char.IsLetterOrDigit)) continue;
                queued++;
                if (_prefetchTasks.TryGetValue(idx, out var existing))
                {
                    prevCompletion = existing.Completion;
                    continue;
                }
                int capIdx = idx;
                string capTxt = txt;
                Task? waitPrev = prevCompletion;
                var prefetched = new PrefetchedClip<PreparedClip>(async ct =>
                {
                    if (waitPrev is not null && !waitPrev.IsCompleted)
                    {
                        try { await waitPrev.WaitAsync(ct); }
                        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                        catch { }
                    }
                    return await PrepareClipAsync(capIdx, capTxt, ct, isLookahead: true);
                });
                _prefetchTasks[capIdx] = prefetched;
                prevCompletion = prefetched.Completion;
            }
        }
    }

    private async Task<PreparedClip?> PrepareClipAsync(int sentenceIdx, string text, CancellationToken ct, bool throwOnError = false, bool isLookahead = false)
    {
        MediaSource? source = null;
        try
        {
            ct.ThrowIfCancellationRequested();
            source = await SynthesizeMediaSourceAsync(sentenceIdx, text, ct, isLookahead);
            if (source is null) return null;
            await source.OpenAsync().AsTask(ct);
            ct.ThrowIfCancellationRequested();
            double rawMs = source.Duration is { } d && d > System.TimeSpan.Zero
                ? d.TotalMilliseconds
                : Math.Max(800, text.Length * 180.0);
            var clip = new PreparedClip(source, rawMs);
            source = null;
            return clip;
        }
        catch when (!throwOnError)
        {
            return null;
        }
        finally
        {
            source?.Dispose();
        }
    }

    private void StopInternal(bool notify, bool clearAudioCache = true)
    {
        _cts?.Cancel();
        _cts?.Dispose();
        _cts = null;
        _pairedHeardCoverage.Reset();
        _pairedLastHeardGlobalSec = -1;
        if (clearAudioCache) ClearPrefetch();
        else ClearLookahead();
        StopPairedFillTts();
        _playing = false;
        _pausedAtSentenceEnd = false;
        _ttsPausedUtc = null;
        _ttsPausedHeardSec = 0;
        _lastCompletedDurationMs = 0;
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        lock (ActivePlayersGate) ActivePlayers.Remove(this);
        ReadyOfflineVoice = null;
        _library?.Pokka.FlushDeferredVoiceIfIdle();
        _library?.NeuTts.FlushDeferredVoiceIfIdle();
        _library?.Kokoro.FlushDeferredVoiceIfIdle();
        _currentRawDurationMs = 0;
        _isSleepFading = false;
        RestoreVolume();
        _library?.SystemIntegration.SetAudioPlaying(this, false);
        ClearMountedSource(pauseFirst: true);
        try
        {
            _player.SystemMediaTransportControls.PlaybackStatus = MediaPlaybackStatus.Stopped;
        }
        catch { }
        if (notify) PlayStateChanged?.Invoke(false);
    }

    internal Task<byte[]?> SynthesizeVoiceWavAsync(
        string text,
        string? overrideVoiceId,
        CloudVoiceActing? acting,
        CancellationToken ct) =>
        SynthesizeSingleWavBytesAsync(text, overrideVoiceId, ct, acting: acting, reportErrors: false);

    internal Task<byte[]?> SynthesizeVoiceWavAsync(string text, string? overrideVoiceId, CancellationToken ct) =>
        SynthesizeSingleWavBytesAsync(text, overrideVoiceId, ct, acting: null, reportErrors: false);

    private async Task<(bool Handled, byte[]? Wav)> TrySynthesizeCastSentenceWavAsync(int sentenceIdx, bool isLookahead, CancellationToken ct)
    {
        if (_library is null || string.IsNullOrEmpty(_bookId) || _sectionIndex is not uint sec)
            return (false, null);

        string defaultNarratorId = _selectedCloudId
            ?? _selectedPokkaId
            ?? _selectedNeuTtsId
            ?? _selectedKokoroId
            ?? _selectedCardId
            ?? _configuredVoiceSpec
            ?? _library.Prefs.GetVoiceForLanguage(_language)
            ?? "";

        try
        {
            var (handled, wav, roleName) = await CastScriptWorker.RenderSentenceWavAsync(
                this,
                _library,
                _bookId,
                sec,
                sentenceIdx,
                _language,
                defaultNarratorId,
                ct);
            if (!handled) return (false, null);

            if (!string.IsNullOrEmpty(roleName))
                _speakerNames[sentenceIdx] = roleName;
            else
                _speakerNames.Remove(sentenceIdx);

            if (!isLookahead)
            {
                CastScriptWorker.PrefetchAhead(
                    this,
                    _library,
                    _bookId,
                    sec,
                    sentenceIdx,
                    _language,
                    defaultNarratorId);
            }
            return (true, wav);
        }
        catch (OperationCanceledException) { throw; }
        catch
        {
            return (false, null);
        }
    }

    internal static short[] ResampleMono16(short[] input, uint fromRate, uint toRate)
    {
        if (input.Length == 0 || fromRate == toRate || fromRate == 0 || toRate == 0) return input;
        double ratio = (double)fromRate / toRate;
        int outLen = Math.Max(1, (int)Math.Round(input.Length / ratio));
        var output = new short[outLen];
        for (int i = 0; i < outLen; i++)
        {
            double pos = i * ratio;
            int idx = (int)pos;
            double frac = pos - idx;
            short s0 = input[Math.Min(idx, input.Length - 1)];
            short s1 = input[Math.Min(idx + 1, input.Length - 1)];
            output[i] = (short)Math.Clamp(s0 + (s1 - s0) * frac, short.MinValue, short.MaxValue);
        }
        return output;
    }

    private async Task<byte[]?> SynthesizeSingleWavBytesAsync(
        string text, string? overrideVoiceId, CancellationToken ct, string? plainOverride = null, CloudVoiceActing? acting = null, bool reportErrors = true)
    {
        string? cloudId = _selectedCloudId;
        string? miliId = _selectedMiliId;
        string? pokkaId = _selectedPokkaId;
        string? neuTtsId = _selectedNeuTtsId;
        string? kokoroId = _selectedKokoroId;
        string? cardId = _selectedCardId;
        string? sysVoiceId = null;

        string? normOverride = CastScriptWorker.NormalizeVoiceId(overrideVoiceId);
        if (!string.IsNullOrEmpty(normOverride))
        {
            if (CloudVoiceService.TryParseFullId(normOverride, out _, out _))
            {
                cloudId = normOverride;
                miliId = null;
                pokkaId = null;
                neuTtsId = null;
                kokoroId = null;
                cardId = null;
            }
            else if (normOverride.StartsWith("mili.", StringComparison.Ordinal))
            {
                miliId = normOverride;
                cloudId = null;
                pokkaId = null;
                neuTtsId = null;
                kokoroId = null;
                cardId = null;
            }
            else if (normOverride.StartsWith("pokka.", StringComparison.Ordinal))
            {
                pokkaId = normOverride;
                miliId = null;
                cloudId = null;
                neuTtsId = null;
                kokoroId = null;
                cardId = null;
            }
            else if (normOverride.StartsWith("neutts.", StringComparison.Ordinal))
            {
                neuTtsId = normOverride;
                miliId = null;
                pokkaId = null;
                cloudId = null;
                kokoroId = null;
                cardId = null;
            }
            else if (normOverride.StartsWith("kokoro.", StringComparison.Ordinal))
            {
                kokoroId = normOverride;
                miliId = null;
                pokkaId = null;
                neuTtsId = null;
                cloudId = null;
                cardId = null;
            }
            else if (normOverride.StartsWith("card.", StringComparison.Ordinal) || normOverride.StartsWith("cloned.", StringComparison.Ordinal))
            {
                cardId = normOverride;
                miliId = null;
                pokkaId = null;
                neuTtsId = null;
                kokoroId = null;
                cloudId = null;
            }
            else if (normOverride.StartsWith("sys:", StringComparison.Ordinal))
            {
                sysVoiceId = normOverride[4..];
                cloudId = null;
                miliId = null;
                pokkaId = null;
                neuTtsId = null;
                kokoroId = null;
                cardId = null;
            }
        }

        if (!string.IsNullOrEmpty(miliId))
        {
            if (_library is null)
                return null;
            var speaker = _library.Mili.FindSpeaker(miliId)
                ?? throw new UserFacingException("找不到所选的米粒离线语音，请重新选择声音");
            if (!_library.Mili.IsReadyToSpeak)
                throw new UserFacingException("米粒离线语音包尚未下载，请先在「设置 · 朗读」中下载");

            byte[]? wav;
            try
            {
                wav = await MiliEngineHost.Instance.SynthesizeWavAsync(
                    _library.Mili, _library.DataDir, speaker, text, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (UserFacingException) { throw; }
            catch (Exception ex)
            {
                throw new UserFacingException(UserErrorFormatter.Format(ex, "离线语音朗读暂时中断，请重试或切换其他声音"), ex);
            }
            if (wav is { Length: > 44 }) return wav;
            throw new UserFacingException("米粒离线语音合成失败，请重试或切换其他声音");
        }

        if (!string.IsNullOrEmpty(pokkaId))
        {
            if (_library is null)
                return null;
            var speaker = _library.Pokka.FindSpeaker(pokkaId)
                ?? throw new UserFacingException("找不到所选的 Pokka 离线语音，请重新选择声音");
            if (!_library.Pokka.IsReadyToSpeak)
                throw new UserFacingException("Pokka 离线语音包尚未下载，请先在「设置 · 朗读」中下载");
            if (!speaker.Mini && !_library.Pokka.IsInstalled(PokkaTier.Standard))
                throw new UserFacingException("该音色需要 Pokka 标准版（约 497 MB），请在「设置 · 朗读」中下载标准版");

            byte[]? wav;
            try
            {
                wav = await PokkaEngineHost.Instance.SynthesizeWavAsync(
                    _library.Pokka, _library.DataDir, speaker, text, _language, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (UserFacingException) { throw; }
            catch (Exception ex)
            {
                throw new UserFacingException(UserErrorFormatter.Format(ex, "离线语音朗读暂时中断，请重试或切换其他声音"), ex);
            }
            if (wav is { Length: > 44 }) return wav;
            throw new UserFacingException("离线语音合成失败，请重试或切换其他声音");
        }

        if (!string.IsNullOrEmpty(neuTtsId))
        {
            if (_library is null)
                return null;
            var speaker = _library.NeuTts.FindSpeaker(neuTtsId)
                ?? throw new UserFacingException("找不到所选的 NeuTTS 离线语音，请重新选择声音");
            if (!NeuTtsVoiceModel.RuntimeAvailable())
                throw new UserFacingException("当前环境暂不支持 NeuTTS 离线语音");
            if (!_library.NeuTts.IsInstalled)
                throw new UserFacingException("NeuTTS 离线语音包尚未下载，请先在「设置 · 朗读」中下载");
            if (!NeuTtsVoiceModel.SupportsLanguage(_language))
                throw new UserFacingException("当前离线语音暂不支持该语种，请更换音色");

            byte[]? wav;
            try
            {
                wav = await NeuTtsEngineHost.Instance.SynthesizeWavAsync(
                    _library.NeuTts, _library.DataDir, speaker, text, _language, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (UserFacingException) { throw; }
            catch (Exception ex)
            {
                throw new UserFacingException(UserErrorFormatter.Format(ex, "离线语音朗读暂时中断，请重试或切换其他声音"), ex);
            }
            if (wav is { Length: > 44 }) return wav;
            throw new UserFacingException("离线语音合成失败，请重试或切换其他声音");
        }

        if (!string.IsNullOrEmpty(kokoroId))
        {
            if (_library is null)
                return null;
            var speaker = _library.Kokoro.FindSpeaker(kokoroId)
                ?? throw new UserFacingException("找不到所选的离线语音，请重新选择声音");
            if (!_library.Kokoro.IsInstalled)
            {
                if (_library.Kokoro.State is KokoroStateKind.Idle or KokoroStateKind.Failed)
                    _ = _library.Kokoro.StartIfUnmeteredAsync();
                throw new UserFacingException("离线语音包正在下载中，下载完成后即可离线朗读");
            }
            if (!CardVoiceEngine.SpeaksLanguage(_language))
                throw new UserFacingException("当前离线语音暂不支持该语种，请更换音色");

            byte[]? wav;
            try
            {
                wav = await KokoroEngine.Instance.SynthesizeWavAsync(
                    _library.Core, _library.Kokoro, _library.DataDir, speaker, text, _language, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (Exception ex)
            {
                throw new UserFacingException(UserErrorFormatter.Format(ex, "离线语音朗读暂时中断，请重试或切换其他声音"), ex);
            }
            if (wav is { Length: > 44 }) return wav;
            throw new UserFacingException("离线语音合成失败，请重试或切换其他声音");
        }

        if (!string.IsNullOrEmpty(cloudId))
        {
            if (_library is null)
                return null;
            byte[]? wav;
            try
            {
                wav = await _library.CloudVoices.SynthesizeWavAsync(cloudId, text, _language, acting, ct);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
            catch (UserFacingException) { throw; }
            catch (Exception ex)
            {
                throw new UserFacingException(
                    $"云端语音暂不可用（{UserErrorFormatter.Format(ex, "请检查网络或密钥配置")}），已暂停朗读",
                    ex,
                    isTransient: IsTransientSynthesisFailure(ex));
            }
            if (wav is { Length: > 44 }) return wav;
            throw new UserFacingException("云端语音未返回有效音频，已暂停朗读", isTransient: true);
        }

        if (!string.IsNullOrEmpty(cardId) && _library is not null)
        {
            bool isCloned = cardId.StartsWith("cloned.", StringComparison.Ordinal);
            if (isCloned &&
                _library.Pokka.IsReadyToSpeak &&
                PokkaEngineHost.HasLocalPokkaVoice(_library.DataDir, cardId))
            {
                byte[]? wav;
                try
                {
                    wav = await PokkaEngineHost.Instance.SynthesizeClonedWavAsync(
                        _library.Pokka, _library.DataDir, cardId, text, _language, ct);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (UserFacingException) { throw; }
                catch (Exception ex)
                {
                    throw new UserFacingException(
                        UserErrorFormatter.Format(ex, "Pokka 本地克隆朗读暂时中断，请重试或切换其他声音"),
                        ex);
                }
                if (wav is { Length: > 44 }) return wav;
                throw new UserFacingException("Pokka 本地克隆语音合成失败，请重试或切换其他声音");
            }

            if (isCloned &&
                _library.Prefs.ClonedElevenLabsVoiceIds.TryGetValue(cardId, out var elId) &&
                !string.IsNullOrEmpty(elId) &&
                _library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs))
            {
                byte[]? wav;
                try
                {
                    wav = await _library.CloudVoices.SynthesizeWavAsync($"cloud.elevenlabs.{elId}", text, _language, acting, ct);
                    if (wav is { Length: > 44 }) return wav;
                    throw new UserFacingException("ElevenLabs 未返回音频数据，已暂停朗读；请稍后重试或切换其他声音", isTransient: true);
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (UserFacingException) { throw; }
                catch (Exception ex)
                {
                    throw new UserFacingException(
                        $"云端克隆语音暂不可用（{UserErrorFormatter.Format(ex, "请检查网络或配置")}），已暂停朗读；请稍后重试或切换其他声音",
                        ex,
                        isTransient: IsTransientSynthesisFailure(ex));
                }
            }

            if (_library.CloudVoices.IsConfigured(CloudTtsProvider.Fish))
            {
                try
                {
                    string? bookScope = isCloned ? null : _bookId;
                    var clip = _library.Core.CardClipResolved(bookScope, cardId, CardStyle.Neutral);
                    if (clip is not null && !string.IsNullOrEmpty(clip.File))
                    {
                        float[] samples = _library.Core.CardDecodeClip(clip.File, 24_000);
                        byte[]? refWav = CardVoiceEngine.PreviewReferenceWav(samples, 24_000);
                        if (refWav is { Length: > 44 })
                        {
                            byte[]? wav = await _library.CloudVoices.SynthesizeFishZeroShotWavAsync(text, refWav, clip.Text ?? "", acting, ct);
                            if (wav is { Length: > 44 }) return wav;
                        }
                    }
                }
                catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
                catch (UserFacingException) { throw; }
                catch (Exception ex)
                {
                    throw new UserFacingException(
                        $"Fish Audio 声音克隆暂不可用（{UserErrorFormatter.Format(ex, "请检查网络或配置")}），已暂停朗读；请稍后重试或切换其他声音",
                        ex,
                        isTransient: IsTransientSynthesisFailure(ex));
                }
            }

            throw new UserFacingException("参考声音卡已保存在本机，请在「设置 · 朗读」中下载 Pokka 离线语音并生成本地音色，或配置 ElevenLabs / Fish Audio 后即可克隆朗读");
        }

        string plain = plainOverride ?? CardVoiceEngine.PlainSpokenText(text);
        int timeoutMs = Math.Clamp((int)((20.0 + plain.Length * 0.3) * 1000.0), 10_000, 60_000);
        using var synthCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        synthCts.CancelAfter(timeoutMs);

        try
        {
            if (sysVoiceId is not null)
            {
                using var tempSynth = new SpeechSynthesizer();
                var match = AvailableVoices.FirstOrDefault(v => v.Id == sysVoiceId);
                if (match is not null) tempSynth.Voice = match;
                using var s = await tempSynth.SynthesizeTextToStreamAsync(plain).AsTask(synthCts.Token);
                var bytes = new byte[s.Size];
                await s.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None).AsTask(synthCts.Token);
                return bytes;
            }
            else
            {
                await _synthLock.WaitAsync(synthCts.Token);
                try
                {
                    if (_selectedSystemVoice is not null && _synth.Voice?.Id != _selectedSystemVoice.Id)
                        _synth.Voice = _selectedSystemVoice;
                    using var s = await _synth.SynthesizeTextToStreamAsync(plain).AsTask(synthCts.Token);
                    var bytes = new byte[s.Size];
                    await s.ReadAsync(bytes.AsBuffer(), (uint)bytes.Length, InputStreamOptions.None).AsTask(synthCts.Token);
                    return bytes;
                }
                finally
                {
                    _synthLock.Release();
                }
            }
        }
        catch (OperationCanceledException ex) when (!ct.IsCancellationRequested)
        {
            throw new TimeoutException("请求超时，请稍后重试", ex);
        }
    }

    internal static (short[] Samples, uint Rate) DecodeWavPcm16Mono(byte[] wav)
    {
        if (wav.Length <= 44) return ([], 24_000);
        ushort channels = BitConverter.ToUInt16(wav, 22);
        uint rate = BitConverter.ToUInt32(wav, 24);
        ushort bits = BitConverter.ToUInt16(wav, 34);
        if (rate == 0) rate = 24_000;

        int pos = 12;
        int dataOffset = 44, dataLen = wav.Length - 44;
        while (pos + 8 <= wav.Length)
        {
            int chunkSize = BitConverter.ToInt32(wav, pos + 4);
            if (wav[pos] == 'd' && wav[pos + 1] == 'a' && wav[pos + 2] == 't' && wav[pos + 3] == 'a')
            {
                dataOffset = pos + 8;
                dataLen = Math.Min(chunkSize, wav.Length - dataOffset);
                break;
            }
            pos += 8 + Math.Max(0, chunkSize) + (chunkSize & 1);
        }

        if (bits != 16 || dataLen <= 0) return ([], rate);
        int frameStep = Math.Max(1, (int)channels) * 2;
        int count = dataLen / frameStep;
        var outSamples = new short[count];
        for (int i = 0; i < count; i++)
            outSamples[i] = BitConverter.ToInt16(wav, dataOffset + i * frameStep);
        return (outSamples, rate);
    }

    internal static byte[] TrimExcessTrailingSilence(byte[] wav)
    {
        using var stream = new MemoryStream(wav, writable: false);
        if (!Aligner.TryReadWavInfo(stream, out var info) ||
            info.AudioFormat != 1 || info.BitsPerSample != 16 || info.Channels == 0)
            return wav;

        int frameBytes = info.Channels * sizeof(short);
        int dataStart = (int)info.DataOffset;
        int dataBytes = (int)info.DataBytes;
        int frames = dataBytes / frameBytes;
        int maximumTail = (int)(info.SampleRate * 0.35);
        if (frames <= maximumTail || dataBytes % frameBytes != 0) return wav;
        var pcm = wav.AsSpan(dataStart, dataBytes);
        // About −54 dBFS. Retain the whole frame if any channel is audible.
        int sampleOffset = pcm.Length - sizeof(short);
        for (; sampleOffset >= 0; sampleOffset -= sizeof(short))
        {
            short sample = BinaryPrimitives.ReadInt16LittleEndian(pcm[sampleOffset..]);
            if (sample is <= -66 or >= 66) break;
        }
        if (sampleOffset < 0) return wav;
        int spokenFrames = sampleOffset / frameBytes + 1;
        if (frames - spokenFrames <= maximumTail) return wav;

        int keptBytes = (spokenFrames + (int)(info.SampleRate * 0.15)) * frameBytes;
        int keptEnd = dataStart + keptBytes;
        byte[] shortened = new byte[wav.Length - (dataBytes - keptBytes)];
        wav.AsSpan(0, keptEnd).CopyTo(shortened);
        wav.AsSpan(dataStart + dataBytes).CopyTo(shortened.AsSpan(keptEnd));
        BinaryPrimitives.WriteInt32LittleEndian(shortened.AsSpan(4), shortened.Length - 8);
        BinaryPrimitives.WriteInt32LittleEndian(shortened.AsSpan(dataStart - 4), keptBytes);
        return shortened;
    }

    private static async Task<MediaSource> CreateWavSourceAsync(byte[] wav, CancellationToken ct,
        bool trimTrailingSilence = true, string contentType = "audio/wav", float boostGain = 1.0f)
    {
        if (trimTrailingSilence) wav = TrimExcessTrailingSilence(wav);
        if (boostGain > 1.005f && string.Equals(contentType, "audio/wav", StringComparison.OrdinalIgnoreCase))
            wav = VoiceTapDsp.ApplyGainToPcm16Wav(wav, boostGain);
        var stream = new InMemoryRandomAccessStream();
        try
        {
            await stream.WriteAsync(wav.AsBuffer()).AsTask(ct);
            stream.Seek(0);
            return MediaSource.CreateFromStream(stream, contentType);
        }
        catch
        {
            stream.Dispose();
            throw;
        }
    }

    private async Task<MediaSource?> SynthesizeMediaSourceAsync(int sentenceIdx, string text, CancellationToken ct, bool isLookahead = false)
    {
        int generation = Volatile.Read(ref _recentAudioGeneration);
        string? key = _singleSentenceMode ? null : BuildRecentAudioKey(sentenceIdx, text);
        float boostGain = BookVolumeStore.ResolvePlaybackGain(1.0, VolumeState).BoostGain;
        if (key is not null && TryGetRecentAudio(key, out var cachedAudio))
            return await CreateWavSourceAsync(cachedAudio.Bytes, ct, trimTrailingSilence: false, contentType: cachedAudio.ContentType, boostGain: boostGain);

        async Task<MediaSource> CacheAndWrapAsync(byte[] rawBytes, bool trimTrailingSilence = true, string contentType = "audio/wav")
        {
            ct.ThrowIfCancellationRequested();
            byte[] ready = trimTrailingSilence ? TrimExcessTrailingSilence(rawBytes) : rawBytes;
            if (key is not null)
                PutRecentAudio(key, generation, ready, contentType);
            return await CreateWavSourceAsync(ready, ct, trimTrailingSilence: false, contentType: contentType, boostGain: boostGain);
        }

        if (!_singleSentenceMode)
        {
            var (castHandled, castWav) = await TrySynthesizeCastSentenceWavAsync(sentenceIdx, isLookahead, ct);
            if (castHandled)
            {
                if (castWav is { Length: > 44 })
                    return await CacheAndWrapAsync(castWav, trimTrailingSilence: false);
                return null;
            }
        }

        if (!string.IsNullOrEmpty(_selectedCloudId))
        {
            if (_library is null) return null;
            byte[]? wav = await SynthesizeSingleWavBytesAsync(text, _selectedCloudId, ct, reportErrors: !isLookahead);
            if (wav is { Length: > 44 })
            {
                // Sliding cloud prefetch window ONLY from foreground playback (never duplicate inside ScheduleLookahead!)
                if (!isLookahead && !_stepBySentence && !_singleSentenceMode && _playing && sentenceIdx + 1 < _sentences.Count)
                {
                    bool alreadyPrefetched = _lastCloudPrefetchSection == _sectionIndex &&
                                             _lastCloudPrefetchVoice == _selectedCloudId &&
                                             sentenceIdx >= _lastCloudPrefetchIndex &&
                                             sentenceIdx <= _lastCloudPrefetchIndex + 1;
                    if (!alreadyPrefetched)
                    {
                        _lastCloudPrefetchSection = _sectionIndex;
                        _lastCloudPrefetchVoice = _selectedCloudId;
                        _lastCloudPrefetchIndex = sentenceIdx;
                        var upcoming = _sentences.Skip(sentenceIdx + 1).Take(4).ToArray();
                        string cid = _selectedCloudId;
                        string langCap = _language;
                        CancellationToken prefetchToken;
                        lock (_prefetchLock)
                        {
                            _cloudPrefetchCts ??= new CancellationTokenSource();
                            prefetchToken = _cloudPrefetchCts.Token;
                        }
                        if (!prefetchToken.IsCancellationRequested)
                        {
                            _ = Task.Run(() => _library.CloudVoices.PrefetchAsync(cid, upcoming, langCap, prefetchToken), prefetchToken);
                        }
                    }
                }
                return await CacheAndWrapAsync(wav);
            }
            throw new InvalidOperationException("云端语音未返回有效音频，已暂停朗读");
        }

        if (!string.IsNullOrEmpty(_selectedKokoroId))
        {
            byte[]? wav = await SynthesizeSingleWavBytesAsync(text, _selectedKokoroId, ct, reportErrors: !isLookahead);
            if (wav is { Length: > 44 })
                return await CacheAndWrapAsync(wav);
            throw new InvalidOperationException("Kokoro 离线语音这一句合成失败，请重试或换一个声音");
        }

        if (!string.IsNullOrEmpty(_selectedCardId) && _library is not null)
        {
            byte[]? wav = await SynthesizeSingleWavBytesAsync(text, _selectedCardId, ct, reportErrors: !isLookahead);
            if (wav is { Length: > 44 })
                return await CacheAndWrapAsync(wav);
            throw new InvalidOperationException("本机声音卡这一句合成失败，请重试或换一个声音");
        }

        string plain = CardVoiceEngine.PlainSpokenText(text);
        int timeoutMs = Math.Clamp((int)((20.0 + plain.Length * 0.3) * 1000.0), 10_000, 60_000);
        using var synthCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        synthCts.CancelAfter(timeoutMs);
        try
        {
            SpeechSynthesisStream stream;
            await _synthLock.WaitAsync(synthCts.Token);
            try
            {
                _selectedSystemVoice ??= BestSystemVoice(_language);
                if (_selectedSystemVoice is not null && _synth.Voice?.Id != _selectedSystemVoice.Id)
                    _synth.Voice = _selectedSystemVoice;
                stream = await _synth.SynthesizeTextToStreamAsync(plain).AsTask(synthCts.Token);
            }
            finally
            {
                _synthLock.Release();
            }
            using (stream)
            {
                byte[] wav = new byte[stream.Size];
                await stream.ReadAsync(wav.AsBuffer(), (uint)wav.Length, InputStreamOptions.None).AsTask(synthCts.Token);
                return await CacheAndWrapAsync(wav, contentType: stream.ContentType);
            }
        }
        catch (OperationCanceledException ex) when (!ct.IsCancellationRequested)
        {
            throw new TimeoutException("请求超时，请稍后重试", ex);
        }
    }

    private void ClearMountedSource(bool pauseFirst = true)
    {
        Interlocked.Increment(ref _mediaGeneration);
        _mediaOpenedForGeneration = false;
        _pendingAutoPlayOnOpen = false;
        _pendingPairedSeekSec = null;
        _mediaOpenedUtc = null;
        _watchdogLastPositionMs = -1;
        _watchdogStallSinceUtc = null;
        _watchdogNudged = false;
        var prev = _mountedSource;
        _mountedSource = null;
        try
        {
            if (pauseFirst) _player.Pause();
            _player.Source = null;
        }
        catch { }
        if (prev is not null)
        {
            try { prev.Dispose(); } catch { }
        }
    }

    private long MountPlayerSource(MediaSource nextSource, bool autoPlay, double? pairedSeekSec = null)
    {
        long gen = Interlocked.Increment(ref _mediaGeneration);
        _mediaOpenedForGeneration = false;
        _pendingAutoPlayOnOpen = autoPlay;
        _pendingPairedSeekSec = pairedSeekSec;
        _sourceMountedUtc = DateTime.UtcNow;
        _mediaOpenedUtc = null;
        _watchdogLastPositionMs = -1;
        _watchdogStallSinceUtc = null;
        _watchdogNudged = false;

        var prev = _mountedSource;
        _mountedSource = nextSource;
        try
        {
            if (prev is not null)
                _player.Source = null;
            _player.AutoPlay = false;
            _player.Source = nextSource;
        }
        catch
        {
            if (ReferenceEquals(_mountedSource, nextSource))
                _mountedSource = null;
            try { nextSource.Dispose(); } catch { }
            throw;
        }
        finally
        {
            if (prev is not null && !ReferenceEquals(prev, nextSource))
            {
                try { prev.Dispose(); } catch { }
            }
        }
        return gen;
    }

    private void OnMediaOpened(MediaPlayer sender, object args)
    {
        long gen = Volatile.Read(ref _mediaGeneration);
        void Handle()
        {
            if (_disposed || gen != Volatile.Read(ref _mediaGeneration) || _mountedSource is null) return;
            _mediaOpenedForGeneration = true;
            _mediaOpenedUtc = DateTime.UtcNow;
            _watchdogLastPositionMs = -1;
            _watchdogStallSinceUtc = null;
            _watchdogNudged = false;
            ApplyCurrentVolume();
            try { _player.PlaybackSession.PlaybackRate = _rate; } catch { }
            if (IsUsingPairedRecording && _pendingPairedSeekSec is double seekSec)
            {
                _pendingPairedSeekSec = null;
                try
                {
                    double clamped = seekSec;
                    var natDur = _player.PlaybackSession.NaturalDuration;
                    if (natDur > System.TimeSpan.Zero)
                        clamped = Math.Clamp(seekSec, 0, Math.Max(0, natDur.TotalSeconds - 0.1));
                    _player.PlaybackSession.Position = System.TimeSpan.FromSeconds(clamped);
                }
                catch { }
            }
            if (_playing && _pendingAutoPlayOnOpen)
            {
                _pendingAutoPlayOnOpen = false;
                try { _player.Play(); } catch { }
                if (!IsUsingPairedRecording && _currentIndex >= 0 && _currentRawDurationMs > 0)
                {
                    _sentenceStartedUtc = DateTime.UtcNow;
                    int durMs = CurrentSentenceDurationMs;
                    _lastSyncedSentence = _currentIndex;
                    _lastSyncedElapsedMs = 0;
                    _lastSyncedAtUtc = _sentenceStartedUtc;
                    SentenceStarted?.Invoke(_currentIndex, durMs, true);
                }
            }
        }
        if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(Handle);
        else Handle();
    }

    private void OnMediaFailed(MediaPlayer sender, MediaPlayerFailedEventArgs args)
    {
        long gen = Volatile.Read(ref _mediaGeneration);
        void Handle()
        {
            if (_disposed || !_playing || gen != Volatile.Read(ref _mediaGeneration)) return;
            if (IsUsingPairedRecording)
            {
                Pause();
                ClearMountedSource(pauseFirst: false);
                SynthesisError?.Invoke("音频播放失败，请检查文件或播放设备后重试");
                return;
            }
            TriggerMediaRecovery();
        }
        if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(Handle);
        else Handle();
    }

    private void TriggerMediaRecovery()
    {
        if (_disposed || !_playing || IsUsingPairedRecording) return;
        if (_mediaRecoveryAttempts < MaxMediaRecoveryAttempts)
        {
            _mediaRecoveryAttempts++;
            int retryIdx = _currentIndex;
            int delayMs = _mediaRecoveryAttempts * 250;
            ClearMountedSource(pauseFirst: true);
            long gen = Volatile.Read(ref _mediaGeneration);
            _loadedPlayerSentence = -1;
            _loadedPlayerAudioKey = null;
            _ = Task.Run(async () =>
            {
                try { await Task.Delay(delayMs); } catch { return; }
                void Retry()
                {
                    if (_disposed || !_playing || _currentIndex != retryIdx || gen != Volatile.Read(ref _mediaGeneration))
                        return;
                    _ = SpeakCurrentAsync(fromMediaEnded: false, resetMediaRecovery: false);
                }
                if (_uiQueue is not null) _uiQueue.TryEnqueue(Retry);
                else Retry();
            });
            return;
        }

        _mediaRecoveryAttempts = 0;
        Pause();
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        ClearMountedSource(pauseFirst: false);
        SynthesisError?.Invoke("音频播放失败，请检查文件或播放设备后重试");
    }

    private async Task SpeakCurrentAsync(bool fromMediaEnded = false, bool resetMediaRecovery = true)
    {
        _cts?.Cancel();
        _cts?.Dispose();
        var cts = new CancellationTokenSource();
        _cts = cts;
        var token = cts.Token;
        _currentRawDurationMs = 0;
        _loadedPlayerSentence = -1;
        _loadedPlayerAudioKey = null;
        if (resetMediaRecovery) _mediaRecoveryAttempts = 0;
        lock (_prefetchLock) CancelLookaheadDelayLocked();
        ClearMountedSource(pauseFirst: !fromMediaEnded);

        int synthRetries = 0;
        while (_currentIndex >= 0 && _currentIndex < _sentences.Count)
        {
            if (token.IsCancellationRequested || !_playing) return;
            var text = _sentences[_currentIndex]?.Trim() ?? "";
            if (string.IsNullOrWhiteSpace(text) || !CardVoiceEngine.PlainSpokenText(text).Any(char.IsLetterOrDigit))
            {
                _currentIndex++;
                continue;
            }

            try
            {
                string recentKey = BuildRecentAudioKey(_currentIndex, text);
                PreparedClip? clip = null;
                PrefetchedClip<PreparedClip>? prefetched;
                lock (_prefetchLock)
                {
                    _prefetchTasks.Remove(_currentIndex, out prefetched);
                    // Always prune obsolete lookaheads so jumps never wait behind stale ONNX syntheses.
                    int maxKeep = _stepBySentence ? _currentIndex + 1 : _currentIndex + 4;
                    foreach (int index in _prefetchTasks.Keys
                        .Where(i => _stepBySentence ? i != _currentIndex + 1 : (i < _currentIndex || i > maxKeep))
                        .ToArray())
                    {
                        if (_prefetchTasks.Remove(index, out var obsolete))
                            _ = obsolete.DiscardAsync();
                    }
                }

                bool readyInMemory = (prefetched?.IsReady == true) || (!_dramaMode && TryGetRecentAudio(recentKey, out _));
                if (!readyInMemory)
                {
                    // Immediately jump reader highlight, live sentence text, and page follow (< 16ms)
                    // instead of leaving the previous sentence highlighted while synthesizing.
                    SentenceStarted?.Invoke(_currentIndex, 0, false);
                }

                if (prefetched is not null)
                {
                    clip = await prefetched.TakeAsync(token);
                }

                clip ??= await PrepareClipAsync(_currentIndex, text, token, throwOnError: true, isLookahead: false);
                if (token.IsCancellationRequested || !_playing)
                {
                    clip?.Source.Dispose();
                    return;
                }
                if (clip is null)
                {
                    throw new UserFacingException("当前句子未能合成声音，请重试或切换其他声音");
                }

                _currentRawDurationMs = clip.RawDurationMs;
                _sentenceStartedUtc = DateTime.UtcNow;
                _lastSyncedSentence = _currentIndex;
                _lastSyncedElapsedMs = 0;
                _lastSyncedAtUtc = _sentenceStartedUtc;

                _loadedPlayerSentence = _currentIndex;
                _loadedPlayerAudioKey = recentKey;
                UpdateSmtcMetadata();
                MountPlayerSource(clip.Source, autoPlay: true);
                ScheduleLookaheadDebounced(_currentIndex + 1);
                return;
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested)
            {
                return;
            }
            catch (Exception ex)
            {
                if (token.IsCancellationRequested || !_playing) return;
                if (!_singleSentenceMode
                    && synthRetries < TransientSynthesisRetryDelaysMs.Length
                    && IsTransientSynthesisFailure(ex))
                {
                    int delayMs = TransientSynthesisRetryDelaysMs[synthRetries++];
                    try { await Task.Delay(delayMs, token); }
                    catch (OperationCanceledException) { return; }
                    if (token.IsCancellationRequested || !_playing) return;
                    continue;
                }
                // Never silently substitute a single sentence with Windows system robot voice or skip ahead;
                // pause cleanly on the current sentence and let the listener retry or switch voices explicitly.
                Pause();
                _loadedPlayerSentence = -1;
                _loadedPlayerAudioKey = null;
                ClearMountedSource(pauseFirst: false);
                SynthesisError?.Invoke(UserErrorFormatter.Format(ex, "朗读暂时中断，请重试或切换其他声音"));
                return;
            }
        }

        if (_playing)
        {
            if (_singleSentenceMode) SentenceFinished?.Invoke();
            else SectionFinished?.Invoke();
        }
    }

    private void OnMediaEnded(MediaPlayer sender, object args) =>
        HandleMediaEndedCore(Volatile.Read(ref _mediaGeneration));

    private void HandleMediaEndedCore(long gen)
    {
        if (_disposed || !_playing || gen != Volatile.Read(ref _mediaGeneration)) return;

        // Paired recording track ended -> advance to next file seamlessly, or stop cleanly at end of audiobook
        if (IsUsingPairedRecording && _pairedRecording is not null)
        {
            void NextTrack()
            {
                if (_disposed || !_playing || gen != Volatile.Read(ref _mediaGeneration)) return;
                double trackEnd = _pairedFileIndex >= 0 && _pairedFileIndex < _pairedFileOffsets.Length && _pairedFileIndex < _pairedRecording.Files.Length
                    ? _pairedFileOffsets[_pairedFileIndex] + _pairedRecording.Files[_pairedFileIndex].Seconds
                    : _pairedGlobalPosSec;
                if (_pairedLastHeardGlobalSec >= 0)
                {
                    foreach (var row in _pairedHeardCoverage.Completed(_pairedLastHeardGlobalSec, trackEnd, Math.Max(1.2, _rate * 0.5 + 0.4)))
                        SentenceCompleted?.Invoke(row.Section, (int)row.Sentence);
                }
                int nextFile = _pairedFileIndex + 1;
                if (nextFile < _pairedRecording.Files.Length)
                {
                    _pairedLastHeardGlobalSec = trackEnd;
                    LoadAndPlayPairedFile(nextFile, 0, autoPlay: true);
                }
                else
                {
                    _pairedHeardCoverage.Reset();
                    _pairedLastHeardGlobalSec = -1;
                    bool wasChapSleep = _sleepMode == 2;
                    _sleepMode = 0;
                    _sleepDeadlineUtc = null;
                    _sleepRemainingSec = 0;
                    StopInternal(notify: true);
                    if (wasChapSleep)
                    {
                        SleepStateChanged?.Invoke();
                        SleepStopped?.Invoke("本章播完，已暂停并记住位置");
                    }
                }
            }
            if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(NextTrack);
            else NextTrack();
            return;
        }

        if (_singleSentenceMode)
        {
            SentenceFinished?.Invoke();
            return;
        }

        if (_sectionIndex is uint completedSec && _currentIndex >= 0)
        {
            SentenceCompleted?.Invoke(completedSec, _currentIndex);
        }

        int FindNextSpeakableIndex(int fromExclusive)
        {
            int idx = fromExclusive + 1;
            while (idx < _sentences.Count && string.IsNullOrWhiteSpace(_sentences[idx]))
                idx++;
            return idx;
        }

        // #17 & SleepStopped: evaluate _stopAfterSentence and _sleepMode == 2 before step/advance.
        if (_stopAfterSentence)
        {
            _stopAfterSentence = false;
            bool wasSleep = _sleepTriggeredStop || _sleepMode is 1 or 3;
            _sleepTriggeredStop = false;
            _sleepMode = 0;
            _sleepDeadlineUtc = null;
            _sleepRemainingSec = 0;
            void FinishStop()
            {
                if (_disposed || gen != Volatile.Read(ref _mediaGeneration)) return;
                Pause();
                RestoreVolume();
                SleepStateChanged?.Invoke();
                if (wasSleep) SleepStopped?.Invoke("已定时停在句尾并记住位置");
                SentenceFinished?.Invoke();
            }
            if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(FinishStop);
            else FinishStop();
            return;
        }

        if (_sleepMode == 2 && FindNextSpeakableIndex(_currentIndex) >= _sentences.Count)
        {
            _sleepMode = 0;
            _sleepDeadlineUtc = null;
            _sleepRemainingSec = 0;
            void FinishChapterSleep()
            {
                if (_disposed || gen != Volatile.Read(ref _mediaGeneration)) return;
                Pause();
                RestoreVolume();
                SleepStateChanged?.Invoke();
                SleepStopped?.Invoke("本章播完，已暂停并记住位置");
            }
            if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(FinishChapterSleep);
            else FinishChapterSleep();
            return;
        }

        if (EvaluateSentenceEnd(_stepBySentence, sleepTriggered: false, loopEnabled: false, loopWraps: false) == StepEndOutcome.PauseAtDone)
        {
            var completedRequest = _cts;
            if (_currentRawDurationMs <= 0) return;
            int doneDurMs = Math.Max(1, CurrentSentenceDurationMs);
            void FinishStepPause()
            {
                if (_disposed || !_playing || !ReferenceEquals(_cts, completedRequest) || gen != Volatile.Read(ref _mediaGeneration)) return;
                PauseAtSentenceEnd(doneDurMs);
            }
            if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(FinishStepPause);
            else FinishStepPause();
            return;
        }

        void Advance()
        {
            if (_disposed || !_playing || gen != Volatile.Read(ref _mediaGeneration)) return;
            if (_stopAfterSentence)
            {
                _stopAfterSentence = false;
                bool wasSleep = _sleepTriggeredStop || _sleepMode is 1 or 3;
                _sleepTriggeredStop = false;
                _sleepMode = 0;
                _sleepDeadlineUtc = null;
                _sleepRemainingSec = 0;
                Pause();
                RestoreVolume();
                SleepStateChanged?.Invoke();
                if (wasSleep) SleepStopped?.Invoke("已定时停在句尾并记住位置");
                SentenceFinished?.Invoke();
                return;
            }

            int nextIdx = FindNextSpeakableIndex(_currentIndex);
            if (_sleepMode == 2 && nextIdx >= _sentences.Count)
            {
                _sleepMode = 0;
                _sleepDeadlineUtc = null;
                _sleepRemainingSec = 0;
                Pause();
                RestoreVolume();
                SleepStateChanged?.Invoke();
                SleepStopped?.Invoke("本章播完，已暂停并记住位置");
                return;
            }

            if (nextIdx < _sentences.Count)
            {
                _currentIndex = nextIdx;
                _ = SpeakCurrentAsync(fromMediaEnded: true);
            }
            else
            {
                SectionFinished?.Invoke();
            }
        }

        if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(Advance);
        else Advance();
    }

    private void OnSmtcButtonPressed(SystemMediaTransportControls sender, SystemMediaTransportControlsButtonPressedEventArgs args)
    {
        void Handle()
        {
            if (_isSleepFading && args.Button is SystemMediaTransportControlsButton.Play or SystemMediaTransportControlsButton.Next or SystemMediaTransportControlsButton.Previous)
            {
                ExtendSleep(10);
                return;
            }
            switch (args.Button)
            {
                case SystemMediaTransportControlsButton.Play: HandleControl(StepControlInput.Play); break;
                case SystemMediaTransportControlsButton.Pause: HandleControl(StepControlInput.Pause); break;
                case SystemMediaTransportControlsButton.Next: HandleControl(StepControlInput.MediaNext); break;
                case SystemMediaTransportControlsButton.Previous: HandleControl(StepControlInput.MediaPrevious); break;
            }
        }
        if (_uiQueue is not null && !_uiQueue.HasThreadAccess) _uiQueue.TryEnqueue(Handle);
        else Handle();
    }

    private void UpdateSmtcMetadata()
    {
        try
        {
            var metadata = (_bookTitle, _chapterTitle, _coverPath);
            if (_publishedMetadata == metadata) return;
            var updater = _player.SystemMediaTransportControls.DisplayUpdater;
            updater.Type = MediaPlaybackType.Music;
            updater.MusicProperties.Title = string.IsNullOrEmpty(_chapterTitle) ? _bookTitle : _chapterTitle;
            updater.MusicProperties.Artist = _bookTitle;
            string? coverPath = _coverPath;
            if (!string.IsNullOrEmpty(coverPath) && File.Exists(coverPath))
            {
                _ = Task.Run(async () =>
                {
                    try
                    {
                        var file = await Windows.Storage.StorageFile.GetFileFromPathAsync(coverPath);
                        if (_coverPath != coverPath) return;
                        updater.Thumbnail = RandomAccessStreamReference.CreateFromFile(file);
                        updater.Update();
                    }
                    catch { }
                });
            }
            updater.Update();
            _publishedMetadata = metadata;
        }
        catch { }
    }

    public void Dispose()
    {
        _disposed = true;
        if (_library is not null)
        {
            _library.Mili.Ready -= OnOfflineModelReady;
            _library.Pokka.Ready -= OnOfflineModelReady;
            _library.NeuTts.Ready -= OnOfflineModelReady;
            _library.Kokoro.Ready -= OnOfflineModelReady;
        }
        try { _tickTimer?.Stop(); } catch { }
        StopInternal(notify: false);
        try { _ambientPlayer?.Pause(); _ambientPlayer?.Dispose(); } catch { }
        _player.MediaOpened -= OnMediaOpened;
        _player.MediaFailed -= OnMediaFailed;
        _player.MediaEnded -= OnMediaEnded;
        _player.Dispose();
        bool locked = false;
        try { locked = _synthLock.Wait(300); } catch { }
        try { _synth.Dispose(); } catch { }
        finally
        {
            if (locked) { try { _synthLock.Release(); } catch { } }
            try { _synthLock.Dispose(); } catch { }
        }
    }
}
