package app.yuyue.pdf

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Fit the cropped page in pixels. The overflowing axis stays scrollable. */
enum class PdfFit(val key: String) {
    Width("width"), Height("height"), Page("page");

    fun pageWidth(
        viewportWidth: Int,
        viewportHeight: Int,
        aspect: Float,
        columns: Int = 1,
        spreadGap: Int = 0,
    ): Int {
        val cols = columns.coerceAtLeast(1)
        val availWidth = ((viewportWidth - (cols - 1) * spreadGap) / cols).coerceAtLeast(1)
        val byHeight = (viewportHeight * aspect).toInt()
        return when (this) {
            Width -> availWidth
            Height -> byHeight
            Page -> min(availWidth, byHeight)
        }.coerceAtLeast(1)
    }
}

/**
 * Pure horizontal pagination & two-page book-spread math for native PDF reading,
 * mirrored in Apple (`PdfPaging` in `PdfFit.swift`) and Windows (`PdfPaging` in `PdfFit.cs`).
 */
object PdfPaging {
    fun spreadCount(pageCount: Int, twoUp: Boolean): Int {
        if (pageCount <= 0) return 0
        if (!twoUp) return pageCount
        return if (pageCount == 1) 1 else 1 + pageCount / 2
    }

    fun spreadIndex(page: Int, pageCount: Int, twoUp: Boolean): Int {
        if (pageCount <= 0) return 0
        val clamped = page.coerceIn(0, pageCount - 1)
        if (!twoUp) return clamped
        return if (clamped == 0) 0 else (clamped + 1) / 2
    }

    fun pagesInSpread(spreadIndex: Int, pageCount: Int, twoUp: Boolean): List<Int> {
        if (pageCount <= 0) return emptyList()
        val count = spreadCount(pageCount, twoUp)
        val s = spreadIndex.coerceIn(0, count - 1)
        if (!twoUp) return listOf(s)
        if (s == 0) return listOf(0)
        val first = s * 2 - 1
        val second = first + 1
        return if (second < pageCount) listOf(first, second) else listOf(first)
    }

    fun stepPage(currentPage: Int, forward: Boolean, twoUp: Boolean, pageCount: Int): Int {
        if (pageCount <= 0) return 0
        val count = spreadCount(pageCount, twoUp)
        val curSpread = spreadIndex(currentPage, pageCount, twoUp)
        val nextSpread = (curSpread + if (forward) 1 else -1).coerceIn(0, count - 1)
        return pagesInSpread(nextSpread, pageCount, twoUp).firstOrNull() ?: 0
    }
}

/** Normalized top-down content region `[0, 1] × [0, 1]` inside a PDF page. */
data class PdfCropRect(
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
) {
    val maxX: Float get() = min(1f, x + w)
    val maxY: Float get() = min(1f, y + h)
    val isFull: Boolean get() = x <= 0.002f && y <= 0.002f && w >= 0.996f && h >= 0.996f

    fun union(other: PdfCropRect): PdfCropRect {
        val x0 = min(x, other.x)
        val y0 = min(y, other.y)
        val x1 = max(maxX, other.maxX)
        val y1 = max(maxY, other.maxY)
        return PdfCropRect(x0, y0, max(0.01f, x1 - x0), max(0.01f, y1 - y0))
    }

    fun clampedMinimum(minWidth: Float = 0.42f, minHeight: Float = 0.35f): PdfCropRect {
        if (w >= minWidth && h >= minHeight) {
            return if (w >= 0.97f && h >= 0.97f) Full else this
        }
        var x0 = x
        var x1 = maxX
        var y0 = y
        var y1 = maxY
        if (x1 - x0 < minWidth) {
            val cx = (x0 + x1) * 0.5f
            x0 = max(0f, cx - minWidth * 0.5f)
            x1 = min(1f, x0 + minWidth)
            x0 = max(0f, x1 - minWidth)
        }
        if (y1 - y0 < minHeight) {
            val cy = (y0 + y1) * 0.5f
            y0 = max(0f, cy - minHeight * 0.5f)
            y1 = min(1f, y0 + minHeight)
            y0 = max(0f, y1 - minHeight)
        }
        val cw = x1 - x0
        val ch = y1 - y0
        return if (cw >= 0.97f && ch >= 0.97f) Full else PdfCropRect(x0, y0, cw, ch)
    }

    /** Maps a normalized point `[0..1]` inside the cropped view back to full-page `[0..1]` space. */
    fun mapViewToPage(viewX: Float, viewY: Float): Pair<Float, Float> {
        val px = (x + viewX.coerceIn(0f, 1f) * w).coerceIn(0f, 1f)
        val py = (y + viewY.coerceIn(0f, 1f) * h).coerceIn(0f, 1f)
        return px to py
    }

    /** Maps a full-page normalized line rect into cropped-view `[0..1]` space, or null if outside. */
    fun mapLineRectToView(rect: PdfLineRect): PdfLineRect? {
        if (isFull) return rect
        val invW = max(0.001f, w)
        val invH = max(0.001f, h)
        val x0 = ((rect.x - x) / invW).coerceIn(0f, 1f)
        val y0 = ((rect.y - y) / invH).coerceIn(0f, 1f)
        val x1 = ((rect.x + rect.w - x) / invW).coerceIn(0f, 1f)
        val y1 = ((rect.y + rect.h - y) / invH).coerceIn(0f, 1f)
        if (x1 <= x0 + 0.0005f || y1 <= y0 + 0.0005f) return null
        return PdfLineRect(x0, y0, x1 - x0, y1 - y0)
    }

    companion object {
        val Full = PdfCropRect(0f, 0f, 1f, 1f)
    }
}

