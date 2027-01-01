package app.yuyue.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import app.yuyue.design.Prefs
import app.yuyue.library.Library
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import uniffi.yuyue_core.BookDetail
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookPageEstimate
import uniffi.yuyue_core.Bookmark
import uniffi.yuyue_core.Font
import uniffi.yuyue_core.LayoutMode
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkRef
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.ReaderSettings
import uniffi.yuyue_core.SearchHit
import uniffi.yuyue_core.SectionKind
import uniffi.yuyue_core.SectionPageSample
import uniffi.yuyue_core.TocItem
import uniffi.yuyue_core.bookPageEstimate
import java.time.LocalDate
import kotlin.math.roundToInt
import uniffi.yuyue_core.TextPoint as CoreTextPoint

/** Text selected on the page, for the card over it. */
data class TextSelection(val section: Int, val start: TextPoint, val end: TextPoint, val text: String, val rect: TextRect?)

/** A highlight tapped on the page, for the card over it. */
data class OpenMark(
    val mark: Mark,
    val x: Double,
    val y: Double,
    val rect: TextRect? = null,
    /** Foreign word hit at the tap point inside this highlight, for quick dictionary lookup. */
    val word: org.json.JSONObject? = null,
) {
    val wordText: String? get() = word?.optString("text")?.takeIf { it.isNotEmpty() }
}

/** One open book: where the reader is, how the pages look, the notes in it (as `ReaderModel` on iPhone). */
class ReaderModel(val library: Library, val bookID: String, val pager: ReaderPager, val context: Context) : ReaderPager.Listener {
    val core = library.core
    private val opening = runCatching { core.book(bookID) }.let { first ->
        if (first.isFailure && runCatching { core.externalSource(bookID) }.getOrNull() != null) {
            library.prepareExternalBook(bookID)
            runCatching { core.book(bookID) }
        } else {
            first
        }
    }
    var detail: BookDetail? by mutableStateOf(opening.getOrNull())
        private set
    var failure by mutableStateOf<String?>(null)
    var settings by mutableStateOf(ReaderSettings(Paper.PLAIN, LayoutMode.PAGINATED, null, 18.0, null, null, null, null, true))
        private set
    /** Whether this book keeps settings of its own (只用于这本书). */
    var ownSettings by mutableStateOf(false)
        private set
    internal val autoPage: AutoPage = AutoPage { if (!closed) restoreManualLayout() }
    private var autoLayout by mutableStateOf<LayoutMode?>(null)

    /** Last section of the chapter being read; 本章结束 stops there, not at the first section. */
    internal val chapterEndSection: Int
        get() = detail?.let { chapterEndSection(it.toc, it.sections.size, section) } ?: section

    internal fun beginAutoReading(options: ReadingOptions) {
        if (isPlaying || isVertical) return
        if (player?.state == app.yuyue.speech.Player.State.Paused) player.stop()
        autoLayout = if (options.scroll) LayoutMode.SCROLLED else LayoutMode.PAGINATED
        autoPage.begin(options)
        if (pager.mode != effectiveMode) apply(settings)
    }

    private fun restoreManualLayout() {
        autoLayout = null
        if (pager.mode != effectiveMode) apply(settings)
    }

    var chromeShown by mutableStateOf(false)
    /** User tucked the slim listening pill into a corner orb while reading along. */
    var playerTucked by mutableStateOf(false)
    /** Screen side the tucked orb sits on. Swiping the capsule left or right sets this. */
    var playerTuckOnRight by mutableStateOf(true)
    /** Scrolling down the page sent the controls away, and the top bar if it was up. */
    var barsAway by mutableStateOf(false)
        private set
    fun expandListenBar() {
        playerTucked = false
        barsAway = false
        chromeShown = true
    }
    var tocShown by mutableStateOf(false)
    var settingsShown by mutableStateOf(false)
    /** Minimal 3-row progress jump card anchored under the top bar. */
    var progressJumpShown by mutableStateOf(false)
    /** Whether the progress jump card opens directly into inline page/% input mode. */
    var progressJumpEditing by mutableStateOf(false)
    var section by mutableIntStateOf(0)
        private set
    /** Furthest section ever reached in this book (for monotonic read state in TOC). */
    var furthestSection by mutableIntStateOf(0)
        private set
    var page by mutableIntStateOf(0)
        private set
    var pageCount by mutableIntStateOf(1)
        private set
    /** Active column count (1 or 2) and outer margin in dp from the pager's geometry. */
    var activeColumns by mutableIntStateOf(1)
        private set
    var activeSideMargin by mutableStateOf(24.0)
        private set
    /** Latest laid-out viewport dimensions reported by the reader bridge (CSS px / dp). */
    var activePageWidth by mutableStateOf(0.0)
        private set
    var activePageHeight by mutableStateOf(0.0)
        private set
    /** Measured section layouts under the current typography/viewport signature for stable book-page calibration. */
    var sectionPageSamples by mutableStateOf<Map<Int, SectionPageSample>>(emptyMap())
        private set
    private var sectionPageSampleSignature = ""
    /** True when the current viewport is wide enough for dual-page spread reading. */
    var canUseTwoColumns by mutableStateOf(false)
        private set
    val isPodcast: Boolean get() = detail?.summary?.format == BookFormat.PODCAST
    /** The sentence the reader is at: the one read aloud, or the first on the page. */
    var sentence by mutableIntStateOf(0)
    var marks by mutableStateOf<List<Mark>>(emptyList())
        private set
    var bookmarks by mutableStateOf<List<Bookmark>>(emptyList())
        private set
    var selection by mutableStateOf<TextSelection?>(null)
    var overlappingSelectionMark by mutableStateOf<Mark?>(null)
        private set
    private var _openMark by mutableStateOf<OpenMark?>(null)
    var openMark: OpenMark?
        get() = _openMark
        set(value) {
            val prevId = _openMark?.mark?.id
            _openMark = value
            if (value == null) markDragging = false
            if (prevId != value?.mark?.id) pager.setActiveMark(value?.mark?.id)
        }
    /** True while dragging a highlight's start/end handle on the page. */
    var markDragging by mutableStateOf(false)
    /** 气泡: a bubble's avatar tapped, the card for who says it over the page. */
    var speakerPick by mutableStateOf<SpeakerPick?>(null)
    /** 别的人物… from that card: the whole cast to search. */
    var speakerOthers by mutableStateOf<SpeakerPick?>(null)
    /** 演员表 sheet & optional initial character selection. */
    var castShown by mutableStateOf(false)
    var castInitialCharId by mutableStateOf<String?>(null)
    /** 声剧 (Theatre) Studio / Progress / Player root sheet. */
    var theatreShown by mutableStateOf(false)
    /** Incremented whenever cast attribution, character voices, or line delivery changes. */
    var castVersion by mutableIntStateOf(0)
        private set
    private var cachedCastMode: Pair<Int, uniffi.yuyue_core.CastMode>? = null
    private var cachedBubbleSection: Triple<Int, UInt, List<uniffi.yuyue_core.BubbleLine>>? = null
    /** The model answered a scene or cast changed: bubbles and voices follow. */
    private val dramaWatch = library.scope.launch {
        app.yuyue.speech.CastScriptWorker.updated.collect {
            if (it == bookID) {
                castVersion++
                cachedCastMode = null
                cachedBubbleSection = null
                pager.bubblesChanged()
                player?.speakersChanged()
            }
        }
    }
    var lastStyle by mutableStateOf(MarkStyle.YELLOW)
    /** CRDT-synced per-chapter AI summaries and chapter-top headnote state. */
    val chapterSummaries = ChapterSummaryController(this)
    /** 书内搜索. */
    var searchShown by mutableStateOf(false)
    var query by mutableStateOf("")
    var hits by mutableStateOf<List<SearchHit>>(emptyList())
        private set
    var hitIndex by mutableStateOf<Int?>(null)
        private set
    /** The undo note at the bottom of the page. */
    var toast by mutableStateOf<Library.Toast?>(null)
        private set
    /** 回到原处: where the reader was before jumping off, kept until a few pages are read. */
    var returnTo by mutableStateOf<Pair<Position, Int?>?>(null)
        private set
    /** Reads the book aloud; null for a book without words to read. */
    val player: app.yuyue.speech.Player? = detail?.let { app.yuyue.speech.Player(context, core, it) }?.also {
        // 听读书: the narrator reads where the recording has the sentence.
        it.narrator = library.recordings.voice(bookID)
        it.guide = library.recordings.guide(bookID)
    }
    /** Bumped when the recording's guide is loaded again. */
    var guideVersion by mutableStateOf(0)
        private set
    private var unreadShown = false
    /** 回到昨晚: the timer stopped the voice last time; where it was set. */
    var sleepReturn by mutableStateOf<SleepReturn?>(null)
    /** 进度冲突: another device holds a newer reading spot (跳过去 / 留在这里). */
    var elsewhere by mutableStateOf<Elsewhere?>(null)
        private set
    /** 脚注: a note marker tapped, shown in place instead of jumping away from the page. */
    var openNote by mutableStateOf<OpenNote?>(null)
        private set
    /** 放大图片: a book illustration or diagram tapped, shown in a zoomable lightbox (#192). */
    var openImage by mutableStateOf<ReaderImage?>(null)
    private var noteLookupJob: kotlinx.coroutines.Job? = null
    private var dismissedElsewhereKey: String? = null
    private var seenSyncRevision = library.sync.revision.value
    private val syncWatch = library.scope.launch {
        library.sync.revision.collect { rev ->
            if (rev != seenSyncRevision) {
                seenSyncRevision = rev
                refreshAfterSync()
            }
        }
    }
    private val guideWatch = library.scope.launch {
        app.yuyue.speech.Recordings.changed.collect { if (it == library.recordings.audioFor(bookID)) loadGuide() }
    }
    /** 整理错字 done: the 文字版's words changed, the page loads them again. */
    private val polishWatch = library.scope.launch {
        app.yuyue.speech.TextPolishRuns.finished.collect { if (it == bookID) reloadBookText() }
    }
    var listenShown by mutableStateOf(false)
    var shadowingRequest by mutableStateOf<ShadowingPracticeRequest?>(null)
    private var bubblesState = mutableStateOf(
        runCatching { core.bookBubbles(bookID) }.getOrDefault(false),
    )
    /** 气泡模式: the dialogue as bubbles, kept per book (synced), decoupled from audio. */
    var bubbles: Boolean
        get() = bubblesState.value
        set(v) {
            if (v == bubblesState.value) return
            bubblesState.value = v
            pager.bubbles = v
            runCatching { core.setBookBubbles(bookID, v) }
            if (v && app.yuyue.speech.CastScriptWorker.llmConfig != null) {
                val sec = section.coerceAtLeast(0)
                val st = runCatching { core.castSectionStatus(bookID, sec.toUInt()) }.getOrNull()
                if (st != null && st.totalQuotes > 0u && st.attributedQuotes == 0u) {
                    app.yuyue.speech.CastScriptWorker.attributeSection(core, bookID, sec)
                }
            }
        }
    /** Enough dialogue for 气泡 and 人物: books without (essays, papers) don't offer them. */
    var hasDialogue by mutableStateOf(false)
        private set

    /** Someone's voice or side changed: the bubbles are drawn again. */
    fun castChanged() = pager.bubblesChanged()
    var immersiveShown by mutableStateOf(false)
    var infoShown by mutableStateOf(false)
    var rulesShown by mutableStateOf(false)
    var colorRulesShown by mutableStateOf(false)
    var quickColorText by mutableStateOf<String?>(null)
    var pendingColorRuleDraft by mutableStateOf<uniffi.yuyue_core.ColorRule?>(null)
    var txtShown by mutableStateOf(false)
    /** 外文原著: the word tapped, and its card. */
    var lookup by mutableStateOf<WordLookup?>(null)
    /** Live in-flight section translation progress for toolbar / title-bar chrome. */
    data class TranslateProgress(
        val section: Int,
        val targetLabel: String,
        val engineName: String,
        val completed: Int,
        val total: Int,
        val fallbackFrom: String? = null,
    )

    /** 译: 原文 / 译文对照 / 仅译文. */
    var translateMode by mutableStateOf(TranslateMode.OFF)
    /** Per-book target language override (`"auto"`, `"zh-baihua"`, or an ISO language code from `translateSupportedLanguages()`). */
    var translateTargetLang by mutableStateOf("auto")
    var lastActiveTranslateMode = TranslateMode.BILINGUAL
    var translateFailure: String? = null
    /** Non-null while the active section is actively fetching/streaming translations. */
    var translateProgress by mutableStateOf<TranslateProgress?>(null)
    /** 双击一句只翻这一句. */
    var translatingSentence by mutableStateOf<String?>(null)
    private var immersiveState = mutableStateOf(false)
    /** 沉浸阅读: only the words on the page. */
    var immersive: Boolean
        get() = immersiveState.value
        set(v) { immersiveState.value = v; barsAway = false; applyImmersive() }
    /** 与书对话. */
    val companion = app.yuyue.companion.BookCompanion(this)
    var companionReturnSpot by mutableStateOf<Position?>(null)
    private var lastHeardSpot: Position? = null
    val companionListeningPosition: Position?
        get() {
            val current = player?.spot ?: return null
            return lastHeardSpot?.takeIf { heard ->
                player.state == app.yuyue.speech.Player.State.Playing && following && isOnScreen(current) &&
                    current.section == heard.section.toInt() && kotlin.math.abs(current.sentence - heard.sentence.toInt()) <= 1
            }
        }
    private var pendingCoverageReturn: Position? = null
    private var pendingReadGeneration: String? = null
    private val pendingReadSpans = ArrayList<uniffi.yuyue_core.TextSpan>()
    private val deferredReadSpans = ArrayList<uniffi.yuyue_core.TextSpan>()
    private var textRevisionDigest: String? = null
    private val textRevisionEpoch = java.util.concurrent.atomic.AtomicInteger(0)
    private var revisionWarmJob: Job? = null
    private var pendingFlushJob: Job? = null
    var companionShown by mutableStateOf(false)
    /** Words handed to the companion (问), and where they sit on the page. */
    var companionQuote by mutableStateOf<String?>(null)
    var companionAnchor: app.yuyue.companion.CompanionAnchor? = null
    /** After a page is turned by hand the pages stop following the voice for a while. */
    private var followFrom = 0L

