using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using Yuyue.Core;

namespace Yuyue.Speech;

public enum AudiobookWorkPhase
{
    Idle,
    DownloadingModel,
    DecodingAudio,
    RunningAlignment,
    Done,
    Failed,
}

public sealed record AudiobookWorkStatus(
    string RecordingId,
    AudiobookWorkPhase Phase,
    double Fraction,
    string Message,
    AudiobookProgress? Progress = null);

/// <summary>
/// 1:1 Windows implementation of <c>android/.../speech/AudiobookWork.kt</c> and <c>apple/Yuyue/Speech/AudiobookWork.swift</c>:
/// drives Rust core's <see cref="YuyueCore.AudiobookNextTask"/> / <see cref="YuyueCore.AudiobookSubmit"/> pipeline
/// (VAD -> MMS letter emissions -> forced sentence alignment) in the background on desktop Windows.
/// </summary>
public sealed class AudiobookWork : IDisposable
{
    private readonly YuyueCore _core;
    private readonly string _dataDir;
    private readonly Action? _onAlignStarted;
    private readonly LibraryService? _library;
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _running = new();
    private readonly ConcurrentDictionary<string, double> _focus = new();
    private readonly ConcurrentDictionary<string, AudiobookWorkStatus> _statuses = new();

    public event Action<AudiobookWorkStatus>? StatusChanged;

    /// <summary>
    /// Raised with the recording ID whenever its synced listening timeline is written or nudged,
    /// mirroring Apple <c>Audiobooks.timingsChanged</c> and Android <c>Recordings.changed</c>.
    /// </summary>
    public event Action<string>? TimingsChanged;

    public AudiobookWork(YuyueCore core, string dataDir, Action? onAlignStarted = null, LibraryService? library = null)
    {
        _core = core;
        _dataDir = dataDir;
        _onAlignStarted = onAlignStarted;
        _library = library;
    }

    private bool ShouldUseCohereForLanguage(string? language)
    {
        var lib = _library ?? App.CurrentApp?.Library;
        if (lib is not null)
            return CohereListener.ShouldUse(lib, language);
        return CohereListener.ResolveInstalledModelPath(_dataDir) is not null
            && CohereListener.RuntimeAvailable()
            && CohereListener.SupportsLanguage(language);
    }

    public AudiobookWorkStatus? GetStatus(string recordingId) =>
        _statuses.TryGetValue(recordingId, out var s) ? s : null;

    public bool IsRunning(string recordingId) => _running.ContainsKey(recordingId);

    public string WorkFolderOf(string recordingId)
    {
        string dir = Path.Combine(_dataDir, "audiobook-work", recordingId);
        Directory.CreateDirectory(dir);
        return dir;
    }

