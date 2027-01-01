package app.yuyue.reader

import android.animation.ObjectAnimator
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.animation.DecelerateInterpolator
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import app.yuyue.BuildConfig
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.LayoutMode
import uniffi.yuyue_core.PageGeometry
import uniffi.yuyue_core.Paging
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.YuyueCore
import kotlin.coroutines.resume
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Shows the book one section at a time and turns its pages (reader contract: native owns
 * everything that moves). The current section's neighbours are kept loaded on both sides, so
 * turning into the next chapter is as quick as turning a page — as on iPhone.
 *
 * Each section is a WebView laid out in pages side by side (`data-yy-paging="native"`). The
 * WebViews never scroll themselves: a drag moves one place along the whole strip of pages,
 * the current section's and its neighbours', and on letting go it settles on a page. Past a
 * section's last page the next section slides in under the same finger.
 */
@SuppressLint("ViewConstructor")
class ReaderPager(context: Context, private val core: YuyueCore, private val bookID: String) : FrameLayout(context) {
    interface Listener {
        /** The visible page changed, or the section was laid out again. */
        fun moved(pager: ReaderPager)
        /** The reader started turning pages themselves. */
        fun turnedByHand(pager: ReaderPager)
        fun pageTouch(down: Boolean) {}
        fun pageResizing() {}
        fun tapped(m: ReaderMessage)
        fun inkReached(page: Int)
        fun selected(m: ReaderMessage)
        fun doubleTapped(m: ReaderMessage)
        /** A section was laid out for the first time: what is drawn in it goes in now. */
        fun sectionReady(page: SectionPage)
        /** Scrolling: the reader moved on down the page (controls away), back up it, or reached an end of it. */
        fun barsAway(away: Boolean)
        /** 气泡: a bubble's avatar or name was tapped (`choice` null), or a name it offers ('' for 别人…). */
        fun bubble(line: uniffi.yuyue_core.BubbleLine, section: Int, choice: String?, x: Double, y: Double) {}
        /** Active highlight boundary handle drag started or ended. */
        fun markDragging(dragging: Boolean, id: String) {}
        /** Active highlight boundary was dragged or expanded to sentence. */
        fun markRange(m: ReaderMessage) {}
        /** Conservative visible text ranges reported by the active reading viewport after settling. */
        fun visibleSpans(spans: List<uniffi.yuyue_core.TextSpan>, section: Int) {}
        /** User tapped an action inside the chapter-top summary headnote. */
        fun chapterSummaryAction(action: String, section: Int) {}
        /** Called when loading the active section fails. */
        fun loadFailed(message: String) {}
        /** Native fallback when the user taps an unready/blank page or the WebView drops a center tap. */
        fun onChromeFallbackTap() {}
    }

    var listener: Listener? = null
    /** Provides the chapter-top summary headnote state for a given section index. */
    var chapterSummaryState: ((Int) -> ChapterSummaryHeadnoteState)? = null
    @Volatile
    var mode: LayoutMode = LayoutMode.PAGINATED
    /** Vertical writing mode (`vertical-rl`): paginated single-column pages laid out along Y inside
     *  the WebView, with horizontal right-to-left paging (swipe right / tap left = next page). */
    @Volatile
    var isVertical: Boolean = false
        set(v) {
            if (field == v) return
            field = v
            cancelInstantHold()
            cancelCover()
            cancelCurl()
            invalidateCurlCache()
        }
    /** Used for the line length, which decides the side margins. */
    @Volatile
    var fontSize = 18.0
    /** 0...1 typography 边距: 1.0 窄 (wide text), 0.5 适中, 0.0 宽 (narrow text). */
    @Volatile
    var readerInsets: uniffi.yuyue_core.ReaderInsets? = null
    var bodyWidth = 0.5
    /** 单栏 / 双栏: two pages side by side when the viewport is wide enough. */
    @Volatile
    var prefersTwoColumns: Boolean = ReaderColumns.DEFAULT
        set(v) {
            if (field == v) return
            field = v
            geometryChanged()
        }
    /** 播客: dialogue scripts keep one centred column. */
    @Volatile
    var chat: Boolean = false
        set(v) {
            if (field == v) return
            field = v
            geometryChanged()
        }
    /** Notifies Compose chrome when effective columns, outer margin, or wide-screen eligibility change. */
    var onGeometryChanged: ((columns: Int, marginDp: Double, canUseTwoColumns: Boolean) -> Unit)? = null
        set(v) {
            field = v
            if (width > 0 && height > 0) notifyGeometry(appliedGeometry ?: geometry())
        }
    /** Top and bottom space the page keeps clear of the system bars, in px. */
    var insetTop = 0
    var insetBottom = 0
    /** 墨水屏 and 沉浸 with still pages: pages switch at once, never slide. */
    var calm = false
        set(v) {
            if (field != v) {
                field = v
                cancelInstantHold()
                if (v) {
                    cancelCover()
                    cancelCurl()
                }
            }
        }
    /** Horizontal pagination transition: slide, cover (with edge shadow), curl (realistic page turn), or none (instant). */
    var pageTurn: PageTurn = PageTurn.SLIDE
        set(v) {
            if (field != v) {
                field = v
                cancelInstantHold()
                cancelCover()
                cancelCurl()
            }
        }
    /** Plays a light synthesized paper turn sound on manual turns when not reading aloud. */
    var soundEnabled: Boolean = false
    var hapticEnabled: Boolean = false
    var isReadingAloud: Boolean = false
    private val instantTurn: Boolean get() = calm || pageTurn == PageTurn.NONE
    private val useCover: Boolean get() = !calm && mode == LayoutMode.PAGINATED && pageTurn == PageTurn.COVER
    private val useCoverOverlay: Boolean get() = useCover || (isVertical && mode == LayoutMode.PAGINATED && !instantTurn)
    private val coverUsesSlide: Boolean get() = isVertical && pageTurn != PageTurn.COVER
    private val useCurl: Boolean get() = !isVertical && !calm && mode == LayoutMode.PAGINATED && pageTurn == PageTurn.CURL
    var background: Int = 0
        set(v) {
            if (field == v) return
            field = v
            cancelInstantHold()
            setBackgroundColor(v)
            loadingCurtain.setBackgroundColor(v)
            (slots + spare).forEach { it.setBackground(v) }
            invalidateCurlCache()
            updatePullCueColors()
        }
    /** Ink & accent colours from the active paper, used for the scrolled chapter-pull cue. */
    var ink: Int = Color.DKGRAY
        set(v) {
            if (field != v) { field = v; updatePullCueColors() }
        }
    var accent: Int = Color.BLACK
        set(v) {
            if (field != v) { field = v; updatePullCueColors() }
        }
    /** Optional chapter title lookup for the pull-to-cross cue. */
    var chapterTitle: ((Int) -> String?)? = null
    /** Bottom clearance in dp above navigation bar so the pull-to-cross cue stays clear of active chrome. */
    var bottomClearanceDp: Float = 28f

    private val scope: CoroutineScope = MainScope()
    private val slots = mutableListOf<SectionPage>()
    private val spare = mutableListOf<SectionPage>()
    var current: SectionPage? = null
        private set(v) {
            val old = field
            field = v
            if (translating && v != null && v !== old && v.section != null) translate(v)
        }
    private data class PendingOpen(
        val section: Int,
        val target: Target,
        val forceReload: Boolean = false,
        val bypassAssetCache: Boolean = false,
    )

    private var pendingOpen: PendingOpen? = null
    private var pendingOpenRunnable: Runnable? = null
    private var pinnedPosition: Position? = null
    private var closed = false
    private var rendererCrashRetries = 0
    private var stalledLoadRetries = 0
    private var appliedGeometry: PageGeometry? = null

    /** The place along the strip, in pages of the current section: 0 is its first page,
     *  -1 the previous section's last, pageCount the next section's first. */
    private var position = 0f
    private var animator: ValueAnimator? = null
    private var scrollAnimator: ValueAnimator? = null
    private var verticalAnimator: ValueAnimator? = null
    private var pendingManualSound = false
    /** Pending tap turn across a section edge while the neighbour WebView is still settling (+1 / -1 / 0). */
    private var pendingTurn = 0
    /** True when the current touch began inside a horizontally scrollable Markdown table. */
    private var touchOverScrollableTable = false
    /** Monotonic gesture token so stale async `canScrollTableAt` callbacks cannot poison later touches. */
    private var touchSeq = 0
    /** Active pointer ID tracked across horizontal drags so multi-touch or palm lifts stay smooth. */
    private var activePointerId = MotionEvent.INVALID_POINTER_ID

    // Cover transition overlay (single recycled viewport snapshot + trailing edge shadow).
    private var coverBitmap: android.graphics.Bitmap? = null
    private var coverDrawable: android.graphics.drawable.BitmapDrawable? = null
    private var coverActive = false
    private var coverForward = true
    private var coverFromPos = 0f
    private var coverTargetPos = 0f
    private var coverProgress = 0f
    private var coverTargetWebView: View? = null
    // Atomic instant-turn hold: keeps the outgoing page on `coverOverlay` until Chromium finishes
    // rasterizing the destination viewport tiles after an instant scrollTo(), preventing half-page
    // checkerboarding on e-ink displays.
    private var instantHoldActive = false
    private var instantHoldToken = 0L
    private var instantHoldPendingMoved = false
    private var instantHoldWatchdog: Runnable? = null
    private val coverOverlay = android.widget.ImageView(context).apply {
        scaleType = android.widget.ImageView.ScaleType.FIT_XY
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        outlineProvider = null
        translationZ = Z_COVER_OVER
    }
    private val coverShadowDrawable = GradientDrawable(
        GradientDrawable.Orientation.LEFT_RIGHT,
        intArrayOf(0x36000000, 0x16000000, 0x00000000),
    )
    private val coverShadow = View(context).apply {
        background = coverShadowDrawable
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        outlineProvider = null
        translationZ = Z_COVER_SHADOW
    }

    // Realistic page-curl overlay (recycled bitmaps + single-slot backward cache).
    private data class CurlCacheKey(val section: Int, val page: Int, val width: Int, val height: Int, val version: Int)
    private var curlBitmap: android.graphics.Bitmap? = null
    private var lastTapCurlMs = 0L
    private var rapidTapCurlStreak = 0
    private var curlUnderBitmap: android.graphics.Bitmap? = null
    private var curlBackBitmap: android.graphics.Bitmap? = null
    private var curlCacheBitmap: android.graphics.Bitmap? = null
    private var curlCacheKey: CurlCacheKey? = null
    private var curlCacheVersion = 0
    private var curlActive = false
    private var curlForward = true
    private var curlIsTap = false
    private var curlTwoPage = false
    private var curlCorner = PageCurlCorner.BOTTOM_RIGHT
    private var curlFromPos = 0f
    private var curlTargetPos = 0f
    private var curlProgress = 0f
    private var curlTouchPoint = CurlPt(0f, 0f)
    private var dragStartY = 0f
    private val curlView = PageCurlView(context).apply {
        outlineProvider = null
        translationZ = Z_CURL_VIEW
    }
    /** Solid paper-colored mask shown while a freshly loaded section jumps to its target,
     *  keeping every WebView at alpha=1 so Android never skips drawing/painting Chromium. */
    private val loadingCurtain = BookOpeningCurtain(context).apply {
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        outlineProvider = null
        translationZ = Z_LOADING_CURTAIN
    }
    private var curtainWatchdog: Job? = null
    private var curtainRevealToken = 0L
    private var curtainRevealWatchdog: Runnable? = null
    private var firstPageReady = false

    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val minFling = ViewConfiguration.get(context).scaledMinimumFlingVelocity
    private var downX = 0f
    private var downY = 0f
    private var startPosition = 0f
    private var dragging = false
    private var velocity: VelocityTracker? = null

    // Scrolled vertical pull-to-cross state.
    private var downAtTop = false
    private var downAtBottom = false
    private var pulling = false
    private var pullDir = 0 // +1 = forward (pull up at bottom), -1 = backward (pull down at top)
    private var pullStartY = 0f
    private var pullArmed = false
    private var verticalTransitioning = false
    private var continuousSwitching = false
    private var continuousTarget: SectionPage? = null
    private var continuousPaintToken = 0L
    private var pendingContinuousEdge: Pair<Boolean, Int>? = null

