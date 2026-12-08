package app.yuyue.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ResolveInfo
import android.speech.tts.TextToSpeech
import android.view.MotionEvent
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYSheetHeader
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.UUID
import kotlin.coroutines.resume
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.text.style.TextOverflow
import app.yuyue.design.YYMotion

/** 设置 · 外文, as on Apple. */
object ForeignPrefs {
    const val SPEAK = "foreign.speak"
    const val ACCENT = "foreign.accent"
    const val MARK = "foreign.mark"
    const val GLOSS = "foreign.gloss"
    const val LEVEL = "foreign.glossLevel"
    const val GLOSS_VOCAB = "foreign.glossVocab"
    const val AI_TRANSLATE = "foreign.aiTranslate"
    const val EXPAND_DEFINITION = "foreign.expandDefinition"
    const val DEFINITION_TALL = "foreign.definitionTall"

    fun definitionHeight(readerHeight: Dp, tall: Boolean): Dp {
        val hardMax = (readerHeight - 150.dp).coerceAtLeast(120.dp)
        return (readerHeight * if (tall) 0.68f else 0.42f).coerceIn(120.dp, hardMax)
    }

    /** 点词时读出来. */
    val speaks get() = Prefs.bool(SPEAK, true)
    /** 生词在所有书里标出来. */
    val marks get() = Prefs.bool(MARK, true)
    /** 在难词上方写释义. */
    val glosses get() = Prefs.bool(GLOSS, true)
    val level: Int get() = Prefs.int(LEVEL, 3)
    val glossVocabOnly get() = Prefs.bool(GLOSS_VOCAB, false)
    /** 优先用书伴模型翻译整页与整句. */
    val aiTranslate get() = Prefs.bool(AI_TRANSLATE, true)
    /** en-GB or en-US. */
    val accent get() = Prefs.string(ACCENT, "en-GB")
}

/** 书伴逐段译文对照（含外文译中、文言译现代白话）与按章本地缓存. */
object ParagraphTranslation {
    enum class Target {
        ZhModern,
        ZhHans,
        En,
        ;

        val htmlLang: String
            get() = when (this) {
                ZhModern -> "zh-Hans"
                ZhHans -> if (app.yuyue.L10n.traditional) "zh-Hant" else "zh-Hans"
                En -> "en"
            }

        val cacheTag: String
            get() = when (this) {
                ZhModern -> "zh-baihua"
                ZhHans -> if (app.yuyue.L10n.traditional) "zh-Hant" else "zh-Hans"
                En -> "en"
            }

        val systemPrompt: String
            get() = when (this) {
                ZhModern ->
                    "把下面按编号排列的原文逐段译为通顺自然的现代简体白话文（若某段已是明白晓畅的现代汉语，则简明释义或保持通顺直译）。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
                ZhHans -> {
                    val chinese = if (app.yuyue.L10n.traditional) "繁體中文" else "简体中文"
                    "把下面按编号排列的原文逐段准确、自然地译为${chinese}。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
                }
                En ->
                    "Translate each numbered paragraph below naturally and accurately into English. Strictly keep the leading [number] marker for each paragraph, one translation per number, without merging, skipping, or adding extra commentary."
            }
    }

    fun target(texts: List<String>, bookLanguage: String?, uiChinese: Boolean): Target {
        val prefix = bookLanguage?.lowercase()?.substringBefore('-')?.substringBefore('_').orEmpty()
        val sample = texts.take(8).joinToString("")
        var hasKana = false
        var hanCount = 0
        var letterCount = 0
        var i = 0
        while (i < sample.length) {
            val cp = sample.codePointAt(i)
            if (cp in 0x3040..0x30FF) hasKana = true
            if (Character.UnicodeScript.of(cp) == Character.UnicodeScript.HAN) hanCount++
            if (Character.isLetter(cp)) letterCount++
            i += Character.charCount(cp)
        }
        val isChineseSource = !hasKana && prefix != "ja" && prefix != "ko" &&
            (prefix == "zh" || (letterCount > 0 && hanCount.toDouble() / letterCount.toDouble() >= 0.45))
        return if (uiChinese) {
            if (isChineseSource) Target.ZhModern else Target.ZhHans
        } else {
            if (!isChineseSource && prefix == "en") Target.ZhHans else Target.En
        }
    }

    fun parseNumbered(raw: String, count: Int): List<String?> {
        if (count <= 0) return emptyList()
        val cleaned = app.yuyue.companion.BookCompanion.stripThinking(raw).first.trim()
        if (cleaned.isEmpty()) return List(count) { null }
        val out = MutableList<String?>(count) { null }
        var currentIndex: Int? = null
        val buffer = mutableListOf<String>()
        fun flush() {
            val idx = currentIndex ?: return
            if (idx in out.indices) {
                val joined = buffer.joinToString("\n").trim()
                if (joined.isNotEmpty()) out[idx] = joined
            }
        }
        for (line in cleaned.lines()) {
            val hit = matchBracketTag(line)
            if (hit != null && hit.first in 1..count) {
                flush()
                currentIndex = hit.first - 1
                buffer.clear()
                if (hit.second.isNotEmpty()) buffer += hit.second
            } else if (currentIndex != null) {
                buffer += line
            }
        }
        flush()
        if (out.any { it != null }) return out
        if (count == 1) {
            val single = matchBracketTag(cleaned)?.second?.trim()?.ifEmpty { null } ?: cleaned
            return listOf(single.ifEmpty { null })
        }
        return out
    }

    private fun matchBracketTag(line: String): Pair<Int, String>? {
        val trimmed = line.trimStart(' ', '\t')
        val close = when (trimmed.firstOrNull()) {
            '[' -> ']'
            '【' -> '】'
            else -> return null
        }
        val afterOpen = trimmed.drop(1)
        val digits = afterOpen.takeWhile { it.isDigit() }
        val num = digits.toIntOrNull() ?: return null
        val afterDigits = afterOpen.drop(digits.length)
        if (afterDigits.firstOrNull() != close) return null
        val rest = afterDigits.drop(1).trimStart(' ', '\t', ':', '：')
        return num to rest
    }

    fun batches(texts: List<String>, maxItems: Int = 10, maxChars: Int = 2600): List<List<String>> {
        val result = mutableListOf<List<String>>()
        var current = mutableListOf<String>()
        var chars = 0
        for (t in texts) {
            if (t.isEmpty()) continue
            if (current.isNotEmpty() && (current.size >= maxItems || chars + t.length > maxChars)) {
                result += current
                current = mutableListOf()
                chars = 0
            }
            current += t
            chars += t.length
        }
        if (current.isNotEmpty()) result += current
        return result
    }

