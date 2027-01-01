package app.yuyue.library

import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.yuyue.t
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.yuyue_core.BookCollection
import uniffi.yuyue_core.BookFormat
import uniffi.yuyue_core.BookSummary
import uniffi.yuyue_core.CoreException
import uniffi.yuyue_core.Mark
import uniffi.yuyue_core.MarkRef
import uniffi.yuyue_core.MarkStyle
import uniffi.yuyue_core.Position
import uniffi.yuyue_core.YuyueCore
import java.io.File
import java.util.UUID

/** The app's handle on the core (one per process) and the shelf it shows, as on iPhone. */
class Library(private val context: Context) {
    val dataDir: File = File(context.filesDir, "Yuyue").apply { mkdirs() }
    val core: YuyueCore = YuyueCore.open(dataDir.path, deviceName(context), "android")
    val scope: CoroutineScope = MainScope()
    /** 导出's sending, which outlives the menu that starts it. */
    val noteSender by lazy { app.yuyue.notes.NoteSender(context, this) }

    var books by mutableStateOf<List<BookSummary>>(emptyList())
        private set
    var collections by mutableStateOf<List<BookCollection>>(emptyList())
        private set
    var importing by mutableIntStateOf(0)
        private set
    /** 出了点问题: shown once, over every tab. */
    data class Alert(val message: String, val title: String? = null)

    var currentAlert by mutableStateOf<Alert?>(null)
        private set
    var alert: String?
        get() = currentAlert?.message
        set(message) { currentAlert = message?.let { Alert(it) } }
    /** A synced book waiting for user confirmation before downloading over cellular data. */
    var pendingCellularDownload by mutableStateOf<BookSummary?>(null)
        private set
    /** The note at the bottom after deleting or importing, with its undo. */
    var toast by mutableStateOf<Toast?>(null)
        private set
    /** The book open over the tabs; opening one puts it here. */
    var presented by mutableStateOf<String?>(null)
    /** Book currently open directly in the 声剧 (Theatre) player from the Audiobook shelf. */
    var presentedTheatreBookId by mutableStateOf<String?>(null)
    /** Ready Theatre (声剧) episode counts per book, refreshed on reload and TheatreWorker updates. */
    var theatreReadyCounts by mutableStateOf<Map<String, Int>>(emptyMap())
        private set
    /** The book being read aloud, in whichever screen. */
    var listening by mutableStateOf<String?>(null)
    /** A book still being read aloud after its pages were closed (a ReaderModel): the 播放条
     *  over the tabs plays and pauses it, and opening the book again picks it up as it is. */
    var nowPlaying by mutableStateOf<Any?>(null)

    /** Keep shelf audio playing through navigation. Release it when another book claims playback. */
    internal fun stopOtherShelfPlayback(bookID: String) {
        when (val held = nowPlaying) {
            is app.yuyue.reader.ReaderModel -> if (held.bookID != bookID) {
                nowPlaying = null
                held.close()
            }
            is app.yuyue.speech.AudiobookPlayer -> if (held.bookID != bookID) {
                nowPlaying = null
                held.close()
            }
        }
    }

    /**
     * Starts or toggles playback for [bookID] headlessly in the background without opening
     * or bringing forward the reader screen (used by floating Desktop Book-Lyrics Play button).
     */
    fun playInBackground(bookID: String, ensurePlaying: Boolean = true): Boolean {
        when (val held = nowPlaying) {
            is app.yuyue.reader.ReaderModel -> if (held.bookID == bookID) {
                if (!ensurePlaying || !held.isPlaying) held.togglePlay()
                return true
            }
            is app.yuyue.speech.AudiobookPlayer -> if (held.bookID == bookID) {
                if (held.isPlaying) {
                    if (!ensurePlaying) held.pause()
                } else {
                    held.play()
                }
                return true
            }
        }
        val book = books.firstOrNull { it.id == bookID && it.available && !it.record && it.format != BookFormat.PODCAST }
            ?: return false
        return when (book.format) {
            BookFormat.AUDIO -> {
                stopOtherShelfPlayback(bookID)
                val audio = app.yuyue.speech.AudiobookPlayer(context, this, book)
                if (audio.recording == null) {
                    audio.close()
                    false
                } else {
                    nowPlaying = audio
                    audio.play()
                    true
                }
            }
            BookFormat.PDF -> false
            else -> {
                stopOtherShelfPlayback(bookID)
                val pager = app.yuyue.reader.ReaderPager(context, core, bookID)
                val model = app.yuyue.reader.ReaderModel(this, bookID, pager, context)
                if (model.detail == null || model.player == null) {
                    model.close()
                    false
                } else {
                    nowPlaying = model
                    model.playFromSavedOrCurrent()
                    true
                }
            }
        }
    }
    private val intents = mutableMapOf<String, OpenIntent>()
    val sync = app.yuyue.sync.Sync(context, core, this)
    val kosync = app.yuyue.sync.KosyncSync(core, this) {
        reload()
        sync.notifyExternalProgressChanged()
    }
    /** 远程书库 filled in under 书库来源. */
    val sources = RemoteSources()
    /** 听读书: 有声书 laid against their e-books. */
    val recordings by lazy { app.yuyue.speech.Recordings(context, this) }
    /** 边下边听: recordings coming from a share, going on where they were. */
    val shareStream by lazy { app.yuyue.speech.ShareStream(context, this).also { it.resume() } }
    /** 局域网传录音: Macs nearby offering recordings. */
    val recordingFetch by lazy { app.yuyue.speech.RecordingFetch(context, this).also { it.browse() } }
    /** 播客与书房电台: initialized lazily when first visited or synced so cold start stays instant. */
    private var _podcastHub: app.yuyue.podcast.PodcastHub? = null
    val hasPodcastHub: Boolean get() = _podcastHub != null
    val podcastHub: app.yuyue.podcast.PodcastHub
        get() = _podcastHub ?: app.yuyue.podcast.PodcastHub(context, this).also { _podcastHub = it }
    /** 监听一个文件夹. */
    val watched = WatchedFolder(context)
    /** A 数据快照 opened from another app, waiting to be looked at before it's brought back. */
    var openedSnapshot by mutableStateOf<Pair<File, uniffi.yuyue_core.SnapshotInfo>?>(null)
    /** Where a book stands chapter by chapter, loaded off the main thread and cached per-book so
     *  loading one book only recomposes that single card (O(1) instead of O(N²)). */
    private val chapterStates = mutableMapOf<String, MutableState<Pair<String, List<ChapterRow>>?>>()
    private val chapterLoadsInFlight = mutableSetOf<String>()
    /** Cached `BookDetail` map for global Search so switching tabs avoids rescanning the entire library. */
    @Volatile private var searchDetailCache: Pair<List<String>, Map<String, uniffi.yuyue_core.BookDetail?>>? = null
    /** Bumped when highlights change outside the book, so 笔记 loads again. */
    var notesVersion by mutableIntStateOf(0)
        private set
    private var toastJob: Job? = null
    var pendingRecording by mutableStateOf<PendingRecording?>(null)
    @Volatile
    private var cachedSettings: uniffi.yuyue_core.ReaderSettings? = null

