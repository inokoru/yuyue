package app.yuyue.speech

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.UUID

/** One rendered sentence: 16-bit mono samples at `rate`. Every voice renders to this, so they
 *  all play through the same `Player`. */
class Speech(val samples: ShortArray, val rate: Int) {
    val seconds: Double get() = samples.size.toDouble() / rate

    /** Shortens long, quiet tails from synthesized voices before playback. */
    internal fun trimmingExcessTrailingSilence(): Speech {
        val maximumTail = (rate * 0.35).toInt()
        if (rate <= 0 || samples.size <= maximumTail) return this
        // About −54 dBFS. Keep a margin for quiet final consonants and natural pauses.
        val lastAudible = samples.indexOfLast { it <= -66 || it >= 66 }
        if (lastAudible < 0 || samples.lastIndex - lastAudible <= maximumTail) return this
        val length = lastAudible + 1 + (rate * 0.15).toInt()
        return Speech(samples.copyOf(length), rate)
    }
}

/** Structured + natural-language acting context passed from `CastPlaySegment` straight to TTS engines. */
data class VoiceActing(
    val direction: String = "",
    val mood: uniffi.yuyue_core.CastMood = uniffi.yuyue_core.CastMood.NEUTRAL,
    val utteranceKind: uniffi.yuyue_core.UtteranceKind = uniffi.yuyue_core.UtteranceKind.DIALOGUE,
    val voicePersona: String = "",
    val prevContext: String? = null,
) {
    val isFlat: Boolean
        get() = direction.trim().isEmpty() &&
            mood == uniffi.yuyue_core.CastMood.NEUTRAL &&
            utteranceKind == uniffi.yuyue_core.UtteranceKind.DIALOGUE &&
            voicePersona.trim().isEmpty()
}

/** Something that reads a sentence aloud: the system's voices now, the cloud ones too. */
interface BookVoice {
    val id: String
    val name: String
    /** "高级", or the cloud it comes from: said after the name. */
    val qualityName: String?
    val isOffline: Boolean
    fun speaks(tag: String): Boolean
    /** The sentence as audio; null when there is nothing to say. */
    suspend fun render(text: String, language: String): Speech?
    /** Renders with optional structured + natural-language acting cues (defaults to plain `render`). */
    suspend fun render(text: String, language: String, acting: VoiceActing?): Speech? = render(text, language)
}

/** Book languages are BCP 47 tags (zh-Hans, en, …); voices use locales (zh-CN, zh-Hans-CN, cmn-CN, zho-CHN, en-US, …). */
object SpokenLanguage {
    internal fun normalizeTag(tag: String): String {
        val raw = tag.trim().replace('_', '-').lowercase()
        if (raw.isEmpty() || raw == "und") return ""
        val parts = raw.split('-').filter { it.isNotEmpty() }.toMutableList()
        if (parts.isEmpty()) return ""
        parts[0] = when (parts[0]) {
            "zho", "chi", "cmn" -> "zh"
            "eng" -> "en"
            "jpn" -> "ja"
            "kor" -> "ko"
            "fra", "fre" -> "fr"
            "deu", "ger" -> "de"
            "spa" -> "es"
            "rus" -> "ru"
            "por" -> "pt"
            "ita" -> "it"
            "ara" -> "ar"
            else -> parts[0]
        }
        for (i in 1 until parts.size) {
            parts[i] = when (parts[i]) {
                "chn" -> "cn"
                "twn" -> "tw"
                "hkg" -> "hk"
                "mac" -> "mo"
                "sgp" -> "sg"
                "usa" -> "us"
                "gbr" -> "gb"
                "jpn" -> "jp"
                "kor" -> "kr"
                else -> parts[i]
            }
        }
        return parts.joinToString("-")
    }

    internal fun localeTag(locale: Locale): String {
        val bcp = locale.toLanguageTag()
        if (bcp.isNotEmpty() && !bcp.equals("und", ignoreCase = true)) return normalizeTag(bcp)
        return normalizeTag(locale.toString())
    }

    internal fun isCantonese(tag: String): Boolean =
        tag == "yue" || tag.startsWith("yue-") || tag.startsWith("zh-yue") ||
            (tag.startsWith("zh-") && tag.split('-').any { it == "hk" || it == "mo" })

    fun localeForTag(tag: String): Locale {
        val t = normalizeTag(tag)
        return when {
            isCantonese(t) -> Locale.forLanguageTag("zh-HK")
            t.startsWith("zh-hant") || t.startsWith("zh-tw") -> Locale.TRADITIONAL_CHINESE
            t == "zh" || t.startsWith("zh-") -> Locale.SIMPLIFIED_CHINESE
            t == "en-gb" || t.startsWith("en-gb-") -> Locale.UK
            t == "en" || t.startsWith("en-") -> Locale.US
            t.isEmpty() -> Locale.getDefault()
            else -> Locale.forLanguageTag(t)
        }
    }

    fun voiceLanguages(tag: String): List<String> {
        val t = normalizeTag(tag)
        return when {
            isCantonese(t) -> listOf("zh-HK", "zh-TW", "zh-CN")
            t.startsWith("zh-hant") || t.startsWith("zh-tw") -> listOf("zh-TW", "zh-HK", "zh-CN")
            t == "zh" || t.startsWith("zh-") -> listOf("zh-CN", "zh-TW", "zh-HK")
            t == "en" || t.startsWith("en-") -> listOf("en-US", "en-GB", "en")
            else -> listOf(t.substringBefore('-'))
        }
    }

    internal fun matchesPreferredLanguage(voiceLanguage: String, preferred: String): Boolean {
        val v = normalizeTag(voiceLanguage)
        val p = normalizeTag(preferred)
        if (v.isEmpty() || p.isEmpty()) return false
        return when {
            isCantonese(p) -> isCantonese(v)
            p.startsWith("zh-tw") || p.startsWith("zh-hant") -> v.startsWith("zh-tw") || v.startsWith("zh-hant")
            p.startsWith("zh-cn") || p.startsWith("zh-hans") ->
                v == "zh" || v.startsWith("zh-cn") || v.startsWith("zh-hans") || v.startsWith("zh-sg")
            else -> v == p || v.startsWith("$p-")
        }
    }

    fun matches(voiceLanguage: String, tag: String): Boolean {
        val v = normalizeTag(voiceLanguage)
        val t = normalizeTag(tag)
        if (v.isEmpty() || t.isEmpty()) return false
        return when {
            isCantonese(t) ->
                v == "yue" || v.startsWith("yue-") || v == "zh" || v.startsWith("zh-")
            t == "zh" || t.startsWith("zh-") ->
                v == "zh" || v.startsWith("zh-") || v == "yue" || v.startsWith("yue-")
            t == "en" || t.startsWith("en-") ->
                v == "en" || v.startsWith("en-")
            else -> {
                val base = t.substringBefore('-')
                v == base || v.startsWith("$base-")
            }
        }
    }
}

/**
 * A voice of the phone's own TextToSpeech engine. The engine writes each sentence to a file
 * rather than speaking it, so its length is known before it plays and the ink line keeps pace;
 * the samples are collected as they arrive.
 *
 * When [isSystemDefault] is true (`id == DEFAULT_ID`), synthesis delegates directly to the phone's
 * configured system TTS engine and default voice (e.g. Samsung TTS, OnePlus/ColorOS TTS, or a
 * third-party engine like MultiTTS) without overriding the user's chosen voice inside OEM settings.
 */