    suspend fun loadCache(file: java.io.File): MutableMap<String, String> = withContext(Dispatchers.IO) {
        val out = mutableMapOf<String, String>()
        if (!file.isFile) return@withContext out
        runCatching {
            val obj = org.json.JSONObject(file.readText())
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val v = obj.optString(k, "")
                if (v.isNotEmpty()) out[k] = v
            }
        }
        out
    }

    suspend fun saveCache(file: java.io.File, map: Map<String, String>) = withContext(Dispatchers.IO) {
        if (map.isEmpty()) return@withContext
        runCatching {
            file.parentFile?.mkdirs()
            val obj = org.json.JSONObject()
            for ((k, v) in map) obj.put(k, v)
            val tmp = java.io.File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(obj.toString())
            tmp.renameTo(file)
        }
    }
}

/** The short meaning, as the card shows it: "fortune /ˈfɔːtʃuːn/ n. 财富，大笔的钱；运气". */
data class WordDefinition(val headword: String, val phonetic: String?, val lines: List<String>) {
    /** "n. 财富，大笔的钱" for the 生词本. */
    val line: String get() = lines.firstOrNull() ?: ""
}

/** 点词's dictionary on Android: ECDICT, trimmed by scripts/ecdict-android.py. Android has no system
 *  dictionary like Apple's; this one is English–Chinese, as the reader most often needs. */
object Dictionary {
    @Volatile private var lines: Array<String>? = null

    private fun load(context: Context): Array<String> = lines ?: synchronized(this) {
        lines ?: context.assets.open("ecdict.tsv").bufferedReader().useLines { s -> s.filter { !it.startsWith("#") }.toList().toTypedArray() }.also { lines = it }
    }

    private fun find(all: Array<String>, word: String): String? {
        var lo = 0
        var hi = all.size - 1
        while (lo <= hi) {
            val mid = (lo + hi) ushr 1
            val key = all[mid].substringBefore('\t')
            val c = key.compareTo(word)
            when {
                c < 0 -> lo = mid + 1
                c > 0 -> hi = mid - 1
                else -> return all[mid]
            }
        }
        return null
    }

    /** The word, or the word it is a form of (went → go, happier → happy). */
    suspend fun define(context: Context, word: String): WordDefinition? = withContext(Dispatchers.IO) {
        val all = load(context)
        var w = word.lowercase().trim('\'', '’', '-', '.')
        var row = find(all, w)
        // A plural or a tense the dictionary has under its word.
        row?.split('\t')?.let { if (it.size == 2 && it[1].startsWith("=")) { w = it[1].drop(1); row = find(all, w) } }
        if (row == null && w.endsWith("'s")) { w = w.dropLast(2); row = find(all, w) }
        val parts = row?.split('\t') ?: return@withContext null
        if (parts.size < 3) return@withContext null
        WordDefinition(parts[0], parts[1].ifEmpty { null }?.let { "/$it/" }, parts[2].split("\\n"))
    }
}

/** The word tapped, and what its card shows. */
data class WordLookup(
    val word: String,
    val section: Int,
    val start: TextPoint,
    val end: TextPoint,
    /** The sentence it was met in. */
    val context: String,
    val rect: TextRect?,
    val definition: WordDefinition? = null,
    /** 本书出现 12 次. */
    val count: Int? = null,
    /** In the 生词本 already. */
    val kept: Boolean = false,
    /** The imported MDict dictionary it came from, and its whole entry (完整释义). */
    val dictionary: String? = null,
    val html: String? = null,
    val id: UUID = UUID.randomUUID(),
) {
    /** What goes into the 生词本: the dictionary's headword, or the word as tapped. */
    val headword: String
        get() = definition?.headword ?: if (word.drop(1) == word.drop(1).lowercase()) word.lowercase() else word

    enum class TapAction {
        LOOK_UP,
        DISMISS,
    }

    companion object {
        /** Decides whether a tap while a word card is open transitions directly to the next word or dismisses it. */
        fun resolveTap(
            current: WordLookup?,
            section: Int,
            tappedStart: TextPoint?,
            tappedEnd: TextPoint?,
            hasWord: Boolean,
            hasLink: Boolean,
            hasMark: Boolean,
        ): TapAction {
            if (!hasWord || hasLink || hasMark) return TapAction.DISMISS
            if (current != null &&
                tappedStart != null &&
                tappedEnd != null &&
                current.section == section &&
                current.start == tappedStart &&
                current.end == tappedEnd
            ) {
                return TapAction.DISMISS
            }
            return TapAction.LOOK_UP
        }
    }
}

/** The book's words are read out in the book's language, English in the accent chosen. */
object WordVoice {
    private var tts: TextToSpeech? = null

    fun say(context: Context, text: String, language: String) {
        val existing = tts
        if (existing == null) {
            lateinit var created: TextToSpeech
            created = TextToSpeech(context.applicationContext) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    tts = created
                    speak(text, language)
                } else {
                    runCatching { created.shutdown() }
                    if (tts === created) tts = null
                }
            }
            tts = created
            return
        }
        existing.stop()
        speak(text, language)
    }

    private fun speak(text: String, language: String) {
        val engine = tts ?: return
        val tag = if (language.lowercase().startsWith("en")) ForeignPrefs.accent else language
        engine.language = Locale.forLanguageTag(tag)
        engine.setSpeechRate(0.9f)
        engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "word")
    }
}

/** Pure layout math for [WordCardHost] and [DictEntryWeb] height conversion. */
internal object WordCardLayout {
    data class Placement(
        val x: Int,
        val y: Int,
        val placeBelow: Boolean,
        val originX: Float,
        val originY: Float,
    )

    /**
     * Converts Android WebView's CSS-pixel [contentHeightCss] into view pixels using floor so
     * fractional display densities (e.g. 2.625, 2.75, 2.8125, 3.0625) cannot inflate past the
     * integer CSS height boundary.
     */
    fun contentHeightPx(contentHeightCss: Int, scale: Float): Int {
        if (contentHeightCss <= 0 || !scale.isFinite() || scale <= 0f) return 0
        return kotlin.math.floor(contentHeightCss * scale.toDouble()).toInt().coerceAtLeast(1)
    }

