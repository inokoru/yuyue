package app.yuyue.speech

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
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
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.KokoroSpeaker
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.LongBuffer
import java.nio.channels.FileChannel
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicLong
import kotlin.coroutines.coroutineContext

/**
 * 语阅跨端轻量离线语音 (`models/kokoro-v1_1-1/`, `Kokoro-82M-v1.1-zh Int8`, Apache-2.0).
 *
 * 125 MB 打包体积，统一走 ONNX Runtime 单次前向合成 24 kHz 音频，内含 16 个精选的中英自然音色。
 * 支持多源自动回退（魔搭 / GitHub Releases / HuggingFace 镜像）与 BLAKE3 强校验。
 */
object KokoroModel {
    const val NAME = "kokoro-v1_1-1"
    const val ZIP_DIGEST = "0fb9a0af735001f293549bfcf096c0a2e834472b419ecdbbd1d83531c3b791a3"
    const val ZIP_BYTES = 131_005_940L
    const val TOTAL_MB = 125L

    private const val HF_REPO = "csukuangfj/kokoro-int8-multi-lang-v1_1"
    private const val MIN_RAM_BYTES = 2_800_000_000L

    private data class DirectFile(
        val localName: String,
        val remoteName: String,
        val bytes: Long,
        val blake3: String,
    )

    private val directFiles = listOf(
        DirectFile("model.int8.onnx", "model.int8.onnx", 114_203_914L, "9c85d5920c66ca9ff88844b0de859df9badc29a3cada0e3696b993f111cf58b6"),
        DirectFile("voices.bin", "voices.bin", 53_790_720L, "07d6924043f9d4b7fb13149f74ee702321c9a02baadf743bc9c307499471bcd6"),
        DirectFile("tokens.txt", "tokens.txt", 1_111L, "6f6916d8b098628f18a2d4c66cf9a38af6de85e78ba8343a8787ff4bd9630885"),
        DirectFile("lexicon-zh.txt", "lexicon-zh.txt", 2_120_131L, "d1c4160a6ffcee2fdba5b1a42c3c358f0eec8063935cac22db341ebfee782950"),
        DirectFile("lexicon-us-en.txt", "lexicon-us-en.txt", 5_956_885L, "6c7e13b534ce7bf20884295e1ae3687010ed444ad01ef9a101d23a9dbef3a01e"),
    )

    sealed interface State {
        data object Idle : State
        data object Metered : State
        data class Downloading(val progress: Double) : State
        data object Ready : State
        data object Failed : State
        data object Unsupported : State
    }

    var deviceUnsupported by mutableStateOf(false)
        private set

    var state by mutableStateOf<State>(State.Idle)
        private set

    val readyEvents = MutableSharedFlow<Unit>(extraBufferCapacity = 4)

    private val scope: CoroutineScope = MainScope()
    private var downloadJob: Job? = null
    private val downloadRunId = AtomicLong(0L)

    internal fun applyDownloadProgress(runId: Long, frac: Double): Boolean {
        if (downloadRunId.get() != runId) return false
        if (state !is State.Downloading) return false
        if (frac >= 1.0) return false
        state = State.Downloading(frac.coerceIn(0.0, 0.99))
        return true
    }

    internal fun beginDownloadRun(): Long {
        val runId = downloadRunId.incrementAndGet()
        state = State.Downloading(0.0)
        return runId
    }

    internal fun finishDownloadRun(runId: Long, terminalState: State) {
        downloadRunId.compareAndSet(runId, runId + 1)
        state = terminalState
    }

    fun folder(dataDir: File) = File(dataDir, "models/$NAME")

    fun installed(dataDir: File): Boolean {
        val dir = folder(dataDir)
        return directFiles.all { File(dir, it.localName).isFile }
    }

    fun canRun(dataDir: File): Boolean = !deviceUnsupported && installed(dataDir)

