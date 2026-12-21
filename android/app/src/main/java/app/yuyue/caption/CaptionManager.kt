package app.yuyue.caption

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import app.yuyue.design.Prefs
import app.yuyue.library.Library
import app.yuyue.t
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.BookCollection
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.CaptionDoubleClickAction
import uniffi.yuyue_core.CaptionFrame
import uniffi.yuyue_core.CaptionSettings
import uniffi.yuyue_core.CaptionStyleId
import uniffi.yuyue_core.CaptionSubMode
import uniffi.yuyue_core.CaptionTokenSpan
import uniffi.yuyue_core.CaptionTriggerMode
import uniffi.yuyue_core.CaptionWeightMode
import uniffi.yuyue_core.ReadingStatus
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.captionClampFrame
import uniffi.yuyue_core.captionDefaultSettings
import uniffi.yuyue_core.captionSpeakerColorHex
import uniffi.yuyue_core.captionTokenTimings
import java.text.BreakIterator

enum class CaptionSourceKind { BOOK, AUDIOBOOK, PODCAST, PDF }

enum class CaptionPresentationMode(val key: String) {
    CARD("card"),
    ISLAND("island"),
}

enum class CaptionIslandShape(val key: String) {
    NOTCH("notch"),
    FLOATING("floating"),
}

enum class CaptionIslandCompactMode(val key: String) {
    LYRICS("lyrics"),
    MINIMAL("minimal"),
}

data class CaptionBookCollection(
    val id: String,
    val name: String,
    val count: Int,
)

sealed interface CaptionBookFilter {
    data object All : CaptionBookFilter
    data object Reading : CaptionBookFilter
    data object Audiobook : CaptionBookFilter
    data class Collection(val id: String) : CaptionBookFilter
}

data class CaptionBookItem(
    val id: String,
    val title: String,
    val author: String,
    val coverPath: String?,
    val format: BookFormat,
    val status: ReadingStatus,
    val progress: Double,
    val page: UInt,
    val openedAt: Long?,
    val addedAt: Long,
    val collections: List<String>,
) {
    fun metaLabel(): String {
        val pct = (progress.coerceIn(0.0, 1.0) * 100.0).toInt()
        val statusText = when (format) {
            BookFormat.AUDIO -> if (pct > 0) "${t("有声书")} · $pct%" else t("有声书")
            BookFormat.PDF -> when {
                page > 0u -> "PDF · ${t("第 %lld 页", page.toLong())}"
                pct > 0 -> "PDF · $pct%"
                else -> "PDF"
            }
            else -> when {
                status == ReadingStatus.FINISHED -> t("已读完")
                pct > 0 -> "${t("已读")} $pct%"
                else -> t("未读")
            }
        }
        return if (author.isBlank()) statusText else "$author · $statusText"
    }
}

enum class CaptionBackdropPreset(val key: String, val label: String) {
    FROST("frost", "冰雾"),
    OBSIDIAN("obsidian", "墨玻"),
    PAPER("paper", "素笺"),
    PINE("pine", "松烟"),
    INDIGO("indigo", "暮靛"),
    CUSTOM("custom", "自选"),
    ;

    fun isDarkSurface(systemDark: Boolean, customHex: String? = null, textTheme: String? = null): Boolean {
        when (textTheme?.trim()?.lowercase()) {
            "light" -> return true
            "dark" -> return false
        }
        return when (this) {
            FROST -> systemDark
            PAPER -> false
            CUSTOM -> CaptionManager.isDarkHexColor(customHex ?: CaptionManager.customBgColorHex)
            OBSIDIAN, PINE, INDIGO -> true
        }
    }

    companion object {
        fun parse(raw: String?): CaptionBackdropPreset =
            entries.firstOrNull { it.key.equals(raw?.trim(), ignoreCase = true) } ?: FROST
    }
}

data class CaptionLiveLine(
    val source: CaptionSourceKind = CaptionSourceKind.BOOK,
    val bookId: String? = null,
    val bookTitle: String = "",
    val author: String = "",
    val coverPath: String? = null,
    val chapterTitle: String = "",
    val text: String = "",
    val prevText: String = "",
    val nextText: String = "",
    val translation: String = "",
    val speaker: String = "",
    val speakerSide: String = "left",
    val timeLabel: String = "",
    val seqLabel: String = "",
    val lineIndex: Int = 0,
    val totalLines: Int = 0,
    val remainingSeconds: Int? = null,
    val isUnpairedAudiobook: Boolean = false,
    val chapterWeights: List<Double> = emptyList(),
    val chapterProgress: Double = 0.0,
)

data class CaptionStyleInfo(
    val id: CaptionStyleId,
    val jsKey: String,
    val name: String,
    val tag: String,
    val signatureColor: Long = 0xFF3D566E,
    val isVertical: Boolean = false,
    val defaultFontId: String = "system",
    val defaultFontSize: UShort = 24u,
    val defaultTracking: Short = 2,
)

data class CaptionPreset(
    val id: String,
    val name: String,
    val subtitle: String,
    val apply: (CaptionSettings) -> CaptionSettings,
)

object CaptionManager {
    private const val KEY_X_RATIO = "caption.local.xRatio"
    private const val KEY_Y_RATIO = "caption.local.yRatio"
    private const val KEY_LOCKED = "caption.local.locked"
    private const val KEY_SHOW_COVER = "caption.local.showCover"
    private const val KEY_BACKDROP = "caption.local.backdrop"
    private const val KEY_BACKDROP_OPACITY = "caption.local.backdropOpacity"

    /** The speeds every player offers (same list as Apple's `YYPlaybackRate.presets`). */
    val ratePresets: List<Double> = listOf(0.8, 1.0, 1.2, 1.5, 1.8, 2.0, 2.5, 3.0)

    /** "1×", "1.2×". */
    fun rateLabel(rate: Double): String {
        val r = Math.round(rate * 100) / 100.0
        return (if (r == Math.rint(r)) r.toInt().toString() else r.toString().trimEnd('0').trimEnd('.')) + "×"
    }

    fun rateMatches(a: Double, b: Double): Boolean = kotlin.math.abs(a - b) < 0.04

