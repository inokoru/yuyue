package app.yuyue.design

import android.content.Context
import android.media.AudioManager
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.speech.BookVolumeStore
import app.yuyue.t
import kotlin.math.roundToInt

/**
 * Apple-style 16-segment pill volume capsule (`12` base segments 0–100% + hairline detent at 100% +
 * `4` loudness-boost segments 101–150%) paired with Yuyue's compact「跟随系统」toggle.
 *
 * Matches「屏幕亮度」:
 * - Default: `followSystem = true` (100% pass-through of system media volume).
 * - Touching or dragging anywhere on the segmented bar automatically exits `followSystem`
 *   and sets this book's independent volume (`0%–150%`) with magnetic snap at `100%`.
 */
@Composable
fun BookVolumeControl(
    followSystem: Boolean,
    volume: Float,
    onFollowSystemChange: (Boolean) -> Unit,
    onVolumeChange: (Float) -> Unit,
    onToggleMute: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val haptics = LocalHapticFeedback.current
    val systemFraction = remember(followSystem) { readSystemMediaFraction(context) }
    val clamped = BookVolumeStore.clamp(volume)
    val pct = (clamped * 100f).roundToInt()
    val boosted = !followSystem && pct > 100
    val visualLevel = if (followSystem) systemFraction else clamped
    var scrubbing by remember { mutableStateOf(false) }
    var lastSnapped100 by remember { mutableStateOf(pct == 100 && !followSystem) }

    val barHeight by animateDpAsState(
        targetValue = if (scrubbing) 6.5.dp else 5.dp,
        animationSpec = YYMotion.quick(),
        label = "volBarHeight",
    )

    fun applyBarRatio(ratio: Float) {
        val next = BookVolumeStore.volumeFromBarRatio(ratio, snapTo100 = true)
        val at100 = (next * 100f).roundToInt() == 100
        if (at100 && !lastSnapped100) {
            haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        }
        lastSnapped100 = at100
        onVolumeChange(next)
    }

    Column(modifier = modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        // Header row: 音量 [68% / 135% 响度增强] ---- 跟随系统 [mini switch]
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                Text(
                    t("音量"),
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t1,
                    modifier = Modifier.alignByBaseline(),
                )
                if (!followSystem) {
                    Text(
                        if (pct == 0) t("静音") else "$pct%",
                        fontSize = 15.5.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (pct == 0) YY.c.t3 else YY.c.t1,
                        style = YY.tnum,
                        modifier = Modifier.alignByBaseline(),
                    )
                    if (boosted) {
                        Text(
                            t("响度增强"),
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.tint.accent,
                            modifier = Modifier
                                .alignByBaseline()
                                .background(YY.tint.accentSoft, RoundedCornerShape(5.dp))
                                .padding(horizontal = 5.5.dp, vertical = 1.5.dp),
                        )
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .clickable(role = Role.Switch) { onFollowSystemChange(!followSystem) }
                    .padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    t("跟随系统"),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (followSystem) YY.c.t1 else YY.c.t2,
                )
                VolumeMiniSwitch(
                    checked = followSystem,
                    onTrack = YY.tint.accent,
                    offTrack = YY.c.line,
                )
            }
        }

        // Apple-style full-pill 12 | 4 segmented capsule
        val activeInk = when {
            followSystem -> YY.c.t3.copy(alpha = 0.50f)
            pct == 0 -> YY.c.t3
            else -> YY.tint.fill
        }
        val boostInk = if (YY.dark) Color(0xFFE0A463) else Color(0xFFB76E22)
        val emptyInk = YY.c.t1.copy(alpha = if (YY.dark) 0.14f else 0.10f)
        val dividerInk = if (!followSystem && pct == 100) YY.tint.accent else YY.c.t3.copy(alpha = 0.45f)
        val speakerInk = when {
            followSystem -> YY.c.t3
            pct == 0 -> YY.c.t3
            boosted -> boostInk
            else -> YY.c.t1
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(44.dp)
                .clip(CircleShape)
                .background(YY.c.inset)
                .border(0.5.dp, YY.c.line, CircleShape)
                .padding(start = 11.dp, end = 15.dp)
                .semantics {
                    contentDescription = t("音量")
                    stateDescription = when {
                        followSystem -> t("跟随系统")
                        pct == 0 -> t("静音")
                        else -> "$pct%"
                    }
                },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(28.dp)
                    .clip(CircleShape)
                    .clickable(onClickLabel = if (!followSystem && pct == 0) t("恢复声音") else t("静音"), onClick = onToggleMute),
                contentAlignment = Alignment.Center,
            ) {
                FilledSpeakerGlyph(
                    level = visualLevel.coerceAtMost(1f),
                    muted = !followSystem && pct == 0,
                    color = speakerInk,
                    modifier = Modifier.size(18.dp),
                )
            }

            // Right: 12 base segments + 100% hairline detent + 4 boost segments
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(32.dp)
                    .pointerInput(Unit) {
                        detectTapGestures(
                            onDoubleTap = {
                                lastSnapped100 = true
                                onVolumeChange(1f)
                            },
                            onTap = { offset ->
                                val ratio = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                applyBarRatio(ratio)
                            },
                        )
                    }
                    .pointerInput(Unit) {
                        detectHorizontalDragGestures(
                            onDragStart = { offset ->
                                scrubbing = true
                                val ratio = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                applyBarRatio(ratio)
                            },
                            onDragEnd = { scrubbing = false },
                            onDragCancel = { scrubbing = false },
                        ) { change, _ ->
                            change.consume()
                            val ratio = (change.position.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                            applyBarRatio(ratio)
                        }
                    },
                contentAlignment = Alignment.Center,
            ) {
                val scratchPath = remember { Path() }
                Canvas(modifier = Modifier.fillMaxWidth().height(13.dp)) {
                    val baseSegs = BookVolumeStore.BASE_SEGMENTS
                    val totalSegs = BookVolumeStore.TOTAL_SEGMENTS
                    val gapPx = 2.dp.toPx()
                    val detentSlotPx = 5.dp.toPx() // hairline divider + breathing margin at 100%
                    val innerRadius = 1.5.dp.toPx()
                    val hPx = barHeight.toPx()
                    val topY = (size.height - hPx) / 2f
                    val capRadius = hPx / 2f
                    val totalGaps = gapPx * (totalSegs - 2) + detentSlotPx
                    val segW = ((size.width - totalGaps) / totalSegs).coerceAtLeast(1f)

                    val baseProgress = (visualLevel.coerceIn(0f, 1f) / 1f) * baseSegs
                    val boostProgress = if (followSystem) 0f else ((visualLevel - 1f).coerceIn(0f, 0.5f) / 0.5f) * BookVolumeStore.BOOST_SEGMENTS

                    var cursorX = 0f
                    for (i in 0 until totalSegs) {
                        if (i == baseSegs) {
                            // Draw the crisp 100% magnetic detent tick between segment 11 and segment 12
                            val divX = cursorX - gapPx + detentSlotPx / 2f
                            val divH = 11.dp.toPx()
                            val divTop = (size.height - divH) / 2f
                            drawLine(
                                color = dividerInk,
                                start = Offset(divX, divTop),
                                end = Offset(divX, divTop + divH),
                                strokeWidth = 1.2.dp.toPx(),
                                cap = StrokeCap.Round,
                            )
                            cursorX = cursorX - gapPx + detentSlotPx
                        }

                        val left = cursorX
                        val leftR = if (i == 0) capRadius else innerRadius
                        val rightR = if (i == totalSegs - 1) capRadius else innerRadius
                        scratchPath.reset()
                        scratchPath.addRoundRect(
                            RoundRect(
                                rect = Rect(Offset(left, topY), Size(segW, hPx)),
                                topLeft = CornerRadius(leftR, leftR),
                                bottomLeft = CornerRadius(leftR, leftR),
                                topRight = CornerRadius(rightR, rightR),
                                bottomRight = CornerRadius(rightR, rightR),
                            ),
                        )
                        drawPath(scratchPath, color = emptyInk)

                        val isBoostSeg = i >= baseSegs
                        val segFill = if (!isBoostSeg) {
                            (baseProgress - i).coerceIn(0f, 1f)
                        } else {
                            (boostProgress - (i - baseSegs)).coerceIn(0f, 1f)
                        }
                        if (segFill > 0.005f) {
                            val fillW = segW * segFill
                            val fillRightR = if (segFill >= 0.99f) rightR else minOf(innerRadius, fillW / 2f)
                            scratchPath.reset()
                            scratchPath.addRoundRect(
                                RoundRect(
                                    rect = Rect(Offset(left, topY), Size(fillW, hPx)),
                                    topLeft = CornerRadius(leftR, leftR),
                                    bottomLeft = CornerRadius(leftR, leftR),
                                    topRight = CornerRadius(fillRightR, fillRightR),
                                    bottomRight = CornerRadius(fillRightR, fillRightR),
                                ),
                            )
                            drawPath(scratchPath, color = if (isBoostSeg) boostInk else activeInk)
                        }

                        cursorX += segW + gapPx
                    }
                }
            }
        }
    }
}

