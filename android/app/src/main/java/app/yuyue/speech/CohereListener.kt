package app.yuyue.speech

import android.app.ActivityManager
import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.AsrBackendPreference
import uniffi.yuyue_core.AsrErrorKind
import uniffi.yuyue_core.AsrException
import uniffi.yuyue_core.AsrTranscriptResult
import uniffi.yuyue_core.AsrTranscriptStyle
import uniffi.yuyue_core.CohereDiarizer
import uniffi.yuyue_core.CohereTranscriber
import uniffi.yuyue_core.HeardWord
import uniffi.yuyue_core.SpeakerTurn
import uniffi.yuyue_core.cohereAsrRuntimeAvailable
import uniffi.yuyue_core.cohereAsrSupportedLanguages
import java.io.File
import kotlin.coroutines.coroutineContext
import kotlin.math.roundToInt

enum class AsrModelTier(
    val key: String,
    val fileName: String,
    val officialUrl: String,
    val hfUrl: String,
    val digest: String,
    val bytes: Long,
    val totalMb: Long,
) {
    NANO(
        key = "nano",
        fileName = "cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        officialUrl = "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        hfUrl = "https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/main/cohere-transcribe-2.0-nano-Q4_K_M.gguf",
        digest = "ad4afeba0dd8b069d64edc4dc69e6f98d130052c7dca7f9ee978dfbf69501cea",
        bytes = 334_728_224L,
        totalMb = 319L,
    ),
    FULL(
        key = "full",
        fileName = "cohere-transcribe-2.0-Q4_K_M.gguf",
        officialUrl = "https://github.com/inokoru/yuyue/releases/download/models-1/cohere-transcribe-2.0-Q4_K_M.gguf",
        hfUrl = "https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf/resolve/main/cohere-transcribe-2.0-Q4_K_M.gguf",
        digest = "sha256:27ce7f9d9a69bf00353e8d69a17a4a79f070fad993a3e836ab76514589da8890",
        bytes = 1_404_711_296L,
        totalMb = 1340L,
    );

    companion object {
        fun parse(raw: String?): AsrModelTier =
            entries.firstOrNull { it.key == raw } ?: NANO
    }
}

/**
 * 基于 `transcribe.cpp v0.6.0` + `Cohere Transcribe 2.0 Nano / Full (Q4_K_M)` 的本机离线语音识别，
 * 支持可选 Silero 神经 VAD（1.2 MB）与 Sortformer 4 人说话人分离（133 MB）。
 */
object CohereListener {
    const val FILE = "cohere-transcribe-2.0-nano-Q4_K_M.gguf"
    const val FULL_FILE = "cohere-transcribe-2.0-Q4_K_M.gguf"

    const val VAD_FILE = "silero-vad-v6.2-F32.gguf"
    const val VAD_URL = "https://github.com/inokoru/yuyue/releases/download/models-1/silero-vad-v6.2-F32.gguf"
    const val VAD_HF_URL = "https://huggingface.co/handy-computer/silero-vad-v6.2-gguf/resolve/main/silero-vad-v6.2-F32.gguf"
    const val VAD_DIGEST = "sha256:0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6"
    const val VAD_BYTES = 1_241_056L

    const val DIARIZE_FILE = "diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf"
    const val DIARIZE_URL = "https://github.com/inokoru/yuyue/releases/download/models-1/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf"
    const val DIARIZE_HF_URL = "https://huggingface.co/handy-computer/diar_streaming_sortformer_4spk-v2.1-gguf/resolve/main/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf"
    const val DIARIZE_DIGEST = "sha256:a5dacdc650790266c7a362e54e6bf51952015487edaa606c4e11632bc32442a9"
    const val DIARIZE_BYTES = 139_310_336L

    val allManagedModelFiles: List<String> = listOf(FILE, FULL_FILE, VAD_FILE, DIARIZE_FILE)

    private const val PREF_FILE = "asr"
    private const val KEY_MODEL_TIER = "asr_model_tier"
    private const val KEY_CLEAN_MODE = "asr_clean_mode"
    private const val KEY_DIARIZE_ENABLED = "asr_diarize_enabled"
    private const val MIN_RAM_BYTES = 3_000_000_000L
    private const val FULL_MIN_RAM_BYTES = 7_500_000_000L

    enum class DownloadFailureKind {
        OutOfSpace,
        Integrity,
        Network,
    }

    sealed interface State {
        data object Unsupported : State
        data object Idle : State
        data class Downloading(val progress: Double) : State
        data object Ready : State
        data class Failed(val kind: DownloadFailureKind = DownloadFailureKind.Network) : State
    }

