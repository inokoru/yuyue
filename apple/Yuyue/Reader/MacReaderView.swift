#if os(macOS)
import SwiftUI
import Translation
import YuyueCore

/// The book's own window: the paper fills it, the tools sit in the toolbar, the
/// reading capsule floats at the bottom and a panel on the right holds the contents, notes or
/// search results. Closing the panel puts the text back in the middle.
struct MacReaderView: View {
    @Bindable var model: ReaderModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage("reader.panel") private var savedPanel = ""
    private var panel: ReaderPanel? {
        get { model.panel }
        nonmutating set { model.panel = newValue }
    }
    @State private var typesetShown = false
    @State private var spacingOriginal: ReaderSettings?
    @State private var typesetTriggerBox = YYViewBox()
    @State private var spacingOverlayBox = YYViewBox()
    @State private var typesetTriggerRect: CGRect = .zero
    @State private var translateShown = false
    @State private var translateTriggerBox = YYViewBox()
    @State private var translateOverlayBox = YYViewBox()
    @State private var translateTriggerRect: CGRect = .zero
    @State private var progressTriggerBox = YYViewBox()
    @State private var progressOverlayBox = YYViewBox()
    @State private var progressTriggerRect: CGRect = .zero
    @State private var moreShown = false
    @State private var timerDirectShown = false
    @State private var restSessionID = UUID()
    @State private var infoShown = false
    @State private var listenShown = false
    @State private var tocPopoverShown = false
    @State private var hoverToc = false
    @State private var hoverListen = false
    @AppStorage(MacReaderBrightness.followKey) private var brightnessFollow = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false
    private enum ListenSheet: String, Identifiable {
        case voicePicker
        case cast
        case theatre
        case chapterExport
        var id: String { rawValue }
    }

    @State private var listenSheet: ListenSheet?
    @State private var readyVoicePickerShown = false
    @State private var pickedReadyVoiceID: String?
    @State private var thought: Mark?
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var translatePinned = false
    @State private var webSearchSheet: WebSearchRequest?
    @State private var webSearchClipMark: Mark?
    @State private var sharing: QuoteShare?
    /// Bottom reading capsule auto-hide & lock state:
    /// hidden while pointer is away from the bottom edge unless locked (`capsulePinned`),
    /// hovered, briefly peeking on playback start, or holding a popover/alert/listen-only state.
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage(ReaderFooterMode.storageKey) private var footerModeRaw = ReaderFooterMode.bookPage.rawValue
    @AppStorage(ImmersivePrefs.progressKey) private var hidesProgress = true
    @AppStorage(ImmersivePrefs.lineKey) private var keepsLine = true
    @AppStorage(ImmersivePrefs.footerKey) private var hidesFooter = false
    @AppStorage(ImmersivePrefs.normalHairlineKey) private var showsNormalHairline = false
    @State private var peek = false
    @State private var bottomEdgeHovered = false
    @State private var capsuleHovered = false
    @State private var hoverPrev = false
    @State private var hoverNext = false
    @State private var enterPeekTask: Task<Void, Never>?
    @State private var unpeekTask: Task<Void, Never>?
    @State private var briefPeekTask: Task<Void, Never>?
    private var barAway: Bool {
        MacReaderCapsulePrefs.shouldHide(
            pinned: capsulePinned,
            peeking: peek,
            listenPopoverOpen: listenShown || tocPopoverShown,
            listenOnly: model.listenOnly,
            capsuleModeActive: model.capsuleMode != .idle,
            hasAlert: model.capsuleAlert != nil,
            stepGuideOpen: stepGuideOpen
        )
    }
    @State private var windowWidth: CGFloat = 1040
    @State private var companionLayout = CompanionPanelLayout()
    @AppStorage("reader.panelWidth") private var panelWidth = 320.0
    /// The window 沉浸阅读 put into full screen, to take it out again.
    @State private var fullScreened: NSWindow?
    @FocusState private var searchFocused: Bool
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage("listen.stepGuideSeen") private var stepGuideSeen = false
    @State private var stepGuideOpen = false
    @State private var hoverStepGuideBtn = false
    /// 墨水屏 has no glass.
    private var liquid: Bool { liquidChosen && LiquidGlass.supported && !paper.isEink }

    private var paper: YYPaper { model.paperTokens }
    private var showsStepGuideButton: Bool {
        model.stepMode && model.player != nil && !model.listenOnly && !barAway
    }
    private var showsStepGuide: Bool {
        showsStepGuideButton && !listenShown && stepGuideOpen
    }

    var body: some View {
        applyLifecycle(
            to: applyMediaSheets(
                to: applyEditorSheets(
                    to: applyChromeAndOverlays(to: readerWorkspace)
                )
            )
        )
    }

    private var readerWorkspace: some View {
        let maxPanel = max(272.0, min(540.0, Double(windowWidth) * 0.50))
        let sideWidth = min(max(panelWidth, 272.0), maxPanel)
        let companionDockedInset = companionLayout.dockedPageInset
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                page
                    .padding(.trailing, companionDockedInset)
                    .animation(
                        companionLayout.isResizing || YYMotion.reduce
                            ? nil
                            : YYMotion.layout,
                        value: companionDockedInset
                    )
                if let panel, panel != .companion {
                    HStack(spacing: 0) {
                        YYResizeHandle(width: $panelWidth, minWidth: 272, maxWidth: maxPanel, defaultWidth: 320, chrome: .floatingCard)
                            .padding(.top, 6)
                            .padding(.bottom, 14)
                        side(panel)
                            .frame(width: sideWidth)
                            .padding(.trailing, 14)
                            .padding(.bottom, 14)
                            .padding(.top, 6)
                    }
                    .transition(YYMotion.slideTransition(edge: .trailing))
                }
            }
            .animation(YYMotion.reduce ? nil : YYMotion.standard, value: panel == nil || panel == .companion)

            MacCompanionDeck(
                layout: companionLayout,
                model: model,
                paper: paper,
                tint: tint,
                onClose: { panel = nil }
            ) {
                CompanionPanel(
                    model: model,
                    layout: companionLayout,
                    onOpenSettings: { openSettings() }
                ) {
                    panel = nil
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            windowWidth = size.width
            companionLayout.updateContainerSize(size)
        }
    }

