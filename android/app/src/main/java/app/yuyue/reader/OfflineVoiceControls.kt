package app.yuyue.reader

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.PlaybackParams
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.key
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.text.TextLayoutResult
import uniffi.yuyue_core.captionTokenTimings
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import app.yuyue.YuyueApp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.library.Library
import app.yuyue.podcast.PodcastFormat
import app.yuyue.speech.CohereListener
import app.yuyue.speech.Listener
import app.yuyue.speech.Player
import app.yuyue.speech.SystemVoice
import app.yuyue.speech.Voices
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.AsrTranscriptStyle
import uniffi.yuyue_core.ShadowToken
import uniffi.yuyue_core.ShadowTokenKind
import uniffi.yuyue_core.ShadowingReport
import uniffi.yuyue_core.evaluateShadowing
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.sin
import kotlin.math.abs
import kotlin.math.roundToInt

/** Central entry-point switch for the oral shadowing UI. */
internal const val SHADOWING_FEATURE_ENABLED = true

/**
 * 离线语音输入按钮（Clean 纯净模式）：用于「写想法」与「书伴提问」，
 * 点击录音、再点或停顿自动结束，用本机 Cohere 2.0（自动去除“嗯、啊”与口吃重复）或 SenseVoice 转为文字插入。
 */
@Composable
fun OfflineVoiceMicButton(
    dataDir: File = YuyueApp.instance.library.dataDir,
    language: String = "auto",
    compact: Boolean = false,
    onInsert: (String) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var recorder by remember { mutableStateOf<VoiceSampleRecorder?>(null) }
    var recording by remember { mutableStateOf(false) }
    var processing by remember { mutableStateOf(false) }
    var hint by remember { mutableStateOf<String?>(null) }

    fun finishCapture() {
        val active = recorder ?: return
        recorder = null
        recording = false
        processing = true
        hint = null
        scope.launch {
            try {
                val captured = withContext(Dispatchers.IO) { active.stop() }
                if (captured == null) {
                    hint = t("未识别到清晰人声，请重试")
                    return@launch
                }
                val (samples, rate) = captured
                val lang = CohereListener.normalizeRequestLanguage(language)
                val text = if (CohereListener.shouldUse(dataDir, lang)) {
                    CohereListener.text(
                        dataDir = dataDir,
                        samples = samples,
                        rate = rate,
                        lang = lang,
                        forceVerbatim = false,
                        styleOverride = AsrTranscriptStyle.CLEAN,
                    )
                } else {
                    Listener.textPreferred(dataDir, samples, rate, if (lang == "auto") "zh" else lang, forceVerbatim = false)
                }
                val clean = text?.trim().orEmpty()
                if (clean.isNotEmpty()) {
                    onInsert(clean)
                } else {
                    hint = t("未识别到清晰人声，请重试")
                }
            } finally {
                processing = false
            }
        }
    }

    fun startCapture() {
        hint = null
        val rec = VoiceSampleRecorder()
        if (rec.start()) {
            recorder = rec
            recording = true
        } else {
            hint = t("麦克风启动失败")
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) startCapture() else hint = t("请先允许麦克风权限")
    }

    LaunchedEffect(hint) {
        if (hint != null) {
            delay(3_000L)
            hint = null
        }
    }

    LaunchedEffect(recording, recorder) {
        val rec = recorder ?: return@LaunchedEffect
        while (recording) {
            if (rec.autoStopped) {
                finishCapture()
                break
            }
            delay(120L)
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            val active = recorder
            recorder = null
            if (active != null) {
                CoroutineScope(Dispatchers.IO).launch { active.stop() }
            }
        }
    }

    val boxSize = if (compact) 30.dp else 32.dp
    val label = if (recording) t("停止语音输入") else t("语音输入")
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        hint?.let { err ->
            Text(
                text = err,
                style = YY.font(10.5f),
                color = YY.c.danger,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.widthIn(max = 148.dp),
            )
        }
        Box(
            modifier = Modifier
                .size(boxSize)
                .clip(CircleShape)
                .background(if (recording) YY.c.danger else YY.c.inset)
                .then(if (recording) Modifier.border(1.5.dp, YY.c.danger.copy(alpha = 0.4f), CircleShape) else Modifier)
                .semantics { contentDescription = hint ?: label }
                .pressable(label = label, scale = 0.92f) {
                    if (processing) return@pressable
                    if (recording) {
                        finishCapture()
                    } else {
                        val granted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                            PackageManager.PERMISSION_GRANTED
                        if (granted) startCapture() else permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            if (processing) {
                CircularProgressIndicator(
                    modifier = Modifier.size(14.dp),
                    strokeWidth = 1.6.dp,
                    color = YY.tint.accent,
                )
            } else {
                Icon(
                    if (recording) Icons.stop else Icons.microphoneFill,
                    contentDescription = null,
                    tint = if (recording) Color.White else YY.c.t2,
                    modifier = Modifier.size(if (compact) 14.dp else 15.dp),
                )
            }
        }
    }
}

enum class ShadowingPracticeMode { Word, Phrase, Para, Stream }

data class ShadowingPracticeItem(
    val id: String,
    val text: String,
    val durationSec: Double? = null,
    val subtitle: String? = null,
    val translation: String? = null,
)

data class ShadowingWordInfo(
    val phonetic: String? = null,
    val meaning: String? = null,
)

// TTS boundaries are exact UTF-16 ranges. Rendered clips only provide a playhead.
sealed interface ShadowingPosition {
    data class Fraction(val value: Double) : ShadowingPosition
    data class Recording(val seconds: Double, val duration: Double) : ShadowingPosition
    data object Started : ShadowingPosition
    data class Spoken(val range: IntRange) : ShadowingPosition
}

internal data class ShadowingCue(val progress: Double = 0.0, val range: IntRange? = null)

internal class ShadowingTimeline(text: String, recordingReport: ShadowingReport? = null) {
    private val recorded = shadowingAlignment(text, recordingReport).mapNotNull { (range, token) ->
        val start = token.t0 ?: return@mapNotNull null
        val end = token.t1 ?: return@mapNotNull null
        if (end > start) Triple(range, start, end) else null
    }
    private val spans = run {
        var offset = 0
        captionTokenTimings(text).mapNotNull { span ->
            val range = offset until offset + span.text.length
            offset += span.text.length
            if (span.text.any { it.isLetterOrDigit() }) range to span else null
        }
    }

    fun locate(position: ShadowingPosition): ShadowingCue = when (position) {
        ShadowingPosition.Started -> locate(ShadowingPosition.Fraction(0.0))
        is ShadowingPosition.Recording -> {
            val f = if (position.duration > 0) (position.seconds / position.duration).coerceIn(0.0, 1.0) else 0.0
            if (recorded.isEmpty()) locate(ShadowingPosition.Fraction(f))
            else ShadowingCue(f, recorded.firstOrNull { it.second <= position.seconds && position.seconds < it.third }?.first)
        }
        is ShadowingPosition.Fraction -> {
            val f = position.value.coerceIn(0.0, 1.0)
            val span = spans.lastOrNull { it.second.startRatio <= f } ?: spans.firstOrNull()
            ShadowingCue(f, span?.first)
        }
        is ShadowingPosition.Spoken -> {
            val span = spans.lastOrNull { it.first.first <= position.range.last }
            ShadowingCue(if (span != null && span == spans.lastOrNull()) 1.0 else span?.second?.endRatio ?: 0.0, position.range)
        }
    }
}

internal fun shadowingAlignment(text: String, report: ShadowingReport?): List<Pair<IntRange, ShadowToken>> {
    var offset = 0
    return report?.tokens.orEmpty().mapNotNull { token ->
        val i = text.indexOf(token.expected, offset)
        if (i < 0 || token.expected.isEmpty()) return@mapNotNull null
        offset = i + token.expected.length
        (i until offset) to token
    }
}

class ShadowingPracticeRequest(
    val id: String = UUID.randomUUID().toString(),
    val mode: ShadowingPracticeMode,
    val items: List<ShadowingPracticeItem>,
    val initialIndex: Int = 0,
    val fullText: String,
    val contextSentence: String? = null,
    val initialWordInfo: ShadowingWordInfo? = null,
    val language: String,
    val dataDir: File,
    val onPlayOriginal: (item: ShadowingPracticeItem, rate: Float, isWordDrill: Boolean, progress: (ShadowingPosition) -> Unit, onFinish: (Boolean) -> Unit) -> Unit,
    val onStopOriginal: () -> Unit,
    val onDispose: (() -> Unit)? = null,
    val onLookupWord: ((String) -> ShadowingWordInfo?)? = null,
    val isWordSaved: ((String) -> Boolean)? = null,
    val onToggleVocab: ((word: String, info: ShadowingWordInfo?, context: String?, save: Boolean) -> Boolean)? = null,
)

object ShadowingTextSplitter {
    private val terminators = setOf('。', '！', '？', '!', '?', ';', '；')
    private val closers = setOf('”', '’', '"', '\'', '」', '』', ')', '）', '】', ']')
    private val internalBreaks = setOf('。', '！', '？', '.', '!', '?', ';', '；', '，', ',', '：', ':', '\n', '\r')

    /** True for unspaced CJK scripts (Han ideographs and Japanese Kana); Korean Hangul is space-delimited. */
    fun containsCjk(text: String): Boolean {
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            if (cp in 0x4E00..0x9FFF || cp in 0x3400..0x4DBF || cp in 0xF900..0xFAFF ||
                cp in 0x20000..0x2CEAF || cp in 0x3040..0x30FF || cp in 0x31F0..0x31FF
            ) {
                return true
            }
            i += Character.charCount(cp)
        }
        return false
    }

    fun containsKana(text: String): Boolean = text.any { ch ->
        val c = ch.code
        c in 0x3040..0x30FF || c in 0x31F0..0x31FF
    }

    fun containsHangul(text: String): Boolean = text.any { ch ->
        val c = ch.code
        c in 0xAC00..0xD7AF || c in 0x1100..0x11FF || c in 0x3130..0x318F
    }

    fun isUnspacedLanguage(lang: String, text: String): Boolean {
        val primary = lang.lowercase(Locale.US).split('-', '_').firstOrNull().orEmpty()
        if (primary == "zh" || primary == "ja" || primary == "yue") return true
        if (primary == "ko") return false
        return if (primary.isEmpty() || primary == "auto") !containsHangul(text) && containsCjk(text) else false
    }

    fun effectiveLanguage(language: String, text: String): String {
        val norm = CohereListener.normalizeRequestLanguage(language)
        if (norm != "auto") return norm
        return when {
            containsHangul(text) -> "ko"
            containsKana(text) -> "ja"
            containsCjk(text) -> "zh"
            else -> "en"
        }
    }

    fun cleanLookupToken(raw: String): String = raw.trim { ch ->
        ch.isWhitespace() || Character.getType(ch) in setOf(
            Character.CONNECTOR_PUNCTUATION.toInt(),
            Character.DASH_PUNCTUATION.toInt(),
            Character.START_PUNCTUATION.toInt(),
            Character.END_PUNCTUATION.toInt(),
            Character.INITIAL_QUOTE_PUNCTUATION.toInt(),
            Character.FINAL_QUOTE_PUNCTUATION.toInt(),
            Character.OTHER_PUNCTUATION.toInt(),
            Character.MATH_SYMBOL.toInt(),
            Character.CURRENCY_SYMBOL.toInt(),
            Character.MODIFIER_SYMBOL.toInt(),
            Character.OTHER_SYMBOL.toInt(),
        )
    }

    fun isSingleWord(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.dropLast(1).any { it in internalBreaks }) return false
        val core = cleanLookupToken(trimmed)
        if (core.isEmpty()) return false
        if (containsCjk(core)) return core.length <= 4 && core.none { it.isWhitespace() }
        val parts = core.split(Regex("\\s+")).filter { it.isNotEmpty() }
        return parts.size == 1 && core.length <= 32
    }

    fun splitSentences(raw: String): List<String> {
        val normalized = raw.replace("\r\n", "\n").trim()
        if (normalized.isEmpty()) return emptyList()
        val out = mutableListOf<String>()
        val buf = StringBuilder()
        fun flush() {
            val s = buf.toString().trim()
            if (s.isNotEmpty()) out.add(s)
            buf.setLength(0)
        }
        var i = 0
        while (i < normalized.length) {
            val ch = normalized[i]
            if (ch == '\n') {
                flush()
                i++
                continue
            }
            buf.append(ch)
            val isPeriodEnd = ch == '.' && (i + 1 == normalized.length || normalized[i + 1].isWhitespace() || normalized[i + 1] in closers)
            if (ch in terminators || isPeriodEnd) {
                while (i + 1 < normalized.length && normalized[i + 1] in closers) {
                    i++
                    buf.append(normalized[i])
                }
                flush()
            }
            i++
        }
        flush()
        return out
    }

    fun classify(raw: String, forceWord: Boolean = false): Triple<ShadowingPracticeMode, List<ShadowingPracticeItem>, String> {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return Triple(ShadowingPracticeMode.Phrase, emptyList(), "")
        if (forceWord || isSingleWord(trimmed)) {
            val clean = if (forceWord) cleanLookupToken(trimmed).ifEmpty { trimmed } else trimmed
            return Triple(ShadowingPracticeMode.Word, listOf(ShadowingPracticeItem("word-0", clean)), clean)
        }
        val segments = splitSentences(trimmed)
        if (segments.size >= 2) {
            return Triple(
                ShadowingPracticeMode.Para,
                segments.mapIndexed { idx, s -> ShadowingPracticeItem("seg-$idx", s) },
                trimmed,
            )
        }
        val single = segments.firstOrNull() ?: trimmed
        return Triple(ShadowingPracticeMode.Phrase, listOf(ShadowingPracticeItem("phrase-0", single)), single)
    }
}

