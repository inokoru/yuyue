using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.Json;
using Yuyue.Core;
using Yuyue.Reader;

namespace Yuyue.Speech;

public sealed record TranscriptLanguageOption(string Code, string Label);

/// <summary>
/// Focus-first progressive chapter transcription ("边听边转") for Audiobooks —
/// 1:1 port of Apple's <c>Audiobooks.startLiveChapterTranscript</c>:
/// transcribes a fast 25 s window right around <c>anchorInChapter</c> first so paper text appears
/// within seconds, then streams forward in 45 s chunks and wraps around to earlier audio in the chapter.
/// Persists per-chapter JSON cache to <c>audiobooks/&lt;bookId&gt;/live_transcript_v2_ch&lt;N&gt;.json</c>.
/// </summary>
public sealed class AudiobookLiveTranscriptService : IDisposable
{
    private static readonly JsonSerializerOptions CacheJsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = false,
    };

    private readonly YuyueCore _core;
    private readonly string _dataDir;
    private readonly LibraryService? _library;

    private readonly ConcurrentDictionary<string, AudiobookTranscriptLine[]> _lines = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, string> _status = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, double> _fraction = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, string> _error = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, string> _langOverrides = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, CancellationTokenSource> _running = new(StringComparer.Ordinal);

    private bool _disposed;

    /// <summary>Raised on updates to a chapter's live transcript lines, status, fraction, or error.</summary>
    public event Action<string, int>? Changed;

    public static IReadOnlyList<TranscriptLanguageOption> LanguageOptions =>
    [
        new("auto", L10n.T("自动识别")),
        new("zh", L10n.T("中文")),
        new("en", "English"),
        new("ja", "日本語"),
        new("ko", "한국어"),
        new("yue", L10n.T("粤语")),
        new("fr", "Français"),
        new("de", "Deutsch"),
        new("es", "Español"),
    ];

    public AudiobookLiveTranscriptService(YuyueCore core, string dataDir, LibraryService? library = null)
    {
        _core = core;
        _dataDir = dataDir;
        _library = library;
    }

    public static string LiveTranscriptKey(string bookId, int chapter) => $"{bookId}#{chapter}";

    public string CachePath(string bookId, int chapter) =>
        Path.Combine(_dataDir, "audiobooks", bookId, $"live_transcript_v2_ch{chapter}.json");

    public string GetTranscriptLanguage(string bookId)
    {
        if (_langOverrides.TryGetValue(bookId, out var cached)) return cached;
        string? stored = null;
        if (_library?.Prefs.AudiobookTranscriptLangOverrides is { } map && map.TryGetValue(bookId, out var v))
            stored = v;
        string norm = CohereListener.NormalizeRequestLanguage(stored ?? "auto");
        _langOverrides[bookId] = norm;
        return norm;
    }

    public string GetTranscriptLanguageLabel(string bookId)
    {
        string code = GetTranscriptLanguage(bookId);
        foreach (var opt in LanguageOptions)
        {
            if (string.Equals(opt.Code, code, StringComparison.OrdinalIgnoreCase))
                return opt.Label;
        }
        return code;
    }

    public void SetTranscriptLanguage(string bookId, string code)
    {
        string norm = CohereListener.NormalizeRequestLanguage(code);
        _langOverrides[bookId] = norm;
        if (_library is not null)
        {
            _library.Prefs.AudiobookTranscriptLangOverrides[bookId] = norm;
            _library.SavePrefsDebounced();
        }
    }

    public bool IsTranscribing(string bookId, int chapter) =>
        _running.ContainsKey(LiveTranscriptKey(bookId, chapter));

    public IReadOnlyList<AudiobookTranscriptLine> GetLines(string bookId, int chapter) =>
        _lines.TryGetValue(LiveTranscriptKey(bookId, chapter), out var arr) ? arr : [];

    public string? GetStatus(string bookId, int chapter) =>
        _status.TryGetValue(LiveTranscriptKey(bookId, chapter), out var s) ? s : null;

    public double GetFraction(string bookId, int chapter) =>
        _fraction.TryGetValue(LiveTranscriptKey(bookId, chapter), out var f) ? f : 0.0;

    public string? GetError(string bookId, int chapter) =>
        _error.TryGetValue(LiveTranscriptKey(bookId, chapter), out var e) ? e : null;

    /// <summary>Loads cached live transcript lines for a chapter from disk into memory if available.</summary>
    public bool LoadIfCached(string bookId, int chapter)
    {
        string key = LiveTranscriptKey(bookId, chapter);
        if (_lines.TryGetValue(key, out var existing) && existing.Length > 0)
            return true;

        string path = CachePath(bookId, chapter);
        try
        {
            if (!File.Exists(path)) return false;
            string json = File.ReadAllText(path, Encoding.UTF8);
            var decoded = JsonSerializer.Deserialize<AudiobookTranscriptLine[]>(json, CacheJsonOptions);
            if (decoded is { Length: > 0 })
            {
                _lines[key] = decoded;
                return true;
            }
        }
        catch { }
        return false;
    }

    /// <summary>
    /// Computes focus-first book-global slices: 25 s window starting near <paramref name="anchorInChapter"/>,
    /// followed by 45 s forward chunks to chapter end, then 45 s chunks wrapping around from chapter start.
    /// </summary>
    internal static List<(double Start, double End)> BuildFocusFirstSlices(
        double chapterStartSec,
        double chapterDurationSec,
        double anchorInChapterSec)
    {
        double dur = Math.Max(0.1, chapterDurationSec);
        double chEnd = chapterStartSec + dur;
        double clampedAnchor = Math.Clamp(
            Math.Floor(Math.Max(0.0, anchorInChapterSec) / 10.0) * 10.0,
            0.0,
            Math.Max(0.0, dur - 12.0));
        double focus = chapterStartSec + clampedAnchor;
        const double firstSpan = 25.0;
        const double laterSpan = 45.0;

        var slices = new List<(double Start, double End)>();
        double firstEnd = Math.Min(chEnd, focus + firstSpan);
        if (firstEnd > focus + 0.05)
            slices.Add((focus, firstEnd));

        double cursor = firstEnd;
        while (cursor < chEnd - 0.05)
        {
            double end = Math.Min(chEnd, cursor + laterSpan);
            slices.Add((cursor, end));
            cursor = end;
        }

        cursor = chapterStartSec;
        while (cursor < focus - 0.05)
        {
            double end = Math.Min(focus, cursor + laterSpan);
            slices.Add((cursor, end));
            cursor = end;
        }
        return slices;
    }

    internal static AudiobookTranscriptLine[] MergeSliceLines(
        IReadOnlyList<AudiobookTranscriptLine> existing,
        IReadOnlyList<AudiobookTranscriptLine> incoming,
        double sliceStartSec,
        double sliceEndSec)
    {
        var merged = new List<AudiobookTranscriptLine>(existing.Count + incoming.Count);
        for (int i = 0; i < existing.Count; i++)
        {
            var line = existing[i];
            double mid = (line.StartSec + line.EndSec) * 0.5;
            if (mid < sliceStartSec - 0.1 || mid > sliceEndSec + 0.1)
                merged.Add(line);
        }
        merged.AddRange(incoming);
        merged.Sort((a, b) => a.StartSec.CompareTo(b.StartSec));
        return merged.ToArray();
    }

    public void StartChapter(string bookId, int chapter, double anchorInChapter, bool forceRestart = false)
    {
        if (_disposed) return;
        string key = LiveTranscriptKey(bookId, chapter);
        if (_running.ContainsKey(key)) return;

        AudioRecording rec;
        try { rec = _core.AudioRecording(bookId); }
        catch { return; }
        if (chapter < 0 || chapter >= rec.Chapters.Length) return;

        string cachePath = CachePath(bookId, chapter);
        if (forceRestart)
        {
            _lines[key] = [];
            try { if (File.Exists(cachePath)) File.Delete(cachePath); } catch { }
        }
        else
        {
            LoadIfCached(bookId, chapter);
        }

        // Remove any legacy pre-v2 cache that may have used filename-guessed English.
        try
        {
            string legacy = Path.Combine(_dataDir, "audiobooks", bookId, $"live_transcript_ch{chapter}.json");
            if (File.Exists(legacy)) File.Delete(legacy);
        }
        catch { }

        var ch = rec.Chapters[chapter];
        double chStart = ch.Start;
        double chDuration = Math.Max(0.1, ch.Seconds);
        double chEnd = chStart + chDuration;
        var slices = BuildFocusFirstSlices(chStart, chDuration, anchorInChapter);
        if (slices.Count == 0) return;

        var cts = new CancellationTokenSource();
        if (!_running.TryAdd(key, cts))
        {
            cts.Dispose();
            return;
        }

        _error.TryRemove(key, out _);
        _status[key] = L10n.T("正在识别首屏文字…");
        _fraction[key] = 0.02;
        NotifyChanged(bookId, chapter);

        string initialLang = GetTranscriptLanguage(bookId);
        var files = rec.Files;

        _ = Task.Run(async () =>
        {
            bool usedCohere = false;
            string pcmDir = Path.Combine(_dataDir, "audiobooks", bookId, "live-pcm");
            try
            {
                var ct = cts.Token;

                if (CohereListener.RuntimeAvailable()
                    && CohereListener.SupportsLanguage(initialLang)
                    && CohereListener.ResolveInstalledModelPath(_dataDir, CohereListener.ActiveTier(_library)) is null)
                {
                    _status[key] = L10n.T("正在准备离线识别模型…");
                    NotifyChanged(bookId, chapter);
                    try
                    {
                        var tierSpec = CohereListener.SpecFor(CohereListener.ActiveTier(_library));
                        await CohereListener.EnsureAsync(_dataDir, frac =>
                        {
                            if (ct.IsCancellationRequested) return;
                            int pct = (int)Math.Round(frac * 100.0);
                            _status[key] = L10n.Tr($"正在下载离线模型 · {pct}%…", $"Downloading offline model · {pct}%…");
                            NotifyChanged(bookId, chapter);
                        }, ct, tierSpec.Tier);
                    }
                    catch (OperationCanceledException) { return; }
                    catch { }
                    if (ct.IsCancellationRequested) return;
                    _status[key] = L10n.T("正在识别首屏文字…");
                    NotifyChanged(bookId, chapter);
                }

                // Precompute book-global [start, end) ranges for every audio file.
                var fileRanges = new (AudioFile File, int Index, double Start, double End)[files.Length];
                double offset = 0.0;
                for (int i = 0; i < files.Length; i++)
                {
                    double len = Math.Max(0.1, files[i].Seconds);
                    fileRanges[i] = (files[i], i, offset, offset + len);
                    offset += len;
                }

                string activeLang = initialLang;
                double doneSec = 0.0;
                bool cleanMode = _library?.Prefs.AsrCleanMode ?? true;

                for (int idx = 0; idx < slices.Count; idx++)
                {
                    if (ct.IsCancellationRequested) return;
                    var (s0, s1) = slices[idx];
                    if (idx > 0)
                    {
                        int pct = Math.Clamp((int)Math.Round((doneSec / chDuration) * 100.0), 1, 99);
                        _status[key] = L10n.Tr($"边听边转 · {pct}%", $"Live transcript · {pct}%");
                        _fraction[key] = Math.Min(0.99, doneSec / chDuration);
                        NotifyChanged(bookId, chapter);
                    }

                    var sliceWords = new List<HeardWord>();
                    foreach (var entry in fileRanges)
                    {
                        double ov0 = Math.Max(s0, entry.Start);
                        double ov1 = Math.Min(s1, entry.End);
                        if (ov1 <= ov0 + 0.05) continue;

                        string rawPath = entry.File.Path;
                        string fullPath = Path.IsPathRooted(rawPath) ? rawPath : Path.Combine(_dataDir, rawPath);
                        if (!File.Exists(fullPath)) continue;

                        string wavPath = await Aligner.EnsurePcm16kWavAsync(fullPath, pcmDir, entry.Index, ct);
                        if (!Aligner.TryReadWavInfo(wavPath, out var wavInfo) || wavInfo.SampleCount <= 0)
                            continue;

                        double localFrom = Math.Max(0.0, ov0 - entry.Start);
                        double localTo = Math.Max(localFrom, ov1 - entry.Start);
                        bool handledByCohere = false;

                        bool canCohere = _library is not null
                            ? CohereListener.ShouldUse(_library, activeLang)
                            : (CohereListener.ResolveInstalledModelPath(_dataDir) is not null
                                && CohereListener.RuntimeAvailable()
                                && CohereListener.SupportsLanguage(activeLang));

                        if (canCohere)
                        {
                            try
                            {
                                usedCohere = true;
                                var detailed = await CohereListener.TranscribePcm16kWavRangeDetailedAsync(
                                    _dataDir,
                                    wavPath,
                                    wavInfo,
                                    localFrom,
                                    localTo,
                                    activeLang,
                                    globalOffsetSec: entry.Start,
                                    cleanMode: cleanMode,
                                    vadSplit: true,
                                    onLocalSecondsDone: null,
                                    ct: ct);
                                if (ct.IsCancellationRequested) return;
                                if (detailed is not null)
                                {
                                    if (string.Equals(activeLang, "auto", StringComparison.OrdinalIgnoreCase)
                                        && !string.IsNullOrWhiteSpace(detailed.DetectedLanguage)
                                        && !string.Equals(detailed.DetectedLanguage.Trim(), "auto", StringComparison.OrdinalIgnoreCase))
                                    {
                                        activeLang = CohereListener.NormalizeRequestLanguage(detailed.DetectedLanguage);
                                    }
                                    if (detailed.Words.Length > 0)
                                        sliceWords.AddRange(detailed.Words);
                                    handledByCohere = true;
                                }
                            }
                            catch (OperationCanceledException) { return; }
                            catch { }
                        }

                        if (!handledByCohere && _library is not null)
                        {
                            string sliceDir = Path.Combine(pcmDir, $"fb-{Guid.NewGuid():N}");
                            Directory.CreateDirectory(sliceDir);
                            try
                            {
                                string sliceWav = Path.Combine(sliceDir, "slice.wav");
                                WindowsTranscriber.WriteWavSlice(wavPath, wavInfo, localFrom, localTo, sliceWav);
                                var fallbackWords = await WindowsTranscriber.TranscribeFileAsync(
                                    _library,
                                    sliceWav,
                                    sliceDir,
                                    fileIndex: 0,
                                    globalOffsetSec: ov0,
                                    durationSec: Math.Max(0.1, ov1 - ov0),
                                    lang: activeLang,
                                    onLocalSecondsDone: null,
                                    ct: ct);
                                if (ct.IsCancellationRequested) return;
                                if (fallbackWords.Length > 0)
                                    sliceWords.AddRange(fallbackWords);
                            }
                            catch (OperationCanceledException) { return; }
                            catch (Exception ex)
                            {
                                if (!_lines.TryGetValue(key, out var existingLines) || existingLines.Length == 0)
                                {
                                    _error[key] = UserErrorFormatter.Format(ex, "暂无法转写本集音频，请先下载离线识别模型");
                                    return;
                                }
                            }
                            finally
                            {
                                try { if (Directory.Exists(sliceDir)) Directory.Delete(sliceDir, recursive: true); } catch { }
                            }
                        }
                    }

                    doneSec += Math.Max(0.0, s1 - s0);
                    if (sliceWords.Count > 0)
                    {
                        string sentenceLang = string.Equals(activeLang, "auto", StringComparison.OrdinalIgnoreCase)
                            ? (L10n.IsEnglish ? "en" : "zh")
                            : activeLang;
                        var sentences = YuyueCoreMethods.PodcastSentencesFromWords(
                            sliceWords.ToArray(),
                            null,
                            sentenceLang);
                        var newLines = new List<AudiobookTranscriptLine>(sentences.Length);
                        for (int offsetIdx = 0; offsetIdx < sentences.Length; offsetIdx++)
                        {
                            var s = sentences[offsetIdx];
                            string trimmed = (s.TextOrig ?? "").Trim();
                            if (trimmed.Length == 0) continue;
                            double t0 = Math.Max(chStart, s.T0);
                            double t1 = Math.Max(t0 + 0.1, Math.Min(chEnd, s.T1));
                            string id = string.Create(CultureInfo.InvariantCulture, $"live-{chapter}-{t0:F2}-{offsetIdx}");
                            newLines.Add(new AudiobookTranscriptLine(id, t0, t1, trimmed));
                        }

                        if (newLines.Count > 0)
                        {
                            var existing = _lines.TryGetValue(key, out var cur) ? cur : [];
                            var merged = MergeSliceLines(existing, newLines, s0, s1);
                            _lines[key] = merged;
                            PersistCacheAtomic(cachePath, merged);
                            NotifyChanged(bookId, chapter);
                        }
                    }
                }

                if (!_lines.TryGetValue(key, out var finalLines) || finalLines.Length == 0)
                {
                    _error[key] = L10n.T("未识别出有效文字，可切换语言或下载离线识别模型后重试");
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (!_lines.TryGetValue(key, out var existing) || existing.Length == 0)
                    _error[key] = UserErrorFormatter.Format(ex, "实时转写未能完成，请重试");
            }
            finally
            {
                if (_running.TryRemove(key, out var doneCts))
                    doneCts.Dispose();
                _status.TryRemove(key, out _);
                _fraction.TryRemove(key, out _);
                if (usedCohere && _running.IsEmpty)
                    CohereListener.Unload();
                NotifyChanged(bookId, chapter);
            }
        });
    }

    public void CancelChapter(string bookId, int chapter)
    {
        string key = LiveTranscriptKey(bookId, chapter);
        if (_running.TryRemove(key, out var cts))
        {
            try { cts.Cancel(); } catch { }
            cts.Dispose();
        }
        _status.TryRemove(key, out _);
        _fraction.TryRemove(key, out _);
        NotifyChanged(bookId, chapter);
    }

    /// <summary>
    /// Cancels all live chapter transcripts for <paramref name="bookId"/> (e.g. before starting full alignment
    /// so ASR never contends with itself on CPU/GPU).
    /// </summary>
    public void CancelForBook(string bookId)
    {
        string prefix = $"{bookId}#";
        foreach (string key in _running.Keys.ToArray())
        {
            if (!key.StartsWith(prefix, StringComparison.Ordinal)) continue;
            if (_running.TryRemove(key, out var cts))
            {
                try { cts.Cancel(); } catch { }
                cts.Dispose();
            }
            _status.TryRemove(key, out _);
            _fraction.TryRemove(key, out _);
            if (int.TryParse(key[prefix.Length..], NumberStyles.Integer, CultureInfo.InvariantCulture, out int ch))
                NotifyChanged(bookId, ch);
        }
    }

    public void CancelAll()
    {
        foreach (var kv in _running.ToArray())
        {
            if (_running.TryRemove(kv.Key, out var cts))
            {
                try { cts.Cancel(); } catch { }
                cts.Dispose();
            }
        }
        _status.Clear();
        _fraction.Clear();
    }

    private static void PersistCacheAtomic(string cachePath, AudiobookTranscriptLine[] lines)
    {
        try
        {
            string? dir = Path.GetDirectoryName(cachePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            string tmp = cachePath + ".tmp";
            string json = JsonSerializer.Serialize(lines, CacheJsonOptions);
            File.WriteAllText(tmp, json, Encoding.UTF8);
            File.Move(tmp, cachePath, overwrite: true);
        }
        catch { }
    }

    private void NotifyChanged(string bookId, int chapter)
    {
        try { Changed?.Invoke(bookId, chapter); } catch { }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        CancelAll();
    }
}