class SystemVoice private constructor(
    private val voice: Voice?,
    val isSystemDefault: Boolean,
    override val id: String,
    override val name: String,
    override val qualityName: String?,
    override val isOffline: Boolean,
    private val defaultSupports: ((String) -> Boolean)? = null,
) : BookVoice {

    constructor(voice: Voice, number: Int = 0) : this(
        voice = voice,
        isSystemDefault = false,
        id = "system.${voice.name}",
        name = voice.locale.getDisplayName(Locale.getDefault()) + " · " +
            (displayVoiceName(voice.name) ?: app.yuyue.t("声音 %@", if (number < 26) ('A' + number).toString() else "${number + 1}")),
        qualityName = if (voice.quality >= Voice.QUALITY_HIGH) app.yuyue.t("高级") else null,
        isOffline = !voice.isNetworkConnectionRequired,
    )

    internal val localeTag: String?
        get() = voice?.locale?.let(SpokenLanguage::localeTag)?.takeIf { it.isNotEmpty() }

    class Failure(message: String) : IllegalStateException(message)

    companion object {
        const val DEFAULT_ID = "system.default"

        internal fun displayVoiceName(id: String): String? {
            val trimmed = id.trim()
            if (trimmed.isEmpty()) return null
            CloudVoice.edgeVoices.firstOrNull { it.id.equals(trimmed, ignoreCase = true) }?.let { preset ->
                return preset.name.substringBefore(" · ").trim().takeIf { it.isNotEmpty() }
            }
            if (trimmed.any { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.HAN }) {
                return trimmed.removePrefix("Microsoft ").removePrefix("microsoft ").trim().takeIf { it.isNotEmpty() }
            }
            return null
        }

        internal fun systemDefault(
            engineLabel: String?,
            isOffline: Boolean = true,
            supports: (String) -> Boolean = { true },
        ): SystemVoice = SystemVoice(
            voice = null,
            isSystemDefault = true,
            id = DEFAULT_ID,
            name = app.yuyue.t("系统默认语音"),
            qualityName = engineLabel?.takeIf { it.isNotBlank() } ?: app.yuyue.t("系统默认"),
            isOffline = isOffline,
            defaultSupports = supports,
        )
    }

    /** Gender hinted by the engine's voice id or features, before acoustic measurement. */
    val inferredGender: uniffi.yuyue_core.CharacterGender
        get() {
            val v = voice ?: return uniffi.yuyue_core.CharacterGender.UNKNOWN
            val tokens = (listOf(v.name) + (v.features ?: emptySet())).joinToString(" ").lowercase()
            return when {
                Regex("(^|[^a-z])(female|woman|girl)([^a-z]|$)").containsMatchIn(tokens) -> uniffi.yuyue_core.CharacterGender.F
                Regex("(^|[^a-z])(male|man|boy)([^a-z]|$)").containsMatchIn(tokens) -> uniffi.yuyue_core.CharacterGender.M
                else -> uniffi.yuyue_core.CharacterGender.UNKNOWN
            }
        }

    override fun speaks(tag: String): Boolean {
        val v = voice
        if (v != null) return SpokenLanguage.matches(SpokenLanguage.localeTag(v.locale), tag)
        return defaultSupports?.invoke(tag) ?: true
    }

    override suspend fun render(text: String, language: String): Speech? = render(text, language, 1f, 1f)

    /** 分角色: one character a little faster or slower, higher or lower. */
    suspend fun render(text: String, language: String, rate: Float, pitch: Float): Speech? {
        val plain = CardVoice.plainSpokenText(text)
        if (plain.none { it.isLetterOrDigit() }) return null
        return Engine.render(plain, voice, language, rate, pitch)
    }

    /** The one TextToSpeech the app keeps, and its voices. */
    object Engine {
        private const val INIT_READY_TIMEOUT_MS = 10_000L
        private const val CANCEL_SETTLE_MS = 60L
        private const val POLL_INTERVAL_MS = 250L
        private const val STREAM_IDLE_TIMEOUT_MS = 8_000L
        internal const val OMIT_ON_DONE_IDLE_TIMEOUT_MS = 1_500L
        private const val WAV_HEADER_BYTES = 44L
        private const val MAX_CHUNK_CHARS = 260

        internal enum class SynthesisWaitStatus { Continue, Stalled }

        /**
         * Tracks whether the currently bound system TTS engine has already proven (even after a
         * fresh rebind) that it delivers complete audio without firing `onDone`, so subsequent
         * sentences use a shorter tail-quiescence timeout and skip redundant rebind-and-retry loops.
         */
        internal class OmitOnDoneTracker {
            @Volatile private var confirmedEngineKey: String? = null

            private fun key(enginePkg: String?): String = enginePkg?.takeIf { it.isNotBlank() } ?: "<default>"

            fun isConfirmed(enginePkg: String?): Boolean = confirmedEngineKey == key(enginePkg)

            fun streamIdleTimeoutMs(enginePkg: String?): Long =
                if (isConfirmed(enginePkg)) OMIT_ON_DONE_IDLE_TIMEOUT_MS else STREAM_IDLE_TIMEOUT_MS

            fun recordNormalCompletion() {
                confirmedEngineKey = null
            }

            fun recordPartialAfterRetry(enginePkg: String?) {
                confirmedEngineKey = key(enginePkg)
            }

            fun reset() {
                confirmedEngineKey = null
            }
        }

        private sealed interface AttemptOutcome {
            data object Done : AttemptOutcome
            data class Error(val code: Int?) : AttemptOutcome
            data class Stopped(val interrupted: Boolean) : AttemptOutcome
        }

        private sealed interface ChunkResult {
            data class Ok(val speech: Speech) : ChunkResult
            data object Empty : ChunkResult
            data class Stalled(val partial: Speech?) : ChunkResult
            data class Failed(val message: String) : ChunkResult
        }

        private class SynthesisAttempt(val id: String, val file: File) {
            val done = CompletableDeferred<AttemptOutcome>()
            val outLock = Any()
            val out = ByteArrayOutputStream()
            var rate = 0
            var format = 0
            var channels = 1
            @Volatile var audioBytes = 0
            @Volatile var lastActivityMs = SystemClock.elapsedRealtime()

            fun snapshotStream(): Speech? = synchronized(outLock) {
                if (out.size() > 0) pcm(out.toByteArray(), rate, format, channels) else null
            }
        }

        private val stateLock = Any()
        private var engineGen = 0L
        private var tts: TextToSpeech? = null
        private var ready = CompletableDeferred<Boolean>()
        @Volatile private var readyOk: Boolean? = null
        @Volatile private var boundEnginePkg: String? = null
        @Volatile private var needsRebind = false
        private var appContext: Context? = null

        private var renderSelection = VoiceSelection()
        private var appliedRate = 1f
        private var appliedPitch = 1f
        private var listenerBoundEngine: TextToSpeech? = null
        @Volatile private var activeAttempt: SynthesisAttempt? = null
        private var lastCancelledStopAtMs = 0L
        private val omitOnDone = OmitOnDoneTracker()

        /** Dedicated TTS client for 试听 so previewing never cancels or clears active synthesis on [tts]. */
        private var previewSelection = VoiceSelection()
        private var previewTts: TextToSpeech? = null
        @Volatile private var previewReadyOk: Boolean? = null
        @Volatile private var previewEnginePkg: String? = null
        private val previewLock = Any()
        private val previewMain by lazy { Handler(Looper.getMainLooper()) }
        private var previewToken = 0L
        private var previewOnDone: (() -> Unit)? = null
        private var pendingTtsPreview: PendingPreview? = null
        private var previewTrack: AudioTrack? = null
        private var previewWriter: Thread? = null
        private var previewEndWatch: Runnable? = null
        private val lock = Mutex()
        private lateinit var cache: File

        private data class PendingPreview(val token: Long, val voice: Voice?, val language: String, val text: String)

        private fun configuredDefaultSynth(context: Context): String? =
            runCatching { Settings.Secure.getString(context.contentResolver, "tts_default_synth") }
                .getOrNull()
                ?.takeIf { it.isNotBlank() }

        internal fun hasEngineChanged(wantedPkg: String?, boundPkg: String?): Boolean =
            !wantedPkg.isNullOrBlank() && !boundPkg.isNullOrBlank() && wantedPkg != boundPkg

        internal fun synthesisWaitStatus(
            elapsedMs: Long,
            idleMs: Long,
            hasAudio: Boolean,
            textLength: Int,
            streamIdleTimeoutMs: Long = STREAM_IDLE_TIMEOUT_MS,
        ): SynthesisWaitStatus {
            val chars = textLength.coerceAtLeast(0)
            val totalCapMs = minOf(45_000L, 20_000L + chars * 180L)
            if (elapsedMs >= totalCapMs) return SynthesisWaitStatus.Stalled
            if (hasAudio) {
                if (idleMs >= streamIdleTimeoutMs) return SynthesisWaitStatus.Stalled
            } else {
                val startCapMs = minOf(25_000L, 12_000L + chars * 120L)
                if (elapsedMs >= startCapMs) return SynthesisWaitStatus.Stalled
            }
            return SynthesisWaitStatus.Continue
        }

        /** Splits unusually long unpunctuated lines so third-party engines (like MultiTTS) don't hang or OOM. */
        internal fun splitForSystemTts(text: String, maxChars: Int = MAX_CHUNK_CHARS): List<String> {
            val trimmed = text.trim()
            if (trimmed.isEmpty()) return emptyList()
            if (trimmed.length <= maxChars) return listOf(trimmed)
            val out = ArrayList<String>()
            var start = 0
            val minSplit = maxOf(1, maxChars / 2)
            while (start < trimmed.length) {
                val remaining = trimmed.length - start
                if (remaining <= maxChars) {
                    val tail = trimmed.substring(start).trim()
                    if (tail.isNotEmpty()) out += tail
                    break
                }
                val limit = start + maxChars
                var split = -1
                for (i in limit - 1 downTo start + minSplit) {
                    val ch = trimmed[i]
                    if (ch == '。' || ch == '！' || ch == '？' || ch == '；' || ch == '，' || ch == '、' ||
                        ch == '.' || ch == '!' || ch == '?' || ch == ';' || ch == ',' || ch.isWhitespace()
                    ) {
                        split = i + 1
                        break
                    }
                }
                if (split <= start) split = limit
                val piece = trimmed.substring(start, split).trim()
                if (piece.isNotEmpty()) out += piece
                start = split
            }
            return out
        }

        internal fun pickBestSpeech(fromFile: Speech?, fromStream: Speech?): Speech? = when {
            fromFile != null && fromStream != null ->
                if (fromFile.samples.size >= fromStream.samples.size) fromFile else fromStream
            else -> fromFile ?: fromStream
        }

        internal fun concatSpeeches(parts: List<Speech>): Speech? {
            val valid = parts.filter { it.samples.isNotEmpty() && it.rate > 0 }
            if (valid.isEmpty()) return null
            if (valid.size == 1) return valid[0]
            val targetRate = valid[0].rate
            val normalized = valid.map { part ->
                if (part.rate == targetRate) part.samples
                else resampleLinear(part.samples, part.rate, targetRate)
            }
            val total = normalized.sumOf { it.size }
            if (total <= 0) return null
            val merged = ShortArray(total)
            var off = 0
            for (arr in normalized) {
                arr.copyInto(merged, off)
                off += arr.size
            }
            return Speech(merged, targetRate)
        }

        private fun resampleLinear(samples: ShortArray, fromRate: Int, toRate: Int): ShortArray {
            if (samples.isEmpty() || fromRate <= 0 || toRate <= 0 || fromRate == toRate) return samples
            val outLen = maxOf(1, ((samples.size.toLong() * toRate) / fromRate).toInt())
            val ratio = fromRate.toDouble() / toRate.toDouble()
            return ShortArray(outLen) { i ->
                val pos = i * ratio
                val idx = pos.toInt().coerceIn(0, samples.lastIndex)
                val next = minOf(idx + 1, samples.lastIndex)
                val frac = pos - idx
                val v = samples[idx] * (1.0 - frac) + samples[next] * frac
                v.toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            }
        }

        private fun resetAppliedParamsLocked() {
            renderSelection = VoiceSelection()
            appliedRate = 1f
            appliedPitch = 1f
            listenerBoundEngine = null
            activeAttempt = null
        }

        private fun createTts(ctx: Context, wantedPkg: String?, onInit: (Int) -> Unit): TextToSpeech =
            if (!wantedPkg.isNullOrBlank()) TextToSpeech(ctx, onInit, wantedPkg) else TextToSpeech(ctx, onInit)

        private fun resetPreviewEngine() {
            val oldPreview: TextToSpeech?
            synchronized(previewLock) {
                oldPreview = previewTts
                previewTts = null
                previewReadyOk = null
                previewEnginePkg = null
                previewSelection = VoiceSelection()
            }
            if (oldPreview != null) {
                runCatching { oldPreview.stop() }
                runCatching { oldPreview.shutdown() }
            }
        }

        private fun createEngine(ctx: Context, wantedPkg: String?, resetPreview: Boolean) {
            cache = File(ctx.cacheDir, "tts").apply { mkdirs() }
            val initReady = CompletableDeferred<Boolean>()
            val gen: Long
            val oldTts: TextToSpeech?
            synchronized(stateLock) {
                gen = ++engineGen
                oldTts = tts
                tts = null
                ready = initReady
                readyOk = null
                boundEnginePkg = wantedPkg
                needsRebind = false
                resetAppliedParamsLocked()
            }
            if (resetPreview) {
                resetPreviewEngine()
            }
            if (oldTts != null) {
                runCatching { oldTts.stop() }
                runCatching { oldTts.shutdown() }
            }
            var created: TextToSpeech? = null
            var earlyStatus: Int? = null
            fun completeLocked(instance: TextToSpeech, status: Int): Boolean {
                if (engineGen != gen) return false
                val ok = status == TextToSpeech.SUCCESS
                if (ok) {
                    boundEnginePkg = wantedPkg?.takeIf { it.isNotBlank() }
                        ?: runCatching { instance.defaultEngine }.getOrNull()?.takeIf { it.isNotBlank() }
                }
                readyOk = ok
                return true
            }
            val instance = createTts(ctx, wantedPkg) { status ->
                var deferredResult: Boolean? = null
                var orphan: TextToSpeech? = null
                synchronized(stateLock) {
                    val inst = created
                    if (inst == null) {
                        earlyStatus = status
                    } else if (completeLocked(inst, status)) {
                        deferredResult = (status == TextToSpeech.SUCCESS)
                    } else {
                        orphan = inst
                        deferredResult = false
                    }
                }
                orphan?.let { runCatching { it.shutdown() } }
                deferredResult?.let { initReady.complete(it) }
            }
            var immediateResult: Boolean? = null
            var superseded = false
            synchronized(stateLock) {
                created = instance
                if (engineGen != gen) {
                    superseded = true
                    immediateResult = false
                } else {
                    tts = instance
                    val status = earlyStatus
                    if (status != null) {
                        if (completeLocked(instance, status)) {
                            immediateResult = (status == TextToSpeech.SUCCESS)
                        } else {
                            superseded = true
                            immediateResult = false
                        }
                    }
                }
            }
            if (superseded) {
                runCatching { instance.shutdown() }
            }
            immediateResult?.let { initReady.complete(it) }
        }

        fun init(context: Context) {
            val ctx = context.applicationContext
            appContext = ctx
            val wantedPkg = configuredDefaultSynth(ctx)
                ?: synchronized(stateLock) { tts }?.let { runCatching { it.defaultEngine }.getOrNull()?.takeIf { p -> p.isNotBlank() } }
            val shouldCreate = synchronized(stateLock) {
                val existing = tts
                if (existing == null) {
                    true
                } else {
                    val engineChanged = hasEngineChanged(wantedPkg, boundEnginePkg)
                    readyOk == false || needsRebind || engineChanged
                }
            }
            if (!shouldCreate) return
            // Never tear down an active engine mid-synthesis; defer to the next locked turn.
            if (lock.isLocked) {
                synchronized(stateLock) { needsRebind = true }
                return
            }
            createEngine(ctx, wantedPkg, resetPreview = true)
        }

        /** Rebinds both synthesis and preview engines so in-engine speaker/engine changes take effect immediately. */
        fun refresh(context: Context) {
            omitOnDone.reset()
            val ctx = context.applicationContext
            appContext = ctx
            val wantedPkg = configuredDefaultSynth(ctx)
                ?: synchronized(stateLock) { tts }?.let { runCatching { it.defaultEngine }.getOrNull()?.takeIf { p -> p.isNotBlank() } }
            if (lock.isLocked) {
                synchronized(stateLock) { needsRebind = true }
                resetPreviewEngine()
                return
            }
            createEngine(ctx, wantedPkg, resetPreview = true)
        }

        private suspend fun rebindEngine(): Boolean {
            val ctx = appContext ?: return false
            val wantedPkg = configuredDefaultSynth(ctx) ?: synchronized(stateLock) { boundEnginePkg }
            createEngine(ctx, wantedPkg, resetPreview = false)
            if (awaitReady(INIT_READY_TIMEOUT_MS)) return true
            // Explicit package binding can fail on OEM ROMs or stale tts_default_synth values;
            // fall back to the default system TextToSpeech constructor once.
            if (!wantedPkg.isNullOrBlank()) {
                createEngine(ctx, null, resetPreview = false)
                return awaitReady(INIT_READY_TIMEOUT_MS)
            }
            return false
        }

        private suspend fun awaitReady(timeoutMs: Long = INIT_READY_TIMEOUT_MS): Boolean {
            val deferred = synchronized(stateLock) { ready }
            return withTimeoutOrNull(timeoutMs) { deferred.await() } == true
        }

        /** Human-readable name of the phone's currently selected Android TTS engine (e.g. Samsung TTS, ColorOS/OnePlus TTS, MultiTTS). */
        fun defaultEngineLabel(): String? {
            val engine = synchronized(stateLock) { tts } ?: return null
            val pkg = appContext?.let { configuredDefaultSynth(it) }
                ?: boundEnginePkg?.takeIf { it.isNotBlank() }
                ?: runCatching { engine.defaultEngine }.getOrNull()?.takeIf { it.isNotBlank() }
            val engines = runCatching { engine.engines }.getOrNull().orEmpty()
            return engines.firstOrNull { it.name == pkg }?.label?.takeIf { it.isNotBlank() }
                ?: pkg?.substringAfterLast('.')?.takeIf { it.isNotBlank() }
        }

        private fun buildSystemDefaultVoice(engine: TextToSpeech, enumerated: List<SystemVoice>): SystemVoice {
            val defVoice = runCatching { engine.defaultVoice }.getOrNull()
            val label = defaultEngineLabel()
            val offline = !(defVoice?.isNetworkConnectionRequired ?: false)
            val defLocaleTag = defVoice?.locale?.let { SpokenLanguage.localeTag(it) }.orEmpty()
            return SystemVoice.systemDefault(engineLabel = label, isOffline = offline) { tag ->
                if (enumerated.any { it.speaks(tag) }) return@systemDefault true
                if (defLocaleTag.isNotEmpty() && SpokenLanguage.matches(defLocaleTag, tag)) return@systemDefault true
                val avail = runCatching { engine.isLanguageAvailable(SpokenLanguage.localeForTag(tag)) }
                    .getOrDefault(TextToSpeech.LANG_NOT_SUPPORTED)
                if (avail >= TextToSpeech.LANG_AVAILABLE) return@systemDefault true
                if (SpokenLanguage.voiceLanguages(tag).any { alt ->
                        runCatching { engine.isLanguageAvailable(Locale.forLanguageTag(alt)) }
                            .getOrDefault(TextToSpeech.LANG_NOT_SUPPORTED) >= TextToSpeech.LANG_AVAILABLE
                    }
                ) {
                    return@systemDefault true
                }
                // Some OEM / third-party TTS engines (e.g. MultiTTS, TTS Server, custom ROM wrappers)
                // report placeholder voices or LANG_NOT_SUPPORTED even though default synthesis works
                // for the phone's locale or routes internally without locale metadata.
                SpokenLanguage.matches(SpokenLanguage.localeTag(Locale.getDefault()), tag) ||
                    (enumerated.isEmpty() && defLocaleTag.isEmpty())
            }
        }

        private fun needsEngineRebindNow(): Boolean {
            val wantedPkg = appContext?.let { configuredDefaultSynth(it) }
            return synchronized(stateLock) {
                tts == null || readyOk == false || needsRebind || hasEngineChanged(wantedPkg, boundEnginePkg)
            }
        }

        suspend fun defaultSystemVoice(): SystemVoice? = withContext(Dispatchers.IO) {
            if (needsEngineRebindNow() && appContext != null) {
                lock.withLock {
                    if (needsEngineRebindNow()) rebindEngine()
                }
            }
            if (!awaitReady()) return@withContext null
            val engine = synchronized(stateLock) { tts } ?: return@withContext null
            val named = enumeratedVoices(engine)
            buildSystemDefaultVoice(engine, named)
        }

        private fun enumeratedVoices(engine: TextToSpeech): List<SystemVoice> {
            val defVoice = runCatching { engine.defaultVoice }.getOrNull()
            val raw = LinkedHashMap<String, Voice>()
            runCatching { engine.voices }.getOrNull().orEmpty().forEach { v ->
                if (v != null &&
                    v.locale != null &&
                    !v.name.isNullOrEmpty() &&
                    (v.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) != true || v.name == defVoice?.name)
                ) {
                    raw[v.name] = v
                }
            }
            if (defVoice != null && defVoice.locale != null && !defVoice.name.isNullOrEmpty() && defVoice.name !in raw) {
                raw[defVoice.name] = defVoice
            }
            return raw.values
                .sortedWith(
                    compareByDescending<Voice> { it.name == defVoice?.name }
                        .thenBy { SpokenLanguage.localeTag(it.locale) }
                        .thenBy { it.isNetworkConnectionRequired }
                        .thenBy { -it.quality }
                        .thenBy { it.name }
                )
                .let { all -> all.mapIndexed { i, v -> SystemVoice(v, all.take(i).count { it.locale == v.locale }) } }
        }

        suspend fun voices(): List<SystemVoice> = withContext(Dispatchers.IO) {
            if (needsEngineRebindNow() && appContext != null) {
                lock.withLock {
                    if (needsEngineRebindNow()) rebindEngine()
                }
            }
            if (!awaitReady()) return@withContext emptyList()
            val engine = synchronized(stateLock) { tts } ?: return@withContext emptyList()
            val named = enumeratedVoices(engine)
            val def = buildSystemDefaultVoice(engine, named)
            listOf(def) + named
        }

        internal enum class DefaultVoiceAction { UseUntouchedDefault, SetLanguage }

        internal fun decideDefaultAction(
            requestedTag: String,
            defaultVoiceLocaleTag: String?,
            deviceLocaleTag: String,
            hasExplicitVoiceForTag: Boolean,
            languageAvailable: Boolean,
        ): DefaultVoiceAction {
            val tag = SpokenLanguage.normalizeTag(requestedTag)
            if (tag.isEmpty()) return DefaultVoiceAction.UseUntouchedDefault
            val def = defaultVoiceLocaleTag?.let(SpokenLanguage::normalizeTag)?.ifEmpty { null }
            if (def != null) {
                val compatible = if (SpokenLanguage.isCantonese(tag)) {
                    SpokenLanguage.isCantonese(def)
                } else {
                    SpokenLanguage.matches(def, tag)
                }
                if (compatible) return DefaultVoiceAction.UseUntouchedDefault
                return if (hasExplicitVoiceForTag || (languageAvailable && !SpokenLanguage.matches(deviceLocaleTag, tag))) {
                    DefaultVoiceAction.SetLanguage
                } else {
                    DefaultVoiceAction.UseUntouchedDefault
                }
            }
            if (SpokenLanguage.matches(deviceLocaleTag, tag)) {
                return DefaultVoiceAction.UseUntouchedDefault
            }
            return if (hasExplicitVoiceForTag || languageAvailable) {
                DefaultVoiceAction.SetLanguage
            } else {
                DefaultVoiceAction.UseUntouchedDefault
            }
        }

        /** One cache per TTS client. A rejected request must never reuse the previous voice. */
        internal class VoiceSelection {
            private var lastRequest: String? = null
            var mutated: Boolean = false
                private set

            fun needsFreshClientForDefault(request: String): Boolean =
                mutated && request != lastRequest

            fun markMutated() {
                mutated = true
            }

            fun select(request: String, apply: (fresh: Boolean) -> Boolean): Boolean {
                if (request == lastRequest) return true
                val success = apply(lastRequest == null)
                if (success) lastRequest = request
                return success
            }
        }

        private fun selectionRequestKey(voice: Voice?, language: String): String {
            val tag = SpokenLanguage.normalizeTag(language)
            return voice?.let { "voice:${it.name}" } ?: "default:$tag"
        }

        private fun applyVoiceOrLanguage(
            engine: TextToSpeech, selection: VoiceSelection, voice: Voice?, language: String,
        ): Boolean = runCatching {
            val tag = SpokenLanguage.normalizeTag(language)
            val request = selectionRequestKey(voice, language)
            selection.select(request) { fresh ->
                if (voice != null) {
                    val ok = engine.setVoice(voice) == TextToSpeech.SUCCESS
                    if (ok) selection.markMutated()
                    return@select ok
                }
                val default = runCatching { engine.defaultVoice }.getOrNull()
                val defLocaleTag = default?.locale?.let(SpokenLanguage::localeTag)?.takeIf { it.isNotEmpty() }
                val deviceLocaleTag = SpokenLanguage.localeTag(Locale.getDefault())
                val hasExplicitVoice = if (tag.isEmpty()) {
                    false
                } else {
                    runCatching { engine.voices }.getOrNull().orEmpty().any { v ->
                        v != null &&
                            v.locale != null &&
                            (v.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) != true || v.name == default?.name) &&
                            if (SpokenLanguage.isCantonese(tag)) SpokenLanguage.isCantonese(SpokenLanguage.localeTag(v.locale))
                            else SpokenLanguage.matches(SpokenLanguage.localeTag(v.locale), tag)
                    }
                }
                val languageAvailable = if (tag.isEmpty()) {
                    false
                } else {
                    runCatching { engine.isLanguageAvailable(SpokenLanguage.localeForTag(tag)) }
                        .getOrDefault(TextToSpeech.LANG_NOT_SUPPORTED) >= TextToSpeech.LANG_AVAILABLE
                }
                when (decideDefaultAction(tag, defLocaleTag, deviceLocaleTag, hasExplicitVoice, languageAvailable)) {
                    DefaultVoiceAction.UseUntouchedDefault -> {
                        // A clean (unmutated) TextToSpeech client already uses the phone's exact
                        // system default engine + voice (e.g. Xiaomi XiaoAi, MultiTTS, WanLung).
                        if (!selection.mutated) true
                        else if (default != null && engine.setVoice(default) == TextToSpeech.SUCCESS) {
                            selection.markMutated()
                            true
                        } else {
                            fresh
                        }
                    }
                    DefaultVoiceAction.SetLanguage -> {
                        val res = engine.setLanguage(SpokenLanguage.localeForTag(tag))
                        if (res >= TextToSpeech.LANG_AVAILABLE) {
                            selection.markMutated()
                            true
                        } else {
                            // If the client is untouched and the third-party engine ignores setLanguage,
                            // fall through to its default synthesis instead of hard-failing.
                            !selection.mutated
                        }
                    }
                }
            }
        }.getOrDefault(false)

        /** Android uses percentages for the pitch and speed saved in system TTS settings. */
        private fun systemScale(setting: String): Float {
            val resolver = appContext?.contentResolver ?: return 1f
            val percent = runCatching { Settings.Secure.getInt(resolver, setting, 100) }.getOrDefault(100)
            return if (percent > 0) percent / 100f else 1f
        }

        private fun applyRenderParamsLocked(
            engine: TextToSpeech,
            speechRate: Float,
            speechPitch: Float,
        ) {
            if (appliedRate != speechRate &&
                engine.setSpeechRate(speechRate * systemScale("tts_default_rate")) == TextToSpeech.SUCCESS
            ) {
                appliedRate = speechRate
            }
            if (appliedPitch != speechPitch &&
                engine.setPitch(speechPitch * systemScale("tts_default_pitch")) == TextToSpeech.SUCCESS
            ) {
                appliedPitch = speechPitch
            }
        }

        private fun ensureSynthesisListenerLocked(engine: TextToSpeech) {
            if (listenerBoundEngine === engine) return
            engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    cur.lastActivityMs = SystemClock.elapsedRealtime()
                }
                override fun onBeginSynthesis(utteranceId: String?, sampleRateInHz: Int, audioFormat: Int, channelCount: Int) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    synchronized(cur.outLock) {
                        cur.rate = sampleRateInHz
                        cur.format = audioFormat
                        cur.channels = maxOf(1, channelCount)
                    }
                    cur.lastActivityMs = SystemClock.elapsedRealtime()
                }
                override fun onAudioAvailable(utteranceId: String?, audio: ByteArray) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    synchronized(cur.outLock) {
                        cur.out.write(audio)
                    }
                    cur.audioBytes += audio.size
                    cur.lastActivityMs = SystemClock.elapsedRealtime()
                }
                override fun onDone(utteranceId: String?) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    cur.lastActivityMs = SystemClock.elapsedRealtime()
                    cur.done.complete(AttemptOutcome.Done)
                }
                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    cur.done.complete(AttemptOutcome.Error(null))
                }
                override fun onError(utteranceId: String?, errorCode: Int) {
                    val cur = activeAttempt ?: return
                    if (cur.id != utteranceId) return
                    cur.done.complete(AttemptOutcome.Error(errorCode))
                }
                override fun onStop(utteranceId: String?, interrupted: Boolean) {
                    val cur = activeAttempt ?: return
                    if (cur.id == utteranceId && !cur.done.isCompleted) {
                        cur.done.complete(AttemptOutcome.Stopped(interrupted))
                    }
                }
            })
            listenerBoundEngine = engine
        }

        private suspend fun synthesizeOnceLocked(
            engine: TextToSpeech,
            text: String,
            voice: Voice?,
            language: String,
            speechRate: Float,
            speechPitch: Float,
            streamIdleTimeoutMs: Long,
        ): ChunkResult {
            val id = UUID.randomUUID().toString()
            val file = File(cache, "$id.wav")
            val attempt = SynthesisAttempt(id, file)
            ensureSynthesisListenerLocked(engine)
            activeAttempt = attempt
            val startedAtMs = SystemClock.elapsedRealtime()
            var cancelled = false
            try {
                if (!applyVoiceOrLanguage(engine, renderSelection, voice, language)) {
                    // Third-party dynamic TTS engines can invalidate a saved Voice handle across rebinds;
                    // fall back to the engine's default voice for this language before failing playback.
                    if (voice == null || !applyVoiceOrLanguage(engine, renderSelection, null, language)) {
                        return ChunkResult.Failed(t("你之前选的声音当前不可用或不支持这一章语言，请重新选择声音"))
                    }
                }
                applyRenderParamsLocked(engine, speechRate, speechPitch)
                val params = Bundle().apply {
                    putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
                }
                if (engine.synthesizeToFile(text, params, file, id) == TextToSpeech.ERROR) {
                    return ChunkResult.Failed(t("系统语音启动失败，请稍后重试或切换其他声音"))
                }
                var outcome: AttemptOutcome? = null
                var lastFileLen = 0L
                while (outcome == null) {
                    outcome = withTimeoutOrNull(POLL_INTERVAL_MS) { attempt.done.await() }
                    if (outcome != null) break
                    val now = SystemClock.elapsedRealtime()
                    val fileLen = runCatching { file.length() }.getOrDefault(0L)
                    if (fileLen > WAV_HEADER_BYTES && fileLen != lastFileLen) {
                        lastFileLen = fileLen
                        attempt.lastActivityMs = now
                    }
                    val hasAudio = attempt.audioBytes > 0 || lastFileLen > WAV_HEADER_BYTES
                    val status = synthesisWaitStatus(
                        elapsedMs = now - startedAtMs,
                        idleMs = now - attempt.lastActivityMs,
                        hasAudio = hasAudio,
                        textLength = text.length,
                        streamIdleTimeoutMs = streamIdleTimeoutMs,
                    )
                    if (status == SynthesisWaitStatus.Stalled) {
                        val partial = if (hasAudio) {
                            pickBestSpeech(wav(file), attempt.snapshotStream())
                        } else null
                        return ChunkResult.Stalled(partial)
                    }
                }
                return when (val resolved = outcome ?: return ChunkResult.Stalled(null)) {
                    AttemptOutcome.Done -> {
                        val speech = pickBestSpeech(wav(file), attempt.snapshotStream())
                        if (speech != null && speech.samples.isNotEmpty()) ChunkResult.Ok(speech) else ChunkResult.Empty
                    }
                    is AttemptOutcome.Error -> {
                        ChunkResult.Failed(t("系统语音合成失败，请稍后重试或切换其他声音"))
                    }
                    is AttemptOutcome.Stopped -> ChunkResult.Failed(t("系统语音合成失败，请稍后重试或切换其他声音"))
                }
            } catch (e: CancellationException) {
                cancelled = true
                throw e
            } finally {
                if (activeAttempt === attempt) activeAttempt = null
                if (!attempt.done.isCompleted) {
                    runCatching { engine.stop() }
                    if (cancelled) lastCancelledStopAtMs = SystemClock.elapsedRealtime()
                }
                runCatching { file.delete() }
            }
        }

        private suspend fun renderChunkLocked(
            text: String,
            voice: Voice?,
            language: String,
            speechRate: Float,
            speechPitch: Float,
        ): Speech? {
            if (lastCancelledStopAtMs > 0L) {
                val sinceStop = SystemClock.elapsedRealtime() - lastCancelledStopAtMs
                if (sinceStop in 0 until CANCEL_SETTLE_MS) delay(CANCEL_SETTLE_MS - sinceStop)
                lastCancelledStopAtMs = 0L
            }
            var lastError: String? = null
            for (attemptIdx in 0..1) {
                val ctx = appContext
                val wantedPkg = ctx?.let { configuredDefaultSynth(it) }
                val requestKey = selectionRequestKey(voice, language)
                val shouldRebindNow = synchronized(stateLock) {
                    tts == null ||
                        readyOk == false ||
                        needsRebind ||
                        hasEngineChanged(wantedPkg, boundEnginePkg) ||
                        (voice == null && renderSelection.needsFreshClientForDefault(requestKey))
                }
                if (shouldRebindNow) {
                    if (!rebindEngine()) {
                        needsRebind = true
                        if (attemptIdx == 0) continue
                        throw Failure(t("本机系统语音尚未就绪，请稍后重试"))
                    }
                } else if (!awaitReady()) {
                    needsRebind = true
                    if (attemptIdx == 0 && rebindEngine()) {
                        // Freshly rebound; proceed with attempt 0.
                    } else if (attemptIdx == 0) {
                        continue
                    } else {
                        throw Failure(t("本机系统语音尚未就绪，请稍后重试"))
                    }
                }
                val engine = synchronized(stateLock) { tts }
                    ?: if (attemptIdx == 0 && rebindEngine()) synchronized(stateLock) { tts } else null
                if (engine == null) {
                    needsRebind = true
                    if (attemptIdx == 0) continue
                    throw Failure(t("本机系统语音尚未就绪，请稍后重试"))
                }
                val activeEnginePkg = synchronized(stateLock) { boundEnginePkg } ?: wantedPkg
                val idleTimeoutMs = omitOnDone.streamIdleTimeoutMs(activeEnginePkg)
                when (val result = synthesizeOnceLocked(engine, text, voice, language, speechRate, speechPitch, idleTimeoutMs)) {
                    is ChunkResult.Ok -> {
                        omitOnDone.recordNormalCompletion()
                        needsRebind = false
                        return result.speech
                    }
                    ChunkResult.Empty -> {
                        if (attemptIdx == 0 && text.any { it.isLetterOrDigit() }) {
                            needsRebind = true
                            rebindEngine()
                            continue
                        }
                        return null
                    }
                    is ChunkResult.Stalled -> {
                        if (result.partial != null && omitOnDone.isConfirmed(activeEnginePkg)) {
                            // Engine already proved it streams complete audio without firing onDone;
                            // accept directly without discarding audio or rebinding on every sentence.
                            needsRebind = false
                            return result.partial
                        }
                        if (attemptIdx == 0) {
                            needsRebind = true
                            rebindEngine()
                            continue
                        }
                        if (result.partial != null) {
                            // Engine streamed usable PCM but omitted onDone even after rebind; keep reading instead of hanging.
                            omitOnDone.recordPartialAfterRetry(activeEnginePkg)
                            needsRebind = false
                            return result.partial
                        }
                        needsRebind = true
                        lastError = t("系统语音合成超时，请重试或切换其他声音")
                    }
                    is ChunkResult.Failed -> {
                        needsRebind = true
                        lastError = result.message
                        if (attemptIdx == 0) {
                            rebindEngine()
                            continue
                        }
                    }
                }
            }
            throw Failure(lastError ?: t("系统语音合成失败，请稍后重试或切换其他声音"))
        }

        suspend fun render(
            text: String,
            voice: Voice?,
            language: String = "",
            speechRate: Float = 1f,
            speechPitch: Float = 1f,
        ): Speech? = withContext(Dispatchers.IO) {
            val chunks = splitForSystemTts(text)
            if (chunks.isEmpty()) return@withContext null
            lock.withLock {
                if (chunks.size == 1) {
                    return@withLock renderChunkLocked(chunks[0], voice, language, speechRate, speechPitch)
                }
                val parts = ArrayList<Speech>(chunks.size)
                for (chunk in chunks) {
                    renderChunkLocked(chunk, voice, language, speechRate, speechPitch)?.let { parts += it }
                }
                concatSpeeches(parts)
            }
        }

        /** A PCM / IEEE-float WAV file's samples (downmixed to mono if multi-channel). */
        fun wav(file: File): Speech? {
            val b = runCatching { file.readBytes() }.getOrNull() ?: return null
            if (b.size < 44 || String(b, 0, 4) != "RIFF") return null
            val buf = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN)
            var i = 12
            var audioFmt = 1
            var rate = 0
            var bits = 16
            var channels = 1
            while (i + 8 <= b.size) {
                val tag = String(b, i, 4)
                val size = buf.getInt(i + 4)
                if (tag != "data" && size < 0) return null
                if (tag == "fmt " && i + 24 <= b.size) {
                    audioFmt = buf.getShort(i + 8).toInt() and 0xffff
                    channels = maxOf(1, buf.getShort(i + 10).toInt())
                    rate = buf.getInt(i + 12)
                    bits = buf.getShort(i + 22).toInt()
                } else if (tag == "data" && rate > 0) {
                    val remaining = b.size - i - 8
                    val bytesAvailable = if (size <= 0) remaining else minOf(size, remaining)
                    if (bytesAvailable <= 0) return null
                    val dataStart = i + 8
                    val s = when {
                        bits == 16 && (audioFmt == 1 || audioFmt == 0xfffe) -> {
                            val frames = (bytesAvailable / 2) / channels
                            if (frames <= 0) return null
                            if (channels == 1) {
                                ShortArray(frames) { buf.getShort(dataStart + it * 2) }
                            } else {
                                ShortArray(frames) { f ->
                                    var sum = 0
                                    val base = dataStart + f * channels * 2
                                    for (c in 0 until channels) sum += buf.getShort(base + c * 2)
                                    (sum / channels).toShort()
                                }
                            }
                        }
                        bits == 8 && audioFmt == 1 -> {
                            val frames = bytesAvailable / channels
                            if (frames <= 0) return null
                            ShortArray(frames) { f ->
                                var sum = 0
                                val base = dataStart + f * channels
                                for (c in 0 until channels) sum += ((b[base + c].toInt() and 0xff) - 128) shl 8
                                (sum / channels).toShort()
                            }
                        }
                        bits == 32 && audioFmt == 3 -> {
                            val frames = (bytesAvailable / 4) / channels
                            if (frames <= 0) return null
                            ShortArray(frames) { f ->
                                var sum = 0f
                                val base = dataStart + f * channels * 4
                                for (c in 0 until channels) {
                                    val v = buf.getFloat(base + c * 4)
                                    sum += if (v.isFinite()) v.coerceIn(-1f, 1f) else 0f
                                }
                                ((sum / channels).coerceIn(-1f, 1f) * 32767f).toInt().toShort()
                            }
                        }
                        else -> return null
                    }
                    return Speech(s, rate)
                }
                val step = 8 + size + (size and 1)
                if (step <= 0) return null
                i += step
            }
            return null
        }

        /** 16-bit mono samples; 8-bit, float, and multi-channel streams are converted. */
        internal fun pcm(bytes: ByteArray, rate: Int, format: Int, channels: Int = 1): Speech? {
            if (rate <= 0 || bytes.isEmpty()) return null
            val ch = maxOf(1, channels)
            val interleaved = when (format) {
                android.media.AudioFormat.ENCODING_PCM_8BIT -> ShortArray(bytes.size) { ((bytes[it].toInt() and 0xff) - 128 shl 8).toShort() }
                android.media.AudioFormat.ENCODING_PCM_FLOAT -> {
                    val f = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                    ShortArray(f.remaining()) { (f.get(it).coerceIn(-1f, 1f) * 32767).toInt().toShort() }
                }
                else -> {
                    val s = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                    ShortArray(s.remaining()).also { s.get(it) }
                }
            }
            if (interleaved.isEmpty()) return null
            val samples = if (ch == 1) {
                interleaved
            } else {
                val frames = interleaved.size / ch
                if (frames <= 0) return null
                ShortArray(frames) { f ->
                    var sum = 0
                    val base = f * ch
                    for (c in 0 until ch) sum += interleaved[base + c]
                    (sum / ch).toShort()
                }
            }
            return if (samples.isEmpty()) null else Speech(samples, rate)
        }

        private fun finishPreview(token: Long) {
            val done: (() -> Unit)?
            val trackToRelease: AudioTrack?
            val writerToStop: Thread?
            synchronized(previewLock) {
                if (previewToken != token) return
                previewToken++
                pendingTtsPreview = null
                previewEndWatch?.let { previewMain.removeCallbacks(it) }
                previewEndWatch = null
                done = previewOnDone
                previewOnDone = null
                writerToStop = previewWriter
                previewWriter = null
                trackToRelease = previewTrack
                previewTrack = null
            }
            writerToStop?.interrupt()
            trackToRelease?.runCatching {
                pause()
                flush()
                stop()
                release()
            }
            done?.let { cb ->
                if (Looper.myLooper() == Looper.getMainLooper()) cb()
                else previewMain.post(cb)
            }
        }

        /** Stops what 试听 is saying without touching the synthesis TTS engine used by playback. */
        fun stopPreview() {
            val done: (() -> Unit)?
            val trackToRelease: AudioTrack?
            val writerToStop: Thread?
            synchronized(previewLock) {
                previewToken++
                pendingTtsPreview = null
                previewEndWatch?.let { previewMain.removeCallbacks(it) }
                previewEndWatch = null
                done = previewOnDone
                previewOnDone = null
                runCatching { previewTts?.stop() }
                writerToStop = previewWriter
                previewWriter = null
                trackToRelease = previewTrack
                previewTrack = null
            }
            writerToStop?.interrupt()
            trackToRelease?.runCatching {
                pause()
                flush()
                stop()
                release()
            }
            done?.let { cb ->
                if (Looper.myLooper() == Looper.getMainLooper()) cb()
                else previewMain.post(cb)
            }
        }

        /** Plays a cloud or rendered clip once for 试听 via `MODE_STREAM` (avoids OEM `MODE_STATIC` buffer failures). */
        fun preview(s: Speech, onComplete: (() -> Unit)? = null): Boolean {
            stopPreview()
            if (s.samples.isEmpty() || s.rate <= 0) return false
            val minBuf = AudioTrack.getMinBufferSize(s.rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (minBuf <= 0) return false
            val halfSecEven = (s.rate + 1) and 1.inv() // 16-bit mono = 2 bytes/frame; frame-aligned
            val track = runCatching {
                AudioTrack.Builder()
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(s.rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setBufferSizeInBytes(maxOf(minBuf, halfSecEven))
                    .build()
            }.getOrNull() ?: return false
            if (track.state != AudioTrack.STATE_INITIALIZED) {
                runCatching { track.release() }
                return false
            }
            val durationMs = maxOf(150L, (s.samples.size.toLong() * 1000L) / s.rate)
            val token: Long
            synchronized(previewLock) {
                token = previewToken
                val endWatch = Runnable { finishPreview(token) }
                previewOnDone = onComplete
                previewTrack = track
                previewEndWatch = endWatch
                previewMain.postDelayed(endWatch, durationMs + 1_500L)
            }
            val started = runCatching {
                track.play()
                val writer = Thread({
                    try {
                        val samples = s.samples
                        var off = 0
                        while (off < samples.size && !Thread.currentThread().isInterrupted) {
                            val chunk = minOf(4096, samples.size - off)
                            val n = track.write(samples, off, chunk)
                            if (n < 0) break
                            off += n
                        }
                        if (!Thread.currentThread().isInterrupted) {
                            val deadline = System.currentTimeMillis() + durationMs + 400L
                            while (!Thread.currentThread().isInterrupted && System.currentTimeMillis() < deadline) {
                                val head = runCatching { track.playbackHeadPosition.toLong() and 0xffffffffL }.getOrDefault(samples.size.toLong())
                                if (head >= samples.size) break
                                Thread.sleep(25)
                            }
                        }
                    } catch (_: InterruptedException) {
                    } catch (_: Throwable) {
                    } finally {
                        finishPreview(token)
                    }
                }, "yuyue-preview-audio").apply { isDaemon = true }
                synchronized(previewLock) {
                    if (previewToken == token) {
                        previewWriter = writer
                        writer.start()
                    }
                }
                true
            }.getOrDefault(false)
            if (!started) {
                finishPreview(token)
                return false
            }
            return true
        }

        private fun speakPreview(engine: TextToSpeech, token: Long, voice: Voice?, language: String, text: String): Boolean {
            val utteranceId = "preview-$token"
            return synchronized(previewLock) {
                if (previewToken != token || previewTts !== engine) return false
                runCatching {
                    engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(id: String?) {}
                        override fun onDone(id: String?) {
                            if (id == utteranceId) finishPreview(token)
                        }
                        @Deprecated("Deprecated in Java")
                        override fun onError(id: String?) {
                            if (id == utteranceId) finishPreview(token)
                        }
                        override fun onError(id: String?, errorCode: Int) {
                            if (id == utteranceId) finishPreview(token)
                        }
                        override fun onStop(id: String?, interrupted: Boolean) {
                            if (id == utteranceId) finishPreview(token)
                        }
                    })
                    if (!applyVoiceOrLanguage(engine, previewSelection, voice, language)) return false
                    val params = Bundle().apply {
                        putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, utteranceId)
                    }
                    engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, utteranceId) == TextToSpeech.SUCCESS
                }.getOrDefault(false)
            }
        }

        /** Says a few words straight away, for 试听, on a dedicated TTS engine so active playback is never interrupted. */
        fun preview(voice: Voice?, text: String, language: String = "", onComplete: (() -> Unit)? = null): Boolean {
            stopPreview()
            val ctx = appContext ?: return false
            if (readyOk == false) return false
            val wantedPkg = configuredDefaultSynth(ctx)
                ?: runCatching { previewTts?.defaultEngine ?: synchronized(stateLock) { tts }?.defaultEngine }.getOrNull()?.takeIf { it.isNotBlank() }
                ?: boundEnginePkg
            val token: Long
            val readyEngine: TextToSpeech?
            val requestKey = selectionRequestKey(voice, language)
            synchronized(previewLock) {
                token = previewToken
                previewOnDone = onComplete
                val existing = previewTts
                val engineChanged = hasEngineChanged(wantedPkg, previewEnginePkg)
                val needsCleanDefault = voice == null && previewSelection.needsFreshClientForDefault(requestKey)
                if (existing != null && previewReadyOk == true && !engineChanged && !needsCleanDefault) {
                    readyEngine = existing
                } else {
                    readyEngine = null
                    pendingTtsPreview = PendingPreview(token, voice, language, text)
                    if (existing == null || previewReadyOk == false || engineChanged || needsCleanDefault) {
                        runCatching { existing?.shutdown() }
                        previewTts = null
                        previewReadyOk = null
                        previewSelection = VoiceSelection()
                        previewEnginePkg = wantedPkg
                        var created: TextToSpeech? = null
                        var earlyStatus: Int? = null
                        fun handleInit(instance: TextToSpeech, status: Int) {
                            val ok = status == TextToSpeech.SUCCESS
                            var pending: PendingPreview? = null
                            var engineToUse: TextToSpeech? = null
                            synchronized(previewLock) {
                                if (previewTts !== instance) {
                                    runCatching { instance.shutdown() }
                                    return
                                }
                                previewReadyOk = ok
                                if (ok) {
                                    previewEnginePkg = wantedPkg?.takeIf { it.isNotBlank() }
                                        ?: runCatching { instance.defaultEngine }.getOrNull()?.takeIf { it.isNotBlank() }
                                }
                                pending = pendingTtsPreview
                                pendingTtsPreview = null
                                engineToUse = instance
                            }
                            val req = pending ?: return
                            if (ok && engineToUse != null) {
                                if (!speakPreview(engineToUse, req.token, req.voice, req.language, req.text)) {
                                    finishPreview(req.token)
                                }
                            } else {
                                finishPreview(req.token)
                            }
                        }
                        val instance = createTts(ctx, wantedPkg) { status ->
                            val inst = synchronized(previewLock) {
                                if (created == null) {
                                    earlyStatus = status
                                    null
                                } else created
                            }
                            if (inst != null) handleInit(inst, status)
                        }
                        val immediateStatus = synchronized(previewLock) {
                            created = instance
                            previewTts = instance
                            earlyStatus
                        }
                        if (immediateStatus != null) {
                            previewMain.post { handleInit(instance, immediateStatus) }
                        }
                    }
                }
            }
            if (readyEngine != null) {
                val ok = speakPreview(readyEngine, token, voice, language, text)
                if (!ok) {
                    finishPreview(token)
                    return false
                }
            }
            return true
        }

        internal fun ttsSettingsActions(): List<String> = listOf(
            "com.android.settings.TTS_SETTINGS",
            Settings.ACTION_ACCESSIBILITY_SETTINGS,
            Settings.ACTION_SETTINGS,
        )

        /**
         * Opens Android's visible system TTS settings (choose Samsung / OnePlus / Xiaomi / MultiTTS /
         * Google TTS and manage voice data). Avoids `ACTION_INSTALL_TTS_DATA` as the primary intent
         * because OEM stubs and offline Google TTS resolve it with a no-UI trampoline that immediately
         * calls `finish()`, leaving the user with no visible navigation.
         */
        fun openTtsSettings(context: Context): Boolean {
            val flags = Intent.FLAG_ACTIVITY_NEW_TASK
            return ttsSettingsActions().any { action ->
                runCatching { context.startActivity(Intent(action).addFlags(flags)) }.isSuccess
            }
        }

        /** Opens system TTS settings (visible page) so the user can switch engines or download voice data. */
        fun openSettings(context: Context): Boolean = openTtsSettings(context)
    }

    fun preview(text: String, language: String = "", onComplete: (() -> Unit)? = null): Boolean =
        Engine.preview(voice, text, language, onComplete)
}

