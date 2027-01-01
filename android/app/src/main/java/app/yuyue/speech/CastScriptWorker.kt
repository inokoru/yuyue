package app.yuyue.speech

import androidx.compose.runtime.mutableStateMapOf
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionError
import app.yuyue.companion.CompanionUsage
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
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CastApplyResult
import uniffi.yuyue_core.CastChunkPrompt
import uniffi.yuyue_core.CastMode
import uniffi.yuyue_core.CastPlaySegment
import uniffi.yuyue_core.CastSectionStatus
import uniffi.yuyue_core.CastVoiceSlot
import uniffi.yuyue_core.CharacterAge
import uniffi.yuyue_core.CharacterGender
import uniffi.yuyue_core.SectionKind
import uniffi.yuyue_core.YuyueCore
import java.io.File
import kotlin.math.roundToInt

/**
 * Whole-chapter 1-Pass streaming speaker attribution worker + native multi-voice playback coordinator (Android).
 *
 * - Whole-chapter attribution by default (up to ~5500 chars / 75 quotes) with `FIX` backtracking and
 *   5-dimension `voice_persona`, plus background next-chapter prefetch.
 * - Passes full [VoiceActing] (`direction`, `mood`, `utteranceKind`, `voicePersona`, `prevContext`)
 *   straight through to TTS engines and finishes every segment with 1ms Rust DSP polish + inner-thought EQ.
 */
object CastScriptWorker {
    const val OUTPUT_RATE = 24_000

    sealed interface State {
        data object Idle : State
        data class Running(
            val section: Int,
            val done: Int,
            val total: Int,
            val appliedQuotes: Int = 0,
            val totalQuotes: Int = 0,
        ) : State
        data class Stopped(val message: String) : State
    }

    val states = mutableStateMapOf<String, State>()
    val updated = MutableSharedFlow<String>(extraBufferCapacity = 32)

    private val scope: CoroutineScope = MainScope()
    private val jobs = HashMap<String, Job>()
    private val prefetchJobs = HashMap<String, Job>()
    private val checkingBooks = HashSet<String>()
    private val failedSections = HashSet<String>()
    @Volatile
    private var authBlocked: Boolean = false

    val llmConfig: CompanionConfig?
        get() = CompanionConfig.current?.takeIf { it.isReady }

    fun state(bookId: String): State = states[bookId] ?: State.Idle

    fun isRunning(bookId: String): Boolean = states[bookId] is State.Running

    /** Pure gating predicate shared by auto-attribution and unit tests. */
    fun shouldAutoAttribute(
        hasDialogue: Boolean,
        doneChunks: UInt,
        totalChunks: UInt,
        alreadyFailed: Boolean,
        authBlocked: Boolean,
    ): Boolean = hasDialogue && totalChunks > 0u && doneChunks < totalChunks && !alreadyFailed && !authBlocked

    private fun sectionKey(bookId: String, section: Int): String = "$bookId::$section"

    fun resetCooldown(bookId: String? = null) {
        authBlocked = false
        if (bookId != null) {
            val prefix = "$bookId::"
            failedSections.removeAll { it.startsWith(prefix) }
        } else {
            failedSections.clear()
        }
    }

    /**
     * Ensures `section` (and optionally the next text section once `section` is complete) is
     * attributed in the background without blocking playback or repeatedly retrying failures.
     */
    fun ensureAttributed(
        core: YuyueCore,
        bookId: String,
        section: Int,
        prefetchNext: Boolean = true,
        userInitiated: Boolean = false,
    ) {
        if (userInitiated) resetCooldown(bookId)
        if (llmConfig == null || authBlocked) return
        scope.launch {
            if (jobs[bookId]?.isActive == true || !checkingBooks.add(bookId)) return@launch
            try {
                val (curStatus, nextSec, nextStatus) = withContext(Dispatchers.IO) {
                    val cur = runCatching { core.castSectionStatus(bookId, section.toUInt()) }.getOrNull()
                    if (!prefetchNext) {
                        Triple(cur, null, null)
                    } else {
                        val next = nextTextSectionSync(core, bookId, section)
                        val nextSt = next?.let { runCatching { core.castSectionStatus(bookId, it.toUInt()) }.getOrNull() }
                        Triple(cur, next, nextSt)
                    }
                }
                if (jobs[bookId]?.isActive == true || authBlocked) return@launch
                if (curStatus != null && shouldAutoAttribute(
                        hasDialogue = curStatus.hasDialogue,
                        doneChunks = curStatus.doneChunks,
                        totalChunks = curStatus.totalChunks,
                        alreadyFailed = failedSections.contains(sectionKey(bookId, section)),
                        authBlocked = authBlocked,
                    )
                ) {
                    attributeSection(core, bookId, section, prefetchNext = prefetchNext, userInitiated = userInitiated)
                    return@launch
                }
                if (prefetchNext && nextSec != null && nextStatus != null && shouldAutoAttribute(
                        hasDialogue = nextStatus.hasDialogue,
                        doneChunks = nextStatus.doneChunks,
                        totalChunks = nextStatus.totalChunks,
                        alreadyFailed = failedSections.contains(sectionKey(bookId, nextSec)),
                        authBlocked = authBlocked,
                    )
                ) {
                    attributeSection(core, bookId, nextSec, prefetchNext = false, userInitiated = false, silent = true)
                }
            } finally {
                checkingBooks.remove(bookId)
            }
        }
    }

