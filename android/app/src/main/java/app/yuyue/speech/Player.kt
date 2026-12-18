package app.yuyue.speech

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.PlaybackParams
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.design.Prefs
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import uniffi.yuyue_core.BookDetail
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.SentencePlayState
import uniffi.yuyue_core.StepControlAction
import uniffi.yuyue_core.StepControlInput
import uniffi.yuyue_core.StepEndOutcome
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.playbackAfterSentenceEnd
import uniffi.yuyue_core.playbackControlAction
import uniffi.yuyue_core.playbackShouldSmartRewind

/**
 * Reads a book aloud one sentence at a time, for every voice alike, as on
 * Apple. A sentence is rendered to audio before it plays, so its length is known exactly and the
 * ink line keeps pace with the voice. The player prepares upcoming sentences while the current
 * one plays, with extra buffering for on-device neural voices. Speed is applied while playing
 * (pitch kept). The notification and lock screen show the book and take playback controls.
 */
class Player(private val context: Context, private val core: YuyueCore, val detail: BookDetail, script: Script? = null) {
    /** What is read, one section after another: a book's chapters from the core, or a PDF's
     *  pages, each a section of its own. */
    class Script(
        val sentences: (Int) -> List<String>,
        /** The next section with something to read, and the one before. */
        val next: (Int) -> Int?,
        val previous: (Int) -> Int?,
        val language: (Int) -> String,
        /** What the notification calls the section. */
        val title: (Int) -> String?,
    ) {
        companion object {
            fun book(core: YuyueCore, d: BookDetail): Script {
                val id = d.summary.id
                return Script(
                    sentences = { runCatching { core.spokenSentences(id, it.toUInt()) }.getOrDefault(emptyList()) },
                    next = { runCatching { core.nextSection(id, it.toUInt(), true) }.getOrNull()?.toInt() },
                    previous = { runCatching { core.previousSection(id, it.toUInt(), true) }.getOrNull()?.toInt() },
                    language = { d.sections.getOrNull(it)?.lang ?: d.summary.language },
                    title = { s -> d.toc.lastOrNull { it.section.toInt() <= s }?.title ?: d.sections.getOrNull(s)?.title },
                )
            }
        }
    }

    private val script: Script = script ?: Script.book(core, detail)
    /** 分角色: the characters' own voices, where the reader has given any (a book's, not a PDF's). */
    private val roles: BookRoles? = if (script == null) BookRoles(core, detail.summary.id) else null

    enum class State { Stopped, Loading, Playing, Paused }

    /** A sentence of the book. */
    data class Spot(val section: Int, val sentence: Int) {
        val position: Position get() = Position(section.toUInt(), maxOf(0, sentence).toUInt())
    }

    sealed interface Sleep {
        data object Off : Sleep
        /** 本句读完 */
        data object Sentence : Sleep
        /** 本章结束 */
        data object Chapter : Sleep
        /** After some minutes: the moment to stop. */
        data class Until(val at: Long, val minutes: Int) : Sleep
    }

    var state by mutableStateOf(State.Stopped)
        private set
    /** The sentence being read or paused on. */
    var spot by mutableStateOf<Spot?>(null)
        private set
    var failure by mutableStateOf<String?>(null)
    /** 离线默认旁白在播放/暂停期间下好后提供给用户确认切换的候选音色（不自动静默切声）。 */
    var readyOfflineVoice by mutableStateOf<BookVoice?>(null)
        private set
    /** Incremented whenever the active narrator voice changes, so UI refreshes immediately. */
    var voiceVersion by mutableIntStateOf(0)
        private set
    /** The failure is that no voice reads this language, named as people say it (中文): the
     *  system's voice data can be downloaded. */
    var missingVoice by mutableStateOf<String?>(null)
    private var sleepState = mutableStateOf<Sleep>(Sleep.Off)
    var sleep: Sleep
        get() = sleepState.value
        set(v) {
            val old = sleepState.value
            if (v == old) return
            sleepState.value = v
            sleepChanged(old)
        }
    /** 逐句朗读模式：每句读完自动停在原句，高亮保留在刚读完的句子上。 */
    private var stepModeState = mutableStateOf(Prefs.bool(STEP_MODE_KEY, false))
    var stepMode: Boolean
        get() = stepModeState.value
        set(v) {
            if (v == stepModeState.value) return
            stepModeState.value = v
            Prefs.set(STEP_MODE_KEY, v)
            onStepModeChanged?.invoke(v)
            if (v) {
                if (state == State.Playing || state == State.Loading) {
                    pruneStagedForStepMode()
                    render()
                }
            } else {
                preRenderedNext = null
                if (state == State.Playing || state == State.Loading) {
                    render()
                }
            }
        }
    /** True when paused cleanly at the end of a completed sentence (step-by-sentence mode). */
    var pausedAtSentenceEnd by mutableStateOf(false)
        private set
    private var pausedAtMs = 0L
    private var pausedHeardSec = 0.0
    private var lastCompletedDurationMs = 0.0
    private var preRenderedNext: Line? = null
    private var lastPlayedLine: Line? = null

    val controlPlayState: SentencePlayState
        get() = when (state) {
            State.Stopped -> SentencePlayState.STOPPED
            State.Loading -> SentencePlayState.LOADING
            State.Playing -> SentencePlayState.PLAYING
            State.Paused -> if (pausedAtSentenceEnd) SentencePlayState.PAUSED_AT_END else SentencePlayState.PAUSED_MID
        }

    /** Speed, 0.5–3. */
    var rate by mutableStateOf(clampRate(Prefs.float(RATE_KEY, 1f).takeIf { it > 0 } ?: 1f))
        private set

    /** Per-book independent listening volume (defaults to following system media volume). */
    private val initialBookVolume = BookVolumeStore.load(detail.summary.id)
    var followSystemVolume by mutableStateOf(initialBookVolume.followSystem)
        private set
    var bookVolume by mutableStateOf(initialBookVolume.clampedVolume)
        private set
    private var lastNonZeroVolume: Float =
        initialBookVolume.clampedVolume.takeIf { it >= BookVolumeStore.MIN_RESTORE_VOLUME }
            ?: BookVolumeStore.DEFAULT_RESTORE_VOLUME

    private var trackBoost: android.media.audiofx.LoudnessEnhancer? = null
    private var trackBoostSessionId = 0

    private val currentBookVolumeState: BookVolumeStore.State
        get() = BookVolumeStore.State(followSystem = followSystemVolume, volume = bookVolume)

    private fun applyTrackVolume(target: AudioTrack? = track, fadeFactor: Float? = null) {
        val t = target ?: return
        val fade = fadeFactor ?: fadeVolume(sleep, fading, System.currentTimeMillis())
        val resolved = BookVolumeStore.resolvePlaybackGain(state = currentBookVolumeState, fadeFactor = fade)
        runCatching { t.setVolume(resolved.linearVolume) }
        val mb = resolved.boostMillibels
        if (mb > 0) {
            runCatching {
                val session = t.audioSessionId
                if (session != 0) {
                    if (trackBoost == null || trackBoostSessionId != session) {
                        runCatching { trackBoost?.release() }
                        trackBoost = android.media.audiofx.LoudnessEnhancer(session)
                        trackBoostSessionId = session
                    }
                    trackBoost?.setTargetGain(mb)
                    trackBoost?.enabled = true
                }
            }
        } else {
            runCatching {
                trackBoost?.setTargetGain(0)
                trackBoost?.enabled = false
            }
        }
    }

    /** The ink line: the sentence, its length and how much has been read (ms at the current speed), and whether it moves. */
    var onSentence: ((Spot, Double, Double, Boolean) -> Unit)? = null
    /** Fires strictly when a sentence completes playback (never on seek/pause). */
    var onSentenceCompleted: ((Spot) -> Unit)? = null
    /** 听读书: the narrator's recording of the book, read instead of a voice where it has the
     *  sentence; the voice reads the rest. */
    var narrator: NarratorVoice? = null
    /** 有声书: what the map says — sentences to pass, talk not in the book to play or pass. */
    var guide: RecordingGuide? = null
    /** Talk in the recording that isn't in the book, being played now. */
    var extraPlaying by mutableStateOf<uniffi.yuyue_core.ExtraSpan?>(null)
        private set
    /** 片头 passed as listening began, for the capsule to offer for 5 seconds. */
    var skippedHead by mutableStateOf<uniffi.yuyue_core.ExtraSpan?>(null)
        private set
    private var wantHead = false
    /** Where the timer was set: offered next time the book opens (回到昨晚). */
    var sleepFrom: Spot? = null
        private set
    /** The timer's last 20 seconds: the voice fades; a key or a shake gives 10 minutes more. */
    var fading by mutableStateOf(false)
        private set
    private var fadeJob: Job? = null
    private var shake: ShakeWatch? = null
    var onStop: (() -> Unit)? = null
    var onSleep: ((Spot) -> Unit)? = null
    var onStepModeChanged: ((Boolean) -> Unit)? = null
    /** Fires when Smart Rewind rewinds playback after a long pause in continuous mode. */
    var onSmartRewind: ((Spot) -> Unit)? = null

    private val scope: CoroutineScope = MainScope()
    private val main = Handler(Looper.getMainLooper())
    private var generation = 0
    private var renderToken = 0
    private class Line(
        val spot: Spot,
        val speech: Speech,
        val extra: uniffi.yuyue_core.ExtraSpan? = null,
        val spokenFrames: Int = speech.samples.size,
        var canReplay: Boolean = true,
    ) {
        var startFrame = 0L
        var endFrame = 0L
    }
    /** Sentences handed to the track, in order; the first is the one playing. */
    private val queued = ArrayDeque<Line>()
    /** Sentences rendered ahead in memory, waiting to be handed to the track. */
    private val staged = ArrayDeque<Line>()
    private var nextToRender: Spot? = null
    private var renderingSpot: Spot? = null
    private var rendering: Job? = null
    private var writer: Thread? = null
    private var track: AudioTrack? = null
    private var trackRate = 0
    /** Frames handed to the track so far (in its own rate). */
    private var scheduled = 0L
    /** Frames actually written to [track] by [writer]. */
    @Volatile private var writtenFrames = 0L
    /** True once a drain (`AudioTrack.stop`) has been queued for [track]; no further sentences go on it. */
    private var trackDraining = false
    /** Consecutive automatic AudioTrack recoveries on the current sentence. */
    private var trackRecoveries = 0
    private var watchLine: Line? = null
    private var watchLineStartMs = 0L
    private var watchLineStartFrame = 0L
    private var watchLastHead = -1L
    private var watchLastHeadAtMs = 0L
    private var lastReportSpot: Spot? = null
    private var lastReportElapsedMs = 0.0
    private var lastReportAtMs = 0L
    private var lastReportPlaying = false

    private sealed interface TrackChunk {
        val gen: Int
        data class Audio(override val gen: Int, val speech: Speech) : TrackChunk
        data class Drain(override val gen: Int) : TrackChunk
    }

    private enum class BufferMode { Standard, OfflineSystem, Neural }

