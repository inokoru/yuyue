import AVFoundation
import os
import SwiftUI
import YuyueCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// One open book: where the reader is, how the pages look, and the voice reading it aloud.
@Observable
final class ReaderModel {
    let bookID: String
    /// Non-nil when this reader displays a PDF book's derived reflowable text layer.
    let parentPdfID: String?
    /// Shelf book ID (`parentPdfID` for PDF reflow sessions, otherwise `bookID`).
    var shelfBookID: String { parentPdfID ?? bookID }
    private(set) var isOpening = true
    private(set) var detail: BookDetail? {
        didSet {
            cachedTocChapters = nil
            cachedUnitPrefix = nil
            cachedProgressNav = nil
        }
    }
    @ObservationIgnored var cachedTocChapters: [TocChapter]?
    /// Prefix sums of `units` for `linear && kind == .text` sections: `prefix[i]` = total units in sections `< i`.
    @ObservationIgnored var cachedUnitPrefix: (prefix: [Double], total: Double)?
    @ObservationIgnored var cachedProgressNav: (navigable: [TocChapter], starts: [Double], segments: [ProgressSegment])?
    private(set) var settings: ReaderSettings
    /// Whether this book keeps settings of its own (只用于这本书).
    private(set) var ownSettings = false
    /// 自动翻页: the running session and the screen it last measured. Nothing here is persisted.
    @ObservationIgnored let autoPage = AutoPage()
    /// The layout 自动翻页 asked for (左右翻页 / 上下滚动) while a session runs.
    private var autoLayout: LayoutMode?
    /// The Mac window's panel on the right.
    var panel: ReaderPanel?
    /// Words handed to the companion (问), and where they sit on the page.
    var companionQuote: String?
    var companionAnchor: CompanionAnchor?
    /// Return spot saved before jumping to a Book Companion citation so the reader can return cleanly.
    var companionReturnSpot: Position?
    /// Optional interceptors used by `PdfReaderSession` so Companion citations jump/play the
    /// visible original PDF page when the user stays in original PDF mode.
    @ObservationIgnored var onJumpToCompanionSource: ((Position) -> Bool)?
    @ObservationIgnored var onPlayFromCompanionSource: ((Position) -> Bool)?
    /// Returning can load another WebView asynchronously. Ignore confirmations from the outgoing page.
    @ObservationIgnored var pendingCoverageReturn: Position?
    /// Last sentence actually finished playing aloud (used as companion anchor when listening).
    private var lastHeardSpot: Position?
    var companionListeningPosition: Position? {
        guard let player, let current = player.spot, let heard = lastHeardSpot,
              current.section == heard.section,
              abs(current.sentence - Int(heard.sentence)) <= 1 else { return nil }
        if listenOnly && player.state == .paused { return heard }
        return player.state == .playing && (listenOnly || (following && isOnScreen(current))) ? heard : nil
    }
    /// Calibration generation shared by the confirmed viewport events in this batch.
    @ObservationIgnored private var pendingReadGeneration: String?
    @ObservationIgnored private var pendingReadSpans: [TextSpan] = []
    @ObservationIgnored private var deferredReadSpans: [TextSpan] = []
    @ObservationIgnored private var textRevisionDigest: String?
    @ObservationIgnored private let textRevisionEpoch = OSAllocatedUnfairLock(initialState: 0)
    @ObservationIgnored private var revisionWarmTask: Task<Void, Never>?
    @ObservationIgnored private var pendingFlushTask: Task<Void, Never>?
    /// 与书对话.
    let companion = BookCompanion()
    /// 每章摘要: CRDT-synced per-chapter AI summaries + chapter-top headnote controller.
    let chapterSummaries = ChapterSummaryController()
    /// 搜索 · 问 ⌘K over this window.
    var quickSearchShown = false
    /// 外文原著: the word clicked, and its card.
    var lookup: WordLookup? {
        didSet { syncBottomClearance() }
    }
    var fullDefinitionShown = false
    /// This book's words in the 生词本, in reading order.
    var bookWords: [VocabWord] = []
    /// 双击一句只翻这一句.
    var sentenceTranslation: SentenceTranslation?
    /// Live in-flight section translation progress for toolbar / title-bar chrome.
    struct TranslateProgress: Equatable {
        let section: UInt32
        let targetLabel: String
        let engineName: String
        let completed: Int
        let total: Int
        let fallbackFrom: String?
    }

    /// 译: 原文 / 译文对照 / 仅译文.
    var translateMode: TranslateMode = .off
    /// Per-book target language override (`"auto"`, `"zh-baihua"`, or an ISO language code from `translateSupportedLanguages()`).
    var translateTargetLang: String = "auto"
    /// Last active translation style remembered for one-tap toolbar toggle.
    var lastActiveTranslateMode: TranslateMode = .bilingual
    /// Non-nil while the active section is actively fetching/streaming translations.
    var translateProgress: TranslateProgress?
    var translateShown: Bool { translateMode != .off }
    /// In-memory paragraph translation cache per section (populated by `translateParagraphs` or disk warmup)
    /// so Desktop Book-Lyrics can show bilingual translations without blocking playback.
    @ObservationIgnored var cachedSectionTranslations: [UInt32: [String: String]] = [:]
    @ObservationIgnored var warmedTranslationSections: Set<UInt32> = []
    @ObservationIgnored let translator = Translator()
    @ObservationIgnored var speaker: AVSpeechSynthesizer?
    /// 只听: the text hidden while the voice reads.
    var listenOnly = false {
        didSet { syncBottomClearance() }
    }
    /// 沉浸阅读: only the words on the page.
    var immersive = false {
        didSet {
            barsAway = false
            applyImmersive()
        }
    }

    private func applyImmersive() {
        // 墨水屏模式 turns whole pages, never slides them.
        pager.calm = (immersive && ImmersivePrefs.stillPages) || einkOn
        pager.marksHidden = immersive && ImmersivePrefs.hidesMarks
        pager.glossesHidden = immersive && ImmersivePrefs.hidesHints
        syncBottomClearance()
        if immersive { panel = nil }
    }

    #if os(iOS)
    var canTuckPlaybackCapsule: Bool { !listenOnly && capsuleAlert == nil }

    var showsFullBottomCapsule: Bool {
        if capsuleAlert != nil && !immersive && !barsAway { return true }
        if playerTucked && !listenOnly { return false }
        return chromeShown || (!immersive && listenOnly)
    }
    #endif

    private func syncBottomClearance() {
        #if os(iOS)
        if lookup != nil {
            pager.bottomClearance = 16
        } else if searchShown || showsFullBottomCapsule {
            pager.bottomClearance = 66
        } else if (playerTucked && !listenOnly) || (isPlaying && barsAway && !listenOnly) {
            pager.bottomClearance = 48
        } else if !immersive && !barsAway {
            pager.bottomClearance = 28
        } else {
            pager.bottomClearance = 16
        }
        #endif
    }
    /// Local device 墨水屏模式 state (never synced across devices).
    private(set) var einkOn = EInk.on
    private(set) var einkGrayscale = EInk.grayscale
    /// The resolved paper currently applied to the pager, so appearance switches trigger an update.
    private var appliedPaper: PaperAppearance.Resolved
    /// Whether `hideChapterMeta` was applied to the pager, so toggling it refreshes open pages immediately.
    private var appliedHideChapterMeta = ImmersivePrefs.hidesChapterMeta
    /// The section on screen, and its page.
    private(set) var section: UInt32?
    private(set) var page = 0
    private(set) var pageCount = 1
    /// Active column count (1 or 2) and outer margin in points reported by the pager.
    private(set) var activeColumns = 1
    private(set) var activeSideMargin: CGFloat = 24
    /// Latest laid-out viewport dimensions reported by the reader bridge (CSS px / points).
    private(set) var activePageWidth: Double = 0
    private(set) var activePageHeight: Double = 0
    /// Measured section layouts under the current typography/viewport signature for stable book-page calibration.
    var sectionPageSamples: [UInt32: SectionPageSample] = [:]
    @ObservationIgnored var sectionPageSampleSignature = ""
    var chromeShown = false {
        didSet {
            if chromeShown { barsAway = false }
            syncBottomClearance()
        }
    }
    /// User collapsed the playback capsule into a corner orb while reading along.
    var playerTucked = false {
        didSet { syncBottomClearance() }
    }
    /// Screen side the tucked orb sits on. Swiping the capsule left or right sets this.
    var playerTuckOnRight = true
    /// Scrolling down the page sent the controls away, and the top bar if it was up.
    private(set) var barsAway = false {
        didSet { syncBottomClearance() }
    }
    func expandListenBar() {
        playerTucked = false
        chromeShown = true
    }

    /// Active focused shadowing practice session launched from 听书 / 选段 / 查词.
    var shadowingRequest: ShadowingPracticeRequest?

    func openBookShadowingStream() {
        dismissCards()
        if let req = ShadowingPracticeRequest.forBookStream(model: self) {
            shadowingRequest = req
        } else {
            show(Library.Toast(icon: "waveform.and.mic", title: String(localized: "当前章节暂无可跟读的句子"), detail: ""))
        }
    }

    func openSelectionShadowing(
        _ rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false,
        section: UInt32? = nil,
        language: String? = nil
    ) {
        dismissCards()
        if let req = ShadowingPracticeRequest.forBookSelection(
            model: self,
            rawText: rawText,
            contextSentence: contextSentence,
            initialWordInfo: initialWordInfo,
            forceWord: forceWord,
            section: section,
            languageOverride: language
        ) {
            shadowingRequest = req
        }
    }

    /// Opens the in-sheet quick coloring flow for a freshly selected passage.
    func openQuickColor(for rawText: String) {
        dismissCards()
        chromeShown = false
        quickColorSelection = QuickColorSelection(text: rawText)
    }

