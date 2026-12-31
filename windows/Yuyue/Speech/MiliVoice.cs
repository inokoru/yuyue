using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Yuyue.Core;

namespace Yuyue.Speech;

public enum MiliStateKind
{
    Idle,
    Downloading,
    Ready,
    Failed,
}

/// <summary>
/// Cross-platform ultra-compact pure-Rust bilingual (ZH/EN) offline neural TTS
/// (<c>Mili / 米粒 mili-tts</c> v0.3.1 via <c>zh_frontend</c>, <c>en_frontend</c>,
/// <c>mili-yomi-zh</c>, and <c>chibi-tts</c> inside <c>yuyue_core.dll</c>).
/// Total download is ~8.5 MB (5.07 MB frozen Q8_0 trunk + 3 × 126 KiB FiLM adapters
/// for Suqing, Linxi, Luchuan + 3.00 MB <c>mili-yomi-zh</c> polyphone &amp; pause model).
/// </summary>
public sealed class MiliVoiceModel
{
    public const string ModelName = "mili-tts-0_3_1";
    public const string ArchiveName = "mili-tts-0_3_1.zip";
    public const long ApproxBytes = 8_458_272L;
    public const string TotalMbLabel = "8.5 MB";
    public const string HfBase = "https://huggingface.co/kevinzhow/mili-tts/resolve/v0.3.1/";
    public const string UpstreamReleaseBase = "https://github.com/kevinzhow/mili-tts/releases/download/";

    private readonly string _dataDir;
    private readonly Action<string, string>? _applyPendingVoice;
    private readonly Dictionary<string, string> _pendingVoices = new(StringComparer.OrdinalIgnoreCase);
    private CancellationTokenSource? _downloadCts;
    private long _downloadRunId;
    private volatile bool _installedCached;
    private MiliVoiceSpec[]? _speakersCached;

    public MiliStateKind State { get; private set; } = MiliStateKind.Idle;
    public double DownloadProgress { get; private set; }
    public string StatusMessage { get; private set; } = "";
    public string? ReadyOfflineVoice { get; private set; }

    public event Action? StateChanged;
    public event Action? Ready;

    public MiliVoiceModel(
        string dataDir,
        Action<string, string>? applyPendingVoice = null)
    {
        _dataDir = dataDir;
        _applyPendingVoice = applyPendingVoice;
        RefreshState();
    }

    public string ModelDir => Path.Combine(_dataDir, "models", ModelName);

    public bool IsInstalled
    {
        get
        {
            if (_installedCached) return true;
            bool ok = CheckInstalled(ModelDir);
            if (ok) _installedCached = true;
            return ok;
        }
    }

    public bool IsReadyToSpeak => IsInstalled;

    private static bool CheckInstalled(string dir)
    {
        if (!Directory.Exists(dir)) return false;
        try
        {
            return YuyueCoreMethods.MiliBundleInstalled(dir);
        }
        catch
        {
            return File.Exists(Path.Combine(dir, "mili-tts-zh-en-v0.3.0-trunk-pn1p0-q8_0.gguf"))
                && File.Exists(Path.Combine(dir, "mili-tts-zh-en-v0.3.0-suqing-pn1p0-q8_0.film.gguf"))
                && File.Exists(Path.Combine(dir, "mili-tts-zh-en-v0.3.0-linxi-pn1p0-q8_0.film.gguf"))
                && File.Exists(Path.Combine(dir, "mili-tts-zh-en-v0.3.0-luchuan-pn1p0-q8_0.film.gguf"))
                && File.Exists(Path.Combine(dir, "mili-yomi-zh-q8_0.gguf"));
        }
    }

