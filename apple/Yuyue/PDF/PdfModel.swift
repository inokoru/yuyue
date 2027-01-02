import Foundation
import NaturalLanguage
import Observation
import PDFKit
import SwiftUI
import YuyueCore
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A PDF open for reading: shown as it is printed, by the system's own viewer.
/// Where the reader is, is a page; each PDF keeps its own way of showing pages.
///
/// Its text is the page's own, as the system's PDF reads it; the core cuts it into sentences
///, so it can be marked up and read aloud a sentence at a time. A highlight's ends,
/// and a place to read from, are a page and a character offset into that page's text — the
/// page standing where a book has its sentence, in section 0, just like the reading position.
@Observable
final class PdfModel {
    enum Layout: String, CaseIterable {
        /// 连续滚动, one page under another; 左右翻页 and 双页翻页 turn horizontally like a book.
        case scroll, single, double

        var isPaged: Bool { self != .scroll }

        var name: String {
            switch self {
            case .scroll: String(localized: "连续滚动")
            case .single: String(localized: "左右翻页")
            case .double: String(localized: "双页翻页")
            }
        }

        var symbol: String {
            switch self {
            case .scroll: "rectangle.split.1x2"
            case .single: "book.pages"
            case .double: "rectangle.split.2x1"
            }
        }
    }

    struct Target {
        let page: Int
        let range: NSRange?
        /// Non-zero when triggered by a manual horizontal turn (+1 forward, -1 backward).
        let turnDirection: Int
    }

    struct Chapter: Identifiable {
        let id: Int
        let title: String
        let depth: Int
        let page: Int
    }

    struct Hit: Identifiable {
        let id: Int
        let page: Int
        let range: NSRange
        let before: String, match: String, after: String
    }