    val allStyles: List<CaptionStyleInfo> = listOf(
        CaptionStyleInfo(CaptionStyleId.CLASSIC, "classic", "歌行", "渐层扫色", 0xFF31C27C, defaultFontId = "system", defaultFontSize = 26u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.GLOW, "glow", "浮光", "流体辉光", 0xFFF3C969, defaultFontId = "system", defaultFontSize = 26u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.DEPTH, "depth", "景深", "景深三行", 0xFF94A3B8, defaultFontId = "system", defaultFontSize = 24u, defaultTracking = 1),
        CaptionStyleInfo(CaptionStyleId.STAGGER, "stagger", "对行", "左右双行", 0xFF7DD3FC, defaultFontId = "system", defaultFontSize = 22u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.QUOTE, "quote", "留白", "书页引语", 0xFF5B7E9E, defaultFontId = "kai", defaultFontSize = 22u, defaultTracking = 3),
        CaptionStyleInfo(CaptionStyleId.CINEMA, "cinema", "胶片", "35mm 电影", 0xFFFB923C, defaultFontId = "serif", defaultFontSize = 23u, defaultTracking = 5),
        CaptionStyleInfo(CaptionStyleId.TYPEWRITER, "typewriter", "打字机", "复古光标", 0xFF5B7E9E, defaultFontId = "serif", defaultFontSize = 21u, defaultTracking = 3),
        CaptionStyleInfo(CaptionStyleId.MARKER, "marker", "荧光", "书页荧光笔", 0xFFF3C969, defaultFontId = "system", defaultFontSize = 23u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.WAVE, "wave", "声潮", "声波基线", 0xFF7DD3FC, defaultFontId = "system", defaultFontSize = 22u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.SWISS, "swiss", "焦段", "粗细对比", 0xFF5B7E9E, defaultFontId = "system", defaultFontSize = 24u, defaultTracking = 1),
        CaptionStyleInfo(CaptionStyleId.MATRIX, "matrix", "点阵", "像素点阵", 0xFF4ADE80, defaultFontId = "system", defaultFontSize = 21u, defaultTracking = 4),
        CaptionStyleInfo(CaptionStyleId.MIST, "mist", "雾现", "日系破雾", 0xFF94A3B8, defaultFontId = "serif", defaultFontSize = 24u, defaultTracking = 5),
        CaptionStyleInfo(CaptionStyleId.VERSE, "verse", "诗行", "宽距诗笺", 0xFFF3C969, defaultFontId = "serif", defaultFontSize = 21u, defaultTracking = 14),
        CaptionStyleInfo(CaptionStyleId.INK, "ink", "墨光", "书卷柔光", 0xFFF3C969, defaultFontId = "serif", defaultFontSize = 24u, defaultTracking = 4),
        CaptionStyleInfo(CaptionStyleId.PRISM, "prism", "双语镜", "轻点显译", 0xFF5B7E9E, defaultFontId = "system", defaultFontSize = 22u, defaultTracking = 2),
        CaptionStyleInfo(CaptionStyleId.STAGE, "stage", "声剧", "角色声纹", 0xFF7DD3FC, defaultFontId = "system", defaultFontSize = 24u, defaultTracking = 1),
        CaptionStyleInfo(CaptionStyleId.MARGIN, "margin", "竖笺", "侧边竖排", 0xFF5B7E9E, isVertical = true, defaultFontId = "serif", defaultFontSize = 20u, defaultTracking = 6),
    )

    val presets: List<CaptionPreset> = listOf(
        CaptionPreset("quiet-desk", "案头静听", "留白引语 · 楷体单行") { s ->
            s.copy(
                style = CaptionStyleId.QUOTE,
                fontId = "kai",
                fontSize = 24u,
                tracking = 3,
                rows = 1u,
                subMode = CaptionSubMode.AUTO,
                accentHex = "",
                styleParamsJson = mergePreservedBackdropJson(s.styleParamsJson, """{"mistReveal":true,"eyebrow":true}"""),
            )
        },
        CaptionPreset("bilingual-ear", "外语磨耳", "双语镜 · 译文柔焦") { s ->
            s.copy(
                style = CaptionStyleId.PRISM,
                fontId = "system",
                fontSize = 24u,
                tracking = 2,
                rows = 2u,
                subMode = CaptionSubMode.TRANSLATION,
                accentHex = "",
                styleParamsJson = mergePreservedBackdropJson(s.styleParamsJson, """{"blurPeek":true,"slantSub":true,"langBadge":true}"""),
            )
        },
        CaptionPreset("night-drama", "深夜声剧", "声剧 · 角色头像") { s ->
            s.copy(
                style = CaptionStyleId.STAGE,
                fontId = "system",
                fontSize = 24u,
                tracking = 1,
                rows = 2u,
                subMode = CaptionSubMode.AUTO,
                accentHex = "",
                styleParamsJson = mergePreservedBackdropJson(s.styleParamsJson, """{"waveform":true,"shimmer":true}"""),
            )
        },
        CaptionPreset("vertical-margin", "屏边竖笺", "竖笺 · 宋体竖排") { s ->
            s.copy(
                style = CaptionStyleId.MARGIN,
                fontId = "serif",
                fontSize = 21u,
                tracking = 6,
                rows = 2u,
                subMode = CaptionSubMode.META,
                accentHex = "",
                styleParamsJson = mergePreservedBackdropJson(s.styleParamsJson, """{"dockSide":"right","metaTag":true,"progressThread":true}"""),
            )
        },
    )

    private fun fallbackDefaults(): CaptionSettings = CaptionSettings(
        enabled = false,
        style = CaptionStyleId.CLASSIC,
        fontId = "system",
        fontSize = 26u,
        weightMode = CaptionWeightMode.AUTO,
        tracking = 2,
        widthPx = 660u,
        rows = 2u,
        subMode = CaptionSubMode.AUTO,
        unreadOpacity = 55u,
        accentHex = "",
        autoContrast = true,
        triggerMode = CaptionTriggerMode.WHEN_READER_BACKGROUND,
        hideOnPause = true,
        allSpaces = true,
        cursorDodge = true,
        doubleClick = CaptionDoubleClickAction.JUMP_TO_BOOK,
        sourceBook = true,
        sourceAudiobook = true,
        sourcePodcast = true,
        sourcePdf = true,
        styleParamsJson = "{}",
    )

    private var core: YuyueCore? = null
    private var libraryRef: Library? = null
    private var appContext: Context? = null

    var settings by mutableStateOf(runCatching { captionDefaultSettings() }.getOrElse { fallbackDefaults() })
        private set
    var isSessionActive by mutableStateOf(false)
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var overlayVisible by mutableStateOf(false)
        private set
    var manuallyShown by mutableStateOf(false)
        private set
    var appInBackground by mutableStateOf(false)
        private set
    var locked by mutableStateOf(false)
        private set
    var showCover by mutableStateOf(true)
        private set
    var backdrop by mutableStateOf(CaptionBackdropPreset.FROST)
        private set
    var backdropOpacity by mutableDoubleStateOf(0.72)
        private set
    var line by mutableStateOf(CaptionLiveLine())
        private set
    var catalogBooks by mutableStateOf<List<CaptionBookItem>>(emptyList())
        private set
    var catalogCollections by mutableStateOf<List<CaptionBookCollection>>(emptyList())
        private set
    var progress by mutableDoubleStateOf(0.0)
        private set
    var playbackRate by mutableDoubleStateOf(1.0)
        private set
    var revision by mutableIntStateOf(0)
        private set
    var catalogRevision by mutableIntStateOf(0)
        private set

    val activeBookId: String? get() = if (isSessionActive) line.bookId else null
    val hasPlayableBooks: Boolean get() = catalogBooks.isNotEmpty()
    val hasBookCoverContext: Boolean get() = isSessionActive
    val effectiveShowCover: Boolean get() = showCover && isSessionActive
    val canMarkHeard: Boolean get() = isSessionActive && onMarkHeard != null
    val shortJumpLabel: String
        get() = if (isSessionActive) t("原书") else t("书架")