/** Dedicated Android short-text speaker with real speech-rate control for `ShadowingPracticeSheet`. */
class ShadowingTtsPlayer(context: Context) {
    private val appCtx = context.applicationContext
    private val lock = Any()
    private val utteranceSeq = AtomicLong(0L)
    private var tts: TextToSpeech? = null
    private var ready = false
    private var released = false
    private var pending: Quad<String, String, Float, String>? = null
    private var activeUtteranceId: String? = null
    private var onProgress: ((ShadowingPosition) -> Unit)? = null
    private var onDone: ((Boolean) -> Unit)? = null
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    private data class Quad<A, B, C, D>(val first: A, val second: B, val third: C, val fourth: D)

    private fun finishIfMatching(uid: String?, success: Boolean = false) {
        val cb = synchronized(lock) {
            if (uid != null && activeUtteranceId != uid) return
            val done = onDone
            onDone = null
            onProgress = null
            activeUtteranceId = null
            done
        }
        if (cb != null) mainHandler.post { cb(success) }
    }

    fun speak(text: String, language: String, rate: Float, progress: (ShadowingPosition) -> Unit, onFinish: (Boolean) -> Unit) {
        stop()
        val trimmed = text.trim()
        if (trimmed.isEmpty()) {
            onFinish(false)
            return
        }
        val clamped = rate.coerceIn(0.5f, 1.5f)
        val uid = "yy-shadow-${utteranceSeq.incrementAndGet()}"
        var engineToDispatch: TextToSpeech? = null
        var needCreate = false
        synchronized(lock) {
            if (released) {
                mainHandler.post { onFinish(false) }
                return
            }
            onDone = onFinish
            onProgress = progress
            activeUtteranceId = uid
            val engine = tts
            if (engine != null && ready) {
                engineToDispatch = engine
            } else {
                pending = Quad(trimmed, language, clamped, uid)
                needCreate = engine == null
            }
        }
        if (engineToDispatch != null) {
            dispatch(engineToDispatch, trimmed, language, clamped, uid)
            return
        }
        if (needCreate) {
            var created: TextToSpeech? = null
            created = TextToSpeech(appCtx) { status ->
                val inst = created ?: return@TextToSpeech
                val queued: Quad<String, String, Float, String>?
                val wasReleased: Boolean
                synchronized(lock) {
                    wasReleased = released || tts !== inst
                    if (!wasReleased && status == TextToSpeech.SUCCESS) {
                        ready = true
                    }
                    queued = if (!wasReleased) pending.also { pending = null } else null
                }
                if (wasReleased) {
                    runCatching { inst.shutdown() }
                    return@TextToSpeech
                }
                if (status == TextToSpeech.SUCCESS) {
                    inst.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {
                            publish(utteranceId, ShadowingPosition.Started)
                        }
                        override fun onRangeStart(utteranceId: String?, start: Int, end: Int, frame: Int) {
                            if (end > start) publish(utteranceId, ShadowingPosition.Spoken(start until end))
                        }
                        private fun publish(uid: String?, position: ShadowingPosition) {
                            val cb = synchronized(lock) { if (uid == activeUtteranceId) onProgress else null }
                            if (cb != null) mainHandler.post { cb(position) }
                        }
                        override fun onDone(utteranceId: String?) {
                            finishIfMatching(utteranceId, true)
                        }
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) {
                            finishIfMatching(utteranceId)
                        }
                    })
                    if (queued != null) {
                        dispatch(inst, queued.first, queued.second, queued.third, queued.fourth)
                    }
                } else {
                    synchronized(lock) { if (tts === inst) tts = null }
                    runCatching { inst.shutdown() }
                    if (queued != null) finishIfMatching(queued.fourth)
                }
            }
            synchronized(lock) {
                if (released) {
                    runCatching { created.shutdown() }
                } else if (tts == null) {
                    tts = created
                } else {
                    runCatching { created.shutdown() }
                }
            }
        }
    }

    private fun dispatch(engine: TextToSpeech, text: String, language: String, rate: Float, uid: String) {
        val locale = when (language.lowercase(Locale.US)) {
            "zh" -> Locale.SIMPLIFIED_CHINESE
            "yue" -> Locale.forLanguageTag("zh-HK")
            "en" -> Locale.US
            "ja" -> Locale.JAPANESE
            "ko" -> Locale.KOREAN
            else -> Locale.forLanguageTag(language)
        }
        runCatching {
            engine.language = locale
            engine.setSpeechRate(rate)
            if (engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, uid) == TextToSpeech.ERROR) finishIfMatching(uid)
        }.onFailure {
            finishIfMatching(uid)
        }
    }

    fun stop() {
        val engine = synchronized(lock) {
            pending = null
            onDone = null
            onProgress = null
            activeUtteranceId = null
            tts
        }
        runCatching { engine?.stop() }
        SystemVoice.Engine.stopPreview()
    }

    fun release() {
        val engine = synchronized(lock) {
            released = true
            ready = false
            pending = null
            onDone = null
            onProgress = null
            activeUtteranceId = null
            tts.also { tts = null }
        }
        runCatching { engine?.stop() }
        runCatching { engine?.shutdown() }
        SystemVoice.Engine.stopPreview()
    }
}

