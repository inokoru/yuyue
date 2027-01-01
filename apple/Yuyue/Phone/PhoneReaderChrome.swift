#if os(iOS)
import SwiftUI
import UIKit
import YuyueCore

/// Independent reading brightness & eye-care preference keys on phone/tablet.
enum ReaderBrightness {
    static let followKey = "reader.brightnessFollowSystem"
    static let valueKey = "reader.brightness"
    static let eyeCareKey = "reader.eyeCare"

    @MainActor
    static var activeScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }
}

/// The phone's page: only the words and a quiet single-line footer at the bottom. A tap in the
/// middle floats 返回, the book's name and page, 搜索, 书签 and 更多 along the top together with
/// the glass capsule at the bottom (目录, where the reader is, ‹ 朗读 ›, Aa). While reading aloud,
/// the capsule can also be collapsed into a corner orb. 书内搜索 takes over both bars;
/// 沉浸阅读 leaves only a hairline.
struct PhoneReaderChrome: View {
    @Bindable var model: ReaderModel
    let close: () -> Void
    var onChromeBusyChange: (Bool) -> Void = { _ in }
    @State private var listenShown = false
    @State private var castShown = false
    @State private var theatreShown = false
    @State private var chapterExportShown = false
    @State private var readyVoicePickerShown = false
    @State private var pickedReadyVoiceID: String?
    @State private var hitsShown = false
    @State private var infoShown = false
    @State private var immersiveShown = false
    @State private var moreShown = false
    @State private var timerDirectShown = false
    @State private var restSessionID = UUID()
    @State private var toolbarSettingsShown = false
    @State private var translateSettingsShown = false
    @State private var pendingMoreAction: (() -> Void)?
    @State private var reopenTypeset = false
    @State private var spacingOriginal: ReaderSettings?
    @State private var pendingSpacingOriginal: ReaderSettings?
    @State private var spacingFocused = false
    @State private var chromeActivity = 0
    @Namespace private var listenTuck
    @AppStorage(ImmersivePrefs.progressKey) private var hidesProgress = true
    @AppStorage(ImmersivePrefs.lineKey) private var keepsLine = true
    @AppStorage(ImmersivePrefs.footerKey) private var hidesFooter = false
    @AppStorage(ImmersivePrefs.normalHairlineKey) private var showsNormalHairline = false
    @AppStorage(ReaderFooterMode.storageKey) private var footerModeRaw = ReaderFooterMode.bookPage.rawValue
    @State private var exported: URL?
    @FocusState private var typing: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ReaderBrightness.followKey) private var brightnessFollow = true
    @AppStorage(ReaderBrightness.valueKey) private var readerBrightness = 0.6
    @AppStorage(ReaderBrightness.eyeCareKey) private var eyeCare = false
    @AppStorage(EInk.key) private var einkOn = false
    @AppStorage(ReaderToolbarPrefs.topKey) private var toolbarTopRaw = ReaderToolbarPrefs.defaultTopRaw
    @AppStorage(ReaderToolbarPrefs.thumbKey) private var toolbarThumbRaw = ReaderToolbarPrefs.defaultThumbRaw
    @AppStorage(ReaderToolbarPrefs.thumbSideKey) private var toolbarThumbSideRaw = ReaderToolbarPrefs.defaultThumbSideRaw
    @AppStorage("listen.stepGuideSeen") private var stepGuideSeen = false
    @State private var savedSystemBrightness: CGFloat?

    private var paper: YYPaper { model.paperTokens }
    private var toolbarConfig: ReaderToolbarConfig {
        ReaderToolbarPrefs.config(topRaw: toolbarTopRaw, thumbRaw: toolbarThumbRaw, thumbSideRaw: toolbarThumbSideRaw)
    }
    private var visibleTopTools: [ReaderTool] {
        let format = model.detail?.summary.format
        return ReaderToolbarPrefs.visibleTop(
            toolbarConfig,
            isPdf: format == .pdf,
            isPodcast: format == .podcast,
            eink: einkOn
        )
    }
    private var visibleThumbTool: ReaderTool? {
        let format = model.detail?.summary.format
        return ReaderToolbarPrefs.visibleThumb(
            toolbarConfig,
            isPdf: format == .pdf,
            isPodcast: format == .podcast,
            eink: einkOn
        )
    }

    private enum BottomBarMode: Equatable {
        case search, morphCapsule, fullCapsule, miniOrb, footer, none
    }

    /// Mutually exclusive bottom chrome state:
    /// - 书内搜索 → searchCapsule
    /// - 灵动胶囊展开（智能回退） → morphCapsule
    /// - 点中央唤出 / 有重要录音提示 / 只听模式 → fullCapsule unless manually tucked
    /// - 手动收起 / 朗读中滚动收起 → corner miniOrb
    /// - 纯看书（非沉浸、非双页） → quiet single-line footer clear of the text
    /// Whether the floating draggable vertical step-mode capsule should be displayed.
    private var showsStepCapsule: Bool {
        model.stepMode
            && model.player != nil
            && !model.chromeShown
            && !model.listenOnly
            && model.lookup == nil
            && model.selection == nil
            && model.openMark == nil
            && model.openNote == nil
            && model.openImage == nil
            && !chromeBusy
    }

    private var bottomMode: BottomBarMode {
        if spacingOriginal != nil { return .none }
        if model.searchShown { return .search }
        if model.capsuleMode != .idle { return .morphCapsule }
        guard model.lookup == nil else { return .none }
        if model.showsFullBottomCapsule { return .fullCapsule }
        if !showsStepCapsule, !model.listenOnly, model.playerTucked || (model.isPlaying && model.barsAway) {
            return .miniOrb
        }
        if !model.immersive && !hidesFooter && !model.barsAway && !InnerDisplay.isOn(sizeClass) {
            return .footer
        }
        return .none
    }
    private struct ChromeAutoHideKey: Equatable {
        let shown: Bool
        let busy: Bool
        let immersive: Bool
        let activity: Int
    }

    /// True while any sheet, popover, panel, search bar, or morphed capsule is open so auto-hide pauses.
    private var chromeBusy: Bool {
        listenShown || readyVoicePickerShown || hitsShown || infoShown || immersiveShown || moreShown || timerDirectShown || toolbarSettingsShown
            || spacingOriginal != nil || pendingSpacingOriginal != nil
            || RestReminderManager.shared.bannerVisible
            || model.settingsShown || model.tocShown || model.rulesShown || model.colorRulesShown || model.quickColorSelection != nil || model.txtShown
            || model.panel != nil || model.askingFinished || model.searchShown
            || model.progressJumpShown
            || model.openImage != nil
            || model.capsuleMode != .idle || exported != nil
    }

    /// The bars and cards: quick, no overshoot; with 减弱动态效果 they only fade.
    private static var barMotion: Animation { YYMotion.reduce ? .easeOut(duration: 0.14) : .spring(duration: YYDuration.standard, bounce: 0) }
    /// Capsule shrinking into the corner orb, and the reverse expand (<= 280ms ceiling).
    private static var tuckMotion: Animation { YYMotion.reduce ? .easeOut(duration: 0.16) : .spring(duration: YYDuration.layout, bounce: 0.06) }
    private static func slide(_ edge: Edge) -> AnyTransition { YYMotion.slideTransition(edge: edge) }

    var body: some View {
        layout
        .foregroundStyle(paper.ink)
        .buttonStyle(.plain)
        .overlay {
            if model.progressJumpShown {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .onTapGesture {
                            withAnimation(YYMotion.quick) {
                                model.progressJumpShown = false
                                model.progressJumpEditing = false
                            }
                        }
                    ProgressJumpCard(
                        model: model,
                        paper: paper,
                        tint: .standard,
                        initialEditing: model.progressJumpEditing
                    ) {
                        withAnimation(YYMotion.quick) {
                            model.progressJumpShown = false
                            model.progressJumpEditing = false
                        }
                    }
                    .frame(maxWidth: 360)
                    .transition(YYMotion.popoverTransition(anchor: .top))
                    .padding(.horizontal, 16)
                    .padding(.top, 56)
                }
            }
        }
        .animation(Self.barMotion, value: model.progressJumpShown)
        .overlay(alignment: .trailing) {
            if model.effectiveMode == .scrolled,
               !model.listenOnly,
               !model.searchShown,
               !model.progressJumpShown,
               !showsStepCapsule,
               model.detail?.summary.format != .podcast {
                ScrolledEdgeScrubber(
                    model: model,
                    paper: paper,
                    tint: .standard,
                    topInset: model.chromeShown ? 58 : 16,
                    bottomInset: bottomMode == .fullCapsule ? 84 : 30
                )
            }
        }
        .overlay {
            if showsStepCapsule {
                PhoneStepCapsule(
                    paper: paper,
                    playing: model.isPlaying,
                    showsGuide: !stepGuideSeen,
                    onPrevious: { model.stepSentence(forward: false) },
                    onPlayPause: { model.togglePlay() },
                    onNext: { model.stepSentence(forward: true) },
                    onReplay: { model.replayCurrentSentence() },
                    onExpandChrome: { model.chromeShown = true },
                    onDismissGuide: { stepGuideSeen = true }
                )
                .transition(YYMotion.popoverTransition(anchor: .trailing))
            }
        }
        .animation(Self.barMotion, value: showsStepCapsule)
        .onChange(of: model.sentence) {
            if showsStepCapsule && !stepGuideSeen {
                stepGuideSeen = true
            }
        }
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
        // The banners sit inside the animations below, so they come and go with the bars.
        .overlay(alignment: .top) {
            if RestReminderManager.shared.bannerVisible {
                RestReminderBanner(
                    paper: paper,
                    tint: .standard,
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
                .padding(.horizontal, 16)
                .padding(.top, model.chromeShown ? 56 : 10)
                .transition(Self.slide(.top))
            } else if model.chapterOnlyHere, !model.searchShown {
                ChapterOnlyBanner(paper: paper)
                    .padding(.horizontal, 16)
                    .padding(.top, model.chromeShown ? 52 : 6)
                    .transition(.opacity)
            } else if model.textVersion, model.chromeShown, !model.searchShown {
                TextVersionBanner(paper: paper, core: model.core, book: model.bookID)
                    .padding(.horizontal, 16)
                    .padding(.top, 52)
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.standard, value: RestReminderManager.shared.bannerVisible)
        .animation(Self.barMotion, value: model.chromeShown)
        .animation(Self.barMotion, value: model.searchShown)
        .animation(Self.barMotion, value: model.progressJumpShown)
        .overlay {
            if let original = spacingOriginal {
                PhoneSpacingCard(
                    model: model,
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
                        model.settingsShown = true
                    }
                )
            }
        }
        .animation(Self.barMotion, value: spacingOriginal != nil)
        .animation(Self.barMotion, value: model.immersive)
        .animation(Self.barMotion, value: model.barsAway)
        .animation(Self.barMotion, value: bottomMode)
        .animation(CapsuleMorph.animation(expanding: model.capsuleMode != .idle), value: model.capsuleMode)
        .animation(Self.barMotion, value: model.returnTo == nil)
        .animation(Self.barMotion, value: model.recap)
        .animation(Self.barMotion, value: model.openNote)
        .animation(Self.barMotion, value: model.elsewhere == nil)
        .animation(Self.barMotion, value: model.sleepReturn)
        .animation(Self.barMotion, value: model.chapterOnlyHere)
        .animation(YYMotion.reduce ? nil : Self.barMotion, value: model.lookup == nil)
        .animation(Self.barMotion, value: model.player?.readyOfflineVoice?.id)
        // 跳过了片头: offered for 5 seconds.
        .task(id: model.player?.skippedHead) {
            guard model.player?.skippedHead != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            model.player?.dismissHead()
        }
        .onChange(of: chromeBusy, initial: true) { _, busy in
            onChromeBusyChange(busy)
        }
        .task(id: ChromeAutoHideKey(shown: model.chromeShown, busy: chromeBusy, immersive: model.immersive, activity: chromeActivity)) {
            // Auto-hide summoned chrome after idle (4 s in Focus Reading, 5 s in normal reading)
            // so the full top & bottom bars never stay stuck over the page text.
            guard model.chromeShown, !chromeBusy else { return }
            #if DEBUG
            if UserDefaults.standard.string(forKey: "debugSheet") == "chrome" { return }
            #endif
            try? await Task.sleep(for: .seconds(model.immersive ? 4 : 5))
            if !Task.isCancelled, model.chromeShown, !chromeBusy {
                model.chromeShown = false
            }
        }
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
                .transition(.opacity)
            }
        }
        .animation(YYMotion.quick, value: model.openImage != nil)
        .sheet(isPresented: $moreShown, onDismiss: {
            if let action = pendingMoreAction {
                pendingMoreAction = nil
                action()
            }
        }) {
            PhoneReaderMoreSheet(
                model: model,
                openNotes: {
                    pendingMoreAction = {
                        model.tocInitialTab = 2
                        model.tocShown = true
                    }
                },
                openInfo: {
                    pendingMoreAction = { infoShown = true }
                },
                openImmersiveSettings: {
                    pendingMoreAction = { immersiveShown = true }
                },
                openCompanion: {
                    pendingMoreAction = {
                        model.chromeShown = false
                        model.panel = .companion
                    }
                },
                openRules: {
                    pendingMoreAction = {
                        model.rulesFromSettings = false
                        model.rulesShown = true
                    }
                },
                openColorRules: {
                    pendingMoreAction = { model.colorRulesShown = true }
                },
                openTxtLayout: {
                    pendingMoreAction = { model.txtShown = true }
                },
                exportMarkdown: {
                    pendingMoreAction = { exportNotes() }
                },
                openSearch: {
                    pendingMoreAction = { startSearch() }
                },
                openToolbarSettings: {
                    pendingMoreAction = { toolbarSettingsShown = true }
                },
                openTranslateSettings: {
                    pendingMoreAction = { translateSettingsShown = true }
                },
                openAutoPage: {
                    pendingMoreAction = {
                        model.chromeShown = false
                        model.autoPage.showFullPanel()
                    }
                },
                dismiss: { moreShown = false }
            )
        }
        .sheet(isPresented: $toolbarSettingsShown) {
            PhoneReaderToolbarSheet(previewPaper: paper)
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
        .sheet(isPresented: $timerDirectShown) {
            ScrollView {
                ReaderTimerView(
                    player: model.player,
                    unit: model.detail?.summary.format == .podcast ? String(localized: "集") : String(localized: "章"),
                    chapterMinutesLeft: model.chapterMinutesLeft,
                    initialTab: ReaderTimerSummary.defaultTabForDirectOpen(player: model.player)
                )
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 18)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(YYColor.card)
        }
        .sheet(isPresented: $listenShown) {
            ScrollView {
                ListenCard(
                    model: model,
                    openShadowing: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            model.openBookShadowingStream()
                        }
                    },
                    openCast: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            castShown = true
                        }
                    },
                    openTheatre: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            theatreShown = true
                        }
                    },
                    openChapterExport: {
                        listenShown = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            chapterExportShown = true
                        }
                    }
                )
            }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.card)
        }
        .sheet(isPresented: $castShown) {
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
                    onClose: { castShown = false }
                )
            }
        }
        .sheet(isPresented: $theatreShown) {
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
                    onClose: { theatreShown = false }
                )
            }
        }
        .sheet(isPresented: $chapterExportShown) {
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
                    onClose: { chapterExportShown = false }
                )
                .paperWindow()
            }
        }
        .sheet(isPresented: $readyVoicePickerShown, onDismiss: {
            pickedReadyVoiceID = nil
            model.player?.dismissReadyOfflineVoice()
        }) {
            readyVoicePickerSheet
        }
        .sheet(isPresented: $model.settingsShown, onDismiss: {
            if let original = pendingSpacingOriginal {
                pendingSpacingOriginal = nil
                withAnimation(Self.barMotion) {
                    spacingOriginal = original
                }
            } else if model.rulesFromSettings {
                model.rulesShown = true
            }
        }) {
            PhoneTypesetSheet(model: model) {
                pendingSpacingOriginal = model.settings
                model.settingsShown = false
            }
        }
        .sheet(isPresented: $hitsShown) { hitList }
        .onReceive(NotificationCenter.default.publisher(for: Audiobooks.timingsChanged)) { _ in model.timingsChanged() }
        .sheet(isPresented: $model.rulesShown, onDismiss: {
            model.rulesFromSettings = false
            if reopenTypeset {
                reopenTypeset = false
                model.settingsShown = true
            }
        }) {
            ReplaceRulesView(
                core: model.core, bookID: model.bookID, bookTitle: model.detail?.summary.title ?? "",
                back: model.rulesFromSettings ? {
                    reopenTypeset = true
                    model.rulesShown = false
                } : nil,
                done: { model.rulesShown = false }
            )
            .presentationDetents([.large])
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
        .sheet(isPresented: $immersiveShown) { PhoneImmersiveSheet(model: model) }
        .sheet(isPresented: $infoShown) {
            if let library = model.library, let book = library.books.first(where: { $0.id == model.bookID }) {
                PhoneBookInfo(library: library, book: book)
            }
        }
        .noteSender(model.noteSender)
        #if DEBUG
        // `-debugSheet listen|typeset|rules|immersive|info|companion|toc` opens that on the page.
        .task {
            guard let which = UserDefaults.standard.string(forKey: "debugSheet") else { return }
            try? await Task.sleep(for: .milliseconds(900))
            switch which {
            case "listen": listenShown = true
            case "typeset": model.settingsShown = true
            case "rules": model.rulesShown = true
            case "immersive": immersiveShown = true
            case "info": infoShown = true
            case "companion": model.panel = .companion
            case "toc": model.tocShown = true
            case "chrome": model.chromeShown = true
            default: break
            }
        }
        #endif
        .sheet(item: Binding(get: { exported.map(Shared.init) }, set: { exported = $0?.url })) { item in
            ActivitySheet(items: [item.url]).ignoresSafeArea()
        }
        .onAppear {
            applyBrightness(initial: true)
            RestReminderManager.shared.setForeground(scenePhase == .active)
            RestReminderManager.shared.beginSession(id: restSessionID) { [weak model] in
                let isListening = model?.isPlaying == true
                let isSleepArmed = (model?.player?.sleep ?? .off) != .off
                return RestReminderManager.SessionSnapshot(
                    isListening: isListening,
                    isSleepArmed: isSleepArmed,
                    pauseListening: { model?.player?.pause() }
                )
            }
        }
        .onDisappear {
            restoreBrightness()
            RestReminderManager.shared.endSession(id: restSessionID)
        }
        .onChange(of: brightnessFollow) { _, _ in applyBrightness(initial: false) }
        .onChange(of: readerBrightness) { _, _ in if !brightnessFollow { applyBrightness(initial: false) } }
        .onChange(of: scenePhase) { _, phase in
            RestReminderManager.shared.setForeground(phase == .active)
            if phase == .active { applyBrightness(initial: false) } else { restoreBrightness() }
        }
    }

    private func applyBrightness(initial: Bool) {
        guard let screen = ReaderBrightness.activeScreen else { return }
        if initial && savedSystemBrightness == nil { savedSystemBrightness = screen.brightness }
        if brightnessFollow {
            if let saved = savedSystemBrightness { screen.brightness = saved }
        } else {
            if savedSystemBrightness == nil { savedSystemBrightness = screen.brightness }
            screen.brightness = CGFloat(min(max(readerBrightness, 0.05), 1.0))
        }
    }

    private func restoreBrightness() {
        guard let saved = savedSystemBrightness, let screen = ReaderBrightness.activeScreen else { return }
        screen.brightness = saved
    }

    // MARK: Layout

    /// On the phone: the top bar, and the capsule with the cards above it, in one column at the
    /// bottom. On iPhone Duo's inner display the bottom goes under the right page (of the Duo
    /// spec), so it never sits on the fold.
    @ViewBuilder private var layout: some View {
        if InnerDisplay.isOn(sizeClass) {
            spreadLayout
        } else {
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 560)
                if model.chromeShown, !model.searchShown, !RestReminderManager.shared.bannerVisible {
                    ReaderTimerStatusPill(
                        player: model.player,
                        unit: model.detail?.summary.format == .podcast ? String(localized: "集") : String(localized: "章"),
                        paper: paper,
                        tint: .standard
                    ) {
                        chromeActivity &+= 1
                        timerDirectShown = true
                    }
                    .padding(.top, 6)
                    .opacity(spacingFocused ? 0 : 1)
                    .allowsHitTesting(!spacingFocused)
                    .animation(YYMotion.quick, value: spacingFocused)
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
                bottom
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 560)
                if bottomMode == .footer {
                    readingFooter
                        .padding(.horizontal, max(12, model.activeSideMargin))
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { immersiveNote }
        }
    }

    /// The inner display: the top bar as on the phone; the capsule and its cards on the right
    /// page, trailing, as wide as the page less 16 each side and 24 above the safe area. Half
    /// folded, they start clear of the fold. Measured over the whole screen, as the pages are.
    private var spreadLayout: some View {
        GeometryReader { g in
            let width = g.size.width
            let trailing = g.safeAreaInsets.trailing
            // The right page starts past the gutter; half folded, at least 16 past the fold.
            let pageStart = max(width / 2 + CGFloat(ReaderPager.spreadMargin), (InnerDisplay.fold(in: g)?.maxX ?? 0) + 16)
            let barWidth = max(0, width - trailing - 16 - (pageStart + 16))
            // The left page ends before the gutter; half folded, at least 16 before the fold.
            let leftPageEnd = min(width / 2 - CGFloat(ReaderPager.spreadMargin), (InnerDisplay.fold(in: g)?.minX ?? width) - 16)
            VStack(spacing: 0) {
                // On the left page, so half folded it never crosses the fold.
                topBar
                    .padding(.horizontal, 12)
                    .frame(width: max(0, leftPageEnd - g.safeAreaInsets.leading - 16))
                    .padding(.leading, g.safeAreaInsets.leading + 4)
                    .padding(.top, g.safeAreaInsets.top)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                bottom
                    .frame(width: barWidth)
                    .overlay(alignment: .bottom) { immersiveNote }
                    .padding(.trailing, trailing + 16)
                    .padding(.bottom, g.safeAreaInsets.bottom + 24)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The pages' rectangle; the keyboard still pushes the search capsule up.
        .ignoresSafeArea(.container)
        .overlay(alignment: .bottom) {
            let showHairline = spacingOriginal == nil
                && !model.chromeShown
                && !model.searchShown
                && ((model.immersive && bottomMode == .none && hidesProgress && keepsLine)
                    || (!model.immersive && showsNormalHairline && !model.barsAway))
            if showHairline { hairline }
        }
    }

    @ViewBuilder private var topBar: some View {
        VStack(spacing: 8) {
            if model.searchShown {
                searchField.transition(Self.slide(.top))
            } else {
                if model.chromeShown || model.progressJumpShown {
                    top.transition(Self.slide(.top))
                }
                if let recap = model.recap, !model.progressJumpShown {
                    HStack {
                        Spacer(minLength: 0)
                        RecapTopPill(recap: recap, tint: .standard, paper: paper) { model.openRecap() }
                    }
                    .padding(.top, model.chromeShown ? 0 : 4)
                    .transition(Self.slide(.top))
                }
            }
        }
        .opacity(spacingFocused ? 0 : 1)
        .allowsHitTesting(!spacingFocused)
        .animation(YYMotion.quick, value: spacingFocused)
        .animation(YYMotion.standard, value: model.recap)
    }

    /// The bottom control surface (quiet footer, listening orb, full capsule or search),
    /// plus transient cards and pills stacked cleanly above it.
    private var bottom: some View {
        let pillsAllowed = !model.barsAway && !model.immersive && !model.searchShown && model.lookup == nil
        return VStack(spacing: 0) {
            if let e = model.elsewhere {
                ElsewhereCard(elsewhere: e, tint: .standard, stay: { model.elsewhere = nil }, jump: { model.jumpElsewhere() })
                    .padding(.bottom, 10)
                    .transition(Self.slide(.bottom))
            }
            if let open = model.openNote {
                FootnoteCard(open: open, bookTitle: model.detail?.summary.title ?? "", tint: .standard,
                             toNotes: { model.goToNotes() }, done: { model.openNote = nil })
                    .padding(.bottom, 10)
                    .transition(Self.slide(.bottom))
            }
            if let back = model.sleepReturn, !model.searchShown {
                SleepReturnCard(when: back.when, place: "\(back.chapter) \(back.at)") { model.answerSleepReturn(go: $0) }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 10)
                    .transition(Self.slide(.bottom))
            }
            if let back = model.returnTo, pillsAllowed {
                ReturnPill(
                    page: back.page,
                    paper: paper,
                    direction: model.returnDirection,
                    dismiss: { model.dismissReturn() },
                    action: { model.goBack() }
                )
                    .padding(.bottom, bottomMode == .footer ? 10 : 8)
                    .transition(Self.slide(.bottom))
            }
            if let ready = model.player?.readyOfflineVoice,
               !model.searchShown, model.lookup == nil, !model.listenOnly {
                HStack {
                    Spacer(minLength: 0)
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
                }
                .padding(.bottom, bottomMode == .none ? 12 : 10)
                .transition(Self.slide(.bottom))
            }
            switch bottomMode {
            case .search:
                searchCapsule
                    .transition(Self.slide(.bottom))
            case .morphCapsule:
                morphCapsule
                    .transition(CapsuleMorphTransition(reduced: YYMotion.reduce))
            case .fullCapsule:
                capsule
                    .matchedGeometryEffect(id: "listenDock", in: listenTuck)
                    .transition(.opacity)
            case .miniOrb:
                HStack {
                    if model.playerTuckOnRight { Spacer(minLength: 0) }
                    PhoneMiniListenOrb(
                        paper: paper,
                        progress: model.chapterProgress,
                        onExpand: {
                            chromeActivity &+= 1
                            withAnimation(Self.tuckMotion) {
                                model.expandListenBar()
                            }
                        }
                    )
                    .matchedGeometryEffect(id: "listenDock", in: listenTuck)
                    if !model.playerTuckOnRight { Spacer(minLength: 0) }
                }
                // Left/right here means the screen side, even in RTL.
                .environment(\.layoutDirection, .leftToRight)
                .transition(.opacity)
            case .footer, .none:
                EmptyView()
            }
        }
    }

    /// Quiet single-line reading footer shown when pure-reading with the full chrome tucked away.
    /// Aligned with the page's text margins; the trailing progress readout can be tapped to cycle
    /// between whole-book pages, chapter remaining time, and whole-book remaining time.
    private var readingFooter: some View {
        let mode = ReaderFooterMode.of(footerModeRaw)
        let isPodcast = model.detail?.summary.format == .podcast
        let readout = model.footerProgressText(mode: mode)
        return HStack(spacing: 12) {
            Text(model.chapterTitle ?? model.detail?.summary.title ?? "")
                .lineLimit(1)
                .truncationMode(.tail)
                .allowsHitTesting(false)
            Spacer(minLength: 8)
                .allowsHitTesting(false)
            if isPodcast {
                Text(readout)
                    .monospacedDigit()
                    .lineLimit(1)
                    .allowsHitTesting(false)
            } else {
                Button {
                    withAnimation(YYMotion.quick) {
                        footerModeRaw = mode.next.rawValue
                    }
                } label: {
                    Text(readout)
                        .monospacedDigit()
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .padding(.vertical, 2)
                        .padding(.horizontal, 4)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "切换底栏进度显示"))
                .accessibilityValue(readout)
            }
        }
        .font(.yy(size: 11))
        .foregroundStyle(paper.ink2.opacity(0.8))
        .padding(.bottom, 4)
    }

    @ViewBuilder private var morphCapsule: some View {
        let radius: CGFloat = paper.id == EInk.paper.id ? 12 : 23
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let morphTransition = CapsuleMorphTransition(reduced: YYMotion.reduce)
        ZStack(alignment: .bottom) {
            switch model.capsuleMode {
            case .rewound:
                CapsuleFeedbackStrip(
                    mode: model.capsuleMode,
                    paper: paper,
                    compact: true
                )
                .transition(morphTransition)
            case .idle:
                EmptyView()
            }
        }
        .frame(maxWidth: 420)
        .clipShape(shape)
        .glass(paper, in: shape)
        .animation(CapsuleMorph.animation(expanding: model.capsuleMode != .idle), value: model.capsuleMode)
    }

    /// Immersive progress readout/hairline, or independent normal-mode bottom progress hairline.
    @ViewBuilder private var immersiveNote: some View {
        if spacingOriginal == nil, !model.chromeShown, !model.searchShown {
            if model.immersive, bottomMode == .none {
                if !hidesProgress {
                    Text(model.footerProgressText(mode: ReaderFooterMode.of(footerModeRaw)))
                        .font(.yy(size: 10).monospacedDigit())
                        .foregroundStyle(paper.ink2)
                        .padding(.bottom, 2)
                        .allowsHitTesting(false)
                } else if keepsLine, !InnerDisplay.isOn(sizeClass) {
                    hairline
                }
            } else if !model.immersive, showsNormalHairline, !model.barsAway, !InnerDisplay.isOn(sizeClass),
                      bottomMode == .footer || bottomMode == .none {
                hairline
            }
        }
    }

    // MARK: Top

    private struct ToolVisual {
        let symbol: String
        let label: String
        let tint: Color
    }

    private func toolVisual(for tool: ReaderTool) -> ToolVisual {
        let activeTint = paper.isEink ? paper.ink : YYTint.standard.accent
        switch tool {
        case .search:
            return ToolVisual(symbol: "magnifyingglass", label: String(localized: "搜索这本书"), tint: paper.ink)
        case .bookmark:
            let on = model.bookmarkHere != nil
            return ToolVisual(
                symbol: on ? "bookmark.fill" : "bookmark",
                label: on ? String(localized: "取消书签") : String(localized: "加书签"),
                tint: on ? activeTint : paper.ink
            )
        case .companion:
            return ToolVisual(symbol: "sparkle", label: String(localized: "AI 书伴"), tint: paper.ink)
        case .notes:
            return ToolVisual(symbol: "doc.text", label: String(localized: "本书笔记"), tint: paper.ink)
        case .translate:
            let on = model.translateMode != .off
            return ToolVisual(
                symbol: "translate",
                label: on ? String(localized: "收起译文") : String(localized: "双语译文"),
                tint: on ? activeTint : paper.ink
            )
        case .daynight:
            let dark = PaperAppearance.shared.resolve(model.settings).isDark
            return ToolVisual(
                symbol: dark ? "sun.max" : "moon",
                label: dark ? String(localized: "切换日间") : String(localized: "切换夜间"),
                tint: paper.ink
            )
        case .immersive:
            let on = model.immersive
            return ToolVisual(
                symbol: "viewfinder",
                label: on ? String(localized: "退出沉浸阅读") : String(localized: "沉浸阅读"),
                tint: on ? activeTint : paper.ink
            )
        case .eyecare:
            return ToolVisual(
                symbol: "eye",
                label: eyeCare ? String(localized: "关闭护眼柔光") : String(localized: "开启护眼柔光"),
                tint: eyeCare ? activeTint : paper.ink
            )
        }
    }

    private func runTool(_ tool: ReaderTool) {
        switch tool {
        case .search:
            startSearch()
        case .bookmark:
            chromeActivity &+= 1
            model.toggleBookmark()
        case .companion:
            model.chromeShown = false
            model.panel = .companion
        case .notes:
            model.tocInitialTab = 2
            model.tocShown = true
        case .translate:
            chromeActivity &+= 1
            model.setTranslateShown(model.translateMode == .off)
        case .daynight:
            chromeActivity &+= 1
            PaperAppearance.shared.togglePolarity(in: model.settings) { model.update($0) }
        case .immersive:
            model.chromeShown = false
            model.immersive.toggle()
        case .eyecare:
            chromeActivity &+= 1
            eyeCare.toggle()
        }
    }

    private var top: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Image(systemName: "chevron.left").font(.yy(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glass(paper, in: Circle())
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("返回书架")
            let isPodcast = model.detail?.summary.format == .podcast
            let pct = Int((model.bookFraction * 100).rounded())
            let accent = paper.isEink ? paper.ink : (paper.isDark ? YYTint.standard.paperAccentDark : YYTint.standard.paperAccentLight)
            Button {
                guard !isPodcast else { return }
                chromeActivity &+= 1
                model.progressJumpEditing = false
                withAnimation(Self.barMotion) {
                    model.progressJumpShown.toggle()
                }
            } label: {
                VStack(spacing: 1) {
                    Text(model.detail?.summary.title ?? "").font(.yy(size: 13, weight: .semibold)).lineLimit(1)
                    if let prog = model.translateProgress {
                        HStack(spacing: 4) {
                            ProgressView()
                                .scaleEffect(0.62)
                                .tint(accent)
                                .frame(width: 11, height: 11)
                            Text(
                                prog.total > 0
                                    ? String(localized: "正在翻译 \(prog.completed)/\(prog.total)")
                                    : String(localized: "正在翻译…")
                            )
                            .foregroundStyle(accent)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        }
                        .font(.yy(size: 11))
                        .monospacedDigit()
                    } else {
                        HStack(spacing: 4) {
                            Text(whereLine).foregroundStyle(paper.ink2).lineLimit(1)
                            if !isPodcast {
                                Text("·").foregroundStyle(paper.ink2.opacity(0.6))
                                Text("\(pct)%")
                                    .foregroundStyle(accent)
                                    .fontWeight(.semibold)
                                    .contentTransition(.numericText(value: Double(pct)))
                                Image(systemName: "chevron.down")
                                    .font(.yy(size: 8.5, weight: .semibold))
                                    .foregroundStyle(paper.ink2.opacity(0.65))
                                    .rotationEffect(.degrees(model.progressJumpShown ? 180 : 0))
                            }
                        }
                        .font(.yy(size: 11))
                        .monospacedDigit()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .glass(paper, in: Capsule())
            }
            .buttonStyle(YYPressStyle(scale: 0.97))
            .accessibilityLabel(isPodcast ? (model.detail?.summary.title ?? "") : String(localized: "调节进度或跳页"))
            HStack(spacing: 0) {
                ForEach(visibleTopTools) { tool in
                    let visual = toolVisual(for: tool)
                    let isTranslateBusy = tool == .translate && model.translateProgress != nil
                    Button { runTool(tool) } label: {
                        if isTranslateBusy {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(visual.tint)
                                .frame(width: 36, height: 40)
                        } else {
                            readerIcon(visual.symbol)
                                .foregroundStyle(visual.tint)
                                .contentTransition(.symbolEffect(.replace))
                                .animation(YYMotion.quick, value: visual.symbol)
                        }
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel(visual.label)
                }
                Button {
                    moreShown = true
                } label: {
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

    private var whereLine: String {
        // On a spread, the left page's number, as printed under it.
        let spread = InnerDisplay.isOn(sizeClass) && model.effectiveMode == .paginated && !model.isVertical && !model.pager.chat
        let total = spread ? model.totalEstimatedPages * 2 : model.totalEstimatedPages
        return [model.chapterTitle == model.detail?.summary.title ? nil : model.chapterTitle,
                model.bookPage.map { String(localized: "第 \(spread ? $0 * 2 - 1 : $0) / \(total) 页") }].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: The capsule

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
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(YYColor.bg)
        }
    }

    @ViewBuilder private var capsule: some View {
        let reading = model.player?.spot != nil
        let activeBubble = (model.capsuleAlert == nil && (model.isPlaying || reading)) ? model.activeSpeakingBubble : nil
        let n = model.sentenceCount
        let onCollapse: ((Bool) -> Void)? = model.listenOnly || model.capsuleAlert != nil ? nil : { collapseCapsule(toRight: $0) }
        let baseCapsule = PhoneReaderCapsule(
            paper: paper,
            title: model.capsuleAlert?.title ?? activeBubble?.who ?? (reading && n > 0 ? String(localized: "第 \(min(model.sentence + 1, n)) / \(n) 句") : (model.chapterTitle ?? model.detail?.summary.title ?? "")),
            note: model.capsuleAlert?.note ?? ((activeBubble?.direction.isEmpty == false) ? activeBubble!.direction : model.capsuleNote),
            noteAccent: model.capsuleAlert != nil,
            centerHint: model.capsuleAlert?.note ?? String(localized: "听书：声音、速度、睡眠定时"),
            playing: model.isPlaying,
            progress: model.chapterProgress,
            playEnabled: model.player != nil,
            sentenceStep: reading,
            onToc: {
                model.tocInitialTab = 0
                model.tocShown = true
            },
            onCenter: { if let alert = model.capsuleAlert { alert.action() } else { listenShown = true } },
            onPrevious: {
                chromeActivity &+= 1
                step(forward: false)
            },
            onPlay: {
                chromeActivity &+= 1
                model.togglePlay()
            },
            onNext: {
                chromeActivity &+= 1
                step(forward: true)
            },
            onTypeset: { model.settingsShown = true },
            onCollapse: onCollapse
        )
        if let thumbTool = visibleThumbTool {
            HStack(spacing: 8) {
                if toolbarConfig.thumbSide == .left {
                    readerThumbOrb(thumbTool)
                }
                baseCapsule
                    .environment(\.layoutDirection, layoutDirection)
                if toolbarConfig.thumbSide == .right {
                    readerThumbOrb(thumbTool)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        } else {
            baseCapsule
        }
    }

    private func readerThumbOrb(_ tool: ReaderTool) -> some View {
        let visual = toolVisual(for: tool)
        let isTranslateBusy = tool == .translate && model.translateProgress != nil
        return Button { runTool(tool) } label: {
            VStack(spacing: 1) {
                if isTranslateBusy {
                    ProgressView()
                        .scaleEffect(0.72)
                        .tint(visual.tint)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: visual.symbol)
                        .font(.yy(size: 16, weight: .medium))
                        .foregroundStyle(visual.tint)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: visual.symbol)
                }
                Text(tool.shortTitle)
                    .font(.yy(size: 9, weight: .medium))
                    .foregroundStyle(visual.tint)
                    .lineLimit(1)
            }
            .frame(width: 50, height: 50)
            .glass(paper, in: Circle())
            .contentShape(Circle().inset(by: -2))
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .accessibilityLabel(visual.label)
    }

    private func collapseCapsule(toRight: Bool? = nil) {
        withAnimation(Self.tuckMotion) {
            if let toRight { model.playerTuckOnRight = toRight }
            if model.canTuckPlaybackCapsule { model.playerTucked = true }
            model.chromeShown = false
        }
    }

    private func capButton(_ name: String) -> some View {
        Image(systemName: name).font(.yy(size: 14, weight: .semibold)).frame(minWidth: 38, minHeight: 44).contentShape(.rect)
    }

    private func step(forward: Bool) {
        if model.player?.spot != nil {
            model.stepSentence(forward: forward)
        } else {
            model.turn(forward: forward)
        }
    }

    private var hairline: some View {
        GeometryReader { g in
            Rectangle().fill(paper.ink.opacity(0.25)).frame(width: g.size.width * model.bookFraction)
        }
        .frame(height: 1)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: 书内搜索

    private func startSearch() {
        model.chromeShown = false
        model.searchShown = true
        typing = true
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.yy(size: 14, weight: .medium)).foregroundStyle(paper.ink2)
                TextField("", text: $model.query, prompt: Text("搜这本书").foregroundStyle(paper.ink2))
                    .font(.yy(size: 15))
                    .focused($typing)
                    .submitLabel(.search)
                    .onChange(of: model.query) { model.search() }
                if !model.query.isEmpty {
                    Button { model.query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(paper.ink2)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle().inset(by: -4))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel("清空")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, model.query.isEmpty ? 12 : 4)
            .frame(height: 40)
            .glass(paper, in: Capsule())
            Button { model.endSearch() } label: {
                Image(systemName: "xmark").font(.yy(size: 14, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glass(paper, in: Circle())
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("结束搜索")
        }
        .padding(.top, 4)
    }

    private var searchCapsule: some View {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        return HStack(spacing: 2) {
            Button { typing = false; hitsShown = true } label: { capButton("list.bullet.rectangle") }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("全部结果")
                .disabled(model.hits.isEmpty && q.isEmpty)
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if q.isEmpty {
                        Text("输入要找的字")
                    } else if model.hits.isEmpty {
                        Text("未找到「\(q)」")
                    } else if model.hitsCapped {
                        Text("第 \((model.hitIndex ?? 0) + 1) / \(model.hits.count)+ 处")
                    } else {
                        Text("第 \((model.hitIndex ?? 0) + 1) / \(model.hits.count) 处")
                    }
                }
                .font(.yy(size: 12, weight: .semibold))
                .contentTransition(.numericText())
                .animation(YYMotion.quick, value: model.hitIndex)
                Text(hitChapter ?? (q.isEmpty ? String(localized: "输完直接跳到第一处") : String(localized: "可以问问书伴")))
                    .font(.yy(size: 10.5)).foregroundStyle(paper.ink2)
            }
            .monospacedDigit()
            .lineLimit(1)
            .padding(.leading, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.nextHit(forward: false) } label: { capButton("chevron.left") }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("上一处")
                .disabled(model.hits.isEmpty)
            Button { model.nextHit(forward: true) } label: { capButton("chevron.right") }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("下一处")
                .disabled(model.hits.isEmpty)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .frame(minHeight: 50)
        .glass(paper, in: Capsule())
    }

    private var hitChapter: String? {
        guard let i = model.hitIndex, model.hits.indices.contains(i) else { return nil }
        let hit = model.hits[i]
        return [model.detail?.chapterTitle(for: hit.section), model.estimatedPage(section: hit.section, sentence: Int(hit.sentence)).map { String(localized: "第 \($0) 页") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// 全部结果: the same cards as 搜索结果 — 问书伴 first, then each place as the book's own
    /// sentence and where it is; the one showing is tinted.
    private var hitList: some View {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        let tint = YYTint.standard
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    YYSheetHeader(title: model.hits.isEmpty ? String(localized: "未找到匹配内容") : (model.hitsCapped ? String(localized: "\(model.hits.count)+ 处") : String(localized: "\(model.hits.count) 处")),
                                  subtitle: q.isEmpty ? nil : "“\(q)”") { hitsShown = false }
                    if !q.isEmpty, model.detail?.summary.format != .pdf {
                        Button {
                            hitsShown = false
                            model.endSearch()
                            model.ask(q)
                        } label: {
                            HStack(spacing: YYUI.s(10)) {
                                Image(systemName: "sparkle")
                                    .font(YYUI.font(14, .semibold))
                                    .foregroundStyle(tint.accent)
                                    .frame(width: YYUI.s(32), height: YYUI.s(32))
                                    .background(tint.accentSoft, in: .rect(cornerRadius: YYUI.s(10)))
                                VStack(alignment: .leading, spacing: YYUI.s(1)) {
                                    Text("问书伴“\(q)”").font(YYUI.font(12, .semibold)).foregroundStyle(tint.accent).lineLimit(1)
                                    Text("只用你读过的部分回答，带出处").font(YYUI.font(10)).foregroundStyle(YYColor.t3)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(YYUI.font(10, .semibold)).foregroundStyle(YYColor.t3)
                            }
                            .padding(.vertical, YYUI.s(10))
                            .padding(.horizontal, YYUI.s(12))
                            .yyCard()
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, YYUI.s(14))
                    }
                    if !model.hits.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(model.hits.enumerated()), id: \.offset) { i, hit in
                                if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, YYUI.s(12)) }
                                Button {
                                    hitsShown = false
                                    model.show(hit: i)
                                } label: {
                                    VStack(alignment: .leading, spacing: YYUI.s(4)) {
                                        Text(highlighted(hit))
                                            .font(YYUI.font(12.5, design: .serif))
                                            .lineSpacing(YYUI.s(12.5) * 0.8)
                                            .foregroundStyle(YYColor.t1)
                                            .lineLimit(2)
                                        Text(place(hit))
                                            .font(YYUI.font(10)).monospacedDigit()
                                            .foregroundStyle(i == model.hitIndex ? tint.accent : YYColor.t3)
                                            .lineLimit(1)
                                    }
                                    .padding(.top, YYUI.s(10))
                                    .padding(.bottom, YYUI.s(9))
                                    .padding(.horizontal, YYUI.s(12))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(i == model.hitIndex ? tint.accentSoft : .clear)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .id(i)
                            }
                        }
                        .background(YYColor.card)
                        .clipShape(.rect(cornerRadius: YYUI.s(14)))
                        .overlay(RoundedRectangle(cornerRadius: YYUI.s(14)).strokeBorder(YYColor.line, lineWidth: 0.5))
                        .padding(.top, YYUI.s(14))
                        if model.hitsCapped {
                            Text("仅显示前 \(QuickSearch.hitLimit) 处，输入更长的词可缩小范围")
                                .font(YYUI.font(10))
                                .foregroundStyle(YYColor.t3)
                                .frame(maxWidth: .infinity)
                                .padding(.top, YYUI.s(10))
                        }
                    }
                }
                .padding(.horizontal, YYUI.s(14))
                .padding(.top, YYUI.sheetGrabberTop)
                .padding(.bottom, YYUI.s(20))
            }
            .scrollIndicators(.never)
            .background(YYColor.bg)
            .onAppear {
                if let i = model.hitIndex { proxy.scrollTo(i, anchor: .center) }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// "第一章 · 第 3 页".
    private func place(_ hit: SearchHit) -> String {
        [model.detail?.chapterTitle(for: hit.section), model.estimatedPage(section: hit.section, sentence: Int(hit.sentence)).map { String(localized: "第 \($0) 页") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func highlighted(_ hit: SearchHit) -> AttributedString {
        var matched = AttributedString(hit.matched)
        matched.foregroundColor = YYTint.standard.accent
        matched.inlinePresentationIntent = .stronglyEmphasized
        matched.underlineStyle = .single
        return AttributedString(hit.before) + matched + AttributedString(hit.after)
    }

    // MARK: 导出笔记

    private struct Shared: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func exportNotes() {
        guard let library = model.library else { return }
        let noted = NotedBook.load(library, only: [model.bookID])
        guard !noted.isEmpty else {
            // Nothing to export isn't a failure: a passing note.
            model.show(Library.Toast(icon: "highlighter", title: String(localized: "本书暂无划线与想法"), detail: String(localized: "选中文字点「划线」，即可记录在此")))
            return
        }
        let title = model.detail?.summary.title ?? String(localized: "笔记")
        let dir = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        let url = dir.appending(path: String(localized: "\(title.replacingOccurrences(of: "/", with: "-")) · 笔记.md"))
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(NotedBook.markdown(noted, title: title).utf8).write(to: url)
            exported = url
        } catch {
            model.failure = String(localized: "导出失败，请重试")
        }
    }
}

/// The system's share sheet, for a file made on the spot.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The glass row over a page: 返回, the book's name, 搜索 · 书签 · 更多. The words are the caller's;
/// the WebView under the real page is not part of this view.
struct PhoneReaderTopBar<More: View>: View {
    var paper: YYPaper
    var title: String
    var subtitle: String
    var bookmarked: Bool
    var onClose: () -> Void
    var onSearch: () -> Void
    var onBookmark: () -> Void
    @ViewBuilder var more: () -> More

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "chevron.left").font(.yy(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glass(paper, in: Circle())
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("返回书架")
            VStack(spacing: 1) {
                Text(title).font(.yy(size: 13, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.yy(size: 11)).foregroundStyle(paper.ink2).lineLimit(1).monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 40)
            .glass(paper, in: Capsule())
            HStack(spacing: 0) {
                Button(action: onSearch) { readerIcon("magnifyingglass") }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .accessibilityLabel("搜索这本书")
                Button(action: onBookmark) {
                    readerIcon(bookmarked ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(bookmarked ? YYTint.standard.accent : paper.ink)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(YYMotion.quick, value: bookmarked)
                }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel(bookmarked ? String(localized: "取消书签") : String(localized: "加书签"))
                more()
            }
            .padding(.horizontal, 3)
            .frame(height: 40)
            .glass(paper, in: Capsule())
        }
        .padding(.top, 4)
    }
}

/// The capsule under the page: 目录, where the reader is, ‹ 朗读 ›, Aa, and how far into the chapter.
struct PhoneReaderCapsule: View {
    var paper: YYPaper
    var title: String
    var note: String
    var noteAccent: Bool
    var centerHint: String = String(localized: "听书：声音、速度、睡眠定时")
    var playing: Bool
    var progress: Double
    var playEnabled: Bool
    var sentenceStep: Bool
    var onToc: () -> Void
    var onCenter: () -> Void
    var onPrevious: () -> Void
    var onPlay: () -> Void
    var onNext: () -> Void
    var onTypeset: () -> Void
    var onCollapse: ((Bool) -> Void)? = nil

    @State private var collapseDrag: CGFloat = 0

    var body: some View {
        let accentColor = paper.isEink ? paper.ink : YYTint.standard.accent
        let pillBg: Color = noteAccent
            ? (paper.isEink ? paper.bg : YYTint.standard.accentSoft)
            : (paper.isEink ? paper.bg : paper.ink.opacity(paper.isDark ? 0.09 : 0.055))
        let pillBorder: Color = noteAccent
            ? (paper.isEink ? paper.ink : YYTint.standard.accent.opacity(0.32))
            : (paper.isEink ? paper.line : paper.ink.opacity(paper.isDark ? 0.11 : 0.065))
        HStack(spacing: 2) {
            Button(action: onToc) { capButton("list.bullet", width: 36) }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel("目录、书签和笔记")
                .accessibilityIdentifier("yy.reader.toc")
            Button(action: onCenter) {
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            if noteAccent {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(accentColor)
                            } else if playing || sentenceStep {
                                SpeakingBars(paused: !playing)
                                    .frame(width: 11, height: 10)
                            } else {
                                Image(systemName: "headphones")
                                    .font(.yy(size: 10, weight: .semibold))
                                    .foregroundStyle(paper.ink2)
                            }
                            Text(title)
                                .font(.yy(size: 12, weight: .semibold))
                                .foregroundStyle(paper.ink)
                        }
                        Text(note)
                            .font(.yy(size: 10.5, weight: noteAccent ? .semibold : .regular))
                            .foregroundStyle(noteAccent ? accentColor : paper.ink2)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: noteAccent ? "chevron.right" : "chevron.up")
                        .font(.yy(size: 9.5, weight: .semibold))
                        .foregroundStyle(noteAccent ? accentColor : paper.ink2.opacity(0.85))
                }
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .background(pillBg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(pillBorder, lineWidth: 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(YYPressStyle(scale: 0.96))
            .accessibilityHint(centerHint)
            Button(action: onPrevious) { capButton("chevron.left", width: 30) }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel(sentenceStep ? String(localized: "上一句") : String(localized: "上一页"))
            Button(action: onPlay) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    // ▶ and ❚❚ turn into each other.
                    .contentTransition(.symbolEffect(.replace))
                    .animation(YYMotion.quick, value: playing)
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(paper.onMain)
                    .frame(width: 40, height: 40)
                    // The theme colour on every paper but e-ink, as the other play buttons.
                    .background(YYTint.standard.play(on: paper), in: .circle)
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel(playing ? String(localized: "暂停") : String(localized: "朗读"))
            .accessibilityIdentifier("yy.reader.listen")
            .disabled(!playEnabled)
            Button(action: onNext) { capButton("chevron.right", width: 30) }
                .buttonStyle(YYPressStyle(scale: 0.92))
                .accessibilityLabel(sentenceStep ? String(localized: "下一句") : String(localized: "下一页"))
            Button(action: onTypeset) {
                Text("Aa").font(.yy(size: 14, weight: .semibold)).frame(minWidth: 36, minHeight: 44).contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(YYPressStyle(scale: 0.92))
            .accessibilityLabel("排版")
            .accessibilityIdentifier("yy.reader.typeset")
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .frame(minHeight: 50)
        .glass(paper, in: Capsule())
        .overlay(alignment: .bottom) {
            GeometryReader { g in
                Capsule().fill(paper.line)
                Capsule().fill(YYTint.standard.accent).frame(width: g.size.width * progress)
            }
            .animation(YYMotion.standard, value: progress)
            .frame(height: 2)
            .padding(.horizontal, 24)
        }
        .offset(x: YYMotion.reduce ? 0 : collapseDrag)
        .opacity(YYMotion.reduce ? 1 : 1 - min(0.25, Double(abs(collapseDrag)) / 176))
        .highPriorityGesture(collapseSwipe, including: onCollapse != nil ? .all : .subviews)
        .onAppear { collapseDrag = 0 }
        .modifier(CollapseAccess(playing: playing, action: onCollapse.map { callback in
            { callback(true) }
        }))
    }

    private var collapseSwipe: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                guard onCollapse != nil, !YYMotion.reduce else { return }
                let travel = horizontalTravel(value.translation)
                let magnitude = abs(travel)
                let rubber = min(magnitude, 44) + max(0, magnitude - 44) * 0.15
                collapseDrag = rubber * (travel == 0 ? 0 : (travel > 0 ? 1 : -1))
            }
            .onEnded { value in
                guard let onCollapse else {
                    collapseDrag = 0
                    return
                }
                let travel = horizontalTravel(value.translation)
                let projected = horizontalTravel(value.predictedEndTranslation)
                if abs(travel) >= 40 || (abs(travel) >= 16 && abs(projected) >= 80) {
                    onCollapse(travel > 0)
                } else {
                    withAnimation(YYMotion.quick) { collapseDrag = 0 }
                }
            }
    }

    /// Signed horizontal travel (positive is to the right). Vertical movement is ignored
    /// so a swipe near the home indicator is left to the system.
    private func horizontalTravel(_ translation: CGSize) -> CGFloat {
        abs(translation.width) > abs(translation.height) * 1.25 ? translation.width : 0
    }

    private func capButton(_ name: String, width: CGFloat = 38) -> some View {
        Image(systemName: name)
            .font(.yy(size: 14, weight: .semibold))
            .frame(minWidth: width, minHeight: 44)
            .contentShape(Rectangle().inset(by: -4))
    }
}

private struct CollapseAccess: ViewModifier {
    var playing: Bool
    var action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(named: playing ? String(localized: "收起播放条") : String(localized: "收起")) {
                action()
            }
        } else {
            content
        }
    }
}

/// Compact vertical Liquid Glass step control + detached Liquid Glass Replay orb
/// shown in step-by-sentence TTS mode (Issue #137).
///
/// Layout:
/// - Main 38 × 114 pt Liquid Glass vertical rail with 3 icon slots (↑ 上一句, ▶/⏸ 朗读/暂停, ↓ 下一句)
///   and a sliding top-lit luminous glass lens pad that tracks taps and vertical scrubbing.
/// - Detached 38 × 38 pt circular Liquid Glass orb 8 pt below for immediate current-sentence replay (↺).
/// - Horizontal drag lifts the stack and magnetically snaps to the leading or trailing screen edge
///   (`listen.stepCapsuleX` = 0.0 or 1.0), pairing with ReaderScreen's Mode A side clearance for zero text overlap.
struct PhoneStepCapsule: View {
    var paper: YYPaper
    var playing: Bool
    var showsGuide: Bool = false
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onNext: () -> Void
    var onReplay: () -> Void
    var onExpandChrome: () -> Void
    var onDismissGuide: () -> Void = {}

    @AppStorage("listen.stepCapsuleX") private var xRatio: Double = 1.0
    @AppStorage("listen.stepCapsuleY") private var yRatio: Double = 0.48
    @State private var dragStart: CGPoint?
    @State private var liveCenter: CGPoint?
    @State private var dragMoved = false
    @State private var startZone: Zone?
    @State private var activeZone: Zone?
    @State private var replayAngle: Double = 0

    private enum Zone: Int, Equatable { case previous = 0, playPause = 1, next = 2, replay = 3 }

    private static let railWidth: CGFloat = 38
    private static let railPadding: CGFloat = 3
    private static let slotHeight: CGFloat = 36
    private static let railHeight: CGFloat = railPadding * 2 + slotHeight * 3 // 114
    private static let orbGap: CGFloat = 8
    private static let orbSize: CGFloat = 38
    private static let totalHeight: CGFloat = railHeight + orbGap + orbSize // 160
    private static let edgeInset: CGFloat = 6
    private static let guideWidth: CGFloat = 218
    private static let guideGap: CGFloat = 10
    private let tint = YYTint.standard

    private var dockedXRatio: Double { xRatio < 0.5 ? 0.0 : 1.0 }

    var body: some View {
        GeometryReader { g in
            let insetL = Double(g.safeAreaInsets.leading + Self.edgeInset)
            let insetR = Double(g.safeAreaInsets.trailing + Self.edgeInset)
            let insetT = Double(g.safeAreaInsets.top + 16)
            let insetB = Double(g.safeAreaInsets.bottom + 56)
            let basePos = capsulePositionFromRatio(
                xRatio: dockedXRatio,
                yRatio: yRatio,
                viewportW: Double(g.size.width),
                viewportH: Double(g.size.height),
                capsuleW: Double(Self.railWidth),
                capsuleH: Double(Self.totalHeight),
                insetLeft: insetL,
                insetTop: insetT,
                insetRight: insetR,
                insetBottom: insetB
            )
            let center = liveCenter ?? CGPoint(x: basePos.centerX, y: basePos.centerY)
            let dockedLeft = dockedXRatio < 0.5
            let rawGuideX = dockedLeft
                ? center.x + Self.railWidth / 2 + Self.guideGap
                : center.x - Self.railWidth / 2 - Self.guideGap - Self.guideWidth
            let guideX = max(Self.edgeInset, min(g.size.width - Self.guideWidth - Self.edgeInset, rawGuideX))
            let guideY = center.y - Self.totalHeight / 2
            let guideVisible = showsGuide && !dragMoved

            ZStack(alignment: .topLeading) {
                Color.clear.allowsHitTesting(false)
                if guideVisible {
                    stepGuideCallout(dockedLeft: dockedLeft)
                        .frame(width: Self.guideWidth, height: Self.totalHeight)
                        .offset(x: guideX, y: guideY)
                        .transition(
                            YYMotion.reduce
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.95, anchor: dockedLeft ? .leading : .trailing))
                        )
                }
                railStack
                    .frame(width: Self.railWidth, height: Self.totalHeight)
                    .scaleEffect(dragMoved && !YYMotion.reduce && !paper.isEink ? 1.05 : 1.0)
                    .animation(YYMotion.quick, value: dragMoved)
                    .offset(x: center.x - Self.railWidth / 2, y: center.y - Self.totalHeight / 2)
                    .animation(
                        dragMoved || YYMotion.reduce || paper.isEink
                            ? nil
                            : .spring(duration: 0.30, bounce: 0.14),
                        value: dockedXRatio
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("stepCapsuleStage"))
                            .onChanged { value in
                                let origin: CGPoint
                                if let existing = dragStart {
                                    origin = existing
                                } else {
                                    origin = center
                                    dragStart = center
                                    dragMoved = false
                                    let initial = zone(forLocalY: value.startLocation.y - (center.y - Self.totalHeight / 2))
                                    startZone = initial
                                    activeZone = initial
                                }
                                let dx = Double(value.location.x - value.startLocation.x)
                                let dy = Double(value.location.y - value.startLocation.y)
                                let startedOnOrb = startZone == .replay
                                let shouldStartDrag = abs(dx) > 14
                                    || (startedOnOrb && capsuleIsDrag(dx: dx, dy: dy))
                                    || abs(dy) > 96
                                if !dragMoved && shouldStartDrag {
                                    dragMoved = true
                                    activeZone = nil
                                }
                                if dragMoved {
                                    let updated = capsulePositionAfterDrag(
                                        startCenterX: Double(origin.x),
                                        startCenterY: Double(origin.y),
                                        dx: dx,
                                        dy: dy,
                                        viewportW: Double(g.size.width),
                                        viewportH: Double(g.size.height),
                                        capsuleW: Double(Self.railWidth),
                                        capsuleH: Double(Self.totalHeight),
                                        insetLeft: insetL,
                                        insetTop: insetT,
                                        insetRight: insetR,
                                        insetBottom: insetB
                                    )
                                    liveCenter = CGPoint(x: updated.centerX, y: updated.centerY)
                                } else if !startedOnOrb {
                                    let scrubbed = railZone(forLocalY: value.location.y - (origin.y - Self.totalHeight / 2))
                                    if scrubbed != activeZone {
                                        activeZone = scrubbed
                                        UISelectionFeedbackGenerator().selectionChanged()
                                    }
                                }
                            }
                            .onEnded { value in
                                let target = activeZone ?? startZone
                                let wasDragging = dragMoved
                                defer {
                                    dragStart = nil
                                    liveCenter = nil
                                    dragMoved = false
                                    startZone = nil
                                    activeZone = nil
                                }
                                if showsGuide { onDismissGuide() }
                                let origin = dragStart ?? center
                                let dx = Double(value.location.x - value.startLocation.x)
                                let dy = Double(value.location.y - value.startLocation.y)
                                if wasDragging {
                                    let finalPos = capsulePositionAfterDrag(
                                        startCenterX: Double(origin.x),
                                        startCenterY: Double(origin.y),
                                        dx: dx,
                                        dy: dy,
                                        viewportW: Double(g.size.width),
                                        viewportH: Double(g.size.height),
                                        capsuleW: Double(Self.railWidth),
                                        capsuleH: Double(Self.totalHeight),
                                        insetLeft: insetL,
                                        insetTop: insetT,
                                        insetRight: insetR,
                                        insetBottom: insetB
                                    )
                                    // Momentum projection: let fast flicks dock across the screen naturally.
                                    let predictedX = finalPos.centerX + Double(value.predictedEndTranslation.width - value.translation.width) * 0.45
                                    xRatio = predictedX < Double(g.size.width) / 2.0 ? 0.0 : 1.0
                                    yRatio = finalPos.yRatio
                                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                                    return
                                }
                                guard let committed = target else { return }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                switch committed {
                                case .previous: onPrevious()
                                case .playPause: onPlayPause()
                                case .next: onNext()
                                case .replay:
                                    if !YYMotion.reduce && !paper.isEink {
                                        withAnimation(.easeOut(duration: 0.10)) { replayAngle = -38 }
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .milliseconds(100))
                                            withAnimation(.spring(duration: 0.30, bounce: 0.25)) { replayAngle = 0 }
                                        }
                                    }
                                    onReplay()
                                }
                            }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("逐句朗读控制条"))
                    .accessibilityHint(Text("左右拖动可停靠页面边缘，轻点或上下滑动切换上下句、播放暂停，下方圆钮重播当前句"))
                    .accessibilityAction(named: Text("上一句")) {
                        if showsGuide { onDismissGuide() }
                        onPrevious()
                    }
                    .accessibilityAction(named: Text(playing ? "暂停" : "播放")) {
                        if showsGuide { onDismissGuide() }
                        onPlayPause()
                    }
                    .accessibilityAction(named: Text("下一句")) {
                        if showsGuide { onDismissGuide() }
                        onNext()
                    }
                    .accessibilityAction(named: Text("重播当前句")) {
                        if showsGuide { onDismissGuide() }
                        onReplay()
                    }
                    .accessibilityAction(named: Text("展开播放条")) { onExpandChrome() }
            }
            .animation(YYMotion.standard, value: guideVisible)
        }
        .coordinateSpace(name: "stepCapsuleStage")
        .ignoresSafeArea(.container)
    }

    private func stepGuideCallout(dockedLeft: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let accent = paper.isEink ? paper.ink : tint.accent

        return VStack(alignment: .leading, spacing: 0) {
            // Upper 114 pt aligned with the vertical ↑ ▶ ↓ glass rail.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("逐句朗读")
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    Text("每句停下")
                        .font(.yy(size: 11))
                        .foregroundStyle(paper.ink2)
                    Spacer(minLength: 4)
                    Button(action: onDismissGuide) {
                        Image(systemName: "xmark")
                            .font(.yy(size: 8.5, weight: .bold))
                            .foregroundStyle(paper.ink2)
                            .frame(width: 22, height: 22)
                            .background(paper.ink.opacity(paper.isDark ? 0.12 : 0.06), in: .circle)
                            .contentShape(Circle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("关闭提示"))
                }

                Spacer(minLength: 4)

                VStack(alignment: .leading, spacing: 4) {
                    guideBullet(bold: String(localized: "点按或上下滑"), note: String(localized: "切句 · 播停"), accent: accent)
                    guideBullet(bold: String(localized: "左右拖边"), note: String(localized: "换侧停靠"), accent: accent)
                }

                Spacer(minLength: 4)

                Text("轻点正文任意一句直达")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.top, 10)
            .padding(.bottom, 9)
            .frame(height: Self.railHeight, alignment: .topLeading)

            Rectangle()
                .fill(paper.line)
                .frame(height: 0.5)

            // Lower 45.5 pt aligned directly with the 8 pt gap + 38 pt Replay orb.
            HStack(spacing: 6) {
                if dockedLeft {
                    Image(systemName: "arrow.left")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(paper.ink2)
                    Spacer(minLength: 4)
                    Text("重播当前句")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(paper.ink)
                } else {
                    Text("重播当前句")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(paper.ink)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.right")
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(paper.ink2)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxHeight: .infinity)
        }
        .stepGuideGlass(paper, in: shape)
    }

    private func guideBullet(bold: String, note: String, accent: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(accent.opacity(0.75))
                .frame(width: 4, height: 4)
            (
                Text(bold).font(.yy(size: 11.5, weight: .medium)).foregroundStyle(paper.ink)
                + Text(" ").font(.yy(size: 11.5))
                + Text(note).font(.yy(size: 11.5)).foregroundStyle(paper.ink2)
            )
            .lineLimit(1)
        }
    }

    private func zone(forLocalY y: CGFloat) -> Zone {
        if y >= Self.railHeight + Self.orbGap / 2 { return .replay }
        return railZone(forLocalY: y)
    }

    private func railZone(forLocalY y: CGFloat) -> Zone {
        let rel = y - Self.railPadding
        if rel < Self.slotHeight { return .previous }
        if rel < Self.slotHeight * 2 { return .playPause }
        return .next
    }

    @ViewBuilder private var railStack: some View {
        if #available(iOS 26, *), !paper.isEink {
            GlassEffectContainer(spacing: Self.orbGap) {
                VStack(spacing: Self.orbGap) {
                    railBody
                    replayOrb
                }
            }
        } else {
            VStack(spacing: Self.orbGap) {
                railBody
                replayOrb
            }
        }
    }

    private var lensSlotIndex: Int {
        switch activeZone {
        case .previous: 0
        case .playPause: 1
        case .next: 2
        case .replay, .none: 1
        }
    }

    private var isRailPressed: Bool {
        activeZone == .previous || activeZone == .playPause || activeZone == .next
    }

    private var railBody: some View {
        let lensY = Self.railPadding + CGFloat(lensSlotIndex) * Self.slotHeight
        return ZStack(alignment: .top) {
            // Sliding iOS 27 top-lit luminous lens pad (mirrors PhoneRoot.padded)
            if !paper.isEink {
                let showLens = isRailPressed || playing
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: paper.isDark
                                ? [Color.white.opacity(isRailPressed ? 0.24 : 0.14), Color.white.opacity(isRailPressed ? 0.12 : 0.07)]
                                : [Color.white.opacity(isRailPressed ? 0.90 : 0.72), Color(white: 0.92).opacity(isRailPressed ? 0.72 : 0.48)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(paper.isDark ? 0.34 : 0.96), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.6
                        )
                    }
                    .shadow(color: .black.opacity(paper.isDark ? 0.28 : 0.08), radius: isRailPressed ? 5 : 2, y: 1.5)
                    .frame(width: Self.railWidth - Self.railPadding * 2, height: Self.slotHeight)
                    .scaleEffect(isRailPressed && !YYMotion.reduce ? 1.06 : 1.0)
                    .opacity(showLens ? 1.0 : 0.55)
                    .offset(y: lensY)
                    .animation(YYMotion.reduce ? nil : .spring(duration: 0.24, bounce: 0.16), value: lensSlotIndex)
                    .animation(YYMotion.quick, value: isRailPressed)
            } else if isRailPressed || playing {
                Capsule()
                    .fill(paper.ink.opacity(0.12))
                    .frame(width: Self.railWidth - Self.railPadding * 2, height: Self.slotHeight)
                    .offset(y: lensY)
            }

            VStack(spacing: 0) {
                railGlyph("arrow.up", highlighted: activeZone == .previous, pressing: activeZone == .previous)
                railPlayGlyph
                railGlyph("arrow.down", highlighted: activeZone == .next, pressing: activeZone == .next)
            }
            .padding(.vertical, Self.railPadding)
        }
        .frame(width: Self.railWidth, height: Self.railHeight)
        .stepLiquidGlass(paper, in: Capsule())
        .contentShape(Rectangle().inset(by: -6))
    }

    private func railGlyph(_ systemName: String, highlighted: Bool, pressing: Bool) -> some View {
        Image(systemName: systemName)
            .font(.yy(size: 13.5, weight: .semibold))
            .foregroundStyle(highlighted ? (paper.isEink ? paper.ink : tint.accent) : paper.ink.opacity(0.78))
            .frame(width: Self.railWidth - Self.railPadding * 2, height: Self.slotHeight)
            .scaleEffect(pressing && !YYMotion.reduce && !paper.isEink ? 1.08 : 1.0)
            .animation(YYMotion.quick, value: pressing)
    }

    private var railPlayGlyph: some View {
        let pressing = activeZone == .playPause
        let activeColor = paper.isEink ? paper.ink : tint.accent
        return Image(systemName: playing ? "pause.fill" : "play.fill")
            .contentTransition(.symbolEffect(.replace))
            .font(.yy(size: 13.5, weight: .semibold))
            .foregroundStyle((playing || pressing) ? activeColor : paper.ink.opacity(0.86))
            .offset(x: playing ? 0 : 0.8)
            .frame(width: Self.railWidth - Self.railPadding * 2, height: Self.slotHeight)
            .scaleEffect(pressing && !YYMotion.reduce && !paper.isEink ? 1.08 : 1.0)
            .animation(YYMotion.quick, value: pressing)
    }

    private var replayOrb: some View {
        let pressing = activeZone == .replay
        return ZStack {
            Image(systemName: "arrow.counterclockwise")
                .font(.yy(size: 13.5, weight: .semibold))
                .foregroundStyle(pressing ? (paper.isEink ? paper.ink : tint.accent) : paper.ink.opacity(0.80))
                .rotationEffect(.degrees(replayAngle))
        }
        .frame(width: Self.orbSize, height: Self.orbSize)
        .stepLiquidGlass(paper, in: Circle())
        .scaleEffect(pressing && !YYMotion.reduce && !paper.isEink ? 0.90 : 1.0)
        .animation(YYMotion.quick, value: pressing)
        .contentShape(Circle().inset(by: -6))
    }
}

