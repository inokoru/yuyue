using System.Collections.Concurrent;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Playback;
using Windows.Media.Transcoding;
using Windows.Storage;
using Yuyue.Core;
using TimeSpan = System.TimeSpan;

namespace Yuyue.Speech;

public enum TheatreJobPhase
{
    Idle,
    Scripting,
    Rendering,
    Retaking,
    Failed,
}

public sealed record TheatreJobState(
    TheatreJobPhase Phase,
    int Step = 0,
    int Total = 0,
    string Detail = "",
    uint TargetSceneIndex = 0)
{
    public static readonly TheatreJobState IdleState = new(TheatreJobPhase.Idle);
}

public sealed record TheatreBatchProgress(
    int DoneChapters,
    int TotalChapters,
    uint ActiveSection);

public sealed record TheatreEngineOption(
    TheatreEngine Engine,
    string Name,
    string Icon,
    string Price,
    double? PerChapterYuan,
    string[] Tags,
    bool SupportsBgm)
{
    public static readonly TheatreEngineOption[] All =
    [
        new(
            TheatreEngine.SeedAudio15,
            "Seed Audio 1.5",
            "music",
            "约 ¥0.8 / 章",
            0.8,
            ["含配乐", "空间环境声", "自然气口"],
            true),
        new(
            TheatreEngine.Gemini38Multi,
            "Gemini 3.8 多角色",
            "sparkles",
            "约 ¥0.4 / 章",
            0.4,
            ["纯多人对白", "中文读音准"],
            false),
        new(
            TheatreEngine.L2Sequential,
            "多角色朗读拼接",
            "people",
            "不额外计费",
            0.0,
            ["复用已配音色", "不含配乐"],
            false),
        new(
            TheatreEngine.ElevenDialogue,
            "ElevenLabs 对话",
            "waveform",
            "按字数",
            null,
            ["纯多人对白", "毫秒对齐"],
            false),
        new(
            TheatreEngine.FishDrama3,
            "Fish Drama 3",
            "headphones",
            "按时长",
            null,
            ["纯多人对白", "最多 16 角色"],
            false),
    ];

    public static TheatreEngineOption ForEngine(TheatreEngine engine) =>
        All.FirstOrDefault(o => o.Engine == engine) ?? All[2];
}

/// <summary>
/// Audio-Drama ("声剧") production worker, scene WAV playback coordinator, and M4B exporter for Windows.
/// Mirrors <c>apple/Yuyue/Speech/TheatreWorker.swift</c> 1:1 while keeping all Core UniFFI calls
/// and playback cleanly decoupled from WinUI threads.
/// </summary>
public sealed class TheatreWorker : IDisposable
{
    public static TheatreWorker Shared { get; } = new();

