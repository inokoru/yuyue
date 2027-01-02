import SwiftUI
import UniformTypeIdentifiers
import YuyueCore
#if os(macOS)
import AppKit
#else
import AVKit
#endif

/// 有声书阅读界面：直接复用语阅阅读器外壳（纸色、Aa 排版、顶部极简工具胶囊、自动隐藏 392pt 底部胶囊、
/// 右侧悬浮目录卡片与只听封面模式），正文以连贯书页形式呈现电子书同步文本或本机实时转写文稿。
struct AudiobookScreen: View {
    let library: Library
    let player: AudiobookPlayer
    var close: (() -> Void)?

    @State private var appearance: ReaderMediaAppearance
    @State private var readerController: MediaReaderController
    @State private var mediaMarks: [MediaReaderMark] = []
    @State private var bookVocab: [VocabWord] = []
    @State private var thoughtMark: Mark?
    @State private var multiTranslate: MultiTranslateRequest?
    @State private var translatePinned = false
    @State private var webSearchSheet: WebSearchRequest?
    @State private var shadowingRequest: ShadowingPracticeRequest?
    #if os(macOS)
    @State private var sharingQuote: QuoteShare?
    @State private var fontBookShown = false
    #else
    @State private var iosCompanionOpen = false
    @State private var iosNotesOpen = false
    #endif
    @State private var stageSize: CGSize = CGSize(width: 780, height: 680)
    @State private var listenOnly = false
    @State private var hasInitializedMode = false
    @State private var cachedSyncedLines: [AudiobookTranscriptLine] = []
    @AppStorage("audiobook.audioFocus") private var audioFocus = false