    init {
        app.yuyue.speech.ClonedVoices.init(context)
        app.yuyue.speech.KokoroModel.init(context, core, dataDir)
        app.yuyue.speech.NeuTtsModel.init(context, dataDir)
        app.yuyue.speech.PokkaModel.init(context, dataDir)
        app.yuyue.speech.MiliModel.init(dataDir)
        reload()
        scope.launch {
            app.yuyue.speech.TheatreWorker.updated.collect { refreshTheatreCounts() }
        }
        // Deleted books can be put back for 30 days; after that their files go off the critical startup path.
        scope.launch(Dispatchers.IO) {
            delay(3000)
            runCatching { core.purgeDeleted(30L * 24 * 3600 * 1000) }
            runCatching { core.pruneSectionCache(50u, 300UL * 1024UL * 1024UL) }
        }
    }
    private val initCompleted = true

    fun cachedReaderSettings(): uniffi.yuyue_core.ReaderSettings? = cachedSettings

    fun updateCachedReaderSettings(settings: uniffi.yuyue_core.ReaderSettings) {
        cachedSettings = settings
    }

    fun reload() {
        try {
            books = core.books()
            collections = core.collections()
            refreshTheatreCounts()
            app.yuyue.reader.Papers.load(core)
            _podcastHub?.reload(eagerTranscript = false)
            app.yuyue.caption.CaptionManager.syncCatalog(books, collections)
        } catch (e: Exception) {
            alert = message(e)
        }
    }

    /** Off-main-thread reload used after imports so large EPUBs do not stall the UI thread. */
    suspend fun reloadAsync() {
        try {
            val (nextBooks, nextCollections) = withContext(Dispatchers.IO) {
                val b = core.books()
                val c = core.collections()
                app.yuyue.reader.Papers.load(core)
                b to c
            }
            withContext(Dispatchers.Main) {
                books = nextBooks
                collections = nextCollections
                refreshTheatreCounts()
                _podcastHub?.reload(eagerTranscript = false)
                app.yuyue.caption.CaptionManager.syncCatalog(books, collections)
            }
        } catch (e: Exception) {
            withContext(Dispatchers.Main) { alert = message(e) }
        }
    }

    fun refreshTheatreCounts() {
        val currentBooks = books
        scope.launch {
            val counts = withContext(Dispatchers.IO) {
                val out = HashMap<String, Int>()
                for (b in currentBooks) {
                    val eps = runCatching { core.theatreListEpisodes(b.id) }.getOrDefault(emptyList())
                    val ready = eps.count { it.status == uniffi.yuyue_core.TheatreStatus.READY }
                    if (ready > 0) out[b.id] = ready
                }
                out
            }
            if (theatreReadyCounts != counts) theatreReadyCounts = counts
        }
    }

    fun theatreReadyCount(book: BookSummary): Int = theatreReadyCounts[book.id] ?: 0

    fun theatreBusyProgress(book: BookSummary): Float? = app.yuyue.speech.TheatreWorker.busyProgress(book.id)

    fun hasTheatre(book: BookSummary): Boolean =
        theatreReadyCount(book) > 0 || theatreBusyProgress(book) != null

    /** 有声: an 有声书 of its own, a narrator's recording, or generated/generating 声剧. */
    fun hasAudio(book: BookSummary): Boolean =
        book.format == BookFormat.AUDIO || recordings.audioFor(book.id) != null || hasTheatre(book)

    fun shelfNote(book: BookSummary): String {
        if (book.available && book.format != BookFormat.AUDIO) {
            if (theatreBusyProgress(book) != null) return t("声剧 · 生成中")
            val ready = theatreReadyCount(book)
            if (ready > 0) return t("声剧 · 已生成 %lld 章", ready.toLong())
        }
        return book.shelfNote
    }

    // MARK: Opening

    sealed interface OpenIntent {
        data object Listen : OpenIntent
        data object ListenFromStart : OpenIntent
        /** From 笔记 or 搜索: open at this place, optionally highlighting a search hit. */
        data class At(val position: Position, val query: String? = null, val hit: uniffi.yuyue_core.SearchHit? = null) : OpenIntent
        /** From 搜索 · 问: open with 书伴 and this question. */
        data class Ask(val question: String) : OpenIntent
    }

    fun open(book: BookSummary, intent: OpenIntent? = null) {
        if (!book.available) {
            if (!sync.on) {
                note(Toast.Icon.Download, t("《%@》在别的设备上", book.title), t("将同一文件导入本机后，进度和笔记会自动衔接"))
                return
            }
            if (book.id in sync.downloadingBooks) return
            if (sync.needsCellularConfirm()) {
                pendingCellularDownload = book
            } else {
                downloadBookFromSync(book)
            }
            return
        }
        if (intent != null) intents[book.id] = intent else intents.remove(book.id)
        presented = book.id
    }

    fun confirmCellularDownload() {
        val book = pendingCellularDownload ?: return
        pendingCellularDownload = null
        downloadBookFromSync(book)
    }

    fun dismissCellularDownload() {
        pendingCellularDownload = null
    }

