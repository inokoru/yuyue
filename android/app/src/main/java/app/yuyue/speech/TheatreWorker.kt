package app.yuyue.speech

import android.media.AudioAttributes
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaPlayer
import android.media.PlaybackParams
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionUsage
import app.yuyue.library.Keys
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.CastVoiceSlot
import uniffi.yuyue_core.TheatreCompiledLine
import uniffi.yuyue_core.TheatreCompiledPayload
import uniffi.yuyue_core.TheatreEngine
import uniffi.yuyue_core.TheatreEpisode
import uniffi.yuyue_core.TheatreEvent
import uniffi.yuyue_core.TheatreEventKind
import uniffi.yuyue_core.TheatreEventTiming
import uniffi.yuyue_core.TheatreMixClip
import uniffi.yuyue_core.TheatreScene
import uniffi.yuyue_core.TheatreSpeaker
import uniffi.yuyue_core.TheatreStatus
import uniffi.yuyue_core.UtteranceKind
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * Audio-Drama ("声剧") production worker, playback coordinator, and M4B exporter (Android).
 *
 * - Calls Book Companion LLM with Core's Sound Director prompt (`theatreScriptPartPrompt`).
 * - Compiles each scene for the selected engine (`SEED_AUDIO15` / `GEMINI38_MULTI` /
 *   `ELEVEN_DIALOGUE` / `FISH_DRAMA3`) with automatic, transparent fallback to `L2_SEQUENTIAL`
 *   using any configured Yuyue voice + full [VoiceActing] + Rust `-18 LUFS` / `INNER_OS` mix.
 * - Persists scene WAVs locally under `<dataDir>/books/<bookId>/theatre/sec_<n>/scene_<i>.wav`
 *   and preserves V1 audio during V2 retake (`scene_<i>_v2.wav`).
 * - Supports single-scene Retake, V1/V2 A/B swap/keep, scene cue/speaker editing, live
 *   `activeSourceSentence` tracking for "定位原文", and `.m4b` export.
 */
object TheatreWorker {
    sealed interface JobState {
        data object Idle : JobState
        data class Scripting(val part: Int, val totalParts: Int) : JobState
        data class Rendering(val done: Int, val total: Int, val sceneTitle: String) : JobState
        data class Retaking(val sceneIndex: UInt) : JobState
        data class Failed(val message: String) : JobState
    }

    data class BatchProgress(
        val doneChapters: Int,
        val totalChapters: Int,
        val activeSection: UInt,
    )

    private sealed interface L3RenderOutcome {
        data class Rendered(
            val wav: ByteArray,
            val durationMs: UInt,
            val timings: List<TheatreEventTiming>,
            val engine: TheatreEngine,
        ) : L3RenderOutcome

        data class Fallback(val reason: String?) : L3RenderOutcome
    }

    val supportedRates: List<Float> = listOf(0.8f, 1.0f, 1.25f, 1.5f, 2.0f)
    const val SEED_AUDIO_KEY_NAME = "theatre.seedAudio.falKey"

    val jobStates = mutableStateMapOf<String, JobState>()
    val fallbackNotices = mutableStateMapOf<String, String>()
    val batchByBook = mutableStateMapOf<String, BatchProgress>()
    val updated = MutableSharedFlow<String>(extraBufferCapacity = 64)

    // Active playback state (Compose-observable)
    var playingBookID by mutableStateOf<String?>(null)
        private set
    var playingBookTitle by mutableStateOf("")
        private set
    var playingSection by mutableStateOf<UInt?>(null)
        private set
    var playingSceneIndex by mutableStateOf<UInt?>(null)
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var currentTime by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    var playbackRate by mutableFloatStateOf(1.0f)
        private set
    var activeEventIndex by mutableStateOf<UInt?>(null)
        private set
    var activeSourceSentence by mutableStateOf<Int?>(null)
        private set
    var activeSubtitle by mutableStateOf("")
        private set

    private val scope: CoroutineScope = MainScope()
    private val tasks = HashMap<String, Job>()
    private val batchTasks = HashMap<String, Job>()
    private val http = OkHttpClient.Builder()
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(240, TimeUnit.SECONDS)
        .writeTimeout(60, TimeUnit.SECONDS)
        .build()
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()

    private var mediaPlayer: MediaPlayer? = null
    private var tickJob: Job? = null
    private var playbackEpisode: TheatreEpisode? = null
    private var playbackDataDir: File? = null

    val seedAudioKey: String?
        get() = if (!Keys.isReady) null else Keys.read(SEED_AUDIO_KEY_NAME)?.trim()?.ifEmpty { null }

    fun setSeedAudioKey(key: String) {
        if (!Keys.isReady) return
        val trimmed = key.trim()
        if (trimmed.isEmpty()) Keys.delete(SEED_AUDIO_KEY_NAME) else Keys.write(SEED_AUDIO_KEY_NAME, trimmed)
        updated.tryEmit("")
    }

    val geminiTheatreKey: String?
        get() = CloudVoice.Provider.Gemini.apiKey ?: CloudVoice.Provider.Gemini.companionSharedKey

    fun isEngineConfigured(engine: TheatreEngine): Boolean = when (engine) {
        TheatreEngine.SEED_AUDIO15 -> seedAudioKey != null
        TheatreEngine.GEMINI38_MULTI -> geminiTheatreKey != null
        TheatreEngine.ELEVEN_DIALOGUE -> CloudVoice.Provider.ElevenLabs.isSetUp
        TheatreEngine.FISH_DRAMA3 -> CloudVoice.Provider.Fish.isSetUp
        TheatreEngine.L2_SEQUENTIAL -> true
        TheatreEngine.QWEN_AUDIO_NEXT -> false
    }

    fun recommendedEngine(): TheatreEngine = when {
        seedAudioKey != null -> TheatreEngine.SEED_AUDIO15
        geminiTheatreKey != null -> TheatreEngine.GEMINI38_MULTI
        CloudVoice.Provider.ElevenLabs.isSetUp -> TheatreEngine.ELEVEN_DIALOGUE
        CloudVoice.Provider.Fish.isSetUp -> TheatreEngine.FISH_DRAMA3
        else -> TheatreEngine.L2_SEQUENTIAL
    }

    fun episodeKey(bookId: String, section: UInt): String = "$bookId::$section"

    fun jobState(bookId: String, section: UInt): JobState =
        jobStates[episodeKey(bookId, section)] ?: JobState.Idle

    fun isBusy(bookId: String, section: UInt): Boolean {
        if (batchByBook[bookId] != null) return true
        return when (jobState(bookId, section)) {
            is JobState.Scripting, is JobState.Rendering, is JobState.Retaking -> true
            is JobState.Idle, is JobState.Failed -> false
        }
    }

    fun backgroundStatusText(bookId: String, section: UInt): String? {
        batchByBook[bookId]?.let { batch ->
            return t("声剧 %lld/%lld 章", (batch.doneChapters + 1).toLong(), batch.totalChapters.toLong())
        }
        return when (val st = jobState(bookId, section)) {
            is JobState.Scripting -> if (st.totalParts > 1) {
                t("声剧分镜 %lld/%lld", st.part.toLong(), st.totalParts.toLong())
            } else {
                t("声剧分镜中")
            }
            is JobState.Rendering -> t("声剧 %lld/%lld 段", (st.done + 1).toLong(), st.total.toLong())
            is JobState.Retaking -> t("重做第 %lld 段", (st.sceneIndex.toInt() + 1).toLong())
            is JobState.Idle, is JobState.Failed -> null
        }
    }

