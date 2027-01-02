package app.yuyue.speech

import android.app.ActivityManager
import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.YuyueApp
import app.yuyue.design.Prefs
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.PokkaAudio
import uniffi.yuyue_core.PokkaCompute
import uniffi.yuyue_core.PokkaEngine
import uniffi.yuyue_core.PokkaErrorKind
import uniffi.yuyue_core.PokkaException
import uniffi.yuyue_core.PokkaManifestFile
import uniffi.yuyue_core.PokkaTier
import uniffi.yuyue_core.PokkaVoiceSpec
import uniffi.yuyue_core.pokkaBuiltinVoices
import uniffi.yuyue_core.pokkaNormalizeLanguage
import uniffi.yuyue_core.pokkaSupportedLanguages
import uniffi.yuyue_core.pokkaTierFiles
import uniffi.yuyue_core.pokkaTierInstalled
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext

/**
 * 跨端多语种离线神经朗读与本地克隆模型（`Pokka 1.1`，Apache-2.0，纯 Rust `pokka-core` 引擎）。
 *
 * 双档可选：
 * - 精简版（Mini，`pokka-mini-q8`，约 162 MB）：15 语 30 音色，全端默认推荐；
 * - 标准版（Standard，`pokka-q8`，约 497 MB）：25 语 40 音色（含粤语），高内存设备可选。
 *
 * 下载优先尝试魔搭（ModelScope）/ GitHub Releases 单包压缩归档，未同步或不可达时自动无感回退至
 * `hf-mirror.com` / `huggingface.co`（`bgub/pokka`）逐文件断点续传，并全链路校验 SHA-256。
 */
object PokkaModel {
    const val MINI_FOLDER_NAME = "pokka-mini-1_1"
    const val STANDARD_FOLDER_NAME = "pokka-standard-1_1"

    const val MINI_ARCHIVE_NAME = "pokka-mini-1_1.zip"
    const val STANDARD_ARCHIVE_NAME = "pokka-standard-1_1.zip"

    const val MINI_HF_DIR = "pokka-mini-q8"
    const val STANDARD_HF_DIR = "pokka-q8"

    const val MINI_MB = 162L
    const val STANDARD_MB = 497L

    const val PREFERRED_TIER_KEY = "pokka.preferredTier"

    private const val MIN_RAM_BYTES = 3_000_000_000L
    private const val STANDARD_MIN_RAM_BYTES = 5_500_000_000L

    sealed interface State {
        data object Idle : State
        data class Downloading(val progress: Double) : State
        data object Ready : State
        data object Failed : State
        data object Unsupported : State
    }

    var deviceUnsupported by mutableStateOf(false)
        private set

    var standardSupported by mutableStateOf(true)
        private set

    var preferredTier by mutableStateOf(PokkaTier.MINI)
        private set

    var miniState by mutableStateOf<State>(State.Idle)
        private set

    var standardState by mutableStateOf<State>(State.Idle)
        private set

    val state: State
        get() = stateFor(preferredTier)

    val isDownloadingAny: Boolean
        get() = miniState is State.Downloading || standardState is State.Downloading

