package app.yuyue.reader

import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.layout.Layout
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.animation.SizeTransform
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.design.rememberPref
import app.yuyue.t
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.LayoutMode
import uniffi.yuyue_core.WritingDirection
import kotlin.math.roundToInt

/** Independent reading brightness & eye-care preference keys on Android. */
object ReaderBrightness {
    const val FOLLOW_KEY = "reader.brightnessFollowSystem"
    const val VALUE_KEY = "reader.brightness"
    const val EYE_CARE_KEY = "reader.eyeCare"
}

/** The card under Aa, as on iPhone: paper, typeface, size, line spacing, whether this book keeps
 *  its own, and the rest under 更多. The page changes as it is set. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TypesetSheet(model: ReaderModel, dismiss: () -> Unit) {
    var more by remember { mutableStateOf(false) }
    var moreFonts by remember { mutableStateOf(false) }
    /** 调纸 open on this paper (a new one has no id yet). */
    var editing by remember { mutableStateOf<uniffi.yuyue_core.CustomPaper?>(null) }
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.card, scrimColor = androidx.compose.ui.graphics.Color.Transparent, dragHandle = { YYSheetDragHandle() }) {
        SyncDialogSystemBars()
        // 更多, 调纸 and 更多字体 come in from the right and go back to it; the sheet grows or shrinks to them.
        var lastEditing by remember { mutableStateOf(editing) }
        if (editing != null) lastEditing = editing
        val screen = when { editing != null -> 2; moreFonts -> 3; more -> 1; else -> 0 }
        val reduce = app.yuyue.design.YYMotion.isReduceMotion()
        androidx.compose.animation.AnimatedContent(
            screen,
            transitionSpec = {
                app.yuyue.design.YYMotion.push(targetState > initialState, reduce)
                    .using(SizeTransform(clip = true) { _, _ -> app.yuyue.design.YYMotion.layout() })
            },
            label = "typeset",
        ) { shown ->
            val columnModifier = if (shown == 3) {
                Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp)
            } else {
                Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 24.dp)
            }
            Column(columnModifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                when (shown) {
                    2 -> lastEditing?.let { open -> PaperEditor(model, open) { saved -> editing = null; saved?.let { model.choose(it) } } }
                    3 -> app.yuyue.me.MoreFontsContent(FontShelf.id(model.settings), back = { moreFonts = false }) { id ->
                        FontShelf.addToRow(id)
                        model.update { FontShelf.apply(id, it) }
                        FontShelf.ensure(id)
                    }
                    1 -> More(model) { more = false }
                    else -> Main(model, openMore = { more = true }, openFonts = { moreFonts = true }) { editing = it }
                }
            }
        }
    }
}

/** 紧 · 适中 · 松; null is the paper's own. */
private val spacings = listOf(1.6, null, 2.2)

/** 窄 · 适中 · 宽: `bodyWidth` 1.0 = narrow side margin (wide text), 0.5 = balanced, 0.0 = wide margin. */
internal fun bodyWidthOptions(): List<Pair<Double, String>> = listOf(
    1.0 to t("窄"),
    0.5 to t("适中"),
    0.0 to t("宽"),
)

internal fun normalizeBodyWidth(raw: Double): Double = when {
    raw >= 0.75 -> 1.0
    raw <= 0.25 -> 0.0
    else -> 0.5
}

/** 细 · 常规 · 中 · 偏粗 · 粗; null is the default regular weight (400). */
internal fun fontWeightOptions(): List<Pair<UShort?, String>> = listOf(
    300u.toUShort() to t("细"),
    null to t("常规"),
    500u.toUShort() to t("中"),
    600u.toUShort() to t("偏粗"),
    700u.toUShort() to t("粗"),
)

internal fun normalizeFontWeight(raw: UShort?): UShort? = when (val w = raw?.toInt()) {
    null -> null
    in Int.MIN_VALUE until 350 -> 300u
    in 350 until 450 -> null
    in 450 until 550 -> 500u
    in 550 until 650 -> 600u
    else -> 700u
}

internal fun composeFontWeight(raw: UShort?): FontWeight = when (normalizeFontWeight(raw)?.toInt()) {
    300 -> FontWeight.Light
    500 -> FontWeight.Medium
    600 -> FontWeight.SemiBold
    700 -> FontWeight.Bold
    else -> FontWeight.Normal
}