fun buildBookStreamShadowingRequest(model: ReaderModel, context: Context): ShadowingPracticeRequest? {
    val sec = model.player?.spot?.section ?: model.section
    val targetRaw = model.player?.spot?.sentence ?: model.sentence
    val raw = runCatching { model.core.spokenSentences(model.bookID, sec.toUInt()) }.getOrDefault(emptyList())
    val items = mutableListOf<ShadowingPracticeItem>()
    var mappedIndex = 0
    raw.forEachIndexed { idx, line ->
        val trimmed = line.trim()
        if (trimmed.isNotEmpty() && trimmed.any { it.isLetterOrDigit() }) {
            if (idx <= targetRaw) mappedIndex = items.size
            items.add(ShadowingPracticeItem("sec-$sec-$idx", trimmed, translation = model.pager.cachedTranslation(sec, trimmed)))
        }
    }
    if (items.isEmpty()) {
        model.show(Library.Toast(Library.Toast.Icon.Error, t("当前章节暂无可跟读的句子"), ""))
        return null
    }
    model.player?.pause()
    model.dismissCards()
    val startIdx = mappedIndex.coerceIn(0, items.lastIndex)
    val lang = model.player?.language ?: model.detail?.summary?.language ?: "auto"
    return makeBookShadowingRequest(model, context, ShadowingPracticeMode.Stream, items, startIdx, items[startIdx].text, null, null, lang, sec)
}

fun buildBookSelectionShadowingRequest(
    model: ReaderModel,
    context: Context,
    rawText: String,
    contextSentence: String? = null,
    initialWordInfo: ShadowingWordInfo? = null,
    forceWord: Boolean = false,
    section: Int? = null,
    languageOverride: String? = null,
): ShadowingPracticeRequest? {
    val (mode, items, fullText) = ShadowingTextSplitter.classify(rawText, forceWord)
    if (items.isEmpty()) return null
    model.player?.pause()
    model.dismissCards()
    val sec = section ?: model.player?.spot?.section ?: model.section
    val lang = languageOverride?.trim()?.takeIf { it.isNotEmpty() }
        ?: model.player?.language
        ?: model.detail?.summary?.language
        ?: "auto"
    val cleanCtx = contextSentence?.trim()?.takeIf { it.isNotEmpty() && it != fullText }
    return makeBookShadowingRequest(model, context, mode, items, 0, fullText, cleanCtx, initialWordInfo, lang, sec)
}

private fun makeBookShadowingRequest(
    model: ReaderModel,
    context: Context,
    mode: ShadowingPracticeMode,
    items: List<ShadowingPracticeItem>,
    initialIndex: Int,
    fullText: String,
    contextSentence: String?,
    initialWordInfo: ShadowingWordInfo?,
    language: String,
    section: Int,
): ShadowingPracticeRequest {
    val speaker = ShadowingTtsPlayer(context)
    val playScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    var activeVoiceJob: Job? = null
    var activeTrack: AudioTrack? = null

    fun stopBookOriginal() {
        activeVoiceJob?.cancel()
        activeVoiceJob = null
        activeTrack?.let { tr ->
            activeTrack = null
            runCatching { tr.pause() }
            runCatching { tr.flush() }
            runCatching { tr.release() }
        }
        speaker.stop()
    }

    return ShadowingPracticeRequest(
        mode = mode,
        items = items,
        initialIndex = initialIndex,
        fullText = fullText,
        contextSentence = contextSentence,
        initialWordInfo = initialWordInfo,
        language = language,
        dataDir = model.library.dataDir,
        onPlayOriginal = { item, rate, _, progress, onFinish ->
            stopBookOriginal()
            model.player?.pause()
            val lang = ShadowingTextSplitter.effectiveLanguage(language, item.text)
            activeVoiceJob = playScope.launch {
                val chosenVoice = withContext(Dispatchers.IO) {
                    val active = runCatching { model.player?.currentVoice(lang) }.getOrNull()
                    if (active != null && active.speaks(lang)) {
                        active
                    } else {
                        Player.savedVoiceId(lang).takeIf { it.isNotEmpty() }
                            ?.let { runCatching { Voices.find(it, model.bookID) }.getOrNull() }
                            ?.takeIf { it.speaks(lang) }
                    }
                }
                if (chosenVoice != null && chosenVoice !is SystemVoice) {
                    val speech = try {
                        withContext(Dispatchers.IO) { chosenVoice.render(item.text, lang) }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        null
                    }
                    if (speech != null && speech.samples.isNotEmpty() && speech.rate > 0) {
                        try {
                            withContext(Dispatchers.IO) {
                                val track = AudioTrack.Builder()
                                    .setAudioAttributes(
                                        AudioAttributes.Builder()
                                            .setUsage(AudioAttributes.USAGE_MEDIA)
                                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                            .build(),
                                    )
                                    .setAudioFormat(
                                        AudioFormat.Builder()
                                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                            .setSampleRate(speech.rate)
                                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                            .build(),
                                    )
                                    .setTransferMode(AudioTrack.MODE_STATIC)
                                    .setBufferSizeInBytes(maxOf(2, speech.samples.size * 2))
                                    .build()
                                track.write(speech.samples, 0, speech.samples.size)
                                val clampedRate = rate.coerceIn(0.5f, 1.5f)
                                if (abs(clampedRate - 1f) > 0.02f) {
                                    runCatching { track.playbackParams = PlaybackParams().setSpeed(clampedRate).setPitch(1f) }
                                }
                                activeTrack = track
                                try {
                                    track.play()
                                    val totalFrames = speech.samples.size
                                    val expectedMs = ((totalFrames * 1000.0) / speech.rate / clampedRate).toLong()
                                    val deadline = SystemClock.elapsedRealtime() + expectedMs + 600L
                                    while (isActive && track.playbackHeadPosition < totalFrames && SystemClock.elapsedRealtime() < deadline) {
                                        progress(ShadowingPosition.Fraction(track.playbackHeadPosition.toDouble() / totalFrames))
                                        delay(45L)
                                    }
                                    check(track.playbackHeadPosition >= totalFrames)
                                    if (isActive) delay(40L)
                                } finally {
                                    runCatching { track.stop() }
                                    runCatching { track.release() }
                                    if (activeTrack === track) activeTrack = null
                                }
                            }
                            onFinish(true)
                            return@launch
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            // Fall back to system TTS cleanly below
                        }
                    }
                }
                speaker.speak(item.text, lang, rate, progress, onFinish)
            }
        },
        onStopOriginal = ::stopBookOriginal,
        onDispose = {
            stopBookOriginal()
            playScope.cancel()
            speaker.release()
        },
        onLookupWord = { word ->
            val clean = ShadowingTextSplitter.cleanLookupToken(word)
            if (clean.isEmpty()) null
            else runCatching { model.core.lookUp(clean) }.getOrNull()?.let {
                ShadowingWordInfo(phonetic = null, meaning = it.summary)
            }
        },
        isWordSaved = { word ->
            val clean = ShadowingTextSplitter.cleanLookupToken(word).lowercase(Locale.US)
            if (clean.isEmpty()) false
            else runCatching { model.core.words() }.getOrDefault(emptyList()).any { it.word.lowercase(Locale.US) == clean }
        },
        onToggleVocab = { word, info, ctx, save ->
            val clean = ShadowingTextSplitter.cleanLookupToken(word)
            if (clean.isEmpty()) false
            else runCatching {
                if (save) {
                    model.core.addWord(
                        clean,
                        info?.phonetic,
                        info?.meaning,
                        model.bookID,
                        section.toUInt(),
                        maxOf(0, model.player?.spot?.sentence ?: model.sentence).toUInt(),
                        ctx.orEmpty(),
                    )
                } else {
                    model.core.deleteWord(clean)
                }
                model.loadVocab()
                model.library.notesChanged()
                save
            }.getOrDefault(!save)
        },
    )
}

