package app.yuyue.design

import android.graphics.BlurMaskFilter
import android.graphics.Paint as AndroidPaint
import android.graphics.Path as AndroidPath
import android.graphics.RectF
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.util.VelocityTracker
import kotlinx.coroutines.launch
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.t
import dev.chrisbanes.haze.HazeInput
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.blur.HazeBlurStyle
import dev.chrisbanes.haze.blur.HazeColorEffect
import dev.chrisbanes.haze.blur.hazeBlur
import kotlin.math.roundToInt

/** Shared visibility preference for the floating bottom 播放条 (`appearance.nowPlayingBar`, default on). */
object NowPlayingBarPrefs {
    const val KEY = "appearance.nowPlayingBar"
}

/**
 * 2-layer diffuse exterior floating shadow (`BlurMaskFilter` + `clipOutPath` so the interior stays
 * transparent for frosted backdrop blur while casting a crisp floating halo outside the capsule).
 */
private fun Modifier.capsuleGlassShadow(dark: Boolean, eink: Boolean): Modifier {
    if (eink) return this
    return this.drawWithCache {
        val r = size.height / 2f
        val wideDy = (if (dark) 6.dp else 4.5.dp).toPx()
        val wideBlur = (if (dark) 16.dp else 13.dp).toPx()
        val contactDy = 1.5.dp.toPx()
        val contactBlur = 3.dp.toPx()
        val pillPath = AndroidPath().apply {
            addRoundRect(RectF(0f, 0f, size.width, size.height), r, r, AndroidPath.Direction.CW)
        }
        val wideRect = RectF(0f, wideDy, size.width, size.height + wideDy)
        val contactRect = RectF(0f, contactDy, size.width, size.height + contactDy)
        val widePaint = AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG).apply {
            color = (if (dark) Color(0x6E000000) else Color(0x16000000)).toArgb()
            maskFilter = BlurMaskFilter(wideBlur, BlurMaskFilter.Blur.NORMAL)
        }
        val contactPaint = AndroidPaint(AndroidPaint.ANTI_ALIAS_FLAG).apply {
            color = (if (dark) Color(0x42000000) else Color(0x0D000000)).toArgb()
            maskFilter = BlurMaskFilter(contactBlur, BlurMaskFilter.Blur.NORMAL)
        }
        onDrawBehind {
            drawIntoCanvas { canvas ->
                val native = canvas.nativeCanvas
                native.save()
                native.clipOutPath(pillPath)
                native.drawRoundRect(wideRect, r, r, widePaint)
                native.drawRoundRect(contactRect, r, r, contactPaint)
                native.restore()
            }
        }
    }
}

/**
 * Minimalist frosted milk-glass slim playback capsule:
 * - Expanded: `52dp` centered frosted milk-glass capsule with top-to-bottom luminous lighting
 *   gradient, `0.75dp` hairline border, `1dp` top specular rim, 2-layer exterior diffuse shadow,
 *   `2dp` inset bottom progress filament, hairline Play/Pause, Fold `⌄` (or Dismiss `×` when
 *   paused), and right-swipe to fold.
 * - Collapsed: `44dp` trailing corner mini-pill with `32dp` circular progress ring +
 *   monospaced clock + expand `⌃` + inline Play/Pause.
 */
