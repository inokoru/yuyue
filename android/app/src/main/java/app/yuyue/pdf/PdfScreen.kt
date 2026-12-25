package app.yuyue.pdf

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.LruCache
import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.yuyue.design.Icons
import app.yuyue.design.LocalSystemBarOverride
import app.yuyue.design.Prefs
import app.yuyue.design.YY
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.reader.ImmersivePrefs
import app.yuyue.reader.PageTurnPrefs
import app.yuyue.reader.PageTurnSound
import app.yuyue.reader.TapTurnAction
import app.yuyue.reader.ThoughtDialog
import app.yuyue.reader.VolumeKeys
import app.yuyue.shelf.UndoToast
import app.yuyue.speech.Player
import app.yuyue.t
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.PageSentence
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.TextPoint
import uniffi.yuyue_core.pageSentences
import java.io.File
import java.time.LocalDate
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * A PDF open for reading on Android, aligned with Apple & Windows:
 * - Renders pages with system [PdfRenderer] (supporting optional automatic white-margin crop)
 * - Extracts bookmarks/outline, full-text search, text selection & persistent 6-style marks + thoughts
 *   via [PdfDocumentIndex] across all Android versions (API 26+)
 * - Reads pages aloud sentence-by-sentence via core's [pageSentences]
 */
class PdfModel(private val library: Library, val bookID: String, private val context: Context) {
    enum class Layout(val key: String) {
        Scroll("scroll"), Single("single"), Double("double");
        val isPaged: Boolean get() = this != Scroll
        val title: String get() = when (this) {
            Scroll -> t("连续滚动")
            Single -> t("左右翻页")
            Double -> t("双页翻页")
        }
    }

    private val core = library.core
    val detail = runCatching { core.book(bookID) }.getOrNull()
    val title: String = detail?.summary?.title ?: ""
    private var fd: ParcelFileDescriptor? = null
    private var renderer: PdfRenderer? = null
    private var pdfFile: File? = null
    private var pdfUri: Uri? = null
    private val lock = Mutex()
    @Volatile private var docIndex: PdfDocumentIndex? = null
    private val docIndexDeferred = CompletableDeferred<PdfDocumentIndex?>()

    var pageCount = 0
        private set

    /** Each page's raw width over height (seeded from page 0 on open, refined off-main for mixed-size PDFs). */
    @Volatile private var aspects = DoubleArray(0)

    var page by mutableIntStateOf(0)
        private set
    var layout by mutableStateOf(Layout.entries.firstOrNull { it.key == Prefs.string("pdf.layout.$bookID") } ?: Layout.Scroll)
        private set
    var night by mutableStateOf(Prefs.bool("pdf.night.$bookID", false))
        private set
    private var preferredFit by mutableStateOf(PdfFit.entries.firstOrNull { it.key == Prefs.string("pdf.fit.$bookID") })
    val fit: PdfFit get() = preferredFit ?: if (layout == Layout.Scroll) PdfFit.Width else PdfFit.Page

    fun changeFit(value: PdfFit) {
        preferredFit = value
        Prefs.set("pdf.fit.$bookID", value.key)
    }

    var cropMargins by mutableStateOf(Prefs.bool("pdf.crop.$bookID", false))
        private set
    var cropRevision by mutableIntStateOf(0)
        private set
    var layoutVersion by mutableIntStateOf(0)
        private set

    var failure by mutableStateOf<String?>(null)

    /** Pages turned to in view by the voice, slider, TOC, or search; the view moves there. */
    var target by mutableStateOf<Int?>(null)

    /** Document bookmarks/outline extracted asynchronously. */
    var chapters by mutableStateOf<List<PdfChapter>>(emptyList())
        private set
    val currentChapter: PdfChapter?
        get() = chapters.lastOrNull { it.page <= page }

    /** Persistent highlights & thoughts on this PDF. */
    var marks by mutableStateOf<List<Mark>>(emptyList())
        private set
    var lastStyle: MarkStyle = Prefs.string(STYLE_KEY).let { saved ->
        MarkStyle.entries.firstOrNull { it.name == saved } ?: MarkStyle.YELLOW
    }
        private set

    /** Active selection / highlight editing state. */
    var selection by mutableStateOf<PdfSelection?>(null)
        private set
    var editingMark by mutableStateOf<Mark?>(null)
        private set
    var writingMark by mutableStateOf<Mark?>(null)
    var isDraggingHandle by mutableStateOf(false)

    /** In-PDF search state. */
    var searchQuery by mutableStateOf("")
        private set
    var searchHits by mutableStateOf<List<PdfSearchHit>>(emptyList())
        private set
    var searching by mutableStateOf(false)
        private set
    var activeSearchHit by mutableStateOf<PdfSearchHit?>(null)
        private set

    /** Undo / info toast banner at top of PDF view. */
    var toast by mutableStateOf<Library.Toast?>(null)
        private set

    private var cropPlan: PdfCropPlan? = null
    private var cropJob: Job? = null
    private var indexJob: Job? = null
    private var searchJob: Job? = null
    private var toastJob: Job? = null
    private val sentenceCache = mutableMapOf<Int, List<PageSentence>>()
    private var saving: Job? = null
    private var dirty = false
    private var since = System.currentTimeMillis()
    private var lastTurn = System.currentTimeMillis()

    /** 进度冲突: another device holds a newer page in this PDF (跳过去 / 留在这里). */
    var elsewhere by mutableStateOf<uniffi.yuyue_core.Progress?>(null)
        private set
    private var dismissedElsewhereKey: String? = null
    private var seenSyncRevision = library.sync.revision.value
    private val syncWatch = library.scope.launch {
        library.sync.revision.collect { rev ->
            if (rev != seenSyncRevision) {
                seenSyncRevision = rev
                checkElsewhere()
                reloadMarks()
            }
        }
    }

    data class ReadingLine(
        val page: Int,
        val sentence: Int,
        val text: String,
        val durationMs: Double,
        val elapsedMs: Double,
        val atMs: Long,
        val playing: Boolean,
    )

    var readingLine by mutableStateOf<ReadingLine?>(null)
        private set

    private var guessed: String? = null
    val canListen = true
    val player: Player? = detail?.let {
        Player(
            context,
            core,
            it,
            Player.Script(
                sentences = { p -> pageSentenceSpans(p).map { s -> s.text } },
                next = { p -> if (p + 1 < pageCount) p + 1 else null },
                previous = { p -> if (p > 0) p - 1 else null },
                language = { p -> language(p) },
                title = { p -> chapters.lastOrNull { c -> c.page <= p }?.title ?: t("第 %lld 页", p + 1) },
            ),
        )
    }