    fun place(
        containerWidthPx: Int,
        containerHeightPx: Int,
        cardWidthPx: Int,
        cardHeightPx: Int,
        horizontalInsetPx: Float,
        wordTopPx: Float,
        wordBottomPx: Float,
        wordMidXPx: Float?,
        minYPx: Float,
        bottomMarginPx: Float,
        gapPx: Float,
    ): Placement {
        val maxY = (containerHeightPx - cardHeightPx - bottomMarginPx).coerceAtLeast(minYPx)
        val belowCandidate = wordBottomPx + gapPx
        val aboveCandidate = wordTopPx - cardHeightPx - gapPx
        val placeBelow = belowCandidate <= maxY ||
            (aboveCandidate < minYPx && (containerHeightPx - wordBottomPx) >= (wordTopPx - minYPx))
        val y = (if (placeBelow) belowCandidate else aboveCandidate).coerceIn(minYPx, maxY)
        val x = ((containerWidthPx - cardWidthPx) / 2f).coerceAtLeast(0f)
        val visualWidth = (cardWidthPx - horizontalInsetPx * 2f).coerceAtLeast(1f)
        val visualLeft = x + horizontalInsetPx
        val originX = if (wordMidXPx != null && visualWidth > 1f) {
            ((wordMidXPx - visualLeft) / visualWidth).coerceIn(0.15f, 0.85f)
        } else {
            0.5f
        }
        return Placement(
            x = kotlin.math.round(x).toInt(),
            y = kotlin.math.round(y).toInt(),
            placeBelow = placeBelow,
            originX = originX,
            originY = if (placeBelow) 0f else 1f,
        )
    }
}

/** Host that animates [WordCardBody] entrance and exit from the tapped word's direction. */
@Composable
fun WordCardHost(model: ReaderModel) {
    val active = model.lookup
    var shown by remember { mutableStateOf<WordLookup?>(null) }
    val progress = remember { Animatable(0f) }
    var animatedId by remember { mutableStateOf<UUID?>(null) }
    if (active != null) shown = active
    val lookup = active ?: shown ?: return

    val expectsFullOnOpen = remember(lookup.id) {
        lookup.html != null && Prefs.bool(ForeignPrefs.EXPAND_DEFINITION, true)
    }
    var full by remember(lookup.id) { mutableStateOf(expectsFullOnOpen) }
    var measuredId by remember { mutableStateOf<UUID?>(null) }
    var timedOutId by remember { mutableStateOf<UUID?>(null) }
    val waitingForWeb = active != null && expectsFullOnOpen && full &&
        measuredId != lookup.id && timedOutId != lookup.id

    LaunchedEffect(lookup.id, waitingForWeb) {
        if (waitingForWeb) {
            kotlinx.coroutines.delay(200)
            timedOutId = lookup.id
        }
    }

    val targetVisible = active != null && !waitingForWeb
    val reduce = YYMotion.isReduceMotion()
    LaunchedEffect(active != null, targetVisible, lookup.id) {
        if (targetVisible) {
            if (animatedId != lookup.id) {
                progress.snapTo(0f)
                animatedId = lookup.id
            }
            if (progress.value < 1f) {
                progress.animateTo(1f, YYMotion.quick())
            }
        } else if (active == null) {
            if (progress.value > 0f) {
                progress.animateTo(0f, YYMotion.exit())
            }
            if (model.lookup == null) {
                shown = null
                animatedId = null
            }
        } else {
            progress.snapTo(0f)
        }
    }

    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val maxCardHeight = (maxHeight - 68.dp).coerceAtLeast(0.dp)
        val wordTopPx = with(density) { (lookup.rect?.y ?: 200.0).toFloat().dp.toPx() }
        val wordBottomPx = with(density) { (lookup.rect?.let { it.y + it.height } ?: 220.0).toFloat().dp.toPx() }
        val wordMidXPx = lookup.rect?.let { with(density) { (it.x + it.width / 2.0).toFloat().dp.toPx() } }
        val minYPx = with(density) { 56.dp.toPx() }
        val bottomMarginPx = with(density) { 12.dp.toPx() }
        val gapPx = with(density) { 10.dp.toPx() }
        val horizontalInsetPx = with(density) { 16.dp.toPx() }
        val webFallbackHeight = if (timedOutId == lookup.id) 96.dp else 24.dp

        Layout(
            content = {
                WordCardBody(
                    model = model,
                    lookup = lookup,
                    readerHeight = maxHeight,
                    full = full,
                    interactive = active != null,
                    onToggleFull = { full = !full },
                    webFallbackHeight = webFallbackHeight,
                    onWebMeasured = { measuredId = lookup.id },
                    modifier = Modifier.heightIn(max = maxCardHeight),
                )
            },
            modifier = Modifier.fillMaxSize(),
        ) { measurables, constraints ->
            val placeable = measurables.first().measure(constraints.copy(minWidth = 0, minHeight = 0))
            val p = WordCardLayout.place(
                containerWidthPx = constraints.maxWidth,
                containerHeightPx = constraints.maxHeight,
                cardWidthPx = placeable.width,
                cardHeightPx = placeable.height,
                horizontalInsetPx = horizontalInsetPx,
                wordTopPx = wordTopPx,
                wordBottomPx = wordBottomPx,
                wordMidXPx = wordMidXPx,
                minYPx = minYPx,
                bottomMarginPx = bottomMarginPx,
                gapPx = gapPx,
            )
            layout(constraints.maxWidth, constraints.maxHeight) {
                placeable.placeWithLayer(p.x, p.y) {
                    val t = progress.value
                    // Keep a sub-LSB non-zero alpha while probing initial WebView height so
                    // Android's view/HWUI pipeline commits the frame for postVisualStateCallback.
                    alpha = if (waitingForWeb) 0.001f else t
                    val s = if (reduce || waitingForWeb) 1f else 0.92f + 0.08f * t
                    scaleX = s
                    scaleY = s
                    transformOrigin = TransformOrigin(p.originX, p.originY)
                }
            }
        }
    }
}