/** Sampled odd/even margin crop plan for a PDF document, plus verified per-page overrides. */
class PdfCropPlan(
    val even: PdfCropRect,
    val odd: PdfCropRect,
    private val perPage: MutableMap<Int, PdfCropRect> = mutableMapOf(),
) {
    fun rectFor(pageIndex: Int): PdfCropRect {
        synchronized(perPage) {
            perPage[pageIndex]?.let { return it }
        }
        return if ((pageIndex and 1) == 0) even else odd
    }

    fun getVerified(pageIndex: Int): PdfCropRect? = synchronized(perPage) { perPage[pageIndex] }

    fun setVerified(pageIndex: Int, rect: PdfCropRect) {
        synchronized(perPage) { perPage[pageIndex] = rect }
    }

    companion object {
        val Identity = PdfCropPlan(PdfCropRect.Full, PdfCropRect.Full)
    }
}

/** Automatic white-margin detection on ARGB_8888 pixel buffers (works for text & scanned PDFs). */
object PdfCropDetector {
    fun detectBoundsArgb(pixels: IntArray, width: Int, height: Int): PdfCropRect? {
        if (width < 16 || height < 16 || pixels.size < width * height) return PdfCropRect.Full

        val inset = max(1, min(width, height) / 40)
        val cap = (width + height) * 2
        val ringR = IntArray(cap)
        val ringG = IntArray(cap)
        val ringB = IntArray(cap)
        var ringCount = 0

        fun sample(x: Int, y: Int) {
            if (ringCount >= cap) return
            val c = pixels[y * width + x]
            ringR[ringCount] = (c ushr 16) and 0xFF
            ringG[ringCount] = (c ushr 8) and 0xFF
            ringB[ringCount] = c and 0xFF
            ringCount++
        }

        val topRow = inset
        val botRow = height - 1 - inset
        var x = inset
        while (x <= width - 1 - inset) {
            sample(x, topRow)
            sample(x, botRow)
            x += 2
        }
        val leftCol = inset
        val rightCol = width - 1 - inset
        var y = inset
        while (y <= height - 1 - inset) {
            sample(leftCol, y)
            sample(rightCol, y)
            y += 2
        }
        if (ringCount == 0) return PdfCropRect.Full

        val sortedR = ringR.copyOf(ringCount).also { it.sort() }
        val sortedG = ringG.copyOf(ringCount).also { it.sort() }
        val sortedB = ringB.copyOf(ringCount).also { it.sort() }
        val p75 = min(ringCount - 1, (ringCount * 3) / 4)
        val bgR = sortedR[p75]
        val bgG = sortedG[p75]
        val bgB = sortedB[p75]

        val bgLuma = (bgR * 299 + bgG * 587 + bgB * 114) / 1000
        if (bgLuma < 170) return PdfCropRect.Full

        var bgMatches = 0
        for (i in 0 until ringCount) {
            val dr = abs(ringR[i] - bgR)
            val dg = abs(ringG[i] - bgG)
            val db = abs(ringB[i] - bgB)
            if (max(dr, max(dg, db)) <= 28) bgMatches++
        }
        if (bgMatches.toFloat() / ringCount.toFloat() < 0.45f) return PdfCropRect.Full

        val edgeGuard = max(1, min(width, height) / 80)
        val xStart = edgeGuard
        val xEnd = width - 1 - edgeGuard
        val yStart = edgeGuard
        val yEnd = height - 1 - edgeGuard
        if (xEnd <= xStart || yEnd <= yStart) return PdfCropRect.Full

        val rowThreshold = max(2, width / 160)
        val colThreshold = max(2, height / 160)
        val inkDelta = 24

        val rowCounts = IntArray(height)
        val colCounts = IntArray(width)

        for (ry in yStart..yEnd) {
            val rowOff = ry * width
            var rCount = 0
            for (rx in xStart..xEnd) {
                val c = pixels[rowOff + rx]
                val dr = abs(((c ushr 16) and 0xFF) - bgR)
                val dg = abs(((c ushr 8) and 0xFF) - bgG)
                val db = abs((c and 0xFF) - bgB)
                if (max(dr, max(dg, db)) > inkDelta) {
                    rCount++
                    colCounts[rx]++
                }
            }
            rowCounts[ry] = rCount
        }

        var minY = -1
        var maxY = -1
        for (ry in yStart..yEnd) {
            if (rowCounts[ry] >= rowThreshold) {
                if (minY < 0) minY = ry
                maxY = ry
            }
        }
        var minX = -1
        var maxX = -1
        for (rx in xStart..xEnd) {
            if (colCounts[rx] >= colThreshold) {
                if (minX < 0) minX = rx
                maxX = rx
            }
        }
        if (minX < 0 || maxX < minX || minY < 0 || maxY < minY) return null

        val padX = 0.018f
        val padY = 0.014f
        val x0 = max(0f, minX.toFloat() / width - padX)
        val x1 = min(1f, (maxX + 1).toFloat() / width + padX)
        val y0 = max(0f, minY.toFloat() / height - padY)
        val y1 = min(1f, (maxY + 1).toFloat() / height + padY)
        val cw = x1 - x0
        val ch = y1 - y0

        if (cw < 0.25f || ch < 0.18f) return null
        if (cw >= 0.97f && ch >= 0.97f) return PdfCropRect.Full
        return PdfCropRect(x0, y0, cw, ch).clampedMinimum()
    }

