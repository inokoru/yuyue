#if os(macOS)
import PDFKit
import QuartzCore
import SwiftUI
import YuyueCore

/// Unified PDF reading window sharing the exact surrounding chrome of `MacReaderView`,
/// `AudiobookScreen`, and `PodcastReaderView`:
/// - Same top bar (`< 书架`, clickable title + progress jump popover, right `GlassTool` capsule)
/// - Same fixed mode toggle (`文本重排`) in slot #2 — only the center stage swaps between
///   original `PDFKit` pages and reflowable `ReaderPager` text
/// - Same right floating panels (`目录 / 笔记 / 书内搜索 / 书伴`) that stay open across switches
/// - Same 392pt auto-hiding bottom reading capsule and quiet single-line reading footer
struct MacPdfView: View {
    @Bindable var session: PdfReaderSession
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var appearance: ReaderMediaAppearance
    @AppStorage("reader.panel") private var savedPanel = ""
    @State private var panel: ReaderPanel?
    @State private var searchShown = false
    @State private var pdfHitIndex: Int?
    @State private var typesetShown = false
    @State private var spacingOriginal: ReaderSettings?
    @State private var typesetTriggerBox = YYViewBox()
    @State private var spacingOverlayBox = YYViewBox()
    @State private var typesetTriggerRect: CGRect = .zero
    @State private var translateShown = false
    @State private var translateTriggerBox = YYViewBox()
    @State private var translateOverlayBox = YYViewBox()
    @State private var translateTriggerRect: CGRect = .zero
    @State private var progressJumpShown = false
    @State private var progressJumpEditing = false
    @State private var progressTriggerBox = YYViewBox()
    @State private var progressOverlayBox = YYViewBox()
    @State private var progressTriggerRect: CGRect = .zero
    @State private var moreShown = false
    @State private var timerDirectShown = false
    @State private var listenShown = false
    @State private var tocPopoverShown = false
    @State private var infoShown = false
    @State private var quickSearchShown = false
    @State private var immersive = false
    @State private var fullScreened: NSWindow?
    @State private var restSessionID = UUID()

    private enum ListenSheet: String, Identifiable {
        case voicePicker
        case cast
        case theatre
        case chapterExport
        var id: String { rawValue }
    }

    private struct ThoughtTarget: Identifiable {
        let mark: Mark
        let isReflow: Bool
        var id: String { "\(isReflow ? "r" : "o")-\(mark.id)" }
    }

    @State private var listenSheet: ListenSheet?
    @State private var readyVoicePickerShown = false
    @State private var pickedReadyVoiceID: String?
    @AppStorage("listen.stepGuideSeen") private var stepGuideSeen = false
    @State private var stepGuideOpen = false
    @State private var thoughtTarget: ThoughtTarget?
    @State private var sharing: QuoteShare?
    @State private var hoverEdgeLeft = false
    @State private var hoverEdgeRight = false
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage(MacPdfCapsulePrefs.hiddenKey) private var capsuleHidden = false
    @AppStorage(MacReaderBrightness.followKey) private var brightnessFollow = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(ReaderFooterMode.storageKey) private var footerModeRaw = ReaderFooterMode.bookPage.rawValue
    @AppStorage(ImmersivePrefs.progressKey) private var hidesProgress = true
    @AppStorage(ImmersivePrefs.footerKey) private var hidesFooter = false
    @State private var peek = false
    @State private var bottomEdgeHovered = false
    @State private var capsuleHovered = false
    @State private var enterPeekTask: Task<Void, Never>?
    @State private var unpeekTask: Task<Void, Never>?
    @State private var briefPeekTask: Task<Void, Never>?
    @State private var windowWidth: CGFloat = 1040
    @State private var companionLayout = CompanionPanelLayout()
    @AppStorage("reader.panelWidth") private var panelWidth = 320.0
    @FocusState private var searchFocused: Bool
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage(LiquidGlass.key) private var liquidChosen = false

    init(session: PdfReaderSession) {
        self.session = session
        _appearance = State(initialValue: ReaderMediaAppearance(core: session.library.core))
    }

    private var pdf: PdfModel { session.pdf }
    private var reflow: ReaderModel? { session.reflow }
    private var isReflow: Bool { session.isReflow }
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var paper: YYPaper {
        if isReflow, let reflow {
            return reflow.paperTokens
        }
        if pdf.night, !appearance.paper.isDark, !appearance.paper.isEink {
            return YYPaper.dark
        }
        return appearance.paper
    }

    private var liquid: Bool { liquidChosen && LiquidGlass.supported && !paper.isEink }

    private var paperAccent: Color {
        ReaderMediaPalette.accent(for: paper, tint: tint)
    }

    private var barAway: Bool {
        if isReflow, let reflow {
            return MacReaderCapsulePrefs.shouldHide(
                pinned: capsulePinned,
                peeking: peek,
                listenPopoverOpen: listenShown || tocPopoverShown,
                listenOnly: reflow.listenOnly,
                capsuleModeActive: reflow.capsuleMode != .idle,
                hasAlert: reflow.capsuleAlert != nil,
                stepGuideOpen: false
            )
        }
        return MacPdfCapsulePrefs.shouldHide(
            hidden: capsuleHidden,
            pinned: capsulePinned,
            peeking: peek,
            listenPopoverOpen: listenShown || tocPopoverShown
        )
    }

    private var activeToast: Library.Toast? {
        if isReflow, let t = reflow?.toast { return t }
        return pdf.toast
    }

    private func undoActiveToast() {
        if isReflow, reflow?.toast != nil {
            reflow?.undoToast()
        } else {
            pdf.undoToast()
        }
    }

    var body: some View {
        applySheets(
            to: applyReflowObservers(
                to: applyLifecycleObservers(
                    to: applyChrome(to: workspace)
                )
            )
        )
    }

    private func applyChrome<V: View>(to content: V) -> some View {
        content
            .overlay { progressJumpOverlay }
            .overlay { translateOverlay }
            .overlay { spacingOverlay }
            .overlay { eyeCareAndBrightnessOverlay }
            .overlay { quickSearchOverlay }
            .background(paper.bg.ignoresSafeArea())
            .preferredColorScheme(paper.isDark ? .dark : .light)
            .tint(tint.accent)
            .toolbar { toolbar }
            .toolbar(immersive ? .hidden : .visible, for: .windowToolbar)
            .yyHideWindowToolbarChrome()
            .trafficLights(CGPoint(x: 24, y: 29))
            .navigationTitle(pdf.title)
            .focusedSceneValue(\.reader, isReflow ? reflow : nil)
    }