    fun attributeSection(
        core: YuyueCore,
        bookId: String,
        section: Int,
        prefetchNext: Boolean = true,
        userInitiated: Boolean = true,
        silent: Boolean = false,
    ) {
        val cur = states[bookId]
        if (cur is State.Running && cur.section == section && jobs[bookId]?.isActive == true) return
        if (userInitiated) resetCooldown(bookId)
        val cfg = llmConfig
        if (cfg == null) {
            if (!silent) {
                states[bookId] = State.Stopped(t("尚未配置大模型，请在「我的 › 书伴」中添加服务商；当前仍可用双声模式"))
            }
            return
        }
        jobs.remove(bookId)?.cancel()
        jobs[bookId] = scope.launch {
            val ok = runAttribution(core, bookId, section, cfg, silent = silent)
            if (ok && prefetchNext && isActive && !authBlocked) {
                val nextSec = withContext(Dispatchers.IO) { nextTextSectionSync(core, bookId, section) }
                if (nextSec != null && !failedSections.contains(sectionKey(bookId, nextSec))) {
                    runAttribution(core, bookId, nextSec, cfg, silent = true)
                }
            }
            jobs.remove(bookId)
        }
    }

    fun cancel(bookId: String) {
        jobs.remove(bookId)?.cancel()
        states[bookId] = State.Idle
    }

    private fun nextTextSectionSync(core: YuyueCore, bookId: String, afterSection: Int): Int? {
        val sections = runCatching { core.book(bookId).sections }.getOrNull() ?: return null
        val start = afterSection + 1
        if (start >= sections.size) return null
        for (idx in start until sections.size) {
            val s = sections[idx]
            if (s.linear && s.kind == SectionKind.TEXT) return idx
        }
        return null
    }

    private suspend fun runAttribution(
        core: YuyueCore,
        bookId: String,
        section: Int,
        config: CompanionConfig,
        silent: Boolean,
    ): Boolean {
        val key = sectionKey(bookId, section)
        while (scope.isActive) {
            val prompt = withContext(Dispatchers.IO) {
                runCatching { core.castNextChunkPrompt(bookId, section.toUInt()) }.getOrNull()
            } ?: run {
                failedSections.remove(key)
                if (!silent) states[bookId] = State.Idle
                return true
            }
            val chunkIndex = prompt.chunkIndex
            val totalChunks = prompt.totalChunks.toInt().coerceAtLeast(1)
            if (!silent) {
                states[bookId] = State.Running(
                    section = section,
                    done = chunkIndex.toInt(),
                    total = totalChunks,
                    appliedQuotes = 0,
                    totalQuotes = 0,
                )
            }
            val flusher = CastStreamFlusher(
                scope = scope,
                core = core,
                bookId = bookId,
                section = section.toUInt(),
                chunkIndex = chunkIndex,
            ) { res ->
                scope.launch {
                    if (!silent) {
                        states[bookId] = State.Running(
                            section = section,
                            done = chunkIndex.toInt(),
                            total = totalChunks,
                            appliedQuotes = res.appliedQuotes.toInt(),
                            totalQuotes = res.totalQuotes.toInt(),
                        )
                    }
                    updated.tryEmit(bookId)
                }
            }
            try {
                val text = askFastLlm(config, prompt) { cumulative ->
                    flusher.offer(cumulative)
                }
                flusher.drain()
                withContext(Dispatchers.IO) {
                    core.castApplyChunkLines(bookId, section.toUInt(), chunkIndex, text, isFinal = true)
                }
                failedSections.remove(key)
                authBlocked = false
                updated.tryEmit(bookId)
            } catch (e: CancellationException) {
                flusher.cancel()
                throw e
            } catch (e: CompanionError) {
                flusher.cancel()
                if (e.kind == CompanionError.Kind.BadKey ||
                    e.kind == CompanionError.Kind.NoCredit ||
                    e.kind == CompanionError.Kind.BudgetExceeded
                ) {
                    authBlocked = true
                } else {
                    failedSections.add(key)
                }
                if (!silent) states[bookId] = State.Stopped(e.message ?: t("角色识别暂停，请检查书伴模型设置"))
                return false
            } catch (e: Throwable) {
                flusher.cancel()
                failedSections.add(key)
                if (!silent) states[bookId] = State.Stopped(Companion.message(e))
                return false
            }
        }
        return false
    }

