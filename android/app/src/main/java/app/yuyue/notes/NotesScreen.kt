package app.yuyue.notes

import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.animation.animateContentSize
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.ui.graphics.Color
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYButton
import app.yuyue.library.percent
import uniffi.yuyue_core.MarkStyle
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.Icons
import app.yuyue.design.YY
import app.yuyue.design.YYSegments
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.library.author
import app.yuyue.reader.ReaderModel
import app.yuyue.reader.ThoughtDialog
import app.yuyue.shelf.BookCover
import app.yuyue.shelf.Item
import app.yuyue.t
import uniffi.yuyue_core.BookDetail
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkIndexFilter
import uniffi.yuyue_core.MarkIndexSort
import uniffi.yuyue_core.MarkNoteFilter
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.YuyueCore
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.TextStyle
import java.util.Locale

/** One book's highlights, as 笔记 lists them. */
data class NotedBook(
    val book: BookSummary,
    val detail: BookDetail?,
    val marks: List<Mark>,
    val chaptersByMark: Map<String, String> = emptyMap(),
) {
    val id: String get() = book.id
    val latest: Long get() = marks.maxOfOrNull { it.at } ?: 0

    fun quote(m: Mark) = QuoteShare(m.text, m.note, book.title, book.author, chapter(m), book.coverPath)

    fun chapter(m: Mark): String? =
        (chaptersByMark[m.id]?.takeIf { it.isNotBlank() }
            ?: detail?.let { ReaderModel.chapterTitle(it, m.section.toInt()) })
            ?.takeIf { it != book.title }

    /** The marks in reading order, under their chapters. */
    fun chapters(marks: List<Mark> = this.marks): List<Pair<String, List<Mark>>> {
        val out = mutableListOf<Pair<String, MutableList<Mark>>>()
        for (m in marks.sortedWith(compareBy({ it.section }, { it.start.sentence }, { it.start.offset }))) {
            val title = chapter(m) ?: book.title
            if (out.lastOrNull()?.first == title) out.last().second += m else out += title to mutableListOf(m)
        }
        return out
    }

    companion object {
        fun load(library: Library, only: Set<String>? = null): List<NotedBook> =
            loadIndexed(library.core, library.books, only)

        /**
         * Loads noted books from Core's persistent SQLite `mark_index` (`markIndexBooks` + `queryMarkIndex`),
         * avoiding N+1 per-book `marks(bookId)` and `book(bookId)` calls.
         */
        internal fun loadIndexed(
            core: YuyueCore,
            books: List<BookSummary>,
            only: Set<String>? = null,
        ): List<NotedBook> {
            val available = books
                .filter { it.available && (only == null || it.id in only) }
                .associateBy { it.id }
            if (available.isEmpty()) return emptyList()

            // Single-book fast path (e.g. reader export / per-book view).
            if (only != null && only.size == 1) {
                val bookId = only.first()
                val book = available[bookId] ?: return emptyList()
                val page = runCatching {
                    core.queryMarkIndex(MarkIndexFilter(bookId = bookId, sort = MarkIndexSort.READING_ORDER))
                }.getOrNull()
                if (page != null) {
                    if (page.items.isEmpty()) return emptyList()
                    val chapters = HashMap<String, String>(page.items.size)
                    val marks = ArrayList<Mark>(page.items.size)
                    for (item in page.items) {
                        marks += item.mark
                        item.chapterTitle?.takeIf { it.isNotBlank() }?.let { chapters[item.mark.id] = it }
                    }
                    return listOf(NotedBook(book, null, marks, chapters))
                }
                return fallbackLoad(core, available)
            }

            // Full-library path: one aggregate book summary query + one indexed query.
            val summaries = runCatching {
                core.markIndexBooks(null, null, MarkNoteFilter.ALL)
            }.getOrNull()
            val page = runCatching {
                core.queryMarkIndex(MarkIndexFilter(sort = MarkIndexSort.RECENT))
            }.getOrNull()
            if (summaries == null || page == null) return fallbackLoad(core, available)

            val marksByBook = HashMap<String, MutableList<Mark>>()
            val chaptersByBook = HashMap<String, MutableMap<String, String>>()
            for (item in page.items) {
                if (item.bookId !in available) continue
                marksByBook.getOrPut(item.bookId) { mutableListOf() }.add(item.mark)
                item.chapterTitle?.takeIf { it.isNotBlank() }?.let {
                    chaptersByBook.getOrPut(item.bookId) { HashMap() }[item.mark.id] = it
                }
            }

            return summaries.mapNotNull { summary ->
                val book = available[summary.bookId] ?: return@mapNotNull null
                val marks = marksByBook[summary.bookId]
                if (marks.isNullOrEmpty()) return@mapNotNull null
                NotedBook(book, null, marks, chaptersByBook[summary.bookId].orEmpty())
            }
        }

        private fun fallbackLoad(
            core: YuyueCore,
            available: Map<String, BookSummary>,
        ): List<NotedBook> =
            available.values.mapNotNull { b ->
                val marks = runCatching { core.marks(b.id) }.getOrDefault(emptyList())
                if (marks.isEmpty()) null else NotedBook(b, runCatching { core.book(b.id) }.getOrNull(), marks)
            }.sortedByDescending { it.latest }

        /**
         * Global highlight & thought search via `queryMarkIndex` (multi-token match across book title,
         * authors, chapter title, quote text, and thought text).
         */
        internal fun searchIndexed(
            core: YuyueCore,
            booksById: Map<String, BookSummary>,
            query: String,
            limit: Int = 60,
        ): Pair<List<Triple<BookSummary, Mark, String?>>, Int> {
            val trimmed = query.trim()
            if (trimmed.isEmpty() || booksById.isEmpty()) return emptyList<Triple<BookSummary, Mark, String?>>() to 0
            val page = runCatching {
                core.queryMarkIndex(MarkIndexFilter(query = trimmed, sort = MarkIndexSort.RECENT, limit = 0u, offset = 0u))
            }.getOrNull() ?: return emptyList<Triple<BookSummary, Mark, String?>>() to 0

            val hits = ArrayList<Triple<BookSummary, Mark, String?>>(minOf(limit, page.items.size))
            var total = 0
            for (item in page.items) {
                val book = booksById[item.bookId] ?: continue
                total++
                if (limit <= 0 || hits.size < limit) {
                    hits += Triple(book, item.mark, item.chapterTitle)
                }
            }
            return hits to total
        }

        /** Markdown of the books' notes, chapter by chapter. */
        fun markdown(books: List<NotedBook>, title: String): String = buildString {
            append("# $title\n")
            val one = books.size == 1
            for (n in books) {
                if (!one) append("\n## 《${n.book.title}》\n")
                for ((chapter, marks) in n.chapters()) {
                    append("\n${if (one) "##" else "###"} $chapter\n")
                    for (m in marks) {
                        append("\n> ${m.text}\n")
                        m.note?.let { append("\n$it\n") }
                    }
                }
            }
        }
    }
}


private fun dayName(d: LocalDate): String = when (d) {
    LocalDate.now() -> t("今天")
    LocalDate.now().minusDays(1) -> t("昨天")
    else -> d.dayOfWeek.getDisplayName(TextStyle.FULL, Locale.getDefault())
}

internal fun dayNameOf(d: LocalDate) = dayName(d)

private fun time(ms: Long): String = Instant.ofEpochMilli(ms).atZone(ZoneId.systemDefault()).let { "%d:%02d".format(it.hour, it.minute) }

/** Which highlights show in a book's notes: all, or one style. */
private typealias Only = MarkStyle?

/** 笔记's mark: the tab's own line drawing. */
private val NotesIcon get() = app.yuyue.design.TabIcons.notes

private fun Mark.hasThought(): Boolean = !note.isNullOrBlank()

internal fun MarkStyle.displayLabel(): String = when (this) {
    MarkStyle.YELLOW -> t("黄色")
    MarkStyle.BLUE -> t("蓝色")
    MarkStyle.PINK -> t("粉色")
    MarkStyle.WAVE -> t("波浪线")
    MarkStyle.UNDERLINE -> t("下划线")
    MarkStyle.DOTTED -> t("点线")
}

@Composable
internal fun BatchDeleteMarksDialog(
    count: Int,
    thoughtCount: Int,
    onDismiss: () -> Unit,
    onConfirm: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = YY.c.card,
        title = { Text(if (count == 1) t("删除这条标注？") else t("删除选中的 %lld 条标注？", count), color = YY.c.t1) },
        text = {
            val body = if (thoughtCount > 0) {
                t("其中包含 %lld 条想法，删除后短时间内可撤销。", thoughtCount)
            } else {
                t("删除后短时间内可撤销。")
            }
            Text(body, color = YY.c.t2)
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(t("取消"), color = YY.c.t2)
            }
        },
        confirmButton = {
            TextButton(onClick = onConfirm) {
                Text(t("删除 (%lld)", count), color = YY.c.danger, fontWeight = FontWeight.SemiBold)
            }
        },
    )
}

