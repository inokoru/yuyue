import SwiftUI
import Translation
import YuyueCore

/// A book open for reading: the pages, and the controls around them.
struct ReaderScreen: View {
    let library: Library
    let bookID: String
    @State private var model: ReaderModel?
    @State private var pdfSession: PdfReaderSession?
    @State private var audio: AudiobookPlayer?
    #if os(macOS)
    /// 重新导入 from the card, when this window is the one the reader is looking at.
    @State private var reimporting = false
    #endif

    private var isOpeningBook: Bool {
        if let model { return model.detail != nil && model.isOpening }
        if pdfSession != nil || audio != nil { return false }
        let format = library.books.first(where: { $0.id == bookID })?.format
        return format != .pdf && format != .audio
    }

    var body: some View {
        ZStack {
            if let model {
                if model.detail == nil {
                    // Nothing to read: don't keep a window whose title bar only says 读书.
                    UnopenedBook(
                        library: library,
                        blocked: model.openBlocked ?? BlockedBook(
                            bookID: bookID,
                            title: String(localized: "无法打开此书"),
                            message: model.failure ?? String(localized: "无法读取此书，文件可能已损坏"),
                            reimport: false
                        )
                    )
                } else {
                    ReaderContent(model: model)
                        // A book built again comes with a new model; the pages go with it.
                        .id(ObjectIdentifier(model))
                        #if os(macOS)
                        .background(ReaderWindowShape(kind: .book))
                        #endif
                }
            } else if let pdfSession {
                if !pdfSession.pdf.opened {
                    UnopenedBook(
                        library: library,
                        blocked: pdfSession.pdf.openBlocked ?? BlockedBook(
                            bookID: bookID,
                            title: String(localized: "无法打开此书"),
                            message: pdfSession.pdf.failure ?? String(localized: "无法读取此书，文件可能已损坏"),
                            reimport: false
                        )
                    )
                } else {
                    #if os(macOS)
                    MacPdfView(session: pdfSession)
                        .background(ReaderWindowShape(kind: .book))
                    #else
                    PhonePdfView(session: pdfSession)
                    #endif
                }
            } else if let audio {
                #if os(macOS)
                AudiobookScreen(library: library, player: audio)
                    .background(ReaderWindowShape(kind: .book))
                #else
                AudiobookScreen(library: library, player: audio) { library.presented = nil }
                #endif
            } else {
                YYColor.bg.ignoresSafeArea()
            }
        }
        .overlay {
            if isOpeningBook {
                BookOpeningIndicator(eink: model?.einkOn ?? EInk.on)
                    .allowsHitTesting(false)
            }
        }
        #if os(macOS)
        .background(OneWindowPerBook(bookID: bookID))
        .bookBlocked(library) { reimporting = true }
        .fileImporter(isPresented: $reimporting, allowedContentTypes: Library.importTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.importFiles(urls) } }
        }
        #endif
        .onAppear {
            #if os(macOS)
            OneWindowPerBook.rememberActive(bookID)
            #endif
            guard model == nil, pdfSession == nil, audio == nil else { return }
            let book = library.books.first(where: { $0.id == bookID })
            let format = book?.format
            #if os(iOS)
            // Still being read aloud from the shelf: pick it up as it is.
            if let held = library.nowPlaying, held.bookID == bookID || (held as? ReaderModel)?.parentPdfID == bookID {
                if let held = held as? ReaderModel {
                    held.consumeIntent()
                    if held.parentPdfID == bookID {
                        pdfSession = PdfReaderSession(library: library, bookID: bookID, adoptedReflow: held)
                    } else {
                        model = held
                    }
                } else if let held = held as? PdfModel {
                    pdfSession = PdfReaderSession(library: library, bookID: bookID, adoptedPdf: held)
                } else if let held = held as? AudiobookPlayer {
                    audio = held
                }
                library.nowPlaying = nil
                if model != nil || pdfSession != nil || audio != nil { return }
            }
            #else
            // Headless background playback (e.g. Desktop Book-Lyrics or Podcast 播放条): adopt the
            // live model cleanly so opening 原书 lands straight on the active voice without blanking.
            if let held = library.nowPlaying, held.bookID == bookID || (held as? ReaderModel)?.parentPdfID == bookID {
                if let held = held as? ReaderModel {
                    held.syncPagerToActivePlaybackIfNeeded()
                    held.consumeIntent()
                    if held.parentPdfID == bookID {
                        pdfSession = PdfReaderSession(library: library, bookID: bookID, adoptedReflow: held)
                    } else {
                        model = held
                        library.openModels.add(held)
                    }
                    return
                } else if let held = held as? PdfModel {
                    pdfSession = PdfReaderSession(library: library, bookID: bookID, adoptedPdf: held)
                    return
                } else if let held = held as? AudiobookPlayer {
                    audio = held
                    return
                }
            }
            #endif
            if format == .audio, let book {
                audio = AudiobookPlayer(library: library, book: book)
                // 接着听 plays at once; opened from the shelf, it waits for ▶.
                switch library.takeIntent(for: bookID) {
                case .listen: audio?.play()
                case .listenFromStart:
                    audio?.seek(to: 0)
                    audio?.play()
                default: break
                }
            } else if format == .pdf {
                pdfSession = PdfReaderSession(library: library, bookID: bookID)
            } else {
                let openedModel = ReaderModel(library: library, bookID: bookID)
                model = openedModel
                if let detail = openedModel.detail {
                    let resolved = PaperAppearance.shared.resolve(openedModel.settings)
                    let paperTheme = resolved.custom != nil ? "other" : resolved.preset.tokens.id
                    AirTraffic.trackReadingOpened(
                        format: AirTraffic.resolveBookFormat(detail.summary.format),
                        paperTheme: paperTheme
                    )
                }
                library.openModels.add(openedModel)
            }
        }
        .airTrafficScreen("Reader")
        .onReceive(NotificationCenter.default.publisher(for: .bookRebuilt)) { n in
            // Read another way (编码和目录): the chapters changed under the open pages.
            guard n.object as? String == bookID, model != nil else { return }
            model?.retire()
            model = ReaderModel(library: library, bookID: bookID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookRemoved)) { n in
            guard n.object as? String == bookID else { return }
            model?.abandon()
            pdfSession?.abandon()
            audio?.abandon()
            if let model { library.openModels.remove(model) }
            #if os(macOS)
            OneWindowPerBook.closeWindow(bookID)
            #else
            if library.presented == bookID { library.presented = nil }
            #endif
        }
        .onDisappear {
            #if os(iOS)
            if let model { library.openModels.remove(model) }
            pdfSession?.handleDisappear()
            // Closing the pages doesn't stop the voice: the 播放条 over the tabs carries on with it.
            if let model, model.isPlaying {
                model.flush()
                library.nowPlaying = model
            } else if let audio, audio.isPlaying {
                library.nowPlaying = audio
            } else {
                model?.close()
                audio?.close()
            }
            #else
            if let model { library.openModels.remove(model) }
            if !AppDelegate.isTerminating {
                OneWindowPerBook.windowDidDisappear(bookID)
            }
            pdfSession?.handleDisappear()
            // An episode or background-playing book stays alive in `nowPlaying` without its window.
            if let model, library.nowPlaying === model {
                model.flush()
            } else {
                model?.close()
            }
            if let audio, library.nowPlaying === audio {
                // Keep headless audiobook playback active in the background.
            } else {
                audio?.close()
            }
            #endif
            // The shelf shows how far each book has been read; this one has just moved on.
            library.reload()
            #if os(macOS)
            if !AppDelegate.isTerminating {
                library.sync.pushIfDirty()
                library.kosync.pushBook(bookID)
            }
            #else
            library.sync.pushIfDirty()
            library.kosync.pushBook(bookID)
            #endif
        }
    }
}

#if os(macOS)
/// A book has one window. Opening it again comes to the window it has; but windows put back from
/// last time (and any opened while they were being put back) can bring a book twice, so a second
/// window for a book brings the first forward and closes itself.
private struct SwitchBookKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Puts another book in this reading window.
    var switchBook: ((String) -> Void)? {
        get { self[SwitchBookKey.self] }
        set { self[SwitchBookKey.self] = newValue }
    }
}

struct OneWindowPerBook: NSViewRepresentable {
    let bookID: String

    static let lastBookKey = "mac.lastBook"
    @MainActor private static var open: [String: WeakWindow] = [:]
    private struct WeakWindow { weak var window: NSWindow? }

