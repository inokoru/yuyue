package app.yuyue.shelf

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.GrayscaleColorFilter
import app.yuyue.design.Icons
import app.yuyue.design.LocalEInkGrayscale
import app.yuyue.design.LocalEInkOn
import app.yuyue.design.YY
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookSummary

private fun coverColorFilter(einkGray: Boolean, saturation: Float): ColorFilter? = when {
    einkGray -> GrayscaleColorFilter
    saturation < 0.999f -> ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(saturation) })
    else -> null
}

/** The cover, or a plain paper with the title when the book has none. */
@Composable
fun BookCover(book: BookSummary, modifier: Modifier = Modifier, saturation: Float = 1f) {
    if (book.format == uniffi.yuyue_core.BookFormat.AUDIO) {
        // A recording's cover is square, at the bottom of the book's place.
        Box(modifier.aspectRatio(2f / 3f), contentAlignment = Alignment.BottomCenter) {
            SquareCover(book, Modifier.fillMaxWidth(), radius = 4.dp, shadow = 3.dp, saturation = saturation)
        }
        return
    }
    val initialCached = remember(book.coverPath) { book.coverPath?.let(Thumbnails::cachedImage) }
    var image by remember(book.coverPath) { mutableStateOf(initialCached) }
    LaunchedEffect(book.coverPath) {
        if (image == null) image = book.coverPath?.let { Thumbnails.loadImage(it, 420) }
    }
    // 墨水屏模式: read hoisted CompositionLocal instead of per-cover SharedPreferences listener.
    val eink = LocalEInkOn.current
    val einkGray = LocalEInkGrayscale.current
    val colorFilter = remember(eink, einkGray, saturation) { coverColorFilter(eink && einkGray, saturation) }
    val shape = RoundedCornerShape(4.dp)
    Box(
        modifier
            .aspectRatio(2f / 3f)
            .shadow(if (eink) 0.dp else 3.dp, shape, ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.12f))
            .clip(shape)
            .border(0.5.dp, YY.c.line, shape),
    ) {
        // One already in memory renders directly without a Crossfade transition wrapper.
        val ready = image
        if (initialCached != null && ready != null) {
            Image(
                ready, null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                colorFilter = colorFilter,
            )
        } else {
            androidx.compose.animation.Crossfade(ready, animationSpec = app.yuyue.design.YYMotion.quick(), label = "cover") { b ->
                if (b != null) {
                    Image(
                        b, null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize(),
                        colorFilter = colorFilter,
                    )
                } else {
                    Placeholder(book)
                }
            }
        }
    }
}

@Composable
private fun Placeholder(book: BookSummary) {
    CoverFace(book.title, book.authors.firstOrNull(), book.format == uniffi.yuyue_core.BookFormat.PDF, paper = book.record)
}

private val clothLight = listOf(
    Color(0xFFE9E3D7), // warm linen
    Color(0xFFDDE5E1), // muted sage
    Color(0xFFDEE3EC), // slate mist
    Color(0xFFEBE0DA), // dusty terracotta
    Color(0xFFE5E1EB), // soft wisteria
    Color(0xFFEBE6D6), // pale ochre
)
private val clothDark = listOf(
    Color(0xFF322D27),
    Color(0xFF27302D),
    Color(0xFF282D36),
    Color(0xFF362B27),
    Color(0xFF2F2B35),
    Color(0xFF343025),
)

private fun clothToneIndex(title: String): Int {
    var hash = 5381UL
    for (byte in title.toByteArray(Charsets.UTF_8)) {
        hash = ((hash shl 5) + hash) + byte.toUByte().toULong()
    }
    return (hash % clothLight.size.toULong()).toInt()
}