    /// Opens the full 着色规则 sheet, optionally pre-opening the editor with `draft`.
    func openColorRules(prefill draft: ColorRule? = nil) {
        pendingColorRuleDraft = draft
        colorRulesShown = true
    }
    var tocShown = false
    /// Initial tab when opening TOC sheet: 0 = 目录, 1 = 书签, 2 = 笔记.
    var tocInitialTab = 0
    var settingsShown = false
    /// 替换规则, from 更多 or the menu bar.
    var rulesShown = false
    /// 着色规则, from 更多.
    var colorRulesShown = false
    /// 选词快速着色（原生弹层内配色），传入当前划选词句。
    struct QuickColorSelection: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }
    var quickColorSelection: QuickColorSelection?
    /// 从选词着色弹层点「更多设置」时，带草稿直达完整着色规则编辑页。
    var pendingColorRuleDraft: ColorRule?
    /// 朗读高亮独立设置卡, from 更多.
    var readHighlightShown = false
    /// 替换规则 was opened from 排版, so its ‹ goes back there. From the menu it has no ‹.
    var rulesFromSettings = false
    /// Morphing states for the bottom listening capsule (e.g. smart rewind after pause).
    enum ListenCapsuleMode: Equatable {
        case idle
        case rewound(sentenceNumber: Int)
    }
    var capsuleMode: ListenCapsuleMode = .idle
    @ObservationIgnored private var capsuleResetTask: Task<Void, Never>?
    /// 字样册 (更多字体), opened from the Mac Aa card onto the reader window so it isn't clipped to the popover.
    var fontBookShown = false
    /// 气泡模式: the dialogue as bubbles, kept per book (decoupled from audio).
    var bubbles = false {
        didSet {
            guard bubbles != oldValue else { return }
            pager.bubbles = bubbles
            try? core.setBookBubbles(bookId: bookID, on: bubbles)
            if bubbles, let sec = section {
                // Auto-trigger lightweight 1-Pass attribution for the current chapter if LLM is configured.
                if CastScriptWorker.llmConfig != nil,
                   (try? core.castSectionStatus(bookId: bookID, section: sec))?.attributedQuotes == 0 {
                    CastScriptWorker.shared.attributeSection(core: core, bookID: bookID, section: sec, prefetchNext: false)
                }
            }
        }
    }
    /// Whether the book has enough dialogue for 气泡 and 人物: books without (essays, papers)
    /// don't offer them.
    private(set) var hasDialogue = false
    @ObservationIgnored nonisolated(unsafe) private var castObserver: NSObjectProtocol?
    /// 编码和目录, for a TXT.
    var txtShown = false
    var failure: String?
    let openBlocked: BlockedBook?
    let player: Player?

    /// The sentence the reader is at in the current section: the one being read aloud, or the
    /// first on the page.
    private(set) var sentence = 0
    /// Monotonic furthest section ever reached in this book (for permanent TOC read markers).
    private(set) var furthestSection: UInt32 = 0
    var marks: [Mark] = []
    var bookmarks: [Bookmark] = []
    var times: [UInt32: SectionTime] = [:]
    /// Text selected on the page, for the card over it.
    var selection: TextSelection?
    /// Existing highlight partially overlapping `selection`, so the card still offers one-tap removal.
    var overlappingSelectionMark: Mark?
    /// A highlight clicked on the page, for the card over it.
    var openMark: OpenMark? {
        didSet {
            if openMark?.mark.id != oldValue?.mark.id {
                if openMark == nil { markDragging = false }
                pager.setActiveMark(openMark?.mark.id)
            }
        }
    }
    /// True while dragging a highlight's start/end handle on the page.
    var markDragging = false
    /// 气泡: a bubble's avatar clicked, the card for who says it over the page.
    var speakerPick: SpeakerPick?
    /// 别的人物… from that card: the whole cast to search.
    var speakerOthers: SpeakerPick?
    /// 脚注: a note marker tapped, its note in a card over the page.
    var openNote: OpenNote?
    /// 放大图片: a book illustration or diagram tapped, shown in a zoomable lightbox (#192).
    var openImage: ReaderMessage.ImageHit?
    /// 书内搜索.
    var searchShown = false
    /// Progress jump card (`⌘⌥G`, titlebar click, or TOC percentage tap).
    var progressJumpShown = false
    var progressJumpEditing = false {
        didSet { syncBottomClearance() }
    }
    /// Bumped when the open search field should take the keyboard again.
    var searchFieldWanted = 0
    var query = ""
    var hits: [SearchHit] = []
    /// 局域网传录音: this book's recording, laid out on another device but not here, and a Mac
    /// nearby that has it.
    var missingRecording: String?
    var recordingOffer: RecordingFetch.Offer?
    /// 文字版: made from a recording's words; the page says so.
    @ObservationIgnored lazy var textVersion: Bool = core.audiobookIsTextVersion(book: bookID)
    /// 逐词跟读's word times, by "section.sentence".
    @ObservationIgnored var wordCache: [String: [Double]?] = [:]
    var hitIndex: Int?
    /// The colour a highlight gets when none is picked: the last one used.
    var lastStyle: MarkStyle = .yellow
    /// The undo note at the bottom of the page.
    var toast: Library.Toast?
    /// 进度冲突: where another device read to, offered when the book opens.
    var elsewhere: Elsewhere?
    /// 回到原处: where the reader was before jumping off (目录, 搜索, a link, 出处), kept until
    /// a few pages have been read in the new place.
    private(set) var returnTo: (position: Position, page: Int?)?
    /// 前情提要, over the page until 接着读 or a page is turned.
    var recap: Recap?
    /// 正文模式: the quote last right-clicked, for the menu's 谁说的.
    @ObservationIgnored var contextLine: (section: UInt32, line: BubbleLine, at: CGPoint)?
    /// The sentence last right-clicked, for the menu's 从这句读.
    @ObservationIgnored var contextSentence: (section: UInt32, sentence: Int)?
    /// The highlight and foreign word under the last right-click, for context-menu lookup/actions.
    @ObservationIgnored var contextMarkId: String?
    @ObservationIgnored var contextWord: ReaderMessage.Word?
    @ObservationIgnored var contextPoint: CGPoint = .zero

    var contextMark: Mark? {
        guard let id = contextMarkId else { return nil }
        return marks.first(where: { $0.id == id })
    }
    /// Bumped when the recording's guide (`RecordingGuide`) is loaded again.
    var guideVersion = 0
    /// Chapters' unread sentences shown dim, while the recording reads.
    @ObservationIgnored var unreadShown = false
    /// 回到昨晚: the timer stopped the voice last time; where it was set.
    var sleepReturn: SleepReturn?
    /// Explicitly tapped TOC entry ID for same-section multi-anchor navigation (e.g. Markdown),
    /// preserved until the reader moves to another page or section.
    private(set) var pinnedTocChapterID: Int?
    @ObservationIgnored private var pendingPinnedTocID: Int?
    @ObservationIgnored private var pinnedTocOrigin: (section: UInt32?, page: Int)?
    @ObservationIgnored private var turnsSinceJump = 0
    @ObservationIgnored private var jumpHits = false
    @ObservationIgnored private var jumpHitTurns = 0

    struct Elsewhere {
        let progress: ReadingProgress
        /// How far this device is.
        let here: Double
        let text: String?
        let chapter: String?
    }

    @ObservationIgnored let pager: ReaderPager
    @ObservationIgnored let core: YuyueCore
    @ObservationIgnored private(set) weak var library: Library?
    @ObservationIgnored private var madeNoteSender: NoteSender?
    /// 导出笔记's sends, told on the page.
    var noteSender: NoteSender {
        if let s = madeNoteSender { return s }
        let s = NoteSender(core: core) { [weak self] in self?.show($0) }
        madeNoteSender = s
        return s
    }
    /// After a page is turned by hand the pages stop following the voice for a while, so the
    /// reader can look back without being pulled along.
    @ObservationIgnored var followFrom = Date.distantPast
    /// True after the reader manually turned or scrolled away while paused, so the capsule and
    /// sentence stepping follow what is now on screen rather than the old paused `player.spot`.
    @ObservationIgnored private var pausedOffSpot = false
    /// The last sentence reported by `player`, so pause/rate updates don't re-scroll in scrolled mode.
    @ObservationIgnored private var lastSpokenSpot: Player.Spot?
    @ObservationIgnored private var saved: Position?
    /// Opening a book only shows where it was; the position is written once the reader moves,
    /// so a glance on one device doesn't bury further reading on another.
    @ObservationIgnored private var opened = false
    @ObservationIgnored nonisolated(unsafe) private var saving: Task<Void, Never>?
    @ObservationIgnored var clock = TimeClock()
    @ObservationIgnored nonisolated(unsafe) var searching: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var watching: [Task<Void, Never>] = []
    /// The book is being built again; this model is about to be replaced and writes nothing more.
    @ObservationIgnored var retired = false
    /// Heard at once, not later on a task: the core builds the book right after it's posted.
    @ObservationIgnored nonisolated(unsafe) private var rebuildObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var terminationObserver: NSObjectProtocol?

    init(library: Library, bookID: String, parentPdfID: String? = nil, initialPosition: Position? = nil) {
        let core = library.core
        self.core = core
        self.library = library
        self.bookID = bookID
        self.parentPdfID = parentPdfID
        var detail: BookDetail?
        var failure: String?
        var openBlocked: BlockedBook?
        if let primed = library.takePrimedDetail(bookID) {
            detail = primed
        } else {
            do {
                detail = try core.book(id: bookID)
            } catch {
                failure = Library.message(for: error)
                openBlocked = BlockedBook(bookID: bookID, error: error)
            }
        }
        self.detail = detail
        self.openBlocked = openBlocked
        scriptValue = (try? core.bookScript(bookId: bookID)) ?? nil
        let own = (try? core.bookReaderSettings(bookId: bookID)) ?? nil
        let settings = own ?? (try? core.readerSettings()) ?? .standard
        self.settings = settings
        self.ownSettings = own != nil
        let resolved = PaperAppearance.shared.resolve(settings)
        self.appliedPaper = resolved
        let initialPaper = EInk.on ? EInk.paper : resolved.tokens
        let initialVertical = Self.resolvesVertical(writing: settings.writing, detail: detail)
        let initialMode: LayoutMode = initialVertical ? .paginated : settings.mode
        pager = ReaderPager(core: core, bookID: bookID, mode: initialMode, background: initialPaper.platformBackground)
        pager.isVertical = initialVertical
        pager.prefersTwoColumns = UserDefaults.standard.object(forKey: "reader.twoColumns") as? Bool ?? true
        pager.chat = detail?.summary.format == .podcast
        pager.ink = initialPaper.platformInk
        pager.accent = initialPaper.platformAccent
        player = detail.map { Player(core: core, detail: $0) }
        self.failure = failure
        companion.model = self
        companion.loadBookState()
        chapterSummaries.model = self
        pager.chapterSummaryState = { [weak self] section in
            self?.chapterSummaries.state(for: section)
                ?? ChapterSummaryHeadnoteState(enabled: false, text: nil, loading: false, collapsed: false, error: nil)
        }
        chapterSummaries.load()
        pager.fontSize = settings.fontSize
        pager.readerInsets = settings.insets
        pager.bodyWidth = settings.bodyWidth
        pager.pageTurn = PageTurnPrefs.current
        pager.chapterTitle = { [weak self] section in self?.detail?.chapterTitle(for: section) }
        pager.onGeometryChanged = { [weak self] columns, margin in
            self?.activeColumns = columns
            self?.activeSideMargin = CGFloat(margin)
        }
        pager.delegate = self
        autoPage.onModeChange = { [weak pager] in pager?.syncAutoPageMode() }
        autoPage.onStop = { [weak self] in self?.restoreManualLayout() }
        if let player {
            player.recording = Audiobooks.shared?.recording(for: bookID)
            #if os(iOS)
            player.onStartPlayback = { [weak library] in library?.stopOtherShelfPlayback(bookID: bookID) }
            #endif
            loadFlags()
            let rate = UserDefaults.standard.float(forKey: Self.rateKey)
            if rate > 0 { player.rate = rate }
            pager.stepMode = player.stepMode
            player.onStepModeChanged = { [weak self] on in
                self?.pager.stepMode = on
            }
            player.onSentence = { [weak self] spot, duration, elapsed, playing in
                self?.pager.isReadingAloud = playing
                self?.reading(spot, durationMs: duration, elapsedMs: elapsed, playing: playing)
                self?.setListening(playing)
            }
            player.onSentenceCompleted = { [weak self] spot in
                self?.recordHeardSentence(spot)
            }
            player.onStop = { [weak self] in
                self?.pager.isReadingAloud = false
                self?.lastSpokenSpot = nil
                self?.pausedOffSpot = false
                self?.flush()
                self?.pager.clearInk()
                self?.pager.clearFlag()
                self?.setListening(false)
                CaptionEngine.shared.endPlayback(source: .book, bookID: self?.bookID)
            }
            player.onSleep = { [weak self] spot in self?.fellAsleep(at: spot) }
            player.onMarkHeard = { [weak self] spot in self?.markHeard(spot) }
            player.onSmartRewind = { [weak self] in
                guard let self else { return }
                let num = max(1, (self.player?.spot?.sentence ?? self.sentence) + 1)
                self.setCapsuleMode(.rewound(sentenceNumber: num), autoDismissAfter: 2.4)
            }
            player.onSkip = { [weak self] in
                self?.followFrom = .distantPast
                self?.pausedOffSpot = false
                self?.lastSpokenSpot = nil
            }
        }
        // 我的 › 沉浸阅读 on: every book opens with only its words.
        immersive = ImmersivePrefs.always
        applyImmersive()
        loadNotes()
        setUpForeign()
        bubbles = (try? core.bookBubbles(bookId: bookID)) ?? false
        pager.bubbles = bubbles
        // Any 1-Pass chunk update, manual line fix, or cast edit refreshes bubbles & playback live.
        castObserver = NotificationCenter.default.addObserver(forName: CastScriptWorker.updated, object: nil, queue: .main) { [weak self] n in
            let book = n.object as? String
            MainActor.assumeIsolated {
                guard let self, book == nil || book == self.bookID else { return }
                self.pager.bubblesChanged()
                self.player?.speakersChanged()
            }
        }
        Task { [core, bookID, weak self] in
            // Whether the book has enough dialogue to offer bubbles / cast / audio drama.
            let has = await Self.loadHasDialogue(core, bookID: bookID)
            self?.hasDialogue = has
            if !has, self?.bubbles == true {
                self?.bubbles = false
            }
        }
        rebuildObserver = NotificationCenter.default.addObserver(forName: .bookWillRebuild, object: nil, queue: nil) { [weak self] n in
            let id = n.object as? String
            MainActor.assumeIsolated {
                guard let self, id == self.bookID else { return }
                self.retire()
            }
        }
        #if os(macOS)
        let willTerminate = NSApplication.willTerminateNotification
        #else
        let willTerminate = UIApplication.willTerminateNotification
        #endif
        terminationObserver = NotificationCenter.default.addObserver(forName: willTerminate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick(closing: true)
                self?.flush()
            }
        }
        watching = [
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .readerSettingsChanged) {
                    self?.sharedSettingsChanged()
                }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .readHighlightChanged) {
                    guard let self, let global = try? self.core.readerSettings() else { continue }
                    if self.settings.readHighlight != global.readHighlight || self.settings.readHighlightColor != global.readHighlightColor {
                        self.settings.readHighlight = global.readHighlight
                        self.settings.readHighlightColor = global.readHighlightColor
                        if self.ownSettings {
                            try? self.core.setBookReaderSettings(bookId: self.bookID, settings: self.settings)
                        }
                        self.applyToPager(self.settings)
                    }
                }
            },
            Task { [weak self] in
                // 我的纸 changed: the page on one takes its new colours.
                for await _ in NotificationCenter.default.notifications(named: Papers.changed) {
                    guard let self, self.previewing == nil else { continue }
                    self.applyToPager(self.settings)
                }
            },
            Task { [weak self] in
                for await n in NotificationCenter.default.notifications(named: .replaceRulesChanged) {
                    guard let self, n.object == nil || n.object as? String == self.bookID else { continue }
                    self.scriptValue = (try? self.core.bookScript(bookId: self.bookID)) ?? nil
                    self.detail = (try? self.core.book(id: self.bookID)) ?? self.detail
                    self.reloadBookText()
                    if !self.query.isEmpty { self.search() }
                }
            },
            Task { [weak self] in
                for await n in NotificationCenter.default.notifications(named: .colorRulesChanged) {
                    guard let self, n.object == nil || n.object as? String == self.bookID else { continue }
                    self.pager.refreshColorLayers()
                }
            },
            Task { [weak self] in
                // 整理错字 done: the 文字版's words changed.
                for await n in NotificationCenter.default.notifications(named: TextPolish.Run.finished) {
                    guard let self, n.object as? String == self.bookID else { continue }
                    self.reloadBookText()
                }
            },
            Task { [weak self] in
                // 霞鹜文楷 arrived: the open sections load again, now with its @font-face.
                for await _ in NotificationCenter.default.notifications(named: .fontsChanged) {
                    self?.pager.reload()
                }
            },
            Task { [weak self] in
                for await n in NotificationCenter.default.notifications(named: .readerJump) {
                    guard let self, let target = n.object as? String, target == self.bookID || target == self.parentPdfID else { continue }
                    self.consumeIntent()
                }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .vocabChanged) { self?.loadVocab() }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: ChapterSummaryPrefs.showAtTopChanged) {
                    self?.chapterSummaries.syncPager()
                }
            },
            Task { [weak self] in
                for await n in NotificationCenter.default.notifications(named: .notesChanged) {
                    guard n.object == nil else { continue }
                    self?.chapterSummaries.load()
                }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .syncProgressChanged) {
                    self?.refreshElsewhere()
                }
            },
        ]
        if let detail {
            // Pick up where this book was left, on whichever device that was; or from the
            // top when the shelf said 从头听.
            let intent = library.takeIntent(for: bookID) ?? parentPdfID.flatMap { library.takeIntent(for: $0) }
            let start = Position(section: detail.start, sentence: 0)
            let mine = try? core.progress(bookId: bookID)
            let latest = try? core.latestProgress(bookId: bookID)
            var position = intent == .listenFromStart ? start : mine?.position ?? latest?.position ?? start
            if let initialPosition {
                position = initialPosition
            } else if intent == nil, let parentPdfID,
                      let parentLatest = try? core.latestProgress(bookId: parentPdfID),
                      parentLatest.at > (latest?.at ?? mine?.at ?? 0),
                      let mapped = try? core.pdfReflowPositionForPage(pdfBookId: parentPdfID, page: parentLatest.position.sentence) {
                position = mapped
            }
            furthestSection = max((try? core.furthestSection(bookId: bookID)) ?? 0, position.section)
            if case .at(let there, let query, let hit) = intent {
                position = there
                if let query, !query.isEmpty {
                    pager.setHits(query: query, current: hit)
                    jumpHits = true
                    jumpHitTurns = 0
                }
            }
            if case .ask(let q) = intent { ask(q) }
            // 进度冲突: this device has its own place, but another read on later, elsewhere.
            if intent == nil, initialPosition == nil, let mine, let latest, !latest.thisDevice, latest.at > mine.at, latest.position != mine.position {
                let sentences = (try? core.sentences(bookId: bookID, section: latest.position.section)) ?? []
                let i = Int(latest.position.sentence)
                elsewhere = Elsewhere(progress: latest, here: mine.fraction,
                                      text: sentences.indices.contains(i) ? sentences[i] : nil,
                                      chapter: detail.chapterTitle(for: latest.position.section))
            }
            if intent == nil, elsewhere == nil, let last = latest ?? mine {
                startRecap(lastRead: last.at, here: position)
            }
            if intent == nil, elsewhere == nil { offerSleepReturn() }
            #if os(iOS)
            Task { await lookForRecording() }
            #endif
            pager.open(section: position.section, target: position.sentence == 0 ? .start : .sentence(Int(position.sentence)))
            if intent == .listen || intent == .listenFromStart, let player {
                player.play(from: position)
            }
            library.kosync.pullBook(bookID)
        }
    }

    func refreshElsewhere() {
        guard let detail else { return }
        let latest = try? core.latestProgress(bookId: bookID)
        let currentPos = pager.position ?? (try? core.progress(bookId: bookID))?.position
        guard let latest, !latest.thisDevice else {
            elsewhere = nil
            return
        }
        if let currentPos, latest.position == currentPos {
            elsewhere = nil
            return
        }
        let mine = try? core.progress(bookId: bookID)
        if let mine, latest.at <= mine.at {
            return
        }
        let sentences = (try? core.sentences(bookId: bookID, section: latest.position.section)) ?? []
        let i = Int(latest.position.sentence)
        elsewhere = Elsewhere(
            progress: latest,
            here: mine?.fraction ?? 0,
            text: sentences.indices.contains(i) ? sentences[i] : nil,
            chapter: detail.chapterTitle(for: latest.position.section)
        )
    }

    /// Consumes a pending intent when reusing an already-open reader model.
    func consumeIntent() {
        guard let intent = library?.takeIntent(for: bookID) ?? parentPdfID.flatMap({ library?.takeIntent(for: $0) }) else { return }
        switch intent {
        case .at(let p, let query, let hit):
            jump(section: p.section, sentence: Int(p.sentence))
            if let query, !query.isEmpty {
                pager.setHits(query: query, current: hit)
                jumpHits = true
                jumpHitTurns = 0
            } else {
                jumpHits = false
                pager.setHits(query: nil, current: nil)
            }
        case .ask(let q):
            ask(q)
        case .listen:
            if let position = pager.position { player?.play(from: position) }
        case .listenFromStart:
            if let start = detail?.start { player?.play(from: Position(section: start, sentence: 0)) }
        }
    }

    /// Captures the active selection or open highlight so 书伴 can save an answer back as its thought.
    func captureCompanionAnchor() {
        if let open = openMark {
            companionAnchor = CompanionAnchor(markID: open.mark.id, section: open.mark.section, start: open.mark.start, end: open.mark.end, text: open.mark.text)
        } else if let sel = selection {
            let trimmed = sel.text.trimmingCharacters(in: .whitespacesAndNewlines)
            companionAnchor = CompanionAnchor(
                markID: nil,
                section: sel.section,
                start: TextPoint(sentence: UInt32(max(0, sel.start.s)), offset: UInt32(max(0, sel.start.o))),
                end: TextPoint(sentence: UInt32(max(0, sel.end.s)), offset: UInt32(max(0, sel.end.o))),
                text: trimmed
            )
        } else {
            companionAnchor = nil
        }
    }

    func clearCompanionQuote() {
        companionQuote = nil
        companionAnchor = nil
    }

    /// Opens 书伴 with a question.
    func ask(_ question: String) {
        panel = .companion
        if !question.isEmpty {
            companion.ask(question, quote: companionQuote, anchor: companionAnchor)
            clearCompanionQuote()
        }
    }

    /// Flushes buffered visual read spans into core's conservative read-coverage store off the main actor.
    func flushReadCoverage() {
        guard !retired else { return }
        if !pendingReadSpans.isEmpty, let generation = pendingReadGeneration, let rev = textRevisionDigest {
            let batch = pendingReadSpans
            pendingReadSpans.removeAll(keepingCapacity: true)
            enqueueFlush(revision: rev, generation: generation, spans: batch)
            return
        }
        if !deferredReadSpans.isEmpty {
            let deferred = deferredReadSpans
            deferredReadSpans.removeAll(keepingCapacity: true)
            let prev = pendingFlushTask
            let core = core, bookID = bookID
            let epochLock = textRevisionEpoch
            let expectedEpoch = epochLock.withLock { $0 }
            pendingFlushTask = Task {
                await prev?.value
                await Self.writeDeferredReadSpans(
                    core, bookID: bookID, spans: deferred, epochLock: epochLock, expectedEpoch: expectedEpoch
                )
            }
        }
    }

    /// Discards unpersisted visual read spans buffered before a manual coverage calibration/clear.
    func discardPendingReadSpans() {
        _ = textRevisionEpoch.withLock { $0 &+= 1 }
        revisionWarmTask?.cancel()
        revisionWarmTask = nil
        deferredReadSpans.removeAll()
        pendingReadSpans.removeAll()
        pendingReadGeneration = nil
    }

    /// Awaits any in-flight text revision warmup and coverage writes so a companion turn freezes the latest reads.
    func flushReadCoverageAsync() async {
        guard !retired else { return }
        let epoch = textRevisionEpoch.withLock { $0 }
        if textRevisionDigest == nil, !deferredReadSpans.isEmpty {
            warmTextRevisionIfNeeded()
            if let task = revisionWarmTask {
                await task.value
            }
            guard !retired, textRevisionEpoch.withLock({ $0 }) == epoch else { return }
        }
        if !pendingReadSpans.isEmpty, let generation = pendingReadGeneration, let rev = textRevisionDigest {
            let batch = pendingReadSpans
            pendingReadSpans.removeAll(keepingCapacity: true)
            enqueueFlush(revision: rev, generation: generation, spans: batch)
        }
        if let flushTask = pendingFlushTask {
            await flushTask.value
        }
    }

    private func enqueueFlush(revision: String, generation: String, spans: [TextSpan]) {
        let prev = pendingFlushTask
        let core = core, bookID = bookID
        pendingFlushTask = Task {
            await prev?.value
            await Self.writeBufferedReadSpans(core, bookID: bookID, revision: revision, generation: generation, spans: spans)
        }
    }

    private func enqueueReadSpans(_ spans: [TextSpan], revision: String, generation: String) {
        if pendingReadGeneration != generation {
            flushReadCoverage()
            pendingReadGeneration = generation
        }
        pendingReadSpans.append(contentsOf: spans)
        if pendingReadSpans.count >= 24 {
            flushReadCoverage()
        }
    }

    private func warmTextRevisionIfNeeded() {
        guard !retired, textRevisionDigest == nil, revisionWarmTask == nil else { return }
        let core = core, bookID = bookID
        let epoch = textRevisionEpoch.withLock { $0 }
        revisionWarmTask = Task { [weak self] in
            let loaded = await Self.loadRevisionAndGeneration(core, bookID: bookID)
            guard let self else { return }
            if self.textRevisionEpoch.withLock({ $0 }) == epoch {
                self.revisionWarmTask = nil
            }
            guard !self.retired, !Task.isCancelled, self.textRevisionEpoch.withLock({ $0 }) == epoch, let loaded else { return }
            self.textRevisionDigest = loaded.revision
            if !self.deferredReadSpans.isEmpty {
                let queued = self.deferredReadSpans
                self.deferredReadSpans.removeAll(keepingCapacity: true)
                self.enqueueReadSpans(queued, revision: loaded.revision, generation: loaded.generation)
            }
        }
    }

    @concurrent nonisolated private static func loadRevisionAndGeneration(
        _ core: YuyueCore,
        bookID: String
    ) async -> (revision: String, generation: String)? {
        guard let rev = try? core.bookTextRevision(bookId: bookID).digest,
              let gen = try? core.readCoverageGeneration(bookId: bookID, revision: rev)
        else { return nil }
        return (rev, gen)
    }

    @concurrent nonisolated private static func writeDeferredReadSpans(
        _ core: YuyueCore,
        bookID: String,
        spans: [TextSpan],
        epochLock: OSAllocatedUnfairLock<Int>,
        expectedEpoch: Int
    ) async {
        guard epochLock.withLock({ $0 }) == expectedEpoch,
              let rev = try? core.bookTextRevision(bookId: bookID).digest,
              let gen = try? core.readCoverageGeneration(bookId: bookID, revision: rev),
              epochLock.withLock({ $0 }) == expectedEpoch
        else { return }
        _ = try? core.recordBufferedReadSpans(bookId: bookID, revision: rev, generation: gen, spans: spans)
    }

    @concurrent nonisolated private static func writeBufferedReadSpans(
        _ core: YuyueCore,
        bookID: String,
        revision: String,
        generation: String,
        spans: [TextSpan]
    ) async {
        _ = try? core.recordBufferedReadSpans(bookId: bookID, revision: revision, generation: generation, spans: spans)
    }

    @concurrent nonisolated private static func writeHeardSentence(
        _ core: YuyueCore,
        bookID: String,
        section: UInt32,
        sentence: Int,
        epochLock: OSAllocatedUnfairLock<Int>,
        expectedEpoch: Int
    ) async -> String? {
        guard epochLock.withLock({ $0 }) == expectedEpoch,
              let rev = try? core.bookTextRevision(bookId: bookID).digest,
              let sents = try? core.sentences(bookId: bookID, section: section),
              sentence >= 0, sentence < sents.count,
              epochLock.withLock({ $0 }) == expectedEpoch
        else { return nil }
        let u16Len = UInt32(sents[sentence].utf16.count)
        guard u16Len > 0 else { return rev }
        let span = TextSpan(
            section: section,
            start: TextPoint(sentence: UInt32(sentence), offset: 0),
            end: TextPoint(sentence: UInt32(sentence), offset: u16Len)
        )
        _ = try? core.recordHeardSpans(bookId: bookID, revision: rev, spans: [span])
        return rev
    }

    private func invalidateTextRevision() {
        _ = textRevisionEpoch.withLock { $0 &+= 1 }
        revisionWarmTask?.cancel()
        revisionWarmTask = nil
        deferredReadSpans.removeAll()
        pendingReadSpans.removeAll()
        pendingReadGeneration = nil
        textRevisionDigest = nil
        lastHeardSpot = nil
    }

    private func reloadBookText() {
        invalidateTextRevision()
        chapterSummaries.cancelAll()
        player?.textsChanged()
        pager.reload()
        chapterSummaries.load()
    }

    /// Records a sentence that actually finished playing aloud via TTS or paired audiobook.
    private func recordHeardSentence(_ spot: Player.Spot) {
        guard !retired, companionReturnSpot == nil, spot.sentence >= 0 else { return }
        let pos = Position(section: spot.section, sentence: UInt32(spot.sentence))
        lastHeardSpot = pos
        let core = core, bookID = bookID
        let epochLock = textRevisionEpoch
        let expectedEpoch = epochLock.withLock { $0 }
        let prev = pendingFlushTask
        pendingFlushTask = Task { [weak self] in
            await prev?.value
            guard let rev = await Self.writeHeardSentence(
                core, bookID: bookID, section: spot.section, sentence: spot.sentence,
                epochLock: epochLock, expectedEpoch: expectedEpoch
            ) else { return }
            guard let self, !self.retired, self.textRevisionEpoch.withLock({ $0 }) == expectedEpoch else { return }
            if self.textRevisionDigest == nil {
                self.textRevisionDigest = rev
            }
        }
    }

    /// Jumps to a verified companion evidence span without advancing read coverage, saving a return spot.
    func jumpToCompanionSource(_ position: Position, span: TextSpan?) {
        if onJumpToCompanionSource?(position) == true { return }
        if companionReturnSpot == nil {
            guard let origin = pager.position ?? section.map({ Position(section: $0, sentence: UInt32(max(0, sentence))) }) else { return }
            companionReturnSpot = origin
        }
        jump(section: position.section, sentence: Int(position.sentence))
        if let span { pager.setSourceSpan(span) } else { pager.setSource(position) }
    }

    func playFromCompanionSource(_ spot: Position) {
        if onPlayFromCompanionSource?(spot) == true { return }
        player?.play(from: spot)
    }

    func returnFromCompanionSource() {
        guard let spot = companionReturnSpot else { return }
        pager.setSource(nil)
        companion.shown = nil
        jump(section: spot.section, sentence: Int(spot.sentence))
        pendingCoverageReturn = spot
        companionReturnSpot = nil
    }

    /// Writes the position, stops reading aloud. The window is going away.
    func close() {
        autoPage.stop()
        flushReadCoverage()
        revisionWarmTask?.cancel()
        revisionWarmTask = nil
        tick(closing: true)
        flush()
        chapterSummaries.close()
        player?.close()
        setListening(false)
        searching?.cancel()
        searching = nil
        watching.forEach { $0.cancel() }
        watching.removeAll()
        rebuildObserver.map(NotificationCenter.default.removeObserver)
        castObserver.map(NotificationCenter.default.removeObserver)
        terminationObserver.map(NotificationCenter.default.removeObserver)
        rebuildObserver = nil
        castObserver = nil
        terminationObserver = nil
    }

    /// Stops everything without writing progress back (the book was deleted or stripped to record-only).
    func abandon() {
        guard !retired else { return }
        retired = true
        _ = textRevisionEpoch.withLock { $0 &+= 1 }
        revisionWarmTask?.cancel()
        revisionWarmTask = nil
        pendingFlushTask?.cancel()
        pendingFlushTask = nil
        deferredReadSpans.removeAll()
        pendingReadSpans.removeAll()
        saving?.cancel()
        saving = nil
        saved = nil
        searching?.cancel()
        searching = nil
        chapterSummaries.close()
        player?.close()
        setListening(false)
        watching.forEach { $0.cancel() }
        watching.removeAll()
        rebuildObserver.map(NotificationCenter.default.removeObserver)
        castObserver.map(NotificationCenter.default.removeObserver)
        terminationObserver.map(NotificationCenter.default.removeObserver)
        rebuildObserver = nil
        castObserver = nil
        terminationObserver = nil
    }

    deinit {
        saving?.cancel()
        searching?.cancel()
        watching.forEach { $0.cancel() }
        rebuildObserver.map(NotificationCenter.default.removeObserver)
        castObserver.map(NotificationCenter.default.removeObserver)
        terminationObserver.map(NotificationCenter.default.removeObserver)
    }

    /// Before the book is built again (编码和目录): where the reader is gets written in the old
    /// chapters, so the core can carry it over, and nothing is written after that.
    func retire() {
        guard !retired else { return }
        close()
        retired = true
    }

    // MARK: Moving around

    func turn(forward: Bool) {
        turnedByHand()
        pager.turn(forward: forward)
    }

    func go(to item: TocItem) {
        leaving()
        turnedByHand()
        #if os(iOS)
        if chromeShown { chromeShown = false }
        #endif
        if let matched = tocChapters.first(where: {
            $0.item.section == item.section && $0.item.anchor == item.anchor && $0.item.sentence == item.sentence && $0.title == item.title
        }) {
            pinnedTocChapterID = matched.id
            pendingPinnedTocID = matched.id
            pinnedTocOrigin = nil
        }
        pager.show(section: item.section, target: item.anchor.map { .anchor($0) } ?? .start, animated: false)
    }

    func goToChapter(forward: Bool) {
        guard let section else { return }
        let next: UInt32?
        if forward {
            next = try? core.nextSection(bookId: bookID, section: section, speech: false)
        } else {
            next = try? core.previousSection(bookId: bookID, section: section, speech: false)
        }
        guard let next else { return }
        turnedByHand()
        pager.show(section: next, target: .start, animated: false)
    }

    /// 跳过去: to where the other device stopped; the voice goes along.
    func jumpElsewhere() {
        guard let e = elsewhere else { return }
        elsewhere = nil
        turnedByHand()
        opened = true
        let p = e.progress.position
        pager.show(section: p.section, target: .sentence(Int(p.sentence), align: .third), animated: false)
        if isPlaying { player?.play(from: p) }
    }

    /// About to jump: the place to come back to, unless one is kept already.
    func leaving() {
        turnsSinceJump = 0
        guard returnTo == nil, opened, let here = pager.position else { return }
        returnTo = (here, bookPage)
    }

    /// Opens the 3-row progress jump card (optionally focused directly in numeric edit mode).
    func openProgressJump(editing: Bool = false) {
        if searchShown { endSearch() }
        progressJumpEditing = editing
        progressJumpShown = true
    }

    /// Seeks cleanly to a 0–1 whole-book fraction, recording `returnTo` before leaving.
    func seek(toFraction rawFraction: Double) {
        guard let detail else { return }
        let spans = detail.sections.enumerated().map { i, s in
            ReaderProgressNav.SectionSpan(
                index: UInt32(i),
                units: s.units,
                sentences: s.sentences,
                isCounted: s.linear && s.kind == .text
            )
        }
        guard let target = ReaderProgressNav.resolvePosition(fraction: rawFraction, sections: spans) else { return }
        leaving()
        turnedByHand()
        turnsSinceJump = 0
        pinnedTocChapterID = nil
        pendingPinnedTocID = nil
        pinnedTocOrigin = nil
        #if os(iOS)
        if chromeShown { chromeShown = false }
        #endif
        pager.show(section: target.section, target: .sentence(target.sentence, align: .third), animated: false)
    }

    /// Dismisses the saved return anchor without jumping back.
    func dismissReturn() {
        returnTo = nil
    }

    /// 回到第 N 页.
    func goBack() {
        guard let back = returnTo?.position else { return }
        returnTo = nil
        turnedByHand()
        pager.show(section: back.section, target: .sentence(Int(back.sentence), align: .third), animated: false)
    }

    var chapterTitle: String? {
        if detail?.summary.format == .markdown,
           let id = currentChapter(in: tocChapters),
           let chapter = tocChapters.first(where: { $0.id == id }) {
            return chapter.title
        }
        return section.flatMap { detail?.chapterTitle(for: $0) }
    }

    /// Whether the given writing direction + book detail resolves to vertical-rl layout.
    nonisolated static func resolvesVertical(writing: WritingDirection?, detail: BookDetail?) -> Bool {
        guard let format = detail?.summary.format, format != .pdf, format != .audio, format != .podcast else {
            return false
        }
        switch writing ?? .auto {
        case .auto: return detail?.vertical ?? false
        case .horizontal: return false
        case .vertical: return true
        }
    }

    /// Whether the current book is rendered in vertical-rl writing mode.
    var isVertical: Bool {
        Self.resolvesVertical(writing: settings.writing, detail: detail)
    }

    /// Effective layout mode: vertical writing always paginates in a single column while preserving
    /// the user's saved horizontal `settings.mode`.
    var effectiveMode: LayoutMode {
        isVertical ? .paginated : autoLayout ?? settings.mode
    }

    /// Whether this book can be turned automatically (reflowable text only).
    var supportsAutoPage: Bool {
        switch detail?.summary.format {
        case .epub, .txt, .markdown, .mobi: true
        default: false
        }
    }

    /// Something else owns the screen: a card, a sheet, a selection, a lookup.
    var autoPageBusy: Bool {
        chromeShown || selection != nil || lookup != nil || openNote != nil || openMark != nil ||
            failure != nil || openImage != nil || searchShown || tocShown || rulesShown
    }

    /// Last spine section of the chapter being read. A chapter may span several sections, so
    /// 本章结束 must not stop at the end of the first one.
    var chapterEndSection: UInt32 {
        guard let detail, let section else { return section ?? 0 }
        return detail.chapterEndSection(of: section)
    }

    /// The last page of the last section of the current chapter is on screen.
    var atChapterEnd: Bool {
        guard let section else { return false }
        return section >= chapterEndSection && page + 1 >= pageCount
    }

    /// Starts 自动翻页 with the layout it asks for; the reader's own 左右/上下 is restored after.
    func beginAutoReading(_ options: AutoPageOptions) {
        guard !isPlaying, !isVertical, supportsAutoPage else { return }
        if player?.state == .paused { player?.stop() }
        autoPage.reset()
        autoLayout = options.scroll ? .scrolled : .paginated
        autoPage.begin(options)
        if pager.mode != effectiveMode { applyToPager(settings) }
    }

    private func restoreManualLayout() {
        guard autoLayout != nil else { return }
        autoLayout = nil
        if pager.mode != effectiveMode { applyToPager(settings) }
    }

    /// "3 / 12" in paginated mode.
    var pageLabel: String? {
        effectiveMode == .paginated && section != nil ? "\(page + 1) / \(pageCount)" : nil
    }

    private func turnedByHand() {
        autoPage.reset()
        pendingCoverageReturn = nil
        followFrom = Date().addingTimeInterval(8)
        if player?.state == .paused { pausedOffSpot = true }
        clock.lastTurn = Date()
    }

    private var following: Bool { Date() >= followFrom }

    /// Opens a note in place; false when there's nothing there to show, and the link is followed.
    private func showNote(target: String, marker: ReaderMessage.Note) -> Bool {
        guard let section = pager.current?.section,
              let note = (try? core.footnote(bookId: bookID, fromSection: section, target: target)) ?? nil
        else { return false }
        selection = nil
        openNote = OpenNote(note: note, label: marker.label, before: marker.before, target: target)
        return true
    }

    /// 到注释页, with 回到原处 left behind.
    func goToNotes() {
        guard let open = openNote else { return }
        openNote = nil
        follow(link: open.target)
    }

    private func follow(link target: String) {
        let parts = target.split(separator: "#", maxSplits: 1)
        guard let first = parts.first, let section = UInt32(first) else { return }
        leaving()
        turnedByHand()
        pager.show(section: section, target: parts.count > 1 ? .anchor(String(parts[1]), align: .third) : .start, animated: false)
    }

    private func openExternal(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #else
        NSWorkspace.shared.open(url)
        #endif
    }

    // MARK: Reading aloud

    var isPlaying: Bool {
        player?.state == .playing || player?.state == .loading
    }

    /// 逐句朗读模式：每句读完自动停在原句。
    var stepMode: Bool {
        get { player?.stepMode ?? UserDefaults.standard.bool(forKey: Player.stepModeKey) }
        set {
            if let player {
                player.stepMode = newValue
            } else {
                UserDefaults.standard.set(newValue, forKey: Player.stepModeKey)
            }
            syncBottomClearance()
        }
    }

    /// Starts playback from the active spot, pager position, or saved reading progress — works even
    /// when this model is running headlessly in the background without an attached reader window.
    func playFromSavedOrCurrent() {
        guard let player else { return }
        if player.state == .playing || player.state == .loading { return }
        if player.state == .paused, !pausedOffSpot, player.spot != nil, pager.current == nil {
            followFrom = .distantPast
            pausedOffSpot = false
            player.resume()
            return
        }
        guard let position = resolvedPlayStartPosition() else { return }
        followFrom = .distantPast
        pausedOffSpot = false
        player.play(from: narratedStart(position))
    }

    /// Ensures a headless model adopted by a freshly opened reader window opens directly on the
    /// active spoken sentence instead of the stale initial position.
    func syncPagerToActivePlaybackIfNeeded() {
        guard let spot = player?.spot ?? lastSpokenSpot else { return }
        if pager.current == nil || pager.current?.section != spot.section {
            pager.open(section: spot.section, target: .sentence(spot.sentence, align: .third))
        }
    }

    private func resolvedPlayStartPosition() -> Position? {
        if let spot = player?.spot { return spot.position }
        if let pos = pager.position { return pos }
        if let section { return Position(section: section, sentence: UInt32(max(0, sentence))) }
        if let saved { return saved }
        if let mine = try? core.progress(bookId: bookID) { return mine.position }
        if let latest = try? core.latestProgress(bookId: bookID) { return latest.position }
        return detail.map { Position(section: $0.start, sentence: 0) }
    }

    /// Pauses; or reads on from what's on screen. Paused on a sentence that is still on the
    /// page, it carries on from there (or replays from start when paused at sentence end).
    func togglePlay() {
        guard let player else { return }
        switch player.state {
        case .playing, .loading:
            player.pause()
        case .paused where !pausedOffSpot && (player.spot.map(isOnScreen) == true || (pager.current == nil && player.spot != nil)):
            followFrom = .distantPast
            pausedOffSpot = false
            player.resume()
        case .paused, .stopped:
            guard let position = resolvedPlayStartPosition() else { return }
            followFrom = .distantPast
            pausedOffSpot = false
            player.play(from: narratedStart(position))
        }
    }

    /// Stops the active read-aloud session, clearing sentence highlight and exiting listen-only mode.
    func stopListening() {
        player?.stop()
        listenOnly = false
        playerTucked = false
    }

    /// Steps one sentence forward or backward; when paused after manually moving to another
    /// page or scroll position, steps from what is currently on screen.
    func stepSentence(forward: Bool) {
        guard let player else { return }
        guard let spot = player.spot else {
            if player.stepMode, let position = resolvedPlayStartPosition() {
                followFrom = .distantPast
                pausedOffSpot = false
                lastSpokenSpot = nil
                player.play(from: narratedStart(position))
            }
            return
        }
        let useScreen = pager.current != nil && player.state == .paused && !player.pausedAtSentenceEnd && (pausedOffSpot || !isOnScreen(spot))
        followFrom = .distantPast
        pausedOffSpot = false
        lastSpokenSpot = nil
        if useScreen, let position = pager.position {
            player.skip(forward: forward, from: position)
        } else {
            player.skip(forward: forward)
        }
    }

    /// Replays the current sentence from its beginning immediately (← shortcut in step mode).
    func replayCurrentSentence() {
        guard let player else { return }
        followFrom = .distantPast
        pausedOffSpot = false
        if player.spot != nil {
            player.replayCurrentFromStart()
        } else if let position = pager.position {
            player.play(from: narratedStart(position))
        }
    }

    /// Finishes the current sentence immediately and rests at its end (→ shortcut in step mode).
    func finishCurrentSentence() {
        player?.finishCurrentSentence()
    }

    var rate: Float {
        get { player?.rate ?? 1 }
        set {
            player?.rate = newValue
            UserDefaults.standard.set(newValue, forKey: Self.rateKey)
        }
    }

    private static let rateKey = "player.rate"

    private func isOnScreen(_ spot: Player.Spot) -> Bool {
        guard let current = pager.current, current.section == spot.section, let layout = current.layout else { return false }
        return effectiveMode == .scrolled || layout.page(of: spot.sentence) == current.page
    }

    /// Lets the shelf show 听中 on this book.
    private func setListening(_ playing: Bool) {
        syncBottomClearance()
        guard let library else { return }
        if playing {
            if library.listening != bookID { library.listening = bookID }
        } else if library.listening == bookID {
            library.listening = nil
        }
    }

    /// 逐词跟读: when each word of the sentence is said, from its start, as [character, ms] pairs —
    /// in the narrator's voice, with the setting on, where the recording's lay-out knows.
    private func wordTimes(_ spot: Player.Spot) -> [Double]? {
        guard let player, player.narrated, player.guide?.settings.wordFollow == true,
              let a = Audiobooks.shared?.audiobook(for: bookID),
              let start = player.recording?.start(section: spot.section, sentence: spot.sentence) else { return nil }
        let key = "\(spot.section).\(spot.sentence)"
        if let cached = wordCache[key] { return cached }
        let units = (try? core.audiobookUnits(bookId: a.id, section: spot.section, sentence: UInt32(spot.sentence))) ?? []
        let list = units.isEmpty ? nil : units.flatMap { [Double($0.at), max(0, ($0.seconds - start) * 1000)] }
        wordCache[key] = list
        return list
    }

    private func reading(_ spot: Player.Spot, durationMs: Double, elapsedMs: Double, playing: Bool) {
        let spotChanged = spot != lastSpokenSpot
        lastSpokenSpot = spot
        if spotChanged || playing { pausedOffSpot = false }
        if playing { sleepHeard() }
        if pager.current == nil {
            if section != spot.section { section = spot.section }
            if sentence != spot.sentence { sentence = spot.sentence }
        } else if spot.section == section, sentence != spot.sentence {
            sentence = spot.sentence
        }
        let spoken = Position(section: spot.section, sentence: UInt32(max(0, spot.sentence)))
        if spot.section == pager.current?.section { pager.setSpokenPosition(spoken) }
        if playing || opened {
            opened = true
            save(spoken)
            if !playing { flush() }
        }
        showUnread()
        updateFlag(for: spot)
        // A chapter the recording is only followed through as a whole: no ink line; the page
        // still keeps up with the sentence it's about at.
        if let player, player.narrated, player.guide?.chapterOnly(spot.section) == true {
            pager.clearInk()
            followSpoken(spot, spotChanged: spotChanged, elapsedMs: elapsedMs)
            return
        }
        pager.setInk(section: spot.section, sentence: spot.sentence, durationMs: durationMs, elapsedMs: elapsedMs, playing: playing, words: wordTimes(spot))
        followSpoken(spot, spotChanged: spotChanged, elapsedMs: elapsedMs)
        publishCaption(spot, durationMs: durationMs, elapsedMs: elapsedMs, playing: playing)
    }

    private func cachedTranslation(for text: String, section: UInt32) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let st = sentenceTranslation,
           st.section == section,
           st.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed,
           let translated = st.translated,
           !translated.isEmpty {
            return translated
        }
        if let map = cachedSectionTranslations[section] {
            if let exact = map[trimmed], !exact.isEmpty {
                return exact
            }
            if trimmed.count >= 4 {
                for (paragraph, translated) in map where !translated.isEmpty && paragraph.contains(trimmed) {
                    return translated
                }
            }
        }
        return ""
    }

    private func warmCachedTranslationsIfNeeded(section: UInt32, sampleText: String, spot: Player.Spot, durationMs: Double, elapsedMs: Double, playing: Bool) {
        guard cachedSectionTranslations[section] == nil,
              warmedTranslationSections.insert(section).inserted,
              let dataDir = library?.dataDir else { return }
        let uiChinese = (Bundle.main.preferredLocalizations.first ?? "zh").hasPrefix("zh")
        let target = ParagraphTranslation.target(texts: [sampleText], bookLanguage: detail?.summary.language, uiChinese: uiChinese)
        let resolved = resolvedBilingualTarget(sampleTexts: [sampleText])
        let suffix = MultiEngineTranslator.cacheSuffix(for: TranslatePrefs.bilingualEngine)
        let cacheURL = ParagraphTranslation.cacheFile(
            dataDir: dataDir,
            bookID: bookID,
            section: section,
            target: target,
            engineSuffix: suffix,
            cacheTagOverride: resolved.cacheTag
        )
        Task { [weak self] in
            let loaded = await ParagraphTranslation.loadCache(at: cacheURL)
            guard let self, !loaded.isEmpty else { return }
            self.cachedSectionTranslations[section] = loaded
            if self.lastSpokenSpot == spot {
                self.publishCaption(spot, durationMs: durationMs, elapsedMs: elapsedMs, playing: self.isPlaying)
            }
        }
    }

    private func publishCaption(_ spot: Player.Spot, durationMs: Double, elapsedMs: Double, playing: Bool) {
        let all = (try? core.sentences(bookId: bookID, section: spot.section)) ?? []
        guard all.indices.contains(spot.sentence) else { return }
        let text = all[spot.sentence]
        let prev = spot.sentence > 0 ? all[spot.sentence - 1] : ""
        let next = spot.sentence + 1 < all.count ? all[spot.sentence + 1] : ""
        let translation = cachedTranslation(for: text, section: spot.section)
        if translation.isEmpty {
            warmCachedTranslationsIfNeeded(section: spot.section, sampleText: text, spot: spot, durationMs: durationMs, elapsedMs: elapsedMs, playing: playing)
        }
        let speaker = player?.speakerName(for: spot) ?? ""
        let chapter = detail?.chapterTitle(for: spot.section) ?? ""
        let caption = CaptionEngine.shared
        caption.onTogglePlay = { [weak self] in self?.togglePlay() }
        caption.onPrevious = { [weak self] in self?.stepSentence(forward: false) }
        caption.onNext = { [weak self] in self?.stepSentence(forward: true) }
        caption.onMarkHeard = { [weak self] in
            guard let self, let cur = self.player?.spot ?? self.lastSpokenSpot else { return }
            self.markHeard(cur)
        }
        caption.onJumpToSource = { [weak self] in
            guard let self else { return }
            self.followFrom = .distantPast
            if let cur = self.player?.spot ?? self.lastSpokenSpot {
                self.pager.show(section: cur.section, target: .sentence(cur.sentence, align: .third), animated: true)
            }
            #if os(macOS)
            if !OneWindowPerBook.bringToFront(self.shelfBookID) {
                CaptionEngine.shared.onOpenBook?(self.shelfBookID)
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            #else
            if self.library?.presented != self.shelfBookID {
                self.library?.presented = self.shelfBookID
            }
            #endif
        }
        caption.onChangeRate = { [weak self] r in
            self?.player?.rate = Float(r)
            UserDefaults.standard.set(Float(r), forKey: Self.rateKey)
        }
        let targetSection = spot.section
        let sentenceCount = all.count
        caption.onSeekLine = { [weak self] targetIdx in
            guard let self, let player = self.player, sentenceCount > 0 else { return }
            let clamped = max(0, min(sentenceCount - 1, targetIdx))
            self.followFrom = .distantPast
            self.pausedOffSpot = false
            self.lastSpokenSpot = nil
            player.play(from: Position(section: targetSection, sentence: UInt32(clamped)))
        }
        let effRate = max(0.5, Double(player?.rate ?? 1.0))
        let remChars = all[spot.sentence...].reduce(0) { $0 + max(4, $1.count) }
        let remSec = max(1, Int((Double(remChars) * 0.21 / effRate).rounded()))
        caption.updatePlayback(
            line: CaptionLiveLine(
                source: .book,
                bookID: bookID,
                bookTitle: detail?.summary.title ?? "",
                author: detail?.summary.authors.first ?? "",
                coverPath: detail?.summary.coverPath,
                chapterTitle: chapter,
                text: text,
                prevText: prev,
                nextText: next,
                translation: translation,
                speaker: speaker,
                timeLabel: "",
                seqLabel: String(format: "%02d / %02d", spot.sentence + 1, max(1, all.count)),
                lineIndex: spot.sentence,
                totalLines: all.count,
                remainingSeconds: remSec
            ),
            durationMs: durationMs > 0 ? durationMs : max(1200, Double(text.count) * 210),
            elapsedMs: elapsedMs,
            playing: playing,
            rate: effRate
        )
    }

    /// Brings `spot` into view when following the voice: crosses chapters, turns pages in paginated
    /// mode, and scrolls to the sentence in scrolled mode.
    private func followSpoken(_ spot: Player.Spot, spotChanged: Bool, elapsedMs: Double) {
        guard following else { return }
        if spot.section != pager.current?.section {
            pager.show(section: spot.section, target: .sentence(spot.sentence, align: .third), animated: !pager.reduceMotion)
        } else if effectiveMode == .scrolled, spotChanged, let current = pager.current {
            let section = spot.section
            let target = spot.sentence
            let animated = !pager.reduceMotion
            Task { [weak self] in
                guard self?.pager.current === current, current.section == section else { return }
                await current.go(to: .sentence(target, align: .third), animated: animated)
            }
        } else if effectiveMode == .paginated, spotChanged, elapsedMs <= 0, let current = pager.current, let layout = current.layout {
            let targetPage = layout.page(of: spot.sentence)
            if targetPage != current.page {
                pager.turn(to: targetPage, animated: !pager.reduceMotion)
            }
        }
    }

    // MARK: Settings

    func update(_ change: (inout ReaderSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        settings = new
        do {
            if ownSettings {
                try core.setBookReaderSettings(bookId: bookID, settings: new)
            } else {
                try core.setReaderSettings(settings: new)
            }
        } catch {
            failure = Library.message(for: error)
        }
        applyToPager(new)
    }

    /// 只用于这本书: the book keeps its own settings from now on, or goes back to the shared ones.
    /// 简繁: this book shown in the other script, or (nil) as it is. Synced with the book.
    var script: Script? {
        get { scriptValue }
        set {
            guard newValue != scriptValue else { return }
            scriptValue = newValue
            invalidateTextRevision()
            do {
                try core.setBookScript(bookId: bookID, script: newValue)
            } catch {
                failure = Library.message(for: error)
            }
            // The pages, the voice, the chapter titles and the search all go through it.
            detail = try? core.book(id: bookID)
            NotificationCenter.default.post(name: .replaceRulesChanged, object: bookID)
        }
    }
    private var scriptValue: Script?

    /// A Chinese book, which 简繁 can be shown for.
    var isChinese: Bool { detail?.summary.language.hasPrefix("zh") ?? false }

    func setOwnSettings(_ on: Bool) {
        guard on != ownSettings else { return }
        ownSettings = on
        do {
            try core.setBookReaderSettings(bookId: bookID, settings: on ? settings : nil)
        } catch {
            failure = Library.message(for: error)
        }
        if !on, let shared = try? core.readerSettings(), shared != settings {
            settings = shared
            applyToPager(shared)
        }
    }

    /// 设置 · 阅读 changed the shared settings: books without their own follow.
    /// 墨水屏模式 and 纸色跟随外观 are local display overrides and never mutate the synced paper settings.
    private func sharedSettingsChanged() {
        let einkChanged = einkOn != EInk.on || einkGrayscale != EInk.grayscale
        if einkChanged {
            einkOn = EInk.on
            einkGrayscale = EInk.grayscale
        }
        let target = ownSettings ? ((try? core.bookReaderSettings(bookId: bookID)) ?? nil) : (try? core.readerSettings())
        let effective = target ?? settings
        let paperChanged = appliedPaper != PaperAppearance.shared.resolve(effective)
        let chapterMetaChanged = appliedHideChapterMeta != ImmersivePrefs.hidesChapterMeta
        if let target, target != settings {
            settings = target
            applyToPager(target)
        } else if einkChanged || paperChanged || chapterMetaChanged {
            applyToPager(settings)
        }
    }

    func previewSpacing(_ draft: ReaderSettings, guide: String = "") {
        pager.readerInsets = draft.insets
        pager.bodyWidth = draft.bodyWidth
        var script = draft.script(vertical: isVertical)
        script["spacingGuide"] = guide
        pager.apply(settings: script)
    }

    private func applyToPager(_ new: ReaderSettings) {
        let resolved = PaperAppearance.shared.resolve(new)
        appliedPaper = resolved
        appliedHideChapterMeta = ImmersivePrefs.hidesChapterMeta
        let vertical = Self.resolvesVertical(writing: new.writing, detail: detail)
        let effMode: LayoutMode = vertical ? .paginated : autoLayout ?? new.mode
        pager.fontSize = new.fontSize
        pager.readerInsets = new.insets
        pager.bodyWidth = new.bodyWidth
        pager.isVertical = vertical
        pager.mode = effMode
        let tokens = einkOn ? EInk.paper : resolved.tokens
        pager.background = tokens.platformBackground
        pager.ink = tokens.platformInk
        pager.accent = tokens.platformAccent
        pager.apply(settings: new.script(resolved: resolved, vertical: vertical))
        applyImmersive()
    }

    /// Pushes the active 主题色 (including custom `#RRGGBB` overrides) to open reader pages without relayout.
    func applyCurrentTint() {
        let active = YYTint.standard
        pager.apply(settings: [
            "tint": active.readerTintID,
            "tintStyle": active.readerStyle ?? NSNull(),
        ])
    }

    /// 调纸 being set: the page and the controls on `draft` until it is done or cancelled (nil).
    func previewPaper(_ draft: CustomPaper?) {
        guard let draft else {
            guard previewing != nil else { return }
            previewing = nil
            applyToPager(settings)
            return
        }
        let tokens = YYPaper(custom: draft)
        previewing = tokens
        pager.background = tokens.platformBackground
        pager.ink = tokens.platformInk
        pager.accent = tokens.platformAccent
        var script = settings.script(vertical: isVertical)
        let bgURL = Papers.shared.imageURL(for: draft)
        script["paper"] = paperColors(paper: draft).preset.tokens.id
        script["paperStyle"] = paperStyle(paper: draft)
        script["texture"] = draft.texture.css ?? NSNull()
        script["bgImage"] = bgURL ?? NSNull()
        script["bgImageMode"] = bgURL != nil ? (draft.bgImageMode ?? .cover).css : NSNull()
        script["bgImageOpacity"] = bgURL != nil ? (draft.bgImageOpacity ?? 1.0) : NSNull()
        pager.apply(settings: script)
    }
    /// The paper 调纸 shows, over the one in the settings.
    private(set) var previewing: YYPaper?
    /// The paper the page and the controls over it are drawn on.
    var paperTokens: YYPaper { einkOn ? EInk.paper : (previewing ?? PaperAppearance.shared.resolve(settings).tokens) }

    // MARK: Progress

    private func save(_ position: Position) {
        if position.section > furthestSection { furthestSection = position.section }
        guard position != saved, !retired else { return }
        saved = position
        RestReminderManager.shared.recordActivity()
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.saving = nil
            if let latest = self.saved { self.writeAsync(latest) }
        }
    }

    /// Writes a position still waiting to be written.
    func flush() {
        guard let saving else { return }
        saving.cancel()
        self.saving = nil
        if let saved { write(saved) }
    }

    @concurrent nonisolated private static func persistProgress(core: YuyueCore, bookID: String, position: Position) async -> (error: Error?, latestFraction: Double?) {
        do {
            try core.saveProgress(bookId: bookID, position: position)
            let frac = (try? core.latestProgress(bookId: bookID))?.fraction
            return (nil, frac)
        } catch {
            return (error, nil)
        }
    }

    private func writeAsync(_ position: Position) {
        let core = self.core
        let bookID = self.bookID
        Task { [weak self] in
            let res = await Self.persistProgress(core: core, bookID: bookID, position: position)
            guard let self, !self.retired else { return }
            if let error = res.error {
                self.failure = Library.message(for: error)
            }
            self.askIfFinished(fractionOverride: res.latestFraction)
        }
    }

    private func write(_ position: Position) {
        do {
            try core.saveProgress(bookId: bookID, position: position)
        } catch {
            failure = Library.message(for: error)
        }
        askIfFinished()
    }

    /// 读完了？: at the very end, once a reading, ask rather than mark it 读过 unasked.
    var askingFinished = false

    private func askIfFinished(atEnd: Bool = false, fractionOverride: Double? = nil) {
        let key = "finishAsked.\(bookID)"
        guard !askingFinished, !UserDefaults.standard.bool(forKey: key),
              let book = library?.book(bookID), book.status != .finished, book.format != .audio else { return }
        if !atEnd {
            let fraction = fractionOverride ?? (try? core.latestProgress(bookId: bookID))?.fraction
            guard let fraction, fraction >= 0.995 else { return }
        }
        UserDefaults.standard.set(true, forKey: key)
        askingFinished = true
    }
}