    fun busyProgress(bookId: String): Float? {
        val prefix = "$bookId::"
        for ((key, state) in jobStates) {
            if (!key.startsWith(prefix)) continue
            when (state) {
                is JobState.Scripting -> {
                    val p = state.part.coerceAtLeast(1).toFloat() / state.totalParts.coerceAtLeast(1).toFloat()
                    return (p * 0.24f).coerceIn(0.08f, 0.24f)
                }
                is JobState.Rendering -> {
                    val p = state.done.toFloat() / state.total.coerceAtLeast(1).toFloat()
                    return (0.24f + p * 0.72f).coerceIn(0.24f, 0.96f)
                }
                is JobState.Retaking -> return 0.80f
                is JobState.Idle, is JobState.Failed -> continue
            }
        }
        return null
    }

    fun fallbackNotice(bookId: String, section: UInt): String? =
        fallbackNotices[episodeKey(bookId, section)]

    fun clearFallbackNotice(bookId: String, section: UInt) {
        fallbackNotices.remove(episodeKey(bookId, section))
    }

    fun sceneAudioFile(dataDir: File, bookId: String, section: UInt, relPath: String): File =
        File(File(File(File(dataDir, "books"), bookId), "theatre/sec_$section"), relPath)

    fun playableRelPath(scene: TheatreScene): String? {
        scene.audioRelPath?.takeIf { it.isNotEmpty() }?.let { return it }
        scene.prevAudioRelPath?.takeIf { it.isNotEmpty() }?.let { return it }
        return null
    }

    // ── Episode Generation ───────────────────────────────────────────────────────

    fun generateChapter(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        language: String,
        defaultNarratorId: String,
        preferredEngine: TheatreEngine?,
        directorNote: String?,
    ) {
        val key = episodeKey(bookId, section)
        val llm = CastScriptWorker.llmConfig
        if (llm == null) {
            jobStates[key] = JobState.Failed(t("尚未配置大模型，请在「我的 › 书伴」中添加服务商"))
            return
        }
        val engine = preferredEngine ?: recommendedEngine()
        batchTasks.remove(bookId)?.cancel()
        batchByBook.remove(bookId)
        tasks.remove(key)?.cancel()
        fallbackNotices.remove(key)
        jobStates[key] = JobState.Scripting(part = 1, totalParts = 1)
        updated.tryEmit(key)

        tasks[key] = scope.launch {
            try {
                runChapterPipeline(
                    core = core,
                    dataDir = dataDir,
                    bookId = bookId,
                    section = section,
                    engine = engine,
                    llm = llm,
                    language = language,
                    defaultNarratorId = defaultNarratorId,
                    directorNote = directorNote,
                )
            } finally {
                tasks.remove(key)
                updated.tryEmit(key)
            }
        }
    }

    fun generateChapters(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        sections: List<UInt>,
        language: String,
        defaultNarratorId: String,
        preferredEngine: TheatreEngine?,
        directorNote: String?,
    ) {
        val unique = sections.distinct()
        val first = unique.firstOrNull() ?: return
        if (unique.size == 1) {
            generateChapter(core, dataDir, bookId, first, language, defaultNarratorId, preferredEngine, directorNote)
            return
        }
        val llm = CastScriptWorker.llmConfig
        if (llm == null) {
            jobStates[episodeKey(bookId, first)] = JobState.Failed(t("尚未配置大模型，请在「我的 › 书伴」中添加服务商"))
            return
        }
        val engine = preferredEngine ?: recommendedEngine()
        batchTasks.remove(bookId)?.cancel()
        for (sec in unique) {
            val k = episodeKey(bookId, sec)
            tasks.remove(k)?.cancel()
        }
        batchByBook[bookId] = BatchProgress(0, unique.size, first)
        updated.tryEmit(bookId)

        batchTasks[bookId] = scope.launch {
            try {
                for ((idx, sec) in unique.withIndex()) {
                    if (!isActive) break
                    batchByBook[bookId] = BatchProgress(idx, unique.size, sec)
                    val key = episodeKey(bookId, sec)
                    fallbackNotices.remove(key)
                    jobStates[key] = JobState.Scripting(part = 1, totalParts = 1)
                    updated.tryEmit(key)
                    val ok = runChapterPipeline(
                        core = core,
                        dataDir = dataDir,
                        bookId = bookId,
                        section = sec,
                        engine = engine,
                        llm = llm,
                        language = language,
                        defaultNarratorId = defaultNarratorId,
                        directorNote = directorNote,
                    )
                    if (!ok) break
                }
            } finally {
                batchTasks.remove(bookId)
                batchByBook.remove(bookId)
                updated.tryEmit(bookId)
            }
        }
    }

    fun renderMissingScenes(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        language: String,
        defaultNarratorId: String,
        preferredEngine: TheatreEngine?,
    ) {
        val key = episodeKey(bookId, section)
        val existing = runCatching { core.theatreEpisode(bookId, section) }.getOrNull() ?: return
        if (existing.scenes.isEmpty()) return
        val engine = preferredEngine ?: existing.engine
        tasks.remove(key)?.cancel()
        fallbackNotices.remove(key)
        jobStates[key] = JobState.Rendering(0, existing.scenes.size.coerceAtLeast(1), existing.scenes.first().title)
        updated.tryEmit(key)

        tasks[key] = scope.launch {
            try {
                val slots = slotsForTheatre(core, dataDir, language, bookId, engine)
                var episode = withContext(Dispatchers.IO) {
                    core.theatreResolveVoices(bookId, section, slots, defaultNarratorId)
                }
                val total = episode.scenes.size.coerceAtLeast(1)
                for (scene in episode.scenes) {
                    if (!isActive) throw CancellationException()
                    val rel = scene.audioRelPath
                    if (!rel.isNullOrEmpty() && sceneAudioFile(dataDir, bookId, section, rel).isFile) continue
                    jobStates[key] = JobState.Rendering(scene.sceneIndex.toInt(), total, scene.title)
                    updated.tryEmit(key)
                    episode = renderAndStoreScene(
                        core = core,
                        dataDir = dataDir,
                        bookId = bookId,
                        section = section,
                        sceneIndex = scene.sceneIndex,
                        engine = engine,
                        language = language,
                        defaultNarratorId = defaultNarratorId,
                    )
                }
                jobStates[key] = JobState.Idle
                if (playingBookID == bookId && playingSection == section) {
                    playbackEpisode = episode
                }
            } catch (e: CancellationException) {
                jobStates[key] = JobState.Idle
                throw e
            } catch (e: Throwable) {
                jobStates[key] = JobState.Failed(Companion.message(e))
            } finally {
                tasks.remove(key)
                updated.tryEmit(key)
            }
        }
    }