/** Every voice to choose from: built-in & book cards, cloned voices, cloud voices, and system voices. */
object Voices {
    internal fun cardMatchesTag(cardLang: String, tag: String): Boolean {
        if (!CardVoice.speaksLanguage(tag)) return false
        val c = cardLang.lowercase()
        val t = tag.replace('_', '-').lowercase()
        return when {
            c.startsWith("en") -> t == "en" || t.startsWith("en-")
            c.startsWith("zh") -> t == "zh" || t.startsWith("zh-") || t == "cmn"
            else -> SpokenLanguage.matches(cardLang, tag)
        }
    }

    internal fun sortBuiltinCards(cards: List<uniffi.yuyue_core.VoiceCard>, tag: String): List<uniffi.yuyue_core.VoiceCard> {
        val primaryId = if (tag.lowercase().startsWith("en")) "card.b.33" else "card.b.01"
        return cards
            .filter { cardMatchesTag(it.lang, tag) }
            .sortedWith(
                compareByDescending<uniffi.yuyue_core.VoiceCard> { it.id == primaryId }
                    .thenByDescending { it.narrator }
                    .thenBy { it.id }
            )
    }

    internal fun pickDefaultNarrator(cards: List<uniffi.yuyue_core.VoiceCard>, tag: String): uniffi.yuyue_core.VoiceCard? =
        sortBuiltinCards(cards, tag).firstOrNull()