    fun displayLine(): CaptionLiveLine {
        if (isSessionActive && line.text.isNotEmpty()) return line
        return emptyStandbyLine()
    }

    fun previewLine(style: CaptionStyleId): CaptionLiveLine {
        if (isSessionActive && line.text.isNotEmpty()) return line
        return sampleLine(style)
    }

    var xRatio: Double = 0.5
        private set
    var yRatio: Double = 0.78
        private set

    private var tokenSpans: List<CaptionTokenSpan> = emptyList()
    val currentTokenSpans: List<CaptionTokenSpan> get() = tokenSpans
    private var lastSpeaker: String = ""
    private var lastSide: String = "left"

    // Timing interpolation (~30ms ticks while playing & overlay visible; never idles)
    private const val PROGRESS_TICK_MS = 30L
    private var durationMs: Double = 4500.0
    private var baseElapsedMs: Double = 0.0
    private var anchorMs: Long = 0L
    private var progressTickRunning = false

    // Action hooks supplied by active playback engine
    var onTogglePlay: (() -> Unit)? = null
    var onPrevious: (() -> Unit)? = null
    var onNext: (() -> Unit)? = null
    var onMarkHeard: (() -> Unit)? = null
    var onJumpToSource: (() -> Unit)? = null
    var onChangeRate: ((Double) -> Unit)? = null
    var onSeekLine: ((Int) -> Unit)? = null
    var onPlayBook: ((String, Boolean) -> Boolean)? = null
    var onRequestBookPicker: (() -> Unit)? = null

    // Service listeners
    var onStateChanged: ((animateLine: Boolean) -> Unit)? = null
    var onCatalogChanged: (() -> Unit)? = null
    var onProgressChanged: ((Double) -> Unit)? = null
    var onLockChanged: ((Boolean) -> Unit)? = null

    fun attach(library: Library, context: Context? = null) {
        libraryRef = library
        core = library.core
        appContext = context?.applicationContext ?: runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
        xRatio = Prefs.float(KEY_X_RATIO, 0.5f).toDouble()
        yRatio = Prefs.float(KEY_Y_RATIO, 0.78f).toDouble()
        locked = Prefs.bool(KEY_LOCKED, false)
        showCover = Prefs.bool(KEY_SHOW_COVER, true)
        backdrop = CaptionBackdropPreset.parse(Prefs.string(KEY_BACKDROP, "frost"))
        backdropOpacity = Prefs.float(KEY_BACKDROP_OPACITY, 0.72f).toDouble().coerceIn(0.45, 0.96)
        reloadSettings()
        refreshCatalog()
    }

    fun syncCatalog(rawBooks: List<BookSummary>, rawCollections: List<BookCollection>) {
        val (books, cols) = buildCatalog(rawBooks, rawCollections, activeBookId)
        applyLoadedCatalog(books, cols)
    }

    fun refreshCatalog() {
        val (books, cols) = loadCatalogForCurrentCore()
        applyLoadedCatalog(books, cols)
    }

    internal fun loadCatalogForCurrentCore(): Pair<List<CaptionBookItem>, List<CaptionBookCollection>> =
        loadCatalog(core, activeBookId)

    internal fun applyLoadedCatalog(books: List<CaptionBookItem>, cols: List<CaptionBookCollection>) {
        if (books == catalogBooks && cols == catalogCollections) return
        val hadBooks = catalogBooks.isNotEmpty()
        catalogBooks = books
        catalogCollections = cols
        catalogRevision++
        onCatalogChanged?.invoke()
        if (hadBooks != books.isNotEmpty() && !isSessionActive) {
            onStateChanged?.invoke(false)
        }
    }

    internal fun buildCatalog(
        rawBooks: List<BookSummary>,
        rawCollections: List<BookCollection>,
        activeId: String? = null,
    ): Pair<List<CaptionBookItem>, List<CaptionBookCollection>> {
        val items = rawBooks
            .filter { !it.record && it.available && it.format != BookFormat.PODCAST }
            .map { b ->
                CaptionBookItem(
                    id = b.id,
                    title = b.title,
                    author = b.authors.firstOrNull().orEmpty(),
                    coverPath = b.coverPath?.takeIf { it.isNotBlank() },
                    format = b.format,
                    status = b.status,
                    progress = b.progress,
                    page = b.page,
                    openedAt = b.openedAt,
                    addedAt = b.addedAt,
                    collections = b.collections,
                )
            }
            .sortedWith(
                compareByDescending<CaptionBookItem> { activeId != null && it.id == activeId }
                    .thenByDescending { it.openedAt != null }
                    .thenByDescending { it.openedAt ?: it.addedAt }
                    .thenBy { it.id },
            )
        val counts = mutableMapOf<String, Int>()
        for (item in items) {
            for (cid in item.collections) {
                counts[cid] = (counts[cid] ?: 0) + 1
            }
        }
        val collections = rawCollections.mapNotNull { col ->
            val cnt = counts[col.id] ?: 0
            if (cnt > 0) CaptionBookCollection(id = col.id, name = col.name, count = cnt) else null
        }
        return items to collections
    }

    internal fun loadCatalog(
        core: YuyueCore?,
        activeId: String? = null,
    ): Pair<List<CaptionBookItem>, List<CaptionBookCollection>> {
        val c = core ?: return emptyList<CaptionBookItem>() to emptyList()
        val rawBooks = runCatching { c.books() }.getOrNull() ?: return emptyList<CaptionBookItem>() to emptyList()
        val rawCols = runCatching { c.collections() }.getOrDefault(emptyList())
        return buildCatalog(rawBooks, rawCols, activeId)
    }

    fun filterCatalog(
        books: List<CaptionBookItem>,
        filter: CaptionBookFilter,
        query: String,
    ): List<CaptionBookItem> {
        val byFilter = when (filter) {
            CaptionBookFilter.All -> books
            CaptionBookFilter.Reading -> books.filter { it.status == ReadingStatus.READING }
            CaptionBookFilter.Audiobook -> books.filter { it.format == BookFormat.AUDIO }
            is CaptionBookFilter.Collection -> books.filter { filter.id in it.collections }
        }
        val needle = query.trim()
        if (needle.isEmpty()) return byFilter
        return byFilter.filter {
            it.title.contains(needle, ignoreCase = true) || it.author.contains(needle, ignoreCase = true)
        }
    }

    fun emptyStandbyLine(): CaptionLiveLine = CaptionLiveLine(
        source = CaptionSourceKind.BOOK,
        bookId = null,
        bookTitle = t("语阅"),
        chapterTitle = t("悬浮书词"),
        text = t("暂未朗读"),
        nextText = t("选一本书，直接开始后台伴听"),
        translation = "Pick a book to start background listening.",
        lineIndex = 0,
    )

    fun triggerJumpToSource(context: Context? = appContext) {
        if (isSessionActive) {
            val fn = onJumpToSource
            if (fn != null) {
                fn()
                return
            }
        }
        val ctx = context ?: appContext ?: runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
        if (ctx != null) bringAppToFront(ctx)
    }