@Composable
fun SlimNowPlayingCapsule(
    title: String,
    sourceName: String,
    clock: String?,
    isPlaying: Boolean,
    progress: Float,
    collapsed: Boolean,
    onCollapsedChange: (Boolean) -> Unit,
    onOpen: () -> Unit,
    onTogglePlay: () -> Unit,
    onDismiss: (() -> Unit)? = null,
    modifier: Modifier = Modifier,
    duration: String? = null,
    haze: HazeState? = null,
    cover: @Composable (mini: Boolean) -> Unit,
) {
    val eink = LocalEInkOn.current
    val dark = YY.dark
    val tint = YY.tint
    val reduce = YYMotion.isReduceMotion()
    val clampedProgress = progress.coerceIn(0f, 1f)

    val cardColor = YY.c.card
    // Top-to-bottom frosted glass lighting gradient
    val glassGradient = remember(dark, eink, haze != null, cardColor) {
        when {
            eink -> Brush.verticalGradient(listOf(cardColor, cardColor))
            dark && haze != null -> Brush.verticalGradient(
                listOf(Color(0xFF32333A).copy(alpha = 0.84f), Color(0xFF222327).copy(alpha = 0.86f)),
            )
            dark -> Brush.verticalGradient(
                listOf(Color(0xFF32333A).copy(alpha = 0.93f), Color(0xFF222327).copy(alpha = 0.95f)),
            )
            haze != null -> Brush.verticalGradient(
                listOf(Color.White.copy(alpha = 0.96f), Color.White.copy(alpha = 0.88f)),
            )
            else -> Brush.verticalGradient(
                listOf(Color.White.copy(alpha = 0.98f), Color.White.copy(alpha = 0.92f)),
            )
        }
    }
    val hazeStyle = remember(dark) {
        HazeBlurStyle {
            blurRadius(24.dp)
            backgroundColor(if (dark) Color(0xFF222327) else Color.White)
            colorEffects(listOf(HazeColorEffect.tint(if (dark) Color(0x28222327) else Color(0x38FFFFFF))))
        }
    }
    val capsuleBorder = when {
        eink -> YY.c.line
        dark -> Color.White.copy(alpha = 0.14f)
        else -> Color.Black.copy(alpha = 0.085f)
    }
    val topHighlight = when {
        eink -> Color.Transparent
        dark -> Color.White.copy(alpha = 0.18f)
        else -> Color.White.copy(alpha = 0.98f)
    }
    val accentColor = if (eink) YY.c.t1 else tint.accent
    val trackColor = when {
        eink -> YY.c.line.copy(alpha = 0.6f)
        dark -> Color.White.copy(alpha = 0.11f)
        else -> Color.Black.copy(alpha = 0.08f)
    }

    // Soft bottom mist fade behind the floating capsule
    val mistBackdrop = if (eink) {
        Modifier
    } else {
        Modifier.background(
            Brush.verticalGradient(
                0f to Color.Transparent,
                0.30f to YY.c.bg.copy(alpha = 0.45f),
                0.68f to YY.c.bg.copy(alpha = 0.86f),
                1f to YY.c.bg.copy(alpha = 0.96f),
            ),
        )
    }

    val tightNoPad = remember { PlatformTextStyle(includeFontPadding = false) }
    val titleStyle = YY.font(13f, FontWeight.Medium).copy(
        fontSize = 13.sp,
        lineHeight = 16.sp,
        platformStyle = tightNoPad,
    )
    val subStyle = YY.font(11f).copy(
        fontSize = 11.sp,
        lineHeight = 13.sp,
        platformStyle = tightNoPad,
    )
    val clockStyle = subStyle.copy(fontFeatureSettings = "tnum")
    val pillClockStyle = YY.font(11.5f, tnum = true).copy(
        fontSize = 11.5.sp,
        lineHeight = 14.sp,
        platformStyle = tightNoPad,
    )

    fun Modifier.capsuleSurface(): Modifier = this
        .capsuleGlassShadow(dark = dark, eink = eink)
        .clip(CircleShape)
        .then(if (!eink && haze != null) Modifier.hazeBlur(HazeInput.Sources(haze), hazeStyle) else Modifier)
        .background(glassGradient)
        .border(0.75.dp, capsuleBorder, CircleShape)
        .drawBehind {
            if (!eink) {
                drawRoundRect(
                    brush = Brush.verticalGradient(
                        0f to topHighlight,
                        0.45f to Color.Transparent,
                    ),
                    cornerRadius = CornerRadius(size.height / 2f),
                    style = Stroke(width = 1.dp.toPx()),
                )
            }
        }

    AnimatedContent(
        targetState = collapsed,
        modifier = modifier.fillMaxWidth().then(mistBackdrop),
        transitionSpec = {
            val origin = TransformOrigin(1f, 0.5f)
            val contentTransform = if (reduce || eink) {
                fadeIn(YYMotion.quick()) togetherWith fadeOut(YYMotion.exit())
            } else {
                (fadeIn(YYMotion.popover()) + scaleIn(YYMotion.tactileSpring(), initialScale = 0.94f, transformOrigin = origin)) togetherWith
                    (fadeOut(YYMotion.exit()) + scaleOut(YYMotion.exit(), targetScale = 0.94f, transformOrigin = origin))
            }
            contentTransform using SizeTransform(clip = false)
        },
        label = "nowPlayingBarMode",
    ) { isCollapsed ->
        if (isCollapsed) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(end = 18.dp, top = 14.dp, bottom = 12.dp),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier = Modifier
                        .height(44.dp)
                        .capsuleSurface()
                        .padding(start = 6.dp, end = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .height(44.dp)
                            .clip(CircleShape)
                            .clickable(onClickLabel = t("展开播放条"), role = Role.Button) {
                                onCollapsedChange(false)
                            }
                            .padding(end = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(Modifier.size(32.dp), contentAlignment = Alignment.Center) {
                            Canvas(Modifier.size(32.dp)) {
                                val stroke = Stroke(width = 1.8.dp.toPx(), cap = StrokeCap.Round)
                                drawArc(trackColor, startAngle = 0f, sweepAngle = 360f, useCenter = false, style = stroke)
                                drawArc(
                                    accentColor,
                                    startAngle = -90f,
                                    sweepAngle = maxOf(0.02f, clampedProgress) * 360f,
                                    useCenter = false,
                                    style = stroke,
                                )
                            }
                            cover(true)
                        }
                        if (!clock.isNullOrEmpty()) {
                            Text(
                                clock,
                                style = pillClockStyle,
                                color = YY.c.t2,
                                maxLines = 1,
                            )
                        }
                        Icon(
                            Icons.chevronUp,
                            contentDescription = t("展开播放条"),
                            tint = YY.c.t3,
                            modifier = Modifier.size(12.5.dp),
                        )
                    }

                    val playLabel = if (isPlaying) t("暂停") else t("接着听")
                    Box(
                        modifier = Modifier
                            .size(32.dp)
                            .clip(CircleShape)
                            .pressable(label = playLabel, scale = 0.90f) { onTogglePlay() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            if (isPlaying) Icons.pauseOutline else Icons.playOutline,
                            contentDescription = playLabel,
                            tint = YY.c.t1,
                            modifier = Modifier.size(15.dp),
                        )
                    }

                    if (!isPlaying && onDismiss != null) {
                        Box(
                            modifier = Modifier
                                .size(28.dp)
                                .clip(CircleShape)
                                .clickable(onClickLabel = t("关闭播放条"), role = Role.Button) { onDismiss() },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                Icons.close,
                                contentDescription = t("关闭播放条"),
                                tint = YY.c.t3,
                                modifier = Modifier.size(12.5.dp),
                            )
                        }
                    }
                }
            }
        } else {
            val density = LocalDensity.current
            val scope = rememberCoroutineScope()
            val foldThresholdPx = with(density) { 56.dp.toPx() }
            val dragX = remember { Animatable(0f) }

            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 20.dp, end = 20.dp, top = 14.dp, bottom = 12.dp)
                    .graphicsLayer {
                        val dx = dragX.value
                        translationX = dx
                        alpha = (1f - (dx.coerceAtLeast(0f) / (foldThresholdPx * 3.2f))).coerceIn(0.45f, 1f)
                    }
                    .pointerInput(reduce) {
                        val velocityTracker = VelocityTracker()
                        var rawX = 0f
                        detectHorizontalDragGestures(
                            onDragStart = {
                                rawX = dragX.value
                                velocityTracker.resetTracking()
                            },
                            onDragEnd = {
                                val vx = velocityTracker.calculateVelocity().x
                                val projected = dragX.value + vx * 0.12f
                                if (projected > foldThresholdPx || vx > 420.dp.toPx()) {
                                    scope.launch { dragX.snapTo(0f) }
                                    onCollapsedChange(true)
                                } else {
                                    scope.launch {
                                        if (reduce) dragX.snapTo(0f)
                                        else dragX.animateTo(0f, spring(dampingRatio = 0.82f, stiffness = 440f), initialVelocity = vx)
                                    }
                                }
                            },
                            onDragCancel = {
                                scope.launch {
                                    if (reduce) dragX.snapTo(0f)
                                    else dragX.animateTo(0f, spring(dampingRatio = 0.82f, stiffness = 440f))
                                }
                            },
                            onHorizontalDrag = { change, dragAmount ->
                                change.consume()
                                velocityTracker.addPosition(change.uptimeMillis, change.position)
                                rawX += dragAmount
                                // 1:1 follow to the right; subtle rubber-band resistance to the left.
                                val visualX = if (rawX < 0f) rawX * 0.16f else rawX
                                scope.launch { dragX.snapTo(visualX) }
                            },
                        )
                    },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .widthIn(max = 372.dp)
                        .height(52.dp)
                        .capsuleSurface(),
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(52.dp)
                            .padding(start = 11.dp, end = 8.dp, bottom = 2.5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                    ) {
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(48.dp)
                                .clickable(onClickLabel = t("回到正在读的页"), role = Role.Button) { onOpen() },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            cover(false)
                            Column(
                                modifier = Modifier.weight(1f),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Text(
                                    title,
                                    style = titleStyle,
                                    color = YY.c.t1,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    if (!clock.isNullOrEmpty()) {
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(2.dp),
                                        ) {
                                            Text(
                                                clock,
                                                style = clockStyle,
                                                color = YY.c.t2.copy(alpha = 0.85f),
                                                maxLines = 1,
                                                softWrap = false,
                                            )
                                            if (!duration.isNullOrEmpty()) {
                                                Text(
                                                    "/",
                                                    style = subStyle,
                                                    color = YY.c.t3.copy(alpha = 0.55f),
                                                    maxLines = 1,
                                                    softWrap = false,
                                                )
                                                Text(
                                                    duration,
                                                    style = clockStyle,
                                                    color = YY.c.t3,
                                                    maxLines = 1,
                                                    softWrap = false,
                                                )
                                            }
                                        }
                                        Text(
                                            "·",
                                            style = subStyle,
                                            color = YY.c.t3.copy(alpha = 0.65f),
                                            maxLines = 1,
                                            softWrap = false,
                                        )
                                    }
                                    NowPlayingMicroWave(playing = isPlaying, color = accentColor, eink = eink)
                                    Text(
                                        sourceName,
                                        style = subStyle,
                                        color = YY.c.t3,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f, fill = false),
                                    )
                                }
                            }
                        }

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(1.dp),
                        ) {
                            val playLabel = if (isPlaying) t("暂停") else t("接着听")
                            Box(
                                modifier = Modifier
                                    .defaultMinSize(minWidth = 34.dp, minHeight = 34.dp)
                                    .clip(CircleShape)
                                    .pressable(label = playLabel, scale = 0.90f) { onTogglePlay() },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    if (isPlaying) Icons.pauseOutline else Icons.playOutline,
                                    contentDescription = playLabel,
                                    tint = YY.c.t1,
                                    modifier = Modifier.size(15.5.dp),
                                )
                            }

                            if (isPlaying || onDismiss == null) {
                                Box(
                                    modifier = Modifier
                                        .defaultMinSize(minWidth = 30.dp, minHeight = 34.dp)
                                        .clip(CircleShape)
                                        .clickable(onClickLabel = t("收起播放条"), role = Role.Button) {
                                            onCollapsedChange(true)
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        Icons.chevronDown,
                                        contentDescription = t("收起播放条"),
                                        tint = YY.c.t3,
                                        modifier = Modifier.size(13.5.dp),
                                    )
                                }
                            } else {
                                Box(
                                    modifier = Modifier
                                        .defaultMinSize(minWidth = 30.dp, minHeight = 34.dp)
                                        .clip(CircleShape)
                                        .clickable(onClickLabel = t("关闭播放条"), role = Role.Button) {
                                            onDismiss()
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        Icons.close,
                                        contentDescription = t("关闭播放条"),
                                        tint = YY.c.t3,
                                        modifier = Modifier.size(13.dp),
                                    )
                                }
                            }
                        }
                    }

                    // Inset bottom hairline progress filament (left/right 26dp, bottom 3dp)
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .padding(start = 26.dp, end = 26.dp, bottom = 3.dp)
                            .height(2.dp)
                            .drawBehind {
                                val r = CornerRadius(size.height / 2f)
                                drawRoundRect(trackColor, cornerRadius = r)
                                if (clampedProgress > 0f) {
                                    drawRoundRect(
                                        accentColor,
                                        size = Size(maxOf(4.dp.toPx(), size.width * clampedProgress), size.height),
                                        cornerRadius = r,
                                    )
                                }
                            },
                    )
                }
            }
        }
    }
}

