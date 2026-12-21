package app.yuyue.reader

import android.content.Context
import android.speech.tts.TextToSpeech
import android.view.MotionEvent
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import app.yuyue.design.Icons
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.UUID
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
    const val VOICE = "foreign.voice"
    const val ACCENT = "foreign.accent"
    const val MARK = "foreign.mark"
    const val GLOSS = "foreign.gloss"
    const val LEVEL = "foreign.glossLevel"
    const val GLOSS_VOCAB = "foreign.glossVocab"
    const val GLOSS_SIZE = "foreign.glossSize"
    const val GLOSS_COLOR = "foreign.glossColor"
    const val EXPAND_DEFINITION = "foreign.expandDefinition"
    const val DEFINITION_TALL = "foreign.definitionTall"

    /** Explicit sentinel stored under [VOICE] to force Android system TTS; empty string follows reading voice settings. */
    const val SYSTEM_VOICE_SENTINEL = "system"

    const val GLOSS_PERCENT_MIN = 70
    const val GLOSS_PERCENT_MAX = 160
    const val GLOSS_PERCENT_STEP = 5
    const val DEFAULT_GLOSS_PERCENT = 100

    enum class GlossSize(val key: String, val labelZh: String, val percent: Int) {
        SM("sm", "偏小", 85),
        MD("md", "标准", 100),
        LG("lg", "偏大", 115),
        XL("xl", "大号", 130),
        XXL("xxl", "特大", 145),
        ;

        val previewScale: Float get() = percent / 100f
        val cssValue: String? get() = if (this == MD) null else key

        companion object {
            fun of(raw: String?): GlossSize = entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) } ?: MD
            fun presetForPercent(percent: Int): GlossSize? = entries.firstOrNull { it.percent == percent }
        }
    }

    fun glossPercent(raw: String?): Int {
        val trimmed = raw?.trim()?.lowercase().orEmpty()
        GlossSize.entries.firstOrNull { it.key == trimmed }?.let { return it.percent }
        val numeric = trimmed.removeSuffix("%").toDoubleOrNull()
        if (numeric != null && numeric.isFinite()) {
            val clamped = numeric.coerceIn(GLOSS_PERCENT_MIN.toDouble(), GLOSS_PERCENT_MAX.toDouble())
            val snapped = kotlin.math.round(clamped / GLOSS_PERCENT_STEP).toInt() * GLOSS_PERCENT_STEP
            return snapped.coerceIn(GLOSS_PERCENT_MIN, GLOSS_PERCENT_MAX)
        }
        return DEFAULT_GLOSS_PERCENT
    }

    fun glossPreset(raw: String?): GlossSize? {
        val trimmed = raw?.trim()?.lowercase().orEmpty()
        if (trimmed.isEmpty()) return GlossSize.MD
        GlossSize.entries.firstOrNull { it.key == trimmed }?.let { return it }
        return GlossSize.presetForPercent(glossPercent(trimmed))
    }

    fun glossStorageValue(percent: Int): String {
        val clamped = percent.coerceIn(GLOSS_PERCENT_MIN, GLOSS_PERCENT_MAX)
        val snapped = (kotlin.math.round(clamped.toDouble() / GLOSS_PERCENT_STEP).toInt() * GLOSS_PERCENT_STEP)
            .coerceIn(GLOSS_PERCENT_MIN, GLOSS_PERCENT_MAX)
        return GlossSize.presetForPercent(snapped)?.key ?: "$snapped%"
    }

    fun glossSizeCss(raw: String? = glossSizeRaw): String? {
        val trimmed = raw?.trim()?.lowercase().orEmpty()
        if (trimmed.isEmpty() || trimmed == GlossSize.MD.key || trimmed == "100%" || trimmed == "100") return null
        GlossSize.entries.firstOrNull { it.key == trimmed }?.let { return it.cssValue }
        val pct = glossPercent(trimmed)
        if (pct == DEFAULT_GLOSS_PERCENT) return null
        return GlossSize.presetForPercent(pct)?.cssValue ?: "$pct%"
    }

    fun glossPreviewScale(raw: String?): Float = glossPercent(raw) / 100f

    fun glossSizeLabel(raw: String?): String {
        val pct = glossPercent(raw)
        val preset = GlossSize.presetForPercent(pct)
        return if (preset != null) "${app.yuyue.t(preset.labelZh)} · $pct%" else "$pct%"
    }

    fun definitionHeight(readerHeight: Dp, tall: Boolean): Dp {
        val hardMax = (readerHeight - 150.dp).coerceAtLeast(120.dp)
        return (readerHeight * if (tall) 0.68f else 0.42f).coerceIn(120.dp, hardMax)
    }

    /** 点词时读出来. */
    val speaks get() = Prefs.bool(SPEAK, true)
    /** 查词发音音色：空字符串跟随朗读设置，"system" 强制系统语音，其余为指定音色 ID。 */
    val voice: String get() = Prefs.string(VOICE, "")
    /** 生词在所有书里标出来. */
    val marks get() = Prefs.bool(MARK, true)
    /** 在难词上方写释义. */
    val glosses get() = Prefs.bool(GLOSS, true)
    val level: Int get() = Prefs.int(LEVEL, 3)
    val glossVocabOnly get() = Prefs.bool(GLOSS_VOCAB, false)
    val glossSizeRaw: String get() = if (Prefs.isReady) Prefs.string(GLOSS_SIZE, GlossSize.MD.key) else GlossSize.MD.key
    val glossSize: GlossSize get() = glossPreset(glossSizeRaw) ?: GlossSize.MD
    val glossColor: String get() = if (Prefs.isReady) Prefs.string(GLOSS_COLOR, "") else ""
    /** en-GB or en-US. */
    val accent get() = Prefs.string(ACCENT, "en-GB")

    fun effectiveLanguage(language: String?): String {
        val lang = language?.trim()?.takeIf { it.isNotEmpty() } ?: "en"
        return if (lang.lowercase().startsWith("en")) accent else lang
    }

    fun glossColorsCss(spec: String = glossColor): String? {
        val trimmed = spec.trim()
        if (trimmed.isEmpty()) return null
        val p = uniffi.yuyue_core.resolveColorPair(trimmed, null)
        return "--yy-gl-l:${p.light};--yy-gl-d:${p.dark}"
    }

    fun glossPreviewColor(spec: String, dark: Boolean, fallback: androidx.compose.ui.graphics.Color): androidx.compose.ui.graphics.Color {
        val trimmed = spec.trim()
        if (trimmed.isEmpty()) return fallback
        val p = uniffi.yuyue_core.resolveColorPair(trimmed, null)
        return hexColor(if (dark) p.dark else p.light)
    }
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

    fun systemPromptFor(code: String, label: String): String = when (code) {
        "zh-baihua" -> Target.ZhModern.systemPrompt
        "zh-Hans" -> "把下面按编号排列的原文逐段准确、自然地译为简体中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
        "zh-Hant" -> "把下面按编号排列的原文逐段准确、自然地译为繁體中文。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
        "en" -> Target.En.systemPrompt
        else -> {
            val targetName = label.ifBlank { code }
            "把下面按编号排列的原文逐段准确、自然地译为${targetName}。严格保留每段开头的 [编号] 标记，每段译文对应一个编号，不要遗漏、合并或输出额外说明。"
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
    /** BCP-47 language tag when tapped inside a rendered `<yy-tr lang="...">` translation block. */
    val lang: String? = null,
    val id: UUID = UUID.randomUUID(),
) {
    val isTranslation: Boolean get() = start.tr != null

    /** What goes into the 生词本: the dictionary's headword, or the word as tapped. */
    val headword: String
        get() = definition?.headword ?: if (word.drop(1) == word.drop(1).lowercase()) word.lowercase() else word

    enum class TapAction {
        LOOK_UP,
        DISMISS,
    }

    companion object {
        /** Decides whether a tap while a word card is open transitions directly to the next word or dismisses it.
         *  Words inside an existing highlight still transition directly so sequential lookup is not interrupted. */
        fun resolveTap(
            current: WordLookup?,
            section: Int,
            tappedStart: TextPoint?,
            tappedEnd: TextPoint?,
            hasWord: Boolean,
            hasLink: Boolean,
            hasMark: Boolean,
        ): TapAction {
            @Suppress("UNUSED_PARAMETER")
            val ignoredMark = hasMark
            if (!hasWord || hasLink) return TapAction.DISMISS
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

        private const val EDGE_TRIM_CHARS =
            " \t\n\r.,;:!?()[]{}<>\"'“”‘’«»—–…·、。，；：！？（）【】《》「」『』"

        /** Cleans a selected word or short phrase for dictionary lookup, or returns null for multi-line/long sentences. */
        fun queryFromSelection(raw: String): String? {
            if (raw.contains('\n') || raw.contains('\r')) return null
            val collapsed = raw
                .trim()
                .replace(Regex("\\s+"), " ")
                .trim { it in EDGE_TRIM_CHARS }
                .replace('’', '\'')
            if (collapsed.isEmpty()) return null
            if (collapsed.none { it.isLetterOrDigit() }) return null
            val words = collapsed.split(' ').filter { it.isNotEmpty() }
            if (words.size > 1) {
                if (words.size > 6 || collapsed.length > 80) return null
                return collapsed
            }
            val hasLatinOrEuropean = collapsed.any { ch ->
                val code = ch.code
                code in 0x0041..0x024F || code in 0x0370..0x04FF || code in 0x1E00..0x1EFF
            }
            val maxSingleLen = if (hasLatinOrEuropean) 48 else 16
            if (collapsed.length > maxSingleLen) return null
            return collapsed
        }
    }
}

/**
 * Speaks a looked-up or saved word using [ForeignPrefs.VOICE]:
 * - `""` (default): follows the reading voice configured for the language (never silently falling back when a saved reading voice is unavailable).
 * - `"system"`: uses Android system TTS in the selected accent.
 * - explicit voice ID: uses that exact voice (never silently falling back).
 */
object WordVoice {
    private val scope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.Main.immediate)
    private var activeJob: kotlinx.coroutines.Job? = null
    private var tts: TextToSpeech? = null

    sealed interface Resolution {
        data class System(val languageTag: String) : Resolution
        data class Voice(val voice: app.yuyue.speech.BookVoice, val languageTag: String) : Resolution
        data class Unavailable(val message: String) : Resolution
    }

    internal enum class PreferenceKind { FOLLOW_READING, SYSTEM, EXPLICIT }

    internal fun classifyPreference(pref: String): PreferenceKind = when (pref.trim()) {
        "" -> PreferenceKind.FOLLOW_READING
        ForeignPrefs.SYSTEM_VOICE_SENTINEL -> PreferenceKind.SYSTEM
        else -> PreferenceKind.EXPLICIT
    }

    suspend fun resolve(language: String, prefOverride: String? = null): Resolution {
        val effLang = ForeignPrefs.effectiveLanguage(language)
        val pref = (prefOverride ?: ForeignPrefs.voice).trim()
        return when (classifyPreference(pref)) {
            PreferenceKind.SYSTEM -> Resolution.System(effLang)
            PreferenceKind.EXPLICIT -> {
                val chosen = app.yuyue.speech.Voices.find(pref)
                    ?: return Resolution.Unavailable(t("当前所选查词声音不可用，请在「设置 · 外文」中重新选择"))
                Resolution.Voice(chosen, effLang)
            }
            PreferenceKind.FOLLOW_READING -> {
                val savedReading = app.yuyue.speech.Player.savedVoiceId(effLang)
                if (savedReading.isNotEmpty()) {
                    val chosen = app.yuyue.speech.Voices.find(savedReading)
                    if (chosen == null || !chosen.speaks(effLang)) {
                        return Resolution.Unavailable(t("当前朗读声音不可用或不支持该语言，请在「设置 · 朗读」或「设置 · 外文」中重新选择"))
                    }
                    Resolution.Voice(chosen, effLang)
                } else {
                    val best = app.yuyue.speech.Voices.best(effLang)
                    if (best == null || best is app.yuyue.speech.SystemVoice) {
                        Resolution.System(effLang)
                    } else {
                        Resolution.Voice(best, effLang)
                    }
                }
            }
        }
    }

    suspend fun displayTitle(pref: String): String {
        val trimmed = pref.trim()
        return when (classifyPreference(trimmed)) {
            PreferenceKind.FOLLOW_READING -> t("跟随朗读设置")
            PreferenceKind.SYSTEM -> t("系统自带语音")
            PreferenceKind.EXPLICIT -> app.yuyue.speech.Voices.find(trimmed)?.let { app.yuyue.speech.Voices.title(it) } ?: trimmed
        }
    }

    suspend fun followReadingDetail(language: String = "en"): String {
        val effLang = ForeignPrefs.effectiveLanguage(language)
        val savedReading = app.yuyue.speech.Player.savedVoiceId(effLang)
        if (savedReading.isNotEmpty()) {
            val found = app.yuyue.speech.Voices.find(savedReading)
            return if (found != null) t("当前跟随：%@", app.yuyue.speech.Voices.title(found)) else t("当前朗读声音不可用")
        }
        val best = app.yuyue.speech.Voices.best(effLang)
        return if (best == null || best is app.yuyue.speech.SystemVoice) {
            t("当前跟随：系统自带语音")
        } else {
            t("当前跟随：%@", app.yuyue.speech.Voices.title(best))
        }
    }

    fun stop() {
        activeJob?.cancel()
        activeJob = null
        runCatching { tts?.stop() }
        app.yuyue.speech.SystemVoice.Engine.stopPreview()
    }

    fun say(
        context: Context,
        text: String,
        language: String,
        prefOverride: String? = null,
        onFinished: (() -> Unit)? = null,
        onError: ((String) -> Unit)? = null,
    ) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) {
            onFinished?.invoke()
            return
        }
        stop()
        val appCtx = context.applicationContext
        activeJob = scope.launch {
            val res = withContext(Dispatchers.IO) { resolve(language, prefOverride) }
            when (res) {
                is Resolution.Unavailable -> {
                    onFinished?.invoke()
                    onError?.invoke(res.message)
                }
                is Resolution.System -> {
                    speakSystem(appCtx, trimmed, res.languageTag, onFinished)
                }
                is Resolution.Voice -> {
                    if (res.voice is app.yuyue.speech.SystemVoice) {
                        val started = res.voice.preview(trimmed, res.languageTag) { onFinished?.invoke() }
                        if (!started) {
                            onFinished?.invoke()
                            onError?.invoke(t("系统语音暂不可用，请重试或切换其他声音"))
                        }
                        return@launch
                    }
                    try {
                        val speech = withContext(Dispatchers.IO) { res.voice.render(trimmed, res.languageTag) }
                        if (speech == null) {
                            onFinished?.invoke()
                            return@launch
                        }
                        val started = app.yuyue.speech.SystemVoice.Engine.preview(speech) { onFinished?.invoke() }
                        if (!started) {
                            onFinished?.invoke()
                            onError?.invoke(t("试听失败，请重试或切换其他声音"))
                        }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        onFinished?.invoke()
                        val msg = e.message?.takeIf { it.isNotBlank() } ?: t("发声失败，请重试或切换其他声音")
                        onError?.invoke(msg)
                    }
                }
            }
        }
    }

    private fun speakSystem(context: Context, text: String, languageTag: String, onFinished: (() -> Unit)?) {
        val existing = tts
        if (existing == null) {
            lateinit var created: TextToSpeech
            created = TextToSpeech(context) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    tts = created
                    speakWithEngine(created, text, languageTag, onFinished)
                } else {
                    runCatching { created.shutdown() }
                    if (tts === created) tts = null
                    onFinished?.invoke()
                }
            }
            tts = created
            return
        }
        existing.stop()
        speakWithEngine(existing, text, languageTag, onFinished)
    }

    private fun speakWithEngine(engine: TextToSpeech, text: String, languageTag: String, onFinished: (() -> Unit)?) {
        engine.language = Locale.forLanguageTag(languageTag)
        engine.setSpeechRate(0.9f)
        engine.setOnUtteranceProgressListener(object : android.speech.tts.UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = Unit
            override fun onDone(utteranceId: String?) { scope.launch { onFinished?.invoke() } }
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) { scope.launch { onFinished?.invoke() } }
        })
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
            if (SHADOWING_FEATURE_ENABLED) {
                val shadowCtx = LocalContext.current
                Box(
                    Modifier.size(40.dp).clip(CircleShape).clickable(onClickLabel = t("跟读这个词")) {
                        val info = ShadowingWordInfo(
                            phonetic = lookup.definition?.phonetic,
                            meaning = lookup.definition?.line,
                        )
                        val word = lookup.definition?.headword ?: lookup.word
                        val ctxText = lookup.context
                        val sec = lookup.section
                        val lang = lookup.lang
                        model.closeLookup()
                        model.shadowingRequest = buildBookSelectionShadowingRequest(
                            model = model,
                            context = shadowCtx,
                            rawText = word,
                            contextSentence = ctxText,
                            initialWordInfo = info,
                            forceWord = true,
                            section = sec,
                            languageOverride = lang,
                        )
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    Box(Modifier.size(28.dp).background(YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
                        Icon(Icons.waveform, t("跟读这个词"), tint = YY.c.t1, modifier = Modifier.size(13.dp))
                    }
                }
            }
            Box(Modifier.size(40.dp).clip(CircleShape).clickable(onClickLabel = t("再读一遍")) { model.say(lookup.word, lookup.lang) }, contentAlignment = Alignment.Center) {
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
            val bp = app.yuyue.design.currentButtonPalette()
            val btnShape = RoundedCornerShape(9.dp)
            if (lookup.html != null) {
                Box(
                    Modifier.heightIn(min = 32.dp).clip(btnShape).background(bp.dryFill, btnShape).border(1.dp, bp.neutralStroke, btnShape).clickable(onClick = onToggleFull).padding(horizontal = 11.dp, vertical = 5.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(if (full) t("收起释义") else t("完整释义"), fontSize = 11.5.sp, color = YY.c.t1, maxLines = 1)
                }
            }
            Row(
                Modifier.heightIn(min = 32.dp).clip(btnShape)
                    .background(if (lookup.kept) bp.stone else bp.dryFill, btnShape)
                    .border(if (lookup.kept) 1.dp else bp.mainBorderDp.dp, if (lookup.kept) bp.neutralStroke else bp.stroke, btnShape)
                    .clickable { model.keep(!lookup.kept) }.padding(horizontal = 11.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(if (lookup.kept) Icons.check else Icons.add, null, tint = if (lookup.kept) YY.c.t1 else bp.ink, modifier = Modifier.size(13.dp))
                Text(if (lookup.kept) t("已加入生词本") else t("加入生词本"), fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, color = if (lookup.kept) YY.c.t1 else bp.ink, maxLines = 1)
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

internal fun ReaderModel.languageAt(section: Int): String? =
    detail?.sections?.getOrNull(section)?.lang?.takeUnless { it.isBlank() || it.startsWith("und") } ?: detail?.summary?.language

fun ReaderModel.isForeignSection(section: Int): Boolean = isForeignLanguage(languageAt(section))

/** Shows the word's card and says it. */
suspend fun ReaderModel.look(word: org.json.JSONObject) {
    val start = word.optJSONObject("start")?.let(TextPoint::fromJson) ?: return
    val end = word.optJSONObject("end")?.let(TextPoint::fromJson) ?: return
    val text = word.optString("text").ifEmpty { return }
    val lang = word.optString("lang").trim().takeIf { it.isNotEmpty() }
    val rect = word.optJSONObject("rect")?.let { TextRect(it.optDouble("x"), it.optDouble("y"), it.optDouble("width"), it.optDouble("height")) }
    lookUp(text = text, start = start, end = end, sentence = word.optString("sentence"), rect = rect, lang = lang)
}

/** Shows the dictionary card for any cleaned word/phrase with its sentence context and anchor rect. */
suspend fun ReaderModel.lookUp(
    text: String,
    start: TextPoint,
    end: TextPoint,
    sentence: String,
    rect: TextRect?,
    lang: String? = null,
) {
    if (text.isEmpty()) return
    dismissCards()
    val tappedSection = section
    // The dictionaries the reader imported first, then the one built in.
    val (entry, words) = withContext(Dispatchers.IO) {
        runCatching { core.lookUp(text) }.getOrNull() to runCatching { core.words() }.getOrDefault(emptyList())
    }
    val definition = entry?.let { WordDefinition(it.headword, null, listOf(it.summary)) } ?: Dictionary.define(context, text)
    if (section != tappedSection) return
    val hit = WordLookup(text, tappedSection, start, end, sentence, rect, definition, dictionary = entry?.dictionary, html = entry?.html, lang = lang)
    val l = hit.copy(kept = words.any { it.word.equals(hit.headword, true) && !it.known })
    lookup = l
    pager.setLooking(tappedSection, start, end)
    if (ForeignPrefs.speaks) say(text, lang)
    val count = withContext(Dispatchers.IO) { runCatching { core.bookWordCount(bookID, l.headword).toInt() }.getOrNull() }
    lookup?.takeIf { it.id == l.id }?.let {
        lookup = it.copy(count = count)
    }
}

/** Looks up a selected word or short phrase in the dictionary card. */
suspend fun ReaderModel.lookUpSelection(sel: TextSelection) {
    val query = WordLookup.queryFromSelection(sel.text) ?: return
    val contextSentence = withContext(Dispatchers.IO) {
        runCatching { core.sentences(bookID, sel.section.toUInt()).getOrNull(sel.start.s)?.trim() }.getOrNull()
    }.takeUnless { it.isNullOrBlank() } ?: query
    lookUp(
        text = query,
        start = sel.start,
        end = sel.end,
        sentence = contextSentence,
        rect = sel.rect,
        lang = null,
    )
}

/** Looks up a highlight's text in the dictionary card. */
suspend fun ReaderModel.lookUpMark(open: OpenMark) {
    val query = WordLookup.queryFromSelection(open.mark.text) ?: return
    val startSentence = open.mark.start.sentence.toInt()
    val contextSentence = withContext(Dispatchers.IO) {
        runCatching { core.sentences(bookID, open.mark.section).getOrNull(startSentence)?.trim() }.getOrNull()
    }.takeUnless { it.isNullOrBlank() } ?: query
    val anchor = open.rect ?: TextRect(open.x - 20.0, open.y - 10.0, 40.0, 20.0)
    lookUp(
        text = query,
        start = TextPoint(startSentence, open.mark.start.offset.toInt()),
        end = TextPoint(open.mark.end.sentence.toInt(), open.mark.end.offset.toInt()),
        sentence = contextSentence,
        rect = anchor,
        lang = null,
    )
}

fun ReaderModel.closeLookup() {
    if (lookup == null) return
    lookup = null
    pager.setLooking(null, null, null)
}

fun ReaderModel.say(text: String, language: String? = null) =
    WordVoice.say(
        context,
        text,
        language?.trim()?.takeIf { it.isNotEmpty() } ?: languageAt(section)?.takeIf(::isForeignLanguage) ?: "en",
        onError = { msg -> show(Library.Toast(Library.Toast.Icon.Error, msg, "")) },
    )

/** 加入生词本, or out of it again. */
fun ReaderModel.keep(on: Boolean) {
    val l = lookup ?: return
    try {
        if (on) {
            core.addWord(l.headword, l.definition?.phonetic, l.definition?.line, bookID, l.section.toUInt(), maxOf(0, l.start.s).toUInt(), l.context)
            show(Library.Toast(Library.Toast.Icon.Check, t("已加入生词本"), l.headword))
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
    val shouldMark = ForeignPrefs.marks && (isForeign || translateMode != TranslateMode.OFF)
    val words = if (shouldMark) runCatching { core.words() }.getOrDefault(emptyList()) else emptyList()
    pager.setVocab(if (shouldMark) words.filter { !it.known }.map { it.word } else emptyList())
    if (isForeign) pager.refreshGlosses()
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
    if (mode != TranslateMode.OFF && !isForeign && CompanionConfig.current?.isReady != true && enabledTranslateProviders(core).isEmpty()) {
        val msg = t("先在「设置 · 工具」里启用翻译引擎，或配置书伴模型")
        show(Library.Toast(Library.Toast.Icon.Error, msg, ""))
        return
    }
    if (mode == TranslateMode.OFF) translateProgress = null
    translateMode = mode
    if (mode != TranslateMode.OFF) lastActiveTranslateMode = mode
    if (mode == TranslateMode.OFF && lookup?.isTranslation == true) closeLookup()
    Prefs.set("translateMode.$bookID", mode.key)
    pager.setTranslating(mode != TranslateMode.OFF, only = mode == TranslateMode.ONLY)
    loadVocab()
}

fun ReaderModel.setTranslateShown(on: Boolean) {
    setTranslateMode(if (on) (if (lastActiveTranslateMode == TranslateMode.OFF) TranslateMode.BILINGUAL else lastActiveTranslateMode) else TranslateMode.OFF)
}

data class ResolvedBilingualTarget(
    val langCode: String,
    val cacheTag: String,
    val isBaihua: Boolean,
    val isExplicitOverride: Boolean,
    val defaultLabel: String,
    val activeLabel: String,
    val headerTitle: String,
)

fun ReaderModel.chineseMtTargetLang(): String {
    val sec = TranslateLanguageHelper.loadPrefs(core).secondaryTarget.trim()
    return if (sec.isEmpty() || sec.lowercase().startsWith("zh")) "en" else sec
}

fun ReaderModel.resolvedBilingualTarget(
    sampleTexts: List<String> = emptyList(),
    providers: List<uniffi.yuyue_core.TranslateProviderConfig> = enabledTranslateProviders(core),
    langs: List<uniffi.yuyue_core.TranslateLanguageOption> = uniffi.yuyue_core.translateSupportedLanguages(),
): ResolvedBilingualTarget {
    val target = ParagraphTranslation.target(sampleTexts, detail?.summary?.language, app.yuyue.L10n.chinese)
    val preferred = TranslatePrefs.bilingualEngine
    val aiReady = CompanionConfig.current?.isReady == true
    val chosenProvider = providers.firstOrNull { it.id == preferred }

    val defaultUseChineseMt = target == ParagraphTranslation.Target.ZhModern &&
        preferred != "companion_ai" &&
        (chosenProvider != null || (!aiReady && providers.isNotEmpty()))
    val defaultIsBaihua = target == ParagraphTranslation.Target.ZhModern && !defaultUseChineseMt
    val defaultLangCode = if (defaultUseChineseMt) chineseMtTargetLang() else target.htmlLang
    val defaultCacheTag = if (defaultUseChineseMt) "mt-$defaultLangCode" else target.cacheTag
    val defaultLabel = if (defaultIsBaihua) {
        t("现代白话文")
    } else {
        TranslateLanguageHelper.label(defaultLangCode, langs)
    }

    val rawOverride = translateTargetLang.trim()
    if (rawOverride == "zh-baihua") {
        return ResolvedBilingualTarget(
            langCode = "zh-Hans",
            cacheTag = "zh-baihua",
            isBaihua = true,
            isExplicitOverride = true,
            defaultLabel = defaultLabel,
            activeLabel = t("现代白话文"),
            headerTitle = t("中文书籍 · 书伴 AI 白话译解"),
        )
    }

    if (rawOverride.isNotEmpty() && rawOverride != "auto") {
        val label = TranslateLanguageHelper.label(rawOverride, langs)
        val cacheTag = if (!defaultIsBaihua && rawOverride == defaultLangCode) defaultCacheTag else "mt-$rawOverride"
        val header = if (isForeign) t("外文书籍 · 译为 %@", label) else t("中文书籍 · 译为 %@", label)
        return ResolvedBilingualTarget(
            langCode = rawOverride,
            cacheTag = cacheTag,
            isBaihua = false,
            isExplicitOverride = true,
            defaultLabel = defaultLabel,
            activeLabel = label,
            headerTitle = header,
        )
    }

    val header = when {
        defaultIsBaihua -> t("中文书籍 · 书伴 AI 白话译解")
        isForeign -> t("外文书籍 · 译为 %@", defaultLabel)
        else -> t("中文书籍 · 译为 %@", defaultLabel)
    }
    return ResolvedBilingualTarget(
        langCode = defaultLangCode,
        cacheTag = defaultCacheTag,
        isBaihua = defaultIsBaihua,
        isExplicitOverride = false,
        defaultLabel = defaultLabel,
        activeLabel = defaultLabel,
        headerTitle = header,
    )
}

private suspend fun ReaderModel.translateParagraphs(
    section: Int,
    texts: List<String>,
    onProgress: ((List<String?>, String) -> Unit)? = null,
): Pair<List<String?>, String> {
    if (texts.isEmpty()) return emptyList<String?>() to "zh-Hans"
    val preferred = TranslatePrefs.bilingualEngine
    val providers = withContext(Dispatchers.IO) { enabledTranslateProviders(core) }
    val cfg = CompanionConfig.current
    val chosenProvider = providers.firstOrNull { it.id == preferred }

    val resolved = withContext(Dispatchers.IO) { resolvedBilingualTarget(sampleTexts = texts, providers = providers) }
    val effectiveLang = resolved.langCode
    val effectiveCacheTag = resolved.cacheTag
    val aiSystemPrompt = ParagraphTranslation.systemPromptFor(
        code = if (resolved.isBaihua) "zh-baihua" else effectiveLang,
        label = resolved.activeLabel,
    )

    val safeSuffix = preferred.filter { it.isLetterOrDigit() || it == '_' || it == '-' }.let { if (it.isEmpty() || it == "auto") "" else "-$it" }
    val cacheFile = java.io.File(library.dataDir, "translations/$bookID/s$section-$effectiveCacheTag$safeSuffix.json")
    val cache = ParagraphTranslation.loadCache(cacheFile)
    fun emitProgress() {
        val partial = texts.map { cache[it.trim()] }
        if (partial.any { it != null }) {
            onProgress?.invoke(partial, effectiveLang)
        }
    }
    if (cache.isNotEmpty()) emitProgress()
    val uniqueAll = texts.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
    val missing = uniqueAll.filter { cache[it] == null }
    if (missing.isEmpty()) {
        translateFailure = null
        if (translateProgress?.section == section) translateProgress = null
        return texts.map { cache[it.trim()] } to effectiveLang
    }

    val totalUnique = uniqueAll.size
    var failedEngineName: String? = null
    val aiEngineLabel = t("书伴 AI")
    fun publishProgress(engineName: String, fallbackFrom: String?) {
        if (translateMode == TranslateMode.OFF) return
        val doneCount = uniqueAll.count { cache[it] != null }
        translateProgress = ReaderModel.TranslateProgress(
            section = section,
            targetLabel = resolved.activeLabel,
            engineName = engineName,
            completed = doneCount,
            total = totalUnique,
            fallbackFrom = fallbackFrom,
        )
    }

    var lastError: String? = null

    suspend fun runCompanion(): Boolean {
        if (cfg == null || !cfg.isReady) return false
        publishProgress(aiEngineLabel, failedEngineName)
        var wroteAny = false
        for (batch in ParagraphTranslation.batches(missing)) {
            val prompt = batch.mapIndexed { idx, line -> "[${idx + 1}] $line" }.joinToString("\n\n")
            try {
                val raw = Companion.answer(cfg, aiSystemPrompt, prompt, maxTokens = 2048, fast = true)
                val parsed = ParagraphTranslation.parseNumbered(raw, batch.size)
                var wrote = false
                for ((src, dst) in batch.zip(parsed)) {
                    if (!dst.isNullOrEmpty()) {
                        cache[src] = dst
                        wrote = true
                        wroteAny = true
                    }
                }
                if (wrote) {
                    publishProgress(aiEngineLabel, null)
                    emitProgress()
                    ParagraphTranslation.saveCache(cacheFile, cache)
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                lastError = Companion.message(e)
                break
            }
        }
        return wroteAny
    }

    suspend fun runProviders(list: List<uniffi.yuyue_core.TranslateProviderConfig>): Boolean {
        for (provider in list) {
            publishProgress(provider.name, failedEngineName)
            val (results, err) = TranslateHttpClient.translateBatch(
                provider = provider,
                texts = missing,
                targetLang = effectiveLang,
                onBatch = { partial ->
                    var batchWrote = false
                    for ((src, dst) in missing.zip(partial)) {
                        if (!dst.isNullOrEmpty() && cache[src] != dst) {
                            cache[src] = dst
                            batchWrote = true
                        }
                    }
                    if (batchWrote) {
                        publishProgress(provider.name, null)
                        emitProgress()
                    }
                },
            )
            var wrote = false
            for ((src, dst) in missing.zip(results)) {
                if (!dst.isNullOrEmpty()) {
                    cache[src] = dst
                    wrote = true
                }
            }
            if (wrote) {
                publishProgress(provider.name, null)
                ParagraphTranslation.saveCache(cacheFile, cache)
                return true
            }
            failedEngineName = provider.name
            if (err != null) lastError = "${provider.name}：$err"
        }
        return false
    }

    var succeeded = false
    when {
        resolved.isBaihua -> {
            succeeded = runCompanion()
            if (!succeeded && cfg?.isReady != true) {
                lastError = t("请先在「设置 · 书伴」中配置模型")
            }
        }
        preferred == "companion_ai" -> {
            succeeded = runCompanion()
            if (!succeeded && cfg?.isReady != true) {
                lastError = t("请先在「设置 · 书伴」中配置模型")
            }
        }
        chosenProvider != null -> {
            succeeded = runProviders(listOf(chosenProvider))
        }
        else -> {
            succeeded = runProviders(providers)
            if (!succeeded && cfg?.isReady == true) succeeded = runCompanion()
            if (!succeeded && providers.isEmpty() && cfg?.isReady != true) {
                lastError = t("先在「设置 · 工具」里启用翻译引擎，或配置书伴模型")
            }
        }
    }

    val mapped = texts.map { cache[it.trim()] }
    if (mapped.any { it != null }) {
        translateFailure = null
        return mapped to effectiveLang
    }
    translateFailure = lastError ?: t("翻译失败，请检查网络或在「设置 · 工具」中切换引擎")
    return List(texts.size) { null } to effectiveLang
}

/** Turns on what a book's translation & foreign tools need: 译文对照, 点词, 生词, and 难词注释. */
fun ReaderModel.setUpForeign() {
    if (detail?.summary?.format == uniffi.yuyue_core.BookFormat.PDF) return
    pager.translator = { section, texts, onProgress -> translateParagraphs(section, texts, onProgress) }
    pager.onTranslateStart = { section ->
        val providers = enabledTranslateProviders(core)
        val resolved = resolvedBilingualTarget(providers = providers)
        val preferred = TranslatePrefs.bilingualEngine
        val initialEngine = when {
            resolved.isBaihua || preferred == "companion_ai" -> t("书伴 AI")
            else -> providers.firstOrNull { it.id == preferred }?.name
                ?: providers.firstOrNull()?.name
                ?: t("书伴 AI")
        }
        translateProgress = ReaderModel.TranslateProgress(
            section = section,
            targetLabel = resolved.activeLabel,
            engineName = initialEngine,
            completed = 0,
            total = 0,
            fallbackFrom = null,
        )
    }
    pager.onTranslateFinish = { section ->
        if (translateProgress?.section == section) {
            translateProgress = null
        }
    }
    pager.onTranslateEmpty = { section ->
        if (translateProgress?.section == section) {
            translateProgress = null
        }
        val msg = t("当前页暂无可翻译的正文")
        show(Library.Toast(Library.Toast.Icon.Error, msg, ""))
    }
    pager.onTranslateFailed = {
        translateProgress = null
        setTranslateShown(false)
        val msg = translateFailure ?: t("翻译失败，请检查网络或在「设置 · 工具」中切换引擎")
        show(Library.Toast(Library.Toast.Icon.Error, msg, ""))
    }
    val savedTarget = Prefs.string("translateTargetLang.$bookID", "").trim()
    translateTargetLang = savedTarget.ifEmpty { "auto" }
    val savedRaw = Prefs.string("translateMode.$bookID", "")
    val savedMode = savedRaw.takeIf { it.isNotEmpty() }?.let { TranslateMode.of(it) }?.takeIf { it != TranslateMode.OFF }
    if (savedMode != null) {
        val hasFree = enabledTranslateProviders(core).isNotEmpty()
        val aiReady = CompanionConfig.current?.isReady == true
        if (hasFree || aiReady) setTranslateMode(savedMode)
    }
    pager.foreignSection = this::isForeignSection
    loadVocab()
    if (!isForeign) return
    if (detail?.summary?.language?.lowercase()?.startsWith("en") == true) {
        pager.glosser = { section ->
            if (!ForeignPrefs.glosses) emptyList()
            else runCatching { core.glosses(bookID, section.toUInt(), ForeignPrefs.level.toUByte(), ForeignPrefs.glossVocabOnly) }.getOrDefault(emptyList()).map { it.form to it.gloss }
        }
    }
    pager.refreshGlosses()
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

/** 翻译: routes into concurrent multi-engine translation sheet (`MultiTranslateSheet`). */
@Composable
fun TranslateSheet(model: ReaderModel, text: String, recheck: Int, openSettings: () -> Unit, dismiss: () -> Unit) {
    MultiTranslateSheet(model = model, initialText = text, recheck = recheck, openSettings = openSettings, dismiss = dismiss)
}
