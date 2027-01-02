#if os(iOS)
import PDFKit
import QuartzCore
import SwiftUI
import UIKit
import YuyueCore

/// Unified PDF reader on iOS sharing the exact floating glass chrome of `PhoneReaderChrome`:
/// - Top floating glass bar (`<`, clickable title + progress jump, right tool capsule with fixed
///   `文本重排` toggle, search, and `更多`)
/// - Bottom floating `PhoneReaderCapsule` (`目录`, listening pill, `‹ ▶ ›`, `Aa`) + quiet footer
/// - Swappable center stage between original `PDFKit` pages and reflowable `ReaderPager` text
struct PhonePdfView: View {
    @Bindable var session: PdfReaderSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var appearance: ReaderMediaAppearance
    @State private var chromeShown = true
    @State private var chromeActivity = 0
    @State private var lockLandscape = false
    @State private var progressJumpShown = false
    @State private var progressJumpEditing = false
    @State private var tocShown = false
    @State private var tocInitialTab = 0
    @State private var searchShown = false
    @State private var layoutShown = false
    @State private var listenShown = false
    @State private var moreShown = false
    @State private var companionShown = false
    @State private var infoShown = false
    @State private var immersiveShown = false
    @State private var timerDirectShown = false
    @State private var toolbarSettingsShown = false
    @State private var translateSettingsShown = false
    @State private var castShown = false
    @State private var theatreShown = false
    @State private var chapterExportShown = false
    @State private var hitsShown = false
    @State private var pendingMoreAction: (() -> Void)?
    @State private var spacingOriginal: ReaderSettings?
    @State private var pendingSpacingOriginal: ReaderSettings?
    @State private var spacingFocused = false
    @State private var reopenTypeset = false
    @State private var playerTucked = false
    @State private var playerTuckOnRight = true
    @State private var immersive = false
    @State private var selection: PDFSelection?
    @State private var tappedMark: Mark?
    @State private var editingUnifiedMark: PdfReaderSession.UnifiedMark?
    @State private var exportedNotesURL: URL?
    @State private var clearSelectionToken = 0
    @FocusState private var searchTyping: Bool
    @Namespace private var listenTuck

    @AppStorage(ImmersivePrefs.statusKey) private var hidesStatusBar = true
    @AppStorage(ImmersivePrefs.footerKey) private var hidesFooter = false
    @AppStorage(ReaderFooterMode.storageKey) private var footerModeRaw = ReaderFooterMode.bookPage.rawValue
    @AppStorage(ReaderBrightness.followKey) private var brightnessFollow = true
    @AppStorage(ReaderBrightness.valueKey) private var readerBrightness = 0.6
    @AppStorage(ReaderBrightness.eyeCareKey) private var eyeCare = false
    @State private var savedSystemBrightness: CGFloat?

    init(session: PdfReaderSession) {
        self.session = session
        _appearance = State(initialValue: ReaderMediaAppearance(core: session.library.core))
    }

    private var pdf: PdfModel { session.pdf }
    private var reflow: ReaderModel? { session.reflow }
    private var isReflow: Bool { session.isReflow }

    private var paper: YYPaper {
        if isReflow, let reflow {
            return reflow.paperTokens
        }
        if pdf.night, !appearance.paper.isDark, !appearance.paper.isEink {
            return YYPaper.dark
        }
        return appearance.paper
    }

    private var paperAccent: Color {
        ReaderMediaPalette.accent(for: paper, tint: .standard)
    }

    private var activeToast: Library.Toast? {
        if isReflow, let t = reflow?.toast { return t }
        return pdf.toast
    }

    private var chromeBusy: Bool {
        progressJumpShown || tocShown || searchShown || layoutShown || listenShown || moreShown
            || companionShown || infoShown || immersiveShown || timerDirectShown
            || toolbarSettingsShown || translateSettingsShown || castShown || theatreShown
            || chapterExportShown || hitsShown || spacingOriginal != nil || pendingSpacingOriginal != nil
            || (reflow?.settingsShown == true) || (reflow?.rulesShown == true)
            || (reflow?.colorRulesShown == true) || (reflow?.quickColorSelection != nil)
            || (reflow?.openImage != nil) || (reflow?.lookup != nil)
    }

    private static var barMotion: Animation {
        YYMotion.reduce ? .easeOut(duration: 0.14) : .spring(duration: YYDuration.standard, bounce: 0)
    }
    private static var tuckMotion: Animation {
        YYMotion.reduce ? .easeOut(duration: 0.16) : .spring(duration: YYDuration.layout, bounce: 0.06)
    }
    private static func slide(_ edge: Edge) -> AnyTransition { YYMotion.slideTransition(edge: edge) }

    private struct AutoHideKey: Equatable {
        let shown: Bool
        let busy: Bool
        let immersive: Bool
        let activity: Int
    }

    var body: some View {
        applyReflowSheets(
            to: applySecondarySheets(
                to: applyPrimarySheets(
                    to: applyObservers(
                        to: applyOverlays(to: stageContent)
                    )
                )
            )
        )
    }

    private var stageContent: some View {
        ZStack {
            if isReflow, let reflow {
                PhoneReflowStage(model: reflow) {
                    companionShown = true
                }
                .transition(.opacity)
            } else {
                PdfPhonePages(
                    model: pdf,
                    deskColor: paper.bg,
                    lockLandscape: $lockLandscape,
                    clear: clearSelectionToken,
                    selected: { selection = $0 },
                    tappedMark: { tappedMark = $0 }
                ) {
                    withAnimation(Self.barMotion) {
                        chromeShown.toggle()
                        if chromeShown { chromeActivity &+= 1 }
                    }
                }
                .ignoresSafeArea(edges: hidesStatusBar ? .vertical : .bottom)
                .transition(.opacity)
            }
        }
        .animation(YYMotion.standard, value: isReflow)
        .background(paper.bg.ignoresSafeArea())
        .foregroundStyle(paper.ink)
        .buttonStyle(.plain)
    }