    /** Opening a book only shows where it was; the position is written once the reader moves. */
    private var opened = false
    @Volatile
    private var closed = false
    private val saveLock = Any()
    private var saving: Job? = null
    private var writeJob: Job? = null
    @Volatile
    private var saved: Position? = null
    private var dirtyProgress = false
    private var shelfNeedsRefresh = false
    private var searching: Job? = null
    private var toastJob: Job? = null
    private var selectionContextJob: Job? = null
    private var wordLookupJob: Job? = null
    private var turnsSinceJump = 0
    private var jumpHits = false
    private var jumpHitTurns = 0
    /** Explicitly tapped TOC entry ID for same-section multi-anchor navigation (e.g. Markdown),
     *  preserved until the reader moves to another page or section. */
    var pinnedTocChapterID by mutableStateOf<Int?>(null)
        private set
    private var pendingPinnedTocID: Int? = null
    private var pinnedTocOrigin: Pair<Int, Int>? = null
    /** 计时: when time was last added, and when a page was last turned. */
    private var since = android.os.SystemClock.elapsedRealtime()
    private var lastTurn = since
    private var listeningSection: Int? = null
    /** 文字版: made from a recording's words; the page says so. */
    val textVersion: Boolean by lazy { runCatching { core.audiobookIsTextVersion(bookID) }.getOrDefault(false) }
    /** 逐词跟读's word times, by section and sentence. */
    private val wordCache = HashMap<Pair<Int, Int>, List<Double>?>()
    /** 简繁: this book shown in the other script, or (null) as it is. Synced with the book. */
    var script by mutableStateOf(runCatching { core.bookScript(bookID) }.getOrNull())
        private set
    private var appliedScriptVersion = ScriptSettings.version
    /** The paper 调纸 shows, over the one in the settings. */
    var previewing by mutableStateOf<app.yuyue.design.YYPaper?>(null)
        private set
    /** 微调 / 校准一句: `(section, sentence)` open in `TimingAdjustSheet`. */
    var adjustingSentence by mutableStateOf<Pair<Int, Int>?>(null)
    var narrationFlag by mutableStateOf<Flag?>(null)
        private set
    private val flagsLetBe = HashSet<String>()
    /** 局域网传录音: this book's recording, laid out on another device but not here, and a Mac
     *  nearby that has it. */
    var missingRecording by mutableStateOf<String?>(null)
    var recordingOffer by mutableStateOf<app.yuyue.speech.RecordingFetch.Offer?>(null)
    /** 正文模式: the quote the chosen words are in, for 谁说的. */
    var contextLine: SpeakerPick? = null
        private set
    private var lastSpokenSpot: app.yuyue.speech.Player.Spot? = null

    internal class ProgressCache(
        val detail: BookDetail,
        val prefix: DoubleArray,
        val totalUnits: Double,
        val tocChapters: List<TocChapter>,
        val navigableChapters: List<TocChapter>,
        val navigableStarts: DoubleArray,
        val progressSegments: List<ProgressSegment>,
    )

    private var cachedProgress: ProgressCache? = null

    init {
        PaperAppearance.syncFromContext(context)
        val own = runCatching { core.bookReaderSettings(bookID) }.getOrNull()
        val s = own ?: runCatching { core.readerSettings() }.getOrNull() ?: settings
        settings = s
        ownSettings = own != null
        val initVertical = resolvesVertical(s.writing, detail)
        pager.listener = this
        pager.fontSize = s.fontSize
        pager.readerInsets = s.insets
        pager.bodyWidth = s.bodyWidth
        pager.isVertical = initVertical
        pager.mode = if (initVertical) LayoutMode.PAGINATED else s.mode
        pager.chat = isPodcast
        pager.prefersTwoColumns = if (Prefs.isReady) Prefs.bool(ReaderColumns.KEY, ReaderColumns.DEFAULT) else ReaderColumns.DEFAULT
        pager.onGeometryChanged = { cols, margin, canTwo ->
            activeColumns = cols
            activeSideMargin = margin
            canUseTwoColumns = canTwo
        }
        pager.calm = EInk.on
        pager.pageTurn = PageTurnPrefs.current
        pager.soundEnabled = PageTurnPrefs.sound
        pager.hapticEnabled = PageTurnPrefs.haptic
        pager.bubbles = bubbles
        pager.mayHaveScrollableTables = detail?.summary?.format == BookFormat.MARKDOWN
        pager.background = paperTokens.bg.toArgb()
        pager.ink = paperTokens.ink.toArgb()
        pager.accent = paperTokens.accent.toArgb()
        pager.chapterTitle = { sec -> detail?.let { chapterTitle(it, sec) } }
        pager.chapterSummaryState = { sec -> chapterSummaries.state(sec) }
        chapterSummaries.load()
        // Whether the book has dialogue, furthest section & initial marks/bookmarks: load off Main thread so first paint isn't blocked.
        library.scope.launch {
            val (hasDlg, initialMarks, initialBookmarks) = withContext(Dispatchers.IO) {
                val dlg = runCatching { core.bookHasDialogue(bookID) }.getOrDefault(false)
                val m = runCatching { core.marks(bookID) }.getOrDefault(emptyList())
                val bm = runCatching { core.bookmarks(bookID) }.getOrDefault(emptyList())
                val furthest = runCatching { core.furthestSection(bookID).toInt() }.getOrDefault(0)
                withContext(Dispatchers.Main) {
                    if (furthest > furthestSection) furthestSection = furthest
                }
                Triple(dlg, m, bm)
            }
            hasDialogue = hasDlg
            if (marks.isEmpty() && initialMarks.isNotEmpty()) {
                marks = initialMarks
                pager.setMarks(initialMarks)
            }
            if (bookmarks.isEmpty() && initialBookmarks.isNotEmpty()) {
                bookmarks = initialBookmarks
            }
        }
        Prefs.string(STYLE_KEY).let { saved -> MarkStyle.entries.firstOrNull { it.name == saved }?.let { lastStyle = it } }
        companion.loadBookState()
        // 我的 › 沉浸阅读 on: every book opens with only its words.
        immersive = ImmersivePrefs.always
        setUpForeign()
        player?.let { p ->
            pager.stepMode = p.stepMode
            p.onStepModeChanged = { on -> pager.stepMode = on }
            p.onSentence = { spot, duration, elapsed, playing -> setListening(playing, spot.section); reading(spot, duration, elapsed, playing) }
            p.onSentenceCompleted = { spot -> recordHeardSentence(spot) }
            p.onStop = { lastSpokenSpot = null; flush(); pager.clearInk(); setListening(false); app.yuyue.caption.CaptionManager.endPlayback(app.yuyue.caption.CaptionSourceKind.BOOK, bookId = bookID) }
            p.onSmartRewind = { _ ->
                show(Library.Toast(Library.Toast.Icon.Check, t("已为你回退一句"), t("接上暂停前的语境")))
            }
            p.onSleep = { spot ->
                rememberSleep(p.sleepFrom ?: spot)
                try {
                    core.addBookmark(bookID, spot.section.toUInt(), spot.sentence.toUInt())
                } catch (e: Exception) {
                    failure = Library.message(e)
                }
                reloadNotes()
                show(Library.Toast(Library.Toast.Icon.Check, t("睡眠定时已结束"), t("已自动添加书签")))
            }
        }
        val d = detail
        if (d == null) {
            failure = opening.exceptionOrNull()?.let { Library.message(it) } ?: t("找不到此书文件，可能已被移动或删除。请从书架移除后重新导入。")
        } else {
            val intent = library.takeIntent(bookID)
            val start = Position(d.start, 0u)
            val mine = runCatching { core.progress(bookID) }.getOrNull()
            val latest = runCatching { core.latestProgress(bookID) }.getOrNull()
            var position = if (intent == Library.OpenIntent.ListenFromStart) start else mine?.position ?: latest?.position ?: start
            if (intent is Library.OpenIntent.At) {
                position = intent.position
                if (!intent.query.isNullOrBlank()) {
                    pager.setHits(intent.query, intent.hit)
                    jumpHits = true
                    jumpHitTurns = 0
                }
            }
            section = position.section.toInt()
            if (section > furthestSection) furthestSection = section
            sentence = position.sentence.toInt()
            pager.open(position.section.toInt(), if (position.sentence == 0u) Target.Start else Target.Sentence(position.sentence.toInt()))
            if (intent == null || intent == Library.OpenIntent.Listen) {
                checkElsewhere(position, mine?.fraction ?: fraction(position.section.toInt(), position.sentence.toInt()))
            }
            if (intent == Library.OpenIntent.Listen || intent == Library.OpenIntent.ListenFromStart) player?.play(position)
            if (intent is Library.OpenIntent.Ask) ask(intent.question)
            if (intent == null && elsewhere == null) offerSleepReturn()
            lookForRecording()
            library.kosync.pullBook(bookID)
            val formatRaw = if (d.summary.format == uniffi.yuyue_core.BookFormat.MOBI) {
                runCatching { library.originalFile(d.summary)?.extension }.getOrNull() ?: d.summary.format.name
            } else {
                d.summary.format.name
            }
            val paperThemeRaw = if (EInk.on) {
                "eink"
            } else {
                val resolved = PaperAppearance.resolve(settings)
                if (resolved.custom != null) "other" else resolved.preset.name
            }
            app.yuyue.analytics.AirTraffic.trackReadingOpened(formatRaw, paperThemeRaw)
        }
    }

    /** Guarded in unit tests: no backing field or Compose delegate may be declared below `init`. */
    @Suppress("unused")
    private val initCompleted = true

    /** Opens 书伴 with a question. */

    /** What 沉浸阅读 changes on the page. 墨水屏模式 turns whole pages, never slides them. */
    fun applyImmersive() {
        pager.calm = (immersive && ImmersivePrefs.stillPages) || EInk.on
        pager.marksHidden = immersive && ImmersivePrefs.hidesMarks
        pager.glossesHidden = immersive && ImmersivePrefs.hidesHints
    }

    /** Consumes a pending open intent when an already-playing model is re-entered from Search/Notes. */
    fun consumeIntent() {
        val intent = library.takeIntent(bookID) ?: return
        when (intent) {
            is Library.OpenIntent.At -> {
                jump(intent.position.section.toInt(), intent.position.sentence.toInt())
                if (!intent.query.isNullOrBlank()) {
                    pager.setHits(intent.query, intent.hit)
                    jumpHits = true
                    jumpHitTurns = 0
                } else {
                    jumpHits = false
                    pager.setHits(null, null)
                }
            }
            Library.OpenIntent.Listen -> pager.here()?.let { player?.play(it) }
            Library.OpenIntent.ListenFromStart -> detail?.let { player?.play(Position(it.start, 0u)) }
            is Library.OpenIntent.Ask -> ask(intent.question)
        }
    }
    /** Captures the active selection or open highlight so 书伴 can save an answer back as its thought. */
    fun captureCompanionAnchor() {
        val open = openMark
        val sel = selection
        companionAnchor = when {
            open != null -> app.yuyue.companion.CompanionAnchor(
                markID = open.mark.id,
                section = open.mark.section,
                start = open.mark.start,
                end = open.mark.end,
                text = open.mark.text,
            )
            sel != null -> app.yuyue.companion.CompanionAnchor(
                markID = null,
                section = sel.section.toUInt(),
                start = CoreTextPoint(sel.start.s.coerceAtLeast(0).toUInt(), sel.start.o.coerceAtLeast(0).toUInt()),
                end = CoreTextPoint(sel.end.s.coerceAtLeast(0).toUInt(), sel.end.o.coerceAtLeast(0).toUInt()),
                text = sel.text.trim(),
            )
            else -> null
        }
    }

    fun clearCompanionQuote() {
        companionQuote = null
        companionAnchor = null
    }

    fun ask(question: String) {
        companionShown = true
        if (question.isNotBlank()) {
            companion.ask(question, companionQuote, anchor = companionAnchor)
            clearCompanionQuote()
        }
    }

    fun flushReadCoverage() {
        if (pendingReadSpans.isNotEmpty()) {
            val rev = textRevisionDigest
            val generation = pendingReadGeneration
            val batch = pendingReadSpans.toList()
            pendingReadSpans.clear()
            if (rev != null && generation != null) {
                enqueueFlush(rev, generation, batch)
            }
            return
        }
        if (deferredReadSpans.isNotEmpty()) {
            val deferred = deferredReadSpans.toList()
            deferredReadSpans.clear()
            val expectedEpoch = textRevisionEpoch.get()
            val prev = pendingFlushJob
            pendingFlushJob = library.scope.launch {
                prev?.join()
                withContext(Dispatchers.IO) {
                    if (textRevisionEpoch.get() != expectedEpoch) return@withContext
                    val rev = runCatching { core.bookTextRevision(bookID).digest }.getOrNull() ?: return@withContext
                    val gen = runCatching { core.readCoverageGeneration(bookID, rev) }.getOrNull() ?: return@withContext
                    if (textRevisionEpoch.get() != expectedEpoch) return@withContext
                    runCatching { core.recordBufferedReadSpans(bookID, rev, gen, deferred) }
                }
            }
        }
    }

    fun discardPendingReadSpans() {
        textRevisionEpoch.incrementAndGet()
        revisionWarmJob?.cancel()
        revisionWarmJob = null
        deferredReadSpans.clear()
        pendingReadSpans.clear()
        pendingReadGeneration = null
    }

    suspend fun flushReadCoverageAsync() {
        val epoch = textRevisionEpoch.get()
        if (textRevisionDigest == null && deferredReadSpans.isNotEmpty()) {
            warmTextRevisionIfNeeded()
            revisionWarmJob?.join()
            if (textRevisionEpoch.get() != epoch) return
        }
        if (pendingReadSpans.isNotEmpty()) {
            val rev = textRevisionDigest
            val generation = pendingReadGeneration
            val batch = pendingReadSpans.toList()
            pendingReadSpans.clear()
            if (rev != null && generation != null) {
                enqueueFlush(rev, generation, batch)
            }
        }
        pendingFlushJob?.join()
    }

    private fun enqueueFlush(revision: String, generation: String, batch: List<uniffi.yuyue_core.TextSpan>) {
        val prev = pendingFlushJob
        pendingFlushJob = library.scope.launch {
            prev?.join()
            withContext(Dispatchers.IO) {
                runCatching { core.recordBufferedReadSpans(bookID, revision, generation, batch) }
            }
        }
    }

    private fun enqueueReadSpans(spans: List<uniffi.yuyue_core.TextSpan>, generation: String) {
        if (generation != pendingReadGeneration) {
            flushReadCoverage()
            pendingReadGeneration = generation
        }
        pendingReadSpans.addAll(spans)
        if (pendingReadSpans.size >= 24) flushReadCoverage()
    }