    let bookID: String
    let title: String
    let author: String?
    let document: PDFDocument?
    /// Its pages can be shown: there, readable, not locked.
    var opened: Bool { document.map { !$0.isLocked } ?? false }
    let chapters: [Chapter]
    /// The page in view, from 0.
    private(set) var page = 0
    var layout: Layout {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "pdf.layout.\(bookID)") }
    }
    private var preferredFit: PdfFit?
    var fit: PdfFit {
        get {
            if let preferredFit { return preferredFit }
            #if os(macOS)
            return .page
            #else
            return layout == .scroll ? .width : .page
            #endif
        }
        set {
            preferredFit = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: "pdf.fit.\(bookID)")
        }
    }
    /// 夜间: the pages' colours turned round, so white paper reads dark.
    var night: Bool {
        didSet { UserDefaults.standard.set(night, forKey: "pdf.night.\(bookID)") }
    }
    @ObservationIgnored var hasSavedNightPreference: Bool {
        UserDefaults.standard.object(forKey: "pdf.night.\(bookID)") != nil
    }
    var libraryRef: Library? { library }
    /// 自动切白边: trim outer paper margins so content fills the viewport.
    var cropMargins: Bool {
        didSet {
            UserDefaults.standard.set(cropMargins, forKey: "pdf.crop.\(bookID)")
            applyCropPreference()
        }
    }
    /// Incremented whenever pages' crop boxes change so the PDF view refreshes layout and scale.
    private(set) var cropRevision = 0
    var failure: String?
    let openBlocked: BlockedBook?
    var query = ""
    private(set) var hits: [Hit] = []
    private(set) var searching = false
    /// Asked of the view: the page to show, and what to light up there.
    var target: Target?
    /// Newer synced reading position from another device, offered as a one-tap jump card.
    var elsewhere: ReaderModel.Elsewhere?

    /// 划线 and 想法, in reading order.
    private(set) var marks: [Mark] = []
    /// The note at the bottom, with 撤销.
    var toast: Library.Toast?
    /// 写想法: the highlight whose thought is being written.
    var writing: Mark?
    /// The sentence the voice is on: its page, and where it is in the page's text.
    private(set) var reading: Reading?
    struct Reading: Equatable {
        let page: Int
        let sentence: Int
        let count: Int
        let range: NSRange
    }
    /// Reads the pages aloud; nil when the book can't be found.
    @ObservationIgnored private(set) var player: Player?
    @ObservationIgnored var lastStyle: MarkStyle

    @ObservationIgnored let core: YuyueCore
    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var language: String
    @ObservationIgnored private var sentenceCache: [Int: [PageSentence]] = [:]
    @ObservationIgnored private var listenSince: Date?
    @ObservationIgnored private var readingTask: Task<Void, Never>?
    @ObservationIgnored private var jumps: Task<Void, Never>?
    @ObservationIgnored private let url: URL?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var finding: Task<Void, Never>?
    @ObservationIgnored private var cropTask: Task<Void, Never>?
    @ObservationIgnored private var pageVerifyTask: Task<Void, Never>?
    @ObservationIgnored private var originalCropBoxes: [Int: CGRect] = [:]
    @ObservationIgnored private var cropPlan: PdfCropPlan?
    @ObservationIgnored private var verifiedCropPages: Set<Int> = []
    @ObservationIgnored private var since = Date()
    @ObservationIgnored private var lastTurn = Date()
    @ObservationIgnored private var abandoned = false
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private let documentKey: ObjectIdentifier?

    init(library: Library, bookID: String, initialPage: Int? = nil) {
        core = library.core
        self.library = library
        self.bookID = bookID
        let summary = library.books.first { $0.id == bookID }
        title = summary?.title ?? ""
        author = summary?.author
        url = summary.flatMap(library.originalFile)
        let document: PDFDocument?
        if let primed = Self.primed, primed.id == bookID, Date().timeIntervalSince(primed.at) < 3 {
            document = primed.document
        } else {
            document = url.flatMap(PDFDocument.init(url:))
        }
        Self.primed = nil
        // Before any page is made: the pages draw highlights, and 夜间 on the phone, themselves.
        document?.delegate = MarkedPages.shared
        if let document, document.isLocked { document.unlock(withPassword: "") }
        self.document = document
        self.documentKey = document.map(ObjectIdentifier.init)
        chapters = document?.outlineRoot.map { Self.flatten($0, in: document!) } ?? []
        let d = UserDefaults.standard
        layout = d.string(forKey: "pdf.layout.\(bookID)").flatMap(Layout.init) ?? .scroll
        preferredFit = d.string(forKey: "pdf.fit.\(bookID)").flatMap(PdfFit.init)
        night = d.bool(forKey: "pdf.night.\(bookID)")
        cropMargins = d.bool(forKey: "pdf.crop.\(bookID)")
        lastStyle = d.string(forKey: "reader.markStyle").flatMap(MarkStyle.init(css:)) ?? .yellow
        language = summary?.language ?? ""
        if url == nil {
            failure = String(localized: "找不到此书文件，可能已被移动或删除。请从书架移除后重新导入。")
            openBlocked = BlockedBook(
                bookID: bookID,
                title: String(localized: "找不到这本书的文件"),
                message: String(localized: "文件可能已被移动或删除，请从书架移除后重新导入。"),
                reimport: true
            )
        } else if document == nil {
            failure = String(localized: "无法读取此 PDF，文件可能已损坏")
            openBlocked = BlockedBook(
                bookID: bookID,
                title: String(localized: "无法打开此书"),
                message: String(localized: "无法读取此 PDF，文件可能已损坏。"),
                reimport: false
            )
        } else if document?.isLocked == true {
            failure = String(localized: "此 PDF 受密码保护，无法打开")
            openBlocked = BlockedBook(
                bookID: bookID,
                title: String(localized: "无法打开此书"),
                message: String(localized: "此 PDF 受密码保护，请先解除密码后再重新导入。"),
                reimport: false
            )
        } else {
            openBlocked = nil
        }

        let intent = library.takeIntent(for: bookID)
        let mine = try? core.progress(bookId: bookID)
        let latest = try? core.latestProgress(bookId: bookID)
        var position = mine?.position ?? latest?.position
        if intent == .listenFromStart { position = nil }
        if case .at(let there, _, _) = intent { position = there }
        if let initialPage {
            page = min(max(0, initialPage), max(0, pageCount - 1))
        } else if let position {
            page = min(Int(position.sentence), max(0, pageCount - 1))
        }
        if intent == nil, initialPage == nil {
            updateElsewhere(mine: mine, latest: latest)
        }
        marks = (try? core.marks(book: bookID)) ?? []
        if document != nil, let detail = try? core.book(id: bookID) {
            player = Player(core: core, detail: detail, script: script)
            setUpPlayer()
        }
        if intent == .listen || intent == .listenFromStart { togglePlay() }
        // From 笔记 or 搜索, with the window already open.
        jumps = Task { [weak self] in
            for await n in NotificationCenter.default.notifications(named: .readerJump) {
                guard let self, n.object as? String == self.bookID else { continue }
                if case .at(let p, _, _) = self.library?.takeIntent(for: self.bookID) { self.go(to: Int(p.sentence)) }
            }
        }
        #if os(macOS)
        let willTerminate = NSApplication.willTerminateNotification
        #else
        let willTerminate = UIApplication.willTerminateNotification
        #endif
        terminationObserver = NotificationCenter.default.addObserver(forName: willTerminate, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushOnTerminate() }
        }
        if cropMargins, opened { applyCropPreference() }
        library.kosync.pullBook(bookID)
    }

    /// A PDF already opened while checking, handed to the window so it is not read twice.
    /// Only good for a moment, like the reader's primed detail.
    static var primed: (id: String, document: PDFDocument, at: Date)?

    /// Nil when a window can show this PDF. Checked before one is opened.
    static func refusal(_ bookID: String, url: URL?) -> BlockedBook? {
        guard let url else {
            return BlockedBook(bookID: bookID, title: String(localized: "找不到这本书的文件"),
                               message: String(localized: "文件可能已被移动或删除，请从书架移除后重新导入。"), reimport: true)
        }
        guard let document = PDFDocument(url: url) else {
            return BlockedBook(bookID: bookID, title: String(localized: "无法打开此书"),
                               message: String(localized: "无法读取此 PDF，文件可能已损坏。"), reimport: false)
        }
        if document.isLocked, !document.unlock(withPassword: "") {
            return BlockedBook(bookID: bookID, title: String(localized: "无法打开此书"),
                               message: String(localized: "此 PDF 受密码保护，请先解除密码后再重新导入。"), reimport: false)
        }
        primed = (bookID, document, Date())
        return nil
    }

    var pageCount: Int { document?.pageCount ?? 0 }

    /// The page as the PDF numbers it (xii, 23), when that differs from its place.
    func label(of page: Int) -> String {
        let n = "\(page + 1)"
        guard let printed = document?.page(at: page)?.label, !printed.isEmpty, printed != n else { return n }
        return printed
    }

    /// The chapter the page is in.
    var chapter: Chapter? { chapters.last { $0.page <= page } }

    /// 0–1 whole-PDF reading fraction (0 on page 1, 1 on last page).
    var bookFraction: Double {
        guard pageCount > 1 else { return pageCount == 1 ? 1 : 0 }
        return min(1, max(0, Double(page) / Double(pageCount - 1)))
    }

    /// Segmented scrubber spans built from PDF outline chapters (or a single whole-book span).
    var progressSegments: [ProgressSegment] {
        guard pageCount > 1, !chapters.isEmpty else {
            return [ProgressSegment(id: 0, title: title, startFraction: 0, endFraction: 1, weight: 1)]
        }
        let denom = Double(max(1, pageCount - 1))
        let sorted = chapters.sorted { $0.page < $1.page }
        var spans: [ReaderProgressNav.ChapterSpan] = []
        spans.reserveCapacity(sorted.count)
        for i in sorted.indices {
            let start = min(1, max(0, Double(sorted[i].page) / denom))
            let end = i + 1 < sorted.count
                ? min(1, max(start, Double(sorted[i + 1].page) / denom))
                : 1.0
            spans.append(ReaderProgressNav.ChapterSpan(id: sorted[i].id, title: sorted[i].title, startFraction: start, endFraction: end))
        }
        return ReaderProgressNav.buildSegments(chapters: spans)
    }

    func pageIndex(atFraction fraction: Double) -> Int {
        guard pageCount > 1 else { return 0 }
        let clamped = min(1, max(0, fraction))
        return min(pageCount - 1, max(0, Int((clamped * Double(pageCount - 1)).rounded())))
    }

    func chapter(atFraction fraction: Double) -> Chapter? {
        let targetPage = pageIndex(atFraction: fraction)
        return chapters.last { $0.page <= targetPage }
    }

    func seek(toFraction fraction: Double) {
        go(to: pageIndex(atFraction: fraction))
    }

    func stepChapter(forward: Bool) {
        guard !chapters.isEmpty else {
            _ = turn(forward: forward)
            return
        }
        if forward {
            if let next = chapters.first(where: { $0.page > page }) {
                go(to: next.page)
            } else if page < pageCount - 1 {
                go(to: pageCount - 1)
            }
        } else {
            if let cur = chapters.last(where: { $0.page <= page }) {
                if page > cur.page {
                    go(to: cur.page)
                } else if let prev = chapters.last(where: { $0.page < cur.page }) {
                    go(to: prev.page)
                } else {
                    go(to: 0)
                }
            } else {
                go(to: 0)
            }
        }
    }

    func applyJump(_ resolution: ProgressJumpResolution) {
        switch resolution {
        case .page(let p, _):
            go(to: min(max(0, p - 1), max(0, pageCount - 1)))
        case .percent(_, let f):
            seek(toFraction: f)
        case .chapter(let idx):
            if chapters.indices.contains(idx) {
                go(to: chapters[idx].page)
            }
        case .empty, .invalid:
            break
        }
    }

    private static func flatten(_ node: PDFOutline, in doc: PDFDocument, depth: Int = 0) -> [Chapter] {
        var out: [Chapter] = []
        func walk(_ node: PDFOutline, _ depth: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
                   let page = child.destination?.page.map(doc.index(for:)) {
                    out.append(Chapter(id: out.count, title: label, depth: depth, page: page))
                }
                if depth < 2 { walk(child, depth + 1) }
            }
        }
        walk(node, depth)
        return out
    }

    // MARK: Moving

    var canTurnPrevious: Bool {
        PdfPaging.stepPage(from: page, forward: false, twoUp: layout == .double, pageCount: pageCount) != page
    }

    var canTurnNext: Bool {
        PdfPaging.stepPage(from: page, forward: true, twoUp: layout == .double, pageCount: pageCount) != page
    }

    func go(to p: Int, range: NSRange? = nil) {
        guard pageCount > 0 else { return }
        target = Target(page: min(max(0, p), pageCount - 1), range: range, turnDirection: 0)
    }

    @discardableResult
    func turn(forward: Bool) -> Bool {
        guard pageCount > 0 else { return false }
        let next = PdfPaging.stepPage(from: page, forward: forward, twoUp: layout == .double, pageCount: pageCount)
        guard next != page else { return false }
        target = Target(page: next, range: nil, turnDirection: forward ? 1 : -1)
        return true
    }

    /// From the view, as the reader scrolls or turns.
    func shown(_ p: Int) {
        guard p != page else { return }
        lastTurn = Date()
        page = p
        save()
        if cropMargins { verifyCrop(around: p) }
    }

    // MARK: 自动切白边

    private func captureOriginalCropBoxes() {
        guard originalCropBoxes.isEmpty, let document else { return }
        for i in 0..<document.pageCount {
            if let page = document.page(at: i) {
                originalCropBoxes[i] = page.bounds(for: .cropBox)
            }
        }
    }

    private func applyCropPreference() {
        cropTask?.cancel()
        cropTask = nil
        pageVerifyTask?.cancel()
        pageVerifyTask = nil
        guard let document, opened else { return }
        if !cropMargins {
            guard !originalCropBoxes.isEmpty else { return }
            var changed = false
            for (index, box) in originalCropBoxes {
                guard let page = document.page(at: index) else { continue }
                if page.bounds(for: .cropBox) != box {
                    page.setBounds(box, for: .cropBox)
                    changed = true
                }
            }
            if changed { cropRevision += 1 }
            return
        }
        captureOriginalCropBoxes()
        if let plan = cropPlan {
            applyCropPlan(plan)
            return
        }
        guard let url else { return }
        let focus = page
        cropTask = Task { [weak self] in
            let plan = await PdfCrop.analyze(url: url, focusPage: focus)
            guard !Task.isCancelled, let self, self.cropMargins else { return }
            self.cropPlan = plan
            self.verifiedCropPages = Set(plan.perPage.keys)
            self.applyCropPlan(plan)
        }
    }

    private func applyCropPlan(_ plan: PdfCropPlan) {
        guard let document else { return }
        captureOriginalCropBoxes()
        var changed = false
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i), let orig = originalCropBoxes[i] else { continue }
            let target = plan.rect(for: i).pdfCropBox(in: orig)
            if page.bounds(for: .cropBox) != target {
                page.setBounds(target, for: .cropBox)
                changed = true
            }
        }
        if changed { cropRevision += 1 }
    }

    /// Lazily verifies un-sampled pages as the reader navigates so a wide diagram or full-bleed
    /// plate never gets clipped by the sampled parity crop box.
    private func verifyCrop(around pageIndex: Int) {
        guard cropMargins, let url, let plan = cropPlan else { return }
        let candidates = [pageIndex, pageIndex + 1, pageIndex - 1].filter {
            $0 >= 0 && $0 < pageCount && !verifiedCropPages.contains($0)
        }
        guard !candidates.isEmpty else { return }
        pageVerifyTask?.cancel()
        pageVerifyTask = Task { [weak self] in
            var updates: [(Int, PdfCropRect)] = []
            for idx in candidates {
                if Task.isCancelled { return }
                let detected = await PdfCrop.detectSinglePage(url: url, pageIndex: idx)
                let ref = plan.rect(for: idx)
                let resolved: PdfCropRect
                if let own = detected {
                    resolved = own.isFull ? .full : own.union(ref).clampedMinimum()
                } else {
                    resolved = ref
                }
                updates.append((idx, resolved))
            }
            guard !Task.isCancelled, let self, self.cropMargins, let document = self.document else { return }
            var changed = false
            for (idx, rect) in updates {
                self.verifiedCropPages.insert(idx)
                guard let page = document.page(at: idx), let orig = self.originalCropBoxes[idx] else { continue }
                let box = rect.pdfCropBox(in: orig)
                if page.bounds(for: .cropBox) != box {
                    page.setBounds(box, for: .cropBox)
                    changed = true
                }
            }
            if changed { self.cropRevision += 1 }
        }
    }

    // MARK: 书内搜索

    func search() {
        finding?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 1, let url else { hits = []; searching = false; return }
        searching = true
        finding = Task { [weak self] in
            let found = await Self.find(q, in: url)
            guard !Task.isCancelled else { return }
            self?.hits = found
            self?.searching = false
        }
    }

    /// On a copy of the document, so a long search doesn't hold up the pages.
    @concurrent nonisolated private static func find(_ query: String, in url: URL) async -> [Hit] {
        guard let doc = PDFDocument(url: url) else { return [] }
        if doc.isLocked { doc.unlock(withPassword: "") }
        var hits: [Hit] = []
        for i in 0..<doc.pageCount {
            if Task.isCancelled || hits.count >= 300 { break }
            guard let page = doc.page(at: i), let text = page.string as NSString? else { continue }
            var from = 0
            while from < text.length, hits.count < 300 {
                let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: text.length - from))
                guard r.location != NSNotFound else { break }
                let start = max(0, r.location - 18), end = min(text.length, r.location + r.length + 40)
                let clean = { (s: String) in Self.joinLines(s) }
                hits.append(Hit(id: hits.count, page: i, range: r,
                                before: clean(text.substring(with: NSRange(location: start, length: r.location - start))),
                                match: text.substring(with: r),
                                after: clean(text.substring(with: NSRange(location: r.location + r.length, length: end - r.location - r.length)))))
                from = r.location + max(1, r.length)
            }
        }
        return hits
    }

    /// Lines of a page run together: nothing between Chinese, a space between words.
    nonisolated static func joinLines(_ s: String) -> String {
        let lines = s.split(whereSeparator: \.isNewline)
        var out = ""
        for line in lines {
            if let a = out.last, let b = line.first, a.isASCII, b.isASCII, !a.isWhitespace { out.append(" ") }
            out += line
        }
        return out
    }

    // MARK: Progress

    private func save() {
        guard !abandoned else { return }
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, !self.abandoned else { return }
                self.write(Position(section: 0, sentence: UInt32(self.page)))
            }
        }
        tick()
    }

    private func write(_ position: Position) {
        guard !abandoned else { return }
        saving = nil
        do {
            try core.saveProgress(bookId: bookID, position: position)
        } catch {
            failure = Library.message(for: error)
        }
    }

    func flush() {
        flushOnTerminate()
    }

    func refreshSyncedProgress() {
        guard !abandoned else { return }
        let mine = try? core.progress(bookId: bookID)
        let latest = try? core.latestProgress(bookId: bookID)
        updateElsewhere(mine: mine, latest: latest)
    }

    func jumpElsewhere() {
        guard let e = elsewhere else { return }
        elsewhere = nil
        let dest = min(Int(e.progress.position.sentence), max(0, pageCount - 1))
        go(to: dest)
    }

    private func updateElsewhere(mine: ReadingProgress?, latest: ReadingProgress?) {
        guard let latest, !latest.thisDevice else {
            elsewhere = nil
            return
        }
        let targetPage = min(Int(latest.position.sentence), max(0, pageCount - 1))
        if let mine {
            guard latest.at > mine.at, targetPage != page else {
                elsewhere = nil
                return
            }
            let chTitle = chapters.last(where: { $0.page <= targetPage })?.title
            elsewhere = ReaderModel.Elsewhere(
                progress: latest,
                here: mine.fraction,
                text: nil,
                chapter: chTitle ?? String(localized: "第 \(label(of: targetPage)) 页")
            )
        } else if targetPage != page {
            let hereFrac = pageCount > 0 ? Double(page) / Double(pageCount) : 0
            let chTitle = chapters.last(where: { $0.page <= targetPage })?.title
            elsewhere = ReaderModel.Elsewhere(
                progress: latest,
                here: hereFrac,
                text: nil,
                chapter: chTitle ?? String(localized: "第 \(label(of: targetPage)) 页")
            )
        }
    }

    private func flushOnTerminate() {
        guard !abandoned else { return }
        if Date().timeIntervalSince(lastTurn) < 180 { tick() }
        if saving != nil {
            saving?.cancel()
            write(Position(section: 0, sentence: UInt32(page)))
        }
    }

    /// Time spent on the pages, for 读了多久: a page left open for long doesn't count.
    private func tick() {
        let now = Date()
        let seconds = now.timeIntervalSince(since)
        since = now
        guard seconds > 0, seconds < 600 else { return }
        try? core.addTime(book: bookID, section: 0, readSeconds: UInt32(seconds.rounded()), listenSeconds: 0, day: Notes.today)
    }

    func close() {
        jumps?.cancel()
        readingTask?.cancel()
        readingTask = nil
        player?.close()
        listened(playing: false)
        finding?.cancel()
        cropTask?.cancel()
        cropTask = nil
        pageVerifyTask?.cancel()
        pageVerifyTask = nil
        terminationObserver.map(NotificationCenter.default.removeObserver)
        terminationObserver = nil
        if let documentKey { MarkedPage.clearNight(for: documentKey) }
        if !abandoned {
            if Date().timeIntervalSince(lastTurn) < 180 { tick() }
            if saving != nil {
                saving?.cancel()
                write(Position(section: 0, sentence: UInt32(page)))
            }
        }
    }

    func abandon() {
        guard !abandoned else { return }
        abandoned = true
        saving?.cancel()
        saving = nil
        jumps?.cancel()
        finding?.cancel()
        cropTask?.cancel()
        cropTask = nil
        pageVerifyTask?.cancel()
        pageVerifyTask = nil
        player?.close()
        listened(playing: false)
        terminationObserver.map(NotificationCenter.default.removeObserver)
        terminationObserver = nil
        if let documentKey { MarkedPage.clearNight(for: documentKey) }
    }

    deinit {
        if let documentKey { MarkedPage.clearNight(for: documentKey) }
    }

    // MARK: The page's sentences

    /// The sentences on a page, cut by the core from the page's text.
    func sentences(on page: Int) -> [PageSentence] {
        if let known = sentenceCache[page] { return known }
        let text = document?.page(at: page)?.string ?? ""
        let found = text.isEmpty ? [] : pageSentences(text: text)
        sentenceCache[page] = found
        return found
    }

    /// The language to read in: the book's, or else the one its words are in.
    private func language(near page: Int) -> String {
        if !language.isEmpty, language != "und" { return language }
        let sample = (page..<min(pageCount, page + 3)).flatMap { sentences(on: $0).map(\.text) }.joined(separator: " ")
        guard let found = NLLanguageRecognizer.dominantLanguage(for: sample) else { return "zh-Hans" }
        language = found == .simplifiedChinese || found == .traditionalChinese ? found.rawValue : String(found.rawValue.prefix(2))
        return language
    }

    /// What the voice reads: each page a section.
    private var script: Player.Script {
        Player.Script(
            sentences: { [weak self] p in self?.sentences(on: Int(p)).map(\.text) ?? [] },
            next: { [weak self] p in
                guard let self, Int(p) + 1 < self.pageCount else { return nil }
                return p + 1
            },
            previous: { p in p > 0 ? p - 1 : nil },
            language: { [weak self] p in self?.language(near: Int(p)) ?? "zh-Hans" },
            title: { [weak self] p in
                guard let self else { return nil }
                return self.chapters.last { $0.page <= Int(p) }?.title ?? String(localized: "第 \(self.label(of: Int(p))) 页")
            })
    }

    // MARK: 听

    var isPlaying: Bool { player?.state == .playing || player?.state == .loading }

    private func setUpPlayer() {
        guard let player else { return }
        #if os(iOS)
        player.onStartPlayback = { [weak self] in
            guard let self else { return }
            library?.stopOtherShelfPlayback(bookID: bookID)
        }
        #endif
        let rate = UserDefaults.standard.float(forKey: "player.rate")
        if rate > 0 { player.rate = rate }
        player.onSentence = { [weak self] spot, durationMs, elapsedMs, playing in
            self?.heard(spot, durationMs: durationMs, elapsedMs: elapsedMs, playing: playing)
        }
        player.onStop = { [weak self] in
            self?.readingTask?.cancel()
            self?.readingTask = nil
            self?.reading = nil
            self?.listened(playing: false)
            CaptionEngine.shared.endPlayback(source: .pdf, bookID: self?.bookID)
        }
        player.onSleep = { [weak self] spot in
            guard let self else { return }
            self.listened(playing: false)
            _ = try? self.core.addBookmark(book: self.bookID, section: 0, sentence: UInt32(spot.section))
            self.show(Library.Toast(icon: "moon.zzz", title: String(localized: "睡眠定时已结束"), detail: String(localized: "已在第 \(self.label(of: Int(spot.section))) 页添加书签")))
        }
        player.onMarkHeard = { [weak self] spot in self?.markHeard(spot) }
    }

    var rate: Float {
        get { player?.rate ?? 1 }
        set {
            player?.rate = newValue
            UserDefaults.standard.set(newValue, forKey: "player.rate")
        }
    }

    /// Pauses; or reads on — where it paused if that page is still in view, else from the top
    /// of the page in view.
    func togglePlay() {
        guard let player else { return }
        switch player.state {
        case .playing, .loading:
            player.pause()
        case .paused where player.spot.map { Int($0.section) == page } == true:
            player.resume()
        case .paused, .stopped:
            read(from: page, sentence: 0)
        }
    }

    /// 从这读.
    func read(from page: Int, sentence: Int) {
        guard let player else { return }
        player.play(from: Position(section: UInt32(page), sentence: UInt32(sentence)))
        if player.state == .stopped {
            failure = String(localized: "此后无可提取文本，暂不支持朗读纯图片扫描版 PDF。")
        }
    }

    /// The voice moved on: progressively light up the sentence as it is spoken, and turn the page with it.
    private func heard(_ spot: Player.Spot, durationMs: Double = 0, elapsedMs: Double = 0, playing: Bool) {
        readingTask?.cancel()
        readingTask = nil
        let p = Int(spot.section)
        let all = sentences(on: p)
        guard all.indices.contains(spot.sentence) else { return }
        let s = all[spot.sentence]
        let startLoc = Int(s.start)
        let totalLen = max(0, Int(s.end - s.start))
        if reading?.page != p, p != page { go(to: p) }

        func spokenLength(at ms: Double) -> Int {
            guard totalLen > 0 else { return 0 }
            if durationMs <= 0 { return playing ? 1 : totalLen }
            if ms >= durationMs { return totalLen }
            if ms <= 0 && !playing { return 0 }
            let frac = min(1, max(0, ms / durationMs))
            return min(totalLen, max(1, Int(ceil(frac * Double(totalLen)))))
        }

        let initial = Reading(
            page: p,
            sentence: spot.sentence,
            count: all.count,
            range: NSRange(location: startLoc, length: spokenLength(at: elapsedMs))
        )
        if reading != initial { reading = initial }
        listened(playing: playing)
        let caption = CaptionEngine.shared
        caption.onTogglePlay = { [weak self] in self?.togglePlay() }
        caption.onPrevious = { [weak self] in self?.player?.skip(forward: false) }
        caption.onNext = { [weak self] in self?.player?.skip(forward: true) }
        caption.onMarkHeard = { [weak self] in
            guard let self, let cur = self.player?.spot else { return }
            self.markHeard(cur)
        }
        caption.onJumpToSource = { [weak self] in
            guard let self else { return }
            self.go(to: p)
            #if os(macOS)
            if !OneWindowPerBook.bringToFront(self.bookID) {
                CaptionEngine.shared.onOpenBook?(self.bookID)
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
            #else
            if self.library?.presented != self.bookID {
                self.library?.presented = self.bookID
            }
            #endif
        }
        caption.onChangeRate = { [weak self] r in self?.rate = Float(r) }
        let targetPage = spot.section
        let sentenceCount = all.count
        caption.onSeekLine = { [weak self] targetIdx in
            guard let self, let player = self.player, sentenceCount > 0 else { return }
            let clamped = max(0, min(sentenceCount - 1, targetIdx))
            player.play(from: Position(section: targetPage, sentence: UInt32(clamped)))
        }
        let effRate = max(0.5, Double(rate))
        let remChars = all[spot.sentence...].reduce(0) { $0 + max(4, $1.text.count) }
        let remSec = max(1, Int((Double(remChars) * 0.21 / effRate).rounded()))
        caption.updatePlayback(
            line: CaptionLiveLine(
                source: .pdf,
                bookID: bookID,
                bookTitle: title,
                chapterTitle: String(localized: "第 \(label(of: p)) 页"),
                text: s.text,
                prevText: spot.sentence > 0 ? all[spot.sentence - 1].text : "",
                nextText: spot.sentence + 1 < all.count ? all[spot.sentence + 1].text : "",
                seqLabel: String(format: "%02d / %02d", spot.sentence + 1, max(1, all.count)),
                lineIndex: spot.sentence,
                totalLines: all.count,
                remainingSeconds: remSec
            ),
            durationMs: durationMs > 0 ? durationMs : max(1200, Double(s.text.count) * 210),
            elapsedMs: elapsedMs,
            playing: playing,
            rate: effRate
        )

        guard playing, durationMs > 0, elapsedMs < durationMs, totalLen > 0 else { return }
        let anchorAt = Date()
        let count = all.count
        readingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(55))
                guard !Task.isCancelled, let self else { return }
                let curMs = elapsedMs + Date().timeIntervalSince(anchorAt) * 1000
                let len = spokenLength(at: curMs)
                let next = Reading(page: p, sentence: spot.sentence, count: count, range: NSRange(location: startLoc, length: len))
                if self.reading != next { self.reading = next }
                if curMs >= durationMs { return }
            }
        }
    }

    /// Time spent listening, for 听了多久; and 听中 on the shelf.
    private func listened(playing: Bool) {
        let now = Date()
        if let since = listenSince {
            let seconds = now.timeIntervalSince(since)
            if seconds > 0, seconds < 120 {
                try? core.addTime(book: bookID, section: 0, readSeconds: 0, listenSeconds: UInt32(seconds.rounded()), day: Notes.today)
            }
        }
        listenSince = playing ? now : nil
        guard let library else { return }
        if playing {
            if library.listening != bookID { library.listening = bookID }
        } else if library.listening == bookID {
            library.listening = nil
        }
    }

    /// Minutes of listening left on the page in view at this speed.
    var minutesLeftOnPage: Int {
        let all = sentences(on: reading?.page ?? page)
        let from = reading?.page == page ? reading?.sentence ?? 0 : 0
        let chars = all.dropFirst(from).reduce(0) { $0 + $1.text.count }
        return max(1, Int((Double(chars) / 220 / Double(max(0.5, rate))).rounded()))
    }

    // MARK: 划线 and 想法

    /// A selection on the pages as the core keeps it: page and offset at each end.
    struct Span {
        let start: TextPoint
        let end: TextPoint
        let text: String
    }

    func span(of selection: PDFSelection) -> Span? {
        guard let document else { return nil }
        let pages = selection.pages
        guard let first = pages.first, let last = pages.last else { return nil }
        let a = selection.range(at: 0, on: first)
        let lastCount = selection.numberOfTextRanges(on: last)
        guard a.location != NSNotFound, lastCount > 0 else { return nil }
        let b = selection.range(at: lastCount - 1, on: last)
        let text = Self.joinLines(selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, b.location != NSNotFound else { return nil }
        return Span(start: TextPoint(sentence: UInt32(document.index(for: first)), offset: UInt32(a.location)),
                    end: TextPoint(sentence: UInt32(document.index(for: last)), offset: UInt32(b.location + b.length)),
                    text: text)
    }

    /// The pieces of a highlight, a page at a time.
    func selections(of mark: Mark) -> [PDFSelection] {
        guard let document else { return [] }
        var out: [PDFSelection] = []
        for p in Int(mark.start.sentence)...max(Int(mark.start.sentence), Int(mark.end.sentence)) {
            guard let page = document.page(at: p) else { continue }
            let length = (page.string as NSString?)?.length ?? 0
            let from = p == Int(mark.start.sentence) ? Int(mark.start.offset) : 0
            let to = p == Int(mark.end.sentence) ? Int(mark.end.offset) : length
            guard to > from, to <= length, let piece = page.selection(for: NSRange(location: from, length: to - from)) else { continue }
            out.append(piece)
        }
        return out
    }

    @discardableResult
    func mark(_ selection: PDFSelection, style: MarkStyle? = nil) -> Mark? {
        guard let span = span(of: selection) else { return nil }
        let style = style ?? lastStyle
        remember(style)
        do {
            let mark = try core.addMark(book: bookID, section: 0, start: span.start, end: span.end, text: span.text, style: style, note: nil)
            reloadMarks()
            return mark
        } catch {
            failure = Library.message(for: error)
            return nil
        }
    }

    /// 写想法 on the selection: highlighted first, then the thought.
    func writeNote(on selection: PDFSelection) {
        if let mark = mark(selection) { writing = mark }
    }

    func setStyle(_ style: MarkStyle, of mark: Mark) {
        remember(style)
        run { try $0.core.setMarkStyle(book: $0.bookID, id: mark.id, style: style) }
    }

    func setNote(_ note: String?, of mark: Mark) {
        run { try $0.core.setMarkNote(book: $0.bookID, id: mark.id, note: note) }
    }

    /// 双击耳机: the sentence just heard, highlighted in the last colour used.
    func markHeard(_ spot: Player.Spot) {
        let page = Int(spot.section)
        let all = sentences(on: page)
        guard all.indices.contains(spot.sentence) else { return }
        let s = all[spot.sentence]
        let known = Set(marks.map(\.id))
        var made: Mark?
        run { made = try $0.core.markHeard(book: $0.bookID, section: 0, start: TextPoint(sentence: UInt32(page), offset: s.start),
                                             end: TextPoint(sentence: UInt32(page), offset: s.end), text: s.text, style: $0.lastStyle) }
        guard let made else { return }
        let new = !known.contains(made.id)
        show(Library.Toast(icon: "headphones", title: new ? String(localized: "已标注刚听到的句子") : String(localized: "该句已有划线"), detail: "“\(s.text.prefix(16))”",
                           undo: new ? { [weak self] in self?.run { try $0.core.deleteMark(book: $0.bookID, id: made.id) } } : nil))
    }

    func deleteMark(_ mark: Mark) {
        run { try $0.core.deleteMark(book: $0.bookID, id: mark.id) }
        show(Library.Toast(icon: "highlighter", danger: true, title: String(localized: "已删除划线"),
                           detail: mark.note == nil ? "“\(mark.text.prefix(16))”" : String(localized: "关联想法已一并删除")) { [weak self] in
            self?.run { try $0.core.restoreMark(book: $0.bookID, id: mark.id) }
        })
    }

    func go(to mark: Mark) {
        go(to: Int(mark.start.sentence), range: selections(of: mark).isEmpty ? nil
            : NSRange(location: Int(mark.start.offset), length: mark.start.sentence == mark.end.sentence ? Int(mark.end.offset - mark.start.offset) : 0))
    }

    /// The page and sentence where a selection starts, to read from.
    func sentence(at selection: PDFSelection) -> (page: Int, sentence: Int)? {
        guard let span = span(of: selection) else { return nil }
        let p = Int(span.start.sentence)
        let offset = span.start.offset
        let i = sentences(on: p).lastIndex { $0.start <= offset } ?? 0
        return (p, i)
    }

    func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        show(Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制"), detail: "“\(text.prefix(16))”"))
    }

    func reloadMarks() {
        marks = (try? core.marks(book: bookID)) ?? []
        NotificationCenter.default.post(name: .notesChanged, object: bookID)
    }

    private func remember(_ style: MarkStyle) {
        lastStyle = style
        UserDefaults.standard.set(style.css, forKey: "reader.markStyle")
    }

    private func run(_ work: (PdfModel) throws -> Void) {
        do {
            try work(self)
        } catch {
            failure = Library.message(for: error)
        }
        reloadMarks()
    }

    func show(_ toast: Library.Toast) {
        self.toast = toast
        Task { [weak self] in
            await Library.waitToast(toast)
            if self?.toast?.id == toast.id { self?.toast = nil }
        }
    }

    func undoToast() {
        guard let toast else { return }
        self.toast = nil
        toast.undo?()
    }

    #if DEBUG
    /// `-debugPdfMarks 1`: a few highlights on the page in view, and its fourth sentence lit as
    /// if being read, to look at without sound.
    func debugMarks() {
        let all = sentences(on: page)
        let styles: [MarkStyle] = [.yellow, .wave, .underline, .blue, .dotted]
        if marks.isEmpty {
            for (i, style) in styles.enumerated() where all.indices.contains(i * 2) {
                let s = all[i * 2]
                _ = try? core.addMark(book: bookID, section: 0, start: TextPoint(sentence: UInt32(page), offset: s.start),
                                      end: TextPoint(sentence: UInt32(page), offset: s.end), text: s.text, style: style,
                                      note: style == .wave ? String(localized: "这一句写得真好。") : nil)
            }
            reloadMarks()
        }
        if all.indices.contains(3) {
            let s = all[3]
            reading = Reading(page: page, sentence: 3, count: all.count, range: NSRange(location: Int(s.start), length: Int(s.end - s.start)))
        }
    }

    /// `-debugPdfVoice 1`: what the voice would read, written to the log, and the voice moved
    /// on to the next page's third sentence — without a sound.
    func debugVoice() {
        let script = script
        let p = UInt32(page)
        NSLog("debugPdfVoice language=%@ title=%@ next=%@ previous=%@", script.language(p), script.title(p) ?? "-",
              script.next(p).map(String.init) ?? "-", script.previous(p).map(String.init) ?? "-")
        for (i, s) in script.sentences(p + 1).prefix(4).enumerated() { NSLog("debugPdfVoice %d: %@", i, s) }
        heard(Player.Spot(section: p + 1, sentence: 2), playing: false)
    }
    #endif
}

