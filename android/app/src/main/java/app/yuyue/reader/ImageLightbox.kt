package app.yuyue.reader

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.LocalEInkOn
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.design.YYPaper
import app.yuyue.library.ExternalSourceCache
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.PageGeometry
import uniffi.yuyue_core.Served
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.net.URI
import java.net.URLDecoder
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

/** Pure loader & geometry helpers for [ReaderImageLightbox] (unit-tested on JVM). */
object ReaderImageLightboxMath {
    const val MIN_SCALE = 1f
    const val MAX_SCALE = 5f
    const val DOUBLE_TAP_SCALE = 2.5f
    val ZOOM_STEPS = floatArrayOf(1f, 1.5f, 2f, 3f, 4f, 5f)

    /** Extracts a core resource path (`/book/<id>/r/...`) preserving percent-encoding. */
    fun extractResourcePath(src: String): String? {
        val trimmed = src.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("data:", ignoreCase = true)) return null
        if (trimmed.startsWith("/book/")) return trimmed.substringBefore('?').substringBefore('#')
        val rawPath = runCatching { URI(trimmed).rawPath }.getOrNull() ?: return null
        return rawPath.takeIf { it.startsWith("/book/") }
    }

    /** Decodes a `data:image/...` URI (base64 or percent-encoded) to raw bytes. */
    fun decodeDataUri(src: String): ByteArray? {
        val trimmed = src.trim()
        if (!trimmed.startsWith("data:", ignoreCase = true)) return null
        val comma = trimmed.indexOf(',')
        if (comma < 0) return null
        val meta = trimmed.substring(5, comma)
        val payload = trimmed.substring(comma + 1)
        return if (meta.contains(";base64", ignoreCase = true)) {
            runCatching { java.util.Base64.getMimeDecoder().decode(payload) }.getOrNull()
        } else {
            runCatching { URLDecoder.decode(payload, "UTF-8").toByteArray(Charsets.UTF_8) }.getOrNull()
        }
    }

    /** Power-of-two subsampling factor keeping dense flowcharts crisp up to [maxDim] px. */
    fun computeInSampleSize(rawWidth: Int, rawHeight: Int, maxDim: Int = 4096): Int {
        if (rawWidth <= 0 || rawHeight <= 0 || maxDim <= 0) return 1
        var sample = 1
        while (rawWidth / sample > maxDim || rawHeight / sample > maxDim) {
            sample *= 2
        }
        return sample
    }

    /** Fitted image dimensions inside [containerSize] at 1× scale. */
    fun fittedSize(imageWidth: Int, imageHeight: Int, containerSize: IntSize): Pair<Float, Float> {
        if (imageWidth <= 0 || imageHeight <= 0 || containerSize.width <= 0 || containerSize.height <= 0) {
            return containerSize.width.toFloat() to containerSize.height.toFloat()
        }
        val fit = min(
            containerSize.width.toFloat() / imageWidth.toFloat(),
            containerSize.height.toFloat() / imageHeight.toFloat(),
        )
        return (imageWidth * fit) to (imageHeight * fit)
    }

    /** Clamps pan offset so a zoomed image stays flush against the viewport edges and centered when smaller. */
    fun clampOffset(
        offset: Offset,
        scale: Float,
        imageWidth: Int,
        imageHeight: Int,
        containerSize: IntSize,
    ): Offset {
        if (scale <= 1.001f || containerSize.width <= 0 || containerSize.height <= 0) return Offset.Zero
        val (fitW, fitH) = fittedSize(imageWidth, imageHeight, containerSize)
        val maxX = ((fitW * scale - containerSize.width) / 2f).coerceAtLeast(0f)
        val maxY = ((fitH * scale - containerSize.height) / 2f).coerceAtLeast(0f)
        return Offset(
            x = offset.x.coerceIn(-maxX, maxX),
            y = offset.y.coerceIn(-maxY, maxY),
        )
    }

    /** Computes the next discrete zoom step above or below [currentScale]. */
    fun stepZoom(currentScale: Float, zoomIn: Boolean): Float {
        return if (zoomIn) {
            ZOOM_STEPS.firstOrNull { it > currentScale + 0.08f } ?: MAX_SCALE
        } else {
            ZOOM_STEPS.lastOrNull { it < currentScale - 0.08f } ?: MIN_SCALE
        }
    }
}