    val readyEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 4)

    private val scope: CoroutineScope = MainScope()
    private var miniJob: Job? = null
    private var standardJob: Job? = null
    private val miniRunId = AtomicLong(0L)
    private val standardRunId = AtomicLong(0L)

    fun stateFor(tier: PokkaTier): State =
        if (tier == PokkaTier.STANDARD) standardState else miniState

    private fun setState(tier: PokkaTier, next: State) {
        if (tier == PokkaTier.STANDARD) {
            standardState = next
        } else {
            miniState = next
        }
    }

    fun tierSupported(tier: PokkaTier): Boolean =
        !deviceUnsupported && (tier == PokkaTier.MINI || standardSupported)

    fun folderName(tier: PokkaTier): String =
        if (tier == PokkaTier.STANDARD) STANDARD_FOLDER_NAME else MINI_FOLDER_NAME

    fun archiveName(tier: PokkaTier): String =
        if (tier == PokkaTier.STANDARD) STANDARD_ARCHIVE_NAME else MINI_ARCHIVE_NAME

    fun hfDir(tier: PokkaTier): String =
        if (tier == PokkaTier.STANDARD) STANDARD_HF_DIR else MINI_HF_DIR

    fun megabytes(tier: PokkaTier): Long =
        if (tier == PokkaTier.STANDARD) STANDARD_MB else MINI_MB

    fun folder(dataDir: File, tier: PokkaTier): File =
        File(dataDir, "models/${folderName(tier)}")

    private fun readPreferredTier(): PokkaTier {
        val raw = if (Prefs.isReady) Prefs.string(PREFERRED_TIER_KEY, "mini") else "mini"
        return if (raw == "standard" && standardSupported) PokkaTier.STANDARD else PokkaTier.MINI
    }

    fun selectTier(tier: PokkaTier, dataDir: File? = null) {
        if (!tierSupported(tier)) return
        val effective = if (tier == PokkaTier.STANDARD && !standardSupported) PokkaTier.MINI else tier
        if (Prefs.isReady) {
            Prefs.set(PREFERRED_TIER_KEY, if (effective == PokkaTier.STANDARD) "standard" else "mini")
        }
        preferredTier = effective
        val dir = dataDir ?: runCatching { YuyueApp.instance.library.dataDir }.getOrNull()
        if (dir != null) refresh(dir)
    }

    fun installed(dataDir: File, tier: PokkaTier): Boolean {
        if (!tierSupported(tier)) return false
        return runCatching { pokkaTierInstalled(folder(dataDir, tier).path, tier) }.getOrDefault(false)
    }

    fun activeTier(dataDir: File): PokkaTier? {
        if (deviceUnsupported) return null
        val pref = preferredTier
        if (installed(dataDir, pref)) return pref
        val other = if (pref == PokkaTier.MINI) PokkaTier.STANDARD else PokkaTier.MINI
        if (installed(dataDir, other)) return other
        return null
    }

    fun canRun(dataDir: File): Boolean = activeTier(dataDir) != null

    fun isReadyToSpeak(dataDir: File): Boolean = canRun(dataDir)

    fun isReadyToSpeak(): Boolean {
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return false
        return isReadyToSpeak(app.library.dataDir)
    }

    val miniLanguages: Set<String> by lazy {
        runCatching { pokkaSupportedLanguages(PokkaTier.MINI).toSet() }
            .getOrDefault(
                setOf("zh", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru", "ar", "hi", "cs", "uk", "fa"),
            )
    }

    val standardLanguages: Set<String> by lazy {
        runCatching { pokkaSupportedLanguages(PokkaTier.STANDARD).toSet() }
            .getOrDefault(
                miniLanguages + setOf("yue", "tr", "id", "pl", "nl", "vi", "sv", "ur", "th", "bn"),
            )
    }

    fun supportedLanguages(tier: PokkaTier): Set<String> =
        if (tier == PokkaTier.STANDARD) standardLanguages else miniLanguages

    fun normalizeLanguage(tag: String): String =
        runCatching { pokkaNormalizeLanguage(tag) }
            .getOrDefault(tag.trim().replace('_', '-').lowercase().ifEmpty { "zh" })

    internal fun primaryLanguage(tag: String): String =
        normalizeLanguage(tag).substringBefore('-').lowercase()

    fun supportsLanguage(tag: String, tier: PokkaTier? = null): Boolean {
        val norm = tag.trim().replace('_', '-').lowercase()
        if (norm.isEmpty()) return false
        val resolved = tier ?: if (standardSupported) PokkaTier.STANDARD else PokkaTier.MINI
        if (norm == "yue" ||
            norm.startsWith("yue-") ||
            norm == "zh-hk" ||
            norm.startsWith("zh-hk-") ||
            norm == "zh-mo" ||
            norm.startsWith("zh-mo-") ||
            norm == "zh-yue" ||
            norm.startsWith("zh-yue-")
        ) {
            return resolved == PokkaTier.STANDARD
        }
        val primary = norm.substringBefore('-')
        val canonical = when (primary) {
            "cmn" -> "zh"
            "jp" -> "ja"
            else -> primary
        }
        return canonical in supportedLanguages(resolved)
    }

    fun requiredTierForLanguage(tag: String): PokkaTier =
        if (!supportsLanguage(tag, PokkaTier.MINI) && supportsLanguage(tag, PokkaTier.STANDARD)) {
            PokkaTier.STANDARD
        } else {
            preferredTier
        }

    fun allSpeakers(tier: PokkaTier? = null): List<PokkaVoiceSpec> {
        val resolved = tier ?: if (standardSupported) PokkaTier.STANDARD else PokkaTier.MINI
        return runCatching { pokkaBuiltinVoices(resolved) }.getOrDefault(emptyList())
    }

    fun tierManifest(tier: PokkaTier): List<PokkaManifestFile> =
        runCatching { pokkaTierFiles(tier) }.getOrDefault(emptyList())

    fun voices(dataDir: File, tag: String? = null): List<PokkaVoice> {
        val active = activeTier(dataDir) ?: return emptyList()
        val all = allSpeakers(active).map(::PokkaVoice)
        if (tag.isNullOrBlank()) return all
        if (!supportsLanguage(tag, active)) return emptyList()
        val want = primaryLanguage(tag)
        return all.filter { it.spec.lang.equals(want, ignoreCase = true) }
    }

    fun defaultNarrator(dataDir: File, tag: String): PokkaVoice? {
        val active = activeTier(dataDir) ?: return null
        if (!supportsLanguage(tag, active)) return null
        val list = voices(dataDir, tag)
        val norm = normalizeLanguage(tag)
        if ('-' in norm) {
            list.firstOrNull { it.spec.variety.equals(norm, ignoreCase = true) && it.spec.narrator }?.let { return it }
            list.firstOrNull { it.spec.variety.equals(norm, ignoreCase = true) }?.let { return it }
        }
        return list.firstOrNull { it.spec.narrator } ?: list.firstOrNull()
    }

    fun defaultNarrator(tag: String): PokkaVoice? {
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        return defaultNarrator(app.library.dataDir, tag)
    }

    fun find(dataDir: File, id: String): PokkaVoice? {
        if (!id.startsWith("pokka.") || deviceUnsupported) return null
        val spec = allSpeakers(PokkaTier.STANDARD).firstOrNull { it.id == id } ?: return null
        val available = if (spec.mini) activeTier(dataDir) != null else installed(dataDir, PokkaTier.STANDARD)
        return if (available) PokkaVoice(spec) else null
    }

    fun init(context: Context, dataDir: File) {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        deviceUnsupported = info.totalMem in 1 until MIN_RAM_BYTES
        standardSupported = info.totalMem == 0L || info.totalMem >= STANDARD_MIN_RAM_BYTES
        preferredTier = readPreferredTier()
        if (deviceUnsupported) {
            miniState = State.Unsupported
            standardState = State.Unsupported
            return
        }
        if (!standardSupported) {
            standardState = State.Unsupported
        }
        scope.launch {
            val (miniInst, stdInst) = withContext(Dispatchers.IO) {
                installed(dataDir, PokkaTier.MINI) to installed(dataDir, PokkaTier.STANDARD)
            }
            if (miniState !is State.Downloading) {
                miniState = if (miniInst) State.Ready else State.Idle
            }
            if (!standardSupported) {
                standardState = State.Unsupported
            } else if (standardState !is State.Downloading) {
                standardState = if (stdInst) State.Ready else State.Idle
            }
        }
    }

    fun refresh(dataDir: File) {
        preferredTier = readPreferredTier()
        if (deviceUnsupported) {
            miniRunId.incrementAndGet()
            standardRunId.incrementAndGet()
            miniState = State.Unsupported
            standardState = State.Unsupported
            return
        }
        refreshTier(dataDir, PokkaTier.MINI)
        refreshTier(dataDir, PokkaTier.STANDARD)
    }

    private fun refreshTier(dataDir: File, tier: PokkaTier) {
        if (!tierSupported(tier)) {
            setState(tier, State.Unsupported)
            return
        }
        if (stateFor(tier) is State.Downloading) return
        val ok = installed(dataDir, tier)
        setState(tier, if (ok) State.Ready else State.Idle)
    }

    fun startDownload(dataDir: File, tier: PokkaTier = preferredTier) {
        if (!tierSupported(tier)) return
        val runningJob = if (tier == PokkaTier.STANDARD) standardJob else miniJob
        if (runningJob != null) return
        if (installed(dataDir, tier)) {
            setState(tier, State.Ready)
            return
        }
        val runCounter = if (tier == PokkaTier.STANDARD) standardRunId else miniRunId
        val runId = runCounter.incrementAndGet()
        setState(tier, State.Downloading(0.0))
        val job = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    ensureTierInstalled(dataDir, tier) { frac ->
                        if (frac < 1.0 && runCounter.get() == runId) {
                            scope.launch {
                                if (runCounter.get() == runId && stateFor(tier) is State.Downloading) {
                                    setState(tier, State.Downloading(frac.coerceIn(0.0, 0.99)))
                                }
                            }
                        }
                    }
                }
                runCounter.compareAndSet(runId, runId + 1)
                val ok = withContext(Dispatchers.IO) { installed(dataDir, tier) }
                setState(tier, if (ok) State.Ready else State.Failed)
                if (ok) {
                    selectTier(tier, dataDir)
                    readyEvents.tryEmit(Unit)
                }
            } catch (e: CancellationException) {
                runCounter.incrementAndGet()
                val ok = withContext(Dispatchers.IO) { installed(dataDir, tier) }
                setState(tier, if (ok) State.Ready else State.Idle)
                throw e
            } catch (_: Throwable) {
                runCounter.compareAndSet(runId, runId + 1)
                setState(tier, State.Failed)
            } finally {
                if (tier == PokkaTier.STANDARD) {
                    standardJob = null
                } else {
                    miniJob = null
                }
            }
        }
        if (tier == PokkaTier.STANDARD) {
            standardJob = job
        } else {
            miniJob = job
        }
    }

    fun cancelDownload(tier: PokkaTier? = null) {
        if (tier == null || tier == PokkaTier.MINI) {
            miniRunId.incrementAndGet()
            miniJob?.cancel()
            miniJob = null
            if (miniState is State.Downloading) miniState = State.Idle
        }
        if (tier == null || tier == PokkaTier.STANDARD) {
            standardRunId.incrementAndGet()
            standardJob?.cancel()
            standardJob = null
            if (standardState is State.Downloading) standardState = State.Idle
        }
    }

    fun remove(dataDir: File, tier: PokkaTier) {
        cancelDownload(tier)
        PokkaEngineHost.close()
        folder(dataDir, tier).deleteRecursively()
        File(File(dataDir, "models"), ".${folderName(tier)}.zip.part").delete()
        refresh(dataDir)
    }

    fun removeAll(dataDir: File) {
        cancelDownload(null)
        PokkaEngineHost.close()
        val modelsDir = File(dataDir, "models")
        for (tier in listOf(PokkaTier.MINI, PokkaTier.STANDARD)) {
            folder(dataDir, tier).deleteRecursively()
            File(modelsDir, ".${folderName(tier)}.zip.part").delete()
        }
        refresh(dataDir)
    }

    private suspend fun ensureTierInstalled(
        dataDir: File,
        tier: PokkaTier,
        onProgress: (Double) -> Unit,
    ) {
        if (installed(dataDir, tier)) {
            onProgress(1.0)
            return
        }
        val files = pokkaTierFiles(tier)
        if (files.isEmpty()) throw IOException("empty pokka manifest")
        val totalBytes = files.sumOf { it.sizeBytes.toLong() }.coerceAtLeast(1L)
        val modelsDir = File(dataDir, "models").apply { mkdirs() }
        val target = folder(dataDir, tier).apply { mkdirs() }

        // 1. Optional fast path: single archive from ModelScope / GitHub Releases `models-1`.
        val zipPart = File(modelsDir, ".${folderName(tier)}.zip.part")
        val archiveUrls = ModelDownload.candidateUrls(archiveName(tier))
        var archiveSucceeded = false
        try {
            ModelDownload.downloadWithResume(
                urls = archiveUrls,
                partFile = zipPart,
                expectedBytes = 0L,
                expectedBlake3 = null,
            ) { done, total ->
                val denom = maxOf(total, totalBytes, 1L)
                onProgress((done.toDouble() / denom.toDouble() * 0.95).coerceIn(0.0, 0.95))
            }
            onProgress(0.96)
            val stage = File(modelsDir, ".unpack-${folderName(tier)}")
            try {
                stage.deleteRecursively()
                uniffi.yuyue_core.unpackModel(zipPart.path, stage.path)
                val inner = File(stage, folderName(tier)).takeIf { it.isDirectory }
                    ?: File(stage, hfDir(tier)).takeIf { it.isDirectory }
                    ?: stage
                if (pokkaTierInstalled(inner.path, tier)) {
                    target.deleteRecursively()
                    if (!inner.renameTo(target)) inner.copyRecursively(target, overwrite = true)
                    archiveSucceeded = true
                }
            } finally {
                stage.deleteRecursively()
                zipPart.delete()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            // Archive may not be mirrored yet; remove temp and fall back to HF per-file download.
            zipPart.delete()
        }

        if (archiveSucceeded) {
            onProgress(1.0)
            return
        }

        // 2. Per-file SHA-256 verified fallback from `bgub/pokka` (hf-mirror.com in China / huggingface.co globally).
        val hfPrefix = "https://huggingface.co/bgub/pokka/resolve/main/${hfDir(tier)}/"
        var completedBytes = 0L
        for (f in files) {
            val dst = File(target, f.relPath)
            val wantSize = f.sizeBytes.toLong()
            if (dst.isFile && dst.length() == wantSize) {
                completedBytes += wantSize
            }
        }
        if (completedBytes > 0L) {
            onProgress((completedBytes.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 0.99))
        }

        for (f in files) {
            coroutineContext.ensureActive()
            val dst = File(target, f.relPath)
            val wantSize = f.sizeBytes.toLong()
            if (dst.isFile && dst.length() == wantSize) continue
            val parent = dst.parentFile ?: target
            parent.mkdirs()
            val part = File(parent, ".${dst.name}.part")
            val urls = ModelDownload.huggingFaceFallbackUrls(hfPrefix + f.relPath)
            val baseDone = completedBytes
            ModelDownload.downloadWithResume(
                urls = urls,
                partFile = part,
                expectedBytes = wantSize,
                expectedBlake3 = "sha256:${f.sha256}",
            ) { done, _ ->
                val overall = minOf(totalBytes, baseDone + minOf(done, wantSize))
                onProgress((overall.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 0.99))
            }
            dst.delete()
            if (!part.renameTo(dst)) {
                part.copyTo(dst, overwrite = true)
                part.delete()
            }
            completedBytes += wantSize
            onProgress((completedBytes.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 0.99))
        }

        if (!installed(dataDir, tier)) {
            throw IOException(t("Pokka 离线语音包校验未通过，请重新下载"))
        }
        onProgress(1.0)
    }
}