/**
 * 笔记 on the phone, as on iPhone: every
 * book's highlights and thoughts by day, with 今天回顾 on top, or book by book; and the 生词本.
 * A tap goes back to the page; a long press offers the rest; 选择 takes several at once.
 */
@Composable
fun NotesScreen(
    library: Library,
    pop: Int = 0,
    titleContent: (@Composable () -> Unit)? = null,
    isForeground: Boolean = true,
) {
    var kind by rememberPref("phone.notes.kind", "all")
    var byBook by rememberPref("notes.byBook", false)
    var opened by remember { mutableStateOf<String?>(null) }
    var notes by remember { mutableStateOf<List<NotedBook>>(emptyList()) }
    var deck by remember { mutableStateOf<Review?>(null) }
    androidx.compose.runtime.LaunchedEffect(library.books, library.notesVersion) {
        val (loadedNotes, loadedDeck) = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            NotedBook.load(library) to Review(library.core)
        }
        notes = loadedNotes
        deck = loadedDeck
    }
    val shown = remember(notes, kind) {
        notes.mapNotNull { n ->
            val marks = when (kind) {
                "thoughts" -> n.marks.filter { it.hasThought() }
                "plain" -> n.marks.filter { !it.hasThought() }
                else -> n.marks
            }
            if (marks.isEmpty()) null else n.copy(marks = marks)
        }
    }
    var writing by remember { mutableStateOf<Pair<NotedBook, Mark>?>(null) }
    var sharing by remember { mutableStateOf<QuoteShare?>(null) }
    var reviewing by remember { mutableStateOf<Review?>(null) }
    var selecting by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    val context = LocalContext.current

    fun stopSelecting() { selecting = false; selected = emptySet() }
    fun toggleGroup(keys: List<String>) {
        if (keys.isEmpty()) return
        selecting = true
        selected = if (keys.all { it in selected }) selected - keys.toSet() else selected + keys
    }
    androidx.compose.runtime.LaunchedEffect(pop) { if (pop > 0) { opened = null; stopSelecting() } }
    androidx.activity.compose.BackHandler(enabled = isForeground && selecting && opened == null) { stopSelecting() }

    fun act(action: String, n: NotedBook, m: Mark) {
        when (action) {
            "open" -> library.open(n.id, Position(m.section, m.start.sentence))
            "write" -> writing = n to m
            "copy" -> (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("", m.text + (m.note?.let { "\n\n$it" } ?: "")))
            "share" -> sharing = n.quote(m)
            "delete" -> library.deleteMarks(listOf(n.id to m))
        }
    }

    fun review(r: Review) { reviewing = r }

    Box(Modifier.fillMaxSize().background(YY.c.bg)) {
        val open = opened?.let { id -> notes.firstOrNull { it.id == id } }
        val reduceNotes = app.yuyue.design.YYMotion.isReduceMotion()
        app.yuyue.design.PredictiveBackSurface(
            enabled = isForeground && open != null,
            reduce = reduceNotes,
            onBack = { opened = null },
        ) {
            androidx.compose.animation.AnimatedContent(
                targetState = open != null,
                transitionSpec = { app.yuyue.design.YYMotion.push(targetState, reduceNotes) },
                label = "notesDetail",
            ) { isBookOpen ->
                if (isBookOpen && open != null) {
                    BookNotes(library, open, kind, isForeground = isForeground, back = { opened = null }, review = { review(Review(library.core, open.book)) }) { a, m -> act(a, open, m) }
                } else Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars)) {
            // The title is the page's own, as on the shelf: the mark and 笔记 in 宋体, 导出 and 选择 beside it.
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                if (titleContent != null && !selecting) {
                    Box(Modifier.weight(1f)) { titleContent() }
                } else {
                    app.yuyue.shelf.PageTitle(NotesIcon, t("笔记"), Modifier.weight(1f))
                }
                when {
                    // Picking: 完成 where the buttons were.
                    selecting -> Box(
                        Modifier.height(44.dp).shadow(8.dp, CircleShape, ambientColor = Color.Black.copy(alpha = 0.08f), spotColor = Color.Black.copy(alpha = 0.1f))
                            .clip(CircleShape).background(YY.c.card).border(0.5.dp, YY.c.line, CircleShape).clickable { stopSelecting() }.padding(horizontal = 18.dp),
                        contentAlignment = Alignment.Center,
                    ) { Text(t("完成"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1) }
                    kind != "words" && shown.isNotEmpty() -> app.yuyue.shelf.TopButtons {
                        Box {
                            var menu by remember { mutableStateOf(false) }
                            app.yuyue.shelf.TopButton(Icons.upload, t("导出")) { menu = true }
                            NoteExportMenu(
                                library, menu, { menu = false },
                                { NotedBook.markdown(shown, if (kind == "thoughts") t("语阅 · 想法") else t("语阅笔记")) }, t("语阅笔记.md"), { shown },
                            )
                        }
                        if (!byBook) app.yuyue.shelf.TopButton(Icons.checkCircle, t("选择")) { selecting = true }
                    }
                }
            }
            androidx.compose.animation.AnimatedVisibility(
                !selecting,
                enter = androidx.compose.animation.fadeIn(app.yuyue.design.YYMotion.standard()) + androidx.compose.animation.expandVertically(app.yuyue.design.YYMotion.layout()),
                exit = androidx.compose.animation.fadeOut(app.yuyue.design.YYMotion.exit()) + androidx.compose.animation.shrinkVertically(app.yuyue.design.YYMotion.layout()),
            ) { Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                YYSegments(
                    listOf("all" to t("全部"), "plain" to t("仅划线"), "thoughts" to t("想法"), "words" to t("生词")),
                    kind,
                    { kind = it; stopSelecting() },
                    modifier = Modifier.weight(1f),
                )
                // How they're ordered is a quieter choice than what's shown: the shelf's 最近读过 ⇅ menu.
                // 生词 too: by the day they were looked up, or by book.
                Box {
                    var sorting by remember { mutableStateOf(false) }
                    Row(Modifier.clickable { sorting = true }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(if (byBook) t("按书") else t("按时间"), fontSize = 13.sp, color = YY.c.t2)
                        Icon(Icons.sort, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
                    }
                    DropdownMenu(sorting, { sorting = false }, containerColor = YY.c.card) {
                        for ((value, title) in listOf(false to t("按时间"), true to t("按书"))) {
                            DropdownMenuItem(
                                text = { Text(title, color = YY.c.t1) },
                                trailingIcon = { if (value == byBook) Icon(Icons.check, null, tint = YY.c.t1) },
                                onClick = { byBook = value; stopSelecting(); sorting = false },
                            )
                        }
                    }
                }
            } }
            Box(Modifier.weight(1f)) {
                when {
                    kind == "words" -> WordsList(library, byBook)
                    shown.isEmpty() -> when (kind) {
                        "thoughts" -> EmptyNotes(Icons.pencilLine, t("还没有想法"), t("划线后点“写想法”，想到的就记在这里"))
                        "plain" -> EmptyNotes(Icons.quote, t("没有仅划线的标注"), t("当前所有划线都带有想法，或尚未划线"))
                        else -> EmptyNotes(Icons.quote, t("还没有笔记"), t("读书时选中文字点“划线”；所有书的划线和想法都会在这里"))
                    }
                    byBook -> BookList(shown) { opened = it }
                    else -> {
                        val currentDeck = deck
                        Timeline(
                            shown,
                            currentDeck?.takeIf { kind == "all" && !selecting && (it.items.isNotEmpty() || it.doneToday > 0) },
                            library,
                            { currentDeck?.let(::review) },
                            if (selecting) selected else null,
                            { id -> selected = if (id in selected) selected - id else selected + id },
                            ::toggleGroup,
                            { id -> selecting = true; selected = setOf(id) },
                            ::act,
                        )
                    }
                }
            }
            val reduceBar = app.yuyue.design.YYMotion.isReduceMotion()
            androidx.compose.animation.AnimatedVisibility(selecting, enter = app.yuyue.design.YYMotion.barIn(false, reduceBar), exit = app.yuyue.design.YYMotion.barOut(false, reduceBar)) {
                val allKeys = shown.flatMap { n -> n.marks.map { key(n, it) } }
                SelectionBar(shown, selected, library, onSelectAllToggle = { toggleGroup(allKeys) }) { stopSelecting() }
            }
        }
            }
        }
    }
    writing?.let { (n, m) ->
        ThoughtDialog(
            initial = m.note ?: "",
            quote = m.text,
            currentStyle = m.style,
        ) { text ->
            if (text != null) library.setNote(text.trim().ifEmpty { null }, n.id, m)
            writing = null
        }
    }
    sharing?.let { QuoteShareSheet(it) { sharing = null } }
    reviewing?.let { r ->
        ReviewSheet(r, library, open = { item -> reviewing = null; library.open(item.book, Position(item.mark.section, item.mark.start.sentence)) }, only = { b -> reviewing = Review(library.core, b) }) {
            reviewing = null
            library.notesChanged()
        }
    }
}

