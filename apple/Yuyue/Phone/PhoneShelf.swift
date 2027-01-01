#if os(iOS)
import SwiftUI
import YuyueCore

/// 书架 on the phone: the books being read across the top, to read or listen on at a tap; all
/// the books below, in an order. The title names where the shelf is — 书, 进度, 有声, 播客 or one
/// of your 合集 — and a tap on it (or, scrolled, on the chip at the top left) opens the panel
/// that goes to another.
struct PhoneShelf: View {
    @State private var confirming: YYConfirm?
    @State private var pendingCellularDownload: BookSummary?
    @Bindable var library: Library
    /// When non-nil, locks this view to a dedicated standalone bottom tab (播客, 有声, or 进度)
    /// without the shelf place switcher or mutating `chrome`'s 书架 tab title/icon.
    let fixedPlace: ShelfPlace?
    @Environment(PhoneChrome.self) private var chrome
    @AppStorage(NowPlayingBarPrefs.key) private var showNowPlayingBar = true
    @State private var filter: ShelfFilter
    @AppStorage("shelf.sort") private var sortName = "recent"
    @State private var importerShown = false
    @State private var feedbackShown = false
    @State private var importShown = false
    @State private var pendingImportAction: PendingImportAction?
    @State private var wifiShown = false
    @State private var remoteShown = false
    @State private var watchShown = false
    @State private var syncShown = false

    private enum PendingImportAction {
        case files, wifi, remote, watch
    }
    /// The places panel, and whether it grew out of the title or the chip.
    @State private var panelFrom: PanelFrom?
    /// The title and the chip, in global coordinates, for the panel to grow out of.
    @State private var titleFrameBox = ShelfTitleFrameBox()
    @State private var chipFrame: CGRect = .zero
    /// Scrolled past the title: the chip shows at the top left.
    @State private var scrolled = false
    /// Scrolled past the top podcast tabletop card: the floating `.mob-np` mini player bar appears above the tab bar.
    @State private var podcastScrolled = false
    @State private var openedPodcastIssueID: String?
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: BookCollection?
    /// Back to the top when going to another place.
    @State private var scrollTopTick = 0
    /// 进度's order, the one its cards keep.
    @AppStorage("books.sort") private var bookSort = BookSort.recent
    @State private var editing: BookSummary?
    /// 书: which of 在读 · 想读 · 读过 · 搁置 · 弃读, and the book whose page is open.
    @State private var bookStatus = ReadingStatus.reading
    @State private var showing: String?
    @State private var deletingRecord: BookSummary?
    private struct BatchCollectionPick: Identifiable {
        let id = UUID()
        let bookIDs: [String]
    }

    @State private var picking: BookSummary?
    @State private var batchPicking: BatchCollectionPick?
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @AppStorage("shelf.showProgress") private var showProgress = true
    @AppStorage("shelf.coverSize") private var coverSize = 100.0
    @AppStorage(ShelfStylePrefs.viewKey) private var viewStyleRaw = ShelfViewStyle.grid.rawValue
    @AppStorage(ShelfStylePrefs.woodKey) private var woodLedge = false
    @AppStorage(EInk.key) private var eink = false
    private var viewStyle: ShelfViewStyle { ShelfViewStyle.of(viewStyleRaw) }
    /// Regular width (iPhone Duo open, iPad): a fixed even grid, 继续 above it, the welcome in two columns.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The shelf's own width, for the grid's column count and the welcome's stacked rows.
    @State private var width: CGFloat = 0
    /// iPhone Duo half folded: the fold and the grid's horizontal span, both in global coordinates.
    @State private var fold: CGRect?
    @State private var gridSpan = HorizontalSpan.zero
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(BottomNavPrefs.key) private var rawTabs = BottomNavPrefs.defaultRaw
    @AppStorage(BottomNavPrefs.shelfHiddenKey) private var rawHiddenShelfSubs = BottomNavPrefs.defaultHiddenShelfRaw
    @State private var noteCounts: (marks: Int, books: Int) = (0, 0)
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var navConfig: BottomNavConfig { BottomNavPrefs.config(tabsRaw: rawTabs, hiddenShelfRaw: rawHiddenShelfSubs) }
    private var foldedKinds: [ShelfPlace] { BottomNavPrefs.foldedShelfPlaces(navConfig) }
    private var hasSwitcher: Bool { fixedPlace == nil && (foldedKinds.count > 1 || !library.collections.isEmpty) }

    init(library: Library, fixedPlace: ShelfPlace? = nil) {
        self.library = library
        self.fixedPlace = fixedPlace
        let restored: ShelfPlace
        if let fixedPlace {
            restored = fixedPlace
        } else {
            let tabsRaw = UserDefaults.standard.string(forKey: BottomNavPrefs.key)
            let hiddenRaw = UserDefaults.standard.string(forKey: BottomNavPrefs.shelfHiddenKey)
            let cfg = BottomNavPrefs.config(tabsRaw: tabsRaw, hiddenShelfRaw: hiddenRaw)
            let folded = BottomNavPrefs.foldedShelfPlaces(cfg)
            let saved = ShelfPlace.parse(UserDefaults.standard.string(forKey: ShelfPlace.prefKey))
            restored = ShelfPlace.resolveValid(saved, foldedPlaces: folded, collectionIDs: Set(library.collections.map(\.id)))
        }
        switch restored {
        case .books:
            _filter = State(initialValue: .all)
            _kind = State(initialValue: .all)
        case .progress:
            _filter = State(initialValue: .all)
            _kind = State(initialValue: .books)
        case .podcasts:
            _filter = State(initialValue: .all)
            _kind = State(initialValue: .podcasts)
        case .audio:
            _filter = State(initialValue: .all)
            _kind = State(initialValue: .audio)
        case .notes:
            _filter = State(initialValue: .all)
            _kind = State(initialValue: .notes)
        case .collection(let id):
            _filter = State(initialValue: .collection(id))
            _kind = State(initialValue: .all)
        }
    }

    private var regular: Bool { sizeClass == .regular }
    private var inset: CGFloat { regular ? 32 : 20 }

    private var sort: ShelfSort {
        get { ShelfSort.allCases.first { "\($0)" == sortName } ?? .recent }
    }

