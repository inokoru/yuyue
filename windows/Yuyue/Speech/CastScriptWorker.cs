using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using Yuyue.Core;
using TimeSpan = System.TimeSpan;

namespace Yuyue.Speech;

/// <summary>
/// Clean-slate whole-chapter streaming speaker attribution worker, universal native voice slot
/// catalog, multi-voice sentence renderer with full <see cref="CloudVoiceActing"/> pass-through,
/// 1 ms Rust DSP loudness &amp; inner-thought polish, and 3-sentence lookahead prefetcher.
/// </summary>
public static class CastScriptWorker
{
    public const int OutputRate = 24_000;

    public sealed record WorkerState(
        bool Running,
        uint Section,
        uint DoneChunks,
        uint TotalChunks,
        string? ErrorMessage,
        uint AppliedQuotes = 0,
        uint TotalQuotes = 0);

    public static event Action<string>? Updated;

    private static readonly ConcurrentDictionary<string, CancellationTokenSource> ActiveTasks = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, WorkerState> States = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, CancellationTokenSource> PrefetchTasks = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, byte> CheckingBooks = new(StringComparer.Ordinal);
    private static readonly ConcurrentDictionary<string, byte> FailedSections = new(StringComparer.Ordinal);
    private static volatile bool _authBlocked;

    public static WorkerState GetState(string bookId) =>
        States.TryGetValue(bookId, out var st) ? st : new WorkerState(false, 0, 0, 0, null);

    public static bool IsRunning(string bookId) => GetState(bookId).Running;

    public static void NotifyUpdated(string bookId) => Updated?.Invoke(bookId);

    /// <summary>Pure gating predicate shared by auto-attribution and unit tests.</summary>
    public static bool ShouldAutoAttribute(bool hasDialogue, uint doneChunks, uint totalChunks, bool alreadyFailed, bool authBlocked) =>
        hasDialogue && totalChunks > 0 && doneChunks < totalChunks && !alreadyFailed && !authBlocked;

    private static string SectionKey(string bookId, uint section) => $"{bookId}::{section}";

    public static void ResetCooldown(string? bookId = null)
    {
        _authBlocked = false;
        if (string.IsNullOrEmpty(bookId))
        {
            FailedSections.Clear();
            return;
        }
        string prefix = $"{bookId}::";
        foreach (string key in FailedSections.Keys)
        {
            if (key.StartsWith(prefix, StringComparison.Ordinal))
                FailedSections.TryRemove(key, out _);
        }
    }

    // ── Shared Voice Helpers ──────────────────────────────────────────────────────

    public static string? NormalizeVoiceId(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        string s = raw.Trim();
        return s.StartsWith("card:", StringComparison.Ordinal) ? s[5..] : s;
    }

    public static VoiceCard? DefaultNarratorCard(LibraryService library, string language)
    {
        _ = library;
        _ = language;
        return null;
    }

    // ── Whole-Chapter Streaming Cloud LLM Attribution ────────────────────────────

    public static void Cancel(string bookId)
    {
        if (ActiveTasks.TryRemove(bookId, out var cts))
        {
            try { cts.Cancel(); } catch { }
            try { cts.Dispose(); } catch { }
        }
        States.TryRemove(bookId, out _);
        Updated?.Invoke(bookId);
    }