    fun rerenderScene(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
        language: String,
        defaultNarratorId: String,
        preferredEngine: TheatreEngine?,
    ) {
        val key = episodeKey(bookId, section)
        val existing = runCatching { core.theatreEpisode(bookId, section) }.getOrNull() ?: return
        val scene = existing.scenes.firstOrNull { it.sceneIndex == sceneIndex } ?: return
        val engine = preferredEngine ?: existing.engine
        tasks.remove(key)?.cancel()
        fallbackNotices.remove(key)
        jobStates[key] = JobState.Rendering(sceneIndex.toInt(), existing.scenes.size.coerceAtLeast(1), scene.title)
        updated.tryEmit(key)

        tasks[key] = scope.launch {
            try {
                val slots = slotsForTheatre(core, dataDir, language, bookId, engine)
                withContext(Dispatchers.IO) {
                    core.theatreResolveVoices(bookId, section, slots, defaultNarratorId)
                }
                val finished = renderAndStoreScene(
                    core = core,
                    dataDir = dataDir,
                    bookId = bookId,
                    section = section,
                    sceneIndex = sceneIndex,
                    engine = engine,
                    language = language,
                    defaultNarratorId = defaultNarratorId,
                )
                jobStates[key] = JobState.Idle
                if (playingBookID == bookId && playingSection == section) {
                    playbackEpisode = finished
                }
            } catch (e: CancellationException) {
                jobStates[key] = JobState.Idle
                throw e
            } catch (e: Throwable) {
                jobStates[key] = JobState.Failed(Companion.message(e))
            } finally {
                tasks.remove(key)
                updated.tryEmit(key)
            }
        }
    }

