using System.Buffers.Binary;
using System.Runtime.InteropServices;
using Yuyue.Core;

namespace Yuyue.Speech;

public enum CohereStateKind
{
    Unsupported,
    Idle,
    Downloading,
    Ready,
    Failed,
}

public enum AsrModelTier
{
    Nano,
    Full,
}

public sealed record CohereTierSpec(
    AsrModelTier Tier,
    string FileName,
    string OfficialUrl,
    string HfUrl,
    string Digest,
    long Bytes,
    int TotalMb);

/// <summary>
/// Cross-platform offline ASR via <c>transcribe.cpp v0.6.0</c> + <c>Cohere Transcribe 2.0 Nano / Full (Q4_K_M)</c>.
/// Supports 14 languages with Vulkan / AVX2 GPU batch acceleration, optional Silero neural VAD (1.2 MB),
/// and optional NVIDIA Sortformer 4-speaker diarization (133 MB).
/// </summary>
public static class CohereListener
{
    public static readonly CohereTierSpec NanoSpec = new(
        AsrModelTier.Nano,
        "cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        "https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/main/cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        "ad4afeba0dd8b069d64edc4dc69e6f98d130052c7dca7f9ee978dfbf69501cea",
        334_728_224L,
        319);

    public static readonly CohereTierSpec FullSpec = new(
        AsrModelTier.Full,
        "cohere-transcribe-2.0-Q4_K_M.gguf",
        "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-Q4_K_M.gguf",
        "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf",
        "sha256:27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890",
        1_404_711_296L,
        1340);

    // Optional Silero neural VAD (1.2 MB, MIT)
    public const string VadFileName = "silero-vad-v6.2-F32.gguf";
    public const string VadUrl = "https://github.com/inokoru/yuyue/releases/download/models-1/silero-vad-v6.2-F32.gguf";
    public const string VadHfUrl = "https://huggingface.co/handy-computer/silero-vad-v6.2-gguf/resolve/main/silero-vad-v6.2-F32.gguf";
    public const string VadDigest = "sha256:0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6";
    public const long VadBytes = 1_241_056L;

    // Optional NVIDIA Sortformer 4-speaker diarizer (133 MB, NVIDIA Open Model License)
    public const string DiarizeFileName = "diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf";
    public const string DiarizeUrl = "https://github.com/inokoru/yuyue/releases/download/models-1/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf";
    public const string DiarizeHfUrl = "https://huggingface.co/handy-computer/diar_streaming_sortformer_4spk-v2.1-gguf/resolve/main/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf";
    public const string DiarizeDigest = "sha256:a5dacdc650790266c7a362e54e6bf51952015487edaa606c4e11632bc32442a9";
    public const long DiarizeBytes = 139_310_336L;

    public static readonly string[] AllManagedModelFiles =
    [
        NanoSpec.FileName,
        FullSpec.FileName,
        VadFileName,
        DiarizeFileName,
    ];

    private const double ChunkSeconds = 60.0;

    // Reference-counted session gate: `Dispose()` only runs when `_activeUses == 0`, preventing
    // use-after-dispose races and ensuring Windows memory-mapped handles close before `File.Delete`.
    private static readonly object Gate = new();
    private static readonly SemaphoreSlim DownloadLock = new(1, 1);
    private static readonly SemaphoreSlim VadDownloadLock = new(1, 1);
    private static readonly SemaphoreSlim DiarizeDownloadLock = new(1, 1);
    private static CancellationTokenSource? _downloadCts;
    private static CancellationTokenSource? _vadDownloadCts;
    private static CancellationTokenSource? _diarizeDownloadCts;
    private static (string Path, CohereTranscriber Session, string? VadPath)? _held;
    private static (string Path, CohereDiarizer Diarizer)? _heldDiarizer;
    private static readonly List<IDisposable> RetiredHandles = [];
    private static int _activeUses;
    private static bool _pendingUnload;
    private static bool? _cachedRuntime;
    private static AsrModelTier? _downloadingTier;

    private static readonly Lazy<HashSet<string>> SupportedLangs = new(() =>
    {
        try
        {
            return new HashSet<string>(YuyueCoreMethods.CohereAsrSupportedLanguages(), StringComparer.OrdinalIgnoreCase);
        }
        catch
        {
            return new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        }
    });

    public static CohereStateKind State { get; private set; } = CohereStateKind.Idle;
    public static AsrModelTier? DownloadingTier => _downloadingTier;
    public static bool IsDownloading(AsrModelTier tier) =>
        State == CohereStateKind.Downloading && _downloadCts is not null && _downloadingTier == tier;
    public static double DownloadProgress { get; private set; }
    public static string StatusMessage { get; private set; } = "";
    public static string? LastBackend { get; private set; }

    public static CohereStateKind VadState { get; private set; } = CohereStateKind.Idle;
    public static double VadDownloadProgress { get; private set; }

    public static CohereStateKind DiarizeState { get; private set; } = CohereStateKind.Idle;
    public static double DiarizeDownloadProgress { get; private set; }

    public static event Action? StateChanged;

