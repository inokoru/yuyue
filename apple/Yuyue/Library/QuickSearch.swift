import SwiftUI
import YuyueCore

/// 搜索 · 问 ⌘K: what was typed, looked for everywhere at once. Book names and
/// chapters, the books' own sentences, highlights and thoughts; the first row always hands the
/// words to 书伴 instead.
@Observable
final class QuickSearch {
    /// The words typed, bold and underlined in the accent wherever they appear.
    static func highlight(_ s: String, query: String, accent: Color) -> AttributedString {
        var text = AttributedString(s)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return text }
        var from = text.startIndex
        while let r = text[from...].range(of: q, options: .caseInsensitive) {
            text[r].foregroundColor = accent
            text[r].inlinePresentationIntent = .stronglyEmphasized
            text[r].underlineStyle = .single
            from = r.upperBound
        }
        return text
    }

    static func mark(_ s: String, accent: Color) -> AttributedString {
        var a = AttributedString(s)
        a.foregroundColor = accent
        a.inlinePresentationIntent = .stronglyEmphasized
        a.underlineStyle = .single
        return a
    }

    struct TitleHit: Identifiable {
        let book: BookSummary
        /// A chapter whose name matched, rather than the book's.
        let chapter: TocItem?
        /// 0-based index of `chapter` in the book's TOC, cached in `find()` to avoid FFI in `body`.
        let chapterIndex: Int?
        var id: String { book.id + "/" + (chapter.map { "\($0.section)/\($0.title)" } ?? "") }
    }

    struct LineHit: Identifiable {
        let book: BookSummary
        let hit: SearchHit
        let chapter: String?
        var id: String { "\(book.id)/\(hit.section)/\(hit.sentence)/\(hit.nth)" }
    }

    struct NoteHit: Identifiable {
        let book: BookSummary
        let mark: Mark
        let chapter: String?
        var id: String { mark.id }
    }

    enum Row: Identifiable {
        case ask
        case title(TitleHit)
        case line(LineHit)
        case note(NoteHit)

        var id: String {
            switch self {
            case .ask: "ask"
            case .title(let t): "t/" + t.id
            case .line(let l): "l/" + l.id
            case .note(let n): "n/" + n.id
            }
        }
    }

    var query = "" {
        didSet { if query != oldValue { find() } }
    }
    /// Matches `core/yuyue-core/src/notes.rs` (`MAX_HITS`).
    static let hitLimit = 500

    private(set) var titles: [TitleHit] = []
    private(set) var lines: [LineHit] = []
    private(set) var lineCount = 0
    private(set) var lineCapped = false
    private(set) var lineBooks = 0
    private(set) var notes: [NoteHit] = []
    private(set) var noteCount = 0
    /// 生词 that match: the phone's search lists them too.
    private(set) var words: [VocabWord] = []
    var selected = 0

    /// How many of each kind to list: a few in the ⌘K panel, a page of each on the phone.
    @ObservationIgnored private let limit: (titles: Int, lines: Int, notes: Int)
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var vocab: [VocabWord] = []
    @ObservationIgnored private var books: [BookSummary] = []
    @ObservationIgnored private var booksByID: [String: BookSummary] = [:]
    @ObservationIgnored private var details: [String: BookDetail] = [:]
    @ObservationIgnored private var finding: Task<Void, Never>?
    @ObservationIgnored private let many: Bool
    @ObservationIgnored private var loaded = false
    private var noteTotal: Int?

    /// Cheap: the ⌘K panel makes one each time the view holding it is drawn again, and keeps
    /// only the first. Contents, notes and words come with `prepare()`.
    init(library: Library, many: Bool = false, initialQuery: String = "") {
        self.library = library
        self.many = many
        self.query = initialQuery
        limit = many ? (40, 60, 60) : (4, 4, 3)
        books = library.books.filter(\.available)
        booksByID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        find(scheduleFullText: false)
    }

    /// Reads contents, words, and note count off the main thread, then searches again with them.
    /// Highlights and thoughts are queried directly from Core's persistent `mark_index`.
    func prepare() async {
        guard !loaded else { return }
        loaded = true
        let result = await Self.read(core: library.core, booksByID: booksByID, books: books.map(\.id), words: many)
        details = result.details
        vocab = result.vocab
        noteTotal = result.noteTotal
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { find() }
    }

    @concurrent nonisolated private static func read(
        core: YuyueCore,
        booksByID: [String: BookSummary],
        books: [String],
        words: Bool
    ) async -> (details: [String: BookDetail], vocab: [VocabWord], noteTotal: Int) {
        let total = MarkIndexStore.totalAvailableNotes(core: core, booksByID: booksByID)
        var details: [String: BookDetail] = [:]
        for id in books {
            if Task.isCancelled { break }
            details[id] = try? core.book(id: id)
        }
        return (details, words ? ((try? core.words()) ?? []) : [], total)
    }

    var allNotes: Int {
        noteTotal ?? 0
    }
    var bookCount: Int { books.count }

    var rows: [Row] {
        [.ask] + titles.map(Row.title) + lines.map(Row.line) + notes.map(Row.note)
    }

    func move(_ by: Int) {
        selected = min(max(0, selected + by), rows.count - 1)
    }

    // MARK: Finding

    private func find(scheduleFullText: Bool = true) {
        finding?.cancel()
        selected = 0
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            // Nothing typed: the books last read.
            titles = books.filter { $0.openedAt != nil }.sorted { ($0.openedAt ?? 0) > ($1.openedAt ?? 0) }
                .prefix(5).map { TitleHit(book: $0, chapter: nil, chapterIndex: nil) }
            lines = []; lineCount = 0; lineCapped = false; lineBooks = 0
            notes = []; noteCount = 0
            words = []
            return
        }
        let matcher = NameMatcher(q)
        var t: [TitleHit] = books.filter { b in matcher.match(b.title) != nil || b.authors.contains { matcher.match($0) != nil } }
            .map { TitleHit(book: $0, chapter: nil, chapterIndex: nil) }
        for book in books {
            for (idx, item) in (details[book.id]?.toc ?? []).enumerated() where item.title.localizedCaseInsensitiveContains(q) && item.title != book.title {
                t.append(TitleHit(book: book, chapter: item, chapterIndex: idx))
            }
        }
        titles = Array(t.prefix(limit.titles))

        words = vocab.filter { $0.word.localizedCaseInsensitiveContains(q) || ($0.meaning?.localizedCaseInsensitiveContains(q) ?? false) }

        guard scheduleFullText else { return }
        // Notes & full-text queries run off `@MainActor` after a brief typing pause so typing stays 60fps.
        let core = library.core
        let ids = books.map(\.id)
        let byID = booksByID
        let noteLimit = limit.notes
        finding = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let foundNotes = await Self.searchNotesOffMain(core: core, booksByID: byID, query: q, limit: noteLimit)
            guard !Task.isCancelled else { return }
            noteCount = foundNotes.total
            notes = foundNotes.items.map { NoteHit(book: $0.book, mark: $0.mark, chapter: $0.chapter ?? details[$0.book.id]?.chapterTitle(for: $0.mark.section)) }

            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let found = await Self.search(core: core, books: ids, query: q)
            guard !Task.isCancelled else { return }
            lineCount = found.reduce(0) { $0 + $1.1.count }
            lineCapped = found.contains { $0.1.count >= Self.hitLimit }
            lineBooks = found.count { !$0.1.isEmpty }
            // The first sentence from each book, then the second…
            var picked: [LineHit] = []
            var round = 0
            let most = limit.lines
            while picked.count < most, found.contains(where: { $0.1.count > round }) {
                for (id, hits) in found where hits.count > round && picked.count < most {
                    guard let book = books.first(where: { $0.id == id }) else { continue }
                    picked.append(LineHit(book: book, hit: hits[round], chapter: details[id]?.chapterTitle(for: hits[round].section)))
                }
                round += 1
            }
            lines = picked
        }
    }

    @concurrent nonisolated private static func searchNotesOffMain(
        core: YuyueCore,
        booksByID: [String: BookSummary],
        query: String,
        limit: Int
    ) async -> (items: [(book: BookSummary, mark: Mark, chapter: String?)], total: Int) {
        MarkIndexStore.searchNotes(core: core, booksByID: booksByID, query: query, limit: limit)
    }

    @concurrent nonisolated private static func search(core: YuyueCore, books: [String], query: String) async -> [(String, [SearchHit])] {
        var out: [(String, [SearchHit])] = []
        for id in books {
            if Task.isCancelled { break }
            out.append((id, (try? core.searchBook(book: id, query: query)) ?? []))
        }
        return out
    }
}