extension ReaderModel: ReaderPagerDelegate {
    func pagerMoved(_ pager: ReaderPager) {
        guard let current = pager.current, let layout = current.layout else { return }
        let prevSection = section
        let prevPage = page
        let prevSentence = sentence
        let wasOpened = opened
        if isOpening, current.isReady { isOpening = false }
        if section != current.section {
            flushReadCoverage()
            tick()
            if bubbles, let sec = current.section {
                CastScriptWorker.shared.ensureAttributed(core: core, bookID: bookID, section: sec, prefetchNext: false)
            }
            // Only force bars back when the new chapter cannot scroll continuously.
            #if os(iOS)
            if effectiveMode != .scrolled || !pager.hasAnyContinuousNeighbor {
                self.pager(pager, barsAway: false)
            }
            #endif
        }
        let movedToAnotherPage = section != current.section || page != current.page || pageCount != layout.pageCount
        section = current.section
        if let sec = current.section, sec > furthestSection {
            furthestSection = sec
        }
        page = current.page
        pageCount = layout.pageCount
        if movedToAnotherPage { autoPage.reset() }
        activePageWidth = layout.pageWidth > 0 ? layout.pageWidth : Double(pager.bounds.width)
        activePageHeight = layout.pageHeight > 0 ? layout.pageHeight : Double(pager.bounds.height)
        recordSectionPageSample(section: current.section, pageCount: layout.pageCount)
        if let pending = pendingPinnedTocID, let sec = current.section {
            pinnedTocChapterID = pending
            pinnedTocOrigin = (sec, current.page)
            pendingPinnedTocID = nil
        } else if let origin = pinnedTocOrigin,
                  origin.section != current.section || origin.page != current.page {
            pinnedTocChapterID = nil
            pinnedTocOrigin = nil
        }
        if let position = pager.position {
            if opened { save(position) } else { opened = true; saved = position }
            if let spot = player?.spot, spot.section == current.section, isPlaying || !pausedOffSpot {
                sentence = spot.sentence
            } else {
                sentence = Int(position.sentence)
            }
        }
        if wasOpened, (section != prevSection || page != prevPage || sentence != prevSentence) {
            RestReminderManager.shared.recordActivity()
        }
    }

