package app.yuyue.pdf

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.SyncDialogSystemBars
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.notes.MarkStyleRail
import app.yuyue.notes.MarkText
import app.yuyue.notes.markFillStyles
import app.yuyue.notes.swatchFill
import app.yuyue.t
import kotlinx.coroutines.delay
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle

/** Modal bottom sheet with two tabs: PDF 目录 (outline) and 笔记 (marks & thoughts). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PdfTocAndNotesSheet(
    model: PdfModel,
    initialTab: Int = 0,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var tab by remember { mutableIntStateOf(initialTab) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.76f)
                .navigationBarsPadding(),
        ) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Column(Modifier.weight(1f)) {
                    Text(
                        model.title,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                        color = YY.c.t1,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        t("第 %lld / %lld 页", model.page + 1, model.pageCount),
                        fontSize = 11.5.sp,
                        style = YY.tnum,
                        color = YY.c.t3,
                    )
                }
                Box(
                    Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .clickable(onClick = onDismiss),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t1, modifier = Modifier.size(14.dp))
                }
            }

            Spacer(Modifier.height(10.dp))
            YYSegments(
                items = listOf(0 to t("目录"), 1 to t("笔记")),
                selection = tab,
                onSelect = { tab = it },
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
            )
            Spacer(Modifier.height(10.dp))

            if (tab == 0) {
                PdfOutlineTab(model, onDismiss)
            } else {
                PdfNotesTab(model, onDismiss)
            }
        }
    }
}

@Composable
private fun PdfOutlineTab(model: PdfModel, onDismiss: () -> Unit) {
    val chapters = model.chapters
    if (chapters.isEmpty()) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 24.dp, vertical = 56.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(t("这个 PDF 没有目录"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
            Text(t("可以用书内搜索找内容"), fontSize = 12.sp, color = YY.c.t3)
        }
        return
    }

    val currentId = model.currentChapter?.id
    val currentIdx = chapters.indexOfFirst { it.id == currentId }.coerceAtLeast(0)
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = (currentIdx - 2).coerceAtLeast(0))

    LazyColumn(
        state = listState,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp)),
    ) {
        itemsIndexed(chapters, key = { _, c -> c.id }) { idx, c ->
            if (idx > 0) HorizontalDivider(color = YY.c.line, thickness = 0.5.dp, modifier = Modifier.padding(horizontal = 12.dp))
            val now = c.id == currentId
            val done = currentId != null && c.id < currentId
            Row(
                Modifier
                    .fillMaxWidth()
                    .clickable {
                        model.go(c.page)
                        onDismiss()
                    }
                    .padding(start = (14 + c.depth * 14).dp, end = 14.dp, top = 12.dp, bottom = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    c.title,
                    fontSize = if (c.depth == 0) 13.5.sp else 12.5.sp,
                    fontWeight = if (now) FontWeight.SemiBold else FontWeight.Normal,
                    color = when {
                        now -> YY.tint.accent
                        done -> YY.c.t3
                        else -> YY.c.t1
                    },
                    maxLines = if (now) 3 else 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    "${c.page + 1}",
                    fontSize = 11.5.sp,
                    style = YY.tnum,
                    fontWeight = if (now) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (now) YY.tint.accent else YY.c.t3,
                )
            }
        }
    }
}

@Composable
private fun PdfNotesTab(model: PdfModel, onDismiss: () -> Unit) {
    val marks = model.marks
    if (marks.isEmpty()) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 24.dp, vertical = 56.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(t("还没有划线"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t2)
            Text(t("长按正文即可划线或写想法"), fontSize = 12.sp, color = YY.c.t3)
        }
        return
    }

    LazyColumn(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(marks, key = { it.id }) { mark ->
            val markPage = mark.start.sentence.toInt()
            val here = markPage == model.page
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.card)
                    .border(0.5.dp, YY.c.line, RoundedCornerShape(12.dp))
                    .clickable {
                        model.goToMark(mark)
                        onDismiss()
                    }
                    .padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        if (here) t("第 %lld 页 · 这一页", markPage + 1) else t("第 %lld 页", markPage + 1),
                        fontSize = 11.sp,
                        fontWeight = if (here) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (here) YY.tint.accent else YY.c.t3,
                        style = YY.tnum,
                        modifier = Modifier.weight(1f),
                    )
                    Icon(
                        Icons.edit,
                        t("写想法"),
                        tint = YY.c.t2,
                        modifier = Modifier
                            .size(28.dp)
                            .clickable {
                                model.writingMark = mark
                                onDismiss()
                            }
                            .padding(5.dp),
                    )
                    Icon(
                        Icons.delete,
                        t("删除划线"),
                        tint = YY.c.danger,
                        modifier = Modifier
                            .size(28.dp)
                            .clickable { model.deleteMark(mark) }
                            .padding(5.dp),
                    )
                }
                MarkText(
                    mark = mark,
                    style = TextStyle(fontSize = 14.sp, lineHeight = 22.sp),
                    color = YY.c.t1,
                    maxLines = 4,
                )
                mark.note?.takeIf { it.isNotBlank() }?.let { note ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(
                            Modifier
                                .width(2.dp)
                                .height(18.dp)
                                .background(YY.c.line, RoundedCornerShape(1.dp)),
                        )
                        Text(
                            note,
                            fontSize = 13.sp,
                            lineHeight = 20.sp,
                            fontStyle = FontStyle.Italic,
                            color = YY.c.t1.copy(alpha = 0.92f),
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            }
        }
    }
}

/** Modal bottom sheet for in-PDF full-text search. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PdfSearchSheet(
    model: PdfModel,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val focusRequester = remember { FocusRequester() }

    LaunchedEffect(Unit) {
        delay(120)
        runCatching { focusRequester.requestFocus() }
    }

    LaunchedEffect(model.searchQuery) {
        if (model.searchQuery.isBlank()) {
            model.runSearch()
        } else {
            delay(280)
            model.runSearch()
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = YY.c.bg,
        dragHandle = { YYSheetDragHandle() },
    ) {
        SyncDialogSystemBars()
        Column(
            Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.78f)
                .imePadding()
                .navigationBarsPadding(),
        ) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(YY.c.inset)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Icons.search, null, tint = YY.c.t3, modifier = Modifier.size(17.dp))
                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                    if (model.searchQuery.isEmpty()) {
                        Text(t("在这个 PDF 里找"), fontSize = 14.sp, color = YY.c.t3)
                    }
                    BasicTextField(
                        value = model.searchQuery,
                        onValueChange = { model.updateSearchQuery(it) },
                        singleLine = true,
                        textStyle = TextStyle(fontSize = 14.sp, color = YY.c.t1),
                        cursorBrush = SolidColor(YY.tint.accent),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                        keyboardActions = KeyboardActions(onSearch = { model.runSearch() }),
                        modifier = Modifier
                            .fillMaxWidth()
                            .focusRequester(focusRequester),
                    )
                }
                if (model.searchQuery.isNotEmpty()) {
                    Icon(
                        Icons.xmarkCircleFill,
                        t("清空"),
                        tint = YY.c.t3,
                        modifier = Modifier
                            .size(20.dp)
                            .clickable { model.updateSearchQuery("") },
                    )
                }
            }

            Spacer(Modifier.height(10.dp))

            when {
                model.searching -> {
                    Box(Modifier.fillMaxWidth().padding(vertical = 36.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(modifier = Modifier.size(22.dp), strokeWidth = 2.dp, color = YY.tint.accent)
                    }
                }
                model.searchQuery.isNotBlank() -> {
                    val countLabel = when {
                        model.searchHits.isEmpty() -> t("没找到")
                        model.searchHits.size >= 300 -> t("300 多处")
                        else -> t("%lld 处", model.searchHits.size)
                    }
                    Text(
                        countLabel,
                        fontSize = 12.sp,
                        color = YY.c.t3,
                        style = YY.tnum,
                        modifier = Modifier.padding(horizontal = 18.dp, vertical = 4.dp),
                    )
                    LazyColumn(
                        Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        items(model.searchHits, key = { it.id }) { hit ->
                            Column(
                                Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(YY.c.card)
                                    .border(0.5.dp, YY.c.line, RoundedCornerShape(10.dp))
                                    .clickable {
                                        model.jumpToSearchHit(hit)
                                        onDismiss()
                                    }
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Text(
                                    t("第 %lld 页", hit.page + 1),
                                    fontSize = 11.sp,
                                    color = YY.c.t3,
                                    style = YY.tnum,
                                )
                                Text(
                                    text = buildAnnotatedString {
                                        append(hit.before)
                                        withStyle(SpanStyle(color = YY.c.t1, fontWeight = FontWeight.Bold, background = YY.c.mkY.copy(alpha = 0.55f))) {
                                            append(hit.match)
                                        }
                                        append(hit.after)
                                    },
                                    fontSize = 13.sp,
                                    lineHeight = 19.sp,
                                    color = YY.c.t2,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/** Floating selection & mark-editing action bar anchored near the bottom of the PDF screen. */