    public static void EnsureAttributed(
        LibraryService library,
        string bookId,
        uint section,
        bool prefetchNext = true,
        bool userInitiated = false)
    {
        if (userInitiated) ResetCooldown(bookId);
        if (!library.Companion.IsConfigured || _authBlocked) return;
        if (ActiveTasks.ContainsKey(bookId) || !CheckingBooks.TryAdd(bookId, 0)) return;

        _ = Task.Run(() =>
        {
            try
            {
                CastSectionStatus? cur = null;
                try { cur = library.Core.CastSectionStatus(bookId, section); } catch { }
                if (ActiveTasks.ContainsKey(bookId) || _authBlocked) return;

                if (cur is not null && ShouldAutoAttribute(
                        cur.HasDialogue,
                        cur.DoneChunks,
                        cur.TotalChunks,
                        FailedSections.ContainsKey(SectionKey(bookId, section)),
                        _authBlocked))
                {
                    AttributeSection(library, bookId, section, prefetchNext: prefetchNext, userInitiated: userInitiated, silent: false);
                    return;
                }

                if (prefetchNext && FindNextTextSection(library, bookId, section) is uint nextSec)
                {
                    CastSectionStatus? nextSt = null;
                    try { nextSt = library.Core.CastSectionStatus(bookId, nextSec); } catch { }
                    if (nextSt is not null && ShouldAutoAttribute(
                            nextSt.HasDialogue,
                            nextSt.DoneChunks,
                            nextSt.TotalChunks,
                            FailedSections.ContainsKey(SectionKey(bookId, nextSec)),
                            _authBlocked))
                    {
                        AttributeSection(library, bookId, nextSec, prefetchNext: false, userInitiated: false, silent: true);
                    }
                }
            }
            finally
            {
                CheckingBooks.TryRemove(bookId, out _);
            }
        });
    }

