import CoreText
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Podcast Episode Listening-Reading View (「清透访谈录 · 柔和声部标」):
/// Unified `reader/dist/reader.js` WebView transcript with soft mineral pastel speaker pills,
/// airy 16pt translucent pine-mint active turn halo, subtle 1.6px pine-mint active sentence underline,
/// quiet hairline folded ad notices, frosted listen-only cover stage, and full Yuyue Reader chrome.
struct PodcastReaderView: View {
    let library: Library
    let issueID: String
    var onOpenBook: ((BookSource) -> Void)? = nil
    var onSelectIssue: ((String) -> Void)? = nil
    let onClose: () -> Void

    init(
        library: Library,
        issueID: String,
        onOpenBook: ((BookSource) -> Void)? = nil,
        onSelectIssue: ((String) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.library = library
        self.issueID = issueID
        self.onOpenBook = onOpenBook
        self.onSelectIssue = onSelectIssue
        self.onClose = onClose
        let app = ReaderMediaAppearance(core: library.core)
        _appearance = State(initialValue: app)
        _readerController = State(initialValue: MediaReaderController(
            core: library.core,
            appearance: app,
            topInset: 26,
            audioFocusKey: "podcast.audioFocus",
            defaultAudioFocus: false
        ))
    }

    struct BookSource: Equatable {
        let bookID: String
        let position: Position?

        func open(in library: Library) -> Bool {
            if let position { return library.open(bookID, at: position) }
            guard let book = library.book(bookID) else { return false }
            return library.open(book, nil)
        }
    }

    @State private var appearance: ReaderMediaAppearance
    @State private var readerController: MediaReaderController
    @State private var podcastMarks: [MediaReaderMark] = []
    @State private var thoughtMark: Mark?
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var translatePinned = false
    @State private var webSearchSheet: WebSearchRequest?
    @State private var notesSubMode: PodcastNotesSubMode = .episode
    #if os(macOS)
    @State private var sharingQuote: QuoteShare?
    @State private var fontBookShown = false
    #else
    @State private var iosCompanionOpen = false
    @State private var iosNotesOpen = false
    #endif

    private enum PodcastNotesSubMode: String {
        case episode, shelf
    }
    @State private var stageSize: CGSize = CGSize(width: 780, height: 680)
    @AppStorage("podcast.audioFocus") private var audioFocus = false
    @State private var coverMode = false
    @State private var typesetShown = false
    @State private var translateShown = false
    @State private var moreShown = false
    @State private var listenOnly = false
    @State private var importingSubtitle = false
    @State private var downloadsManagerShown = false
    @State private var exportTarget: PodcastExportTarget?
    @State private var subtitleRequest: Task<Void, Never>?
    @State private var readHighlightStyle: ReadHighlightStyle = .text
    @State private var readHighlightColor: String?
    @AppStorage("podcast.stepGuideSeen") private var stepGuideSeen = false
    @State private var stepGuideOpen = false
    @State private var listenCardOpen = false
    #if os(macOS)
    private enum PodcastSidePanel: String {
        case chapters, notes, companion
    }
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @AppStorage("podcast.panelWidth") private var sidePanelWidth = 340.0
    @State private var sidePanel: PodcastSidePanel? = nil
    @State private var companionLayout = CompanionPanelLayout()
    @State private var tocPopoverShown = false
    @State private var viewWidth: CGFloat = 1040
    @State private var peek = false
    @State private var bottomEdgeHovered = false
    @State private var capsuleHovered = false
    @State private var enterPeekTask: Task<Void, Never>?
    @State private var unpeekTask: Task<Void, Never>?
    @State private var briefPeekTask: Task<Void, Never>?
    #endif
    @State private var interrupting = false
    @State private var shadowingRequest: ShadowingPracticeRequest?
    @State private var shadowingClipTask: Task<Void, Never>?
    @State private var shadowingSavedRate: Float?
    private var shadowing: Bool { shadowingRequest != nil }
    @State private var interruptQuestion = ""
    @State private var sendingInterrupt = false
    @State private var latestInterruptReply: PodcastInterrupt?
    @State private var edition: PodcastEdition = .full
    @State private var track: PodcastTrack = .original
    @State private var scrubbingValue: Double?
    @State private var hoverScrubSec: Double?
    @State private var hoveringScrub = false
    @State private var hoveredControl: String?
    @State private var clipFlash = false
    @State private var clipFlashTask: Task<Void, Never>?

    @State private var drawerTab: PodcastDrawerTab = .clips
    @State private var hasNewClipDot = false

    @State private var savedVocabWords: [VocabWord] = []
    @State private var savedWordsSet: Set<String> = []

    @FocusState private var interruptFocused: Bool
    @Namespace private var readerTrackNS

    @Environment(\.colorScheme) private var scheme
    #if os(macOS)
    @Environment(\.shelfHeaderInset) private var headerInset
    @Environment(\.openSettings) private var openSettings
    #endif
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    private static let subtitleContentTypes: [UTType] = {
        var types: [UTType] = [.json, .plainText]
        for ext in ["srt", "vtt", "lrc"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        return types
    }()

    private var hub: PodcastHub { library.podcastHub }
    private var currentPaper: YYPaper { appearance.paper }
    private var paperAccent: Color {
        ReaderMediaPalette.accent(for: currentPaper, tint: tint)
    }
    private var issue: PodcastIssue? { hub.issue(issueID) }
    private var isActive: Bool { hub.activeIssueID == issueID }
    private var allSentences: [MagazineSentence] { hub.sentences(for: issueID) }
    private var highlightIDs: Set<String> { hub.highlightSet(for: issueID) }
    private var issueInterrupts: [PodcastInterrupt] { hub.interrupts(for: issueID) }
    private var issueClips: [PodcastClip] { hub.clips(for: issueID) }

    #if os(macOS)
    private var barAway: Bool {
        MacReaderCapsulePrefs.shouldHide(
            pinned: capsulePinned,
            peeking: peek,
            listenPopoverOpen: listenCardOpen || tocPopoverShown,
            listenOnly: coverMode,
            capsuleModeActive: false,
            hasAlert: false,
            stepGuideOpen: hub.stepMode && !shownSentences.isEmpty && (!stepGuideSeen || stepGuideOpen)
        )
    }
    #endif

    private func coverLines(for issue: PodcastIssue) -> (prev: String?, current: String?, next: String?) {
        let spoken = shownSentences.filter { $0.skipReason == nil }
        guard !spoken.isEmpty else {
            if hub.isTranscribingIssueID == issue.id {
                return (nil, hub.transcribeStatus ?? String(localized: "正在本机生成逐字字幕…"), nil)
            }
            return (nil, nil, nil)
        }
        let idx = spoken.firstIndex(where: { $0.id == currentActiveSentenceID }) ?? 0
        let prev = idx > 0 ? turnDisplay(for: spoken[idx - 1], issue: issue).main : nil
        let cur = turnDisplay(for: spoken[idx], issue: issue).main
        let next = idx + 1 < spoken.count ? turnDisplay(for: spoken[idx + 1], issue: issue).main : nil
        return (prev, cur, next)
    }

    private func progressPercent(at sec: Double) -> Int {
        guard totalDuration > 0 else { return 0 }
        return Int((min(1, max(0, sec / totalDuration)) * 100).rounded())
    }

    private var shownSentences: [MagazineSentence] {
        if edition == .highlights, !highlightIDs.isEmpty {
            return allSentences.filter { highlightIDs.contains($0.id) }
        }
        return allSentences
    }

    private var displayedTime: Double {
        if let scrubbingValue { return scrubbingValue }
        return isActive ? hub.currentTime : (issue?.positionSec ?? 0)
    }

    private var totalDuration: Double {
        if isActive, hub.duration > 0 { return hub.duration }
        return Double(issue?.durationSec ?? 0)
    }

    /// Active sentence ID even when paused, without subscribing the whole transcript view to 4Hz `hub.currentTime`.
    private var currentActiveSentenceID: String? {
        let spoken = shownSentences.filter { $0.skipReason == nil }
        if let scrubbingValue {
            return spoken.first(where: { scrubbingValue >= $0.t0 && scrubbingValue <= $0.t1 })?.id
                ?? spoken.last(where: { scrubbingValue >= $0.t0 })?.id
                ?? spoken.first?.id
        }
        if isActive, let liveID = hub.activeSentenceID {
            return liveID
        }
        let pos = issue?.positionSec ?? 0
        if let match = spoken.first(where: { pos >= $0.t0 && pos <= $0.t1 }) {
            return match.id
        }
        if let before = spoken.last(where: { pos >= $0.t0 }) {
            return before.id
        }
        return spoken.first?.id
    }

    private var autoTranscribeTaskID: String {
        let busy = hub.isTranscribingIssueID == nil ? 1 : 0
        let canAuto = hub.issue(issueID).map { hub.canAutoTranscribe($0) } == true ? 1 : 0
        return "\(issueID):\(busy):\(canAuto)"
    }

    var body: some View {
        Group {
            if let issue {
                podcastSheetsView(
                    podcastLifecycleView(podcastStageContent(issue), issue: issue),
                    issue: issue
                )
            } else {
                ContentUnavailableView(String(localized: "该期节目已不存在或已被移除"), systemImage: "headphones")
            }
        }
        #if os(macOS)
        .background { macKeyboardShortcutsOverlay }
        .background {
            PodcastReaderKeyMonitor { event, inPopover in
                handleMacKey(event, inPopover: inPopover)
            }
        }
        #endif
    }

    @ViewBuilder
    private func podcastStageContent(_ issue: PodcastIssue) -> some View {
        GeometryReader { geo in
                    #if os(macOS)
                    let maxPanel = max(272.0, min(480.0, Double(max(viewWidth, geo.size.width)) * 0.46))
                    let panelW = min(max(sidePanelWidth, 272.0), maxPanel)
                    let companionDockedInset = companionLayout.dockedPageInset
                    VStack(spacing: 0) {
                        topBar(issue)

                        ZStack(alignment: .topLeading) {
                            HStack(spacing: 0) {
                                ZStack {
                                    if coverMode {
                                        podcastCoverStage(issue)
                                            .transition(.opacity)
                                    } else {
                                        magazineColumn(issue)
                                            .transition(.opacity)
                                    }
                                }
                                .animation(YYMotion.standard, value: coverMode)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .overlay(alignment: .bottom) {
                                    macBottomOverlay(issue)
                                }
                                .overlay(alignment: .bottom) {
                                    ReaderMediaBottomHoverSensor { inside in
                                        if bottomEdgeHovered != inside {
                                            bottomEdgeHovered = inside
                                            syncCapsuleHoverState()
                                        }
                                    }
                                    .frame(height: 88)
                                    .onChange(of: isActive && hub.isPlaying) { _, playing in
                                        if playing { triggerBriefCapsulePeek(seconds: 2.2) }
                                    }
                                    .onChange(of: listenCardOpen) { _, shown in
                                        if !shown { syncCapsuleHoverState() }
                                    }
                                    .onChange(of: tocPopoverShown) { _, shown in
                                        if !shown { syncCapsuleHoverState() }
                                    }
                                    .onChange(of: capsulePinned) { _, pinned in
                                        if pinned { cancelCapsuleHoverTasks() } else { syncCapsuleHoverState() }
                                    }
                                }
                                .overlay(alignment: .bottom) {
                                    interruptOverlay(issue)
                                }
                                .overlay(alignment: .topTrailing) {
                                    if let req = multiTranslate {
                                        ZStack(alignment: .topTrailing) {
                                            if !translatePinned {
                                                Color.clear.contentShape(.rect).onTapGesture { multiTranslate = nil }
                                            }
                                            MultiTranslateView(
                                                core: library.core,
                                                initialText: req.text,
                                                bookLanguage: req.bookLanguage,
                                                isPhone: false,
                                                onSaveThought: { translated in
                                                    TranslatePrefs.copyToClipboard(translated)
                                                    showToast(String(localized: "已复制译文，可直接粘贴至想法"))
                                                },
                                                onSaveVocab: { word, meaning in
                                                    _ = try? library.core.addWord(
                                                        word: word,
                                                        phonetic: nil,
                                                        meaning: meaning,
                                                        book: issue.id,
                                                        section: 0,
                                                        sentence: 0,
                                                        context: req.text
                                                    )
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
                                            .padding(.top, 14)
                                            .padding(.trailing, 20)
                                        }
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                        .transition(.opacity)
                                    }
                                }
                                .padding(.trailing, companionDockedInset)
                                .animation(
                                    companionLayout.isResizing || YYMotion.reduce
                                        ? nil
                                        : .spring(duration: 0.36, bounce: 0.04),
                                    value: companionDockedInset
                                )

                                if let activePanel = sidePanel, activePanel != .companion {
                                    YYResizeHandle(width: $sidePanelWidth, minWidth: 272, maxWidth: maxPanel, defaultWidth: 340, chrome: .floatingCard)
                                        .padding(.top, 6)
                                        .padding(.bottom, 14)
                                    macSidePanelView(activePanel, issue: issue)
                                        .frame(width: panelW)
                                        .padding(.trailing, 14)
                                        .padding(.bottom, 14)
                                        .padding(.top, 6)
                                        .transition(.move(edge: .trailing).combined(with: .opacity))
                                }
                            }

                            MacCompanionDeck(
                                layout: companionLayout,
                                paper: currentPaper,
                                tint: tint,
                                onClose: { sidePanel = nil }
                            ) {
                                CompanionPanel(
                                    model: readerController,
                                    layout: companionLayout,
                                    onOpenSettings: { openSettings() }
                                ) {
                                    sidePanel = nil
                                }
                            }
                        }
                        .animation(YYMotion.standard, value: sidePanel != nil && sidePanel != .companion)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                            if size.width > 0 { viewWidth = size.width }
                            companionLayout.updateContainerSize(size)
                        }
                        .onChange(of: sidePanel == .companion) { _, open in
                            companionLayout.setOpen(open)
                        }
                    }
                    #else
                    ZStack(alignment: .trailing) {
                        VStack(spacing: 0) {
                            topBar(issue)

                            ZStack {
                                if coverMode {
                                    podcastCoverStage(issue)
                                        .transition(.opacity)
                                } else {
                                    magazineColumn(issue)
                                        .transition(.opacity)
                                }
                            }
                            .animation(YYMotion.standard, value: coverMode)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            slimPlayerDock(issue)
                        }
                        .overlay(alignment: .bottom) {
                            interruptOverlay(issue)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if hub.stepMode && !shownSentences.isEmpty && !interrupting && !shadowing && !coverMode {
                            PhoneStepCapsule(
                                paper: currentPaper,
                                playing: isActive && hub.isPlaying,
                                showsGuide: !stepGuideSeen,
                                onPrevious: { hub.handleStepControl(.previous, for: issue) },
                                onPlayPause: { hub.handleStepControl(.playPause, for: issue) },
                                onNext: { hub.handleStepControl(.next, for: issue) },
                                onReplay: { hub.handleStepControl(.replayCurrent, for: issue) },
                                onExpandChrome: { listenCardOpen = true },
                                onDismissGuide: { stepGuideSeen = true }
                            )
                        }
                    }
                    #endif
        }
        .background(currentPaper.bg.ignoresSafeArea())
        .preferredColorScheme(currentPaper.isDark ? .dark : .light)
        .tint(tint.accent)
        #if os(macOS)
        .overlay { MacReaderBrightnessOverlay(paper: currentPaper) }
        .ignoresSafeArea(.container, edges: .top)
        #endif
        .animation(YYMotion.standard, value: interrupting)
        .animation(YYMotion.quick, value: clipFlash)
    }

    private func podcastLifecycleView<Content: View>(_ content: Content, issue: PodcastIssue) -> some View {
        content
            .onAppear {
                edition = issue.edition
                track = issue.track
                reloadSavedWords()
                reloadReadHighlight()
                wirePodcastReaderCallbacks(issue)
                loadPodcastMarks(for: issue.id)
                syncPodcastWebDocument(issue)
                #if DEBUG
                let dbg = UserDefaults.standard.string(forKey: "debugPodcast")
                if dbg == "reader-coach" { track = .coach }
                if dbg == "reader-orig" { track = .original }
                if dbg == "reader-interrupt" { interrupting = true }
                if dbg == "reader-reply" {
                    interrupting = true
                    latestInterruptReply = issueInterrupts.first
                }
                #endif
            }
            .onChange(of: allSentences) { _, _ in
                syncPodcastWebDocument(issue)
            }
            .onChange(of: currentActiveSentenceID) { _, _ in
                syncPodcastWebPlayback(issue)
            }
            .onChange(of: isActive && hub.isPlaying) { _, _ in
                syncPodcastWebPlayback(issue)
            }
            .onChange(of: track) { _, _ in
                syncPodcastWebDocument(issue)
            }
            .onChange(of: edition) { _, _ in
                syncPodcastWebDocument(issue)
            }
            .onChange(of: appearance.settings) { _, _ in
                readerController.syncAppearance()
            }
            .onChange(of: audioFocus) { _, on in
                readerController.audioFocus = on
            }
            .onChange(of: listenOnly) { _, on in
                readerController.blindBlur = on
            }
            .onReceive(NotificationCenter.default.publisher(for: .vocabChanged)) { _ in
                reloadSavedWords()
                readerController.syncVocab()
            }
            .onReceive(NotificationCenter.default.publisher(for: .fontsChanged)) { _ in
                readerController.syncFontsToWebView()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerSettingsChanged)) { _ in
                reloadReadHighlight()
            }
            .onReceive(NotificationCenter.default.publisher(for: .readHighlightChanged)) { _ in
                reloadReadHighlight()
            }
            .task(id: autoTranscribeTaskID) {
                guard allSentences.isEmpty, let cur = hub.issue(issueID) else { return }
                await hub.ensureTranscriptIfNeeded(for: cur)
            }
            .onChange(of: issueID) { previous, nextID in
                stopSubtitleWork(for: previous)
                if let nextIssue = hub.issue(nextID) {
                    wirePodcastReaderCallbacks(nextIssue)
                    loadPodcastMarks(for: nextID)
                    syncPodcastWebDocument(nextIssue)
                }
            }
            .onDisappear {
                #if os(macOS)
                companionLayout.setOpen(false)
                cancelCapsuleHoverTasks()
                #endif
                stopSubtitleWork(for: issueID)
                stopPodcastShadowingPlayback()
                hub.stopVoiceInterrupt(cancel: true)
                hub.stopSpeakingInterruptAnswer()
            }
    }

    private func podcastSheetsView<Content: View>(_ content: Content, issue: PodcastIssue) -> some View {
        content
            .sheet(item: $thoughtMark) { mark in
                #if os(macOS)
                ThoughtSheet(
                    mark: mark,
                    subtitle: issue.showTitle,
                    onCopy: { readerController.copyText($0) },
                    onStyleChange: { readerController.setStyle($0, of: mark) }
                ) { text in
                    readerController.onUpdateMarkNote?(mark, text)
                    thoughtMark = nil
                } cancel: {
                    thoughtMark = nil
                }
                #else
                PhoneThoughtSheet(
                    mark: mark,
                    subtitle: issue.showTitle,
                    onCopy: { readerController.copyText($0) },
                    onStyleChange: { readerController.setStyle($0, of: mark) }
                ) { text in
                    readerController.onUpdateMarkNote?(mark, text)
                    thoughtMark = nil
                } cancel: {
                    thoughtMark = nil
                }
                #endif
            }
            .sheet(item: $webSearchSheet) { req in
                WebSearchSheetView(
                    core: library.core,
                    request: req,
                    onClipToNote: { snippet in
                        TranslatePrefs.copyToClipboard(snippet)
                        showToast(String(localized: "已摘录查词记录"))
                    },
                    onClose: { webSearchSheet = nil }
                )
                #if os(macOS)
                .frame(width: 820, height: 640)
                .background(MacPaperSize(width: 820, height: 640))
                .buttonStyle(.automatic)
                .paperWindow()
                #else
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                #endif
            }
            .yyFilePicker(
                isPresented: $importingSubtitle,
                contentTypes: Self.subtitleContentTypes,
                onPick: { url in
                    Task {
                        let count = await hub.importSubtitle(from: url, for: issueID)
                        #if os(iOS)
                        Library.removeInboxCopy(url)
                        #endif
                        if count > 0 {
                            showToast(String(localized: "已导入字幕（共 \(count) 句），支持逐字逐行跟读"))
                        } else if let note = hub.lastNotice {
                            showToast(note)
                        }
                    }
                },
                onFailure: { error in
                    showToast(Library.message(for: error))
                }
            )
            .shadowingPracticeHost(request: Binding(
                get: { shadowingRequest },
                set: { next in
                    if next == nil { stopPodcastShadowingPlayback() }
                    shadowingRequest = next
                }
            ))
                #if os(macOS)
                .sheet(item: $sharingQuote) { quote in
                    QuoteShareSheet(quote: quote) { sharingQuote = nil }
                        .paperWindow()
                }
                .sheet(isPresented: $fontBookShown) {
                    FontBook(choose: { id in
                        FontRow.add(id)
                        appearance.update { FontShelf.shared.apply(id, to: &$0) }
                        FontShelf.shared.ensure(id)
                    }, current: FontShelf.id(of: appearance.settings))
                    .paperWindow()
                }
                #endif
                .sheet(isPresented: $downloadsManagerShown) {
                    PodcastDownloadsManagerSheet(hub: hub) {
                        downloadsManagerShown = false
                    }
                    #if os(macOS)
                    .paperWindow()
                    #else
                    .presentationDetents([.medium, .large])
                    .presentationBackground(YYColor.bg)
                    #endif
                }
                .sheet(item: $exportTarget) { target in
                    PodcastEpisodeExportSheet(
                        hub: hub,
                        target: target,
                        onToast: { showToast($0) },
                        onClose: { exportTarget = nil }
                    )
                    #if os(macOS)
                    .paperWindow()
                    #else
                    .presentationDetents([.medium])
                    .presentationBackground(YYColor.bg)
                    #endif
                }
                .yySystemTranslationRunner(readerController.translator)
                #if !os(macOS)
                .sheet(item: $multiTranslate) { req in
                    MultiTranslateView(
                        core: library.core,
                        initialText: req.text,
                        bookLanguage: req.bookLanguage,
                        isPhone: true,
                        onSaveThought: { translated in
                            TranslatePrefs.copyToClipboard(translated)
                            showToast(String(localized: "已复制译文，可直接粘贴至想法"))
                        },
                        onSaveVocab: { word, meaning in
                            _ = try? library.core.addWord(
                                word: word,
                                phonetic: nil,
                                meaning: meaning,
                                book: issue.id,
                                section: 0,
                                sentence: 0,
                                context: req.text
                            )
                            NotificationCenter.default.post(name: .vocabChanged, object: nil)
                        },
                        onClose: { multiTranslate = nil },
                        pinned: $translatePinned
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $iosCompanionOpen) {
                    PhoneCompanion(model: readerController, onClose: { iosCompanionOpen = false })
                        .presentationDetents([.medium, .large])
                        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                }
                .sheet(isPresented: $iosNotesOpen) {
                    MediaNotesPanel(
                        paper: currentPaper,
                        tint: tint,
                        marks: podcastMarks,
                        vocabWords: savedVocabWords,
                        onJumpMark: { mark in
                            iosNotesOpen = false
                            if let sec = mark.startSec {
                                if !isActive { hub.start(issue, from: sec) }
                                else { hub.seek(to: sec) }
                            }
                            readerController.scrollToSentence(Int(mark.start.sentence), animated: true, align: "third", markAuto: true)
                        },
                        onEditNote: { mark in
                            iosNotesOpen = false
                            thoughtMark = mark.coreMark
                        },
                        onShareMark: { mark in
                            iosNotesOpen = false
                            sharePodcastQuote(issue, text: mark.text, note: mark.note)
                        },
                        onExportNotes: { exportPodcastNotes(issue) },
                        onDeleteMark: { mark in
                            let next = podcastMarks.filter { $0.id != mark.id }
                            savePodcastMarks(next, for: issue.id)
                        },
                        onClose: { iosNotesOpen = false }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $typesetShown) {
                    ReaderMediaTypesetCard(
                        appearance: appearance,
                        audioFocusKey: "podcast.audioFocus",
                        defaultAudioFocus: false
                    )
                        .presentationDetents([.medium])
                        .presentationDragIndicator(.visible)
                        .presentationBackground(YYColor.card)
                }
                .sheet(isPresented: $listenCardOpen) {
                    PodcastListenCard(
                        hub: hub,
                        issue: issue,
                        hasSentences: !shownSentences.isEmpty,
                        remainingMinutes: remainingMinutesAtRate(displayedTime),
                        listenOnly: listenOnly,
                        coverMode: coverMode,
                        readHighlightStyle: readHighlightStyle,
                        readHighlightColor: readHighlightColor,
                        onUpdateHighlight: { applyReadHighlight($0) },
                        onToggleStepMode: { on in
                            hub.setStepMode(on, for: issue.id)
                            if on && shownSentences.isEmpty {
                                showToast(String(localized: "已开启逐句模式 · 字幕生成就绪后自动生效"))
                            }
                        },
                        onToggleBlind: { toggleBlindListen() },
                        onToggleCover: {
                            listenCardOpen = false
                            withAnimation(YYMotion.standard) { coverMode.toggle() }
                        },
                        onOpenShadowing: {
                            listenCardOpen = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                openPodcastShadowing(issue)
                            }
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(YYColor.card)
                }
                #endif
    }

    #if os(macOS)
    @ViewBuilder
    private var macKeyboardShortcutsOverlay: some View {
        Group {
            Button("搜索") {
                withAnimation(YYMotion.quick) {
                    if coverMode { coverMode = false }
                    readerController.searchShown.toggle()
                }
            }.keyboardShortcut("f", modifiers: [.command])
            Button("下一个搜索结果") {
                if readerController.searchShown { readerController.stepSearchHit(forward: true) }
            }.keyboardShortcut("g", modifiers: [.command])
            Button("上一个搜索结果") {
                if readerController.searchShown { readerController.stepSearchHit(forward: false) }
            }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("书伴") {
                withAnimation(YYMotion.standard) {
                    sidePanel = sidePanel == .companion ? nil : .companion
                }
            }.keyboardShortcut("j", modifiers: [.command])
            Button("笔记") {
                withAnimation(YYMotion.standard) {
                    sidePanel = sidePanel == .notes ? nil : .notes
                }
            }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("目录") {
                withAnimation(YYMotion.standard) {
                    sidePanel = sidePanel == .chapters ? nil : .chapters
                }
            }.keyboardShortcut("t", modifiers: [.command, .option])
            Button("增大字号") {
                appearance.update { $0.fontSize = min(34, $0.fontSize + 1) }
            }.keyboardShortcut("+", modifiers: [.command])
            Button("减小字号") {
                appearance.update { $0.fontSize = max(12, $0.fontSize - 1) }
            }.keyboardShortcut("-", modifiers: [.command])
        }
        .hidden()
    }
    #endif

    #if os(macOS)
    /// Intercepts podcast reader shortcuts at the window / popover level before AppKit/SwiftUI
    /// dispatches arrow keys to `MacShelfView`'s focusable sidebar (`onMoveCommand`).
    private func handleMacKey(_ event: NSEvent, inPopover: Bool) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }

        let responder = event.window?.firstResponder
        if responder is NSText {
            // While typing in the inline interrupt bar, allow Esc (when not cancelling IME composition)
            // to close the interrupt bar; pass all other keys through to the text editor.
            if event.keyCode == 53, interrupting, interruptFocused, !inPopover {
                if let textView = responder as? NSTextView, textView.hasMarkedText() {
                    return false
                }
                closeInterrupt()
                return true
            }
            return false
        }

        if inPopover {
            guard listenCardOpen else { return false }
            if event.keyCode == 53 {
                withAnimation(YYMotion.quick) { listenCardOpen = false }
                return true
            }
            if (event.keyCode == 123 || event.keyCode == 124), responder is NSSlider {
                return false
            }
        } else if event.keyCode == 53 {
            if thoughtMark != nil {
                thoughtMark = nil
                return true
            }
            if multiTranslate != nil {
                multiTranslate = nil
                return true
            }
            if translateShown {
                translateShown = false
                return true
            }
            if readerController.searchShown {
                readerController.closeSearch()
                return true
            }
            if readerController.selection != nil || readerController.openMark != nil || readerController.lookup != nil || readerController.sentenceTranslation != nil {
                readerController.dismissCards()
                return true
            }
            if typesetShown {
                typesetShown = false
                return true
            }
            if moreShown {
                moreShown = false
                return true
            }
            if tocPopoverShown {
                tocPopoverShown = false
                return true
            }
            if listenCardOpen {
                withAnimation(YYMotion.quick) { listenCardOpen = false }
                return true
            }
            if sidePanel != nil {
                withAnimation(YYMotion.standard) { sidePanel = nil }
                return true
            }
            if interrupting {
                closeInterrupt()
                return true
            }
            return false
        }

        guard let issue else { return false }

        switch event.keyCode {
        case 51, 117: // Delete / Forward Delete open mark
            if !inPopover, let target = readerController.openMark?.mark.coreMark ?? readerController.overlappingSelectionMark {
                readerController.deleteMark(target)
                return true
            }
            return false
        case 126: // ↑ previous sentence
            if !shownSentences.isEmpty && hub.stepMode {
                hub.handleStepControl(.previous, for: issue)
                return true
            }
            // Never let ↑ escape to MacShelfView's sidebar navigation while reading an episode.
            return !inPopover
        case 125: // ↓ next sentence
            if !shownSentences.isEmpty && hub.stepMode {
                hub.handleStepControl(.next, for: issue)
                return true
            }
            // Never let ↓ escape to MacShelfView's sidebar navigation while reading an episode.
            return !inPopover
        case 123: // ← replay current sentence
            if !shownSentences.isEmpty && hub.stepMode {
                hub.handleStepControl(.replayCurrent, for: issue)
                return true
            }
            return false
        case 124: // → finish current sentence
            if !shownSentences.isEmpty && hub.stepMode {
                hub.handleStepControl(.finishCurrent, for: issue)
                return true
            }
            return false
        case 49: // Space play / pause
            if hub.stepMode && !shownSentences.isEmpty {
                hub.handleStepControl(.playPause, for: issue)
            } else {
                hub.selectAndPlay(issue)
            }
            return true
        default:
            break
        }

        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "h":
            if !shownSentences.isEmpty {
                triggerClipMoment()
                return true
            }
            return false
        case "[":
            if !shownSentences.isEmpty {
                hub.stepSentence(by: -1, for: issue)
                return true
            }
            return false
        case "]":
            if !shownSentences.isEmpty {
                hub.stepSentence(by: 1, for: issue)
                return true
            }
            return false
        case "i" where !inPopover:
            if interrupting {
                closeInterrupt()
            } else {
                beginInterrupt()
            }
            return true
        case "1", "2", "3", "4":
            if !inPopover, let n = Int(key), (1 ... MarkStyle.colours.count).contains(n) {
                let style = MarkStyle.colours[n - 1]
                if readerController.selection != nil {
                    _ = readerController.mark(style, note: nil)
                    return true
                }
                if let open = readerController.openMark {
                    if open.mark.style == style {
                        readerController.deleteMark(open.mark.coreMark)
                    } else {
                        readerController.setStyle(style, of: open.mark.coreMark)
                    }
                    return true
                }
            }
            if !inPopover, supportsDub(issue) {
                switch key {
                case "1": switchTrack(.original, for: issue); return true
                case "2": switchTrack(.dub, for: issue); return true
                case "3": switchTrack(.coach, for: issue); return true
                default: break
                }
            }
            return false
        default:
            return false
        }
    }
    #endif

    private func stopPodcastShadowingPlayback() {
        let wasShadowing = shadowingRequest != nil || shadowingClipTask != nil || shadowingSavedRate != nil
        shadowingClipTask?.cancel()
        shadowingClipTask = nil
        ShadowingSpeaker.shared.stopSpeech()
        if let saved = shadowingSavedRate {
            shadowingSavedRate = nil
            hub.rate = saved
        }
        if wasShadowing && hub.isPlaying {
            hub.pause()
        }
    }

    private func openPodcastShadowing(_ issue: PodcastIssue) {
        let sentences = shownSentences
        guard !sentences.isEmpty else {
            showToast(String(localized: "字幕生成就绪后即可开启跟读"))
            return
        }
        if interrupting { dismissInterruptWithoutResume() }
        hub.pause()
        let startIdx = sentences.firstIndex(where: { $0.id == currentActiveSentenceID }) ?? 0
        let sentenceByID = Dictionary(uniqueKeysWithValues: sentences.map { ($0.id, $0) })
        let items = sentences.map { s in
            let parts = [PodcastFormat.clock(s.t0), s.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
            return ShadowingPracticeItem(
                id: s.id,
                text: s.textOrig,
                durationSec: max(0.0, s.t1 - s.t0),
                subtitle: parts.joined(separator: " · "),
                translation: s.textTrans
            )
        }
        let req = ShadowingPracticeRequest(
            mode: .stream,
            items: items,
            initialIndex: startIdx,
            fullText: items[startIdx].text,
            contextSentence: nil,
            initialWordInfo: nil,
            language: issue.language,
            dataDir: library.dataDir,
            onPlayOriginal: { item, rate, isWordDrill, progress, onFinish in
                shadowingClipTask?.cancel()
                shadowingClipTask = nil
                ShadowingSpeaker.shared.stopSpeech()
                if isWordDrill {
                    if hub.isPlaying { hub.pause() }
                    let lang = ShadowingTextSplitter.effectiveLanguage(language: issue.language, text: item.text)
                    ShadowingSpeaker.shared.speak(text: item.text, language: lang, voice: nil, rate: rate, onProgress: progress, onFinish: onFinish)
                    return
                }
                guard let target = sentenceByID[item.id] else {
                    onFinish(false)
                    return
                }
                if shadowingSavedRate == nil {
                    shadowingSavedRate = hub.rate
                }
                hub.rate = rate
                hub.jump(to: target, in: issue)
                let span = max(0.35, target.t1 - target.t0)
                let maxWaitSec = max(8.0, span / Double(max(0.5, rate)) + 10.0)
                let deadline = Date().addingTimeInterval(maxWaitSec)
                let startedAt = Date()
                shadowingClipTask = Task { @MainActor in
                    var sawPlaying = false
                    while !Task.isCancelled {
                        if hub.activeIssueID != issue.id {
                            onFinish(false)
                            return
                        }
                        if hub.isPlaying {
                            sawPlaying = true
                            if target.t1 > target.t0, (target.t0...target.t1).contains(hub.currentTime) {
                                progress(.fraction((hub.currentTime - target.t0) / (target.t1 - target.t0)))
                            }
                        }
                        if Date().timeIntervalSince(startedAt) >= 0.12 && hub.currentTime >= target.t1 - 0.04 {
                            hub.pause()
                            onFinish(sawPlaying)
                            return
                        }
                        if sawPlaying && !hub.isPlaying && Date().timeIntervalSince(startedAt) > 0.4 {
                            onFinish(false)
                            return
                        }
                        if Date() >= deadline {
                            hub.pause()
                            onFinish(false)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
            },
            onStopOriginal: {
                stopPodcastShadowingPlayback()
            },
            onLookupWord: { word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return nil }
                if let entry = (try? library.core.lookUp(word: clean)) ?? nil {
                    let sys = SystemDictionary.define(clean)
                    return ShadowingWordInfo(phonetic: sys?.phonetic, meaning: entry.summary)
                }
                if let sys = SystemDictionary.define(clean) {
                    let pos = sys.partOfSpeech.map { "\($0) " } ?? ""
                    return ShadowingWordInfo(phonetic: sys.phonetic, meaning: pos + sys.meaning)
                }
                return nil
            },
            isWordSaved: nil,
            onToggleVocab: nil
        )
        withAnimation(YYMotion.quick) {
            shadowingRequest = req
        }
    }

    // MARK: - Top Bar (Unified with Yuyue Reader Toolbar Chrome)

    @ViewBuilder
    private func topBar(_ issue: PodcastIssue) -> some View {
        #if os(macOS)
        let isPlayingNow = isActive && hub.isPlaying
        let liquid = liquidChosen && LiquidGlass.supported && !currentPaper.isEink
        HStack(spacing: 12) {
            // Left `< 播客` pill matching `ShelfButtonToolbar`
            Button(action: onClose) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.yy(size: 11.5, weight: .semibold))
                    Text("播客")
                        .font(.yy(size: 12.5, weight: .medium))
                }
                .foregroundStyle(currentPaper.ink)
                .padding(.leading, 9)
                .padding(.trailing, 12)
                .frame(height: MacToolbar.capsuleHeight)
                .yyGlass(
                    Capsule(),
                    fill: currentPaper.glass,
                    line: currentPaper.line,
                    shadow: currentPaper.isDark ? 0.3 : 0.06,
                    radius: 7,
                    interactive: true,
                    liquid: liquid
                )
            }
            .buttonStyle(.plain)
            .fixedSize()

            // Flexible middle title (truncates cleanly — NEVER collides with right tool capsule)
            VStack(alignment: .leading, spacing: 1) {
                Text(issue.title)
                    .font(.yy(size: 12.5, weight: .semibold))
                    .foregroundStyle(currentPaper.ink)
                Text(coverMode
                    ? "\(issue.showTitle) · \(String(localized: "只听模式"))"
                    : "\(issue.showTitle) · \(issueSubMeta(issue))")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(currentPaper.ink2)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)

            // Right Yuyue Reader monochrome `GlassTool` capsule (Full Reader Parity!)
            HStack(spacing: MacToolbar.toolSpacing) {
                    podcastTool(
                        isPlayingNow ? String(localized: "暂停") : String(localized: "播放"),
                        isPlayingNow ? "pause.fill" : "play.fill",
                        help: isPlayingNow ? String(localized: "暂停 空格") : String(localized: "播放 空格"),
                        on: isPlayingNow
                    ) {
                        hub.selectAndPlay(issue)
                    }

                    podcastTool(
                        String(localized: "封面只听"),
                        "headphones",
                        help: coverMode ? String(localized: "切回对话文稿") : String(localized: "切换纯听封面模式"),
                        on: coverMode
                    ) {
                        withAnimation(YYMotion.standard) { coverMode.toggle() }
                    }

                    GlassToolDivider(color: currentPaper.line)

                    podcastTool(
                        String(localized: "目录"),
                        "list.bullet",
                        help: String(localized: "节目分章与目录"),
                        on: sidePanel == .chapters
                    ) {
                        withAnimation(YYMotion.standard) {
                            sidePanel = sidePanel == .chapters ? nil : .chapters
                        }
                    }

                    podcastTool(
                        String(localized: "搜索"),
                        "magnifyingglass",
                        help: String(localized: "全稿搜索 ⌘F"),
                        on: readerController.searchShown
                    ) {
                        withAnimation(YYMotion.quick) {
                            if coverMode { coverMode = false }
                            if readerController.searchShown {
                                readerController.closeSearch()
                            } else {
                                readerController.searchShown = true
                            }
                        }
                    }

                    podcastTool(
                        String(localized: "排版"),
                        nil,
                        help: String(localized: "纸色、字体、高亮与排版"),
                        on: typesetShown
                    ) {
                        moreShown = false
                        translateShown = false
                        typesetShown.toggle()
                    }
                    .popover(isPresented: $typesetShown, arrowEdge: .bottom) {
                        ReaderMediaTypesetCard(
                            appearance: appearance,
                            audioFocusKey: "podcast.audioFocus",
                            defaultAudioFocus: false,
                            onOpenFontBook: {
                                typesetShown = false
                                fontBookShown = true
                            }
                        )
                            .presentationBackground(YYColor.card)
                    }

                    let trProg = readerController.translateProgress
                    let trInline: String? = trProg.map {
                        $0.total > 0 ? "\($0.completed)/\($0.total)" : String(localized: "翻译中")
                    }
                    podcastTool(
                        String(localized: "译"),
                        "translate",
                        help: String(localized: "翻译与双语对照"),
                        on: translateShown || readerController.translateMode != .off,
                        loading: readerController.isTranslating,
                        loadingText: trInline
                    ) {
                        typesetShown = false
                        moreShown = false
                        translateShown.toggle()
                    }
                    .popover(isPresented: $translateShown, arrowEdge: .bottom) {
                        let targetInfo = readerController.resolvedTranslateTargetLabel()
                        MacReaderTranslateMenuContent(
                            header: targetInfo.header,
                            selectedMode: readerController.translateMode,
                            selectedTargetLang: readerController.translateTargetLang,
                            defaultTargetLabel: targetInfo.defaultLabel,
                            activeTargetLabel: targetInfo.activeLabel,
                            canUseBaihua: CompanionConfig.current.isReady,
                            supportedLanguages: translateSupportedLanguages(),
                            engines: MultiEngineTranslator.bilingualEngineOptions(core: library.core),
                            selectedEngine: TranslatePrefs.bilingualEngine,
                            width: 236,
                            onSelect: { mode in
                                if coverMode && mode != .off { withAnimation(YYMotion.standard) { coverMode = false } }
                                readerController.setTranslateMode(mode)
                                translateShown = false
                            },
                            onSelectTargetLang: { code in
                                if coverMode { withAnimation(YYMotion.standard) { coverMode = false } }
                                readerController.selectTranslateTargetLang(code)
                                translateShown = false
                            },
                            onSelectEngine: { engineID in
                                if coverMode { withAnimation(YYMotion.standard) { coverMode = false } }
                                readerController.selectBilingualEngine(engineID)
                                translateShown = false
                            }
                        )
                        .presentationBackground(YYColor.card)
                    }

                    GlassToolDivider(color: currentPaper.line)

                    podcastTool(
                        String(localized: "书伴"),
                        "sparkle",
                        help: String(localized: "书伴 AI（自动同步当前声音） ⌘J"),
                        on: sidePanel == .companion
                    ) {
                        withAnimation(YYMotion.standard) {
                            sidePanel = sidePanel == .companion ? nil : .companion
                        }
                    }

                    podcastTool(
                        String(localized: "笔记与书摘"),
                        nil,
                        asset: "tab-notes",
                        help: String(localized: "原声书摘、稍后听与声音卡 ⌘⌥N"),
                        on: sidePanel == .notes
                    ) {
                        withAnimation(YYMotion.standard) {
                            if sidePanel == .notes {
                                sidePanel = nil
                            } else {
                                sidePanel = .notes
                                hasNewClipDot = false
                            }
                        }
                    }

                    podcastTool(
                        String(localized: "更多"),
                        "ellipsis",
                        help: String(localized: "更多控制"),
                        on: moreShown
                    ) {
                        typesetShown = false
                        translateShown = false
                        moreShown.toggle()
                    }
                    .popover(isPresented: $moreShown, arrowEdge: .bottom) {
                        podcastMorePopover(issue)
                            .presentationBackground(YYColor.card)
                    }
                }
                .padding(.horizontal, MacToolbar.capsulePadX)
                .frame(height: MacToolbar.capsuleHeight)
                .yyGlass(
                    Capsule(),
                    fill: currentPaper.glass,
                    line: currentPaper.line,
                    shadow: currentPaper.isDark ? 0.3 : 0.06,
                    radius: 7,
                    interactive: true,
                    liquid: !currentPaper.isEink
                )
                .fixedSize()
        }
        .frame(height: 54)
        .padding(.top, 8)
        .padding(.leading, headerInset > 0 ? 52 : 24)
        .padding(.trailing, 20)
        .background(currentPaper.bg)
        #else
        VStack(spacing: 0) {
            // `.mob-rd-top` unified with Reader paper tokens
            HStack(spacing: 10) {
                Button(action: onClose) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text("播客")
                            .font(.yy(size: 13, weight: .medium))
                    }
                    .foregroundStyle(currentPaper.ink2)
                    .padding(.vertical, 5)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button {
                    withAnimation(YYMotion.standard) { coverMode.toggle() }
                } label: {
                    Image(systemName: coverMode ? "doc.plaintext" : "headphones")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(coverMode ? paperAccent : currentPaper.ink)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coverMode ? Text("显示原文") : Text("封面只听"))

                Button {
                    typesetShown = true
                } label: {
                    Text("Aa")
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(currentPaper.ink)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("排版"))

                subtitleMenuPill(issue)

                Menu {
                    Button {
                        withAnimation(YYMotion.quick) {
                            if coverMode { coverMode = false }
                            readerController.searchShown.toggle()
                        }
                    } label: {
                        Label(String(localized: "搜索文稿"), systemImage: "magnifyingglass")
                    }

                    Menu {
                        Button(String(localized: "原文")) { readerController.setTranslateMode(.off) }
                        Button(String(localized: "双语对照")) {
                            if coverMode { withAnimation(YYMotion.standard) { coverMode = false } }
                            readerController.setTranslateMode(.bilingual)
                        }
                        Button(String(localized: "仅译文")) {
                            if coverMode { withAnimation(YYMotion.standard) { coverMode = false } }
                            readerController.setTranslateMode(.only)
                        }
                    } label: {
                        Label(String(localized: "翻译与双语对照"), systemImage: "translate")
                    }

                    Button { iosCompanionOpen = true } label: {
                        Label(String(localized: "书伴 AI"), systemImage: "sparkle")
                    }

                    Button { iosNotesOpen = true } label: {
                        Label(String(localized: "笔记与划线"), systemImage: "note.text")
                    }

                    Divider()

                    Button {
                        toggleBlindListen()
                    } label: {
                        Label(listenOnly ? String(localized: "关闭擦雾盲听") : String(localized: "开启擦雾盲听"), systemImage: "eye.slash")
                    }
                    Button {
                        let next = !hub.stepMode
                        hub.setStepMode(next, for: issue.id)
                        if next && shownSentences.isEmpty {
                            showToast(String(localized: "已开启逐句模式 · 字幕生成就绪后自动生效"))
                        }
                    } label: {
                        Label(hub.stepMode ? String(localized: "关闭逐句模式") : String(localized: "开启逐句模式"), systemImage: "arrow.down.to.line")
                    }
                    if ShadowingFeature.enabled && !shownSentences.isEmpty {
                        Button {
                            openPodcastShadowing(issue)
                        } label: {
                            Label(String(localized: "跟读练习"), systemImage: "waveform.and.mic")
                        }
                    }
                    Divider()
                    let isDownloaded = hub.isAudioDownloaded(for: issue)
                    let canRemoveCache = hub.canRemoveDownloadedAudio(for: issue.id)
                    let isDownloadingAudio = hub.downloadingAudioIDs.contains(issue.id)
                    let hasAudio = (issue.localAudioPath?.isEmpty == false) || (issue.audioUrl?.isEmpty == false)
                    if hasAudio && !isDownloaded {
                        Button {
                            downloadPodcastAudio(issue)
                        } label: {
                            Label(
                                isDownloadingAudio ? String(localized: "正在下载音频…") : String(localized: "下载音频"),
                                systemImage: "arrow.down.circle"
                            )
                        }
                        .disabled(isDownloadingAudio)
                    } else if canRemoveCache {
                        Button(role: .destructive) {
                            hub.removeDownloadedAudio(issue.id)
                            showToast(String(localized: "已移除离线音频"))
                        } label: {
                            Label(String(localized: "移除离线音频"), systemImage: "trash")
                        }
                    }
                    if hasAudio || !shownSentences.isEmpty {
                        Button {
                            exportTarget = PodcastExportTarget(hub: hub, issue: issue, hasTranscript: !shownSentences.isEmpty)
                        } label: {
                            Label(String(localized: "导出音频与字幕"), systemImage: "square.and.arrow.up")
                        }
                    }
                    Button {
                        downloadsManagerShown = true
                    } label: {
                        Label(String(localized: "下载与字幕管理"), systemImage: "folder")
                    }
                    Divider()
                    Button {
                        stopPodcastShadowingPlayback()
                        shadowingRequest = nil
                        if interrupting { closeInterrupt() } else { beginInterrupt() }
                    } label: {
                        Label(interrupting ? String(localized: "结束插话追问") : String(localized: "插话追问"), systemImage: "mic")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(currentPaper.ink)
                        .frame(width: 30, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(currentPaper.bg)
            .overlay(alignment: .bottom) {
                Rectangle().fill(currentPaper.line).frame(height: 0.5)
            }

            // `.mob-rd-track`: only shown for bilingual track switch or studio/empty subtitle status
            if !coverMode && (supportsDub(issue) || shownSentences.isEmpty || issue.studioKind != nil) {
                HStack(spacing: 8) {
                    if supportsDub(issue) {
                        readerTrackSwitch(issue)
                    } else {
                        Text(studioAccentNote(issue))
                            .font(.yy(size: 11.5))
                            .foregroundStyle(currentPaper.ink2)
                    }
                    Spacer(minLength: 6)
                    if supportsDub(issue) {
                        Text("同句无缝切轨")
                            .font(.yy(size: 11))
                            .foregroundStyle(currentPaper.ink2.opacity(0.75))
                    } else if shownSentences.isEmpty {
                        let subBusy = hub.isTranscribingIssueID == issue.id || hub.fetchingTranscriptIssueID == issue.id
                        Text(subBusy ? String(localized: "正在自动生成字幕…") : String(localized: "无字幕时自动生成"))
                            .font(.yy(size: 11))
                            .foregroundStyle(subBusy ? paperAccent : currentPaper.ink2.opacity(0.75))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(currentPaper.bg)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(currentPaper.line).frame(height: 0.5)
                }
            }
        }
        #endif
    }

    /// Airy Editorial Listen-Only Stage (「清透访谈录」只听模式):
    /// Frosted show emblem with subtle ambient halo, clean modern title, live current-speaker
    /// translucent card (respecting blind-blur), and crisp capsule actions.
    private func podcastCoverStage(_ issue: PodcastIssue) -> some View {
        let spoken = shownSentences.filter { $0.skipReason == nil }
        let activeSentence = spoken.first(where: { $0.id == currentActiveSentenceID }) ?? spoken.first
        let isPlayingNow = isActive && hub.isPlaying
        let activeLine = activeSentence.map { turnDisplay(for: $0, issue: issue).main }
        let activeSpeaker = activeSentence.map { speakerMeta(for: $0, issue: issue).name }
        let activeClock = activeSentence.map { PodcastFormat.clock($0.t0) }
        let haloColor = ReaderMediaPalette.accent(for: currentPaper, tint: tint)
        let cardFill = currentPaper.isDark ? Color.white.opacity(0.05) : Color.white.opacity(0.86)
        let washFill = haloColor.opacity(currentPaper.isDark ? 0.16 : 0.11)
        let washEdge = haloColor.opacity(currentPaper.isDark ? 0.32 : 0.26)

        return ZStack {
            if !currentPaper.isEink {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [haloColor.opacity(isPlayingNow ? 0.14 : 0.07), .clear],
                            center: .center,
                            startRadius: 12,
                            endRadius: 150
                        )
                    )
                    .frame(width: 280, height: 280)
                    .offset(y: -84)
                    .allowsHitTesting(false)
                    .animation(YYMotion.standard, value: isPlayingNow)
            }

            VStack(spacing: 18) {
                PodcastShowMark(
                    title: issue.studioKind != nil ? String(localized: "书房电台") : issue.showTitle,
                    artworkURL: issue.artworkUrl,
                    isStudio: issue.studioKind != nil,
                    size: 128
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(currentPaper.line, lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(currentPaper.isDark ? 0.36 : 0.08), radius: 22, y: 10)

                VStack(spacing: 5) {
                    Text(issue.title)
                        .font(.yy(size: 19, weight: .semibold))
                        .foregroundStyle(currentPaper.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: 460)

                    Text("\(issue.showTitle) · \(issueSubMeta(issue))")
                        .font(.yy(size: 12.5))
                        .foregroundStyle(currentPaper.ink2)
                        .lineLimit(1)
                }

                if let activeLine, !activeLine.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            if let activeSpeaker, !activeSpeaker.isEmpty {
                                Text(activeSpeaker)
                                    .font(.yy(size: 11, weight: .semibold))
                                    .foregroundStyle(currentPaper.isEink ? currentPaper.ink : haloColor)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(currentPaper.isEink ? .clear : washFill, in: Capsule())
                                    .overlay(Capsule().strokeBorder(currentPaper.isEink ? currentPaper.ink : .clear, lineWidth: 0.75))
                            }
                            Spacer(minLength: 8)
                            if let activeClock {
                                Text(activeClock)
                                    .font(.yy(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(currentPaper.ink2)
                            }
                            if isPlayingNow && !currentPaper.isEink {
                                SpeakingBars(paused: false)
                                    .frame(width: 12, height: 10)
                            }
                        }

                        Text(activeLine)
                            .font(.yy(size: 14.5))
                            .foregroundStyle(currentPaper.ink)
                            .lineSpacing(6)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                            .blur(radius: listenOnly ? 6 : 0)
                            .opacity(listenOnly ? 0.55 : 1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .frame(maxWidth: 460, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(currentPaper.line, lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(currentPaper.isDark ? 0.24 : 0.05), radius: 14, y: 5)
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .onTapGesture {
                        if listenOnly { toggleBlindListen() }
                    }
                } else {
                    Text(hub.isTranscribingIssueID == issue.id
                        ? (hub.transcribeStatus ?? String(localized: "正在本机生成逐字字幕…"))
                        : String(localized: "轻按下方播放开始收听本期节目"))
                        .font(.yy(size: 12.5))
                        .foregroundStyle(currentPaper.ink2)
                }

                HStack(spacing: 10) {
                    Button {
                        triggerClipMoment()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: clipFlash ? "bookmark.fill" : "bookmark")
                                .font(.yy(size: 11.5, weight: .medium))
                            Text("原声划线")
                                .font(.yy(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(currentPaper.isEink ? currentPaper.ink : haloColor)
                        .padding(.horizontal, 15)
                        .frame(height: 32)
                        .background(currentPaper.isEink ? .clear : washFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(currentPaper.isEink ? currentPaper.ink : washEdge, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(YYMotion.standard) { coverMode = false }
                    } label: {
                        Text("显示原文")
                            .font(.yy(size: 12.5, weight: .medium))
                            .foregroundStyle(currentPaper.ink)
                            .padding(.horizontal, 15)
                            .frame(height: 32)
                            .background(cardFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(currentPaper.line, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 52)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    #if os(macOS)
    private func podcastTool(_ title: String, _ symbol: String?, asset: String? = nil, help: String, on: Bool, loading: Bool = false, loadingText: String? = nil, action: @escaping () -> Void) -> some View {
        let accent = ReaderMediaPalette.accent(for: currentPaper, tint: tint)
        return GlassTool(
            title: title,
            symbol: symbol,
            asset: asset,
            help: help,
            on: on,
            loading: loading,
            loadingText: loadingText,
            accent: accent,
            soft: ReaderMediaPalette.accentWash(for: currentPaper, tint: tint),
            ink: currentPaper.ink,
            action: action
        )
    }

    /// Unified macOS Reader Side Panel (`目录` or `笔记/书摘`) placed in the HStack beside the page,
    /// matching `MacReaderView` and `AudiobookScreen` without overlapping transcript text.
    @ViewBuilder
    private func macSidePanelView(_ kind: PodcastSidePanel, issue: PodcastIssue) -> some View {
        switch kind {
        case .chapters:
            let segs = playerSegments(for: issue)
            let curSegID = activeSegment(in: segs, at: displayedTime)?.id
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("目录")
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    if segs.count > 1 {
                        Text("\(segs.count)")
                            .font(.yy(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer()
                    Button {
                        withAnimation(YYMotion.standard) { sidePanel = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "收起面板 Esc"))
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if segs.count <= 1 {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("本期节目未提供分章时间戳")
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t2)
                                Text("可直接点击左侧任意句子跳播，或拖动底部胶囊里的进度条定位。")
                                    .font(.yy(size: 11))
                                    .foregroundStyle(YYColor.t3)
                                    .lineSpacing(3)
                            }
                            .padding(.vertical, 16)
                        } else {
                            ForEach(Array(segs.enumerated()), id: \.element.id) { i, seg in
                                let isCur = seg.id == curSegID
                                Button {
                                    if !isActive { hub.start(issue, from: seg.startSec) }
                                    else { hub.seek(to: seg.startSec) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if seg.isAd {
                                            Text("赞助")
                                                .font(.yy(size: 10, weight: .medium))
                                                .foregroundStyle(YYColor.t3)
                                                .frame(width: 24, alignment: .leading)
                                        } else if let tIdx = seg.topicIndex {
                                            Text(String(format: "%02d", tIdx))
                                                .font(.yy(size: 10.5, weight: isCur ? .semibold : .regular))
                                                .monospacedDigit()
                                                .foregroundStyle(isCur ? tint.accent : YYColor.t3)
                                                .frame(width: 24, alignment: .leading)
                                        }
                                        Text(seg.title)
                                            .font(.yy(size: 12, weight: isCur ? .semibold : .regular))
                                            .foregroundStyle(seg.isAd ? YYColor.t3 : (isCur ? tint.accent : YYColor.t1))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 8)
                                        Text(PodcastFormat.clock(seg.startSec))
                                            .font(.yy(size: 10.5))
                                            .monospacedDigit()
                                            .foregroundStyle(YYColor.t3)
                                    }
                                    .padding(.vertical, 9)
                                    .contentShape(.rect)
                                    .overlay(alignment: .top) {
                                        if i > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.never)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .yyFloatCard(
                .rect(cornerRadius: YYRadius.card),
                shadow: currentPaper.isDark ? YYShadow.floatDark : YYShadow.floatLight
            )

        case .notes:
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    YYSegments(
                        items: [
                            (PodcastNotesSubMode.episode, String(localized: "本集划线")),
                            (PodcastNotesSubMode.shelf, String(localized: "书摘与声卡")),
                        ],
                        selection: $notesSubMode,
                        counts: [.episode: podcastMarks.count, .shelf: issueClips.count],
                        small: true
                    )
                    Button {
                        withAnimation(YYMotion.standard) { sidePanel = nil }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 24, height: 24)
                            .background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.92))
                    .help(String(localized: "收起面板 Esc"))
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                if notesSubMode == .episode {
                    MediaNotesPanel(
                        paper: currentPaper,
                        tint: tint,
                        marks: podcastMarks,
                        vocabWords: savedVocabWords,
                        embedded: true,
                        onJumpMark: { mark in
                            if let sec = mark.startSec {
                                if !isActive { hub.start(issue, from: sec) }
                                else { hub.seek(to: sec) }
                            }
                            readerController.scrollToSentence(Int(mark.start.sentence), animated: true, align: "third", markAuto: true)
                        },
                        onEditNote: { mark in
                            thoughtMark = mark.coreMark
                        },
                        onShareMark: { mark in
                            sharePodcastQuote(issue, text: mark.text, note: mark.note)
                        },
                        onExportNotes: { exportPodcastNotes(issue) },
                        onDeleteMark: { mark in
                            let next = podcastMarks.filter { $0.id != mark.id }
                            savePodcastMarks(next, for: issue.id)
                        },
                        onClose: { withAnimation(YYMotion.standard) { sidePanel = nil } }
                    )
                } else {
                    PodcastDrawerContentView(
                        library: library,
                        tab: $drawerTab,
                        onOpenIssue: { targetID in
                            withAnimation(YYMotion.standard) { sidePanel = nil }
                            if targetID != issue.id {
                                onSelectIssue?(targetID)
                            }
                        },
                        onClose: {
                            withAnimation(YYMotion.standard) { sidePanel = nil }
                        }
                    )
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .yyFloatCard(
                .rect(cornerRadius: YYRadius.card),
                shadow: currentPaper.isDark ? YYShadow.floatDark : YYShadow.floatLight
            )

        case .companion:
            EmptyView()
        }
    }

    private func podcastMorePopover(_ issue: PodcastIssue) -> some View {
        let isBusy = hub.isTranscribingIssueID == issue.id || hub.fetchingTranscriptIssueID == issue.id
        let hasAudio = (issue.localAudioPath?.isEmpty == false) || (issue.audioUrl?.isEmpty == false)
        return ReaderMediaMorePopover(
            appearance: appearance,
            listenOnly: $coverMode,
            onExportNotes: podcastMarks.isEmpty ? nil : { exportPodcastNotes(issue) },
            dismiss: { moreShown = false }
        ) { pal in
            MacPopoverActionRow(
                icon: "bookmark",
                iconColor: pal.ink2,
                title: String(localized: "记下此刻原声书摘"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                Text("H")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(pal.ink3)
            } action: {
                moreShown = false
                triggerClipMoment()
            }

            MacPopoverToggleRow(
                icon: "eye.slash",
                title: String(localized: "擦雾盲听"),
                shortcut: nil,
                isOn: listenOnly,
                ink: pal.ink,
                ink2: pal.ink2,
                ink3: pal.ink3,
                hoverBg: pal.rowHover,
                onTrack: pal.onTrack,
                onKnob: pal.onKnob,
                offTrack: pal.offTrack
            ) {
                toggleBlindListen()
            }

            MacPopoverToggleRow(
                icon: "arrow.down.to.line",
                title: String(localized: "逐句模式"),
                shortcut: nil,
                isOn: hub.stepMode,
                ink: pal.ink,
                ink2: pal.ink2,
                ink3: pal.ink3,
                hoverBg: pal.rowHover,
                onTrack: pal.onTrack,
                onKnob: pal.onKnob,
                offTrack: pal.offTrack
            ) {
                let next = !hub.stepMode
                hub.setStepMode(next, for: issue.id)
                if next && shownSentences.isEmpty {
                    showToast(String(localized: "已开启逐句模式 · 字幕生成就绪后自动生效"))
                }
            }

            if !shownSentences.isEmpty {
                MacPopoverToggleRow(
                    icon: "sparkles",
                    title: String(localized: "去口水顺读"),
                    shortcut: nil,
                    isOn: readerController.cleanFillers,
                    ink: pal.ink,
                    ink2: pal.ink2,
                    ink3: pal.ink3,
                    hoverBg: pal.rowHover,
                    onTrack: pal.onTrack,
                    onKnob: pal.onKnob,
                    offTrack: pal.offTrack
                ) {
                    readerController.cleanFillers.toggle()
                }
            }

            if !highlightIDs.isEmpty {
                MacPopoverToggleRow(
                    icon: "star",
                    title: String(localized: "只看原声精华"),
                    shortcut: nil,
                    isOn: edition == .highlights,
                    ink: pal.ink,
                    ink2: pal.ink2,
                    ink3: pal.ink3,
                    hoverBg: pal.rowHover,
                    onTrack: pal.onTrack,
                    onKnob: pal.onKnob,
                    offTrack: pal.offTrack
                ) {
                    let next: PodcastEdition = (edition == .full) ? .highlights : .full
                    withAnimation(YYMotion.quick) { edition = next }
                    hub.setViewMode(issueID: issue.id, edition: next, track: track)
                }
            }

            if ShadowingFeature.enabled && !shownSentences.isEmpty {
                MacPopoverActionRow(
                    icon: "waveform.and.mic",
                    iconColor: pal.ink2,
                    title: String(localized: "跟读练习"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9, weight: .semibold))
                        .foregroundStyle(pal.ink3)
                } action: {
                    moreShown = false
                    openPodcastShadowing(issue)
                }
            }

            if hasAudio {
                MacPopoverActionRow(
                    icon: isBusy ? "stop.circle" : "waveform",
                    iconColor: isBusy ? YYColor.danger : pal.ink2,
                    title: isBusy
                        ? String(localized: "取消生成字幕")
                        : (shownSentences.isEmpty ? String(localized: "生成逐字字幕") : String(localized: "重新生成字幕")),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    EmptyView()
                } action: {
                    moreShown = false
                    if isBusy {
                        hub.cancelTranscription()
                        showToast(String(localized: "已取消生成字幕"))
                    } else {
                        generateSubtitles(for: issue.id)
                    }
                }
            }

            if let remoteURL = issue.transcriptUrl, !remoteURL.isEmpty {
                MacPopoverActionRow(
                    icon: "arrow.down.circle",
                    iconColor: pal.ink2,
                    title: String(localized: "拉取节目官方字幕"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    EmptyView()
                } action: {
                    moreShown = false
                    subtitleRequest?.cancel()
                    subtitleRequest = Task {
                        await hub.fetchRemoteTranscript(
                            for: issue.id,
                            urlString: remoteURL,
                            mime: issue.transcriptMime ?? remoteURL
                        )
                        guard !Task.isCancelled else { return }
                        if let note = hub.lastNotice { showToast(note) }
                    }
                }
            }

            MacPopoverActionRow(
                icon: "doc.text",
                iconColor: pal.ink2,
                title: String(localized: "导入本地字幕…"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                Text("SRT / VTT")
                    .font(.yy(size: 10))
                    .foregroundStyle(pal.ink3)
            } action: {
                moreShown = false
                importingSubtitle = true
            }

            let isDownloaded = hub.isAudioDownloaded(for: issue)
            let canRemoveCache = hub.canRemoveDownloadedAudio(for: issue.id)
            let isDownloadingAudio = hub.downloadingAudioIDs.contains(issue.id)
            if hasAudio && !isDownloaded {
                MacPopoverActionRow(
                    icon: "arrow.down.circle",
                    iconColor: pal.ink2,
                    title: String(localized: "下载音频"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    if isDownloadingAudio {
                        let pct = Int(((hub.audioDownloadProgress[issue.id] ?? 0) * 100).rounded())
                        Text("\(pct)%")
                            .font(.yy(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(pal.ink3)
                    }
                } action: {
                    moreShown = false
                    downloadPodcastAudio(issue)
                }
            } else if isDownloaded {
                MacPopoverActionRow(
                    icon: canRemoveCache ? "trash" : "checkmark.circle",
                    iconColor: canRemoveCache ? YYColor.danger : YYColor.ok,
                    title: canRemoveCache ? String(localized: "移除离线音频") : String(localized: "已下载离线音频"),
                    ink: canRemoveCache ? YYColor.danger : pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    if canRemoveCache {
                        Text("已下载离线音频")
                            .font(.yy(size: 10))
                            .foregroundStyle(YYColor.ok)
                    }
                } action: {
                    moreShown = false
                    if canRemoveCache {
                        hub.removeDownloadedAudio(issue.id)
                        showToast(String(localized: "已移除离线音频"))
                    }
                }
            }

            let hasSub = !shownSentences.isEmpty
            if hasAudio || hasSub {
                let target = PodcastExportTarget(hub: hub, issue: issue, hasTranscript: hasSub)
                let trailingHint: String = if hasAudio && hasSub {
                    "\(target.audioFormatBadge) / LRC"
                } else if hasAudio {
                    target.audioFormatBadge
                } else {
                    "LRC"
                }
                MacPopoverActionRow(
                    icon: "square.and.arrow.up",
                    iconColor: pal.ink2,
                    title: String(localized: "导出音频与字幕"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    HStack(spacing: 4) {
                        Text(trailingHint)
                            .font(.yy(size: 11))
                            .foregroundStyle(pal.ink3)
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9.5, weight: .semibold))
                            .foregroundStyle(pal.ink3)
                    }
                } action: {
                    moreShown = false
                    exportTarget = target
                }
            }

            MacPopoverActionRow(
                icon: "folder",
                iconColor: pal.ink2,
                title: String(localized: "下载与字幕管理"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                EmptyView()
            } action: {
                moreShown = false
                downloadsManagerShown = true
            }

            MacPopoverActionRow(
                icon: "mic",
                iconColor: interrupting ? paperAccent : pal.ink2,
                title: interrupting ? String(localized: "结束插话追问") : String(localized: "插话追问"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                Text("I")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(pal.ink3)
            } action: {
                moreShown = false
                stopPodcastShadowingPlayback()
                shadowingRequest = nil
                if interrupting { closeInterrupt() } else { beginInterrupt() }
            }
        }
    }
    #endif

    private func downloadPodcastAudio(_ issue: PodcastIssue) {
        Task {
            do {
                _ = try await hub.downloadEpisodeAudio(issue)
                showToast(String(localized: "已下载离线音频"))
            } catch {
                showToast(Library.userMessage(for: error, fallback: String(localized: "下载音频失败，请重试")))
            }
        }
    }

    private func toggleBlindListen() {
        withAnimation(YYMotion.quick) {
            listenOnly.toggle()
        }
    }

    private func stopSubtitleWork(for id: String) {
        subtitleRequest?.cancel()
        subtitleRequest = nil
        hub.cancelTranscription(for: id)
    }

    private func generateSubtitles(for id: String) {
        guard let job = hub.startTranscription(issueID: id) else { return }
        subtitleRequest?.cancel()
        subtitleRequest = Task {
            await job.value
            guard !Task.isCancelled, !job.isCancelled else { return }
            if let note = hub.lastNotice { showToast(note) }
        }
    }

    private func subtitleMenuPill(_ issue: PodcastIssue) -> some View {
        let isBusy = hub.isTranscribingIssueID == issue.id || hub.fetchingTranscriptIssueID == issue.id
        let hasAudio = (issue.localAudioPath?.isEmpty == false) || (issue.audioUrl?.isEmpty == false)
        let title = isBusy ? String(localized: "字幕生成中…") : String(localized: "字幕")
        return Menu {
            if hasAudio {
                if hub.isTranscribingIssueID == issue.id {
                    Button(role: .destructive) {
                        hub.cancelTranscription()
                        showToast(String(localized: "已取消生成字幕"))
                    } label: {
                        Label(String(localized: "取消生成字幕"), systemImage: "xmark.circle")
                    }
                } else {
                    Button {
                        generateSubtitles(for: issue.id)
                    } label: {
                        Label(
                            shownSentences.isEmpty
                                ? String(localized: "立即生成逐字字幕")
                                : String(localized: "重新生成逐字字幕"),
                            systemImage: "waveform"
                        )
                    }
                }
            }

            if let remoteURL = issue.transcriptUrl, !remoteURL.isEmpty {
                Button {
                    subtitleRequest?.cancel()
                    subtitleRequest = Task {
                        await hub.fetchRemoteTranscript(
                            for: issue.id,
                            urlString: remoteURL,
                            mime: issue.transcriptMime ?? remoteURL
                        )
                        guard !Task.isCancelled else { return }
                        if let note = hub.lastNotice { showToast(note) }
                    }
                } label: {
                    Label(String(localized: "拉取节目官方字幕"), systemImage: "arrow.down.circle")
                }
            }

            Divider()

            Button {
                importingSubtitle = true
            } label: {
                Label(String(localized: "改用本地字幕文件（SRT / VTT / LRC / JSON）…"), systemImage: "doc.text")
            }
        } label: {
            HStack(spacing: 4.5) {
                PodcastGlyphView(glyph: .transcriptLines, size: 11.5, lineWidth: 1.4)
                Text(title)
                    .font(.yy(size: 11.5, weight: isBusy ? .medium : .regular))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(isBusy ? tint.accent : YYColor.t1)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(YYColor.card))
            .overlay(Capsule().strokeBorder(PodcastStyle.pillBorder(scheme), lineWidth: 0.5))
            .shadow(color: PodcastStyle.pillShadow(scheme), radius: 1.5, y: 1)
            .contentShape(Capsule())
        }
        #if os(macOS)
        .menuStyle(.button)
        #endif
        .buttonStyle(.plain)
    }

    private func reloadReadHighlight() {
        let s = (try? library.core.readerSettings()) ?? .standard
        readHighlightStyle = s.readHighlight ?? .text
        readHighlightColor = s.readHighlightColor
    }

    private func applyReadHighlight(_ edit: (inout ReaderSettings) -> Void) {
        var next = (try? library.core.readerSettings()) ?? .standard
        edit(&next)
        readHighlightStyle = next.readHighlight ?? .text
        readHighlightColor = next.readHighlightColor
        try? library.core.setReaderSettings(settings: next)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
        NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
    }

    private func remainingMinutesAtRate(_ liveTime: Double) -> Int {
        let leftSec = max(0, totalDuration - liveTime)
        return max(1, Int((leftSec / Double(max(0.5, hub.rate)) / 60.0).rounded()))
    }

    /// Unified bottom-player button that pops up the Book-Reader-identical `PodcastListenCard`
    /// (speed slider, 朗读高亮 visual subpage, 逐句模式 / 盲听 tiles) using Book Reader's quiet
    /// recessed neutral pill styling (no speed number clutter).
    private func listenCardTriggerButton(_ issue: PodcastIssue, liveTime: Double) -> some View {
        let paper = currentPaper
        let isHovered = hoveredControl == "listenCard"
        let stepOn = hub.stepMode && !shownSentences.isEmpty
        let isPlayingNow = isActive && hub.isPlaying
        let accent = paper.isEink ? paper.ink : tint.accent
        let fill: Color = if listenCardOpen {
            paper.line.opacity(0.85)
        } else if isHovered {
            paper.ink.opacity(paper.isDark ? 0.13 : 0.085)
        } else {
            paper.isEink ? paper.bg : paper.ink.opacity(paper.isDark ? 0.07 : 0.045)
        }
        let borderColor: Color = paper.isEink
            ? paper.line
            : paper.ink.opacity(paper.isDark ? 0.10 : 0.06)

        let labelText: String = if stepOn && listenOnly {
            "\(String(localized: "逐句")) · \(String(localized: "盲听"))"
        } else if stepOn {
            String(localized: "逐句模式")
        } else if listenOnly {
            String(localized: "盲听")
        } else {
            String(localized: "播客")
        }

        let btn = Button {
            withAnimation(YYMotion.quick) {
                listenCardOpen.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                if stepOn {
                    Image(systemName: "arrow.down.to.line")
                        .font(.yy(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                } else if listenOnly {
                    Image(systemName: "eye.slash")
                        .font(.yy(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                } else if isPlayingNow {
                    SpeakingBars(paused: false)
                        .frame(width: 11, height: 10)
                } else {
                    Image(systemName: "headphones")
                        .font(.yy(size: 10, weight: .semibold))
                        .foregroundStyle(paper.ink2)
                }
                Text(labelText)
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.up")
                    .font(.yy(size: 9, weight: .semibold))
                    .foregroundStyle(paper.ink2.opacity(0.85))
                    .rotationEffect(.degrees(listenCardOpen ? 180 : 0))
                    .animation(YYMotion.quick, value: listenCardOpen)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        #if os(macOS)
        .onHover { over in hoveredControl = over ? "listenCard" : (hoveredControl == "listenCard" ? nil : hoveredControl) }
        .animation(YYMotion.quick, value: isHovered)
        .help(String(localized: "播客：速度、音量、朗读高亮、逐句模式、盲听"))
        .popover(isPresented: $listenCardOpen, arrowEdge: .top) {
            PodcastListenCard(
                hub: hub,
                issue: issue,
                hasSentences: !shownSentences.isEmpty,
                remainingMinutes: remainingMinutesAtRate(liveTime),
                listenOnly: listenOnly,
                readHighlightStyle: readHighlightStyle,
                readHighlightColor: readHighlightColor,
                onUpdateHighlight: { applyReadHighlight($0) },
                onToggleStepMode: { on in
                    hub.setStepMode(on, for: issue.id)
                    if on && shownSentences.isEmpty {
                        showToast(String(localized: "已开启逐句模式 · 字幕生成就绪后自动生效"))
                    }
                },
                onToggleBlind: { toggleBlindListen() },
                onOpenShadowing: {
                    listenCardOpen = false
                    openPodcastShadowing(issue)
                }
            )
            .presentationBackground(YYColor.card)
        }
        #endif
        return btn
    }

    /// `.seg-switch`: `height: 26pt` (`22pt` inner pill + `2pt` padding), exact prototype proportions.
    private func readerTrackSwitch(_ issue: PodcastIssue) -> some View {
        let origTitle = issue.language.lowercased().hasPrefix("en")
            ? String(localized: "英文原声")
            : String(localized: "原声")
        let options: [(PodcastTrack, String)] = [
            (.original, origTitle),
            (.dub, String(localized: "原声线中文")),
            (.coach, String(localized: "双语助教")),
        ]
        return HStack(spacing: 2) {
            ForEach(options, id: \.0) { item, label in
                let isOn = track == item
                Button {
                    switchTrack(item, for: issue)
                } label: {
                    Text(label)
                        .font(.yy(size: 11, weight: isOn ? .semibold : .medium))
                        .foregroundStyle(isOn ? tint.accent : YYColor.t3)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background {
                            if isOn {
                                Capsule()
                                    .fill(YYColor.card)
                                    .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                                    .shadow(color: PodcastStyle.pillShadow(scheme), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "readerTrackPill", in: readerTrackNS)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(YYColor.inset, in: Capsule())
        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func switchTrack(_ newTrack: PodcastTrack, for issue: PodcastIssue) {
        withAnimation(YYMotion.quick) {
            track = newTrack
        }
        hub.setViewMode(issueID: issue.id, edition: edition, track: newTrack)
        if let updated = hub.issue(issue.id) {
            hub.setTrack(newTrack, for: updated)
        }
        showToast(String(localized: "同句无缝切换：\(readerTrackLabel(newTrack, for: issue))"))
    }

    private func readerTrackLabel(_ t: PodcastTrack, for issue: PodcastIssue? = nil) -> String {
        switch t {
        case .original:
            if let issue, !issue.language.lowercased().hasPrefix("en") {
                return String(localized: "原声")
            }
            return String(localized: "英文原声")
        case .dub:
            return String(localized: "原声线中文")
        case .coach:
            return String(localized: "双语助教")
        }
    }

    private func supportsDub(_ issue: PodcastIssue) -> Bool {
        #if DEBUG
        if let dbg = UserDefaults.standard.string(forKey: "debugPodcast"),
           dbg == "reader-coach" || dbg == "reader-orig" {
            return true
        }
        #endif
        return hub.supportsTrackSwitch(issue)
    }

    private func studioAccentNote(_ issue: PodcastIssue) -> String {
        if let kind = issue.studioKind {
            return "\(kind.title) · 防剧透锁"
        }
        return shownSentences.isEmpty ? String(localized: "原声播放中") : String(localized: "原声 · 逐字稿对齐")
    }

    private func issueSubMeta(_ issue: PodcastIssue) -> String {
        let mins = max(1, Int(round(totalDuration / 60)))
        if issue.studioKind != nil {
            return String(localized: "\(mins) 分 · 防剧透")
        }
        let speakers = Set(
            allSentences
                .filter { $0.skipReason == nil }
                .compactMap { $0.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        ).count
        if speakers > 1 {
            return String(localized: "\(mins) 分 · 已识 \(speakers) 位声纹")
        }
        return shownSentences.isEmpty
            ? String(localized: "\(mins) 分 · 原声播放")
            : String(localized: "\(mins) 分 · 逐字稿就绪")
    }

    // MARK: - Unified WebView Editorial Sheet, Topic Ribbon & Digest Map

    private func podcastMarksFileURL(for id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return library.dataDir
            .appending(path: "podcasts/marks", directoryHint: .isDirectory)
            .appending(path: "\(safe).json")
    }

    private func loadPodcastMarks(for id: String) {
        let url = podcastMarksFileURL(for: id)
        if let data = try? Data(contentsOf: url),
           let loaded = try? JSONDecoder().decode([StoredPodcastMark].self, from: data) {
            podcastMarks = loaded.map(\.asMediaMark)
        } else {
            podcastMarks = []
        }
        readerController.syncMarks(podcastMarks)
    }

    private func savePodcastMarks(_ marks: [MediaReaderMark], for id: String) {
        podcastMarks = marks
        readerController.syncMarks(marks)
        let url = podcastMarksFileURL(for: id)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(marks.map(StoredPodcastMark.init)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func spokenSentences(for issue: PodcastIssue) -> [MagazineSentence] {
        shownSentences.filter { $0.skipReason == nil }
    }

    private func podcastTranscriptWindow(_ issue: PodcastIssue) -> String {
        let spoken = spokenSentences(for: issue)
        guard !spoken.isEmpty else { return issue.summary }
        let idx = spoken.firstIndex(where: { $0.id == currentActiveSentenceID }) ?? 0
        let lo = max(0, idx - 4)
        let hi = min(spoken.count - 1, idx + 4)
        return spoken[lo...hi].map { turnDisplay(for: $0, issue: issue).main }.joined(separator: "\n")
    }

    private func wirePodcastReaderCallbacks(_ issue: PodcastIssue) {
        readerController.onSeekSentence = { idx in
            let spoken = spokenSentences(for: issue)
            guard spoken.indices.contains(idx) else { return }
            hub.jump(to: spoken[idx], in: issue)
        }
        readerController.onSaveMark = { sel, style, note in
            let spoken = spokenSentences(for: issue)
            let sent = spoken[safe: sel.start.s]
            let newMark = MediaReaderMark(
                id: UUID().uuidString,
                section: 0,
                start: TextPoint(sentence: UInt32(max(0, sel.start.s)), offset: UInt32(max(0, sel.start.o))),
                end: TextPoint(sentence: UInt32(max(0, sel.end.s)), offset: UInt32(max(0, sel.end.o))),
                text: sel.text,
                style: style,
                note: note,
                startSec: sent?.t0,
                endSec: sent?.t1,
                createdAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            var next = podcastMarks
            next.insert(newMark, at: 0)
            savePodcastMarks(next, for: issue.id)
            // Mirror into native PodcastHub clips so it also surfaces in 原声书摘 & Today's Review!
            if let sent {
                let speaker = sent.speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = try? library.core.podcastAddClip(
                    issueId: issue.id,
                    t0: sent.t0,
                    t1: max(sent.t0 + 1, sent.t1),
                    speaker: (speaker?.isEmpty == false) ? speaker : issue.showTitle,
                    quoteText: sel.text,
                    thought: note,
                    audioRelPath: nil
                )
                hub.reload()
                hasNewClipDot = true
            }
            showToast(String(localized: "已划线并绑定原声片段"))
            return newMark.coreMark
        }
        readerController.onThoughtSelection = { sel in
            startPodcastThoughtFromSelection(sel)
        }
        readerController.onMultiTranslate = { text in
            let lang = issue.language.isEmpty ? nil : issue.language
            multiTranslate = MultiTranslateRequest(text: text, bookLanguage: lang)
        }
        readerController.onUpdateMarkStyle = { mark, style in
            var next = podcastMarks
            if let i = next.firstIndex(where: { $0.id == mark.id }) {
                let m = next[i]
                next[i] = MediaReaderMark(id: m.id, section: m.section, start: m.start, end: m.end, text: m.text, style: style, note: m.note, startSec: m.startSec, endSec: m.endSec, createdAt: m.createdAt)
                savePodcastMarks(next, for: issue.id)
            }
        }
        readerController.onUpdateMarkNote = { mark, note in
            var next = podcastMarks
            if let i = next.firstIndex(where: { $0.id == mark.id }) {
                let m = next[i]
                next[i] = MediaReaderMark(id: m.id, section: m.section, start: m.start, end: m.end, text: m.text, style: m.style, note: note, startSec: m.startSec, endSec: m.endSec, createdAt: m.createdAt)
                savePodcastMarks(next, for: issue.id)
            }
        }
        readerController.onUpdateMarkRange = { mark, start, end, text in
            var next = podcastMarks
            if let i = next.firstIndex(where: { $0.id == mark.id }) {
                let m = next[i]
                let spoken = spokenSentences(for: issue)
                let startSent = spoken[safe: Int(start.sentence)]
                let endSent = spoken[safe: Int(end.sentence)]
                next[i] = MediaReaderMark(
                    id: m.id,
                    section: m.section,
                    start: start,
                    end: end,
                    text: text,
                    style: m.style,
                    note: m.note,
                    startSec: startSent?.t0 ?? m.startSec,
                    endSec: endSent?.t1 ?? m.endSec,
                    createdAt: m.createdAt
                )
                savePodcastMarks(next, for: issue.id)
            }
        }
        readerController.onDeleteMark = { mark in
            let next = podcastMarks.filter { $0.id != mark.id }
            savePodcastMarks(next, for: issue.id)
        }
        readerController.onReloadNotes = {
            loadPodcastMarks(for: issue.id)
        }
        readerController.onOpenCompanion = { quote, anchor in
            openPodcastCompanion(quote: quote, anchor: anchor)
        }
        readerController.onShadowSelection = { rawText, contextSentence, wordInfo, forceWord in
            openPodcastSelectionShadowing(issue, rawText: rawText, contextSentence: contextSentence, initialWordInfo: wordInfo, forceWord: forceWord)
        }
        readerController.onJumpToPosition = { pos in
            let spoken = spokenSentences(for: issue)
            if let target = spoken[safe: Int(pos.sentence)] {
                hub.jump(to: target, in: issue)
            }
        }
        readerController.onPlayFromPosition = { pos in
            let spoken = spokenSentences(for: issue)
            if let target = spoken[safe: Int(pos.sentence)] {
                hub.jump(to: target, in: issue)
                if !hub.isPlaying { hub.selectAndPlay(issue) }
            }
        }
        readerController.onShowToast = { toast in
            if !toast.title.isEmpty { showToast(toast.title) }
        }
        readerController.onToast = { msg in
            if !msg.isEmpty { showToast(msg) }
        }
        readerController.onErrorToast = { msg in
            if !msg.isEmpty { showToast(msg) }
        }
    }

    private func openPodcastCompanion(quote: String?, anchor: CompanionAnchor?) {
        readerController.dismissCards()
        #if os(macOS)
        withAnimation(YYMotion.standard) { sidePanel = .companion }
        companionLayout.setOpen(true)
        #else
        iosCompanionOpen = true
        #endif
        if let quote, !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let auto = CompanionPrompts.resolvedSelectionPrompt() {
                readerController.clearCompanionQuote()
                readerController.companion.ask(
                    auto.question,
                    quote: quote,
                    anchor: anchor,
                    action: auto.commandAction,
                    displayQuestion: auto.displayTitle
                )
            } else {
                readerController.companionQuote = quote
                readerController.companionAnchor = anchor
            }
        } else {
            readerController.clearCompanionQuote()
        }
    }

    private func startPodcastThoughtFromSelection(_ sel: TextSelection) {
        if let created = readerController.mark(nil, note: nil) {
            thoughtMark = created
        }
    }

    private func openPodcastWebSearch(_ engine: WebSearchEngine, query: String) {
        readerController.dismissCards()
        performWebSearch(engine: engine, query: query) { req in
            webSearchSheet = req
        }
    }

    private func openPodcastSelectionShadowing(
        _ issue: PodcastIssue,
        rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false
    ) {
        readerController.dismissCards()
        if interrupting { dismissInterruptWithoutResume() }
        let req = readerController.buildSelectionShadowingRequest(
            rawText: rawText,
            contextSentence: contextSentence,
            initialWordInfo: initialWordInfo,
            forceWord: forceWord,
            language: issue.language,
            onPauseMedia: { hub.pause() }
        )
        if let req {
            shadowingRequest = req
        } else {
            openPodcastShadowing(issue)
        }
    }

    private func sharePodcastQuote(_ issue: PodcastIssue, text: String, note: String?) {
        let quote = QuoteShare(
            text: text,
            note: note,
            title: issue.title,
            author: issue.showTitle,
            chapter: nil,
            coverPath: nil
        )
        readerController.dismissCards()
        #if os(macOS)
        sharingQuote = quote
        #else
        readerController.copyText(quote.plain)
        showToast(String(localized: "已复制书摘文字"))
        #endif
    }

    private func exportPodcastNotes(_ issue: PodcastIssue) {
        guard !podcastMarks.isEmpty else {
            showToast(String(localized: "暂无可导出的划线与笔记"))
            return
        }
        let md = readerController.formatNotesMarkdown(
            title: issue.title,
            subtitle: issue.showTitle,
            marks: podcastMarks
        )
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(issue.title) 笔记.md"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try md.write(to: url, atomically: true, encoding: .utf8)
                showToast(String(localized: "已导出 Markdown 笔记"))
                return
            } catch {}
        }
        #endif
        readerController.copyText(md)
        showToast(String(localized: "已复制 Markdown 笔记（共 \(podcastMarks.count) 条）"))
    }

    private func buildPodcastMediaDocument(_ issue: PodcastIssue) -> MediaReaderDocument {
        let all = shownSentences
        let spoken = all.filter { $0.skipReason == nil }
        let distinctSpeakers = Set(
            spoken.compactMap { $0.speaker?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let isSolo = distinctSpeakers.count <= 1
        var speakerSlots: [String: Int] = [:]
        var nextSlot = 0
        var mediaLines: [MediaReaderLine] = []
        mediaLines.reserveCapacity(spoken.count)

        var pendingAd: String? = nil
        var prevSpoken: MagazineSentence? = nil
        var prevSpeakerName: String? = nil
        var blockSentences = 0
        var blockChars = 0
        var sentIdx = 0
        let sortedChapters = issue.chapters.sorted { $0.startSec < $1.startSec }
        var usedChapterStarts = Set<Int>()

        for s in all {
            if s.skipReason != nil {
                let dur = PodcastFormat.clock(max(1, s.t1 - s.t0))
                let note = (s.textTrans?.isEmpty == false)
                    ? s.textTrans!
                    : String(localized: "已静默折叠赞助口播（\(PodcastFormat.clock(s.t0)) · \(dur)）")
                pendingAd = note
                continue
            }
            let display = turnDisplay(for: s, issue: issue)
            let name = speakerMeta(for: s, issue: issue).name
            let slot: Int
            if let existing = speakerSlots[name] {
                slot = existing
            } else {
                slot = nextSlot
                speakerSlots[name] = slot
                nextSlot += 1
            }
            var matchedChapterTitle: String? = nil
            for (ci, ch) in sortedChapters.enumerated() where !usedChapterStarts.contains(ci) {
                if s.t0 >= ch.startSec - 1.5 && s.t0 <= ch.startSec + 4.0 {
                    usedChapterStarts.insert(ci)
                    let t = ch.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { matchedChapterTitle = t }
                    break
                }
            }
            let gap = prevSpoken.map { s.t0 - $0.t1 } ?? 0
            let speakerChanged = !isSolo && prevSpeakerName != nil && name != prevSpeakerName
            let breakBefore: Bool = if isSolo {
                prevSpoken == nil
                    || pendingAd != nil
                    || matchedChapterTitle != nil
                    || (gap >= 2.2 && blockChars >= 28)
                    || gap >= 6.0
                    || (blockSentences >= 3 && blockChars >= 76)
                    || blockChars >= 132
            } else {
                prevSpoken == nil
                    || pendingAd != nil
                    || matchedChapterTitle != nil
                    || speakerChanged
                    || gap >= 1.4
                    || (blockSentences >= 3 && blockChars >= 72)
                    || blockChars >= 126
            }
            if breakBefore {
                blockSentences = 0
                blockChars = 0
            }
            let coachSub = (track == .coach) ? display.sub : nil
            let coachTip = (track == .coach && s.coachNote?.isEmpty == false) ? s.coachNote : nil
            let bookRef = (s.bookTitle?.isEmpty == false) ? s.bookTitle : nil
            mediaLines.append(MediaReaderLine(
                index: sentIdx,
                id: s.id,
                startSec: s.t0,
                endSec: max(s.t0 + 0.5, s.t1),
                text: display.main,
                speaker: isSolo ? nil : name,
                speakerSlot: isSolo ? 0 : slot,
                speakerRole: nil,
                sectionTitle: matchedChapterTitle,
                paragraphBreakBefore: breakBefore,
                adNoticeBefore: pendingAd,
                markFillers: true,
                translationText: coachSub,
                coachNote: coachTip,
                bookRefTitle: bookRef
            ))
            pendingAd = nil
            prevSpoken = s
            prevSpeakerName = name
            blockSentences += 1
            blockChars += display.main.count
            sentIdx += 1
        }

        let lang = issue.language.isEmpty ? "zh-CN" : issue.language
        let sub = supportsDub(issue) ? readerTrackLabel(track, for: issue) : ""
        return MediaReaderDocument(
            docKey: "pod-\(issue.id)-\(track)-\(edition)",
            kind: .podcast,
            section: 0,
            lang: lang,
            kicker: "\(issue.showTitle) · \(issueSubMeta(issue))",
            title: issue.title,
            subtitle: sub,
            isSoloPodcast: isSolo,
            showMonogram: issue.studioKind != nil ? String(localized: "书房电台") : issue.showTitle,
            lines: mediaLines
        )
    }

    private func syncPodcastWebDocument(_ issue: PodcastIssue) {
        let doc = buildPodcastMediaDocument(issue)
        readerController.syncCompanionHost(
            library: library,
            bookID: issue.id,
            summary: nil,
            detail: nil,
            chapterTitle: "\(issue.showTitle) · \(issue.title)",
            mediaContext: { (issue.title, podcastTranscriptWindow(issue)) }
        )
        readerController.audioFocus = audioFocus
        readerController.blindBlur = listenOnly
        readerController.syncDocument(doc, viewportWidth: stageSize.width)
        syncPodcastWebPlayback(issue)
    }

    private func syncPodcastWebPlayback(_ issue: PodcastIssue) {
        let spoken = spokenSentences(for: issue)
        guard !spoken.isEmpty else {
            readerController.syncPlayback(activeIndex: nil, elapsedMs: 0, durationMs: 0, playing: false)
            return
        }
        let idx = spoken.firstIndex(where: { $0.id == currentActiveSentenceID }) ?? 0
        let s = spoken[idx]
        let durMs = max(700, (s.t1 - s.t0) * 1000)
        let elapsedMs = max(0, (displayedTime - s.t0) * 1000)
        readerController.syncPlayback(activeIndex: idx, elapsedMs: elapsedMs, durationMs: durMs, playing: isActive && hub.isPlaying)
    }

    private func magazineColumn(_ issue: PodcastIssue) -> some View {
        let spoken = spokenSentences(for: issue)
        let activeIdx = spoken.firstIndex(where: { $0.id == currentActiveSentenceID })

        return VStack(spacing: 0) {
            if hub.isTranscribingIssueID == issue.id {
                transcribingProgressBanner(issue)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
            }

            ZStack(alignment: .topLeading) {
            if shownSentences.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            PodcastShowMark(
                                title: issue.studioKind != nil ? String(localized: "书房电台") : issue.showTitle,
                                artworkURL: issue.artworkUrl,
                                isStudio: issue.studioKind != nil,
                                size: 19
                            )
                            Text(issue.showTitle)
                            Text("·")
                            Text(issueSubMeta(issue))
                        }
                        .font(.yy(size: 12))
                        .foregroundStyle(currentPaper.ink2)

                        Text(issue.title)
                            .font(.yy(size: 22, weight: .semibold))
                            .foregroundStyle(currentPaper.ink)
                            .lineSpacing(5)

                        l0ShownotesFallback(issue)
                            .padding(.top, 8)
                    }
                    .frame(maxWidth: appearance.maxContentWidth, alignment: .leading)
                    .padding(.horizontal, 40)
                    .padding(.top, 28)
                    .padding(.bottom, 140)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
            } else {
                // Full-powered `reader/dist/reader.js` WebView (Selection, Highlights, Vocab, Translation, Search, 5 Ink Styles!)
                MediaReaderWebHost(controller: readerController)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        stageSize = size
                        readerController.updateViewportWidth(size.width)
                    }

                MediaEdgeFeatherMasks(paper: currentPaper)

                // Compact "Return to Voice" pill docked cleanly in the bottom-trailing safe corner (never covers prose)
                if readerController.isUserDetached, let idx = activeIdx, spoken.indices.contains(idx) {
                    let cur = spoken[idx]
                    #if os(macOS)
                    let bottomPad: CGFloat = barAway ? 24 : 74
                    #else
                    let bottomPad: CGFloat = 18
                    #endif
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            MediaVoiceReturnPill(
                                paper: currentPaper,
                                tint: tint,
                                direction: readerController.detachDirection,
                                timeText: PodcastFormat.clock(cur.t0),
                                snippet: turnDisplay(for: cur, issue: issue).main,
                                isPlaying: isActive && hub.isPlaying,
                                onReturn: { readerController.returnToVoice() }
                            )
                        }
                        .padding(.trailing, 22)
                        .padding(.bottom, bottomPad)
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                    .animation(YYMotion.quick, value: readerController.isUserDetached)
                }

                    // Craft Detail ③: Real `Above` / `Beneath` Anchored Cards (matching `MacReaderView` pixel-for-pixel)
                    #if os(macOS)
                    let cardInsets = EdgeInsets(top: 10, leading: 0, bottom: barAway ? 12 : 76, trailing: 0)
                    #else
                    let cardInsets = EdgeInsets(top: 10, leading: 0, bottom: 20, trailing: 0)
                    #endif

                    if let sel = readerController.selection {
                        GeometryReader { g in
                            SelectionCard(
                                model: readerController,
                                current: nil,
                                thought: { startPodcastThoughtFromSelection(sel) },
                                shadow: ShadowingFeature.enabled && !sel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? {
                                    let ctx = spoken[safe: sel.start.s].map { turnDisplay(for: $0, issue: issue).main }
                                    openPodcastSelectionShadowing(issue, rawText: sel.text, contextSentence: ctx)
                                } : nil,
                                translate: {
                                    let lang = issue.language.isEmpty ? nil : issue.language
                                    readerController.dismissCards()
                                    multiTranslate = MultiTranslateRequest(text: sel.text, bookLanguage: lang)
                                },
                                lookUp: WordLookup.query(fromSelection: sel.text) != nil ? {
                                    let ctx = spoken[safe: sel.start.s].map { turnDisplay(for: $0, issue: issue).main } ?? sel.text
                                    readerController.lookUpWord(sel.text, context: ctx, rect: sel.rect, start: sel.start, end: sel.end)
                                } : nil,
                                ask: {
                                    let anchor = readerController.captureCompanionAnchor(from: sel)
                                    openPodcastCompanion(quote: sel.text, anchor: anchor)
                                },
                                share: {
                                    sharePodcastQuote(issue, text: sel.text, note: nil)
                                },
                                webSearch: { engine, query in openPodcastWebSearch(engine, query: query) }
                            )
                            .fixedSize()
                            .modifier(Above(rect: sel.rect, in: g.size, insets: cardInsets))
                        }
                        .transition(.opacity)
                    }

                    // Open Mark Card (real SelectionCard)
                    if let om = readerController.openMark {
                        GeometryReader { g in
                            let anchor = om.rect ?? CGRect(x: om.anchor.x - 1, y: om.anchor.y - 12, width: 2, height: 24)
                            let coreMark = om.mark.coreMark
                            SelectionCard(
                                model: readerController,
                                current: coreMark,
                                thought: {
                                    thoughtMark = coreMark
                                    readerController.dismissCards()
                                },
                                shadow: ShadowingFeature.enabled && !coreMark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? {
                                    let ctx = spoken[safe: Int(coreMark.start.sentence)].map { turnDisplay(for: $0, issue: issue).main }
                                    openPodcastSelectionShadowing(issue, rawText: coreMark.text, contextSentence: ctx)
                                } : nil,
                                translate: {
                                    let lang = issue.language.isEmpty ? nil : issue.language
                                    readerController.dismissCards()
                                    multiTranslate = MultiTranslateRequest(text: coreMark.text, bookLanguage: lang)
                                },
                                lookUp: WordLookup.query(fromSelection: coreMark.text) != nil ? {
                                    let ctx = spoken[safe: Int(coreMark.start.sentence)].map { turnDisplay(for: $0, issue: issue).main } ?? coreMark.text
                                    readerController.lookUpWord(
                                        coreMark.text,
                                        context: ctx,
                                        rect: anchor,
                                        start: .init(s: Int(coreMark.start.sentence), o: Int(coreMark.start.offset)),
                                        end: .init(s: Int(coreMark.end.sentence), o: Int(coreMark.end.offset))
                                    )
                                } : nil,
                                ask: {
                                    let cAnchor = readerController.captureCompanionAnchor(from: coreMark)
                                    openPodcastCompanion(quote: coreMark.text, anchor: cAnchor)
                                },
                                share: {
                                    sharePodcastQuote(issue, text: coreMark.text, note: coreMark.note)
                                },
                                webSearch: { engine, query in openPodcastWebSearch(engine, query: query) }
                            )
                            .fixedSize()
                            .modifier(Above(rect: anchor, in: g.size, insets: cardInsets))
                            .opacity(readerController.markDragging ? 0 : 1)
                            .allowsHitTesting(!readerController.markDragging)
                            .animation(YYMotion.quick, value: readerController.markDragging)
                        }
                        .transition(.opacity)
                    }

                    // Real Word Lookup Card (`WordCard` / `PhoneWordCard`)
                    if let lookup = readerController.lookup {
                        #if os(macOS)
                        GeometryReader { g in
                            WordCard(model: readerController, lookup: lookup, readerHeight: g.size.height - cardInsets.top - cardInsets.bottom)
                                .fixedSize()
                                .modifier(Beneath(rect: lookup.rect, in: g.size, insets: cardInsets))
                        }
                        .transition(.opacity)
                        #else
                        GeometryReader { g in
                            PhoneWordCard(model: readerController, lookup: lookup, readerHeight: g.size.height)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 12)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        #endif
                    }

                    // Real Single-Sentence Translation Card (`SentenceCard` / `PhoneSentenceCard`)
                    if let item = readerController.sentenceTranslation {
                        #if os(macOS)
                        GeometryReader { g in
                            SentenceCard(model: readerController, item: item)
                                .fixedSize()
                                .modifier(Beneath(rect: CGRect(x: item.at.x, y: item.at.y - 12, width: 2, height: 24), in: g.size, insets: cardInsets))
                        }
                        .transition(.opacity)
                        #else
                        VStack {
                            Spacer()
                            PhoneSentenceCard(model: readerController, item: item)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 12)
                        }
                        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        #endif
                    }

                    // Rex-Style Floating Search Bar (`⌘F`)
                    if readerController.searchShown {
                        VStack {
                            HStack {
                                Spacer()
                                MediaFloatingSearchBar(paper: currentPaper, tint: tint, controller: readerController)
                                    .padding(.top, 10)
                                    .padding(.trailing, 20)
                            }
                            Spacer()
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                    }
                }
            }
            .animation(YYMotion.quick, value: readerController.selection != nil)
            .animation(YYMotion.quick, value: readerController.openMark?.mark.id)
            .animation(YYMotion.quick, value: readerController.lookup?.id)
            .animation(YYMotion.quick, value: readerController.searchShown)
        }
    }

    private func speakerMeta(for sent: MagazineSentence, issue: PodcastIssue) -> (name: String, tag: String) {
        let raw = (sent.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = raw.isEmpty ? issue.showTitle : raw
        if issue.studioKind != nil {
            let tag = issue.language.lowercased().hasPrefix("en")
                ? String(localized: "温和英音")
                : String(localized: "本地声卡")
            return (name, tag)
        }
        if supportsDub(issue) {
            switch track {
            case .original:
                return (name, String(localized: "原声线 · 8.1s 采样"))
            case .dub:
                return (name, String(localized: "原声线克隆 · 保留原本韵律"))
            case .coach:
                return (name, String(localized: "原声线 + 双语助教"))
            }
        }
        return (name, "")
    }

    private func turnDisplay(for sent: MagazineSentence, issue: PodcastIssue) -> (main: String, sub: String?) {
        if !supportsDub(issue) {
            return (sent.textTrans ?? sent.textOrig, nil)
        }
        switch track {
        case .original:
            return (sent.textOrig, nil)
        case .dub:
            return (sent.textTrans ?? sent.textOrig, nil)
        case .coach:
            let sub = (sent.textTrans?.isEmpty == false) ? sent.textTrans : nil
            return (sent.textOrig, sub)
        }
    }

    private func reloadSavedWords() {
        let words = (try? library.core.words()) ?? []
        savedVocabWords = words
        savedWordsSet = Set(words.filter { !$0.known }.map { $0.word.lowercased() })
    }

    private func isWordSaved(_ word: String) -> Bool {
        savedWordsSet.contains(word.lowercased())
    }

    private func transcribingProgressBanner(_ issue: PodcastIssue) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini)
            Text(hub.transcribeStatus ?? String(localized: "正在本机识别逐字字幕…"))
                .font(.yy(size: 11.5))
                .foregroundStyle(currentPaper.ink2)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                hub.cancelTranscription()
            } label: {
                Text("取消")
                    .font(.yy(size: 11, weight: .medium))
                    .foregroundStyle(paperAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(ReaderMediaPalette.accentWash(for: currentPaper), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: 596)
        .background(
            currentPaper.isDark ? Color.white.opacity(0.05) : Color(hex: "#F6F5F3"),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(currentPaper.line, lineWidth: 0.5)
        )
    }

    private func l0ShownotesFallback(_ issue: PodcastIssue) -> some View {
        let isTranscribing = hub.isTranscribingIssueID == issue.id
        let isFetching = hub.fetchingTranscriptIssueID == issue.id
        let hasAudio = (issue.localAudioPath?.isEmpty == false) || (issue.audioUrl?.isEmpty == false)
        let canAuto = hub.canAutoTranscribe(issue)
        let needsDownload = hub.needsModelDownloadForAutoTranscribe(issue)
        let willAutoStart = hasAudio
            && !isTranscribing
            && !isFetching
            && canAuto
            && !hub.autoTranscribeSkippedIDs.contains(issue.id)
            && hub.isTranscribingIssueID == nil
        let isWorking = isTranscribing || isFetching || willAutoStart

        let headline: String = {
            if isTranscribing {
                return hub.transcribeStatus ?? String(localized: "正在自动生成逐字字幕…")
            }
            if isFetching {
                return String(localized: "正在拉取节目官方字幕…")
            }
            if willAutoStart {
                return String(localized: "正在自动准备字幕…")
            }
            if hasAudio && !canAuto {
                return needsDownload
                    ? String(localized: "准备离线模型后将自动生成字幕")
                    : String(localized: "开启本机识别后将自动生成字幕")
            }
            return hub.autoTranscribeSkippedIDs.contains(issue.id)
                ? String(localized: "已暂停自动生成字幕")
                : String(localized: "原声播放中 · 字幕尚未就绪")
        }()

        let subline: String = {
            if isWorking {
                return String(localized: "无字幕时默认自动生成，首屏片刻即出；如需使用外部字幕可随时替换。")
            }
            if hasAudio && !canAuto {
                return String(localized: "完成一次准备后，打开无字幕节目会自动生成；少数场景也可手动导入替换。")
            }
            return String(localized: "可随时重新生成逐字字幕，或手动导入外部字幕文件（SRT / VTT / LRC / JSON）替换。")
        }()

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "waveform")
                            .font(.system(size: 13))
                            .foregroundStyle(YYColor.t2)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline)
                            .font(.yy(size: 12.5, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                        Text(subline)
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    if hasAudio {
                        if isTranscribing {
                            PodcastPaperPill(title: String(localized: "取消"), accent: false, height: 26, horizontalPadding: 11) {
                                hub.cancelTranscription()
                            }
                        } else if !isWorking {
                            PodcastPaperPill(
                                title: !canAuto
                                    ? (needsDownload ? String(localized: "下载并生成字幕") : String(localized: "生成字幕"))
                                    : String(localized: "重新生成字幕"),
                                symbol: "waveform",
                                accent: true,
                                height: 26,
                                horizontalPadding: 11
                            ) {
                                generateSubtitles(for: issue.id)
                            }
                        }
                    }
                    Button {
                        importingSubtitle = true
                    } label: {
                        Text(String(localized: "改用导入字幕"))
                            .font(.yy(size: 11.5))
                            .foregroundStyle(YYColor.t3)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(YYColor.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(YYColor.line, lineWidth: 0.5))

            if !issue.shownotes.isEmpty {
                Text(issue.shownotes)
                    .font(PodcastStyle.songti(14.5))
                    .foregroundStyle(YYColor.t2)
                    .lineSpacing(8)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: - Bottom Footer Player Bar (`.rd-foot`) & Voice+Text Cut-In Interject

    private struct PlayerSegment: Identifiable {
        let id: Int
        let topicIndex: Int?
        let title: String
        let startSec: Double
        let endSec: Double
        let isAd: Bool
        let hasBookMention: Bool
        let clipTimes: [Double]

        var duration: Double { max(1, endSec - startSec) }
    }

    private func playerSegments(for issue: PodcastIssue) -> [PlayerSegment] {
        let total = max(1, totalDuration)
        let sortedChapters = issue.chapters.sorted { $0.startSec < $1.startSec }

        if !sortedChapters.isEmpty {
            var raw: [(title: String, start: Double, end: Double)] = []
            if sortedChapters[0].startSec > 15 {
                raw.append((String(localized: "开场"), 0, sortedChapters[0].startSec))
            }
            for (idx, ch) in sortedChapters.enumerated() {
                let start = max(0, ch.startSec)
                let nextStart = idx + 1 < sortedChapters.count ? sortedChapters[idx + 1].startSec : total
                let end = min(total, max(start + 1, ch.endSec ?? nextStart))
                raw.append((ch.title, start, end))
            }
            var topicCounter = 0
            return raw.enumerated().map { idx, item in
                let spanSents = allSentences.filter { $0.t0 >= item.start - 1 && $0.t0 < item.end }
                let isAd = !spanSents.isEmpty && spanSents.allSatisfy { $0.skipReason != nil }
                let hasBook = spanSents.contains { $0.bookId != nil }
                let clipsInSpan = issueClips.filter { $0.t0 >= item.start && $0.t0 <= item.end }.map(\.t0)
                let tIdx: Int? = isAd ? nil : { topicCounter += 1; return topicCounter }()
                return PlayerSegment(
                    id: idx,
                    topicIndex: tIdx,
                    title: item.title,
                    startSec: item.start,
                    endSec: item.end,
                    isAd: isAd,
                    hasBookMention: hasBook,
                    clipTimes: clipsInSpan
                )
            }
        }

        if let firstAd = allSentences.first(where: { $0.skipReason != nil }), firstAd.t1 < total - 15 {
            let split = max(12, firstAd.t1)
            let adClips = issueClips.filter { $0.t0 < split }.map(\.t0)
            let mainClips = issueClips.filter { $0.t0 >= split }.map(\.t0)
            let hasBook = allSentences.contains { $0.bookId != nil }
            return [
                PlayerSegment(id: 0, topicIndex: nil, title: String(localized: "寒暄与赞助"), startSec: 0, endSec: split, isAd: true, hasBookMention: false, clipTimes: adClips),
                PlayerSegment(id: 1, topicIndex: 1, title: issue.showTitle, startSec: split, endSec: total, isAd: false, hasBookMention: hasBook, clipTimes: mainClips),
            ]
        }

        let hasBook = allSentences.contains { $0.bookId != nil }
        return [
            PlayerSegment(
                id: 0,
                topicIndex: 1,
                title: issue.showTitle,
                startSec: 0,
                endSec: total,
                isAd: false,
                hasBookMention: hasBook,
                clipTimes: issueClips.map(\.t0)
            )
        ]
    }

    private func activeSegment(in segments: [PlayerSegment], at sec: Double) -> PlayerSegment? {
        segments.last { sec >= $0.startSec } ?? segments.first
    }

    #if os(macOS)
    /// Unified macOS Reader Bottom Overlay:
    /// - When tucked away on the dialogue page (`barAway && !coverMode`), displays the quiet
    ///   single-line reading footer so zero transcript lines are blocked.
    /// - On bottom-edge hover, pin, popover open, or Cover Mode, reveals the exact `392pt`
    ///   `ReaderMediaBottomCapsule` whose popover hosts the segmented topic scrubber + `PodcastListenCard`.
    private func macBottomOverlay(_ issue: PodcastIssue) -> some View {
        let segs = playerSegments(for: issue)
        return PodcastLiveTimeScope(
            hub: hub,
            isActive: isActive,
            fallbackTime: issue.positionSec,
            scrubbingValue: scrubbingValue
        ) { liveTime in
            let curSeg = activeSegment(in: segs, at: liveTime)
            let isPlayingNow = isActive && hub.isPlaying
            let prog = totalDuration > 0 ? min(1, max(0, liveTime / totalDuration)) : 0
            let rateStr = hub.rate.formatted(.number.precision(.fractionLength(1))) + "×"
            let capsuleTitle = (curSeg?.title.isEmpty == false && segs.count > 1) ? (curSeg?.title ?? issue.title) : issue.title
            let capsuleSub = "\(PodcastFormat.clock(liveTime)) / \(PodcastFormat.clock(totalDuration)) · \(rateStr)"

            ZStack(alignment: .bottom) {
                if barAway && !coverMode && !interrupting {
                    HStack(spacing: 12) {
                        Text(curSeg?.title ?? issue.showTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 12)
                        Text("\(PodcastFormat.clock(liveTime)) / \(PodcastFormat.clock(totalDuration))")
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .font(.yy(size: 11))
                    .foregroundStyle(currentPaper.ink2.opacity(0.8))
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                VStack(spacing: 10) {
                    if !interrupting && !shadowing && !shownSentences.isEmpty && hub.stepMode && !listenCardOpen && (!stepGuideSeen || stepGuideOpen) {
                        MacStepGuideRibbon(
                            paper: currentPaper,
                            tint: tint,
                            highlightLabel: String(localized: "原声划线")
                        ) {
                            stepGuideSeen = true
                            withAnimation(YYMotion.standard) { stepGuideOpen = false }
                        }
                        .onHover { over in
                            capsuleHovered = over
                            syncCapsuleHoverState()
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if !barAway && !interrupting {
                        HStack(spacing: 10) {
                            ReaderMediaBottomCapsule(
                                paper: currentPaper,
                                tint: tint,
                                isPlaying: isPlayingNow,
                                title: capsuleTitle,
                                subtitle: capsuleSub,
                                progress: prog,
                                tocHelp: String(localized: "快捷目录"),
                                prevHelp: hub.stepMode && !shownSentences.isEmpty ? String(localized: "上一句 ↑") : String(localized: "后退 15 秒"),
                                nextHelp: hub.stepMode && !shownSentences.isEmpty ? String(localized: "下一句 ↓") : String(localized: "前进 15 秒"),
                                tocPopoverShown: $tocPopoverShown,
                                popoverShown: $listenCardOpen,
                                onPrev: {
                                    if hub.stepMode && !shownSentences.isEmpty {
                                        hub.handleStepControl(.previous, for: issue)
                                    } else {
                                        hub.skip(by: -15)
                                    }
                                },
                                onTogglePlay: {
                                    if hub.stepMode && !shownSentences.isEmpty {
                                        hub.handleStepControl(.playPause, for: issue)
                                    } else {
                                        hub.selectAndPlay(issue)
                                    }
                                },
                                onNext: {
                                    if hub.stepMode && !shownSentences.isEmpty {
                                        hub.handleStepControl(.next, for: issue)
                                    } else {
                                        hub.skip(by: 15)
                                    }
                                },
                                tocPopoverContent: {
                                    macQuickTopicsPopover(issue, segments: segs, liveTime: liveTime)
                                }
                            ) {
                                PodcastListenCard(
                                    hub: hub,
                                    issue: issue,
                                    hasSentences: !shownSentences.isEmpty,
                                    remainingMinutes: remainingMinutesAtRate(liveTime),
                                    listenOnly: listenOnly,
                                    coverMode: coverMode,
                                    readHighlightStyle: readHighlightStyle,
                                    readHighlightColor: readHighlightColor,
                                    scrubberHeader: AnyView(macPopoverScrubberStrip(issue, segments: segs, liveTime: liveTime)),
                                    onUpdateHighlight: { applyReadHighlight($0) },
                                    onToggleStepMode: { on in
                                        hub.setStepMode(on, for: issue.id)
                                        if on && shownSentences.isEmpty {
                                            showToast(String(localized: "已开启逐句模式 · 字幕生成就绪后自动生效"))
                                        }
                                    },
                                    onToggleBlind: { toggleBlindListen() },
                                    onToggleCover: {
                                        withAnimation(YYMotion.standard) { coverMode.toggle() }
                                    },
                                    onOpenShadowing: {
                                        listenCardOpen = false
                                        openPodcastShadowing(issue)
                                    }
                                )
                            }
                            .contextMenu {
                                Button(
                                    capsulePinned ? String(localized: "移开自动隐藏") : String(localized: "锁定常驻"),
                                    systemImage: capsulePinned ? "pin.slash" : "pin"
                                ) {
                                    capsulePinned.toggle()
                                }
                            }
                            .onHover { over in
                                capsuleHovered = over
                                syncCapsuleHoverState()
                            }

                            if hub.stepMode && !shownSentences.isEmpty {
                                podcastStepGuideOrb
                                    .onHover { over in
                                        capsuleHovered = over
                                        syncCapsuleHoverState()
                                    }
                                    .transition(.scale(scale: 0.90).combined(with: .opacity))
                            }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, 18)
            }
            .animation(YYMotion.layout, value: barAway)
            .animation(YYMotion.standard, value: hub.stepMode && !shownSentences.isEmpty)
        }
        .frame(maxWidth: .infinity)
    }

    private func macPopoverScrubberStrip(_ issue: PodcastIssue, segments: [PlayerSegment], liveTime: Double) -> some View {
        let curSeg = activeSegment(in: segments, at: liveTime)
        let topicCount = segments.filter { !$0.isAd }.count
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                if segments.count > 1, let curSeg {
                    Menu {
                        ForEach(segments) { seg in
                            Button {
                                if !isActive { hub.start(issue, from: seg.startSec) }
                                else { hub.seek(to: seg.startSec) }
                            } label: {
                                let prefix = seg.isAd
                                    ? String(localized: "[赞助]")
                                    : (seg.topicIndex.map { String(format: "%02d", $0) } ?? "")
                                let bookMark = seg.hasBookMention ? " · 📖" : ""
                                let curMark = seg.id == curSeg.id ? " ✓" : ""
                                Text("\(PodcastFormat.clock(seg.startSec))  \(prefix) \(seg.title)\(bookMark)\(curMark)")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if curSeg.isAd {
                                Text("赞助")
                                    .font(.yy(size: 10.5, weight: .medium))
                                    .foregroundStyle(YYColor.t3)
                            } else if let tIdx = curSeg.topicIndex, topicCount > 0 {
                                Text(String(format: "%02d/%02d", tIdx, topicCount))
                                    .font(.yy(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(YYColor.t2)
                            }
                            Text(curSeg.title)
                                .font(.yy(size: 11, weight: .medium))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.yy(size: 8.5, weight: .semibold))
                                .foregroundStyle(YYColor.t3)
                        }
                        .contentShape(.rect)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                } else {
                    Text(issue.showTitle)
                        .font(.yy(size: 11, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("\(PodcastFormat.clock(liveTime)) / \(PodcastFormat.clock(totalDuration))")
                    .font(.yy(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }

            HStack(spacing: 8) {
                readerTextControl("-15s", id: "pop-back") { hub.skip(by: -15) }
                segmentedScrubber(issue, segments: segments, liveTime: liveTime)
                readerTextControl("+15s", id: "pop-fwd") { hub.skip(by: 15) }
            }
        }
        .padding(.bottom, 4)
    }

    private func macQuickTopicsPopover(_ issue: PodcastIssue, segments: [PlayerSegment], liveTime: Double) -> some View {
        let curSegID = activeSegment(in: segments, at: liveTime)?.id
        let rows: [QuickTocRow] = segments.enumerated().map { i, seg in
            let isCur = seg.id == curSegID
            let isPast = liveTime >= seg.endSec
            let prog: Double = isCur
                ? min(1, max(0, (liveTime - seg.startSec) / max(1, seg.endSec - seg.startSec)))
                : (isPast ? 1.0 : 0.0)
            let dur = max(1, seg.endSec - seg.startSec)
            let remStr = isCur
                ? String(localized: "剩余 \(PodcastFormat.clock(max(0, seg.endSec - liveTime)))")
                : PodcastFormat.clock(dur)
            let badge = seg.isAd ? String(localized: "赞助") : PodcastFormat.clock(seg.startSec)
            let tag: String? = isCur ? String(localized: "正在听") : (isPast ? String(localized: "已听") : nil)
            return QuickTocRow(
                id: i,
                number: i + 1,
                badge: badge,
                title: seg.title,
                subtitle: remStr,
                statusTag: tag,
                progress: prog,
                depth: 0,
                isCurrent: isCur,
                isPast: isPast
            )
        }
        let heardCount = rows.filter { $0.isPast || $0.isCurrent }.count
        return ReaderQuickTocPopover(
            title: issue.showTitle,
            unitLabel: String(localized: "节"),
            progressSummary: String(localized: "听过 \(heardCount) / \(max(1, rows.count)) 节"),
            locateLabel: String(localized: "听到的地方"),
            rows: rows,
            tint: tint,
            onPinRight: {
                tocPopoverShown = false
                withAnimation(YYMotion.standard) { sidePanel = .chapters }
            }
        ) { row in
            guard segments.indices.contains(row.id) else { return }
            let seg = segments[row.id]
            if !isActive { hub.start(issue, from: seg.startSec) }
            else { hub.seek(to: seg.startSec) }
            tocPopoverShown = false
        }
    }

    private func syncCapsuleHoverState() {
        let wantsOpen = bottomEdgeHovered || capsuleHovered || listenCardOpen || tocPopoverShown
        if wantsOpen {
            unpeekTask?.cancel()
            unpeekTask = nil
            guard !peek, enterPeekTask == nil else { return }
            enterPeekTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                enterPeekTask = nil
                if bottomEdgeHovered || capsuleHovered || listenCardOpen || tocPopoverShown {
                    withAnimation(YYMotion.layout) { peek = true }
                }
            }
        } else {
            enterPeekTask?.cancel()
            enterPeekTask = nil
            guard peek, unpeekTask == nil else { return }
            unpeekTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled else { return }
                unpeekTask = nil
                if !bottomEdgeHovered && !capsuleHovered && !listenCardOpen && !tocPopoverShown {
                    withAnimation(YYMotion.layout) { peek = false }
                }
            }
        }
    }

    private func triggerBriefCapsulePeek(seconds: Double) {
        guard !capsulePinned, !coverMode else { return }
        briefPeekTask?.cancel()
        withAnimation(YYMotion.layout) { peek = true }
        briefPeekTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            briefPeekTask = nil
            if !bottomEdgeHovered && !capsuleHovered && !listenCardOpen && !tocPopoverShown {
                withAnimation(YYMotion.layout) { peek = false }
            }
        }
    }

    private func cancelCapsuleHoverTasks() {
        enterPeekTask?.cancel()
        enterPeekTask = nil
        unpeekTask?.cancel()
        unpeekTask = nil
        briefPeekTask?.cancel()
        briefPeekTask = nil
    }
    #endif

    /// Sits cleanly BELOW the transcript scroll view on iOS so zero lines of reading text are ever blocked.
    private func slimPlayerDock(_ issue: PodcastIssue) -> some View {
        let segs = playerSegments(for: issue)
        return PodcastLiveTimeScope(
            hub: hub,
            isActive: isActive,
            fallbackTime: issue.positionSec,
            scrubbingValue: scrubbingValue
        ) { liveTime in
            #if os(macOS)
            EmptyView()
            #else
            phoneFloatingCard(issue, segments: segs, liveTime: liveTime)
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 10)
            #endif
        }
        .frame(maxWidth: .infinity)
    }

    /// Floating Voice+Text Cut-In Card that only appears above the slim player bar when actively interjecting.
    @ViewBuilder
    private func interruptOverlay(_ issue: PodcastIssue) -> some View {
        if interrupting {
            floatingInterruptCard(issue)
                #if os(macOS)
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                #else
                .padding(.horizontal, 14)
                .padding(.bottom, 96)
                #endif
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Floating Voice-First + Text + Quick-Chips Cut-In Q&A Card — shares the exact two-tier
    /// `YYColor.card` + `PodcastStyle.leafSurface` stationery language of the Podcast Homepage.
    private func floatingInterruptCard(_ issue: PodcastIssue) -> some View {
        let canSend = !interruptQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let linkedBookTitle = allSentences.first(where: { $0.bookTitle != nil })?.bookTitle
        let showingReply = latestInterruptReply != nil && !hub.isListeningInterrupt && interruptQuestion.isEmpty && !sendingInterrupt

        return VStack(alignment: .leading, spacing: 0) {
            if showingReply, let reply = latestInterruptReply {
                // Upper pure-white answer zone
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(YYColor.ok)
                            .frame(width: 6, height: 6)
                        Text("书伴已答")
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                        #if os(macOS)
                        Text("· 已存入右侧「插话」")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                        #else
                        Text("· 已存入「插话」")
                            .font(.yy(size: 11))
                            .foregroundStyle(YYColor.t3)
                        #endif
                        Spacer()
                        PodcastPaperPill(
                            title: hub.isSpeakingInterruptReply ? String(localized: "停止朗读") : String(localized: "听回答"),
                            symbol: hub.isSpeakingInterruptReply ? "stop.fill" : "speaker.wave.2",
                            accent: hub.isSpeakingInterruptReply,
                            height: 24,
                            horizontalPadding: 9
                        ) {
                            if hub.isSpeakingInterruptReply {
                                hub.stopSpeakingInterruptAnswer()
                            } else {
                                hub.speakInterruptAnswer(reply.answer)
                            }
                        }
                    }

                    Text("你问：\(reply.question)")
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)

                    Text(reply.answer)
                        .font(PodcastStyle.songti(14))
                        .foregroundStyle(YYColor.t1)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(YYColor.card)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                // Lower warm-leaf action bar
                HStack(spacing: 7) {
                    PodcastPaperPill(title: String(localized: "语音追问"), symbol: "mic.fill", accent: false, height: 26, horizontalPadding: 10) {
                        latestInterruptReply = nil
                        toggleVoiceDictation(issue)
                    }

                    PodcastPaperPill(title: String(localized: "打字追问"), height: 26, horizontalPadding: 10) {
                        latestInterruptReply = nil
                        interruptFocused = true
                    }

                    Spacer()

                    PodcastPaperPill(title: String(localized: "明白了，继续 -3s"), accent: true, height: 26, horizontalPadding: 12) {
                        closeInterrupt()
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(PodcastStyle.leafSurface(scheme))
            } else {
                // Upper pure-white voice + text composer row
                HStack(spacing: 9) {
                    Button {
                        toggleVoiceDictation(issue)
                    } label: {
                        let activeInk = YYPillLift.primaryInk(tint: tint, scheme: scheme)
                        HStack(spacing: 5.5) {
                            if hub.isListeningInterrupt {
                                VoiceLevelBars(level: hub.interruptVoiceLevel, tint: activeInk)
                                Text(canSend ? String(localized: "说完发送") : String(localized: "聆听中…"))
                                    .font(.yy(size: 11.5, weight: .semibold))
                            } else {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("语音说")
                                    .font(.yy(size: 11.5, weight: .medium))
                            }
                        }
                        .foregroundStyle(hub.isListeningInterrupt ? activeInk : YYColor.t1)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                    }
                    .buttonStyle(YYPillChrome(role: hub.isListeningInterrupt ? .primary : .secondary))
                    .help(hub.isListeningInterrupt ? String(localized: "结束收音并发送提问") : String(localized: "用麦克风直接开口提问（本机离线转写）"))

                    TextField(
                        "",
                        text: $interruptQuestion,
                        prompt: Text(
                            hub.isListeningInterrupt
                                ? String(localized: "正在收音，请直接开口说…")
                                : String(localized: "点「语音说」直接开口，或直接打字追问…")
                        )
                        .foregroundStyle(YYColor.t3.opacity(0.82))
                    )
                    .textFieldStyle(.plain)
                    .font(.yy(size: 12.5))
                    .foregroundStyle(YYColor.t1)
                    .focused($interruptFocused)
                    .onSubmit { sendInterrupt(issue) }

                    HStack(spacing: 6) {
                        if sendingInterrupt {
                            ProgressView().controlSize(.small)
                                .frame(width: 40, height: 26)
                        } else {
                            PodcastPaperPill(title: String(localized: "发送"), accent: canSend, height: 26, horizontalPadding: 11) {
                                sendInterrupt(issue)
                            }
                            .disabled(!canSend)
                            .animation(YYMotion.quick, value: canSend)
                        }

                        PodcastPaperPill(title: String(localized: "继续 -3s"), height: 26, horizontalPadding: 10) {
                            closeInterrupt()
                        }
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(YYColor.card)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                // Lower warm-leaf status & quick-ask strip
                HStack(spacing: 6) {
                    Circle()
                        .fill(hub.isListeningInterrupt ? tint.accent : YYColor.t3.opacity(0.55))
                        .frame(width: 5, height: 5)
                    Text(hub.interruptVoiceHint ?? (hub.isListeningInterrupt ? String(localized: "节目已压低 · 本机实时转写中") : String(localized: "已压低声 · 语音或一键追问")))
                        .font(.yy(size: 11))
                        .foregroundStyle(hub.interruptVoiceHint != nil ? YYColor.t2 : YYColor.t3)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    if !hub.isListeningInterrupt && interruptQuestion.isEmpty {
                        quickAskChip(String(localized: "用大白话再讲一遍"), issue: issue)
                        if let bookTitle = linkedBookTitle {
                            quickAskChip(String(localized: "和《\(bookTitle)》有何关联？"), issue: issue)
                        } else {
                            quickAskChip(String(localized: "这个观点有什么局限？"), issue: issue)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(PodcastStyle.leafSurface(scheme))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(PodcastStyle.hairline(scheme), lineWidth: 0.5)
        )
        .shadow(
            color: scheme == .dark ? Color.black.opacity(0.45) : Color(yy: YYRGBA(51, 46, 41, 0.10)),
            radius: 18,
            y: 6
        )
        .frame(maxWidth: 620)
    }

    private func quickAskChip(_ text: String, issue: PodcastIssue) -> some View {
        PodcastPaperPill(title: text, height: 22, horizontalPadding: 9) {
            interruptQuestion = text
            sendInterrupt(issue)
        }
    }

    #if os(macOS)
    /// Detached floating `?` orb matching Book Reader's `MacReaderView.stepGuideToggleOrb` 1:1.
    private var podcastStepGuideOrb: some View {
        let paper = currentPaper
        let accent = paper.isEink ? paper.ink : tint.accent
        let active = !listenCardOpen && (!stepGuideSeen || stepGuideOpen)
        let hovered = hoveredControl == "stepGuide"
        let innerFill: Color = if active {
            paper.isEink ? paper.ink.opacity(0.12) : tint.accentSoft
        } else if hovered {
            paper.ink.opacity(paper.isDark ? 0.12 : 0.07)
        } else {
            .clear
        }
        return Button {
            if tocPopoverShown { tocPopoverShown = false }
            if listenCardOpen { listenCardOpen = false }
            if active {
                stepGuideSeen = true
                withAnimation(YYMotion.standard) { stepGuideOpen = false }
            } else {
                stepGuideSeen = true
                withAnimation(YYMotion.standard) { stepGuideOpen = true }
            }
        } label: {
            Image(systemName: "questionmark")
                .font(.yy(size: 13, weight: .semibold))
                .foregroundStyle(active ? accent : (hovered ? paper.ink : paper.ink2))
                .frame(width: 30, height: 30)
                .background(innerFill, in: .circle)
                .frame(width: 38, height: 38)
                .contentShape(.circle)
        }
        .buttonStyle(YYPressStyle(scale: 0.94))
        .onHover { over in hoveredControl = over ? "stepGuide" : (hoveredControl == "stepGuide" ? nil : hoveredControl) }
        .animation(YYMotion.quick, value: hovered)
        .animation(YYMotion.quick, value: active)
        .clipShape(Circle())
        .modifier(StepOrbGlass(paper: paper, active: active, accent: accent))
        .help(String(localized: "逐句朗读"))
        .accessibilityLabel(Text("逐句朗读"))
    }
    #endif

    private func readerTextControl(_ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.yy(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(hoveredControl == id ? YYColor.t1 : YYColor.t2)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hoveredControl == id ? YYColor.inset.opacity(0.6) : Color.clear)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in hoveredControl = over ? id : (hoveredControl == id ? nil : hoveredControl) }
    }

    /// iOS matching floating two-tier stationery podcast card (`YYColor.card` + `PodcastStyle.leafSurface`).
    private func phoneFloatingCard(_ issue: PodcastIssue, segments: [PlayerSegment], liveTime: Double) -> some View {
        let isPlayingNow = isActive && hub.isPlaying
        let curSeg = activeSegment(in: segments, at: liveTime)
        let topicCount = segments.filter { !$0.isAd }.count

        return VStack(spacing: 0) {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    if segments.count > 1, let curSeg {
                        Menu {
                            ForEach(segments) { seg in
                                Button {
                                    if !isActive { hub.start(issue, from: seg.startSec) }
                                    else { hub.seek(to: seg.startSec) }
                                } label: {
                                    Text("\(PodcastFormat.clock(seg.startSec))  \(seg.title)")
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if let tIdx = curSeg.topicIndex, topicCount > 0 {
                                    Text(String(format: "%02d/%02d", tIdx, topicCount))
                                        .font(.yy(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(YYColor.t2)
                                }
                                Text(curSeg.title)
                                    .font(.yy(size: 11.5, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                PodcastGlyphView(glyph: .chevronDown, size: 9.5, lineWidth: 1.5)
                                    .foregroundStyle(YYColor.t3)
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(issue.showTitle)
                            .font(.yy(size: 11.5, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text("\(PodcastFormat.clock(liveTime)) / \(PodcastFormat.clock(totalDuration))")
                        .font(.yy(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t3)
                        .fixedSize()
                }
                segmentedScrubber(issue, segments: segments, liveTime: liveTime)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 7)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 14,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 14,
                    style: .continuous
                )
                .fill(YYColor.card)
            )

            Rectangle().fill(YYColor.line).frame(height: 0.5)

            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    readerTextControl("-15s", id: "p-back") { hub.skip(by: -15) }

                    Button { hub.selectAndPlay(issue) } label: {
                        Image(systemName: isPlayingNow ? "pause.fill" : "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(YYColor.card)
                            .offset(x: isPlayingNow ? 0 : 1)
                            .frame(width: 30, height: 30)
                            .background(YYColor.t1, in: Circle())
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    .padding(.horizontal, 2)

                    readerTextControl("+15s", id: "p-fwd") { hub.skip(by: 15) }
                    listenCardTriggerButton(issue, liveTime: liveTime)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if hub.stepMode && !shownSentences.isEmpty {
                        Button { triggerClipMoment() } label: {
                            PodcastGlyphView(glyph: clipFlash ? .bookmarkFilled : .bookmark, size: 13.5, lineWidth: 1.45)
                                .foregroundStyle(clipFlash ? tint.accent : YYColor.t2)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("原声划线"))
                    }

                    if ShadowingFeature.enabled && !shownSentences.isEmpty {
                        PodcastPaperPill(
                            title: shadowing ? String(localized: "跟读中") : String(localized: "跟读"),
                            symbol: "waveform.and.mic",
                            accent: shadowing,
                            selected: shadowing,
                            height: 26,
                            horizontalPadding: 8
                        ) {
                            withAnimation(YYMotion.quick) {
                                if shadowing {
                                    stopPodcastShadowingPlayback()
                                    shadowingRequest = nil
                                } else {
                                    openPodcastShadowing(issue)
                                }
                            }
                        }
                    }

                    Button {
                        triggerClipMoment()
                    } label: {
                        PodcastGlyphView(glyph: clipFlash ? .bookmarkFilled : .bookmark, size: 13.5, lineWidth: 1.45)
                            .foregroundStyle(clipFlash ? tint.accent : YYColor.t2)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("原声划线"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(
                UnevenRoundedRectangle(
                    topLeadingRadius: 0,
                    bottomLeadingRadius: 14,
                    bottomTrailingRadius: 14,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(PodcastStyle.leafSurface(scheme))
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(PodcastStyle.hairline(scheme), lineWidth: 0.5)
        )
        .shadow(
            color: scheme == .dark ? Color.black.opacity(0.45) : Color(yy: YYRGBA(51, 46, 41, 0.12)),
            radius: 18,
            y: 6
        )
    }

    private struct SegLayout {
        let seg: PlayerSegment
        let x: CGFloat
        let width: CGFloat
    }

    private func computeSegLayouts(segments: [PlayerSegment], totalWidth: CGFloat, gap: CGFloat) -> [SegLayout] {
        guard !segments.isEmpty else { return [] }
        let usable = max(1, totalWidth - gap * CGFloat(max(0, segments.count - 1)))
        let totalDur = max(1, segments.reduce(0) { $0 + $1.duration })
        let minWeight = segments.count > 1 ? totalDur * 0.065 : totalDur
        let weights = segments.map { max($0.duration, minWeight) }
        let weightSum = max(1, weights.reduce(0, +))

        var out: [SegLayout] = []
        var cursor: CGFloat = 0
        for (i, seg) in segments.enumerated() {
            let w = usable * CGFloat(weights[i] / weightSum)
            out.append(SegLayout(seg: seg, x: cursor, width: max(4, w)))
            cursor += w + gap
        }
        return out
    }

    private func xPosition(for sec: Double, layouts: [SegLayout]) -> CGFloat {
        guard let first = layouts.first, let last = layouts.last else { return 0 }
        for item in layouts {
            if sec <= item.seg.endSec || item.seg.id == last.seg.id {
                let frac = min(1, max(0, (sec - item.seg.startSec) / item.seg.duration))
                return item.x + item.width * CGFloat(frac)
            }
        }
        return first.x
    }

    private func time(for x: CGFloat, layouts: [SegLayout]) -> Double {
        guard let first = layouts.first else { return 0 }
        var target = first
        for item in layouts {
            if x >= item.x - 1.5 {
                target = item
            } else {
                break
            }
        }
        let frac = min(1, max(0, Double((x - target.x) / max(1, target.width))))
        return target.seg.startSec + target.seg.duration * frac
    }

    /// Segmented Information-Density Scrubber:
    /// - Visually separates chapters with `3pt` gaps so listeners read structure at a glance.
    /// - Dims ad/intro folds, highlights active topic in `tint.accent`, marks saved clips in warm amber,
    ///   and glides a live floating preview pill (topic + clock) on hover or drag.
    private func segmentedScrubber(_ issue: PodcastIssue, segments: [PlayerSegment], liveTime: Double) -> some View {
        let activeDrag = hoveringScrub || scrubbingValue != nil
        let gap: CGFloat = segments.count > 1 ? 3.5 : 0
        let previewSec = scrubbingValue ?? hoverScrubSec
        let curSegID = activeSegment(in: segments, at: liveTime)?.id
        let previewSeg = previewSec.flatMap { activeSegment(in: segments, at: $0) }
        let clipGold = Color(yy: YYRGBA(201, 154, 59))
        let idleTrack = scheme == .dark
            ? Color.white.opacity(0.14)
            : Color(yy: YYRGBA(38, 34, 28, 0.13))
        let hoverTrack = scheme == .dark
            ? Color.white.opacity(0.22)
            : Color(yy: YYRGBA(38, 34, 28, 0.20))

        return GeometryReader { geo in
            let w = max(1, geo.size.width)
            let layouts = computeSegLayouts(segments: segments, totalWidth: w, gap: gap)
            let knobSize: CGFloat = activeDrag ? 10.5 : 8.5
            let knobX = max(knobSize / 2, min(w - knobSize / 2, xPosition(for: liveTime, layouts: layouts)))

            ZStack(alignment: .leading) {
                ForEach(layouts, id: \.seg.id) { item in
                    let isCurrent = item.seg.id == curSegID
                    let isHoveredSeg = previewSeg?.id == item.seg.id && previewSec != nil
                    let barH: CGFloat = item.seg.isAd
                        ? (isHoveredSeg ? 4.5 : 2.6)
                        : (isHoveredSeg ? 6.2 : (isCurrent ? (activeDrag ? 5.2 : 4.6) : (activeDrag ? 4.2 : 3.6)))
                    let fillFrac: CGFloat = {
                        if liveTime >= item.seg.endSec { return 1 }
                        if liveTime <= item.seg.startSec { return 0 }
                        return CGFloat((liveTime - item.seg.startSec) / item.seg.duration)
                    }()

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(isHoveredSeg ? hoverTrack : idleTrack)
                            .frame(width: item.width, height: barH)

                        if fillFrac > 0 {
                            Capsule()
                                .fill(
                                    item.seg.isAd
                                        ? YYColor.t3.opacity(0.55)
                                        : (isCurrent ? tint.accent : YYColor.t1.opacity(0.70))
                                )
                                .frame(width: max(barH, item.width * fillFrac), height: barH)
                        }

                        // Saved clip markers ("原声摘") inside this segment
                        ForEach(Array(item.seg.clipTimes.enumerated()), id: \.offset) { _, clipSec in
                            let cFrac = min(1, max(0, CGFloat((clipSec - item.seg.startSec) / item.seg.duration)))
                            Capsule()
                                .fill(clipGold)
                                .frame(width: 2.5, height: barH + 2.5)
                                .offset(x: max(0, min(item.width - 2.5, item.width * cFrac - 1.25)))
                        }
                    }
                    .opacity(item.seg.isAd ? (isHoveredSeg ? 0.78 : 0.42) : 1.0)
                    .position(x: item.x + item.width / 2, y: geo.size.height / 2)
                }

                // Active playhead knob
                Circle()
                    .fill(scrubbingValue != nil ? tint.accent : YYColor.t1)
                    .frame(width: knobSize, height: knobSize)
                    .overlay(Circle().stroke(YYColor.card, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    .position(x: knobX, y: geo.size.height / 2)

                // Floating live hover/drag preview tooltip (`03 · 流体智力与 ARC-AGI · 14:22`)
                if let pSec = previewSec, let pSeg = previewSeg {
                    let rawX = xPosition(for: pSec, layouts: layouts)
                    let clampedX = max(56, min(w - 56, rawX))
                    HStack(spacing: 5) {
                        if pSeg.isAd {
                            Text("赞助")
                                .font(.yy(size: 9.5, weight: .semibold))
                                .foregroundStyle(YYColor.card.opacity(0.72))
                        } else if let tIdx = pSeg.topicIndex, segments.count > 1 {
                            Text(String(format: "%02d", tIdx))
                                .font(.yy(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(YYColor.card.opacity(0.75))
                        }
                        if segments.count > 1 {
                            Text(pSeg.title)
                                .font(.yy(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Text("·")
                                .opacity(0.45)
                        }
                        Text(PodcastFormat.clock(pSec))
                            .font(.yy(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(YYColor.card)
                    .padding(.horizontal, 9)
                    .frame(height: 23)
                    .frame(maxWidth: 240)
                    .background(YYColor.t1, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 7, y: 2)
                    .fixedSize()
                    .position(x: clampedX, y: -18)
                    .allowsHitTesting(false)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            #if os(macOS)
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    hoveringScrub = true
                    hoverScrubSec = time(for: loc.x, layouts: layouts)
                case .ended:
                    hoveringScrub = false
                    hoverScrubSec = nil
                }
            }
            #endif
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard totalDuration > 0 else { return }
                        scrubbingValue = time(for: v.location.x, layouts: layouts)
                    }
                    .onEnded { v in
                        guard totalDuration > 0 else { return }
                        let target = time(for: v.location.x, layouts: layouts)
                        scrubbingValue = nil
                        if !isActive { hub.start(issue, from: target) }
                        else { hub.seek(to: target) }
                    }
            )
        }
        .frame(height: 18)
        .animation(YYMotion.quick, value: hoveringScrub)
    }

    private func triggerClipMoment() {
        Task {
            if let issue, !isActive {
                hub.start(issue, from: displayedTime)
                hub.pause()
            }
            if await hub.markCurrentMoment() != nil {
                hasNewClipDot = true
                clipFlashTask?.cancel()
                clipFlash = true
                #if os(macOS)
        showToast(String(localized: "已记下原声片段，存入右侧「书摘」"))
        #else
        showToast(String(localized: "已记下原声片段，存入「书摘」"))
        #endif
                clipFlashTask = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { clipFlash = false }
                }
            }
        }
    }

    private func showToast(_ text: String, icon: String = "checkmark") {
        library.note(icon: icon, text, "")
    }

    private func beginInterrupt() {
        latestInterruptReply = nil
        interrupting = true
        hub.setDucking(true)
        interruptFocused = true
    }

    private func closeInterrupt() {
        interrupting = false
        latestInterruptReply = nil
        interruptQuestion = ""
        interruptFocused = false
        hub.resumeAfterInterrupt()
    }

    private func dismissInterruptWithoutResume() {
        interrupting = false
        latestInterruptReply = nil
        interruptQuestion = ""
        interruptFocused = false
        hub.stopVoiceInterrupt(cancel: true)
        hub.stopSpeakingInterruptAnswer()
        hub.setDucking(false)
    }

    private func toggleVoiceDictation(_ issue: PodcastIssue) {
        guard !hub.isStartingVoiceInterrupt else { return }
        if hub.isListeningInterrupt {
            hub.stopVoiceInterrupt(cancel: false)
            let trimmed = interruptQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                sendInterrupt(issue)
            }
        } else {
            latestInterruptReply = nil
            interruptFocused = false
            let lang = CohereListener.normalizeRequestLanguage(issue.language)
            Task {
                let started = await hub.startVoiceInterrupt(language: lang) { partial in
                    interruptQuestion = partial
                }
                if !started {
                    interruptFocused = true
                }
            }
        }
    }

    private func sendInterrupt(_ issue: PodcastIssue) {
        hub.stopVoiceInterrupt(cancel: true)
        let q = interruptQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        sendingInterrupt = true
        Task {
            let saved = await hub.submitInterrupt(issueID: issue.id, question: q)
            interruptQuestion = ""
            sendingInterrupt = false
            if let saved {
                latestInterruptReply = saved
            }
        }
    }
}

/// Isolates 4Hz `hub.currentTime` observation exclusively to the bottom player dock so the
/// multi-hundred-sentence transcript view is never invalidated on sub-second audio progress ticks.
private struct PodcastLiveTimeScope<Content: View>: View {
    let hub: PodcastHub
    let isActive: Bool
    let fallbackTime: Double
    let scrubbingValue: Double?
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        let t = scrubbingValue ?? (isActive ? hub.currentTime : fallbackTime)
        content(t)
    }
}

/// Subtle organic 5-bar live acoustic indicator driven by real microphone RMS level during voice interject.
private struct VoiceLevelBars: View {
    let level: CGFloat
    let tint: Color

    private let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.72, 0.40]

    var body: some View {
        HStack(spacing: 1.8) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(tint)
                    .frame(width: 2, height: max(4, min(13, 3.5 + 10.5 * level * w)))
            }
        }
        .frame(height: 13)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

/// Book-Reader-identical Listen popover card (`ListenCard` 1:1) for Podcast playback:
/// speed slider (`0.8× .. 3×` · 不变调), per-episode independent volume (`0%–150%` · 跟随系统),
/// in-card sliding `朗读高亮` visual picker subpage, and `逐句模式` / `盲听` toggle tiles.
private struct PodcastListenCard: View {
    let hub: PodcastHub
    let issue: PodcastIssue
    let hasSentences: Bool
    let remainingMinutes: Int
    let listenOnly: Bool
    var coverMode: Bool = false
    let readHighlightStyle: ReadHighlightStyle
    let readHighlightColor: String?
    var scrubberHeader: AnyView? = nil
    let onUpdateHighlight: ((inout ReaderSettings) -> Void) -> Void
    let onToggleStepMode: (Bool) -> Void
    let onToggleBlind: () -> Void
    var onToggleCover: (() -> Void)? = nil
    let onOpenShadowing: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var highlightOpen = false
    @State private var previewDark = false
    @State private var hoveringHighlightRow = false
    @State private var mainHeight: CGFloat = 0

    private let tint = YYTint.standard
    private let palette = colorPalette()
    private static let rateMarks: [Float] = [0.8, 1.0, 1.5, 2.0, 2.5, 3.0]

    private var activePaper: YYPaper {
        scheme == .dark ? Paper.kamiNight.tokens : Paper.kami.tokens
    }

    var body: some View {
        Group {
            if highlightOpen {
                highlightSubpage
                    .frame(minHeight: mainHeight, alignment: .top)
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity)
                            )
                    )
            } else {
                mainContent
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
                        if h > 0, !highlightOpen { mainHeight = ceil(h) }
                    }
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .leading).combined(with: .opacity),
                                removal: .move(edge: .leading).combined(with: .opacity)
                            )
                    )
            }
        }
        .clipped()
        .animation(YYMotion.standard, value: highlightOpen)
        .padding(.horizontal, 16)
        #if os(iOS)
        .padding(.top, 20)
        .padding(.bottom, 18)
        #else
        .padding(.vertical, 14)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        #endif
        .onAppear { previewDark = scheme == .dark }
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(macOS)
            HStack(spacing: 6) {
                Text("播客").font(.yy(size: 13.5, weight: .bold)).foregroundStyle(YYColor.t1)
                Spacer()
                if hub.stepMode && hasSentences {
                    HStack(spacing: 4) {
                        keyCap("↑")
                        keyCap("↓")
                        Text("上下句").padding(.trailing, 3)
                        keyCap("←")
                        Text("重播").padding(.trailing, 3)
                        keyCap("→")
                        Text("句末停").padding(.trailing, 3)
                        keyCap("H")
                        Text("原声划线")
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                } else {
                    HStack(spacing: 4) {
                        keyCap(String(localized: "空格"))
                        Text("播停").padding(.trailing, 4)
                        keyCap("[")
                        keyCap("]")
                        Text("上一句 / 下一句")
                    }
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                }
            }
            #else
            HStack(alignment: .center) {
                Text("播客")
                    .font(.yy(size: 15, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
            }
            .padding(.horizontal, 2)
            #endif

            if let scrubberHeader {
                scrubberHeader
                Rectangle().fill(YYColor.line).frame(height: 0.5)
            }

            speedSection

            volumeSection

            if hasSentences {
                highlightRow
            }

            tilesSection
        }
    }

    private var volumeSection: some View {
        let vol = hub.volumeState(for: issue.id)
        return BookVolumeControl(
            followSystem: vol.followSystem,
            volume: vol.clampedVolume,
            onFollowSystemChange: { hub.setFollowSystemVolume($0, for: issue.id) },
            onVolumeChange: { hub.setIssueVolume($0, for: issue.id) },
            onToggleMute: { hub.toggleMute(for: issue.id) }
        )
    }

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("速度").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                Text(rateText(hub.rate) + "×").font(.yy(size: 17, weight: .bold)).foregroundStyle(YYColor.t1)
                Text("不变调")
                    .font(.yy(size: 10, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(YYColor.inset, in: .rect(cornerRadius: 5))
                Spacer()
                Text("本集约剩 \(remainingMinutes) 分钟")
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
            }
            .monospacedDigit()
            .padding(.horizontal, 2)

            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { min(3.0, max(0.8, Double(hub.rate))) },
                        set: { hub.rate = Float(($0 * 10).rounded() / 10) }
                    ),
                    in: 0.8 ... 3.0
                )
                .controlSize(.small)
                .accessibilityLabel(Text("速度"))
                .accessibilityValue(Text(String(format: "%.1f×", hub.rate)))
                .tint(YYTint.standard.fill)

                GeometryReader { g in
                    ForEach(Self.rateMarks, id: \.self) { mark in
                        Button { hub.rate = mark } label: {
                            Text(rateText(mark))
                                .font(.yy(size: 10, weight: abs(hub.rate - mark) < 0.05 ? .bold : .regular))
                                .foregroundStyle(abs(hub.rate - mark) < 0.05 ? YYColor.t1 : YYColor.t3)
                                .fixedSize()
                        }
                        .buttonStyle(.plain)
                        .position(x: 8 + (g.size.width - 16) * CGFloat((mark - 0.8) / 2.2), y: 7)
                    }
                }
                .frame(height: 14)
            }
            .padding(.horizontal, 9)
            .padding(.top, 2)
        }
    }

    private var highlightRow: some View {
        let accent = YYHexColor.previewColors(
            spec: readHighlightColor,
            dark: scheme == .dark,
            style: readHighlightStyle,
            paper: activePaper
        ).fg

        return Button {
            previewDark = scheme == .dark
            withAnimation(YYMotion.standard) { highlightOpen = true }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "highlighter")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .frame(width: 18)
                Text("朗读高亮")
                    .font(.yy(size: 12, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                Circle()
                    .fill(accent)
                    .frame(width: 8.5, height: 8.5)
                Text("\(readHighlightStyle.title) · \(YYHexColor.swatchLabel(for: readHighlightColor, palette: palette))")
                    .font(.yy(size: 11))
                    .foregroundStyle(YYColor.t2)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 9.5, weight: .semibold))
                    .foregroundStyle(YYColor.t3)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .background(hoveringHighlightRow ? YYColor.inset.opacity(0.65) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { hoveringHighlightRow = $0 }
        #endif
    }

    @ViewBuilder
    private var tilesSection: some View {
        let stepDetail: String = if hasSentences {
            hub.stepMode ? String(localized: "每句停下") : String(localized: "关")
        } else {
            hub.stepMode ? String(localized: "待字幕就绪") : String(localized: "需先有字幕")
        }
        let items = Group {
            modeTile(
                icon: "arrow.down.to.line",
                title: String(localized: "逐句模式"),
                detail: stepDetail,
                on: hub.stepMode
            ) {
                onToggleStepMode(!hub.stepMode)
            }
            .help(String(localized: "每句朗读完毕自动暂停，按下一句继续"))

            modeTile(
                icon: "eye.slash",
                title: String(localized: "盲听"),
                detail: listenOnly ? String(localized: "已隐藏正文") : String(localized: "隐藏正文"),
                on: listenOnly
            ) {
                onToggleBlind()
            }
            #if os(macOS)
            .help(String(localized: "隐藏正文，悬停或点击句子可查看原文"))
            #else
            .help(String(localized: "隐藏正文，轻点句子可查看原文"))
            #endif

            if let onToggleCover {
                modeTile(
                    icon: "headphones",
                    title: String(localized: "纯听封面"),
                    detail: coverMode ? String(localized: "已开启") : String(localized: "只听封面"),
                    on: coverMode
                ) {
                    onToggleCover()
                }
                .help(String(localized: "切换至纯听封面模式"))
            }

            #if os(macOS)
            modeTile(
                icon: "captions.bubble",
                title: String(localized: "桌面书词"),
                detail: CaptionEngine.shared.shouldDisplayOverlay ? CaptionEngine.shared.settings.style.displayName : String(localized: "关"),
                on: CaptionEngine.shared.shouldDisplayOverlay
            ) {
                CaptionEngine.shared.toggleEnabledFromUI()
            }
            .help(String(localized: "开启或关闭桌面悬浮书词 (⌥⇧D)"))
            #elseif os(iOS)
            modeTile(
                icon: "pip",
                title: String(localized: "悬浮书词"),
                detail: IOSCaptionPiPController.shared.isPiPActive ? String(localized: "画中画开") : CaptionEngine.shared.settings.style.displayName,
                on: IOSCaptionPiPController.shared.isPiPActive
            ) {
                IOSCaptionPiPController.shared.togglePiP()
            }
            #endif

            if ShadowingFeature.enabled {
                modeTile(
                    icon: "waveform.and.mic",
                    title: String(localized: "跟读"),
                    detail: hasSentences ? String(localized: "专注练句") : String(localized: "需先有字幕"),
                    on: false
                ) {
                    onOpenShadowing()
                }
                .help(String(localized: "打开专注跟读练习页，逐句听读与评分"))
            }
        }

        #if os(iOS)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
            items
        }
        #else
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
            items
        }
        #endif
    }

    private var highlightSubpage: some View {
        let previewPaper = previewDark ? Paper.kamiNight.tokens : Paper.kami.tokens
        let accent = YYHexColor.previewColors(
            spec: readHighlightColor,
            dark: previewDark,
            style: readHighlightStyle,
            paper: previewPaper
        ).fg

        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Text("朗读高亮")
                    .font(.yy(size: 14, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                HStack {
                    Button {
                        withAnimation(YYMotion.standard) { highlightOpen = false }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.yy(size: 12, weight: .semibold))
                            Text("播客")
                                .font(.yy(size: 13, weight: .medium))
                        }
                        .foregroundStyle(YYColor.t2)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(YYPressStyle(scale: 0.94))
                    Spacer()
                }
            }

            ReadHighlightPreviewCard(
                style: readHighlightStyle,
                colorSpec: readHighlightColor,
                previewDark: $previewDark
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高亮方式")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(readHighlightStyle.detail)
                        .font(.yy(size: 10))
                        .foregroundStyle(YYColor.t3)
                        .lineLimit(1)
                }
                ReadHighlightStyleRow(selected: readHighlightStyle, accent: accent, compact: true) { style in
                    onUpdateHighlight { $0.readHighlight = style }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高亮颜色")
                        .font(.yy(size: 11.5, weight: .medium))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Text(YYHexColor.swatchLabel(for: readHighlightColor, palette: palette))
                        .font(.yy(size: 10.5, weight: .medium))
                        .foregroundStyle(YYColor.t2)
                }
                ColorSwatchStrip(
                    selectedSpec: readHighlightColor,
                    allowAuto: true,
                    dark: previewDark
                ) { picked in
                    onUpdateHighlight { $0.readHighlightColor = picked }
                }
            }
        }
    }

    private func modeTile(icon: String, title: String, detail: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.yy(size: 14, weight: .medium))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.yy(size: 11.5, weight: .semibold))
                    Text(detail).font(.yy(size: 10)).foregroundStyle(YYColor.t2)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? tint.accent : YYColor.t1)
            .padding(.horizontal, 10)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background(on ? tint.accentSoft : YYColor.inset, in: .rect(cornerRadius: 12))
            .animation(YYMotion.quick, value: on)
            .contentShape(.rect)
        }
        .buttonStyle(YYPressStyle(scale: 0.97))
    }

    private func keyCap(_ text: String) -> some View {
        Text(text)
            .font(.yy(size: 10, weight: .semibold))
            .foregroundStyle(YYColor.t1)
            .padding(.horizontal, 4)
            .frame(minWidth: 18)
            .frame(height: 17)
            .background(YYColor.inset, in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(YYColor.line, lineWidth: 0.5))
    }

    private func rateText(_ rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(1)))
    }
}

#if os(macOS)
/// Window-scoped local `keyDown` monitor for `PodcastReaderView` (matching `SettingsWindowKeys`
/// and `VoicePickerKeys`) so sentence navigation keys (`↑` / `↓` / `←` / `→` / `Space` / `H` / `[` / `]`)
/// are consumed cleanly before AppKit/SwiftUI sends arrow keys to `MacShelfView`'s sidebar.
private struct PodcastReaderKeyMonitor: NSViewRepresentable {
    var handle: (NSEvent, Bool) -> Bool

    final class Host: NSView {
        var handle: ((NSEvent, Bool) -> Bool)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window else { return false }
                    guard NSApp.modalWindow == nil, window.attachedSheet == nil else { return false }
                    let isHostWindow = event.window === window
                    let isChildPopover = event.window?.parent === window
                    guard isHostWindow || isChildPopover else { return false }
                    return self.handle?(event, isChildPopover) ?? false
                }
                return handled ? nil : event
            }
        }

        deinit { monitor.map(NSEvent.removeMonitor) }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.handle = handle
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.handle = handle
    }
}
#endif

private struct StoredPodcastMark: Codable {
    let id: String
    let startSentence: UInt32
    let startOffset: UInt32
    let endSentence: UInt32
    let endOffset: UInt32
    let text: String
    let styleCSS: String
    let note: String?
    let startSec: Double?
    let endSec: Double?
    let createdAt: Int64

    init(_ m: MediaReaderMark) {
        id = m.id
        startSentence = m.start.sentence
        startOffset = m.start.offset
        endSentence = m.end.sentence
        endOffset = m.end.offset
        text = m.text
        styleCSS = m.style.css
        note = m.note
        startSec = m.startSec
        endSec = m.endSec
        createdAt = m.createdAt
    }

    var asMediaMark: MediaReaderMark {
        MediaReaderMark(
            id: id,
            section: 0,
            start: TextPoint(sentence: startSentence, offset: startOffset),
            end: TextPoint(sentence: endSentence, offset: endOffset),
            text: text,
            style: MarkStyle(css: styleCSS) ?? .yellow,
            note: note,
            startSec: startSec,
            endSec: endSec,
            createdAt: createdAt
        )
    }
}
