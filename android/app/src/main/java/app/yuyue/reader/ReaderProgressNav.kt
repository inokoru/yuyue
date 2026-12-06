package app.yuyue.reader

import android.view.HapticFeedbackConstants
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.LocalTint
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYPaper
import app.yuyue.design.YYTint
import app.yuyue.design.pressable
import app.yuyue.t
import kotlinx.coroutines.delay
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

// MARK: - Pure Book Progress Navigation Logic (Unit-Testable)

/** A visual chapter segment along the 0–1 whole-book scrubber. */
data class ProgressSegment(
    val id: Int,
    val title: String,
    val startFraction: Double,
    val endFraction: Double,
    val weight: Double,
) {
    /** Fill ratio (0–1) of this segment for a given book fraction. */
    fun fillRatio(at: Double): Double {
        val span = endFraction - startFraction
        if (span <= 0.00001) return if (at >= endFraction) 1.0 else 0.0
        return ((at - startFraction) / span).coerceIn(0.0, 1.0)
    }
}

enum class ProgressJumpUnit {
    Page,
    Percent,
}

sealed interface ProgressJumpError {
    data object InvalidFormat : ProgressJumpError
    data class PageOutOfRange(val maxPages: Int) : ProgressJumpError
    data object PercentOutOfRange : ProgressJumpError
    data class ChapterOutOfRange(val maxChapters: Int) : ProgressJumpError
}

sealed interface ProgressJumpResolution {
    data object Empty : ProgressJumpResolution
    data class Page(val page: Int, val fraction: Double) : ProgressJumpResolution
    data class Percent(val percent: Int, val fraction: Double) : ProgressJumpResolution
    data class Chapter(val index: Int) : ProgressJumpResolution
    data class Invalid(val error: ProgressJumpError) : ProgressJumpResolution
}

enum class ProgressReturnDirection {
    Up,
    Down,
}

/** Pure, deterministic math for book-wide scrubbing, segmented tracks, and page/%/chapter parsing. */
object ReaderProgressNav {
    const val MAX_VISUAL_SEGMENTS = 24
    const val FALLBACK_UNITS_PER_PAGE = 450.0

    data class SectionSpan(
        val index: Int,
        val units: Int,
        val sentences: Int,
        val isCounted: Boolean,
    )

    data class ChapterSpan(
        val id: Int,
        val title: String,
        val startFraction: Double,
        val endFraction: Double,
    )

    private val chapterRegex = Regex(
        """^(?:第\s*(\d{1,5})\s*[章回节卷部篇集话]?|(\d{1,5})\s*[章回节卷部篇集话]|(?:ch|chapter)\.?\s*(\d{1,5}))$""",
        RegexOption.IGNORE_CASE,
    )

    /** Maps a 0–1 whole-book fraction to `(section, sentence)` using the same unit weighting as [ReaderModel.fraction]. */
    fun resolvePosition(rawFraction: Double, sections: List<SectionSpan>): Pair<Int, Int>? {
        val counted = sections.filter { it.isCounted }
        val firstCounted = counted.firstOrNull()
        val lastCounted = counted.lastOrNull()
        if (firstCounted == null || lastCounted == null) {
            return sections.firstOrNull()?.let { it.index to 0 }
        }
        val f = rawFraction.coerceIn(0.0, 1.0)
        val total = counted.sumOf { it.units.toDouble() }
        if (total <= 0.0) {
            val idx = floor(f * counted.size).toInt().coerceIn(0, counted.lastIndex)
            return counted[idx].index to 0
        }
        if (f <= 0.0) return firstCounted.index to 0
        if (f >= 1.0) return lastCounted.index to maxOf(0, lastCounted.sentences - 1)

        val targetUnits = f * total
        var running = 0.0
        for (s in counted) {
            val u = s.units.toDouble()
            if (targetUnits <= running + u || s.index == lastCounted.index) {
                val within = if (u > 0.0) ((targetUnits - running) / u).coerceIn(0.0, 1.0) else 0.0
                val sent = if (s.sentences > 1) floor(within * s.sentences).toInt().coerceIn(0, s.sentences - 1) else 0
                return s.index to sent
            }
            running += u
        }
        return lastCounted.index to maxOf(0, lastCounted.sentences - 1)
    }

    /** Builds visual segments for the segmented book track.
     *  Keeps individual chapters when `<= 24`; coalesces long books into balanced buckets so gaps never crowd out segments. */
    fun buildSegments(chapters: List<ChapterSpan>): List<ProgressSegment> {
        if (chapters.isEmpty()) {
            return listOf(ProgressSegment(0, "", 0.0, 1.0, 1.0))
        }
        if (chapters.size <= MAX_VISUAL_SEGMENTS) {
            return chapters.mapIndexed { idx, c ->
                val start = c.startFraction.coerceIn(0.0, 1.0)
                val end = c.endFraction.coerceIn(start, 1.0)
                val w = maxOf(0.015, end - start)
                ProgressSegment(idx, c.title, start, end, w)
            }
        }
        val total = chapters.size
        return List(MAX_VISUAL_SEGMENTS) { bucket ->
            val lo = (bucket * total) / MAX_VISUAL_SEGMENTS
            val hi = maxOf(lo + 1, ((bucket + 1) * total) / MAX_VISUAL_SEGMENTS)
            val start = chapters[lo].startFraction.coerceIn(0.0, 1.0)
            val end = chapters[minOf(total - 1, hi - 1)].endFraction.coerceIn(start, 1.0)
            val w = maxOf(0.015, end - start)
            ProgressSegment(bucket, chapters[lo].title, start, end, w)
        }
    }