private fun IntRange.overlaps(other: IntRange?) =
    other != null && first <= other.last && other.first <= last

// Use actual glyph bounds so the dots survive line wraps and font scaling.
private fun Modifier.missedDots(layout: TextLayoutResult?, ranges: List<IntRange>, color: Color) =
    drawBehind {
        val result = layout ?: return@drawBehind
        val radius = 0.95.dp.toPx()
        ranges.forEach { range ->
            if (range.last >= result.layoutInput.text.length) return@forEach
            for (line in result.getLineForOffset(range.first)..result.getLineForOffset(range.last)) {
                val start = maxOf(range.first, result.getLineStart(line))
                val end = minOf(range.last, result.getLineEnd(line) - 1)
                if (end < start) continue
                val a = result.getBoundingBox(start)
                val b = result.getBoundingBox(end)
                val y = minOf(size.height - radius, result.getLineBaseline(line) + 3.dp.toPx())
                var x = minOf(a.left, b.left) + radius
                while (x < maxOf(a.right, b.right)) {
                    drawCircle(color, radius, Offset(x, y))
                    x += 4.dp.toPx()
                }
            }
        }
    }

@Composable
private fun ShadowingWave(progress: Double, pal: ShadowingColors, modifier: Modifier) {
    Canvas(modifier.height(40.dp)) {
        val step = 5.dp.toPx()
        val count = (size.width / step).toInt()
        repeat(count) { i ->
            val color = if (i < progress * count) pal.ok else pal.secondary.copy(alpha = 0.34f)
            val lift = if (progress > 0) maxOf(0.0, 1 - abs(i - progress * count) / 3) * 6 else 0.0
            val h = (4 + lift + abs(sin(i * 0.41) * 13 + sin(i * 1.17) * 7)).toFloat().dp.toPx() / 2
            val x = i * step + 1.3.dp.toPx()
            drawLine(color, Offset(x, center.y - h), Offset(x, center.y + h), 2.6.dp.toPx(), StrokeCap.Round)
        }
    }
}

private data class ShadowingColors(
    val surface: Color,
    val inset: Color,
    val chipBg: Color,
    val hairline: Color,
    val ink: Color,
    val secondary: Color,
    val muted: Color,
    val ok: Color,
    val okSoft: Color,
    val okEdge: Color,
    val warn: Color,
    val coral: Color,
    val coralSoft: Color,
    val coralEdge: Color,
    val orbRec: Color,
)

private fun shadowingColors(dark: Boolean): ShadowingColors = if (dark) {
    ShadowingColors(
        surface = Color(0xFF2A2E2E),
        inset = Color(0xFF26282F),
        chipBg = Color(0xFF23252B),
        hairline = Color(0x1AFFFFFF),
        ink = Color(0xFFF2F3F5),
        secondary = Color(0xFFA9ACB8),
        muted = Color(0xFF787B87),
        ok = Color(0xFFAFCBC0),
        okSoft = Color(0x24AFCBC0),
        okEdge = Color(0x3DAFCBC0),
        warn = Color(0xFFDFAD5B),
        coral = Color(0xFFEF7B70),
        coralSoft = Color(0x1FEF7B70),
        coralEdge = Color(0x42EF7B70),
        orbRec = Color(0xFFD65A4D),
    )
} else {
    ShadowingColors(
        surface = Color(0xFFFFFFFF),
        inset = Color(0xFFF0F4F2),
        chipBg = Color(0xFFF4F6F5),
        hairline = Color(0x16121418),
        ink = Color(0xFF48504D),
        secondary = Color(0xFF646E6A),
        muted = Color(0xFF7A8480),
        ok = Color(0xFF4C695F),
        okSoft = Color(0x174C695F),
        okEdge = Color(0x384C695F),
        warn = Color(0xFF9E6B1E),
        coral = Color(0xFFC24136),
        coralSoft = Color(0x11C24136),
        coralEdge = Color(0x2EC24136),
        orbRec = Color(0xFFC94B3E),
    )
}

private enum class ShadowFollowUp { None, Record, Compare }

private data class ShadowingDrill(
    val word: String,
    val info: ShadowingWordInfo?,
    val saved: Boolean,
)