    /// <summary>
    /// Starts (or reprioritizes) background forced alignment for <paramref name="recordingId"/>.
    /// If <paramref name="autoDownloadModel"/> is true and <c>mms_fa.int8.onnx</c> is missing,
    /// downloads and verifies the model first with live progress reporting.
    /// </summary>
    public void Start(string recordingId, string? ebookId = null, double? focusSec = null, bool autoDownloadModel = false, bool trackAnalytics = true)
    {
        if (focusSec is double f) _focus[recordingId] = f;

        if (!string.IsNullOrEmpty(ebookId))
        {
            try
            {
                var p = _core.AudiobookProgress(recordingId);
                if (p.PairedWith != ebookId) _core.AudiobookPair(recordingId, ebookId);
            }
            catch { }
        }

        if (_running.ContainsKey(recordingId)) return;

        var cts = new CancellationTokenSource();
        if (!_running.TryAdd(recordingId, cts))
        {
            cts.Dispose();
            return;
        }

        if (trackAnalytics)
        {
            try { _onAlignStarted?.Invoke(); } catch { }
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await RunAsync(recordingId, autoDownloadModel, cts.Token);
            }
            catch (OperationCanceledException)
            {
                Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.Idle, 0, "已暂停对齐"));
            }
            catch (Exception ex)
            {
                Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.Failed, 0, UserErrorFormatter.Format(ex, "有声书对齐未完成，请稍后重试")));
            }
            finally
            {
                if (_running.TryRemove(recordingId, out var doneCts))
                    doneCts.Dispose();
                if (_running.IsEmpty)
                    Aligner.Unload();
            }
        });
    }

    public void Stop(string recordingId)
    {
        if (_running.TryRemove(recordingId, out var cts))
        {
            try { cts.Cancel(); } catch { }
            cts.Dispose();
        }
        if (_running.IsEmpty)
            Aligner.Unload();
    }

    public void Dispose()
    {
        foreach (var kv in _running.ToArray())
            Stop(kv.Key);
        Aligner.Unload();
    }

    private void Publish(AudiobookWorkStatus status)
    {
        _statuses[status.RecordingId] = status;
        StatusChanged?.Invoke(status);
    }

    private async Task RunAsync(string recordingId, bool autoDownloadModel, CancellationToken ct)
    {
        AudioRecording rec;
        try { rec = _core.AudioRecording(recordingId); }
        catch (Exception ex)
        {
            Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.Failed, 0, UserErrorFormatter.Format(ex, "无法读取录音记录，请重试")));
            return;
        }

        if (autoDownloadModel && !Aligner.IsInstalled(_dataDir))
        {
            Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.DownloadingModel, 0, "正在下载听读对齐模型（约 303 MB）…"));
            await Aligner.EnsureAsync(_dataDir, frac =>
            {
                Publish(new AudiobookWorkStatus(
                    recordingId,
                    AudiobookWorkPhase.DownloadingModel,
                    frac,
                    $"正在下载听读对齐模型… {Math.Round(frac * 100)}%"));
            }, ct);
        }

        string folder = WorkFolderOf(recordingId);
        bool usedCohere = false;

        try
        {
            while (!ct.IsCancellationRequested)
            {
                string pairedId = SafeProgress(recordingId)?.PairedWith ?? recordingId;
                string rawLang = "";
                try { rawLang = _core.Book(pairedId).Summary.Language ?? ""; } catch { }
                string primaryLang = CohereListener.NormalizeRequestLanguage(rawLang);
                bool nonZhEn = primaryLang is not ("zh" or "en" or "auto");
                bool cohereForLang = nonZhEn && ShouldUseCohereForLanguage(primaryLang);
                bool modelInstalled = Aligner.IsInstalled(_dataDir);
                bool useLettersCap = !cohereForLang;
                bool canTranscribe = modelInstalled || cohereForLang;

                _core.AudiobookSetCaps(new AudiobookCaps(
                    Vad: true,
                    Transcribe: canTranscribe,
                    Letters: useLettersCap,
                    Align: modelInstalled,
                    WholeBookNow: true));

                double? focus = _focus.TryGetValue(recordingId, out var fv) ? fv : null;
                AudiobookTask? task = _core.AudiobookNextTask(recordingId, focus);
                if (task is null)
                {
                    var curProg = SafeProgress(recordingId);
                    if (curProg?.Done == true)
                    {
                        SyncListeningGuide(recordingId);
                        CleanupTempPcmFiles(folder);
                        Publish(new AudiobookWorkStatus(
                            recordingId,
                            AudiobookWorkPhase.Done,
                            1.0,
                            $"已完成听读对齐（精确 {curProg.Exact} / {curProg.Sentences} 句）",
                            curProg));
                    }
                    else
                    {
                        Publish(new AudiobookWorkStatus(
                            recordingId,
                            AudiobookWorkPhase.Idle,
                            ComputeProgressFraction(curProg),
                            modelInstalled ? "对齐暂告一段落" : "需要下载听读对齐模型（约 303 MB）后继续",
                            curProg));
                    }
                    break;
                }

                string taskId;
                AudiobookResult result;
                switch (task)
                {
                    case AudiobookTask.Vad vadTask:
                        taskId = vadTask.Id;
                        Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.DecodingAudio, 0.1, $"正在识别人声段落（第 {vadTask.File + 1} 轨）…", SafeProgress(recordingId)));
                        result = await RunVadAsync(rec, folder, (int)vadTask.File, vadTask.From, vadTask.To, vadTask.FileOffset, ct);
                        break;

                    case AudiobookTask.Transcribe trTask:
                        taskId = trTask.Id;
                        string taskLang = CohereListener.NormalizeRequestLanguage(trTask.Lang);
                        bool useCohereForTask = taskLang is not ("zh" or "en" or "auto") && ShouldUseCohereForLanguage(taskLang);
                        if (useCohereForTask)
                        {
                            usedCohere = true;
                            result = await RunCohereTranscribeAsync(recordingId, rec, folder, (int)trTask.File, trTask.Spans, taskLang, trTask.FileOffset, ct);
                        }
                        else
                        {
                            result = await RunLettersAsync(recordingId, rec, folder, (int)trTask.File, trTask.Spans, trTask.FileOffset, ct);
                        }
                        break;

                    case AudiobookTask.Align alTask:
                        taskId = alTask.Id;
                        result = await RunAlignAsync(recordingId, rec, folder, (int)alTask.File, alTask.From, alTask.To, alTask.Sentences, alTask.Lang, alTask.FileOffset, ct);
                        break;

                    default:
                        return;
                }

                AudiobookResult submitResult = ct.IsCancellationRequested ? new AudiobookResult.Returned() : result;
                var progress = _core.AudiobookSubmit(recordingId, taskId, submitResult);
                double frac = ComputeProgressFraction(progress);

                if (progress.Done)
                {
                    SyncListeningGuide(recordingId);
                    CleanupTempPcmFiles(folder);
                    Publish(new AudiobookWorkStatus(
                        recordingId,
                        AudiobookWorkPhase.Done,
                        1.0,
                        $"已完成听读对齐（精确 {progress.Exact} / {progress.Sentences} 句）",
                        progress));
                    break;
                }

                string summary = progress.Sentences > 0
                    ? $"正在进行句级对齐… 已对齐 {progress.Exact} / {progress.Sentences} 句"
                    : $"正在分析音频并匹配电子书… {Math.Round(frac * 100)}%";
                Publish(new AudiobookWorkStatus(recordingId, AudiobookWorkPhase.RunningAlignment, frac, summary, progress));
            }
        }
        finally
        {
            if (usedCohere) CohereListener.Unload();
        }
    }

    private async Task<AudiobookResult> RunCohereTranscribeAsync(
        string recordingId,
        AudioRecording rec,
        string folder,
        int fileIndex,
        AudioSpan[] spans,
        string lang,
        double offset,
        CancellationToken ct)
    {
        try
        {
            int safeIdx = Math.Clamp(fileIndex, 0, rec.Files.Length - 1);
            Publish(new AudiobookWorkStatus(
                recordingId,
                AudiobookWorkPhase.RunningAlignment,
                ComputeProgressFraction(SafeProgress(recordingId)),
                $"正在离线转写第 {safeIdx + 1} / {rec.Files.Length} 轨（Cohere 2.0 · {lang}）…",
                SafeProgress(recordingId)));

            string wavPath = await Aligner.EnsurePcm16kWavAsync(rec.Files[safeIdx].Path, folder, safeIdx, ct);
            if (!Aligner.TryReadWavInfo(wavPath, out var wavInfo) || wavInfo.SampleCount <= 0)
                return new AudiobookResult.Failed("无法解析音频文件，无法转写");

            var allWords = new List<HeardWord>();
            foreach (var sp in spans)
            {
                ct.ThrowIfCancellationRequested();
                double localFrom = Math.Max(0.0, sp.T0 - offset);
                double localTo = Math.Max(localFrom, sp.T1 - offset);
                if (localTo - localFrom < 0.05) continue;

                var res = await CohereListener.TranscribePcm16kWavRangeDetailedAsync(
                    _dataDir,
                    wavPath,
                    wavInfo,
                    localFrom,
                    localTo,
                    lang,
                    globalOffsetSec: offset,
                    cleanMode: false,
                    vadSplit: false,
                    onLocalSecondsDone: null,
                    ct: ct);
                if (res is not null && res.Words.Length > 0)
                    allWords.AddRange(res.Words);
            }
            return new AudiobookResult.Transcribe(allWords.ToArray());
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) { return new AudiobookResult.Failed(UserErrorFormatter.Format(ex, "有声书对齐未完成，请稍后重试")); }
    }

    private AudiobookProgress? SafeProgress(string recordingId)
    {
        try { return _core.AudiobookProgress(recordingId); }
        catch { return null; }
    }

    private static double ComputeProgressFraction(AudiobookProgress? p)
    {
        if (p is null) return 0;
        if (p.Done) return 1.0;
        if (p.Sentences > 0)
            return Math.Clamp((p.Exact + p.Spread * 0.5) / p.Sentences, 0.05, 0.99);
        if (p.Seconds > 1)
            return Math.Clamp(p.Transcribed / p.Seconds, 0.02, 0.95);
        return 0.05;
    }

    private async Task<AudiobookResult> RunVadAsync(
        AudioRecording rec, string folder, int fileIndex, double from, double to, double offset, CancellationToken ct)
    {
        try
        {
            string levelsPath = await EnsureLevelsFileAsync(rec, folder, fileIndex, ct);
            const double frameSec = 0.03;
            int totalFrames = (int)(new FileInfo(levelsPath).Length / 4L);
            int lo = Math.Clamp((int)((from - offset) / frameSec), 0, totalFrames);
            int hi = Math.Clamp((int)((to - offset) / frameSec), lo, totalFrames);
            float[] slice = ReadFloatSlice(levelsPath, lo, hi - lo);
            AudioSpan[] speech = _core.AudiobookSpeech(slice, frameSec, offset + lo * frameSec);
            return new AudiobookResult.Vad(speech, []);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) { return new AudiobookResult.Failed(UserErrorFormatter.Format(ex, "有声书对齐未完成，请稍后重试")); }
    }

    private async Task<AudiobookResult> RunLettersAsync(
        string recordingId, AudioRecording rec, string folder, int fileIndex, AudioSpan[] spans, double offset, CancellationToken ct)
    {
        try
        {
            string emPath = await EnsureEmissionsFileAsync(recordingId, rec, folder, fileIndex, ct);
            double fileSec = rec.Files[Math.Clamp(fileIndex, 0, rec.Files.Length - 1)].Seconds;
            var allWords = new List<HeardWord>();
            foreach (var sp in spans)
            {
                ct.ThrowIfCancellationRequested();
                var w = _core.AudiobookHeardLettersSaved(emPath, fileSec, offset, sp.T0, sp.T1);
                allWords.AddRange(w);
            }
            return new AudiobookResult.Transcribe(allWords.ToArray());
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) { return new AudiobookResult.Failed(UserErrorFormatter.Format(ex, "有声书对齐未完成，请稍后重试")); }
    }

    private async Task<AudiobookResult> RunAlignAsync(
        string recordingId, AudioRecording rec, string folder, int fileIndex, double from, double to, string[] sentences, string lang, double offset, CancellationToken ct)
    {
        try
        {
            string emPath = await EnsureEmissionsFileAsync(recordingId, rec, folder, fileIndex, ct);
            double fileSec = rec.Files[Math.Clamp(fileIndex, 0, rec.Files.Length - 1)].Seconds;
            var refined = _core.AudiobookAlignWindowSaved(sentences, lang, emPath, fileSec, offset, from, to);
            return refined is not null
                ? new AudiobookResult.Align(refined)
                : new AudiobookResult.Failed("该音频轨尚未完成分析，请重新对齐");
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex) { return new AudiobookResult.Failed(UserErrorFormatter.Format(ex, "有声书对齐未完成，请稍后重试")); }
    }

    private async Task<string> EnsureLevelsFileAsync(AudioRecording rec, string folder, int fileIndex, CancellationToken ct)
    {
        string path = Path.Combine(folder, $"levels-{fileIndex}.f32");
        if (File.Exists(path) && new FileInfo(path).Length > 0) return path;

        int safeIdx = Math.Clamp(fileIndex, 0, rec.Files.Length - 1);
        string pcmPath = await Aligner.EnsurePcm16kWavAsync(rec.Files[safeIdx].Path, folder, safeIdx, ct);
        float[] levels = Aligner.ComputeLevels(pcmPath, ct);

        string part = path + ".part";
        await File.WriteAllBytesAsync(part, MemoryMarshal.AsBytes(levels.AsSpan()).ToArray(), ct);
        if (File.Exists(path)) File.Delete(path);
        File.Move(part, path);
        return path;
    }

    private async Task<string> EnsureEmissionsFileAsync(string recordingId, AudioRecording rec, string folder, int fileIndex, CancellationToken ct)
    {
        string path = Path.Combine(folder, $"emissions-{fileIndex}.f32");
        long frameStrideBytes = 4L * Aligner.Letters;
        if (File.Exists(path))
        {
            long len = new FileInfo(path).Length;
            if (len > 0 && len % frameStrideBytes == 0) return path;
        }

        int safeIdx = Math.Clamp(fileIndex, 0, rec.Files.Length - 1);
        var fileInfo = rec.Files[safeIdx];
        Publish(new AudiobookWorkStatus(
            recordingId,
            AudiobookWorkPhase.DecodingAudio,
            0.1,
            $"正在解码音频（第 {safeIdx + 1} / {rec.Files.Length} 轨）…",
            SafeProgress(recordingId)));

        string pcmPath = await Aligner.EnsurePcm16kWavAsync(fileInfo.Path, folder, safeIdx, ct);

        double totalSec = Math.Max(fileInfo.Seconds, 1.0);
        Aligner.ComputeEmissionsToFile(
            _dataDir,
            pcmPath,
            path,
            doneSec =>
            {
                double f = Math.Clamp(doneSec / totalSec, 0.0, 1.0);
                Publish(new AudiobookWorkStatus(
                    recordingId,
                    AudiobookWorkPhase.RunningAlignment,
                    f,
                    $"正在分析音频内容（第 {safeIdx + 1}/{rec.Files.Length} 轨 · {Math.Round(f * 100)}%）…",
                    SafeProgress(recordingId)));
            },
            ct);

        return path;
    }

    private static float[] ReadFloatSlice(string path, int startFloat, int count)
    {
        if (count <= 0) return [];
        byte[] bytes = new byte[count * 4];
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        fs.Seek(startFloat * 4L, SeekOrigin.Begin);
        int total = 0;
        while (total < bytes.Length)
        {
            int n = fs.Read(bytes, total, bytes.Length - total);
            if (n <= 0) break;
            total += n;
        }
        int floats = total / 4;
        float[] result = new float[floats];
        MemoryMarshal.Cast<byte, float>(bytes.AsSpan(0, floats * 4)).CopyTo(result);
        return result;
    }

    /// <summary>
    /// Fast re-alignment reusing already cached <c>emissions-*.f32</c> acoustic matrices via
    /// <see cref="YuyueCore.AlignRecordingSaved"/> without re-running ONNX inference.
    /// </summary>
    public Alignment? RealignFromSavedEmissions(string recordingId)
    {
        AudioRecording rec;
        try { rec = _core.AudioRecording(recordingId); }
        catch { return null; }

        string folder = WorkFolderOf(recordingId);
        var saved = new List<SavedEmissions>(rec.Files.Length);
        for (int i = 0; i < rec.Files.Length; i++)
        {
            string emPath = Path.Combine(folder, $"emissions-{i}.f32");
            if (!File.Exists(emPath) || new FileInfo(emPath).Length == 0)
                return null;
            saved.Add(new SavedEmissions(emPath, rec.Files[i].Seconds));
        }
        if (saved.Count == 0) return null;

        var alignment = _core.AlignRecordingSaved(recordingId, saved.ToArray());
        SyncListeningGuide(recordingId);
        return alignment;
    }

    public bool HasSavedEmissions(string recordingId)
    {
        try
        {
            var rec = _core.AudioRecording(recordingId);
            if (rec.Files.Length == 0) return false;
            string folder = Path.Combine(_dataDir, "audiobook-work", recordingId);
            for (int i = 0; i < rec.Files.Length; i++)
            {
                string emPath = Path.Combine(folder, $"emissions-{i}.f32");
                if (!File.Exists(emPath) || new FileInfo(emPath).Length == 0)
                    return false;
            }
            return true;
        }
        catch { return false; }
    }

    /// <summary>
    /// Reads back the synced listening timeline for <paramref name="recordingId"/> from the CRDT store
    /// via <see cref="YuyueCore.Listening"/> (whether created locally or synced from another device).
    /// </summary>
    public Listening? GetSyncedListening(string recordingId) => ReadSyncedListening(_core, recordingId);

    /// <summary>
    /// Static helper reading back <see cref="YuyueCore.Listening"/> safely.
    /// </summary>
    public static Listening? ReadSyncedListening(YuyueCore core, string recordingId)
    {
        if (string.IsNullOrEmpty(recordingId)) return null;
        try { return core.Listening(recordingId); }
        catch { return null; }
    }

    /// <summary>
    /// Resolves the paired audiobook recording, synced <see cref="Listening"/> timeline, and graded
    /// <see cref="SyncMap"/> for e-book <paramref name="bookId"/> (preferring pairs that already have
    /// a completed or populated synced timeline from this or another device).
    /// </summary>
    public static (ListenPair? Pair, Listening? Synced, SyncMap? Map) ResolvePairedTimelineForBook(YuyueCore core, string bookId)
    {
        if (string.IsNullOrEmpty(bookId)) return (null, null, null);
        try
        {
            var pairs = core.ListeningPairs()
                .Where(x => string.Equals(x.Book, bookId, StringComparison.Ordinal))
                .ToArray();
            if (pairs.Length == 0) return (null, null, null);

            ListenPair? bestPair = null;
            Listening? bestListening = null;
            SyncMap? bestMap = null;
            int bestScore = -1;

            foreach (var pair in pairs)
            {
                bool hasLocalAudio = false;
                try { hasLocalAudio = core.AudioRecording(pair.Recording).Files.Length > 0; } catch { }
                var listening = ReadSyncedListening(core, pair.Recording);
                SyncMap? map = null;
                try { map = core.AudiobookMap(pair.Recording); } catch { }

                int score = (hasLocalAudio ? 8 : 0)
                    + (map is { Rows.Length: > 0 } ? 4 : 0)
                    + (listening is { Sentences.Length: > 0 } ? 2 : 0)
                    + (pair.Made || listening?.MadeMs is not null ? 1 : 0);
                if (score > bestScore)
                {
                    bestScore = score;
                    bestPair = pair;
                    bestListening = listening;
                    bestMap = map;
                }
            }
            return (bestPair, bestListening, bestMap);
        }
        catch
        {
            return (null, null, null);
        }
    }

    /// <summary>
    /// Builds a lightweight fingerprint of a paired recording timeline so live sync refreshes
    /// only rebind playback or WebView overlays when the pairing or sentence timings actually changed.
    /// </summary>
    internal static string BuildTimelineFingerprint(string? recordingId, Listening? listening, SyncMap? map)
    {
        if (string.IsNullOrEmpty(recordingId)) return string.Empty;
        int mapCount = map?.Rows.Length ?? 0;
        uint mapFirstT0 = mapCount > 0 ? map!.Rows[0].T0Ms : 0u;
        uint mapLastT1 = mapCount > 0 ? map!.Rows[mapCount - 1].T1Ms : 0u;
        int syncCount = listening?.Sentences.Length ?? 0;
        long madeMs = listening?.MadeMs ?? -1L;
        int adjustedCount = 0;
        ulong hash = 14695981039346656037UL;
        if (listening is not null)
        {
            foreach (var s in listening.Sentences)
            {
                if (s.Adjusted) adjustedCount++;
                hash = (hash ^ s.Section) * 1099511628211UL;
                hash = (hash ^ s.Sentence) * 1099511628211UL;
                hash = (hash ^ (ulong)BitConverter.DoubleToInt64Bits(Math.Round(s.Start, 3))) * 1099511628211UL;
                hash = (hash ^ (ulong)BitConverter.DoubleToInt64Bits(Math.Round(s.End, 3))) * 1099511628211UL;
            }
        }
        return $"{recordingId}|{mapCount}:{mapFirstT0}:{mapLastT1}|{syncCount}:{madeMs}:{adjustedCount}:{hash:X16}";
    }

    /// <summary>
    /// Clamps each timed sentence's <see cref="ListenSentence.End"/> so it never overlaps the next
    /// timed sentence's <see cref="ListenSentence.Start"/> (parity with Android <c>Recordings.kt</c>).
    /// </summary>
    internal static ListenSentence[] ClampSentenceEnds(ListenSentence[] sentences)
    {
        if (sentences.Length == 0) return sentences;
        var ordered = sentences
            .OrderBy(s => s.Section)
            .ThenBy(s => s.Sentence)
            .ToArray();
        double? nextStart = null;
        for (int i = ordered.Length - 1; i >= 0; i--)
        {
            var s = ordered[i];
            if (s.Start < 0.0) continue;
            if (nextStart is double n && s.End > n && n > s.Start)
            {
                ordered[i] = s with { End = n };
            }
            nextStart = ordered[i].Start;
        }
        return ordered;
    }

    /// <summary>
    /// Writes the aligned listening timeline into the CRDT store via <see cref="YuyueCore.SaveListening"/>
    /// while preserving existing hand-adjusted sentences (<see cref="ListenSentence.Adjusted"/>) and
    /// metadata read back from <see cref="YuyueCore.Listening"/> (parity with Apple <c>Audiobooks.swift</c>
    /// and Android <c>Recordings.kt</c>).
    /// </summary>
    public void SyncListeningGuide(string recordingId)
    {
        if (SyncListeningGuide(_core, recordingId))
            TimingsChanged?.Invoke(recordingId);
    }

    public static bool SyncListeningGuide(YuyueCore core, string recordingId)
    {
        try
        {
            var map = core.AudiobookMap(recordingId);
            if (map is null || string.IsNullOrEmpty(map.BookId) || map.Rows.Length == 0) return false;
            var rec = core.AudioRecording(recordingId);
            var existing = ReadSyncedListening(core, recordingId);
            bool sameBook = existing is not null && string.Equals(existing.Book, map.BookId, StringComparison.Ordinal);

            var byHand = new Dictionary<(uint Section, uint Sentence), ListenSentence>();
            if (sameBook && existing is not null)
            {
                foreach (var s in existing.Sentences)
                {
                    if (s.Adjusted && s.Start >= 0.0)
                        byHand[(s.Section, s.Sentence)] = s;
                }
            }

            var rawSentences = map.Rows
                .Select(r =>
                {
                    var key = (r.Section, r.Sentence);
                    if (r.By != SyncBy.User && byHand.TryGetValue(key, out var hand))
                    {
                        return hand;
                    }
                    return new ListenSentence(
                        Section: r.Section,
                        Sentence: r.Sentence,
                        Start: r.By == SyncBy.Unread ? -1.0 : r.T0Ms / 1000.0,
                        End: r.By == SyncBy.Unread ? -1.0 : r.T1Ms / 1000.0,
                        Heard: r.Conf / 255f,
                        Adjusted: r.By == SyncBy.User);
                })
                .ToArray();
            var sentences = ClampSentenceEnds(rawSentences);

            var sections = map.Rows
                .GroupBy(r => r.Section)
                .Select(g =>
                {
                    uint total = (uint)g.Count();
                    uint missing = (uint)g.Count(r => r.By == SyncBy.Unread);
                    uint unsure = (uint)g.Count(r => r.By != SyncBy.Unread && r.Conf < 140);
                    float heard = total == 0 ? 0f : g.Average(r => r.Conf / 255f);
                    return new SectionFit(g.Key, total, heard, missing, unsure);
                })
                .ToArray();
            double intro = sentences.Where(s => s.Start >= 0.0).Select(s => s.Start).DefaultIfEmpty(0.0).Min();
            var skip = core.AudiobookSkipSettings(recordingId);
            var listening = new Listening(
                Recording: recordingId,
                Book: map.BookId,
                Sentences: sentences,
                Sections: sections,
                Intro: intro,
                Through: rec.Seconds,
                IntroSkipped: skip.HeadTail,
                MadeMs: (sameBook ? existing?.MadeMs : null) ?? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                Took: sameBook ? existing?.Took : null);
            core.SaveListening(listening);
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>
    /// Nudges <paramref name="section"/>/<paramref name="sentence"/> to start at <paramref name="targetSeconds"/>.
    /// Pins in Core AND reads back/updates the synced <see cref="Listening"/> timeline via
    /// <see cref="YuyueCore.Listening"/> + <see cref="YuyueCore.SaveListening"/> so tweaks apply immediately
    /// even when the timeline was synced from another device (no local <c>work.json</c>) and propagate back.
    /// </summary>
    public SyncMap? NudgeSentenceStart(string recordingId, uint section, uint sentence, double targetSeconds)
    {
        var updated = NudgeSentenceStart(_core, recordingId, section, sentence, targetSeconds);
        TimingsChanged?.Invoke(recordingId);
        return updated;
    }

    public static SyncMap? NudgeSentenceStart(YuyueCore core, string recordingId, uint section, uint sentence, double targetSeconds)
    {
        double target = Math.Max(0.0, targetSeconds);
        core.AudiobookPin(recordingId, section, sentence, target);

        var existing = ReadSyncedListening(core, recordingId);
        if (existing is not null && existing.Sentences.Length > 0)
        {
            bool found = false;
            var list = new List<ListenSentence>(existing.Sentences.Length + 1);
            foreach (var s in existing.Sentences)
            {
                if (s.Section == section && s.Sentence == sentence)
                {
                    found = true;
                    double delta = s.Start >= 0.0 ? target - s.Start : 0.0;
                    double newEnd = s.Start >= 0.0 && s.End > s.Start
                        ? Math.Max(target + 0.05, s.End + delta)
                        : target + 0.5;
                    list.Add(s with
                    {
                        Start = target,
                        End = newEnd,
                        Heard = Math.Max(s.Heard, 1.0f),
                        Adjusted = true,
                    });
                }
                else
                {
                    list.Add(s);
                }
            }
            if (!found)
            {
                list.Add(new ListenSentence(section, sentence, target, target + 0.5, 1.0f, true));
            }

            var clamped = ClampSentenceEnds(list.ToArray());
            double intro = clamped.Where(s => s.Start >= 0.0).Select(s => s.Start).DefaultIfEmpty(existing.Intro).Min();
            core.SaveListening(existing with { Sentences = clamped, Intro = intro });
        }
        else
        {
            SyncListeningGuide(core, recordingId);
        }

        return core.AudiobookMap(recordingId);
    }

    private static void CleanupTempPcmFiles(string folder)
    {
        try
        {
            foreach (string f in Directory.EnumerateFiles(folder, "pcm16k-*.wav*"))
                try { File.Delete(f); } catch { }
        }
        catch { }
    }
}