    private var progressJumpOverlay: some View {
        YYInlineMenuOverlay(
            isPresented: model.progressJumpShown,
            cardWidth: 332,
            alignment: .centered,
            gap: 8,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: max(12, (windowWidth - 332) / 2), y: 54),
            respectTitlebar: true,
            triggerBox: progressTriggerBox,
            overlayBox: progressOverlayBox,
            triggerRect: $progressTriggerRect,
            onDismiss: {
                withAnimation(YYMotion.quick) {
                    model.progressJumpShown = false
                    model.progressJumpEditing = false
                }
            }
        ) { width in
            ProgressJumpCard(
                model: model,
                paper: paper,
                tint: tint,
                initialEditing: model.progressJumpEditing
            ) {
                withAnimation(YYMotion.quick) {
                    model.progressJumpShown = false
                    model.progressJumpEditing = false
                }
            }
            .frame(width: width)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var spacingOverlay: some View {
        YYInlineMenuOverlay(
            isPresented: spacingOriginal != nil,
            cardWidth: 374,
            alignment: .centered,
            gap: 9,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: max(12, windowWidth - 386), y: 52),
            respectTitlebar: true,
            triggerBox: typesetTriggerBox,
            overlayBox: spacingOverlayBox,
            triggerRect: $typesetTriggerRect,
            onDismiss: { spacingOriginal = nil }
        ) { width in
            if let original = spacingOriginal {
                MacSpacingCard(model: model, original: original, width: width) {
                    spacingOriginal = nil
                } back: {
                    spacingOriginal = nil
                    typesetShown = true
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var translateOverlay: some View {
        YYInlineMenuOverlay(
            isPresented: translateShown,
            cardWidth: 236,
            alignment: .centered,
            gap: 9,
            edgeMargin: 12,
            fallbackOrigin: CGPoint(x: max(12, windowWidth - 236 - 110), y: 52),
            respectTitlebar: true,
            triggerBox: translateTriggerBox,
            overlayBox: translateOverlayBox,
            triggerRect: $translateTriggerRect,
            onDismiss: {
                withAnimation(YYMotion.quick) { translateShown = false }
            }
        ) { width in
            MacReaderTranslatePopover(model: model, width: width) {
                withAnimation(YYMotion.quick) { translateShown = false }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var eyeCareAndBrightnessOverlay: some View {
        ZStack {
            if eyeCare, !paper.isEink {
                Color(hex: "#F5A63B")
                    .opacity(paper.isDark ? 0.08 : 0.12)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            if !brightnessFollow, !paper.isEink {
                let dim = max(0.0, (1.0 - min(max(readerBrightness, 0.35), 1.0)) * 0.62)
                Color.black.opacity(dim)
                    .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .animation(YYMotion.standard, value: eyeCare)
    }

    @ViewBuilder
    private var quickSearchOverlay: some View {
        if model.quickSearchShown, let library = model.library {
            QuickSearchPanel(library: library) { model.quickSearchShown = false } ask: { model.ask($0) }
                .preferredColorScheme(nil)
        }
    }

    private func applyChromeAndOverlays<V: View>(to content: V) -> some View {
        content
            .sheet(isPresented: $model.askingFinished) {
                if let library = model.library {
                    FinishedSheet(library: library, bookID: model.bookID) { model.askingFinished = false }
                        .frame(width: 400)
                }
            }
            .overlay { progressJumpOverlay }
            .overlay { translateOverlay }
            .overlay { spacingOverlay }
            .overlay { eyeCareAndBrightnessOverlay }
            .overlay {
                if let img = model.openImage {
                    ReaderImageLightbox(
                        image: img,
                        core: model.core,
                        bookID: model.bookID,
                        paper: paper
                    ) {
                        model.openImage = nil
                    }
                    .transition(YYMotion.popoverTransition(anchor: .center))
                }
            }
            .animation(YYMotion.standard, value: model.openImage != nil)
            .overlay { quickSearchOverlay }
            .background(paper.bg.ignoresSafeArea())
            .preferredColorScheme(paper.isDark ? .dark : .light)
            .tint(tint.accent)
            .toolbar { toolbar }
            .toolbar(model.immersive ? .hidden : .visible, for: .windowToolbar)
            .yyHideWindowToolbarChrome()
            // 24 in, vertically centered with the unified toolbar pills.
            .trafficLights(x: 24)
            .navigationTitle(model.detail?.summary.title ?? String(localized: "读书"))
            .focusedSceneValue(\.reader, model)
            .onChange(of: model.searchFieldWanted) { focusSearch() }
            .onChange(of: model.searchShown) { _, shown in
                if shown {
                    if panel != .search { panel = .search }
                    focusSearch()
                } else if panel == .search {
                    panel = ReaderPanel(rawValue: savedPanel)
                }
            }
    }

    private func applyEditorSheets<V: View>(to content: V) -> some View {
        content
            .modifier(SpeakerOthersSheet(model: model))
            .sheet(isPresented: $model.rulesShown) {
                ReplaceRulesView(core: model.core, bookID: model.bookID, bookTitle: model.detail?.summary.title ?? "", back: model.rulesFromSettings ? {
                    model.rulesShown = false
                    model.settingsShown = true
                } : nil) {
                    model.rulesShown = false
                }
            }
            .sheet(item: $model.quickColorSelection, onDismiss: {
                if model.pendingColorRuleDraft != nil {
                    model.colorRulesShown = true
                }
            }) { picked in
                SelectionColorRuleSheet(
                    core: model.core,
                    bookID: model.bookID,
                    bookTitle: model.detail?.summary.title ?? "",
                    rawText: picked.text,
                    onApplied: { toast in model.show(toast) },
                    onOpenFullEditor: { draft in
                        model.pendingColorRuleDraft = draft
                        model.quickColorSelection = nil
                    },
                    done: { model.quickColorSelection = nil }
                )
            }
            .sheet(isPresented: $model.colorRulesShown, onDismiss: {
                model.pendingColorRuleDraft = nil
            }) {
                ColorRulesView(
                    core: model.core,
                    bookID: model.bookID,
                    bookTitle: model.detail?.summary.title ?? "",
                    initialDraft: model.pendingColorRuleDraft,
                    done: {
                        model.colorRulesShown = false
                    }
                )
            }
            .sheet(isPresented: $infoShown) {
                if let library = model.library, let book = library.books.first(where: { $0.id == model.bookID }) {
                    EditInfoSheet(library: library, book: book)
                        .frame(width: 380)
                        .paperWindow()
                }
            }
            .sheet(isPresented: $model.fontBookShown) {
                FontBook(choose: { id in
                    FontRow.add(id)
                    model.update { FontShelf.shared.apply(id, to: &$0) }
                    FontShelf.shared.ensure(id)
                }, current: FontShelf.id(of: model.settings))
                .paperWindow()
            }
    }

    private func applyMediaSheets<V: View>(to content: V) -> some View {
        content
            .sheet(isPresented: $model.txtShown) {
                if let library = model.library {
                    TxtLayoutView(library: library, bookID: model.bookID, bookTitle: model.detail?.summary.title ?? "",
                                  go: { section in
                                      model.txtShown = false
                                      model.jump(section: section, sentence: 0)
                                  }) {
                        model.txtShown = false
                    }
                }
            }
            .sheet(item: $sharing) { quote in
                QuoteShareSheet(quote: quote) { sharing = nil }
                    .preferredColorScheme(nil)
            }
            .sheet(item: $thought) { mark in
                ThoughtSheet(
                    mark: mark,
                    subtitle: thoughtLine(mark),
                    onCopy: { model.copyText($0) },
                    onStyleChange: { model.setStyle($0, of: mark) }
                ) { text in
                    model.setNote(text, of: mark)
                    thought = nil
                } cancel: {
                    thought = nil
                }
            }
            .sheet(isPresented: $readyVoicePickerShown, onDismiss: {
                pickedReadyVoiceID = nil
                model.player?.dismissReadyOfflineVoice()
            }) {
                readyVoicePickerSheet
            }
            .sheet(item: $listenSheet) { sheet in
                listenSheetContent(sheet)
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
                        } else {
                            TranslatePrefs.copyToClipboard(snippet)
                        }
                        model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已摘录查词记录"), detail: req.query))
                    },
                    onClose: {
                        webSearchClipMark = nil
                        webSearchSheet = nil
                    }
                )
                .frame(width: 820, height: 640)
                .background(MacPaperSize(width: 820, height: 640))
                .buttonStyle(.automatic)
                .paperWindow()
            }
            .yySystemTranslationRunner(model.translator)
            .shadowingPracticeHost(request: Binding(get: { model.shadowingRequest }, set: { model.shadowingRequest = $0 }))
    }

    @ViewBuilder
    private func listenSheetContent(_ sheet: ListenSheet) -> some View {
        switch sheet {
        case .voicePicker:
            if let player = model.player {
                let castBook = (player.spot?.section ?? model.section).map {
                    (core: model.core, bookID: model.bookID, section: $0)
                }
                ListenCard.voicePickerSheet(player: player, castBook: castBook) {
                    listenSheet = nil
                }
            }
        case .cast:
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
                    onClose: { listenSheet = nil }
                )
            }
        case .theatre:
            if let dataDir = model.library?.dataDir {
                let sec = model.player?.spot?.section
                    ?? model.section
                    ?? (try? model.core.progress(bookId: model.bookID))?.position.section
                    ?? 0
                let lang = model.player?.language ?? model.detail?.summary.language ?? "zh-Hans"
                TheatreRootSheet(
                    core: model.core,
                    dataDir: dataDir,
                    bookID: model.bookID,
                    bookTitle: model.detail?.summary.title ?? "",
                    coverURL: model.detail?.summary.coverPath.map { URL(filePath: $0) },
                    sections: model.detail?.sections ?? [],
                    toc: model.detail?.toc ?? [],
                    currentSection: sec,
                    language: lang,
                    player: model.player,
                    onJumpToProse: { s, sent in
                        model.jumpToSectionSentence(section: s, sentence: sent)
                    },
                    onClose: { listenSheet = nil }
                )
            }
        case .chapterExport:
            if let player = model.player,
               let section = player.spot?.section ?? model.section,
               let voice = player.currentVoice(for: player.language)
            {
                ChapterAudioExportSheet(
                    core: model.core,
                    bookID: model.bookID,
                    section: section,
                    bookTitle: model.detail?.summary.title ?? player.bookTitle,
                    chapterTitle: model.chapterTitle ?? "",
                    language: player.language,
                    voice: voice,
                    onClose: { listenSheet = nil }
                )
                .buttonStyle(.automatic)
                .paperWindow()
            }
        }
    }

    private func applyLifecycle<V: View>(to content: V) -> some View {
        applyPanelObservers(
            to: content
                .onAppear { handleAppear() }
                .onChange(of: model.immersive) { _, on in
                    if on { spacingOriginal = nil; translateShown = false; model.progressJumpShown = false }
                    immerse(on)
                }
                .onChange(of: model.quickSearchShown) { _, shown in
                    if shown { spacingOriginal = nil; translateShown = false; model.progressJumpShown = false }
                }
                .onChange(of: model.progressJumpShown) { _, shown in
                    if shown {
                        let rect = progressTriggerBox.frameInContainer(progressOverlayBox.view)
                        if rect.width > 0 { progressTriggerRect = rect }
                        spacingOriginal = nil
                        typesetShown = false
                        translateShown = false
                        moreShown = false
                    }
                }
                .onChange(of: model.rulesShown) { _, shown in if shown { typesetShown = false; translateShown = false; moreShown = false; model.progressJumpShown = false } }
                .onChange(of: model.colorRulesShown) { _, shown in if shown { typesetShown = false; translateShown = false; moreShown = false; model.progressJumpShown = false } }
        )
    }

    private func applyPanelObservers<V: View>(to content: V) -> some View {
        content
            .onChange(of: model.readHighlightShown) { _, shown in
                if shown {
                    typesetShown = false; translateShown = false
                    moreShown = true
                    model.readHighlightShown = false
                }
            }
            .onChange(of: model.txtShown) { _, shown in if shown { typesetShown = false; translateShown = false; moreShown = false } }
            .onChange(of: model.fontBookShown) { _, shown in if shown { typesetShown = false; translateShown = false; moreShown = false } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                // Leaving full screen by the green button or the menu leaves 沉浸 too.
                guard model.immersive, let window = note.object as? NSWindow, window === fullScreened else { return }
                fullScreened = nil
                model.immersive = false
            }
            .onDisappear {
                cancelCapsuleHoverTasks()
                RestReminderManager.shared.endSession(id: restSessionID)
            }
            .onChange(of: panel) { _, new in
                if new != .search { savedPanel = new?.rawValue ?? "" }
                if new != .search, model.searchShown { model.endSearch() }
                companionLayout.setOpen(new == .companion)
            }
            .task {
                // Time spent in each chapter, written every half minute.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    model.tick()
                }
            }
    }

    private func handleAppear() {
        RestReminderManager.shared.beginSession(id: restSessionID) { [weak model] in
            let isListening = model?.isPlaying == true
            let isSleepArmed = (model?.player?.sleep ?? .off) != .off
            return RestReminderManager.SessionSnapshot(
                isListening: isListening,
                isSleepArmed: isSleepArmed,
                pauseListening: { model?.player?.pause() }
            )
        }
        // A question from 搜索 · 问 opened this window on 书伴.
        if model.companion.turns.isEmpty {
            panel = ReaderPanel(rawValue: savedPanel).flatMap {
                $0 == .search ? nil : $0
            }
        }
        model.pager.prefersTwoColumns = UserDefaults.standard.object(forKey: "reader.twoColumns") as? Bool ?? true
        #if DEBUG
        // `-debugPanel toc|notes|companion` · `-debugQuery 宝玉` · `-debugListen 1` · `-debugTypeset 1`
        let d = UserDefaults.standard
        if let p = d.string(forKey: "debugPanel") { panel = ReaderPanel(rawValue: p) }
        if let q = d.string(forKey: "debugQuery") {
            model.searchShown = true
            panel = .search
            model.query = q
            model.search()
        }
        if d.bool(forKey: "debugSpeakerPick") { Task { try? await Task.sleep(for: .seconds(3)); model.debugSpeakerPick() } }
        if d.bool(forKey: "debugListen") { Task { try? await Task.sleep(for: .seconds(1.5)); listenShown = true } }
        if let sheet = d.string(forKey: "debugSheet") {
            Task {
                try? await Task.sleep(for: .seconds(2.0))
                switch sheet {
                case "cast": listenSheet = .cast
                case "theatre": listenSheet = .theatre
                default: break
                }
            }
        }
        // `-debugSeed 1`: a few highlights to look at (use with -debugLibrary).
        if d.bool(forKey: "debugSeed"), model.marks.isEmpty, let section = model.section ?? model.detail?.start {
            let p = { (s: UInt32, o: UInt32) in TextPoint(sentence: s, offset: o) }
            _ = try? model.core.addMark(book: model.bookID, section: section, start: p(1, 0), end: p(1, 12), text: String(localized: "那年冬天，祖母死了，父亲的差使"), style: .yellow, note: nil)
            _ = try? model.core.addMark(book: model.bookID, section: section, start: p(4, 0), end: p(4, 10), text: String(localized: "父亲说，“事已如此，不必难过"), style: .wave, note: String(localized: "父亲的话，是安慰我，也是安慰他自己。"))
            _ = try? model.core.addMark(book: model.bookID, section: section, start: p(6, 2), end: p(6, 12), text: String(localized: "家中光景很是惨淡"), style: .pink, note: nil)
            model.reloadNotes()
        }
        // `-debugWord fortune`: clicks the word where it first shows on the page (quietly);
        // `-debugDouble 3`: double-clicks sentence 3; `-debugTranslate 1`: turns 译 on.
        if d.bool(forKey: "debugTranslate") { model.setTranslateShown(true) }
        if let w = d.string(forKey: "debugWord") {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if let r = await model.pager.current?.ask("yy.wordAt(w)", ["w": w]),
                   let data = try? JSONSerialization.data(withJSONObject: r),
                   let word = try? JSONDecoder().decode(ReaderMessage.Word.self, from: data) {
                    model.look(up: word, quiet: true)
                }
            }
        }
        if d.object(forKey: "debugDouble") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if let m = ReaderMessage(body: ["type": "doubleTap", "sentence": d.integer(forKey: "debugDouble"), "x": 120, "y": 300]) {
                    model.pager(model.pager, doubleTapped: m)
                }
            }
        }
        // `-debugSelect "2,0,2,9"`: selects that much of the page, as a drag would.
        if let spec = d.string(forKey: "debugSelect") {
            let n = spec.split(separator: ",").compactMap { Int($0) }
            if n.count == 4 {
                Task {
                    try? await Task.sleep(for: .seconds(2.5))
                    model.pager.current?.call("yy.select(a, b)", ["a": ["s": n[0], "o": n[1]], "b": ["s": n[2], "o": n[3]]])
                }
            }
        }
        // `-debugAsk 问题`: asks 书伴 once the page is up.
        // `-debugScope whole` asks the whole book; `-debugCite n` then taps the answer's [n].
        if let q = d.string(forKey: "debugAsk") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                if d.string(forKey: "debugScope") == "whole" { model.companion.scope = .whole }
                model.ask(q)
                let n = d.integer(forKey: "debugCite")
                guard n > 0 else { return }
                for _ in 0 ..< 40 where model.companion.busy { try? await Task.sleep(for: .milliseconds(250)) }
                if let source = model.companion.turns.last?.answer?.sources[n] { model.companion.show(source) }
            }
        }
        if d.bool(forKey: "debugImmersive") { Task { try? await Task.sleep(for: .seconds(1)); model.immersive = true } }
        if d.bool(forKey: "debugSpacing") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                spacingOriginal = model.settings
            }
        } else if d.bool(forKey: "debugTypeset") {
            Task { try? await Task.sleep(for: .seconds(1.5)); typesetShown = true }
        }
        if d.bool(forKey: "debugRules") { Task { try? await Task.sleep(for: .seconds(1.5)); model.rulesShown = true } }
        if d.bool(forKey: "debugTxt") { Task { try? await Task.sleep(for: .seconds(1.5)); model.txtShown = true } }
        // `-debugReaderQuick 1`: the book window's ⌘K. `-debugListenOnly 1`: listen only, hide the original text.
        if d.bool(forKey: "debugReaderQuick") { Task { try? await Task.sleep(for: .seconds(1)); model.quickSearchShown = true } }
        if d.bool(forKey: "debugListenOnly") { Task { try? await Task.sleep(for: .seconds(1.5)); model.listenOnly = true } }
        // `-debugThought 1`: the thought sheet for the first note (use with -debugSeed).
        if d.bool(forKey: "debugThought") { Task { try? await Task.sleep(for: .seconds(2)); thought = model.marks.first } }
        // `-debugSpeechFail 1`: 朗读停下了, the paper card with 关上 / 换成系统声音.
        if d.bool(forKey: "debugSpeechFail") || d.string(forKey: "debugSpeechFail") == "close" {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                model.player?.failure = String(localized: "云端声音没连上，检查一下网络；也可以先换成系统声音接着听。")
                // `-debugSpeechFail close`: and then 关上, as a click would.
                if d.string(forKey: "debugSpeechFail") == "close" {
                    try? await Task.sleep(for: .seconds(1.5))
                    model.player?.failure = nil
                }
            }
        }
        if d.object(forKey: "debugSection") != nil { Task { try? await Task.sleep(for: .seconds(1)); model.jump(section: UInt32(d.integer(forKey: "debugSection")), sentence: 0) } }
        // `-debugPlay 1`: reads aloud from the page a moment after opening. `-debugSleepReturn 1`:
        // as if the timer stopped it last night, twelve sentences into the chapter.
        if d.bool(forKey: "debugPlay") { Task { try? await Task.sleep(for: .seconds(2.5)); model.togglePlay() } }
        if d.bool(forKey: "debugSleepReturn") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard let s = model.section else { return }
                UserDefaults.standard.set([Int(s), 12, Int(Date().timeIntervalSince1970) - 10 * 3600], forKey: ReaderModel.sleepKey(model.bookID))
                model.offerSleepReturn()
            }
        }
        #endif
        model.pager.menuItems = { menuItems() }
        let box = model
        model.pager.keyHandler = { [weak box] event in box.map { Self.key(event, model: $0) } ?? false }
        companionLayout.setOpen(panel == .companion)
    }

    // MARK: The page

    private var page: some View {
        ZStack {
            PagerView(pager: model.pager)
                // yy.autoScreen measures the WebView, excluding the toolbar and any docked panel.
                .overlay(alignment: .bottom) { AutoPageOverlay(model: model).allowsHitTesting(false) }
            ZStack {
                if model.listenOnly { ListenOnlyCover(model: model).transition(.opacity) }
            }
            .animation(YYMotion.standard, value: model.listenOnly)
            // A card fades as it goes (it grows out of the words as it comes, on its own); one
            // card giving way to another of the same kind just moves.
            ZStack { cards }
                .animation(YYMotion.exit, value: cardKind)
            ZStack { multiTranslateOverlay }
                .animation(YYMotion.exit, value: multiTranslate?.id)
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                UndoToast(toast: toast) { model.undoToast() }
                    .padding(.top, 10)
                    .transition(UndoToast.transition)
                    .id(toast.id)
            } else if let badge = model.autoPage.speedBadge {
                Text(badge)
                    .font(.yy(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(YYColor.glass, in: .capsule)
                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        }
        .yyToastMotion(value: model.toast?.id)
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let e = model.elsewhere {
                    ElsewhereCard(elsewhere: e, tint: tint, stay: { model.elsewhere = nil }, jump: { model.jumpElsewhere() })
                        .frame(width: 396)
                        .transition(YYMotion.slideTransition(edge: .bottom))
                }
                if let open = model.openNote {
                    FootnoteCard(open: open, bookTitle: model.detail?.summary.title ?? "", tint: tint,
                                 toNotes: { model.goToNotes() }, done: { model.openNote = nil })
                        .frame(width: 396)
                        .transition(YYMotion.slideTransition(edge: .bottom))
                }
                if let back = model.sleepReturn {
                    SleepReturnCard(when: back.when, place: "\(back.chapter) \(back.at)") { model.answerSleepReturn(go: $0) }
                        .transition(YYMotion.slideTransition(edge: .bottom))
                }
                if let back = model.returnTo, !model.immersive || peek {
                    ReturnPill(
                        page: back.page,
                        paper: paper,
                        direction: model.returnDirection,
                        dismiss: { model.dismissReturn() },
                        action: { model.goBack() }
                    )
                    .transition(YYMotion.slideTransition(edge: .bottom))
                }
                AutoPageFloatingControls(model: model)
                if showsStepGuide {
                    MacStepGuideRibbon(paper: paper, tint: tint) {
                        stepGuideSeen = true
                        stepGuideOpen = false
                    }
                    .onHover { over in
                        capsuleHovered = over
                        syncCapsuleHoverState()
                    }
                    .transition(YYMotion.slideTransition(edge: .bottom))
                }
                bottomCapsuleRow
                    .onHover { over in
                        capsuleHovered = over
                        syncCapsuleHoverState()
                    }
            }
            .padding(.bottom, 18)
            .animation(YYMotion.layout, value: barAway)
            .animation(YYMotion.standard, value: showsStepGuide)
            .animation(YYMotion.standard, value: showsStepGuideButton)
            .animation(YYMotion.standard, value: model.player?.readyOfflineVoice?.id)
            .animation(YYMotion.standard, value: model.toast?.id)
            .animation(YYMotion.standard, value: model.elsewhere == nil)
            .animation(YYMotion.standard, value: model.returnTo == nil)
            .animation(YYMotion.standard, value: model.openNote)
            .animation(YYMotion.standard, value: model.sleepReturn)
        }
        .onChange(of: showsStepGuideButton && !listenShown, initial: true) { _, canShow in
            if canShow {
                if !stepGuideSeen {
                    stepGuideSeen = true
                    stepGuideOpen = true
                }
            } else if stepGuideOpen {
                stepGuideOpen = false
            }
        }
        .overlay(alignment: .top) {
            if model.textVersion, !model.chapterOnlyHere {
                TextVersionBanner(paper: paper, core: model.core, book: model.bookID).padding(.horizontal, 16).padding(.top, 2)
            }
        }
        .overlay(alignment: .top) {
            ZStack {
                if RestReminderManager.shared.bannerVisible, spacingOriginal == nil, !typesetShown {
                    RestReminderBanner(
                        paper: paper,
                        tint: tint,
                        intervalMinutes: RestReminderManager.shared.intervalMinutes,
                        onSnooze: {
                            withAnimation(YYMotion.standard) {
                                RestReminderManager.shared.snooze()
                            }
                        },
                        onAcknowledge: {
                            withAnimation(YYMotion.standard) {
                                RestReminderManager.shared.acknowledge()
                            }
                        }
                    )
                    .padding(.top, 10)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if model.chapterOnlyHere {
                    ChapterOnlyBanner(paper: paper)
                        .frame(maxWidth: 460)
                        .padding(.top, 2)
                        .padding(.horizontal, 24)
                        .transition(.opacity)
                }
            }
            .animation(YYMotion.standard, value: model.chapterOnlyHere)
            .animation(YYMotion.standard, value: RestReminderManager.shared.bannerVisible)
        }
        // 跳过了片头: offered for 5 seconds.
        .task(id: model.player?.skippedHead) {
            guard model.player?.skippedHead != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            model.player?.dismissHead()
        }
        .onReceive(NotificationCenter.default.publisher(for: Audiobooks.timingsChanged)) { _ in model.timingsChanged() }
        .overlay(alignment: .trailing) {
            if model.effectiveMode == .scrolled,
               !model.listenOnly,
               !model.searchShown,
               model.detail?.summary.format != .podcast {
                ScrolledEdgeScrubber(
                    model: model,
                    paper: paper,
                    tint: tint,
                    topInset: 14,
                    bottomInset: barAway ? 26 : 86
                )
            }
        }
        .overlay(alignment: .bottom) {
            // Quiet single-line reading footer shown while the floating capsule is tucked away.
            if barAway,
               !model.listenOnly,
               !model.searchShown,
               model.detail?.summary.format != .podcast,
               (model.immersive ? !hidesProgress : !hidesFooter) {
                HStack(spacing: 12) {
                    Text(model.chapterTitle ?? model.detail?.summary.title ?? "")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 12)
                    Text(model.footerProgressText(mode: ReaderFooterMode.of(footerModeRaw)))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.yy(size: 11))
                .foregroundStyle(paper.ink2.opacity(0.8))
                .padding(.horizontal, max(24, model.activeSideMargin))
                .padding(.bottom, 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // Bottom progress hairline: independent in normal mode, optional when hidden in 沉浸阅读.
            ZStack {
                let showHairline = model.immersive ? (hidesProgress && keepsLine) : showsNormalHairline
                if showHairline, barAway {
                    GeometryReader { g in
                        Rectangle().fill(paper.ink.opacity(0.22))
                            .frame(width: g.size.width * model.bookFraction, height: 1.5)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            // Gives way to the capsule as it rises, and comes back as it settles.
            .animation(YYMotion.quick, value: barAway)
        }
        .overlay(alignment: .bottom) {
            // Click-through AppKit NSTrackingArea strip along the bottom edge so hovering over
            // WKWebView reliably summons the capsule without ever blocking clicks or text selection.
            MacReaderBottomHoverSensor { inside in
                if bottomEdgeHovered != inside {
                    bottomEdgeHovered = inside
                    syncCapsuleHoverState()
                }
            }
            .frame(height: 28)
            .onChange(of: model.isPlaying) { _, playing in
                if playing { triggerBriefCapsulePeek(seconds: 2.2) }
            }
            .onChange(of: listenShown) { _, shown in
                if !shown { syncCapsuleHoverState() }
            }
            .onChange(of: tocPopoverShown) { _, shown in
                if !shown { syncCapsuleHoverState() }
            }
            .onChange(of: capsulePinned) { _, pinned in
                if pinned { cancelCapsuleHoverTasks() } else { syncCapsuleHoverState() }
            }
        }
        .frame(maxWidth: .infinity)
        .environment(\.yyButtonOnPaper, paper.id == "sage")
    }

    /// 分享书摘 for a highlight or what is selected.
    private func share(_ text: String, note: String?, section: UInt32) {
        let summary = model.detail?.summary
        let chapter = model.detail?.chapterTitle(for: section)
        sharing = QuoteShare(text: text, note: note, title: summary?.title ?? "", author: summary?.authors.first,
                             chapter: chapter == summary?.title ? nil : chapter, coverPath: summary?.coverPath)
        model.dismissCards()
    }

    /// 沉浸阅读 fills the screen; leaving it gives the window back as it was.
    private func immerse(_ on: Bool) {
        cancelCapsuleHoverTasks()
        peek = false
        if on {
            #if DEBUG
            // `-debugImmersive 1` looks at it without taking over the screen.
            if UserDefaults.standard.bool(forKey: "debugImmersive") { return }
            #endif
            guard let window = NSApp.keyWindow, !window.styleMask.contains(.fullScreen) else { return }
            fullScreened = window
            window.toggleFullScreen(nil)
        } else if let window = fullScreened {
            fullScreened = nil
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        let episode = model.detail?.summary.format == .podcast
        ShelfButtonToolbar(liquid: liquid, ink: paper.ink, glass: paper.glass, line: paper.line,
                           title: episode ? String(localized: "播客") : String(localized: "书架")) {
            openWindow(id: "library")
            if episode { NotificationCenter.default.post(name: .showPodcasts, object: nil) }
        }
        if model.searchShown {
            if liquid {
                ToolbarItem(placement: .principal) { searchField }
            } else {
                ToolbarItem(placement: .principal) { searchField.yyGlass(Capsule(), fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.3 : 0.06, radius: 7, liquid: false) }
                    .withoutGlass()
            }
        } else {
            ToolbarItem(placement: .principal) {
                let isPodcast = model.detail?.summary.format == .podcast
                let pct = Int((model.bookFraction * 100).rounded())
                let accent = paper.isEink ? paper.ink : (paper.isDark ? tint.paperAccentDark : tint.paperAccentLight)
                Button {
                    guard !isPodcast else { return }
                    if !model.progressJumpShown {
                        let rect = progressTriggerBox.frameInContainer(progressOverlayBox.view)
                        if rect.width > 0 { progressTriggerRect = rect }
                        typesetShown = false
                        translateShown = false
                        moreShown = false
                        model.progressJumpEditing = false
                    }
                    withAnimation(YYMotion.quick) { model.progressJumpShown.toggle() }
                } label: {
                    VStack(spacing: 1) {
                        Text(model.detail?.summary.title ?? "")
                            .font(.yy(size: 13, weight: .semibold))
                            .foregroundStyle(paper.ink)
                        HStack(spacing: 4) {
                            Text(subtitle)
                                .foregroundStyle(paper.ink2)
                            if !isPodcast {
                                Text("·")
                                    .foregroundStyle(paper.ink2.opacity(0.6))
                                Text("\(pct)%")
                                    .foregroundStyle(accent)
                                    .fontWeight(.semibold)
                                    .contentTransition(.numericText(value: Double(pct)))
                                    .animation(YYMotion.quick, value: pct)
                                Image(systemName: "chevron.down")
                                    .font(.yy(size: 8.5, weight: .semibold))
                                    .foregroundStyle(paper.ink2.opacity(0.65))
                                    .rotationEffect(.degrees(model.progressJumpShown ? 180 : 0))
                                    .animation(YYMotion.quick, value: model.progressJumpShown)
                            }
                        }
                        .font(.yy(size: 10.5))
                        .monospacedDigit()
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .frame(minWidth: 200, maxWidth: 360)
                    .background(
                        model.progressJumpShown ? accent.opacity(paper.isDark ? 0.16 : 0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .contentShape(.rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .background(YYViewAnchor(box: progressTriggerBox))
                .help(isPodcast ? "" : String(localized: "调节进度或跳页 ⌘⌥G"))
            }
            .withoutGlass()
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                if let recap = model.recap {
                    RecapTopPill(recap: recap, tint: tint, paper: paper) { model.openRecap() }
                }
                ReaderTimerStatusPill(
                    player: model.player,
                    unit: model.detail?.summary.format == .podcast ? String(localized: "集") : String(localized: "章"),
                    paper: paper,
                    tint: tint
                ) {
                    typesetShown = false
                    translateShown = false
                    moreShown = false
                    timerDirectShown.toggle()
                }
                .popover(isPresented: $timerDirectShown, arrowEdge: .bottom) {
                    ReaderTimerView(
                        player: model.player,
                        unit: model.detail?.summary.format == .podcast ? String(localized: "集") : String(localized: "章"),
                        chapterMinutesLeft: model.chapterMinutesLeft,
                        initialTab: ReaderTimerSummary.defaultTabForDirectOpen(player: model.player)
                    )
                    .frame(width: 300)
                    .padding(14)
                    .presentationBackground(YYColor.card)
                }
                tools
            }
        }
        .withoutGlass()
    }

    // MARK: The tool capsule

    /// What's open is in the paper's theme colour on a soft pad; the capsule is
    /// Liquid Glass or frosted.
    private var tools: some View {
        HStack(spacing: MacToolbar.toolSpacing) {
            tool(model.isPlaying ? String(localized: "暂停") : String(localized: "朗读"), model.isPlaying ? "pause.fill" : "play.fill",
                 help: model.isPlaying ? String(localized: "暂停 空格") : String(localized: "朗读 空格"), on: model.isPlaying) { model.togglePlay() }
                .accessibilityIdentifier("yy.reader.listen")
            tool(String(localized: "目录"), "list.bullet", help: String(localized: "目录、书签 ⌘⌥T"), on: panel == .toc) { panel = panel == .toc ? nil : .toc }
                .accessibilityIdentifier("yy.reader.toc")
            tool(String(localized: "书内搜索"), "magnifyingglass", help: String(localized: "书内搜索 ⌘F"), on: model.searchShown) {
                model.searchShown ? closeSearch() : startSearch()
            }
            .accessibilityIdentifier("yy.reader.search")
            tool(String(localized: "排版"), nil, help: String(localized: "排版"), on: typesetShown || spacingOriginal != nil) {
                if spacingOriginal != nil {
                    spacingOriginal = nil
                    return
                }
                translateShown = false
                typesetShown.toggle()
            }
            .accessibilityIdentifier("yy.reader.typeset")
            .background(YYViewAnchor(box: typesetTriggerBox))
            .popover(isPresented: $typesetShown, arrowEdge: .bottom) {
                TypesetCard(model: model) {
                    let rect = typesetTriggerBox.frameInContainer(spacingOverlayBox.view)
                    if rect.width > 0 { typesetTriggerRect = rect }
                    typesetShown = false
                    spacingOriginal = model.settings
                }
                .presentationBackground(YYColor.card)
            }
            if model.detail?.summary.format != .podcast {
                let prog = model.translateProgress
                let translateHelp: String = if let prog {
                    prog.total > 0
                        ? String(localized: "正在翻译为 \(prog.targetLabel)（\(prog.completed)/\(prog.total)）")
                        : String(localized: "正在翻译为 \(prog.targetLabel)")
                } else {
                    switch model.translateMode {
                    case .off: String(localized: "译文：原文 / 双语对照 / 仅译文")
                    case .bilingual: String(localized: "译文：双语对照")
                    case .only: String(localized: "译文：仅译文")
                    }
                }
                let inlineProgress: String? = prog.map {
                    $0.total > 0 ? "\($0.completed)/\($0.total)" : String(localized: "翻译中")
                }
                tool(
                    String(localized: "译"),
                    "translate",
                    help: translateHelp,
                    on: model.translateShown || translateShown || prog != nil,
                    loading: prog != nil,
                    loadingText: inlineProgress
                ) {
                    if !translateShown {
                        let rect = translateTriggerBox.frameInContainer(translateOverlayBox.view)
                        if rect.width > 0 { translateTriggerRect = rect }
                        typesetShown = false
                        moreShown = false
                    }
                    withAnimation(YYMotion.quick) { translateShown.toggle() }
                }
                .background(YYViewAnchor(box: translateTriggerBox))
            }
            GlassToolDivider(color: paper.line)
            tool(String(localized: "书伴"), "sparkle", help: String(localized: "书伴 ⌘J"), on: panel == .companion) { panel = panel == .companion ? nil : .companion }
                .accessibilityIdentifier("yy.reader.companion")
            tool(String(localized: "笔记"), nil, asset: "tab-notes", help: String(localized: "笔记 ⌘⌥N"), on: panel == .notes) { panel = panel == .notes ? nil : .notes }
                .accessibilityIdentifier("yy.reader.notes")
            tool(String(localized: "更多"), "ellipsis", help: String(localized: "更多控制"), on: moreShown) {
                translateShown = false
                moreShown.toggle()
            }
            .accessibilityIdentifier("yy.reader.more")
                .popover(isPresented: $moreShown, arrowEdge: .bottom) {
                    MacReaderMorePopover(
                        model: model,
                        openInfo: { infoShown = true },
                        openListen: {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                listenShown = true
                            }
                        },
                        openChapterExport: {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                listenSheet = .chapterExport
                            }
                        },
                        dismiss: { moreShown = false }
                    )
                    .presentationBackground(YYColor.card)
                }
        }
        .padding(.horizontal, MacToolbar.capsulePadX)
        .frame(height: MacToolbar.capsuleHeight)
        .fixedSize(horizontal: true, vertical: false)
        .yyGlass(Capsule(), fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.3 : 0.06, radius: 7,
                 interactive: true, liquid: !paper.isEink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("阅读工具")
    }

    private func tool(_ title: String, _ symbol: String?, asset: String? = nil, help: String, on: Bool, loading: Bool = false, loadingText: String? = nil, action: @escaping () -> Void) -> some View {
        let accent = paper.isDark ? tint.paperAccentDark : tint.paperAccentLight
        return GlassTool(title: title, symbol: symbol, asset: asset, help: help, on: on, loading: loading, loadingText: loadingText, accent: accent,
                         soft: accent.opacity(paper.isDark ? 0.18 : 0.12), ink: paper.ink, action: action)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let author = model.detail?.summary.authors.first { parts.append(author) }
        if let chapter = model.chapterTitle, model.detail?.toc.count ?? 0 > 1 {
            parts.append(ChapterTitle(chapter).number ?? chapter)
        }
        if model.detail?.summary.format == .podcast {
            // An episode isn't paged for the listener: the show (its author) and how long it runs.
            if let m = model.detail?.summary.listenMinutes, m > 0 { parts.append(String(localized: "约 \(Int(m)) 分钟")) }
        } else if let page = model.bookPage {
            parts.append(String(localized: "第 \(page) / \(model.totalEstimatedPages) 页"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: 13.5, weight: .medium))
                .foregroundStyle(paper.ink2)
            TextField("书内搜索", text: $model.query)
                .textFieldStyle(.plain)
                .font(.yy(size: 13, weight: .semibold))
                .focused($searchFocused)
                .frame(minWidth: 72, idealWidth: 96, maxWidth: 112)
                .onSubmit { model.nextHit(forward: true) }
                .onChange(of: model.query) { model.search() }
                .onKeyPress(.escape) {
                    closeSearch()
                    return .handled
                }
            if !model.query.isEmpty {
                Text(model.hits.isEmpty ? String(localized: "未找到匹配内容") : (model.hitsCapped ? String(localized: "第 \((model.hitIndex ?? 0) + 1) / \(model.hits.count)+ 处") : String(localized: "第 \((model.hitIndex ?? 0) + 1) / \(model.hits.count) 处")))
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(model.hits.isEmpty ? paper.ink2 : paper.ink)
                    .monospacedDigit()
                    .fixedSize()
            }
            Divider().frame(height: 14)
            Button { model.nextHit(forward: false) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel(Text("上一处"))
                .help(String(localized: "上一处 ⇧⌘G"))
                .buttonStyle(.borderless)
                .disabled(model.hits.isEmpty)
            Button { model.nextHit(forward: true) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel(Text("下一处"))
                .help(String(localized: "下一处 ⌘G"))
                .buttonStyle(.borderless)
                .disabled(model.hits.isEmpty)
            Button { closeSearch() } label: {
                Image(systemName: "xmark")
                    .accessibilityLabel(Text("结束搜索"))
                    .font(.yy(size: 10.5, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(paper.line, in: .circle)
            }
            .buttonStyle(.plain)
            .help("收起 Esc")
        }
        .padding(.horizontal, 10)
        .frame(height: MacToolbar.capsuleHeight)
    }

    private func startSearch() {
        model.startSearch()
    }

    /// The field is new in the toolbar and the page (a web view) holds the keyboard: ask for it
    /// once the toolbar has it, and again when that has settled, or typing goes to the page.
    private func focusSearch() {
        Task {
            searchFocused = true
            // A field in the toolbar doesn't answer to focus state here; hand it the keyboard
            // directly once the toolbar has it.
            try? await Task.sleep(for: .milliseconds(80))
            guard let window = NSApp.keyWindow, let field = Self.field(in: window.contentView?.superview, placeholder: String(localized: "书内搜索")) else { return }
            if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
        }
    }

    private static func field(in view: NSView?, placeholder: String) -> NSTextField? {
        guard let view else { return nil }
        if let f = view as? NSTextField, f.isEditable, f.placeholderString == placeholder { return f }
        for sub in view.subviews { if let f = field(in: sub, placeholder: placeholder) { return f } }
        return nil
    }

    private func closeSearch() {
        model.endSearch()
    }

    // MARK: The reading capsule

    @ViewBuilder private var bottomCapsuleRow: some View {
        let ready = model.listenOnly ? nil : model.player?.readyOfflineVoice
        if !barAway || ready != nil {
            HStack(spacing: 10) {
                if !barAway {
                    capsule.transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if showsStepGuideButton {
                    stepGuideToggleOrb
                        .transition(.scale(scale: 0.90).combined(with: .opacity))
                }
                if let ready {
                    ReadyOfflineVoiceOrb(
                        voiceID: ready.id,
                        voiceName: Voices.title(ready),
                        paper: paper,
                        openPicker: {
                            pickedReadyVoiceID = ready.id
                            readyVoicePickerShown = true
                        },
                        dismiss: { model.player?.dismissReadyOfflineVoice() }
                    )
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }
        }
    }

    private var stepGuideToggleOrb: some View {
        let accent = paper.isEink ? paper.ink : tint.accent
        let active = showsStepGuide
        let innerFill: Color = if active {
            paper.isEink ? paper.ink.opacity(0.12) : tint.accentSoft
        } else if hoverStepGuideBtn {
            paper.ink.opacity(paper.isDark ? 0.12 : 0.07)
        } else {
            .clear
        }
        return Button {
            stepGuideSeen = true
            if listenShown { listenShown = false }
            withAnimation(YYMotion.standard) {
                stepGuideOpen.toggle()
            }
        } label: {
            Image(systemName: "questionmark")
                .font(.yy(size: 13, weight: .semibold))
                .foregroundStyle(active ? accent : (hoverStepGuideBtn ? paper.ink : paper.ink2))
                .frame(width: 30, height: 30)
                .background(innerFill, in: .circle)
                .frame(width: 38, height: 38)
                .contentShape(.circle)
        }
        .buttonStyle(YYPressStyle(scale: 0.94))
        .onHover { hoverStepGuideBtn = $0 }
        .animation(YYMotion.quick, value: hoverStepGuideBtn)
        .animation(YYMotion.quick, value: active)
        .clipShape(Circle())
        .modifier(StepOrbGlass(paper: paper, active: active, accent: accent))
        .help(String(localized: "逐句朗读"))
        .accessibilityLabel(Text("逐句朗读"))
    }

    @ViewBuilder private var readyVoicePickerSheet: some View {
        if let player = model.player {
            let lang = player.language
            let section = player.spot?.section ?? model.section ?? 0
            let bookLine = CloneVoiceView.nextBookSentence(core: model.core, bookID: model.bookID, section: section, player: player, language: lang)
            let previewText = bookLine.isEmpty ? VoicePickerSheet.sampleText(for: lang) : bookLine
            let currentName = player.currentVoice(for: lang).map(Voices.title)
            let keepLabel = currentName.map { String(localized: "暂不更换，继续用「\($0)」") } ?? String(localized: "暂不更换")
            VoicePickerSheet(
                title: String(localized: "选择声音"),
                language: lang,
                bookID: model.bookID,
                selectedID: player.currentVoice(for: lang)?.id,
                sampleText: VoicePickerSheet.sampleText(for: lang),
                previewSentence: bookLine.isEmpty ? nil : bookLine,
                sampleSource: player.bookTitle,
                readyVoiceID: pickedReadyVoiceID ?? player.readyOfflineVoice?.id,
                keepCurrentLabel: keepLabel,
                onPreview: { v in player.preview(v, text: previewText) },
                onSelect: { v in
                    let prevID = player.currentVoice(for: lang)?.id
                    player.choose(v, for: lang)
                    readyVoicePickerShown = false
                    if prevID != v.id {
                        model.show(Library.Toast(
                            icon: "checkmark.circle.fill",
                            title: String(localized: "已切换为「\(Voices.title(v))」"),
                            detail: String(localized: "从当前句继续")
                        ))
                    }
                },
                onClose: {
                    readyVoicePickerShown = false
                    player.dismissReadyOfflineVoice()
                }
            )
            .presentationBackground(YYColor.bg)
        }
    }

    private var capsule: some View {
        let reading = model.player?.spot != nil
        let accent = paper.isEink ? paper.ink : tint.accent
        let width: CGFloat = switch model.capsuleMode {
        case .idle: 364
        case .rewound: 396
        }
        let shape = Capsule()
        let morphAnim = CapsuleMorph.animation(expanding: model.capsuleMode != .idle)
        let morphTransition = CapsuleMorphTransition(reduced: YYMotion.reduce)

        return ZStack(alignment: .bottom) {
            switch model.capsuleMode {
            case .idle:
                idleCapsuleContent(reading: reading)
                    .frame(width: 364, height: 48)
                    .transition(morphTransition)

            case .rewound:
                CapsuleFeedbackStrip(
                    mode: model.capsuleMode,
                    paper: paper,
                    compact: false
                )
                .frame(width: 396, height: 48)
                .transition(morphTransition)
            }
        }
        .frame(width: width, height: 48)
        .clipShape(shape)
        .yyGlass(shape, fill: paper.glass, shadow: paper.isDark ? 0.42 : 0.09, liquid: !paper.isEink)
        .overlay(alignment: .bottom) {
            if model.capsuleMode == .idle {
                // How far into this chapter, inset safely inside the flat bottom rim.
                GeometryReader { g in
                    Capsule().fill(paper.isEink ? paper.line : paper.ink.opacity(paper.isDark ? 0.12 : 0.08))
                    Capsule()
                        .fill(paper.isEink ? paper.ink : accent.opacity(0.76))
                        .frame(width: g.size.width * min(1, max(0, model.chapterProgress)))
                        .animation(YYMotion.standard, value: model.chapterProgress)
                }
                .frame(height: 2)
                .padding(.horizontal, 28)
                .padding(.bottom, 2)
                .transition(.opacity)
            }
        }
        .overlay(shape.strokeBorder(paper.line, lineWidth: paper.isEink ? 1 : 0.5))
        .animation(morphAnim, value: model.capsuleMode)
        .contextMenu {
            if reading {
                Button(String(localized: "停止朗读"), systemImage: "stop.fill") {
                    model.stopListening()
                }
            }
            Button(
                capsulePinned ? String(localized: "移开自动隐藏") : String(localized: "锁定常驻"),
                systemImage: capsulePinned ? "pin.slash" : "pin"
            ) {
                capsulePinned.toggle()
            }
        }
    }

    private func idleCapsuleContent(reading: Bool) -> some View {
        let accent = paper.isEink ? paper.ink : tint.accent
        let hoverCircleFill = paper.ink.opacity(paper.isDark ? 0.12 : 0.07)
        let tocFill: Color = if tocPopoverShown {
            paper.isEink ? paper.ink.opacity(0.12) : tint.accentSoft
        } else if hoverToc {
            hoverCircleFill
        } else {
            .clear
        }
        return HStack(spacing: 4) {
            Button {
                listenShown = false
                tocPopoverShown.toggle()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.yy(size: 12.5, weight: .medium))
                    .foregroundStyle(tocPopoverShown ? accent : (hoverToc ? paper.ink : paper.ink2.opacity(0.9)))
                    .frame(width: 28, height: 28)
                    .background(tocFill, in: .circle)
                    .contentShape(.circle)
            }
            .onHover { hoverToc = $0 }
            .animation(YYMotion.quick, value: hoverToc)
            .animation(YYMotion.quick, value: tocPopoverShown)
            .help("快捷目录")
            .accessibilityLabel(Text("目录"))
            .popover(isPresented: $tocPopoverShown, arrowEdge: .top) {
                capsuleQuickTocPopover
                    .presentationBackground(YYColor.card)
            }

            Button {
                tocPopoverShown = false
                if let alert = model.capsuleAlert { alert.action() } else { listenShown.toggle() }
            } label: {
                let hasAlert = model.capsuleAlert != nil
                let fill: Color = if hasAlert {
                    paper.isEink ? .clear : tint.accentSoft
                } else if listenShown {
                    paper.ink.opacity(paper.isDark ? 0.12 : 0.075)
                } else if hoverListen {
                    paper.ink.opacity(paper.isDark ? 0.09 : 0.05)
                } else {
                    .clear
                }
                let activeBubble = (!hasAlert && (model.isPlaying || reading)) ? model.activeSpeakingBubble : nil
                HStack(spacing: 6) {
                    if let spk = activeBubble, let who = spk.who {
                        CastAvatarCircle(
                            avatar: spk.avatar ?? String(who.prefix(1)),
                            hex: spk.color ?? "#797B82",
                            size: 22,
                            active: false
                        )
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            if hasAlert {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.yy(size: 10.5, weight: .semibold))
                                    .foregroundStyle(accent)
                            } else if activeBubble != nil {
                                EmptyView()
                            } else if model.isPlaying || reading {
                                SpeakingBars(paused: !model.isPlaying)
                                    .frame(width: 11, height: 10)
                            }
                            Text(model.capsuleAlert?.title ?? activeBubble?.who ?? (reading && model.sentenceCount > 0 ? String(localized: "第 \(min(model.sentence + 1, model.sentenceCount)) / \(model.sentenceCount) 句") : (model.chapterTitle ?? model.detail?.summary.title ?? "")))
                                .font(.yy(size: 12.5, weight: .semibold))
                                .foregroundStyle(paper.ink)
                                // The sentence number rolls on as the voice reads.
                                .contentTransition(.numericText(value: Double(model.sentence)))
                                .animation(YYMotion.standard, value: model.sentence)
                        }
                        if let alert = model.capsuleAlert {
                            Text(alert.note)
                                .font(.yy(size: 10.5, weight: .semibold))
                                .foregroundStyle(tint.accent)
                        } else if let spk = activeBubble, !spk.direction.isEmpty {
                            Text(spk.direction)
                                .font(.yy(size: 10.5))
                                .foregroundStyle(paper.ink2.opacity(0.88))
                        } else {
                            Text(model.capsuleNote)
                                .font(.yy(size: 10.5))
                                .foregroundStyle(paper.ink2.opacity(0.88))
                        }
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: hasAlert ? "chevron.right" : "chevron.up")
                        .font(.yy(size: 8.5, weight: .semibold))
                        .foregroundStyle(hasAlert ? accent : paper.ink2.opacity(hoverListen || listenShown ? 0.85 : 0.45))
                        .rotationEffect(.degrees(!hasAlert && listenShown ? 180 : 0))
                        .animation(YYMotion.quick, value: listenShown)
                }
                .padding(.horizontal, 8)
                .frame(height: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .onHover { hoverListen = $0 }
            .animation(YYMotion.quick, value: hoverListen)
            .animation(YYMotion.quick, value: listenShown)
            .help(model.capsuleAlert?.note ?? String(localized: "听书：声音、速度、睡眠定时"))
            .popover(isPresented: $listenShown, arrowEdge: .top) {
                ListenCard(
                    model: model,
                    openVoicePicker: {
                        listenShown = false
                        listenSheet = .voicePicker
                    },
                    openShadowing: {
                        listenShown = false
                        model.openBookShadowingStream()
                    },
                    openCast: {
                        listenShown = false
                        listenSheet = .cast
                    },
                    openTheatre: {
                        listenShown = false
                        listenSheet = .theatre
                    },
                    openChapterExport: {
                        listenShown = false
                        listenSheet = .chapterExport
                    }
                )
                .presentationBackground(YYColor.card)
            }

            Rectangle()
                .fill(paper.line)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 3)
                .accessibilityHidden(true)

            HStack(spacing: 2) {
                Button { step(forward: false) } label: {
                    Image(systemName: "chevron.left")
                        .font(.yy(size: 12, weight: .semibold))
                        .foregroundStyle(hoverPrev ? paper.ink : paper.ink.opacity(0.76))
                        .frame(width: 28, height: 28)
                        .background(hoverPrev ? hoverCircleFill : .clear, in: .circle)
                        .contentShape(.circle)
                }
                .onHover { hoverPrev = $0 }
                .animation(YYMotion.quick, value: hoverPrev)
                .help(reading ? String(localized: "上一句 ⌘[") : String(localized: "上一页 ←"))
                .accessibilityLabel(reading ? Text("上一句") : Text("上一页"))

                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        // ▶ and ❚❚ turn into each other.
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: model.isPlaying)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(paper.onMain)
                        .offset(x: model.isPlaying ? 0 : 0.75)
                        .frame(width: 32, height: 32)
                        // The theme colour on every paper but e-ink, as the other play buttons.
                        .background(tint.play(on: paper), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(YYPressStyle(scale: 0.94))
                .help(model.isPlaying ? String(localized: "暂停 空格") : String(localized: "朗读 空格"))
                .accessibilityLabel(model.isPlaying ? Text("暂停") : Text("朗读"))

                Button { step(forward: true) } label: {
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 12, weight: .semibold))
                        .foregroundStyle(hoverNext ? paper.ink : paper.ink.opacity(0.76))
                        .frame(width: 28, height: 28)
                        .background(hoverNext ? hoverCircleFill : .clear, in: .circle)
                        .contentShape(.circle)
                }
                .onHover { hoverNext = $0 }
                .animation(YYMotion.quick, value: hoverNext)
                .help(reading ? String(localized: "下一句 ⌘]") : String(localized: "下一页 →"))
                .accessibilityLabel(reading ? Text("下一句") : Text("下一页"))
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(paper.ink)
        .padding(.horizontal, 10)
        .padding(.bottom, 1)
    }

    private func cancelCapsuleHoverTasks() {
        enterPeekTask?.cancel()
        enterPeekTask = nil
        unpeekTask?.cancel()
        unpeekTask = nil
        briefPeekTask?.cancel()
        briefPeekTask = nil
    }

    private func triggerBriefCapsulePeek(seconds: Double) {
        guard !capsulePinned else { return }
        enterPeekTask?.cancel()
        enterPeekTask = nil
        unpeekTask?.cancel()
        unpeekTask = nil
        peek = true
        briefPeekTask?.cancel()
        briefPeekTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            briefPeekTask = nil
            syncCapsuleHoverState()
        }
    }

    private func syncCapsuleHoverState() {
        guard !capsulePinned else {
            cancelCapsuleHoverTasks()
            return
        }
        let hovering = bottomEdgeHovered || capsuleHovered
        let popoverOpen = listenShown || tocPopoverShown
        if hovering || popoverOpen {
            unpeekTask?.cancel()
            unpeekTask = nil
            if peek || capsuleHovered || popoverOpen {
                enterPeekTask?.cancel()
                enterPeekTask = nil
                if !peek { peek = true }
            } else if enterPeekTask == nil {
                enterPeekTask = Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    enterPeekTask = nil
                    if bottomEdgeHovered || capsuleHovered { peek = true }
                }
            }
            return
        }
        enterPeekTask?.cancel()
        enterPeekTask = nil
        if briefPeekTask != nil { return }
        guard peek, unpeekTask == nil else { return }
        unpeekTask = Task {
            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            unpeekTask = nil
            if !(bottomEdgeHovered || capsuleHovered || listenShown || tocPopoverShown || briefPeekTask != nil) {
                peek = false
            }
        }
    }

    /// Rich `BookRecord`-style chapter jumper anchored right above the bottom capsule's `☰` button,
    /// with live search, range pills for long books, progress indicator, and 1-click right docking.
    private var capsuleQuickTocPopover: some View {
        let chapters = model.tocChapters
        let currentID = model.currentChapter(in: chapters)
        let currentIdx = chapters.firstIndex(where: { $0.id == currentID })
        let chapterFrac = model.pageCount > 0
            ? min(1.0, max(0.06, Double(model.page + 1) / Double(model.pageCount)))
            : max(0.06, model.bookFraction)
        let rows: [QuickTocRow] = chapters.enumerated().map { idx, c in
            let isCur = c.id == currentID
            let isPast = currentIdx.map { idx < $0 } ?? false
            let parsed = ChapterTitle(c.title)
            let badge = parsed.number ?? String(localized: "第 \(idx + 1) 章")
            let title = parsed.name.isEmpty ? c.title : parsed.name
            let prog: Double = isCur ? chapterFrac : (isPast ? 1.0 : 0.0)
            let tag: String? = isCur ? String(localized: "正在读") : (isPast ? String(localized: "已读") : nil)
            return QuickTocRow(
                id: c.id,
                number: idx + 1,
                badge: badge,
                title: title,
                subtitle: nil,
                statusTag: tag,
                progress: isCur ? prog : 0,
                depth: c.depth,
                isCurrent: isCur,
                isPast: isPast
            )
        }
        let readCount = (currentIdx ?? -1) + 1
        let isPod = model.detail?.summary.format == .podcast
        return ReaderQuickTocPopover(
            title: model.detail?.summary.title ?? "",
            unitLabel: isPod ? String(localized: "节") : String(localized: "章"),
            progressSummary: String(localized: "读过 \(max(0, readCount)) / \(chapters.count) \(isPod ? String(localized: "节") : String(localized: "章"))"),
            locateLabel: String(localized: "读到的地方"),
            rows: rows,
            tint: tint,
            onPinRight: {
                tocPopoverShown = false
                panel = .toc
            }
        ) { row in
            if let hit = chapters.first(where: { $0.id == row.id }) {
                model.go(to: hit.item)
            }
            tocPopoverShown = false
        }
    }

    private func step(forward: Bool) {
        if let player = model.player, player.spot != nil {
            model.stepSentence(forward: forward)
        } else {
            model.turn(forward: forward)
        }
    }

    // MARK: Cards over the text

    private var cardInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: 0, bottom: barAway ? 0 : 68, trailing: 0)
    }

    @ViewBuilder private var cards: some View {
        if let selection = model.selection {
            GeometryReader { g in
                SelectionCard(
                    model: model,
                    current: nil,
                    thought: { startThought() },
                    shadow: ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(selection.text, section: selection.section) }
                        : nil,
                    translate: { translate(selection.text) },
                    lookUp: WordLookup.query(fromSelection: selection.text) != nil
                        ? { model.lookUp(selection: selection) }
                        : nil,
                    ask: { ask(selection.text) },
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
                    thought: { openThought(open.mark); model.dismissCards() },
                    shadow: ShadowingFeature.enabled && !open.mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(open.mark.text, section: open.mark.section) }
                        : nil,
                    translate: { translate(open.mark.text) },
                    lookupWord: open.word.map { w in (text: w.text, run: { model.look(up: w) }) },
                    lookUp: open.word == nil && WordLookup.query(fromSelection: open.mark.text) != nil
                        ? { model.lookUp(mark: open.mark, anchorRect: anchor) }
                        : nil,
                    ask: { ask(open.mark.text) },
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
                    Color.clear.contentShape(.rect).onTapGesture { model.speakerPick = nil }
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
                            listenSheet = .cast
                        },
                        onClose: { model.speakerPick = nil },
                        others: { model.speakerOthers = pick; model.speakerPick = nil }
                    )
                    .modifier(AtPoint(point: pick.at, size: g.size))
                }
            }
            .transition(.opacity)
        } else if let lookup = model.lookup {
            GeometryReader { g in
                WordCard(model: model, lookup: lookup, readerHeight: g.size.height - cardInsets.top - cardInsets.bottom)
                    .task(id: lookup.id) { await model.loadWordCount(for: lookup) }
                    .fixedSize()
                    .modifier(Beneath(rect: lookup.rect, in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        } else if let item = model.sentenceTranslation {
            GeometryReader { g in
                SentenceCard(model: model, item: item)
                    .fixedSize()
                    .modifier(Beneath(rect: CGRect(x: item.at.x, y: item.at.y - 12, width: 2, height: 24), in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        }
    }

    /// Independent overlay for `MultiTranslateView` so pinning it never gets unmounted by
    /// selection/mark cards and never blocks word lookup or double-click sentence translation.
    @ViewBuilder private var multiTranslateOverlay: some View {
        if let req = multiTranslate {
            ZStack(alignment: .topTrailing) {
                if !translatePinned {
                    Color.clear.contentShape(.rect).onTapGesture { multiTranslate = nil }
                }
                MultiTranslateView(
                    core: model.core,
                    initialText: req.text,
                    bookLanguage: req.bookLanguage,
                    isPhone: false,
                    onSpeak: { model.say($0) },
                    onSaveThought: { translated in
                        TranslatePrefs.copyToClipboard(translated)
                        model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: String(localized: "可直接粘贴至想法")))
                    },
                    onSaveVocab: { word, meaning in
                        let sec = model.section ?? 0
                        _ = try? model.core.addWord(word: word, phonetic: nil, meaning: meaning, book: model.bookID, section: sec, sentence: 0, context: req.text)
                        NotificationCenter.default.post(name: .vocabChanged, object: nil)
                    },
                    onOpenSettings: {
                        multiTranslate = nil
                        ToolsFocus.shared.openTools(module: .translate) { openSettings() }
                    },
                    onClose: { multiTranslate = nil },
                    pinned: $translatePinned
                )
                .id(req.id)
                .frame(width: 392)
                .clipShape(.rect(cornerRadius: 14))
                .yyFloatCard(.rect(cornerRadius: 14), shadow: ForeignCardShadow.layers)
                .transition(YYMotion.popoverTransition(anchor: .topTrailing))
                .padding(.top, 56)
                .padding(.trailing, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    /// Which card is over the text, for its going.
    private var cardKind: Int {
        if model.selection != nil { return 1 }
        if model.openMark != nil { return 2 }
        if model.speakerPick != nil { return 3 }
        if model.lookup != nil { return 4 }
        if model.sentenceTranslation != nil { return 5 }
        return 0
    }

    private func startThought() {
        guard let mark = model.mark() else { return }
        openThought(mark)
    }

    /// 想法's compact pill badge: page number (e.g. "第 7 页"), falling back to chapter title.
    private func thoughtLine(_ mark: Mark) -> String {
        if let page = model.estimatedPage(section: mark.section, sentence: Int(mark.start.sentence)) {
            return String(localized: "第 \(page) 页")
        }
        if let chapter = model.detail?.chapterTitle(for: mark.section), !chapter.isEmpty {
            return chapter
        }
        return model.detail?.summary.title ?? ""
    }

    private func translate(_ text: String) {
        model.dismissCards()
        multiTranslate = MultiTranslateRequest(
            text: text,
            bookLanguage: model.detail?.summary.language
        )
    }

    private func openWebSearch(_ engine: WebSearchEngine, query: String) {
        let clipMark = model.openMark?.mark
        model.dismissCards()
        performWebSearch(engine: engine, query: query) { req in
            webSearchClipMark = clipMark
            webSearchSheet = req
        }
    }

    private func ask(_ text: String) {
        model.captureCompanionAnchor()
        model.dismissCards()
        panel = .companion
        if let auto = CompanionPrompts.resolvedSelectionPrompt() {
            let anchor = model.companionAnchor
            model.clearCompanionQuote()
            model.companion.ask(
                auto.question,
                quote: text,
                anchor: anchor,
                action: auto.commandAction,
                displayQuestion: auto.displayTitle
            )
        } else {
            model.companionQuote = text
        }
    }

    /// Right-clicking the page: the selection card's choices in the same order, or what can
    /// be done with the page.
    private func menuItems() -> [NSMenuItem] {
        if let selection = model.selection {
            var items: [NSMenuItem] = MarkStyle.colours.enumerated().map { i, style in
                ActionMenuItem(String(localized: "划\(style.name)"), symbol: style == .wave ? "scribble" : "highlighter", key: "\(i + 1)") { model.mark(style) }
            }
            items.append(ActionMenuItem(String(localized: "划下划线"), symbol: "underline") { model.mark(.underline) })
            items.append(.separator())
            items.append(ActionMenuItem(String(localized: "想法…"), symbol: "square.and.pencil") { startThought() })
            items.append(ActionMenuItem(String(localized: "从此处朗读"), symbol: "speaker.wave.2") { model.readFromSelection() })
            if ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(ActionMenuItem(String(localized: "跟读"), symbol: "waveform.and.mic") {
                    model.openSelectionShadowing(selection.text, section: selection.section)
                })
            }
            if model.canPin {
                items.append(ActionMenuItem(String(localized: "从这里对准"), symbol: "scope") { model.pinHere(section: selection.section, sentence: selection.start.s) })
            }
            items.append(ActionMenuItem(String(localized: "问书伴"), symbol: "sparkle") { ask(selection.text) })
            if WordLookup.query(fromSelection: selection.text) != nil {
                items.append(ActionMenuItem(String(localized: "查词典"), symbol: "character.book.closed") { model.lookUp(selection: selection) })
            }
            items.append(ActionMenuItem(String(localized: "翻译"), symbol: "translate") { translate(selection.text) })
            items.append(ActionMenuItem(String(localized: "复制"), symbol: "doc.on.doc", key: "c", modifiers: .command) { model.copySelection() })
            // Not on the card (it has five); here instead.
            items.append(ActionMenuItem(String(localized: "分享…"), symbol: "square.and.arrow.up") { share(selection.text, note: nil, section: selection.section) })
            return items
        }
        if let targetMark = model.openMark?.mark ?? model.contextMark {
            var items: [NSMenuItem] = []
            let hitWord = model.contextWord ?? model.openMark?.word
            if let w = hitWord {
                items.append(ActionMenuItem(String(localized: "查词典 “\(w.text)”"), symbol: "character.book.closed") { model.look(up: w) })
                items.append(.separator())
            } else if WordLookup.query(fromSelection: targetMark.text) != nil {
                let anchor = model.openMark?.rect ?? CGRect(x: model.contextPoint.x - 1, y: model.contextPoint.y - 12, width: 2, height: 24)
                items.append(ActionMenuItem(String(localized: "查词典"), symbol: "character.book.closed") { model.lookUp(mark: targetMark, anchorRect: anchor) })
                items.append(.separator())
            }
            items.append(
                ActionMenuItem(targetMark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…"), symbol: "pencil") { openThought(targetMark); model.dismissCards() }
            )
            if ShadowingFeature.enabled {
                items.append(ActionMenuItem(String(localized: "跟读"), symbol: "waveform.and.mic") {
                    model.openSelectionShadowing(targetMark.text, section: targetMark.section)
                })
            }
            items.append(contentsOf: [
                ActionMenuItem(String(localized: "复制"), symbol: "doc.on.doc") { model.dismissCards(); model.copyText(targetMark.text) },
                ActionMenuItem(String(localized: "分享书摘…"), symbol: "square.and.arrow.up") { share(targetMark.text, note: targetMark.note, section: targetMark.section) },
                .separator(),
                ActionMenuItem(String(localized: "删除划线"), symbol: "trash") { model.deleteMark(targetMark) },
            ])
            return items
        }
        let marked = model.bookmarkHere != nil
        var lookupMenu: [NSMenuItem] = []
        if let w = model.contextWord {
            lookupMenu = [
                ActionMenuItem(String(localized: "查词典 “\(w.text)”"), symbol: "character.book.closed") { model.look(up: w) },
                .separator(),
            ]
        }
        // 正文模式: right-clicked inside a quote — who says it, at the top.
        var who: [NSMenuItem] = []
        if let c = model.contextLine {
            who = [ActionMenuItem(String(localized: "说话人：\(c.line.who ?? String(localized: "未识别"))…"), symbol: "person.crop.circle") { model.pickSpeakerFromMenu() }, .separator()]
        }
        // Right-clicking a sentence: read right from this sentence (and optionally pause if already playing).
        var readItems: [NSMenuItem] = []
        if let c = model.contextSentence {
            readItems.append(ActionMenuItem(String(localized: "从此处朗读"), symbol: "headphones") { model.read(from: c.section, sentence: c.sentence) })
            if model.isPlaying {
                readItems.append(ActionMenuItem(String(localized: "暂停朗读"), symbol: "pause") { model.togglePlay() })
            }
            if model.canPin {
                readItems.append(ActionMenuItem(String(localized: "从这里对准"), symbol: "scope") { model.pinHere(section: c.section, sentence: c.sentence) })
            }
        } else {
            readItems.append(ActionMenuItem(model.isPlaying ? String(localized: "暂停朗读") : String(localized: "从这页读"), symbol: model.isPlaying ? "pause" : "headphones") { model.togglePlay() })
        }
        var extra: [NSMenuItem] = []
        if model.detail?.summary.format != .pdf {
            extra.append(ActionMenuItem(model.translateShown ? String(localized: "收起译文") : String(localized: "译文对照"), symbol: "translate") {
                model.setTranslateShown(!model.translateShown)
            })
        }
        if model.chapterSummaries.isSupported, let sec = model.section {
            let hasSummary = model.chapterSummaries.record(for: sec) != nil
            extra.append(ActionMenuItem(hasSummary ? String(localized: "重写本章摘要") : String(localized: "生成本章摘要"), symbol: "text.alignleft") {
                model.chapterSummaries.generate(section: sec)
            })
        }
        return lookupMenu + who + readItems + [
            ActionMenuItem(marked ? String(localized: "取消书签") : String(localized: "加书签"), symbol: marked ? "bookmark.slash" : "bookmark", key: "d", modifiers: .command) { model.toggleBookmark() },
            .separator(),
        ] + extra + [
            ActionMenuItem(String(localized: "书内搜索"), symbol: "magnifyingglass", key: "f", modifiers: .command) { startSearch() },
            ActionMenuItem(String(localized: "目录"), symbol: "list.bullet") { panel = .toc },
            ActionMenuItem(String(localized: "笔记"), symbol: "note.text") { panel = .notes },
        ]
    }

    // MARK: Side panel

    private func openThought(_ mark: Mark) {
        thought = mark
    }

    @ViewBuilder private func side(_ which: ReaderPanel) -> some View {
        Group {
            switch which {
            case .toc:
                TocPanel(model: model)
            case .notes:
                NotesPanel(model: model, edit: { openThought($0) }, share: { share($0.text, note: $0.note, section: $0.section) })
            case .search: SearchPanel(model: model)
            case .companion: CompanionPanel(model: model)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .yyFloatCard(.rect(cornerRadius: YYRadius.card), shadow: paper.isDark ? YYShadow.floatDark : YYShadow.floatLight)
    }

    // MARK: Keys

    /// Keys the page hands over before turning pages.
    static func handleKey(_ event: NSEvent, model: ReaderModel) -> Bool {
        key(event, model: model)
    }

    private static func key(_ event: NSEvent, model: ReaderModel) -> Bool {
        if model.openImage != nil {
            if event.keyCode == 53 { // esc
                model.openImage = nil
                return true
            }
            // Swallow page-turn navigation keys while inspecting a zoomed illustration.
            if [49, 116, 121, 123, 124, 125, 126].contains(event.keyCode) {
                return true
            }
            return false
        }
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if event.keyCode == 53, model.capsuleMode != .idle {
            model.dismissCapsuleMode()
            return true
        }
        if event.keyCode == 53, model.selection != nil || model.openMark != nil {  // esc
            model.dismissCards()
            return true
        }
        if event.keyCode == 53, model.lookup != nil || model.sentenceTranslation != nil {
            model.closeLookup()
            model.sentenceTranslation = nil
            return true
        }
        if event.keyCode == 53, model.autoPage.mode != .off {
            model.autoPage.stop()
            return true
        }
        if model.autoPage.mode == .running, let ch = event.charactersIgnoringModifiers {
            if ch == "=" || ch == "+" {
                model.autoPage.nudgeSpeed(delta: 1, fallbackScroll: model.settings.mode == .scrolled)
                return true
            }
            if ch == "-" {
                model.autoPage.nudgeSpeed(delta: -1, fallbackScroll: model.settings.mode == .scrolled)
                return true
            }
        }
        if event.keyCode == 53, model.immersive {
            model.immersive = false
            return true
        }
        if (event.keyCode == 51 || event.keyCode == 117), let target = model.openMark?.mark ?? model.overlappingSelectionMark {
            model.deleteMark(target)
            return true
        }
        if let c = event.charactersIgnoringModifiers, let n = Int(c), (1 ... 4).contains(n) {
            let style = MarkStyle.colours[n - 1]
            if model.selection != nil {
                model.mark(style)
                return true
            }
            if let open = model.openMark {
                if open.mark.style == style {
                    model.deleteMark(open.mark)
                } else {
                    model.setStyle(style, of: open.mark)
                }
                return true
            }
        }
        if model.stepMode, let spot = model.player?.spot {
            if event.charactersIgnoringModifiers?.lowercased() == "h" {
                model.markHeard(spot)
                return true
            }
            switch event.keyCode {
            case 125:  // ↓ next sentence (jump and play immediately)
                model.stepSentence(forward: true)
                return true
            case 126:  // ↑ previous sentence (jump and play immediately)
                model.stepSentence(forward: false)
                return true
            case 123:  // ← replay current sentence from start
                model.replayCurrentSentence()
                return true
            case 124:  // → end current sentence playback (pause at end, keep highlight)
                model.finishCurrentSentence()
                return true
            default:
                break
            }
        }
        if ShortcutStore.shared.matches(event, actionID: "toggle_play") {
            model.togglePlay()
            return true
        }
        if ShortcutStore.shared.matches(event, actionID: "toggle_immersive") {
            model.immersive.toggle()
            return true
        }
        if ShortcutStore.shared.matches(event, actionID: "search_next"), !model.hits.isEmpty {
            model.nextHit(forward: true)
            return true
        }
        if ShortcutStore.shared.matches(event, actionID: "search_prev"), !model.hits.isEmpty {
            model.nextHit(forward: false)
            return true
        }
        return false
    }

}

/// 想法: serene spacious paper writing studio; ⌘↩ completes, Esc closes.
struct ThoughtSheet: View {
    let mark: Mark
    var subtitle: String = ""
    var onCopy: ((String) -> Void)? = nil
    var onStyleChange: ((MarkStyle) -> Void)? = nil
    let save: (String?) -> Void
    let cancel: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var text = ""
    @State private var quoteCollapsed = false
    @State private var activeStyle: MarkStyle = .yellow
    @State private var showUnsavedGuard = false
    @State private var copiedNote = false
    @State private var copiedQuote = false
    @State private var hoverCopy = false
    @State private var paper: CGFloat = 0
    @FocusState private var focused: Bool
    private let tint = YYTint.standard

    private var isDirty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            != (mark.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sheetWidth: CGFloat { YYUI.s(680) }
    private var editorHeight: CGFloat { YYUI.s(336) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.leading, YYUI.s(28))
                .padding(.trailing, YYUI.s(22))
                .padding(.top, YYUI.s(15))
                .padding(.bottom, YYUI.s(10))
                .yySheetBlock()

            // Upper Quote Zone
            VStack(alignment: .leading, spacing: YYUI.s(8)) {
                MarkText(mark: mark, styleOverride: activeStyle)
                    .font(YYUI.serif(13.5))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(quoteCollapsed ? 1 : 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: YYUI.s(12)) {
                    Button(copiedQuote ? String(localized: "✓ 已复制原文") : String(localized: "复制原文")) {
                        copy(mark.text)
                        flashCopyQuote()
                    }
                    .font(YYUI.font(11.5))
                    .foregroundStyle(copiedQuote ? YYColor.ok : YYColor.t3)
                    .buttonStyle(.plain)
                    if mark.text.count > 48 {
                        Button(quoteCollapsed ? String(localized: "展开原文") : String(localized: "收起原文")) {
                            withAnimation(YYMotion.quick) { quoteCollapsed.toggle() }
                        }
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.t3)
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, YYUI.s(40))
            .padding(.top, YYUI.s(4))
            .padding(.bottom, YYUI.s(15))
            .yySheetBlock()

            // Dashed Paper Fold Seam
            DashedSeam()
                .padding(.horizontal, YYUI.s(40))
                .yySheetBlock()

            // Lower Borderless Paper Writing Zone (NO inner box frame!)
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text("在纸面上自由写下你的想法，支持分段与修改…")
                        .font(YYUI.font(15.5))
                        .foregroundStyle(YYColor.t3.opacity(0.85))
                        .padding(.top, 3)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                }
                #if os(macOS)
                ThoughtEditor(text: $text, fontSize: 15.5, onSave: { save(text) }, onCancel: requestCancel)
                #else
                TextEditor(text: $text)
                    .font(YYUI.font(15.5))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.hidden)
                    .focused($focused)
                #endif
            }
            .frame(height: editorHeight)
            .padding(.horizontal, YYUI.s(40))
            .padding(.top, YYUI.s(16))
            .padding(.bottom, YYUI.s(14))
            .background(Color.clear)
            .yySheetBlock()

            bottomBar
        }
        .frame(width: sheetWidth)
        .fixedSize(horizontal: true, vertical: true)
        .background(YYColor.bg)
        .onPreferenceChange(YYSheetMeasure.self) { paper = $0 }
        .paperWindow()
        #if os(macOS)
        .background(MacPaperSize(width: sheetWidth, height: paper))
        #endif
        .onAppear {
            text = mark.note ?? ""
            activeStyle = mark.style
            focused = true
        }
        .onChange(of: text) {
            if showUnsavedGuard {
                withAnimation(YYMotion.quick) { showUnsavedGuard = false }
            }
        }
        .onExitCommand(perform: requestCancel)
    }

    private var bottomBar: some View {
        let trimmedCount = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        let barContent = Group {
            if showUnsavedGuard {
                HStack(spacing: YYUI.s(8)) {
                    HStack(spacing: YYUI.s(7)) {
                        Circle()
                            .fill(tint.accent)
                            .frame(width: 6, height: 6)
                        Text("想法有未保存的改动")
                            .font(YYUI.font(12, .medium))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(1)
                    }
                    Spacer(minLength: YYUI.s(8))
                    HStack(spacing: YYUI.s(6)) {
                        Button("继续写") {
                            withAnimation(YYMotion.quick) { showUnsavedGuard = false }
                        }
                        .buttonStyle(YYButtonStyle(kind: .plain))

                        Button("不保存", action: cancel)
                            .buttonStyle(YYButtonStyle(kind: .danger))

                        Button("保存") { save(text) }
                            .buttonStyle(YYButtonStyle(kind: .main, hint: "⌘↩"))
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .transition(.opacity)
            } else {
                HStack(spacing: YYUI.s(8)) {
                    if onStyleChange != nil {
                        styleStrip
                        Rectangle()
                            .fill(YYColor.t3.opacity(0.24))
                            .frame(width: 0.5, height: 14)
                            .padding(.horizontal, 2)
                    }
                    if trimmedCount > 0 {
                        Button {
                            copy(text.trimmingCharacters(in: .whitespacesAndNewlines))
                            flashCopyNote()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedNote ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(copiedNote ? String(localized: "已复制") : String(localized: "复制"))
                                    .font(YYUI.font(11.5, copiedNote ? .medium : .regular))
                            }
                            .foregroundStyle(copiedNote ? YYColor.ok : (hoverCopy ? YYColor.t1 : YYColor.t2))
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(
                                copiedNote ? YYColor.ok.opacity(0.10) : (hoverCopy ? YYColor.inset : .clear),
                                in: .rect(cornerRadius: 7)
                            )
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .onHover { hoverCopy = $0 }
                    }
                    Text(String(localized: "\(trimmedCount) 字"))
                        .font(YYUI.font(11.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                        .padding(.leading, trimmedCount > 0 ? 0 : 2)
                    OfflineVoiceMicButton(compact: true) { spoken in
                        if text.isEmpty {
                            text = spoken
                        } else {
                            text += (text.hasSuffix("\n") || text.hasSuffix(" ") ? "" : " ") + spoken
                        }
                    }
                    Spacer(minLength: YYUI.s(8))
                    HStack(spacing: YYUI.s(6)) {
                        Button("取消", action: requestCancel)
                            .buttonStyle(YYButtonStyle(kind: .ghost))

                        Button("保存") { save(text) }
                            .buttonStyle(YYButtonStyle(kind: .main, hint: "⌘↩"))
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("⌘↩")
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(minHeight: YYUI.s(28))
        .animation(YYMotion.quick, value: showUnsavedGuard)

        return barContent
            .padding(.horizontal, YYUI.s(14))
            .padding(.vertical, YYUI.s(9))
            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.05), radius: 8, y: 2)
            .padding(.horizontal, YYUI.s(24))
            .padding(.top, YYUI.s(8))
            .padding(.bottom, YYUI.s(18))
            .yySheetBlock()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: YYUI.s(8)) {
            HStack(spacing: YYUI.s(8)) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(styleDot(activeStyle))
                        .frame(width: 7, height: 7)
                    Text(subtitle.isEmpty ? String(localized: "想法") : subtitle)
                        .font(YYUI.font(11, .medium))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(YYColor.inset, in: .capsule)

                Text(mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法"))
                    .font(YYUI.font(13.5, .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)

                if isDirty {
                    Text("· 未保存")
                        .font(YYUI.font(11.5))
                        .foregroundStyle(YYColor.warn)
                }
            }
            Spacer(minLength: YYUI.s(6))
            YYSheetCloseButton(action: requestCancel, escape: false)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var styleStrip: some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                ForEach(MarkStyle.fillStyles, id: \.self) { style in
                    let selected = activeStyle == style
                    Button {
                        activeStyle = style
                        onStyleChange?(style)
                    } label: {
                        Circle()
                            .fill(style.swatchFill)
                            .frame(width: 15, height: 15)
                            .padding(2)
                            .overlay(Circle().strokeBorder(selected ? tint.accent : .clear, lineWidth: 1.4))
                    }
                    .buttonStyle(.plain)
                    .help(style.name)
                }
            }
            MarkStyleRail(selected: activeStyle, touch: false, compact: true) { style in
                activeStyle = style
                onStyleChange?(style)
            }
        }
    }

    private func styleDot(_ style: MarkStyle) -> Color {
        switch style {
        case .yellow: Color(red: 0.85, green: 0.65, blue: 0.21)
        case .blue: Color(red: 0.31, green: 0.56, blue: 0.76)
        case .pink: Color(red: 0.83, green: 0.42, blue: 0.43)
        case .wave: YYColor.hlR
        case .underline, .dotted: tint.accent
        }
    }

    private func flashCopyNote() {
        withAnimation(YYMotion.quick) { copiedNote = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(YYMotion.quick) { copiedNote = false }
        }
    }

    private func flashCopyQuote() {
        withAnimation(YYMotion.quick) { copiedQuote = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(YYMotion.quick) { copiedQuote = false }
        }
    }

    private func requestCancel() {
        if isDirty && !showUnsavedGuard {
            withAnimation(YYMotion.quick) { showUnsavedGuard = true }
        } else {
            cancel()
        }
    }

    private func copy(_ value: String) {
        if let onCopy {
            onCopy(value)
        } else {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            #else
            UIPasteboard.general.string = value
            #endif
        }
    }
}

#if os(macOS)
/// Calm borderless text view for thoughts with smooth scrolling for long reflections.
private struct ThoughtEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat = 13
    var onSave: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, onSave: onSave, onCancel: onCancel) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textColor = NSColor(YYColor.t1)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.insertionPointColor = NSColor(YYTint.standard.accent)
        applyTypography(to: textView, size: fontSize)
        textView.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.onSave = onSave
        context.coordinator.onCancel = onCancel
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text, scroll.window?.firstResponder !== textView { textView.string = text }
        let targetPt = YYUI.s(fontSize)
        if abs((textView.font?.pointSize ?? 0) - targetPt) > 0.2 {
            applyTypography(to: textView, size: fontSize)
        }
        guard !context.coordinator.didFocus else { return }
        Task {
            guard let window = scroll.window, !context.coordinator.didFocus else { return }
            context.coordinator.didFocus = true
            window.makeFirstResponder(textView)
            let end = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
        }
    }

    private func applyTypography(to textView: NSTextView, size: CGFloat) {
        let font = NSFont.systemFont(ofSize: YYUI.s(size))
        let para = NSMutableParagraphStyle()
        para.lineSpacing = size >= 14.5 ? 7.5 : 5
        textView.font = font
        textView.defaultParagraphStyle = para
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(YYColor.t1),
            .paragraphStyle: para,
        ]
        textView.typingAttributes = attrs
        if let storage = textView.textStorage, storage.length > 0 {
            storage.addAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var onSave: (() -> Void)?
        var onCancel: (() -> Void)?
        var didFocus = false
        init(text: Binding<String>, onSave: (() -> Void)?, onCancel: (() -> Void)?) {
            self.text = text
            self.onSave = onSave
            self.onCancel = onCancel
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)),
               NSApp.currentEvent?.modifierFlags.contains(.command) == true,
               let onSave {
                onSave()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), let onCancel {
                onCancel()
                return true
            }
            return false
        }
    }
}
#endif

// MARK: - Panels

private struct PanelTabs<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    @Namespace private var chip

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let on = selection == value
                let ink: Color = on ? YYColor.t1 : YYColor.t2
                let shade: Double = on ? 0.06 : 0
                Button { selection = value } label: {
                    Text(title)
                        .font(.yy(size: 11.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(ink)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background {
                            // The white chip slides to the tab chosen.
                            if on {
                                RoundedRectangle(cornerRadius: 8).fill(YYColor.card)
                                    .matchedGeometryEffect(id: "chip", in: chip)
                            }
                        }
                        .shadow(color: .black.opacity(shade), radius: 1.5, y: 0.5)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        // Only the tabs move; the list under them changes at once.
        .animation(YYMotion.layout, value: selection)
        .padding(3)
        .background(YYColor.inset, in: .rect(cornerRadius: 10))
    }
}

/// 目录: the book on top, then the chapters (read ones faded with the time spent, this one in
/// the accent with how far, the rest with how long), with bookmarks beside. Notes live in their
/// own dedicated toolbar panel (`NotesPanel`).
struct TocPanel: View {
    let model: ReaderModel
    @State private var tab = Tab.toc
    @State private var scrubbingFraction: Double?
    private let tint = YYTint.standard

    enum Tab: String { case toc, summaries, bookmarks }

    private typealias Chapter = TocChapter

    private var chapters: [Chapter] { model.tocChapters }

    private var currentID: Int? { model.currentChapter(in: chapters) }

    private var tabItems: [(Tab, String)] {
        if model.chapterSummaries.isSupported {
            return [
                (.toc, String(localized: "目录")),
                (.summaries, String(localized: "摘要")),
                (.bookmarks, String(localized: "书签 \(model.bookmarks.count)")),
            ]
        }
        return [
            (.toc, String(localized: "目录")),
            (.bookmarks, String(localized: "书签 \(model.bookmarks.count)")),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            PanelTabs(items: tabItems, selection: $tab)
            switch tab {
            case .toc: list
            case .summaries: ChapterSummaryTocView(model: model, isMobile: false)
            case .bookmarks: BookmarkList(model: model)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        #if DEBUG
        .onAppear {
            if let raw = UserDefaults.standard.string(forKey: "debugTocTab"), let target = Tab(rawValue: raw) {
                tab = target
            }
        }
        #endif
    }

    private var header: some View {
        let book = model.detail?.summary
        let read = model.times.values.reduce(0) { $0 + Int($1.readSeconds) }
        let listen = model.times.values.reduce(0) { $0 + Int($1.listenSeconds) }
        let mainChapters = chapters.filter { !$0.isBoilerplate }
        let countedChapters = mainChapters.isEmpty ? chapters : mainChapters
        let chapterCount = countedChapters.count
        // A book without a table of contents is listed by 节 (第 1 节…), and counted the same way.
        let unit = model.detail?.toc.isEmpty == true ? "节"
            : countedChapters.lazy.compactMap { ChapterTitle($0.title).number?.last }.first.map(String.init).flatMap { ["回", "节", "卷", "篇", "话"].contains($0) ? $0 : nil } ?? "章"
        let countLabel: String? = chapterCount > 1 ? {
            switch unit {
            case "节": String(localized: "共 \(chapterCount) 节")
            case "卷": String(localized: "共 \(chapterCount) 卷")
            case "篇": String(localized: "共 \(chapterCount) 篇")
            case "话": String(localized: "共 \(chapterCount) 话")
            case "回": String(localized: "共 \(chapterCount) 回")
            default: String(localized: "共 \(chapterCount) 章")
            }
        }() : nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                if let book {
                    BookCover(book: book).frame(width: 30)
                        .clipShape(.rect(cornerRadius: 3))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book?.title ?? "")
                        .font(.yy(size: 14, weight: .bold))
                        .foregroundStyle(YYColor.t1)
                    Text([book?.authors.first, countLabel].compactMap { $0 }.joined(separator: " · "))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(YYColor.t3)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 2)
            let displayFraction = scrubbingFraction ?? model.bookFraction
            let displayPct = Int((displayFraction * 100).rounded())
            let displayChapter = scrubbingFraction.flatMap { model.chapter(atFraction: $0)?.title } ?? model.chapterTitle
            let totalPages = model.totalEstimatedPages
            let displayPage = scrubbingFraction.map { ReaderProgressNav.estimatedPage(at: $0, totalPages: totalPages) }
                ?? (model.bookPage ?? ReaderProgressNav.estimatedPage(at: displayFraction, totalPages: totalPages))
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
                }
            )
            .padding(.horizontal, 2).padding(.top, 8)
            HStack(alignment: .firstTextBaseline) {
                Button {
                    model.openProgressJump(editing: true)
                } label: {
                    HStack(spacing: 4) {
                        Text("读到\(displayChapter.map { ChapterTitle($0).number ?? String(localized: "这里") } ?? String(localized: "这里"))")
                            .foregroundStyle(YYColor.t1)
                        Text("·")
                            .foregroundStyle(YYColor.t3)
                        Text("\(displayPct)%")
                            .foregroundStyle(tint.accent)
                            .contentTransition(.numericText(value: Double(displayPct)))
                            .animation(YYMotion.quick, value: displayPct)
                    }
                    .font(.yy(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 5)
                    .padding(.leading, -5)
                    .contentShape(.rect(cornerRadius: 6))
                }
                .buttonStyle(YYPressStyle(scale: 0.96))
                .help(String(localized: "点击输入页码或百分比跳页"))
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    if read + listen > 0 {
                        Text([read > 0 ? String(localized: "读 \(durationText(seconds: read))") : nil, listen > 0 ? String(localized: "听 \(durationText(seconds: listen))") : nil].compactMap { $0 }.joined(separator: " · "))
                        Text("·")
                    }
                    Text(String(localized: "第 \(displayPage) / \(totalPages) 页"))
                        .layoutPriority(1)
                }
                .font(.yy(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(YYColor.t3)
            }
            .lineLimit(1)
            .padding(.horizontal, 2).padding(.top, 3)
        }
    }

    @ViewBuilder private var list: some View {
        if chapters.isEmpty {
            empty(String(localized: "这本书没有目录"), String(localized: "书里没写章节，往后翻就行"))
        } else {
            chapterList
        }
    }

    private var chapterList: some View {
        let list = chapters
        let scrubbedID = scrubbingFraction.flatMap { model.chapter(atFraction: $0)?.id }
        let current = scrubbedID ?? model.currentChapter(in: list)
        let main = list.filter { !$0.isBoilerplate }
        let appendix = list.filter(\.isBoilerplate)
        let numberWidth = ChapterTitle.columnWidth(for: (main.isEmpty ? list : main).map(\.title), minWidth: 54, maxWidth: 86, charWidth: 11.5)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(main.enumerated()), id: \.element.id) { index, c in
                        row(c, currentID: current, numberWidth: numberWidth)
                            .id(c.id)
                        if c.id != current, index < main.count - 1, main[index + 1].id != current {
                            Rectangle().fill(YYColor.line).frame(height: 0.5)
                        }
                    }
                    if !appendix.isEmpty {
                        Text("附录与版权")
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .padding(.horizontal, 8)
                            .padding(.top, main.isEmpty ? 4 : 14)
                            .padding(.bottom, 6)
                        ForEach(Array(appendix.enumerated()), id: \.element.id) { index, c in
                            if index > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 8) }
                            boilerplateRow(c, currentID: current)
                                .id(c.id)
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            .onChange(of: scrubbedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
            // Reaches 6 past the panel's padding (on the scroll view, which clips).
            .padding(.horizontal, -6)
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    private func boilerplateRow(_ c: Chapter, currentID: Int?) -> some View {
        let current = c.id == currentID
        return Button { model.go(to: c.item) } label: {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(current ? YYColor.t1 : YYColor.t3)
                Text(c.title)
                    .font(.yy(size: 11, weight: current ? .semibold : .regular))
                    .foregroundStyle(current ? YYColor.t1 : YYColor.t2)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("版权")
                    .font(.yy(size: 9.5))
                    .foregroundStyle(YYColor.t3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(YYColor.inset, in: .rect(cornerRadius: 5))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(current ? YYColor.inset : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func row(_ c: Chapter, currentID: Int?, numberWidth: CGFloat) -> some View {
        let current = c.id == currentID
        let past = model.isChapterPast(c, currentID: currentID, in: chapters)
        let t = ChapterTitle(c.title)
        return Button { model.go(to: c.item) } label: {
            // Only the chapter being read wraps; the rest stay one line.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let number = t.number {
                    Text(number)
                        .font(.yy(size: 11, weight: current ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(current ? YYColor.t1 : past ? YYColor.t3 : YYColor.t2)
                        .lineLimit(1)
                        .frame(width: numberWidth, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.name)
                        .font(.yy(size: current ? 12.5 : 12, weight: current ? .semibold : .regular))
                        .lineSpacing(current ? 4 : 0)
                        .lineLimit(current ? nil : 1)
                        .foregroundStyle(past ? YYColor.t3 : YYColor.t1)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, CGFloat(c.depth) * 12)
                    Text(note(c, current: current, past: past))
                        .font(.yy(size: 10.5, weight: current ? .medium : .regular))
                        .foregroundStyle(current ? YYColor.t2 : YYColor.t3)
                        .monospacedDigit()
                        .lineLimit(1)
                    if current {
                        ProgressLine(value: within(c), height: 2.5)
                            .padding(.top, 5)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.top, current ? 11 : 9)
            .padding(.bottom, current ? 12 : 9)
            .opacity(past ? 0.85 : 1)
            .background(current ? YYColor.inset : .clear, in: .rect(cornerRadius: 11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func minutes(_ c: Chapter) -> Int { model.minutes(of: c) }

    private func within(_ c: Chapter) -> Double { model.within(c) }

    private func note(_ c: Chapter, current: Bool, past: Bool) -> String {
        let minutes = minutes(c)
        if current {
            let left = max(1, Int((Double(minutes) * (1 - within(c))).rounded()))
            return String(localized: "读到 \(Int((within(c) * 100).rounded()))% · 还剩 \(left) 分钟")
        }
        let spent = c.sections.compactMap { model.times[UInt32($0)] }
        let read = spent.reduce(0) { $0 + Int($1.readSeconds) }
        let listen = spent.reduce(0) { $0 + Int($1.listenSeconds) }
        if read + listen >= 30 {
            return [read >= 30 ? String(localized: "读 \(durationText(seconds: read))") : nil, listen >= 30 ? String(localized: "听 \(durationText(seconds: listen))") : nil].compactMap { $0 }.joined(separator: " · ")
        }
        return past ? String(localized: "翻过") : String(localized: "约 \(minutes) 分钟")
    }
}

private struct BookmarkList: View {
    let model: ReaderModel
    private let tint = YYTint.standard

    var body: some View {
        if model.bookmarks.isEmpty {
            VStack(spacing: 12) {
                empty(String(localized: "暂无书签"), String(localized: "按 ⌘D 给当前页添加书签"))
                Button(String(localized: "给这一页加书签")) { model.toggleBookmark() }
                    .buttonStyle(YYButtonStyle(kind: .main, size: .small))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Button { model.toggleBookmark() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.bookmarkHere == nil ? "bookmark" : "bookmark.fill")
                                .font(.yy(size: 11, weight: .semibold))
                            Text(model.bookmarkHere == nil ? String(localized: "给这一页加书签") : String(localized: "取消本页书签"))
                                .font(.yy(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(tint.accent)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Rectangle().fill(YYColor.line).frame(height: 0.5)
                    ForEach(model.bookmarks, id: \.id) { mark in
                        Button { model.jump(section: mark.section, sentence: Int(mark.sentence)) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 5) {
                                    Image(systemName: "bookmark.fill").font(.yy(size: 9)).foregroundStyle(tint.accent)
                                    Text(pageLabel(model, section: mark.section, sentence: Int(mark.sentence)))
                                        .font(.yy(size: 10.5, weight: .medium))
                                        .foregroundStyle(YYColor.t3)
                                    Spacer()
                                    Text(mark.at.dayText).font(.yy(size: 10)).foregroundStyle(YYColor.t3)
                                }
                                Text(mark.text)
                                    .font(.yy(size: 12.5))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.vertical, 11)
                            .padding(.horizontal, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("删除书签", role: .destructive) { model.deleteBookmark(mark) }
                        }
                        Rectangle().fill(YYColor.line).frame(height: 0.5)
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }
}

/// The page a place is on, and whether it is this one.
private func pageLabel(_ model: ReaderModel, section: UInt32, sentence: Int) -> String {
    let page = model.estimatedPage(section: section, sentence: sentence).map { String(localized: "第 \($0) 页") } ?? String(localized: "这里")
    if section == model.section, let layout = model.pager.current?.layout, layout.page(of: sentence) == model.page {
        return String(localized: "\(page) · 这一页")
    }
    return page
}

private func empty(_ title: String, _ detail: String) -> some View {
    VStack(spacing: 6) {
        Text(title).font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
        Text(detail).font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 60)
}

/// 笔记: highlights and thoughts in the book's order; this page's in the accent.
struct NotesPanel: View {
    let model: ReaderModel
    let edit: (Mark) -> Void
    let share: (Mark) -> Void
    @State private var tab = Tab.marks
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var anchorID: String?
    @State private var confirmingDelete = false
    @State private var showingStylePicker = false
    private let tint = YYTint.standard

    enum Tab: String { case marks, plain, thoughts, words }

    private static func hasThought(_ mark: Mark) -> Bool {
        !(mark.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var visibleMarks: [Mark] {
        switch tab {
        case .marks: model.marks
        case .plain: model.marks.filter { !Self.hasThought($0) }
        case .thoughts: model.marks.filter { Self.hasThought($0) }
        case .words: []
        }
    }

    private var pickedMarks: [Mark] {
        visibleMarks.filter { selected.contains($0.id) }
    }

    private func stopSelecting() {
        withAnimation(YYMotion.quick) {
            selecting = false
            selected.removeAll()
            anchorID = nil
        }
    }

    private func toggleSelection(_ id: String, extendRange: Bool = false) {
        let ordered = visibleMarks.map(\.id)
        withAnimation(YYMotion.quick) {
            if !selecting { selecting = true }
            if extendRange, let anchor = anchorID,
               let a = ordered.firstIndex(of: anchor),
               let b = ordered.firstIndex(of: id) {
                let lo = min(a, b), hi = max(a, b)
                for idx in lo...hi { selected.insert(ordered[idx]) }
            } else {
                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
                anchorID = id
            }
        }
    }

    private func toggleSelectAll() {
        let ids = visibleMarks.map(\.id)
        withAnimation(YYMotion.quick) {
            if !ids.isEmpty && ids.allSatisfy({ selected.contains($0) }) {
                selected.removeAll()
            } else {
                selected = Set(ids)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("笔记").font(.yy(size: 15, weight: .bold)).foregroundStyle(YYColor.t1)
                    if selecting {
                        let total = visibleMarks.count
                        let allSelected = total > 0 && pickedMarks.count == total
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text(pickedMarks.isEmpty ? String(localized: "点选") : String(localized: "已选 \(pickedMarks.count) 条"))
                                .font(.yy(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(pickedMarks.isEmpty ? YYColor.t2 : YYColor.ok)
                                .lineLimit(1)
                                .contentTransition(.numericText())
                                .animation(YYMotion.quick, value: pickedMarks.count)
                            Button(allSelected ? String(localized: "取消全选") : String(localized: "全选")) {
                                toggleSelectAll()
                            }
                            .buttonStyle(.plain)
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(tint.accent)
                            .fixedSize()
                            .disabled(total == 0)
                        }
                        .transition(.opacity)
                    } else if tab != .words {
                        Text(String(localized: "按书里的顺序 · \(visibleMarks.count) 条"))
                            .font(.yy(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                Spacer(minLength: 4)
                if tab != .words && (!visibleMarks.isEmpty || selecting) {
                    Button {
                        if selecting {
                            stopSelecting()
                        } else {
                            withAnimation(YYMotion.quick) { selecting = true }
                        }
                    } label: {
                        ShelfMenuPill(
                            title: selecting ? "完成" : "选择",
                            systemImage: selecting ? "checkmark" : "checkmark.circle",
                            horizontalPadding: 10,
                            minWidth: 64,
                            active: selecting
                        )
                    }
                    .buttonStyle(YYPressStyle(scale: 0.96))
                }
                NoteExportMenu(sender: model.noteSender, markdown: markdown,
                               name: String(localized: "\(model.detail?.summary.title ?? "") 笔记.md"),
                               books: { exportBook.map { [$0] } ?? [] }, book: model.detail?.summary) {
                    ShelfIconCircle(systemImage: "square.and.arrow.up")
                }
                .disabled(model.marks.isEmpty)
                .help("导出笔记")
            }
            PanelTabs(items: [
                (Tab.marks, String(localized: "全部")),
                (.plain, String(localized: "仅划线")),
                (.thoughts, String(localized: "想法")),
                (.words, model.bookWords.isEmpty ? String(localized: "生词") : String(localized: "生词 \(model.bookWords.count)")),
            ], selection: $tab)
            if tab == .words {
                WordList(model: model)
            } else {
                NoteList(
                    model: model,
                    marks: visibleMarks,
                    emptyTitle: emptyCopy.title,
                    emptyDetail: emptyCopy.detail,
                    selecting: selecting,
                    selected: selected,
                    onToggleSelect: { id, extend in toggleSelection(id, extendRange: extend) },
                    edit: edit,
                    share: share
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            if selecting && tab != .words {
                selectionBar
            }
        }
        .animation(YYMotion.quick, value: selecting)
        .onChange(of: tab) { _, _ in stopSelecting() }
        .onKeyPress(.escape) {
            guard selecting else { return .ignored }
            stopSelecting()
            return .handled
        }
        .onKeyPress(.delete) {
            guard selecting && !pickedMarks.isEmpty else { return .ignored }
            confirmingDelete = true
            return .handled
        }
        .onKeyPress(.deleteForward) {
            guard selecting && !pickedMarks.isEmpty else { return .ignored }
            confirmingDelete = true
            return .handled
        }
        .alert(
            pickedMarks.count == 1
                ? String(localized: "删除这条标注？")
                : String(localized: "删除选中的 \(pickedMarks.count) 条标注？"),
            isPresented: $confirmingDelete
        ) {
            Button("取消", role: .cancel) {}
            Button(String(localized: "删除 (\(pickedMarks.count))"), role: .destructive) {
                model.deleteMarks(pickedMarks)
                stopSelecting()
            }
        } message: {
            let thoughts = pickedMarks.filter { Self.hasThought($0) }.count
            if thoughts > 0 {
                Text("其中包含 \(thoughts) 条想法，删除后短时间内可撤销。")
            } else {
                Text("删除后短时间内可撤销。")
            }
        }
        #if DEBUG
        // `-debugNotesTab words`.
        .onAppear { if let t = UserDefaults.standard.string(forKey: "debugNotesTab").flatMap(Tab.init) { tab = t } }
        #endif
    }

    private var emptyCopy: (title: String, detail: String) {
        switch tab {
        case .plain:
            return (String(localized: "没有仅划线的标注"), String(localized: "当前这本书里的划线都带有想法，或尚未划线"))
        case .thoughts:
            return (String(localized: "暂无想法"), String(localized: "划线后点「写想法」，想法将记录在此"))
        case .marks, .words:
            return (String(localized: "暂无划线"), String(localized: "选中文字按 1–4 即可划线"))
        }
    }

    private var selectionBar: some View {
        let items = pickedMarks
        let isEmpty = items.isEmpty
        return MacSelectionGlassCapsule(horizontalPadding: 14, bottomPadding: 12) {
            Button {
                showingStylePicker = true
            } label: {
                MacSelectionDockItem(
                    title: String(localized: "改样式"),
                    symbol: "drop.halffull",
                    disabled: isEmpty,
                    slotWidth: nil
                )
            }
            .buttonStyle(YYPressStyle(scale: 0.96))
            .disabled(isEmpty)
            .popover(isPresented: $showingStylePicker, arrowEdge: .bottom) {
                BatchMarkStylePicker { style in
                    showingStylePicker = false
                    model.setStyle(style, of: items)
                    stopSelecting()
                }
            }

            Button {
                let text = items.map { mark in
                    if let note = mark.note, !note.isEmpty {
                        return "\(mark.text)\n\n\(note)"
                    }
                    return mark.text
                }.joined(separator: "\n\n")
                model.copyText(text)
                stopSelecting()
            } label: {
                MacSelectionDockItem(
                    title: String(localized: "复制"),
                    symbol: "doc.on.doc",
                    disabled: isEmpty,
                    slotWidth: nil
                )
            }
            .buttonStyle(YYPressStyle(scale: 0.96))
            .disabled(isEmpty)

            Button {
                confirmingDelete = true
            } label: {
                MacSelectionDockItem(
                    title: String(localized: "删除"),
                    symbol: "trash",
                    danger: true,
                    disabled: isEmpty,
                    slotWidth: nil
                )
            }
            .buttonStyle(YYPressStyle(scale: 0.96))
            .disabled(isEmpty)
        }
    }

    /// The book's notes under their chapters, for 发到 Obsidian, Notion, flomo.
    private var exportBook: NoteExport.Book? {
        guard let book = model.detail?.summary else { return nil }
        var chapters: [(String, [Mark])] = []
        for m in model.marks {
            let title = model.detail?.chapterTitle(for: m.section) ?? book.title
            if chapters.last?.0 == title { chapters[chapters.count - 1].1.append(m) } else { chapters.append((title, [m])) }
        }
        return NoteExport.Book(id: book.id, title: book.title, author: book.author, chapters: chapters)
    }

    /// The notes as Markdown, for 导出.
    private var markdown: String {
        var out = String(localized: "# 《\(model.detail?.summary.title ?? "")》笔记\n")
        var chapter: String?
        for mark in model.marks {
            let title = model.detail?.chapterTitle(for: mark.section)
            if title != chapter, let title {
                out += "\n## \(title)\n"
                chapter = title
            }
            out += "\n> \(mark.text)\n"
            if let note = mark.note { out += "\n\(note)\n" }
        }
        return out
    }
}

/// 生词: this book's words in the 生词本, in reading order; a click goes to the sentence.
private struct WordList: View {
    let model: ReaderModel
    private let tint = YYTint.standard

    var body: some View {
        if model.bookWords.isEmpty {
            if model.isForeign || model.translateMode != .off {
                empty(String(localized: "暂无生词"), String(localized: "点击词句后，在卡片中选择「加入生词本」"))
            } else {
                empty(String(localized: "没有生词"), String(localized: "读外文书时查过的词会记在这里"))
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.bookWords.enumerated()), id: \.element.word) { i, w in
                        if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                        item(w)
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
    }

    private func item(_ w: VocabWord) -> some View {
        let label = pageLabel(model, section: w.section, sentence: Int(w.sentence))
        let here = label.hasSuffix(String(localized: "这一页"))
        let meaning = Vocab.split(meaning: w.meaning)
        return Button { model.jump(section: w.section, sentence: Int(w.sentence)) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(label)
                        .font(.yy(size: 10.5, weight: here ? .semibold : .regular))
                        .foregroundStyle(here ? tint.accent : YYColor.t3)
                    Spacer()
                    if w.known {
                        Text("掌握了").font(.yy(size: 10)).foregroundStyle(YYColor.t3)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(w.word).font(.custom("Georgia", size: 15).weight(.bold))
                        .foregroundStyle(w.known ? YYColor.t2 : YYColor.t1)
                    if let p = w.phonetic {
                        Text(p).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3).lineLimit(1)
                    }
                }
                if let meaning {
                    (Text(meaning.pos.map { $0 + " " } ?? "").font(.custom("Georgia", size: 12)).italic().foregroundStyle(YYColor.t3)
                        + Text(meaning.text).font(.yy(size: 12)).foregroundStyle(YYColor.t1))
                        .lineLimit(2)
                }
                if !w.context.isEmpty {
                    Text(Vocab.attributed(w.context, word: w.word, accent: tint.accent, limit: 110))
                        .font(.custom("Georgia", size: 12)).foregroundStyle(YYColor.t2)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 1)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct NoteList: View {
    let model: ReaderModel
    let marks: [Mark]
    let emptyTitle: String
    let emptyDetail: String
    let selecting: Bool
    let selected: Set<String>
    let onToggleSelect: (String, Bool) -> Void
    let edit: (Mark) -> Void
    let share: (Mark) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var expanded: Set<String> = []
    @State private var hoveredRow: String?
    @State private var copiedID: String?
    private let tint = YYTint.standard

    var body: some View {
        if marks.isEmpty {
            empty(emptyTitle, emptyDetail)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 11) {
                        ForEach(marks, id: \.id) { mark in
                            item(mark).id(mark.id)
                        }
                    }
                    .padding(.horizontal, 1)
                    .padding(.vertical, 2)
                    .padding(.bottom, selecting ? 84 : 14)
                }
                .scrollIndicators(.never)
                .onAppear {
                    if let here = marks.first(where: { $0.section == model.section && Int($0.start.sentence) >= model.sentence }) {
                        proxy.scrollTo(here.id, anchor: .center)
                    }
                }
            }
        }
    }

    private func flashCopied(_ id: String) {
        withAnimation(YYMotion.quick) { copiedID = id }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if copiedID == id {
                withAnimation(YYMotion.quick) { copiedID = nil }
            }
        }
    }

    private func styleDotColor(for style: MarkStyle) -> Color {
        switch style {
        case .yellow: Color(red: 0.85, green: 0.65, blue: 0.21)
        case .blue: Color(red: 0.31, green: 0.56, blue: 0.76)
        case .pink: Color(red: 0.83, green: 0.42, blue: 0.43)
        case .wave: YYColor.hlR
        case .underline, .dotted: tint.accent
        }
    }

    private func isLineStyle(_ style: MarkStyle) -> Bool {
        switch style {
        case .wave, .underline, .dotted: true
        case .yellow, .blue, .pink: false
        }
    }

    /// Plan B · 温润手账卡: single elevated paper card with top page badge, dashed fold seam, and full-width action footer.
    private func item(_ mark: Mark) -> some View {
        let label = pageLabel(model, section: mark.section, sentence: Int(mark.start.sentence))
        let here = label.hasSuffix(String(localized: "这一页"))
        let editTitle = mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")
        let rowHovered = hoveredRow == mark.id
        let justCopied = copiedID == mark.id
        let dotColor = styleDotColor(for: mark.style)
        let dateText = Notes.shortDay(Notes.date(mark.at))
        let isSelected = selecting && selected.contains(mark.id)
        let cardBase: Color = scheme == .dark ? YYColor.inset.opacity(0.42) : YYColor.card
        let selectedWash: Color = YYColor.ok.opacity(scheme == .dark ? 0.13 : 0.055)

        return VStack(alignment: .leading, spacing: 0) {
            // Upper Zone: Page badge + date + serif excerpt
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(spacing: 5) {
                        if isLineStyle(mark.style) {
                            Capsule()
                                .fill(dotColor)
                                .frame(width: 10, height: 2.5)
                        } else {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 7, height: 7)
                        }
                        Text(label)
                            .font(.yy(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(here ? tint.accent : YYColor.t2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(here ? tint.accentSoft : YYColor.inset, in: .capsule)

                    Spacer(minLength: 4)
                    Text(dateText)
                        .font(.yy(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                    if selecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.yy(size: 16, weight: .medium))
                            .foregroundStyle(isSelected ? YYColor.ok : YYColor.t3.opacity(0.75))
                            .accessibilityLabel(isSelected ? Text("已选") : Text("未选"))
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }

                Button {
                    let flags = NSEvent.modifierFlags
                    if selecting || flags.contains(.command) || flags.contains(.shift) {
                        onToggleSelect(mark.id, flags.contains(.shift))
                    } else {
                        model.go(to: mark)
                    }
                } label: {
                    MarkText(mark: mark)
                        .font(YYUI.serif(13.5))
                        .foregroundStyle(YYColor.t1)
                        .lineSpacing(5.5)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 11)

            // Dashed Fold Seam + Lower Thought Zone
            if let note = mark.note, !note.isEmpty {
                let long = note.count > 120 || note.split(separator: "\n", omittingEmptySubsequences: false).count > 3
                let isExpanded = expanded.contains(mark.id)
                let clamped = long && !isExpanded

                DashedSeam()
                    .padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("想法")
                        Spacer()
                        Text("\(note.trimmingCharacters(in: .whitespacesAndNewlines).count) 字")
                            .monospacedDigit()
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)

                    ZStack(alignment: .bottom) {
                        NoteRichText(
                            text: note,
                            size: 12.8,
                            clamped: clamped,
                            color: YYColor.t1.opacity(0.92),
                            accent: tint.accent
                        )
                        .allowsHitTesting(!selecting)
                        .onTapGesture(count: 2) {
                            if !selecting { edit(mark) }
                        }
                        if clamped {
                            let fadeBase = isSelected ? cardBase : YYColor.bg
                            LinearGradient(
                                colors: [fadeBase.opacity(0), fadeBase.opacity(0.88)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 20)
                            .allowsHitTesting(false)
                        }
                    }

                    if long && !selecting {
                        Button {
                            withAnimation(YYMotion.quick) {
                                if isExpanded { expanded.remove(mark.id) } else { expanded.insert(mark.id) }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(isExpanded ? String(localized: "收起") : String(localized: "展开全文 · \(note.trimmingCharacters(in: .whitespacesAndNewlines).count) 字"))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.yy(size: 8.5, weight: .semibold))
                            }
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(tint.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(isSelected ? Color.clear : YYColor.bg.opacity(scheme == .dark ? 0.36 : 0.55))
            }

            // Full-Width Action Footer (hidden during multi-select so clicking anywhere toggles selection)
            if !selecting {
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                HStack(spacing: 2) {
                    NoteCardAction(symbol: "square.and.pencil", title: editTitle, tintColor: tint.accent) {
                        edit(mark)
                    }
                    if let note = mark.note, !note.isEmpty {
                        let noteCount = note.trimmingCharacters(in: .whitespacesAndNewlines).count
                        NoteCardPopoverAction(
                            symbol: justCopied ? "checkmark" : "doc.on.doc",
                            title: justCopied ? String(localized: "已复制") : String(localized: "复制"),
                            tintColor: justCopied ? YYColor.ok : nil
                        ) { dismissPop in
                            VStack(alignment: .leading, spacing: 2) {
                                NotePopRow(symbol: "doc.on.doc", title: String(localized: "复制想法"), trailing: String(localized: "\(noteCount) 字")) {
                                    dismissPop()
                                    model.copyText(note)
                                    flashCopied(mark.id)
                                }
                                NotePopRow(symbol: "doc.on.doc", title: String(localized: "复制原文")) {
                                    dismissPop()
                                    model.copyText(mark.text)
                                    flashCopied(mark.id)
                                }
                                Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 6).padding(.vertical, 4)
                                NotePopRow(symbol: "doc.text", title: String(localized: "原文 + 想法")) {
                                    dismissPop()
                                    model.copyQuoteAndNote(mark)
                                    flashCopied(mark.id)
                                }
                            }
                            .padding(6)
                            .frame(width: 186)
                        }
                    } else {
                        NoteCardAction(
                            symbol: justCopied ? "checkmark" : "doc.on.doc",
                            title: justCopied ? String(localized: "已复制") : String(localized: "复制"),
                            tintColor: justCopied ? YYColor.ok : nil
                        ) {
                            model.copyText(mark.text)
                            flashCopied(mark.id)
                        }
                    }
                    NoteCardAction(symbol: "square.and.arrow.up", title: String(localized: "书摘")) {
                        share(mark)
                    }
                    Spacer(minLength: 4)
                    NoteCardPopoverAction(symbol: "ellipsis", tip: String(localized: "更多")) { dismissPop in
                        VStack(alignment: .leading, spacing: 2) {
                            NotePopRow(symbol: "checkmark.circle", title: String(localized: "多选…")) {
                                dismissPop()
                                onToggleSelect(mark.id, false)
                            }
                            NotePopRow(symbol: "arrow.left.and.arrow.right", title: String(localized: "在正文调整划线范围")) {
                                dismissPop()
                                model.adjustRange(of: mark)
                            }
                            NotePopRow(symbol: "square.and.arrow.up", title: String(localized: "分享书摘…")) {
                                dismissPop()
                                share(mark)
                            }

                            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 6).padding(.vertical, 4)

                            // Inline 6-style swatches directly inside the popover (zero nested submenu)
                            HStack(spacing: 8) {
                                HStack(spacing: 5) {
                                    ForEach(MarkStyle.fillStyles, id: \.self) { style in
                                        let selected = mark.style == style
                                        Button {
                                            model.setStyle(style, of: mark)
                                            dismissPop()
                                        } label: {
                                            Circle()
                                                .fill(style.swatchFill)
                                                .frame(width: 17, height: 17)
                                                .padding(2)
                                                .overlay(Circle().strokeBorder(selected ? tint.accent : .clear, lineWidth: 1.5))
                                        }
                                        .buttonStyle(.plain)
                                        .help(style.name)
                                    }
                                }
                                Spacer(minLength: 4)
                                MarkStyleRail(selected: mark.style, touch: false, compact: true) { style in
                                    model.setStyle(style, of: mark)
                                    dismissPop()
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)

                            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 6).padding(.vertical, 4)

                            if mark.note != nil {
                                NotePopRow(symbol: "delete.left", title: String(localized: "仅清空想法（留划线）")) {
                                    dismissPop()
                                    model.setNote(nil, of: mark)
                                }
                            }
                            NotePopRow(symbol: "trash", title: String(localized: "删除划线"), danger: true) {
                                dismissPop()
                                model.deleteMark(mark)
                            }
                        }
                        .padding(6)
                        .frame(width: 218)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
        .background {
            ZStack {
                cardBase
                if isSelected { selectedWash }
            }
        }
        .clipShape(.rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isSelected ? YYColor.ok : (rowHovered ? YYColor.line.opacity(1.8) : YYColor.line),
                    lineWidth: isSelected ? 1.5 : 0.75
                )
        )
        .shadow(
            color: Color.black.opacity(scheme == .dark ? 0.24 : (rowHovered ? 0.075 : 0.045)),
            radius: rowHovered ? 9 : 4,
            y: rowHovered ? 3 : 1.5
        )
        .contentShape(.rect)
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            if selecting || flags.contains(.command) || flags.contains(.shift) {
                onToggleSelect(mark.id, flags.contains(.shift))
            }
        }
        .animation(YYMotion.quick, value: rowHovered)
        .animation(YYMotion.quick, value: justCopied)
        .animation(YYMotion.quick, value: isSelected)
        .onHover { over in
            if over { hoveredRow = mark.id } else if hoveredRow == mark.id { hoveredRow = nil }
        }
        .contextMenu {
            Button(editTitle) { edit(mark) }
            Button("多选…") { onToggleSelect(mark.id, false) }
            Button("在正文调整划线范围") { model.adjustRange(of: mark) }
            Button("分享书摘…") { share(mark) }
            Divider()
            Button("复制原文") { model.copyText(mark.text); flashCopied(mark.id) }
            if let note = mark.note, !note.isEmpty {
                Button("复制想法") { model.copyText(note); flashCopied(mark.id) }
                Button("复制原文 + 想法") { model.copyQuoteAndNote(mark); flashCopied(mark.id) }
            }
            Menu("更改样式") {
                ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                    Button(style.name) { model.setStyle(style, of: mark) }
                }
            }
            Divider()
            if mark.note != nil {
                Button("仅清空想法（留划线）") { model.setNote(nil, of: mark) }
            }
            Button("删除划线", role: .destructive) { model.deleteMark(mark) }
        }
    }
}

private struct NoteCardAction: View {
    let symbol: String
    let title: String
    var tintColor: Color? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.yy(size: 10.5, weight: .medium))
                Text(title)
                    .font(.yy(size: 11.5, weight: tintColor != nil ? .medium : .regular))
            }
            .foregroundStyle(tintColor ?? (hovered ? YYColor.t1 : YYColor.t2))
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(
                hovered ? (tintColor?.opacity(0.11) ?? YYColor.inset) : .clear,
                in: .rect(cornerRadius: 7)
            )
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        .onHover { hovered = $0 }
    }
}

private struct NoteCardPopoverAction<Content: View>: View {
    var symbol: String? = nil
    var title: String? = nil
    var tip: String? = nil
    var tintColor: Color? = nil
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Group {
                if let title {
                    HStack(spacing: 4) {
                        if let symbol {
                            Image(systemName: symbol)
                                .font(.yy(size: 10.5, weight: .medium))
                        }
                        Text(title)
                            .font(.yy(size: 11.5, weight: tintColor != nil ? .medium : .regular))
                    }
                    .foregroundStyle(tintColor ?? ((hovered || open) ? YYColor.t1 : YYColor.t2))
                    .padding(.horizontal, 8)
                    .frame(height: 25)
                } else if let symbol {
                    Image(systemName: symbol)
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle((hovered || open) ? YYColor.t1 : YYColor.t3)
                        .frame(width: 26, height: 25)
                }
            }
            .background(
                (hovered || open) ? (tintColor?.opacity(0.11) ?? YYColor.inset) : .clear,
                in: .rect(cornerRadius: 7)
            )
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
        .fixedSize()
        .onHover { hovered = $0 }
        .help(tip ?? title ?? "")
        .accessibilityLabel(tip ?? title ?? "")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            content { open = false }
                .presentationBackground(YYColor.card)
        }
    }
}

private struct NotePopRow: View {
    let symbol: String
    let title: String
    var trailing: String? = nil
    var danger: Bool = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(danger ? YYColor.danger : (hovered ? YYColor.t1 : YYColor.t2))
                    .frame(width: 15)
                Text(title)
                    .font(.yy(size: 12.5))
                    .foregroundStyle(danger ? YYColor.danger : YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                hovered ? (danger ? YYColor.danger.opacity(0.09) : YYColor.inset) : .clear,
                in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// 搜索结果: every hit with its context, by page; the current one filled.
struct SearchPanel: View {
    let model: ReaderModel
    private let tint = YYTint.standard

    private static func rowID(_ i: Int) -> String { "hit-\(i)" }

    private struct Group: Identifiable {
        let page: Int
        var id: String { "page-\(page)" }
        let label: String
        var hits: [(Int, SearchHit)]
    }

    private var groups: [Group] {
        var out: [Group] = []
        for (i, hit) in model.hits.enumerated() {
            let page = model.estimatedPage(section: hit.section, sentence: Int(hit.sentence)) ?? 0
            if out.last?.page == page {
                out[out.count - 1].hits.append((i, hit))
            } else {
                out.append(Group(page: page, label: pageLabel(model, section: hit.section, sentence: Int(hit.sentence)), hits: [(i, hit)]))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("搜索结果").font(.yy(size: 14, weight: .bold)).foregroundStyle(YYColor.t1)
                if !model.query.isEmpty {
                    Text(model.hitsCapped ? String(localized: "“\(model.query)” · \(model.hits.count)+ 处") : String(localized: "“\(model.query)” · \(model.hits.count) 处"))
                        .font(.yy(size: 10.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                }
            }
            .padding(.horizontal, 2)
            if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                empty(String(localized: "搜这本书"), String(localized: "在上面打字，回车或 ⌘G 下一处"))
            } else if model.hits.isEmpty {
                empty(String(localized: "未找到匹配内容"), String(localized: "请更换关键词重试"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            // Pages and hits are both numbers: their ids are kept apart, or a page
                            // and the hit with the same number land in each other's place.
                            ForEach(Array(groups.enumerated()), id: \.element.id) { g, group in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(group.label.replacingOccurrences(of: String(localized: " · 这一页"), with: ""))
                                        .font(.yy(size: 11, weight: .semibold))
                                        .foregroundStyle(YYColor.t1)
                                    Spacer()
                                    Text("\(group.hits.count) 处\(group.label.hasSuffix(String(localized: "这一页")) ? String(localized: " · 这一页") : "")")
                                        .font(.yy(size: 10))
                                        .foregroundStyle(YYColor.t3)
                                }
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.top, g == 0 ? 0 : 12)
                                .padding(.bottom, 5)
                                ForEach(Array(group.hits.enumerated()), id: \.element.0) { k, pair in
                                    // No line next to the one showing.
                                    let quiet = k == 0 || model.hitIndex == pair.0 || model.hitIndex == group.hits[k - 1].0
                                    Rectangle().fill(quiet ? .clear : YYColor.line).frame(height: 0.5)
                                    row(pair.0, pair.1, first: k == 0).id(Self.rowID(pair.0))
                                }
                            }
                            if model.hitsCapped {
                                Text("仅显示前 \(QuickSearch.hitLimit) 处，输入更长的词可缩小范围")
                                    .font(.yy(size: 10.5))
                                    .foregroundStyle(YYColor.t3)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 12)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .padding(.horizontal, -6)
                    .onChange(of: model.hitIndex) { _, i in
                        if let i { withAnimation(YYMotion.standard) { proxy.scrollTo(Self.rowID(i), anchor: .center) } }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private func row(_ i: Int, _ hit: SearchHit, first: Bool) -> some View {
        let now = model.hitIndex == i
        var text = AttributedString(hit.before)
        var match = AttributedString(hit.matched)
        match.foregroundColor = tint.accent
        match.font = YYUI.serif(12.5, .bold)
        var after = AttributedString(hit.after)
        if now { text.foregroundColor = tint.accent; after.foregroundColor = tint.accent }
        text.append(match)
        text.append(after)
        return Button { model.show(hit: i) } label: {
            Text(text)
                .font(YYUI.serif(12.5))
                .foregroundStyle(YYColor.t1)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.top, first && !now ? 2 : 8)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(now ? tint.accentSoft : .clear, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// First-time Liquid Glass shortcut ribbon floating above the macOS reader capsule when Step Mode is enabled.
/// Matches the capsule's native glass material and stays visible while trying shortcuts until explicitly closed.
struct MacStepGuideRibbon: View {
    let paper: YYPaper
    let tint: YYTint
    var highlightLabel: String = String(localized: "划线")
    let dismiss: () -> Void
    @State private var hoverClose = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let accent = paper.isEink ? paper.ink : tint.accent

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.down.to.line")
                    .font(.yy(size: 9.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 18, height: 18)
                    .background(paper.isEink ? paper.ink.opacity(0.08) : tint.accentSoft, in: .circle)

                Text("逐句朗读")
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(paper.ink)

                Text("· 每句读完自动停下")
                    .font(.yy(size: 12))
                    .foregroundStyle(paper.ink2)
            }
            .padding(.trailing, 32)

            HStack(spacing: 12) {
                keyPair(["↑", "↓"], label: String(localized: "上下句"))
                keyPair(["←"], label: String(localized: "重播"))
                keyPair(["→"], label: String(localized: "句末停"))
                keyPair([String(localized: "空格")], label: String(localized: "播停"))
                keyPair(["H"], label: highlightLabel)

                Rectangle()
                    .fill(paper.line)
                    .frame(width: 1, height: 12)

                Text("点正文任意句直达")
                    .font(.yy(size: 11.5))
                    .foregroundStyle(paper.ink2)
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .padding(.leading, 16)
        .padding(.trailing, 16)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .overlay(alignment: .topTrailing) {
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.yy(size: 9, weight: .bold))
                    .foregroundStyle(hoverClose ? paper.ink : paper.ink2)
                    .frame(width: 22, height: 22)
                    .background(
                        paper.ink.opacity(hoverClose ? (paper.isDark ? 0.16 : 0.11) : (paper.isDark ? 0.10 : 0.06)),
                        in: .circle
                    )
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { hoverClose = $0 }
            .accessibilityLabel(Text("关闭提示"))
            .padding(.top, 10)
            .padding(.trailing, 12)
        }
        .clipShape(shape)
        .modifier(RibbonGlass(shape: shape, paper: paper))
    }

    private func keyPair(_ keys: [String], label: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                ForEach(keys, id: \.self) { k in
                    Text(k)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(paper.ink)
                        .padding(.horizontal, 5.5)
                        .frame(minWidth: 21, minHeight: 21)
                        .background(
                            paper.isEink
                                ? paper.bg
                                : (paper.isDark ? Color.white.opacity(0.08) : Color.white.opacity(0.84)),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    paper.isEink
                                        ? paper.ink.opacity(0.45)
                                        : (paper.isDark ? Color.white.opacity(0.14) : paper.ink.opacity(0.13)),
                                    lineWidth: 0.5
                                )
                        }
                        .shadow(color: paper.isEink ? .clear : .black.opacity(paper.isDark ? 0.42 : 0.12), radius: 0, y: 1)
                }
            }
            Text(label)
                .font(.yy(size: 11.5))
                .foregroundStyle(paper.ink2)
                .lineLimit(1)
                .fixedSize()
        }
        .fixedSize()
    }

    private struct RibbonGlass: ViewModifier {
        let shape: RoundedRectangle
        let paper: YYPaper

        func body(content: Content) -> some View {
            if paper.isEink {
                content
                    .background(paper.bg, in: shape)
                    .overlay(shape.strokeBorder(paper.ink, lineWidth: 1))
            } else {
                content
                    .background(paper.bg.opacity(paper.isDark ? 0.58 : 0.66), in: shape)
                    .yyGlass(shape, fill: paper.glass, shadow: paper.isDark ? 0.42 : 0.11, liquid: true)
                    .overlay(shape.strokeBorder(paper.line, lineWidth: 0.5))
            }
        }
    }
}

struct StepOrbGlass: ViewModifier {
    let paper: YYPaper
    let active: Bool
    let accent: Color

    func body(content: Content) -> some View {
        if paper.isEink {
            content
                .background(paper.bg, in: Circle())
                .overlay(Circle().strokeBorder(paper.ink, lineWidth: 1))
        } else {
            content
                .yyGlass(Circle(), fill: paper.glass, shadow: paper.isDark ? 0.42 : 0.09, liquid: true)
                .overlay(Circle().strokeBorder(active ? accent.opacity(0.35) : paper.line, lineWidth: 0.5))
        }
    }
}

/// Click-through AppKit tracking strip along the bottom edge of the macOS reader page.
/// Reliably detects pointer entry/exit even directly over `WKWebView`, never intercepts clicks or
/// text selection (`hitTest` returns `nil`), and ignores drag-to-select passes (`pressedMouseButtons != 0`).
private struct MacReaderBottomHoverSensor: NSViewRepresentable {
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> SensorNSView {
        let view = SensorNSView()
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: SensorNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    final class SensorNSView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        private var isInside = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseMoved(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            setInside(true)
        }

        override func mouseExited(with event: NSEvent) {
            setInside(false)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                setInside(false)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        private func setInside(_ next: Bool) {
            guard isInside != next else { return }
            isInside = next
            onHoverChange?(next)
        }
    }
}

/// Reusable inner reflow reading stage for unified PDF reading on macOS so reflow mode shares
/// full `ReaderModel` capabilities (pagination, selection cards, dictionary, translation,
/// shadowing, rules, lightbox, context menu, keyboard shortcuts) inside `MacPdfView`'s shell.
struct MacReflowStage: View {
    @Bindable var model: ReaderModel
    let paper: YYPaper
    let tint: YYTint
    let barAway: Bool
    let onOpenCompanion: () -> Void
    let onOpenSearch: () -> Void
    let onOpenToc: () -> Void
    let onOpenNotes: () -> Void
    let onOpenCast: () -> Void
    let onEditThought: (Mark) -> Void
    let onShare: (String, String?, UInt32) -> Void

    @Environment(\.openSettings) private var openSettings
    @AppStorage(PageTurnPrefs.key) private var pageTurnRaw = PageTurn.slide.rawValue
    @AppStorage("reader.twoColumns") private var twoColumns = true
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var translatePinned = false
    @State private var webSearchSheet: WebSearchRequest?
    @State private var webSearchClipMark: Mark?

    private var cardInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: 0, bottom: barAway ? 0 : 68, trailing: 0)
    }

    private var cardKind: Int {
        if model.selection != nil { return 1 }
        if model.openMark != nil { return 2 }
        if model.speakerPick != nil { return 3 }
        if model.lookup != nil { return 4 }
        if model.sentenceTranslation != nil { return 5 }
        return 0
    }

    var body: some View {
        applyReflowSheets(to: applyReflowOverlays(to: stageCore))
    }

    private var stageCore: some View {
        ZStack {
            PagerView(pager: model.pager)
            ZStack {
                if model.listenOnly { ListenOnlyCover(model: model).transition(.opacity) }
            }
            .animation(YYMotion.standard, value: model.listenOnly)
            ZStack { cards }
                .animation(YYMotion.exit, value: cardKind)
            ZStack { multiTranslateOverlay }
                .animation(YYMotion.exit, value: multiTranslate?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func applyReflowOverlays<V: View>(to content: V) -> some View {
        content
            .overlay(alignment: .trailing) {
                if model.effectiveMode == .scrolled,
                   !model.listenOnly,
                   !model.searchShown {
                    ScrolledEdgeScrubber(
                        model: model,
                        paper: paper,
                        tint: tint,
                        topInset: 14,
                        bottomInset: barAway ? 26 : 86
                    )
                }
            }
            .overlay(alignment: .bottom) { reflowBottomCards }
            .overlay {
                if let img = model.openImage {
                    ReaderImageLightbox(
                        image: img,
                        core: model.core,
                        bookID: model.bookID,
                        paper: paper
                    ) {
                        model.openImage = nil
                    }
                    .transition(YYMotion.popoverTransition(anchor: .center))
                }
            }
            .animation(YYMotion.standard, value: model.openImage != nil)
            .onAppear {
                model.pager.pageTurn = PageTurn.of(pageTurnRaw)
                model.pager.prefersTwoColumns = twoColumns
                model.pager.menuItems = { menuItems() }
                let box = model
                model.pager.keyHandler = { [weak box] event in box.map { MacReaderView.handleKey(event, model: $0) } ?? false }
            }
            .onChange(of: pageTurnRaw) { _, raw in model.pager.pageTurn = PageTurn.of(raw) }
            .onChange(of: twoColumns) { _, on in model.pager.prefersTwoColumns = on }
            .onChange(of: tintID) { _, _ in model.applyCurrentTint() }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    model.tick()
                }
            }
    }

    private var reflowBottomCards: some View {
        VStack(spacing: 10) {
            if let e = model.elsewhere {
                ElsewhereCard(elsewhere: e, tint: tint, stay: { model.elsewhere = nil }, jump: { model.jumpElsewhere() })
                    .frame(width: 396)
                    .transition(YYMotion.slideTransition(edge: .bottom))
            }
            if let open = model.openNote {
                FootnoteCard(open: open, bookTitle: model.detail?.summary.title ?? "", tint: tint,
                             toNotes: { model.goToNotes() }, done: { model.openNote = nil })
                    .frame(width: 440)
                    .transition(YYMotion.slideTransition(edge: .bottom))
            }
            if let back = model.sleepReturn {
                SleepReturnCard(when: back.when, place: "\(back.chapter) \(back.at)") { model.answerSleepReturn(go: $0) }
                    .transition(YYMotion.slideTransition(edge: .bottom))
            }
            if let back = model.returnTo, !model.immersive {
                ReturnPill(
                    page: back.page,
                    paper: paper,
                    direction: model.returnDirection,
                    dismiss: { model.dismissReturn() },
                    action: { model.goBack() }
                )
                .transition(YYMotion.slideTransition(edge: .bottom))
            }
        }
        .padding(.bottom, barAway ? 32 : 82)
        .animation(YYMotion.standard, value: model.elsewhere == nil)
        .animation(YYMotion.standard, value: model.returnTo == nil)
        .animation(YYMotion.standard, value: model.openNote)
        .animation(YYMotion.standard, value: model.sleepReturn)
    }

    private func applyReflowSheets<V: View>(to content: V) -> some View {
        content
            .modifier(SpeakerOthersSheet(model: model))
            .sheet(isPresented: $model.rulesShown) {
                ReplaceRulesView(core: model.core, bookID: model.bookID, bookTitle: model.detail?.summary.title ?? "", back: model.rulesFromSettings ? {
                    model.rulesShown = false
                    model.settingsShown = true
                } : nil) {
                    model.rulesShown = false
                }
            }
            .sheet(item: $model.quickColorSelection, onDismiss: {
                if model.pendingColorRuleDraft != nil { model.colorRulesShown = true }
            }) { picked in
                SelectionColorRuleSheet(
                    core: model.core,
                    bookID: model.bookID,
                    bookTitle: model.detail?.summary.title ?? "",
                    rawText: picked.text,
                    onApplied: { toast in model.show(toast) },
                    onOpenFullEditor: { draft in
                        model.pendingColorRuleDraft = draft
                        model.quickColorSelection = nil
                    },
                    done: { model.quickColorSelection = nil }
                )
            }
            .sheet(isPresented: $model.colorRulesShown, onDismiss: {
                model.pendingColorRuleDraft = nil
            }) {
                ColorRulesView(
                    core: model.core,
                    bookID: model.bookID,
                    bookTitle: model.detail?.summary.title ?? "",
                    initialDraft: model.pendingColorRuleDraft,
                    done: { model.colorRulesShown = false }
                )
            }
            .sheet(isPresented: $model.fontBookShown) {
                FontBook(choose: { id in
                    FontRow.add(id)
                    model.update { FontShelf.shared.apply(id, to: &$0) }
                    FontShelf.shared.ensure(id)
                }, current: FontShelf.id(of: model.settings))
                .paperWindow()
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
                .paperWindow()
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
                    thought: { if let mark = model.mark() { onEditThought(mark) } },
                    shadow: ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(selection.text, section: selection.section) }
                        : nil,
                    translate: { translate(selection.text) },
                    lookUp: WordLookup.query(fromSelection: selection.text) != nil
                        ? { model.lookUp(selection: selection) }
                        : nil,
                    ask: { ask(selection.text) },
                    colorRule: selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : { model.openQuickColor(for: selection.text) },
                    share: { onShare(selection.text, nil, selection.section) },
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
                    thought: { onEditThought(open.mark); model.dismissCards() },
                    shadow: ShadowingFeature.enabled && !open.mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? { model.openSelectionShadowing(open.mark.text, section: open.mark.section) }
                        : nil,
                    translate: { translate(open.mark.text) },
                    lookupWord: open.word.map { w in (text: w.text, run: { model.look(up: w) }) },
                    lookUp: open.word == nil && WordLookup.query(fromSelection: open.mark.text) != nil
                        ? { model.lookUp(mark: open.mark, anchorRect: anchor) }
                        : nil,
                    ask: { ask(open.mark.text) },
                    share: { onShare(open.mark.text, open.mark.note, open.mark.section) },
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
                    Color.clear.contentShape(.rect).onTapGesture { model.speakerPick = nil }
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
                            onOpenCast()
                        },
                        onClose: { model.speakerPick = nil },
                        others: { model.speakerOthers = pick; model.speakerPick = nil }
                    )
                    .modifier(AtPoint(point: pick.at, size: g.size))
                }
            }
            .transition(.opacity)
        } else if let lookup = model.lookup {
            GeometryReader { g in
                WordCard(model: model, lookup: lookup, readerHeight: g.size.height - cardInsets.top - cardInsets.bottom)
                    .task(id: lookup.id) { await model.loadWordCount(for: lookup) }
                    .fixedSize()
                    .modifier(Beneath(rect: lookup.rect, in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        } else if let item = model.sentenceTranslation {
            GeometryReader { g in
                SentenceCard(model: model, item: item)
                    .fixedSize()
                    .modifier(Beneath(rect: CGRect(x: item.at.x, y: item.at.y - 12, width: 2, height: 24), in: g.size, insets: cardInsets))
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var multiTranslateOverlay: some View {
        if let req = multiTranslate {
            ZStack(alignment: .topTrailing) {
                if !translatePinned {
                    Color.clear.contentShape(.rect).onTapGesture { multiTranslate = nil }
                }
                MultiTranslateView(
                    core: model.core,
                    initialText: req.text,
                    bookLanguage: req.bookLanguage,
                    isPhone: false,
                    onSpeak: { model.say($0) },
                    onSaveThought: { translated in
                        TranslatePrefs.copyToClipboard(translated)
                        model.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: String(localized: "可直接粘贴至想法")))
                    },
                    onSaveVocab: { word, meaning in
                        let sec = model.section ?? 0
                        _ = try? model.core.addWord(word: word, phonetic: nil, meaning: meaning, book: model.bookID, section: sec, sentence: 0, context: req.text)
                        NotificationCenter.default.post(name: .vocabChanged, object: nil)
                    },
                    onOpenSettings: {
                        multiTranslate = nil
                        ToolsFocus.shared.openTools(module: .translate) { openSettings() }
                    },
                    onClose: { multiTranslate = nil },
                    pinned: $translatePinned
                )
                .id(req.id)
                .frame(width: 392)
                .clipShape(.rect(cornerRadius: 14))
                .yyFloatCard(.rect(cornerRadius: 14), shadow: ForeignCardShadow.layers)
                .transition(YYMotion.popoverTransition(anchor: .topTrailing))
                .padding(.top, 56)
                .padding(.trailing, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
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

    private func ask(_ text: String) {
        model.captureCompanionAnchor()
        model.dismissCards()
        onOpenCompanion()
        if let auto = CompanionPrompts.resolvedSelectionPrompt() {
            let anchor = model.companionAnchor
            model.clearCompanionQuote()
            model.companion.ask(
                auto.question,
                quote: text,
                anchor: anchor,
                action: auto.commandAction,
                displayQuestion: auto.displayTitle
            )
        } else {
            model.companionQuote = text
        }
    }

    private func menuItems() -> [NSMenuItem] {
        if let selection = model.selection {
            var items: [NSMenuItem] = MarkStyle.colours.enumerated().map { i, style in
                ActionMenuItem(String(localized: "划\(style.name)"), symbol: style == .wave ? "scribble" : "highlighter", key: "\(i + 1)") { model.mark(style) }
            }
            items.append(ActionMenuItem(String(localized: "划下划线"), symbol: "underline") { model.mark(.underline) })
            items.append(.separator())
            items.append(ActionMenuItem(String(localized: "想法…"), symbol: "square.and.pencil") { if let mark = model.mark() { onEditThought(mark) } })
            items.append(ActionMenuItem(String(localized: "从此处朗读"), symbol: "speaker.wave.2") { model.readFromSelection() })
            if ShadowingFeature.enabled && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(ActionMenuItem(String(localized: "跟读"), symbol: "waveform.and.mic") {
                    model.openSelectionShadowing(selection.text, section: selection.section)
                })
            }
            items.append(ActionMenuItem(String(localized: "问书伴"), symbol: "sparkle") { ask(selection.text) })
            if WordLookup.query(fromSelection: selection.text) != nil {
                items.append(ActionMenuItem(String(localized: "查词典"), symbol: "character.book.closed") { model.lookUp(selection: selection) })
            }
            items.append(ActionMenuItem(String(localized: "翻译"), symbol: "translate") { translate(selection.text) })
            items.append(ActionMenuItem(String(localized: "复制"), symbol: "doc.on.doc", key: "c", modifiers: .command) { model.copySelection() })
            items.append(ActionMenuItem(String(localized: "分享…"), symbol: "square.and.arrow.up") { onShare(selection.text, nil, selection.section) })
            return items
        }
        if let targetMark = model.openMark?.mark ?? model.contextMark {
            var items: [NSMenuItem] = []
            let hitWord = model.contextWord ?? model.openMark?.word
            if let w = hitWord {
                items.append(ActionMenuItem(String(localized: "查词典「\(w.text)」"), symbol: "character.book.closed") { model.look(up: w) })
                items.append(.separator())
            } else if WordLookup.query(fromSelection: targetMark.text) != nil {
                let anchor = model.openMark?.rect ?? CGRect(x: model.contextPoint.x - 1, y: model.contextPoint.y - 12, width: 2, height: 24)
                items.append(ActionMenuItem(String(localized: "查词典"), symbol: "character.book.closed") { model.lookUp(mark: targetMark, anchorRect: anchor) })
                items.append(.separator())
            }
            items.append(ActionMenuItem(targetMark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…"), symbol: "pencil") { onEditThought(targetMark); model.dismissCards() })
            if ShadowingFeature.enabled {
                items.append(ActionMenuItem(String(localized: "跟读"), symbol: "waveform.and.mic") {
                    model.openSelectionShadowing(targetMark.text, section: targetMark.section)
                })
            }
            items.append(contentsOf: [
                ActionMenuItem(String(localized: "复制"), symbol: "doc.on.doc") { model.dismissCards(); model.copyText(targetMark.text) },
                ActionMenuItem(String(localized: "分享书摘…"), symbol: "square.and.arrow.up") { onShare(targetMark.text, targetMark.note, targetMark.section) },
                .separator(),
                ActionMenuItem(String(localized: "删除划线"), symbol: "trash") { model.deleteMark(targetMark) },
            ])
            return items
        }
        let marked = model.bookmarkHere != nil
        var items: [NSMenuItem] = []
        if let w = model.contextWord {
            items.append(ActionMenuItem(String(localized: "查词典「\(w.text)」"), symbol: "character.book.closed") { model.look(up: w) })
            items.append(.separator())
        }
        if let c = model.contextSentence {
            items.append(ActionMenuItem(String(localized: "从此处朗读"), symbol: "headphones") { model.read(from: c.section, sentence: c.sentence) })
            if model.isPlaying {
                items.append(ActionMenuItem(String(localized: "暂停朗读"), symbol: "pause") { model.togglePlay() })
            }
        } else {
            items.append(ActionMenuItem(model.isPlaying ? String(localized: "暂停朗读") : String(localized: "从这页读"), symbol: model.isPlaying ? "pause" : "headphones") { model.togglePlay() })
        }
        items.append(contentsOf: [
            ActionMenuItem(marked ? String(localized: "取消书签") : String(localized: "加书签"), symbol: marked ? "bookmark.slash" : "bookmark", key: "d", modifiers: .command) { model.toggleBookmark() },
            .separator(),
            ActionMenuItem(model.translateShown ? String(localized: "收起译文") : String(localized: "译文对照"), symbol: "translate") {
                model.setTranslateShown(!model.translateShown)
            },
            ActionMenuItem(String(localized: "书内搜索"), symbol: "magnifyingglass", key: "f", modifiers: .command) { onOpenSearch() },
            ActionMenuItem(String(localized: "目录"), symbol: "list.bullet") { onOpenToc() },
            ActionMenuItem(String(localized: "笔记"), symbol: "note.text") { onOpenNotes() },
        ])
        return items
    }
}

#endif

/// Shared preference and visibility rules for the macOS reader's floating bottom capsule.
enum MacReaderCapsulePrefs {
    nonisolated static let pinnedKey = "reader.capsulePinned"

    nonisolated static func shouldHide(
        pinned: Bool,
        peeking: Bool,
        listenPopoverOpen: Bool,
        listenOnly: Bool,
        capsuleModeActive: Bool,
        hasAlert: Bool,
        stepGuideOpen: Bool
    ) -> Bool {
        !(pinned || peeking || listenPopoverOpen || listenOnly || capsuleModeActive || hasAlert || stepGuideOpen)
    }
}

#if os(macOS)
extension ToolbarContent {
    /// Text that sits on the toolbar itself, not in a glass capsule (macOS 26 and later).
    @ToolbarContentBuilder func withoutGlass() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
#endif
