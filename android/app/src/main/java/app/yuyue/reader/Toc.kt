package app.yuyue.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.sp
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.Icons
import app.yuyue.design.ProgressLine
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYSegments
import app.yuyue.shelf.BookCover
import app.yuyue.t
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.SectionKind
import uniffi.yuyue_core.TocItem
import kotlin.math.roundToInt

/** "第五回 游幻境指迷十二钗": the number and the name, when the title has both. */
class ChapterTitle(title: String) {
    val number: String?
    val name: String

    init {
        val t = title.trim()
        val m = Regex("""^(第[〇零一二三四五六七八九十百千两\d]+[回章节卷部篇集])[\s　:：、.]*(.*)$""").find(t)
        if (m != null && m.groupValues[2].isNotEmpty()) {
            number = m.groupValues[1]
            name = m.groupValues[2]
        } else {
            number = null
            name = t
        }
    }
}

/** One line of 目录: an entry and the sections it covers, up to the next entry's. */
data class TocChapter(
    val id: Int,
    val title: String,
    val depth: Int,
    val item: TocItem,
    val sections: IntRange,
    val isBoilerplate: Boolean = false,
)

/** The book's own table of contents; with none, the sections that have something to read. */
val ReaderModel.tocChapters: List<TocChapter>
    get() {
        val d = detail ?: return emptyList()
        var items = d.toc
        if (items.isEmpty()) {
            items = d.sections.mapIndexedNotNull { i, s ->
                if (!s.linear || s.kind != SectionKind.TEXT || s.continued) null
                else TocItem(s.title ?: t("第 %lld 节", i + 1), 0u, i.toUInt(), null, null)
            }
        }
        return items.mapIndexed { i, item ->
            val start = item.section.toInt()
            val end = items.drop(i + 1).firstOrNull { it.section.toInt() > start }?.section?.toInt() ?: d.sections.size
            val range = start until maxOf(start + 1, end)
            val coveredKinds = range.mapNotNull { d.sections.getOrNull(it)?.kind }
            val boilerplate = coveredKinds.isNotEmpty() && coveredKinds.all { it == SectionKind.BOILERPLATE }
            TocChapter(i, item.title, item.depth.toInt(), item, range, boilerplate)
        }
    }

fun ReaderModel.currentChapter(chapters: List<TocChapter>): Int? {
    pinnedTocChapterID?.let { pinned ->
        if (chapters.any { it.id == pinned }) return pinned
    }
    return chapters.lastOrNull { ch ->
        val s = ch.item.section.toInt()
        when {
            s < section -> true
            s > section -> false
            else -> {
                val anchorSentence = ch.item.sentence?.toInt()
                anchorSentence == null || anchorSentence <= sentence
            }
        }
    }?.id ?: chapters.firstOrNull { it.item.section.toInt() == section }?.id
}

/** About how long the chapter takes to read. */
fun ReaderModel.minutes(c: TocChapter): Int = c.sections.sumOf { minutes(it) }

/** How far into the chapter, by its sections' length. */
fun ReaderModel.within(c: TocChapter): Double {
    val d = detail ?: return 0.0
    val units = c.sections.map { (d.sections.getOrNull(it)?.units ?: 0u).toDouble() }
    val total = units.sum()
    if (total <= 0) return 0.0
    var done = 0.0
    c.sections.forEachIndexed { k, i ->
        if (i < section) done += units[k]
        if (i == section) done += units[k] * sentence / maxOf(1, sentenceCount)
    }
    return minOf(1.0, done / total)
}