    init {
        val ext = runCatching { core.externalSource(bookID) }.getOrNull()
        val file = when {
            ext != null && ext.entry == null -> null
            ext != null -> library.prepareExternalBook(bookID)
            else -> runCatching { core.originalFile(bookID) }.getOrNull()?.let(::File)
        }
        pdfFile = file
        pdfUri = if (ext != null && ext.entry == null) Uri.parse(ext.uri) else null

        var safPermissionDenied = false
        try {
            fd = if (ext != null && ext.entry == null) {
                try {
                    context.contentResolver.openFileDescriptor(Uri.parse(ext.uri), "r")
                        ?: throw java.io.FileNotFoundException(ext.uri)
                } catch (e: SecurityException) {
                    safPermissionDenied = true
                    throw e
                }
            } else {
                val targetFile = file?.takeIf { it.exists() }
                if (targetFile == null) {
                    if (ext != null) safPermissionDenied = true
                    throw java.io.FileNotFoundException(bookID)
                }
                ParcelFileDescriptor.open(targetFile, ParcelFileDescriptor.MODE_READ_ONLY)
            }
            renderer = PdfRenderer(fd!!).also { r ->
                pageCount = r.pageCount
                // Open only page 0 synchronously so multi-hundred-page PDFs open instantaneously;
                // remaining page aspects are verified off-main right after.
                val firstAspect = if (r.pageCount > 0) {
                    r.openPage(0).use { p -> p.width.toDouble() / maxOf(1, p.height) }
                } else 0.7
                aspects = DoubleArray(r.pageCount) { firstAspect }
            }
        } catch (e: Exception) {
            runCatching { fd?.close() }
            fd = null
            failure = when {
                safPermissionDenied -> t("原文件权限已失效或已被移走，请重新授权自动导入文件夹。")
                e is java.io.FileNotFoundException || (ext == null && (file == null || !file.exists())) ->
                    t("找不到此书文件，可能已被移动或删除。请从书架移除后重新导入。")
                e is SecurityException -> t("此 PDF 受密码保护，无法打开")
                else -> t("无法读取此 PDF，文件可能已损坏")
            }
        }

        val intent = library.takeIntent(bookID)
        var position = runCatching { core.progress(bookID) }.getOrNull()?.position
            ?: runCatching { core.latestProgress(bookID) }.getOrNull()?.position
        (intent as? Library.OpenIntent.At)?.let { position = it.position }
        page = (position?.sentence?.toInt() ?: 0).coerceIn(0, maxOf(0, pageCount - 1))
        marks = runCatching { core.marks(bookID) }.getOrDefault(emptyList())
        if (intent == null && pageCount > 0) checkElsewhere()
        library.kosync.pullBook(bookID)

        // Open PDFBox text/outline index first so long-press selection & copy work immediately,
        // then refine per-page aspect ratios in the background without blocking text indexing.
        if (failure == null && pageCount > 0) {
            indexJob = library.scope.launch(Dispatchers.IO) {
                val opened = PdfDocumentIndex.open(context, pdfFile, pdfUri)
                docIndex = opened
                docIndexDeferred.complete(opened)
                if (opened != null) {
                    val outline = opened.extractOutline()
                    withContext(Dispatchers.Main) {
                        chapters = outline
                        layoutVersion++
                    }
                }
                if (pageCount > 1) {
                    val base = aspects.firstOrNull() ?: 0.7
                    val refined = aspects.copyOf()
                    var changed = false
                    for (i in 1 until pageCount) {
                        val aspect = lock.withLock {
                            val r = renderer ?: return@withLock null
                            runCatching { r.openPage(i).use { p -> p.width.toDouble() / maxOf(1, p.height) } }.getOrNull()
                        } ?: break
                        if (abs(aspect - base) > 0.005) {
                            refined[i] = aspect
                            changed = true
                        }
                    }
                    if (changed) {
                        aspects = refined
                        withContext(Dispatchers.Main) { layoutVersion++ }
                    }
                }
            }
            if (cropMargins) {
                startCropAnalysis()
            }
        } else {
            docIndexDeferred.complete(null)
        }

        player?.onSentence = { spot, durMs, elapsedMs, playing ->
            if (spot.section != page) {
                page = spot.section
                target = spot.section
                dirty = true
                save()
            }
            val spans = pageSentenceSpans(spot.section)
            val lineText = spans.getOrNull(spot.sentence)?.text.orEmpty().trim()
            readingLine = if (lineText.isEmpty()) null else ReadingLine(
                page = spot.section,
                sentence = spot.sentence,
                text = lineText,
                durationMs = durMs,
                elapsedMs = elapsedMs,
                atMs = android.os.SystemClock.elapsedRealtime(),
                playing = playing,
            )
            if (lineText.isNotEmpty()) {
                val mgr = app.yuyue.caption.CaptionManager
                mgr.onTogglePlay = { togglePlay() }
                mgr.onPrevious = { player.skip(forward = false) }
                mgr.onNext = { player.skip(forward = true) }
                mgr.onMarkHeard = null
                mgr.onChangeRate = { r -> player.changeRate(r.toFloat()) }
                mgr.onJumpToSource = {
                    library.presented = bookID
                    mgr.bringAppToFront()
                }
                mgr.updatePlayback(
                    nextLine = app.yuyue.caption.CaptionLiveLine(
                        source = app.yuyue.caption.CaptionSourceKind.PDF,
                        bookId = bookID,
                        bookTitle = title,
                        chapterTitle = t("第 %lld 页", (spot.section + 1).toLong()),
                        text = lineText,
                        prevText = spans.getOrNull(spot.sentence - 1)?.text.orEmpty().trim(),
                        nextText = spans.getOrNull(spot.sentence + 1)?.text.orEmpty().trim(),
                        lineIndex = spot.sentence,
                    ),
                    durationMs = if (durMs > 0) durMs else maxOf(1200.0, lineText.length * 210.0),
                    elapsedMs = elapsedMs,
                    playing = playing,
                    rate = player.rate.toDouble(),
                    context = app.yuyue.YuyueApp.instance,
                )
            }
        }
        player?.onStop = {
            readingLine = null
            if (library.listening == bookID) library.listening = null
            app.yuyue.caption.CaptionManager.endPlayback(app.yuyue.caption.CaptionSourceKind.PDF, bookId = bookID)
        }

        if (failure == null && pageCount > 0) {
            val paperThemeRaw = when {
                app.yuyue.reader.EInk.on -> "eink"
                night -> "dark"
                else -> "plain"
            }
            app.yuyue.analytics.AirTraffic.trackReadingOpened("pdf", paperThemeRaw)
        }
    }
    private val initCompleted = true

    fun activeCropRect(i: Int): PdfCropRect =
        if (cropMargins) cropPlan?.rectFor(i) ?: PdfCropRect.Full else PdfCropRect.Full

    /** Displayed width/height aspect ratio of page [i] accounting for active margin cropping. */
    fun aspect(i: Int): Double {
        val raw = aspects.getOrElse(i) { 0.7 }
        val c = activeCropRect(i)
        if (c.isFull) return raw
        return (raw * (c.w.toDouble() / max(0.01, c.h.toDouble()))).coerceIn(0.25, 4.0)
    }

    fun changeLayout(l: Layout) {
        if (layout == l) return
        clearSelection()
        layout = l
        Prefs.set("pdf.layout.$bookID", l.key)
    }

    fun changeNight(on: Boolean) {
        night = on
        Prefs.set("pdf.night.$bookID", on)
    }

    fun changeCropMargins(on: Boolean) {
        if (cropMargins == on) return
        cropMargins = on
        Prefs.set("pdf.crop.$bookID", on)
        if (!on) {
            cropJob?.cancel()
            cropRevision++
            return
        }
        if (cropPlan != null) {
            cropRevision++
        } else {
            startCropAnalysis()
        }
    }

    private fun startCropAnalysis() {
        cropJob?.cancel()
        val focus = page
        cropJob = library.scope.launch(Dispatchers.IO) {
            val indices = PdfCropDetector.sampleIndices(pageCount, focusPage = focus, limit = 12)
            val sampled = LinkedHashMap<Int, PdfCropRect?>(indices.size)
            for (idx in indices) {
                if (!isActive) return@launch
                sampled[idx] = detectPageCrop(idx)
            }
            val plan = PdfCropDetector.buildPlan(pageCount, sampled)
            withContext(Dispatchers.Main) {
                cropPlan = plan
                if (cropMargins) cropRevision++
            }
        }
    }

