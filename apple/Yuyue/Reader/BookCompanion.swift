import Foundation
import YuyueCore

/// Selection or existing highlight carried along when opening 书伴 via 问, so an answer can be
/// saved straight back onto that exact span as a thought.
nonisolated struct CompanionAnchor: Equatable, Sendable {
    let markID: String?
    let section: UInt32
    let start: TextPoint
    let end: TextPoint
    let text: String
}

/// Shared host contract so E-book (`ReaderModel`), Audiobook, and Podcast (`MediaReaderController`)
/// all drive the exact same `BookCompanion`, `CompanionPanel`, `MacCompanionDeck`, and `PhoneCompanion`.
@MainActor
protocol CompanionHost: AnyObject {
    var core: YuyueCore { get }
    var library: Library? { get }
    var bookID: String { get }
    var companionDetail: BookDetail? { get }
    var companionSummary: BookSummary? { get }
    var chapterTitle: String? { get }
    var companion: BookCompanion { get }
    var companionQuote: String? { get set }
    var companionAnchor: CompanionAnchor? { get }
    var companionReturnSpot: Position? { get }
    var companionListeningPosition: Position? { get }
    var companionCurrentPosition: Position? { get }
    var marks: [Mark] { get }
    var lastStyle: MarkStyle { get }
    var failure: String? { get set }
    /// Non-nil when the open media (Podcast or unpaired live-ASR Audiobook) does not live as a
    /// core text book, supplying the live transcript window around the current playback head.
    var companionMediaContext: (() -> (title: String, window: String))? { get }
    func clearCompanionQuote()
    func returnFromCompanionSource()
    func show(_ toast: Library.Toast)
    func clearCompanionSourceHighlight()
    func keepCompanionMarkShown(_ id: String)
    func reloadNotes()
    func discardPendingReadSpans()
    func flushReadCoverageAsync() async
    func estimatedPage(section: UInt32, sentence: Int) -> Int?
    func jumpToCompanionSource(_ position: Position, span: TextSpan?)
    func playFromCompanionSource(_ position: Position)
    func goToMark(_ mark: Mark)
}

extension ReaderModel: CompanionHost {
    var companionDetail: BookDetail? { detail }
    var companionSummary: BookSummary? { detail?.summary }
    var companionCurrentPosition: Position? { pager.position }
    var companionMediaContext: (() -> (title: String, window: String))? { nil }
    func clearCompanionSourceHighlight() { pager.setSource(nil) }
    func keepCompanionMarkShown(_ id: String) { pager.keepShown(id) }
    func reloadNotes() { reloadNotes(notify: true) }
    func goToMark(_ mark: Mark) { go(to: mark) }
}

/// 与书对话: questions about the book open in this window. By default only the
/// part already read is handed to the model, so it can't give away what comes later; 问全书
/// lifts that. The sentences it gets are numbered, and the answer points back at them: 出处.
@Observable
final class BookCompanion {
    nonisolated enum Scope: String, Sendable {
        /// 仅限已读（默认，防剧透）.
        case read
        /// 这次查全书（单次授权，问完或取消即失效）.
        case wholeOnce
        /// 本书总是查全书（按书持久保存，随时可收回）.
        case whole

        var isWhole: Bool { self == .whole || self == .wholeOnce }
    }

    struct Source: Codable, Equatable, Sendable {
        let section: UInt32
        let sentence: UInt32
        /// 第 13 页, worked out when the answer came.
        let page: Int?
        /// 问全书 only: past where the reader is, 没读到.
        var later: Bool? = nil
        var evidenceID: String? = nil
        var startSentence: UInt32? = nil
        var startOffset: UInt32? = nil
        var endSentence: UInt32? = nil
        var endOffset: UInt32? = nil
        var sectionLabel: String? = nil
        var quoteText: String? = nil
        var bookID: String? = nil
        var bookTitle: String? = nil
        var markID: String? = nil
        var noteText: String? = nil

        nonisolated var textSpan: TextSpan? {
            guard let s0 = startSentence, let o0 = startOffset, let s1 = endSentence, let o1 = endOffset else { return nil }
            return TextSpan(
                section: section,
                start: TextPoint(sentence: s0, offset: o0),
                end: TextPoint(sentence: s1, offset: o1)
            )
        }
    }

    struct SentExcerpt: Codable, Equatable, Sendable, Identifiable {
        var id: Int { index }
        let index: Int
        let section: UInt32
        let sentence: UInt32
        let page: Int?
        let chapter: String?
        let text: String
        var later: Bool? = nil
        var markID: String? = nil
        var noteText: String? = nil
    }

    struct ContextInfo: Codable, Equatable, Sendable {
        let scope: String
        let queryKind: String
        let excerptCount: Int
        let excerptChars: Int
        let quoteChars: Int
        let historyTurns: Int
        let hasGlobalPrompt: Bool
        let inputTokens: Int
        let cachedTokens: Int
        let outputTokens: Int
        let estimated: Bool
        let excerpts: [SentExcerpt]
        var coveredRanges: String? = nil
        var toolCallsUsed: Int? = nil
        var coverageNote: String? = nil
        var strictTextOnly: Bool? = nil
        var noteCount: Int? = nil

        var totalInputTokens: Int { inputTokens + cachedTokens }
    }

    struct Answer: Codable, Equatable {
        /// With `[e1]` (or legacy `[n]`) where it leans on verified evidence.
        let text: String
        let sources: [Int: Source]
        let label: String
        /// Two questions to ask next, under the answer.
        var next: [String]? = nil
        /// Transparent snapshot of what context and tokens were used for this answer.
        var context: ContextInfo? = nil
        /// True when ReadOnly turn encountered missing/future evidence and offers one-shot whole-book retry.
        var offerWholeOnce: Bool? = nil
        var coverageNote: String? = nil
        var strictTextOnly: Bool? = nil
    }