    private val pullCueBg = GradientDrawable()
    private val pullCueArrow = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        typeface = Typeface.DEFAULT_BOLD
        includeFontPadding = false
    }
    private val pullCueLabel = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        includeFontPadding = false
    }
    private val pullCue = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val d = resources.displayMetrics.density
        val padH = (14f * d).roundToInt()
        val padV = (7f * d).roundToInt()
        setPadding(padH, padV, padH, padV)
        pullCueBg.cornerRadius = 999f * d
        background = pullCueBg
        addView(pullCueArrow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            marginEnd = (6f * d).roundToInt()
        })
        addView(pullCueLabel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        alpha = 0f
        visibility = View.GONE
        isClickable = false
        isFocusable = false
        outlineProvider = null
        translationZ = Z_PULL_CUE
    }

    init {
        val shadowWidth = (22f * resources.displayMetrics.density).roundToInt()
        addView(coverOverlay, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(coverShadow, LayoutParams(shadowWidth, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(curlView, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(loadingCurtain, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        addView(pullCue, LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_HORIZONTAL or Gravity.BOTTOM))
        updatePullCueColors()
    }

    // MARK: Geometry

    fun geometry(): PageGeometry {
        val density = resources.displayMetrics.density
        val widthDp = width / density.toDouble()
        val heightDp = height / density.toDouble()
        val columns = ReaderColumns.columnCount(
            widthDp = widthDp,
            heightDp = heightDp,
            prefersTwoColumns = prefersTwoColumns,
            chat = chat,
            mode = mode,
            vertical = isVertical,
        )
        val margin = ReaderColumns.sideMargin(widthDp, fontSize, columns, bodyWidth)
        val top = (insetTop / density + 28).roundToInt().toDouble()
        val extraBottom = if (mode == LayoutMode.SCROLLED) 68.0 else 44.0
        val bottom = (insetBottom / density + extraBottom).roundToInt().toDouble()
        return uniffi.yuyue_core.resolveReaderGeometry(
            PageGeometry(Paging.NATIVE, margin, top, bottom, columns, calm),
            readerInsets, widthDp, heightDp, 0.0,
        )
    }

    internal fun recordGeometry(g: PageGeometry) {
        if (width <= 0 || height <= 0) return
        appliedGeometry = g
        notifyGeometry(g)
    }

    private fun notifyGeometry(g: PageGeometry) {
        val density = resources.displayMetrics.density
        val canTwo = if (width > 0 && height > 0) {
            ReaderColumns.canUseTwoColumns(width / density.toDouble(), height / density.toDouble())
        } else {
            false
        }
        onGeometryChanged?.invoke(g.columns.toInt(), g.margin, canTwo)
    }

    private fun geometryChanged() {
        if (width <= 0 || height <= 0) return
        val g = geometry()
        if (g == appliedGeometry) {
            notifyGeometry(g)
            return
        }
        val first = appliedGeometry == null
        appliedGeometry = g
        notifyGeometry(g)
        if (!first) {
            apply(
                org.json.JSONObject()
                    .put("margin", g.margin)
                    .put("marginShift", g.marginShift)
                    .put("top", g.top)
                    .put("bottom", g.bottom)
                    .put("cols", g.columns.toInt()),
            )
        }
    }

    // MARK: Opening

    private fun showLoadingCurtain() {
        if (closed) return
        cancelCurtainReveal()
        curtainWatchdog?.cancel()
        loadingCurtain.setBackgroundColor(background)
        loadingCurtain.visibility = View.VISIBLE
        if (!firstPageReady) loadingCurtain.showBook()
        loadingCurtain.translationZ = Z_LOADING_CURTAIN
        curtainWatchdog = scope.launch {
            // Give the first document's WebView startup and ready probe cycle time to complete.
            delay(if (firstPageReady) 4000L else 10000L)
            if (!closed && current?.isReady != true) {
                current?.nudgeIfStalled()
            }
            hideLoadingCurtain()
        }
    }

    private fun hideLoadingCurtain() {
        cancelCurtainReveal()
        curtainWatchdog?.cancel()
        curtainWatchdog = null
        loadingCurtain.hideBook()
        loadingCurtain.visibility = View.GONE
    }

    private fun cancelCurtainReveal() {
        curtainRevealToken++
        curtainRevealWatchdog?.let { removeCallbacks(it) }
        curtainRevealWatchdog = null
    }

    private fun revealCurrentPageAfterPaint(page: SectionPage, expectedGen: Int) {
        cancelCurtainReveal()
        val token = curtainRevealToken
        fun finishReveal() {
            if (token != curtainRevealToken) return
            cancelCurtainReveal()
            if (closed) return
            if (page === current && page.generation == expectedGen) {
                render()
                page.webView.invalidate()
                hideLoadingCurtain()
                if (slots.size == 1) loadNeighbours()
                else if (mode == LayoutMode.SCROLLED) syncContinuousNeighbors(page)
            } else {
                hideLoadingCurtain()
            }
        }
        val fallback = Runnable { finishReveal() }
        curtainRevealWatchdog = fallback
        postDelayed(fallback, 250L)
        page.webView.invalidate()
        runCatching {
            page.webView.postVisualStateCallback(token, object : android.webkit.WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    if (closed || requestId != curtainRevealToken) return
                    if (page === current && page.generation == expectedGen) {
                        render()
                        page.webView.invalidate()
                    }
                    postOnAnimation { finishReveal() }
                }
            })
        }.onFailure {
            finishReveal()
        }
    }

    /** Ensures a newly added or resized WebView has exact pager bounds synchronously before loadUrl(),
     *  so Chromium never boots `reader.js` against a 0×0 viewport. */
    private fun ensureWebViewBounds(view: ReaderWebView) {
        val w = width
        val h = height
        if (w <= 0 || h <= 0) return
        if (view.width != w || view.height != h) {
            view.measure(
                MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY),
            )
            view.layout(0, 0, w, h)
        }
    }

    private fun flushPendingOpenIfReady() {
        if (closed || !OpenReadinessPolicy.canOpenNow(width, height, isAttachedToWindow)) return
        val pending = pendingOpen ?: return
        pendingOpen = null
        cancelPendingOpenRunnable()
        val runnable = Runnable {
            pendingOpenRunnable = null
            if (!closed) {
                open(
                    section = pending.section,
                    target = pending.target,
                    forceReload = pending.forceReload,
                    bypassAssetCache = pending.bypassAssetCache,
                )
            }
        }
        pendingOpenRunnable = runnable
        post(runnable)
    }

    /** Forces a repaint/wake of the active WebView after Compose entrance transitions settle. */
    fun nudgeActiveWebView() {
        if (closed) return
        val cur = current ?: return
        ensureWebViewBounds(cur.webView)
        cur.webView.alpha = 1f
        cur.webView.invalidate()
        if (!cur.isReady) {
            cur.nudgeIfStalled()
        }
    }

    private fun pin(section: Int, target: Target) {
        pinnedPosition = when (target) {
            is Target.Sentence -> Position(maxOf(0, section).toUInt(), maxOf(0, target.sentence).toUInt())
            else -> null
        }
    }

    private fun cancelPendingOpenRunnable() {
        pendingOpenRunnable?.let { removeCallbacks(it) }
        pendingOpenRunnable = null
    }

    fun open(section: Int, target: Target, forceReload: Boolean = false, bypassAssetCache: Boolean = false) {
        if (closed) return
        pin(section, target)
        if (!forceReload) {
            rendererCrashRetries = 0
            stalledLoadRetries = 0
        }
        if (!OpenReadinessPolicy.canOpenNow(width, height, isAttachedToWindow)) {
            pendingOpen = PendingOpen(section, target, forceReload, bypassAssetCache)
            return
        }
        pendingOpen = null
        cancelPendingOpenRunnable()
        pendingTurn = 0
        endTouchTracking()
        cancelAnimator()
        scrollAnimator?.cancel()
        scrollAnimator = null
        cancelCover()
        cancelCurl()
        resetVerticalPull()
        (slots + spare).forEach {
            it.webView.hasTextSelection = false
            it.webView.isDraggingMark = false
            it.webView.actionModeInTouch = false
        }
        if (!forceReload) {
            val existing = slots.firstOrNull { it.section == section && it.isReady }
            if (existing != null) {
                hideLoadingCurtain()
                val prevSection = current?.section
                val prevPage = current?.page
                val switchedSection = existing !== current
                val canHold = InstantTurnPolicy.shouldHoldForRaster(
                    mode = mode,
                    instantTurn = instantTurn,
                    einkMode = EInk.on,
                    width = width,
                    height = height,
                    curtainVisible = loadingCurtain.visibility == View.VISIBLE,
                    overlayActive = coverActive || curlActive,
                )
                val holding = if (switchedSection && canHold) beginInstantHoldSnapshot() else false
                if (switchedSection) {
                    current = existing
                    loadNeighbours()
                    if (holding) bringInstantHoldToFront()
                }
                scope.launch {
                    existing.go(target)
                    if (!closed && current === existing) {
                        val movedPage = switchedSection || existing.section != prevSection || existing.page != prevPage
                        val holdNow = holding || (movedPage && canHold && beginInstantHoldSnapshot())
                        position = existing.page.toFloat()
                        render()
                        if (holdNow && movedPage) {
                            armInstantHoldReveal(existing.webView, switchedSection = switchedSection, deferMoved = true)
                        } else {
                            if (holdNow || instantHoldActive) cancelInstantHold(flushMoved = false)
                            listener?.moved(this@ReaderPager)
                        }
                    } else if (holding) {
                        cancelInstantHold(flushMoved = false)
                    }
                }
                return
            }
        }
        cancelInstantHold(flushMoved = false)
        // Reuse one active page directly (stopLoading + loadUrl) instead of recycling it through
        // `about:blank` and popping the same WebView back synchronously, which can race in Chromium.
        val page = current ?: slots.firstOrNull() ?: makePage()
        slots.filter { it !== page }.forEach(::recycle)
        slots.clear()
        page.webView.translationX = 0f
        page.webView.translationY = 0f
        page.webView.visibility = View.VISIBLE
        ensureWebViewBounds(page.webView)
        slots += page
        current = page
        position = 0f
        showLoadingCurtain()
        render()
        page.load(bookID, section, target, bypassAssetCache = bypassAssetCache)
    }

    /** Moves to a section and place, e.g. from 目录 or a link. */
    fun show(section: Int, target: Target) = open(section, target)

    /** Set by ReaderModel when the book format can contain scrollable Markdown tables. */
    var mayHaveScrollableTables = false
    private val prevSectionCache = HashMap<Int, Int?>()
    private val nextSectionCache = HashMap<Int, Int?>()

    /** The words changed underneath (替换规则): loads the sections again, at the same place. */
    fun reload() {
        invalidateCurlCache()
        prevSectionCache.clear()
        nextSectionCache.clear()
        val here = here() ?: return
        open(here.section.toInt(), Target.Sentence(here.sentence.toInt()), forceReload = true)
    }

    private fun previous(of: Int): Int? =
        prevSectionCache.getOrPut(of) { runCatching { core.previousSection(bookID, of.toUInt(), false) }.getOrNull()?.toInt() }
    private fun next(of: Int): Int? =
        nextSectionCache.getOrPut(of) { runCatching { core.nextSection(bookID, of.toUInt(), false) }.getOrNull()?.toInt() }

    /** Keeps the sections on either side of the current one loaded, and lets the others go. */
    private fun loadNeighbours() {
        val cur = current ?: return
        val section = cur.section ?: return
        val wanted = mutableListOf<SectionPage>()
        previous(section)?.let { wanted += pageFor(it, Target.End) }
        wanted += cur
        next(section)?.let { wanted += pageFor(it, Target.Start) }
        slots.filter { it !in wanted }.forEach(::recycle)
        slots.clear()
        slots += wanted
        if (mode == LayoutMode.SCROLLED) {
            // Only mount continuous preview iframes on the active current WebView (avoids spawning 6-18 iframes on offscreen neighbors).
            syncContinuousNeighbors(cur)
            previousSlot?.takeIf { it.isReady }?.call("yy.scrollToSectionEdge('end')")
            nextSlot?.takeIf { it.isReady }?.call("yy.scrollToSectionEdge('start')")
        }
        render()
    }

    val hasAnyContinuousNeighbor: Boolean
        get() {
            if (mode != LayoutMode.SCROLLED) return false
            val sec = current?.section ?: return false
            return previous(sec) != null || next(sec) != null
        }

    private fun continuousNeighborChain(from: Int, forward: Boolean, limit: Int = 3): List<String> {
        val urls = mutableListOf<String>()
        var cursor = from
        repeat(limit) {
            val step = if (forward) next(cursor) else previous(cursor)
            if (step == null || step == cursor) return urls
            urls += "'$step.html?yy-preview=1'"
            cursor = step
        }
        return urls
    }

    private fun continuousNeighborArgs(section: Int): Pair<String, String> {
        val prevChain = continuousNeighborChain(section, forward = false)
        val nextChain = continuousNeighborChain(section, forward = true)
        val pArg = if (prevChain.isEmpty()) "null" else "[${prevChain.joinToString(",")}]"
        val nArg = if (nextChain.isEmpty()) "null" else "[${nextChain.joinToString(",")}]"
        return pArg to nArg
    }

    private fun syncContinuousNeighbors(page: SectionPage) {
        if (!page.isReady) return
        val section = page.section ?: return
        if (mode != LayoutMode.SCROLLED) {
            page.call("yy.setContinuousNeighbors(null, null)")
            return
        }
        val (pArg, nArg) = continuousNeighborArgs(section)
        page.call("yy.setContinuousNeighbors($pArg, $nArg)")
    }

    private suspend fun awaitVisualPaint(view: ReaderWebView) = suspendCancellableCoroutine<Unit> { cont ->
        if (closed) {
            cont.resume(Unit)
            return@suspendCancellableCoroutine
        }
        var finished = false
        val reqId = ++continuousPaintToken
        val fallback = Runnable {
            if (!finished && cont.isActive) {
                finished = true
                cont.resume(Unit)
            }
        }
        fun finish() {
            if (finished) return
            finished = true
            removeCallbacks(fallback)
            if (cont.isActive) cont.resume(Unit)
        }
        cont.invokeOnCancellation {
            finished = true
            removeCallbacks(fallback)
        }
        postDelayed(fallback, CONTINUOUS_PAINT_FALLBACK_MS)
        view.invalidate()
        runCatching {
            view.postVisualStateCallback(reqId, object : android.webkit.WebView.VisualStateCallback() {
                override fun onComplete(requestId: Long) {
                    if (finished || requestId != reqId || closed) return
                    view.invalidate()
                    postOnAnimation { finish() }
                }
            })
        }.onFailure {
            finish()
        }
    }

    private fun handleContinuousEdge(forward: Boolean, carry: Int, fromOverflow: Boolean = false) {
        if (continuousSwitching || verticalTransitioning || mode != LayoutMode.SCROLLED) return
        val cur = current ?: return
        val target = (if (forward) nextSlot else previousSlot) ?: return
        val targetSection = target.section ?: return
        if (!target.isReady) {
            pendingContinuousEdge = forward to carry
            return
        }
        pendingContinuousEdge = null
        continuousSwitching = true
        continuousTarget = target
        val edge = if (forward) "start" else "end"
        val (pArg, nArg) = continuousNeighborArgs(targetSection)
        scope.launch {
            var overflow = 0
            var swapped = false
            try {
                // Stop active scroll/momentum on the outgoing WebView first, then read its
                // exact stopped carry offset so target lands pixel-aligned with the visible preview.
                cur.webView.cancelTouch()
                cur.webView.flingScroll(0, 0)
                val effectiveCarry = if (!fromOverflow) {
                    val liveCarryExpr = "(function(){" +
                        "var ch=document.getElementById('yy-continuous-chapter');" +
                        "if(!ch)return -1;" +
                        "var s=ch.offsetTop,e=s+ch.offsetHeight;" +
                        "var se=document.scrollingElement,maxY=(se?se.scrollHeight:0)-window.innerHeight;" +
                        "var y=window.scrollY,fe=maxY>s?Math.min(e,maxY):e;" +
                        "return Math.max(0,Math.round(${if (forward) "y-fe" else "s-y"}));" +
                        "})()"
                    val live = (cur.ask(liveCarryExpr) as? Number)?.toInt() ?: -1
                    if (live >= 0) maxOf(carry, live) else carry
                } else {
                    carry
                }
                if (closed || current !== cur || continuousTarget !== target || mode != LayoutMode.SCROLLED) return@launch
                if (target !== (if (forward) nextSlot else previousSlot)) return@launch

                // Stage the incoming WebView directly behind the visible outgoing WebView (which
                // is already painting the seamless preview of the incoming chapter) so Chromium
                // actively lays out and GPU-rasterizes its tiles before we swap Z-order.
                ensureWebViewBounds(target.webView)
                target.webView.visibility = View.VISIBLE
                target.webView.translationX = 0f
                target.webView.translationY = 0f
                cur.webView.translationZ = Z_COVER_OVER
                target.webView.translationZ = Z_ACTIVE_PAGE

                // Mount continuous neighbors and position the target chapter in ONE synchronous JS
                // turn before revealing it, eliminating the post-swap 100vh reparent/relayout flash.
                val prepExpr = "(function(){" +
                    "yy.setContinuousNeighbors($pArg,$nArg);" +
                    "return yy.scrollToSectionEdge('$edge',$effectiveCarry);" +
                    "})()"
                overflow = (target.ask(prepExpr) as? Number)?.toInt() ?: 0
                if (closed || current !== cur || continuousTarget !== target || mode != LayoutMode.SCROLLED) return@launch
                if (target !== (if (forward) nextSlot else previousSlot)) return@launch

                // Wait for Chromium to commit & rasterize the positioned destination frame while
                // `cur` still masks the seam seamlessly on top.
                awaitVisualPaint(target.webView)
                if (closed || current !== cur || continuousTarget !== target || mode != LayoutMode.SCROLLED) return@launch
                if (target !== (if (forward) nextSlot else previousSlot)) return@launch

                continuousTarget = null
                pinnedPosition = null
                current = target
                val last = maxOf(0, (target.layout?.pageCount ?: 1) - 1)
                target.page = if (forward) 0 else last
                position = target.page.toFloat()
                barsTravel = 0
                loadNeighbours()
                render()
                listener?.moved(this@ReaderPager)
                swapped = true
            } finally {
                if (continuousTarget === target) {
                    continuousTarget = null
                    continuousSwitching = false
                } else if (swapped) {
                    continuousSwitching = false
                }
                if (!swapped && !closed) render()
            }
            if (swapped && overflow > 0) {
                handleContinuousEdge(forward = forward, carry = overflow, fromOverflow = true)
            }
        }
    }

    private fun pageFor(section: Int, target: Target): SectionPage {
        slots.firstOrNull { it.section == section }?.let { return it }
        val p = makePage()
        ensureWebViewBounds(p.webView)
        p.load(bookID, section, target)
        return p
    }

    private fun makePage(): SectionPage {
        val p = spare.removeLastOrNull() ?: SectionPage(context, core, bookID, ::geometry, { mode }, ::received).also {
            it.setBackground(background)
            it.onLoadFailed = { failed, message ->
                if (failed === current) {
                    hideLoadingCurtain()
                    if (!message.isNullOrBlank()) listener?.loadFailed(message)
                }
            }
            it.onRendererGone = ::handleRendererGone
            it.onLoadStalled = ::handleLoadStalled
            it.onNeedLayout = { page -> ensureWebViewBounds(page.webView) }
            it.webView.outlineProvider = null
            it.webView.translationZ = Z_OFFSCREEN_PAGE
            addView(it.webView, LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            ensureWebViewBounds(it.webView)
            it.webView.scrolled = { dy -> trackBars(it, dy) }
        }
        p.webView.translationY = 0f
        p.webView.visibility = View.VISIBLE
        ensureWebViewBounds(p.webView)
        return p
    }

    private fun handleLoadStalled(stalled: SectionPage) {
        if (closed) return
        val wasCurrent = stalled === current
        val sec = stalled.section
        val target = stalled.recoveryTarget(mode)
        slots.remove(stalled)
        spare.remove(stalled)
        if (wasCurrent) {
            current = null
        }
        stalled.destroy()
        if (wasCurrent && sec != null) {
            if (StalledLoadPolicy.shouldRetry(stalledLoadRetries)) {
                stalledLoadRetries++
                open(sec, target, forceReload = true, bypassAssetCache = true)
            } else {
                hideLoadingCurtain()
                listener?.loadFailed(t("书页加载失败，请返回书架后重新打开"))
            }
        }
    }

    private fun handleRendererGone(dead: SectionPage) {
        if (closed) return
        val wasCurrent = dead === current
        val sec = dead.section
        val target = dead.recoveryTarget(mode)
        slots.remove(dead)
        spare.remove(dead)
        if (wasCurrent) {
            current = null
            hideLoadingCurtain()
        }
        dead.destroy()
        if (wasCurrent && sec != null) {
            if (RendererRecoveryPolicy.shouldRetry(rendererCrashRetries)) {
                rendererCrashRetries++
                open(sec, target, forceReload = true)
            } else {
                listener?.loadFailed(t("页面渲染异常，请返回后重新打开"))
            }
        } else if (current != null) {
            loadNeighbours()
        }
    }

    /** Scrolling: how far the hand has moved the page one way. */
    private var barsTravel = 0

    /** The controls follow the hand only: the ink line moving the page doesn't send them away.
     *  At either end of a section they come back, for 下一章 is on them. */
    private fun trackBars(page: SectionPage, dy: Int) {
        if (mode != LayoutMode.SCROLLED || page !== current || verticalTransitioning) return
        val view = page.webView
        val sec = page.section
        val atBookStart = !view.canScrollVertically(-1) && (sec == null || previous(sec) == null)
        val atBookEnd = !view.canScrollVertically(1) && (sec == null || next(sec) == null)
        if (atBookStart || atBookEnd) {
            barsTravel = 0
            listener?.barsAway(false)
            return
        }
        if (!view.touched) {
            barsTravel = 0
            return
        }
        barsTravel = if (dy * barsTravel < 0) dy else barsTravel + dy
        if (abs(barsTravel) >= 24 * resources.displayMetrics.density) {
            listener?.barsAway(barsTravel > 0)
            barsTravel = 0
        }
    }

    private fun recycle(p: SectionPage) {
        if (p === current) current = null
        p.scrolledTo = null
        p.clear()
        p.webView.translationY = 0f
        p.webView.visibility = View.INVISIBLE
        spare += p
    }

    private val previousSlot: SectionPage? get() = current?.let { c -> slots.getOrNull(slots.indexOf(c) - 1) }
    private val nextSlot: SectionPage? get() = current?.let { c -> slots.getOrNull(slots.indexOf(c) + 1) }

    // MARK: Drawing the strip

    private fun pageWidthPx(p: SectionPage): Float {
        val css = p.layout?.pageWidth ?: 0.0
        return if (css > 0) (css * resources.displayMetrics.density).toFloat() else width.toFloat()
    }

    private fun pageHeightPx(p: SectionPage): Float {
        val css = p.layout?.pageHeight ?: 0.0
        return if (css > 0) (css * resources.displayMetrics.density).toFloat() else height.toFloat()
    }

    private fun scrollToPageOffset(p: SectionPage, pagePos: Float) {
        if (isVertical) {
            val y = (pagePos * pageHeightPx(p)).roundToInt()
            if (p.webView.scrollX != 0 || p.webView.scrollY != y) p.webView.scrollTo(0, y)
        } else {
            val x = (pagePos * pageWidthPx(p)).roundToInt()
            if (p.webView.scrollX != x || p.webView.scrollY != 0) p.webView.scrollTo(x, 0)
        }
    }

    /** Puts every slot where `position` says. */
    private fun render() {
        val cur = current ?: return
        val stagedContinuous = continuousTarget
        val w = width.toFloat()
        val n = (cur.layout?.pageCount ?: 1)
        val inside = position.coerceIn(0f, (n - 1).toFloat())
        // Down a scrolled section the page's own place stands: nothing here may move it.
        val paged = mode == LayoutMode.PAGINATED
        if (paged) scrollToPageOffset(cur, inside)
        cur.webView.translationX = if (isVertical) (position - inside) * w else (inside - position) * w
        if (!pulling && !verticalTransitioning) cur.webView.translationY = 0f
        cur.webView.translationZ = if (stagedContinuous != null) Z_COVER_OVER else Z_ACTIVE_PAGE
        // Park neighbours just outside the viewport. Their transforms only change during a
        // chapter crossing, even when the current WebView scrolls on every animation frame.
        val previous = previousSlot
        val next = nextSlot
        previous?.let { prev ->
            if (prev === stagedContinuous) {
                prev.webView.translationX = 0f
                prev.webView.translationY = 0f
                prev.webView.translationZ = Z_ACTIVE_PAGE
            } else {
                val last = (prev.layout?.pageCount ?: 1) - 1
                if (paged) scrollToPageOffset(prev, last.toFloat())
                prev.webView.translationX = if (isVertical) (1f + position).coerceAtMost(1f) * w else (-1 - position).coerceAtLeast(-1f) * w
                if (!verticalTransitioning) prev.webView.translationY = 0f
                prev.webView.translationZ = Z_ACTIVE_UNDER
            }
        }
        next?.let { nx ->
            if (nx === stagedContinuous) {
                nx.webView.translationX = 0f
                nx.webView.translationY = 0f
                nx.webView.translationZ = Z_ACTIVE_PAGE
            } else {
                if (paged) scrollToPageOffset(nx, 0f)
                nx.webView.translationX = if (isVertical) (position - n).coerceAtLeast(-1f) * w else (n - position).coerceAtMost(1f) * w
                if (!verticalTransitioning) nx.webView.translationY = 0f
                nx.webView.translationZ = Z_ACTIVE_UNDER
            }
        }
        for (s in slots) if (s !== cur && s !== previous && s !== next) {
            s.webView.translationX = 10f * w
            s.webView.translationY = 0f
            s.webView.translationZ = Z_OFFSCREEN_PAGE
        }
    }

    // MARK: Turning

    /** One page on or back, as a tap on the side or a volume key does. */
    fun turn(forward: Boolean) {
        finishInFlightTurn()
        val cur = current ?: return
        val n = cur.layout?.pageCount ?: return
        val scrolled = mode == LayoutMode.SCROLLED
        if (scrolled && cur.webView.canScrollVertically(if (forward) 1 else -1)) {
            listener?.turnedByHand(this)
            val view = cur.webView
            val step = (view.height * 0.85f).roundToInt()
            val to = (view.scrollY + if (forward) step else -step).coerceIn(0, view.maxScrollY)
            scrollAnimator?.cancel()
            if (calm) view.scrollTo(0, to)
            else scrollAnimator = ObjectAnimator.ofInt(view, "scrollY", to).setDuration(240).apply {
                interpolator = DecelerateInterpolator(1.6f)
                start()
            }
            return
        }
        if (scrolled) {
            val neighbour = if (forward) nextSlot else previousSlot
            if (neighbour?.isReady != true) {
                val hasTarget = neighbour != null || cur.section?.let { if (forward) next(it) else previous(it) } != null
                if (hasTarget) {
                    if (neighbour == null) loadNeighbours()
                    pendingTurn = if (forward) 1 else -1
                }
                return
            }
            pendingTurn = 0
            listener?.turnedByHand(this)
            crossVertically(forward = forward, initialOffset = 0f, animated = !calm)
            return
        }
        val target = cur.page + if (forward) 1 else -1
        if (target >= n && nextSlot?.isReady != true) {
            val nx = nextSlot
            val hasNext = nx != null || cur.section?.let(::next) != null
            if (hasNext) {
                if (nx == null) loadNeighbours() else {
                    nx.webView.alpha = 1f
                    nx.webView.invalidate()
                    nx.nudgeIfStalled()
                }
                pendingTurn = 1
            }
            return
        }
        if (target < 0 && previousSlot?.isReady != true) {
            val prev = previousSlot
            val hasPrev = prev != null || cur.section?.let(::previous) != null
            if (hasPrev) {
                if (prev == null) loadNeighbours() else {
                    prev.webView.alpha = 1f
                    prev.webView.invalidate()
                    prev.nudgeIfStalled()
                }
                pendingTurn = -1
            }
            return
        }
        pendingTurn = 0
        listener?.turnedByHand(this)
        turnPaginated(forward, target, manual = true)
    }

    internal val autoScrollReady: Boolean get() = !closed && !continuousSwitching && !verticalTransitioning &&
        current?.isReady == true && loadingCurtain.visibility != View.VISIBLE && mode == LayoutMode.SCROLLED

    internal fun atScrollEnd(): AutoStep {
        if (continuousSwitching) return AutoStep.Waiting
        val cur = current ?: return AutoStep.Waiting
        val section = cur.section ?: return AutoStep.Waiting
        if (nextSlot == null) {
            val next = runCatching { core.nextSection(bookID, section.toUInt(), false) }
                .getOrElse { return AutoStep.Blocked } ?: return AutoStep.End
            nextSectionCache[section] = next.toInt()
            loadNeighbours()
        }
        if (nextSlot?.isReady != true) return AutoStep.Waiting
        handleContinuousEdge(true, 0)
        return AutoStep.Ready
    }

    internal fun autoStep(section: Int, page: Int): AutoStep {
        val cur = current ?: return AutoStep.Waiting
        if (closed || !isShown || !hasWindowFocus() || isReadingAloud || isSelecting ||
            mode != LayoutMode.PAGINATED || isVertical || pendingTurn != 0 ||
            dragging || pulling || verticalTransitioning || cur.section != section || cur.page != page
        ) return AutoStep.Blocked
        if (!cur.isReady || loadingCurtain.visibility == View.VISIBLE || instantHoldActive ||
            coverActive || curlActive || animator != null
        ) return AutoStep.Waiting
        val count = cur.layout?.pageCount ?: return AutoStep.Waiting
        if (count <= 0) return AutoStep.Waiting
        if (page + 1 < count || nextSlot?.isReady == true) return AutoStep.Ready
        if (nextSlot == null) {
            // next() also returns null for a Core error. Only stop on a confirmed end.
            val next = runCatching { core.nextSection(bookID, section.toUInt(), false) }
                .getOrElse { return AutoStep.Blocked } ?: return AutoStep.End
            nextSectionCache[section] = next.toInt()
            loadNeighbours()
        }
        return AutoStep.Waiting
    }

    internal fun advanceSilently() {
        val cur = current ?: return
        turnPaginated(true, cur.page + 1, manual = false)
    }

    private fun turnPaginated(forward: Boolean, target: Int, manual: Boolean) {
        pendingManualSound = manual
        if (useCoverOverlay && beginCover(forward)) {
            settleCover(commit = true, initialVelocity = 0f)
            return
        }
        if (useCurl && beginCurl(forward, PageCurlCorner.BOTTOM_RIGHT, isTap = true)) {
            settleCurl(commit = true, initialVelocity = 0f)
            return
        }
        settle(target.toFloat(), animated = !instantTurn && !isVertical)
    }

    /** Goes to a page of the current section, as the voice moves on. */
    fun showPage(page: Int, animated: Boolean) {
        val cur = current ?: return
        val n = cur.layout?.pageCount ?: return
        if (page !in 0 until n || page == cur.page) return
        pendingManualSound = false
        if (isVertical) {
            if (animated && !instantTurn && abs(page - cur.page) == 1 && beginCover(page > cur.page)) {
                settleCover(commit = true, initialVelocity = 0f)
                return
            }
            settle(page.toFloat(), animated = false)
            return
        }
        settle(page.toFloat(), animated && !instantTurn)
    }

    private data class ActiveInk(
        val section: Int,
        val sentence: Int,
        val durationMs: Double,
        val elapsedMs: Double,
        val playing: Boolean,
        val words: List<Double>?,
        val atMs: Long,
    )

    private var activeInk: ActiveInk? = null

    /** The ink line under `sentence` of `section` (contract §7); off when null. */
    fun setInk(section: Int, sentence: Int, durationMs: Double, elapsedMs: Double, playing: Boolean, words: List<Double>? = null) {
        activeInk = ActiveInk(
            section = section,
            sentence = sentence,
            durationMs = durationMs,
            elapsedMs = elapsedMs,
            playing = playing,
            words = words,
            atMs = android.os.SystemClock.elapsedRealtime(),
        )
        invalidateCurlCache()
        for (s in slots) sendInk(s)
    }

    /** True while step-by-sentence listening is enabled: mouse clicks on sentences post `tap` at once (0ms). */
    var stepMode: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            for (s in slots) sendStepMode(s)
        }

    private fun sendStepMode(page: SectionPage) {
        page.call("yy.setStepMode($stepMode)")
    }

    fun clearInk() {
        activeInk = null
        invalidateCurlCache()
        callAll("yy.setActive(null)")
    }

    private fun sendInk(page: SectionPage) {
        val ink = activeInk
        if (ink == null || page.section != ink.section) {
            page.call("yy.setActive(null)")
            return
        }
        val elapsedNow = if (ink.playing && ink.durationMs > 0) {
            (ink.elapsedMs + (android.os.SystemClock.elapsedRealtime() - ink.atMs)).coerceAtMost(ink.durationMs)
        } else {
            ink.elapsedMs
        }
        val w = ink.words?.joinToString(",", "[", "]") ?: "null"
        page.call("yy.setActive(${ink.sentence}, {durationMs: ${ink.durationMs}, elapsedMs: $elapsedNow, playing: ${ink.playing}, words: $w})")
    }

    /** Cancels any running page animator without firing its completion callback. */
    private fun cancelAnimator() {
        val old = animator ?: return
        animator = null
        old.cancel()
    }

    /** Commits an in-flight turn animation synchronously before starting the next turn or touch. */
    private fun finishInFlightTurn() {
        val active = animator ?: return
        active.end()
        animator = null
    }

    /** Goes to page `p` of the current section (`-1` and `pageCount` cross into the neighbours). */
    private fun settle(to: Float, animated: Boolean, initialVelocity: Float = 0f) {
        cancelAnimator()
        val d0 = position - to
        if (!animated || abs(d0) < 0.0005f) {
            position = to
            landed()
            return
        }
        val spring = PagerSettleMath.createSpring(
            start = position,
            target = to,
            initialVelocity = initialVelocity,
            maxVelocity = 25f,
            minSec = 0.14f,
            maxSec = 0.28f,
        )
        val anim = ValueAnimator.ofFloat(0f, spring.totalSec).apply {
            duration = (spring.totalSec * 1000f).roundToInt().toLong()
            interpolator = LinearInterpolator()
            addUpdateListener {
                position = spring.sample(it.animatedValue as Float)
                render()
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (animator === animation) {
                        position = to
                        landed()
                    }
                }
            })
        }
        animator = anim
        anim.start()
    }

    /** The strip has stopped on a page: cross into a neighbour when it went past an end. */
    private fun landed() {
        animator = null
        val cur = current ?: return
        val prevSection = cur.section
        val prevPage = cur.page
        val n = maxOf(1, cur.layout?.pageCount ?: 1)
        val landing = PagerSettleMath.resolveLanding(position, n, hasPrev = previousSlot != null, hasNext = nextSlot != null)
        val willMove = when (landing) {
            PagerSettleMath.Landing.NextSection -> nextSlot != null
            PagerSettleMath.Landing.PreviousSection -> previousSlot != null
            is PagerSettleMath.Landing.Page -> landing.page != prevPage
        }
        val holding = willMove &&
            InstantTurnPolicy.shouldHoldForRaster(
                mode = mode,
                instantTurn = instantTurn,
                einkMode = EInk.on,
                width = width,
                height = height,
                curtainVisible = loadingCurtain.visibility == View.VISIBLE,
                overlayActive = coverActive || curlActive,
            ) &&
            beginInstantHoldSnapshot()
        when (landing) {
            PagerSettleMath.Landing.NextSection -> nextSlot?.let { nx ->
                current = nx
                nx.page = 0
                if (mode == LayoutMode.SCROLLED) nx.webView.scrollTo(0, 0)
                position = 0f
                loadNeighbours()
            }
            PagerSettleMath.Landing.PreviousSection -> previousSlot?.let { prev ->
                current = prev
                val last = maxOf(0, (prev.layout?.pageCount ?: 1) - 1)
                prev.page = last
                if (mode == LayoutMode.SCROLLED) prev.webView.scrollTo(0, prev.webView.maxScrollY)
                position = last.toFloat()
                loadNeighbours()
            }
            is PagerSettleMath.Landing.Page -> {
                cur.page = landing.page
                position = cur.page.toFloat()
            }
        }
        val movedPage = current?.section != prevSection || current?.page != prevPage
        val switchedSection = current?.section != prevSection
        if (movedPage) pinnedPosition = null
        val manualTurn = pendingManualSound && movedPage
        pendingManualSound = false
        render()
        if (manualTurn) {
            if (hapticEnabled) performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
            if (soundEnabled && !isReadingAloud) PageTurnSound.play(context)
        }
        if (holding && movedPage) {
            armInstantHoldReveal(current?.webView, switchedSection = switchedSection, deferMoved = true)
        } else {
            if (holding) cancelInstantHold(flushMoved = false)
            listener?.moved(this)
        }
    }

    // MARK: Atomic instant-turn hold (prevents Chromium tile checkerboarding on e-ink / instant flips)

    private fun bringInstantHoldToFront() {
        if (!instantHoldActive) return
        coverOverlay.translationZ = Z_INSTANT_HOLD
    }

    private fun presentCoverSnapshot(bmp: android.graphics.Bitmap) {
        val existing = coverDrawable
        if (existing != null && existing.bitmap === bmp) {
            coverOverlay.invalidate()
        } else {
            val fresh = android.graphics.drawable.BitmapDrawable(resources, bmp)
            coverDrawable = fresh
            coverOverlay.setImageDrawable(fresh)
        }
    }

    private fun beginInstantHoldSnapshot(): Boolean {
        if (instantHoldActive) {
            instantHoldWatchdog?.let { removeCallbacks(it) }
            instantHoldWatchdog = null
            return true
        }
        val bmp = captureCurrentPage() ?: return false
        coverShadow.visibility = View.GONE
        presentCoverSnapshot(bmp)
        coverOverlay.translationX = 0f
        coverOverlay.translationY = 0f
        coverOverlay.alpha = 1f
        coverOverlay.visibility = View.VISIBLE
        instantHoldActive = true
        bringInstantHoldToFront()
        return true
    }

    private fun armInstantHoldReveal(destView: ReaderWebView?, switchedSection: Boolean, deferMoved: Boolean) {
        if (closed || destView == null) {
            cancelInstantHold(flushMoved = deferMoved && !closed)
            return
        }
        val token = ++instantHoldToken
        if (deferMoved) instantHoldPendingMoved = true
        instantHoldWatchdog?.let { removeCallbacks(it) }
        val watchdog = Runnable { completeInstantHold(token) }
        instantHoldWatchdog = watchdog
        postDelayed(watchdog, InstantTurnPolicy.TIMEOUT_MS)
        bringInstantHoldToFront()
        destView.invalidate()
        val postCallback = {
            if (!closed && instantHoldActive && token == instantHoldToken) {
                runCatching {
                    destView.postVisualStateCallback(token, object : android.webkit.WebView.VisualStateCallback() {
                        override fun onComplete(requestId: Long) {
                            if (closed || !instantHoldActive || requestId != instantHoldToken) return
                            destView.invalidate()
                            postOnAnimation { completeInstantHold(requestId) }
                        }
                    })
                }.onFailure {
                    completeInstantHold(token)
                }
            }
        }
        if (switchedSection) {
            // A newly foregrounded neighbour WebView just moved from offscreen translationX = ±w
            // to 0; give Android one frame to update its onscreen viewport before querying Chromium.
            postOnAnimation {
                destView.invalidate()
                postCallback()
            }
        } else {
            postCallback()
        }
    }

    private fun completeInstantHold(token: Long) {
        if (!instantHoldActive || token != instantHoldToken) return
        instantHoldWatchdog?.let { removeCallbacks(it) }
        instantHoldWatchdog = null
        instantHoldActive = false
        if (!coverActive) coverOverlay.visibility = View.GONE
        val notifyMoved = instantHoldPendingMoved
        instantHoldPendingMoved = false
        if (notifyMoved && !closed) listener?.moved(this)
    }

    private fun cancelInstantHold(flushMoved: Boolean = true) {
        instantHoldToken++
        instantHoldWatchdog?.let { removeCallbacks(it) }
        instantHoldWatchdog = null
        val wasActive = instantHoldActive
        instantHoldActive = false
        if (wasActive && !coverActive) coverOverlay.visibility = View.GONE
        val notifyMoved = instantHoldPendingMoved
        instantHoldPendingMoved = false
        if (flushMoved && notifyMoved && !closed) listener?.moved(this)
    }

    // MARK: Cover transition (top page glides with edge shadow over stationary lower page)

    private fun captureCurrentPage(): android.graphics.Bitmap? {
        val cur = current ?: return null
        if (width <= 0 || height <= 0) return null
        val existing = coverBitmap
        val bmp = if (existing != null && !existing.isRecycled && existing.width == width && existing.height == height) {
            existing
        } else {
            coverOverlay.setImageDrawable(null)
            coverDrawable = null
            existing?.recycle()
            // Page capture is fully opaque (filled with paper background first); RGB_565 halves
            // memory & GPU texture upload bandwidth on high-DPI displays without blurring text.
            runCatching { android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.RGB_565) }.getOrNull()
        } ?: return null
        coverBitmap = bmp
        return runCatching {
            val canvas = android.graphics.Canvas(bmp)
            canvas.drawColor(background)
            val sx = cur.webView.scrollX
            val sy = cur.webView.scrollY
            canvas.save()
            canvas.translate(-sx.toFloat(), -sy.toFloat())
            cur.webView.draw(canvas)
            canvas.restore()
            bmp
        }.getOrNull()
    }

    private fun beginCover(forward: Boolean): Boolean {
        cancelInstantHold()
        if (coverActive) cancelCover()
        val cur = current ?: return false
        val n = cur.layout?.pageCount ?: 1
        val target = cur.page + if (forward) 1 else -1
        if (target >= n && nextSlot?.isReady != true) return false
        if (target < 0 && previousSlot?.isReady != true) return false
        val bmp = captureCurrentPage() ?: return false

        coverActive = true
        coverForward = forward
        coverFromPos = cur.page.toFloat()
        coverTargetPos = target.toFloat()
        coverProgress = 0f
        presentCoverSnapshot(bmp)

        val w = width.toFloat()
        for (s in slots) {
            s.webView.translationX = 10f * w
            s.webView.translationY = 0f
            s.webView.translationZ = Z_OFFSCREEN_PAGE
        }

        val slide = coverUsesSlide
        if (forward) {
            val destView: View
            if (target < n) {
                scrollToPageOffset(cur, target.toFloat())
                destView = cur.webView
            } else {
                val nx = nextSlot ?: return false
                scrollToPageOffset(nx, 0f)
                destView = nx.webView
            }
            destView.translationX = if (slide) -w else 0f
            destView.translationZ = Z_ACTIVE_PAGE
            coverOverlay.translationZ = Z_COVER_OVER
            coverTargetWebView = if (slide) destView else null
        } else {
            val incoming: View
            if (target >= 0) {
                scrollToPageOffset(cur, target.toFloat())
                incoming = cur.webView
            } else {
                val prev = previousSlot ?: return false
                val last = (prev.layout?.pageCount ?: 1) - 1
                scrollToPageOffset(prev, last.toFloat())
                incoming = prev.webView
            }
            coverOverlay.translationZ = if (slide) Z_COVER_OVER else Z_ACTIVE_UNDER
            incoming.translationZ = Z_ACTIVE_PAGE
            coverTargetWebView = incoming
        }

        coverOverlay.visibility = View.VISIBLE
        if (slide) {
            coverShadow.visibility = View.GONE
        } else {
            coverShadowDrawable.orientation = if (isVertical) {
                GradientDrawable.Orientation.RIGHT_LEFT
            } else {
                GradientDrawable.Orientation.LEFT_RIGHT
            }
            coverShadow.translationZ = Z_COVER_SHADOW
            coverShadow.visibility = View.VISIBLE
        }
        renderCover(0f)
        return true
    }

    private fun renderCover(progress: Float) {
        val p = progress.coerceIn(0f, 1f)
        coverProgress = p
        val w = width.toFloat()
        if (coverUsesSlide) {
            if (coverForward) {
                coverOverlay.translationX = p * w
                coverTargetWebView?.translationX = (-1f + p) * w
            } else {
                coverOverlay.translationX = -p * w
                coverTargetWebView?.translationX = (1f - p) * w
            }
            return
        }
        val edgeX: Float
        if (isVertical) {
            val shadowW = coverShadow.width.toFloat().takeIf { it > 0f } ?: (22f * resources.displayMetrics.density)
            if (coverForward) {
                val x = p * w
                coverOverlay.translationX = x
                edgeX = x - shadowW
            } else {
                val x = (1f - p) * w
                coverOverlay.translationX = 0f
                coverTargetWebView?.translationX = x
                edgeX = x - shadowW
            }
        } else {
            if (coverForward) {
                val x = -p * w
                coverOverlay.translationX = x
                edgeX = x + w
            } else {
                val x = (-1f + p) * w
                coverOverlay.translationX = 0f
                coverTargetWebView?.translationX = x
                edgeX = x + w
            }
        }
        coverShadow.translationX = edgeX
        val bell = (1f - abs(p * 2f - 1f)).coerceIn(0f, 1f)
        coverShadow.alpha = if (p <= 0.002f || p >= 0.998f) 0f else (0.35f + 0.65f * bell)
    }

    private fun settleCover(commit: Boolean, initialVelocity: Float) {
        cancelAnimator()
        val target = if (commit) 1f else 0f
        val d0 = coverProgress - target
        if (instantTurn || abs(d0) < 0.002f) {
            finishCover(commit)
            return
        }
        val spring = PagerSettleMath.createSpring(
            start = coverProgress,
            target = target,
            initialVelocity = initialVelocity,
            maxVelocity = 20f,
            minSec = 0.12f,
            maxSec = 0.26f,
        )
        val anim = ValueAnimator.ofFloat(0f, spring.totalSec).apply {
            duration = (spring.totalSec * 1000f).roundToInt().toLong()
            interpolator = LinearInterpolator()
            addUpdateListener {
                renderCover(spring.sample(it.animatedValue as Float))
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (animator === animation) finishCover(commit)
                }
            })
        }
        animator = anim
        anim.start()
    }

    private fun finishCover(commit: Boolean) {
        animator = null
        coverOverlay.visibility = View.GONE
        coverShadow.visibility = View.GONE
        coverActive = false
        coverTargetWebView = null
        if (commit) {
            position = coverTargetPos
            landed()
        } else {
            pendingManualSound = false
            position = coverFromPos
            render()
        }
    }

    private fun cancelCover() {
        if (!coverActive) return
        cancelAnimator()
        coverOverlay.visibility = View.GONE
        coverShadow.visibility = View.GONE
        coverActive = false
        coverTargetWebView = null
        position = coverFromPos
        render()
    }

    // MARK: Realistic Page Curl (Bezier corner/horizontal curl with specular lighting & shadows)

    private fun invalidateCurlCache() {
        curlCacheVersion++
        curlCacheKey = null
    }

    private fun obtainReusableBitmap(existing: android.graphics.Bitmap?): android.graphics.Bitmap? {
        if (width <= 0 || height <= 0) return null
        if (existing != null && !existing.isRecycled && existing.width == width && existing.height == height) {
            return existing
        }
        existing?.recycle()
        return runCatching {
            android.graphics.Bitmap.createBitmap(width, height, android.graphics.Bitmap.Config.ARGB_8888)
        }.getOrNull()
    }

    private fun captureWebViewPage(view: View, scrollX: Int, scrollY: Int, into: android.graphics.Bitmap): Boolean {
        return runCatching {
            val canvas = android.graphics.Canvas(into)
            canvas.drawColor(background)
            canvas.save()
            canvas.translate(-scrollX.toFloat(), -scrollY.toFloat())
            view.draw(canvas)
            canvas.restore()
            true
        }.getOrDefault(false)
    }

    private fun beginCurl(forward: Boolean, corner: PageCurlCorner, isTap: Boolean): Boolean {
        cancelInstantHold()
        if (curlActive) cancelCurl()
        val cur = current ?: return false
        val fromSection = cur.section ?: return false
        val n = cur.layout?.pageCount ?: 1
        val target = cur.page + if (forward) 1 else -1
        if (target >= n && nextSlot?.isReady != true) return false
        if (target < 0 && previousSlot?.isReady != true) return false
        if (width <= 1 || height <= 1) return false

        val w = width.toFloat()
        val h = height.toFloat()
        val twoPage = (appliedGeometry?.columns?.toInt() ?: 1) >= 2

        if (forward) {
            val bmp = obtainReusableBitmap(curlBitmap) ?: return false
            curlBitmap = bmp
            if (!captureWebViewPage(cur.webView, cur.webView.scrollX, cur.webView.scrollY, bmp)) return false
            // Keep the outgoing capture for a backward turn. Reuse the previous cache buffer
            // for the next capture instead of copying a full screen at gesture start.
            curlBitmap = curlCacheBitmap
            curlCacheBitmap = bmp
            curlCacheKey = CurlCacheKey(fromSection, cur.page, width, height, curlCacheVersion)

            for (s in slots) {
                s.webView.translationX = 10f * w
                s.webView.translationY = 0f
                s.webView.translationZ = Z_OFFSCREEN_PAGE
            }
            val destView: View
            val destScrollX: Int
            if (target < n) {
                destScrollX = (target * pageWidthPx(cur)).roundToInt()
                cur.webView.scrollTo(destScrollX, 0)
                destView = cur.webView
            } else {
                val nx = nextSlot ?: return false
                destScrollX = 0
                nx.webView.scrollTo(0, 0)
                destView = nx.webView
            }
            destView.translationX = 0f
            destView.translationZ = Z_ACTIVE_PAGE
            curlView.translationZ = Z_CURL_VIEW

            val backBmp: android.graphics.Bitmap? = if (twoPage) {
                val b = obtainReusableBitmap(curlBackBitmap)
                if (b != null && captureWebViewPage(destView, destScrollX, destView.scrollY, b)) {
                    curlBackBitmap = b
                    b
                } else {
                    null
                }
            } else {
                null
            }

            curlActive = true
            curlForward = true
            curlIsTap = isTap
            curlTwoPage = twoPage
            curlCorner = corner
            curlFromPos = cur.page.toFloat()
            curlTargetPos = target.toFloat()
            curlProgress = 0f
            curlTouchPoint = CurlPt(w, if (corner == PageCurlCorner.TOP_RIGHT) 0f else h)
            curlView.configure(
                curlBitmap = bmp,
                underBitmap = null,
                paperBackground = background,
                backBitmap = backBmp,
                twoPage = twoPage,
            )
            renderCurl(curlTouchPoint)
            return true
        } else {
            val underBmp = obtainReusableBitmap(curlUnderBitmap) ?: return false
            curlUnderBitmap = underBmp
            if (!captureWebViewPage(cur.webView, cur.webView.scrollX, cur.webView.scrollY, underBmp)) return false

            val targetSection: Int
            val targetPage: Int
            val destView: View
            val targetScrollX: Int
            if (target >= 0) {
                targetSection = fromSection
                targetPage = target
                targetScrollX = (target * pageWidthPx(cur)).roundToInt()
                cur.webView.scrollTo(targetScrollX, 0)
                destView = cur.webView
            } else {
                val prev = previousSlot ?: return false
                targetSection = prev.section ?: return false
                val last = (prev.layout?.pageCount ?: 1) - 1
                targetPage = last
                targetScrollX = (last * pageWidthPx(prev)).roundToInt()
                prev.webView.scrollTo(targetScrollX, 0)
                destView = prev.webView
            }

            val wantedKey = CurlCacheKey(targetSection, targetPage, width, height, curlCacheVersion)
            val frontBmp: android.graphics.Bitmap = if (curlCacheKey == wantedKey && curlCacheBitmap?.isRecycled == false) {
                curlCacheBitmap!!
            } else {
                val bmp = obtainReusableBitmap(curlBitmap) ?: return false
                curlBitmap = bmp
                if (!captureWebViewPage(destView, targetScrollX, destView.scrollY, bmp)) return false
                bmp
            }

            for (s in slots) {
                s.webView.translationX = 10f * w
                s.webView.translationY = 0f
                s.webView.translationZ = Z_OFFSCREEN_PAGE
            }
            destView.translationX = 0f
            destView.translationZ = Z_ACTIVE_PAGE
            curlView.translationZ = Z_CURL_VIEW

            curlActive = true
            curlForward = false
            curlIsTap = isTap
            curlTwoPage = twoPage
            curlCorner = corner
            curlFromPos = cur.page.toFloat()
            curlTargetPos = target.toFloat()
            curlProgress = 0f
            curlTouchPoint = CurlPt(w - w * PageCurlMath.travelFactor(twoPage), if (corner == PageCurlCorner.TOP_RIGHT) 0f else h)
            curlView.configure(
                curlBitmap = frontBmp,
                underBitmap = underBmp,
                paperBackground = background,
                backBitmap = if (twoPage) underBmp else null,
                twoPage = twoPage,
            )
            renderCurl(curlTouchPoint)
            return true
        }
    }

    private fun renderCurl(touch: CurlPt) {
        val state = PageCurlMath.solve(
            width = width.toFloat(),
            height = height.toFloat(),
            touchX = touch.x,
            touchY = touch.y,
            corner = curlCorner,
            twoPage = curlTwoPage,
        )
        curlView.render(state)
    }

    private fun settleCurl(commit: Boolean, initialVelocity: Float) {
        cancelAnimator()
        val target = if (commit) 1f else 0f
        if (curlIsTap && commit) {
            val nowMs = android.os.SystemClock.uptimeMillis()
            rapidTapCurlStreak = if (nowMs - lastTapCurlMs < 450L) minOf(4, rapidTapCurlStreak + 1) else 0
            lastTapCurlMs = nowMs
            if (rapidTapCurlStreak > 0 && curlProgress < 0.05f) {
                curlProgress = 0.05f
            }
        }
        val startProgress = curlProgress
        val remaining = abs(target - startProgress)
        if (instantTurn || remaining < 0.002f) {
            finishCurl(commit)
            return
        }
        val towardVel = if (target > startProgress) initialVelocity else -initialVelocity
        val speedBoost = (towardVel * 0.22f).coerceIn(0f, 2.2f)
        val tapBaseSec = when {
            rapidTapCurlStreak >= 2 -> 0.16f
            rapidTapCurlStreak == 1 -> 0.21f
            curlTwoPage -> 0.38f
            else -> 0.36f
        }
        val baseSec = if (curlIsTap) tapBaseSec else 0.32f
        val durationSec = (remaining * baseSec / (1f + speedBoost)).coerceIn(0.13f, 0.38f)
        val startY = curlTouchPoint.y
        val restY = if (curlCorner == PageCurlCorner.TOP_RIGHT) 0f else height.toFloat()
        val dist = target - startProgress
        val m0 = if (abs(dist) > 0.01f) ((initialVelocity * durationSec) / dist).coerceIn(-0.5f, 2.8f) else 0f

        val anim = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = (durationSec * 1000f).roundToInt().toLong()
            interpolator = LinearInterpolator()
            addUpdateListener {
                val t = it.animatedValue as Float
                val oneMinus = 1f - t
                val eased = if (curlIsTap) {
                    1f - Math.pow(oneMinus.toDouble(), 2.3).toFloat()
                } else {
                    val h10 = t * oneMinus * oneMinus
                    val h01 = t * t * (3f - 2f * t)
                    val hermite = (h01 + h10 * m0).coerceIn(0f, 1f)
                    val easeOut = 1f - oneMinus * oneMinus * oneMinus
                    0.55f * hermite + 0.45f * easeOut
                }
                curlProgress = (startProgress + dist * eased).coerceIn(0f, 1f)
                val curlFraction = if (curlForward) curlProgress else (1f - curlProgress)
                val pt = if (curlIsTap) {
                    PageCurlMath.tapTouchPoint(curlFraction, width.toFloat(), height.toFloat(), twoPage = curlTwoPage)
                } else {
                    val ax = width.toFloat() - width.toFloat() * PageCurlMath.travelFactor(curlTwoPage) * curlFraction
                    val ay = if (curlCorner == PageCurlCorner.HORIZONTAL) height.toFloat() else (startY + (restY - startY) * eased)
                    CurlPt(ax, ay)
                }
                curlTouchPoint = pt
                renderCurl(pt)
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (animator === animation) finishCurl(commit)
                }
            })
        }
        animator = anim
        anim.start()
    }

    private fun finishCurl(commit: Boolean) {
        animator = null
        curlView.reset()
        val wasActive = curlActive
        curlActive = false
        if (!wasActive) return
        if (commit) {
            position = curlTargetPos
            landed()
        } else {
            pendingManualSound = false
            position = curlFromPos
            render()
        }
    }

    private fun cancelCurl() {
        if (!curlActive) return
        cancelAnimator()
        curlView.reset()
        curlActive = false
        position = curlFromPos
        render()
    }

    // MARK: Touch

    private fun shouldYieldHorizontalTouchToWebView(): Boolean {
        val wv = current?.webView
        return PagerTouchPolicy.shouldYieldHorizontalToWebView(
            hasTextSelection = wv?.hasTextSelection == true,
            isDraggingMark = wv?.isDraggingMark == true,
            actionModeInTouch = wv?.actionModeInTouch == true,
            overScrollableTable = touchOverScrollableTable,
        )
    }

    override fun requestDisallowInterceptTouchEvent(disallowIntercept: Boolean) {
        if (!PagerTouchPolicy.shouldAllowChildDisallowIntercept(mode, disallowIntercept, shouldYieldHorizontalTouchToWebView())) {
            return
        }
        super.requestDisallowInterceptTouchEvent(disallowIntercept)
    }

    private fun activePointerIndex(e: MotionEvent): Int {
        if (activePointerId != MotionEvent.INVALID_POINTER_ID) {
            val idx = e.findPointerIndex(activePointerId)
            if (idx >= 0) return idx
        }
        if (e.pointerCount > 0) {
            activePointerId = e.getPointerId(0)
            return 0
        }
        return -1
    }

    private fun handleSecondaryPointerUp(e: MotionEvent) {
        val upIndex = e.actionIndex
        if (e.getPointerId(upIndex) != activePointerId) return
        val nextIndex = if (upIndex == 0) 1 else 0
        if (nextIndex < e.pointerCount) {
            val prevX = e.getX(upIndex)
            val prevY = e.getY(upIndex)
            val nextX = e.getX(nextIndex)
            val nextY = e.getY(nextIndex)
            activePointerId = e.getPointerId(nextIndex)
            downX += nextX - prevX
            downY += nextY - prevY
            velocity?.clear()
        } else {
            activePointerId = MotionEvent.INVALID_POINTER_ID
        }
    }

    private fun endTouchTracking() {
        dragging = false
        touchOverScrollableTable = false
        touchSeq++
        activePointerId = MotionEvent.INVALID_POINTER_ID
        velocity?.recycle()
        velocity = null
        parent?.requestDisallowInterceptTouchEvent(false)
    }

    private fun nudgeUnreadyNeighbour(forward: Boolean) {
        val cur = current ?: return
        val slot = if (forward) nextSlot else previousSlot
        if (slot?.isReady == true) return
        if (slot != null) {
            slot.webView.alpha = 1f
            slot.webView.invalidate()
        } else {
            val hasNeighbour = cur.section?.let { if (forward) next(it) else previous(it) } != null
            if (hasNeighbour) loadNeighbours()
        }
    }

    private var fallbackTapRunnable: Runnable? = null
    private var tapDownTimeMs = 0L
    private var tapDownX = 0f
    private var tapDownY = 0f
    private var tapMoved = false

    private fun cancelFallbackTap() {
        fallbackTapRunnable?.let(::removeCallbacks)
        fallbackTapRunnable = null
    }

    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> listener?.pageTouch(true)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> listener?.pageTouch(false)
        }
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                cancelFallbackTap()
                tapDownTimeMs = android.os.SystemClock.uptimeMillis()
                tapDownX = ev.x
                tapDownY = ev.y
                tapMoved = false
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> {
                tapMoved = true
                cancelFallbackTap()
            }
            MotionEvent.ACTION_MOVE -> {
                if (!tapMoved && (abs(ev.x - tapDownX) > touchSlop || abs(ev.y - tapDownY) > touchSlop)) {
                    tapMoved = true
                }
            }
            MotionEvent.ACTION_UP -> {
                val quickTap = !tapMoved &&
                    !dragging &&
                    !pulling &&
                    !verticalTransitioning &&
                    (android.os.SystemClock.uptimeMillis() - tapDownTimeMs) < 450L
                val selecting = current?.webView?.let { it.hasTextSelection || it.isDraggingMark || it.actionModeInTouch } == true
                if (quickTap && !selecting && !closed) {
                    val curReady = current?.isReady == true && loadingCurtain.visibility != View.VISIBLE
                    if (!curReady) {
                        // Page is blank/loading: let a tap immediately toggle reader chrome so the user is never trapped.
                        listener?.onChromeFallbackTap()
                    } else if (width > 0 && height > 0) {
                        val nx = ev.x / width
                        val ny = ev.y / height
                        if (nx in 0.30f..0.70f && ny in 0.22f..0.78f) {
                            val runnable = Runnable {
                                fallbackTapRunnable = null
                                if (!closed && !dragging && !pulling && !verticalTransitioning) {
                                    listener?.onChromeFallbackTap()
                                }
                            }
                            fallbackTapRunnable = runnable
                            postDelayed(runnable, 420L)
                        }
                    }
                }
            }
        }
        return super.dispatchTouchEvent(ev)
    }

    override fun onInterceptTouchEvent(e: MotionEvent): Boolean {
        if (mode == LayoutMode.SCROLLED) return interceptVerticalPull(e)
        if (mode != LayoutMode.PAGINATED) return false
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                pendingContinuousEdge = null
                activePointerId = e.getPointerId(0)
                downX = e.x
                downY = e.y
                dragging = false
                touchOverScrollableTable = false
                val seq = ++touchSeq
                parent?.requestDisallowInterceptTouchEvent(false)
                if (mayHaveScrollableTables) {
                    current?.webView?.let { wv ->
                        val density = resources.displayMetrics.density.coerceAtLeast(1f)
                        val cx = e.x / density
                        val cy = e.y / density
                        wv.evaluateJavascript("window.yy&&yy.canScrollTableAt($cx,$cy,0)") { res ->
                            if (seq == touchSeq && !dragging && res == "true") touchOverScrollableTable = true
                        }
                    }
                }
                velocity?.recycle()
                velocity = VelocityTracker.obtain().apply { addMovement(e) }
                // Finish an in-flight turn immediately so rapid taps register as the next page turn
                // instead of being intercepted and swallowed as a zero-distance drag.
                finishInFlightTurn()
                if (coverActive) cancelCover()
                if (curlActive) cancelCurl()
                if (!position.isFinite()) position = (current?.page ?: 0).toFloat()
            }
            MotionEvent.ACTION_MOVE -> {
                velocity?.addMovement(e)
                val idx = activePointerIndex(e)
                if (idx < 0) return false
                val x = e.getX(idx)
                val y = e.getY(idx)
                val dx = x - downX
                val dy = y - downY
                if (shouldYieldHorizontalTouchToWebView()) return false
                if (abs(dx) > touchSlop && abs(dx) > abs(dy) * 1.2f) {
                    startDrag()
                    downX = x
                    return true
                }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                handleSecondaryPointerUp(e)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                endTouchTracking()
            }
        }
        return false
    }

    private fun interceptVerticalPull(e: MotionEvent): Boolean {
        if (current?.webView?.selecting == true) return false
        if (verticalTransitioning) return true
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                pendingContinuousEdge = null
                downX = e.x
                downY = e.y
                pulling = false
                pullDir = 0
                pullArmed = false
                if (verticalAnimator != null) {
                    verticalAnimator?.cancel()
                    verticalAnimator = null
                }
                val view = current?.webView
                downAtTop = view != null && !view.canScrollVertically(-1)
                downAtBottom = view != null && !view.canScrollVertically(1)
            }
            MotionEvent.ACTION_MOVE -> {
                val view = current?.webView ?: return false
                if (view.selecting) return false
                val dx = e.x - downX
                val dy = e.y - downY
                if (abs(dy) > touchSlop && abs(dy) > abs(dx) * 1.2f) {
                    val dir = ScrolledPullMath.edgeDirection(dy, canScrollUp = !downAtTop, canScrollDown = !downAtBottom)
                    if (dir != 0 && !view.canScrollVertically(dir)) {
                        // Continuous scroll previews handle all interior chapter boundaries seamlessly;
                        // only keep the end-of-book pull cue when there is no next chapter.
                        if (dir < 0 || nextSlot != null) return false
                        pulling = true
                        pullDir = dir
                        pullStartY = e.y
                        pullArmed = false
                        parent?.requestDisallowInterceptTouchEvent(true)
                        return true
                    }
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                downAtTop = false
                downAtBottom = false
                parent?.requestDisallowInterceptTouchEvent(false)
            }
        }
        return false
    }

    private fun startDrag() {
        pendingTurn = 0
        dragging = true
        val safePos = if (position.isFinite()) position else (current?.page ?: 0).toFloat()
        position = safePos
        startPosition = safePos
        dragStartY = downY
        parent?.requestDisallowInterceptTouchEvent(true)
        listener?.turnedByHand(this)
    }

    private fun rubberBand(d: Float): Float = (1f - 1f / (d * 1.6f + 1f)) * 0.28f

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (mode == LayoutMode.SCROLLED) return handleVerticalPullTouch(e)
        velocity?.addMovement(e)
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                activePointerId = e.getPointerId(0)
                downX = e.x
                downY = e.y
                if (velocity == null) velocity = VelocityTracker.obtain().apply { addMovement(e) }
            }
            MotionEvent.ACTION_POINTER_UP -> {
                handleSecondaryPointerUp(e)
            }
            MotionEvent.ACTION_MOVE -> {
                val idx = activePointerIndex(e)
                if (idx < 0) return true
                val x = e.getX(idx)
                val y = e.getY(idx)
                if (!dragging) {
                    val dx0 = x - downX
                    val dy0 = y - downY
                    if (!shouldYieldHorizontalTouchToWebView() && abs(dx0) > touchSlop && abs(dx0) > abs(dy0) * 1.2f) {
                        startDrag()
                        downX = x
                    } else {
                        return true
                    }
                }
                if (dragging) {
                    val cur = current ?: return true
                    if (width <= 0) return true
                    val n = maxOf(1, cur.layout?.pageCount ?: 1)
                    val dx = x - downX
                    val forwardSign = if (isVertical) 1f else -1f
                    if (useCoverOverlay) {
                        if (!coverActive && abs(dx) > 2f) {
                            val forward = dx * forwardSign > 0f
                            if (beginCover(forward)) {
                                pendingManualSound = true
                            } else {
                                val targetPage = cur.page + if (forward) 1 else -1
                                if (targetPage >= n || targetPage < 0) nudgeUnreadyNeighbour(forward)
                            }
                        }
                        if (coverActive) {
                            val raw = (if (coverForward) 1f else -1f) * forwardSign * dx / width
                            renderCover(raw)
                            return true
                        }
                        if (isVertical) {
                            // Book edge in vertical RTL: horizontal rubber-band without touching scrollY.
                            val sign = if (dx >= 0f) 1f else -1f
                            cur.webView.translationX = sign * rubberBand(abs(dx) / width) * width
                            return true
                        }
                    }
                    if (instantTurn) {
                        return true
                    }
                    if (useCurl) {
                        if (!curlActive && abs(dx) > 2f) {
                            val forward = dx < 0f
                            val corner = PageCurlMath.cornerForStartY(dragStartY, height.toFloat())
                            if (beginCurl(forward, corner, isTap = false)) {
                                pendingManualSound = true
                                downX = x
                            } else {
                                val targetPage = cur.page + if (forward) 1 else -1
                                if (targetPage >= n || targetPage < 0) nudgeUnreadyNeighbour(forward)
                            }
                        }
                        if (curlActive) {
                            val rawDelta = if (curlForward) (downX - x) else (x - downX)
                            curlProgress = (rawDelta / width).coerceIn(0f, 1f)
                            val pt = PageCurlMath.dragTouchPoint(
                                startX = downX,
                                currentX = x,
                                currentY = y,
                                width = width.toFloat(),
                                height = height.toFloat(),
                                forward = curlForward,
                                corner = curlCorner,
                                twoPage = curlTwoPage,
                            )
                            curlTouchPoint = pt
                            renderCurl(pt)
                            return true
                        }
                    }
                    var p = startPosition - dx / width
                    // Past the book's first or last page the strip gives asymptotically.
                    val low = if (previousSlot?.isReady == true) -1f else 0f
                    val high = if (nextSlot?.isReady == true) n.toFloat() else (n - 1).toFloat()
                    if (p < 0f && previousSlot?.isReady != true) nudgeUnreadyNeighbour(forward = false)
                    if (p > (n - 1).toFloat() && nextSlot?.isReady != true) nudgeUnreadyNeighbour(forward = true)
                    if (p < low) p = low - rubberBand(low - p)
                    if (p > high) p = high + rubberBand(p - high)
                    position = p
                    render()
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val cancelled = e.actionMasked == MotionEvent.ACTION_CANCEL
                val wasDragging = dragging
                val trackedVelocity = velocity
                val idx = activePointerIndex(e)
                val upX = if (idx >= 0) e.getX(idx) else downX
                if (wasDragging && !cancelled) {
                    trackedVelocity?.computeCurrentVelocity(1000)
                }
                val v = if (wasDragging && !cancelled) (trackedVelocity?.xVelocity ?: 0f) else 0f
                endTouchTracking()
                if (wasDragging) {
                    if (cancelled) {
                        pendingManualSound = false
                        if (coverActive) {
                            cancelCover()
                        } else if (curlActive) {
                            cancelCurl()
                        } else if (isVertical) {
                            current?.webView?.animate()?.cancel()
                            current?.webView?.translationX = 0f
                        } else {
                            val cur = current
                            val n = maxOf(1, cur?.layout?.pageCount ?: 1)
                            position = PagerTouchPolicy.resolveCancelPosition(startPosition, cur?.page ?: 0, n)
                            render()
                        }
                        return true
                    }
                    if (coverActive) {
                        val forwardSign = if (isVertical) 1f else -1f
                        val signedV = (if (coverForward) 1f else -1f) * forwardSign * v
                        val flingCommit = signedV > minFling * 2.2f
                        val flingCancel = signedV < -minFling * 2.2f
                        val commit = when {
                            flingCommit -> true
                            flingCancel -> false
                            else -> coverProgress >= 0.35f
                        }
                        val v0 = if (width > 0) signedV / width else 0f
                        settleCover(commit = commit, initialVelocity = v0)
                        return true
                    }
                    if (instantTurn) {
                        val cur = current
                        val n = cur?.layout?.pageCount ?: 1
                        val dx = upX - downX
                        if (isVertical && cur != null && abs(cur.webView.translationX) > 0.5f) {
                            cur.webView.animate().translationX(0f).setDuration(160)
                                .setInterpolator(android.view.animation.DecelerateInterpolator(2.2f)).start()
                        } else {
                            val step = InstantTurnPolicy.resolveInstantSwipeStep(
                                dx = dx,
                                velocityX = v,
                                width = width,
                                minFlingVelocity = minFling,
                                isVertical = isVertical,
                            )
                            if (step != 0) {
                                val target = (cur?.page ?: 0) + step
                                val low = if (previousSlot?.isReady == true) -1 else 0
                                val high = if (nextSlot?.isReady == true) n else (n - 1)
                                if (target in low..high) {
                                    pendingManualSound = true
                                    settle(target.toFloat(), animated = false)
                                } else if (target >= n || target < 0) {
                                    nudgeUnreadyNeighbour(forward = step > 0)
                                }
                            }
                        }
                        return true
                    }
                    if (isVertical) {
                        val cur = current
                        if (cur != null && abs(cur.webView.translationX) > 0.5f) {
                            cur.webView.animate().translationX(0f).setDuration(160)
                                .setInterpolator(android.view.animation.DecelerateInterpolator(2.2f)).start()
                        }
                        return true
                    }
                    if (curlActive) {
                        val flingCommit = if (curlForward) v < -minFling * 2.0f else v > minFling * 2.0f
                        val flingCancel = if (curlForward) v > minFling * 2.0f else v < -minFling * 2.0f
                        val commit = when {
                            flingCommit -> true
                            flingCancel -> false
                            else -> curlProgress >= 0.32f
                        }
                        val v0 = if (width > 0) (if (curlForward) -v else v) / width else 0f
                        settleCurl(commit = commit, initialVelocity = v0)
                        return true
                    }
                    val cur = current
                    val n = maxOf(1, cur?.layout?.pageCount ?: 1)
                    val base = floor(startPosition + 0.0001f)
                    val movedEnough = abs(position - startPosition) > 0.02f
                    var target = when {
                        movedEnough && v < -minFling * 2.5f -> floor(position) + 1
                        movedEnough && v > minFling * 2.5f -> floor(position + 0.9999f) - 1
                        else -> position.roundToInt().toFloat()
                    }
                    // One page per swipe, like a book.
                    target = target.coerceIn(base - 1, base + 1)
                    val low = if (previousSlot?.isReady == true) -1f else 0f
                    val high = if (nextSlot?.isReady == true) n.toFloat() else (n - 1).toFloat()
                    val v0 = if (width > 0) -v / width else 0f
                    pendingManualSound = true
                    settle(target.coerceIn(low, high), animated = !instantTurn, initialVelocity = v0)
                }
            }
        }
        return true
    }

    private fun handleVerticalPullTouch(e: MotionEvent): Boolean {
        if (verticalTransitioning) return true
        if (!pulling) return false
        val cur = current ?: return true
        val density = resources.displayMetrics.density
        val maxPull = 160f * density
        val threshold = 56f * density
        val hysteresis = 8f * density
        when (e.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                val raw = maxOf(0f, -(e.y - pullStartY) * pullDir)
                val visual = ScrolledPullMath.rubberBand(raw, maxPull)
                if (!calm) cur.webView.translationY = -pullDir * visual
                val target = if (pullDir > 0) nextSlot else previousSlot
                val hasTarget = target != null
                val wasArmed = pullArmed
                val armed = ScrolledPullMath.isArmed(visual, wasArmed, threshold, hysteresis)
                if (armed && !wasArmed) {
                    performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                }
                pullArmed = armed
                updatePullCue(
                    forward = pullDir > 0,
                    armed = armed && hasTarget,
                    hasTarget = hasTarget,
                    targetSection = target?.section,
                    progress = ((visual - 6f * density) / (threshold - 6f * density)).coerceIn(0f, 1f),
                )
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val cancelled = e.actionMasked == MotionEvent.ACTION_CANCEL
                val shouldCross = !cancelled && pullArmed
                val dir = pullDir
                val offset = cur.webView.translationY
                pulling = false
                pullDir = 0
                pullArmed = false
                parent?.requestDisallowInterceptTouchEvent(false)
                hidePullCue(animated = !shouldCross && !cancelled)
                if (cancelled) {
                    verticalAnimator?.cancel()
                    verticalAnimator = null
                    cur.webView.translationY = 0f
                    return true
                }
                if (shouldCross) {
                    val target = if (dir > 0) nextSlot else previousSlot
                    if (target?.isReady == true) {
                        listener?.turnedByHand(this)
                        crossVertically(forward = dir > 0, initialOffset = offset, animated = !calm)
                        return true
                    }
                }
                snapBackVertical()
            }
        }
        return true
    }

    private fun withAlpha(color: Int, alpha: Float): Int =
        Color.argb((alpha.coerceIn(0f, 1f) * 255f).roundToInt(), Color.red(color), Color.green(color), Color.blue(color))

    private fun updatePullCueColors(armed: Boolean = false) {
        val density = resources.displayMetrics.density
        val fg = if (armed) accent else withAlpha(ink, 0.72f)
        pullCueArrow.setTextColor(fg)
        pullCueLabel.setTextColor(fg)
        pullCueBg.setColor(withAlpha(background, 0.94f))
        val stroke = if (armed) withAlpha(accent, 0.42f) else withAlpha(ink, 0.16f)
        pullCueBg.setStroke(maxOf(1, (0.75f * density).roundToInt()), stroke)
    }

    private fun updatePullCue(forward: Boolean, armed: Boolean, hasTarget: Boolean, targetSection: Int?, progress: Float) {
        val density = resources.displayMetrics.density
        val text = if (!hasTarget) {
            t("已是最后一章")
        } else {
            val title = targetSection?.let { chapterTitle?.invoke(it) }?.trim()?.takeIf { it.isNotEmpty() }
            val fallback = if (forward) t("下一章") else t("上一章")
            val dest = title ?: fallback
            val verb = when {
                forward && armed -> t("松手进入")
                forward -> t("继续上拉")
                armed -> t("松手回到")
                else -> t("继续下拉")
            }
            "$verb · $dest"
        }
        if (pullCueLabel.text != text) pullCueLabel.text = text
        val maxW = maxOf((120f * density).roundToInt(), minOf(width - (72f * density).roundToInt(), (260f * density).roundToInt()))
        if (pullCueLabel.maxWidth != maxW) pullCueLabel.maxWidth = maxW
        val arrowVis = if (hasTarget) View.VISIBLE else View.GONE
        if (pullCueArrow.visibility != arrowVis) pullCueArrow.visibility = arrowVis
        if (hasTarget) {
            val glyph = if (forward) (if (armed) "↓" else "↑") else (if (armed) "↑" else "↓")
            if (pullCueArrow.text != glyph) pullCueArrow.text = glyph
        }
        updatePullCueColors(armed)
        val lp = pullCue.layoutParams as LayoutParams
        val wantGravity = Gravity.CENTER_HORIZONTAL or if (forward) Gravity.BOTTOM else Gravity.TOP
        val wantBottom = if (forward) insetBottom + (bottomClearanceDp * density).roundToInt() else 0
        val wantTop = if (forward) 0 else insetTop + (14f * density).roundToInt()
        if (lp.gravity != wantGravity || lp.bottomMargin != wantBottom || lp.topMargin != wantTop) {
            lp.gravity = wantGravity
            lp.bottomMargin = wantBottom
            lp.topMargin = wantTop
            pullCue.layoutParams = lp
        }
        val wantVis = if (progress > 0.01f) View.VISIBLE else View.GONE
        if (pullCue.visibility != wantVis) {
            pullCue.visibility = wantVis
            if (wantVis == View.VISIBLE) pullCue.translationZ = Z_PULL_CUE
        }
        pullCue.alpha = progress
    }

    private fun hidePullCue(animated: Boolean) {
        if (pullCue.visibility != View.VISIBLE) return
        pullCue.animate().cancel()
        if (!animated || calm) {
            pullCue.alpha = 0f
            pullCue.visibility = View.GONE
            return
        }
        pullCue.animate().alpha(0f).setDuration(150).withEndAction {
            if (pullCue.alpha <= 0.01f) pullCue.visibility = View.GONE
        }.start()
    }

    private fun snapBackVertical() {
        val cur = current ?: return
        val start = cur.webView.translationY
        verticalAnimator?.cancel()
        if (calm || abs(start) < 0.5f) {
            cur.webView.translationY = 0f
            return
        }
        val anim = ValueAnimator.ofFloat(start, 0f).apply {
            duration = 180
            interpolator = DecelerateInterpolator(1.6f)
            addUpdateListener { cur.webView.translationY = it.animatedValue as Float }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (verticalAnimator === animation) verticalAnimator = null
                }
            })
        }
        verticalAnimator = anim
        anim.start()
    }

    private fun crossVertically(forward: Boolean, initialOffset: Float, animated: Boolean) {
        if (verticalTransitioning) return
        val cur = current ?: return
        val target = (if (forward) nextSlot else previousSlot) ?: return
        if (!target.isReady) return
        hidePullCue(animated = false)
        target.call("yy.scrollToSectionEdge('${if (forward) "start" else "end"}')")
        val finish = {
            verticalTransitioning = false
            cur.webView.translationY = 0f
            target.webView.translationY = 0f
            if (current === cur) {
                pinnedPosition = null
                current = target
                val last = (target.layout?.pageCount ?: 1) - 1
                target.page = if (forward) 0 else last
                position = target.page.toFloat()
                loadNeighbours()
                render()
                listener?.moved(this)
            }
        }
        if (!animated || calm || height <= 0) {
            finish()
            return
        }
        verticalTransitioning = true
        val h = height.toFloat()
        val startCurY = initialOffset.coerceIn(-h * 0.45f, h * 0.45f)
        val endCurY = if (forward) -h else h
        val startTargetY = if (forward) h + startCurY else -h + startCurY
        target.webView.visibility = View.VISIBLE
        target.webView.translationX = 0f
        target.webView.translationY = startTargetY
        target.webView.translationZ = Z_ACTIVE_PAGE
        cur.webView.translationY = startCurY
        cur.webView.translationZ = Z_ACTIVE_UNDER
        verticalAnimator?.let { verticalAnimator = null; it.cancel() }
        val anim = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 260
            interpolator = DecelerateInterpolator(1.8f)
            addUpdateListener {
                val f = it.animatedValue as Float
                cur.webView.translationY = startCurY + (endCurY - startCurY) * f
                target.webView.translationY = startTargetY * (1f - f)
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (verticalAnimator !== animation) return
                    verticalAnimator = null
                    finish()
                }
            })
        }
        verticalAnimator = anim
        anim.start()
    }

    private fun resetVerticalPull() {
        verticalAnimator?.let { verticalAnimator = null; it.cancel() }
        verticalTransitioning = false
        continuousSwitching = false
        continuousTarget = null
        pendingContinuousEdge = null
        pulling = false
        pullDir = 0
        pullArmed = false
        downAtTop = false
        downAtBottom = false
        (slots + spare).forEach { it.webView.translationY = 0f }
        hidePullCue(animated = false)
    }

    // MARK: Messages

    private fun received(page: SectionPage, m: ReaderMessage) {
        if (closed) return
        if (BuildConfig.DEBUG && m.type != "log") android.util.Log.d("yuyue-reader", "${m.type} section=${m.section} page.section=${page.section} pages=${m.pageCount}")
        if (m.section != null && m.section != page.section) return
        when (m.type) {
            "log" -> if (BuildConfig.DEBUG) android.util.Log.d("yuyue-reader", m.json.optString("level") + " " + m.json.optString("message"))
            "ready", "layout" -> {
                val isFirstLayout = m.type == "ready" || page.layout == null
                if (isFirstLayout) {
                    val uiTag = when (app.yuyue.L10n.kind) {
                        app.yuyue.L10n.Kind.En -> "'en'"
                        app.yuyue.L10n.Kind.Hant -> "'zh-Hant'"
                        app.yuyue.L10n.Kind.Hans -> "'zh'"
                    }
                    page.call("yy.setUi($uiTag)")
                    // First: it rebuilds the section's boxes; the rest are drawn on them.
                    if (bubbles) sendBubbles(page)
                    sendChapterSummary(page)
                    sendColorLayers(page)
                    sendMarks(page)
                    sendHits(page)
                    sendSource(page)
                    sendForeign(page)
                    sendInk(page)
                    sendStepMode(page)
                    listener?.sectionReady(page)
                }
                page.take(m)
                val expectedGen = page.generation
                scope.launch {
                    val shown = page.settle()
                    if (closed || page.generation != expectedGen) return@launch
                    if (page === current) {
                        if (shown || page.isReady) {
                            firstPageReady = true
                            rendererCrashRetries = 0
                            stalledLoadRetries = 0
                            if (shown || m.type == "layout") cancelInstantHold(flushMoved = false)
                            if (shown || (!dragging && animator == null && !coverActive && !curlActive)) {
                                position = page.page.toFloat()
                                render()
                            }
                            if (shown || m.type == "layout") listener?.moved(this@ReaderPager)
                            if (loadingCurtain.visibility == View.VISIBLE) {
                                revealCurrentPageAfterPaint(page, expectedGen)
                            } else if (slots.size == 1) {
                                loadNeighbours()
                            } else if (mode == LayoutMode.SCROLLED) {
                                syncContinuousNeighbors(page)
                            }
                        }
                    } else if (mode == LayoutMode.SCROLLED && page.isReady) {
                        if (page !== continuousTarget) {
                            if (page === previousSlot) page.call("yy.scrollToSectionEdge('end')")
                            else if (page === nextSlot) page.call("yy.scrollToSectionEdge('start')")
                        }
                        render()
                    } else {
                        render()
                    }
                    val pendingEdge = pendingContinuousEdge
                    if (pendingEdge != null && mode == LayoutMode.SCROLLED && page.isReady &&
                        ((pendingEdge.first && page === nextSlot) || (!pendingEdge.first && page === previousSlot))
                    ) {
                        pendingContinuousEdge = null
                        handleContinuousEdge(forward = pendingEdge.first, carry = pendingEdge.second)
                    } else if (pendingTurn > 0 && page === nextSlot && page.isReady) {
                        pendingTurn = 0
                        turn(true)
                    } else if (pendingTurn < 0 && page === previousSlot && page.isReady) {
                        pendingTurn = 0
                        turn(false)
                    }
                }
            }
            "tap" -> {
                cancelFallbackTap()
                if (page === current && !dragging && !pulling && !verticalTransitioning) listener?.tapped(m)
            }
            "doubleTap" -> {
                cancelFallbackTap()
                if (page === current) listener?.doubleTapped(m)
            }
            "bubble" -> {
                cancelFallbackTap()
                if (page === current) {
                    val section = page.section
                    val l = section?.let { bubbleLines[it] }?.getOrNull(m.line ?: -1)
                    if (section != null && l != null) listener?.bubble(l, section, m.choice, m.x ?: 0.0, m.y ?: 0.0)
                }
            }
            "selection" -> {
                cancelFallbackTap()
                if (page === current) {
                    page.webView.hasTextSelection = m.start != null && m.end != null && !m.text.isNullOrBlank()
                    listener?.selected(m)
                }
            }
            "markDrag" -> {
                cancelFallbackTap()
                if (page === current) {
                    val drag = m.dragging == true
                    page.webView.isDraggingMark = drag
                    m.id?.let { listener?.markDragging(drag, it) }
                }
            }
            "markRange" -> {
                cancelFallbackTap()
                if (page === current) {
                    listener?.markRange(m)
                }
            }
            "page" -> if (page === current && page.isReady && mode == LayoutMode.PAGINATED) {
                // A selection handle can turn a page without handing the touch back to the pager.
                val target = m.page ?: return
                val count = page.layout?.pageCount ?: return
                if (target in 0 until count && target != page.page) {
                    // The WebView already scrolled itself. Calling render() here could apply
                    // another scroll before Chromium delivers the new offset to the View.
                    pinnedPosition = null
                    page.page = target
                    position = target.toFloat()
                    listener?.moved(this)
                }
            }
            "activePage" -> if (page === current) m.page?.let { listener?.inkReached(it) }
            "scroll" -> {
                // Kept for a neighbour too: it may be moved to its end before it comes in.
                page.scrolledTo = m.sentence
                if (page === current && page.isReady) {
                    if (m.sentence != null) pinnedPosition = null
                    listener?.moved(this)
                }
            }
            "continuousEdge" -> if (page === current && page.isReady && mode == LayoutMode.SCROLLED) {
                val dy = m.deltaY ?: return
                handleContinuousEdge(forward = dy > 0, carry = m.offset ?: 0)
            }
            "visibleTextRanges" -> if (page === current && m.confirmed) {
                val sec = m.section ?: return
                val lg = m.layoutGeneration ?: return
                if (sec == page.section && lg >= page.layoutGeneration && m.spans.isNotEmpty()) {
                    val converted = m.spans.mapNotNull { sp ->
                        if (sp.start.s < 0 || sp.start.o < 0 || sp.end.s < 0 || sp.end.o < 0) null
                        else uniffi.yuyue_core.TextSpan(
                            section = sec.toUInt(),
                            start = uniffi.yuyue_core.TextPoint(sp.start.s.toUInt(), sp.start.o.toUInt()),
                            end = uniffi.yuyue_core.TextPoint(sp.end.s.toUInt(), sp.end.o.toUInt()),
                        )
                    }
                    if (converted.isNotEmpty()) listener?.visibleSpans(converted, sec)
                }
            }
            "chapterSummary" -> {
                val act = m.action ?: return
                val sec = m.section ?: page.section ?: return
                listener?.chapterSummaryAction(act, sec)
            }
        }
    }

    // MARK: Where the reader is

    /** The section and sentence standing for what is on screen. */
    fun here(): Position? {
        val cur = current ?: return null
        val section = cur.section ?: return null
        val pinned = pinnedPosition?.takeIf { it.section == section.toUInt() }
        val layout = cur.layout ?: return pinned
        if (!cur.isReady) return pinned
        if (mode == LayoutMode.SCROLLED) {
            val sentence = cur.scrolledTo ?: pinned?.sentence?.toInt() ?: 0
            return Position(section.toUInt(), maxOf(0, sentence).toUInt())
        }
        if (pinned != null && layout.pageOf(pinned.sentence.toInt()) == cur.page) {
            return pinned
        }
        return Position(section.toUInt(), maxOf(0, layout.firstSentence(cur.page)).toUInt())
    }

    // MARK: 气泡模式

    /** The book's dialogue as bubbles. */
    var bubbles = false
        set(v) { if (v != field) { field = v; invalidateCurlCache(); slots.forEach(::sendBubbles) } }

    fun bubblesChanged() {
        if (bubbles) {
            invalidateCurlCache()
            slots.forEach(::sendBubbles)
        }
    }

    fun refreshChapterSummaries() {
        invalidateCurlCache()
        slots.forEach(::sendChapterSummary)
    }

    fun refreshChapterSummary(section: Int) {
        invalidateCurlCache()
        slots.filter { it.section == section }.forEach(::sendChapterSummary)
    }

    private fun sendChapterSummary(page: SectionPage) {
        val sec = page.section ?: return
        val state = chapterSummaryState?.invoke(sec) ?: ChapterSummaryHeadnoteState(false, null, false, false, null)
        page.call("yy.setChapterSummary(${state.toJson()})")
    }

    /** The lines last drawn per section: a tap on a bubble says which by its place in the list. */
    private val bubbleLines = HashMap<Int, List<uniffi.yuyue_core.BubbleLine>>()

    private fun sendBubbles(page: SectionPage) {
        val section = page.section ?: return
        if (!bubbles) return page.call("yy.setBubbles(null)")
        scope.launch {
            val got = withContext(Dispatchers.IO) {
                runCatching { core.sectionBubbles(bookID, section.toUInt()) }.getOrDefault(emptyList())
            }
            if (page.section != section || !bubbles) return@launch
            bubbleLines[section] = got
            val list = org.json.JSONArray()
            for (l in got) {
                val obj = org.json.JSONObject().put("first", l.first.toInt()).put("last", l.last.toInt()).put("start", l.start.toInt()).put("end", l.end.toInt())
                    .put("who", l.who ?: org.json.JSONObject.NULL).put("avatar", l.avatar).put("color", l.color).put("right", l.right)
                when (l.utteranceKind) {
                    uniffi.yuyue_core.UtteranceKind.INNER_THOUGHT -> {
                        obj.put("utteranceKind", "inner_thought")
                        obj.put("kindLabel", t("心里想"))
                    }
                    uniffi.yuyue_core.UtteranceKind.SYSTEM_ANNOUNCE -> obj.put("utteranceKind", "system_announce")
                    uniffi.yuyue_core.UtteranceKind.DIALOGUE -> obj.put("utteranceKind", "dialogue")
                }
                list.put(obj)
            }
            page.call("yy.setBubbles($list)")
        }
    }

    // MARK: Drawn in the text

    private var marks: List<uniffi.yuyue_core.Mark> = emptyList()
    private var hits: Pair<String, uniffi.yuyue_core.SearchHit?>? = null
    /** 沉浸阅读 can hide the highlights. */
    var marksHidden = false
        set(v) { field = v; invalidateCurlCache(); slots.forEach(::sendMarks) }
    /** Marks made since the book was opened: shown even then, or a colour picked would leave nothing on the page. */
    private val madeHere = mutableSetOf<String>()
    fun keepShown(id: String) { madeHere.add(id) }

    fun setMarks(list: List<uniffi.yuyue_core.Mark>) {
        marks = list
        invalidateCurlCache()
        slots.forEach(::sendMarks)
    }

    /** True while any loaded WebView believes text selection or handle dragging is active. */
    val isSelecting: Boolean
        get() = slots.any { it.webView.selecting } || spare.any { it.webView.selecting }

    /** Clears DOM text selection and immediately unlocks horizontal swipe interception (as on Apple). */
    fun clearSelection() {
        (slots + spare).forEach {
            it.webView.hasTextSelection = false
            it.webView.isDraggingMark = false
            it.webView.actionModeInTouch = false
        }
        current?.call("yy.clearSelection()")
    }

    /** Shows or hides draggable boundary handles on the active highlight. */
    fun setActiveMark(id: String?, pulse: Boolean = false) {
        if (id != null) {
            current?.call("yy.setActiveMark(${org.json.JSONObject.quote(id)}, $pulse)")
        } else {
            slots.forEach {
                it.webView.isDraggingMark = false
                it.call("yy.setActiveMark(null)")
            }
        }
    }

    /** Expands a highlight's range to cover its full sentence(s). */
    fun expandMarkToSentence(id: String) {
        current?.call("yy.expandMarkToSentence(${org.json.JSONObject.quote(id)})")
    }

    private var colorLayersRevision = 0

    /** Recomputes and applies 着色规则 layers to all mounted sections without reloading HTML. */
    fun refreshColorLayers() {
        colorLayersRevision++
        invalidateCurlCache()
        slots.forEach(::sendColorLayers)
    }

    private fun sendColorLayers(page: SectionPage) {
        val section = page.section ?: return
        val gen = page.generation
        val rev = colorLayersRevision
        scope.launch {
            val layers = withContext(Dispatchers.IO) {
                runCatching { core.sectionColorLayers(bookID, section.toUInt()) }.getOrDefault(emptyList())
            }
            if (page.section != section || page.generation != gen || rev != colorLayersRevision) return@launch
            val list = org.json.JSONArray()
            for (layer in layers) {
                val spans = org.json.JSONArray()
                for (sp in layer.spans) {
                    spans.put(
                        org.json.JSONObject()
                            .put("start", org.json.JSONObject().put("s", sp.startSentence.toInt()).put("o", sp.startOffset.toInt()))
                            .put("end", org.json.JSONObject().put("s", sp.endSentence.toInt()).put("o", sp.endOffset.toInt()))
                    )
                }
                list.put(
                    org.json.JSONObject()
                        .put("id", layer.ruleId)
                        .put("lightColor", layer.lightColor)
                        .put("darkColor", layer.darkColor)
                        .put("lightBg", layer.lightBg)
                        .put("darkBg", layer.darkBg)
                        .put("style", layer.style.cssName())
                        .put("priority", layer.priority)
                        .put("spans", spans)
                )
            }
            page.call("yy.setColorLayers($list)")
        }
    }

    /** Marks where `query` turns up; `current` in the solid colour. null clears. */
    fun setHits(query: String?, current: uniffi.yuyue_core.SearchHit?) {
        hits = query?.let { it to current }
        invalidateCurlCache()
        slots.forEach(::sendHits)
    }

    private fun sendMarks(page: SectionPage) {
        val section = page.section ?: return
        val list = org.json.JSONArray()
        for (m in marks) if (m.section.toInt() == section && (!marksHidden || m.id in madeHere)) {
            list.put(org.json.JSONObject().put("id", m.id)
                .put("start", org.json.JSONObject().put("s", m.start.sentence.toInt()).put("o", m.start.offset.toInt()))
                .put("end", org.json.JSONObject().put("s", m.end.sentence.toInt()).put("o", m.end.offset.toInt()))
                .put("style", m.style.css).put("note", m.note != null))
        }
        page.call("yy.setMarks($list)")
    }

    /** 书伴's 出处: exact span or fallback sentence washed in the accent until cleared. */
    private var source: Position? = null
    private var sourceSpan: uniffi.yuyue_core.TextSpan? = null

    fun setSource(p: Position?) {
        sourceSpan = null
        source = p
        invalidateCurlCache()
        slots.forEach(::sendSource)
    }

    fun setSourceSpan(span: uniffi.yuyue_core.TextSpan?) {
        sourceSpan = span
        source = span?.let { Position(it.section, it.start.sentence) }
        invalidateCurlCache()
        slots.forEach(::sendSource)
    }

    private fun sendSource(page: SectionPage) {
        val sp = sourceSpan
        if (sp != null && page.section == sp.section.toInt()) {
            val a = "{s:${sp.start.sentence},o:${sp.start.offset}}"
            val b = "{s:${sp.end.sentence},o:${sp.end.offset}}"
            page.call("yy.setSourceSpan($a, $b)")
            return
        }
        val s = source
        if (s == null || page.section != s.section.toInt()) return page.call("yy.setSource(null)")
        page.call("yy.setSource(${s.sentence})")
    }

    private fun sendHits(page: SectionPage) {
        val h = hits
        if (h == null || page.section == null) return page.call("yy.setHits(null, null)")
        val c = h.second?.takeIf { it.section.toInt() == page.section }?.let { "{s: ${it.sentence}, nth: ${it.nth}}" } ?: "null"
        page.call("yy.setHits(${org.json.JSONObject.quote(h.first)}, $c)")
    }

    // MARK: 外文原著

    /** All text can contain foreign words. A foreign chapter also translates on double tap. */
    var foreignSection: ((Int) -> Boolean)? = null
        set(value) { field = value; slots.forEach(::sendForeign) }
    /** 生词: dotted wherever they turn up. */
    private var vocab: List<String> = emptyList()
    /** The word being looked up. */
    private var looking: Triple<Int, TextPoint, TextPoint>? = null
    /** 译: translates whole paragraphs; the answers are kept per section. */
    var translator: (suspend (Int, List<String>, (List<String?>, String) -> Unit) -> Pair<List<String?>, String>)? = null
    var onTranslateStart: ((Int) -> Unit)? = null
    var onTranslateFinish: ((Int) -> Unit)? = null
    var onTranslateEmpty: ((Int) -> Unit)? = null
    var onTranslateFailed: ((String?) -> Unit)? = null
    var translating: Boolean = false
        private set
    private var translationOnly: Boolean = false
    private val translated = mutableMapOf<Int, org.json.JSONArray>()
    private val translatedText = mutableMapOf<Int, Map<String, String>>()

    internal fun cachedTranslation(section: Int, sentence: String): String? =
        translatedText[section]?.get(sentence.trim())

    private val translatingInFlight = mutableSetOf<Int>()
    private val translateJobs = mutableMapOf<Int, kotlinx.coroutines.Job>()
    private var translateGeneration: Long = 0L
    /** 难词注释: the harder words of a section and their meanings, from the core. */
    var glosser: ((Int) -> List<Pair<String, String>>)? = null
    private val glossed = mutableMapOf<Int, List<Pair<String, String>>>()
    private val glossing = mutableSetOf<Int>()
    private var glossRevision = 0
    /** 沉浸阅读 can hide 难词注释 too. */
    var glossesHidden = false
        set(value) {
            if (field == value) return
            field = value
            invalidateCurlCache()
            slots.forEach(::sendGlosses)
        }

    fun refreshGlosses() {
        if (glosser == null) return
        ++glossRevision
        glossing.clear()
        glossed.clear()
        slots.forEach(::sendGlosses)
    }

    fun setVocab(words: List<String>) {
        if (words == vocab) return
        vocab = words
        for (p in slots) if (p.section != null) p.call("yy.setVocab(${org.json.JSONArray(words)})")
    }

    fun setLooking(section: Int?, start: TextPoint?, end: TextPoint?) {
        looking = if (section != null && start != null && end != null) Triple(section, start, end) else null
        slots.forEach(::sendLooking)
    }

    /** Drops in-memory rendered translations so switching engines or target language re-fetches. */
    fun clearTranslations() {
        translateGeneration++
        translateJobs.values.forEach { it.cancel() }
        translateJobs.clear()
        translated.clear()
        translatedText.clear()
        translatingInFlight.clear()
    }

    /** 译 on or off, and whether to hide original source paragraphs (仅译文). */
    fun setTranslating(on: Boolean, only: Boolean = false) {
        if (on == translating && only == translationOnly) {
            if (on) {
                val cur = current
                if (cur != null && cur.section != null && translated[cur.section] == null && cur.section !in translatingInFlight) {
                    translate(cur)
                }
            }
            return
        }
        invalidateCurlCache()
        val wasOn = translating
        translating = on
        translationOnly = if (on) only else false
        if (on) {
            if (wasOn) {
                for (p in slots) if (p.section != null) p.call("yy.setTranslationOnly($translationOnly)")
                val cur = current
                if (cur != null && cur.section != null && translated[cur.section] == null) translate(cur)
            } else {
                val cur = current
                if (cur != null && cur.section != null) translate(cur)
            }
        } else {
            translateGeneration++
            translateJobs.values.forEach { it.cancel() }
            translateJobs.clear()
            translatingInFlight.clear()
            for (p in slots) if (p.section != null) p.call("yy.setTranslations(null)")
        }
    }

    private fun translate(page: SectionPage) {
        val section = page.section ?: return
        translated[section]?.let { done ->
            page.call("yy.setTranslations($done, $translationOnly)")
            onTranslateFinish?.invoke(section)
            return
        }
        if (!translatingInFlight.add(section)) return
        onTranslateStart?.invoke(section)
        val gen = translateGeneration
        val anchorSentence = page.layout?.firstSentence(page.page) ?: 0
        translateJobs[section]?.cancel()
        translateJobs[section] = scope.launch {
            try {
                val tr = translator ?: return@launch
                val raw = page.ask("yy.paragraphs()") as? org.json.JSONArray ?: return@launch
                if (translateGeneration != gen) return@launch
                val paragraphs = (0 until raw.length()).mapNotNull { raw.optJSONObject(it) }
                if (paragraphs.isEmpty()) {
                    if (translating && page === current) onTranslateEmpty?.invoke(section)
                    return@launch
                }

                // Prioritize paragraphs from the reader's visible page onward so the active view
                // receives translations in the very first batch.
                val pivot = paragraphs.indexOfFirst { it.optInt("last", 0) >= anchorSentence }.let { if (it >= 0) it else 0 }
                val orderedIndices = (pivot until paragraphs.size).toList() + (0 until pivot).toList()
                val orderedTexts = orderedIndices.map { paragraphs[it].optString("text", "") }

                fun buildItems(outputs: List<String?>, lang: String): org.json.JSONArray {
                    val entries = mutableListOf<Pair<Int, org.json.JSONObject>>()
                    for ((ordPos, origIdx) in orderedIndices.withIndex()) {
                        if (ordPos >= outputs.size) break
                        val t = outputs[ordPos]
                        val p = paragraphs[origIdx]
                        if (!t.isNullOrEmpty() && p.has("last")) {
                            entries.add(
                                origIdx to org.json.JSONObject()
                                    .put("last", p.optInt("last"))
                                    .put("text", t)
                                    .put("lang", lang),
                            )
                        }
                    }
                    entries.sortBy { it.first }
                    val arr = org.json.JSONArray()
                    for ((_, obj) in entries) arr.put(obj)
                    return arr
                }

                val (out, lang) = tr(section, orderedTexts) { partial, partialLang ->
                    if (translateGeneration != gen || !translating || page.section != section) return@tr
                    val partialItems = buildItems(partial, partialLang)
                    if (partialItems.length() > 0) {
                        page.call("yy.setTranslations($partialItems, $translationOnly)")
                    }
                }
                if (translateGeneration != gen) return@launch
                val items = buildItems(out, lang)
                if (items.length() == 0) {
                    if (translating && page === current) onTranslateFailed?.invoke(null)
                    return@launch
                }
                translatedText[section] = orderedTexts.zip(out).mapNotNull { (source, translatedLine) ->
                    translatedLine?.takeIf { it.isNotBlank() }?.let { source.trim() to it }
                }.toMap()
                translated[section] = items
                if (translating && page.section == section) {
                    page.call("yy.setTranslations($items, $translationOnly)")
                }
            } finally {
                if (translateGeneration == gen) {
                    translatingInFlight.remove(section)
                    translateJobs.remove(section)
                    onTranslateFinish?.invoke(section)
                }
            }
        }
    }

    private fun sendForeign(page: SectionPage) {
        val section = page.section ?: return
        val foreign = foreignSection?.invoke(section)
        page.call("yy.setLookup(${foreign != null}, ${foreign == true}, ${foreign != null})")
        if (vocab.isNotEmpty()) page.call("yy.setVocab(${org.json.JSONArray(vocab)})")
        sendGlosses(page)
        sendLooking(page)
        sendUnread(page)
        sendFlag(page)
        if (translating && page === current) translate(page)
    }

    /** 有声书: an amber line beside the paragraphs of a stretch the recording doesn't line up with. */
    private var flag: Triple<Int, Int, Int>? = null

    fun setFlag(section: Int, first: Int, last: Int) {
        val nw = Triple(section, first, last)
        if (nw == flag) return
        flag = nw
        slots.forEach(::sendFlag)
    }

    fun clearFlag() {
        if (flag == null) return
        flag = null
        slots.forEach(::sendFlag)
    }

    private fun sendFlag(page: SectionPage) {
        val f = flag
        if (f == null || page.section != f.first) return page.call("yy.setFlag(null)")
        page.call("yy.setFlag(${f.second}, ${f.third})")
    }

    /** 有声书: by section, the sentences the recording doesn't read, a shade lighter. */
    private var unread: Map<Int, List<Int>> = emptyMap()

    fun setUnread(all: Map<Int, List<Int>>) {
        if (all == unread) return
        unread = all
        slots.forEach(::sendUnread)
    }

    private fun sendUnread(page: SectionPage) {
        val section = page.section ?: return
        val list = unread[section]
        if (list.isNullOrEmpty()) return page.call("yy.setUnread(null)")
        page.call("yy.setUnread(${org.json.JSONArray(list)}, ${org.json.JSONObject.quote(app.yuyue.t("录音略过"))})")
    }

    private fun sendGlosses(page: SectionPage) {
        val section = page.section ?: return
        val g = glosser ?: return
        val styleObj = org.json.JSONObject()
            .put("glossSize", ForeignPrefs.glossSizeCss() ?: org.json.JSONObject.NULL)
            .put("glossColors", ForeignPrefs.glossColorsCss() ?: org.json.JSONObject.NULL)
        page.call("yy.applySettings($styleObj)")
        if (glossesHidden) return page.call("yy.setGlosses(null)")
        val list = glossed[section]
        if (list == null) {
            if (!glossing.add(section)) return
            val revision = glossRevision
            scope.launch {
                val result = withContext(Dispatchers.IO) { g(section) }
                if (revision != glossRevision) return@launch
                glossing.remove(section)
                glossed[section] = result
                slots.filter { it.section == section }.forEach(::sendGlosses)
            }
            return
        }
        page.call("yy.setGlosses(${org.json.JSONArray(list.map { org.json.JSONObject().put("form", it.first).put("gloss", it.second) })})")
    }

    private fun sendLooking(page: SectionPage) {
        val l = looking
        if (l == null || page.section != l.first) return page.call("yy.setLooking(null, null)")
        page.call("yy.setLooking(${l.second.json()}, ${l.third.json()})")
    }

    /** Hands JavaScript to the current section's reader. */
    fun call(expression: String) = current?.call(expression)

    /** Hands JavaScript to every loaded section (settings, marks hidden). */
    fun callAll(expression: String) = slots.forEach { it.call(expression) }

    /** Reader settings changed: every loaded section lays out again. */
    fun apply(settings: org.json.JSONObject) {
        cancelInstantHold()
        invalidateCurlCache()
        callAll("yy.applySettings(${settings})")
        if (mode == LayoutMode.SCROLLED) slots.forEach(::syncContinuousNeighbors)
    }

    /** Cancels or finishes any in-flight drag/animation/overlay so a screen lock or focus loss
     *  never leaves horizontal swiping or WebView touches stuck after unlock. */
    private fun resetTransientInteraction() {
        if (closed) return
        listener?.pageTouch(false)
        val hadActiveDrag = dragging || pulling
        endTouchTracking()
        pendingManualSound = false
        pendingTurn = 0
        cancelInstantHold()
        if (coverActive) cancelCover()
        if (curlActive) cancelCurl()
        if (hadActiveDrag) {
            cancelAnimator()
        } else {
            finishInFlightTurn()
        }
        scrollAnimator?.cancel()
        scrollAnimator = null
        resetVerticalPull()
        (slots + spare).forEach {
            it.webView.animate().cancel()
            it.webView.cancelTouch()
            it.webView.isDraggingMark = false
            it.webView.actionModeInTouch = false
        }
        if (mode == LayoutMode.PAGINATED) {
            val cur = current
            if (cur != null) {
                val maxPage = maxOf(0, (cur.layout?.pageCount ?: 1) - 1)
                val safePage = cur.page.coerceIn(0, maxPage)
                cur.page = safePage
                position = safePage.toFloat()
                render()
            }
        }
    }

    /** Called when the hosting Activity pauses or stops (e.g. screen lock). */
    fun onHostPause() {
        resetTransientInteraction()
    }

    /** Called when the hosting Activity resumes (e.g. screen unlock): reconciles WebView selection
     *  flags with ReaderModel and wakes any WebView slot that stalled while off-screen. */
    fun onHostResume(hasActiveSelection: Boolean, isDraggingMark: Boolean) {
        if (closed) return
        if (dragging || coverActive || curlActive || pulling || verticalTransitioning || animator != null || !position.isFinite()) {
            resetTransientInteraction()
        } else {
            parent?.requestDisallowInterceptTouchEvent(false)
            (slots + spare).forEach {
                it.webView.cancelTouch()
                it.webView.actionModeInTouch = false
            }
        }
        val reconciled = PagerTouchPolicy.reconcileWebViewFlags(
            hasActiveSelection = hasActiveSelection,
            isDraggingMark = isDraggingMark,
        )
        (slots + spare).forEach {
            if (!reconciled.keepTextSelection) {
                it.webView.hasTextSelection = false
                if (it.isReady) it.call("yy.clearSelection()")
            }
            if (!reconciled.keepMarkDrag) it.webView.isDraggingMark = false
        }
        wakeUnreadySlots()
        render()
    }

    private fun wakeUnreadySlots() {
        for (s in slots) {
            ensureWebViewBounds(s.webView)
            if (!s.isReady) {
                s.webView.alpha = 1f
                s.webView.invalidate()
                s.nudgeIfStalled()
            }
        }
        if (current?.isReady == true && slots.size == 1 && loadingCurtain.visibility != View.VISIBLE) {
            loadNeighbours()
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (closed) return
        flushPendingOpenIfReady()
        if (width > 0 && height > 0) {
            wakeUnreadySlots()
            current?.webView?.invalidate()
        }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (closed) return
        if (!hasWindowFocus) {
            resetTransientInteraction()
        } else {
            if (dragging || coverActive || curlActive || pulling || verticalTransitioning || !position.isFinite()) {
                resetTransientInteraction()
            }
            wakeUnreadySlots()
        }
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (closed) return
        if (visibility != View.VISIBLE) {
            resetTransientInteraction()
        } else {
            wakeUnreadySlots()
        }
    }

    override fun onDetachedFromWindow() {
        resetTransientInteraction()
        super.onDetachedFromWindow()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (closed || w <= 0 || h <= 0) return
        if (oldw > 0 && oldh > 0) listener?.pageResizing()
        cancelInstantHold()
        cancelCover()
        cancelCurl()
        invalidateCurlCache()
        for (s in slots) ensureWebViewBounds(s.webView)
        flushPendingOpenIfReady()
        geometryChanged()
        render()
    }

    fun close() {
        if (closed) return
        closed = true
        pendingOpen = null
        cancelPendingOpenRunnable()
        pinnedPosition = null
        listener = null
        current = null
        pendingTurn = 0
        hideLoadingCurtain()
        cancelInstantHold(flushMoved = false)
        cancelAnimator()
        scrollAnimator?.cancel()
        verticalAnimator?.cancel()
        cancelCover()
        cancelCurl()
        coverOverlay.setImageDrawable(null)
        coverDrawable = null
        coverBitmap?.recycle()
        coverBitmap = null
        curlBitmap?.recycle()
        curlBitmap = null
        curlUnderBitmap?.recycle()
        curlUnderBitmap = null
        curlBackBitmap?.recycle()
        curlBackBitmap = null
        curlCacheBitmap?.recycle()
        curlCacheBitmap = null
        curlCacheKey = null
        scope.cancel()
        val toDestroy = (slots + spare).distinct()
        slots.clear()
        spare.clear()
        toDestroy.forEach { it.destroy() }
    }

    private companion object {
        const val Z_OFFSCREEN_PAGE = 0f
        const val Z_ACTIVE_UNDER = 1f
        const val Z_ACTIVE_PAGE = 2f
        const val Z_COVER_OVER = 3f
        const val Z_COVER_SHADOW = 4f
        const val Z_CURL_VIEW = 5f
        const val Z_INSTANT_HOLD = 6f
        const val Z_LOADING_CURTAIN = 7f
        const val Z_PULL_CUE = 8f
        const val CONTINUOUS_PAINT_FALLBACK_MS = 180L
    }
}