/** 目录: the book on top, then 目录 · 书签 · 笔记. The chapter being read sits in
 *  the middle in the accent, with a line for how far into it; the ones read are faded. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TocSheet(model: ReaderModel, initialTab: Int = 0, dismiss: () -> Unit) {
    var tab by remember(initialTab) { mutableStateOf(initialTab) }
    var editing by remember { mutableStateOf<Mark?>(null) }
    var editingFocus by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf<app.yuyue.notes.QuoteShare?>(null) }
    var scrubbingFraction by remember { mutableStateOf<Double?>(null) }
    val chapters = remember(model.detail) { model.tocChapters }
    val current = model.currentChapter(chapters)
    val highlighted = scrubbingFraction?.let { model.chapterAtFraction(it)?.id } ?: current
    fun openEdit(mark: Mark, focus: Boolean) {
        editingFocus = focus
        editing = mark
    }
    fun shareMark(mark: Mark) {
        val d = model.detail ?: return
        val summary = d.summary
        val chapter = ReaderModel.chapterTitle(d, mark.section.toInt())
        sharing = app.yuyue.notes.QuoteShare(
            text = mark.text,
            note = mark.note,
            title = summary.title,
            author = summary.authors.firstOrNull(),
            chapter = chapter?.takeIf { it != summary.title },
            coverPath = summary.coverPath,
        )
    }
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle() }) {
        Box(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().padding(top = YY.s(4)), verticalArrangement = Arrangement.spacedBy(YY.s(12))) {
                Header(
                    model = model,
                    chapters = chapters,
                    current = highlighted,
                    scrubbingFraction = scrubbingFraction,
                    onScrubbingChanged = { scrubbingFraction = it },
                    onOpenJump = {
                        dismiss()
                        model.openProgressJump(editing = true)
                    },
                    dismiss = dismiss,
                )
                YYSegments(
                    listOf(0 to t("目录"), 1 to (if (model.bookmarks.isEmpty()) t("书签") else t("书签 %lld", model.bookmarks.size)), 2 to (if (model.marks.isEmpty()) t("笔记") else t("笔记 %lld", model.marks.size))),
                    tab, { tab = it }, modifier = Modifier.padding(horizontal = YY.s(14)).fillMaxWidth(),
                )
                // Another tab's list fades in where the last one was.
                val reduce = app.yuyue.design.YYMotion.isReduceMotion()
                androidx.compose.animation.AnimatedContent(tab, transitionSpec = { app.yuyue.design.YYMotion.swap(reduce) }, label = "tocTab") { shownTab ->
                    when (shownTab) {
                        0 -> Chapters(model, chapters, highlighted, dismiss)
                        1 -> Bookmarks(model, dismiss)
                        else -> Marks(model, ::openEdit, ::shareMark, dismiss)
                    }
                }
            }
            model.toast?.let { toast ->
                app.yuyue.shelf.UndoToast(
                    toast, undo = model::undoToast,
                    modifier = Modifier.align(Alignment.BottomCenter).padding(horizontal = YY.s(16), vertical = YY.s(12)),
                )
            }
        }
    }
    editing?.let { m ->
        ThoughtDialog(
            initial = m.note ?: "",
            quote = m.text,
            initialFocus = editingFocus,
            currentStyle = m.style,
            onCopy = { model.copyText(it) },
            onStyleChange = { model.setStyle(it, m) },
        ) { text ->
            if (text != null) model.setNote(text, m)
            editing = null
        }
    }
    sharing?.let { quote ->
        app.yuyue.notes.QuoteShareSheet(quote) { sharing = null }
    }
}

@Composable
private fun Header(
    model: ReaderModel,
    chapters: List<TocChapter>,
    current: Int?,
    scrubbingFraction: Double?,
    onScrubbingChanged: (Double?) -> Unit,
    onOpenJump: () -> Unit,
    dismiss: () -> Unit,
) {
    val book = model.detail?.summary
    val activeFraction = scrubbingFraction ?: model.bookFraction
    val activeChapter = scrubbingFraction?.let { model.chapterAtFraction(it) }
        ?: current?.let { id -> chapters.firstOrNull { it.id == id } }
    val at = activeChapter?.let { ChapterTitle(it.title).number ?: it.title }
    val pct = (activeFraction * 100.0).roundToInt()
    val totalPages = model.totalEstimatedPages
    val pageNum = if (scrubbingFraction == null && model.bookPage != null) {
        model.bookPage!!.coerceIn(1, totalPages)
    } else {
        ReaderProgressNav.estimatedPage(activeFraction, totalPages)
    }
    val segments = remember(model.detail) { model.progressSegments }
    val here = model.bookmarkHere

    Column(Modifier.padding(horizontal = YY.s(16)), verticalArrangement = Arrangement.spacedBy(YY.s(6))) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(11))) {
            if (book != null) BookCover(book, Modifier.width(YY.s(30)))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
                Text(book?.title ?: t("目录"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
                book?.authors?.firstOrNull()?.takeIf { it.isNotBlank() }?.let { author ->
                    Text(author, style = YY.font(10.5f), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Box(
                Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = if (here == null) t("加书签") else t("拿掉书签")) { model.toggleBookmark() },
                contentAlignment = Alignment.Center,
            ) {
                Box(Modifier.size(YY.s(26)).background(if (here != null) YY.tint.accentSoft else YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(if (here == null) Icons.bookmarkOutline else Icons.bookmark, if (here == null) t("加书签") else t("拿掉书签"), tint = if (here == null) YY.c.t1 else YY.tint.accent, modifier = Modifier.size(YY.s(13)))
                }
            }
            Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("关闭"), onClick = dismiss), contentAlignment = Alignment.CenterEnd) {
                Box(Modifier.size(YY.s(26)).background(YY.c.inset, CircleShape), contentAlignment = Alignment.Center) {
                    Icon(Icons.close, t("关闭"), tint = YY.c.t1, modifier = Modifier.size(YY.s(11)))
                }
            }
        }

        // Interactive micro-gapped chapter-segmented whole-book scrubber
        SegmentedBookProgressBar(
            segments = segments,
            fraction = model.bookFraction,
            originFraction = model.returnOriginFraction,
            accent = YY.tint.accent,
            trackColor = YY.c.line,
            surfaceColor = YY.c.bg,
            previewText = { f ->
                val ch = model.chapterAtFraction(f)
                val label = ch?.let { ChapterTitle(it.title).number ?: it.title } ?: ""
                val p = ReaderProgressNav.estimatedPage(f, totalPages)
                label to t("%lld 页 · %lld%%", p, (f * 100.0).roundToInt())
            },
            showPreviewPill = true,
            onScrubbingChanged = onScrubbingChanged,
            onCommit = { f -> model.seekToFraction(f) },
        )

        // Clickable progress readout: opens inline jump card directly in edit mode
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .clickable(onClickLabel = t("点击输入页码或百分比跳页"), onClick = onOpenJump)
                .padding(vertical = YY.s(2)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(5)),
        ) {
            Text(
                listOfNotNull(at?.let { t("读到%@", it) }, "$pct%").joinToString(" · "),
                style = YY.font(11f, FontWeight.SemiBold, tnum = true),
                color = YY.tint.accent,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false),
            )
            Icon(Icons.chevronRight, null, tint = YY.tint.accent.copy(alpha = 0.7f), modifier = Modifier.size(11.dp))
            Spacer(Modifier.weight(1f))
            Text(
                t("第 %lld / %lld 页", pageNum, totalPages),
                style = YY.font(10.5f, tnum = true),
                color = YY.c.t3,
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun Chapters(model: ReaderModel, chapters: List<TocChapter>, current: Int?, dismiss: () -> Unit) {
    if (chapters.isEmpty()) return Empty(t("这本书没有目录"), t("书里没写章节，往后翻就行"))
    val main = remember(chapters) { chapters.filterNot { it.isBoilerplate } }
    val appendix = remember(chapters) { chapters.filter { it.isBoilerplate } }
    val numberWidth = remember(chapters) {
        val sample = main.ifEmpty { chapters }
        val widest = sample.maxOfOrNull { c ->
            val num = ChapterTitle(c.title).number ?: return@maxOfOrNull 0f
            num.fold(0f) { acc, ch -> acc + if (ch.code < 128) 0.65f else 1f }
        } ?: 0f
        if (widest <= 0f) 46f else (widest * 11.5f + 6f).coerceIn(46f, 84f)
    }
    val state = rememberLazyListState()
    LaunchedEffect(current, main, appendix) {
        if (current != null) {
            val mainPos = main.indexOfFirst { it.id == current }
            val target = if (mainPos >= 0) {
                mainPos
            } else {
                val appPos = appendix.indexOfFirst { it.id == current }
                if (appPos >= 0) main.size + 1 + appPos else -1
            }
            if (target >= 0) state.scrollToItem(maxOf(0, target - 3))
        }
    }
    val cardRadius = YY.s(14)
    val appendixRadius = YY.s(12)
    LazyColumn(
        state = state,
        modifier = Modifier.padding(horizontal = YY.s(14)).fillMaxWidth(),
    ) {
        if (main.isNotEmpty()) {
            itemsIndexed(main, key = { _, c -> c.id }) { i, c ->
                val shape = RoundedCornerShape(
                    topStart = if (i == 0) cardRadius else 0.dp,
                    topEnd = if (i == 0) cardRadius else 0.dp,
                    bottomStart = if (i == main.lastIndex) cardRadius else 0.dp,
                    bottomEnd = if (i == main.lastIndex) cardRadius else 0.dp,
                )
                Column(Modifier.fillMaxWidth().clip(shape).background(YY.c.card, shape)) {
                    if (i > 0) Box(Modifier.padding(horizontal = YY.s(12)).fillMaxWidth().height(0.5.dp).background(YY.c.line))
                    ChapterRow(model, c, current, numberWidth) { model.go(c.item); dismiss() }
                }
            }
        }
        if (appendix.isNotEmpty()) {
            item(key = "appendix-header") {
                Text(
                    t("附录与版权"),
                    style = YY.font(10.5f),
                    color = YY.c.t3,
                    modifier = Modifier.padding(start = YY.s(6), top = if (main.isEmpty()) 0.dp else YY.s(14), bottom = YY.s(6)),
                )
            }
            itemsIndexed(appendix, key = { _, c -> c.id }) { i, c ->
                val shape = RoundedCornerShape(
                    topStart = if (i == 0) appendixRadius else 0.dp,
                    topEnd = if (i == 0) appendixRadius else 0.dp,
                    bottomStart = if (i == appendix.lastIndex) appendixRadius else 0.dp,
                    bottomEnd = if (i == appendix.lastIndex) appendixRadius else 0.dp,
                )
                Column(Modifier.fillMaxWidth().clip(shape).background(YY.c.card, shape)) {
                    if (i > 0) Box(Modifier.padding(horizontal = YY.s(12)).fillMaxWidth().height(0.5.dp).background(YY.c.line))
                    BoilerplateRow(c, current) { model.go(c.item); dismiss() }
                }
            }
        }
        item(key = "toc-bottom-spacer") { Spacer(Modifier.height(YY.s(20))) }
    }
}

@Composable
private fun BoilerplateRow(c: TocChapter, current: Int?, go: () -> Unit) {
    val now = c.id == current
    val accent = YY.tint.accent
    Row(
        Modifier.fillMaxWidth().clickable(onClick = go).padding(horizontal = YY.s(12), vertical = YY.s(9)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
    ) {
        Icon(Icons.docText, null, tint = if (now) accent else YY.c.t3, modifier = Modifier.size(YY.s(13)))
        Text(
            c.title,
            style = YY.font(11f, if (now) FontWeight.SemiBold else FontWeight.Normal),
            color = if (now) accent else YY.c.t2,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Box(
            Modifier.background(if (now) YY.tint.accentSoft else YY.c.inset, RoundedCornerShape(YY.s(5)))
                .padding(horizontal = YY.s(6), vertical = YY.s(2)),
        ) {
            Text(t("版权"), style = YY.font(9.5f), color = if (now) accent else YY.c.t3, maxLines = 1)
        }
    }
}

/** 第几回, the name, the minutes; this one in the accent, its name whole, a line under. */
@Composable
private fun ChapterRow(model: ReaderModel, c: TocChapter, current: Int?, numberWidth: Float, go: () -> Unit) {
    val now = c.id == current
    val done = (current ?: -1) > c.id
    val title = ChapterTitle(c.title)
    val accent = YY.tint.accent
    val minutes = model.minutes(c)
    val note = if (now) t("还剩 %lld 分钟", maxOf(1, (minutes * (1 - model.within(c))).roundToInt())) else t("%lld 分钟", minutes)
    Row(Modifier.fillMaxWidth().clickable(onClick = go).padding(horizontal = YY.s(12), vertical = YY.s(11)), horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
        if (title.number != null) {
            Text(title.number, style = YY.font(10.5f, if (now) FontWeight.SemiBold else FontWeight.Normal, tnum = true), color = if (now) accent else YY.c.t3, maxLines = 1, modifier = Modifier.width(YY.s(numberWidth)))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(8))) {
            Row(horizontalArrangement = Arrangement.spacedBy(YY.s(6))) {
                Text(
                    title.name, style = YY.font(11.5f, if (now) FontWeight.SemiBold else FontWeight.Normal),
                    color = if (done) YY.c.t3 else if (now) accent else YY.c.t1,
                    maxLines = if (now) 3 else 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f).padding(start = YY.s(12) * c.depth),
                )
                Text(note, style = YY.font(10f, if (now) FontWeight.SemiBold else FontWeight.Normal, tnum = true), color = if (now) accent else YY.c.t3, maxLines = 1)
            }
            if (now) ProgressLine(model.within(c), YY.s(3))
        }
    }
}