    fun updateSceneSpeaker(
        core: YuyueCore,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
        speakerId: String,
        voiceId: String?,
    ) {
        if (playingBookID == bookId && playingSection == section && playingSceneIndex == sceneIndex) {
            stop()
        }
        val cardId = voiceId?.takeIf { it.startsWith("cloned.") || it.startsWith("card.") }
        val key = episodeKey(bookId, section)
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching {
                    core.theatreUpdateSceneSpeaker(bookId, section, sceneIndex, speakerId, voiceId, cardId)
                }
            }
            updated.tryEmit(key)
        }
    }

    fun updateSceneCues(
        core: YuyueCore,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
        acousticSpace: String,
        ambienceCue: String,
        bgmCue: String?,
    ) {
        if (playingBookID == bookId && playingSection == section && playingSceneIndex == sceneIndex) {
            stop()
        }
        val key = episodeKey(bookId, section)
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching {
                    core.theatreUpdateSceneCues(bookId, section, sceneIndex, acousticSpace, ambienceCue, bgmCue)
                }
            }
            updated.tryEmit(key)
        }
    }

    fun retakeScene(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
        language: String,
        defaultNarratorId: String,
        userNote: String,
    ) {
        val key = episodeKey(bookId, section)
        val llm = CastScriptWorker.llmConfig
        if (llm == null) {
            jobStates[key] = JobState.Failed(t("尚未配置大模型，请在「我的 › 书伴」中添加服务商"))
            return
        }
        tasks.remove(key)?.cancel()
        fallbackNotices.remove(key)
        jobStates[key] = JobState.Retaking(sceneIndex)
        updated.tryEmit(key)

        tasks[key] = scope.launch {
            try {
                val prompt = withContext(Dispatchers.IO) {
                    core.theatreRetakeScenePrompt(bookId, section, sceneIndex, userNote)
                }
                val reply = Companion.answer(
                    config = llm,
                    system = prompt.systemPrompt,
                    prompt = prompt.userPrompt,
                    maxTokens = prompt.maxOutputTokens.toInt().coerceAtLeast(512),
                    fast = false,
                    source = CompanionUsage.Source.Drama,
                )
                val currentEngine = withContext(Dispatchers.IO) {
                    runCatching { core.theatreEpisode(bookId, section) }.getOrNull()?.engine
                } ?: recommendedEngine()
                val slots = slotsForTheatre(core, dataDir, language, bookId, currentEngine)
                val updatedEp = withContext(Dispatchers.IO) {
                    core.theatreApplyRetakeScene(bookId, section, sceneIndex, reply, slots, defaultNarratorId)
                }
                val finished = renderAndStoreScene(
                    core = core,
                    dataDir = dataDir,
                    bookId = bookId,
                    section = section,
                    sceneIndex = sceneIndex,
                    engine = updatedEp.engine,
                    language = language,
                    defaultNarratorId = defaultNarratorId,
                )
                jobStates[key] = JobState.Idle
                if (playingBookID == bookId && playingSection == section) {
                    playbackEpisode = finished
                }
            } catch (e: CancellationException) {
                jobStates[key] = JobState.Idle
                throw e
            } catch (e: Throwable) {
                jobStates[key] = JobState.Failed(Companion.message(e))
            } finally {
                tasks.remove(key)
                updated.tryEmit(key)
            }
        }
    }

    fun cancel(bookId: String, section: UInt) {
        val key = episodeKey(bookId, section)
        tasks.remove(key)?.cancel()
        batchByBook.remove(bookId)?.let { batch ->
            batchTasks.remove(bookId)?.cancel()
            jobStates[episodeKey(bookId, batch.activeSection)] = JobState.Idle
        }
        jobStates[key] = JobState.Idle
        updated.tryEmit(key)
    }

    fun deleteEpisode(core: YuyueCore, bookId: String, section: UInt) {
        cancel(bookId, section)
        if (playingBookID == bookId && playingSection == section) {
            stop()
        }
        val key = episodeKey(bookId, section)
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { core.theatreDeleteEpisode(bookId, section) }
            }
            updated.tryEmit(key)
        }
    }

    suspend fun swapSceneTake(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
    ): TheatreEpisode? {
        val updatedEp = withContext(Dispatchers.IO) {
            runCatching { core.theatreSwapSceneTake(bookId, section, sceneIndex) }.getOrNull()
        } ?: return null
        if (playingBookID == bookId && playingSection == section) {
            playbackEpisode = updatedEp
            if (playingSceneIndex == sceneIndex && isPlaying) {
                play(updatedEp, dataDir, sceneIndex)
            }
        }
        updated.tryEmit(episodeKey(bookId, section))
        return updatedEp
    }

    suspend fun keepSceneTake(
        core: YuyueCore,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
    ): TheatreEpisode? {
        val updatedEp = withContext(Dispatchers.IO) {
            runCatching { core.theatreKeepSceneTake(bookId, section, sceneIndex) }.getOrNull()
        } ?: return null
        if (playingBookID == bookId && playingSection == section) {
            playbackEpisode = updatedEp
        }
        updated.tryEmit(episodeKey(bookId, section))
        return updatedEp
    }

    private suspend fun runChapterPipeline(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        engine: TheatreEngine,
        llm: CompanionConfig,
        language: String,
        defaultNarratorId: String,
        directorNote: String?,
    ): Boolean {
        val key = episodeKey(bookId, section)
        return try {
            val slots = slotsForTheatre(core, dataDir, language, bookId, engine)
            var episode: TheatreEpisode? = null
            var partIndex = 0u
            while (true) {
                val prompt = withContext(Dispatchers.IO) {
                    core.theatreScriptPartPrompt(bookId, section, partIndex, engine, directorNote)
                } ?: break
                jobStates[key] = JobState.Scripting(
                    part = prompt.partIndex.toInt() + 1,
                    totalParts = prompt.totalParts.toInt().coerceAtLeast(1),
                )
                updated.tryEmit(key)

                val reply = Companion.answer(
                    config = llm,
                    system = prompt.systemPrompt,
                    prompt = prompt.userPrompt,
                    maxTokens = prompt.maxOutputTokens.toInt().coerceAtLeast(512),
                    fast = false,
                    source = CompanionUsage.Source.Drama,
                )
                episode = withContext(Dispatchers.IO) {
                    core.theatreApplyScriptPart(bookId, section, partIndex, engine, reply, slots, defaultNarratorId)
                }
                updated.tryEmit(key)

                partIndex += 1u
                if (partIndex >= prompt.totalParts) break
            }

            var activeEpisode = episode?.takeIf { it.scenes.isNotEmpty() }
                ?: throw IllegalStateException(t("本章暂无可编排的正文内容"))

            val total = activeEpisode.scenes.size.coerceAtLeast(1)
            for (scene in activeEpisode.scenes) {
                jobStates[key] = JobState.Rendering(scene.sceneIndex.toInt(), total, scene.title)
                updated.tryEmit(key)
                activeEpisode = renderAndStoreScene(
                    core = core,
                    dataDir = dataDir,
                    bookId = bookId,
                    section = section,
                    sceneIndex = scene.sceneIndex,
                    engine = engine,
                    language = language,
                    defaultNarratorId = defaultNarratorId,
                )
            }

            jobStates[key] = JobState.Idle
            if (playingBookID == bookId && playingSection == section) {
                playbackEpisode = activeEpisode
            }
            true
        } catch (e: CancellationException) {
            jobStates[key] = JobState.Idle
            false
        } catch (e: Throwable) {
            val msg = Companion.message(e)
            jobStates[key] = JobState.Failed(msg)
            withContext(Dispatchers.IO) {
                runCatching { core.theatreEpisode(bookId, section) }.getOrNull()?.let { ep ->
                    val failedEp = ep.copy(status = TheatreStatus.FAILED, errorMessage = msg)
                    runCatching { core.theatreSaveEpisode(bookId, failedEp) }
                }
            }
            false
        }
    }

    private suspend fun slotsForTheatre(
        core: YuyueCore,
        dataDir: File,
        language: String,
        bookId: String,
        engine: TheatreEngine,
    ): List<CastVoiceSlot> {
        val base = CastScriptWorker.voiceSlots(core, dataDir, language, bookId, "cloud_director")
        if (engine == TheatreEngine.SEED_AUDIO15) {
            val (cards, rest) = base.partition { it.id.startsWith("cloned.") || it.id.startsWith("card.") }
            return cards + rest
        }
        val prefix = when (engine) {
            TheatreEngine.ELEVEN_DIALOGUE -> "cloud.elevenlabs."
            TheatreEngine.FISH_DRAMA3 -> "cloud.fish."
            TheatreEngine.GEMINI38_MULTI -> "cloud.gemini."
            TheatreEngine.SEED_AUDIO15, TheatreEngine.QWEN_AUDIO_NEXT, TheatreEngine.L2_SEQUENTIAL -> null
        } ?: return base
        val (preferred, rest) = base.partition { it.id.startsWith(prefix) }
        return preferred + rest
    }

    // ── Scene Rendering (L3 native + L2Sequential fallback) ──────────────────────

    private suspend fun renderAndStoreScene(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        sceneIndex: UInt,
        engine: TheatreEngine,
        language: String,
        defaultNarratorId: String,
    ): TheatreEpisode {
        val compiled = withContext(Dispatchers.IO) {
            core.theatreCompileScene(bookId, section, sceneIndex, engine)
        }
        val dir = File(File(File(dataDir, "books"), bookId), "theatre/sec_$section").apply { mkdirs() }
        val prevRel = withContext(Dispatchers.IO) {
            runCatching { core.theatreEpisode(bookId, section) }.getOrNull()
                ?.scenes?.firstOrNull { it.sceneIndex == sceneIndex }?.prevAudioRelPath
        }
        val relPath = if (prevRel == "scene_$sceneIndex.wav") "scene_${sceneIndex}_v2.wav" else "scene_$sceneIndex.wav"
        val outFile = File(dir, relPath)

        // Channel 1: Native L3 single-pass render when configured & supported.
        when (val l3 = tryNativeL3Render(core, bookId, compiled)) {
            is L3RenderOutcome.Rendered -> {
                withContext(Dispatchers.IO) { writeAtomic(outFile, l3.wav) }
                return withContext(Dispatchers.IO) {
                    core.theatreRecordSceneAudio(
                        bookId = bookId,
                        section = section,
                        sceneIndex = sceneIndex,
                        audioRelPath = relPath,
                        durationMs = l3.durationMs,
                        timings = l3.timings,
                        engineUsed = l3.engine,
                    )
                }
            }
            is L3RenderOutcome.Fallback -> {
                if (!l3.reason.isNullOrEmpty()) {
                    fallbackNotices[episodeKey(bookId, section)] = l3.reason
                }
            }
        }

        // Channel 2: Universal L2Sequential fallback + Rust -18 LUFS / InnerOs / overlap mixer.
        val clips = ArrayList<TheatreMixClip>(compiled.lines.size)
        val allVoices by lazy { mutableListOf<BookVoice>() }
        for (line in compiled.lines) {
            if (line.kind == TheatreEventKind.PAUSE || line.text.isBlank()) {
                clips.add(
                    TheatreMixClip(
                        eventIndex = line.eventIndex,
                        kind = TheatreEventKind.PAUSE,
                        samples = emptyList(),
                        rate = 24_000u,
                        pauseAfterMs = line.pauseAfterMs,
                        overlapPrevMs = 0u,
                        sourceSentence = line.sourceSentence,
                    ),
                )
                continue
            }
            val voice = Voices.find(line.voiceId, bookId)
                ?: Voices.find(defaultNarratorId, bookId)
                ?: run {
                    if (allVoices.isEmpty()) allVoices.addAll(Voices.all(language, bookId))
                    allVoices.firstOrNull()
                }
                ?: continue
            val acting = VoiceActing(
                direction = line.direction,
                mood = line.mood,
                utteranceKind = if (line.kind == TheatreEventKind.INNER_OS) UtteranceKind.INNER_THOUGHT else UtteranceKind.DIALOGUE,
                voicePersona = line.voicePersona,
                prevContext = line.prevContext,
            )
            val speech = voice.render(line.text, language, acting.takeIf { !it.isFlat }) ?: continue
            if (speech.samples.isEmpty() || speech.rate <= 0) continue
            val floats = ArrayList<Float>(speech.samples.size)
            for (sample in speech.samples) floats.add(sample / 32768f)
            clips.add(
                TheatreMixClip(
                    eventIndex = line.eventIndex,
                    kind = line.kind,
                    samples = floats,
                    rate = speech.rate.toUInt(),
                    pauseAfterMs = line.pauseAfterMs,
                    overlapPrevMs = line.overlapPrevMs,
                    sourceSentence = line.sourceSentence,
                ),
            )
        }

        val mixed = withContext(Dispatchers.Default) {
            core.theatreMixScenePcm(clips, 24_000u)
        }
        if (mixed.samples.isEmpty()) {
            throw IllegalStateException(t("本场未能合成有效音频，请检查语音配置后重试"))
        }
        val wavBytes = encodePcm16MonoWav(mixed.samples, mixed.rate.toInt().coerceAtLeast(8_000))
        withContext(Dispatchers.IO) { writeAtomic(outFile, wavBytes) }
        return withContext(Dispatchers.IO) {
            core.theatreRecordSceneAudio(
                bookId = bookId,
                section = section,
                sceneIndex = sceneIndex,
                audioRelPath = relPath,
                durationMs = mixed.durationMs,
                timings = mixed.timings,
                engineUsed = TheatreEngine.L2_SEQUENTIAL,
            )
        }
    }

    private fun resolvedVoiceCardId(sp: TheatreSpeaker): String? {
        sp.voiceCardId?.takeIf { it.isNotEmpty() }?.let { return it }
        sp.voiceId?.takeIf { it.startsWith("cloned.") || it.startsWith("card.") }?.let { return it }
        return null
    }

    private suspend fun tryNativeL3Render(
        core: YuyueCore,
        bookId: String,
        compiled: TheatreCompiledPayload,
    ): L3RenderOutcome = withContext(Dispatchers.IO) {
        when (compiled.engine) {
            TheatreEngine.SEED_AUDIO15 -> renderSeedAudio15(core, bookId, compiled)
            TheatreEngine.GEMINI38_MULTI -> renderGeminiMulti(compiled)
            TheatreEngine.ELEVEN_DIALOGUE -> renderElevenDialogue(compiled)
            TheatreEngine.FISH_DRAMA3 -> renderFishDrama3(core, bookId, compiled)
            TheatreEngine.QWEN_AUDIO_NEXT, TheatreEngine.L2_SEQUENTIAL -> L3RenderOutcome.Fallback(null)
        }
    }

    private fun renderSeedAudio15(
        core: YuyueCore,
        bookId: String,
        compiled: TheatreCompiledPayload,
    ): L3RenderOutcome {
        val key = seedAudioKey
            ?: return L3RenderOutcome.Fallback(t("未配置 Seed Audio 1.5（fal.ai）密钥，已改用多音色精编完成"))
        val bodyObj = JSONObject()
            .put("prompt", compiled.scriptText)
            .put("output_format", "wav")
            .put("speed", 1.0)
            .put("volume", 1.0)
            .put("pitch", 0)
        val audioUrls = JSONArray()
        for (sp in compiled.speakerRefs.take(6)) {
            val cardId = resolvedVoiceCardId(sp) ?: continue
            val ref = CardVoice.referenceWavAndText(core, bookId, cardId) ?: continue
            audioUrls.put("data:audio/wav;base64," + Base64.encodeToString(ref.first, Base64.NO_WRAP))
        }
        if (audioUrls.length() > 0) bodyObj.put("audio_urls", audioUrls)
        val req = Request.Builder()
            .url("https://fal.run/bytedance/seed-audio-1.5/text-to-audio")
            .post(bodyObj.toString().toRequestBody(jsonMedia))
            .header("Authorization", "Key $key")
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) {
                    return@use L3RenderOutcome.Fallback(t("Seed Audio 返回 HTTP %lld，已自动改用多音色精编完成", resp.code.toLong()))
                }
                val json = JSONObject(resp.body?.string().orEmpty())
                val audioUrl = json.optJSONObject("audio")?.optString("url").orEmpty()
                if (audioUrl.isEmpty()) {
                    return@use L3RenderOutcome.Fallback(t("Seed Audio 返回格式不完整，已改用多音色精编完成"))
                }
                http.newCall(Request.Builder().url(audioUrl).get().build()).execute().use { aResp ->
                    val raw = aResp.body?.bytes() ?: ByteArray(0)
                    if (!aResp.isSuccessful || raw.size <= 1000) {
                        return@use L3RenderOutcome.Fallback(t("Seed Audio 音频拉取失败（HTTP %lld），已改用多音色精编完成", aResp.code.toLong()))
                    }
                    val wav = if (isRiffWav(raw)) {
                        raw
                    } else {
                        val decoded = CloudVoice.decodeAudioBytes(raw, "mp3")
                            ?: return@use L3RenderOutcome.Fallback(t("Seed Audio 音频格式暂不支持解码，已改用多音色精编完成"))
                        encodeSpeechWav(decoded)
                    }
                    val durMs = wavDurationMs(wav)
                    if (durMs == 0u) return@use L3RenderOutcome.Fallback(null)
                    val timings = distributeTimingsProportionally(compiled.lines, durMs)
                    L3RenderOutcome.Rendered(wav, durMs, timings, TheatreEngine.SEED_AUDIO15)
                }
            }
        }.getOrElse {
            L3RenderOutcome.Fallback(t("Seed Audio 连接异常，已自动改用多音色精编完成"))
        }
    }

    private fun renderGeminiMulti(compiled: TheatreCompiledPayload): L3RenderOutcome {
        val key = geminiTheatreKey?.takeIf { it.isNotEmpty() }
            ?: return L3RenderOutcome.Fallback(t("未配置 Gemini 密钥，已改用多音色精编完成"))
        if (compiled.jsonBody.isEmpty()) return L3RenderOutcome.Fallback(null)
        val model = CloudVoice.Provider.Gemini.savedModel.ifEmpty { "gemini-3.8-flash-tts" }
        val encoded = URLEncoder.encode(model, "UTF-8").replace("+", "%20")
        val req = Request.Builder()
            .url("https://generativelanguage.googleapis.com/v1beta/models/$encoded:generateContent")
            .post(compiled.jsonBody.toRequestBody(jsonMedia))
            .header("x-goog-api-key", key)
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) {
                    return@use L3RenderOutcome.Fallback(t("Gemini 多角色返回 HTTP %lld，已自动改用多音色精编完成", resp.code.toLong()))
                }
                val raw = resp.body?.bytes() ?: ByteArray(0)
                val (wav, ext) = CloudVoice.decodeGeminiAudioResponse(raw)
                if (ext != "wav" || wav.size <= 44) {
                    return@use L3RenderOutcome.Fallback(t("Gemini 未返回音频数据，已改用多音色精编完成"))
                }
                val durMs = wavDurationMs(wav)
                val timings = distributeTimingsProportionally(compiled.lines, durMs)
                L3RenderOutcome.Rendered(wav, durMs, timings, TheatreEngine.GEMINI38_MULTI)
            }
        }.getOrElse {
            L3RenderOutcome.Fallback(t("Gemini 多角色请求异常，已自动改用多音色精编完成"))
        }
    }

    private fun renderElevenDialogue(compiled: TheatreCompiledPayload): L3RenderOutcome {
        val key = CloudVoice.Provider.ElevenLabs.apiKey?.takeIf { it.isNotEmpty() }
            ?: return L3RenderOutcome.Fallback(t("未配置 ElevenLabs 密钥，已改用多音色精编完成"))
        if (!compiled.speakerRefs.all { (it.voiceId ?: "").startsWith("cloud.elevenlabs.") }) {
            return L3RenderOutcome.Fallback(t("部分角色未指定 ElevenLabs 音色，已改用多音色精编完成"))
        }
        if (compiled.jsonBody.isEmpty()) return L3RenderOutcome.Fallback(null)
        val req = Request.Builder()
            .url("https://api.elevenlabs.io/v1/text-to-dialogue/with-timestamps?output_format=pcm_24000")
            .post(compiled.jsonBody.toRequestBody(jsonMedia))
            .header("xi-api-key", key)
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) {
                    return@use L3RenderOutcome.Fallback(t("ElevenLabs 对话返回 HTTP %lld，已自动改用多音色精编完成", resp.code.toLong()))
                }
                val json = JSONObject(resp.body?.string().orEmpty())
                val b64 = json.optString("audio_base64")
                val pcm = if (b64.isNotEmpty()) Base64.decode(b64, Base64.DEFAULT) else ByteArray(0)
                if (pcm.size <= 1000) {
                    return@use L3RenderOutcome.Fallback(t("ElevenLabs 未返回有效音频，已改用多音色精编完成"))
                }
                val wav = CloudVoice.wav(pcm, 24_000)
                val durMs = wavDurationMs(wav)
                val spokenLines = compiled.lines.filter { it.kind != TheatreEventKind.PAUSE && it.text.isNotEmpty() }
                val timings = ArrayList<TheatreEventTiming>()
                val segments = json.optJSONArray("voice_segments")
                if (segments != null) {
                    for (i in 0 until segments.length()) {
                        val seg = segments.optJSONObject(i) ?: continue
                        val inputIdx = seg.optInt("dialogue_input_index", -1)
                        val line = spokenLines.getOrNull(inputIdx) ?: continue
                        val startSec = seg.optDouble("start_time_seconds", -1.0)
                        val endSec = seg.optDouble("end_time_seconds", -1.0)
                        if (startSec < 0.0 || endSec < 0.0) continue
                        val startMs = (startSec * 1000.0).roundToLong().coerceAtLeast(0L).toUInt()
                        val endMs = (endSec * 1000.0).roundToLong().coerceAtLeast(startMs.toLong() + 1L).toUInt()
                        timings.add(TheatreEventTiming(line.eventIndex, line.sourceSentence, startMs, endMs))
                    }
                }
                val finalTimings = timings.ifEmpty { distributeTimingsProportionally(compiled.lines, durMs) }
                L3RenderOutcome.Rendered(wav, durMs, finalTimings, TheatreEngine.ELEVEN_DIALOGUE)
            }
        }.getOrElse {
            L3RenderOutcome.Fallback(t("ElevenLabs 请求异常，已自动改用多音色精编完成"))
        }
    }

    private fun renderFishDrama3(
        core: YuyueCore,
        bookId: String,
        compiled: TheatreCompiledPayload,
    ): L3RenderOutcome {
        val key = CloudVoice.Provider.Fish.apiKey?.takeIf { it.isNotEmpty() }
            ?: return L3RenderOutcome.Fallback(t("未配置 Fish Audio 密钥，已改用多音色精编完成"))
        if (compiled.scriptText.isEmpty()) return L3RenderOutcome.Fallback(null)
        val bodyObj = JSONObject()
            .put("text", compiled.scriptText)
            .put("format", "wav")
            .put("sample_rate", 24_000)
        val fishIds = compiled.speakerRefs.mapNotNull { sp ->
            sp.voiceId?.takeIf { it.startsWith("cloud.fish.") }?.removePrefix("cloud.fish.")?.takeIf { it.isNotEmpty() }
        }
        if (fishIds.size == compiled.speakerRefs.size && fishIds.isNotEmpty()) {
            bodyObj.put("reference_id", JSONArray(fishIds))
        } else {
            val refs = JSONArray()
            for (sp in compiled.speakerRefs) {
                val cardId = resolvedVoiceCardId(sp) ?: continue
                val ref = CardVoice.referenceWavAndText(core, bookId, cardId) ?: continue
                refs.put(
                    JSONObject()
                        .put("audio", Base64.encodeToString(ref.first, Base64.NO_WRAP))
                        .put("text", ref.second),
                )
            }
            if (refs.length() > 0) bodyObj.put("references", refs)
        }
        val req = Request.Builder()
            .url("https://api.fish.audio/v1/tts")
            .post(bodyObj.toString().toRequestBody(jsonMedia))
            .header("Authorization", "Bearer $key")
            .header("model", "drama-3")
            .build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) {
                    return@use L3RenderOutcome.Fallback(t("Fish 剧场返回 HTTP %lld，已自动改用多音色精编完成", resp.code.toLong()))
                }
                val wav = resp.body?.bytes() ?: ByteArray(0)
                if (wav.size <= 44 || !isRiffWav(wav)) {
                    return@use L3RenderOutcome.Fallback(t("Fish 剧场未返回 WAV 音频，已改用多音色精编完成"))
                }
                val durMs = wavDurationMs(wav)
                if (durMs == 0u) return@use L3RenderOutcome.Fallback(null)
                val timings = distributeTimingsProportionally(compiled.lines, durMs)
                L3RenderOutcome.Rendered(wav, durMs, timings, TheatreEngine.FISH_DRAMA3)
            }
        }.getOrElse {
            L3RenderOutcome.Fallback(t("Fish 剧场请求异常，已自动改用多音色精编完成"))
        }
    }

    // ── Playback & Live Prose Anchor Tracking ────────────────────────────────────

    fun isPlayingEpisode(bookId: String, section: UInt): Boolean =
        playingBookID == bookId && playingSection == section && isPlaying

    fun pauseIfPlaying() {
        if (!isPlaying) return
        tickJob?.cancel()
        tickJob = null
        runCatching { mediaPlayer?.pause() }
        isPlaying = false
    }

    fun cyclePlaybackRate() {
        val idx = supportedRates.indexOfFirst { abs(it - playbackRate) < 0.01f }.takeIf { it >= 0 } ?: 1
        updatePlaybackRate(supportedRates[(idx + 1) % supportedRates.size])
    }

    fun updatePlaybackRate(rate: Float) {
        playbackRate = rate.coerceIn(0.5f, 3.0f)
        mediaPlayer?.let { mp ->
            runCatching {
                val params = PlaybackParams().apply { speed = playbackRate }
                mp.playbackParams = params
                if (!isPlaying && mp.isPlaying) mp.pause()
            }
        }
    }

    fun play(episode: TheatreEpisode, dataDir: File, sceneIndex: UInt = 0u, bookTitle: String? = null) {
        val scene = episode.scenes.firstOrNull { it.sceneIndex == sceneIndex } ?: return
        val rel = playableRelPath(scene) ?: return
        val file = sceneAudioFile(dataDir, episode.bookId, episode.section, rel)
        if (!file.isFile) return

        stop()
        val mp = MediaPlayer()
        try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            mp.setDataSource(file.path)
            mp.prepare()
            runCatching {
                mp.playbackParams = PlaybackParams().apply { speed = playbackRate }
            }
            mp.setOnCompletionListener {
                scope.launch {
                    val ep = playbackEpisode
                    val idx = playingSceneIndex
                    val dir = playbackDataDir
                    if (ep != null && idx != null && dir != null) {
                        val next = ep.scenes.firstOrNull { it.sceneIndex > idx && playableRelPath(it) != null }
                        if (next != null) {
                            play(ep, dir, next.sceneIndex, playingBookTitle)
                            return@launch
                        }
                    }
                    tickJob?.cancel()
                    tickJob = null
                    isPlaying = false
                }
            }
            mp.start()
            mediaPlayer = mp
            playbackEpisode = episode
            playbackDataDir = dataDir
            playingBookID = episode.bookId
            if (!bookTitle.isNullOrEmpty()) playingBookTitle = bookTitle
            playingSection = episode.section
            playingSceneIndex = sceneIndex
            duration = (mp.duration / 1000.0).coerceAtLeast(0.1)
            currentTime = 0.0
            isPlaying = true
            updateActiveEvent(scene, 0.0)
            startTickLoop()
        } catch (_: Throwable) {
            runCatching { mp.release() }
            isPlaying = false
        }
    }

    fun togglePlayPause(episode: TheatreEpisode, dataDir: File, bookTitle: String? = null) {
        val mp = mediaPlayer
        if (playingBookID == episode.bookId && playingSection == episode.section && mp != null) {
            if (isPlaying) {
                tickJob?.cancel()
                tickJob = null
                runCatching { mp.pause() }
                isPlaying = false
            } else {
                runCatching {
                    mp.playbackParams = PlaybackParams().apply { speed = playbackRate }
                    mp.start()
                }
                isPlaying = true
                startTickLoop()
            }
            return
        }
        val firstReady = episode.scenes.firstOrNull { playableRelPath(it) != null }?.sceneIndex ?: 0u
        play(episode, dataDir, firstReady, bookTitle)
    }

    fun seekToEvent(
        episode: TheatreEpisode,
        dataDir: File,
        sceneIndex: UInt,
        event: TheatreEvent,
        bookTitle: String? = null,
    ) {
        if (playingBookID != episode.bookId || playingSection != episode.section || playingSceneIndex != sceneIndex || mediaPlayer == null) {
            play(episode, dataDir, sceneIndex, bookTitle)
        }
        seek(event.startMs.toDouble() / 1000.0)
    }

    fun seek(seconds: Double) {
        val mp = mediaPlayer ?: return
        val maxSec = (mp.duration / 1000.0).coerceAtLeast(0.0)
        val clamped = seconds.coerceIn(0.0, maxSec)
        runCatching { mp.seekTo((clamped * 1000.0).roundToInt()) }
        currentTime = clamped
        val ep = playbackEpisode
        val idx = playingSceneIndex
        if (ep != null && idx != null) {
            ep.scenes.firstOrNull { it.sceneIndex == idx }?.let { updateActiveEvent(it, clamped) }
        }
    }

    fun stop() {
        tickJob?.cancel()
        tickJob = null
        mediaPlayer?.let { mp ->
            runCatching { if (mp.isPlaying) mp.stop() }
            runCatching { mp.release() }
        }
        mediaPlayer = null
        isPlaying = false
        currentTime = 0.0
        duration = 0.0
        playingSceneIndex = null
        activeEventIndex = null
        activeSourceSentence = null
        activeSubtitle = ""
    }

    private fun startTickLoop() {
        tickJob?.cancel()
        tickJob = scope.launch {
            while (isActive) {
                delay(120L)
                val mp = mediaPlayer ?: return@launch
                val posSec = runCatching { mp.currentPosition / 1000.0 }.getOrDefault(currentTime)
                val durSec = runCatching { mp.duration / 1000.0 }.getOrDefault(duration).coerceAtLeast(0.1)
                currentTime = posSec
                duration = durSec
                val ep = playbackEpisode
                val idx = playingSceneIndex
                if (ep != null && idx != null) {
                    ep.scenes.firstOrNull { it.sceneIndex == idx }?.let { updateActiveEvent(it, posSec) }
                }
            }
        }
    }

    private fun updateActiveEvent(scene: TheatreScene, timeSec: Double) {
        val ms = (timeSec * 1000.0).roundToLong().coerceAtLeast(0L).toUInt()
        val ev = scene.events.firstOrNull { it.endMs > it.startMs && ms >= it.startMs && ms <= it.endMs }
            ?: scene.events.lastOrNull { it.startMs <= ms && it.text.isNotEmpty() }
            ?: scene.events.firstOrNull { it.text.isNotEmpty() }
        if (ev != null) {
            activeEventIndex = ev.eventIndex
            activeSourceSentence = ev.sourceSentence.toInt()
            activeSubtitle = ev.text
        } else {
            activeSourceSentence = scene.firstSentence.toInt()
        }
    }

    // ── Chapter & Whole-Book M4B Export ──────────────────────────────────────────

    suspend fun exportM4B(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: UInt,
        destination: File,
    ) = withContext(Dispatchers.IO) {
        val ep = core.theatreEpisode(bookId, section)
            ?.takeIf { it.scenes.isNotEmpty() }
            ?: throw IllegalStateException(t("尚未生成本章声剧"))
        val wavFiles = ep.scenes.mapNotNull { sc ->
            playableRelPath(sc)?.let { sceneAudioFile(dataDir, bookId, section, it) }?.takeIf { it.isFile }
        }
        if (wavFiles.isEmpty()) throw IllegalStateException(t("没有可导出的场景音频"))
        encodeWavsToM4b(wavFiles, destination)
        core.theatreStampM4b(bookId, section, destination.path)
    }

    suspend fun exportBookM4B(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        sections: List<UInt>,
        destination: File,
    ) = withContext(Dispatchers.IO) {
        val wavFiles = ArrayList<File>()
        val included = ArrayList<UInt>()
        for (sec in sections) {
            val ep = runCatching { core.theatreEpisode(bookId, sec) }.getOrNull() ?: continue
            val files = ep.scenes.mapNotNull { sc ->
                playableRelPath(sc)?.let { sceneAudioFile(dataDir, bookId, sec, it) }?.takeIf { it.isFile }
            }
            if (files.isNotEmpty()) {
                wavFiles.addAll(files)
                included.add(sec)
            }
        }
        if (wavFiles.isEmpty() || included.isEmpty()) {
            throw IllegalStateException(t("没有可导出的章节音频"))
        }
        encodeWavsToM4b(wavFiles, destination)
        core.theatreStampBookM4b(bookId, included, destination.path)
    }

    private fun encodeWavsToM4b(wavFiles: List<File>, outFile: File) {
        val targetRate = 24_000
        val chunks = ArrayList<ShortArray>(wavFiles.size)
        for (f in wavFiles) {
            val pcm = decodeWavToMonoPcm16(f, targetRate)
            if (pcm.isNotEmpty()) chunks.add(pcm)
        }
        if (chunks.isEmpty()) throw IOException(t("没有可导出的场景音频"))
        outFile.parentFile?.mkdirs()
        val part = File(outFile.parentFile, outFile.name + ".part").also { it.delete() }
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, targetRate, 1).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 64_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 1 shl 14)
        }
        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val muxer = MediaMuxer(part.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var track = -1
        val info = MediaCodec.BufferInfo()
        val timeoutUs = 10_000L

        fun drain(end: Boolean) {
            while (true) {
                val i = codec.dequeueOutputBuffer(info, if (end) timeoutUs else 0)
                when {
                    i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        track = muxer.addTrack(codec.outputFormat)
                        muxer.start()
                    }
                    i >= 0 -> {
                        val buf = codec.getOutputBuffer(i)!!
                        if (info.size > 0 && track >= 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            muxer.writeSampleData(track, buf, info)
                        }
                        codec.releaseOutputBuffer(i, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                    else -> if (!end) return
                }
            }
        }

        try {
            var totalSamples = 0L
            for (chunk in chunks) {
                var at = 0
                while (at < chunk.size) {
                    val i = codec.dequeueInputBuffer(timeoutUs)
                    if (i < 0) {
                        drain(false)
                        continue
                    }
                    val buf = codec.getInputBuffer(i)!!.order(ByteOrder.nativeOrder())
                    buf.clear()
                    val n = minOf(buf.capacity() / 2, chunk.size - at)
                    for (k in 0 until n) buf.putShort(chunk[at + k])
                    codec.queueInputBuffer(i, 0, n * 2, totalSamples * 1_000_000L / targetRate, 0)
                    at += n
                    totalSamples += n
                    drain(false)
                }
            }
            while (true) {
                val i = codec.dequeueInputBuffer(timeoutUs)
                if (i >= 0) {
                    codec.queueInputBuffer(i, 0, 0, totalSamples * 1_000_000L / targetRate, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    break
                }
                drain(false)
            }
            drain(true)
        } finally {
            runCatching { codec.stop() }
            codec.release()
            runCatching { if (track >= 0) muxer.stop() }
            muxer.release()
        }
        if (track < 0) {
            part.delete()
            throw IOException(t("无法初始化 M4B 导出器"))
        }
        if (outFile.exists()) outFile.delete()
        if (!part.renameTo(outFile)) {
            part.copyTo(outFile, overwrite = true)
            part.delete()
        }
    }

    // ── WAV Helpers ──────────────────────────────────────────────────────────────

    private fun writeAtomic(dest: File, bytes: ByteArray) {
        dest.parentFile?.mkdirs()
        val tmp = File(dest.parentFile, dest.name + ".tmp")
        FileOutputStream(tmp).use { it.write(bytes) }
        if (dest.exists()) dest.delete()
        if (!tmp.renameTo(dest)) {
            tmp.copyTo(dest, overwrite = true)
            tmp.delete()
        }
    }

    private fun isRiffWav(bytes: ByteArray): Boolean =
        bytes.size >= 12 &&
            bytes[0] == 'R'.code.toByte() &&
            bytes[1] == 'I'.code.toByte() &&
            bytes[2] == 'F'.code.toByte() &&
            bytes[3] == 'F'.code.toByte()

    private fun encodeSpeechWav(speech: Speech): ByteArray {
        val pcm = ByteArray(speech.samples.size * 2)
        val bb = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN)
        for (s in speech.samples) bb.putShort(s)
        return CloudVoice.wav(pcm, speech.rate.coerceAtLeast(8_000))
    }

    internal fun encodePcm16MonoWav(samples: List<Float>, rate: Int): ByteArray {
        val pcm = ByteArray(samples.size * 2)
        val bb = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN)
        for (f in samples) {
            val v = (f.coerceIn(-1f, 1f) * 32767f).roundToInt().coerceIn(-32768, 32767).toShort()
            bb.putShort(v)
        }
        return CloudVoice.wav(pcm, rate)
    }

    internal fun wavDurationMs(wav: ByteArray): UInt {
        if (!isRiffWav(wav) || wav.size < 44) return 0u
        val bb = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN)
        var offset = 12
        var byteRate = 0
        var dataSize = 0
        while (offset + 8 <= wav.size) {
            val id = String(wav, offset, 4, Charsets.US_ASCII)
            val size = bb.getInt(offset + 4).coerceAtLeast(0)
            val payload = offset + 8
            if (id == "fmt " && payload + 12 <= wav.size) {
                byteRate = bb.getInt(payload + 8)
            } else if (id == "data") {
                dataSize = minOf(size, (wav.size - payload).coerceAtLeast(0))
                break
            }
            offset = payload + size + (size and 1)
        }
        if (byteRate <= 0 || dataSize <= 0) return 0u
        return ((dataSize.toLong() * 1000L) / byteRate.toLong()).coerceAtLeast(1L).toUInt()
    }

    private fun decodeWavToMonoPcm16(file: File, targetRate: Int): ShortArray {
        val bytes = file.readBytes()
        if (!isRiffWav(bytes) || bytes.size < 44) return ShortArray(0)
        val bb = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        var offset = 12
        var audioFormat = 1
        var channels = 1
        var sampleRate = targetRate
        var bitsPerSample = 16
        var dataOffset = -1
        var dataSize = 0
        while (offset + 8 <= bytes.size) {
            val id = String(bytes, offset, 4, Charsets.US_ASCII)
            val size = bb.getInt(offset + 4).coerceAtLeast(0)
            val payload = offset + 8
            if (id == "fmt " && payload + 16 <= bytes.size) {
                audioFormat = bb.getShort(payload).toInt() and 0xFFFF
                channels = (bb.getShort(payload + 2).toInt() and 0xFFFF).coerceAtLeast(1)
                sampleRate = bb.getInt(payload + 4).coerceAtLeast(8_000)
                bitsPerSample = (bb.getShort(payload + 14).toInt() and 0xFFFF).coerceAtLeast(8)
            } else if (id == "data") {
                dataOffset = payload
                dataSize = minOf(size, (bytes.size - payload).coerceAtLeast(0))
                break
            }
            offset = payload + size + (size and 1)
        }
        if (dataOffset < 0 || dataSize <= 0) return ShortArray(0)
        val bytesPerSample = bitsPerSample / 8
        val frameSize = bytesPerSample * channels
        if (frameSize <= 0) return ShortArray(0)
        val frames = dataSize / frameSize
        val mono = FloatArray(frames)
        for (i in 0 until frames) {
            var sum = 0f
            for (c in 0 until channels) {
                val pos = dataOffset + i * frameSize + c * bytesPerSample
                val sample = when {
                    audioFormat == 3 && bitsPerSample == 32 -> bb.getFloat(pos)
                    bitsPerSample == 16 -> bb.getShort(pos) / 32768f
                    else -> 0f
                }
                sum += sample
            }
            mono[i] = sum / channels
        }
        if (sampleRate == targetRate) {
            return ShortArray(mono.size) { i -> (mono[i].coerceIn(-1f, 1f) * 32767f).roundToInt().toShort() }
        }
        val ratio = sampleRate.toDouble() / targetRate.toDouble()
        val outLen = (mono.size / ratio).roundToInt().coerceAtLeast(1)
        val last = (mono.size - 1).coerceAtLeast(0)
        return ShortArray(outLen) { i ->
            val pos = i * ratio
            val idx = pos.toInt().coerceIn(0, last)
            val frac = (pos - idx).toFloat()
            val a = mono[idx]
            val b = if (idx < last) mono[idx + 1] else a
            ((a + (b - a) * frac).coerceIn(-1f, 1f) * 32767f).roundToInt().toShort()
        }
    }

    internal fun distributeTimingsProportionally(
        lines: List<TheatreCompiledLine>,
        totalDurationMs: UInt,
    ): List<TheatreEventTiming> {
        val spoken = lines.filter { it.kind != TheatreEventKind.PAUSE && it.text.isNotEmpty() }
        if (spoken.isEmpty() || totalDurationMs == 0u) return emptyList()
        val weights = spoken.map { it.text.length.coerceAtLeast(1) }
        val totalWeight = weights.sum().coerceAtLeast(1)
        val totalMs = totalDurationMs.toLong()
        val out = ArrayList<TheatreEventTiming>(spoken.size)
        var cursor = 0L
        for (i in spoken.indices) {
            val line = spoken[i]
            val share = if (i == spoken.lastIndex) (totalMs - cursor).coerceAtLeast(1L)
            else ((totalMs * weights[i]) / totalWeight).coerceAtLeast(1L)
            val end = (cursor + share).coerceAtMost(totalMs)
            out.add(TheatreEventTiming(line.eventIndex, line.sourceSentence, cursor.toUInt(), end.toUInt()))
            cursor = end
        }
        return out
    }
}