private fun key(n: NotedBook, m: Mark) = n.id + "/" + m.id

@Composable
private fun Timeline(
    shown: List<NotedBook>, deck: Review?, library: Library, startReview: () -> Unit,
    selected: Set<String>?, toggle: (String) -> Unit, onToggleGroup: (List<String>) -> Unit,
    onStartSelect: (String) -> Unit, act: (String, NotedBook, Mark) -> Unit,
) {
    val days = remember(shown) {
        val items = shown.flatMap { n -> n.marks.map { n to it } }.sortedByDescending { it.second.at }
        items.groupBy { Notes.date(it.second.at) }.toList()
    }
    LazyColumn(contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = app.yuyue.LocalTabBarHeight.current + 16.dp)) {
        if (deck != null) item(key = "deck") { Box(Modifier.padding(top = 8.dp)) { DeckCard(deck, library, startReview) } }
        for ((d, list) in days) {
            val groupKeys = list.map { (n, m) -> key(n, m) }
            val allInGroup = selected != null && groupKeys.isNotEmpty() && groupKeys.all { it in selected }
            item(key = "h$d") {
                Row(
                    Modifier.animateItem(placementSpec = app.yuyue.design.YYMotion.place()).fillMaxWidth().padding(top = 18.dp, bottom = 8.dp, start = 4.dp, end = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(dayName(d), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
                    Text(Notes.monthDay(d), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum)
                    Spacer(Modifier.weight(1f))
                    if (selected != null) {
                        Text(
                            if (allInGroup) t("取消本组") else t("选本组"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = YY.tint.accent,
                            modifier = Modifier.clip(CircleShape).clickable { onToggleGroup(groupKeys) }.padding(horizontal = 8.dp, vertical = 2.dp),
                        )
                    } else {
                        Text(t("%lld 条", list.size), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum)
                    }
                }
            }
            item(key = "c$d") {
                // A note taken out closes up and the card shrinks around the rest.
                Column(Modifier.animateItem(placementSpec = app.yuyue.design.YYMotion.place()).animateContentSize(app.yuyue.design.YYMotion.layout()).fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp)).border(0.5.dp, YY.c.line, RoundedCornerShape(14.dp))) {
                    list.forEachIndexed { i, (n, m) ->
                        val k = key(n, m)
                        if (i > 0) Box(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(0.5.dp).background(YY.c.line))
                        NoteRow(
                            m,
                            selected?.contains(k),
                            { if (selected != null) toggle(k) else act(it, n, m) },
                            onStartSelect = { onStartSelect(k) },
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                                BookCover(n.book, Modifier.width(13.dp))
                                Row(
                                    Modifier.weight(1f),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                                ) {
                                    Text(
                                        n.book.title,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = YY.c.t2,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f, fill = false),
                                    )
                                    n.chapter(m)?.let {
                                        Text(
                                            "· $it",
                                            fontSize = 12.sp,
                                            color = YY.c.t3,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.widthIn(max = 128.dp),
                                        )
                                    }
                                }
                                NoteStamp(m, time(m.at))
                            }
                        }
                    }
                }
            }
        }
    }
}