    private suspend fun askFastLlm(
        config: CompanionConfig,
        prompt: CastChunkPrompt,
        onStream: ((String) -> Unit)? = null,
    ): String {
        var wait = 2000L
        repeat(2) {
            try {
                return Companion.answer(
                    config = config,
                    system = prompt.systemPrompt,
                    prompt = prompt.userPrompt,
                    maxTokens = prompt.maxOutputTokens.toInt().coerceAtLeast(512),
                    cachePrefixLen = prompt.cachePrefixLen.toInt(),
                    fast = true,
                    source = CompanionUsage.Source.Drama,
                    onStream = onStream,
                )
            } catch (e: CompanionError) {
                if (e.kind != CompanionError.Kind.RateLimited) throw e
            } catch (_: java.io.IOException) {
            }
            delay(wait)
            wait *= 2
        }
        return Companion.answer(
            config = config,
            system = prompt.systemPrompt,
            prompt = prompt.userPrompt,
            maxTokens = prompt.maxOutputTokens.toInt().coerceAtLeast(512),
            cachePrefixLen = prompt.cachePrefixLen.toInt(),
            fast = true,
            source = CompanionUsage.Source.Drama,
            onStream = onStream,
        )
    }

    // ── Universal Native Voice Slot Catalog ───────────────────────────────────────

    val defaultEdgeZhSlots: List<CastVoiceSlot> = listOf(
        CastVoiceSlot("cloud.edge.zh-CN-YunxiNeural", CharacterGender.M, CharacterAge.YOUNG),
        CastVoiceSlot("cloud.edge.zh-CN-YunjianNeural", CharacterGender.M, CharacterAge.MIDDLE),
        CastVoiceSlot("cloud.edge.zh-CN-YunyangNeural", CharacterGender.M, CharacterAge.MIDDLE),
        CastVoiceSlot("cloud.edge.zh-CN-YunxiaNeural", CharacterGender.M, CharacterAge.TEEN),
        CastVoiceSlot("cloud.edge.zh-CN-XiaoxiaoNeural", CharacterGender.F, CharacterAge.YOUNG),
        CastVoiceSlot("cloud.edge.zh-CN-XiaoyiNeural", CharacterGender.F, CharacterAge.TEEN),
        CastVoiceSlot("cloud.edge.zh-CN-liaoning-XiaobeiNeural", CharacterGender.F, CharacterAge.MIDDLE),
        CastVoiceSlot("cloud.edge.zh-CN-shaanxi-XiaoniNeural", CharacterGender.F, CharacterAge.YOUNG),
    )

    val defaultEdgeEnSlots: List<CastVoiceSlot> = listOf(
        CastVoiceSlot("cloud.edge.en-US-AndrewNeural", CharacterGender.M, CharacterAge.YOUNG),
        CastVoiceSlot("cloud.edge.en-US-BrianNeural", CharacterGender.M, CharacterAge.MIDDLE),
        CastVoiceSlot("cloud.edge.en-US-ChristopherNeural", CharacterGender.M, CharacterAge.OLD),
        CastVoiceSlot("cloud.edge.en-US-AriaNeural", CharacterGender.F, CharacterAge.YOUNG),
        CastVoiceSlot("cloud.edge.en-US-JennyNeural", CharacterGender.F, CharacterAge.YOUNG),
        CastVoiceSlot("cloud.edge.en-US-EmmaNeural", CharacterGender.F, CharacterAge.MIDDLE),
    )

