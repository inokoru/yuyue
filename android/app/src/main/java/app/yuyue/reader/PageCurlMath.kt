package app.yuyue.reader

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** Which corner or edge drives the realistic page-curl trajectory. */
enum class PageCurlCorner {
    /** Bottom-right corner `(W, H)` lifts up-left. */
    BOTTOM_RIGHT,
    /** Top-right corner `(W, 0)` lifts down-left. */
    TOP_RIGHT,
    /** Pure vertical-cylinder horizontal roll across `[0, W]`. */
    HORIZONTAL,
}

data class CurlPt(val x: Float, val y: Float)

/** 2D affine matrix `[a, c, tx; b, d, ty; 0, 0, 1]` matching `android.graphics.Matrix`. */
data class CurlTransform(
    val a: Float,
    val b: Float,
    val c: Float,
    val d: Float,
    val tx: Float,
    val ty: Float,
) {
    fun apply(p: CurlPt): CurlPt = CurlPt(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)
    val determinant: Float get() = a * d - b * c

    fun toMatrixValues(out: FloatArray) {
        out[0] = a; out[1] = c; out[2] = tx
        out[3] = b; out[4] = d; out[5] = ty
        out[6] = 0f; out[7] = 0f; out[8] = 1f
    }

    companion object {
        val IDENTITY = CurlTransform(1f, 0f, 0f, 1f, 0f, 0f)
    }
}

/**
 * Pure geometric solution for a single frame of Bezier/cylindrical page curl in top-left origin
 * coordinates `(0, 0) .. (width, height)`. Mirrors `apple/Yuyue/Reader/PageCurl.swift`.
 */
data class PageCurlState(
    val width: Float,
    val height: Float,
    val corner: PageCurlCorner,
    val isFlat: Boolean,
    val isComplete: Boolean,
    val isHorizontal: Boolean,
    val progress: Float,
    val a: CurlPt,
    val b: CurlPt,
    val c: CurlPt,
    val d: CurlPt,
    val e: CurlPt,
    val f: CurlPt,
    val g: CurlPt,
    val h: CurlPt,
    val i: CurlPt,
    val j: CurlPt,
    val k: CurlPt,
    val foldX: Float,
    val backLeftX: Float,
    val normalX: Float,
    val normalY: Float,
    val ridgeAnchor: CurlPt,
    val flapDepth: Float,
    val castShadowWidth: Float,
    val frontEdgeShadowWidth: Float,
    val reflection: CurlTransform,
    val twoPage: Boolean = false,
    val backTransform: CurlTransform = reflection,
    val backLightingOpacity: Float = 1f,
)

/** Pure Kotlin page-curl solver (zero Android dependencies for fast JVM unit tests). */
object PageCurlMath {
    /** Horizontal travel `u = W - ax` at which `foldX = W - 0.625 * u` reaches `0`. */
    const val FULL_TRAVEL_FACTOR: Float = 1.6f
    /** Horizontal travel for two-page spread where right corner `(W, H)` lands on left edge `(0, H)`. */
    const val SPREAD_TRAVEL_FACTOR: Float = 1.0f
    /** Fold-ridge multiplier matching Bezier peak `d.x = W - 0.625 * u` as `v -> 0+`. */
    const val FOLD_RIDGE_FACTOR: Float = 0.625f
    /** Below this vertical lift (in px/dp-equivalent ratio), switch smoothly to vertical cylinder. */
    const val HORIZONTAL_THRESHOLD_RATIO: Float = 0.015f

    fun travelFactor(twoPage: Boolean): Float = if (twoPage) SPREAD_TRAVEL_FACTOR else FULL_TRAVEL_FACTOR

    fun cornerForStartY(startY: Float, height: Float): PageCurlCorner {
        if (height <= 0f) return PageCurlCorner.HORIZONTAL
        val ratio = startY / height
        return when {
            ratio < 0.36f -> PageCurlCorner.TOP_RIGHT
            ratio > 0.64f -> PageCurlCorner.BOTTOM_RIGHT
            else -> PageCurlCorner.HORIZONTAL
        }
    }

    /** Graceful natural corner-curl sweep for tap / volume-key page turns (`progress` in `0..1`). */
    fun tapTouchPoint(progress: Float, width: Float, height: Float, twoPage: Boolean = false): CurlPt {
        val p = progress.coerceIn(0f, 1f)
        if (twoPage) {
            val u = width * SPREAD_TRAVEL_FACTOR * p
            val ax = width - u
            val maxLift = min(height * 0.20f, (width * 0.5f) * 0.36f)
            val v = sin(p * Math.PI).toFloat() * maxLift
            return CurlPt(ax, height - v)
        }
        val u = width * FULL_TRAVEL_FACTOR * p
        val ax = width - u
        val liftPhase = min(1f, p / 0.78f)
        val maxLift = min(height * 0.22f, width * 0.34f)
        val v = sin(liftPhase * Math.PI).toFloat() * maxLift
        return CurlPt(ax, height - v)
    }