    /** Normalizes full-width ASCII digits and percent symbols typed with CJK IMEs. */
    fun normalizeQuery(raw: String): String {
        val sb = StringBuilder(raw.length)
        for (ch in raw) {
            when (ch.code) {
                in 0xFF10..0xFF19 -> sb.append((ch.code - 0xFF10 + 0x30).toChar())
                0xFF05 -> sb.append('%')
                0xFF0E, 0x3002 -> sb.append('.')
                else -> sb.append(ch)
            }
        }
        return sb.toString().trim()
    }

    /** Parses user jump input (`180`, `45%`, `第8章`, `ch 8`) into a typed resolution. */
    fun parseJump(
        raw: String,
        unit: ProgressJumpUnit,
        totalPages: Int,
        chapterCount: Int,
    ): ProgressJumpResolution {
        val s = normalizeQuery(raw)
        if (s.isEmpty()) return ProgressJumpResolution.Empty

        val chapterMatch = chapterRegex.matchEntire(s)
        if (chapterMatch != null) {
            val digits = chapterMatch.groupValues[1].ifEmpty {
                chapterMatch.groupValues[2].ifEmpty { chapterMatch.groupValues[3] }
            }
            val num = digits.toIntOrNull()
            if (num != null) {
                if (chapterCount <= 0 || num < 1 || num > chapterCount) {
                    return ProgressJumpResolution.Invalid(ProgressJumpError.ChapterOutOfRange(maxOf(0, chapterCount)))
                }
                return ProgressJumpResolution.Chapter(num - 1)
            }
        }

        val explicitPercent = s.contains('%')
        if (explicitPercent || unit == ProgressJumpUnit.Percent) {
            val cleaned = s.replace("%", "").trim()
            val value = cleaned.toDoubleOrNull()
            if (value != null && value.isFinite()) {
                if (value < 0.0 || value > 100.0) {
                    return ProgressJumpResolution.Invalid(ProgressJumpError.PercentOutOfRange)
                }
                val clamped = (value / 100.0).coerceIn(0.0, 1.0)
                return ProgressJumpResolution.Percent(value.roundToInt(), clamped)
            }
            return ProgressJumpResolution.Invalid(ProgressJumpError.InvalidFormat)
        }

        if (s.all { it in '0'..'9' }) {
            val page = s.toIntOrNull()
            if (page != null) {
                val maxP = maxOf(1, totalPages)
                if (page < 1 || page > maxP) {
                    return ProgressJumpResolution.Invalid(ProgressJumpError.PageOutOfRange(maxP))
                }
                val frac = if (maxP <= 1) 0.0 else ((page - 1).toDouble() / (maxP - 1).toDouble()).coerceIn(0.0, 1.0)
                return ProgressJumpResolution.Page(page, frac)
            }
        }

        return ProgressJumpResolution.Invalid(ProgressJumpError.InvalidFormat)
    }

    /** Estimated total book pages given unit total and current units-per-page estimate. */
    fun totalEstimatedPages(totalUnits: Double, unitsPerPage: Double?): Int {
        if (totalUnits <= 0.0) return 1
        val perPage = if (unitsPerPage != null && unitsPerPage > 0.0) unitsPerPage else FALLBACK_UNITS_PER_PAGE
        return maxOf(1, ceil(totalUnits / perPage).toInt())
    }

    /** Estimated page number (1-based) at a given 0–1 fraction. */
    fun estimatedPage(at: Double, totalPages: Int): Int {
        val maxP = maxOf(1, totalPages)
        val f = at.coerceIn(0.0, 1.0)
        return ((f * (maxP - 1)).roundToInt() + 1).coerceIn(1, maxP)
    }

    /** Direction from current reading position back to saved origin. */
    fun returnDirection(originFraction: Double, currentFraction: Double): ProgressReturnDirection =
        if (originFraction <= currentFraction) ProgressReturnDirection.Up else ProgressReturnDirection.Down

    /** Subtle edge rubber-band formula (Apple Fluid Interfaces). */
    fun rubberband(overshoot: Float, dimension: Float, constant: Float = 0.45f): Float {
        if (dimension <= 0f) return 0f
        return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
    }
}

// MARK: - ReaderModel Progress Navigation Extensions