@Composable
private fun WordCardBody(
    model: ReaderModel,
    lookup: WordLookup,
    readerHeight: Dp,
    full: Boolean,
    interactive: Boolean,
    onToggleFull: () -> Unit,
    webFallbackHeight: Dp,
    onWebMeasured: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val tint = YY.tint
    val shape = RoundedCornerShape(14.dp)
    var tall by remember { mutableStateOf(Prefs.bool(ForeignPrefs.DEFINITION_TALL, false)) }
    val definitionHeight = ForeignPrefs.definitionHeight(readerHeight, tall)
    Column(
        Modifier.padding(horizontal = 16.dp).widthIn(max = 340.dp).fillMaxWidth()
            .then(modifier)
            .shadow(16.dp, shape).clip(shape).background(YY.c.card).border(0.5.dp, YY.c.line, shape)
            .then(if (interactive) Modifier.pointerInput(Unit) { detectTapGestures {} } else Modifier)
            .padding(start = 16.dp, end = 16.dp, top = if (full && lookup.html != null) 8.dp else 14.dp, bottom = 12.dp),
    ) {
        if (full && lookup.html != null) {
            Box(
                Modifier
                    .fillMaxWidth()
                    .clickable(onClickLabel = t(if (tall) "恢复适中高度" else "展开更高释义")) {
                        tall = !tall
                        Prefs.set(ForeignPrefs.DEFINITION_TALL, tall)
                    }
                    .padding(bottom = 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.width(36.dp).height(4.dp).clip(CircleShape).background(YY.c.t3.copy(alpha = 0.35f)))
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    lookup.definition?.headword ?: lookup.word,
                    fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 21.sp, color = YY.c.t1,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false).alignByBaseline(),
                )
                lookup.definition?.phonetic?.let {
                    Text(it, fontSize = 11.5.sp, color = YY.c.t2, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.alignByBaseline())
                }
            }
            Box(Modifier.size(40.dp).clip(CircleShape).clickable(onClickLabel = t("再读一遍")) { model.say(lookup.word) }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(28.dp).background(YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.speakerWave, t("再读一遍"), tint = YY.c.t1, modifier = Modifier.size(14.dp))
                }
            }
        }
        val meaning: @Composable () -> Unit = {
            val d = lookup.definition
            if (d != null) {
                Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    for (line in d.lines) {
                        val pos = Regex("""^([a-z]+\.)\s*""").find(line)
                        Text(
                            buildAnnotatedString {
                                if (pos != null) withStyle(SpanStyle(fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, color = YY.c.t3)) { append(pos.groupValues[1] + " ") }
                                append(if (pos != null) line.substring(pos.range.last + 1) else line)
                            },
                            fontSize = 13.sp, color = YY.c.t1,
                        )
                    }
                }
            } else {
                Text(t("词典里没有这个词。"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.padding(top = 6.dp))
            }
        }
        val html = lookup.html
        if (full && html != null) {
            key(lookup.id) {
                DictEntryWeb(
                    html = html,
                    maxHeight = definitionHeight,
                    fallbackHeight = webFallbackHeight,
                    onMeasured = onWebMeasured,
                    modifier = Modifier.weight(1f, fill = false).padding(top = 8.dp).fillMaxWidth(),
                )
            }
            phrase(lookup)?.let { Text(it, fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, fontSize = 11.5.sp, color = YY.c.t1, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp)) }
        } else {
            key(lookup.id) {
                Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState())) {
                    meaning()
                    phrase(lookup)?.let { Text(it, fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, fontSize = 11.5.sp, color = YY.c.t1, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp)) }
                }
            }
        }
        Box(Modifier.padding(top = 12.dp).fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(Modifier.padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val from = lookup.dictionary ?: t("英汉词典（内置）")
            val n = lookup.count ?: 0
            Text(
                if (n == 1) t("%@ · 本书只出现这一次", from) else if (n > 1) t("%@ · 本书出现 %lld 次", from, n) else from,
                fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
            )
            if (lookup.html != null) {
                Box(
                    Modifier.heightIn(min = 32.dp).background(YY.c.inset, CircleShape).clip(CircleShape).clickable(onClick = onToggleFull).padding(horizontal = 12.dp, vertical = 5.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(if (full) t("收起释义") else t("完整释义"), fontSize = 11.5.sp, color = YY.c.t1, maxLines = 1)
                }
            }
            Row(
                Modifier.heightIn(min = 32.dp).background(if (lookup.kept) YY.c.inset else tint.black, CircleShape).clip(CircleShape).clickable { model.keep(!lookup.kept) }.padding(horizontal = 12.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(if (lookup.kept) Icons.check else Icons.add, null, tint = if (lookup.kept) YY.c.t1 else tint.onBlack, modifier = Modifier.size(13.dp))
                Text(if (lookup.kept) t("在生词本里") else t("加入生词本"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = if (lookup.kept) YY.c.t1 else tint.onBlack, maxLines = 1)
            }
        }
    }
}

/** A few words either side of it in the sentence: "in possession of a good fortune". */
private fun phrase(l: WordLookup): String? {
    val words = l.context.split(' ').filter { it.isNotEmpty() }
    val i = words.indexOfFirst { it.lowercase().contains(l.word.lowercase()) }
    if (i < 0) return null
    val from = maxOf(0, i - 4)
    val to = minOf(words.size - 1, i + 1)
    val core = words.subList(from, to + 1).joinToString(" ").trim(',', ';', ':', '“', '”', '"', '\'', '‘', '’')
    return (if (from > 0) "…" else "") + core + (if (to < words.size - 1) "…" else "")
}

// MARK: The model's side

/** Read in a language other than Chinese, Japanese or Korean: words can be looked up. */
val ReaderModel.isForeign: Boolean
    get() = isForeignLanguage(detail?.summary?.language)

private fun isForeignLanguage(language: String?): Boolean =
    !language.isNullOrEmpty() && listOf("zh", "ja", "ko", "und").none { language.startsWith(it, ignoreCase = true) }

private fun ReaderModel.languageAt(section: Int): String? =
    detail?.sections?.getOrNull(section)?.lang?.takeUnless { it.isBlank() || it.startsWith("und") } ?: detail?.summary?.language

fun ReaderModel.isForeignSection(section: Int): Boolean = isForeignLanguage(languageAt(section))

/** Shows the word's card and says it. */
suspend fun ReaderModel.look(word: org.json.JSONObject) {
    val start = word.optJSONObject("start")?.let { TextPoint(it.optInt("s"), it.optInt("o")) } ?: return
    val end = word.optJSONObject("end")?.let { TextPoint(it.optInt("s"), it.optInt("o")) } ?: return
    val text = word.optString("text").ifEmpty { return }
    val rect = word.optJSONObject("rect")?.let { TextRect(it.optDouble("x"), it.optDouble("y"), it.optDouble("width"), it.optDouble("height")) }
    dismissCards()
    val tappedSection = section
    // The dictionaries the reader imported first, then the one built in.
    val (entry, words) = withContext(Dispatchers.IO) {
        runCatching { core.lookUp(text) }.getOrNull() to runCatching { core.words() }.getOrDefault(emptyList())
    }
    val definition = entry?.let { WordDefinition(it.headword, null, listOf(it.summary)) } ?: Dictionary.define(context, text)
    if (section != tappedSection) return
    val hit = WordLookup(text, tappedSection, start, end, word.optString("sentence"), rect, definition, dictionary = entry?.dictionary, html = entry?.html)
    val l = hit.copy(kept = words.any { it.word.equals(hit.headword, true) && !it.known })
    lookup = l
    pager.setLooking(tappedSection, start, end)
    if (ForeignPrefs.speaks) say(text)
    val count = withContext(Dispatchers.IO) { runCatching { core.bookWordCount(bookID, l.headword).toInt() }.getOrNull() }
    lookup?.takeIf { it.id == l.id }?.let {
        lookup = it.copy(count = count)
    }
}

fun ReaderModel.closeLookup() {
    if (lookup == null) return
    lookup = null
    pager.setLooking(null, null, null)
}

fun ReaderModel.say(text: String) =
    WordVoice.say(context, text, languageAt(section)?.takeIf(::isForeignLanguage) ?: "en")

/** 加入生词本, or out of it again. */
fun ReaderModel.keep(on: Boolean) {
    val l = lookup ?: return
    try {
        if (on) {
            core.addWord(l.headword, l.definition?.phonetic, l.definition?.line, bookID, l.section.toUInt(), maxOf(0, l.start.s).toUInt(), l.context)
            show(Library.Toast(Library.Toast.Icon.Check, t("加入了生词本"), l.headword))
        } else {
            core.deleteWord(l.headword)
        }
        lookup = l.copy(kept = on)
        loadVocab()
        library.notesChanged()
    } catch (e: Exception) {
        failure = Library.message(e)
    }
}

/** 生词本 words still being learned, for the dotted line; and 难词注释 again. */
fun ReaderModel.loadVocab() {
    if (!isForeign) return
    val words = runCatching { core.words() }.getOrDefault(emptyList())
    pager.setVocab(if (ForeignPrefs.marks) words.filter { !it.known }.map { it.word } else emptyList())
    pager.refreshGlosses()
}

/** 译 in the tools. */
/** Reading translation display mode: original only, side-by-side bilingual, or translation only. */
enum class TranslateMode(val key: String) {
    OFF("off"),
    BILINGUAL("bilingual"),
    ONLY("only");

    companion object {
        fun of(raw: String): TranslateMode = entries.firstOrNull { it.key == raw } ?: OFF
    }
}

fun ReaderModel.setTranslateMode(mode: TranslateMode) {
    if (mode != TranslateMode.OFF && !isForeign && CompanionConfig.current?.isReady != true) {
        show(Library.Toast(Library.Toast.Icon.Error, t("先在「设置 · 书伴」里配好模型，才能译文对照"), ""))
        return
    }
    translateMode = mode
    if (mode != TranslateMode.OFF) lastActiveTranslateMode = mode
    Prefs.set("translateMode.$bookID", mode.key)
    pager.setTranslating(mode != TranslateMode.OFF, only = mode == TranslateMode.ONLY)
}

fun ReaderModel.setTranslateShown(on: Boolean) {
    setTranslateMode(if (on) (if (lastActiveTranslateMode == TranslateMode.OFF) TranslateMode.BILINGUAL else lastActiveTranslateMode) else TranslateMode.OFF)
}

private suspend fun ReaderModel.translateParagraphs(section: Int, texts: List<String>): Pair<List<String?>, String> {
    if (texts.isEmpty()) return emptyList<String?>() to "zh-Hans"
    val target = ParagraphTranslation.target(texts, detail?.summary?.language, app.yuyue.L10n.chinese)
    val cfg = CompanionConfig.current
    if ((ForeignPrefs.aiTranslate || !isForeign) && cfg != null && cfg.isReady) {
        val cacheFile = java.io.File(library.dataDir, "translations/$bookID/s$section-${target.cacheTag}.json")
        val cache = ParagraphTranslation.loadCache(cacheFile)
        val missing = texts.map { it.trim() }.filter { it.isNotEmpty() && cache[it] == null }.distinct()
        var aiError: String? = null
        for (batch in ParagraphTranslation.batches(missing)) {
            val prompt = batch.mapIndexed { idx, line -> "[${idx + 1}] $line" }.joinToString("\n\n")
            try {
                val raw = Companion.answer(cfg, target.systemPrompt, prompt, maxTokens = 2048, fast = true)
                val parsed = ParagraphTranslation.parseNumbered(raw, batch.size)
                var wrote = false
                for ((src, dst) in batch.zip(parsed)) {
                    if (!dst.isNullOrEmpty()) {
                        cache[src] = dst
                        wrote = true
                    }
                }
                if (wrote) ParagraphTranslation.saveCache(cacheFile, cache)
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                aiError = Companion.message(e)
                break
            }
        }
        val mapped = texts.map { cache[it.trim()] }
        if (mapped.any { it != null }) {
            translateFailure = null
            return mapped to target.htmlLang
        }
        translateFailure = aiError
    }
    if (isForeign && android.os.Build.VERSION.SDK_INT >= 31) {
        val local = texts.map { src ->
            if (src.isBlank()) null else SystemTranslator.translate(context, src, detail?.summary?.language)
        }
        if (local.any { it != null }) {
            translateFailure = null
            return local to target.htmlLang
        }
    }
    if (translateFailure == null) {
        translateFailure = t("先在「设置 · 书伴」里配好模型，才能译文对照")
    }
    return List(texts.size) { null } to target.htmlLang
}

/** Turns on what a book's translation & foreign tools need: 译文对照, 点词, 生词, and 难词注释. */
fun ReaderModel.setUpForeign() {
    if (detail?.summary?.format == uniffi.yuyue_core.BookFormat.PDF) return
    pager.translator = { section, texts -> translateParagraphs(section, texts) }
    pager.onTranslateFailed = {
        setTranslateShown(false)
        val msg = translateFailure ?: t("先在「设置 · 书伴」里配好模型，才能译文对照")
        show(Library.Toast(Library.Toast.Icon.Error, msg, ""))
    }
    val savedRaw = Prefs.string("translateMode.$bookID", "")
    val savedMode = savedRaw.takeIf { it.isNotEmpty() }?.let { TranslateMode.of(it) }?.takeIf { it != TranslateMode.OFF }
    if (savedMode != null) {
        val aiReady = (ForeignPrefs.aiTranslate || !isForeign) && CompanionConfig.current?.isReady == true
        if (aiReady) setTranslateMode(savedMode)
    }
    pager.foreignSection = this::isForeignSection
    if (!isForeign) return
    if (detail?.summary?.language?.lowercase()?.startsWith("en") == true) {
        pager.glosser = { section ->
            if (!ForeignPrefs.glosses) emptyList()
            else runCatching { core.glosses(bookID, section.toUInt(), ForeignPrefs.level.toUByte(), ForeignPrefs.glossVocabOnly) }.getOrDefault(emptyList()).map { it.form to it.gloss }
        }
    }
    loadVocab()
}

/** 完整释义: an MDict entry as the dictionary wrote it (HTML), scripts off, links inert. */
@Composable
private fun DictEntryWeb(
    html: String,
    maxHeight: Dp,
    fallbackHeight: Dp,
    onMeasured: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    var contentHeightPx by remember(html) { mutableIntStateOf(0) }
    val latestOnMeasured by rememberUpdatedState(onMeasured)
    val dark = YY.c.t1.luminance() > 0.5f
    val page = """<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{margin:0;padding:2px 2px 12px;font:14px/1.6 sans-serif;color:${if (dark) "#E8E6E1" else "#2A2B2E"};background:transparent;overflow-wrap:anywhere}
        img{max-width:100%;height:auto}a{color:${if (dark) "#8FB0E0" else "#2B4C7E"};pointer-events:none;text-decoration:none}</style></head><body>$html<style>html,body{height:auto!important;max-height:none!important;min-height:0!important;overflow:visible!important;position:static!important}body *{max-height:none!important;overflow:visible!important;-webkit-overflow-scrolling:auto!important}</style></body></html>"""
    androidx.compose.ui.viewinterop.AndroidView(
        factory = { c ->
            DictEntryWebView(
                context = c,
                onMeasured = { pixels ->
                    contentHeightPx = pixels
                    latestOnMeasured()
                },
                onWidthChanged = { contentHeightPx = 0 },
            ).apply { loadPage(page) }
        },
        update = { web ->
            if (web.loadedPage != page) {
                contentHeightPx = 0
                web.loadPage(page)
            }
        },
        onRelease = { it.destroy() },
        modifier = modifier.height(
            minOf(
                maxHeight,
                if (contentHeightPx > 0) with(density) { contentHeightPx.toDp() } else fallbackHeight,
            ),
        ),
    )
}

/**
 * WebView for MDict HTML entries that measures content height once per (page, width) after the
 * page commits its visual frame. Measuring once per width avoids the Android WebView
 * `onDraw` + `ceil(contentHeight * scale)` positive-feedback loop that gradually stretches the
 * card on fractional display densities.
 */
private class DictEntryWebView(
    context: Context,
    private val onMeasured: (Int) -> Unit,
    private val onWidthChanged: () -> Unit,
) : android.webkit.WebView(context) {
    var loadedPage: String? = null
        private set
    private var pageFinished = false
    private var visualReady = false
    private var measuredWidth = 0
    private var visualToken = 0L
    private var destroyed = false

    init {
        settings.javaScriptEnabled = false
        settings.setSupportZoom(false)
        settings.builtInZoomControls = false
        settings.displayZoomControls = false
        setBackgroundColor(android.graphics.Color.TRANSPARENT)
        isVerticalScrollBarEnabled = true
        isNestedScrollingEnabled = true
        overScrollMode = android.view.View.OVER_SCROLL_IF_CONTENT_SCROLLS
        webViewClient = object : android.webkit.WebViewClient() {
            override fun onPageFinished(view: android.webkit.WebView?, url: String?) {
                if (destroyed) return
                pageFinished = true
                scheduleMeasure()
            }
        }
        setOnTouchListener { v, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE ->
                    v.parent?.requestDisallowInterceptTouchEvent(true)
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                    v.parent?.requestDisallowInterceptTouchEvent(false)
            }
            false
        }
    }

    fun loadPage(page: String) {
        if (destroyed || loadedPage == page) return
        loadedPage = page
        pageFinished = false
        visualReady = false
        measuredWidth = 0
        visualToken++
        loadDataWithBaseURL(null, page, "text/html", "utf-8", null)
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (destroyed || w <= 0) return
        if (oldw > 0 && w != oldw) {
            measuredWidth = 0
            visualReady = false
            visualToken++
            post {
                if (!destroyed) {
                    onWidthChanged()
                    post {
                        if (!destroyed && pageFinished && width > 0 && width != measuredWidth) {
                            scheduleMeasure()
                        }
                    }
                }
            }
        } else if (pageFinished && w != measuredWidth) {
            scheduleMeasure()
        }
    }

    override fun onDraw(canvas: android.graphics.Canvas) {
        super.onDraw(canvas)
        if (!destroyed && visualReady && width > 0 && width != measuredWidth) {
            tryCommitMeasurement(async = true)
        }
    }

    override fun destroy() {
        destroyed = true
        visualToken++
        super.destroy()
    }

    private fun scheduleMeasure() {
        if (destroyed || !pageFinished || width <= 0 || width == measuredWidth) return
        val token = ++visualToken
        postVisualStateCallback(
            token,
            object : VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    if (destroyed || requestId != visualToken || width <= 0 || width == measuredWidth) return
                    visualReady = true
                    tryCommitMeasurement(async = false)
                }
            },
        )
    }

    @Suppress("DEPRECATION") // contentHeight is in CSS pixels; scale converts it to view pixels.
    private fun tryCommitMeasurement(async: Boolean) {
        val effectiveScale = scale.takeIf { it.isFinite() && it > 0f } ?: resources.displayMetrics.density
        val pixels = WordCardLayout.contentHeightPx(contentHeight, effectiveScale)
        if (pixels <= 0) return
        measuredWidth = width
        if (async) {
            post { if (!destroyed) onMeasured(pixels) }
        } else {
            onMeasured(pixels)
        }
    }
}

