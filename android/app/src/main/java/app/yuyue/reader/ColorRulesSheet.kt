package app.yuyue.reader

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYField
import app.yuyue.design.YYGroup
import app.yuyue.design.YYNote
import app.yuyue.design.YYRow
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.YYTag
import app.yuyue.design.pressable
import app.yuyue.shelf.Field
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.ColorRule
import uniffi.yuyue_core.ColorRuleKind
import uniffi.yuyue_core.ColorRulePreview
import uniffi.yuyue_core.ColorRuleStyle
import uniffi.yuyue_core.Paper
import uniffi.yuyue_core.YuyueCore
import uniffi.yuyue_core.colorPalette
import uniffi.yuyue_core.resolveColorPair

fun ColorRuleStyle.cssName(): String = when (this) {
    ColorRuleStyle.TEXT -> "text"
    ColorRuleStyle.TINT -> "tint"
    ColorRuleStyle.UNDERLINE -> "underline"
    ColorRuleStyle.WAVE -> "wave"
}

fun ColorRuleStyle.title(): String = when (this) {
    ColorRuleStyle.TEXT -> t("纯变色")
    ColorRuleStyle.TINT -> t("淡底色")
    ColorRuleStyle.UNDERLINE -> t("细下划线")
    ColorRuleStyle.WAVE -> t("波浪线")
}

private fun DrawScope.drawFineWave(left: Float, right: Float, y: Float, color: Color) {
    if (right - left <= 1f) return
    val period = 10.dp.toPx()
    val half = period * 0.5f
    val amp = 1.25.dp.toPx()
    val path = Path().apply {
        moveTo(left, y)
        var x = left
        var up = true
        while (x < right) {
            val nextX = minOf(x + half, right)
            val ctrlX = x + half * 0.5f
            val ctrlY = if (up) y - amp else y + amp
            quadraticTo(ctrlX, ctrlY, nextX, y)
            x += half
            up = !up
        }
    }
    drawPath(
        path = path,
        color = color.copy(alpha = 0.68f),
        style = Stroke(width = 1.0.dp.toPx(), cap = StrokeCap.Round),
    )
}

internal object ColorRuleHelpers {
    fun parseKeywordTerms(raw: String): List<String> {
        val seen = LinkedHashSet<String>()
        for (line in raw.split('\n')) {
            val term = line.trim()
            if (term.isNotEmpty()) seen.add(term)
        }
        return seen.toList()
    }

    fun splitPastedKeywordTerms(raw: String): List<String> {
        val seen = LinkedHashSet<String>()
        for (piece in raw.split('\n', '|', '、', '，')) {
            val term = piece.trim()
            if (term.isNotEmpty()) seen.add(term)
        }
        return seen.toList()
    }

    fun applyRegexSymbol(value: TextFieldValue, insert: String, cursorOffset: Int): TextFieldValue {
        val text = value.text
        val start = value.selection.min.coerceIn(0, text.length)
        val end = value.selection.max.coerceIn(start, text.length)
        val next = text.substring(0, start) + insert + text.substring(end)
        val caret = (start + insert.length + cursorOffset).coerceIn(0, next.length)
        return TextFieldValue(text = next, selection = TextRange(caret))
    }
}

private fun ColorRule.keywordTerms(): List<String> = ColorRuleHelpers.parseKeywordTerms(pattern)

private fun ColorRule.displayTitle(): String {
    val trimmed = name.trim()
    if (trimmed.isNotEmpty()) return trimmed
    return when (kind) {
        ColorRuleKind.PAIR -> "$pattern…$close"
        ColorRuleKind.KEYWORD -> {
            val terms = keywordTerms()
            when {
                terms.isEmpty() -> t("指定词句")
                terms.size <= 2 -> terms.joinToString("、")
                else -> t("%@、%@ 等 %lld 词", terms[0], terms[1], terms.size.toLong())
            }
        }
        ColorRuleKind.REGEX -> pattern
    }
}

private fun ColorRule.patternSummary(): String = when (kind) {
    ColorRuleKind.PAIR -> "$pattern…$close"
    ColorRuleKind.KEYWORD -> {
        val terms = keywordTerms()
        if (terms.size <= 3) terms.joinToString("、")
        else "${terms.take(3).joinToString("、")} +${terms.size - 3}"
    }
    ColorRuleKind.REGEX -> pattern
}

private fun ColorRule.badgeGlyph(): String = when (kind) {
    ColorRuleKind.PAIR -> if (includeDelimiters) "${pattern.take(1)}${t("文")}${close.take(1)}" else t("文字")
    ColorRuleKind.KEYWORD -> keywordTerms().firstOrNull()?.take(2)?.ifEmpty { t("词") } ?: t("词")
    ColorRuleKind.REGEX -> ".*"
}

private data class QuickPair(val open: String, val close: String, val label: String)

private val QUICK_PAIRS = listOf(
    QuickPair("“", "”", "“ ”"),
    QuickPair("「", "」", "「 」"),
    QuickPair("『", "』", "『 』"),
    QuickPair("《", "》", "《 》"),
    QuickPair("（", "）", "（ ）"),
    QuickPair("【", "】", "【 】"),
    QuickPair("\"", "\"", "\" \""),
)

private data class QuickRegexSymbol(val insert: String, val label: String, val cursorOffset: Int = 0)

private val QUICK_REGEX_SYMBOLS = listOf(
    QuickRegexSymbol("|", "或", 0),
    QuickRegexSymbol("()", "分组", -1),
    QuickRegexSymbol("[]", "候选字符", -1),
    QuickRegexSymbol(".*?", "任意字", 0),
    QuickRegexSymbol("\\d+", "数字", 0),
    QuickRegexSymbol("^", "段首", 0),
    QuickRegexSymbol("$", "段尾", 0),
)

private sealed interface ColorRulesRoute {
    val depth: Int
    data object List : ColorRulesRoute { override val depth = 0 }
    data object Common : ColorRulesRoute { override val depth = 1 }
    data class Edit(val initial: ColorRule, val fromCommon: Boolean = false) : ColorRulesRoute { override val depth = 2 }
}

private val SheetEaseOut = CubicBezierEasing(0.23f, 1f, 0.32f, 1f)

