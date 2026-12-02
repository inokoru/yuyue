package app.yuyue.reader

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.view.View
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Hardware-accelerated realistic page-curl overlay for Android (`PageTurn.CURL`).
 *
 * Uses `Canvas.clipOutPath` + `clipPath` + rigid reflection matrix + multi-layer linear gradients
 * (cast drop shadow on revealed page, soft lifted-lip shadow on front page, cylindrical specular
 * highlight & crease shadow on the curled-back underside) driven by `PageCurlMath`.
 */
class PageCurlView(context: Context) : View(context) {
    private var curlBitmap: Bitmap? = null
    private var underBitmap: Bitmap? = null
    private var backBitmap: Bitmap? = null
    private var hasSpreadBackBitmap: Boolean = false
    private var state: PageCurlState? = null
    private var paperBackground: Int = Color.WHITE
    private var isDarkPaper: Boolean = false

    private val pathA = Path()
    private val pathBack = Path()
    private val edgeStripPath = Path()
    private val reflectionMatrix = Matrix()
    private val matrixValues = FloatArray(9)

    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val paperFrontPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val backBasePaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val backContentPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val underShadowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val frontEdgeShadowPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val backLightingPaint = Paint(Paint.ANTI_ALIAS_FLAG)

    private var castColors = intArrayOf(0x4D000000, 0x24000000, 0x0A000000, 0x00000000)
    private val castStops = floatArrayOf(0f, 0.28f, 0.65f, 1f)

    private var edgeColors = intArrayOf(0x26000000, 0x0D000000, 0x00000000)
    private val edgeStops = floatArrayOf(0f, 0.45f, 1f)

    private var lightingColors = intArrayOf(
        0x38000000, 0x0D000000, 0x52FFFFFF, 0x00000000, 0x0D000000, 0x21000000,
    )
    private val lightingStops = floatArrayOf(0f, 0.14f, 0.33f, 0.62f, 0.90f, 1f)

    init {
        visibility = GONE
        isClickable = false
        isFocusable = false
    }

    fun configure(
        curlBitmap: Bitmap?,
        underBitmap: Bitmap?,
        paperBackground: Int,
        backBitmap: Bitmap? = null,
        twoPage: Boolean = false,
    ) {
        this.curlBitmap = curlBitmap
        this.underBitmap = underBitmap
        this.backBitmap = backBitmap
        this.hasSpreadBackBitmap = twoPage && backBitmap != null && !backBitmap.isRecycled
        applyPaperPalette(paperBackground)
        backContentPaint.alpha = if (hasSpreadBackBitmap) 255 else (if (isDarkPaper) 41 else 51)
        visibility = VISIBLE
    }

    fun render(state: PageCurlState) {
        this.state = state
        invalidate()
    }

    fun reset() {
        state = null
        curlBitmap = null
        underBitmap = null
        backBitmap = null
        hasSpreadBackBitmap = false
        visibility = GONE
    }

    private fun applyPaperPalette(bg: Int) {
        paperBackground = bg
        val r = Color.red(bg) / 255f
        val g = Color.green(bg) / 255f
        val b = Color.blue(bg) / 255f
        val lum = 0.2126f * r + 0.7152f * g + 0.0722f * b
        isDarkPaper = lum < 0.45f

        paperFrontPaint.color = bg

        val backR: Float
        val backG: Float
        val backB: Float
        if (isDarkPaper) {
            backR = (r + 0.045f).coerceAtMost(1f)
            backG = (g + 0.043f).coerceAtMost(1f)
            backB = (b + 0.040f).coerceAtMost(1f)
        } else {
            backR = (r * 0.962f).coerceAtLeast(0f)
            backG = (g * 0.958f).coerceAtLeast(0f)
            backB = (b * 0.946f).coerceAtLeast(0f)
        }
        backBasePaint.color = Color.rgb(
            (backR * 255f).roundToInt(),
            (backG * 255f).roundToInt(),
            (backB * 255f).roundToInt(),
        )
        // Subtle ink bleed-through on the reversed paper underside.
        backContentPaint.alpha = if (isDarkPaper) 41 else 51

        castColors = if (isDarkPaper) {
            intArrayOf(0x8F000000.toInt(), 0x4D000000, 0x1A000000, 0x00000000)
        } else {
            intArrayOf(0x4D000000, 0x24000000, 0x0A000000, 0x00000000)
        }

        edgeColors = if (isDarkPaper) {
            intArrayOf(0x57000000, 0x1F000000, 0x00000000)
        } else {
            intArrayOf(0x26000000, 0x0D000000, 0x00000000)
        }

        lightingColors = if (isDarkPaper) {
            intArrayOf(0x70000000, 0x24000000, 0x14FFFFFF, 0x0A000000, 0x29000000, 0x47000000)
        } else {
            intArrayOf(0x38000000, 0x0D000000, 0x52FFFFFF, 0x00000000, 0x0D000000, 0x21000000)
        }
    }