    private var pending = java.util.concurrent.LinkedBlockingQueue<TrackChunk>()
    private var texts = mutableMapOf<Int, List<String>>()
    private val sectionCharPrefixes = mutableMapOf<Int, IntArray>()
    private val voices = mutableMapOf<String, BookVoice?>()
    private var fetching: Triple<Int, Int, Job>? = null
    /** Sliding prefetch window for paid cloud voices: keeps only the next few sentences warm. */
    private val cloudPrefetchWindow = 4
    private var focus: AudioFocusRequest? = null
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    // MARK: Controls

    /** Where the first sentence starts when it isn't its own start (搜索 found a word in it). */
    private var startWord: Pair<Spot, Double>? = null
    /** Shown when critical device heat throttles background pre-synthesis (never auto-switches voice). */
    var thermalNotice by mutableStateOf<String?>(null)
    /** Remember where playback failed so 重试 / 换成离线声音 / 换成系统声音 resumes from the same sentence. */
    private var failedSpot: Spot? = null
    /** Remember which voice failed so offline fallback never loops back to the same voice. */
    private var failedVoiceId: String? = null
    /** Remember which character role failed (if any) so explicit recovery buttons update that role. */
    private var failedRoleName: String? = null
    private var chapterLayer: Pair<Int, uniffi.yuyue_core.DramaLayer>? = null
    private var chapterLiveAllMade: Pair<Int, Boolean>? = null
    private var lastRenderedSection: Int? = null
    private var lastBufferMode = BufferMode.Standard
    private var ttsTrackedForSession = false

    /** Starts reading at `position`, or at the first sentence after it with something to read.
     *  `word`: in the narrator's voice, the first sentence starts at this moment of the
     *  recording (a word found by 搜索), not at its own start. */
    fun play(from: Position, word: Double? = null) {
        failure = null
        failedSpot = null
        failedVoiceId = null
        failedRoleName = null
        missingVoice = null
        thermalNotice = null
        trackRecoveries = 0
        pausedForFocus = false
        pausedAtSentenceEnd = false
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        (sleep as? Sleep.Until)?.let { if (System.currentTimeMillis() >= it.at) sleep = Sleep.Off }
        val cachedCurrent = queued.firstOrNull { it.extra == null && it.canReplay } ?: lastPlayedLine
        val nextCandidate = preRenderedNext?.takeIf { it.canReplay }
            ?: staged.firstOrNull { it.extra == null && it.canReplay }
            ?: queued.drop(1).firstOrNull { it.extra == null && it.canReplay }
        val start = first(Spot(from.section.toInt(), from.sentence.toInt()))
        if (start == null) {
            val hasAnySpeakable = first(Spot(detail.start.toInt(), 0)) != null
            stop()
            failure = if (hasAnySpeakable) {
                t("当前位置之后没有可朗读的正文内容")
            } else {
                t("这本书没有可朗读的正文内容")
            }
            return
        }

        // Keep an already-running synthesis for `start` alive when pressing Next mid-synthesis.
        if (word == null && rendering != null && renderingSpot == start &&
            nextCandidate?.spot != start && cachedCurrent?.spot != start
        ) {
            stopAudioOnly()
            lastPlayedLine = cachedCurrent
            startWord = null
            spot = start
            nextToRender = start
            state = State.Loading
            Session.claim(this)
            onSentence?.invoke(start, 0.0, 0.0, false)
            return
        }

        val cardsChanged = reset()
        val cachedNext = nextCandidate.takeUnless { cardsChanged }
        lastPlayedLine = cachedCurrent.takeUnless { cardsChanged }
        startWord = word?.let { Spot(from.section.toInt(), from.sentence.toInt()) to it }
        spot = start
        nextToRender = start
        state = State.Loading
        // speak immediately with SystemVoice while preparing the better voices in the background.
        val langTag = lang(start.section)
        val chosenId = savedVoiceId(langTag)
        if (CardVoice.speaksLanguage(langTag)) {
            runCatching { app.yuyue.YuyueApp.instance.library }.getOrNull()?.let { lib ->
                if (chosenId.isEmpty() && !KokoroModel.installed(lib.dataDir) && !KokoroModel.deviceUnsupported) {
                    KokoroModel.onFirstListen(context, core, lib.dataDir)
                }
                if ((chosenId.startsWith("cloned.") || chosenId.startsWith("card.")) &&
                    !LiveVoiceModel.canRun(lib.dataDir) &&
                    !LiveVoiceModel.deviceUnsupported
                ) {
                    LiveVoiceModel.onFirstListen(context, core, lib.dataDir)
                }
            }
        }
        Session.claim(this)
        if (word == null && cachedNext != null && cachedNext.spot == start) {
            nextToRender = after(start)
            schedule(cachedNext)
        } else if (word == null && !cardsChanged && cachedCurrent != null && cachedCurrent.spot == start) {
            nextToRender = after(start)
            schedule(cachedCurrent)
            if (cachedNext != null && cachedNext.spot == nextToRender) {
                nextToRender = after(cachedNext.spot)
                schedule(cachedNext)
            }
        } else {
            // Immediately move highlight, live subtitle, and page follow (< 16ms) while synthesizing.
            onSentence?.invoke(start, 0.0, 0.0, false)
        }
        render()
    }

    /** Moves the paused cursor to `from` without starting playback, notifying the reader immediately. */
    private fun seekPaused(from: Position) {
        failure = null
        failedSpot = null
        failedVoiceId = null
        failedRoleName = null
        missingVoice = null
        thermalNotice = null
        pausedAtSentenceEnd = false
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        reset()
        startWord = null
        val start = first(Spot(from.section.toInt(), from.sentence.toInt()))
        if (start == null) {
            val hasAnySpeakable = first(Spot(detail.start.toInt(), 0)) != null
            stop()
            failure = if (hasAnySpeakable) {
                t("当前位置之后没有可朗读的正文内容")
            } else {
                t("这本书没有可朗读的正文内容")
            }
            return
        }
        spot = start
        nextToRender = start
        state = State.Paused
        report()
        Session.update()
    }

    fun pause() = pauseInternal(keepFocus = false)

    private fun pauseInternal(keepFocus: Boolean) {
        if (state != State.Playing && state != State.Loading) return
        // stop pre-synthesizing ahead immediately on pause.
        renderToken++
        cancelFetchAhead()
        rendering?.cancel()
        rendering = null
        main.removeCallbacks(watch)
        pausedHeardSec = currentHeardSeconds()
        pausedAtMs = SystemClock.elapsedRealtime()
        runCatching { track?.pause() }
        pausedAtSentenceEnd = false
        state = State.Paused
        if (!keepFocus) {
            pausedForFocus = false
            releaseFocus()
        }
        stopFade(restoreVolume = true)
        (sleep as? Sleep.Until)?.let { if (System.currentTimeMillis() >= it.at) sleep = Sleep.Off }
        report()
        Session.update()
    }

    fun resume() {
        if (state != State.Paused) return
        pausedForFocus = false
        val lastPauseMs = pausedAtMs
        val heardSec = pausedHeardSec
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        (sleep as? Sleep.Until)?.let { if (System.currentTimeMillis() >= it.at) sleep = Sleep.Off }
        if (pausedAtSentenceEnd) {
            spot?.let { play(it.position) }
            return
        }
        // Smart Rewind: after pausing ≥ 90s in continuous mode, gently reconnect with the narrative.
        // Disabled in step-by-sentence mode (Core Layer 0 rule).
        val current = spot
        if (lastPauseMs > 0L && current != null) {
            val pausedSec = (SystemClock.elapsedRealtime() - lastPauseMs) / 1000.0
            val smartRewindEnabled = Prefs.bool(SMART_REWIND_KEY, true)
            when (smartRewindTarget(stepMode = stepMode, enabled = smartRewindEnabled, pausedSeconds = pausedSec, heardSeconds = heardSec)) {
                SmartRewindTarget.ReplayCurrent -> {
                    onSmartRewind?.invoke(current)
                    play(current.position)
                    return
                }
                SmartRewindTarget.PreviousSentence -> {
                    val target = before(current) ?: current
                    onSmartRewind?.invoke(target)
                    play(target.position)
                    return
                }
                SmartRewindTarget.None -> Unit
            }
        }
        val wasEmpty = queued.isEmpty()
        if (wasEmpty) feedTrack()
        if (queued.isEmpty()) {
            state = State.Loading
            if (Session.current !== this) Session.claim(this) else {
                Session.update()
                startService()
            }
            return render()
        }
        if (trackDraining) {
            if (!acquireFocusOrPause()) return
            rebuildTrackFromQueued()
            if (Session.current !== this) Session.claim(this) else startService()
            render()
            return
        }
        if (!acquireFocusOrPause()) return
        if (!fading) applyTrackVolume(fadeFactor = 1f)
        runCatching { track?.play() }
        if (wasEmpty) {
            began()
            if (Session.current !== this) Session.claim(this) else startService()
        } else {
            state = State.Playing
            resetWatchBaseline(queued.firstOrNull())
            report()
            if (Session.current !== this) Session.claim(this) else {
                Session.update()
                startService()
            }
            main.removeCallbacks(watch)
            main.postDelayed(watch, 40)
        }
        render()
    }

    fun toggle() = handleControl(StepControlInput.PLAY_PAUSE)

    /** Replays the current sentence from its beginning immediately. */
    fun replayCurrentFromStart() {
        spot?.let { play(it.position) }
    }

    /** Ends playback of the current sentence immediately and rests at `pausedAtSentenceEnd`. */
    fun finishCurrentSentence() {
        if (playbackControlAction(controlPlayState, stepMode, StepControlInput.FINISH_CURRENT, false) != StepControlAction.FINISH_CURRENT) {
            return
        }
        val cur = spot ?: return
        val first = queued.firstOrNull()?.takeIf { it.extra == null }
        val durMs = if (first != null && first.speech.rate > 0) {
            first.spokenFrames * (1000.0 / first.speech.rate / maxOf(0.5f, rate))
        } else {
            maxOf(1.0, lastCompletedDurationMs)
        }
        pauseAtEnd(cur, durMs)
    }

    /** Dispatches a logical playback control input using the shared Core Layer 0 rules. */
    fun handleControl(input: StepControlInput) {
        if (fading) {
            extendSleep()
            return
        }
        when (playbackControlAction(controlPlayState, stepMode, input, false)) {
            StepControlAction.NO_OP, StepControlAction.START_FROM_SCREEN, StepControlAction.MARK_HEARD -> Unit
            StepControlAction.PAUSE_MID -> pause()
            StepControlAction.RESUME_MID -> resume()
            StepControlAction.REPLAY_CURRENT -> replayCurrentFromStart()
            StepControlAction.FINISH_CURRENT -> finishCurrentSentence()
            StepControlAction.NEXT_AND_PLAY -> skip(forward = true, forcePlay = true)
            StepControlAction.NEXT_STAY_PAUSED -> skip(forward = true, forcePlay = false)
            StepControlAction.PREVIOUS_AND_PLAY -> skip(forward = false, forcePlay = true)
            StepControlAction.PREVIOUS_STAY_PAUSED -> skip(forward = false, forcePlay = false)
        }
    }

