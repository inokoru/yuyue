package app.yuyue.reader

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import app.yuyue.companion.Companion
import app.yuyue.companion.CompanionConfig
import app.yuyue.companion.CompanionUsage
import app.yuyue.design.Prefs
import app.yuyue.design.YYFont
import app.yuyue.speech.AudiobookTranscriptLine
import app.yuyue.t
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import uniffi.yuyue_core.LayoutMode
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.PageGeometry
import uniffi.yuyue_core.Paging
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.ReadHighlightStyle
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.Served
import uniffi.yuyue_core.TranslateProviderConfig
import uniffi.yuyue_core.TranslateProviderKind
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.translateSupportedLanguages
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileInputStream
import java.net.URLEncoder
import java.util.Locale
import kotlin.coroutines.resume
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import uniffi.yuyue_core.TextPoint as CoreTextPoint

// MARK: - Unified Media Document Model (Shared by Audiobook & Podcast)

enum class MediaReaderKind(val wireName: String) {
    Audiobook("audiobook"),
    Podcast("podcast"),
}

/** One time-aligned spoken sentence rendered inside `reader.js` as `<span class="s" data-s="index">`. */
data class MediaReaderLine(
    val index: Int,
    val id: String,
    val startSec: Double,
    val endSec: Double,
    val text: String,
    val speaker: String? = null,
    val speakerSlot: Int? = null,
    val speakerRole: String? = null,
    val sectionTitle: String? = null,
    val paragraphBreakBefore: Boolean = false,
    val adNoticeBefore: String? = null,
    val markFillers: Boolean = false,
    val translationText: String? = null,
    val coachNote: String? = null,
    val bookRefTitle: String? = null,
)

/** Complete chapter/episode document served into [MediaReaderController]'s WebView. */
data class MediaReaderDocument(
    /** Stable identity for chapter/episode/mode. Changing [docKey] loads a fresh page; keeping it
     *  while appending [lines] updates `#yy-content` incrementally without flash. */
    val docKey: String,
    val kind: MediaReaderKind,
    val section: UInt,
    val lang: String,
    val kicker: String,
    val title: String,
    val subtitle: String,
    val isSoloPodcast: Boolean,
    val showMonogram: String? = null,
    val chapterNumber: String? = null,
    val metaBadges: List<String> = emptyList(),
    val lines: List<MediaReaderLine>,
) {
    val isEmpty: Boolean get() = lines.isEmpty()
}

/** Unified audio-bound highlight rendered via `yy.setMarks(...)`. */
data class MediaReaderMark(
    val id: String,
    val section: UInt,
    val start: CoreTextPoint,
    val end: CoreTextPoint,
    val text: String,
    val style: MarkStyle,
    val note: String?,
    val startSec: Double?,
    val endSec: Double?,
    val createdAt: Long,
) {
    fun toCoreMark(): Mark = Mark(
        id = id,
        section = section,
        start = start,
        end = end,
        text = text,
        style = style,
        note = note,
        at = createdAt,
        heard = true,
    )
}

data class MediaReaderOpenMark(
    val mark: MediaReaderMark,
    val x: Double,
    val y: Double,
    val rect: TextRect? = null,
)

data class MediaReaderSearchHit(
    val id: String,
    val lineIndex: Int,
    val nth: Int,
    val startSec: Double,
    val snippet: String,
    val matched: String,
)

enum class MediaDetachDirection {
    Above,
    Below,
}

data class MediaWordLookup(
    val word: String,
    val headword: String,
    val section: UInt,
    val start: TextPoint,
    val end: TextPoint,
    val context: String,
    val definition: WordDefinition? = null,
    val mdictSummary: String? = null,
    val dictionaryName: String? = null,
    val gloss: String? = null,
    val kept: Boolean = false,
)

data class MediaSentenceTranslation(
    val section: UInt,
    val sentence: Int,
    val text: String,
    val translated: String? = null,
    val engineName: String? = null,
    val failed: String? = null,
)

// MARK: - Standalone JSON Mark Store (`audiobooks/<id>/media_marks.json` & `podcasts/marks/<id>.json`)

object MediaMarksStore {
    fun load(file: File): List<MediaReaderMark> {
        if (!file.isFile) return emptyList()
        return runCatching { deserialize(file.readText()) }.getOrDefault(emptyList())
    }

    fun save(file: File, marks: List<MediaReaderMark>) {
        runCatching {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(serialize(marks))
            if (!tmp.renameTo(file)) {
                tmp.copyTo(file, overwrite = true)
                tmp.delete()
            }
        }
    }

    internal fun serialize(marks: List<MediaReaderMark>): String = buildString {
        append('[')
        marks.forEachIndexed { idx, m ->
            if (idx > 0) append(',')
            append('{')
            append("\"id\":"); appendJsonString(this, m.id)
            append(",\"section\":"); append(m.section.toInt())
            append(",\"startSentence\":"); append(m.start.sentence.toInt())
            append(",\"startOffset\":"); append(m.start.offset.toInt())
            append(",\"endSentence\":"); append(m.end.sentence.toInt())
            append(",\"endOffset\":"); append(m.end.offset.toInt())
            append(",\"text\":"); appendJsonString(this, m.text)
            append(",\"style\":"); appendJsonString(this, m.style.name)
            append(",\"createdAt\":"); append(m.createdAt)
            if (!m.note.isNullOrEmpty()) {
                append(",\"note\":"); appendJsonString(this, m.note)
            }
            if (m.startSec != null) {
                append(",\"startSec\":"); append(m.startSec)
            }
            if (m.endSec != null) {
                append(",\"endSec\":"); append(m.endSec)
            }
            append('}')
        }
        append(']')
    }

    internal fun deserialize(raw: String): List<MediaReaderMark> {
        val parsed = SimpleJsonParser(raw).parseValue() as? List<*> ?: return emptyList()
        return buildList(parsed.size) {
            for (item in parsed) {
                val o = item as? Map<*, *> ?: continue
                val id = (o["id"] as? String)?.takeIf { it.isNotEmpty() } ?: continue
                val styleName = (o["style"] as? String) ?: MarkStyle.YELLOW.name
                val style = MarkStyle.entries.firstOrNull { it.name.equals(styleName, ignoreCase = true) }
                    ?: MarkStyle.YELLOW
                add(
                    MediaReaderMark(
                        id = id,
                        section = ((o["section"] as? Number)?.toInt() ?: 0).coerceAtLeast(0).toUInt(),
                        start = CoreTextPoint(
                            ((o["startSentence"] as? Number)?.toInt() ?: 0).coerceAtLeast(0).toUInt(),
                            ((o["startOffset"] as? Number)?.toInt() ?: 0).coerceAtLeast(0).toUInt(),
                        ),
                        end = CoreTextPoint(
                            ((o["endSentence"] as? Number)?.toInt() ?: 0).coerceAtLeast(0).toUInt(),
                            ((o["endOffset"] as? Number)?.toInt() ?: 0).coerceAtLeast(0).toUInt(),
                        ),
                        text = (o["text"] as? String) ?: "",
                        style = style,
                        note = (o["note"] as? String)?.takeIf { it.isNotEmpty() },
                        startSec = (o["startSec"] as? Number)?.toDouble(),
                        endSec = (o["endSec"] as? Number)?.toDouble(),
                        createdAt = (o["createdAt"] as? Number)?.toLong() ?: System.currentTimeMillis(),
                    ),
                )
            }
        }
    }

    private fun appendJsonString(sb: StringBuilder, value: String) {
        sb.append('"')
        for (ch in value) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch.code < 0x20) {
                    sb.append("\\u%04x".format(ch.code))
                } else {
                    sb.append(ch)
                }
            }
        }
        sb.append('"')
    }

    private class SimpleJsonParser(private val s: String) {
        private var pos = 0

        fun parseValue(): Any? {
            skipWs()
            if (pos >= s.length) return null
            return when (s[pos]) {
                '{' -> parseObject()
                '[' -> parseArray()
                '"' -> parseString()
                't' -> { pos += 4; true }
                'f' -> { pos += 5; false }
                'n' -> { pos += 4; null }
                else -> parseNumber()
            }
        }

        private fun parseObject(): Map<String, Any?> {
            pos++ // '{'
            val map = LinkedHashMap<String, Any?>()
            skipWs()
            if (pos < s.length && s[pos] == '}') { pos++; return map }
            while (pos < s.length) {
                skipWs()
                val key = parseString()
                skipWs()
                if (pos < s.length && s[pos] == ':') pos++
                map[key] = parseValue()
                skipWs()
                if (pos < s.length && s[pos] == ',') { pos++; continue }
                if (pos < s.length && s[pos] == '}') { pos++; break }
                break
            }
            return map
        }

        private fun parseArray(): List<Any?> {
            pos++ // '['
            val list = ArrayList<Any?>()
            skipWs()
            if (pos < s.length && s[pos] == ']') { pos++; return list }
            while (pos < s.length) {
                list.add(parseValue())
                skipWs()
                if (pos < s.length && s[pos] == ',') { pos++; continue }
                if (pos < s.length && s[pos] == ']') { pos++; break }
                break
            }
            return list
        }

        private fun parseString(): String {
            pos++ // '"'
            val sb = StringBuilder()
            while (pos < s.length) {
                val ch = s[pos++]
                if (ch == '"') break
                if (ch == '\\' && pos < s.length) {
                    when (val esc = s[pos++]) {
                        '"', '\\', '/' -> sb.append(esc)
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> if (pos + 4 <= s.length) {
                            sb.append(s.substring(pos, pos + 4).toInt(16).toChar())
                            pos += 4
                        }
                        else -> sb.append(esc)
                    }
                } else {
                    sb.append(ch)
                }
            }
            return sb.toString()
        }

        private fun parseNumber(): Number {
            val start = pos
            while (pos < s.length && s[pos] in "0123456789+-.eE") pos++
            val token = s.substring(start, pos)
            return if (token.contains('.') || token.contains('e') || token.contains('E')) {
                token.toDoubleOrNull() ?: 0.0
            } else {
                token.toLongOrNull() ?: 0L
            }
        }

        private fun skipWs() {
            while (pos < s.length && s[pos].isWhitespace()) pos++
        }
    }
}