    /** Converts an active finger drag into `(touchX, touchY)` in top-left page coordinates. */
    fun dragTouchPoint(
        startX: Float,
        currentX: Float,
        currentY: Float,
        width: Float,
        height: Float,
        forward: Boolean,
        corner: PageCurlCorner,
        twoPage: Boolean = false,
    ): CurlPt {
        if (width <= 0f || height <= 0f) return CurlPt(width, height)
        val rawDelta = if (forward) (startX - currentX) else (currentX - startX)
        val progress = (rawDelta / width).coerceIn(0f, 1f)
        val curlFraction = if (forward) progress else (1f - progress)
        val ax = width - width * travelFactor(twoPage) * curlFraction
        val ay = when (corner) {
            PageCurlCorner.HORIZONTAL -> height
            PageCurlCorner.BOTTOM_RIGHT -> currentY.coerceIn(height * 0.12f, height)
            PageCurlCorner.TOP_RIGHT -> currentY.coerceIn(0f, height * 0.88f)
        }
        return CurlPt(ax, ay)
    }

    fun solve(
        width: Float,
        height: Float,
        touchX: Float,
        touchY: Float,
        corner: PageCurlCorner,
        twoPage: Boolean = false,
    ): PageCurlState {
        if (width <= 1f || height <= 1f) {
            return emptyState(max(0f, width), max(0f, height), corner, complete = false, twoPage = twoPage)
        }

        val spineX = if (twoPage) width * 0.5f else 0f
        val maxU = width * travelFactor(twoPage)
        val u = (width - touchX).coerceIn(0f, maxU)
        val progress = (u / maxU).coerceIn(0f, 1f)

        if (u <= 0.5f) return emptyState(width, height, corner, complete = false, twoPage = twoPage)
        if (u >= maxU - 0.5f) return emptyState(width, height, corner, complete = true, twoPage = twoPage)

        if (corner == PageCurlCorner.HORIZONTAL) {
            return solveHorizontal(width, height, u, progress, corner, twoPage)
        }

        val flipY = corner == PageCurlCorner.TOP_RIGHT
        val localY = if (flipY) (height - touchY) else touchY
        val rawV = (height - localY).coerceIn(0f, height * 0.90f)

        // Spine-bound circle constraint:
        // - Single page (`spine = 0`): keeps `c.x >= 0` while `u < 4/3 * W`.
        // - Two-page spread (`spine = W / 2`): radius-`S` semicircle around `(S, H)` (`u^2 + v^2 <= W * u`),
        //   guaranteeing `e.x >= S` and keeping the turning leaf bound to the center book spine.
        val spineLimit = if (twoPage) width else (4f / 3f) * width
        val maxV = if (u < spineLimit) sqrt(max(0f, u * (spineLimit - u))) * 0.96f else 0f
        val v = min(rawV, maxV)

        // Only switch to the vertical-cylinder limit when the curl is virtually horizontal
        // so tap turns never snap between a full-height vertical strip and a corner curl at endpoints.
        if (v < 0.5f || (u > 40f && v / u < 0.0025f)) {
            return solveHorizontal(width, height, u, progress, corner, twoPage)
        }

        val f = CurlPt(width, height)
        val a = CurlPt(width - u, height - v)
        val g = CurlPt((a.x + f.x) * 0.5f, (a.y + f.y) * 0.5f)

        val dxFG = max(0.25f, f.x - g.x)
        val dyFG = max(0.25f, f.y - g.y)
        val rawEX = g.x - (dyFG * dyFG) / dxFG
        val e = CurlPt(if (twoPage) max(spineX, rawEX) else rawEX, f.y)
        val h = CurlPt(f.x, g.y - (dxFG * dxFG) / dyFG)

        val edgeSpan = max(0.5f, f.x - e.x)
        val lambda = if (twoPage) min(0.5f, max(0f, e.x - spineX) / edgeSpan) else 0.5f
        val c = CurlPt(e.x - edgeSpan * lambda, f.y)
        val j = CurlPt(f.x, h.y - (f.y - h.y) * lambda)

        val b: CurlPt
        val k: CurlPt
        val d: CurlPt
        val i: CurlPt
        if (lambda <= 0.002f) {
            b = e
            k = h
            d = e
            i = h
        } else {
            b = intersect(a, e, c, j) ?: CurlPt((a.x + e.x) * 0.5f, (a.y + e.y) * 0.5f)
            k = intersect(a, h, c, j) ?: CurlPt((a.x + h.x) * 0.5f, (a.y + h.y) * 0.5f)
            d = CurlPt((c.x + 2f * e.x + b.x) * 0.25f, (c.y + 2f * e.y + b.y) * 0.25f)
            i = CurlPt((j.x + 2f * h.x + k.x) * 0.25f, (j.y + 2f * h.y + k.y) * 0.25f)
        }

        fun mapPt(pt: CurlPt): CurlPt = if (flipY) CurlPt(pt.x, height - pt.y) else pt

        val ma = mapPt(a); val mb = mapPt(b); val mc = mapPt(c); val md = mapPt(d)
        val me = mapPt(e); val mf = mapPt(f); val mg = mapPt(g); val mh = mapPt(h)
        val mi = mapPt(i); val mj = mapPt(j); val mk = mapPt(k)

        val distFA = hypot(mf.x - ma.x, mf.y - ma.y)
        val nx = if (distFA > 0.001f) (mf.x - ma.x) / distFA else 1f
        val ny = if (distFA > 0.001f) (mf.y - ma.y) / distFA else 0f

        val reflection = makeReflection(mg, nx, ny)
        val backTransform = if (twoPage) composeWithSpineMirror(reflection, width) else reflection
        val ridgeAnchor = projectCenterOntoLine(md, nx, ny, width, height)
        val flapDepth = max(4f, (md.x - ma.x) * nx + (md.y - ma.y) * ny)

        val bell = sin(progress * Math.PI).toFloat()
        val refW = if (twoPage) width * 0.5f else width
        val maxCast = refW * 0.145f
        val maxEdge = refW * 0.046f
        val castShadowWidth = if (twoPage) {
            (flapDepth * 0.42f).coerceIn(refW * 0.025f, maxCast) * bell
        } else {
            (flapDepth * 0.42f).coerceIn(width * 0.036f, maxCast) * (0.45f + 0.55f * bell)
        }
        val frontEdgeShadowWidth = if (twoPage) {
            (flapDepth * 0.16f).coerceIn(refW * 0.012f, maxEdge) * bell
        } else {
            (flapDepth * 0.16f).coerceIn(width * 0.015f, maxEdge) * (0.40f + 0.60f * bell)
        }
        val backLightingOpacity = if (twoPage) min(1f, bell * 1.45f) else 1f

        return PageCurlState(
            width = width,
            height = height,
            corner = corner,
            isFlat = false,
            isComplete = false,
            isHorizontal = false,
            progress = progress,
            a = ma, b = mb, c = mc, d = md, e = me, f = mf, g = mg, h = mh, i = mi, j = mj, k = mk,
            foldX = md.x,
            backLeftX = ma.x,
            normalX = nx,
            normalY = ny,
            ridgeAnchor = ridgeAnchor,
            flapDepth = flapDepth,
            castShadowWidth = castShadowWidth,
            frontEdgeShadowWidth = frontEdgeShadowWidth,
            reflection = reflection,
            twoPage = twoPage,
            backTransform = backTransform,
            backLightingOpacity = backLightingOpacity,
        )
    }