    fun init(context: Context, core: YuyueCore, dataDir: File) {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val info = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(info)
        deviceUnsupported = info.totalMem in 1 until MIN_RAM_BYTES
        if (deviceUnsupported) {
            state = State.Unsupported
            return
        }
        scope.launch {
            val isInstalled = withContext(Dispatchers.IO) {
                if (installed(dataDir)) {
                    runCatching { core.kokoroSetDir(folder(dataDir).path) }
                    true
                } else false
            }
            if (isInstalled && state !is State.Ready) state = State.Ready
        }
    }

    fun register(core: YuyueCore, dataDir: File) {
        if (deviceUnsupported) return
        if (installed(dataDir)) {
            runCatching { core.kokoroSetDir(folder(dataDir).path) }
            if (state !is State.Ready) {
                if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
                    state = State.Ready
                } else {
                    scope.launch { if (state !is State.Ready) state = State.Ready }
                }
            }
        }
    }

    fun refresh(dataDir: File) {
        if (deviceUnsupported) {
            downloadRunId.incrementAndGet()
            state = State.Unsupported
            return
        }
        if (state is State.Downloading) return
        downloadRunId.incrementAndGet()
        state = if (installed(dataDir)) State.Ready else State.Idle
    }

    fun voices(core: YuyueCore, dataDir: File, tag: String? = null): List<KokoroVoice> {
        if (!canRun(dataDir)) return emptyList()
        register(core, dataDir)
        val all = runCatching { core.kokoroVoices() }.getOrDefault(emptyList()).map { KokoroVoice(it) }
        if (tag.isNullOrEmpty()) return all
        return all.filter { it.speaks(tag) }
    }

    fun defaultNarrator(core: YuyueCore, dataDir: File, tag: String): KokoroVoice? {
        if (!CardVoice.speaksLanguage(tag)) return null
        val list = voices(core, dataDir, tag)
        if (list.isEmpty()) return null
        val primary = if (tag.lowercase().startsWith("en")) "kokoro.af_maple" else "kokoro.zf_001"
        return list.firstOrNull { it.id == primary } ?: list.firstOrNull { it.speaker.narrator } ?: list.first()
    }

    fun defaultNarrator(tag: String): KokoroVoice? {
        if (!CardVoice.speaksLanguage(tag)) return null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return null
        return defaultNarrator(app.library.core, app.library.dataDir, tag)
    }

    /**
     * Extracts an L2-normalized 256-dim timbre vector directly from `voices.bin` (`[103, 510, 256]` f32)
     * so `casting.rs` maximizes acoustic separation between characters sharing scenes at zero extra cost.
     */
    fun styleEmbedding(sid: UInt, dataDir: File): List<Float> {
        if (sid >= 103u) return emptyList()
        val file = File(folder(dataDir), "voices.bin")
        if (!file.isFile) return emptyList()
        val buckets = longArrayOf(10L, 20L, 40L, 80L)
        val dim = 256
        val bytesPerVec = dim * 4
        val acc = FloatArray(dim)
        val buf = ByteArray(bytesPerVec)
        val ok = runCatching {
            RandomAccessFile(file, "r").use { raf ->
                val totalLen = raf.length()
                for (b in buckets) {
                    val offset = (sid.toLong() * 510L + b) * bytesPerVec.toLong()
                    if (offset + bytesPerVec > totalLen) return@runCatching false
                    raf.seek(offset)
                    raf.readFully(buf)
                    val bb = java.nio.ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN)
                    for (i in 0 until dim) {
                        acc[i] += bb.getFloat(i * 4)
                    }
                }
                true
            }
        }.getOrDefault(false)
        if (!ok) return emptyList()
        var sumSq = 0.0
        for (v in acc) sumSq += (v * v).toDouble()
        val norm = kotlin.math.sqrt(sumSq).toFloat()
        if (norm <= 1e-6f) return emptyList()
        return List(dim) { i -> acc[i] / norm }
    }

    fun onFirstListen(context: Context, core: YuyueCore, dataDir: File) {
        if (deviceUnsupported || installed(dataDir) || downloadJob != null || state is State.Failed) return
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
        val wifi = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true
        if (wifi) {
            startDownload(core, dataDir)
        } else {
            state = State.Metered
        }
    }

    fun startDownload(core: YuyueCore, dataDir: File) {
        if (deviceUnsupported || downloadJob != null) return
        if (installed(dataDir)) {
            downloadRunId.incrementAndGet()
            register(core, dataDir)
            state = State.Ready
            return
        }
        val runId = beginDownloadRun()
        downloadJob = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    ensureInstalled(dataDir) { frac ->
                        if (frac < 1.0 && downloadRunId.get() == runId) {
                            scope.launch { applyDownloadProgress(runId, frac) }
                        }
                    }
                    register(core, dataDir)
                }
                finishDownloadRun(runId, State.Ready)
                readyEvents.tryEmit(Unit)
            } catch (e: CancellationException) {
                downloadRunId.incrementAndGet()
                if (!installed(dataDir)) state = State.Idle
                throw e
            } catch (_: Throwable) {
                finishDownloadRun(runId, State.Failed)
            } finally {
                downloadJob = null
            }
        }
    }

    private suspend fun ensureInstalled(dataDir: File, onProgress: (Double) -> Unit) {
        if (installed(dataDir)) {
            onProgress(1.0)
            return
        }
        val modelsDir = File(dataDir, "models").apply { mkdirs() }
        val dst = folder(dataDir)
        val zipPart = File(modelsDir, ".$NAME.zip.part")
        val zipUrls = ModelDownload.candidateUrls("$NAME.zip")

        // 1. 优先尝试整包下载（魔搭 / GitHub Releases）
        val zipOk = runCatching {
            ModelDownload.downloadWithResume(
                urls = zipUrls,
                partFile = zipPart,
                expectedBytes = ZIP_BYTES,
                expectedBlake3 = ZIP_DIGEST,
            ) { done, total ->
                if (total > 0) onProgress(done.toDouble() / total.toDouble())
            }
            val unpack = File(modelsDir, ".unpack-$NAME")
            try {
                unpack.deleteRecursively()
                uniffi.yuyue_core.unpackModel(zipPart.path, unpack.path)
                val inner = File(unpack, NAME).takeIf { it.isDirectory } ?: unpack
                dst.deleteRecursively()
                if (!inner.renameTo(dst)) inner.copyRecursively(dst, overwrite = true)
            } finally {
                unpack.deleteRecursively()
                zipPart.delete()
            }
            installed(dataDir)
        }.getOrDefault(false)

        if (zipOk) {
            onProgress(1.0)
            return
        }

        // 2. 回退至 HuggingFace 镜像（hf-mirror.com / huggingface.co）逐文件校验下载
        val stageDir = File(modelsDir, ".kokoro-stage").apply { mkdirs() }
        val totalBytes = directFiles.sumOf { it.bytes }.coerceAtLeast(1L)
        var finishedBytes = 0L
        val cnFirst = ModelDownload.prefersChinaMirror()

        for (f in directFiles) {
            coroutineContext.ensureActive()
            val target = File(stageDir, f.localName)
            val part = File(stageDir, ".${f.localName}.part")
            val verifiedDigest = f.blake3
            if (target.isFile && runCatching { uniffi.yuyue_core.fileDigest(target.path).equals(verifiedDigest, ignoreCase = true) }.getOrDefault(false)) {
                finishedBytes += f.bytes
                onProgress(finishedBytes.toDouble() / totalBytes.toDouble())
                continue
            }
            val mirror = "https://hf-mirror.com/$HF_REPO/resolve/main/${f.remoteName}"
            val official = "https://huggingface.co/$HF_REPO/resolve/main/${f.remoteName}"
            val urls = if (cnFirst) listOf(mirror, official) else listOf(official, mirror)
            ModelDownload.downloadWithResume(
                urls = urls,
                partFile = part,
                expectedBytes = f.bytes,
                expectedBlake3 = verifiedDigest,
            ) { done, _ ->
                onProgress((finishedBytes + done).toDouble() / totalBytes.toDouble())
            }
            target.delete()
            if (!part.renameTo(target)) {
                part.copyTo(target, overwrite = true)
                part.delete()
            }
            finishedBytes += f.bytes
            onProgress(finishedBytes.toDouble() / totalBytes.toDouble())
        }

        dst.deleteRecursively()
        if (!stageDir.renameTo(dst)) {
            stageDir.copyRecursively(dst, overwrite = true)
            stageDir.deleteRecursively()
        }
        onProgress(1.0)
    }
}