/** Pure dual-column geometry & eligibility math for Android tablets and foldables (unit-tested on JVM). */
internal object ReaderColumns {
    const val KEY = "reader.twoColumns"
    const val DEFAULT = true

    /**
     * Landscape tablets (including 8–9" compact tablets, excluding landscape phones whose height
     * stays under 460 dp) and unfolded book-style foldables (nearly square inner displays,
     * excluding portrait tablets and 50/50 split screens).
     */
    fun canUseTwoColumns(widthDp: Double, heightDp: Double): Boolean {
        if (heightDp < 460.0) return false
        val landscapeTablet = widthDp >= 720.0 && widthDp > heightDp
        val unfoldedBook = widthDp >= 680.0 && heightDp <= widthDp * 1.2
        return landscapeTablet || unfoldedBook
    }

    fun columnCount(
        widthDp: Double,
        heightDp: Double,
        prefersTwoColumns: Boolean,
        chat: Boolean,
        mode: LayoutMode,
        vertical: Boolean = false,
    ): UByte = if (!vertical && prefersTwoColumns && !chat && mode == LayoutMode.PAGINATED && canUseTwoColumns(widthDp, heightDp)) {
        2u
    } else {
        1u
    }

    /**
     * Side margin matching reader.css (`column-gap = 2 * --yy-margin`, pitch `W / cols`).
     * At the default `bodyWidth = 0.5` (适中), keeps each single column at ~46 chars and each
     * spread column at ~31 chars at most; `1.0` (窄) widens text to the minimum margin, and
     * `0.0` (宽) widens margins / shortens lines.
     */
    fun sideMargin(widthDp: Double, fontSize: Double, columns: UByte, bodyWidth: Double = 0.5): Double {
        val cols = columns.toInt().coerceAtLeast(1)
        val bw = bodyWidth.coerceIn(0.0, 1.0)
        val minMargin = if (cols == 2) {
            val base = when {
                widthDp < 820.0 -> 24.0
                widthDp < 1000.0 -> 32.0
                else -> 40.0
            }
            maxOf(16.0, base + (0.5 - bw) * 24.0)
        } else {
            if (widthDp < 500.0) 36.0 - 24.0 * bw else 56.0 - 32.0 * bw
        }
        if (bw >= 0.99) return minMargin.roundToInt().toDouble()
        val defaultChars = if (cols == 2) 31.0 else 46.0
        val narrowChars = if (cols == 2) 24.0 else 34.0
        val wideChars = if (cols == 2) 46.0 else 62.0
        val chars = if (bw <= 0.5) {
            narrowChars + (bw / 0.5) * (defaultChars - narrowChars)
        } else {
            defaultChars + ((bw - 0.5) / 0.5) * (wideChars - defaultChars)
        }
        val measure = fontSize * chars
        return maxOf(minMargin, (widthDp / cols - measure) / 2.0).roundToInt().toDouble()
    }
}

