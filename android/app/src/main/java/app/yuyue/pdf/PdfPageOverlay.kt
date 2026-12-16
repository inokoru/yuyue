package app.yuyue.pdf

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import app.yuyue.design.YY
import app.yuyue.notes.markWaveInk
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Active text selection on a single PDF page. */
data class PdfSelection(
    val page: Int,
    val startChar: Int,
    val endChar: Int,
    val text: String,
)

/**
 * Interactive overlay rendered over a PDF page bitmap:
 * - Draws saved marks (all 6 Yuyue styles), active search hit, spoken sentence, and live selection
 * - Supports long-press to start text selection, tap on highlight to edit, tap elsewhere to toggle chrome
 * - Renders draggable start/end handles when text is selected on this page
 */
@Composable
fun PdfPageOverlay(
    pageIndex: Int,
    layout: PdfPageLayout?,
    crop: PdfCropRect,
    marks: List<Mark>,
    activeSearchHit: PdfSearchHit?,
    selection: PdfSelection?,
    editingMarkId: String?,
    night: Boolean,
    onToggleChrome: () -> Unit,
    onBlankTap: ((Offset) -> Unit)? = null,
    onTapMark: (Mark) -> Unit,
    onLongPressSelect: (normX: Float, normY: Float) -> Unit,
    onUpdateSelection: (startChar: Int, endChar: Int) -> Unit,
    onDraggingHandleChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
) {
    val accent = YY.tint.accent
    val mkY = YY.c.mkY
    val mkB = YY.c.mkB
    val mkP = YY.c.mkP
    val waveColor = markWaveInk
    val lineInk = if (night) Color(0xFFC2966D) else Color(0xFF8E6842)
    val haptics = LocalHapticFeedback.current
    val density = LocalDensity.current

    val latestLayout by rememberUpdatedState(layout)
    val latestCrop by rememberUpdatedState(crop)
    val latestMarks by rememberUpdatedState(marks)
    val latestSelection by rememberUpdatedState(selection)
    val latestEditingId by rememberUpdatedState(editingMarkId)
    val latestOnToggleChrome by rememberUpdatedState(onToggleChrome)
    val latestOnBlankTap by rememberUpdatedState(onBlankTap)
    val latestOnTapMark by rememberUpdatedState(onTapMark)
    val latestOnLongPressSelect by rememberUpdatedState(onLongPressSelect)

    val pageSelection = selection?.takeIf { it.page == pageIndex && it.endChar > it.startChar }
    val pageSearchHit = activeSearchHit?.takeIf { it.page == pageIndex && it.matchLen > 0 }

    val selectionRects = remember(layout, pageSelection, crop) {
        if (layout == null || pageSelection == null) emptyList()
        else mapLineRects(PdfLayoutMath.mergeLineRects(layout, pageSelection.startChar, pageSelection.endChar), crop)
    }

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .pointerInput(pageIndex) {
                detectTapGestures(
                    onTap = { pos ->
                        val w = size.width.toFloat().coerceAtLeast(1f)
                        val h = size.height.toFloat().coerceAtLeast(1f)
                        if (latestSelection != null || latestEditingId != null) {
                            latestOnToggleChrome()
                            return@detectTapGestures
                        }
                        val l = latestLayout
                        if (l != null && l.glyphs.isNotEmpty() && latestMarks.isNotEmpty()) {
                            val (px, py) = latestCrop.mapViewToPage(pos.x / w, pos.y / h)
                            val hit = findMarkAt(l, latestMarks, pageIndex, px, py)
                            if (hit != null) {
                                latestOnTapMark(hit)
                                return@detectTapGestures
                            }
                        }
                        val blankTap = latestOnBlankTap
                        if (blankTap != null) blankTap(pos) else latestOnToggleChrome()
                    },
                    onLongPress = { pos ->
                        val w = size.width.toFloat().coerceAtLeast(1f)
                        val h = size.height.toFloat().coerceAtLeast(1f)
                        val (px, py) = latestCrop.mapViewToPage(pos.x / w, pos.y / h)
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        latestOnLongPressSelect(px, py)
                    },
                )
            },
    ) {
        val widthPx = with(density) { maxWidth.toPx() }.coerceAtLeast(1f)
        val heightPx = with(density) { maxHeight.toPx() }.coerceAtLeast(1f)

        Canvas(Modifier.fillMaxSize()) {
            val l = layout ?: return@Canvas
            if (l.glyphs.isEmpty()) return@Canvas

            // 1. Saved marks overlapping this page
            for (mk in marks) {
                val pStart = mk.start.sentence.toInt()
                val pEnd = max(pStart, mk.end.sentence.toInt())
                if (pageIndex !in pStart..pEnd) continue
                val (c0, c1) = PdfLayoutMath.resolveMarkRangeOnPage(
                    layout = l,
                    markStartPage = pStart,
                    markStartOffset = mk.start.offset.toInt(),
                    markEndPage = pEnd,
                    markEndOffset = mk.end.offset.toInt(),
                    markText = mk.text,
                    pageIndex = pageIndex,
                )
                if (c1 <= c0) continue
                val rects = mapLineRects(PdfLayoutMath.mergeLineRects(l, c0, c1), crop)
                drawPdfMarkRects(
                    rects = rects,
                    style = mk.style,
                    night = night,
                    mkY = mkY,
                    mkB = mkB,
                    mkP = mkP,
                    waveColor = waveColor,
                    lineInk = lineInk,
                )
            }

            // 2. Active search hit
            if (pageSearchHit != null) {
                val s0 = pageSearchHit.charOffset.coerceIn(0, l.text.length)
                val s1 = (pageSearchHit.charOffset + pageSearchHit.matchLen).coerceIn(s0, l.text.length)
                if (s1 > s0) {
                    val rects = mapLineRects(PdfLayoutMath.mergeLineRects(l, s0, s1), crop)
                    for (r in rects) {
                        val left = (r.x * size.width - 2f).coerceAtLeast(0f)
                        val top = (r.y * size.height - 1.5f).coerceAtLeast(0f)
                        val rw = max(4f, r.w * size.width + 4f)
                        val rh = max(6f, r.h * size.height + 3f)
                        drawRoundRect(
                            color = Color(0x80FFC424),
                            topLeft = Offset(left, top),
                            size = Size(rw, rh),
                            cornerRadius = CornerRadius(4f, 4f),
                        )
                        drawRoundRect(
                            color = accent,
                            topLeft = Offset(left, top),
                            size = Size(rw, rh),
                            cornerRadius = CornerRadius(4f, 4f),
                            style = Stroke(width = 1.5f),
                        )
                    }
                }
            }

            // 3. Live text selection highlight
            if (selectionRects.isNotEmpty()) {
                val selColor = accent.copy(alpha = if (night) 0.34f else 0.24f)
                for (r in selectionRects) {
                    drawRoundRect(
                        color = selColor,
                        topLeft = Offset(r.x * size.width, r.y * size.height),
                        size = Size(max(4f, r.w * size.width), max(6f, r.h * size.height)),
                        cornerRadius = CornerRadius(3f, 3f),
                    )
                }
            }
        }

        // 4. Draggable start & end handles when selecting on this page
        if (pageSelection != null && selectionRects.isNotEmpty() && layout != null) {
            val first = selectionRects.first()
            val last = selectionRects.last()
            SelectionHandle(
                isStart = true,
                anchorX = first.x * widthPx,
                anchorY = first.y * heightPx,
                lineHeightPx = first.h * heightPx,
                pageWidthPx = widthPx,
                pageHeightPx = heightPx,
                accent = accent,
                onDragStart = { onDraggingHandleChange(true) },
                onDragEnd = { onDraggingHandleChange(false) },
                onDragTo = { vx, vy ->
                    val l = latestLayout ?: return@SelectionHandle
                    val cur = latestSelection ?: return@SelectionHandle
                    val (px, py) = latestCrop.mapViewToPage(vx, vy)
                    val gIdx = PdfLayoutMath.hitTestGlyph(l, px, py)
                    if (gIdx in l.glyphs.indices) {
                        val nextStart = l.glyphs[gIdx].charStart
                        if (nextStart < cur.endChar) {
                            onUpdateSelection(nextStart, cur.endChar)
                        } else if (l.glyphs[gIdx].charEnd > cur.endChar) {
                            onUpdateSelection(cur.endChar, l.glyphs[gIdx].charEnd)
                        }
                    }
                },
            )
            SelectionHandle(
                isStart = false,
                anchorX = (last.x + last.w) * widthPx,
                anchorY = (last.y + last.h) * heightPx,
                lineHeightPx = last.h * heightPx,
                pageWidthPx = widthPx,
                pageHeightPx = heightPx,
                accent = accent,
                onDragStart = { onDraggingHandleChange(true) },
                onDragEnd = { onDraggingHandleChange(false) },
                onDragTo = { vx, vy ->
                    val l = latestLayout ?: return@SelectionHandle
                    val cur = latestSelection ?: return@SelectionHandle
                    val (px, py) = latestCrop.mapViewToPage(vx, vy)
                    val gIdx = PdfLayoutMath.hitTestGlyph(l, px, py)
                    if (gIdx in l.glyphs.indices) {
                        val nextEnd = l.glyphs[gIdx].charEnd
                        if (nextEnd > cur.startChar) {
                            onUpdateSelection(cur.startChar, nextEnd)
                        } else if (l.glyphs[gIdx].charStart < cur.startChar) {
                            onUpdateSelection(l.glyphs[gIdx].charStart, cur.startChar)
                        }
                    }
                },
            )
        }
    }
}

