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
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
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
import app.yuyue.shelf.Field
import app.yuyue.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.CommonRule
import uniffi.yuyue_core.ReplaceRule
import uniffi.yuyue_core.RulePreview
import uniffi.yuyue_core.YuyueCore

private val ReplaceEaseOut = CubicBezierEasing(0.22f, 1f, 0.36f, 1f)

/** Pure order-key calculator for moving a replace rule between neighbours (matching Apple's ReplaceRules). */
object ReplaceRuleOrder {
    fun orderForMove(orders: List<Double>, from: Int, to: Int): Double {
        if (from !in orders.indices || to !in orders.indices || from == to) {
            return orders.getOrElse(from) { 0.0 }
        }
        val list = orders.toMutableList()
        val moved = list.removeAt(from)
        list.add(to, moved)
        val before = if (to > 0) list[to - 1] else null
        val after = if (to < list.lastIndex) list[to + 1] else null
        return when {
            before != null && after != null -> (before + after) / 2.0
            before != null -> before + 1.0
            after != null -> after - 1.0
            else -> moved
        }
    }
}

private sealed interface ReplaceRulesRoute {
    val depth: Int
    data object List : ReplaceRulesRoute { override val depth = 0 }
    data object Common : ReplaceRulesRoute { override val depth = 1 }
    data class Edit(val initial: ReplaceRule, val fromCommon: Boolean = false) : ReplaceRulesRoute { override val depth = 2 }
}

private fun ReplaceRule.friendlyTitle(presets: List<CommonRule>): String {
    presets.firstOrNull { it.rule.find == find && it.rule.regex == regex }?.let { return it.title }
    val clean = find.trim()
    if (clean.isEmpty()) return t("未命名规则")
    return if (clean.length > 22) clean.take(20) + "…" else clean
}

private fun ReplaceRule.targetSummary(): String = if (replace.isEmpty()) t("删除") else replace