/**
 * 持有单个 `PokkaEngine` 实例，串行执行合成与本地克隆编码，并支持随时取消或切换档位。
 */
object PokkaEngineHost {
    private const val CACHE_VERSION = "pokka-1_1-v1"
    private const val SAMPLE_RATE = 24_000
    private const val MAX_CACHE_BYTES = 180L * 1024L * 1024L
    private const val MAX_MEM_CACHE = 8

    internal val dispatcher = OfflineVoiceInference.dispatcher("yuyue-pokka")
    private val cacheScope = CoroutineScope(Dispatchers.IO)
    private val lock = Mutex()
    private val memCache = object : LinkedHashMap<String, Speech>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Speech>?): Boolean =
            size > MAX_MEM_CACHE
    }

    @Volatile
    private var heldEngine: PokkaEngine? = null
    private var heldDir: String? = null
    private var heldTier: PokkaTier? = null
    private var writes = 0

    fun computeBackend(): PokkaCompute? = runCatching { heldEngine?.computeBackend() }.getOrNull()

    fun cancel() {
        runCatching { heldEngine?.cancel() }
    }

    fun prewarm(dataDir: File) {
        val tier = PokkaModel.activeTier(dataDir) ?: return
        val dirPath = PokkaModel.folder(dataDir, tier).path
        if (heldDir == dirPath && heldEngine != null) return
        cacheScope.launch(dispatcher) {
            lock.withLock {
                runCatching { openIfNeeded(dataDir, tier) }
            }
        }
    }

    fun invalidateMemCache() {
        synchronized(memCache) { memCache.clear() }
    }

    @Synchronized
    fun close() {
        runCatching { heldEngine?.cancel() }
        runCatching { heldEngine?.close() }
        heldEngine = null
        heldDir = null
        heldTier = null
        synchronized(memCache) { memCache.clear() }
    }

    private fun openIfNeeded(dataDir: File, tier: PokkaTier): PokkaEngine {
        val dirPath = PokkaModel.folder(dataDir, tier).path
        heldEngine?.let { eng ->
            if (heldDir == dirPath) return eng
        }
        if (!PokkaModel.installed(dataDir, tier)) {
            throw IllegalStateException(
                if (tier == PokkaTier.STANDARD) {
                    t("该语种需要下载 Pokka 标准版（约 497 MB）")
                } else {
                    t("Pokka 离线语音包尚未下载")
                },
            )
        }
        close()
        val eng = PokkaEngine.open(dirPath)
        heldDir = dirPath
        heldTier = eng.tier()
        heldEngine = eng
        return eng
    }

    suspend fun synthesize(
        dataDir: File,
        tier: PokkaTier,
        voiceRef: String,
        text: String,
        textLang: String,
        seed: ULong = 0uL,
    ): PokkaAudio = withContext(dispatcher) {
        lock.withLock {
            coroutineContext.ensureActive()
            val engine = openIfNeeded(dataDir, tier)
            if (!engine.supportsLanguage(textLang)) {
                throw IllegalStateException(t("该语种需要下载 Pokka 标准版（约 497 MB）"))
            }
            try {
                OfflineVoiceInference.runCancellable(onCancel = { engine.cancel() }) {
                    engine.synthesize(
                        voiceRef = voiceRef,
                        text = text,
                        textLang = textLang,
                        seed = seed,
                    )
                }
            } catch (e: CancellationException) {
                engine.cancel()
                throw e
            } catch (e: PokkaException.Failed) {
                if (e.kind == PokkaErrorKind.CANCELLED) {
                    throw CancellationException("pokka synthesis cancelled")
                }
                throw mapPokkaException(e)
            }
        }
    }

    suspend fun createVoice(
        dataDir: File,
        samples: FloatArray,
        sampleRate: Int,
        outPath: String,
    ): UInt = withContext(dispatcher) {
        lock.withLock {
            coroutineContext.ensureActive()
            val tier = PokkaModel.activeTier(dataDir)
                ?: throw IllegalStateException(t("Pokka 离线语音包尚未下载"))
            val engine = openIfNeeded(dataDir, tier)
            val sampleList = ArrayList<Float>(samples.size).apply {
                for (s in samples) add(s)
            }
            try {
                engine.createVoice(
                    samples = sampleList,
                    sampleRate = sampleRate.toUInt(),
                    outPath = outPath,
                )
            } catch (e: CancellationException) {
                engine.cancel()
                throw e
            } catch (e: PokkaException.Failed) {
                throw mapPokkaException(e)
            }
        }
    }

    internal suspend fun synthesizeSpeech(
        dataDir: File,
        cacheRoot: File,
        cacheKey: String,
        tier: PokkaTier,
        voiceRef: String,
        text: String,
        textLang: String,
    ): Speech? {
        readMemCache(cacheKey)?.let { return it }
        readCache(cacheRoot, cacheKey)?.let {
            putMemCache(cacheKey, it)
            return it
        }
        val audio = synthesize(
            dataDir = dataDir,
            tier = tier,
            voiceRef = voiceRef,
            text = text,
            textLang = textLang,
        )
        if (audio.samples.isEmpty()) return null
        val shorts = ShortArray(audio.samples.size) { i ->
            (audio.samples[i].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
        }
        val speech = Speech(shorts, audio.sampleRate.toInt().coerceAtLeast(8_000))
            .trimmingExcessTrailingSilence()
        putMemCache(cacheKey, speech)
        cacheScope.launch { writeCache(cacheRoot, cacheKey, speech) }
        return speech
    }

    private fun mapPokkaException(e: PokkaException.Failed): IllegalStateException = when (e.kind) {
        PokkaErrorKind.UNSUPPORTED_LANGUAGE -> IllegalStateException(t("该语种需要下载 Pokka 标准版（约 497 MB）"))
        PokkaErrorKind.NOT_FOUND -> IllegalStateException(t("Pokka 离线语音包尚未下载"))
        PokkaErrorKind.INVALID_VOICE -> IllegalStateException(t("参考音频有效语音过短，请重录后重试"))
        else -> IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }

    internal fun cacheKey(speakerId: String, tier: PokkaTier, language: String, text: String, salt: String = ""): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update("$CACHE_VERSION|${tier.name}|$speakerId|$salt|$language|$text".toByteArray())
        return md.digest().take(16).joinToString("") { "%02x".format(it) }
    }

    private fun readMemCache(key: String): Speech? = synchronized(memCache) { memCache[key] }

    private fun putMemCache(key: String, speech: Speech) {
        if (speech.samples.size > SAMPLE_RATE * 30) return
        synchronized(memCache) { memCache[key] = speech }
    }

    private fun cacheFile(cacheRoot: File, cacheKey: String): File =
        File(cacheRoot, "pokka/$cacheKey.pcm")

    private fun readCache(cacheRoot: File, cacheKey: String): Speech? {
        val f = cacheFile(cacheRoot, cacheKey)
        if (!f.isFile) return null
        val bytes = runCatching { f.readBytes() }.getOrNull() ?: return null
        if (bytes.size < 4 || bytes.size % 2 != 0) return null
        cacheScope.launch { runCatching { f.setLastModified(System.currentTimeMillis()) } }
        val sb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val shorts = ShortArray(sb.remaining()).also { sb.get(it) }
        return Speech(shorts, SAMPLE_RATE)
    }

    @Synchronized
    private fun writeCache(cacheRoot: File, cacheKey: String, speech: Speech) {
        runCatching {
            val f = cacheFile(cacheRoot, cacheKey)
            f.parentFile?.mkdirs()
            if (!f.isFile) {
                val bb = ByteBuffer.allocate(speech.samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
                bb.asShortBuffer().put(speech.samples)
                f.writeBytes(bb.array())
            }
            if (++writes % 24 == 0) {
                CardVoice.trimFolderToBytes(f.parentFile!!, MAX_CACHE_BYTES)
            }
        }
    }
}