@Composable
private fun SelectionHandle(
    isStart: Boolean,
    anchorX: Float,
    anchorY: Float,
    lineHeightPx: Float,
    pageWidthPx: Float,
    pageHeightPx: Float,
    accent: Color,
    onDragStart: () -> Unit,
    onDragEnd: () -> Unit,
    onDragTo: (viewX: Float, viewY: Float) -> Unit,
) {
    val handleSizeDp = 32.dp
    val handleSizePx = with(LocalDensity.current) { handleSizeDp.toPx() }
    val beadRadiusPx = with(LocalDensity.current) { 5.5.dp.toPx() }
    val stemHeightPx = max(lineHeightPx, beadRadiusPx * 2f)

    // Track finger anchor in page pixels during an active drag so fast drags stay smooth
    var dragPos by remember { mutableStateOf(Offset(anchorX, anchorY)) }
    val latestOnDragTo by rememberUpdatedState(onDragTo)

    val offsetX = (anchorX - handleSizePx / 2f).roundToInt()
    val offsetY = if (isStart) {
        (anchorY - handleSizePx * 0.72f).roundToInt()
    } else {
        (anchorY - handleSizePx * 0.28f).roundToInt()
    }

    Box(
        Modifier
            .offset { IntOffset(offsetX, offsetY) }
            .size(handleSizeDp)
            .pointerInput(isStart) {
                detectDragGestures(
                    onDragStart = {
                        dragPos = Offset(anchorX, anchorY)
                        onDragStart()
                    },
                    onDragEnd = { onDragEnd() },
                    onDragCancel = { onDragEnd() },
                    onDrag = { change, dragAmount ->
                        change.consume()
                        dragPos = Offset(
                            (dragPos.x + dragAmount.x).coerceIn(0f, pageWidthPx),
                            (dragPos.y + dragAmount.y).coerceIn(0f, pageHeightPx),
                        )
                        latestOnDragTo(dragPos.x / pageWidthPx, dragPos.y / pageHeightPx)
                    },
                )
            },
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val cx = size.width / 2f
            if (isStart) {
                val beadCy = size.height * 0.34f
                drawLine(
                    color = accent,
                    start = Offset(cx, beadCy),
                    end = Offset(cx, min(size.height, beadCy + stemHeightPx * 0.55f)),
                    strokeWidth = 2.4f,
                    cap = StrokeCap.Round,
                )
                drawCircle(color = accent, radius = beadRadiusPx, center = Offset(cx, beadCy))
                drawCircle(color = Color.White, radius = beadRadiusPx * 0.38f, center = Offset(cx, beadCy))
            } else {
                val beadCy = size.height * 0.66f
                drawLine(
                    color = accent,
                    start = Offset(cx, max(0f, beadCy - stemHeightPx * 0.55f)),
                    end = Offset(cx, beadCy),
                    strokeWidth = 2.4f,
                    cap = StrokeCap.Round,
                )
                drawCircle(color = accent, radius = beadRadiusPx, center = Offset(cx, beadCy))
                drawCircle(color = Color.White, radius = beadRadiusPx * 0.38f, center = Offset(cx, beadCy))
            }
        }
    }
}