// MARK: - Unified PDF Reading Session (Single Shell for Original PDF ⇄ Text Reflow)

/// Coordinates one open PDF book inside a single persistent reader shell so switching between
/// original PDF pages (`pdf`) and reflowable text (`reflow`) only swaps the center stage while
/// keeping toolbar, side panels, companion, notes, and bottom controls completely stationary.
@MainActor
@Observable
final class PdfReaderSession {
    enum Mode: String, Equatable {
        case original
        case reflow
    }

    struct UnifiedMark: Identifiable {
        enum Source: String, Equatable {
            case original
            case reflow
        }
        let mark: Mark
        let source: Source
        let pageIndex: Int
        var id: String { "\(source.rawValue)-\(mark.id)" }
    }

    let library: Library
    let bookID: String
    let pdf: PdfModel
    var reflow: ReaderModel?
    var mode: Mode
    var preparingReflow = false
    var preparingCompanion = false
    var scannedOnly = false
    var companionError: String?

    @ObservationIgnored private var reflowTask: Task<Void, Never>?
    @ObservationIgnored private var companionTask: Task<Void, Never>?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var cachedReflowMarkPages: [String: Int] = [:]
    @ObservationIgnored lazy var noteSender: NoteSender = NoteSender(core: library.core) { [weak self] toast in
        guard let self else { return }
        if self.isReflow, let reflow = self.reflow {
            reflow.show(toast)
        } else {
            self.pdf.show(toast)
        }
    }