    func pager(_ pager: ReaderPager, failedOpening message: String) {
        isOpening = false
        failure = message
    }

    func pager(_ pager: ReaderPager, visibleSpans spans: [TextSpan], section: UInt32) {
        guard !retired, companionReturnSpot == nil, !spans.isEmpty else { return }
        // Only record spans belonging to the currently active section; flush in batches on turn/ask/close.
        guard section == pager.current?.section else { return }
        if let target = pendingCoverageReturn {
            guard section == target.section,
                  spans.contains(where: { $0.start.sentence <= target.sentence && target.sentence <= $0.end.sentence }) else { return }
            pendingCoverageReturn = nil
        }
        if let revision = textRevisionDigest {
            let core = self.core
            let bookID = self.bookID
            let expectedEpoch = self.textRevisionEpoch.withLock { $0 }
            Task { [weak self] in
                let generation = await Self.fetchReadCoverageGeneration(core: core, bookID: bookID, revision: revision)
                guard let self, !self.retired, self.textRevisionEpoch.withLock({ $0 }) == expectedEpoch, let generation else { return }
                self.enqueueReadSpans(spans, revision: revision, generation: generation)
            }
        } else {
            if deferredReadSpans.count < 128 {
                deferredReadSpans.append(contentsOf: spans)
            }
            warmTextRevisionIfNeeded()
        }
    }

