package app.yuyue.reader

import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.ImeAction
import uniffi.yuyue_core.ReaderInsets
import uniffi.yuyue_core.ReaderSettings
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
import androidx.compose.ui.draw.shadow
import androidx.compose.material3.HorizontalDivider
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
    var spacing by remember { mutableStateOf(false) }
    var focus by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    var moreFonts by remember { mutableStateOf(false) }
    /** 调纸 open on this paper (a new one has no id yet). */
    var editing by remember { mutableStateOf<uniffi.yuyue_core.CustomPaper?>(null) }
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = if (focus) androidx.compose.ui.graphics.Color.Transparent else YY.c.card, scrimColor = androidx.compose.ui.graphics.Color.Transparent, dragHandle = { Box(Modifier.alpha(if (focus) 0f else 1f)) { YYSheetDragHandle() } }) {
        SyncDialogSystemBars()
        // 更多, 调纸 and 更多字体 come in from the right and go back to it; the sheet grows or shrinks to them.
        var lastEditing by remember { mutableStateOf(editing) }
        if (editing != null) lastEditing = editing
        val screen = when { spacing -> 4; editing != null -> 2; moreFonts -> 3; more -> 1; else -> 0 }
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
            Column(columnModifier, verticalArrangement = Arrangement.spacedBy(if (shown == 4) 6.dp else 12.dp)) {
                when (shown) {
                    4 -> SpacingEditor(model, { spacing = false }, dismiss) { focus = it }
                    2 -> lastEditing?.let { open -> PaperEditor(model, open) { saved -> editing = null; saved?.let { model.choose(it) } } }
                    3 -> app.yuyue.me.MoreFontsContent(FontShelf.id(model.settings), back = { moreFonts = false }) { id ->
                        FontShelf.addToRow(id)
                        model.update { FontShelf.apply(id, it) }
                        FontShelf.ensure(id)
                    }
                    1 -> More(model) { more = false }
                    else -> Main(model, openSpacing = { spacing = true }, openMore = { more = true }, openFonts = { moreFonts = true }) { editing = it }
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
private fun Main(model: ReaderModel, openSpacing: () -> Unit, openMore: () -> Unit, openFonts: () -> Unit, edit: (uniffi.yuyue_core.CustomPaper) -> Unit) {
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
            spacings.indexOf(s.lineHeight), { i -> model.update { it.copy(lineHeight = spacings[i]) } },
            small = true, modifier = Modifier.width(220.dp),
        )
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(t("边距"), fontSize = 12.sp, color = YY.c.t2, modifier = Modifier.weight(1f))
        YYSegments(
            bodyWidthOptions(),
            if (s.insets?.left == null) normalizeBodyWidth(s.bodyWidth) else -1.0,
            { w -> model.update { it.copy(bodyWidth = w, insets = it.insets?.copy(left = null, right = null)) } },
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
        Row(Modifier.fillMaxWidth().height(44.dp).clickable(onClick = openSpacing), verticalAlignment = Alignment.CenterVertically) {
            Text(t("间距微调"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent, modifier = Modifier.weight(1f))
            Text(t("行距、段距、页边距"), fontSize = 12.sp, color = YY.c.t2)
            Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(16.dp))
        }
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
    var volumeKeys by rememberPref(PageTurnPrefs.VOLUME_KEYS_KEY, PageTurnPrefs.VOLUME_KEYS_DEFAULT)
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
        SwitchRow(t("音量键翻页"), volumeKeys) { volumeKeys = it }
    }
    Row2(t("段距")) {
        YYSegments(listOf<Pair<Double?, String>>(0.0 to t("无"), null to t("适中"), 1.6 to t("宽")), s.paragraphSpacing, { v -> model.update { it.copy(paragraphSpacing = v) } }, modifier = Modifier.widthIn(min = 160.dp))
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

@Composable
private fun SpacingEditor(model: ReaderModel, back: () -> Unit, done: () -> Unit, focus: (Boolean) -> Unit) {
    val original = remember { model.settings }
    var draft by remember { mutableStateOf(original) }
    var active by remember { mutableStateOf<String?>(null) }
    val e = draft.insets ?: ReaderInsets(null, null, 22.0, 22.0, false, false)
    val pitch = model.activePageWidth / model.activeColumns.coerceAtLeast(1)
    val cap = kotlin.math.floor((pitch - 196) / 2).coerceAtLeast(7.0)
    val left = (e.left ?: model.activeSideMargin).coerceIn(6.0, cap)
    val right = (e.right ?: model.activeSideMargin).coerceIn(6.0, cap)
    val visible = if (active == null) 1f else 0f

    fun commit(next: ReaderSettings) {
        draft = next
        model.update { it.copy(lineHeight = next.lineHeight, paragraphSpacing = next.paragraphSpacing,
            bodyWidth = next.bodyWidth, insets = next.insets) }
    }
    fun finish() {
        active = null
        focus(false)
        commit(draft)
        model.previewSpacing(model.settings)
    }
    DisposableEffect(model) {
        onDispose {
            if (active != null) model.previewSpacing(model.settings)
            focus(false)
        }
    }
    @Composable
    fun adjust(key: String, title: String, value: Double, min: Double, max: Double, step: Double = 1.0,
               change: (Double) -> ReaderSettings) {
        SpacingControl(key, title, value, min, max, step, active, { number, dragging ->
            val next = change(number)
            if (dragging) {
                active = key
                focus(true)
                draft = next
                model.previewSpacing(next, key)
            } else commit(next)
        }, ::finish)
    }

    Row(Modifier.fillMaxWidth().alpha(visible), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween) {
        Row(Modifier.clickable(onClick = back).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.chevronLeft, null, tint = YY.c.t2, modifier = Modifier.size(16.dp))
            Text(t("排版"), color = YY.c.t2, fontSize = 13.sp)
        }
        Text(t("间距微调"), color = YY.c.t1, fontWeight = FontWeight.SemiBold)
        Text(t("恢复默认"), Modifier.clickable {
            commit(draft.copy(lineHeight = null, paragraphSpacing = null, bodyWidth = 0.5, insets = null))
        }.padding(vertical = 8.dp), color = YY.c.t2)
    }
    adjust("line", t("行距"), draft.lineHeight ?: model.paperTokens.text.lineHeight.toDouble(), 1.3, 2.6, 0.05) {
        draft.copy(lineHeight = it)
    }
    adjust("gap", t("段距"), draft.paragraphSpacing ?: model.paperTokens.text.paragraphSpacingEm.toDouble(), 0.0, 2.0, 0.05) {
        draft.copy(paragraphSpacing = it)
    }
    if (e.splitSides) {
        adjust("left", t("左边距"), left, 6.0, cap) { draft.copy(insets = e.copy(left = it, right = e.right ?: right)) }
        adjust("right", t("右边距"), right, 6.0, cap) { draft.copy(insets = e.copy(left = e.left ?: left, right = it)) }
    } else {
        adjust("side", t("左右"), left, 6.0, cap) { draft.copy(insets = e.copy(left = it, right = it)) }
    }
    if (e.splitVertical) {
        adjust("top", t("上边距"), e.top, 0.0, 96.0) { draft.copy(insets = e.copy(top = it)) }
        adjust("bottom", t("下边距"), e.bottom, 0.0, 96.0) { draft.copy(insets = e.copy(bottom = it)) }
    } else {
        adjust("both", t("上下"), e.top, 0.0, 96.0) { draft.copy(insets = e.copy(top = it, bottom = it)) }
    }
    Column(Modifier.alpha(visible)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            val chars = ((pitch - left - right) / draft.fontSize).toInt().coerceAtLeast(1)
            Text(t("每行约 %lld 字", chars), fontSize = 12.sp, color = YY.c.t2)
            if (e.left == null && draft.bodyWidth == 0.5) Text(t("自动左右边距"), color = YY.c.t2, fontSize = 12.sp)
            else Text(t("恢复自动边距"), Modifier.clickable {
                commit(draft.copy(bodyWidth = 0.5, insets = e.copy(left = null, right = null)))
            }.padding(vertical = 8.dp), color = YY.c.t2, fontSize = 12.sp)
        }
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        SwitchRow(t("分别调整左右边距"), e.splitSides) { split ->
            val linked = if (e.left == null) null else ((left + right) / 2).roundToInt().toDouble()
            commit(draft.copy(insets = e.copy(splitSides = split, left = linked, right = linked)))
        }
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        SwitchRow(t("分别调整上下边距"), e.splitVertical) { split ->
            val linked = ((e.top + e.bottom) / 2).roundToInt().toDouble()
            commit(draft.copy(insets = e.copy(splitVertical = split, top = linked, bottom = linked)))
        }
        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(t("撤销本次"), Modifier.clickable(enabled = draft != original) { commit(original) }.padding(vertical = 10.dp),
                color = if (draft == original) YY.c.t3 else YY.c.t2)
            Row(Modifier.pointerInput(model) {
                detectTapGestures(onPress = {
                    active = "compare"
                    focus(true)
                    model.previewSpacing(original)
                    try { tryAwaitRelease() } finally {
                        active = null
                        focus(false)
                        model.previewSpacing(model.settings)
                    }
                })
            }.padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.splitView, contentDescription = null, modifier = Modifier.size(18.dp), tint = YY.c.t2)
                Text(t("按住对比"), color = YY.c.t2)
            }
            Text(t("完成"), Modifier.clickable(onClick = done).padding(vertical = 10.dp),
                color = YY.c.t1, fontWeight = FontWeight.SemiBold)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SpacingControl(key: String, title: String, value: Double, min: Double, max: Double, step: Double,
                           active: String?, change: (Double, Boolean) -> Unit, finish: () -> Unit) {
    fun normalized(n: Double) = ((n.coerceIn(min, max) / step).roundToInt() * step * 100).roundToInt() / 100.0
    val shown = java.math.BigDecimal.valueOf(normalized(value)).stripTrailingZeros().toPlainString()
    var editing by remember(key) { mutableStateOf<String?>(null) }
    val manager = LocalFocusManager.current
    Row(Modifier.fillMaxWidth().alpha(if (active == null || active == key) 1f else 0f)
        .shadow(if (active == key) 6.dp else 0.dp, RoundedCornerShape(12.dp))
        .background(if (active == key) YY.c.card else YY.c.inset, RoundedCornerShape(12.dp))
        .padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, color = YY.c.t1, fontSize = 12.sp, modifier = Modifier.width(44.dp))
        Text("−", Modifier.clickable { change(normalized(value - step), false) }.padding(8.dp), color = YY.c.t2)
        Slider(value.toFloat().coerceIn(min.toFloat(), max.toFloat()), {
            change(normalized(it.toDouble()), true)
        }, Modifier.weight(1f).semantics { contentDescription = title }, valueRange = min.toFloat()..max.toFloat(),
            onValueChangeFinished = finish,
            thumb = {
                Box(Modifier.size(32.dp, 22.dp).shadow(2.dp, RoundedCornerShape(11.dp))
                    .background(androidx.compose.ui.graphics.Color.White, RoundedCornerShape(11.dp)))
            },
            track = {
                val fraction = ((value - min) / (max - min)).coerceIn(0.0, 1.0).toFloat()
                Box(Modifier.fillMaxWidth().height(5.dp).clip(RoundedCornerShape(3.dp)).background(YY.c.t2.copy(alpha = 0.24f))) {
                    Box(Modifier.fillMaxWidth(fraction).height(5.dp).background(YY.tint.fill))
                }
            })
        Text("+", Modifier.clickable { change(normalized(value + step), false) }.padding(8.dp), color = YY.c.t2)
        BasicTextField(editing ?: shown, { if (it.length <= 6) editing = it },
            Modifier.width(42.dp).background(YY.c.card, RoundedCornerShape(8.dp)).padding(vertical = 6.dp)
                .semantics { contentDescription = title }.onFocusChanged { state ->
                    if (state.isFocused) editing = editing ?: shown
                    else {
                        editing?.replace(',', '.')?.toDoubleOrNull()?.takeIf { it.isFinite() }?.let { change(normalized(it), false) }
                        editing = null
                    }
                },
            singleLine = true, textStyle = androidx.compose.ui.text.TextStyle(color = YY.c.t1, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                textAlign = androidx.compose.ui.text.style.TextAlign.Center),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { manager.clearFocus() }))
    }
}