    private fun directorRank(p: CloudVoice.Provider): Int = when (p) {
        CloudVoice.Provider.Xiaomi -> 0
        CloudVoice.Provider.Moss -> 1
        CloudVoice.Provider.Gemini -> 2
        CloudVoice.Provider.MiniMax -> 3
        CloudVoice.Provider.Fish -> 4
        CloudVoice.Provider.Volcengine -> 5
        CloudVoice.Provider.DashScope -> 6
        CloudVoice.Provider.ElevenLabs -> 7
        CloudVoice.Provider.OpenAI -> 8
        CloudVoice.Provider.Azure -> 9
        CloudVoice.Provider.VoiceStudio,
        CloudVoice.Provider.Voicebox,
        CloudVoice.Provider.MlxAudio,
        CloudVoice.Provider.Speaches,
        CloudVoice.Provider.Local,
        -> 10
        CloudVoice.Provider.SiliconFlow, CloudVoice.Provider.Deepgram -> 11
        CloudVoice.Provider.Edge, CloudVoice.Provider.Free -> 12
    }

    private fun parseAge(raw: String?): CharacterAge = when (raw?.trim()?.lowercase()) {
        "child" -> CharacterAge.CHILD
        "teen" -> CharacterAge.TEEN
        "young" -> CharacterAge.YOUNG
        "middle", "middle_aged" -> CharacterAge.MIDDLE
        "old", "elder", "elderly" -> CharacterAge.OLD
        else -> CharacterAge.YOUNG
    }

    suspend fun voiceSlots(
        core: YuyueCore,
        dataDir: File,
        language: String,
        @Suppress("UNUSED_PARAMETER") bookId: String,
        preset: String,
    ): List<CastVoiceSlot> {
        val out = mutableListOf<CastVoiceSlot>()
        val seen = HashSet<String>()
        fun addUnique(s: CastVoiceSlot) {
            if (seen.add(s.id)) out += s
        }

        // 1. Configured Cloud voices (prioritize L2 acting-capable providers when preset == "cloud_director").
        val clouds = CloudVoice.all().let { all ->
            if (preset == "cloud_director") all.sortedBy { directorRank(it.provider) } else all
        }
        for (cv in clouds) {
            if (!cv.speaks(language)) continue
            val g = when (cv.gender?.trim()?.lowercase()) {
                "m", "male" -> CharacterGender.M
                "f", "female" -> CharacterGender.F
                else -> CharacterGender.UNKNOWN
            }
            if (g != CharacterGender.UNKNOWN) {
                addUnique(CastVoiceSlot(cv.id, g, parseAge(cv.age)))
            }
        }

        // 2. Offline NeuTTS, Pokka & Kokoro speakers.
        if (NeuTtsModel.canRun(dataDir) && NeuTtsModel.supportsLanguage(language)) {
            for (nv in NeuTtsModel.voices(dataDir, language)) {
                addUnique(CastVoiceSlot(nv.id, nv.spec.gender, CharacterAge.YOUNG))
            }
        }
        val pokkaTier = PokkaModel.activeTier(dataDir)
        if (pokkaTier != null && PokkaModel.supportsLanguage(language, pokkaTier)) {
            for (pv in PokkaModel.voices(dataDir, language)) {
                addUnique(CastVoiceSlot(pv.id, pv.spec.gender, CharacterAge.YOUNG))
            }
        }
        if (MiliModel.canRun(dataDir) && MiliModel.supportsLanguage(language)) {
            for (mv in MiliModel.voices(dataDir, language)) {
                addUnique(CastVoiceSlot(mv.id, mv.spec.gender, CharacterAge.YOUNG))
            }
        }
        if (KokoroModel.canRun(dataDir)) {
            for (kv in KokoroModel.voices(core, dataDir, language)) {
                addUnique(CastVoiceSlot(kv.id, kv.speaker.gender, CharacterAge.YOUNG))
            }
        }

        // 3. Playable local Pokka & cloud-backed cloned voices (ElevenLabs or Fish Audio zero-shot).
        val clonedCards = runCatching { core.cardsCloned() }.getOrDefault(emptyList())
        val cardsById = clonedCards.associateBy { it.id }
        if (pokkaTier != null && PokkaModel.supportsLanguage(language, pokkaTier)) {
            for (card in clonedCards) {
                if (ClonedVoices.hasLocalPokkaVoice(card.id)) {
                    addUnique(CastVoiceSlot(card.id, card.gender, card.age))
                }
            }
        }
        for (cv in ClonedVoices.all().filter { it.isReady }) {
            val card = cardsById[cv.id]
            addUnique(CastVoiceSlot(cv.id, card?.gender ?: CharacterGender.UNKNOWN, card?.age ?: CharacterAge.UNKNOWN))
        }
        if (CloudVoice.Provider.Fish.isSetUp) {
            for (card in clonedCards) {
                addUnique(CastVoiceSlot(card.id, card.gender, card.age))
            }
        }

        // 4. Default curated Edge troupe fallback.
        if (preset == "edge_free" || out.isEmpty()) {
            val defaults = if (language.lowercase().startsWith("en")) defaultEdgeEnSlots else defaultEdgeZhSlots
            defaults.forEach(::addUnique)
        }

        return out
    }