    var body: some View {
        Group {
            if kind == .notes {
                PhoneNotes(
                    library: library,
                    onOpenPlace: hasSwitcher ? { openPanel(.title) } : nil,
                    placeTitleHidden: panelFrom == .title,
                    onPlaceTitleFrame: { titleFrameBox.frame = $0 }
                )
            } else {
                NavigationStack {
                    Group {
                        if regular, library.shelfBooks.isEmpty, place == .books {
                            welcomeSplit
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        placeHeader
                                        PhoneShelfSyncIndicator(sync: library.sync, tint: tint) {
                                            syncShown = true
                                        }
                                    }
                                    .padding(.horizontal, inset)
                                    .padding(.top, 14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                        } else {
                            shelf
                        }
                    }
                    .background(YYColor.bg)
                    .background {
                        GeometryReader { g in
                            let f = InnerDisplay.isOn(sizeClass) ? InnerDisplay.fold(in: g, layoutDirectionBehavior: .fixed) : nil
                            let global = f.map { $0.offsetBy(dx: g.frame(in: .global).minX, dy: 0) }
                            Color.clear
                                .onAppear { fold = global }
                                .onChange(of: global) { _, v in fold = v }
                        }
                        .ignoresSafeArea()
                    }
                    .toolbar { toolbar }
                    // The title is the shelf's own, at the very top; the bar only while picking books.
                    .toolbar(selecting ? .visible : .hidden, for: .navigationBar)
                    .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
                    #if DEBUG
                    .onAppear {
                        switch UserDefaults.standard.string(forKey: "debugPlace") {
                        case "podcasts", "podcast": kind = .podcasts
                        case "progress", "books": kind = .books
                        case "audio": kind = .audio
                        case "notes": kind = .notes
                        default: break
                        }
                        if UserDefaults.standard.bool(forKey: "debugPlacePanel") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                openPanel(.title)
                            }
                        }
                    }
                    #endif
                    .safeAreaInset(edge: .bottom) {
                        if selecting {
                            selectionBar
                        } else if showNowPlayingBar,
                                  ((kind == .podcasts && podcastScrolled) || (kind != .podcasts && library.podcastHub.isPlaying && library.nowPlaying == nil)),
                                  let activeEp = library.podcastHub.activeIssue ?? library.podcastHub.deskIssues.first ?? library.podcastHub.allIssues.first {
                            PhonePodcastMiniPlayerBar(
                                library: library,
                                issue: activeEp,
                                collapsed: Binding(
                                    get: { chrome.nowPlayingCollapsed },
                                    set: { chrome.nowPlayingCollapsed = $0 }
                                ),
                                onDismiss: { library.podcastHub.stop() }
                            ) {
                                if kind == .podcasts {
                                    openedPodcastIssueID = activeEp.id
                                } else {
                                    library.podcastHub.requestedOpenIssueID = activeEp.id
                                }
                            }
                            .padding(.top, 14)
                            .padding(.bottom, 12)
                            .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .scale(scale: 0.97)).combined(with: .opacity))
                        }
                    }