    @concurrent nonisolated private static func fetchReadCoverageGeneration(core: YuyueCore, bookID: String, revision: String) async -> String? {
        try? core.readCoverageGeneration(bookId: bookID, revision: revision)
    }

    func pager(_ pager: ReaderPager, chapterSummaryAction action: String, section: UInt32) {
        chapterSummaries.handleWebAction(action, section: section)
    }

    func pager(_ pager: ReaderPager, contextAt m: ReaderMessage) {
        contextSentence = m.sentence.flatMap { s in section.map { ($0, s) } }
        contextMarkId = m.mark
        contextWord = m.word.flatMap { w in (isForeign || w.isTranslation) ? w : nil }
        contextPoint = CGPoint(x: m.x ?? 0, y: m.y ?? 0)
        guard let s = m.sentence, let section else { contextLine = nil; return }
        locateLine(section: section, sentence: s, offset: m.offset ?? 0, at: contextPoint)
    }

    /// The quote (a line someone says) at this place, kept for 谁说的.
    private func locateLine(section: UInt32, sentence s: Int, offset o: Int, at point: CGPoint) {
        contextLine = nil
        guard let lines = try? core.sectionBubbles(bookId: bookID, section: section) else { return }
        let here = { (l: BubbleLine) -> Bool in
            let afterStart = UInt32(s) > l.first || (UInt32(s) == l.first && UInt32(o) >= l.start)
            let beforeEnd = UInt32(s) < l.last || (UInt32(s) == l.last && UInt32(o) < l.end)
            return afterStart && beforeEnd
        }
        if let l = lines.first(where: here) {
            contextLine = (section, l, point)
        }
    }