    nonisolated struct ReferencedBook: Codable, Equatable, Hashable, Sendable, Identifiable {
        let id: String
        let title: String
        let author: String?
        let coverPath: String?
        let progress: Double
        let finished: Bool

        init(summary: BookSummary) {
            self.id = summary.id
            self.title = summary.title
            self.author = summary.authors.first
            self.coverPath = summary.coverPath
            self.progress = summary.progress
            self.finished = summary.status == .finished || summary.progress >= 0.995
        }

        init(id: String, title: String, author: String? = nil, coverPath: String? = nil, progress: Double = 0, finished: Bool = false) {
            self.id = id
            self.title = title
            self.author = author
            self.coverPath = coverPath
            self.progress = progress
            self.finished = finished
        }
    }

    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        /// Optional compact display label for long custom prompts (e.g. short title).
        var displayQuestion: String? = nil
        let quote: String?
        let scope: Scope
        let anchor: CompanionAnchor?
        let askedAt: Position
        var action: CompanionCommand.Action? = nil
        var referencedBooks: [ReferencedBook] = []
        var turnID: String? = nil
        var attemptID: String = UUID().uuidString
        var streaming: String? = nil
        var thinking: Bool = false
        /// Real-time tool status ("正在翻阅已读段落…", "正在阅读第 2 节…"), nil when no tool is running.
        var toolStatus: String? = nil
        var answer: Answer?
        var failed: String?
        var modelUnavailable: Bool = false
        var incomplete: Bool = false
        var strictTextOnly: Bool = false
        var collapsedWhole: Bool = false
        var savedMarkID: String? = nil
    }

    static let cloudDisclosedKey = "companion.cloudDisclosed.v1"

    var scope = Scope.read
    private(set) var turns: [Turn] = []
    /// The source being highlighted on the page.
    var shown: Source?
    /// Verified evidence currently previewed in the panel/sheet before clicking "到原文".
    var previewingSource: Source?
    /// Live coverage summary from Rust core for scope display & legacy breakpoint confirmation.
    private(set) var coverageSummary: ReadCoverageSummary?
    /// Strict text-only requirement ("只据原文"), independent of scope and inherited by follow-ups.
    private(set) var strictTextOnly: Bool = false
    /// Whether 书伴 is allowed to read/search this reader's highlights and written thoughts.
    private(set) var includeNotes: Bool = CompanionPrompts.includeNotes

    @ObservationIgnored weak var host: (any CompanionHost)?
    /// Back-compatible accessor for e-book `ReaderModel` callers and tests.
    var model: ReaderModel? {
        get { host as? ReaderModel }
        set { host = newValue }
    }
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var activeAttemptID: String?
    @ObservationIgnored private var activeTurnID: String?
    @ObservationIgnored var customTransport: Companion.ChatTurnTransport?

    var busy: Bool {
        turns.last.map { $0.answer == nil && $0.failed == nil && !$0.incomplete } ?? false
    }

    static var currentUILang: String {
        let tag = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        if tag.hasPrefix("en") { return "en" }
        if AppLanguage.isTraditional(tag: tag) { return "zh-Hant" }
        return "zh"
    }

    var needsCloudDisclosure: Bool {
        CompanionConfig.current.provider.isPaidCloud && !UserDefaults.standard.bool(forKey: Self.cloudDisclosedKey)
    }

    func markCloudDisclosed() {
        UserDefaults.standard.set(true, forKey: Self.cloudDisclosedKey)
    }

    /// Loads the saved scope at open. The companion panel requests coverage when shown.
    func loadBookState() {
        includeNotes = CompanionPrompts.includeNotes
        guard let host else { return }
        if host.companionMediaContext != nil {
            scope = .read
            return
        }
        let whole = (try? host.core.companionWholeBook(bookId: host.bookID)) ?? false
        scope = whole ? .whole : .read
    }

    func refreshIncludeNotes() {
        includeNotes = CompanionPrompts.includeNotes
    }

    func setIncludeNotes(_ enabled: Bool) {
        CompanionPrompts.includeNotes = enabled
        includeNotes = enabled
    }

    @ObservationIgnored private var coverageRefreshEpoch = 0
    @ObservationIgnored private var coverageRefreshTask: Task<Void, Never>?

    func refreshCoverageSummary() {
        guard let host, host.companionMediaContext == nil else {
            coverageSummary = nil
            return
        }
        coverageRefreshEpoch &+= 1
        let epoch = coverageRefreshEpoch
        coverageRefreshTask?.cancel()
        let core = host.core
        let bookID = host.bookID
        let lang = Self.currentUILang
        coverageRefreshTask = Task { [weak self] in
            let summary = await Self.loadCoverageSummary(core, bookID: bookID, lang: lang)
            guard let self, !Task.isCancelled, self.coverageRefreshEpoch == epoch else { return }
            self.coverageRefreshTask = nil
            self.coverageSummary = summary
        }
    }

    @concurrent nonisolated private static func loadCoverageSummary(
        _ core: YuyueCore,
        bookID: String,
        lang: String
    ) async -> ReadCoverageSummary? {
        try? core.readCoverageSummary(bookId: bookID, uiLang: lang)
    }

    private func applyCoverageSummary(_ summary: ReadCoverageSummary) {
        coverageRefreshEpoch &+= 1
        coverageRefreshTask?.cancel()
        coverageRefreshTask = nil
        coverageSummary = summary
    }

    /// Applies a user scope change from the scope menu or slash command (`/read`, `/whole`).
    func selectScope(_ newScope: Scope) {
        let wasWhole = scope.isWhole
        scope = newScope
        guard let host, host.companionMediaContext == nil else { return }
        switch newScope {
        case .whole:
            try? host.core.setCompanionWholeBook(bookId: host.bookID, whole: true)
            refreshCoverageSummary()
        case .read:
            try? host.core.setCompanionWholeBook(bookId: host.bookID, whole: false)
            if wasWhole {
                // Narrowing scope cancels any running request immediately and marks prior whole replies.
                if busy { stop() }
                for i in turns.indices where turns[i].scope.isWhole {
                    turns[i].collapsedWhole = true
                }
            }
            refreshCoverageSummary()
        case .wholeOnce:
            // Transient one-shot authorization: stays in memory for the next attempt only.
            break
        }
    }

    func confirmLegacyReadUpTo() {
        guard let host, let bp = coverageSummary?.legacyBreakpoint else { return }
        if let updated = try? host.core.confirmReadUpTo(bookId: host.bookID, position: bp, uiLang: Self.currentUILang) {
            applyCoverageSummary(updated)
        }
    }

    func setReadCoverage(_ spans: [TextSpan]) {
        guard let host else { return }
        if busy { stop() }
        host.discardPendingReadSpans()
        if let updated = try? host.core.setReadCoverage(bookId: host.bookID, spans: spans, uiLang: Self.currentUILang) {
            applyCoverageSummary(updated)
        }
    }

    func clearReadCoverage() {
        guard let host else { return }
        if busy { stop() }
        host.discardPendingReadSpans()
        if let updated = try? host.core.clearReadCoverage(bookId: host.bookID, uiLang: Self.currentUILang) {
            applyCoverageSummary(updated)
        }
    }

    /// Cancels the active turn immediately, invalidates core cursors, and marks partial output incomplete.
    func stop() {
        asking?.cancel()
        asking = nil
        activeAttemptID = nil
        if let tid = activeTurnID {
            activeTurnID = nil
            try? host?.core.companionCancelTurn(turnId: tid)
        }
        if let idx = turns.indices.last, turns[idx].answer == nil && turns[idx].failed == nil && !turns[idx].incomplete {
            turns[idx].incomplete = true
            turns[idx].thinking = false
            turns[idx].toolStatus = nil
            if let partial = turns[idx].streaming, !partial.isEmpty {
                turns[idx].streaming = partial
            } else {
                turns[idx].streaming = nil
            }
        }
        // One-shot whole-book authorization expires immediately on cancel.
        if scope == .wholeOnce {
            let persistent = (try? host?.core.companionWholeBook(bookId: host?.bookID ?? "")) ?? false
            scope = persistent ? .whole : .read
        }
    }

    func clear() {
        _ = clearWithUndo()
    }

    /// Clears the conversation and returns a snapshot of the removed turns so the UI can offer Undo.
    @discardableResult
    func clearWithUndo() -> [Turn] {
        stop()
        let snapshot = turns
        turns = []
        shown = nil
        previewingSource = nil
        strictTextOnly = false
        host?.clearCompanionSourceHighlight()
        return snapshot
    }

    /// Restores a previously cleared conversation snapshot.
    func restore(turns snapshot: [Turn]) {
        guard !snapshot.isEmpty else { return }
        stop()
        turns = snapshot
    }

    /// Retries a failed or stopped turn with the same question/selection under the intersection
    /// of current authorization and original authorization (never expanding scope silently).
    func retry(turnID: UUID) {
        guard let turn = turns.first(where: { $0.id == turnID }), !busy else { return }
        let safeScope: Scope = (self.scope.isWhole && turn.scope.isWhole) ? self.scope : .read
        ask(
            turn.question,
            quote: turn.quote,
            scope: safeScope,
            anchor: turn.anchor,
            action: turn.action,
            displayQuestion: turn.displayQuestion,
            retryOfTurnID: turn.turnID,
            referencedBooks: turn.referencedBooks,
            readingPosition: turn.action == .recap ? turn.askedAt : nil
        )
    }

    /// Explicitly resolves concurrent cross-device coverage calibration branches (spec §2).
    func mergeCoverageBranches(mode: String, preferredGeneration: String? = nil) {
        guard let host else { return }
        stop()
        host.discardPendingReadSpans()
        if let summary = try? host.core.mergeReadCoverageBranches(
            bookId: host.bookID,
            mode: mode,
            preferredGeneration: preferredGeneration,
            uiLang: Self.currentUILang
        ) {
            applyCoverageSummary(summary)
        }
    }

    /// Replays audio from the cited source sentence without widening read coverage ("回听这一句").
    func replaySourceAudio(_ source: Source) {
        jumpToSource(source)
        host?.playFromCompanionSource(Position(section: source.section, sentence: source.sentence))
    }

    /// Asks, in `scope` (the current one when nil). Words chosen on the page go along as `quote`.
    /// When `referencedBooks` includes books beyond the currently open book, runs a multi-book
    /// comparative session backed by `YuyueCore`'s isolated per-book research engine.
    func ask(
        _ question: String,
        quote: String? = nil,
        scope: Scope? = nil,
        anchor: CompanionAnchor? = nil,
        action: CompanionCommand.Action? = nil,
        displayQuestion: String? = nil,
        retryOfTurnID: String? = nil,
        referencedBooks: [ReferencedBook] = [],
        readingPosition: Position? = nil
    ) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let host, !busy else { return }
        let isResume = action == .recap && quote == nil && !referencedBooks.contains { $0.id != host.bookID }
        let effectiveScope = isResume ? Scope.read : (scope ?? self.scope)
        // One-shot authorization is bound to this attempt only: restore base scope right away.
        if self.scope == .wholeOnce {
            let persistent = (try? host.core.companionWholeBook(bookId: host.bookID)) ?? false
            self.scope = persistent ? .whole : .read
        }

        let config = CompanionConfig.current
        let detail = host.companionDetail
        let here = readingPosition ?? (anchor == nil && quote == nil ? host.companionListeningPosition : nil)
            ?? host.companionCurrentPosition
            ?? (try? host.core.progress(bookId: host.bookID))?.position
            ?? Position(section: detail?.start ?? 0, sentence: 0)
        let resolvedAnchor = quote != nil ? (anchor ?? host.companionAnchor) : nil
        let cleanDisplay = displayQuestion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attemptID = UUID().uuidString

        turns.append(Turn(
            question: q,
            displayQuestion: (cleanDisplay?.isEmpty == false && cleanDisplay != q) ? cleanDisplay : nil,
            quote: quote,
            scope: effectiveScope,
            anchor: resolvedAnchor,
            askedAt: here,
            action: action,
            referencedBooks: referencedBooks,
            turnID: retryOfTurnID,
            attemptID: attemptID
        ))
        let index = turns.count - 1

        guard config.isReady || customTransport != nil else {
            // Keep question & selection intact so user can configure and retry directly.
            turns[index].failed = if config.isUnconfiguredFallback {
                #if os(macOS)
                String(localized: "尚未配置 AI 模型，请先前往「设置 · 书伴」添加服务商")
                #else
                String(localized: "尚未配置 AI 模型，请先前往「我的 › 书伴」添加服务商")
                #endif
            } else if config.provider == .apple {
                Companion.appleAvailability ?? CompanionError.notReady.errorDescription
            } else {
                CompanionError.notReady.errorDescription
            }
            return
        }

        if config.provider.isPaidCloud {
            markCloudDisclosed()
        }

        activeAttemptID = attemptID
        let core = host.core
        let book = host.bookID
        let uiLang = Self.currentUILang
        let globalPrompt = CompanionPrompts.globalPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let priorSummaries = Self.buildPriorSummaries(from: Array(turns.prefix(index)))
        let inheritedStrict = strictTextOnly
        let transport = customTransport
        let isMultiBook = referencedBooks.contains(where: { $0.id != book })
        let mediaSnapshot = host.companionMediaContext?()
        let recentMediaHistory: [(q: String, a: String)] = turns.prefix(index).suffix(6).compactMap { t in
            guard let ans = t.answer?.text, !ans.isEmpty else { return nil }
            return (t.question, ans)
        }

        asking = Task { [weak self, weak host] in
            await host?.flushReadCoverageAsync()
            guard let self, let host, !Task.isCancelled, self.activeAttemptID == attemptID else { return }

            let selectionSpan: TextSpan? = resolvedAnchor.map {
                TextSpan(section: $0.section, start: $0.start, end: $0.end)
            }
            let actionTag: String? = action.flatMap(Self.actionTag)
            let initialCap = Companion.CapabilityStore.capability(for: config)

            do {
                let outcome: Answer
                if isMultiBook {
                    outcome = try await Self.executeMultiBookTurn(
                        core: core,
                        config: config,
                        currentBookID: book,
                        referencedBooks: referencedBooks,
                        question: q,
                        quote: quote,
                        effectiveScope: effectiveScope,
                        initialCapability: initialCap,
                        uiLang: uiLang,
                        globalPrompt: globalPrompt.isEmpty ? nil : globalPrompt,
                        estimatePage: { sec, sent in host.estimatedPage(section: sec, sentence: sent) },
                        here: here,
                        transport: transport,
                        onToolStatus: { [weak self] label in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                                self.turns[index].toolStatus = label
                            }
                        },
                        onStream: { [weak self] raw in
                            let (preview, isThinking) = Self.streamingPreview(from: raw)
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID,
                                      self.turns.indices.contains(index),
                                      self.turns[index].answer == nil, !self.turns[index].incomplete
                                else { return }
                                self.turns[index].thinking = isThinking
                                if !preview.isEmpty {
                                    self.turns[index].toolStatus = nil
                                    self.turns[index].streaming = preview
                                }
                            }
                        }
                    )
                } else if let media = mediaSnapshot {
                    outcome = try await Self.executeMediaTurn(
                        config: config,
                        mediaTitle: media.title,
                        transcriptWindow: media.window,
                        question: q,
                        quote: quote,
                        priorHistory: recentMediaHistory,
                        globalPrompt: globalPrompt.isEmpty ? nil : globalPrompt,
                        onStream: { [weak self] raw in
                            let (preview, isThinking) = Self.streamingPreview(from: raw)
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID,
                                      self.turns.indices.contains(index),
                                      self.turns[index].answer == nil, !self.turns[index].incomplete
                                else { return }
                                self.turns[index].thinking = isThinking
                                if !preview.isEmpty {
                                    self.turns[index].toolStatus = nil
                                    self.turns[index].streaming = preview
                                }
                            }
                        }
                    )
                } else {
                    let makeRequest: (CompanionCapability) -> CompanionTurnRequest = { cap in
                        CompanionTurnRequest(
                            bookId: book,
                            attemptId: attemptID,
                            question: q,
                            actionKind: actionTag,
                            scope: Self.coreScope(effectiveScope),
                            capability: cap,
                            selectionSpan: selectionSpan,
                            selectionText: quote,
                            anchor: here,
                            strictTextOnlyInherited: inheritedStrict,
                            priorTurns: priorSummaries,
                            uiLang: uiLang,
                            globalPrompt: globalPrompt.isEmpty ? nil : globalPrompt,
                            contextCharBudget: config.provider.group == .local ? 1600 : nil,
                            isCloudModel: config.provider.isPaidCloud,
                            retryOfTurnId: retryOfTurnID,
                            anchorMarkId: resolvedAnchor?.markID,
                            includeNotes: CompanionPrompts.includeNotes
                        )
                    }
                    outcome = try await Self.executeTurn(
                        core: core,
                        config: config,
                        makeRequest: makeRequest,
                        initialCapability: initialCap,
                        detail: detail,
                        estimatePage: { sec, sent in host.estimatedPage(section: sec, sentence: sent) },
                        here: here,
                        transport: transport,
                        onPlan: { [weak self] plan in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                                self.activeTurnID = plan.turnId
                                self.turns[index].turnID = plan.turnId
                                self.turns[index].strictTextOnly = plan.strictTextOnly
                                self.strictTextOnly = plan.strictTextOnly
                                self.refreshCoverageSummary()
                            }
                        },
                        onToolStatus: { [weak self] label in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                                self.turns[index].toolStatus = label
                            }
                        },
                        onStream: { [weak self] raw in
                            let (preview, isThinking) = Self.streamingPreview(from: raw)
                            Task { @MainActor [weak self] in
                                guard let self, self.activeAttemptID == attemptID,
                                      self.turns.indices.contains(index),
                                      self.turns[index].answer == nil, !self.turns[index].incomplete
                                else { return }
                                self.turns[index].thinking = isThinking
                                if !preview.isEmpty {
                                    self.turns[index].toolStatus = nil
                                    self.turns[index].streaming = preview
                                }
                            }
                        }
                    )
                }
                guard !Task.isCancelled, self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                self.activeTurnID = nil
                self.activeAttemptID = nil
                self.turns[index].streaming = nil
                self.turns[index].thinking = false
                self.turns[index].toolStatus = nil
                self.turns[index].answer = outcome
                self.refreshCoverageSummary()
            } catch is CancellationError {
                // A local stop has already handled its partial reply. Only the still-current
                // attempt can receive a cancellation from a core preflight or tool.
                guard self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                self.activeAttemptID = nil
                self.activeTurnID = nil
                self.turns[index].streaming = nil
                self.turns[index].incomplete = true
                self.turns[index].thinking = false
                self.turns[index].toolStatus = nil
            } catch {
                guard !Task.isCancelled, self.activeAttemptID == attemptID, self.turns.indices.contains(index) else { return }
                if let tid = self.activeTurnID {
                    try? core.companionCancelTurn(turnId: tid)
                }
                self.activeTurnID = nil
                self.activeAttemptID = nil
                self.turns[index].streaming = nil
                self.turns[index].thinking = false
                self.turns[index].toolStatus = nil
                self.turns[index].failed = Companion.message(for: error)
                if case CompanionError.modelUnavailable = error {
                    self.turns[index].modelUnavailable = true
                }
            }
        }
    }

    /// Direct transcript-grounded turn for Podcasts and unpaired live-ASR Audiobooks while
    /// preserving the exact `BookCompanion` turn model, streaming preview, Markdown, copy & thought save.
    private static func executeMediaTurn(
        config: CompanionConfig,
        mediaTitle: String,
        transcriptWindow: String,
        question: String,
        quote: String?,
        priorHistory: [(q: String, a: String)],
        globalPrompt: String?,
        onStream: (@Sendable (String) -> Void)?
    ) async throws -> Answer {
        var system = """
        你是语阅（Yuyue）的听读伴侣「书伴」。用户正在一边收听一边阅读《\(mediaTitle)》。
        回答要求：紧扣提供的原文/逐字稿语境，语言精炼、清晰、有洞见，不编造未出现的内容，使用\(Companion.replyLanguage)作答。
        """
        if let globalPrompt, !globalPrompt.isEmpty {
            system += "\n\n【用户全局提示词】\n\(globalPrompt)"
        }
        var prompt = ""
        if !transcriptWindow.isEmpty {
            prompt += "【当前收听上下文】\n\(transcriptWindow)\n\n"
        }
        if !priorHistory.isEmpty {
            prompt += "【近期对话记录】\n"
            for item in priorHistory {
                prompt += "读者：\(item.q)\n书伴：\(item.a)\n"
            }
            prompt += "\n"
        }
        if let quote, !quote.isEmpty {
            prompt += "【用户选中片段】\n「\(quote)」\n\n"
        }
        prompt += "【用户问题】\n\(question)"
        let final = try await Companion.answer(
            config,
            system: system,
            prompt: prompt,
            maxTokens: 1024,
            source: .other,
            onStream: onStream
        )
        return Answer(text: final, sources: [:], label: config.label)
    }

    /// Reusable, deterministic turn execution loop shared by runtime UI and fake-provider tests.
    static func executeTurn(
        core: YuyueCore,
        config: CompanionConfig,
        makeRequest: (CompanionCapability) -> CompanionTurnRequest,
        initialCapability: CompanionCapability,
        detail: BookDetail?,
        estimatePage: (UInt32, Int) -> Int?,
        here: Position,
        transport: Companion.ChatTurnTransport?,
        onPlan: (@Sendable (CompanionTurnPlan) -> Void)? = nil,
        onToolStatus: (@Sendable (String?) -> Void)? = nil,
        onStream: (@Sendable (String) -> Void)? = nil
    ) async throws -> Answer {
        var capability = initialCapability
        var downgradedOnce = false

        while true {
            let request = makeRequest(capability)
            let usageSource: CompanionUsage.Source = request.actionKind == "recap" ? .recap : .companion
            let plan = try core.companionBeginTurn(request: request)
            onPlan?(plan)

            // Short clarification without spending a model call when "here" has no selection/anchor.
            if plan.route == .needClarification {
                let text = plan.clarificationPrompt ?? String(localized: "请先划选想问的句子，或直接说出词句、人名。")
                _ = try? core.companionFinishTurn(turnId: plan.turnId)
                return Answer(
                    text: text,
                    sources: [:],
                    label: config.label,
                    next: nil,
                    context: ContextInfo(
                        scope: plan.scopeLabel,
                        queryKind: "clarify",
                        excerptCount: 0,
                        excerptChars: 0,
                        quoteChars: 0,
                        historyTurns: plan.historyMessages.count / 2,
                        hasGlobalPrompt: false,
                        inputTokens: 0,
                        cachedTokens: 0,
                        outputTokens: 0,
                        estimated: false,
                        excerpts: [],
                        coveredRanges: plan.coveredRangesSummary,
                        toolCallsUsed: 0,
                        coverageNote: plan.coverageNote,
                        strictTextOnly: plan.strictTextOnly
                    ),
                    offerWholeOnce: false,
                    coverageNote: plan.coverageNote,
                    strictTextOnly: plan.strictTextOnly
                )
            }

            var messages: [CompanionChatMessage] = [
                CompanionChatMessage(role: .system, content: plan.systemPrompt)
            ]
            for h in plan.historyMessages {
                messages.append(CompanionChatMessage(role: h.role == "assistant" ? .assistant : .user, content: h.content))
            }
            messages.append(CompanionChatMessage(role: .user, content: plan.userPrompt))

            var totalIn = 0
            var totalOut = 0
            var totalCached = 0
            var anyEstimated = false
            var finalRawText = ""
            var didDowngrade = false

            do {
                let maxRounds = plan.tools.isEmpty ? 1 : Int(max(1, plan.maxToolRounds)) + 1
                // Spec §4.5 & §6: Buffer paragraphs for fact-checking or hold spoiler-guard turns.
                let filteredStream: (@Sendable (String) -> Void)? = {
                    guard let onStream else { return nil }
                    switch plan.presentationMode {
                    case .streamDirect:
                        return { partial in
                            if (try? core.companionPreflightTurn(turnId: plan.turnId, consumeGeneration: false).allowed) == true {
                                onStream(partial)
                            }
                        }
                    case .conservativeSpoilerGuard:
                        return nil
                    case .bufferedFactCheck:
                        let tid = plan.turnId
                        return { @Sendable partial in
                            // Release only completed paragraphs after verifying live citations & fingerprints.
                            if let range = partial.range(of: "\n\n", options: .backwards) {
                                let completed = String(partial[..<range.upperBound])
                                if let check = try? core.companionValidateSegment(turnId: tid, segmentText: completed),
                                   !check.hasInvalidCitation {
                                    onStream(check.safeText)
                                }
                            }
                        }
                    }
                }()

                for round in 0 ..< maxRounds {
                    try Task.checkCancellation()
                    let preflight = try core.companionPreflightTurn(turnId: plan.turnId, consumeGeneration: true)
                    guard preflight.allowed else {
                        if preflight.reason == "generation_limit_reached" { break }
                        throw CancellationError()
                    }
                    let isFinalForcedRound = !plan.tools.isEmpty && round == maxRounds - 1
                    let roundTools = isFinalForcedRound ? [] : plan.tools
                    let streamHandler: (@Sendable (String) -> Void)? = roundTools.isEmpty ? filteredStream : { @Sendable partial in
                        if !partial.isEmpty { filteredStream?(partial) }
                    }

                    let step = try await Companion.chatTurn(
                        config,
                        messages: messages,
                        tools: roundTools,
                        maxTokens: Int(plan.maxOutputTokens),
                        source: usageSource,
                        idleTimeoutMs: plan.idleTimeoutMs,
                        totalTimeoutMs: plan.totalTimeoutMs,
                        transport: transport,
                        onStream: streamHandler
                    )
                    totalIn += step.inputTokens
                    totalOut += step.outputTokens
                    totalCached += step.cachedTokens
                    if step.estimated { anyEstimated = true }

                    if step.toolCalls.isEmpty || isFinalForcedRound {
                        finalRawText = step.text
                        break
                    }

                    // Record assistant tool-call turn and execute each tool call serially in Rust core.
                    messages.append(CompanionChatMessage(role: .assistant, content: step.text, toolCalls: step.toolCalls))
                    var budgetExhausted = false
                    var protocolError = false
                    for call in step.toolCalls {
                        try Task.checkCancellation()
                        let toolRes = try core.companionRunTool(
                            turnId: plan.turnId,
                            callId: call.callID,
                            toolName: call.name,
                            argsJson: call.argumentsJSON
                        )
                        if !toolRes.statusLabel.isEmpty {
                            onToolStatus?(toolRes.statusLabel)
                        }
                        if toolRes.status == .cancelled {
                            throw CancellationError()
                        }
                        if toolRes.status == .protocolError {
                            protocolError = true
                            break
                        }
                        if toolRes.budgetExhausted {
                            budgetExhausted = true
                        }
                        messages.append(CompanionChatMessage(
                            role: .tool,
                            content: toolRes.resultJson,
                            toolCallID: call.callID,
                            toolName: call.name
                        ))
                    }
                    onToolStatus?(nil)
                    if protocolError || budgetExhausted {
                        // Force final answering turn with no tools (if preflight budget still allows).
                        let finalPf = try core.companionPreflightTurn(turnId: plan.turnId, consumeGeneration: true)
                        guard finalPf.allowed else { break }
                        let finalStep = try await Companion.chatTurn(
                            config,
                            messages: messages,
                            tools: [],
                            maxTokens: Int(plan.maxOutputTokens),
                            source: usageSource,
                            idleTimeoutMs: plan.idleTimeoutMs,
                            totalTimeoutMs: plan.totalTimeoutMs,
                            transport: transport,
                            onStream: filteredStream
                        )
                        totalIn += finalStep.inputTokens
                        totalOut += finalStep.outputTokens
                        totalCached += finalStep.cachedTokens
                        if finalStep.estimated { anyEstimated = true }
                        finalRawText = finalStep.text
                        break
                    }
                }
            } catch CompanionError.toolsUnsupported where !downgradedOnce && capability == .toolCalling {
                // Endpoint explicitly rejected tool protocol (HTTP 501): persist and downgrade ONCE to plain text.
                Companion.CapabilityStore.markUnsupported(for: config)
                try? core.companionCancelTurn(turnId: plan.turnId)
                capability = .plainText
                downgradedOnce = true
                didDowngrade = true
            } catch CompanionError.status(let code, _)
                where (code == 400 || code == 422) && !plan.tools.isEmpty && !downgradedOnce && capability == .toolCalling
                    && !messages.contains(where: { $0.role == .tool })
            {
                // Round-1 400/422 with tools attached: retry once without tools for this turn without guessing error wording or persisting.
                try? core.companionCancelTurn(turnId: plan.turnId)
                capability = .plainText
                downgradedOnce = true
                didDowngrade = true
            } catch {
                try? core.companionCancelTurn(turnId: plan.turnId)
                throw error
            }

            if didDowngrade { continue }

            // Validate citations locally against this turn's live-verified evidence registry.
            var validated = try core.companionValidateAnswer(turnId: plan.turnId, rawAnswer: finalRawText)
            if validated.needsRepair, let repairPrompt = validated.repairPrompt, !Task.isCancelled {
                let repairPf = try core.companionPreflightTurn(turnId: plan.turnId, consumeGeneration: true)
                if repairPf.allowed {
                    messages.append(CompanionChatMessage(role: .assistant, content: finalRawText))
                    messages.append(CompanionChatMessage(role: .user, content: repairPrompt))
                    if let repaired = try? await Companion.chatTurn(
                        config,
                        messages: messages,
                        tools: [],
                        maxTokens: Int(plan.maxOutputTokens),
                        source: usageSource,
                        idleTimeoutMs: plan.idleTimeoutMs,
                        totalTimeoutMs: plan.totalTimeoutMs,
                        transport: transport,
                        onStream: nil
                    ) {
                        totalIn += repaired.inputTokens
                        totalOut += repaired.outputTokens
                        totalCached += repaired.cachedTokens
                        if repaired.estimated { anyEstimated = true }
                        validated = try core.companionValidateAnswer(turnId: plan.turnId, rawAnswer: repaired.text)
                    }
                }
            }

            let report = try core.companionFinishTurn(turnId: plan.turnId)
            let isWhole = plan.effectiveScope != .readOnly

            var sourcesMap: [Int: Source] = [:]
            for ev in validated.citedEvidence {
                guard let idx = Self.evidenceNumber(from: ev.evidenceId) else { continue }
                let later = isWhole && (ev.span.section, ev.span.start.sentence) > (here.section, here.sentence)
                sourcesMap[idx] = Source(
                    section: ev.span.section,
                    sentence: ev.span.start.sentence,
                    page: estimatePage(ev.span.section, Int(ev.span.start.sentence)),
                    later: later ? true : nil,
                    evidenceID: ev.evidenceId,
                    startSentence: ev.span.start.sentence,
                    startOffset: ev.span.start.offset,
                    endSentence: ev.span.end.sentence,
                    endOffset: ev.span.end.offset,
                    sectionLabel: ev.sectionLabel,
                    quoteText: ev.text,
                    markID: ev.markId,
                    noteText: ev.noteText
                )
            }

            let sentExcerpts: [SentExcerpt] = report.evidence.enumerated().map { idx, ev in
                let later = isWhole && (ev.span.section, ev.span.start.sentence) > (here.section, here.sentence)
                return SentExcerpt(
                    index: idx + 1,
                    section: ev.span.section,
                    sentence: ev.span.start.sentence,
                    page: estimatePage(ev.span.section, Int(ev.span.start.sentence)),
                    chapter: ev.sectionLabel,
                    text: ev.text,
                    later: later ? true : nil,
                    markID: ev.markId,
                    noteText: ev.noteText
                )
            }

            let noteCount = sentExcerpts.filter { !($0.noteText?.isEmpty ?? true) }.count
            let ctx = ContextInfo(
                scope: plan.scopeLabel,
                queryKind: Self.routeTag(plan.route),
                excerptCount: sentExcerpts.count,
                excerptChars: Int(report.charsRead),
                quoteChars: 0,
                historyTurns: plan.historyMessages.count / 2,
                hasGlobalPrompt: !CompanionPrompts.globalPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                inputTokens: totalIn,
                cachedTokens: totalCached,
                outputTokens: totalOut,
                estimated: anyEstimated,
                excerpts: sentExcerpts,
                coveredRanges: plan.coveredRangesSummary,
                toolCallsUsed: Int(report.toolCallsUsed),
                coverageNote: report.coverageNote,
                strictTextOnly: plan.strictTextOnly,
                noteCount: noteCount > 0 ? noteCount : nil
            )

            return Answer(
                text: validated.cleanText,
                sources: sourcesMap,
                label: config.label,
                next: validated.followUps.isEmpty ? nil : validated.followUps,
                context: ctx,
                offerWholeOnce: validated.offerWholeOnce ? true : nil,
                coverageNote: report.coverageNote,
                strictTextOnly: plan.strictTextOnly
            )
        }
    }

    /// Multi-book comparative reading turn driven by `YuyueCore`'s isolated per-book research API.
    static func executeMultiBookTurn(
        core: YuyueCore,
        config: CompanionConfig,
        currentBookID: String,
        referencedBooks: [ReferencedBook],
        question: String,
        quote: String?,
        effectiveScope: Scope,
        initialCapability: CompanionCapability,
        uiLang: String,
        globalPrompt: String?,
        estimatePage: (UInt32, Int) -> Int?,
        here: Position,
        transport: Companion.ChatTurnTransport?,
        onToolStatus: (@Sendable (String?) -> Void)? = nil,
        onStream: (@Sendable (String) -> Void)? = nil
    ) async throws -> Answer {
        let specs: [ResearchBookSpec] = referencedBooks.map { ref in
            let bookScope: CompanionScope = if ref.id == currentBookID {
                Self.coreScope(effectiveScope)
            } else {
                .readOnly
            }
            return ResearchBookSpec(bookId: ref.id, scope: bookScope)
        }
        let plan = try core.companionResearchBegin(books: specs, question: question, uiLang: uiLang)

        let checkedStream: (@Sendable (String) -> Void)?
        if let onStream {
            checkedStream = { @Sendable partial in
                do {
                    try core.companionResearchPreflight(sessionId: plan.sessionId)
                    onStream(partial)
                } catch { return }
            }
        } else {
            checkedStream = nil
        }

        let searchTool = CompanionToolSpec(
            name: "search_books",
            description: "Search across all selected books within each book's authorized reading scope. Returns matching passage IDs and previews grouped by book.",
            parametersJson: #"{"type":"object","properties":{"query":{"type":"string","description":"Keywords, character name, theme, or phrase to search"}},"required":["query"]}"#
        )
        let readTool = CompanionToolSpec(
            name: "read_passage",
            description: "Read the full authorized passage text for a passageId returned by search_books. Returns a verified evidenceId (e.g. b1:e1) that can be cited.",
            parametersJson: #"{"type":"object","properties":{"passageId":{"type":"string","description":"The passageId returned by search_books"}},"required":["passageId"]}"#
        )

        var systemText = plan.systemPrompt
        if let globalPrompt, !globalPrompt.isEmpty {
            systemText += "\n\n用户附加偏好：\n" + globalPrompt
        }
        var userText = question
        if let quote, !quote.isEmpty {
            userText = "选中的原文片段：\n「\(quote)」\n\n问题：\(question)"
        }

        var capability = initialCapability
        var downgradedOnce = false
        var totalIn = 0
        var totalOut = 0
        var totalCached = 0
        var anyEstimated = false
        var toolCallsUsed = 0
        var collectedEvidences: [ResearchEvidence] = []
        var finalRawText = ""

        while true {
            var didDowngrade = false
            let useTools = capability == .toolCalling && config.provider.kind != .apple
            var messages: [CompanionChatMessage] = [
                CompanionChatMessage(role: .system, content: systemText)
            ]

            if !useTools {
                // Pre-search across selected books so plain-text / Apple Intelligence models still get real grounded excerpts.
                onToolStatus?(String(localized: "正在翻阅多本书籍…"))
                if let resp = try? core.companionResearchSearch(sessionId: plan.sessionId, query: question) {
                    var excerptBlocks: [String] = []
                    for hit in resp.mergedHits.prefix(6) {
                        if let ev = try? core.companionResearchReadPassage(sessionId: plan.sessionId, passageId: hit.passageId) {
                            if !collectedEvidences.contains(where: { $0.evidenceId == ev.evidenceId }) {
                                collectedEvidences.append(ev)
                            }
                            excerptBlocks.append("[\(ev.evidenceId)] 《\(ev.bookTitle)》· \(ev.sectionLabel)：\n\(ev.text)")
                        }
                    }
                    if !excerptBlocks.isEmpty {
                        userText = "已授权范围内检索到的原文片段：\n\n" + excerptBlocks.joined(separator: "\n\n") + "\n\n问题：\(question)"
                    }
                }
                onToolStatus?(nil)
            }
            messages.append(CompanionChatMessage(role: .user, content: userText))

            do {
                let tools = useTools ? [searchTool, readTool] : []
                let maxRounds = useTools ? 6 : 1
                for round in 0 ..< maxRounds {
                    try Task.checkCancellation()
                    try core.companionResearchPreflight(sessionId: plan.sessionId)
                    let isFinal = useTools && round == maxRounds - 1
                    let roundTools = isFinal ? [] : tools
                    let step = try await Companion.chatTurn(
                        config,
                        messages: messages,
                        tools: roundTools,
                        maxTokens: 1536,
                        source: .companion,
                        idleTimeoutMs: 45_000,
                        totalTimeoutMs: 120_000,
                        transport: transport,
                        onStream: roundTools.isEmpty ? checkedStream : nil
                    )
                    totalIn += step.inputTokens
                    totalOut += step.outputTokens
                    totalCached += step.cachedTokens
                    if step.estimated { anyEstimated = true }

                    if step.toolCalls.isEmpty || isFinal {
                        finalRawText = step.text
                        break
                    }

                    messages.append(CompanionChatMessage(role: .assistant, content: step.text, toolCalls: step.toolCalls))
                    for call in step.toolCalls {
                        try Task.checkCancellation()
                        toolCallsUsed += 1
                        let args = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
                        let resultJSON: String
                        if call.name == "search_books", let query = args["query"] as? String {
                            onToolStatus?(String(localized: "正在对照检索「\(query)」…"))
                            if let resp = try? core.companionResearchSearch(sessionId: plan.sessionId, query: query) {
                                let groupsPayload: [[String: Any]] = resp.groups.map { g in
                                    [
                                        "bookTitle": g.bookTitle,
                                        "namespace": g.namespace,
                                        "hits": g.hits.prefix(4).map { h in
                                            [
                                                "passageId": h.passageId,
                                                "sectionLabel": h.sectionLabel,
                                                "preview": h.preview,
                                            ]
                                        },
                                    ]
                                }
                                let data = (try? JSONSerialization.data(withJSONObject: ["groups": groupsPayload])) ?? Data("{}".utf8)
                                resultJSON = String(decoding: data, as: UTF8.self)
                            } else {
                                resultJSON = #"{"groups":[]}"#
                            }
                        } else if call.name == "read_passage", let pid = args["passageId"] as? String {
                            onToolStatus?(String(localized: "正在翻阅对照原文…"))
                            if let ev = try? core.companionResearchReadPassage(sessionId: plan.sessionId, passageId: pid) {
                                if !collectedEvidences.contains(where: { $0.evidenceId == ev.evidenceId }) {
                                    collectedEvidences.append(ev)
                                }
                                let payload: [String: Any] = [
                                    "evidenceId": ev.evidenceId,
                                    "bookTitle": ev.bookTitle,
                                    "sectionLabel": ev.sectionLabel,
                                    "text": ev.text,
                                ]
                                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
                                resultJSON = String(decoding: data, as: UTF8.self)
                            } else {
                                resultJSON = #"{"error":"passage_not_found"}"#
                            }
                        } else {
                            resultJSON = #"{"error":"unknown_tool"}"#
                        }
                        messages.append(CompanionChatMessage(
                            role: .tool,
                            content: resultJSON,
                            toolCallID: call.callID,
                            toolName: call.name
                        ))
                    }
                    onToolStatus?(nil)
                }
            } catch CompanionError.toolsUnsupported where !downgradedOnce && capability == .toolCalling {
                Companion.CapabilityStore.markUnsupported(for: config)
                capability = .plainText
                downgradedOnce = true
                didDowngrade = true
            } catch CompanionError.status(let code, _)
                where (code == 400 || code == 422) && useTools && !downgradedOnce && capability == .toolCalling
                    && !messages.contains(where: { $0.role == .tool })
            {
                capability = .plainText
                downgradedOnce = true
                didDowngrade = true
            }

            if !didDowngrade { break }
        }

        try core.companionResearchPreflight(sessionId: plan.sessionId)
        let (cleanedText, _) = Self.stripThinking(finalRawText)
        var rewrittenText = cleanedText
        var sourcesMap: [Int: Source] = [:]
        var nextIndex = 1
        let isWhole = effectiveScope.isWhole

        for ev in collectedEvidences {
            let token = "[\(ev.evidenceId)]"
            guard rewrittenText.contains(token) else { continue }
            let idx = nextIndex
            nextIndex += 1
            rewrittenText = rewrittenText.replacingOccurrences(of: token, with: "[\(idx)]")
            let isCurrent = ev.bookId == currentBookID
            let later = isCurrent && isWhole && (ev.span.section, ev.span.start.sentence) > (here.section, here.sentence)
            sourcesMap[idx] = Source(
                section: ev.span.section,
                sentence: ev.span.start.sentence,
                page: isCurrent ? estimatePage(ev.span.section, Int(ev.span.start.sentence)) : nil,
                later: later ? true : nil,
                evidenceID: ev.evidenceId,
                startSentence: ev.span.start.sentence,
                startOffset: ev.span.start.offset,
                endSentence: ev.span.end.sentence,
                endOffset: ev.span.end.offset,
                sectionLabel: isCurrent ? ev.sectionLabel : "《\(ev.bookTitle)》· \(ev.sectionLabel)",
                quoteText: ev.text,
                bookID: ev.bookId,
                bookTitle: ev.bookTitle
            )
        }

        let sentExcerpts: [SentExcerpt] = collectedEvidences.enumerated().map { idx, ev in
            let isCurrent = ev.bookId == currentBookID
            return SentExcerpt(
                index: idx + 1,
                section: ev.span.section,
                sentence: ev.span.start.sentence,
                page: isCurrent ? estimatePage(ev.span.section, Int(ev.span.start.sentence)) : nil,
                chapter: "《\(ev.bookTitle)》· \(ev.sectionLabel)",
                text: ev.text,
                later: nil
            )
        }

        let totalChars = collectedEvidences.reduce(0) { $0 + $1.text.count }
        let scopeSummary = String(localized: "多书对照（\(plan.books.count) 本）")
        let ctx = ContextInfo(
            scope: scopeSummary,
            queryKind: "compare",
            excerptCount: sentExcerpts.count,
            excerptChars: totalChars,
            quoteChars: quote?.count ?? 0,
            historyTurns: 0,
            hasGlobalPrompt: globalPrompt != nil,
            inputTokens: totalIn,
            cachedTokens: totalCached,
            outputTokens: totalOut,
            estimated: anyEstimated,
            excerpts: sentExcerpts,
            coveredRanges: plan.books.map { "《\($0.bookTitle)》(\($0.scopeLabel))" }.joined(separator: " · "),
            toolCallsUsed: toolCallsUsed,
            coverageNote: nil,
            strictTextOnly: false
        )

        return Answer(
            text: rewrittenText,
            sources: sourcesMap,
            label: config.label,
            next: nil,
            context: ctx,
            offerWholeOnce: nil,
            coverageNote: nil,
            strictTextOnly: false
        )
    }

    nonisolated private static func coreScope(_ scope: Scope) -> CompanionScope {
        switch scope {
        case .read: .readOnly
        case .wholeOnce: .wholeOnce
        case .whole: .wholeBook
        }
    }

    nonisolated private static func actionTag(_ action: CompanionCommand.Action) -> String? {
        switch action {
        case .recap: "recap"
        case .chapter: "chapter"
        case .characters: "characters"
        case .explain: "explain"
        case .quote: "quote"
        case .quiz: "quiz"
        case .notes: "notes"
        case .custom: "custom"
        default: nil
        }
    }

    nonisolated private static func routeTag(_ route: CompanionRoute) -> String {
        switch route {
        case .directSelection: "direct"
        case .chapterRecap: "chapter"
        case .toolLoop: "tool"
        case .plainTextGuided: "plain"
        case .needClarification: "clarify"
        }
    }

    nonisolated private static func evidenceNumber(from id: String) -> Int? {
        if id.hasPrefix("e") || id.hasPrefix("E") {
            return Int(id.dropFirst())
        }
        return Int(id)
    }

    nonisolated private static func buildPriorSummaries(from turns: [Turn]) -> [CompanionPriorTurn] {
        turns.map { t in
            let completed = (t.answer != nil) && !t.incomplete && (t.failed == nil)
            let citedSpans: [TextSpan] = t.answer?.sources.values.compactMap(\.textSpan) ?? []
            let selSpan: TextSpan? = t.anchor.map { TextSpan(section: $0.section, start: $0.start, end: $0.end) }
            return CompanionPriorTurn(
                turnId: t.turnID ?? t.id.uuidString,
                scopeIsWhole: t.scope.isWhole,
                completed: completed,
                strictTextOnly: t.strictTextOnly,
                question: t.question,
                answer: t.answer?.text ?? "",
                selectionText: t.quote,
                selectionSpan: selSpan,
                citedSpans: citedSpans
            )
        }
    }

    /// Preview verified evidence first; user clicks "到原文" (`jumpToSource`) to jump without advancing coverage.
    func preview(_ source: Source) {
        previewingSource = source
    }

    /// Jumps to a verified source span without pushing read coverage forward and saves return spot.
    func jumpToSource(_ source: Source) {
        if let bookID = source.bookID, let currentID = host?.bookID, bookID != currentID {
            previewingSource = source
            return
        }
        shown = source
        let position = Position(section: source.section, sentence: source.sentence)
        host?.jumpToCompanionSource(position, span: source.textSpan)
    }

    /// 出处: opens preview if full quote text is available (or if the source is from another book), otherwise jumps directly.
    func show(_ source: Source) {
        if let bookID = source.bookID, let currentID = host?.bookID, bookID != currentID {
            previewingSource = source
            return
        }
        if let q = source.quoteText, !q.isEmpty {
            previewingSource = source
        } else {
            jumpToSource(source)
        }
    }

    nonisolated struct MessagePick: Hashable, Sendable {
        enum Role: Hashable, Sendable { case question, answer }
        let turnID: UUID
        let role: Role
    }

    /// Combines user-selected questions and/or Companion answers into one clean thought note.
    nonisolated static func composedThought(from turns: [Turn], picks: Set<MessagePick>) -> String {
        guard !picks.isEmpty else { return "" }
        let hasQuestions = turns.contains { picks.contains(MessagePick(turnID: $0.id, role: .question)) && !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasAnswers = turns.contains { t in
            guard picks.contains(MessagePick(turnID: t.id, role: .answer)), let a = t.answer else { return false }
            return !noteText(from: a.text).isEmpty
        }
        let labelBoth = hasQuestions && hasAnswers
        var blocks: [String] = []
        for turn in turns {
            var lines: [String] = []
            if picks.contains(MessagePick(turnID: turn.id, role: .question)) {
                let q = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
                if !q.isEmpty {
                    lines.append(labelBoth ? String(localized: "问：\(q)") : q)
                }
            }
            if picks.contains(MessagePick(turnID: turn.id, role: .answer)), let answer = turn.answer {
                let a = noteText(from: answer.text)
                if !a.isEmpty {
                    lines.append(labelBoth ? String(localized: "答：\(a)") : a)
                }
            }
            if !lines.isEmpty {
                blocks.append(lines.joined(separator: "\n"))
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    /// Saves a completed answer onto the anchor highlight (or the cited / current sentence) as a thought.
    func saveThought(for turnID: UUID) {
        guard let index = turns.firstIndex(where: { $0.id == turnID }),
              let answer = turns[index].answer,
              let host else { return }
        if let savedID = turns[index].savedMarkID,
           let existing = host.marks.first(where: { $0.id == savedID }) {
            host.goToMark(existing)
            return
        }
        let clean = Self.noteText(from: answer.text)
        guard !clean.isEmpty else { return }
        let turn = turns[index]
        let firstCited = answer.sources.keys.sorted().first.flatMap { answer.sources[$0] }
        persistThought(
            clean,
            anchor: turn.anchor,
            fallbackSource: firstCited,
            askedAt: turn.askedAt,
            markTurnIDs: [turnID],
            merged: false
        )
    }

    /// Merges any chosen combination of user questions and Companion replies into a single thought note.
    @discardableResult
    func saveThought(picks: Set<MessagePick>) -> Bool {
        let clean = Self.composedThought(from: turns, picks: picks)
        guard !clean.isEmpty else { return false }
        let pickedTurns = turns.filter {
            picks.contains(MessagePick(turnID: $0.id, role: .question))
                || picks.contains(MessagePick(turnID: $0.id, role: .answer))
        }
        guard let firstTurn = pickedTurns.first else { return false }
        let anchor = pickedTurns.compactMap(\.anchor).first(where: { $0.markID != nil })
            ?? pickedTurns.compactMap(\.anchor).first
        let firstCited = pickedTurns.compactMap { turn -> Source? in
            guard let answer = turn.answer else { return nil }
            return answer.sources.keys.sorted().first.flatMap { answer.sources[$0] }
        }.first
        let answerTurnIDs = pickedTurns.compactMap { t -> UUID? in
            picks.contains(MessagePick(turnID: t.id, role: .answer)) ? t.id : nil
        }
        return persistThought(
            clean,
            anchor: anchor,
            fallbackSource: firstCited,
            askedAt: firstTurn.askedAt,
            markTurnIDs: answerTurnIDs,
            merged: picks.count > 1
        )
    }

    @discardableResult
    private func persistThought(
        _ clean: String,
        anchor: CompanionAnchor?,
        fallbackSource: Source?,
        askedAt: Position,
        markTurnIDs: [UUID],
        merged: Bool
    ) -> Bool {
        guard let host else { return false }
        let toastTitle = merged ? String(localized: "已合并存进想法") : String(localized: "已存进想法")
        func stampSaved(_ markID: String?) {
            for tid in markTurnIDs {
                if let i = turns.firstIndex(where: { $0.id == tid }) {
                    turns[i].savedMarkID = markID
                }
            }
        }
        let previousSaved: [UUID: String?] = Dictionary(uniqueKeysWithValues: markTurnIDs.compactMap { tid in
            turns.first(where: { $0.id == tid }).map { (tid, $0.savedMarkID) }
        })
        func restoreSaved() {
            for (tid, prev) in previousSaved {
                if let i = turns.firstIndex(where: { $0.id == tid }) {
                    turns[i].savedMarkID = prev
                }
            }
        }

        // 1. Existing highlight tapped via 问: append/update its thought.
        if let markID = anchor?.markID,
           let targetMark = host.marks.first(where: { $0.id == markID }) {
            let previousNote = targetMark.note
            let combined = Self.mergeNote(existing: previousNote, addition: clean)
            do {
                try host.core.setMarkNote(book: host.bookID, id: markID, note: combined)
                host.reloadNotes()
                stampSaved(markID)
                host.show(Library.Toast(
                    icon: "square.and.pencil",
                    title: toastTitle,
                    detail: "“\(targetMark.text.prefix(16))”",
                    undo: { [weak self, weak host] in
                        guard let host else { return }
                        try? host.core.setMarkNote(book: host.bookID, id: markID, note: previousNote)
                        host.reloadNotes()
                        for (tid, prev) in previousSaved {
                            if let i = self?.turns.firstIndex(where: { $0.id == tid }) {
                                self?.turns[i].savedMarkID = prev
                            }
                        }
                    }
                ))
                return true
            } catch {
                host.failure = Library.message(for: error)
                return false
            }
        }

        // 2. Fresh text selection handed via 问: highlight that exact span with the thought.
        if let anchor, !anchor.text.isEmpty {
            do {
                let created = try host.core.addMark(
                    book: host.bookID,
                    section: anchor.section,
                    start: anchor.start,
                    end: anchor.end,
                    text: anchor.text,
                    style: host.lastStyle,
                    note: clean
                )
                host.keepCompanionMarkShown(created.id)
                host.reloadNotes()
                stampSaved(created.id)
                host.show(Library.Toast(
                    icon: "square.and.pencil",
                    title: toastTitle,
                    detail: "“\(created.text.prefix(16))”",
                    undo: { [weak self, weak host] in
                        guard let host else { return }
                        try? host.core.deleteMark(book: host.bookID, id: created.id)
                        host.reloadNotes()
                        for (tid, prev) in previousSaved {
                            if let i = self?.turns.firstIndex(where: { $0.id == tid }) {
                                self?.turns[i].savedMarkID = prev
                            }
                        }
                    }
                ))
                return true
            } catch {
                host.failure = Library.message(for: error)
                return false
            }
        }

        // 3. No selection quote: anchor to the first cited sentence, or the sentence where the question was asked.
        let targetSection = fallbackSource?.section ?? askedAt.section
        let targetSentence = Int(fallbackSource?.sentence ?? askedAt.sentence)
        guard let all = try? host.core.sentences(bookId: host.bookID, section: targetSection), !all.isEmpty else {
            TranslatePrefs.copyToClipboard(clean)
            host.show(Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制书伴回答"), detail: String(localized: "可直接粘贴至想法")))
            return true
        }
        let clamped = min(max(0, targetSentence), all.count - 1)
        let chosenIndex = (clamped ..< all.count).first { !all[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? (0 ..< clamped).reversed().first { !all[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? clamped
        let raw = all[chosenIndex]
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let range = raw.range(of: trimmed) else { return false }
        let start = TextPoint(sentence: UInt32(chosenIndex), offset: UInt32(raw.utf16.distance(from: raw.startIndex, to: range.lowerBound)))
        let end = TextPoint(sentence: UInt32(chosenIndex), offset: UInt32(raw.utf16.distance(from: raw.startIndex, to: range.upperBound)))

        if let existing = host.marks.first(where: { $0.section == targetSection && $0.start == start && $0.end == end }) {
            let previousNote = existing.note
            let combined = Self.mergeNote(existing: previousNote, addition: clean)
            do {
                try host.core.setMarkNote(book: host.bookID, id: existing.id, note: combined)
                host.reloadNotes()
                stampSaved(existing.id)
                host.show(Library.Toast(
                    icon: "square.and.pencil",
                    title: toastTitle,
                    detail: "“\(existing.text.prefix(16))”",
                    undo: { [weak self, weak host] in
                        guard let host else { return }
                        try? host.core.setMarkNote(book: host.bookID, id: existing.id, note: previousNote)
                        host.reloadNotes()
                        for (tid, prev) in previousSaved {
                            if let i = self?.turns.firstIndex(where: { $0.id == tid }) {
                                self?.turns[i].savedMarkID = prev
                            }
                        }
                    }
                ))
                return true
            } catch {
                host.failure = Library.message(for: error)
                return false
            }
        }

        do {
            let created = try host.core.addMark(
                book: host.bookID,
                section: targetSection,
                start: start,
                end: end,
                text: trimmed,
                style: host.lastStyle,
                note: clean
            )
            host.keepCompanionMarkShown(created.id)
            host.reloadNotes()
            stampSaved(created.id)
            host.show(Library.Toast(
                icon: "square.and.pencil",
                title: toastTitle,
                detail: "“\(created.text.prefix(16))”",
                undo: { [weak self, weak host] in
                    guard let host else { return }
                    try? host.core.deleteMark(book: host.bookID, id: created.id)
                    host.reloadNotes()
                    for (tid, prev) in previousSaved {
                        if let i = self?.turns.firstIndex(where: { $0.id == tid }) {
                            self?.turns[i].savedMarkID = prev
                        }
                    }
                }
            ))
            _ = restoreSaved
            return true
        } catch {
            host.failure = Library.message(for: error)
            return false
        }
    }

    nonisolated private static func mergeNote(existing: String?, addition: String) -> String {
        guard let old = existing?.trimmingCharacters(in: .whitespacesAndNewlines), !old.isEmpty else {
            return addition
        }
        if old.contains(addition) { return old }
        return "\(old)\n\n\(addition)"
    }

    /// Strips `[eN]` / `[n]` citation markers and raw Markdown syntax so an answer saved into 想法 or copied
    /// to the clipboard reads cleanly in notes & exports.
    nonisolated static func noteText(from answerText: String) -> String {
        let noCites = answerText.replacingOccurrences(of: #"[ \t\u00A0]*\[[eE]?\d+\]"#, with: "", options: .regularExpression)
        let lines = noCites.components(separatedBy: "\n").map { rawLine -> String in
            var line = rawLine
            if line.firstMatch(of: /^\s*([-*_])\1{2,}\s*$/) != nil { return "" }
            if let m = line.firstMatch(of: /^\s{0,3}#{1,6}\s+(.*)$/) {
                line = String(m.1)
            } else if let m = line.firstMatch(of: /^\s*[-*•]\s+(.*)$/) {
                line = "• " + String(m.1)
            } else if let m = line.firstMatch(of: /^\s*>\s?(.*)$/) {
                line = String(m.1)
            }
            return stripInlineMarkdown(line)
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func stripInlineMarkdown(_ line: String) -> String {
        var s = line
        s = s.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"__(.+?)__"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"`([^`\n]+)`"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"~~(.+?)~~"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)"#, with: "$1", options: .regularExpression)
        return s
    }

    /// Parses block + inline Markdown (headings, bullets, bold even next to CJK punctuation,
    /// inline code, italic, strikethrough) and `[n]` citation markers into structured segments
    /// for Apple and UI rendering without CommonMark's CJK punctuation delimiter bugs.
    nonisolated enum RichSegment: Equatable, Sendable {
        case text(String)
        case bold(String)
        case italic(String)
        case code(String)
        case strike(String)
        case bullet
        case quoteBar
        case heading(String)
        case citation(Int)
        case newline
    }

    nonisolated static func richSegments(from rawText: String, streaming: Bool = false) -> [RichSegment] {
        var text = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if streaming {
            // Hide an unclosed trailing `**` or `*` / `` ` `` token while streaming so raw markers don't flicker.
            text = text.replacingOccurrences(of: #"(?:\*\*|\*|`|~~)$"#, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        let lines = text.components(separatedBy: "\n")
        var out: [RichSegment] = []
        for (lineIdx, rawLine) in lines.enumerated() {
            if lineIdx > 0 { out.append(.newline) }
            if rawLine.firstMatch(of: /^\s*([-*_])\1{2,}\s*$/) != nil { continue }
            if let m = rawLine.firstMatch(of: /^\s{0,3}#{1,6}\s+(.*)$/) {
                let title = stripInlineMarkdown(String(m.1)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { out.append(.heading(title)) }
                continue
            }
            var rest = Substring(rawLine)
            if let m = rawLine.firstMatch(of: /^\s*[-*•]\s+(.*)$/) {
                out.append(.bullet)
                rest = m.1
            } else if let m = rawLine.firstMatch(of: /^\s*>\s?(.*)$/) {
                out.append(.quoteBar)
                rest = m.1
            }
            parseInlineSegments(rest, into: &out)
        }
        return out
    }

    nonisolated private static func parseInlineSegments(_ input: Substring, into out: inout [RichSegment]) {
        var i = input.startIndex
        var plainStart = i
        func flushPlain(upTo end: String.Index) {
            if plainStart < end {
                out.append(.text(String(input[plainStart ..< end])))
            }
        }
        while i < input.endIndex {
            let slice = input[i...]
            // 1. Citation `[eN]` or legacy `[n]` (with optional single leading space)
            if let m = slice.prefixMatch(of: /\s?\[[eE]?(\d+)\]/) {
                flushPlain(upTo: i)
                if let n = Int(m.1) { out.append(.citation(n)) }
                i = m.range.upperBound
                plainStart = i
                continue
            }
            // 2. Bold `**...**` (works cleanly next to CJK punctuation such as `**标题**：`)
            if slice.hasPrefix("**") {
                let innerStart = input.index(i, offsetBy: 2)
                if let close = input[innerStart...].range(of: "**"), close.lowerBound > innerStart {
                    flushPlain(upTo: i)
                    let inner = String(input[innerStart ..< close.lowerBound])
                    if inner.firstMatch(of: /\[[eE]?\d+\]/) != nil {
                        // Bold span containing a citation: split citations out cleanly.
                        var sub: [RichSegment] = []
                        parseInlineSegments(input[innerStart ..< close.lowerBound], into: &sub)
                        for seg in sub {
                            if case .text(let t) = seg { out.append(.bold(t)) } else { out.append(seg) }
                        }
                    } else {
                        out.append(.bold(inner))
                    }
                    i = close.upperBound
                    plainStart = i
                    continue
                }
            }
            // 3. Inline code `` `...` ``
            if slice.hasPrefix("`") {
                let innerStart = input.index(after: i)
                if let close = input[innerStart...].firstIndex(of: "`"), close > innerStart {
                    flushPlain(upTo: i)
                    out.append(.code(String(input[innerStart ..< close])))
                    i = input.index(after: close)
                    plainStart = i
                    continue
                }
            }
            // 4. Strikethrough `~~...~~`
            if slice.hasPrefix("~~") {
                let innerStart = input.index(i, offsetBy: 2)
                if let close = input[innerStart...].range(of: "~~"), close.lowerBound > innerStart {
                    flushPlain(upTo: i)
                    out.append(.strike(String(input[innerStart ..< close.lowerBound])))
                    i = close.upperBound
                    plainStart = i
                    continue
                }
            }
            // 5. Italic `*...*` (single asterisk not followed by space or `*`)
            if slice.hasPrefix("*"), !slice.hasPrefix("**") {
                let innerStart = input.index(after: i)
                if innerStart < input.endIndex, !input[innerStart].isWhitespace,
                   let close = input[innerStart...].firstIndex(of: "*"),
                   close > innerStart,
                   !input[input.index(before: close)].isWhitespace {
                    let afterClose = input.index(after: close)
                    if afterClose == input.endIndex || input[afterClose] != "*" {
                        flushPlain(upTo: i)
                        out.append(.italic(String(input[innerStart ..< close])))
                        i = afterClose
                        plainStart = i
                        continue
                    }
                }
            }
            i = input.index(after: i)
        }
        flushPlain(upTo: input.endIndex)
    }

    /// Removes `<think>…</think>` blocks from reasoning models, reporting whether an unclosed `<think>` is still streaming.
    nonisolated static func stripThinking(_ raw: String) -> (visible: String, thinking: Bool) {
        let completed = raw.replacingOccurrences(of: #"(?is)<think>.*?</think>"#, with: "", options: .regularExpression)
        if let open = completed.range(of: "<think>", options: .caseInsensitive) {
            let prefix = String(completed[..<open.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (prefix, true)
        }
        return (completed.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }

    nonisolated private static func isFollowUpLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("接着问：") || t.lowercased().hasPrefix("follow-up:")
    }

    /// Live preview string during SSE streaming: hides `<think>`, hides the trailing `接着问` line,
    /// and trims an incomplete `[e1` / `[1` bracket at the very tail.
    nonisolated static func streamingPreview(from raw: String) -> (visible: String, thinking: Bool) {
        let (cleaned, thinking) = stripThinking(raw)
        guard !cleaned.isEmpty else { return ("", thinking) }
        var lines = cleaned.components(separatedBy: "\n")
        if let last = lines.last, isFollowUpLine(last) {
            lines.removeLast()
        }
        let body = lines.joined(separator: "\n")
            .replacingOccurrences(of: #"\s*\[[eE]?\d*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (body, thinking)
    }
}

// MARK: - Custom quick prompts

/// 用户保存在「设置 · 书伴」里的常用提问、全局 Prompt 与划词默认行为.
nonisolated enum CompanionPrompts {
    struct Item: Codable, Identifiable, Equatable, Hashable, Sendable {
        var id: String
        var command: String
        var prompt: String
        var title: String

        init(id: String, command: String, prompt: String, title: String = "") {
            self.id = id
            self.command = command
            self.prompt = prompt
            self.title = title
        }

        enum CodingKeys: String, CodingKey { case id, command, prompt, title }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            command = try c.decode(String.self, forKey: .command)
            prompt = try c.decode(String.self, forKey: .prompt)
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        }

        var displayTitle: String {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTitle.isEmpty { return cleanTitle }
            let firstLine = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
            let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count > 24 ? String(trimmed.prefix(24)) + "…" : trimmed
        }
    }

    static let key = "companion.customPrompts"
    static let globalPromptKey = "companion.globalPrompt"
    static let selectionActionKey = "companion.selectionAction"
    static let includeNotesKey = "companion.includeNotes"
    static let selectionActionExplain = "explain"
    static let selectionActionPromptPrefix = "prompt:"

    static let maxCount = 8
    /// Generous invisible safety guard so power users can paste long structured prompts freely.
    static let maxLength = 30_000
    static let maxTitleLength = 30
    static let maxCommandLength = 20
    static let changed = Notification.Name("yuyue.companionPromptsChanged")

    static let reservedCommands: Set<String> = [
        "recap", "chapter", "characters", "explain", "quote", "quiz", "notes",
        "read", "whole", "model", "clear", "settings",
    ]

    static var defaults: [Item] {
        [
            Item(id: "default-grammar", command: "grammar", prompt: String(localized: "拆解这句语法与长难句")),
            Item(id: "default-baihua", command: "baihua", prompt: String(localized: "把这段古文译成现代白话")),
            Item(id: "default-logic", command: "logic", prompt: String(localized: "提炼核心论点与逻辑")),
        ]
    }

    static var items: [Item] {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Item].self, from: data) {
            return normalized(decoded)
        }
        return defaults
    }

    static var list: [String] { items.map(\.prompt) }

    static var isDefault: Bool { items == defaults }

    /// Optional system-level instruction appended to every 书伴 conversation.
    static var globalPrompt: String {
        get {
            String((UserDefaults.standard.string(forKey: globalPromptKey) ?? "").prefix(maxLength))
        }
        set {
            let clean = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
            if clean.isEmpty {
                UserDefaults.standard.removeObject(forKey: globalPromptKey)
            } else {
                UserDefaults.standard.set(clean, forKey: globalPromptKey)
            }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// Selection -> 问书伴 behavior: `""` (put in quote bar), `"explain"`, or `"prompt:<id>"`.
    static var selectionAction: String {
        get { UserDefaults.standard.string(forKey: selectionActionKey) ?? "" }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                UserDefaults.standard.removeObject(forKey: selectionActionKey)
            } else {
                UserDefaults.standard.set(clean, forKey: selectionActionKey)
            }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// Whether 书伴 is allowed to automatically search and read the reader's authorized highlights and thoughts (default: on).
    static var includeNotes: Bool {
        get {
            guard UserDefaults.standard.object(forKey: includeNotesKey) != nil else { return true }
            return UserDefaults.standard.bool(forKey: includeNotesKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: includeNotesKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func selectionActionLabel(action: String = selectionAction, items: [Item] = items) -> String {
        if action == selectionActionExplain {
            return String(localized: "一键：结合前文解读")
        }
        if action.hasPrefix(selectionActionPromptPrefix) {
            let pid = String(action.dropFirst(selectionActionPromptPrefix.count))
            if let hit = items.first(where: { $0.id == pid }) {
                return String(localized: "一键：/\(hit.command) · \(hit.displayTitle)")
            }
        }
        return String(localized: "先放入输入框（默认）")
    }

    /// Returns the immediate prompt to fire when clicking 问书伴 on selected text, or nil to stage in quote bar.
    static func resolvedSelectionPrompt(
        action: String = selectionAction,
        items: [Item] = items
    ) -> (question: String, displayTitle: String?, commandAction: CompanionCommand.Action?)? {
        if action == selectionActionExplain {
            return (
                String(localized: "请结合前文解读这段话。"),
                String(localized: "结合前文解读"),
                .explain
            )
        }
        if action.hasPrefix(selectionActionPromptPrefix) {
            let pid = String(action.dropFirst(selectionActionPromptPrefix.count))
            if let hit = items.first(where: { $0.id == pid }) {
                return (hit.prompt, hit.displayTitle, .custom(hit.prompt))
            }
        }
        return nil
    }

    static func nextDefaultCommand(existing: [Item] = items) -> String {
        let used = reservedCommands.union(existing.map { $0.command.lowercased() })
        var n = 1
        while used.contains("ask\(n)") { n += 1 }
        return "ask\(n)"
    }

    static func sanitizeCommand(
        _ raw: String,
        fallback: String,
        existing: [Item] = [],
        excludingID: String? = nil
    ) -> String {
        let stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "/" || $0 == "／" })
            .filter { !$0.isWhitespace }
            .lowercased()
        let cleanFallback = fallback
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop(while: { $0 == "/" || $0 == "／" })
            .filter { !$0.isWhitespace }
            .lowercased()
        let base = String((stripped.isEmpty ? (cleanFallback.isEmpty ? "ask1" : cleanFallback) : stripped).prefix(maxCommandLength))
        let used = reservedCommands.union(
            existing.filter { $0.id != excludingID }.map { $0.command.lowercased() }
        )
        if !used.contains(base) { return base }
        var n = 2
        while true {
            let suffix = "\(n)"
            let candidate = String(base.prefix(max(1, maxCommandLength - suffix.count))) + suffix
            if !used.contains(candidate) { return candidate }
            n += 1
        }
    }

    static func sanitizeTitle(_ raw: String) -> String {
        let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
        return String(firstLine.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTitleLength))
    }

    static func normalized(_ rawItems: [Item]) -> [Item] {
        var seenPrompts = Set<String>()
        var seenIDs = Set<String>()
        var out: [Item] = []
        for raw in rawItems {
            let trimmedPrompt = String(raw.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
            guard !trimmedPrompt.isEmpty, seenPrompts.insert(trimmedPrompt).inserted else { continue }
            let cleanID = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedID = (cleanID.isEmpty || !seenIDs.insert(cleanID).inserted) ? UUID().uuidString : cleanID
            let fallback = nextDefaultCommand(existing: out)
            let cmd = sanitizeCommand(raw.command, fallback: fallback, existing: out, excludingID: resolvedID)
            let cleanTitle = sanitizeTitle(raw.title)
            out.append(Item(id: resolvedID, command: cmd, prompt: trimmedPrompt, title: cleanTitle))
            if out.count >= maxCount { break }
        }
        return out
    }

    static func upserting(_ item: Item, in current: [Item]) -> [Item] {
        let base = normalized(current)
        let trimmedPrompt = String(item.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLength))
        guard !trimmedPrompt.isEmpty else { return base }
        let cleanTitle = sanitizeTitle(item.title)
        if let idx = base.firstIndex(where: { $0.id == item.id }) {
            if base.enumerated().contains(where: { $0.offset != idx && $0.element.prompt == trimmedPrompt }) {
                return base
            }
            var copy = base
            let fallback = copy[idx].command
            let cmd = sanitizeCommand(item.command, fallback: fallback, existing: copy, excludingID: item.id)
            copy[idx] = Item(id: item.id, command: cmd, prompt: trimmedPrompt, title: cleanTitle)
            return copy
        }
        guard base.count < maxCount, !base.contains(where: { $0.prompt == trimmedPrompt }) else { return base }
        let resolvedID = item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? UUID().uuidString : item.id
        let fallback = nextDefaultCommand(existing: base)
        let cmd = sanitizeCommand(item.command, fallback: fallback, existing: base, excludingID: resolvedID)
        return base + [Item(id: resolvedID, command: cmd, prompt: trimmedPrompt, title: cleanTitle)]
    }

    static func removing(id: String, from current: [Item]) -> [Item] {
        normalized(current).filter { $0.id != id }
    }

    static func upsert(_ item: Item) {
        let current = items
        let next = upserting(item, in: current)
        guard next != current || UserDefaults.standard.data(forKey: key) == nil else { return }
        save(next)
    }

    static func remove(id: String) {
        let current = items
        let next = removing(id: id, from: current)
        guard next != current || UserDefaults.standard.data(forKey: key) == nil else { return }
        if selectionAction == selectionActionPromptPrefix + id {
            UserDefaults.standard.removeObject(forKey: selectionActionKey)
        }
        save(next)
    }

    static func resetDefaults() {
        UserDefaults.standard.removeObject(forKey: key)
        if selectionAction.hasPrefix(selectionActionPromptPrefix) {
            let pid = String(selectionAction.dropFirst(selectionActionPromptPrefix.count))
            if !defaults.contains(where: { $0.id == pid }) {
                UserDefaults.standard.removeObject(forKey: selectionActionKey)
            }
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static func save(_ next: [Item]) {
        if let data = try? JSONEncoder().encode(normalized(next)) {
            UserDefaults.standard.set(data, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func suggestions(
        hasQuote: Bool,
        followUps: [String]?,
        quoteDefaults: [String],
        startDefaults: [String],
        custom: [String] = list
    ) -> [String] {
        let primary: [String]
        let secondary: [String]
        if hasQuote {
            primary = custom
            secondary = quoteDefaults
        } else if let followUps, !followUps.isEmpty {
            primary = followUps
            secondary = custom
        } else {
            primary = custom
            secondary = startDefaults
        }
        var seen = Set<String>()
        return (primary + secondary).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

// MARK: - Slash commands

/// Slash commands (`/recap`, `/clear`, …) shared by Mac and iOS 书伴 composers.
nonisolated struct CompanionCommand: Identifiable, Hashable, Sendable {
    enum Category: Hashable, Sendable {
        /// Sends a reading prompt to 书伴 (respecting current scope and optional quote).
        case ask
        /// Controls 书伴 locally without calling the model.
        case control
    }

    enum Action: Hashable, Sendable {
        case recap
        case chapter
        case characters
        case explain
        case quote
        case quiz
        case notes
        case custom(String)
        case scope(BookCompanion.Scope)
        case model
        case clear
        case settings
    }

    struct Parsed: Equatable, Sendable {
        let command: CompanionCommand
        let argument: String
    }

    let id: String
    /// Command token without the leading `/`, e.g. `"recap"`.
    let name: String
    let title: String
    let subtitle: String
    let icon: String
    let category: Category
    let action: Action
    /// Whether the command accepts an optional trailing argument (e.g. `/characters 闰土`).
    let takesArgument: Bool
    /// Extra keywords matched alongside `name` and `title` (Chinese + English).
    let keywords: [String]
    /// Canonical slash aliases (e.g. Chinese command names) accepted by `parse(_:)` regardless of UI locale.
    var aliases: [String] = []

    var slashName: String { "/\(name)" }

    static var all: [CompanionCommand] {
        [
            CompanionCommand(
                id: "recap",
                name: "recap",
                title: String(localized: "回顾前情"),
                subtitle: String(localized: "梳理目前为止发生了什么"),
                icon: "arrow.counterclockwise",
                category: .ask,
                action: .recap,
                takesArgument: true,
                keywords: ["前情", "回顾", "剧情", "摘要", "summary", "previously"],
                aliases: ["回顾前情"]
            ),
            CompanionCommand(
                id: "chapter",
                name: "chapter",
                title: String(localized: "总结本章"),
                subtitle: String(localized: "概括当前章节的主要内容"),
                icon: "doc.text",
                category: .ask,
                action: .chapter,
                takesArgument: true,
                keywords: ["本章", "章节", "总结", "这一章", "summary"],
                aliases: ["总结本章"]
            ),
            CompanionCommand(
                id: "characters",
                name: "characters",
                title: String(localized: "人物关系"),
                subtitle: String(localized: "梳理已出场人物与关系"),
                icon: "person.2",
                category: .ask,
                action: .characters,
                takesArgument: true,
                keywords: ["人物", "角色", "关系", "谁", "who", "cast"],
                aliases: ["人物关系"]
            ),
            CompanionCommand(
                id: "explain",
                name: "explain",
                title: String(localized: "解释含义"),
                subtitle: String(localized: "解读选中句子或当前段落"),
                icon: "text.magnifyingglass",
                category: .ask,
                action: .explain,
                takesArgument: true,
                keywords: ["解释", "解析", "意思", "含义", "meaning"],
                aliases: ["解释含义"]
            ),
            CompanionCommand(
                id: "quote",
                name: "quote",
                title: String(localized: "挑出金句"),
                subtitle: String(localized: "从已读内容里找几句值得回味的话"),
                icon: "text.quote",
                category: .ask,
                action: .quote,
                takesArgument: true,
                keywords: ["金句", "摘录", "名句", "句子", "highlight"],
                aliases: ["挑出金句"]
            ),
            CompanionCommand(
                id: "quiz",
                name: "quiz",
                title: String(localized: "考考我"),
                subtitle: String(localized: "根据已读内容出两道思考题"),
                icon: "questionmark.bubble",
                category: .ask,
                action: .quiz,
                takesArgument: true,
                keywords: ["考考我", "测验", "提问", "思考", "test"],
                aliases: ["考考我"]
            ),
            CompanionCommand(
                id: "notes",
                name: "notes",
                title: String(localized: "我的想法"),
                subtitle: String(localized: "检索并梳理我在本书写过的想法与划线"),
                icon: "pencil.and.outline",
                category: .ask,
                action: .notes,
                takesArgument: true,
                keywords: ["想法", "笔记", "批注", "划线", "notes", "thoughts", "annotations"],
                aliases: ["我的想法"]
            ),
        ] + customCommands(from: CompanionPrompts.items) + [
            CompanionCommand(
                id: "read",
                name: "read",
                title: String(localized: "仅限已读"),
                subtitle: String(localized: "切回不剧透模式"),
                icon: "eye.slash",
                category: .control,
                action: .scope(.read),
                takesArgument: true,
                keywords: ["已读", "不剧透", "防剧透", "spoiler"],
                aliases: ["仅限已读"]
            ),
            CompanionCommand(
                id: "whole",
                name: "whole",
                title: String(localized: "全书范围"),
                subtitle: String(localized: "检索整本书（可能剧透）"),
                icon: "book",
                category: .control,
                action: .scope(.whole),
                takesArgument: true,
                keywords: ["全书", "剧透", "整本", "all"],
                aliases: ["全书范围"]
            ),
            CompanionCommand(
                id: "model",
                name: "model",
                title: String(localized: "切换模型"),
                subtitle: String(localized: "打开模型与服务商选择"),
                icon: "sparkles",
                category: .control,
                action: .model,
                takesArgument: false,
                keywords: ["模型", "服务商", "切换", "provider"],
                aliases: ["切换模型"]
            ),
            CompanionCommand(
                id: "clear",
                name: "clear",
                title: String(localized: "清空对话"),
                subtitle: String(localized: "清除当前这本书的对话记录"),
                icon: "trash",
                category: .control,
                action: .clear,
                takesArgument: false,
                keywords: ["清空", "新对话", "清除", "重置", "reset", "new"],
                aliases: ["清空对话"]
            ),
            CompanionCommand(
                id: "settings",
                name: "settings",
                title: String(localized: "书伴设置"),
                subtitle: String(localized: "配置服务商与 API 密钥"),
                icon: "gearshape",
                category: .control,
                action: .settings,
                takesArgument: false,
                keywords: ["设置", "配置", "key", "api"],
                aliases: ["书伴设置"]
            ),
        ]
    }

    static func customCommands(from items: [CompanionPrompts.Item]) -> [CompanionCommand] {
        items.map { item in
            let hasTitle = !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let firstLine = item.prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? item.prompt
            let preview = String(firstLine.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
            return CompanionCommand(
                id: "custom-\(item.id)",
                name: item.command,
                title: item.displayTitle,
                subtitle: hasTitle ? preview : String(localized: "常用提问"),
                icon: "text.bubble",
                category: .ask,
                action: .custom(item.prompt),
                takesArgument: true,
                keywords: ["常用", "自定义", "custom", "prompt", item.displayTitle, preview]
            )
        }
    }

    /// Returns the filter text after a leading `/` (or full-width `／`) while the user is still
    /// typing the command token (before any whitespace or newline).
    static func slashQuery(in draft: String) -> String? {
        guard let first = draft.first, first == "/" || first == "／" else { return nil }
        let rest = draft.dropFirst()
        if rest.contains(where: \.isWhitespace) { return nil }
        return String(rest)
    }

    /// Filters commands by prefix/substring across English name, localized title, keywords, and subtitle.
    static func matching(_ query: String, in commands: [CompanionCommand] = all) -> [CompanionCommand] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return commands }
        let scored: [(Int, CompanionCommand)] = commands.compactMap { cmd in
            if cmd.name.hasPrefix(q) { return (0, cmd) }
            if cmd.title.lowercased().hasPrefix(q) { return (1, cmd) }
            if cmd.keywords.contains(where: { $0.lowercased().hasPrefix(q) }) { return (2, cmd) }
            if cmd.name.contains(q)
                || cmd.title.lowercased().contains(q)
                || cmd.keywords.contains(where: { $0.lowercased().contains(q) })
                || cmd.subtitle.lowercased().contains(q)
            {
                return (3, cmd)
            }
            return nil
        }
        return scored.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Parses a submitted draft starting with `/` (or `／`) into a known command + optional argument.
    static func parse(_ draft: String, in commands: [CompanionCommand] = all) -> Parsed? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "/" || first == "／" else { return nil }
        let body = trimmed.dropFirst()
        let splitIndex = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
        let token = String(body[..<splitIndex]).lowercased()
        guard !token.isEmpty else { return nil }
        let arg = String(body[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cmd = commands.first(where: {
            $0.name == token
                || $0.title.lowercased() == token
                || $0.aliases.contains(where: { $0.lowercased() == token })
        }) else {
            return nil
        }
        return Parsed(command: cmd, argument: arg)
    }

    /// Builds the natural-language question sent to `BookCompanion` for `.ask` commands.
    func question(argument: String, hasQuote: Bool, chapterTitle: String?) -> String? {
        let arg = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case .recap:
            if !arg.isEmpty { return String(localized: "帮我回顾一下目前为止关于「\(arg)」的情节。") }
            return String(localized: "帮我回顾一下目前为止发生了什么？")
        case .chapter:
            if !arg.isEmpty { return String(localized: "结合「\(arg)」，总结一下这一章讲了什么？") }
            if let chapterTitle, !chapterTitle.isEmpty {
                return String(localized: "总结一下「\(chapterTitle)」这一章讲了什么？")
            }
            return String(localized: "总结一下这一章讲了什么？")
        case .characters:
            if !arg.isEmpty { return String(localized: "介绍一下「\(arg)」是谁，以及和其他人物的关系。") }
            return String(localized: "梳理一下目前出场的主要人物和他们之间的关系。")
        case .explain:
            if !arg.isEmpty { return String(localized: "解释一下「\(arg)」在书里的意思和作用。") }
            if hasQuote { return String(localized: "这句是什么意思？结合上下文解释一下。") }
            return String(localized: "结合上下文，解释一下当前这一段的意思和用意。")
        case .quote:
            if !arg.isEmpty { return String(localized: "从已读内容里挑几句和「\(arg)」相关的精彩句子，并标出出处。") }
            return String(localized: "从目前读过的内容里，挑两三句值得回味的句子并简短点评。")
        case .quiz:
            if !arg.isEmpty { return String(localized: "围绕「\(arg)」，根据我已读的内容出两道思考题考考我。") }
            return String(localized: "根据我目前读过的内容，出两道有意思的思考题考考我。")
        case .notes:
            if !arg.isEmpty { return String(localized: "结合我在本书里写过的想法与划线，帮我梳理与「\(arg)」相关的内容，并对照书中原文点评。") }
            return String(localized: "帮我检索并梳理我在本书已读范围内写过的想法与划线，提炼重点并对照原文给出延伸思考。")
        case .custom(let prompt):
            return arg.isEmpty ? prompt : "\(prompt)\n\(arg)"
        case .scope, .model, .clear, .settings:
            return nil
        }
    }
}

// MARK: - `@` book mentions (多书对照)

/// Parses inline `@` / `＠` book mention queries in 书伴's composer and ranks shelf books.
nonisolated enum CompanionMention {
    struct Match: Equatable, Sendable {
        let range: Range<String.Index>
        let query: String
    }

    private static let leadingBoundaries: Set<Character> = [
        "，", "。", "、", "；", "：", ",", ".", "!", "?", "(", "（", "【", "「", "『",
    ]

    /// Detects an active `@query` (or full-width `＠query`) ending at `cursorUTF16` (or the end of `draft`).
    static func activeQuery(in draft: String, cursorUTF16: Int? = nil) -> Match? {
        let caret: String.Index
        if let utf16Offset = cursorUTF16 {
            let clamped = min(max(0, utf16Offset), draft.utf16.count)
            let utf16Idx = draft.utf16.index(draft.utf16.startIndex, offsetBy: clamped)
            caret = utf16Idx.samePosition(in: draft) ?? draft.endIndex
        } else {
            caret = draft.endIndex
        }

        var idx = caret
        while idx > draft.startIndex {
            let prev = draft.index(before: idx)
            let ch = draft[prev]
            if ch == "@" || ch == "＠" {
                let validBoundary: Bool
                if prev == draft.startIndex {
                    validBoundary = true
                } else {
                    let before = draft[draft.index(before: prev)]
                    validBoundary = before.isWhitespace || leadingBoundaries.contains(before)
                }
                guard validBoundary else { return nil }
                let queryStart = draft.index(after: prev)
                return Match(range: prev ..< caret, query: String(draft[queryStart ..< caret]))
            }
            if ch.isWhitespace { return nil }
            idx = prev
        }
        return nil
    }

    /// Removes the `@query` token from `draft` and returns the updated draft + UTF-16 caret offset.
    static func removing(_ match: Match, from draft: String) -> (text: String, cursorUTF16: Int) {
        let prefix = String(draft[..<match.range.lowerBound])
        let suffix = String(draft[match.range.upperBound...])
        let combined = prefix + suffix
        return (combined, prefix.utf16.count)
    }

    /// Filters readable books by title or author, placing the current book first, then reading books.
    static func matching(_ query: String, books: [BookSummary], currentBookID: String) -> [BookSummary] {
        let readable = books.filter { $0.format != .podcast && $0.format != .audio && !$0.record }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = readable.filter { book in
            guard !q.isEmpty else { return true }
            if book.title.lowercased().contains(q) { return true }
            return book.authors.contains { $0.lowercased().contains(q) }
        }
        var current: [BookSummary] = []
        var reading: [BookSummary] = []
        var others: [BookSummary] = []
        for book in filtered {
            if book.id == currentBookID {
                current.append(book)
            } else if book.status == .reading {
                reading.append(book)
            } else {
                others.append(book)
            }
        }
        return current + reading + others
    }
}