/** Pure math for scrolled-mode vertical pull-to-cross gestures (unit-tested on JVM). */
internal object ScrolledPullMath {
    fun rubberBand(rawPull: Float, maxPull: Float): Float {
        if (rawPull <= 0f || maxPull <= 0f) return 0f
        return maxPull * (1f - 1f / (rawPull * 0.6f / maxPull + 1f))
    }

    fun isArmed(visualPull: Float, wasArmed: Boolean, threshold: Float, hysteresis: Float): Boolean =
        if (wasArmed) visualPull >= threshold - hysteresis else visualPull >= threshold

    /** Returns +1 when dragging up at bottom (next chapter), -1 when dragging down at top (prev), or 0. */
    fun edgeDirection(dy: Float, canScrollUp: Boolean, canScrollDown: Boolean): Int = when {
        dy < 0f && !canScrollDown -> 1
        dy > 0f && !canScrollUp -> -1
        else -> 0
    }
}

/** Caps consecutive renderer-crash reloads so a broken WebView never loops the opening curtain forever. */
internal object RendererRecoveryPolicy {
    const val MAX_CONSECUTIVE_RETRIES = 2

    fun shouldRetry(attemptsSoFar: Int, maxRetries: Int = MAX_CONSECUTIVE_RETRIES): Boolean =
        attemptsSoFar < maxRetries
}

