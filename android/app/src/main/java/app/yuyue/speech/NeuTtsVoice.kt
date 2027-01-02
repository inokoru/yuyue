package app.yuyue.speech

import android.app.ActivityManager
import android.content.Context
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
import uniffi.yuyue_core.NeuTtsEngine
import uniffi.yuyue_core.NeuTtsErrorKind
import uniffi.yuyue_core.NeuTtsException
import uniffi.yuyue_core.NeuTtsVoiceSpec
import uniffi.yuyue_core.neuttsBuiltinVoices
import uniffi.yuyue_core.neuttsNormalizeLanguage
import uniffi.yuyue_core.neuttsRuntimeAvailable
import uniffi.yuyue_core.neuttsSupportedLanguages
import java.io.File
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext

/**
 * 跨端 9 语超轻量离线神经旁白模型（`NeuTTS Mini 1`，约 67 MB，NeuTTS Open License v1.1）。
 *
 * - 支持中/英/日/韩/法/德/西/意/葡 9 语种、22 个内置音色；
 * - 原生推理库 `libneutts.so` 与规范化词表 `neutts-data` 在构建时随 arm64-v8a 打包，遥测已硬关闭；
 * - 下载复用 `ModelDownload`（国内魔搭镜像 + GitHub Releases 自动回退 + SHA-256 校验与断点续传）。
 */
object NeuTtsModel {
    const val FOLDER_NAME = "neutts-mini-1"
    const val DATA_FOLDER_NAME = "neutts-mini-1-data"

    const val BASE_BUNDLE_NAME = "neutts-mini-1-base.zip"
    const val BASE_BUNDLE_URL = "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-mini-1-base.zip"
    const val BASE_BUNDLE_DIGEST = "sha256:a10d917bb28273dec430da2dbf6ba651587f6ef7d1a1f8b67e22781dd43911f7"
    const val BASE_BUNDLE_BYTES = 69_814_342L
    const val TOTAL_MB = 67L

    const val JA_BUNDLE_NAME = "neutts-mini-1-ja.zip"
    const val JA_BUNDLE_URL = "https://github.com/inokoru/yuyue/releases/download/models-1/neutts-mini-1-ja.zip"
    const val JA_BUNDLE_DIGEST = "sha256:1a76d899cb1ca2f05ff5c418f5f06e0317a435df3db4bbf335596448ead92564"
    const val JA_BUNDLE_BYTES = 23_643_018L
    const val JA_TOTAL_MB = 23L

    const val BACKBONE_FILE = "neutts-backbone-q8_0.gguf"
    const val DECODER_FILE = "neutts-decoder-q8_0.gguf"

    private const val MIN_RAM_BYTES = 3_000_000_000L

    sealed interface State {
        data object Idle : State
        data class Downloading(val progress: Double) : State
        data object Ready : State
        data object Failed : State
        data object Unsupported : State
    }

    var deviceUnsupported by mutableStateOf(false)
        private set

    var runtimeAvailable by mutableStateOf(false)
        private set

    var state by mutableStateOf<State>(State.Idle)
        private set

    var jaState by mutableStateOf<State>(State.Idle)
        private set