    private suspend fun detectPageCrop(pageIndex: Int): PdfCropRect? = lock.withLock {
        val r = renderer ?: return@withLock PdfCropRect.Full
        if (pageIndex !in 0 until r.pageCount) return@withLock PdfCropRect.Full
        r.openPage(pageIndex).use { p ->
            if (p.width <= 1 || p.height <= 1) return@withLock PdfCropRect.Full
            val w = 220
            val h = (w * p.height.toDouble() / p.width).roundToInt().coerceIn(32, 520)
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            try {
                bmp.eraseColor(android.graphics.Color.WHITE)
                p.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                val pixels = IntArray(w * h)
                bmp.getPixels(pixels, 0, w, 0, 0, w, h)
                PdfCropDetector.detectBoundsArgb(pixels, w, h)
            } finally {
                bmp.recycle()
            }
        }
    }

    private suspend fun resolveRenderCrop(i: Int): PdfCropRect {
        if (!cropMargins) return PdfCropRect.Full
        val plan = cropPlan ?: return PdfCropRect.Full
        plan.getVerified(i)?.let { return it }
        val ref = plan.rectFor(i)
        val own = detectPageCrop(i)
        val resolved = when {
            own == null -> ref
            own.isFull -> PdfCropRect.Full
            else -> own.union(ref).clampedMinimum()
        }
        plan.setVerified(i, resolved)
        if (resolved != ref) {
            withContext(Dispatchers.Main) { if (cropMargins) cropRevision++ }
        }
        return resolved
    }