    @State private var list: ListKind?
    @State private var scrubbing: Double?
    @State private var timer = false
    @State private var settingsShown = false
    @State private var volumeShown = false
    @State private var typesetShown = false
    @State private var pickingBook = false

    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(LiquidGlass.key) private var liquidChosen = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @AppStorage("audiobook.panelWidth") private var panelWidth = 310.0
    @AppStorage(MacReaderCapsulePrefs.pinnedKey) private var capsulePinned = false
    @State private var panelOpen = false
    @State private var sideTab: SideTab = .chapters
    @State private var companionLayout = CompanionPanelLayout()
    @State private var translateShown = false
    @State private var moreShown = false
    @State private var listenPopoverShown = false
    @State private var tocPopoverShown = false
    @State private var windowWidth: CGFloat = 1040
    @State private var peek = false
    @State private var bottomEdgeHovered = false
    @State private var capsuleHovered = false
    @State private var enterPeekTask: Task<Void, Never>?
    @State private var unpeekTask: Task<Void, Never>?
    @State private var briefPeekTask: Task<Void, Never>?
    private var tint: YYTint { YYTint.resolve(tintID) }
    private var liquid: Bool { liquidChosen && LiquidGlass.supported && !paper.isEink }
    private var barAway: Bool {
        MacReaderCapsulePrefs.shouldHide(
            pinned: capsulePinned,
            peeking: peek,
            listenPopoverOpen: listenPopoverShown || tocPopoverShown,
            listenOnly: listenOnly,
            capsuleModeActive: false,
            hasAlert: player.elsewhere != nil || player.sleepReturn != nil || player.failure != nil,
            stepGuideOpen: false
        )
    }
    #else
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }
    #endif

    init(library: Library, player: AudiobookPlayer, close: (() -> Void)? = nil) {
        self.library = library
        self.player = player
        self.close = close
        let app = ReaderMediaAppearance(core: library.core)
        _appearance = State(initialValue: app)
        _readerController = State(initialValue: MediaReaderController(
            core: library.core,
            appearance: app,
            audioFocusKey: "audiobook.audioFocus",
            defaultAudioFocus: false
        ))
    }

    enum ListKind: String, Identifiable, CaseIterable {
        case chapters, bookmarks
        var id: String { rawValue }
    }

    #if os(macOS)
    private enum SideTab: String, CaseIterable {
        case chapters, bookmarks, notes, companion
    }
    #endif

    private var paper: YYPaper { appearance.paper }
    private var paperAccent: Color {
        ReaderMediaPalette.accent(for: paper, tint: tint)
    }

    private var liveTranscriptKey: String {
        Audiobooks.liveTranscriptKey(bookID: player.summary.id, chapter: player.chapter)
    }

    private var liveLines: [AudiobookTranscriptLine] {
        Audiobooks.shared?.liveTranscriptLines[liveTranscriptKey] ?? []
    }

    private var displayedLines: [AudiobookTranscriptLine] {
        player.hasMap ? cachedSyncedLines : liveLines
    }

    private var isLiveTranscribing: Bool {
        Audiobooks.shared?.isLiveTranscribing(bookID: player.summary.id, chapter: player.chapter) ?? false
    }

    private var liveStatus: String? {
        Audiobooks.shared?.liveTranscriptStatus[liveTranscriptKey]
    }

    private var liveFraction: Double {
        Audiobooks.shared?.liveTranscriptFraction[liveTranscriptKey] ?? 0
    }

    private var liveError: String? {
        Audiobooks.shared?.liveTranscriptError[liveTranscriptKey]
    }

    private var hasEbooksOnShelf: Bool {
        library.books.contains { $0.available && $0.format != .pdf && $0.format != .audio && $0.format != .podcast }
    }

    private func activeLineIndex(in lines: [AudiobookTranscriptLine], at sec: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        if let hit = lines.firstIndex(where: { sec >= $0.startSec - 0.08 && sec <= $0.endSec + 0.12 }) {
            return hit
        }
        return lines.lastIndex(where: { sec >= $0.startSec }) ?? 0
    }

    private func focusCueLines(at sec: Double) -> (prev: String?, current: String?, next: String?) {
        let lines = displayedLines
        guard !lines.isEmpty else {
            if let w = player.waiting {
                return (nil, ShareStream.shared.problem[player.bookID] ?? String(localized: "正在下载第 \(w + 1) 集，完成后自动继续播放"), nil)
            }
            if isLiveTranscribing {
                return (nil, liveStatus ?? String(localized: "正在识别本集文稿…"), nil)
            }
            return (nil, nil, nil)
        }
        let idx = activeLineIndex(in: lines, at: sec) ?? 0
        let prev = idx > 0 ? lines[idx - 1].text : nil
        let cur = lines[idx].text
        let next = idx + 1 < lines.count ? lines[idx + 1].text : nil
        return (prev, cur, next)
    }

    private var bookPercent: Int {
        guard player.total > 0 else { return 0 }
        return Int((min(1, max(0, player.time / player.total)) * 100).rounded())
    }

    private var chapterFraction: Double {
        let (at, of) = player.inChapter
        guard of > 0 else { return 0 }
        return min(1, max(0, (scrubbing ?? at) / of))
    }

    private var activeAlignmentJob: Job? {
        guard let job = library.audiobooks.job, job.audiobook == player.summary.id else { return nil }
        return job
    }

    private func pairWithEbook(_ book: BookSummary) {
        let probe = Audiobook(id: player.summary.id, title: player.summary.title, author: player.summary.authors.first, files: [], seconds: [])
        library.audiobooks.remember(probe, book)
        library.pair(player.summary, with: book, focusChapter: player.chapter, showSheet: false)
    }

    private func syncChapterTextAndInitialMode() {
        if player.hasMap {
            cachedSyncedLines = player.syncedLines(forChapter: player.chapter)
        } else {
            cachedSyncedLines = []
            Audiobooks.shared?.loadLiveTranscriptIfCached(bookID: player.summary.id, chapter: player.chapter)
            // Default auto-transcribe current chapter when unpaired and no alignment job is running.
            if displayedLines.isEmpty, !isLiveTranscribing, activeAlignmentJob == nil, Transcriber.available {
                startCurrentChapterTranscript()
            }
        }
        if !hasInitializedMode {
            hasInitializedMode = true
            listenOnly = displayedLines.isEmpty && !isLiveTranscribing && activeAlignmentJob == nil && !Transcriber.available
        }
    }

    private func startCurrentChapterTranscript(forceRestart: Bool = false) {
        let (at, _) = player.inChapter
        Audiobooks.shared?.startLiveChapterTranscript(
            audio: player.summary,
            chapter: player.chapter,
            anchorInChapter: at,
            forceRestart: forceRestart
        )
    }

    private func reloadMarksAndVocab() {
        let chapterSec = UInt32(max(0, player.chapter))
        let lines = displayedLines
        let rawMarks = (try? library.core.marks(book: player.bookID)) ?? []
        let resolved: [MediaReaderMark] = rawMarks.map { m in
            let line = (m.section == chapterSec && lines.indices.contains(Int(m.start.sentence)))
                ? lines[Int(m.start.sentence)]
                : nil
            return MediaReaderMark(
                id: m.id,
                section: m.section,
                start: m.start,
                end: m.end,
                text: m.text,
                style: m.style,
                note: m.note,
                startSec: line?.startSec,
                endSec: line?.endSec,
                createdAt: m.at
            )
        }
        mediaMarks = resolved
        let chapterMarks = resolved.filter { $0.section == chapterSec }
        readerController.syncMarks(chapterMarks)
        bookVocab = ((try? library.core.words()) ?? []).filter { !$0.known }
        readerController.syncVocab()
    }

    private func wireReaderCallbacks() {
        readerController.onSeekSentence = { idx in
            let lines = displayedLines
            guard lines.indices.contains(idx) else { return }
            player.seek(to: lines[idx].startSec)
            if !player.isPlaying { player.play() }
        }
        readerController.onSaveMark = { sel, style, note in
            let start = TextPoint(sentence: UInt32(max(0, sel.start.s)), offset: UInt32(max(0, sel.start.o)))
            let end = TextPoint(sentence: UInt32(max(0, sel.end.s)), offset: UInt32(max(0, sel.end.o)))
            let sec = UInt32(max(0, player.chapter))
            guard let created = try? library.core.addMark(
                book: player.bookID,
                section: sec,
                start: start,
                end: end,
                text: sel.text,
                style: style,
                note: note
            ) else { return nil }
            reloadMarksAndVocab()
            player.toast = Library.Toast(icon: "highlighter", title: String(localized: "已划线并绑定原声"), detail: "")
            return created
        }
        readerController.onThoughtSelection = { sel in
            startThoughtFromSelection(sel)
        }
        readerController.onMultiTranslate = { text in
            multiTranslate = MultiTranslateRequest(text: text, bookLanguage: nil)
        }
        readerController.onUpdateMarkStyle = { mark, style in
            try? library.core.setMarkStyle(book: player.bookID, id: mark.id, style: style)
            reloadMarksAndVocab()
        }
        readerController.onUpdateMarkNote = { mark, note in
            try? library.core.setMarkNote(book: player.bookID, id: mark.id, note: note)
            reloadMarksAndVocab()
        }
        readerController.onUpdateMarkRange = { mark, start, end, text in
            try? library.core.setMarkRange(book: player.bookID, id: mark.id, start: start, end: end, text: text)
            reloadMarksAndVocab()
        }
        readerController.onDeleteMark = { mark in
            try? library.core.deleteMark(book: player.bookID, id: mark.id)
            reloadMarksAndVocab()
        }
        readerController.onReloadNotes = {
            reloadMarksAndVocab()
        }
        readerController.onOpenCompanion = { quote, anchor in
            openCompanion(quote: quote, anchor: anchor)
        }
        readerController.onShadowSelection = { rawText, contextSentence, wordInfo, forceWord in
            openAudiobookSelectionShadowing(rawText, contextSentence: contextSentence, initialWordInfo: wordInfo, forceWord: forceWord)
        }
        #if os(macOS)
        readerController.onKeyEvent = { event in
            handleMacWebKey(event)
        }
        #endif
        readerController.onJumpToPosition = { pos in
            if player.hasMap, let sec = player.seconds(forBookPosition: pos) {
                player.seek(to: sec)
                return
            }
            let targetCh = Int(pos.section)
            if targetCh != player.chapter, player.chapters.indices.contains(targetCh) {
                player.go(toChapter: targetCh)
            }
            if let line = displayedLines[safe: Int(pos.sentence)] {
                player.seek(to: line.startSec)
            }
        }
        readerController.onPlayFromPosition = { pos in
            readerController.onJumpToPosition?(pos)
            if !player.isPlaying { player.play() }
        }
        readerController.onShowToast = { toast in
            player.toast = toast
        }
        readerController.onToast = { msg in
            guard !msg.isEmpty else { return }
            player.toast = Library.Toast(icon: "checkmark.circle", title: msg, detail: "")
        }
        readerController.onErrorToast = { msg in
            guard !msg.isEmpty else { return }
            player.toast = Library.Toast(icon: "exclamationmark.triangle", title: msg, detail: "")
        }
    }

    private func openCompanion(quote: String?, anchor: CompanionAnchor?) {
        readerController.dismissCards()
        #if os(macOS)
        withAnimation(YYMotion.standard) {
            sideTab = .companion
            panelOpen = true
        }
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

    private func startThoughtFromSelection(_ sel: TextSelection) {
        if let created = readerController.mark(nil, note: nil) {
            thoughtMark = created
        }
    }

    private func openWebSearch(_ engine: WebSearchEngine, query: String) {
        readerController.dismissCards()
        performWebSearch(engine: engine, query: query) { req in
            webSearchSheet = req
        }
    }

    private func openAudiobookSelectionShadowing(
        _ rawText: String,
        contextSentence: String? = nil,
        initialWordInfo: ShadowingWordInfo? = nil,
        forceWord: Bool = false
    ) {
        readerController.dismissCards()
        let req = readerController.buildSelectionShadowingRequest(
            rawText: rawText,
            contextSentence: contextSentence,
            initialWordInfo: initialWordInfo,
            forceWord: forceWord,
            language: player.summary.language,
            onPauseMedia: { player.pause() }
        )
        if let req {
            shadowingRequest = req
        } else {
            player.toast = Library.Toast(icon: "waveform.and.mic", title: String(localized: "当前选段暂无可跟读的句子"), detail: "")
        }
    }

    private func openAudiobookChapterShadowing() {
        let lines = displayedLines
        guard !lines.isEmpty else {
            player.toast = Library.Toast(icon: "waveform.and.mic", title: String(localized: "转写或对齐正文就绪后即可跟读"), detail: "")
            return
        }
        player.pause()
        let startIdx = activeLineIndex(in: lines, at: player.time) ?? 0
        let items = lines.map { line in
            ShadowingPracticeItem(
                id: line.id,
                text: line.text,
                durationSec: max(0.5, line.endSec - line.startSec),
                subtitle: MediaReaderHTMLBuilder.formatClock(line.startSec),
                translation: nil
            )
        }
        let lang = player.summary.language ?? "zh-CN"
        shadowingRequest = ShadowingPracticeRequest(
            mode: .stream,
            items: items,
            initialIndex: startIdx,
            fullText: items[startIdx].text,
            contextSentence: nil,
            initialWordInfo: nil,
            language: lang,
            dataDir: library.dataDir,
            onPlayOriginal: { item, rate, _, progress, onFinish in
                player.pause()
                let resolvedLang = ShadowingTextSplitter.effectiveLanguage(language: lang, text: item.text)
                ShadowingSpeaker.shared.speak(text: item.text, language: resolvedLang, voice: nil, rate: rate, onProgress: progress, onFinish: onFinish)
            },
            onStopOriginal: {
                ShadowingSpeaker.shared.stopSpeech()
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
            isWordSaved: { word in
                let clean = ShadowingTextSplitter.cleanLookupToken(word).lowercased()
                guard !clean.isEmpty else { return false }
                let words = (try? library.core.words()) ?? []
                return words.contains { $0.word.lowercased() == clean && !$0.known }
            },
            onToggleVocab: { word, info, context, save in
                let clean = ShadowingTextSplitter.cleanLookupToken(word)
                guard !clean.isEmpty else { return false }
                if save {
                    _ = try? library.core.addWord(
                        word: clean,
                        phonetic: info?.phonetic,
                        meaning: info?.meaning ?? "",
                        book: player.bookID,
                        section: UInt32(max(0, player.chapter)),
                        sentence: UInt32(max(0, startIdx)),
                        context: context ?? ""
                    )
                } else {
                    try? library.core.deleteWord(word: clean)
                }
                reloadMarksAndVocab()
                NotificationCenter.default.post(name: .vocabChanged, object: nil)
                return save
            }
        )
    }

    private func shareAudiobookQuote(text: String, note: String?, section: UInt32) {
        let chTitle = player.title(Int(section))
        let quote = QuoteShare(
            text: text,
            note: note,
            title: player.summary.title,
            author: player.summary.authors.first,
            chapter: chTitle == player.summary.title ? nil : chTitle,
            coverPath: player.summary.coverPath
        )
        readerController.dismissCards()
        #if os(macOS)
        sharingQuote = quote
        #else
        readerController.copyText(quote.plain)
        player.toast = Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制书摘文字"), detail: "")
        #endif
    }

    private func exportAudiobookNotes() {
        guard !mediaMarks.isEmpty else {
            player.toast = Library.Toast(icon: "note.text", title: String(localized: "暂无可导出的划线与笔记"), detail: "")
            return
        }
        let md = readerController.formatNotesMarkdown(
            title: player.summary.title,
            subtitle: player.summary.authors.first,
            marks: mediaMarks
        )
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(player.summary.title) 笔记.md"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try md.write(to: url, atomically: true, encoding: .utf8)
                player.toast = Library.Toast(icon: "checkmark.circle", title: String(localized: "已导出 Markdown 笔记"), detail: url.lastPathComponent)
                return
            } catch {}
        }
        #endif
        readerController.copyText(md)
        player.toast = Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制 Markdown 笔记（共 \(mediaMarks.count) 条）"), detail: "")
    }

    #if os(macOS)
    private func handleMacWebKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 49: // Space
            player.togglePlay()
            return true
        case 123: // ←
            if player.hasMap, !event.modifierFlags.contains(.shift) {
                player.step(forward: false)
            } else {
                player.skip(-AudiobookPlayer.back)
            }
            return true
        case 124: // →
            if player.hasMap, !event.modifierFlags.contains(.shift) {
                player.step(forward: true)
            } else {
                player.skip(AudiobookPlayer.ahead)
            }
            return true
        case 53: // Esc
            if thoughtMark != nil { thoughtMark = nil; return true }
            if multiTranslate != nil { multiTranslate = nil; return true }
            if translateShown { translateShown = false; return true }
            if tocPopoverShown { tocPopoverShown = false; return true }
            if listenPopoverShown { listenPopoverShown = false; return true }
            if typesetShown { typesetShown = false; return true }
            if moreShown { moreShown = false; return true }
            if panelOpen { withAnimation(YYMotion.standard) { panelOpen = false }; return true }
            return false
        default:
            return false
        }
    }
    #endif

    private func currentTranscriptWindow() -> String {
        let lines = displayedLines
        guard !lines.isEmpty else { return "" }
        let idx = activeLineIndex(in: lines, at: player.time) ?? 0
        let lo = max(0, idx - 4)
        let hi = min(lines.count - 1, idx + 4)
        return lines[lo...hi].map(\.text).joined(separator: "\n")
    }

    private func syncMediaReaderDocument() {
        let lines = displayedLines
        let mediaLines = MediaReaderHTMLBuilder.buildAudiobookLines(from: lines)
        var creditParts = [player.summary.title]
        if let author = player.summary.authors.first, !author.isEmpty { creditParts.append(author) }
        let chapterNum: String? = player.chapters.count > 1
            ? String(format: "%02d", player.chapter + 1)
            : nil
        let doc = MediaReaderDocument(
            docKey: "ab-\(player.bookID)-ch\(player.chapter)-\(player.hasMap ? "map" : "asr")",
            kind: .audiobook,
            section: UInt32(max(0, player.chapter)),
            lang: "zh-CN",
            kicker: creditParts.joined(separator: " · "),
            title: player.title(player.chapter),
            subtitle: "",
            isSoloPodcast: false,
            chapterNumber: chapterNum,
            lines: mediaLines
        )
        let pairedID = player.hasMap ? player.heardBookID : nil
        let pairedDetail = pairedID.flatMap { try? library.core.book(id: $0) }
        let pairedSummary = pairedID.flatMap { library.book($0) } ?? pairedDetail?.summary
        readerController.syncCompanionHost(
            library: library,
            bookID: pairedDetail != nil ? (pairedID ?? player.bookID) : player.bookID,
            summary: pairedSummary ?? player.summary,
            detail: pairedDetail,
            chapterTitle: player.title(player.chapter),
            mediaContext: pairedDetail != nil ? nil : { (player.summary.title, currentTranscriptWindow()) }
        )
        readerController.syncDocument(doc, viewportWidth: stageSize.width)
        syncMediaReaderPlayback()
        reloadMarksAndVocab()
    }

    private func syncMediaReaderPlayback() {
        let lines = displayedLines
        guard !lines.isEmpty else {
            readerController.syncPlayback(activeIndex: nil, elapsedMs: 0, durationMs: 0, playing: false)
            return
        }
        let idx = activeLineIndex(in: lines, at: player.time)
        let elapsedMs: Double
        let durationMs: Double
        if let idx, lines.indices.contains(idx) {
            let line = lines[idx]
            durationMs = max(800, (line.endSec - line.startSec) * 1000)
            elapsedMs = max(0, (player.time - line.startSec) * 1000)
        } else {
            elapsedMs = 0
            durationMs = 1500
        }
        readerController.syncPlayback(activeIndex: idx, elapsedMs: elapsedMs, durationMs: durationMs, playing: player.isPlaying)
    }

    private func captureCurrentSentenceMark() {
        let lines = displayedLines
        guard let idx = activeLineIndex(in: lines, at: player.time), lines.indices.contains(idx) else {
            player.addBookmark()
            return
        }
        let line = lines[idx]
        let start = TextPoint(sentence: UInt32(idx), offset: 0)
        let end = TextPoint(sentence: UInt32(idx), offset: UInt32(max(1, line.text.utf16.count)))
        if let _ = try? library.core.addMark(
            book: player.bookID,
            section: UInt32(max(0, player.chapter)),
            start: start,
            end: end,
            text: line.text,
            style: .yellow,
            note: nil
        ) {
            reloadMarksAndVocab()
            player.toast = Library.Toast(icon: "scissors", title: String(localized: "已摘录当前句并绑定原声"), detail: MediaReaderHTMLBuilder.formatClock(line.startSec))
        }
    }

    var body: some View {
        #if os(macOS)
        macBody
        #else
        iosBody
        #endif
    }

    // MARK: - macOS Unified Reader Body

    #if os(macOS)
    private var macBody: some View {
        let maxPanel = max(272.0, min(520.0, Double(windowWidth) * 0.48))
        let sideWidth = min(max(panelWidth, 272.0), maxPanel)
        let companionDockedInset = companionLayout.dockedPageInset

        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                macPage
                    .padding(.trailing, companionDockedInset)
                    .animation(
                        companionLayout.isResizing || YYMotion.reduce
                            ? nil
                            : .spring(duration: 0.36, bounce: 0.04),
                        value: companionDockedInset
                    )
                if panelOpen, sideTab != .companion {
                    YYResizeHandle(width: $panelWidth, minWidth: 272, maxWidth: maxPanel, defaultWidth: 310, chrome: .floatingCard)
                        .padding(.top, 6)
                        .padding(.bottom, 14)
                    macSidePanel
                        .frame(width: sideWidth)
                        .padding(.trailing, 14)
                        .padding(.bottom, 14)
                        .padding(.top, 6)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            MacCompanionDeck(
                layout: companionLayout,
                paper: paper,
                tint: tint,
                onClose: { panelOpen = false }
            ) {
                CompanionPanel(
                    model: readerController,
                    layout: companionLayout,
                    onOpenSettings: { openSettings() }
                ) {
                    panelOpen = false
                }
            }
        }
        .animation(YYMotion.standard, value: panelOpen && sideTab != .companion)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            windowWidth = size.width
            companionLayout.updateContainerSize(size)
        }
        .onChange(of: panelOpen && sideTab == .companion) { _, open in
            companionLayout.setOpen(open)
        }
        .background(paper.bg.ignoresSafeArea())
        .preferredColorScheme(paper.isDark ? .dark : .light)
        .tint(tint.accent)
        .overlay { MacReaderBrightnessOverlay(paper: paper) }
        .background {
            Group {
                Button("加书签") { player.addBookmark() }.keyboardShortcut("d")
                Button("目录") {
                    withAnimation(YYMotion.standard) {
                        if panelOpen, sideTab == .chapters { panelOpen = false } else { sideTab = .chapters; panelOpen = true }
                    }
                }.keyboardShortcut("t", modifiers: [.command, .option])
                Button("笔记") {
                    withAnimation(YYMotion.standard) {
                        if panelOpen, sideTab == .notes { panelOpen = false } else { sideTab = .notes; panelOpen = true }
                    }
                }.keyboardShortcut("n", modifiers: [.command, .option])
                Button("书伴") {
                    withAnimation(YYMotion.standard) {
                        if panelOpen, sideTab == .companion { panelOpen = false } else { sideTab = .companion; panelOpen = true }
                    }
                }.keyboardShortcut("j", modifiers: [.command])
                Button("搜索") {
                    withAnimation(YYMotion.quick) {
                        if listenOnly { listenOnly = false }
                        readerController.searchShown.toggle()
                    }
                }.keyboardShortcut("f", modifiers: [.command])
                Button("下一个搜索结果") {
                    if readerController.searchShown { readerController.stepSearchHit(forward: true) }
                }.keyboardShortcut("g", modifiers: [.command])
                Button("上一个搜索结果") {
                    if readerController.searchShown { readerController.stepSearchHit(forward: false) }
                }.keyboardShortcut("g", modifiers: [.command, .shift])
                Button("增大字号") {
                    appearance.update { $0.fontSize = min(34, $0.fontSize + 1) }
                }.keyboardShortcut("+", modifiers: [.command])
                Button("减小字号") {
                    appearance.update { $0.fontSize = max(12, $0.fontSize - 1) }
                }.keyboardShortcut("-", modifiers: [.command])
            }
            .hidden()
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "1234")) { press in
            guard let digit = Int(press.characters),
                  (1...MarkStyle.colours.count).contains(digit) else { return .ignored }
            let style = MarkStyle.colours[digit - 1]
            if readerController.selection != nil {
                _ = readerController.mark(style, note: nil)
                return .handled
            }
            if let open = readerController.openMark {
                if open.mark.style == style {
                    readerController.deleteMark(open.mark.coreMark)
                } else {
                    readerController.setStyle(style, of: open.mark.coreMark)
                }
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.space) { player.togglePlay(); return .handled }
        .onKeyPress(.escape) {
            if thoughtMark != nil { thoughtMark = nil; return .handled }
            if multiTranslate != nil { multiTranslate = nil; return .handled }
            if translateShown { translateShown = false; return .handled }
            if readerController.searchShown { readerController.closeSearch(); return .handled }
            if readerController.selection != nil || readerController.openMark != nil || readerController.lookup != nil || readerController.sentenceTranslation != nil {
                readerController.dismissCards()
                return .handled
            }
            if tocPopoverShown { tocPopoverShown = false; return .handled }
            if listenPopoverShown { listenPopoverShown = false; return .handled }
            if typesetShown { typesetShown = false; return .handled }
            if moreShown { moreShown = false; return .handled }
            if panelOpen { withAnimation(YYMotion.standard) { panelOpen = false }; return .handled }
            return .ignored
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let forward = press.key == .rightArrow
            if player.hasMap, !press.modifiers.contains(.shift) {
                player.step(forward: forward)
            } else {
                player.skip(forward ? AudiobookPlayer.ahead : -AudiobookPlayer.back)
            }
            return .handled
        }
        .focusable()
        .focusEffectDisabled()
        .navigationTitle(player.summary.title)
        .toolbar { macToolbar }
        .yyHideWindowToolbarChrome()
        .trafficLights(x: 24)
        .audiobookSheets(library)
        .sheet(isPresented: $settingsShown) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("这本录音设置")
                        .font(.yy(size: 14, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                    Spacer()
                    Button("完成") { settingsShown = false }
                        .buttonStyle(.plain)
                        .font(.yy(size: 12.5, weight: .semibold))
                        .foregroundStyle(tint.accent)
                }
                ScrollView {
                    RecordingSettings(player: player)
                }
                .scrollIndicators(.never)
            }
            .padding(16)
            .frame(width: 420, height: 420)
            .background(YYColor.bg)
        }
        .task(id: "\(player.bookID)#\(player.chapter)#\(player.hasMap)#\(player.heardBookID ?? "")") {
            wireReaderCallbacks()
            syncChapterTextAndInitialMode()
            syncMediaReaderDocument()
        }
        .onChange(of: displayedLines) { _, _ in
            syncMediaReaderDocument()
        }
        .onChange(of: player.time) { _, _ in
            syncMediaReaderPlayback()
        }
        .onChange(of: player.isPlaying) { _, _ in
            syncMediaReaderPlayback()
        }
        .onChange(of: appearance.settings) { _, _ in
            readerController.syncAppearance()
        }
        .onChange(of: audioFocus) { _, on in
            readerController.audioFocus = on
        }
        .onReceive(NotificationCenter.default.publisher(for: Audiobooks.timingsChanged)) { note in
            if let id = note.object as? String, id != player.bookID { return }
            if player.hasMap {
                cachedSyncedLines = player.syncedLines(forChapter: player.chapter)
            }
            syncMediaReaderDocument()
        }
        .onReceive(NotificationCenter.default.publisher(for: .vocabChanged)) { _ in
            reloadMarksAndVocab()
        }
        .onReceive(NotificationCenter.default.publisher(for: .fontsChanged)) { _ in
            readerController.syncFontsToWebView()
        }
        .sheet(item: $thoughtMark) { mark in
            ThoughtSheet(
                mark: mark,
                subtitle: player.title(Int(mark.section)),
                onCopy: { readerController.copyText($0) },
                onStyleChange: { readerController.setStyle($0, of: mark) }
            ) { text in
                readerController.onUpdateMarkNote?(mark, text)
                thoughtMark = nil
            } cancel: {
                thoughtMark = nil
            }
        }
        .yySystemTranslationRunner(readerController.translator)
        .sheet(item: $webSearchSheet) { req in
            WebSearchSheetView(
                core: library.core,
                request: req,
                onClipToNote: { snippet in
                    TranslatePrefs.copyToClipboard(snippet)
                    player.toast = Library.Toast(icon: "square.and.pencil", title: String(localized: "已摘录查词记录"), detail: req.query)
                },
                onClose: { webSearchSheet = nil }
            )
            .frame(width: 820, height: 640)
            .background(MacPaperSize(width: 820, height: 640))
            .buttonStyle(.automatic)
            .paperWindow()
        }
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
        .sheet(isPresented: $pickingBook) {
            AudiobookBookPicker(library: library, chosen: nil) { book in
                pairWithEbook(book)
            }
            .paperWindow()
        }
        .shadowingPracticeHost(request: Binding(
            get: { shadowingRequest },
            set: { next in
                if next == nil { ShadowingSpeaker.shared.stopSpeech() }
                shadowingRequest = next
            }
        ))
        .onDisappear {
            ShadowingSpeaker.shared.stopSpeech()
            companionLayout.setOpen(false)
            cancelCapsuleHoverTasks()
        }
    }

    private var macPage: some View {
        ZStack {
            if listenOnly {
                audiobookCoverStage
                    .transition(.opacity)
            } else {
                audiobookTextCanvas
                    .transition(.opacity)
            }
        }
        .animation(YYMotion.standard, value: listenOnly)
        .overlay(alignment: .top) {
            toast
                .padding(.top, 56)
                .yyToastMotion(value: player.toast?.id)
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
                            player.toast = Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: String(localized: "可直接粘贴至想法"))
                        },
                        onSaveVocab: { word, meaning in
                            _ = try? library.core.addWord(
                                word: word,
                                phonetic: nil,
                                meaning: meaning,
                                book: player.bookID,
                                section: UInt32(max(0, player.chapter)),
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
                    .padding(.top, 60)
                    .padding(.trailing, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            // Quiet single-line reading footer shown while the floating capsule is tucked away.
            if barAway, !listenOnly {
                let (at, of) = player.inChapter
                HStack(spacing: 12) {
                    Text(player.title(player.chapter))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 12)
                    Text("\(AudiobookPlayer.clock(at)) / \(AudiobookPlayer.clock(of)) · \(String(localized: "全书还剩 \(Audiobook.length(player.remaining))"))\(downloaded)")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.yy(size: 11))
                .foregroundStyle(paper.ink2.opacity(0.8))
                .padding(.horizontal, 28)
                .padding(.bottom, 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let e = player.elsewhere {
                    ElsewhereCard(elsewhere: e, tint: tint, listened: true, stay: { player.elsewhere = nil }, jump: { player.jumpElsewhere() })
                        .frame(width: 396)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                sleepReturn
                noticeLine
                waitingLine
                if let failure = player.failure {
                    Text(failure)
                        .font(.yy(size: 11.5))
                        .foregroundStyle(YYColor.danger)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(YYColor.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(YYColor.line, lineWidth: 0.5))
                        .transition(.opacity)
                }
                if !barAway {
                    macBottomCapsule
                        .onHover { over in
                            capsuleHovered = over
                            syncCapsuleHoverState()
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 18)
            .animation(YYMotion.layout, value: barAway)
            .animation(YYMotion.standard, value: player.elsewhere == nil)
            .animation(YYMotion.standard, value: player.sleepReturn != nil)
            .animation(YYMotion.standard, value: player.notice?.text)
            .animation(YYMotion.quick, value: player.waiting)
            .animation(YYMotion.standard, value: player.failure)
        }
        .overlay(alignment: .bottom) {
            ReaderMediaBottomHoverSensor { inside in
                if bottomEdgeHovered != inside {
                    bottomEdgeHovered = inside
                    syncCapsuleHoverState()
                }
            }
            .frame(height: 88)
            .onChange(of: player.isPlaying) { _, playing in
                if playing { triggerBriefCapsulePeek(seconds: 2.2) }
            }
            .onChange(of: listenPopoverShown) { _, shown in
                if !shown { syncCapsuleHoverState() }
            }
            .onChange(of: tocPopoverShown) { _, shown in
                if !shown { syncCapsuleHoverState() }
            }
            .onChange(of: capsulePinned) { _, pinned in
                if pinned { cancelCapsuleHoverTasks() } else { syncCapsuleHoverState() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.yyButtonOnPaper, paper.id == "sage")
    }

    @ToolbarContentBuilder
    private var macToolbar: some ToolbarContent {
        ShelfButtonToolbar(liquid: liquid, ink: paper.ink, glass: paper.glass, line: paper.line) {
            openWindow(id: "library")
        }

        ToolbarItem(placement: .principal) {
            Button {
                withAnimation(YYMotion.standard) {
                    if panelOpen, sideTab == .chapters {
                        panelOpen = false
                    } else {
                        sideTab = .chapters
                        panelOpen = true
                    }
                }
            } label: {
                VStack(spacing: 1) {
                    Text(player.summary.title)
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(paper.ink)
                    HStack(spacing: 4) {
                        Text(player.title(player.chapter))
                            .foregroundStyle(paper.ink2)
                        Text("·")
                            .foregroundStyle(paper.ink2.opacity(0.6))
                        Text("\(bookPercent)%")
                            .foregroundStyle(paperAccent)
                            .fontWeight(.semibold)
                            .contentTransition(.numericText(value: Double(bookPercent)))
                            .animation(YYMotion.quick, value: bookPercent)
                        Image(systemName: "chevron.down")
                            .font(.yy(size: 8.5, weight: .semibold))
                            .foregroundStyle(paper.ink2.opacity(0.65))
                            .rotationEffect(.degrees(panelOpen ? 180 : 0))
                            .animation(YYMotion.quick, value: panelOpen)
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
                    panelOpen ? paperAccent.opacity(paper.isDark ? 0.16 : 0.10) : .clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .help(String(localized: "展开章节与书签 ⌘⌥T"))
        }
        .withoutGlass()

        ToolbarItem(placement: .primaryAction) {
            macToolCapsule
        }
        .withoutGlass()
    }

    private var macToolCapsule: some View {
        HStack(spacing: MacToolbar.toolSpacing) {
            macTool(
                player.isPlaying ? String(localized: "暂停") : String(localized: "播放"),
                player.isPlaying ? "pause.fill" : "play.fill",
                help: player.isPlaying ? String(localized: "暂停 空格") : String(localized: "播放 空格"),
                on: player.isPlaying
            ) {
                player.togglePlay()
            }

            macTool(
                String(localized: "封面只听"),
                "headphones",
                help: listenOnly ? String(localized: "切回文稿阅读") : String(localized: "切换纯听封面模式"),
                on: listenOnly
            ) {
                withAnimation(YYMotion.standard) { listenOnly.toggle() }
            }

            GlassToolDivider(color: paper.line)

            macTool(
                String(localized: "目录"),
                "list.bullet",
                help: String(localized: "章节与书签 ⌘⌥T"),
                on: panelOpen && (sideTab == .chapters || sideTab == .bookmarks)
            ) {
                withAnimation(YYMotion.standard) {
                    if panelOpen && (sideTab == .chapters || sideTab == .bookmarks) {
                        panelOpen = false
                    } else {
                        sideTab = .chapters
                        panelOpen = true
                    }
                }
            }

            macTool(
                String(localized: "搜索"),
                "magnifyingglass",
                help: String(localized: "文稿搜索 ⌘F"),
                on: readerController.searchShown
            ) {
                withAnimation(YYMotion.quick) {
                    if listenOnly { listenOnly = false }
                    if readerController.searchShown {
                        readerController.closeSearch()
                    } else {
                        readerController.searchShown = true
                    }
                }
            }

            macTool(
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
                    audioFocusKey: "audiobook.audioFocus",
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
            macTool(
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
                        if listenOnly && mode != .off { withAnimation(YYMotion.standard) { listenOnly = false } }
                        readerController.setTranslateMode(mode)
                        translateShown = false
                    },
                    onSelectTargetLang: { code in
                        if listenOnly { withAnimation(YYMotion.standard) { listenOnly = false } }
                        readerController.selectTranslateTargetLang(code)
                        translateShown = false
                    },
                    onSelectEngine: { engineID in
                        if listenOnly { withAnimation(YYMotion.standard) { listenOnly = false } }
                        readerController.selectBilingualEngine(engineID)
                        translateShown = false
                    }
                )
                .presentationBackground(YYColor.card)
            }

            GlassToolDivider(color: paper.line)

            macTool(
                String(localized: "书伴"),
                "sparkle",
                help: String(localized: "书伴 AI（自动同步当前听到的内容） ⌘J"),
                on: panelOpen && sideTab == .companion
            ) {
                withAnimation(YYMotion.standard) {
                    if panelOpen && sideTab == .companion {
                        panelOpen = false
                    } else {
                        sideTab = .companion
                        panelOpen = true
                    }
                }
            }

            macTool(
                String(localized: "笔记"),
                nil,
                asset: "tab-notes",
                help: String(localized: "笔记与原声划线 ⌘⌥N"),
                on: panelOpen && sideTab == .notes
            ) {
                withAnimation(YYMotion.standard) {
                    if panelOpen && sideTab == .notes {
                        panelOpen = false
                    } else {
                        sideTab = .notes
                        panelOpen = true
                    }
                }
            }

            macTool(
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
                macMorePopover
                    .presentationBackground(YYColor.card)
            }
        }
        .padding(.horizontal, MacToolbar.capsulePadX)
        .frame(height: MacToolbar.capsuleHeight)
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
        .accessibilityLabel("有声书工具")
    }

    private func macTool(
        _ title: String,
        _ symbol: String?,
        asset: String? = nil,
        help: String,
        on: Bool,
        loading: Bool = false,
        loadingText: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let accent = ReaderMediaPalette.accent(for: paper, tint: tint)
        return GlassTool(
            title: title,
            symbol: symbol,
            asset: asset,
            help: help,
            on: on,
            loading: loading,
            loadingText: loadingText,
            accent: accent,
            soft: ReaderMediaPalette.accentWash(for: paper, tint: tint),
            ink: paper.ink,
            action: action
        )
    }

    private var macMorePopover: some View {
        AudiobookMorePopover(
            library: library,
            player: player,
            appearance: appearance,
            listenOnly: $listenOnly,
            sleepName: sleepName,
            paperAccent: paperAccent,
            isLiveTranscribing: isLiveTranscribing,
            hasLines: !displayedLines.isEmpty,
            hasEbooksOnShelf: hasEbooksOnShelf,
            onExportNotes: mediaMarks.isEmpty ? nil : { exportAudiobookNotes() },
            onOpenRecordingSettings: {
                moreShown = false
                settingsShown = true
            },
            onOpenLinkedEbook: { ebook in
                moreShown = false
                if library.open(ebook, nil) {
                    openWindow(id: "reader", value: ebook.id)
                }
            },
            onToggleLiveTranscript: {
                moreShown = false
                if isLiveTranscribing {
                    Audiobooks.shared?.cancelLiveChapterTranscript(bookID: player.summary.id, chapter: player.chapter)
                } else {
                    withAnimation(YYMotion.standard) { listenOnly = false }
                    startCurrentChapterTranscript(forceRestart: !displayedLines.isEmpty)
                }
            },
            onSelectTranscriptLanguage: { code in
                moreShown = false
                Audiobooks.shared?.setTranscriptLanguage(code, for: player.summary.id)
                withAnimation(YYMotion.standard) { listenOnly = false }
                startCurrentChapterTranscript(forceRestart: true)
            },
            onPairEbook: {
                moreShown = false
                if let ebook = library.ebook(for: player.summary) {
                    pairWithEbook(ebook)
                } else {
                    withAnimation(YYMotion.standard) { listenOnly = false }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        pickingBook = true
                    }
                }
            },
            dismiss: { moreShown = false }
        )
    }

    private var macBottomCapsule: some View {
        let (at, of) = player.inChapter
        let sub = "\(AudiobookPlayer.clock(scrubbing ?? at)) / \(AudiobookPlayer.clock(of)) · \(Self.rate(player.rate))"
        return ReaderMediaBottomCapsule(
            paper: paper,
            tint: tint,
            isPlaying: player.isPlaying,
            title: player.title(player.chapter),
            subtitle: sub,
            progress: chapterFraction,
            tocHelp: String(localized: "快捷目录"),
            prevHelp: player.hasMap ? String(localized: "上一句 ←") : String(localized: "后退 15 秒 ←"),
            nextHelp: player.hasMap ? String(localized: "下一句 →") : String(localized: "前进 30 秒 →"),
            tocPopoverShown: $tocPopoverShown,
            popoverShown: $listenPopoverShown,
            onPrev: {
                if player.hasMap { player.step(forward: false) }
                else { player.skip(-AudiobookPlayer.back) }
            },
            onTogglePlay: { player.togglePlay() },
            onNext: {
                if player.hasMap { player.step(forward: true) }
                else { player.skip(AudiobookPlayer.ahead) }
            },
            tocPopoverContent: {
                macQuickChaptersPopover
            }
        ) {
            AudiobookListenCard(
                player: player,
                appearance: appearance,
                listenOnly: $listenOnly,
                downloadedSuffix: downloaded,
                sleepLabel: sleepName,
                canPairEbook: !player.hasMap && hasEbooksOnShelf,
                scrubberRow: AnyView(macPopoverScrubberStrip),
                onOpenRecordingSettings: {
                    listenPopoverShown = false
                    settingsShown = true
                },
                onOpenShadowing: ShadowingFeature.enabled && !displayedLines.isEmpty ? {
                    listenPopoverShown = false
                    openAudiobookChapterShadowing()
                } : nil,
                onPairEbook: {
                    listenPopoverShown = false
                    if let ebook = library.ebook(for: player.summary) {
                        pairWithEbook(ebook)
                    } else {
                        withAnimation(YYMotion.standard) { listenOnly = false }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            pickingBook = true
                        }
                    }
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
    }

    private var macPopoverScrubberStrip: some View {
        let (at, of) = player.inChapter
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(player.title(player.chapter))
                    .font(.yy(size: 11.5, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(AudiobookPlayer.clock(scrubbing ?? at)) / \(AudiobookPlayer.clock(of))")
                    .font(.yy(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
            }
            HStack(spacing: 8) {
                Button { player.skip(-AudiobookPlayer.back) } label: {
                    Text("-15s")
                        .font(.yy(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .background(YYColor.inset.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(String(localized: "后退 15 秒"))

                scrubber
                    .frame(height: 24)

                Button { player.skip(AudiobookPlayer.ahead) } label: {
                    Text("+30s")
                        .font(.yy(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(YYColor.t2)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .background(YYColor.inset.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(String(localized: "前进 30 秒"))
            }
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var macSidePanel: some View {
        switch sideTab {
        case .companion:
            EmptyView()

        case .notes:
            MediaNotesPanel(
                paper: paper,
                tint: tint,
                marks: mediaMarks,
                vocabWords: bookVocab,
                onJumpMark: { mark in
                    let targetCh = Int(mark.section)
                    if targetCh != player.chapter {
                        player.go(toChapter: targetCh)
                    }
                    if let sec = mark.startSec {
                        player.seek(to: sec)
                    }
                    readerController.scrollToSentence(Int(mark.start.sentence), animated: true, align: "third", markAuto: true)
                },
                onEditNote: { mark in
                    thoughtMark = mark.coreMark
                },
                onShareMark: { mark in
                    shareAudiobookQuote(text: mark.text, note: mark.note, section: mark.section)
                },
                onExportNotes: { exportAudiobookNotes() },
                onDeleteMark: { mark in
                    try? library.core.deleteMark(book: player.bookID, id: mark.id)
                    reloadMarksAndVocab()
                },
                onClose: { withAnimation(YYMotion.standard) { panelOpen = false } }
            )
            .frame(maxHeight: .infinity, alignment: .top)

        case .chapters, .bookmarks:
            let tabs: [(SideTab, String)] = [
                (.chapters, String(localized: "章节")),
                (.bookmarks, String(localized: "书签")),
            ]
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    YYSegments(
                        items: tabs,
                        selection: $sideTab,
                        counts: [.chapters: player.chapters.count, .bookmarks: player.bookmarks.count],
                        small: true
                    )
                    Button {
                        withAnimation(YYMotion.standard) { panelOpen = false }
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
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

                Rectangle().fill(YYColor.line).frame(height: 0.5)

                if sideTab == .chapters {
                    ChapterColumn(player: player, embedded: true, showBookmarksSection: false)
                } else {
                    macBookmarksColumn
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .yyFloatCard(.rect(cornerRadius: YYRadius.card), shadow: paper.isDark ? YYShadow.floatDark : YYShadow.floatLight)
        }
    }

    private var macBookmarksColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if player.bookmarks.isEmpty {
                    Text("听到想记住的地方，按 ⌘D 或点工具栏书签按钮记一下。")
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.t3)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ForEach(Array(player.bookmarks.enumerated()), id: \.element.id) { idx, b in
                        Button {
                            player.seek(to: player.seconds(of: b))
                        } label: {
                            HStack {
                                Text(player.title(Int(b.section)))
                                    .font(.yy(size: 12, weight: .medium))
                                    .foregroundStyle(YYColor.t1)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(AudiobookPlayer.clock(Double(b.sentence) / 1000))
                                    .font(.yy(size: 10.5).monospacedDigit())
                                    .foregroundStyle(YYColor.t3)
                            }
                            .padding(.vertical, 9)
                            .contentShape(.rect)
                            .overlay(alignment: .top) {
                                if idx > 0 { Rectangle().fill(YYColor.line).frame(height: 0.5) }
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("删除", role: .destructive) { player.deleteBookmark(b) }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.never)
    }

    // MARK: Capsule Auto-Hide Hover Logic (Exact Match to `MacReaderView`)

    private var macQuickChaptersPopover: some View {
        let now = player.chapter
        let rows: [QuickTocRow] = player.chapters.enumerated().map { i, c in
            let isCur = i == now
            let isPast = i < now
            let progress: Double = isCur ? chapterFraction : (isPast ? 1.0 : 0.0)
            let sub: String = isCur
                ? String(localized: "还剩 \(AudiobookPlayer.clock(max(0, player.inChapter.of - player.inChapter.at)))")
                : AudiobookPlayer.clock(c.seconds)
            let tag: String? = if isCur {
                player.hasMap ? String(localized: "已对齐") : String(localized: "正在听")
            } else if isPast {
                String(localized: "已听完")
            } else if player.offDevice(chapter: i) {
                String(localized: "云端")
            } else {
                nil
            }
            return QuickTocRow(
                id: i,
                number: i + 1,
                badge: String(localized: "第 \(i + 1) 集"),
                title: player.title(i),
                subtitle: sub,
                statusTag: tag,
                progress: progress,
                depth: 0,
                isCurrent: isCur,
                isPast: isPast
            )
        }
        let listenedCount = min(player.chapters.count, max(1, now + 1))
        return ReaderQuickTocPopover(
            title: player.summary.title,
            unitLabel: String(localized: "集"),
            progressSummary: String(localized: "听过 \(listenedCount) / \(player.chapters.count) 集"),
            locateLabel: String(localized: "听到的地方 · 第 \(now + 1) 集"),
            rows: rows,
            tint: tint,
            onPinRight: {
                tocPopoverShown = false
                withAnimation(YYMotion.standard) {
                    sideTab = .chapters
                    panelOpen = true
                }
            }
        ) { row in
            player.go(toChapter: row.id)
            tocPopoverShown = false
        }
    }

    private func syncCapsuleHoverState() {
        let wantsOpen = bottomEdgeHovered || capsuleHovered || listenPopoverShown || tocPopoverShown
        if wantsOpen {
            unpeekTask?.cancel()
            unpeekTask = nil
            guard !peek, enterPeekTask == nil else { return }
            enterPeekTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                enterPeekTask = nil
                if bottomEdgeHovered || capsuleHovered || listenPopoverShown || tocPopoverShown {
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
                if !bottomEdgeHovered && !capsuleHovered && !listenPopoverShown && !tocPopoverShown {
                    withAnimation(YYMotion.layout) { peek = false }
                }
            }
        }
    }

    private func triggerBriefCapsulePeek(seconds: Double) {
        guard !capsulePinned, !listenOnly else { return }
        briefPeekTask?.cancel()
        withAnimation(YYMotion.layout) { peek = true }
        briefPeekTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            briefPeekTask = nil
            if !bottomEdgeHovered && !capsuleHovered && !listenPopoverShown && !tocPopoverShown {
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

    // MARK: - iOS Unified Reader Body

    #if os(iOS)
    private var iosBody: some View {
        VStack(spacing: 0) {
            // Compact reader top bar matching iOS Reader chrome
            HStack(spacing: 10) {
                Button("收起", systemImage: "chevron.down") { close?() }
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(paper.ink)
                    .frame(width: 38, height: 38)

                VStack(spacing: 1) {
                    Text(player.summary.title)
                        .font(.yy(size: 13.5, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .lineLimit(1)
                    Text("\(player.title(player.chapter)) · \(bookPercent)%")
                        .font(.yy(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(paper.ink2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                Button {
                    withAnimation(YYMotion.standard) { listenOnly.toggle() }
                } label: {
                    Image(systemName: listenOnly ? "doc.plaintext" : "headphones")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(listenOnly ? paperAccent : paper.ink)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel(listenOnly ? Text("显示原文") : Text("封面只听"))

                Button {
                    typesetShown = true
                } label: {
                    Text("Aa")
                        .font(.yy(size: 14, weight: .semibold))
                        .foregroundStyle(paper.ink)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel(Text("排版"))

                BookVolumeButton(
                    followSystem: player.followSystemVolume,
                    volume: player.bookVolume,
                    active: volumeShown
                ) {
                    volumeShown = true
                }

                Menu {
                    Button {
                        withAnimation(YYMotion.quick) {
                            if listenOnly { listenOnly = false }
                            readerController.searchShown.toggle()
                        }
                    } label: {
                        Label(String(localized: "搜索文稿"), systemImage: "magnifyingglass")
                    }

                    Menu {
                        Button(String(localized: "原文")) { readerController.setTranslateMode(.off) }
                        Button(String(localized: "双语对照")) {
                            if listenOnly { withAnimation(YYMotion.standard) { listenOnly = false } }
                            readerController.setTranslateMode(.bilingual)
                        }
                        Button(String(localized: "仅译文")) {
                            if listenOnly { withAnimation(YYMotion.standard) { listenOnly = false } }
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

                    if player.hasMap {
                        Button {
                            settingsShown = true
                        } label: {
                            Label(String(localized: "这本录音设置"), systemImage: "slider.horizontal.3")
                        }
                    } else {
                        if let ebook = library.ebook(for: player.summary) {
                            Button {
                                pairWithEbook(ebook)
                            } label: {
                                Label(String(localized: "换用《\(ebook.title)》原书正文"), systemImage: "link")
                            }
                        } else if hasEbooksOnShelf {
                            Button {
                                pickingBook = true
                            } label: {
                                Label(String(localized: "换用电子书原文"), systemImage: "link")
                            }
                        }

                        Button {
                            if isLiveTranscribing {
                                Audiobooks.shared?.cancelLiveChapterTranscript(bookID: player.summary.id, chapter: player.chapter)
                            } else {
                                withAnimation(YYMotion.standard) { listenOnly = false }
                                startCurrentChapterTranscript(forceRestart: !displayedLines.isEmpty)
                            }
                        } label: {
                            Label(
                                isLiveTranscribing ? String(localized: "停止转写本章") : (displayedLines.isEmpty ? String(localized: "转写本章文稿") : String(localized: "重新转写本章")),
                                systemImage: isLiveTranscribing ? "stop.circle" : "waveform"
                            )
                        }

                        Menu {
                            let currentCode = Audiobooks.shared?.transcriptLanguage(for: player.summary.id) ?? "auto"
                            ForEach(Audiobooks.transcriptLanguageOptions, id: \.code) { opt in
                                Button {
                                    Audiobooks.shared?.setTranscriptLanguage(opt.code, for: player.summary.id)
                                    withAnimation(YYMotion.standard) { listenOnly = false }
                                    startCurrentChapterTranscript(forceRestart: true)
                                } label: {
                                    if opt.code == currentCode {
                                        Label(opt.label, systemImage: "checkmark")
                                    } else {
                                        Text(opt.label)
                                    }
                                }
                            }
                        } label: {
                            let langLabel = Audiobooks.shared?.transcriptLanguageLabel(for: player.summary.id) ?? String(localized: "自动识别")
                            Label(String(localized: "识别语言：\(langLabel)"), systemImage: "globe")
                        }

                        let textJob = Audiobooks.shared?.textJobs[player.summary.id]
                        if Transcriber.available || textJob != nil {
                            Button {
                                if textJob == nil {
                                    Audiobooks.shared?.makeTextVersion(player.summary, library: library)
                                }
                            } label: {
                                Label(
                                    textJob.map { String(localized: "正在整本转文字书 \(Int(($0.fraction * 100).rounded()))%") } ?? String(localized: "整本转为文字书"),
                                    systemImage: "doc.plaintext"
                                )
                            }
                            .disabled(textJob != nil)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(paper.ink)
                        .frame(width: 30, height: 34)
                }
                .accessibilityLabel(Text("更多"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if listenOnly {
                ScrollView {
                    VStack(spacing: 0) {
                        audiobookCoverStage
                            .frame(minHeight: 330)
                        if let e = player.elsewhere {
                            ElsewhereCard(elsewhere: e, tint: tint, listened: true, stay: { player.elsewhere = nil }, jump: { player.jumpElsewhere() })
                                .padding(.horizontal, 20)
                                .padding(.bottom, 12)
                        }
                        VStack(spacing: 0) {
                            scrubber
                                .padding(.bottom, -8)
                            times
                            noticeLine
                            buttons
                                .padding(.vertical, 12)
                            waitingLine
                            if let failure = player.failure {
                                Text(failure).font(.footnote).foregroundStyle(YYColor.danger)
                            }
                        }
                        .padding(.horizontal, 22)
                        tiles
                            .padding(.horizontal, 22)
                        pairCard
                            .padding(.horizontal, 22)
                            .padding(.top, 14)
                            .padding(.bottom, 22)
                    }
                }
                .scrollIndicators(.never)
            } else {
                audiobookTextCanvas
                iosSlimPlayerBar
            }
        }
        .overlay(alignment: .top) { toast.padding(.top, 50).yyToastMotion(value: player.toast?.id) }
        .overlay(alignment: .bottom) { sleepReturn.padding(.horizontal, 16).padding(.bottom, 12).animation(YYMotion.standard, value: player.sleepReturn != nil && player.elsewhere == nil) }
        .sheet(isPresented: $typesetShown) {
            ReaderMediaTypesetCard(
                appearance: appearance,
                audioFocusKey: "audiobook.audioFocus",
                defaultAudioFocus: false
            )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .presentationBackground(YYColor.card)
        }
        .sheet(isPresented: $volumeShown) {
            AudiobookVolumeSheet(player: player)
        }
        .sheet(isPresented: $settingsShown) {
            ScrollView {
                RecordingSettings(player: player)
                    .padding(.horizontal, 16)
                    .padding(.top, YYUI.sheetCardTop)
                    .padding(.bottom, 16)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            .presentationBackground(YYColor.bg)
        }
        .sheet(item: $list) { kind in
            ChapterList(player: player, kind: Binding(get: { list ?? kind }, set: { list = $0 }))
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $pickingBook) {
            AudiobookBookPicker(library: library, chosen: nil) { book in
                pairWithEbook(book)
            }
        }
        .sheet(item: $multiTranslate) { req in
            MultiTranslateView(
                core: library.core,
                initialText: req.text,
                bookLanguage: req.bookLanguage,
                isPhone: true,
                onSaveThought: { translated in
                    TranslatePrefs.copyToClipboard(translated)
                    player.toast = Library.Toast(icon: "square.and.pencil", title: String(localized: "已复制译文"), detail: String(localized: "可直接粘贴至想法"))
                },
                onSaveVocab: { word, meaning in
                    _ = try? library.core.addWord(
                        word: word,
                        phonetic: nil,
                        meaning: meaning,
                        book: player.bookID,
                        section: UInt32(max(0, player.chapter)),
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
        .sheet(item: $thoughtMark) { mark in
            PhoneThoughtSheet(
                mark: mark,
                subtitle: player.title(Int(mark.section)),
                onCopy: { readerController.copyText($0) },
                onStyleChange: { readerController.setStyle($0, of: mark) }
            ) { text in
                readerController.onUpdateMarkNote?(mark, text)
                thoughtMark = nil
            } cancel: {
                thoughtMark = nil
            }
        }
        .sheet(isPresented: $iosCompanionOpen) {
            PhoneCompanion(model: readerController, onClose: { iosCompanionOpen = false })
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .yySystemTranslationRunner(readerController.translator)
        .sheet(isPresented: $iosNotesOpen) {
            MediaNotesPanel(
                paper: paper,
                tint: tint,
                marks: mediaMarks,
                vocabWords: bookVocab,
                onJumpMark: { mark in
                    iosNotesOpen = false
                    let targetCh = Int(mark.section)
                    if targetCh != player.chapter { player.go(toChapter: targetCh) }
                    if let sec = mark.startSec { player.seek(to: sec) }
                    readerController.scrollToSentence(Int(mark.start.sentence), animated: true, align: "third", markAuto: true)
                },
                onEditNote: { mark in
                    iosNotesOpen = false
                    thoughtMark = mark.coreMark
                },
                onShareMark: { mark in
                    iosNotesOpen = false
                    shareAudiobookQuote(text: mark.text, note: mark.note, section: mark.section)
                },
                onExportNotes: { exportAudiobookNotes() },
                onDeleteMark: { mark in
                    try? library.core.deleteMark(book: player.bookID, id: mark.id)
                    reloadMarksAndVocab()
                },
                onClose: { iosNotesOpen = false }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .shadowingPracticeHost(request: Binding(
            get: { shadowingRequest },
            set: { next in
                if next == nil { ShadowingSpeaker.shared.stopSpeech() }
                shadowingRequest = next
            }
        ))
        .sheet(item: $webSearchSheet) { req in
            WebSearchSheetView(
                core: library.core,
                request: req,
                onClipToNote: { snippet in
                    TranslatePrefs.copyToClipboard(snippet)
                    player.toast = Library.Toast(icon: "square.and.pencil", title: String(localized: "已摘录查词记录"), detail: req.query)
                },
                onClose: { webSearchSheet = nil }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .buttonStyle(.plain)
        .foregroundStyle(paper.ink)
        .background(paper.bg.ignoresSafeArea())
        .preferredColorScheme(paper.isDark ? .dark : .light)
        .tint(tint.accent)
        .audiobookSheets(library)
        .task(id: "\(player.bookID)#\(player.chapter)#\(player.hasMap)#\(player.heardBookID ?? "")") {
            wireReaderCallbacks()
            syncChapterTextAndInitialMode()
            syncMediaReaderDocument()
        }
        .onChange(of: displayedLines) { _, _ in
            syncMediaReaderDocument()
        }
        .onChange(of: player.time) { _, _ in
            syncMediaReaderPlayback()
        }
        .onChange(of: player.isPlaying) { _, _ in
            syncMediaReaderPlayback()
        }
        .onChange(of: appearance.settings) { _, _ in
            readerController.syncAppearance()
        }
        .onChange(of: audioFocus) { _, on in
            readerController.audioFocus = on
        }
        .onReceive(NotificationCenter.default.publisher(for: Audiobooks.timingsChanged)) { note in
            if let id = note.object as? String, id != player.bookID { return }
            if player.hasMap {
                cachedSyncedLines = player.syncedLines(forChapter: player.chapter)
            }
            syncMediaReaderDocument()
        }
        .onReceive(NotificationCenter.default.publisher(for: .vocabChanged)) { _ in
            reloadMarksAndVocab()
        }
        .onReceive(NotificationCenter.default.publisher(for: .fontsChanged)) { _ in
            readerController.syncFontsToWebView()
        }
    }

    private var iosSlimPlayerBar: some View {
        VStack(spacing: 4) {
            scrubber
                .padding(.bottom, -14)
            times
            HStack(spacing: 12) {
                Button { list = .chapters } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 34, height: 34)
                }
                Button { player.addBookmark() } label: {
                    Image(systemName: "bookmark")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 34, height: 34)
                }
                Spacer()
                Button { player.skip(-AudiobookPlayer.back) } label: {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 18))
                        .frame(width: 34, height: 34)
                }
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(paper.onMain)
                        .frame(width: 44, height: 44)
                        .background(tint.play(on: paper), in: .circle)
                }
                Button { player.skip(AudiobookPlayer.ahead) } label: {
                    Image(systemName: "goforward.30")
                        .font(.system(size: 18))
                        .frame(width: 34, height: 34)
                }
                Spacer()
                sleepMenu
            }
            .foregroundStyle(paper.ink)
            .padding(.top, 2)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(paper.bg)
        .overlay(alignment: .top) { Rectangle().fill(paper.line).frame(height: 0.5) }
    }
    #endif

    // MARK: - Listen-Only Stage (Unified Minimalist Cover)

    private var audiobookCoverStage: some View {
        let lines = focusCueLines(at: player.time)
        let hasText = !displayedLines.isEmpty
        let chapter = player.title(player.chapter)
        return ReaderMediaListenOnlyCover(
            paper: paper,
            title: chapter.isEmpty ? player.summary.title : chapter,
            lines: lines,
            emptyHint: String(localized: "轻按下方播放开始听书"),
            onSeekPrev: hasText ? {
                if let idx = activeLineIndex(in: displayedLines, at: player.time), idx > 0 {
                    player.seek(to: displayedLines[idx - 1].startSec)
                }
            } : nil,
            onSeekNext: hasText ? {
                if let idx = activeLineIndex(in: displayedLines, at: player.time), idx + 1 < displayedLines.count {
                    player.seek(to: displayedLines[idx + 1].startSec)
                }
            } : nil,
            onShowText: {
                withAnimation(YYMotion.standard) { listenOnly = false }
                if !hasText && !player.hasMap && !isLiveTranscribing && Transcriber.available {
                    startCurrentChapterTranscript()
                }
            }
        )
    }

    // MARK: - Unified WebView Reading Canvas (Real `reader.js` + Full Reader Superpowers + Craft Overlays)

    private var audiobookTextCanvas: some View {
        let lines = displayedLines
        let activeIdx = activeLineIndex(in: lines, at: player.time)
        let showStatusStrip = activeAlignmentJob != nil || isLiveTranscribing

        return Group {
            if lines.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let alignJob = activeAlignmentJob {
                            alignmentProgressBar(alignJob)
                        } else if isLiveTranscribing {
                            liveTranscriptProgressBar
                        }
                        emptyTextPaperPrompt
                    }
                    .frame(maxWidth: appearance.maxContentWidth, alignment: .leading)
                    .padding(.horizontal, 44)
                    #if os(macOS)
                    .padding(.top, 82)
                    #else
                    .padding(.top, 36)
                    #endif
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
            } else {
                VStack(spacing: 0) {
                    // Non-overlapping editorial status strip shown ONLY while transcribing or aligning,
                    // pushing the WebView cleanly below it so the chapter heading is never covered.
                    if let alignJob = activeAlignmentJob {
                        audiobookTopStatusStrip {
                            alignmentProgressBar(alignJob)
                        }
                    } else if isLiveTranscribing {
                        audiobookTopStatusStrip {
                            liveTranscriptProgressBar
                        }
                    }

                    ZStack(alignment: .topLeading) {
                        MediaReaderWebHost(controller: readerController)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                stageSize = size
                                readerController.updateViewportWidth(size.width)
                            }

                        #if os(macOS)
                        MediaEdgeFeatherMasks(
                            paper: paper,
                            solidTopHeight: showStatusStrip ? 0 : 48,
                            topHeight: showStatusStrip ? 14 : 24
                        )
                        #else
                        MediaEdgeFeatherMasks(paper: paper)
                        #endif

                        if readerController.isUserDetached, let idx = activeIdx, lines.indices.contains(idx) {
                            let cur = lines[idx]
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
                                        paper: paper,
                                        tint: tint,
                                        direction: readerController.detachDirection,
                                        timeText: MediaReaderHTMLBuilder.formatClock(cur.startSec),
                                        snippet: cur.text,
                                        isPlaying: player.isPlaying,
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

                        // Real `Above` / `Beneath` anchored cards (matching `MacReaderView` pixel-for-pixel)
                        #if os(macOS)
                        let cardInsets = EdgeInsets(top: showStatusStrip ? 10 : 56, leading: 0, bottom: barAway ? 12 : 76, trailing: 0)
                        #else
                        let cardInsets = EdgeInsets(top: 10, leading: 0, bottom: 20, trailing: 0)
                        #endif

                        if let sel = readerController.selection {
                            GeometryReader { g in
                                SelectionCard(
                                    model: readerController,
                                    current: nil,
                                    thought: { startThoughtFromSelection(sel) },
                                    shadow: ShadowingFeature.enabled && !sel.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? {
                                        let ctx = lines[safe: sel.start.s]?.text
                                        openAudiobookSelectionShadowing(sel.text, contextSentence: ctx)
                                    } : nil,
                                    translate: {
                                        readerController.dismissCards()
                                        multiTranslate = MultiTranslateRequest(text: sel.text, bookLanguage: nil)
                                    },
                                    lookUp: WordLookup.query(fromSelection: sel.text) != nil ? {
                                        let ctx = lines[safe: sel.start.s]?.text ?? sel.text
                                        readerController.lookUpWord(sel.text, context: ctx, rect: sel.rect, start: sel.start, end: sel.end)
                                    } : nil,
                                    ask: {
                                        let anchor = readerController.captureCompanionAnchor(from: sel)
                                        openCompanion(quote: sel.text, anchor: anchor)
                                    },
                                    share: {
                                        shareAudiobookQuote(text: sel.text, note: nil, section: sel.section)
                                    },
                                    webSearch: { engine, query in openWebSearch(engine, query: query) }
                                )
                                .fixedSize()
                                .modifier(Above(rect: sel.rect, in: g.size, insets: cardInsets))
                            }
                            .transition(.opacity)
                        }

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
                                        let ctx = lines[safe: Int(coreMark.start.sentence)]?.text
                                        openAudiobookSelectionShadowing(coreMark.text, contextSentence: ctx)
                                    } : nil,
                                    translate: {
                                        readerController.dismissCards()
                                        multiTranslate = MultiTranslateRequest(text: coreMark.text, bookLanguage: nil)
                                    },
                                    lookUp: WordLookup.query(fromSelection: coreMark.text) != nil ? {
                                        let ctx = lines[safe: Int(coreMark.start.sentence)]?.text ?? coreMark.text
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
                                        openCompanion(quote: coreMark.text, anchor: cAnchor)
                                    },
                                    share: {
                                        shareAudiobookQuote(text: coreMark.text, note: coreMark.note, section: coreMark.section)
                                    },
                                    webSearch: { engine, query in openWebSearch(engine, query: query) }
                                )
                                .fixedSize()
                                .modifier(Above(rect: anchor, in: g.size, insets: cardInsets))
                                .opacity(readerController.markDragging ? 0 : 1)
                                .allowsHitTesting(!readerController.markDragging)
                                .animation(YYMotion.quick, value: readerController.markDragging)
                            }
                            .transition(.opacity)
                        }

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

                        if readerController.searchShown {
                            VStack {
                                HStack {
                                    Spacer()
                                    MediaFloatingSearchBar(paper: paper, tint: tint, controller: readerController)
                                        #if os(macOS)
                                        .padding(.top, showStatusStrip ? 10 : 58)
                                        #else
                                        .padding(.top, 10)
                                        #endif
                                        .padding(.trailing, 20)
                                }
                                Spacer()
                            }
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                        }
                    }
                }
                .onChange(of: showStatusStrip, initial: true) { _, showing in
                    #if os(macOS)
                    readerController.setTopInset(showing ? 20 : 82)
                    #else
                    readerController.setTopInset(showing ? 12 : 18)
                    #endif
                }
                .animation(YYMotion.standard, value: showStatusStrip)
            }
        }
        .animation(YYMotion.quick, value: readerController.selection != nil)
        .animation(YYMotion.quick, value: readerController.openMark?.mark.id)
        .animation(YYMotion.quick, value: readerController.lookup?.id)
        .animation(YYMotion.quick, value: readerController.searchShown)
    }

    private func audiobookTopStatusStrip<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
                .frame(maxWidth: appearance.maxContentWidth)
                .padding(.horizontal, 22)
                #if os(macOS)
                .padding(.top, 52)
                #else
                .padding(.top, 6)
                #endif
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
            Rectangle()
                .fill(paper.line.opacity(0.6))
                .frame(height: 0.5)
        }
        .background(paper.bg)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func alignmentProgressBar(_ job: Job) -> some View {
        let titleTag = job.bookTitle.isEmpty ? String(localized: "电子书") : "《\(job.bookTitle)》"
        let statusText: String = {
            if let problem = job.problem { return problem }
            if let dl = job.downloaded {
                return String(localized: "正在下载对齐模型 \(Int((dl * 100).rounded()))% · 可先继续听")
            }
            if !job.focusReady {
                return String(localized: "正在优先对齐本集与\(titleTag)原书正文…")
            }
            if job.totalChapters > 1 {
                return String(localized: "已切换\(titleTag)原书正文 · 后台对齐其余章节（\(job.alignedChapters)/\(job.totalChapters)）")
            }
            return String(localized: "正在精修\(titleTag)对齐进度…")
        }()
        let fraction: Double = {
            if let dl = job.downloaded { return dl }
            if job.total > 0 { return min(0.99, max(0.04, job.heard / job.total)) }
            return 0.08
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if job.problem != nil {
                    Image(systemName: "exclamationmark.circle")
                        .font(.yy(size: 12))
                        .foregroundStyle(YYColor.danger)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(statusText)
                    .font(.yy(size: 11.5))
                    .foregroundStyle(job.problem != nil ? YYColor.danger : paper.ink2)
                    .lineLimit(1)
                Spacer()
                Button(job.focusReady ? String(localized: "停止后台") : String(localized: "取消")) {
                    library.audiobooks.cancel()
                }
                .font(.yy(size: 11.5, weight: .medium))
                .foregroundStyle(paper.ink2)
                .buttonStyle(.plain)
            }
            if job.problem == nil {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(paper.line)
                        Capsule()
                            .fill(paperAccent)
                            .frame(width: g.size.width * min(1, max(0.03, fraction)))
                            .animation(YYMotion.standard, value: fraction)
                    }
                }
                .frame(height: 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(paper.ink.opacity(paper.isDark ? 0.05 : 0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var liveTranscriptProgressBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(liveStatus ?? String(localized: "正在本机转写本集文稿…"))
                    .font(.yy(size: 11.5))
                    .foregroundStyle(paper.ink2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                audiobookTranscriptLangMenu
                    .font(.yy(size: 11))
                Text("·")
                    .font(.yy(size: 11))
                    .foregroundStyle(paper.ink2.opacity(0.45))
                Button("取消") {
                    Audiobooks.shared?.cancelLiveChapterTranscript(bookID: player.summary.id, chapter: player.chapter)
                }
                .font(.yy(size: 11.5, weight: .medium))
                .foregroundStyle(paper.ink2)
                .buttonStyle(.plain)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(paper.line)
                    Capsule()
                        .fill(paperAccent)
                        .frame(width: g.size.width * min(1, max(0.03, liveFraction)))
                        .animation(YYMotion.standard, value: liveFraction)
                }
            }
            .frame(height: 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(paper.ink.opacity(paper.isDark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var audiobookTranscriptLangMenu: some View {
        let currentCode = Audiobooks.shared?.transcriptLanguage(for: player.summary.id) ?? "auto"
        let currentLabel = Audiobooks.shared?.transcriptLanguageLabel(for: player.summary.id) ?? String(localized: "自动识别")
        return Menu {
            ForEach(Audiobooks.transcriptLanguageOptions, id: \.code) { opt in
                Button {
                    Audiobooks.shared?.setTranscriptLanguage(opt.code, for: player.summary.id)
                    startCurrentChapterTranscript(forceRestart: true)
                } label: {
                    if opt.code == currentCode {
                        Label(opt.label, systemImage: "checkmark")
                    } else {
                        Text(opt.label)
                    }
                }
            }
            Divider()
            Button {
                startCurrentChapterTranscript(forceRestart: true)
            } label: {
                Label(String(localized: "重新识别本集"), systemImage: "arrow.clockwise")
            }
        } label: {
            HStack(spacing: 4) {
                Text(String(localized: "识别语言：\(currentLabel)"))
                Image(systemName: "chevron.down")
                    .font(.yy(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(paper.ink2)
        }
        .buttonStyle(.plain)
    }

    private var emptyTextPaperPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(isLiveTranscribing ? String(localized: "正在为本集生成同步文稿") : String(localized: "这本有声书还没有同步文字"))
                    .font(YYUI.serif(16, .semibold))
                    .foregroundStyle(paper.ink)
                Text(liveError ?? String(localized: "可以边听边在本机实时转写本集文字，或者配对书架上的同一本电子书，听到哪句书页就走到哪句。"))
                    .font(.yy(size: 12.5))
                    .foregroundStyle(liveError != nil ? YYColor.danger : paper.ink2)
                    .lineSpacing(4)
            }

            HStack(spacing: 10) {
                if !isLiveTranscribing {
                    Button {
                        startCurrentChapterTranscript()
                    } label: {
                        Label(String(localized: "开始转写本集"), systemImage: "waveform")
                    }
                    .buttonStyle(YYButtonStyle(kind: .raised, size: .small))
                    .disabled(!Transcriber.available)
                }

                if let ebook = library.ebook(for: player.summary) {
                    Button(String(localized: "配对《\(ebook.title)》")) {
                        library.pair(player.summary, with: ebook)
                    }
                    .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                } else if hasEbooksOnShelf {
                    Button("选择电子书配对") {
                        pickingBook = true
                    }
                    .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                }

                Button("切回封面只听") {
                    withAnimation(YYMotion.standard) { listenOnly = true }
                }
                .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
            }

            if !isLiveTranscribing {
                HStack(spacing: 12) {
                    audiobookTranscriptLangMenu
                        .font(.yy(size: 11.5))
                    Spacer()
                    if Audiobooks.shared?.textJobs[player.summary.id] == nil, Transcriber.available {
                        Button("整本转为文字书") {
                            Audiobooks.shared?.makeTextVersion(player.summary, library: library)
                        }
                        .font(.yy(size: 11.5))
                        .foregroundStyle(paperAccent)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(18)
        .background(paper.ink.opacity(paper.isDark ? 0.05 : 0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(paper.line, lineWidth: 0.5)
        )
    }

    // MARK: - Shared Parts & Controls

    @ViewBuilder private var toast: some View {
        if let t = player.toast {
            UndoToast(toast: t) { t.undo?(); player.toast = nil }
                .transition(UndoToast.transition)
                .task(id: t.id) {
                    await Library.waitToast(t)
                    if player.toast?.id == t.id { player.toast = nil }
                }
        }
    }

    @ViewBuilder private var sleepReturn: some View {
        if player.elsewhere == nil, let r = player.sleepReturn {
            let i = player.chapter(at: r.seconds)
            SleepReturnCard(when: SleepReturn.when(r.date), place: "\(ReaderModel.shortTitle(player.title(i))) \(AudiobookPlayer.clock(r.seconds - (player.chapters.indices.contains(i) ? player.chapters[i].start : 0)))") {
                player.answerSleepReturn(go: $0)
            }
            .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder private var noticeLine: some View {
        if let n = player.notice {
            Button { player.noticeAction() } label: {
                HStack(spacing: 6) {
                    Text(n.text).foregroundStyle(n.kind == .filling ? paper.ink2 : paperAccent)
                    if n.kind == .extra, let a = n.action {
                        Text("|").foregroundStyle(paper.ink2.opacity(0.6))
                        Text(a).foregroundStyle(paperAccent)
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(paper.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.line, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(n.action == nil)
            .transition(.opacity)
            .task(id: n.kind == .head ? n.extra : nil) {
                guard n.kind == .head else { return }
                try? await Task.sleep(for: .seconds(5))
                player.dismissNotice()
            }
        }
    }

    @ViewBuilder private var pairCard: some View {
        if let ebook = library.ebook(for: player.summary) {
            HStack(spacing: 10) {
                BookCover(book: ebook).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("书架上有《\(ebook.title)》电子书").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Text("合成以后听到哪句，书页就走到哪句").font(.system(size: 10)).foregroundStyle(YYColor.t3).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("合成") { library.pair(player.summary, with: ebook) }
                    .buttonStyle(YYButtonStyle(kind: .main, size: .small))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .yyCard()
        } else if !player.hasMap {
            TextVersionCard(library: library, summary: player.summary)
        }
    }

    /// The chapter scrubber: what's been heard, bookmarks as ticks, streaming segments, and draggable knob.
    private var scrubber: some View {
        let (at, of) = player.inChapter
        let start = player.chapters.indices.contains(player.chapter) ? player.chapters[player.chapter].start : 0
        let shown = scrubbing ?? at
        let marks = player.bookmarks.map { player.seconds(of: $0) - start }.filter { $0 >= 0 && $0 <= of }
        return GeometryReader { g in
            let x = { (t: Double) in of > 0 ? g.size.width * min(1, max(0, t / of)) : 0 }
            ZStack(alignment: .leading) {
                if player.streaming {
                    let here = player.hereInChapter
                    Path { p in p.move(to: CGPoint(x: 0, y: 2)); p.addLine(to: CGPoint(x: g.size.width, y: 2)) }
                        .stroke(YYColor.line, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 3]))
                        .frame(height: 4)
                    Capsule().fill(YYColor.inset).frame(width: x(here.down), height: 4)
                    Capsule().fill(YYColor.t1).frame(width: x(shown), height: 4)
                    ForEach(here.ticks, id: \.self) { t in
                        Rectangle().fill(YYColor.line).frame(width: 1, height: 10).offset(x: x(t))
                    }
                } else {
                    Capsule().fill(YYColor.inset).frame(height: 4)
                    Capsule().fill(YYColor.t1).frame(width: x(shown), height: 4)
                }
                ForEach(marks, id: \.self) { m in
                    RoundedRectangle(cornerRadius: 1).fill(YYColor.card).frame(width: 2, height: 6).offset(x: x(m) - 1)
                }
                Circle().fill(YYColor.t1)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(YYColor.card, lineWidth: 2.5).padding(-2.5))
                    .offset(x: x(shown) - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in scrubbing = of * min(1, max(0, v.location.x / max(1, g.size.width))) }
                .onEnded { _ in
                    if let s = scrubbing { player.seek(to: start + s) }
                    scrubbing = nil
                })
        }
        .frame(height: 36)
        .accessibilityElement()
        .accessibilityLabel("本集进度")
        .accessibilityValue(AudiobookPlayer.clock(at))
        .accessibilityAdjustableAction { d in player.skip(d == .increment ? AudiobookPlayer.ahead : -AudiobookPlayer.back) }
    }

    private var times: some View {
        let (at, of) = player.inChapter
        let left = player.remaining
        return HStack {
            Text(AudiobookPlayer.clock(scrubbing ?? at)).fontWeight(.medium).foregroundStyle(YYColor.t2)
            Spacer()
            #if os(iOS)
            Text("本集还剩 \(AudiobookPlayer.clock(of - at)) · 全书还剩 \(Audiobook.length(left))") + Text(downloaded)
            #else
            Text("本集还剩 \(AudiobookPlayer.clock(max(0, of - at)))")
            #endif
            Spacer()
            Text(AudiobookPlayer.clock(of)).fontWeight(.medium).foregroundStyle(YYColor.t2)
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(YYColor.t3)
    }

    private var downloaded: String {
        guard player.streaming else { return "" }
        let (have, total) = player.filesHere
        return have < total ? String(localized: " · 已下 \(have) / \(total) 集") : ""
    }

    @ViewBuilder private var waitingLine: some View {
        if let w = player.waiting {
            Text(ShareStream.shared.problem[player.bookID] ?? String(localized: "正在下载第 \(w + 1) 集，完成后自动继续播放"))
                .font(.system(size: 11))
                .foregroundStyle(paper.ink2)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(paper.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.line, lineWidth: 0.5))
                .transition(.opacity)
        }
    }

    #if os(iOS)
    @ViewBuilder private var playRing: some View {
        if let w = player.waiting {
            let f = ShareStream.shared.fetching[player.bookID]
            let fraction = f?.file == w ? f?.fraction ?? 0 : 0
            ZStack {
                Circle().stroke(paper.line, lineWidth: 1.6)
                Circle().trim(from: 0, to: max(0.02, fraction))
                    .stroke(paper.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(YYMotion.quick, value: fraction)
            }
            .frame(width: 68, height: 68)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var buttons: some View {
        HStack {
            Menu {
                let rates: [Float] = YYPlaybackRate.presets.map(Float.init)
                Picker(String(localized: "倍速"), selection: Binding<Float>(
                    get: { player.rate },
                    set: { player.rate = $0 }
                )) {
                    ForEach(rates, id: \.self) { r in
                        Text(Self.rate(r)).tag(r)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(Self.rate(player.rate))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .frame(width: 40, height: 40)
            }
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer()
            Button("后退 15 秒", systemImage: "gobackward.15") { player.skip(-AudiobookPlayer.back) }
                .font(.system(size: 22))
                .frame(width: 40, height: 40)
            Spacer()
            Button(player.isPlaying ? String(localized: "暂停") : String(localized: "播放"), systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                player.togglePlay()
            }
            .contentTransition(.symbolEffect(.replace))
            .animation(YYMotion.quick, value: player.isPlaying)
            .font(.system(size: 20))
            .foregroundStyle(paper.onMain)
            .frame(width: 60, height: 60)
            .background(tint.play(on: paper), in: .circle)
            .overlay { playRing }
            Spacer()
            Button("前进 30 秒", systemImage: "goforward.30") { player.skip(AudiobookPlayer.ahead) }
                .font(.system(size: 22))
                .frame(width: 40, height: 40)
            Spacer()
            sleepMenu
        }
        .labelStyle(.iconOnly)
        .buttonStyle(YYPressStyle(scale: 0.92))
        .foregroundStyle(paper.ink)
    }
    #endif

    @ViewBuilder
    private var sleepMenu: some View {
        #if os(macOS)
        let entries: [YYPaperDropdownEntry] = {
            var list: [YYPaperDropdownEntry] = []
            if player.canStopAtSentence {
                let isSentence: Bool = if case .sentence = player.sleep { true } else { false }
                list.append(.option(id: "sleep-sentence", title: String(localized: "本句读完"), selected: isSentence) {
                    player.sleepAtSentenceEnd()
                })
            }
            list.append(.option(id: "sleep-chapter", title: String(localized: "本集完"), selected: player.sleep == .chapter) {
                player.sleep = .chapter
            })
            list.append(.divider(id: "sleep-min-div"))
            for m in [15, 30, 45, 60, 90] {
                let isActive: Bool = if case .until(_, let n) = player.sleep { n == m } else { false }
                list.append(.option(id: "sleep-\(m)", title: String(localized: "\(m) 分钟"), monospacedDigits: true, selected: isActive) {
                    player.sleep = .until(Date().addingTimeInterval(Double(m) * 60), minutes: m)
                })
            }
            if player.sleep != .off {
                list.append(.divider(id: "sleep-off-div"))
                list.append(.option(id: "sleep-off", title: String(localized: "关闭定时"), destructive: true) {
                    player.sleep = .off
                })
            }
            return list
        }()
        YYPaperDropdown(entries: entries, align: .trailing, minWidth: 148) {
            HStack(spacing: 5) {
                Image(systemName: player.sleep == .off ? "moon.zzz" : "moon.zzz.fill")
                    .font(.yy(size: 13))
                Text(player.sleep == .off ? String(localized: "定时") : sleepName)
                    .font(.yy(size: 11.5, weight: .medium))
            }
            .foregroundStyle(player.sleep == .off ? YYColor.t1 : tint.accent)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(player.sleep == .off ? YYColor.inset : tint.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .fixedSize()
        .accessibilityLabel("定时")
        #else
        Menu {
            Section {
                if player.canStopAtSentence {
                    sleepItem("本句读完", on: { if case .sentence = $0 { true } else { false } }) { player.sleepAtSentenceEnd() }
                }
                sleepItem("本集完", on: { $0 == .chapter }) { player.sleep = .chapter }
            }
            Section {
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                    sleepItem("\(m) 分钟", on: { if case .until(_, let n) = $0 { n == m } else { false } }) {
                        player.sleep = .until(Date().addingTimeInterval(Double(m) * 60), minutes: m)
                    }
                }
            }
            Section {
                Button("关闭") { player.sleep = .off }
            }
        } label: {
            Image(systemName: player.sleep == .off ? "moon.zzz" : "moon.zzz.fill")
                .font(.system(size: 18))
                .frame(width: 36, height: 36)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("定时")
        #endif
    }

    private func sleepItem(_ name: LocalizedStringKey, on: @escaping (AudiobookPlayer.Sleep) -> Bool, action: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding(get: { on(player.sleep) }, set: { _ in action() }))
    }

    #if os(iOS)
    private var tiles: some View {
        HStack(spacing: 6) {
            tile("list.bullet", "章节", String(localized: "\(player.chapters.count) 集")) { list = .chapters }
            tile("bookmark", "书签", String(localized: "\(player.bookmarks.count) 个书签")) { list = .bookmarks }
            tile("moon.zzz", "定时", sleepName) { timer = true }
            if player.hasMap {
                tile("slider.horizontal.3", "这本录音", player.settings.headTail ? String(localized: "跳过片头") : String(localized: "播放片头")) { settingsShown = true }
            }
            OutputTile()
        }
        .confirmationDialog("定时", isPresented: $timer) {
            if player.canStopAtSentence { Button("本句读完") { player.sleepAtSentenceEnd() } }
            Button("本集完") { player.sleep = .chapter }
            ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                Button("\(m) 分钟") { player.sleep = .until(Date().addingTimeInterval(Double(m) * 60), minutes: m) }
            }
            if player.sleep != .off { Button("关闭定时", role: .destructive) { player.sleep = .off } }
        }
    }

    private func tile(_ icon: String, _ name: LocalizedStringKey, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 16))
                Text(name).font(.system(size: 10, weight: .semibold))
                Text(detail).font(.system(size: 10).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .yyCard()
        }
    }
    #endif

    private var sleepName: String {
        switch player.sleep {
        case .off: String(localized: "关")
        case .sentence: String(localized: "本句读完")
        case .chapter: String(localized: "本集完")
        case .until(_, let m): String(localized: "\(m) 分钟")
        }
    }

    static func rate(_ r: Float) -> String {
        (r == r.rounded() ? String(format: "%.0f", r) : String(format: "%g", r)) + "×"
    }
}

/// 边下边听: a chapter still on the share — a small ring in place of its length: an arrow to
/// fetch it next, filling while it comes (tap to pause), paused (tap to go on).
struct ChapterShareRing: View {
    let player: AudiobookPlayer
    let chapter: Int

    var body: some View {
        let stream = ShareStream.shared
        let id = player.bookID
        let file = player.file(ofChapter: chapter)
        let f = stream.fetching[id]
        Group {
            if let f, f.file == file {
                ShareRing(state: .coming(f.fraction), size: 16) { stream.pause(id) }
            } else if stream.paused.contains(id) {
                ShareRing(state: .paused(0), size: 16) { stream.carryOn(id, core: player.core) }
            } else {
                ShareRing(state: .get, size: 16) { stream.want(id, file: file, core: player.core) }
            }
        }
        .accessibilityLabel(String(localized: "第 \(file + 1) 集还在网盘上"))
    }
}

extension AudiobookPlayer {
    /// 边下边听: whether chapter `i`'s file is still on the share.
    func offDevice(chapter i: Int) -> Bool { streaming && !isHere(file: file(ofChapter: i)) }
}

/// 章节 and 书签: the one being heard has the moving bars, the ones heard are grey.
struct ChapterList: View {
    let player: AudiobookPlayer
    @Binding var kind: AudiobookScreen.ListKind
    /// 长按改名: the chapter being named, and the name typed.
    @State private var renaming: Int?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 10) {
            YYSegments(items: [(AudiobookScreen.ListKind.chapters, String(localized: "章节")), (.bookmarks, String(localized: "书签"))],
                       selection: $kind, counts: [.chapters: player.chapters.count, .bookmarks: player.bookmarks.count], small: true)
                .frame(width: 180)
            .padding(.horizontal, 12)
            #if os(iOS)
            .padding(.top, YYUI.sheetGrabberTop)
            #else
            .padding(.top, 12)
            #endif
            List {
                switch kind {
                case .chapters: chapters
                case .bookmarks: bookmarks
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .yyPrompt(String(localized: "重命名本集"), message: String(localized: "留空则恢复默认集数名称。"),
                  text: $newName, prompt: renaming.map { String(localized: "第 \($0 + 1) 集") } ?? "",
                  isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                  confirm: String(localized: "保存")) {
            if let i = renaming { player.renameChapter(i, newName) }
            renaming = nil
        }
        .background(YYColor.card)
        #if os(macOS)
        .clipShape(.rect(cornerRadius: 14))
        #endif
    }

    @ViewBuilder private var chapters: some View {
        let now = player.chapter
        ForEach(Array(player.chapters.enumerated()), id: \.offset) { i, c in
            Button { player.go(toChapter: i) } label: {
                HStack(spacing: 10) {
                    Group {
                        if i == now {
                            Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                        } else {
                            Text("\(i + 1)")
                        }
                    }
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(i == now ? YYColor.t1 : YYColor.t3)
                    .frame(width: 20, alignment: .leading)
                    Text(player.title(i))
                        .fontWeight(i == now ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer()
                    if player.offDevice(chapter: i) && i != now {
                        ChapterShareRing(player: player, chapter: i)
                    } else {
                        Text(i == now ? String(localized: "还剩 \(AudiobookPlayer.clock(player.inChapter.of - player.inChapter.at))") : AudiobookPlayer.clock(c.seconds))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(YYColor.t3)
                    }
                }
                .font(.system(size: 13))
                .foregroundStyle(i < now || player.offDevice(chapter: i) ? YYColor.t3 : YYColor.t1)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .contextMenu {
                Button("重命名", systemImage: "pencil") {
                    newName = c.title ?? ""
                    renaming = i
                }
            }
        }
    }

    @ViewBuilder private var bookmarks: some View {
        if player.bookmarks.isEmpty {
            Text("听到想记住的地方，点书签按钮记一下。")
                .font(.footnote)
                .foregroundStyle(YYColor.t3)
                .listRowBackground(Color.clear)
        }
        ForEach(player.bookmarks, id: \.id) { b in
            Button { player.seek(to: player.seconds(of: b)) } label: {
                HStack {
                    Text(player.title(Int(b.section))).lineLimit(1)
                    Spacer()
                    Text(AudiobookPlayer.clock(Double(b.sentence) / 1000))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
                .font(.system(size: 13))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .swipeActions {
                Button("删除", role: .destructive) { player.deleteBookmark(b) }
                    .tint(YYColor.swipeDanger)
            }
            .contextMenu { Button("删除", role: .destructive) { player.deleteBookmark(b) } }
        }
    }
}

/// The cover square, as recordings' covers are; the book's colour when it has none.
struct SquareCover: View {
    let book: BookSummary
    var shadow = true
    @State private var image: CGImage?
    @AppStorage(EInk.key) private var eink = false
    @AppStorage(EInk.grayscaleKey) private var einkGray = true

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    ZStack {
                        YYColor.inset
                        Image(systemName: "headphones").font(.system(size: 28)).foregroundStyle(YYColor.t3)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: shadow ? 10 : 4))
            .overlay(RoundedRectangle(cornerRadius: shadow ? 10 : 4).strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
            .grayscale(eink && einkGray ? 1 : 0)
            .shadow(color: .black.opacity(eink || !shadow ? 0 : 0.18), radius: 17, y: 14)
            .task(id: book.coverPath) { image = await Thumbnail.load(book.coverPath, maxPixels: 600) }
    }
}

#if os(iOS)
/// 播放到: a tile like its neighbours — the icon, the words, where it's playing now.
private struct OutputTile: View {
    @State private var route = OutputTile.current()

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: "airplayaudio").font(.system(size: 16))
            Text("播放到").font(.system(size: 10, weight: .semibold))
            Text(route).font(.system(size: 10)).foregroundStyle(YYColor.t3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .yyCard()
        .overlay { RoutePicker() }
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            route = Self.current()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("播放到 \(route)"))
    }

    static func current() -> String {
        guard let out = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return String(localized: "这台设备") }
        return out.portType == .builtInSpeaker || out.portType == .builtInReceiver ? String(localized: "这台设备") : out.portName
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.tintColor = .clear
        v.activeTintColor = .clear
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Compact bottom sheet for per-book volume & 150% loudness boost on the audiobook screen.
private struct AudiobookVolumeSheet: View {
    let player: AudiobookPlayer
    @State private var measuredHeight: CGFloat = 148

    var body: some View {
        BookVolumeControl(
            followSystem: player.followSystemVolume,
            volume: player.bookVolume,
            onFollowSystemChange: { player.setFollowSystemVolume($0) },
            onVolumeChange: { player.setBookVolume($0) },
            onToggleMute: { player.toggleMute() }
        )
        .padding(.horizontal, 16)
        .padding(.top, YYUI.sheetGrabberTop)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { h in
            let rounded = ceil(h)
            if rounded > 0, abs(rounded - measuredHeight) > 0.5 {
                measuredHeight = rounded
            }
        }
        .presentationDetents([.height(max(128, measuredHeight))])
        .presentationDragIndicator(.visible)
        .presentationBackground(YYColor.card)
    }
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
#endif

/// 没有电子书: the recording made into a book of its own from what's heard, on this device —
/// or paired by hand with an e-book on the shelf when the file name didn't match its title.
struct TextVersionCard: View {
    let library: Library
    let summary: BookSummary
    @State private var pickingBook = false

    private var hasEbooks: Bool {
        library.books.contains { $0.available && $0.format != .pdf && $0.format != .audio && $0.format != .podcast }
    }

    var body: some View {
        let job = Audiobooks.shared?.textJobs[summary.id]
        VStack(alignment: .leading, spacing: 0) {
            Text("这本录音").font(.system(size: 12, weight: .bold)).padding(.top, 10).padding(.bottom, 4)
            if job == nil, hasEbooks {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("配上书架上的电子书").font(.system(size: 12))
                        Text("合成以后听到哪句，书页就走到哪句").font(.system(size: 10)).foregroundStyle(YYColor.t3).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { pickingBook = true } label: { YYOpenLabel(String(localized: "选书")) }
                        .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                }
                .padding(.vertical, 7)
                .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(job == nil ? "没有电子书" : "正在转成文字").font(.system(size: 12))
                    Text(detail(job)).font(.system(size: 10)).foregroundStyle(YYColor.t3).lineLimit(2)
                    if let job, job.problem == nil {
                        ProgressView(value: job.fraction).progressViewStyle(.linear).tint(YYTint.standard.fill).padding(.top, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if job == nil {
                    Button("转成文字") { Audiobooks.shared?.makeTextVersion(summary, library: library) }
                        .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                        .disabled(!Transcriber.available)
                }
            }
            .padding(.vertical, 7)
            .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
        .yyCard()
        .sheet(isPresented: $pickingBook) {
            AudiobookBookPicker(library: library, chosen: nil) { book in
                let probe = Audiobook(id: summary.id, title: summary.title, author: summary.authors.first, files: [], seconds: [])
                library.audiobooks.remember(probe, book)
                library.pair(summary, with: book)
            }
        }
    }

    private func detail(_ job: Audiobooks.TextJob?) -> String {
        guard let job else {
            #if os(macOS)
            return Transcriber.available ? String(localized: "将录音转为文字，支持翻页、搜索与划线") : String(localized: "请先在「系统设置」中开启语音识别，才能在此设备上转写")
            #else
            return Transcriber.available ? String(localized: "将录音转为文字，支持翻页、搜索与划线") : String(localized: "请先在「设置」中开启语音识别，才能在此设备上转写")
            #endif
        }
        if let p = job.problem { return p }
        let left = job.left.map { String(localized: " · 还要约 \(Audiobook.length($0))") } ?? ""
        return String(localized: "第 \(job.file + 1) / \(job.files) 集") + left
    }
}

/// 这本录音: this recording's own settings, each taking effect at once.
struct RecordingSettings: View {
    let player: AudiobookPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("这本录音")
                .font(.system(size: 12, weight: .bold))
                .padding(.top, 10)
                .padding(.bottom, 4)
            row("片头片尾", nil) {
                YYSegments(items: [(true, String(localized: "跳过")), (false, String(localized: "正常播放"))], selection: binding(\.headTail), small: true)
                    .frame(width: 116)
            }
            row("章间音乐", String(localized: "压到 1.5 秒")) { YYSwitch(isOn: binding(\.shortenChapterGaps), label: String(localized: "章间音乐")) }
            row("人声增强", String(localized: "降低背景底噪，让人声更清晰")) { YYSwitch(isOn: binding(\.clearerVoice), label: String(localized: "人声增强")) }
            row("缩短停顿", player.saved >= 60 ? String(localized: "本书已累计节省 \(Audiobook.length(player.saved))") : String(localized: "自动缩短音频中的过长静音停顿")) {
                YYSwitch(isOn: binding(\.shortenPauses), label: String(localized: "缩短停顿"))
            }
            row("缺失内容自动补读", player.unreadCount > 0 ? String(localized: "本书有 \(player.unreadCount) 句录音跳过") : String(localized: "录音完整覆盖全书正文")) {
                YYSwitch(isOn: binding(\.fillUnread), label: String(localized: "缺失内容自动补读"))
            }
            row("逐词跟读", String(localized: "播放时同步高亮当前朗读的词语")) {
                YYSwitch(isOn: binding(\.wordFollow), label: String(localized: "逐词跟读"))
            }
            if player.streaming {
                row("自动清理已听缓存", String(localized: "云盘原文件不受影响 · 本机占用 \(ByteCountFormatter.string(fromByteCount: ShareStream.shared.bytesHere(player.bookID, core: player.core), countStyle: .file))")) {
                    YYSwitch(isOn: Binding(get: { player.clearsListened }, set: { player.clearsListened = $0 }), label: String(localized: "自动清理已听缓存"))
                }
            }
            if player.hasMap {
                row("导出带朗读时间的电子书", exporting ?? String(localized: "一个 EPUB，别的阅读器也能跟读")) {
                    Button(action: export) { YYOpenLabel(String(localized: "导出")) }
                        .buttonStyle(YYButtonStyle(kind: .plain, size: .small))
                        .disabled(exporting != nil)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 2)
        .yyCard()
        #if os(iOS)
        .sheet(item: Binding(get: { shared.map(SharedFile.init) }, set: { shared = $0?.url })) { ActivitySheet(items: [$0.url]) }
        #endif
    }

    @State private var exporting: String?
    #if os(iOS)
    @State private var shared: URL?
    #endif

    private func export() {
        let name = "\(player.summary.title).epub"
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.epub]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url, then: { _ in })
        #else
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        write(to: url) { ok in if ok { shared = url } }
        #endif
    }

    private func write(to url: URL, then: @escaping (Bool) -> Void) {
        exporting = String(localized: "正在打包，录音大的要一会儿")
        let core = player.core, id = player.bookID, path = url.path(percentEncoded: false)
        Task {
            let ok = await Self.exportEpub(core, id: id, path: path)
            exporting = ok ? nil : String(localized: "导出失败，请重试")
            then(ok)
        }
    }

    @concurrent nonisolated private static func exportEpub(_ core: YuyueCore, id: String, path: String) async -> Bool {
        #if os(macOS)
        if let ebookID = (try? core.audiobookMap(bookId: id))?.bookId {
            LinkedSourceAccess.ensureActive(forBookID: ebookID)
        }
        #endif
        return (try? core.audiobookExportEpub(bookId: id, out: path)) != nil
    }

    private func binding(_ key: WritableKeyPath<SkipSettings, Bool>) -> Binding<Bool> {
        Binding(get: { player.settings[keyPath: key] }, set: {
            var s = player.settings
            s[keyPath: key] = $0
            player.set(s)
        })
    }

    private func row(_ name: LocalizedStringKey, _ detail: String?, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12))
                if let detail {
                    Text(detail).font(.system(size: 10).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1).minimumScaleFactor(0.85)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(YYColor.line).frame(height: 0.5) }
    }
}

#if os(macOS)
/// 章节 on the Mac: each chapter's name and length, the one being heard in bold, those heard grey.
struct ChapterColumn: View {
    let player: AudiobookPlayer
    var embedded = false
    var showBookmarksSection = true
    @State private var renaming: Int?
    @State private var newName = ""

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let now = player.chapter
                    ForEach(Array(player.chapters.enumerated()), id: \.offset) { i, c in
                        row(player.title(i), i == now ? String(localized: "还剩 \(AudiobookPlayer.clock(player.inChapter.of - player.inChapter.at))") : AudiobookPlayer.clock(c.seconds),
                            bold: i == now, grey: i < now || player.offDevice(chapter: i), first: i == 0,
                            ring: player.offDevice(chapter: i) && i != now ? i : nil) { player.go(toChapter: i) }
                            .id(i)
                            .contextMenu {
                                Button("重命名", systemImage: "pencil") {
                                    newName = c.title ?? ""
                                    renaming = i
                                }
                            }
                    }
                    if showBookmarksSection, !player.bookmarks.isEmpty {
                        Text("书签")
                            .font(.yy(size: 10.5, weight: .semibold))
                            .foregroundStyle(YYColor.t3)
                            .padding(.top, 12)
                            .padding(.bottom, 2)
                        ForEach(player.bookmarks, id: \.id) { b in
                            row(player.title(Int(b.section)), AudiobookPlayer.clock(Double(b.sentence) / 1000), bold: false, grey: false, first: false) {
                                player.seek(to: player.seconds(of: b))
                            }
                            .contextMenu { Button("删除", role: .destructive) { player.deleteBookmark(b) } }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .onAppear { proxy.scrollTo(player.chapter, anchor: .center) }
        }
        .background(embedded ? Color.clear : YYColor.card, in: .rect(cornerRadius: embedded ? 0 : 14))
        .overlay {
            if !embedded {
                RoundedRectangle(cornerRadius: 14).strokeBorder(YYColor.line, lineWidth: 0.5)
            }
        }
        .yyPrompt(String(localized: "重命名本集"), message: String(localized: "留空则恢复默认集数名称。"),
                  text: $newName, prompt: renaming.map { String(localized: "第 \($0 + 1) 集") } ?? "",
                  isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                  confirm: String(localized: "保存")) {
            if let i = renaming { player.renameChapter(i, newName) }
            renaming = nil
        }
    }

    private func row(_ title: String, _ detail: String, bold: Bool, grey: Bool, first: Bool, ring: Int? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.yy(size: 12, weight: bold ? .semibold : .regular))
                    .foregroundStyle(grey ? YYColor.t3 : YYColor.t1)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let ring {
                    ChapterShareRing(player: player, chapter: ring)
                } else {
                    Text(detail)
                        .font(.yy(size: 10.5).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
            }
            .padding(.vertical, 7)
            .contentShape(.rect)
            .overlay(alignment: .top) { if !first { Rectangle().fill(YYColor.line).frame(height: 0.5) } }
        }
        .buttonStyle(.plain)
    }
}

/// Book-Reader-identical Listen popover card (`ListenCard` & `PodcastListenCard` 1:1) for Audiobook:
/// compact chapter scrubber (`-15s` / scrubber / `+30s`), continuous speed slider (`0.8× .. 3.0×` · 不变调),
/// per-book volume (`BookVolumeControl`), in-card sliding `朗读高亮` & `定时关闭` subpages, and 2-column mode tiles.
private struct AudiobookListenCard: View {
    let player: AudiobookPlayer
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var listenOnly: Bool
    let downloadedSuffix: String
    let sleepLabel: String
    let canPairEbook: Bool
    let scrubberRow: AnyView
    let onOpenRecordingSettings: () -> Void
    var onOpenShadowing: (() -> Void)? = nil
    let onPairEbook: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var subpage: Subpage? = nil
    @State private var previewDark = false
    @State private var hoveringHighlightRow = false
    @State private var mainHeight: CGFloat = 0

    private enum Subpage {
        case highlight, sleep
    }

    private let tint = YYTint.standard
    private let palette = colorPalette()
    private static let rateMarks: [Float] = [0.8, 1.0, 1.5, 2.0, 2.5, 3.0]

    private var readHighlightStyle: ReadHighlightStyle {
        appearance.settings.readHighlight ?? .text
    }

    private var readHighlightColor: String? {
        appearance.settings.readHighlightColor
    }

    private var activePaper: YYPaper {
        appearance.paper
    }

    var body: some View {
        Group {
            if let subpage {
                Group {
                    switch subpage {
                    case .highlight:
                        highlightSubpage
                    case .sleep:
                        sleepSubpage
                    }
                }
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
                        if h > 0, subpage == nil { mainHeight = ceil(h) }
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
        .animation(YYMotion.standard, value: subpage)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { previewDark = scheme == .dark }
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("有声书")
                    .font(.yy(size: 13.5, weight: .bold))
                    .foregroundStyle(YYColor.t1)
                Spacer()
                HStack(spacing: 4) {
                    keyCap(String(localized: "空格"))
                    Text("播停").padding(.trailing, 4)
                    keyCap("←")
                    keyCap("→")
                    Text(player.hasMap ? String(localized: "上下句") : String(localized: "快退 / 快进")).padding(.trailing, 4)
                    keyCap("⌘D")
                    Text("书签")
                }
                .font(.yy(size: 10.5))
                .foregroundStyle(YYColor.t3)
            }

            scrubberRow
            Rectangle().fill(YYColor.line).frame(height: 0.5)

            speedSection

            BookVolumeControl(
                followSystem: player.followSystemVolume,
                volume: player.bookVolume,
                onFollowSystemChange: { player.setFollowSystemVolume($0) },
                onVolumeChange: { player.setBookVolume($0) },
                onToggleMute: { player.toggleMute() }
            )

            highlightRow

            tilesSection
        }
    }

    private var speedSection: some View {
        let rateStr = player.rate.formatted(.number.precision(.fractionLength(1)))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("速度").font(.yy(size: 11.5, weight: .semibold)).foregroundStyle(YYColor.t1)
                Text(rateStr + "×").font(.yy(size: 17, weight: .bold)).foregroundStyle(YYColor.t1)
                Text("不变调")
                    .font(.yy(size: 10, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(YYColor.inset, in: .rect(cornerRadius: 5))
                Spacer()
                Text(String(localized: "全书还剩 \(Audiobook.length(player.remaining))") + downloadedSuffix)
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
            }
            .monospacedDigit()
            .padding(.horizontal, 2)

            VStack(spacing: 2) {
                Slider(
                    value: Binding(
                        get: { min(3.0, max(0.8, Double(player.rate))) },
                        set: { player.rate = Float(($0 * 10).rounded() / 10) }
                    ),
                    in: 0.8 ... 3.0
                )
                .controlSize(.small)
                .accessibilityLabel(Text("速度"))
                .accessibilityValue(Text(String(format: "%.1f×", player.rate)))
                .tint(YYTint.standard.fill)

                GeometryReader { g in
                    ForEach(Self.rateMarks, id: \.self) { mark in
                        Button { player.rate = mark } label: {
                            Text(mark.formatted(.number.precision(.fractionLength(1))))
                                .font(.yy(size: 10, weight: abs(player.rate - mark) < 0.05 ? .bold : .regular))
                                .foregroundStyle(abs(player.rate - mark) < 0.05 ? YYColor.t1 : YYColor.t3)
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
            withAnimation(YYMotion.standard) { subpage = .highlight }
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
        .onHover { hoveringHighlightRow = $0 }
    }

    private var tilesSection: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
            modeTile(
                icon: "headphones",
                title: String(localized: "纯听封面"),
                detail: listenOnly ? String(localized: "已开启") : String(localized: "隐藏正文"),
                on: listenOnly
            ) {
                withAnimation(YYMotion.standard) { listenOnly.toggle() }
            }

            modeTile(
                icon: player.sleep == .off ? "moon.zzz" : "moon.zzz.fill",
                title: String(localized: "定时关闭"),
                detail: sleepLabel,
                on: player.sleep != .off
            ) {
                withAnimation(YYMotion.standard) { subpage = .sleep }
            }

            modeTile(
                icon: "bookmark",
                title: String(localized: "加书签"),
                detail: player.bookmarks.isEmpty ? "⌘D" : String(localized: "已记 \(player.bookmarks.count) 个"),
                on: false
            ) {
                player.addBookmark()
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

            if let onOpenShadowing {
                modeTile(
                    icon: "waveform.and.mic",
                    title: String(localized: "跟读"),
                    detail: String(localized: "专注练句"),
                    on: false
                ) {
                    onOpenShadowing()
                }
            }

            if player.hasMap {
                modeTile(
                    icon: "slider.horizontal.3",
                    title: String(localized: "这本录音"),
                    detail: player.settings.headTail ? String(localized: "跳过片头") : String(localized: "正常播放"),
                    on: false
                ) {
                    onOpenRecordingSettings()
                }
            } else if canPairEbook {
                modeTile(
                    icon: "book",
                    title: String(localized: "换用电子书原文"),
                    detail: String(localized: "零错字与划线同步"),
                    on: false
                ) {
                    onPairEbook()
                }
            }
        }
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
            subpageHeader(title: String(localized: "朗读高亮"))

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
                    appearance.update { $0.readHighlight = style }
                    NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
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
                    appearance.update { $0.readHighlightColor = picked }
                    NotificationCenter.default.post(name: .readHighlightChanged, object: nil)
                }
            }
        }
    }

    private var sleepSubpage: some View {
        VStack(alignment: .leading, spacing: 10) {
            subpageHeader(title: String(localized: "定时关闭"))

            VStack(spacing: 4) {
                if player.canStopAtSentence {
                    let isSentence: Bool = if case .sentence = player.sleep { true } else { false }
                    sleepOptionRow(String(localized: "本句读完"), selected: isSentence) {
                        player.sleepAtSentenceEnd()
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
                sleepOptionRow(String(localized: "本集完"), selected: player.sleep == .chapter) {
                    player.sleep = .chapter
                    withAnimation(YYMotion.standard) { subpage = nil }
                }
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                    let isActive: Bool = if case .until(_, let n) = player.sleep { n == m } else { false }
                    sleepOptionRow(String(localized: "\(m) 分钟"), selected: isActive) {
                        player.sleep = .until(Date().addingTimeInterval(Double(m) * 60), minutes: m)
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
                if player.sleep != .off {
                    Divider().padding(.vertical, 2)
                    sleepOptionRow(String(localized: "关闭定时"), selected: false, destructive: true) {
                        player.sleep = .off
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
            }
        }
    }

    private func subpageHeader(title: String) -> some View {
        ZStack {
            Text(title)
                .font(.yy(size: 14, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            HStack {
                Button {
                    withAnimation(YYMotion.standard) { subpage = nil }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.yy(size: 12, weight: .semibold))
                        Text("有声书")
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
    }

    private func sleepOptionRow(_ title: String, selected: Bool, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.yy(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(destructive ? YYColor.danger : (selected ? tint.accent : YYColor.t1))
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(tint.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(selected ? tint.accentSoft : YYColor.inset.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
}

/// Top-right `···` popover for Audiobook with in-place sliding subpages for Sleep Timer and Book Volume
/// (so clicking them stays right inside the top-right popover instead of teleporting to the bottom capsule),
/// plus the full-book text conversion entry (`makeTextVersion`) with live progress.
private struct AudiobookMorePopover: View {
    let library: Library
    let player: AudiobookPlayer
    @Bindable var appearance: ReaderMediaAppearance
    @Binding var listenOnly: Bool
    let sleepName: String
    let paperAccent: Color
    let isLiveTranscribing: Bool
    let hasLines: Bool
    let hasEbooksOnShelf: Bool
    var onExportNotes: (() -> Void)? = nil
    let onOpenRecordingSettings: () -> Void
    let onOpenLinkedEbook: (BookSummary) -> Void
    let onToggleLiveTranscript: () -> Void
    let onSelectTranscriptLanguage: (String) -> Void
    let onPairEbook: () -> Void
    let dismiss: () -> Void

    @State private var subpage: Subpage? = nil
    private let tint = YYTint.standard

    private enum Subpage {
        case sleep, volume, transcriptLang
    }

    var body: some View {
        Group {
            switch subpage {
            case nil:
                mainMenu
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .leading).combined(with: .opacity),
                                removal: .move(edge: .leading).combined(with: .opacity)
                            )
                    )
            case .sleep:
                sleepSubpage
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity)
                            )
                    )
            case .volume:
                volumeSubpage
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity)
                            )
                    )
            case .transcriptLang:
                transcriptLangSubpage
                    .transition(
                        YYMotion.reduce
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity)
                            )
                    )
            }
        }
        .clipped()
        .animation(YYMotion.standard, value: subpage)
    }

    private var mainMenu: some View {
        let textJob = Audiobooks.shared?.textJobs[player.summary.id]
        return ReaderMediaMorePopover(
            appearance: appearance,
            listenOnly: $listenOnly,
            onExportNotes: onExportNotes,
            dismiss: dismiss
        ) { pal in
            MacPopoverActionRow(
                icon: player.sleep == .off ? "moon.zzz" : "moon.zzz.fill",
                iconColor: player.sleep == .off ? pal.ink2 : paperAccent,
                title: String(localized: "定时关闭"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                Text(sleepName)
                    .font(.yy(size: 11))
                    .foregroundStyle(pal.ink2)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 9, weight: .semibold))
                    .foregroundStyle(pal.ink3)
            } action: {
                withAnimation(YYMotion.standard) { subpage = .sleep }
            }

            MacPopoverActionRow(
                icon: player.followSystemVolume ? "speaker.wave.2" : "speaker.wave.2.fill",
                iconColor: pal.ink2,
                title: String(localized: "本书音量"),
                ink: pal.ink,
                hoverBg: pal.rowHover
            ) {
                Text(player.followSystemVolume ? String(localized: "跟随系统") : "\(Int((player.bookVolume * 100).rounded()))%")
                    .font(.yy(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(pal.ink2)
                Image(systemName: "chevron.right")
                    .font(.yy(size: 9, weight: .semibold))
                    .foregroundStyle(pal.ink3)
            } action: {
                withAnimation(YYMotion.standard) { subpage = .volume }
            }

            if player.hasMap {
                MacPopoverActionRow(
                    icon: "slider.horizontal.3",
                    iconColor: pal.ink2,
                    title: String(localized: "这本录音设置"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    Text(player.settings.headTail ? String(localized: "跳过片头") : String(localized: "正常播放"))
                        .font(.yy(size: 11))
                        .foregroundStyle(pal.ink2)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9, weight: .semibold))
                        .foregroundStyle(pal.ink3)
                } action: {
                    onOpenRecordingSettings()
                }

                if let ebookID = player.heardBookID, let ebook = library.book(ebookID), ebook.available {
                    MacPopoverActionRow(
                        icon: "book",
                        iconColor: pal.ink2,
                        title: String(localized: "打开关联电子书"),
                        ink: pal.ink,
                        hoverBg: pal.rowHover
                    ) {
                        Image(systemName: "arrow.up.right")
                            .font(.yy(size: 10, weight: .semibold))
                            .foregroundStyle(pal.ink3)
                    } action: {
                        onOpenLinkedEbook(ebook)
                    }
                }
            } else {
                MacPopoverActionRow(
                    icon: isLiveTranscribing ? "stop.circle" : "waveform",
                    iconColor: isLiveTranscribing ? YYColor.danger : pal.ink2,
                    title: isLiveTranscribing ? String(localized: "停止转写本章") : (hasLines ? String(localized: "重新转写本章") : String(localized: "转写本章文稿")),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    EmptyView()
                } action: {
                    onToggleLiveTranscript()
                }

                MacPopoverActionRow(
                    icon: "globe",
                    iconColor: pal.ink2,
                    title: String(localized: "识别语言"),
                    ink: pal.ink,
                    hoverBg: pal.rowHover
                ) {
                    Text(Audiobooks.shared?.transcriptLanguageLabel(for: player.summary.id) ?? String(localized: "自动识别"))
                        .font(.yy(size: 11))
                        .foregroundStyle(pal.ink2)
                    Image(systemName: "chevron.right")
                        .font(.yy(size: 9, weight: .semibold))
                        .foregroundStyle(pal.ink3)
                } action: {
                    withAnimation(YYMotion.standard) { subpage = .transcriptLang }
                }

                if let matched = library.ebook(for: player.summary) {
                    MacPopoverActionRow(
                        icon: "link",
                        iconColor: paperAccent,
                        title: String(localized: "换用《\(matched.title)》原文"),
                        ink: pal.ink,
                        hoverBg: pal.rowHover
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9, weight: .semibold))
                            .foregroundStyle(pal.ink3)
                    } action: {
                        onPairEbook()
                    }
                } else if hasEbooksOnShelf {
                    MacPopoverActionRow(
                        icon: "link",
                        iconColor: pal.ink2,
                        title: String(localized: "换用电子书原文"),
                        ink: pal.ink,
                        hoverBg: pal.rowHover
                    ) {
                        Image(systemName: "chevron.right")
                            .font(.yy(size: 9, weight: .semibold))
                            .foregroundStyle(pal.ink3)
                    } action: {
                        onPairEbook()
                    }
                }

                if Transcriber.available || textJob != nil {
                    MacPopoverActionRow(
                        icon: "doc.plaintext",
                        iconColor: textJob != nil ? paperAccent : pal.ink2,
                        title: textJob == nil ? String(localized: "整本转为文字书") : String(localized: "正在整本转文字书"),
                        ink: pal.ink,
                        hoverBg: pal.rowHover
                    ) {
                        if let textJob {
                            Text("\(Int((textJob.fraction * 100).rounded()))%")
                                .font(.yy(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(paperAccent)
                        } else {
                            Text("EPUB")
                                .font(.yy(size: 10))
                                .foregroundStyle(pal.ink3)
                        }
                    } action: {
                        if textJob == nil {
                            dismiss()
                            Audiobooks.shared?.makeTextVersion(player.summary, library: library)
                        }
                    }
                }
            }
        }
    }

    private var sleepSubpage: some View {
        VStack(alignment: .leading, spacing: 10) {
            subpageBack(title: String(localized: "定时关闭"))

            VStack(spacing: 4) {
                if player.canStopAtSentence {
                    let isSentence: Bool = if case .sentence = player.sleep { true } else { false }
                    sleepRow(String(localized: "本句读完"), selected: isSentence) {
                        player.sleepAtSentenceEnd()
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
                sleepRow(String(localized: "本集完"), selected: player.sleep == .chapter) {
                    player.sleep = .chapter
                    withAnimation(YYMotion.standard) { subpage = nil }
                }
                ForEach([15, 30, 45, 60, 90], id: \.self) { m in
                    let isActive: Bool = if case .until(_, let n) = player.sleep { n == m } else { false }
                    sleepRow(String(localized: "\(m) 分钟"), selected: isActive) {
                        player.sleep = .until(Date().addingTimeInterval(Double(m) * 60), minutes: m)
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
                if player.sleep != .off {
                    Divider().padding(.vertical, 2)
                    sleepRow(String(localized: "关闭定时"), selected: false, destructive: true) {
                        player.sleep = .off
                        withAnimation(YYMotion.standard) { subpage = nil }
                    }
                }
            }
        }
        .frame(width: 280)
        .padding(12)
    }

    private var volumeSubpage: some View {
        VStack(alignment: .leading, spacing: 12) {
            subpageBack(title: String(localized: "本书音量"))
            BookVolumeControl(
                followSystem: player.followSystemVolume,
                volume: player.bookVolume,
                onFollowSystemChange: { player.setFollowSystemVolume($0) },
                onVolumeChange: { player.setBookVolume($0) },
                onToggleMute: { player.toggleMute() }
            )
        }
        .frame(width: 280)
        .padding(12)
    }

    private var transcriptLangSubpage: some View {
        let currentCode = Audiobooks.shared?.transcriptLanguage(for: player.summary.id) ?? "auto"
        return VStack(alignment: .leading, spacing: 10) {
            subpageBack(title: String(localized: "识别语言"))
            VStack(spacing: 4) {
                ForEach(Audiobooks.transcriptLanguageOptions, id: \.code) { opt in
                    sleepRow(opt.label, selected: opt.code == currentCode) {
                        onSelectTranscriptLanguage(opt.code)
                    }
                }
            }
        }
        .frame(width: 280)
        .padding(12)
    }

    private func subpageBack(title: String) -> some View {
        ZStack {
            Text(title)
                .font(.yy(size: 13, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            HStack {
                Button {
                    withAnimation(YYMotion.standard) { subpage = nil }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.yy(size: 11, weight: .semibold))
                        Text("更多")
                            .font(.yy(size: 12, weight: .medium))
                    }
                    .foregroundStyle(YYColor.t2)
                    .frame(minHeight: 28)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Spacer()
            }
        }
    }

    private func sleepRow(_ title: String, selected: Bool, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.yy(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(destructive ? YYColor.danger : (selected ? tint.accent : YYColor.t1))
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.yy(size: 11, weight: .semibold))
                        .foregroundStyle(tint.accent)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(selected ? tint.accentSoft : YYColor.inset.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
#endif