    public static string HintDir => AppContext.BaseDirectory;

    public static bool FullTierSupported =>
        IsArchSupported && GC.GetGCMemoryInfo().TotalAvailableMemoryBytes >= 8_000_000_000L;

    public static CohereTierSpec RawSpec(AsrModelTier tier) =>
        tier == AsrModelTier.Full ? FullSpec : NanoSpec;

    public static CohereTierSpec SpecFor(AsrModelTier tier) =>
        tier == AsrModelTier.Full && FullTierSupported ? FullSpec : NanoSpec;

    public static AsrModelTier ParseTier(string? raw) =>
        string.Equals(raw?.Trim(), "full", StringComparison.OrdinalIgnoreCase) && FullTierSupported
            ? AsrModelTier.Full
            : AsrModelTier.Nano;

    public static AsrModelTier ActiveTier(LibraryService? library = null) =>
        ParseTier(library?.Prefs.AsrModelTier ?? App.CurrentApp?.Library?.Prefs.AsrModelTier);

    public static string ModelPath(string dataDir, AsrModelTier? tier = null) =>
        Path.Combine(dataDir, "models", (tier is { } explicitTier ? RawSpec(explicitTier) : SpecFor(ActiveTier())).FileName);

    public static string PartPath(string dataDir, AsrModelTier? tier = null) =>
        Path.Combine(dataDir, "models", $".{(tier is { } explicitTier ? RawSpec(explicitTier) : SpecFor(ActiveTier())).FileName}.part");

    public static long InstalledTotalBytes(string dataDir)
    {
        long total = 0;
        string modelsDir = Path.Combine(dataDir, "models");
        foreach (string file in AllManagedModelFiles)
        {
            string p = Path.Combine(modelsDir, file);
            try { if (File.Exists(p)) total += new FileInfo(p).Length; } catch { }
        }
        return total;
    }

    public static void DeleteAllManagedModels(string dataDir)
    {
        CancelDownload();
        try { _vadDownloadCts?.Cancel(); } catch { }
        try { _diarizeDownloadCts?.Cancel(); } catch { }
        CancelAndUnloadAllSync();
        LastBackend = null;
        string modelsDir = Path.Combine(dataDir, "models");
        foreach (string file in AllManagedModelFiles)
        {
            string p = Path.Combine(modelsDir, file);
            string part = Path.Combine(modelsDir, $".{file}.part");
            try { if (File.Exists(p)) File.Delete(p); } catch { }
            try { if (File.Exists(part)) File.Delete(part); } catch { }
        }
        RefreshState(dataDir);
    }

    public static string VadPath(string dataDir) => Path.Combine(dataDir, "models", VadFileName);
    public static string VadPartPath(string dataDir) => Path.Combine(dataDir, "models", $".{VadFileName}.part");

    public static string DiarizePath(string dataDir) => Path.Combine(dataDir, "models", DiarizeFileName);
    public static string DiarizePartPath(string dataDir) => Path.Combine(dataDir, "models", $".{DiarizeFileName}.part");

    public static bool IsArchSupported =>
        RuntimeInformation.ProcessArchitecture == Architecture.X64;

    public static bool RuntimeAvailable()
    {
        if (!IsArchSupported) return false;
        if (_cachedRuntime is { } cached) return cached;
        try
        {
            bool ok = YuyueCoreMethods.CohereAsrRuntimeAvailable(HintDir);
            _cachedRuntime = ok;
            return ok;
        }
        catch
        {
            return false;
        }
    }