/** 选了 3 条 · 全选 · 改样式 · 分享 · 导出 · 删除, where the tabs were. */
@Composable
private fun SelectionBar(
    shown: List<NotedBook>,
    selected: Set<String>,
    library: Library,
    onSelectAllToggle: () -> Unit,
    done: () -> Unit,
) {
    val context = LocalContext.current
    val allCount = shown.sumOf { it.marks.size }
    val picked = shown.flatMap { n -> n.marks.filter { key(n, it) in selected }.map { n to it } }
    val allSelected = allCount > 0 && picked.size == allCount
    var styleMenu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxWidth().background(YY.c.card).padding(bottom = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(YY.c.line))
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                if (picked.isEmpty()) t("点选要处理的标注") else t("已选 %lld 条", picked.size),
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = YY.c.t2,
                style = YY.tnum,
                modifier = Modifier.weight(1f),
            )
            if (allCount > 0) {
                Text(
                    if (allSelected) t("取消全选") else t("全选 (%lld)", allCount),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    style = YY.tnum,
                    modifier = Modifier.clip(CircleShape).clickable(onClick = onSelectAllToggle).padding(horizontal = 8.dp, vertical = 2.dp),
                )
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
            Box(Modifier.weight(1f)) {
                Column(
                    Modifier.fillMaxWidth().height(54.dp).clickable(enabled = picked.isNotEmpty()) { styleMenu = true },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
                ) {
                    val color = if (picked.isNotEmpty()) YY.c.t1 else YY.c.t3
                    Icon(Icons.dropHalffull, null, tint = color, modifier = Modifier.size(20.dp))
                    Text(t("改样式"), fontSize = 11.sp, color = color)
                }
                DropdownMenu(styleMenu, { styleMenu = false }, containerColor = YY.c.card) {
                    Text(
                        t("批量更改划线样式"),
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = YY.c.t2,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                    )
                    for (style in markStyles) {
                        DropdownMenuItem(
                            text = { Text(style.displayLabel(), color = YY.c.t1) },
                            leadingIcon = {
                                if (style.fills) {
                                    Box(Modifier.size(13.dp).background(style.swatchFill, CircleShape).border(0.5.dp, YY.c.line, CircleShape))
                                } else {
                                    MarkLineGlyph(style = style, selected = false, width = 18.dp, height = 14.dp)
                                }
                            },
                            onClick = {
                                styleMenu = false
                                library.setMarksStyle(picked.map { (n, m) -> n.id to m }, style)
                                done()
                            },
                        )
                    }
                }
            }
            BarButton(t("分享"), Icons.share, picked.isNotEmpty()) {
                val text = picked.joinToString("\n\n") { (n, m) -> Notes.plain(m, n.book.title) }
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
            }
            BarButton(t("导出"), Icons.docText, picked.isNotEmpty()) {
                val books = picked.groupBy({ it.first.id }) { it.second }.map { (id, ms) -> shown.first { it.id == id }.copy(marks = ms) }
                NoteExport.shareMarkdown(context, NotedBook.markdown(books, t("语阅笔记")), t("语阅笔记.md"))
            }
            BarButton(t("删除"), Icons.delete, picked.isNotEmpty(), danger = true) {
                confirmDelete = true
            }
        }
    }

    if (confirmDelete && picked.isNotEmpty()) {
        BatchDeleteMarksDialog(
            count = picked.size,
            thoughtCount = picked.count { (_, m) -> m.hasThought() },
            onDismiss = { confirmDelete = false },
            onConfirm = {
                confirmDelete = false
                library.deleteMarks(picked.map { (n, m) -> n.id to m })
                done()
            },
        )
    }
}