    public static bool SupportsLanguage(string? language)
    {
        string trimmed = (language ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed)) return false;
        try
        {
            return YuyueCoreMethods.MiliSupportsLanguage(trimmed);
        }
        catch
        {
            string norm = trimmed.Replace('_', '-').ToLowerInvariant();
            if (norm == "yue"
                || norm.StartsWith("yue-", StringComparison.Ordinal)
                || norm == "zh-hk"
                || norm.StartsWith("zh-hk-", StringComparison.Ordinal)
                || norm == "zh-mo"
                || norm.StartsWith("zh-mo-", StringComparison.Ordinal)
                || norm == "zh-yue"
                || norm.StartsWith("zh-yue-", StringComparison.Ordinal))
            {
                return false;
            }
            int sep = norm.IndexOf('-');
            string primary = sep > 0 ? norm[..sep] : norm;
            return primary is "zh" or "cmn" or "en";
        }
    }

    public void RefreshState()
    {
        _installedCached = false;
        bool ok = IsInstalled;
        if (State != MiliStateKind.Downloading)
        {
            if (ok)
            {
                State = MiliStateKind.Ready;
                DownloadProgress = 1.0;
                int count = GetAllSpeakers().Count;
                if (count <= 0) count = 3;
                StatusMessage = $"已就绪 · 中英双语 {count} 个离线音色";
            }
            else
            {
                State = MiliStateKind.Idle;
                DownloadProgress = 0;
                StatusMessage = "";
            }
        }
    }

    public IReadOnlyList<MiliVoiceSpec> GetAllSpeakers()
    {
        if (_speakersCached is not null) return _speakersCached;
        try
        {
            var list = YuyueCoreMethods.MiliBuiltinVoices();
            if (list is { Length: > 0 })
            {
                _speakersCached = list;
                return list;
            }
        }
        catch { }

        return Array.Empty<MiliVoiceSpec>();
    }

    public IReadOnlyList<MiliVoiceSpec> GetSpeakers(string? language)
    {
        var all = GetAllSpeakers();
        if (string.IsNullOrWhiteSpace(language)) return all;
        return SupportsLanguage(language) ? all : Array.Empty<MiliVoiceSpec>();
    }

    public MiliVoiceSpec? DefaultNarrator(string? language)
    {
        if (!IsReadyToSpeak || !SupportsLanguage(language)) return null;
        var list = GetAllSpeakers();
        if (list.Count == 0) return null;
        return list.FirstOrDefault(s => s.Narrator) ?? list[0];
    }

    public MiliVoiceSpec? FindSpeaker(string? id)
    {
        if (string.IsNullOrWhiteSpace(id) || !id.StartsWith("mili.", StringComparison.Ordinal)) return null;
        return GetAllSpeakers().FirstOrDefault(s => string.Equals(s.Id, id, StringComparison.Ordinal));
    }

    public void QueueSelection(string voiceId, string languageKey = "zh")
    {
        if (string.IsNullOrWhiteSpace(voiceId)) return;
        lock (_pendingVoices) _pendingVoices[languageKey] = voiceId;
        if (State is MiliStateKind.Idle or MiliStateKind.Failed)
            _ = DownloadAsync();
        else
            Notify();
    }

    public async Task DownloadAsync()
    {
        if (State == MiliStateKind.Downloading) return;

        RefreshState();
        if (IsInstalled)
        {
            ApplyPendingVoices();
            Notify();
            Ready?.Invoke();
            return;
        }

        _downloadCts?.Cancel();
        _downloadCts = new CancellationTokenSource();
        var ct = _downloadCts.Token;
        long runId = Interlocked.Increment(ref _downloadRunId);

        State = MiliStateKind.Downloading;
        DownloadProgress = 0.0;
        StatusMessage = "正在连接米粒离线语音包下载源…";
        Notify();

        try
        {
            string modelsRoot = Path.Combine(_dataDir, "models");
            Directory.CreateDirectory(modelsRoot);

            try
            {
                string? root = Path.GetPathRoot(Path.GetFullPath(modelsRoot));
                if (!string.IsNullOrEmpty(root))
                {
                    var drive = new DriveInfo(root);
                    long neededBytes = ApproxBytes + 32L * 1024L * 1024L;
                    if (drive.IsReady && drive.AvailableFreeSpace < neededBytes)
                        throw new UserFacingException($"存储空间不足，下载米粒离线语音需要约 {Math.Ceiling(neededBytes / (1024.0 * 1024.0))} MB 可用空间");
                }
            }
            catch (UserFacingException) { throw; }
            catch { }

            string targetDir = ModelDir;
            bool installedFromArchive = await TryDownloadAndUnpackArchiveAsync(modelsRoot, targetDir, runId, ct);

            if (!installedFromArchive)
            {
                ct.ThrowIfCancellationRequested();
                await DownloadManifestFilesAsync(targetDir, runId, ct);
            }

            _installedCached = false;
            if (!IsInstalled)
                throw new UserFacingException("米粒离线语音包校验未通过，请重新下载");

            State = MiliStateKind.Ready;
            DownloadProgress = 1.0;
            RefreshState();
            ApplyPendingVoices();
            Notify();
            Ready?.Invoke();
        }
        catch (OperationCanceledException)
        {
            State = IsInstalled ? MiliStateKind.Ready : MiliStateKind.Idle;
            DownloadProgress = IsInstalled ? 1.0 : 0.0;
            StatusMessage = "已取消下载";
            RefreshState();
            Notify();
        }
        catch (Exception ex)
        {
            State = MiliStateKind.Failed;
            StatusMessage = UserErrorFormatter.Format(ex, "米粒离线语音下载失败，请检查网络后重试");
            Notify();
        }
    }

    private async Task<bool> TryDownloadAndUnpackArchiveAsync(
        string modelsRoot,
        string targetDir,
        long runId,
        CancellationToken ct)
    {
        string tmpZip = Path.Combine(modelsRoot, $".{ModelName}.zip.part");
        string unpackDir = Path.Combine(modelsRoot, $".unpack-{ModelName}");
        var archiveUrls = ModelDownload.CandidateUrls(ArchiveName);

        try
        {
            await ModelDownload.DownloadWithResumeAsync(
                archiveUrls,
                tmpZip,
                expectedBytes: 0,
                expectedBlake3: null,
                (done, total) => ReportProgress(runId, done, total > 0 ? total : ApproxBytes),
                ct);

            StatusMessage = "正在解压米粒离线语音…";
            Notify();

            bool ok = await Task.Run(() =>
            {
                if (Directory.Exists(unpackDir)) Directory.Delete(unpackDir, true);
                YuyueCoreMethods.UnpackModel(tmpZip, unpackDir);
                string? src = null;
                foreach (string candidate in new[]
                {
                    Path.Combine(unpackDir, ModelName),
                    unpackDir,
                })
                {
                    if (YuyueCoreMethods.MiliBundleInstalled(candidate))
                    {
                        src = candidate;
                        break;
                    }
                }
                if (src is null) return false;

                MiliEngineHost.Instance.CloseSession();
                if (Directory.Exists(targetDir)) Directory.Delete(targetDir, true);
                Directory.Move(src, targetDir);
                return YuyueCoreMethods.MiliBundleInstalled(targetDir);
            }, ct);

            try { if (File.Exists(tmpZip)) File.Delete(tmpZip); } catch { }
            return ok;
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            try { if (File.Exists(tmpZip)) File.Delete(tmpZip); } catch { }
            return false;
        }
        finally
        {
            try { if (Directory.Exists(unpackDir)) Directory.Delete(unpackDir, true); } catch { }
        }
    }

    private async Task DownloadManifestFilesAsync(
        string targetDir,
        long runId,
        CancellationToken ct)
    {
        MiliManifestFile[] files = YuyueCoreMethods.MiliBundleFiles();
        if (files is null || files.Length == 0)
            throw new UserFacingException("无法读取米粒模型文件清单");

        Directory.CreateDirectory(targetDir);
        long totalBytes = 0;
        foreach (var f in files) totalBytes += (long)f.SizeBytes;
        if (totalBytes <= 0) totalBytes = ApproxBytes;

        var pending = new List<MiliManifestFile>(files.Length);
        long completedBytes = 0;

        foreach (var f in files)
        {
            ct.ThrowIfCancellationRequested();
            string destPath = Path.Combine(targetDir, f.RelPath.Replace('/', Path.DirectorySeparatorChar));
            long expectedSize = (long)f.SizeBytes;
            string digest = "sha256:" + f.Sha256;
            if (File.Exists(destPath)
                && new FileInfo(destPath).Length == expectedSize
                && await ModelDownload.MatchesDigestAsync(destPath, digest, expectedSize, ct))
            {
                completedBytes += expectedSize;
            }
            else
            {
                pending.Add(f);
            }
        }

        if (completedBytes > 0)
            ReportProgress(runId, completedBytes, totalBytes);

        foreach (var f in pending)
        {
            ct.ThrowIfCancellationRequested();
            string destPath = Path.Combine(targetDir, f.RelPath.Replace('/', Path.DirectorySeparatorChar));
            string? parent = Path.GetDirectoryName(destPath);
            if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);

            string partPath = destPath + ".part";
            long expectedSize = (long)f.SizeBytes;
            string digest = "sha256:" + f.Sha256;
            var urls = new List<string>(ModelDownload.HuggingFaceFallbackUrls(HfBase + f.HfPath));
            string ghUrl = $"{UpstreamReleaseBase}{f.GithubTag}/{f.RelPath}";
            if (!urls.Contains(ghUrl, StringComparer.Ordinal))
                urls.Add(ghUrl);

            long baseBytes = completedBytes;
            await ModelDownload.DownloadWithResumeAsync(
                urls,
                partPath,
                expectedSize,
                digest,
                (done, _) => ReportProgress(runId, baseBytes + Math.Min(done, expectedSize), totalBytes),
                ct);

            File.Move(partPath, destPath, overwrite: true);
            completedBytes += expectedSize;
            ReportProgress(runId, completedBytes, totalBytes);
        }
    }

    public void CancelDownload()
    {
        try { _downloadCts?.Cancel(); } catch { }
    }

    public void DeleteInstalledModel()
    {
        CancelDownload();
        MiliEngineHost.Instance.CloseSession();

        try { if (Directory.Exists(ModelDir)) Directory.Delete(ModelDir, true); } catch { }
        try
        {
            string part = Path.Combine(_dataDir, "models", $".{ModelName}.zip.part");
            if (File.Exists(part)) File.Delete(part);
        }
        catch { }

        _installedCached = false;
        try
        {
            string cacheDir = Path.Combine(_dataDir, "cache", "mili");
            if (Directory.Exists(cacheDir)) Directory.Delete(cacheDir, true);
        }
        catch { }

        ReadyOfflineVoice = null;
        RefreshState();
        Notify();
    }

    public void AcceptReadyOfflineVoice()
    {
        ReadyOfflineVoice = null;
        FlushPendingVoicesImmediate();
        Notify();
    }

    public void DismissReadyOfflineVoice()
    {
        ReadyOfflineVoice = null;
        lock (_pendingVoices) _pendingVoices.Clear();
        Notify();
    }

    internal void FlushDeferredVoiceIfIdle()
    {
        if (AudioPlayer.IsAnyActivelyPlaying || !IsReadyToSpeak) return;
        bool hadPending;
        lock (_pendingVoices) hadPending = _pendingVoices.Count > 0;
        if (hadPending)
        {
            ReadyOfflineVoice = null;
            FlushPendingVoicesImmediate();
        }
    }

    private void ApplyPendingVoices()
    {
        if (AudioPlayer.IsAnyActivelyPlaying)
        {
            string? candidate = null;
            lock (_pendingVoices)
            {
                candidate = _pendingVoices.Values.FirstOrDefault(v => !string.IsNullOrWhiteSpace(v));
            }
            ReadyOfflineVoice = candidate ?? DefaultNarrator("zh")?.Id ?? "mili.suqing";
            return;
        }
        ReadyOfflineVoice = null;
        FlushPendingVoicesImmediate();
    }

    private void FlushPendingVoicesImmediate()
    {
        KeyValuePair<string, string>[] items;
        lock (_pendingVoices)
        {
            items = _pendingVoices.ToArray();
            _pendingVoices.Clear();
        }
        foreach (var kv in items)
        {
            try { _applyPendingVoice?.Invoke(kv.Key, kv.Value); } catch { }
        }
    }

    private void ReportProgress(long runId, long downloaded, long total)
    {
        if (total <= 0 || Interlocked.Read(ref _downloadRunId) != runId || State != MiliStateKind.Downloading) return;
        double p = Math.Clamp((double)downloaded / total, 0.0, 0.99);
        if (Math.Abs(p - DownloadProgress) >= 0.01)
        {
            DownloadProgress = p;
            StatusMessage = $"正在下载米粒离线语音… {(int)Math.Round(p * 100)}%";
            Notify();
        }
    }

    private void Notify() => StateChanged?.Invoke();
}