    public const string SeedAudioKeyName = "theatre.seedAudio.falKey";
    public static readonly double[] SupportedRates = [0.8, 1.0, 1.25, 1.5, 2.0];

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(240) };

    public event Action<string>? Updated;
    public event Action? PlaybackChanged;

    private readonly ConcurrentDictionary<string, TheatreJobState> _jobStates = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, string> _fallbackNotices = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, TheatreBatchProgress> _batchByBook = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _tasks = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _batchTasks = new(StringComparer.Ordinal);

    // Active playback state
    private readonly object _playLock = new();
    private MediaPlayer? _player;
    private MediaSource? _currentSource;
    private CancellationTokenSource? _tickCts;
    private LibraryService? _playbackLibrary;
    private TheatreEpisode? _playbackEpisode;

    public string? PlayingBookId { get; private set; }
    public string PlayingBookTitle { get; private set; } = "";
    public uint? PlayingSection { get; private set; }
    public uint? PlayingSceneIndex { get; private set; }
    public bool IsPlaying { get; private set; }
    public double CurrentTime { get; private set; }
    public double Duration { get; private set; }
    public double PlaybackRate { get; private set; } = 1.0;
    public uint? ActiveEventIndex { get; private set; }
    public int? ActiveSourceSentence { get; private set; }
    public string ActiveSubtitle { get; private set; } = "";

    private TheatreWorker() { }

    public static string EpisodeKey(string bookId, uint section) => $"{bookId}::{section}";

    public static string? GetSeedAudioKey(LibraryService library)
    {
        string raw = (library.Secrets.Get(SeedAudioKeyName) ?? "").Trim();
        return string.IsNullOrEmpty(raw) ? null : raw;
    }

    public static void SetSeedAudioKey(LibraryService library, string key)
    {
        string trimmed = (key ?? "").Trim();
        library.Secrets.Set(SeedAudioKeyName, trimmed);
        Shared.Updated?.Invoke("");
    }

    public static string? GetGeminiTheatreKey(LibraryService library)
    {
        string k = (library.CloudVoices.GetApiKey(CloudTtsProvider.Gemini) ?? "").Trim();
        if (!string.IsNullOrEmpty(k)) return k;
        string shared = (library.Secrets.Get("ai.key.gemini") ?? "").Trim();
        return string.IsNullOrEmpty(shared) ? null : shared;
    }

    public static bool IsEngineConfigured(LibraryService library, TheatreEngine engine) => engine switch
    {
        TheatreEngine.SeedAudio15 => GetSeedAudioKey(library) is not null,
        TheatreEngine.Gemini38Multi => GetGeminiTheatreKey(library) is not null,
        TheatreEngine.ElevenDialogue => library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs),
        TheatreEngine.FishDrama3 => library.CloudVoices.IsConfigured(CloudTtsProvider.Fish),
        TheatreEngine.L2Sequential => true,
        TheatreEngine.QwenAudioNext => false,
        _ => false,
    };

    public static TheatreEngine RecommendedEngine(LibraryService library)
    {
        if (GetSeedAudioKey(library) is not null) return TheatreEngine.SeedAudio15;
        if (GetGeminiTheatreKey(library) is not null) return TheatreEngine.Gemini38Multi;
        if (library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs)) return TheatreEngine.ElevenDialogue;
        if (library.CloudVoices.IsConfigured(CloudTtsProvider.Fish)) return TheatreEngine.FishDrama3;
        return TheatreEngine.L2Sequential;
    }

    public static string SceneAudioDir(LibraryService library, string bookId, uint section) =>
        Path.Combine(library.DataDir, "books", bookId, "theatre", $"sec_{section}");

    public static string SceneAudioPath(LibraryService library, string bookId, uint section, string relPath) =>
        Path.Combine(SceneAudioDir(library, bookId, section), relPath);

    public static string? PlayableRelPath(TheatreScene scene)
    {
        if (!string.IsNullOrWhiteSpace(scene.AudioRelPath)) return scene.AudioRelPath;
        if (!string.IsNullOrWhiteSpace(scene.PrevAudioRelPath)) return scene.PrevAudioRelPath;
        return null;
    }

    public TheatreJobState GetJobState(string bookId, uint section) =>
        _jobStates.TryGetValue(EpisodeKey(bookId, section), out var st) ? st : TheatreJobState.IdleState;

    public TheatreBatchProgress? GetBatchProgress(string bookId) =>
        _batchByBook.TryGetValue(bookId, out var b) ? b : null;

    public bool IsBusy(string bookId, uint section)
    {
        if (_batchByBook.ContainsKey(bookId)) return true;
        var phase = GetJobState(bookId, section).Phase;
        return phase is TheatreJobPhase.Scripting or TheatreJobPhase.Rendering or TheatreJobPhase.Retaking;
    }

    public bool IsBookBusy(string bookId) => GetBookBusyProgress(bookId) is not null;

    /// <summary>Returns aggregate 0..1 progress if any chapter of <paramref name="bookId"/> is generating.</summary>
    public double? GetBookBusyProgress(string bookId)
    {
        string prefix = $"{bookId}::";
        foreach (var kv in _jobStates)
        {
            if (!kv.Key.StartsWith(prefix, StringComparison.Ordinal)) continue;
            var st = kv.Value;
            switch (st.Phase)
            {
                case TheatreJobPhase.Scripting:
                    return Math.Clamp(Math.Max(1, st.Step) / (double)Math.Max(1, st.Total) * 0.24, 0.08, 0.24);
                case TheatreJobPhase.Rendering:
                    return Math.Clamp(0.24 + st.Step / (double)Math.Max(1, st.Total) * 0.72, 0.24, 0.96);
                case TheatreJobPhase.Retaking:
                    return 0.80;
            }
        }
        return null;
    }

    public string? BackgroundStatusText(string bookId, uint section)
    {
        if (_batchByBook.TryGetValue(bookId, out var batch))
            return L10n.Tr($"声剧 {batch.DoneChapters + 1}/{batch.TotalChapters} 章", $"Audio Drama {batch.DoneChapters + 1}/{batch.TotalChapters} ch");

        var st = GetJobState(bookId, section);
        return st.Phase switch
        {
            TheatreJobPhase.Scripting => st.Total > 1
                ? L10n.Tr($"声剧分镜 {st.Step}/{st.Total}", $"Scripting {st.Step}/{st.Total}")
                : L10n.T("声剧分镜中"),
            TheatreJobPhase.Rendering => L10n.Tr($"声剧 {st.Step + 1}/{Math.Max(1, st.Total)} 段", $"Audio Drama {st.Step + 1}/{Math.Max(1, st.Total)}"),
            TheatreJobPhase.Retaking => L10n.Tr($"重做第 {st.TargetSceneIndex + 1} 段", $"Retaking scene {st.TargetSceneIndex + 1}"),
            _ => null,
        };
    }

    public string? GetFallbackNotice(string bookId, uint section) =>
        _fallbackNotices.TryGetValue(EpisodeKey(bookId, section), out var msg) ? msg : null;

    public void ClearFallbackNotice(string bookId, uint section) =>
        _fallbackNotices.TryRemove(EpisodeKey(bookId, section), out _);

    public bool IsPlayingEpisode(string bookId, uint section) =>
        string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section && IsPlaying;

    // ── Episode Generation ──────────────────────────────────────────────────────

    public void GenerateChapter(
        LibraryService library,
        string bookId,
        uint section,
        string language,
        string defaultNarratorId,
        TheatreEngine? preferredEngine,
        string? directorNote)
    {
        string key = EpisodeKey(bookId, section);
        if (!library.Companion.IsConfigured)
        {
            _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, "尚未配置大模型，请在「设置 · 书伴」中添加服务商");
            Updated?.Invoke(key);
            return;
        }

        var engine = preferredEngine ?? RecommendedEngine(library);
        CancelBatch(bookId);
        CancelTask(key);
        _fallbackNotices.TryRemove(key, out _);
        _jobStates[key] = new TheatreJobState(TheatreJobPhase.Scripting, 1, 1);
        Updated?.Invoke(key);

        var cts = new CancellationTokenSource();
        _tasks[key] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                await RunChapterPipelineAsync(library, bookId, section, engine, language, defaultNarratorId, directorNote, ct);
            }
            finally
            {
                if (_tasks.TryGetValue(key, out var cur) && ReferenceEquals(cur, cts))
                    _tasks.TryRemove(key, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(key);
            }
        }, ct);
    }

    public void GenerateChapters(
        LibraryService library,
        string bookId,
        IReadOnlyList<uint> sections,
        string language,
        string defaultNarratorId,
        TheatreEngine? preferredEngine,
        string? directorNote)
    {
        var unique = new List<uint>();
        foreach (uint sec in sections)
        {
            if (!unique.Contains(sec)) unique.Add(sec);
        }
        if (unique.Count == 0) return;
        if (unique.Count == 1)
        {
            GenerateChapter(library, bookId, unique[0], language, defaultNarratorId, preferredEngine, directorNote);
            return;
        }

        uint first = unique[0];
        if (!library.Companion.IsConfigured)
        {
            string firstKey = EpisodeKey(bookId, first);
            _jobStates[firstKey] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, "尚未配置大模型，请在「设置 · 书伴」中添加服务商");
            Updated?.Invoke(firstKey);
            return;
        }

        var engine = preferredEngine ?? RecommendedEngine(library);
        CancelBatch(bookId);
        foreach (uint sec in unique)
            CancelTask(EpisodeKey(bookId, sec));

        _batchByBook[bookId] = new TheatreBatchProgress(0, unique.Count, first);
        Updated?.Invoke(bookId);

        var cts = new CancellationTokenSource();
        _batchTasks[bookId] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                for (int i = 0; i < unique.Count; i++)
                {
                    if (ct.IsCancellationRequested) break;
                    uint sec = unique[i];
                    _batchByBook[bookId] = new TheatreBatchProgress(i, unique.Count, sec);
                    string key = EpisodeKey(bookId, sec);
                    _fallbackNotices.TryRemove(key, out _);
                    _jobStates[key] = new TheatreJobState(TheatreJobPhase.Scripting, 1, 1);
                    Updated?.Invoke(key);

                    bool ok = await RunChapterPipelineAsync(library, bookId, sec, engine, language, defaultNarratorId, directorNote, ct);
                    if (!ok) break;
                }
            }
            finally
            {
                if (_batchTasks.TryGetValue(bookId, out var cur) && ReferenceEquals(cur, cts))
                    _batchTasks.TryRemove(bookId, out _);
                _batchByBook.TryRemove(bookId, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(bookId);
            }
        }, ct);
    }

    public void RenderMissingScenes(
        LibraryService library,
        string bookId,
        uint section,
        string language,
        string defaultNarratorId,
        TheatreEngine? preferredEngine)
    {
        string key = EpisodeKey(bookId, section);
        TheatreEpisode? existing = null;
        try { existing = library.Core.TheatreEpisode(bookId, section); } catch { }
        if (existing is null || existing.Scenes.Length == 0) return;

        var engine = preferredEngine ?? existing.Engine;
        CancelTask(key);
        _fallbackNotices.TryRemove(key, out _);
        _jobStates[key] = new TheatreJobState(TheatreJobPhase.Rendering, 0, Math.Max(1, existing.Scenes.Length), existing.Scenes[0].Title);
        Updated?.Invoke(key);

        var cts = new CancellationTokenSource();
        _tasks[key] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                var slots = SlotsForTheatre(library, language, engine);
                var episode = library.Core.TheatreResolveVoices(bookId, section, slots, defaultNarratorId);
                int total = Math.Max(1, episode.Scenes.Length);
                foreach (var scene in episode.Scenes)
                {
                    ct.ThrowIfCancellationRequested();
                    if (!string.IsNullOrWhiteSpace(scene.AudioRelPath))
                    {
                        string path = SceneAudioPath(library, bookId, section, scene.AudioRelPath);
                        if (File.Exists(path)) continue;
                    }
                    _jobStates[key] = new TheatreJobState(TheatreJobPhase.Rendering, (int)scene.SceneIndex, total, scene.Title);
                    Updated?.Invoke(key);
                    episode = await RenderAndStoreSceneAsync(library, bookId, section, scene.SceneIndex, engine, language, defaultNarratorId, ct);
                }
                _jobStates[key] = TheatreJobState.IdleState;
                RefreshPlaybackEpisodeIfActive(bookId, section, episode);
            }
            catch (OperationCanceledException)
            {
                _jobStates[key] = TheatreJobState.IdleState;
            }
            catch (Exception ex)
            {
                _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, UserErrorFormatter.Format(ex, "声剧渲染中断，请重试"));
            }
            finally
            {
                if (_tasks.TryGetValue(key, out var cur) && ReferenceEquals(cur, cts))
                    _tasks.TryRemove(key, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(key);
            }
        }, ct);
    }

    public void RerenderScene(
        LibraryService library,
        string bookId,
        uint section,
        uint sceneIndex,
        string language,
        string defaultNarratorId,
        TheatreEngine? preferredEngine)
    {
        string key = EpisodeKey(bookId, section);
        TheatreEpisode? existing = null;
        try { existing = library.Core.TheatreEpisode(bookId, section); } catch { }
        var scene = existing?.Scenes.FirstOrDefault(s => s.SceneIndex == sceneIndex);
        if (existing is null || scene is null) return;

        var engine = preferredEngine ?? existing.Engine;
        CancelTask(key);
        _fallbackNotices.TryRemove(key, out _);
        _jobStates[key] = new TheatreJobState(TheatreJobPhase.Rendering, (int)sceneIndex, Math.Max(1, existing.Scenes.Length), scene.Title);
        Updated?.Invoke(key);

        var cts = new CancellationTokenSource();
        _tasks[key] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                var slots = SlotsForTheatre(library, language, engine);
                _ = library.Core.TheatreResolveVoices(bookId, section, slots, defaultNarratorId);
                var finished = await RenderAndStoreSceneAsync(library, bookId, section, sceneIndex, engine, language, defaultNarratorId, ct);
                _jobStates[key] = TheatreJobState.IdleState;
                RefreshPlaybackEpisodeIfActive(bookId, section, finished);
            }
            catch (OperationCanceledException)
            {
                _jobStates[key] = TheatreJobState.IdleState;
            }
            catch (Exception ex)
            {
                _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, UserErrorFormatter.Format(ex, "段落重新渲染失败"));
            }
            finally
            {
                if (_tasks.TryGetValue(key, out var cur) && ReferenceEquals(cur, cts))
                    _tasks.TryRemove(key, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(key);
            }
        }, ct);
    }

    public TheatreEpisode? UpdateSceneSpeaker(
        LibraryService library,
        string bookId,
        uint section,
        uint sceneIndex,
        string speakerId,
        string? voiceId)
    {
        if (string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section && PlayingSceneIndex == sceneIndex)
            Stop();

        string? cardId = !string.IsNullOrEmpty(voiceId) &&
                         (voiceId.StartsWith("cloned.", StringComparison.Ordinal) || voiceId.StartsWith("card.", StringComparison.Ordinal))
            ? voiceId
            : null;
        try
        {
            var ep = library.Core.TheatreUpdateSceneSpeaker(bookId, section, sceneIndex, speakerId, voiceId, cardId);
            RefreshPlaybackEpisodeIfActive(bookId, section, ep);
            Updated?.Invoke(EpisodeKey(bookId, section));
            return ep;
        }
        catch { return null; }
    }

    public TheatreEpisode? UpdateSceneCues(
        LibraryService library,
        string bookId,
        uint section,
        uint sceneIndex,
        string acousticSpace,
        string ambienceCue,
        string? bgmCue)
    {
        if (string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section && PlayingSceneIndex == sceneIndex)
            Stop();

        try
        {
            var ep = library.Core.TheatreUpdateSceneCues(bookId, section, sceneIndex, acousticSpace, ambienceCue, bgmCue);
            RefreshPlaybackEpisodeIfActive(bookId, section, ep);
            Updated?.Invoke(EpisodeKey(bookId, section));
            return ep;
        }
        catch { return null; }
    }

    // ── Single-Scene Retake (Preserves V1 on Disk) ─────────────────────────────

    public void RetakeScene(
        LibraryService library,
        string bookId,
        uint section,
        uint sceneIndex,
        string language,
        string defaultNarratorId,
        string userNote)
    {
        string key = EpisodeKey(bookId, section);
        if (!library.Companion.IsConfigured)
        {
            _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, "尚未配置大模型，请在「设置 · 书伴」中添加服务商");
            Updated?.Invoke(key);
            return;
        }

        CancelTask(key);
        _fallbackNotices.TryRemove(key, out _);
        _jobStates[key] = new TheatreJobState(TheatreJobPhase.Retaking, 0, 1, "", sceneIndex);
        Updated?.Invoke(key);

        var cts = new CancellationTokenSource();
        _tasks[key] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                var prompt = library.Core.TheatreRetakeScenePrompt(bookId, section, sceneIndex, userNote);
                ct.ThrowIfCancellationRequested();

                string reply = await library.Companion.ChatAsync(
                    prompt.UserPrompt,
                    prompt.SystemPrompt,
                    maxTokens: Math.Max(1_200, (int)prompt.MaxOutputTokens),
                    fast: false,
                    source: UsageSource.Drama,
                    ct: ct);
                ct.ThrowIfCancellationRequested();

                TheatreEngine currentEngine = RecommendedEngine(library);
                try
                {
                    if (library.Core.TheatreEpisode(bookId, section) is { } curEp)
                        currentEngine = curEp.Engine;
                }
                catch { }

                var slots = SlotsForTheatre(library, language, currentEngine);
                var updatedEp = library.Core.TheatreApplyRetakeScene(
                    bookId,
                    section,
                    sceneIndex,
                    reply,
                    slots,
                    defaultNarratorId);

                var finished = await RenderAndStoreSceneAsync(
                    library,
                    bookId,
                    section,
                    sceneIndex,
                    updatedEp.Engine,
                    language,
                    defaultNarratorId,
                    ct);
                _jobStates[key] = TheatreJobState.IdleState;
                RefreshPlaybackEpisodeIfActive(bookId, section, finished);
            }
            catch (OperationCanceledException)
            {
                _jobStates[key] = TheatreJobState.IdleState;
            }
            catch (Exception ex)
            {
                _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, UserErrorFormatter.Format(ex, "重做段落失败，请重试"));
            }
            finally
            {
                if (_tasks.TryGetValue(key, out var cur) && ReferenceEquals(cur, cts))
                    _tasks.TryRemove(key, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(key);
            }
        }, ct);
    }

    public void Cancel(string bookId, uint section)
    {
        string key = EpisodeKey(bookId, section);
        CancelTask(key);
        if (_batchByBook.TryGetValue(bookId, out var batch))
        {
            CancelBatch(bookId);
            _jobStates[EpisodeKey(bookId, batch.ActiveSection)] = TheatreJobState.IdleState;
        }
        _jobStates[key] = TheatreJobState.IdleState;
        Updated?.Invoke(key);
    }

    public void DeleteEpisode(LibraryService library, string bookId, uint section)
    {
        Cancel(bookId, section);
        if (string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section)
            Stop();
        try { library.Core.TheatreDeleteEpisode(bookId, section); } catch { }
        Updated?.Invoke(EpisodeKey(bookId, section));
    }

    public TheatreEpisode? SwapSceneTake(LibraryService library, string bookId, uint section, uint sceneIndex)
    {
        TheatreEpisode updated;
        try { updated = library.Core.TheatreSwapSceneTake(bookId, section, sceneIndex); }
        catch { return null; }

        if (string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section)
        {
            _playbackEpisode = updated;
            if (PlayingSceneIndex == sceneIndex && IsPlaying)
                Play(library, updated, sceneIndex, PlayingBookTitle);
        }
        Updated?.Invoke(EpisodeKey(bookId, section));
        return updated;
    }

    public TheatreEpisode? KeepSceneTake(LibraryService library, string bookId, uint section, uint sceneIndex)
    {
        TheatreEpisode updated;
        try { updated = library.Core.TheatreKeepSceneTake(bookId, section, sceneIndex); }
        catch { return null; }

        RefreshPlaybackEpisodeIfActive(bookId, section, updated);
        Updated?.Invoke(EpisodeKey(bookId, section));
        return updated;
    }

    // ── Chapter Pipeline & Scene Rendering ──────────────────────────────────────

    private async Task<bool> RunChapterPipelineAsync(
        LibraryService library,
        string bookId,
        uint section,
        TheatreEngine engine,
        string language,
        string defaultNarratorId,
        string? directorNote,
        CancellationToken ct)
    {
        string key = EpisodeKey(bookId, section);
        try
        {
            var slots = SlotsForTheatre(library, language, engine);
            TheatreEpisode? episode = null;
            uint partIndex = 0;

            while (true)
            {
                ct.ThrowIfCancellationRequested();
                var prompt = library.Core.TheatreScriptPartPrompt(bookId, section, partIndex, engine, directorNote);
                if (prompt is null) break;

                _jobStates[key] = new TheatreJobState(
                    TheatreJobPhase.Scripting,
                    (int)prompt.PartIndex + 1,
                    Math.Max(1, (int)prompt.TotalParts));
                Updated?.Invoke(key);

                string reply = await library.Companion.ChatAsync(
                    prompt.UserPrompt,
                    prompt.SystemPrompt,
                    maxTokens: Math.Max(1_200, (int)prompt.MaxOutputTokens),
                    fast: false,
                    source: UsageSource.Drama,
                    ct: ct);
                ct.ThrowIfCancellationRequested();

                episode = library.Core.TheatreApplyScriptPart(
                    bookId,
                    section,
                    partIndex,
                    engine,
                    reply,
                    slots,
                    defaultNarratorId);
                Updated?.Invoke(key);

                partIndex++;
                if (partIndex >= prompt.TotalParts) break;
            }

            if (episode is null || episode.Scenes.Length == 0)
                throw new UserFacingException("本章暂无可编排的正文内容");

            int total = Math.Max(1, episode.Scenes.Length);
            foreach (var scene in episode.Scenes)
            {
                ct.ThrowIfCancellationRequested();
                _jobStates[key] = new TheatreJobState(TheatreJobPhase.Rendering, (int)scene.SceneIndex, total, scene.Title);
                Updated?.Invoke(key);

                episode = await RenderAndStoreSceneAsync(
                    library,
                    bookId,
                    section,
                    scene.SceneIndex,
                    engine,
                    language,
                    defaultNarratorId,
                    ct);
            }

            _jobStates[key] = TheatreJobState.IdleState;
            RefreshPlaybackEpisodeIfActive(bookId, section, episode);
            return true;
        }
        catch (OperationCanceledException)
        {
            _jobStates[key] = TheatreJobState.IdleState;
            return false;
        }
        catch (Exception ex)
        {
            string msg = UserErrorFormatter.Format(ex, "声剧生成失败，请检查网络或配置后重试");
            _jobStates[key] = new TheatreJobState(TheatreJobPhase.Failed, 0, 0, msg);
            try
            {
                if (library.Core.TheatreEpisode(bookId, section) is { } ep)
                {
                    var failed = ep with { Status = TheatreStatus.Failed, ErrorMessage = msg };
                    library.Core.TheatreSaveEpisode(bookId, failed);
                }
            }
            catch { }
            return false;
        }
    }

    private static CastVoiceSlot[] SlotsForTheatre(LibraryService library, string language, TheatreEngine engine)
    {
        var baseSlots = CastScriptWorker.BuildVoiceSlots(library, language, "cloud_director");
        if (engine == TheatreEngine.SeedAudio15)
        {
            return baseSlots
                .OrderByDescending(s => s.Id.StartsWith("cloned.", StringComparison.Ordinal) || s.Id.StartsWith("card.", StringComparison.Ordinal))
                .ToArray();
        }
        string? prefix = engine switch
        {
            TheatreEngine.ElevenDialogue => "cloud.elevenlabs.",
            TheatreEngine.FishDrama3 => "cloud.fish.",
            TheatreEngine.Gemini38Multi => "cloud.gemini.",
            _ => null,
        };
        if (prefix is null) return baseSlots;
        return baseSlots
            .OrderByDescending(s => s.Id.StartsWith(prefix, StringComparison.Ordinal))
            .ToArray();
    }

    private async Task<TheatreEpisode> RenderAndStoreSceneAsync(
        LibraryService library,
        string bookId,
        uint section,
        uint sceneIndex,
        TheatreEngine engine,
        string language,
        string defaultNarratorId,
        CancellationToken ct)
    {
        var compiled = library.Core.TheatreCompileScene(bookId, section, sceneIndex, engine);
        string dir = SceneAudioDir(library, bookId, section);
        Directory.CreateDirectory(dir);

        string? prevRel = null;
        try
        {
            prevRel = library.Core.TheatreEpisode(bookId, section)?
                .Scenes.FirstOrDefault(s => s.SceneIndex == sceneIndex)?.PrevAudioRelPath;
        }
        catch { }

        string relPath = string.Equals(prevRel, $"scene_{sceneIndex}.wav", StringComparison.Ordinal)
            ? $"scene_{sceneIndex}_v2.wav"
            : $"scene_{sceneIndex}.wav";
        string outPath = Path.Combine(dir, relPath);

        // Channel 1: Native L3 single-pass render when configured & supported.
        var l3 = await TryNativeL3RenderAsync(library, bookId, compiled, ct);
        if (l3.Rendered && l3.WavBytes is { Length: > 44 })
        {
            await WriteBytesAtomicAsync(outPath, l3.WavBytes, ct);
            return library.Core.TheatreRecordSceneAudio(
                bookId,
                section,
                sceneIndex,
                relPath,
                l3.DurationMs,
                l3.Timings,
                l3.UsedEngine);
        }
        if (!string.IsNullOrWhiteSpace(l3.FallbackReason))
            _fallbackNotices[EpisodeKey(bookId, section)] = l3.FallbackReason;

        // Channel 2: Universal L2Sequential fallback + Rust -18 LUFS / InnerOs / overlap mixer.
        var clips = new List<TheatreMixClip>(compiled.Lines.Length);
        using var synthPlayer = new AudioPlayer(library, defaultNarratorId, language);
        synthPlayer.SetBookContext(bookId, language);

        foreach (var line in compiled.Lines)
        {
            ct.ThrowIfCancellationRequested();
            if (line.Kind == TheatreEventKind.Pause || string.IsNullOrWhiteSpace(line.Text))
            {
                clips.Add(new TheatreMixClip(
                    line.EventIndex,
                    TheatreEventKind.Pause,
                    [],
                    24_000,
                    line.PauseAfterMs,
                    0,
                    line.SourceSentence));
                continue;
            }

            string targetVoice = !string.IsNullOrWhiteSpace(line.VoiceId) ? line.VoiceId : defaultNarratorId;
            var acting = CloudVoiceActing.FromParts(
                line.Direction,
                line.Mood,
                line.Kind == TheatreEventKind.InnerOs ? UtteranceKind.InnerThought : UtteranceKind.Dialogue,
                line.VoicePersona,
                line.PrevContext);

            byte[]? wav = await synthPlayer.SynthesizeVoiceWavAsync(line.Text, targetVoice, acting, ct);
            if (wav is not { Length: > 44 } && !string.Equals(targetVoice, defaultNarratorId, StringComparison.Ordinal))
                wav = await synthPlayer.SynthesizeVoiceWavAsync(line.Text, defaultNarratorId, acting, ct);
            if (wav is not { Length: > 44 }) continue;

            var (samples, rate) = CastScriptWorker.DecodeWavToMonoFloat(wav);
            if (samples.Length == 0 || rate <= 0) continue;

            clips.Add(new TheatreMixClip(
                line.EventIndex,
                line.Kind,
                samples,
                (uint)rate,
                line.PauseAfterMs,
                line.OverlapPrevMs,
                line.SourceSentence));
        }

        var mixed = library.Core.TheatreMixScenePcm(clips.ToArray(), 24_000);
        if (mixed.Samples.Length == 0)
            throw new UserFacingException("本场未能合成有效音频，请检查语音配置后重试");

        byte[] outWav = CastScriptWorker.WrapFloatMonoAsWav(mixed.Samples, (int)mixed.Rate);
        await WriteBytesAtomicAsync(outPath, outWav, ct);

        return library.Core.TheatreRecordSceneAudio(
            bookId,
            section,
            sceneIndex,
            relPath,
            mixed.DurationMs,
            mixed.Timings,
            TheatreEngine.L2Sequential);
    }

    private sealed record L3RenderOutcome(
        bool Rendered,
        byte[]? WavBytes,
        uint DurationMs,
        TheatreEventTiming[] Timings,
        TheatreEngine UsedEngine,
        string? FallbackReason)
    {
        public static L3RenderOutcome Fallback(string? reason) =>
            new(false, null, 0, [], TheatreEngine.L2Sequential, reason);

        public static L3RenderOutcome Ok(byte[] wav, uint durationMs, TheatreEventTiming[] timings, TheatreEngine engine) =>
            new(true, wav, durationMs, timings, engine, null);
    }

    private static string? ResolvedVoiceCardId(TheatreSpeaker sp)
    {
        if (!string.IsNullOrWhiteSpace(sp.VoiceCardId)) return sp.VoiceCardId;
        if (!string.IsNullOrWhiteSpace(sp.VoiceId) &&
            (sp.VoiceId.StartsWith("cloned.", StringComparison.Ordinal) || sp.VoiceId.StartsWith("card.", StringComparison.Ordinal)))
            return sp.VoiceId;
        return null;
    }

    private static (byte[] Wav, string Text)? TryReadVoiceCardReference(LibraryService library, string bookId, string cardId)
    {
        try
        {
            string? clipPath = library.Core.CardClipPath(bookId, cardId, CardStyle.Neutral);
            var clipMeta = library.Core.CardClipResolved(bookId, cardId, CardStyle.Neutral);
            if (string.IsNullOrEmpty(clipPath) || !File.Exists(clipPath)) return null;
            float[] samples = library.Core.CardDecodeClip(clipPath, 24_000);
            if (samples.Length == 0) return null;
            byte[] wav = CastScriptWorker.WrapFloatMonoAsWav(samples, 24_000);
            return (wav, clipMeta?.Text ?? "");
        }
        catch { return null; }
    }

    private static async Task<L3RenderOutcome> TryNativeL3RenderAsync(
        LibraryService library,
        string bookId,
        TheatreCompiledPayload compiled,
        CancellationToken ct)
    {
        switch (compiled.Engine)
        {
            case TheatreEngine.SeedAudio15:
            {
                string? key = GetSeedAudioKey(library);
                if (string.IsNullOrEmpty(key))
                    return L3RenderOutcome.Fallback("未配置 Seed Audio 1.5（fal.ai）密钥，已改用多音色精编完成");

                var bodyObj = new Dictionary<string, object>
                {
                    ["prompt"] = compiled.ScriptText,
                    ["output_format"] = "wav",
                    ["speed"] = 1.0,
                    ["volume"] = 1.0,
                    ["pitch"] = 0,
                };
                var audioUrls = new List<string>();
                foreach (var sp in compiled.SpeakerRefs.Take(6))
                {
                    if (ResolvedVoiceCardId(sp) is { } cardId &&
                        TryReadVoiceCardReference(library, bookId, cardId) is { } rf)
                    {
                        audioUrls.Add("data:audio/wav;base64," + Convert.ToBase64String(rf.Wav));
                    }
                }
                if (audioUrls.Count > 0)
                    bodyObj["audio_urls"] = audioUrls;

                try
                {
                    using var req = new HttpRequestMessage(HttpMethod.Post, "https://fal.run/bytedance/seed-audio-1.5/text-to-audio");
                    req.Headers.TryAddWithoutValidation("Authorization", $"Key {key}");
                    req.Content = new StringContent(JsonSerializer.Serialize(bodyObj), Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode)
                        return L3RenderOutcome.Fallback($"Seed Audio 返回 HTTP {(int)resp.StatusCode}，已自动改用多音色精编完成");

                    string json = await resp.Content.ReadAsStringAsync(ct);
                    using var doc = JsonDocument.Parse(json);
                    if (!doc.RootElement.TryGetProperty("audio", out var audioEl) ||
                        !audioEl.TryGetProperty("url", out var urlEl) ||
                        urlEl.GetString() is not { Length: > 0 } audioUrl)
                        return L3RenderOutcome.Fallback("Seed Audio 返回格式不完整，已改用多音色精编完成");

                    using var audioResp = await Http.GetAsync(audioUrl, ct);
                    if (!audioResp.IsSuccessStatusCode)
                        return L3RenderOutcome.Fallback($"Seed Audio 音频拉取失败（HTTP {(int)audioResp.StatusCode}），已改用多音色精编完成");
                    byte[] rawAudio = await audioResp.Content.ReadAsByteArrayAsync(ct);
                    if (rawAudio.Length <= 1000 || !IsRiffWav(rawAudio))
                        return L3RenderOutcome.Fallback("Seed Audio 音频格式暂不支持解码，已改用多音色精编完成");

                    uint durMs = WavDurationMs(rawAudio);
                    if (durMs == 0) return L3RenderOutcome.Fallback(null);
                    var timings = DistributeTimingsProportionally(compiled.Lines, durMs);
                    return L3RenderOutcome.Ok(rawAudio, durMs, timings, TheatreEngine.SeedAudio15);
                }
                catch (OperationCanceledException) { throw; }
                catch
                {
                    return L3RenderOutcome.Fallback("Seed Audio 连接异常，已自动改用多音色精编完成");
                }
            }

            case TheatreEngine.Gemini38Multi:
            {
                string? key = GetGeminiTheatreKey(library);
                if (string.IsNullOrEmpty(key))
                    return L3RenderOutcome.Fallback("未配置 Gemini 密钥，已改用多音色精编完成");
                if (string.IsNullOrEmpty(compiled.JsonBody))
                    return L3RenderOutcome.Fallback(null);

                string model = library.CloudVoices.GetSavedModel(CloudTtsProvider.Gemini);
                if (string.IsNullOrWhiteSpace(model)) model = "gemini-3.8-flash-tts";
                string url = $"https://generativelanguage.googleapis.com/v1beta/models/{Uri.EscapeDataString(model)}:generateContent";
                try
                {
                    using var req = new HttpRequestMessage(HttpMethod.Post, url);
                    req.Headers.TryAddWithoutValidation("x-goog-api-key", key);
                    req.Content = new StringContent(compiled.JsonBody, Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode)
                        return L3RenderOutcome.Fallback($"Gemini 多角色返回 HTTP {(int)resp.StatusCode}，已自动改用多音色精编完成");

                    byte[] wav = CloudVoiceService.DecodeGeminiAudioResponse(await resp.Content.ReadAsStringAsync(ct));
                    if (wav.Length <= 44 || !IsRiffWav(wav))
                        return L3RenderOutcome.Fallback("Gemini 未返回音频数据，已改用多音色精编完成");

                    uint durMs = WavDurationMs(wav);
                    if (durMs == 0) return L3RenderOutcome.Fallback(null);
                    var timings = DistributeTimingsProportionally(compiled.Lines, durMs);
                    return L3RenderOutcome.Ok(wav, durMs, timings, TheatreEngine.Gemini38Multi);
                }
                catch (OperationCanceledException) { throw; }
                catch
                {
                    return L3RenderOutcome.Fallback("Gemini 多角色请求异常，已自动改用多音色精编完成");
                }
            }

            case TheatreEngine.ElevenDialogue:
            {
                string key = (library.CloudVoices.GetApiKey(CloudTtsProvider.ElevenLabs) ?? "").Trim();
                if (string.IsNullOrEmpty(key))
                    return L3RenderOutcome.Fallback("未配置 ElevenLabs 密钥，已改用多音色精编完成");
                if (!compiled.SpeakerRefs.All(sp => (sp.VoiceId ?? "").StartsWith("cloud.elevenlabs.", StringComparison.Ordinal)))
                    return L3RenderOutcome.Fallback("部分角色未指定 ElevenLabs 音色，已改用多音色精编完成");
                if (string.IsNullOrEmpty(compiled.JsonBody))
                    return L3RenderOutcome.Fallback(null);

                try
                {
                    using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.elevenlabs.io/v1/text-to-dialogue/with-timestamps?output_format=pcm_24000");
                    req.Headers.TryAddWithoutValidation("xi-api-key", key);
                    req.Content = new StringContent(compiled.JsonBody, Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode)
                        return L3RenderOutcome.Fallback($"ElevenLabs 对话返回 HTTP {(int)resp.StatusCode}，已自动改用多音色精编完成");

                    using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct));
                    if (!doc.RootElement.TryGetProperty("audio_base64", out var b64El) ||
                        b64El.GetString() is not { Length: > 0 } b64)
                        return L3RenderOutcome.Fallback("ElevenLabs 未返回有效音频，已改用多音色精编完成");

                    byte[] pcm = Convert.FromBase64String(b64);
                    if (pcm.Length <= 1000)
                        return L3RenderOutcome.Fallback("ElevenLabs 未返回有效音频，已改用多音色精编完成");

                    byte[] wav = CloudVoiceService.WrapPcm16MonoInWav(pcm, 24_000);
                    uint durMs = WavDurationMs(wav);
                    var spokenLines = compiled.Lines.Where(l => l.Kind != TheatreEventKind.Pause && !string.IsNullOrEmpty(l.Text)).ToArray();
                    var timings = new List<TheatreEventTiming>();

                    if (doc.RootElement.TryGetProperty("voice_segments", out var segsEl) && segsEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var seg in segsEl.EnumerateArray())
                        {
                            if (!seg.TryGetProperty("dialogue_input_index", out var idxEl) || !idxEl.TryGetInt32(out int inputIdx)) continue;
                            if (inputIdx < 0 || inputIdx >= spokenLines.Length) continue;
                            if (!seg.TryGetProperty("start_time_seconds", out var stEl) || !stEl.TryGetDouble(out double startSec)) continue;
                            if (!seg.TryGetProperty("end_time_seconds", out var enEl) || !enEl.TryGetDouble(out double endSec)) continue;

                            var line = spokenLines[inputIdx];
                            uint startMs = (uint)Math.Max(0, Math.Round(startSec * 1000.0));
                            uint endMs = (uint)Math.Max(startMs + 1, Math.Round(endSec * 1000.0));
                            timings.Add(new TheatreEventTiming(line.EventIndex, line.SourceSentence, startMs, endMs));
                        }
                    }

                    var finalTimings = timings.Count > 0 ? timings.ToArray() : DistributeTimingsProportionally(compiled.Lines, durMs);
                    return L3RenderOutcome.Ok(wav, durMs, finalTimings, TheatreEngine.ElevenDialogue);
                }
                catch (OperationCanceledException) { throw; }
                catch
                {
                    return L3RenderOutcome.Fallback("ElevenLabs 请求异常，已自动改用多音色精编完成");
                }
            }

            case TheatreEngine.FishDrama3:
            {
                string key = (library.CloudVoices.GetApiKey(CloudTtsProvider.Fish) ?? "").Trim();
                if (string.IsNullOrEmpty(key))
                    return L3RenderOutcome.Fallback("未配置 Fish Audio 密钥，已改用多音色精编完成");
                if (string.IsNullOrEmpty(compiled.ScriptText))
                    return L3RenderOutcome.Fallback(null);

                var bodyObj = new Dictionary<string, object>
                {
                    ["text"] = compiled.ScriptText,
                    ["format"] = "wav",
                    ["sample_rate"] = 24000,
                };
                var fishIds = compiled.SpeakerRefs
                    .Select(sp => (sp.VoiceId ?? "").StartsWith("cloud.fish.", StringComparison.Ordinal) ? sp.VoiceId!["cloud.fish.".Length..] : "")
                    .Where(id => !string.IsNullOrEmpty(id))
                    .ToArray();
                if (fishIds.Length == compiled.SpeakerRefs.Length && fishIds.Length > 0)
                {
                    bodyObj["reference_id"] = fishIds;
                }
                else
                {
                    var zeroShotRefs = new List<Dictionary<string, string>>();
                    foreach (var sp in compiled.SpeakerRefs)
                    {
                        if (ResolvedVoiceCardId(sp) is { } cardId &&
                            TryReadVoiceCardReference(library, bookId, cardId) is { } rf)
                        {
                            zeroShotRefs.Add(new Dictionary<string, string>
                            {
                                ["audio"] = Convert.ToBase64String(rf.Wav),
                                ["text"] = rf.Text,
                            });
                        }
                    }
                    if (zeroShotRefs.Count > 0)
                        bodyObj["references"] = zeroShotRefs;
                }

                try
                {
                    using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.fish.audio/v1/tts");
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
                    req.Headers.TryAddWithoutValidation("model", "drama-3");
                    req.Content = new StringContent(JsonSerializer.Serialize(bodyObj), Encoding.UTF8, "application/json");
                    using var resp = await Http.SendAsync(req, ct);
                    if (!resp.IsSuccessStatusCode)
                        return L3RenderOutcome.Fallback($"Fish 剧场返回 HTTP {(int)resp.StatusCode}，已自动改用多音色精编完成");

                    byte[] wav = await resp.Content.ReadAsByteArrayAsync(ct);
                    if (wav.Length <= 44 || !IsRiffWav(wav))
                        return L3RenderOutcome.Fallback("Fish 剧场未返回 WAV 音频，已改用多音色精编完成");

                    uint durMs = WavDurationMs(wav);
                    if (durMs == 0) return L3RenderOutcome.Fallback(null);
                    var timings = DistributeTimingsProportionally(compiled.Lines, durMs);
                    return L3RenderOutcome.Ok(wav, durMs, timings, TheatreEngine.FishDrama3);
                }
                catch (OperationCanceledException) { throw; }
                catch
                {
                    return L3RenderOutcome.Fallback("Fish 剧场请求异常，已自动改用多音色精编完成");
                }
            }

            default:
                return L3RenderOutcome.Fallback(null);
        }
    }

    // ── WAV Scene Playback & Live Prose Anchor Tracking ────────────────────────

    public void Play(LibraryService library, TheatreEpisode episode, uint sceneIndex = 0, string? bookTitle = null)
    {
        var scene = episode.Scenes.FirstOrDefault(s => s.SceneIndex == sceneIndex);
        if (scene is null) return;
        string? rel = PlayableRelPath(scene);
        if (string.IsNullOrEmpty(rel)) return;
        string path = SceneAudioPath(library, episode.BookId, episode.Section, rel);
        if (!File.Exists(path)) return;

        Stop();
        try { App.CurrentApp?.ClaimAudioPlayback(this, PauseIfPlaying); } catch { }

        lock (_playLock)
        {
            var mp = new MediaPlayer();
            mp.MediaEnded += OnMediaEnded;
            var src = MediaSource.CreateFromUri(new Uri(path));
            mp.PlaybackSession.PlaybackRate = PlaybackRate;
            mp.Source = src;
            mp.Play();

            _player = mp;
            _currentSource = src;
            _playbackLibrary = library;
            _playbackEpisode = episode;
            PlayingBookId = episode.BookId;
            if (!string.IsNullOrWhiteSpace(bookTitle)) PlayingBookTitle = bookTitle;
            PlayingSection = episode.Section;
            PlayingSceneIndex = sceneIndex;
            Duration = Math.Max(0.1, scene.DurationMs / 1000.0);
            CurrentTime = 0;
            IsPlaying = true;
            UpdateActiveEventLocked(scene, 0);
        }

        StartTickLoop();
        NotifySystemAudio(library, playing: true);
        PlaybackChanged?.Invoke();
    }

    public void TogglePlayPause(LibraryService library, TheatreEpisode episode, string? bookTitle = null)
    {
        bool sameEp = string.Equals(PlayingBookId, episode.BookId, StringComparison.Ordinal) && PlayingSection == episode.Section;
        if (sameEp)
        {
            MediaPlayer? mp;
            lock (_playLock) mp = _player;
            if (mp is not null)
            {
                if (IsPlaying)
                {
                    PauseIfPlaying();
                }
                else
                {
                    try { App.CurrentApp?.ClaimAudioPlayback(this, PauseIfPlaying); } catch { }
                    try
                    {
                        mp.PlaybackSession.PlaybackRate = PlaybackRate;
                        mp.Play();
                        IsPlaying = true;
                    }
                    catch { IsPlaying = false; }
                    if (IsPlaying) StartTickLoop();
                    NotifySystemAudio(library, playing: IsPlaying);
                    PlaybackChanged?.Invoke();
                }
                return;
            }
        }

        uint firstReady = episode.Scenes.FirstOrDefault(s => PlayableRelPath(s) is not null)?.SceneIndex ?? 0;
        Play(library, episode, firstReady, bookTitle);
    }

    public void PauseIfPlaying()
    {
        if (!IsPlaying) return;
        StopTickLoop();
        LibraryService? lib;
        lock (_playLock)
        {
            try { _player?.Pause(); } catch { }
            IsPlaying = false;
            lib = _playbackLibrary;
        }
        if (lib is not null) NotifySystemAudio(lib, playing: false);
        PlaybackChanged?.Invoke();
    }

    public void SeekToEvent(LibraryService library, TheatreEpisode episode, uint sceneIndex, TheatreEvent ev, string? bookTitle = null)
    {
        bool needMount;
        lock (_playLock)
        {
            needMount = !string.Equals(PlayingBookId, episode.BookId, StringComparison.Ordinal)
                || PlayingSection != episode.Section
                || PlayingSceneIndex != sceneIndex
                || _player is null;
        }
        if (needMount)
            Play(library, episode, sceneIndex, bookTitle);
        Seek(ev.StartMs / 1000.0);
    }

    public void Seek(double seconds)
    {
        lock (_playLock)
        {
            if (_player is null) return;
            double dur = Duration;
            try
            {
                double nat = _player.PlaybackSession.NaturalDuration.TotalSeconds;
                if (nat > 0.1 && !double.IsInfinity(nat) && !double.IsNaN(nat)) dur = nat;
            }
            catch { }

            double clamped = Math.Clamp(seconds, 0, Math.Max(0, dur));
            try { _player.PlaybackSession.Position = TimeSpan.FromSeconds(clamped); } catch { }
            CurrentTime = clamped;
            if (_playbackEpisode is { } ep && PlayingSceneIndex is uint idx)
            {
                var sc = ep.Scenes.FirstOrDefault(s => s.SceneIndex == idx);
                if (sc is not null) UpdateActiveEventLocked(sc, clamped);
            }
        }
        PlaybackChanged?.Invoke();
    }

    public void CyclePlaybackRate()
    {
        int idx = Array.FindIndex(SupportedRates, r => Math.Abs(r - PlaybackRate) < 0.01);
        if (idx < 0) idx = 1;
        SetPlaybackRate(SupportedRates[(idx + 1) % SupportedRates.Length]);
    }

    public void SetPlaybackRate(double rate)
    {
        PlaybackRate = Math.Clamp(rate, 0.5, 3.0);
        lock (_playLock)
        {
            try
            {
                if (_player is not null)
                    _player.PlaybackSession.PlaybackRate = PlaybackRate;
            }
            catch { }
        }
        PlaybackChanged?.Invoke();
    }

    public void Stop()
    {
        StopTickLoop();
        LibraryService? lib;
        lock (_playLock)
        {
            if (_player is not null)
            {
                _player.MediaEnded -= OnMediaEnded;
                try { _player.Pause(); } catch { }
                try { _player.Source = null; } catch { }
                try { _player.Dispose(); } catch { }
                _player = null;
            }
            try { _currentSource?.Dispose(); } catch { }
            _currentSource = null;
            lib = _playbackLibrary;
            IsPlaying = false;
            CurrentTime = 0;
            Duration = 0;
            PlayingSceneIndex = null;
            ActiveEventIndex = null;
            ActiveSourceSentence = null;
            ActiveSubtitle = "";
        }
        if (lib is not null)
        {
            try { lib.SystemIntegration.ClearAudioSource(this); } catch { }
        }
        try { App.CurrentApp?.ReleaseAudioClaim(this); } catch { }
        PlaybackChanged?.Invoke();
    }

    private void NotifySystemAudio(LibraryService library, bool playing)
    {
        try
        {
            string title = string.IsNullOrEmpty(PlayingBookTitle) ? L10n.T("声剧") : $"{PlayingBookTitle} · {L10n.T("声剧")}";
            library.SystemIntegration.SetAudioPlaying(this, playing, title, () =>
            {
                if (IsPlaying) PauseIfPlaying();
                else if (_playbackLibrary is { } l && _playbackEpisode is { } ep) TogglePlayPause(l, ep, PlayingBookTitle);
            });
        }
        catch { }
    }

    private void OnMediaEnded(MediaPlayer sender, object args)
    {
        LibraryService? lib;
        TheatreEpisode? ep;
        uint? curIdx;
        lock (_playLock)
        {
            if (!ReferenceEquals(sender, _player)) return;
            lib = _playbackLibrary;
            ep = _playbackEpisode;
            curIdx = PlayingSceneIndex;
        }
        if (lib is not null && ep is not null && curIdx is uint idx)
        {
            var next = ep.Scenes.FirstOrDefault(s => s.SceneIndex > idx && PlayableRelPath(s) is not null);
            if (next is not null)
            {
                Play(lib, ep, next.SceneIndex, PlayingBookTitle);
                return;
            }
        }
        StopTickLoop();
        IsPlaying = false;
        if (lib is not null) NotifySystemAudio(lib, playing: false);
        PlaybackChanged?.Invoke();
    }

    private void StartTickLoop()
    {
        StopTickLoop();
        var cts = new CancellationTokenSource();
        _tickCts = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                while (!ct.IsCancellationRequested)
                {
                    await Task.Delay(140, ct);
                    bool changed = false;
                    lock (_playLock)
                    {
                        if (_player is null || !IsPlaying) return;
                        try
                        {
                            double pos = _player.PlaybackSession.Position.TotalSeconds;
                            double dur = _player.PlaybackSession.NaturalDuration.TotalSeconds;
                            if (!double.IsNaN(pos) && !double.IsInfinity(pos))
                            {
                                CurrentTime = Math.Max(0, pos);
                                changed = true;
                            }
                            if (dur > 0.1 && !double.IsNaN(dur) && !double.IsInfinity(dur))
                                Duration = dur;
                        }
                        catch { }

                        if (_playbackEpisode is { } ep && PlayingSceneIndex is uint idx)
                        {
                            var sc = ep.Scenes.FirstOrDefault(s => s.SceneIndex == idx);
                            if (sc is not null) UpdateActiveEventLocked(sc, CurrentTime);
                        }
                    }
                    if (changed) PlaybackChanged?.Invoke();
                }
            }
            catch (OperationCanceledException) { }
        }, ct);
    }

    private void StopTickLoop()
    {
        var prev = Interlocked.Exchange(ref _tickCts, null);
        if (prev is not null)
        {
            try { prev.Cancel(); } catch { }
            try { prev.Dispose(); } catch { }
        }
    }

    private void UpdateActiveEventLocked(TheatreScene scene, double timeSec)
    {
        uint ms = (uint)Math.Max(0, timeSec * 1000.0);
        var ev = scene.Events.FirstOrDefault(e => e.EndMs > e.StartMs && ms >= e.StartMs && ms <= e.EndMs)
            ?? scene.Events.LastOrDefault(e => e.StartMs <= ms && !string.IsNullOrEmpty(e.Text))
            ?? scene.Events.FirstOrDefault(e => !string.IsNullOrEmpty(e.Text));
        if (ev is not null)
        {
            ActiveEventIndex = ev.EventIndex;
            ActiveSourceSentence = (int)ev.SourceSentence;
            ActiveSubtitle = ev.Text;
        }
        else
        {
            ActiveSourceSentence = (int)scene.FirstSentence;
        }
    }

    // ── M4B Single-Chapter & Multi-Chapter Export ──────────────────────────────

    public async Task ExportM4bAsync(
        LibraryService library,
        string bookId,
        uint section,
        string destinationPath,
        CancellationToken ct = default)
    {
        var episode = library.Core.TheatreEpisode(bookId, section);
        if (episode is null || episode.Scenes.Length == 0)
            throw new UserFacingException("尚未生成本章声剧");

        var paths = new List<string>();
        foreach (var sc in episode.Scenes)
        {
            if (string.IsNullOrWhiteSpace(sc.AudioRelPath)) continue;
            string p = SceneAudioPath(library, bookId, section, sc.AudioRelPath);
            if (File.Exists(p)) paths.Add(p);
        }
        if (paths.Count == 0)
            throw new UserFacingException("没有可导出的场景音频");

        await StitchWavsToM4bAsync(paths, destinationPath, ct);
        library.Core.TheatreStampM4b(bookId, section, destinationPath);
    }

    public async Task ExportBookM4bAsync(
        LibraryService library,
        string bookId,
        IReadOnlyList<uint> sections,
        string destinationPath,
        CancellationToken ct = default)
    {
        var paths = new List<string>();
        var included = new List<uint>();
        foreach (uint sec in sections)
        {
            TheatreEpisode? ep = null;
            try { ep = library.Core.TheatreEpisode(bookId, sec); } catch { }
            if (ep is null || ep.Scenes.Length == 0) continue;

            bool addedAny = false;
            foreach (var sc in ep.Scenes)
            {
                if (string.IsNullOrWhiteSpace(sc.AudioRelPath)) continue;
                string p = SceneAudioPath(library, bookId, sec, sc.AudioRelPath);
                if (File.Exists(p))
                {
                    paths.Add(p);
                    addedAny = true;
                }
            }
            if (addedAny) included.Add(sec);
        }
        if (paths.Count == 0 || included.Count == 0)
            throw new UserFacingException("没有可导出的章节音频");

        await StitchWavsToM4bAsync(paths, destinationPath, ct);
        library.Core.TheatreStampBookM4b(bookId, included.ToArray(), destinationPath);
    }

    private static async Task StitchWavsToM4bAsync(
        IReadOnlyList<string> wavPaths,
        string destinationPath,
        CancellationToken ct)
    {
        const int targetRate = 24_000;
        var stitched = new List<float>();
        foreach (string path in wavPaths)
        {
            ct.ThrowIfCancellationRequested();
            byte[] raw = await File.ReadAllBytesAsync(path, ct);
            var (samples, rate) = CastScriptWorker.DecodeWavToMonoFloat(raw);
            if (samples.Length == 0 || rate <= 0) continue;
            float[] aligned = rate == targetRate ? samples : CastScriptWorker.ResampleLinear(samples, rate, targetRate);
            stitched.AddRange(aligned);
        }
        if (stitched.Count == 0)
            throw new UserFacingException("没有可导出的场景音频");

        string tmpDir = Path.Combine(Path.GetTempPath(), "yuyue-theatre-export");
        Directory.CreateDirectory(tmpDir);
        string id = Guid.NewGuid().ToString("N");
        string tmpWav = Path.Combine(tmpDir, $"{id}.wav");
        string tmpM4a = Path.Combine(tmpDir, $"{id}.m4a");
        try
        {
            byte[] wavBytes = CastScriptWorker.WrapFloatMonoAsWav(stitched.ToArray(), targetRate);
            await File.WriteAllBytesAsync(tmpWav, wavBytes, ct);

            var srcFile = await StorageFile.GetFileFromPathAsync(tmpWav);
            var folder = await StorageFolder.GetFolderFromPathAsync(tmpDir);
            var dstFile = await folder.CreateFileAsync($"{id}.m4a", CreationCollisionOption.ReplaceExisting);

            var profile = MediaEncodingProfile.CreateM4a(AudioEncodingQuality.Medium);
            var transcoder = new MediaTranscoder();
            var prep = await transcoder.PrepareFileTranscodeAsync(srcFile, dstFile, profile);
            if (!prep.CanTranscode)
                throw new UserFacingException("无法初始化 M4B 导出器");
            await prep.TranscodeAsync().AsTask(ct);

            string? destDir = Path.GetDirectoryName(destinationPath);
            if (!string.IsNullOrEmpty(destDir)) Directory.CreateDirectory(destDir);
            File.Copy(tmpM4a, destinationPath, overwrite: true);
        }
        finally
        {
            try { File.Delete(tmpWav); } catch { }
            try { File.Delete(tmpM4a); } catch { }
        }
    }

    // ── Utilities ──────────────────────────────────────────────────────────────

    private void RefreshPlaybackEpisodeIfActive(string bookId, uint section, TheatreEpisode ep)
    {
        lock (_playLock)
        {
            if (string.Equals(PlayingBookId, bookId, StringComparison.Ordinal) && PlayingSection == section)
                _playbackEpisode = ep;
        }
    }

    private void CancelTask(string key)
    {
        if (_tasks.TryRemove(key, out var cts))
        {
            try { cts.Cancel(); } catch { }
            try { cts.Dispose(); } catch { }
        }
    }

    private void CancelBatch(string bookId)
    {
        if (_batchTasks.TryRemove(bookId, out var cts))
        {
            try { cts.Cancel(); } catch { }
            try { cts.Dispose(); } catch { }
        }
        _batchByBook.TryRemove(bookId, out _);
    }

    private static async Task WriteBytesAtomicAsync(string path, byte[] data, CancellationToken ct)
    {
        string tmp = path + ".tmp";
        await File.WriteAllBytesAsync(tmp, data, ct);
        File.Move(tmp, path, overwrite: true);
    }

    private static bool IsRiffWav(byte[] data) =>
        data.Length > 44 && data[0] == 'R' && data[1] == 'I' && data[2] == 'F' && data[3] == 'F';

    public static uint WavDurationMs(byte[] wav)
    {
        if (wav.Length <= 44) return 0;
        uint sampleRate = BitConverter.ToUInt32(wav, 24);
        ushort channels = BitConverter.ToUInt16(wav, 22);
        ushort bits = BitConverter.ToUInt16(wav, 34);
        long bps = Math.Max(1L, sampleRate * Math.Max(1, (int)channels) * Math.Max(1, bits / 8));
        long dataBytes = Math.Max(0L, wav.Length - 44);
        return (uint)((dataBytes * 1000L) / bps);
    }

    private static TheatreEventTiming[] DistributeTimingsProportionally(
        TheatreCompiledLine[] lines,
        uint totalDurationMs)
    {
        if (lines.Length == 0 || totalDurationMs == 0) return [];
        int[] weights = lines.Select(l => Math.Max(1, (l.Text ?? "").Length)).ToArray();
        double totalWeight = weights.Sum();
        double cursor = 0;
        var outArr = new TheatreEventTiming[lines.Length];
        for (int i = 0; i < lines.Length; i++)
        {
            double span = (weights[i] / totalWeight) * totalDurationMs;
            uint start = (uint)Math.Round(cursor);
            cursor += span;
            uint end = (uint)Math.Min(totalDurationMs, Math.Round(cursor));
            outArr[i] = new TheatreEventTiming(lines[i].EventIndex, lines[i].SourceSentence, start, Math.Max(start + 1, end));
        }
        return outArr;
    }

    public void Dispose()
    {
        Stop();
    }
}
