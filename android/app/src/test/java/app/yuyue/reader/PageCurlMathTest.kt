package app.yuyue.reader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.hypot

class PageCurlMathTest {

    @Test
    fun pageTurnEnumIncludesCurlAndRoundTrips() {
        assertEquals(listOf(PageTurn.SLIDE, PageTurn.COVER, PageTurn.CURL, PageTurn.NONE), PageTurn.entries)
        assertEquals(PageTurn.CURL, PageTurn.of("curl"))
        assertEquals(PageTurn.SLIDE, PageTurn.of("unknown"))
    }

    @Test
    fun cornerClassificationAndEndpointsMatchSpec() {
        val w = 400f
        val h = 800f

        assertEquals(PageCurlCorner.TOP_RIGHT, PageCurlMath.cornerForStartY(120f, h))
        assertEquals(PageCurlCorner.HORIZONTAL, PageCurlMath.cornerForStartY(400f, h))
        assertEquals(PageCurlCorner.BOTTOM_RIGHT, PageCurlMath.cornerForStartY(680f, h))

        val flat = PageCurlMath.solve(w, h, w, h, PageCurlCorner.BOTTOM_RIGHT)
        assertTrue(flat.isFlat)
        assertFalse(flat.isComplete)

        val complete = PageCurlMath.solve(w, h, w - w * PageCurlMath.FULL_TRAVEL_FACTOR, h, PageCurlCorner.BOTTOM_RIGHT)
        assertTrue(complete.isComplete)
        assertFalse(complete.isFlat)
    }

    @Test
    fun diagonalBezierPreservesSpineReflectionAndTopBottomSymmetry() {
        val w = 400f
        val h = 800f

        val diag = PageCurlMath.solve(w, h, 200f, 620f, PageCurlCorner.BOTTOM_RIGHT)
        assertFalse(diag.isFlat)
        assertFalse(diag.isComplete)
        assertFalse(diag.isHorizontal)
        assertTrue("Bottom Bezier base must stay bound to spine", diag.c.x >= -0.01f)
        assertEquals(-1f, diag.reflection.determinant, 1e-4f)

        val reflectedF = diag.reflection.apply(diag.f)
        assertTrue(hypot(reflectedF.x - diag.a.x, reflectedF.y - diag.a.y) < 0.05f)
        val reflectedE = diag.reflection.apply(diag.e)
        assertTrue(hypot(reflectedE.x - diag.e.x, reflectedE.y - diag.e.y) < 0.05f)
        assertTrue(diag.flapDepth > 10f)
        assertTrue(diag.castShadowWidth > 4f)

        // Extreme upward pull stays bound to the left spine.
        val extreme = PageCurlMath.solve(w, h, 40f, 120f, PageCurlCorner.BOTTOM_RIGHT)
        assertTrue(extreme.c.x >= -0.01f)

        // Top-right corner is exact vertical mirror of bottom-right corner.
        val topDiag = PageCurlMath.solve(w, h, 200f, h - 620f, PageCurlCorner.TOP_RIGHT)
        assertEquals(diag.a.x, topDiag.a.x, 1e-3f)
        assertEquals(diag.a.y, h - topDiag.a.y, 1e-3f)
        assertEquals(diag.d.y, h - topDiag.d.y, 1e-3f)
    }

    @Test
    fun horizontalRollTracksFingerOneToOneAndTapArcIsSeamless() {
        val w = 400f
        val h = 800f

        val pt = PageCurlMath.dragTouchPoint(
            startX = 350f,
            currentX = 150f,
            currentY = 400f,
            width = w,
            height = h,
            forward = true,
            corner = PageCurlCorner.HORIZONTAL,
        )
        val horiz = PageCurlMath.solve(w, h, pt.x, pt.y, PageCurlCorner.HORIZONTAL)
        assertTrue(horiz.isHorizontal)
        assertTrue("Fold ridge should track 1:1 with delta", abs(horiz.foldX - 200f) < 0.5f)

        val tapStart = PageCurlMath.tapTouchPoint(0f, w, h)
        val tapMid = PageCurlMath.tapTouchPoint(0.4f, w, h)
        val tapEnd = PageCurlMath.tapTouchPoint(1f, w, h)
        assertTrue(PageCurlMath.solve(w, h, tapStart.x, tapStart.y, PageCurlCorner.BOTTOM_RIGHT).isFlat)
        assertFalse(PageCurlMath.solve(w, h, tapMid.x, tapMid.y, PageCurlCorner.BOTTOM_RIGHT).isHorizontal)
        assertTrue(PageCurlMath.solve(w, h, tapEnd.x, tapEnd.y, PageCurlCorner.BOTTOM_RIGHT).isComplete)
    }

    @Test
    fun twoPageSpreadTurnsRightLeafAroundCenterSpineWithUnmirroredBackPage() {
        val w = 1200f
        val h = 800f
        val spineX = w * 0.5f

        val startPt = PageCurlMath.tapTouchPoint(0f, w, h, twoPage = true)
        assertTrue(PageCurlMath.solve(w, h, startPt.x, startPt.y, PageCurlCorner.BOTTOM_RIGHT, twoPage = true).isFlat)

        val endPt = PageCurlMath.tapTouchPoint(1f, w, h, twoPage = true)
        val complete = PageCurlMath.solve(w, h, endPt.x, endPt.y, PageCurlCorner.BOTTOM_RIGHT, twoPage = true)
        assertTrue(complete.isComplete)
        assertEquals(spineX, complete.foldX, 1e-2f)
        assertEquals(0f, complete.backLeftX, 1e-2f)

        for (p in floatArrayOf(0.08f, 0.25f, 0.50f, 0.72f, 0.90f, 0.98f)) {
            val pt = PageCurlMath.tapTouchPoint(p, w, h, twoPage = true)
            val state = PageCurlMath.solve(w, h, pt.x, pt.y, PageCurlCorner.BOTTOM_RIGHT, twoPage = true)
            assertTrue(state.twoPage)
            assertTrue("Fold ridge must stay right of center spine", state.foldX >= spineX - 0.01f)
            assertTrue("Crease E must stay right of center spine", state.e.x >= spineX - 0.01f)
            if (!state.isHorizontal) {
                assertTrue("Bezier base C must stay right of center spine", state.c.x >= spineX - 0.01f)
            }
            assertEquals(1f, state.backTransform.determinant, 1e-3f)
            val mappedTip = state.backTransform.apply(CurlPt(0f, h))
            assertTrue(hypot(mappedTip.x - state.a.x, mappedTip.y - state.a.y) < 0.05f)
        }

        val nearlyDone = PageCurlMath.solve(w, h, 1f, h, PageCurlCorner.HORIZONTAL, twoPage = true)
        assertTrue(nearlyDone.castShadowWidth < 1f)
        assertTrue(nearlyDone.backLightingOpacity < 0.05f)
        val settled = nearlyDone.backTransform.apply(CurlPt(0f, 0f))
        assertTrue(abs(settled.x) < 1.5f && abs(settled.y) < 0.1f)
    }
}