    /// 谁说的: the card for the line right-clicked, where it was.
    func pickSpeakerFromMenu() {
        guard let c = contextLine else { return }
        if selection != nil { pager.clearSelection() }
        selection = nil
        pager(pager, bubble: c.line, section: c.section, choice: nil, at: c.at)
    }

    func pager(_ pager: ReaderPager, bubble line: BubbleLine, section: UInt32, choice: String?, at point: CGPoint) {
        selection = nil
        openMark = nil
        if let choice, !choice.isEmpty {
            setSpeaker(.newCharacter(name: choice, gender: .unknown), section: section, line: line)
            return
        }
        let core = core, id = bookID
        let pick = SpeakerPick(section: section, line: line, at: point, characters: [])
        if choice != nil {
            speakerOthers = pick
            return
        }
        speakerPick = pick
        Task {
            let chars = await Self.loadCastCharacters(core, bookID: id, section: section)
            if speakerPick?.line == line { speakerPick?.characters = chars }
        }
    }

    #if DEBUG
    /// `-debugSpeakerPick 1`: the card for the first bubble in the section, as if its avatar was clicked.
    func debugSpeakerPick() {
        guard let section, let line = (try? core.sectionBubbles(bookId: bookID, section: section))?.first(where: { $0.who != nil }) else { return }
        pager(pager, bubble: line, section: section, choice: nil, at: CGPoint(x: 185, y: 422))
    }
    #endif