    private fun warmTextRevisionIfNeeded() {
        if (textRevisionDigest != null || revisionWarmJob != null) return
        val epoch = textRevisionEpoch.get()
        revisionWarmJob = library.scope.launch {
            val loaded = withContext(Dispatchers.IO) {
                if (textRevisionEpoch.get() != epoch) return@withContext null
                val rev = runCatching { core.bookTextRevision(bookID).digest }.getOrNull() ?: return@withContext null
                val gen = runCatching { core.readCoverageGeneration(bookID, rev) }.getOrNull() ?: return@withContext null
                if (textRevisionEpoch.get() != epoch) return@withContext null
                rev to gen
            }
            if (textRevisionEpoch.get() == epoch) revisionWarmJob = null
            if (textRevisionEpoch.get() != epoch || loaded == null) return@launch
            textRevisionDigest = loaded.first
            if (deferredReadSpans.isNotEmpty()) {
                val queued = deferredReadSpans.toList()
                deferredReadSpans.clear()
                enqueueReadSpans(queued, loaded.second)
            }
        }
    }

    fun reloadBookText() {
        textRevisionEpoch.incrementAndGet()
        revisionWarmJob?.cancel()
        revisionWarmJob = null
        deferredReadSpans.clear()
        pendingReadSpans.clear()
        pendingReadGeneration = null
        textRevisionDigest = null
        lastHeardSpot = null
        player?.textsChanged()
        pager.reload()
    }

    private fun recordHeardSentence(spot: app.yuyue.speech.Player.Spot) {
        if (companionReturnSpot != null || spot.sentence < 0) return
        val pos = Position(spot.section.toUInt(), spot.sentence.toUInt())
        lastHeardSpot = pos
        val epoch = textRevisionEpoch.get()
        val prev = pendingFlushJob
        pendingFlushJob = library.scope.launch {
            prev?.join()
            val rev = withContext(Dispatchers.IO) {
                if (textRevisionEpoch.get() != epoch) return@withContext null
                val r = runCatching { core.bookTextRevision(bookID).digest }.getOrNull() ?: return@withContext null
                val sents = runCatching { core.sentences(bookID, spot.section.toUInt()) }.getOrNull() ?: return@withContext r
                val sent = sents.getOrNull(spot.sentence) ?: return@withContext r
                if (sent.isEmpty() || textRevisionEpoch.get() != epoch) return@withContext r
                val span = uniffi.yuyue_core.TextSpan(
                    section = spot.section.toUInt(),
                    start = CoreTextPoint(spot.sentence.toUInt(), 0u),
                    end = CoreTextPoint(spot.sentence.toUInt(), sent.length.toUInt()),
                )
                runCatching { core.recordHeardSpans(bookID, r, listOf(span)) }
                r
            }
            if (textRevisionEpoch.get() == epoch && textRevisionDigest == null && rev != null) {
                textRevisionDigest = rev
            }
        }
    }

    fun jumpToCompanionSource(position: Position, span: uniffi.yuyue_core.TextSpan?) {
        if (companionReturnSpot == null) {
            companionReturnSpot = pager.here() ?: Position(section.coerceAtLeast(0).toUInt(), sentence.coerceAtLeast(0).toUInt())
        }
        jump(position.section.toInt(), position.sentence.toInt())
        if (span != null) pager.setSourceSpan(span) else pager.setSource(position)
    }

    fun playFromCompanionSource(spot: Position) {
        player?.play(spot)
    }

    fun returnFromCompanionSource() {
        val spot = companionReturnSpot ?: return
        pager.setSource(null)
        companion.clearShown()
        jump(spot.section.toInt(), spot.sentence.toInt())
        pendingCoverageReturn = spot
        companionReturnSpot = null
    }

    // MARK: Reading aloud

    val isPlaying: Boolean get() = player?.state == app.yuyue.speech.Player.State.Playing || player?.state == app.yuyue.speech.Player.State.Loading

    /** 逐句朗读模式：每句读完自动停在原句。 */
    var stepMode: Boolean
        get() = player?.stepMode ?: Prefs.bool(app.yuyue.speech.Player.STEP_MODE_KEY, false)
        set(v) {
            val p = player
            if (p != null) p.stepMode = v else {
                Prefs.set(app.yuyue.speech.Player.STEP_MODE_KEY, v)
                pager.stepMode = v
            }
        }

    private val following: Boolean get() = System.currentTimeMillis() >= followFrom

    /** Pauses; or reads on from what's on screen. Paused on a sentence still on the page, it carries on from there. */
    private fun resolvedPlayStartPosition(): Position? {
        player?.spot?.let { return Position(it.section.toUInt(), maxOf(0, it.sentence).toUInt()) }
        pager.here()?.let { return it }
        saved?.let { return it }
        runCatching { core.progress(bookID) }.getOrNull()?.position?.let { return it }
        runCatching { core.latestProgress(bookID) }.getOrNull()?.position?.let { return it }
        return detail?.let { Position(it.start, 0u) }
    }

    /** Starts playback headlessly from the active spot or saved progress (no visible WebView needed). */
    fun playFromSavedOrCurrent() {
        val p = player ?: return
        if (p.state == app.yuyue.speech.Player.State.Playing || p.state == app.yuyue.speech.Player.State.Loading) return
        followFrom = 0
        if (p.state == app.yuyue.speech.Player.State.Paused && pager.current == null && p.spot != null) {
            p.resume()
            return
        }
        resolvedPlayStartPosition()?.let { p.play(narratedStart(it)) }
    }

    /** Ensures an adopted headless or resumed model opens directly on the active spoken sentence. */
    fun syncPagerToActivePlaybackIfNeeded() {
        val spot = player?.spot ?: lastSpokenSpot ?: return
        val cur = pager.current
        if (cur == null || cur.section != spot.section) {
            pager.open(spot.section, Target.Sentence(spot.sentence, "third"))
        } else if (following && !isOnScreen(spot)) {
            if (effectiveMode == LayoutMode.SCROLLED) {
                cur.call("yy.scrollToSentence(${spot.sentence}, false, {align: 'third'})")
            } else {
                cur.layout?.pageOf(spot.sentence)?.let { targetPage ->
                    if (targetPage != cur.page) pager.showPage(targetPage, animated = false)
                }
            }
        }
    }

    fun togglePlay() {
        val p = player ?: return
        when (p.state) {
            app.yuyue.speech.Player.State.Playing, app.yuyue.speech.Player.State.Loading -> p.pause()
            app.yuyue.speech.Player.State.Paused -> {
                followFrom = 0
                val headlessPaused = pager.current == null && p.spot != null
                if (headlessPaused || p.spot?.let(::isOnScreen) == true || p.pausedAtSentenceEnd) p.resume()
                else resolvedPlayStartPosition()?.let { p.play(narratedStart(it)) }
            }
            app.yuyue.speech.Player.State.Stopped -> {
                followFrom = 0
                resolvedPlayStartPosition()?.let { p.play(narratedStart(it)) }
            }
        }
    }

    /** Stops the active read-aloud session, clearing highlight and exiting tucked playback state. */
    fun stopListening() {
        player?.stop()
        playerTucked = false
    }

    /** ‹ › in the capsule: a sentence while reading aloud, a page otherwise. */
    fun step(forward: Boolean) {
        val p = player
        when {
            p != null && p.spot != null -> {
                followFrom = 0
                p.skip(forward)
            }
            p != null && p.stepMode -> {
                followFrom = 0
                pager.here()?.let { p.play(narratedStart(it)) }
            }
            else -> turn(forward)
        }
    }

    /** Replays the current sentence from its beginning immediately (← shortcut in step mode). */
    fun replayCurrentSentence() {
        val p = player ?: return
        followFrom = 0
        if (p.spot != null) p.replayCurrentFromStart()
        else pager.here()?.let { p.play(narratedStart(it)) }
    }

    /** Finishes the current sentence immediately and rests at its end (→ shortcut in step mode). */
    fun finishCurrentSentence() {
        player?.finishCurrentSentence()
    }

    /** Jumps directly to `sentence` in `section` and starts speaking immediately. */
    fun readFromSentence(section: Int, sentence: Int) {
        val p = player ?: return
        dismissCards()
        followFrom = 0
        p.play(narratedStart(Position(section.toUInt(), maxOf(0, sentence).toUInt())))
    }

    private fun isOnScreen(spot: app.yuyue.speech.Player.Spot): Boolean {
        val cur = pager.current ?: return false
        if (cur.section != spot.section) return false
        val layout = cur.layout ?: return false
        return effectiveMode == LayoutMode.SCROLLED || layout.pageOf(spot.sentence) == cur.page
    }

    private fun setListening(playing: Boolean, section: Int = this.section) {
        val nextSection = section.takeIf { playing }
        if (listeningSection != nextSection ||
            (playing && android.os.SystemClock.elapsedRealtime() - since >= 15_000)
        ) {
            tick()
            listeningSection = nextSection
        }
        if (playing) { if (library.listening != bookID) library.listening = bookID }
        else if (library.listening == bookID) library.listening = null
    }

    /** When each word of the sentence is said, from its start, as [character, ms] pairs — in the
     *  narrator's voice, with the setting on, where the recording's lay-out knows. */
    private fun wordTimes(spot: app.yuyue.speech.Player.Spot): List<Double>? {
        val p = player ?: return null
        if (p.narrator == null || p.guide?.settings?.wordFollow != true) return null
        val audio = library.recordings.audioFor(bookID) ?: return null
        val start = library.recordings.timings(bookID)?.get(spot.section to spot.sentence)?.start ?: return null
        return wordCache.getOrPut(spot.section to spot.sentence) {
            val units = runCatching { core.audiobookUnits(audio, spot.section.toUInt(), spot.sentence.toUInt()) }.getOrDefault(emptyList())
            if (units.isEmpty()) null else units.flatMap { listOf(it.at.toDouble(), maxOf(0.0, (it.seconds - start) * 1000)) }
        }
    }

    private fun reading(spot: app.yuyue.speech.Player.Spot, durationMs: Double, elapsedMs: Double, playing: Boolean) {
        val spotChanged = spot != lastSpokenSpot
        lastSpokenSpot = spot
        checkFlag(spot)
        if (playing) sleepHeard()
        if (pager.current == null) {
            if (section != spot.section) section = spot.section
            if (sentence != spot.sentence) sentence = spot.sentence
        } else if (spot.section == section && sentence != spot.sentence) {
            sentence = spot.sentence
        }
        val spoken = Position(spot.section.toUInt(), maxOf(0, spot.sentence).toUInt())
        if (playing || opened) {
            opened = true
            save(spoken)
            if (!playing) flush()
        }
        showUnread()
        // A chapter the recording only follows as a whole: no ink line; the page keeps up.
        if (player?.narrator != null && player.guide?.chapterOnly(spot.section) == true) {
            pager.clearInk()
            if (following && !isOnScreen(spot)) pager.show(spot.section, Target.Sentence(spot.sentence, "third"))
            return
        }
        pager.setInk(spot.section, spot.sentence, durationMs, elapsedMs, playing, wordTimes(spot))
        publishCaption(spot, durationMs, elapsedMs, playing)
        // Into the next chapter with the voice; in scrolled mode keep the active sentence in view;
        // in paginated mode `activePage` turns at exact line-box crossings, with a native pageOf
        // fallback so throttled WebViews or cooldown boundaries never leave the page behind.
        if (following) {
            val cur = pager.current
            if (spot.section != cur?.section) {
                pager.show(spot.section, Target.Sentence(spot.sentence, "third"))
            } else if (effectiveMode == LayoutMode.SCROLLED && spotChanged) {
                cur.call("yy.scrollToSentence(${spot.sentence}, ${!pager.calm}, {align: 'third'})")
            } else if (effectiveMode == LayoutMode.PAGINATED && playing) {
                val targetPage = cur.layout?.pageOf(spot.sentence)
                if (targetPage != null && targetPage != cur.page) {
                    pager.showPage(targetPage, animated = true)
                }
            }
        }
    }

    val paper: Paper get() = settings.paper

    private fun publishCaption(spot: app.yuyue.speech.Player.Spot, durationMs: Double, elapsedMs: Double, playing: Boolean) {
        val all = runCatching { core.sentences(bookID, spot.section.toUInt()) }.getOrDefault(emptyList())
        val text = all.getOrNull(spot.sentence) ?: return
        val prev = all.getOrNull(spot.sentence - 1).orEmpty()
        val next = all.getOrNull(spot.sentence + 1).orEmpty()
        val speaker = player?.speakerFor(spot).orEmpty()
        val mgr = app.yuyue.caption.CaptionManager
        mgr.onTogglePlay = { togglePlay() }
        mgr.onPrevious = { player?.skip(forward = false) }
        mgr.onNext = { player?.skip(forward = true) }
        mgr.onMarkHeard = {
            val cur = player?.spot ?: lastSpokenSpot
            if (cur != null) {
                val curText = runCatching { core.sentences(bookID, cur.section.toUInt()).getOrNull(cur.sentence) }.getOrNull().orEmpty().trim()
                if (curText.isNotEmpty()) {
                    runCatching {
                        core.markHeard(
                            bookID,
                            cur.section.toUInt(),
                            uniffi.yuyue_core.TextPoint(cur.sentence.toUInt(), 0u),
                            uniffi.yuyue_core.TextPoint(cur.sentence.toUInt(), curText.length.toUInt()),
                            curText,
                            uniffi.yuyue_core.MarkStyle.YELLOW,
                        )
                    }
                    reloadNotes()
                }
            }
        }
        mgr.onChangeRate = { r ->
            player?.changeRate(r.toFloat())
        }
        val targetSection = spot.section
        val sentenceCount = all.size
        mgr.onSeekLine = { targetIdx ->
            if (sentenceCount > 0) {
                val clamped = targetIdx.coerceIn(0, sentenceCount - 1)
                player?.play(uniffi.yuyue_core.Position(targetSection.toUInt(), clamped.toUInt()))
            }
        }
        mgr.onJumpToSource = {
            library.presented = bookID
            mgr.bringAppToFront()
        }
        val effRate = (player?.rate ?: 1f).toDouble().coerceAtLeast(0.5)
        val remChars = (spot.sentence until all.size).sumOf { maxOf(4, all[it].length) }
        val remSec = maxOf(1, kotlin.math.round(remChars * 0.21 / effRate).toInt())
        mgr.updatePlayback(
            nextLine = app.yuyue.caption.CaptionLiveLine(
                source = app.yuyue.caption.CaptionSourceKind.BOOK,
                bookId = bookID,
                bookTitle = detail?.summary?.title.orEmpty(),
                author = detail?.summary?.authors?.firstOrNull().orEmpty(),
                coverPath = detail?.summary?.coverPath,
                chapterTitle = detail?.toc?.lastOrNull { it.section.toInt() <= spot.section }?.title.orEmpty(),
                text = text,
                prevText = prev,
                nextText = next,
                speaker = speaker,
                seqLabel = String.format(java.util.Locale.US, "%02d / %02d", spot.sentence + 1, maxOf(1, all.size)),
                lineIndex = spot.sentence,
                totalLines = all.size,
                remainingSeconds = remSec,
            ),
            durationMs = if (durationMs > 0) durationMs else maxOf(1200.0, text.length * 210.0),
            elapsedMs = elapsedMs,
            playing = playing,
            rate = effRate,
            context = app.yuyue.YuyueApp.instance,
        )
    }