class KokoroVoice(val speaker: KokoroSpeaker) : BookVoice {
    override val id: String = speaker.id
    override val name: String = speaker.name
    override val qualityName: String get() = t("Kokoro 离线")
    override val isOffline: Boolean = true
    val summaryLine: String get() = speaker.summary

    override fun speaks(tag: String): Boolean = Voices.cardMatchesTag(speaker.lang, tag)

    override suspend fun render(text: String, language: String): Speech? = withContext(Engine.dispatcher) {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return@withContext null
        val app = runCatching { YuyueApp.instance }.getOrNull() ?: return@withContext null
        val core = app.library.core
        val dataDir = app.library.dataDir
        if (!KokoroModel.canRun(dataDir)) return@withContext null

        val cacheKey = Engine.cacheKey(speaker.id, language, text)
        Engine.readMemCache(cacheKey)?.let { return@withContext it }
        Engine.readCache(app.cacheDir, cacheKey)?.let {
            Engine.putMemCache(cacheKey, it)
            return@withContext it
        }
        val speech = Engine.synthesize(core, dataDir, app.cacheDir, cacheKey, speaker, text, language)
        if (speech != null) {
            return@withContext speech
        }
        throw IllegalStateException(t("离线语音合成失败，请重试或换一个声音"))
    }