    internal fun classifyDownloadFailure(error: Throwable): DownloadFailureKind = when (error) {
        is app.yuyue.library.Library.OutOfSpaceException -> DownloadFailureKind.OutOfSpace
        is ModelDownload.DigestMismatchException -> DownloadFailureKind.Integrity
        else -> DownloadFailureKind.Network
    }

    private var tierStates by mutableStateOf<Map<AsrModelTier, State>>(emptyMap())
    val state: State
        get() = stateFor(modelTier)
    var vadState by mutableStateOf<State>(State.Idle)
        private set
    var diarizeState by mutableStateOf<State>(State.Idle)
        private set

    var lastBackend by mutableStateOf<String?>(null)
        private set

    fun stateFor(tier: AsrModelTier): State = tierStates[tier] ?: State.Idle

    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val downloadJobs = mutableMapOf<AsrModelTier, Job>()
    private var vadDownloadJob: Job? = null
    private var diarizeDownloadJob: Job? = null
    private val tierDownloadMutexes = mapOf(
        AsrModelTier.NANO to kotlinx.coroutines.sync.Mutex(),
        AsrModelTier.FULL to kotlinx.coroutines.sync.Mutex(),
    )
    private val vadDownloadMutex = kotlinx.coroutines.sync.Mutex()
    private val diarizeDownloadMutex = kotlinx.coroutines.sync.Mutex()

    // Reference-counted session gate: `close()` only runs when `activeUses == 0`, preventing use-after-close
    // and deferring cleanup of replaced handles in `retiredSessions` / `retiredDiarizers` until all callers release.
    private val sessionLock = Any()
    private var heldSession: Pair<String, CohereTranscriber>? = null
    private var heldVadPath: String? = null
    private var heldDiarizer: Pair<String, CohereDiarizer>? = null
    private val retiredSessions = mutableListOf<CohereTranscriber>()
    private val retiredDiarizers = mutableListOf<CohereDiarizer>()
    private var activeUses = 0
    private var pendingUnload = false

    private val appContext: Context get() = app.yuyue.YuyueApp.instance
    private val prefs get() = appContext.getSharedPreferences(PREF_FILE, Context.MODE_PRIVATE)

    val fullTierSupported: Boolean by lazy {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        if (am != null) {
            val info = ActivityManager.MemoryInfo()
            am.getMemoryInfo(info)
            return@lazy info.totalMem >= FULL_MIN_RAM_BYTES
        }
        false
    }

    var modelTier: AsrModelTier
        get() {
            val parsed = AsrModelTier.parse(prefs.getString(KEY_MODEL_TIER, null))
            return if (parsed == AsrModelTier.FULL && !fullTierSupported) AsrModelTier.NANO else parsed
        }
        set(value) { prefs.edit().putString(KEY_MODEL_TIER, value.key).apply() }

    var cleanMode: Boolean
        get() = prefs.getBoolean(KEY_CLEAN_MODE, true)
        set(value) { prefs.edit().putBoolean(KEY_CLEAN_MODE, value).apply() }

    var diarizeEnabled: Boolean
        get() = prefs.getBoolean(KEY_DIARIZE_ENABLED, true)
        set(value) { prefs.edit().putBoolean(KEY_DIARIZE_ENABLED, value).apply() }

    val deviceUnsupported: Boolean by lazy {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        if (am != null) {
            val info = ActivityManager.MemoryInfo()
            am.getMemoryInfo(info)
            if (info.totalMem in 1L until MIN_RAM_BYTES) return@lazy true
        }
        false
    }

    private fun hintDir(): String? = appContext.applicationInfo?.nativeLibraryDir

    @Volatile
    private var cachedRuntime: Boolean? = null

    fun runtimeAvailable(): Boolean {
        if (deviceUnsupported) return false
        cachedRuntime?.let { return it }
        val ok = runCatching { cohereAsrRuntimeAvailable(hintDir()) }.getOrDefault(false)
        cachedRuntime = ok
        return ok
    }

    val supportedLanguages: Set<String> by lazy {
        runCatching { cohereAsrSupportedLanguages().toSet() }.getOrElse { emptySet() }
    }

