package app.yuyue.reader

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.exclude
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.yuyue.design.ButtonKind
import app.yuyue.design.ButtonSize
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYMotion
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressable
import app.yuyue.notes.MarkStyleRail
import app.yuyue.notes.MarkText
import app.yuyue.notes.markFillStyles
import app.yuyue.notes.markWaveInk
import app.yuyue.notes.swatchFill
import app.yuyue.t
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import uniffi.yuyue_core.MarkStyle

/**
 * 写想法 / 改想法 bottom sheet on Android, aligned with iOS `PhoneThoughtSheet`:
 * - Unified warm-paper `ModalBottomSheet` (no Material `AlertDialog` + separate fullscreen `Dialog` split)
 * - Compact circular expand/collapse icon button in the header (no bulky "专注写作 / 退出专注" text pills)
 * - Live-styled `MarkText` quote zone + perforated `DashedSeam` + borderless direct-on-paper writing zone
 * - Bottom docked style & action bar with `MarkStyleRail` and porcelain-rim `YYButton`s.
 *
 * Empty text clears the thought; `null` when cancelled.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThoughtDialog(
    initial: String,
    quote: String? = null,
    subtitle: String = "",
    initialFocus: Boolean = false,
    currentStyle: MarkStyle? = null,
    onCopy: ((String) -> Unit)? = null,
    onStyleChange: ((MarkStyle) -> Unit)? = null,
    done: (String?) -> Unit,
) {
    var text by remember(initial) { mutableStateOf(initial) }
    var focusMode by remember(initial, initialFocus) { mutableStateOf(initialFocus) }
    var tallSheet by remember(initial, initialFocus) { mutableStateOf(initialFocus || initial.length > 120) }
    var quoteCollapsed by remember(initial) { mutableStateOf(false) }
    var activeStyle by remember(initial, currentStyle) { mutableStateOf(currentStyle ?: MarkStyle.YELLOW) }
    var copiedNote by remember(initial) { mutableStateOf(false) }
    var copiedQuote by remember(initial) { mutableStateOf(false) }
    var confirmingDelete by remember(initial) { mutableStateOf(false) }
    var confirmingDiscard by remember(initial) { mutableStateOf(false) }
    var dismissing by remember(initial) { mutableStateOf(false) }

    val focusRequester = remember { FocusRequester() }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val reduce = YYMotion.isReduceMotion()
    val isDirty = text.trim() != initial.trim()
    val latestDirty by rememberUpdatedState(isDirty)

    val sheetState = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        confirmValueChange = { target ->
            if (target == SheetValue.Hidden && latestDirty && !dismissing) {
                confirmingDiscard = true
                false
            } else {
                true
            }
        },
    )

    fun copyValue(value: String) {
        if (onCopy != null) {
            onCopy(value)
        } else {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("", value))
        }
    }

    fun finishCancel() {
        if (dismissing) return
        dismissing = true
        scope.launch {
            runCatching { sheetState.hide() }
            done(null)
        }
    }

    fun requestCancel() {
        if (isDirty) confirmingDiscard = true else finishCancel()
    }

    fun submitSave() {
        if (initial.isNotBlank() && text.isBlank()) {
            confirmingDelete = true
        } else {
            done(text)
        }
    }

    LaunchedEffect(initial) {
        runCatching { focusRequester.requestFocus() }
    }
    LaunchedEffect(copiedNote) {
        if (copiedNote) {
            delay(1400)
            copiedNote = false
        }
    }
    LaunchedEffect(copiedQuote) {
        if (copiedQuote) {
            delay(1400)
            copiedQuote = false
        }
    }

    val sheetBg by animateColorAsState(
        targetValue = if (focusMode) YY.c.bg else YY.c.card,
        animationSpec = if (reduce) tween(0) else YYMotion.quick(),
        label = "thoughtSheetBg",
    )

    ModalBottomSheet(
        onDismissRequest = {
            if (latestDirty && !dismissing) confirmingDiscard = true else done(null)
        },
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp),
        containerColor = sheetBg,
        contentWindowInsets = { WindowInsets(0) },
        dragHandle = { YYSheetDragHandle(top = 10.dp, bottom = 6.dp) },
    ) {
        BoxWithConstraints(
            Modifier
                .fillMaxWidth()
                .imePadding(),
        ) {
            val maxAvail = maxHeight
            val targetHeight = if (tallSheet) {
                maxAvail * 0.94f
            } else {
                (maxAvail * 0.58f).coerceAtLeast(388.dp).coerceAtMost(maxAvail * 0.86f)
            }
            val sheetHeight by animateDpAsState(
                targetValue = targetHeight,
                animationSpec = if (reduce) tween(0) else YYMotion.layout(),
                label = "thoughtSheetHeight",
            )

            Column(
                Modifier
                    .fillMaxWidth()
                    .height(sheetHeight),
            ) {
                ThoughtSheetHeader(
                    subtitle = subtitle,
                    hasExistingNote = initial.isNotEmpty(),
                    focusMode = focusMode,
                    isDirty = isDirty,
                    activeStyle = activeStyle,
                    onToggleFocus = {
                        focusMode = !focusMode
                        tallSheet = focusMode
                        if (!focusMode) quoteCollapsed = false
                    },
                    onClose = ::requestCancel,
                )

                if (!quote.isNullOrBlank()) {
                    ThoughtQuoteZone(
                        quote = quote,
                        activeStyle = activeStyle,
                        focusMode = focusMode,
                        quoteCollapsed = quoteCollapsed,
                        copiedQuote = copiedQuote,
                        onCopyQuote = {
                            copyValue(quote)
                            copiedQuote = true
                        },
                        onToggleCollapse = { quoteCollapsed = !quoteCollapsed },
                    )
                    ThoughtDashedSeam(Modifier.padding(horizontal = YY.s(20)))
                }

                ThoughtWritingZone(
                    text = text,
                    onTextChange = { text = it },
                    focusMode = focusMode,
                    focusRequester = focusRequester,
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                )

                ThoughtBottomBar(
                    text = text,
                    hasExistingNote = initial.isNotEmpty(),
                    activeStyle = activeStyle,
                    copiedNote = copiedNote,
                    onStyleChange = onStyleChange?.let { callback ->
                        { style ->
                            activeStyle = style
                            callback(style)
                        }
                    },
                    onCopyNote = {
                        copyValue(text.trim())
                        copiedNote = true
                    },
                    onDelete = { confirmingDelete = true },
                    onCancel = ::requestCancel,
                    onSave = ::submitSave,
                )
            }
        }
    }

    if (confirmingDelete) {
        app.yuyue.me.ConfirmDialog(
            title = t("删掉这条想法？"),
            text = t("划线还在，只删写下的想法。"),
            action = t("删掉"),
            confirm = { done("") },
            dismiss = { confirmingDelete = false },
        )
    }

    if (confirmingDiscard) {
        app.yuyue.me.ConfirmDialog(
            title = t("放弃未保存的改动？"),
            text = t("你刚才修改了想法内容，现在关闭不会保存。"),
            action = t("不保存"),
            confirm = ::finishCancel,
            dismiss = { confirmingDiscard = false },
        )
    }
}

@Composable
private fun ThoughtSheetHeader(
    subtitle: String,
    hasExistingNote: Boolean,
    focusMode: Boolean,
    isDirty: Boolean,
    activeStyle: MarkStyle,
    onToggleFocus: () -> Unit,
    onClose: () -> Unit,
) {
    val tint = YY.tint
    val reduce = YYMotion.isReduceMotion()
    Row(
        Modifier
            .fillMaxWidth()
            .padding(start = YY.s(20), end = YY.s(14), top = 2.dp, bottom = YY.s(10)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
    ) {
        Row(
            Modifier.weight(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(7)),
        ) {
            Row(
                Modifier
                    .clip(CircleShape)
                    .background(tint.accentSoft)
                    .padding(horizontal = 8.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Box(
                    Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(thoughtStyleDot(activeStyle)),
                )
                Text(
                    subtitle.ifEmpty { t("想法") },
                    style = YY.font(11f, FontWeight.Medium),
                    color = tint.accent,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            Text(
                when {
                    focusMode -> t("专注写作室")
                    hasExistingNote -> t("改想法")
                    else -> t("写想法")
                },
                style = YY.font(14f, FontWeight.SemiBold),
                color = YY.c.t1,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )

            if (isDirty) {
                Text(
                    t("· 未保存"),
                    style = YY.font(11f),
                    color = tint.accent,
                    maxLines = 1,
                )
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            val expandLabel = if (focusMode) t("退出专注") else t("专注写作")
            Box(
                Modifier
                    .size(40.dp)
                    .pressable(label = expandLabel, scale = 0.94f, onClick = onToggleFocus),
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    Modifier
                        .size(YY.s(28))
                        .clip(CircleShape)
                        .background(if (focusMode) tint.accentSoft else YY.c.inset)
                        .then(if (focusMode) Modifier.border(0.75.dp, tint.edge, CircleShape) else Modifier),
                    contentAlignment = Alignment.Center,
                ) {
                    AnimatedContent(
                        targetState = focusMode,
                        transitionSpec = {
                            if (reduce) fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                            else (fadeIn(YYMotion.quick()) + scaleIn(YYMotion.quick(), initialScale = 0.85f)) togetherWith
                                (fadeOut(YYMotion.quick()) + scaleOut(YYMotion.quick(), targetScale = 0.85f))
                        },
                        label = "thoughtFocusIcon",
                    ) { focused ->
                        Icon(
                            if (focused) Icons.collapse else Icons.expand,
                            contentDescription = expandLabel,
                            tint = if (focused) tint.accent else YY.c.t2,
                            modifier = Modifier.size(YY.s(11.5f)),
                        )
                    }
                }
            }

            Box(
                Modifier
                    .size(40.dp)
                    .pressable(label = t("关上"), scale = 0.94f, onClick = onClose),
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    Modifier
                        .size(YY.s(28))
                        .clip(CircleShape)
                        .background(YY.c.inset),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.close,
                        contentDescription = t("关上"),
                        tint = YY.c.t2,
                        modifier = Modifier.size(YY.s(10.5f)),
                    )
                }
            }
        }
    }
}

@Composable
private fun ThoughtQuoteZone(
    quote: String,
    activeStyle: MarkStyle,
    focusMode: Boolean,
    quoteCollapsed: Boolean,
    copiedQuote: Boolean,
    onCopyQuote: () -> Unit,
    onToggleCollapse: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = YY.s(20))
            .padding(bottom = YY.s(12)),
        verticalArrangement = Arrangement.spacedBy(YY.s(6)),
    ) {
        SelectionContainer {
            MarkText(
                text = quote,
                markStyle = activeStyle,
                style = YY.font(if (focusMode) 13.5f else 13f, family = YY.serif)
                    .copy(lineHeight = YY.sp(if (focusMode) 21f else 20f)),
                color = YY.c.t1,
                maxLines = if (quoteCollapsed) 1 else if (focusMode) 5 else 3,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(12)),
        ) {
            Text(
                if (copiedQuote) t("✓ 已复制原文") else t("复制原文"),
                style = YY.font(11.5f, if (copiedQuote) FontWeight.Medium else FontWeight.Normal),
                color = if (copiedQuote) YY.c.ok else YY.c.t3,
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .clickable(role = Role.Button, onClick = onCopyQuote)
                    .padding(vertical = 2.dp),
            )
            if (quote.length > 48) {
                Text(
                    if (quoteCollapsed) t("展开原文") else t("收起原文"),
                    style = YY.font(11.5f),
                    color = YY.c.t3,
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .clickable(role = Role.Button, onClick = onToggleCollapse)
                        .padding(vertical = 2.dp),
                )
            }
        }
    }
}

@Composable
private fun ThoughtDashedSeam(modifier: Modifier = Modifier) {
    val seamColor = YY.c.t3.copy(alpha = 0.28f)
    Canvas(modifier.fillMaxWidth().height(1.dp)) {
        val dash = 4.dp.toPx()
        drawLine(
            color = seamColor,
            start = Offset(0f, size.height / 2f),
            end = Offset(size.width, size.height / 2f),
            strokeWidth = 0.9.dp.toPx(),
            pathEffect = PathEffect.dashPathEffect(floatArrayOf(dash, dash), 0f),
        )
    }
}

@Composable
private fun ThoughtWritingZone(
    text: String,
    onTextChange: (String) -> Unit,
    focusMode: Boolean,
    focusRequester: FocusRequester,
    modifier: Modifier = Modifier,
) {
    val scroll = rememberScrollState()
    val fontSize = if (focusMode) 15.5f else 14.5f
    val lineHeight = if (focusMode) 24.5f else 23f
    Box(
        modifier
            .background(if (focusMode) Color.Transparent else YY.c.bg.copy(alpha = 0.65f))
            .padding(horizontal = YY.s(20))
            .padding(top = YY.s(11), bottom = YY.s(8)),
    ) {
        BasicTextField(
            value = text,
            onValueChange = onTextChange,
            textStyle = YY.font(fontSize).copy(color = YY.c.t1, lineHeight = YY.sp(lineHeight)),
            cursorBrush = SolidColor(YY.tint.accent),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(scroll)
                .focusRequester(focusRequester),
            decorationBox = { inner ->
                Box(Modifier.fillMaxSize()) {
                    if (text.isEmpty()) {
                        Text(
                            t("在纸面上自由写下你的想法，支持分段与修改…"),
                            style = YY.font(fontSize).copy(lineHeight = YY.sp(lineHeight)),
                            color = YY.c.t3.copy(alpha = 0.8f),
                        )
                    }
                    inner()
                }
            },
        )
    }
}

@Composable
private fun ThoughtBottomBar(
    text: String,
    hasExistingNote: Boolean,
    activeStyle: MarkStyle,
    copiedNote: Boolean,
    onStyleChange: ((MarkStyle) -> Unit)?,
    onCopyNote: () -> Unit,
    onDelete: () -> Unit,
    onCancel: () -> Unit,
    onSave: () -> Unit,
) {
    val tint = YY.tint
    val trimmedNotEmpty = text.trim().isNotEmpty()
    Column(
        Modifier
            .fillMaxWidth()
            .background(YY.c.card)
            .windowInsetsPadding(WindowInsets.navigationBars.exclude(WindowInsets.ime)),
    ) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = YY.s(18))
                .padding(top = YY.s(10), bottom = YY.s(10)),
            verticalArrangement = Arrangement.spacedBy(YY.s(4)),
        ) {
            if (onStyleChange != null) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        for (style in markFillStyles) {
                            val selected = activeStyle == style
                            val label = when (style) {
                                MarkStyle.YELLOW -> t("黄色")
                                MarkStyle.BLUE -> t("蓝色")
                                else -> t("粉色")
                            }
                            Box(
                                Modifier
                                    .size(24.dp)
                                    .clip(CircleShape)
                                    .then(if (selected) Modifier.border(1.5.dp, tint.accent, CircleShape) else Modifier)
                                    .padding(2.5.dp)
                                    .clip(CircleShape)
                                    .background(style.swatchFill)
                                    .border(
                                        0.5.dp,
                                        if (YY.dark) Color.White.copy(alpha = 0.14f) else Color(0xFF332E29).copy(alpha = 0.10f),
                                        CircleShape,
                                    )
                                    .semantics { contentDescription = label }
                                    .clickable(role = Role.Button) { onStyleChange(style) },
                            )
                        }
                    }
                    MarkStyleRail(selected = activeStyle, compact = true, onSelect = onStyleChange)
                    Spacer(Modifier.weight(1f))
                    Text(
                        t("%lld 字", text.length),
                        style = YY.font(11.5f, tnum = true),
                        color = YY.c.t3,
                    )
                }
            }

            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                if (trimmedNotEmpty) {
                    Row(
                        Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(role = Role.Button, onClick = onCopyNote)
                            .padding(horizontal = 4.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        Icon(
                            if (copiedNote) Icons.check else Icons.copy,
                            contentDescription = null,
                            tint = if (copiedNote) YY.c.ok else YY.c.t2,
                            modifier = Modifier.size(13.dp),
                        )
                        Text(
                            if (copiedNote) t("已复制") else t("复制"),
                            style = YY.font(12f, if (copiedNote) FontWeight.Medium else FontWeight.Normal),
                            color = if (copiedNote) YY.c.ok else YY.c.t2,
                            maxLines = 1,
                        )
                    }
                }
                if (hasExistingNote) {
                    Text(
                        t("删掉想法"),
                        style = YY.font(12f, FontWeight.Medium),
                        color = YY.c.danger,
                        maxLines = 1,
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(role = Role.Button, onClick = onDelete)
                            .padding(horizontal = 4.dp, vertical = 6.dp),
                    )
                }
                if (onStyleChange == null) {
                    Text(
                        t("%lld 字", text.length),
                        style = YY.font(11.5f, tnum = true),
                        color = YY.c.t3,
                        maxLines = 1,
                    )
                }
                Spacer(Modifier.weight(1f))
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    YYButton(t("取消"), ButtonKind.Ghost, ButtonSize.Small, onClick = onCancel)
                    YYButton(t("保存"), ButtonKind.Main, ButtonSize.Small, onClick = onSave)
                }
            }
        }
    }
}

@Composable
private fun thoughtStyleDot(style: MarkStyle): Color = when (style) {
    MarkStyle.YELLOW -> Color(0xFFD9A636)
    MarkStyle.BLUE -> Color(0xFF4F8FC2)
    MarkStyle.PINK -> Color(0xFFD46B6E)
    MarkStyle.WAVE -> markWaveInk
    else -> YY.tint.accent
}