    private func applyOverlays<V: View>(to content: V) -> some View {
        content
            .overlay {
                if eyeCare, !paper.isEink {
                    Color(hex: "#F5A63B")
                        .opacity(paper.isDark ? 0.08 : 0.12)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(YYMotion.standard, value: eyeCare)
            .overlay { chromeOverlay }
            .overlay { progressJumpOverlay }
            .overlay { spacingOverlay }
            .overlay(alignment: .bottom) {
                if !isReflow, let selection {
                    selectionBar(selection)
                        .padding(.bottom, chromeShown ? 76 : 24)
                }
            }
            .animation(YYMotion.standard, value: selection != nil)
            .overlay(alignment: .top) { toastAndElsewhereOverlay }
            .yyToastMotion(value: activeToast?.id)
            .confirmationDialog(
                tappedMark.map { "「\($0.text.prefix(24))」" } ?? "",
                isPresented: Binding(get: { tappedMark != nil }, set: { if !$0 { tappedMark = nil } }),
                titleVisibility: .visible
            ) {
                if let mark = tappedMark {
                    Button(mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")) { pdf.writing = mark }
                    ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                        if style != mark.style { Button("换成\(style.name)") { pdf.setStyle(style, of: mark) } }
                    }
                    Button("问书伴") {
                        companionShown = true
                        session.ensureReflowForCompanion(quote: mark.text)
                    }
                    Button("复制") { pdf.copy(mark.text) }
                    Button("删除划线", role: .destructive) { pdf.deleteMark(mark) }
                }
            }
            .statusBarHidden(chromeShown ? false : (immersive || hidesStatusBar))
            .persistentSystemOverlays((chromeShown || !immersive) ? .automatic : .hidden)
            .preferredColorScheme(paper.isDark ? .dark : .light)
    }

    private var toastAndElsewhereOverlay: some View {
        VStack(spacing: 8) {
            if let toast = activeToast {
                UndoToast(
                    toast: toast,
                    undo: {
                        if isReflow, reflow?.toast != nil { reflow?.undoToast() } else { pdf.undoToast() }
                    },
                    dismiss: {
                        if isReflow, reflow?.toast != nil { reflow?.toast = nil } else { pdf.toast = nil }
                    }
                )
                .transition(UndoToast.transition)
                .id(toast.id)
            }
            if !isReflow, let e = pdf.elsewhere {
                ElsewhereCard(elsewhere: e, tint: .standard, stay: { pdf.elsewhere = nil }, jump: { pdf.jumpElsewhere() })
                    .transition(Self.slide(.top))
            } else if isReflow, let reflow, let e = reflow.elsewhere {
                ElsewhereCard(elsewhere: e, tint: .standard, stay: { reflow.elsewhere = nil }, jump: { reflow.jumpElsewhere() })
                    .transition(Self.slide(.top))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, chromeShown || (isReflow && searchShown) ? 56 : 8)
        .animation(Self.barMotion, value: chromeShown)
    }

    private func applyObservers<V: View>(to content: V) -> some View {
        content
            .onAppear {
                if !pdf.hasSavedNightPreference, pdf.night != appearance.paper.isDark {
                    pdf.night = appearance.paper.isDark
                }
                applyBrightness()
            }
            .onDisappear { restoreSystemBrightness() }
            .onChange(of: brightnessFollow) { _, _ in applyBrightness() }
            .onChange(of: readerBrightness) { _, _ in applyBrightness() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { applyBrightness() } else { restoreSystemBrightness() }
            }
            .onChange(of: appearance.paper.isDark) { _, isDark in
                if pdf.night != isDark { pdf.night = isDark }
            }
            .onChange(of: reflow?.chromeShown) { _, shown in
                if let shown, isReflow, shown != chromeShown {
                    withAnimation(Self.barMotion) {
                        chromeShown = shown
                        if shown { chromeActivity &+= 1 }
                    }
                }
            }
            .onChange(of: chromeShown) { _, shown in
                if isReflow, let reflow, reflow.chromeShown != shown {
                    reflow.chromeShown = shown
                }
                if shown { reflow?.dismissCards() }
            }
            .onChange(of: reflow?.panel) { _, p in
                if p == .companion {
                    reflow?.panel = nil
                    companionShown = true
                }
            }
            .onChange(of: reflow?.tocShown) { _, shown in
                if let shown, shown {
                    tocInitialTab = reflow?.tocInitialTab ?? 0
                    reflow?.tocShown = false
                    tocShown = true
                }
            }
            .onChange(of: session.mode) { _, nextMode in
                selection = nil
                tappedMark = nil
                progressJumpShown = false
                moreShown = false
                if nextMode == .reflow, let reflow {
                    reflow.chromeShown = chromeShown
                }
            }
            .onChange(of: pdf.page) { _, _ in
                if !isReflow, companionShown { session.syncReflowAnchorToCurrentPdfPage() }
            }
            .task(id: AutoHideKey(shown: chromeShown, busy: chromeBusy, immersive: immersive, activity: chromeActivity)) {
                guard chromeShown, !chromeBusy else { return }
                try? await Task.sleep(for: .seconds(immersive ? 4 : 5))
                if !Task.isCancelled, chromeShown, !chromeBusy {
                    withAnimation(Self.barMotion) { chromeShown = false }
                }
            }
    }

    private func applyPrimarySheets<V: View>(to content: V) -> some View {
        content
            .sheet(item: Binding(get: { pdf.writing }, set: { pdf.writing = $0 })) { mark in
                PhoneThoughtSheet(mark: mark, onCopy: { pdf.copy($0) }, onStyleChange: { pdf.setStyle($0, of: mark) }) { text in
                    pdf.setNote(text, of: mark)
                    pdf.writing = nil
                } cancel: {
                    pdf.writing = nil
                }
            }
            .sheet(item: $editingUnifiedMark) { entry in
                PhoneThoughtSheet(
                    mark: entry.mark,
                    onCopy: { _ in session.copy(entry) },
                    onStyleChange: { session.setStyle($0, for: entry) }
                ) { text in
                    session.setNote(text, for: entry)
                    editingUnifiedMark = nil
                } cancel: {
                    editingUnifiedMark = nil
                }
            }
            .sheet(isPresented: $tocShown) {
                if isReflow, let reflow {
                    TocList(model: reflow, initialTab: tocInitialTab)
                        .presentationDetents([.large])
                } else {
                    PhonePdfToc(
                        session: session,
                        initialTab: tocInitialTab == 2 ? 1 : 0,
                        onEditThought: { entry in
                            tocShown = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                editingUnifiedMark = entry
                            }
                        }
                    ) { tocShown = false }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: Binding(get: { !isReflow && searchShown }, set: { if !$0 { searchShown = false } })) {
                PhonePdfSearch(model: pdf) { searchShown = false }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $layoutShown, onDismiss: {
                if let original = pendingSpacingOriginal {
                    pendingSpacingOriginal = nil
                    withAnimation(Self.barMotion) { spacingOriginal = original }
                } else if reflow?.rulesFromSettings == true {
                    reflow?.rulesShown = true
                }
            }) {
                PhonePdfTypesetSheet(
                    session: session,
                    appearance: appearance,
                    lockLandscape: $lockLandscape,
                    openSpacing: { reflow in
                        pendingSpacingOriginal = reflow.settings
                        layoutShown = false
                    }
                )
            }
            .sheet(isPresented: $listenShown) { listenSheetBody }
            .sheet(isPresented: $moreShown, onDismiss: {
                if let action = pendingMoreAction {
                    pendingMoreAction = nil
                    action()
                }
            }) { moreSheetBody }
    }

    private func applySecondarySheets<V: View>(to content: V) -> some View {
        content
            .sheet(isPresented: $companionShown) {
                companionSheet
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(isPresented: $infoShown) {
                if let book = session.library.books.first(where: { $0.id == session.bookID }) {
                    NavigationStack {
                        PhoneBookInfo(library: session.library, book: book)
                    }
                }
            }
            .sheet(isPresented: $immersiveShown) {
                PhoneImmersiveSheet(model: reflow)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $timerDirectShown) {
                ScrollView {
                    ReaderTimerView(
                        player: session.activePlayer,
                        unit: isReflow ? String(localized: "章") : String(localized: "页"),
                        chapterMinutesLeft: isReflow ? (reflow?.chapterMinutesLeft ?? 1) : pdf.minutesLeftOnPage,
                        initialTab: ReaderTimerSummary.defaultTabForDirectOpen(player: session.activePlayer)
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .padding(.bottom, 18)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.card)
            }
            .sheet(isPresented: $toolbarSettingsShown) {
                PhoneReaderToolbarSheet(previewPaper: paper)
            }
            .sheet(isPresented: $translateSettingsShown) {
                NavigationStack {
                    PhoneTranslateSettings(core: session.library.core)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { translateSettingsShown = false }
                            }
                        }
                }
                .preferredColorScheme(nil)
            }
            .sheet(isPresented: Binding(get: { reflow?.askingFinished == true }, set: { if !$0 { reflow?.askingFinished = false } })) {
                FinishedSheet(library: session.library, bookID: session.bookID) {
                    reflow?.askingFinished = false
                }
                .presentationDetents([.height(380)])
                .presentationBackground(YYColor.bg)
            }
            .sheet(item: Binding(
                get: { exportedNotesURL.map(ExportedFileItem.init) },
                set: { if $0 == nil { exportedNotesURL = nil } }
            )) { item in
                ActivitySheet(items: [item.url])
            }
    }

    private func applyReflowSheets<V: View>(to content: V) -> some View {
        content
            .sheet(isPresented: $castShown) {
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
                        onClose: { castShown = false }
                    )
                }
            }
            .sheet(isPresented: $theatreShown) {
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
                        onJumpToProse: { s, sent in reflow.jumpToSectionSentence(section: s, sentence: sent) },
                        onClose: { theatreShown = false }
                    )
                }
            }
            .sheet(isPresented: $chapterExportShown) {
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
                        onClose: { chapterExportShown = false }
                    )
                    .paperWindow()
                }
            }
            .sheet(isPresented: $hitsShown) { hitsSheetBody }
            .sheet(isPresented: Binding(get: { reflow?.rulesShown == true }, set: { if !$0 { reflow?.rulesShown = false } }), onDismiss: {
                reflow?.rulesFromSettings = false
                if reopenTypeset {
                    reopenTypeset = false
                    layoutShown = true
                }
            }) {
                if let reflow {
                    ReplaceRulesView(
                        core: reflow.core,
                        bookID: reflow.bookID,
                        bookTitle: pdf.title,
                        back: reflow.rulesFromSettings ? {
                            reopenTypeset = true
                            reflow.rulesShown = false
                        } : nil,
                        done: { reflow.rulesShown = false }
                    )
                    .presentationDetents([.large])
                }
            }
            .sheet(item: Binding(get: { reflow?.quickColorSelection }, set: { reflow?.quickColorSelection = $0 }), onDismiss: {
                if reflow?.pendingColorRuleDraft != nil { reflow?.colorRulesShown = true }
            }) { picked in
                if let reflow {
                    SelectionColorRuleSheet(
                        core: reflow.core,
                        bookID: reflow.bookID,
                        bookTitle: pdf.title,
                        rawText: picked.text,
                        onApplied: { toast in reflow.show(toast) },
                        onOpenFullEditor: { draft in
                            reflow.pendingColorRuleDraft = draft
                            reflow.quickColorSelection = nil
                        },
                        done: { reflow.quickColorSelection = nil }
                    )
                }
            }
            .sheet(isPresented: Binding(get: { reflow?.colorRulesShown == true }, set: { if !$0 { reflow?.colorRulesShown = false } }), onDismiss: {
                reflow?.pendingColorRuleDraft = nil
            }) {
                if let reflow {
                    ColorRulesView(
                        core: reflow.core,
                        bookID: reflow.bookID,
                        bookTitle: pdf.title,
                        initialDraft: reflow.pendingColorRuleDraft,
                        done: { reflow.colorRulesShown = false }
                    )
                    .presentationDetents([.large])
                }
            }
            .bookFailure(Binding(get: { pdf.failure }, set: { pdf.failure = $0 }), opened: pdf.opened)
            .yyPlayerFailureNotice(session.activePlayer)
    }

    private var listenSheetBody: some View {
        ScrollView {
            if isReflow, let reflow {
                ListenCard(
                    model: reflow,
                    openShadowing: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            reflow.openBookShadowingStream()
                        }
                    },
                    openCast: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { castShown = true }
                    },
                    openTheatre: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { theatreShown = true }
                    },
                    openChapterExport: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { chapterExportShown = true }
                    }
                )
            } else {
                ListenCard(
                    player: pdf.player,
                    rate: Binding(get: { pdf.rate }, set: { pdf.rate = $0 }),
                    minutesLeft: pdf.minutesLeftOnPage,
                    unit: String(localized: "页"),
                    onTogglePlay: { pdf.togglePlay() }
                )
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(YYColor.card)
    }

    @ViewBuilder
    private var moreSheetBody: some View {
        if isReflow, let reflow {
            PhoneReaderMoreSheet(
                model: reflow,
                openNotes: {
                    pendingMoreAction = {
                        tocInitialTab = 2
                        tocShown = true
                    }
                },
                openInfo: { pendingMoreAction = { infoShown = true } },
                openImmersiveSettings: { pendingMoreAction = { immersiveShown = true } },
                openCompanion: {
                    pendingMoreAction = {
                        chromeShown = false
                        companionShown = true
                    }
                },
                openRules: {
                    pendingMoreAction = {
                        reflow.rulesFromSettings = false
                        reflow.rulesShown = true
                    }
                },
                openColorRules: { pendingMoreAction = { reflow.colorRulesShown = true } },
                openTxtLayout: {},
                exportMarkdown: { pendingMoreAction = { exportUnifiedNotes() } },
                openSearch: { pendingMoreAction = { startSearch() } },
                openToolbarSettings: { pendingMoreAction = { toolbarSettingsShown = true } },
                openTranslateSettings: { pendingMoreAction = { translateSettingsShown = true } },
                dismiss: { moreShown = false }
            )
        } else {
            PhonePdfMoreSheet(
                session: session,
                appearance: appearance,
                immersive: $immersive,
                lockLandscape: $lockLandscape,
                hidesStatusBar: $hidesStatusBar,
                openNotes: {
                    pendingMoreAction = {
                        tocInitialTab = 2
                        tocShown = true
                    }
                },
                openCompanion: {
                    pendingMoreAction = {
                        chromeShown = false
                        companionShown = true
                    }
                },
                openTimer: { pendingMoreAction = { timerDirectShown = true } },
                openInfo: { pendingMoreAction = { infoShown = true } },
                exportMarkdown: { pendingMoreAction = { exportUnifiedNotes() } },
                dismiss: { moreShown = false }
            )
        }
    }

    @ViewBuilder
    private var hitsSheetBody: some View {
        if let reflow {
            NavigationStack {
                List(Array(reflow.hits.enumerated()), id: \.offset) { idx, hit in
                    Button {
                        reflow.show(hit: idx)
                        hitsShown = false
                    } label: {
                        let text = hit.before + hit.matched + hit.after
                        Text(text)
                            .font(.yy(size: 13.5))
                            .foregroundStyle(YYColor.t1)
                            .lineLimit(2)
                    }
                }
                .navigationTitle(String(localized: "全部结果"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { hitsShown = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: Floating Chrome Overlay

    private var chromeOverlay: some View {
        VStack(spacing: 0) {
            if isReflow && searchShown {
                reflowSearchField
                    .padding(.horizontal, 12)
                    .transition(Self.slide(.top))
            } else if chromeShown || progressJumpShown {
                topBar
                    .padding(.horizontal, 12)
                    .transition(Self.slide(.top))
            }

            if ReaderTimerSummary.isAnyActive(player: session.activePlayer), chromeShown, !(isReflow && searchShown) {
                ReaderTimerStatusPill(
                    player: session.activePlayer,
                    unit: isReflow ? String(localized: "章") : String(localized: "页"),
                    paper: paper,
                    tint: .standard
                ) {
                    chromeActivity &+= 1
                    timerDirectShown = true
                }
                .padding(.top, 6)
                .transition(.opacity)
            }

            Spacer(minLength: 0)

            if spacingOriginal == nil {
                if isReflow && searchShown {
                    reflowSearchCapsule
                        .padding(.horizontal, 12)
                        .frame(maxWidth: 560)
                        .transition(Self.slide(.bottom))
                } else if chromeShown || (isReflow && reflow?.listenOnly == true) {
                    bottomCapsule
                        .matchedGeometryEffect(id: "pdfListenDock", in: listenTuck)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: 560)
                        .transition(.opacity)
                } else if playerTucked || session.activeIsPlaying {
                    HStack {
                        if playerTuckOnRight { Spacer(minLength: 0) }
                        PhoneMiniListenOrb(
                            paper: paper,
                            progress: activeProgress,
                            onExpand: {
                                chromeActivity &+= 1
                                withAnimation(Self.tuckMotion) {
                                    playerTucked = false
                                    chromeShown = true
                                }
                            }
                        )
                        .matchedGeometryEffect(id: "pdfListenDock", in: listenTuck)
                        if !playerTuckOnRight { Spacer(minLength: 0) }
                    }
                    .padding(.horizontal, 12)
                    .transition(.opacity)
                } else if !immersive && !hidesFooter {
                    quietFooter
                        .padding(.horizontal, 18)
                        .transition(.opacity)
                }
            }
        }
        .padding(.bottom, 4)
        .opacity(spacingFocused ? 0 : 1)
        .allowsHitTesting(!spacingFocused)
        .animation(Self.barMotion, value: chromeShown)
        .animation(Self.barMotion, value: searchShown)
        .animation(Self.barMotion, value: progressJumpShown)
        .animation(Self.tuckMotion, value: playerTucked)
    }

    private var topBar: some View {
        let pct = activePercent
        return HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.yy(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glass(paper, in: Circle())
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("返回书架")

            Button {
                chromeActivity &+= 1
                progressJumpEditing = false
                withAnimation(Self.barMotion) {
                    progressJumpShown.toggle()
                }
            } label: {
                VStack(spacing: 1) {
                    Text(pdf.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(whereLine)
                            .foregroundStyle(paper.ink2)
                            .lineLimit(1)
                        Text("·").foregroundStyle(paper.ink2.opacity(0.6))
                        Text("\(pct)%")
                            .foregroundStyle(paperAccent)
                            .fontWeight(.semibold)
                            .contentTransition(.numericText(value: Double(pct)))
                        Image(systemName: "chevron.down")
                            .font(.yy(size: 8.5, weight: .semibold))
                            .foregroundStyle(paper.ink2.opacity(0.65))
                            .rotationEffect(.degrees(progressJumpShown ? 180 : 0))
                    }
                    .font(.yy(size: 11))
                    .monospacedDigit()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .glass(paper, in: Capsule())
            }
            .buttonStyle(YYPressStyle(scale: 0.97))
            .accessibilityLabel(String(localized: "调节进度或跳页"))

            HStack(spacing: 0) {
                Button { startSearch() } label: {
                    readerIcon("magnifyingglass")
                        .foregroundStyle(paper.ink)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("书内搜索")

                if isReflow, let reflow {
                    let marked = reflow.bookmarkHere != nil
                    Button {
                        chromeActivity &+= 1
                        reflow.toggleBookmark()
                    } label: {
                        readerIcon(marked ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(marked ? paperAccent : paper.ink)
                            .contentTransition(.symbolEffect(.replace))
                            .animation(YYMotion.quick, value: marked)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(marked ? String(localized: "取消书签") : String(localized: "加书签"))
                }

                Button { moreShown = true } label: {
                    readerIcon("ellipsis")
                        .background(paper.ink.opacity(0.09), in: .circle)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("更多")
                .accessibilityIdentifier("yy.reader.more")
            }
            .padding(.horizontal, 3)
            .frame(height: 40)
            .glass(paper, in: Capsule())
        }
        .padding(.top, 4)
    }

    private var bottomCapsule: some View {
        let reading = session.activePlayer?.spot != nil
        let title: String
        let note: String
        if isReflow, let reflow {
            let n = reflow.sentenceCount
            title = (reading && n > 0)
                ? String(localized: "第 \(min(reflow.sentence + 1, n)) / \(n) 句")
                : (reflow.chapterTitle ?? pdf.title)
            note = reflow.capsuleNote
        } else {
            title = if let r = pdf.reading {
                String(localized: "第 \(pdf.label(of: r.page)) 页 · \(r.sentence + 1)/\(r.count) 句")
            } else {
                String(localized: "第 \(pdf.label(of: pdf.page)) / \(max(1, pdf.pageCount)) 页")
            }
            let rateText = pdf.rate.formatted(.number.precision(.fractionLength(1)))
            note = reading
                ? String(localized: "这一页还剩 \(pdf.minutesLeftOnPage) 分钟 · \(rateText)×")
                : String(localized: "点播放从这一页读起")
        }

        return PhoneReaderCapsule(
            paper: paper,
            title: title,
            note: note,
            noteAccent: false,
            centerHint: String(localized: "听书：声音、速度、睡眠定时"),
            playing: session.activeIsPlaying,
            progress: activeProgress,
            playEnabled: session.activePlayer != nil,
            sentenceStep: reading,
            onToc: {
                tocInitialTab = 0
                tocShown = true
            },
            onCenter: { listenShown = true },
            onPrevious: {
                chromeActivity &+= 1
                step(forward: false)
            },
            onPlay: {
                chromeActivity &+= 1
                session.togglePlay()
            },
            onNext: {
                chromeActivity &+= 1
                step(forward: true)
            },
            onTypeset: { layoutShown = true },
            onCollapse: { toRight in
                withAnimation(Self.tuckMotion) {
                    playerTuckOnRight = toRight
                    playerTucked = true
                    chromeShown = false
                }
            }
        )
    }

    private var quietFooter: some View {
        let leftText = isReflow ? (reflow?.chapterTitle ?? pdf.title) : (pdf.chapter?.title ?? pdf.title)
        let rightText = isReflow
            ? (reflow?.footerProgressText(mode: ReaderFooterMode.of(footerModeRaw)) ?? "")
            : String(localized: "第 \(pdf.label(of: pdf.page)) / \(max(1, pdf.pageCount)) 页 · \(activePercent)%")
        return HStack(spacing: 12) {
            Text(leftText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(rightText)
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.yy(size: 11))
        .foregroundStyle(paper.ink2.opacity(0.8))
        .padding(.bottom, 4)
        .allowsHitTesting(false)
    }

    // MARK: Progress Jump & Spacing Overlays

    @ViewBuilder
    private var progressJumpOverlay: some View {
        if progressJumpShown {
            ZStack(alignment: .top) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture {
                        withAnimation(YYMotion.quick) {
                            progressJumpShown = false
                            progressJumpEditing = false
                        }
                    }
                Group {
                    if isReflow, let reflow {
                        ProgressJumpCard(
                            model: reflow,
                            paper: paper,
                            tint: .standard,
                            initialEditing: progressJumpEditing
                        ) {
                            withAnimation(YYMotion.quick) {
                                progressJumpShown = false
                                progressJumpEditing = false
                            }
                        }
                    } else {
                        PdfProgressJumpCard(
                            model: pdf,
                            paper: paper,
                            tint: .standard,
                            initialEditing: progressJumpEditing
                        ) {
                            withAnimation(YYMotion.quick) {
                                progressJumpShown = false
                                progressJumpEditing = false
                            }
                        }
                    }
                }
                .frame(maxWidth: 360)
                .transition(YYMotion.popoverTransition(anchor: .top))
                .padding(.horizontal, 16)
                .padding(.top, 56)
            }
        }
    }

    @ViewBuilder
    private var spacingOverlay: some View {
        if let original = spacingOriginal, let reflow {
            PhoneSpacingCard(
                model: reflow,
                original: original,
                focused: $spacingFocused,
                done: {
                    withAnimation(Self.barMotion) {
                        spacingFocused = false
                        spacingOriginal = nil
                    }
                },
                back: {
                    withAnimation(Self.barMotion) {
                        spacingFocused = false
                        spacingOriginal = nil
                    }
                    layoutShown = true
                }
            )
        }
    }

    // MARK: Reflow Inline Search Bars

    private var reflowSearchField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.yy(size: 14, weight: .medium)).foregroundStyle(paper.ink2)
                TextField(
                    "",
                    text: Binding(
                        get: { reflow?.query ?? "" },
                        set: { reflow?.query = $0; reflow?.search() }
                    ),
                    prompt: Text("搜这本书").foregroundStyle(paper.ink2)
                )
                .font(.yy(size: 15))
                .focused($searchTyping)
                .submitLabel(.search)
                if !(reflow?.query ?? "").isEmpty {
                    Button { reflow?.query = ""; reflow?.search() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(paper.ink2)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel("清空")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, (reflow?.query ?? "").isEmpty ? 12 : 4)
            .frame(height: 40)
            .glass(paper, in: Capsule())

            Button {
                searchShown = false
                reflow?.endSearch()
            } label: {
                Image(systemName: "xmark")
                    .font(.yy(size: 14, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glass(paper, in: Circle())
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("结束搜索")
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var reflowSearchCapsule: some View {
        if let reflow {
            let q = reflow.query.trimmingCharacters(in: .whitespaces)
            HStack(spacing: 2) {
                Button { searchTyping = false; hitsShown = true } label: {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.yy(size: 14, weight: .semibold))
                        .frame(minWidth: 38, minHeight: 44)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .disabled(reflow.hits.isEmpty && q.isEmpty)

                VStack(alignment: .leading, spacing: 1) {
                    Group {
                        if q.isEmpty {
                            Text("输入要找的字")
                        } else if reflow.hits.isEmpty {
                            Text("未找到「\(q)」")
                        } else if reflow.hitsCapped {
                            Text("第 \((reflow.hitIndex ?? 0) + 1) / \(reflow.hits.count)+ 处")
                        } else {
                            Text("第 \((reflow.hitIndex ?? 0) + 1) / \(reflow.hits.count) 处")
                        }
                    }
                    .font(.yy(size: 12, weight: .semibold))
                    Text(q.isEmpty ? String(localized: "输完直接跳到第一处") : String(localized: "点击箭头切换匹配项"))
                        .font(.yy(size: 10.5))
                        .foregroundStyle(paper.ink2)
                }
                .monospacedDigit()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { reflow.nextHit(forward: false) } label: {
                    Image(systemName: "chevron.left").font(.yy(size: 14, weight: .semibold)).frame(minWidth: 38, minHeight: 44)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .disabled(reflow.hits.isEmpty)

                Button { reflow.nextHit(forward: true) } label: {
                    Image(systemName: "chevron.right").font(.yy(size: 14, weight: .semibold)).frame(minWidth: 38, minHeight: 44)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .disabled(reflow.hits.isEmpty)
            }
            .padding(.horizontal, 8)
            .glass(paper, in: Capsule())
        }
    }

    // MARK: Companion Sheet

    @ViewBuilder
    private var companionSheet: some View {
        if let reflow {
            PhoneCompanion(model: reflow)
        } else {
            VStack(spacing: 14) {
                HStack {
                    Label(String(localized: "书伴"), systemImage: "sparkle")
                        .font(YYUI.font(15, .bold))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Button { companionShown = false } label: {
                        Image(systemName: "xmark")
                            .font(YYUI.font(11, .semibold))
                            .foregroundStyle(YYColor.t1)
                            .frame(width: 28, height: 28)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)

                Spacer()

                if session.preparingCompanion {
                    ProgressView()
                    Text("正在提取 PDF 文本供书伴阅读…")
                        .font(YYUI.font(13))
                        .foregroundStyle(YYColor.t2)
                } else {
                    Image(systemName: "doc.viewfinder")
                        .font(.system(size: 28))
                        .foregroundStyle(YYColor.t3)
                    Text(session.companionError ?? String(localized: "暂无法读取此 PDF 文本"))
                        .font(YYUI.font(13))
                        .foregroundStyle(YYColor.t2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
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
            .onAppear { session.ensureReflowForCompanion() }
        }
    }

    // MARK: Original PDF Selection Bar

    private func selectionBar(_ selection: PDFSelection) -> some View {
        HStack(spacing: 0) {
            barButton(String(localized: "划线"), "highlighter") { pdf.mark(selection) }
            barButton(String(localized: "写想法"), "pencil") { pdf.writeNote(on: selection) }
            barButton(String(localized: "问书伴"), "sparkle") {
                if let span = pdf.span(of: selection) {
                    companionShown = true
                    session.ensureReflowForCompanion(quote: span.text)
                }
            }
            barButton(String(localized: "朗读"), "speaker.wave.2") {
                if let at = pdf.sentence(at: selection) { pdf.read(from: at.page, sentence: at.sentence) }
            }
            barButton(String(localized: "复制"), "doc.on.doc") {
                if let span = pdf.span(of: selection) { pdf.copy(span.text) }
            }
        }
        .padding(.horizontal, 6)
        .modifier(CapsuleGlass())
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private func barButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            selection = nil
            clearSelectionToken += 1
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.yy(size: 15))
                Text(title).font(.caption2)
            }
            .frame(width: 60, height: 50)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }

    // MARK: Helpers

    private var activeProgress: Double {
        if isReflow, let reflow { return reflow.chapterProgress }
        return pdf.bookFraction
    }

    private var activePercent: Int {
        if isReflow, let reflow { return Int((reflow.bookFraction * 100).rounded()) }
        return Int((pdf.bookFraction * 100).rounded())
    }

    private var whereLine: String {
        if isReflow, let reflow {
            let parts = [
                reflow.chapterTitle == pdf.title ? nil : reflow.chapterTitle,
                reflow.bookPage.map { String(localized: "第 \($0) / \(reflow.totalEstimatedPages) 页") },
            ].compactMap { $0 }
            return parts.isEmpty ? String(localized: "文本重排") : parts.joined(separator: " · ")
        }
        let parts = [
            pdf.chapter?.title,
            String(localized: "第 \(pdf.label(of: pdf.page)) / \(max(1, pdf.pageCount)) 页"),
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    private func startSearch() {
        chromeShown = false
        searchShown = true
        if isReflow {
            reflow?.startSearch()
            searchTyping = true
        }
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
            PageTurnHaptics.shared.trigger()
        }
    }

    private struct ExportedFileItem: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func exportUnifiedNotes() {
        guard !session.unifiedMarks.isEmpty else {
            let toast = Library.Toast(
                icon: "highlighter",
                title: String(localized: "本书暂无划线与想法"),
                detail: String(localized: "选中文字点「划线」，即可记录在此")
            )
            if isReflow { reflow?.show(toast) } else { pdf.show(toast) }
            return
        }
        let cleanTitle = pdf.title.replacingOccurrences(of: "/", with: "-")
        let dir = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        let url = dir.appending(path: String(localized: "\(cleanTitle) · 笔记.md"))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(session.unifiedNotesMarkdown.utf8).write(to: url)
            exportedNotesURL = url
        } catch {
            pdf.failure = String(localized: "导出失败，请重试")
        }
    }

    private func applyBrightness() {
        guard let screen = ReaderBrightness.activeScreen else { return }
        if brightnessFollow {
            restoreSystemBrightness()
        } else {
            if savedSystemBrightness == nil { savedSystemBrightness = screen.brightness }
            screen.brightness = CGFloat(min(max(readerBrightness, 0.05), 1.0))
        }
    }

    private func restoreSystemBrightness() {
        guard let saved = savedSystemBrightness, let screen = ReaderBrightness.activeScreen else { return }
        screen.brightness = saved
        savedSystemBrightness = nil
    }
}

// MARK: - iOS Unified `Aa` Sheet (Top「原版 | 重排」Switch + Mode-Specific Controls)

private struct PhonePdfTypesetSheet: View {
    @Bindable var session: PdfReaderSession
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var lockLandscape: Bool
    let openSpacing: (ReaderModel) -> Void
    @AppStorage(EInk.key) private var einkOn = false
    @State private var measuredHeight: CGFloat = 0
    @Namespace private var modeChip
    @Namespace private var layoutChip
    @Namespace private var fitChip

    private var followAppearance: Binding<Bool> {
        Binding(
            get: { PaperAppearance.shared.follow },
            set: { PaperAppearance.shared.setFollow($0, in: appearance.settings) { appearance.update($0) } }
        )
    }

    private var sheetHeight: CGFloat {
        measuredHeight > 0 ? measuredHeight : 500
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    modeSwitchBar
                    if session.scannedOnly {
                        Text("此 PDF 为图片扫描版，暂仅支持原版阅读")
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                            .padding(.horizontal, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, YYUI.sheetGrabberTop)
                .padding(.bottom, 12)

                Rectangle()
                    .fill(YYColor.line)
                    .frame(height: 0.5)

                Group {
                    if session.isReflow, let reflow = session.reflow {
                        TypesetCard(model: reflow) { openSpacing(reflow) }
                            .transition(.opacity)
                    } else {
                        originalLayoutBody
                            .transition(.opacity)
                    }
                }
                .animation(YYMotion.standard, value: session.isReflow)
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                let rounded = ceil(h)
                if rounded > 0, abs(rounded - measuredHeight) > 0.5 {
                    measuredHeight = rounded
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(YYColor.card.ignoresSafeArea())
        .presentationDetents([.height(sheetHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled)
        .presentationBackground(YYColor.card)
    }

    private var modeSwitchBar: some View {
        let reflowActive = session.isReflow || session.preparingReflow
        return HStack(spacing: 4) {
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
        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
            HStack(spacing: 6) {
                if loading {
                    ProgressView()
                        .scaleEffect(0.72)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: symbol)
                        .font(.yy(size: 13, weight: selected ? .semibold : .regular))
                }
                Text(title)
                    .font(.yy(size: 13, weight: selected ? .semibold : .medium))
            }
            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(YYColor.card)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "phonePdfModeChip", in: modeChip)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var originalLayoutBody: some View {
        let model = session.pdf
        let choice = appearance.resolvedPaper.choiceID
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("翻页").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t2)
                HStack(spacing: 4) {
                    ForEach(PdfModel.Layout.allCases, id: \.self) { l in
                        let selected = model.layout == l
                        Button { model.layout = l } label: {
                            VStack(spacing: 5) {
                                Image(systemName: l.symbol).font(.yy(size: 16, weight: selected ? .semibold : .regular))
                                Text(l.name).font(.yy(size: 11.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                        .fill(YYColor.card)
                                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                        .matchedGeometryEffect(id: "phonePdfLayoutChip", in: layoutChip)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .animation(YYMotion.quick, value: model.layout)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("缩放").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t2)
                HStack(spacing: 4) {
                    ForEach(PdfFit.allCases, id: \.self) { fit in
                        let selected = model.fit == fit
                        Button { model.fit = fit } label: {
                            Text(fit.name)
                                .font(.yy(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? YYColor.t1 : YYColor.t2)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(YYColor.card)
                                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                            .matchedGeometryEffect(id: "phonePdfFitChip", in: fitChip)
                                    }
                                }
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                .animation(YYMotion.quick, value: model.fit)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("纸色").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t2)
                    Spacer()
                    Text("跟随外观").font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                    YYSwitch(isOn: followAppearance, label: String(localized: "跟随外观"))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 6), spacing: 6) {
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

            PhonePdfToggleCard {
                PhonePdfToggleRow(
                    title: String(localized: "自动切白边"),
                    detail: String(localized: "裁去页边空白，放大正文"),
                    isOn: Binding(get: { model.cropMargins }, set: { model.cropMargins = $0 })
                )
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                PhonePdfToggleRow(
                    title: String(localized: "夜间反色"),
                    detail: String(localized: "跟随深色纸自动开启，也可单独切换"),
                    isOn: Binding(get: { model.night }, set: { model.night = $0 })
                )
                Rectangle().fill(YYColor.line).frame(height: 0.5)
                PhonePdfToggleRow(
                    title: String(localized: "锁定横屏"),
                    detail: String(localized: "保持横屏阅读宽页 PDF"),
                    isOn: $lockLandscape
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 20)
    }
}

// MARK: - iOS Original PDF More Sheet (Matches `PhoneReaderMoreSheet` Structure)

private struct PhonePdfMoreSheet: View {
    @Bindable var session: PdfReaderSession
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var immersive: Bool
    @Binding var lockLandscape: Bool
    @Binding var hidesStatusBar: Bool
    let openNotes: () -> Void
    let openCompanion: () -> Void
    let openTimer: () -> Void
    let openInfo: () -> Void
    let exportMarkdown: () -> Void
    let dismiss: () -> Void

    @AppStorage(ReaderBrightness.followKey) private var followSystem = true
    @AppStorage(ReaderBrightness.valueKey) private var readerBrightness = 0.6
    @AppStorage(ReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(EInk.key) private var einkOn = false

    var body: some View {
        let isDark = appearance.resolvedPaper.isDark || session.pdf.night
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 8) {
                    HStack {
                        Text("屏幕亮度").font(.yy(size: 12, weight: .medium)).foregroundStyle(YYColor.t2)
                        Spacer()
                        Text("跟随系统").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                        YYSwitch(isOn: $followSystem, label: String(localized: "跟随系统"))
                    }
                    if !followSystem {
                        HStack(spacing: 10) {
                            Image(systemName: "sun.min").foregroundStyle(YYColor.t3)
                            Slider(value: $readerBrightness, in: 0.1 ... 1.0)
                            Image(systemName: "sun.max").foregroundStyle(YYColor.t2)
                        }
                    }
                    if !einkOn {
                        HStack(spacing: 6) {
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
                                        Text(label)
                                    }
                                    .font(.yy(size: 12.5, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(on ? YYColor.card : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(12)
                .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack(spacing: 10) {
                    moreTile(icon: "sparkle", title: String(localized: "书伴")) {
                        dismiss()
                        openCompanion()
                    }
                    moreTile(icon: "doc.text", title: String(localized: "本书笔记")) {
                        dismiss()
                        openNotes()
                    }
                    moreTile(icon: "timer", title: String(localized: "定时")) {
                        dismiss()
                        openTimer()
                    }
                    moreTile(icon: "square.and.arrow.up", title: String(localized: "导出笔记")) {
                        dismiss()
                        exportMarkdown()
                    }
                    moreTile(icon: "info.circle", title: String(localized: "书籍信息")) {
                        dismiss()
                        openInfo()
                    }
                }

                PhonePdfToggleCard {
                    if !einkOn {
                        PhonePdfToggleRow(
                            title: String(localized: "护眼柔光"),
                            detail: String(localized: "暖色滤蓝光开关"),
                            isOn: $eyeCare
                        )
                        Rectangle().fill(YYColor.line).frame(height: 0.5)
                    }
                    PhonePdfToggleRow(
                        title: String(localized: "沉浸阅读"),
                        detail: String(localized: "隐藏栏位专注阅读"),
                        isOn: $immersive
                    )
                    Rectangle().fill(YYColor.line).frame(height: 0.5)
                    PhonePdfToggleRow(
                        title: String(localized: "锁定横屏"),
                        detail: String(localized: "保持横屏阅读宽页 PDF"),
                        isOn: $lockLandscape
                    )
                    Rectangle().fill(YYColor.line).frame(height: 0.5)
                    PhonePdfToggleRow(
                        title: String(localized: "隐藏状态栏"),
                        detail: String(localized: "阅读时收起顶部系统状态栏"),
                        isOn: $hidesStatusBar
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, YYUI.sheetGrabberTop)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(YYColor.bg.ignoresSafeArea())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(YYColor.bg)
    }

    private func moreTile(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.yy(size: 16, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(title)
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(YYColor.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(YYPressStyle(scale: 0.96))
    }
}

private struct PhonePdfToggleCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 14)
        .background(YYColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

private struct PhonePdfToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Text(detail)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(YYColor.t3)
            }
            Spacer(minLength: 8)
            YYSwitch(isOn: $isOn, label: title)
        }
        .padding(.vertical, 11)
    }
}

// MARK: - Orientation Delegate & UIKit PDF Canvas

/// Only the window displaying a PDF opts into landscape on iPhone.
final class ReaderOrientationDelegate: NSObject, UIApplicationDelegate {
    fileprivate static let readers = NSMapTable<UIWindow, PhonePDFView>.weakToWeakObjects()

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        guard let window, let reader = Self.readers.object(forKey: window) else {
            return phone ? .portrait : .all
        }
        if reader.lockLandscape { return .landscape }
        return phone ? .allButUpsideDown : .all
    }
}

private final class PhonePDFView: PDFView {
    var lockLandscape = false {
        didSet {
            guard oldValue != lockLandscape, let window else { return }
            updateOrientation(in: window)
        }
    }
    var unlock: () -> Void = {}

    override func willMove(toWindow newWindow: UIWindow?) {
        if let window, window !== newWindow, ReaderOrientationDelegate.readers.object(forKey: window) === self {
            ReaderOrientationDelegate.readers.removeObject(forKey: window)
            updateOrientation(in: window)
        }
        super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        ReaderOrientationDelegate.readers.setObject(self, forKey: window)
        updateOrientation(in: window)
    }

    private func updateOrientation(in window: UIWindow) {
        var controller = window.rootViewController
        while let presented = controller?.presentedViewController { controller = presented }
        controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let active = ReaderOrientationDelegate.readers.object(forKey: window) === self
        let landscape = active && lockLandscape
        guard landscape || (!active && UIDevice.current.userInterfaceIdiom == .phone) else { return }
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscape : .portrait)) { [weak self] _ in
            if landscape { self?.unlock() }
        }
    }

    var fit: PdfFit = .width
    private var fittedSize: CGSize = .zero

    var isZoomedIn: Bool {
        guard let expected = fittedScale(for: fit) else { return false }
        return scaleFactor > expected * 1.08
    }

    func invalidateFit() {
        fittedSize = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != fittedSize, currentPage != nil else { return }
        fittedSize = bounds.size
        fitPage(fit)
    }
}

private struct PdfPhonePages: UIViewRepresentable {
    let model: PdfModel
    let deskColor: Color
    @Binding var lockLandscape: Bool
    let clear: Int
    let selected: (PDFSelection?) -> Void
    let tappedMark: (Mark) -> Void
    let tapped: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let painter = MarkPainter()
        var placed = false
        var layout: PdfModel.Layout?
        var night: Bool?
        var deskColor: UIColor?
        var cropRevision = 0
        var clear = 0
        var reading: PdfModel.Reading?
        var model: PdfModel?
        var tapped: () -> Void = {}
        var tappedMark: (Mark) -> Void = { _ in }
        var selected: (PDFSelection?) -> Void = { _ in }
        var observers: [NSObjectProtocol] = []
        var swipeLeft: UISwipeGestureRecognizer?
        var swipeRight: UISwipeGestureRecognizer?
        var suppressPageFeedbackUntil: CFTimeInterval = 0
        var readyForPageEvents = false

        func suppressPageFeedback() {
            suppressPageFeedbackUntil = CACurrentMediaTime() + 0.35
        }

        func selectionChanged(_ view: PDFView?) {
            let s = view?.currentSelection
            let words = s?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            selected(words.isEmpty ? nil : s)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer === swipeLeft || gestureRecognizer === swipeRight) && !(otherGestureRecognizer is UITapGestureRecognizer)
        }

        func turn(_ view: PhonePDFView, forward: Bool) {
            guard let model, let doc = view.document, doc.pageCount > 0 else { return }
            if model.layout == .single {
                if forward, view.canGoToNextPage {
                    suppressPageFeedback()
                    view.goToNextPage(nil)
                    PageTurnSound.shared.play()
                    PageTurnHaptics.shared.trigger()
                } else if !forward, view.canGoToPreviousPage {
                    suppressPageFeedback()
                    view.goToPreviousPage(nil)
                    PageTurnSound.shared.play()
                    PageTurnHaptics.shared.trigger()
                }
                return
            }
            guard model.layout == .double else { return }
            let curIdx = view.currentPage.map(doc.index(for:)) ?? model.page
            let nextIdx = PdfPaging.stepPage(from: curIdx, forward: forward, twoUp: true, pageCount: doc.pageCount)
            guard nextIdx != curIdx, let nextPage = doc.page(at: nextIdx) else { return }
            if !YYMotion.reduce {
                let transition = CATransition()
                transition.type = .push
                transition.subtype = forward ? .fromRight : .fromLeft
                transition.duration = 0.22
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.layer.add(transition, forKey: "pdfPageTurn")
            }
            suppressPageFeedback()
            view.go(to: nextPage)
            PageTurnSound.shared.play()
            PageTurnHaptics.shared.trigger()
        }

        @objc func swipe(_ gesture: UISwipeGestureRecognizer) {
            guard let view = gesture.view as? PhonePDFView,
                  let model, model.layout == .double,
                  !view.isZoomedIn else { return }
            turn(view, forward: gesture.direction == .left)
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            if let view = gesture.view as? PhonePDFView, let model {
                let point = gesture.location(in: view)
                if let page = view.page(for: point, nearest: false) {
                    let pagePoint = view.convert(point, to: page)
                    if let id = painter.mark(at: pagePoint, on: page),
                       let mark = model.marks.first(where: { $0.id == id }) {
                        return tappedMark(mark)
                    }
                    if let ann = page.annotation(at: pagePoint),
                       ann.action != nil || ann.url != nil || ann.destination != nil {
                        return
                    }
                }
                let hasSelection = !(view.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if !hasSelection, model.layout.isPaged, !view.isZoomedIn {
                    switch PageTurnPrefs.tapZone.action(
                        x: Double(point.x),
                        y: Double(point.y),
                        width: Double(view.bounds.width),
                        height: Double(view.bounds.height),
                        rtl: false,
                        swapHorizontal: PageTurnPrefs.tapSwap
                    ) {
                    case .prev:
                        turn(view, forward: false)
                        return
                    case .next:
                        turn(view, forward: true)
                        return
                    case .menu:
                        break
                    }
                }
            }
            tapped()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ view: PhonePDFView, coordinator: Coordinator) {
        coordinator.observers.forEach(NotificationCenter.default.removeObserver)
        coordinator.observers.removeAll()
        MarkedPage.setNight(false, for: view.document)
    }

    func makeUIView(context: Context) -> PhonePDFView {
        MarkedPage.setNight(model.night, for: model.document)
        let view = PhonePDFView()
        view.document = model.document
        view.pageBreakMargins = .zero
        view.displayDirection = .vertical
        view.pageShadowsEnabled = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let swipeLeft = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        swipeLeft.direction = .left
        swipeLeft.isEnabled = false
        swipeLeft.delegate = context.coordinator
        view.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
        swipeRight.direction = .right
        swipeRight.isEnabled = false
        swipeRight.delegate = context.coordinator
        view.addGestureRecognizer(swipeRight)
        context.coordinator.swipeLeft = swipeLeft
        context.coordinator.swipeRight = swipeRight
        let model = model
        let coordinator = context.coordinator
        coordinator.observers = [
            NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak coordinator] note in
                let pdfView = note.object as? PDFView
                MainActor.assumeIsolated {
                    guard let view = pdfView, let page = view.currentPage, let doc = view.document else { return }
                    guard let coordinator, coordinator.readyForPageEvents else { return }
                    let idx = doc.index(for: page)
                    let changed = idx != model.page
                    model.shown(idx)
                    if coordinator.placed,
                       changed,
                       model.layout.isPaged,
                       CACurrentMediaTime() > coordinator.suppressPageFeedbackUntil {
                        PageTurnSound.shared.play()
                        PageTurnHaptics.shared.trigger()
                    }
                    (view as? PhonePDFView)?.invalidateFit()
                }
            },
            NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: view, queue: .main) { [weak coordinator] note in
                let pdfView = note.object as? PDFView
                MainActor.assumeIsolated { coordinator?.selectionChanged(pdfView) }
            },
        ]
        return view
    }

    func updateUIView(_ view: PhonePDFView, context: Context) {
        view.unlock = { lockLandscape = false }
        view.lockLandscape = lockLandscape
        if view.fit != model.fit {
            view.fit = model.fit
            view.invalidateFit()
        }
        let c = context.coordinator
        c.tapped = tapped
        c.tappedMark = tappedMark
        c.selected = selected
        c.model = model
        c.painter.paint(model.marks, night: model.night, in: model, view: view)
        if c.clear != clear {
            c.clear = clear
            view.clearSelection()
        }
        if c.reading != model.reading {
            c.reading = model.reading
            if let r = model.reading, r.range.length > 0, let page = model.document?.page(at: r.page), let line = page.selection(for: r.range) {
                line.color = UIColor.tintColor.withAlphaComponent(0.22)
                view.highlightedSelections = [line]
            } else {
                view.highlightedSelections = nil
            }
        }
        if c.layout != model.layout {
            let anchorPage = view.currentPage ?? model.document?.page(at: model.page)
            c.layout = model.layout
            switch model.layout {
            case .scroll:
                view.usePageViewController(false)
                view.displayMode = .singlePageContinuous
                view.displayDirection = .vertical
            case .single:
                view.displayMode = .singlePage
                view.displayDirection = .horizontal
                view.usePageViewController(true)
            case .double:
                view.usePageViewController(false)
                view.displayMode = .twoUp
                view.displayDirection = .horizontal
                view.displaysAsBook = true
            }
            c.swipeLeft?.isEnabled = (model.layout == .double)
            c.swipeRight?.isEnabled = (model.layout == .double)
            view.invalidateFit()
            if c.placed, let anchorPage {
                c.suppressPageFeedback()
                Task { view.go(to: anchorPage) }
            }
        }
        let resolvedDesk = UIColor(deskColor)
        if c.night != model.night || c.deskColor != resolvedDesk {
            let nightChanged = c.night != model.night
            let redraw = c.night != nil && nightChanged
            c.night = model.night
            c.deskColor = resolvedDesk
            MarkedPage.setNight(model.night, for: model.document)
            view.backgroundColor = model.night ? UIColor(white: 0.08, alpha: 1) : resolvedDesk
            if redraw, let doc = view.document, let page = view.currentPage {
                c.suppressPageFeedback()
                view.document = nil
                view.document = doc
                view.invalidateFit()
                view.go(to: page)
            }
        }
        if c.cropRevision != model.cropRevision {
            c.cropRevision = model.cropRevision
            let curPage = view.currentPage ?? model.document?.page(at: model.page)
            c.suppressPageFeedback()
            if model.layout == .single, let doc = view.document {
                view.document = nil
                view.document = doc
            } else {
                view.layoutDocumentView()
            }
            view.invalidateFit()
            if let curPage { view.go(to: curPage) }
        }
        if !c.placed, let page = model.document?.page(at: model.page) {
            c.placed = true
            c.suppressPageFeedback()
            Task { @MainActor in
                view.go(to: page)
                c.readyForPageEvents = true
            }
        }
        if let target = model.target, let page = model.document?.page(at: target.page) {
            let range = target.range
            let turnDir = target.turnDirection
            let model = model
            Task {
                model.target = nil
                if let range, range.length > 0, let selection = page.selection(for: range) {
                    c.suppressPageFeedback()
                    selection.color = UIColor.systemYellow.withAlphaComponent(0.45)
                    view.highlightedSelections = [selection]
                    view.go(to: selection)
                } else {
                    if model.reading == nil { view.highlightedSelections = nil }
                    if turnDir != 0 && model.layout.isPaged {
                        c.turn(view, forward: turnDir > 0)
                    } else {
                        c.suppressPageFeedback()
                        view.go(to: page)
                    }
                }
            }
        }
    }
}

// MARK: - iOS PDF TOC & Unified Notes Sheet

private struct PhonePdfToc: View {
    let session: PdfReaderSession
    let onEditThought: (PdfReaderSession.UnifiedMark) -> Void
    let close: () -> Void
    private let tint = YYTint.standard
    @State private var tab: Tab

    private enum Tab { case toc, notes }

    init(
        session: PdfReaderSession,
        initialTab: Int = 0,
        onEditThought: @escaping (PdfReaderSession.UnifiedMark) -> Void,
        close: @escaping () -> Void
    ) {
        self.session = session
        self.onEditThought = onEditThought
        self.close = close
        _tab = State(initialValue: initialTab == 1 ? .notes : .toc)
    }

    private var model: PdfModel { session.pdf }

    var body: some View {
        let current = model.chapter?.id
        VStack(alignment: .leading, spacing: YYUI.s(12)) {
            HStack(spacing: YYUI.s(11)) {
                VStack(alignment: .leading, spacing: YYUI.s(3)) {
                    Text(model.title).font(YYUI.font(14, .bold)).foregroundStyle(YYColor.t1)
                    Text([model.author, String(localized: "第 \(model.label(of: model.page)) 页 · 共 \(model.pageCount) 页")].compactMap { $0 }.joined(separator: " · "))
                        .font(YYUI.font(10)).monospacedDigit().foregroundStyle(YYColor.t3)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t1)
                        .frame(width: YYUI.s(26), height: YYUI.s(26))
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, YYUI.s(16))

            Picker("", selection: $tab) {
                Text("目录").tag(Tab.toc)
                Text("笔记").tag(Tab.notes)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, YYUI.s(16))

            if tab == .toc {
                if model.chapters.isEmpty {
                    VStack(spacing: YYUI.s(5)) {
                        Text("这个 PDF 没有目录").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t2)
                        Text("可以用书内搜索找内容").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(model.chapters) { c in
                                    if c.id != model.chapters.first?.id { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                    row(c, now: c.id == current, done: (current ?? -1) > c.id).id(c.id)
                                }
                            }
                            .padding(.horizontal, YYUI.s(12))
                            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(14)))
                            .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
                            .padding(.horizontal, YYUI.s(16))
                            .padding(.bottom, YYUI.s(20))
                        }
                        .scrollIndicators(.never)
                        .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
                    }
                }
            } else {
                notesBody
            }
        }
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
    }

    @ViewBuilder
    private var notesBody: some View {
        let items = session.unifiedMarks
        if items.isEmpty {
            VStack(spacing: YYUI.s(5)) {
                Text("暂无划线").font(YYUI.font(12.5, .semibold)).foregroundStyle(YYColor.t2)
                Text("选中文字即可划线或写想法").font(YYUI.font(10.5)).foregroundStyle(YYColor.t3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: YYUI.s(10)) {
                    ForEach(items) { entry in
                        noteCard(entry)
                    }
                }
                .padding(.horizontal, YYUI.s(16))
                .padding(.bottom, YYUI.s(20))
            }
            .scrollIndicators(.never)
        }
    }

    private func noteCard(_ entry: PdfReaderSession.UnifiedMark) -> some View {
        let here = entry.pageIndex == model.page
        let pageLabel = model.label(of: entry.pageIndex)
        let meta = here
            ? String(localized: "第 \(pageLabel) 页 · 这一页")
            : (entry.source == .reflow ? String(localized: "第 \(pageLabel) 页 · 文本重排") : String(localized: "第 \(pageLabel) 页"))
        return Button {
            session.jump(to: entry)
            close()
        } label: {
            VStack(alignment: .leading, spacing: YYUI.s(7)) {
                HStack {
                    Text(meta)
                        .font(YYUI.font(10.5, here ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(here ? tint.accent : YYColor.t3)
                    Spacer(minLength: 0)
                }
                MarkText(mark: entry.mark)
                    .font(YYUI.serif(13))
                    .foregroundStyle(YYColor.t1)
                    .lineSpacing(4)
                    .multilineTextAlignment(.leading)
                if let note = entry.mark.note, !note.isEmpty {
                    Text(note)
                        .font(.custom("Kaiti SC", size: 12.5).italic())
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(YYUI.s(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(12)))
            .overlay(RoundedRectangle(cornerRadius: YYUI.s(12)).strokeBorder(YYColor.line, lineWidth: 0.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")) {
                onEditThought(entry)
            }
            Button("复制") { session.copy(entry) }
            Button("删除划线", role: .destructive) { session.delete(entry) }
        }
    }

    private func row(_ c: PdfModel.Chapter, now: Bool, done: Bool) -> some View {
        Button {
            model.go(to: c.page)
            close()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: YYUI.s(6)) {
                Text(c.title)
                    .font(YYUI.font(11.5, now ? .semibold : .regular))
                    .foregroundStyle(now ? tint.accent : done ? YYColor.t3 : YYColor.t1)
                    .lineLimit(now ? nil : 1)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, CGFloat(c.depth) * YYUI.s(12))
                Spacer(minLength: YYUI.s(6))
                Text(model.label(of: c.page))
                    .font(YYUI.font(10, now ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(now ? tint.accent : YYColor.t3)
            }
            .padding(.vertical, YYUI.s(11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 书内搜索 for Original PDF on iOS.
private struct PhonePdfSearch: View {
    @Bindable var model: PdfModel
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: YYUI.s(10)) {
            HStack(spacing: YYUI.s(8)) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(YYUI.font(12)).foregroundStyle(YYColor.t3)
                    TextField("在这个 PDF 里找", text: $model.query)
                        .font(YYUI.font(13.5))
                        .submitLabel(.search)
                        .focused($focused)
                        .onSubmit { model.search() }
                    if !model.query.isEmpty {
                        Button { model.query = ""; model.search() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(YYColor.t3)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("清空"))
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(YYColor.inset, in: .rect(cornerRadius: 11))

                Button(action: close) {
                    Image(systemName: "xmark").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t1)
                        .frame(width: YYUI.s(28), height: YYUI.s(28))
                        .background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, YYUI.s(16))
            .task(id: model.query) {
                if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    model.search()
                    return
                }
                do {
                    try await Task.sleep(for: .milliseconds(280))
                    model.search()
                } catch {}
            }

            if model.searching {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
            } else if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(model.hits.isEmpty ? String(localized: "未找到匹配内容") : model.hits.count >= 300 ? String(localized: "300 多处") : String(localized: "\(model.hits.count) 处"))
                    .font(YYUI.font(11)).monospacedDigit().foregroundStyle(YYColor.t3)
                    .padding(.horizontal, YYUI.s(18))
                ScrollView {
                    LazyVStack(spacing: YYUI.s(8)) {
                        ForEach(model.hits) { hit in
                            Button {
                                model.go(to: hit.page, range: hit.range)
                                close()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("第 \(model.label(of: hit.page)) 页")
                                        .font(YYUI.font(10.5)).monospacedDigit().foregroundStyle(YYColor.t3)
                                    (Text(hit.before) + Text(hit.match).foregroundStyle(YYColor.t1).bold() + Text(hit.after))
                                        .font(YYUI.font(13)).foregroundStyle(YYColor.t2).lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, YYUI.s(12)).padding(.vertical, YYUI.s(10))
                                .background(YYColor.card, in: .rect(cornerRadius: YYUI.s(10)))
                                .overlay(RoundedRectangle(cornerRadius: YYUI.s(10)).strokeBorder(YYColor.line, lineWidth: 0.5))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, YYUI.s(16))
                    .padding(.bottom, YYUI.s(20))
                }
                .scrollIndicators(.never)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, YYUI.sheetGrabberTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(YYColor.bg)
        .onAppear { focused = true }
    }
}
#endif
