package app.yuyue.design

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.MutableIntState
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.PathMeasure
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.L10n
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.roundToInt

private val LocalFieldLabelWidth = compositionLocalOf<MutableIntState?> { null }
private val LocalInYYGroup = compositionLocalOf { false }

/** A page of these pieces on its grey ground. */
@Composable
fun YYPage(modifier: Modifier = Modifier, contentPadding: PaddingValues = PaddingValues(0.dp), scroll: androidx.compose.foundation.ScrollState = rememberScrollState(), content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier
            .fillMaxSize()
            .background(YY.c.bg)
            .verticalScroll(scroll)
            .padding(contentPadding)
            .padding(horizontal = 16.dp)
            .padding(bottom = YY.s(20) + app.yuyue.LocalTabBarHeight.current),
        content = content,
    )
}

/** A heading over a card, a grey note on its right. */
@Composable
fun YYLabel(title: String, trailing: String? = null, top: Dp = YY.s(18)) {
    Row(
        Modifier.fillMaxWidth().padding(top = top, bottom = YY.s(8), start = YY.s(2), end = YY.s(2)),
    ) {
        Text(title, style = YY.font(12.5f, FontWeight.SemiBold), color = YY.c.t1, modifier = Modifier.alignByBaseline())
        Spacer(Modifier.weight(1f))
        if (trailing != null) Text(trailing, style = YY.font(10.5f, tnum = true), color = YY.c.t3, modifier = Modifier.alignByBaseline())
    }
}

/** A grey line under a card. */
@Composable
fun YYNote(text: String, color: Color = YY.c.t3) {
    Text(
        text,
        style = YY.font(10f).copy(lineHeight = YY.sp(16f)),
        color = color,
        modifier = Modifier.padding(top = YY.s(6), start = YY.s(4), end = YY.s(4)),
    )
}

/** `.grp`: a white card of rows, a hairline between them. Pass rows as separate children. */
@Composable
fun YYGroup(modifier: Modifier = Modifier, rows: List<@Composable () -> Unit>) {
    val labelWidthPx = remember(L10n.kind, rows.size) { mutableIntStateOf(0) }
    CompositionLocalProvider(
        LocalFieldLabelWidth provides labelWidthPx,
        LocalInYYGroup provides true,
    ) {
        Column(
            modifier
                .fillMaxWidth()
                // A row that comes or goes (a switch revealing more, an error line) opens the card smoothly.
                .animateContentSize(YYMotion.layout())
                .clip(RoundedCornerShape(YY.s(14)))
                .background(YY.c.card)
                .border(0.5.dp, if (YY.dark) Color.White.copy(alpha = 0.06f) else YY.c.line, RoundedCornerShape(YY.s(14)))
                .padding(horizontal = YY.s(12)),
        ) {
            rows.forEachIndexed { i, row ->
                if (i > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
                row()
            }
        }
    }
}

/** A group from a builder: `YYGroup { row { … }; row { … } }`. */
@Composable
fun YYGroup(modifier: Modifier = Modifier, build: GroupScope.() -> Unit) {
    val scope = GroupScope().apply(build)
    YYGroup(modifier, scope.rows)
}

class GroupScope {
    val rows = mutableListOf<@Composable () -> Unit>()
    fun row(content: @Composable () -> Unit) {
        rows += content
    }
}

/** A white card on its own. */
fun Modifier.yyCard(dark: Boolean, card: Color, line: Color, radius: Dp = YY.s(16), eink: Boolean = false): Modifier =
    this
        .shadow(if (dark || eink) 0.dp else 2.dp, RoundedCornerShape(radius), ambientColor = Color(0x14332E29), spotColor = Color(0x14332E29))
        .clip(RoundedCornerShape(radius))
        .background(card)
        .border(0.5.dp, if (dark) Color.White.copy(alpha = 0.06f) else line, RoundedCornerShape(radius))

@Composable
fun Modifier.yyCard(radius: Dp = YY.s(16)): Modifier {
    val eink = LocalEInkOn.current
    return yyCard(YY.dark, YY.c.card, YY.c.line, radius, eink)
}

/** `.grp .row`: an icon, what it is, and a grey value with a chevron. */
@Composable
fun YYRow(
    title: String,
    icon: ImageVector? = null,
    value: String? = null,
    chevron: Boolean = false,
    titleColor: Color = YY.c.t1,
    trailing: @Composable RowScope.() -> Unit = {},
    onClick: (() -> Unit)? = null,
) {
    val inGroup = LocalInYYGroup.current
    val press = remember { MutableInteractionSource() }
    val pressed by press.collectIsPressedAsState()
    val pressBg by androidx.compose.animation.animateColorAsState(
        targetValue = if (onClick != null && pressed) YY.c.inset else Color.Transparent,
        animationSpec = if (pressed) androidx.compose.animation.core.snap() else YYMotion.quick(),
        label = "yyRowPress",
    )
    val bleed = YY.s(12)
    val standaloneRadius = YY.s(10)
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = YY.s(38))
            .drawBehind {
                if (pressBg.alpha > 0.005f) {
                    if (inGroup) {
                        val bleedPx = bleed.toPx()
                        drawRect(
                            color = pressBg,
                            topLeft = androidx.compose.ui.geometry.Offset(-bleedPx, 0f),
                            size = Size(size.width + bleedPx * 2f, size.height),
                        )
                    } else {
                        val r = standaloneRadius.toPx()
                        drawRoundRect(color = pressBg, cornerRadius = CornerRadius(r, r))
                    }
                }
            }
            .then(
                if (onClick != null) {
                    Modifier.clickable(
                        interactionSource = press,
                        indication = null,
                        role = androidx.compose.ui.semantics.Role.Button,
                        onClick = onClick,
                    )
                } else {
                    Modifier
                },
            ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        if (icon != null) Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(15)))
        if (value.isNullOrEmpty()) {
            Text(title, style = YY.font(11.5f), color = titleColor, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        } else {
            // The name stays whole when it fits; the grey value gives way, without crushing trailing controls.
            val gap = YY.s(8)
            val middle = value.contains("://") || value.contains("/") || value.contains("\\")
            Layout(
                content = {
                    Text(title, style = YY.font(11.5f), color = titleColor, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(value, style = YY.font(10.5f, tnum = true), color = YY.c.t3, maxLines = 1, overflow = if (middle) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.End)
                },
                modifier = Modifier.weight(1f),
            ) { measurables, constraints ->
                val maxW = constraints.maxWidth
                val gapPx = gap.roundToPx()
                val titleMax = (maxW * 0.72f).toInt().coerceAtLeast(0)
                val tPlace = measurables[0].measure(Constraints(0, titleMax, 0, constraints.maxHeight))
                val vWidth = (maxW - tPlace.width - gapPx).coerceAtLeast(0)
                val vPlace = measurables[1].measure(Constraints(vWidth, vWidth, 0, constraints.maxHeight))
                val h = max(tPlace.height, vPlace.height)
                layout(maxW, h) {
                    tPlace.placeRelative(0, (h - tPlace.height) / 2)
                    vPlace.placeRelative(maxW - vPlace.width, (h - vPlace.height) / 2)
                }
            }
        }
        trailing()
        if (chevron) Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(11)))
    }
}

