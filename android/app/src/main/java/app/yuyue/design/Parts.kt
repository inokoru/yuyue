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
    val eink = if (Prefs.isReady) rememberPref("eink.on", false).value else false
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
        animationSpec = YYMotion.quick(),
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
    val thumbPos by androidx.compose.animation.core.animateFloatAsState(
        targetValue = selectedIndex.coerceAtLeast(0).toFloat(),
        animationSpec = YYMotion.quick(),
        label = "segmentThumb",
    )
    val pad = 3.dp
    val minSegHeight = YY.s(if (small) 22 else 26)
    val hPad = if (small) YY.s(8) else YY.s(6)
    val vPad = YY.s(2)
    val fontSize = if (small) 10f else 11f
    val borderColor = YY.c.line

    Layout(
        modifier = modifier
            .clip(CircleShape)
            .background(YY.c.inset, CircleShape)
            .border(0.5.dp, borderColor, CircleShape),
        content = {
            // Child 0: sliding active capsule thumb
            Box(
                Modifier
                    .background(YY.c.card, CircleShape)
                    .border(0.5.dp, borderColor.copy(alpha = 0.7f), CircleShape),
            )
            // Children 1..N: equal-width segment tabs
            for ((value, title) in items) {
                val on = value == selection
                val ink by androidx.compose.animation.animateColorAsState(if (on) YY.c.t1 else YY.c.t2, YYMotion.quick(), label = "segmentInk")
                val interaction = remember { MutableInteractionSource() }
                Box(
                    Modifier
                        .clip(CircleShape)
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

@Stable
class SaveFeedbackState(
    private val scope: CoroutineScope,
    private val reduceMotionProvider: () -> Boolean,
) {
    var phase by mutableStateOf(SavePhase.Idle)
        private set
    private var job: Job? = null

    fun trigger() {
        job?.cancel()
        if (reduceMotionProvider()) {
            phase = SavePhase.Saved
            job = scope.launch {
                delay(1400)
                phase = SavePhase.Idle
            }
            return
        }
        phase = SavePhase.Saving
        job = scope.launch {
            delay(460)
            phase = SavePhase.Saved
            delay(1650)
            phase = SavePhase.Idle
        }
    }

    fun reset() {
        job?.cancel()
        job = null
        if (phase != SavePhase.Idle) phase = SavePhase.Idle
    }
}

@Composable
fun rememberSaveFeedback(): SaveFeedbackState {
    val scope = rememberCoroutineScope()
    val reduce = YYMotion.isReduceMotion()
    return remember(scope) { SaveFeedbackState(scope) { reduce } }
}

private data class PrimaryButtonPalette(
    val fill: Color,
    val hoverFill: Color,
    val ink: Color,
    val edge: Color,
    val hoverEdge: Color,
    val shadow: Color,
)

private fun primaryButtonPalette(tintId: String, dark: Boolean): PrimaryButtonPalette =
    if (dark) {
        when (tintId) {
            "sage" -> PrimaryButtonPalette(Color(0xFF252D25), Color(0xFF303C30), Color(0xFF82B492), Color(0xFF3A4A3A), Color(0xFF4C624C), Color.Black)
            "mist" -> PrimaryButtonPalette(Color(0xFF252D35), Color(0xFF303B46), Color(0xFF8CAEC2), Color(0xFF3A4A5A), Color(0xFF4C6276), Color.Black)
            "blush" -> PrimaryButtonPalette(Color(0xFF332A2A), Color(0xFF423535), Color(0xFFCC8A94), Color(0xFF5A4A4A), Color(0xFF725C5C), Color.Black)
            else -> PrimaryButtonPalette(Color(0xFF2D2722), Color(0xFF3C332C), Color(0xFFC89B70), Color(0xFF5A4A3A), Color(0xFF725D49), Color.Black)
        }
    } else {
        when (tintId) {
            "sage" -> PrimaryButtonPalette(Color(0xFFDEEBE1), Color(0xFFCEE0D2), Color(0xFF4F7657), Color(0xFF9EBDA6), Color(0xFF88AD92), Color(0xFF4F7657))
            "mist" -> PrimaryButtonPalette(Color(0xFFDDE7F0), Color(0xFFCDDBE8), Color(0xFF4F6D88), Color(0xFF9FB2C5), Color(0xFF89A1B8), Color(0xFF4F6D88))
            "blush" -> PrimaryButtonPalette(Color(0xFFF2DFE1), Color(0xFFE6CDD0), Color(0xFFA5656F), Color(0xFFD2A1A7), Color(0xFFC28C93), Color(0xFFA5656F))
            else -> PrimaryButtonPalette(Color(0xFFF2E7DB), Color(0xFFE5D5C4), Color(0xFF8A653F), Color(0xFFD4B396), Color(0xFFC39E7D), Color(0xFF8A653F))
        }
    }

/** The app's pill buttons (`方案 A · 温润纸笺 · 语阅原味精修`):
 *  - `Main`: warm paper wash (`--tint-wash`), `0.75dp` hairline (`--tint-edge`), `1dp` top inner porcelain rim,
 *    tucked warm shadow, crisp hover + pointing-hand cursor, `0.97` press physics, and optional 3-stage
 *    `Idle → Saving (spinner + 保存中) → Saved (jade wash + drawn ✓ 已保存)` choreography.
 *  - `Ghost`: borderless quiet companion (`取消` / `关闭`) that reveals a warm `inset` capsule on hover.
 *  - `Raised` / `Plain` / `Danger` / `Soft`: matching warm capsules. */
@Composable
fun YYButton(
    title: String,
    kind: ButtonKind = ButtonKind.Plain,
    size: ButtonSize = ButtonSize.Regular,
    wide: Boolean = false,
    enabled: Boolean = true,
    icon: ImageVector? = null,
    hint: String? = null,
    savePhase: SavePhase? = null,
    saved: Boolean = false,
    savedTitle: String? = null,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    val height = when (size) { ButtonSize.Small -> 26f; ButtonSize.Regular -> 30f; ButtonSize.Large -> 38f }
    val font = when (size) { ButtonSize.Small -> 11f; ButtonSize.Regular -> 12f; ButtonSize.Large -> 13.5f }
    val pad = when (size) {
        ButtonSize.Small -> 11f
        ButtonSize.Regular -> if (kind == ButtonKind.Ghost) 12f else 14f
        ButtonSize.Large -> 20f
    }
    val tint = YY.tint
    val tintId = LocalTint.current.id
    val dark = YY.dark
    val eink = if (Prefs.isReady) rememberPref("eink.on", false).value else false
    val instant = YYMotion.isReduceMotion()
    val primarySpec = primaryButtonPalette(tintId, dark)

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
    val activeHover = hovered && canInteract

    val surfaceSpec = tween<Color>(if (eink) 0 else 180, easing = YYMotion.EaseOut)
    val targetFg = when {
        isSavedSurface -> YY.c.ok
        kind == ButtonKind.Main -> primarySpec.ink
        kind == ButtonKind.Ghost -> if (activeHover) YY.c.t1 else YY.c.t2
        kind == ButtonKind.Soft -> tint.accent
        kind == ButtonKind.Danger -> YY.c.danger
        else -> YY.c.t1
    }
    val targetBg = when {
        isSavedSurface -> YY.c.ok.copy(alpha = if (dark) 0.14f else 0.12f)
        kind == ButtonKind.Main -> if (activeHover) primarySpec.hoverFill else primarySpec.fill
        kind == ButtonKind.Ghost -> if (activeHover) YY.c.inset else Color.Transparent
        kind == ButtonKind.Soft -> if (activeHover) primarySpec.hoverFill else tint.accentSoft
        kind == ButtonKind.Danger -> if (activeHover) (if (dark) Color(0xFF4A2E2C) else Color(0xFFFAE9E5)) else YY.c.pill
        else -> if (activeHover) (if (dark) Color(0xFF3A3B3E) else Color(0xFFEEEAE3)) else YY.c.pill
    }
    val targetLine = when {
        isSavedSurface -> YY.c.ok.copy(alpha = if (dark) 0.32f else 0.28f)
        kind == ButtonKind.Ghost -> Color.Transparent
        kind == ButtonKind.Main -> if (activeHover) primarySpec.hoverEdge else primarySpec.edge
        kind == ButtonKind.Soft -> tint.edge
        kind == ButtonKind.Danger -> if (activeHover) YY.c.danger.copy(alpha = 0.28f) else YY.c.pillLine
        else -> if (activeHover && !dark) Color(0x3D50412D) else YY.c.pillLine
    }
    val fg by androidx.compose.animation.animateColorAsState(targetFg, surfaceSpec, label = "yyBtnFg")
    val bg by androidx.compose.animation.animateColorAsState(targetBg, surfaceSpec, label = "yyBtnBg")
    val line by androidx.compose.animation.animateColorAsState(targetLine, surfaceSpec, label = "yyBtnLine")
    val lineWidth = when {
        kind == ButtonKind.Ghost -> 0.dp
        kind == ButtonKind.Main || isSavedSurface -> 0.75.dp
        else -> 0.5.dp
    }
    val showHighlight = kind == ButtonKind.Main && !isSavedSurface && !eink
    val highlightAlpha = if (dark) 0.06f else 0.55f
    val shadowElev = when {
        eink || isSavedSurface || kind != ButtonKind.Main -> 0.dp
        dark -> 2.dp
        activeHover -> 3.5.dp
        else -> 2.5.dp
    }
    val shadowTint = if (dark) Color.Black.copy(alpha = 0.35f) else primarySpec.shadow.copy(alpha = if (activeHover) 0.32f else 0.24f)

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
                .then(if (canInteract) Modifier.pressScale(source, 0.97f) else Modifier)
                .alpha(if (enabled || isBusyOrSaved) 1f else 0.42f)
                .shadow(shadowElev, CircleShape, ambientColor = shadowTint, spotColor = shadowTint)
                .clip(CircleShape)
                .background(bg)
                .drawBehind {
                    if (showHighlight) {
                        val w = this.size.width
                        val h = this.size.height
                        val insetPx = lineWidth.toPx()
                        val innerW = (w - insetPx * 2f).coerceAtLeast(0f)
                        val innerH = (h - insetPx * 2f).coerceAtLeast(0f)
                        if (innerW > 0f && innerH > 0f) {
                            val r = innerH / 2f
                            val topShift = 1.dp.toPx()
                            val innerRect = Rect(insetPx, insetPx, insetPx + innerW, insetPx + innerH)
                            val clipOutline = Path().apply {
                                addRoundRect(RoundRect(innerRect, CornerRadius(r, r)))
                            }
                            val crescent = Path().apply {
                                fillType = PathFillType.EvenOdd
                                addRoundRect(RoundRect(innerRect, CornerRadius(r, r)))
                                addRoundRect(RoundRect(innerRect.translate(0f, topShift), CornerRadius(r, r)))
                            }
                            clipPath(clipOutline) {
                                drawPath(crescent, Color.White.copy(alpha = highlightAlpha))
                            }
                        }
                    }
                }
                .then(if (lineWidth > 0.dp) Modifier.border(lineWidth, line, CircleShape) else Modifier)
                .padding(horizontal = YY.s(pad), vertical = YY.s(4)),
            contentAlignment = Alignment.Center,
        ) {
            val weight = when {
                kind == ButtonKind.Main || isSavedSurface -> FontWeight.SemiBold
                kind == ButtonKind.Ghost || kind == ButtonKind.Danger -> FontWeight.Medium
                else -> FontWeight.Normal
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
                            Text(title, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                            if (hint != null) {
                                Text(hint, style = YY.font(10.5f), color = primarySpec.ink.copy(alpha = 0.6f), maxLines = 1, softWrap = false)
                            }
                        }
                    }
                    StageLayerBox(layerIdx = 1, activeIdx = activeIdx, instant = instant) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        ) {
                            YYButtonSpinnerCanvas(color = primarySpec.ink, active = resolvedStage == SavePhase.Saving && !instant)
                            Text(t("保存中"), style = YY.font(font, FontWeight.SemiBold, tnum = true), color = primarySpec.ink, maxLines = 1, softWrap = false)
                        }
                    }
                    StageLayerBox(layerIdx = 2, activeIdx = activeIdx, instant = instant) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                        ) {
                            YYButtonCheckmarkCanvas(color = YY.c.ok, drawn = resolvedStage == SavePhase.Saved, instant = instant)
                            Text(savedTitle ?: t("已保存"), style = YY.font(font, FontWeight.SemiBold, tnum = true), color = YY.c.ok, maxLines = 1, softWrap = false)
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
                    Text(activeText, style = YY.font(font, weight, tnum = true), color = fg, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis)
                    if (hint != null && !isSavedSurface) {
                        Text(hint, style = YY.font(10.5f), color = if (kind == ButtonKind.Main) primarySpec.ink.copy(alpha = 0.6f) else YY.c.t3, maxLines = 1, softWrap = false)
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
    val spec = tween<Float>(if (instant) 0 else 190, easing = YYMotion.EaseOut)
    val alpha by animateFloatAsState(if (visible) 1f else 0f, spec, label = "stageAlpha")
    val dyDp by animateFloatAsState(if (instant || visible) 0f else if (layerIdx < activeIdx) -5f else 5f, spec, label = "stageDy")
    val scale by animateFloatAsState(if (instant || visible) 1f else 0.96f, spec, label = "stageScale")
    val blurDp by animateFloatAsState(if (instant || visible) 0f else 2f, spec, label = "stageBlur")
    val density = LocalDensity.current
    Box(
        Modifier
            .graphicsLayer {
                this.alpha = alpha
                this.translationY = with(density) { dyDp.dp.toPx() }
                this.scaleX = scale
                this.scaleY = scale
            }
            .then(if (blurDp > 0.05f) Modifier.blur(blurDp.dp) else Modifier),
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
        animationSpec = if (instant) tween(0) else if (drawn) tween(260, easing = YYMotion.EaseOut) else tween(10),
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
            Modifier.size(44.dp).pressable(label = t("关上"), scale = 0.9f, onClick = close),
            contentAlignment = Alignment.CenterEnd,
        ) {
            Box(Modifier.size(YY.s(28)).clip(CircleShape).background(YY.c.inset), contentAlignment = Alignment.Center) {
                Icon(Icons.close, t("关上"), tint = YY.c.t2, modifier = Modifier.size(YY.s(11)))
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