    // ── Sentence Render + 3-Sentence Lookahead Prefetch ──────────────────────────

    data class RenderedSentence(val speech: Speech?, val roleName: String?)

    fun actingFor(seg: CastPlaySegment): VoiceActing? {
        val va = VoiceActing(
            direction = seg.direction,
            mood = seg.mood,
            utteranceKind = seg.utteranceKind,
            voicePersona = seg.voicePersona,
            prevContext = seg.prevContext,
        )
        return va.takeIf { !it.isFlat }
    }

    /**
     * Renders one sentence using native multi-voice casting + full [VoiceActing] pass-through
     * + 1ms Rust DSP loudness & inner-thought EQ polish.
     * Returns `null` when multi-voice is OFF so `Player` falls through to regular single-voice reading.
     */
    suspend fun renderSentence(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: Int,
        sentence: Int,
        language: String,
        defaultNarratorId: String,
    ): RenderedSentence? {
        val cfg = withContext(Dispatchers.IO) { runCatching { core.castConfig(bookId) }.getOrNull() }
            ?: return null
        if (!cfg.enabled || cfg.mode == CastMode.OFF) return null
        if (cfg.mode == CastMode.TROUPE) {
            ensureAttributed(core, bookId, section, prefetchNext = true)
        }

        val slots = voiceSlots(core, dataDir, language, bookId, cfg.troupePreset)
        val plan = withContext(Dispatchers.IO) {
            core.castSectionPlan(bookId, section.toUInt(), slots, defaultNarratorId)
        }
        val segs = plan.filter { it.sentence.toInt() == sentence }
        if (segs.isEmpty()) return RenderedSentence(null, null)

        val chunks = mutableListOf<ShortArray>()
        var primaryRole: String? = null
        for (seg in segs) {
            if (primaryRole == null && !seg.roleName.isNullOrEmpty()) {
                primaryRole = seg.roleName
            }
            val voice = Voices.find(seg.voiceId, bookId) ?: Voices.find(defaultNarratorId, bookId) ?: continue
            val acting = actingFor(seg)
            val baseSpeech = voice.render(seg.text, language, acting) ?: continue
            val polished = withContext(Dispatchers.Default) {
                polishSegmentToOutputRate(core, baseSpeech, seg.pauseAfterMs, seg.utteranceKind)
            }
            if (polished.isNotEmpty()) chunks += polished
        }
        if (chunks.isEmpty()) return RenderedSentence(null, primaryRole)
        val total = chunks.sumOf { it.size }
        val stitched = ShortArray(total)
        var off = 0
        for (c in chunks) {
            System.arraycopy(c, 0, stitched, off, c.size)
            off += c.size
        }
        return RenderedSentence(Speech(stitched, OUTPUT_RATE), primaryRole)
    }

    fun prefetchAhead(
        core: YuyueCore,
        dataDir: File,
        bookId: String,
        section: Int,
        fromSentence: Int,
        language: String,
        defaultNarratorId: String,
    ) {
        prefetchJobs.remove(bookId)?.cancel()
        prefetchJobs[bookId] = scope.launch(Dispatchers.IO) {
            val cfg = runCatching { core.castConfig(bookId) }.getOrNull() ?: return@launch
            if (!cfg.enabled || cfg.mode == CastMode.OFF) return@launch
            val slots = voiceSlots(core, dataDir, language, bookId, cfg.troupePreset)
            val plan = runCatching { core.castSectionPlan(bookId, section.toUInt(), slots, defaultNarratorId) }
                .getOrNull() ?: return@launch
            val range = (fromSentence + 1)..(fromSentence + 3)
            for (seg in plan) {
                if (!isActive) return@launch
                if (seg.sentence.toInt() !in range) continue
                val voice = Voices.find(seg.voiceId, bookId) ?: continue
                runCatching { voice.render(seg.text, language, actingFor(seg)) }
            }
        }
    }