    // MARK: Moving around

    fun turn(forward: Boolean) {
        turnedByHand(pager)
        pager.turn(forward)
    }

    fun go(item: TocItem) {
        leaving()
        turnedByHand(pager)
        turnsSinceJump = 0
        val matched = tocChapters.firstOrNull {
            it.item.section == item.section &&
                it.item.anchor == item.anchor &&
                it.item.sentence == item.sentence &&
                it.title == item.title
        }
        if (matched != null) {
            pinnedTocChapterID = matched.id
            pendingPinnedTocID = matched.id
            pinnedTocOrigin = null
        }
        pager.show(item.section.toInt(), item.anchor?.let { Target.Anchor(it) } ?: Target.Start)
    }

    /** Opens the progress jump card (bringing top chrome up if needed). */
    fun openProgressJump(editing: Boolean = false) {
        if (searchShown) endSearch()
        progressJumpEditing = editing
        chromeShown = true
        progressJumpShown = true
    }

    /** Jumps directly to a 0–1 whole-book fraction using unit-weighted resolution, recording `returnTo` once. */
    fun seekToFraction(rawFraction: Double) {
        val d = detail ?: return
        val spans = d.sections.mapIndexed { idx, s ->
            ReaderProgressNav.SectionSpan(
                index = idx,
                units = s.units.toInt(),
                sentences = s.sentences.toInt(),
                isCounted = s.linear && s.kind == SectionKind.TEXT,
            )
        }
        val target = ReaderProgressNav.resolvePosition(rawFraction, spans) ?: return
        leaving()
        turnedByHand(pager)
        turnsSinceJump = 0
        pinnedTocChapterID = null
        pendingPinnedTocID = null
        pinnedTocOrigin = null
        opened = true
        pager.show(target.first, Target.Sentence(target.second, "third"))
    }

    /** Dismisses the saved return anchor without jumping back. */
    fun dismissReturn() {
        returnTo = null
        turnsSinceJump = 0
    }

    fun jump(section: Int, sentence: Int) {
        leaving()
        lastTurn = android.os.SystemClock.elapsedRealtime()
        opened = true
        pager.show(section, Target.Sentence(sentence, "third"))
    }

    /** About to jump: the place to come back to, unless one is kept already. */
    fun leaving() {
        pendingCoverageReturn = null
        turnsSinceJump = 0
        if (returnTo != null || !opened) return
        val here = pager.here() ?: return
        returnTo = here to bookPage
    }

    /** 回到第 N 页. */
    fun goBack() {
        val back = returnTo?.first ?: return
        returnTo = null
        pager.show(back.section.toInt(), Target.Sentence(back.sentence.toInt(), "third"))
    }

    /** 进度冲突: where another device stopped, how far along, and the sentence there. */
    data class Elsewhere(
        val progress: uniffi.yuyue_core.Progress,
        val here: Double,
        val text: String?,
        val chapter: String?,
    )

    private fun checkElsewhere(currentPosition: Position, hereFraction: Double) {
        val d = detail ?: return
        val latest = runCatching { core.latestProgress(bookID) }.getOrNull()
        val remote = app.yuyue.sync.ProgressSync.elsewhere(latest, currentPosition, dismissedElsewhereKey)
        if (remote == null) {
            elsewhere = null
            return
        }
        val sentences = runCatching { core.sentences(bookID, remote.position.section) }.getOrDefault(emptyList())
        val idx = remote.position.sentence.toInt()
        val excerpt = sentences.getOrNull(idx)?.trim()?.takeIf { it.isNotEmpty() }
        elsewhere = Elsewhere(
            progress = remote,
            here = hereFraction,
            text = excerpt,
            chapter = chapterTitle(d, remote.position.section.toInt()),
        )
    }

    private fun refreshAfterSync() {
        reloadNotes()
        chapterSummaries.load()
        pager.refreshColorLayers()
        val herePos = pager.here() ?: Position(section.toUInt(), sentence.toUInt())
        val mine = runCatching { core.progress(bookID) }.getOrNull()
        checkElsewhere(herePos, mine?.fraction ?: bookFraction)
    }

    /** 留在这里: dismiss the remote progress prompt until that device moves again. */
    fun dismissElsewhere() {
        elsewhere?.let { dismissedElsewhereKey = app.yuyue.sync.ProgressSync.keyOf(it.progress) }
        elsewhere = null
    }

    /** 跳过去: jump to where the other device stopped; the voice follows if playing. */
    fun jumpElsewhere() {
        val e = elsewhere ?: return
        elsewhere = null
        dismissedElsewhereKey = null
        turnedByHand(pager)
        opened = true
        val p = e.progress.position
        pager.show(p.section.toInt(), Target.Sentence(p.sentence.toInt(), "third"))
        save(p)
        if (isPlaying) player?.play(p)
    }

    val chapterTitle: String?
        get() {
            if (detail?.summary?.format == BookFormat.MARKDOWN) {
                val chapters = tocChapters
                val id = currentChapter(chapters)
                if (id != null) {
                    chapters.firstOrNull { it.id == id }?.title?.let { return it }
                }
            }
            return detail?.let { chapterTitle(it, section) }
        }

    // MARK: Notes

    fun reloadNotes(notify: Boolean = true) {
        marks = runCatching { core.marks(bookID) }.getOrDefault(emptyList())
        bookmarks = runCatching { core.bookmarks(bookID) }.getOrDefault(emptyList())
        pager.setMarks(marks)
        if (notify) library.notesChanged()
    }

    /** Highlights the selection in `style` (the last one used when null). */
    fun mark(style: MarkStyle? = null, note: String? = null): Mark? {
        val sel = selection ?: return null
        val st = style ?: lastStyle
        remember(st)
        return try {
            val m = core.addMark(bookID, sel.section.toUInt(), CoreTextPoint(sel.start.s.toUInt(), sel.start.o.toUInt()), CoreTextPoint(sel.end.s.toUInt(), sel.end.o.toUInt()), sel.text.trim(), st, note)
            selection = null
            overlappingSelectionMark = null
            pager.clearSelection()
            pager.keepShown(m.id)
            reloadNotes()
            m
        } catch (e: Exception) {
            failure = Library.message(e)
            null
        }
    }

    fun setStyle(style: MarkStyle, mark: Mark) {
        remember(style)
        run { core.setMarkStyle(bookID, mark.id, style) }
        if (openMark?.mark?.id == mark.id) marks.firstOrNull { it.id == mark.id }?.let { openMark = openMark?.copy(mark = it) }
    }

    fun setNote(note: String?, mark: Mark) {
        val cleaned = note?.trim()?.ifEmpty { null }
        val prev = mark.note
        run { core.setMarkNote(bookID, mark.id, cleaned) }
        if (openMark?.mark?.id == mark.id) marks.firstOrNull { it.id == mark.id }?.let { openMark = openMark?.copy(mark = it) }
        if (prev != null && cleaned == null) {
            show(Library.Toast(Library.Toast.Icon.Highlight, t("已清空想法"), t("原划线已保留")) {
                run { core.setMarkNote(bookID, mark.id, prev) }
                if (openMark?.mark?.id == mark.id) marks.firstOrNull { it.id == mark.id }?.let { openMark = openMark?.copy(mark = it) }
            })
        }
    }

    fun setRange(start: uniffi.yuyue_core.TextPoint, end: uniffi.yuyue_core.TextPoint, text: String, mark: Mark, rect: TextRect? = null) {
        val prevStart = mark.start
        val prevEnd = mark.end
        val prevText = mark.text
        run { core.setMarkRange(bookID, mark.id, start, end, text) }
        marks.firstOrNull { it.id == mark.id }?.let { fresh ->
            if (openMark?.mark?.id == mark.id) {
                val nx = rect?.let { it.x + it.width / 2.0 } ?: openMark?.x ?: 0.0
                val ny = rect?.y ?: openMark?.y ?: 0.0
                openMark = OpenMark(fresh, nx, ny, rect ?: openMark?.rect)
            }
            pager.setActiveMark(openMark?.mark?.id)
        }
        show(Library.Toast(Library.Toast.Icon.Check, t("已调整划线范围"), "“${text.take(16)}”") {
            run { core.setMarkRange(bookID, mark.id, prevStart, prevEnd, prevText) }
            if (openMark?.mark?.id == mark.id) marks.firstOrNull { it.id == mark.id }?.let {
                openMark = openMark?.copy(mark = it)
                pager.setActiveMark(it.id)
            }
        })
    }

    fun expandMarkToSentence(mark: Mark) {
        pager.expandMarkToSentence(mark.id)
    }

    fun adjustRange(mark: Mark) {
        jump(mark.section.toInt(), mark.start.sentence.toInt())
        openMark = null
        library.scope.launch {
            delay(240)
            val fresh = marks.firstOrNull { it.id == mark.id } ?: mark
            openMark = OpenMark(fresh, 180.0, 220.0)
            pager.setActiveMark(fresh.id, pulse = true)
            show(Library.Toast(Library.Toast.Icon.Highlight, t("拖动正文两侧圆点即可调整划线范围"), ""))
        }
    }

    fun copyQuoteAndNote(mark: Mark) {
        val title = detail?.summary?.title.orEmpty()
        val parts = mutableListOf("> ${mark.text}")
        mark.note?.takeIf { it.isNotBlank() }?.let { parts.add(it.trim()) }
        if (title.isNotEmpty()) parts.add("——《$title》")
        copyText(parts.joinToString("\n\n"))
    }

    fun deleteMark(mark: Mark) {
        if (selection != null || pager.isSelecting) pager.clearSelection()
        selection = null
        overlappingSelectionMark = null
        openMark = null
        run { core.deleteMark(bookID, mark.id) }
        show(Library.Toast(Library.Toast.Icon.Highlight, t("已删除划线"), if (mark.note == null) "“${mark.text.take(16)}”" else t("想法也一起删了"), danger = true) {
            run { core.restoreMark(bookID, mark.id) }
        })
    }

    fun deleteMarks(targets: List<Mark>) {
        if (targets.isEmpty()) return
        if (targets.size == 1) {
            deleteMark(targets[0])
            return
        }
        val ids = targets.mapTo(mutableSetOf()) { it.id }
        if (openMark?.mark?.id in ids) openMark = null
        if (overlappingSelectionMark?.id in ids) overlappingSelectionMark = null
        val refs = targets.map { MarkRef(bookID, it.id) }
        run { core.deleteMarks(refs) }
        val thoughts = targets.count { it.note != null }
        val detail = if (thoughts > 0) t("其中包含 %lld 条想法", thoughts) else t("%lld 条划线", targets.size)
        show(Library.Toast(Library.Toast.Icon.Highlight, t("已删除 %lld 条", targets.size), detail, danger = true) {
            run { core.restoreMarks(refs) }
        })
    }

    fun setMarksStyle(targets: List<Mark>, style: MarkStyle) {
        if (targets.isEmpty()) return
        remember(style)
        val refs = targets.map { MarkRef(bookID, it.id) }
        val previous = targets.map { it.id to it.style }
        run { core.setMarksStyle(refs, style) }
        openMark?.let { open ->
            marks.firstOrNull { it.id == open.mark.id }?.let { openMark = open.copy(mark = it) }
        }
        show(Library.Toast(Library.Toast.Icon.Highlight, t("已更改 %lld 条样式", targets.size), "") {
            run {
                for ((oldStyle, items) in previous.groupBy { it.second }) {
                    core.setMarksStyle(items.map { MarkRef(bookID, it.first) }, oldStyle)
                }
            }
        })
    }

    private fun remember(style: MarkStyle) {
        lastStyle = style
        Prefs.set(STYLE_KEY, style.name)
    }

    fun copySelection() {
        val text = selection?.text ?: openMark?.mark?.text ?: return
        dismissCards()
        copyText(text)
    }