    public static void AttributeSection(
        LibraryService library,
        string bookId,
        uint section,
        bool prefetchNext = true,
        bool userInitiated = true,
        bool silent = false)
    {
        if (userInitiated) ResetCooldown(bookId);
        Cancel(bookId);
        if (!library.Companion.IsConfigured)
        {
            if (!silent)
            {
                States[bookId] = new WorkerState(false, section, 0, 0, "尚未配置大模型，请在「设置 · 书伴」中添加服务商；当前仍可用双声模式");
                Updated?.Invoke(bookId);
            }
            return;
        }

        var cts = new CancellationTokenSource();
        ActiveTasks[bookId] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                bool ok = await RunAttributionAsync(library, bookId, section, silent, ct);
                if (ok && prefetchNext && !ct.IsCancellationRequested && !_authBlocked
                    && FindNextTextSection(library, bookId, section) is uint nextSec
                    && !FailedSections.ContainsKey(SectionKey(bookId, nextSec)))
                {
                    _ = await RunAttributionAsync(library, bookId, nextSec, silent: true, ct);
                }
            }
            finally
            {
                if (ActiveTasks.TryGetValue(bookId, out var cur) && ReferenceEquals(cur, cts))
                    ActiveTasks.TryRemove(bookId, out _);
                try { cts.Dispose(); } catch { }
                Updated?.Invoke(bookId);
            }
        }, ct);
    }

    private static uint? FindNextTextSection(LibraryService library, string bookId, uint afterSection)
    {
        try
        {
            var detail = library.Core.Book(bookId);
            for (int i = (int)afterSection + 1; i < detail.Sections.Length; i++)
            {
                var s = detail.Sections[i];
                if (s.Linear && s.Kind == SectionKind.Text)
                    return (uint)i;
            }
        }
        catch { }
        return null;
    }

    private static async Task<bool> RunAttributionAsync(
        LibraryService library,
        string bookId,
        uint section,
        bool silent,
        CancellationToken ct)
    {
        string key = SectionKey(bookId, section);
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var prompt = library.Core.CastNextChunkPrompt(bookId, section);
                if (prompt is null) break;

                uint chunkIndex = prompt.ChunkIndex;
                uint totalChunks = Math.Max(1u, prompt.TotalChunks);
                if (!silent)
                {
                    States[bookId] = new WorkerState(true, section, chunkIndex, totalChunks, null, 0, 0);
                    Updated?.Invoke(bookId);
                }

                var flusher = new CastStreamFlusher(library.Core, bookId, section, chunkIndex, res =>
                {
                    if (!silent)
                    {
                        States[bookId] = new WorkerState(
                            true,
                            section,
                            chunkIndex,
                            totalChunks,
                            null,
                            res.AppliedQuotes,
                            res.TotalQuotes);
                    }
                    Updated?.Invoke(bookId);
                });

                string reply = await CallLlmWithRetryAsync(library, prompt, flusher.Offer, ct);
                await flusher.DrainAsync();
                ct.ThrowIfCancellationRequested();

                library.Core.CastApplyChunkLines(bookId, section, chunkIndex, reply, true);
                FailedSections.TryRemove(key, out _);
                _authBlocked = false;
                Updated?.Invoke(bookId);
            }
            FailedSections.TryRemove(key, out _);
            if (!silent) States.TryRemove(bookId, out _);
            return true;
        }
        catch (OperationCanceledException)
        {
            if (!silent) States.TryRemove(bookId, out _);
            return false;
        }
        catch (Exception ex)
        {
            if (CompanionClient.IsFatalModelError(ex))
                _authBlocked = true;
            else
                FailedSections[key] = 0;
            if (!silent)
                States[bookId] = new WorkerState(false, section, 0, 0, UserErrorFormatter.Format(ex, "台词识别中断，可重试或使用双声模式"));
            return false;
        }
    }

    private static async Task<string> CallLlmWithRetryAsync(
        LibraryService library,
        CastChunkPrompt prompt,
        Action<string>? onStreamRaw,
        CancellationToken ct)
    {
        Exception? last = null;
        int waitMs = 2_000;
        int maxTokens = Math.Max(1_200, (int)prompt.MaxOutputTokens);
        for (int attempt = 0; attempt < 3; attempt++)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                return await library.Companion.ChatAsync(
                    prompt.UserPrompt,
                    prompt.SystemPrompt,
                    maxTokens: maxTokens,
                    fast: true,
                    cachePrefixLen: (int)prompt.CachePrefixLen,
                    source: UsageSource.Drama,
                    ct: ct,
                    onStreamRaw: onStreamRaw);
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                throw;
            }
            catch (Exception ex) when (attempt < 2 && !CompanionClient.IsFatalModelError(ex))
            {
                last = ex;
                await Task.Delay(waitMs, ct);
                waitMs *= 2;
            }
        }
        throw last ?? new InvalidOperationException("大模型请求失败");
    }

    /// <summary>
    /// Serializes incremental SSE line flushes during 1-Pass attribution so characters and bubbles
    /// stream into the UI immediately on the first complete line and every ~320 ms thereafter
    /// without partial-line corruption or concurrent SQLite writes.
    /// </summary>
    private sealed class CastStreamFlusher
    {
        private readonly YuyueCore _core;
        private readonly string _bookId;
        private readonly uint _section;
        private readonly uint _chunkIndex;
        private readonly Action<CastApplyResult> _onApplied;
        private readonly object _gate = new();
        private readonly Stopwatch _clock = Stopwatch.StartNew();

        private string? _pendingPrefix;
        private int _lastFlushedBytes;
        private long _lastFlushMs = -1000;
        private Task? _drainTask;

        public CastStreamFlusher(
            YuyueCore core,
            string bookId,
            uint section,
            uint chunkIndex,
            Action<CastApplyResult> onApplied)
        {
            _core = core;
            _bookId = bookId;
            _section = section;
            _chunkIndex = chunkIndex;
            _onApplied = onApplied;
        }

        public void Offer(string cumulative)
        {
            if (string.IsNullOrEmpty(cumulative)) return;
            int nl = cumulative.LastIndexOf('\n');
            if (nl < 0) return;
            string prefix = cumulative[..(nl + 1)];
            int byteCount = Encoding.UTF8.GetByteCount(prefix);
            lock (_gate)
            {
                if (byteCount <= _lastFlushedBytes) return;
                _pendingPrefix = prefix;
                _drainTask ??= Task.Run(DrainLoopAsync);
            }
        }

        private async Task DrainLoopAsync()
        {
            while (true)
            {
                string? next;
                bool hadPriorFlush;
                long elapsedMs;
                lock (_gate)
                {
                    next = _pendingPrefix;
                    _pendingPrefix = null;
                    if (next is null)
                    {
                        _drainTask = null;
                        return;
                    }
                    hadPriorFlush = _lastFlushedBytes > 0;
                    elapsedMs = _clock.ElapsedMilliseconds - _lastFlushMs;
                }

                if (hadPriorFlush && elapsedMs < 320)
                {
                    int wait = (int)(320 - elapsedMs);
                    if (wait > 0)
                        await Task.Delay(wait);
                    lock (_gate)
                    {
                        if (_pendingPrefix is not null)
                        {
                            next = _pendingPrefix;
                            _pendingPrefix = null;
                        }
                    }
                }

                Apply(next);
            }
        }

        private void Apply(string prefix)
        {
            int bytes = Encoding.UTF8.GetByteCount(prefix);
            lock (_gate)
            {
                if (bytes <= _lastFlushedBytes) return;
                _lastFlushedBytes = bytes;
                _lastFlushMs = _clock.ElapsedMilliseconds;
            }
            try
            {
                var res = _core.CastApplyChunkLines(_bookId, _section, _chunkIndex, prefix, false);
                _onApplied(res);
            }
            catch { }
        }

        public async Task DrainAsync()
        {
            Task? active;
            lock (_gate)
            {
                _pendingPrefix = null;
                active = _drainTask;
            }
            if (active is not null)
            {
                try { await active; } catch { }
            }
        }
    }

    // ── Universal Native Voice Slot Catalog ──────────────────────────────────────

    public static readonly CastVoiceSlot[] DefaultEdgeZhSlots =
    [
        new("cloud.edge.zh-CN-YunxiNeural", CharacterGender.M, CharacterAge.Young),
        new("cloud.edge.zh-CN-YunjianNeural", CharacterGender.M, CharacterAge.Middle),
        new("cloud.edge.zh-CN-YunyangNeural", CharacterGender.M, CharacterAge.Middle),
        new("cloud.edge.zh-CN-YunxiaNeural", CharacterGender.M, CharacterAge.Teen),
        new("cloud.edge.zh-CN-XiaoxiaoNeural", CharacterGender.F, CharacterAge.Young),
        new("cloud.edge.zh-CN-XiaoyiNeural", CharacterGender.F, CharacterAge.Teen),
        new("cloud.edge.zh-CN-liaoning-XiaobeiNeural", CharacterGender.F, CharacterAge.Middle),
        new("cloud.edge.zh-CN-shaanxi-XiaoniNeural", CharacterGender.F, CharacterAge.Young),
    ];

    public static readonly CastVoiceSlot[] DefaultEdgeEnSlots =
    [
        new("cloud.edge.en-US-AndrewNeural", CharacterGender.M, CharacterAge.Young),
        new("cloud.edge.en-US-BrianNeural", CharacterGender.M, CharacterAge.Middle),
        new("cloud.edge.en-US-ChristopherNeural", CharacterGender.M, CharacterAge.Old),
        new("cloud.edge.en-US-AriaNeural", CharacterGender.F, CharacterAge.Young),
        new("cloud.edge.en-US-JennyNeural", CharacterGender.F, CharacterAge.Young),
        new("cloud.edge.en-US-EmmaNeural", CharacterGender.F, CharacterAge.Middle),
    ];

    public static CastVoiceSlot[] BuildVoiceSlots(LibraryService library, string language, string preset)
    {
        var list = new List<CastVoiceSlot>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        void AddUnique(CastVoiceSlot slot)
        {
            if (seen.Add(slot.Id)) list.Add(slot);
        }

        bool isEn = language.StartsWith("en", StringComparison.OrdinalIgnoreCase);
        string langPrefix = isEn ? "en" : "zh";

        // 1. Configured Cloud voices (prioritize L2 acting-capable engines first when preset == "cloud_director").
        var providers = Enum.GetValues<CloudTtsProvider>().AsEnumerable();
        if (string.Equals(preset, "cloud_director", StringComparison.OrdinalIgnoreCase))
            providers = providers.OrderBy(DirectorRank);

        foreach (CloudTtsProvider prov in providers)
        {
            if (!library.CloudVoices.IsConfigured(prov)) continue;
            foreach (var v in library.CloudVoices.GetVoices(prov))
            {
                if (!string.IsNullOrEmpty(v.Language) && !v.Language.StartsWith(langPrefix, StringComparison.OrdinalIgnoreCase))
                    continue;
                var g = ParseGender(v.Gender);
                if (g != CharacterGender.Unknown)
                    AddUnique(new CastVoiceSlot(v.FullId, g, ParseAge(v.Age)));
            }
        }

        // 2. Offline Mili & Kokoro speakers (structured gender directly from Core catalog).
        if (library.Mili.IsReadyToSpeak && MiliVoiceModel.SupportsLanguage(language))
        {
            foreach (var sp in library.Mili.GetSpeakers(language))
                AddUnique(new CastVoiceSlot(sp.Id, sp.Gender, CharacterAge.Young));
        }
        if (library.Kokoro.IsInstalled && CardVoiceEngine.SpeaksLanguage(language))
        {
            foreach (var sp in library.Kokoro.GetSpeakers(language))
                AddUnique(new CastVoiceSlot(sp.Id, sp.Gender, CharacterAge.Young));
        }

        // 3. Playable cloud-backed cloned VoiceCards (ElevenLabs or Fish Audio zero-shot).
        bool hasEleven = library.CloudVoices.IsConfigured(CloudTtsProvider.ElevenLabs);
        bool hasFish = library.CloudVoices.IsConfigured(CloudTtsProvider.Fish);
        if (hasEleven || hasFish)
        {
            foreach (var card in library.LiveVoice.GetClonedCards())
            {
                bool linkedEleven = hasEleven &&
                    library.Prefs.ClonedElevenLabsVoiceIds.TryGetValue(card.Id, out var elId) &&
                    !string.IsNullOrEmpty(elId);
                if (linkedEleven || hasFish)
                    AddUnique(new CastVoiceSlot(card.Id, card.Gender, card.Age));
            }
        }

        // 4. Curated Edge Free Troupe fallback when requested or pool is empty.
        if (string.Equals(preset, "edge_free", StringComparison.OrdinalIgnoreCase) || list.Count == 0)
        {
            foreach (var slot in isEn ? DefaultEdgeEnSlots : DefaultEdgeZhSlots)
                AddUnique(slot);
        }

        return list.ToArray();
    }

    private static int DirectorRank(CloudTtsProvider p) => p switch
    {
        CloudTtsProvider.Xiaomi => 0,
        CloudTtsProvider.Moss => 1,
        CloudTtsProvider.Gemini => 2,
        CloudTtsProvider.MiniMax => 3,
        CloudTtsProvider.Fish => 4,
        CloudTtsProvider.Volcengine => 5,
        CloudTtsProvider.DashScope => 6,
        CloudTtsProvider.ElevenLabs => 7,
        CloudTtsProvider.OpenAi => 8,
        CloudTtsProvider.Azure => 9,
        CloudTtsProvider.VoiceStudio or CloudTtsProvider.Voicebox or CloudTtsProvider.MlxAudio or CloudTtsProvider.Speaches or CloudTtsProvider.Local => 10,
        CloudTtsProvider.SiliconFlow or CloudTtsProvider.Deepgram => 11,
        _ => 12,
    };

    private static CharacterGender ParseGender(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "m" or "male" => CharacterGender.M,
        "f" or "female" => CharacterGender.F,
        _ => CharacterGender.Unknown,
    };

    private static CharacterAge ParseAge(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "child" => CharacterAge.Child,
        "teen" => CharacterAge.Teen,
        "young" => CharacterAge.Young,
        "middle" or "middle_aged" => CharacterAge.Middle,
        "old" or "elder" or "elderly" => CharacterAge.Old,
        _ => CharacterAge.Young,
    };

    // ── Multi-Voice Sentence Rendering + 3-Sentence Lookahead Prefetch ────────────

    /// <summary>
    /// Renders one sentence using native multi-voice casting + full <see cref="CloudVoiceActing"/>
    /// pass-through + 1 ms Rust DSP loudness &amp; inner-thought EQ polish.
    /// Returns <c>(Handled: false, ...)</c> when multi-voice is OFF so <see cref="AudioPlayer"/> uses regular reading.
    /// </summary>
    public static async Task<(bool Handled, byte[]? Wav, string? RoleName)> RenderSentenceWavAsync(
        AudioPlayer player,
        LibraryService library,
        string bookId,
        uint section,
        int sentence,
        string language,
        string defaultNarratorId,
        CancellationToken ct)
    {
        CastConfig cfg;
        try { cfg = library.Core.CastConfig(bookId); }
        catch { return (false, null, null); }

        if (!cfg.Enabled || cfg.Mode == CastMode.Off)
            return (false, null, null);
        if (cfg.Mode == CastMode.Troupe)
            EnsureAttributed(library, bookId, section, prefetchNext: true);

        var slots = BuildVoiceSlots(library, language, cfg.TroupePreset);
        CastPlaySegment[] plan;
        try { plan = library.Core.CastSectionPlan(bookId, section, slots, defaultNarratorId); }
        catch { return (false, null, null); }

        var segs = plan.Where(s => (int)s.Sentence == sentence).ToArray();
        if (segs.Length == 0)
            return (true, null, null); // Skipped speech tag (轻剧化) or empty segment.

        var stitched = new List<float>();
        string? primaryRole = null;

        foreach (var seg in segs)
        {
            ct.ThrowIfCancellationRequested();
            if (primaryRole is null && !string.IsNullOrEmpty(seg.RoleName))
                primaryRole = seg.RoleName;

            CloudVoiceActing? acting = CloudVoiceActing.FromSegment(seg);
            byte[]? baseWav = await player.SynthesizeVoiceWavAsync(seg.Text, seg.VoiceId, acting, ct);
            if (baseWav is null || baseWav.Length <= 44) continue;

            float[] samples = PolishSegmentToOutputRate(library.Core, baseWav, seg.PauseAfterMs, seg.UtteranceKind);
            if (samples.Length > 0)
                stitched.AddRange(samples);
        }

        if (stitched.Count == 0)
            return (true, null, primaryRole);

        return (true, WrapFloatMonoAsWav(stitched.ToArray(), OutputRate), primaryRole);
    }

    public static void PrefetchAhead(
        AudioPlayer player,
        LibraryService library,
        string bookId,
        uint section,
        int fromSentence,
        string language,
        string defaultNarratorId)
    {
        if (PrefetchTasks.TryRemove(bookId, out var prev))
        {
            try { prev.Cancel(); } catch { }
            try { prev.Dispose(); } catch { }
        }
        var cts = new CancellationTokenSource();
        PrefetchTasks[bookId] = cts;
        var ct = cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                var cfg = library.Core.CastConfig(bookId);
                if (!cfg.Enabled || cfg.Mode == CastMode.Off) return;
                var slots = BuildVoiceSlots(library, language, cfg.TroupePreset);
                var plan = library.Core.CastSectionPlan(bookId, section, slots, defaultNarratorId);
                int lo = fromSentence + 1;
                int hi = fromSentence + 3;
                foreach (var seg in plan)
                {
                    if (ct.IsCancellationRequested) return;
                    int idx = (int)seg.Sentence;
                    if (idx < lo || idx > hi) continue;
                    CloudVoiceActing? acting = CloudVoiceActing.FromSegment(seg);
                    _ = await player.SynthesizeVoiceWavAsync(seg.Text, seg.VoiceId, acting, ct);
                }
            }
            catch { }
        }, ct);
    }

    // ── 1 ms Rust DSP Polish & PCM/WAV Helpers ───────────────────────────────────

    private static float[] PolishSegmentToOutputRate(YuyueCore core, byte[] wav, uint pauseAfterMs, UtteranceKind utteranceKind)
    {
        var (samples, rate) = DecodeWavToMonoFloat(wav);
        if (samples.Length == 0 || rate <= 0) return [];
        float[] polished = samples;
        int outRate = rate;
        try
        {
            var res = core.CastPolishPcm(samples, (uint)rate, pauseAfterMs, utteranceKind);
            if (res.Samples.Length > 0)
            {
                polished = res.Samples;
                outRate = (int)res.Rate;
            }
        }
        catch { }

        return outRate == OutputRate ? polished : ResampleLinear(polished, outRate, OutputRate);
    }

    public static (float[] Samples, int Rate) DecodeWavToMonoFloat(byte[] wav)
    {
        if (wav.Length < 44) return ([], 0);
        int channels = BitConverter.ToUInt16(wav, 22);
        int sampleRate = BitConverter.ToInt32(wav, 24);
        int bitsPerSample = BitConverter.ToUInt16(wav, 34);
        int audioFormat = BitConverter.ToUInt16(wav, 20);
        if (channels <= 0 || sampleRate <= 0) return ([], 0);

        int offset = 12;
        int dataOffset = -1;
        int dataLen = 0;
        while (offset + 8 <= wav.Length)
        {
            bool isData = wav[offset] == 'd' && wav[offset + 1] == 'a' && wav[offset + 2] == 't' && wav[offset + 3] == 'a';
            int chunkSize = BitConverter.ToInt32(wav, offset + 4);
            if (isData)
            {
                dataOffset = offset + 8;
                dataLen = Math.Min(chunkSize, wav.Length - dataOffset);
                break;
            }
            if (chunkSize < 0) break;
            offset += 8 + chunkSize + (chunkSize & 1);
        }
        if (dataOffset < 0 || dataLen <= 0) return ([], 0);

        int bytesPerSample = Math.Max(1, bitsPerSample / 8);
        int frameBytes = bytesPerSample * channels;
        int frameCount = dataLen / frameBytes;
        var mono = new float[frameCount];

        if (audioFormat == 3 && bitsPerSample == 32)
        {
            for (int i = 0; i < frameCount; i++)
            {
                float sum = 0f;
                for (int c = 0; c < channels; c++)
                    sum += BitConverter.ToSingle(wav, dataOffset + i * frameBytes + c * 4);
                mono[i] = sum / channels;
            }
        }
        else if (bitsPerSample == 16)
        {
            for (int i = 0; i < frameCount; i++)
            {
                float sum = 0f;
                for (int c = 0; c < channels; c++)
                    sum += BitConverter.ToInt16(wav, dataOffset + i * frameBytes + c * 2) / 32768f;
                mono[i] = sum / channels;
            }
        }
        else
        {
            return ([], 0);
        }

        return (mono, sampleRate);
    }

    public static byte[] WrapFloatMonoAsWav(float[] mono, int sampleRate)
    {
        byte[] pcm = new byte[mono.Length * 2];
        for (int i = 0; i < mono.Length; i++)
        {
            short s = (short)Math.Clamp(Math.Round(mono[i] * 32767f), short.MinValue, short.MaxValue);
            pcm[i * 2] = (byte)(s & 0xFF);
            pcm[i * 2 + 1] = (byte)((s >> 8) & 0xFF);
        }
        return CloudVoiceService.WrapPcm16MonoInWav(pcm, sampleRate);
    }

    public static float[] ResampleLinear(float[] input, int fromRate, int toRate)
    {
        if (input.Length == 0 || fromRate == toRate || fromRate <= 0 || toRate <= 0) return input;
        double ratio = (double)fromRate / toRate;
        int outLen = Math.Max(1, (int)Math.Round(input.Length / ratio));
        var output = new float[outLen];
        int last = input.Length - 1;
        for (int i = 0; i < outLen; i++)
        {
            double pos = i * ratio;
            int k = (int)pos;
            float frac = (float)(pos - k);
            float a = input[Math.Min(k, last)];
            float b = input[Math.Min(k + 1, last)];
            output[i] = a + (b - a) * frac;
        }
        return output;
    }
}
