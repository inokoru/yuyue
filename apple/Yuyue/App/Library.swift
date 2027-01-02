import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers
import YuyueCore
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
import SystemConfiguration
#endif

/// A book the reader asked for that cannot be opened. The card stays on the current window.
struct BlockedBook: Equatable {
    var bookID: String
    var title: String
    var message: String
    /// The file may just have moved: offer 重新导入 as well as dismissing.
    var reimport: Bool
}

extension BlockedBook {
    init(bookID: String, error: Error) {
        let full = Library.message(for: error)
        let title: String
        let reimport: Bool
        if let error = error as? CoreError {
            switch error {
            case .NotFound:
                title = String(localized: "找不到这本书的文件")
                reimport = true
            case .PermissionDenied:
                title = String(localized: "无法读取此文件")
                reimport = true
            case .TooLarge:
                title = String(localized: "文件体积过大")
                reimport = false
            case .Empty:
                title = String(localized: "这个文件是空的")
                reimport = false
            case .Unsupported:
                title = String(localized: "暂不支持此文件格式")
                reimport = false
            default:
                title = String(localized: "无法打开此书")
                reimport = false
            }
        } else {
            title = String(localized: "无法打开此书")
            reimport = false
        }
        self.init(bookID: bookID, title: title, message: Self.rest(full, after: title), reimport: reimport)
    }

    /// The sentence after a title that already begins the core's message.
    private static func rest(_ message: String, after title: String) -> String {
        guard message.hasPrefix(title) else { return message }
        let rest = message.dropFirst(title.count).trimmingCharacters(in: CharacterSet(charactersIn: "，,。 "))
        return rest.isEmpty ? message : String(rest)
    }
}

/// The app's handle on the core (one per process) and the shelf it shows.
@Observable
final class Library {
    let core: YuyueCore
    private(set) var books: [BookSummary] = []
    /// What the shelf shows: books and 有声书. 播客's episodes live on its own page; books kept
    /// only as a record (纸书, 只删了文件) live in 书.
    var shelfBooks: [BookSummary] { books.filter { $0.format != .podcast && !$0.record } }
    /// 书: every book the reader keeps a record of, files or not.
    var keptBooks: [BookSummary] { books.filter { $0.format != .podcast } }
    private(set) var collections: [BookCollection] = []
    private(set) var importing = 0
    /// 正在导入: on the Mac, each file being brought in, one row each, until
    /// they've settled and the card folds away.
    private(set) var imports: [ImportFile] = []
    @ObservationIgnored private var importsStarted = Date()
    /// When a file on the card last changed: files opened together from 访达 come one by one,
    /// a moment apart, and belong on one card.
    @ObservationIgnored private var importsTouched = Date.distantPast
    var alert: String?
    /// A book that could not be opened. Shown on the window the reader is already in,
    /// rather than a reader window whose only job is to say so.
    var blocked: BlockedBook?
    /// `core.book` already run for an open that is about to happen, so the reader does not build it again.
    /// Only good for a moment: a reader built later (after 编码和目录, say) must build the book afresh.
    @ObservationIgnored private var primed: (id: String, detail: BookDetail, at: Date)?

    /// The detail `open` just built for this book, taken once. Nil when stale or for another book.
    func takePrimedDetail(_ bookID: String) -> BookDetail? {
        defer { primed = nil }
        guard let primed, primed.id == bookID, Date().timeIntervalSince(primed.at) < 3 else { return nil }
        return primed.detail
    }
    /// A 数据快照 opened from 文件 or dropped in, waiting to be looked at before it's brought back.
    var openedSnapshot: URL?
    /// The note at the bottom of the window after deleting or importing, with its undo.
    private(set) var toast: Toast?
    /// The book being read aloud, in whichever window.
    var listening: String? {
        didSet { keepAwake(listening != nil) }
    }
    @ObservationIgnored private var awake: NSObjectProtocol?

    @ObservationIgnored private let booksDir: URL
    /// Where the library lives: the database and the books' files.
    @ObservationIgnored let dataDir: URL
    let sync: Sync
    let kosync: KosyncSync
    /// 远程书库 filled in under 书库来源.
    let sources = RemoteSources()
    /// 监听一个文件夹.
    let watched = WatchedFolder()
    /// 有声书.
    let audiobooks: Audiobooks
    /// Ready Theatre (声剧) episode counts per book, refreshed on reload and TheatreWorker updates.
    var theatreReadyCounts: [String: Int] = [:]
    @ObservationIgnored private var theatreObserver: NSObjectProtocol?
    /// 有声杂志 + 私人书房电台.
    let podcastHub: PodcastHub
    #if os(macOS)
    /// 语阅 in the menu bar while listening or running 声音工坊.
    @ObservationIgnored private var menuBar: MacMenuBar?
    /// Persists and activates macOS sandbox security-scoped bookmarks for linked files, ZIPs, and folders.
    @ObservationIgnored let linkedAccess: LinkedSourceAccess
    #endif
    @ObservationIgnored private var madeNoteSender: NoteSender?
    /// 笔记 › 导出's sends, told in the library's notes.
    var noteSender: NoteSender {
        if let s = madeNoteSender { return s }
        let s = NoteSender(core: core) { [weak self] t in self?.note(icon: t.icon, t.title, t.detail) }
        madeNoteSender = s
        return s
    }
    /// What to do when a book's window opens: from the shelf's 听 / 从头听.
    @ObservationIgnored private var intents: [String: OpenIntent] = [:]
    /// Cached global `ReaderSettings` so Settings › 阅读 and its inspector render with real values on Frame 1
    /// without a synchronous double-render in `.onAppear`.
    @ObservationIgnored private var cachedGlobalReaderSettings: ReaderSettings?
    @ObservationIgnored private var readerSettingsObserver: NSObjectProtocol?

    /// Returns cached global reader settings, loading once on first access and staying in sync via `.readerSettingsChanged`.
    func cachedReaderSettings(refresh: Bool = false) -> ReaderSettings {
        if !refresh, let cached = cachedGlobalReaderSettings { return cached }
        let fresh = (try? core.readerSettings()) ?? .standard
        cachedGlobalReaderSettings = fresh
        return fresh
    }

    func updateCachedReaderSettings(_ settings: ReaderSettings) {
        cachedGlobalReaderSettings = settings
    }