// MARK: - Editorial HTML Builder (Contract-Exact Match to Apple `MediaReaderHTMLBuilder`)

object MediaReaderHTMLBuilder {
    internal const val CSP =
        "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline' data:; img-src 'self' data:; font-src 'self' data:; media-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'"

    private val FILLER_REGEXES = listOf(
        Regex("(呃[，,、]?)"),
        Regex("(嗯[，,、]?)"),
        Regex("(那个[，,、])"),
        Regex("(就是说[，,、]?)"),
        Regex("(怎么说呢[，,、]?)"),
        Regex("(\\b(?:um|uh|you know|like),?\\s+)", RegexOption.IGNORE_CASE),
    )

    fun escapeHtml(text: String): String {
        val out = StringBuilder(text.length + 8)
        for (ch in text) {
            when (ch) {
                '&' -> out.append("&amp;")
                '<' -> out.append("&lt;")
                '>' -> out.append("&gt;")
                '"' -> out.append("&quot;")
                '\'' -> out.append("&#39;")
                else -> out.append(ch)
            }
        }
        return out.toString()
    }

    fun formatClock(sec: Double): String {
        val total = max(0, floor(if (sec.isFinite()) sec else 0.0).toInt())
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) {
            String.format(Locale.US, "%d:%02d:%02d", h, m, s)
        } else {
            String.format(Locale.US, "%02d:%02d", m, s)
        }
    }

    /**
     * Groups flat audiobook lines into natural editorial paragraphs (~3–4 sentences or ~130 CJK chars)
     * so raw ASR and aligned lines read like a real typeset book rather than ragged one-line fragments.
     */
    fun buildAudiobookLines(
        raw: List<AudiobookTranscriptLine>,
        forceParagraphEvery: Int = 3,
    ): List<MediaReaderLine> {
        val out = ArrayList<MediaReaderLine>(raw.size)
        var paraSentences = 0
        var paraChars = 0
        var prevEnd: Double? = null

        for ((idx, line) in raw.withIndex()) {
            val trimmed = line.text.trim()
            val gap = prevEnd?.let { line.startSec - it } ?: 0.0
            val breakBefore = when {
                idx == 0 -> true
                gap >= 1.35 -> true
                paraSentences >= forceParagraphEvery && paraChars >= 95 -> true
                paraChars >= 165 -> true
                else -> false
            }
            if (breakBefore) {
                paraSentences = 0
                paraChars = 0
            }
            out.add(
                MediaReaderLine(
                    index = idx,
                    id = line.id,
                    startSec = line.startSec,
                    endSec = line.endSec,
                    text = trimmed.ifEmpty { line.text },
                    paragraphBreakBefore = breakBefore,
                ),
            )
            paraSentences += 1
            paraChars += trimmed.length
            prevEnd = line.endSec
        }
        return out
    }

    /**
     * Wraps common spoken verbal fillers in `<span class="yy-filler">...</span>` for Podcast
     * "去口水顺读" mode while keeping exact character offsets intact when the toggle is off.
     */
    fun renderSentenceInnerHtml(raw: String, markFillers: Boolean): String {
        val escaped = escapeHtml(raw)
        if (!markFillers) return escaped
        var result = escaped
        for (regex in FILLER_REGEXES) {
            result = regex.replace(result) { m -> "<span class=\"yy-filler\">${m.groupValues[1]}</span>" }
        }
        return result
    }

    fun buildBodyInnerHtml(doc: MediaReaderDocument): String {
        val html = StringBuilder(max(1024, doc.lines.size * 120))

        if (doc.kind == MediaReaderKind.Podcast) {
            html.append("<header class=\"yy-media-head\">")
            val badgeText = doc.showMonogram?.takeIf { it.isNotEmpty() }
                ?: doc.kicker.substringBefore('·').trim()
            val isCjkBadge = badgeText.any { it.code in 0x4E00..0x9FFF }
            val shortBadge = if (isCjkBadge) badgeText.take(2) else badgeText.take(10)
            html.append("<div class=\"yy-pod-head-row\">")
            if (shortBadge.isNotEmpty()) {
                val badgeClass = if (isCjkBadge) "yy-pod-emblem-t is-cjk" else "yy-pod-emblem-t"
                html.append("<div class=\"yy-pod-emblem\" aria-hidden=\"true\"><span class=\"yy-pod-emblem-k\">POD</span><span class=\"")
                    .append(badgeClass)
                    .append("\">")
                    .append(escapeHtml(shortBadge))
                    .append("</span></div>")
            }
            html.append("<div class=\"yy-pod-head-meta\">")
            if (doc.title.isNotEmpty()) {
                html.append("<h1 class=\"yy-media-title\">").append(escapeHtml(doc.title)).append("</h1>")
            }
            if (doc.kicker.isNotEmpty()) {
                html.append("<p class=\"yy-media-kicker\">").append(escapeHtml(doc.kicker)).append("</p>")
            }
            if (doc.subtitle.isNotEmpty()) {
                html.append("<p class=\"yy-media-sub\">").append(escapeHtml(doc.subtitle)).append("</p>")
            }
            html.append("</div></div></header>")
        } else {
            html.append("<header class=\"yy-media-head yy-ab-head\">")
            if (!doc.chapterNumber.isNullOrEmpty()) {
                html.append("<span class=\"yy-ab-num\">").append(escapeHtml(doc.chapterNumber)).append("</span>")
            }
            if (doc.title.isNotEmpty()) {
                html.append("<h1 class=\"yy-media-title\">").append(escapeHtml(doc.title)).append("</h1>")
            }
            if (doc.kicker.isNotEmpty()) {
                html.append("<span class=\"yy-ab-credit\">").append(escapeHtml(doc.kicker)).append("</span>")
            }
            if (doc.subtitle.isNotEmpty()) {
                html.append("<p class=\"yy-media-sub\" style=\"flex-basis:100%\">").append(escapeHtml(doc.subtitle)).append("</p>")
            }
            html.append("</header>")
        }

        if (doc.lines.isEmpty()) return html.toString()

        when (doc.kind) {
            MediaReaderKind.Audiobook -> {
                html.append("<div class=\"yy-ab-prose\">\n")
                var inPara = false
                for (line in doc.lines) {
                    if (line.paragraphBreakBefore || !inPara) {
                        if (inPara) html.append("</p>\n")
                        html.append("<p class=\"yy-media-block\"><span class=\"yy-ab-breath\" aria-hidden=\"true\"><i></i><i></i><i></i></span>")
                        inPara = true
                    }
                    val inner = renderSentenceInnerHtml(line.text, markFillers = false)
                    html.append("<span class=\"s\" data-s=\"").append(line.index).append("\">").append(inner).append("</span>")
                }
                if (inPara) html.append("</p>\n")
                html.append("</div>\n")
            }

            MediaReaderKind.Podcast -> {
                fun appendPodcastTurnExtras(
                    bookRefs: List<String>,
                    translations: List<String>,
                    coachNotes: List<String>,
                ) {
                    if (bookRefs.isNotEmpty()) {
                        html.append("<div class=\"yy-pod-bookref-row\">")
                        for (title in bookRefs) {
                            html.append("<span class=\"yy-pod-bookref\">《").append(escapeHtml(title)).append("》</span>")
                        }
                        html.append("</div>")
                    }
                    if (translations.isNotEmpty() || coachNotes.isNotEmpty()) {
                        html.append("<div class=\"yy-pod-coach-card\">")
                        if (translations.isNotEmpty()) {
                            html.append("<div>").append(escapeHtml(translations.joinToString(" "))).append("</div>")
                        }
                        if (coachNotes.isNotEmpty()) {
                            html.append("<div class=\"yy-pod-coach-note\">")
                                .append(escapeHtml(coachNotes.joinToString(" · ")))
                                .append("</div>")
                        }
                        html.append("</div>")
                    }
                }

                if (doc.isSoloPodcast) {
                    var inBlock = false
                    val blockBooks = ArrayList<String>()
                    val blockTrans = ArrayList<String>()
                    val blockCoach = ArrayList<String>()
                    fun closeSoloBlock() {
                        if (!inBlock) return
                        html.append("</p>")
                        appendPodcastTurnExtras(blockBooks, blockTrans, blockCoach)
                        html.append("</div>\n")
                        inBlock = false
                        blockBooks.clear()
                        blockTrans.clear()
                        blockCoach.clear()
                    }

                    for ((i, line) in doc.lines.withIndex()) {
                        val ad = line.adNoticeBefore
                        if (!ad.isNullOrEmpty()) {
                            closeSoloBlock()
                            html.append("<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">")
                                .append(escapeHtml(ad))
                                .append("</span></div>\n")
                        }
                        val startNew = i == 0 || line.paragraphBreakBefore || line.sectionTitle != null
                        if (startNew) {
                            closeSoloBlock()
                            html.append("<div class=\"yy-media-block yy-pod-solo\">")
                            html.append("<div class=\"yy-pod-speaker-row\">")
                            html.append("<span class=\"yy-pod-solo-dot\" aria-hidden=\"true\"></span>")
                            html.append("<span class=\"yy-pod-time\">").append(formatClock(line.startSec)).append("</span>")
                            val sec = line.sectionTitle
                            if (!sec.isNullOrEmpty()) {
                                html.append("<span class=\"yy-pod-speaker-role\">").append(escapeHtml(sec)).append("</span>")
                            }
                            html.append("<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>")
                            html.append("</div><p class=\"yy-pod-body\">")
                            inBlock = true
                        }
                        val inner = renderSentenceInnerHtml(line.text, markFillers = line.markFillers)
                        if (inBlock && !startNew && i > 0 && needsSpaceBetween(doc.lines[i - 1].text, line.text)) {
                            html.append(' ')
                        }
                        html.append("<span class=\"s\" data-s=\"").append(line.index).append("\">").append(inner).append("</span>")
                        line.bookRefTitle?.takeIf { it.isNotEmpty() && it !in blockBooks }?.let(blockBooks::add)
                        line.translationText?.takeIf { it.isNotEmpty() }?.let(blockTrans::add)
                        line.coachNote?.takeIf { it.isNotEmpty() }?.let(blockCoach::add)
                    }
                    closeSoloBlock()
                } else {
                    var inTurn = false
                    var currentSpeaker: String? = null
                    val turnBooks = ArrayList<String>()
                    val turnTrans = ArrayList<String>()
                    val turnCoach = ArrayList<String>()
                    fun closeTurn() {
                        if (!inTurn) return
                        html.append("</p>")
                        appendPodcastTurnExtras(turnBooks, turnTrans, turnCoach)
                        html.append("</div>\n")
                        inTurn = false
                        currentSpeaker = null
                        turnBooks.clear()
                        turnTrans.clear()
                        turnCoach.clear()
                    }

                    for ((i, line) in doc.lines.withIndex()) {
                        val ad = line.adNoticeBefore
                        if (!ad.isNullOrEmpty()) {
                            closeTurn()
                            html.append("<div class=\"yy-pod-ad\"><span class=\"yy-pod-ad-pill\">")
                                .append(escapeHtml(ad))
                                .append("</span></div>\n")
                        }
                        val speaker = line.speaker.orEmpty()
                        val startNew = !inTurn || speaker != currentSpeaker || line.paragraphBreakBefore
                        if (startNew) {
                            closeTurn()
                            val slot = abs(line.speakerSlot ?: 0) % 4
                            html.append("<div class=\"yy-media-block yy-pod-turn\" data-speaker-slot=\"").append(slot).append("\">")
                            html.append("<div class=\"yy-pod-speaker-row\">")
                            if (speaker.isNotEmpty()) {
                                html.append("<span class=\"yy-pod-speaker-pill\">").append(escapeHtml(speaker)).append("</span>")
                            }
                            val role = line.speakerRole
                            if (!role.isNullOrEmpty()) {
                                html.append("<span class=\"yy-pod-speaker-role\">").append(escapeHtml(role)).append("</span>")
                            }
                            html.append("<span class=\"yy-pod-time\">").append(formatClock(line.startSec)).append("</span>")
                            html.append("<span class=\"yy-pod-eq\" aria-hidden=\"true\"><i></i><i></i><i></i></span>")
                            html.append("</div><p class=\"yy-pod-body\">")
                            inTurn = true
                            currentSpeaker = speaker
                        }
                        val inner = renderSentenceInnerHtml(line.text, markFillers = line.markFillers)
                        if (!startNew && i > 0 && needsSpaceBetween(doc.lines[i - 1].text, line.text)) {
                            html.append(' ')
                        }
                        html.append("<span class=\"s\" data-s=\"").append(line.index).append("\">").append(inner).append("</span>")
                        line.bookRefTitle?.takeIf { it.isNotEmpty() && it !in turnBooks }?.let(turnBooks::add)
                        line.translationText?.takeIf { it.isNotEmpty() }?.let(turnTrans::add)
                        line.coachNote?.takeIf { it.isNotEmpty() }?.let(turnCoach::add)
                    }
                    closeTurn()
                }
            }
        }

        return html.toString()
    }

    private fun needsSpaceBetween(a: String, b: String): Boolean {
        val last = a.lastOrNull() ?: return false
        val first = b.firstOrNull() ?: return false
        return last.code in 0..127 && first.code in 0..127
    }

    fun findSearchHits(lines: List<MediaReaderLine>, query: String): List<MediaReaderSearchHit> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val hits = ArrayList<MediaReaderSearchHit>()
        for (line in lines) {
            var fromIdx = 0
            var nth = 0
            while (fromIdx <= line.text.length - q.length) {
                val found = line.text.indexOf(q, startIndex = fromIdx, ignoreCase = true)
                if (found < 0) break
                hits.add(
                    MediaReaderSearchHit(
                        id = "${line.index}-$nth",
                        lineIndex = line.index,
                        nth = nth,
                        startSec = line.startSec,
                        snippet = line.text,
                        matched = line.text.substring(found, found + q.length),
                    ),
                )
                nth += 1
                fromIdx = found + max(1, q.length)
            }
        }
        return hits
    }

    fun installedFontsCss(): String = runCatching {
        val css = StringBuilder()
        for (pack in FontShelf.catalog) {
            if (!FontShelf.isReady(pack.id)) continue
            val family = if (pack.id == "wenkai") "\"LXGW WenKai\"" else "\"yy-${pack.id}\""
            for (file in pack.files) {
                val encoded = encodePathSegment(file.file)
                val weight = if (file.weight.isBlank()) "font-weight:100 900;" else "font-weight:${file.weight};"
                css.append("@font-face{font-family:").append(family)
                    .append(";src:url(\"/fonts/").append(encoded).append("\");")
                    .append(weight).append("font-display:swap}")
            }
        }
        for (name in FontShelf.files) {
            val encoded = encodePathSegment(name)
            val clean = name.filterNot { it in "\"\\<>;{}" }
            css.append("@font-face{font-family:\"yy-file:").append(clean)
                .append("\";src:url(\"/fonts/").append(encoded)
                .append("\");font-weight:100 900;font-display:swap}")
        }
        css.toString()
    }.getOrDefault("")

    private fun encodePathSegment(raw: String): String =
        URLEncoder.encode(raw, "UTF-8").replace("+", "%20")

    fun buildFullDocument(
        doc: MediaReaderDocument,
        paperId: String,
        fontSize: Double,
        readHighlightStyle: ReadHighlightStyle? = null,
        hasCustomFont: Boolean = false,
        topInset: Double = 18.0,
        bottomInset: Double = 96.0,
        sideMargin: Double = 24.0,
        audioFocus: Boolean = false,
        cleanFillers: Boolean = false,
        blindBlur: Boolean = false,
        einkOn: Boolean = false,
        einkGray: Boolean = false,
        fontsCss: String = "",
        cssVersion: String? = null,
        jsVersion: String? = null,
        customPaperStyle: String? = null,
        customPaperTexture: String? = null,
        customBgImageUrl: String? = null,
        customBgImageMode: String? = null,
        customBgImageOpacity: Double? = null,
        systemSansCss: String? = null,
    ): String {
        val effectivePaperId = if (einkOn) "eink" else paperId
        val hl = readHighlightStyle ?: ReadHighlightStyle.TEXT
        val inkAttr = if (hl == ReadHighlightStyle.TEXT) "" else " data-yy-ink-style=\"${hl.cssName()}\""
        val einkAttr = buildString {
            if (einkOn) {
                append(" data-yy-eink=\"1\"")
                if (einkGray) append(" data-yy-eink-gray=\"1\"")
            }
        }
        val focusAttr = if (audioFocus) " data-yy-audio-focus=\"1\"" else ""
        val fillerAttr = if (cleanFillers) " data-yy-clean-fillers=\"1\"" else ""
        val blindAttr = if (blindBlur) " data-yy-blind=\"1\"" else ""
        val fontAttr = if (hasCustomFont) " data-yy-font=\"1\"" else ""
        val fontStyleTag = if (fontsCss.isEmpty()) "" else "\n<style id=\"yy-fonts\">$fontsCss</style>"
        val body = buildBodyInnerHtml(doc)
        val style = "--yy-fs:${fontSize.roundToInt()}px;--yy-margin:${sideMargin.roundToInt()}px;--yy-top:${topInset.roundToInt()}px;--yy-bottom:${bottomInset.roundToInt()}px;--yy-cols:1"

        var html = """<!DOCTYPE html>
<html lang="${escapeHtml(doc.lang)}" data-yy-android="1" data-yy-paper="$effectivePaperId" data-yy-mode="scrolled" data-yy-paging="native" data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full" data-yy-kind="${doc.kind.wireName}"$fontAttr$inkAttr$einkAttr$focusAttr$fillerAttr$blindAttr style="$style">
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="$CSP">
<meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
<link rel="stylesheet" href="/app/reader.css">$fontStyleTag
</head>
<body>
<yy-bg></yy-bg>
<main id="yy-content" class="yy-section" data-section="${doc.section}" data-kind="${doc.kind.wireName}">$body</main>
<script src="/app/reader.js"></script>
</body>
</html>"""

        html = SectionPage.rewriteAppAssetUrls(
            html = html,
            cssVersion = cssVersion,
            jsVersion = jsVersion,
        )
        if (!einkOn && (customPaperStyle != null || customPaperTexture != null || customBgImageUrl != null)) {
            html = PaperAppearance.applyToHTML(
                body = html,
                presetID = effectivePaperId,
                customStyle = customPaperStyle,
                customTexture = customPaperTexture,
                bgImageURL = customBgImageUrl,
                bgImageMode = customBgImageMode,
                bgImageOpacity = customBgImageOpacity,
            )
        }
        if (!systemSansCss.isNullOrEmpty()) {
            html = SystemSans.inject(html, systemSansCss)
        }
        return html
    }

    fun buildFullDocumentForContext(
        context: Context,
        doc: MediaReaderDocument,
        settings: ReaderSettings,
        topInset: Double,
        bottomInset: Double,
        sideMargin: Double,
        audioFocus: Boolean,
        cleanFillers: Boolean,
        blindBlur: Boolean,
    ): String {
        val resolved = PaperAppearance.resolve(settings)
        val einkOn = EInk.on
        val einkGray = EInk.grayscaleImages
        val custom = resolved.custom
        val bgUrl = Papers.imageURL(custom)
        return buildFullDocument(
            doc = doc,
            paperId = resolved.preset.tokens.id,
            fontSize = settings.fontSize,
            readHighlightStyle = settings.readHighlight,
            hasCustomFont = settings.font != null || settings.fontFace != null,
            topInset = topInset,
            bottomInset = bottomInset,
            sideMargin = sideMargin,
            audioFocus = audioFocus,
            cleanFillers = cleanFillers,
            blindBlur = blindBlur,
            einkOn = einkOn,
            einkGray = einkGray,
            fontsCss = installedFontsCss(),
            cssVersion = SectionPage.appAssetVersion(context, "reader.css"),
            jsVersion = SectionPage.appAssetVersion(context, "reader.js"),
            customPaperStyle = custom?.let { uniffi.yuyue_core.paperStyle(it) },
            customPaperTexture = custom?.texture?.css,
            customBgImageUrl = bgUrl,
            customBgImageMode = if (bgUrl != null) (custom?.bgImageMode ?: uniffi.yuyue_core.PaperImageMode.COVER).css else null,
            customBgImageOpacity = if (bgUrl != null) custom?.bgImageOpacity else null,
            systemSansCss = SystemSans.css(YYFont.Sans.css),
        )
    }
}