    fun copyText(text: String) {
        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("", text))
        show(Library.Toast(Library.Toast.Icon.Check, t("已复制"), "“${text.take(16)}”"))
    }

    /** 从这读: reads aloud from the first selected sentence, or the highlight's. */
    fun readFrom(mark: Mark?) {
        val p = player ?: return
        val start = mark?.let { Position(it.section, it.start.sentence) } ?: selection?.let { Position(it.section.toUInt(), it.start.s.toUInt()) } ?: return
        dismissCards()
        followFrom = 0
        p.play(narratedStart(start))
    }

    fun dismissCards() {
        if (selection != null || pager.isSelecting) pager.clearSelection()
        selection = null
        overlappingSelectionMark = null
        openMark = null
        speakerPick = null
        dismissNote()
    }

    /** A note marker tapped: what it points to, shown in place (matching Apple `OpenNote`). */
    data class OpenNote(
        val note: uniffi.yuyue_core.Footnote,
        val label: String,
        val before: String,
        val target: String,
    )

    fun dismissNote() {
        noteLookupJob?.cancel()
        noteLookupJob = null
        openNote = null
    }

    /** 到注释页, leaving 回到原处 behind. */
    fun goToNotes() {
        val open = openNote ?: return
        dismissNote()
        follow(open.target)
    }

    private fun openFootnote(target: String, label: String, before: String) {
        noteLookupJob?.cancel()
        val fromSec = (pager.current?.section ?: section).coerceAtLeast(0).toUInt()
        noteLookupJob = library.scope.launch {
            val note = withContext(Dispatchers.IO) {
                runCatching { core.footnote(bookID, fromSec, target) }.getOrNull()
            }
            if (note != null) {
                if (selection != null || pager.isSelecting) pager.clearSelection()
                selection = null
                openMark = null
                lookup = null
                speakerPick = null
                openNote = OpenNote(note = note, label = label, before = before, target = target)
            } else {
                follow(target)
            }
        }
    }

    override fun bubble(line: uniffi.yuyue_core.BubbleLine, section: Int, choice: String?, x: Double, y: Double) {
        if (selection != null || pager.isSelecting) pager.clearSelection()
        selection = null
        openMark = null
        if (!choice.isNullOrEmpty()) {
            return setSpeaker(
                uniffi.yuyue_core.CastLinePick.NewCharacter(choice, uniffi.yuyue_core.CharacterGender.UNKNOWN),
                section,
                line,
            )
        }
        val pick = SpeakerPick(section.toUInt(), line, x, y)
        if (choice != null) { speakerOthers = pick; return }
        speakerPick = pick
        library.scope.launch {
            val chars = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                runCatching { core.castCharacters(bookID, section.toUInt()) }.getOrDefault(emptyList())
            }
            if (speakerPick?.line == line) speakerPick = speakerPick?.copy(characters = chars)
        }
    }

    /** Who says a line, from the reader: invalidates ONLY this line; bubbles and voices follow. */
    fun setSpeaker(choice: uniffi.yuyue_core.CastLinePick, section: Int, line: uniffi.yuyue_core.BubbleLine) {
        speakerPick = null
        speakerOthers = null
        library.scope.launch {
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                runCatching { core.castSetLineSpeaker(bookID, section.toUInt(), line.quoteIndex, choice) }
            }
            castVersion++
            cachedBubbleSection = null
            player?.speakersChanged()
            castChanged()
            app.yuyue.speech.CastScriptWorker.updated.tryEmit(bookID)
        }
    }

    /** Single-line delivery edit (utterance kind / mood / natural-language direction) from the anchored popover. */
    fun setLineDelivery(
        section: Int,
        quoteIndex: UInt,
        utteranceKind: uniffi.yuyue_core.UtteranceKind,
        mood: uniffi.yuyue_core.CastMood,
        direction: String,
    ) {
        library.scope.launch {
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                runCatching { core.castSetLineDelivery(bookID, section.toUInt(), quoteIndex, utteranceKind, mood, direction) }
            }
            castVersion++
            cachedBubbleSection = null
            player?.speakersChanged()
            castChanged()
            app.yuyue.speech.CastScriptWorker.updated.tryEmit(bookID)
        }
    }

    /** Active speaking dialogue bubble when multi-voice playback is running on a dialogue sentence. */
    val activeSpeakingBubble: uniffi.yuyue_core.BubbleLine?
        get() {
            val spot = player?.spot ?: return null
            val ver = castVersion
            val mode = cachedCastMode?.takeIf { it.first == ver }?.second
                ?: (runCatching { core.castConfig(bookID).mode }.getOrDefault(uniffi.yuyue_core.CastMode.OFF)).also {
                    cachedCastMode = ver to it
                }
            if (mode == uniffi.yuyue_core.CastMode.OFF) return null
            val sec = spot.section.coerceAtLeast(0).toUInt()
            val lines = cachedBubbleSection?.takeIf { it.first == ver && it.second == sec }?.third
                ?: runCatching { core.sectionBubbles(bookID, sec) }.getOrDefault(emptyList()).also {
                    cachedBubbleSection = Triple(ver, sec, it)
                }
            val s = spot.sentence.coerceAtLeast(0).toUInt()
            return lines.firstOrNull { it.who != null && s >= it.first && s <= it.last }
        }

    // MARK: Bookmarks

    /** The bookmark on the page showing, if any. */
    val bookmarkHere: Bookmark?
        get() {
            val layout = pager.current?.layout ?: return null
            return bookmarks.firstOrNull { it.section.toInt() == section && layout.pageOf(it.sentence.toInt()) == page }
        }

    fun toggleBookmark() {
        val here = bookmarkHere
        if (here != null) {
            deleteBookmark(here)
        } else {
            val p = pager.here() ?: return
            run { core.addBookmark(bookID, p.section, p.sentence) }
            show(Library.Toast(Library.Toast.Icon.Check, t("已添加书签"), estimatedPage(p.section.toInt(), p.sentence.toInt())?.let { t("第 %lld 页", it) } ?: ""))
        }
    }

    fun deleteBookmark(bookmark: Bookmark) {
        try {
            core.deleteBookmark(bookID, bookmark.id)
        } catch (e: Exception) {
            failure = Library.message(e)
            return
        }
        reloadNotes()
        val detail = if (bookmark.text.isEmpty()) t("这一页") else "“${bookmark.text.take(16)}”"
        show(Library.Toast(Library.Toast.Icon.Delete, t("已取消书签"), detail) {
            run { core.restoreBookmark(bookID, bookmark.id) }
        })
    }

    // MARK: Search

    /** Searches the book for `query`, a moment after the typing stops. */
    fun search() {
        searching?.cancel()
        jumpHits = false
        val q = query.trim()
        if (q.isEmpty()) {
            hits = emptyList()
            hitIndex = null
            pager.setHits(null, null)
            return
        }
        searching = library.scope.launch {
            delay(180)
            val found = withContext(Dispatchers.IO) { runCatching { core.searchBook(bookID, q) }.getOrDefault(emptyList()) }
            hits = found
            val first = found.indexOfFirst { it.section.toInt() > section || (it.section.toInt() == section && it.sentence.toInt() >= sentence) }
            showHit(if (first >= 0) first else if (found.isEmpty()) null else 0)
        }
    }

    fun showHit(index: Int?) {
        hitIndex = index
        val hit = index?.let { hits.getOrNull(it) }
        pager.setHits(query.trim(), hit)
        if (hit != null) {
            jump(hit.section.toInt(), hit.sentence.toInt())
            listenAt(hit)
        }
    }

    /** Listening: the voice goes to the hit too — in the narrator's voice from the word itself,
     *  where the recording's lay-out knows when it's said; else from the sentence's start. */
    private fun listenAt(hit: uniffi.yuyue_core.SearchHit) {
        val player = player ?: return
        if (!isPlaying) return
        var word: Double? = null
        val audio = library.recordings.audioFor(bookID)
        if (player.narrator != null && audio != null) {
            val text = runCatching { core.sentences(bookID, hit.section) }.getOrNull()?.getOrNull(hit.sentence.toInt())
            if (text != null) {
                // The nth time the match comes in the sentence, in characters.
                var from = 0
                var at = -1
                for (k in 0..hit.nth.toInt()) {
                    at = text.indexOf(hit.matched, from, ignoreCase = true)
                    if (at < 0) break
                    from = at + hit.matched.length
                }
                if (at >= 0) word = runCatching { core.audiobookWordTime(audio, hit.section, hit.sentence, text.codePointCount(0, at).toUInt()) }.getOrNull()
            }
        }
        player.play(uniffi.yuyue_core.Position(hit.section, hit.sentence), word)
    }

    fun nextHit(forward: Boolean) {
        if (hits.isEmpty()) return
        val i = hitIndex ?: if (forward) -1 else hits.size
        showHit((i + (if (forward) 1 else -1) + hits.size) % hits.size)
    }

    fun endSearch() {
        searching?.cancel()
        jumpHits = false
        searchShown = false
        query = ""
        hits = emptyList()
        hitIndex = null
        pager.setHits(null, null)
    }

    // MARK: Settings

    fun previewSpacing(value: ReaderSettings, guide: String = "") {
        pager.readerInsets = value.insets
        pager.bodyWidth = value.bodyWidth
        pager.apply(value.script(pager.geometry(), vertical = isVertical).put("spacingGuide", guide))
    }

    fun update(change: (ReaderSettings) -> ReaderSettings) {
        val new = change(settings)
        if (new == settings) return
        settings = new
        try {
            if (ownSettings) core.setBookReaderSettings(bookID, new) else core.setReaderSettings(new)
        } catch (e: Exception) {
            failure = Library.message(e)
        }
        apply(new)
    }

    /** Whether the current book is rendered in vertical-rl writing mode. */
    val isVertical: Boolean get() = resolvesVertical(settings.writing, detail)

    /** Effective layout mode: vertical writing always uses single-column paginated layout while
     *  keeping the user's saved horizontal `settings.mode` untouched. */
    val effectiveMode: LayoutMode get() = if (isVertical) LayoutMode.PAGINATED else autoLayout ?: settings.mode

    /** A Chinese book, which 简繁 can be shown for. */
    val isChinese: Boolean get() = detail?.summary?.language?.startsWith("zh") == true

    fun changeScript(to: uniffi.yuyue_core.Script?) {
        if (to == script) return
        script = to
        runCatching { core.setBookScript(bookID, to) }
        // The pages, the voice, the chapter titles and the search all go through it.
        detail = runCatching { core.book(bookID) }.getOrNull() ?: detail
        reloadBookText()
    }

    /** 只用于这本书: the book keeps its own settings from now on, or goes back to the shared ones. */
    fun setOwn(on: Boolean) {
        if (on == ownSettings) return
        ownSettings = on
        runCatching { core.setBookReaderSettings(bookID, if (on) settings else null) }
        if (!on) runCatching { core.readerSettings() }.getOrNull()?.takeIf { it != settings }?.let { settings = it; apply(it) }
    }

    fun newPaper(): uniffi.yuyue_core.CustomPaper = Papers.newDraft(settings)

    /** 复制一张: straight onto the shelf of papers, named 豆沙绿 2 and so on, and on the page. */
    fun duplicatePaper(mine: uniffi.yuyue_core.CustomPaper) {
        Papers.duplicate(mine)?.let { choose(it) }
    }

    /** 删除, with 撤销 for a few seconds. */
    fun deletePaper(mine: uniffi.yuyue_core.CustomPaper) {
        val wasOn = PaperAppearance.resolve(settings).custom?.id == mine.id || settings.customPaper == mine.id
        if (settings.customPaper == mine.id) update { it.copy(customPaper = null) }
        PaperAppearance.forget(mine.id)
        Papers.delete(mine.id)
        show(Library.Toast(Library.Toast.Icon.Delete, app.yuyue.t("已删除“%@”", mine.name), "", danger = true) {
            Papers.restore(mine.id)
            if (wasOn) choose(mine)
        })
    }

    fun choose(mine: uniffi.yuyue_core.CustomPaper) {
        PaperAppearance.pick(mine, settings) { update(it) }
    }

    /** The paper the page and the controls over it are drawn on. */
    val paperTokens: app.yuyue.design.YYPaper get() = if (EInk.on) EInk.paper else (previewing ?: PaperAppearance.resolve(settings).tokens)

    /** 调纸 being set: the page and the controls on `draft` until it is done or cancelled (null). */
    fun previewPaper(draft: uniffi.yuyue_core.CustomPaper?) {
        if (draft == null) {
            if (previewing == null) return
            previewing = null
            apply(settings)
            return
        }
        previewing = customTokens(draft)
        val bgURL = Papers.imageURL(draft)
        pager.apply(settings.script(pager.geometry(), vertical = isVertical).apply {
            put("paper", uniffi.yuyue_core.paperColors(draft).preset.tokens.id)
            put("paperStyle", uniffi.yuyue_core.paperStyle(draft))
            put("texture", draft.texture.css ?: JSONObject.NULL)
            put("bgImage", bgURL ?: JSONObject.NULL)
            put("bgImageMode", if (bgURL != null) (draft.bgImageMode ?: uniffi.yuyue_core.PaperImageMode.COVER).css else JSONObject.NULL)
            put("bgImageOpacity", if (bgURL != null) (draft.bgImageOpacity ?: 1.0) else JSONObject.NULL)
        })
    }

    /** Global 简繁 default changed: reload only when this book's effective script actually changed. */
    fun defaultScriptChanged() {
        val current = ScriptSettings.version
        if (current == appliedScriptVersion) return
        appliedScriptVersion = current
        val next = runCatching { core.bookScript(bookID) }.getOrNull()
        if (next == script) return
        script = next
        detail = runCatching { core.book(bookID) }.getOrNull() ?: detail
        reloadBookText()
        if (query.isNotEmpty()) search()
    }

    /** 我的纸 changed: the page on one takes its new colours. */
    fun papersChanged() {
        if (previewing != null) return
        if (pager.width <= 0 || pager.height <= 0) {
            pager.background = paperTokens.bg.toArgb()
            pager.ink = paperTokens.ink.toArgb()
            pager.accent = paperTokens.accent.toArgb()
            return
        }
        apply(settings)
    }

    private fun apply(s: ReaderSettings) {
        val vertical = resolvesVertical(s.writing, detail)
        val effMode = if (vertical) LayoutMode.PAGINATED else autoLayout ?: s.mode
        val anchor = if (pager.mode != effMode) pager.here() ?: Position(section.toUInt(), sentence.toUInt()) else null
        pager.fontSize = s.fontSize
        pager.readerInsets = s.insets
        pager.bodyWidth = s.bodyWidth
        pager.isVertical = vertical
        val modeChanged = pager.mode != effMode
        pager.mode = effMode
        if (modeChanged) barsAway(false)
        pager.background = paperTokens.bg.toArgb()
        pager.ink = paperTokens.ink.toArgb()
        pager.accent = paperTokens.accent.toArgb()
        applyImmersive()
        val g = pager.geometry()
        pager.recordGeometry(g)
        if (anchor != null) {
            pager.open(anchor.section.toInt(), Target.Sentence(anchor.sentence.toInt()), forceReload = true)
        } else pager.apply(s.copy(mode = effMode).script(g, vertical = vertical))
    }

    // MARK: Where the reader is

    internal fun progressCache(): ProgressCache? {
        val d = detail ?: return null
        cachedProgress?.let { if (it.detail === d) return it }
        val sections = d.sections
        val prefix = DoubleArray(sections.size + 1)
        var total = 0.0
        for (i in sections.indices) {
            prefix[i] = total
            val s = sections[i]
            if (s.linear && s.kind == SectionKind.TEXT) total += s.units.toDouble()
        }
        prefix[sections.size] = total

        fun fastFraction(sec: Int, sent: Int): Double {
            if (total <= 0.0) return 0.0
            val idx = sec.coerceIn(0, sections.size)
            var before = prefix[idx]
            val cur = sections.getOrNull(sec)
            if (cur != null && cur.linear && cur.kind == SectionKind.TEXT) {
                before += cur.units.toDouble() * sent / maxOf(1u, cur.sentences).toDouble()
            }
            return (before / total).coerceIn(0.0, 1.0)
        }

        var items = d.toc
        if (items.isEmpty()) {
            items = sections.mapIndexedNotNull { i, s ->
                if (!s.linear || s.kind != SectionKind.TEXT || s.continued) null
                else TocItem(s.title ?: t("第 %lld 节", i + 1), 0u, i.toUInt(), null, null)
            }
        }
        val tocList = ArrayList<TocChapter>(items.size)
        for (i in items.indices) {
            val item = items[i]
            val start = item.section.toInt()
            var end = sections.size
            for (j in i + 1 until items.size) {
                val nextSec = items[j].section.toInt()
                if (nextSec > start) {
                    end = nextSec
                    break
                }
            }
            val range = start until maxOf(start + 1, end)
            var anySection = false
            var allBoilerplate = true
            for (sIdx in range) {
                val kind = sections.getOrNull(sIdx)?.kind ?: continue
                anySection = true
                if (kind != SectionKind.BOILERPLATE) {
                    allBoilerplate = false
                    break
                }
            }
            tocList.add(TocChapter(i, item.title, item.depth.toInt(), item, range, anySection && allBoilerplate))
        }
        val mainChapters = tocList.filterNot { it.isBoilerplate }
        val navigable = mainChapters.ifEmpty { tocList }
        val starts = DoubleArray(navigable.size) { idx ->
            val c = navigable[idx]
            fastFraction(c.item.section.toInt(), c.item.sentence?.toInt() ?: 0)
        }
        val spans = ArrayList<ReaderProgressNav.ChapterSpan>(navigable.size)
        for (idx in navigable.indices) {
            val c = navigable[idx]
            val st = starts[idx]
            val en = if (idx + 1 < navigable.size) maxOf(st, starts[idx + 1]) else 1.0
            spans.add(ReaderProgressNav.ChapterSpan(c.id, c.title, st, en))
        }
        val segments = ReaderProgressNav.buildSegments(spans)
        return ProgressCache(d, prefix, total, tocList, navigable, starts, segments).also { cachedProgress = it }
    }

    /** 0–1 through the main text at a sentence, as the core counts it. */
    fun fraction(section: Int, sentence: Int): Double {
        val cache = progressCache() ?: return 0.0
        if (cache.totalUnits <= 0.0) return 0.0
        val sections = cache.detail.sections
        val idx = section.coerceIn(0, sections.size)
        var before = cache.prefix[idx]
        val cur = sections.getOrNull(section)
        if (cur != null && cur.linear && cur.kind == SectionKind.TEXT) {
            before += cur.units.toDouble() * sentence / maxOf(1u, cur.sentences).toDouble()
        }
        return (before / cache.totalUnits).coerceIn(0.0, 1.0)
    }

    val bookFraction: Double get() = fraction(section, sentence)

    /** 0–1 through the book with smooth page-level interpolation for paginated chapters with very few sentences. */
    val livePageFraction: Double
        get() {
            if (effectiveMode == LayoutMode.PAGINATED && pageCount > 1 && sentenceCount <= 1) {
                val cache = progressCache() ?: return bookFraction
                if (cache.totalUnits <= 0.0) return 0.0
                val idx = section.coerceIn(0, cache.detail.sections.size)
                var before = cache.prefix[idx]
                cache.detail.sections.getOrNull(section)?.let { s ->
                    if (s.linear && s.kind == SectionKind.TEXT) {
                        before += s.units.toDouble() * page.toDouble() / pageCount.toDouble()
                    }
                }
                return (before / cache.totalUnits).coerceIn(0.0, 1.0)
            }
            return bookFraction
        }

    /** Sentences in the current section. */
    val sentenceCount: Int get() = detail?.sections?.getOrNull(section)?.sentences?.toInt() ?: 0

    /** Minutes to read a section at the core's pace (300 characters a minute). */
    fun minutes(section: Int): Int {
        val s = detail?.sections?.getOrNull(section) ?: return 0
        return maxOf(1, (s.units.toDouble() / 300).roundToInt())
    }

    val chapterMinutesLeft: Int
        get() {
            val n = maxOf(1, sentenceCount)
            return maxOf(1, (minutes(section).toDouble() * (n - sentence) / n).roundToInt())
        }

    /** 0–1 through the current chapter, matching the progress bar on the reading capsule. */
    val chapterProgress: Double
        get() = when {
            effectiveMode == LayoutMode.PAGINATED && pageCount > 1 && sentenceCount <= 1 ->
                minOf(1.0, (page + 1).toDouble() / pageCount)
            sentenceCount > 0 -> minOf(1.0, (sentence + 1).toDouble() / sentenceCount)
            pageCount > 0 -> minOf(1.0, (page + 1).toDouble() / pageCount)
            else -> 0.0
        }

    /** The capsule's second line: `本章 57% · 还剩 3 分钟`, matching the chapter progress bar. */
    val capsuleNote: String
        get() {
            val pct = (chapterProgress * 100).roundToInt()
            return if (detail?.summary?.format == BookFormat.PODCAST) {
                t("本集 %lld%% · 还剩 %lld 分钟", pct, chapterMinutesLeft)
            } else {
                t("本章 %lld%% · 还剩 %lld 分钟", pct, chapterMinutesLeft)
            }
        }

    private fun recordSectionPageSample(sec: Int, layoutPageCount: Int) {
        val effLineHeight = settings.lineHeight ?: paperTokens.text.lineHeight.toDouble()
        val sig = "${(settings.fontSize * 10.0).roundToInt()}|${(effLineHeight * 100.0).roundToInt()}|${(settings.bodyWidth * 100.0).roundToInt()}|${effectiveMode}|$isVertical|$activeColumns|${activeSideMargin.roundToInt()}|${activePageWidth.roundToInt()}x${activePageHeight.roundToInt()}|${settings.paper}|$bubbles"
        if (sig != sectionPageSampleSignature) {
            sectionPageSampleSignature = sig
            if (sectionPageSamples.isNotEmpty()) sectionPageSamples = emptyMap()
        }
        val s = detail?.sections?.getOrNull(sec) ?: return
        if (!s.linear || s.kind != SectionKind.TEXT || s.units == 0u || layoutPageCount <= 0) return
        val sample = SectionPageSample(units = s.units, pageCount = layoutPageCount.toUInt())
        if (sectionPageSamples[sec] != sample) {
            sectionPageSamples = sectionPageSamples + (sec to sample)
        }
    }

    /** Stable whole-book page estimate computed by `yuyue-core`. */
    val bookPageEstimateResult: BookPageEstimate
        get() {
            val cache = progressCache()
            val totalUnits = (cache?.totalUnits ?: 0.0).coerceAtLeast(0.0).toLong().toULong()
            val totalReadMinutes = detail?.summary?.readMinutes ?: 0u
            val effLineHeight = settings.lineHeight ?: paperTokens.text.lineHeight.toDouble()
            val density = context.resources.displayMetrics.density.toDouble().coerceAtLeast(1.0)
            val vw = if (activePageWidth > 0.0) activePageWidth else pager.width.toDouble() / density
            val vh = if (activePageHeight > 0.0) activePageHeight else pager.height.toDouble() / density
            return bookPageEstimate(
                totalUnits = totalUnits,
                bookFraction = livePageFraction,
                totalReadMinutes = totalReadMinutes,
                fontSize = settings.fontSize,
                lineHeight = effLineHeight,
                viewportWidth = vw,
                viewportHeight = vh,
                sideMargin = activeSideMargin,
                columns = maxOf(1, activeColumns).toUInt(),
                samples = sectionPageSamples.values.toList(),
            )
        }

    /** The page in the whole book for any `(section, sentence)` using the calibrated whole-book scale. */
    fun estimatedPage(section: Int, sentence: Int): Int? {
        val cache = progressCache() ?: return null
        if (cache.totalUnits <= 0.0) return null
        return ReaderProgressNav.estimatedPage(fraction(section, sentence), totalEstimatedPages)
    }

    val bookPage: Int?
        get() {
            val cache = progressCache() ?: return null
            if (cache.totalUnits <= 0.0) return null
            return bookPageEstimateResult.currentPage.toInt()
        }

    /** Quiet reading footer progress string respecting the user's chosen `ReaderFooterMode`. */
    fun footerProgressText(mode: ReaderFooterMode): String {
        if (isPodcast) return capsuleNote
        val est = bookPageEstimateResult
        val pct = (livePageFraction.coerceIn(0.0, 1.0) * 100.0).roundToInt()
        return when (mode) {
            ReaderFooterMode.BookPage -> t("第 %lld / %lld 页 · %lld%%", est.currentPage.toInt(), est.totalPages.toInt(), pct)
            ReaderFooterMode.ChapterRemain -> capsuleNote
            ReaderFooterMode.BookRemain -> {
                val rem = est.remainingMinutes.toInt()
                if (rem > 0) {
                    val h = rem / 60
                    val m = rem % 60
                    val dur = when {
                        h == 0 -> t("%lld 分钟", m)
                        m == 0 -> t("%lld 小时", h)
                        else -> t("%lld 小时 %lld 分", h, m)
                    }
                    t("%lld%% · 全书剩 %@", pct, dur)
                } else {
                    t("%lld%% · 已读完", pct)
                }
            }
        }
    }

    /** "第三回 · 第 3 页". */
    fun place(section: Int, sentence: Int): String =
        listOfNotNull(detail?.let { chapterTitle(it, section) }, estimatedPage(section, sentence)?.let { t("第 %lld 页", it) }).joinToString(" · ")

    // MARK: Time

    /** Listening counts at the spoken location, even when the reader stays on one page. */
    fun tick() {
        val now = android.os.SystemClock.elapsedRealtime()
        val seconds = (now - since) / 1000
        if (seconds <= 0) return
        since += seconds * 1000
        val spoken = listeningSection
        if (seconds >= 3600 || (spoken == null && now - lastTurn >= 300_000)) return
        val read = if (spoken == null) seconds.toUInt() else 0u
        val listen = if (spoken == null) 0u else seconds.toUInt()
        val sec = (spoken ?: section).toUInt()
        val day = LocalDate.now().toString()
        library.scope.launch(Dispatchers.IO) {
            runCatching { core.addTime(bookID, sec, read, listen, day) }
        }
    }

    // MARK: Progress

    private fun save(p: Position) {
        if (closed) return
        val sec = p.section.toInt()
        if (sec > furthestSection) furthestSection = sec
        if (p == saved && !dirtyProgress) return
        saved = p
        RestReminderManager.recordActivity()
        dirtyProgress = true
        if (saving != null) return
        saving = library.scope.launch {
            delay(300)
            saving = null
            if (!closed && dirtyProgress) {
                saved?.let(::writeAsync)
            }
        }
    }

    fun flush(refreshShelf: Boolean = false, sync: Boolean = false) {
        saving?.cancel()
        saving = null
        val pending = saved?.takeIf { dirtyProgress }
        if (pending != null) {
            if (sync) {
                writeJob?.cancel()
                writeJob = null
                dirtyProgress = false
                try {
                    synchronized(saveLock) {
                        core.saveProgress(bookID, pending)
                    }
                    shelfNeedsRefresh = true
                } catch (e: Exception) {
                    failure = Library.message(e)
                }
                if (refreshShelf || library.presented != bookID || infoShown) refreshShelfAfterReading()
                return
            }
            shelfNeedsRefresh = true
            val needsReload = refreshShelf || library.presented != bookID || infoShown
            if (needsReload) shelfNeedsRefresh = false
            writeAsync(pending, reloadAfter = needsReload)
            return
        }
        if (refreshShelf) refreshShelfAfterReading()
    }

    private fun writeAsync(p: Position, reloadAfter: Boolean = false) {
        val prev = writeJob
        writeJob = library.scope.launch {
            prev?.join()
            if (closed || saved != p) return@launch
            val err = withContext(Dispatchers.IO) {
                try {
                    synchronized(saveLock) {
                        if (closed || saved != p) return@withContext null
                        core.saveProgress(bookID, p)
                    }
                    null
                } catch (e: Exception) {
                    Library.message(e)
                }
            }
            if (closed) return@launch
            if (err != null) {
                failure = err
            } else {
                if (saved == p) dirtyProgress = false
                shelfNeedsRefresh = true
            }
            if (reloadAfter || library.presented != bookID || infoShown) refreshShelfAfterReading()
        }
    }

    /** The shelf stays composed under the reader. Reload it once when it becomes visible. */
    private fun refreshShelfAfterReading() {
        if (!shelfNeedsRefresh) return
        shelfNeedsRefresh = false
        library.reload()
    }

    // MARK: 有声书

    private fun loadGuide() {
        player?.guide = library.recordings.guide(bookID)
        guideVersion++
        unreadShown = false
        showUnread()
    }

    /** The sentences the recording doesn't read, a shade lighter, while it reads. */
    private fun showUnread() {
        val g = player?.guide?.takeIf { player.narrator != null }
        if ((g != null) == unreadShown) return
        unreadShown = g != null
        pager.setUnread(g?.sections?.associateWith { g.unread(it) }?.filterValues { it.isNotEmpty() } ?: emptyMap())
    }

    /** The chapter on the page is only followed as a whole while the recording reads it. */
    val chapterOnlyHere: Boolean
        get() {
            guideVersion
            val p = player ?: return false
            if (p.narrator == null || p.state == app.yuyue.speech.Player.State.Stopped) return false
            return p.guide?.chapterOnly(section) == true
        }

    /** 这一段对得不太准: `(section, firstSentence, count)` while the narrator reads an unsure stretch. */
    data class Flag(val section: Int, val first: Int, val last: Int, val number: Int, val total: Int) {
        val count: Int get() = last - first + 1
        val key: String get() = "$section:$first"
    }

    private fun checkFlag(spot: app.yuyue.speech.Player.Spot) {
        val p = player
        val g = p?.guide
        if (p?.narrator == null || g == null || g.chapterOnly(spot.section) || g.grade(spot.section, spot.sentence) != uniffi.yuyue_core.SyncBy.SPREAD) {
            pager.clearFlag()
            if (narrationFlag != null) narrationFlag = null
            return
        }
        val first = g.stretchStart(spot.section, spot.sentence)
        var last = spot.sentence
        while (g.grade(spot.section, last + 1) == uniffi.yuyue_core.SyncBy.SPREAD) last++
        pager.setFlag(spot.section, first, last)
        // Count SPREAD stretches across the book for "第 m / n 处".
        var total = 0
        var num = 1
        for (sec in g.sections.sorted()) {
            if (g.chapterOnly(sec)) continue
            var prevSpread = false
            var s = 0
            val maxS = (library.recordings.timings(bookID)?.keys?.filter { it.first == sec }?.maxOfOrNull { it.second } ?: -1)
            while (s <= maxS) {
                val sp = g.grade(sec, s) == uniffi.yuyue_core.SyncBy.SPREAD
                if (sp && !prevSpread) {
                    total++
                    if (sec == spot.section && s == first) num = total
                }
                prevSpread = sp
                s++
            }
        }
        val f = Flag(spot.section, first, last, num, maxOf(1, total))
        narrationFlag = if (f.key in flagsLetBe) null else f
    }

    fun letFlagBe() {
        val f = narrationFlag ?: return
        flagsLetBe += f.key
        narrationFlag = null
    }

    fun adjustFlag() {
        val f = narrationFlag ?: return
        player?.pause()
        adjustingSentence = f.section to f.first
    }

    /** 校准一句: opens `TimingAdjustSheet` at the current or first timed sentence of this chapter. */
    fun calibrateChapter(): Boolean {
        val times = library.recordings.timings(bookID) ?: return false
        val inChapter = times.keys.filter { it.first == section }.map { it.second }.sorted()
        val first = inChapter.firstOrNull { it >= sentence } ?: inChapter.firstOrNull() ?: return false
        player?.pause()
        adjustingSentence = section to first
        return true
    }

    /** A sentence in a stretch not sure sentence by sentence starts from the stretch's first. */
    private fun narratedStart(p: Position): Position {
        val g = player?.guide?.takeIf { player.narrator != null } ?: return p
        return Position(p.section, g.stretchStart(p.section.toInt(), p.sentence.toInt()).toUInt())
    }

    /** On opening the book: whether its recording is missing here and a Mac nearby has it. */
    fun lookForRecording() {
        val pair = runCatching { core.listeningPairs() }.getOrNull()?.firstOrNull { it.book == bookID } ?: return
        val here = runCatching { core.audioRecording(pair.recording) }.getOrNull()?.files?.all { java.io.File(it.path).isFile } ?: false
        if (here) return
        missingRecording = pair.recording
        library.scope.launch {
            repeat(6) {
                if (recordingOffer != null) return@launch
                recordingOffer = library.recordingFetch.offer(pair.recording)
                if (recordingOffer == null) kotlinx.coroutines.delay(5000)
            }
        }
    }

    val capsuleAlert: CapsuleAlert?
        get() {
            val id = missingRecording
            val offer = recordingOffer
            if (id != null && offer != null) {
                val fetch = library.recordingFetch
                fetch.taking[id]?.let { return CapsuleAlert(null, t("正在从 %@ 传 · %lld%%", offer.device, (it * 100).toLong())) {} }
                return CapsuleAlert(null, fetch.problem[id] ?: t("%@ 上有这本的录音 · 传过来", offer.device)) { fetch.take(id, offer) }
            }
            val p = player ?: return null
            if (p.narrator == null) return null
            p.extraPlaying?.let { e ->
                val what = when (e.place) { uniffi.yuyue_core.ExtraPlace.HEAD -> t("片头"); uniffi.yuyue_core.ExtraPlace.TAIL -> t("片尾"); else -> t("非正文片段") }
                return CapsuleAlert("$what · ${app.yuyue.speech.AudiobookPlayer.clock(e.t1 - e.t0)}", t("跳过")) { p.skipExtra() }
            }
            val h = p.skippedHead ?: return null
            if (p.state != app.yuyue.speech.Player.State.Playing && p.state != app.yuyue.speech.Player.State.Loading) return null
            return CapsuleAlert(null, t("跳过了片头 %@ · 点这里听", app.yuyue.speech.AudiobookPlayer.clock(h.t1 - h.t0))) { p.playHead() }
        }

    private fun rememberSleep(from: app.yuyue.speech.Player.Spot) {
        Prefs.set(sleepKey, "${from.section},${from.sentence},${System.currentTimeMillis()}")
    }

    /** Listened on since (the offer showing or not): nothing to ask, now or next time. */
    private fun sleepHeard() {
        if (sleepReturn != null) sleepReturn = null
        if (Prefs.string(sleepKey).isNotEmpty()) Prefs.set(sleepKey, "")
    }

    private fun offerSleepReturn() {
        val v = Prefs.string(sleepKey).split(",").mapNotNull { it.toLongOrNull() }
        if (v.size != 3 || System.currentTimeMillis() - v[2] > 7 * 86_400_000L) return
        val spot = app.yuyue.speech.Player.Spot(v[0].toInt(), v[1].toInt())
        val title = runCatching { detail?.sections?.getOrNull(spot.section)?.title }.getOrNull() ?: chapterTitle ?: ""
        sleepReturn = SleepReturn(spot, SleepReturn.short(title), t("第 %lld 句", spot.sentence + 1), v[2])
    }

    fun answerSleepReturn(go: Boolean) {
        val r = sleepReturn
        sleepReturn = null
        if (go && r != null) {
            pager.show(r.spot.section, Target.Sentence(r.spot.sentence, "third"))
            player?.play(r.spot.position)
            player?.pause()
        }
        sleepReturn = null
        Prefs.set(sleepKey, "")
    }

    private val sleepKey get() = "sleepFrom.$bookID"

    fun close() {
        if (closed) return
        closed = true
        autoPage.stop()
        wordLookupJob?.cancel()
        noteLookupJob?.cancel()
        selectionContextJob?.cancel()
        guideWatch.cancel()
        polishWatch.cancel()
        dramaWatch.cancel()
        syncWatch.cancel()
        if (ImmersivePrefs.quiet) DoNotDisturb.set(context, false)
        flushReadCoverage()
        revisionWarmJob?.cancel()
        revisionWarmJob = null
        chapterSummaries.close()
        tick()
        flush(refreshShelf = true, sync = true)
        library.sync.pushIfDirty()
        player?.close()
        setListening(false)
        pager.close()
    }

    // MARK: Helpers

    fun show(t: Library.Toast) {
        toast = t
        toastJob?.cancel()
        toastJob = library.scope.launch {
            delay(t.lifetime)
            if (toast?.id == t.id) toast = null
        }
    }

    fun undoToast() {
        val t = toast ?: return
        toast = null
        t.undo?.invoke()
    }

    private inline fun run(work: () -> Unit) {
        try {
            work()
        } catch (e: Exception) {
            failure = Library.message(e)
        }
        reloadNotes()
    }

    // MARK: ReaderPager.Listener

    override fun chapterSummaryAction(action: String, section: Int) {
        chapterSummaries.handleWebAction(action, section)
    }

    override fun visibleSpans(spans: List<uniffi.yuyue_core.TextSpan>, section: Int) {
        if (companionReturnSpot != null || spans.isEmpty()) return
        if (section != pager.current?.section) return
        pendingCoverageReturn?.let { target ->
            if (section.toUInt() != target.section || spans.none { target.sentence in it.start.sentence..it.end.sentence }) return
            pendingCoverageReturn = null
        }
        val rev = textRevisionDigest
        if (rev != null) {
            val expectedEpoch = textRevisionEpoch.get()
            library.scope.launch {
                val generation = withContext(Dispatchers.IO) {
                    if (textRevisionEpoch.get() != expectedEpoch) null
                    else runCatching { core.readCoverageGeneration(bookID, rev) }.getOrNull()
                } ?: return@launch
                if (textRevisionEpoch.get() == expectedEpoch) {
                    enqueueReadSpans(spans, generation)
                }
            }
        } else {
            if (deferredReadSpans.size < 128) deferredReadSpans.addAll(spans)
            warmTextRevisionIfNeeded()
        }
    }

    override fun loadFailed(message: String) {
        failure = message
    }

    override fun moved(pager: ReaderPager) {
        if (closed) return
        val cur = pager.current ?: return
        if (!cur.isReady) return
        val layout = cur.layout ?: return
        if (section != cur.section) {
            flushReadCoverage()
            tick()
            if (bubbles) {
                cur.section?.let { sec ->
                    app.yuyue.speech.CastScriptWorker.ensureAttributed(core, bookID, sec, prefetchNext = false)
                }
            }
            // Only force bars back when the new chapter cannot scroll continuously.
            if (effectiveMode != LayoutMode.SCROLLED || !pager.hasAnyContinuousNeighbor) {
                barsAway(false)
            }
        }
        if (section != cur.section || page != cur.page || pageCount != layout.pageCount) autoPage.reset()
        section = cur.section ?: 0
        if (section > furthestSection) furthestSection = section
        page = cur.page
        pageCount = layout.pageCount
        val density = context.resources.displayMetrics.density.toDouble().coerceAtLeast(1.0)
        activePageWidth = if (layout.pageWidth > 0.0) layout.pageWidth else pager.width.toDouble() / density
        activePageHeight = if (layout.pageHeight > 0.0) layout.pageHeight else pager.height.toDouble() / density
        recordSectionPageSample(section, layout.pageCount)
        val pendingPin = pendingPinnedTocID
        if (pendingPin != null) {
            pinnedTocChapterID = pendingPin
            pinnedTocOrigin = section to page
            pendingPinnedTocID = null
        } else {
            val origin = pinnedTocOrigin
            if (origin != null && (origin.first != section || origin.second != page)) {
                pinnedTocChapterID = null
                pinnedTocOrigin = null
            }
        }
        val activeSpot = player?.spot?.takeIf {
            it.section == section && ((isPlaying && following) || (player.state == app.yuyue.speech.Player.State.Paused && isOnScreen(it)))
        }
        val p = activeSpot?.position ?: pager.here() ?: return
        if (opened) {
            save(p)
            RestReminderManager.recordActivity()
        } else {
            opened = true
            saved = p
        }
        sentence = p.sentence.toInt()
    }

    override fun pageTouch(down: Boolean) = autoPage.touch(down)

    override fun pageResizing() = autoPage.reset()

    override fun turnedByHand(pager: ReaderPager) {
        autoPage.reset()
        RestReminderManager.recordActivity()
        pendingCoverageReturn = null
        lastTurn = android.os.SystemClock.elapsedRealtime()
        followFrom = System.currentTimeMillis() + 8000
        chromeShown = false
        progressJumpShown = false
        dismissCards()
        if (elsewhere != null) dismissElsewhere()
        player?.let { p ->
            val spot = p.spot
            if (p.state == app.yuyue.speech.Player.State.Paused && spot != null && !isOnScreen(spot)) {
                p.stop()
            }
        }
        if (returnTo != null && ++turnsSinceJump >= 3) returnTo = null
        if (jumpHits && !searchShown && ++jumpHitTurns >= 3) {
            jumpHits = false
            pager.setHits(null, null)
        }
    }

    fun launchLookupWord(word: org.json.JSONObject) {
        wordLookupJob?.cancel()
        wordLookupJob = library.scope.launch { look(word) }
    }

    fun launchLookupSelection(sel: TextSelection) {
        wordLookupJob?.cancel()
        wordLookupJob = library.scope.launch { lookUpSelection(sel) }
    }

    fun launchLookupMark(open: OpenMark) {
        wordLookupJob?.cancel()
        wordLookupJob = library.scope.launch { lookUpMark(open) }
    }

    override fun tapped(m: ReaderMessage) {
        wordLookupJob?.cancel()
        noteLookupJob?.cancel()
        if (selection != null) return dismissCards()
        val tappedWord = m.word?.takeIf { m.link == null && it.optString("text").isNotEmpty() }
        if (openMark != null) {
            val tappedId = m.mark
            if (tappedId != null && tappedId != openMark?.mark?.id) {
                marks.firstOrNull { it.id == tappedId }?.let {
                    openNote = null
                    openMark = OpenMark(it, m.x ?: 0.0, m.y ?: 0.0, word = tappedWord)
                    return
                }
            }
            return dismissCards()
        }
        if (lookup != null) {
            val w = m.word
            val tappedStart = w?.optJSONObject("start")?.let(TextPoint::fromJson)
            val tappedEnd = w?.optJSONObject("end")?.let(TextPoint::fromJson)
            val action = WordLookup.resolveTap(
                current = lookup,
                section = section,
                tappedStart = tappedStart,
                tappedEnd = tappedEnd,
                hasWord = w != null && w.optString("text").isNotEmpty(),
                hasLink = m.link != null,
                hasMark = m.mark != null,
            )
            if (action == WordLookup.TapAction.LOOK_UP && w != null) {
                wordLookupJob = library.scope.launch { look(w) }
                return
            }
            return closeLookup()
        }
        if (openNote != null && m.link == null) {
            openNote = null
            return
        }
        if (progressJumpShown) {
            progressJumpShown = false
            return
        }
        if (chromeShown) {
            chromeShown = false
            return
        }
        // Make the centre a reliable pause target even with tap-to-translate or sentence playback.
        if (autoPage.mode == AutoPage.Mode.Running && m.link == null && m.mark == null && m.image == null) {
            val x = m.x
            val y = m.y
            val width = m.width
            val height = m.height
            if (x != null && y != null && width != null && height != null &&
                x in width * 0.3..width * 0.7 && y in height * 0.3..height * 0.7
            ) return autoPage.show()
        }
        m.mark?.let { id -> marks.firstOrNull { it.id == id }?.let { openNote = null; openMark = OpenMark(it, m.x ?: 0.0, m.y ?: 0.0, word = tappedWord); return } }
        m.word?.takeIf { m.link == null }?.let { w ->
            wordLookupJob = library.scope.launch { look(w) }
            return
        }
        m.link?.let { link ->
            val target = link.optString("target").takeIf { it.isNotEmpty() }
            if (target != null) {
                val note = link.optJSONObject("note")
                if (note != null) {
                    openFootnote(
                        target = target,
                        label = note.optString("label", ""),
                        before = note.optString("before", ""),
                    )
                    return
                }
                return follow(target)
            }
            link.optString("external").takeIf { it.isNotEmpty() }?.let { url ->
                if (url.startsWith("http") || url.startsWith("mailto")) {
                    runCatching { context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(url)).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)) }
                }
                return
            }
        }
        m.image?.takeIf { it.src.isNotBlank() }?.let { img ->
            openImage = img
            return
        }
        // In step-by-sentence mode, tapping any sentence jumps to it and plays immediately.
        // Tapping empty margins or the very top/bottom edge still opens chrome / turns pages.
        val tappedSentence = m.sentence
        if (stepMode && player != null && tappedSentence != null) {
            val h = m.height ?: 0.0
            val y = m.y ?: 0.0
            val inEdgeChromeZone = h > 0.0 && (y < h * 0.09 || y > h * 0.91)
            if (!inEdgeChromeZone) {
                readFromSentence(section, tappedSentence)
                return
            }
        }
        val w = m.width ?: return
        val x = m.x ?: return
        val h = m.height ?: 0.0
        val y = m.y ?: 0.0
        if (effectiveMode == LayoutMode.SCROLLED) {
            toggleChrome()
            return
        }
        // 点哪里翻页: outer zones turn pages according to user's tap-turn preference; center toggles controls.
        when (PageTurnPrefs.tapZone.action(x, y, w, h, rtl = isVertical, swapHorizontal = PageTurnPrefs.tapSwap)) {
            TapTurnAction.PREV -> turn(false)
            TapTurnAction.NEXT -> turn(true)
            TapTurnAction.MENU -> toggleChrome()
        }
    }

    fun applyChapterMetaPreference() {
        pager.apply(JSONObject().put("hideChapterMeta", ImmersivePrefs.hidesChapterMeta))
    }

    override fun onChromeFallbackTap() {
        if (selection != null || openMark != null || lookup != null || openNote != null) {
            dismissCards()
            return
        }
        toggleChrome()
    }

    private fun toggleChrome() {
        if (autoPage.mode == AutoPage.Mode.Running) return autoPage.show()
        chromeShown = !chromeShown
        barsAway = false
    }

    override fun barsAway(away: Boolean) {
        if (searchShown || away == barsAway) return
        barsAway = away
        if (away) {
            chromeShown = false
        }
    }

    private fun follow(target: String) {
        val parts = target.split('#', limit = 2)
        val s = parts[0].toIntOrNull() ?: return
        val count = detail?.sections?.size ?: return
        if (s !in 0 until count) return
        dismissNote()
        leaving()
        val savedReturn = returnTo
        turnedByHand(pager)
        if (savedReturn != null && returnTo === savedReturn) turnsSinceJump = 0
        pager.show(s, if (parts.size > 1) Target.Anchor(parts[1], "third") else Target.Start)
    }

    override fun inkReached(page: Int) {
        if (following && isPlaying) pager.showPage(page, animated = true)
    }

    override fun markDragging(dragging: Boolean, id: String) {
        if (openMark?.mark?.id == id || !dragging) markDragging = dragging
    }

    override fun markRange(m: ReaderMessage) {
        val id = m.id ?: return
        val start = m.start ?: return
        val end = m.end ?: return
        val text = m.text?.trim()?.takeIf { it.isNotEmpty() } ?: return
        val mark = marks.firstOrNull { it.id == id } ?: return
        setRange(
            uniffi.yuyue_core.TextPoint(start.s.toUInt(), start.o.toUInt()),
            uniffi.yuyue_core.TextPoint(end.s.toUInt(), end.o.toUInt()),
            text,
            mark,
            m.rect,
        )
    }

    override fun selected(m: ReaderMessage) {
        selectionContextJob?.cancel()
        val start = m.start
        val end = m.end
        val text = m.text
        val selected = if (start != null && end != null && !text.isNullOrBlank()) TextSelection(section, start, end, text, m.rect) else null
        if (selected != null && start != null && end != null) {
            val selStart = CoreTextPoint(start.s.coerceAtLeast(0).toUInt(), start.o.coerceAtLeast(0).toUInt())
            val selEnd = CoreTextPoint(end.s.coerceAtLeast(0).toUInt(), end.o.coerceAtLeast(0).toUInt())
            val match = MarkSelectionMatcher.findMatch(marks, section.toUInt(), selStart, selEnd, text)
            if (match.exactOrContained != null) {
                val matched = match.exactOrContained
                val rect = m.rect
                selection = null
                overlappingSelectionMark = null
                dismissNote()
                pager.clearSelection()
                openMark = OpenMark(
                    mark = matched,
                    x = rect?.let { it.x + it.width / 2.0 } ?: 0.0,
                    y = rect?.y ?: 0.0,
                    rect = rect,
                )
                contextLine = null
                return
            }
            selection = selected
            overlappingSelectionMark = match.overlapping
            openMark = null
            dismissNote()
        } else {
            selection = null
            overlappingSelectionMark = null
        }
        // 正文与气泡模式: words chosen inside a quote offer 谁说的 on the card.
        contextLine = null
        if (selected == null || start == null) return
        selectionContextJob = library.scope.launch {
            delay(75)
            val selectedSection = selected.section.toUInt()
            val s = start.s.toUInt()
            val o = start.o.toUInt()
            val line = withContext(Dispatchers.IO) {
                runCatching { core.sectionBubbles(bookID, selectedSection) }.getOrDefault(emptyList()).firstOrNull { l ->
                    (s > l.first || (s == l.first && o >= l.start)) && (s < l.last || (s == l.last && o < l.end))
                }
            }
            if (line != null && selection === selected) {
                val rect = m.rect
                contextLine = SpeakerPick(selectedSection, line, (rect?.x ?: 0.0) + (rect?.width ?: 0.0) / 2, (rect?.y ?: 0.0) + (rect?.height ?: 0.0))
            }
        }
    }

    /** 对准 shows: the recording is being heard now. */
    val canPin: Boolean get() = player?.recordingNow() != null && library.recordings.audioFor(bookID) != null

    /** 从这里对准: the sentence chosen starts at the moment of the recording heard now; the
     *  lay-out is made again around it, and the pin syncs. */
    fun pinHere(section: Int, sentence: Int) {
        val at = player?.recordingNow() ?: return
        val audio = library.recordings.audioFor(bookID) ?: return
        dismissCards()
        library.scope.launch(kotlinx.coroutines.Dispatchers.IO) {
            runCatching { core.audiobookPin(audio, section.toUInt(), sentence.toUInt(), at) }
            library.recordings.mapChanged(bookID)
        }
        show(app.yuyue.library.Library.Toast(app.yuyue.library.Library.Toast.Icon.Check, t("对准了"), t("这一句从这里开始，前后几句跟着重排")))
    }

    /** 谁说的: the card for that line, where the words were. */
    fun pickSpeakerFromSelection() {
        val c = contextLine ?: return
        dismissCards()
        bubble(c.line, c.section.toInt(), null, c.x, c.y)
    }

    override fun doubleTapped(m: ReaderMessage) {
        val sentence = m.sentence ?: return
        val section = pager.current?.section ?: return
        if (!isForeignSection(section)) return
        dismissCards()
        closeLookup()
        val sentences = runCatching { core.sentences(bookID, section.toUInt()) }.getOrDefault(emptyList())
        val text = sentences.getOrNull(sentence)?.trim().orEmpty()
        if (text.isNotEmpty()) translatingSentence = text
    }

    override fun sectionReady(page: SectionPage) = Unit

    companion object {
        private const val STYLE_KEY = "reader.markStyle"

        fun chapterTitle(d: BookDetail, section: Int): String? =
            d.toc.lastOrNull { it.section.toInt() <= section }?.title ?: d.sections.getOrNull(section)?.title

        fun resolvesVertical(writing: uniffi.yuyue_core.WritingDirection?, detail: BookDetail?): Boolean {
            val fmt = detail?.summary?.format
            if (fmt == BookFormat.PDF || fmt == BookFormat.AUDIO || fmt == BookFormat.PODCAST) return false
            return when (writing ?: uniffi.yuyue_core.WritingDirection.AUTO) {
                uniffi.yuyue_core.WritingDirection.AUTO -> detail?.vertical == true
                uniffi.yuyue_core.WritingDirection.HORIZONTAL -> false
                uniffi.yuyue_core.WritingDirection.VERTICAL -> true
            }
        }
    }
}