private fun mapLineRects(raw: List<PdfLineRect>, crop: PdfCropRect): List<PdfLineRect> {
    if (crop.isFull || raw.isEmpty()) return raw
    return raw.mapNotNull { crop.mapLineRectToView(it) }
}

private fun findMarkAt(layout: PdfPageLayout, marks: List<Mark>, pageIndex: Int, normX: Float, normY: Float): Mark? {
    for (i in marks.indices.reversed()) {
        val mk = marks[i]
        val pStart = mk.start.sentence.toInt()
        val pEnd = max(pStart, mk.end.sentence.toInt())
        if (pageIndex !in pStart..pEnd) continue
        val (c0, c1) = PdfLayoutMath.resolveMarkRangeOnPage(
            layout = layout,
            markStartPage = pStart,
            markStartOffset = mk.start.offset.toInt(),
            markEndPage = pEnd,
            markEndOffset = mk.end.offset.toInt(),
            markText = mk.text,
            pageIndex = pageIndex,
        )
        if (c1 <= c0) continue
        for (r in PdfLayoutMath.mergeLineRects(layout, c0, c1)) {
            if (normX >= r.x - 0.012f && normX <= r.x + r.w + 0.012f &&
                normY >= r.y - 0.014f && normY <= r.y + r.h + 0.016f
            ) {
                return mk
            }
        }
    }
    return null
}