/** A field with its name in a shared column on the left so every field in a [YYGroup] lines up. */
@Composable
fun YYField(label: String, labelWidth: Float = 58f, field: @Composable () -> Unit) {
    val density = LocalDensity.current
    val groupWidth = LocalFieldLabelWidth.current
    val minDp = maxOf(YY.s(labelWidth), with(density) { (groupWidth?.intValue ?: 0).toDp() }).coerceAtMost(148.dp)
    Row(Modifier.fillMaxWidth().heightIn(min = YY.s(38)), verticalAlignment = Alignment.CenterVertically) {
        Text(
            label, style = YY.font(11f), color = YY.c.t2, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis,
            onTextLayout = { r ->
                if (groupWidth != null && r.lineCount > 0) {
                    val w = ceil(r.getLineRight(0) - r.getLineLeft(0)).toInt()
                    if (w > groupWidth.intValue) groupWidth.intValue = w
                }
            },
            modifier = Modifier.widthIn(min = minDp, max = 148.dp),
        )
        Spacer(Modifier.width(YY.s(8)))
        Box(Modifier.weight(1f)) { field() }
    }
}

/** Choices on a capsule inset track, with a smoothly sliding white pill behind the chosen one. */
@Composable
fun <T> YYSegments(items: List<Pair<T, String>>, selection: T, onSelect: (T) -> Unit, small: Boolean = false, modifier: Modifier = Modifier) {
    if (items.isEmpty()) return
    val selectedIndex = items.indexOfFirst { it.first == selection }
    val reduceSeg = YYMotion.isReduceMotion() || LocalEInkOn.current
    val thumbPos by androidx.compose.animation.core.animateFloatAsState(
        targetValue = selectedIndex.coerceAtLeast(0).toFloat(),
        animationSpec = if (reduceSeg) androidx.compose.animation.core.snap() else YYMotion.tactileSpring(),
        label = "segmentThumb",
    )
    val pad = 2.dp
    val minSegHeight = YY.s(if (small) 22 else 24)
    val hPad = if (small) YY.s(8) else YY.s(6)
    val vPad = YY.s(2)
    val fontSize = if (small) 10f else 11f
    val borderColor = YY.c.line
    val outerShape = RoundedCornerShape(YY.s(if (small) 8 else 9))
    val innerShape = RoundedCornerShape(YY.s(if (small) 6 else 7))

    Layout(
        modifier = modifier
            .clip(outerShape)
            .background(YY.c.inset, outerShape)
            .border(0.5.dp, borderColor, outerShape),
        content = {
            // Child 0: sliding active rounded thumb
            Box(
                Modifier
                    .background(YY.c.card, innerShape)
                    .border(0.5.dp, borderColor.copy(alpha = 0.7f), innerShape),
            )
            // Children 1..N: equal-width segment tabs
            for ((value, title) in items) {
                val on = value == selection
                val ink by androidx.compose.animation.animateColorAsState(if (on) YY.c.t1 else YY.c.t2, YYMotion.quick(), label = "segmentInk")
                val interaction = remember { MutableInteractionSource() }
                Box(
                    Modifier
                        .clip(innerShape)
                        .selectable(
                            selected = on,
                            interactionSource = interaction,
                            indication = null,
                            role = androidx.compose.ui.semantics.Role.Tab,
                        ) { onSelect(value) }
                        .padding(horizontal = hPad, vertical = vPad),
                    contentAlignment = Alignment.Center,
                ) {
                    androidx.compose.foundation.text.BasicText(
                        title,
                        style = YY.font(fontSize, if (on) FontWeight.SemiBold else FontWeight.Normal, tnum = true).copy(color = ink),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        autoSize = androidx.compose.foundation.text.TextAutoSize.StepBased(minFontSize = YY.sp(fontSize * 0.78f), maxFontSize = YY.sp(fontSize), stepSize = 0.5.sp),
                    )
                }
            }
        },
    ) { measurables, constraints ->
        val count = items.size
        val padPx = pad.roundToPx()
        val minSegHPx = minSegHeight.roundToPx()
        val tabMeasurables = measurables.drop(1)

        val totalW = if (constraints.hasFixedWidth) {
            constraints.maxWidth
        } else {
            val maxIntrinsic = tabMeasurables.maxOfOrNull { it.maxIntrinsicWidth(Constraints.Infinity) } ?: 0
            val naturalW = maxIntrinsic * count + padPx * 2
            naturalW.coerceIn(constraints.minWidth, constraints.maxWidth)
        }
        val innerW = (totalW - padPx * 2).coerceAtLeast(0)
        val segW = if (count > 0) innerW / count else 0
        val tabConstraints = Constraints(
            minWidth = segW,
            maxWidth = segW,
            minHeight = minSegHPx,
            maxHeight = if (constraints.hasBoundedHeight) (constraints.maxHeight - padPx * 2).coerceAtLeast(minSegHPx) else Constraints.Infinity,
        )
        val tabPlaceables = tabMeasurables.map { it.measure(tabConstraints) }
        val segH = max(minSegHPx, tabPlaceables.maxOfOrNull { it.height } ?: minSegHPx)
        val thumbPlaceable = measurables[0].measure(Constraints.fixed(segW, segH))
        val totalH = segH + padPx * 2

        layout(totalW, totalH) {
            if (selectedIndex >= 0 && segW > 0) {
                val thumbX = padPx + (thumbPos * segW).roundToInt()
                thumbPlaceable.placeRelative(thumbX, padPx)
            }
            tabPlaceables.forEachIndexed { i, p ->
                p.placeRelative(padPx + i * segW, padPx + (segH - p.height) / 2)
            }
        }
    }
}