/** 替换规则, aligned with ColorRulesSheet: single-sheet directional transitions across
 *  List / Edit / Common presets — never stacking nested ModalBottomSheets — with delete
 *  confirmation and top UndoToast. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReplaceRulesSheet(core: YuyueCore, bookID: String, changed: () -> Unit, dismiss: () -> Unit) {
    var forBook by remember { mutableStateOf(true) }
    var version by remember { mutableIntStateOf(0) }
    var route by remember { mutableStateOf<ReplaceRulesRoute>(ReplaceRulesRoute.List) }
    var toast by remember { mutableStateOf<app.yuyue.library.Library.Toast?>(null) }

    LaunchedEffect(toast?.id) {
        val current = toast ?: return@LaunchedEffect
        delay(app.yuyue.library.Library.UNDO_MS + 1200L)
        if (toast?.id == current.id) toast = null
    }

    val presets = remember { runCatching { core.commonReplaceRules() }.getOrDefault(emptyList()) }
    val mine = remember(bookID, version) {
        runCatching { core.replaceRules(bookID) }.getOrDefault(emptyList()).filter { it.book != null }.sortedBy { it.order }
    }
    val shared = remember(version) {
        runCatching { core.replaceRules(null) }.getOrDefault(emptyList()).sortedBy { it.order }
    }
    val rules = if (forBook) mine else shared
    val targetBook = if (forBook) bookID else null
    val dark = YY.dark

    fun touched() { version++; changed() }

    fun moveRule(from: Int, to: Int) {
        val target = rules.getOrNull(from) ?: return
        if (to !in rules.indices || from == to) return
        val order = ReplaceRuleOrder.orderForMove(rules.map { it.order }, from, to)
        runCatching { core.moveReplaceRule(target.id, order) }
        touched()
    }

    fun blankRule() = ReplaceRule("", targetBook, "", "", false, false, true, 0.0)

    fun showDeletedToast(gone: ReplaceRule) {
        toast = app.yuyue.library.Library.Toast(
            icon = app.yuyue.library.Library.Toast.Icon.Delete,
            title = t("已删除“%@”", gone.friendlyTitle(presets)),
            detail = "",
            danger = true,
        ) {
            runCatching { core.restoreReplaceRule(gone.id) }
            touched()
        }
    }

    val slidePx = with(LocalDensity.current) { 18.dp.roundToPx() }

    fun popFromSubpage() {
        val current = route
        route = if (current is ReplaceRulesRoute.Edit && current.fromCommon) {
            ReplaceRulesRoute.Common
        } else {
            ReplaceRulesRoute.List
        }
    }

    ModalBottomSheet(
        onDismissRequest = {
            if (route !is ReplaceRulesRoute.List) {
                popFromSubpage()
            } else {
                dismiss()
            }
        },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        BackHandler(enabled = route !is ReplaceRulesRoute.List) {
            popFromSubpage()
        }

        Box(Modifier.fillMaxWidth()) {
            AnimatedContent(
                targetState = route,
                transitionSpec = {
                    val forward = targetState.depth > initialState.depth
                    val enterOffset = if (forward) slidePx else -slidePx
                    val exitOffset = if (forward) -slidePx else slidePx
                    (fadeIn(tween(240, easing = ReplaceEaseOut)) +
                        slideInHorizontally(tween(240, easing = ReplaceEaseOut)) { enterOffset }) togetherWith
                        (fadeOut(tween(180, easing = ReplaceEaseOut)) +
                            slideOutHorizontally(tween(220, easing = ReplaceEaseOut)) { exitOffset })
                },
                label = "replace-rules-route",
            ) { active ->
                when (active) {
                    ReplaceRulesRoute.List -> {
                        Column(
                            Modifier
                                .verticalScroll(rememberScrollState())
                                .padding(horizontal = 16.dp)
                                .padding(bottom = 28.dp),
                        ) {
                            Text(
                                t("替换规则"),
                                style = YY.font(14f, FontWeight.Bold),
                                color = YY.c.t1,
                                modifier = Modifier.padding(start = 4.dp, bottom = 10.dp),
                            )
                            YYSegments(
                                listOf(true to t("这本书") + " ${mine.size}", false to t("全部书") + " ${shared.size}"),
                                forBook,
                                { forBook = it },
                                modifier = Modifier.fillMaxWidth(),
                            )
                            Spacer(Modifier.height(12.dp))

                            YYGroup {
                                if (rules.isEmpty()) {
                                    row {
                                        YYRow(
                                            if (forBook) t("这本书还没有自己的规则") else t("还没有用于全部书的规则"),
                                            titleColor = YY.c.t3,
                                        )
                                    }
                                }
                                rules.forEachIndexed { idx, r ->
                                    row {
                                        val title = r.friendlyTitle(presets)
                                        Row(
                                            Modifier
                                                .fillMaxWidth()
                                                .clickable { route = ReplaceRulesRoute.Edit(r) }
                                                .padding(vertical = YY.s(9)),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(YY.s(9)),
                                        ) {
                                            ReplaceRuleBadge(r, dark)
                                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                                Text(
                                                    title,
                                                    style = YY.font(
                                                        12f,
                                                        FontWeight.SemiBold,
                                                        family = if (title == r.find && r.regex) FontFamily.Monospace else FontFamily.Default,
                                                    ),
                                                    color = if (r.enabled) YY.c.t1 else YY.c.t3,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis,
                                                )
                                                Row(
                                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                                    verticalAlignment = Alignment.CenterVertically,
                                                ) {
                                                    Icon(Icons.arrowRight, null, tint = YY.c.t3, modifier = Modifier.size(10.dp))
                                                    Text(
                                                        r.targetSummary(),
                                                        style = YY.font(10.5f),
                                                        color = if (r.enabled) YY.c.t2 else YY.c.t3,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis,
                                                    )
                                                    if (r.regex) YYTag(t("正则"))
                                                    if (r.speechOnly) YYTag(t("只改朗读"), Icons.ear)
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
                                                { on -> runCatching { core.setReplaceRuleEnabled(r.id, on) }; touched() },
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
                                    YYRow(t("添加一条规则"), Icons.add, chevron = true) {
                                        route = ReplaceRulesRoute.Edit(blankRule())
                                    }
                                }
                                row {
                                    YYRow(t("从常用规则里挑"), Icons.general, t("网址水印、多余空行…"), chevron = true) {
                                        route = ReplaceRulesRoute.Common
                                    }
                                }
                            }

                            if (forBook && shared.isNotEmpty()) {
                                Spacer(Modifier.height(10.dp))
                                YYGroup {
                                    row {
                                        YYRow(t("全部书的 %lld 条也在生效", shared.size.toLong()), Icons.collection, t("看看"), chevron = true) {
                                            forBook = false
                                        }
                                    }
                                }
                            }

                            YYNote(t("规则从上往下依次执行。只改朗读的规则不动屏幕上的字，只改读出来的音。"))
                        }
                    }

                    is ReplaceRulesRoute.Edit -> {
                        ReplaceRuleEditorSubpage(
                            core = core,
                            bookID = bookID,
                            initial = active.initial,
                            presets = presets,
                            backLabel = if (active.fromCommon) t("常用规则") else t("替换规则"),
                            onBack = { popFromSubpage() },
                            onSaved = { savedRule ->
                                forBook = savedRule.book != null
                                route = ReplaceRulesRoute.List
                                touched()
                            },
                            onDeleted = { gone ->
                                showDeletedToast(gone)
                                route = ReplaceRulesRoute.List
                                touched()
                            },
                        )
                    }

                    ReplaceRulesRoute.Common -> {
                        CommonReplaceRulesSubpage(
                            book = targetBook,
                            existing = rules,
                            presets = presets,
                            onBack = { route = ReplaceRulesRoute.List },
                            onUse = { ruleToEdit ->
                                route = ReplaceRulesRoute.Edit(ruleToEdit, fromCommon = true)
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
private fun ReplaceSubpageHeaderBar(title: String, backLabel: String = t("替换规则"), onBack: () -> Unit) {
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
private fun ReplaceRuleBadge(rule: ReplaceRule, dark: Boolean) {
    val paperBg = if (dark) Color(0xFF25262B) else Color(0xFFFAF8F3)
    val isDelete = rule.replace.isEmpty() && !rule.speechOnly
    val accent = if (isDelete) YY.c.t2 else YY.tint.accent
    val fillBg = if (rule.speechOnly) YY.tint.accentSoft else paperBg
    val borderCol = if (rule.speechOnly) YY.tint.edge else YY.c.line

    Box(
        modifier = Modifier
            .size(width = 38.dp, height = 28.dp)
            .alpha(if (rule.enabled) 1f else 0.45f)
            .clip(RoundedCornerShape(8.dp))
            .background(fillBg)
            .border(0.75.dp, borderCol, RoundedCornerShape(8.dp)),
        contentAlignment = Alignment.Center,
    ) {
        when {
            rule.speechOnly -> Icon(Icons.ear, null, tint = accent, modifier = Modifier.size(13.dp))
            rule.regex -> Text(".*", fontFamily = FontFamily.Monospace, fontSize = 11.5.sp, fontWeight = FontWeight.Bold, color = accent)
            isDelete -> Text(t("删"), fontFamily = FontFamily.Serif, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accent)
            else -> Text(t("替"), fontFamily = FontFamily.Serif, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = accent)
        }
    }
}

@Composable
private fun ReplaceRuleEditorSubpage(
    core: YuyueCore,
    bookID: String,
    initial: ReplaceRule,
    presets: List<CommonRule>,
    backLabel: String = t("替换规则"),
    onBack: () -> Unit,
    onSaved: (ReplaceRule) -> Unit,
    onDeleted: (ReplaceRule) -> Unit,
) {
    var rule by remember(initial) { mutableStateOf(initial) }
    var preview by remember(initial) { mutableStateOf<RulePreview?>(null) }
    val isNew = initial.id.isEmpty()

    LaunchedEffect(rule.find, rule.replace, rule.regex) {
        delay(200)
        preview = if (rule.find.isEmpty()) {
            null
        } else {
            withContext(Dispatchers.IO) { runCatching { core.previewReplaceRule(bookID, rule) }.getOrNull() }
        }
    }

    val p = preview
    val canSave = rule.find.isNotEmpty() && p?.error == null
    val dark = YY.dark
    val specimenBg = if (dark) Color(0xFF1B1A17) else Color(0xFFF3EFE5)
    val specimenBorder = if (dark) Color.White.copy(alpha = 0.14f) else Color(0xFFD7CFC2)

    Column(Modifier.fillMaxWidth()) {
        ReplaceSubpageHeaderBar(
            title = if (isNew) t("新建替换规则") else rule.friendlyTitle(presets),
            backLabel = backLabel,
            onBack = onBack,
        )

        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // 1. Top specimen preview card (matching ColorRules)
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp))
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                when {
                    p?.error != null -> Text(p.error!!, style = YY.font(10.5f, FontWeight.Medium), color = YY.c.danger)
                    p != null && rule.find.isNotEmpty() -> Text(
                        if (p.count == 0u) t("这本书里没有找到") else t("本书匹配 %u%@ 处", p.count.toInt(), if (p.more) "+" else ""),
                        style = YY.font(11f, FontWeight.SemiBold, tnum = true),
                        color = YY.c.t2,
                    )
                    else -> Text(t("实时预览"), style = YY.font(11f, FontWeight.Medium), color = YY.c.t2)
                }

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(9.dp))
                        .background(specimenBg)
                        .border(0.75.dp, specimenBorder, RoundedCornerShape(9.dp))
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    val first = p?.first
                    if (first != null) {
                        Text(
                            buildAnnotatedString {
                                withStyle(SpanStyle(color = YY.c.t3, fontSize = 10.sp)) { append(t("替换前") + "  ") }
                                append(first.lead)
                                withStyle(
                                    SpanStyle(
                                        color = YY.c.danger,
                                        background = YY.c.danger.copy(alpha = 0.12f),
                                        textDecoration = TextDecoration.LineThrough,
                                    ),
                                ) { append(first.matched) }
                                append(first.tail)
                            },
                            style = YY.font(11.5f, family = YY.serif),
                            color = YY.c.t1,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            buildAnnotatedString {
                                withStyle(SpanStyle(color = YY.c.t3, fontSize = 10.sp)) { append(t("替换后") + "  ") }
                                append(first.lead)
                                withStyle(
                                    SpanStyle(
                                        color = YY.tint.accent,
                                        background = YY.tint.accentSoft,
                                    ),
                                ) { append(first.replaced) }
                                append(first.tail)
                            },
                            style = YY.font(11.5f, family = YY.serif),
                            color = YY.c.t1,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (rule.speechOnly) {
                            Text(t("屏幕上还是改前的样子，只有朗读按改后的读"), style = YY.font(10f), color = YY.c.t3)
                        }
                    } else {
                        Text(
                            if (rule.find.isEmpty()) t("写好要查找的字，这里马上显示改前改后") else t("这本书里暂未找到匹配内容"),
                            style = YY.font(11f),
                            color = YY.c.t3,
                        )
                    }
                }
            }

            // 2. Find & Replace
            YYGroup {
                row { YYField(t("查找"), 50f) { Field(rule.find, t("查找内容")) { rule = rule.copy(find = it) } } }
                row { YYField(t("替换为"), 50f) { Field(rule.replace, t("留空表示删除匹配内容")) { rule = rule.copy(replace = it) } } }
            }

            // 3. Options & Scope
            YYGroup {
                row { SwitchRow(t("正则表达式"), rule.regex) { rule = rule.copy(regex = it) } }
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("生效范围"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                        YYSegments(listOf(false to t("显示和朗读"), true to t("只改朗读")), rule.speechOnly, { rule = rule.copy(speechOnly = it) }, small = true)
                    }
                }
                row {
                    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("适用书籍"), style = YY.font(11.5f), color = YY.c.t1, modifier = Modifier.weight(1f))
                        YYSegments(listOf(true to t("这本书"), false to t("全部书")), rule.book != null, { rule = rule.copy(book = if (it) bookID else null) }, small = true)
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
                        t("删除「%@」？", rule.friendlyTitle(presets)),
                        t("删除后，正文显示与朗读内容将恢复原样。"),
                        t("删除"),
                        {
                            asking = false
                            runCatching { core.deleteReplaceRule(rule.id) }
                            onDeleted(rule)
                        },
                    ) { asking = false }
                }
            }
            Spacer(Modifier.weight(1f))
            YYButton(t("取消"), ButtonKind.Ghost, ButtonSize.Regular, onClick = onBack)
            YYButton(t("保存"), ButtonKind.Main, ButtonSize.Regular, enabled = canSave) {
                val saved = runCatching { core.saveReplaceRule(rule) }.getOrDefault(rule)
                onSaved(saved)
            }
        }
    }
}

@Composable
private fun CommonReplaceRulesSubpage(
    book: String?,
    existing: List<ReplaceRule>,
    presets: List<CommonRule>,
    onBack: () -> Unit,
    onUse: (ReplaceRule) -> Unit,
) {
    val dark = YY.dark

    Column(Modifier.fillMaxWidth()) {
        ReplaceSubpageHeaderBar(
            title = t("常用替换规则"),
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
                for (c in presets) row {
                    val matched = existing.firstOrNull { it.find == c.rule.find && it.regex == c.rule.regex }
                    val openDetail = {
                        val target = matched ?: c.rule.copy(id = "", book = book)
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
                        ReplaceRuleBadge(c.rule, dark)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(c.title, style = YY.font(12f, FontWeight.SemiBold), color = YY.c.t1)
                                if (c.rule.regex) YYTag(t("正则"))
                                if (c.rule.speechOnly) YYTag(t("只改朗读"), Icons.ear)
                            }
                            Text(c.detail, style = YY.font(10f), color = YY.c.t3, maxLines = 2)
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
            YYNote(t("点「使用」进入编辑详情，可预览效果后保存。"))
        }
    }
}
