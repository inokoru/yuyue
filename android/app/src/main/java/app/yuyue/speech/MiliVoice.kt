package app.yuyue.speech

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.YuyueApp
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
import uniffi.yuyue_core.MiliAudio
import uniffi.yuyue_core.MiliEngine
import uniffi.yuyue_core.MiliErrorKind
import uniffi.yuyue_core.MiliException
import uniffi.yuyue_core.MiliManifestFile
import uniffi.yuyue_core.MiliVoiceSpec
import uniffi.yuyue_core.miliBuiltinVoices
import uniffi.yuyue_core.miliBundleFiles
import uniffi.yuyue_core.miliBundleInstalled
import uniffi.yuyue_core.miliSupportsLanguage
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext

/**
 * 跨端超轻量中英双语离线神经朗读模型（`米粒 mili-tts` v0.3.1，Apache-2.0，纯 Rust 引擎）。
 *
 * - 总下载体积约 8.5 MB（5.07 MB Q8 双语主干 + 3 × 126 KiB FiLM 音色适配器 + 3.00 MB `mili-yomi-zh` 多音字与停顿模型）；
 * - 峰值内存约 78 MB，所有设备均可流畅运行；
 * - 三个音色（苏晴、林溪、陆川）均原生支持中文、英文及中英混排；
 * - 下载优先尝试魔搭（ModelScope）/ GitHub Releases 单包归档，未同步或失败时自动回退至
 *   `hf-mirror.com` / `huggingface.co` 与上游 GitHub Release 逐文件断点续传，全链路核对 SHA-256。
 */
object MiliModel {
    const val FOLDER_NAME = "mili-tts-0_3_1"
    const val ARCHIVE_NAME = "mili-tts-0_3_1.zip"
    const val TOTAL_MB_LABEL = "8.5 MB"
    const val HF_BASE = "https://huggingface.co/kevinzhow/mili-tts/resolve/v0.3.1/"
    const val UPSTREAM_RELEASE_BASE = "https://github.com/kevinzhow/mili-tts/releases/download/"

    const val deviceUnsupported: Boolean = false

    sealed interface State {
        data object Idle : State
        data class Downloading(val progress: Double) : State
        data object Ready : State
        data object Failed : State
    }

    var state by mutableStateOf<State>(State.Idle)
        private set

    val isDownloading: Boolean
        get() = state is State.Downloading