    fun stop() {
        val was = state
        thermalNotice = null
        readyOfflineVoice = null
        lastPlayedLine = null
        voices.clear()
        voiceVersion++
        ttsTrackedForSession = false
        pausedForFocus = false
        pausedAtSentenceEnd = false
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        lastCompletedDurationMs = 0.0
        stopFade(restoreVolume = false)
        reset()
        state = State.Stopped
        spot = null
        releaseFocus()
        Session.release(this)
        if (was != State.Stopped) onStop?.invoke()
    }

    /** 跳过: past the recording's own talk being played, on to the next sentence. */
    fun skipExtra() {
        val l = queued.firstOrNull() ?: return
        val e = l.extra ?: return
        val next = (if (e.place == uniffi.yuyue_core.ExtraPlace.HEAD) l.spot else after(l.spot)) ?: return stop()
        if (state == State.Paused) seekPaused(next.position) else play(next.position)
    }

    /** 点这里听: the 片头 just passed, then on from the first sentence. */
    fun playHead() {
        val s = spot ?: nextToRender ?: return
        if (skippedHead == null) return
        skippedHead = null
        wantHead = true
        play(s.position)
    }

    fun dismissHead() { skippedHead = null }

    /** Moves on, or back, by one sentence. In step mode, always jumps and plays immediately. */
    fun skip(forward: Boolean, forcePlay: Boolean? = null) {
        val s = spot ?: return
        var target = (if (forward) after(s) else before(s)) ?: return
        // Past the sentences the recording doesn't read, or going back would land here again.
        val g = guide
        if (narrator != null && g != null) {
            while (g.skips(target.section, target.sentence)) target = (if (forward) after(target) else before(target)) ?: break
        }
        val shouldPlay = forcePlay ?: (stepMode || state != State.Paused)
        if (shouldPlay) play(target.position) else seekPaused(target.position)
    }

    fun changeRate(r: Float) {
        val clamped = clampRate(r)
        rate = clamped
        Prefs.set(RATE_KEY, clamped)
        track?.let { applyPlaybackSpeed(it, clamped) }
        resetWatchBaseline(queued.firstOrNull())
        report()
        render()
    }

    /** Switch whether this book follows the system media volume (`true`) or uses its own level. */
    fun changeFollowSystemVolume(follow: Boolean) {
        if (followSystemVolume == follow) return
        followSystemVolume = follow
        BookVolumeStore.save(detail.summary.id, currentBookVolumeState)
        applyTrackVolume()
    }

    /** Set this book's independent volume (`0..1`), automatically turning off「跟随系统」. */
    fun changeBookVolume(v: Float) {
        val clamped = BookVolumeStore.clamp(v)
        followSystemVolume = false
        bookVolume = clamped
        if (clamped >= BookVolumeStore.MIN_RESTORE_VOLUME) lastNonZeroVolume = clamped
        BookVolumeStore.save(detail.summary.id, currentBookVolumeState)
        applyTrackVolume()
    }

    /** Tap the speaker glyph: mute this book or restore its last audible level. */
    fun toggleMute() {
        val (next, remembered) = BookVolumeStore.toggleMute(currentBookVolumeState, lastNonZeroVolume)
        followSystemVolume = next.followSystem
        bookVolume = next.clampedVolume
        lastNonZeroVolume = remembered
        BookVolumeStore.save(detail.summary.id, currentBookVolumeState)
        applyTrackVolume()
    }

    private fun applyPlaybackSpeed(t: AudioTrack, speed: Float) {
        val params = PlaybackParams()
            .setSpeed(speed)
            .setPitch(1f)
            .setAudioFallbackMode(PlaybackParams.AUDIO_FALLBACK_MODE_DEFAULT)
        runCatching { t.playbackParams = params }
    }

    /** Reads `language` with another voice from now on, starting the sentence again in it. */
    fun choose(voice: BookVoice, language: String) {
        saveVoicePreference(language, voice.id, notify = false)
        readyOfflineVoice = null
        invalidateRenderedSpeech()
        val cacheKey = canonicalLanguage(language).ifEmpty { language }
        voices[cacheKey] = voice
        voices[language] = voice
        voiceVersion++
        ttsTrackedForSession = false
        runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
        chapterLayer = null
        restartHere()
    }

    /** 用户暂不切换，收起就绪提示并继续使用当前声音。 */
    fun dismissReadyOfflineVoice() {
        readyOfflineVoice = null
    }

    /** Returns an installed on-device offline voice pack (Kokoro / LiveVoice) distinct from the failed voice, if any. */
    fun offlineFallbackVoice(langTag: String = language): BookVoice? {
        val candidate = Voices.defaultNarrator(langTag) ?: return null
        return if (shouldOfferOfflineFallback(candidate.id, failedVoiceId)) candidate else null
    }

    /** Switches to the downloaded on-device offline voice pack only on explicit user action (never silently). */
    fun useOfflineVoice() {
        val langTag = language
        val resumeAt = failedSpot ?: spot
        val targetRole = failedRoleName
        val offline = offlineFallbackVoice(langTag)
        if (offline == null) {
            useSystemVoice()
            return
        }
        failure = null
        failedVoiceId = null
        failedRoleName = null
        missingVoice = null
        if (targetRole != null) {
            val prev = roles?.role(targetRole)
            val updated = prev?.copy(voice = offline.id)
                ?: uniffi.yuyue_core.RoleVoice(voice = offline.id, rate = 1.0, pitch = 0.0, right = false)
            runCatching { core.setBookRole(detail.summary.id, targetRole, updated) }
            roles?.reload()
        } else {
            saveVoicePreference(langTag, offline.id, notify = false)
            val cacheKey = canonicalLanguage(langTag).ifEmpty { langTag }
            voices[cacheKey] = offline
            voices[langTag] = offline
        }
        voiceVersion++
        ttsTrackedForSession = false
        runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
        chapterLayer = null
        chapterLiveAllMade = null
        invalidateRenderedSpeech()
        if (resumeAt != null) play(resumeAt.position) else restartHere()
    }

    /** Switches to a local system voice only on explicit user action (never silently). */
    fun useSystemVoice() {
        val langTag = language
        val resumeAt = failedSpot ?: spot
        val targetRole = failedRoleName
        failure = null
        failedVoiceId = null
        failedRoleName = null
        missingVoice = null
        scope.launch {
            SystemVoice.Engine.init(context)
            val sys = try {
                Voices.systemBest(langTag)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                failedSpot = resumeAt
                failedRoleName = targetRole
                failure = playbackErrorMessage(e)
                return@launch
            }
            if (sys == null) {
                val name = java.util.Locale.forLanguageTag(langTag).getDisplayLanguage(java.util.Locale.getDefault()).ifEmpty { langTag }
                failedSpot = resumeAt
                failedRoleName = targetRole
                missingVoice = name
                failure = missingVoiceGuidance(langTag, name)
                return@launch
            }
            if (targetRole != null) {
                val prev = roles?.role(targetRole)
                val updated = prev?.copy(voice = sys.id)
                    ?: uniffi.yuyue_core.RoleVoice(voice = sys.id, rate = 1.0, pitch = 0.0, right = false)
                runCatching { core.setBookRole(detail.summary.id, targetRole, updated) }
                roles?.reload()
            } else {
                saveVoicePreference(langTag, sys.id, notify = false)
                val cacheKey = canonicalLanguage(langTag).ifEmpty { langTag }
                voices[cacheKey] = sys
                voices[langTag] = sys
            }
            voiceVersion++
            ttsTrackedForSession = false
            runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
            chapterLayer = null
            chapterLiveAllMade = null
            invalidateRenderedSpeech()
            if (resumeAt != null) play(resumeAt.position) else restartHere()
        }
    }

    private fun missingVoiceGuidance(langTag: String, displayName: String): String =
        if (CardVoice.speaksLanguage(langTag) && !KokoroModel.deviceUnsupported) {
            t("系统文字转语音暂无%@声音。可以去系统设置切换或下载语音引擎；联网后也可以在「我的 › 朗读」下载语阅离线语音，断网直接听。", displayName)
        } else {
            t("系统文字转语音暂无%@声音，可以去系统「文字转语音」设置切换或下载语音引擎。", displayName)
        }

    /** Retries playback from the sentence where the last error occurred. */
    fun retry() {
        val resumeAt = failedSpot ?: spot
        failure = null
        failedVoiceId = null
        failedRoleName = null
        missingVoice = null
        if (resumeAt != null) play(resumeAt.position)
    }

    suspend fun currentVoice(language: String): BookVoice? = voice(language)

    /** The sentence being read or paused on, for the 播放条 and the notification. */
    val line: String? get() = spot?.let { sentences(it.section).getOrNull(it.sentence) }

    /** Sentences in the section being read, for the 播放条's `第 4 / 24 句`. */
    val sentenceCount: Int get() = spot?.let { sentences(it.section).size } ?: 0

    val sectionProgress: Double get() = spot?.let { s -> sentences(s.section).size.takeIf { it > 0 }?.let { (s.sentence + 1.0) / it } } ?: 0.0

    /** Estimated total duration (seconds) of the current section at the current playback rate. */
    val sectionDurationSeconds: Double
        get() {
            val s = spot ?: return 0.0
            val totalChars = sectionCharPrefix(s.section).lastOrNull() ?: 0
            val sectionUnits = detail.sections.getOrNull(s.section)?.units?.toDouble() ?: 0.0
            val effectiveUnits = if (sectionUnits > 0.0) sectionUnits else totalChars.toDouble()
            if (effectiveUnits <= 0.0) return 0.0
            return (effectiveUnits / 5.0) / maxOf(0.5, rate.toDouble())
        }

    /** Estimated elapsed seconds within the current section (adjusted by playback rate) for the playback bar clock. */
    fun sectionElapsedSeconds(withinSentenceSec: Double = 0.0): Double {
        val s = spot ?: return 0.0
        val prefix = sectionCharPrefix(s.section)
        val totalChars = prefix.lastOrNull() ?: 0
        val idx = s.sentence.coerceIn(0, (prefix.size - 1).coerceAtLeast(0))
        val beforeChars = prefix.getOrElse(idx) { 0 }
        val nextChars = prefix.getOrElse((idx + 1).coerceAtMost(prefix.size - 1)) { beforeChars }
        val lineChars = (nextChars - beforeChars).coerceAtLeast(1)
        val totalSec = sectionDurationSeconds
        if (totalSec <= 0.0 || totalChars <= 0) return maxOf(0.0, withinSentenceSec)
        val baseSec = totalSec * (beforeChars.toDouble() / totalChars.toDouble())
        val lineSpanSec = totalSec * (lineChars.toDouble() / totalChars.toDouble())
        return (baseSec + withinSentenceSec.coerceIn(0.0, maxOf(1.0, lineSpanSec))).coerceIn(0.0, totalSec)
    }

    private fun sectionCharPrefix(section: Int): IntArray = sectionCharPrefixes.getOrPut(section) {
        val list = sentences(section)
        val arr = IntArray(list.size + 1)
        var acc = 0
        for (i in list.indices) {
            acc += list[i].length
            arr[i + 1] = acc
        }
        arr
    }