    /// Who says a line, from the reader: kept (and synced), refreshing only affected playback segments.
    func setSpeaker(_ pick: CastLinePick, section: UInt32, line: BubbleLine) {
        speakerPick = nil
        speakerOthers = nil
        let core = core, id = bookID
        Task {
            _ = await Self.saveSpeaker(core, bookID: id, section: section, quoteIndex: line.quoteIndex, pick: pick)
            player?.speakersChanged()
            NotificationCenter.default.post(name: CastScriptWorker.updated, object: id)
        }
    }

    /// Single-line delivery edit (utterance kind / mood / natural-language direction) from the anchored popover.
    func setLineDelivery(section: UInt32, line: BubbleLine, kind: UtteranceKind, mood: CastMood, direction: String) {
        let core = core, id = bookID
        Task {
            _ = await Self.saveLineDelivery(core, bookID: id, section: section, quoteIndex: line.quoteIndex, kind: kind, mood: mood, direction: direction)
            player?.speakersChanged()
            NotificationCenter.default.post(name: CastScriptWorker.updated, object: id)
        }
    }

    /// Public jump helper for 声剧舞台「跳回原文」.
    func jumpToSectionSentence(section: UInt32, sentence: Int) {
        jump(section: section, sentence: max(0, sentence))
    }

    /// Smoothly transitions the bottom listening capsule mode, optionally auto-collapsing back to `.idle`.
    func setCapsuleMode(_ mode: ListenCapsuleMode, autoDismissAfter seconds: Double? = nil) {
        capsuleResetTask?.cancel()
        capsuleResetTask = nil
        capsuleMode = mode
        if let seconds {
            capsuleResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled, let self, self.capsuleMode == mode else { return }
                self.capsuleMode = .idle
            }
        }
    }

    func dismissCapsuleMode() {
        setCapsuleMode(.idle)
    }

    /// Previous / current / next sentences around the active playback or reading position.
    func focusListeningLines() -> (prev: String?, current: String?, next: String?) {
        if let player, player.spot != nil {
            return player.contextLines()
        }
        guard let sec = section, let all = try? core.sentences(bookId: bookID, section: sec), !all.isEmpty else {
            return (nil, nil, nil)
        }
        let idx = min(max(0, sentence), all.count - 1)
        let prev = idx > 0 ? all[idx - 1].trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let cur = all[idx].trimmingCharacters(in: .whitespacesAndNewlines)
        let next = idx + 1 < all.count ? all[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines) : nil
        return (prev?.isEmpty == true ? nil : prev, cur.isEmpty ? nil : cur, next?.isEmpty == true ? nil : next)
    }

    @concurrent nonisolated private static func loadHasDialogue(_ core: YuyueCore, bookID: String) async -> Bool {
        (try? core.bookHasDialogue(bookId: bookID)) ?? false
    }

    @concurrent nonisolated private static func loadCastCharacters(_ core: YuyueCore, bookID: String, section: UInt32) async -> [CastCharacter] {
        (try? core.castCharacters(bookId: bookID, uptoSection: section)) ?? []
    }

    @concurrent nonisolated private static func saveSpeaker(_ core: YuyueCore, bookID: String, section: UInt32, quoteIndex: UInt32, pick: CastLinePick) async -> String {
        (try? core.castSetLineSpeaker(bookId: bookID, section: section, quoteIndex: quoteIndex, pick: pick)) ?? ""
    }

    @concurrent nonisolated private static func saveLineDelivery(_ core: YuyueCore, bookID: String, section: UInt32, quoteIndex: UInt32, kind: UtteranceKind, mood: CastMood, direction: String) async -> String {
        (try? core.castSetLineDelivery(bookId: bookID, section: section, quoteIndex: quoteIndex, utteranceKind: kind, mood: mood, direction: direction)) ?? ""
    }

    func pagerTurnedByHand(_ pager: ReaderPager) {
        RestReminderManager.shared.recordActivity()
        turnedByHand()
        #if os(iOS)
        if chromeShown { chromeShown = false }
        #endif
        if openNote != nil { openNote = nil }
        if recap != nil { recap = nil }
        // Read on a few pages where the jump landed: no going back any more.
        if returnTo != nil {
            turnsSinceJump += 1
            if turnsSinceJump >= 3 { returnTo = nil }
        }
        if jumpHits, !searchShown {
            jumpHitTurns += 1
            if jumpHitTurns >= 3 {
                jumpHits = false
                pager.setHits(query: nil, current: nil)
            }
        }
    }

    func pager(_ pager: ReaderPager, tapped m: ReaderMessage) {
        // 自动翻页: the centre of the page is the pause target, even with tap-to-translate on.
        if autoPage.mode == .running, m.link == nil, m.mark == nil, m.image == nil,
           let x = m.x, let y = m.y, let w = m.width, let h = m.height, w > 0, h > 0,
           x >= w * 0.3, x <= w * 0.7, y >= h * 0.3, y <= h * 0.7 {
            selection = nil
            return autoPage.show()
        }
        if lookup != nil || sentenceTranslation != nil {
            if case .lookUp = WordLookup.tapAction(
                current: lookup,
                section: pager.current?.section,
                tappedWord: m.word,
                isForeign: isForeign,
                hasLink: m.link != nil,
                hasMark: m.mark != nil
            ), let word = m.word {
                return look(up: word)
            }
            closeLookup()
            sentenceTranslation = nil
            return
        }
        #if os(iOS)
        if chromeShown {
            if openMark != nil { openMark = nil }
            if openNote != nil { openNote = nil }
            chromeShown = false
            return
        }
        #endif
        if let id = m.mark, let mark = marks.first(where: { $0.id == id }) {
            selection = nil
            overlappingSelectionMark = nil
            let hitWord = (m.link == nil ? m.word : nil).flatMap { w in (isForeign || w.isTranslation) ? w : nil }
            if openMark?.mark.id == id {
                openMark = nil
            } else {
                openMark = OpenMark(mark: mark, at: CGPoint(x: m.x ?? 0, y: m.y ?? 0), word: hitWord)
            }
            return
        }
        if openMark != nil {
            openMark = nil
            return
        }
        if let word = m.word, (isForeign || word.isTranslation), m.link == nil {
            return look(up: word)
        }
        if openNote != nil, m.link == nil {
            openNote = nil
            return
        }
        if let link = m.link {
            if let target = link.target, let marker = link.note, showNote(target: target, marker: marker) {
                return
            } else if let target = link.target {
                follow(link: target)
            } else if let external = link.external, let url = URL(string: external) {
                openExternal(url)
            }
            return
        }
        if let image = m.image, !image.src.isEmpty {
            openImage = image
            return
        }
        // In step-by-sentence mode, tapping any sentence jumps to it and plays immediately.
        // Tapping empty margins or the very top/bottom edge still turns pages / opens chrome.
        if stepMode, player != nil, let sentence = m.sentence, let section = pager.current?.section {
            let y = m.y ?? 0, height = m.height ?? 0
            #if os(iOS)
            let inEdgeChromeZone = height > 0 && (y < height * 0.09 || y > height * 0.91)
            #else
            let inEdgeChromeZone = false
            #endif
            if !inEdgeChromeZone {
                read(from: section, sentence: sentence)
                return
            }
        }
        // Outer zones turn pages according to user's tap-turn preference; center brings up controls.
        let x = m.x ?? 0, y = m.y ?? 0, width = m.width ?? 0, height = m.height ?? 0
        if effectiveMode == .paginated {
            switch PageTurnPrefs.tapZone.action(
                x: x,
                y: y,
                width: width,
                height: height,
                rtl: isVertical,
                swapHorizontal: PageTurnPrefs.tapSwap
            ) {
            case .prev: return turn(forward: false)
            case .next: return turn(forward: true)
            case .menu: break
            }
        }
        #if os(iOS)
        chromeShown = true
        #endif
    }

    func pagerReachedBookEnd(_ pager: ReaderPager) {
        askIfFinished(atEnd: true)
    }

    #if os(iOS)
    func pager(_ pager: ReaderPager, barsAway away: Bool) {
        guard !searchShown, away != barsAway else { return }
        if away {
            chromeShown = false
            barsAway = true
        } else {
            barsAway = false
        }
    }
    #endif

    func pager(_ pager: ReaderPager, selected m: ReaderMessage) {
        guard let section = pager.current?.section, let start = m.start, let end = m.end,
              let text = m.text, let r = m.rect
        else {
            selection = nil
            overlappingSelectionMark = nil
            return
        }
        let selStart = TextPoint(sentence: UInt32(max(0, start.s)), offset: UInt32(max(0, start.o)))
        let selEnd = TextPoint(sentence: UInt32(max(0, end.s)), offset: UInt32(max(0, end.o)))
        let match = MarkSelectionMatcher.findMatch(
            in: marks,
            section: section,
            start: selStart,
            end: selEnd,
            selectedText: text
        )
        let cgRect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
        if let matched = match.exactOrContained {
            selection = nil
            overlappingSelectionMark = nil
            openNote = nil
            pager.clearSelection()
            openMark = OpenMark(mark: matched, at: CGPoint(x: cgRect.midX, y: cgRect.minY), rect: cgRect)
            return
        }
        openMark = nil
        overlappingSelectionMark = match.overlapping
        #if os(iOS)
        // 正文模式 on the phone: words chosen inside a quote offer 谁说的 on the card.
        locateLine(section: section, sentence: start.s, offset: start.o, at: CGPoint(x: r.x + r.width / 2, y: r.y + r.height))
        #endif
        selection = TextSelection(section: section, start: start, end: end, text: text, rect: cgRect)
    }

    func pager(_ pager: ReaderPager, markDragging dragging: Bool, id: String) {
        guard openMark?.mark.id == id || dragging == false else { return }
        markDragging = dragging
    }

    func pager(_ pager: ReaderPager, markRange m: ReaderMessage) {
        guard let id = m.id, let start = m.start, let end = m.end, let text = m.text,
              let mark = marks.first(where: { $0.id == id })
        else { return }
        let rect = m.rect.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        setRange(
            start: TextPoint(sentence: UInt32(start.s), offset: UInt32(start.o)),
            end: TextPoint(sentence: UInt32(end.s), offset: UInt32(end.o)),
            text: text,
            of: mark,
            rect: rect
        )
    }

    func pager(_ pager: ReaderPager, inkReachedPage page: Int) {
        guard following, effectiveMode == .paginated, page != pager.current?.page else { return }
        pager.turn(to: page, animated: !pager.reduceMotion)
    }
}