    fun triggerMarkHeard(): Boolean {
        val fn = if (isSessionActive) onMarkHeard else null
        if (fn == null) return false
        fn()
        return true
    }

    fun switchToBook(bookId: String, context: Context? = appContext): Boolean {
        if (isSessionActive && line.bookId == bookId) {
            onTogglePlay?.invoke()
            return true
        }
        catalogBooks.firstOrNull { it.id == bookId }?.let { ensureSourceEnabled(it.format) }
        pausedAutoFaded = false
        val started = onPlayBook?.invoke(bookId, true)
            ?: (libraryRef?.playInBackground(bookId, ensurePlaying = true) == true)
        if (started) return true
        val lib = libraryRef
        val summary = lib?.books?.firstOrNull { it.id == bookId }
        if (lib != null && summary != null) {
            lib.open(summary, Library.OpenIntent.Listen)
            val ctx = context ?: appContext ?: runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
            if (ctx != null) bringAppToFront(ctx)
        }
        return false
    }

    private fun ensureSourceEnabled(format: BookFormat) {
        when (format) {
            BookFormat.AUDIO -> if (!settings.sourceAudiobook) updateSettings { it.copy(sourceAudiobook = true) }
            BookFormat.PDF -> if (!settings.sourcePdf) updateSettings { it.copy(sourcePdf = true) }
            else -> if (!settings.sourceBook) updateSettings { it.copy(sourceBook = true) }
        }
    }

    fun triggerPlayOrOpen(context: Context? = appContext) {
        if (isSessionActive) {
            onTogglePlay?.invoke()
            return
        }
        if (hasPlayableBooks) {
            val openPicker = onRequestBookPicker
            if (openPicker != null) {
                openPicker()
                return
            }
        }
        triggerJumpToSource(context)
    }

    fun reloadSettings() {
        val c = core ?: return
        runCatching { c.captionSettings() }.onSuccess {
            settings = it
            revision++
            onStateChanged?.invoke(false)
            syncOverlayVisibility()
        }
    }

    fun updateSettings(transform: (CaptionSettings) -> CaptionSettings) {
        val next = transform(settings)
        settings = next
        if (!next.hideOnPause && pausedAutoFaded) {
            mainHandler?.removeCallbacks(pauseFadeRunnable)
            pausedAutoFaded = false
        }
        if (!next.enabled) {
            manuallyShown = false
        }
        val c = core
        if (c != null) {
            runCatching {
                c.setCaptionSettings(next)
                settings = c.captionSettings()
            }
        }
        revision++
        onStateChanged?.invoke(false)
        syncOverlayVisibility()
    }

    private val customBackdropParamKeys = listOf(
        "bgColor", "bgImage", "bgImageMode", "bgImageOpacity", "bgTextTheme",
        "presentationMode", "islandShape", "islandCompact", "islandHoverExpand", "islandMaxDodge",
    )

    private fun parseStyleParamsMap(raw: String): LinkedHashMap<String, Any> {
        val out = LinkedHashMap<String, Any>()
        val s = raw.trim()
        if (s.length < 2 || s[0] != '{' || s[s.length - 1] != '}') return out
        var i = 1
        val end = s.length - 1
        fun skipWs() {
            while (i < end && s[i].isWhitespace()) i++
        }
        fun readString(): String? {
            if (i >= end || s[i] != '"') return null
            i++
            val sb = StringBuilder()
            while (i < end) {
                val c = s[i++]
                if (c == '"') return sb.toString()
                if (c == '\\' && i < end) {
                    when (val esc = s[i++]) {
                        '"', '\\', '/' -> sb.append(esc)
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> if (i + 4 <= end) {
                            s.substring(i, i + 4).toIntOrNull(16)?.let { sb.append(it.toChar()) }
                            i += 4
                        }
                        else -> sb.append(esc)
                    }
                } else {
                    sb.append(c)
                }
            }
            return null
        }
        while (i < end) {
            skipWs()
            if (i >= end) break
            if (s[i] == ',') {
                i++
                continue
            }
            val key = readString() ?: break
            skipWs()
            if (i >= end || s[i] != ':') break
            i++
            skipWs()
            if (i >= end) break
            when {
                s[i] == '"' -> {
                    val v = readString() ?: break
                    out[key] = v
                }
                s.startsWith("true", i) -> {
                    out[key] = true
                    i += 4
                }
                s.startsWith("false", i) -> {
                    out[key] = false
                    i += 5
                }
                s.startsWith("null", i) -> {
                    i += 4
                }
                else -> {
                    val start = i
                    while (i < end && s[i] != ',' && !s[i].isWhitespace()) i++
                    val token = s.substring(start, i)
                    val num: Number? = token.toLongOrNull() ?: token.toDoubleOrNull()
                    if (num != null) out[key] = num
                }
            }
        }
        return out
    }