/**
 * Lightweight top-bar / toolbar entry trigger for [BookVolumeControl].
 *
 * - Default (`followSystem == true`): quiet icon-only circular button (`44dp` touch target).
 * - Custom (`followSystem == false`): compact soft-accent pill showing speaker icon + `125%` / `静音`.
 */
@Composable
fun BookVolumeButton(
    followSystem: Boolean,
    volume: Float,
    active: Boolean = false,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val clamped = BookVolumeStore.clamp(volume)
    val pct = (clamped * 100f).roundToInt()
    val custom = !followSystem
    val muted = custom && pct == 0
    val minTouch = maxOf(44.dp, YY.s(36))
    val stateText = when {
        followSystem -> t("跟随系统")
        muted -> t("静音")
        else -> "$pct%"
    }

    if (!custom) {
        Box(
            modifier = modifier
                .size(minTouch)
                .clip(CircleShape)
                .background(if (active) YY.tint.accentSoft else Color.Transparent)
                .pressable(label = t("音量"), scale = 0.92f, onClick = onClick)
                .semantics {
                    contentDescription = t("音量")
                    stateDescription = stateText
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.speakerWave,
                contentDescription = null,
                tint = if (active) YY.tint.accent else YY.c.t1,
                modifier = Modifier.size(YY.s(20)),
            )
        }
    } else {
        Box(
            modifier = modifier
                .heightIn(min = minTouch)
                .clip(CircleShape)
                .pressable(label = t("音量"), scale = 0.94f, onClick = onClick)
                .semantics {
                    contentDescription = t("音量")
                    stateDescription = stateText
                },
            contentAlignment = Alignment.Center,
        ) {
            Row(
                modifier = Modifier
                    .height(YY.s(32))
                    .clip(CircleShape)
                    .background(YY.tint.accentSoft)
                    .padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(
                    if (muted) Icons.speakerSlash else Icons.speakerWave,
                    contentDescription = null,
                    tint = YY.tint.accent,
                    modifier = Modifier.size(YY.s(15)),
                )
                Text(
                    text = if (muted) t("静音") else "$pct%",
                    style = YY.font(11.5f, FontWeight.SemiBold, tnum = true),
                    color = YY.tint.accent,
                    maxLines = 1,
                )
            }
        }
    }
}