    fun recommendedCards(core: uniffi.yuyue_core.YuyueCore, dataDir: File, tag: String): List<uniffi.yuyue_core.VoiceCard> {
        val _unused = core to dataDir
        if (!CardVoice.speaksLanguage(tag)) return emptyList()
        return emptyList()
    }

    /** Default narrator voice when Pokka, Mili, NeuTTS, or Kokoro is ready. */
    fun defaultNarrator(tag: String): BookVoice? {
        PokkaModel.defaultNarrator(tag)?.let { return it }
        MiliModel.defaultNarrator(tag)?.let { return it }
        NeuTtsModel.defaultNarrator(tag)?.let { return it }
        if (!CardVoice.speaksLanguage(tag)) return null
        return KokoroModel.defaultNarrator(tag)
    }

    suspend fun all(tag: String, bookID: String? = null): List<BookVoice> {
        val _book = bookID
        val app = runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
        val mili = if (app != null && MiliModel.canRun(app.library.dataDir)) {
            MiliModel.voices(app.library.dataDir, tag)
        } else emptyList()
        val pokka = if (app != null && PokkaModel.canRun(app.library.dataDir)) {
            PokkaModel.voices(app.library.dataDir, tag)
        } else emptyList()
        val pokkaClones = if (app != null && PokkaModel.canRun(app.library.dataDir)) {
            runCatching { app.library.core.cardsCloned() }.getOrDefault(emptyList())
                .mapNotNull { card -> ClonedVoices.resolvePokkaVoice(card.id, card.name, card.lang) }
                .filter { it.speaks(tag) }
        } else emptyList()
        val neutts = if (app != null && NeuTtsModel.canRun(app.library.dataDir)) {
            NeuTtsModel.voices(app.library.dataDir, tag)
        } else emptyList()
        val kokoro = if (app != null && KokoroModel.canRun(app.library.dataDir)) {
            KokoroModel.voices(app.library.core, app.library.dataDir, tag)
        } else emptyList()
        val sys = SystemVoice.Engine.voices()
            .filter { it.speaks(tag) }
            .sortedWith(compareByDescending<SystemVoice> { it.isSystemDefault }.thenByDescending { it.isOffline })
        val cloud = CloudVoice.all().filter { it.speaks(tag) }
        return mili + pokka + pokkaClones + neutts + kokoro + cloud + sys
    }