@Composable
private fun Main(model: ReaderModel, openMore: () -> Unit, openFonts: () -> Unit, edit: (uniffi.yuyue_core.CustomPaper) -> Unit) {
    val s = model.settings
    PaperRow(model, edit)
    app.yuyue.me.FontTiles(FontShelf.id(s), titled = false, strip = true, onMore = openFonts) { id ->
        model.update { FontShelf.apply(id, it) }
        FontShelf.ensure(id)
    }
    Row(
        Modifier.fillMaxWidth().height(40.dp).background(YY.c.inset, RoundedCornerShape(12.dp)).padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text("A", fontFamily = FontFamily.Serif, fontSize = 13.sp, color = YY.c.t1)
        Slider(
            s.fontSize.toFloat(), { v -> model.update { it.copy(fontSize = v.roundToInt().toDouble()) } }, valueRange = 12f..34f, steps = 21,
            modifier = Modifier.weight(1f).semantics { contentDescription = t("字号"); stateDescription = "${s.fontSize.roundToInt()}" },
            colors = SliderDefaults.colors(thumbColor = YY.tint.fill, activeTrackColor = YY.tint.fill, inactiveTrackColor = YY.c.line, activeTickColor = androidx.compose.ui.graphics.Color.Transparent, inactiveTickColor = androidx.compose.ui.graphics.Color.Transparent),
        )
        Text("A", fontFamily = FontFamily.Serif, fontSize = 19.sp, color = YY.c.t1)
        Text("${s.fontSize.roundToInt()}", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, style = YY.tnum, modifier = Modifier.widthIn(min = 26.dp))
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(t("字重"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
        YYSegments(
            fontWeightOptions(),
            normalizeFontWeight(s.fontWeight),
            { w -> model.update { it.copy(fontWeight = w) } },
            small = true,
            modifier = Modifier.width(220.dp),
        )
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(t("行距"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
        YYSegments(
            spacings.mapIndexed { i, _ -> i to listOf(t("紧凑"), t("适中"), t("宽松"))[i] },
            spacings.indexOf(s.lineHeight).takeIf { it >= 0 } ?: 1, { i -> model.update { it.copy(lineHeight = spacings[i]) } },
            small = true, modifier = Modifier.width(220.dp),
        )
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(t("边距"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
        YYSegments(
            bodyWidthOptions(),
            normalizeBodyWidth(s.bodyWidth),
            { w -> model.update { it.copy(bodyWidth = w) } },
            small = true, modifier = Modifier.width(220.dp),
        )
    }
    if (model.canUseTwoColumns && model.effectiveMode == LayoutMode.PAGINATED && !model.isVertical && !model.isPodcast) {
        var twoColumns by rememberPref(ReaderColumns.KEY, ReaderColumns.DEFAULT)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("分栏"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
            YYSegments(
                listOf(false to t("单栏"), true to t("双栏")),
                twoColumns,
                {
                    twoColumns = it
                    model.pager.prefersTwoColumns = it
                },
                small = true,
                modifier = Modifier.width(220.dp),
            )
        }
    }
    Column {
        SwitchRow(t("只用于这本书"), model.ownSettings) { model.setOwn(it) }
        Row(Modifier.fillMaxWidth().height(44.dp).clickable(onClick = openMore), verticalAlignment = Alignment.CenterVertically) {
            Text(t("更多"), fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
            Text(t("段距、对齐、简繁与规则"), fontSize = 12.sp, color = YY.c.t3)
            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(16.dp))
        }
    }
}

@Composable
private fun More(model: ReaderModel, back: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val view = androidx.compose.ui.platform.LocalView.current
    val s = model.settings
    var pageTurnRaw by rememberPref(PageTurnPrefs.KEY, PageTurn.SLIDE.key)
    val tapTurnZoneRaw by rememberPref(PageTurnPrefs.TAP_ZONE_KEY, TapTurnZone.HORIZONTAL.key)
    val tapTurnSwap by rememberPref(PageTurnPrefs.TAP_SWAP_KEY, false)
    var pageTurnSound by rememberPref(PageTurnPrefs.SOUND_KEY, false)
    var pageTurnSoundStyleRaw by rememberPref(PageTurnPrefs.SOUND_STYLE_KEY, PageTurnSoundStyle.SOFT_PAPER.key)
    var pageTurnHaptic by rememberPref(PageTurnPrefs.HAPTIC_KEY, false)
    Row(Modifier.height(40.dp).clickable(onClick = back), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.chevronLeft, null, tint = YY.tint.accent, modifier = Modifier.size(18.dp))
        Text(t("排版"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent)
    }
    val fmt = model.detail?.summary?.format
    val supportsWritingDirection = fmt != BookFormat.PDF && fmt != BookFormat.AUDIO && fmt != BookFormat.PODCAST
    if (supportsWritingDirection) {
        Row2(t("排版方向")) {
            YYSegments(
                listOf(
                    WritingDirection.AUTO to t("跟随原书"),
                    WritingDirection.HORIZONTAL to t("横排"),
                    WritingDirection.VERTICAL to t("竖排"),
                ),
                s.writing ?: WritingDirection.AUTO,
                { dir -> model.update { it.copy(writing = if (dir == WritingDirection.AUTO) null else dir) } },
                small = true,
                modifier = Modifier.widthIn(min = 180.dp),
            )
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row2(t("翻页方式")) {
            YYSegments(
                listOf(LayoutMode.PAGINATED to t("左右翻页"), LayoutMode.SCROLLED to t("上下滚动")),
                s.mode,
                { m -> if (!model.isVertical) model.update { it.copy(mode = m) } },
                modifier = Modifier.widthIn(min = 160.dp).alpha(if (model.isVertical) 0.5f else 1f),
            )
        }
        if (model.isVertical) {
            Text(t("竖排自动使用翻页模式"), fontSize = 11.sp, color = YY.c.t3)
        }
    }
    if (model.effectiveMode == LayoutMode.PAGINATED) {
        Row2(t("翻页动画")) {
            YYSegments(
                listOf(
                    PageTurn.SLIDE to t("滑动"),
                    PageTurn.COVER to t("覆盖"),
                    PageTurn.CURL to t("仿真"),
                    PageTurn.NONE to t("无"),
                ),
                PageTurn.of(pageTurnRaw),
                { pageTurnRaw = it.key },
                small = true,
                modifier = Modifier.widthIn(min = 196.dp),
            )
        }
        Row2(t("点击翻页")) {
            YYSegments(
                listOf(
                    TapTurnZone.HORIZONTAL to TapTurnZone.HORIZONTAL.title(),
                    TapTurnZone.VERTICAL to TapTurnZone.VERTICAL.title(),
                    TapTurnZone.BOTH to TapTurnZone.BOTH.title(),
                ),
                TapTurnZone.of(tapTurnZoneRaw),
                { PageTurnPrefs.setTapZone(it) },
                small = true,
                modifier = Modifier.widthIn(min = 196.dp),
            )
        }
        if (TapTurnZone.of(tapTurnZoneRaw) != TapTurnZone.VERTICAL) {
            SwitchRow(t("左右点击互换"), tapTurnSwap) { next ->
                PageTurnPrefs.setTapSwap(next)
            }
        }
        SwitchRow(t("翻页音效"), pageTurnSound) { next ->
            pageTurnSound = next
            if (next) PageTurnSound.previewSelection(context, pageTurnSoundStyleRaw)
        }
        if (pageTurnSound) {
            PageTurnSoundStyleGrid(
                selectedRaw = pageTurnSoundStyleRaw,
                onSelectKey = { pageTurnSoundStyleRaw = it },
                showSubtitle = false,
                compact = true,
            )
        }
        SwitchRow(t("翻页轻震"), pageTurnHaptic) { next ->
            pageTurnHaptic = next
            if (next) view.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK)
        }
    }
    Row2(t("段距")) {
        YYSegments(listOf<Pair<Double?, String>>(0.0 to t("无"), null to t("适中"), 1.0 to t("宽")), s.paragraphSpacing, { v -> model.update { it.copy(paragraphSpacing = v) } }, modifier = Modifier.widthIn(min = 160.dp))
    }
    Row2(t("首行缩进")) {
        YYSegments(listOf<Pair<Boolean?, String>>(null to t("跟随原书"), true to t("缩进"), false to t("不缩进")), s.indent, { v -> model.update { it.copy(indent = v) } }, modifier = Modifier.widthIn(min = 160.dp))
    }
    Row2(t("两端对齐")) {
        YYSegments(listOf<Pair<Boolean?, String>>(null to t("跟随原书"), true to t("两端对齐"), false to t("左对齐")), s.justify, { v -> model.update { it.copy(justify = v) } }, modifier = Modifier.widthIn(min = 160.dp))
    }
    SwitchRow(t("中文标点挤压"), s.compress) { v -> model.update { it.copy(compress = v) } }
    if (model.isChinese) {
        Row2(t("简繁")) {
            YYSegments(listOf<Pair<uniffi.yuyue_core.Script?, String>>(null to t("原样"), uniffi.yuyue_core.Script.SIMPLIFIED to t("简体"), uniffi.yuyue_core.Script.TRADITIONAL to t("繁體")),
                model.script, { model.changeScript(it) }, modifier = Modifier.widthIn(min = 160.dp))
        }
    }
}

@Composable
private fun Row2(title: String, content: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
        content()
    }
}

@Composable
fun SwitchRow(title: String, on: Boolean, set: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().height(44.dp).toggleable(on, role = androidx.compose.ui.semantics.Role.Switch, onValueChange = set), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 13.sp, color = YY.c.t1, modifier = Modifier.weight(1f))
        Switch(on, null, colors = SwitchDefaults.colors(checkedTrackColor = YY.tint.fill, checkedThumbColor = YY.c.card, uncheckedTrackColor = YY.c.inset, uncheckedBorderColor = YY.c.line))
    }
}