    fun sampleIndices(pageCount: Int, focusPage: Int = 0, limit: Int = 12): List<Int> {
        if (pageCount <= 0) return emptyList()
        if (pageCount <= limit) return (0 until pageCount).toList()
        val seen = linkedSetOf<Int>()
        fun add(idx: Int) { seen.add(idx.coerceIn(0, pageCount - 1)) }
        add(0)
        add(focusPage)
        if (focusPage + 1 < pageCount) add(focusPage + 1)
        if (focusPage > 0) add(focusPage - 1)

        val interiorStart = if (pageCount >= 4) 1 else 0
        val interiorSpan = max(1, pageCount - interiorStart)
        val slots = max(1, limit - seen.size)
        for (s in 0 until slots) {
            if (seen.size >= limit) break
            val idx = interiorStart + (s * interiorSpan) / slots
            add(idx)
            if (seen.size < limit && idx + 1 < pageCount) add(idx + 1)
        }
        return seen.take(limit).sorted()
    }

    fun buildPlan(pageCount: Int, sampled: Map<Int, PdfCropRect?>): PdfCropPlan {
        var evenUnion: PdfCropRect? = null
        var oddUnion: PdfCropRect? = null

        for ((index, rect) in sampled) {
            if (rect == null || rect.isFull) continue
            if (index == 0 && pageCount >= 4) continue
            if ((index and 1) == 0) {
                evenUnion = evenUnion?.union(rect) ?: rect
            } else {
                oddUnion = oddUnion?.union(rect) ?: rect
            }
        }

        val fallback = evenUnion ?: oddUnion ?: PdfCropRect.Full
        val evenRef = (evenUnion ?: fallback).clampedMinimum()
        val oddRef = (oddUnion ?: fallback).clampedMinimum()

        val perPage = mutableMapOf<Int, PdfCropRect>()
        for ((index, own) in sampled) {
            val ref = if ((index and 1) == 0) evenRef else oddRef
            perPage[index] = when {
                own == null -> ref
                own.isFull -> PdfCropRect.Full
                else -> own.union(ref).clampedMinimum()
            }
        }
        return PdfCropPlan(evenRef, oddRef, perPage)
    }
}