    suspend fun find(id: String, bookID: String? = null): BookVoice? {
        val app = runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
        return when {
            id.startsWith("mili.") -> {
                if (app == null) null
                else MiliModel.find(app.library.dataDir, id)
            }
            id.startsWith("pokka.") -> {
                if (app == null) null
                else PokkaModel.find(app.library.dataDir, id)
            }
            id.startsWith("neutts.") -> {
                if (app == null) null
                else NeuTtsModel.find(app.library.dataDir, id)
            }
            id.startsWith("kokoro.") -> {
                if (app == null || !KokoroModel.canRun(app.library.dataDir)) null
                else KokoroModel.voices(app.library.core, app.library.dataDir).firstOrNull { it.id == id }
            }
            id.startsWith("card.") -> {
                app?.library?.core?.cardFind(bookID, id)?.let { CardVoice(it, bookID) }
            }
            id.startsWith("cloned.") -> {
                val card = app?.library?.core?.cardFind(null, id)
                val metaVoice = ClonedVoices.find(id)
                ClonedVoices.resolvePokkaVoice(
                    id = id,
                    name = card?.name ?: metaVoice?.name ?: id,
                    lang = card?.lang ?: "zh",
                )?.let { return it }
                metaVoice?.takeIf { it.isReady }?.let { return it }
                if (card != null) return CardVoice(card)
                metaVoice
            }
            id.startsWith("cloud.") -> CloudVoice.all().firstOrNull { it.id == id }
            id == SystemVoice.DEFAULT_ID -> SystemVoice.Engine.defaultSystemVoice()
            else -> SystemVoice.Engine.voices().firstOrNull { it.id == id }
        }
    }