    static func reflowPrefKey(_ id: String) -> String { "pdf.reflow.\(id)" }
    static func prefersReflow(_ id: String) -> Bool { UserDefaults.standard.bool(forKey: reflowPrefKey(id)) }

    init(
        library: Library,
        bookID: String,
        adoptedPdf: PdfModel? = nil,
        adoptedReflow: ReaderModel? = nil
    ) {
        self.library = library
        self.bookID = bookID
        let pdfModel = adoptedPdf ?? PdfModel(library: library, bookID: bookID)
        self.pdf = pdfModel
        library.openPdfs.add(pdfModel)

        if let adoptedReflow {
            self.reflow = adoptedReflow
            self.mode = .reflow
            library.openModels.add(adoptedReflow)
            wireReflowHooks(adoptedReflow)
        } else {
            self.mode = .original
            if adoptedPdf == nil, pdfModel.opened {
                AirTraffic.trackReadingOpened(format: "pdf", paperTheme: pdfModel.night ? "dark" : "plain")
                if Self.prefersReflow(bookID) {
                    switchToReflow(fromPage: pdfModel.page, fallbackSilently: true)
                }
            }
        }
    }

    var isReflow: Bool { mode == .reflow && reflow != nil }

    var activePlayer: Player? {
        if mode == .reflow, let reflow { return reflow.player }
        return pdf.player
    }