private data class LoadedLightboxImage(
    val bitmap: Bitmap,
    val hasTransparency: Boolean,
)

private fun bitmapHasTransparency(bitmap: Bitmap): Boolean {
    if (!bitmap.hasAlpha() || bitmap.width <= 0 || bitmap.height <= 0) return false
    val cols = min(16, bitmap.width)
    val rows = min(16, bitmap.height)
    for (r in 0 until rows) {
        val y = ((r + 0.5f) * bitmap.height / rows).toInt().coerceIn(0, bitmap.height - 1)
        for (c in 0 until cols) {
            val x = ((c + 0.5f) * bitmap.width / cols).toInt().coerceIn(0, bitmap.width - 1)
            val alpha = (bitmap.getPixel(x, y) ushr 24) and 0xFF
            if (alpha < 245) return true
        }
    }
    return false
}

private fun decodeBoundedBitmap(bytes: ByteArray): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    val opts = BitmapFactory.Options().apply {
        inSampleSize = ReaderImageLightboxMath.computeInSampleSize(bounds.outWidth, bounds.outHeight)
        inPreferredConfig = Bitmap.Config.ARGB_8888
    }
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
}

private suspend fun loadLightboxImage(
    context: Context,
    core: YuyueCore,
    bookID: String,
    src: String,
): LoadedLightboxImage? = withContext(Dispatchers.IO) {
    val bytes: ByteArray? = ReaderImageLightboxMath.decodeDataUri(src) ?: run {
        val path = ReaderImageLightboxMath.extractResourcePath(src) ?: return@withContext null
        val geometry = PageGeometry(uniffi.yuyue_core.Paging.NATIVE, 0.0, 0.0, 0.0, 1u.toUByte(), false)
        var served = runCatching { core.serve(path, geometry) }.getOrElse { Served.NotFound }
        if (served == Served.NotFound && path.startsWith("/book/$bookID/r/")) {
            if (ExternalSourceCache.ensureMaterialized(context.applicationContext, core, bookID) != null) {
                served = runCatching { core.serve(path, geometry) }.getOrElse { Served.NotFound }
            }
        }
        when (served) {
            is Served.Bytes -> served.data
            is Served.File -> runCatching { File(served.path).takeIf { it.isFile }?.readBytes() }.getOrNull()
            else -> null
        }
    }
    val bmp = bytes?.let(::decodeBoundedBitmap) ?: return@withContext null
    LoadedLightboxImage(bitmap = bmp, hasTransparency = bitmapHasTransparency(bmp))
}

/**
 * Full-screen zoomable floating lightbox for book illustrations and diagrams (#192).
 * Supports pinch-to-zoom, focal double-tap zoom, clamped panning, swipe-down to dismiss,
 * discrete zoom buttons (handy one-handed & on e-ink), captions, and light backing for
 * transparent black-ink diagrams.
 */
