package app.yuyue.reader

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.os.SystemClock
import android.view.View
import app.yuyue.design.YYMotion
import app.yuyue.t

internal class BookOpeningCurtain(context: Context) : View(context) {
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val source = Rect()
    private val destination = RectF()
    private var sheet: Bitmap? = null
    private var requested = false
    private var startedAt: Long? = null
    private var reduceMotion = false
    private val start = Runnable {
        if (sheet == null) {
            sheet = runCatching {
                context.assets.open("book-opening.png").use { BitmapFactory.decodeStream(it) }
            }.getOrNull()
        }
        reduceMotion = YYMotion.reduceMotion(context)
        startedAt = SystemClock.uptimeMillis()
        contentDescription = t("正在准备…")
        invalidate()
    }

    fun showBook() {
        if (requested) return
        requested = true
        postDelayed(start, 180)
    }

    fun hideBook() {
        requested = false
        removeCallbacks(start)
        startedAt = null
        contentDescription = null
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val bitmap = sheet ?: return
        val startTime = startedAt ?: return
        val elapsed = if (reduceMotion) 0L else SystemClock.uptimeMillis() - startTime
        val frame = (elapsed / FRAME_DURATION % (COLUMNS * ROWS)).toInt()
        val frameWidth = bitmap.width / COLUMNS
        val frameHeight = bitmap.height / ROWS
        val left = frame % COLUMNS * frameWidth
        val top = frame / COLUMNS * frameHeight
        source.set(left, top, left + frameWidth, top + frameHeight)

        val widthPx = 80 * resources.displayMetrics.density
        val heightPx = widthPx * frameHeight / frameWidth
        val x = (width - widthPx) / 2
        val y = (height - heightPx) / 2
        destination.set(x, y, x + widthPx, y + heightPx)
        canvas.drawBitmap(bitmap, source, destination, paint)
        if (!reduceMotion) postInvalidateDelayed(FRAME_DURATION - elapsed % FRAME_DURATION)
    }

    override fun onDetachedFromWindow() {
        hideBook()
        sheet = null
        super.onDetachedFromWindow()
    }

    private companion object {
        // Matches the shared artwork used by BookOpeningIndicator on Apple.
        const val COLUMNS = 8
        const val ROWS = 4
        const val FRAME_DURATION = 40L
    }
}
