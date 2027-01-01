package app.yuyue.shelf

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.add
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import app.yuyue.design.trackBookHeroBounds
import app.yuyue.library.effectiveProgress
import kotlinx.coroutines.launch
import androidx.activity.compose.BackHandler
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.fillMaxHeight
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
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.yuyue.design.ButtonKind
import app.yuyue.design.YYSheetDragHandle
import app.yuyue.design.pressScale
import app.yuyue.design.Icons
import app.yuyue.design.LocalEInkOn
import app.yuyue.design.ProgressLine
import app.yuyue.design.YY
import app.yuyue.design.YYButton
import app.yuyue.design.YYMotion
import app.yuyue.design.rememberPref
import app.yuyue.library.Library
import app.yuyue.library.ShelfFilter
import app.yuyue.library.ShelfSort
import app.yuyue.library.author
import app.yuyue.library.percent
import app.yuyue.library.remaining
import app.yuyue.library.shelfNote
import app.yuyue.library.title
import app.yuyue.t
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.ReadingStatus

/** What 导入 can pick: anything; the core says what it can't read. */
val importTypes = arrayOf("*/*")

/** 书架 on the phone, as on iPhone: the books being read across the top, to read or listen on at
 *  a tap; all the books below, in an order. The title names where the shelf is — 书, 进度, 有声
 *  or one of your 合集 — and a tap on it (or, scrolled, on the chip at the top left) opens the
 *  panel that goes to another. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShelfScreen(
    library: Library,
    chrome: ShelfChrome,
    openWifi: () -> Unit,
    openRemote: () -> Unit,
    openWatched: () -> Unit,
    openFeedback: () -> Unit = {},
    openSync: () -> Unit = {},
    openRecord: (String) -> Unit = {},
    fixedPlace: ShelfPlace? = null,
    isForeground: Boolean = true,
) {
    val bottomTabsRaw by rememberPref(app.yuyue.design.BottomNav.KEY, app.yuyue.design.BottomNav.DEFAULT_RAW)
    val shelfHiddenRaw by rememberPref(app.yuyue.design.BottomNav.SHELF_HIDDEN_KEY, app.yuyue.design.BottomNav.DEFAULT_HIDDEN_SHELF_RAW)
    val navConfig = remember(bottomTabsRaw, shelfHiddenRaw) { app.yuyue.design.BottomNav.config(bottomTabsRaw, shelfHiddenRaw) }
    val foldedPlaces = remember(navConfig) {
        listOf(ShelfPlace.Books) + app.yuyue.design.BottomNav.foldedInShelf(navConfig).mapNotNull {
            when (it) {
                app.yuyue.design.BottomTab.Progress -> ShelfPlace.Progress
                app.yuyue.design.BottomTab.Podcasts -> ShelfPlace.Podcasts
                app.yuyue.design.BottomTab.Audio -> ShelfPlace.Audio
                app.yuyue.design.BottomTab.Notes -> ShelfPlace.Notes
                else -> null
            }
        }
    }
    val place = fixedPlace ?: ShelfPlace.resolveValid(
        chrome.place,
        foldedPlaces,
        library.collections.map { it.id }.toSet(),
    )
    var asking by remember { mutableStateOf<app.yuyue.me.Confirm?>(null) }
    app.yuyue.me.ConfirmHost(asking) { asking = null }
    var sortKey by rememberPref("shelf.sort", "recent")
    val showProgress by rememberPref("shelf.showProgress", true)
    val coverSize by rememberPref("shelf.coverSize", 100f)
    var viewStyleRaw by rememberPref(ShelfStylePrefs.VIEW_KEY, ShelfViewStyle.GRID.key)
    var woodLedge by rememberPref(ShelfStylePrefs.WOOD_KEY, false)
    val viewStyle = ShelfViewStyle.of(viewStyleRaw)
    var importShown by remember { mutableStateOf(false) }
    var panel by remember { mutableStateOf<PanelFrom?>(null) }
    var naming by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf<uniffi.yuyue_core.BookCollection?>(null) }
    var iconFor by remember { mutableStateOf<uniffi.yuyue_core.BookCollection?>(null) }
    var selecting by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var editing by remember { mutableStateOf<BookSummary?>(null) }
    var picking by remember { mutableStateOf<BookSummary?>(null) }
    var batchPicking by remember { mutableStateOf<List<String>?>(null) }
    var progressStatus by rememberSaveable { mutableStateOf(ReadingStatus.READING) }
    val sort = ShelfSort.of(sortKey)
    val collection = (place as? ShelfPlace.Collection)?.id
    val grid = rememberLazyGridState()
    val density = LocalDensity.current
    val scrolled by remember { derivedStateOf { grid.firstVisibleItemIndex > 0 || grid.firstVisibleItemScrollOffset > with(density) { 72.dp.toPx() } } }
    val scope = rememberCoroutineScope()

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> ->
        library.importUris(uris, collection, source = "file_picker")
    }
    var notesMarkCount by remember { mutableStateOf(0) }
    var notesBookCount by remember { mutableStateOf(0) }
    var podcastDeskCount by remember { mutableStateOf(0) }
    var podcastNewsCount by remember { mutableStateOf(0) }
    LaunchedEffect(library.books, library.notesVersion, foldedPlaces) {
        if (ShelfPlace.Notes !in foldedPlaces) return@LaunchedEffect
        val (marks, books) = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val counts = runCatching { library.core.markCounts() }.getOrDefault(emptyMap())
            var m = 0
            var b = 0
            for (book in library.books) {
                if (!book.available) continue
                val n = counts[book.id]?.toInt() ?: 0
                if (n > 0) {
                    m += n
                    b += 1
                }
            }
            m to b
        }
        notesMarkCount = marks
        notesBookCount = books
    }
    LaunchedEffect(library.books, library.hasPodcastHub, foldedPlaces) {
        if (ShelfPlace.Podcasts !in foldedPlaces || library.hasPodcastHub) return@LaunchedEffect
        val (dCount, nCount) = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val desk = runCatching { library.core.podcastIssues(uniffi.yuyue_core.PodcastPlacement.DESK).size }.getOrDefault(0)
            val news = runCatching { library.core.podcastIssues(uniffi.yuyue_core.PodcastPlacement.NEWSSTAND).size }.getOrDefault(0)
            desk to news
        }
        podcastDeskCount = dCount
        podcastNewsCount = nCount
    }

    val all = library.shelfBooks
    fun info(p: ShelfPlace): PlaceInfo = when (p) {
        ShelfPlace.Books -> PlaceInfo(p, t("书"), PlaceIcons.books, t("%lld 本", all.size), listOf(t("%lld 本", all.size), t("在读 %lld", all.count { it.status == ReadingStatus.READING })))
        ShelfPlace.Progress -> {
            val kept = library.keptBooks
            val reading = kept.count { it.status == ReadingStatus.READING }
            PlaceInfo(p, t("进度"), PlaceIcons.progress, t("在读 %lld", reading), listOf(t("在读 %lld", reading), t("想读 %lld", kept.count { it.status == ReadingStatus.WANT })))
        }
        ShelfPlace.Podcasts -> {
            val deskSize = if (library.hasPodcastHub) library.podcastHub.deskIssues.size else podcastDeskCount
            val newsSize = if (library.hasPodcastHub) library.podcastHub.newsstandIssues.size else podcastNewsCount
            val total = deskSize + newsSize
            PlaceInfo(
                p, t("播客"), PlaceIcons.podcasts,
                if (deskSize > 0) t("收听台 %lld", deskSize) else t("%lld 期", total),
                listOf(t("收听台 %lld 期", deskSize), t("订阅 %lld", newsSize)),
                fresh = newsSize > 0,
            )
        }
        ShelfPlace.Audio -> {
            val audio = all.filter { library.hasAudio(it) }
            val listening = audio.count { it.status == ReadingStatus.READING }
            PlaceInfo(p, t("有声"), PlaceIcons.audio, if (listening > 0) t("在听 %lld", listening) else t("%lld 本", audio.size), listOf(t("%lld 本", audio.size), t("在听 %lld", listening)))
        }
        ShelfPlace.Notes -> {
            PlaceInfo(p, t("笔记"), PlaceIcons.notes, t("%lld 条", notesMarkCount), listOf(t("%lld 条划线", notesMarkCount), t("%lld 本书", notesBookCount)))
        }
        is ShelfPlace.Collection -> {
            val c = library.collections.firstOrNull { it.id == p.id }
            val n = c?.count?.toInt() ?: 0
            PlaceInfo(p, c?.name ?: t("合集"), c?.let { app.yuyue.library.CollectionIcon.of(it) } ?: Icons.collection, t("%lld 本", n), listOf(t("合集"), t("%lld 本", n)), c)
        }
    }
    val hasSwitcher = fixedPlace == null && (foldedPlaces.size > 1 || library.collections.isNotEmpty())
    LaunchedEffect(hasSwitcher, fixedPlace) {
        if (fixedPlace == null) {
            chrome.hasSwitcher = hasSwitcher
            if (!hasSwitcher) {
                chrome.switching = false
                panel = null
            }
        }
    }
    val now = info(place)
    // The 书架 tab wears its active place: 进度, 播客, 有声, 笔记 or the 合集, with its mark.
    if (fixedPlace == null) {
        LaunchedEffect(place, now.name, now.icon) {
            if (chrome.place != place) {
                chrome.place = place
                if (app.yuyue.design.Prefs.isReady) {
                    app.yuyue.design.Prefs.set(ShelfPlace.PREF_KEY, place.key)
                }
            }
            chrome.name = if (place == ShelfPlace.Books) null else now.name
            chrome.icon = if (place == ShelfPlace.Books) null else now.icon
        }
    }
    fun go(to: ShelfPlace) {
        if (fixedPlace != null) return
        chrome.place = to
        if (app.yuyue.design.Prefs.isReady) {
            app.yuyue.design.Prefs.set(ShelfPlace.PREF_KEY, to.key)
        }
        scope.launch { grid.scrollToItem(0) }
    }
    val kinds = foldedPlaces.map(::info)
    val collections = library.collections.map { info(ShelfPlace.Collection(it.id)) }

    val shown = remember(all, place, sort, library.theatreReadyCounts, app.yuyue.speech.TheatreWorker.jobStates.size) {
        when (val p = place) {
            ShelfPlace.Progress, ShelfPlace.Podcasts, ShelfPlace.Notes -> emptyList()
            ShelfPlace.Audio -> sort.sorted(all.filter { library.hasAudio(it) })
            is ShelfPlace.Collection -> sort.sorted(all.filter { p.id in it.collections })
            ShelfPlace.Books -> sort.sorted(all)
        }
    }
    fun openShelfBook(book: BookSummary, intent: Library.OpenIntent? = null) {
        if (place == ShelfPlace.Audio && intent == null && book.format != BookFormat.AUDIO && library.hasTheatre(book)) {
            library.presentedTheatreBookId = book.id
        } else {
            library.open(book, intent)
        }
    }
    val reading = remember(all, shown, selecting, place, sort) {
        if (!selecting && (place == ShelfPlace.Books || place == ShelfPlace.Audio))
            shown.filter { it.status == ReadingStatus.READING }.let { r ->
                if (sort == ShelfSort.Recent) r
                else {
                    val shownIds = shown.mapTo(HashSet(shown.size)) { it.id }
                    all.filter { it.status == ReadingStatus.READING && it.id in shownIds }
                }
            }
        else emptyList()
    }

    androidx.compose.foundation.layout.BoxWithConstraints(Modifier.fillMaxSize().background(YY.c.bg)) {
        val innerWidth = (maxWidth - 32.dp).coerceAtLeast(160.dp)
        val gridCols = ((innerWidth.value + 18f) / ((96f * coverSize / 100f) + 18f)).toInt().coerceAtLeast(1)
        if (place == ShelfPlace.Notes) {
            app.yuyue.notes.NotesScreen(
                library = library,
                titleContent = {
                    PlaceTitle(
                        now,
                        Modifier.alpha(if (panel == PanelFrom.Title) 0f else 1f),
                        interactive = hasSwitcher,
                    ) { if (hasSwitcher) panel = PanelFrom.Title }
                },
                isForeground = isForeground,
            )
        } else {
            val spineRows = remember(viewStyle, shown, innerWidth, coverSize) {
                if (viewStyle == ShelfViewStyle.SPINE) packSpineRows(shown, innerWidth, coverSize / 100f) else emptyList()
            }
            val coverRows = remember(viewStyle, woodLedge, shown, gridCols) {
                if (viewStyle == ShelfViewStyle.GRID && woodLedge) shown.chunked(gridCols) else emptyList()
            }
            LazyVerticalGrid(
            columns = GridCells.Adaptive((96 * coverSize / 100f).dp),
            state = grid,
            modifier = Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.statusBars),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = app.yuyue.LocalTabBarHeight.current + 16.dp),
            horizontalArrangement = Arrangement.spacedBy(18.dp),
            verticalArrangement = Arrangement.spacedBy(22.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                if (selecting) {
                    TopBar(
                        selectedCount = selected.size, allCount = shown.size,
                        onDone = { selecting = false; selected = emptySet() },
                        onToggleAll = { selected = if (selected.size == shown.size) emptySet() else shown.map { it.id }.toSet() },
                    )
                } else {
                    Column(Modifier.fillMaxWidth()) {
                        if (fixedPlace != null) {
                            PageTitle(now.icon, now.name, Modifier.padding(top = 14.dp, end = 150.dp))
                        } else {
                            // Room at the right for the buttons, which stay at the top as the shelf scrolls.
                            PlaceTitle(
                                now,
                                Modifier.padding(top = 14.dp, end = 150.dp).alpha(if (panel == PanelFrom.Title) 0f else 1f),
                                interactive = hasSwitcher,
                            ) { if (hasSwitcher) panel = PanelFrom.Title }
                        }
                        if (place != ShelfPlace.Podcasts) {
                            ShelfSyncIndicator(
                                sync = library.sync,
                                onOpenSync = openSync,
                                modifier = Modifier.padding(top = 10.dp),
                            )
                        }
                    }
                }
            }
            // 在读 — shown only when there is at least one book being read.
            if (reading.isNotEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    ReadingRow(library, reading) { book, intent -> openShelfBook(book, intent) }
                }
            }
            if (place == ShelfPlace.Podcasts) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    app.yuyue.podcast.PodcastShelfContent(library) { issueId ->
                        library.podcastHub.requestedOpenIssueID = issueId
                    }
                }
            } else if (place == ShelfPlace.Progress) {
                progressItems(library, progressStatus, { progressStatus = it }, show = openRecord, pick = { picking = it })
            } else if (all.isEmpty() && place == ShelfPlace.Books) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Welcome(onFiles = { picker.launch(importTypes) }, onWifi = openWifi, onRemote = openRemote)
                }
            } else if (shown.isEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) { Empty(library, place) { picker.launch(importTypes) } }
            } else {
                // 全部, how many, view style, and their order — as 在读's own row above.
                item(span = { GridItemSpan(maxLineSpan) }) {
                    AllRow(
                        shown.size, sort,
                        onSort = { sortKey = it.key },
                        viewStyle = viewStyle,
                        woodLedge = woodLedge,
                        onViewStyle = { viewStyleRaw = it.key },
                        onWoodLedge = { woodLedge = it },
                    )
                }
                if (viewStyle == ShelfViewStyle.LIST) {
                    val lastIdx = shown.lastIndex
                    items(shown.size, key = { idx -> "list-${shown[idx].id}" }, span = { GridItemSpan(maxLineSpan) }) { idx ->
                        val book = shown[idx]
                        val topCorner = if (idx == 0) 14.dp else 0.dp
                        val bottomCorner = if (idx == lastIdx) 14.dp else 0.dp
                        val rowShape = RoundedCornerShape(
                            topStart = topCorner,
                            topEnd = topCorner,
                            bottomStart = bottomCorner,
                            bottomEnd = bottomCorner,
                        )
                        Column(
                            Modifier
                                .fillMaxWidth()
                                .clip(rowShape)
                                .background(YY.c.card)
                                .border(0.5.dp, YY.c.line, rowShape),
                        ) {
                            ShelfListRow(
                                library = library,
                                book = book,
                                showProgress = showProgress,
                                selecting = selecting,
                                chosen = book.id in selected,
                                onTap = {
                                    if (selecting) selected = if (book.id in selected) selected - book.id else selected + book.id
                                    else openShelfBook(book)
                                },
                                onEdit = { editing = book },
                                onPick = { picking = book },
                            )
                            if (idx < lastIdx) {
                                HorizontalDivider(
                                    modifier = Modifier.padding(start = 14.dp),
                                    thickness = 0.5.dp,
                                    color = YY.c.line,
                                )
                            }
                        }
                    }
                } else if (viewStyle == ShelfViewStyle.SPINE) {
                    items(spineRows.size, key = { idx -> "spine-row-$idx-${spineRows[idx].firstOrNull()?.id}" }, span = { GridItemSpan(maxLineSpan) }) { idx ->
                        SpineShelfRow(
                            library = library,
                            books = spineRows[idx],
                            scale = coverSize / 100f,
                            showProgress = showProgress,
                            woodLedge = woodLedge,
                            selecting = selecting,
                            selected = selected,
                            onTap = { book ->
                                if (selecting) selected = if (book.id in selected) selected - book.id else selected + book.id
                                else openShelfBook(book)
                            },
                            onEdit = { editing = it },
                            onPick = { picking = it },
                        ) { book, shownMenu, dismissMenu ->
                            BookMenu(library, book, shownMenu, dismissMenu, { editing = book }, { picking = book })
                        }
                    }
                } else if (woodLedge) {
                    items(coverRows.size, key = { idx -> "wood-row-$idx-${coverRows[idx].firstOrNull()?.id}" }, span = { GridItemSpan(maxLineSpan) }) { idx ->
                        val rowBooks = coverRows[idx]
                        Column(Modifier.fillMaxWidth()) {
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(18.dp),
                                verticalAlignment = Alignment.Bottom,
                            ) {
                                for (book in rowBooks) {
                                    Box(Modifier.weight(1f)) {
                                        Cell(
                                            library, book, showProgress, selecting, book.id in selected,
                                            onTap = {
                                                if (selecting) selected = if (book.id in selected) selected - book.id else selected + book.id
                                                else openShelfBook(book)
                                            },
                                            onEdit = { editing = book },
                                            onPick = { picking = book },
                                        )
                                    }
                                }
                                repeat(gridCols - rowBooks.size) { Spacer(Modifier.weight(1f)) }
                            }
                            ShelfWoodLedge(Modifier.padding(top = 6.dp))
                        }
                    }
                } else {
                    items(shown, key = { it.id }) { book ->
                        // Sorted, filtered, brought in or taken out, each book moves to its place.
                        Box(Modifier.animateItem(fadeInSpec = app.yuyue.design.YYMotion.standard(), placementSpec = app.yuyue.design.YYMotion.place(), fadeOutSpec = app.yuyue.design.YYMotion.exit())) {
                            Cell(
                                library, book, showProgress, selecting, book.id in selected,
                                onTap = {
                                    if (selecting) selected = if (book.id in selected) selected - book.id else selected + book.id
                                    else openShelfBook(book)
                                },
                                onEdit = { editing = book },
                                onPick = { picking = book },
                            )
                        }
                    }
                }
            }
        }
        }

        val reduce = YYMotion.isReduceMotion()
        if (!selecting && place != ShelfPlace.Notes) {
            // Scrolled: the shelf fades out under the chip and the buttons.
            val fade by animateFloatAsState(if (scrolled) 1f else 0f, YYMotion.standard(), label = "fade")
            Box(Modifier.fillMaxWidth().windowInsetsTopHeight(WindowInsets.statusBars.add(WindowInsets(top = 74.dp))).graphicsLayer { alpha = fade }
                .background(Brush.verticalGradient(listOf(YY.c.bg, YY.c.bg.copy(alpha = 0.85f), YY.c.bg.copy(alpha = 0f)))))
            Box(Modifier.align(Alignment.TopEnd).windowInsetsPadding(WindowInsets.statusBars).padding(top = 14.dp, end = 16.dp)) {
                TopButtons {
                    TopButton(Icons.feedback, t("反馈"), action = openFeedback)
                    if (place != ShelfPlace.Podcasts) {
                        if (place != ShelfPlace.Progress) {
                            if (library.importing > 0) Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = YY.c.t2)
                            } else TopButton(Icons.add, t("导入"), testTagId = "yy.shelf.import") {
                                importShown = true
                            }
                        }
                        TopButton(Icons.checkCircle, t("选择"), enabled = shown.isNotEmpty()) { selecting = true }
                    }
                }
            }
            if (hasSwitcher) {
                AnimatedVisibility(
                    scrolled, Modifier.windowInsetsPadding(WindowInsets.statusBars).padding(top = 11.5.dp, start = 16.dp),
                    enter = if (reduce) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + scaleIn(YYMotion.quick(), initialScale = 0.92f, transformOrigin = TransformOrigin(0f, 0.5f)),
                    exit = if (reduce) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + scaleOut(YYMotion.exit(), targetScale = 0.92f, transformOrigin = TransformOrigin(0f, 0.5f)),
                ) {
                    Box(Modifier.alpha(if (panel == PanelFrom.Chip) 0f else 1f)) { PlaceChip(now) { chrome.switching = false; panel = PanelFrom.Chip } }
                }
            }
        }

        if (hasSwitcher) {
            // 书架 tapped again: the places stand up over the 书架 tab wherever it sits.
            AnimatedVisibility(chrome.switching, enter = fadeIn(YYMotion.quick()), exit = fadeOut(YYMotion.exit())) {
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.06f)).clickable(remember { MutableInteractionSource() }, null) { chrome.switching = false })
            }
            val stackOriginX = when (chrome.stackAlignment) {
                Alignment.BottomEnd -> 1f
                Alignment.BottomCenter -> 0.5f
                else -> 0f
            }
            AnimatedVisibility(
                chrome.switching,
                Modifier.align(chrome.stackAlignment).padding(horizontal = 12.dp).padding(bottom = app.yuyue.LocalTabBarHeight.current + 10.dp),
                enter = if (reduce) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + scaleIn(YYMotion.quick(), initialScale = 0.92f, transformOrigin = TransformOrigin(stackOriginX, 1f)),
                exit = if (reduce) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + scaleOut(YYMotion.exit(), targetScale = 0.92f, transformOrigin = TransformOrigin(stackOriginX, 1f)),
            ) {
                PlaceStack(place, kinds, collections) { to -> chrome.switching = false; if (to != place) go(to) }
            }

            // The panel grows out of the title (or the chip), its head where the title was.
            if (panel != null) {
                Box(Modifier.fillMaxSize().clickable(remember { MutableInteractionSource() }, null) { panel = null })
            }
            val from = panel
            AnimatedVisibility(
                from != null, Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                enter = if (reduce) fadeIn(YYMotion.quick()) else fadeIn(YYMotion.quick()) + scaleIn(YYMotion.quick(), initialScale = 0.92f, transformOrigin = TransformOrigin(0.12f, 0.06f)),
                exit = if (reduce) fadeOut(YYMotion.exit()) else fadeOut(YYMotion.exit()) + scaleOut(YYMotion.exit(), targetScale = 0.92f, transformOrigin = TransformOrigin(0.12f, 0.06f)),
            ) {
                // Under the buttons at the top right, never over them.
                val top = with(density) { WindowInsets.statusBars.getTop(this).toDp() } + 58.dp
                Box(Modifier.padding(top = top)) {
                    PlacePanel(
                        now, kinds, collections,
                        go = { to -> panel = null; if (to != place) go(to) },
                        newCollection = { panel = null; naming = true },
                        rename = { panel = null; renaming = it },
                        icon = { panel = null; iconFor = it },
                        delete = { c ->
                            panel = null
                            asking = app.yuyue.me.Confirm(t("删除合集“%@”？", c.name), t("仅删除此合集，书架上的书籍不受影响。"), t("删除")) {
                                if (place == ShelfPlace.Collection(c.id)) go(ShelfPlace.Books)
                                library.deleteCollection(c)
                            }
                        },
                    )
                }
            }
            BackHandler(enabled = isForeground && (panel != null || chrome.switching)) { panel = null; chrome.switching = false }
        }

        Column(Modifier.align(Alignment.BottomCenter).padding(bottom = app.yuyue.LocalTabBarHeight.current).padding(horizontal = 8.dp, vertical = 8.dp)) {
            AnimatedVisibility(selecting, enter = YYMotion.barIn(false, YYMotion.isReduceMotion()), exit = YYMotion.barOut(false, YYMotion.isReduceMotion())) {
                SelectionBar(
                    enabled = selected.isNotEmpty(),
                    collect = {
                        val ids = shown.map { it.id }.filter { it in selected }
                        if (ids.isNotEmpty()) batchPicking = ids
                    },
                    finish = {
                        shown.filter { it.id in selected }.forEach { library.setFinished(it, true) }
                        selecting = false; selected = emptySet()
                    },
                    delete = {
                        val picked = shown.filter { it.id in selected }
                        if (picked.isEmpty()) return@SelectionBar
                        val title = if (picked.size == 1) t("删除《%@》？", picked[0].title) else t("删除这 %lld 本书？", picked.size)
                        asking = app.yuyue.me.Confirm(title, t("书会移到已删除，30 天内可以在存储里撤销。"), t("删除")) {
                            library.deleteAll(picked)
                            selecting = false; selected = emptySet()
                        }
                    },
                )
            }
            val showNowPlayingBar by rememberPref(app.yuyue.design.NowPlayingBarPrefs.KEY, true)
            val podIssue = if (place == ShelfPlace.Podcasts && library.hasPodcastHub) library.podcastHub.activeIssue else null
            AnimatedVisibility(
                visible = showNowPlayingBar && !selecting && place == ShelfPlace.Podcasts && scrolled && podIssue != null && library.nowPlaying == null,
                enter = YYMotion.barIn(false, YYMotion.isReduceMotion()),
                exit = YYMotion.barOut(false, YYMotion.isReduceMotion()),
            ) {
                podIssue?.let { ep ->
                    app.yuyue.podcast.PodcastMiniPlayerBar(
                        library = library,
                        issue = ep,
                        onDismiss = { library.podcastHub.stopPlayback() },
                    ) {
                        library.podcastHub.requestedOpenIssueID = ep.id
                    }
                }
            }
        }
    }

    if (importShown) {
        ImportSheet(
            watching = library.watched.name,
            dismiss = { importShown = false },
            files = { importShown = false; picker.launch(importTypes) },
            wifi = { importShown = false; openWifi() },
            remote = { importShown = false; openRemote() },
            watch = { importShown = false; openWatched() },
        )
    }
    if (naming) {
        NameDialog(t("新建合集"), "") { name ->
            naming = false
            if (name != null) library.createCollection(name)?.let { go(ShelfPlace.Collection(it)) }
        }
    }
    renaming?.let { c ->
        NameDialog(t("重命名合集"), c.name) { name ->
            renaming = null
            if (name != null && name != c.name) library.renameCollection(c.id, name)
        }
    }
    iconFor?.let { c -> IconPicker(c, { iconFor = null }) { symbol -> iconFor = null; library.setCollectionIcon(c.id, symbol) } }
    editing?.let { BookInfoSheet(library, it) { editing = null } }
    picking?.let { CollectionPickerSheet(library, it.id) { picking = null } }
    batchPicking?.let { ids ->
        CollectionPickerSheet(library, ids) {
            batchPicking = null
            val visibleIds = shown.mapTo(HashSet(shown.size)) { it.id }
            selected = selected.filterTo(HashSet()) { it in visibleIds }
            if (shown.isEmpty()) selecting = false
        }
    }
}

private enum class PanelFrom { Title, Chip }

/** 全部, how many, view style, and their order. */
@Composable
internal fun AllRow(
    count: Int,
    sort: ShelfSort,
    viewStyle: ShelfViewStyle = ShelfViewStyle.GRID,
    woodLedge: Boolean = false,
    onViewStyle: ((ShelfViewStyle) -> Unit)? = null,
    onWoodLedge: ((Boolean) -> Unit)? = null,
    onSort: (ShelfSort) -> Unit,
) {
    var sorting by remember { mutableStateOf(false) }
    var styling by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(t("全部"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
        Text(t("%lld 本", count), fontSize = 13.sp, color = YY.c.t3, style = YY.tnum, modifier = Modifier.padding(start = 8.dp))
        Spacer(Modifier.weight(1f))
        if (onViewStyle != null && onWoodLedge != null) {
            Box(Modifier.padding(end = 14.dp)) {
                Row(
                    Modifier.clickable { styling = true },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(
                        when (viewStyle) {
                            ShelfViewStyle.GRID -> Icons.grid
                            ShelfViewStyle.LIST -> Icons.list
                            ShelfViewStyle.SPINE -> Icons.books
                        },
                        null,
                        tint = YY.c.t2,
                        modifier = Modifier.size(14.dp),
                    )
                    Text(
                        when (viewStyle) {
                            ShelfViewStyle.GRID -> t("封面")
                            ShelfViewStyle.LIST -> t("列表")
                            ShelfViewStyle.SPINE -> t("书脊")
                        },
                        fontSize = 13.sp,
                        color = YY.c.t2,
                    )
                }
                DropdownMenu(styling, { styling = false }, containerColor = YY.c.card) {
                    DropdownMenuItem(
                        text = { Text(t("封面网格"), color = YY.c.t1) },
                        trailingIcon = { if (viewStyle == ShelfViewStyle.GRID) Icon(Icons.check, null, tint = YY.c.t1) },
                        onClick = { onViewStyle(ShelfViewStyle.GRID); styling = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("列表视图"), color = YY.c.t1) },
                        trailingIcon = { if (viewStyle == ShelfViewStyle.LIST) Icon(Icons.check, null, tint = YY.c.t1) },
                        onClick = { onViewStyle(ShelfViewStyle.LIST); styling = false },
                    )
                    DropdownMenuItem(
                        text = { Text(t("书脊排列"), color = YY.c.t1) },
                        trailingIcon = { if (viewStyle == ShelfViewStyle.SPINE) Icon(Icons.check, null, tint = YY.c.t1) },
                        onClick = { onViewStyle(ShelfViewStyle.SPINE); styling = false },
                    )
                    if (viewStyle != ShelfViewStyle.LIST) {
                        HorizontalDivider(color = YY.c.line)
                        DropdownMenuItem(
                            text = { Text(t("浅木层板"), color = YY.c.t1) },
                            trailingIcon = { if (woodLedge) Icon(Icons.check, null, tint = YY.c.t1) },
                            onClick = { onWoodLedge(!woodLedge); styling = false },
                        )
                    }
                }
            }
        }
        Box {
            Row(Modifier.clickable { sorting = true }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(sort.title, fontSize = 13.sp, color = YY.c.t2)
                Icon(PlaceIcons.switch, null, tint = YY.c.t2, modifier = Modifier.size(14.dp))
            }
            DropdownMenu(sorting, { sorting = false }, containerColor = YY.c.card) {
                for (s in ShelfSort.entries) {
                    DropdownMenuItem(
                        text = { Text(s.title, color = YY.c.t1) },
                        trailingIcon = { if (s == sort) Icon(Icons.check, null, tint = YY.c.t1) },
                        onClick = { onSort(s); sorting = false },
                    )
                }
            }
        }
    }
}