enum class ButtonKind { Main, Saved, Ghost, Raised, Soft, Plain, Danger }
enum class ButtonSize { Small, Regular, Large }

enum class SavePhase { Idle, Saving, Saved }

/** Exact matte palette tokens for the 「细笔清框」 button system (4 tints: 暖纸/草木/烟雨/海棠 + E-Ink). */
data class YYButtonPalette(
    val ink: Color,
    val stroke: Color,
    val strokeHi: Color,
    val strokeFaint: Color,
    val washSoft: Color,
    val washHover: Color,
    val washHoverStrong: Color,
    val washPress: Color,
    val dryFill: Color,
    val stone: Color,
    val neutralStroke: Color,
    val neutralStrokeSoft: Color,
    val neutralStrokeHi: Color,
    val neutralWash: Color,
    val dangerInk: Color,
    val dangerStroke: Color,
    val dangerWash: Color,
    val dangerWashPress: Color,
    val okInk: Color,
    val okStroke: Color,
    val okWash: Color,
    val mainBorderDp: Float,
)

@Composable
fun currentButtonPalette(): YYButtonPalette =
    yyButtonPalette(LocalTint.current.id, YY.dark, LocalEInkOn.current)

fun yyButtonPalette(tintId: String, dark: Boolean, eink: Boolean = false): YYButtonPalette {
    if (eink) {
        val fg = Color(0xFF181818)
        return YYButtonPalette(
            ink = fg, stroke = fg, strokeHi = Color.Black,
            strokeFaint = fg.copy(alpha = 0.34f),
            washSoft = fg.copy(alpha = 0.07f),
            washHover = fg.copy(alpha = 0.09f), washHoverStrong = fg.copy(alpha = 0.13f), washPress = fg.copy(alpha = 0.16f),
            dryFill = Color(0xFFEFEFE9), stone = Color(0xFFDFDED8),
            neutralStroke = fg.copy(alpha = 0.34f), neutralStrokeSoft = fg.copy(alpha = 0.24f), neutralStrokeHi = fg, neutralWash = fg.copy(alpha = 0.06f),
            dangerInk = fg, dangerStroke = fg, dangerWash = fg.copy(alpha = 0.08f), dangerWashPress = fg.copy(alpha = 0.15f),
            okInk = fg, okStroke = fg, okWash = fg.copy(alpha = 0.07f),
            mainBorderDp = 1.15f,
        )
    }
    val dryFill = if (dark) Color.White.copy(alpha = 0.02f) else Color.White.copy(alpha = 0.68f)
    val stone = if (dark) Color.White.copy(alpha = 0.06f) else Color(0xFFF0ECE4)
    val neutralStroke = if (dark) Color.White.copy(alpha = 0.14f) else Color(0xFF504436).copy(alpha = 0.17f)
    val neutralStrokeSoft = if (dark) Color.White.copy(alpha = 0.10f) else Color(0xFF504436).copy(alpha = 0.13f)
    val neutralStrokeHi = if (dark) Color.White.copy(alpha = 0.28f) else Color(0xFF504436).copy(alpha = 0.34f)
    val neutralWash = if (dark) Color.White.copy(alpha = 0.05f) else Color(0xFF504436).copy(alpha = 0.045f)
    val dangerInk = if (dark) Color(0xFFE48D7E) else Color(0xFFB44B40)
    val dangerStroke = dangerInk.copy(alpha = if (dark) 0.38f else 0.35f)
    val dangerWash = dangerInk.copy(alpha = if (dark) 0.12f else 0.075f)
    val dangerWashPress = dangerInk.copy(alpha = if (dark) 0.20f else 0.14f)
    val okInk = if (dark) Color(0xFF6FC797) else Color(0xFF327F56)
    val okStroke = okInk.copy(alpha = if (dark) 0.42f else 0.38f)
    val okWash = okInk.copy(alpha = if (dark) 0.12f else 0.08f)
    val mainBw = 1f

    if (dark) {
        val base = when (tintId) {
            "sage" -> Color(0xFFA4CFAF)
            "mist" -> Color(0xFFA8C6DC)
            "blush" -> Color(0xFFE2B4BB)
            "camel" -> Color(0xFFDBB790)
            else -> if (isCustomTint(tintId)) tintHexColor(resolveTintPalette(tintId).dark.buttonInk, Color(0xFFDBB790)) else Color(0xFFDBB790)
        }
        return YYButtonPalette(
            ink = base,
            stroke = base.copy(alpha = 0.44f),
            strokeHi = base.copy(alpha = 0.78f),
            strokeFaint = base.copy(alpha = 0.22f),
            washSoft = base.copy(alpha = 0.11f),
            washHover = base.copy(alpha = 0.115f),
            washHoverStrong = base.copy(alpha = 0.17f),
            washPress = base.copy(alpha = 0.18f),
            dryFill = dryFill, stone = stone,
            neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
            dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
            okInk = okInk, okStroke = okStroke, okWash = okWash,
            mainBorderDp = mainBw,
        )
    }

    return when (tintId) {
        "sage" -> {
            val w = Color(0xFF4F7657)
            YYButtonPalette(
                ink = Color(0xFF446A4D),
                stroke = Color(0xFF8FB097), strokeHi = w, strokeFaint = w.copy(alpha = 0.22f),
                washSoft = w.copy(alpha = 0.08f), washHover = w.copy(alpha = 0.09f), washHoverStrong = w.copy(alpha = 0.14f), washPress = w.copy(alpha = 0.15f),
                dryFill = dryFill, stone = stone,
                neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                okInk = okInk, okStroke = okStroke, okWash = okWash,
                mainBorderDp = mainBw,
            )
        }
        "mist" -> {
            val w = Color(0xFF4F6D88)
            YYButtonPalette(
                ink = Color(0xFF44627C),
                stroke = Color(0xFF8FA9BF), strokeHi = w, strokeFaint = w.copy(alpha = 0.22f),
                washSoft = w.copy(alpha = 0.08f), washHover = w.copy(alpha = 0.09f), washHoverStrong = w.copy(alpha = 0.14f), washPress = w.copy(alpha = 0.15f),
                dryFill = dryFill, stone = stone,
                neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                okInk = okInk, okStroke = okStroke, okWash = okWash,
                mainBorderDp = mainBw,
            )
        }
        "blush" -> {
            val w = Color(0xFFA5656F)
            val s = Color(0xFF955661)
            YYButtonPalette(
                ink = Color(0xFF8C4E59),
                stroke = Color(0xFFBE8992), strokeHi = s, strokeFaint = s.copy(alpha = 0.22f),
                washSoft = w.copy(alpha = 0.078f), washHover = w.copy(alpha = 0.085f), washHoverStrong = w.copy(alpha = 0.135f), washPress = w.copy(alpha = 0.145f),
                dryFill = dryFill, stone = stone,
                neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                okInk = okInk, okStroke = okStroke, okWash = okWash,
                mainBorderDp = mainBw,
            )
        }
        "camel" -> {
            val w = Color(0xFF8A653F)
            YYButtonPalette(
                ink = Color(0xFF7B5937),
                stroke = Color(0xFFBFA07E), strokeHi = w, strokeFaint = w.copy(alpha = 0.22f),
                washSoft = w.copy(alpha = 0.08f), washHover = w.copy(alpha = 0.09f), washHoverStrong = w.copy(alpha = 0.14f), washPress = w.copy(alpha = 0.15f),
                dryFill = dryFill, stone = stone,
                neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                okInk = okInk, okStroke = okStroke, okWash = okWash,
                mainBorderDp = mainBw,
            )
        }
        else -> {
            if (isCustomTint(tintId)) {
                val p = resolveTintPalette(tintId).light
                val w = tintHexColor(p.buttonWashBase)
                val s = tintHexColor(p.buttonStrokeHi)
                YYButtonPalette(
                    ink = tintHexColor(p.buttonInk),
                    stroke = tintHexColor(p.buttonStroke), strokeHi = s, strokeFaint = s.copy(alpha = 0.22f),
                    washSoft = w.copy(alpha = 0.08f), washHover = w.copy(alpha = 0.09f), washHoverStrong = w.copy(alpha = 0.14f), washPress = w.copy(alpha = 0.15f),
                    dryFill = dryFill, stone = stone,
                    neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                    dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                    okInk = okInk, okStroke = okStroke, okWash = okWash,
                    mainBorderDp = mainBw,
                )
            } else {
                val w = Color(0xFF8A653F)
                YYButtonPalette(
                    ink = Color(0xFF7B5937),
                    stroke = Color(0xFFBFA07E), strokeHi = w, strokeFaint = w.copy(alpha = 0.22f),
                    washSoft = w.copy(alpha = 0.08f), washHover = w.copy(alpha = 0.09f), washHoverStrong = w.copy(alpha = 0.14f), washPress = w.copy(alpha = 0.15f),
                    dryFill = dryFill, stone = stone,
                    neutralStroke = neutralStroke, neutralStrokeSoft = neutralStrokeSoft, neutralStrokeHi = neutralStrokeHi, neutralWash = neutralWash,
                    dangerInk = dangerInk, dangerStroke = dangerStroke, dangerWash = dangerWash, dangerWashPress = dangerWashPress,
                    okInk = okInk, okStroke = okStroke, okWash = okWash,
                    mainBorderDp = mainBw,
                )
            }
        }
    }
}