    var activeIsPlaying: Bool {
        if mode == .reflow, let reflow { return reflow.isPlaying }
        return pdf.isPlaying
    }

    func togglePlay() {
        if mode == .reflow, let reflow {
            reflow.togglePlay()
        } else {
            pdf.togglePlay()
        }
    }

    func toggleMode() {
        if mode == .reflow {
            switchToOriginal()
        } else {
            switchToReflow(fromPage: pdf.page, fallbackSilently: false)
        }
    }

    func switchToReflow(
        fromPage: Int? = nil,
        enableTranslate: TranslateMode? = nil,
        targetLang: String? = nil,
        engineID: String? = nil,
        fallbackSilently: Bool = false
    ) {
        let sourcePage = fromPage ?? pdf.page
        let targetPos = try? library.core.pdfReflowPositionForPage(
            pdfBookId: bookID,
            page: UInt32(max(0, sourcePage))
        )

        if let existing = reflow {
            if pdf.isPlaying { pdf.player?.pause() }
            if let targetPos {
                existing.jump(section: targetPos.section, sentence: Int(targetPos.sentence))
            }
            if let targetLang { existing.selectTranslateTargetLang(targetLang) }
            if let engineID { existing.selectBilingualEngine(engineID) }
            if let enableTranslate { existing.setTranslateMode(enableTranslate) }
            UserDefaults.standard.set(true, forKey: Self.reflowPrefKey(bookID))
            withAnimation(YYMotion.standard) { mode = .reflow }
            return
        }

        guard !preparingReflow else { return }
        reflowTask?.cancel()
        preparingReflow = true
        let core = library.core
        let id = bookID
        reflowTask = Task { [weak self] in
            do {
                let result = try await Self.preparePdfReflow(core, bookID: id)
                guard !Task.isCancelled, let self, !self.closed else { return }
                self.preparingReflow = false
                switch result.state {
                case .ready:
                    let mappedPos = try? core.pdfReflowPositionForPage(
                        pdfBookId: id,
                        page: UInt32(max(0, sourcePage))
                    )
                    if self.pdf.isPlaying { self.pdf.player?.pause() }
                    let opened = self.reflow ?? ReaderModel(
                        library: self.library,
                        bookID: result.reflowBookId,
                        parentPdfID: id,
                        initialPosition: mappedPos
                    )
                    if self.reflow == nil {
                        self.reflow = opened
                        self.library.openModels.add(opened)
                        self.wireReflowHooks(opened)
                    } else if let mappedPos {
                        opened.jump(section: mappedPos.section, sentence: Int(mappedPos.sentence))
                    }
                    if let targetLang { opened.selectTranslateTargetLang(targetLang) }
                    if let engineID { opened.selectBilingualEngine(engineID) }
                    if let enableTranslate { opened.setTranslateMode(enableTranslate) }
                    UserDefaults.standard.set(true, forKey: Self.reflowPrefKey(id))
                    withAnimation(YYMotion.standard) { self.mode = .reflow }
                case .scannedOnly:
                    self.scannedOnly = true
                    self.companionError = String(localized: "此 PDF 为图片扫描版，暂无可提取的文字内容")
                    UserDefaults.standard.set(false, forKey: Self.reflowPrefKey(id))
                    if !fallbackSilently {
                        self.pdf.show(Library.Toast(
                            icon: "doc.viewfinder",
                            title: String(localized: "无法生成文本重排"),
                            detail: String(localized: "此 PDF 为图片扫描版，暂无可提取的文字内容")
                        ))
                    }
                }
            } catch {
                guard !Task.isCancelled, let self, !self.closed else { return }
                self.preparingReflow = false
                UserDefaults.standard.set(false, forKey: Self.reflowPrefKey(id))
                if !fallbackSilently {
                    self.pdf.show(Library.Toast(
                        icon: "exclamationmark.triangle",
                        danger: true,
                        title: String(localized: "无法生成文本重排"),
                        detail: Library.message(for: error)
                    ))
                }
            }
        }
    }