/** Normalized (0..1) top-down glyph box mapped to UTF-16 offsets in [PdfPageLayout.text]. */
data class PdfGlyphRect(
    val charStart: Int,
    val charEnd: Int,
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
)

/** Normalized (0..1) top-down line bounding box merged from adjacent glyphs. */
data class PdfLineRect(
    val x: Float,
    val y: Float,
    val w: Float,
    val h: Float,
)

/** Reading-order text and glyph geometry for a 0-based PDF page. */
data class PdfPageLayout(
    val pageIndex: Int,
    val text: String,
    val glyphs: List<PdfGlyphRect>,
) {
    companion object {
        fun empty(pageIndex: Int) = PdfPageLayout(pageIndex, "", emptyList())
    }
}

/** Flattened PDF bookmark/outline entry. */
data class PdfChapter(
    val id: Int,
    val title: String,
    val depth: Int,
    val page: Int,
)

/** In-PDF search hit with context snippet and exact UTF-16 range on [page]. */
data class PdfSearchHit(
    val id: Int,
    val page: Int,
    val charOffset: Int,
    val matchLen: Int,
    val before: String,
    val match: String,
    val after: String,
)

/** Pure-Kotlin geometry, text-selection, mark-resolution, and search matching helpers for PDFs. */
object PdfLayoutMath {
    fun isCjkOrFullWidth(ch: Char): Boolean {
        val code = ch.code
        return (code in 0x2E80..0x9FFF) ||
            (code in 0xF900..0xFAFF) ||
            (code in 0x3000..0x303F) ||
            (code in 0xFF00..0xFFEF) ||
            ch == '“' || ch == '”' || ch == '‘' || ch == '’' || ch == '—' || ch == '…'
    }