    private fun downloadBookFromSync(book: BookSummary) {
        sync.downloadBook(book) { result ->
            when (result) {
                app.yuyue.sync.Sync.BookDownloadResult.Downloaded ->
                    note(Toast.Icon.Check, t("已下载《%@》", book.title), t("点一下即可打开"))
                app.yuyue.sync.Sync.BookDownloadResult.NotFoundOnRemote ->
                    note(Toast.Icon.Download, t("网盘里还没有《%@》的文件", book.title), t("请先在有这本书的设备上开启「书籍文件」同步，或手动导入文件"))
                is app.yuyue.sync.Sync.BookDownloadResult.Failed ->
                    note(Toast.Icon.Error, t("下载《%@》失败", book.title), result.message)
                app.yuyue.sync.Sync.BookDownloadResult.AlreadyDownloading,
                app.yuyue.sync.Sync.BookDownloadResult.NotConfigured -> Unit
            }
        }
    }

    fun open(bookID: String, at: Position, query: String? = null, hit: uniffi.yuyue_core.SearchHit? = null) {
        intents[bookID] = OpenIntent.At(at, query, hit)
        presented = bookID
    }

    fun ask(question: String, bookID: String) {
        intents[bookID] = OpenIntent.Ask(question)
        presented = bookID
    }

    fun takeIntent(bookID: String): OpenIntent? = intents.remove(bookID)

    // MARK: Organising

    fun setFinished(book: BookSummary, finished: Boolean) {
        val prev = book.status
        val target = if (finished) uniffi.yuyue_core.ReadingStatus.FINISHED else uniffi.yuyue_core.ReadingStatus.READING
        if (prev == target) return
        run { core.setFinished(book.id, finished) }
        showStatusToast(book, target, prev)
    }

    // 书的记录: 在读 · 想读 · 读过 · 搁置 · 弃读, a score, a line, tags, and how far a paper book has got.

    /** The books on the shelf: files here, not ones kept only as a record. */
    val shelfBooks: List<BookSummary> get() = books.filter { it.format != uniffi.yuyue_core.BookFormat.PODCAST && !it.record }
    /** 进度's: every book kept, files or record. */
    val keptBooks: List<BookSummary> get() = books.filter { it.format != uniffi.yuyue_core.BookFormat.PODCAST }

    fun book(id: String): BookSummary? = books.firstOrNull { it.id == id }
    fun setStatus(book: BookSummary, status: uniffi.yuyue_core.ReadingStatus) {
        val prev = book.status
        if (prev == status) return
        run { core.setStatus(book.id, status) }
        showStatusToast(book, status, prev)
    }

    private fun showStatusToast(
        book: BookSummary,
        status: uniffi.yuyue_core.ReadingStatus,
        previous: uniffi.yuyue_core.ReadingStatus,
    ) {
        val id = book.id
        show(Toast(Toast.Icon.Check, t("已标为「%@」", status.title), book.title) {
            run {
                when {
                    previous == uniffi.yuyue_core.ReadingStatus.FINISHED -> core.setFinished(id, true)
                    status == uniffi.yuyue_core.ReadingStatus.FINISHED && previous == uniffi.yuyue_core.ReadingStatus.READING -> core.setFinished(id, false)
                    else -> core.setStatus(id, previous)
                }
            }
        })
    }
    fun setRating(book: BookSummary, rating: Int?) = run { core.setRating(book.id, rating?.toUByte()) }
    fun setComment(book: BookSummary, comment: String) = run { core.setComment(book.id, comment.ifEmpty { null }) }
    fun setTag(book: BookSummary, tag: String, on: Boolean) = run { core.setTag(book.id, tag, on) }
    /** 只删文件，留下记录. */
    fun keepRecordOnly(book: BookSummary) = run { core.keepRecordOnly(book.id) }

    fun chapters(book: BookSummary): List<ChapterRow> {
        if (!book.available || book.record || book.format == uniffi.yuyue_core.BookFormat.AUDIO || book.format == uniffi.yuyue_core.BookFormat.PODCAST) return emptyList()
        val slot = chapterStates.getOrPut(book.id) { mutableStateOf(null) }
        val current = slot.value
        // Revisiting the same page can still advance chapter history.
        val key = "${book.id}#${book.progress}#${book.furthestProgress}#${book.openedAt}"
        if (current != null && current.first == key) return current.second
        val staleRows = current?.second.orEmpty()
        if (chapterLoadsInFlight.add(key)) {
            scope.launch(Dispatchers.IO) {
                val detail = runCatching { core.book(book.id) }.getOrNull()
                val rows = if (detail != null) {
                    Chapters.rows(
                        detail, runCatching { core.latestProgress(book.id) }.getOrNull()?.position,
                        runCatching { core.furthestSection(book.id) }.getOrDefault(0u),
                        furthestProgress = book.furthestProgress,
                    )
                } else {
                    emptyList()
                }
                withContext(Dispatchers.Main) {
                    chapterLoadsInFlight.remove(key)
                    slot.value = key to rows
                }
            }
        }
        return staleRows
    }

    suspend fun loadSearchDetails(books: List<BookSummary>): Map<String, uniffi.yuyue_core.BookDetail?> {
        val ids = books.map { it.id }
        searchDetailCache?.let { (cachedIds, map) -> if (cachedIds == ids) return map }
        val loaded = withContext(Dispatchers.IO) {
            ids.associateWith { id -> runCatching { core.book(id) }.getOrNull() }
        }
        searchDetailCache = ids to loaded
        return loaded
    }

    /** How long it has been read and listened to, in minutes. */
    fun timeSpent(book: BookSummary): Pair<Int, Int> {
        val times = runCatching { core.sectionTimes(book.id) }.getOrDefault(emptyList())
        return times.sumOf { it.readSeconds.toInt() } / 60 to times.sumOf { it.listenSeconds.toInt() } / 60
    }

    fun setBook(book: String, collection: String, inside: Boolean) = run { core.setInCollection(collection, book, inside) }

    fun setBooks(books: Collection<String>, collection: String, inside: Boolean) {
        val ids = books.distinct()
        if (ids.isEmpty()) return
        run { for (book in ids) core.setInCollection(collection, book, inside) }
    }

    fun createCollection(name: String, book: String? = null): String? {
        var id: String? = null
        run { id = core.createCollection(name, null, book).id }
        return id
    }

    fun createCollection(name: String, books: Collection<String>): String? {
        val ids = books.distinct()
        var id: String? = null
        run {
            val created = core.createCollection(name, null, ids.firstOrNull()).id
            for (book in ids.drop(1)) core.setInCollection(created, book, true)
            id = created
        }
        return id
    }