    private func applyLifecycleObservers<V: View>(to content: V) -> some View {
        content
            .onAppear { handleAppear() }
            .onDisappear {
                cancelCapsuleHoverTasks()
                RestReminderManager.shared.endSession(id: restSessionID)
            }
            .onChange(of: appearance.paper.isDark) { _, isDark in
                if pdf.night != isDark { pdf.night = isDark }
            }
            .onChange(of: panel) { _, next in
                if next != .search { savedPanel = next?.rawValue ?? "" }
                if next != .search, searchShown { closeSearch() }
                if isReflow, let reflow, reflow.panel != next { reflow.panel = next }
                companionLayout.setOpen(next == .companion)
                if next == .companion { session.ensureReflowForCompanion() }
            }
            .onChange(of: pdf.page) { _, _ in
                if !isReflow, panel == .companion { session.syncReflowAnchorToCurrentPdfPage() }
            }
            .onChange(of: session.mode) { _, nextMode in
                handleModeChange(nextMode)
            }
            .onChange(of: session.activeIsPlaying) { _, playing in
                if playing, !(capsuleHidden && !isReflow) { triggerBriefCapsulePeek(seconds: 2.2) }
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
            .onChange(of: capsuleHidden) { _, hidden in
                if hidden, !isReflow {
                    cancelCapsuleHoverTasks()
                    peek = false
                    bottomEdgeHovered = false
                    capsuleHovered = false
                    listenShown = false
                    tocPopoverShown = false
                }
            }
    }

    private func applyReflowObservers<V: View>(to content: V) -> some View {
        content
            .onChange(of: immersive) { _, on in
                if on {
                    spacingOriginal = nil
                    translateShown = false
                    progressJumpShown = false
                    panel = nil
                }
                if let reflow, reflow.immersive != on { reflow.immersive = on }
                immerse(on)
            }
            .onChange(of: reflow?.immersive) { _, next in
                if let next, next != immersive { immersive = next }
            }
            .onChange(of: reflow?.panel) { _, next in
                if isReflow, next != panel { panel = next }
            }
            .onChange(of: reflow?.progressJumpShown) { _, shown in
                if let shown, shown != progressJumpShown {
                    if shown { openProgressJump(editing: reflow?.progressJumpEditing ?? false) }
                    else { progressJumpShown = false }
                }
            }
            .onChange(of: reflow?.searchShown) { _, shown in
                if let shown, isReflow {
                    if shown && !searchShown {
                        searchShown = true
                        panel = .search
                        focusSearchField()
                    } else if !shown && searchShown {
                        searchShown = false
                    }
                }
            }
            .onChange(of: reflow?.quickSearchShown) { _, shown in
                if let shown, shown {
                    reflow?.quickSearchShown = false
                    quickSearchShown = true
                }
            }
            .onChange(of: pdf.writing) { _, mark in
                if let mark {
                    pdf.writing = nil
                    thoughtTarget = ThoughtTarget(mark: mark, isReflow: false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                guard immersive, let window = note.object as? NSWindow, window === fullScreened else { return }
                fullScreened = nil
                immersive = false
            }
    }

    private func applySheets<V: View>(to content: V) -> some View {
        content
            .sheet(item: $thoughtTarget) { target in
                ThoughtSheet(
                    mark: target.mark,
                    subtitle: thoughtSubtitle(for: target),
                    onCopy: { text in
                        if target.isReflow { reflow?.copyText(text) } else { pdf.copy(text) }
                    },
                    onStyleChange: { style in
                        if target.isReflow { reflow?.setStyle(style, of: target.mark) } else { pdf.setStyle(style, of: target.mark) }
                    }
                ) { text in
                    if target.isReflow {
                        reflow?.setNote(text, of: target.mark)
                    } else {
                        pdf.setNote(text, of: target.mark)
                    }
                    thoughtTarget = nil
                } cancel: {
                    thoughtTarget = nil
                }
            }
            .sheet(item: $listenSheet) { sheet in
                listenSheetContent(sheet)
            }
            .sheet(isPresented: $infoShown) {
                if let book = session.library.books.first(where: { $0.id == session.bookID }) {
                    EditInfoSheet(library: session.library, book: book)
                        .frame(width: 380)
                        .paperWindow()
                }
            }
            .sheet(item: $sharing) { quote in
                QuoteShareSheet(quote: quote) { sharing = nil }
                    .preferredColorScheme(nil)
            }
            .sheet(isPresented: Binding(get: { reflow?.askingFinished == true }, set: { if !$0 { reflow?.askingFinished = false } })) {
                FinishedSheet(library: session.library, bookID: session.bookID) {
                    reflow?.askingFinished = false
                }
                .frame(width: 400)
            }
            .sheet(isPresented: $readyVoicePickerShown, onDismiss: {
                pickedReadyVoiceID = nil
                reflow?.player?.dismissReadyOfflineVoice()
            }) {
                readyVoicePickerSheet
            }
            .bookFailure(Binding(get: { pdf.failure }, set: { pdf.failure = $0 }), opened: pdf.opened)
            .yyPlayerFailureNotice(session.activePlayer)
    }

    private func handleModeChange(_ nextMode: PdfReaderSession.Mode) {
        spacingOriginal = nil
        translateShown = false
        moreShown = false
        progressJumpShown = false
        tocPopoverShown = false
        listenShown = false
        if searchShown {
            if nextMode == .reflow, let reflow {
                reflow.query = pdf.query
                reflow.startSearch()
            } else if nextMode == .original, let q = reflow?.query, !q.isEmpty {
                pdf.query = q
                pdf.search()
            }
        }
    }

    // MARK: Workspace (Persistent Shell + Swappable Center Stage)

    private var workspace: some View {
        let maxPanel = max(272.0, min(540.0, Double(windowWidth) * 0.50))
        let sideWidth = min(max(panelWidth, 272.0), maxPanel)
        let companionDockedInset = companionLayout.dockedPageInset

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                centerStage
                    .padding(.trailing, companionDockedInset)
                    .animation(
                        companionLayout.isResizing || YYMotion.reduce ? nil : YYMotion.layout,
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
                model: reflow,
                paper: paper,
                tint: tint,
                onClose: { panel = nil }
            ) {
                companionContent
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            windowWidth = size.width
            companionLayout.updateContainerSize(size)
        }
    }

    private var centerStage: some View {
        ZStack {
            if isReflow, let reflow {
                MacReflowStage(
                    model: reflow,
                    paper: paper,
                    tint: tint,
                    barAway: barAway,
                    onOpenCompanion: { panel = .companion },
                    onOpenSearch: { startSearch() },
                    onOpenToc: { panel = .toc },
                    onOpenNotes: { panel = .notes },
                    onOpenCast: { listenSheet = .cast },
                    onEditThought: { thoughtTarget = ThoughtTarget(mark: $0, isReflow: true) },
                    onShare: { text, note, sec in shareReflow(text, note: note, section: sec) }
                )
                .transition(.opacity)
            } else {
                originalPdfStage
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.standard, value: isReflow)
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let toast = activeToast {
                    UndoToast(toast: toast) { undoActiveToast() }
                        .transition(UndoToast.transition)
                        .id(toast.id)
                }
                if RestReminderManager.shared.bannerVisible, spacingOriginal == nil, !typesetShown {
                    RestReminderBanner(
                        paper: paper,
                        tint: tint,
                        intervalMinutes: RestReminderManager.shared.intervalMinutes,
                        onSnooze: {
                            withAnimation(YYMotion.standard) { RestReminderManager.shared.snooze() }
                        },
                        onAcknowledge: {
                            withAnimation(YYMotion.standard) { RestReminderManager.shared.acknowledge() }
                        }
                    )
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 10)
            .animation(YYMotion.standard, value: RestReminderManager.shared.bannerVisible)
        }
        .yyToastMotion(value: activeToast?.id)
        .overlay(alignment: .bottom) {
            if barAway, !(isReflow && reflow?.listenOnly == true), !searchShown,
               (immersive ? !hidesProgress : !hidesFooter) {
                quietFooter
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            bottomBarOverlay
        }
        .animation(YYMotion.layout, value: barAway)
        .onChange(of: isReflow && (reflow?.stepMode == true) && (reflow?.player != nil) && !(reflow?.listenOnly == true) && !barAway && !listenShown, initial: true) { _, canShow in
            if canShow {
                if !stepGuideSeen {
                    stepGuideSeen = true
                    stepGuideOpen = true
                }
            } else if stepGuideOpen {
                stepGuideOpen = false
            }
        }
        .overlay(alignment: .bottom) {
            if isReflow || !capsuleHidden {
                ReaderMediaBottomHoverSensor { inside in
                    if bottomEdgeHovered != inside {
                        bottomEdgeHovered = inside
                        syncCapsuleHoverState()
                    }
                }
                .frame(height: 52)
            }
        }
        .background {
            hiddenShortcuts
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.yyButtonOnPaper, paper.id == "sage")
    }

    private var originalPdfStage: some View {
        PdfPages(
            model: pdf,
            accent: paperAccent,
            deskColor: paper.bg,
            onAskCompanion: { quote in askCompanionFromPdf(quote) }
        )
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .top) {
            if let e = pdf.elsewhere {
                ElsewhereCard(elsewhere: e, tint: tint, stay: { pdf.elsewhere = nil }, jump: { pdf.jumpElsewhere() })
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(YYMotion.standard, value: pdf.elsewhere != nil)
        .overlay(alignment: .leading) {
            if pdf.layout.isPaged && pdf.canTurnPrevious {
                edgeTurnButton(forward: false, hovered: $hoverEdgeLeft)
            }
        }
        .overlay(alignment: .trailing) {
            if pdf.layout.isPaged && pdf.canTurnNext {
                edgeTurnButton(forward: true, hovered: $hoverEdgeRight)
            }
        }
    }

    private var hiddenShortcuts: some View {
        HStack(spacing: 0) {
            Button("") { step(forward: false) }.keyboardShortcut("[", modifiers: .command)
            Button("") { step(forward: true) }.keyboardShortcut("]", modifiers: .command)
            Button("") {
                panel = panel == .toc ? nil : .toc
            }.keyboardShortcut("t", modifiers: [.command, .option])
            Button("") {
                panel = panel == .notes ? nil : .notes
            }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("") {
                panel = panel == .companion ? nil : .companion
            }.keyboardShortcut("j", modifiers: .command)
            Button("") {
                if progressJumpShown {
                    withAnimation(YYMotion.quick) { progressJumpShown = false }
                } else {
                    openProgressJump(editing: true)
                }
            }.keyboardShortcut("g", modifiers: [.command, .option])
            Button("") {
                quickSearchShown.toggle()
            }.keyboardShortcut("k", modifiers: .command)
            Button("") {
                immersive.toggle()
            }.keyboardShortcut("f", modifiers: [.control, .command])
            Button("") {
                guard !session.preparingReflow else { return }
                session.toggleMode()
            }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Toolbar (Identical Across Original & Reflow)

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ShelfButtonToolbar(liquid: liquid, ink: paper.ink, glass: paper.glass, line: paper.line) {
            openWindow(id: "library")
        }

        if searchShown {
            if liquid {
                ToolbarItem(placement: .principal) { searchField }
            } else {
                ToolbarItem(placement: .principal) {
                    searchField.yyGlass(
                        Capsule(),
                        fill: paper.glass,
                        line: paper.line,
                        shadow: paper.isDark ? 0.3 : 0.06,
                        radius: 7,
                        liquid: false
                    )
                }
                .withoutGlass()
            }
        } else {
            ToolbarItem(placement: .principal) {
                titleProgressButton
            }
            .withoutGlass()
        }

        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 8) {
                if isReflow, let reflow, let recap = reflow.recap {
                    RecapTopPill(recap: recap, tint: tint, paper: paper) { reflow.openRecap() }
                }
                ReaderTimerStatusPill(
                    player: session.activePlayer,
                    unit: isReflow ? String(localized: "章") : String(localized: "页"),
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
                        player: session.activePlayer,
                        unit: isReflow ? String(localized: "章") : String(localized: "页"),
                        chapterMinutesLeft: isReflow ? (reflow?.chapterMinutesLeft ?? 1) : pdf.minutesLeftOnPage,
                        initialTab: ReaderTimerSummary.defaultTabForDirectOpen(player: session.activePlayer)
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

    private var titleProgressButton: some View {
        let pct = activePercent
        return Button {
            if progressJumpShown {
                withAnimation(YYMotion.quick) {
                    progressJumpShown = false
                    progressJumpEditing = false
                }
            } else {
                openProgressJump(editing: false)
            }
        } label: {
            VStack(spacing: 1) {
                Text(pdf.title)
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(paper.ink)
                HStack(spacing: 4) {
                    Text(subtitle)
                        .foregroundStyle(paper.ink2)
                    Text("·")
                        .foregroundStyle(paper.ink2.opacity(0.6))
                    Text("\(pct)%")
                        .foregroundStyle(paperAccent)
                        .fontWeight(.semibold)
                        .contentTransition(.numericText(value: Double(pct)))
                        .animation(YYMotion.quick, value: pct)
                    Image(systemName: "chevron.down")
                        .font(.yy(size: 8.5, weight: .semibold))
                        .foregroundStyle(paper.ink2.opacity(0.65))
                        .rotationEffect(.degrees(progressJumpShown ? 180 : 0))
                        .animation(YYMotion.quick, value: progressJumpShown)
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
                progressJumpShown ? paperAccent.opacity(paper.isDark ? 0.16 : 0.10) : .clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .background(YYViewAnchor(box: progressTriggerBox))
        .help(String(localized: "调节进度或跳页 ⌘⌥G"))
    }

    private var tools: some View {
        let playing = session.activeIsPlaying
        let trProg = isReflow ? reflow?.translateProgress : nil
        let trInline: String? = trProg.map {
            $0.total > 0 ? "\($0.completed)/\($0.total)" : String(localized: "翻译中")
        }
        return HStack(spacing: MacToolbar.toolSpacing) {
            tool(
                playing ? String(localized: "暂停") : String(localized: "朗读"),
                playing ? "pause.fill" : "play.fill",
                help: playing ? String(localized: "暂停 空格") : String(localized: "朗读 空格"),
                on: playing
            ) {
                session.togglePlay()
            }
            .accessibilityIdentifier("yy.reader.listen")

            if !isReflow, capsuleHidden, let player = pdf.player, player.spot != nil {
                tool(
                    String(localized: "停止朗读"),
                    "stop.fill",
                    help: String(localized: "停止朗读"),
                    on: false
                ) {
                    player.stop()
                }
            }

            tool(
                String(localized: "目录"),
                "list.bullet",
                help: String(localized: "目录、书签 ⌘⌥T"),
                on: panel == .toc
            ) {
                panel = panel == .toc ? nil : .toc
            }
            .accessibilityIdentifier("yy.reader.toc")

            tool(
                String(localized: "书内搜索"),
                "magnifyingglass",
                help: String(localized: "书内搜索 ⌘F"),
                on: searchShown || panel == .search
            ) {
                searchShown ? closeSearch() : startSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityIdentifier("yy.reader.search")

            tool(
                String(localized: "排版"),
                nil,
                help: String(localized: "原版 / 重排与版式 ⌘⇧R"),
                on: typesetShown || spacingOriginal != nil,
                loading: session.preparingReflow && !typesetShown
            ) {
                if spacingOriginal != nil {
                    spacingOriginal = nil
                    return
                }
                translateShown = false
                moreShown = false
                typesetShown.toggle()
            }
            .accessibilityIdentifier("yy.reader.typeset")
            .background(YYViewAnchor(box: typesetTriggerBox))
            .popover(isPresented: $typesetShown, arrowEdge: .bottom) {
                MacPdfTypesetPopover(
                    session: session,
                    appearance: appearance,
                    capsuleHidden: $capsuleHidden,
                    openSpacing: { reflow in
                        let rect = typesetTriggerBox.frameInContainer(spacingOverlayBox.view)
                        if rect.width > 0 { typesetTriggerRect = rect }
                        typesetShown = false
                        spacingOriginal = reflow.settings
                    }
                )
                .presentationBackground(YYColor.card)
            }

            tool(
                String(localized: "译"),
                "translate",
                help: String(localized: "译文：原文 / 双语对照 / 仅译文"),
                on: translateShown || (isReflow && (reflow?.translateShown == true || trProg != nil)),
                loading: trProg != nil,
                loadingText: trInline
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

            GlassToolDivider(color: paper.line)

            tool(
                String(localized: "书伴"),
                "sparkle",
                help: String(localized: "书伴 ⌘J"),
                on: panel == .companion
            ) {
                panel = panel == .companion ? nil : .companion
            }
            .accessibilityIdentifier("yy.reader.companion")

            tool(
                String(localized: "笔记"),
                nil,
                asset: "tab-notes",
                help: String(localized: "笔记 ⌘⌥N"),
                on: panel == .notes
            ) {
                panel = panel == .notes ? nil : .notes
            }
            .accessibilityIdentifier("yy.reader.notes")

            tool(
                String(localized: "更多"),
                "ellipsis",
                help: String(localized: "更多控制"),
                on: moreShown
            ) {
                typesetShown = false
                translateShown = false
                moreShown.toggle()
            }
            .accessibilityIdentifier("yy.reader.more")
            .popover(isPresented: $moreShown, arrowEdge: .bottom) {
                if isReflow, let reflow {
                    MacReaderMorePopover(
                        model: reflow,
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
                        exportOverride: (
                            book: session.unifiedExportBook,
                            markdown: session.unifiedNotesMarkdown,
                            summary: session.shelfBookSummary
                        ),
                        dismiss: { moreShown = false }
                    )
                    .presentationBackground(YYColor.card)
                } else {
                    MacPdfMorePopover(
                        session: session,
                        appearance: appearance,
                        immersive: $immersive,
                        capsuleHidden: $capsuleHidden,
                        openInfo: { infoShown = true },
                        openListen: {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                listenShown = true
                            }
                        },
                        dismiss: { moreShown = false }
                    )
                    .presentationBackground(YYColor.card)
                }
            }
        }
        .padding(.horizontal, MacToolbar.capsulePadX)
        .frame(height: MacToolbar.capsuleHeight)
        .fixedSize(horizontal: true, vertical: false)
        .yyGlass(
            Capsule(),
            fill: paper.glass,
            line: paper.line,
            shadow: paper.isDark ? 0.3 : 0.06,
            radius: 7,
            interactive: true,
            liquid: !paper.isEink
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("阅读工具")
    }

    private func tool(
        _ title: String,
        _ symbol: String?,
        asset: String? = nil,
        help: String,
        on: Bool,
        loading: Bool = false,
        loadingText: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        GlassTool(
            title: title,
            symbol: symbol,
            asset: asset,
            help: help,
            on: on,
            loading: loading,
            loadingText: loadingText,
            accent: paperAccent,
            soft: ReaderMediaPalette.accentWash(for: paper, tint: tint),
            ink: paper.ink,
            action: action
        )
    }

    // MARK: Inline Search Field

    private var searchQueryBinding: Binding<String> {
        Binding(
            get: { isReflow ? (reflow?.query ?? "") : pdf.query },
            set: { val in
                if isReflow, let reflow {
                    reflow.query = val
                    reflow.search()
                } else {
                    pdf.query = val
                    pdfHitIndex = nil
                    if val.trimmingCharacters(in: .whitespaces).isEmpty {
                        pdf.search()
                    }
                }
            }
        )
    }

    private var searchField: some View {
        let queryText = isReflow ? (reflow?.query ?? "") : pdf.query
        let hitCount = isReflow ? (reflow?.hits.count ?? 0) : pdf.hits.count
        let hitIdx = isReflow ? (reflow?.hitIndex ?? 0) : (pdfHitIndex ?? 0)
        let capped = isReflow ? (reflow?.hitsCapped ?? false) : (pdf.hits.count >= 300)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: 13.5, weight: .medium))
                .foregroundStyle(paper.ink2)
            TextField("书内搜索", text: searchQueryBinding)
                .textFieldStyle(.plain)
                .font(.yy(size: 13, weight: .semibold))
                .focused($searchFocused)
                .frame(minWidth: 72, idealWidth: 96, maxWidth: 112)
                .onSubmit {
                    if !isReflow && pdf.hits.isEmpty && !pdf.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        pdf.search()
                    } else {
                        stepSearchHit(forward: true)
                    }
                }
                .onKeyPress(.escape) {
                    closeSearch()
                    return .handled
                }
                .task(id: isReflow ? "" : pdf.query) {
                    guard !isReflow else { return }
                    let q = pdf.query.trimmingCharacters(in: .whitespaces)
                    if q.isEmpty {
                        pdf.search()
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                    pdf.search()
                }
            if !queryText.isEmpty {
                if !isReflow && pdf.searching {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(
                        hitCount == 0
                            ? String(localized: "未找到匹配内容")
                            : (capped ? String(localized: "第 \(hitIdx + 1) / \(hitCount)+ 处") : String(localized: "第 \(hitIdx + 1) / \(hitCount) 处"))
                    )
                    .font(.yy(size: 11.5, weight: .semibold))
                    .foregroundStyle(hitCount == 0 ? paper.ink2 : paper.ink)
                    .monospacedDigit()
                    .fixedSize()
                }
            }
            Divider().frame(height: 14)
            Button { stepSearchHit(forward: false) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel(Text("上一处"))
                .help(String(localized: "上一处 ⇧⌘G"))
                .buttonStyle(.borderless)
                .disabled(hitCount == 0)
            Button { stepSearchHit(forward: true) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel(Text("下一处"))
                .help(String(localized: "下一处 ⌘G"))
                .buttonStyle(.borderless)
                .disabled(hitCount == 0)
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
        progressJumpShown = false
        typesetShown = false
        translateShown = false
        moreShown = false
        searchShown = true
        panel = .search
        if isReflow {
            reflow?.startSearch()
        }
        focusSearchField()
    }

    private func closeSearch() {
        searchShown = false
        if isReflow {
            reflow?.endSearch()
        } else {
            pdf.query = ""
            pdf.search()
            pdfHitIndex = nil
        }
        if panel == .search {
            panel = ReaderPanel(rawValue: savedPanel).flatMap { $0 == .search ? nil : $0 }
        }
    }

    private func stepSearchHit(forward: Bool) {
        if isReflow {
            reflow?.nextHit(forward: forward)
            return
        }
        guard !pdf.hits.isEmpty else { return }
        let next: Int
        if let cur = pdfHitIndex {
            next = (cur + (forward ? 1 : -1) + pdf.hits.count) % pdf.hits.count
        } else {
            next = forward ? 0 : pdf.hits.count - 1
        }
        pdfHitIndex = next
        let hit = pdf.hits[next]
        pdf.go(to: hit.page, range: hit.range)
    }

    private func focusSearchField() {
        Task {
            searchFocused = true
            try? await Task.sleep(for: .milliseconds(80))
            guard let window = NSApp.keyWindow,
                  let field = Self.findTextField(in: window.contentView?.superview, placeholder: String(localized: "书内搜索")) else { return }
            if window.firstResponder !== field.currentEditor() {
                window.makeFirstResponder(field)
            }
        }
    }

    private static func findTextField(in view: NSView?, placeholder: String) -> NSTextField? {
        guard let view else { return nil }
        if let f = view as? NSTextField, f.isEditable, f.placeholderString == placeholder { return f }
        for sub in view.subviews {
            if let f = findTextField(in: sub, placeholder: placeholder) { return f }
        }
        return nil
    }

    // MARK: Anchored Overlays

    private func openProgressJump(editing: Bool) {
        let rect = progressTriggerBox.frameInContainer(progressOverlayBox.view)
        if rect.width > 0 { progressTriggerRect = rect }
        typesetShown = false
        translateShown = false
        moreShown = false
        progressJumpEditing = editing
        withAnimation(YYMotion.quick) { progressJumpShown = true }
    }

    private var progressJumpOverlay: some View {
        YYInlineMenuOverlay(
            isPresented: progressJumpShown,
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
                    progressJumpShown = false
                    progressJumpEditing = false
                    reflow?.progressJumpShown = false
                }
            }
        ) { width in
            Group {
                if isReflow, let reflow {
                    ProgressJumpCard(
                        model: reflow,
                        paper: paper,
                        tint: tint,
                        initialEditing: progressJumpEditing
                    ) {
                        withAnimation(YYMotion.quick) {
                            progressJumpShown = false
                            progressJumpEditing = false
                            reflow.progressJumpShown = false
                        }
                    }
                } else {
                    PdfProgressJumpCard(
                        model: pdf,
                        paper: paper,
                        tint: tint,
                        initialEditing: progressJumpEditing
                    ) {
                        withAnimation(YYMotion.quick) {
                            progressJumpShown = false
                            progressJumpEditing = false
                        }
                    }
                }
            }
            .frame(width: width)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var spacingOverlay: some View {
        YYInlineMenuOverlay(
            isPresented: spacingOriginal != nil && isReflow,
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
            if let original = spacingOriginal, let reflow {
                MacSpacingCard(model: reflow, original: original, width: width) {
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
            if isReflow, let reflow {
                MacReaderTranslatePopover(model: reflow, width: width) {
                    withAnimation(YYMotion.quick) { translateShown = false }
                }
            } else {
                MacReaderTranslateMenuContent(
                    header: String(localized: "开启译文将自动切入文本重排"),
                    selectedMode: .off,
                    selectedTargetLang: "auto",
                    defaultTargetLabel: String(localized: "自动"),
                    activeTargetLabel: String(localized: "自动"),
                    canUseBaihua: CompanionConfig.current.isReady,
                    supportedLanguages: translateSupportedLanguages(),
                    engines: MultiEngineTranslator.bilingualEngineOptions(core: session.library.core),
                    selectedEngine: TranslatePrefs.bilingualEngine,
                    width: width,
                    onSelect: { mode in
                        withAnimation(YYMotion.quick) { translateShown = false }
                        if mode != .off {
                            session.switchToReflow(fromPage: pdf.page, enableTranslate: mode)
                        }
                    },
                    onSelectTargetLang: { code in
                        withAnimation(YYMotion.quick) { translateShown = false }
                        session.switchToReflow(fromPage: pdf.page, enableTranslate: .bilingual, targetLang: code)
                    },
                    onSelectEngine: { engineID in
                        withAnimation(YYMotion.quick) { translateShown = false }
                        session.switchToReflow(fromPage: pdf.page, enableTranslate: .bilingual, engineID: engineID)
                    }
                )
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
        if quickSearchShown {
            QuickSearchPanel(library: session.library) { quickSearchShown = false } ask: { question in
                panel = .companion
                session.ensureReflowForCompanion()
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    reflow?.ask(question)
                }
            }
            .preferredColorScheme(nil)
        }
    }

    // MARK: Bottom Capsule (Exact 392pt Unified Spec)

    private var bottomCapsule: some View {
        let speaking = session.activePlayer?.spot != nil
        let title: String
        let sub: String
        let progress: Double
        if isReflow, let reflow {
            let n = reflow.sentenceCount
            title = (speaking && n > 0)
                ? String(localized: "第 \(min(reflow.sentence + 1, n)) / \(n) 句")
                : (reflow.chapterTitle ?? pdf.title)
            sub = reflow.capsuleNote
            progress = reflow.chapterProgress
        } else {
            title = if let r = pdf.reading {
                String(localized: "第 \(pdf.label(of: r.page)) 页 · 第 \(r.sentence + 1) / \(r.count) 句")
            } else {
                String(localized: "第 \(pdf.label(of: pdf.page)) / \(max(1, pdf.pageCount)) 页")
            }
            let rateStr = pdf.rate.formatted(.number.precision(.fractionLength(1)))
            sub = speaking
                ? String(localized: "这一页还剩 \(pdf.minutesLeftOnPage) 分钟 · \(rateStr)×")
                : String(localized: "点播放从这一页读起")
            progress = pdf.bookFraction
        }

        return ReaderMediaBottomCapsule(
            paper: paper,
            tint: tint,
            isPlaying: session.activeIsPlaying,
            title: title,
            subtitle: sub,
            progress: progress,
            tocHelp: String(localized: "快捷目录"),
            prevHelp: speaking ? String(localized: "上一句 ⌘[") : String(localized: "上一页 ←"),
            nextHelp: speaking ? String(localized: "下一句 ⌘]") : String(localized: "下一页 →"),
            tocPopoverShown: $tocPopoverShown,
            popoverShown: $listenShown,
            capsulePinned: $capsulePinned,
            onPrev: { step(forward: false) },
            onTogglePlay: { session.togglePlay() },
            onNext: { step(forward: true) }
        ) {
            capsuleQuickTocPopover
        } popoverContent: {
            if isReflow, let reflow {
                ListenCard(
                    model: reflow,
                    openVoicePicker: {
                        listenShown = false
                        listenSheet = .voicePicker
                    },
                    openShadowing: {
                        listenShown = false
                        reflow.openBookShadowingStream()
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
            } else {
                ListenCard(
                    player: pdf.player,
                    rate: Binding(get: { pdf.rate }, set: { pdf.rate = $0 }),
                    minutesLeft: pdf.minutesLeftOnPage,
                    unit: String(localized: "页"),
                    openVoicePicker: {
                        listenShown = false
                        listenSheet = .voicePicker
                    },
                    onTogglePlay: { pdf.togglePlay() }
                )
            }
        }
        .accessibilityIdentifier("yy.pdf.capsule")
        .contextMenu {
            if speaking, let player = session.activePlayer {
                Button(String(localized: "停止朗读"), systemImage: "stop.fill") {
                    player.stop()
                }
            }
            Button(
                capsulePinned ? String(localized: "移开自动隐藏") : String(localized: "锁定常驻"),
                systemImage: capsulePinned ? "pin.slash" : "pin"
            ) {
                capsulePinned.toggle()
            }
            if !isReflow {
                Divider()
                Button(String(localized: "隐藏底部朗读条"), systemImage: "eye.slash") {
                    capsuleHidden = true
                }
            }
        }
    }

    @ViewBuilder
    private var bottomBarOverlay: some View {
        let ready = (isReflow && reflow?.listenOnly != true) ? reflow?.player?.readyOfflineVoice : nil
        let showStepGuide = isReflow && (reflow?.stepMode == true) && (reflow?.player != nil) && !(reflow?.listenOnly == true) && !barAway && !listenShown && stepGuideOpen
        VStack(spacing: 10) {
            if showStepGuide {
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
            if !barAway || ready != nil {
                HStack(spacing: 10) {
                    if !barAway {
                        bottomCapsule
                            .onHover { over in
                                capsuleHovered = over
                                syncCapsuleHoverState()
                            }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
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
                            dismiss: { reflow?.player?.dismissReadyOfflineVoice() }
                        )
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                    }
                }
            }
        }
        .padding(.bottom, 18)
        .animation(YYMotion.standard, value: showStepGuide)
        .animation(YYMotion.standard, value: ready?.id)
    }

    @ViewBuilder
    private var readyVoicePickerSheet: some View {
        if let reflow, let player = reflow.player {
            let lang = player.language
            let section = player.spot?.section ?? reflow.section ?? 0
            let bookLine = CloneVoiceView.nextBookSentence(core: reflow.core, bookID: reflow.bookID, section: section, player: player, language: lang)
            let previewText = bookLine.isEmpty ? VoicePickerSheet.sampleText(for: lang) : bookLine
            let currentName = player.currentVoice(for: lang).map(Voices.title)
            let keepLabel = currentName.map { String(localized: "暂不更换，继续用「\($0)」") } ?? String(localized: "暂不更换")
            VoicePickerSheet(
                title: String(localized: "选择声音"),
                language: lang,
                bookID: reflow.bookID,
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
                        reflow.show(Library.Toast(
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

    @ViewBuilder
    private var capsuleQuickTocPopover: some View {
        if isReflow, let reflow {
            let chapters = reflow.tocChapters
            let currentID = reflow.currentChapter(in: chapters)
            let currentIdx = chapters.firstIndex(where: { $0.id == currentID })
            let chapterFrac = reflow.pageCount > 0
                ? min(1.0, max(0.06, Double(reflow.page + 1) / Double(reflow.pageCount)))
                : max(0.06, reflow.bookFraction)
            let rows: [QuickTocRow] = chapters.enumerated().map { idx, c in
                let isCur = c.id == currentID
                let isPast = currentIdx.map { idx < $0 } ?? false
                let parsed = ChapterTitle(c.title)
                return QuickTocRow(
                    id: c.id,
                    number: idx + 1,
                    badge: parsed.number ?? String(localized: "第 \(idx + 1) 章"),
                    title: parsed.name.isEmpty ? c.title : parsed.name,
                    subtitle: nil,
                    statusTag: isCur ? String(localized: "正在读") : (isPast ? String(localized: "已读") : nil),
                    progress: isCur ? chapterFrac : 0,
                    depth: c.depth,
                    isCurrent: isCur,
                    isPast: isPast
                )
            }
            let readCount = (currentIdx ?? -1) + 1
            ReaderQuickTocPopover(
                title: pdf.title,
                unitLabel: String(localized: "章"),
                progressSummary: String(localized: "读过 \(max(0, readCount)) / \(chapters.count) 章"),
                locateLabel: String(localized: "读到的地方"),
                rows: rows,
                tint: tint,
                onPinRight: {
                    tocPopoverShown = false
                    panel = .toc
                }
            ) { row in
                if let hit = chapters.first(where: { $0.id == row.id }) {
                    reflow.go(to: hit.item)
                }
                tocPopoverShown = false
            }
        } else {
            let currentID = pdf.chapter?.id
            let currentIdx = pdf.chapters.firstIndex(where: { $0.id == currentID })
            let rows: [QuickTocRow] = pdf.chapters.enumerated().map { idx, c in
                let isCur = c.id == currentID
                let isPast = currentIdx.map { idx < $0 } ?? false
                return QuickTocRow(
                    id: c.id,
                    number: idx + 1,
                    badge: String(localized: "第 \(pdf.label(of: c.page)) 页"),
                    title: c.title,
                    subtitle: nil,
                    statusTag: isCur ? String(localized: "正在读") : (isPast ? String(localized: "已读") : nil),
                    progress: isCur ? pdf.bookFraction : 0,
                    depth: c.depth,
                    isCurrent: isCur,
                    isPast: isPast
                )
            }
            if rows.isEmpty {
                VStack(spacing: 6) {
                    Text("这个 PDF 没有目录").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Text("点击顶部页码可直接跳页").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
                .padding(20)
                .frame(width: 240)
            } else {
                let readCount = (currentIdx ?? -1) + 1
                ReaderQuickTocPopover(
                    title: pdf.title,
                    unitLabel: String(localized: "章"),
                    progressSummary: String(localized: "读过 \(max(0, readCount)) / \(rows.count) 章"),
                    locateLabel: String(localized: "读到的地方"),
                    rows: rows,
                    tint: tint,
                    onPinRight: {
                        tocPopoverShown = false
                        panel = .toc
                    }
                ) { row in
                    if let hit = pdf.chapters.first(where: { $0.id == row.id }) {
                        pdf.go(to: hit.page)
                    }
                    tocPopoverShown = false
                }
            }
        }
    }

    private var quietFooter: some View {
        let leftText = isReflow
            ? (reflow?.chapterTitle ?? pdf.title)
            : (pdf.chapter?.title ?? pdf.title)
        let rightText = isReflow
            ? (reflow?.footerProgressText(mode: ReaderFooterMode.of(footerModeRaw)) ?? "")
            : String(localized: "第 \(pdf.label(of: pdf.page)) / \(max(1, pdf.pageCount)) 页 · \(activePercent)%")
        return HStack(spacing: 12) {
            Text(leftText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 12)
            Text(rightText)
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.yy(size: 11))
        .foregroundStyle(paper.ink2.opacity(0.8))
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Side Panels & Companion

    @ViewBuilder
    private func side(_ which: ReaderPanel) -> some View {
        Group {
            switch which {
            case .toc:
                if isReflow, let reflow {
                    TocPanel(model: reflow)
                } else {
                    PdfToc(model: pdf, library: session.library) {
                        openProgressJump(editing: true)
                    }
                }
            case .notes:
                PdfUnifiedNotesPanel(
                    session: session,
                    onEdit: { item in
                        thoughtTarget = ThoughtTarget(mark: item.mark, isReflow: item.source == .reflow)
                    },
                    onShare: { item in
                        let summary = session.library.books.first { $0.id == session.bookID }
                        let ch = pdf.chapters.last { $0.page <= item.pageIndex }?.title
                        sharing = QuoteShare(
                            text: item.mark.text,
                            note: item.mark.note,
                            title: pdf.title,
                            author: pdf.author,
                            chapter: ch ?? String(localized: "第 \(pdf.label(of: item.pageIndex)) 页"),
                            coverPath: summary?.coverPath
                        )
                    }
                )
            case .search:
                if isReflow, let reflow {
                    SearchPanel(model: reflow)
                } else {
                    PdfSearch(model: pdf, picked: $pdfHitIndex)
                }
            case .companion:
                EmptyView()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .yyFloatCard(.rect(cornerRadius: YYRadius.card), shadow: paper.isDark ? YYShadow.floatDark : YYShadow.floatLight)
    }

    @ViewBuilder
    private var companionContent: some View {
        if let reflow {
            CompanionPanel(
                model: reflow,
                layout: companionLayout,
                onOpenSettings: { openSettings() }
            ) {
                panel = nil
            }
        } else {
            VStack(spacing: 12) {
                HStack {
                    Label(String(localized: "书伴"), systemImage: "sparkle")
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Button { panel = nil } label: {
                        Image(systemName: "xmark")
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)

                Spacer()

                if session.preparingCompanion {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在提取 PDF 文本供书伴阅读…")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t2)
                } else {
                    Image(systemName: "doc.viewfinder")
                        .font(.yy(size: 24))
                        .foregroundStyle(YYColor.t3)
                    Text(session.companionError ?? String(localized: "暂无法读取此 PDF 文本"))
                        .font(.yy(size: 12.5))
                        .foregroundStyle(YYColor.t2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    if !session.scannedOnly {
                        Button(String(localized: "重试")) {
                            session.ensureReflowForCompanion()
                        }
                        .buttonStyle(YYButtonStyle(kind: .ghost, size: .small))
                    }
                }

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(YYColor.bg)
        }
    }

    // MARK: Listen Sheets

    @ViewBuilder
    private func listenSheetContent(_ sheet: ListenSheet) -> some View {
        switch sheet {
        case .voicePicker:
            if let player = session.activePlayer {
                let castBook: (core: YuyueCore, bookID: String, section: UInt32)? =
                    isReflow ? reflow.flatMap { r in
                        (r.player?.spot?.section ?? r.section).map { (r.core, r.bookID, $0) }
                    } : nil
                ListenCard.voicePickerSheet(player: player, castBook: castBook) {
                    listenSheet = nil
                }
            }
        case .cast:
            if let reflow {
                let sec = reflow.player?.spot?.section ?? reflow.section ?? 0
                let lang = reflow.player?.language ?? reflow.detail?.summary.language ?? "zh-Hans"
                CastStudioSheet(
                    core: reflow.core,
                    dataDir: session.library.dataDir,
                    bookID: reflow.bookID,
                    bookTitle: pdf.title,
                    section: sec,
                    chapterTitle: reflow.chapterTitle ?? "",
                    language: lang,
                    player: reflow.player,
                    onClose: { listenSheet = nil }
                )
            }
        case .theatre:
            if let reflow {
                let sec = reflow.player?.spot?.section
                    ?? reflow.section
                    ?? (try? reflow.core.progress(bookId: reflow.bookID))?.position.section
                    ?? 0
                let lang = reflow.player?.language ?? reflow.detail?.summary.language ?? "zh-Hans"
                TheatreRootSheet(
                    core: reflow.core,
                    dataDir: session.library.dataDir,
                    bookID: reflow.bookID,
                    bookTitle: pdf.title,
                    coverURL: session.library.books.first(where: { $0.id == session.bookID })?.coverPath.map { URL(filePath: $0) },
                    sections: reflow.detail?.sections ?? [],
                    toc: reflow.detail?.toc ?? [],
                    currentSection: sec,
                    language: lang,
                    player: reflow.player,
                    onJumpToProse: { s, sent in
                        reflow.jumpToSectionSentence(section: s, sentence: sent)
                    },
                    onClose: { listenSheet = nil }
                )
            }
        case .chapterExport:
            if let reflow,
               let player = reflow.player,
               let section = player.spot?.section ?? reflow.section,
               let voice = player.currentVoice(for: player.language)
            {
                ChapterAudioExportSheet(
                    core: reflow.core,
                    bookID: reflow.bookID,
                    section: section,
                    bookTitle: pdf.title,
                    chapterTitle: reflow.chapterTitle ?? "",
                    language: player.language,
                    voice: voice,
                    onClose: { listenSheet = nil }
                )
                .buttonStyle(.automatic)
                .paperWindow()
            }
        }
    }

    // MARK: Helpers

    private var activePercent: Int {
        if isReflow, let reflow {
            return Int((reflow.bookFraction * 100).rounded())
        }
        return Int((pdf.bookFraction * 100).rounded())
    }

    private var subtitle: String {
        if isReflow, let reflow {
            var parts: [String] = []
            if let author = pdf.author, !author.isEmpty { parts.append(author) }
            if let chapter = reflow.chapterTitle, reflow.detail?.toc.count ?? 0 > 1 {
                parts.append(ChapterTitle(chapter).number ?? chapter)
            }
            if let page = reflow.bookPage {
                parts.append(String(localized: "第 \(page) / \(reflow.totalEstimatedPages) 页"))
            }
            return parts.joined(separator: " · ")
        }
        var parts: [String] = []
        if let author = pdf.author, !author.isEmpty { parts.append(author) }
        if let chapter = pdf.chapter, pdf.chapters.count > 1 { parts.append(chapter.title) }
        if pdf.pageCount > 0 {
            parts.append(String(localized: "第 \(pdf.label(of: pdf.page)) / \(pdf.pageCount) 页"))
        }
        return parts.joined(separator: " · ")
    }

    private func thoughtSubtitle(for target: ThoughtTarget) -> String {
        if target.isReflow, let reflow,
           let page = reflow.estimatedPage(section: target.mark.section, sentence: Int(target.mark.start.sentence)) {
            return String(localized: "第 \(page) 页")
        }
        return String(localized: "第 \(pdf.label(of: Int(target.mark.start.sentence))) 页")
    }

    private func shareReflow(_ text: String, note: String?, section: UInt32) {
        let summary = session.library.books.first { $0.id == session.bookID }
        let chapter = reflow?.detail?.chapterTitle(for: section)
        sharing = QuoteShare(
            text: text,
            note: note,
            title: pdf.title,
            author: pdf.author,
            chapter: chapter == pdf.title ? nil : chapter,
            coverPath: summary?.coverPath
        )
        reflow?.dismissCards()
    }

    private func askCompanionFromPdf(_ quote: String) {
        panel = .companion
        session.ensureReflowForCompanion(quote: quote)
    }

    private func step(forward: Bool) {
        if isReflow, let reflow {
            if reflow.player?.spot != nil {
                reflow.stepSentence(forward: forward)
            } else {
                reflow.turn(forward: forward)
            }
            return
        }
        if let player = pdf.player, player.spot != nil {
            player.skip(forward: forward)
        } else if pdf.turn(forward: forward) {
            PageTurnSound.shared.play()
        }
    }

    private func edgeTurnButton(forward: Bool, hovered: Binding<Bool>) -> some View {
        Button { step(forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.yy(size: 14, weight: .semibold))
                .foregroundStyle(paper.ink)
                .frame(width: 34, height: 34)
                .yyGlass(Circle(), fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.35 : 0.1, liquid: liquid)
                .opacity(hovered.wrappedValue ? 0.94 : 0)
                .frame(width: 52, height: 140)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered.wrappedValue = $0 }
        .animation(YYMotion.quick, value: hovered.wrappedValue)
        .help(forward ? String(localized: "下一页 →") : String(localized: "上一页 ←"))
        .accessibilityLabel(forward ? Text("下一页") : Text("上一页"))
        .padding(forward ? .trailing : .leading, 6)
    }

    private func immerse(_ on: Bool) {
        cancelCapsuleHoverTasks()
        peek = false
        if on {
            guard let window = NSApp.keyWindow, !window.styleMask.contains(.fullScreen) else { return }
            fullScreened = window
            window.toggleFullScreen(nil)
        } else if let window = fullScreened {
            fullScreened = nil
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    private func handleAppear() {
        if !pdf.hasSavedNightPreference, pdf.night != appearance.paper.isDark {
            pdf.night = appearance.paper.isDark
        }
        RestReminderManager.shared.beginSession(id: restSessionID) { [weak session] in
            let isListening = session?.activeIsPlaying == true
            let isSleepArmed = (session?.activePlayer?.sleep ?? .off) != .off
            return RestReminderManager.SessionSnapshot(
                isListening: isListening,
                isSleepArmed: isSleepArmed,
                pauseListening: { session?.activePlayer?.pause() }
            )
        }
        if let restored = ReaderPanel(rawValue: savedPanel), restored != .search {
            panel = restored
        }
        companionLayout.setOpen(panel == .companion)
        #if DEBUG
        let d = UserDefaults.standard
        if d.object(forKey: "debugPdfPage") != nil { pdf.go(to: d.integer(forKey: "debugPdfPage")) }
        if d.string(forKey: "debugPdfPanel") == "toc" { panel = .toc }
        if let q = d.string(forKey: "debugPdfQuery") { panel = .search; searchShown = true; pdf.query = q; pdf.search() }
        if let l = d.string(forKey: "debugPdfLayout").flatMap(PdfModel.Layout.init) { pdf.layout = l }
        if d.object(forKey: "debugPdfNight") != nil { pdf.night = d.bool(forKey: "debugPdfNight") }
        if d.bool(forKey: "debugPdfShow") { typesetShown = true }
        if d.bool(forKey: "debugPdfMarks") { pdf.debugMarks() }
        if d.bool(forKey: "debugPdfNotes") { panel = .notes }
        if d.bool(forKey: "debugPdfVoice") {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                pdf.debugVoice()
                peek = true
            }
        }
        if d.bool(forKey: "debugPdfMenu") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                NotificationCenter.default.post(name: .init("debugPdfMenu"), object: nil)
            }
        }
        #endif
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
        guard !capsulePinned, isReflow || !capsuleHidden else { return }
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
        guard !capsulePinned, isReflow || !capsuleHidden else {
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
                    try? await Task.sleep(for: .milliseconds(90))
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
}

// MARK: - Unified `Aa` Popover (Top「原版 | 重排」Switch + Mode-Specific Controls)

private struct MacPdfTypesetPopover: View {
    @Bindable var session: PdfReaderSession
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var capsuleHidden: Bool
    let openSpacing: (ReaderModel) -> Void
    @Namespace private var modeChip

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                modeSwitchBar
                if session.scannedOnly {
                    Text("此 PDF 为图片扫描版，暂仅支持原版阅读")
                        .font(.yy(size: 11))
                        .foregroundStyle(YYColor.t3)
                        .padding(.horizontal, 2)
                }
            }
            .frame(width: 272)
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Rectangle()
                .fill(YYColor.line)
                .frame(height: 0.5)

            Group {
                if session.isReflow, let reflow = session.reflow {
                    TypesetCard(model: reflow) { openSpacing(reflow) }
                        .transition(.opacity)
                } else {
                    PdfDisplayCard(model: session.pdf, appearance: appearance, capsuleHidden: $capsuleHidden)
                        .transition(.opacity)
                }
            }
            .animation(YYMotion.standard, value: session.isReflow)
        }
        .frame(width: 304)
    }

    private var modeSwitchBar: some View {
        let reflowActive = session.isReflow || session.preparingReflow
        return HStack(spacing: 3) {
            modeButton(
                title: String(localized: "原版"),
                symbol: "doc.richtext",
                selected: !reflowActive,
                loading: false
            ) {
                if session.mode != .original {
                    session.switchToOriginal()
                }
            }
            .accessibilityIdentifier("yy.pdf.original")

            modeButton(
                title: String(localized: "重排"),
                symbol: "doc.plaintext",
                selected: reflowActive,
                loading: session.preparingReflow
            ) {
                guard !session.preparingReflow else { return }
                if session.mode != .reflow {
                    session.switchToReflow(fromPage: session.pdf.page, fallbackSilently: false)
                }
            }
            .accessibilityIdentifier("yy.pdf.reflow")
        }
        .padding(3)
        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .animation(YYMotion.quick, value: reflowActive)
    }

    private func modeButton(
        title: String,
        symbol: String,
        selected: Bool,
        loading: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if loading {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: symbol)
                        .font(.yy(size: 11.5, weight: selected ? .semibold : .regular))
                }
                Text(title)
                    .font(.yy(size: 12, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(YYColor.card)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "pdfModeChip", in: modeChip)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct PdfDisplayCard: View {
    @Bindable var model: PdfModel
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var capsuleHidden: Bool
    @AppStorage(EInk.key) private var einkOn = false
    @Namespace private var layoutChip
    @Namespace private var fitChip

    private var followAppearance: Binding<Bool> {
        Binding(
            get: { PaperAppearance.shared.follow },
            set: { PaperAppearance.shared.setFollow($0, in: appearance.settings) { appearance.update($0) } }
        )
    }

    var body: some View {
        let choice = appearance.resolvedPaper.choiceID
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("翻页").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                HStack(spacing: 3) {
                    ForEach(PdfModel.Layout.allCases, id: \.self) { l in
                        let selected = model.layout == l
                        Button { model.layout = l } label: {
                            VStack(spacing: 5) {
                                Image(systemName: l.symbol).font(.yy(size: 15, weight: selected ? .semibold : .regular))
                                Text(l.name).font(.yy(size: 11, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(YYColor.card)
                                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "pdfLayoutChip", in: layoutChip)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .animation(YYMotion.quick, value: model.layout)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("缩放").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                HStack(spacing: 3) {
                    ForEach(PdfFit.allCases, id: \.self) { fit in
                        let selected = model.fit == fit
                        Button { model.fit = fit } label: {
                            Text(fit.name)
                                .font(.yy(size: 11.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(YYColor.card)
                                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                            .matchedGeometryEffect(id: "pdfFitChip", in: fitChip)
                                    }
                                }
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                .animation(YYMotion.quick, value: model.fit)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text("纸色").font(.yy(size: 11, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Spacer()
                    Text("跟随外观").font(.yy(size: 11)).foregroundStyle(YYColor.t2)
                    YYSwitch(isOn: followAppearance, label: String(localized: "跟随外观"))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 6) {
                    ForEach(YYPaper.all) { p in
                        PaperTile(paper: p, texture: p.hasNoiseTexture ? .grain : .none, name: p.name, selected: choice == p.id) {
                            if let id = Paper(id: p.id) {
                                PaperAppearance.shared.pick(preset: id, in: appearance.settings) { appearance.update($0) }
                                model.night = p.isDark
                            }
                        }
                    }
                }
            }
            .opacity(einkOn ? 0.45 : 1)
            .disabled(einkOn)

            VStack(spacing: 0) {
                compactToggleRow(
                    title: String(localized: "自动切白边"),
                    detail: String(localized: "裁去页边空白，放大正文"),
                    isOn: $model.cropMargins
                )
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                compactToggleRow(
                    title: String(localized: "夜间反色"),
                    detail: String(localized: "跟随深色纸自动开启，也可单独切换"),
                    isOn: $model.night
                )
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                compactToggleRow(
                    title: String(localized: "底部朗读条"),
                    detail: String(localized: "移至底边唤出，关闭后不再浮现"),
                    isOn: Binding(get: { !capsuleHidden }, set: { capsuleHidden = !$0 })
                )
            }
            .padding(.horizontal, 12)
            .background(YYColor.inset.opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
        }
        .frame(width: 272)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    private func compactToggleRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(detail)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            YYSwitch(isOn: isOn, label: title)
        }
        .padding(.vertical, 8.5)
    }
}

// MARK: - Original PDF More Popover (Matches `MacReaderMorePopover` 280pt Style)

private struct MacPdfMorePopover: View {
    @Bindable var session: PdfReaderSession
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var immersive: Bool
    @Binding var capsuleHidden: Bool
    let openInfo: () -> Void
    let openListen: () -> Void
    let dismiss: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings
    @AppStorage(MacReaderBrightness.followKey) private var followSystem = true
    @AppStorage(MacReaderBrightness.valueKey) private var readerBrightness = 0.72
    @AppStorage(MacReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(EInk.key) private var einkOn = false
    @State private var timerOpen = false

    private var dark: Bool { scheme == .dark }
    private var cardBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#3A3C43") : Color(hex: "#FFFFFF")) }
    private var insetBg: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#27292E") : Color(hex: "#ECE8E0")) }
    private var lineColor: Color { einkOn ? YYColor.t1 : (dark ? Color.white.opacity(0.08) : Color.black.opacity(0.075)) }
    private var ink: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#EDEDEE") : Color(hex: "#262523")) }
    private var ink2: Color { einkOn ? YYColor.t2 : (dark ? Color(hex: "#9A9895") : Color(hex: "#736E67")) }
    private var ink3: Color { einkOn ? YYColor.t3 : (dark ? Color(hex: "#6E6E73") : Color(hex: "#9C968E")) }
    private var rowHover: Color { einkOn ? YYColor.inset : (dark ? Color.white.opacity(0.07) : Color.black.opacity(0.048)) }
    private var switchOnTrack: Color { einkOn ? YYColor.t1 : (dark ? Color(hex: "#E6E4DF") : Color(hex: "#3B3936")) }
    private var switchOnKnob: Color { einkOn ? YYColor.bg : (dark ? Color(hex: "#1C1D20") : Color(hex: "#FFFFFF")) }
    private var switchOffTrack: Color { einkOn ? YYColor.line : (dark ? Color(hex: "#3A3C44") : Color(hex: "#DBD6CC")) }

    var body: some View {
        Group {
            if timerOpen {
                ReaderTimerView(
                    player: session.pdf.player,
                    unit: String(localized: "页"),
                    chapterMinutesLeft: session.pdf.minutesLeftOnPage,
                    initialTab: .rest,
                    backTitle: String(localized: "更多"),
                    onBack: { withAnimation(YYMotion.layout) { timerOpen = false } }
                )
            } else {
                mainMenu
            }
        }
        .frame(width: timerOpen ? 304 : 280)
        .padding(12)
        .animation(YYMotion.layout, value: timerOpen)
    }

    private var mainMenu: some View {
        let isDark = appearance.resolvedPaper.isDark || session.pdf.night
        let timerActive = ReaderTimerSummary.isAnyActive(player: session.pdf.player)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) {
                if !einkOn {
                    HStack(spacing: 4) {
                        ForEach([(String(localized: "日间"), "sun.max", false), (String(localized: "夜间"), "moon", true)], id: \.2) { label, icon, wantDark in
                            let on = isDark == wantDark
                            Button {
                                if appearance.resolvedPaper.isDark != wantDark {
                                    PaperAppearance.shared.togglePolarity(in: appearance.settings) { appearance.update($0) }
                                }
                                session.pdf.night = wantDark
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: icon)
                                        .font(.yy(size: 12, weight: .medium))
                                        .foregroundStyle(on ? ink : ink2)
                                    Text(label)
                                        .font(.yy(size: 11.5, weight: .medium))
                                        .foregroundStyle(on ? ink : ink2)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background(on ? cardBg : .clear, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                                .shadow(color: on ? .black.opacity(0.09) : .clear, radius: 2, y: 1)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(insetBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                brightnessSection

                if !einkOn {
                    MacPopoverToggleRow(
                        icon: "eye",
                        title: String(localized: "护眼柔光"),
                        shortcut: nil,
                        isOn: eyeCare,
                        ink: ink,
                        ink2: ink2,
                        ink3: ink3,
                        hoverBg: rowHover,
                        onTrack: switchOnTrack,
                        onKnob: switchOnKnob,
                        offTrack: switchOffTrack
                    ) {
                        eyeCare.toggle()
                    }
                    .padding(.top, -2)
                }
            }
            .padding(.bottom, 8)

            divider

            VStack(spacing: 4) {
                MacPopoverActionRow(
                    icon: "timer",
                    iconColor: timerActive ? YYTint.standard.accent : ink2,
                    title: String(localized: "定时"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(ReaderTimerSummary.unifiedDetail(player: session.pdf.player, unit: String(localized: "页")))
                            .font(.yy(size: 11, weight: timerActive ? .semibold : .regular))
                            .foregroundStyle(timerActive ? YYTint.standard.accent : ink3)
                            .monospacedDigit()
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(ink3)
                    }
                } action: {
                    withAnimation(YYMotion.layout) { timerOpen = true }
                }

                MacPopoverToggleRow(
                    icon: "viewfinder",
                    title: String(localized: "沉浸阅读"),
                    shortcut: "⌃⌘F",
                    isOn: immersive,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    let next = !immersive
                    if next { dismiss() }
                    immersive = next
                }

                MacPopoverToggleRow(
                    icon: "rectangle.bottomthird.inset.filled",
                    title: String(localized: "底部朗读条"),
                    shortcut: nil,
                    isOn: !capsuleHidden,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hoverBg: rowHover,
                    onTrack: switchOnTrack,
                    onKnob: switchOnKnob,
                    offTrack: switchOffTrack
                ) {
                    capsuleHidden.toggle()
                }
            }
            .padding(.vertical, 6)

            divider

            VStack(spacing: 2) {
                NoteExportMenu(
                    sender: session.noteSender,
                    markdown: session.unifiedNotesMarkdown,
                    name: String(localized: "\(session.pdf.title) 笔记.md"),
                    books: { session.unifiedExportBook.map { [$0] } ?? [] },
                    book: session.shelfBookSummary,
                    fullWidth: true
                ) {
                    MacPopoverRowChrome(icon: "square.and.arrow.up", iconColor: ink2, title: String(localized: "导出笔记"), ink: ink, hoverBg: rowHover) {
                        HStack(spacing: 4) {
                            Text("MD · 分享")
                                .font(.yy(size: 11))
                                .foregroundStyle(ink3)
                            Image(systemName: "chevron.right")
                                .font(.yy(size: 9.5, weight: .semibold))
                                .foregroundStyle(ink3)
                        }
                    }
                    .frame(width: 280)
                }

                MacPopoverActionRow(
                    icon: "headphones",
                    iconColor: ink2,
                    title: String(localized: "朗读设置"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(ink3)
                } action: {
                    dismiss()
                    openListen()
                }

                MacPopoverActionRow(
                    icon: "info.circle",
                    iconColor: ink2,
                    title: String(localized: "书籍信息"),
                    ink: ink,
                    hoverBg: rowHover
                ) {
                    Text("PDF")
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(ink3)
                } action: {
                    dismiss()
                    openInfo()
                }
            }
            .padding(.top, 4)

            divider
                .padding(.top, 4)

            MacPopoverActionRow(
                icon: "slider.horizontal.3",
                iconColor: ink2,
                title: String(localized: "更多阅读设置"),
                ink: ink,
                hoverBg: rowHover
            ) {
                Text("⌘,")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(ink3)
            } action: {
                dismiss()
                UserDefaults.standard.set(SettingsPage.reading.rawValue, forKey: "settings.page")
                openSettings()
            }
            .padding(.top, 2)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(lineColor)
            .frame(height: 0.5)
            .padding(.horizontal, -2)
            .padding(.vertical, 2)
    }

    private var brightnessSection: some View {
        let clamped = min(max(readerBrightness, 0.35), 1.0)
        let displayFraction = followSystem ? 0.78 : clamped
        let pct = Int((clamped * 100).rounded())
        return VStack(spacing: 6) {
            HStack {
                Text("屏幕亮度")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(ink2)
                Spacer()
                Button {
                    followSystem.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text("跟随系统")
                            .font(.yy(size: 11, weight: .medium))
                            .foregroundStyle(followSystem ? ink : ink2)
                        MacMoreMiniSwitch(
                            isOn: followSystem,
                            onTrack: switchOnTrack,
                            onKnob: switchOnKnob,
                            offTrack: switchOffTrack
                        )
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            GeometryReader { g in
                let innerWidth = max(0, g.size.width - 4)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 13, style: .continuous).fill(insetBg)
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .fill(cardBg)
                        .opacity(followSystem ? 0.58 : 0.96)
                        .shadow(color: einkOn ? .clear : .black.opacity(0.06), radius: 2, y: 1)
                        .frame(width: max(20, innerWidth * displayFraction))
                        .padding(2)
                    HStack(spacing: 8) {
                        Image(systemName: "sun.max").font(.yy(size: 14, weight: .medium)).foregroundStyle(ink2)
                        Text(followSystem ? String(localized: "跟随系统") : "\(pct)%")
                            .font(.yy(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(ink)
                    }
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(lineColor, lineWidth: einkOn ? 1 : 0.5))
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.x / max(1, g.size.width), 0), 1)
                            if followSystem { followSystem = false }
                            readerBrightness = min(max(0.35 + ratio * 0.65, 0.35), 1.0)
                        }
                )
            }
            .frame(height: 40)
            .help("拖动微调阅读窗口柔光亮度")
        }
    }
}

// MARK: - Unified Side Panels

/// 目录 for Original PDF: upgraded with cover + segmented progress bar matching `TocPanel`.
private struct PdfToc: View {
    let model: PdfModel
    let library: Library
    let onOpenJump: () -> Void
    @State private var scrubbingFraction: Double?
    private let tint = YYTint.standard

    var body: some View {
        let book = library.books.first { $0.id == model.bookID }
        let displayFraction = scrubbingFraction ?? model.bookFraction
        let displayPct = Int((displayFraction * 100).rounded())
        let displayPage = scrubbingFraction.map { model.pageIndex(atFraction: $0) } ?? model.page
        let scrubbedID = scrubbingFraction.flatMap { model.chapter(atFraction: $0)?.id }
        let current = scrubbedID ?? model.chapter?.id

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    if let book {
                        BookCover(book: book).frame(width: 30)
                            .clipShape(.rect(cornerRadius: 3))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title)
                            .font(.yy(size: 14, weight: .bold))
                            .foregroundStyle(YYColor.t1)
                        Text([model.author, String(localized: "共 \(model.pageCount) 页")].compactMap { $0 }.joined(separator: " · "))
                            .font(.yy(size: 10.5))
                            .foregroundStyle(YYColor.t3)
                            .monospacedDigit()
                    }
                    .lineLimit(1)
                }
                .padding(.horizontal, 2)

                SegmentedBookProgressBar(
                    segments: model.progressSegments,
                    fraction: model.bookFraction,
                    originFraction: nil,
                    accent: tint.accent,
                    trackColor: YYColor.line,
                    surfaceColor: YYColor.bg,
                    previewText: { f in
                        let p = model.pageIndex(atFraction: f)
                        let title = model.chapter(atFraction: f)?.title ?? model.title
                        return (title, String(localized: "第 \(model.label(of: p)) 页 · \(Int((f * 100).rounded()))%"))
                    },
                    onScrubbingChanged: { scrubbingFraction = $0 },
                    onCommit: { f in
                        scrubbingFraction = nil
                        model.seek(toFraction: f)
                    }
                )
                .padding(.horizontal, 2)
                .padding(.top, 8)

                HStack(alignment: .firstTextBaseline) {
                    Button(action: onOpenJump) {
                        HStack(spacing: 4) {
                            Text(String(localized: "第 \(model.label(of: displayPage)) / \(max(1, model.pageCount)) 页"))
                                .foregroundStyle(YYColor.t1)
                            Text("·").foregroundStyle(YYColor.t3)
                            Text("\(displayPct)%")
                                .foregroundStyle(tint.accent)
                                .contentTransition(.numericText(value: Double(displayPct)))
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
                    Spacer()
                }
                .padding(.horizontal, 2)
                .padding(.top, 3)
            }

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            if model.chapters.isEmpty {
                VStack(spacing: 6) {
                    Text("这个 PDF 没有目录").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Text("可以用书内搜索找内容").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.chapters) { c in
                                row(c, current: c.id == current)
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .padding(.horizontal, -6)
                    .onChange(of: scrubbedID) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onAppear { if let id = model.chapter?.id { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private func row(_ c: PdfModel.Chapter, current: Bool) -> some View {
        Button { model.go(to: c.page) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(c.title)
                    .font(.yy(size: c.depth == 0 ? 12.5 : 12, weight: current ? .semibold : (c.depth == 0 ? .medium : .regular)))
                    .foregroundStyle(current ? YYColor.t1 : (c.depth == 0 ? YYColor.t1 : YYColor.t2))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(model.label(of: c.page)).font(.yy(size: 11)).foregroundStyle(YYColor.t3).monospacedDigit()
            }
            .padding(.leading, 8 + CGFloat(c.depth) * 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(current ? YYColor.inset : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(c.id)
    }
}

/// Unified Notes panel showing both Original PDF and Reflow highlights/thoughts for this book.
private struct PdfUnifiedNotesPanel: View {
    let session: PdfReaderSession
    let onEdit: (PdfReaderSession.UnifiedMark) -> Void
    let onShare: (PdfReaderSession.UnifiedMark) -> Void
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        let items = session.unifiedMarks
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("笔记").font(.yy(size: 14, weight: .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                if !items.isEmpty {
                    Text("\(items.count) 条划线").font(.yy(size: 11)).foregroundStyle(YYColor.t3).monospacedDigit()
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)

            if items.isEmpty {
                VStack(spacing: 6) {
                    Text("暂无划线").font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Text("选中文字，按 1–4 即可划线，右键还能写想法").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
                .frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, entry in
                                if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                row(entry).id(entry.id)
                            }
                        }
                        .padding(.horizontal, 12).padding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                    .onAppear {
                        if let here = items.first(where: { $0.pageIndex >= session.pdf.page }) {
                            proxy.scrollTo(here.id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: PdfReaderSession.UnifiedMark) -> some View {
        let here = !session.isReflow && entry.pageIndex == session.pdf.page
        let pageLabel = session.pdf.label(of: entry.pageIndex)
        let meta = here
            ? String(localized: "第 \(pageLabel) 页 · 这一页")
            : (entry.source == .reflow ? String(localized: "第 \(pageLabel) 页 · 文本重排") : String(localized: "第 \(pageLabel) 页"))
        return Button { session.jump(to: entry) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(meta)
                    .font(.yy(size: 10.5, weight: here ? .semibold : .regular))
                    .foregroundStyle(here ? tint.accent : YYColor.t3)
                MarkText(mark: entry.mark)
                    .font(YYUI.serif(13))
                    .foregroundStyle(YYColor.t1)
                    .lineSpacing(5)
                    .multilineTextAlignment(.leading)
                if let note = entry.mark.note, !note.isEmpty {
                    Text(note)
                        .font(.custom("Kaiti SC", size: 12.5).italic())
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.mark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…")) { onEdit(entry) }
            Menu("更改样式") {
                ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                    Button(style.name) { session.setStyle(style, for: entry) }
                }
            }
            Button("复制") { session.copy(entry) }
            Button("分享书摘…") { onShare(entry) }
            Button("从此处朗读") { session.readFrom(entry) }
            Divider()
            Button("删除划线", role: .destructive) { session.delete(entry) }
        }
    }
}

/// 书内搜索 results panel for Original PDF — mirrors `SearchPanel` in `MacReaderView`
/// (toolbar holds the search input; this floating card shows clean grouped results).
private struct PdfSearch: View {
    let model: PdfModel
    @Binding var picked: Int?
    private let tint = YYTint.standard

    private static func rowID(_ i: Int) -> String { "pdf-hit-\(i)" }

    private struct Group: Identifiable {
        let page: Int
        var id: String { "pdf-page-\(page)" }
        var hits: [(Int, PdfModel.Hit)]
    }

    private var groups: [Group] {
        var out: [Group] = []
        for (i, hit) in model.hits.enumerated() {
            if out.last?.page == hit.page {
                out[out.count - 1].hits.append((i, hit))
            } else {
                out.append(Group(page: hit.page, hits: [(i, hit)]))
            }
        }
        return out
    }

    var body: some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespaces)
        let capped = model.hits.count >= 300
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("搜索结果").font(.yy(size: 14, weight: .bold)).foregroundStyle(YYColor.t1)
                if !trimmed.isEmpty && !model.searching {
                    Text(capped
                         ? String(localized: "「\(model.query)」 · \(model.hits.count)+ 处")
                         : String(localized: "「\(model.query)」 · \(model.hits.count) 处"))
                        .font(.yy(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 2)

            if trimmed.isEmpty {
                emptyState(String(localized: "搜这本书"), String(localized: "在上面打字，回车或 ⌘G 下一处"))
            } else if model.searching {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else if model.hits.isEmpty {
                emptyState(String(localized: "未找到匹配内容"), String(localized: "请更换关键词重试"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { g, group in
                                let onThisPage = group.page == model.page
                                HStack(alignment: .firstTextBaseline) {
                                    Text("第 \(model.label(of: group.page)) 页")
                                        .font(.yy(size: 11, weight: .semibold))
                                        .foregroundStyle(YYColor.t1)
                                    Spacer()
                                    Text("\(group.hits.count) 处\(onThisPage ? String(localized: " · 这一页") : "")")
                                        .font(.yy(size: 10))
                                        .foregroundStyle(YYColor.t3)
                                }
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.top, g == 0 ? 0 : 12)
                                .padding(.bottom, 5)

                                ForEach(Array(group.hits.enumerated()), id: \.element.0) { k, pair in
                                    let quiet = k == 0 || picked == pair.0 || picked == group.hits[k - 1].0
                                    Rectangle().fill(quiet ? .clear : YYColor.line).frame(height: 0.5)
                                    row(pair.0, pair.1, first: k == 0).id(Self.rowID(pair.0))
                                }
                            }
                            if capped {
                                Text("仅显示前 \(300) 处，输入更长的词可缩小范围")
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
                    .onChange(of: picked) { _, i in
                        if let i {
                            withAnimation(YYMotion.standard) {
                                proxy.scrollTo(Self.rowID(i), anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private func emptyState(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t2)
            Text(detail).font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func row(_ i: Int, _ hit: PdfModel.Hit, first: Bool) -> some View {
        let now = picked == i
        var text = AttributedString(hit.before)
        var match = AttributedString(hit.match)
        match.foregroundColor = tint.accent
        match.font = YYUI.serif(12.5, .bold)
        var after = AttributedString(hit.after)
        if now {
            text.foregroundColor = tint.accent
            after.foregroundColor = tint.accent
        }
        text.append(match)
        text.append(after)
        return Button {
            picked = i
            model.go(to: hit.page, range: hit.range)
        } label: {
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

// MARK: - PDFKit Canvas

/// The original PDF pages rendered on the unified reader paper desk with comfortable margins.
private struct PdfPages: NSViewRepresentable {
    let model: PdfModel
    let accent: Color
    let deskColor: Color
    var onAskCompanion: ((String) -> Void)? = nil

    final class Coordinator: NSObject {
        let model: PdfModel
        let painter = MarkPainter()
        var placed = false
        var layout: PdfModel.Layout?
        var fit: PdfFit?
        var night: Bool?
        var deskColor: NSColor?
        var cropRevision = 0
        var reading: PdfModel.Reading?
        var observer: NSObjectProtocol?
        #if DEBUG
        var debugObserver: NSObjectProtocol?
        #endif

        init(model: PdfModel) { self.model = model }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    static func dismantleNSView(_ view: MarkingPDFView, coordinator: Coordinator) {
        coordinator.observer.map(NotificationCenter.default.removeObserver)
        coordinator.observer = nil
        #if DEBUG
        coordinator.debugObserver.map(NotificationCenter.default.removeObserver)
        coordinator.debugObserver = nil
        #endif
        MarkedPage.setNight(false, for: view.document)
    }

    private static var nightFilters: [CIFilter] {
        let soften = CIFilter(name: "CIColorMatrix", parameters: [
            // In linear light: paper about #1f1f21, ink about #dcd6cc.
            "inputRVector": CIVector(x: 0.70, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.66, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.58, w: 0),
            "inputBiasVector": CIVector(x: 0.013, y: 0.013, z: 0.015, w: 0),
        ])
        return [CIFilter(name: "CIColorInvert"), CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: Double.pi]), soften].compactMap { $0 }
    }

    func makeNSView(context: Context) -> MarkingPDFView {
        let view = MarkingPDFView()
        view.model = model
        view.painter = context.coordinator.painter
        view.onAskCompanion = onAskCompanion
        view.document = model.document
        view.displayDirection = .vertical
        view.pageShadowsEnabled = false
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 12, left: 24, bottom: 16, right: 24)
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = model.night
        view.configureScrollChrome()
        #if DEBUG
        context.coordinator.debugObserver = NotificationCenter.default.addObserver(forName: .init("debugPdfMenu"), object: nil, queue: .main) { [weak view] _ in
            MainActor.assumeIsolated { view?.debugMenus() }
        }
        #endif
        let model = model
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { note in
            let pdfView = note.object as? PDFView
            MainActor.assumeIsolated {
                guard let pdfView, let page = pdfView.currentPage, let doc = pdfView.document else { return }
                let index = doc.index(for: page)
                model.shown(index)
            }
        }
        return view
    }

    func updateNSView(_ view: MarkingPDFView, context: Context) {
        let c = context.coordinator
        view.onAskCompanion = onAskCompanion
        view.configureScrollChrome()
        c.painter.paint(model.marks, night: model.night, in: model, view: view)
        if c.layout != model.layout || c.fit != model.fit {
            let layoutChanged = c.layout != model.layout
            let anchorPage = view.currentPage ?? model.document?.page(at: model.page)
            c.fit = model.fit
            c.layout = model.layout
            switch model.layout {
            case .scroll:
                view.displayMode = .singlePageContinuous
                view.displayDirection = .vertical
            case .single:
                view.displayMode = .singlePage
                view.displayDirection = .horizontal
            case .double:
                view.displayMode = .twoUp
                view.displayDirection = .horizontal
                view.displaysAsBook = true
            }
            view.fitted = true
            if layoutChanged, c.placed, let anchorPage {
                view.go(to: anchorPage)
            }
        }
        let resolvedDesk = NSColor(deskColor)
        if c.night != model.night || c.deskColor != resolvedDesk {
            let nightChanged = c.night != model.night
            c.night = model.night
            c.deskColor = resolvedDesk
            if nightChanged {
                c.painter.refresh(view, night: model.night)
            }
            // Under CIColorInvert, light background inverts to warm charcoal matching dark paper.
            view.backgroundColor = model.night ? NSColor(white: 0.989, alpha: 1) : resolvedDesk
            view.layerUsesCoreImageFilters = model.night
            view.contentFilters = model.night ? Self.nightFilters : []
        }
        if c.cropRevision != model.cropRevision {
            c.cropRevision = model.cropRevision
            let curPage = view.currentPage ?? model.document?.page(at: model.page)
            view.layoutDocumentView()
            view.configureScrollChrome()
            view.fitted = true
            if let curPage { view.go(to: curPage) }
        }
        if !c.placed, let page = model.document?.page(at: model.page) {
            c.placed = true
            let startPage = model.page
            Task {
                if startPage == 0, let doc = view.documentView {
                    doc.scrollToVisible(NSRect(x: doc.bounds.midX, y: doc.isFlipped ? doc.bounds.minY : doc.bounds.maxY - 1, width: 1, height: 1))
                } else {
                    view.go(to: page)
                }
            }
        }
        if c.reading != model.reading {
            c.reading = model.reading
            if let r = model.reading, r.range.length > 0, let page = model.document?.page(at: r.page), let line = page.selection(for: r.range) {
                line.color = NSColor(accent).withAlphaComponent(0.22)
                view.highlightedSelections = [line]
            } else {
                view.highlightedSelections = nil
            }
        }
        if let target = model.target, let page = model.document?.page(at: target.page) {
            let range = target.range
            let turnDir = target.turnDirection
            let model = model
            Task {
                model.target = nil
                if let range, range.length > 0, let selection = page.selection(for: range) {
                    selection.color = .findHighlightColor
                    view.highlightedSelections = [selection]
                    view.go(to: selection)
                } else {
                    if model.reading == nil { view.highlightedSelections = nil }
                    if turnDir != 0 && model.layout.isPaged {
                        view.turnAnimated(to: page, forward: turnDir > 0)
                    } else {
                        view.go(to: page)
                    }
                }
            }
        }
    }
}

/// The pages, with 1–4 to highlight the selection, right-click marking (plus 问书伴), and
/// horizontal paging (trackpad swipe, mouse wheel, edge clicks, and keyboard) in paged layouts.
final class MarkingPDFView: PDFView {
    var model: PdfModel?
    var painter: MarkPainter?
    var onAskCompanion: ((String) -> Void)?

    private var swipeAccumX: CGFloat = 0
    private var swipeFired = false
    private var lastWheelTurnAt: CFTimeInterval = 0
    private var mouseDownPoint: CGPoint?
    private var hadSelectionOnMouseDown = false
    private var handledClickOnMouseDown = false

    var fitted = true { didSet { if fitted { fitPage(model?.fit ?? .page) } } }

    /// Strip AppKit's persistent scrollbar gutters so the PDF paper flows cleanly into the
    /// floating right panel and bottom edge, matching `MacReaderView` / `AudiobookScreen`.
    /// Wheel, trackpad scrolling/panning, and keyboard navigation all remain active.
    func configureScrollChrome() {
        guard let scrollView = documentView?.enclosingScrollView
            ?? subviews.compactMap({ $0 as? NSScrollView }).first
        else { return }
        if scrollView.borderType != .noBorder { scrollView.borderType = .noBorder }
        if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
        if !scrollView.autohidesScrollers { scrollView.autohidesScrollers = true }
        if scrollView.hasVerticalScroller { scrollView.hasVerticalScroller = false }
        if scrollView.hasHorizontalScroller { scrollView.hasHorizontalScroller = false }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureScrollChrome()
    }

    override func layout() {
        super.layout()
        configureScrollChrome()
        if fitted { fitPage(model?.fit ?? .page) }
    }

    override func magnify(with event: NSEvent) {
        fitted = false
        super.magnify(with: event)
    }

    override func zoomIn(_ sender: Any?) {
        fitted = false
        super.zoomIn(sender)
    }

    override func zoomOut(_ sender: Any?) {
        fitted = false
        super.zoomOut(sender)
    }

    private var scrollMetrics: (canScrollX: Bool, canScrollY: Bool, atLeft: Bool, atRight: Bool) {
        guard let docView = documentView, let scrollView = docView.enclosingScrollView else {
            return (false, false, true, true)
        }
        let docBounds = docView.bounds
        let visRect = scrollView.contentView.documentVisibleRect
        let canScrollX = docBounds.width > visRect.width + 2
        let canScrollY = docBounds.height > visRect.height + 2
        let atLeft = visRect.minX <= docBounds.minX + 2
        let atRight = visRect.maxX >= docBounds.maxX - 2
        return (canScrollX, canScrollY, atLeft, atRight)
    }

    func turnAnimated(to page: PDFPage, forward: Bool) {
        if !YYMotion.reduce, let clipView = documentView?.enclosingScrollView?.contentView {
            clipView.wantsLayer = true
            let transition = CATransition()
            transition.type = .push
            transition.subtype = forward ? .fromRight : .fromLeft
            transition.duration = 0.2
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clipView.layer?.add(transition, forKey: "pdfPageTurn")
        }
        go(to: page)
    }

    private func performManualTurn(forward: Bool) {
        guard let model, let doc = document, doc.pageCount > 0 else { return }
        let curIdx = currentPage.map(doc.index(for:)) ?? model.page
        let nextIdx = PdfPaging.stepPage(from: curIdx, forward: forward, twoUp: model.layout == .double, pageCount: doc.pageCount)
        guard nextIdx != curIdx, let nextPage = doc.page(at: nextIdx) else { return }
        turnAnimated(to: nextPage, forward: forward)
        PageTurnSound.shared.play()
    }

    override func scrollWheel(with event: NSEvent) {
        if model?.layout.isPaged == true,
           event.modifierFlags.intersection([.command, .control]).isEmpty {
            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
                if !event.momentumPhase.isEmpty {
                    if swipeFired || (!scrollMetrics.canScrollX && abs(dx) > abs(dy)) { return }
                    super.scrollWheel(with: event)
                    return
                }
                if event.phase == .began {
                    swipeAccumX = 0
                    swipeFired = false
                } else if event.phase == .changed {
                    if abs(dx) > abs(dy) * 1.2 {
                        let m = scrollMetrics
                        let allowTurn = !m.canScrollX || (dx < 0 && m.atRight) || (dx > 0 && m.atLeft)
                        if allowTurn {
                            if !swipeFired {
                                swipeAccumX += dx
                                if abs(swipeAccumX) >= 44 {
                                    swipeFired = true
                                    performManualTurn(forward: swipeAccumX < 0)
                                }
                            }
                            if !m.canScrollX { return }
                        }
                    }
                } else if event.phase == .ended || event.phase == .cancelled {
                    swipeAccumX = 0
                    swipeFired = false
                }
                super.scrollWheel(with: event)
                return
            }

            let m = scrollMetrics
            let now = CACurrentMediaTime()
            if abs(dx) > abs(dy), abs(dx) > 0,
               (!m.canScrollX || (dx < 0 && m.atRight) || (dx > 0 && m.atLeft)) {
                if now - lastWheelTurnAt >= 0.22 {
                    lastWheelTurnAt = now
                    performManualTurn(forward: dx < 0)
                }
                return
            }
            if abs(dy) > 0, !m.canScrollY {
                if now - lastWheelTurnAt >= 0.22 {
                    lastWheelTurnAt = now
                    performManualTurn(forward: dy < 0)
                }
                return
            }
        }
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard model?.layout.isPaged == true,
              event.clickCount == 1,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            mouseDownPoint = nil
            handledClickOnMouseDown = false
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        hadSelectionOnMouseDown = (chosen != nil)
        handledClickOnMouseDown = false
        super.mouseDown(with: event)
        if let endEvent = window?.currentEvent, endEvent.type == .leftMouseUp {
            handledClickOnMouseDown = true
            let upPoint = convert(endEvent.locationInWindow, from: nil)
            handlePagedClickIfEligible(upPoint: upPoint)
            mouseDownPoint = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if !handledClickOnMouseDown {
            let upPoint = convert(event.locationInWindow, from: nil)
            handlePagedClickIfEligible(upPoint: upPoint)
        }
        mouseDownPoint = nil
        handledClickOnMouseDown = false
    }

    private func handlePagedClickIfEligible(upPoint: CGPoint) {
        guard let model, model.layout.isPaged,
              let downPoint = mouseDownPoint,
              !hadSelectionOnMouseDown,
              chosen == nil else { return }
        guard hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y) < 5 else { return }
        if let page = page(for: upPoint, nearest: false) {
            let pagePt = convert(upPoint, to: page)
            if painter?.mark(at: pagePt, on: page) != nil { return }
            if let ann = page.annotation(at: pagePt),
               ann.action != nil || ann.url != nil || ann.destination != nil {
                return
            }
        }
        switch PdfPaging.desktopTapAction(x: upPoint.x, width: bounds.width, swapHorizontal: PageTurnPrefs.tapSwap) {
        case .prev: performManualTurn(forward: false)
        case .next: performManualTurn(forward: true)
        case .menu: break
        }
    }

    override func keyDown(with event: NSEvent) {
        let keys = event.charactersIgnoringModifiers ?? ""
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let n = Int(keys), (1...4).contains(n), let selection = chosen, let model {
            model.mark(selection, style: MarkStyle.colours[n - 1])
            clearSelection()
            return
        }
        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           ShortcutStore.shared.matches(event, actionID: "toggle_play"),
           let model {
            model.togglePlay()
            return
        }
        if model?.layout.isPaged == true {
            let store = ShortcutStore.shared
            if store.matches(event, actionID: "prev_page") {
                performManualTurn(forward: false)
                return
            }
            if store.matches(event, actionID: "next_page") {
                performManualTurn(forward: true)
                return
            }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                switch event.keyCode {
                case 116:
                    performManualTurn(forward: false)
                    return
                case 121:
                    performManualTurn(forward: true)
                    return
                case 126 where !scrollMetrics.canScrollY:
                    performManualTurn(forward: false)
                    return
                case 125 where !scrollMetrics.canScrollY:
                    performManualTurn(forward: true)
                    return
                default:
                    break
                }
            }
        }
        super.keyDown(with: event)
    }

    private var chosen: PDFSelection? {
        guard let s = currentSelection, let text = s.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let standard = super.menu(for: event)
        guard let model else { return standard }
        let point = convert(event.locationInWindow, from: nil)
        var items: [NSMenuItem] = []
        if let page = page(for: point, nearest: false),
           let id = painter?.mark(at: convert(point, to: page), on: page),
           let mark = model.marks.first(where: { $0.id == id }) {
            items = markItems(mark, model)
        } else if let selection = chosen {
            items = selectionItems(selection, model)
        }
        guard !items.isEmpty else { return standard }
        let menu = NSMenu()
        items.forEach(menu.addItem)
        let rest = standard?.items ?? []
        if !rest.isEmpty {
            menu.addItem(.separator())
            for item in rest {
                standard?.removeItem(item)
                menu.addItem(item)
            }
        }
        return menu
    }

    #if DEBUG
    func debugMenus() {
        guard let model, let mark = model.marks.first, let piece = model.selections(of: mark).first?.selectionsByLine().first,
              let page = piece.pages.first, let window else { return }
        let r = piece.bounds(for: page)
        let inView = convert(CGPoint(x: r.midX, y: r.midY), from: page)
        let at = convert(inView, to: nil)
        func dump(_ title: String) {
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            let items = menu(for: event)?.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.submenu.map { " ▸ " + $0.items.map(\.title).joined(separator: "/") } ?? "") } ?? []
            NSLog("debugPdfMenu %@: %@", title, items.joined(separator: " | "))
        }
        dump("mark")
        if let words = page.selection(for: NSRange(location: 0, length: 4)) { currentSelection = words }
        let saved = painter
        painter = nil
        dump("selection")
        painter = saved
        clearSelection()
    }
    #endif

    private func selectionItems(_ selection: PDFSelection, _ model: PdfModel) -> [NSMenuItem] {
        var items: [NSMenuItem] = [
            MenuAction(String(localized: "划线"), symbol: "highlighter") { [weak self] in
                model.mark(selection)
                self?.clearSelection()
            },
            styles(current: nil) { [weak self] style in
                model.mark(selection, style: style)
                self?.clearSelection()
            },
            MenuAction(String(localized: "写想法…"), symbol: "pencil") { [weak self] in
                model.writeNote(on: selection)
                self?.clearSelection()
            },
            MenuAction(String(localized: "从此处朗读"), symbol: "speaker.wave.2") { [weak self] in
                if let at = model.sentence(at: selection) { model.read(from: at.page, sentence: at.sentence) }
                self?.clearSelection()
            },
        ]
        if let onAskCompanion, let span = model.span(of: selection) {
            items.append(MenuAction(String(localized: "问书伴"), symbol: "sparkle") { [weak self] in
                onAskCompanion(span.text)
                self?.clearSelection()
            })
        }
        return items
    }

    private func markItems(_ mark: Mark, _ model: PdfModel) -> [NSMenuItem] {
        let delete = MenuAction(String(localized: "删除划线"), symbol: "trash") { model.deleteMark(mark) }
        delete.attributedTitle = NSAttributedString(string: String(localized: "删除划线"), attributes: [.foregroundColor: NSColor.systemRed])
        var items: [NSMenuItem] = [
            MenuAction(mark.note == nil ? String(localized: "写想法…") : String(localized: "编辑想法…"), symbol: "pencil") { model.writing = mark },
            styles(current: mark.style) { model.setStyle($0, of: mark) },
            MenuAction(String(localized: "复制"), symbol: "doc.on.doc") { model.copy(mark.text) },
            MenuAction(String(localized: "从此处朗读"), symbol: "speaker.wave.2") {
                let p = Int(mark.start.sentence)
                let i = model.sentences(on: p).lastIndex { $0.start <= mark.start.offset } ?? 0
                model.read(from: p, sentence: i)
            },
        ]
        if let onAskCompanion {
            items.append(MenuAction(String(localized: "问书伴"), symbol: "sparkle") { onAskCompanion(mark.text) })
        }
        items.append(.separator())
        items.append(delete)
        return items
    }

    private func styles(current: MarkStyle?, pick: @escaping (MarkStyle) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: current == nil ? String(localized: "划线样式") : String(localized: "更改样式"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "drop.halffull", accessibilityDescription: nil)
        let menu = NSMenu()
        for (i, style) in (MarkStyle.colours + MarkStyle.lines).enumerated() {
            let choice = MenuAction(style.name, symbol: nil) { pick(style) }
            if i < 4, current == nil { choice.keyEquivalent = "\(i + 1)"; choice.keyEquivalentModifierMask = [] }
            choice.state = style == (current ?? model?.lastStyle) ? .on : .off
            menu.addItem(choice)
        }
        item.submenu = menu
        return item
    }
}

private func MenuAction(_ title: String, symbol: String?, _ work: @escaping () -> Void) -> NSMenuItem {
    let runner = MenuRunner(work)
    let item = NSMenuItem(title: title, action: #selector(MenuRunner.run), keyEquivalent: "")
    item.target = runner
    item.representedObject = runner
    if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
}

private final class MenuRunner: NSObject {
    private let work: () -> Void
    init(_ work: @escaping () -> Void) { self.work = work }
    @objc func run() { work() }
}
#endif

/// Shared preference and visibility rules for the macOS PDF reader's floating bottom capsule.
enum MacPdfCapsulePrefs {
    nonisolated static let hiddenKey = "pdf.capsuleHidden"

    nonisolated static func shouldHide(
        hidden: Bool,
        pinned: Bool,
        peeking: Bool,
        listenPopoverOpen: Bool
    ) -> Bool {
        if hidden { return true }
        return MacReaderCapsulePrefs.shouldHide(
            pinned: pinned,
            peeking: peeking,
            listenPopoverOpen: listenPopoverOpen,
            listenOnly: false,
            capsuleModeActive: false,
            hasAlert: false,
            stepGuideOpen: false
        )
    }
}