/** Matte monoline-framed buttons (`细笔清框`). */
/** Action label with a trailing ↗ (`Icons.external`) glyph indicating it opens a picker, sheet, or dialog. */
@Composable
fun YYOpenLabel(
    title: String,
    style: TextStyle,
    color: Color,
    iconSize: Dp = YY.s(8.5f),
    spacing: Dp = YY.s(3f),
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(spacing),
    ) {
        Text(title, style = style, color = color, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
        Icon(Icons.external, null, tint = color.copy(alpha = 0.75f), modifier = Modifier.size(iconSize))
    }
}

@Composable
fun YYButton(
    title: String,
    kind: ButtonKind = ButtonKind.Plain,
    size: ButtonSize = ButtonSize.Regular,
    wide: Boolean = false,
    enabled: Boolean = true,
    icon: ImageVector? = null,
    trailingIcon: ImageVector? = null,
    hint: String? = null,
    savePhase: SavePhase? = null,
    saved: Boolean = false,
    savedTitle: String? = null,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val height = when (size) { ButtonSize.Small -> 26f; ButtonSize.Regular -> 32f; ButtonSize.Large -> 40f }
    val corner = when (size) { ButtonSize.Small -> 8.dp; ButtonSize.Regular -> 9.dp; ButtonSize.Large -> 11.dp }
    val shape = RoundedCornerShape(corner)
    val font = when (size) { ButtonSize.Small -> 11f; ButtonSize.Regular -> 12f; ButtonSize.Large -> 13.5f }
    val pad = when (size) {
        ButtonSize.Small -> 10f
        ButtonSize.Regular -> if (kind == ButtonKind.Ghost) 12f else 14f
        ButtonSize.Large -> 18f
    }
    val tintId = LocalTint.current.id
    val dark = YY.dark
    val eink = LocalEInkOn.current
    val instant = eink || YYMotion.isReduceMotion()
    val p = yyButtonPalette(tintId, dark, eink)

    val resolvedStage: SavePhase? = when {
        savePhase != null -> savePhase
        saved -> SavePhase.Saved
        else -> null
    }
    val isSavedSurface = kind == ButtonKind.Saved || resolvedStage == SavePhase.Saved
    val isBusyOrSaved = kind == ButtonKind.Saved || (resolvedStage != null && resolvedStage != SavePhase.Idle)
    val canInteract = enabled && !isBusyOrSaved

    val source = remember { MutableInteractionSource() }
    val hovered by source.collectIsHoveredAsState()
    val pressed by source.collectIsPressedAsState()
    val activeHover = hovered && canInteract
    val activePress = pressed && canInteract
    val engaged = activeHover || activePress

    val surfaceSpec = tween<Color>(if (instant) 0 else 180, easing = YYMotion.EaseOut)
    val targetFg = when {
        isSavedSurface -> p.okInk
        kind == ButtonKind.Main || kind == ButtonKind.Soft -> p.ink
        kind == ButtonKind.Ghost -> if (engaged) YY.c.t1 else YY.c.t3
        kind == ButtonKind.Danger -> p.dangerInk
        else -> YY.c.t1
    }
    val targetBg = when {
        isSavedSurface -> p.okWash
        kind == ButtonKind.Main -> when { activePress -> p.washPress; activeHover -> p.washHover; else -> p.dryFill }
        kind == ButtonKind.Raised -> when { activePress -> p.stone; activeHover -> p.neutralWash; else -> p.dryFill }
        kind == ButtonKind.Plain -> when { activePress -> p.stone; activeHover -> p.neutralWash; else -> Color.Transparent }
        kind == ButtonKind.Soft -> when { activePress -> p.washPress; activeHover -> p.washHoverStrong; else -> p.washSoft }
        kind == ButtonKind.Ghost -> when { activePress -> p.stone; activeHover -> p.neutralWash; else -> Color.Transparent }
        kind == ButtonKind.Danger -> when { activePress -> p.dangerWashPress; activeHover -> p.dangerWash; else -> p.dryFill }
        else -> Color.Transparent
    }
    val targetLine = when {
        isSavedSurface -> p.okStroke
        kind == ButtonKind.Ghost -> Color.Transparent
        kind == ButtonKind.Main -> if (engaged) p.strokeHi else p.stroke
        kind == ButtonKind.Raised -> if (engaged) p.neutralStrokeHi else p.neutralStroke
        kind == ButtonKind.Plain -> if (engaged) p.neutralStrokeHi else p.neutralStrokeSoft
        kind == ButtonKind.Soft -> if (engaged) p.stroke else p.strokeFaint
        kind == ButtonKind.Danger -> if (engaged) p.dangerInk else p.dangerStroke
        else -> Color.Transparent
    }
    val fg by androidx.compose.animation.animateColorAsState(targetFg, surfaceSpec, label = "yyBtnFg")
    val bg by androidx.compose.animation.animateColorAsState(targetBg, surfaceSpec, label = "yyBtnBg")
    val line by androidx.compose.animation.animateColorAsState(targetLine, surfaceSpec, label = "yyBtnLine")
    val lineWidth = when {
        kind == ButtonKind.Ghost && !isSavedSurface -> 0.dp
        kind == ButtonKind.Main && !isSavedSurface -> p.mainBorderDp.dp
        else -> 1.dp
    }

    Box(
        modifier
            .then(if (wide) Modifier.fillMaxWidth() else Modifier)
            .widthIn(min = 44.dp)
            .heightIn(min = 44.dp)
            .hoverable(source, enabled = canInteract)
            .then(if (canInteract) Modifier.pointerHoverIcon(PointerIcon.Hand) else Modifier)
            .clickable(interactionSource = source, indication = null, enabled = canInteract, role = androidx.compose.ui.semantics.Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .then(if (wide) Modifier.fillMaxWidth() else Modifier)
                .heightIn(min = YY.s(height))
                .then(if (canInteract && !instant) Modifier.pressScale(source, 0.975f) else Modifier)
                .alpha(if (enabled || isBusyOrSaved) 1f else 0.38f)
                .clip(shape)
                .background(bg)
                .then(if (lineWidth > 0.dp) Modifier.border(lineWidth, line, shape) else Modifier)
                .padding(horizontal = YY.s(pad), vertical = YY.s(4)),
            contentAlignment = Alignment.Center,
        ) {
            val weight = when {
                kind == ButtonKind.Ghost || kind == ButtonKind.Plain -> FontWeight.Normal
                else -> FontWeight.Medium
            }
            if (resolvedStage != null) {
                val activeIdx = resolvedStage.ordinal
                Box(contentAlignment = Alignment.Center) {
                    StageLayerBox(layerIdx = 0, activeIdx = activeIdx, instant = instant) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(5), Alignment.CenterHorizontally),
                        ) {
                            if (icon != null) Icon(icon, null, tint = fg, modifier = Modifier.size(YY.s(font + 1.5f)))
                            if (trailingIcon != null) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(YY.s(3f)),
                                ) {
                                    Text(title, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                                    Icon(trailingIcon, null, tint = fg.copy(alpha = 0.75f), modifier = Modifier.size(YY.s(font - 3f)))
                                }
                            } else {
                                Text(title, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                            }
                            if (hint != null) {
                                Text(hint, style = YY.font(10.5f), color = p.ink.copy(alpha = 0.5f), maxLines = 1, softWrap = false)
                            }
                        }
                    }
                    StageLayerBox(layerIdx = 1, activeIdx = activeIdx, instant = instant) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        ) {
                            YYButtonSpinnerCanvas(color = p.ink, active = resolvedStage == SavePhase.Saving && !instant)
                            Text(t("保存中"), style = YY.font(font, FontWeight.Medium, tnum = true), color = p.ink, maxLines = 1, softWrap = false)
                        }
                    }
                    StageLayerBox(layerIdx = 2, activeIdx = activeIdx, instant = instant) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        ) {
                            YYButtonCheckmarkCanvas(color = p.okInk, drawn = resolvedStage == SavePhase.Saved, instant = instant)
                            Text(savedTitle ?: t("已保存"), style = YY.font(font, FontWeight.Medium, tnum = true), color = p.okInk, maxLines = 1, softWrap = false)
                        }
                    }
                }
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(5), Alignment.CenterHorizontally),
                ) {
                    val activeIcon = if (isSavedSurface) Icons.check else icon
                    val activeText = if (isSavedSurface) (savedTitle ?: t("已保存")) else title
                    if (activeIcon != null) Icon(activeIcon, null, tint = fg, modifier = Modifier.size(YY.s(font + 1.5f)))
                    if (trailingIcon != null && !isSavedSurface) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(YY.s(3f)),
                        ) {
                            Text(activeText, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                            Icon(trailingIcon, null, tint = fg.copy(alpha = 0.75f), modifier = Modifier.size(YY.s(font - 3f)))
                        }
                    } else {
                        Text(activeText, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                    }
                    if (hint != null && !isSavedSurface) {
                        Text(hint, style = YY.font(10.5f), color = if (kind == ButtonKind.Main) p.ink.copy(alpha = 0.5f) else YY.c.t3, maxLines = 1, softWrap = false)
                    }
                }
            }
        }
    }
}