/**
 * 统一跨场景专注跟读练习底栏（单字 / 片段 / 多句段落（逐句练 ↔ 整段连读）/ 连续跟读）。
 * 练习句游标与本轮待练标记仅在面板内生效。
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ShadowingPracticeSheet(
    request: ShadowingPracticeRequest,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val dark = YY.dark
    val pal = remember(dark) { shadowingColors(dark) }
    val speeds = remember { listOf(0.65f, 0.75f, 0.85f, 1f, 1.15f) }
    var listenFirst by remember { mutableStateOf(true) }
    var playOnStep by remember { mutableStateOf(false) }
    var manualStop by remember { mutableStateOf(false) }
    var previewItem by remember { mutableStateOf<String?>(null) }
    var showTranslation by remember { mutableStateOf(true) }
    var options by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    var rateOpen by remember { mutableStateOf(false) }
    var pinned by remember(request.id) { mutableStateOf(emptySet<String>()) }
    var followUp by remember { mutableStateOf(ShadowFollowUp.None) }
    var playbackToken by remember { mutableStateOf(UUID.randomUUID()) }
    var permissionToken by remember { mutableStateOf<UUID?>(null) }

    var baseMode by remember(request.id) { mutableStateOf(request.mode) }
    var items by remember(request.id) { mutableStateOf(request.items) }
    var fullText by remember(request.id) { mutableStateOf(request.fullText) }
    var currentIndex by remember(request.id) {
        mutableIntStateOf(request.initialIndex.coerceIn(0, maxOf(0, request.items.lastIndex)))
    }
    var paraWhole by remember(request.id) { mutableStateOf(false) }
    var drill by remember(request.id) { mutableStateOf<ShadowingDrill?>(null) }
    var wordInfo by remember(request.id) { mutableStateOf(request.initialWordInfo) }
    var wordSaved by remember(request.id) { mutableStateOf(false) }

    var speed by remember(request.id) { mutableFloatStateOf(1.0f) }
    var blindListen by remember(request.id) { mutableStateOf(false) }
    var peekRevealed by remember(request.id) { mutableStateOf(false) }

    var recorder by remember { mutableStateOf<VoiceSampleRecorder?>(null) }
    var recording by remember { mutableStateOf(false) }
    var liveLevel by remember { mutableFloatStateOf(0.14f) }
    var liveSeconds by remember { mutableDoubleStateOf(0.0) }
    var analyzing by remember { mutableStateOf(false) }
    var playingOriginal by remember { mutableStateOf(false) }
    var cue by remember(request.id) { mutableStateOf(ShadowingCue()) }
    var playingMine by remember { mutableStateOf(false) }
    var mineJob by remember { mutableStateOf<Job?>(null) }
    var attemptToken by remember { mutableStateOf(UUID.randomUUID()) }

    var reports by remember(request.id) { mutableStateOf<Map<String, ShadowingReport>>(emptyMap()) }
    var drillReport by remember(request.id) { mutableStateOf<ShadowingReport?>(null) }
    var lastPcm by remember(request.id) { mutableStateOf<Pair<FloatArray, Int>?>(null) }
    var drillPcm by remember(request.id) { mutableStateOf<Pair<FloatArray, Int>?>(null) }
    var errorHint by remember(request.id) { mutableStateOf<String?>(null) }

    val activeDrill = drill
    val isWordView = activeDrill != null || baseMode == ShadowingPracticeMode.Word
    val canStep = activeDrill == null && when (baseMode) {
        ShadowingPracticeMode.Stream -> items.size > 1
        ShadowingPracticeMode.Para -> !paraWhole && items.size > 1
        ShadowingPracticeMode.Word, ShadowingPracticeMode.Phrase -> false
    }
    val activeItem = when {
        activeDrill != null -> ShadowingPracticeItem("drill-${activeDrill.word}", activeDrill.word)
        baseMode == ShadowingPracticeMode.Para && paraWhole -> ShadowingPracticeItem("para-whole", fullText)
        else -> items.getOrElse(currentIndex) { ShadowingPracticeItem("empty", fullText) }
    }
    val activeReport = if (activeDrill != null) drillReport else reports[activeItem.id]
    val activePcm = if (activeDrill != null) drillPcm else lastPcm
    val effectiveLang = remember(request.language, activeItem.text) {
        ShadowingTextSplitter.effectiveLanguage(request.language, activeItem.text)
    }
    val activeWordInfo = activeDrill?.info ?: wordInfo
    val activeWordSaved = activeDrill?.saved ?: wordSaved

    LaunchedEffect(request.id) {
        if (request.mode == ShadowingPracticeMode.Word) {
            val txt = activeItem.text
            if (wordInfo == null) wordInfo = withContext(Dispatchers.IO) { request.onLookupWord?.invoke(txt) }
            wordSaved = withContext(Dispatchers.IO) { request.isWordSaved?.invoke(txt) ?: false }
        }
    }

    fun stopOriginal() {
        playbackToken = UUID.randomUUID()
        followUp = ShadowFollowUp.None
        playingOriginal = false
        cue = ShadowingCue()
        request.onStopOriginal()
    }

    fun stopMine() {
        mineJob?.cancel()
        mineJob = null
        playingMine = false
        cue = ShadowingCue()
    }

    fun stopAllActive() {
        previewItem = null
        attemptToken = UUID.randomUUID()
        analyzing = false
        stopOriginal()
        stopMine()
        val activeRec = recorder
        recorder = null
        recording = false
        if (activeRec != null) {
            CoroutineScope(Dispatchers.IO).launch { activeRec.stop() }
        }
    }

    fun togglePlayMine() {
        if (playingMine) {
            stopMine()
            return
        }
        val pcm = activePcm ?: return
        if (recording) return
        stopOriginal()
        playingMine = true
        val timeline = ShadowingTimeline(activeItem.text, activeReport)
        mineJob = scope.launch {
            try {
                withContext(Dispatchers.IO) {
                    val (samples, sr) = pcm
                    if (samples.isEmpty() || sr <= 0) return@withContext
                    val shorts = ShortArray(samples.size) { i ->
                        (samples[i].coerceIn(-1f, 1f) * 32767f).roundToInt().toShort()
                    }
                    val minBuf = AudioTrack.getMinBufferSize(sr, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
                    val track = AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build(),
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(sr)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                .build(),
                        )
                        .setBufferSizeInBytes(maxOf(minBuf, 4096))
                        .setTransferMode(AudioTrack.MODE_STREAM)
                        .build()
                    try {
                        track.play()
                        var lastUpdate = 0L
                        suspend fun syncPlayhead() {
                            val now = SystemClock.elapsedRealtime()
                            if (now - lastUpdate < 40) return
                            lastUpdate = now
                            val position = ShadowingPosition.Recording(track.playbackHeadPosition.toDouble() / sr, shorts.size.toDouble() / sr)
                            withContext(Dispatchers.Main.immediate) { cue = timeline.locate(position) }
                        }
                        var offset = 0
                        val chunk = 1024
                        while (offset < shorts.size && isActive) {
                            val n = minOf(chunk, shorts.size - offset)
                            val written = track.write(shorts, offset, n)
                            if (written <= 0) break
                            offset += written
                            syncPlayhead()
                        }
                        // Wait for AudioTrack sink to finish draining the buffered tail (100~250 ms) before stop/release.
                        val totalFrames = offset
                        val maxWaitMs = ((totalFrames * 1000L) / sr) + 600L
                        val deadline = SystemClock.elapsedRealtime() + maxWaitMs
                        while (isActive && track.playbackHeadPosition < totalFrames && SystemClock.elapsedRealtime() < deadline) {
                            syncPlayhead()
                            delay(25L)
                        }
                        if (isActive) delay(50L)
                    } finally {
                        runCatching { track.stop() }
                        runCatching { track.release() }
                    }
                }
            } finally {
                if (mineJob === coroutineContext[Job]) {
                    playingMine = false
                    cue = ShadowingCue()
                }
            }
        }
    }

    fun jumpTo(idx: Int) {
        stopAllActive()
        lastPcm = null
        errorHint = null
        peekRevealed = false
        val target = idx.coerceIn(0, maxOf(0, items.lastIndex))
        if (playOnStep && currentIndex != target) previewItem = items[target].id
        currentIndex = target
    }

    fun enterDrill(rawWord: String) {
        val clean = ShadowingTextSplitter.cleanLookupToken(rawWord)
        if (clean.isEmpty()) return
        stopAllActive()
        drillPcm = null
        drillReport = null
        errorHint = null
        drill = ShadowingDrill(clean, null, false)
        previewItem = "drill-$clean"
        scope.launch {
            val info = withContext(Dispatchers.IO) { request.onLookupWord?.invoke(clean) }
            val saved = withContext(Dispatchers.IO) { request.isWordSaved?.invoke(clean) ?: false }
            if (drill?.word == clean) {
                drill = ShadowingDrill(clean, info, saved)
            }
        }
    }

    fun exitDrill() {
        stopAllActive()
        drillPcm = null
        drillReport = null
        errorHint = null
        drill = null
    }

    fun finishRecord() {
        val active = recorder ?: return
        recorder = null
        recording = false
        val recSec = active.seconds
        val inDrill = drill != null
        val isWord = inDrill || baseMode == ShadowingPracticeMode.Word
        val tok = attemptToken
        val itemNow = activeItem
        val lang = effectiveLang
        analyzing = true
        errorHint = null
        scope.launch {
            try {
                val captured = withContext(Dispatchers.IO) { active.stop() }
                if (attemptToken != tok) return@launch
                if (captured == null || recSec < if (isWord) 0.18 else 0.25) {
                    errorHint = t("录音太短，请完整跟读后再试")
                    return@launch
                }
                val (samples, rate) = captured
                if (inDrill) {
                    drillPcm = captured
                    drillReport = null
                } else {
                    lastPcm = captured
                    reports = reports - itemNow.id
                }
                val heard = Listener.wordsPreferred(request.dataDir, samples, rate, lang)
                if (attemptToken != tok) return@launch
                if (heard.isNullOrEmpty()) {
                    errorHint = if (!Listener.preferredInstalled(request.dataDir, lang)) {
                        t("请先在「我的 › 朗读」下载离线语音识别模型")
                    } else if (isWord) {
                        t("未识别到清晰发音，再试一次")
                    } else {
                        t("未识别到清晰跟读，请靠近麦克风再试")
                    }
                } else {
                    val evaluated = evaluateShadowing(
                        referenceText = itemNow.text,
                        heardWords = heard,
                        language = lang,
                        referenceDurationSec = itemNow.durationSec?.takeIf { !isWord && it > 0.2 },
                    )
                    if (attemptToken != tok) return@launch
                    if (inDrill) {
                        drillReport = evaluated
                    } else {
                        reports = reports + (itemNow.id to evaluated)
                        if (evaluated.accuracyPct.toInt() == 100) pinned = pinned - itemNow.id
                    }
                }
            } finally {
                if (attemptToken == tok) analyzing = false
            }
        }
    }

    fun startRecord() {
        stopOriginal()
        stopMine()
        errorHint = null
        liveSeconds = 0.0
        attemptToken = UUID.randomUUID()
        val rec = VoiceSampleRecorder(SilenceAutoStopper(
            silenceStopSec = if (manualStop) Double.POSITIVE_INFINITY else 1.2,
            maxTotalSec = 45.0,
        ))
        if (runCatching { rec.start() }.getOrDefault(false)) {
            recorder = rec
            recording = true
        } else {
            rec.stop()
            errorHint = t("麦克风启动失败")
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (permissionToken == attemptToken) {
            if (granted) startRecord() else errorHint = t("请先允许麦克风权限后再开始跟读")
        }
        permissionToken = null
    }

    fun requestRecording() {
        if (recording || analyzing || permissionToken != null) return
        stopOriginal()
        stopMine()
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            startRecord()
        } else {
            permissionToken = attemptToken
            permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
        }
    }

    fun playOriginalAt(rate: Float, next: ShadowFollowUp = ShadowFollowUp.None) {
        if (recording || analyzing || permissionToken != null) return
        stopMine()
        stopOriginal()
        val token = playbackToken
        errorHint = null
        followUp = next
        playingOriginal = true
        val timeline = ShadowingTimeline(activeItem.text)
        var boundarySeen = false
        request.onPlayOriginal(activeItem, rate, drill != null, { position ->
            scope.launch {
                if (playbackToken != token || !playingOriginal) return@launch
                if (position != ShadowingPosition.Started) boundarySeen = true
                cue = timeline.locate(position)
                // Some system engines only send onStart/onDone. Start the estimate
                // at actual audio onset and yield immediately to real boundaries.
                if (position == ShadowingPosition.Started && !boundarySeen) {
                    val start = SystemClock.elapsedRealtime()
                    val text = activeItem.text
                    val units = if (ShadowingTextSplitter.isUnspacedLanguage(effectiveLang, text))
                        text.count { it.isLetterOrDigit() } / 5.0 else Regex("""\S+""").findAll(text).count() / 2.6
                    val durationMs = maxOf(350.0, units * 1000.0 / rate)
                    while (playbackToken == token && playingOriginal && !boundarySeen) {
                        val f = (SystemClock.elapsedRealtime() - start) / durationMs
                        cue = timeline.locate(ShadowingPosition.Fraction(f))
                        if (f >= 1.0) break
                        delay(50L)
                    }
                }
            }
        }) { success ->
            scope.launch {
                if (success && next != ShadowFollowUp.None) delay(250)
                if (playbackToken != token) return@launch
                playingOriginal = false
                cue = ShadowingCue()
                followUp = ShadowFollowUp.None
                if (!success) {
                    errorHint = t("原声播放失败")
                    return@launch
                }
                when (next) {
                    ShadowFollowUp.Record -> requestRecording()
                    ShadowFollowUp.Compare -> togglePlayMine()
                    ShadowFollowUp.None -> Unit
                }
            }
        }
    }

    // Wait for composition to switch to the new sentence before starting its playback.
    LaunchedEffect(activeItem.id) {
        if (previewItem == activeItem.id) {
            previewItem = null
            playOriginalAt(if (activeDrill != null) minOf(speed, 0.75f) else speed)
        }
    }

    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, request.id) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) stopAllActive()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(recording, recorder) {
        val rec = recorder ?: return@LaunchedEffect
        while (recording) {
            liveLevel = rec.level
            liveSeconds = rec.seconds
            if (rec.autoStopped) {
                finishRecord()
                break
            }
            delay(80L)
        }
    }

    DisposableEffect(request.id) {
        onDispose {
            stopAllActive()
            request.onDispose?.invoke()
        }
    }

    val busy = recording || analyzing || permissionToken != null
    ModalBottomSheet(
        scrimColor = Color.Black.copy(alpha = if (dark) 0.40f else 0.13f),
        onDismissRequest = {
            stopAllActive()
            onDismiss()
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
        containerColor = pal.surface,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 510.dp)
                .navigationBarsPadding(),
        ) {
            Row(
                Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (activeDrill != null) {
                    ShadowNeutralChip(Icons.chevronLeft, t("返回句中"), pal, onClick = ::exitDrill)
                } else {
                    Icon(Icons.waveform, null, tint = pal.secondary, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(7.dp))
                    Text(if (isWordView) t("单词跟读") else t("跟读"), style = YY.font(14f, FontWeight.SemiBold), color = pal.ink)
                    if (canStep) {
                        Row(
                            Modifier.clickable(enabled = !busy) {
                                stopOriginal()
                                stopMine()
                                picking = !picking
                            }.padding(10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text((currentIndex + 1).toString() + " / " + items.size, style = YY.font(13f, tnum = true), color = pal.secondary)
                            Icon(Icons.chevronDown, null, tint = pal.secondary, modifier = Modifier.padding(start = 5.dp).size(10.dp))
                        }
                    }
                }
                Spacer(Modifier.weight(1f))
                if (!picking) {
                    activeItem.subtitle?.let {
                        Text(it, style = YY.font(11f), color = pal.muted, maxLines = 1,
                            overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 68.dp))
                    }
                    if (canStep) {
                        val saved = activeItem.id in pinned
                        Icon(if (saved) Icons.bookmark else Icons.bookmarkOutline, t("本轮待练"), tint = pal.secondary,
                            modifier = Modifier.size(42.dp).clickable {
                                pinned = if (saved) pinned - activeItem.id else pinned + activeItem.id
                            }.padding(13.dp))
                    }
                    Box {
                        Icon(Icons.more, t("跟读设置"), tint = pal.secondary,
                            modifier = Modifier.size(42.dp).clickable(enabled = !busy && !playingOriginal) { options = true }.padding(12.dp))
                        DropdownMenu(options, { options = false }, containerColor = pal.surface) {
                            DropdownMenuItem(text = { Text(if (listenFirst) t("直接跟读") else t("听后跟读"), color = pal.ink) },
                                onClick = { listenFirst = !listenFirst; options = false })
                            DropdownMenuItem(text = { Text(t("手动结束录音"), color = pal.ink) },
                                trailingIcon = { if (manualStop) Icon(Icons.check, null, tint = pal.secondary) },
                                onClick = { manualStop = !manualStop; options = false })
                            if (canStep) DropdownMenuItem(text = { Text(t("切句时播放原声"), color = pal.ink) },
                                trailingIcon = { if (playOnStep) Icon(Icons.check, null, tint = pal.secondary) },
                                onClick = { playOnStep = !playOnStep; options = false })
                            if (!isWordView) {
                                DropdownMenuItem(text = { Text(if (blindListen) t("查看原文") else t("盲听"), color = pal.ink) },
                                    onClick = { blindListen = !blindListen; peekRevealed = false; options = false })
                                if (!activeItem.translation.isNullOrBlank()) {
                                    DropdownMenuItem(text = { Text(if (showTranslation) t("隐藏译文") else t("显示译文"), color = pal.ink) },
                                        onClick = { showTranslation = !showTranslation; options = false })
                                }
                                if (baseMode == ShadowingPracticeMode.Para) {
                                    DropdownMenuItem(text = { Text(if (paraWhole) t("逐句练") else t("整段连读"), color = pal.ink) },
                                        onClick = { jumpTo(currentIndex); paraWhole = !paraWhole; options = false })
                                }
                            }
                        }
                    }
                }
                Icon(Icons.close, t("关闭"), tint = pal.secondary, modifier = Modifier.size(42.dp)
                    .clickable { stopAllActive(); onDismiss() }.padding(13.dp))
            }

            if (picking) {
                val saved = items.indices.filter { items[it].id in pinned }
                LazyColumn(Modifier.heightIn(max = 330.dp).padding(horizontal = 16.dp),
                    state = rememberLazyListState(if (saved.isEmpty()) currentIndex else 0)) {
                    items(saved.size + items.size, key = { pos ->
                        val idx = saved.getOrNull(pos) ?: (pos - saved.size)
                        if (pos < saved.size) "saved:${items[idx].id}" else "item:${items[idx].id}"
                    }) { position ->
                        val index = saved.getOrNull(position) ?: (position - saved.size)
                        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(9.dp))
                            .background(if (index == currentIndex) pal.inset else Color.Transparent)
                            .clickable { if (index != currentIndex) jumpTo(index); picking = false }.padding(11.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (position < saved.size) Icon(Icons.bookmark, t("本轮待练"), tint = pal.secondary, modifier = Modifier.size(14.dp))
                            Text((index + 1).toString(), style = YY.font(13f), color = pal.muted)
                            if (!blindListen) Text(items[index].text, modifier = Modifier.weight(1f), style = YY.font(15f),
                                color = pal.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            reports[items[index].id]?.let {
                                Text(it.accuracyPct.toInt().toString() + "%", style = YY.font(12f), color = pal.muted)
                            }
                        }
                    }
                }
                return@Column
            }

            Column(
                modifier = Modifier.weight(1f, fill = false).fillMaxWidth()
                    .verticalScroll(key(activeItem.id) { rememberScrollState() })
                    .heightIn(min = 95.dp).padding(horizontal = 22.dp, vertical = 12.dp),
                horizontalAlignment = if (isWordView) Alignment.CenterHorizontally else Alignment.Start,
                verticalArrangement = if (isWordView) Arrangement.Center else Arrangement.spacedBy(9.dp),
            ) {
                if (isWordView) {
                    ShadowingWordBody(
                        word = activeItem.text,
                        cue = cue,
                        activeReport = activeReport,
                        activeWordInfo = activeWordInfo,
                        activeWordSaved = activeWordSaved,
                        recording = recording,
                        canToggleVocab = request.onToggleVocab != null,
                        showInSentence = activeDrill == null && request.contextSentence != null,
                        pal = pal,
                        onPlayWord = { playOriginalAt(speed) },
                        onSlowPlay = {
                            speed = 0.75f
                            playOriginalAt(0.75f)
                        },
                        onToggleVocab = {
                            val word = activeItem.text
                            val ctx = if (activeDrill != null) {
                                if (baseMode == ShadowingPracticeMode.Para && paraWhole) fullText else items.getOrNull(currentIndex)?.text
                            } else {
                                request.contextSentence
                            }
                            val target = !activeWordSaved
                            scope.launch {
                                val saved = withContext(Dispatchers.IO) {
                                    request.onToggleVocab?.invoke(word, activeWordInfo, ctx, target) ?: false
                                }
                                val cur = drill
                                if (cur != null && cur.word == word) drill = cur.copy(saved = saved)
                                else wordSaved = saved
                            }
                        },
                        onPracticeInSentence = {
                            val ctxSentence = request.contextSentence ?: return@ShadowingWordBody
                            stopAllActive()
                            baseMode = ShadowingPracticeMode.Phrase
                            items = listOf(ShadowingPracticeItem("ctx-0", ctxSentence))
                            fullText = ctxSentence
                            currentIndex = 0
                            lastPcm = null
                            errorHint = null
                        },
                    )
                } else {
                    ShadowingSentenceBody(
                        item = activeItem,
                        dense = (baseMode == ShadowingPracticeMode.Para && paraWhole) || activeItem.text.length > 140,
                        effectiveLang = effectiveLang,
                        blindListen = blindListen,
                        peekRevealed = peekRevealed,
                        showTranslation = showTranslation,
                        busy = busy,
                        cue = cue,
                        activeReport = activeReport,
                        pal = pal,
                        onReveal = { peekRevealed = true },
                        onEnterDrill = ::enterDrill,
                    )
                }
            }

            if (busy || errorHint != null) Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(min = 28.dp)
                    .padding(horizontal = 18.dp)
                    .padding(bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
            ) {
                when {
                    analyzing -> {
                        CircularProgressIndicator(modifier = Modifier.size(12.dp), strokeWidth = 1.5.dp, color = pal.secondary)
                        Text(t("正在比对逐词发音与语速…"), style = YY.font(11.5f), color = pal.muted)
                    }
                    recording -> {
                        val weights = floatArrayOf(0.45f, 0.85f, 1.0f, 0.72f, 0.40f)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(1.8.dp)) {
                            weights.forEach { w ->
                                Box(
                                    Modifier
                                        .width(2.dp)
                                        .height((3.5f + 9f * liveLevel * w).coerceIn(4f, 12f).dp)
                                        .clip(CircleShape)
                                        .background(pal.orbRec),
                                )
                            }
                        }
                        Text(
                            t("正在收音 · %@", PodcastFormat.clock(liveSeconds)),
                            style = YY.font(11.5f, FontWeight.Medium, tnum = true),
                            color = pal.secondary,
                        )
                    }
                    errorHint != null -> {
                        Box(Modifier.size(5.5.dp).clip(CircleShape).background(pal.coral))
                        Text(errorHint.orEmpty(), style = YY.font(11.5f), color = pal.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            if (!busy) Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                Row(Modifier.clickable { if (playingOriginal) stopOriginal() else playOriginalAt(speed) }.height(44.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(if (playingOriginal) Icons.stop else Icons.play, if (playingOriginal) t("停止播放") else t("原声"), tint = pal.secondary,
                        modifier = Modifier.size(34.dp).background(pal.chipBg, CircleShape).padding(10.dp))
                    if (activePcm != null) Text(t("原声"), style = YY.font(12f), color = pal.secondary)
                }
                if (activePcm != null) {
                    ShadowNeutralChip(if (playingMine) Icons.stop else Icons.play, t("我的录音"), pal, compact = true, onClick = ::togglePlayMine)
                    if (playingMine || playingOriginal) ShadowingWave(cue.progress, pal, Modifier.weight(1f))
                    else Spacer(Modifier.weight(1f))
                    Text(t("对比回听"), modifier = Modifier.clickable { playOriginalAt(speed, ShadowFollowUp.Compare) }.padding(vertical = 12.dp),
                        style = YY.font(12f), color = pal.secondary)
                } else {
                    ShadowingWave(cue.progress, pal, Modifier.weight(1f).clickable {
                        if (playingOriginal) stopOriginal() else playOriginalAt(speed)
                    })
                    activeItem.durationSec?.let { Text(PodcastFormat.clock(it), style = YY.font(12f, tnum = true), color = pal.muted) }
                }
                Box {
                    Row(Modifier.clickable(enabled = !playingOriginal) { rateOpen = true }.padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(speed.toString() + "×", style = YY.font(12f), color = pal.secondary)
                        Icon(Icons.chevronDown, null, modifier = Modifier.size(11.dp), tint = pal.secondary)
                    }
                    DropdownMenu(rateOpen, { rateOpen = false }, containerColor = pal.surface) {
                        speeds.forEach { rate ->
                            DropdownMenuItem(text = { Text(rate.toString() + "×", color = pal.ink) },
                                onClick = { speed = rate; rateOpen = false })
                        }
                    }
                }
            }
            HorizontalDivider(Modifier.padding(horizontal = 20.dp), color = pal.hairline, thickness = 0.5.dp)
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                if (canStep) ShadowStep(true, currentIndex > 0, pal) { jumpTo(currentIndex - 1) }
                Spacer(Modifier.weight(1f))
                val armed = followUp == ShadowFollowUp.Record
                val tint = if (recording) pal.coral else pal.ok
                Row(Modifier.clip(CircleShape).background(if (recording) pal.coralSoft else pal.okSoft)
                    .clickable(enabled = !analyzing && permissionToken == null, role = Role.Button) {
                        when {
                            recording -> finishRecord()
                            armed -> stopOriginal()
                            listenFirst -> playOriginalAt(speed, ShadowFollowUp.Record)
                            else -> requestRecording()
                        }
                    }.heightIn(min = 44.dp).padding(horizontal = 23.dp),
                    horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(if (recording || armed) Icons.stop else Icons.microphoneFill, null, tint = tint, modifier = Modifier.size(15.dp))
                    Text(when {
                        recording -> t("停止跟读")
                        armed -> t("取消跟读")
                        listenFirst -> t("听后跟读")
                        else -> t("直接跟读")
                    }, style = YY.font(14f, FontWeight.SemiBold), color = tint, maxLines = 1)
                }
                Spacer(Modifier.weight(1f))
                if (canStep) ShadowStep(false, currentIndex < items.lastIndex, pal) { jumpTo(currentIndex + 1) }
            }
        }
    }
}

@Composable
private fun ShadowStep(previous: Boolean, enabled: Boolean, pal: ShadowingColors, onClick: () -> Unit) {
    Row(Modifier.heightIn(min = 44.dp).alpha(if (enabled) 1f else 0.4f).clickable(enabled = enabled, onClick = onClick),
        horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        val label = if (previous) t("上一句") else t("下一句")
        if (app.yuyue.L10n.chinese) {
            if (previous) Icon(Icons.chevronLeft, null, modifier = Modifier.size(11.dp), tint = pal.secondary)
            Text(label, style = YY.font(13f), color = pal.secondary, maxLines = 1)
            if (!previous) Icon(Icons.chevronRight, null, modifier = Modifier.size(11.dp), tint = pal.secondary)
        } else {
            Icon(if (previous) Icons.chevronLeft else Icons.chevronRight, label,
                modifier = Modifier.size(44.dp).padding(15.dp), tint = pal.secondary)
        }
    }
}

@Composable
private fun ShadowNeutralChip(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    text: String,
    pal: ShadowingColors,
    highlighted: Boolean = false,
    compact: Boolean = false,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .clip(CircleShape)
            .background(if (highlighted) pal.okSoft else pal.chipBg)
            .border(0.65.dp, if (highlighted) pal.okEdge else pal.hairline, CircleShape)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = if (compact) 9.dp else 11.dp, vertical = if (compact) 5.dp else 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.5.dp),
    ) {
        Icon(icon, null, tint = if (highlighted) pal.ok else pal.ink, modifier = Modifier.size(if (compact) 10.dp else 12.dp))
        Text(text, style = YY.font(if (compact) 11f else 12f, FontWeight.Medium), color = if (highlighted) pal.ok else pal.ink)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ShadowingWordBody(
    word: String,
    cue: ShadowingCue,
    activeReport: ShadowingReport?,
    activeWordInfo: ShadowingWordInfo?,
    activeWordSaved: Boolean,
    recording: Boolean,
    canToggleVocab: Boolean,
    showInSentence: Boolean,
    pal: ShadowingColors,
    onPlayWord: () -> Unit,
    onSlowPlay: () -> Unit,
    onToggleVocab: () -> Unit,
    onPracticeInSentence: () -> Unit,
) {
    val isCjk = ShadowingTextSplitter.containsCjk(word)
    val matched = activeReport?.let {
        it.accuracyPct.toInt() >= 95 || (it.tokens.size == 1 && it.tokens[0].kind == ShadowTokenKind.MATCHED)
    }
    var wordLayout by remember(word) { mutableStateOf<TextLayoutResult?>(null) }
    Text(
        text = word,
        onTextLayout = { wordLayout = it },
        textDecoration = if (cue.range != null) TextDecoration.Underline else null,
        fontFamily = YY.serif,
        fontSize = when {
            isCjk -> 32.sp
            word.length > 16 -> 28.sp
            else -> 32.sp
        },
        lineHeight = if (isCjk) 48.sp else 44.sp,
        color = if (cue.range != null || matched == true) pal.ok else pal.ink,
        textAlign = TextAlign.Center,
        modifier = Modifier
            .clip(RoundedCornerShape(10.dp))
            .clickable(enabled = !recording, onClick = onPlayWord)
            .padding(horizontal = 10.dp, vertical = 4.dp)
            .missedDots(wordLayout, if (matched == false && cue.range == null) listOf(word.indices) else emptyList(), pal.warn),
    )
    activeWordInfo?.phonetic?.takeIf { it.isNotBlank() }?.let { ph ->
        Spacer(Modifier.height(6.dp))
        Text(ph, fontFamily = FontFamily.Monospace, fontSize = 13.5.sp, color = pal.muted)
    }
    activeWordInfo?.meaning?.takeIf { it.isNotBlank() }?.let { meaning ->
        Spacer(Modifier.height(6.dp))
        Text(
            meaning,
            style = YY.font(13f),
            color = pal.secondary,
            textAlign = TextAlign.Center,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.widthIn(max = 310.dp),
        )
    }
    if (activeReport != null && matched != null) {
        Spacer(Modifier.height(14.dp))
        val heardText = activeReport.tokens.firstNotNullOfOrNull { it.heard?.trim()?.takeIf(String::isNotEmpty) }
        val verdictText = when {
            matched -> t("读准了")
            heardText != null -> t("听起来像「%@」，再试一次", heardText)
            else -> t("未识别到清晰发音，再试一次")
        }
        Row(
            modifier = Modifier
                .clip(CircleShape)
                .background(if (matched) pal.okSoft else pal.coralSoft)
                .border(0.5.dp, if (matched) pal.okEdge else pal.coralEdge, CircleShape)
                .padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(Modifier.size(6.dp).clip(CircleShape).background(if (matched) pal.ok else pal.coral))
            Text(
                verdictText,
                style = YY.font(12.5f, if (matched) FontWeight.SemiBold else FontWeight.Medium),
                color = if (matched) pal.ok else pal.coral,
            )
        }
    }
    Spacer(Modifier.height(16.dp))
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (matched == false) {
            ShadowNeutralChip(icon = Icons.speakerWave, text = t("0.75× 慢读"), pal = pal, onClick = onSlowPlay)
        }
        if (canToggleVocab && ShadowingTextSplitter.cleanLookupToken(word).isNotEmpty()) {
            ShadowNeutralChip(
                icon = if (activeWordSaved) Icons.check else Icons.add,
                text = if (activeWordSaved) t("已收生词本") else t("生词本"),
                highlighted = activeWordSaved,
                pal = pal,
                onClick = onToggleVocab,
            )
        }
        if (showInSentence) {
            ShadowNeutralChip(icon = Icons.chevronRight, text = t("在原句中练"), pal = pal, onClick = onPracticeInSentence)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ShadowingSentenceBody(
    item: ShadowingPracticeItem,
    dense: Boolean,
    effectiveLang: String,
    blindListen: Boolean,
    peekRevealed: Boolean,
    showTranslation: Boolean,
    busy: Boolean,
    cue: ShadowingCue,
    activeReport: ShadowingReport?,
    pal: ShadowingColors,
    onReveal: () -> Unit,
    onEnterDrill: (String) -> Unit,
) {
    val text = item.text
    val isUnspaced = ShadowingTextSplitter.isUnspacedLanguage(effectiveLang, text)
    if (blindListen && !peekRevealed && activeReport == null) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(min = 86.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(pal.chipBg)
                .border(0.5.dp, pal.hairline, RoundedCornerShape(14.dp))
                .padding(7.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        ) {
            Icon(Icons.ear, null, tint = pal.muted, modifier = Modifier.size(22.dp))
            Text(t("盲听中 · 先听原句再开口跟读"), style = YY.font(13f), color = pal.secondary)
            ShadowNeutralChip(icon = Icons.eye, text = t("查看原文"), pal = pal, onClick = onReveal)
        }
        return
    }
    val size = if (dense) 17.5.sp else 21.sp
    val issues = remember(text, activeReport) {
        shadowingAlignment(text, activeReport).filter { it.second.kind != ShadowTokenKind.MATCHED }.map { it.first }
    }
    val sounding = cue.range
    if (isUnspaced) {
        var layout by remember(text) { mutableStateOf<TextLayoutResult?>(null) }
        val line = buildAnnotatedString {
            append(text)
            issues.forEach { addStyle(SpanStyle(color = pal.warn), it.first, it.last + 1) }
            if (sounding != null && sounding.last < text.length) {
                addStyle(
                    SpanStyle(color = pal.ok, background = pal.okSoft, textDecoration = TextDecoration.Underline),
                    sounding.first,
                    sounding.last + 1,
                )
            }
        }
        Text(
            line,
            fontFamily = YY.serif,
            fontSize = size,
            lineHeight = 30.sp,
            color = pal.ink,
            onTextLayout = { layout = it },
            modifier = Modifier.missedDots(layout, issues.filterNot { it.overlaps(sounding) }, pal.warn),
        )
    } else {
        val words = remember(text) { Regex("""\S+""").findAll(text).toList() }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            words.forEach { part ->
                val word = part.value
                val active = part.range.overlaps(sounding)
                val missed = issues.any { it.overlaps(part.range) }
                var layout by remember(word) { mutableStateOf<TextLayoutResult?>(null) }
                Text(
                    word,
                    fontFamily = YY.serif,
                    fontSize = size,
                    color = if (active) pal.ok else if (missed) pal.warn else pal.ink,
                    textDecoration = if (active) TextDecoration.Underline else null,
                    onTextLayout = { layout = it },
                    modifier = Modifier
                        .clickable(enabled = !busy) { onEnterDrill(word) }
                        .background(if (active) pal.okSoft else Color.Transparent, RoundedCornerShape(4.dp))
                        .missedDots(layout, if (missed && !active) listOf(word.indices) else emptyList(), pal.warn),
                )
            }
        }
    }
    item.translation?.takeIf { showTranslation && it.isNotBlank() }?.let {
        Text(it, style = YY.font(14f), color = pal.muted)
    }
    if (activeReport != null) {
        val tokenIssues = activeReport.tokens.filter { it.kind != ShadowTokenKind.MATCHED }
            .distinctBy { it.expected to it.heard }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(activeReport.accuracyPct.toInt().toString() + "%", style = YY.font(12f), color = pal.secondary)
            activeReport.paceRatio?.let { Text(String.format(Locale.US, "%.2f×", it), style = YY.font(12f), color = pal.secondary) }
            if (activeReport.hesitationCount > 0u) Text(t("· 卡顿 %lld", activeReport.hesitationCount.toLong()), style = YY.font(12f), color = pal.secondary)
            if (tokenIssues.isEmpty()) Text(t("· 全句准确"), style = YY.font(12f), color = pal.secondary)
        }
        tokenIssues.forEach { issue ->
            Row(
                Modifier.fillMaxWidth().clickable(enabled = !busy) { onEnterDrill(issue.expected) }.heightIn(min = 36.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    if (issue.heard.isNullOrBlank()) t("未听到") + " " + issue.expected else issue.expected + " → " + issue.heard,
                    modifier = Modifier.weight(1f),
                    style = YY.font(13f),
                    color = pal.warn,
                )
                Text(t("单练"), style = YY.font(13f), color = pal.secondary)
                Icon(Icons.chevronRight, null, tint = pal.secondary, modifier = Modifier.size(12.dp))
            }
        }
    }
}
