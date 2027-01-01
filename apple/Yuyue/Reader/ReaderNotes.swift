import SwiftUI
import YuyueCore

/// What the floating panel on the right of the Mac window shows.
enum ReaderPanel: String {
    case toc, notes, search, companion
}

/// Text selected on the page: where, and the lines it covers (in the pager's coordinates).
struct TextSelection: Equatable {
    var section: UInt32
    var start: ReaderMessage.Point
    var end: ReaderMessage.Point
    var text: String
    var rect: CGRect
}

/// A highlight clicked on the page, and where.
struct OpenMark: Equatable {
    var mark: Mark
    var at: CGPoint
    var rect: CGRect? = nil
    /// Foreign word hit at the tap point inside this highlight, for quick dictionary lookup.
    var word: ReaderMessage.Word? = nil
}

/// Counts the time spent in a section: reading while pages are being turned, listening while
/// the voice reads.
struct TimeClock {
    var lastTurn = Date()
    var since = Date()
}

extension MarkStyle {
    /// As the reader names it (contract §8).
    var css: String {
        switch self {
        case .yellow: "yellow"
        case .blue: "blue"
        case .pink: "pink"
        case .wave: "wave"
        case .underline: "underline"
        case .dotted: "dotted"
        }
    }

    var name: String {
        switch self {
        case .yellow: String(localized: "黄色")
        case .blue: String(localized: "蓝色")
        case .pink: String(localized: "粉色")
        case .wave: String(localized: "波浪线")
        case .underline: String(localized: "下划线")
        case .dotted: String(localized: "点线")
        }
    }

    /// The four that 1–4 put down.
    static let colours: [MarkStyle] = [.yellow, .blue, .pink, .wave]
    static let lines: [MarkStyle] = [.underline, .dotted]
    /// The three background-fill highlights (left group in the selection bar).
    static let fillStyles: [MarkStyle] = [.yellow, .blue, .pink]
    /// The three line-drawn highlights (right capsule rail in the selection bar).
    static let strokeStyles: [MarkStyle] = [.wave, .underline, .dotted]

    /// Whether it colours behind the words (the others draw a line under them).
    var fills: Bool { [.yellow, .blue, .pink].contains(self) }

    var fill: Color {
        switch self {
        case .yellow: YYColor.mkY
        case .blue: YYColor.mkB
        case .pink: YYColor.mkP
        default: .clear
        }
    }

    /// Slightly richer watercolor drop face for circular swatch buttons on floating cards.
    var swatchFill: Color {
        switch self {
        case .yellow: Color.yyDynamic(light: YYRGBA(245, 214, 120), dark: YYRGBA(222, 192, 107))
        case .blue: Color.yyDynamic(light: YYRGBA(166, 212, 238), dark: YYRGBA(133, 184, 212))
        case .pink: Color.yyDynamic(light: YYRGBA(238, 172, 162), dark: YYRGBA(217, 148, 138))
        default: .clear
        }
    }

    /// Refined warm vermilion used for wavy marks, matching `--yy-mk-wave` in reader.css.
    static let waveInk = Color.yyDynamic(light: YYRGBA(222, 114, 98), dark: YYRGBA(227, 130, 117))

    init?(css: String) {
        guard let style = MarkStyle.colours.first(where: { $0.css == css }) ?? MarkStyle.lines.first(where: { $0.css == css }) else { return nil }
        self = style
    }
}

extension ReaderModel {
    private static let styleKey = "reader.markStyle"

    @concurrent nonisolated private static func fetchInitialNotes(
        core: YuyueCore,
        bookID: String
    ) async -> (marks: [Mark], bookmarks: [Bookmark], times: [UInt32: SectionTime]) {
        let marks = (try? core.marks(book: bookID)) ?? []
        let bookmarks = (try? core.bookmarks(book: bookID)) ?? []
        let times = Dictionary(((try? core.sectionTimes(book: bookID)) ?? []).map { ($0.section, $0) }) { a, _ in a }
        return (marks, bookmarks, times)
    }