    val readyEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 4)

    private val scope: CoroutineScope = MainScope()
    private var downloadJob: Job? = null
    private val runId = AtomicLong(0L)

    fun folder(dataDir: File): File = File(dataDir, "models/$FOLDER_NAME")

    fun installed(dataDir: File): Boolean =
        runCatching { miliBundleInstalled(folder(dataDir).path) }.getOrDefault(false)

    fun canRun(dataDir: File): Boolean = installed(dataDir)

    fun isReadyToSpeak(dataDir: File): Boolean = installed(dataDir)

    fun isReadyToSpeak(): Boolean {
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return false
        return installed(app.library.dataDir)
    }

    fun supportsLanguage(tag: String?): Boolean {
        val trimmed = tag?.trim().orEmpty()
        if (trimmed.isEmpty()) return false
        return runCatching { miliSupportsLanguage(trimmed) }.getOrElse {
            val norm = trimmed.replace('_', '-').lowercase()
            if (norm == "yue" || norm.startsWith("yue-") || norm.startsWith("zh-hk") ||
                norm.startsWith("zh-mo") || norm.startsWith("zh-yue")
            ) {
                return false
            }
            val primary = norm.substringBefore('-')
            primary == "zh" || primary == "cmn" || primary == "en"
        }
    }

    fun allSpeakers(): List<MiliVoiceSpec> =
        runCatching { miliBuiltinVoices() }.getOrDefault(emptyList())

    fun bundleManifest(): List<MiliManifestFile> =
        runCatching { miliBundleFiles() }.getOrDefault(emptyList())

    fun voices(dataDir: File): List<MiliVoice> {
        if (!installed(dataDir)) return emptyList()
        return allSpeakers().map(::MiliVoice)
    }

    fun voices(dataDir: File, language: String): List<MiliVoice> {
        if (!installed(dataDir) || !supportsLanguage(language)) return emptyList()
        return allSpeakers().map(::MiliVoice)
    }

    fun defaultNarrator(dataDir: File, language: String): MiliVoice? {
        if (!installed(dataDir) || !supportsLanguage(language)) return null
        val list = voices(dataDir, language)
        return list.firstOrNull { it.spec.narrator } ?: list.firstOrNull()
    }

    fun defaultNarrator(language: String): MiliVoice? {
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        return defaultNarrator(app.library.dataDir, language)
    }

    fun find(dataDir: File, id: String): MiliVoice? {
        if (!id.startsWith("mili.") || !installed(dataDir)) return null
        return allSpeakers().firstOrNull { it.id == id }?.let(::MiliVoice)
    }

    fun init(dataDir: File) {
        refresh(dataDir)
    }

    fun refresh(dataDir: File) {
        if (state is State.Downloading) return
        state = if (installed(dataDir)) State.Ready else State.Idle
    }

    fun startDownload(dataDir: File) {
        if (downloadJob?.isActive == true) return
        if (installed(dataDir)) {
            state = State.Ready
            return
        }
        val myRun = runId.incrementAndGet()
        state = State.Downloading(0.0)
        downloadJob = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    ensureInstalled(dataDir) { p ->
                        if (p < 1.0 && runId.get() == myRun) {
                            scope.launch {
                                if (runId.get() == myRun && state is State.Downloading) {
                                    state = State.Downloading(p.coerceIn(0.0, 0.99))
                                }
                            }
                        }
                    }
                }
                if (runId.get() == myRun) {
                    val ok = withContext(Dispatchers.IO) { installed(dataDir) }
                    state = if (ok) State.Ready else State.Failed
                    if (ok) readyEvents.tryEmit(Unit)
                }
            } catch (_: CancellationException) {
                if (runId.get() == myRun && state !is State.Ready) {
                    state = State.Idle
                }
            } catch (_: Throwable) {
                if (runId.get() == myRun) {
                    state = State.Failed
                }
            }
        }
    }

    fun cancelDownload() {
        runId.incrementAndGet()
        downloadJob?.cancel()
        downloadJob = null
        if (state !is State.Ready) state = State.Idle
    }

    fun removeInstalled(dataDir: File) {
        cancelDownload()
        scope.launch {
            withContext(Dispatchers.IO) {
                MiliEngineHost.close()
                folder(dataDir).deleteRecursively()
                File(dataDir, "models/.$FOLDER_NAME.zip.part").delete()
            }
            refresh(dataDir)
        }
    }

    private suspend fun ensureInstalled(
        dataDir: File,
        onProgress: (Double) -> Unit,
    ) {
        val target = folder(dataDir)
        if (installed(dataDir)) {
            onProgress(1.0)
            return
        }

        val files: List<MiliManifestFile> = miliBundleFiles()
        val totalBytes = files.sumOf { it.sizeBytes.toLong() }.coerceAtLeast(1L)
        val modelsRoot = File(dataDir, "models").apply { mkdirs() }
        target.mkdirs()

        // 1. Fast path: single zip archive from ModelScope / GitHub Releases `models-1`.
        val zipPart = File(modelsRoot, ".$FOLDER_NAME.zip.part")
        val archiveUrls = ModelDownload.candidateUrls(ARCHIVE_NAME)
        var archiveSucceeded = false
        try {
            ModelDownload.downloadWithResume(
                urls = archiveUrls,
                partFile = zipPart,
                expectedBytes = 0L,
                expectedBlake3 = null,
            ) { done, total ->
                val denom = maxOf(total, totalBytes, 1L)
                onProgress(((done.toDouble() / denom.toDouble()) * 0.95).coerceIn(0.0, 0.95))
            }
            val stage = File(modelsRoot, ".$FOLDER_NAME-unpack-${System.currentTimeMillis()}")
            try {
                stage.deleteRecursively()
                uniffi.yuyue_core.unpackModel(zipPart.path, stage.path)
                val nested = File(stage, FOLDER_NAME)
                val inner = if (nested.isDirectory) nested else stage
                if (miliBundleInstalled(inner.path)) {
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
            zipPart.delete()
        }

        if (archiveSucceeded) {
            onProgress(1.0)
            return
        }

        // 2. Per-file SHA-256 verified fallback from hf-mirror / Hugging Face and upstream GitHub Releases.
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
            val urls = buildList {
                addAll(ModelDownload.huggingFaceFallbackUrls(HF_BASE + f.hfPath))
                add("${UPSTREAM_RELEASE_BASE}${f.githubTag}/${f.relPath}")
            }.distinct()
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

        if (!installed(dataDir)) {
            throw IOException(t("米粒离线语音包校验未通过，请重新下载"))
        }
        onProgress(1.0)
    }
}

/** 持有单个 `MiliEngine` 实例，串行执行中英双语合成，支持缓存与随时取消。 */
object MiliEngineHost {
    private const val CACHE_VERSION = "mili-0_3_1-v1"
    private const val SAMPLE_RATE = 24_000
    private const val MAX_CACHE_BYTES = 120L * 1024L * 1024L
    private const val MAX_MEM_CACHE = 8

    internal val dispatcher = OfflineVoiceInference.dispatcher("yuyue-mili")
    private val cacheScope = CoroutineScope(Dispatchers.IO)
    private val lock = Mutex()
    private val memCache = object : LinkedHashMap<String, Speech>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Speech>?): Boolean =
            size > MAX_MEM_CACHE
    }

    @Volatile
    private var heldEngine: MiliEngine? = null
    private var heldDir: String? = null
    private var writes = 0

    fun cancel() {
        runCatching { heldEngine?.cancel() }
    }

    fun prewarm(dataDir: File) {
        val dirPath = MiliModel.folder(dataDir).path
        if (heldDir == dirPath && heldEngine != null) return
        if (!MiliModel.installed(dataDir)) return
        cacheScope.launch(dispatcher) {
            lock.withLock {
                runCatching { openIfNeeded(dataDir) }
            }
        }
    }

    @Synchronized
    fun close() {
        runCatching { heldEngine?.cancel() }
        runCatching { heldEngine?.close() }
        heldEngine = null
        heldDir = null
        synchronized(memCache) { memCache.clear() }
    }

    private fun openIfNeeded(dataDir: File): MiliEngine {
        val dirPath = MiliModel.folder(dataDir).path
        heldEngine?.let { eng ->
            if (heldDir == dirPath) return eng
        }
        if (!MiliModel.installed(dataDir)) {
            throw IllegalStateException(t("米粒离线语音包尚未下载"))
        }
        close()
        val eng = MiliEngine.open(dirPath)
        heldDir = dirPath
        heldEngine = eng
        return eng
    }

    suspend fun synthesize(
        dataDir: File,
        voiceKey: String,
        text: String,
        speedScale: Float = 1.0f,
        seed: UInt = 0u,
    ): MiliAudio = withContext(dispatcher) {
        lock.withLock {
            coroutineContext.ensureActive()
            val engine = openIfNeeded(dataDir)
            try {
                OfflineVoiceInference.runCancellable(onCancel = { engine.cancel() }) {
                    engine.synthesize(
                        voiceKey = voiceKey,
                        text = text,
                        speedScale = speedScale,
                        seed = seed,
                    )
                }
            } catch (e: CancellationException) {
                engine.cancel()
                throw e
            } catch (e: MiliException.Failed) {
                if (e.kind == MiliErrorKind.CANCELLED) {
                    throw CancellationException("mili synthesis cancelled")
                }
                throw mapMiliException(e)
            }
        }
    }

    internal suspend fun synthesizeSpeech(
        dataDir: File,
        cacheRoot: File,
        cacheKey: String,
        voiceKey: String,
        text: String,
    ): Speech? {
        readMemCache(cacheKey)?.let { return it }
        readCache(cacheRoot, cacheKey)?.let {
            putMemCache(cacheKey, it)
            return it
        }
        val audio = synthesize(
            dataDir = dataDir,
            voiceKey = voiceKey,
            text = text,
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

    private fun mapMiliException(e: MiliException.Failed): IllegalStateException = when (e.kind) {
        MiliErrorKind.NOT_FOUND -> IllegalStateException(t("米粒离线语音包尚未下载"))
        else -> IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }

    internal fun cacheKey(speakerId: String, text: String): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update("$CACHE_VERSION|$speakerId|$text".toByteArray())
        return md.digest().take(16).joinToString("") { "%02x".format(it) }
    }

    private fun readMemCache(key: String): Speech? = synchronized(memCache) { memCache[key] }

    private fun putMemCache(key: String, speech: Speech) {
        if (speech.samples.size > SAMPLE_RATE * 30) return
        synchronized(memCache) { memCache[key] = speech }
    }

    private fun cacheFile(cacheRoot: File, cacheKey: String): File =
        File(cacheRoot, "mili/$cacheKey.pcm")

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

/** 米粒（mili-tts v0.3.1）内置中英双语离线旁白语音。 */
class MiliVoice(val spec: MiliVoiceSpec) : BookVoice {
    override val id: String = spec.id
    override val name: String = spec.name
    override val qualityName: String get() = t("米粒离线")
    override val isOffline: Boolean = true
    val summaryLine: String get() = spec.summary

    override fun speaks(tag: String): Boolean = MiliModel.supportsLanguage(tag)

    override suspend fun render(text: String, language: String): Speech? {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        val dataDir = app.library.dataDir
        if (!MiliModel.installed(dataDir)) {
            throw IllegalStateException(t("米粒离线语音包尚未下载"))
        }
        val cacheKey = MiliEngineHost.cacheKey(spec.id, plain)
        return MiliEngineHost.synthesizeSpeech(
            dataDir = dataDir,
            cacheRoot = app.cacheDir,
            cacheKey = cacheKey,
            voiceKey = spec.voiceKey,
            text = plain,
        ) ?: throw IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }
}