    /** Renders page [i] at [width] pixels wide (cropped directly into the target bitmap when auto-crop is on). */
    suspend fun render(i: Int, width: Int): Pair<Bitmap, PdfCropRect>? = withContext(Dispatchers.IO) {
        val crop = resolveRenderCrop(i)
        val cropTag = if (crop.isFull) "full" else {
            "${(crop.x * 1000).roundToInt()}_${(crop.y * 1000).roundToInt()}_${(crop.w * 1000).roundToInt()}_${(crop.h * 1000).roundToInt()}"
        }
        val key = "$bookID#$i#$width#$cropTag"
        cache.get(key)?.let { return@withContext it to crop }
        lock.withLock {
            val r = renderer ?: return@withContext null
            if (i !in 0 until r.pageCount) return@withContext null
            r.openPage(i).use { p ->
                val rawAspect = p.width.toDouble() / maxOf(1, p.height)
                val effAspect = if (crop.isFull) rawAspect else (rawAspect * (crop.w.toDouble() / max(0.01, crop.h.toDouble()))).coerceIn(0.25, 4.0)
                val h = (width / effAspect).roundToInt().coerceIn(1, 8000)
                val b = Bitmap.createBitmap(width, h, Bitmap.Config.ARGB_8888)
                b.eraseColor(android.graphics.Color.WHITE)
                if (crop.isFull) {
                    p.render(b, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                } else {
                    val cropW = max(1f, p.width * crop.w)
                    val cropH = max(1f, p.height * crop.h)
                    val matrix = Matrix().apply {
                        postTranslate(-p.width * crop.x, -p.height * crop.y)
                        postScale(width.toFloat() / cropW, h.toFloat() / cropH)
                    }
                    p.render(b, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                }
                cache.put(key, b)
                b to crop
            }
        }
    }

    /** Loads glyph layout for page [p] on IO; returns null if unavailable or empty. */
    suspend fun loadPageLayout(p: Int): PdfPageLayout? = withContext(Dispatchers.IO) {
        docIndexDeferred.await()?.extractPageLayout(p)
    }

    private fun pageSentenceSpans(p: Int): List<PageSentence> = sentenceCache.getOrPut(p) {
        val text = kotlinx.coroutines.runBlocking {
            val fromPdfBox = docIndexDeferred.await()?.extractPageText(p).orEmpty()
            if (fromPdfBox.isNotBlank()) {
                fromPdfBox
            } else if (Build.VERSION.SDK_INT >= 35) {
                lock.withLock {
                    renderer?.openPage(p)?.use { pg -> pg.textContents.joinToString("\n") { it.text } } ?: ""
                }
            } else {
                ""
            }
        }
        if (text.isBlank()) emptyList() else runCatching { pageSentences(text) }.getOrDefault(emptyList())
    }

    private fun language(p: Int): String {
        detail?.summary?.language?.takeIf { it.isNotEmpty() && it != "und" }?.let { return it }
        guessed?.let { return it }
        val sample = (p until minOf(pageCount, p + 3)).flatMap { pageSentenceSpans(it) }.joinToString(" ") { it.text }
        val han = sample.count { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.HAN }
        val letters = sample.count { it.isLetter() }
        return (if (letters > 0 && han * 3 >= letters) "zh-Hans" else "en").also { guessed = it }
    }

    // MARK: Search

    fun updateSearchQuery(q: String) {
        searchQuery = q
        if (q.isBlank()) {
            searchJob?.cancel()
            searchHits = emptyList()
            searching = false
            activeSearchHit = null
        }
    }

    fun runSearch() {
        searchJob?.cancel()
        val q = searchQuery.trim()
        if (q.isEmpty()) {
            searchHits = emptyList()
            searching = false
            return
        }
        searching = true
        searchJob = library.scope.launch(Dispatchers.IO) {
            val idx = docIndexDeferred.await()
            val found = idx?.search(q, limit = 300, isCancelled = { !isActive }) ?: emptyList()
            if (!isActive) return@launch
            withContext(Dispatchers.Main) {
                searchHits = found
                searching = false
            }
        }
    }

    fun jumpToSearchHit(hit: PdfSearchHit) {
        activeSearchHit = hit
        go(hit.page)
    }

    // MARK: Selection & Marks

    fun clearSelection() {
        selection = null
        editingMark = null
    }

    fun selectAt(pageIndex: Int, normX: Float, normY: Float) {
        library.scope.launch {
            val l = loadPageLayout(pageIndex) ?: return@launch
            if (l.glyphs.isEmpty()) {
                showToast(Library.Toast(Library.Toast.Icon.Error, t("本页无可提取文字"), t("扫描版 PDF 暂不支持划词")))
                return@launch
            }
            val gIdx = PdfLayoutMath.hitTestGlyph(l, normX, normY)
            if (gIdx !in l.glyphs.indices) return@launch
            val (s, e) = PdfLayoutMath.initialSelectionRange(l, gIdx)
            if (e <= s) return@launch
            val text = PdfLayoutMath.joinLines(l.text.substring(s, e)).trim()
            if (text.isEmpty()) return@launch
            editingMark = null
            selection = PdfSelection(pageIndex, s, e, text)
        }
    }

    fun updateSelectionRange(pageIndex: Int, startChar: Int, endChar: Int) {
        library.scope.launch {
            val l = loadPageLayout(pageIndex) ?: return@launch
            val s = startChar.coerceIn(0, l.text.length)
            val e = endChar.coerceIn(s, l.text.length)
            if (e <= s) return@launch
            val text = PdfLayoutMath.joinLines(l.text.substring(s, e)).trim()
            if (text.isEmpty()) return@launch
            selection = PdfSelection(pageIndex, s, e, text)
        }
    }

    fun openMarkForEdit(mark: Mark) {
        selection = null
        editingMark = mark
    }

    fun pickStyle(style: MarkStyle) {
        rememberStyle(style)
        val existing = editingMark
        if (existing != null) {
            runMarkAction { core.setMarkStyle(bookID, existing.id, style) }
            editingMark = marks.firstOrNull { it.id == existing.id }
            return
        }
        val sel = selection ?: return
        addMarkFromSelection(sel, style)
        selection = null
    }

    fun writeThoughtOnActive() {
        val existing = editingMark
        if (existing != null) {
            writingMark = existing
            editingMark = null
            return
        }
        val sel = selection ?: return
        val created = addMarkFromSelection(sel, lastStyle)
        selection = null
        if (created != null) {
            writingMark = created
        }
    }

    fun setMarkNote(mark: Mark, note: String?) {
        val cleaned = note?.trim()?.takeIf { it.isNotEmpty() }
        runMarkAction { core.setMarkNote(bookID, mark.id, cleaned) }
    }

    fun setMarkStyle(mark: Mark, style: MarkStyle) {
        rememberStyle(style)
        runMarkAction { core.setMarkStyle(bookID, mark.id, style) }
    }

    fun deleteMark(mark: Mark) {
        if (editingMark?.id == mark.id) editingMark = null
        runMarkAction { core.deleteMark(bookID, mark.id) }
        showToast(
            Library.Toast(
                icon = Library.Toast.Icon.Highlight,
                title = t("已删除划线"),
                detail = if (mark.note == null) "“${mark.text.take(16)}”" else t("想法也一起删了"),
                danger = true,
                undo = { runMarkAction { core.restoreMark(bookID, mark.id) } },
            ),
        )
    }

    fun copyActiveText() {
        val text = editingMark?.text ?: selection?.text ?: return
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        cm?.setPrimaryClip(ClipData.newPlainText("yuyue-pdf", text))
        clearSelection()
        showToast(Library.Toast(Library.Toast.Icon.Check, t("已复制"), "“${text.take(16)}”"))
    }

    fun readFromActiveSelection() {
        val p: Int
        val offset: Int
        val existing = editingMark
        val sel = selection
        when {
            existing != null -> {
                p = existing.start.sentence.toInt()
                offset = existing.start.offset.toInt()
            }
            sel != null -> {
                p = sel.page
                offset = sel.startChar
            }
            else -> return
        }
        clearSelection()
        val spans = pageSentenceSpans(p)
        val sentIdx = spans.indexOfLast { it.start.toInt() <= offset }.coerceAtLeast(0)
        readFrom(p, sentIdx)
    }

    fun goToMark(mark: Mark) {
        val p = mark.start.sentence.toInt()
        go(p)
    }

    private fun addMarkFromSelection(sel: PdfSelection, style: MarkStyle): Mark? {
        rememberStyle(style)
        return try {
            val created = core.addMark(
                book = bookID,
                section = 0u,
                start = TextPoint(sel.page.toUInt(), sel.startChar.toUInt()),
                end = TextPoint(sel.page.toUInt(), sel.endChar.toUInt()),
                text = sel.text,
                style = style,
                note = null,
            )
            reloadMarks()
            created
        } catch (e: Exception) {
            failure = Library.message(e)
            null
        }
    }

    private fun rememberStyle(style: MarkStyle) {
        lastStyle = style
        Prefs.set(STYLE_KEY, style.name)
    }

    private fun reloadMarks() {
        marks = runCatching { core.marks(bookID) }.getOrDefault(emptyList())
        library.reload()
    }

    private fun runMarkAction(work: () -> Unit) {
        try {
            work()
        } catch (e: Exception) {
            failure = Library.message(e)
        }
        reloadMarks()
    }

    fun showToast(t: Library.Toast) {
        toast = t
        toastJob?.cancel()
        toastJob = library.scope.launch {
            delay(t.lifetime)
            if (toast?.id == t.id) toast = null
        }
    }

    fun undoToast() {
        val cur = toast ?: return
        toast = null
        toastJob?.cancel()
        cur.undo?.invoke()
    }

    // MARK: Navigation & Playback

    fun seen(p: Int) {
        if (p == page) return
        tick()
        lastTurn = System.currentTimeMillis()
        page = p
        dirty = true
        if (elsewhere != null) dismissElsewhere()
        save()
    }

    fun go(p: Int) {
        val q = p.coerceIn(0, maxOf(0, pageCount - 1))
        seen(q)
        target = q
    }

    fun turn(forward: Boolean): Boolean {
        if (pageCount <= 0) return false
        val next = PdfPaging.stepPage(page, forward, layout == Layout.Double, pageCount)
        if (next == page) return false
        go(next)
        return true
    }

    private fun checkElsewhere() {
        val latest = runCatching { core.latestProgress(bookID) }.getOrNull()
        val clamped = latest?.let {
            val targetPage = it.position.sentence.toInt().coerceIn(0, maxOf(0, pageCount - 1))
            it.copy(position = Position(0u, targetPage.toUInt()))
        }
        elsewhere = app.yuyue.sync.ProgressSync.elsewhere(clamped, Position(0u, page.toUInt()), dismissedElsewhereKey)
    }

    fun dismissElsewhere() {
        elsewhere?.let { dismissedElsewhereKey = app.yuyue.sync.ProgressSync.keyOf(it) }
        elsewhere = null
    }

    fun jumpElsewhere() {
        val e = elsewhere ?: return
        elsewhere = null
        dismissedElsewhereKey = null
        go(e.position.sentence.toInt())
    }

    val isPlaying: Boolean get() = player?.state == Player.State.Playing || player?.state == Player.State.Loading

    fun togglePlay() {
        val p = player ?: return
        when (p.state) {
            Player.State.Playing, Player.State.Loading -> p.pause()
            Player.State.Paused -> if (p.spot?.section == page) p.resume() else readFrom(page, 0)
            Player.State.Stopped -> readFrom(page, 0)
        }
        if (isPlaying) library.listening = bookID
    }

    fun readFrom(pageIdx: Int, sentenceIdx: Int) {
        val p = player ?: return
        library.listening = bookID
        p.play(Position(pageIdx.toUInt(), sentenceIdx.toUInt()))
        if (p.state == Player.State.Stopped) {
            failure = t("此后无可提取文本，暂不支持朗读纯图片扫描版 PDF。")
        }
    }

    private fun save() {
        saving?.cancel()
        val pos = Position(0u, page.toUInt())
        saving = library.scope.launch {
            delay(1000)
            saving = null
            dirty = false
            runCatching { core.saveProgress(bookID, pos) }
            library.reload()
        }
    }

    fun flush() {
        tick()
        if (saving != null || dirty) {
            saving?.cancel()
            saving = null
            dirty = false
            runCatching { core.saveProgress(bookID, Position(0u, page.toUInt())) }
            library.reload()
        }
    }

    private fun tick() {
        val now = System.currentTimeMillis()
        val seconds = (now - since) / 1000
        since = now
        if (seconds <= 0 || seconds >= 3600) return
        val listening = isPlaying
        if (!listening && now - lastTurn >= 300_000) return
        runCatching {
            core.addTime(bookID, 0u, if (listening) 0u else seconds.toUInt(), if (listening) seconds.toUInt() else 0u, LocalDate.now().toString())
        }
    }

    fun close() {
        syncWatch.cancel()
        cropJob?.cancel()
        indexJob?.cancel()
        searchJob?.cancel()
        toastJob?.cancel()
        flush()
        library.sync.pushIfDirty()
        library.kosync.pushBook(bookID)
        player?.close()
        if (library.listening == bookID) library.listening = null
        docIndexDeferred.cancel()
        runCatching { docIndex?.close() }
        docIndex = null
        runCatching { renderer?.close(); fd?.close() }
    }

    companion object {
        private const val STYLE_KEY = "reader.markStyle"
        private val cache = object : LruCache<String, Bitmap>((Runtime.getRuntime().maxMemory() / 6).toInt()) {
            override fun sizeOf(key: String, value: Bitmap) = value.byteCount
        }
    }
}

internal object PdfSystemBarsPolicy {
    fun shouldShowStatusBar(
        chromeShown: Boolean,
        sheetOpen: Boolean,
        hidesStatusBar: Boolean,
    ): Boolean = chromeShown || sheetOpen || !hidesStatusBar

    fun barIconDark(chromeShown: Boolean, appDark: Boolean, pdfNight: Boolean): Boolean =
        if (chromeShown) appDark else pdfNight
}

@Composable
private fun PdfSystemBarsEffect(
    chromeShown: Boolean,
    sheetOpen: Boolean,
    keepImeOpen: Boolean,
    hidesStatusBar: Boolean,
    pdfNight: Boolean,
    lockLandscape: Boolean,
) {
    val activity = LocalActivity.current
    val latestAppDark by rememberUpdatedState(YY.dark)
    val barOverride = LocalSystemBarOverride.current
    val barOwner = remember { Any() }
    val statusBarDark = PdfSystemBarsPolicy.barIconDark(chromeShown, latestAppDark, pdfNight)
    val navBarDark = statusBarDark
    var resumeTick by remember { mutableIntStateOf(0) }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle

    DisposableEffect(lifecycle) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_RESUME) {
                resumeTick++
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    DisposableEffect(barOverride, statusBarDark, navBarDark) {
        barOverride?.set(barOwner, statusBarDark, navBarDark)
        onDispose { }
    }

    LaunchedEffect(
        activity,
        chromeShown,
        sheetOpen,
        keepImeOpen,
        hidesStatusBar,
        statusBarDark,
        navBarDark,
        lockLandscape,
        resumeTick,
    ) {
        val window = activity?.window ?: return@LaunchedEffect
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = !statusBarDark
        controller.isAppearanceLightNavigationBars = !navBarDark
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        val showStatus = PdfSystemBarsPolicy.shouldShowStatusBar(chromeShown, sheetOpen, hidesStatusBar)
        if (showStatus) {
            controller.show(WindowInsetsCompat.Type.statusBars())
        } else {
            controller.hide(WindowInsetsCompat.Type.statusBars())
        }
        if (!keepImeOpen) controller.hide(WindowInsetsCompat.Type.ime())
    }

    DisposableEffect(barOverride, activity) {
        onDispose {
            val cleared = barOverride?.clear(barOwner) ?: true
            if (!cleared) return@onDispose
            val window = activity?.window ?: return@onDispose
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.isAppearanceLightStatusBars = !latestAppDark
            controller.isAppearanceLightNavigationBars = !latestAppDark
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }
}

/** A PDF on Android: continuous scroll or single page, auto-crop white margins, TOC, search, marks & thoughts. */
@Composable
fun PdfScreen(library: Library, bookID: String, close: () -> Unit) {
    val context = LocalContext.current
    val model = remember(bookID) { PdfModel(library, bookID, context) }
    var chrome by remember { mutableStateOf(true) }
    var tocTab by remember { mutableStateOf<Int?>(null) }
    var searchShown by remember { mutableStateOf(false) }
    var hidesStatusBar by rememberPref(ImmersivePrefs.STATUS, true)

    DisposableEffect(model) {
        val pageTurnHandler: (Boolean) -> Boolean = { forward ->
            if (!model.isPlaying) {
                model.turn(forward)
                true
            } else false
        }
        VolumeKeys.handler = pageTurnHandler
        onDispose { VolumeKeys.clear(pageTurnHandler); model.close() }
    }
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle, model) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) {
                model.flush()
                library.sync.pushIfDirty()
                library.kosync.pushBook(bookID)
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    BackHandler {
        when {
            model.selection != null || model.editingMark != null -> model.clearSelection()
            else -> close()
        }
    }

    val activity = LocalActivity.current
    var lockLandscape by remember(model) { mutableStateOf(false) }
    DisposableEffect(activity, lockLandscape) {
        val previous = activity?.requestedOrientation
        if (lockLandscape) activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        onDispose {
            if (lockLandscape && previous != null) activity.requestedOrientation = previous
        }
    }
    PdfSystemBarsEffect(
        chromeShown = chrome,
        sheetOpen = tocTab != null || searchShown || model.writingMark != null,
        keepImeOpen = searchShown || model.writingMark != null,
        hidesStatusBar = hidesStatusBar,
        pdfNight = model.night,
        lockLandscape = lockLandscape,
    )
    val bg = if (model.night) Color(0xFF1F1F1F) else Color(0xFFEBEBEB)
    Box(
        Modifier.fillMaxSize().background(bg).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)).clipToBounds(),
    ) {
        BoxWithConstraints(
            Modifier
                .fillMaxSize()
                .then(if (!hidesStatusBar) Modifier.windowInsetsPadding(WindowInsets.statusBars) else Modifier),
        ) {
            val viewport = IntSize(constraints.maxWidth, constraints.maxHeight)
            var zoom by remember(model, model.layout, model.fit, viewport) { mutableStateOf(1f) }
            var pan by remember(model, model.layout, model.fit, viewport) { mutableStateOf(Offset.Zero) }
            val scroll = if (model.layout == PdfModel.Layout.Scroll) rememberLazyListState(initialFirstVisibleItemIndex = model.page) else null
            var renderZoom by remember(model) { mutableStateOf(1f) }
            LaunchedEffect(zoom) {
                delay(180)
                renderZoom = when {
                    zoom <= 1f -> 1f
                    zoom <= 2f -> 2f
                    else -> 3f
                }
            }

            PdfPagesHost(
                model = model,
                scroll = scroll,
                zoom = zoom,
                pan = pan,
                viewport = viewport,
                renderZoom = renderZoom,
                onZoomPan = { nextZoom, nextPan -> zoom = nextZoom; pan = nextPan },
                onToggleChrome = {
                    if (model.selection != null || model.editingMark != null) {
                        model.clearSelection()
                    } else {
                        chrome = !chrome
                    }
                },
            )
        }

        AnimatedVisibility(chrome, enter = fadeIn(app.yuyue.design.YYMotion.quick()), exit = fadeOut(app.yuyue.design.YYMotion.exit())) {
            Bars(
                model = model,
                close = close,
                openToc = { tocTab = 0 },
                openSearch = { searchShown = true },
                lockLandscape = lockLandscape,
                toggleLandscape = { lockLandscape = !lockLandscape },
                hidesStatusBar = hidesStatusBar,
                toggleHidesStatusBar = { hidesStatusBar = !hidesStatusBar },
            )
        }

        // Floating selection / mark-edit bar
        if (model.selection != null || model.editingMark != null) {
            PdfSelectionBar(
                selection = model.selection,
                editingMark = model.editingMark,
                activeStyle = model.lastStyle,
                onPickStyle = { model.pickStyle(it) },
                onWriteThought = { model.writeThoughtOnActive() },
                onReadFromHere = { model.readFromActiveSelection() },
                onCopy = { model.copyActiveText() },
                onDeleteMark = model.editingMark?.let { mk -> { model.deleteMark(mk) } },
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(horizontal = 14.dp)
                    .padding(bottom = if (chrome) 106.dp else 20.dp),
            )
        }

        // Top Undo / info toast
        model.toast?.let {
            UndoToast(
                toast = it,
                undo = { model.undoToast() },
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .windowInsetsPadding(WindowInsets.statusBars)
                    .padding(start = 16.dp, end = 16.dp, top = if (chrome) 54.dp else 8.dp),
            )
        }

        // Cross-device progress banner
        val elsewhere = model.elsewhere
        if (elsewhere != null && model.selection == null && model.editingMark == null) {
            PdfElsewhereCard(
                progress = elsewhere,
                herePage = model.page,
                pageCount = model.pageCount,
                stay = { model.dismissElsewhere() },
                jump = { model.jumpElsewhere() },
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .padding(horizontal = 16.dp)
                    .padding(bottom = if (chrome) 104.dp else 18.dp),
            )
        }
    }