/** Compact 34×20dp switch matching ReaderMoreSheet's MoreMiniSwitch. */
@Composable
private fun VolumeMiniSwitch(
    checked: Boolean,
    onTrack: Color,
    offTrack: Color,
) {
    val reduce = YYMotion.isReduceMotion() || LocalEInkOn.current
    val track by animateColorAsState(if (checked) onTrack else offTrack, YYMotion.quick(), label = "volMiniTrack")
    val knobProgress by androidx.compose.animation.core.animateFloatAsState(
        targetValue = if (checked) 1f else 0f,
        animationSpec = if (reduce) androidx.compose.animation.core.snap() else YYMotion.tactileSpring(),
        label = "volMiniKnob",
    )
    val density = androidx.compose.ui.platform.LocalDensity.current
    val travelPx = with(density) { 14.dp.toPx() }
    Box(
        modifier = Modifier
            .size(width = 34.dp, height = 20.dp)
            .clip(CircleShape)
            .background(track)
            .padding(2.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            modifier = Modifier
                .offset { androidx.compose.ui.unit.IntOffset((knobProgress * travelPx).roundToInt(), 0) }
                .size(16.dp)
                .shadow(1.dp, CircleShape)
                .clip(CircleShape)
                .background(Color.White),
        )
    }
}