    private fun solveHorizontal(
        width: Float,
        height: Float,
        u: Float,
        progress: Float,
        corner: PageCurlCorner,
        twoPage: Boolean,
    ): PageCurlState {
        val axisX = width - 0.5f * u
        val backLeftX = width - u
        val foldX = if (twoPage) {
            val spineX = width * 0.5f
            val deltaC = min(0.25f * u, max(0f, axisX - spineX))
            (axisX - 0.5f * deltaC).coerceIn(spineX, width)
        } else {
            (width - FOLD_RIDGE_FACTOR * u).coerceIn(0f, width)
        }
        val reflection = makeReflection(CurlPt(axisX, height * 0.5f), 1f, 0f)
        val backTransform = if (twoPage) composeWithSpineMirror(reflection, width) else reflection
        val flapDepth = max(4f, foldX - backLeftX)
        val bell = sin(progress * Math.PI).toFloat()
        val refW = if (twoPage) width * 0.5f else width
        val maxCast = refW * 0.135f
        val maxEdge = refW * 0.042f
        val castShadowWidth = if (twoPage) {
            (flapDepth * 0.42f).coerceIn(refW * 0.025f, maxCast) * bell
        } else {
            (flapDepth * 0.42f).coerceIn(width * 0.036f, maxCast) * (0.45f + 0.55f * bell)
        }
        val frontEdgeShadowWidth = if (twoPage) {
            (flapDepth * 0.16f).coerceIn(refW * 0.012f, maxEdge) * bell
        } else {
            (flapDepth * 0.16f).coerceIn(width * 0.015f, maxEdge) * (0.40f + 0.60f * bell)
        }
        val backLightingOpacity = if (twoPage) min(1f, bell * 1.45f) else 1f
        val z = CurlPt(0f, 0f)

        return PageCurlState(
            width = width,
            height = height,
            corner = corner,
            isFlat = false,
            isComplete = false,
            isHorizontal = true,
            progress = progress,
            a = CurlPt(backLeftX, height),
            b = z, c = z,
            d = CurlPt(foldX, height),
            e = CurlPt(axisX, height),
            f = CurlPt(width, height),
            g = CurlPt(axisX, height * 0.5f),
            h = CurlPt(axisX, 0f),
            i = CurlPt(foldX, 0f),
            j = z, k = z,
            foldX = foldX,
            backLeftX = backLeftX,
            normalX = 1f,
            normalY = 0f,
            ridgeAnchor = CurlPt(foldX, height * 0.5f),
            flapDepth = flapDepth,
            castShadowWidth = castShadowWidth,
            frontEdgeShadowWidth = frontEdgeShadowWidth,
            reflection = reflection,
            twoPage = twoPage,
            backTransform = backTransform,
            backLightingOpacity = backLightingOpacity,
        )
    }