/** Picking books: 全选 · 已选 3 本 · 完成. */
@Composable
private fun TopBar(selectedCount: Int, allCount: Int, onDone: () -> Unit, onToggleAll: () -> Unit) {
    Row(Modifier.fillMaxWidth().height(48.dp).padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(if (selectedCount == allCount) t("全不选") else t("全选"), fontSize = 15.sp, color = YY.tint.accent, modifier = Modifier.clickable(onClick = onToggleAll))
        Spacer(Modifier.weight(1f))
        Text(if (selectedCount == 0) t("选择书") else t("已选 %lld 本", selectedCount), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, style = YY.tnum)
        Spacer(Modifier.weight(1f))
        Text(t("完成"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.tint.accent, modifier = Modifier.clickable(onClick = onDone))
    }
}

@Composable
private fun ReadingRow(library: Library, reading: List<BookSummary>, open: (BookSummary, Library.OpenIntent?) -> Unit) {
    Column(Modifier.padding(top = 18.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(t("在读"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1)
            Spacer(Modifier.weight(1f))
            Text(t("%lld 本", reading.size), fontSize = 13.sp, color = YY.c.t3, style = YY.tnum)
        }
        Box(Modifier.padding(top = 14.dp)) { ReadingShelf(library, reading, open) }
    }
}

/** What this is, then the three ways to put books in. */
@Composable
internal fun Welcome(onFiles: () -> Unit, onWifi: () -> Unit, onRemote: () -> Unit) {
    Column(Modifier.padding(top = YY.s(14))) {
        Text(t("把书放进来，\n读或者听都行。"), fontFamily = YY.serif, fontWeight = FontWeight.Bold, fontSize = YY.sp(21f), lineHeight = YY.sp(31f), color = YY.c.t1)
        Text(t("不用注册。书、进度和笔记都存在你自己的设备里。"), style = YY.font(11f), color = YY.c.t2, modifier = Modifier.padding(top = YY.s(6)))
        androidx.compose.foundation.layout.BoxWithConstraints(Modifier.padding(top = YY.s(16))) {
            if (maxWidth < 520.dp) {
                Column(verticalArrangement = Arrangement.spacedBy(YY.s(10))) {
                    WayRow(Icons.folder, t("从文件导入"), t("本机或云盘里的"), onFiles)
                    WayRow(Icons.wifi, t("Wi‑Fi 传书"), t("用电脑浏览器传"), onWifi)
                    WayRow(Icons.server, t("远程书库"), t("Calibre、NAS"), onRemote)
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(YY.s(8))) {
                    Way(Icons.folder, t("从文件导入"), t("本机或云盘里的"), Modifier.weight(1f), onFiles)
                    Way(Icons.wifi, t("Wi‑Fi 传书"), t("用电脑浏览器传"), Modifier.weight(1f), onWifi)
                    Way(Icons.server, t("远程书库"), t("Calibre、NAS"), Modifier.weight(1f), onRemote)
                }
            }
        }
    }
}

@Composable
private fun WayRow(icon: ImageVector, title: String, detail: String, action: () -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(YY.s(16)))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(16)))
            .clickable(onClick = action)
            .padding(start = YY.s(14), end = YY.s(16), top = YY.s(12), bottom = YY.s(12)),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(YY.s(12)),
    ) {
        Box(Modifier.size(YY.s(36)).clip(CircleShape).background(YY.c.inset), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(18)))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(YY.s(2))) {
            Text(title, style = YY.font(14f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, style = YY.font(12f), color = YY.c.t2, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Icon(Icons.chevronRight, null, tint = YY.c.t3, modifier = Modifier.size(YY.s(14)))
    }
}

@Composable
private fun Way(icon: ImageVector, title: String, detail: String, modifier: Modifier, action: () -> Unit) {
    Column(
        modifier
            .clip(RoundedCornerShape(YY.s(16)))
            .background(YY.c.card)
            .border(0.5.dp, YY.c.line, RoundedCornerShape(YY.s(16)))
            .clickable(onClick = action)
            .padding(start = YY.s(10), end = YY.s(10), top = YY.s(12), bottom = YY.s(11)),
        verticalArrangement = Arrangement.spacedBy(YY.s(10)),
    ) {
        Box(Modifier.size(YY.s(28)).clip(RoundedCornerShape(YY.s(8))).background(YY.c.inset), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = YY.c.t1, modifier = Modifier.size(YY.s(14)))
        }
        Column {
            Text(title, style = YY.font(11.5f, FontWeight.SemiBold), color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, style = YY.font(10f), color = YY.c.t3, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun Empty(library: Library, place: ShelfPlace, import: () -> Unit) {
    val audio = place == ShelfPlace.Audio
    val (icon, text) = when {
        audio -> Icons.headphones to t("还没有有声书。点右上角的加号，导入 M4B、MP3 或 M4A 音频文件")
        library.books.isEmpty() -> Icons.books to t("书架是空的。点右上角的加号，导入 EPUB、PDF、MOBI、TXT 或 MD")
        place is ShelfPlace.Collection -> Icons.inbox to t("这个合集里还没有书。长按一本书，点「加入合集」")
        else -> Icons.book to t("这里还没有书")
    }
    Column(Modifier.fillMaxWidth().heightIn(min = 300.dp).padding(horizontal = 40.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
        Icon(icon, null, tint = YY.c.t3, modifier = Modifier.size(40.dp))
        Text(text, fontSize = 15.sp, color = YY.c.t2, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (audio) YYButton(t("导入有声书"), ButtonKind.Main, onClick = import)
        else if (library.books.isEmpty()) YYButton(t("导入书"), ButtonKind.Main, onClick = import)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Cell(
    library: Library, book: BookSummary, showProgress: Boolean, selecting: Boolean, chosen: Boolean,
    onTap: () -> Unit, onEdit: () -> Unit, onPick: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val haptics = LocalHapticFeedback.current
    val tint = YY.tint
    // The cell gives a little while pressed.
    val press = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
    Box {
        Column(
            Modifier.pressScale(press).combinedClickable(
                interactionSource = press,
                indication = null,
                onClick = onTap,
                onLongClick = if (selecting) null else ({ haptics.performHapticFeedback(HapticFeedbackType.LongPress); menu = true }),
            ),
        ) {
            val eink = LocalEInkOn.current
            val coverAlpha = when {
                !book.available -> 0.45f
                book.status == ReadingStatus.PAUSED -> if (eink) 0.80f else 0.86f
                book.status == ReadingStatus.DROPPED -> if (eink) 0.60f else 0.68f
                else -> 1f
            }
            val coverSaturation = when {
                !book.available -> 1f
                book.status == ReadingStatus.PAUSED -> 0.72f
                book.status == ReadingStatus.DROPPED -> 0.26f
                else -> 1f
            }
            val downloading = !book.available && book.id in library.sync.downloadingBooks
            Box(Modifier.padding(bottom = 8.dp)) {
                BookCover(book, Modifier.fillMaxWidth().alpha(coverAlpha).trackBookHeroBounds(book.id), saturation = coverSaturation)
                when {
                    selecting -> Box(Modifier.align(Alignment.BottomEnd).padding(6.dp)) {
                        Icon(
                            if (chosen) Icons.checkCircleFill else Icons.circle, if (chosen) t("已选") else t("未选"),
                            tint = if (chosen) YY.c.ok else Color.White,
                            modifier = Modifier.size(24.dp).clip(CircleShape).background(if (chosen) Color.White else Color.Black.copy(alpha = 0.25f)),
                        )
                    }
                    !book.available -> Box(Modifier.align(Alignment.BottomEnd).padding(6.dp).size(24.dp).clip(CircleShape).background(YY.c.card), contentAlignment = Alignment.Center) {
                        if (downloading) {
                            CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp, color = tint.accent)
                        } else {
                            Icon(Icons.cloudDownload, null, tint = YY.c.t2, modifier = Modifier.size(13.dp))
                        }
                    }
                    library.hasAudio(book) -> AudioBadge(Modifier.align(Alignment.BottomEnd))
                }
                val theatreProg = library.theatreBusyProgress(book)
                if (theatreProg != null) {
                    Box(
                        Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .height(3.dp)
                            .background(Color.Black.copy(alpha = 0.32f)),
                    ) {
                        Box(
                            Modifier
                                .fillMaxWidth(theatreProg.coerceIn(0.05f, 1f))
                                .fillMaxHeight()
                                .background(Color.White.copy(alpha = 0.92f)),
                        )
                    }
                }
            }
            Text(book.title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(bottom = 3.dp))
            val noteText = library.shelfNote(book)
            if (showProgress || downloading || book.status != ReadingStatus.READING || library.hasTheatre(book)) {
                if (downloading) {
                    Text(t("正在下载…"), fontSize = 11.sp, color = tint.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else if (library.listening == book.id) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                        Icon(Icons.headphones, null, tint = tint.accent, modifier = Modifier.size(11.dp))
                        Text(t("听中 · %@", book.percent), fontSize = 11.sp, color = tint.accent, style = YY.tnum)
                    }
                } else if (book.available) {
                    ShelfStatusTag(book.status, noteText, book.effectiveProgress)
                } else {
                    Text(
                        noteText,
                        fontSize = 11.sp,
                        color = YY.c.t3,
                        style = YY.tnum,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
        BookMenu(library, book, menu, { menu = false }, onEdit, onPick)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ShelfListRow(
    library: Library,
    book: BookSummary,
    showProgress: Boolean,
    selecting: Boolean,
    chosen: Boolean,
    onTap: () -> Unit,
    onEdit: () -> Unit,
    onPick: () -> Unit,
) {
    val tint = YY.tint
    val eink = LocalEInkOn.current
    val haptics = LocalHapticFeedback.current
    var menu by remember { mutableStateOf(false) }
    val downloading = !book.available && book.id in library.sync.downloadingBooks
    val coverAlpha = when {
        !book.available -> 0.45f
        book.status == ReadingStatus.PAUSED -> if (eink) 0.80f else 0.86f
        book.status == ReadingStatus.DROPPED -> if (eink) 0.60f else 0.68f
        else -> 1f
    }
    val coverSaturation = when {
        !book.available -> 1f
        book.status == ReadingStatus.PAUSED -> 0.72f
        book.status == ReadingStatus.DROPPED -> 0.26f
        else -> 1f
    }
    val formatTag = when (book.format) {
        BookFormat.EPUB -> "EPUB"
        BookFormat.TXT -> "TXT"
        BookFormat.MARKDOWN -> "MD"
        BookFormat.PDF -> "PDF"
        BookFormat.MOBI -> "Kindle"
        BookFormat.AUDIO -> t("有声")
        BookFormat.PODCAST -> t("播客")
    }

    Box {
        Row(
            Modifier
                .fillMaxWidth()
                .background(if (selecting && chosen) tint.soft else Color.Transparent)
                .combinedClickable(
                    onClick = onTap,
                    onLongClick = if (selecting) null else ({ haptics.performHapticFeedback(HapticFeedbackType.LongPress); menu = true }),
                )
                .padding(horizontal = 14.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BookCover(book, Modifier.width(36.dp).alpha(coverAlpha).trackBookHeroBounds(book.id), saturation = coverSaturation)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    book.title,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t1,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                book.author?.takeIf { it.isNotBlank() }?.let { author ->
                    Text(
                        author,
                        fontSize = 12.sp,
                        color = YY.c.t2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                val rowNote = library.shelfNote(book)
                if (showProgress || downloading || book.status != ReadingStatus.READING || library.hasTheatre(book)) {
                    if (downloading) {
                        Text(t("正在下载…"), fontSize = 11.sp, color = tint.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else if (library.listening == book.id) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                            Icon(Icons.headphones, null, tint = tint.accent, modifier = Modifier.size(11.dp))
                            Text(t("听中 · %@", book.percent), fontSize = 11.sp, color = tint.accent, style = YY.tnum)
                        }
                    } else if (book.available) {
                        ShelfStatusTag(book.status, rowNote, book.effectiveProgress)
                    } else {
                        Text(
                            rowNote,
                            fontSize = 11.sp,
                            color = YY.c.t3,
                            style = YY.tnum,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
            when {
                selecting -> Icon(
                    if (chosen) Icons.checkCircleFill else Icons.circle,
                    if (chosen) t("已选") else t("未选"),
                    tint = if (chosen) YY.c.ok else YY.c.t3,
                    modifier = Modifier.size(22.dp),
                )
                !book.available -> if (downloading) {
                    CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 1.8.dp, color = tint.accent)
                } else {
                    Icon(Icons.cloudDownload, null, tint = YY.c.t3, modifier = Modifier.size(15.dp))
                }
                else -> Text(
                    formatTag,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = YY.c.t2,
                    modifier = Modifier
                        .clip(CircleShape)
                        .background(YY.c.inset)
                        .padding(horizontal = 7.dp, vertical = 2.dp),
                )
            }
        }
        BookMenu(library, book, menu, { menu = false }, onEdit, onPick)
    }
}

/** Borderless editorial status line beneath shelf titles (素签微标):
 *  hairline progress bar for active reading, low-chroma micro-glyph + ink text for other states. */
@Composable
private fun ShelfStatusTag(status: ReadingStatus, label: String, progress: Double) {
    val tint = YY.tint
    val dark = YY.dark
    val eink = LocalEInkOn.current

    val finishedInk = if (dark) Color(0xFF6BB38B) else Color(0xFF3D7A5A)
    val wantInk = if (dark) Color(0xFF8EA4B8) else Color(0xFF5A7084)
    val pausedInk = if (dark) Color(0xFFCFA05E) else Color(0xFF9E6F34)
    val droppedInk = if (dark) Color(0xFF78746F) else Color(0xFF9B958E)

    val glyphColor = if (eink) {
        when (status) {
            ReadingStatus.READING, ReadingStatus.FINISHED, ReadingStatus.PAUSED -> YY.c.t2
            ReadingStatus.WANT, ReadingStatus.DROPPED -> YY.c.t3
        }
    } else {
        when (status) {
            ReadingStatus.READING -> tint.accent
            ReadingStatus.FINISHED -> finishedInk
            ReadingStatus.WANT -> wantInk
            ReadingStatus.PAUSED -> pausedInk
            ReadingStatus.DROPPED -> droppedInk
        }
    }

    val textColor = if (eink) {
        when (status) {
            ReadingStatus.FINISHED, ReadingStatus.PAUSED -> YY.c.t2
            ReadingStatus.READING, ReadingStatus.WANT, ReadingStatus.DROPPED -> YY.c.t3
        }
    } else {
        when (status) {
            ReadingStatus.FINISHED -> finishedInk
            ReadingStatus.PAUSED -> pausedInk
            ReadingStatus.DROPPED -> droppedInk
            ReadingStatus.READING, ReadingStatus.WANT -> YY.c.t3
        }
    }

    val fontWeight = when (status) {
        ReadingStatus.FINISHED, ReadingStatus.PAUSED -> FontWeight.Medium
        ReadingStatus.READING, ReadingStatus.WANT, ReadingStatus.DROPPED -> FontWeight.Normal
    }

    val hasLeadingMark = status != ReadingStatus.READING || progress > 0.0

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(if (hasLeadingMark) 4.dp else 0.dp),
    ) {
        when (status) {
            ReadingStatus.READING -> {
                if (progress > 0.0) {
                    val clamped = progress.toFloat().coerceIn(0f, 1f)
                    val trackWidth = 22.dp
                    val trackHeight = 2.5.dp
                    val fillWidth = maxOf(trackHeight, trackWidth * clamped)
                    Box(
                        Modifier
                            .width(trackWidth)
                            .height(trackHeight)
                            .clip(CircleShape)
                            .background(YY.c.line),
                    ) {
                        Box(
                            Modifier
                                .width(fillWidth)
                                .fillMaxHeight()
                                .clip(CircleShape)
                                .background(glyphColor),
                        )
                    }
                }
            }
            ReadingStatus.FINISHED -> {
                Icon(Icons.check, null, tint = glyphColor, modifier = Modifier.size(10.dp))
            }
            ReadingStatus.WANT -> {
                Box(
                    Modifier
                        .size(7.5.dp)
                        .border(1.35.dp, glyphColor, CircleShape),
                )
            }
            ReadingStatus.PAUSED -> {
                Row(horizontalArrangement = Arrangement.spacedBy(1.8.dp)) {
                    Box(Modifier.width(1.8.dp).height(7.5.dp).clip(CircleShape).background(glyphColor))
                    Box(Modifier.width(1.8.dp).height(7.5.dp).clip(CircleShape).background(glyphColor))
                }
            }
            ReadingStatus.DROPPED -> {
                Canvas(Modifier.size(9.5.dp)) {
                    val strokePx = 1.25.dp.toPx()
                    val radius = (size.minDimension - strokePx) / 2f
                    drawCircle(
                        color = glyphColor,
                        radius = radius,
                        style = Stroke(width = strokePx),
                    )
                    val inset = size.minDimension * 0.24f
                    drawLine(
                        color = glyphColor,
                        start = Offset(inset, size.height - inset),
                        end = Offset(size.width - inset, inset),
                        strokeWidth = strokePx,
                        cap = StrokeCap.Round,
                    )
                }
            }
        }
        Text(
            label,
            fontSize = 11.sp,
            fontWeight = fontWeight,
            color = textColor,
            style = YY.tnum,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 长按: the book a size smaller with how far it is, then 接着读 · 从头听 · 标为读完, and
 *  编辑信息 · 加入合集 · 删除, as confirmed in the design. */
@Composable
private fun BookMenu(library: Library, book: BookSummary, shown: Boolean, dismiss: () -> Unit, onEdit: () -> Unit, onPick: () -> Unit) {
    var asking by remember { mutableStateOf<app.yuyue.me.Confirm?>(null) }
    app.yuyue.me.ConfirmHost(asking) { asking = null }
    DropdownMenu(shown, dismiss, containerColor = YY.c.card, shape = RoundedCornerShape(14.dp)) {
        BookPreview(book)
        HorizontalDivider(color = YY.c.line)
        val audio = book.format == BookFormat.AUDIO
        val resume = when {
            audio -> if (book.effectiveProgress > 0) t("接着听") else t("开始听")
            book.status == ReadingStatus.FINISHED -> t("重读")
            else -> if (book.effectiveProgress > 0) t("接着读") else t("开始读")
        }
        Item(resume, if (audio) Icons.headphones else Icons.book) { dismiss(); library.open(book, if (audio) Library.OpenIntent.Listen else null) }
        Item(t("从头听"), Icons.headphones) { dismiss(); library.open(book, Library.OpenIntent.ListenFromStart) }
        val finished = book.status == ReadingStatus.FINISHED
        Item(
            if (audio) (if (finished) t("标为未听完") else t("标为听完")) else if (finished) t("标为未读完") else t("标为读完"),
            if (finished) Icons.undo else Icons.check,
        ) { dismiss(); library.setFinished(book, !finished) }
        HorizontalDivider(color = YY.c.line)
        Item(t("编辑信息"), Icons.edit) { dismiss(); onEdit() }
        Item(t("加入合集"), Icons.inbox) { dismiss(); onPick() }
        Item(t("删除"), Icons.delete, danger = true) {
            dismiss()
            asking = app.yuyue.me.Confirm(t("删除《%@》？", book.title), t("书籍将移入「最近删除」，30 天内可在「我的 › 存储」中恢复。"), t("删除")) { library.delete(book) }
        }
    }
}

/** Menu rows as the Mac's white card: words on the left, the icon on the right. */
@Composable
fun Item(title: String, icon: ImageVector, danger: Boolean = false, onClick: () -> Unit) {
    val color = if (danger) YY.c.danger else YY.c.t1
    DropdownMenuItem(
        text = { Text(title, color = color, fontSize = 15.sp) },
        trailingIcon = { Icon(icon, null, tint = color, modifier = Modifier.size(20.dp)) },
        onClick = onClick,
    )
}

/** What floats up when a book is pressed: the cover a size smaller, the title, and how far —
 *  a thin line and how long is left, not a percentage. */
@Composable
fun BookPreview(book: BookSummary) {
    Row(Modifier.widthIn(max = 300.dp).padding(14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        BookCover(book, Modifier.width(44.dp))
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(book.title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = YY.c.t1, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false).alignByBaseline())
                book.author?.let { Text(it, fontSize = 12.sp, color = YY.c.t3, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 112.dp).alignByBaseline()) }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                if (book.effectiveProgress > 0 && book.status != ReadingStatus.FINISHED) {
                    ProgressLine(book.effectiveProgress, 2.5.dp, Modifier.weight(1f))
                }
                Text(book.remaining, fontSize = 12.sp, color = YY.c.t2, style = YY.tnum, maxLines = 1)
            }
        }
    }
}

@Composable
private fun SelectionBar(enabled: Boolean, collect: () -> Unit, finish: () -> Unit, delete: () -> Unit) {
    Row(
        Modifier.widthIn(max = 420.dp).fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 8.dp)
            .clip(CircleShape).background(YY.c.card).border(0.5.dp, YY.c.line, CircleShape).padding(horizontal = 8.dp),
    ) {
        BarButton(t("加入合集"), Icons.collection, enabled, Modifier.weight(1f), onClick = collect)
        BarButton(t("标为读完"), Icons.check, enabled, Modifier.weight(1f), onClick = finish)
        BarButton(t("删除"), Icons.delete, enabled, Modifier.weight(1f), danger = true, onClick = delete)
    }
}

@Composable
private fun BarButton(title: String, icon: ImageVector, enabled: Boolean, modifier: Modifier, danger: Boolean = false, onClick: () -> Unit) {
    val color = (if (danger) YY.c.danger else YY.c.t1).copy(alpha = if (enabled) 1f else 0.4f)
    Column(
        modifier.height(54.dp).clickable(enabled = enabled, onClick = onClick).padding(horizontal = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(icon, null, tint = color, modifier = Modifier.size(20.dp))
        Text(title, fontSize = 11.sp, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** 导入: from 文件, over Wi‑Fi, a 远程书库, or a folder to keep watching. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ImportSheet(watching: String?, dismiss: () -> Unit, files: () -> Unit, wifi: () -> Unit, remote: () -> Unit, watch: () -> Unit) {
    ModalBottomSheet(dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = YY.c.bg, dragHandle = { YYSheetDragHandle() }) {
        ImportChoices(watching, files, wifi, remote, watch)
    }
}

/** The rows inside [ImportSheet]. The snapshot draws these on a sheet-shaped plate; the system
 *  sheet chrome (the drag handle) is not part of it. */
@Composable
internal fun ImportChoices(watching: String?, files: () -> Unit, wifi: () -> Unit, remote: () -> Unit, watch: () -> Unit) {
    Column(Modifier.padding(horizontal = 16.dp).padding(bottom = 24.dp)) {
        Text(t("导入"), style = YY.font(14f, FontWeight.Bold), color = YY.c.t1, modifier = Modifier.padding(start = 4.dp, bottom = 12.dp))
        app.yuyue.design.YYGroup {
            row { app.yuyue.design.YYRow(t("从文件导入"), Icons.folder, t("本机或云盘里的"), chevron = true, onClick = files) }
            row { app.yuyue.design.YYRow(t("Wi‑Fi 传书"), Icons.wifi, t("用电脑浏览器传"), chevron = true, onClick = wifi) }
            row { app.yuyue.design.YYRow(t("远程书库"), Icons.server, "OPDS · WebDAV", chevron = true, onClick = remote) }
            row { app.yuyue.design.YYRow(t("自动导入文件夹"), Icons.folderGear, watching ?: t("未选择"), chevron = true, onClick = watch) }
        }
        app.yuyue.design.YYNote(t("按文件内容自动去重，重命名后也不会重复导入"))
    }
}