/** The CSS name a style has in the reader (`::highlight(yy-yellow)`). */
val MarkStyle.css: String
    get() = when (this) {
        MarkStyle.YELLOW -> "yellow"
        MarkStyle.BLUE -> "blue"
        MarkStyle.PINK -> "pink"
        MarkStyle.WAVE -> "wave"
        MarkStyle.UNDERLINE -> "underline"
        MarkStyle.DOTTED -> "dotted"
    }

/** The reader's `applySettings` for these settings (contract §4). */
fun ReaderSettings.script(g: uniffi.yuyue_core.PageGeometry, vertical: Boolean = false): JSONObject = JSONObject().apply {
    val resolved = PaperAppearance.resolve(this@script)
    put("paper", when (resolved.preset) { Paper.PLAIN -> "plain"; Paper.DARK -> "dark"; Paper.KAMI -> "kami"; Paper.KAMI_NIGHT -> "kaminight"; Paper.SAGE -> "sage"; Paper.EINK -> "eink" })
    val mine = resolved.custom
    val bgURL = Papers.imageURL(mine)
    put("paperStyle", mine?.let { uniffi.yuyue_core.paperStyle(it) } ?: JSONObject.NULL)
    put("texture", mine?.texture?.css ?: JSONObject.NULL)
    put("bgImage", bgURL ?: JSONObject.NULL)
    put("bgImageMode", if (bgURL != null) (mine?.bgImageMode ?: uniffi.yuyue_core.PaperImageMode.COVER).css else JSONObject.NULL)
    put("bgImageOpacity", if (bgURL != null) (mine?.bgImageOpacity ?: 1.0) else JSONObject.NULL)
    val rawTint = if (Prefs.isReady) Prefs.string("appearance.tint", app.yuyue.design.YYTints.Default.id) else app.yuyue.design.YYTints.Default.id
    val (tintAttr, tintStyle) = app.yuyue.design.readerTintArgs(rawTint)
    put("tint", tintAttr)
    put("tintStyle", tintStyle ?: JSONObject.NULL)
    put("mode", if (!vertical && mode == LayoutMode.SCROLLED) "scrolled" else "paginated")
    put("writing", if (vertical) "vertical" else JSONObject.NULL)
    put("fontSize", fontSize)
    put("fontWeight", fontWeight?.toInt() ?: JSONObject.NULL)
    put("lineHeight", lineHeight ?: JSONObject.NULL)
    put("paragraphSpacing", paragraphSpacing ?: JSONObject.NULL)
    put("justify", justify ?: JSONObject.NULL)
    put("indent", indent ?: JSONObject.NULL)
    put("compress", if (vertical) false else compress)
    put("font", cssFont() ?: JSONObject.NULL)
    put("margin", g.margin)
    put("marginShift", g.marginShift)
    put("top", g.top)
    put("bottom", g.bottom)
    put("cols", g.columns.toInt())
    put("motion", if (g.reducedMotion) "reduced" else "full")
    put("eink", EInk.on)
    put("einkGray", EInk.grayscaleImages)
    put("inkStyle", readHighlight?.cssName() ?: JSONObject.NULL)
    put("inkColors", inkColorsCss(readHighlightColor) ?: JSONObject.NULL)
    put("glossSize", ForeignPrefs.glossSizeCss() ?: JSONObject.NULL)
    put("glossColors", ForeignPrefs.glossColorsCss() ?: JSONObject.NULL)
    put("hideChapterMeta", ImmersivePrefs.hidesChapterMeta)
}

