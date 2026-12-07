package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReaderProgressNavTest {

    @Test
    fun resolvePositionWeightsCountedTextSectionsAccurately() {
        val sections = listOf(
            ReaderProgressNav.SectionSpan(0, 500, 10, isCounted = false),
            ReaderProgressNav.SectionSpan(1, 1000, 20, isCounted = true),
            ReaderProgressNav.SectionSpan(2, 3000, 60, isCounted = true),
            ReaderProgressNav.SectionSpan(3, 200, 5, isCounted = false),
        )

        assertEquals(1 to 0, ReaderProgressNav.resolvePosition(0.0, sections))
        assertEquals(1 to 0, ReaderProgressNav.resolvePosition(-0.2, sections))
        assertEquals(1 to 19, ReaderProgressNav.resolvePosition(0.25, sections))
        assertEquals(2 to 30, ReaderProgressNav.resolvePosition(0.625, sections))
        assertEquals(2 to 59, ReaderProgressNav.resolvePosition(1.0, sections))
        assertEquals(2 to 59, ReaderProgressNav.resolvePosition(1.5, sections))
    }

    @Test
    fun resolvePositionHandlesEmptyAndZeroUnitFallbacksSafely() {
        assertNull(ReaderProgressNav.resolvePosition(0.5, emptyList()))

        val zeroUnits = List(4) { i ->
            ReaderProgressNav.SectionSpan(i, 0, 0, isCounted = true)
        }
        assertEquals(2 to 0, ReaderProgressNav.resolvePosition(0.5, zeroUnits))

        val uncountedOnly = listOf(ReaderProgressNav.SectionSpan(4, 100, 3, isCounted = false))
        assertEquals(4 to 0, ReaderProgressNav.resolvePosition(0.5, uncountedOnly))
    }

    @Test
    fun buildSegmentsPreservesShortBooksAndCoalescesLongBooks() {
        val empty = ReaderProgressNav.buildSegments(emptyList())
        assertEquals(1, empty.size)
        assertEquals(0.0, empty[0].startFraction, 0.0001)
        assertEquals(1.0, empty[0].endFraction, 0.0001)

        val shortChapters = List(12) { i ->
            ReaderProgressNav.ChapterSpan(i, "第${i + 1}章", i / 12.0, (i + 1) / 12.0)
        }
        val shortSegs = ReaderProgressNav.buildSegments(shortChapters)
        assertEquals(12, shortSegs.size)
        assertEquals(0.5, shortSegs[0].fillRatio(1.0 / 24.0), 0.001)
        assertEquals(1.0, shortSegs[0].fillRatio(0.5), 0.0001)
        assertEquals(0.0, shortSegs[11].fillRatio(0.5), 0.0001)

        val longChapters = List(120) { i ->
            ReaderProgressNav.ChapterSpan(i, "第${i + 1}章", i / 120.0, (i + 1) / 120.0)
        }
        val longSegs = ReaderProgressNav.buildSegments(longChapters)
        assertEquals(ReaderProgressNav.MAX_VISUAL_SEGMENTS, longSegs.size)
        assertEquals(0.0, longSegs.first().startFraction, 0.0001)
        assertEquals(1.0, longSegs.last().endFraction, 0.0001)
        for (i in 1 until longSegs.size) {
            assertTrue(longSegs[i].startFraction >= longSegs[i - 1].startFraction)
            assertTrue(longSegs[i].endFraction >= longSegs[i].startFraction)
        }
    }

    @Test
    fun parseJumpHandlesPagesPercentagesChaptersFullWidthAndErrors() {
        assertEquals(
            ProgressJumpResolution.Empty,
            ReaderProgressNav.parseJump("   ", ProgressJumpUnit.Page, 360, 12),
        )

        assertEquals(
            ProgressJumpResolution.Page(1, 0.0),
            ReaderProgressNav.parseJump("1", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Page(360, 1.0),
            ReaderProgressNav.parseJump("３６０", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.PageOutOfRange(360)),
            ReaderProgressNav.parseJump("0", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.PageOutOfRange(360)),
            ReaderProgressNav.parseJump("361", ProgressJumpUnit.Page, 360, 12),
        )

        assertEquals(
            ProgressJumpResolution.Percent(45, 0.45),
            ReaderProgressNav.parseJump("45%", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Percent(45, 0.45),
            ReaderProgressNav.parseJump("４５％", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Percent(50, 0.5),
            ReaderProgressNav.parseJump("50", ProgressJumpUnit.Percent, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.PercentOutOfRange),
            ReaderProgressNav.parseJump("101%", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.PercentOutOfRange),
            ReaderProgressNav.parseJump("-5", ProgressJumpUnit.Percent, 360, 12),
        )

        assertEquals(
            ProgressJumpResolution.Chapter(7),
            ReaderProgressNav.parseJump("第8章", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Chapter(11),
            ReaderProgressNav.parseJump("第 12 回", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Chapter(7),
            ReaderProgressNav.parseJump("第８章", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Chapter(2),
            ReaderProgressNav.parseJump("ch 3", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Chapter(11),
            ReaderProgressNav.parseJump("Chapter 12", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.ChapterOutOfRange(12)),
            ReaderProgressNav.parseJump("第13章", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.ChapterOutOfRange(12)),
            ReaderProgressNav.parseJump("第0章", ProgressJumpUnit.Page, 360, 12),
        )
        assertEquals(
            ProgressJumpResolution.Invalid(ProgressJumpError.InvalidFormat),
            ReaderProgressNav.parseJump("hello", ProgressJumpUnit.Page, 360, 12),
        )
    }

    @Test
    fun estimatedPagesAndReturnDirectionRemainConsistentAtBoundaries() {
        assertEquals(1, ReaderProgressNav.totalEstimatedPages(0.0, null))
        assertEquals(2, ReaderProgressNav.totalEstimatedPages(900.0, null))
        assertEquals(4, ReaderProgressNav.totalEstimatedPages(1000.0, 250.0))

        assertEquals(1, ReaderProgressNav.estimatedPage(0.0, 360))
        assertEquals(360, ReaderProgressNav.estimatedPage(1.0, 360))
        assertEquals(1, ReaderProgressNav.estimatedPage(0.5, 1))

        assertEquals(ProgressReturnDirection.Up, ReaderProgressNav.returnDirection(0.2, 0.6))
        assertEquals(ProgressReturnDirection.Up, ReaderProgressNav.returnDirection(0.5, 0.5))
        assertEquals(ProgressReturnDirection.Down, ReaderProgressNav.returnDirection(0.8, 0.3))
    }

    @Test
    fun footerModeCyclesDeterministicallyAndFallsBackToBookPage() {
        assertEquals(ReaderFooterMode.BookPage, ReaderFooterMode.of("unknown"))
        assertEquals(ReaderFooterMode.ChapterRemain, ReaderFooterMode.BookPage.next)
        assertEquals(ReaderFooterMode.BookRemain, ReaderFooterMode.ChapterRemain.next)
        assertEquals(ReaderFooterMode.BookPage, ReaderFooterMode.BookRemain.next)
    }
}