    private fun encodeStyleParamsMap(map: Map<String, Any>): String {
        if (map.isEmpty()) return "{}"
        fun quote(str: String): String {
            val sb = StringBuilder(str.length + 2)
            sb.append('"')
            for (c in str) {
                when (c) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> sb.append(c)
                }
            }
            sb.append('"')
            return sb.toString()
        }
        return buildString {
            append('{')
            var first = true
            for ((k, v) in map) {
                if (!first) append(',')
                first = false
                append(quote(k))
                append(':')
                when (v) {
                    is Boolean -> append(if (v) "true" else "false")
                    is Number -> append(v.toString())
                    else -> append(quote(v.toString()))
                }
            }
            append('}')
        }
    }

    private fun styleParamsMap(): LinkedHashMap<String, Any> =
        parseStyleParamsMap(settings.styleParamsJson)

    private fun preservedBackdropJson(): String =
        mergePreservedBackdropJson(settings.styleParamsJson, "{}")

    private fun mergePreservedBackdropJson(currentJson: String, targetJson: String): String {
        val cur = parseStyleParamsMap(currentJson)
        val dst = parseStyleParamsMap(targetJson)
        for (k in customBackdropParamKeys) {
            cur[k]?.let { dst[k] = it }
        }
        return encodeStyleParamsMap(dst)
    }

    fun normalizeHexColor(raw: String?, fallback: String = "#243242"): String {
        val clean = raw?.trim()?.removePrefix("#").orEmpty()
        return if (clean.length == 6 && clean.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) {
            "#${clean.uppercase()}"
        } else {
            fallback
        }
    }

    fun parseHexRgb(raw: String?): Triple<Int, Int, Int>? {
        val clean = raw?.trim()?.removePrefix("#").orEmpty()
        if (clean.length != 6) return null
        val v = clean.toIntOrNull(16) ?: return null
        return Triple((v shr 16) and 0xFF, (v shr 8) and 0xFF, v and 0xFF)
    }

    fun isDarkHexColor(raw: String?): Boolean {
        val (r, g, b) = parseHexRgb(raw) ?: Triple(36, 50, 66)
        return (0.299 * r + 0.587 * g + 0.114 * b) < 140.0
    }

    val customBgColorHex: String
        get() = normalizeHexColor(styleParamsMap()["bgColor"] as? String, "#243242")

    val bgImage: String?
        get() = (styleParamsMap()["bgImage"] as? String)?.trim()?.takeIf { it.isNotEmpty() }

    val bgImageMode: uniffi.yuyue_core.PaperImageMode
        get() = when (((styleParamsMap()["bgImageMode"] as? String) ?: "cover").trim().lowercase()) {
            "stretch" -> uniffi.yuyue_core.PaperImageMode.STRETCH
            "tile" -> uniffi.yuyue_core.PaperImageMode.TILE
            else -> uniffi.yuyue_core.PaperImageMode.COVER
        }

    val bgImageOpacity: Double
        get() {
            val raw = (styleParamsMap()["bgImageOpacity"] as? Number)?.toDouble() ?: 0.85
            return if (raw.isFinite()) raw.coerceIn(0.10, 1.0) else 0.85
        }

    val bgTextTheme: String
        get() = when (val t = ((styleParamsMap()["bgTextTheme"] as? String) ?: "auto").trim().lowercase()) {
            "light", "dark" -> t
            else -> "auto"
        }

    val presentationMode: CaptionPresentationMode
        get() = if (((styleParamsMap()["presentationMode"] as? String) ?: "").trim().equals("island", ignoreCase = true)) {
            CaptionPresentationMode.ISLAND
        } else {
            CaptionPresentationMode.CARD
        }

    val islandShape: CaptionIslandShape
        get() = if (((styleParamsMap()["islandShape"] as? String) ?: "").trim().equals("floating", ignoreCase = true)) {
            CaptionIslandShape.FLOATING
        } else {
            CaptionIslandShape.NOTCH
        }

    val islandCompact: CaptionIslandCompactMode
        get() = if (((styleParamsMap()["islandCompact"] as? String) ?: "").trim().equals("minimal", ignoreCase = true)) {
            CaptionIslandCompactMode.MINIMAL
        } else {
            CaptionIslandCompactMode.LYRICS
        }

    val islandHoverExpand: Boolean
        get() = (styleParamsMap()["islandHoverExpand"] as? Boolean) ?: true

    val islandMaxDodge: Boolean
        get() = (styleParamsMap()["islandMaxDodge"] as? Boolean) ?: true

    private fun setOrRemoveStyleParam(key: String, value: Any?) {
        val map = styleParamsMap()
        if (value == null) map.remove(key) else map[key] = value
        updateSettings { it.copy(styleParamsJson = encodeStyleParamsMap(map)) }
    }

    fun setPresentationMode(mode: CaptionPresentationMode) {
        setOrRemoveStyleParam("presentationMode", if (mode == CaptionPresentationMode.ISLAND) "island" else null)
    }

    fun setIslandShape(shape: CaptionIslandShape) {
        setOrRemoveStyleParam("islandShape", if (shape == CaptionIslandShape.FLOATING) "floating" else null)
    }

    fun setIslandCompact(compact: CaptionIslandCompactMode) {
        setOrRemoveStyleParam("islandCompact", if (compact == CaptionIslandCompactMode.MINIMAL) "minimal" else null)
    }

    fun setIslandHoverExpand(on: Boolean) {
        setOrRemoveStyleParam("islandHoverExpand", if (on) null else false)
    }

    fun setIslandMaxDodge(on: Boolean) {
        setOrRemoveStyleParam("islandMaxDodge", if (on) null else false)
    }

    fun bgImagePath(): String? = app.yuyue.reader.Papers.imagePath(bgImage)

    fun isEffectiveBackdropDark(systemDark: Boolean): Boolean =
        backdrop.isDarkSurface(systemDark = systemDark, customHex = customBgColorHex, textTheme = bgTextTheme)

    fun setCustomBgColor(hex: String) {
        val clean = normalizeHexColor(hex)
        if (backdrop != CaptionBackdropPreset.CUSTOM) {
            backdrop = CaptionBackdropPreset.CUSTOM
            if (Prefs.isReady) Prefs.set(KEY_BACKDROP, CaptionBackdropPreset.CUSTOM.key)
        }
        updateStyleParam("bgColor", clean)
    }

    fun setBgImage(file: String?, mode: uniffi.yuyue_core.PaperImageMode? = null, opacity: Double? = null) {
        val map = styleParamsMap()
        val cleanFile = file?.trim().orEmpty()
        if (cleanFile.isEmpty()) {
            map.remove("bgImage")
            map.remove("bgImageMode")
            map.remove("bgImageOpacity")
        } else {
            map["bgImage"] = cleanFile
            val m = mode ?: bgImageMode
            map["bgImageMode"] = when (m) {
                uniffi.yuyue_core.PaperImageMode.STRETCH -> "stretch"
                uniffi.yuyue_core.PaperImageMode.TILE -> "tile"
                uniffi.yuyue_core.PaperImageMode.COVER -> "cover"
            }
            val op = kotlin.math.round((opacity ?: bgImageOpacity).coerceIn(0.10, 1.0) * 100.0) / 100.0
            map["bgImageOpacity"] = op
        }
        updateSettings { it.copy(styleParamsJson = encodeStyleParamsMap(map)) }
    }

    fun setBgImageMode(mode: uniffi.yuyue_core.PaperImageMode) {
        val file = bgImage ?: return
        setBgImage(file, mode = mode, opacity = bgImageOpacity)
    }

    fun setBgImageOpacity(opacity: Double) {
        val file = bgImage ?: return
        setBgImage(file, mode = bgImageMode, opacity = opacity)
    }

    fun setBgTextTheme(theme: String) {
        val map = styleParamsMap()
        when (theme.trim().lowercase()) {
            "light" -> map["bgTextTheme"] = "light"
            "dark" -> map["bgTextTheme"] = "dark"
            else -> map.remove("bgTextTheme")
        }
        updateSettings { it.copy(styleParamsJson = encodeStyleParamsMap(map)) }
    }

    fun resetCurrentStyleDefaults() {
        val info = styleInfo(settings.style)
        val kept = preservedBackdropJson()
        updateSettings {
            it.copy(
                fontId = info.defaultFontId,
                fontSize = info.defaultFontSize,
                weightMode = CaptionWeightMode.AUTO,
                tracking = info.defaultTracking,
                rows = 2u,
                subMode = if (info.id == CaptionStyleId.PRISM) CaptionSubMode.TRANSLATION else CaptionSubMode.AUTO,
                unreadOpacity = 55u,
                accentHex = "",
                styleParamsJson = kept,
            )
        }
    }

    fun updateStyleParam(key: String, value: Any) {
        val map = styleParamsMap()
        map[key] = value
        updateSettings { it.copy(styleParamsJson = encodeStyleParamsMap(map)) }
    }

    /** Sets the read-aloud rate from the caption's speed menu or inline speed strip ([ratePresets]). */
    fun setRate(rate: Double) {
        val next = kotlin.math.round(rate.coerceIn(0.5, 3.0) * 100.0) / 100.0
        playbackRate = next
        onChangeRate?.invoke(next)
        onStateChanged?.invoke(false)
    }

    fun stepRate(delta: Int) {
        if (delta == 0) return
        val next = if (delta > 0) {
            ratePresets.firstOrNull { it > playbackRate + 0.04 }
        } else {
            ratePresets.lastOrNull { it < playbackRate - 0.04 }
        }
        if (next != null) setRate(next)
    }

    fun nudgeRate(delta: Double) {
        val next = kotlin.math.round((playbackRate + delta) * 10.0) / 10.0
        setRate(next)
    }

    fun cycleRate() {
        val next = ratePresets.firstOrNull { it > playbackRate + 0.04 } ?: ratePresets.first()
        setRate(next)
    }

    fun seekLine(index: Int) {
        if (!isSessionActive) return
        onSeekLine?.invoke(index)
    }

    // 暂停 8 秒淡隐 (`hideOnPause`), as CaptionEngine.handlePauseAutoFade on Apple.
    private const val PAUSE_FADE_MS = 8_000L
    private val mainHandler: Handler? by lazy {
        runCatching { Looper.getMainLooper()?.let(::Handler) }.getOrNull()
    }
    private val pauseFadeRunnable = Runnable {
        if (!isPlaying && isSessionActive && settings.hideOnPause) {
            pausedAutoFaded = true
            updateProgressTicker()
            onStateChanged?.invoke(false)
        }
    }
    private val progressTickRunnable = object : Runnable {
        override fun run() {
            if (!shouldRunProgressTick()) {
                progressTickRunning = false
                return
            }
            stepProgress()
            if (shouldRunProgressTick()) {
                mainHandler?.postDelayed(this, PROGRESS_TICK_MS)
            } else {
                progressTickRunning = false
            }
        }
    }

    /** True once playback has been paused continuously for 8s with `hideOnPause` on. */
    var pausedAutoFaded by mutableStateOf(false)
        private set

    private fun shouldRunProgressTick(): Boolean =
        isPlaying && isSessionActive && overlayVisible && !pausedAutoFaded && durationMs > 0.0 && progress < 1.0

    internal fun stepProgress(nowMs: Long = System.nanoTime() / 1_000_000L): Double {
        if (!isPlaying || durationMs <= 0.0) return progress
        val elapsed = baseElapsedMs + maxOf(0L, nowMs - anchorMs).toDouble()
        val next = (elapsed / durationMs).coerceIn(0.0, 1.0)
        if (kotlin.math.abs(next - progress) > 0.002 || (next >= 1.0 && progress < 1.0)) {
            progress = next
            onProgressChanged?.invoke(next)
        }
        return progress
    }

    private fun updateProgressTicker() {
        val h = mainHandler ?: return
        if (shouldRunProgressTick()) {
            if (!progressTickRunning) {
                progressTickRunning = true
                h.postDelayed(progressTickRunnable, PROGRESS_TICK_MS)
            }
        } else if (progressTickRunning) {
            progressTickRunning = false
            h.removeCallbacks(progressTickRunnable)
        }
    }

    private fun handlePauseAutoFade(playing: Boolean) {
        mainHandler?.removeCallbacks(pauseFadeRunnable)
        if (playing) {
            if (pausedAutoFaded) {
                pausedAutoFaded = false
                onStateChanged?.invoke(false)
            }
            return
        }
        if (!settings.hideOnPause) return
        mainHandler?.postDelayed(pauseFadeRunnable, PAUSE_FADE_MS)
    }

    val shouldDisplayOverlay: Boolean
        get() {
            if (manuallyShown) return true
            if (!settings.enabled || !isSessionActive) return false
            return when (settings.triggerMode) {
                CaptionTriggerMode.WHEN_READER_BACKGROUND -> appInBackground
                CaptionTriggerMode.ALWAYS_WHILE_PLAYING -> true
                CaptionTriggerMode.MANUAL_ONLY -> false
            }
        }

    fun setAppInBackground(inBackground: Boolean, context: Context? = appContext) {
        if (appInBackground == inBackground) return
        appInBackground = inBackground
        syncOverlayVisibility(context ?: appContext)
    }

    private fun syncOverlayVisibility(context: Context? = appContext) {
        val ctx = context ?: appContext ?: runCatching { app.yuyue.YuyueApp.instance }.getOrNull()
        if (shouldDisplayOverlay) {
            if (!overlayVisible && ctx != null && canDrawOverlays(ctx)) {
                startOverlay(ctx, manual = false)
            }
        } else {
            if (overlayVisible && ctx != null) {
                stopOverlay(ctx)
            }
        }
        updateProgressTicker()
    }

    fun bringAppToFront(context: Context = app.yuyue.YuyueApp.instance) {
        val intent = Intent(context, app.yuyue.AppActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        runCatching { context.startActivity(intent) }
    }

    private val coverCache = HashMap<String, Pair<String?, String>>()

    fun resolvedBookVisual(activeLine: CaptionLiveLine): Pair<String?, String> {
        val directCover = activeLine.coverPath?.takeIf { it.isNotBlank() }
        val directAuthor = activeLine.author
        if (directCover != null && directAuthor.isNotBlank()) return directCover to directAuthor
        val id = activeLine.bookId?.takeIf { it.isNotBlank() } ?: return directCover to directAuthor
        val cached = coverCache[id]
        if (cached != null) {
            return (directCover ?: cached.first) to directAuthor.ifBlank { cached.second }
        }
        val summary = runCatching { core?.book(id)?.summary }.getOrNull()
        val entry = summary?.coverPath?.takeIf { it.isNotBlank() } to (summary?.authors?.firstOrNull().orEmpty())
        coverCache[id] = entry
        return (directCover ?: entry.first) to directAuthor.ifBlank { entry.second }
    }

    fun clothToneColors(key: String): Triple<Int, Int, Int> {
        // (surfaceColor, titleInkColor, borderColor) — restrained matte shelf palette
        val palette = arrayOf(
            Triple(0xFF1A241D.toInt(), 0xFFECEAE1.toInt(), 0x38ECEAE1),
            Triple(0xFFCFC4B6.toInt(), 0xFF1E1A16.toInt(), 0x3D1E1A16),
            Triple(0xFF27323D.toInt(), 0xFFEEF0F3.toInt(), 0x38EEF0F3),
            Triple(0xFF421E22.toInt(), 0xFFF2EBE0.toInt(), 0x38F2EBE0),
            Triple(0xFF26282D.toInt(), 0xFFEEF0F2.toInt(), 0x38EEF0F2),
        )
        var hash = -3750763034362895579L // FNV-1a 64-bit offset basis
        for (b in key.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (b.toLong() and 0xFFL)
            hash *= 1099511628211L
        }
        val idx = java.lang.Long.remainderUnsigned(hash, palette.size.toLong()).toInt()
        return palette[idx]
    }

    fun updateLocked(value: Boolean) {
        if (locked == value) return
        locked = value
        if (Prefs.isReady) Prefs.set(KEY_LOCKED, value)
        onLockChanged?.invoke(value)
    }

    fun updateShowCover(value: Boolean) {
        if (showCover == value) return
        showCover = value
        if (Prefs.isReady) Prefs.set(KEY_SHOW_COVER, value)
        revision++
        onStateChanged?.invoke(false)
    }

    fun updateBackdrop(preset: CaptionBackdropPreset) {
        if (backdrop == preset) return
        backdrop = preset
        if (Prefs.isReady) Prefs.set(KEY_BACKDROP, preset.key)
        revision++
        onStateChanged?.invoke(false)
    }

    fun updateBackdropOpacity(opacity: Double) {
        val clamped = opacity.coerceIn(0.45, 0.96)
        if (kotlin.math.abs(backdropOpacity - clamped) < 0.005) return
        backdropOpacity = clamped
        if (Prefs.isReady) Prefs.set(KEY_BACKDROP_OPACITY, clamped.toFloat())
        revision++
        onStateChanged?.invoke(false)
    }

    fun savePosition(xRatio: Double, yRatio: Double) {
        this.xRatio = xRatio.coerceIn(0.0, 1.0)
        this.yRatio = yRatio.coerceIn(0.0, 1.0)
        if (Prefs.isReady) {
            Prefs.set(KEY_X_RATIO, this.xRatio.toFloat())
            Prefs.set(KEY_Y_RATIO, this.yRatio.toFloat())
        }
    }

    fun clampedFrame(
        widthPx: Double,
        heightPx: Double,
        screenW: Double,
        screenH: Double,
        insetTop: Double,
        insetBottom: Double,
        snapCenter: Boolean,
    ): CaptionFrame = captionClampFrame(
        xRatio = xRatio,
        yRatio = yRatio,
        width = widthPx,
        height = heightPx,
        screenW = screenW,
        screenH = screenH,
        insetTop = insetTop,
        insetBottom = insetBottom,
        snapCenter = snapCenter,
    )

    fun styleInfo(id: CaptionStyleId): CaptionStyleInfo =
        allStyles.firstOrNull { it.id == id } ?: allStyles.first()

    fun subModeLabel(mode: CaptionSubMode): String = when (mode) {
        CaptionSubMode.AUTO -> t("智能（外文译文 / 下句）")
        CaptionSubMode.TRANSLATION -> t("双语译文")
        CaptionSubMode.NEXT_LINE -> t("下一句预告")
        CaptionSubMode.META -> t("书名与章节")
    }

    fun triggerModeLabel(mode: CaptionTriggerMode): String = when (mode) {
        CaptionTriggerMode.WHEN_READER_BACKGROUND -> t("切出阅读页时自动浮现")
        CaptionTriggerMode.ALWAYS_WHILE_PLAYING -> t("朗读即始终显示")
        CaptionTriggerMode.MANUAL_ONLY -> t("仅手动开启")
    }

    fun weightModeJsKey(mode: CaptionWeightMode): String = when (mode) {
        CaptionWeightMode.AUTO -> "auto"
        CaptionWeightMode.REGULAR -> "regular"
        CaptionWeightMode.MEDIUM -> "medium"
        CaptionWeightMode.SEMIBOLD -> "semibold"
        CaptionWeightMode.BOLD -> "bold"
    }

    fun subModeJsKey(mode: CaptionSubMode): String = when (mode) {
        CaptionSubMode.AUTO -> "auto"
        CaptionSubMode.TRANSLATION -> "translation"
        CaptionSubMode.NEXT_LINE -> "next_line"
        CaptionSubMode.META -> "meta"
    }

    fun canDrawOverlays(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context)

    fun openOverlayPermissionSettings(context: Context) {
        val intent = Intent(
            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
            Uri.parse("package:${context.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { context.startActivity(intent) }
    }

    /**
     * Toggles Desktop Book-Lyrics from a Settings master switch:
     * turning it ON immediately presents the floating overlay (or prompts overlay permission),
     * matching macOS and Windows; turning it OFF hides it immediately.
     */
    fun setEnabledFromUI(context: Context, on: Boolean) {
        if (!on) {
            manuallyShown = false
            updateSettings { it.copy(enabled = false) }
            stopOverlay(context)
            return
        }
        refreshCatalog()
        updateSettings { it.copy(enabled = true) }
        pausedAutoFaded = false
        if (canDrawOverlays(context)) {
            startOverlay(context, manual = true)
        } else {
            openOverlayPermissionSettings(context)
        }
    }

    fun toggleOverlay(context: Context): Boolean {
        if (overlayVisible) {
            manuallyShown = false
            stopOverlay(context)
            return false
        }
        if (!canDrawOverlays(context)) {
            openOverlayPermissionSettings(context)
            return false
        }
        refreshCatalog()
        if (!settings.enabled) {
            updateSettings { it.copy(enabled = true) }
        }
        pausedAutoFaded = false
        startOverlay(context, manual = true)
        return overlayVisible
    }

    fun startOverlay(context: Context, manual: Boolean = true) {
        if (!canDrawOverlays(context)) return
        appContext = context.applicationContext
        if (manual) manuallyShown = true
        overlayVisible = true
        stepProgress()
        updateProgressTicker()
        val intent = Intent(context, FloatingCaptionService::class.java)
            .setAction(FloatingCaptionService.ACTION_SHOW)
        runCatching { ContextCompat.startForegroundService(context, intent) }
            .onFailure {
                overlayVisible = false
                if (manual) manuallyShown = false
                updateProgressTicker()
            }
    }

    fun stopOverlay(context: Context) {
        val wasVisible = overlayVisible
        overlayVisible = false
        manuallyShown = false
        updateProgressTicker()
        if (!wasVisible) return
        val intent = Intent(context, FloatingCaptionService::class.java)
        runCatching { context.stopService(intent) }
    }

    /**
     * Pure state sync invoked by [FloatingCaptionService] when tearing down (`ACTION_HIDE`, `✕`, `onDestroy`).
     * Never calls `startService` / `stopService`, eliminating any `ACTION_HIDE` ↔ `stopOverlay` cycle.
     */
    fun markOverlayStopped() {
        overlayVisible = false
        manuallyShown = false
        updateProgressTicker()
    }

    fun updatePlayback(
        nextLine: CaptionLiveLine,
        durationMs: Double,
        elapsedMs: Double,
        playing: Boolean,
        rate: Double,
        context: Context? = null,
    ) {
        if (!isSourceEnabled(nextLine.source)) return
        if (context != null) appContext = context.applicationContext
        val changed = nextLine.text != line.text || nextLine.lineIndex != line.lineIndex || nextLine.bookId != line.bookId
        var resolved = nextLine
        if (resolved.speaker.isNotBlank()) {
            if (resolved.speaker != lastSpeaker) {
                lastSide = if (lastSide == "left") "right" else "left"
                lastSpeaker = resolved.speaker
            }
            resolved = resolved.copy(speakerSide = lastSide)
        }
        val wasActive = isSessionActive
        val wasPlaying = isPlaying
        isSessionActive = true
        isPlaying = playing
        if (!wasActive || playing != wasPlaying) handlePauseAutoFade(playing)
        playbackRate = rate.coerceIn(0.5, 3.0)
        val safeDur = durationMs.coerceAtLeast(600.0)
        this.durationMs = safeDur
        this.baseElapsedMs = elapsedMs.coerceAtLeast(0.0)
        this.anchorMs = System.nanoTime() / 1_000_000L
        progress = (this.baseElapsedMs / safeDur).coerceIn(0.0, 1.0)
        if (changed || resolved != line) {
            line = resolved
            if (changed) tokenSpans = runCatching { captionTokenTimings(resolved.text) }.getOrDefault(emptyList())
            revision++
            onStateChanged?.invoke(changed)
        } else {
            if (playing != wasPlaying) onStateChanged?.invoke(false)
            onProgressChanged?.invoke(progress)
        }

        syncOverlayVisibility(context ?: appContext)
    }

    fun endPlayback(source: CaptionSourceKind? = null, bookId: String? = null) {
        if (source != null && line.source != source) return
        if (bookId != null && line.bookId != null && line.bookId != bookId) return
        isSessionActive = false
        isPlaying = false
        line = CaptionLiveLine()
        tokenSpans = emptyList()
        onTogglePlay = null
        onPrevious = null
        onNext = null
        onMarkHeard = null
        onJumpToSource = null
        onChangeRate = null
        onSeekLine = null
        mainHandler?.removeCallbacks(pauseFadeRunnable)
        pausedAutoFaded = false
        refreshCatalog()
        updateProgressTicker()
        onStateChanged?.invoke(false)
        syncOverlayVisibility()
    }

    private fun isSourceEnabled(source: CaptionSourceKind): Boolean = when (source) {
        CaptionSourceKind.BOOK -> settings.sourceBook
        CaptionSourceKind.AUDIOBOOK -> settings.sourceAudiobook
        CaptionSourceKind.PODCAST -> settings.sourcePodcast
        CaptionSourceKind.PDF -> settings.sourcePdf
    }

    fun sampleLine(style: CaptionStyleId): CaptionLiveLine =
        if (style == CaptionStyleId.PRISM) {
            CaptionLiveLine(
                source = CaptionSourceKind.BOOK,
                bookTitle = t("双语样张"),
                chapterTitle = t("双语对照"),
                text = "It is only with the heart that one can see rightly.",
                prevText = "Here is my secret. It is very simple.",
                nextText = "What is essential is invisible to the eye.",
                translation = t("只有用心才能看得清。"),
                speaker = "Speaker",
                speakerSide = "left",
                timeLabel = "02:04",
                seqLabel = "02 / 03",
                lineIndex = 1,
            )
        } else {
            CaptionLiveLine(
                source = CaptionSourceKind.BOOK,
                bookTitle = t("语阅样张"),
                chapterTitle = t("朗读预览"),
                text = t("字句随声轻盈流淌，在案头留下一段安静的陪伴。"),
                prevText = t("翻开书页，让声音带着思绪缓缓前行。"),
                nextText = t("切换到其他应用时，当前朗读句也会清晰浮现。"),
                speaker = t("旁白"),
                speakerSide = "left",
                timeLabel = "01:30",
                seqLabel = "01 / 03",
                lineIndex = 0,
            )
        }

    internal fun firstGrapheme(text: String): String {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return ""
        val it = BreakIterator.getCharacterInstance()
        it.setText(trimmed)
        val end = it.next()
        return if (end != BreakIterator.DONE && end > 0) {
            trimmed.substring(0, end)
        } else {
            val cp = trimmed.codePointAt(0)
            String(Character.toChars(cp))
        }
    }

    fun buildBridgeJson(
        lightBg: Boolean,
        lit: Boolean,
        altPeek: Boolean = false,
        animateLine: Boolean = false,
        previewMode: Boolean = false,
        compact: Boolean = true,
        centered: Boolean = false,
        overrideSettings: CaptionSettings = settings,
        overrideLine: CaptionLiveLine? = null,
        overrideProgress: Double? = null,
        overridePlaying: Boolean? = null,
    ): String {
        val activeLine = overrideLine ?: if (previewMode) previewLine(overrideSettings.style) else displayLine()
        val spans = if (activeLine.text == line.text && tokenSpans.isNotEmpty()) {
            tokenSpans
        } else {
            captionTokenTimings(activeLine.text)
        }
        val speakerKey = activeLine.speaker.ifBlank { activeLine.chapterTitle.ifBlank { activeLine.bookTitle } }
        val speakerColor = captionSpeakerColorHex(speakerKey)
        val styleParams = runCatching { JSONObject(overrideSettings.styleParamsJson) }.getOrElse { JSONObject() }

        val configJson = JSONObject().apply {
            put("fontId", overrideSettings.fontId)
            put("fontSize", overrideSettings.fontSize.toInt())
            put("weightMode", weightModeJsKey(overrideSettings.weightMode))
            put("tracking", overrideSettings.tracking.toInt())
            put("rows", overrideSettings.rows.toInt())
            put("subMode", subModeJsKey(overrideSettings.subMode))
            put("unreadOpacity", overrideSettings.unreadOpacity.toInt())
            put("accentHex", overrideSettings.accentHex)
            put("styleParams", styleParams)
        }

        val tokensArr = JSONArray()
        for (sp in spans) {
            tokensArr.put(
                JSONObject().apply {
                    put("text", sp.text)
                    put("startRatio", sp.startRatio)
                    put("endRatio", sp.endRatio)
                    put("isWhitespace", sp.isWhitespace)
                },
            )
        }

        val lineJson = JSONObject().apply {
            put("text", activeLine.text)
            put("prevText", activeLine.prevText)
            put("nextText", activeLine.nextText)
            put("trans", activeLine.translation)
            put("speaker", activeLine.speaker)
            put("speakerSide", activeLine.speakerSide)
            put("speakerAvatar", firstGrapheme(activeLine.speaker))
            put("speakerColor", speakerColor)
            put("bookTitle", activeLine.bookTitle)
            put("chapter", activeLine.chapterTitle)
            put("timeLabel", activeLine.timeLabel)
            put("seqLabel", activeLine.seqLabel)
            put("lineIndex", activeLine.lineIndex)
            put("tokens", tokensArr)
        }

        val labelsJson = JSONObject().apply {
            put("prismPeek", t("译文 · 轻点查看"))
            put("prismBilingual", t("双语对照"))
            put("nextLine", t("下句预告"))
            put("reading", t("朗读"))
            put("prevLine", t("上一句"))
            put("brand", t("语阅"))
        }

        return JSONObject().apply {
            put("style", styleInfo(overrideSettings.style).jsKey)
            put("playing", overridePlaying ?: if (previewMode) true else isPlaying)
            put("progress", overrideProgress ?: if (previewMode) 0.44 else progress)
            put("lightBg", lightBg)
            put("lit", lit)
            put("altPeek", altPeek)
            put("animateLine", animateLine)
            put("previewMode", previewMode)
            put("compact", compact)
            put("centered", centered)
            put("config", configJson)
            put("line", lineJson)
            put("labels", labelsJson)
        }.toString()
    }
}