/** Matches `document.rs` + `fonts.rs`: `fontFace` CSS family first (when set), followed by the
 *  built-in fallback stack, or the built-in keyword alone. */
fun ReaderSettings.cssFont(): String? {
    val face = fontFace?.takeIf { it.isNotEmpty() }
    val family = face?.let { raw ->
        fun quote(s: String) = "\"${s.filterNot { it in "\"\\<>;{}" }}\""
        when {
            raw.startsWith("local:") -> raw.removePrefix("local:").trim().takeIf { it.isNotEmpty() }?.let(::quote)
            raw.startsWith("file:") -> raw.removePrefix("file:").takeIf {
                it.isNotEmpty() && !it.startsWith(".") && it.none { c -> c in "/\\\"'" } &&
                    it.substringAfterLast('.', "").lowercase() in setOf("ttf", "otf", "ttc")
            }?.let { quote("yy-$raw") }
            raw == "notoserif" || raw == "notosans" ||
                runCatching { FontShelf.catalog }.getOrDefault(emptyList()).any { it.id == raw && it.id != "wenkai" } -> quote("yy-$raw")
            else -> null
        }
    }
    if (family != null) {
        val fallback = when (font) {
            Font.SANS -> "sans"
            Font.SERIF -> "serif"
            Font.KAI -> "kaiti"
            Font.WEN_KAI -> "wenkai"
            Font.PUBLISHER, null -> "p-font"
        }
        return "$family, var(--yy-$fallback)"
    }
    return when (font) {
        Font.SANS -> "sans"
        Font.SERIF -> "serif"
        Font.KAI -> "kai"
        Font.WEN_KAI -> "wenkai"
        Font.PUBLISHER -> "publisher"
        null -> null
    }
}