    /// The book is in a window already.
    @MainActor static func hasWindow(_ bookID: String) -> Bool {
        guard let window = open[bookID]?.window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    /// True if any reader window is already open or being restored by AppKit.
    @MainActor static func hasAnyReaderWindow() -> Bool {
        if open.values.contains(where: { guard let w = $0.window else { return false }; return w.isVisible || w.isMiniaturized }) {
            return true
        }
        return NSApp.windows.contains { w in
            w.identifier?.rawValue.hasPrefix("reader") == true && (w.isVisible || w.isMiniaturized)
        }
    }

    /// Brings an existing window for `bookID` to the front if present.
    @MainActor @discardableResult
    static func bringToFront(_ bookID: String) -> Bool {
        guard let window = open[bookID]?.window, window.isVisible || window.isMiniaturized else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    @MainActor static func rememberActive(_ bookID: String) {
        UserDefaults.standard.set(bookID, forKey: lastBookKey)
    }

    /// Updates `mac.lastBook` when a reader window is closed by the user (not on app quit).
    @MainActor static func windowDidDisappear(_ bookID: String) {
        if let tracked = open[bookID]?.window, tracked.isVisible || tracked.isMiniaturized {
            // A duplicate window was closed by `OneWindowPerBook`; keep the live window registered.
            return
        }
        open[bookID] = nil
        let remaining = open.first(where: { _, ref in
            guard let w = ref.window else { return false }
            return w.isVisible || w.isMiniaturized
        })?.key ?? ""
        UserDefaults.standard.set(remaining, forKey: lastBookKey)
    }

    @MainActor static func closeWindow(_ bookID: String) {
        open[bookID]?.window?.close()
        open[bookID] = nil
        if !AppDelegate.isTerminating {
            windowDidDisappear(bookID)
        }
    }

    final class Host: NSView {
        var bookID: String = ""
        private var attachedWindowID: ObjectIdentifier?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            registerIfNeeded()
        }

        func registerIfNeeded() {
            guard let window else { return }
            let id = ObjectIdentifier(window)
            guard attachedWindowID != id else { return }
            attachedWindowID = id
            let currentBookID = bookID
            Task { @MainActor in
                guard self.window === window else { return }
                if let other = OneWindowPerBook.open[currentBookID]?.window,
                   other !== window,
                   other.isVisible || other.isMiniaturized {
                    other.makeKeyAndOrderFront(nil)
                    window.close()
                    return
                }
                // A window switched to another book (搜索 · 问) no longer holds the one before.
                OneWindowPerBook.open = OneWindowPerBook.open.filter {
                    $0.value.window != nil && $0.value.window !== window
                }
                OneWindowPerBook.open[currentBookID] = WeakWindow(window: window)
            }
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.bookID = bookID
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        if view.bookID != bookID {
            view.bookID = bookID
            if let window = view.window {
                Self.open = Self.open.filter { $0.value.window != nil && $0.value.window !== window }
                Self.open[bookID] = WeakWindow(window: window)
            }
        } else {
            view.registerIfNeeded()
        }
    }
}

/// A book keeps its own window size: it opens as the shelf does (with room for the
/// notes beside the column), and remembers how it was last sized.
private struct ReaderWindowShape: NSViewRepresentable {
    enum Kind: String {
        case book

        var standard: CGSize { CGSize(width: 1040, height: 720) }
    }

    let kind: Kind

    final class Coordinator {
        var observer: NSObjectProtocol?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.observer.map(NotificationCenter.default.removeObserver)
        coordinator.observer = nil
    }

    /// Tells when it is in a window: a moment later (as before) can be too soon.
    final class Host: NSView {
        var placed: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let placed else { return }
            self.placed = nil
            Task { placed(window) }
        }
    }

    func makeNSView(context: Context) -> NSView {
        let view = Host()
        let key = "window.size.\(kind.rawValue)", kind = kind
        view.placed = { window in
            let saved = UserDefaults.standard.string(forKey: key).map(NSSizeFromString) ?? kind.standard
            let frame = window.frame
            if !window.styleMask.contains(.fullScreen), let screen = window.screen?.visibleFrame,
               abs(frame.width - saved.width) > 1 || abs(frame.height - saved.height) > 1 {
                let width = min(saved.width, screen.width - 40), height = min(saved.height, screen.height - 40)
                window.setFrame(NSRect(x: frame.midX - width / 2, y: frame.maxY - height, width: width, height: height)
                    .intersection(screen), display: true)
            }
            context.coordinator.observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main
            ) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let window, !window.styleMask.contains(.fullScreen) else { return }
                    UserDefaults.standard.set(NSStringFromSize(window.frame.size), forKey: key)
                }
            }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif

private struct ReaderContent: View {
    @AppStorage(ImmersivePrefs.statusKey) private var hidesStatusBar = true
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Bindable var model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var thought: Mark?
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var webSearchSheet: WebSearchRequest?
    @State private var webSearchClipMark: Mark?
    @State private var castSheetFromSpeaker = false
    #if os(iOS)
    @State private var translateSettingsShown = false
    private struct TapHintTrigger: Equatable {
        let shown: Bool
        let paginated: Bool
        let blocked: Bool
    }
    @State private var sharing: QuoteShare?
    /// 第一次进阅读器或切换点击翻页区域后: where to tap, drawn once per change.
    @AppStorage(PageTurnPrefs.tapHintShownKey) private var tapHintShown = false
    @AppStorage("listen.stepCapsuleX") private var stepCapsuleX: Double = 1.0
    @State private var chromeBusy = false
    @State private var tapHint = false
    @State private var tapHintToken = 0
    #endif