@Composable
private fun RowScope.BarButton(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, enabled: Boolean, danger: Boolean = false, onClick: () -> Unit) {
    val color = when { !enabled -> YY.c.t3; danger -> YY.c.danger; else -> YY.c.t1 }
    Column(Modifier.weight(1f).height(54.dp).clickable(enabled = enabled, onClick = onClick), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
        Icon(icon, null, tint = color, modifier = Modifier.size(20.dp))
        Text(title, fontSize = 11.sp, color = color)
    }
}

/** A highlight as the book set it, its thought under it in the accent, and where it is from.
 *  A tap goes back to the page; a long press offers the rest. While choosing, a tap picks it. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun NoteRow(
    mark: Mark,
    selected: Boolean?,
    act: (String) -> Unit,
    onStartSelect: (() -> Unit)? = null,
    footer: @Composable () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().combinedClickable(onClick = { act("open") }, onLongClick = { if (selected == null) menu = true else act("open") }).padding(horizontal = 16.dp, vertical = 12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (selected != null) {
                Icon(if (selected) Icons.checkCircleFill else Icons.circle, if (selected) t("已选") else t("未选"), tint = if (selected) YY.c.ok else YY.c.t3, modifier = Modifier.padding(top = 3.dp).size(22.dp))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                MarkText(mark, androidx.compose.ui.text.TextStyle(fontFamily = YY.serif, fontSize = 16.sp, lineHeight = 26.sp), YY.c.t1)
                mark.note?.let {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.height(androidx.compose.foundation.layout.IntrinsicSize.Min)
                            .then(if (selected == null) Modifier.clickable { act("write") }.padding(vertical = 2.dp) else Modifier),
                    ) {
                        Box(Modifier.width(1.5.dp).fillMaxHeight().background(YY.tint.accent))
                        NoteRichText(text = it, fontSize = 14.5f, color = YY.c.t1.copy(alpha = 0.92f), modifier = Modifier.weight(1f))
                    }
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.weight(1f)) { footer() }
                    if (selected == null) {
                        Box(
                            Modifier.size(32.dp).clip(CircleShape).clickable(onClickLabel = if (mark.note == null) t("写想法") else t("改想法")) { act("write") },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.edit, if (mark.note == null) t("写想法") else t("改想法"), tint = if (mark.note != null) YY.c.t2 else YY.c.t3, modifier = Modifier.size(15.dp))
                        }
                    }
                }
            }
        }
        DropdownMenu(menu, { menu = false }, containerColor = YY.c.card) {
            Item(t("跳转至原书页面"), Icons.book) { menu = false; act("open") }
            Item(if (mark.note == null) t("写想法") else t("改想法"), Icons.edit) { menu = false; act("write") }
            if (onStartSelect != null) {
                Item(t("多选…"), Icons.checkCircle) { menu = false; onStartSelect() }
            }
            Item(t("复制"), Icons.copy) { menu = false; act("copy") }
            Item(t("分享书摘…"), Icons.share) { menu = false; act("share") }
            HorizontalDivider(color = YY.c.line)
            Item(t("删除划线"), Icons.delete, danger = true) { menu = false; act("delete") }
        }
    }
}

@Composable
private fun BookList(shown: List<NotedBook>, open: (String) -> Unit) {
    LazyColumn(contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = app.yuyue.LocalTabBarHeight.current + 16.dp)) {
        item {
            Row(Modifier.padding(start = 4.dp, end = 4.dp, top = 12.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(t("%lld 本书 · %lld 条", shown.size, shown.sumOf { it.marks.size }), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum, modifier = Modifier.weight(1f))
            }
        }
        items(shown, key = { it.id }) { n ->
            Row(
                Modifier.animateItem(placementSpec = app.yuyue.design.YYMotion.place()).fillMaxWidth().padding(bottom = 8.dp).background(YY.c.card, RoundedCornerShape(14.dp)).clickable { open(n.id) }.padding(12.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                BookCover(n.book, Modifier.width(38.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(n.book.title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                    Text(Notes.counts(n.marks), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum)
                }
                Text(Notes.shortDay(Notes.date(n.latest)), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum)
                Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(14.dp))
            }
        }
    }
}

/** One book's notes in book order, under their chapters. The dots keep one
 *  style; 导出 takes this book; 回顾这本书 goes through its highlights; 选择 picks several at once. */
