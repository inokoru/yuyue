package app.yuyue.reader

import app.yuyue.me.General
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.yuyue_core.LayoutMode

class PagerSettleMathTest {

    @Test
    fun forwardChapterBoundaryResolvesNextSectionEvenWhenSpringUndershoots() {
        // Critically damped spring from page 4 -> 5 stops at ~4.9787f at t=0.32s.
        assertEquals(
            PagerSettleMath.Landing.NextSection,
            PagerSettleMath.resolveLanding(position = 4.9787f, pageCount = 5, hasPrev = true, hasNext = true),
        )
        assertEquals(
            PagerSettleMath.Landing.NextSection,
            PagerSettleMath.resolveLanding(position = 5.0f, pageCount = 5, hasPrev = true, hasNext = true),
        )
    }

    @Test
    fun backwardChapterBoundaryResolvesPreviousSectionEvenWhenSpringUndershoots() {
        assertEquals(
            PagerSettleMath.Landing.PreviousSection,
            PagerSettleMath.resolveLanding(position = -0.9787f, pageCount = 5, hasPrev = true, hasNext = true),
        )
        assertEquals(
            PagerSettleMath.Landing.PreviousSection,
            PagerSettleMath.resolveLanding(position = -1.0f, pageCount = 5, hasPrev = true, hasNext = true),
        )
    }

    @Test
    fun missingNeighboursClampInsideValidPageRange() {
        assertEquals(
            PagerSettleMath.Landing.Page(4),
            PagerSettleMath.resolveLanding(position = 5.0f, pageCount = 5, hasPrev = false, hasNext = false),
        )
        assertEquals(
            PagerSettleMath.Landing.Page(0),
            PagerSettleMath.resolveLanding(position = -1.0f, pageCount = 5, hasPrev = false, hasNext = false),
        )
    }

    @Test
    fun normalPageSettlesStayInsideCurrentSection() {
        assertEquals(
            PagerSettleMath.Landing.Page(2),
            PagerSettleMath.resolveLanding(position = 1.98f, pageCount = 5, hasPrev = true, hasNext = true),
        )
        assertEquals(
            PagerSettleMath.Landing.Page(0),
            PagerSettleMath.resolveLanding(position = 0.02f, pageCount = 1, hasPrev = true, hasNext = true),
        )
    }

    @Test
    fun reopenLastBookDefaultsOnAndOnlyReopensWhenExitedInAvailableBook() {
        assertTrue(General.REOPEN_LAST_DEFAULT)
        assertEquals(
            "book-1",
            General.bookToReopen(reopenLast = General.REOPEN_LAST_DEFAULT, lastBook = "book-1", availableIds = setOf("book-1", "book-2")),
        )
        assertNull(
            General.bookToReopen(reopenLast = true, lastBook = "", availableIds = setOf("book-1")),
        )
        assertNull(
            General.bookToReopen(reopenLast = false, lastBook = "book-1", availableIds = setOf("book-1")),
        )
        assertNull(
            General.bookToReopen(reopenLast = true, lastBook = "deleted-book", availableIds = setOf("book-1")),
        )
    }

    @Test
    fun paginatedModeIgnoresSpuriousChildDisallowInterceptWhenIdle() {
        assertFalse(
            PagerTouchPolicy.shouldYieldHorizontalToWebView(
                hasTextSelection = false,
                isDraggingMark = false,
                actionModeInTouch = false,
                overScrollableTable = false,
            ),
        )
        assertFalse(
            PagerTouchPolicy.shouldAllowChildDisallowIntercept(
                mode = LayoutMode.PAGINATED,
                disallowIntercept = true,
                shouldYieldHorizontal = false,
            ),
        )
        // Releasing disallow-intercept is always allowed.
        assertTrue(
            PagerTouchPolicy.shouldAllowChildDisallowIntercept(
                mode = LayoutMode.PAGINATED,
                disallowIntercept = false,
                shouldYieldHorizontal = false,
            ),
        )
    }