#if os(macOS)

/// The ⌘K panel: floats near the top of the window over a dimmed page.
struct QuickSearchPanel: View {
    let library: Library
    @State private var search: QuickSearch
    let close: () -> Void
    /// ⌘↩, or the first row: hand the words to 书伴.
    let ask: (String) -> Void
    @FocusState private var focused: Bool
    @Environment(\.openWindow) private var openWindow
    /// In a book's window: a book chosen here takes this window's place.
    @Environment(\.switchBook) private var switchBook
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    /// 墨水屏 has no glass.
    @AppStorage(EInk.key) private var eink = false
    private var tint: YYTint { YYTint.resolve(tintID) }

    init(library: Library, query: String = "", close: @escaping () -> Void, ask: @escaping (String) -> Void) {
        self.library = library
        _search = State(initialValue: QuickSearch(library: library, initialQuery: query))
        self.close = close
        self.ask = ask
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(scheme == .dark ? 0.5 : 0.2)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            panel.padding(.top, 50)
        }
        .task { await search.prepare() }
        .task {
            // In a reading window the page (a web view) holds the keyboard; asking once as the
            // panel appears can lose to it, so ask again when it has settled.
            focused = true
            try? await Task.sleep(for: .milliseconds(100))
            focused = true
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            field
            // The glass stays on the field: what was found sits on the plain card, so the page
            // behind doesn't show through the words.
            VStack(spacing: 0) {
                Rectangle().fill(YYColor.line).frame(height: 1)
                results
                Rectangle().fill(YYColor.line).frame(height: 1)
                footer
            }
            .background(YYColor.card)
        }
        .frame(width: 640)
        .clipShape(.rect(cornerRadius: 18))
        .yyGlass(RoundedRectangle(cornerRadius: 18), fill: YYColor.card.opacity(0.92), line: .black.opacity(0.14),
                 material: .ultraThinMaterial, shadow: 0.38, radius: 40, y: 32, liquid: !eink)
        .shadow(color: .black.opacity(eink ? 0 : 0.12), radius: 12, y: 10)
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.yy(size: 18)).foregroundStyle(YYColor.t2)
                // The same 30pt lead as the rows below, so the typing starts where their titles do.
                .frame(width: 30)
            TextField("", text: $search.query, prompt: Text("搜书名、原文、笔记，或者问书伴"))
                .textFieldStyle(.plain)
                .font(.yy(size: 20))
                .focused($focused)
                .onKeyPress(.upArrow) { search.move(-1); return .handled }
                .onKeyPress(.downArrow) { search.move(1); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.command) { askNow() } else { choose(search.selected) }
                    return .handled
                }
            Key("esc")
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
    }

    // MARK: Rows

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let rows = search.rows
                    let titleOffset = 1
                    let lineOffset = titleOffset + search.titles.count
                    let noteOffset = lineOffset + search.lines.count
                    row(0, id: rows.first?.id ?? "0") { askRow }
                    if !search.titles.isEmpty {
                        group(search.query.isEmpty ? String(localized: "最近读过") : String(localized: "书名和篇目"), search.query.isEmpty ? "" : "\(search.titles.count)")
                        ForEach(Array(search.titles.enumerated()), id: \.element.id) { i, t in
                            let idx = titleOffset + i
                            row(idx, id: rows.indices.contains(idx) ? rows[idx].id : "\(idx)") { titleRow(t) }
                        }
                    }
                    if !search.lines.isEmpty {
                        group(String(localized: "全文"), search.lineCapped
                              ? String(localized: "\(search.lineCount)+ 处 · \(search.lineBooks) 本书")
                              : String(localized: "\(search.lineCount) 处 · \(search.lineBooks) 本书"))
                        ForEach(Array(search.lines.enumerated()), id: \.element.id) { i, l in
                            let idx = lineOffset + i
                            row(idx, id: rows.indices.contains(idx) ? rows[idx].id : "\(idx)") { lineRow(l) }
                        }
                    }
                    if !search.notes.isEmpty {
                        group(String(localized: "笔记"), String(localized: "\(search.noteCount) 条"))
                        ForEach(Array(search.notes.enumerated()), id: \.element.id) { i, n in
                            let idx = noteOffset + i
                            row(idx, id: rows.indices.contains(idx) ? rows[idx].id : "\(idx)") { noteRow(n) }
                        }
                    }
                    if !search.query.isEmpty && rows.count == 1 {
                        Text("书籍和笔记中未找到相关内容，按 ⌘↩ 可向书伴提问")
                            .font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                            .padding(.leading, 52).padding(.trailing, 10).padding(.vertical, 14)
                    }
                }
                .padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 6)
            }
            .frame(maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .scrollIndicators(.never)
            .onChange(of: search.selected) {
                let rows = search.rows
                if rows.indices.contains(search.selected) { proxy.scrollTo(rows[search.selected].id) }
            }
        }
    }

    private func row(_ i: Int, id rowID: String, @ViewBuilder content: () -> some View) -> some View {
        let on = search.selected == i
        return HStack(spacing: 12) {
            content()
            if on, i > 0 {
                Text("↩ 打开")
                    .font(.yy(size: 10.5, weight: .medium))
                    .foregroundStyle(YYColor.t2)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(YYColor.card, in: .rect(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(YYColor.line, lineWidth: 0.5))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(minHeight: i == 0 ? 46 : 38)
        .background(on ? YYColor.inset : .clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .onTapGesture { choose(i) }
        .onHover { if $0 { search.selected = i } }
        .id(rowID)
    }

    private func group(_ title: String, _ count: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.yy(size: 10.5, weight: .semibold))
            Spacer()
            Text(count).font(.yy(size: 10.5)).monospacedDigit()
        }
        .foregroundStyle(YYColor.t3)
        .padding(.leading, 52).padding(.trailing, 10).padding(.top, 8).padding(.bottom, 2)
    }

    private var askRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkle").font(.yy(size: 14))
                .foregroundStyle(YYColor.t2)
                .frame(width: 30, height: 30)
                .background(YYColor.inset, in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(search.query.isEmpty ? String(localized: "问书伴") : String(localized: "问书伴：“\(search.query)”"))
                    .font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                Text("只用你读过的部分回答，带出处").font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
            }
            Spacer(minLength: 0)
            Key("⌘↩")
        }
    }

    private func titleRow(_ t: QuickSearch.TitleHit) -> some View {
        HStack(spacing: 12) {
            BookCover(book: t.book).frame(width: 20)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if let chapter = t.chapter {
                        Text(t.book.title + " · ") + Text(hit(chapter.title))
                    } else {
                        Text(NameMatcher(search.query).highlighted(t.book.title, color: tint.accent))
                    }
                }
                .font(.yy(size: 13, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                Text(detail(t)).font(.yy(size: 10.5)).monospacedDigit().foregroundStyle(YYColor.t3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func detail(_ t: QuickSearch.TitleHit) -> String {
        var parts: [String] = []
        if let author = t.book.author { parts.append(author) }
        if let n = t.chapterIndex {
            parts.append(String(localized: "第 \(n + 1) 篇"))
        }
        parts.append(t.book.shelfNote)
        return parts.joined(separator: " · ")
    }

    private func lineRow(_ l: QuickSearch.LineHit) -> some View {
        HStack(spacing: 12) {
            BookCover(book: l.book).frame(width: 20)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                (Text(l.hit.before) + Text(mark(l.hit.matched)) + Text(l.hit.after))
                    .font(YYUI.serif(13)).tracking(0.26)
                    .foregroundStyle(YYColor.t1).lineLimit(1)
                Text([l.book.title, l.chapter].compactMap { $0 }.uniqued().joined(separator: " · "))
                    .font(.yy(size: 10.5)).foregroundStyle(YYColor.t3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func noteRow(_ n: QuickSearch.NoteHit) -> some View {
        HStack(spacing: 12) {
            BookCover(book: n.book).frame(width: 20)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                MarkText(mark: n.mark)
                    .font(YYUI.serif(13)).foregroundStyle(YYColor.t1).lineLimit(1)
                if let note = n.mark.note {
                    Text(hit(note))
                        .font(YYFontFamily.kaiti.font(size: 12.5 * TextScale.shared.factor))
                        .foregroundStyle(YYColor.t1.opacity(0.92))
                        .lineLimit(1)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
                }
            }
            Spacer(minLength: 8)
            Text([n.book.title, n.chapter].compactMap { $0 }.uniqued().joined(separator: " · "))
                .font(.yy(size: 10.5)).foregroundStyle(YYColor.t3).lineLimit(1)
        }
    }

    private func hit(_ s: String) -> AttributedString {
        QuickSearch.highlight(s, query: search.query, accent: tint.accent)
    }

    private func mark(_ s: String) -> AttributedString {
        QuickSearch.mark(s, accent: tint.accent)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) { Key("↑"); Key("↓"); Text("选择") }
            HStack(spacing: 4) { Key("↩"); Text("打开") }
            HStack(spacing: 4) { Key("⌘↩"); Text("问书伴") }
            Spacer()
            Text("在 \(search.bookCount) 本书和 \(search.allNotes) 条笔记里搜")
                .monospacedDigit()
        }
        .font(.yy(size: 10.5))
        .foregroundStyle(YYColor.t3)
        .padding(.horizontal, 18)
        .frame(height: 36)
    }

    // MARK: Going

    private func askNow() {
        let q = search.query.trimmingCharacters(in: .whitespaces)
        close()
        ask(q)
    }

    private func choose(_ i: Int) {
        let rows = search.rows
        guard rows.indices.contains(i) else { return }
        switch rows[i] {
        case .ask:
            askNow()
            return
        case .title(let t):
            let ok = if let chapter = t.chapter {
                library.open(t.book.id, at: Position(section: chapter.section, sentence: 0))
            } else {
                library.open(t.book, nil)
            }
            guard ok else { close(); return }
            go(t.book.id)
        case .line(let l):
            guard library.open(l.book.id, at: Position(section: l.hit.section, sentence: l.hit.sentence), query: search.query.trimmingCharacters(in: .whitespaces), hit: l.hit) else { close(); return }
            go(l.book.id)
        case .note(let n):
            guard library.open(n.book.id, at: Position(section: n.mark.section, sentence: n.mark.start.sentence), query: search.query.trimmingCharacters(in: .whitespaces)) else { close(); return }
            go(n.book.id)
        }
        close()
    }

    /// From a book's window the book is swapped in place; one with a window of its own already
    /// (this book too) comes forward. From the shelf, a window of its own.
    private func go(_ bookID: String) {
        if let switchBook, !OneWindowPerBook.hasWindow(bookID) {
            switchBook(bookID)
        } else {
            openWindow(id: "reader", value: bookID)
        }
    }
}

/// A key cap in the hints.
private struct Key: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.yy(size: 10.5)).monospacedDigit()
            .foregroundStyle(YYColor.t2)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(YYColor.inset, in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(YYColor.line, lineWidth: 0.5))
    }
}

extension Array where Element == String {
    /// Drops a chapter named the same as its book.
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}

extension Notification.Name {
    /// ⌘K with no book window in front: the shelf shows 搜索 · 问.
    static let quickSearch = Notification.Name("yuyue.quickSearch")
}
#endif
