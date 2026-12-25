#if os(iOS)
import SwiftUI
import YuyueCore

/// The phone: customizable bottom tabs (default 书架 · 笔记 · 我的 · 搜索, iOS 26+ draws them as
/// a floating glass bar). A book opens over all of them, full screen; while one is read aloud with
/// its pages closed, a 播放条 sits above the tabs.
struct PhoneRoot: View {
    @Bindable var library: Library
    @AppStorage(BottomNavPrefs.key) private var rawTabs = BottomNavPrefs.defaultRaw
    @AppStorage(BottomNavPrefs.shelfHiddenKey) private var rawHiddenShelfSubs = BottomNavPrefs.defaultHiddenShelfRaw
    @State private var tab: PhoneTab
    @State private var chrome = PhoneChrome()
    @Namespace private var bookZoomNS
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage("general.reopenLast") private var reopenLast = true
    @AppStorage("phone.lastBook") private var lastBook = ""
    @AppStorage(AppAppearance.key) private var mode = AppAppearance.system
    @State private var reopened = false
    /// 重新导入 from the card when a book could not be opened.
    @State private var importing = false
    @State private var signClosed = false
    @State private var updateSheetShown = false
    @State private var podcastBookAfterDismiss: PodcastReaderView.BookSource?
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var navConfig: BottomNavConfig { BottomNavPrefs.config(tabsRaw: rawTabs, hiddenShelfRaw: rawHiddenShelfSubs) }

    init(library: Library) {
        self.library = library
        let initialTabs = BottomNavPrefs.parse(UserDefaults.standard.string(forKey: BottomNavPrefs.key))
        let initial = initialTabs.contains(.shelf) ? PhoneTab.shelf : (initialTabs.first ?? .me)
        _tab = State(initialValue: initial)
    }