    @Test
    fun paginatedModeYieldsHorizontalTouchForSelectionMarkDragActionModeOrTable() {
        assertTrue(PagerTouchPolicy.shouldYieldHorizontalToWebView(hasTextSelection = true, isDraggingMark = false, actionModeInTouch = false, overScrollableTable = false))
        assertTrue(PagerTouchPolicy.shouldYieldHorizontalToWebView(hasTextSelection = false, isDraggingMark = true, actionModeInTouch = false, overScrollableTable = false))
        assertTrue(PagerTouchPolicy.shouldYieldHorizontalToWebView(hasTextSelection = false, isDraggingMark = false, actionModeInTouch = true, overScrollableTable = false))
        assertTrue(PagerTouchPolicy.shouldYieldHorizontalToWebView(hasTextSelection = false, isDraggingMark = false, actionModeInTouch = false, overScrollableTable = true))
        assertTrue(
            PagerTouchPolicy.shouldAllowChildDisallowIntercept(
                mode = LayoutMode.PAGINATED,
                disallowIntercept = true,
                shouldYieldHorizontal = true,
            ),
        )
    }

    @Test
    fun scrolledModeAlwaysAllowsChildDisallowIntercept() {
        assertTrue(
            PagerTouchPolicy.shouldAllowChildDisallowIntercept(
                mode = LayoutMode.SCROLLED,
                disallowIntercept = true,
                shouldYieldHorizontal = false,
            ),
        )
    }

    @Test
    fun resumeReconcilesStaleSelectionAndMarkDragFlags() {
        assertEquals(
            PagerTouchPolicy.ReconciledFlags(keepTextSelection = false, keepMarkDrag = false),
            PagerTouchPolicy.reconcileWebViewFlags(hasActiveSelection = false, isDraggingMark = false),
        )
        assertEquals(
            PagerTouchPolicy.ReconciledFlags(keepTextSelection = true, keepMarkDrag = false),
            PagerTouchPolicy.reconcileWebViewFlags(hasActiveSelection = true, isDraggingMark = false),
        )
        assertEquals(
            PagerTouchPolicy.ReconciledFlags(keepTextSelection = false, keepMarkDrag = true),
            PagerTouchPolicy.reconcileWebViewFlags(hasActiveSelection = false, isDraggingMark = true),
        )
    }

    @Test
    fun cancelPositionClampsNonFiniteAndOutOfRangeValues() {
        assertEquals(2f, PagerTouchPolicy.resolveCancelPosition(startPosition = 2.0f, currentPage = 0, pageCount = 5))
        assertEquals(3f, PagerTouchPolicy.resolveCancelPosition(startPosition = Float.NaN, currentPage = 3, pageCount = 5))
        assertEquals(4f, PagerTouchPolicy.resolveCancelPosition(startPosition = Float.POSITIVE_INFINITY, currentPage = 9, pageCount = 5))
        assertEquals(0f, PagerTouchPolicy.resolveCancelPosition(startPosition = -2f, currentPage = 1, pageCount = 5))
    }