/** Caps consecutive stalled-load reloads (cache-bypass retry) before surfacing a load error. */
internal object StalledLoadPolicy {
    const val MAX_CONSECUTIVE_RETRIES = 1

    fun shouldRetry(attemptsSoFar: Int, maxRetries: Int = MAX_CONSECUTIVE_RETRIES): Boolean =
        attemptsSoFar < maxRetries
}

/** Pure readiness gate ensuring [ReaderPager.open] never loads into a 0×0 or detached WebView container. */
internal object OpenReadinessPolicy {
    fun canOpenNow(width: Int, height: Int, attached: Boolean): Boolean =
        width > 0 && height > 0 && attached
}

/** Pure landing resolver & exact-endpoint settle spring for paginated horizontal turns (unit-tested on JVM). */
internal object PagerSettleMath {
    sealed interface Landing {
        data object PreviousSection : Landing
        data object NextSection : Landing
        data class Page(val page: Int) : Landing
    }

    /** Critically damped spring normalized with a cubic end-closure term so `sample(0) == start`,
     *  `sample'(0) == initialVelocity`, the path is strictly monotonic without overshoot, and
     *  `sample(totalSec) == target` with zero pixel snap at animation end. */
    class SettleSpring(
        val target: Float,
        val d0: Float,
        val v0: Float,
        val omega: Float,
        val totalSec: Float,
    ) {
        private val c2 = v0 + omega * d0
        private val endResidual = (d0 + c2 * totalSec) * exp(-omega * totalSec)

        fun sample(tSec: Float): Float {
            if (totalSec <= 0f || tSec >= totalSec) return target
            val t = tSec.coerceAtLeast(0f)
            val raw = (d0 + c2 * t) * exp(-omega * t)
            val u = t / totalSec
            return target + raw - (u * u * u) * endResidual
        }
    }