/** A message on the reading capsule with something to do. */
class CapsuleAlert(val title: String?, val note: String, val action: () -> Unit)

/** 回到昨晚: the timer stopped the voice; where it had been set. */
data class SleepReturn(val spot: app.yuyue.speech.Player.Spot, val chapter: String, val at: String, val ms: Long) {
    /** `昨晚`, `刚才`, or a date. */
    val whenText: String
        get() {
            val then = java.time.Instant.ofEpochMilli(ms).atZone(java.time.ZoneId.systemDefault())
            val today = java.time.LocalDate.now()
            return when (then.toLocalDate()) {
                today -> t("刚才")
                today.minusDays(1) -> if (then.hour >= 18) t("昨晚") else t("昨天")
                else -> t("%lld 月 %lld 日", then.monthValue, then.dayOfMonth)
            }
        }

    companion object {
        /** `第八回`, from `第八回 比通靈金鶯微露意 …`. */
        fun short(title: String): String {
            val first = title.split(' ', '\u3000').firstOrNull() ?: title
            return if (first.length < title.length && first.length <= 8) first else title.take(12)
        }
    }
}


/** Bumps when the global 简繁 default changes, so open books still following it reload. */
object ScriptSettings {
    var version by mutableIntStateOf(0)
        private set
    fun changed() { version++ }
}

/** Matches newly dragged text selections against existing highlights (mirroring Windows `MarkLookup`). */
internal object MarkSelectionMatcher {
    data class Match(val exactOrContained: Mark?, val overlapping: Mark?)

    private fun compare(a: CoreTextPoint, b: CoreTextPoint): Int {
        val s = a.sentence.compareTo(b.sentence)
        return if (s != 0) s else a.offset.compareTo(b.offset)
    }

    private fun normalize(a: CoreTextPoint, b: CoreTextPoint): Pair<CoreTextPoint, CoreTextPoint> =
        if (compare(a, b) <= 0) a to b else b to a

    fun rangesOverlap(aStart: CoreTextPoint, aEnd: CoreTextPoint, bStart: CoreTextPoint, bEnd: CoreTextPoint): Boolean {
        val (a0, a1) = normalize(aStart, aEnd)
        val (b0, b1) = normalize(bStart, bEnd)
        val aCollapsed = compare(a0, a1) == 0
        val bCollapsed = compare(b0, b1) == 0
        if (aCollapsed && bCollapsed) return compare(a0, b0) == 0
        if (aCollapsed) return compare(b0, a0) <= 0 && compare(a0, b1) <= 0
        if (bCollapsed) return compare(a0, b0) <= 0 && compare(b0, a1) <= 0
        return compare(a0, b1) < 0 && compare(b0, a1) < 0
    }

    fun findMatch(
        marks: List<Mark>,
        section: UInt,
        start: CoreTextPoint,
        end: CoreTextPoint,
        selectedText: String?,
    ): Match {
        if (marks.isEmpty()) return Match(null, null)
        val (selStart, selEnd) = normalize(start, end)
        val trimmedSel = selectedText?.trim().orEmpty()
        var overlapping: Mark? = null
        for (i in marks.lastIndex downTo 0) {
            val m = marks[i]
            if (m.section != section) continue
            val (mStart, mEnd) = normalize(m.start, m.end)
            if (!rangesOverlap(selStart, selEnd, mStart, mEnd)) continue
            val exactRange = compare(mStart, selStart) == 0 && compare(mEnd, selEnd) == 0
            val containedSameText = trimmedSel.isNotEmpty() &&
                compare(mStart, selStart) <= 0 &&
                compare(selEnd, mEnd) <= 0 &&
                m.text.trim() == trimmedSel
            if (exactRange || containedSameText) return Match(m, m)
            if (overlapping == null) overlapping = m
        }
        return Match(null, overlapping)
    }
}