    func switchToOriginal() {
        reflowTask?.cancel()
        reflowTask = nil
        preparingReflow = false
        if let current = reflow {
            let pos = current.pager.position
                ?? (try? library.core.progress(bookId: current.bookID))?.position
                ?? Position(section: current.section ?? 0, sentence: UInt32(max(0, current.sentence)))
            if let mapped = try? library.core.pdfPageForReflowPosition(
                pdfBookId: bookID,
                section: pos.section,
                sentence: pos.sentence
            ) {
                pdf.go(to: Int(mapped))
            }
            if current.isPlaying { current.player?.pause() }
            current.flush()
        }
        UserDefaults.standard.set(false, forKey: Self.reflowPrefKey(bookID))
        withAnimation(YYMotion.standard) { mode = .original }
    }

    /// Prepares the hidden reflow text layer in the background so 书伴 AI works right beside
    /// original PDF pages without forcing a mode switch.
    func ensureReflowForCompanion(quote: String? = nil) {
        if let existing = reflow {
            if mode == .original {
                syncReflowAnchorToCurrentPdfPage()
            }
            if let quote {
                existing.companionQuote = quote
            }
            return
        }
        if scannedOnly {
            companionError = String(localized: "此 PDF 为图片扫描版，暂无可提取的文字内容")
            return
        }
        guard !preparingCompanion else { return }
        companionError = nil
        preparingCompanion = true
        let core = library.core
        let id = bookID
        let startPage = pdf.page
        companionTask?.cancel()
        companionTask = Task { [weak self] in
            do {
                let result = try await Self.preparePdfReflow(core, bookID: id)
                guard !Task.isCancelled, let self, !self.closed else { return }
                self.preparingCompanion = false
                switch result.state {
                case .ready:
                    let mappedPos = try? core.pdfReflowPositionForPage(
                        pdfBookId: id,
                        page: UInt32(max(0, startPage))
                    )
                    if self.reflow == nil {
                        let opened = ReaderModel(
                            library: self.library,
                            bookID: result.reflowBookId,
                            parentPdfID: id,
                            initialPosition: mappedPos
                        )
                        self.reflow = opened
                        self.library.openModels.add(opened)
                        self.wireReflowHooks(opened)
                    }
                    if let quote {
                        self.reflow?.companionQuote = quote
                    }
                case .scannedOnly:
                    self.scannedOnly = true
                    self.companionError = String(localized: "此 PDF 为图片扫描版，暂无可提取的文字内容")
                }
            } catch {
                guard !Task.isCancelled, let self, !self.closed else { return }
                self.preparingCompanion = false
                self.companionError = Library.message(for: error)
            }
        }
    }