private data class WordMatch(
    val headword: String,
    val definition: WordDefinition,
    val dictionary: String?,
    val kept: Boolean,
)

private sealed interface TranslationResult {
    data object Idle : TranslationResult
    data object Loading : TranslationResult
    data class Done(val text: String, val source: String) : TranslationResult
    data class Failed(val message: String) : TranslationResult
    data object Unconfigured : TranslationResult
}

/** 翻译: translates selected words or passages inside the reader using the built-in dictionary,
 *  Companion AI, or Android's on-device translation engine, with clear guidance to Companion
 *  settings when neither is configured. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TranslateSheet(model: ReaderModel, text: String, recheck: Int, openSettings: () -> Unit, dismiss: () -> Unit) {
    val context = LocalContext.current
    val trimmed = remember(text) { text.trim() }
    val shortPhrase = remember(trimmed) { trimmed.isNotEmpty() && trimmed.length <= 48 && trimmed.split(Regex("""\s+""")).size <= 2 }
    var wordMatch by remember(trimmed) { mutableStateOf<WordMatch?>(null) }
    var result by remember(trimmed) { mutableStateOf<TranslationResult>(TranslationResult.Idle) }
    var attempt by remember(trimmed) { mutableIntStateOf(0) }
    val external = remember(context) { externalTranslationHandlers(context) }

    LaunchedEffect(trimmed) {
        if (!shortPhrase) return@LaunchedEffect
        val cleaned = trimmed.trim('“', '”', '"', '\'', '‘', '’', ',', '.', ';', ':', '!', '?', '(', ')')
        if (cleaned.isEmpty()) return@LaunchedEffect
        val mdict = withContext(Dispatchers.IO) { runCatching { model.core.lookUp(cleaned) }.getOrNull() }
        val def = mdict?.let { WordDefinition(it.headword, null, listOf(it.summary)) } ?: Dictionary.define(context, cleaned)
        if (def != null) {
            val head = def.headword.ifEmpty { cleaned }
            val kept = withContext(Dispatchers.IO) {
                runCatching { model.core.words().any { it.word.equals(head, true) && !it.known } }.getOrDefault(false)
            }
            wordMatch = WordMatch(head, def, mdict?.dictionary, kept)
        }
    }

    LaunchedEffect(trimmed, recheck, attempt) {
        val sectionLang = model.languageAt(model.section)
        val cfg = CompanionConfig.current
        if (cfg?.isReady == true) {
            result = TranslationResult.Loading
            result = try {
                val plan = selectionTranslationPlan(
                    text = trimmed,
                    bookLanguage = sectionLang,
                    uiChinese = app.yuyue.L10n.chinese,
                    uiTraditional = app.yuyue.L10n.traditional,
                )
                val sys = "Translate the following excerpt naturally and accurately into ${plan.targetLabel}. Output only the translation."
                TranslationResult.Done(Companion.answer(cfg, sys, trimmed), cfg.provider.title)
            } catch (e: Exception) {
                TranslationResult.Failed(Companion.message(e))
            }
            return@LaunchedEffect
        }
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            result = TranslationResult.Loading
            val local = SystemTranslator.translate(context, trimmed, sectionLang)
            if (local != null) {
                result = TranslationResult.Done(local, t("系统翻译"))
                return@LaunchedEffect
            }
        }
        result = TranslationResult.Unconfigured
    }

    fun toggleKeepWord(m: WordMatch) {
        val next = !m.kept
        runCatching {
            if (next) {
                val pos = model.pager.here()
                model.core.addWord(m.headword, m.definition.phonetic, m.definition.line, model.bookID, pos?.section ?: 0u, pos?.sentence ?: 0u, trimmed)
                model.show(Library.Toast(Library.Toast.Icon.Check, t("加入了生词本"), m.headword))
            } else {
                model.core.deleteWord(m.headword)
            }
            wordMatch = m.copy(kept = next)
            model.loadVocab()
            model.library.notesChanged()
        }.onFailure { model.failure = Library.message(it) }
    }

    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle(bottom = 2.dp) }) {
        Column(
            Modifier.fillMaxWidth().animateContentSize(app.yuyue.design.YYMotion.layout()).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            YYSheetHeader(t("翻译")) { dismiss() }
            Row(
                Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(14.dp),
                verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(trimmed, fontFamily = YY.serif, fontSize = 13.5.sp, lineHeight = 21.sp, color = YY.c.t2, maxLines = 5, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (model.isForeign && trimmed.length <= 120) {
                    Box(Modifier.size(34.dp).clip(CircleShape).background(YY.c.inset).clickable(onClickLabel = t("再读一遍")) { model.say(trimmed) }, contentAlignment = Alignment.Center) {
                        Icon(Icons.speakerWave, t("再读一遍"), tint = YY.c.t1, modifier = Modifier.size(16.dp))
                    }
                }
            }

            wordMatch?.let { m ->
                Column(
                    Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(m.headword, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 18.sp, color = YY.c.t1, modifier = Modifier.alignByBaseline())
                        m.definition.phonetic?.let { Text(it, fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.alignByBaseline()) }
                        Spacer(Modifier.weight(1f))
                        YYButton(if (m.kept) t("在生词本里") else t("加入生词本"), if (m.kept) ButtonKind.Soft else ButtonKind.Main, ButtonSize.Small) { toggleKeepWord(m) }
                    }
                    for (line in m.definition.lines) {
                        Text(line, fontSize = 13.5.sp, lineHeight = 20.sp, color = YY.c.t1)
                    }
                    Text(m.dictionary ?: t("英汉词典（内置）"), fontSize = 11.sp, color = YY.c.t3)
                }
            }

            // 正在翻译… gives way to the translation (or why not) with a fade, the sheet growing to it.
            val reduce = app.yuyue.design.YYMotion.isReduceMotion()
            androidx.compose.animation.AnimatedContent(result, transitionSpec = { app.yuyue.design.YYMotion.swap(reduce) }, contentKey = { if (it == TranslationResult.Idle) TranslationResult.Loading::class else it::class }, label = "translation") { r ->
            when (r) {
                TranslationResult.Idle, TranslationResult.Loading -> {
                    Row(
                        Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = YY.c.t3)
                        Text(t("正在翻译…"), fontSize = 13.sp, color = YY.c.t3)
                    }
                }
                is TranslationResult.Done -> {
                    Column(
                        Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        SelectionContainer { Text(r.text, fontSize = 15.sp, lineHeight = 23.sp, color = YY.c.t1) }
                        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text(r.source, fontSize = 11.sp, color = YY.c.t3, modifier = Modifier.weight(1f))
                            YYButton(t("复制"), ButtonKind.Raised, ButtonSize.Small) {
                                (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("", r.text))
                                model.show(Library.Toast(Library.Toast.Icon.Check, t("已复制"), ""))
                            }
                        }
                    }
                }
                is TranslationResult.Failed -> {
                    Column(
                        Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)).padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Text(r.message, fontSize = 13.sp, color = YY.c.danger)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            YYButton(t("重试"), ButtonKind.Raised, ButtonSize.Small) { attempt++ }
                            YYButton(t("去设置 · 书伴"), ButtonKind.Plain, ButtonSize.Small, onClick = openSettings)
                        }
                    }
                }
                TranslationResult.Unconfigured -> {
                    val cfg = CompanionConfig.current
                    Column(
                        Modifier.fillMaxWidth().background(YY.c.inset, RoundedCornerShape(14.dp)).padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            if (cfg == null) t("尚未配置翻译模型") else t("尚未填写 %@ 的密钥", cfg.provider.title),
                            fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1,
                        )
                        Text(t("在“书伴”里填好模型就能直接翻译整句和段落。"), fontSize = 13.sp, lineHeight = 19.sp, color = YY.c.t2)
                        YYButton(t("去设置 · 书伴"), ButtonKind.Raised, ButtonSize.Small, onClick = openSettings)
                    }
                }
            }
            }

            if (external.isNotEmpty()) {
                YYButton(t("用翻译 App 打开"), ButtonKind.Plain, ButtonSize.Small) {
                    val info = external.first()
                    val intent = Intent(Intent.ACTION_PROCESS_TEXT)
                        .setType("text/plain")
                        .putExtra(Intent.EXTRA_PROCESS_TEXT, trimmed)
                        .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
                        .setClassName(info.activityInfo.packageName, info.activityInfo.name)
                    runCatching { context.startActivity(intent) }
                        .onFailure { model.show(Library.Toast(Library.Toast.Icon.Error, t("翻译失败"), "", danger = true)) }
                }
            }
        }
    }
}

private fun externalTranslationHandlers(context: Context): List<ResolveInfo> {
    val intent = Intent(Intent.ACTION_PROCESS_TEXT).setType("text/plain")
    return context.packageManager.queryIntentActivities(intent, 0).filter { info ->
        val pkg = info.activityInfo.packageName.lowercase()
        val cls = info.activityInfo.name.lowercase()
        pkg != context.packageName.lowercase() && !pkg.contains("tts") && !pkg.contains("speech") && !cls.contains("tts") && !cls.contains("readaloud")
    }.sortedByDescending { info ->
        val pkg = info.activityInfo.packageName.lowercase()
        if (pkg.contains("translate") || pkg.contains("dict") || pkg.contains("deepl")) 1 else 0
    }
}

internal data class SelectionTranslationPlan(
    val sourceLang: String,
    val targetLang: String,
    val targetLabel: String,
)

internal fun selectionTranslationPlan(
    text: String,
    bookLanguage: String?,
    uiChinese: Boolean,
    uiTraditional: Boolean,
): SelectionTranslationPlan {
    val prefix = bookLanguage?.substringBefore('-')?.substringBefore('_')?.lowercase()
        ?.takeIf { it.isNotEmpty() && it != "und" }
    var hasHan = false
    var hasKana = false
    var hasHangul = false
    var i = 0
    while (i < text.length) {
        val cp = text.codePointAt(i)
        if (cp in 0x3040..0x30FF || cp in 0xFF65..0xFF9F) hasKana = true
        when (Character.UnicodeScript.of(cp)) {
            Character.UnicodeScript.HAN -> hasHan = true
            Character.UnicodeScript.HANGUL -> hasHangul = true
            else -> {}
        }
        i += Character.charCount(cp)
    }
    val isChineseSource = hasHan && !hasKana && !hasHangul && prefix != "ja" && prefix != "ko"
    val sourceLang = when {
        hasKana -> "ja"
        hasHangul -> "ko"
        isChineseSource -> "zh"
        prefix != null && prefix != "zh" -> prefix
        else -> "en"
    }
    val chineseLabel = if (uiTraditional) "繁體中文" else "简体中文"
    val targetChinese = !isChineseSource && (uiChinese || sourceLang == "en")
    return SelectionTranslationPlan(
        sourceLang = sourceLang,
        targetLang = if (targetChinese) "zh" else "en",
        targetLabel = if (targetChinese) chineseLabel else "English",
    )
}

@androidx.annotation.RequiresApi(31)
private object SystemTranslator {
    suspend fun translate(context: Context, text: String, bookLanguage: String?): String? = withContext(Dispatchers.IO) {
        val manager = context.getSystemService(android.view.translation.TranslationManager::class.java) ?: return@withContext null
        val plan = selectionTranslationPlan(
            text = text,
            bookLanguage = bookLanguage,
            uiChinese = app.yuyue.L10n.chinese,
            uiTraditional = app.yuyue.L10n.traditional,
        )
        val srcLang = plan.sourceLang
        val dstLang = plan.targetLang
        val cap = runCatching {
            manager.getOnDeviceTranslationCapabilities(
                android.view.translation.TranslationSpec.DATA_FORMAT_TEXT,
                android.view.translation.TranslationSpec.DATA_FORMAT_TEXT,
            )
        }.getOrNull()?.firstOrNull {
            it.state == android.view.translation.TranslationCapability.STATE_ON_DEVICE &&
                it.sourceSpec.locale.language == srcLang &&
                it.targetSpec.locale.language == dstLang
        } ?: return@withContext null

        val exec = java.util.concurrent.Executors.newSingleThreadExecutor()
        var translator: android.view.translation.Translator? = null
        try {
            translator = suspendCancellableCoroutine { cont ->
                val ctx = android.view.translation.TranslationContext.Builder(cap.sourceSpec, cap.targetSpec).build()
                manager.createOnDeviceTranslator(ctx, exec) { t ->
                    if (cont.isActive) cont.resume(t) else t.destroy()
                }
            }
            val t = translator ?: return@withContext null
            val req = android.view.translation.TranslationRequest.Builder()
                .setTranslationRequestValues(listOf(android.view.translation.TranslationRequestValue.forText(text)))
                .build()
            suspendCancellableCoroutine<String?> { cont ->
                val signal = android.os.CancellationSignal()
                cont.invokeOnCancellation { signal.cancel() }
                t.translate(req, signal, exec) { res ->
                    if (!cont.isActive) return@translate
                    if (res.translationStatus == android.view.translation.TranslationResponse.TRANSLATION_STATUS_SUCCESS) {
                        val values = res.translationResponseValues
                        val out = (0 until values.size()).mapNotNull { i ->
                            val v = values.valueAt(i)
                            if (v.statusCode == android.view.translation.TranslationResponseValue.STATUS_SUCCESS) v.text?.toString() else null
                        }.joinToString("\n").trim().ifEmpty { null }
                        cont.resume(out)
                    } else {
                        cont.resume(null)
                    }
                }
            }
        } catch (_: Exception) {
            null
        } finally {
            runCatching { translator?.destroy() }
            exec.shutdown()
        }
    }
}