    /** System voice for `tag`: prefers the phone's configured system default TTS when it speaks `tag`. */
    suspend fun systemBest(tag: String): SystemVoice? {
        val voices = SystemVoice.Engine.voices()
        voices.firstOrNull { it.isSystemDefault && it.speaks(tag) }?.let { return it }
        for (lang in SpokenLanguage.voiceLanguages(tag)) {
            voices.firstOrNull { v ->
                !v.isSystemDefault && v.isOffline && v.localeTag?.let { SpokenLanguage.matchesPreferredLanguage(it, lang) } == true
            }?.let { return it }
        }
        return voices.firstOrNull { it.speaks(tag) }
    }

    internal fun hasInternet(): Boolean {
        val ctx = runCatching { app.yuyue.YuyueApp.instance }.getOrNull() ?: return true
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    /** The best voice for text in `tag`: Kokoro / LiveVoice narrator -> keyless Free online (when online) -> system fallback. */
    suspend fun best(tag: String): BookVoice? {
        defaultNarrator(tag)?.let { return it }
        val online = hasInternet()
        if (!online) {
            systemBest(tag)?.let { return it }
        }
        val freeList = CloudVoice.all().filter { it.provider == CloudVoice.Provider.Free && it.speaks(tag) }
        if (freeList.isNotEmpty()) {
            val lower = tag.lowercase()
            val preferred = when {
                lower.startsWith("en-gb") -> "cloud.free.en_uk"
                lower.startsWith("en") -> "cloud.free.en_us"
                else -> "cloud.free.zh_baidu"
            }
            return freeList.firstOrNull { it.id == preferred } ?: freeList.first()
        }
        return systemBest(tag)
    }

    fun title(v: BookVoice) = listOfNotNull(v.name, v.qualityName).joinToString(" · ")
}