    private func wireReflowHooks(_ model: ReaderModel) {
        model.onJumpToCompanionSource = { [weak self] pos in
            guard let self, self.mode == .original else { return false }
            if let mapped = try? self.library.core.pdfPageForReflowPosition(
                pdfBookId: self.bookID,
                section: pos.section,
                sentence: pos.sentence
            ) {
                self.pdf.go(to: Int(mapped))
                return true
            }
            return false
        }
        model.onPlayFromCompanionSource = { [weak self] pos in
            guard let self, self.mode == .original else { return false }
            if let mapped = try? self.library.core.pdfPageForReflowPosition(
                pdfBookId: self.bookID,
                section: pos.section,
                sentence: pos.sentence
            ) {
                self.pdf.read(from: Int(mapped), sentence: 0)
                return true
            }
            return false
        }
    }

    var shelfBookSummary: BookSummary? {
        library.books.first { $0.id == bookID }
    }

    var unifiedExportBook: NoteExport.Book? {
        let items = unifiedMarks
        guard !items.isEmpty else { return nil }
        var chapters: [(String, [Mark])] = []
        for entry in items {
            let title = pdf.chapters.last { $0.page <= entry.pageIndex }?.title
                ?? String(localized: "第 \(pdf.label(of: entry.pageIndex)) 页")
            if chapters.last?.0 == title {
                chapters[chapters.count - 1].1.append(entry.mark)
            } else {
                chapters.append((title, [entry.mark]))
            }
        }
        return NoteExport.Book(id: bookID, title: pdf.title, author: pdf.author, chapters: chapters)
    }