    fun createSpring(
        start: Float,
        target: Float,
        initialVelocity: Float,
        maxVelocity: Float = 25f,
        minSec: Float = 0.14f,
        maxSec: Float = 0.28f,
        minOmega: Float = 22f,
    ): SettleSpring {
        val d0 = start - target
        val v0 = if (d0 < 0f) initialVelocity.coerceIn(0f, maxVelocity) else initialVelocity.coerceIn(-maxVelocity, 0f)
        val omega = maxOf(minOmega, if (v0 * d0 < 0f) -v0 / d0 else minOmega)
        val c2 = v0 + omega * d0
        val minMs = (minSec * 1000f).roundToInt()
        val maxMs = maxOf(minMs, (maxSec * 1000f).roundToInt())
        var totalSec = maxSec
        for (ms in minMs..maxMs step 10) {
            val t = ms / 1000f
            if (abs((d0 + c2 * t) * exp(-omega * t)) < 0.005f) {
                totalSec = t
                break
            }
        }
        return SettleSpring(target = target, d0 = d0, v0 = v0, omega = omega, totalSec = totalSec)
    }

    fun resolveLanding(position: Float, pageCount: Int, hasPrev: Boolean, hasNext: Boolean): Landing {
        val count = maxOf(1, pageCount)
        val rounded = position.roundToInt()
        return when {
            rounded >= count && hasNext -> Landing.NextSection
            rounded < 0 && hasPrev -> Landing.PreviousSection
            else -> Landing.Page(rounded.coerceIn(0, count - 1))
        }
    }
}