extension Notification.Name {
    /// The shared reader settings changed in 设置 · 阅读.
    static let readerSettingsChanged = Notification.Name("yuyue.readerSettingsChanged")
    /// `Library.open(_:at:)`: the book's id.
    static let readerJump = Notification.Name("yuyue.readerJump")
    /// A highlight or thought was added, changed or removed in a book window: the book's id.
    static let notesChanged = Notification.Name("yuyue.notesChanged")
    /// Remote reading progress arrived from cloud sync or KOReader (KOSync).
    static let syncProgressChanged = Notification.Name("yuyue.syncProgressChanged")
    /// 替换规则 changed: the book's id, or nil for the rules for every book.
    static let replaceRulesChanged = Notification.Name("yuyue.replaceRulesChanged")
    static let colorRulesChanged = Notification.Name("yuyue.colorRulesChanged")
    /// A TXT is about to be read another way (编码和目录): open readers write where they are and stop.
    static let bookWillRebuild = Notification.Name("yuyue.bookWillRebuild")
    /// …and has been: its book id. Readers open it again.
    static let bookRebuilt = Notification.Name("yuyue.bookRebuilt")
}

extension BookDetail {
    /// The last spine section of the chapter holding `section`; the next chapter's first TOC
    /// entry (if any) marks the end, otherwise the book's last section. Clamped to the book.
    nonisolated func chapterEndSection(of section: UInt32) -> UInt32 {
        let count = sections.count
        guard count > 0 else { return section }
        let here = min(max(0, section), UInt32(count - 1))
        let next = toc.map(\.section).filter { $0 > here }.min()
        return max(here, min(UInt32(count - 1), (next ?? UInt32(count)) - 1))
    }

    /// The chapter a section belongs to, as the table of contents names it.
    nonisolated func chapterTitle(for section: UInt32) -> String? {
        if let item = toc.first(where: { $0.section == section }) ?? toc.last(where: { $0.section < section }) {
            return item.title
        }
        let i = Int(section)
        return sections.indices.contains(i) ? sections[i].title : nil
    }
}

extension ReaderSettings {
    static let standard = ReaderSettings(
        paper: .plain, mode: .paginated, font: nil, fontSize: YYReader.defaultFontSize,
        lineHeight: nil, paragraphSpacing: nil, justify: nil, indent: nil, compress: true, customPaper: nil
    )

    /// As `yy.applySettings` takes them (reader contract §4). nil means the paper's default.
    func script(resolved: PaperAppearance.Resolved? = nil, vertical: Bool = false) -> [String: Any] {
        func js(_ value: Any?) -> Any { value ?? NSNull() }
        let r = resolved ?? PaperAppearance.shared.resolve(self)
        let bgURL = Papers.shared.imageURL(for: r.custom)
        let activeTint = YYTint.standard
        return [
            "paper": r.preset.tokens.id,
            "paperStyle": js(r.custom.map { paperStyle(paper: $0) }),
            "texture": js(r.custom?.texture.css),
            "bgImage": js(bgURL),
            "bgImageMode": js(bgURL != nil ? (r.custom?.bgImageMode ?? .cover).css : nil),
            "bgImageOpacity": js(bgURL != nil ? (r.custom?.bgImageOpacity ?? 1.0) : nil),
            "tint": activeTint.readerTintID,
            "tintStyle": js(activeTint.readerStyle),
            "mode": (vertical || mode == .paginated) ? "paginated" : "scrolled",
            "writing": vertical ? "vertical" : NSNull(),
            "font": js(cssFont),
            "fontSize": fontSize,
            "fontWeight": js(fontWeight.map { Int($0) }),
            "lineHeight": js(lineHeight),
            "paragraphSpacing": js(paragraphSpacing),
            "justify": js(justify),
            "indent": js(indent),
            "compress": vertical ? false : compress,
            "inkStyle": js(readHighlight?.css),
            "inkColors": js(YYHexColor.inkColorsCSS(for: readHighlightColor)),
            "glossSize": js(ForeignPrefs.glossSizeCSS),
            "glossColors": js(ForeignPrefs.glossColorsCSS),
            "hideChapterMeta": ImmersivePrefs.hidesChapterMeta,
        ]
    }

    /// Matches `document.rs` + `fonts.rs`: `fontFace` CSS family first (when set), followed by the
    /// built-in fallback stack, or the built-in keyword alone.
    var cssFont: String? {
        if let raw = fontFace, let family = Self.cssFamily(for: raw) {
            let fallback = switch font {
            case .sans?: "sans"
            case .serif?: "serif"
            case .kai?: "kaiti"
            case .wenKai?: "wenkai"
            case .publisher?, nil: "p-font"
            }
            return "\(family), var(--yy-\(fallback))"
        }
        return font?.name
    }

    private static func cssFamily(for face: String) -> String? {
        func quote(_ s: String) -> String {
            let cleaned = s.filter { !["\"", "\\", "<", ">", ";", "{", "}"].contains($0) }
            return "\"\(cleaned)\""
        }
        if face.hasPrefix("local:") {
            let family = face.dropFirst(6).trimmingCharacters(in: .whitespaces)
            return family.isEmpty ? nil : quote(family)
        }
        if face.hasPrefix("file:") {
            let name = String(face.dropFirst(5))
            guard !name.isEmpty, !name.contains(where: { ["/", "\\", "\"", "'"].contains($0) }),
                  !name.hasPrefix("."), FontShelf.isFontFile(name) else { return nil }
            return quote("yy-\(face)")
        }
        if FontShelf.shared.catalog.contains(where: { $0.id == face && $0.id != "wenkai" }) {
            return quote("yy-\(face)")
        }
        return nil
    }
}

extension ReaderFont {
    var name: String {
        switch self {
        case .sans: "sans"
        case .serif: "serif"
        case .kai: "kai"
        case .wenKai: "wenkai"
        case .publisher: "publisher"
        }
    }
}

extension Paper {
    var tokens: YYPaper {
        switch self {
        case .plain: .plain
        case .dark: .dark
        case .kami: .kami
        case .kamiNight: .kaminight
        case .sage: .sage
        case .eink: .eink
        }
    }

    init?(id: String) {
        switch id {
        case "plain": self = .plain
        case "dark": self = .dark
        case "kami": self = .kami
        case "kaminight": self = .kamiNight
        case "sage": self = .sage
        case "eink": self = .eink
        default: return nil
        }
    }
}

extension YYPaper {
    var platformBackground: PlatformColor { PlatformColor(bg) }
    var platformInk: PlatformColor { PlatformColor(ink) }
    var platformAccent: PlatformColor { PlatformColor(accent) }
}

/// 沉浸阅读: what goes when only the words should stay. Each can be kept.
/// 墨水屏模式 (我的 › 墨水屏): local device display adaptation — pure white/black high-contrast
/// page with no grain, marks as black lines, optional grayscale for covers/illustrations,
/// zero animation, no shadows or glass. Never mutates the synced paper settings.
enum EInk {
    static let key = "eink.on"
    static let grayscaleKey = "eink.grayscale"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }
    static var grayscale: Bool { UserDefaults.standard.object(forKey: grayscaleKey) as? Bool ?? true }
    static var grayscaleImages: Bool { on && grayscale }

    /// High-contrast pure white/black surface for real e-ink displays (no grey background or grain).
    static let paper = YYPaper(
        id: "eink-mode", name: String(localized: "墨水屏"), isDark: false, hasNoiseTexture: false,
        bg: Color(yy: YYRGBA(255, 255, 255)), ink: Color(yy: YYRGBA(0, 0, 0)), ink2: Color(yy: YYRGBA(68, 68, 68)),
        line: Color(yy: YYRGBA(204, 204, 204)), accent: Color(yy: YYRGBA(0, 0, 0)),
        hl: Color(yy: YYRGBA(0, 0, 0, 0)), wave: Color(yy: YYRGBA(0, 0, 0)), glass: Color(yy: YYRGBA(255, 255, 255)),
        main: Color(yy: YYRGBA(0, 0, 0)), onMain: Color(yy: YYRGBA(255, 255, 255)),
        paperAccent: Color(yy: YYRGBA(0, 0, 0)),
        text: YYPaper.eink.text, title: YYPaper.eink.title, meta: YYPaper.eink.meta
    )

    static func set(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: key)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
    }

    static func setGrayscale(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: grayscaleKey)
        NotificationCenter.default.post(name: .readerSettingsChanged, object: nil)
    }
}

enum ImmersivePrefs {
    static let lineKey = "immersive.line"
    static let marksKey = "immersive.hideMarks"
    static let stillKey = "immersive.stillPages"
    static let statusKey = "immersive.hideStatus"
    static let progressKey = "immersive.hideProgress"
    static let quietKey = "immersive.quiet"
    static let hintsKey = "immersive.hideHints"
    static let alwaysKey = "immersive.always"
    static let chapterMetaKey = "reader.hideChapterMeta"
    static let footerKey = "reader.hideFooter"
    static let normalHairlineKey = "reader.showProgressHairline"

    private static func flag(_ key: String, _ otherwise: Bool = true) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? otherwise }
    /// A hairline at the very bottom for how far through the book in immersive mode.
    static var keepsLine: Bool { flag(lineKey) }
    /// Off at first: a highlight is the reader's own and stays unless asked.
    static var hidesMarks: Bool { flag(marksKey, false) }
    static var stillPages: Bool { flag(stillKey) }
    static var hidesStatusBar: Bool { flag(statusKey) }
    /// Off, a line of where you are and how long the chapter has left stays at the bottom.
    static var hidesProgress: Bool { flag(progressKey) }
    /// 难词注释 and such: nothing on the page but the book's own words.
    static var hidesHints: Bool { flag(hintsKey) }
    /// 读书时通知不打扰: iOS lets no app turn on 勿扰 itself, so this asks the system's 专注模式.
    static var quiet: Bool { flag(quietKey) }
    /// 我的 › 沉浸阅读: every book opens in it.
    static var always: Bool { flag(alwaysKey, false) }
    /// Hide the chapter-opening "读 N 分钟 · 听 M 分钟" meta line.
    static var hidesChapterMeta: Bool { flag(chapterMetaKey, false) }
    /// Hide the quiet bottom reading footer in normal reading mode.
    static var hidesFooter: Bool { flag(footerKey, false) }
    /// Show the ultra-thin bottom progress hairline independently in normal reading mode.
    static var showsNormalHairline: Bool { flag(normalHairlineKey, false) }
}

/// Matches newly dragged text selections against existing highlights (mirroring Windows `MarkLookup`).
nonisolated enum MarkSelectionMatcher {
    struct Match: Equatable, Sendable {
        let exactOrContained: Mark?
        let overlapping: Mark?
    }

    private static func compare(_ a: TextPoint, _ b: TextPoint) -> Int {
        if a.sentence != b.sentence { return a.sentence < b.sentence ? -1 : 1 }
        if a.offset != b.offset { return a.offset < b.offset ? -1 : 1 }
        return 0
    }

    private static func normalize(_ a: TextPoint, _ b: TextPoint) -> (TextPoint, TextPoint) {
        compare(a, b) <= 0 ? (a, b) : (b, a)
    }

    static func rangesOverlap(_ aStart: TextPoint, _ aEnd: TextPoint, _ bStart: TextPoint, _ bEnd: TextPoint) -> Bool {
        let (a0, a1) = normalize(aStart, aEnd)
        let (b0, b1) = normalize(bStart, bEnd)
        let aCollapsed = compare(a0, a1) == 0
        let bCollapsed = compare(b0, b1) == 0
        if aCollapsed && bCollapsed { return compare(a0, b0) == 0 }
        if aCollapsed { return compare(b0, a0) <= 0 && compare(a0, b1) <= 0 }
        if bCollapsed { return compare(a0, b0) <= 0 && compare(b0, a1) <= 0 }
        return compare(a0, b1) < 0 && compare(b0, a1) < 0
    }

    static func findMatch(
        in marks: [Mark],
        section: UInt32,
        start: TextPoint,
        end: TextPoint,
        selectedText: String? = nil
    ) -> Match {
        guard !marks.isEmpty else { return Match(exactOrContained: nil, overlapping: nil) }
        let (selStart, selEnd) = normalize(start, end)
        let trimmedSel = (selectedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var overlapping: Mark?
        for m in marks.reversed() where m.section == section {
            let (mStart, mEnd) = normalize(m.start, m.end)
            guard rangesOverlap(selStart, selEnd, mStart, mEnd) else { continue }
            let exactRange = compare(mStart, selStart) == 0 && compare(mEnd, selEnd) == 0
            let containedSameText = !trimmedSel.isEmpty
                && compare(mStart, selStart) <= 0
                && compare(selEnd, mEnd) <= 0
                && m.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedSel
            if exactRange || containedSameText {
                return Match(exactOrContained: m, overlapping: m)
            }
            if overlapping == nil { overlapping = m }
        }
        return Match(exactOrContained: nil, overlapping: overlapping)
    }
}