    var body: some View {
        let cfg = navConfig
        let tabs = cfg.tabs
        let detachedSearch = BottomNavPrefs.usesDetachedSearchOrb(tabs)
        let regularTabs = detachedSearch ? Array(tabs.dropLast()) : tabs
        // 书架 tapped while already there: the shelf's folded places stand up over it (only when switcher is active).
        let tabSelection = Binding<PhoneTab>(get: { tab }, set: { new in
            if new == .shelf, tab == .shelf, chrome.shelfHasSwitcher {
                let closing = chrome.switching
                withAnimation(closing ? PhoneChrome.dismissMotion : PhoneChrome.motion) { chrome.switching = !closing }
            } else {
                chrome.switching = false
            }
            if new == .notes, tab == .notes { chrome.notesPop &+= 1 }
            if new == .me, tab == .me { chrome.mePop &+= 1 }
            tab = new
        })
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: tabSelection) {
                    ForEach(regularTabs) { item in
                        Tab(value: item) {
                            tabContent(item)
                        } label: {
                            tabViewLabel(item, detachedSearch: false)
                        }
                    }
                    // 搜索 in its own circle on the right when placed last with 3+ tabs.
                    if detachedSearch {
                        Tab(value: PhoneTab.search, role: Self.searchRole) {
                            tabContent(.search)
                        } label: {
                            tabViewLabel(.search, detachedSearch: true)
                        }
                    }
                }
            } else {
                TabView(selection: tabSelection) {
                    ForEach(tabs) { item in
                        tabContent(item)
                            .tabItem { tabViewLabel(item, detachedSearch: false) }
                            .tag(item)
                    }
                }
            }
        }
        .environment(chrome)
        .environment(\.yyBookZoomNamespace, bookZoomNS)
        .onChange(of: cfg, initial: true) { _, currentCfg in
            let current = currentCfg.tabs
            let switcherNow = BottomNavPrefs.shelfHasSwitcher(currentCfg, hasCollections: !library.collections.isEmpty)
            chrome.shelfHasSwitcher = switcherNow
            if !current.contains(tab), let fallback = current.first {
                tab = fallback
            }
            let detached = BottomNavPrefs.usesDetachedSearchOrb(current)
            let main = detached ? Array(current.dropLast()) : current
            if let shelfIdx = main.firstIndex(of: .shelf), switcherNow {
                chrome.shelfStackAlignment = if shelfIdx == 0 {
                    .bottomLeading
                } else if shelfIdx == main.count - 1 && !detached {
                    .bottomTrailing
                } else {
                    .bottom
                }
            } else {
                chrome.switching = false
            }
            if !switcherNow {
                chrome.shelfName = nil
                chrome.shelfSymbol = nil
            }
        }
        .onChange(of: library.collections.count, initial: true) { _, count in
            let switcherNow = BottomNavPrefs.shelfHasSwitcher(navConfig, hasCollections: count > 0)
            chrome.shelfHasSwitcher = switcherNow
            if !switcherNow { chrome.switching = false }
        }
        .onChange(of: tab) { _, new in
            switch new {
            case .shelf: AirTraffic.screen(chrome.onPodcasts ? "Podcasts" : (chrome.onNotes ? "Notes" : "Shelf"))
            case .podcasts: AirTraffic.screen("Podcasts")
            case .audio, .progress: AirTraffic.screen("Shelf")
            case .notes: AirTraffic.screen("Notes")
            case .me: AirTraffic.screen("Me")
            case .search: break
            }
        }
        .tint(tint.accent)
        .preferredColorScheme(mode.scheme)
        .fullScreenCover(item: Binding(get: { library.presented.map(Presented.init) }, set: { library.presented = $0?.id })) { book in
            readerCover(book: book)
        }
        .fullScreenCover(item: Binding(
            get: { library.podcastHub.requestedOpenIssueID.map(Presented.init) },
            set: { library.podcastHub.requestedOpenIssueID = $0?.id }
        ), onDismiss: {
            if let source = podcastBookAfterDismiss {
                podcastBookAfterDismiss = nil
                _ = source.open(in: library)
            }
        }) { item in
            PodcastReaderView(library: library, issueID: item.id, onOpenBook: { source in
                podcastBookAfterDismiss = source
                library.podcastHub.requestedOpenIssueID = nil
            }) {
                library.podcastHub.requestedOpenIssueID = nil
            }
            .airTrafficScreen("Podcasts")
            .presentationBackground(YYColor.bg)
        }
        .onOpenURL { url in
            DocumentPicker.logger.notice("onOpenURL received: \(url.lastPathComponent, privacy: .public)")
            Task { await library.importFiles([url], source: "share_in") }
        }
        // One place for every tab: 书架, 我的 › 书库来源, 数据快照….
        .yyNotice(String(localized: "操作遇到问题"), message: library.alert ?? "", tone: .warn,
                  isPresented: Binding(get: { library.alert != nil }, set: { if !$0 { library.alert = nil } }))
        // Background read-aloud / audiobook failure while the reader is closed and playing in 播放条.
        .yyPlayerFailureNotice(library.nowPlaying?.player, when: library.presented == nil)
        .yyNotice(String(localized: "操作遇到问题"),
                  message: (library.nowPlaying as? AudiobookPlayer)?.failure ?? "",
                  tone: .warn,
                  isPresented: Binding(
                      get: { library.presented == nil && (library.nowPlaying as? AudiobookPlayer)?.failure != nil },
                      set: { if !$0 { (library.nowPlaying as? AudiobookPlayer)?.failure = nil } }
                  ))
        .bookBlocked(library) { importing = true }
        .yyFilePicker(
            isPresented: $importing,
            contentTypes: Library.iOSImportTypes,
            allowsMultipleSelection: true,
            onPick: { urls in
                Task { await library.importFiles(urls) }
            },
            onFailure: { error in
                library.alert = Library.message(for: error)
            }
        )
        .onChange(of: phase, initial: true) { _, now in
            if now == .active {
                CohereListener.setBackgroundSuspended(false)
                PaperAppearance.shared.syncFromRoot(scheme: scheme, mode: mode)
                Task { await library.watched.scan(into: library) }
                library.sync.onForeground()
                library.kosync.onForeground()
            } else if now == .background {
                CohereListener.setBackgroundSuspended(true)
                library.podcastHub.cancelTranscription()
                library.audiobooks.cancelBackgroundTranscription()
                library.flushOpenReadingProgress()
                library.sync.pushIfDirtyInBackground()
                library.kosync.pushIfDirty()
            }
        }
        .onChange(of: scheme, initial: true) { _, now in
            PaperAppearance.shared.syncFromRoot(scheme: now, mode: mode)
        }
        .onChange(of: mode, initial: true) { _, now in
            PaperAppearance.shared.syncFromRoot(scheme: scheme, mode: now)
        }
        .openingSnapshots(library)
        .overlay(alignment: .top) {
            let updates = UpdateCenter.shared
            if let note = library.toast {
                UndoToast(toast: note, undo: { library.undo() })
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .transition(UndoToast.transition)
                    .id(note.id)
            } else if tab == .shelf,
                      library.presented == nil,
                      library.podcastHub.requestedOpenIssueID == nil,
                      updates.showsFloatingCapsule,
                      let offer = updates.offer {
                UpdateFloatingCapsule(
                    offer: offer,
                    staged: false,
                    onOpenNotes: { updateSheetShown = true },
                    onPrimaryAction: { updateSheetShown = true },
                    onDismiss: { updates.dismissCapsule() },
                    onRemindLater: { updates.remindLater() },
                    onSkip: { updates.skip() }
                )
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .transition(UndoToast.transition)
                .id(updates.floatingCapsuleIdentity)
            }
        }
        .yyToastMotion(value: library.toast?.id)
        .yyToastMotion(value: UpdateCenter.shared.floatingCapsuleIdentity)
        .sheet(isPresented: $updateSheetShown) {
            NavigationStack {
                PhoneUpdate(asSheet: true)
            }
            .presentationBackground(YYColor.bg)
        }
        .audiobookSheets(library, active: library.presented == nil)
        .recordingImportSheet(library)
        .task {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                ReaderPager.prewarmWebKitIfNeeded()
            }
            UpdateCenter.shared.boot()
        }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            UpdateCenter.shared.checkIfDue()
            await library.sync.keepUp()
        }
        .sheet(isPresented: Binding(get: { UpdateCenter.shared.signatureWarn && !signClosed }, set: { if !$0 { signClosed = true } })) {
            PhoneSignature()
        }
        .onAppear {
            // 上次停在书页上，打开 App 就直接回到那一页.
            // 最近改过 notices changes from launch on, and writes reading settings back through the core.
            SettingsLog.shared.library = library
            guard !reopened else { return }
            reopened = true
            // 设置 · 通用 · 启动时继续上次阅读: 上次停在书页上就直接回到书页；关闭则进入书架.
            if reopenLast, library.presented == nil, !lastBook.isEmpty,
               let book = library.books.first(where: { $0.id == lastBook && $0.available }) {
                library.open(book, nil)
            }
            #if DEBUG
            // `-debugMe companion` opens 我的 on that page (see PhoneMe.debugPage).
            if UserDefaults.standard.string(forKey: "debugMe") != nil { tab = .me }
            // `-debugTab notes` opens on that tab.
            switch UserDefaults.standard.string(forKey: "debugTab") {
            case "notes": tab = .notes
            case "me": tab = .me
            case "search": tab = .search
            default: break
            }
            if let title = UserDefaults.standard.string(forKey: "debugOpen"),
               let book = library.books.first(where: { $0.title.contains(title) }) {
                library.open(book, nil)
            }
            #endif
        }
    }

    private struct Presented: Identifiable { let id: String }

    @ViewBuilder
    private func readerCover(book: Presented) -> some View {
        let screen = ReaderScreen(library: library, bookID: book.id)
            .id(book.id)
            .presentationBackground(YYColor.bg)
            .onAppear { lastBook = book.id }
            .onDisappear {
                if library.presented == nil {
                    lastBook = ""
                    chrome.zoomSourceID = nil
                }
            }
        if #available(iOS 18.0, *), !YYMotion.reduce, let sourceID = chrome.zoomSourceID {
            screen.navigationTransition(.zoom(sourceID: sourceID, in: bookZoomNS))
        } else {
            screen
        }
    }

    @ViewBuilder private func tabContent(_ item: PhoneTab) -> some View {
        switch item {
        case .shelf:
            PhoneShelf(library: library).nowPlayingBar(library, allowPodcast: false)
        case .notes:
            PhoneNotes(library: library).airTrafficScreen("Notes").nowPlayingBar(library, allowPodcast: true)
        case .podcasts:
            PhoneShelf(library: library, fixedPlace: .podcasts).nowPlayingBar(library, allowPodcast: false)
        case .audio:
            PhoneShelf(library: library, fixedPlace: .audio).nowPlayingBar(library, allowPodcast: true)
        case .progress:
            PhoneShelf(library: library, fixedPlace: .progress).nowPlayingBar(library, allowPodcast: true)
        case .me:
            PhoneMe(library: library).nowPlayingBar(library, allowPodcast: true)
        case .search:
            PhoneSearch(library: library).nowPlayingBar(library, allowPodcast: true)
        }
    }

    @ViewBuilder private func tabViewLabel(_ item: PhoneTab, detachedSearch: Bool) -> some View {
        switch item {
        case .shelf:
            shelfLabel
        case .notes:
            tabLabel("笔记", .notes, line: "tab-notes", fill: "tab-notes-fill")
        case .podcasts:
            tabLabel("播客", .podcasts, line: "radio", fill: "radio-fill")
        case .audio:
            Label("有声", systemImage: "headphones")
        case .progress:
            Label("进度", systemImage: tab == .progress ? "bookmark.fill" : "bookmark")
        case .me:
            meTab
        case .search:
            searchLabel(detached: detachedSearch)
        }
    }

    /// Our own line icons: outlined, and the `-f` filled one on the chosen tab. 书架's filled one
    /// carries a small ⌃⌄: tap it again and the shelf's places stand up over it.
    private func tabLabel(_ title: LocalizedStringKey, _ value: PhoneTab, line: String, fill: String) -> some View {
        Label(title, image: tab == value ? fill : line)
    }

    /// 搜索 stands in its own circle when detached on the right, where the system puts no pad
    /// under the chosen tab: chosen, the icon brings its own, as soft as the others'.
    @ViewBuilder private func searchLabel(detached: Bool) -> some View {
        if detached, #available(iOS 27.0, *), tab == .search {
            Label { Text("搜索") } icon: { Self.padded("tab-search-fill", ink: tint.accent, dark: scheme == .dark) }
        } else {
            tabLabel("搜索", .search, line: "tab-search", fill: "tab-search-fill")
        }
    }

    private static func padded(_ name: String, ink: Color, dark: Bool) -> Image {
        let key = "\(name)|\(dark ? "d" : "l")|\(YYTint.standard.id)"
        if let hit = paddedIcons[key] { return hit }
        let renderer = ImageRenderer(content:
            // As the system's pad under the other chosen tabs: almost the whole circle, a soft
            // grey lit a little from above, a hairline of light round the top.
            ZStack {
                Circle().fill(LinearGradient(colors: dark ? [Color(white: 0.30), Color(white: 0.24)] : [Color(white: 0.945), Color(white: 0.905)],
                                             startPoint: .top, endPoint: .bottom))
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.18 : 0.9), .clear], startPoint: .top, endPoint: .center), lineWidth: 0.6)
                Image(name).renderingMode(.template).foregroundStyle(ink)
            }
            .frame(width: 54, height: 54)
        )
        renderer.scale = 3
        let image = renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysOriginal)) } ?? Image(name)
        paddedIcons[key] = image
        return image
    }
    @MainActor private static var paddedIcons: [String: Image] = [:]

    /// 书架, or where the shelf is now (进度, 有声, 播客, a 合集) with its symbol. Chosen, the
    /// icon carries a small ⌃⌄ when any folded places or collections exist; otherwise stays clean.
    @ViewBuilder private var shelfLabel: some View {
        let on = tab == .shelf
        let switcher = chrome.shelfHasSwitcher
        if switcher, let symbol = chrome.shelfSymbol, let name = chrome.shelfName {
            Label {
                Text(name)
            } icon: {
                if on {
                    Self.switchIcon(symbol)
                } else if symbol.hasPrefix("asset.") {
                    Image(String(symbol.dropFirst(6)))
                } else {
                    Image(systemName: symbol)
                }
            }
        } else if switcher {
            Label("书架", image: on ? "tab-shelf-switch" : "tab-shelf-line")
        } else {
            Label("书架", image: on ? "tab-shelf" : "tab-shelf-line")
        }
    }

    /// An SF symbol or asset icon with the small ⌃⌄ beside it, drawn once into a template image for the tab bar.
    private static func switchIcon(_ symbol: String) -> Image {
        if let made = switchIcons[symbol] { return made }
        let renderer = ImageRenderer(content:
            // The ⌃⌄ hangs to the right; as much nothing on the left keeps the symbol over its name.
            HStack(spacing: 2.5) {
                Color.clear.frame(width: 6)
                if symbol.hasPrefix("asset.") {
                    let base = String(symbol.dropFirst(6))
                    let fillName = base + "-fill"
                    Image(UIImage(named: fillName) != nil ? fillName : base)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: UIImage(systemName: symbol + ".fill") != nil ? symbol + ".fill" : symbol).font(.system(size: 19, weight: .medium))
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7.5, weight: .bold))
                    .frame(width: 6)
            }
            .foregroundStyle(.black)
            .frame(height: 24)
        )
        renderer.scale = 3
        let fallback = symbol.hasPrefix("asset.") ? Image(String(symbol.dropFirst(6))) : Image(systemName: symbol)
        let image = renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysTemplate)) } ?? fallback
        switchIcons[symbol] = image
        return image
    }
    @MainActor private static var switchIcons: [String: Image] = [:]

    /// 我的, with a red dot when a new version is waiting. The shelf itself stays clear of it.
    private var meTab: some View {
        let selected = tab == .me
        let name = selected ? "tab-me-fill" : "tab-me"
        return Label {
            Text("我的")
        } icon: {
            if UpdateCenter.shared.showsBadge {
                if #available(iOS 18.0, *) {
                    Image(name)
                        .overlay(alignment: .topTrailing) {
                            Circle().fill(YYColor.danger).frame(width: 7, height: 7).offset(x: 2, y: -2)
                        }
                } else {
                    Self.badgedTabIcon(name, ink: selected ? tint.accent : Color(uiColor: .secondaryLabel), scheme: scheme)
                }
            } else {
                Image(name)
            }
        }
    }

    /// Pre-renders a tab icon with an update red dot into a single `.alwaysOriginal` UIImage so
    /// iOS 17 `.tabItem` displays the dot instead of stripping SwiftUI `.overlay` modifiers.
    private static func badgedTabIcon(_ name: String, ink: Color, scheme: ColorScheme) -> Image {
        let key = "\(name)|\(scheme == .dark ? "d" : "l")|\(YYTint.standard.id)"
        if let hit = badgedIcons[key] { return hit }
        let renderer = ImageRenderer(content:
            Image(name)
                .renderingMode(.template)
                .foregroundStyle(ink)
                .frame(width: 24, height: 24)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(YYColor.danger).frame(width: 7, height: 7).offset(x: 2, y: -2)
                }
                .padding(2)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 3
        let image = renderer.uiImage.map { Image(uiImage: $0.withRenderingMode(.alwaysOriginal)) } ?? Image(name)
        badgedIcons[key] = image
        return image
    }
    @MainActor private static var badgedIcons: [String: Image] = [:]

    @available(iOS 18.0, *)
    private static var searchRole: TabRole {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) { return .prominent }
        #endif
        return .search
    }
}