    val readyEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 4)

    @Volatile
    internal var nativeLibDir: String? = null
        private set

    private val scope: CoroutineScope = MainScope()
    private var downloadJob: Job? = null
    private var jaDownloadJob: Job? = null
    private val downloadRunId = AtomicLong(0L)

    fun folder(dataDir: File): File = File(dataDir, "models/$FOLDER_NAME")

    fun bundledDataFolder(dataDir: File): File = File(dataDir, "models/$DATA_FOLDER_NAME")

    fun backboneFile(dataDir: File): File = File(folder(dataDir), BACKBONE_FILE)

    fun decoderFile(dataDir: File): File = File(folder(dataDir), DECODER_FILE)

    fun voiceFile(dataDir: File, voiceKey: String): File = File(folder(dataDir), "voices/$voiceKey.mtv")

    fun installed(dataDir: File): Boolean =
        !deviceUnsupported && backboneFile(dataDir).isFile && decoderFile(dataDir).isFile

    fun japaneseInstalled(dataDir: File): Boolean =
        !deviceUnsupported && File(folder(dataDir), "japanese/sys.dic").isFile

    fun dataDirPath(dataDir: File): String? {
        val local = File(folder(dataDir), "neutts-data")
        if (local.isDirectory) return local.path
        val extracted = bundledDataFolder(dataDir)
        if (extracted.isDirectory) return extracted.path
        return null
    }

    fun canRun(dataDir: File): Boolean = !deviceUnsupported && runtimeAvailable && installed(dataDir)

    val supportedLanguages: Set<String> by lazy {
        runCatching { neuttsSupportedLanguages().toSet() }
            .getOrDefault(setOf("zh", "en", "ja", "ko", "fr", "de", "es", "it", "pt"))
    }

    fun supportsLanguage(tag: String): Boolean {
        val trimmed = tag.trim()
        if (trimmed.isEmpty()) return false
        val primary = trimmed.replace('_', '-').substringBefore('-').lowercase()
        if (primary == "cmn" || primary == "jp") return true
        return primary in supportedLanguages
    }

    fun allSpeakers(): List<NeuTtsVoiceSpec> =
        runCatching { neuttsBuiltinVoices() }.getOrDefault(emptyList())

    fun voices(dataDir: File, tag: String? = null): List<NeuTtsVoice> {
        if (!canRun(dataDir)) return emptyList()
        val all = allSpeakers().map(::NeuTtsVoice)
        if (tag.isNullOrBlank()) return all
        if (!supportsLanguage(tag)) return emptyList()
        val want = primaryLanguage(tag)
        return all.filter { it.spec.lang.equals(want, ignoreCase = true) }
    }

    fun defaultNarrator(dataDir: File, tag: String): NeuTtsVoice? {
        if (!canRun(dataDir) || !supportsLanguage(tag)) return null
        val list = voices(dataDir, tag)
        return list.firstOrNull { it.spec.narrator } ?: list.firstOrNull()
    }

    fun defaultNarrator(tag: String): NeuTtsVoice? {
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        return defaultNarrator(app.library.dataDir, tag)
    }

    fun find(dataDir: File, id: String): NeuTtsVoice? {
        if (!id.startsWith("neutts.") || !canRun(dataDir)) return null
        return allSpeakers().firstOrNull { it.id == id }?.let(::NeuTtsVoice)
    }

    internal fun primaryLanguage(tag: String): String =
        runCatching { neuttsNormalizeLanguage(tag) }
            .getOrDefault(tag.trim().replace('_', '-').lowercase())
            .substringBefore('-')
            .lowercase()

    fun init(context: Context, dataDir: File) {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        deviceUnsupported = info.totalMem in 1 until MIN_RAM_BYTES
        nativeLibDir = context.applicationInfo?.nativeLibraryDir
        if (deviceUnsupported) {
            runtimeAvailable = false
            state = State.Unsupported
            jaState = State.Unsupported
            return
        }
        val appCtx = context.applicationContext
        scope.launch {
            val (rtOk, isInst, isJa) = withContext(Dispatchers.IO) {
                extractBundledAssetsIfNeeded(appCtx, dataDir)
                val ok = runCatching { neuttsRuntimeAvailable(nativeLibDir) }.getOrDefault(false)
                Triple(ok, installed(dataDir), japaneseInstalled(dataDir))
            }
            runtimeAvailable = rtOk
            if (state !is State.Downloading) {
                state = when {
                    !rtOk -> State.Unsupported
                    isInst -> State.Ready
                    else -> State.Idle
                }
            }
            if (jaState !is State.Downloading) {
                jaState = if (isJa) State.Ready else State.Idle
            }
        }
    }

    fun refresh(dataDir: File) {
        if (deviceUnsupported) {
            downloadRunId.incrementAndGet()
            state = State.Unsupported
            jaState = State.Unsupported
            return
        }
        if (state !is State.Downloading) {
            downloadRunId.incrementAndGet()
            state = when {
                !runtimeAvailable -> State.Unsupported
                installed(dataDir) -> State.Ready
                else -> State.Idle
            }
        }
        if (jaState !is State.Downloading) {
            jaState = if (japaneseInstalled(dataDir)) State.Ready else State.Idle
        }
    }

    fun startDownload(dataDir: File) {
        if (deviceUnsupported || !runtimeAvailable || downloadJob != null) return
        if (installed(dataDir)) {
            downloadRunId.incrementAndGet()
            state = State.Ready
            return
        }
        val runId = downloadRunId.incrementAndGet()
        state = State.Downloading(0.0)
        downloadJob = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    ensureBaseInstalled(dataDir) { frac ->
                        if (frac < 1.0 && downloadRunId.get() == runId) {
                            scope.launch {
                                if (downloadRunId.get() == runId && state is State.Downloading) {
                                    state = State.Downloading(frac.coerceIn(0.0, 0.99))
                                }
                            }
                        }
                    }
                }
                downloadRunId.compareAndSet(runId, runId + 1)
                state = if (installed(dataDir)) State.Ready else State.Failed
                if (state is State.Ready) {
                    readyEvents.tryEmit(Unit)
                }
            } catch (e: CancellationException) {
                downloadRunId.incrementAndGet()
                if (!installed(dataDir)) state = State.Idle
                throw e
            } catch (_: Throwable) {
                downloadRunId.compareAndSet(runId, runId + 1)
                state = State.Failed
            } finally {
                downloadJob = null
            }
        }
    }

    fun cancelDownload() {
        downloadRunId.incrementAndGet()
        downloadJob?.cancel()
        downloadJob = null
        if (state is State.Downloading) {
            state = State.Idle
        }
    }

    fun startJapaneseDownload(dataDir: File) {
        if (deviceUnsupported || !runtimeAvailable || jaDownloadJob != null) return
        if (japaneseInstalled(dataDir)) {
            jaState = State.Ready
            return
        }
        jaState = State.Downloading(0.0)
        jaDownloadJob = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    ensureJapaneseInstalled(dataDir) { frac ->
                        if (frac < 1.0) {
                            scope.launch {
                                if (jaState is State.Downloading) {
                                    jaState = State.Downloading(frac.coerceIn(0.0, 0.99))
                                }
                            }
                        }
                    }
                }
                jaState = if (japaneseInstalled(dataDir)) State.Ready else State.Failed
            } catch (e: CancellationException) {
                jaState = if (japaneseInstalled(dataDir)) State.Ready else State.Idle
                throw e
            } catch (_: Throwable) {
                jaState = State.Failed
            } finally {
                jaDownloadJob = null
            }
        }
    }

    fun cancelJapaneseDownload() {
        jaDownloadJob?.cancel()
        jaDownloadJob = null
        if (jaState is State.Downloading) jaState = State.Idle
    }

    fun deleteInstalledModel(dataDir: File) {
        cancelDownload()
        cancelJapaneseDownload()
        NeuTtsVoice.Engine.close()
        folder(dataDir).deleteRecursively()
        File(File(dataDir, "models"), ".$FOLDER_NAME.zip.part").delete()
        File(File(dataDir, "models"), ".$JA_BUNDLE_NAME.part").delete()
        refresh(dataDir)
    }

    private suspend fun ensureBaseInstalled(dataDir: File, onProgress: (Double) -> Unit) {
        if (installed(dataDir)) {
            onProgress(1.0)
            return
        }
        val modelsDir = File(dataDir, "models").apply { mkdirs() }
        val dst = folder(dataDir)
        val zipPart = File(modelsDir, ".$FOLDER_NAME.zip.part")
        val urls = ModelDownload.candidateUrls(BASE_BUNDLE_NAME, BASE_BUNDLE_URL)

        ModelDownload.downloadWithResume(
            urls = urls,
            partFile = zipPart,
            expectedBytes = BASE_BUNDLE_BYTES,
            expectedBlake3 = BASE_BUNDLE_DIGEST,
        ) { done, total ->
            val denom = maxOf(total, BASE_BUNDLE_BYTES, 1L)
            onProgress((done.toDouble() / denom.toDouble()).coerceIn(0.0, 0.95))
        }
        onProgress(0.97)
        val unpack = File(modelsDir, ".unpack-$FOLDER_NAME")
        try {
            unpack.deleteRecursively()
            uniffi.yuyue_core.unpackModel(zipPart.path, unpack.path)
            val inner = File(unpack, FOLDER_NAME).takeIf { it.isDirectory } ?: unpack
            dst.deleteRecursively()
            if (!inner.renameTo(dst)) inner.copyRecursively(dst, overwrite = true)
        } finally {
            unpack.deleteRecursively()
            zipPart.delete()
        }
        onProgress(1.0)
    }

    private suspend fun ensureJapaneseInstalled(dataDir: File, onProgress: (Double) -> Unit) {
        if (japaneseInstalled(dataDir)) {
            onProgress(1.0)
            return
        }
        val dir = folder(dataDir).apply { mkdirs() }
        val zipPart = File(dir, ".$JA_BUNDLE_NAME.part")
        val urls = ModelDownload.candidateUrls(JA_BUNDLE_NAME, JA_BUNDLE_URL)
        ModelDownload.downloadWithResume(
            urls = urls,
            partFile = zipPart,
            expectedBytes = JA_BUNDLE_BYTES,
            expectedBlake3 = JA_BUNDLE_DIGEST,
        ) { done, total ->
            val denom = maxOf(total, JA_BUNDLE_BYTES, 1L)
            onProgress((done.toDouble() / denom.toDouble()).coerceIn(0.0, 0.95))
        }
        onProgress(0.97)
        val unpack = File(dir, ".unpack-ja")
        try {
            unpack.deleteRecursively()
            uniffi.yuyue_core.unpackModel(zipPart.path, unpack.path)
            unpack.listFiles()?.forEach { item ->
                val target = File(dir, item.name)
                target.deleteRecursively()
                if (!item.renameTo(target)) item.copyRecursively(target, overwrite = true)
            }
        } finally {
            unpack.deleteRecursively()
            zipPart.delete()
        }
        onProgress(1.0)
    }

    private fun extractBundledAssetsIfNeeded(context: Context, dataDir: File) {
        val am = context.assets
        val top = runCatching { am.list("neutts-data") }.getOrNull()
        if (top.isNullOrEmpty()) return
        val dst = bundledDataFolder(dataDir)
        val marker = File(dst, ".extracted-v2.0.0")
        if (marker.isFile) return
        runCatching {
            dst.deleteRecursively()
            dst.mkdirs()
            copyAssetDir(am, "neutts-data", dst)
            marker.writeText("2.0.0")
        }
    }

    private fun copyAssetDir(am: android.content.res.AssetManager, assetPath: String, targetDir: File) {
        val children = am.list(assetPath).orEmpty()
        if (children.isEmpty()) {
            targetDir.parentFile?.mkdirs()
            am.open(assetPath).use { input ->
                targetDir.outputStream().use { output -> input.copyTo(output) }
            }
            return
        }
        targetDir.mkdirs()
        for (child in children) {
            copyAssetDir(am, "$assetPath/$child", File(targetDir, child))
        }
    }
}