    fun renameCollection(id: String, name: String) = run { core.renameCollection(id, name) }
    /** 换图标: null goes back to the icon its name brings. */
    fun setCollectionIcon(id: String, icon: String?) = run { core.setCollectionIcon(id, icon) }

    fun deleteCollection(c: BookCollection) {
        run { core.deleteCollection(c.id) }
        show(Toast(Toast.Icon.Delete, t("已删除合集「%@」", c.name), t("里面的书都还在"), danger = true) { run { core.restoreCollection(c.id) } })
    }

    fun reorderCollections(ids: List<String>) = run { core.reorderCollections(ids) }

    fun editInfo(book: BookSummary, title: String, authors: List<String>) = run { core.editBookInfo(book.id, title, authors) }

    fun setCover(book: BookSummary, jpeg: ByteArray) = run { core.setCover(book.id, jpeg) }

    /** Deletes straight away; the note at the bottom can put it back. */
    fun delete(book: BookSummary) {
        val linked = runCatching { core.isLinkedBook(book.id) }.getOrDefault(false)
        run { core.deleteBook(book.id) }
        val detail = if (linked) t("原文件不会被删除，笔记和进度均已保留") else t("笔记和进度均已保留")
        show(Toast(Toast.Icon.Delete, t("已删除《%@》", book.title), detail, danger = true) { run { core.restoreBook(book.id) } })
    }

    fun restoreBook(id: String) = run { core.restoreBook(id) }

    /** Deletes a selection in one batch; Undo restores every deleted book. */
    fun deleteAll(books: List<BookSummary>) {
        if (books.isEmpty()) return
        if (books.size == 1) { delete(books[0]); return }
        val ids = books.map { it.id }
        run { for (id in ids) core.deleteBook(id) }
        show(Toast(Toast.Icon.Delete, t("已删除 %lld 本书", books.size), t("笔记和进度均已保留"), danger = true) {
            run { for (id in ids) core.restoreBook(id) }
        })
    }

    /** Deletes highlights outside the book (笔记), with 撤销. Each is (book, mark). */
    fun deleteMarks(marks: List<Pair<String, Mark>>) {
        if (marks.isEmpty()) return
        val refs = marks.map { (book, mark) -> MarkRef(book, mark.id) }
        try {
            core.deleteMarks(refs)
        } catch (e: Exception) {
            alert = message(e)
        }
        notesChanged()
        val one = marks.singleOrNull()?.second
        val thoughts = marks.count { it.second.note != null }
        val detail = one?.let { if (it.note == null) "“${it.text.take(16)}”" else t("关联想法已一并删除") }
            ?: if (thoughts > 0) t("其中包含 %lld 条想法", thoughts) else t("%lld 条划线", marks.size)
        show(Toast(Toast.Icon.Highlight, if (one == null) t("已删除 %lld 条", marks.size) else t("已删除划线"), detail, danger = true) {
            runCatching { core.restoreMarks(refs) }
            notesChanged()
        })
    }

    /** Changes style for multiple marks in one atomic transaction, with 撤销. */
    fun setMarksStyle(marks: List<Pair<String, Mark>>, style: MarkStyle) {
        if (marks.isEmpty()) return
        val refs = marks.map { (book, mark) -> MarkRef(book, mark.id) }
        val previous = marks.map { (book, mark) -> Triple(book, mark.id, mark.style) }
        try {
            core.setMarksStyle(refs, style)
        } catch (e: Exception) {
            alert = message(e)
        }
        notesChanged()
        show(Toast(Toast.Icon.Highlight, t("已更改 %lld 条样式", marks.size), "") {
            for ((oldStyle, items) in previous.groupBy { it.third }) {
                val oldRefs = items.map { MarkRef(it.first, it.second) }
                runCatching { core.setMarksStyle(oldRefs, oldStyle) }
            }
            notesChanged()
        })
    }

    fun setNote(note: String?, book: String, mark: Mark) {
        try {
            core.setMarkNote(book, mark.id, note)
        } catch (e: Exception) {
            alert = message(e)
        }
        notesChanged()
    }

    fun notesChanged() {
        notesVersion++
    }

    /** Takes a word out of the 生词本, with 撤销. */
    fun deleteWord(word: String) {
        try {
            core.deleteWord(word)
        } catch (e: Exception) {
            alert = message(e)
            return
        }
        notesChanged()
        show(Toast(Toast.Icon.Delete, t("已删除“%@”", word), t("已移出生词本"), danger = true) {
            runCatching { core.restoreWord(word) }
            notesChanged()
        })
    }

    private inline fun run(change: () -> Unit) {
        try {
            change()
        } catch (e: Exception) {
            alert = message(e)
        }
        reload()
    }

    // MARK: The note at the bottom

    data class Toast(
        val icon: Icon,
        val title: String,
        val detail: String,
        val danger: Boolean = false,
        val id: String = UUID.randomUUID().toString(),
        val undo: (() -> Unit)? = null,
    ) {
        enum class Icon { Delete, Highlight, Add, Folder, Download, Check, Share, Error }

        /** Until it goes: a banner counts its seconds, shows the tick, then rises away. */
        val lifetime: Long
            get() = when {
                undo != null -> UNDO_MS + UNDO_SETTLE_MS + 400
                detail.isNotBlank() -> TOAST_DETAIL_MS
                else -> TOAST_MS
            }
    }

    fun note(icon: Toast.Icon, title: String, detail: String) = show(Toast(icon, title, detail))

    fun show(t: Toast) {
        toast = t
        toastJob?.cancel()
        toastJob = scope.launch {
            delay(t.lifetime)
            if (toast?.id == t.id) toast = null
        }
    }

    fun undo() {
        val t = toast ?: return
        toast = null
        t.undo?.invoke()
    }

    // MARK: Importing

    /** Imports the files the system picker or another app handed over, into the collection when given. */
    fun importUris(uris: List<Uri>, collection: String? = null, folder: String? = null, source: String = "other") {
        if (uris.isEmpty()) return
        importUrisJob(uris, collection, folder, source = source)
    }

