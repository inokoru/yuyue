package app.yuyue.update

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.Icons
import app.yuyue.design.LocalEInkOn
import app.yuyue.design.YY
import app.yuyue.design.YYMotion
import app.yuyue.t
import kotlinx.coroutines.launch

/**
 * Top-center floating update capsule (Style #1: pure light/dark surface capsule, jade up-arrow
 * disc, hairline vertical divider, and unboxed jade action text — zero nested gray pill).
 */
@Composable
fun UpdateFloatingCapsule(
    offer: UpdateOffer,
    phase: UpdatePhase,
    onOpenDetails: () -> Unit,
    onPrimaryAction: () -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val eink = LocalEInkOn.current
    val reduce = YYMotion.isReduceMotion()
    val scope = rememberCoroutineScope()
    val shown = remember(offer.display) { Animatable(0f) }
    val dragOffsetY = remember(offer.display) { Animatable(0f) }
    var rawDragY by remember(offer.display) { mutableFloatStateOf(0f) }

    LaunchedEffect(offer.display) {
        shown.animateTo(1f, YYMotion.standard())
    }

    val title = when (phase) {
        UpdatePhase.Ready -> t("语阅 %@ 已备好", offer.display)
        is UpdatePhase.Downloading -> {
            val pct = (phase.done * 100f).toInt().coerceIn(0, 100)
            t("正在下载 %@ · %lld%%", offer.display, pct)
        }
        else -> t("语阅 %@ 已发布", offer.display)
    }
    val actionLabel = when (phase) {
        UpdatePhase.Ready -> t("立即安装")
        is UpdatePhase.Downloading -> t("查看进度")
        else -> t("立即更新")
    }

    val fill = if (YY.dark) Color(0xFF272625).copy(alpha = 0.94f) else Color(0xFFFCFCFC)
    val edge = if (YY.dark) Color.White.copy(alpha = 0.13f) else Color(0xFF2A2B2E).copy(alpha = 0.13f)
    val jadeInk = if (YY.dark) Color(0xFF72CD9B) else Color(0xFF297B50)

    Row(
        modifier
            .testTag("yy.update.capsule")
            .pointerInput(offer.display) {
                val velocityTracker = VelocityTracker()
                detectVerticalDragGestures(
                    onDragStart = {
                        rawDragY = dragOffsetY.value
                        velocityTracker.resetTracking()
                    },
                    onDragEnd = {
                        val vy = velocityTracker.calculateVelocity().y
                        if (dragOffsetY.value + vy * 0.10f < -24.dp.toPx() || vy < -350.dp.toPx()) {
                            scope.launch {
                                launch { dragOffsetY.animateTo(-72.dp.toPx(), YYMotion.layout(), initialVelocity = vy) }
                                shown.animateTo(0f, YYMotion.exit())
                                onDismiss()
                            }
                        } else {
                            scope.launch { dragOffsetY.animateTo(0f, YYMotion.tactileSpring(), initialVelocity = vy) }
                        }
                    },
                    onDragCancel = {
                        scope.launch { dragOffsetY.animateTo(0f, YYMotion.layout()) }
                    },
                ) { change, dragAmount ->
                    change.consume()
                    velocityTracker.addPosition(change.uptimeMillis, change.position)
                    rawDragY += dragAmount
                    val visualY = if (rawDragY > 0f) rawDragY * 0.18f else rawDragY
                    scope.launch { dragOffsetY.snapTo(visualY) }
                }
            }
            .graphicsLayer {
                val v = shown.value
                val dy = dragOffsetY.value
                val dragFade = 1f - (-dy / 96.dp.toPx()).coerceIn(0f, 0.6f)
                alpha = (v * dragFade).coerceIn(0f, 1f)
                translationY = (if (reduce) 0f else (1f - v) * -10.dp.toPx()) + dy
                scaleX = if (reduce) 1f else 0.97f + 0.03f * v
                scaleY = if (reduce) 1f else 0.97f + 0.03f * v
                transformOrigin = TransformOrigin(0.5f, 0f)
            }
            .widthIn(max = 396.dp)
            .shadow(
                if (eink) 0.dp else 11.dp,
                CircleShape,
                ambientColor = Color.Black.copy(alpha = 0.04f),
                spotColor = Color.Black.copy(alpha = if (YY.dark) 0.42f else 0.09f),
            )
            .clip(CircleShape)
            .background(fill, CircleShape)
            .border(0.5.dp, edge, CircleShape)
            .heightIn(min = YY.s(38))
            .padding(start = YY.s(10), end = YY.s(6)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier
                .weight(1f, fill = false)
                .clip(CircleShape)
                .clickable(onClick = onOpenDetails)
                .padding(vertical = YY.s(7), horizontal = YY.s(2)),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                Modifier.size(YY.s(18)).background(YY.c.ok, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(Icons.arrowUp, null, tint = Color.White, modifier = Modifier.size(YY.s(11)))
            }
            Spacer(Modifier.width(YY.s(8)))
            Text(
                text = title,
                style = YY.font(12.5f, FontWeight.Medium),
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }

        Box(
            Modifier
                .padding(horizontal = YY.s(8))
                .width(0.75.dp)
                .height(YY.s(14))
                .background(YY.c.line),
        )

        Box(
            Modifier
                .testTag("yy.update.capsule.action")
                .clip(CircleShape)
                .clickable(onClick = onPrimaryAction)
                .padding(horizontal = YY.s(8), vertical = YY.s(6)),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                text = actionLabel,
                style = YY.font(12f, FontWeight.SemiBold),
                color = jadeInk,
                maxLines = 1,
            )
        }

        Box(
            Modifier
                .testTag("yy.update.capsule.close")
                .size(YY.s(26))
                .clip(CircleShape)
                .clickable(onClick = onDismiss),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.close,
                contentDescription = t("关闭"),
                tint = YY.c.t3.copy(alpha = 0.72f),
                modifier = Modifier.size(YY.s(11)),
            )
        }
    }
}
