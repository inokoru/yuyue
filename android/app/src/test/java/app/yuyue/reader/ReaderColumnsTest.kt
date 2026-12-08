package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.LayoutMode

class ReaderColumnsTest {

    @Test
    fun landscapeTabletsUseTwoColumns() {
        // 8.8" compact tablet (e.g. Legion Y700: 853 x 533 dp)
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(853.0, 533.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        // 11" tablet landscape (960 x 600 dp, 1024 x 640 dp)
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(960.0, 600.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(1024.0, 640.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        // 12.4"-14" tablet landscape (1280 x 800 dp)
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(1280.0, 800.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
    }

    @Test
    fun unfoldedBookFoldablesUseTwoColumnsInBothOrientations() {
        // Galaxy Z Fold unfolded (portrait 690 x 820 dp & landscape 820 x 690 dp)
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(690.0, 820.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(820.0, 690.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        // Pixel Fold / Find N / Magic V unfolded
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(760.0, 800.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
        assertEquals(2u.toUByte(), ReaderColumns.columnCount(782.0, 726.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED))
    }

    @Test
    fun phonesPortraitTabletsAndHalfSplitStaySingleColumn() {
        // Portrait & landscape phones
        assertFalse(ReaderColumns.canUseTwoColumns(393.0, 852.0))
        assertFalse(ReaderColumns.canUseTwoColumns(852.0, 393.0))
        assertFalse(ReaderColumns.canUseTwoColumns(915.0, 412.0))

        // Portrait tablets (8.8", 11", 13")
        assertFalse(ReaderColumns.canUseTwoColumns(533.0, 853.0))
        assertFalse(ReaderColumns.canUseTwoColumns(640.0, 1024.0))
        assertFalse(ReaderColumns.canUseTwoColumns(800.0, 1280.0))
        assertFalse(ReaderColumns.canUseTwoColumns(960.0, 1280.0))

        // 50/50 split-screen halves on large tablets
        assertFalse(ReaderColumns.canUseTwoColumns(640.0, 800.0))
        assertFalse(ReaderColumns.canUseTwoColumns(700.0, 900.0))
    }

    @Test
    fun userPreferencePodcastAndScrolledForceSingleColumn() {
        assertEquals(1u.toUByte(), ReaderColumns.columnCount(1024.0, 640.0, prefersTwoColumns = false, chat = false, mode = LayoutMode.PAGINATED))
        assertEquals(1u.toUByte(), ReaderColumns.columnCount(1024.0, 640.0, prefersTwoColumns = true, chat = true, mode = LayoutMode.PAGINATED))
        assertEquals(1u.toUByte(), ReaderColumns.columnCount(1024.0, 640.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.SCROLLED))
        assertEquals(1u.toUByte(), ReaderColumns.columnCount(1024.0, 640.0, prefersTwoColumns = true, chat = false, mode = LayoutMode.PAGINATED, vertical = true))
    }

    @Test
    fun tapTurnZoneMirrorsHorizontalSidesInRtlVerticalMode() {
        assertEquals(TapTurnAction.PREV, TapTurnZone.HORIZONTAL.action(100.0, 1000.0, 1000.0, 2000.0, rtl = false))
        assertEquals(TapTurnAction.NEXT, TapTurnZone.HORIZONTAL.action(900.0, 1000.0, 1000.0, 2000.0, rtl = false))
        assertEquals(TapTurnAction.NEXT, TapTurnZone.HORIZONTAL.action(100.0, 1000.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.PREV, TapTurnZone.HORIZONTAL.action(900.0, 1000.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.MENU, TapTurnZone.HORIZONTAL.action(500.0, 1000.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.NEXT, TapTurnZone.BOTH.action(100.0, 1000.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.PREV, TapTurnZone.BOTH.action(900.0, 1000.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.PREV, TapTurnZone.BOTH.action(500.0, 200.0, 1000.0, 2000.0, rtl = true))
        assertEquals(TapTurnAction.NEXT, TapTurnZone.BOTH.action(500.0, 1800.0, 1000.0, 2000.0, rtl = true))
    }

    @Test
    fun sideMarginBalancesLineLengthInSingleAndDualColumn() {
        // Phone single column keeps 24 dp minimum
        assertEquals(24.0, ReaderColumns.sideMargin(393.0, 18.0, 1u), 1e-6)
        // Wide single column caps line length around 34 em
        assertEquals(206.0, ReaderColumns.sideMargin(1024.0, 18.0, 1u), 1e-6)

        // Unfolded foldable (720 dp): 24 dp outer / 48 dp gutter -> 312 dp per column
        assertEquals(24.0, ReaderColumns.sideMargin(720.0, 18.0, 2u), 1e-6)
        // 11" landscape tablet (960 dp): 32 dp outer / 64 dp gutter -> 416 dp per column
        assertEquals(32.0, ReaderColumns.sideMargin(960.0, 18.0, 2u), 1e-6)
        // 11" landscape tablet (1024 dp): 40 dp outer / 80 dp gutter -> 432 dp per column
        assertEquals(40.0, ReaderColumns.sideMargin(1024.0, 18.0, 2u), 1e-6)
        // 13" landscape tablet (1280 dp): caps each column at ~31 em (558 dp) -> 41 dp outer
        val m1280 = ReaderColumns.sideMargin(1280.0, 18.0, 2u)
        assertEquals(41.0, m1280, 1e-6)
        val colWidth = 1280.0 / 2.0 - 2.0 * m1280
        assertTrue(colWidth <= 18.0 * 31.0 + 1.0)
    }

    @Test
    fun bodyWidthControlsSideMarginOnPhoneTabletAndSpread() {
        // Phone (360 dp, 23 px font): 窄 = 12 dp, 适中 = 24 dp, 宽 = 36 dp
        assertEquals(12.0, ReaderColumns.sideMargin(360.0, 23.0, 1u, bodyWidth = 1.0), 1e-6)
        assertEquals(24.0, ReaderColumns.sideMargin(360.0, 23.0, 1u, bodyWidth = 0.5), 1e-6)
        assertEquals(36.0, ReaderColumns.sideMargin(360.0, 23.0, 1u, bodyWidth = 0.0), 1e-6)

        // Wide single column (1024 dp, 18 px): 窄 < 适中 < 宽
        val narrow1 = ReaderColumns.sideMargin(1024.0, 18.0, 1u, bodyWidth = 1.0)
        val medium1 = ReaderColumns.sideMargin(1024.0, 18.0, 1u, bodyWidth = 0.5)
        val wide1 = ReaderColumns.sideMargin(1024.0, 18.0, 1u, bodyWidth = 0.0)
        assertEquals(24.0, narrow1, 1e-6)
        assertEquals(206.0, medium1, 1e-6)
        assertEquals(278.0, wide1, 1e-6)
        assertTrue(narrow1 < medium1 && medium1 < wide1)

        // Dual column spread (1280 dp, 18 px): 窄 < 适中 < 宽, gutter stays >= 32 dp
        val narrow2 = ReaderColumns.sideMargin(1280.0, 18.0, 2u, bodyWidth = 1.0)
        val medium2 = ReaderColumns.sideMargin(1280.0, 18.0, 2u, bodyWidth = 0.5)
        val wide2 = ReaderColumns.sideMargin(1280.0, 18.0, 2u, bodyWidth = 0.0)
        assertEquals(28.0, narrow2, 1e-6)
        assertEquals(41.0, medium2, 1e-6)
        assertEquals(104.0, wide2, 1e-6)
        assertTrue(narrow2 < medium2 && medium2 < wide2)
        assertTrue(ReaderColumns.sideMargin(720.0, 18.0, 2u, bodyWidth = 1.0) >= 16.0)
    }
}