    var unifiedNotesMarkdown: String {
        var out = String(localized: "# 《\(pdf.title)》笔记\n")
        for (chapter, list) in unifiedExportBook?.chapters ?? [] {
            out += "\n## \(chapter)\n"
            for m in list {
                out += "\n> \(m.text)\n"
                if let note = m.note, !note.isEmpty {
                    out += "\n\(note)\n"
                }
            }
        }
        return out
    }

    /// Keeps companion reading context aligned with the active original PDF page.
    func syncReflowAnchorToCurrentPdfPage() {
        guard mode == .original, let reflow else { return }
        if let pos = try? library.core.pdfReflowPositionForPage(
            pdfBookId: bookID,
            page: UInt32(max(0, pdf.page))
        ) {
            reflow.jump(section: pos.section, sentence: Int(pos.sentence))
        }
    }

    // MARK: Unified Notes (Original PDF + Reflow)

    var unifiedMarks: [UnifiedMark] {
        var list: [UnifiedMark] = pdf.marks.map {
            UnifiedMark(mark: $0, source: .original, pageIndex: Int($0.start.sentence))
        }
        if let reflow {
            for m in reflow.marks {
                let p: Int
                if let cached = cachedReflowMarkPages[m.id] {
                    p = cached
                } else {
                    let resolved = (try? library.core.pdfPageForReflowPosition(
                        pdfBookId: bookID,
                        section: m.section,
                        sentence: m.start.sentence
                    )).map(Int.init) ?? 0
                    cachedReflowMarkPages[m.id] = resolved
                    p = resolved
                }
                list.append(UnifiedMark(mark: m, source: .reflow, pageIndex: p))
            }
        }
        list.sort { a, b in
            if a.pageIndex != b.pageIndex { return a.pageIndex < b.pageIndex }
            if a.mark.start.sentence != b.mark.start.sentence { return a.mark.start.sentence < b.mark.start.sentence }
            return a.mark.start.offset < b.mark.start.offset
        }
        return list
    }

    func jump(to item: UnifiedMark) {
        switch (mode, item.source) {
        case (.original, .original):
            pdf.go(to: item.mark)
        case (.original, .reflow):
            pdf.go(to: item.pageIndex)
        case (.reflow, .reflow):
            reflow?.jump(section: item.mark.section, sentence: Int(item.mark.start.sentence))
        case (.reflow, .original):
            if let pos = try? library.core.pdfReflowPositionForPage(
                pdfBookId: bookID,
                page: UInt32(max(0, item.pageIndex))
            ) {
                reflow?.jump(section: pos.section, sentence: Int(pos.sentence))
            }
        }
    }

    func setNote(_ text: String?, for item: UnifiedMark) {
        switch item.source {
        case .original: pdf.setNote(text, of: item.mark)
        case .reflow: reflow?.setNote(text, of: item.mark)
        }
    }

    func setStyle(_ style: MarkStyle, for item: UnifiedMark) {
        switch item.source {
        case .original: pdf.setStyle(style, of: item.mark)
        case .reflow: reflow?.setStyle(style, of: item.mark)
        }
    }

    func delete(_ item: UnifiedMark) {
        switch item.source {
        case .original: pdf.deleteMark(item.mark)
        case .reflow: reflow?.deleteMark(item.mark)
        }
    }

    func readFrom(_ item: UnifiedMark) {
        switch (mode, item.source) {
        case (.original, .original):
            let p = Int(item.mark.start.sentence)
            let i = pdf.sentences(on: p).lastIndex { $0.start <= item.mark.start.offset } ?? 0
            pdf.read(from: p, sentence: i)
        case (.original, .reflow):
            pdf.read(from: item.pageIndex, sentence: 0)
        case (.reflow, .reflow):
            reflow?.read(from: item.mark.section, sentence: Int(item.mark.start.sentence))
        case (.reflow, .original):
            if let pos = try? library.core.pdfReflowPositionForPage(
                pdfBookId: bookID,
                page: UInt32(max(0, item.pageIndex))
            ) {
                reflow?.read(from: pos.section, sentence: Int(pos.sentence))
            }
        }
    }

    func copy(_ item: UnifiedMark) {
        switch item.source {
        case .original: pdf.copy(item.mark.text)
        case .reflow: reflow?.copyText(item.mark.text)
        }
    }

    // MARK: Lifecycle

    func handleDisappear() {
        reflowTask?.cancel()
        reflowTask = nil
        companionTask?.cancel()
        companionTask = nil
        preparingReflow = false
        preparingCompanion = false
        closed = true

        library.openPdfs.remove(pdf)
        if let reflow { library.openModels.remove(reflow) }

        #if os(iOS)
        if let reflow, reflow.isPlaying {
            reflow.flush()
            library.nowPlaying = reflow
            pdf.close()
        } else if pdf.isPlaying {
            pdf.flush()
            library.nowPlaying = pdf
            reflow?.close()
        } else {
            pdf.close()
            reflow?.close()
        }
        #else
        if let reflow, library.nowPlaying === reflow {
            reflow.flush()
        } else {
            reflow?.close()
        }
        if library.nowPlaying === pdf {
            pdf.flush()
        } else {
            pdf.close()
        }
        #endif
    }

    func abandon() {
        reflowTask?.cancel()
        reflowTask = nil
        companionTask?.cancel()
        companionTask = nil
        closed = true
        library.openPdfs.remove(pdf)
        if let reflow { library.openModels.remove(reflow) }
        pdf.abandon()
        reflow?.abandon()
    }

    @concurrent nonisolated private static func preparePdfReflow(_ core: YuyueCore, bookID: String) async throws -> PdfReflowResult {
        try core.preparePdfReflow(pdfBookId: bookID, sourcePath: nil)
    }
}