    val language: String get() = (spot ?: failedSpot)?.let { lang(it.section) } ?: detail.summary.language

    fun textsChanged() {
        texts.clear()
        sectionCharPrefixes.clear()
        invalidateRenderedSpeech()
        render()
    }

    /** Stops reading and lets go of the notification. The player can't be used afterwards. */
    fun close() {
        stop()
        Session.release(this)
        scope.cancel()
        runCatching { track?.release() }
        track = null
    }

    // MARK: The queue

    private fun cancelFetchAhead() {
        fetching?.third?.cancel()
        fetching = null
    }

    private fun stopAudioOnly() {
        generation++
        extraPlaying = null
        writer?.interrupt()
        writer = null
        pending = java.util.concurrent.LinkedBlockingQueue()
        queued.clear()
        staged.clear()
        preRenderedNext = null
        trackRecoveries = 0
        clearTrack()
        main.removeCallbacks(watch)
    }

    private fun reset(): Boolean {
        cancelFetchAhead()
        generation++
        renderToken++
        extraPlaying = null
        rendering?.cancel()
        rendering = null
        renderingSpot = null
        writer?.interrupt()
        writer = null
        pending = java.util.concurrent.LinkedBlockingQueue()
        queued.clear()
        staged.clear()
        preRenderedNext = null
        nextToRender = null
        chapterLayer = null
        chapterLiveAllMade = null
        lastRenderedSection = null
        lastBufferMode = BufferMode.Standard
        trackRecoveries = 0
        val cardsChanged = runCatching {
            app.yuyue.YuyueApp.instance.library.recordingFetch.applyPendingCards(detail.summary.id)
        }.getOrDefault(false)
        if (cardsChanged) roles?.reload()
        clearTrack()
        main.removeCallbacks(watch)
        return cardsChanged
    }

    private fun clearTrack() {
        writer?.interrupt()
        writer = null
        pending = java.util.concurrent.LinkedBlockingQueue()
        runCatching { trackBoost?.release() }
        trackBoost = null
        trackBoostSessionId = 0
        track?.let {
            runCatching { it.pause(); it.flush() }
            runCatching { it.release() }
        }
        track = null
        trackRate = 0
        scheduled = 0L
        writtenFrames = 0L
        trackDraining = false
        watchLine = null
        watchLineStartMs = 0L
        watchLineStartFrame = 0L
        watchLastHead = -1L
        watchLastHeadAtMs = 0L
        lastReportSpot = null
        lastReportElapsedMs = 0.0
        lastReportAtMs = 0L
        lastReportPlaying = false
    }

    /** Drops pre-rendered sentences not yet handed to AudioTrack and cancels in-flight synthesis,
     *  without interrupting the sentence currently playing. */
    private fun dropStaged() {
        cancelFetchAhead()
        renderToken++
        rendering?.cancel()
        rendering = null
        renderingSpot = null
        staged.clear()
        preRenderedNext = null
        val last = queued.lastOrNull()
        nextToRender = if (last != null) {
            if (last.extra?.place == uniffi.yuyue_core.ExtraPlace.HEAD) last.spot else after(last.spot)
        } else {
            spot
        }
    }

    private fun pruneStagedForStepMode() {
        val last = queued.lastOrNull()
        val immediateNext = if (last != null) {
            if (last.extra?.place == uniffi.yuyue_core.ExtraPlace.HEAD) last.spot else after(last.spot)
        } else {
            spot
        }
        val keep = if (immediateNext != null) staged.firstOrNull { it.extra == null && it.spot == immediateNext } else null
        if (immediateNext != null && keep != null) {
            cancelFetchAhead()
            renderToken++
            rendering?.cancel()
            rendering = null
            renderingSpot = null
            staged.clear()
            staged.addLast(keep)
            preRenderedNext = keep
            nextToRender = after(immediateNext)
        } else if (rendering != null && renderingSpot == immediateNext) {
            cancelFetchAhead()
            staged.clear()
        } else {
            dropStaged()
        }
    }

    /** Committed audio may finish, but replay must use the new voice, roles and text. */
    private fun invalidateRenderedSpeech() {
        queued.forEach { it.canReplay = false }
        lastPlayedLine = null
        dropStaged()
    }

    private fun currentThermalStatus(): Int {
        if (android.os.Build.VERSION.SDK_INT < 29) return 0
        val pm = context.getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager ?: return 0
        return runCatching { pm.currentThermalStatus }.getOrDefault(0)
    }