val ReaderModel.totalEstimatedPages: Int
    get() {
        val d = detail ?: return 1
        val totalUnits = d.sections.sumOf { s ->
            if (s.linear && s.kind == uniffi.yuyue_core.SectionKind.TEXT) s.units.toDouble() else 0.0
        }
        val curUnits = d.sections.getOrNull(section)?.units?.toDouble()?.takeIf { it > 0.0 }
        val perPage = curUnits?.let { it / maxOf(1, pageCount).toDouble() }
        return ReaderProgressNav.totalEstimatedPages(totalUnits, perPage)
    }

val ReaderModel.navigableChapters: List<TocChapter>
    get() {
        val all = tocChapters
        val main = all.filterNot { it.isBoilerplate }
        return main.ifEmpty { all }
    }

val ReaderModel.progressSegments: List<ProgressSegment>
    get() {
        val chapters = navigableChapters
        val spans = chapters.mapIndexed { idx, c ->
            val start = fraction(c.item.section.toInt(), c.item.sentence?.toInt() ?: 0)
            val end = if (idx + 1 < chapters.size) {
                val next = chapters[idx + 1]
                maxOf(start, fraction(next.item.section.toInt(), next.item.sentence?.toInt() ?: 0))
            } else {
                1.0
            }
            ReaderProgressNav.ChapterSpan(c.id, c.title, start, end)
        }
        return ReaderProgressNav.buildSegments(spans)
    }

fun ReaderModel.chapterAtFraction(rawFraction: Double): TocChapter? {
    val chapters = navigableChapters
    if (chapters.isEmpty()) return null
    val f = rawFraction.coerceIn(0.0, 1.0)
    var best = chapters[0]
    for (c in chapters) {
        val start = fraction(c.item.section.toInt(), c.item.sentence?.toInt() ?: 0)
        if (start <= f + 0.0005) {
            best = c
        } else {
            break
        }
    }
    return best
}

val ReaderModel.returnOriginFraction: Double?
    get() {
        val back = returnTo?.first ?: return null
        return fraction(back.section.toInt(), back.sentence.toInt())
    }

val ReaderModel.returnDirection: ProgressReturnDirection
    get() {
        val origin = returnOriginFraction ?: return ProgressReturnDirection.Up
        return ReaderProgressNav.returnDirection(origin, bookFraction)
    }

fun ReaderModel.stepNavigableChapter(forward: Boolean) {
    val chapters = navigableChapters
    if (chapters.isEmpty()) return
    val curID = currentChapter(chapters)
    val curIdx = curID?.let { id -> chapters.indexOfFirst { it.id == id } }?.takeIf { it >= 0 } ?: 0
    if (!forward && within(chapters[curIdx]) > 0.08) {
        go(chapters[curIdx].item)
        return
    }
    val targetIdx = (curIdx + if (forward) 1 else -1).coerceIn(0, chapters.lastIndex)
    if (targetIdx == curIdx) return
    go(chapters[targetIdx].item)
}

fun ReaderModel.applyJump(resolution: ProgressJumpResolution) {
    when (resolution) {
        is ProgressJumpResolution.Page -> seekToFraction(resolution.fraction)
        is ProgressJumpResolution.Percent -> seekToFraction(resolution.fraction)
        is ProgressJumpResolution.Chapter -> {
            val chapters = navigableChapters
            chapters.getOrNull(resolution.index)?.let { go(it.item) }
        }
        ProgressJumpResolution.Empty, is ProgressJumpResolution.Invalid -> Unit
    }
}

private fun paperAccent(paper: YYPaper, tint: YYTint): Color =
    if (EInk.on || paper.id == "eink" || paper.id == "eink-mode") paper.ink
    else if (paper.isDark) tint.paperAccentDark else tint.paperAccentLight

private fun Modifier.progressGlass(paper: YYPaper, radius: Dp): Modifier {
    val shape = RoundedCornerShape(radius)
    if (EInk.on) {
        return this.clip(shape).background(paper.bg).border(1.dp, paper.ink, shape)
    }
    return this
        .shadow(
            elevation = if (paper.isDark) 10.dp else 14.dp,
            shape = shape,
            ambientColor = Color.Black.copy(alpha = if (paper.isDark) 0.35f else 0.10f),
            spotColor = Color.Black.copy(alpha = if (paper.isDark) 0.45f else 0.15f),
        )
        .clip(shape)
        .background(paper.glass.copy(alpha = 0.95f))
        .border(0.5.dp, if (paper.isDark) Color.White.copy(alpha = 0.12f) else paper.line, shape)
}

// MARK: - Segmented Book Progress Scrubber (TOC Header & Jump Card)

/** Clean micro-gapped chapter-segmented progress bar with 1:1 drag scrubbing, active-segment swell,
 *  origin hollow anchor ring, and optional compact floating preview pill above the bar. */