    object Engine {
        internal const val CACHE_VERSION = "kokoro-v1_1-v3"
        private const val SAMPLE_RATE = 24_000
        private const val STYLE_DIM = 256
        private const val STYLE_MAX_LEN = 510
        private const val CLAUSE_GAP_SAMPLES = 2_400 // 0.10 s at 24 kHz
        private const val MAX_CACHE_BYTES = 180L * 1024L * 1024L
        private const val MAX_MEM_CACHE = 8

        private class Loaded(
            val dirPath: String,
            val session: OrtSession,
            val voicesBuf: FloatBuffer,
            val voiceCount: Int,
        ) {
            fun close() {
                runCatching { session.close() }
            }
        }

        internal val dispatcher = OfflineVoiceInference.dispatcher("yuyue-kokoro")
        private val cacheScope = CoroutineScope(Dispatchers.IO)

        private val lock = Mutex()
        private val memCache = object : LinkedHashMap<String, Speech>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Speech>?): Boolean =
                size > MAX_MEM_CACHE
        }
        private var loaded: Loaded? = null
        private var writes = 0

        @Synchronized
        fun close() {
            loaded?.close()
            loaded = null
            synchronized(memCache) { memCache.clear() }
        }

        fun prewarm(core: YuyueCore, dataDir: File) {
            val dir = KokoroModel.folder(dataDir)
            if (loaded?.dirPath == dir.path) return
            if (!KokoroModel.canRun(dataDir)) return
            cacheScope.launch(dispatcher) {
                lock.withLock {
                    openIfNeeded(core, dataDir)
                }
            }
        }

        internal fun readMemCache(key: String): Speech? = synchronized(memCache) { memCache[key] }

        internal fun putMemCache(key: String, speech: Speech) {
            if (speech.samples.size > SAMPLE_RATE * 30) return
            synchronized(memCache) { memCache[key] = speech }
        }

        @Synchronized
        private fun openIfNeeded(core: YuyueCore, dataDir: File): Loaded? {
            val dir = KokoroModel.folder(dataDir)
            loaded?.let { if (it.dirPath == dir.path) return it }
            if (!KokoroModel.canRun(dataDir)) return null
            KokoroModel.register(core, dataDir)
            loaded?.close()
            loaded = null
            return runCatching {
                val voicesFile = File(dir, "voices.bin")
                val mapped = RandomAccessFile(voicesFile, "r").use { raf ->
                    raf.channel.map(FileChannel.MapMode.READ_ONLY, 0L, voicesFile.length())
                }
                mapped.order(ByteOrder.LITTLE_ENDIAN)
                val floats = mapped.asFloatBuffer()
                val stride = STYLE_MAX_LEN * STYLE_DIM
                val count = floats.capacity() / stride
                if (count <= 0) return null
                val session = OfflineVoiceInference.openSession(
                    OrtEnvironment.getEnvironment(), File(dir, "model.int8.onnx"), accelerate = true,
                )
                Loaded(dir.path, session, floats, count)
            }.getOrNull()?.also { loaded = it }
        }

        suspend fun synthesize(
            core: YuyueCore,
            dataDir: File,
            cacheRoot: File,
            cacheKey: String,
            speaker: KokoroSpeaker,
            text: String,
            language: String,
        ): Speech? = lock.withLock {
            readMemCache(cacheKey)?.let { return@withLock it }
            val h = openIfNeeded(core, dataDir) ?: return@withLock null
            val sid = speaker.sid.toInt()
            if (sid !in 0 until h.voiceCount) return@withLock null
            val clauses = runCatching { core.kokoroClauses(text, language) }.getOrDefault(emptyList())
            if (clauses.isEmpty()) return@withLock null

            val env = OrtEnvironment.getEnvironment()
            val chunks = ArrayList<FloatArray>(clauses.size)
            var total = 0

            for (clause in clauses) {
                coroutineContext.ensureActive()
                val inner = runCatching { core.kokoroTokens(clause, language) }.getOrDefault(emptyList())
                if (inner.isEmpty()) continue
                val clean = runClauseClean(env, h, inner, sid, 1.0f)
                    ?: run {
                        coroutineContext.ensureActive()
                        // Retry once with slight alignment/speed perturbation to recover from ARM INT8 STFT 0/0 or rail-pinning.
                        val nudged = if (inner.size < STYLE_MAX_LEN - 1) inner + listOf(inner.last()) else inner
                        runClauseClean(env, h, nudged, sid, 1.015f)
                    }
                if (clean != null && clean.isNotEmpty()) {
                    if (chunks.isNotEmpty()) total += CLAUSE_GAP_SAMPLES
                    chunks.add(clean)
                    total += clean.size
                }
            }

            if (chunks.isEmpty() || total == 0) return@withLock null
            val merged = if (chunks.size == 1) chunks[0] else FloatArray(total).also { dst ->
                var pos = 0
                for ((i, c) in chunks.withIndex()) {
                    if (i > 0) pos += CLAUSE_GAP_SAMPLES
                    c.copyInto(dst, pos)
                    pos += c.size
                }
            }
            val shorts = ShortArray(merged.size) {
                (merged[it].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
            }
            val speech = Speech(shorts, SAMPLE_RATE)
            coroutineContext.ensureActive()
            putMemCache(cacheKey, speech)
            cacheScope.launch { writeCache(cacheRoot, cacheKey, speech) }
            coroutineContext.ensureActive()
            speech
        }

        private suspend fun runClauseClean(
            env: OrtEnvironment,
            h: Loaded,
            inner: List<Long>,
            sid: Int,
            speed: Float,
        ): FloatArray? {
            val capped = if (inner.size > STYLE_MAX_LEN) inner.subList(0, STYLE_MAX_LEN) else inner
            val padded = LongArray(capped.size + 2)
            for (i in capped.indices) padded[i + 1] = capped[i]

            val lenIdx = minOf(capped.size, STYLE_MAX_LEN - 1)
            val styleOffset = (sid * STYLE_MAX_LEN + lenIdx) * STYLE_DIM
            val styleVec = FloatArray(STYLE_DIM)
            val dup = h.voicesBuf.duplicate()
            dup.position(styleOffset)
            dup.get(styleVec, 0, STYLE_DIM)

            val rawAudio = OnnxTensor.createTensor(env, LongBuffer.wrap(padded), longArrayOf(1L, padded.size.toLong())).use { tokT ->
                OnnxTensor.createTensor(env, FloatBuffer.wrap(styleVec), longArrayOf(1L, STYLE_DIM.toLong())).use { styleT ->
                    OnnxTensor.createTensor(env, FloatBuffer.wrap(floatArrayOf(speed)), longArrayOf(1L)).use { speedT ->
                        runSession(
                            h.session,
                            mapOf(
                                "tokens" to tokT,
                                "style" to styleT,
                                "speed" to speedT,
                            )
                        )
                    }
                }
            }
            if (rawAudio.isEmpty()) return null
            val norm = postprocessPcm(rawAudio, SAMPLE_RATE)
            return if (norm.isEmpty()) null else norm
        }

        private suspend fun runSession(session: OrtSession, inputs: Map<String, OnnxTensor>): FloatArray =
            suspendCancellableCoroutine { continuation ->
                val options = OrtSession.RunOptions()
                var finished = false
                continuation.invokeOnCancellation {
                    // Terminate is safe during inference. Serialize it with closing the native options.
                    synchronized(options) {
                        if (!finished) runCatching { options.setTerminate(true) }
                    }
                }
                val result = try {
                    runCatching {
                        session.run(inputs, options).use { output ->
                            val buffer = (output[0] as OnnxTensor).floatBuffer
                            FloatArray(buffer.remaining()).also { buffer.get(it) }
                        }
                    }
                } finally {
                    synchronized(options) {
                        finished = true
                        options.close()
                    }
                }
                continuation.resumeWith(result)
            }

        /**
         * Zero-boxing primitive `FloatArray` port of `core/yuyue-core/src/drama/kokoro.rs::postprocess_pcm`,
         * eliminating ~300,000 `java.lang.Float` allocations + UniFFI serialization per clause on Android.
         */
        internal fun postprocessPcm(samples: FloatArray, rate: Int): FloatArray {
            val n = samples.size
            if (n == 0 || rate <= 0) return FloatArray(0)

            var nonFinite = 0
            var railPinned = 0
            var sum = 0.0
            val clean = FloatArray(n)
            for (i in 0 until n) {
                val x = samples[i]
                if (!x.isFinite()) {
                    nonFinite++
                    clean[i] = 0f
                } else if (kotlin.math.abs(x) > 4.0f) {
                    railPinned++
                    clean[i] = 0f
                } else {
                    if (kotlin.math.abs(x) >= 0.995f) railPinned++
                    sum += x.toDouble()
                    clean[i] = x
                }
            }
            if (nonFinite * 20 > n || (n >= 1200 && railPinned * 10 > n * 3)) {
                return FloatArray(0)
            }

            val mean = (sum / n.toDouble()).toFloat()
            for (i in 0 until n) clean[i] -= mean

            val rateF = rate.toDouble()
            if (rate >= 1_000) {
                applyHighpass(clean, rateF, 65.0)
            }
            if (rate >= 20_000) {
                // Match the forward/backward filtering in the core for modulated carrier buzz.
                repeat(2) {
                    applyNotch(clean, rateF, rateF / 5.0, 8.0)
                    applyNotch(clean, rateF, 2.0 * rateF / 5.0, 8.0)
                    clean.reverse()
                }
            }

            var peak = 0f
            for (x in clean) {
                val a = kotlin.math.abs(x)
                if (a.isFinite() && a > peak) peak = a
            }
            if (peak < 1e-6f) return FloatArray(0)

            val thresh = peak * 0.008f
            var first = 0
            while (first < n && kotlin.math.abs(clean[first]) <= thresh) first++
            if (first >= n) first = 0
            var last = n - 1
            while (last >= 0 && kotlin.math.abs(clean[last]) <= thresh) last--
            if (last < 0) last = n - 1

            val pad = rate / 20
            val s = (first - pad).coerceAtLeast(0)
            val e = (last + 1 + pad).coerceAtMost(n)
            if (e <= s) return FloatArray(0)
            val out = clean.copyOfRange(s, e)

            val fade = minOf(out.size / 2, (rate * 8) / 1000)
            if (fade > 0) {
                val outLen = out.size
                for (i in 0 until fade) {
                    val w = (0.5 * (1.0 - kotlin.math.cos(Math.PI * i.toDouble() / fade.toDouble()))).toFloat()
                    out[i] *= w
                    out[outLen - 1 - i] *= w
                }
            }

            var sumSq = 0.0
            var active = 0
            var slicePeak = 0f
            for (x in out) {
                val a = kotlin.math.abs(x)
                if (a > slicePeak) slicePeak = a
                if (a > 1e-3f) {
                    val d = x.toDouble()
                    sumSq += d * d
                    active++
                }
            }
            if (slicePeak < 1e-6f) return FloatArray(0)
            val rms = if (active >= 64) {
                kotlin.math.sqrt(sumSq / active.toDouble()).toFloat()
            } else {
                var totalSq = 0.0
                for (x in out) {
                    val d = x.toDouble()
                    totalSq += d * d
                }
                kotlin.math.sqrt(totalSq / out.size.toDouble()).toFloat()
            }
            if (rms < 1e-6f) return out

            var gain = minOf(0.10f / rms, 4.5f)
            if (slicePeak * gain > 0.891f) {
                gain = 0.891f / slicePeak
            }
            for (i in out.indices) {
                out[i] = (out[i] * gain).coerceIn(-0.98f, 0.98f)
            }
            return out
        }

        private fun applyBiquad(samples: FloatArray, b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
            var x1 = 0.0
            var x2 = 0.0
            var y1 = 0.0
            var y2 = 0.0
            for (i in samples.indices) {
                val x = samples[i].toDouble()
                val y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x2 = x1
                x1 = x
                y2 = y1
                y1 = y
                samples[i] = y.toFloat()
            }
        }

        private fun applyHighpass(samples: FloatArray, rate: Double, fc: Double) {
            if (rate <= 0.0 || fc <= 0.0 || fc >= rate * 0.45) return
            val w0 = 2.0 * Math.PI * fc / rate
            val cosw = kotlin.math.cos(w0)
            val sinw = kotlin.math.sin(w0)
            val alpha = sinw / (2.0 * 0.70710678118654752440)
            val a0 = 1.0 + alpha
            val b0 = ((1.0 + cosw) * 0.5) / a0
            val b1 = (-(1.0 + cosw)) / a0
            val b2 = b0
            val a1 = (-2.0 * cosw) / a0
            val a2 = (1.0 - alpha) / a0
            applyBiquad(samples, b0, b1, b2, a1, a2)
        }

        private fun applyNotch(samples: FloatArray, rate: Double, fc: Double, q: Double) {
            if (rate <= 0.0 || fc <= 0.0 || fc >= rate * 0.49 || q <= 0.0) return
            val w0 = 2.0 * Math.PI * fc / rate
            val cosw = kotlin.math.cos(w0)
            val sinw = kotlin.math.sin(w0)
            val alpha = sinw / (2.0 * q)
            val a0 = 1.0 + alpha
            val b0 = 1.0 / a0
            val b1 = (-2.0 * cosw) / a0
            val b2 = b0
            val a1 = b1
            val a2 = (1.0 - alpha) / a0
            applyBiquad(samples, b0, b1, b2, a1, a2)
        }

        internal fun cacheKey(speakerId: String, language: String, text: String): String {
            val md = MessageDigest.getInstance("SHA-256")
            md.update("$CACHE_VERSION|$speakerId|$language|$text".toByteArray())
            return md.digest().take(16).joinToString("") { "%02x".format(it) }
        }

        private fun cacheFile(cacheRoot: File, cacheKey: String): File =
            File(cacheRoot, "kokoro/$cacheKey.pcm")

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