    override fun onDraw(canvas: Canvas) {
        val s = state ?: return
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 1f || h <= 1f) return

        val under = underBitmap
        if (under != null && !under.isRecycled) {
            canvas.drawBitmap(under, 0f, 0f, bitmapPaint)
        }

        val cur = curlBitmap?.takeIf { !it.isRecycled }
        if (s.isFlat) {
            if (cur != null) canvas.drawBitmap(cur, 0f, 0f, bitmapPaint)
            else canvas.drawRect(0f, 0f, w, h, paperFrontPaint)
            return
        }
        if (s.isComplete) return

        buildPaths(s)

        // 1. Cast shadow on revealed destination page (clipped to `pathA`; occluded by opaque `pathBack` below).
        if (s.castShadowWidth > 0.5f) {
            canvas.save()
            canvas.clipPath(pathA)
            val x0 = s.ridgeAnchor.x
            val y0 = s.ridgeAnchor.y
            underShadowPaint.shader = LinearGradient(
                x0, y0,
                x0 + s.normalX * s.castShadowWidth,
                y0 + s.normalY * s.castShadowWidth,
                castColors, castStops, Shader.TileMode.CLAMP,
            )
            canvas.drawRect(0f, 0f, w, h, underShadowPaint)
            canvas.restore()
        }

        // 2. Flat front of the curling page (`bounds - pathA`) + soft shadow cast by the lifted lip.
        canvas.save()
        canvas.clipOutPath(pathA)
        if (cur != null) canvas.drawBitmap(cur, 0f, 0f, bitmapPaint)
        else canvas.drawRect(0f, 0f, w, h, paperFrontPaint)

        if (s.isHorizontal) {
            if (s.backLeftX > 0.5f && s.frontEdgeShadowWidth > 0.5f) {
                val left = (s.backLeftX - s.frontEdgeShadowWidth).coerceAtLeast(0f)
                frontEdgeShadowPaint.shader = LinearGradient(
                    s.backLeftX, 0f,
                    s.backLeftX - s.frontEdgeShadowWidth, 0f,
                    edgeColors, edgeStops, Shader.TileMode.CLAMP,
                )
                canvas.drawRect(left, 0f, s.backLeftX, h, frontEdgeShadowPaint)
            }
        } else if (s.frontEdgeShadowWidth > 0.5f) {
            drawEdgeShadow(canvas, s.a, s.b, s.f, s.frontEdgeShadowWidth)
            drawEdgeShadow(canvas, s.a, s.k, s.f, s.frontEdgeShadowWidth)
        }
        canvas.restore()