    func loadNotes() {
        if let saved = UserDefaults.standard.string(forKey: Self.styleKey), let style = MarkStyle(css: saved) {
            lastStyle = style
        }
        let core = self.core
        let bookID = self.bookID
        Task { [weak self] in
            let fetched = await Self.fetchInitialNotes(core: core, bookID: bookID)
            guard let self, !self.retired else { return }
            if self.marks.isEmpty && !fetched.marks.isEmpty {
                self.marks = fetched.marks
                self.pager.setMarks(fetched.marks)
            }
            if self.bookmarks.isEmpty && !fetched.bookmarks.isEmpty {
                self.bookmarks = fetched.bookmarks
            }
            if self.times.isEmpty && !fetched.times.isEmpty {
                self.times = fetched.times
            }
        }
    }

    func reloadNotes(notify: Bool = true) {
        marks = (try? core.marks(book: bookID)) ?? []
        bookmarks = (try? core.bookmarks(book: bookID)) ?? []
        pager.setMarks(marks)
        if notify {
            NotificationCenter.default.post(name: .notesChanged, object: bookID)
        }
    }

    // MARK: Highlights

    /// Highlights the selection in `style` (the last one used when nil). Returns the new mark.
    @discardableResult
    func mark(_ style: MarkStyle? = nil, note: String? = nil) -> Mark? {
        guard let selection else { return nil }
        let style = style ?? lastStyle
        remember(style)
        do {
            let mark = try core.addMark(
                book: bookID, section: selection.section,
                start: TextPoint(sentence: UInt32(selection.start.s), offset: UInt32(selection.start.o)),
                end: TextPoint(sentence: UInt32(selection.end.s), offset: UInt32(selection.end.o)),
                text: selection.text.trimmingCharacters(in: .whitespacesAndNewlines), style: style, note: note)
            self.selection = nil
            self.overlappingSelectionMark = nil
            pager.clearSelection()
            pager.keepShown(mark.id)
            reloadNotes()
            return mark
        } catch {
            failure = Library.message(for: error)
            return nil
        }
    }

    func setStyle(_ style: MarkStyle, of mark: Mark) {
        remember(style)
        run { try $0.core.setMarkStyle(book: $0.bookID, id: mark.id, style: style) }
        if openMark?.mark.id == mark.id, let fresh = marks.first(where: { $0.id == mark.id }) { openMark?.mark = fresh }
    }

    func setNote(_ note: String?, of mark: Mark) {
        let cleaned = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        let previous = mark.note
        run { try $0.core.setMarkNote(book: $0.bookID, id: mark.id, note: normalized) }
        if openMark?.mark.id == mark.id, let fresh = marks.first(where: { $0.id == mark.id }) { openMark?.mark = fresh }
        if previous != nil, normalized == nil {
            show(Library.Toast(icon: "highlighter", title: String(localized: "已清空想法"), detail: String(localized: "原划线已保留")) { [weak self] in
                self?.run { try $0.core.setMarkNote(book: $0.bookID, id: mark.id, note: previous) }
                if self?.openMark?.mark.id == mark.id, let fresh = self?.marks.first(where: { $0.id == mark.id }) { self?.openMark?.mark = fresh }
            })
        }
    }

    func setRange(start: TextPoint, end: TextPoint, text: String, of mark: Mark, rect: CGRect? = nil) {
        let prevStart = mark.start, prevEnd = mark.end, prevText = mark.text
        run { try $0.core.setMarkRange(book: $0.bookID, id: mark.id, start: start, end: end, text: text) }
        if let fresh = marks.first(where: { $0.id == mark.id }) {
            if openMark?.mark.id == mark.id {
                let at = rect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? openMark?.at ?? .zero
                openMark = OpenMark(mark: fresh, at: at, rect: rect ?? openMark?.rect)
            }
            pager.setActiveMark(openMark?.mark.id)
        }
        show(Library.Toast(icon: "arrow.left.and.right", title: String(localized: "已调整划线范围"), detail: "“\(text.prefix(16))”") { [weak self] in
            self?.run { try $0.core.setMarkRange(book: $0.bookID, id: mark.id, start: prevStart, end: prevEnd, text: prevText) }
            if self?.openMark?.mark.id == mark.id, let fresh = self?.marks.first(where: { $0.id == mark.id }) {
                self?.openMark?.mark = fresh
                self?.pager.setActiveMark(fresh.id)
            }
        })
    }

    func expandMarkToSentence(_ mark: Mark) {
        pager.expandMarkToSentence(mark.id)
    }