    private var paper: YYPaper { model.paperTokens }
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        pages
            .task(id: autoTaskKey) { await AutoPage.run(model) }
            .task(id: autoTimerKey) { await runAutoTimer() }
            .sheet(isPresented: Binding(
                get: { model.autoPage.panel && model.autoPage.expandedPanel },
                set: { shown in
                    model.autoPage.panel = shown
                    if !shown { model.autoPage.expandedPanel = false }
                }
            )) {
                AutoPagePanel(model: model)
                    #if os(iOS)
                    .presentationDetents([.fraction(0.68), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(YYColor.bg)
                    #else
                    .frame(width: 348)
                    #endif
            }
            .preferredColorScheme(paper.isDark ? .dark : .light)
            .onChange(of: pageTurnRaw, initial: true) { _, raw in
                model.pager.pageTurn = PageTurn.of(raw)
            }
            .onChange(of: twoColumns, initial: true) { _, on in
                model.pager.prefersTwoColumns = on
            }
            .onChange(of: tintID) { _, _ in
                model.applyCurrentTint()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active {
                    // 自动翻页 pauses for good in the background: it comes back only when asked.
                    model.autoPage.pause()
                    model.flush()
                }
            }
            .onChange(of: model.player?.thermalNotice) { _, notice in
                if let notice, !notice.isEmpty {
                    model.show(Library.Toast(icon: "thermometer.high", title: notice, detail: ""))
                }
            }
            .bookFailure($model.failure, opened: model.detail != nil)
            .yyPlayerFailureNotice(model.player)
    }

    private var autoTaskKey: AutoPageTaskKey {
        let auto = model.autoPage
        return AutoPageTaskKey(
            mode: auto.mode, panel: auto.panel, touching: auto.touching, generation: auto.generation,
            section: model.section, page: model.page, pageCount: model.pageCount,
            columns: model.activeColumns, width: model.activePageWidth, height: model.activePageHeight,
            playing: model.isPlaying, busy: model.autoPageBusy, options: auto.options,
            layout: model.effectiveMode
        )
    }

    private var autoTimerKey: AutoPageTimerKey {
        let auto = model.autoPage
        return AutoPageTimerKey(
            mode: auto.mode, minutes: auto.options?.minutes ?? 0, panel: auto.panel,
            busy: model.autoPageBusy, playing: model.isPlaying, active: scenePhase == .active
        )
    }

    /// 定时停止: counts down only while 自动翻页 is actually running and foreground.
    private func runAutoTimer() async {
        let auto = model.autoPage
        guard auto.mode == .running, let minutes = auto.options?.minutes, minutes > 0,
              !auto.panel, !auto.touching, !model.autoPageBusy, !model.isPlaying,
              scenePhase == .active else { return }
        let start = Date()
        let wait = max(0, auto.remaining)
        do {
            try await Task.sleep(for: .seconds(wait))
            auto.remaining = 0
            auto.stop()
        } catch {
            auto.remaining = max(0, auto.remaining - Date().timeIntervalSince(start))
        }
    }

    #if os(iOS)
    private var pages: some View {
        pager
            .background(paper.bg.ignoresSafeArea())
            .overlay { if InnerDisplay.isOn(sizeClass) { SpreadNumbers(model: model) } }
            // VoiceOver: the taps on the page, as actions.
            .accessibilityAction(named: Text("下一页")) { model.turn(forward: true) }
            .accessibilityAction(named: Text("上一页")) { model.turn(forward: false) }
            .accessibilityAction(named: Text("菜单")) { model.chromeShown.toggle() }
            .overlay {
                if tapHint, model.effectiveMode == .paginated {
                    PageTapHint(paper: paper, rtl: model.isVertical).transition(.opacity).accessibilityHidden(true)
                }
            }
            .overlay {
                if model.listenOnly { ListenOnlyCover(model: model) }
            }
            .overlay {
                PhoneReaderChrome(model: model, close: { dismiss() }, onChromeBusyChange: { chromeBusy = $0 })
            }
            .overlay { cards.ignoresSafeArea() }
            .overlay(alignment: .bottom) {
                // 点词 / 双击一句 in a foreign book.
                if let lookup = model.lookup {
                    GeometryReader { geometry in
                        PhoneWordCard(model: model, lookup: lookup, readerHeight: geometry.size.height)
                            .task(id: lookup.id) { await model.loadWordCount(for: lookup) }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if let sentence = model.sentenceTranslation {
                    PhoneSentenceCard(model: model, item: sentence)
                        .modifier(SwipeDownDismiss(resetKey: "\(sentence.sentence)") { model.sentenceTranslation = nil })
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(YYMotion.standard, value: model.lookup?.id)
            .animation(YYMotion.standard, value: model.sentenceTranslation?.sentence)
            .overlay(alignment: .top) {
                if let toast = model.toast {
                    UndoToast(toast: toast, undo: { model.undoToast() }, dismiss: { model.toast = nil })
                        .padding(.horizontal, 16)
                        .padding(.top, model.chromeShown || model.searchShown ? 52 : 6)
                        .transition(UndoToast.transition)
                        .id(toast.id)
                }
            }
            .animation(YYMotion.standard, value: model.chromeShown || model.searchShown)
            .yyToastMotion(value: model.toast?.id)
            .animation(YYMotion.quick, value: model.selection)
            .animation(YYMotion.quick, value: model.openMark)
            .sheet(item: $thought) { mark in
                PhoneThoughtSheet(mark: mark, onCopy: { model.copyText($0) }, onStyleChange: { model.setStyle($0, of: mark) }) { text in
                    model.setNote(text, of: mark)
                    thought = nil
                } cancel: {
                    thought = nil
                }
            }
            .sheet(item: $multiTranslate) { req in
                MultiTranslateView(
                    core: model.core,
                    initialText: req.text,
                    bookLanguage: req.bookLanguage,
                    isPhone: true,
                    onSpeak: { model.say($0) },
                    onSaveThought: { translated in
                        TranslatePrefs.copyToClipboard(translated)
                        model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: ""))
                    },
                    onSaveVocab: { word, meaning in
                        let sec = model.section ?? 0
                        _ = try? model.core.addWord(word: word, phonetic: nil, meaning: meaning, book: model.bookID, section: sec, sentence: 0, context: req.text)
                        NotificationCenter.default.post(name: .vocabChanged, object: nil)
                    },
                    onOpenSettings: {
                        multiTranslate = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            translateSettingsShown = true
                        }
                    },
                    onClose: { multiTranslate = nil },
                    pinned: .constant(false)
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.card)
            }
            .sheet(isPresented: $translateSettingsShown) {
                NavigationStack {
                    PhoneTranslateSettings(core: model.core)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { translateSettingsShown = false }
                            }
                        }
                }
                .preferredColorScheme(nil)
            }
            .sheet(item: $webSearchSheet, onDismiss: { webSearchClipMark = nil }) { req in
                WebSearchSheetView(
                    core: model.core,
                    request: req,
                    onClipToNote: { snippet in
                        if var mark = webSearchClipMark {
                            let merged = [mark.note, snippet].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
                            model.setNote(merged, of: mark)
                            mark.note = merged
                            webSearchClipMark = mark
                            model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已摘录查词记录"), detail: req.query))
                        } else {
                            TranslatePrefs.copyToClipboard(snippet)
                            model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制查词链接"), detail: req.query))
                        }
                    },
                    onClose: {
                        webSearchClipMark = nil
                        webSearchSheet = nil
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .yySystemTranslationRunner(model.translator)
            .shadowingPracticeHost(request: Binding(get: { model.shadowingRequest }, set: { model.shadowingRequest = $0 }))
            .statusBarHidden(model.chromeShown ? false : (model.immersive || hidesStatusBar))
            .persistentSystemOverlays(model.immersive && !model.chromeShown ? .hidden : .automatic)
            .modifier(SpeakerOthersSheet(model: model))
            .sheet(isPresented: $castSheetFromSpeaker) {
                if let dataDir = model.library?.dataDir {
                    let sec = model.player?.spot?.section ?? model.section ?? 0
                    let lang = model.player?.language ?? model.detail?.summary.language ?? "zh-Hans"
                    CastStudioSheet(
                        core: model.core,
                        dataDir: dataDir,
                        bookID: model.bookID,
                        bookTitle: model.detail?.summary.title ?? "",
                        section: sec,
                        chapterTitle: model.chapterTitle ?? "",
                        language: lang,
                        player: model.player,
                        onClose: { castSheetFromSpeaker = false }
                    )
                }
            }
            .sheet(isPresented: $model.tocShown) {
                TocList(model: model, initialTab: model.tocInitialTab)
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $model.askingFinished) {
                if let library = model.library {
                    FinishedSheet(library: library, bookID: model.bookID) { model.askingFinished = false }
                        .presentationDetents([.height(380)])
                        .presentationBackground(YYColor.bg)
                }
            }
            .onChange(of: model.chromeShown) { _, shown in
                if shown { model.dismissCards() }
            }
            .sheet(isPresented: Binding(get: { model.panel == .companion }, set: { if !$0 { model.panel = nil } })) {
                PhoneCompanion(model: model)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(item: $sharing) { PhoneQuoteShare(quote: $0) }
            .animation(.easeOut(duration: 0.2), value: model.bookmarkHere?.id)
            .onChange(of: tapHintTrigger, initial: true) { _, trigger in
                guard !trigger.shown, trigger.paginated, !trigger.blocked else { return }
                tapHintShown = true
                tapHintToken += 1
            }
            .task(id: tapHintToken) {
                guard tapHintToken > 0 else { return }
                withAnimation(YYMotion.reduce ? nil : .easeOut(duration: 0.25)) { tapHint = true }
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(YYMotion.reduce ? nil : .easeOut(duration: 0.2)) { tapHint = false }
            }
    }

    private var tapHintBlocked: Bool {
        chromeBusy || model.listenOnly || model.selection != nil || model.openMark != nil
            || model.lookup != nil || model.sentenceTranslation != nil
            || model.quickColorSelection != nil
            || thought != nil || multiTranslate != nil || webSearchSheet != nil || translateSettingsShown || sharing != nil
    }

    private var tapHintTrigger: TapHintTrigger {
        TapHintTrigger(shown: tapHintShown, paginated: model.effectiveMode == .paginated, blocked: tapHintBlocked)
    }

    /// iPhone Duo's inner display: two pages side by side, kept clear of the fold when half
    /// folded. The reader measures from the same full-screen rectangle as the pages.
    private var pager: some View {
        let wide = InnerDisplay.isOn(sizeClass)
        let stepClear = !wide && model.stepMode && model.player != nil && !model.listenOnly
        let stepLeading: CGFloat = stepClear && stepCapsuleX < 0.5 ? 26 : 0
        let stepTrailing: CGFloat = stepClear && stepCapsuleX >= 0.5 ? 26 : 0
        return GeometryReader { g in
            // The pager lays out in unmirrored UIKit coordinates.
            PagerView(pager: model.pager, spread: wide, fold: wide ? InnerDisplay.fold(in: g, layoutDirectionBehavior: .fixed) : nil)
                .overlay(alignment: .bottom) { AutoPageOverlay(model: model).allowsHitTesting(false) }
                .overlay(alignment: .bottom) {
                    AutoPageFloatingControls(model: model)
                        .padding(.bottom, model.pager.safeAreaInsets.bottom + 14)
                }
                .padding(.leading, stepLeading)
                .padding(.trailing, stepTrailing)
                .animation(YYMotion.reduce ? nil : .spring(duration: 0.28, bounce: 0), value: stepLeading)
                .animation(YYMotion.reduce ? nil : .spring(duration: 0.28, bounce: 0), value: stepTrailing)
                .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private var cardInsets: EdgeInsets {
        let s = model.pager.safeAreaInsets
        return EdgeInsets(top: s.top, leading: s.left, bottom: s.bottom, trailing: s.right)
    }

    /// 选中文字, or a highlight tapped: the same card as on the Mac, over the words.
    @ViewBuilder private var cards: some View {
        if let selection = model.selection {
            GeometryReader { g in
                SelectionCard(
                    model: model,
                    current: nil,
                    thought: {
                        if let mark = model.mark() { thought = mark }
                    },
                    shadow: ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(selection.text, section: selection.section) }
                        : nil,
                    translate: { translate(selection.text) },
                    lookUp: WordLookup.query(fromSelection: selection.text) != nil
                        ? { model.lookUp(selection: selection) }
                        : nil,
                    ask: { askCompanion(selection.text) },
                    colorRule: selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : { model.openQuickColor(for: selection.text) },
                    share: { share(selection.text, note: nil, section: selection.section) },
                    webSearch: { engine, query in openWebSearch(engine, query: query) }
                )
                .fixedSize()
                .modifier(Above(rect: selection.rect, in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        } else if let open = model.openMark {
            GeometryReader { g in
                let anchor = open.rect ?? CGRect(x: open.at.x - 1, y: open.at.y - 12, width: 2, height: 24)
                SelectionCard(model: model, current: open.mark, thought: {
                    thought = open.mark
                    model.dismissCards()
                }, shadow: ShadowingFeature.enabled && !open.mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? { model.openSelectionShadowing(open.mark.text, section: open.mark.section) }
                    : nil,
                translate: { translate(open.mark.text) },
                lookupWord: open.word.map { w in (text: w.text, run: { model.look(up: w) }) },
                lookUp: open.word == nil && WordLookup.query(fromSelection: open.mark.text) != nil
                    ? { model.lookUp(mark: open.mark, anchorRect: anchor) }
                    : nil,
                ask: { askCompanion(open.mark.text) },
                share: { share(open.mark.text, note: open.mark.note, section: open.mark.section) },
                webSearch: { engine, query in openWebSearch(engine, query: query) })
                .fixedSize()
                .modifier(Above(rect: anchor, in: g.size, insets: cardInsets))
                .opacity(model.markDragging ? 0 : 1)
                .allowsHitTesting(!model.markDragging)
                .animation(YYMotion.quick, value: model.markDragging)
            }
            .transition(.opacity)
        } else if let pick = model.speakerPick {
            GeometryReader { g in
                let lang = model.player?.language ?? model.detail?.summary.language ?? "zh-Hans"
                let cfg = (try? model.core.castConfig(bookId: model.bookID))
                    ?? CastConfig(enabled: false, mode: .off, troupePreset: "cloud_director", narratorVoice: nil, dialogueVoice: nil, skipSpeechTags: false)
                let resolvedVoice = CastVoiceHelper.resolvedVoice(
                    for: pick.line.roleId ?? "nar",
                    bookID: model.bookID,
                    language: lang,
                    config: cfg,
                    characters: pick.characters,
                    player: model.player
                )
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001).contentShape(.rect).onTapGesture { model.speakerPick = nil }
                    SpeakerCard(
                        pick: pick,
                        voiceCapability: CastVoiceHelper.capability(for: resolvedVoice),
                        voiceName: resolvedVoice.map(Voices.title) ?? String(localized: "默认声音"),
                        choose: { model.setSpeaker($0, section: pick.section, line: pick.line) },
                        onDelivery: { kind, mood, dir in
                            model.setLineDelivery(section: pick.section, line: pick.line, kind: kind, mood: mood, direction: dir)
                        },
                        onPreview: {
                            guard let v = resolvedVoice else { return }
                            let sents = (try? model.core.sentences(bookId: model.bookID, section: pick.section)) ?? []
                            let idx = Int(pick.line.first)
                            let txt = (idx >= 0 && idx < sents.count) ? sents[idx] : String(localized: "你好，这一段由我来读。")
                            let acting = VoiceActing(direction: pick.line.direction, mood: pick.line.mood, utteranceKind: pick.line.utteranceKind)
                            Voices.preview(v, text: txt, language: lang, acting: acting)
                        },
                        onOpenCast: {
                            model.speakerPick = nil
                            castSheetFromSpeaker = true
                        },
                        onClose: { model.speakerPick = nil },
                        others: { model.speakerOthers = pick; model.speakerPick = nil }
                    )
                    .modifier(AtPoint(point: pick.at, size: g.size))
                }
            }
            .transition(.opacity)
        }
    }

    private func translate(_ text: String) {
        model.dismissCards()
        multiTranslate = MultiTranslateRequest(text: text, bookLanguage: model.detail?.summary.language)
    }

    private func openWebSearch(_ engine: WebSearchEngine, query: String) {
        let clipMark = model.openMark?.mark
        model.dismissCards()
        performWebSearch(engine: engine, query: query) { req in
            webSearchClipMark = clipMark
            webSearchSheet = req
        }
    }

    /// 问: the words chosen go along to 书伴.
    private func askCompanion(_ quote: String?) {
        model.captureCompanionAnchor()
        model.dismissCards()
        model.chromeShown = false
        model.panel = .companion
        if let quote {
            if let auto = CompanionPrompts.resolvedSelectionPrompt() {
                let anchor = model.companionAnchor
                model.clearCompanionQuote()
                model.companion.ask(
                    auto.question,
                    quote: quote,
                    anchor: anchor,
                    action: auto.commandAction,
                    displayQuestion: auto.displayTitle
                )
            } else {
                model.companionQuote = quote
            }
        } else {
            model.companionAnchor = nil
        }
    }

    private func share(_ text: String, note: String?, section: UInt32) {
        let summary = model.detail?.summary
        let chapter = model.detail?.chapterTitle(for: section)
        sharing = QuoteShare(text: text, note: note, title: summary?.title ?? "", author: summary?.authors.first,
                             chapter: chapter == summary?.title ? nil : chapter, coverPath: summary?.coverPath)
        model.dismissCards()
    }

    #else
    private var pages: some View {
        MacReaderView(model: model)
    }
    #endif
}

#if os(iOS)
/// Reusable inner reflow reading stage for unified PDF reading on iOS (`PhonePdfView`).
struct PhoneReflowStage: View {
    @Bindable var model: ReaderModel
    let onOpenCompanion: () -> Void

    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var thought: Mark?
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var webSearchSheet: WebSearchRequest?
    @State private var webSearchClipMark: Mark?
    @State private var translateSettingsShown = false
    @State private var castSheetFromSpeaker = false
    @State private var sharing: QuoteShare?

    private var paper: YYPaper { model.paperTokens }

    private var cardInsets: EdgeInsets {
        let s = model.pager.safeAreaInsets
        return EdgeInsets(top: s.top, leading: s.left, bottom: s.bottom, trailing: s.right)
    }

    var body: some View {
        applyReflowSheets(to: applyReflowOverlays(to: pagerStage))
    }

    private var pagerStage: some View {
        let wide = InnerDisplay.isOn(sizeClass)
        return GeometryReader { g in
            PagerView(pager: model.pager, spread: wide, fold: wide ? InnerDisplay.fold(in: g, layoutDirectionBehavior: .fixed) : nil)
                .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .background(paper.bg.ignoresSafeArea())
        .overlay { if wide { SpreadNumbers(model: model) } }
        .overlay { if model.listenOnly { ListenOnlyCover(model: model) } }
        .overlay { cards.ignoresSafeArea() }
    }

    private func applyReflowOverlays<V: View>(to content: V) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let lookup = model.lookup {
                    GeometryReader { geometry in
                        PhoneWordCard(model: model, lookup: lookup, readerHeight: geometry.size.height)
                            .task(id: lookup.id) { await model.loadWordCount(for: lookup) }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else if let sentence = model.sentenceTranslation {
                    PhoneSentenceCard(model: model, item: sentence)
                        .modifier(SwipeDownDismiss(resetKey: "\(sentence.sentence)") { model.sentenceTranslation = nil })
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay {
                if let img = model.openImage {
                    ReaderImageLightbox(image: img, core: model.core, bookID: model.bookID, paper: paper) {
                        model.openImage = nil
                    }
                    .transition(.opacity)
                }
            }
            .animation(YYMotion.quick, value: model.openImage != nil)
            .animation(YYMotion.standard, value: model.lookup?.id)
            .animation(YYMotion.standard, value: model.sentenceTranslation?.sentence)
            .animation(YYMotion.quick, value: model.selection)
            .animation(YYMotion.quick, value: model.openMark)
            .onChange(of: pageTurnRaw, initial: true) { _, raw in model.pager.pageTurn = PageTurn.of(raw) }
            .onChange(of: twoColumns, initial: true) { _, on in model.pager.prefersTwoColumns = on }
            .onChange(of: tintID) { _, _ in model.applyCurrentTint() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { model.flush() } }
    }

    private func applyReflowSheets<V: View>(to content: V) -> some View {
        content
            .sheet(item: $thought) { mark in
                PhoneThoughtSheet(mark: mark, onCopy: { model.copyText($0) }, onStyleChange: { model.setStyle($0, of: mark) }) { text in
                    model.setNote(text, of: mark)
                    thought = nil
                } cancel: {
                    thought = nil
                }
            }
            .sheet(item: $multiTranslate) { req in
                MultiTranslateView(
                    core: model.core,
                    initialText: req.text,
                    bookLanguage: req.bookLanguage,
                    isPhone: true,
                    onSpeak: { model.say($0) },
                    onSaveThought: { translated in
                        TranslatePrefs.copyToClipboard(translated)
                        model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: ""))
                    },
                    onSaveVocab: { word, meaning in
                        let sec = model.section ?? 0
                        _ = try? model.core.addWord(word: word, phonetic: nil, meaning: meaning, book: model.bookID, section: sec, sentence: 0, context: req.text)
                        NotificationCenter.default.post(name: .vocabChanged, object: nil)
                    },
                    onOpenSettings: {
                        multiTranslate = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            translateSettingsShown = true
                        }
                    },
                    onClose: { multiTranslate = nil },
                    pinned: .constant(false)
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.card)
            }
            .sheet(isPresented: $translateSettingsShown) {
                NavigationStack {
                    PhoneTranslateSettings(core: model.core)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { translateSettingsShown = false }
                            }
                        }
                }
                .preferredColorScheme(nil)
            }
            .sheet(item: $webSearchSheet, onDismiss: { webSearchClipMark = nil }) { req in
                WebSearchSheetView(
                    core: model.core,
                    request: req,
                    onClipToNote: { snippet in
                        if var mark = webSearchClipMark {
                            let merged = [mark.note, snippet].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n")
                            model.setNote(merged, of: mark)
                            mark.note = merged
                            webSearchClipMark = mark
                            model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已摘录查词记录"), detail: req.query))
                        } else {
                            TranslatePrefs.copyToClipboard(snippet)
                            model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制查词链接"), detail: req.query))
                        }
                    },
                    onClose: {
                        webSearchClipMark = nil
                        webSearchSheet = nil
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $sharing) { PhoneQuoteShare(quote: $0) }
            .modifier(SpeakerOthersSheet(model: model))
            .sheet(isPresented: $castSheetFromSpeaker) {
                if let dataDir = model.library?.dataDir {
                    let sec = model.player?.spot?.section ?? model.section ?? 0
                    let lang = model.player?.language ?? model.detail?.summary.language ?? "zh-Hans"
                    CastStudioSheet(
                        core: model.core,
                        dataDir: dataDir,
                        bookID: model.bookID,
                        bookTitle: model.detail?.summary.title ?? "",
                        section: sec,
                        chapterTitle: model.chapterTitle ?? "",
                        language: lang,
                        player: model.player,
                        onClose: { castSheetFromSpeaker = false }
                    )
                }
            }
            .yySystemTranslationRunner(model.translator)
            .shadowingPracticeHost(request: Binding(get: { model.shadowingRequest }, set: { model.shadowingRequest = $0 }))
    }

    @ViewBuilder private var cards: some View {
        if let selection = model.selection {
            GeometryReader { g in
                SelectionCard(
                    model: model,
                    current: nil,
                    thought: { if let mark = model.mark() { thought = mark } },
                    shadow: ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(selection.text, section: selection.section) }
                        : nil,
                    translate: { translate(selection.text) },
                    lookUp: WordLookup.query(fromSelection: selection.text) != nil
                        ? { model.lookUp(selection: selection) }
                        : nil,
                    ask: { askCompanion(selection.text) },
                    colorRule: selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : { model.openQuickColor(for: selection.text) },
                    share: { share(selection.text, note: nil, section: selection.section) },
                    webSearch: { engine, query in openWebSearch(engine, query: query) }
                )
                .fixedSize()
                .modifier(Above(rect: selection.rect, in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        } else if let open = model.openMark {
            GeometryReader { g in
                let anchor = open.rect ?? CGRect(x: open.at.x - 1, y: open.at.y - 12, width: 2, height: 24)
                SelectionCard(
                    model: model,
                    current: open.mark,
                    thought: { thought = open.mark; model.dismissCards() },
                    shadow: ShadowingFeature.enabled && !open.mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(open.mark.text, section: open.mark.section) }
                        : nil,
                    translate: { translate(open.mark.text) },
                    lookupWord: open.word.map { w in (text: w.text, run: { model.look(up: w) }) },
                    lookUp: open.word == nil && WordLookup.query(fromSelection: open.mark.text) != nil
                        ? { model.lookUp(mark: open.mark, anchorRect: anchor) }
                        : nil,
                    ask: { askCompanion(open.mark.text) },
                    share: { share(open.mark.text, note: open.mark.note, section: open.mark.section) },
                    webSearch: { engine, query in openWebSearch(engine, query: query) }
                )
                .fixedSize()
                .modifier(Above(rect: anchor, in: g.size, insets: cardInsets))
                .opacity(model.markDragging ? 0 : 1)
                .allowsHitTesting(!model.markDragging)
                .animation(YYMotion.quick, value: model.markDragging)
            }
            .transition(.opacity)
        } else if let pick = model.speakerPick {
            GeometryReader { g in
                let lang = model.player?.language ?? model.detail?.summary.language ?? "zh-Hans"
                let cfg = (try? model.core.castConfig(bookId: model.bookID))
                    ?? CastConfig(enabled: false, mode: .off, troupePreset: "cloud_director", narratorVoice: nil, dialogueVoice: nil, skipSpeechTags: false)
                let resolvedVoice = CastVoiceHelper.resolvedVoice(
                    for: pick.line.roleId ?? "nar",
                    bookID: model.bookID,
                    language: lang,
                    config: cfg,
                    characters: pick.characters,
                    player: model.player
                )
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001).contentShape(.rect).onTapGesture { model.speakerPick = nil }
                    SpeakerCard(
                        pick: pick,
                        voiceCapability: CastVoiceHelper.capability(for: resolvedVoice),
                        voiceName: resolvedVoice.map(Voices.title) ?? String(localized: "默认声音"),
                        choose: { model.setSpeaker($0, section: pick.section, line: pick.line) },
                        onDelivery: { kind, mood, dir in
                            model.setLineDelivery(section: pick.section, line: pick.line, kind: kind, mood: mood, direction: dir)
                        },
                        onPreview: {
                            guard let v = resolvedVoice else { return }
                            let sents = (try? model.core.sentences(bookId: model.bookID, section: pick.section)) ?? []
                            let idx = Int(pick.line.first)
                            let txt = (idx >= 0 && idx < sents.count) ? sents[idx] : String(localized: "你好，这一段由我来读。")
                            let acting = VoiceActing(direction: pick.line.direction, mood: pick.line.mood, utteranceKind: pick.line.utteranceKind)
                            Voices.preview(v, text: txt, language: lang, acting: acting)
                        },
                        onOpenCast: {
                            model.speakerPick = nil
                            castSheetFromSpeaker = true
                        },
                        onClose: { model.speakerPick = nil },
                        others: { model.speakerOthers = pick; model.speakerPick = nil }
                    )
                    .modifier(AtPoint(point: pick.at, size: g.size))
                }
            }
            .transition(.opacity)
        }
    }

    private func translate(_ text: String) {
        model.dismissCards()
        multiTranslate = MultiTranslateRequest(text: text, bookLanguage: model.detail?.summary.language)
    }

    private func openWebSearch(_ engine: WebSearchEngine, query: String) {
        let clipMark = model.openMark?.mark
        model.dismissCards()
        performWebSearch(engine: engine, query: query) { req in
            webSearchClipMark = clipMark
            webSearchSheet = req
        }
    }

    private func askCompanion(_ quote: String) {
        model.captureCompanionAnchor()
        model.dismissCards()
        model.chromeShown = false
        onOpenCompanion()
        if let auto = CompanionPrompts.resolvedSelectionPrompt() {
            let anchor = model.companionAnchor
            model.clearCompanionQuote()
            model.companion.ask(
                auto.question,
                quote: quote,
                anchor: anchor,
                action: auto.commandAction,
                displayQuestion: auto.displayTitle
            )
        } else {
            model.companionQuote = quote
        }
    }

    private func share(_ text: String, note: String?, section: UInt32) {
        let summary = model.detail?.summary
        let chapter = model.detail?.chapterTitle(for: section)
        sharing = QuoteShare(
            text: text,
            note: note,
            title: summary?.title ?? "",
            author: summary?.authors.first,
            chapter: chapter == summary?.title ? nil : chapter,
            coverPath: summary?.coverPath
        )
        model.dismissCards()
    }
}

struct PagerView: UIViewRepresentable {
    let pager: ReaderPager
    /// iPhone Duo's inner display: two pages side by side.
    var spread = false
    /// Half folded: the fold, in the pager's coordinates.
    var fold: CGRect?
    func makeUIView(context: Context) -> ReaderPager { pager }
    func updateUIView(_ view: ReaderPager, context: Context) {
        view.spread = spread
        view.fold = fold
    }
}

/// iPhone Duo's inner display: the spread's page numbers, one under each page (12, secondary).
/// The core counts a spread as one page; the left one is its odd half.
private struct SpreadNumbers: View {
    let model: ReaderModel
    @AppStorage(ImmersivePrefs.progressKey) private var hidesProgress = true

    var body: some View {
        if model.effectiveMode == .paginated, !model.isVertical, !model.pager.chat, !(model.immersive && hidesProgress),
           let page = model.bookPage {
            let paper = model.paperTokens
            HStack(spacing: 0) {
                ForEach([page * 2 - 1, page * 2], id: \.self) { n in
                    Text(verbatim: "\(n)")
                        .font(.yy(size: 12).monospacedDigit())
                        .foregroundStyle(paper.ink2)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            // One row, 8 above the read-along bar (24 above the safe area, 40 tall), so the
            // right page's number isn't under it; the text ends above at spreadBottom (90).
            .padding(.bottom, 72)
            // Halves of the whole screen, as the pages are.
            .ignoresSafeArea(edges: .horizontal)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// iPhone Duo's inner display: two panes, one each side. Half folded, the line between them is
/// the fold and each pane keeps 24 from it; flat, the line is the screen's middle with a 32 gap.
/// Measured over the whole screen, so the tab bar's lopsided safe area doesn't move the line.
/// The panes keep the safe area at the outer edges.
struct FoldSplit<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        GeometryReader { g in
            let full = g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing
            let fold = InnerDisplay.fold(in: g, layoutDirectionBehavior: .fixed)
                .map { $0.offsetBy(dx: g.safeAreaInsets.leading, dy: 0) }
            // In whole-screen coordinates: where the left pane ends and the right one starts.
            let leftEnd = fold.map { $0.minX - 24 } ?? (full / 2 - 16)
            let rightStart = fold.map { $0.maxX + 24 } ?? (full / 2 + 16)
            HStack(spacing: 0) {
                leading
                    .frame(width: max(0, leftEnd - g.safeAreaInsets.leading))
                Color.clear.frame(width: max(0, rightStart - leftEnd))
                trailing
                    .frame(width: max(0, full - g.safeAreaInsets.trailing - rightStart))
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// iPhone Duo's inner display: an iPhone at regular width. iPad keeps its own pages.
@MainActor enum InnerDisplay {
    static func isOn(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
        sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Half folded like a book: the fold, in the coordinates of the view `proxy` measures. nil
    /// flat open, folded like a laptop, and on every other iPhone.
    static func fold(in proxy: GeometryProxy, layoutDirectionBehavior: LayoutDirectionBehavior = .mirrors) -> CGRect? {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            guard let frame = proxy.reservedRegions(kind: .division, layoutDirectionBehavior: layoutDirectionBehavior).first?.frame,
                  frame.height > frame.width
            else { return nil }
            return frame
        }
        #endif
        return nil
    }
}
#else
struct PagerView: NSViewRepresentable {
    let pager: ReaderPager
    func makeNSView(context: Context) -> ReaderPager { pager }
    func updateNSView(_ view: ReaderPager, context: Context) {}
}
#endif

/// 目录: the book on top, then 目录 · 书签 · 笔记. The chapter being read sits in
/// the middle in the accent, with a line for how far into it; the ones read are faded; each says
/// about how long it takes.
struct TocList: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab
    @State private var scrubbingFraction: Double?
    @State private var thought: Mark?
    @State private var thoughtFocus = false
    @State private var sharing: QuoteShare?
    @State private var expandedNotes: Set<String> = []
    @State private var noteFilter: NoteFilter = .all
    @State private var selectingNotes = false
    @State private var selectedNoteIDs: Set<String> = []
    @State private var confirmingDeleteNotes = false
    @State private var showingNoteStylePicker = false
    private let tint = YYTint.standard

    private enum Tab { case toc, summaries, bookmarks, notes }
    private enum NoteFilter: String, Hashable { case all, plain, thoughts }

    private static func hasThought(_ mark: Mark) -> Bool {
        !(mark.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredMarks: [Mark] {
        switch noteFilter {
        case .all: model.marks
        case .plain: model.marks.filter { !Self.hasThought($0) }
        case .thoughts: model.marks.filter { Self.hasThought($0) }
        }
    }

    private var pickedMarks: [Mark] {
        filteredMarks.filter { selectedNoteIDs.contains($0.id) }
    }

    private func stopSelectingNotes() {
        withAnimation(YYMotion.quick) {
            selectingNotes = false
            selectedNoteIDs.removeAll()
        }
    }

    private func toggleNoteSelection(_ mark: Mark) {
        withAnimation(YYMotion.quick) {
            if !selectingNotes { selectingNotes = true }
            if selectedNoteIDs.contains(mark.id) {
                selectedNoteIDs.remove(mark.id)
            } else {
                selectedNoteIDs.insert(mark.id)
            }
        }
    }

    private func toggleSelectAllNotes() {
        let ids = filteredMarks.map(\.id)
        withAnimation(YYMotion.quick) {
            if !ids.isEmpty && ids.allSatisfy({ selectedNoteIDs.contains($0) }) {
                selectedNoteIDs.removeAll()
            } else {
                selectedNoteIDs = Set(ids)
            }
        }
    }

    private var segmentItems: [(Tab, String)] {
        if model.chapterSummaries.isSupported {
            return [
                (.toc, String(localized: "目录")),
                (.summaries, String(localized: "摘要")),
                (.bookmarks, String(localized: "书签")),
                (.notes, String(localized: "笔记")),
            ]
        }
        return [
            (.toc, String(localized: "目录")),
            (.bookmarks, String(localized: "书签")),
            (.notes, String(localized: "笔记")),
        ]
    }

    init(model: ReaderModel, initialTab: Int = 0) {
        self.model = model
        let initial: Tab = switch initialTab {
        case 1: .bookmarks
        case 2: .notes
        default: .toc
        }
        _tab = State(initialValue: initial)
    }

    var body: some View {
        let chapters = model.tocChapters
        let scrubbedID = scrubbingFraction.flatMap { model.chapter(atFraction: $0)?.id }
        let current = scrubbedID ?? model.currentChapter(in: chapters)
        VStack(alignment: .leading, spacing: YYUI.s(12)) {
            header(chapters, current)
                .padding(.horizontal, YYUI.s(16))
            YYSegments(items: segmentItems, selection: $tab,
                       counts: [.bookmarks: model.bookmarks.count, .notes: model.marks.count].filter { $0.value > 0 })
                .padding(.horizontal, YYUI.s(14))
            Group {
                switch tab {
                case .toc: toc(chapters, current)
                case .summaries: ChapterSummaryTocView(model: model, isMobile: true, onJump: { dismiss() })
                case .bookmarks: bookmarks
                case .notes: notes
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        #if os(iOS)
        .padding(.top, YYUI.sheetGrabberTop)
        #else
        .padding(.top, YYUI.s(20))
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
        #if os(iOS)
        .presentationDragIndicator(.visible)
        #endif
        .sheet(item: $thought) { mark in
            #if os(iOS)
            PhoneThoughtSheet(
                mark: mark,
                initialFocus: thoughtFocus,
                onCopy: { model.copyText($0) },
                onStyleChange: { model.setStyle($0, of: mark) }
            ) { text in
                model.setNote(text, of: mark)
                thought = nil
            } cancel: {
                thought = nil
            }
            #endif
        }
        #if os(iOS)
        .sheet(item: $sharing) { PhoneQuoteShare(quote: $0) }
        #endif
        .onChange(of: tab) { _, _ in stopSelectingNotes() }
        .onChange(of: noteFilter) { _, _ in stopSelectingNotes() }
        .alert(
            pickedMarks.count == 1
                ? String(localized: "删除这条标注？")
                : String(localized: "删除选中的 \(pickedMarks.count) 条标注？"),
            isPresented: $confirmingDeleteNotes
        ) {
            Button("取消", role: .cancel) {}
            Button(String(localized: "删除 (\(pickedMarks.count))"), role: .destructive) {
                model.deleteMarks(pickedMarks)
                stopSelectingNotes()
            }
        } message: {
            let thoughts = pickedMarks.filter { Self.hasThought($0) }.count
            if thoughts > 0 {
                Text("其中包含 \(thoughts) 条想法，删除后短时间内可撤销。")
            } else {
                Text("删除后短时间内可撤销。")
            }
        }
    }

    private func openThought(_ mark: Mark, focus: Bool = false) {
        thoughtFocus = focus
        thought = mark
    }

    private func shareMark(_ mark: Mark) {
        let summary = model.detail?.summary
        let chapter = model.detail?.chapterTitle(for: mark.section)
        sharing = QuoteShare(
            text: mark.text,
            note: mark.note,
            title: summary?.title ?? "",
            author: summary?.authors.first,
            chapter: chapter == summary?.title ? nil : chapter,
            coverPath: summary?.coverPath
        )
    }

    /// The cover, the book, where the reader is in it, plus the interactive segmented book scrubber.
    private func header(_ chapters: [TocChapter], _ current: Int?) -> some View {
        let book = model.detail?.summary
        let displayFraction = scrubbingFraction ?? model.bookFraction
        let displayPct = Int((displayFraction * 100).rounded())
        let at = current.flatMap { chapters[safe: $0] }.map { c in ChapterTitle(c.title).number ?? c.title }
        let totalPages = model.totalEstimatedPages
        let isPodcast = book?.format == .podcast
        return VStack(alignment: .leading, spacing: YYUI.s(8)) {
            HStack(spacing: YYUI.s(11)) {
                if let book { BookCover(book: book).frame(width: YYUI.s(30)) }
                VStack(alignment: .leading, spacing: YYUI.s(3)) {
                    Text(book?.title ?? String(localized: "目录")).font(YYUI.font(14, .bold)).foregroundStyle(YYColor.t1)
                    if isPodcast {
                        Text([book?.authors.first, at.map { String(localized: "读到\($0)") }, String(localized: "全书 \(displayPct)%")].compactMap { $0 }.joined(separator: " · "))
                            .font(YYUI.font(10)).monospacedDigit().foregroundStyle(YYColor.t3)
                    } else {
                        let displayPage = scrubbingFraction.map { ReaderProgressNav.estimatedPage(at: $0, totalPages: totalPages) }
                            ?? (model.bookPage ?? ReaderProgressNav.estimatedPage(at: displayFraction, totalPages: totalPages))
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                model.chromeShown = true
                                model.openProgressJump(editing: true)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if let author = book?.authors.first {
                                    Text(author).foregroundStyle(YYColor.t3)
                                    Text("·").foregroundStyle(YYColor.t3)
                                }
                                Text(at.map { String(localized: "读到\($0)") } ?? String(localized: "读到这里"))
                                    .foregroundStyle(YYColor.t2)
                                Text("·").foregroundStyle(YYColor.t3)
                                Text(String(localized: "第 \(displayPage) / \(totalPages) 页"))
                                    .foregroundStyle(YYColor.t2)
                                    .layoutPriority(1)
                                Text("·").foregroundStyle(YYColor.t3)
                                Text("\(displayPct)%")
                                    .foregroundStyle(tint.accent)
                                    .fontWeight(.semibold)
                                    .contentTransition(.numericText(value: Double(displayPct)))
                                    .layoutPriority(1)
                            }
                            .font(YYUI.font(10.5))
                            .monospacedDigit()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button { model.toggleBookmark() } label: {
                    Image(systemName: model.bookmarkHere == nil ? "bookmark" : "bookmark.fill")
                        .font(YYUI.font(11.5, .semibold))
                        .foregroundStyle(model.bookmarkHere == nil ? YYColor.t1 : tint.accent)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(model.bookmarkHere == nil ? YYColor.inset : tint.accentSoft, in: .circle)
                        .animation(YYMotion.quick, value: model.bookmarkHere == nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.bookmarkHere == nil ? String(localized: "加书签") : String(localized: "取消书签"))
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t1)
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            if !isPodcast {
                SegmentedBookProgressBar(
                    segments: model.progressSegments,
                    fraction: model.bookFraction,
                    originFraction: model.returnOriginFraction,
                    accent: tint.accent,
                    trackColor: YYColor.line,
                    surfaceColor: YYColor.bg,
                    previewText: { f in
                        let title = model.chapter(atFraction: f)?.title ?? ""
                        let p = ReaderProgressNav.estimatedPage(at: f, totalPages: totalPages)
                        return (title, String(localized: "\(p) 页 · \(Int((f * 100).rounded()))%"))
                    },
                    onScrubbingChanged: { scrubbingFraction = $0 },
                    onCommit: { f in
                        scrubbingFraction = nil
                        model.seek(toFraction: f)
                        dismiss()
                    }
                )
            }
        }
    }

    // MARK: 目录

    @ViewBuilder private func toc(_ chapters: [TocChapter], _ current: Int?) -> some View {
        if chapters.isEmpty {
            empty(String(localized: "这本书没有目录"), String(localized: "书里没写章节，往后翻就行"))
        } else {
            tocList(chapters, current)
        }
    }

    private func tocList(_ chapters: [TocChapter], _ current: Int?) -> some View {
        let main = chapters.filter { !$0.isBoilerplate }
        let appendix = chapters.filter(\.isBoilerplate)
        let numberWidth = ChapterTitle.columnWidth(for: (main.isEmpty ? chapters : main).map(\.title), minWidth: 46)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: YYUI.s(14)) {
                    if !main.isEmpty {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(main.enumerated()), id: \.element.id) { index, c in
                                if index > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                chapterRow(c, current: current, chapters: chapters, numberWidth: numberWidth)
                                    .id(c.id)
                            }
                        }
                        .padding(.horizontal, YYUI.s(12))
                        .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
                        .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
                    }
                    if !appendix.isEmpty {
                        VStack(alignment: .leading, spacing: YYUI.s(6)) {
                            Text("附录与版权")
                                .font(YYUI.font(10.5))
                                .foregroundStyle(YYColor.t3)
                                .padding(.horizontal, YYUI.s(6))
                            LazyVStack(spacing: 0) {
                                ForEach(Array(appendix.enumerated()), id: \.element.id) { index, c in
                                    if index > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                    boilerplateRow(c, current: current)
                                        .id(c.id)
                                }
                            }
                            .padding(.horizontal, YYUI.s(12))
                            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(12)))
                            .overlay(RoundedRectangle(cornerRadius: YYUI.s(12)).strokeBorder(YYColor.line, lineWidth: 0.5))
                        }
                    }
                }
                .padding(.horizontal, YYUI.s(14))
                .padding(.bottom, YYUI.s(20))
            }
            .scrollIndicators(.never)
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func boilerplateRow(_ c: TocChapter, current: Int?) -> some View {
        let now = c.id == current
        return Button {
            model.go(to: c.item)
            dismiss()
        } label: {
            HStack(spacing: YYUI.s(8)) {
                Image(systemName: "doc.text")
                    .font(YYUI.font(10.5))
                    .foregroundStyle(now ? YYColor.t1 : YYColor.t3)
                Text(c.title)
                    .font(YYUI.font(11, now ? .semibold : .regular))
                    .foregroundStyle(now ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
                Spacer(minLength: YYUI.s(6))
                Text("版权")
                    .font(YYUI.font(9.5))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, YYUI.s(6))
                    .padding(.vertical, YYUI.s(2))
                    .background(YYColor.inset, in: .rect(cornerRadius: YYUI.s(5)))
            }
            .padding(.vertical, YYUI.s(9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// 第几回, the name, the minutes; this one in the accent, its name whole, a line under.
    private func chapterRow(_ c: TocChapter, current: Int?, chapters: [TocChapter], numberWidth: CGFloat) -> some View {
        let now = c.id == current
        let done = model.isChapterPast(c, currentID: current, in: chapters)
        let t = ChapterTitle(c.title)
        let minutes = model.minutes(of: c)
        let note = now ? String(localized: "还剩 \(max(1, Int((Double(minutes) * (1 - model.within(c))).rounded()))) 分钟") : String(localized: "\(minutes) 分钟")
        return Button {
            model.go(to: c.item)
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: YYUI.s(6)) {
                if let number = t.number {
                    Text(number)
                        .font(YYUI.font(10.5, now ? .semibold : .regular))
                        .foregroundStyle(now ? YYColor.t1 : YYColor.t3)
                        .lineLimit(1)
                        .frame(width: YYUI.s(numberWidth), alignment: .leading)
                }
                VStack(alignment: .leading, spacing: YYUI.s(8)) {
                    HStack(alignment: .firstTextBaseline, spacing: YYUI.s(6)) {
                        Text(t.name)
                            .font(YYUI.font(11.5, now ? .semibold : .regular))
                            .foregroundStyle(done ? YYColor.t3 : YYColor.t1)
                            .lineLimit(now ? nil : 1)
                            .lineSpacing(now ? YYUI.s(11.5) * 0.6 : 0)
                            .multilineTextAlignment(.leading)
                            .padding(.leading, CGFloat(c.depth) * YYUI.s(12))
                        Spacer(minLength: 0)
                        Text(note)
                            .font(YYUI.font(10, now ? .medium : .regular)).monospacedDigit()
                            .foregroundStyle(now ? YYColor.t2 : YYColor.t3)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if now { ProgressLine(value: model.within(c), height: YYUI.s(3)) }
                }
            }
            .padding(.vertical, YYUI.s(11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: 书签 · 笔记

    /// The same white cards, kept as a list so a row can be swiped away.
    private func cards(@ViewBuilder _ rows: () -> some View) -> some View {
        List { Section { rows() } }
            #if os(iOS)
            .listStyle(.insetGrouped)
            .listSectionSpacing(0)
            .contentMargins(.top, 0, for: .scrollContent)
            #endif
            .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var bookmarks: some View {
        if model.bookmarks.isEmpty {
            empty(String(localized: "暂无书签"), String(localized: "轻点右上角书签图标，即可为当前页添加书签"), action: (String(localized: "为当前页添加书签"), { model.toggleBookmark() }))
        } else {
            cards {
                Button { model.toggleBookmark() } label: {
                    HStack(spacing: YYUI.s(8)) {
                        Image(systemName: model.bookmarkHere == nil ? "bookmark" : "bookmark.fill")
                            .font(YYUI.font(12, .semibold))
                        Text(model.bookmarkHere == nil ? String(localized: "给这一页加书签") : String(localized: "取消本页书签"))
                            .font(YYUI.font(12, .semibold))
                    }
                    .foregroundStyle(tint.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                ForEach(model.bookmarks, id: \.id) { mark in
                    Button {
                        model.jump(section: mark.section, sentence: Int(mark.sentence))
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: YYUI.s(4)) {
                            HStack(spacing: YYUI.s(5)) {
                                Image(systemName: "bookmark.fill").font(YYUI.font(9)).foregroundStyle(YYColor.t2)
                                Text(place(section: mark.section, sentence: Int(mark.sentence))).lineLimit(1)
                                Spacer()
                                Text(mark.at.dayText)
                            }
                            .font(YYUI.font(10)).monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                            Text(mark.text)
                                .font(YYUI.font(11.5))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(2)
                        }
                        .padding(.vertical, YYUI.s(3))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("删除", role: .destructive) { model.deleteBookmark(mark) }
                            .tint(YYColor.swipeDanger)
                    }
                }
            }
        }
    }

    @ViewBuilder private var notes: some View {
        if model.marks.isEmpty {
            empty(String(localized: "暂无划线"), String(localized: "长按选中文字，轻点颜色即可划线"))
        } else {
            let list = filteredMarks
            VStack(spacing: 0) {
                HStack(spacing: YYUI.s(6)) {
                    if selectingNotes {
                        Text(pickedMarks.isEmpty ? String(localized: "点选要处理的标注") : String(localized: "已选 \(pickedMarks.count) 条"))
                            .font(YYUI.font(12, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t1)
                        Spacer(minLength: 4)
                        Button("完成") { stopSelectingNotes() }
                            .buttonStyle(.plain)
                            .font(YYUI.font(12, .semibold))
                            .foregroundStyle(tint.accent)
                    } else {
                        noteFilterPill(.all, String(localized: "全部"))
                        noteFilterPill(.plain, String(localized: "仅划线"))
                        noteFilterPill(.thoughts, String(localized: "想法"))
                        Spacer(minLength: 4)
                        if !list.isEmpty {
                            Button("选择") {
                                withAnimation(YYMotion.quick) { selectingNotes = true }
                            }
                            .buttonStyle(.plain)
                            .font(YYUI.font(11.5, .medium))
                            .foregroundStyle(tint.accent)
                            .padding(.horizontal, YYUI.s(8))
                            .padding(.vertical, YYUI.s(4))
                        }
                    }
                }
                .padding(.horizontal, YYUI.s(16))
                .padding(.bottom, YYUI.s(6))

                if list.isEmpty {
                    empty(
                        noteFilter == .plain ? String(localized: "暂无仅划线的标注") : String(localized: "暂无想法"),
                        noteFilter == .plain ? String(localized: "当前这本书里的划线都带有想法") : String(localized: "划线后点“写想法”，想到的就记在这里")
                    )
                } else {
                    cards {
                        ForEach(list, id: \.id) { mark in
                            noteRow(mark)
                        }
                    }
                }

                if selectingNotes {
                    notesSelectionBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    private func noteFilterPill(_ filter: NoteFilter, _ title: String) -> some View {
        let on = noteFilter == filter
        return Button {
            withAnimation(YYMotion.quick) { noteFilter = filter }
        } label: {
            Text(title)
                .font(YYUI.font(11, on ? .semibold : .regular))
                .foregroundStyle(on ? tint.accent : YYColor.t2)
                .padding(.horizontal, YYUI.s(10))
                .padding(.vertical, YYUI.s(4))
                .background(on ? tint.accentSoft : YYColor.inset, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private var notesSelectionBar: some View {
        let items = pickedMarks
        let total = filteredMarks.count
        let allSelected = total > 0 && items.count == total
        return VStack(spacing: 0) {
            Rectangle().fill(YYColor.line).frame(height: 0.5)
            HStack(spacing: YYUI.s(8)) {
                Button {
                    toggleSelectAllNotes()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: allSelected ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(YYUI.font(15))
                        Text(allSelected ? String(localized: "取消全选") : String(localized: "全选"))
                            .font(YYUI.font(10))
                    }
                    .foregroundStyle(total > 0 ? tint.accent : YYColor.t3)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, YYUI.s(8))
                }
                .buttonStyle(.plain)
                .disabled(total == 0)

                Button {
                    showingNoteStylePicker = true
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "drop.halffull")
                            .font(YYUI.font(15))
                        Text("改样式")
                            .font(YYUI.font(10))
                    }
                    .foregroundStyle(items.isEmpty ? YYColor.t3 : YYColor.t1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, YYUI.s(8))
                }
                .buttonStyle(.plain)
                .disabled(items.isEmpty)
                .popover(isPresented: $showingNoteStylePicker, arrowEdge: .bottom) {
                    BatchMarkStylePicker { style in
                        showingNoteStylePicker = false
                        model.setStyle(style, of: items)
                        stopSelectingNotes()
                    }
                    #if os(iOS)
                    .presentationCompactAdaptation(.popover)
                    #endif
                }

                Button {
                    let text = items.map { mark in
                        if let note = mark.note, !note.isEmpty {
                            return "\(mark.text)\n\n\(note)"
                        }
                        return mark.text
                    }.joined(separator: "\n\n")
                    model.copyText(text)
                    stopSelectingNotes()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "doc.on.doc")
                            .font(YYUI.font(15))
                        Text("复制")
                            .font(YYUI.font(10))
                    }
                    .foregroundStyle(items.isEmpty ? YYColor.t3 : YYColor.t1)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, YYUI.s(8))
                }
                .buttonStyle(.plain)
                .disabled(items.isEmpty)

                Button {
                    confirmingDeleteNotes = true
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(YYUI.font(15))
                        Text(items.isEmpty ? String(localized: "删除") : String(localized: "删除 (\(items.count))"))
                            .font(YYUI.font(10))
                            .monospacedDigit()
                    }
                    .foregroundStyle(items.isEmpty ? YYColor.t3 : YYColor.danger)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, YYUI.s(8))
                }
                .buttonStyle(.plain)
                .disabled(items.isEmpty)
            }
            .padding(.horizontal, YYUI.s(8))
            .background(YYColor.card)
        }
    }

    private func noteRow(_ mark: Mark) -> some View {
        let editTitle = mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")
        let isSelected = selectingNotes && selectedNoteIDs.contains(mark.id)
        return HStack(alignment: .top, spacing: YYUI.s(10)) {
            if selectingNotes {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(YYUI.font(17))
                    .foregroundStyle(isSelected ? YYColor.ok : YYColor.t3)
                    .padding(.top, YYUI.s(5))
                    .accessibilityLabel(isSelected ? Text("已选") : Text("未选"))
            }
            VStack(alignment: .leading, spacing: YYUI.s(4)) {
                VStack(alignment: .leading, spacing: YYUI.s(5)) {
                    Button {
                        if selectingNotes {
                            toggleNoteSelection(mark)
                        } else {
                            model.go(to: mark)
                            dismiss()
                        }
                    } label: {
                        MarkText(mark: mark)
                            .font(YYUI.font(12.5, design: .serif))
                            .lineSpacing(YYUI.s(12.5) * 0.7)
                            .foregroundStyle(YYColor.t1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if let note = mark.note, !note.isEmpty {
                        let long = note.count > 120 || note.split(separator: "\n", omittingEmptySubsequences: false).count > 3
                        let isExpanded = expandedNotes.contains(mark.id)
                        let clamped = long && !isExpanded
                        VStack(alignment: .leading, spacing: YYUI.s(4)) {
                            Text(NoteRichText.attributed(note, size: YYUI.s(12), accent: tint.accent))
                                .font(.custom("Kaiti SC", size: YYUI.s(12)))
                                .foregroundStyle(YYColor.t1.opacity(0.92))
                                .lineLimit(clamped ? 4 : nil)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            if long && !selectingNotes {
                                Button(isExpanded ? String(localized: "收起") : String(localized: "展开全文")) {
                                    withAnimation(YYMotion.quick) {
                                        if isExpanded { expandedNotes.remove(mark.id) } else { expandedNotes.insert(mark.id) }
                                    }
                                }
                                .font(YYUI.font(10.5))
                                .foregroundStyle(YYColor.t2)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, YYUI.s(9))
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                    }
                }
                .padding(.vertical, YYUI.s(4))
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Text(place(section: mark.section, sentence: Int(mark.start.sentence)))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                    Spacer(minLength: YYUI.s(4))
                    if !selectingNotes {
                        Button(editTitle) { openThought(mark) }
                            .foregroundStyle(YYColor.t2)
                            .buttonStyle(.plain)
                            .fixedSize()
                            .padding(.vertical, YYUI.s(6))
                    }
                }
                .font(YYUI.font(10))
            }
        }
        .contentShape(.rect)
        .onTapGesture {
            if selectingNotes { toggleNoteSelection(mark) }
        }
        .contextMenu {
            if !selectingNotes {
                Button(editTitle, systemImage: "pencil") { openThought(mark) }
                Button("多选…", systemImage: "checkmark.circle") { toggleNoteSelection(mark) }
                Button("专注写作室…", systemImage: "arrow.up.left.and.arrow.down.right") { openThought(mark, focus: true) }
                Button("在正文调整划线范围", systemImage: "arrow.left.and.right") {
                    dismiss()
                    model.adjustRange(of: mark)
                }
                Button("分享书摘…", systemImage: "square.and.arrow.up") { shareMark(mark) }
                Divider()
                Button("复制原文", systemImage: "doc.on.doc") { model.copyText(mark.text) }
                if let note = mark.note, !note.isEmpty {
                    Button("复制想法", systemImage: "doc.on.doc") { model.copyText(note) }
                    Button("复制原文 + 想法", systemImage: "doc.on.doc") { model.copyQuoteAndNote(mark) }
                }
                Menu("更改样式", systemImage: "drop.halffull") {
                    ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                        Button(style.name) { model.setStyle(style, of: mark) }
                    }
                }
                if mark.note != nil {
                    Button("仅清空想法（留划线）", systemImage: "delete.left") { model.setNote(nil, of: mark) }
                }
                Button("删除划线", systemImage: "trash", role: .destructive) { model.deleteMark(mark) }
            }
        }
        .swipeActions {
            if !selectingNotes {
                Button("删除", role: .destructive) { model.deleteMark(mark) }
                    .tint(YYColor.swipeDanger)
            }
        }
    }

    /// "第三回 · 第 3 页", or the chapter when the pages are not counted yet.
    private func place(section: UInt32, sentence: Int) -> String {
        let chapter = model.detail?.chapterTitle(for: section)
        let page = model.estimatedPage(section: section, sentence: sentence).map { String(localized: "第 \($0) 页") }
        return [chapter, page].compactMap { $0 }.joined(separator: " · ")
    }

    private func empty(_ title: String, _ detail: String, action: (title: String, run: () -> Void)? = nil) -> some View {
        VStack(spacing: YYUI.s(5)) {
            Text(title).font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t2)
            Text(detail).font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
            if let action {
                Button(action.title, action: action.run)
                    .buttonStyle(YYButtonStyle(kind: .main))
                    .padding(.top, YYUI.s(10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if os(iOS)
/// 第一次进阅读器: faint tap zones — 上一页, 菜单, 下一页 — gone after a few seconds.
private struct PageTapHint: View {
    let paper: YYPaper
    var rtl: Bool = false
    @AppStorage(PageTurnPrefs.tapZoneKey) private var tapZoneRaw = TapTurnZone.horizontal.rawValue
    @AppStorage(PageTurnPrefs.tapSwapKey) private var tapSwap = false

    private var leftIsNext: Bool { rtl != tapSwap }
    private var leftTitle: String { leftIsNext ? String(localized: "下一页") : String(localized: "上一页") }
    private var rightTitle: String { leftIsNext ? String(localized: "上一页") : String(localized: "下一页") }

    var body: some View {
        Group {
            switch TapTurnZone.of(tapZoneRaw) {
            case .horizontal:
                HStack(spacing: 0) {
                    hZone(leftTitle, "chevron.left", 0.3, divider: true)
                    hZone(String(localized: "菜单"), "hand.tap", 0.4, divider: true)
                    hZone(rightTitle, "chevron.right", 0.3, divider: false)
                }
            case .vertical:
                VStack(spacing: 0) {
                    vZone(String(localized: "上一页"), "chevron.up", 0.3, divider: true)
                    vZone(String(localized: "菜单"), "hand.tap", 0.4, divider: true)
                    vZone(String(localized: "下一页"), "chevron.down", 0.3, divider: false)
                }
            case .both:
                HStack(spacing: 0) {
                    hZone(leftTitle, "chevron.left", 0.3, divider: true)
                    VStack(spacing: 0) {
                        vZone(String(localized: "上一页"), "chevron.up", 0.3, divider: true)
                        vZone(String(localized: "菜单"), "hand.tap", 0.4, divider: true)
                        vZone(String(localized: "下一页"), "chevron.down", 0.3, divider: false)
                    }
                    .containerRelativeFrame(.horizontal) { w, _ in w * 0.4 }
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(paper.ink.opacity(0.12)).frame(width: 0.5)
                    }
                    hZone(rightTitle, "chevron.right", 0.3, divider: false)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func hZone(_ title: String, _ symbol: String, _ share: CGFloat, divider: Bool) -> some View {
        GeometryReader { g in
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.yy(size: 20, weight: .medium))
                Text(title).font(.yy(size: 14, weight: .semibold))
            }
            .foregroundStyle(paper.ink.opacity(0.7))
            .frame(width: g.size.width, height: g.size.height)
            .background(paper.ink.opacity(title == String(localized: "菜单") ? 0.07 : 0.035))
            .overlay(alignment: .trailing) {
                if divider {
                    Rectangle().fill(paper.ink.opacity(0.12)).frame(width: 0.5)
                }
            }
        }
        .containerRelativeFrame(.horizontal) { w, _ in w * share }
    }

    private func vZone(_ title: String, _ symbol: String, _ share: CGFloat, divider: Bool) -> some View {
        GeometryReader { g in
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.yy(size: 20, weight: .medium))
                Text(title).font(.yy(size: 14, weight: .semibold))
            }
            .foregroundStyle(paper.ink.opacity(0.7))
            .frame(width: g.size.width, height: g.size.height)
            .background(paper.ink.opacity(title == String(localized: "菜单") ? 0.07 : 0.035))
            .overlay(alignment: .bottom) {
                if divider {
                    Rectangle().fill(paper.ink.opacity(0.12)).frame(height: 0.5)
                }
            }
        }
        .containerRelativeFrame(.vertical) { h, _ in h * share }
    }
}
#endif