    private fun polishSegmentToOutputRate(
        core: YuyueCore,
        speech: Speech,
        pauseAfterMs: UInt,
        utteranceKind: uniffi.yuyue_core.UtteranceKind,
    ): ShortArray {
        val samples = speech.samples
        if (samples.isEmpty() || speech.rate <= 0) return ShortArray(0)
        val floats = ArrayList<Float>(samples.size)
        for (s in samples) floats.add(s / 32768f)
        val polished = core.castPolishPcm(floats, speech.rate.toUInt(), pauseAfterMs, utteranceKind)
        val outFloats = polished.samples
        val inRate = polished.rate.toInt().coerceAtLeast(1)
        if (inRate == OUTPUT_RATE) {
            return ShortArray(outFloats.size) { i ->
                (outFloats[i].coerceIn(-1f, 1f) * 32767f).roundToInt().toShort()
            }
        }
        val ratio = inRate.toDouble() / OUTPUT_RATE.toDouble()
        val outLen = (outFloats.size / ratio).roundToInt().coerceAtLeast(1)
        val last = outFloats.size - 1
        return ShortArray(outLen) { i ->
            val pos = i * ratio
            val idx = pos.toInt().coerceIn(0, last)
            val frac = (pos - idx).toFloat()
            val a = outFloats[idx]
            val b = if (idx < last) outFloats[idx + 1] else a
            val v = a + (b - a) * frac
            (v.coerceIn(-1f, 1f) * 32767f).roundToInt().toShort()
        }
    }
}

/**
 * Serializes incremental SSE line flushes during 1-Pass attribution so characters and bubbles
 * stream into the UI within ~1–2 s without partial-line corruption or concurrent SQLite writes.
 */
private class CastStreamFlusher(
    private val scope: CoroutineScope,
    private val core: YuyueCore,
    private val bookId: String,
    private val section: UInt,
    private val chunkIndex: UInt,
    private val onApplied: (CastApplyResult) -> Unit,
) {
    private val lock = Any()
    private val ioMutex = Mutex()
    private var pendingPrefix: String? = null
    private var lastFlushedBytes: Int = 0
    private var lastFlushTimeMs: Long = 0L
    private var drainJob: Job? = null

    fun offer(cumulative: String) {
        val nl = cumulative.lastIndexOf('\n')
        if (nl < 0) return
        val prefix = cumulative.substring(0, nl + 1)
        val byteCount = prefix.toByteArray(Charsets.UTF_8).size
        synchronized(lock) {
            if (byteCount <= lastFlushedBytes) return
            pendingPrefix = prefix
            if (drainJob?.isActive != true) {
                drainJob = scope.launch(Dispatchers.IO) { drainLoop() }
            }
        }
    }

    private suspend fun drainLoop() {
        while (true) {
            val next = synchronized(lock) {
                val p = pendingPrefix
                pendingPrefix = null
                p
            } ?: return
            val waitMs = synchronized(lock) {
                if (lastFlushedBytes == 0) 0L
                else (320L - (System.currentTimeMillis() - lastFlushTimeMs)).coerceAtLeast(0L)
            }
            if (waitMs > 0L) {
                delay(waitMs)
                val newer = synchronized(lock) {
                    val p = pendingPrefix
                    pendingPrefix = null
                    p
                }
                apply(newer ?: next)
            } else {
                apply(next)
            }
        }
    }

    private suspend fun apply(prefix: String) {
        ioMutex.withLock {
            val bytes = prefix.toByteArray(Charsets.UTF_8).size
            synchronized(lock) {
                if (bytes <= lastFlushedBytes) return
                lastFlushedBytes = bytes
                lastFlushTimeMs = System.currentTimeMillis()
            }
            val res = runCatching {
                core.castApplyChunkLines(bookId, section, chunkIndex, prefix, isFinal = false)
            }.getOrNull()
            if (res != null) onApplied(res)
        }
    }

    suspend fun drain() {
        val job = synchronized(lock) {
            pendingPrefix = null
            drainJob
        }
        job?.join()
    }

    fun cancel() {
        val job = synchronized(lock) {
            pendingPrefix = null
            drainJob
        }
        job?.cancel()
    }
}