    init() throws {
        var dir = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "Yuyue", directoryHint: .isDirectory)
        #if DEBUG
        // `-debugLibrary <dir>` opens a scratch library instead of the real one.
        // `~/…` is inside the app's own folder (an iPhone's moves with each install).
        if let other = UserDefaults.standard.string(forKey: "debugLibrary") {
            dir = other.hasPrefix("~/") ? URL(filePath: NSHomeDirectory()).appending(path: String(other.dropFirst(2)), directoryHint: .isDirectory) : URL(filePath: other, directoryHint: .isDirectory)
        }
        #endif
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // The core's own words (errors, 常用规则, a chapter's 读/听 line) in the interface's language.
        setUiLanguage(language: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
        core = try YuyueCore.open(dataDir: dir.path(percentEncoded: false), deviceName: Self.deviceName, platform: Self.platform)
        booksDir = dir.appending(path: "books", directoryHint: .isDirectory)
        dataDir = dir
        LiveVoiceModel.attach(core: core, dataDir: dir)
        SchemeHandler.preloadAppAssets()
        CaptionEngine.shared.attach(core: core)
        sync = Sync(core: core)
        kosync = KosyncSync(core: core)
        FontShelf.shared.attach(fontsDir: core.fontsDir())
        audiobooks = Audiobooks(core: core, dataDir: dir)
        Audiobooks.shared = audiobooks
        podcastHub = PodcastHub(core: core, dataDir: dir)
        #if os(macOS)
        linkedAccess = LinkedSourceAccess(dataDir: dir)
        CaptionEngine.shared.onOpenBook = { [weak self] bookID in
            if OneWindowPerBook.bringToFront(bookID) {
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            if let self, let book = self.books.first(where: { $0.id == bookID }) {
                guard self.open(book, nil) else { return }
            }
            MacMenuBar.openWindow?(id: "reader", value: bookID)
            NSApp.activate(ignoringOtherApps: true)
        }
        #else
        CaptionEngine.shared.onOpenBook = { [weak self] bookID in
            self?.presented = bookID
        }
        CaptionEngine.shared.onOpenShelf = { [weak self] in
            self?.presented = nil
        }
        #endif
        theatreObserver = NotificationCenter.default.addObserver(forName: TheatreWorker.updated, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshTheatreCounts() }
        }
        CaptionEngine.shared.onPlayBook = { [weak self] bookID, ensurePlaying in
            guard let self else { return false }
            return self.playInBackground(bookID: bookID, ensurePlaying: ensurePlaying)
        }
        #if os(macOS)
        #if DEBUG
        // `-debugSynth 1`: say one line with the default narrator card and log what came back.
        if UserDefaults.standard.bool(forKey: "debugSynth") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard let v = KokoroModel.defaultNarrator(for: "zh") else { return NSLog("debugSynth: 没有默认旁白") }
                do {
                    let sp = try await v.render("我买几个橘子去。你就在此地，不要走动。", language: "zh")
                    NSLog("debugSynth: \(v.name) → \(sp == nil ? "nil" : "ok")")
                } catch {
                    NSLog("debugSynth: \(v.name) 出错 \(String(reflecting: error))")
                }
            }
        }
        #endif
        menuBar = MacMenuBar(library: self)
        watched.syncWatchedScope(into: self)
        #endif
        reload()
        readerSettingsObserver = NotificationCenter.default.addObserver(
            forName: .readerSettingsChanged, object: nil, queue: nil
        ) { [weak self] note in
            if (note.object as AnyObject?) === self { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.cachedGlobalReaderSettings = nil }
            } else {
                Task { @MainActor [weak self] in self?.cachedGlobalReaderSettings = nil }
            }
        }
        // Deferred post-launch maintenance & Bonjour discovery so cold-start Frame 1 renders immediately.
        let coreRef = core
        let dataDirRef = dir
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            SystemVoice.watch()
            ShareStream.shared.resume(core: coreRef)
            #if os(macOS)
            RecordingServer.shared.start(core: coreRef, dataDir: dataDirRef)
            #else
            RecordingFetch.shared.browse()
            #endif
            try? await Task.sleep(for: .seconds(3))
            await Self.purgeDeletedInBackground(coreRef)
        }
        sync.changed = { [weak self] in
            if let self { LiveVoiceModel.register(self.core, self.dataDir) }
            NotificationCenter.default.post(name: ClonedVoices.changed, object: nil)
            self?.reload()
            self?.refreshOpenPdfProgress()
            NotificationCenter.default.post(name: .syncProgressChanged, object: nil)
            self?.audiobooks.reload()
            self?.podcastHub.reload(clearCache: true)
        }
        kosync.changed = { [weak self] in
            self?.reload()
            self?.refreshOpenPdfProgress()
            NotificationCenter.default.post(name: .syncProgressChanged, object: nil)
        }
        #if DEBUG
        debugSeed()
        #endif
    }

    /// 听书时 Mac 不睡着 (设置 · 通用).
    private func keepAwake(_ on: Bool) {
        if on, awake == nil, UserDefaults.standard.object(forKey: "general.keepAwake") as? Bool ?? true {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: String(localized: "听书"))
        } else if !on, let awake {
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    func reload() {
        cachedGlobalReaderSettings = nil
        do {
            books = try core.books()
            collections = try core.collections()
            refreshTheatreCounts()
            Papers.shared.load(core)
            CaptionEngine.shared.syncCatalog(books: books, collections: collections)
        } catch {
            alert = Self.message(for: error)
        }
    }

    func refreshTheatreCounts() {
        var counts: [String: Int] = [:]
        for b in books {
            if let eps = try? core.theatreListEpisodes(bookId: b.id) {
                let ready = eps.filter { $0.status == .ready }.count
                if ready > 0 { counts[b.id] = ready }
            }
        }
        if theatreReadyCounts != counts {
            theatreReadyCounts = counts
        }
    }

    @concurrent nonisolated private static func purgeDeletedInBackground(_ core: YuyueCore) async {
        _ = try? core.purgeDeleted(olderThanMs: 30 * 24 * 3600 * 1000)
        #if os(macOS)
        _ = LinkedSourceAccess.withAllAccess {
            try? core.pruneSectionCache(maxBooks: 50, maxBytes: 300 * 1024 * 1024)
        }
        LinkedSourceAccess.pruneForgotten(using: core)
        #else
        _ = try? core.pruneSectionCache(maxBooks: 50, maxBytes: 300 * 1024 * 1024)
        #endif
    }

    // MARK: Opening

    enum OpenIntent: Equatable {
        case listen, listenFromStart
        /// From 笔记 or 搜索: open at this place, optionally highlighting a search hit.
        case at(Position, query: String? = nil, hit: SearchHit? = nil)
        /// From 搜索 · 问: open with 书伴 and this question.
        case ask(String)
    }

    /// False when the book cannot be opened: `blocked` is set and nothing is presented.
    @discardableResult
    func open(_ book: BookSummary, _ intent: OpenIntent?) -> Bool {
        if let blocked = refusal(of: book) {
            self.blocked = blocked
            return false
        }
        intents[book.id] = intent
        #if os(iOS)
        presented = book.id
        #endif
        return true
    }

    /// Opens a book at a place: a window opening takes it as its intent, one already open
    /// hears it (`readerJump`). False when the book cannot be opened.
    @discardableResult
    func open(_ bookID: String, at position: Position, query: String? = nil, hit: SearchHit? = nil) -> Bool {
        guard let book = books.first(where: { $0.id == bookID }) else { return false }
        guard open(book, .at(position, query: query, hit: hit)) else { return false }
        NotificationCenter.default.post(name: .readerJump, object: bookID)
        return true
    }

    /// Hands a question to the book's 书伴, in a window open already or one about to open.
    /// False when that book cannot be opened.
    @discardableResult
    func ask(_ question: String, in bookID: String) -> Bool {
        guard let book = books.first(where: { $0.id == bookID }) else { return false }
        guard open(book, .ask(question)) else { return false }
        NotificationCenter.default.post(name: .readerJump, object: bookID)
        return true
    }

    /// The book is already in a reader: a window on the Mac, the presented one on the phone.
    private func isShowing(_ bookID: String) -> Bool {
        #if os(macOS)
        OneWindowPerBook.hasWindow(bookID)
        #else
        presented == bookID
        #endif
    }

    /// A reader window that found out, only after it existed, that the book will not open.
    func noteUnopened(_ blocked: BlockedBook) {
        self.blocked = blocked
    }

    /// Why this book should not get a window. Audio always opens; a PDF is checked on disk,
    /// everything else by asking the core to build it.
    private func refusal(of book: BookSummary) -> BlockedBook? {
        // Already on screen: it opened, and a jump in it needs no second build.
        if isShowing(book.id) { return nil }
        #if os(macOS)
        linkedAccess.ensureAccess(forBookID: book.id)
        #endif
        switch book.format {
        case .audio: return nil
        case .pdf: return PdfModel.refusal(book.id, url: originalFile(of: book))
        default:
            do {
                primed = (book.id, try core.book(id: book.id), Date())
                return nil
            } catch {
                return BlockedBook(bookID: book.id, error: error)
            }
        }
    }

    #if os(iOS)
    /// The book over the tabs on the phone; opening one puts it there.
    var presented: String?
    #endif
    /// A book still being read aloud after its pages were closed: the 播放条 over the tabs
    /// plays and pauses it, and opening the book again picks it up as it is. On the Mac, the
    /// episode the 播客 播放条 plays, its window open or not. One voice at a time: a new one
    /// stops the old.
    var nowPlaying: (any NowPlaying)? {
        didSet {
            if nowPlaying != nil, podcastHub.isPlaying {
                podcastHub.pause()
            }
            guard let oldValue, nowPlaying != nil, oldValue !== nowPlaying else { return }
            #if os(macOS)
            // Still in its window: it only goes quiet there; the window keeps its player.
            if let m = oldValue as? ReaderModel, openModels.contains(m) {
                m.player?.pause()
                return
            }
            if let p = oldValue as? PdfModel, openPdfs.contains(p) {
                p.player?.pause()
                return
            }
            #endif
            oldValue.stopAndClose()
        }
    }

    /// Pauses any active audio other than `bookID` (podcasts, open windows, or previous headless playback)
    /// so switching books from Desktop Book-Lyrics never overlaps two voices.
    private func pauseOtherAudio(except bookID: String) {
        if podcastHub.isPlaying {
            podcastHub.pause()
        }
        #if os(macOS)
        for model in openModels.allObjects where model.bookID != bookID && model.isPlaying {
            model.player?.pause()
        }
        for pdf in openPdfs.allObjects where pdf.bookID != bookID && pdf.isPlaying {
            pdf.player?.pause()
        }
        #endif
        if let held = nowPlaying, held.bookID != bookID {
            nowPlaying = nil
            #if os(macOS)
            if let m = held as? ReaderModel, openModels.contains(m) {
                m.player?.pause()
            } else if let p = held as? PdfModel, openPdfs.contains(p) {
                p.player?.pause()
            } else {
                held.stopAndClose()
            }
            #else
            held.stopAndClose()
            #endif
        }
    }

    /// Starts or toggles audio playback for `bookID` directly in the background without opening or
    /// activating a reader window (used by Desktop Book-Lyrics Book Picker & Play controls).
    @discardableResult
    func playInBackground(bookID: String, ensurePlaying: Bool = true) -> Bool {
        if let held = nowPlaying, held.bookID == bookID {
            pauseOtherAudio(except: bookID)
            if !ensurePlaying || !held.isPlaying {
                held.togglePlay()
            }
            return true
        }
        #if os(macOS)
        if let openModel = openModels.allObjects.first(where: { $0.bookID == bookID }) {
            pauseOtherAudio(except: bookID)
            if !ensurePlaying || !openModel.isPlaying {
                openModel.togglePlay()
            }
            return true
        }
        if let openPdf = openPdfs.allObjects.first(where: { $0.bookID == bookID }) {
            pauseOtherAudio(except: bookID)
            if !ensurePlaying || !openPdf.isPlaying {
                openPdf.togglePlay()
            }
            return true
        }
        #endif
        guard let book = books.first(where: { $0.id == bookID && $0.available && !$0.record && $0.format != .podcast }) else {
            return false
        }
        #if os(macOS)
        linkedAccess.ensureAccess(forBookID: bookID)
        #endif
        pauseOtherAudio(except: bookID)
        switch book.format {
        case .audio:
            let audio = AudiobookPlayer(library: self, book: book)
            guard audio.recording != nil else { return false }
            nowPlaying = audio
            audio.play()
            return true
        case .pdf:
            let pdf = PdfModel(library: self, bookID: bookID)
            guard pdf.opened, pdf.player != nil else {
                pdf.close()
                return false
            }
            nowPlaying = pdf
            pdf.togglePlay()
            return true
        default:
            let model = ReaderModel(library: self, bookID: bookID)
            guard model.detail != nil, model.player != nil else {
                model.close()
                return false
            }
            nowPlaying = model
            model.playFromSavedOrCurrent()
            return true
        }
    }
    #if os(iOS)
    /// Keep shelf audio playing through navigation. Release it when another book begins to play.
    func stopOtherShelfPlayback(bookID: String) {
        guard let held = nowPlaying, held.bookID != bookID else { return }
        nowPlaying = nil
        held.stopAndClose()
    }
    #endif
    /// Each open book view/window's model (tracked on both macOS and iOS for background flush & sync).
    @ObservationIgnored let openModels = NSHashTable<ReaderModel>.weakObjects()
    @ObservationIgnored let openPdfs = NSHashTable<PdfModel>.weakObjects()

    func flushOpenReadingProgress() {
        for model in openModels.allObjects { model.flush() }
        for pdf in openPdfs.allObjects { pdf.flush() }
    }

    func refreshOpenPdfProgress() {
        for pdf in openPdfs.allObjects { pdf.refreshSyncedProgress() }
    }

    func takeIntent(for bookID: String) -> OpenIntent? {
        intents.removeValue(forKey: bookID)
    }

    /// The readable book file on disk (materializes a linked ZIP entry on demand when needed).
    func originalFile(of book: BookSummary) -> URL? {
        #if os(macOS)
        linkedAccess.ensureAccess(forBookID: book.id)
        if let path = try? core.originalFile(bookId: book.id) {
            return URL(filePath: path)
        }
        #endif
        let dir = booksDir.appending(path: book.id, directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix("original.") }
    }

    /// The user-facing source file for 在访达中显示 (reveals the `.zip` archive itself for ZIP-linked books).
    func sourceFile(of book: BookSummary) -> URL? {
        #if os(macOS)
        linkedAccess.ensureAccess(forBookID: book.id)
        if let path = try? core.sourceFile(bookId: book.id) {
            return URL(filePath: path)
        }
        #endif
        return originalFile(of: book)
    }

    func isLinked(_ bookID: String) -> Bool {
        core.isLinkedBook(bookId: bookID)
    }

    // MARK: Organising

    func setFinished(_ book: BookSummary, _ finished: Bool) {
        let previous = book.status
        let target: ReadingStatus = finished ? .finished : .reading
        guard previous != target else { return }
        run { try core.setFinished(book: book.id, finished: finished) }
        showStatusToast(book: book, to: target, previous: previous)
    }

    // MARK: 书的记录

    func setStatus(_ book: BookSummary, _ status: ReadingStatus) {
        let previous = book.status
        guard previous != status else { return }
        run { try core.setStatus(book: book.id, status: status) }
        showStatusToast(book: book, to: status, previous: previous)
    }

    /// Updates a batch of books to one reading status; Undo restores each book's previous status.
    func setStatus(_ books: [BookSummary], _ status: ReadingStatus) {
        let changed = books.filter { $0.status != status }
        guard !changed.isEmpty else { return }
        if changed.count == 1 {
            setStatus(changed[0], status)
            return
        }
        let snapshots = changed.map { (id: $0.id, previous: $0.status) }
        run {
            for snap in snapshots {
                if status == .finished {
                    try core.setFinished(book: snap.id, finished: true)
                } else if snap.previous == .finished && status == .reading {
                    try core.setFinished(book: snap.id, finished: false)
                } else {
                    try core.setStatus(book: snap.id, status: status)
                }
            }
        }
        show(Toast(
            icon: status.symbol,
            title: String(localized: "已将 \(changed.count) 本书标为「\(status.name)」"),
            detail: ""
        ) { [weak self] in
            self?.run {
                for snap in snapshots {
                    if snap.previous == .finished {
                        try self?.core.setFinished(book: snap.id, finished: true)
                    } else if status == .finished && snap.previous == .reading {
                        try self?.core.setFinished(book: snap.id, finished: false)
                    } else {
                        try self?.core.setStatus(book: snap.id, status: snap.previous)
                    }
                }
            }
        })
    }

    private func showStatusToast(book: BookSummary, to status: ReadingStatus, previous: ReadingStatus) {
        let id = book.id
        show(Toast(
            icon: status.symbol,
            title: String(localized: "已标为「\(status.name)」"),
            detail: book.title
        ) { [weak self] in
            self?.run {
                if previous == .finished {
                    try self?.core.setFinished(book: id, finished: true)
                } else if status == .finished && previous == .reading {
                    try self?.core.setFinished(book: id, finished: false)
                } else {
                    try self?.core.setStatus(book: id, status: previous)
                }
            }
        })
    }

    func setRating(_ book: BookSummary, _ rating: UInt8?) {
        run { try core.setRating(book: book.id, rating: rating) }
    }

    func setComment(_ book: BookSummary, _ comment: String) {
        run { try core.setComment(book: book.id, comment: comment) }
    }

    func setTag(_ book: BookSummary, _ tag: String, _ on: Bool) {
        run { try core.setTag(book: book.id, tag: tag, on: on) }
    }

    var allTags: [String] { (try? core.allTags()) ?? [] }

    #if DEBUG
    /// Debug/snapshot test fixture helper: creates a record-only book entry without an imported file.
    @discardableResult
    func addRecordBook(_ title: String, status: ReadingStatus) -> BookSummary? {
        var made: BookSummary?
        run { made = try core.addRecordBook(title: title, authors: [], status: status) }
        return made
    }
    #endif

    /// 只删文件，留下记录.
    func keepRecordOnly(_ book: BookSummary) {
        closeOpenBook(book.id)
        run { _ = try core.keepRecordOnly(book: book.id) }
    }

    private func closeOpenBook(_ id: String) {
        if nowPlaying?.bookID == id {
            nowPlaying?.abandon()
            nowPlaying = nil
        }
        if listening == id { listening = nil }
        NotificationCenter.default.post(name: .bookRemoved, object: id)
    }

    func book(_ id: String) -> BookSummary? { books.first { $0.id == id } }

    /// Where a book stands chapter by chapter, for its card on 进度: loaded asynchronously off
    /// `@MainActor` and cached per `(bookID, progress)` so `BookRecordCard.body` never stalls on FFI.
    private var chapterCacheRevision = 0
    @ObservationIgnored private var chapterCache: [String: (String, [ChapterRow])] = [:]
    @ObservationIgnored private var chapterLoadsInFlight: Set<String> = []
    @ObservationIgnored private var chapterRevisionFlushTask: Task<Void, Never>?

    func chapters(of book: BookSummary) -> [ChapterRow] {
        _ = chapterCacheRevision
        guard book.available, !book.record, book.format != .audio, book.format != .podcast else { return [] }
        // Revisiting the same page can still advance chapter history.
        let loadKey = "\(book.id)#\(book.progress)#\(book.furthestProgress)#\(book.openedAt ?? 0)"
        if let (key, rows) = chapterCache[book.id], key == loadKey { return rows }
        let cachedRows = chapterCache[book.id]?.1 ?? []
        if chapterLoadsInFlight.insert(loadKey).inserted {
            let core = self.core
            let bookID = book.id
            let furthestProgress = book.furthestProgress
            Task { [weak self] in
                let loaded = await Self.fetchBookProgress(core: core, bookID: bookID)
                guard let self else { return }
                self.chapterLoadsInFlight.remove(loadKey)
                let rows = loaded.detail.map {
                    Chapters.rows($0, at: loaded.position, furthestSection: loaded.furthest, furthestProgress: furthestProgress)
                } ?? []
                self.chapterCache[bookID] = (loadKey, rows)
                self.scheduleChapterRevisionFlush()
            }
        }
        return cachedRows
    }

    private func scheduleChapterRevisionFlush() {
        guard chapterRevisionFlushTask == nil else { return }
        chapterRevisionFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self else { return }
            self.chapterRevisionFlushTask = nil
            self.chapterCacheRevision &+= 1
        }
    }

    @concurrent nonisolated private static func fetchBookProgress(core: YuyueCore, bookID: String) async -> (detail: BookDetail?, position: Position?, furthest: UInt32) {
        guard let detail = try? core.book(id: bookID) else { return (nil, nil, 0) }
        let position = (try? core.latestProgress(bookId: bookID))?.position
        return (detail, position, (try? core.furthestSection(bookId: bookID)) ?? 0)
    }

    /// How long it has been read and listened to, in minutes.
    func timeSpent(on book: BookSummary) -> (read: Int, listen: Int) {
        let times = (try? core.sectionTimes(book: book.id)) ?? []
        let read = times.reduce(0) { $0 + Int($1.readSeconds) }
        let listen = times.reduce(0) { $0 + Int($1.listenSeconds) }
        return (read / 60, listen / 60)
    }

    func noteCount(of book: BookSummary) -> Int {
        book.record ? 0 : ((try? core.marks(book: book.id).count) ?? 0)
    }

    func setBook(_ book: String, in collection: String, _ inside: Bool) {
        run { try core.setInCollection(collection: collection, book: book, inside: inside) }
    }

    func setBooks(_ books: [String], in collection: String, _ inside: Bool) {
        var seen: Set<String> = []
        let ids = books.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        run {
            for book in ids {
                try core.setInCollection(collection: collection, book: book, inside: inside)
            }
        }
    }

    /// Makes a collection, with the book in it when given. Returns its id.
    @discardableResult
    func createCollection(_ name: String, with book: String? = nil) -> String? {
        var id: String?
        run { id = try core.createCollection(name: name, icon: nil, book: book).id }
        return id
    }

    /// Makes a collection and puts every given book into it in a single reload. Returns its id.
    @discardableResult
    func createCollection(_ name: String, with books: [String]) -> String? {
        var seen: Set<String> = []
        let ids = books.filter { seen.insert($0).inserted }
        var id: String?
        run {
            let created = try core.createCollection(name: name, icon: nil, book: ids.first).id
            for book in ids.dropFirst() {
                try core.setInCollection(collection: created, book: book, inside: true)
            }
            id = created
        }
        return id
    }

    func renameCollection(_ id: String, to name: String) {
        run { try core.renameCollection(id: id, name: name) }
    }

    /// 换图标: nil goes back to the icon its name brings.
    func setCollectionIcon(_ id: String, _ symbol: String?) {
        run { try core.setCollectionIcon(id: id, icon: symbol) }
    }

    func deleteCollection(_ collection: BookCollection) {
        run { try core.deleteCollection(id: collection.id) }
        show(Toast(icon: "trash", danger: true, title: String(localized: "已删除合集「\(collection.name)」"), detail: String(localized: "里面的书都还在")) { [weak self] in
            self?.run { try self?.core.restoreCollection(id: collection.id) }
        })
    }

    /// 合集 dragged into a new order.
    func reorderCollections(_ ids: [String]) {
        run { try core.reorderCollections(ids: ids) }
    }

    func editInfo(_ book: BookSummary, title: String, authors: [String]) {
        run { _ = try core.editBookInfo(book: book.id, title: title, authors: authors) }
    }

    /// 换封面: the picked picture, as a JPEG no bigger than a cover needs.
    func setCover(_ book: BookSummary, image: Data) {
        run {
            guard let jpeg = Self.coverJPEG(image) else { throw CocoaError(.fileReadCorruptFile) }
            _ = try core.setCover(bookId: book.id, image: jpeg)
        }
    }

    nonisolated static func coverJPEG(_ data: Data, longest: Int = 1200) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: longest,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    private func run(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            alert = Self.message(for: error)
        }
        reload()
    }

    // MARK: The note at the bottom

    struct Toast: Identifiable {
        let id = UUID()
        var icon: String
        var danger = false
        var title: String
        var detail: String
        var undo: (() -> Void)?
    }

    /// How long a plain note stays.
    static let toastSeconds = 3.0
    /// How long a two-line note with guidance stays so it can be read.
    static let toastDetailSeconds = 4.2
    /// The seconds a deletion can be undone, counted down on its banner.
    static let undoSeconds = 5.0

    /// Waits for `toast` to finish showing, pausing an undoable banner while hovered on Mac.
    static func waitToast(_ toast: Toast) async {
        if toast.undo == nil {
            let seconds = toast.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? toastSeconds : toastDetailSeconds
            try? await Task.sleep(for: .seconds(seconds))
            return
        }
        var remaining = undoSeconds
        while remaining > 0, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            if UndoToast.hoveredID != toast.id { remaining -= 0.05 }
        }
        if !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1.2))
        }
    }

    /// A note without undo.
    func note(icon: String, _ title: String, _ detail: String) {
        show(Toast(icon: icon, title: title, detail: detail))
    }

    /// A reversible action toast banner with an Undo button.
    func noteUndo(icon: String, danger: Bool = false, _ title: String, _ detail: String, undo: @escaping () -> Void) {
        show(Toast(icon: icon, danger: danger, title: title, detail: detail, undo: undo))
    }

    private func show(_ toast: Toast) {
        self.toast = toast
        Task { [weak self] in
            await Self.waitToast(toast)
            if self?.toast?.id == toast.id { self?.toast = nil }
        }
    }

    #if DEBUG
    /// A delete note that puts nothing back, to look at it; it stays until something replaces it.
    func debugToast() {
        toast = Toast(icon: "trash", danger: true, title: String(localized: "已删除《三体》"), detail: String(localized: "已保留笔记与阅读进度")) {}
    }
    #endif

    /// Takes a word out of the 生词本, with 撤销.
    func deleteWord(_ word: String) {
        do {
            try core.deleteWord(word: word)
        } catch {
            alert = Self.message(for: error)
            return
        }
        NotificationCenter.default.post(name: .vocabChanged, object: nil)
        show(Toast(icon: "trash", danger: true, title: String(localized: "已删除“\(word)”"), detail: String(localized: "已移出生词本")) { [weak self] in
            try? self?.core.restoreWord(word: word)
            NotificationCenter.default.post(name: .vocabChanged, object: nil)
        })
    }

    /// Deletes highlights outside the book (笔记), with 撤销. Each is (book, mark).
    func deleteMarks(_ marks: [(String, Mark)]) {
        guard !marks.isEmpty else { return }
        let refs = marks.map { MarkRef(book: $0.0, id: $0.1.id) }
        do {
            _ = try core.deleteMarks(refs: refs)
        } catch {
            alert = Self.message(for: error)
        }
        NotificationCenter.default.post(name: .notesChanged, object: nil)
        let one = marks.count == 1 ? marks[0].1 : nil
        let thoughts = marks.filter { $0.1.note != nil }.count
        let detail = one.map { $0.note == nil ? "“\($0.text.prefix(16))”" : String(localized: "关联想法已一并删除") }
            ?? (thoughts > 0 ? String(localized: "其中包含 \(thoughts) 条想法") : String(localized: "\(marks.count) 条划线"))
        show(Toast(icon: "highlighter", danger: true, title: one == nil ? String(localized: "已删除 \(marks.count) 条") : String(localized: "已删除划线"), detail: detail) { [weak self] in
            _ = try? self?.core.restoreMarks(refs: refs)
            NotificationCenter.default.post(name: .notesChanged, object: nil)
        })
    }

    /// Changes highlight style for multiple marks in one atomic transaction, with 撤销.
    func setMarksStyle(_ marks: [(String, Mark)], style: MarkStyle) {
        guard !marks.isEmpty else { return }
        let refs = marks.map { MarkRef(book: $0.0, id: $0.1.id) }
        let previous = marks.map { ($0.0, $0.1.id, $0.1.style) }
        do {
            _ = try core.setMarksStyle(refs: refs, style: style)
        } catch {
            alert = Self.message(for: error)
        }
        NotificationCenter.default.post(name: .notesChanged, object: nil)
        show(Toast(icon: "highlighter", title: String(localized: "已更改 \(marks.count) 条样式"), detail: style.name) { [weak self] in
            guard let self else { return }
            let grouped = Dictionary(grouping: previous, by: \.2)
            for (oldStyle, items) in grouped {
                let oldRefs = items.map { MarkRef(book: $0.0, id: $0.1) }
                _ = try? self.core.setMarksStyle(refs: oldRefs, style: oldStyle)
            }
            NotificationCenter.default.post(name: .notesChanged, object: nil)
        })
    }

    /// Writes or clears a highlight's thought outside the book.
    func setNote(_ note: String?, book: String, mark: Mark) {
        do {
            try core.setMarkNote(book: book, id: mark.id, note: note)
        } catch {
            alert = Self.message(for: error)
        }
        NotificationCenter.default.post(name: .notesChanged, object: nil)
    }

    func undo() {
        guard let toast else { return }
        self.toast = nil
        toast.undo?()
    }

    /// What 导入 can pick: books, or a folder of them.
    static let importTypes: [UTType] = [.epub, .yuyueSnapshot, .pdf, .plainText, .folder, .audio, .zip] + ["md", "markdown", "mobi", "azw3", "azw", "prc", "aax", "aa"].compactMap { UTType(filenameExtension: $0) }

    #if os(iOS)
    /// File-only content types for iOS `UIDocumentPickerViewController(..., asCopy: true)`.
    /// Excludes `.folder`, which UIKit forbids alongside `asCopy: true`.
    static let iOSImportTypes: [UTType] = DocumentPicker.sanitizedFileContentTypes(
        [.epub, .yuyueSnapshot, .pdf, .plainText, .audio, .zip]
            + ["md", "markdown", "mobi", "azw3", "azw", "prc", "aax", "aa", "m4b", "txt"].compactMap { UTType(filenameExtension: $0) }
    )
    #endif

    struct ImportOutcome: Sendable {
        var imported: Int = 0
        var alreadyExisted: Int = 0
        var failures: Int = 0
        var failedURLs: Set<URL> = []
    }

    #if os(macOS)
    /// What 关联原文件… can pick on macOS: books, `.zip` novel archives, or a folder of them.
    static let linkTypes: [UTType] = [.epub, .pdf, .plainText, .folder, .zip] + ["md", "markdown", "mobi", "azw3", "azw", "prc"].compactMap { UTType(filenameExtension: $0) }
    #endif

    /// Imports the files, into the collection when given; `folder` names the watched folder
    /// they came from; `resourceDir` authorizes relative local resources (e.g. Markdown images).
    @discardableResult
    func importFiles(
        _ urls: [URL],
        into collection: String? = nil,
        from folder: String? = nil,
        resourceDir: URL? = nil,
        linkSource: Bool = false,
        coveredByWatchedScope: Bool = false,
        source: String = "file_picker"
    ) async -> ImportOutcome {
        if urls.isEmpty {
            #if os(iOS)
            if folder == nil {
                alert = DocumentPickerError.emptySelection.localizedDescription
            }
            #endif
            return ImportOutcome()
        }
        importing += 1
        defer { importing -= 1 }
        #if os(macOS)
        let effectiveLink = linkSource
        #else
        let effectiveLink = false
        #endif
        // A folder of books brings in each of them.
        let folders = urls.filter { $0.hasDirectoryPath && $0.startAccessingSecurityScopedResource() }
        defer { folders.forEach { $0.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        if effectiveLink && !coveredByWatchedScope {
            for dir in folders {
                linkedAccess.rememberFolder(dir)
            }
        }
        #endif
        var zipped: [[URL]] = []
        var archivedBooks: [URL] = []
        var linkedZipItems: [(archiveURL: URL, entry: BookArchiveEntry, coveredByFolder: Bool)] = []
        var archiveFailures: [(name: String, reason: String)] = []
        var failedURLs: Set<URL> = []
        var archiveScratch: [URL] = []
        defer { for dir in archiveScratch { try? FileManager.default.removeItem(at: dir) } }
        #if os(iOS)
        var unpackedArchives: [URL] = []
        #endif
        var incoming = urls
        var dirsWithZips: Set<URL> = []
        var zipCandidates: [(url: URL, coveredByFolder: Bool)] = urls
            .filter { !$0.hasDirectoryPath && $0.pathExtension.lowercased() == "zip" }
            .map { ($0, coveredByWatchedScope) }
        for dir in urls where dir.hasDirectoryPath {
            let foundZips = Self.zipsInside(dir)
            if !foundZips.isEmpty {
                dirsWithZips.insert(dir)
                for z in foundZips {
                    zipCandidates.append((z, true))
                }
            }
        }
        for candidate in zipCandidates {
            let z = candidate.url
            let scoped = z.startAccessingSecurityScopedResource()
            defer { if scoped { z.stopAccessingSecurityScopedResource() } }
            let scratch = FileManager.default.temporaryDirectory.appending(path: "unzip-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                if effectiveLink {
                    let inspected = try await Self.inspectBookArchive(core, zip: z.path(percentEncoded: false))
                    if inspected.hasAudio {
                        let audioFolder = scratch.appending(path: z.deletingPathExtension().lastPathComponent, directoryHint: .isDirectory)
                        let files = await Self.unzipAudiobook(core, zip: z.path(percentEncoded: false), into: audioFolder.path(percentEncoded: false))
                        if !files.isEmpty {
                            zipped.append(files.map { URL(filePath: $0) })
                            incoming.removeAll { $0 == z }
                        }
                        continue
                    }
                    guard !inspected.entries.isEmpty || !inspected.failures.isEmpty else { continue }
                    linkedZipItems.append(contentsOf: inspected.entries.map { (archiveURL: z, entry: $0, coveredByFolder: candidate.coveredByFolder) })
                    archiveFailures.append(contentsOf: inspected.failures.map { ($0.name, $0.reason) })
                    incoming.removeAll { $0 == z }
                } else {
                    let archive = try await Self.unzipBooks(core, zip: z.path(percentEncoded: false), into: scratch.path(percentEncoded: false))
                    if archive.hasAudio {
                        // The recording takes its name from the folder the audio is unpacked into.
                        let audioFolder = scratch.appending(path: z.deletingPathExtension().lastPathComponent, directoryHint: .isDirectory)
                        let files = await Self.unzipAudiobook(core, zip: z.path(percentEncoded: false), into: audioFolder.path(percentEncoded: false))
                        if !files.isEmpty {
                            zipped.append(files.map { URL(filePath: $0) })
                            incoming.removeAll { $0 == z }
                        }
                        continue
                    }
                    guard !archive.files.isEmpty || !archive.failures.isEmpty else { continue }
                    archiveScratch.append(scratch)
                    archivedBooks.append(contentsOf: archive.files.map { URL(filePath: $0) })
                    archiveFailures.append(contentsOf: archive.failures.map { ($0.name, $0.reason) })
                    incoming.removeAll { $0 == z }
                    #if os(iOS)
                    unpackedArchives.append(z)
                    #endif
                }
            } catch {
                try? FileManager.default.removeItem(at: scratch)
                archiveFailures.append((z.lastPathComponent, Self.message(for: error)))
                failedURLs.insert(z)
                incoming.removeAll { $0 == z }
            }
        }
        // 有声书 go onto the shelf on their own.
        let (found, rest) = Self.recordings(in: incoming)
        let recordings = found + zipped
        defer {
            // After the books, so they come first on the shelf.
            if !recordings.isEmpty {
                Task { for files in recordings { await importRecording(files, source: source) } }
            }
        }
        enum ImportItem {
            case file(url: URL, resourceDir: URL?, link: Bool, coveredByFolder: Bool)
            #if os(macOS)
            case zipEntry(archiveURL: URL, entry: BookArchiveEntry, coveredByFolder: Bool)
            #endif

            var displayName: String {
                switch self {
                case .file(let url, _, _, _): url.lastPathComponent
                #if os(macOS)
                case .zipEntry(_, let entry, _): entry.name
                #endif
                }
            }

            var scopeURL: URL {
                switch self {
                case .file(let url, _, _, _): url
                #if os(macOS)
                case .zipEntry(let archiveURL, _, _): archiveURL
                #endif
                }
            }

            var isSnapshot: Bool {
                if case .file(let url, _, _, _) = self {
                    return url.pathExtension.lowercased() == Snapshots.fileExtension
                }
                return false
            }
        }

        var items: [ImportItem] = rest.flatMap { input -> [ImportItem] in
            let isDir = input.hasDirectoryPath
            let found = Self.booksInside(input, fallbackDir: resourceDir, allowEmptyDir: dirsWithZips.contains(input))
            return found.map {
                .file(url: $0.url, resourceDir: $0.resourceDir, link: effectiveLink, coveredByFolder: isDir || coveredByWatchedScope)
            }
        }
        items += archivedBooks.map { .file(url: $0, resourceDir: $0.deletingLastPathComponent(), link: false, coveredByFolder: false) }
        #if os(macOS)
        items += linkedZipItems.map { .zipEntry(archiveURL: $0.archiveURL, entry: $0.entry, coveredByFolder: $0.coveredByFolder) }
        #endif

        var failures = archiveFailures.map { "\($0.name)：\($0.reason)" }
        var imported: [BookSummary] = []
        var importNotices: [String] = []
        var alreadyExisted = 0
        #if os(macOS)
        var linkedBookmarks: [(url: URL, bookID: String)] = []
        #endif
        let place = collection.flatMap { id in collections.first { $0.id == id }?.name } ?? String(localized: "全部")
        var itemRows: [Int: UUID] = [:]
        #if os(macOS)
        if imports.allSatisfy(\.settled), Date.now.timeIntervalSince(importsTouched) > 2 {
            imports = []
            importsStarted = .now
        }
        for (idx, item) in items.enumerated() where !item.isSnapshot {
            let file = ImportFile(name: item.displayName)
            itemRows[idx] = file.id
            imports.append(file)
            importsTouched = .now
        }
        for failure in archiveFailures {
            let file = ImportFile(name: failure.name)
            imports.append(file)
            setImport(file.id, .failed(failure.reason))
        }
        #endif
        var had = Set(books.map(\.id))
        for (idx, item) in items.enumerated() {
            if case .file(let url, _, _, _) = item, item.isSnapshot {
                openedSnapshot = url
                continue
            }
            let row = itemRows[idx]
            setImport(row, .reading)
            let scopeURL = item.scopeURL
            let scoped = scopeURL.startAccessingSecurityScopedResource()
            do {
                let book: BookSummary
                #if os(macOS)
                let needsBookmark: Bool
                #endif
                switch item {
                case .file(let url, let resDir, let link, let covered):
                    book = try await Self.importBook(
                        core,
                        path: url.path(percentEncoded: false),
                        resourceDir: resDir?.path(percentEncoded: false),
                        linkSource: link
                    )
                    #if os(macOS)
                    needsBookmark = link && !covered
                    #endif
                #if os(macOS)
                case .zipEntry(let archiveURL, let entry, let covered):
                    book = try await Self.linkZipEntry(
                        core,
                        archivePath: archiveURL.path(percentEncoded: false),
                        entryName: entry.entry,
                        entryIndex: entry.index
                    )
                    needsBookmark = !covered
                #endif
                }
                #if os(macOS)
                if needsBookmark {
                    linkedBookmarks.append((url: scopeURL, bookID: book.id))
                }
                #endif
                if let notice = core.takeImportNotice(bookId: book.id), !notice.isEmpty,
                   !importNotices.contains(notice) {
                    importNotices.append(notice)
                }
                if !had.insert(book.id).inserted {
                    setImport(row, .already(book.id))
                    alreadyExisted += 1
                } else {
                    imported.append(book)
                    AirTraffic.trackBookImported(
                        format: AirTraffic.resolveBookFormat(book.format, fileNameOrExt: item.displayName),
                        source: source
                    )
                    if let collection { try? core.setInCollection(collection: collection, book: book.id, inside: true) }
                    setImport(row, .added(book.id, line: Self.importedLine(book, place: place)))
                }
            } catch {
                failures.append("\(item.displayName)：\(Self.message(for: error))")
                failedURLs.insert(scopeURL)
                setImport(row, .failed(Self.message(for: error)))
            }
            if scoped { scopeURL.stopAccessingSecurityScopedResource() }
            #if os(iOS)
            if case .file(let url, _, _, _) = item {
                Self.removeInboxCopy(url)
            }
            #endif
        }
        #if os(macOS)
        if !linkedBookmarks.isEmpty {
            linkedAccess.rememberBatch(linkedBookmarks)
        }
        #endif
        reload()
        #if os(macOS)
        foldImports()
        if let firstNotice = importNotices.first {
            note(icon: "doc.text", firstNotice, "")
        }
        #else
        if !imported.isEmpty || failures.isEmpty {
            for archive in unpackedArchives { Self.removeInboxCopy(archive) }
        }
        let archiveExistingSummary = !archivedBooks.isEmpty && alreadyExisted > 0
            ? String(localized: "已存在 \(alreadyExisted) 本") : nil
        if !failures.isEmpty {
            if let archiveExistingSummary { failures.insert(archiveExistingSummary, at: 0) }
            if !archivedBooks.isEmpty, !imported.isEmpty {
                failures.insert(String(localized: "已导入 \(imported.count) 本书"), at: 0)
            }
            alert = failures.joined(separator: "\n")
        } else if !imported.isEmpty {
            let first = imported[0]
            let title = folder != nil ? String(localized: "导入了 \(imported.count) 本") : imported.count == 1 ? String(localized: "已导入《\(first.title)》") : String(localized: "已导入 \(imported.count) 本书")
            let detail = importNotices.first ?? archiveExistingSummary ?? folder.map { String(localized: "来自“\($0)”文件夹") } ?? String(localized: "在书架最前面")
            show(Toast(icon: folder != nil ? "folder" : "plus", title: title, detail: detail) { [weak self] in
                for book in imported { try? self?.core.deleteBook(id: book.id) }
                self?.reload()
            })
        } else if let firstNotice = importNotices.first {
            note(icon: "doc.text", firstNotice, "")
        } else if alreadyExisted > 0 {
            let title = alreadyExisted == 1 && archivedBooks.isEmpty
                ? String(localized: "这本书已在书架上")
                : String(localized: "已存在 \(alreadyExisted) 本")
            note(icon: "checkmark", title, "")
        } else if folder == nil, recordings.isEmpty, openedSnapshot == nil {
            alert = String(localized: "所选内容里没有可导入的电子书或音频文件")
        }
        #endif
        return ImportOutcome(
            imported: imported.count,
            alreadyExisted: alreadyExisted,
            failures: failures.count,
            failedURLs: failedURLs
        )
    }

    #if os(iOS)
    /// iOS copies shared files into `Documents/Inbox` and `UIDocumentPickerViewController(..., asCopy: true)`
    /// copies picked files into `tmp/<bundle>-Inbox`; the library keeps its own copy, so remove those staging copies.
    nonisolated static func removeInboxCopy(_ url: URL) {
        let fm = FileManager.default
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let path = resolved.path(percentEncoded: false)
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let inbox = docs.appending(path: "Inbox", directoryHint: .isDirectory)
                .resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            if path.hasPrefix(inbox.hasSuffix("/") ? inbox : inbox + "/") {
                try? fm.removeItem(at: resolved)
                return
            }
        }
        let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let tmpPrefix = tmp.hasSuffix("/") ? tmp : tmp + "/"
        if path.hasPrefix(tmpPrefix), resolved.deletingLastPathComponent().lastPathComponent.hasSuffix("-Inbox") {
            try? fm.removeItem(at: resolved)
        }
    }
    #endif

    /// The recordings among what was brought in: each M4B on its own, the other sound files
    /// together as one book, and a folder of sound files as one book.
    nonisolated private static func recordings(in urls: [URL]) -> ([[URL]], [URL]) {
        // Locked ones too, so 导入 can say why they won't go in.
        let isAudio = { (u: URL) in Audiobooks.extensions.contains(u.pathExtension.lowercased()) || Audiobooks.locked.contains(u.pathExtension.lowercased()) }
        var books: [[URL]] = []
        var loose: [URL] = []
        var rest: [URL] = []
        for url in urls {
            if url.hasDirectoryPath {
                let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])?
                    .compactMap { $0 as? URL } ?? []
                let audio = all.filter(isAudio)
                if !audio.isEmpty, !all.contains(where: { ["epub", "azw3", "mobi", "pdf", "txt", "md", "markdown"].contains($0.pathExtension.lowercased()) }) {
                    books.append(audio)
                } else {
                    rest.append(url)
                }
            } else if url.pathExtension.lowercased() == "m4b" {
                books.append([url])
            } else if isAudio(url) {
                loose.append(url)
            } else {
                rest.append(url)
            }
        }
        if !loose.isEmpty { books.append(loose) }
        return (books, rest)
    }

    /// A recording read and waiting on 导入有声书: its name, author, cover and
    /// the order of its files can be changed before it goes onto the shelf.
    struct PendingRecording: Identifiable {
        let id = UUID()
        var audio: AudioImport
        /// A folder's files, or loose ones: copied to a scratch folder, as the picker's access
        /// ends when the import does.
        let scratch: URL
        /// Each file's name as it was, for the list.
        var names: [String]
        /// The e-book on the shelf with the same name, to make 听读书 with afterwards.
        let match: BookSummary?
        /// Analytics import source enum (`file_picker`, `share_in`, `other`).
        let source: String
    }

    var pendingRecording: PendingRecording?

    /// A recording read: copied aside, then onto 导入有声书 to look over.
    private func importRecording(_ files: [URL], source: String = "file_picker") async {
        let scoped = files.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let scratch = FileManager.default.temporaryDirectory.appending(path: "recording-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            var copies: [URL] = []
            for url in files {
                let copy = scratch.appending(path: url.lastPathComponent)
                #if os(iOS)
                try DocumentPicker.withCoordinatedRead(url) { coordinated in
                    try FileManager.default.copyItem(at: coordinated, to: copy)
                }
                Self.removeInboxCopy(url)
                #else
                try FileManager.default.copyItem(at: url, to: copy)
                #endif
                copies.append(copy)
            }
            let folderName = files.count > 1 ? files[0].deletingLastPathComponent().lastPathComponent : nil
            let audio = try await AudioImporter.read(core, files: copies, folderName: folderName)
            let probe = Audiobook(id: "", title: audio.title, author: audio.authors.first, files: [], seconds: [])
            // Several brought in at once: one sheet after another.
            while pendingRecording != nil { try? await Task.sleep(for: .milliseconds(200)) }
            let pending = PendingRecording(
                audio: audio, scratch: scratch,
                names: audio.files.map { URL(filePath: $0.path).lastPathComponent },
                match: audiobooks.match(probe, in: books),
                source: source)
            // Import straight onto the shelf just like EPUB/PDF/TXT — no blocking confirmation modal.
            // Title, author, cover, chapter names, and e-book pairing remain editable anytime after import.
            finishRecording(pending)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            alert = "\(files.first?.lastPathComponent ?? "")：\((error as? AudiobookError)?.message ?? Self.message(for: error))"
        }
    }

    /// 完成 on 导入有声书: onto the shelf as a book of its own.
    @discardableResult
    func finishRecording(_ pending: PendingRecording) -> BookSummary? {
        defer {
            try? FileManager.default.removeItem(at: pending.scratch)
            pendingRecording = nil
        }
        let had = Set(books.map(\.id))
        do {
            let book = try core.importAudiobook(import: pending.audio)
            reload()
            if !had.contains(book.id) {
                AirTraffic.trackBookImported(
                    format: AirTraffic.resolveBookFormat(book.format, fileNameOrExt: pending.names.first),
                    source: pending.source
                )
                show(Toast(icon: "headphones", title: String(localized: "已导入《\(book.title)》"), detail: String(localized: "在书架最前面")) { [weak self] in
                    try? self?.core.deleteBook(id: book.id)
                    self?.reload()
                })
            }
            return book
        } catch {
            alert = Self.message(for: error)
            return nil
        }
    }

    /// 合成听读书 from an 有声书 on the shelf: laid against `ebook`.
    /// On macOS, defaults to quiet inline focus-first alignment without hijacking the window with a phone modal.
    func pair(_ audio: BookSummary, with ebook: BookSummary, focusChapter: Int? = nil, showSheet: Bool? = nil) {
        do {
            let a = try audiobooks.add(shelf: audio)
            #if os(macOS)
            let opensModal = showSheet ?? false
            #else
            let opensModal = showSheet ?? true
            #endif
            audiobooks.make(a, with: ebook, focusChapter: focusChapter, showSheet: opensModal)
        } catch {
            alert = Self.message(for: error)
        }
    }

    /// The e-book on the shelf that is the same book as this 有声书, not yet laid against it —
    /// or the one it was being laid against when that stopped (failed, cancelled, the app
    /// closed), so 合成 can go on.
    func ebook(for audio: BookSummary) -> BookSummary? {
        guard audio.format == .audio else { return nil }
        if let mine = audiobooks.all.first(where: { $0.id == audio.id }), let paired = mine.book {
            guard mine.made == nil, audiobooks.job?.audiobook != audio.id else { return nil }
            return books.first { $0.id == paired && $0.available }
        }
        let probe = Audiobook(id: "", title: audio.title, author: audio.authors.first, files: [], seconds: [])
        return audiobooks.match(probe, in: books.filter { $0.format != .audio })
    }

    func cancelRecording() {
        if let p = pendingRecording { try? FileManager.default.removeItem(at: p.scratch) }
        pendingRecording = nil
    }

    /// The books in a folder, all the way down. Files coming from a selected/dropped folder
    /// carry that folder as `resourceDir` so Markdown relative images can be safely embedded.
    nonisolated private static func zipsInside(_ url: URL) -> [URL] {
        guard url.hasDirectoryPath,
              let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        return all.compactMap { $0 as? URL }
            .filter { !$0.hasDirectoryPath && $0.pathExtension.lowercased() == "zip" }
            .sorted { $0.path < $1.path }
    }

    nonisolated private static func booksInside(_ url: URL, fallbackDir: URL?, allowEmptyDir: Bool = false) -> [(url: URL, resourceDir: URL?)] {
        let fm = FileManager.default
        let books: Set<String> = ["epub", "azw3", "mobi", "azw", "prc", "pdf", "txt", "md", "markdown"]
        guard url.hasDirectoryPath,
              let top = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles),
              !top.isEmpty,
              let all = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return allowEmptyDir ? [] : [(url: url, resourceDir: fallbackDir)] }
        let found = all.compactMap { $0 as? URL }.filter { books.contains($0.pathExtension.lowercased()) }
        if found.isEmpty {
            return allowEmptyDir ? [] : [(url: url, resourceDir: fallbackDir)]
        }
        return found.sorted { $0.path < $1.path }.map { (url: $0, resourceDir: url) }
    }

    private func setImport(_ id: UUID?, _ state: ImportFile.State) {
        guard let id, let i = imports.firstIndex(where: { $0.id == id }) else { return }
        imports[i].state = state
        importsTouched = .now
        if state.settled { imports[i].took = Date.now.timeIntervalSince(importsStarted) }
    }

    /// `萧红 · 已加入「全部」`.
    private static func importedLine(_ book: BookSummary, place: String) -> String {
        var parts: [String] = []
        if !book.authors.isEmpty { parts.append(book.authors.joined(separator: String(localized: "、"))) }
        parts.append(String(localized: "已加入「\(place)」"))
        return parts.joined(separator: " · ")
    }

    /// When every file went in, the card folds a few seconds later; anything that didn't stays
    /// until it's closed.
    private func foldImports() {
        guard imports.allSatisfy(\.settled), imports.allSatisfy(\.added) else { return }
        let shown = imports.map(\.id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, imports.map(\.id) == shown else { return }
            imports = []
        }
    }

    func closeImports() {
        imports.removeAll(where: \.settled)
    }

    /// Splits a catalogue author line ("曹雪芹、高鹗" / "A, B") into trimmed names.
    nonisolated static func splitAuthors(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return [] }
        return raw.split(whereSeparator: { "、,，;/".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// One file that came over Wi‑Fi 传书 or 远程书库: into the library, or why not.
    func importReceived(_ url: URL, title: String? = nil, author: String? = nil, cover: Data? = nil, source: String = "other", into collection: String? = nil) async throws -> BookSummary {
        importing += 1
        defer { importing -= 1 }
        let had = Set(books.map(\.id))
        let ext = url.pathExtension.lowercased()
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = (cleanTitle?.isEmpty == false) ? cleanTitle : nil
        let fallbackAuthors = Self.splitAuthors(author)
        if RemoteFormats.audio.contains(ext) || Audiobooks.extensions.contains(ext) || Audiobooks.locked.contains(ext) {
            var audio = try await AudioImporter.read(core, files: [url], folderName: nil)
            let stem = url.deletingPathExtension().lastPathComponent
            if let fallbackTitle, audio.title.isEmpty || audio.title == stem {
                audio.title = fallbackTitle
            }
            if audio.authors.isEmpty, !fallbackAuthors.isEmpty {
                audio.authors = fallbackAuthors
            }
            if audio.cover == nil, let cover {
                audio.cover = Self.coverJPEG(cover) ?? cover
            }
            let book = try await Self.importAudiobook(core, audio: audio)
            if let collection { try? core.setInCollection(collection: collection, book: book.id, inside: true) }
            if !had.contains(book.id) {
                AirTraffic.trackBookImported(
                    format: AirTraffic.resolveBookFormat(book.format, fileNameOrExt: url.lastPathComponent),
                    source: source
                )
            }
            reload()
            return book
        }
        let book = try await Self.importBook(
            core,
            path: url.path(percentEncoded: false),
            fallbackTitle: fallbackTitle,
            fallbackAuthors: fallbackAuthors,
            fallbackCover: cover
        )
        if let notice = core.takeImportNotice(bookId: book.id), !notice.isEmpty {
            note(icon: "doc.text", notice, "")
        }
        if let collection { try? core.setInCollection(collection: collection, book: book.id, inside: true) }
        if !had.contains(book.id) {
            AirTraffic.trackBookImported(
                format: AirTraffic.resolveBookFormat(book.format, fileNameOrExt: url.lastPathComponent),
                source: source
            )
        }
        reload()
        return book
    }

    @concurrent nonisolated private static func importAudiobook(_ core: YuyueCore, audio: AudioImport) async throws -> BookSummary {
        try core.importAudiobook(import: audio)
    }

    /// Deletes straight away; the note at the bottom can put it back.
    func delete(_ book: BookSummary) {
        let linked = isLinked(book.id)
        closeOpenBook(book.id)
        run { try core.deleteBook(id: book.id) }
        let detail = linked ? String(localized: "原文件不受影响，已保留笔记与阅读进度") : String(localized: "已保留笔记与阅读进度")
        show(Toast(icon: "trash", danger: true, title: String(localized: "已删除《\(book.title)》"), detail: detail) { [weak self] in
            self?.run { _ = try self?.core.restoreBook(id: book.id) }
        })
    }

    /// Deletes a selection in one batch; Undo restores every deleted book.
    func delete(_ books: [BookSummary]) {
        guard !books.isEmpty else { return }
        if books.count == 1 {
            delete(books[0])
            return
        }
        let anyLinked = books.contains { isLinked($0.id) }
        for book in books { closeOpenBook(book.id) }
        let ids = books.map(\.id)
        run {
            for id in ids { try core.deleteBook(id: id) }
        }
        let detail = anyLinked ? String(localized: "原文件不受影响，已保留笔记与阅读进度") : String(localized: "已保留笔记与阅读进度")
        show(Toast(icon: "trash", danger: true, title: String(localized: "已删除 \(books.count) 本书"), detail: detail) { [weak self] in
            self?.run {
                for id in ids { _ = try self?.core.restoreBook(id: id) }
            }
        })
    }

    /// Puts a book from 最近删除 back on the shelf.
    func restoreBook(_ book: BookSummary) {
        run { _ = try core.restoreBook(id: book.id) }
    }

    /// Big books take a moment to import; keep it off the main thread.
    @concurrent nonisolated static func importBook(
        _ core: YuyueCore,
        path: String,
        resourceDir: String? = nil,
        fallbackTitle: String? = nil,
        fallbackAuthors: [String] = [],
        fallbackCover: Data? = nil,
        linkSource: Bool = false
    ) async throws -> BookSummary {
        let inputURL = URL(filePath: path)
        let performImport: (URL) throws -> BookSummary = { url in
            let resolvedPath = url.path(percentEncoded: false)
            if let size = (try? FileManager.default.attributesOfItem(atPath: resolvedPath)[.size] as? NSNumber)?.int64Value, size == 0 {
                throw CoreError.Empty
            }
            let stem = url.deletingPathExtension().lastPathComponent
            var book = if let resourceDir {
                linkSource
                    ? try core.linkBookInDir(path: resolvedPath, resourceDir: resourceDir)
                    : try core.importBookInDir(path: resolvedPath, resourceDir: resourceDir)
            } else {
                linkSource
                    ? try core.linkBook(path: resolvedPath)
                    : try core.importBook(path: resolvedPath)
            }
            if book.format == .pdf {
                return try Self.enrichPDF(core, book: book, url: url, fallbackTitle: fallbackTitle, fallbackAuthors: fallbackAuthors, fallbackCover: fallbackCover)
            }
            let needsTitle = fallbackTitle != nil && (book.title.isEmpty || book.title == stem)
            let needsAuthors = !fallbackAuthors.isEmpty && book.authors.isEmpty
            if needsTitle || needsAuthors {
                let nextTitle = needsTitle ? (fallbackTitle ?? book.title) : book.title
                let nextAuthors = needsAuthors ? fallbackAuthors : book.authors
                if let edited = try? core.editBookInfo(book: book.id, title: nextTitle, authors: nextAuthors) {
                    book = edited
                }
            }
            return book
        }
        #if os(iOS)
        return try DocumentPicker.withCoordinatedRead(inputURL, performImport)
        #else
        return try performImport(inputURL)
        #endif
    }

    @concurrent nonisolated private static func unzipAudiobook(_ core: YuyueCore, zip: String, into: String) async -> [String] {
        #if os(iOS)
        return (try? DocumentPicker.withCoordinatedRead(URL(filePath: zip)) { coordinated in
            try core.audiobookUnzip(path: coordinated.path(percentEncoded: false), into: into)
        }) ?? []
        #else
        return (try? core.audiobookUnzip(path: zip, into: into)) ?? []
        #endif
    }

    @concurrent nonisolated private static func unzipBooks(_ core: YuyueCore, zip: String, into: String) async throws -> BookArchive {
        #if os(iOS)
        return try DocumentPicker.withCoordinatedRead(URL(filePath: zip)) { coordinated in
            try core.unzipBooks(path: coordinated.path(percentEncoded: false), into: into)
        }
        #else
        return try core.unzipBooks(path: zip, into: into)
        #endif
    }

    @concurrent nonisolated private static func inspectBookArchive(_ core: YuyueCore, zip: String) async throws -> BookArchiveEntries {
        try core.inspectBookArchive(path: zip)
    }

    @concurrent nonisolated static func linkZipEntry(
        _ core: YuyueCore,
        archivePath: String,
        entryName: String,
        entryIndex: UInt32
    ) async throws -> BookSummary {
        let book = try core.linkZipEntry(archivePath: archivePath, entryName: entryName, entryIndex: entryIndex)
        if book.format == .pdf, let orig = try? core.originalFile(bookId: book.id) {
            return try Self.enrichPDF(core, book: book, url: URL(filePath: orig))
        }
        return book
    }

    nonisolated private static func enrichPDF(
        _ core: YuyueCore,
        book: BookSummary,
        url: URL,
        fallbackTitle: String? = nil,
        fallbackAuthors: [String] = [],
        fallbackCover: Data? = nil
    ) throws -> BookSummary {
        guard book.readMinutes == 0 else { return book }
        do {
            var info = try PdfInfoReader.read(url)
            if info.title == nil, let fallbackTitle { info.title = fallbackTitle }
            if info.authors.isEmpty, !fallbackAuthors.isEmpty { info.authors = fallbackAuthors }
            if info.cover == nil, let fallbackCover { info.cover = Self.coverJPEG(fallbackCover) ?? fallbackCover }
            return try core.setPdfInfo(bookId: book.id, info: info)
        } catch {
            try? core.deleteBook(id: book.id)
            throw error
        }
    }

    /// Returns an app-defined localized description when `error` is one of Yuyue's own typed errors.
    /// Never dumps raw system `NSError` or framework strings.
    static func appErrorMessage(for error: Error) -> String? {
        switch error {
        case let e as CompanionError: return e.errorDescription
        case let e as CloudVoice.Failure: return e.errorDescription
        case let e as CloneEngine.Failure: return e.errorDescription
        case let e as CardVoiceError: return e.errorDescription
        case let e as KokoroError: return e.errorDescription
        case let e as NoteExport.Failure: return e.errorDescription
        case let e as RemoteError: return e.errorDescription
        case let e as OpenRouterSignIn.Failure: return e.errorDescription
        case let e as DocumentPickerError: return e.errorDescription
        case let e as Feedback.Problem: return e.errorDescription
        case let e as SyncError: return Sync.message(for: e)
        case let e as AudiobookError: return e.message
        default: return nil
        }
    }

    /// Maps an arbitrary error to a calm user-facing Chinese message, using `fallback` for raw OS/framework errors.
    static func userMessage(for error: Error, fallback: String = String(localized: "操作未能完成，请稍后重试")) -> String {
        if isOutOfSpace(error) { return String(localized: "存储空间不足，请清理空间后重试") }
        if let lost = offline(error) { return lost }
        if let known = appErrorMessage(for: error), !known.isEmpty { return known }
        if error is CoreError { return message(for: error) }
        return fallback
    }

    /// Nonisolated variant for background `@concurrent` synthesis/transcription workers.
    nonisolated static func backgroundErrorMessage(for error: Error, fallback: String) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return String(localized: "当前未连接网络，请联网后重试")
            case .networkConnectionLost, .timedOut:
                return String(localized: "网络连接中断，请恢复网络后重试")
            default:
                break
            }
        }
        switch error {
        case let e as CompanionError: return e.errorDescription ?? fallback
        case let e as CloudVoice.Failure: return e.errorDescription ?? fallback
        case let e as CloneEngine.Failure: return e.errorDescription ?? fallback
        case let e as CardVoiceError: return e.errorDescription ?? fallback
        case let e as KokoroError: return e.errorDescription ?? fallback
        case let e as NoteExport.Failure: return e.errorDescription ?? fallback
        case let e as RemoteError: return e.errorDescription ?? fallback
        case let e as Feedback.Problem: return e.errorDescription ?? fallback
        default: return fallback
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? PdfInfoReader.Failure {
            return error == .locked ? String(localized: "此 PDF 受密码保护，无法打开") : String(localized: "无法读取此 PDF 文件")
        }
        if isOutOfSpace(error) { return String(localized: "存储空间不足，请清理空间后重试") }
        if let lost = offline(error) { return lost }
        if isPermissionDenied(error) {
            #if os(iOS)
            return String(localized: "没有权限读取这个文件，请重新从「导入」选择")
            #else
            return String(localized: "没有权限读取此文件，请从访达拖入或通过「导入」重新选择")
            #endif
        }
        if let known = appErrorMessage(for: error), !known.isEmpty { return known }
        guard let error = error as? CoreError else { return String(localized: "操作未能完成，请稍后重试") }
        switch error {
        case .Unsupported: return String(localized: "不支持这种文件，目前能打开 EPUB、PDF、MOBI、AZW3、TXT、MD")
        case .Protected: return String(localized: "此书受 DRM 版权保护，暂无法打开")
        case .Empty: return String(localized: "这个文件是空的，里面没有内容")
        case .TooLarge: return String(localized: "文件体积过大，暂无法导入")
        case .PasswordProtected: return String(localized: "此压缩包受密码保护，无法打开")
        case .PermissionDenied:
            #if os(iOS)
            return String(localized: "没有权限读取这个文件，请重新从「导入」选择")
            #else
            return String(localized: "没有权限读取此文件，请从访达拖入或通过「导入」重新选择")
            #endif
        case .OutOfSpace: return String(localized: "磁盘空间不足，请清理空间后重新导入")
        case .BadBook: return String(localized: "无法读取此书，文件可能已损坏或格式不匹配")
        case .NotFound: return String(localized: "找不到此书文件，可能已被移动或删除。请从书架移除后重新导入。")
        case .Io: return String(localized: "读写文件失败，请确认文件可用后重试")
        case .Db: return String(localized: "本地书库读写异常，请重启语阅后重试")
        case .Invalid(let message):
            let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? String(localized: "文件格式或内容异常，无法处理") : clean
        }
    }

    /// The disk is full, whichever layer said so.
    static func isOutOfSpace(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError { return true }
        if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOSPC) { return true }
        if let under = e.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(under) }
        return false
    }

    /// Permission denied from Cocoa/FileCoordinator/POSIX, whichever layer wrapped it.
    static func isPermissionDenied(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain,
           e.code == NSFileReadNoPermissionError || e.code == NSFileWriteNoPermissionError {
            return true
        }
        if e.domain == NSPOSIXErrorDomain,
           e.code == Int(EACCES) || e.code == Int(EPERM) {
            return true
        }
        if let under = e.userInfo[NSUnderlyingErrorKey] as? Error { return isPermissionDenied(under) }
        return false
    }

    /// The network went, or was never there: said plainly, with what happens next.
    static func offline(_ error: Error) -> String? {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet?: String(localized: "当前未连接网络，请联网后重试")
        case .networkConnectionLost?, .timedOut?: String(localized: "网络连接中断，下载未完成。恢复网络后请重试。")
        default: nil
        }
    }

    #if os(macOS)
    private static let cachedDeviceName: String = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    #endif

    static var deviceName: String {
        #if os(macOS)
        cachedDeviceName
        #else
        UIDevice.current.name
        #endif
    }

    private static var platform: String {
        #if os(macOS)
        "macos"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "ipados" : "ios"
        #endif
    }

    /// `iPhone`, `iPad`, `Mac`: for 这台 iPhone.
    static var platformWord: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.model
        #endif
    }
}

extension BookSummary: @retroactive Identifiable {}

extension Notification.Name {
    /// A book was deleted or stripped to record-only: open windows for it close without writing back.
    static let bookRemoved = Notification.Name("yuyue.bookRemoved")
}

/// One row of 正在导入.
struct ImportFile: Identifiable, Equatable {
    let id = UUID()
    let name: String
    var state = State.waiting
    /// Seconds from the start of the batch until it settled, for 还要几秒.
    var took: TimeInterval?

    enum State: Equatable {
        case waiting, reading
        case added(String, line: String)
        /// The same file, by its contents, was already on the shelf.
        case already(String)
        case failed(String)

        var settled: Bool { self != .waiting && self != .reading }
    }

    var settled: Bool { state.settled }
    var added: Bool { if case .added = state { true } else { false } }
}