    /// Jumps to a mark and highlights its draggable boundary handles on the page.
    func adjustRange(of mark: Mark) {
        go(to: mark)
        openMark = nil
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self else { return }
            let fresh = self.marks.first(where: { $0.id == mark.id }) ?? mark
            self.pager.setActiveMark(fresh.id, pulse: true)
            let rect = await self.pager.rect(of: fresh)
            let at = rect.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 200, y: 200)
            self.openMark = OpenMark(mark: fresh, at: at, rect: rect)
            self.pager.setActiveMark(fresh.id, pulse: true)
        }
    }

    func copyQuoteAndNote(_ mark: Mark) {
        let title = detail?.summary.title ?? ""
        let chapter = detail?.chapterTitle(for: mark.section)
        var parts = ["> \(mark.text)"]
        if let note = mark.note, !note.isEmpty { parts.append(note) }
        if !title.isEmpty {
            let suffix = (chapter != nil && chapter != title) ? "——《\(title)》\(chapter!)" : "——《\(title)》"
            parts.append(suffix)
        }
        copyText(parts.joined(separator: "\n\n"))
    }

    /// 双击耳机: the sentence just heard, highlighted in the last colour used.
    func markHeard(_ spot: Player.Spot) {
        guard let all = try? core.sentences(bookId: bookID, section: spot.section), all.indices.contains(spot.sentence) else { return }
        let raw = all[spot.sentence]
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let range = raw.range(of: text) else { return }
        let point = { TextPoint(sentence: UInt32(spot.sentence), offset: UInt32(raw.utf16.distance(from: raw.startIndex, to: $0))) }
        let known = Set(marks.map(\.id))
        var made: Mark?
        run { made = try $0.core.markHeard(book: $0.bookID, section: spot.section, start: point(range.lowerBound),
                                             end: point(range.upperBound), text: text, style: $0.lastStyle) }
        guard let made else { return }
        pager.keepShown(made.id)
        reloadNotes()
        let new = !known.contains(made.id)
        show(Library.Toast(icon: "headphones", title: new ? String(localized: "已标注刚听到的句子") : String(localized: "该句已有划线"), detail: "“\(text.prefix(16))”",
                           undo: new ? { [weak self] in self?.run { try $0.core.deleteMark(book: $0.bookID, id: made.id) } } : nil))
    }

    func deleteMark(_ mark: Mark) {
        if selection != nil { pager.clearSelection() }
        selection = nil
        overlappingSelectionMark = nil
        openMark = nil
        run { try $0.core.deleteMark(book: $0.bookID, id: mark.id) }
        show(Library.Toast(icon: "highlighter", danger: true, title: String(localized: "已删除划线"),
                           detail: mark.note == nil ? "“\(mark.text.prefix(16))”" : String(localized: "关联想法已一并删除")) { [weak self] in
            self?.run { try $0.core.restoreMark(book: $0.bookID, id: mark.id) }
        })
    }

    func deleteMarks(_ targets: [Mark]) {
        guard !targets.isEmpty else { return }
        if targets.count == 1 {
            deleteMark(targets[0])
            return
        }
        let ids = Set(targets.map(\.id))
        if let openID = openMark?.mark.id, ids.contains(openID) { openMark = nil }
        if let overlapID = overlappingSelectionMark?.id, ids.contains(overlapID) { overlappingSelectionMark = nil }
        let refs = targets.map { MarkRef(book: bookID, id: $0.id) }
        run { _ = try $0.core.deleteMarks(refs: refs) }
        let thoughts = targets.filter { $0.note != nil }.count
        let detail = thoughts > 0 ? String(localized: "其中包含 \(thoughts) 条想法") : String(localized: "\(targets.count) 条划线")
        show(Library.Toast(icon: "highlighter", danger: true, title: String(localized: "已删除 \(targets.count) 条"), detail: detail) { [weak self] in
            self?.run { _ = try $0.core.restoreMarks(refs: refs) }
        })
    }

    func setStyle(_ style: MarkStyle, of targets: [Mark]) {
        guard !targets.isEmpty else { return }
        remember(style)
        let refs = targets.map { MarkRef(book: bookID, id: $0.id) }
        let previous = targets.map { ($0.id, $0.style) }
        run { _ = try $0.core.setMarksStyle(refs: refs, style: style) }
        if let openID = openMark?.mark.id, let fresh = marks.first(where: { $0.id == openID }) {
            openMark?.mark = fresh
        }
        show(Library.Toast(icon: "highlighter", title: String(localized: "已更改 \(targets.count) 条样式"), detail: style.name) { [weak self] in
            guard let self else { return }
            let grouped = Dictionary(grouping: previous, by: \.1)
            self.run { model in
                for (oldStyle, items) in grouped {
                    let oldRefs = items.map { MarkRef(book: model.bookID, id: $0.0) }
                    _ = try model.core.setMarksStyle(refs: oldRefs, style: oldStyle)
                }
            }
        })
    }

    private func remember(_ style: MarkStyle) {
        lastStyle = style
        UserDefaults.standard.set(style.css, forKey: Self.styleKey)
    }

    func copySelection() {
        guard let text = selection?.text ?? openMark?.mark.text else { return }
        dismissCards()
        copyText(text)
    }

    func copyText(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        show(Library.Toast(icon: "doc.on.doc", title: String(localized: "已复制"), detail: "“\(text.prefix(16))”"))
    }

    /// 从这读: reads aloud from the first selected sentence.
    func readFromSelection() {
        guard let selection else { return }
        read(from: selection.section, sentence: selection.start.s)
    }

    /// 从这句读: reads aloud starting from `sentence` in `section`.
    func read(from section: UInt32, sentence: Int) {
        guard let player else { return }
        let start = narratedStart(Position(section: section, sentence: UInt32(max(0, sentence))))
        dismissCards()
        followFrom = .distantPast
        player.play(from: start)
    }

    func dismissCards() {
        if selection != nil { pager.clearSelection() }
        selection = nil
        overlappingSelectionMark = nil
        openMark = nil
        speakerPick = nil
    }

    func go(to mark: Mark) {
        jump(section: mark.section, sentence: Int(mark.start.sentence))
    }

    func jump(section: UInt32, sentence: Int) {
        pendingCoverageReturn = nil
        leaving()
        clock.lastTurn = Date()
        pager.show(section: section, target: .sentence(sentence, align: .third), animated: false)
    }

    // MARK: Bookmarks

    /// The bookmark on the page showing, if any.
    var bookmarkHere: Bookmark? {
        guard let section, let layout = pager.current?.layout else { return nil }
        return bookmarks.first { $0.section == section && layout.page(of: Int($0.sentence)) == page }
    }

    /// ⌘D: a bookmark on this page, or off it again.
    func toggleBookmark() {
        if let mark = bookmarkHere {
            run { try $0.core.deleteBookmark(book: $0.bookID, id: mark.id) }
            show(Library.Toast(icon: "bookmark.slash", title: String(localized: "已取消书签"), detail: mark.text.isEmpty ? String(localized: "这一页") : "“\(mark.text.prefix(16))”") { [weak self] in
                self?.run { try $0.core.restoreBookmark(book: $0.bookID, id: mark.id) }
            })
        } else if let position = pager.position {
            run { _ = try $0.core.addBookmark(book: $0.bookID, section: position.section, sentence: position.sentence) }
            show(Library.Toast(icon: "bookmark.fill", title: String(localized: "已添加书签"), detail: estimatedPage(section: position.section, sentence: Int(position.sentence)).map { String(localized: "第 \($0) 页") } ?? ""))
        }
    }

    /// The sleep timer stopped the voice: a bookmark where it stopped, to find the place again.
    func fellAsleep(at spot: Player.Spot) {
        rememberSleep(from: player?.sleepFrom ?? spot)
        run { _ = try $0.core.addBookmark(book: $0.bookID, section: spot.section, sentence: UInt32(spot.sentence)) }
        show(Library.Toast(icon: "moon.zzz", title: String(localized: "睡眠定时已结束"), detail: String(localized: "已添加书签")))
    }

    func deleteBookmark(_ mark: Bookmark) {
        run { try $0.core.deleteBookmark(book: $0.bookID, id: mark.id) }
    }

    // MARK: Search

    /// True when the core stopped at `MAX_HITS` (500) and more matches may exist.
    var hitsCapped: Bool { hits.count >= QuickSearch.hitLimit }

    /// Searches the book for `query`, a moment after the typing stops.
    func search() {
        searching?.cancel()
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            hits = []
            hitIndex = nil
            pager.setHits(query: nil, current: nil)
            return
        }
        let core = core, book = bookID
        searching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let found = await Self.findHits(core, book: book, query: query)
            guard !Task.isCancelled, let self else { return }
            self.hits = found
            // Start from the first one at or after where the reader is.
            let here = (self.section ?? 0, self.sentence)
            let first = found.firstIndex { ($0.section, Int($0.sentence)) >= here } ?? (found.isEmpty ? nil : 0)
            self.show(hit: first)
        }
    }

    @concurrent nonisolated private static func findHits(_ core: YuyueCore, book: String, query: String) async -> [SearchHit] {
        (try? core.searchBook(book: book, query: query)) ?? []
    }

    func show(hit index: Int?) {
        hitIndex = index
        let hit = index.flatMap { hits.indices.contains($0) ? hits[$0] : nil }
        pager.setHits(query: query.trimmingCharacters(in: .whitespaces), current: hit)
        if let hit {
            jump(section: hit.section, sentence: Int(hit.sentence))
            listenAt(hit)
        }
    }

    /// Listening: the voice goes to the hit too — in the narrator's voice from the word itself,
    /// where the recording's lay-out knows when it's said; else from the sentence's start.
    private func listenAt(_ hit: SearchHit) {
        guard isPlaying, let player else { return }
        let position = Position(section: hit.section, sentence: hit.sentence)
        var word: Double?
        if player.narrated, let recording = Audiobooks.shared?.audiobook(for: bookID)?.id,
           let text = (try? core.sentences(bookId: bookID, section: hit.section))?[safe: Int(hit.sentence)] {
            // The nth time the match comes in the sentence, in characters.
            var from = text.startIndex
            var at: String.Index?
            for _ in 0...Int(hit.nth) {
                guard let r = text.range(of: hit.matched, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) else { at = nil; break }
                at = r.lowerBound
                from = r.upperBound
            }
            if let at {
                word = (try? core.audiobookWordTime(bookId: recording, section: hit.section, sentence: hit.sentence, at: UInt32(text.distance(from: text.startIndex, to: at)))) ?? nil
            }
        }
        player.play(from: position, word: word)
    }

    func nextHit(forward: Bool) {
        guard !hits.isEmpty else { return }
        let i = hitIndex ?? (forward ? -1 : hits.count)
        show(hit: (i + (forward ? 1 : -1) + hits.count) % hits.count)
    }

    func endSearch() {
        searching?.cancel()
        searchShown = false
        query = ""
        hits = []
        hitIndex = nil
        pager.setHits(query: nil, current: nil)
    }

    // MARK: Where the reader is

    var unitPrefix: (prefix: [Double], total: Double) {
        if let cached = cachedUnitPrefix { return cached }
        let sections = detail?.sections ?? []
        var prefix = [Double](repeating: 0, count: sections.count + 1)
        var running = 0.0
        for (i, s) in sections.enumerated() {
            prefix[i] = running
            if s.linear && s.kind == .text {
                running += Double(s.units)
            }
        }
        prefix[sections.count] = running
        let result = (prefix, running)
        cachedUnitPrefix = result
        return result
    }

    /// 0–1 through the main text at a sentence, as the core counts it.
    func fraction(section: UInt32, sentence: Int) -> Double {
        let (prefix, total) = unitPrefix
        guard total > 0, let sections = detail?.sections else { return 0 }
        let idx = Int(section)
        var before = idx < prefix.count ? prefix[idx] : total
        if sections.indices.contains(idx) {
            let s = sections[idx]
            if s.linear && s.kind == .text {
                before += Double(s.units) * Double(sentence) / Double(max(1, s.sentences))
            }
        }
        return min(1, before / total)
    }

    /// 0–1 through the book where the reader is.
    var bookFraction: Double {
        guard let section else { return 0 }
        return fraction(section: section, sentence: sentence)
    }

    /// 0–1 through the book with smooth page-level interpolation for paginated chapters
    /// that contain very few sentences (e.g. image-heavy or single-sentence sections).
    var livePageFraction: Double {
        guard let section else { return 0 }
        if effectiveMode == .paginated, pageCount > 1, sentenceCount <= 1 {
            let (prefix, total) = unitPrefix
            guard total > 0, let sections = detail?.sections else { return 0 }
            let idx = Int(section)
            var before = idx < prefix.count ? prefix[idx] : total
            if sections.indices.contains(idx) {
                let s = sections[idx]
                if s.linear && s.kind == .text {
                    before += Double(s.units) * Double(page) / Double(pageCount)
                }
            }
            return min(1, max(0, before / total))
        }
        return bookFraction
    }

    /// Sentences in the current section.
    var sentenceCount: Int {
        guard let section, let s = detail?.sections[safe: Int(section)] else { return 0 }
        return Int(s.sentences)
    }

    /// Minutes to read a section at the core's pace (300 characters a minute).
    func minutes(of section: Int) -> Int {
        guard let s = detail?.sections[safe: section] else { return 0 }
        return max(1, Int((Double(s.units) / 300).rounded()))
    }

    /// Minutes left in the current section.
    var chapterMinutesLeft: Int {
        guard let section else { return 0 }
        let n = max(1, sentenceCount)
        return max(1, Int((Double(minutes(of: Int(section))) * Double(n - sentence) / Double(n)).rounded()))
    }

    /// 0–1 through the current chapter, matching the progress line on the reading capsule.
    var chapterProgress: Double {
        if effectiveMode == .paginated, pageCount > 1, sentenceCount <= 1 {
            return min(1, Double(page + 1) / Double(pageCount))
        }
        let n = sentenceCount
        if n > 0 { return min(1, Double(sentence + 1) / Double(n)) }
        return pageCount > 0 ? min(1, Double(page + 1) / Double(pageCount)) : 0
    }

    nonisolated static func capsuleProgressText(chapterProgress: Double, minutesLeft: Int, isPodcast: Bool) -> String {
        let pct = Int((min(1, max(0, chapterProgress)) * 100).rounded())
        if isPodcast {
            return String(localized: "本集 \(pct)% · 还剩 \(minutesLeft) 分钟")
        }
        return String(localized: "本章 \(pct)% · 还剩 \(minutesLeft) 分钟")
    }

    /// Active speaking dialogue bubble when multi-voice playback is running on a dialogue sentence.
    var activeSpeakingBubble: BubbleLine? {
        guard let spot = player?.spot,
              let cfg = try? core.castConfig(bookId: bookID),
              cfg.mode != .off,
              let lines = try? core.sectionBubbles(bookId: bookID, section: spot.section) else { return nil }
        let s = UInt32(spot.sentence)
        return lines.first { $0.who != nil && s >= $0.first && s <= $0.last }
    }

    /// The capsule's second line: `本章 57% · 还剩 3 分钟` (matching the chapter progress bar),
    /// or `原声 · 本章还剩 38 分钟` in the narrator's voice, timed from the recording.
    var capsuleNote: String {
        if let player, player.narrated, let section,
           let left = player.recording?.secondsLeft(section: section, sentence: sentence) {
            return String(localized: "原声 · 本章还剩 \(max(1, Int((left / 60 / Double(rate)).rounded()))) 分钟")
        }
        return Self.capsuleProgressText(
            chapterProgress: chapterProgress,
            minutesLeft: chapterMinutesLeft,
            isPodcast: detail?.summary.format == .podcast
        )
    }

    /// Records one measured section layout sample, resetting calibration when typography or viewport changes.
    func recordSectionPageSample(section sec: UInt32?, pageCount: Int) {
        let effLineHeight = settings.lineHeight ?? paperTokens.text.lineHeight
        let sig = "\(Int((settings.fontSize * 10).rounded()))|\(Int((effLineHeight * 100).rounded()))|\(Int((settings.bodyWidth * 100).rounded()))|\(effectiveMode)|\(isVertical)|\(activeColumns)|\(Int(activeSideMargin.rounded()))|\(Int(activePageWidth.rounded()))x\(Int(activePageHeight.rounded()))|\(settings.paper)|\(bubbles)"
        if sig != sectionPageSampleSignature {
            sectionPageSampleSignature = sig
            sectionPageSamples.removeAll(keepingCapacity: true)
        }
        guard let sec,
              let s = detail?.sections[safe: Int(sec)],
              s.linear, s.kind == .text, s.units > 0, pageCount > 0 else { return }
        let sample = SectionPageSample(units: s.units, pageCount: UInt32(pageCount))
        if sectionPageSamples[sec] != sample {
            sectionPageSamples[sec] = sample
        }
    }

    /// Stable whole-book page estimate computed by `yuyue-core`.
    var bookPageEstimateResult: BookPageEstimate {
        let totalUnits = UInt64(max(0, Int64(unitPrefix.total.rounded())))
        let totalReadMinutes = detail?.summary.readMinutes ?? 0
        let effLineHeight = settings.lineHeight ?? paperTokens.text.lineHeight
        let vw = activePageWidth > 0 ? activePageWidth : Double(pager.bounds.width)
        let vh = activePageHeight > 0 ? activePageHeight : Double(pager.bounds.height)
        return bookPageEstimate(
            totalUnits: totalUnits,
            bookFraction: livePageFraction,
            totalReadMinutes: totalReadMinutes,
            fontSize: settings.fontSize,
            lineHeight: effLineHeight,
            viewportWidth: vw,
            viewportHeight: vh,
            sideMargin: Double(activeSideMargin),
            columns: UInt32(max(1, activeColumns)),
            samples: Array(sectionPageSamples.values)
        )
    }

    /// The page in the whole book for any `(section, sentence)` using the calibrated whole-book scale.
    func estimatedPage(section: UInt32, sentence: Int) -> Int? {
        guard detail != nil, unitPrefix.total > 0 else { return nil }
        let total = totalEstimatedPages
        let f = fraction(section: section, sentence: sentence)
        return ReaderProgressNav.estimatedPage(at: f, totalPages: total)
    }

    var bookPage: Int? {
        guard section != nil, detail != nil, unitPrefix.total > 0 else { return nil }
        return Int(bookPageEstimateResult.currentPage)
    }

    /// Estimated remaining minutes for the whole book.
    var bookMinutesLeft: Int {
        Int(bookPageEstimateResult.remainingMinutes)
    }

    /// Quiet reading footer progress string respecting the user's chosen `ReaderFooterMode`.
    func footerProgressText(mode: ReaderFooterMode) -> String {
        if detail?.summary.format == .podcast {
            return capsuleNote
        }
        if let player, player.narrated, section != nil,
           player.recording?.secondsLeft(section: section ?? 0, sentence: sentence) != nil {
            return capsuleNote
        }
        let est = bookPageEstimateResult
        let pct = Int((min(1, max(0, livePageFraction)) * 100).rounded())
        switch mode {
        case .bookPage:
            return String(localized: "第 \(Int(est.currentPage)) / \(Int(est.totalPages)) 页 · \(pct)%")
        case .chapterRemain:
            return capsuleNote
        case .bookRemain:
            let rem = Int(est.remainingMinutes)
            if rem > 0 {
                return String(localized: "\(pct)% · 全书剩 \(durationText(seconds: rem * 60))")
            }
            return String(localized: "\(pct)% · 已读完")
        }
    }

    // MARK: Time

    /// Adds the time since the last tick to the section showing: listening while the voice
    /// reads, reading while pages have been turned in the last few minutes.
    func tick(closing: Bool = false) {
        let now = Date()
        let seconds = now.timeIntervalSince(clock.since)
        clock.since = now
        guard let section = player?.spot?.section ?? section, seconds > 0, seconds < 3600 else { return }
        var read = 0, listen = 0
        if isPlaying {
            listen = Int(seconds.rounded())
        } else if now.timeIntervalSince(clock.lastTurn) < 300 {
            read = Int(seconds.rounded())
        }
        guard read + listen > 0 else { return }
        try? core.addTime(book: bookID, section: section, readSeconds: UInt32(read), listenSeconds: UInt32(listen), day: Notes.today)
        if !closing {
            var t = times[section] ?? SectionTime(section: section, readSeconds: 0, listenSeconds: 0)
            t.readSeconds += UInt32(read)
            t.listenSeconds += UInt32(listen)
            times[section] = t
        }
    }

    // MARK: Menu commands

    func stepFont(_ d: Double) {
        update { $0.fontSize = min(max($0.fontSize + d, 12), 34) }
    }

    func togglePanel(_ which: ReaderPanel) {
        panel = panel == which ? nil : which
    }

    func startSearch() {
        // ⌘F again while it is open: back to the field.
        if searchShown { searchFieldWanted += 1 } else { searchShown = true }
    }

    // MARK: Helpers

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

    private func run(_ work: (ReaderModel) throws -> Void) {
        do {
            try work(self)
        } catch {
            failure = Library.message(for: error)
        }
        reloadNotes()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? {
        indices.contains(i) ? self[i] : nil
    }
}

/// "1 小时 52 分" · "38 分钟"
func durationText(seconds: Int) -> String {
    let minutes = max(1, (seconds + 30) / 60)
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return String(localized: "\(m) 分钟") }
    return m == 0 ? String(localized: "\(h) 小时") : String(localized: "\(h) 小时 \(m) 分")
}

extension Mark: @retroactive Identifiable {}