    /** Joins wrapped PDF lines cleanly: no space between CJK/full-width, single space between ASCII words. */
    fun joinLines(s: String): String {
        val lines = s.split('\n', '\r').filter { it.isNotEmpty() }
        val out = StringBuilder(s.length)
        for (line in lines) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            if (out.isNotEmpty()) {
                val a = out[out.length - 1]
                val b = trimmed[0]
                if (!isCjkOrFullWidth(a) && !isCjkOrFullWidth(b) && !a.isWhitespace() && !b.isWhitespace()) {
                    out.append(' ')
                }
            }
            out.append(trimmed)
        }
        return out.toString()
    }

    /** Merges glyph rects within UTF-16 `[startChar, endChar)` into clean per-line boxes. */
    fun mergeLineRects(layout: PdfPageLayout, startChar: Int, endChar: Int): List<PdfLineRect> {
        if (layout.glyphs.isEmpty() || endChar <= startChar) return emptyList()
        val result = ArrayList<PdfLineRect>()
        var curX0 = 0f
        var curY0 = 0f
        var curX1 = 0f
        var curY1 = 0f
        var hasCur = false

        for (g in layout.glyphs) {
            if (g.charEnd <= startChar) continue
            if (g.charStart >= endChar) break

            val gx0 = g.x
            val gy0 = g.y
            val gx1 = g.x + g.w
            val gy1 = g.y + g.h
            if (!hasCur) {
                curX0 = gx0; curY0 = gy0; curX1 = gx1; curY1 = gy1
                hasCur = true
                continue
            }

            val curH = max(curY1 - curY0, 0.006f)
            val midCur = (curY0 + curY1) * 0.5f
            val midNew = (gy0 + gy1) * 0.5f
            val sameLine = abs(midNew - midCur) <= max(curH, g.h) * 0.75f &&
                gx0 >= curX0 - 0.01f &&
                gx0 - curX1 <= max(curH * 3.5f, 0.08f)
            if (sameLine) {
                curX0 = min(curX0, gx0)
                curY0 = min(curY0, gy0)
                curX1 = max(curX1, gx1)
                curY1 = max(curY1, gy1)
            } else {
                result.add(PdfLineRect(curX0, curY0, max(0.002f, curX1 - curX0), max(0.005f, curY1 - curY0)))
                curX0 = gx0; curY0 = gy0; curX1 = gx1; curY1 = gy1
            }
        }

        if (hasCur) {
            result.add(PdfLineRect(curX0, curY0, max(0.002f, curX1 - curX0), max(0.005f, curY1 - curY0)))
        }
        return result
    }

    /** Hit-tests a normalized (0..1) page point against extracted glyph boxes. Returns index or -1. */
    fun hitTestGlyph(layout: PdfPageLayout, normX: Float, normY: Float): Int {
        if (layout.glyphs.isEmpty()) return -1
        var bestIdx = -1
        var bestScore = Float.MAX_VALUE
        for (i in layout.glyphs.indices) {
            val g = layout.glyphs[i]
            if (normX >= g.x - 0.006f && normX <= g.x + g.w + 0.006f &&
                normY >= g.y - 0.008f && normY <= g.y + g.h + 0.008f
            ) {
                return i
            }
            val cx = g.x + g.w * 0.5f
            val cy = g.y + g.h * 0.5f
            val score = abs(normY - cy) * 4.5f + abs(normX - cx)
            if (score < bestScore) {
                bestScore = score
                bestIdx = i
            }
        }
        return if (bestScore < 0.25f) bestIdx else -1
    }

    /**
     * Expands a single long-pressed glyph into an ergonomic initial selection range `[startChar, endChar)`:
     * full word for Latin/ASCII, or a clean surrounding phrase/clause up to punctuation for CJK.
     */
    fun initialSelectionRange(layout: PdfPageLayout, glyphIndex: Int): Pair<Int, Int> {
        val glyphs = layout.glyphs
        if (glyphIndex !in glyphs.indices) return 0 to 0
        val text = layout.text
        val g = glyphs[glyphIndex]
        val start = g.charStart.coerceIn(0, text.length)
        val end = g.charEnd.coerceIn(start, text.length)
        if (start >= end) return start to end

        val ch = text[start]
        if (isCjkOrFullWidth(ch)) {
            fun isStop(c: Char): Boolean = c.isWhitespace() || c in "，。！？；：、（）《》【】「」『』“”‘’,.!?;:()[]"
            var s = start
            var e = end
            // Expand to nearest clause punctuation within a modest radius (up to 6 chars each way).
            var steps = 0
            while (s > 0 && steps < 6 && !isStop(text[s - 1])) { s--; steps++ }
            steps = 0
            while (e < text.length && steps < 6 && !isStop(text[e])) { e++; steps++ }
            return s to e
        }

        if (ch.isLetterOrDigit() || ch == '\'' || ch == '-') {
            var s = start
            var e = end
            while (s > 0 && (text[s - 1].isLetterOrDigit() || text[s - 1] == '\'' || text[s - 1] == '-')) s--
            while (e < text.length && (text[e].isLetterOrDigit() || text[e] == '\'' || text[e] == '-')) e++
            return s to e
        }
        return start to end
    }

    /**
     * Normalizes whitespace and line breaks consistently across CJK and hyphenated Latin wraps,
     * returning exact UTF-16 `(start, length)` ranges inside [pageText].
     */
    fun findNormalizedMatches(pageText: String, query: String): List<Pair<Int, Int>> {
        if (pageText.isEmpty() || query.isBlank()) return emptyList()

        data class NormMap(val norm: String, val starts: IntArray, val ends: IntArray)

        fun buildMap(src: String): NormMap {
            val sb = StringBuilder(src.length)
            val starts = IntArray(src.length)
            val ends = IntArray(src.length)
            var outLen = 0
            var i = 0
            while (i < src.length) {
                val ch = src[i]
                if (ch.isWhitespace()) {
                    val wsStart = i
                    while (i < src.length && src[i].isWhitespace()) i++
                    if (outLen == 0 || i >= src.length) continue
                    val prev = sb[outLen - 1]
                    val next = src[i]
                    val omitSpace = isCjkOrFullWidth(prev) && isCjkOrFullWidth(next)
                    if (!omitSpace) {
                        sb.append(' ')
                        starts[outLen] = wsStart
                        ends[outLen] = i
                        outLen++
                    }
                    continue
                }
                if (ch == '-' && outLen > 0 && sb[outLen - 1].isLetter() &&
                    i + 1 < src.length && (src[i + 1] == '\r' || src[i + 1] == '\n')
                ) {
                    var j = i + 1
                    while (j < src.length && src[j].isWhitespace()) j++
                    if (j < src.length && src[j].isLetter() && src[j].isLowerCase()) {
                        i = j
                        continue
                    }
                }
                sb.append(ch)
                starts[outLen] = i
                ends[outLen] = i + 1
                outLen++
                i++
            }
            return NormMap(sb.toString(), starts.copyOf(outLen), ends.copyOf(outLen))
        }

        val normQ = buildMap(query.trim()).norm
        if (normQ.isEmpty()) return emptyList()
        val mapped = buildMap(pageText)
        if (mapped.norm.length < normQ.length) return emptyList()

        val results = ArrayList<Pair<Int, Int>>()
        var pos = 0
        while (pos <= mapped.norm.length - normQ.length) {
            val idx = mapped.norm.indexOf(normQ, startIndex = pos, ignoreCase = true)
            if (idx < 0) break
            val origStart = mapped.starts[idx]
            val origEnd = mapped.ends[idx + normQ.length - 1]
            if (origEnd > origStart) {
                results.add(origStart to (origEnd - origStart))
            }
            pos = idx + max(1, normQ.length)
        }
        return results
    }

    fun buildSnippet(pageText: String, origStart: Int, origLen: Int): Triple<String, String, String> {
        val safeStart = origStart.coerceIn(0, pageText.length)
        val safeEnd = (origStart + origLen).coerceIn(safeStart, pageText.length)
        val ctxStart = max(0, safeStart - 18)
        val ctxEnd = min(pageText.length, safeEnd + 38)
        val before = joinLines(pageText.substring(ctxStart, safeStart))
        val match = joinLines(pageText.substring(safeStart, safeEnd))
        val after = joinLines(pageText.substring(safeEnd, ctxEnd))
        return Triple(before, match, after)
    }

    /** Resolves a persisted PDF mark's UTF-16 character range on [pageIndex] with text-match fallback. */
    fun resolveMarkRangeOnPage(
        layout: PdfPageLayout,
        markStartPage: Int,
        markStartOffset: Int,
        markEndPage: Int,
        markEndOffset: Int,
        markText: String,
        pageIndex: Int,
    ): Pair<Int, Int> {
        val pEnd = max(markStartPage, markEndPage)
        val maxLen = layout.text.length
        if (markStartPage != pEnd) {
            return when (pageIndex) {
                markStartPage -> markStartOffset.coerceIn(0, maxLen) to maxLen
                pEnd -> 0 to markEndOffset.coerceIn(0, maxLen)
                else -> 0 to maxLen
            }
        }
        val s = markStartOffset
        val e = markEndOffset
        if (s in 0 until e && e <= maxLen) {
            val slice = joinLines(layout.text.substring(s, e)).trim()
            val expected = joinLines(markText).trim()
            if (expected.isEmpty() || slice.equals(expected, ignoreCase = true)) {
                return s to e
            }
        }
        if (markText.isNotBlank()) {
            val matches = findNormalizedMatches(layout.text, markText)
            if (matches.isNotEmpty()) {
                val best = matches.minByOrNull { abs(it.first - s) } ?: matches.first()
                return best.first to min(maxLen, best.first + best.second)
            }
        }
        return s.coerceIn(0, maxLen) to e.coerceIn(0, maxLen)
    }
}