/** Pure touch-interception & lock/unlock recovery policy for [ReaderPager] (unit-tested on JVM). */
internal object PagerTouchPolicy {
    data class ReconciledFlags(
        val keepTextSelection: Boolean,
        val keepMarkDrag: Boolean,
    )

    fun shouldYieldHorizontalToWebView(
        hasTextSelection: Boolean,
        isDraggingMark: Boolean,
        actionModeInTouch: Boolean,
        overScrollableTable: Boolean,
    ): Boolean = hasTextSelection || isDraggingMark || actionModeInTouch || overScrollableTable

    fun shouldAllowChildDisallowIntercept(
        mode: LayoutMode,
        disallowIntercept: Boolean,
        shouldYieldHorizontal: Boolean,
    ): Boolean = !disallowIntercept || mode != LayoutMode.PAGINATED || shouldYieldHorizontal

    fun reconcileWebViewFlags(
        hasActiveSelection: Boolean,
        isDraggingMark: Boolean,
    ): ReconciledFlags = ReconciledFlags(
        keepTextSelection = hasActiveSelection,
        keepMarkDrag = isDraggingMark,
    )

    fun resolveCancelPosition(startPosition: Float, currentPage: Int, pageCount: Int): Float {
        val maxPage = maxOf(0, pageCount - 1)
        val raw = if (startPosition.isFinite()) startPosition.roundToInt() else currentPage
        return raw.coerceIn(0, maxPage).toFloat()
    }
}