@Composable
fun SegmentedBookProgressBar(
    segments: List<ProgressSegment>,
    fraction: Double,
    originFraction: Double?,
    accent: Color,
    trackColor: Color,
    surfaceColor: Color,
    previewText: (Double) -> Pair<String, String>,
    modifier: Modifier = Modifier,
    showPreviewPill: Boolean = true,
    onScrubbingChanged: ((Double?) -> Unit)? = null,
    onCommit: (Double) -> Unit,
) {
    val view = LocalView.current
    val density = LocalDensity.current
    val reduce = YYMotion.isReduceMotion() || EInk.on
    var draggingFraction by remember { mutableStateOf<Double?>(null) }
    var overshootPx by remember { mutableFloatStateOf(0f) }

    val latestSegments by rememberUpdatedState(segments)
    val latestOnScrubbingChanged by rememberUpdatedState(onScrubbingChanged)
    val latestOnCommit by rememberUpdatedState(onCommit)

    val activeFraction = draggingFraction ?: fraction.coerceIn(0.0, 1.0)
    val isDragging = draggingFraction != nilDouble()

    fun segmentIndexAt(f: Double, segs: List<ProgressSegment>): Int? {
        val i = segs.indexOfFirst { f >= it.startFraction && f <= it.endFraction }
        return if (i >= 0) i else segs.lastIndex.takeIf { it >= 0 }
    }

    val highlightedIdx = draggingFraction?.let { segmentIndexAt(it, segments) }
    val totalWeight = maxOf(0.001, segments.sumOf { it.weight })
    val animatedOvershoot by animateFloatAsState(
        targetValue = if (reduce) 0f else overshootPx,
        animationSpec = if (isDragging) snap() else spring(dampingRatio = 0.8f, stiffness = 420f),
        label = "segOvershoot",
    )

    val labelText = t("全书阅读进度")

    BoxWithConstraints(
        modifier = modifier
            .fillMaxWidth()
            .height(26.dp)
            .semantics {
                contentDescription = labelText
                progressBarRangeInfo = ProgressBarRangeInfo(activeFraction.toFloat(), 0f..1f)
                setProgress { target ->
                    latestOnCommit(target.toDouble().coerceIn(0.0, 1.0))
                    true
                }
            }
            .pointerInput(Unit) {
                val rbDim = with(density) { 110.dp.toPx() }
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    down.consume()
                    val width = maxOf(1f, size.width.toFloat())
                    var lastSeg: Int? = null

                    fun update(x: Float) {
                        overshootPx = when {
                            x < 0f -> -ReaderProgressNav.rubberband(-x, rbDim) * 0.22f
                            x > width -> ReaderProgressNav.rubberband(x - width, rbDim) * 0.22f
                            else -> 0f
                        }
                        val f = (x / width).toDouble().coerceIn(0.0, 1.0)
                        val idx = segmentIndexAt(f, latestSegments)
                        if (idx != null && lastSeg != null && idx != lastSeg) {
                            view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        }
                        lastSeg = idx
                        draggingFraction = f
                        latestOnScrubbingChanged?.invoke(f)
                    }

                    update(down.position.x)
                    var lastX = down.position.x
                    val completed = drag(down.id) { change ->
                        change.consume()
                        lastX = change.position.x
                        update(lastX)
                    }
                    val finalFraction = (lastX / width).toDouble().coerceIn(0.0, 1.0)
                    overshootPx = 0f
                    draggingFraction = null
                    latestOnScrubbingChanged?.invoke(null)
                    if (completed) {
                        latestOnCommit(finalFraction)
                    }
                }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        val barWidthPx = with(density) { maxWidth.toPx() }
        val gapDp = if (segments.size > 1) 2.5.dp else 0.dp

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .offset { IntOffset(animatedOvershoot.roundToInt(), 0) },
            horizontalArrangement = Arrangement.spacedBy(gapDp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            segments.forEachIndexed { idx, seg ->
                val isHot = highlightedIdx == idx
                val targetHeight = when {
                    isHot -> 9.dp
                    isDragging -> 5.5.dp
                    else -> 4.dp
                }
                val barHeight by animateDpAsState(
                    targetValue = targetHeight,
                    animationSpec = if (reduce) snap() else spring(dampingRatio = 0.78f, stiffness = 460f),
                    label = "segH$idx",
                )
                val fill = seg.fillRatio(activeFraction).toFloat()
                val segWeight = (seg.weight / totalWeight).toFloat().coerceAtLeast(0.008f)

                Box(
                    modifier = Modifier
                        .weight(segWeight)
                        .height(barHeight)
                        .clip(CircleShape)
                        .background(if (isHot) accent.copy(alpha = 0.24f) else trackColor),
                ) {
                    if (fill > 0f) {
                        Box(
                            modifier = Modifier
                                .fillMaxHeight()
                                .fillMaxWidth(fill)
                                .clip(CircleShape)
                                .background(accent),
                        )
                    }
                }
            }
        }

        if (originFraction != null && abs(originFraction - activeFraction) > 0.015) {
            val dotPx = with(density) { 8.dp.toPx() }
            val centerX = (barWidthPx * originFraction.toFloat()).coerceIn(dotPx / 2f, maxOf(dotPx / 2f, barWidthPx - dotPx / 2f))
            Box(
                modifier = Modifier
                    .offset { IntOffset((centerX - dotPx / 2f).roundToInt(), 0) }
                    .size(8.dp)
                    .background(surfaceColor, CircleShape)
                    .border(2.dp, accent, CircleShape),
            )
        }

        if (showPreviewPill) {
            val d = draggingFraction
            AnimatedVisibility(
                visible = d != null,
                enter = fadeIn(tween(120)) + scaleIn(tween(140), initialScale = 0.92f),
                exit = fadeOut(tween(110)) + scaleOut(tween(110), targetScale = 0.92f),
                modifier = Modifier.align(Alignment.TopStart),
            ) {
                val activeD = d ?: activeFraction
                val (chapter, stat) = previewText(activeD)
                val pillWidthPx = with(density) { 180.dp.toPx() }
                val xPx = (barWidthPx * activeD.toFloat() - pillWidthPx / 2f)
                    .coerceIn(0f, maxOf(0f, barWidthPx - pillWidthPx))
                val yPx = with(density) { (-32).dp.toPx() }
                Row(
                    modifier = Modifier
                        .offset { IntOffset(xPx.roundToInt(), yPx.roundToInt()) }
                        .widthIn(max = 220.dp)
                        .shadow(if (EInk.on) 0.dp else 8.dp, CircleShape)
                        .clip(CircleShape)
                        .background(YY.c.card)
                        .border(0.5.dp, YY.c.line, CircleShape)
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(
                        chapter,
                        style = YY.font(11f, FontWeight.SemiBold),
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    Box(Modifier.size(3.dp).background(YY.c.t3.copy(alpha = 0.6f), CircleShape))
                    Text(
                        stat,
                        style = YY.font(10.5f, FontWeight.SemiBold, tnum = true),
                        color = accent,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

private fun nilDouble(): Double? = null

// MARK: - Minimal 3-Row Progress Jump Card

/** Ultra-clean 3-row progress jump card anchored below the top bar:
 *  1) Chapter title + live estimated page & percentage (switches to live parse preview when typing)
 *  2) Segmented chapter progress bar
 *  3) `‹ 上一章` | `跳至 X 页 · Y%` (morphs in-place into borderless pill input with 页/% toggle) | `下一章 ›` */
@Composable
fun ProgressJumpCard(
    model: ReaderModel,
    paper: YYPaper,
    initialEditing: Boolean = false,
    modifier: Modifier = Modifier,
    onDismiss: () -> Unit,
) {
    val tint = LocalTint.current
    val accent = paperAccent(paper, tint)
    val reduce = YYMotion.isReduceMotion() || EInk.on

    var scrubbingFraction by remember { mutableStateOf<Double?>(null) }
    var editing by remember(initialEditing) { mutableStateOf(initialEditing) }
    var inputText by remember { mutableStateOf("") }
    var unit by remember { mutableStateOf(ProgressJumpUnit.Page) }
    val focusRequester = remember { FocusRequester() }

    val chapters = remember(model.detail) { model.navigableChapters }
    val segments = remember(model.detail) { model.progressSegments }
    val totalPages = model.totalEstimatedPages
    val displayFraction = scrubbingFraction ?: model.bookFraction
    val displayPage = if (scrubbingFraction == null && model.bookPage != null) {
        model.bookPage!!.coerceIn(1, totalPages)
    } else {
        ReaderProgressNav.estimatedPage(displayFraction, totalPages)
    }
    val displayPercent = (displayFraction * 100.0).roundToInt()

    val displayChapterTitle = scrubbingFraction?.let { model.chapterAtFraction(it)?.title }
        ?: model.chapterTitle
        ?: model.detail?.summary?.title
        ?: ""

    val parsed = remember(inputText, unit, totalPages, chapters.size) {
        ReaderProgressNav.parseJump(inputText, unit, totalPages, chapters.size)
    }
    val canSubmit = parsed is ProgressJumpResolution.Page ||
        parsed is ProgressJumpResolution.Percent ||
        parsed is ProgressJumpResolution.Chapter

    val headerTitle = if (!editing) {
        displayChapterTitle
    } else {
        when (parsed) {
            is ProgressJumpResolution.Page -> model.chapterAtFraction(parsed.fraction)?.title ?: displayChapterTitle
            is ProgressJumpResolution.Percent -> model.chapterAtFraction(parsed.fraction)?.title ?: displayChapterTitle
            is ProgressJumpResolution.Chapter -> chapters.getOrNull(parsed.index)?.title ?: displayChapterTitle
            else -> displayChapterTitle
        }
    }

    val headerStat = if (!editing) {
        t("第 %lld / %lld 页 · %lld%%", displayPage, totalPages, displayPercent)
    } else {
        when (parsed) {
            is ProgressJumpResolution.Page -> t("→ 第 %lld 页 · %lld%%", parsed.page, (parsed.fraction * 100.0).roundToInt())
            is ProgressJumpResolution.Percent -> {
                val p = ReaderProgressNav.estimatedPage(parsed.fraction, totalPages)
                t("→ %lld%% · 约 %lld 页", parsed.percent, p)
            }
            is ProgressJumpResolution.Chapter -> {
                val ch = chapters.getOrNull(parsed.index)
                val f = ch?.let { model.fraction(it.item.section.toInt(), it.item.sentence?.toInt() ?: 0) } ?: 0.0
                val p = ReaderProgressNav.estimatedPage(f, totalPages)
                t("→ 第 %lld 页 · %lld%%", p, (f * 100.0).roundToInt())
            }
            ProgressJumpResolution.Empty -> t("第 %lld / %lld 页 · %lld%%", displayPage, totalPages, displayPercent)
            is ProgressJumpResolution.Invalid -> when (val err = parsed.error) {
                is ProgressJumpError.PageOutOfRange -> t("估算共 %lld 页", err.maxPages)
                ProgressJumpError.PercentOutOfRange -> t("请输入 0–100%")
                is ProgressJumpError.ChapterOutOfRange -> t("共 %lld 章", err.maxChapters)
                ProgressJumpError.InvalidFormat -> t("输入页码或 %")
            }
        }
    }

    fun submitJump() {
        if (!canSubmit) return
        val res = parsed
        editing = false
        inputText = ""
        model.applyJump(res)
        onDismiss()
    }

    fun cancelEdit() {
        inputText = ""
        editing = false
    }

    LaunchedEffect(editing) {
        if (editing) {
            delay(40)
            runCatching { focusRequester.requestFocus() }
        }
    }

    Column(
        modifier = modifier
            .progressGlass(paper, 20.dp)
            .padding(start = 15.dp, end = 15.dp, top = 14.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // Row 1: Chapter title + live page/percent readout (or parse preview)
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                headerTitle,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = paper.ink,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                headerStat,
                fontSize = 11.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = accent,
                style = YY.tnum,
                maxLines = 1,
            )
        }

        // Row 2: Segmented chapter progress bar
        SegmentedBookProgressBar(
            segments = segments,
            fraction = model.bookFraction,
            originFraction = model.returnOriginFraction,
            accent = accent,
            trackColor = paper.ink.copy(alpha = if (paper.isDark) 0.14f else 0.11f),
            surfaceColor = paper.bg,
            previewText = { f ->
                val title = model.chapterAtFraction(f)?.title ?: ""
                val p = ReaderProgressNav.estimatedPage(f, totalPages)
                title to "${(f * 100.0).roundToInt()}% · $p"
            },
            showPreviewPill = false,
            onScrubbingChanged = { f ->
                if (f != null && editing) editing = false
                scrubbingFraction = f
            },
            onCommit = { f ->
                scrubbingFraction = null
                model.seekToFraction(f)
            },
        )

        // Row 3: Serene action bar morphing in-place between Nav and Inline Jump Input
        AnimatedContent(
            targetState = editing,
            transitionSpec = {
                if (reduce) {
                    fadeIn(snap()) togetherWith fadeOut(snap())
                } else {
                    (fadeIn(tween(150)) + scaleIn(tween(150), initialScale = 0.97f)) togetherWith
                        (fadeOut(tween(120)) + scaleOut(tween(120), targetScale = 0.97f))
                }
            },
            label = "jumpActionRow",
            modifier = Modifier.fillMaxWidth().height(36.dp),
        ) { isEditing ->
            if (!isEditing) {
                Row(
                    modifier = Modifier.fillMaxSize(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .height(34.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .pressable(label = t("上一章"), scale = 0.95f) {
                                model.stepNavigableChapter(forward = false)
                            }
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Icon(Icons.chevronLeft, null, tint = paper.ink2, modifier = Modifier.size(13.dp))
                        Text(t("上一章"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = paper.ink2)
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .height(34.dp)
                            .clip(CircleShape)
                            .background(paper.ink.copy(alpha = if (paper.isDark) 0.08f else 0.05f))
                            .border(0.5.dp, paper.ink.copy(alpha = if (paper.isDark) 0.10f else 0.07f), CircleShape)
                            .pressable(label = t("跳至"), scale = 0.97f) {
                                inputText = ""
                                editing = true
                            },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center,
                    ) {
                        Text(t("跳至"), fontSize = 11.sp, color = paper.ink2)
                        Spacer(Modifier.width(5.dp))
                        Text(
                            t("%lld 页 · %lld%%", displayPage, displayPercent),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = accent,
                            style = YY.tnum,
                            maxLines = 1,
                        )
                    }

                    Row(
                        modifier = Modifier
                            .height(34.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .pressable(label = t("下一章"), scale = 0.95f) {
                                model.stepNavigableChapter(forward = true)
                            }
                            .padding(horizontal = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        Text(t("下一章"), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = paper.ink2)
                        Icon(Icons.chevronRight, null, tint = paper.ink2, modifier = Modifier.size(13.dp))
                    }
                }
            } else {
                Row(
                    modifier = Modifier
                        .fillMaxSize()
                        .clip(CircleShape)
                        .background(paper.ink.copy(alpha = if (paper.isDark) 0.08f else 0.05f))
                        .border(1.dp, accent.copy(alpha = 0.45f), CircleShape)
                        .padding(start = 12.dp, end = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    val placeholder = if (unit == ProgressJumpUnit.Page) {
                        t("输入 1–%lld 页", totalPages)
                    } else {
                        t("输入 0–100%")
                    }
                    Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                        if (inputText.isEmpty()) {
                            Text(
                                placeholder,
                                fontSize = 12.5.sp,
                                color = paper.ink2.copy(alpha = 0.7f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        BasicTextField(
                            value = inputText,
                            onValueChange = { inputText = it },
                            singleLine = true,
                            textStyle = TextStyle(
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                color = paper.ink,
                                fontFeatureSettings = "tnum",
                            ),
                            cursorBrush = SolidColor(accent),
                            keyboardOptions = KeyboardOptions(
                                keyboardType = KeyboardType.Number,
                                imeAction = ImeAction.Go,
                            ),
                            keyboardActions = KeyboardActions(onGo = { submitJump() }, onDone = { submitJump() }),
                            modifier = Modifier.fillMaxWidth().focusRequester(focusRequester),
                        )
                    }

                    Row(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(paper.ink.copy(alpha = if (paper.isDark) 0.09f else 0.06f))
                            .padding(2.dp),
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        UnitChip(t("页"), unit == ProgressJumpUnit.Page, paper) { unit = ProgressJumpUnit.Page }
                        UnitChip("%", unit == ProgressJumpUnit.Percent, paper) { unit = ProgressJumpUnit.Percent }
                    }

                    Box(
                        modifier = Modifier
                            .size(26.dp)
                            .clip(CircleShape)
                            .background(accent.copy(alpha = if (canSubmit) 1f else 0.30f))
                            .clickable(enabled = canSubmit, onClickLabel = t("前往")) { submitJump() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.arrowRight, t("前往"), tint = paper.onMain, modifier = Modifier.size(13.dp))
                    }

                    Box(
                        modifier = Modifier
                            .size(26.dp)
                            .clip(CircleShape)
                            .clickable(onClickLabel = t("取消")) { cancelEdit() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.close, t("取消"), tint = paper.ink2, modifier = Modifier.size(12.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun UnitChip(label: String, selected: Boolean, paper: YYPaper, onClick: () -> Unit) {
    Box(
        modifier = Modifier
            .height(22.dp)
            .clip(CircleShape)
            .background(if (selected) paper.glass else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            fontSize = 11.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            color = if (selected) paper.ink else paper.ink2,
        )
    }
}

// MARK: - Scrolled-Mode Right-Edge Pure Native Interactive Scrollbar (Option 3)

/** Pure native iOS/Telegram interactive right-edge hairline scrubber shown ONLY in scrolled reading mode.
 *  Idle: hidden; Scrolling: 3dp subtle bar; Dragging: 8dp warm accent bar +
 *  floating frosted chapter/page capsule beside the bar. Zero protruding handles or wires. */
@Composable
fun ScrolledEdgeScrubber(
    model: ReaderModel,
    paper: YYPaper,
    topInset: Dp,
    bottomInset: Dp,
    modifier: Modifier = Modifier,
) {
    val tint = LocalTint.current
    val accent = paperAccent(paper, tint)
    val view = LocalView.current
    val density = LocalDensity.current
    val reduce = YYMotion.isReduceMotion() || EInk.on

    var awake by remember { mutableStateOf(false) }
    var wakeToken by remember { mutableStateOf(0) }
    var draggingFraction by remember { mutableStateOf<Double?>(null) }

    val latestModel by rememberUpdatedState(model)
    val isDragging = draggingFraction != null
    val visibleFraction = draggingFraction ?: model.bookFraction

    // Wake transiently whenever reading progress advances via scrolling
    val currentFraction = model.bookFraction
    var lastObservedFraction by remember { mutableStateOf(currentFraction) }
    LaunchedEffect(currentFraction) {
        if (!isDragging && abs(currentFraction - lastObservedFraction) > 0.0002) {
            awake = true
            wakeToken++
        }
        lastObservedFraction = currentFraction
    }
    LaunchedEffect(wakeToken, isDragging) {
        if (awake && !isDragging) {
            delay(1800L)
            if (!isDragging) awake = false
        }
    }

    val showBar = isDragging || awake
    val barWidth by animateDpAsState(
        targetValue = if (isDragging) 8.dp else 3.dp,
        animationSpec = if (reduce) snap() else spring(dampingRatio = 0.78f, stiffness = 420f),
        label = "edgeBarWidth",
    )
    val barHeight by animateDpAsState(
        targetValue = if (isDragging) 56.dp else 42.dp,
        animationSpec = if (reduce) snap() else spring(dampingRatio = 0.78f, stiffness = 420f),
        label = "edgeBarHeight",
    )
    val barAlpha by animateFloatAsState(
        targetValue = if (showBar) 1f else 0f,
        animationSpec = tween(durationMillis = if (reduce) 0 else 220),
        label = "edgeBarAlpha",
    )
    val barColor = if (isDragging) accent else paper.ink.copy(alpha = if (paper.isDark) 0.28f else 0.24f)

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val fullHeightPx = with(density) { maxHeight.toPx() }
        val railTopPx = with(density) { (topInset + 24.dp).toPx() }
        val railBottomPx = maxOf(railTopPx + 120f, fullHeightPx - with(density) { (bottomInset + 24.dp).toPx() })
        val railHeightPx = maxOf(120f, railBottomPx - railTopPx)
        val thumbCenterYPx = railTopPx + visibleFraction.coerceIn(0.0, 1.0).toFloat() * railHeightPx
        val hitHeightPx = with(density) { 64.dp.toPx() }
        val hitWidthDp = 34.dp

        val targetBubbleY = (thumbCenterYPx - with(density) { 24.dp.toPx() })
            .coerceIn(railTopPx, maxOf(railTopPx, railBottomPx - with(density) { 48.dp.toPx() }))
        val animatedBubbleY by animateFloatAsState(
            targetValue = targetBubbleY,
            animationSpec = if (reduce) snap() else spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 420f),
            label = "edgeBubbleY",
        )

        // Floating chapter/page pill (visible ONLY while actively dragging)
        AnimatedVisibility(
            visible = isDragging,
            enter = fadeIn(tween(120)) + scaleIn(tween(150), initialScale = 0.94f, transformOrigin = TransformOrigin(1f, 0.5f)),
            exit = fadeOut(tween(110)) + scaleOut(tween(110), targetScale = 0.94f, transformOrigin = TransformOrigin(1f, 0.5f)),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(end = 20.dp)
                .offset { IntOffset(0, animatedBubbleY.roundToInt()) },
        ) {
            val d = draggingFraction ?: visibleFraction
            val chTitle = model.chapterAtFraction(d)?.title ?: model.detail?.summary?.title ?: ""
            val totalP = model.totalEstimatedPages
            val pageNum = ReaderProgressNav.estimatedPage(d, totalP)
            val pct = (d * 100.0).roundToInt()

            Column(
                modifier = Modifier
                    .widthIn(max = 210.dp)
                    .progressGlass(paper, 14.dp)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                Text(
                    chTitle,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = paper.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    t("约第 %lld 页 · %lld%%", pageNum, pct),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = accent,
                    style = YY.tnum,
                    maxLines = 1,
                )
            }
        }

        // Pure 3dp -> 8dp hairline capsule (visual moves smoothly at 120fps)
        Box(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .offset { IntOffset(0, (thumbCenterYPx - hitHeightPx / 2f).roundToInt()) }
                .width(hitWidthDp)
                .height(64.dp),
            contentAlignment = Alignment.CenterEnd,
        ) {
            Box(
                modifier = Modifier
                    .padding(end = 4.dp)
                    .width(barWidth)
                    .height(barHeight)
                    .alpha(barAlpha)
                    .clip(CircleShape)
                    .background(barColor),
            )
        }

        // Invisible 34×64 touch target: stays anchored at gesture-start Y during drag so
        // pointer coordinates never experience moving-target feedback loops.
        val latestThumbCenterY by rememberUpdatedState(thumbCenterYPx)
        val latestRailTop by rememberUpdatedState(railTopPx)
        val latestRailHeight by rememberUpdatedState(railHeightPx)
        var dragAnchorTopPx by remember { mutableStateOf<Float?>(null) }
        val hitBoxTopPx = dragAnchorTopPx ?: (thumbCenterYPx - hitHeightPx / 2f)

        Box(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .offset { IntOffset(0, hitBoxTopPx.roundToInt()) }
                .width(hitWidthDp)
                .height(64.dp)
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        down.consume()
                        val startThumbY = latestThumbCenterY
                        val anchorTop = startThumbY - hitHeightPx / 2f
                        dragAnchorTopPx = anchorTop
                        val grabOffsetY = (anchorTop + down.position.y) - startThumbY
                        var lastChapterId = latestModel.chapterAtFraction(latestModel.bookFraction)?.id
                        var finalFraction = latestModel.bookFraction
                        draggingFraction = finalFraction

                        val completed = drag(down.id) { change ->
                            change.consume()
                            val pointerYInParent = anchorTop + change.position.y
                            val newThumbY = (pointerYInParent - grabOffsetY).coerceIn(latestRailTop, latestRailTop + latestRailHeight)
                            val f = ((newThumbY - latestRailTop) / latestRailHeight).toDouble().coerceIn(0.0, 1.0)
                            val chId = latestModel.chapterAtFraction(f)?.id
                            if (chId != null && lastChapterId != null && chId != lastChapterId) {
                                view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                            }
                            if (chId != null) lastChapterId = chId
                            finalFraction = f
                            draggingFraction = f
                        }
                        dragAnchorTopPx = null
                        draggingFraction = null
                        awake = true
                        wakeToken++
                        if (completed) {
                            latestModel.seekToFraction(finalFraction)
                        }
                    }
                },
        )
    }
}