@Composable
private fun NowPlayingMicroWave(playing: Boolean, color: Color, eink: Boolean) {
    val animate = playing && !eink && !YYMotion.isReduceMotion()
    val s1: Float
    val s2: Float
    val s3: Float
    if (animate) {
        val inf = rememberInfiniteTransition(label = "npWave")
        s1 = inf.animateFloat(0.35f, 0.96f, infiniteRepeatable(tween(720, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "w1").value
        s2 = inf.animateFloat(1.00f, 0.38f, infiniteRepeatable(tween(580, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "w2").value
        s3 = inf.animateFloat(0.41f, 0.89f, infiniteRepeatable(tween(840, easing = FastOutSlowInEasing), RepeatMode.Reverse), label = "w3").value
    } else if (playing) {
        s1 = 0.61f; s2 = 0.91f; s3 = 0.52f
    } else {
        s1 = 0.33f; s2 = 0.50f; s3 = 0.33f
    }
    Row(
        modifier = Modifier.height(9.5.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Box(Modifier.width(1.8.dp).height(9.2.dp).graphicsLayer { scaleY = s1 }.clip(CircleShape).background(color))
        Box(Modifier.width(1.8.dp).height(9.2.dp).graphicsLayer { scaleY = s2 }.clip(CircleShape).background(color))
        Box(Modifier.width(1.8.dp).height(9.2.dp).graphicsLayer { scaleY = s3 }.clip(CircleShape).background(color))
    }
}
