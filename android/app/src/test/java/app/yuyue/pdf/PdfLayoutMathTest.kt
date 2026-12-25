package app.yuyue.pdf

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class PdfLayoutMathTest {
    @Test fun fitUsesBothViewportAxesAndCroppedAspect() {
        assertEquals(800, PdfFit.Width.pageWidth(800, 400, 0.75f))
        assertEquals(300, PdfFit.Height.pageWidth(800, 400, 0.75f))
        assertEquals(300, PdfFit.Page.pageWidth(800, 400, 0.75f))
        assertEquals(400, PdfFit.Page.pageWidth(400, 800, 1.5f))
        assertEquals(1200, PdfFit.Height.pageWidth(400, 800, 1.5f))
        assertEquals(1, PdfFit.Page.pageWidth(0, 0, 1f))
        assertEquals(397, PdfFit.Width.pageWidth(800, 400, 0.75f, columns = 2, spreadGap = 6))
        assertEquals(300, PdfFit.Page.pageWidth(800, 400, 0.75f, columns = 2, spreadGap = 6))
    }

    @Test fun horizontalPagingAndBookSpreadsAlignAcrossSingleAndTwoUp() {
        assertEquals(0, PdfPaging.spreadCount(0, false))
        assertEquals(5, PdfPaging.spreadCount(5, false))
        assertEquals(0, PdfPaging.stepPage(0, false, false, 5))
        assertEquals(1, PdfPaging.stepPage(0, true, false, 5))
        assertEquals(4, PdfPaging.stepPage(4, true, false, 5))

        assertEquals(1, PdfPaging.spreadCount(1, true))
        assertEquals(3, PdfPaging.spreadCount(4, true))
        assertEquals(3, PdfPaging.spreadCount(5, true))
        assertEquals(listOf(0), PdfPaging.pagesInSpread(0, 5, true))
        assertEquals(listOf(1, 2), PdfPaging.pagesInSpread(1, 5, true))
        assertEquals(listOf(3, 4), PdfPaging.pagesInSpread(2, 5, true))
        assertEquals(listOf(3), PdfPaging.pagesInSpread(2, 4, true))
        assertEquals(0, PdfPaging.spreadIndex(0, 5, true))
        assertEquals(1, PdfPaging.spreadIndex(1, 5, true))
        assertEquals(1, PdfPaging.spreadIndex(2, 5, true))
        assertEquals(2, PdfPaging.spreadIndex(4, 5, true))

        assertEquals(1, PdfPaging.stepPage(0, true, true, 5))
        assertEquals(3, PdfPaging.stepPage(1, true, true, 5))
        assertEquals(3, PdfPaging.stepPage(2, true, true, 5))
        assertEquals(3, PdfPaging.stepPage(3, true, true, 5))
        assertEquals(1, PdfPaging.stepPage(4, false, true, 5))
        assertEquals(0, PdfPaging.stepPage(2, false, true, 5))
    }

    private fun rgb(r: Int, g: Int, b: Int): Int =
        (0xFF shl 24) or ((r and 0xFF) shl 16) or ((g and 0xFF) shl 8) or (b and 0xFF)

    private fun makeCanvas(
        width: Int,
        height: Int,
        bg: Int,
        fillX0: Int = 0,
        fillY0: Int = 0,
        fillX1: Int = 0,
        fillY1: Int = 0,
        fg: Int = rgb(25, 25, 25),
    ): IntArray {
        val pixels = IntArray(width * height) { bg }
        for (y in fillY0 until fillY1) {
            for (x in fillX0 until fillX1) {
                if (x in 0 until width && y in 0 until height) {
                    pixels[y * width + x] = fg
                }
            }
        }
        return pixels
    }

    @Test
    fun detectBoundsHandlesWarmPaperAndIgnoresSpeckles() {
        val w = 200
        val h = 300
        val pixels = makeCanvas(w, h, rgb(246, 240, 224), 40, 45, 160, 255)
        // Isolated dust pixel inside top-left margin must not block cropping
        pixels[10 * w + 10] = rgb(10, 10, 10)

        val crop = PdfCropDetector.detectBoundsArgb(pixels, w, h)
        assertNotNull(crop)
        assertFalse(crop!!.isFull)
        assertTrue(crop.x in 0.16f..0.20f)
        assertTrue(crop.y in 0.12f..0.16f)
        assertTrue(crop.w in 0.60f..0.68f)
        assertTrue(crop.h in 0.70f..0.78f)

        val line = PdfLineRect(0.30f, 0.25f, 0.40f, 0.05f)
        val mapped = crop.mapLineRectToView(line)
        assertNotNull(mapped)
        val (backX, backY) = crop.mapViewToPage(mapped!!.x, mapped.y)
        assertTrue(abs(backX - line.x) < 0.001f)
        assertTrue(abs(backY - line.y) < 0.001f)
    }

    @Test
    fun detectBoundsSkipsDarkCoverAndBlankPages() {
        val dark = makeCanvas(200, 300, rgb(30, 32, 38))
        assertEquals(PdfCropRect.Full, PdfCropDetector.detectBoundsArgb(dark, 200, 300))

        val blank = makeCanvas(200, 300, rgb(255, 255, 255))
        assertNull(PdfCropDetector.detectBoundsArgb(blank, 200, 300))

        val tiny = makeCanvas(200, 300, rgb(255, 255, 255), 92, 270, 108, 280)
        assertNull(PdfCropDetector.detectBoundsArgb(tiny, 200, 300))
    }

    @Test
    fun buildPlanPreservesOddEvenGutterAndFullBleedCover() {
        val even = PdfCropRect(0.16f, 0.10f, 0.70f, 0.80f)
        val odd = PdfCropRect(0.10f, 0.10f, 0.70f, 0.80f)
        val plan = PdfCropDetector.buildPlan(
            pageCount = 10,
            sampled = mapOf(
                0 to PdfCropRect.Full,
                1 to odd,
                2 to even,
                4 to null,
            ),
        )
        assertEquals(PdfCropRect.Full, plan.rectFor(0))
        assertEquals(even, plan.rectFor(4))
        assertEquals(odd, plan.rectFor(7))
    }

    @Test
    fun findNormalizedMatchesHandlesCjkWrapAndEnglishHyphenation() {
        val cjkWrapped = "第一行末尾的漫漫\r\n长途终有回转。"
        val cjkHits = PdfLayoutMath.findNormalizedMatches(cjkWrapped, "漫漫长途")
        assertEquals(1, cjkHits.size)
        assertEquals("漫漫\r\n长途", cjkWrapped.substring(cjkHits[0].first, cjkHits[0].first + cjkHits[0].second))

        val enWrapped = "This is an inter-\nnational reading room."
        val enHits = PdfLayoutMath.findNormalizedMatches(enWrapped, "international reading")
        assertEquals(1, enHits.size)
        assertEquals("inter-\nnational reading", enWrapped.substring(enHits[0].first, enHits[0].first + enHits[0].second))
    }

    @Test
    fun mergeLineRectsHitTestAndInitialSelectionAlign() {
        val text = "背影，朱自清\nHello world"
        val glyphs = mutableListOf<PdfGlyphRect>()
        // Line 1: chars 0..6 at y=0.10
        for (i in 0 until 6) {
            glyphs += PdfGlyphRect(i, i + 1, 0.10f + i * 0.04f, 0.10f, 0.036f, 0.03f)
        }
        // Line 2: chars 7..18 at y=0.18
        for (i in 7 until text.length) {
            glyphs += PdfGlyphRect(i, i + 1, 0.10f + (i - 7) * 0.025f, 0.18f, 0.022f, 0.03f)
        }
        val layout = PdfPageLayout(0, text, glyphs)

        val merged = PdfLayoutMath.mergeLineRects(layout, 0, text.length)
        assertEquals(2, merged.size)
        assertTrue(merged[0].w > 0.20f)
        assertTrue(merged[1].w > 0.20f)

        val hit = PdfLayoutMath.hitTestGlyph(layout, 0.115f, 0.115f)
        assertEquals(0, hit)

        val (cjkS, cjkE) = PdfLayoutMath.initialSelectionRange(layout, 0)
        assertEquals("背影", text.substring(cjkS, cjkE))

        val helloIdx = glyphs.indexOfFirst { it.charStart == 8 }
        val (enS, enE) = PdfLayoutMath.initialSelectionRange(layout, helloIdx)
        assertEquals("Hello", text.substring(enS, enE))

        val resolved = PdfLayoutMath.resolveMarkRangeOnPage(layout, 0, 999, 0, 1002, "朱自清", 0)
        assertEquals("朱自清", text.substring(resolved.first, resolved.second))
    }

    @Test
    fun pdfSystemBarsPolicyHidesStatusBarWhenReadingAndRespectsPreference() {
        // Reading PDF with bars dismissed and default preference hides the system status bar
        assertFalse(PdfSystemBarsPolicy.shouldShowStatusBar(chromeShown = false, sheetOpen = false, hidesStatusBar = true))
        // Showing reader bars or opening TOC/search/thought sheet reveals the status bar
        assertTrue(PdfSystemBarsPolicy.shouldShowStatusBar(chromeShown = true, sheetOpen = false, hidesStatusBar = true))
        assertTrue(PdfSystemBarsPolicy.shouldShowStatusBar(chromeShown = false, sheetOpen = true, hidesStatusBar = true))
        // Disabling "隐藏状态栏" keeps the status bar visible even when bars are dismissed
        assertTrue(PdfSystemBarsPolicy.shouldShowStatusBar(chromeShown = false, sheetOpen = false, hidesStatusBar = false))

        // Icon contrast follows chrome theme while bars are visible and PDF night mode while reading
        assertFalse(PdfSystemBarsPolicy.barIconDark(chromeShown = true, appDark = false, pdfNight = true))
        assertTrue(PdfSystemBarsPolicy.barIconDark(chromeShown = true, appDark = true, pdfNight = false))
        assertTrue(PdfSystemBarsPolicy.barIconDark(chromeShown = false, appDark = false, pdfNight = true))
        assertFalse(PdfSystemBarsPolicy.barIconDark(chromeShown = false, appDark = true, pdfNight = false))
    }
}