class NeuTtsVoice(val spec: NeuTtsVoiceSpec) : BookVoice {
    override val id: String = spec.id
    override val name: String = spec.name
    override val qualityName: String get() = t("NeuTTS 离线")
    override val isOffline: Boolean = true
    val summaryLine: String get() = spec.summary

    override fun speaks(tag: String): Boolean {
        if (!NeuTtsModel.supportsLanguage(tag)) return false
        return spec.lang.equals(NeuTtsModel.primaryLanguage(tag), ignoreCase = true)
    }

    override suspend fun render(text: String, language: String): Speech? = withContext(Engine.dispatcher) {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return@withContext null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return@withContext null
        val dataDir = app.library.dataDir
        if (!NeuTtsModel.canRun(dataDir)) return@withContext null

        val targetLang = neuttsNormalizeLanguage(language.ifBlank { spec.lang })
        if (targetLang == "ja" && !NeuTtsModel.japaneseInstalled(dataDir)) {
            throw IllegalStateException(t("日文离线朗读需要先下载日文词典（约 23 MB）"))
        }
        val voiceFile = NeuTtsModel.voiceFile(dataDir, spec.voiceKey)
        if (!voiceFile.isFile) {
            throw IllegalStateException(t("未找到对应的 NeuTTS 音色文件"))
        }

        val cacheKey = Engine.cacheKey(spec.id, targetLang, plain)
        Engine.readMemCache(cacheKey)?.let { return@withContext it }
        Engine.readCache(app.cacheDir, cacheKey)?.let {
            Engine.putMemCache(cacheKey, it)
            return@withContext it
        }
        val speech = Engine.synthesize(
            dataDir = dataDir,
            cacheRoot = app.cacheDir,
            cacheKey = cacheKey,
            voicePath = voiceFile.path,
            transcript = spec.transcript,
            voiceLang = spec.lang,
            text = plain,
            textLang = targetLang,
        )
        speech ?: throw IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }

    object Engine {
        private const val CACHE_VERSION = "neutts-mini-1-v1"
        private const val SAMPLE_RATE = 24_000
        private const val MAX_CACHE_BYTES = 180L * 1024L * 1024L
        private const val MAX_MEM_CACHE = 8

        internal val dispatcher = OfflineVoiceInference.dispatcher("yuyue-neutts")
        private val cacheScope = CoroutineScope(Dispatchers.IO)
        private val lock = Mutex()
        private val memCache = object : LinkedHashMap<String, Speech>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Speech>?): Boolean =
                size > MAX_MEM_CACHE
        }
        private var heldDir: String? = null
        private var heldEngine: NeuTtsEngine? = null
        private var writes = 0

        @Synchronized
        fun close() {
            runCatching { heldEngine?.cancel() }
            runCatching { heldEngine?.close() }
            heldEngine = null
            heldDir = null
            synchronized(memCache) { memCache.clear() }
        }

        fun cancel() {
            runCatching { heldEngine?.cancel() }
        }

        fun prewarm(dataDir: File) {
            val dirPath = NeuTtsModel.folder(dataDir).path
            if (heldDir == dirPath && heldEngine != null) return
            if (!NeuTtsModel.canRun(dataDir)) return
            cacheScope.launch(dispatcher) {
                lock.withLock {
                    runCatching { openIfNeeded(dataDir) }
                }
            }
        }

        internal fun readMemCache(key: String): Speech? = synchronized(memCache) { memCache[key] }

        internal fun putMemCache(key: String, speech: Speech) {
            if (speech.samples.size > SAMPLE_RATE * 30) return
            synchronized(memCache) { memCache[key] = speech }
        }

        private fun openIfNeeded(dataDir: File): NeuTtsEngine? {
            val dirPath = NeuTtsModel.folder(dataDir).path
            heldEngine?.let { eng ->
                if (heldDir == dirPath) return eng
            }
            if (!NeuTtsModel.canRun(dataDir)) return null
            close()
            val eng = NeuTtsEngine.open(
                backbonePath = NeuTtsModel.backboneFile(dataDir).path,
                decoderPath = NeuTtsModel.decoderFile(dataDir).path,
                dataDir = NeuTtsModel.dataDirPath(dataDir),
                threads = OfflineVoiceInference.inferenceThreads().toUInt(),
                useNeuralEngine = false,
                hintDir = NeuTtsModel.nativeLibDir,
            )
            heldDir = dirPath
            heldEngine = eng
            return eng
        }

        suspend fun synthesize(
            dataDir: File,
            cacheRoot: File,
            cacheKey: String,
            voicePath: String,
            transcript: String,
            voiceLang: String,
            text: String,
            textLang: String,
        ): Speech? = lock.withLock {
            readMemCache(cacheKey)?.let { return@withLock it }
            coroutineContext.ensureActive()
            val engine = openIfNeeded(dataDir) ?: return@withLock null
            val audio = try {
                OfflineVoiceInference.runCancellable(onCancel = { engine.cancel() }) {
                    engine.synthesize(
                        voicePath = voicePath,
                        transcript = transcript,
                        voiceLang = voiceLang,
                        text = text,
                        textLang = textLang,
                        seed = 0uL,
                    )
                }
            } catch (e: CancellationException) {
                engine.cancel()
                throw e
            } catch (e: NeuTtsException.Failed) {
                if (e.kind == NeuTtsErrorKind.CANCELLED) {
                    throw CancellationException("neutts synthesis cancelled")
                }
                throw e
            }
            if (audio.samples.isEmpty()) return@withLock null
            val shorts = ShortArray(audio.samples.size) { i ->
                (audio.samples[i].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
            }
            val speech = Speech(shorts, audio.sampleRate.toInt().coerceAtLeast(8_000))
                .trimmingExcessTrailingSilence()
            coroutineContext.ensureActive()
            putMemCache(cacheKey, speech)
            cacheScope.launch { writeCache(cacheRoot, cacheKey, speech) }
            speech
        }

        internal fun cacheKey(speakerId: String, language: String, text: String): String {
            val md = MessageDigest.getInstance("SHA-256")
            md.update("$CACHE_VERSION|$speakerId|$language|$text".toByteArray())
            return md.digest().take(16).joinToString("") { "%02x".format(it) }
        }

        private fun cacheFile(cacheRoot: File, cacheKey: String): File =
            File(cacheRoot, "neutts/$cacheKey.pcm")

        fun readCache(cacheRoot: File, cacheKey: String): Speech? {
            val f = cacheFile(cacheRoot, cacheKey)
            if (!f.isFile) return null
            val bytes = runCatching { f.readBytes() }.getOrNull() ?: return null
            if (bytes.size < 4 || bytes.size % 2 != 0) return null
            cacheScope.launch { runCatching { f.setLastModified(System.currentTimeMillis()) } }
            val sb = java.nio.ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
            val shorts = ShortArray(sb.remaining()).also { sb.get(it) }
            return Speech(shorts, SAMPLE_RATE)
        }

        @Synchronized
        fun writeCache(cacheRoot: File, cacheKey: String, speech: Speech) {
            runCatching {
                val f = cacheFile(cacheRoot, cacheKey)
                f.parentFile?.mkdirs()
                if (!f.isFile) {
                    val bb = java.nio.ByteBuffer.allocate(speech.samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
                    bb.asShortBuffer().put(speech.samples)
                    f.writeBytes(bb.array())
                }
                if (++writes % 24 == 0) {
                    CardVoice.trimFolderToBytes(f.parentFile!!, MAX_CACHE_BYTES)
                }
            }
        }
    }
}