/** Pure policy for atomic instant page turns and non-sliding instant swipes (unit-tested on JVM). */
internal object InstantTurnPolicy {
    const val TIMEOUT_MS = 320L

    /** True when an instant paginated jump should keep the outgoing page frozen on `coverOverlay`
     *  until Chromium finishes rasterizing the destination viewport tiles (needed on e-ink displays
     *  to avoid half-page tile flash; skipped on regular screens so instant turns stay snappy). */
    fun shouldHoldForRaster(
        mode: LayoutMode,
        instantTurn: Boolean,
        einkMode: Boolean = false,
        width: Int,
        height: Int,
        curtainVisible: Boolean,
        overlayActive: Boolean,
    ): Boolean = einkMode && mode == LayoutMode.PAGINATED && instantTurn && width > 0 && height > 0 && !curtainVisible && !overlayActive

    /** Resolves a non-sliding swipe gesture in instant-turn mode into `+1` (next page), `-1` (prev page), or `0`. */
    fun resolveInstantSwipeStep(
        dx: Float,
        velocityX: Float,
        width: Int,
        minFlingVelocity: Int,
        isVertical: Boolean,
    ): Int {
        if (width <= 0) return 0
        val flingThreshold = minFlingVelocity * 2.5f
        val isFling = abs(velocityX) > flingThreshold
        val isDrag = abs(dx) > width * 0.12f
        if (!isFling && !isDrag) return 0
        val delta = if (isFling) velocityX else dx
        val forward = if (isVertical) delta > 0f else delta < 0f
        return if (forward) 1 else -1
    }
}