private fun DrawScope.drawPdfMarkRects(
    rects: List<PdfLineRect>,
    style: MarkStyle,
    night: Boolean,
    mkY: Color,
    mkB: Color,
    mkP: Color,
    waveColor: Color,
    lineInk: Color,
) {
    for (r in rects) {
        val rx = r.x * size.width
        val ry = r.y * size.height
        val rw = max(4f, r.w * size.width)
        val rh = max(6f, r.h * size.height)
        when (style) {
            MarkStyle.YELLOW, MarkStyle.BLUE, MarkStyle.PINK -> {
                val base = when (style) {
                    MarkStyle.BLUE -> mkB
                    MarkStyle.PINK -> mkP
                    else -> mkY
                }
                val alpha = if (night) 0.24f else 0.34f
                drawRoundRect(
                    color = base.copy(alpha = alpha),
                    topLeft = Offset(max(0f, rx - 1.5f), max(0f, ry - 1f)),
                    size = Size(rw + 3f, rh + 2f),
                    cornerRadius = CornerRadius(3f, 3f),
                )
            }
            MarkStyle.WAVE -> {
                val amp = max(1.4f, rh * 0.07f)
                val step = max(5.5f, amp * 3.4f)
                val yBase = ry + rh + amp * 0.8f
                val path = Path().apply {
                    moveTo(rx, yBase)
                    var cx = rx
                    var up = true
                    while (cx < rx + rw) {
                        val nx = min(rx + rw, cx + step)
                        val frac = (nx - cx) / step
                        val mx = (cx + nx) * 0.5f
                        quadraticTo(mx, yBase + (if (up) -amp else amp) * frac, nx, yBase)
                        cx = nx
                        up = !up
                    }
                }
                drawPath(
                    path = path,
                    color = waveColor,
                    style = Stroke(width = max(1.4f, rh * 0.06f), cap = StrokeCap.Round, join = StrokeJoin.Round),
                )
            }
            MarkStyle.UNDERLINE -> {
                val primary = max(1.5f, rh * 0.07f)
                val echo = max(0.9f, primary * 0.58f)
                val gap = max(2.2f, primary * 1.5f)
                val y1 = ry + rh + 1.5f
                val y2 = y1 + gap
                drawLine(lineInk.copy(alpha = 0.88f), Offset(rx, y1), Offset(rx + rw, y1), strokeWidth = primary, cap = StrokeCap.Round)
                drawLine(lineInk.copy(alpha = 0.42f), Offset(rx, y2), Offset(rx + rw, y2), strokeWidth = echo, cap = StrokeCap.Round)
            }
            MarkStyle.DOTTED -> {
                val d = max(2.4f, rh * 0.10f)
                val rad = d / 2f
                val pitch = max(6.5f, d * 3.2f)
                val y = ry + rh + rad + 1f
                var cx = rx + pitch / 2f
                while (cx <= rx + rw - rad) {
                    drawCircle(color = lineInk.copy(alpha = 0.82f), radius = rad, center = Offset(cx, y))
                    cx += pitch
                }
            }
        }
    }
}