/** The title page a cover shows when the book has no image. The shelf snapshot uses the same face. */
@Composable
internal fun CoverFace(title: String, author: String?, pdf: Boolean, modifier: Modifier = Modifier, paper: Boolean = false) {
    val bg = when {
        paper -> (if (YY.dark) clothDark else clothLight)[clothToneIndex(title)]
        else -> if (YY.dark) Color(0xFF2C2824) else Color(0xFFEBE6DD)
    }
    // Sized to the cover, so it reads the same on a small card and in the grid.
    BoxWithConstraints(modifier.fillMaxSize().background(bg)) {
        val unit = maxWidth.value / 100
        if (paper) {
            Box(
                Modifier
                    .fillMaxHeight()
                    .width(maxOf(3f, 8 * unit).dp)
                    .background(
                        androidx.compose.ui.graphics.Brush.horizontalGradient(
                            listOf(
                                Color.Black.copy(alpha = 0.08f),
                                Color.White.copy(alpha = 0.22f),
                                Color.Black.copy(alpha = 0.05f),
                                Color.Transparent,
                            )
                        )
                    )
            )
        }
        Column(Modifier.padding(start = (if (paper) 14 * unit else 11 * unit).dp, end = (10 * unit).dp, top = (11 * unit).dp, bottom = (11 * unit).dp)) {
            Text(
                title, maxLines = 4, overflow = TextOverflow.Ellipsis,
                fontFamily = YY.serif, fontWeight = FontWeight.SemiBold, fontSize = (14 * unit).sp, lineHeight = (18 * unit).sp,
                color = YY.c.t1,
            )
            author?.let {
                Text(it, maxLines = 1, fontFamily = YY.serif, fontSize = (9.5 * unit).sp, color = YY.c.t2, modifier = Modifier.padding(top = (5 * unit).dp))
            }
        }
        if (pdf) {
            Text(
                "PDF", fontSize = (8.5 * unit).sp, fontWeight = FontWeight.Medium, letterSpacing = (0.6 * unit).sp, color = YY.c.t2,
                modifier = Modifier.align(Alignment.BottomStart).padding((11 * unit).dp),
            )
        }
    }
}

/** A cover with no file yet: the same plate [BookCover] draws around [CoverFace]. */
@Composable
internal fun CoverPlate(title: String, author: String?, pdf: Boolean, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(4.dp)
    Box(
        modifier
            .aspectRatio(2f / 3f)
            .shadow(3.dp, shape, ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.12f))
            .clip(shape)
            .border(0.5.dp, YY.c.line, shape),
    ) { CoverFace(title, author, pdf) }
}

/** A recording's cover, square; the headphones on grey when it has none. */
@Composable
fun SquareCover(book: BookSummary, modifier: Modifier = Modifier, radius: Dp = 10.dp, shadow: Dp = 14.dp, saturation: Float = 1f) {
    var image by remember(book.coverPath) { mutableStateOf(book.coverPath?.let(Thumbnails::cachedImage)) }
    LaunchedEffect(book.coverPath) {
        if (image == null) image = book.coverPath?.let { Thumbnails.loadImage(it, 420) }
    }
    val eink = LocalEInkOn.current
    val einkGray = LocalEInkGrayscale.current
    val colorFilter = remember(eink, einkGray, saturation) { coverColorFilter(eink && einkGray, saturation) }
    val shape = RoundedCornerShape(radius)
    Box(
        modifier
            .aspectRatio(1f)
            .shadow(if (eink) 0.dp else shadow, shape, ambientColor = Color.Black.copy(alpha = 0.12f), spotColor = Color.Black.copy(alpha = 0.18f))
            .clip(shape)
            .background(YY.c.inset)
            .border(0.5.dp, Color.Black.copy(alpha = 0.12f), shape),
        contentAlignment = Alignment.Center,
    ) {
        val b = image
        if (b != null) {
            Image(
                b, null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                colorFilter = colorFilter,
            )
        } else {
            Icon(Icons.headphones, null, tint = YY.c.t3, modifier = Modifier.fillMaxSize(0.25f))
        }
    }
}

/** The headphones on a cover with a recording. */
@Composable
fun AudioBadge(modifier: Modifier = Modifier) {
    Box(modifier.padding(5.dp).size(18.dp).clip(CircleShape).background(Color(0xB8101214)), contentAlignment = Alignment.Center) {
        Icon(Icons.headphones, null, tint = Color.White, modifier = Modifier.size(10.dp))
    }
}

object Thumbnails {
    private class Entry(val bitmap: Bitmap, val image: ImageBitmap)

    private val cache = object : LruCache<String, Entry>(48 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Entry) = value.bitmap.byteCount
    }

    fun cached(path: String): Bitmap? = synchronized(cache) { cache.get(path)?.bitmap }

    fun cachedImage(path: String): ImageBitmap? = synchronized(cache) { cache.get(path)?.image }

    /** Decodes a small version of an image file off the main thread. */
    suspend fun load(path: String, maxPixels: Int): Bitmap? = loadEntry(path, maxPixels)?.bitmap

    suspend fun loadImage(path: String, maxPixels: Int): ImageBitmap? = loadEntry(path, maxPixels)?.image

    private suspend fun loadEntry(path: String, maxPixels: Int): Entry? = withContext(Dispatchers.IO) {
        synchronized(cache) { cache.get(path) }?.let { return@withContext it }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, bounds)
        if (bounds.outWidth <= 0) return@withContext null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxPixels) sample *= 2
        val bitmap = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return@withContext null
        val entry = Entry(bitmap, bitmap.asImageBitmap())
        synchronized(cache) { cache.put(path, entry) }
        entry
    }
}