@Composable
private fun Bookmarks(model: ReaderModel, dismiss: () -> Unit) {
    val here = model.bookmarkHere
    if (model.bookmarks.isEmpty()) return Empty(t("还没有书签"), t("点右上角的书签键，就给这一页加上书签"), action = t("给这一页加书签") to { model.toggleBookmark() })
    LazyColumn(Modifier.padding(horizontal = YY.s(14)).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(YY.s(8))) {
        item(key = "toggle-here") {
            Row(
                Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(YY.s(12))).clickable { model.toggleBookmark() }.padding(horizontal = YY.s(12), vertical = YY.s(10)),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                Icon(if (here == null) Icons.bookmarkOutline else Icons.bookmark, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(14)))
                Text(if (here == null) t("给这一页加书签") else t("拿掉这一页的书签"), style = YY.font(11.5f, FontWeight.SemiBold), color = YY.tint.accent)
            }
        }
        itemsIndexed(model.bookmarks, key = { _, b -> b.id }) { _, b ->
            Column(
                Modifier.fillMaxWidth().background(YY.c.card, RoundedCornerShape(YY.s(12))).clickable { model.jump(b.section.toInt(), b.sentence.toInt()); dismiss() }
                    .padding(YY.s(12)),
                verticalArrangement = Arrangement.spacedBy(YY.s(4)),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(5))) {
                    Icon(Icons.bookmark, null, tint = YY.tint.accent, modifier = Modifier.size(YY.s(10)))
                    Text(model.place(b.section.toInt(), b.sentence.toInt()), style = YY.font(10f, tnum = true), color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Text(t("删除"), style = YY.font(10f), color = YY.c.danger, modifier = Modifier.clickable { model.deleteBookmark(b) }.padding(horizontal = 4.dp, vertical = 2.dp))
                }
                Text(b.text, style = YY.font(11.5f), color = YY.c.t1, maxLines = 2)
            }
        }
    }
}