/// Compact 36pt corner listening orb shown when the user tucks the capsule or scrolls down
/// while listening. Displays a hairline progress ring; tapping expands back to the playback capsule.
struct PhoneMiniListenOrb: View {
    var paper: YYPaper
    var progress: Double
    var onExpand: () -> Void

    private var accentColor: Color {
        paper.isEink ? paper.ink : YYTint.standard.accent
    }

    var body: some View {
        let clamped = min(1, max(0, progress))
        Button(action: onExpand) {
            ZStack {
                Circle()
                    .stroke(paper.line, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(YYMotion.standard, value: clamped)
                Image(systemName: "waveform")
                    .font(.yy(size: 13.5, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
            .frame(width: 36, height: 36)
            .glass(paper, in: Circle())
            .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(YYPressStyle(scale: 0.92))
        .accessibilityLabel("展开播放条")
        .accessibilityValue("\(Int((clamped * 100).rounded()))%")
    }
}

#if DEBUG
/// The chrome over a page of 《故乡》. The sentence is a fixture; the bars are the ones the reader uses.
/// The WebView that sets the real page is not in this picture.
struct PhoneReaderChromeFixture: View {
    var body: some View {
        let paper = YYPaper.kami
        ZStack(alignment: .top) {
            paper.bg
            VStack(alignment: .leading, spacing: 0) {
                Text("故乡")
                    .font(YYUI.serif(22, .bold))
                    .foregroundStyle(paper.ink)
                Text("我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。")
                    .font(YYUI.serif(17))
                    .foregroundStyle(paper.ink)
                    .lineSpacing(10)
                    .padding(.top, 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 96)
            VStack {
                PhoneReaderTopBar(
                    paper: paper, title: "故乡", subtitle: String(localized: "第 1 页"), bookmarked: true,
                    onClose: {}, onSearch: {}, onBookmark: {}
                ) {
                    readerIcon("ellipsis").background(paper.ink.opacity(0.09), in: .circle)
                }
                Spacer()
                PhoneReaderCapsule(
                    paper: paper, title: "故乡", note: String(localized: "第 1 页"), noteAccent: false,
                    playing: false, progress: 0.08, playEnabled: true, sentenceStep: false,
                    onToc: {}, onCenter: {}, onPrevious: {}, onPlay: {}, onNext: {}, onTypeset: {}
                )
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
    }
}
#endif

fileprivate func readerIcon(_ name: String) -> some View {
    Image(systemName: name)
        .font(.yy(size: 15, weight: .medium))
        .frame(width: 36, height: 36)
        .contentShape(Circle().inset(by: -4))
}

private extension View {
    /// The page's frosted glass, as on the capsule. On 墨水屏模式, no glass and no shadow:
    /// pure white with a black border and tighter corners.
    @ViewBuilder func glass(_ paper: YYPaper, in shape: some InsettableShape) -> some View {
        if paper.id == EInk.paper.id {
            let flat = shape is Circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12))
            background(paper.bg, in: flat)
                .overlay(flat.stroke(paper.ink, lineWidth: 1))
        } else {
            yyGlass(shape, fill: paper.glass, line: paper.line, shadow: paper.isDark ? 0.4 : 0.1)
        }
    }

    /// Always-on native Liquid Glass for the vertical step navigation rail & replay orb
    /// on iOS 26+ (unless E-Ink), with a specular frosted glass fallback on iOS 17–25.
    @ViewBuilder func stepLiquidGlass(_ paper: YYPaper, in shape: some InsettableShape) -> some View {
        if paper.isEink {
            background(paper.bg, in: shape)
                .overlay(shape.strokeBorder(paper.ink, lineWidth: 1))
        } else if #available(iOS 26, *) {
            glassEffect(.clear.interactive(), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(paper.isDark ? 0.28 : 0.82),
                                .white.opacity(paper.isDark ? 0.08 : 0.24),
                                paper.line,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
                }
        } else {
            background(.ultraThinMaterial, in: shape)
                .background(
                    shape.fill(
                        LinearGradient(
                            colors: paper.isDark
                                ? [Color.white.opacity(0.12), Color.black.opacity(0.24)]
                                : [Color.white.opacity(0.54), Color.white.opacity(0.26)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                )
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(paper.isDark ? 0.30 : 0.88), paper.line],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.6
                    )
                }
                .shadow(color: .black.opacity(paper.isDark ? 0.42 : 0.10), radius: 14, y: 5)
        }
    }

    /// Readable Liquid Glass surface for the first-time step-mode callout card over book prose.
    @ViewBuilder func stepGuideGlass(_ paper: YYPaper, in shape: some InsettableShape) -> some View {
        if paper.isEink {
            background(paper.bg, in: shape)
                .overlay(shape.strokeBorder(paper.ink, lineWidth: 1))
        } else if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(paper.isDark ? 0.24 : 0.86),
                                paper.line,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
                }
        } else {
            background(.regularMaterial, in: shape)
                .background(shape.fill(paper.glass.opacity(0.84)))
                .overlay(shape.strokeBorder(paper.line, lineWidth: 0.5))
                .shadow(color: .black.opacity(paper.isDark ? 0.42 : 0.10), radius: 16, y: 6)
        }
    }
}

/// Self-sizing wrapper around `TypesetCard` on iOS so `只用于这本书` and `更多` are always visible
/// immediately on open without dragging the sheet up, while smoothly resizing for `更多` and `调纸`
/// and still scrolling when the viewport is compact or text scale is large.
private struct PhoneTypesetSheet: View {
    let model: ReaderModel
    let openSpacing: () -> Void
    @AppStorage(EInk.key) private var einkOn = false
    @State private var measuredHeight: CGFloat = 0

    private var estimatedHeight: CGFloat {
        var h: CGFloat = 460
        if (UIDevice.current.userInterfaceIdiom == .pad || model.pager.spread)
            && model.effectiveMode == .paginated
            && !model.isVertical
            && model.detail?.summary.format != .podcast {
            h += 40
        }
        if einkOn { h += 24 }
        return h
    }

    private var sheetHeight: CGFloat {
        measuredHeight > 0 ? measuredHeight : estimatedHeight
    }

    var body: some View {
        ScrollView(.vertical) {
            TypesetCard(model: model, openSpacing: openSpacing)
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
}
#endif