        // 3. Curled-back underside (`pathBack`): opaque paper base + next left page (spread) or mirrored bleed-through + cylindrical lighting.
        if (!pathBack.isEmpty) {
            canvas.save()
            canvas.clipPath(pathBack)
            canvas.drawRect(0f, 0f, w, h, backBasePaint)
            val spreadBack = if (s.twoPage && hasSpreadBackBitmap) backBitmap?.takeIf { !it.isRecycled } else null
            if (spreadBack != null) {
                backContentPaint.alpha = 255
                s.backTransform.toMatrixValues(matrixValues)
                reflectionMatrix.setValues(matrixValues)
                canvas.drawBitmap(spreadBack, reflectionMatrix, backContentPaint)
            } else if (cur != null) {
                backContentPaint.alpha = if (isDarkPaper) 41 else 51
                s.reflection.toMatrixValues(matrixValues)
                reflectionMatrix.setValues(matrixValues)
                canvas.drawBitmap(cur, reflectionMatrix, backContentPaint)
            }
            if (s.backLightingOpacity > 0.01f) {
                val depth = max(4f, s.flapDepth)
                val rx = s.ridgeAnchor.x
                val ry = s.ridgeAnchor.y
                backLightingPaint.alpha = (s.backLightingOpacity.coerceIn(0f, 1f) * 255f).roundToInt()
                backLightingPaint.shader = LinearGradient(
                    rx, ry,
                    rx - s.normalX * depth,
                    ry - s.normalY * depth,
                    lightingColors, lightingStops, Shader.TileMode.CLAMP,
                )
                canvas.drawRect(0f, 0f, w, h, backLightingPaint)
            }
            canvas.restore()
        }
    }

    private fun buildPaths(s: PageCurlState) {
        pathA.reset()
        pathBack.reset()

        if (s.isHorizontal) {
            pathA.addRect(s.foldX, 0f, s.width, s.height, Path.Direction.CW)
            val left = max(0f, s.backLeftX)
            if (s.foldX - left > 0.25f) {
                pathBack.addRect(left, 0f, s.foldX, s.height, Path.Direction.CW)
            }
            return
        }

        pathA.moveTo(s.c.x, s.c.y)
        pathA.quadTo(s.e.x, s.e.y, s.b.x, s.b.y)
        pathA.lineTo(s.a.x, s.a.y)
        pathA.lineTo(s.k.x, s.k.y)
        pathA.quadTo(s.h.x, s.h.y, s.j.x, s.j.y)
        pathA.lineTo(s.f.x, s.f.y)
        pathA.close()

        val ebMidX = (s.e.x + s.b.x) * 0.5f
        val ebMidY = (s.e.y + s.b.y) * 0.5f
        val hkMidX = (s.h.x + s.k.x) * 0.5f
        val hkMidY = (s.h.y + s.k.y) * 0.5f
        pathBack.moveTo(s.d.x, s.d.y)
        pathBack.quadTo(ebMidX, ebMidY, s.b.x, s.b.y)
        pathBack.lineTo(s.a.x, s.a.y)
        pathBack.lineTo(s.k.x, s.k.y)
        pathBack.quadTo(hkMidX, hkMidY, s.i.x, s.i.y)
        pathBack.close()
    }

    private fun drawEdgeShadow(
        canvas: Canvas,
        p0: CurlPt,
        p1: CurlPt,
        corner: CurlPt,
        shadowWidth: Float,
    ) {
        val dx = p1.x - p0.x
        val dy = p1.y - p0.y
        val len = hypot(dx, dy)
        if (len <= 1f) return
        var nx = -dy / len
        var ny = dx / len
        if (nx * (corner.x - p0.x) + ny * (corner.y - p0.y) > 0f) {
            nx = -nx
            ny = -ny
        }
        val ux = dx / len
        val uy = dy / len
        val halfSpan = hypot(width.toFloat(), height.toFloat()) * 1.1f
        val proj = (width * 0.5f - p0.x) * ux + (height * 0.5f - p0.y) * uy
        val tStart = maxOf(0f, proj - halfSpan)
        val tEnd = minOf(len, proj + halfSpan)
        if (tEnd - tStart <= 1f) return
        val s0x = p0.x + ux * tStart
        val s0y = p0.y + uy * tStart
        val s1x = p0.x + ux * tEnd
        val s1y = p0.y + uy * tEnd
        val ox = nx * shadowWidth
        val oy = ny * shadowWidth

        edgeStripPath.reset()
        edgeStripPath.moveTo(s0x, s0y)
        edgeStripPath.lineTo(s1x, s1y)
        edgeStripPath.lineTo(s1x + ox, s1y + oy)
        edgeStripPath.lineTo(s0x + ox, s0y + oy)
        edgeStripPath.close()

        val midX = (s0x + s1x) * 0.5f
        val midY = (s0y + s1y) * 0.5f
        frontEdgeShadowPaint.shader = LinearGradient(
            midX, midY,
            midX + ox, midY + oy,
            edgeColors, edgeStops, Shader.TileMode.CLAMP,
        )
        canvas.drawPath(edgeStripPath, frontEdgeShadowPaint)
    }
}