@Composable
fun ReaderImageLightbox(
    image: ReaderImage,
    core: YuyueCore,
    bookID: String,
    paper: YYPaper,
    dismiss: () -> Unit,
) {
    val context = LocalContext.current
    val eink = LocalEInkOn.current
    val reduceMotion = YYMotion.isReduceMotion() || eink
    val scope = rememberCoroutineScope()

    var loaded by remember(image.src) { mutableStateOf<LoadedLightboxImage?>(null) }
    var loading by remember(image.src) { mutableStateOf(true) }
    var showHud by remember(image.src) { mutableStateOf(true) }

    LaunchedEffect(image.src, bookID) {
        loading = true
        loaded = loadLightboxImage(context, core, bookID, image.src)
        loading = false
    }

    val scaleAnim = remember(image.src) { Animatable(1f) }
    val offsetXAnim = remember(image.src) { Animatable(0f) }
    val offsetYAnim = remember(image.src) { Animatable(0f) }
    val dismissDragY = remember(image.src) { Animatable(0f) }
    var containerSize by remember { mutableStateOf(IntSize.Zero) }

    val density = LocalDensity.current
    val dismissThresholdPx = with(density) { 112.dp.toPx() }
    val dismissProgress = (abs(dismissDragY.value) / (dismissThresholdPx * 2.2f)).coerceIn(0f, 1f)
    val scrimColor = if (eink) paper.bg else Color.Black.copy(alpha = (0.92f * (1f - dismissProgress * 0.65f)).coerceIn(0.25f, 0.92f))

    fun animateZoomTo(targetScale: Float, targetOffset: Offset = Offset.Zero) {
        val bmp = loaded?.bitmap
        val clampedScale = targetScale.coerceIn(ReaderImageLightboxMath.MIN_SCALE, ReaderImageLightboxMath.MAX_SCALE)
        val clampedOffset = if (bmp != null) {
            ReaderImageLightboxMath.clampOffset(targetOffset, clampedScale, bmp.width, bmp.height, containerSize)
        } else {
            Offset.Zero
        }
        scope.launch {
            if (reduceMotion) {
                scaleAnim.snapTo(clampedScale)
                offsetXAnim.snapTo(clampedOffset.x)
                offsetYAnim.snapTo(clampedOffset.y)
            } else {
                val spec = spring<Float>(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 420f)
                launch { scaleAnim.animateTo(clampedScale, spec) }
                launch { offsetXAnim.animateTo(clampedOffset.x, spec) }
                launch { offsetYAnim.animateTo(clampedOffset.y, spec) }
            }
        }
    }

    Box(
        Modifier
            .fillMaxSize()
            .testTag("yy.reader.imageLightbox")
            .background(scrimColor)
            .onSizeChanged { containerSize = it }
            // Absorb all taps/swipes so ReaderPager underneath never receives gestures.
            .pointerInput(image.src) {
                detectTapGestures(
                    onTap = { tapPos ->
                        val bmp = loaded?.bitmap
                        if (bmp != null && scaleAnim.value <= 1.02f && containerSize.width > 0 && containerSize.height > 0) {
                            val (fitW, fitH) = ReaderImageLightboxMath.fittedSize(bmp.width, bmp.height, containerSize)
                            val left = (containerSize.width - fitW) / 2f
                            val top = (containerSize.height - fitH) / 2f
                            val insideImage = tapPos.x in left..(left + fitW) && tapPos.y in top..(top + fitH)
                            if (!insideImage) {
                                dismiss()
                                return@detectTapGestures
                            }
                        } else if (bmp == null && !loading) {
                            dismiss()
                            return@detectTapGestures
                        }
                        showHud = !showHud
                    },
                    onDoubleTap = { tapPos ->
                        val bmp = loaded?.bitmap ?: return@detectTapGestures
                        if (scaleAnim.value > 1.15f) {
                            animateZoomTo(1f, Offset.Zero)
                        } else {
                            val target = ReaderImageLightboxMath.DOUBLE_TAP_SCALE
                            val cx = containerSize.width / 2f
                            val cy = containerSize.height / 2f
                            val focusOffset = Offset(
                                x = (cx - tapPos.x) * (target - 1f),
                                y = (cy - tapPos.y) * (target - 1f),
                            )
                            animateZoomTo(target, focusOffset)
                        }
                    },
                )
            }
            .pointerInput(image.src, loaded) {
                val velocityTracker = androidx.compose.ui.input.pointer.util.VelocityTracker()
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    velocityTracker.resetTracking()
                    var verticalDismissing = false
                    var totalDy = 0f
                    var totalDx = 0f
                    do {
                        val event = awaitPointerEvent()
                        val pressedCount = event.changes.count { it.pressed }
                        if (pressedCount == 0) break
                        val bmp = loaded?.bitmap ?: continue
                        val zoomChange = event.calculateZoom()
                        val panChange = event.calculatePan()
                        val centroid = event.calculateCentroid(useCurrent = true)
                        event.changes.firstOrNull()?.let { velocityTracker.addPosition(it.uptimeMillis, it.position) }

                        val isPinching = pressedCount >= 2 || abs(zoomChange - 1f) > 0.004f
                        if (isPinching) {
                            verticalDismissing = false
                            scope.launch { dismissDragY.snapTo(0f) }
                            val oldScale = scaleAnim.value
                            val newScale = (oldScale * zoomChange).coerceIn(
                                ReaderImageLightboxMath.MIN_SCALE,
                                ReaderImageLightboxMath.MAX_SCALE,
                            )
                            val ratio = if (oldScale > 0f) newScale / oldScale else 1f
                            val cx = containerSize.width / 2f
                            val cy = containerSize.height / 2f
                            val focalX = centroid.x - cx
                            val focalY = centroid.y - cy
                            val rawOffset = Offset(
                                x = (offsetXAnim.value - focalX) * ratio + focalX + panChange.x,
                                y = (offsetYAnim.value - focalY) * ratio + focalY + panChange.y,
                            )
                            val clamped = ReaderImageLightboxMath.clampOffset(rawOffset, newScale, bmp.width, bmp.height, containerSize)
                            scope.launch {
                                scaleAnim.snapTo(newScale)
                                offsetXAnim.snapTo(clamped.x)
                                offsetYAnim.snapTo(clamped.y)
                            }
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        } else if (scaleAnim.value > 1.02f) {
                            verticalDismissing = false
                            scope.launch { dismissDragY.snapTo(0f) }
                            val rawOffset = Offset(offsetXAnim.value + panChange.x, offsetYAnim.value + panChange.y)
                            val clamped = ReaderImageLightboxMath.clampOffset(rawOffset, scaleAnim.value, bmp.width, bmp.height, containerSize)
                            scope.launch {
                                offsetXAnim.snapTo(clamped.x)
                                offsetYAnim.snapTo(clamped.y)
                            }
                            if (panChange != Offset.Zero) {
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } else {
                            totalDx += panChange.x
                            totalDy += panChange.y
                            if (!verticalDismissing && abs(totalDy) > 18f && abs(totalDy) > abs(totalDx) * 1.25f) {
                                verticalDismissing = true
                            }
                            if (verticalDismissing) {
                                val nextY = dismissDragY.value + panChange.y
                                scope.launch { dismissDragY.snapTo(nextY) }
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        }
                    } while (true)

                    if (verticalDismissing) {
                        val vy = velocityTracker.calculateVelocity().y
                        val projected = abs(dismissDragY.value + vy * 0.12f)
                        if (abs(dismissDragY.value) >= dismissThresholdPx || projected >= dismissThresholdPx * 1.15f) {
                            dismiss()
                        } else {
                            scope.launch {
                                if (reduceMotion) dismissDragY.snapTo(0f)
                                else dismissDragY.animateTo(0f, spring(dampingRatio = 0.84f, stiffness = 420f), initialVelocity = vy)
                            }
                        }
                    }
                }
            },
        contentAlignment = Alignment.Center,
    ) {
        when {
            loading -> {
                CircularProgressIndicator(
                    modifier = Modifier.size(28.dp),
                    strokeWidth = 2.4.dp,
                    color = if (eink) paper.ink else Color.White,
                )
            }
            loaded != null -> {
                val imgData = loaded!!
                val dragScale = if (scaleAnim.value <= 1.02f) 1f - dismissProgress * 0.12f else 1f
                val imageBitmap = remember(imgData.bitmap) { imgData.bitmap.asImageBitmap() }
                Box(
                    modifier = Modifier
                        .graphicsLayer {
                            val s = scaleAnim.value * dragScale
                            scaleX = s
                            scaleY = s
                            translationX = offsetXAnim.value
                            translationY = offsetYAnim.value + dismissDragY.value
                        }
                        .then(
                            if (imgData.hasTransparency) {
                                Modifier
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(Color(0xFFFAF8F3))
                            } else {
                                Modifier
                            },
                        ),
                    contentAlignment = Alignment.Center,
                ) {
                    Image(
                        bitmap = imageBitmap,
                        contentDescription = image.caption ?: t("放大图片"),
                        contentScale = ContentScale.Fit,
                        modifier = if (imgData.hasTransparency) Modifier.padding(8.dp) else Modifier.fillMaxSize(),
                    )
                }
            }
            else -> {
                Text(
                    t("无法加载图片"),
                    style = YY.font(14f),
                    color = if (eink) paper.ink else Color.White.copy(alpha = 0.85f),
                )
            }
        }

        LightboxHud(
            visible = showHud,
            scale = scaleAnim.value,
            caption = image.caption,
            eink = eink,
            paper = paper,
            canZoom = loaded != null,
            onZoomOut = {
                val next = ReaderImageLightboxMath.stepZoom(scaleAnim.value, zoomIn = false)
                animateZoomTo(next, if (next <= 1.02f) Offset.Zero else Offset(offsetXAnim.value, offsetYAnim.value))
            },
            onResetZoom = { animateZoomTo(1f, Offset.Zero) },
            onZoomIn = {
                val next = ReaderImageLightboxMath.stepZoom(scaleAnim.value, zoomIn = true)
                animateZoomTo(next, Offset(offsetXAnim.value, offsetYAnim.value))
            },
            onDismiss = dismiss,
        )
    }
}

@Composable
private fun LightboxHud(
    visible: Boolean,
    scale: Float,
    caption: String?,
    eink: Boolean,
    paper: YYPaper,
    canZoom: Boolean,
    onZoomOut: () -> Unit,
    onResetZoom: () -> Unit,
    onZoomIn: () -> Unit,
    onDismiss: () -> Unit,
) {
    val pillBg = if (eink) paper.bg else Color(0xCC1C1C1E)
    val pillBorder = if (eink) paper.line else Color.White.copy(alpha = 0.16f)
    val pillFg = if (eink) paper.ink else Color.White

    Box(Modifier.fillMaxSize()) {
        // Top-right close button stays easy to hit whenever HUD is visible.
        AnimatedVisibility(
            visible = visible,
            enter = fadeIn(YYMotion.quick()),
            exit = fadeOut(YYMotion.exit()),
            modifier = Modifier
                .align(Alignment.TopEnd)
                .windowInsetsPadding(WindowInsets.statusBars)
                .padding(top = 12.dp, end = 16.dp),
        ) {
            Box(
                Modifier
                    .size(40.dp)
                    .testTag("yy.reader.imageLightbox.close")
                    .clip(CircleShape)
                    .background(pillBg)
                    .border(0.5.dp, pillBorder, CircleShape)
                    .clickable(onClickLabel = t("关闭"), onClick = onDismiss)
                    .semantics { contentDescription = t("关闭") },
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.close, t("关闭"), tint = pillFg, modifier = Modifier.size(18.dp))
            }
        }

        // Bottom caption & zoom step controls (especially helpful one-handed or on e-ink).
        AnimatedVisibility(
            visible = visible,
            enter = fadeIn(YYMotion.quick()),
            exit = fadeOut(YYMotion.exit()),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .windowInsetsPadding(WindowInsets.navigationBars)
                .padding(horizontal = 16.dp, vertical = 14.dp),
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                if (!caption.isNullOrBlank()) {
                    Box(
                        Modifier
                            .widthIn(max = 520.dp)
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(pillBg)
                            .border(0.5.dp, pillBorder, RoundedCornerShape(14.dp))
                            .padding(horizontal = 14.dp, vertical = 9.dp)
                            .heightIn(max = 96.dp)
                            .verticalScroll(rememberScrollState()),
                    ) {
                        Text(
                            caption,
                            style = YY.font(12.5f),
                            color = pillFg.copy(alpha = 0.92f),
                            textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                if (canZoom) {
                    val percent = (scale * 100f).roundToInt()
                    Row(
                        Modifier
                            .clip(CircleShape)
                            .background(pillBg)
                            .border(0.5.dp, pillBorder, CircleShape)
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        LightboxIconBtn(
                            icon = Icons.minus,
                            label = t("缩小"),
                            tint = pillFg,
                            enabled = scale > ReaderImageLightboxMath.MIN_SCALE + 0.05f,
                            onClick = onZoomOut,
                        )
                        Box(
                            Modifier
                                .clip(CircleShape)
                                .clickable(
                                    interactionSource = remember { MutableInteractionSource() },
                                    indication = null,
                                    enabled = scale > 1.02f,
                                    onClickLabel = t("重置缩放"),
                                    onClick = onResetZoom,
                                )
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "$percent%",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = pillFg,
                                style = YY.tnum,
                            )
                        }
                        LightboxIconBtn(
                            icon = Icons.add,
                            label = t("放大"),
                            tint = pillFg,
                            enabled = scale < ReaderImageLightboxMath.MAX_SCALE - 0.05f,
                            onClick = onZoomIn,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun LightboxIconBtn(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    tint: Color,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Box(
        Modifier
            .size(34.dp)
            .clip(CircleShape)
            .clickable(enabled = enabled, onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            icon,
            label,
            tint = if (enabled) tint else tint.copy(alpha = 0.35f),
            modifier = Modifier.size(16.dp),
        )
    }
}