/** Pokka 1.1 内置多语种离线旁白语音。 */
class PokkaVoice(val spec: PokkaVoiceSpec) : BookVoice {
    override val id: String = spec.id
    override val name: String = spec.name
    override val qualityName: String get() = t("Pokka 离线")
    override val isOffline: Boolean = true
    val summaryLine: String get() = spec.summary

    override fun speaks(tag: String): Boolean {
        val app = runCatching { YuyueApp.instance }.getOrNull()
        val targetTier = if (!spec.mini) {
            PokkaTier.STANDARD
        } else {
            app?.let { PokkaModel.activeTier(it.library.dataDir) } ?: PokkaTier.MINI
        }
        if (!PokkaModel.supportsLanguage(tag, targetTier)) return false
        return spec.lang.equals(PokkaModel.primaryLanguage(tag), ignoreCase = true)
    }

    override suspend fun render(text: String, language: String): Speech? {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        val dataDir = app.library.dataDir
        val targetTier = if (!spec.mini) {
            if (!PokkaModel.installed(dataDir, PokkaTier.STANDARD)) {
                throw IllegalStateException(t("该语种需要下载 Pokka 标准版（约 497 MB）"))
            }
            PokkaTier.STANDARD
        } else {
            PokkaModel.activeTier(dataDir)
                ?: throw IllegalStateException(t("Pokka 离线语音包尚未下载"))
        }
        val rawLang = language.ifBlank { spec.variety.ifBlank { spec.lang } }
        val targetLang = PokkaModel.normalizeLanguage(rawLang)
        val cacheKey = PokkaEngineHost.cacheKey(spec.id, targetTier, targetLang, plain)
        return PokkaEngineHost.synthesizeSpeech(
            dataDir = dataDir,
            cacheRoot = app.cacheDir,
            cacheKey = cacheKey,
            tier = targetTier,
            voiceRef = spec.voiceKey,
            text = plain,
            textLang = targetLang,
        ) ?: throw IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }
}