@Composable
private fun Marks(model: ReaderModel, edit: (Mark, Boolean) -> Unit, share: (Mark) -> Unit, dismiss: () -> Unit) {
    if (model.marks.isEmpty()) return Empty(t("还没有划线"), t("长按选中文字，点一个颜色就划上"))
    var filter by remember { mutableStateOf("all") }
    var selecting by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var confirmDelete by remember { mutableStateOf(false) }
    var styleMenu by remember { mutableStateOf(false) }
    var expandedIds by remember { mutableStateOf(setOf<String>()) }

    fun stopSelecting() { selecting = false; selected = emptySet() }
    fun toggleId(id: String) {
        selecting = true
        selected = if (id in selected) selected - id else selected + id
    }

    val shown = when (filter) {
        "plain" -> model.marks.filter { it.note.isNullOrBlank() }
        "thoughts" -> model.marks.filter { !it.note.isNullOrBlank() }
        else -> model.marks
    }
    val picked = shown.filter { it.id in selected }
    val allSelected = shown.isNotEmpty() && picked.size == shown.size

    androidx.compose.runtime.LaunchedEffect(filter) { stopSelecting() }

    Column(Modifier.fillMaxSize()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = YY.s(14), vertical = YY.s(6)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(YY.s(6)),
        ) {
            if (selecting) {
                Text(
                    if (picked.isEmpty()) t("点选要处理的标注") else t("已选 %lld 条", picked.size),
                    style = YY.font(12f, FontWeight.SemiBold, tnum = true),
                    color = YY.c.t1,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    t("完成"),
                    style = YY.font(12f, FontWeight.SemiBold),
                    color = YY.tint.accent,
                    modifier = Modifier.clip(CircleShape).clickable { stopSelecting() }.padding(horizontal = 10.dp, vertical = 4.dp),
                )
            } else {
                for ((key, title) in listOf("all" to t("全部"), "plain" to t("仅划线"), "thoughts" to t("想法"))) {
                    val on = filter == key
                    Text(
                        title,
                        style = YY.font(11f, if (on) FontWeight.SemiBold else FontWeight.Normal),
                        color = if (on) YY.tint.accent else YY.c.t2,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (on) YY.tint.black else YY.c.pill, CircleShape)
                            .border(0.5.dp, if (on) YY.tint.edge else YY.c.pillLine, CircleShape)
                            .clickable { filter = key }
                            .padding(horizontal = 10.dp, vertical = 4.dp),
                    )
                }
                Spacer(Modifier.weight(1f))
                if (shown.isNotEmpty()) {
                    Text(
                        t("选择"),
                        style = YY.font(11.5f, FontWeight.Medium),
                        color = YY.tint.accent,
                        modifier = Modifier.clip(CircleShape).clickable { selecting = true }.padding(horizontal = 8.dp, vertical = 4.dp),
                    )
                }
            }
        }

        if (shown.isEmpty()) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                Empty(
                    if (filter == "plain") t("没有仅划线的标注") else t("还没有想法"),
                    if (filter == "plain") t("当前这本书里的划线都带有想法") else t("划线后点“写想法”，想到的就记在这里"),
                )
            }
        } else {
            LazyColumn(
                Modifier.weight(1f).padding(horizontal = YY.s(14)).fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(YY.s(8)),
            ) {
                itemsIndexed(shown, key = { _, m -> m.id }) { _, m ->
                    val isSelected = selecting && m.id in selected
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .background(YY.c.card, RoundedCornerShape(YY.s(12)))
                            .border(
                                if (isSelected) 1.dp else 0.5.dp,
                                if (isSelected) YY.tint.accent else YY.c.line,
                                RoundedCornerShape(YY.s(12)),
                            )
                            .clip(RoundedCornerShape(YY.s(12)))
                            .clickable {
                                if (selecting) toggleId(m.id)
                                else { model.jump(m.section.toInt(), m.start.sentence.toInt()); dismiss() }
                            }
                            .padding(YY.s(12)),
                        horizontalArrangement = Arrangement.spacedBy(YY.s(10)),
                    ) {
                        if (selecting) {
                            Icon(
                                if (isSelected) Icons.checkCircleFill else Icons.circle,
                                if (isSelected) t("已选") else t("未选"),
                                tint = if (isSelected) YY.tint.accent else YY.c.t3,
                                modifier = Modifier.padding(top = 2.dp).size(20.dp),
                            )
                        }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(5))) {
                            Text(m.text, style = YY.font(12.5f, family = YY.serif), color = YY.c.t1)
                            m.note?.takeIf { it.isNotBlank() }?.let { note ->
                                val normalizedNote = app.yuyue.notes.NoteMarkdown.normalizeNewlines(note)
                                val longNote = normalizedNote.length > 120 || normalizedNote.count { it == '\n' } >= 3
                                val expanded = m.id in expandedIds
                                Row(
                                    horizontalArrangement = Arrangement.spacedBy(YY.s(8)),
                                    modifier = Modifier.height(IntrinsicSize.Min)
                                        .then(if (!selecting) Modifier.clickable { edit(m, false) }.padding(vertical = 2.dp) else Modifier),
                                ) {
                                    Box(Modifier.width(1.5.dp).fillMaxHeight().background(YY.tint.accent))
                                    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.weight(1f)) {
                                        if (selecting) {
                                            app.yuyue.notes.NoteRichText(
                                                text = normalizedNote,
                                                fontSize = 12f,
                                                color = YY.c.t1.copy(alpha = 0.92f),
                                                clamped = longNote && !expanded,
                                            )
                                        } else {
                                            SelectionContainer {
                                                app.yuyue.notes.NoteRichText(
                                                    text = normalizedNote,
                                                    fontSize = 12f,
                                                    color = YY.c.t1.copy(alpha = 0.92f),
                                                    clamped = longNote && !expanded,
                                                )
                                            }
                                        }
                                        if (longNote && !selecting) {
                                            Text(
                                                if (expanded) t("收起") else t("展开全文"),
                                                style = YY.font(10.5f),
                                                color = YY.tint.accent.copy(alpha = 0.8f),
                                                modifier = Modifier.clickable {
                                                    expandedIds = if (expanded) expandedIds - m.id else expandedIds + m.id
                                                },
                                            )
                                        }
                                    }
                                }
                            }
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                                Text(
                                    model.place(m.section.toInt(), m.start.sentence.toInt()),
                                    style = YY.font(10f, tnum = true),
                                    color = YY.c.t3,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f),
                                )
                                if (!selecting) {
                                    Text(
                                        if (m.note == null) t("写想法") else t("改想法"),
                                        style = YY.font(10f),
                                        color = YY.tint.accent,
                                        modifier = Modifier.clickable { edit(m, false) }.padding(horizontal = 4.dp, vertical = 2.dp),
                                    )
                                    Text(
                                        t("删除"),
                                        style = YY.font(10f),
                                        color = YY.c.danger,
                                        modifier = Modifier.clickable { model.deleteMark(m) }.padding(horizontal = 4.dp, vertical = 2.dp),
                                    )
                                    NoteActions(model, m, edit, share, dismiss, onStartSelect = { toggleId(m.id) })
                                }
                            }
                        }
                    }
                }
            }
        }

        if (selecting) {
            Column(Modifier.fillMaxWidth().background(YY.c.card)) {
                HorizontalDivider(color = YY.c.line)
                Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(
                        Modifier.weight(1f).height(50.dp).clickable(enabled = shown.isNotEmpty()) {
                            selected = if (allSelected) emptySet() else shown.map { it.id }.toSet()
                        },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                    ) {
                        Icon(if (allSelected) Icons.checkCircleFill else Icons.checkCircle, null, tint = YY.tint.accent, modifier = Modifier.size(18.dp))
                        Text(if (allSelected) t("取消全选") else t("全选"), fontSize = 10.5.sp, color = YY.tint.accent)
                    }
                    Box(Modifier.weight(1f)) {
                        val color = if (picked.isNotEmpty()) YY.c.t1 else YY.c.t3
                        Column(
                            Modifier.fillMaxWidth().height(50.dp).clickable(enabled = picked.isNotEmpty()) { styleMenu = true },
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                        ) {
                            Icon(Icons.palette, null, tint = color, modifier = Modifier.size(18.dp))
                            Text(t("改样式"), fontSize = 10.5.sp, color = color)
                        }
                        DropdownMenu(styleMenu, { styleMenu = false }, containerColor = YY.c.card) {
                            Text(
                                t("批量更改划线样式"),
                                style = YY.font(11.5f, FontWeight.SemiBold),
                                color = YY.c.t2,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                            )
                            for ((style, label) in noteStyles) {
                                DropdownMenuItem(
                                    text = { Text(t(label), color = YY.c.t1) },
                                    leadingIcon = {
                                        if (style == MarkStyle.YELLOW || style == MarkStyle.BLUE || style == MarkStyle.PINK) {
                                            Box(Modifier.size(13.dp).background(with(app.yuyue.notes.markStyles) {
                                                when (style) {
                                                    MarkStyle.YELLOW -> if (YY.dark) androidx.compose.ui.graphics.Color(0xFFDEC06B) else androidx.compose.ui.graphics.Color(0xFFF5D678)
                                                    MarkStyle.BLUE -> if (YY.dark) androidx.compose.ui.graphics.Color(0xFF85B8D4) else androidx.compose.ui.graphics.Color(0xFFA6D4EE)
                                                    else -> if (YY.dark) androidx.compose.ui.graphics.Color(0xFFD9948A) else androidx.compose.ui.graphics.Color(0xFFEEACA2)
                                                }
                                            }, CircleShape).border(0.5.dp, YY.c.line, CircleShape))
                                        } else {
                                            app.yuyue.notes.MarkLineGlyph(style = style, selected = false, width = 18.dp, height = 14.dp)
                                        }
                                    },
                                    onClick = {
                                        styleMenu = false
                                        model.setMarksStyle(picked, style)
                                        stopSelecting()
                                    },
                                )
                            }
                        }
                    }
                    Column(
                        Modifier.weight(1f).height(50.dp).clickable(enabled = picked.isNotEmpty()) {
                            val text = picked.joinToString("\n\n") { m ->
                                m.note?.takeIf { it.isNotBlank() }?.let { "${m.text}\n\n$it" } ?: m.text
                            }
                            model.copyText(text)
                            stopSelecting()
                        },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                    ) {
                        val color = if (picked.isNotEmpty()) YY.c.t1 else YY.c.t3
                        Icon(Icons.copy, null, tint = color, modifier = Modifier.size(18.dp))
                        Text(t("复制"), fontSize = 10.5.sp, color = color)
                    }
                    Column(
                        Modifier.weight(1f).height(50.dp).clickable(enabled = picked.isNotEmpty()) { confirmDelete = true },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                    ) {
                        val color = if (picked.isNotEmpty()) YY.c.danger else YY.c.t3
                        Icon(Icons.delete, null, tint = color, modifier = Modifier.size(18.dp))
                        Text(if (picked.isEmpty()) t("删除") else t("删除 (%lld)", picked.size), fontSize = 10.5.sp, color = color)
                    }
                }
            }
        }
    }

    if (confirmDelete && picked.isNotEmpty()) {
        app.yuyue.notes.BatchDeleteMarksDialog(
            count = picked.size,
            thoughtCount = picked.count { !it.note.isNullOrBlank() },
            onDismiss = { confirmDelete = false },
            onConfirm = {
                confirmDelete = false
                model.deleteMarks(picked)
                stopSelecting()
            },
        )
    }
}