    public static string NormalizeRequestLanguage(string? raw)
    {
        string trimmed = (raw ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed) || string.Equals(trimmed, "auto", StringComparison.OrdinalIgnoreCase))
            return "auto";
        int sep = trimmed.IndexOfAny(['-', '_']);
        string primary = (sep > 0 ? trimmed[..sep] : trimmed).ToLowerInvariant();
        return primary;
    }

    public static bool SupportsLanguage(string? language)
    {
        string trimmed = (language ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed) || string.Equals(trimmed, "auto", StringComparison.OrdinalIgnoreCase))
            return true;
        int sep = trimmed.IndexOfAny(['-', '_']);
        string primary = sep > 0 ? trimmed[..sep] : trimmed;
        return SupportedLangs.Value.Contains(primary);
    }

    public static bool IsInstalled(string dataDir, AsrModelTier? tier = null) =>
        File.Exists(ModelPath(dataDir, tier));

    public static bool IsAnyTierInstalled(string dataDir) =>
        File.Exists(ModelPath(dataDir, AsrModelTier.Nano)) || File.Exists(ModelPath(dataDir, AsrModelTier.Full));

    public static bool IsVadInstalled(string dataDir) => File.Exists(VadPath(dataDir));
    public static bool IsDiarizeInstalled(string dataDir) => File.Exists(DiarizePath(dataDir));

    /// <summary>Resolves the active installed tier file, preferring the configured tier and falling back to the other installed tier.</summary>
    public static string? ResolveInstalledModelPath(string dataDir, AsrModelTier? preferredTier = null)
    {
        var pref = preferredTier ?? ActiveTier();
        string p1 = ModelPath(dataDir, pref);
        if (File.Exists(p1)) return p1;
        var alt = pref == AsrModelTier.Full ? AsrModelTier.Nano : AsrModelTier.Full;
        string p2 = ModelPath(dataDir, alt);
        return File.Exists(p2) ? p2 : null;
    }

    public static bool ShouldUse(LibraryService library, string? language) =>
        ResolveInstalledModelPath(library.DataDir, ActiveTier(library)) is not null
        && RuntimeAvailable()
        && SupportsLanguage(language);

    public static bool WillDownloadCohere(LibraryService library, string? language) =>
        RuntimeAvailable()
        && SupportsLanguage(language)
        && ResolveInstalledModelPath(library.DataDir, ActiveTier(library)) is null;

    public static void RefreshState(string dataDir, AsrModelTier? tier = null)
    {
        var spec = SpecFor(tier ?? ActiveTier());
        if (!(State == CohereStateKind.Downloading && _downloadCts is not null))
        {
            if (!RuntimeAvailable())
            {
                State = CohereStateKind.Unsupported;
                StatusMessage = L10n.T("当前设备暂不支持离线语音识别引擎");
            }
            else if (IsInstalled(dataDir, spec.Tier))
            {
                State = CohereStateKind.Ready;
                StatusMessage = $"{L10n.T("已就绪")}（约 {spec.TotalMb} MB）";
            }
            else
            {
                State = CohereStateKind.Idle;
                StatusMessage = "";
            }
        }

        if (!(VadState == CohereStateKind.Downloading && _vadDownloadCts is not null))
        {
            VadState = !RuntimeAvailable()
                ? CohereStateKind.Unsupported
                : IsVadInstalled(dataDir) ? CohereStateKind.Ready : CohereStateKind.Idle;
        }

        if (!(DiarizeState == CohereStateKind.Downloading && _diarizeDownloadCts is not null))
        {
            DiarizeState = !RuntimeAvailable()
                ? CohereStateKind.Unsupported
                : IsDiarizeInstalled(dataDir) ? CohereStateKind.Ready : CohereStateKind.Idle;
        }

        StateChanged?.Invoke();
    }

    public static async Task DownloadAsync(string dataDir, AsrModelTier? tier = null)
    {
        var spec = SpecFor(tier ?? ActiveTier());
        if (!RuntimeAvailable())
        {
            State = CohereStateKind.Unsupported;
            StateChanged?.Invoke();
            return;
        }
        if (_downloadCts is not null) return;
        if (IsInstalled(dataDir, spec.Tier))
        {
            RefreshState(dataDir, spec.Tier);
            return;
        }

        var cts = new CancellationTokenSource();
        _downloadCts = cts;
        _downloadingTier = spec.Tier;
        DownloadProgress = 0;
        State = CohereStateKind.Downloading;
        StatusMessage = L10n.Tr(
            $"正在准备下载 {(spec.Tier == AsrModelTier.Full ? "Cohere Transcribe 2.0 Full" : "Cohere Transcribe 2.0 Nano")}…",
            $"Preparing to download {(spec.Tier == AsrModelTier.Full ? "Cohere Transcribe 2.0 Full" : "Cohere Transcribe 2.0 Nano")}…");
        StateChanged?.Invoke();

        try
        {
            await EnsureAsync(
                dataDir,
                frac =>
                {
                    DownloadProgress = frac;
                    StatusMessage = $"{L10n.T("下载中")} {(int)Math.Round(frac * 100)}%";
                    StateChanged?.Invoke();
                },
                cts.Token,
                spec.Tier);
            DownloadProgress = 1;
            State = IsInstalled(dataDir, spec.Tier) ? CohereStateKind.Ready : CohereStateKind.Failed;
            StatusMessage = State == CohereStateKind.Ready ? $"{L10n.T("已就绪")}（约 {spec.TotalMb} MB）" : L10n.T("下载未能完成");
        }
        catch (OperationCanceledException)
        {
            StatusMessage = "";
            if (ReferenceEquals(_downloadCts, cts))
            {
                _downloadCts = null;
                _downloadingTier = null;
            }
            RefreshState(dataDir, spec.Tier);
            return;
        }
        catch (Exception ex)
        {
            State = CohereStateKind.Failed;
            StatusMessage = UserErrorFormatter.Format(ex, "离线语音识别模型下载失败，请检查网络后重试");
        }
        finally
        {
            if (ReferenceEquals(_downloadCts, cts))
            {
                _downloadCts = null;
                _downloadingTier = null;
            }
            cts.Dispose();
        }
        StateChanged?.Invoke();
    }

    public static void CancelDownload()
    {
        try { _downloadCts?.Cancel(); } catch { }
    }

    public static async Task DownloadVadAsync(string dataDir)
    {
        if (!RuntimeAvailable() || _vadDownloadCts is not null) return;
        if (IsVadInstalled(dataDir)) { RefreshState(dataDir); return; }

        var cts = new CancellationTokenSource();
        _vadDownloadCts = cts;
        VadDownloadProgress = 0;
        VadState = CohereStateKind.Downloading;
        StateChanged?.Invoke();

        try
        {
            await EnsureVadAsync(dataDir, frac =>
            {
                VadDownloadProgress = frac;
                StateChanged?.Invoke();
            }, cts.Token);
            VadDownloadProgress = 1;
            VadState = IsVadInstalled(dataDir) ? CohereStateKind.Ready : CohereStateKind.Failed;
        }
        catch (OperationCanceledException)
        {
            RefreshState(dataDir);
            return;
        }
        catch
        {
            VadState = CohereStateKind.Failed;
        }
        finally
        {
            if (ReferenceEquals(_vadDownloadCts, cts)) _vadDownloadCts = null;
            cts.Dispose();
        }
        StateChanged?.Invoke();
    }

    public static async Task DownloadDiarizeAsync(string dataDir)
    {
        if (!RuntimeAvailable() || _diarizeDownloadCts is not null) return;
        if (IsDiarizeInstalled(dataDir)) { RefreshState(dataDir); return; }

        var cts = new CancellationTokenSource();
        _diarizeDownloadCts = cts;
        DiarizeDownloadProgress = 0;
        DiarizeState = CohereStateKind.Downloading;
        StateChanged?.Invoke();

        try
        {
            await EnsureDiarizeAsync(dataDir, frac =>
            {
                DiarizeDownloadProgress = frac;
                StateChanged?.Invoke();
            }, cts.Token);
            DiarizeDownloadProgress = 1;
            DiarizeState = IsDiarizeInstalled(dataDir) ? CohereStateKind.Ready : CohereStateKind.Failed;
        }
        catch (OperationCanceledException)
        {
            RefreshState(dataDir);
            return;
        }
        catch
        {
            DiarizeState = CohereStateKind.Failed;
        }
        finally
        {
            if (ReferenceEquals(_diarizeDownloadCts, cts)) _diarizeDownloadCts = null;
            cts.Dispose();
        }
        StateChanged?.Invoke();
    }

    private static List<IDisposable> DrainRetiredLocked()
    {
        if (RetiredHandles.Count == 0) return [];
        var list = new List<IDisposable>(RetiredHandles);
        RetiredHandles.Clear();
        return list;
    }

    private static void DisposeAllSafe(IEnumerable<IDisposable> items)
    {
        foreach (var item in items)
        {
            try { item.Dispose(); } catch { }
        }
    }

    public static void Unload()
    {
        CohereTranscriber? toDispose = null;
        CohereDiarizer? diarToDispose = null;
        List<IDisposable> retired = [];
        lock (Gate)
        {
            if (_activeUses > 0)
            {
                _pendingUnload = true;
            }
            else
            {
                _pendingUnload = false;
                if (_held is { } held)
                {
                    toDispose = held.Session;
                    _held = null;
                }
                if (_heldDiarizer is { } dHeld)
                {
                    diarToDispose = dHeld.Diarizer;
                    _heldDiarizer = null;
                }
                retired = DrainRetiredLocked();
            }
        }
        if (toDispose is not null) { try { toDispose.Dispose(); } catch { } }
        if (diarToDispose is not null) { try { diarToDispose.Dispose(); } catch { } }
        DisposeAllSafe(retired);
    }

    private static void CancelAndUnloadAllSync()
    {
        CohereTranscriber? activeToCancel = null;
        CohereDiarizer? diarToCancel = null;
        CohereTranscriber? toDispose = null;
        CohereDiarizer? diarToDispose = null;
        List<IDisposable> retired = [];
        lock (Gate)
        {
            _pendingUnload = true;
            if (_held is { } held) activeToCancel = held.Session;
            if (_heldDiarizer is { } dHeld) diarToCancel = dHeld.Diarizer;
        }
        if (activeToCancel is not null) { try { activeToCancel.Cancel(); } catch { } }
        if (diarToCancel is not null) { try { diarToCancel.Cancel(); } catch { } }
        lock (Gate)
        {
            var deadline = Environment.TickCount64 + 3000;
            while (_activeUses > 0)
            {
                int remaining = (int)Math.Max(0, deadline - Environment.TickCount64);
                if (remaining <= 0) break;
                Monitor.Wait(Gate, remaining);
            }
            if (_activeUses == 0)
            {
                _pendingUnload = false;
                if (_held is { } held) { toDispose = held.Session; _held = null; }
                if (_heldDiarizer is { } dHeld) { diarToDispose = dHeld.Diarizer; _heldDiarizer = null; }
                retired = DrainRetiredLocked();
            }
        }
        if (toDispose is not null) { try { toDispose.Dispose(); } catch { } }
        if (diarToDispose is not null) { try { diarToDispose.Dispose(); } catch { } }
        DisposeAllSafe(retired);
    }

    public static void DeleteModel(string dataDir, AsrModelTier? tier = null)
    {
        CancelDownload();
        CancelAndUnloadAllSync();
        LastBackend = null;
        AsrModelTier[] targets = tier is { } single ? [single] : [AsrModelTier.Nano, AsrModelTier.Full];
        foreach (var t in targets)
        {
            try { if (File.Exists(ModelPath(dataDir, t))) File.Delete(ModelPath(dataDir, t)); } catch { }
            try { if (File.Exists(PartPath(dataDir, t))) File.Delete(PartPath(dataDir, t)); } catch { }
        }
        RefreshState(dataDir);
    }

    public static void DeleteVad(string dataDir)
    {
        try { _vadDownloadCts?.Cancel(); } catch { }
        CancelAndUnloadAllSync();
        try { if (File.Exists(VadPath(dataDir))) File.Delete(VadPath(dataDir)); } catch { }
        try { if (File.Exists(VadPartPath(dataDir))) File.Delete(VadPartPath(dataDir)); } catch { }
        RefreshState(dataDir);
    }

    public static void DeleteDiarize(string dataDir)
    {
        try { _diarizeDownloadCts?.Cancel(); } catch { }
        CancelAndUnloadAllSync();
        try { if (File.Exists(DiarizePath(dataDir))) File.Delete(DiarizePath(dataDir)); } catch { }
        try { if (File.Exists(DiarizePartPath(dataDir))) File.Delete(DiarizePartPath(dataDir)); } catch { }
        RefreshState(dataDir);
    }

    private static async Task DownloadAssetAsync(
        string dataDir,
        string fileName,
        string officialUrl,
        string hfUrl,
        long expectedBytes,
        string digest,
        SemaphoreSlim gate,
        Action<double>? onProgress,
        CancellationToken ct)
    {
        if (!RuntimeAvailable())
            throw new PlatformNotSupportedException("当前设备暂不支持该高精度识别引擎");

        string modelsDir = Path.Combine(dataDir, "models");
        string target = Path.Combine(modelsDir, fileName);
        if (File.Exists(target))
        {
            onProgress?.Invoke(1.0);
            return;
        }

        await gate.WaitAsync(ct);
        try
        {
            if (File.Exists(target))
            {
                onProgress?.Invoke(1.0);
                return;
            }
            Directory.CreateDirectory(modelsDir);
            string part = Path.Combine(modelsDir, $".{fileName}.part");
            long existingPart = File.Exists(part) ? new FileInfo(part).Length : 0L;

            try
            {
                string? root = Path.GetPathRoot(Path.GetFullPath(modelsDir));
                if (!string.IsNullOrEmpty(root))
                {
                    var drive = new DriveInfo(root);
                    long requiredBytes = expectedBytes + 64L * 1024L * 1024L;
                    if (drive.IsReady && drive.AvailableFreeSpace + existingPart < requiredBytes)
                        throw new IOException($"磁盘可用空间不足，下载 {fileName} 需要约 {Math.Max(1, (int)(requiredBytes / (1024 * 1024)))} MB 空间。");
                }
            }
            catch (IOException) { throw; }
            catch { }

            List<string> urls = ModelDownload.CandidateUrls(fileName, officialUrl);
            foreach (string fallback in ModelDownload.HuggingFaceFallbackUrls(hfUrl))
            {
                if (!urls.Contains(fallback, StringComparer.Ordinal))
                    urls.Add(fallback);
            }

            await ModelDownload.DownloadWithResumeAsync(
                urls,
                part,
                expectedBytes,
                digest,
                (done, total) =>
                {
                    long denom = Math.Max(total, Math.Max(expectedBytes, 1L));
                    onProgress?.Invoke(Math.Clamp(done / (double)denom, 0.0, 1.0));
                },
                ct);

            File.Move(part, target, overwrite: true);
            onProgress?.Invoke(1.0);
        }
        finally
        {
            gate.Release();
        }
    }

    public static async Task EnsureAsync(string dataDir, Action<double>? onProgress, CancellationToken ct, AsrModelTier? tier = null)
    {
        var spec = SpecFor(tier ?? ActiveTier());
        await DownloadAssetAsync(dataDir, spec.FileName, spec.OfficialUrl, spec.HfUrl, spec.Bytes, spec.Digest, DownloadLock, onProgress, ct);
        // Bundle the tiny 1.2 MB Silero neural VAD automatically (matches Apple & Android).
        if (!IsVadInstalled(dataDir))
        {
            try { await EnsureVadAsync(dataDir, null, ct); }
            catch (OperationCanceledException) { throw; }
            catch { }
        }
        if (_downloadCts is null)
            RefreshState(dataDir, spec.Tier);
    }

    public static async Task EnsureVadAsync(string dataDir, Action<double>? onProgress, CancellationToken ct)
    {
        await DownloadAssetAsync(dataDir, VadFileName, VadUrl, VadHfUrl, VadBytes, VadDigest, VadDownloadLock, onProgress, ct);
        if (_vadDownloadCts is null)
            RefreshState(dataDir);
    }

    public static async Task EnsureDiarizeAsync(string dataDir, Action<double>? onProgress, CancellationToken ct)
    {
        await DownloadAssetAsync(dataDir, DiarizeFileName, DiarizeUrl, DiarizeHfUrl, DiarizeBytes, DiarizeDigest, DiarizeDownloadLock, onProgress, ct);
        if (_diarizeDownloadCts is null)
            RefreshState(dataDir);
    }

    private static CohereTranscriber AcquireSession(string dataDir, AsrModelTier? tier = null)
    {
        string modelPath = ResolveInstalledModelPath(dataDir, tier) ?? ModelPath(dataDir, tier);
        string? vadPath = IsVadInstalled(dataDir) ? VadPath(dataDir) : null;
        CohereTranscriber? session = null;
        lock (Gate)
        {
            if (_held is { } held
                && string.Equals(held.Path, modelPath, StringComparison.OrdinalIgnoreCase)
                && string.Equals(held.VadPath, vadPath, StringComparison.OrdinalIgnoreCase))
            {
                _activeUses++;
                _pendingUnload = false;
                session = held.Session;
            }
        }

        if (session is null)
        {
            // Open native model handle OUTSIDE Gate so concurrent callers/cancellations never block on model load.
            var fresh = CohereTranscriber.Open(modelPath, AsrBackendPreference.Auto, 0u, HintDir);
            if (!string.IsNullOrEmpty(vadPath))
            {
                try { fresh.AttachVadModel(vadPath); } catch { }
            }

            CohereTranscriber? redundantToDispose = null;
            CohereTranscriber? oldToDispose = null;
            lock (Gate)
            {
                if (_held is { } held
                    && string.Equals(held.Path, modelPath, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(held.VadPath, vadPath, StringComparison.OrdinalIgnoreCase))
                {
                    _activeUses++;
                    _pendingUnload = false;
                    session = held.Session;
                    redundantToDispose = fresh;
                }
                else
                {
                    if (_held is { } old)
                    {
                        if (_activeUses == 0) oldToDispose = old.Session;
                        else RetiredHandles.Add(old.Session);
                    }
                    _held = (modelPath, fresh, vadPath);
                    _activeUses++;
                    _pendingUnload = false;
                    session = fresh;
                }
            }
            if (redundantToDispose is not null) { try { redundantToDispose.Dispose(); } catch { } }
            if (oldToDispose is not null) { try { oldToDispose.Dispose(); } catch { } }
        }

        try
        {
            string backend = (session.ActiveBackend() ?? "").Trim();
            if (!string.IsNullOrEmpty(backend) && !string.Equals(LastBackend, backend, StringComparison.Ordinal))
            {
                LastBackend = backend;
                StateChanged?.Invoke();
            }
        }
        catch { }
        return session;
    }

    private static CohereDiarizer AcquireDiarizer(string dataDir)
    {
        string path = DiarizePath(dataDir);
        CohereDiarizer? diarizer = null;
        lock (Gate)
        {
            if (_heldDiarizer is { } held && string.Equals(held.Path, path, StringComparison.OrdinalIgnoreCase))
            {
                _activeUses++;
                _pendingUnload = false;
                diarizer = held.Diarizer;
            }
        }

        if (diarizer is null)
        {
            var fresh = CohereDiarizer.Open(path, AsrBackendPreference.Auto, 0u, HintDir);
            CohereDiarizer? redundantToDispose = null;
            CohereDiarizer? oldToDispose = null;
            lock (Gate)
            {
                if (_heldDiarizer is { } held && string.Equals(held.Path, path, StringComparison.OrdinalIgnoreCase))
                {
                    _activeUses++;
                    _pendingUnload = false;
                    diarizer = held.Diarizer;
                    redundantToDispose = fresh;
                }
                else
                {
                    if (_heldDiarizer is { } old)
                    {
                        if (_activeUses == 0) oldToDispose = old.Diarizer;
                        else RetiredHandles.Add(old.Diarizer);
                    }
                    _heldDiarizer = (path, fresh);
                    _activeUses++;
                    _pendingUnload = false;
                    diarizer = fresh;
                }
            }
            if (redundantToDispose is not null) { try { redundantToDispose.Dispose(); } catch { } }
            if (oldToDispose is not null) { try { oldToDispose.Dispose(); } catch { } }
        }

        return diarizer;
    }

    private static void ReleaseSession()
    {
        CohereTranscriber? toDispose = null;
        CohereDiarizer? diarToDispose = null;
        List<IDisposable> retired = [];
        lock (Gate)
        {
            _activeUses = Math.Max(0, _activeUses - 1);
            if (_activeUses == 0)
            {
                if (_pendingUnload)
                {
                    _pendingUnload = false;
                    if (_held is { } held) { toDispose = held.Session; _held = null; }
                    if (_heldDiarizer is { } dHeld) { diarToDispose = dHeld.Diarizer; _heldDiarizer = null; }
                }
                retired = DrainRetiredLocked();
                Monitor.PulseAll(Gate);
            }
        }
        if (toDispose is not null) { try { toDispose.Dispose(); } catch { } }
        if (diarToDispose is not null) { try { diarToDispose.Dispose(); } catch { } }
        DisposeAllSafe(retired);
    }

    internal static async Task<AsrTranscriptResult?> TranscribePcm16kWavRangeDetailedAsync(
        string dataDir,
        string wavPath,
        Aligner.WavInfo info,
        double fromSec,
        double toSec,
        string? language,
        double globalOffsetSec,
        bool cleanMode,
        bool vadSplit,
        Action<double>? onLocalSecondsDone,
        CancellationToken ct)
    {
        if (ResolveInstalledModelPath(dataDir) is null || !RuntimeAvailable() || !SupportsLanguage(language))
            return null;

        return await Task.Run(() =>
        {
            int rate = info.SampleRate;
            long totalSamples = info.SampleCount;
            if (totalSamples <= 0 || rate <= 0)
                return new AsrTranscriptResult([], null);

            long startSample = Math.Clamp((long)(Math.Max(0.0, fromSec) * rate), 0L, totalSamples);
            long stopSample = toSec > 0.0
                ? Math.Clamp((long)(toSec * rate), startSample, totalSamples)
                : totalSamples;
            if (stopSample <= startSample)
                return new AsrTranscriptResult([], null);

            var session = AcquireSession(dataDir);
            try
            {
                var style = cleanMode ? AsrTranscriptStyle.Clean : AsrTranscriptStyle.Verbatim;
                string? langArg = string.IsNullOrWhiteSpace(language) || string.Equals(language.Trim(), "auto", StringComparison.OrdinalIgnoreCase)
                    ? null
                    : language.Trim();

                using var reg = ct.Register(() => { try { session.Cancel(); } catch { } });

                int maxChunkSamples = (int)(ChunkSeconds * rate);
                var outWords = new List<HeardWord>();
                var langVotes = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                using var fs = new FileStream(wavPath, FileMode.Open, FileAccess.Read, FileShare.Read);

                long pos = startSample;
                byte[] rawBuf = new byte[maxChunkSamples * 2];
                while (pos < stopSample)
                {
                    ct.ThrowIfCancellationRequested();
                    int want = (int)Math.Min(maxChunkSamples, stopSample - pos);
                    fs.Seek(info.DataOffset + pos * 2L, SeekOrigin.Begin);
                    int bytesRead = ReadExact(fs, rawBuf, want * 2);
                    int gotSamples = bytesRead / 2;
                    if (gotSamples <= 0) break;

                    float[] chunk = new float[gotSamples];
                    for (int i = 0; i < gotSamples; i++)
                    {
                        short s = BinaryPrimitives.ReadInt16LittleEndian(rawBuf.AsSpan(i * 2, 2));
                        chunk[i] = s / 32768f;
                    }

                    try
                    {
                        var res = session.TranscribeSamplesDetailed(
                            chunk,
                            (uint)rate,
                            langArg,
                            style,
                            globalOffsetSec + pos / (double)rate,
                            true,
                            vadSplit);
                        outWords.AddRange(res.Words);
                        if (!string.IsNullOrWhiteSpace(res.DetectedLanguage))
                        {
                            string det = res.DetectedLanguage.Trim();
                            langVotes[det] = langVotes.GetValueOrDefault(det) + Math.Max(1, res.Words.Length);
                        }
                    }
                    catch (AsrException.Failed ex) when (ex.kind == AsrErrorKind.Aborted || ct.IsCancellationRequested)
                    {
                        throw new OperationCanceledException(ct);
                    }

                    pos += gotSamples;
                    onLocalSecondsDone?.Invoke(pos / (double)rate);
                }

                string? dominantLang = langVotes.Count > 0
                    ? langVotes.OrderByDescending(kv => kv.Value).First().Key
                    : langArg;
                return new AsrTranscriptResult(outWords.ToArray(), dominantLang);
            }
            finally
            {
                ReleaseSession();
            }
        }, ct);
    }

    internal static async Task<HeardWord[]?> TranscribePcm16kWavAsync(
        string dataDir,
        string wavPath,
        Aligner.WavInfo info,
        string? language,
        double globalOffsetSec,
        bool cleanMode,
        bool vadSplit,
        Action<double>? onLocalSecondsDone,
        CancellationToken ct)
    {
        var res = await TranscribePcm16kWavRangeDetailedAsync(
            dataDir, wavPath, info, 0.0, 0.0, language, globalOffsetSec, cleanMode, vadSplit, onLocalSecondsDone, ct);
        return res?.Words;
    }

    internal static async Task<SpeakerTurn[]> DiarizePcm16kWavRangeAsync(
        string dataDir,
        string wavPath,
        Aligner.WavInfo info,
        double fromSec,
        double toSec,
        double globalOffsetSec,
        CancellationToken ct)
    {
        if (!IsDiarizeInstalled(dataDir) || !RuntimeAvailable())
            return [];

        return await Task.Run(() =>
        {
            int rate = info.SampleRate;
            long totalSamples = info.SampleCount;
            if (totalSamples <= 0 || rate <= 0) return Array.Empty<SpeakerTurn>();

            long startSample = Math.Clamp((long)(Math.Max(0.0, fromSec) * rate), 0L, totalSamples);
            long stopSample = toSec > 0.0
                ? Math.Clamp((long)(toSec * rate), startSample, totalSamples)
                : totalSamples;
            if (stopSample <= startSample) return Array.Empty<SpeakerTurn>();

            var diarizer = AcquireDiarizer(dataDir);
            try
            {
                using var reg = ct.Register(() => { try { diarizer.Cancel(); } catch { } });
                // Feed the full requested range in a single streaming Sortformer call so speaker IDs
                // remain continuous and never flip across arbitrary slice boundaries.
                long maxAllowedSamples = (long)rate * 4L * 3600L; // 4-hour safety cap
                long rangeSamples = Math.Min(stopSample - startSample, maxAllowedSamples);
                if (rangeSamples <= 0) return Array.Empty<SpeakerTurn>();

                float[] allSamples = new float[rangeSamples];
                using var fs = new FileStream(wavPath, FileMode.Open, FileAccess.Read, FileShare.Read);
                fs.Seek(info.DataOffset + startSample * 2L, SeekOrigin.Begin);
                const int ioBufSamples = 65536;
                byte[] ioBuf = new byte[ioBufSamples * 2];
                long filled = 0;
                while (filled < rangeSamples)
                {
                    ct.ThrowIfCancellationRequested();
                    int want = (int)Math.Min(ioBufSamples, rangeSamples - filled);
                    int bytesRead = ReadExact(fs, ioBuf, want * 2);
                    int got = bytesRead / 2;
                    if (got <= 0) break;
                    for (int i = 0; i < got; i++)
                    {
                        short s = BinaryPrimitives.ReadInt16LittleEndian(ioBuf.AsSpan(i * 2, 2));
                        allSamples[filled + i] = s / 32768f;
                    }
                    filled += got;
                }
                if (filled <= 0) return Array.Empty<SpeakerTurn>();
                if (filled < allSamples.Length) Array.Resize(ref allSamples, (int)filled);

                try
                {
                    return diarizer.DiarizeSamples(allSamples, (uint)rate, globalOffsetSec + startSample / (double)rate);
                }
                catch (AsrException.Failed ex) when (ex.kind == AsrErrorKind.Aborted || ct.IsCancellationRequested)
                {
                    throw new OperationCanceledException(ct);
                }
            }
            finally
            {
                ReleaseSession();
            }
        }, ct);
    }

    public static async Task<AsrTranscriptResult?> TranscribeBufferDetailedAsync(
        string dataDir,
        float[] samples,
        int sampleRate,
        string? language,
        AsrTranscriptStyle style,
        bool wordTimestamps,
        bool vadSplit,
        CancellationToken ct = default)
    {
        if (samples.Length == 0 || sampleRate <= 0 || ResolveInstalledModelPath(dataDir) is null || !RuntimeAvailable() || !SupportsLanguage(language))
            return null;

        return await Task.Run(() =>
        {
            var session = AcquireSession(dataDir);
            try
            {
                string? langArg = string.IsNullOrWhiteSpace(language) || string.Equals(language.Trim(), "auto", StringComparison.OrdinalIgnoreCase)
                    ? null
                    : language.Trim();
                using var reg = ct.Register(() => { try { session.Cancel(); } catch { } });
                return session.TranscribeSamplesDetailed(
                    samples,
                    (uint)sampleRate,
                    langArg,
                    style,
                    0.0,
                    wordTimestamps,
                    vadSplit);
            }
            catch (AsrException.Failed ex) when (ex.kind == AsrErrorKind.Aborted || ct.IsCancellationRequested)
            {
                throw new OperationCanceledException(ct);
            }
            finally
            {
                ReleaseSession();
            }
        }, ct);
    }

    public static async Task<string?> TranscribeBufferTextAsync(
        string dataDir,
        float[] samples,
        int sampleRate,
        string? language,
        AsrTranscriptStyle style = AsrTranscriptStyle.Clean,
        CancellationToken ct = default)
    {
        var res = await TranscribeBufferDetailedAsync(
            dataDir,
            samples,
            sampleRate,
            language,
            style,
            wordTimestamps: false,
            vadSplit: style == AsrTranscriptStyle.Clean,
            ct: ct);
        if (res is null || res.Words.Length == 0) return null;
        string effLang = (res.DetectedLanguage ?? language ?? "").Trim().ToLowerInvariant();
        bool unspaced = effLang.StartsWith("zh") || effLang.StartsWith("ja") || effLang.StartsWith("yue");
        string joined = string.Join(unspaced ? "" : " ", res.Words.Select(w => (w.Text ?? "").Trim()).Where(s => s.Length > 0)).Trim();
        return string.IsNullOrWhiteSpace(joined) ? null : joined;
    }

    private static int ReadExact(Stream s, byte[] buf, int count)
    {
        int done = 0;
        while (done < count)
        {
            int r = s.Read(buf, done, count - done);
            if (r <= 0) break;
            done += r;
        }
        return done;
    }
}