// MARK: - Unified MediaReaderController (Powers Both Audiobook & Podcast)

@SuppressLint("SetJavaScriptEnabled")
class MediaReaderController(
    private val context: Context,
    val core: YuyueCore,
    private val audioFocusKey: String = "media.audioFocus",
    defaultAudioFocus: Boolean = false,
    private val topInset: Double = 16.0,
    private val bottomInset: Double = 108.0,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    val webView: ReaderWebView = ReaderWebView(context)

    var settings by mutableStateOf(
        runCatching { core.readerSettings() }.getOrNull()
            ?: ReaderSettings(Paper.KAMI, LayoutMode.SCROLLED, null, 18.0, null, null, null, null, true),
    )
        private set

    var document by mutableStateOf<MediaReaderDocument?>(null)
        private set
    var isReady by mutableStateOf(false)
        private set
    var activeIndex by mutableStateOf<Int?>(null)
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var scrollProgress by mutableDoubleStateOf(0.0)
        private set
    var visibleSentence by mutableIntStateOf(0)
        private set

    // Smart scroll-detach + "回声条"
    var isUserDetached by mutableStateOf(false)
        private set
    var detachDirection by mutableStateOf(MediaDetachDirection.Above)
        private set
    private var suppressDetachUntilMs = 0L
    private var lastAutoScrolledIndex: Int? = null

    // Interactive reader surfaces
    var selection by mutableStateOf<TextSelection?>(null)
    var openMark by mutableStateOf<MediaReaderOpenMark?>(null)
    var markDragging by mutableStateOf(false)
    var lookup by mutableStateOf<MediaWordLookup?>(null)
    var sentenceTranslation by mutableStateOf<MediaSentenceTranslation?>(null)
    var lastStyle by mutableStateOf(
        Prefs.string(STYLE_KEY).let { saved ->
            MarkStyle.entries.firstOrNull { it.name == saved } ?: MarkStyle.YELLOW
        },
    )
    var mediaMarks by mutableStateOf<List<MediaReaderMark>>(emptyList())
        private set

    // Bilingual translation state
    @set:JvmName("_setTranslateMode")
    var translateMode by mutableStateOf(TranslateMode.OFF)
        private set
    var translateTargetLang by mutableStateOf("auto")
    var isTranslating by mutableStateOf(false)
        private set
    var translateProgress by mutableStateOf<Pair<Int, Int>?>(null)
        private set
    var translateError by mutableStateOf<String?>(null)
        private set
    private var translateJob: Job? = null
    private val cachedTranslations = HashMap<String, JSONArray>()

    // Instant search state
    var searchShown by mutableStateOf(false)
    @set:JvmName("_setSearchQuery")
    var searchQuery by mutableStateOf("")
        private set
    var searchHits by mutableStateOf<List<MediaReaderSearchHit>>(emptyList())
        private set
    var activeHitIndex by mutableStateOf<Int?>(null)
        private set

    // Craft reading mode flags
    var audioFocus by mutableStateOf(
        if (Prefs.isReady) Prefs.bool(audioFocusKey, defaultAudioFocus) else defaultAudioFocus,
    )
        private set
    var cleanFillers by mutableStateOf(false)
        private set
    var blindBlur by mutableStateOf(false)
        private set

    // Book ID used when saving vocab words
    var vocabBookId: String = "media"

    // Host callbacks
    var onSeekSentence: ((Int) -> Unit)? = null
    var onSaveMark: ((TextSelection, MarkStyle, String?) -> MediaReaderMark?)? = null
    var onThoughtSelection: ((TextSelection) -> Unit)? = null
    var onUpdateMarkStyle: ((MediaReaderMark, MarkStyle) -> Unit)? = null
    var onUpdateMarkNote: ((MediaReaderMark, String?) -> Unit)? = null
    var onUpdateMarkRange: ((MediaReaderMark, CoreTextPoint, CoreTextPoint, String) -> Unit)? = null
    var onDeleteMark: ((MediaReaderMark) -> Unit)? = null
    var onOpenCompanion: ((String?) -> Unit)? = null
    var onVocabChanged: (() -> Unit)? = null
    var onToast: ((String) -> Unit)? = null

    private var loadedDocKey: String? = null
    private var loadedLines: List<MediaReaderLine> = emptyList()
    private var loadGeneration = 0
    @Volatile
    private var cachedHtml = ""
    private var closed = false
    private var lastViewportWidthDp = 390.0
    private var sideMarginDp = 24.0

    private data class PlaybackSnapshot(
        val index: Int?,
        val elapsedMs: Double,
        val durationMs: Double,
        val playing: Boolean,
    )
    private var pendingPlayback: PlaybackSnapshot? = null

    val paperTokens: app.yuyue.design.YYPaper
        get() = if (EInk.on) EInk.paper else PaperAppearance.resolve(settings).tokens

    init {
        if (app.yuyue.BuildConfig.DEBUG) WebView.setWebContentsDebuggingEnabled(true)
        PaperAppearance.syncFromContext(context)
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            useWideViewPort = true
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
            mediaPlaybackRequiresUserGesture = true
            cacheMode = WebSettings.LOAD_DEFAULT
            textZoom = 100
        }
        webView.isHorizontalScrollBarEnabled = false
        webView.isVerticalScrollBarEnabled = false
        webView.overScrollMode = WebView.OVER_SCROLL_NEVER
        webView.addJavascriptInterface(Bridge(), "yyNative")
        webView.webViewClient = Client()
        webView.scrolled = { _ -> userInteractedWithScroll() }
        updateWebBackground()
    }

    // MARK: - Reading Flags

    fun setAudioFocusEnabled(on: Boolean) {
        if (audioFocus == on) return
        audioFocus = on
        if (Prefs.isReady) Prefs.set(audioFocusKey, on)
        syncRootFlag("data-yy-audio-focus", on)
    }

    fun setCleanFillersEnabled(on: Boolean) {
        if (cleanFillers == on) return
        cleanFillers = on
        syncRootFlag("data-yy-clean-fillers", on)
    }

    fun setBlindBlurEnabled(on: Boolean) {
        if (blindBlur == on) return
        blindBlur = on
        syncRootFlag("data-yy-blind", on)
    }

    // MARK: - Document Loading & Zero-Flash Incremental Streaming

    fun syncDocument(doc: MediaReaderDocument, viewportWidthDp: Double = lastViewportWidthDp) {
        if (closed) return
        if (viewportWidthDp > 100.0) lastViewportWidthDp = viewportWidthDp
        document = doc
        val computedMargin = computeSideMargin(lastViewportWidthDp, doc.kind)
        val marginChanged = abs(computedMargin - sideMarginDp) >= 4.0
        sideMarginDp = computedMargin

        if (loadedDocKey != doc.docKey) {
            loadedDocKey = doc.docKey
            loadedLines = doc.lines
            isReady = false
            isUserDetached = false
            lastAutoScrolledIndex = null
            selection = null
            openMark = null
            lookup = null
            sentenceTranslation = null
            loadGeneration += 1
            cachedHtml = MediaReaderHTMLBuilder.buildFullDocumentForContext(
                context = context,
                doc = doc,
                settings = settings,
                topInset = topInset,
                bottomInset = bottomInset,
                sideMargin = sideMarginDp,
                audioFocus = audioFocus,
                cleanFillers = cleanFillers,
                blindBlur = blindBlur,
            )
            val safeKey = URLEncoder.encode(doc.docKey, "UTF-8").replace("+", "%20")
            webView.resetTouchState()
            webView.stopLoading()
            webView.scrollTo(0, 0)
            webView.loadUrl("${SectionPage.ORIGIN}/media/$safeKey.html?g=$loadGeneration")
            if (searchQuery.isNotEmpty()) recomputeSearchHits()
            return
        }

        if (doc.lines != loadedLines) {
            loadedLines = doc.lines
            val newBody = MediaReaderHTMLBuilder.buildBodyInnerHtml(doc)
            if (isReady) {
                patchBodyInPlace(newBody)
            } else {
                cachedHtml = MediaReaderHTMLBuilder.buildFullDocumentForContext(
                    context = context,
                    doc = doc,
                    settings = settings,
                    topInset = topInset,
                    bottomInset = bottomInset,
                    sideMargin = sideMarginDp,
                    audioFocus = audioFocus,
                    cleanFillers = cleanFillers,
                    blindBlur = blindBlur,
                )
            }
            if (searchQuery.isNotEmpty()) recomputeSearchHits()
        } else if (marginChanged && isReady) {
            syncAppearance()
        }
    }

    fun updateViewportWidth(widthDp: Double) {
        if (closed || widthDp <= 100.0) return
        lastViewportWidthDp = widthDp
        val kind = document?.kind ?: MediaReaderKind.Audiobook
        val next = computeSideMargin(widthDp, kind)
        if (abs(next - sideMarginDp) < 2.0) return
        sideMarginDp = next
        if (isReady) {
            call("yy.applySettings(${JSONObject().put("margin", sideMarginDp)})")
        }
    }

    private fun computeSideMargin(viewportWidthDp: Double, kind: MediaReaderKind): Double {
        val w = max(320.0, viewportWidthDp)
        val s = settings
        val explicitLeft = s.insets?.left
        if (explicitLeft != null && explicitLeft > 0.0) {
            return explicitLeft.coerceIn(16.0, w * 0.35).roundToInt().toDouble()
        }
        var m = ReaderColumns.sideMargin(w, s.fontSize, 1u.toUByte(), s.bodyWidth)
        if (kind == MediaReaderKind.Audiobook) {
            val floorMargin = if (w >= 600.0) 40.0 else 22.0
            m = max(floorMargin, m)
        } else if (w >= 640.0) {
            val norm = normalizeBodyWidth(s.bodyWidth)
            val capWidth = if (norm >= 0.75) 740.0 else if (norm <= 0.25) 500.0 else 596.0
            val capMargin = max(36.0, ((w - capWidth) / 2.0).roundToInt().toDouble())
            m = max(m, capMargin)
        }
        return m
    }

    private fun patchBodyInPlace(innerHtml: String) {
        if (closed) return
        val quoted = JSONObject.quote(innerHtml)
        val js = """
            (function(html){
                var main = document.getElementById('yy-content');
                if (main) {
                    main.innerHTML = html;
                    main.setAttribute('data-yy-dirty', '1');
                    if (window.yy) yy.relayout();
                }
            })($quoted);
        """.trimIndent()
        webView.evaluateJavascript(js, null)
        syncMarksToWebView()
        pendingPlayback?.let { p ->
            pushPlaybackToWebView(p.index, p.elapsedMs, p.durationMs, p.playing)
        }
    }

    // MARK: - Appearance Sync (Shared `ReaderSettings` / `PaperAppearance` / `EInk` / `FontShelf`)

    fun refreshAppearanceFromCore() {
        val latest = runCatching { core.readerSettings() }.getOrNull() ?: return
        settings = latest
        syncAppearance()
    }

    fun updateSettings(edit: (ReaderSettings) -> ReaderSettings) {
        val next = edit(settings)
        if (next == settings) return
        settings = next
        runCatching { core.setReaderSettings(next) }
        syncAppearance()
    }

    fun syncAppearance() {
        if (closed) return
        updateWebBackground()
        val kind = document?.kind ?: MediaReaderKind.Audiobook
        sideMarginDp = computeSideMargin(lastViewportWidthDp, kind)
        if (!isReady) return
        syncFontsToWebView()
        val geom = PageGeometry(Paging.NATIVE, sideMarginDp, topInset, bottomInset, 1u.toUByte(), EInk.on)
        val payload = settings.script(geom, vertical = false).apply {
            put("mode", "scrolled")
            put("writing", JSONObject.NULL)
            put("top", topInset)
            put("bottom", bottomInset)
            put("margin", sideMarginDp)
            put("cols", 1)
            put("eink", EInk.on)
            put("einkGray", EInk.grayscaleImages)
        }
        call("yy.applySettings($payload)")
        syncRootFlag("data-yy-audio-focus", audioFocus)
        syncRootFlag("data-yy-clean-fillers", cleanFillers)
        syncRootFlag("data-yy-blind", blindBlur)
    }

    fun syncFontsToWebView() {
        if (closed || !isReady) return
        val css = MediaReaderHTMLBuilder.installedFontsCss()
        val quoted = JSONObject.quote(css)
        val js = """
            (function(css){
                var el = document.getElementById('yy-fonts');
                if (!css) { if (el) el.remove(); return; }
                if (!el) {
                    el = document.createElement('style');
                    el.id = 'yy-fonts';
                    document.head.appendChild(el);
                }
                if (el.textContent !== css) el.textContent = css;
            })($quoted);
        """.trimIndent()
        webView.evaluateJavascript(js, null)
    }

    private fun updateWebBackground() {
        webView.setBackgroundColor(paperTokens.bg.toArgb())
    }

    private fun syncRootFlag(attr: String, on: Boolean) {
        if (closed || !isReady) return
        val quoted = JSONObject.quote(attr)
        val js = if (on) {
            "document.documentElement.setAttribute($quoted, '1');"
        } else {
            "document.documentElement.removeAttribute($quoted);"
        }
        webView.evaluateJavascript(js, null)
    }

    // MARK: - Live Playback Sync & Smart Scroll-Detach ("回声条")

    fun syncPlayback(activeIndex: Int?, elapsedMs: Double, durationMs: Double, playing: Boolean) {
        val prevIndex = this.activeIndex
        this.activeIndex = activeIndex
        this.isPlaying = playing
        pendingPlayback = PlaybackSnapshot(activeIndex, elapsedMs, durationMs, playing)
        if (!isReady || closed) return

        pushPlaybackToWebView(activeIndex, elapsedMs, durationMs, playing)

        if (activeIndex != null) {
            if (!isUserDetached && playing && (activeIndex != prevIndex || activeIndex != lastAutoScrolledIndex)) {
                lastAutoScrolledIndex = activeIndex
                scrollToSentence(activeIndex, animated = true, align = "third", markAuto = true)
            } else if (isUserDetached) {
                refreshDetachDirection()
            }
        }
    }

    private fun pushPlaybackToWebView(index: Int?, elapsedMs: Double, durationMs: Double, playing: Boolean) {
        if (index != null) {
            val opts = JSONObject()
                .put("durationMs", max(800.0, durationMs))
                .put("elapsedMs", max(0.0, elapsedMs))
                .put("playing", playing)
            call("yy.setActive($index, $opts)")
        } else {
            call("yy.setActive(null)")
        }
    }

    fun scrollToSentence(index: Int, animated: Boolean = true, align: String = "third", markAuto: Boolean = false) {
        if (!isReady || closed) return
        if (markAuto) {
            suppressDetachUntilMs = System.currentTimeMillis() + 750L
        }
        call("yy.scrollToSentence($index, $animated, {align: ${JSONObject.quote(align)}})")
    }

    fun returnToVoice() {
        isUserDetached = false
        val idx = activeIndex ?: return
        lastAutoScrolledIndex = idx
        scrollToSentence(idx, animated = true, align = "third", markAuto = true)
    }

    private fun userInteractedWithScroll() {
        if (!isPlaying || activeIndex == null) return
        if (System.currentTimeMillis() > suppressDetachUntilMs) {
            refreshDetachDirection()
        }
    }

    private fun refreshDetachDirection() {
        val idx = activeIndex
        val total = document?.lines?.size ?: 0
        if (idx == null || total <= 0) {
            isUserDetached = false
            return
        }
        val delta = visibleSentence - idx
        if (abs(delta) >= 12) {
            isUserDetached = true
            detachDirection = if (delta > 0) MediaDetachDirection.Above else MediaDetachDirection.Below
        } else if (abs(delta) <= 4) {
            isUserDetached = false
        }
    }

    // MARK: - Marks, Selection & Vocabulary

    fun syncMarks(list: List<MediaReaderMark>) {
        mediaMarks = list
        openMark?.let { om ->
            val updated = list.firstOrNull { it.id == om.mark.id }
            openMark = if (updated != null) om.copy(mark = updated) else null
        }
        syncMarksToWebView()
    }

    private fun syncMarksToWebView() {
        if (!isReady || closed) return
        val arr = JSONArray()
        for (m in mediaMarks) {
            arr.put(
                JSONObject()
                    .put("id", m.id)
                    .put("start", JSONObject().put("s", m.start.sentence.toInt()).put("o", m.start.offset.toInt()))
                    .put("end", JSONObject().put("s", m.end.sentence.toInt()).put("o", m.end.offset.toInt()))
                    .put("style", m.style.css),
            )
        }
        call("yy.setMarks($arr)")
    }

    fun syncVocab() {
        if (!isReady || closed) return
        scope.launch {
            val words = withContext(Dispatchers.IO) {
                runCatching { core.words().filter { !it.known }.map { it.word } }.getOrDefault(emptyList())
            }
            if (closed || !isReady) return@launch
            val arr = JSONArray()
            for (w in words) arr.put(w)
            call("yy.setLookup(true, true, true)")
            call("yy.setVocab($arr)")
        }
    }

    fun clearSelection() {
        selection = null
        webView.hasTextSelection = false
        if (isReady && !closed) call("yy.clearSelection()")
    }

    fun dismissCards() {
        selection = null
        openMark = null
        lookup = null
        sentenceTranslation = null
        webView.hasTextSelection = false
        webView.isDraggingMark = false
        if (isReady && !closed) {
            call("yy.clearSelection()")
            call("yy.setActiveMark(null)")
            call("yy.setLooking(null, null)")
        }
    }

    fun highlightSelection(style: MarkStyle = lastStyle, note: String? = null): MediaReaderMark? {
        val sel = selection ?: return null
        lastStyle = style
        if (Prefs.isReady) Prefs.set(STYLE_KEY, style.name)
        val created = onSaveMark?.invoke(sel, style, note)
        clearSelection()
        return created
    }

    fun updateOpenMarkStyle(style: MarkStyle) {
        val om = openMark ?: return
        lastStyle = style
        if (Prefs.isReady) Prefs.set(STYLE_KEY, style.name)
        onUpdateMarkStyle?.invoke(om.mark, style)
    }

    fun deleteOpenMark() {
        val om = openMark ?: return
        onDeleteMark?.invoke(om.mark)
        openMark = null
        if (isReady && !closed) call("yy.setActiveMark(null)")
    }

    fun copyText(text: String) {
        if (text.isEmpty()) return
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        cm.setPrimaryClip(ClipData.newPlainText("yuyue", text))
    }

    fun lookUpWord(
        raw: String,
        contextSentence: String,
        start: TextPoint = TextPoint(max(0, activeIndex ?: 0), 0),
        end: TextPoint = start,
    ) {
        val cleaned = raw.trim()
        if (cleaned.isEmpty()) return
        selection = null
        openMark = null
        sentenceTranslation = null
        scope.launch {
            val (ecdict, mdict, saved) = withContext(Dispatchers.IO) {
                val d = Dictionary.define(context, cleaned)
                val md = runCatching { core.lookUp(cleaned) }.getOrNull()
                val hw = md?.headword ?: d?.headword ?: cleaned
                val kept = runCatching {
                    core.words().any { it.word.equals(hw, ignoreCase = true) && !it.known }
                }.getOrDefault(false)
                Triple(d, md, kept)
            }
            val headword = mdict?.headword ?: ecdict?.headword ?: cleaned
            val initial = MediaWordLookup(
                word = cleaned,
                headword = headword,
                section = document?.section ?: 0u,
                start = start,
                end = end,
                context = contextSentence,
                definition = ecdict,
                mdictSummary = mdict?.summary,
                dictionaryName = mdict?.dictionary,
                gloss = null,
                kept = saved,
            )
            lookup = initial
            if (ecdict == null && mdict == null) {
                val (translated, _) = translateSingleText(cleaned)
                if (lookup?.word == cleaned && !translated.isNullOrBlank()) {
                    lookup = lookup?.copy(gloss = translated)
                }
            }
        }
    }

    fun toggleLookupVocab() {
        val current = lookup ?: return
        val nextKept = !current.kept
        val targetBook = vocabBookId.ifBlank { document?.docKey ?: "media" }
        scope.launch {
            withContext(Dispatchers.IO) {
                if (nextKept) {
                    val meaning = current.mdictSummary?.takeIf { it.isNotBlank() }
                        ?: current.definition?.line?.takeIf { it.isNotBlank() }
                        ?: current.gloss.orEmpty()
                    runCatching {
                        core.addWord(
                            current.headword,
                            current.definition?.phonetic,
                            meaning,
                            targetBook,
                            current.section,
                            max(0, current.start.s).toUInt(),
                            current.context.take(180),
                        )
                    }
                } else {
                    runCatching { core.deleteWord(current.headword) }
                }
            }
            lookup = lookup?.copy(kept = nextKept)
            syncVocab()
            onVocabChanged?.invoke()
            onToast?.invoke(
                if (nextKept) t("已将「%@」加入生词本", current.headword)
                else t("已从生词本移除「%@」", current.headword),
            )
        }
    }

    fun closeLookup() {
        lookup = null
        if (isReady && !closed) call("yy.setLooking(null, null)")
    }

    // MARK: - Search (`yy.setHits`)

    fun setSearchQuery(query: String) {
        searchQuery = query
        recomputeSearchHits()
    }

    fun closeSearch() {
        searchShown = false
        searchQuery = ""
        searchHits = emptyList()
        activeHitIndex = null
        if (isReady && !closed) call("yy.setHits(null, null)")
    }

    private fun recomputeSearchHits() {
        val q = searchQuery.trim()
        val lines = document?.lines.orEmpty()
        if (q.isEmpty() || lines.isEmpty()) {
            searchHits = emptyList()
            activeHitIndex = null
            if (isReady && !closed) call("yy.setHits(null, null)")
            return
        }
        val hits = MediaReaderHTMLBuilder.findSearchHits(lines, q)
        searchHits = hits
        if (hits.isEmpty()) {
            activeHitIndex = null
            if (isReady && !closed) call("yy.setHits(${JSONObject.quote(q)}, null)")
        } else {
            selectSearchHit(0, seekAudio = false)
        }
    }

    fun selectSearchHit(index: Int, seekAudio: Boolean = true) {
        if (index !in searchHits.indices) return
        activeHitIndex = index
        val hit = searchHits[index]
        if (isReady && !closed) {
            val q = searchQuery.trim()
            val cur = JSONObject().put("s", hit.lineIndex).put("nth", hit.nth)
            call("yy.setHits(${JSONObject.quote(q)}, $cur)")
            scrollToSentence(hit.lineIndex, animated = true, align = "third", markAuto = true)
        }
        if (seekAudio) {
            isUserDetached = false
            onSeekSentence?.invoke(hit.lineIndex)
        }
    }

    fun stepSearchHit(forward: Boolean) {
        if (searchHits.isEmpty()) return
        val cur = activeHitIndex ?: if (forward) -1 else searchHits.size
        val next = (cur + (if (forward) 1 else -1) + searchHits.size) % searchHits.size
        selectSearchHit(next, seekAudio = true)
    }

    // MARK: - Bilingual Paragraph & Sentence Translation (`yy.paragraphs()` -> `yy.setTranslations`)

    fun toggleBilingual() {
        setTranslateMode(if (translateMode == TranslateMode.OFF) TranslateMode.BILINGUAL else TranslateMode.OFF)
    }

    fun setTranslateMode(mode: TranslateMode) {
        translateJob?.cancel()
        translateJob = null
        translateError = null
        translateMode = mode

        if (!isReady || closed) return
        if (mode == TranslateMode.OFF) {
            isTranslating = false
            translateProgress = null
            call("yy.setTranslations(null)")
            return
        }

        val only = mode == TranslateMode.ONLY
        val cacheKey = "${loadedDocKey.orEmpty()}|$translateTargetLang|${TranslatePrefs.bilingualEngine}"
        cachedTranslations[cacheKey]?.let { cached ->
            if (cached.length() > 0) {
                isTranslating = false
                translateProgress = null
                call("yy.setTranslations($cached, $only)")
                return
            }
        }

        isTranslating = true
        translateProgress = 0 to 0
        translateJob = scope.launch {
            try {
                val raw = ask("yy.paragraphs()") as? JSONArray
                if (raw == null || raw.length() == 0) {
                    isTranslating = false
                    translateProgress = null
                    return@launch
                }
                val paras = buildList<Pair<Int, String>>(raw.length()) {
                    for (i in 0 until raw.length()) {
                        val o = raw.optJSONObject(i) ?: continue
                        val last = o.optInt("last", -1)
                        val txt = o.optString("text", "").trim()
                        if (last >= 0 && txt.isNotEmpty()) add(last to txt)
                    }
                }
                if (paras.isEmpty()) {
                    isTranslating = false
                    translateProgress = null
                    return@launch
                }

                val texts = paras.map { it.second }
                val sample = texts.take(3).joinToString(" ")
                val targetLang = resolveTargetLangCode(sample)
                translateProgress = 0 to texts.size

                val (translated, _) = translateBatchWithEngine(texts, targetLang) { partial ->
                    val done = partial.count { !it.isNullOrEmpty() }
                    translateProgress = done to texts.size
                    val payload = makeTranslationPayload(paras, partial, targetLang)
                    if (payload.length() > 0 && isReady && !closed) {
                        call("yy.setTranslations($payload, ${translateMode == TranslateMode.ONLY})")
                    }
                }
                val finalPayload = makeTranslationPayload(paras, translated, targetLang)
                isTranslating = false
                translateProgress = null
                if (finalPayload.length() > 0) {
                    cachedTranslations[cacheKey] = finalPayload
                    if (isReady && !closed) {
                        call("yy.setTranslations($finalPayload, ${translateMode == TranslateMode.ONLY})")
                    }
                } else {
                    val err = t("翻译暂未返回结果，可在「设置 › 工具」查看或切换翻译引擎")
                    translateError = err
                    onToast?.invoke(err)
                    translateMode = TranslateMode.OFF
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                isTranslating = false
                translateProgress = null
                translateMode = TranslateMode.OFF
            }
        }
    }

    fun translateSelectionOrSentence(text: String, lineIndex: Int) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        selection = null
        val pending = MediaSentenceTranslation(
            section = document?.section ?: 0u,
            sentence = lineIndex,
            text = trimmed,
        )
        sentenceTranslation = pending
        scope.launch {
            val (out, engine) = translateSingleText(trimmed)
            if (sentenceTranslation?.text != trimmed || sentenceTranslation?.sentence != lineIndex) return@launch
            sentenceTranslation = if (!out.isNullOrBlank()) {
                pending.copy(translated = out, engineName = engine)
            } else {
                pending.copy(failed = t("暂未获取到译文，请检查网络连接或翻译设置"))
            }
        }
    }

    private suspend fun translateSingleText(text: String): Pair<String?, String?> {
        val targetLang = resolveTargetLangCode(text)
        val (batch, engine) = translateBatchWithEngine(listOf(text), targetLang, onPartial = null)
        return batch.firstOrNull() to engine
    }

    private fun resolveTargetLangCode(sample: String): String {
        val raw = translateTargetLang.trim()
        if (raw == "zh-baihua") return "zh-Hans"
        if (raw.isNotEmpty() && raw != "auto") return raw
        return if (looksMostlyChinese(sample)) "en" else "zh-Hans"
    }

    private suspend fun translateBatchWithEngine(
        texts: List<String>,
        targetLang: String,
        onPartial: ((List<String?>) -> Unit)?,
    ): Pair<List<String?>, String?> {
        val preferred = TranslatePrefs.bilingualEngine
        val isBaihua = translateTargetLang == "zh-baihua"
        val cfg = CompanionConfig.current

        suspend fun runAi(): Pair<List<String?>, String?>? {
            if (cfg == null || !cfg.isReady) return null
            val out = MutableList<String?>(texts.size) { null }
            val promptSpec = when {
                isBaihua -> "自然晓畅的现代简体白话文"
                targetLang == "en" -> "natural concise English"
                else -> "自然流畅的简体中文"
            }
            for ((i, txt) in texts.withIndex()) {
                val reply = runCatching {
                    app.yuyue.companion.Companion.answer(
                        config = cfg,
                        system = "You are a literary translator. Translate the user's text directly into $promptSpec. Output only the translation.",
                        prompt = txt,
                        maxTokens = 512,
                        fast = true,
                        source = CompanionUsage.Source.Other,
                    )
                }.getOrNull()?.trim()
                if (!reply.isNullOrEmpty()) {
                    out[i] = reply
                    onPartial?.invoke(out.toList())
                }
            }
            return if (out.any { it != null }) out to t("书伴 AI") else null
        }

        if (isBaihua || preferred == "companion_ai") {
            runAi()?.let { return it }
        }

        val configured = enabledTranslateProviders(core)
        val queue = ArrayList<TranslateProviderConfig>()
        configured.firstOrNull { it.id == preferred }?.let(queue::add)
        for (p in configured) {
            if (queue.none { it.id == p.id }) queue.add(p)
        }
        for (fallback in builtinFreeFallbackProviders()) {
            if (queue.none { it.kind == fallback.kind }) queue.add(fallback)
        }

        for (provider in queue) {
            val (res, _) = TranslateHttpClient.translateBatch(
                provider = provider,
                texts = texts,
                targetLang = targetLang,
                onBatch = onPartial,
            )
            if (res.any { !it.isNullOrEmpty() }) {
                return res to provider.name
            }
        }

        runAi()?.let { return it }
        return List<String?>(texts.size) { null } to null
    }

    private fun builtinFreeFallbackProviders(): List<TranslateProviderConfig> = listOf(
        TranslateProviderConfig(
            id = "builtin-edge-free",
            name = t("微软翻译"),
            kind = TranslateProviderKind.MICROSOFT_EDGE,
            enabled = true,
            endpoint = "",
            httpMethod = "",
            headersJson = "",
            bodyTemplate = "",
            resultJsonPath = "",
        ),
        TranslateProviderConfig(
            id = "builtin-google-free",
            name = t("Google 翻译"),
            kind = TranslateProviderKind.GOOGLE_FREE,
            enabled = true,
            endpoint = "",
            httpMethod = "",
            headersJson = "",
            bodyTemplate = "",
            resultJsonPath = "",
        ),
    )

    private fun makeTranslationPayload(
        paras: List<Pair<Int, String>>,
        translated: List<String?>,
        lang: String,
    ): JSONArray {
        val arr = JSONArray()
        for ((i, p) in paras.withIndex()) {
            val tr = translated.getOrNull(i)
            if (!tr.isNullOrEmpty()) {
                arr.put(JSONObject().put("last", p.first).put("text", tr).put("lang", lang))
            }
        }
        return arr
    }

    private fun looksMostlyChinese(text: String): Boolean {
        var cjk = 0
        var letters = 0
        for (ch in text) {
            if (ch.code in 0x4E00..0x9FFF) cjk++
            else if (ch.isLetter()) letters++
        }
        return cjk >= max(2, letters)
    }

    // MARK: - Bridge Receiving (`ReaderMessage`)

    private fun receive(m: ReaderMessage) {
        if (closed) return
        when (m.type) {
            "ready" -> {
                isReady = true
                syncAppearance()
                syncVocab()
                syncMarksToWebView()
                if (searchQuery.isNotEmpty()) recomputeSearchHits()
                pendingPlayback?.let { p ->
                    pushPlaybackToWebView(p.index, p.elapsedMs, p.durationMs, p.playing)
                    val idx = p.index
                    if (idx != null && idx > 0) {
                        scrollToSentence(idx, animated = false, align = "third", markAuto = true)
                    }
                }
                if (translateMode != TranslateMode.OFF) {
                    setTranslateMode(translateMode)
                }
            }

            "scroll" -> {
                m.sentence?.let { visibleSentence = it }
                m.progress?.let { scrollProgress = it.coerceIn(0.0, 1.0) }
                if (System.currentTimeMillis() > suppressDetachUntilMs && isPlaying && activeIndex != null) {
                    refreshDetachDirection()
                }
            }

            "selection" -> {
                val start = m.start
                val end = m.end
                val text = m.text?.trim()
                if (start != null && end != null && !text.isNullOrEmpty()) {
                    webView.hasTextSelection = true
                    openMark = null
                    lookup = null
                    sentenceTranslation = null
                    selection = TextSelection(
                        section = (document?.section ?: 0u).toInt(),
                        start = start,
                        end = end,
                        text = text,
                        rect = m.rect,
                    )
                } else {
                    webView.hasTextSelection = false
                    selection = null
                }
            }

            "tap" -> {
                selection = null
                webView.hasTextSelection = false
                sentenceTranslation = null
                val markId = m.mark
                if (markId != null) {
                    val hit = mediaMarks.firstOrNull { it.id == markId }
                    if (hit != null) {
                        lookup = null
                        val x = m.x ?: 200.0
                        val y = m.y ?: 200.0
                        openMark = MediaReaderOpenMark(hit, x, y, null)
                        call("yy.setActiveMark(${JSONObject.quote(markId)})")
                        scope.launch {
                            val raw = ask("yy.markRect(${JSONObject.quote(markId)})") as? JSONObject
                            if (raw != null && openMark?.mark?.id == markId) {
                                val r = TextRect(
                                    raw.optDouble("x"),
                                    raw.optDouble("y"),
                                    raw.optDouble("width"),
                                    raw.optDouble("height"),
                                )
                                if (r.width > 0 && r.height > 0) {
                                    openMark = openMark?.copy(rect = r)
                                }
                            }
                        }
                        return
                    }
                }
                if (openMark != null) {
                    openMark = null
                    call("yy.setActiveMark(null)")
                    return
                }
                val wordObj = m.word
                if (wordObj != null) {
                    val wordText = wordObj.optString("text", "").trim()
                    if (wordText.isNotEmpty()) {
                        val ctx = wordObj.optString("sentence", "").ifBlank { wordText }
                        val st = wordObj.optJSONObject("start")?.let(TextPoint::fromJson)
                            ?: TextPoint(max(0, activeIndex ?: 0), 0)
                        val en = wordObj.optJSONObject("end")?.let(TextPoint::fromJson) ?: st
                        lookUpWord(wordText, ctx, st, en)
                        return
                    }
                }
                if (lookup != null) {
                    closeLookup()
                    return
                }
                val s = m.sentence
                val lines = document?.lines
                if (s != null && lines != null && s in lines.indices) {
                    isUserDetached = false
                    lastAutoScrolledIndex = s
                    onSeekSentence?.invoke(s)
                }
            }

            "doubleTap" -> {
                val s = m.sentence
                val lines = document?.lines
                if (s != null && lines != null && s in lines.indices) {
                    translateSelectionOrSentence(lines[s].text, s)
                }
            }

            "markDrag" -> {
                val dragging = m.dragging ?: false
                markDragging = dragging
                webView.isDraggingMark = dragging
            }

            "markRange" -> {
                val id = m.id ?: return
                val start = m.start ?: return
                val end = m.end ?: return
                val text = m.text?.trim()?.takeIf { it.isNotEmpty() } ?: return
                val existing = mediaMarks.firstOrNull { it.id == id } ?: return
                val newStart = CoreTextPoint(max(0, start.s).toUInt(), max(0, start.o).toUInt())
                val newEnd = CoreTextPoint(max(0, end.s).toUInt(), max(0, end.o).toUInt())
                onUpdateMarkRange?.invoke(existing, newStart, newEnd, text)
                val r = m.rect
                if (r != null && r.width > 0 && r.height > 0 && openMark?.mark?.id == id) {
                    openMark = openMark?.copy(x = r.x + r.width / 2.0, y = r.y, rect = r)
                }
            }
        }
    }

    // MARK: - JS Bridge Helpers & Lifecycle

    fun call(expression: String) {
        if (closed) return
        webView.evaluateJavascript("if (window.yy) { $expression; }", null)
    }

    suspend fun ask(expression: String): Any? = suspendCancellableCoroutine { cont ->
        if (closed) {
            cont.resume(null)
            return@suspendCancellableCoroutine
        }
        webView.evaluateJavascript("(function(){ return window.yy ? ($expression) : null; })()") { raw ->
            if (!cont.isActive) return@evaluateJavascript
            val value = runCatching { JSONTokener(raw ?: "null").nextValue() }.getOrNull()
            cont.resume(if (value == JSONObject.NULL) null else value)
        }
    }

    fun destroy() {
        if (closed) return
        closed = true
        translateJob?.cancel()
        scope.cancel()
        mainHandler.removeCallbacksAndMessages(null)
        onSeekSentence = null
        onSaveMark = null
        onThoughtSelection = null
        onUpdateMarkStyle = null
        onUpdateMarkNote = null
        onUpdateMarkRange = null
        onDeleteMark = null
        onOpenCompanion = null
        onVocabChanged = null
        onToast = null
        webView.scrolled = null
        runCatching { webView.stopLoading() }
        runCatching { webView.removeJavascriptInterface("yyNative") }
        runCatching { webView.webViewClient = WebViewClient() }
        (webView.parent as? android.view.ViewGroup)?.removeView(webView)
        runCatching { webView.destroy() }
    }

    private inner class Bridge {
        @JavascriptInterface
        fun postMessage(body: String) = dispatch(body, null)

        @JavascriptInterface
        fun postMessageFrom(body: String, href: String) = dispatch(body, href)

        private fun dispatch(body: String, href: String?) {
            val json = runCatching { JSONObject(body) }.getOrNull() ?: return
            webView.post {
                if (!SectionPage.shouldAcceptMessage(href, webView.url, loadGeneration, closed)) {
                    return@post
                }
                receive(ReaderMessage(json))
            }
        }
    }

    private inner class Client : WebViewClient() {
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url
            if (url.host != SectionPage.HOST) {
                return WebResourceResponse("text/plain", "utf-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(ByteArray(0)))
            }
            val path = url.encodedPath ?: return notFound()
            if (path.startsWith("/app/")) {
                val name = path.removePrefix("/app/")
                if (name.contains("..")) return notFound()
                return runCatching {
                    val bytes = SectionPage.loadAppAsset(view.context, name)
                    val mime = if (name.endsWith(".css")) "text/css" else "text/javascript"
                    WebResourceResponse(mime, "utf-8", ByteArrayInputStream(bytes)).apply {
                        responseHeaders = mapOf("Cache-Control" to "private, max-age=3600")
                    }
                }.getOrElse { notFound() }
            }
            if (path.startsWith("/media/")) {
                return WebResourceResponse(
                    "text/html",
                    "utf-8",
                    ByteArrayInputStream(cachedHtml.toByteArray(Charsets.UTF_8)),
                ).apply {
                    responseHeaders = mapOf("Cache-Control" to "no-store")
                }
            }
            if (path.startsWith("/fonts/") || path.startsWith("/papers/")) {
                val geom = PageGeometry(Paging.NATIVE, sideMarginDp, topInset, bottomInset, 1u.toUByte(), EInk.on)
                val served = runCatching { core.serve(path, geom) }.getOrElse { Served.NotFound }
                return when (served) {
                    is Served.File -> {
                        val f = File(served.path)
                        if (f.isFile) {
                            WebResourceResponse(served.mime.substringBefore(';'), null, FileInputStream(f)).apply {
                                responseHeaders = mapOf("Cache-Control" to "private, max-age=3600")
                            }
                        } else notFound()
                    }
                    is Served.Bytes -> WebResourceResponse(served.mime.substringBefore(';'), null, ByteArrayInputStream(served.data)).apply {
                        responseHeaders = mapOf("Cache-Control" to "private, max-age=3600")
                    }
                    else -> notFound()
                }
            }
            return notFound()
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
            if (request.isForMainFrame) true else request.url.host != SectionPage.HOST

        private fun notFound() = WebResourceResponse(
            "text/plain",
            "utf-8",
            404,
            "Not Found",
            mapOf("Cache-Control" to "no-store"),
            ByteArrayInputStream(ByteArray(0)),
        )
    }

    companion object {
        private const val STYLE_KEY = "reader.markStyle"
    }
}