    private fun emptyState(
        width: Float,
        height: Float,
        corner: PageCurlCorner,
        complete: Boolean,
        twoPage: Boolean,
    ): PageCurlState {
        val edgeX = if (complete) (if (twoPage) width * 0.5f else 0f) else width
        val backLeft = if (complete) 0f else width
        val z = CurlPt(0f, 0f)
        return PageCurlState(
            width = width,
            height = height,
            corner = corner,
            isFlat = !complete,
            isComplete = complete,
            isHorizontal = true,
            progress = if (complete) 1f else 0f,
            a = CurlPt(backLeft, height),
            b = z, c = z, d = CurlPt(edgeX, height), e = z,
            f = CurlPt(width, height),
            g = z, h = z, i = CurlPt(edgeX, 0f), j = z, k = z,
            foldX = edgeX,
            backLeftX = backLeft,
            normalX = 1f,
            normalY = 0f,
            ridgeAnchor = CurlPt(edgeX, height * 0.5f),
            flapDepth = 0f,
            castShadowWidth = 0f,
            frontEdgeShadowWidth = 0f,
            reflection = CurlTransform.IDENTITY,
            twoPage = twoPage,
            backTransform = CurlTransform.IDENTITY,
            backLightingOpacity = 0f,
        )
    }

    fun composeWithSpineMirror(reflection: CurlTransform, width: Float): CurlTransform = CurlTransform(
        a = -reflection.a,
        b = -reflection.b,
        c = reflection.c,
        d = reflection.d,
        tx = reflection.a * width + reflection.tx,
        ty = reflection.b * width + reflection.ty,
    )

    fun makeReflection(point: CurlPt, nx: Float, ny: Float): CurlTransform {
        val dot = point.x * nx + point.y * ny
        val a = 1f - 2f * nx * nx
        val b = -2f * nx * ny
        val d = 1f - 2f * ny * ny
        return CurlTransform(a = a, b = b, c = b, d = d, tx = 2f * dot * nx, ty = 2f * dot * ny)
    }

    fun intersect(p1: CurlPt, p2: CurlPt, p3: CurlPt, p4: CurlPt): CurlPt? {
        val a1 = p2.y - p1.y
        val b1 = p1.x - p2.x
        val c1 = a1 * p1.x + b1 * p1.y

        val a2 = p4.y - p3.y
        val b2 = p3.x - p4.x
        val c2 = a2 * p3.x + b2 * p3.y

        val det = a1 * b2 - a2 * b1
        if (abs(det) <= 1e-5f) return null
        return CurlPt((b2 * c1 - b1 * c2) / det, (a1 * c2 - a2 * c1) / det)
    }

    private fun projectCenterOntoLine(
        point: CurlPt,
        nx: Float,
        ny: Float,
        width: Float,
        height: Float,
    ): CurlPt {
        val cx = width * 0.5f
        val cy = height * 0.5f
        val tx = -ny
        val ty = nx
        val proj = (cx - point.x) * tx + (cy - point.y) * ty
        return CurlPt(point.x + proj * tx, point.y + proj * ty)
    }
}