    // Sheets & dialogs
    tocTab?.let { initialTab ->
        PdfTocAndNotesSheet(model = model, initialTab = initialTab, onDismiss = { tocTab = null })
    }
    if (searchShown) {
        PdfSearchSheet(model = model, onDismiss = { searchShown = false })
    }
    model.writingMark?.let { mark ->
        ThoughtDialog(
            initial = mark.note ?: "",
            quote = mark.text,
            subtitle = "${model.title} · ${t("第 %lld 页", mark.start.sentence.toInt() + 1)}",
            currentStyle = mark.style,
            onStyleChange = { model.setMarkStyle(mark, it) },
            done = { edited ->
                if (edited != null) model.setMarkNote(mark, edited)
                model.writingMark = null
            },
        )
    }
    model.player?.let { app.yuyue.reader.PlayerFailure(it) }
    if (model.pageCount == 0) app.yuyue.shelf.BookFailure(model.failure, close)
    else model.failure?.let { app.yuyue.shelf.FailureDialog(it) { model.failure = null } }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PdfPagesHost(
    model: PdfModel,
    scroll: LazyListState?,
    zoom: Float,
    pan: Offset,
    viewport: IntSize,
    renderZoom: Float,
    onZoomPan: (Float, Offset) -> Unit,
    onToggleChrome: () -> Unit,
) {
    val context = LocalContext.current
    val hostView = LocalView.current
    val density = LocalDensity.current
    val latestZoom by rememberUpdatedState(zoom)
    val latestViewport by rememberUpdatedState(viewport)
    val latestOnToggleChrome by rememberUpdatedState(onToggleChrome)
    fun playTurnFeedback() {
        PageTurnSound.play(context)
        if (PageTurnPrefs.haptic) {
            hostView.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        }
    }
    fun handlePagedTap(vx: Float, vy: Float) {
        if (model.selection != null || model.editingMark != null) {
            model.clearSelection()
            return
        }
        val vp = latestViewport
        if (latestZoom <= 1.05f && vp.width > 0 && vp.height > 0) {
            when (PageTurnPrefs.tapZone.action(vx.toDouble(), vy.toDouble(), vp.width.toDouble(), vp.height.toDouble(), rtl = false, swapHorizontal = PageTurnPrefs.tapSwap)) {
                TapTurnAction.PREV -> {
                    if (model.turn(forward = false)) playTurnFeedback()
                    return
                }
                TapTurnAction.NEXT -> {
                    if (model.turn(forward = true)) playTurnFeedback()
                    return
                }
                TapTurnAction.MENU -> Unit
            }
        }
        latestOnToggleChrome()
    }

    var curZoom by remember(model, model.layout) { mutableStateOf(zoom) }
    var curPan by remember(model, model.layout) { mutableStateOf(pan) }
    curZoom = zoom
    curPan = pan

    Box(
        Modifier
            .fillMaxSize()
            .pointerInput(model, model.layout) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                    var pinching = false
                    var drag = Offset.Zero
                    var panGesture: Boolean? = null
                    do {
                        val event = awaitPointerEvent(PointerEventPass.Initial)
                        if (model.isDraggingHandle) continue
                        val fingers = event.changes.count { it.pressed && it.previousPressed }
                        val delta = event.calculatePan()
                        val multiTouch = event.changes.count { it.pressed } >= 2
                        val paged = model.layout.isPaged
                        if (multiTouch) pinching = true
                        if (!pinching && panGesture == null && fingers == 1 && curZoom > 1f) {
                            drag += delta
                            if (drag.getDistance() >= viewConfiguration.touchSlop) {
                                panGesture = paged || abs(drag.x) > abs(drag.y)
                            }
                        }
                        val atVerticalEdge = panGesture == false && scroll != null &&
                            ((delta.y < 0 && !scroll.canScrollForward) || (delta.y > 0 && !scroll.canScrollBackward))
                        val dragging = fingers == 1 && (panGesture == true || atVerticalEdge)
                        if ((pinching || dragging) && fingers > 0) {
                            val nextZoom = (curZoom * event.calculateZoom()).coerceIn(1f, 4f)
                            val centroid = event.calculateCentroid(useCurrent = false)
                            val move = when {
                                pinching || paged -> delta
                                atVerticalEdge -> Offset(0f, delta.y)
                                else -> Offset(delta.x, 0f)
                            }
                            val next = centroid - (centroid - curPan) * (nextZoom / curZoom) + move
                            val clamped = Offset(
                                next.x.coerceIn(size.width * (1f - nextZoom), 0f),
                                next.y.coerceIn(size.height * (1f - nextZoom), 0f),
                            )
                            curZoom = nextZoom
                            curPan = clamped
                            onZoomPan(nextZoom, clamped)
                            event.changes.forEach { if (it.position != it.previousPosition) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                }
            },
    ) {
        val pageLayer = Modifier
            .fillMaxSize()
            .graphicsLayer {
                transformOrigin = TransformOrigin(0f, 0f)
                scaleX = zoom
                scaleY = zoom
                translationX = pan.x.coerceIn(size.width * (1f - zoom), 0f)
                translationY = pan.y.coerceIn(size.height * (1f - zoom), 0f)
            }
        when (model.layout) {
            PdfModel.Layout.Scroll -> {
                val state = checkNotNull(scroll)
                LaunchedEffect(state) { snapshotFlow { state.firstVisibleItemIndex }.collect { model.seen(it) } }
                LaunchedEffect(model.target) { model.target?.let { state.animateScrollToItem(it); model.target = null } }
                LazyColumn(
                    state = state,
                    modifier = pageLayer,
                    contentPadding = PaddingValues(vertical = if (model.fit == PdfFit.Width) 8.dp else 0.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(model.pageCount, key = { it }) { i -> Page(model, i, viewport, renderZoom, onToggleChrome) }
                }
            }
            PdfModel.Layout.Single, PdfModel.Layout.Double -> {
                key(model.layout) {
                    val twoUp = model.layout == PdfModel.Layout.Double
                    val spreadCount = PdfPaging.spreadCount(model.pageCount, twoUp)
                    val initialSpread = PdfPaging.spreadIndex(model.page, model.pageCount, twoUp)
                    val state = rememberPagerState(initialPage = initialSpread) { spreadCount }
                    var lastObservedSpread by remember { mutableIntStateOf(initialSpread) }
                    var lastProgrammaticSpread by remember { mutableIntStateOf(initialSpread) }
                    LaunchedEffect(state, twoUp) {
                        snapshotFlow { state.currentPage }.collect { spreadIdx ->
                            val pages = PdfPaging.pagesInSpread(spreadIdx, model.pageCount, twoUp)
                            val first = pages.firstOrNull() ?: return@collect
                            if (model.page !in pages) {
                                model.seen(first)
                            }
                            if (spreadIdx != lastObservedSpread) {
                                if (spreadIdx != lastProgrammaticSpread) {
                                    playTurnFeedback()
                                }
                                lastObservedSpread = spreadIdx
                                lastProgrammaticSpread = -1
                            }
                        }
                    }
                    LaunchedEffect(model.target, twoUp) {
                        model.target?.let { targetPage ->
                            val targetSpread = PdfPaging.spreadIndex(targetPage, model.pageCount, twoUp)
                            model.target = null
                            if (targetSpread != state.currentPage) {
                                lastProgrammaticSpread = targetSpread
                                if (app.yuyue.reader.EInk.on) state.scrollToPage(targetSpread)
                                else state.animateScrollToPage(targetSpread)
                            }
                        }
                    }
                    val spreadGapDp = 6.dp
                    val spreadGapPx = with(density) { spreadGapDp.roundToPx() }
                    HorizontalPager(
                        state = state,
                        modifier = pageLayer,
                        userScrollEnabled = zoom <= 1f && !model.isDraggingHandle,
                    ) { spreadIdx ->
                        var slotOriginInWindow by remember { mutableStateOf(Offset.Zero) }
                        Box(
                            Modifier
                                .fillMaxSize()
                                .onGloballyPositioned { slotOriginInWindow = it.positionInWindow() }
                                .pointerInput(spreadIdx, twoUp) {
                                    detectTapGestures(onTap = { pos -> handlePagedTap(pos.x, pos.y) })
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            val pages = PdfPaging.pagesInSpread(spreadIdx, model.pageCount, twoUp)
                            if (pages.size <= 1) {
                                val p = pages.firstOrNull() ?: return@Box
                                var pageOrigin by remember(p) { mutableStateOf(Offset.Zero) }
                                Page(
                                    model = model,
                                    i = p,
                                    viewport = viewport,
                                    renderZoom = renderZoom,
                                    onToggleChrome = onToggleChrome,
                                    columns = if (twoUp) 2 else 1,
                                    spreadGapPx = if (twoUp) spreadGapPx else 0,
                                    onBlankTap = { local ->
                                        handlePagedTap(
                                            pageOrigin.x - slotOriginInWindow.x + local.x,
                                            pageOrigin.y - slotOriginInWindow.y + local.y,
                                        )
                                    },
                                    modifier = Modifier.onGloballyPositioned { pageOrigin = it.positionInWindow() },
                                )
                            } else {
                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(spreadGapDp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    for (p in pages) {
                                        var pageOrigin by remember(p) { mutableStateOf(Offset.Zero) }
                                        Page(
                                            model = model,
                                            i = p,
                                            viewport = viewport,
                                            renderZoom = renderZoom,
                                            onToggleChrome = onToggleChrome,
                                            columns = 2,
                                            spreadGapPx = spreadGapPx,
                                            onBlankTap = { local ->
                                                handlePagedTap(
                                                    pageOrigin.x - slotOriginInWindow.x + local.x,
                                                    pageOrigin.y - slotOriginInWindow.y + local.y,
                                                )
                                            },
                                            modifier = Modifier.onGloballyPositioned { pageOrigin = it.positionInWindow() },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/** 夜间: the page's colours turned round, so white paper reads dark. */
private val invert = ColorMatrix(floatArrayOf(-1f, 0f, 0f, 0f, 255f, 0f, -1f, 0f, 0f, 255f, 0f, 0f, -1f, 0f, 255f, 0f, 0f, 0f, 1f, 0f))

@Composable
private fun Page(
    model: PdfModel,
    i: Int,
    viewport: IntSize,
    renderZoom: Float,
    onToggleChrome: () -> Unit,
    columns: Int = 1,
    spreadGapPx: Int = 0,
    onBlankTap: ((Offset) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val revision = model.cropRevision
    val ratio = model.aspect(i).toFloat().coerceIn(0.25f, 4f)
    val pageWidth = model.fit.pageWidth(viewport.width, viewport.height, ratio, columns, spreadGapPx)
    val pageHeight = (pageWidth / ratio).roundToInt().coerceAtLeast(1)
    val width = (pageWidth * renderZoom).roundToInt().coerceIn(1, 3000)
    var rendered by remember(model, i) { mutableStateOf<Pair<Bitmap, PdfCropRect>?>(null) }
    var pageLayout by remember(model, i) { mutableStateOf<PdfPageLayout?>(null) }

    LaunchedEffect(i, width, model.cropMargins, revision) {
        rendered = model.render(i, width)
    }
    LaunchedEffect(i, model.layoutVersion) {
        pageLayout = model.loadPageLayout(i)
    }

    val b = rendered?.first
    val crop = rendered?.second ?: model.activeCropRect(i)
    val overflow = when {
        pageWidth > viewport.width -> Modifier.horizontalScroll(rememberScrollState())
        model.layout.isPaged && pageHeight > viewport.height -> Modifier.verticalScroll(rememberScrollState())
        else -> Modifier
    }
    val pageSize = with(LocalDensity.current) { Modifier.size(pageWidth.toDp(), pageHeight.toDp()) }
    Box(modifier.then(overflow).then(pageSize)) {
        if (b != null) {
            Image(
                bitmap = b.asImageBitmap(),
                contentDescription = t("第 %lld 页", i + 1),
                modifier = Modifier.fillMaxSize().background(Color.White),
                contentScale = ContentScale.FillBounds,
                colorFilter = if (model.night) ColorFilter.colorMatrix(invert) else null,
            )
        } else {
            Box(Modifier.fillMaxSize().background(if (model.night) Color(0xFF2A2A2A) else Color.White))
        }
        PdfPageOverlay(
            pageIndex = i,
            layout = pageLayout,
            crop = crop,
            marks = model.marks,
            activeSearchHit = model.activeSearchHit,
            selection = model.selection,
            editingMarkId = model.editingMark?.id,
            night = model.night,
            onToggleChrome = onToggleChrome,
            onBlankTap = onBlankTap,
            onTapMark = { model.openMarkForEdit(it) },
            onLongPressSelect = { nx, ny -> model.selectAt(i, nx, ny) },
            onUpdateSelection = { s, e -> model.updateSelectionRange(i, s, e) },
            onDraggingHandleChange = { model.isDraggingHandle = it },
        )
    }
}

@Composable
private fun Bars(
    model: PdfModel,
    close: () -> Unit,
    openToc: () -> Unit,
    openSearch: () -> Unit,
    lockLandscape: Boolean,
    toggleLandscape: () -> Unit,
    hidesStatusBar: Boolean,
    toggleHidesStatusBar: () -> Unit,
) {
    var showMenu by remember { mutableStateOf(false) }
    var sliding by remember { mutableStateOf<Float?>(null) }
    var volumeKeys by rememberPref(PageTurnPrefs.VOLUME_KEYS_KEY, PageTurnPrefs.VOLUME_KEYS_DEFAULT)
    Box(Modifier.fillMaxSize()) {
        Row(
            Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .background(YY.c.card.copy(alpha = 0.96f))
                .windowInsetsPadding(WindowInsets.statusBars)
                .padding(horizontal = 4.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.close, t("关闭"), tint = YY.c.t1, modifier = Modifier.size(44.dp).clickable(onClick = close).padding(12.dp))
            Text(
                model.title,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Icon(Icons.search, t("书内搜索"), tint = YY.c.t1, modifier = Modifier.size(44.dp).clickable(onClick = openSearch).padding(12.dp))
            Icon(Icons.list, t("目录"), tint = YY.c.t1, modifier = Modifier.size(44.dp).clickable(onClick = openToc).padding(12.dp))
            Box {
                Icon(Icons.textSize, t("显示"), tint = YY.c.t1, modifier = Modifier.size(44.dp).clickable { showMenu = true }.padding(12.dp))
                DropdownMenu(showMenu, { showMenu = false }, containerColor = YY.c.card) {
                    for (l in PdfModel.Layout.entries) DropdownMenuItem(
                        text = { Text(l.title, color = YY.c.t1) },
                        trailingIcon = { if (l == model.layout) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { model.changeLayout(l); showMenu = false },
                    )
                    for (fit in PdfFit.entries) DropdownMenuItem(
                        text = { Text(when (fit) {
                            PdfFit.Width -> t("适应宽度")
                            PdfFit.Height -> t("适应高度")
                            PdfFit.Page -> t("适应整页")
                        }, color = YY.c.t1) },
                        trailingIcon = { if (fit == model.fit) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { model.changeFit(fit); showMenu = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("锁定横屏"), color = YY.c.t1) },
                        trailingIcon = { if (lockLandscape) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { showMenu = false; toggleLandscape() },
                    )
                    DropdownMenuItem(
                        text = { Text(t("自动切白边"), color = YY.c.t1) },
                        leadingIcon = { Icon(Icons.crop, null, tint = if (model.cropMargins) YY.tint.accent else YY.c.t2, modifier = Modifier.size(18.dp)) },
                        trailingIcon = { if (model.cropMargins) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { model.changeCropMargins(!model.cropMargins); showMenu = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("夜间"), color = YY.c.t1) },
                        trailingIcon = { if (model.night) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { model.changeNight(!model.night); showMenu = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("隐藏状态栏"), color = YY.c.t1) },
                        trailingIcon = { if (hidesStatusBar) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { toggleHidesStatusBar(); showMenu = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("音量键翻页"), color = YY.c.t1) },
                        trailingIcon = { if (volumeKeys) Icon(Icons.check, null, tint = YY.tint.accent) },
                        onClick = { volumeKeys = !volumeKeys; showMenu = false },
                    )
                }
            }
        }
        Column(
            Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(YY.c.card.copy(alpha = 0.96f))
                .windowInsetsPadding(WindowInsets.navigationBars)
                .padding(vertical = 6.dp),
        ) {
            model.readingLine?.let { rl ->
                var nowMs by remember(rl) { mutableStateOf(rl.atMs) }
                LaunchedEffect(rl) {
                    while (rl.playing && rl.durationMs > 0) {
                        delay(50)
                        nowMs = android.os.SystemClock.elapsedRealtime()
                    }
                }
                val curMs = if (rl.playing) rl.elapsedMs + (nowMs - rl.atMs).coerceAtLeast(0L) else rl.elapsedMs
                val spokenChars = when {
                    rl.text.isEmpty() -> 0
                    rl.durationMs <= 0 -> if (rl.playing) 1 else 0
                    curMs >= rl.durationMs -> rl.text.length
                    curMs <= 0 && !rl.playing -> 0
                    else -> kotlin.math.ceil((curMs / rl.durationMs).coerceIn(0.0, 1.0) * rl.text.length)
                        .toInt().coerceIn(1, rl.text.length)
                }
                Text(
                    text = buildAnnotatedString {
                        if (spokenChars > 0) {
                            withStyle(SpanStyle(color = YY.tint.accent, fontWeight = FontWeight.Medium)) {
                                append(rl.text.substring(0, spokenChars))
                            }
                        }
                        if (spokenChars < rl.text.length) {
                            withStyle(SpanStyle(color = YY.c.t2)) {
                                append(rl.text.substring(spokenChars))
                            }
                        }
                    },
                    fontSize = 12.5.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }
            Row(
                Modifier.fillMaxWidth().padding(start = 16.dp, end = if (model.player != null) 5.dp else 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                val chapterLabel = model.currentChapter?.title
                val pageSummary = t("第 %lld / %lld 页", ((sliding?.roundToInt() ?: model.page) + 1), model.pageCount)
                Column(Modifier.weight(1f)) {
                    if (!chapterLabel.isNullOrBlank()) {
                        Text(chapterLabel, fontSize = 11.5.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Text(pageSummary, fontSize = 13.sp, style = YY.tnum, color = YY.c.t1)
                }
                if (model.player != null) {
                    Tool(if (model.isPlaying) Icons.pause else Icons.play, if (model.isPlaying) t("暂停") else t("朗读")) { model.togglePlay() }
                    if (model.player.spot != null) {
                        Tool(Icons.previous, t("上一句")) { model.player.skip(false) }
                        Tool(Icons.next, t("下一句")) { model.player.skip(true) }
                        Tool(Icons.close, t("停止朗读")) { model.player.stop() }
                    }
                }
            }
            if (model.pageCount > 1) Slider(
                sliding ?: model.page.toFloat(),
                { sliding = it },
                valueRange = 0f..(model.pageCount - 1).toFloat(),
                onValueChangeFinished = { sliding?.let { model.go(it.roundToInt()) }; sliding = null },
                modifier = Modifier
                    .padding(horizontal = 16.dp)
                    .semantics { contentDescription = t("翻页"); stateDescription = t("第 %lld 页", model.page + 1) },
                colors = SliderDefaults.colors(thumbColor = YY.tint.fill, activeTrackColor = YY.tint.fill, inactiveTrackColor = YY.c.line),
            )
        }
    }
}

@Composable
private fun PdfElsewhereCard(
    progress: uniffi.yuyue_core.Progress,
    herePage: Int,
    pageCount: Int,
    stay: () -> Unit,
    jump: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val deviceName = progress.deviceName?.takeIf { it.isNotBlank() } ?: t("另一台设备")
    val remotePage = progress.position.sentence.toInt().coerceIn(0, maxOf(0, pageCount - 1))
    val heading = if (remotePage >= herePage) t("%@ 上读到了更后面", deviceName) else t("%@ 上改到了更前面", deviceName)
    val remoteLabel = t("第 %lld 页", remotePage + 1)
    val hereLabel = t("第 %lld 页", herePage + 1)
    Column(
        modifier
            .fillMaxWidth()
            .background(YY.c.card, androidx.compose.foundation.shape.RoundedCornerShape(16.dp))
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(heading, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(app.yuyue.me.ago(progress.at), fontSize = 10.5.sp, color = YY.c.t3, style = YY.tnum)
        }
        Row(
            Modifier.padding(top = 8.dp).fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                t("%@%@ · 这台在 %@", "", remoteLabel, hereLabel),
                fontSize = 10.5.sp,
                color = YY.c.t3,
                style = YY.tnum,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            app.yuyue.design.YYButton(t("保持当前位置"), size = app.yuyue.design.ButtonSize.Small, onClick = stay)
            app.yuyue.design.YYButton(t("跳转至最新进度"), kind = app.yuyue.design.ButtonKind.Main, size = app.yuyue.design.ButtonSize.Small, onClick = jump)
        }
    }
}

@Composable
private fun Tool(icon: ImageVector, label: String, onClick: () -> Unit) {
    Icon(icon, label, tint = YY.c.t1, modifier = Modifier.size(44.dp).clickable(onClick = onClick).padding(11.dp))
}