extension View {
    /// The 播放条 at the bottom of a tab, while a book or podcast carries on with its pages closed.
    func nowPlayingBar(_ library: Library, allowPodcast: Bool = false) -> some View {
        modifier(PhoneNowPlayingBarHost(library: library, allowPodcast: allowPodcast))
    }
}

private struct PhoneNowPlayingBarHost: ViewModifier {
    let library: Library
    let allowPodcast: Bool
    @Environment(PhoneChrome.self) private var chrome
    @AppStorage(NowPlayingBarPrefs.key) private var showBar = true
    @AppStorage(EInk.key) private var eink = false

    private var collapsedBinding: Binding<Bool> {
        Binding(
            get: { chrome.nowPlayingCollapsed },
            set: { chrome.nowPlayingCollapsed = $0 }
        )
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showBar {
                    if let playing = library.nowPlaying,
                       let book = library.books.first(where: { $0.id == playing.bookID }) {
                        NowPlayingBar(
                            playing: playing,
                            book: book,
                            collapsed: collapsedBinding,
                            open: { library.presented = book.id },
                            dismiss: {
                                let held = library.nowPlaying
                                library.nowPlaying = nil
                                held?.stopAndClose()
                            }
                        )
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .background {
                            if !eink {
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0),
                                        .init(color: YYColor.bg.opacity(0.45), location: 0.30),
                                        .init(color: YYColor.bg.opacity(0.86), location: 0.68),
                                        .init(color: YYColor.bg.opacity(0.96), location: 1.0),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .allowsHitTesting(false)
                            }
                        }
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    } else if allowPodcast, library.podcastHub.isPlaying, let activeEp = library.podcastHub.activeIssue {
                        PhonePodcastMiniPlayerBar(
                            library: library,
                            issue: activeEp,
                            collapsed: collapsedBinding,
                            onDismiss: { library.podcastHub.stop() },
                            onOpenReader: { library.podcastHub.requestedOpenIssueID = activeEp.id }
                        )
                        .padding(.top, 14)
                        .padding(.bottom, 12)
                        .background {
                            if !eink {
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0),
                                        .init(color: YYColor.bg.opacity(0.45), location: 0.30),
                                        .init(color: YYColor.bg.opacity(0.86), location: 0.68),
                                        .init(color: YYColor.bg.opacity(0.96), location: 1.0),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .allowsHitTesting(false)
                            }
                        }
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .animation(YYMotion.standard, value: showBar)
            .animation(YYMotion.standard, value: chrome.nowPlayingCollapsed)
            .animation(YYMotion.standard, value: library.nowPlaying?.bookID)
            .animation(YYMotion.standard, value: library.podcastHub.isPlaying)
            .onChange(of: library.nowPlaying?.bookID) { oldID, newID in
                if newID != nil, newID != oldID {
                    chrome.nowPlayingCollapsed = false
                }
            }
    }
}