                    .navigationDestination(isPresented: $wifiShown) { PhoneWifi(library: library) }
                    .navigationDestination(isPresented: $remoteShown) { PhoneRemoteStart(library: library) }
                    .navigationDestination(isPresented: $watchShown) { PhoneWatchedFolder(library: library) }
                    .navigationDestination(isPresented: $syncShown) { PhoneSync(library: library) }
                    .navigationDestination(item: $showing) { id in
                        BookRecordPage(library: library, bookID: id) { book, intent in open(book, intent) } pickCollection: { picking = $0 }
                            .toolbar(.hidden, for: .tabBar)
                    }
                    .deletingRecord($deletingRecord, library: library)
                }
            }
        }
        // The 书架 tab wears its active place: 进度, 播客, 有声, 笔记 or the 合集, with its symbol.
        .onChange(of: "\(info(place).name)|\(info(place).symbol)", initial: true) { _, _ in
            guard fixedPlace == nil else { return }
            let now = info(place)
            chrome.shelfName = place == .books ? nil : now.name
            chrome.shelfSymbol = place == .books ? nil : now.symbol
        }
        // If a shelf sub-place is promoted to bottom bar or hidden in Settings, cleanly return to 书.
        .onChange(of: foldedKinds, initial: true) { _, allowed in
            guard fixedPlace == nil else { return }
            chrome.shelfHasSwitcher = hasSwitcher
            if !hasSwitcher {
                chrome.switching = false
                panelFrom = nil
            }
            if case .collection = place { return }
            if !allowed.contains(place) {
                filter = .all
                kind = .all
                UserDefaults.standard.set(ShelfPlace.books.storageKey, forKey: ShelfPlace.prefKey)
            }
        }
        .onChange(of: library.collections.map(\.id)) { _, ids in
            guard fixedPlace == nil, case .collection(let id) = place, !ids.contains(id) else { return }
            filter = .all
            kind = .all
            UserDefaults.standard.set(ShelfPlace.books.storageKey, forKey: ShelfPlace.prefKey)
        }
        .task(id: foldedKinds.contains(.notes) ? library.books.map(\.id) : []) {
            guard foldedKinds.contains(.notes) else { return }
            noteCounts = await Self.loadNoteCounts(core: library.core, availableIDs: Set(library.books.filter(\.available).map(\.id)))
        }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { _ in
            guard foldedKinds.contains(.notes) else { return }
            let core = library.core
            let availableIDs = Set(library.books.filter(\.available).map(\.id))
            Task {
                noteCounts = await Self.loadNoteCounts(core: core, availableIDs: availableIDs)
            }
        }
        .sheet(isPresented: $feedbackShown) {
            FeedbackForm { feedbackShown = false }
        }
        .sheet(isPresented: $importShown, onDismiss: {
            guard let action = pendingImportAction else { return }
            pendingImportAction = nil
            switch action {
            case .files: importerShown = true
            case .wifi: wifiShown = true
            case .remote: remoteShown = true
            case .watch: watchShown = true
            }
        }) {
            PhoneImportSheet(watching: library.watched.name) {
                pendingImportAction = .files
                importShown = false
            } overWifi: {
                pendingImportAction = .wifi
                importShown = false
            } remote: {
                pendingImportAction = .remote
                importShown = false
            } watch: {
                pendingImportAction = .watch
                importShown = false
            }
        }
        .yyFilePicker(
            isPresented: $importerShown,
            contentTypes: Library.iOSImportTypes,
            allowsMultipleSelection: true,
            onPick: { urls in
                Task { await library.importFiles(urls, into: currentCollection) }
            },
            onFailure: { error in
                library.alert = Library.message(for: error)
            }
        )
        .overlay { placesLayer }
        .yyPrompt(String(localized: "新建合集"), message: String(localized: "输入合集名称，创建后可把书籍加入合集。"),
                  text: $newName, prompt: String(localized: "合集名称"), isPresented: $naming,
                  confirm: String(localized: "创建")) {
            let name = newName.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, let id = library.createCollection(name) { go(.collection(id)) }
            naming = false
        }
        .yyPrompt(String(localized: "重命名合集"), text: $newName, prompt: String(localized: "合集名称"),
                  isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                  confirm: String(localized: "保存")) {
            let name = newName.trimmingCharacters(in: .whitespaces)
            if let c = renaming, !name.isEmpty, name != c.name { library.renameCollection(c.id, to: name) }
            renaming = nil
        }
        .sheet(item: $editing) { book in
            PhoneBookInfo(library: library, book: book)
        }
        .sheet(item: $picking) { book in
            CollectionPicker(library: library, bookID: book.id) { picking = nil }
                .frame(maxWidth: .infinity)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.bg)
        }
        .sheet(item: $batchPicking, onDismiss: {
            let visibleIDs = Set(shown.map(\.id))
            selected.formIntersection(visibleIDs)
            if shown.isEmpty { stopSelecting() }
        }) { pick in
            CollectionPicker(library: library, bookIDs: pick.bookIDs) { batchPicking = nil }
                .frame(maxWidth: .infinity)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.bg)
        }
        .yyConfirm($confirming)
        .alert(
            String(localized: "使用移动网络下载？"),
            isPresented: Binding(get: { pendingCellularDownload != nil }, set: { if !$0 { pendingCellularDownload = nil } }),
            presenting: pendingCellularDownload
        ) { book in
            Button(String(localized: "下载")) {
                pendingCellularDownload = nil
                downloadFromSync(book)
            }
            Button(String(localized: "取消"), role: .cancel) {
                pendingCellularDownload = nil
            }
        } message: { book in
            Text("当前未连接 Wi‑Fi，将使用移动网络下载《\(book.title)》。")
        }
        .airTrafficScreen(kind == .podcasts ? "Podcasts" : (kind == .notes ? "Notes" : "Shelf"))
        .onChange(of: kind, initial: true) { _, new in
            guard fixedPlace == nil else { return }
            chrome.onPodcasts = (new == .podcasts)
            chrome.onNotes = (new == .notes)
        }
    }

    /// Everything but the regular-width welcome, in one scroll.
    private var shelf: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("shelf-top")
                    placeHeader
                        .padding(.horizontal, inset)
                        .padding(.top, 14)
                    if !selecting && kind != .podcasts && kind != .notes {
                        PhoneShelfSyncIndicator(sync: library.sync, tint: tint) {
                            syncShown = true
                        }
                        .padding(.horizontal, inset)
                        .padding(.top, 10)
                    }
                    if let book = continuing {
                        continueRow(book)
                            .padding(.horizontal, inset)
                            .padding(.top, 18)
                    }
                    if readingRowShown {
                        readingRow.padding(.top, 28)
                    }
                    if kind == .podcasts {
                        Color.clear.frame(height: 18)
                        PhonePodcasts(library: library, externalOpenedIssueID: $openedPodcastIssueID)
                    } else if kind == .books {
                        Color.clear.frame(height: 18)
                        PhoneBooks(library: library, status: $bookStatus, deleting: $deletingRecord) { showing = $0 } read: { open($0, nil) } pick: { picking = $0 }
                    } else if library.shelfBooks.isEmpty, place == .books {
                        welcome
                    } else {
                        let visibleBooks = shown
                        if visibleBooks.isEmpty {
                            Color.clear.frame(height: 18)
                            empty
                        } else {
                            Color.clear.frame(height: 18)
                            // 全部, how many, view style, and their order — as 在读's own row above.
                            HStack(spacing: 12) {
                                Text("全部").font(.subheadline.weight(.semibold)).foregroundStyle(YYColor.t1)
                                Text(String(localized: "\(visibleBooks.count) 本")).font(.footnote).foregroundStyle(YYColor.t3)
                                Spacer()
                                shelfStyleMenu
                                sortMenu
                            }
                            .padding(.horizontal, inset)
                            .padding(.bottom, 12)
                            grid(visibleBooks)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
                .padding(.bottom, 24)
                .background(alignment: .top) { YYScrollOffsetAnchor() }
            }
            .yyScrollOffsetContainer()
            .onChange(of: scrollTopTick) {
                scrollProxy.scrollTo("shelf-top", anchor: .top)
            }
            // Past the title, its chip takes its place at the top left.
            .yyOnScrollOffsetPast(72, includeTopInset: true) { past in
                withAnimation(YYMotion.standard) { scrolled = past }
            }
            // Past the top active podcast card (> 160pt), the floating `.mob-np` mini player bar slides in above the tab bar.
            .yyOnScrollOffsetPast(160, includeTopInset: true) { past in
                withAnimation(YYMotion.standard) { podcastScrolled = past }
            }
        }
    }

    /// The covers (or list rows / spine rows when 列表视图 / 书脊排列 is active, with optional 浅木层板).
    @ViewBuilder private func grid(_ books: [BookSummary]) -> some View {
        if viewStyle == .list {
            LazyVStack(spacing: 0) {
                ForEach(Array(books.enumerated()), id: \.element.id) { idx, book in
                    if idx > 0 {
                        Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.leading, 14)
                    }
                    listRow(book)
                }
            }
            .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
            .overlay(
                RoundedRectangle(cornerRadius: YYRadius.block)
                    .strokeBorder(YYColor.line, lineWidth: 0.5)
            )
            .animation(YYMotion.layout, value: books.map(\.id))
            .padding(.horizontal, inset)
            .measuringGridSpan($gridSpan)
        } else if viewStyle == .spine {
            let innerW = max(160, (width > 0 ? width : 360) - inset * 2)
            let scale = CGFloat(coverSize / 100.0)
            let rows = SpineMetrics.packRows(books, maxWidth: innerW, scale: scale)
            LazyVStack(alignment: .leading, spacing: woodLedge ? 16 : 20) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    PhoneSpineShelfRow(
                        books: row,
                        scale: scale,
                        showProgress: showProgress,
                        woodLedge: woodLedge,
                        selecting: selecting,
                        selected: selected,
                        downloading: library.sync.downloadingBooks,
                        tap: { book in
                            if selecting {
                                if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
                            } else {
                                open(book, nil)
                            }
                        },
                        menu: { actions(for: $0) }
                    )
                }
            }
            .animation(YYMotion.layout, value: books.map(\.id))
            .padding(.horizontal, inset)
            .measuringGridSpan($gridSpan)
        } else if regular, let fold, gridSpan.width > 0, fold.minX > gridSpan.minX, fold.maxX < gridSpan.maxX {
            let left = books.enumerated().filter { $0.offset % 4 < 2 }.map(\.element)
            let right = books.enumerated().filter { $0.offset % 4 >= 2 }.map(\.element)
            let half = [GridItem](repeating: GridItem(.flexible(), spacing: 28, alignment: .top), count: 2)
            HStack(alignment: .top, spacing: 0) {
                LazyVGrid(columns: half, alignment: .leading, spacing: 32) {
                    ForEach(left) { cell($0) }
                }
                .padding(.horizontal, inset)
                .frame(width: max(0, fold.minX - gridSpan.minX))
                Color.clear.frame(width: fold.width)
                LazyVGrid(columns: half, alignment: .leading, spacing: 32) {
                    ForEach(right) { cell($0) }
                }
                .padding(.horizontal, inset)
                .frame(width: max(0, gridSpan.maxX - fold.maxX))
            }
            .animation(YYMotion.layout, value: books.map(\.id))
            .measuringGridSpan($gridSpan)
        } else if woodLedge {
            let innerW = max(160, (width > 0 ? width : 360) - inset * 2)
            let colGap: CGFloat = regular ? 28 : 18
            let colCount: Int = regular
                ? (width >= 900 ? 6 : 4)
                : max(1, Int((innerW + colGap) / (96 * CGFloat(coverSize / 100.0) + colGap)))
            let rows = stride(from: 0, to: books.count, by: colCount).map { i in
                Array(books[i ..< min(i + colCount, books.count)])
            }
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .bottom, spacing: colGap) {
                            ForEach(row) { book in
                                cell(book).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if row.count < colCount {
                                ForEach(0 ..< (colCount - row.count), id: \.self) { _ in
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                        ShelfWoodLedge()
                    }
                }
            }
            .animation(YYMotion.layout, value: books.map(\.id))
            .padding(.horizontal, inset)
            .measuringGridSpan($gridSpan)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: regular ? 32 : 22) {
                ForEach(books) { book in
                    cell(book).transition(YYMotion.reduce ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                }
            }
            // Sorted or filtered another way, each book moves to its new place.
            .animation(YYMotion.layout, value: books.map(\.id))
            .padding(.horizontal, inset)
            .measuringGridSpan($gridSpan)
        }
    }

    /// Compact: as many covers as fit. Regular: an even count, so the covers fall either side of
    /// iPhone Duo's fold — 6 across a wide shelf, else 4.
    private var columns: [GridItem] {
        guard regular else {
            // 设置 · 外观 · 书架封面大小: 100 is the size it always had.
            let k = coverSize / 100
            return [GridItem(.adaptive(minimum: 96 * k, maximum: 130 * k), spacing: 18, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 28, alignment: .top), count: width >= 900 ? 6 : 4)
    }

    // MARK: What is shown

    private var currentCollection: String? {
        if case .collection(let id) = filter { id } else { nil }
    }

    /// 书 · 进度 · 播客 · 有声 · 笔记, within what the title picked.
    @State private var kind: Kind
    private enum Kind: CaseIterable { case all, books, podcasts, audio, notes
        var name: String {
            switch self {
            case .all: String(localized: "书")
            case .books: String(localized: "进度")
            case .podcasts: String(localized: "播客")
            case .audio: String(localized: "有声")
            case .notes: String(localized: "笔记")
            }
        }
    }

    private var shown: [BookSummary] {
        var books = library.shelfBooks
        switch filter {
        case .status(let s): books = books.filter { $0.status == s }
        case .collection(let id): books = books.filter { $0.collections.contains(id) }
        default: break
        }
        switch kind {
        case .all: break
        case .books: break
        case .audio: books = books.filter(library.hasAudio)
        case .podcasts, .notes: return []
        }
        return sort.sorted(books)
    }

    private var reading: [BookSummary] {
        guard filter == .all else { return [] }
        return library.shelfBooks.filter { b in
            guard b.status == .reading else { return false }
            return switch kind {
            case .all: true
            case .books: true
            case .audio: library.hasAudio(b)
            case .podcasts, .notes: false
            }
        }
    }

    /// 继续 (regular width only): the book last opened that has been begun and isn't finished.
    private var continuing: BookSummary? {
        guard regular, filter == .all, !selecting, kind != .podcasts, kind != .notes else { return nil }
        return library.shelfBooks
            .filter { b in
                guard b.available, b.status != .finished, b.progress > 0 || b.openedAt != nil else { return false }
                return kind != .audio || library.hasAudio(b)
            }
            .max { ($0.openedAt ?? 0) < ($1.openedAt ?? 0) }
    }

    /// 在读, without the book 继续 already shows.
    private var readingShown: [BookSummary] {
        guard let id = continuing?.id else { return reading }
        return reading.filter { $0.id != id }
    }

    // MARK: Top

    // MARK: Places

    enum PanelFrom { case title, chip }

    /// Where the shelf is now.
    private var place: ShelfPlace {
        if case .collection(let id) = filter { return .collection(id) }
        return switch kind {
        case .all: .books
        case .books: .progress
        case .audio: .audio
        case .podcasts: .podcasts
        case .notes: .notes
        }
    }

    private func go(_ to: ShelfPlace) {
        if fixedPlace == nil {
            UserDefaults.standard.set(to.storageKey, forKey: ShelfPlace.prefKey)
        }
        withAnimation(YYMotion.layout) {
            switch to {
            case .books: filter = .all; kind = .all
            case .progress: filter = .all; kind = .books
            case .audio: filter = .all; kind = .audio
            case .podcasts: filter = .all; kind = .podcasts
            case .notes: filter = .all; kind = .notes
            case .collection(let id): filter = .collection(id); kind = .all
            }
        }
        scrollTopTick &+= 1
    }

    private func info(_ p: ShelfPlace) -> PlaceInfo {
        switch p {
        case .books:
            let all = library.shelfBooks
            let reading = all.count { $0.status == .reading }
            return PlaceInfo(place: p, name: String(localized: "书"), symbol: "book",
                             short: String(localized: "\(all.count) 本"),
                             meta: [String(localized: "\(all.count) 本"), String(localized: "在读 \(reading)")])
        case .progress:
            let kept = library.keptBooks
            let reading = kept.count { $0.status == .reading }
            let want = kept.count { $0.status == .want }
            return PlaceInfo(place: p, name: String(localized: "进度"), symbol: "bookmark",
                             short: String(localized: "在读 \(reading)"),
                             meta: [String(localized: "在读 \(reading)"), String(localized: "想读 \(want)")])
        case .audio:
            let audio = library.shelfBooks.filter(library.hasAudio)
            let listening = audio.count { $0.status == .reading }
            return PlaceInfo(place: p, name: String(localized: "有声"), symbol: "headphones",
                             short: listening > 0 ? String(localized: "在听 \(listening)") : String(localized: "\(audio.count) 本"),
                             meta: [String(localized: "\(audio.count) 本"), String(localized: "在听 \(listening)")])
        case .podcasts:
            let fresh = library.podcastHub.deskIssues.count
            let channels = library.podcastHub.channels.count
            return PlaceInfo(place: p, name: String(localized: "播客"), symbol: "asset.radio",
                             short: fresh > 0 ? String(localized: "\(fresh) 期新") : String(localized: "\(channels) 档"),
                             meta: [String(localized: "\(channels) 档频道"), String(localized: "\(fresh) 期未听")],
                             fresh: fresh > 0)
        case .notes:
            return PlaceInfo(place: p, name: String(localized: "笔记"), symbol: "note.text",
                             short: String(localized: "\(noteCounts.marks) 条"),
                             meta: [String(localized: "\(noteCounts.marks) 条划线"), String(localized: "\(noteCounts.books) 本书")])
        case .collection(let id):
            let c = library.collections.first { $0.id == id }
            let count = Int(c?.count ?? 0)
            return PlaceInfo(place: p, name: c?.name ?? String(localized: "合集"),
                             symbol: c.map(CollectionIcon.symbol(for:)) ?? "square.stack",
                             short: String(localized: "\(count) 本"),
                             meta: [String(localized: "合集"), String(localized: "\(count) 本")], collection: c)
        }
    }

    /// The title: the place's mark, and beside it its name in 宋体 with ⌄ (or static PageTitle when standalone or nothing folded).
    @ViewBuilder private var placeHeader: some View {
        let now = info(place)
        if fixedPlace != nil || !hasSwitcher {
            HStack(spacing: 11) {
                PlaceMark(symbol: now.symbol, size: 40, bare: true)
                Text(verbatim: now.name)
                    .font(YYUI.serif(30, .medium))
                    .tracking(now.name.contains { $0.isASCII } || now.name.count > 4 ? 0 : 1)
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 150)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } else {
            Button { openPanel(.title) } label: {
                ShelfPlaceTitle(symbol: now.symbol, name: now.name)
                    .contentShape(.rect)
            }
            .buttonStyle(YYPressStyle(scale: 0.98))
            .opacity(panelFrom == .title ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { titleFrameBox.frame = $0 }
            .accessibilityLabel("\(now.name)，\(now.meta.joined(separator: "，"))，换一处看")
            // Room for the buttons at the right of this row.
            .padding(.trailing, 150)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 进度 sorts its cards its own way; 播客 has its own order.
    @ViewBuilder private var sortMenu: some View {
        if place == .progress {
            Menu {
                Picker("排序", selection: $bookSort) {
                    ForEach(BookSort.offered(for: bookStatus), id: \.self) { Text($0.name).tag($0) }
                }
            } label: { sortLabel(bookSort.name) }
        } else if place != .podcasts {
            Menu {
                Picker("排序", selection: $sortName) {
                    ForEach(ShelfSort.allCases, id: \.self) { Text($0.name).tag("\($0)") }
                }
            } label: { sortLabel(sort.name) }
        }
    }

    private var shelfStyleMenu: some View {
        Menu {
            Picker("书架样式", selection: $viewStyleRaw) {
                Label("封面网格", systemImage: "square.grid.2x2").tag(ShelfViewStyle.grid.rawValue)
                Label("列表视图", systemImage: "list.bullet").tag(ShelfViewStyle.list.rawValue)
                Label("书脊排列", systemImage: "books.vertical").tag(ShelfViewStyle.spine.rawValue)
            }
            if viewStyle != .list {
                Divider()
                Toggle(isOn: $woodLedge) {
                    Label("浅木层板", systemImage: "rectangle.bottomthird.inset.filled")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: viewStyle.symbol)
                    .font(.yy(size: 12, weight: .medium))
                Text(viewStyle.shortLabel)
                    .font(.footnote)
            }
            .foregroundStyle(YYColor.t2)
        }
    }

    private func sortLabel(_ name: String) -> some View {
        ShelfSortLabel(name: name)
    }

    /// The chip (scrolled down, on the shelf itself) and the panel, over the whole stack.
    private var placesLayer: some View {
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if barShown {
                    // Scrolled: the shelf fades out under the chip and the buttons.
                    LinearGradient(colors: [YYColor.bg, YYColor.bg.opacity(0.85), YYColor.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 74)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                        .opacity(scrolled ? 1 : 0)
                    topButtons
                        .padding(.top, 14)
                        .padding(.trailing, 16)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if hasSwitcher && chrome.switching {
                    let stackAnchor: UnitPoint = switch chrome.shelfStackAlignment {
                    case .bottomTrailing: .bottomTrailing
                    case .bottom: .bottom
                    default: .bottomLeading
                    }
                    Color.black.opacity(0.06)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(PhoneChrome.dismissMotion) { chrome.switching = false } }
                        .transition(.opacity)
                    PlaceStack(current: place,
                               kinds: foldedKinds.map(info),
                               collections: library.collections.map { info(.collection($0.id)) }) { to in
                        withAnimation(PhoneChrome.dismissMotion) { chrome.switching = false }
                        if to != place { go(to) }
                    }
                    .transition(YYMotion.popoverTransition(anchor: stackAnchor))
                    .padding(.horizontal, max(12, inset - 8))
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: chrome.shelfStackAlignment)
                }
                if chipShown {
                    PlaceChip(info: info(place)) { openPanel(.chip) }
                        .padding(.top, 11.5)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chipFrame = $0 }
                        .padding(.leading, inset)
                        .opacity(panelFrom == .chip ? 0 : 1)
                        .transition(YYMotion.reduce ? .opacity : .scale(scale: 0.92, anchor: .leading).combined(with: .opacity))
                }
                if hasSwitcher, let from = panelFrom {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { closePanel() }
                    // Under the bar's buttons, never over them; from the title, its head where the title was.
                    let top = max((from == .title ? titleFrameBox.frame.minY - 15 : chipFrame.minY) - origin.y, 58)
                    PlacePanel(current: info(place),
                               kinds: foldedKinds.map(info),
                               collections: library.collections.map { info(.collection($0.id)) },
                               go: { to in
                                   closePanel()
                                   if to != place { go(to) }
                               },
                               newCollection: {
                                   closePanel()
                                   newName = ""
                                   naming = true
                               },
                               rename: { c in
                                   closePanel()
                                   newName = c.name
                                   renaming = c
                               },
                               delete: { c in
                                   if place == .collection(c.id) { go(.books) }
                                   library.deleteCollection(c)
                               },
                               library: library)
                        // Across the screen, the same margin either side.
                        .frame(maxWidth: 520)
                        .transition(YYMotion.popoverTransition(anchor: UnitPoint(x: 0.12, y: 0.0)))
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .offset(y: top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// Only on the main 书架 tab itself, when switchable, scrolled, and not while picking books.
    private var chipShown: Bool { hasSwitcher && scrolled && barShown }

    /// The shelf itself, not a page pushed over it, not Notes (which draws its own header), and not picking books.
    private var barShown: Bool {
        kind != .notes && !selecting && showing == nil && !wifiShown && !remoteShown && !watchShown && !syncShown
    }

    /// 反馈, 导入 (omitted in 进度) and 选择, at the top right, staying there as the shelf scrolls.
    /// In 播客, only 反馈 stays in the top pill; podcast creation/subscription/refresh live in
    /// PhonePodcasts' accent `+` menu beside the search bar.
    private var topButtons: some View {
        TopButtons {
            TopButton(title: "反馈", symbol: "exclamationmark.bubble") { feedbackShown = true }
            if kind != .podcasts {
                if kind != .books {
                    if library.importing > 0 {
                        ProgressView().frame(width: 40, height: 40)
                    } else {
                        TopButton(title: "导入", symbol: "plus") { importShown = true }
                            .accessibilityIdentifier("yy.shelf.import")
                    }
                }
                TopButton(title: "选择", symbol: "checkmark.circle") { withAnimation(YYMotion.layout) { selecting = true } }
                    .disabled(shown.isEmpty)
                    .opacity(shown.isEmpty ? 0.35 : 1)
            }
        }
        // 导入 turns into its spinner and back, not in a blink.
        .animation(YYMotion.quick, value: library.importing > 0)
    }

    private func openPanel(_ from: PanelFrom) {
        chrome.switching = false
        withAnimation(YYMotion.reduce ? nil : .spring(duration: 0.32, bounce: 0)) { panelFrom = from }
    }

    private func closePanel() {
        withAnimation(YYMotion.exit) { panelFrom = nil }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(selected.count == shown.count ? String(localized: "取消全选") : String(localized: "全选")) {
                    selected = selected.count == shown.count ? [] : Set(shown.map(\.id))
                }
            }
            ToolbarItem(placement: .principal) {
                Text(selected.isEmpty ? String(localized: "选择书") : String(localized: "已选 \(selected.count) 本")).font(.headline)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { stopSelecting() }.fontWeight(.semibold)
            }
        }
    }

    /// 在读 — shown only when there is at least one book being read.
    private var readingRowShown: Bool {
        !selecting && kind != .books && !readingShown.isEmpty
    }

    private var readingRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("在读").font(.subheadline.weight(.semibold)).foregroundStyle(YYColor.t1)
                Spacer()
                Text(String(localized: "\(readingShown.count) 本")).font(.footnote).foregroundStyle(YYColor.t3)
            }
            PhoneReadingShelf(books: readingShown, library: library, open: { open($0, $1) }) { actions(for: $0) }
                .padding(.top, 4)
        }
        .padding(.horizontal, inset)
    }

    /// What this is and where things are kept, then the
    /// three ways to put books in. Narrower than 420 pt (iPhone Duo closed, beside its side bar)
    /// the three tiles would cut their names short, so they stack as rows instead.
    private var welcome: some View {
        PhoneShelfWelcome(narrow: width < 520, files: $importerShown, wifi: $wifiShown, remote: $remoteShown)
    }

    /// Regular width with no books: what this is on the left (40%), the three ways in as rows on
    /// the right. On iPhone Duo half folded, the arrangement puts each side on its own half.
    @ViewBuilder private var welcomeSplit: some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            ArrangementView {
                welcomeIntro
                    .splitArrangementLayoutRatio(0.4)
            } secondary: {
                welcomeWays
            }
            .arrangementViewStyle(.split)
        } else {
            welcomeSplitFallback
        }
        #else
        welcomeSplitFallback
        #endif
    }

    private var welcomeSplitFallback: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                welcomeIntro.frame(width: g.size.width * 0.4)
                welcomeWays
            }
        }
    }

    private var welcomeIntro: some View {
        VStack(alignment: .leading, spacing: 12) {
            PhoneShelfWelcomeTitle(size: 34)
            PhoneShelfWelcomeLine().font(.yy(size: 15))
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var welcomeWays: some View {
        PhoneShelfWays(row: 72, files: $importerShown, wifi: $wifiShown, remote: $remoteShown)
            .frame(maxWidth: 440)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var empty: some View {
        if kind == .audio {
            audiobookEmpty
        } else {
            let (symbol, text): (String, String) = if library.books.isEmpty {
                ("books.vertical", String(localized: "书架是空的。点右上角的加号，导入 EPUB、PDF、MOBI、TXT、MD"))
            } else if currentCollection != nil {
                ("tray", String(localized: "这个合集里还没有书。长按一本书，点「加入合集」"))
            } else {
                ("book.closed", String(localized: "这里还没有书"))
            }
            VStack(spacing: 12) {
                Image(systemName: symbol).font(.yy(size: 34, weight: .light)).foregroundStyle(YYColor.t3)
                Text(text).font(.subheadline).foregroundStyle(YYColor.t2).multilineTextAlignment(.center)
                if library.books.isEmpty {
                    Button("导入书") { importerShown = true }
                        .buttonStyle(YYButtonStyle(kind: .main, size: .regular))
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, minHeight: 300)
        }
    }

    /// Clean open empty state for 有声书 (no outer card container).
    private var audiobookEmpty: some View {
        VStack(spacing: 16) {
            PodcastGlyphView(glyph: .waveform, size: 22, lineWidth: 1.55)
                .foregroundStyle(YYColor.t2)
                .frame(width: 52, height: 52)
                .background(YYColor.card, in: Circle())
                .overlay(Circle().strokeBorder(PodcastStyle.pillBorder(scheme), lineWidth: 0.5))

            VStack(spacing: 6) {
                Text("暂无有声书")
                    .font(PodcastStyle.songti(18))
                    .foregroundStyle(YYColor.t1)
                Text("导入 M4B、MP3、M4A 音频文件，或将录音与书架里的电子书合成，听读同步翻页。")
                    .font(.yy(size: 13))
                    .foregroundStyle(YYColor.t3)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            }
            .padding(.horizontal, 12)

            HStack(spacing: 10) {
                PodcastPaperPill(
                    title: String(localized: "导入有声书"),
                    glyph: .plus,
                    accent: true,
                    height: 36,
                    horizontalPadding: 16
                ) {
                    importerShown = true
                }

                PodcastPaperPill(
                    title: String(localized: "Wi‑Fi 传书"),
                    symbol: "wifi",
                    height: 36,
                    horizontalPadding: 16
                ) {
                    wifiShown = true
                }
            }
            .padding(.top, 4)

            HStack(spacing: 16) {
                Label("本地离线播放", systemImage: "internaldrive")
                Label("支持听读同步", systemImage: "text.alignleft")
            }
            .font(.yy(size: 11))
            .foregroundStyle(YYColor.t3)
            .padding(.top, 6)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, minHeight: 360)
    }

    // MARK: 继续

    /// Regular width: the book last opened, large, over the left half; the right half stays empty.
    private func continueRow(_ book: BookSummary) -> some View {
        let listening = library.listening == book.id || library.nowPlaying?.bookID == book.id
        return VStack(alignment: .leading, spacing: 10) {
            Text("继续").font(.subheadline.weight(.semibold)).foregroundStyle(YYColor.t1)
            HStack(alignment: .center, spacing: 16) {
                BookCover(book: book)
                    .yyBookZoomSource(id: "continue:\(book.id)")
                    .frame(width: 104, height: 156)
                    .onTapGesture {
                        chrome.zoomSourceID = "continue:\(book.id)"
                        open(book, nil)
                    }
                VStack(alignment: .leading, spacing: 0) {
                    Text(book.title)
                        .font(YYUI.serif(20, .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                        .padding(.bottom, 4)
                    if let author = book.author {
                        Text(author).font(.yy(size: 14)).foregroundStyle(YYColor.t2).lineLimit(1)
                    }
                    Spacer(minLength: 10)
                    ProgressLine(value: book.displayedProgress, height: 4)
                        .padding(.bottom, 6)
                    Text([book.percent, book.remaining].joined(separator: " · "))
                        .font(.yy(size: 13)).monospacedDigit()
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                        .padding(.bottom, 10)
                    HStack(spacing: 8) {
                        // 有声书 has only 听, as on the 在读 cards.
                        if book.format != .audio {
                            continueButton(String(localized: "读"), filled: true) { open(book, nil) }
                        }
                        continueButton(listening ? String(localized: "正在听") : String(localized: "听"), filled: book.format == .audio) {
                            open(book, listening ? nil : .listen)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .padding(.leading, 16)
            .padding(.trailing, 16)
            .padding(.vertical, 6)
            .frame(width: max(0, width / 2 - inset - 14), alignment: .leading)
            .frame(minHeight: 168)
            .yyCard()
            .contextMenu { actions(for: book) } preview: { BookPreview(book: book) }
        }
    }

    private func continueButton(_ title: String, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.yy(size: 15, weight: .semibold))
                .foregroundStyle(filled ? YYPillLift.primaryInk(tint: tint, scheme: scheme) : YYColor.t1)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
        }
        .buttonStyle(YYPillChrome(role: filled ? .primary : .secondary))
    }

    // MARK: Books

    private func cell(_ book: BookSummary) -> some View {
        Button {
            if selecting {
                if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
            } else {
                chrome.zoomSourceID = "grid:\(book.id)"
                open(book, nil)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                BookCover(book: book)
                    .yyBookZoomSource(id: "grid:\(book.id)")
                    .saturation(book.available ? book.status.shelfCoverSaturation : 1)
                    .opacity(book.available ? book.status.shelfCoverOpacity(eink: eink) : 0.45)
                    .overlay(alignment: .bottomTrailing) {
                        if selecting {
                            Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                .font(.yy(size: 22))
                                .foregroundStyle(selected.contains(book.id) ? YYColor.ok : .white)
                                .contentTransition(.symbolEffect(.replace))
                                .background(Circle().fill(selected.contains(book.id) ? .white : .black.opacity(0.25)).padding(2))
                                .padding(6)
                                .animation(YYMotion.quick, value: selected.contains(book.id))
                        } else if !book.available {
                            let downloading = library.sync.downloadingBooks.contains(book.id)
                            Group {
                                if downloading {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(tint.accent)
                                        .frame(width: 13, height: 13)
                                } else {
                                    Image(systemName: "icloud.and.arrow.down")
                                        .font(.yy(size: 11, weight: .semibold))
                                        .foregroundStyle(YYColor.t2)
                                }
                            }
                            .padding(6)
                            .background(YYColor.card, in: .circle)
                            .padding(6)
                        } else if library.hasAudio(book) {
                            AudioBadge()
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let prog = library.theatreBusyProgress(book) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.black.opacity(0.32))
                                    Rectangle().fill(Color.white.opacity(0.92)).frame(width: max(4, geo.size.width * prog))
                                }
                            }
                            .frame(height: 3)
                            .allowsHitTesting(false)
                        }
                    }
                    .padding(.bottom, 8)
                Text(book.title)
                    .font(regular ? SwiftUI.Font.yy(size: 15, weight: .semibold) : SwiftUI.Font.footnote.weight(.semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                    .padding(.bottom, 2)
                if showProgress || book.status != .reading { note(book) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle())
        .contextMenu {
            if !selecting { actions(for: book) }
        } preview: {
            BookPreview(book: book)
        }
        .accessibilityLabel("《\(book.title)》\(book.author.map { "，\($0)" } ?? "")，\(book.shelfNote)")
    }

    private func listRow(_ book: BookSummary) -> some View {
        let chosen = selected.contains(book.id)
        let downloading = !book.available && library.sync.downloadingBooks.contains(book.id)
        return Button {
            if selecting {
                if chosen { selected.remove(book.id) } else { selected.insert(book.id) }
            } else {
                chrome.zoomSourceID = "list:\(book.id)"
                open(book, nil)
            }
        } label: {
            HStack(spacing: 12) {
                BookCover(book: book)
                    .yyBookZoomSource(id: "list:\(book.id)")
                    .saturation(book.available ? book.status.shelfCoverSaturation : 1)
                    .opacity(book.available ? book.status.shelfCoverOpacity(eink: eink) : 0.45)
                    .frame(width: 36, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title)
                        .font(regular ? SwiftUI.Font.yy(size: 15, weight: .semibold) : SwiftUI.Font.subheadline.weight(.semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .font(regular ? SwiftUI.Font.yy(size: 13) : SwiftUI.Font.caption)
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                    if showProgress || book.status != .reading || !book.available {
                        note(book)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if selecting {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.yy(size: 20))
                        .foregroundStyle(chosen ? YYColor.ok : YYColor.t3)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: chosen)
                } else if !book.available {
                    if downloading {
                        ProgressView().controlSize(.mini).tint(tint.accent)
                    } else {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.yy(size: 13, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                    }
                } else {
                    Text(book.format.shelfBadgeText)
                        .font(.yy(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(YYColor.inset, in: .capsule)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(selecting && chosen ? tint.soft : Color.clear)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.99))
        .contextMenu {
            if !selecting { actions(for: book) }
        } preview: {
            BookPreview(book: book)
        }
        .accessibilityLabel("《\(book.title)》\(book.author.map { "，\($0)" } ?? "")，\(book.shelfNote)")
    }

    @ViewBuilder private func note(_ book: BookSummary) -> some View {
        if !book.available && library.sync.downloadingBooks.contains(book.id) {
            Text("正在下载…")
                .font(regular ? SwiftUI.Font.yy(size: 13) : SwiftUI.Font.caption2)
                .foregroundStyle(tint.accent)
                .lineLimit(1)
        } else if library.listening == book.id || library.nowPlaying?.bookID == book.id {
            Label("正在听 · \(book.percent)", systemImage: "headphones")
                .labelStyle(TightLabel())
                .font(regular ? SwiftUI.Font.yy(size: 13) : SwiftUI.Font.caption2)
                .foregroundStyle(tint.accent)
        } else if book.available {
            ShelfStatusTag(
                status: book.status,
                text: library.shelfNote(book),
                progress: book.displayedProgress,
                tint: tint,
                fontSize: regular ? 12.5 : 11
            )
        } else {
            Text(library.shelfNote(book))
                .font(regular ? SwiftUI.Font.yy(size: 13) : SwiftUI.Font.caption2)
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
        }
    }

    /// 长按: three common ones in a row (接着读 · 从头听 · 标为读完), then 编辑信息 · 加入合集 ·
    /// 删除, as confirmed in the design.
    @ViewBuilder private func actions(for book: BookSummary) -> some View {
        ControlGroup {
            Button(resumeTitle(book), systemImage: "book") { open(book, nil) }
            Button("从头听", systemImage: "headphones") { open(book, .listenFromStart) }
            Button(BookAction.toggleFinished.title(for: book), systemImage: BookAction.toggleFinished.symbol(for: book)) {
                library.setFinished(book, book.status != .finished)
            }
        }
        .controlGroupStyle(.compactMenu)
        if let recording = library.audiobooks.audiobook(for: book.id) {
            Button("有声书", systemImage: "waveform") { library.audiobooks.showing = recording.id }
        }
        Section {
            Button("编辑信息", systemImage: "pencil") { editing = book }
            Button("加入合集", systemImage: "tray.full") { picking = book }
            Button("删除…", systemImage: "trash", role: .destructive) { confirming = YYConfirm(title: String(localized: "删除《\(book.title)》？"), message: String(localized: "书籍将移入「最近删除」，30 天内可在「我的 › 存储」中恢复。"), button: String(localized: "删除")) { library.delete(book) } }
        }
    }

    /// 没读过的写"开始读"，读完的写"重读".
    private func resumeTitle(_ book: BookSummary) -> String {
        if book.status == .finished { return String(localized: "重读") }
        return BookAction.resume.title(for: book)
    }

    private func open(_ book: BookSummary, _ intent: Library.OpenIntent?) {
        guard book.available else {
            guard library.sync.isOn else {
                library.note(icon: "icloud.and.arrow.down", String(localized: "《\(book.title)》在其他设备上"), String(localized: "将同一文件导入当前设备后，阅读进度与笔记将自动衔接"))
                return
            }
            guard !library.sync.downloadingBooks.contains(book.id) else { return }
            if library.sync.needsCellularConfirm {
                pendingCellularDownload = book
            } else {
                downloadFromSync(book)
            }
            return
        }
        library.open(book, intent)
    }

    private func downloadFromSync(_ book: BookSummary) {
        Task {
            let result = await library.sync.downloadBook(book)
            switch result {
            case .downloaded:
                library.note(icon: "checkmark", String(localized: "已下载《\(book.title)》"), String(localized: "点一下即可打开"))
            case .notFoundOnRemote:
                library.note(icon: "icloud.and.arrow.down", String(localized: "网盘里还没有《\(book.title)》的文件"), String(localized: "请先在有这本书的设备上开启「书文件」同步，或手动导入文件"))
            case .downloadingInICloud:
                library.note(icon: "icloud.and.arrow.down", String(localized: "正在从 iCloud 获取《\(book.title)》"), String(localized: "稍后再点一下即可打开"))
            case .failed(let reason):
                library.note(icon: "exclamationmark.triangle", String(localized: "下载《\(book.title)》失败"), reason)
            case .alreadyDownloading, .notConfigured, .cancelled:
                break
            }
        }
    }

    // MARK: 多选

    private var selectionBar: some View {
        let books = shown.filter { selected.contains($0.id) }
        return HStack(spacing: 0) {
            barButton(String(localized: "加入合集"), "rectangle.stack") {
                let ids = books.map(\.id)
                guard !ids.isEmpty else { return }
                batchPicking = BatchCollectionPick(bookIDs: ids)
            }
            barButton(String(localized: "标为读完"), "checkmark") {
                for book in books { library.setFinished(book, true) }
                stopSelecting()
            }
            barButton(String(localized: "删除"), "trash", danger: true) {
                let title = books.count == 1
                    ? String(localized: "删除《\(books[0].title)》？")
                    : String(localized: "删除这 \(books.count) 本书？")
                confirming = YYConfirm(
                    title: title,
                    message: String(localized: "书籍将移入「最近删除」，30 天内可在「我的 › 存储」中恢复。"),
                    button: String(localized: "删除")
                ) {
                    library.delete(books)
                    stopSelecting()
                }
            }
        }
        .disabled(books.isEmpty)
        .padding(.horizontal, 8)
        .modifier(CapsuleGlass())
        .frame(maxWidth: 420)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private func barButton(_ title: String, _ symbol: String, danger: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.yy(size: 17))
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(danger ? YYColor.danger : YYColor.t1)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    @concurrent nonisolated private static func loadNoteCounts(
        core: YuyueCore,
        availableIDs: Set<String>
    ) async -> (marks: Int, books: Int) {
        let counts = (try? core.markCounts()) ?? [:]
        var marks = 0
        var books = 0
        for (id, count) in counts where count > 0 && availableIDs.contains(id) {
            marks += Int(count)
            books += 1
        }
        return (marks, books)
    }

    private func stopSelecting() {
        withAnimation(YYMotion.layout) {
            selecting = false
            selected = []
        }
    }
}

/// The closed sort menu's label: the name and the up-down chevron.
struct ShelfSortLabel: View {
    var name: String

    var body: some View {
        HStack(spacing: 4) {
            Text(name)
            Image(systemName: "chevron.up.chevron.down").font(.yy(size: 10, weight: .semibold))
        }
        .font(.footnote)
        .foregroundStyle(YYColor.t2)
    }
}

/// What this is, then the three ways to put books in. Narrow stacks the ways as rows.
struct PhoneShelfWelcome: View {
    var narrow: Bool
    @Binding var files: Bool
    @Binding var wifi: Bool
    @Binding var remote: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PhoneShelfWelcomeTitle(size: YYUI.s(21))
            PhoneShelfWelcomeLine()
                .font(YYUI.font(11)).lineSpacing(YYUI.s(11) * 0.7)
                .padding(.top, YYUI.s(6))
            PhoneShelfWays(row: narrow ? 64 : nil, files: $files, wifi: $wifi, remote: $remote)
                .padding(.top, YYUI.s(16))
        }
        .padding(.horizontal, 20)
        .padding(.top, YYUI.s(14))
    }
}

struct PhoneShelfWelcomeTitle: View {
    var size: CGFloat

    var body: some View {
        Text("把书放进来，\n读或者听都行。")
            .font(YYUI.serif(size, .bold))
            .tracking(size * 0.02)
            .lineSpacing(size * 0.5)
            .foregroundStyle(YYColor.t1)
    }
}

struct PhoneShelfWelcomeLine: View {
    var body: some View {
        Text("不用注册。书、进度和笔记都存在你自己的设备里。").foregroundStyle(YYColor.t2)
    }
}

/// The three ways in: tiles (`row` nil), or full-width rows of that height.
struct PhoneShelfWays: View {
    var row: CGFloat?
    @Binding var files: Bool
    @Binding var wifi: Bool
    @Binding var remote: Bool

    var body: some View {
        if let row {
            VStack(spacing: 10) {
                way("folder", String(localized: "从文件导入"), String(localized: "本机或云盘里的"), row: row) { files = true }
                way("wifi", String(localized: "Wi‑Fi 传书"), String(localized: "用电脑浏览器传"), row: row) { wifi = true }
                way("server.rack", String(localized: "远程书库"), String(localized: "Calibre、NAS"), row: row) { remote = true }
            }
        } else {
            HStack(alignment: .top, spacing: YYUI.s(8)) {
                tile("folder", String(localized: "从文件导入"), String(localized: "本机或云盘里的")) { files = true }
                tile("wifi", String(localized: "Wi‑Fi 传书"), String(localized: "用电脑浏览器传")) { wifi = true }
                tile("server.rack", String(localized: "远程书库"), String(localized: "Calibre、NAS")) { remote = true }
            }
        }
    }

    private func way(_ symbol: String, _ title: String, _ detail: String, row: CGFloat, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.yy(size: 20, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .frame(width: 36, height: 36)
                    .background(YYColor.inset, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                    Text(detail).font(.yy(size: 13)).foregroundStyle(YYColor.t2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .frame(maxWidth: .infinity, minHeight: row, alignment: .leading)
            .background(YYColor.card, in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(YYPressStyle())
    }

    private func tile(_ symbol: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: YYUI.s(10)) {
                Image(systemName: symbol)
                    .font(YYUI.font(12, .medium))
                    .foregroundStyle(YYColor.t1)
                    .frame(width: YYUI.s(28), height: YYUI.s(28))
                    .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(8)))
                VStack(alignment: .leading, spacing: YYUI.s(2)) {
                    Text(title).font(YYUI.font(11.5, .semibold)).foregroundStyle(YYColor.t1).lineLimit(1).minimumScaleFactor(0.8)
                    Text(detail).font(YYUI.font(10)).foregroundStyle(YYColor.t3).lineLimit(2)
                }
            }
            .padding(.horizontal, YYUI.s(10))
            .padding(.top, YYUI.s(12))
            .padding(.bottom, YYUI.s(11))
            .frame(maxWidth: .infinity, alignment: .leading)
            .yyCard()
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.98))
    }
}

#if DEBUG
/// One book on the shelf when it has no cover file yet: the plate, the name, the line under it.
struct PhoneShelfBookCell: View {
    var title: String
    var author: String?
    var note: String
    var pdf = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverPlate(title: title, author: author, pdf: pdf)
                .padding(.bottom, 8)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)
                .padding(.bottom, 2)
            Text(note)
                .font(.caption2)
                .foregroundStyle(YYColor.t3)
                .lineLimit(1)
        }
    }
}
#endif

/// What floats up when a book is pressed: the cover a size smaller, the title, and how far —
/// a thin line and how long is left, not a percentage.
struct BookPreview: View {
    let book: BookSummary

    var body: some View {
        HStack(spacing: 12) {
            BookCover(book: book).frame(width: 44)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(book.title).font(.subheadline.weight(.semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                    if let author = book.author {
                        Text(author).font(.caption).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                }
                HStack(spacing: 10) {
                    if book.displayedProgress > 0, book.status != .finished {
                        ProgressLine(value: book.displayedProgress, height: 2.5)
                    }
                    Text(book.remaining)
                        .font(.caption)
                        .foregroundStyle(YYColor.t2)
                        .fixedSize()
                    if book.displayedProgress == 0 || book.status == .finished { Spacer(minLength: 0) }
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(YYColor.card)
    }
}

private final class ShelfTitleFrameBox {
    var frame: CGRect = .zero
}

nonisolated private struct HorizontalSpan: Equatable, Sendable {
    var minX: CGFloat
    var maxX: CGFloat
    var width: CGFloat { max(0, maxX - minX) }
    static let zero = HorizontalSpan(minX: 0, maxX: 0)
}

private extension View {
    /// The grid's horizontal span in global coordinates (ignores vertical scroll y to prevent 120Hz scroll invalidations).
    func measuringGridSpan(_ span: Binding<HorizontalSpan>) -> some View {
        onGeometryChange(for: HorizontalSpan.self, of: { proxy in
            let f = proxy.frame(in: .global)
            return HorizontalSpan(minX: f.minX.rounded(), maxX: f.maxX.rounded())
        }) { span.wrappedValue = $0 }
    }
}
#endif