/** Solid-filled Apple-style speaker glyph that dynamically adapts its sound wave arcs. */
@Composable
private fun FilledSpeakerGlyph(
    level: Float,
    muted: Boolean,
    color: Color,
    modifier: Modifier = Modifier,
) {
    Canvas(modifier = modifier) {
        val sx = size.width / 24f
        val sy = size.height / 24f
        val bodyAlpha = if (muted) 0.55f else 1f

        val cone = Path().apply {
            moveTo(3.2f * sx, 9.2f * sy)
            lineTo(6.6f * sx, 9.2f * sy)
            lineTo(11.1f * sx, 5.4f * sy)
            lineTo(11.1f * sx, 18.6f * sy)
            lineTo(6.6f * sx, 14.8f * sy)
            lineTo(3.2f * sx, 14.8f * sy)
            close()
        }
        drawPath(cone, color = color.copy(alpha = color.alpha * bodyAlpha))

        val strokeW = 1.9f * minOf(sx, sy)
        if (muted || level <= 0.005f) {
            drawLine(
                color = color,
                start = Offset(15.6f * sx, 9.2f * sy),
                end = Offset(20.6f * sx, 14.2f * sy),
                strokeWidth = strokeW,
                cap = StrokeCap.Round,
            )
            drawLine(
                color = color,
                start = Offset(20.6f * sx, 9.2f * sy),
                end = Offset(15.6f * sx, 14.2f * sy),
                strokeWidth = strokeW,
                cap = StrokeCap.Round,
            )
        } else {
            val waves = when {
                level <= 0.34f -> 1
                level <= 0.72f -> 2
                else -> 3
            }
            val cx = 11.4f * sx
            val cy = 12f * sy
            val radii = floatArrayOf(4.2f, 7.1f, 10.0f)
            for (w in 0 until waves) {
                val r = radii[w] * minOf(sx, sy)
                drawArc(
                    color = color,
                    startAngle = -42f,
                    sweepAngle = 84f,
                    useCenter = false,
                    topLeft = Offset(cx - r, cy - r),
                    size = Size(r * 2f, r * 2f),
                    style = Stroke(width = strokeW, cap = StrokeCap.Round),
                )
            }
        }
    }
}

private fun readSystemMediaFraction(context: Context): Float {
    val am = runCatching { context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager }.getOrNull()
        ?: return 0.75f
    val max = runCatching { am.getStreamMaxVolume(AudioManager.STREAM_MUSIC) }.getOrDefault(0)
    if (max <= 0) return 0.75f
    val cur = runCatching { am.getStreamVolume(AudioManager.STREAM_MUSIC) }.getOrDefault(0)
    return (cur.toFloat() / max.toFloat()).coerceIn(0f, 1f)
}