@Composable
private fun BookNotes(
    library: Library,
    n: NotedBook,
    initialKind: String,
    isForeground: Boolean = true,
    back: () -> Unit,
    review: () -> Unit,
    act: (String, Mark) -> Unit,
) {
    var noteFilter by remember(n.id, initialKind) {
        mutableStateOf(if (initialKind == "thoughts" || initialKind == "plain") initialKind else "all")
    }
    var only by remember(n.id) { mutableStateOf<Only>(null) }
    var selecting by remember(n.id) { mutableStateOf(false) }
    var selected by remember(n.id) { mutableStateOf(setOf<String>()) }
    var more by remember { mutableStateOf(false) }

    fun stopSelecting() { selecting = false; selected = emptySet() }
    fun toggleKey(k: String) {
        selecting = true
        selected = if (k in selected) selected - k else selected + k
    }
    fun toggleGroup(keys: List<String>) {
        if (keys.isEmpty()) return
        selecting = true
        selected = if (keys.all { it in selected }) selected - keys.toSet() else selected + keys
    }

    val allByFilter = remember(n.marks, noteFilter) {
        when (noteFilter) {
            "thoughts" -> n.marks.filter { it.hasThought() }
            "plain" -> n.marks.filter { !it.hasThought() }
            else -> n.marks
        }
    }
    val marks = remember(allByFilter, only) { allByFilter.filter { only == null || it.style == only } }
    val chapters = remember(n, marks) { n.chapters(marks) }
    val shownBook = remember(n, marks) { listOf(n.copy(marks = marks)) }

    androidx.compose.runtime.LaunchedEffect(noteFilter, only) { stopSelecting() }
    androidx.activity.compose.BackHandler(enabled = isForeground) {
        if (selecting) stopSelecting() else back()
    }

    Column(Modifier.fillMaxSize().background(YY.c.bg).windowInsetsPadding(WindowInsets.statusBars)) {
        Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("返回")) { if (selecting) stopSelecting() else back() }, contentAlignment = Alignment.Center) {
                Icon(Icons.back, t("返回"), tint = YY.c.t1, modifier = Modifier.size(24.dp))
            }
            Text(n.book.title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.weight(1f))
            if (selecting) {
                Text(
                    t("完成"),
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.tint.accent,
                    modifier = Modifier.clip(CircleShape).clickable { stopSelecting() }.padding(horizontal = 14.dp, vertical = 8.dp),
                )
            } else {
                if (marks.isNotEmpty()) {
                    Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("选择")) { selecting = true }, contentAlignment = Alignment.Center) {
                        Icon(Icons.checkCircle, t("选择"), tint = YY.c.t1, modifier = Modifier.size(22.dp))
                    }
                }
                Box {
                    Box(Modifier.size(44.dp).clip(CircleShape).clickable(onClickLabel = t("更多")) { more = true }, contentAlignment = Alignment.Center) {
                        Icon(Icons.more, t("更多"), tint = YY.c.t1, modifier = Modifier.size(24.dp))
                    }
                    DropdownMenu(more, { more = false }, containerColor = YY.c.card) {
                        Item(t("打开书"), Icons.book) { more = false; library.open(n.book) }
                        Item(t("回顾这本书"), Icons.clockwise) { more = false; review() }
                    }
                }
            }
        }
        LazyColumn(
            Modifier.weight(1f),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = if (selecting) 16.dp else app.yuyue.LocalTabBarHeight.current + 16.dp),
        ) {
            item {
                Row(Modifier.padding(4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    BookCover(n.book, Modifier.width(52.dp))
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(n.book.title, fontSize = 19.sp, fontWeight = FontWeight.Bold, color = YY.c.t1, maxLines = 2, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                        Text(listOfNotNull(n.book.author, t("读到 %@", n.book.percent)).joinToString(" · "), fontSize = 12.sp, color = YY.c.t2, style = YY.tnum)
                        Text(Notes.counts(n.marks) + t(" · 按书里的顺序"), fontSize = 12.sp, color = YY.c.t2, style = YY.tnum)
                    }
                }
            }
            if (!selecting) {
                item {
                    Row(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                        YYButton(t("回顾这本书"), ButtonKind.Raised, icon = Icons.clockwise, modifier = Modifier.weight(1f), onClick = review)
                        Box(Modifier.weight(1f)) {
                            var exporting by remember { mutableStateOf(false) }
                            YYButton(t("导出"), ButtonKind.Raised, icon = Icons.upload, wide = true) { exporting = true }
                            NoteExportMenu(
                                library, exporting, { exporting = false },
                                { NotedBook.markdown(listOf(n), t("《%@》的笔记", n.book.title)) }, t("%@ 笔记.md", n.book.title), { listOf(n) }, n.book,
                            )
                        }
                    }
                }
            }
            item {
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 4.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Chip(t("全部 %lld", n.marks.size), noteFilter == "all" && only == null, null) { noteFilter = "all"; only = null }
                    val plainCount = n.marks.count { !it.hasThought() }
                    if (plainCount > 0) Chip(t("仅划线 %lld", plainCount), noteFilter == "plain" && only == null, null) { noteFilter = if (noteFilter == "plain") "all" else "plain"; only = null }
                    val thoughtCount = n.marks.count { it.hasThought() }
                    if (thoughtCount > 0) Chip(t("想法 %lld", thoughtCount), noteFilter == "thoughts" && only == null, null) { noteFilter = if (noteFilter == "thoughts") "all" else "thoughts"; only = null }
                    for (style in markStyles) {
                        val count = allByFilter.count { it.style == style }
                        if (count > 0) Chip("$count", only == style, style) { only = if (only == style) null else style }
                    }
                }
            }
            for ((chapter, list) in chapters) {
                val chapterKeys = list.map { key(n, it) }
                val allInChapter = selecting && chapterKeys.isNotEmpty() && chapterKeys.all { it in selected }
                item(key = "h$chapter") {
                    Row(Modifier.padding(top = 16.dp, bottom = 6.dp, start = 4.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(chapter, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        if (selecting) {
                            Text(
                                if (allInChapter) t("取消本组") else t("选本组"),
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                color = YY.tint.accent,
                                modifier = Modifier.clip(CircleShape).clickable { toggleGroup(chapterKeys) }.padding(horizontal = 8.dp, vertical = 2.dp),
                            )
                        } else {
                            Text(t("%lld 条", list.size), fontSize = 12.sp, color = YY.c.t3, style = YY.tnum)
                        }
                    }
                }
                item(key = "c$chapter") {
                    Column(Modifier.animateItem(placementSpec = app.yuyue.design.YYMotion.place()).animateContentSize(app.yuyue.design.YYMotion.layout()).fillMaxWidth().background(YY.c.card, RoundedCornerShape(14.dp))) {
                        list.forEachIndexed { i, m ->
                            val k = key(n, m)
                            if (i > 0) Box(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(0.5.dp).background(YY.c.line))
                            NoteRow(
                                m,
                                if (selecting) k in selected else null,
                                { if (selecting) toggleKey(k) else act(it, m) },
                                onStartSelect = { selecting = true; selected = setOf(k) },
                            ) {
                                Row { Spacer(Modifier.weight(1f)); NoteStamp(m, Notes.monthDay(Notes.date(m.at))) }
                            }
                        }
                    }
                }
            }
        }
        val reduceBar = app.yuyue.design.YYMotion.isReduceMotion()
        androidx.compose.animation.AnimatedVisibility(selecting, enter = app.yuyue.design.YYMotion.barIn(false, reduceBar), exit = app.yuyue.design.YYMotion.barOut(false, reduceBar)) {
            val allKeys = marks.map { key(n, it) }
            SelectionBar(shownBook, selected, library, onSelectAllToggle = { toggleGroup(allKeys) }) { stopSelecting() }
        }
    }
}

@Composable
private fun Chip(text: String, on: Boolean, style: MarkStyle?, onClick: () -> Unit) {
    val borderColor = if (on) YY.c.t1.copy(alpha = 0.14f) else Color.Transparent
    val bg = if (on) YY.c.card else YY.c.inset.copy(alpha = 0.85f)
    Row(
        Modifier.heightIn(min = 30.dp)
            .background(bg, CircleShape)
            .border(0.5.dp, borderColor, CircleShape)
            .clip(CircleShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 13.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        when {
            style == null -> {}
            style.fills -> Box(Modifier.size(9.dp).background(style.dot, CircleShape))
            else -> MarkLineGlyph(style = style, selected = on, width = 15.dp, height = 12.dp)
        }
        Text(text, fontSize = 13.sp, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal, color = if (on) YY.c.t1 else YY.c.t2, style = YY.tnum)
    }
}

/** Nothing to list yet: what goes here and how it gets here. */
@Composable
internal fun EmptyNotes(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, detail: String) {
    Column(Modifier.fillMaxSize().padding(40.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterVertically)) {
        Icon(icon, null, tint = YY.c.t3, modifier = Modifier.size(36.dp))
        Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
        Text(detail, fontSize = 14.sp, color = YY.c.t2, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
    }
}