@Composable
private fun StageLayerBox(
    layerIdx: Int,
    activeIdx: Int,
    instant: Boolean,
    content: @Composable () -> Unit,
) {
    val visible = layerIdx == activeIdx
    val spec = tween<Float>(if (instant) 0 else YYDuration.Popover, easing = YYMotion.EaseOut)
    val alpha by animateFloatAsState(if (visible) 1f else 0f, spec, label = "stageAlpha")
    val dyDp by animateFloatAsState(if (instant || visible) 0f else if (layerIdx < activeIdx) -5f else 5f, spec, label = "stageDy")
    val scale by animateFloatAsState(if (instant || visible) 1f else 0.96f, spec, label = "stageScale")
    val density = LocalDensity.current
    Box(
        Modifier
            .graphicsLayer {
                this.alpha = alpha
                this.translationY = with(density) { dyDp.dp.toPx() }
                this.scaleX = scale
                this.scaleY = scale
            },
        contentAlignment = Alignment.Center,
    ) {
        content()
    }
}

@Composable
private fun YYButtonSpinnerCanvas(color: Color, active: Boolean) {
    val angle = if (active) {
        val transition = rememberInfiniteTransition(label = "yySaveSpin")
        val anim by transition.animateFloat(
            initialValue = 0f,
            targetValue = 360f,
            animationSpec = infiniteRepeatable(tween(680, easing = LinearEasing), RepeatMode.Restart),
            label = "yySaveSpinAngle",
        )
        anim
    } else {
        0f
    }
    Canvas(Modifier.size(14.dp)) {
        val sw = 1.5.dp.toPx()
        val pad = sw / 2f + 1.dp.toPx()
        val arcSize = Size((this.size.width - pad * 2f).coerceAtLeast(0f), (this.size.height - pad * 2f).coerceAtLeast(0f))
        drawCircle(color = color.copy(alpha = 0.25f), radius = arcSize.minDimension / 2f, style = Stroke(width = sw))
        drawArc(
            color = color,
            startAngle = angle - 90f,
            sweepAngle = 90f,
            useCenter = false,
            topLeft = Offset(pad, pad),
            size = arcSize,
            style = Stroke(width = sw, cap = StrokeCap.Round),
        )
    }
}