/// 52pt centered frosted milk-glass slim capsule:
/// miniature cover + live line/clock + fine hairline Play/Pause + Fold `⌄` (or Dismiss `×` when paused),
/// with a 2pt inset bottom progress hairline and swipe-right-to-fold into a trailing 44pt corner mini-pill.
struct NowPlayingBar: View {
    let playing: any NowPlaying
    let book: BookSummary
    @Binding var collapsed: Bool
    let open: () -> Void
    let dismiss: () -> Void

    @State private var swipeX: CGFloat = 0
    @State private var sentenceTickSec: Double = 0
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(EInk.key) private var eink = false
    private var tint: YYTint { YYTint.resolve(tintID) }
    /// 有声书: shows chapter title and clock.
    private var audio: AudiobookPlayer? { playing as? AudiobookPlayer }

    private var progress: Double {
        let raw = audio.map { $0.inChapter.of > 0 ? $0.inChapter.at / $0.inChapter.of : 0 } ?? playing.player?.sectionProgress ?? 0
        return min(1, max(0, raw))
    }

    private var primaryLine: String {
        audio.map { $0.title($0.chapter) } ?? playing.player?.line ?? book.title
    }

    private var subtitleClock: String? {
        if let audio {
            return PodcastFormat.clock(audio.inChapter.at)
        }
        guard let player = playing.player, player.spot != nil else { return nil }
        return PodcastFormat.clock(player.sectionElapsedSeconds(withinSentenceSec: sentenceTickSec))
    }