/// <summary>
/// Serialized native <see cref="MiliEngine"/> host and sentence-level WAV cache (24 kHz mono).
/// </summary>
public sealed class MiliEngineHost : IDisposable
{
    public const int SampleRate = 24_000;
    private const string CacheVersion = "mili-0_3_1-v1";
    private const long MaxCacheBytes = 120L * 1024L * 1024L;

    public static MiliEngineHost Instance { get; } = new();

    private readonly SemaphoreSlim _inferGate = new(1, 1);
    private string? _heldDir;
    private MiliEngine? _heldEngine;
    private int _writesSinceTrim;

    private MiliEngineHost() { }

    public void CloseSession()
    {
        _inferGate.Wait();
        try
        {
            if (_heldEngine is not null)
            {
                try { _heldEngine.Cancel(); } catch { }
                try { _heldEngine.Dispose(); } catch { }
                _heldEngine = null;
            }
            _heldDir = null;
        }
        finally { _inferGate.Release(); }
    }

    public void Dispose()
    {
        CloseSession();
        _inferGate.Dispose();
    }

    public async Task<byte[]?> SynthesizeWavAsync(
        MiliVoiceModel model,
        string dataDir,
        MiliVoiceSpec speaker,
        string text,
        CancellationToken ct = default)
    {
        string plain = CardVoiceEngine.PlainSpokenText(text);
        if (!plain.Any(char.IsLetterOrDigit)) return null;
        if (!model.IsReadyToSpeak) return null;

        string cachePath = GetCacheFilePath(dataDir, speaker.Id, plain);
        if (File.Exists(cachePath))
        {
            try
            {
                byte[] cached = await File.ReadAllBytesAsync(cachePath, ct).ConfigureAwait(false);
                if (cached.Length > 44)
                {
                    _ = Task.Run(() => { try { File.SetLastWriteTimeUtc(cachePath, DateTime.UtcNow); } catch { } });
                    return cached;
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        byte[]? synthesized = null;
        await _inferGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            synthesized = await Task.Run(() =>
            {
                ct.ThrowIfCancellationRequested();
                var engine = EnsureLoaded(model);
                if (engine is null) return null;

                using var registration = ct.Register(() =>
                {
                    try { engine.Cancel(); } catch { }
                });
                MiliAudio audio;
                try
                {
                    audio = engine.Synthesize(
                        voiceKey: speaker.VoiceKey,
                        text: plain,
                        speedScale: 1.0f,
                        seed: 0u);
                }
                catch (MiliException.Failed ex) when (ex.kind == MiliErrorKind.Cancelled || ct.IsCancellationRequested)
                {
                    throw new OperationCanceledException(ct);
                }

                ct.ThrowIfCancellationRequested();
                if (audio.Samples is null || audio.Samples.Length == 0) return null;
                int rate = audio.SampleRate > 0 ? (int)audio.SampleRate : SampleRate;
                return EncodeWavMono16(audio.Samples, rate);
            }, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { throw; }
        catch (UserFacingException) { throw; }
        catch when (ct.IsCancellationRequested) { throw new OperationCanceledException(ct); }
        finally { _inferGate.Release(); }

        ct.ThrowIfCancellationRequested();
        if (synthesized is not null)
        {
            byte[] toCache = synthesized;
            _ = Task.Run(() => TryWriteCache(cachePath, toCache));
        }
        return synthesized;
    }

    private MiliEngine? EnsureLoaded(MiliVoiceModel model)
    {
        string dir = model.ModelDir;
        if (_heldEngine is not null && string.Equals(_heldDir, dir, StringComparison.OrdinalIgnoreCase))
            return _heldEngine;
        if (!model.IsInstalled) return null;

        if (_heldEngine is not null)
        {
            try { _heldEngine.Cancel(); } catch { }
            try { _heldEngine.Dispose(); } catch { }
            _heldEngine = null;
        }
        _heldDir = null;

        var opened = MiliEngine.Open(bundleDir: dir);
        _heldEngine = opened;
        _heldDir = dir;
        return _heldEngine;
    }

    private static byte[] EncodeWavMono16(float[] samples, int sampleRate)
    {
        int dataBytes = samples.Length * 2;
        using var ms = new MemoryStream(44 + dataBytes);
        using var bw = new BinaryWriter(ms, Encoding.ASCII, leaveOpen: true);
        bw.Write("RIFF"u8);
        bw.Write(36 + dataBytes);
        bw.Write("WAVE"u8);
        bw.Write("fmt "u8);
        bw.Write(16);
        bw.Write((short)1);
        bw.Write((short)1);
        bw.Write(sampleRate);
        bw.Write(sampleRate * 2);
        bw.Write((short)2);
        bw.Write((short)16);
        bw.Write("data"u8);
        bw.Write(dataBytes);
        for (int i = 0; i < samples.Length; i++)
        {
            float clamped = Math.Clamp(samples[i], -1f, 1f);
            bw.Write((short)(clamped * 32767f));
        }
        return ms.ToArray();
    }

    private static string GetCacheFilePath(string dataDir, string voiceKey, string text)
    {
        byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes($"{CacheVersion}|{voiceKey}|{text}"));
        string hex = Convert.ToHexString(hash.AsSpan(0, 16)).ToLowerInvariant();
        return Path.Combine(dataDir, "cache", "mili", $"{hex}.wav");
    }

    private void TryWriteCache(string cachePath, byte[] wavBytes)
    {
        try
        {
            string? dir = Path.GetDirectoryName(cachePath);
            if (string.IsNullOrEmpty(dir)) return;
            Directory.CreateDirectory(dir);
            if (!File.Exists(cachePath))
            {
                string tmp = cachePath + ".tmp";
                File.WriteAllBytes(tmp, wavBytes);
                File.Move(tmp, cachePath, overwrite: true);
            }
            if (Interlocked.Increment(ref _writesSinceTrim) % 24 == 0)
            {
                TrimCacheFolder(dir, MaxCacheBytes);
            }
        }
        catch { }
    }

    private static void TrimCacheFolder(string dir, long maxBytes)
    {
        try
        {
            var files = new DirectoryInfo(dir).GetFiles("*.wav")
                .OrderByDescending(f => f.LastWriteTimeUtc)
                .ToArray();
            long acc = 0;
            foreach (var f in files)
            {
                acc += f.Length;
                if (acc > maxBytes)
                {
                    try { f.Delete(); } catch { }
                }
            }
        }
        catch { }
    }
}