    @Test
    fun instantTurnHoldsForRasterOnlyInPaginatedInstantEInkModeWithLiveViewport() {
        assertTrue(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = true,
                einkMode = true,
                width = 1264,
                height = 1680,
                curtainVisible = false,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = true,
                einkMode = false,
                width = 1264,
                height = 1680,
                curtainVisible = false,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = false,
                einkMode = true,
                width = 1264,
                height = 1680,
                curtainVisible = false,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.SCROLLED,
                instantTurn = true,
                einkMode = true,
                width = 1264,
                height = 1680,
                curtainVisible = false,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = true,
                einkMode = true,
                width = 0,
                height = 1680,
                curtainVisible = false,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = true,
                einkMode = true,
                width = 1264,
                height = 1680,
                curtainVisible = true,
                overlayActive = false,
            ),
        )
        assertFalse(
            InstantTurnPolicy.shouldHoldForRaster(
                mode = LayoutMode.PAGINATED,
                instantTurn = true,
                einkMode = true,
                width = 1264,
                height = 1680,
                curtainVisible = false,
                overlayActive = true,
            ),
        )
    }

    @Test
    fun instantSwipeResolvesHorizontalLtrAndVerticalRtlDirectionsWithoutSliding() {
        // Horizontal LTR: swipe left (dx < 0) goes forward (+1), swipe right (dx > 0) goes back (-1).
        assertEquals(1, InstantTurnPolicy.resolveInstantSwipeStep(dx = -200f, velocityX = 0f, width = 1000, minFlingVelocity = 150, isVertical = false))
        assertEquals(-1, InstantTurnPolicy.resolveInstantSwipeStep(dx = 200f, velocityX = 0f, width = 1000, minFlingVelocity = 150, isVertical = false))
        // Vertical RTL: swipe right (dx > 0) goes forward (+1), swipe left (dx < 0) goes back (-1).
        assertEquals(1, InstantTurnPolicy.resolveInstantSwipeStep(dx = 200f, velocityX = 0f, width = 1000, minFlingVelocity = 150, isVertical = true))
        assertEquals(-1, InstantTurnPolicy.resolveInstantSwipeStep(dx = -200f, velocityX = 0f, width = 1000, minFlingVelocity = 150, isVertical = true))
        // Fast fling commits even on short drag distance.
        assertEquals(1, InstantTurnPolicy.resolveInstantSwipeStep(dx = -30f, velocityX = -500f, width = 1000, minFlingVelocity = 150, isVertical = false))
        assertEquals(-1, InstantTurnPolicy.resolveInstantSwipeStep(dx = 30f, velocityX = 500f, width = 1000, minFlingVelocity = 150, isVertical = false))
        // Small accidental nudge below both drag and fling thresholds does not turn.
        assertEquals(0, InstantTurnPolicy.resolveInstantSwipeStep(dx = -80f, velocityX = -100f, width = 1000, minFlingVelocity = 150, isVertical = false))
        assertEquals(0, InstantTurnPolicy.resolveInstantSwipeStep(dx = -200f, velocityX = -500f, width = 0, minFlingVelocity = 150, isVertical = false))
    }

    @Test
    fun openReadinessRequiresPositiveWidthHeightAndWindowAttachment() {
        assertTrue(OpenReadinessPolicy.canOpenNow(width = 1080, height = 2400, attached = true))
        assertFalse(OpenReadinessPolicy.canOpenNow(width = 0, height = 2400, attached = true))
        assertFalse(OpenReadinessPolicy.canOpenNow(width = 1080, height = 0, attached = true))
        assertFalse(OpenReadinessPolicy.canOpenNow(width = 1080, height = 2400, attached = false))
        assertFalse(OpenReadinessPolicy.canOpenNow(width = 0, height = 0, attached = false))
    }

    @Test
    fun stalledLoadPolicyCapsCacheBypassRetries() {
        assertTrue(StalledLoadPolicy.shouldRetry(0))
        assertFalse(StalledLoadPolicy.shouldRetry(1))
        assertFalse(StalledLoadPolicy.shouldRetry(3))
    }

    @Test
    fun settleSpringReachesExactTargetMonotonicallyWithoutEndSnap() {
        val cases = listOf(
            Triple(0f, 1f, 0f),       // Slide forward tap
            Triple(1f, 0f, 0f),       // Slide backward tap
            Triple(2.3f, 3f, 4.5f),   // Slide forward fling
            Triple(2.7f, 2f, -6.0f),  // Slide backward fling
            Triple(0f, 1f, 0f),       // Cover forward tap
            Triple(0.38f, 1f, 3.2f),  // Cover forward release
            Triple(0.22f, 0f, -2.5f), // Cover cancel release
        )
        for ((start, target, vel) in cases) {
            val spring = PagerSettleMath.createSpring(start = start, target = target, initialVelocity = vel)
            assertEquals("start mismatch", start, spring.sample(0f), 1e-5f)
            assertEquals("end must land at exact target with zero snap", target, spring.sample(spring.totalSec), 1e-6f)
            val forward = target > start
            var prev = spring.sample(0f)
            val steps = 80
            for (i in 1..steps) {
                val t = spring.totalSec * i / steps
                val cur = spring.sample(t)
                if (forward) {
                    assertTrue("must move monotonically forward ($prev -> $cur)", cur >= prev - 1e-5f)
                    assertTrue("must not overshoot target ($cur > $target)", cur <= target + 1e-5f)
                } else {
                    assertTrue("must move monotonically backward ($prev -> $cur)", cur <= prev + 1e-5f)
                    assertTrue("must not overshoot target ($cur < $target)", cur >= target - 1e-5f)
                }
                prev = cur
            }
            // Penultimate sample (98% of duration) must already be very close to target (no sudden alignment snap).
            val nearEndGap = kotlin.math.abs(target - spring.sample(spring.totalSec * 0.98f))
            assertTrue("near-end gap too large: $nearEndGap", nearEndGap < 0.006f)
        }
    }
}