    /** Preserves all 14 Cohere languages + Cantonese (`yue`), defaulting blank / `"und"` to `"auto"`. */
    fun normalizeRequestLanguage(raw: String?): String {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed.equals("auto", ignoreCase = true) || trimmed.equals("und", ignoreCase = true)) {
            return "auto"
        }
        val primary = trimmed.split('-', '_').firstOrNull()?.lowercase() ?: trimmed.lowercase()
        return primary
    }

    fun supportsLanguage(lang: String): Boolean {
        val trimmed = lang.trim()
        if (trimmed.isEmpty() || trimmed.equals("auto", ignoreCase = true)) return true
        val primary = trimmed.split('-', '_').firstOrNull()?.lowercase() ?: trimmed.lowercase()
        return primary in supportedLanguages
    }

    fun file(dataDir: File, tier: AsrModelTier = modelTier): File = File(File(dataDir, "models"), tier.fileName)
    private fun partFile(dataDir: File, tier: AsrModelTier = modelTier): File = File(File(dataDir, "models"), ".${tier.fileName}.part")
    fun vadFile(dataDir: File): File = File(File(dataDir, "models"), VAD_FILE)
    fun diarizeFile(dataDir: File): File = File(File(dataDir, "models"), DIARIZE_FILE)

    fun activeInstalledTier(dataDir: File): AsrModelTier? {
        if (deviceUnsupported) return null
        if (file(dataDir, modelTier).isFile) return modelTier
        val alt = if (modelTier == AsrModelTier.FULL) AsrModelTier.NANO else AsrModelTier.FULL
        return alt.takeIf { file(dataDir, it).isFile }
    }

    fun activeModelFile(dataDir: File): File? = activeInstalledTier(dataDir)?.let { file(dataDir, it) }

    fun installed(dataDir: File, tier: AsrModelTier): Boolean = !deviceUnsupported && file(dataDir, tier).isFile
    fun installed(dataDir: File): Boolean = activeModelFile(dataDir) != null
    fun vadInstalled(dataDir: File): Boolean = !deviceUnsupported && vadFile(dataDir).isFile
    fun diarizeInstalled(dataDir: File): Boolean = !deviceUnsupported && diarizeFile(dataDir).isFile

    fun shouldUse(dataDir: File, lang: String): Boolean =
        runtimeAvailable() &&
            installed(dataDir) &&
            supportsLanguage(lang)

    internal fun setTierState(tier: AsrModelTier, newState: State) {
        tierStates = tierStates + (tier to newState)
    }

    private fun setStateOnMain(tier: AsrModelTier, newState: State) {
        uiScope.launch { setTierState(tier, newState) }
    }

    private fun setVadStateOnMain(newState: State) {
        uiScope.launch { vadState = newState }
    }

    private fun setDiarizeStateOnMain(newState: State) {
        uiScope.launch { diarizeState = newState }
    }

    private fun setBackendOnMain(backend: String?) {
        uiScope.launch { lastBackend = backend }
    }

    fun refresh(dataDir: File) {
        for (tier in AsrModelTier.entries) {
            if (downloadJobs[tier]?.isActive != true) {
                val next = when {
                    deviceUnsupported -> State.Unsupported
                    installed(dataDir, tier) -> State.Ready
                    else -> State.Idle
                }
                setStateOnMain(tier, next)
            }
        }
        if (vadDownloadJob?.isActive != true) {
            val next = when {
                deviceUnsupported -> State.Unsupported
                vadInstalled(dataDir) -> State.Ready
                else -> State.Idle
            }
            setVadStateOnMain(next)
        }
        if (diarizeDownloadJob?.isActive != true) {
            val next = when {
                deviceUnsupported -> State.Unsupported
                diarizeInstalled(dataDir) -> State.Ready
                else -> State.Idle
            }
            setDiarizeStateOnMain(next)
        }
    }

    fun unload() {
        val toClose = mutableListOf<CohereTranscriber>()
        val diarToClose = mutableListOf<CohereDiarizer>()
        synchronized(sessionLock) {
            if (activeUses > 0) {
                pendingUnload = true
            } else {
                pendingUnload = false
                heldSession?.second?.let { toClose.add(it) }
                heldSession = null
                heldVadPath = null
                heldDiarizer?.second?.let { diarToClose.add(it) }
                heldDiarizer = null
                toClose.addAll(retiredSessions)
                retiredSessions.clear()
                diarToClose.addAll(retiredDiarizers)
                retiredDiarizers.clear()
            }
        }
        toClose.forEach { runCatching { it.close() } }
        diarToClose.forEach { runCatching { it.close() } }
    }

    fun deleteModel(dataDir: File, tier: AsrModelTier? = null) {
        val targets = tier?.let { listOf(it) } ?: AsrModelTier.entries
        for (t in targets) {
            downloadJobs.remove(t)?.cancel()
        }
        val toCancel = synchronized(sessionLock) { heldSession?.second }
        runCatching { toCancel?.cancel() }
        unload()
        setBackendOnMain(null)
        for (t in targets) {
            file(dataDir, t).delete()
            partFile(dataDir, t).delete()
        }
        refresh(dataDir)
    }

    fun deleteVad(dataDir: File) {
        vadDownloadJob?.cancel()
        vadDownloadJob = null
        unload()
        vadFile(dataDir).delete()
        File(File(dataDir, "models"), ".$VAD_FILE.part").delete()
        refresh(dataDir)
    }

    fun deleteDiarize(dataDir: File) {
        diarizeDownloadJob?.cancel()
        diarizeDownloadJob = null
        val toCancel = synchronized(sessionLock) { heldDiarizer?.second }
        runCatching { toCancel?.cancel() }
        unload()
        diarizeFile(dataDir).delete()
        File(File(dataDir, "models"), ".$DIARIZE_FILE.part").delete()
        refresh(dataDir)
    }

    private suspend fun downloadAsset(
        dataDir: File,
        fileName: String,
        officialUrl: String,
        hfUrl: String,
        expectedBytes: Long,
        digest: String,
        mutex: kotlinx.coroutines.sync.Mutex,
        progress: (Double) -> Unit,
    ) = withContext(Dispatchers.IO) {
        if (deviceUnsupported) throw IllegalStateException("Cohere ASR unsupported on low-RAM device")
        mutex.lock()
        try {
            val dest = File(File(dataDir, "models"), fileName)
            if (dest.isFile) {
                progress(1.0)
                return@withContext
            }
            val dir = File(dataDir, "models").apply { mkdirs() }
            val temp = File(dir, ".$fileName.part")
            val existing = if (temp.isFile) temp.length() else 0L
            // GGUF downloads directly to `.part` and renames in place (no archive extraction),
            // so `expectedBytes + 64 MB` headroom is sufficient.
            val requiredSpace = expectedBytes + 64L * 1024L * 1024L
            if (dir.usableSpace + existing < requiredSpace) throw app.yuyue.library.Library.OutOfSpaceException()
            val urls = (
                ModelDownload.candidateUrls(asset = fileName, officialUrl = officialUrl) +
                    ModelDownload.huggingFaceFallbackUrls(hfUrl)
                ).distinct()
            ModelDownload.downloadWithResume(
                urls = urls,
                partFile = temp,
                expectedBytes = expectedBytes,
                expectedBlake3 = digest,
            ) { done, total ->
                val denom = maxOf(total, expectedBytes, 1L)
                progress((done.toDouble() / denom).coerceIn(0.0, 1.0))
            }
            if (dest.exists()) dest.delete()
            if (!temp.renameTo(dest)) {
                temp.copyTo(dest, overwrite = true)
                temp.delete()
            }
            progress(1.0)
        } finally {
            mutex.unlock()
        }
    }

    fun startDownload(dataDir: File, tier: AsrModelTier = modelTier) {
        if (deviceUnsupported || downloadJobs[tier]?.isActive == true) return
        if (installed(dataDir, tier)) {
            setStateOnMain(tier, State.Ready)
            return
        }
        setStateOnMain(tier, State.Downloading(0.0))
        downloadJobs[tier] = ioScope.launch {
            var lastPct = -1
            try {
                ensure(dataDir, tier = tier) { p ->
                    val pct = (p * 100.0).roundToInt()
                    if (pct != lastPct) {
                        lastPct = pct
                        setStateOnMain(tier, State.Downloading(p))
                    }
                }
                setStateOnMain(tier, if (installed(dataDir, tier)) State.Ready else State.Failed())
                refresh(dataDir)
            } catch (e: CancellationException) {
                refresh(dataDir)
                throw e
            } catch (e: Exception) {
                setStateOnMain(tier, State.Failed(classifyDownloadFailure(e)))
            } finally {
                if (downloadJobs[tier] === coroutineContext[Job]) {
                    downloadJobs.remove(tier)
                }
            }
        }
    }

    fun cancelDownload(tier: AsrModelTier? = null) {
        val targets = tier?.let { listOf(it) } ?: AsrModelTier.entries
        for (t in targets) {
            downloadJobs.remove(t)?.cancel()
            if (stateFor(t) is State.Downloading) {
                setStateOnMain(t, State.Idle)
            }
        }
    }

    fun startVadDownload(dataDir: File) {
        if (deviceUnsupported || vadDownloadJob?.isActive == true) return
        if (vadInstalled(dataDir)) {
            setVadStateOnMain(State.Ready)
            return
        }
        setVadStateOnMain(State.Downloading(0.0))
        vadDownloadJob = ioScope.launch {
            try {
                ensureVad(dataDir) { p -> setVadStateOnMain(State.Downloading(p)) }
                setVadStateOnMain(if (vadInstalled(dataDir)) State.Ready else State.Failed())
            } catch (e: CancellationException) {
                refresh(dataDir)
                throw e
            } catch (e: Exception) {
                setVadStateOnMain(State.Failed(classifyDownloadFailure(e)))
            } finally {
                if (vadDownloadJob === coroutineContext[Job]) {
                    vadDownloadJob = null
                }
            }
        }
    }

    fun cancelVadDownload() {
        vadDownloadJob?.cancel()
        vadDownloadJob = null
        if (vadState is State.Downloading) {
            setVadStateOnMain(State.Idle)
        }
    }

    fun startDiarizeDownload(dataDir: File) {
        if (deviceUnsupported || diarizeDownloadJob?.isActive == true) return
        if (diarizeInstalled(dataDir)) {
            setDiarizeStateOnMain(State.Ready)
            return
        }
        setDiarizeStateOnMain(State.Downloading(0.0))
        diarizeDownloadJob = ioScope.launch {
            var lastPct = -1
            try {
                ensureDiarize(dataDir) { p ->
                    val pct = (p * 100.0).roundToInt()
                    if (pct != lastPct) {
                        lastPct = pct
                        setDiarizeStateOnMain(State.Downloading(p))
                    }
                }
                setDiarizeStateOnMain(if (diarizeInstalled(dataDir)) State.Ready else State.Failed())
            } catch (e: CancellationException) {
                refresh(dataDir)
                throw e
            } catch (e: Exception) {
                setDiarizeStateOnMain(State.Failed(classifyDownloadFailure(e)))
            } finally {
                if (diarizeDownloadJob === coroutineContext[Job]) {
                    diarizeDownloadJob = null
                }
            }
        }
    }

    fun cancelDiarizeDownload() {
        diarizeDownloadJob?.cancel()
        diarizeDownloadJob = null
        if (diarizeState is State.Downloading) {
            setDiarizeStateOnMain(State.Idle)
        }
    }

    suspend fun ensure(dataDir: File, tier: AsrModelTier = modelTier, progress: (Double) -> Unit) {
        downloadAsset(
            dataDir = dataDir,
            fileName = tier.fileName,
            officialUrl = tier.officialUrl,
            hfUrl = tier.hfUrl,
            expectedBytes = tier.bytes,
            digest = tier.digest,
            mutex = tierDownloadMutexes.getValue(tier),
            progress = progress,
        )
        setStateOnMain(tier, State.Ready)
        if (!vadInstalled(dataDir)) {
            try {
                ensureVad(dataDir) {}
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
            }
        }
    }

    suspend fun ensureVad(dataDir: File, progress: (Double) -> Unit) {
        downloadAsset(
            dataDir = dataDir,
            fileName = VAD_FILE,
            officialUrl = VAD_URL,
            hfUrl = VAD_HF_URL,
            expectedBytes = VAD_BYTES,
            digest = VAD_DIGEST,
            mutex = vadDownloadMutex,
            progress = progress,
        )
        setVadStateOnMain(State.Ready)
    }

    suspend fun ensureDiarize(dataDir: File, progress: (Double) -> Unit) {
        downloadAsset(
            dataDir = dataDir,
            fileName = DIARIZE_FILE,
            officialUrl = DIARIZE_URL,
            hfUrl = DIARIZE_HF_URL,
            expectedBytes = DIARIZE_BYTES,
            digest = DIARIZE_DIGEST,
            mutex = diarizeDownloadMutex,
            progress = progress,
        )
        setDiarizeStateOnMain(State.Ready)
    }

    private fun acquireSession(dataDir: File): CohereTranscriber {
        val model = activeModelFile(dataDir) ?: throw IllegalStateException("Cohere model not installed")
        val vadPath = if (vadInstalled(dataDir)) vadFile(dataDir).path else null

        // Fast path: reuse already-loaded session under lock without loading models inside lock.
        val cached = synchronized(sessionLock) {
            val current = heldSession
            if (current != null && current.first == model.path && heldVadPath == vadPath) {
                activeUses++
                pendingUnload = false
                current.second
            } else {
                null
            }
        }
        if (cached != null) return cached

        // Load outside `sessionLock` so concurrent callers/UI never stall on GGUF model I/O.
        val opened = CohereTranscriber.open(
            modelPath = model.path,
            backend = AsrBackendPreference.AUTO,
            threads = 0u,
            hintDir = hintDir(),
        )
        runCatching { opened.attachVadModel(vadPath) }

        var toCloseNow: CohereTranscriber? = null
        val session = synchronized(sessionLock) {
            val current = heldSession
            if (current != null && current.first == model.path && heldVadPath == vadPath) {
                // Another thread beat us to loading the same model+VAD combination.
                toCloseNow = opened
                activeUses++
                pendingUnload = false
                current.second
            } else {
                if (current != null) {
                    if (activeUses == 0) {
                        toCloseNow = current.second
                    } else {
                        retiredSessions.add(current.second)
                    }
                }
                heldSession = model.path to opened
                heldVadPath = vadPath
                activeUses++
                pendingUnload = false
                opened
            }
        }
        runCatching { toCloseNow?.close() }
        val backend = runCatching { session.activeBackend().trim() }.getOrNull().orEmpty()
        if (backend.isNotEmpty() && lastBackend != backend) {
            setBackendOnMain(backend)
        }
        return session
    }

    private fun acquireDiarizer(dataDir: File): CohereDiarizer {
        val model = diarizeFile(dataDir)
        val cached = synchronized(sessionLock) {
            val current = heldDiarizer
            if (current != null && current.first == model.path) {
                activeUses++
                pendingUnload = false
                current.second
            } else {
                null
            }
        }
        if (cached != null) return cached

        val opened = CohereDiarizer.open(
            modelPath = model.path,
            backend = AsrBackendPreference.AUTO,
            threads = 0u,
            hintDir = hintDir(),
        )
        var toCloseNow: CohereDiarizer? = null
        val diarizer = synchronized(sessionLock) {
            val current = heldDiarizer
            if (current != null && current.first == model.path) {
                toCloseNow = opened
                activeUses++
                pendingUnload = false
                current.second
            } else {
                if (current != null) {
                    if (activeUses == 0) {
                        toCloseNow = current.second
                    } else {
                        retiredDiarizers.add(current.second)
                    }
                }
                heldDiarizer = model.path to opened
                activeUses++
                pendingUnload = false
                opened
            }
        }
        runCatching { toCloseNow?.close() }
        return diarizer
    }

    private fun releaseSession() {
        val toClose = mutableListOf<CohereTranscriber>()
        val diarToClose = mutableListOf<CohereDiarizer>()
        synchronized(sessionLock) {
            activeUses = maxOf(0, activeUses - 1)
            if (activeUses == 0) {
                toClose.addAll(retiredSessions)
                retiredSessions.clear()
                diarToClose.addAll(retiredDiarizers)
                retiredDiarizers.clear()
                if (pendingUnload) {
                    pendingUnload = false
                    heldSession?.second?.let { toClose.add(it) }
                    heldSession = null
                    heldVadPath = null
                    heldDiarizer?.second?.let { diarToClose.add(it) }
                    heldDiarizer = null
                }
            }
        }
        toClose.forEach { runCatching { it.close() } }
        diarToClose.forEach { runCatching { it.close() } }
    }

    private suspend inline fun <T> withSession(dataDir: File, crossinline block: suspend (CohereTranscriber) -> T): T {
        val session = acquireSession(dataDir)
        return try {
            block(session)
        } finally {
            releaseSession()
        }
    }

    private suspend inline fun <T> withAbort(session: CohereTranscriber, crossinline block: () -> T): T {
        val handle = coroutineContext[Job]?.invokeOnCompletion { cause ->
            if (cause != null) runCatching { session.cancel() }
        }
        return try {
            block()
        } finally {
            handle?.dispose()
        }
    }

    private fun normalizeLangArg(lang: String): String? {
        val trimmed = lang.trim()
        return if (trimmed.isEmpty() || trimmed.equals("auto", ignoreCase = true)) null else trimmed
    }

    suspend fun fileRangeDetailed(
        dataDir: File,
        audio: File,
        fromSec: Double,
        toSec: Double,
        lang: String,
        offset: Double = 0.0,
        vadSplit: Boolean = true,
        forceVerbatim: Boolean = false,
        progress: (Double) -> Unit = {},
    ): AsrTranscriptResult? = withContext(Dispatchers.Default) {
        if (!supportsLanguage(lang)) return@withContext null
        runCatching {
            withSession(dataDir) { session ->
                val style = if (!forceVerbatim && cleanMode) AsrTranscriptStyle.CLEAN else AsrTranscriptStyle.VERBATIM
                val langArg = normalizeLangArg(lang)
                val out = ArrayList<HeardWord>()
                val langVotes = HashMap<String, Int>()
                val chunkSamples = 30 * Aligner.RATE
                val startSample = (maxOf(0.0, fromSec) * Aligner.RATE).toInt()
                val stopSample = if (toSec > 0.0) (toSec * Aligner.RATE).toInt() else Int.MAX_VALUE
                Aligner.Wave(audio, startSec = maxOf(0.0, fromSec)).use { wave ->
                    wave.ensureAnchored()
                    var at = wave.position
                    while (at < startSample) {
                        coroutineContext.ensureActive()
                        val skipTo = minOf(startSample, at + chunkSamples * 2)
                        wave.fillTo(skipTo)
                        if (wave.end <= at) break
                        at = minOf(skipTo, wave.end)
                        wave.dropBefore(at)
                    }
                    while (at < stopSample) {
                        coroutineContext.ensureActive()
                        val target = minOf(stopSample, at + chunkSamples)
                        wave.fillTo(target)
                        if (at >= wave.end) break
                        val endSample = minOf(wave.end, target)
                        val pcm = wave.copy(at, endSample)
                        val chunkOffset = offset + at.toDouble() / Aligner.RATE
                        val res = withAbort(session) {
                            session.transcribeSamplesDetailed(
                                samples = pcm.toList(),
                                sampleRate = Aligner.RATE.toUInt(),
                                language = langArg,
                                style = style,
                                offsetSec = chunkOffset,
                                wordTimestamps = true,
                                vadSplit = vadSplit,
                            )
                        }
                        out.addAll(res.words)
                        res.detectedLanguage?.takeIf { it.isNotBlank() }?.let { det ->
                            langVotes[det] = (langVotes[det] ?: 0) + maxOf(1, res.words.size)
                        }
                        at = endSample
                        wave.dropBefore(at)
                        progress(at.toDouble() / Aligner.RATE)
                    }
                }
                val dom = langVotes.maxByOrNull { it.value }?.key ?: langArg
                AsrTranscriptResult(words = out, detectedLanguage = dom)
            }
        }.getOrElse { e ->
            if (e is CancellationException) throw e
            if (e is AsrException.Failed && e.kind == AsrErrorKind.ABORTED) {
                throw CancellationException("ASR aborted", e)
            }
            null
        }
    }

    /**
     * Remaps speaker IDs of a subsequent diarization window against [prev] using maximum temporal
     * overlap in `[overlapStart, overlapEnd]`, keeping identities consistent even when a long episode
     * must be split into heap-safe streaming windows.
     */
    internal fun stitchSpeakerTurns(
        prev: List<SpeakerTurn>,
        next: List<SpeakerTurn>,
        overlapStart: Double,
        overlapEnd: Double,
    ): List<SpeakerTurn> {
        if (prev.isEmpty() || next.isEmpty() || overlapEnd <= overlapStart) return next
        val prevOv = prev.filter { it.t1 > overlapStart && it.t0 < overlapEnd }
        val nextOv = next.filter { it.t1 > overlapStart && it.t0 < overlapEnd }
        val overlapMatrix = HashMap<Pair<UInt, UInt>, Double>()
        for (b in nextOv) {
            for (a in prevOv) {
                val lo = maxOf(a.t0, b.t0, overlapStart)
                val hi = minOf(a.t1, b.t1, overlapEnd)
                if (hi > lo) {
                    val key = b.speakerId to a.speakerId
                    overlapMatrix[key] = (overlapMatrix[key] ?: 0.0) + (hi - lo)
                }
            }
        }
        val mapping = HashMap<UInt, UInt>()
        val usedTargets = HashSet<UInt>()
        for ((pair, _) in overlapMatrix.entries.sortedByDescending { it.value }) {
            val (src, dst) = pair
            if (src !in mapping && dst !in usedTargets) {
                mapping[src] = dst
                usedTargets.add(dst)
            }
        }
        val midCut = (overlapStart + overlapEnd) * 0.5
        return next.mapNotNull { turn ->
            if (turn.t1 <= midCut) return@mapNotNull null
            val mappedId = mapping[turn.speakerId] ?: turn.speakerId
            val t0 = maxOf(turn.t0, midCut)
            if (turn.t1 <= t0) null else SpeakerTurn(speakerId = mappedId, t0 = t0, t1 = turn.t1)
        }
    }

    suspend fun diarizeRange(
        dataDir: File,
        audio: File,
        fromSec: Double,
        toSec: Double,
        offset: Double = 0.0,
    ): List<SpeakerTurn> = withContext(Dispatchers.Default) {
        if (!diarizeEnabled || !diarizeInstalled(dataDir) || !runtimeAvailable()) return@withContext emptyList()
        runCatching {
            val diarizer = acquireDiarizer(dataDir)
            try {
                val handle = coroutineContext[Job]?.invokeOnCompletion { cause ->
                    if (cause != null) runCatching { diarizer.cancel() }
                }
                try {
                    val out = ArrayList<SpeakerTurn>()
                    // Feed as large a continuous window as fits JVM heap so Core's streaming Sortformer
                    // preserves speaker IDs across the whole episode without flipping at 120s boundaries.
                    val safeWindowSamples = ((Runtime.getRuntime().maxMemory() / 64L)
                        .coerceIn(180L * Aligner.RATE, 900L * Aligner.RATE)).toInt()
                    val overlapSamples = 15 * Aligner.RATE
                    val startSample = (maxOf(0.0, fromSec) * Aligner.RATE).toInt()
                    val stopSample = if (toSec > 0.0) (toSec * Aligner.RATE).toInt() else Int.MAX_VALUE
                    Aligner.Wave(audio, startSec = maxOf(0.0, fromSec)).use { wave ->
                        wave.ensureAnchored()
                        var at = wave.position
                        while (at < startSample) {
                            coroutineContext.ensureActive()
                            val skipTo = minOf(startSample, at + 120 * Aligner.RATE)
                            wave.fillTo(skipTo)
                            if (wave.end <= at) break
                            at = minOf(skipTo, wave.end)
                            wave.dropBefore(at)
                        }
                        var prevWindowEndSec = Double.NaN
                        while (at < stopSample) {
                            coroutineContext.ensureActive()
                            val target = if (stopSample - at <= safeWindowSamples) stopSample else at + safeWindowSamples
                            wave.fillTo(target)
                            if (at >= wave.end) break
                            val endSample = minOf(wave.end, target)
                            val pcm = wave.copy(at, endSample)
                            val chunkOffset = offset + at.toDouble() / Aligner.RATE
                            val turns = diarizer.diarizeSamples(pcm.toList(), Aligner.RATE.toUInt(), chunkOffset)
                            if (out.isEmpty() || prevWindowEndSec.isNaN()) {
                                out.addAll(turns)
                            } else {
                                out.addAll(stitchSpeakerTurns(out, turns, chunkOffset, prevWindowEndSec))
                            }
                            prevWindowEndSec = offset + endSample.toDouble() / Aligner.RATE
                            if (endSample >= stopSample || endSample < target) break
                            val nextStart = maxOf(at + Aligner.RATE, endSample - overlapSamples)
                            at = nextStart
                            wave.dropBefore(at)
                        }
                    }
                    out
                } finally {
                    handle?.dispose()
                }
            } finally {
                releaseSession()
            }
        }.getOrElse { e ->
            if (e is CancellationException) throw e
            if (e is AsrException.Failed && e.kind == AsrErrorKind.ABORTED) {
                throw CancellationException("Diarization aborted", e)
            }
            emptyList()
        }
    }

    suspend fun transcribeBuffer(
        dataDir: File,
        samples: FloatArray,
        rate: Int,
        lang: String,
        forceVerbatim: Boolean = false,
        styleOverride: AsrTranscriptStyle? = null,
        wordTimestamps: Boolean = false,
        vadSplit: Boolean = true,
    ): AsrTranscriptResult? = withContext(Dispatchers.Default) {
        if (samples.isEmpty() || !supportsLanguage(lang)) return@withContext null
        runCatching {
            withSession(dataDir) { session ->
                val style = styleOverride ?: if (!forceVerbatim && cleanMode) AsrTranscriptStyle.CLEAN else AsrTranscriptStyle.VERBATIM
                val langArg = normalizeLangArg(lang)
                withAbort(session) {
                    session.transcribeSamplesDetailed(
                        samples = samples.toList(),
                        sampleRate = rate.toUInt(),
                        language = langArg,
                        style = style,
                        offsetSec = 0.0,
                        wordTimestamps = wordTimestamps,
                        vadSplit = vadSplit,
                    )
                }
            }
        }.getOrElse { e ->
            if (e is CancellationException) throw e
            if (e is AsrException.Failed && e.kind == AsrErrorKind.ABORTED) {
                throw CancellationException("ASR aborted", e)
            }
            null
        }
    }

    suspend fun file(
        dataDir: File,
        audio: File,
        lang: String,
        offset: Double,
        vadSplit: Boolean = true,
        forceVerbatim: Boolean = false,
        progress: (Double) -> Unit = {},
    ): List<HeardWord>? = fileRangeDetailed(
        dataDir = dataDir,
        audio = audio,
        fromSec = 0.0,
        toSec = 0.0,
        lang = lang,
        offset = offset,
        vadSplit = vadSplit,
        forceVerbatim = forceVerbatim,
        progress = progress,
    )?.words

    suspend fun text(
        dataDir: File,
        samples: FloatArray,
        rate: Int,
        lang: String,
        forceVerbatim: Boolean = true,
        styleOverride: AsrTranscriptStyle? = null,
    ): String? {
        val res = transcribeBuffer(
            dataDir = dataDir,
            samples = samples,
            rate = rate,
            lang = lang,
            forceVerbatim = forceVerbatim,
            styleOverride = styleOverride,
            wordTimestamps = false,
            vadSplit = !forceVerbatim,
        ) ?: return null
        val det = res.detectedLanguage ?: lang
        val joiner = if (det.startsWith("zh", ignoreCase = true) || det.startsWith("ja", ignoreCase = true)) "" else " "
        return res.words.joinToString(joiner) { it.text.trim() }.trim().takeIf { it.isNotEmpty() }
    }
}
