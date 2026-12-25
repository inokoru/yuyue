package app.yuyue.me

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.yuyue.AppIcon
import app.yuyue.AppIconChoice
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYGroup
import app.yuyue.design.pressable
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 外观 › 应用图标: lets Android readers switch between 蓝鱼 and the six original 阅 icons. */
@Composable
internal fun AppIconCard() {
    val context = LocalContext.current
    val inspection = LocalInspectionMode.current
    val haptics = LocalHapticFeedback.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val wide = LocalConfiguration.current.screenWidthDp >= 600
    val columns = if (wide) AppIconChoice.entries.size else 3

    val scope = rememberCoroutineScope()
    var activeIcon by remember { mutableStateOf(AppIconChoice.Fish) }
    var iconError by remember { mutableStateOf(false) }

    if (!inspection) {
        LaunchedEffect(context) {
            activeIcon = withContext(Dispatchers.IO) { AppIcon.current(context) }
        }
        DisposableEffect(lifecycleOwner, context) {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_RESUME) {
                    scope.launch {
                        activeIcon = withContext(Dispatchers.IO) { AppIcon.current(context) }
                    }
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
        }
    }

    LaunchedEffect(iconError) {
        if (iconError) {
            delay(4000)
            iconError = false
        }
    }

    fun selectIcon(target: AppIconChoice) {
        if (inspection) {
            activeIcon = target
            return
        }
        val current = AppIcon.current(context)
        if (current != activeIcon) {
            activeIcon = current
        }
        if (target == activeIcon) return

        iconError = false
        if (AppIcon.select(context, target)) {
            activeIcon = AppIcon.current(context)
            haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        } else {
            activeIcon = AppIcon.current(context)
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            iconError = true
        }
    }

    YYGroup {
        row {
            Column(
                Modifier.padding(vertical = YY.s(12)),
                verticalArrangement = Arrangement.spacedBy(YY.s(12)),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                        Text(t("应用图标"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                        Text(t("点击即可更换主屏幕图标"), style = YY.font(10f), color = YY.c.t2)
                    }
                    Text(
                        activeIcon.title,
                        style = YY.font(10.5f, FontWeight.Medium),
                        color = YY.c.t2,
                        maxLines = 1,
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(YY.s(12))) {
                    for (line in AppIconChoice.entries.chunked(columns)) {
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                        ) {
                            for (option in line) {
                                AppIconTile(
                                    option = option,
                                    selected = activeIcon == option,
                                    modifier = Modifier.weight(1f),
                                    onClick = { selectIcon(option) },
                                )
                            }
                            repeat(columns - line.size) {
                                Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                }

                AnimatedVisibility(visible = iconError, enter = fadeIn(app.yuyue.design.YYMotion.quick()), exit = fadeOut(app.yuyue.design.YYMotion.exit())) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(YY.s(5)),
                    ) {
                        Icon(
                            Icons.error,
                            contentDescription = null,
                            tint = YY.c.danger,
                            modifier = Modifier.size(YY.s(12)),
                        )
                        Text(
                            t("暂时无法更换图标，请稍后再试"),
                            style = YY.font(10.5f),
                            color = YY.c.danger,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun AppIconTile(
    option: AppIconChoice,
    selected: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val iconSize = YY.s(48)
    val iconRadius = iconSize * 0.26f
    val ringPad = YY.s(4.5f)
    val tint = YY.tint
    val iconShape = RoundedCornerShape(iconRadius)
    val title = option.title
    val stateText = if (selected) t("当前正在使用的应用图标") else t("轻点切换应用图标")

    Column(
        modifier = modifier
            .heightIn(min = YY.s(74))
            .semantics(mergeDescendants = true) {
                this.selected = selected
                this.contentDescription = title
                this.stateDescription = stateText
            }
            .pressable(label = title, scale = 0.96f, role = Role.Button, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(YY.s(5)),
    ) {
        Box(
            modifier = Modifier
                .then(
                    if (selected) {
                        Modifier
                            .border(YY.s(2.5f), tint.accentSoft, RoundedCornerShape(iconRadius + ringPad))
                            .padding(YY.s(2.5f))
                            .border(2.dp, tint.accent, RoundedCornerShape(iconRadius + YY.s(2f)))
                            .padding(YY.s(2f))
                    } else {
                        Modifier.padding(ringPad)
                    },
                )
                .shadow(
                    elevation = if (YY.dark) 0.dp else 1.5.dp,
                    shape = iconShape,
                    ambientColor = Color(0x24000000),
                    spotColor = Color(0x24000000),
                )
                .size(iconSize)
                .clip(iconShape)
                .background(Brush.verticalGradient(listOf(option.bgTop, option.bgBottom)))
                .border(
                    width = 0.5.dp,
                    color = if (YY.dark) Color.White.copy(alpha = 0.12f) else Color.Black.copy(alpha = 0.08f),
                    shape = iconShape,
                ),
            contentAlignment = Alignment.Center,
        ) {
            if (option.isAdaptiveForeground) {
                // 108dp adaptive vector zoomed 1.5x so the central 72dp launcher mask fills the tile.
                Image(
                    painter = painterResource(option.previewForegroundRes),
                    contentDescription = null,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.requiredSize(iconSize * 1.5f),
                )
            } else {
                Image(
                    painter = painterResource(option.previewForegroundRes),
                    contentDescription = null,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(iconSize * 0.08f),
                )
            }
        }

        Text(
            text = title,
            style = YY.font(10.5f, if (selected) FontWeight.SemiBold else FontWeight.Normal),
            color = if (selected) YY.c.t1 else YY.c.t2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