    private fun queuedAheadSeconds(): Double {
        val r = maxOf(0.5f, rate).toDouble()
        val stagedSecs = staged.sumOf { it.speech.seconds / r }
        if (queued.isEmpty()) return stagedSecs
        val t = track
        val queuedSecs = if (t != null && trackRate > 0) {
            val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0L)
            ((scheduled - head).coerceAtLeast(0L)).toDouble() / trackRate / r
        } else {
            queued.sumOf { it.speech.seconds / r }
        }
        return queuedSecs + stagedSecs
    }

    private fun shouldKeepRendering(token: Int): Boolean {
        if (renderToken != token || state == State.Paused || state == State.Stopped) return false
        val buffered = queued.size + staged.size
        if (stepMode) return buffered < 2
        if (buffered <= AHEAD) return true
        return when (lastBufferMode) {
            BufferMode.Standard -> false
            BufferMode.OfflineSystem ->
                buffered < OFFLINE_SYSTEM_AHEAD_MAX &&
                    queuedAheadSeconds() < minOf(10.0, targetAheadSeconds(currentThermalStatus()))
            BufferMode.Neural ->
                buffered < NEURAL_AHEAD_MAX &&
                    queuedAheadSeconds() < targetAheadSeconds(currentThermalStatus())
        }
    }

    private fun bufferModeForVoice(voice: BookVoice): BufferMode = when (voice) {
        is KokoroVoice, is CardVoice -> BufferMode.Neural
        is SystemVoice -> if (voice.isOffline) BufferMode.OfflineSystem else BufferMode.Standard
        is TunedVoice -> bufferModeForVoice(voice.base)
        else -> BufferMode.Standard
    }

    /** Renders sentences until enough are queued. */
    private fun render() {
        if (rendering != null || state == State.Paused || state == State.Stopped) return
        val token = renderToken
        rendering = scope.launch {
            try {
            while (shouldKeepRendering(token)) {
                val s = nextToRender ?: break
                if (queued.isNotEmpty() && narrator == null && lastBufferMode == BufferMode.Neural) {
                    kotlinx.coroutines.delay(120)
                    if (!shouldKeepRendering(token) || nextToRender != s) break
                }
                renderingSpot = s
                try {
                val lib = runCatching { app.yuyue.YuyueApp.instance.library }.getOrNull()
                if (lastRenderedSection != s.section) {
                    val enteringNextChapter = lastRenderedSection != null
                    lastRenderedSection = s.section
                    if (lib?.recordingFetch?.applyPendingCards(detail.summary.id) == true) {
                        roles?.reload()
                    }
                    if (enteringNextChapter) {
                        if (lib != null && lib.dramaSynth.isDramaActive(detail.summary.id)) {
                            lib.recordingFetch.want(detail.summary.id, s.section.toUInt())
                        }
                    }
                }
                val gd = guide
                val n0 = narrator
                if (n0 != null && gd != null) {
                    // Not in the recording, and not to be read by the voice: on to the next.
                    if (gd.skips(s.section, s.sentence)) {
                        nextToRender = after(s)
                        continue
                    }
                    // 片头: played when it isn't skipped (or asked for), else offered on the capsule.
                    val head = gd.head
                    if (head != null && gd.isFirst(s.section, s.sentence) && queued.isEmpty() && staged.isEmpty()) {
                        if (wantHead || !gd.settings.headTail) {
                            wantHead = false
                            val clip = kotlinx.coroutines.withContext(Dispatchers.IO) { n0.range(head.t0, head.t1) }
                            if (renderToken != token) return@launch
                            if (clip != null) schedule(Line(s, clip, extra = head))
                        } else skippedHead = head
                    }
                }
                // 听读书: the narrator's own voice where the recording has the sentence.
                narrator?.takeIf { it.has(s.section, s.sentence) }?.let { n ->
                    lastBufferMode = BufferMode.Standard
                    val word = startWord?.takeIf { it.first == s }?.second
                    startWord = null
                    val speech = kotlinx.coroutines.withContext(Dispatchers.IO) { n.speech(s.section, s.sentence, word) }
                    if (renderToken != token) return@launch
                    if (speech != null) {
                        nextToRender = after(s)
                        schedule(Line(s, speech))
                        // The recording's own talk after it, when it's played.
                        gd?.extraAfter(s.section, s.sentence)?.let { e ->
                            val clip = kotlinx.coroutines.withContext(Dispatchers.IO) { n.range(e.t0, e.t1) }
                            if (renderToken != token) return@launch
                            if (clip != null) schedule(Line(s, clip, extra = e))
                        }
                        continue
                    }
                }
                val language = lang(s.section)
                val thermal = currentThermalStatus()
                if (thermal >= THERMAL_CRITICAL) {
                    if (thermalNotice == null) thermalNotice = t("设备温度较高，已放慢后台预合成；可稍作暂停或切换其他声音")
                } else if (thermalNotice != null) {
                    thermalNotice = null
                }
                // 听成一部剧: whole-chapter Studio vs Live layer switching with instant Live synthesis.
                if (lib != null && lib.dramaSynth.isDramaActive(detail.summary.id)) {
                    val synth = lib.dramaSynth
                    val layer = chapterLayer?.takeIf { it.first == s.section }?.second ?: run {
                        val l = runCatching { core.dramaSectionLayer(detail.summary.id, s.section.toUInt(), DramaSynth.STUDIO_ENGINE) }
                            .getOrDefault(uniffi.yuyue_core.DramaLayer.LIVE)
                        chapterLayer = s.section to l
                        l
                    }
                    val chosenNarrator = savedVoiceId(language).ifEmpty { null }
                    val usesLiveModel = layer == uniffi.yuyue_core.DramaLayer.LIVE && LiveVoiceModel.canRun(lib.dataDir)
                    lastBufferMode = if (layer == uniffi.yuyue_core.DramaLayer.LIVE &&
                        (usesLiveModel || chosenNarrator?.startsWith("kokoro.") == true)
                    ) BufferMode.Neural else BufferMode.Standard
                    val played: Speech? = try {
                        when (layer) {
                            uniffi.yuyue_core.DramaLayer.STUDIO -> {
                                val studio = kotlinx.coroutines.withContext(Dispatchers.IO) { synth.sentence(detail.summary.id, s.section, s.sentence) }
                                if (studio == null && text(s).any { it.isLetterOrDigit() }) {
                                    throw SpeechFailure(t("声剧这一句预制音频缺失，请重试或切换其他声音"))
                                }
                                studio
                            }
                            uniffi.yuyue_core.DramaLayer.LIVE -> {
                                synth.liveSentence(detail.summary.id, s.section, s.sentence, language, chosenNarrator)
                            }
                        }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        if (renderToken != token) return@launch
                        failed(playbackErrorMessage(e), voiceId = chosenNarrator)
                        return@launch
                    }
                    if (renderToken != token) return@launch
                    if (played != null) {
                        if (!ttsTrackedForSession) {
                            ttsTrackedForSession = true
                            val engine = if (usesLiveModel) "other" else app.yuyue.analytics.AirTraffic.ttsEngineForVoiceId(chosenNarrator)
                            app.yuyue.analytics.AirTraffic.trackTtsStarted(engine, "reader")
                        }
                        nextToRender = after(s)
                        schedule(Line(s, played))
                        continue
                    } else if (!text(s).any { it.isLetterOrDigit() }) {
                        nextToRender = after(s)
                        continue
                    }
                }
                val segPlan = try {
                    roles?.segmentPlan(s.section, s.sentence, language) { resolveVoiceForPlayback(language) }
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    if (renderToken != token) return@launch
                    failed(playbackErrorMessage(e))
                    return@launch
                }
                if (segPlan != null) {
                    lastBufferMode = when {
                        segPlan.any { bufferModeForVoice(it.voice) == BufferMode.Neural } -> BufferMode.Neural
                        segPlan.any { bufferModeForVoice(it.voice) == BufferMode.OfflineSystem } -> BufferMode.OfflineSystem
                        else -> BufferMode.Standard
                    }
                    val speech = try {
                        roles?.renderSegments(segPlan, language)
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        if (renderToken != token) return@launch
                        val segErr = e as? BookRoles.SegmentFailure
                        val root = segErr?.cause ?: e
                        val failedId = segErr?.voiceId ?: segPlan.firstOrNull()?.voice?.let(BookRoles::baseVoiceId)
                        val failedRole = segErr?.role
                        val baseMsg = playbackErrorMessage(root)
                        val msg = if (!failedRole.isNullOrBlank()) t("角色「%@」：%@", failedRole, baseMsg) else baseMsg
                        failed(msg, voiceId = failedId, roleName = failedRole)
                        return@launch
                    }
                    if (renderToken != token) return@launch
                    nextToRender = after(s)
                    if (speech != null) {
                        if (!ttsTrackedForSession) {
                            ttsTrackedForSession = true
                            app.yuyue.analytics.AirTraffic.trackTtsStarted(
                                app.yuyue.analytics.AirTraffic.ttsEngineForVoice(segPlan.firstOrNull()?.voice),
                                "reader",
                            )
                        }
                        schedule(Line(s, speech.trimmingExcessTrailingSilence()))
                    }
                    continue
                }
                val voice = try {
                    resolveVoiceForPlayback(language)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    if (renderToken != token) return@launch
                    failed((e as? SpeechFailure)?.message ?: (e as? CloudVoice.Failure)?.message ?: t("之前选择的声音当前不可用，请重新选择声音"))
                    return@launch
                }
                if (voice == null) {
                    val name = java.util.Locale.forLanguageTag(language).getDisplayLanguage(java.util.Locale.getDefault()).ifEmpty { language }
                    failed(missingVoiceGuidance(language, name))
                    missingVoice = name
                    return@launch
                }
                lastBufferMode = bufferModeForVoice(voice)
                if (!stepMode && voice is CloudVoice && roles?.any != true) fetchAhead(voice, s, language)
                val speech = try {
                    voice.render(text(s), language)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    if (renderToken != token) return@launch
                    failed(playbackErrorMessage(e), voiceId = voice.id)
                    return@launch
                }
                if (renderToken != token) return@launch
                nextToRender = after(s)
                // A sentence with nothing to say (a lone dash, say) is skipped.
                if (speech != null) {
                    if (!ttsTrackedForSession) {
                        ttsTrackedForSession = true
                        app.yuyue.analytics.AirTraffic.trackTtsStarted(
                            app.yuyue.analytics.AirTraffic.ttsEngineForVoice(voice),
                            "reader",
                        )
                    }
                    schedule(Line(s, speech.trimmingExcessTrailingSilence()))
                }
                } finally {
                    if (renderToken == token && renderingSpot == s) {
                        renderingSpot = null
                    }
                }
            }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (renderToken != token) return@launch
                failed(playbackErrorMessage(e))
                return@launch
            }
            if (renderToken != token) return@launch
            rendering = null
            renderingSpot = null
            // The book is over once the last sentence has played.
            if (queued.isEmpty() && staged.isEmpty() && nextToRender == null && state == State.Loading) {
                stop()
            } else if (queued.isNotEmpty() && staged.isEmpty() && nextToRender == null) {
                requestTrackDrain()
            }
        }
    }

    /** 滑动窗口预取: a cloud voice fetches only the next few sentences ahead of playback,
     *  avoiding paying for the rest of the chapter if the listener stops or switches voices early. */
    private fun fetchAhead(voice: CloudVoice, from: Spot, language: String) {
        val cur = fetching
        if (cur != null && cur.first == from.section && from.sentence <= cur.second + 1) return
        cur?.third?.cancel()
        val all = sentences(from.section)
        val start = from.sentence + 1
        if (start >= all.size) { fetching = null; return }
        val rest = all.subList(start, minOf(all.size, start + cloudPrefetchWindow))
        fetching = Triple(from.section, from.sentence, scope.launch(Dispatchers.IO) { voice.prefetch(rest, language) })
    }

    private fun schedule(line: Line) {
        if (stepMode && narrator == null && line.extra == null) {
            if (state == State.Paused && pausedAtSentenceEnd) {
                preRenderedNext = line
                return
            }
            if (queued.isNotEmpty()) {
                // Next can be pressed before the playing sentence reaches its end.
                preRenderedNext = line
            }
        }
        staged.addLast(line)
        val wasEmpty = queued.isEmpty()
        feedTrack()
        if (wasEmpty && queued.isNotEmpty() && (state == State.Loading || state == State.Playing)) {
            if (!acquireFocusOrPause()) return
            runCatching { track?.play() }
            began()
        }
    }

    private fun requestTrackDrain() {
        if (trackDraining || track == null || queued.isEmpty()) return
        trackDraining = true
        pending.put(TrackChunk.Drain(generation))
    }

    private fun feedTrack() {
        val maxOnTrack = if (stepMode) 1 else NODE_AHEAD
        while (staged.isNotEmpty()) {
            val needMoreForStart = !stepMode &&
                android.os.Build.VERSION.SDK_INT < 31 &&
                queued.size < OFFLINE_SYSTEM_AHEAD_MAX &&
                track != null &&
                !trackDraining &&
                (scheduled - currentHead()) < (track?.bufferSizeInFrames ?: 0)
            if (queued.size >= maxOnTrack && !needMoreForStart) break
            val next = staged.first()
            if (queued.isNotEmpty() && (trackDraining || (track != null && trackRate != next.speech.rate))) break
            val l = staged.removeFirst()
            val t = ensureTrack(l.speech.rate) ?: run {
                failed(t("音频播放初始化失败，请重试"))
                return
            }
            l.startFrame = scheduled
            l.endFrame = scheduled + l.speech.samples.size
            scheduled = l.endFrame
            queued.addLast(l)
            val queue = pending
            queue.put(TrackChunk.Audio(generation, l.speech))
            if (writer == null) startWriter(t, queue)
        }
        val rateChangeWaiting = queued.isNotEmpty() && staged.isNotEmpty() && track != null && trackRate != staged.first().speech.rate
        val endOfBookWaiting = queued.isNotEmpty() && staged.isEmpty() && nextToRender == null && rendering == null
        if (queued.isNotEmpty() && (stepMode || rateChangeWaiting || endOfBookWaiting)) {
            requestTrackDrain()
        }
    }

    /** The sentences go to the track from a thread of their own: writing blocks while it plays. */
    private fun startWriter(t: AudioTrack, queue: java.util.concurrent.LinkedBlockingQueue<TrackChunk>) {
        val g = generation
        writer = Thread {
            try {
                while (!Thread.currentThread().isInterrupted) {
                    when (val chunk = queue.take()) {
                        is TrackChunk.Audio -> {
                            if (chunk.gen != g) continue
                            val samples = chunk.speech.samples
                            var off = 0
                            var zeroWrites = 0
                            while (off < samples.size && !Thread.currentThread().isInterrupted) {
                                val n = t.write(samples, off, samples.size - off)
                                if (n < 0) {
                                    main.post { onTrackWriteFailure(g, t) }
                                    return@Thread
                                }
                                if (n == 0) {
                                    if (++zeroWrites >= 100) {
                                        main.post { onTrackWriteFailure(g, t) }
                                        return@Thread
                                    }
                                    Thread.sleep(10)
                                    continue
                                }
                                zeroWrites = 0
                                off += n
                                writtenFrames += n
                            }
                        }
                        is TrackChunk.Drain -> {
                            if (chunk.gen != g) continue
                            runCatching { t.stop() }
                            return@Thread
                        }
                    }
                }
            } catch (_: InterruptedException) {
            } catch (_: Throwable) {
                if (!Thread.currentThread().isInterrupted) {
                    main.post { onTrackWriteFailure(g, t) }
                }
            }
        }.apply { isDaemon = true; start() }
    }

    private fun onTrackWriteFailure(g: Int, failedTrack: AudioTrack) {
        if (generation != g || track !== failedTrack || trackDraining) return
        if (state != State.Playing && state != State.Loading) return
        recoverTrack()
    }

    private fun ensureTrack(rate: Int): AudioTrack? {
        if (rate <= 0) return null
        if (!trackDraining) track?.let { if (trackRate == rate) return it }
        // Another voice at another sample rate (or draining old track): stop the old writer and give the new track one of its own.
        clearTrack()
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return null
        val bufBytes = trackBufferBytes(rate, min)
        val t = runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(bufBytes)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        }.getOrNull() ?: return null
        if (t.state != AudioTrack.STATE_INITIALIZED) {
            runCatching { t.release() }
            return null
        }
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            val bufferFrames = t.bufferSizeInFrames
            if (bufferFrames > 0) {
                runCatching { t.startThresholdInFrames = startThresholdFrames(rate, bufferFrames) }
            }
        }
        if (kotlin.math.abs(this.rate - 1f) > 0.001f) {
            applyPlaybackSpeed(t, this.rate)
        }
        applyTrackVolume(target = t)
        track = t
        trackRate = rate
        scheduled = 0L
        writtenFrames = 0L
        trackDraining = false
        return t
    }

    private fun currentHead(): Long =
        track?.let { runCatching { it.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0L) } ?: 0L

    private fun resetWatchBaseline(line: Line?) {
        val now = SystemClock.elapsedRealtime()
        val head = currentHead()
        watchLine = line
        watchLineStartMs = now
        watchLineStartFrame = if (line != null) maxOf(line.startFrame, head) else head
        watchLastHead = head
        watchLastHeadAtMs = now
    }

    private fun rebuildTrackFromQueued() {
        val first = queued.firstOrNull() ?: return
        val head = currentHead()
        if (head >= first.endFrame) {
            played()
            return
        }
        val remaining = ArrayList<Line>(queued.size)
        val heard = (head - first.startFrame).coerceAtLeast(0L).toInt()
        if (heard in 1 until first.speech.samples.size) {
            val tail = first.speech.samples.copyOfRange(heard, first.speech.samples.size)
            remaining += Line(
                spot = first.spot,
                speech = Speech(tail, first.speech.rate),
                extra = first.extra,
                spokenFrames = (first.spokenFrames - heard).coerceIn(1, tail.size),
                canReplay = false,
            )
        } else {
            remaining += Line(
                spot = first.spot,
                speech = first.speech,
                extra = first.extra,
                spokenFrames = first.spokenFrames,
                canReplay = first.canReplay,
            )
        }
        for (i in 1 until queued.size) {
            val q = queued[i]
            remaining += Line(q.spot, q.speech, extra = q.extra, spokenFrames = q.spokenFrames, canReplay = q.canReplay)
        }
        clearTrack()
        queued.clear()
        for (i in remaining.indices.reversed()) {
            staged.addFirst(remaining[i])
        }
        feedTrack()
        if (queued.isNotEmpty()) {
            if (!fading) applyTrackVolume(fadeFactor = 1f)
            runCatching { track?.play() }
            began()
        } else if (nextToRender == null && rendering == null) {
            stop()
        } else {
            state = State.Loading
            Session.update()
            render()
        }
    }

    private fun recoverTrack() {
        if (state != State.Playing && state != State.Loading) return
        if (queued.isEmpty()) return
        if (trackRecoveries >= MAX_TRACK_RECOVERIES) {
            failed(t("音频播放初始化失败，请重试"))
            return
        }
        trackRecoveries++
        if (!acquireFocusOrPause()) return
        rebuildTrackFromQueued()
    }

    private fun began() {
        val l = queued.firstOrNull() ?: return
        val newSection = spot?.section != l.spot.section
        if (extraPlaying != l.extra) extraPlaying = l.extra
        if (l.extra == null && skippedHead != null && spot != null && spot != l.spot) skippedHead = null
        spot = l.spot
        state = State.Playing
        resetWatchBaseline(l)
        report()
        if (newSection) Session.update() else Session.updateLine()
        main.removeCallbacks(watch)
        main.postDelayed(watch, 40)
    }

    /** Watches the track's head: when it passes a sentence's end, the next one has begun. */
    private val watch: Runnable = object : Runnable {
        override fun run() {
            if (state != State.Playing && state != State.Loading) return
            val t = track ?: return
            val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0L)
            val first = queued.firstOrNull()
            if (first != null) {
                val now = SystemClock.elapsedRealtime()
                if (watchLine !== first) {
                    watchLine = first
                    watchLineStartMs = now
                    watchLineStartFrame = maxOf(first.startFrame, head)
                    watchLastHead = head
                    watchLastHeadAtMs = now
                } else if (head != watchLastHead) {
                    watchLastHead = head
                    watchLastHeadAtMs = now
                }
                when (
                    evaluateTrackWatch(
                        head = head,
                        startFrame = first.startFrame,
                        endFrame = first.endFrame,
                        writtenFrames = writtenFrames,
                        scheduledFrames = scheduled,
                        sampleRate = first.speech.rate,
                        playbackRate = rate,
                        elapsedSinceLineStartMs = now - watchLineStartMs,
                        startRefFrame = watchLineStartFrame,
                        idleMs = now - watchLastHeadAtMs,
                        hasNextQueued = queued.size > 1,
                        trackDraining = trackDraining,
                        playStatePlaying = runCatching { t.playState == AudioTrack.PLAYSTATE_PLAYING }.getOrDefault(false),
                    )
                ) {
                    TrackWatchDecision.KeepWaiting -> Unit
                    TrackWatchDecision.LineFinished -> {
                        played()
                        return
                    }
                    TrackWatchDecision.DrainShortTrack -> {
                        requestTrackDrain()
                        watchLineStartMs = now
                        watchLastHeadAtMs = now
                    }
                    TrackWatchDecision.RecoverStalledTrack -> {
                        recoverTrack()
                        return
                    }
                }
                if (state == State.Playing && first.extra == null && first.speech.rate > 0) {
                    val heard = (head - first.startFrame).coerceIn(0L, first.spokenFrames.toLong())
                    val msPerFrame = 1000.0 / first.speech.rate / maxOf(MIN_RATE, rate)
                    val actualElapsedMs = heard * msPerFrame
                    val predictedElapsedMs = if (lastReportSpot == first.spot && lastReportPlaying) {
                        (lastReportElapsedMs + (now - lastReportAtMs)).coerceAtMost(first.spokenFrames * msPerFrame)
                    } else {
                        -1_000.0
                    }
                    if (kotlin.math.abs(actualElapsedMs - predictedElapsedMs) >= 45.0) {
                        report()
                    }
                }
            }
            if (state == State.Playing || state == State.Loading) main.postDelayed(this, 40)
        }
    }

    private fun played() {
        val doneLine = queued.firstOrNull() ?: return
        val done = doneLine.spot
        onSentenceCompleted?.invoke(done)
        val finishedMs = if (doneLine.speech.rate > 0) {
            doneLine.spokenFrames * (1000.0 / doneLine.speech.rate / maxOf(0.5f, rate))
        } else 1.0
        val next = queued.getOrNull(1)?.spot ?: staged.firstOrNull()?.spot ?: nextToRender
        when (val action = nextActionAfterPlayed(done, next, sleep, System.currentTimeMillis(), stepMode = stepMode)) {
            is PlayedAction.SleepAt -> return fallAsleep(action.spot)
            is PlayedAction.PauseAtDone -> return pauseAtEnd(action.spot, finishedMs)
            PlayedAction.Advance -> Unit
        }
        trackRecoveries = 0
        queued.removeFirst()
        val wasEmpty = queued.isEmpty()
        feedTrack()
        when {
            queued.isNotEmpty() -> {
                if (wasEmpty && (state == State.Loading || state == State.Playing)) {
                    if (!acquireFocusOrPause()) return
                    runCatching { track?.play() }
                }
                began()
            }
            nextToRender == null && rendering == null -> stop()
            else -> {
                // Rendering fell behind; the next sentence starts as soon as it's ready.
                state = State.Loading
                Session.update()
                main.postDelayed(watch, 40)
            }
        }
        render()
    }

    /** Pauses in place at the end of a completed sentence (step-by-sentence mode). */
    private fun pauseAtEnd(done: Spot, durationMs: Double) {
        val completedCurrent = queued.firstOrNull { it.extra == null && it.spot == done && it.canReplay } ?: lastPlayedLine
        val readyNext = staged.firstOrNull { it.extra == null && it.canReplay }
        if (readyNext == null && rendering != null) {
            stopAudioOnly()
            lastPlayedLine = completedCurrent
        } else {
            val cardsChanged = reset()
            preRenderedNext = readyNext.takeUnless { cardsChanged }
            lastPlayedLine = completedCurrent.takeUnless { cardsChanged }
        }
        pausedForFocus = false
        releaseFocus()
        spot = done
        nextToRender = done
        pausedAtSentenceEnd = true
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        lastCompletedDurationMs = maxOf(1.0, durationMs)
        state = State.Paused
        stopFade(restoreVolume = true)
        report()
        Session.update()
    }

    /** Stops between sentences for the sleep timer, paused where it would have gone on. */
    private fun fallAsleep(at: Spot) {
        reset()
        pausedForFocus = false
        releaseFocus()
        val from = sleepFrom
        sleep = Sleep.Off
        sleepFrom = from
        spot = at
        nextToRender = at
        pausedAtMs = 0L
        pausedHeardSec = 0.0
        state = State.Paused
        report()
        Session.update()
        onSleep?.invoke(at)
    }

    private fun stopFade(restoreVolume: Boolean = true) {
        if (fading) fading = false
        shake?.stop()
        shake = null
        if (restoreVolume) applyTrackVolume(fadeFactor = 1f)
    }

    private fun sleepChanged(old: Sleep) {
        if (old == Sleep.Off) sleepFrom = spot
        fadeJob?.cancel()
        fadeJob = null
        stopFade(restoreVolume = true)
        val s = sleep as? Sleep.Until ?: return
        fadeJob = scope.launch {
            val lead = s.at - System.currentTimeMillis() - FADE_MS
            if (lead > 0) kotlinx.coroutines.delay(lead)
            // The last 20 seconds fade out; a key or a shake in them gives 10 minutes more.
            while (sleep == s) {
                val left = s.at - System.currentTimeMillis()
                if (state != State.Playing && state != State.Loading) {
                    // Paused/Stopped: nothing fades, and no key is taken for 续 10 分钟; the time passing
                    // meanwhile ends the timer, so playing again doesn't stop a moment later.
                    if (left <= 0) { sleep = Sleep.Off; return@launch }
                    stopFade(restoreVolume = true)
                    kotlinx.coroutines.delay(500)
                    continue
                }
                if (left <= 0 && queued.isEmpty()) {
                    // Expired while loading with no sentence playing: stop now instead of starting a muted sentence.
                    val at = spot ?: nextToRender
                    if (at != null) fallAsleep(at) else sleep = Sleep.Off
                    return@launch
                }
                if (!fading) {
                    fading = true
                    shake = ShakeWatch(context) { extendSleep() }.also { it.start() }
                }
                applyTrackVolume(fadeFactor = (left.toFloat() / FADE_MS).coerceIn(0f, 1f))
                kotlinx.coroutines.delay(200)
            }
        }
    }

    /** 续 10 分钟: while the timer fades out. */
    fun extendSleep() {
        val s = sleep as? Sleep.Until ?: return
        if (!fading) return
        sleep = Sleep.Until(System.currentTimeMillis() + 600_000, s.minutes)
    }

    /** Extends an active timed sleep countdown by [minutes] (e.g. from the unified 定时 panel). */
    fun extendSleep(minutes: Int) {
        if (minutes <= 0) return
        val s = sleep as? Sleep.Until ?: return
        val now = System.currentTimeMillis()
        val nextAt = maxOf(now, s.at) + minutes * 60_000L
        val totalMin = maxOf(1, kotlin.math.ceil((nextAt - now) / 60_000.0).toInt())
        sleep = Sleep.Until(nextAt, totalMin)
    }

    private fun failed(message: String, voiceId: String? = null, roleName: String? = null) {
        val resumeAt = spot ?: nextToRender
        stop()
        failedSpot = resumeAt
        failedVoiceId = voiceId
        failedRoleName = roleName
        failure = message
    }

    /** 听读书: the moment of the recording being heard now (whole-recording seconds), or null
     *  when the narrator isn't the one reading. */
    fun recordingNow(): Double? {
        val l = queued.firstOrNull()?.takeIf { it.extra == null } ?: return null
        val start = narrator?.startOf(l.spot.section, l.spot.sentence) ?: return null
        val t = track ?: return null
        val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0)
        return start + ((head - l.startFrame).coerceAtLeast(0)).toDouble() / l.speech.rate
    }

    private fun currentHeardSeconds(): Double {
        val l = queued.firstOrNull()?.takeIf { it.extra == null }
        val t = track
        if (l != null && t != null) {
            val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0L)
            val heardFrames = (head - l.startFrame).coerceIn(0L, l.spokenFrames.toLong())
            return heardFrames.toDouble() / l.speech.rate / maxOf(MIN_RATE, rate)
        }
        val cur = spot
        return if (cur != null && lastReportSpot == cur) (lastReportElapsedMs / 1000.0).coerceAtLeast(0.0) else 0.0
    }

    private fun report() {
        val l = queued.firstOrNull()
        if (l != null) {
            if (l.extra != null) return
            val t = track
            if (t != null) {
                val head = runCatching { t.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(0)
                val heard = (head - l.startFrame).coerceIn(0, l.spokenFrames.toLong())
                val millisecondsPerFrame = 1000.0 / l.speech.rate / maxOf(MIN_RATE, rate)
                val durMs = l.spokenFrames * millisecondsPerFrame
                val elapsedMs = heard * millisecondsPerFrame
                val moving = state == State.Playing
                lastReportSpot = l.spot
                lastReportElapsedMs = elapsedMs
                lastReportAtMs = SystemClock.elapsedRealtime()
                lastReportPlaying = moving
                onSentence?.invoke(l.spot, durMs, elapsedMs, moving)
                return
            }
        }
        val s = spot ?: return
        if (state == State.Paused) {
            lastReportSpot = s
            lastReportAtMs = SystemClock.elapsedRealtime()
            lastReportPlaying = false
            if (pausedAtSentenceEnd) {
                val dur = maxOf(1.0, lastCompletedDurationMs)
                lastReportElapsedMs = dur
                onSentence?.invoke(s, dur, dur, false)
            } else {
                lastReportElapsedMs = 0.0
                onSentence?.invoke(s, 0.0, 0.0, false)
            }
        }
    }

    private fun restartHere() {
        preRenderedNext = null
        val s = spot ?: return
        if (state == State.Stopped) return
        if (state == State.Paused) seekPaused(s.position) else play(s.position)
    }

    // MARK: Audio focus

    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()

    private val focusChange = AudioManager.OnAudioFocusChangeListener { change ->
        if (AudioMixPrefs.mixWithOthers) return@OnAudioFocusChangeListener
        val t = focusTransition(change, state, pausedForFocus)
        pausedForFocus = t.pausedForFocus
        when (t.action) {
            FocusAction.PauseReleaseFocus -> pauseInternal(keepFocus = false)
            FocusAction.PauseKeepFocus -> pauseInternal(keepFocus = true)
            FocusAction.Resume -> resume()
            FocusAction.None -> if (change == AudioManager.AUDIOFOCUS_LOSS) releaseFocus()
        }
    }
    private var pausedForFocus = false

    private fun takeFocus(): Int {
        val req = focus ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setAcceptsDelayedFocusGain(true)
            .setOnAudioFocusChangeListener(focusChange, main)
            .build().also { focus = it }
        return audio.requestAudioFocus(req)
    }

    private fun acquireFocusOrPause(): Boolean {
        if (AudioMixPrefs.mixWithOthers) {
            pausedForFocus = false
            releaseFocus()
            return true
        }
        val t = focusRequestTransition(takeFocus(), state)
        return when (t.action) {
            FocusRequestAction.Play -> {
                pausedForFocus = t.pausedForFocus
                true
            }
            FocusRequestAction.PauseKeepFocus -> {
                pauseInternal(keepFocus = true)
                pausedForFocus = t.pausedForFocus
                false
            }
            FocusRequestAction.PauseReleaseFocus -> {
                pauseInternal(keepFocus = false)
                pausedForFocus = t.pausedForFocus
                releaseFocus()
                false
            }
        }
    }

    private fun releaseFocus() {
        focus?.let { audio.abandonAudioFocusRequest(it) }
    }

    // MARK: The book's sentences

    private fun sentences(section: Int): List<String> = texts.getOrPut(section) { script.sentences(section) }

    private fun text(s: Spot) = sentences(s.section).getOrElse(s.sentence) { "" }

    private fun lang(section: Int): String = script.language(section)

    private fun next(section: Int) = script.next(section)
    private fun previous(section: Int) = script.previous(section)

    /** What the notification calls the section being read. */
    val sectionTitle: String? get() = spot?.let { script.title(it.section) }

    private fun isSpeakable(text: String): Boolean = text.any { !it.isWhitespace() }

    /** `s` itself when it can be read, or the first speakable sentence after it. */
    private fun first(s: Spot): Spot? {
        val list = sentences(s.section)
        var i = s.sentence.coerceAtLeast(0)
        while (i < list.size) {
            if (isSpeakable(list[i])) return Spot(s.section, i)
            i++
        }
        var n = next(s.section)
        while (n != null) {
            val nextList = sentences(n)
            for (j in nextList.indices) {
                if (isSpeakable(nextList[j])) return Spot(n, j)
            }
            n = next(n)
        }
        return null
    }

    private fun after(s: Spot): Spot? {
        val list = sentences(s.section)
        var i = (s.sentence + 1).coerceAtLeast(0)
        while (i < list.size) {
            if (isSpeakable(list[i])) return Spot(s.section, i)
            i++
        }
        var n = next(s.section)
        while (n != null) {
            val nextList = sentences(n)
            for (j in nextList.indices) {
                if (isSpeakable(nextList[j])) return Spot(n, j)
            }
            n = next(n)
        }
        return null
    }

    private fun before(s: Spot): Spot? {
        val list = sentences(s.section)
        var i = minOf(s.sentence - 1, list.lastIndex)
        while (i >= 0) {
            if (isSpeakable(list[i])) return Spot(s.section, i)
            i--
        }
        var p = previous(s.section)
        while (p != null) {
            val prevList = sentences(p)
            for (j in prevList.lastIndex downTo 0) {
                if (isSpeakable(prevList[j])) return Spot(p, j)
            }
            p = previous(p)
        }
        return null
    }

    private suspend fun voice(language: String): BookVoice? {
        val cacheKey = canonicalLanguage(language).ifEmpty { language }
        if (voices.containsKey(cacheKey)) return voices[cacheKey]
        val chosen = savedVoiceId(language).takeIf { it.isNotEmpty() }
            ?.let { Voices.find(it, detail.summary.id) }
            ?.takeIf { it.speaks(language) }
        val v = chosen ?: Voices.best(language)
        voices[cacheKey] = v
        return v
    }

    /**
     * Resolves the voice for active playback (see docs/dev/multi-platform-architecture.md):
     * 任何涉及回退或自动切换声音的地方都需要经过确认，不得静默替用户切换音色。
     */
    private class SpeechFailure(message: String) : Exception(message)

    private fun playbackErrorMessage(e: Throwable): String = when {
        e is CloudVoice.Failure && !e.message.isNullOrBlank() -> e.message!!
        e is SystemVoice.Failure && !e.message.isNullOrBlank() -> e.message!!
        e is SpeechFailure && !e.message.isNullOrBlank() -> e.message!!
        e is java.net.UnknownHostException -> t("当前未连接网络，请联网后重试或切换其他声音")
        e is java.net.SocketTimeoutException -> t("网络连接超时，请重试或切换其他声音")
        else -> t("朗读暂时中断，请重试或切换其他声音")
    }

    private suspend fun resolveVoiceForPlayback(language: String): BookVoice? {
        val cacheKey = canonicalLanguage(language).ifEmpty { language }
        if (voices.containsKey(cacheKey)) return voices[cacheKey]
        val saved = savedVoiceId(language)
        if (saved.isNotEmpty()) {
            val chosen = Voices.find(saved, detail.summary.id)
            if (chosen == null || !chosen.speaks(language)) {
                throw SpeechFailure(t("之前选择的声音当前不可用或不支持本章语言，请重新选择声音"))
            }
            voices[cacheKey] = chosen
            return chosen
        }
        val v = Voices.best(language)
        voices[cacheKey] = v
        return v
    }

    internal sealed interface PlayedAction {
        data class SleepAt(val spot: Spot) : PlayedAction
        data class PauseAtDone(val spot: Spot) : PlayedAction
        data object Advance : PlayedAction
    }

    internal enum class FocusAction { None, PauseReleaseFocus, PauseKeepFocus, Resume }

    internal data class FocusTransition(val action: FocusAction, val pausedForFocus: Boolean)

    internal enum class FocusRequestAction { Play, PauseKeepFocus, PauseReleaseFocus }

    internal data class FocusRequestTransition(val action: FocusRequestAction, val pausedForFocus: Boolean)

    internal enum class TrackWatchDecision {
        KeepWaiting,
        LineFinished,
        DrainShortTrack,
        RecoverStalledTrack,
    }

    internal enum class SmartRewindTarget { None, ReplayCurrent, PreviousSentence }

    companion object {
        const val RATE_KEY = "player.rate"
        const val MIN_RATE = 0.5f
        const val MAX_RATE = 3.0f
        const val STEP_MODE_KEY = "listen.stepBySentence"
        const val SMART_REWIND_KEY = "listen.smartRewind"
        const val SMART_REWIND_THRESHOLD_SEC = 90.0
        const val SMART_REWIND_STAY_ON_CURRENT_SEC = 2.0
        /** The timer's fade, in ms. */
        const val FADE_MS = 20_000L
        private const val AHEAD = 2
        private const val OFFLINE_SYSTEM_AHEAD_MAX = 5
        private const val NEURAL_AHEAD_MAX = 8
        private const val NODE_AHEAD = 2
        private const val MAX_TRACK_RECOVERIES = 2
        internal const val THERMAL_SEVERE = 3
        internal const val THERMAL_CRITICAL = 4
        private val voicePrefChanged = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

        internal fun clampRate(rate: Float): Float = rate.coerceIn(MIN_RATE, MAX_RATE)

        /** Frame-aligned 16-bit mono AudioTrack buffer sized for up to [maxSpeed]× without rejecting PlaybackParams. */
        internal fun trackBufferBytes(sampleRate: Int, minBufferBytes: Int, maxSpeed: Float = MAX_RATE): Int {
            val speed = maxSpeed.coerceAtLeast(1f).toDouble()
            val scaledMin = kotlin.math.ceil(minBufferBytes.toDouble() * speed).toInt()
            val targetPcmBytes = kotlin.math.ceil(sampleRate.toDouble() * speed).toInt()
            val raw = maxOf(scaledMin, targetPcmBytes, 2)
            return (raw + 1) and 1.inv()
        }

        /** Start threshold (~50 ms) so short sentences begin playing without waiting for the full 3× buffer to fill. */
        internal fun startThresholdFrames(sampleRate: Int, bufferFrames: Int): Int {
            if (bufferFrames <= 1) return 1
            val target = maxOf(1, sampleRate / 20)
            return minOf(bufferFrames, target)
        }

        /** Decides whether the current queued sentence finished normally, stalled at an underrun tail, needs draining, or lost its AudioTrack. */
        internal fun evaluateTrackWatch(
            head: Long,
            startFrame: Long,
            endFrame: Long,
            writtenFrames: Long,
            scheduledFrames: Long = endFrame,
            sampleRate: Int,
            playbackRate: Float,
            elapsedSinceLineStartMs: Long,
            startRefFrame: Long,
            idleMs: Long,
            hasNextQueued: Boolean,
            trackDraining: Boolean,
            playStatePlaying: Boolean,
        ): TrackWatchDecision {
            if (head >= endFrame) return TrackWatchDecision.LineFinished
            val fullyWritten = writtenFrames >= endFrame
            val allQueuedWritten = writtenFrames >= maxOf(endFrame, scheduledFrames)
            if (!fullyWritten) {
                if (!playStatePlaying && !trackDraining && idleMs >= 1_500L) return TrackWatchDecision.RecoverStalledTrack
                if (idleMs >= 3_000L) return TrackWatchDecision.RecoverStalledTrack
                return TrackWatchDecision.KeepWaiting
            }
            if (!trackDraining && allQueuedWritten && idleMs >= 250L && (head == 0L || (!hasNextQueued && head <= startFrame))) {
                return TrackWatchDecision.DrainShortTrack
            }
            val effRate = maxOf(MIN_RATE, playbackRate).toDouble()
            val remainingFrames = (endFrame - head).coerceAtLeast(0L)
            val remainingMs = if (sampleRate > 0) (remainingFrames * 1000.0 / sampleRate / effRate).toLong() else 0L
            val expectedMs = if (sampleRate > 0) {
                ((endFrame - startRefFrame).coerceAtLeast(0L) * 1000.0 / sampleRate / effRate).toLong()
            } else 0L
            if (!hasNextQueued || trackDraining) {
                if (head > startFrame && remainingMs <= 400L && idleMs >= 350L) {
                    return TrackWatchDecision.LineFinished
                }
                if (elapsedSinceLineStartMs >= expectedMs + 600L && idleMs >= 500L) {
                    return TrackWatchDecision.LineFinished
                }
            }
            if (!playStatePlaying && !trackDraining && idleMs >= 1_500L) {
                return TrackWatchDecision.RecoverStalledTrack
            }
            if (idleMs >= 3_000L) {
                return TrackWatchDecision.RecoverStalledTrack
            }
            return TrackWatchDecision.KeepWaiting
        }

        internal fun shouldSleepAt(done: Spot, next: Spot?, sleep: Sleep, nowMs: Long): Boolean = when (sleep) {
            Sleep.Off -> false
            Sleep.Sentence -> true
            Sleep.Chapter -> next == null || next.section != done.section
            is Sleep.Until -> nowMs >= sleep.at
        }

        internal fun nextActionAfterPlayed(
            done: Spot,
            next: Spot?,
            sleep: Sleep,
            nowMs: Long,
            stepMode: Boolean = false,
        ): PlayedAction = when (
            playbackAfterSentenceEnd(
                stepMode = stepMode,
                sleepTriggered = shouldSleepAt(done, next, sleep, nowMs),
                loopEnabled = false,
                loopWraps = false,
            )
        ) {
            StepEndOutcome.SLEEP_AT_LOOP, StepEndOutcome.SLEEP_AT_DONE -> PlayedAction.SleepAt(done)
            StepEndOutcome.SLEEP_AT_NEXT -> PlayedAction.SleepAt(next ?: done)
            StepEndOutcome.PAUSE_AT_DONE -> PlayedAction.PauseAtDone(done)
            StepEndOutcome.LOOP_BACK, StepEndOutcome.ADVANCE -> PlayedAction.Advance
        }

        internal fun smartRewindTarget(
            stepMode: Boolean,
            enabled: Boolean,
            pausedSeconds: Double,
            heardSeconds: Double,
            thresholdSeconds: Double = SMART_REWIND_THRESHOLD_SEC,
        ): SmartRewindTarget {
            if (!playbackShouldSmartRewind(stepMode, enabled, pausedSeconds, thresholdSeconds)) {
                return SmartRewindTarget.None
            }
            return if (heardSeconds >= SMART_REWIND_STAY_ON_CURRENT_SEC) {
                SmartRewindTarget.ReplayCurrent
            } else {
                SmartRewindTarget.PreviousSentence
            }
        }

        internal fun focusRequestTransition(result: Int, @Suppress("UNUSED_PARAMETER") state: State): FocusRequestTransition = when (result) {
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED -> FocusRequestTransition(FocusRequestAction.Play, pausedForFocus = false)
            AudioManager.AUDIOFOCUS_REQUEST_DELAYED -> FocusRequestTransition(FocusRequestAction.PauseKeepFocus, pausedForFocus = true)
            else -> FocusRequestTransition(FocusRequestAction.PauseReleaseFocus, pausedForFocus = false)
        }

        internal fun focusTransition(change: Int, state: State, pausedForFocus: Boolean): FocusTransition = when (change) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                val active = state == State.Playing || state == State.Loading
                FocusTransition(
                    action = if (active) FocusAction.PauseReleaseFocus else FocusAction.None,
                    pausedForFocus = false,
                )
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                val active = state == State.Playing || state == State.Loading
                if (active) FocusTransition(FocusAction.PauseKeepFocus, pausedForFocus = true)
                else FocusTransition(FocusAction.None, pausedForFocus = pausedForFocus)
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                if (state == State.Paused && pausedForFocus) FocusTransition(FocusAction.Resume, pausedForFocus = false)
                else FocusTransition(FocusAction.None, pausedForFocus = false)
            }
            else -> FocusTransition(FocusAction.None, pausedForFocus = pausedForFocus)
        }

        internal fun fadeVolume(sleep: Sleep, fading: Boolean, nowMs: Long): Float {
            if (!fading) return 1f
            val s = sleep as? Sleep.Until ?: return 1f
            return ((s.at - nowMs).toFloat() / FADE_MS).coerceIn(0f, 1f)
        }

        /** pre-synthesis duration budget (seconds) by `PowerManager` thermal status. */
        internal fun targetAheadSeconds(thermalStatus: Int): Double = when {
            thermalStatus >= THERMAL_CRITICAL -> 0.0
            thermalStatus == THERMAL_SEVERE -> 8.0
            else -> 15.0
        }

        internal fun shouldOfferOfflineFallback(candidateId: String?, failedVoiceId: String?): Boolean =
            !candidateId.isNullOrEmpty() && candidateId != failedVoiceId

        internal fun canonicalLanguage(language: String): String {
            val t = language.replace('_', '-').trim().lowercase()
            return when {
                t == "yue" || t.startsWith("zh-hk") || t.startsWith("zh-mo") -> "yue"
                t == "zh" || t.startsWith("zh-") || t == "cmn" || t.startsWith("cmn-") -> "zh"
                t == "en" || t.startsWith("en-") -> "en"
                else -> t.substringBefore('-')
            }
        }

        internal fun savedVoiceId(language: String, lookup: (String) -> String = { Prefs.string(it) }): String {
            val canon = canonicalLanguage(language)
            return if (canon.isNotEmpty()) lookup("player.voice.$canon") else ""
        }

        internal fun saveVoicePreference(
            language: String,
            voiceId: String,
            notify: Boolean = true,
            write: (String, String?) -> Unit = { k, v -> Prefs.set(k, v) },
        ) {
            val canon = canonicalLanguage(language)
            if (canon.isNotEmpty()) {
                write("player.voice.$canon", voiceId.ifEmpty { null })
            }
            runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(null) }
            if (notify) voicePrefChanged.tryEmit(Unit)
        }
    }

    init {
        SystemVoice.Engine.init(context)
        ClonedVoices.init(context)
        runCatching { app.yuyue.YuyueApp.instance.library }.getOrNull()?.let { lib ->
            if (KokoroModel.canRun(lib.dataDir)) {
                KokoroVoice.Engine.prewarm(core, lib.dataDir)
            }
        }
        scope.launch {
            voicePrefChanged.collect {
                readyOfflineVoice = null
                invalidateRenderedSpeech()
                voices.clear()
                chapterLayer = null
                chapterLiveAllMade = null
                voiceVersion++
                runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
                if (state != State.Stopped) restartHere()
            }
        }
        scope.launch {
            KokoroModel.readyEvents.collect {
                onOfflineVoiceReady()
            }
        }
        scope.launch {
            LiveVoiceModel.readyEvents.collect {
                onOfflineVoiceReady()
            }
        }
        scope.launch {
            val lib = runCatching { app.yuyue.YuyueApp.instance.library }.getOrNull() ?: return@launch
            lib.dramaSynth.settingsChanged.collect { book ->
                if (book == detail.summary.id) rolesChanged()
            }
        }
    }

    /** 离线模型就绪：停下时清缓存供下次使用；播放或暂停中绝不自动切声，仅提示候选音色由用户确认。 */
    private fun onOfflineVoiceReady() {
        if (state == State.Stopped) {
            readyOfflineVoice = null
            voices.clear()
            chapterLayer = null
            chapterLiveAllMade = null
            voiceVersion++
            runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
            return
        }
        if (narrator != null) return
        val lang = language
        val cacheKey = canonicalLanguage(lang).ifEmpty { lang }
        val cur = voices[cacheKey] ?: voices[lang]
        if (cur is KokoroVoice || cur is CardVoice) return
        val candidate = Voices.defaultNarrator(lang) ?: return
        readyOfflineVoice = candidate
    }

    /** 分角色: who says a line changed; committed sentences finish, later ones use whoever says them now. */
    fun speakersChanged() {
        runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
        roles?.reload()
        chapterLayer = null
        chapterLiveAllMade = null
        invalidateRenderedSpeech()
        render()
    }

    /** 分角色: committed sentences on the audio track finish with their current voice; later ones use the new role. */
    fun rolesChanged() {
        runCatching { app.yuyue.YuyueApp.instance.library.dramaSynth.invalidateCast(detail.summary.id) }
        roles?.reload()
        chapterLayer = null
        chapterLiveAllMade = null
        invalidateRenderedSpeech()
        render()
    }

    fun startService() {
        PlaybackService.start(context)
    }
}