@Composable
fun PdfSelectionBar(
    selection: PdfSelection?,
    editingMark: Mark?,
    activeStyle: MarkStyle,
    onPickStyle: (MarkStyle) -> Unit,
    onWriteThought: () -> Unit,
    onReadFromHere: () -> Unit,
    onCopy: () -> Unit,
    onDeleteMark: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val active = editingMark != null || selection != null
    if (!active) return

    Column(
        modifier = modifier
            .shadow(12.dp, RoundedCornerShape(18.dp), clip = false)
            .clip(RoundedCornerShape(18.dp))
            .background(YY.c.card.copy(alpha = 0.98f))
            .border(0.5.dp, YY.c.line, RoundedCornerShape(18.dp))
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // Row 1: 3 fill colour swatches + 3 line styles (wave / underline / dotted)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            for (st in markFillStyles) {
                val chosen = editingMark?.style == st
                Box(
                    Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .border(
                            width = if (chosen) 2.dp else 0.75.dp,
                            color = if (chosen) YY.tint.accent else Color.Black.copy(alpha = 0.14f),
                            shape = CircleShape,
                        )
                        .padding(3.dp)
                        .clip(CircleShape)
                        .background(st.swatchFill)
                        .clickable { onPickStyle(st) },
                )
            }
            MarkStyleRail(
                selected = editingMark?.style ?: activeStyle,
                compact = true,
                onSelect = onPickStyle,
            )
        }

        HorizontalDivider(color = YY.c.line, thickness = 0.5.dp)

        // Row 2: Actions (写想法 / 从这听 / 复制 / 删除)
        Row(
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            PdfBarAction(
                icon = Icons.edit,
                label = if (editingMark?.note.isNullOrBlank()) t("写想法") else t("改想法"),
                tint = YY.c.t1,
                onClick = onWriteThought,
            )
            PdfBarAction(
                icon = Icons.speakerWave,
                label = t("从这听"),
                tint = YY.c.t1,
                onClick = onReadFromHere,
            )
            PdfBarAction(
                icon = Icons.copy,
                label = t("复制"),
                tint = YY.c.t1,
                onClick = onCopy,
            )
            if (onDeleteMark != null) {
                PdfBarAction(
                    icon = Icons.delete,
                    label = t("删除"),
                    tint = YY.c.danger,
                    onClick = onDeleteMark,
                )
            }
        }
    }
}

@Composable
private fun PdfBarAction(
    icon: ImageVector,
    label: String,
    tint: Color,
    onClick: () -> Unit,
) {
    Column(
        Modifier
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Icon(icon, label, tint = tint, modifier = Modifier.size(17.dp))
        Text(label, fontSize = 11.sp, color = tint)
    }
}