    internal fun importUrisJob(
        uris: List<Uri>,
        collection: String? = null,
        folder: String? = null,
        treeUri: Uri? = null,
        linkSource: Boolean = false,
        source: String = "other",
        onHandled: ((Uri) -> Unit)? = null,
    ): Job = scope.launch {
        importing++
        val failures = mutableListOf<String>()
        val imported = mutableListOf<BookSummary>()
        val importNotices = mutableListOf<String>()
        var alreadyExisted = 0
        var hasArchiveBooks = false
        // Sound files picked together are one 有声书; an M4B is one on its own.
        val named = withContext(Dispatchers.IO) { uris.map { it to displayName(it) } }
        val (sounds, files) = named.partition { AudioImporter.isAudio(it.second) }
        val (m4b, loose) = sounds.partition { it.second.endsWith(".m4b", ignoreCase = true) }
        val zippedRecordings = mutableListOf<PendingRecording>()

        suspend fun addBook(name: String, had: MutableSet<String>, read: () -> BookSummary): Boolean {
            return try {
                val (book, notice, addedNew) = withContext(Dispatchers.IO) {
                    val b = read()
                    val n = core.takeImportNotice(b.id)?.takeIf { it.isNotBlank() }
                    val isNew = had.add(b.id)
                    if (isNew && collection != null) {
                        runCatching { core.setInCollection(collection, b.id, true) }
                    }
                    Triple(b, n, isNew)
                }
                if (notice != null && notice !in importNotices) importNotices += notice
                if (addedNew) {
                    imported += book
                    app.yuyue.analytics.AirTraffic.trackBookImported(
                        app.yuyue.analytics.AirTraffic.resolveBookFormat(book.format, name),
                        source,
                    )
                } else {
                    alreadyExisted++
                }
                true
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                failures += t("%@：%@", name, message(e))
                false
            }
        }

        try {
            for ((uri, name) in files) {
                val had = books.filter { it.available }.mapTo(mutableSetOf()) { it.id }
                if (name.endsWith(".zip", ignoreCase = true)) {
                    val scratch = File(context.cacheDir, "import-${UUID.randomUUID()}")
                    var keepRecording = false
                    try {
                        val zip = File(scratch, "archive.zip")
                        val copyZipToScratch: () -> Unit = {
                            scratch.mkdirs()
                            context.contentResolver.openInputStream(uri)?.use { input ->
                                zip.outputStream().use { input.copyTo(it) }
                            } ?: throw CoreException.NotFound(name)
                        }
                        if (linkSource) {
                            val inspected = withContext(Dispatchers.IO) {
                                copyZipToScratch()
                                core.inspectBookArchive(zip.path)
                            }
                            if (inspected.hasAudio) {
                                val pending = withContext(Dispatchers.IO) { unzipRecording(zip, scratch, name, source) }
                                if (pending != null) {
                                    keepRecording = true
                                    zippedRecordings += pending
                                    onHandled?.invoke(uri)
                                    continue
                                }
                            }
                            if (inspected.entries.isNotEmpty() || inspected.failures.isNotEmpty()) {
                                hasArchiveBooks = true
                                var handled = false
                                failures += inspected.failures.map { t("%@：%@", it.name, it.reason) }
                                for (entry in inspected.entries) {
                                    if (addBook(entry.name, had) { linkZipEntryFromScratch(zip, uri, entry, scratch) }) {
                                        handled = true
                                    }
                                }
                                reload()
                                if (handled) onHandled?.invoke(uri)
                                continue
                            }
                        } else {
                            val archive = withContext(Dispatchers.IO) {
                                copyZipToScratch()
                                core.unzipBooks(zip.path, File(scratch, "books").path)
                            }
                            if (archive.hasAudio) {
                                val pending = withContext(Dispatchers.IO) { unzipRecording(zip, scratch, name, source) }
                                if (pending != null) {
                                    keepRecording = true
                                    zippedRecordings += pending
                                    onHandled?.invoke(uri)
                                    continue
                                }
                            }
                            if (archive.files.isNotEmpty() || archive.failures.isNotEmpty()) {
                                hasArchiveBooks = true
                                var handled = false
                                failures += archive.failures.map { t("%@：%@", it.name, it.reason) }
                                for (path in archive.files) {
                                    if (addBook(File(path).name, had) { importPath(path) }) handled = true
                                }
                                reload()
                                if (handled) onHandled?.invoke(uri)
                                continue
                            }
                        }
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        failures += t("%@：%@", name, message(e))
                        continue
                    } finally {
                        if (!keepRecording) scratch.deleteRecursively()
                    }
                }
                if (name.endsWith(".yuyue", ignoreCase = true)) {
                    try {
                        val snapshot = withContext(Dispatchers.IO) { app.yuyue.me.copyIn(uri)?.let { it to core.readSnapshot(it.path) } }
                        openedSnapshot = snapshot
                        if (snapshot != null) onHandled?.invoke(uri)
                    } catch (e: kotlinx.coroutines.CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        failures += t("%@：%@", name, message(e))
                    }
                    continue
                }
                if (addBook(name, had) { if (linkSource) linkOneExternal(uri, name, treeUri) else importOne(uri, name, treeUri) }) onHandled?.invoke(uri)
                reloadAsync()
            }
        } finally {
            importing--
        }
        val existingSummary = if (hasArchiveBooks && alreadyExisted > 0) t("已存在 %lld 本", alreadyExisted) else null
        when {
            failures.isNotEmpty() -> {
                if (existingSummary != null) failures.add(0, existingSummary)
                if (hasArchiveBooks && imported.isNotEmpty()) failures.add(0, t("已导入 %lld 本书", imported.size))
                currentAlert = Alert(failures.joinToString("\n"), t("无法导入"))
            }
            imported.isNotEmpty() -> {
                val first = imported[0]
                val title = when {
                    folder != null -> t("导入了 %lld 本", imported.size)
                    imported.size == 1 -> t("已导入《%@》", first.title)
                    else -> t("已导入 %lld 本书", imported.size)
                }
                val detail = importNotices.firstOrNull() ?: existingSummary ?: folder?.let { t("来自“%@”文件夹", it) } ?: t("在书架最前面")
                show(Toast(if (folder != null) Toast.Icon.Folder else Toast.Icon.Add, title, detail) {
                    for (b in imported) runCatching { core.deleteBook(b.id) }
                    reload()
                })
            }
            importNotices.isNotEmpty() -> note(Toast.Icon.Check, importNotices.first(), "")
            alreadyExisted > 0 -> note(Toast.Icon.Check, existingSummary ?: t("书库中已存在此书，已自动跳过"), "")
        }
        // Recordings after the books: their sheet waits on the reader, and the books
        // shouldn't wait on it.
        val recordingFailures = mutableListOf<String>()
        for (recording in m4b.map { listOf(it) } + listOfNotNull(loose.takeIf { it.isNotEmpty() })) {
            importing++
            val pending = try {
                withContext(Dispatchers.IO) { readRecording(recording, source) }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                recordingFailures += t("%@：%@", recording.first().second, message(e))
                null
            } finally {
                importing--
            }
            if (pending != null) {
                // Import straight onto the shelf just like EPUB/PDF/TXT — no blocking confirmation modal.
                // Title, author, cover, chapter names, and e-book pairing remain editable anytime after import.
                finishRecording(pending)
            }
        }
        for (pending in zippedRecordings) {
            finishRecording(pending)
        }
        if (recordingFailures.isNotEmpty()) {
            val messages = (listOfNotNull(alert) + recordingFailures).joinToString("\n")
            currentAlert = Alert(messages, t("无法导入"))
        }
    }