    private var subtitleDuration: String? {
        if let audio {
            return audio.inChapter.of > 0 ? PodcastFormat.clock(audio.inChapter.of) : nil
        }
        guard let player = playing.player, player.spot != nil else { return nil }
        let total = player.sectionDurationSeconds
        return total > 0 ? PodcastFormat.clock(total) : nil
    }

    private var clockTickID: String {
        let spot = playing.player?.spot
        return "\(playing.isPlaying)|\(audio != nil)|\(spot?.section ?? 0)|\(spot?.sentence ?? -1)"
    }

    var body: some View {
        Group {
            if collapsed {
                collapsedCornerPill
                    .transition(YYMotion.reduce ? .opacity : .scale(scale: 0.92, anchor: .trailing).combined(with: .opacity))
            } else {
                expandedSlimCapsule
                    .transition(YYMotion.reduce ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .onChange(of: playing.player?.spot) { _, _ in
            sentenceTickSec = 0
        }
        .task(id: clockTickID) {
            guard playing.isPlaying, audio == nil, playing.player?.spot != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                sentenceTickSec += 1
            }
        }
    }

    private var expandedSlimCapsule: some View {
        HStack(spacing: 2) {
            HStack(spacing: 10) {
                coverThumb(mini: false)
                VStack(alignment: .leading, spacing: 3) {
                    Text(primaryLine)
                        .font(.yy(size: 13, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if let clock = subtitleClock {
                            HStack(spacing: 2) {
                                Text(clock)
                                    .font(.yy(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(YYColor.t2.opacity(0.85))
                                if let duration = subtitleDuration {
                                    Text("/")
                                        .font(.yy(size: 11))
                                        .foregroundStyle(YYColor.t3.opacity(0.55))
                                    Text(duration)
                                        .font(.yy(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(YYColor.t3)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            Text("·")
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.t3.opacity(0.65))
                        }
                        NowPlayingMicroWave(playing: playing.isPlaying, accent: tint.accent, eink: eink)
                        Text(book.title)
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
            .onTapGesture(perform: open)

            HStack(spacing: 1) {
                Button { playing.togglePlay() } label: {
                    Image(systemName: playing.isPlaying ? "pause" : "play")
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: playing.isPlaying)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(YYColor.t1)
                        .offset(x: playing.isPlaying ? 0 : 0.8)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .accessibilityLabel(playing.isPlaying ? String(localized: "暂停") : String(localized: "接着听"))

                if playing.isPlaying {
                    Button {
                        withAnimation(YYMotion.standard) { collapsed = true }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 30, height: 34)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(String(localized: "收起播放条"))
                } else {
                    Button {
                        withAnimation(YYMotion.standard) { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 30, height: 34)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(String(localized: "关闭播放条"))
                }
            }
            .buttonStyle(YYPressStyle(scale: 0.90))
            .fixedSize()
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.bottom, 2.5)
        .frame(height: 52)
        .overlay(alignment: .bottom) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(eink ? YYColor.line.opacity(0.6) : (scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)))
                    if progress > 0 {
                        Capsule()
                            .fill(eink ? YYColor.t1 : tint.accent)
                            .frame(width: max(4, g.size.width * progress))
                    }
                }
            }
            .frame(height: 2)
            .padding(.horizontal, 26)
            .padding(.bottom, 3)
            .allowsHitTesting(false)
        }
        .modifier(NowPlayingCapsuleGlass(eink: eink))
        .frame(maxWidth: 372)
        .offset(x: swipeX)
        .opacity(max(0.45, 1.0 - Double(max(0, swipeX)) / 220.0))
        .gesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .local)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let dx = value.translation.width
                    swipeX = dx < 0 ? dx * 0.16 : dx
                }
                .onEnded { value in
                    let projected = value.predictedEndTranslation.width
                    if value.translation.width > 56 || projected > 110 {
                        withAnimation(YYMotion.standard) {
                            swipeX = 0
                            collapsed = true
                        }
                    } else {
                        withAnimation(YYMotion.tactile ?? YYMotion.quick) { swipeX = 0 }
                    }
                }
        )
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("正在听《\(book.title)》")
        .accessibilityAction(named: Text("回到正在读的页"), open)
    }

    /// Trailing 44pt corner mini-pill leaving ~80% of the screen width unobstructed for switches & content.
    private var collapsedCornerPill: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Button {
                    withAnimation(YYMotion.standard) { collapsed = false }
                } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .stroke(scheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08), lineWidth: 1.8)
                            Circle()
                                .trim(from: 0, to: max(0.02, progress))
                                .stroke(eink ? YYColor.t1 : tint.accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            coverThumb(mini: true)
                        }
                        .frame(width: 32, height: 32)

                        if let clock = subtitleClock {
                            Text(clock)
                                .font(.yy(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.t2)
                        }

                        Image(systemName: "chevron.up")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                    }
                    .padding(.leading, 6)
                    .padding(.trailing, 4)
                    .frame(height: 44)
                    .contentShape(.rect)
                }
                .accessibilityLabel(String(localized: "展开播放条"))

                Button { playing.togglePlay() } label: {
                    Image(systemName: playing.isPlaying ? "pause" : "play")
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: playing.isPlaying)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(YYColor.t1)
                        .offset(x: playing.isPlaying ? 0 : 0.6)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .accessibilityLabel(playing.isPlaying ? String(localized: "暂停") : String(localized: "接着听"))

                if !playing.isPlaying {
                    Button {
                        withAnimation(YYMotion.standard) { dismiss() }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(YYColor.t3)
                            .frame(width: 28, height: 32)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(String(localized: "关闭播放条"))
                }
            }
            .padding(.trailing, 5)
            .buttonStyle(YYPressStyle(scale: 0.90))
            .modifier(NowPlayingCapsuleGlass(eink: eink))
            .padding(.trailing, 18)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("正在听《\(book.title)》")
    }

    @ViewBuilder
    private func coverThumb(mini: Bool) -> some View {
        if audio != nil {
            let side: CGFloat = mini ? 19 : 30
            SquareCover(book: book, shadow: false)
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: mini ? 5 : 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: mini ? 5 : 7, style: .continuous)
                        .strokeBorder(Color.black.opacity(scheme == .dark ? 0.25 : 0.09), lineWidth: 0.5)
                )
        } else {
            let w: CGFloat = mini ? 15 : 23
            let h: CGFloat = mini ? 20 : 31
            BookCover(book: book)
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: mini ? 3.5 : 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: mini ? 3.5 : 5, style: .continuous)
                        .strokeBorder(Color.black.opacity(scheme == .dark ? 0.25 : 0.09), lineWidth: 0.5)
                )
        }
    }
}
#endif