/** Pokka 1.1 本地克隆音色（由参考声音卡编码为 `.pkv`，无需参考文本，离线跨语种朗读）。 */
class PokkaClonedVoice(
    override val id: String,
    override val name: String,
    val voiceFile: File,
    val voiceLang: String,
) : BookVoice {
    override val qualityName: String get() = t("Pokka 本地克隆")
    override val isOffline: Boolean = true

    override fun speaks(tag: String): Boolean {
        val app = runCatching { YuyueApp.instance }.getOrNull()
        val tier = app?.let { PokkaModel.activeTier(it.library.dataDir) } ?: PokkaTier.MINI
        return PokkaModel.supportsLanguage(tag, tier)
    }

    override suspend fun render(text: String, language: String): Speech? {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        val dataDir = app.library.dataDir
        val tier = PokkaModel.activeTier(dataDir)
            ?: throw IllegalStateException(t("Pokka 离线语音包尚未下载"))
        if (!voiceFile.isFile) {
            throw IllegalStateException(t("未找到对应的本地克隆音频文件"))
        }
        val targetLang = PokkaModel.normalizeLanguage(language.ifBlank { voiceLang })
        val cacheKey = PokkaEngineHost.cacheKey(
            speakerId = id,
            tier = tier,
            language = targetLang,
            text = plain,
            salt = voiceFile.lastModified().toString(),
        )
        return PokkaEngineHost.synthesizeSpeech(
            dataDir = dataDir,
            cacheRoot = app.cacheDir,
            cacheKey = cacheKey,
            tier = tier,
            voiceRef = voiceFile.path,
            text = plain,
            textLang = targetLang,
        ) ?: throw IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }
}