@Composable
private fun YYButtonCheckmarkCanvas(color: Color, drawn: Boolean, instant: Boolean) {
    val progress by animateFloatAsState(
        targetValue = if (drawn) 1f else 0f,
        animationSpec = if (instant) tween(0) else if (drawn) tween(YYDuration.Standard, easing = YYMotion.EaseOut) else YYMotion.press(),
        label = "yyCheckTrim",
    )
    Canvas(Modifier.size(14.dp)) {
        if (progress <= 0.001f) return@Canvas
        val sx = this.size.width / 16f
        val sy = this.size.height / 16f
        val full = Path().apply {
            moveTo(3f * sx, 8.5f * sy)
            lineTo(6.5f * sx, 12f * sy)
            lineTo(13f * sx, 4.5f * sy)
        }
        val segment = Path()
        val measure = PathMeasure()
        measure.setPath(full, false)
        measure.getSegment(0f, measure.length * progress, segment, true)
        drawPath(
            path = segment,
            color = color,
            style = Stroke(width = 1.75.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
    }
}

/** A small grey label. */
@Composable
fun YYTag(text: String, icon: ImageVector? = null) {
    Row(
        Modifier.clip(RoundedCornerShape(YY.s(5))).background(YY.c.inset).padding(horizontal = YY.s(5), vertical = YY.s(1.5f)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(3)),
    ) {
        if (icon != null) Icon(icon, null, tint = YY.c.t2, modifier = Modifier.size(YY.s(10)))
        Text(text, style = YY.font(10f, FontWeight.Medium), color = YY.c.t2)
    }
}

/** Compact drag pill for modal sheets (Material 3's default DragHandle adds 48dp of vertical padding). */
@Composable
fun YYSheetDragHandle(top: Dp = 10.dp, bottom: Dp = 8.dp) {
    SyncDialogSystemBars()
    Box(
        Modifier.fillMaxWidth().padding(top = top, bottom = bottom),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(width = 36.dp, height = 4.dp)
                .clip(CircleShape)
                .background(YY.c.t3.copy(alpha = 0.35f)),
        )
    }
}

/** A sheet's own title with × on the right. */
@Composable
fun YYSheetHeader(title: String, subtitle: String? = null, close: () -> Unit) {
    val gap = YY.s(8)
    Row(
        // No side padding of its own: the sheet's edge is the edge, so × sits right against it.
        Modifier.fillMaxWidth().padding(bottom = YY.s(4)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        Layout(
            content = {
                Text(title, style = YY.font(14f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (subtitle != null) Text(subtitle, style = YY.font(10f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
            },
            modifier = Modifier.weight(1f),
        ) { measurables, constraints ->
            val maxW = constraints.maxWidth
            val gapPx = gap.roundToPx()
            if (measurables.size == 1) {
                val tPlace = measurables[0].measure(Constraints(0, maxW, 0, constraints.maxHeight))
                layout(maxW, tPlace.height) { tPlace.placeRelative(0, 0) }
            } else {
                val tIdeal = measurables[0].maxIntrinsicWidth(constraints.maxHeight)
                val sIdeal = measurables[1].maxIntrinsicWidth(constraints.maxHeight)
                val tMax: Int
                val sMax: Int
                if (tIdeal + gapPx + sIdeal <= maxW) {
                    tMax = tIdeal
                    sMax = sIdeal
                } else {
                    val avail = (maxW - gapPx).coerceAtLeast(0)
                    val cap = (avail * 0.38f).toInt()
                    when {
                        sIdeal <= cap -> { sMax = sIdeal; tMax = avail - sMax }
                        tIdeal <= cap -> { tMax = tIdeal; sMax = avail - tMax }
                        else -> { tMax = (avail * 0.65f).toInt(); sMax = avail - tMax }
                    }
                }
                val tPlace = measurables[0].measure(Constraints(0, tMax.coerceIn(0, maxW), 0, constraints.maxHeight))
                val sPlace = measurables[1].measure(Constraints(0, sMax.coerceIn(0, maxW), 0, constraints.maxHeight))
                val h = max(tPlace.height, sPlace.height)
                layout(maxW, h) {
                    tPlace.placeRelative(0, (h - tPlace.height) / 2)
                    sPlace.placeRelative(tPlace.width + gapPx, (h - sPlace.height) / 2)
                }
            }
        }
        Box(
            Modifier.size(44.dp).pressable(label = t("关闭"), scale = 0.9f, onClick = close),
            contentAlignment = Alignment.CenterEnd,
        ) {
            Box(Modifier.size(YY.s(28)).clip(CircleShape).background(YY.c.inset), contentAlignment = Alignment.Center) {
                Icon(Icons.close, t("关闭"), tint = YY.c.t2, modifier = Modifier.size(YY.s(11)))
            }
        }
    }
}

/** A thin progress bar in the tint, drawn without per-frame layout. */
@Composable
fun ProgressLine(value: Double, height: Dp = 3.dp, modifier: Modifier = Modifier) {
    // A new value grows to its length instead of jumping there.
    val shown = androidx.compose.animation.core.animateFloatAsState(value.coerceIn(0.0, 1.0).toFloat(), YYMotion.standard(), label = "progress")
    val track = YY.c.inset
    val fill = YY.tint.fill
    Box(
        modifier.fillMaxWidth().height(height).clip(CircleShape).drawBehind {
            val r = CornerRadius(size.height / 2f)
            drawRoundRect(track, cornerRadius = r)
            val w = size.width * shown.value
            if (w > 0f) drawRoundRect(fill, size = Size(w, size.height), cornerRadius = r)
        },
    )
}