/**
 * Single-sheet in-place navigation for 着色规则 (list ↔ editor ↔ common presets).
 * Never stacks a second ModalBottomSheet on top of the first.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ColorRulesSheet(
    core: YuyueCore,
    bookID: String?,
    initialDraft: ColorRule? = null,
    changed: () -> Unit,
    dismiss: () -> Unit,
) {
    var forBook by remember(initialDraft) {
        mutableStateOf(
            if (initialDraft != null && bookID != null) initialDraft.book != null else bookID != null
        )
    }
    var version by remember { mutableIntStateOf(0) }
    var route by remember(initialDraft) {
        mutableStateOf<ColorRulesRoute>(
            if (initialDraft != null) ColorRulesRoute.Edit(initialDraft) else ColorRulesRoute.List
        )
    }
    var toast by remember { mutableStateOf<app.yuyue.library.Library.Toast?>(null) }
    LaunchedEffect(toast?.id) {
        val current = toast ?: return@LaunchedEffect
        delay(app.yuyue.library.Library.UNDO_MS + 1200L)
        if (toast?.id == current.id) toast = null
    }

    val mine = remember(bookID, version) {
        if (bookID != null) runCatching { core.colorRules(bookID) }.getOrDefault(emptyList()) else emptyList()
    }
    val shared = remember(version) {
        runCatching { core.colorRules(null) }.getOrDefault(emptyList())
    }
    val rules = if (bookID != null && forBook) mine else shared
    val targetBook = if (bookID != null && forBook) bookID else null
    val dark = YY.dark

    fun touched() { version++; changed() }

    fun moveRule(from: Int, to: Int) {
        val target = rules.getOrNull(from) ?: return
        if (to !in rules.indices || from == to) return
        val order = ReplaceRuleOrder.orderForMove(rules.map { it.order }, from, to)
        runCatching { core.moveColorRule(target.id, order) }
        touched()
    }

    fun blankRule() = ColorRule(
        id = "",
        book = targetBook,
        name = "",
        kind = ColorRuleKind.PAIR,
        pattern = "“",
        close = "”",
        includeDelimiters = true,
        color = "indigo",
        darkColor = null,
        style = ColorRuleStyle.TEXT,
        enabled = true,
        order = 0.0,
    )

    val slidePx = with(LocalDensity.current) { 18.dp.roundToPx() }

    fun showDeletedToast(gone: ColorRule) {
        toast = app.yuyue.library.Library.Toast(
            icon = app.yuyue.library.Library.Toast.Icon.Delete,
            title = t("已删除“%@”", gone.displayTitle()),
            detail = "",
            danger = true,
        ) {
            runCatching { core.restoreColorRule(gone.id) }
            touched()
        }
    }

    fun popFromSubpage() {
        val current = route
        route = if (current is ColorRulesRoute.Edit && current.fromCommon) {
            ColorRulesRoute.Common
        } else {
            ColorRulesRoute.List
        }
    }

    ModalBottomSheet(
        onDismissRequest = {
            if (route !is ColorRulesRoute.List) {
                popFromSubpage()
            } else {
                dismiss()
            }
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        BackHandler(enabled = route !is ColorRulesRoute.List) {
            popFromSubpage()
        }

        Box(Modifier.fillMaxWidth()) {
        AnimatedContent(
            targetState = route,
            transitionSpec = {
                val forward = targetState.depth > initialState.depth
                val enterOffset = if (forward) slidePx else -slidePx
                val exitOffset = if (forward) -slidePx else slidePx
                (fadeIn(tween(240, easing = SheetEaseOut)) +
                    slideInHorizontally(tween(240, easing = SheetEaseOut)) { enterOffset }) togetherWith
                    (fadeOut(tween(180, easing = SheetEaseOut)) +
                        slideOutHorizontally(tween(220, easing = SheetEaseOut)) { exitOffset })
            },
            label = "color-rules-route",
        ) { active ->
            when (active) {
                ColorRulesRoute.List -> {
                    Column(
                        Modifier
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 16.dp)
                            .padding(bottom = 28.dp),
                    ) {
                        Text(
                            t("着色规则"),
                            style = YY.font(14f, FontWeight.Bold),
                            color = YY.c.t1,
                            modifier = Modifier.padding(start = 4.dp, bottom = 10.dp),
                        )
                        if (bookID != null) {
                            YYSegments(
                                listOf(true to t("这本书") + " ${mine.size}", false to t("全部书") + " ${shared.size}"),
                                forBook,
                                { forBook = it },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Spacer(Modifier.height(12.dp))
                        }

                        YYGroup {
                            if (rules.isEmpty()) {
                                row {
                                    YYRow(
                                        if (targetBook != null) t("这本书还没有自己的规则") else t("还没有用于全部书的规则"),
                                        titleColor = YY.c.t3,
                                    )
                                }
                            }
                            rules.forEachIndexed { idx, r ->
                                row {
                                    Row(
                                        Modifier
                                            .fillMaxWidth()
                                            .clickable { route = ColorRulesRoute.Edit(r) }
                                            .padding(vertical = YY.s(9)),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(YY.s(9)),
                                    ) {
                                        ColorRuleBadge(r, dark)
                                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                            Text(
                                                r.displayTitle(),
                                                style = YY.font(12f, FontWeight.SemiBold),
                                                color = if (r.enabled) YY.c.t1 else YY.c.t3,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                                Text(
                                                    r.patternSummary(),
                                                    style = YY.font(10.5f, family = if (r.kind == ColorRuleKind.REGEX) FontFamily.Monospace else FontFamily.Default),
                                                    color = if (r.enabled) YY.c.t2 else YY.c.t3,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                                if (r.kind == ColorRuleKind.PAIR && !r.includeDelimiters) YYTag(t("仅内部"))
                                                if (r.kind == ColorRuleKind.REGEX) YYTag(t("正则"))
                                                if (r.style != ColorRuleStyle.TEXT) YYTag(r.style.title())
                                            }
                                        }
                                        if (rules.size > 1) {
                                            Row(horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
                                                Box(
                                                    Modifier
                                                        .size(YY.s(26))
                                                        .clip(CircleShape)
                                                        .alpha(if (idx > 0) 1f else 0.3f)
                                                        .clickable(enabled = idx > 0) { moveRule(idx, idx - 1) },
                                                    contentAlignment = Alignment.Center,
                                                ) {
                                                    Icon(Icons.chevronUp, t("上移"), tint = YY.c.t2, modifier = Modifier.size(YY.s(13)))
                                                }
                                                Box(
                                                    Modifier
                                                        .size(YY.s(26))
                                                        .clip(CircleShape)
                                                        .alpha(if (idx < rules.lastIndex) 1f else 0.3f)
                                                        .clickable(enabled = idx < rules.lastIndex) { moveRule(idx, idx + 1) },
                                                    contentAlignment = Alignment.Center,
                                                ) {
                                                    Icon(Icons.chevronDown, t("下移"), tint = YY.c.t2, modifier = Modifier.size(YY.s(13)))
                                                }
                                            }
                                        }
                                        Switch(
                                            r.enabled,
                                            { on -> runCatching { core.setColorRuleEnabled(r.id, on) }; touched() },
                                            modifier = Modifier.semantics { contentDescription = t("启用这条规则") },
                                            colors = SwitchDefaults.colors(
                                                checkedTrackColor = YY.tint.fill,
                                                checkedThumbColor = YY.c.card,
                                                uncheckedTrackColor = YY.c.inset,
                                                uncheckedBorderColor = YY.c.line,
                                            ),
                                        )
                                    }
                                }
                            }
                            row {
                                YYRow(t("新建自定义规则"), Icons.add, chevron = true) {
                                    route = ColorRulesRoute.Edit(blankRule())
                                }
                            }
                            row {
                                YYRow(t("从常用规则里挑"), Icons.sparkles, t("对话引号、书名号…"), chevron = true) {
                                    route = ColorRulesRoute.Common
                                }
                            }
                        }

                        if (bookID != null && forBook && shared.isNotEmpty()) {
                            Spacer(Modifier.height(10.dp))
                            YYGroup {
                                row {
                                    YYRow(t("全部书的 %lld 条也在生效", shared.size.toLong()), Icons.collection, t("查看"), chevron = true) {
                                        forBook = false
                                    }
                                }
                            }
                        }
                        YYNote(t("规则从上往下按优先级生效（排在越上面越优先），仅作用于显示，不改动原书文字，且自动适配日夜纸色。"))
                    }
                }

                is ColorRulesRoute.Edit -> {
                    ColorRuleEditorSubpage(
                        core = core,
                        bookID = bookID,
                        initial = active.initial,
                        backLabel = if (active.fromCommon) t("常用规则") else t("着色规则"),
                        onBack = { popFromSubpage() },
                        onSaved = { savedRule ->
                            if (bookID != null) forBook = savedRule.book != null
                            route = ColorRulesRoute.List
                            touched()
                        },
                        onDeleted = { gone ->
                            showDeletedToast(gone)
                            route = ColorRulesRoute.List
                            touched()
                        },
                    )
                }

                ColorRulesRoute.Common -> {
                    CommonColorRulesSubpage(
                        core = core,
                        book = targetBook,
                        existing = rules,
                        onBack = { route = ColorRulesRoute.List },
                        onUse = { ruleToEdit ->
                            route = ColorRulesRoute.Edit(ruleToEdit, fromCommon = true)
                        },
                    )
                }
            }
        }
        toast?.let { activeToast ->
            app.yuyue.shelf.UndoToast(
                toast = activeToast,
                undo = {
                    val u = activeToast.undo
                    toast = null
                    u?.invoke()
                },
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .padding(horizontal = 16.dp, vertical = 4.dp),
            )
        }
        }
    }
}

@Composable
private fun SubpageHeaderBar(title: String, backLabel: String = t("着色规则"), onBack: () -> Unit) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp)
            .padding(bottom = 10.dp),
    ) {
        Row(
            modifier = Modifier
                .align(Alignment.CenterStart)
                .clip(RoundedCornerShape(8.dp))
                .clickable(onClick = onBack)
                .padding(horizontal = 4.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Icon(Icons.chevronLeft, t("返回"), tint = YY.tint.accent, modifier = Modifier.size(13.dp))
            Text(backLabel, style = YY.font(12.5f, FontWeight.Medium), color = YY.tint.accent)
        }
        Text(
            title,
            style = YY.font(13.5f, FontWeight.Bold),
            color = YY.c.t1,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.align(Alignment.Center),
        )
    }
}


@Composable
private fun ColorRuleBadge(rule: ColorRule, dark: Boolean) {
    val pair = remember(rule.color, rule.darkColor) { resolveColorPair(rule.color, rule.darkColor) }
    val fg = hexColor(if (dark) pair.dark else pair.light)
    val paperBg = if (dark) Color(0xFF25262B) else Color(0xFFFAF8F3)
    val fillBg = if (rule.style == ColorRuleStyle.TINT) fg.copy(alpha = if (dark) 0.22f else 0.14f) else paperBg

    Box(
        modifier = Modifier
            .size(width = 40.dp, height = 30.dp)
            .alpha(if (rule.enabled) 1f else 0.45f)
            .clip(RoundedCornerShape(8.dp))
            .background(fillBg)
            .border(0.75.dp, fg.copy(alpha = if (dark) 0.35f else 0.22f), RoundedCornerShape(8.dp)),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            rule.badgeGlyph(),
            fontFamily = if (rule.kind == ColorRuleKind.REGEX) FontFamily.Monospace else FontFamily.Serif,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = fg,
            textDecoration = if (rule.style == ColorRuleStyle.UNDERLINE) TextDecoration.Underline else TextDecoration.None,
            maxLines = 1,
            modifier = if (rule.style == ColorRuleStyle.WAVE) {
                Modifier.drawBehind { drawFineWave(0f, size.width, size.height - 1.dp.toPx(), fg) }
            } else {
                Modifier
            },
        )
    }
}

@Composable
private fun ColorRuleLivePreviewCard(
    rule: ColorRule,
    bookID: String?,
    preview: ColorRulePreview?,
    detail: uniffi.yuyue_core.BookDetail?,
    canSave: Boolean,
    previewDark: Boolean,
    onTogglePreviewDark: () -> Unit,
) {
    val paper = remember(previewDark) { (if (previewDark) Paper.KAMI_NIGHT else Paper.KAMI).tokens }
    val pair = remember(rule.color, rule.darkColor) { resolveColorPair(rule.color, rule.darkColor) }
    val fg = hexColor(if (previewDark) pair.dark else pair.light)
    val bg = fg.copy(alpha = if (previewDark) 0.22f else 0.14f)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(13.dp))
            .background(paper.bg)
            .border(0.5.dp, if (previewDark) Color.White.copy(alpha = 0.12f) else YY.c.line, RoundedCornerShape(13.dp))
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            val statusText = when {
                preview?.error != null -> preview.error!!
                preview != null && canSave -> if (bookID != null) {
                    if (preview.count == 0u) t("这本书暂未匹配到") else t("本书匹配 %u%@ 处", preview.count.toInt(), if (preview.more) "+" else "")
                } else {
                    if (preview.count == 0u) t("示例预览") else t("示例匹配 %u 处", preview.count.toInt())
                }
                else -> t("实时预览")
            }
            Text(
                statusText,
                style = YY.font(10.5f, FontWeight.SemiBold),
                color = if (preview?.error != null) YY.c.danger else paper.ink.copy(alpha = 0.72f),
                modifier = Modifier.weight(1f),
            )
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(paper.ink.copy(alpha = 0.08f))
                    .clickable(onClick = onTogglePreviewDark)
                    .padding(horizontal = 8.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Icon(if (previewDark) Icons.moon else Icons.appearance, null, tint = paper.ink.copy(alpha = 0.75f), modifier = Modifier.size(11.dp))
                Text(if (previewDark) t("夜间纸") else t("日间纸"), style = YY.font(9.5f, FontWeight.Medium), color = paper.ink.copy(alpha = 0.75f))
            }
        }

        val first = preview?.first
        val (lead, matched, tail) = if (first != null) {
            Triple(first.lead, first.matched, first.tail)
        } else when {
            rule.kind == ColorRuleKind.PAIR && rule.pattern.isNotEmpty() && rule.close.isNotEmpty() -> {
                val word = t("我买几个橘子去。")
                if (rule.includeDelimiters) Triple(t("他说："), "${rule.pattern}$word${rule.close}", t("我看那边月台。"))
                else Triple("${t("他说：")}${rule.pattern}", word, "${rule.close}${t("我看那边月台。")}")
            }
            rule.kind == ColorRuleKind.KEYWORD && rule.keywordTerms().isNotEmpty() ->
                Triple(t("文中出现的"), rule.keywordTerms().first(), t("都会按此颜色显示。"))
            else -> Triple(t("他说："), t("“我买几个橘子去。”"), t("（实时效果预览）"))
        }

        var previewLayout by remember { mutableStateOf<TextLayoutResult?>(null) }
        val matchStart = lead.length
        val matchEnd = lead.length + matched.length
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = paper.ink)) { append(lead) }
                withStyle(
                    SpanStyle(
                        color = fg,
                        background = if (rule.style == ColorRuleStyle.TINT) bg else Color.Unspecified,
                        textDecoration = if (rule.style == ColorRuleStyle.UNDERLINE) TextDecoration.Underline else TextDecoration.None,
                    )
                ) { append(matched) }
                withStyle(SpanStyle(color = paper.ink)) { append(tail) }
            },
            fontFamily = FontFamily.Serif,
            fontSize = 13.5.sp,
            lineHeight = 22.sp,
            onTextLayout = { previewLayout = it },
            modifier = if (rule.style == ColorRuleStyle.WAVE) {
                Modifier.drawBehind {
                    val layout = previewLayout ?: return@drawBehind
                    if (matchStart >= matchEnd || matchEnd > layout.layoutInput.text.length) return@drawBehind
                    val firstLine = layout.getLineForOffset(matchStart)
                    val lastLine = layout.getLineForOffset((matchEnd - 1).coerceAtLeast(matchStart))
                    for (line in firstLine..lastLine) {
                        val segStart = maxOf(matchStart, layout.getLineStart(line))
                        val segEnd = minOf(matchEnd, layout.getLineEnd(line, visibleEnd = true))
                        if (segStart >= segEnd) continue
                        val startBox = layout.getBoundingBox(segStart)
                        val endBox = layout.getBoundingBox(segEnd - 1)
                        val left = minOf(startBox.left, endBox.left)
                        val right = maxOf(startBox.right, endBox.right)
                        val baselineY = maxOf(startBox.bottom, endBox.bottom) - 1.dp.toPx()
                        drawFineWave(left, right, baselineY, fg)
                    }
                }
            } else {
                Modifier
            },
        )

        val chapterTitle = first?.let { s ->
            detail?.toc?.lastOrNull { it.section <= s.section }?.title
        }
        if (!chapterTitle.isNullOrBlank()) {
            Text(
                t("来自：%@", chapterTitle),
                style = YY.font(9.5f),
                color = paper.ink.copy(alpha = 0.48f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ColorRuleEditorSubpage(
    core: YuyueCore,
    bookID: String?,
    initial: ColorRule,
    backLabel: String = t("着色规则"),
    onBack: () -> Unit,
    onSaved: (ColorRule) -> Unit,
    onDeleted: (ColorRule) -> Unit,
) {
    var rule by remember(initial) { mutableStateOf(initial) }
    var pendingTerm by remember(initial) { mutableStateOf("") }
    var regexFieldValue by remember(initial) {
        mutableStateOf(TextFieldValue(initial.pattern, TextRange(initial.pattern.length)))
    }
    var preview by remember(initial) { mutableStateOf<ColorRulePreview?>(null) }
    val detail = remember(bookID) { bookID?.let { runCatching { core.book(it) }.getOrNull() } }
    val darkSystem = YY.dark
    var previewDark by remember { mutableStateOf(darkSystem) }
    val palette = remember { colorPalette() }
    val isNew = initial.id.isEmpty()

    fun effectiveRule(): ColorRule {
        if (rule.kind != ColorRuleKind.KEYWORD) return rule
        val extra = pendingTerm.trim()
        if (extra.isEmpty()) return rule
        val merged = (rule.keywordTerms() + extra).distinct()
        return rule.copy(pattern = merged.joinToString("\n"))
    }

    fun commitPendingTerm(overrideRaw: String? = null) {
        val raw = overrideRaw ?: pendingTerm
        val hasDelims = raw.any { it == '\n' || it == '|' || it == '、' || it == '，' }
        val incoming = if (hasDelims) ColorRuleHelpers.splitPastedKeywordTerms(raw) else ColorRuleHelpers.parseKeywordTerms(raw)
        pendingTerm = ""
        if (incoming.isEmpty()) return
        val merged = (rule.keywordTerms() + incoming).distinct()
        rule = rule.copy(pattern = merged.joinToString("\n"))
    }

    val previewTarget = effectiveRule()
    val canSave = preview?.error == null && when (rule.kind) {
        ColorRuleKind.PAIR -> rule.pattern.isNotEmpty() && rule.close.isNotEmpty()
        ColorRuleKind.KEYWORD -> previewTarget.keywordTerms().isNotEmpty()
        ColorRuleKind.REGEX -> rule.pattern.isNotEmpty()
    }

    LaunchedEffect(rule.kind, rule.pattern, pendingTerm, rule.close, rule.includeDelimiters) {
        delay(160)
        val snap = effectiveRule()
        preview = withContext(Dispatchers.IO) {
            runCatching { core.previewColorRule(bookID, snap) }.getOrNull()
        }
    }

    Column(Modifier.fillMaxWidth()) {
        SubpageHeaderBar(
            title = if (isNew) t("新建着色规则") else t("编辑着色规则"),
            backLabel = backLabel,
            onBack = onBack,
        )

        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(top = 2.dp, bottom = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ColorRuleLivePreviewCard(
                rule = previewTarget,
                bookID = bookID,
                preview = preview,
                detail = detail,
                canSave = canSave,
                previewDark = previewDark,
                onTogglePreviewDark = { previewDark = !previewDark },
            )

            // 1. Match mode + inputs
            YYGroup {
                row {
                    Column(Modifier.padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        YYSegments(
                            listOf(
                                ColorRuleKind.PAIR to t("符号包裹"),
                                ColorRuleKind.KEYWORD to t("指定词句"),
                                ColorRuleKind.REGEX to t("正则表达式"),
                            ),
                            rule.kind,
                            { nextKind ->
                                val oldKind = rule.kind
                                if (isNew && oldKind == ColorRuleKind.PAIR && nextKind != ColorRuleKind.PAIR &&
                                    QUICK_PAIRS.any { it.open == rule.pattern && it.close == rule.close }
                                ) {
                                    rule = rule.copy(kind = nextKind, pattern = "", close = "")
                                    regexFieldValue = TextFieldValue("")
                                } else if (isNew && nextKind == ColorRuleKind.PAIR && rule.pattern.isEmpty() && rule.close.isEmpty()) {
                                    rule = rule.copy(kind = nextKind, pattern = "“", close = "”")
                                } else {
                                    rule = rule.copy(kind = nextKind)
                                    if (nextKind == ColorRuleKind.REGEX) {
                                        regexFieldValue = TextFieldValue(rule.pattern, TextRange(rule.pattern.length))
                                    }
                                }
                            },
                            modifier = Modifier.fillMaxWidth(),
                            small = true,
                        )
                        when (rule.kind) {
                            ColorRuleKind.PAIR -> {
                                Row(
                                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    for (preset in QUICK_PAIRS) {
                                        val on = rule.pattern == preset.open && rule.close == preset.close
                                        Box(
                                            modifier = Modifier
                                                .clip(CircleShape)
                                                .background(if (on) YY.tint.soft else YY.c.inset)
                                                .border(if (on) 0.75.dp else 0.dp, if (on) YY.tint.edge else Color.Transparent, CircleShape)
                                                .clickable { rule = rule.copy(pattern = preset.open, close = preset.close) }
                                                .padding(horizontal = 10.dp, vertical = 5.dp),
                                        ) {
                                            Text(
                                                preset.label,
                                                fontFamily = FontFamily.Serif,
                                                fontSize = 12.sp,
                                                fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal,
                                                color = if (on) YY.tint.onSoft else YY.c.t2,
                                            )
                                        }
                                    }
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Box(Modifier.weight(1f)) {
                                        YYField(t("起始"), 36f) { Field(rule.pattern, "“") { rule = rule.copy(pattern = it) } }
                                    }
                                    Box(Modifier.weight(1f)) {
                                        YYField(t("结束"), 36f) { Field(rule.close, "”") { rule = rule.copy(close = it) } }
                                    }
                                }
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                    Text(t("着色范围"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                                    YYSegments(
                                        listOf(true to t("含符号"), false to t("仅内部文字")),
                                        rule.includeDelimiters,
                                        { rule = rule.copy(includeDelimiters = it) },
                                        small = true,
                                    )
                                }
                            }
                            ColorRuleKind.KEYWORD -> {
                                val terms = rule.keywordTerms()
                                val pair = remember(rule.color, rule.darkColor) { resolveColorPair(rule.color, rule.darkColor) }
                                val fg = hexColor(if (darkSystem) pair.dark else pair.light)
                                val paperBg = if (darkSystem) Color(0xFF25262B) else Color(0xFFFAF8F3)
                                val chipBg = if (rule.style == ColorRuleStyle.TINT) fg.copy(alpha = if (darkSystem) 0.22f else 0.14f) else paperBg
                                Row(
                                    Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Box(Modifier.weight(1f)) {
                                        YYField(t("词句"), 44f) {
                                            BasicTextField(
                                                value = pendingTerm,
                                                onValueChange = { next ->
                                                    if (next.any { it == '\n' || it == '|' || it == '、' || it == '，' }) {
                                                        commitPendingTerm(next)
                                                    } else {
                                                        pendingTerm = next
                                                    }
                                                },
                                                singleLine = true,
                                                textStyle = YY.font(11.5f).copy(color = YY.c.t1),
                                                cursorBrush = SolidColor(YY.tint.accent),
                                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                                keyboardActions = KeyboardActions(onDone = { commitPendingTerm() }),
                                                decorationBox = { inner ->
                                                    if (pendingTerm.isEmpty()) {
                                                        Text(
                                                            if (terms.isEmpty()) t("输入词句后回车，支持添加多个") else t("继续添加同色词句"),
                                                            style = YY.font(11.5f),
                                                            color = YY.c.t3,
                                                        )
                                                    }
                                                    inner()
                                                },
                                                modifier = Modifier.fillMaxWidth(),
                                            )
                                        }
                                    }
                                    if (pendingTerm.trim().isNotEmpty()) {
                                        YYButton(t("＋ 添加"), ButtonKind.Raised, ButtonSize.Small) {
                                            commitPendingTerm()
                                        }
                                    }
                                }
                                if (terms.isNotEmpty()) {
                                    FlowRow(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        for (term in terms) {
                                            Row(
                                                modifier = Modifier
                                                    .clip(CircleShape)
                                                    .background(chipBg)
                                                    .border(0.75.dp, fg.copy(alpha = if (darkSystem) 0.35f else 0.24f), CircleShape)
                                                    .padding(start = 9.dp, end = 5.dp, top = 4.dp, bottom = 4.dp),
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                            ) {
                                                Text(
                                                    term,
                                                    fontFamily = FontFamily.Serif,
                                                    fontSize = 11.5.sp,
                                                    fontWeight = FontWeight.SemiBold,
                                                    color = fg,
                                                    textDecoration = if (rule.style == ColorRuleStyle.UNDERLINE) TextDecoration.Underline else TextDecoration.None,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                    modifier = if (rule.style == ColorRuleStyle.WAVE) {
                                                        Modifier.drawBehind { drawFineWave(0f, size.width, size.height - 1.dp.toPx(), fg) }
                                                    } else {
                                                        Modifier
                                                    },
                                                )
                                                Box(
                                                    modifier = Modifier
                                                        .size(16.dp)
                                                        .clip(CircleShape)
                                                        .clickable {
                                                            val rest = terms.filterNot { it == term }
                                                            rule = rule.copy(pattern = rest.joinToString("\n"))
                                                        },
                                                    contentAlignment = Alignment.Center,
                                                ) {
                                                    Icon(Icons.close, t("移出 %@", term), tint = fg.copy(alpha = 0.65f), modifier = Modifier.size(9.dp))
                                                }
                                            }
                                        }
                                    }
                                    Text(
                                        t("已添 %lld 个词 · 共享同一配色，空格可直接用于英文短语", terms.size.toLong()),
                                        style = YY.font(10f),
                                        color = YY.c.t3,
                                    )
                                }
                            }
                            ColorRuleKind.REGEX -> {
                                YYField(t("正则"), 44f) {
                                    BasicTextField(
                                        value = regexFieldValue,
                                        onValueChange = { next ->
                                            regexFieldValue = next
                                            if (next.text != rule.pattern) {
                                                rule = rule.copy(pattern = next.text)
                                            }
                                        },
                                        singleLine = true,
                                        textStyle = YY.font(11.5f, family = FontFamily.Monospace).copy(color = YY.c.t1),
                                        cursorBrush = SolidColor(YY.tint.accent),
                                        decorationBox = { inner ->
                                            if (regexFieldValue.text.isEmpty()) {
                                                Text(
                                                    t("例如：第[一二三四五六七八九十百]+回 或 “([^”]*)”"),
                                                    style = YY.font(11.5f, family = FontFamily.Monospace),
                                                    color = YY.c.t3,
                                                )
                                            }
                                            inner()
                                        },
                                        modifier = Modifier.fillMaxWidth(),
                                    )
                                }
                                Row(
                                    Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    for (sym in QUICK_REGEX_SYMBOLS) {
                                        Row(
                                            modifier = Modifier
                                                .clip(CircleShape)
                                                .background(YY.c.inset)
                                                .clickable {
                                                    val next = ColorRuleHelpers.applyRegexSymbol(regexFieldValue, sym.insert, sym.cursorOffset)
                                                    regexFieldValue = next
                                                    rule = rule.copy(pattern = next.text)
                                                }
                                                .padding(horizontal = 10.dp, vertical = 5.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                                        ) {
                                            Text(
                                                sym.insert,
                                                fontFamily = FontFamily.Monospace,
                                                fontSize = 11.5.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                color = YY.c.t1,
                                            )
                                            Text(
                                                t(sym.label),
                                                style = YY.font(10f),
                                                color = YY.c.t3,
                                            )
                                        }
                                    }
                                }
                                if (rule.pattern.contains("(")) {
                                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                        Text(t("仅着色第一对括号内的文字"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                                        Switch(!rule.includeDelimiters, { rule = rule.copy(includeDelimiters = !it) })
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 2. Color & Style
            YYGroup {
                row {
                    Column(Modifier.padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text(t("文字颜色"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                            Spacer(Modifier.weight(1f))
                            Text(swatchLabel(rule.color, palette), style = YY.font(10.5f, FontWeight.Medium), color = YY.c.t2)
                        }
                        ColorSwatchStrip(selectedSpec = rule.color, allowAuto = false, dark = previewDark) { picked ->
                            if (picked != null) rule = rule.copy(color = picked, darkColor = null)
                        }
                    }
                }
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("强调样式"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                        YYSegments(
                            listOf(
                                ColorRuleStyle.TEXT to t("纯变色"),
                                ColorRuleStyle.TINT to t("淡底色"),
                                ColorRuleStyle.UNDERLINE to t("细下划线"),
                                ColorRuleStyle.WAVE to t("波浪线"),
                            ),
                            rule.style,
                            { rule = rule.copy(style = it) },
                            small = true,
                        )
                    }
                }
            }

            // 3. Name & Scope
            YYGroup {
                row { YYField(t("名称"), 44f) { Field(rule.name, t("选填，如：对话引号、主角名")) { rule = rule.copy(name = it) } } }
                if (bookID != null) {
                    row {
                        Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(t("适用书籍"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                            YYSegments(
                                listOf(true to t("这本书"), false to t("全部书")),
                                rule.book != null,
                                { rule = rule.copy(book = if (it) bookID else null) },
                                small = true,
                            )
                        }
                    }
                }
            }
        }

        // Pinned footer: aligned 1:1 with iOS editorFooter (quiet 删掉 on left, 取消 + 保存 capsule pair on right)
        HorizontalDivider(thickness = 0.5.dp, color = YY.c.line)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 10.dp)
                .padding(bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (!isNew) {
                var asking by remember { mutableStateOf(false) }
                Text(
                    t("删除"),
                    style = YY.font(12.5f, FontWeight.Medium),
                    color = YY.c.danger,
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .clickable { asking = true }
                        .padding(horizontal = 6.dp, vertical = 8.dp),
                )
                if (asking) {
                    app.yuyue.me.ConfirmDialog(
                        t("删除「%@」？", rule.displayTitle()),
                        t("删除后，对应文字将恢复默认纸面墨色。"),
                        t("删除"),
                        {
                            asking = false
                            runCatching { core.deleteColorRule(rule.id) }
                            onDeleted(rule)
                        },
                    ) { asking = false }
                }
            }
            Spacer(Modifier.weight(1f))
            YYButton(t("取消"), ButtonKind.Ghost, ButtonSize.Regular, onClick = onBack)
            YYButton(t("保存"), ButtonKind.Main, ButtonSize.Regular, enabled = canSave) {
                val finalRule = effectiveRule()
                pendingTerm = ""
                val saved = runCatching { core.saveColorRule(finalRule) }.getOrDefault(finalRule)
                onSaved(saved)
            }
        }
    }
}

/**
 * Native quick-color sheet opened from SelectionCard's 「着色」 action:
 * reuses live paper preview, appendable keyword rules (`＋ 加入` / `已加入`),
 * and inline `ColorSwatchStrip` + style + scope, plus 「更多设置」 to open the full rule editor.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuickColorRuleSheet(
    core: YuyueCore,
    bookID: String,
    rawText: String,
    onChanged: () -> Unit,
    onToast: (app.yuyue.library.Library.Toast) -> Unit,
    onOpenFullEditor: (ColorRule) -> Unit,
    dismiss: () -> Unit,
) {
    val trimmed = remember(rawText) { rawText.trim() }
    val multiParagraph = remember(trimmed) { trimmed.contains('\n') || trimmed.contains('\r') }
    val displayWord = remember(trimmed) { if (trimmed.length > 14) trimmed.take(14) + "…" else trimmed }
    val darkSystem = YY.dark
    val palette = remember { colorPalette() }
    val mine = remember(bookID) { runCatching { core.colorRules(bookID) }.getOrDefault(emptyList()) }
    val shared = remember { runCatching { core.colorRules(null) }.getOrDefault(emptyList()) }
    val appendable = remember(mine, shared) { (mine + shared).filter { it.kind == ColorRuleKind.KEYWORD } }
    val initialColor = remember(mine, palette) {
        val used = mine.map { it.color }.toSet()
        palette.firstOrNull { it.id !in used }?.id ?: palette.getOrNull(3)?.id ?: "indigo"
    }

    var colorSpec by remember(rawText) { mutableStateOf(initialColor) }
    var style by remember(rawText) { mutableStateOf(ColorRuleStyle.TEXT) }
    var forBook by remember(rawText) { mutableStateOf(true) }
    var previewDark by remember { mutableStateOf(darkSystem) }
    var preview by remember(rawText) { mutableStateOf<ColorRulePreview?>(null) }
    val detail = remember(bookID) { runCatching { core.book(bookID) }.getOrNull() }

    val draftRule = ColorRule(
        id = "",
        book = if (forBook) bookID else null,
        name = "",
        kind = ColorRuleKind.KEYWORD,
        pattern = trimmed,
        close = "",
        includeDelimiters = true,
        color = colorSpec,
        darkColor = null,
        style = style,
        enabled = true,
        order = 0.0,
    )

    LaunchedEffect(trimmed) {
        if (multiParagraph || trimmed.isEmpty()) return@LaunchedEffect
        preview = withContext(Dispatchers.IO) {
            runCatching { core.previewColorRule(bookID, draftRule) }.getOrNull()
        }
    }

    fun toggleRuleMembership(target: ColorRule) {
        val prev = target
        val terms = target.keywordTerms()
        if (trimmed in terms) {
            if (terms.size <= 1) {
                onToast(app.yuyue.library.Library.Toast(
                    app.yuyue.library.Library.Toast.Icon.Error,
                    t("规则中仅剩这一个词"),
                    t("请在着色规则列表中删除整条规则"),
                ))
                return
            }
            val updated = target.copy(pattern = terms.filterNot { it == trimmed }.joinToString("\n"))
            val saved = runCatching { core.saveColorRule(updated) }.getOrNull() ?: return
            onChanged()
            dismiss()
            onToast(app.yuyue.library.Library.Toast(
                app.yuyue.library.Library.Toast.Icon.Highlight,
                t("已从“%@”移出", saved.displayTitle()),
                t("“%@”已恢复默认墨色", displayWord),
            ) {
                runCatching { core.saveColorRule(prev) }
                onChanged()
            })
        } else {
            val updated = target.copy(pattern = (terms + trimmed).joinToString("\n"), enabled = true)
            val saved = runCatching { core.saveColorRule(updated) }.getOrNull() ?: return
            onChanged()
            dismiss()
            onToast(app.yuyue.library.Library.Toast(
                app.yuyue.library.Library.Toast.Icon.Highlight,
                t("已加入“%@”", saved.displayTitle()),
                t("“%@”全书已实时着色", displayWord),
            ) {
                runCatching { core.saveColorRule(prev) }
                onChanged()
            })
        }
    }

    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        Column(Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .padding(bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("着色规则"), style = YY.font(14.5f, FontWeight.Bold), color = YY.c.t1)
                Text(
                    "“$displayWord”",
                    style = YY.font(12f),
                    color = YY.c.t3,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            }

            Column(
                Modifier
                    .fillMaxWidth()
                    .heightIn(max = 460.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (multiParagraph) {
                    YYGroup {
                        row {
                            Text(
                                t("着色规则按段落匹配正文，当前选中的内容跨了多个段落，请重新选中同一段内的词句。"),
                                style = YY.font(11.5f),
                                color = YY.c.warn,
                                modifier = Modifier.padding(vertical = 10.dp),
                            )
                        }
                    }
                } else {
                    ColorRuleLivePreviewCard(
                        rule = draftRule,
                        bookID = bookID,
                        preview = preview,
                        detail = detail,
                        canSave = trimmed.isNotEmpty(),
                        previewDark = previewDark,
                        onTogglePreviewDark = { previewDark = !previewDark },
                    )

                    if (trimmed.length > 30) {
                        Text(
                            t("选中内容较长（%lld 字），着色规则更适合人名与短词；标记单句建议直接划线。", trimmed.length.toLong()),
                            style = YY.font(10.5f),
                            color = YY.c.t2,
                            modifier = Modifier.padding(horizontal = 4.dp),
                        )
                    }

                    if (appendable.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                t("补充到已有规则"),
                                style = YY.font(11f, FontWeight.Medium),
                                color = YY.c.t3,
                                modifier = Modifier.padding(start = 4.dp),
                            )
                            YYGroup {
                                for (r in appendable) {
                                    val already = trimmed in r.keywordTerms()
                                    row {
                                        Row(
                                            Modifier
                                                .fillMaxWidth()
                                                .clickable { toggleRuleMembership(r) }
                                                .padding(vertical = YY.s(9)),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                                        ) {
                                            ColorRuleBadge(r, darkSystem)
                                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                                Text(
                                                    r.displayTitle(),
                                                    style = YY.font(12f, FontWeight.SemiBold),
                                                    color = YY.c.t1,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                                Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                                    Text(
                                                        r.patternSummary(),
                                                        style = YY.font(10.5f),
                                                        color = YY.c.t2,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis,
                                                    )
                                                    if (r.style != ColorRuleStyle.TEXT) YYTag(r.style.title())
                                                    if (r.book == null) YYTag(t("全部书"))
                                                }
                                            }
                                            YYButton(
                                                if (already) t("已加入") else t("＋ 加入"),
                                                if (already) ButtonKind.Plain else ButtonKind.Raised,
                                                ButtonSize.Small,
                                            ) { toggleRuleMembership(r) }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            t("新建着色规则"),
                            style = YY.font(11f, FontWeight.Medium),
                            color = YY.c.t3,
                            modifier = Modifier.padding(start = 4.dp),
                        )
                        YYGroup {
                            row {
                                Column(Modifier.padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                        Text(t("文字颜色"), style = YY.font(11.5f, FontWeight.Medium), color = YY.c.t1)
                                        Spacer(Modifier.weight(1f))
                                        Text(swatchLabel(colorSpec, palette), style = YY.font(10.5f, FontWeight.Medium), color = YY.c.t2)
                                    }
                                    ColorSwatchStrip(selectedSpec = colorSpec, allowAuto = false, dark = previewDark) { picked ->
                                        if (picked != null) colorSpec = picked
                                    }
                                }
                            }
                            row {
                                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text(t("强调样式"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                                    YYSegments(
                                        listOf(
                                            ColorRuleStyle.TEXT to t("纯变色"),
                                            ColorRuleStyle.TINT to t("淡底色"),
                                            ColorRuleStyle.UNDERLINE to t("细下划线"),
                                            ColorRuleStyle.WAVE to t("波浪线"),
                                        ),
                                        style,
                                        { style = it },
                                        small = true,
                                    )
                                }
                            }
                            row {
                                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text(t("用于"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                                    YYSegments(
                                        listOf(true to t("这本书"), false to t("全部书")),
                                        forBook,
                                        { forBook = it },
                                        small = true,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            HorizontalDivider(thickness = 0.5.dp, color = YY.c.line)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 10.dp)
                    .padding(bottom = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (multiParagraph) {
                    Spacer(Modifier.weight(1f))
                    YYButton(t("完成"), ButtonKind.Main, ButtonSize.Regular, onClick = dismiss)
                } else {
                    YYButton(t("更多设置"), ButtonKind.Plain, ButtonSize.Small) {
                        onOpenFullEditor(draftRule)
                    }
                    Spacer(Modifier.weight(1f))
                    YYButton(t("新建并着色"), ButtonKind.Main, ButtonSize.Regular, enabled = trimmed.isNotEmpty()) {
                        val saved = runCatching { core.saveColorRule(draftRule) }.getOrNull() ?: return@YYButton
                        onChanged()
                        dismiss()
                        val scopeLabel = if (forBook) t("仅用于这本书") else t("用于全部书")
                        onToast(app.yuyue.library.Library.Toast(
                            app.yuyue.library.Library.Toast.Icon.Highlight,
                            t("已给“%@”全书着色", displayWord),
                            "${swatchLabel(saved.color, palette)} · $scopeLabel",
                        ) {
                            runCatching { core.deleteColorRule(saved.id) }
                            onChanged()
                        })
                    }
                }
            }
        }
    }
}

@Composable
private fun CommonColorRulesSubpage(
    core: YuyueCore,
    book: String?,
    existing: List<ColorRule>,
    onBack: () -> Unit,
    onUse: (ColorRule) -> Unit,
) {
    val list = remember { runCatching { core.commonColorRules() }.getOrDefault(emptyList()) }
    val dark = YY.dark

    Column(Modifier.fillMaxWidth()) {
        SubpageHeaderBar(
            title = t("常用着色规则"),
            onBack = onBack,
        )

        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
        ) {
            YYGroup {
                for (c in list) row {
                    val pair = resolveColorPair(c.rule.color, c.rule.darkColor)
                    val fg = hexColor(if (dark) pair.dark else pair.light)
                    val matched = existing.firstOrNull {
                        it.kind == c.rule.kind && it.pattern == c.rule.pattern && it.close == c.rule.close
                    }
                    val openDetail = {
                        val target = matched ?: c.rule.copy(
                            id = "",
                            book = book,
                            name = c.rule.name.ifBlank { c.title },
                        )
                        onUse(target)
                    }
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clickable(onClick = openDetail)
                            .padding(vertical = YY.s(9)),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        ColorRuleBadge(c.rule, dark)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(c.title, style = YY.font(12f, FontWeight.SemiBold), color = YY.c.t1)
                            Text(c.detail, style = YY.font(10f), color = YY.c.t3, maxLines = 2)
                            Text(c.sample, fontFamily = FontFamily.Serif, fontSize = 10.5.sp, color = fg, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        YYButton(
                            if (matched != null) t("已使用") else t("使用"),
                            if (matched != null) ButtonKind.Plain else ButtonKind.Main,
                            ButtonSize.Small,
                            onClick = openDetail,
                        )
                    }
                }
            }
            YYNote(t("点「使用」进入编辑详情，可预览匹配并调色后保存。"))
        }
    }
}