    /** A recording read and waiting on 导入有声书: its name, author, cover
     *  and the order of its files can be changed before it goes onto the shelf. Its files sit in
     *  `scratch` till then. */
    data class PendingRecording(
        val audio: uniffi.yuyue_core.AudioImport,
        val scratch: File,
        val names: List<String>,
        val source: String = "other",
    )

    /** A recording's files copied next to the library and read. */
    private fun readRecording(files: List<Pair<Uri, String>>, source: String = "other"): PendingRecording {
        val tmp = File(context.cacheDir, "import-${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val copied = files.map { (uri, name) ->
                File(tmp, name.replace('/', '-')).also { f ->
                    context.contentResolver.openInputStream(uri)?.use { input -> f.outputStream().use { input.copyTo(it) } } ?: throw CoreException.NotFound(name)
                }
            }
            val audio = AudioImporter.read(core, copied, null)
            return PendingRecording(audio, tmp, audio.files.map { File(it.path).name }, source)
        } catch (e: Exception) {
            tmp.deleteRecursively()
            throw e
        }
    }

    /** A ZIP's sound files are read as one recording named for the ZIP. */
    private fun unzipRecording(zip: File, scratch: File, name: String, source: String): PendingRecording? {
        val files = core.audiobookUnzip(zip.path, File(scratch, "recording").path).map(::File)
        zip.delete()
        if (files.isEmpty()) return null
        val audio = AudioImporter.read(core, files, name.substringBeforeLast('.'))
        return PendingRecording(audio, scratch, audio.files.map { File(it.path).name }, source)
    }

    /** 完成 on 导入有声书: onto the shelf as a book of its own. */
    fun finishRecording(p: PendingRecording) {
        pendingRecording = null
        scope.launch {
            val had = books.filter { it.available }.map { it.id }.toSet()
            try {
                val book = withContext(Dispatchers.IO) { core.importAudiobook(p.audio) }
                reload()
                if (book.id !in had) {
                    app.yuyue.analytics.AirTraffic.trackBookImported(
                        app.yuyue.analytics.AirTraffic.resolveBookFormat(book.format),
                        p.source,
                    )
                    show(Toast(Toast.Icon.Add, t("已导入《%@》", book.title), t("在书架最前面")) {
                        runCatching { core.deleteBook(book.id) }
                        reload()
                    })
                }
            } catch (e: Exception) {
                alert = message(e)
            } finally {
                withContext(Dispatchers.IO) { p.scratch.deleteRecursively() }
            }
        }
    }

    fun cancelRecording() {
        pendingRecording?.scratch?.deleteRecursively()
        pendingRecording = null
    }

    /** Consumes any one-shot core import notice (e.g. legacy TXT Markdown coexistence) and shows a toast. */
    fun consumeImportNotice(bookId: String) {
        core.takeImportNotice(bookId)?.takeIf { it.isNotBlank() }?.let { msg ->
            note(Toast.Icon.Check, msg, "")
        }
    }

    /** Ensures an SAF-linked book is materialized into the bounded LRU cache when core needs its original bytes. */
    fun prepareExternalBook(bookID: String, skipPrune: Boolean = false): File? =
        ExternalSourceCache.ensureMaterialized(context, core, bookID, skipPrune = skipPrune)

    /**
     * Materializes all live SAF-linked books without mid-batch LRU eviction before a full snapshot
     * that includes book files, grouping ZIP-linked books by archive URI so each SAF ZIP is
     * streamed once instead of once per book. Call [ExternalSourceCache.endBatch] in `finally`.
     */
    fun prepareExternalBooksForSnapshot(): Pair<List<String>, File?> {
        val missing = mutableListOf<String>()
        var cacheDir: File? = null
        val live = runCatching { core.books() }.getOrDefault(emptyList()).filter { it.available && !it.record }
        val directBooks = mutableListOf<BookSummary>()
        val zipGroups = LinkedHashMap<String, MutableList<Pair<BookSummary, String>>>()

        for (book in live) {
            val ext = runCatching { core.externalSource(book.id) }.getOrNull() ?: continue
            val entry = ext.entry
            if (entry == null) {
                directBooks += book
            } else {
                zipGroups.getOrPut(ext.uri) { mutableListOf() } += book to entry
            }
        }

        for (book in directBooks) {
            val materialized = ExternalSourceCache.ensureMaterialized(context, core, book.id, skipPrune = true)
            if (materialized != null) cacheDir = materialized.parentFile else missing += book.title
        }
        for ((uri, group) in zipGroups) {
            val materialized = ExternalSourceCache.ensureZipBatchMaterialized(
                context,
                core,
                uri,
                group.map { (b, entry) -> b.id to entry },
            )
            for ((book, _) in group) {
                val file = materialized[book.id]
                if (file != null) cacheDir = file.parentFile else missing += book.title
            }
        }
        return missing to cacheDir
    }

    /** Links a single book inside a watched SAF folder without storing `original.*` inside the library.
     *  PDFs are validated and hashed by streaming directly from SAF (zero disk copy). */
    private fun linkOneExternal(uri: Uri, name: String, treeUri: Uri?): BookSummary {
        val safeName = name.replace('/', '-')
        if (safeName.endsWith(".pdf", ignoreCase = true)) {
            val id = ExternalSourceCache.hashUri(context, uri, requirePdfMagic = true)
            val stem = safeName.substringBeforeLast('.', safeName)
            val book = core.linkExternalPdf(id, stem, uri.toString(), null)
            return enrichPdfOrDelete(book) {
                val pfd = context.contentResolver.openFileDescriptor(uri, "r")
                    ?: throw CoreException.NotFound(name)
                PdfInfoReader.read(pfd)
            }
        }
        val tmp = File(context.cacheDir, "link-${UUID.randomUUID()}").apply { mkdirs() }
        try {
            val isMd = safeName.endsWith(".md", ignoreCase = true) || safeName.endsWith(".markdown", ignoreCase = true)
            if (isMd && treeUri != null) {
                val staged = stageMarkdownFromTree(uri, safeName, treeUri, tmp)
                if (staged != null) {
                    return core.linkExternalBook(staged.path, uri.toString(), null, tmp.path)
                }
            }
            val file = File(tmp, safeName)
            context.contentResolver.openInputStream(uri)?.use { input -> file.outputStream().use { input.copyTo(it) } }
                ?: throw CoreException.NotFound(name)
            return linkExternalStaged(file, uri.toString(), null, null)
        } finally {
            tmp.deleteRecursively()
        }
    }

    /** Links a single entry inside a watched SAF ZIP archive without keeping `original.*` in the library. */
    private fun linkZipEntryFromScratch(
        zipFile: File,
        archiveUri: Uri,
        entry: uniffi.yuyue_core.BookArchiveEntry,
        scratchRoot: File,
    ): BookSummary {
        val entryDir = File(scratchRoot, "entry-${entry.index}").apply { mkdirs() }
        val staged = File(entryDir, entry.name)
        try {
            if (!ExternalSourceCache.extractZipEntryFromFile(zipFile, entry.entry, staged) || !staged.isFile) {
                throw CoreException.BadBook("unreadable")
            }
            return linkExternalStaged(staged, archiveUri.toString(), entry.entry, null)
        } finally {
            entryDir.deleteRecursively()
        }
    }

    private fun linkExternalStaged(
        staged: File,
        externalUri: String,
        externalEntry: String?,
        resourceDir: String?,
    ): BookSummary {
        val book = core.linkExternalBook(staged.path, externalUri, externalEntry, resourceDir)
        if (book.format == BookFormat.PDF) {
            return enrichPdfOrDelete(book) { PdfInfoReader.read(staged) }
        }
        return book
    }

    private inline fun enrichPdfOrDelete(
        book: BookSummary,
        readInfo: () -> uniffi.yuyue_core.PdfInfo,
    ): BookSummary {
        if (book.readMinutes != 0u) return book
        return try {
            core.setPdfInfo(book.id, readInfo())
        } catch (e: Exception) {
            runCatching { core.deleteBook(book.id) }
            throw e
        }
    }

    /** Copies the picked file next to the library (the core reads paths) and imports it.
     *  When `treeUri` is non-null (an explicitly authorized watched folder) and the file is Markdown,
     *  also stages relative raster images inside that folder so `importBookInDir` can embed them safely. */
    private fun importOne(uri: Uri, name: String, treeUri: Uri? = null): BookSummary {
        val tmp = File(context.cacheDir, "import-${UUID.randomUUID()}").apply { mkdirs() }
        val safeName = name.replace('/', '-')
        try {
            val isMd = safeName.endsWith(".md", ignoreCase = true) || safeName.endsWith(".markdown", ignoreCase = true)
            if (isMd && treeUri != null) {
                val staged = stageMarkdownFromTree(uri, safeName, treeUri, tmp)
                if (staged != null) {
                    return importPath(staged.path, resourceDir = tmp.path)
                }
            }
            val file = File(tmp, safeName)
            context.contentResolver.openInputStream(uri)?.use { input -> file.outputStream().use { input.copyTo(it) } }
                ?: throw CoreException.NotFound(name)
            return importPath(file.path)
        } finally {
            tmp.deleteRecursively()
        }
    }

    private fun stageMarkdownFromTree(targetUri: Uri, fallbackName: String, treeUri: Uri, outRoot: File): File? {
        val root = androidx.documentfile.provider.DocumentFile.fromTreeUri(context, treeUri) ?: return null
        val imageExts = setOf("png", "jpg", "jpeg", "webp")
        val maxSingleBytes = 10L * 1024L * 1024L
        val maxTotalBytes = 50L * 1024L * 1024L
        var totalBytes = 0L
        var targetFile: File? = null

        fun walk(dir: androidx.documentfile.provider.DocumentFile, relDir: File, depth: Int) {
            if (depth > 5) return
            for (entry in dir.listFiles()) {
                val n = entry.name ?: continue
                if (n.startsWith(".") || n.contains('/') || n.contains('\\')) continue
                if (entry.isDirectory) {
                    walk(entry, File(relDir, n), depth + 1)
                    continue
                }
                if (entry.uri == targetUri) {
                    val dest = File(relDir, n)
                    dest.parentFile?.mkdirs()
                    context.contentResolver.openInputStream(entry.uri)?.use { input ->
                        dest.outputStream().use { input.copyTo(it) }
                    }
                    targetFile = dest
                    continue
                }
                val ext = n.substringAfterLast('.', "").lowercase()
                if (ext !in imageExts) continue
                val size = entry.length()
                if (size <= 0L || size > maxSingleBytes || totalBytes + size > maxTotalBytes) continue
                val dest = File(relDir, n)
                dest.parentFile?.mkdirs()
                runCatching {
                    context.contentResolver.openInputStream(entry.uri)?.use { input ->
                        dest.outputStream().use { input.copyTo(it) }
                    }
                    totalBytes += dest.length()
                }
            }
        }

        walk(root, outRoot, 0)
        if (targetFile == null) {
            val dest = File(outRoot, fallbackName)
            context.contentResolver.openInputStream(targetUri)?.use { input ->
                dest.outputStream().use { input.copyTo(it) }
            } ?: return null
            targetFile = dest
        }
        return targetFile
    }

    /** A file already on disk (Wi‑Fi 传书, 远程书库, a watched folder): into the library, or why not. */
    fun importPath(
        path: String,
        title: String? = null,
        author: String? = null,
        cover: ByteArray? = null,
        resourceDir: String? = null,
    ): BookSummary {
        val file = File(path)
        val stem = file.nameWithoutExtension
        val cleanTitle = title?.trim()?.takeIf { it.isNotEmpty() }
        val cleanAuthors = author?.split('、', ',', '，', ';', '；', '/')
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            .orEmpty()
        if (AudioImporter.isAudio(file.name)) {
            var audio = AudioImporter.read(core, listOf(file), null)
            if (cleanTitle != null && (audio.title.isBlank() || audio.title == stem)) {
                audio = audio.copy(title = cleanTitle)
            }
            if (audio.authors.isEmpty() && cleanAuthors.isNotEmpty()) {
                audio = audio.copy(authors = cleanAuthors)
            }
            if (audio.cover == null && cover != null) {
                audio = audio.copy(cover = cover)
            }
            return core.importAudiobook(audio)
        }
        var book = if (resourceDir != null) core.importBookInDir(path, resourceDir) else core.importBook(path)
        if (book.format == BookFormat.PDF) {
            return enrichPdfOrDelete(book) {
                var info = PdfInfoReader.read(file)
                if (info.title.isNullOrBlank() && cleanTitle != null) info = info.copy(title = cleanTitle)
                if (info.authors.isEmpty() && cleanAuthors.isNotEmpty()) info = info.copy(authors = cleanAuthors)
                if (info.cover == null && cover != null) info = info.copy(cover = cover)
                info
            }
        }
        val needsTitle = cleanTitle != null && (book.title.isBlank() || book.title == stem)
        val needsAuthors = cleanAuthors.isNotEmpty() && book.authors.isEmpty()
        if (needsTitle || needsAuthors) {
            val nextTitle = if (needsTitle) cleanTitle else book.title
            val nextAuthors = if (needsAuthors) cleanAuthors else book.authors
            runCatching { core.editBookInfo(book.id, nextTitle, nextAuthors) }.getOrNull()?.let { book = it }
        }
        return book
    }

    private fun displayName(uri: Uri): String {
        val raw = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.takeIf { it.isNotBlank() } else null
        } ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: "book"
        val dot = raw.lastIndexOf('.')
        val hasExt = dot > 0 && dot < raw.lastIndex
        if (!hasExt) {
            val mime = context.contentResolver.getType(uri)?.substringBefore(';')?.trim()?.lowercase()
            if (mime == "text/markdown" || mime == "text/x-markdown") {
                return "$raw.md"
            }
        }
        return raw
    }

    fun originalFile(book: BookSummary): File? =
        runCatching { core.originalFile(book.id) }.getOrNull()?.let(::File)?.takeIf { it.isFile }
            ?: File(dataDir, "books/${book.id}").listFiles()?.firstOrNull { it.name.startsWith("original.") }

    /** Typed local disk-full signal so callers don't throw/match magic strings like `"ENOSPC"`. */
    class OutOfSpaceException : java.io.IOException()

    companion object {
        /** How long a plain note stays. */
        const val TOAST_MS = 3000L
        /** How long a two-line note with guidance stays so it can be read. */
        const val TOAST_DETAIL_MS = 4200L
        /** The seconds a deletion can be undone, counted down on its banner. */
        const val UNDO_MS = 5000L
        /** How long the red tick shows after the count before the banner rises away. */
        const val UNDO_SETTLE_MS = 900L

        fun message(e: Throwable): String = when (e) {
            is PdfInfoReader.Locked -> t("此 PDF 受密码保护，无法打开")
            is PdfInfoReader.Unreadable -> t("无法读取此 PDF 文件")
            is CoreException.Unsupported -> t("不支持这种文件，目前能打开 EPUB、PDF、MOBI、AZW3、TXT 和 MD")
            is CoreException.Protected -> t("此书受 DRM 版权保护，暂无法打开")
            is CoreException.Empty -> t("这个文件是空的，里面没有内容")
            is CoreException.TooLarge -> t("文件体积过大，暂无法导入")
            is CoreException.PasswordProtected -> t("此压缩包受密码保护，无法打开")
            is CoreException.PermissionDenied -> t("没有权限读取该文件，请检查权限或重新选择")
            is CoreException.OutOfSpace -> t("磁盘空间不足，请清理空间后重新导入")
            is CoreException.BadBook -> t("无法读取此书，文件可能已损坏或格式不匹配")
            is CoreException.NotFound -> t("找不到此书文件，可能已被移动或删除。请从书架移除后重新导入。")
            is CoreException.Io -> t("读写文件失败，请确认文件可用后重试")
            is CoreException.Db -> t("本地书库读写异常，请重启语阅后重试")
            is CoreException.Invalid -> e.detail.ifBlank { t("文件格式或内容异常，无法处理") }
            is java.net.UnknownHostException -> t("当前未连接网络，请联网后重试")
            is java.net.SocketTimeoutException, is java.net.SocketException -> t("网络连接中断，下载未完成。恢复网络后请重试。")
            is java.io.IOException -> when {
                outOfSpace(e) -> t("存储空间不足，请清理空间后重试")
                else -> t("文件读写失败，请重试")
            }
            else -> t("操作未能完成，请稍后重试")
        }

        /** The disk is full, whichever layer said so. */
        fun outOfSpace(e: Throwable): Boolean =
            generateSequence(e) { it.cause }.any {
                it is OutOfSpaceException ||
                    (it is android.system.ErrnoException && it.errno == android.system.OsConstants.ENOSPC)
            }

        fun deviceName(context: Context): String {
            fun isGeneric(s: String) = s.isEmpty() ||
                s.startsWith("sdk_", ignoreCase = true) ||
                s.startsWith("generic", ignoreCase = true) ||
                s.contains("emulator", ignoreCase = true) ||
                s.startsWith("Android SDK", ignoreCase = true)
            val named = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)?.trim()
            if (named != null && !isGeneric(named)) return named
            val model = Build.MODEL.orEmpty().trim()
            val mfr = Build.MANUFACTURER.orEmpty().trim()
            val combined = when {
                model.isEmpty() -> mfr
                mfr.isEmpty() || model.startsWith(mfr, ignoreCase = true) -> model
                else -> "$mfr $model"
            }
            return if (!isGeneric(combined)) combined else "Android"
        }
    }
}