@Composable
private fun NoteActions(
    model: ReaderModel,
    mark: Mark,
    edit: (Mark, Boolean) -> Unit,
    share: (Mark) -> Unit,
    dismiss: () -> Unit,
    onStartSelect: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }) {
            Icon(Icons.more, t("更多"), tint = YY.c.t2, modifier = Modifier.size(18.dp))
        }
        DropdownMenu(expanded, { expanded = false }, containerColor = YY.c.card) {
            DropdownMenuItem(
                text = { Text(t("多选…")) },
                onClick = { expanded = false; onStartSelect() },
            )
            DropdownMenuItem(
                text = { Text(t("专注写作室…")) },
                onClick = { expanded = false; edit(mark, true) },
            )
            DropdownMenuItem(
                text = { Text(t("在正文调整划线范围")) },
                onClick = { expanded = false; dismiss(); model.adjustRange(mark) },
            )
            DropdownMenuItem(
                text = { Text(t("分享书摘…")) },
                onClick = { expanded = false; share(mark) },
            )
            HorizontalDivider(color = YY.c.line)
            DropdownMenuItem(
                text = { Text(t("复制原文")) },
                onClick = { expanded = false; model.copyText(mark.text) },
            )
            mark.note?.takeIf { it.isNotBlank() }?.let { note ->
                DropdownMenuItem(
                    text = { Text(t("复制想法")) },
                    onClick = { expanded = false; model.copyText(note) },
                )
                DropdownMenuItem(
                    text = { Text(t("原文 + 想法")) },
                    onClick = { expanded = false; model.copyQuoteAndNote(mark) },
                )
            }
            HorizontalDivider(color = YY.c.line)
            Text(t("换个样子"), style = YY.font(11f), color = YY.c.t3, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp))
            for ((style, label) in noteStyles) {
                DropdownMenuItem(
                    text = { Text(t(label)) },
                    trailingIcon = {
                        if (style == mark.style) Icon(Icons.check, null, tint = YY.tint.accent)
                    },
                    onClick = {
                        expanded = false
                        if (style != mark.style) model.setStyle(style, mark)
                    },
                )
            }
            if (!mark.note.isNullOrBlank()) {
                HorizontalDivider(color = YY.c.line)
                DropdownMenuItem(
                    text = { Text(t("仅清空想法（留划线）")) },
                    onClick = { expanded = false; model.setNote(null, mark) },
                )
            }
        }
    }
}

@Composable
private fun noteRichAnnotated(rawText: String): AnnotatedString =
    app.yuyue.notes.noteRichAnnotated(rawText, fontSize = 12f)

private val noteStyles = listOf(
    MarkStyle.YELLOW to "黄色",
    MarkStyle.BLUE to "蓝色",
    MarkStyle.PINK to "粉色",
    MarkStyle.WAVE to "波浪线",
    MarkStyle.UNDERLINE to "下划线",
    MarkStyle.DOTTED to "点线",
)

@Composable
private fun Empty(title: String, detail: String, action: Pair<String, () -> Unit>? = null) {
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(YY.s(5), Alignment.CenterVertically)) {
        Text(title, style = YY.font(12.5f, FontWeight.SemiBold), color = YY.c.t2)
        Text(detail, style = YY.font(10.5f), color = YY.c.t3)
        if (action != null) YYButton(action.first, ButtonKind.Main, modifier = Modifier.padding(top = YY.s(10)), onClick = action.second)
        Spacer(Modifier.height(80.dp))
    }
}