/** Whether read-aloud / audiobook playback mixes with background music instead of grabbing exclusive audio focus. */
object AudioMixPrefs {
    const val KEY = "audio.mixWithOthers"
    val mixWithOthers: Boolean get() = Prefs.isReady && Prefs.bool(KEY, false)
}

/** 晃一下: listens for a shake while the sleep timer fades out. */
class ShakeWatch(context: Context, private val shaken: () -> Unit) : android.hardware.SensorEventListener {
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as android.hardware.SensorManager
    private var last = 0L

    fun start() {
        sensors.getDefaultSensor(android.hardware.Sensor.TYPE_ACCELEROMETER)?.let { sensors.registerListener(this, it, android.hardware.SensorManager.SENSOR_DELAY_UI) }
    }

    fun stop() = sensors.unregisterListener(this)

    override fun onSensorChanged(e: android.hardware.SensorEvent) {
        val (x, y, z) = Triple(e.values[0], e.values[1], e.values[2])
        val g = kotlin.math.sqrt(x * x + y * y + z * z) / android.hardware.SensorManager.GRAVITY_EARTH
        val now = System.currentTimeMillis()
        if (g > 2.3f && now - last > 1500) {
            last = now
            android.os.Handler(android.os.Looper.getMainLooper()).post(shaken)
        }
    }

    override fun onAccuracyChanged(s: android.hardware.Sensor?, accuracy: Int) {}
}
