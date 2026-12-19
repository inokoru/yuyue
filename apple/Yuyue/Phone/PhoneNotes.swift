#if os(iOS)
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import YuyueCore

/// One book's highlights, as 笔记 lists them.
struct NotedBook: Identifiable {
    let book: BookSummary
    let detail: BookDetail?
    let marks: [Mark]
    let chaptersByMarkID: [String: String]
    var id: String { book.id }
    var latest: Int64 { marks.map(\.at).max() ?? 0 }

    init(book: BookSummary, detail: BookDetail? = nil, marks: [Mark], chaptersByMarkID: [String: String] = [:]) {
        self.book = book
        self.detail = detail
        self.marks = marks
        self.chaptersByMarkID = chaptersByMarkID
    }

    func chapter(of mark: Mark) -> String? {
        let c = chaptersByMarkID[mark.id] ?? detail?.chapterTitle(for: mark.section)
        return c == book.title ? nil : c
    }

    func quote(_ mark: Mark) -> QuoteShare {
        QuoteShare(text: mark.text, note: mark.note, title: book.title, author: book.author,
                   chapter: chapter(of: mark), coverPath: book.coverPath)
    }

    /// The marks in reading order, under their chapters.
    func chapters(_ marks: [Mark]) -> [(String, [Mark])] {
        var out: [(String, [Mark])] = []
        let sorted = marks.sorted {
            ($0.section, $0.start.sentence, $0.start.offset) < ($1.section, $1.start.sentence, $1.start.offset)
        }
        for m in sorted {
            let title = chaptersByMarkID[m.id] ?? detail?.chapterTitle(for: m.section) ?? book.title
            if out.last?.0 == title { out[out.count - 1].1.append(m) } else { out.append((title, [m])) }
        }
        return out
    }

    @concurrent nonisolated static func loadRaw(core: YuyueCore, books: [BookSummary], only ids: Set<String>? = nil) async -> [IndexedBookNotes] {
        await MarkIndexStore.loadBooks(core: core, books: books, only: ids)
    }

    static func load(_ library: Library, only ids: Set<String>? = nil) -> [NotedBook] {
        MarkIndexStore.loadBooksSync(core: library.core, books: library.books, only: ids).map {
            NotedBook(book: $0.book, marks: $0.marks, chaptersByMarkID: $0.chaptersByMarkID)
        }
    }

    /// For 发到 Obsidian, Notion, flomo.
    var export: NoteExport.Book {
        NoteExport.Book(id: book.id, title: book.title, author: book.author, chapters: chapters(marks))
    }

    /// Markdown of the books' notes, chapter by chapter.
    static func markdown(_ books: [NotedBook], title: String) -> String {
        var out = "# \(title)\n"
        let one = books.count == 1
        for n in books {
            if !one { out += "\n## 《\(n.book.title)》\n" }
            for (chapter, marks) in n.chapters(n.marks) {
                out += "\n\(one ? "##" : "###") \(chapter)\n"
                for m in marks {
                    out += "\n> \(m.text)\n"
                    if let note = m.note { out += "\n\(note)\n" }
                }
            }
        }
        return out
    }
}

/// A highlight and its book.
struct NoteItem: Identifiable {
    let noted: NotedBook
    let mark: Mark
    var id: String { noted.id + "/" + mark.id }
}

/// What can be done to one note, from its swipe actions or when it is pressed.
enum NoteAction {
    case open, share, write, copy, delete
}

/// Which highlights show: all, plain highlights only, those with a thought, or one colour.
enum NoteFilter: Hashable {
    case all, plain, thoughts
    case style(MarkStyle)

    func keeps(_ m: Mark) -> Bool {
        switch self {
        case .all: true
        case .plain: m.note == nil
        case .thoughts: m.note != nil
        case .style(let s): m.style == s
        }
    }
}

/// 笔记 on the phone: every book's
/// highlights and thoughts by day, or book by book; and the 生词本. A tap goes back to the page;
/// swipe left to share, edit or delete; 选择 to take several at once.
struct PhoneNotes: View {
    let library: Library
    /// Non-nil when embedded inside 书架 ⌃⌄: tapping the top 笔记 ⌄ title opens the shelf place panel.
    var onOpenPlace: (() -> Void)? = nil
    var placeTitleHidden: Bool = false
    var onPlaceTitleFrame: ((CGRect) -> Void)? = nil

    enum Kind: String { case all, plain, thoughts, words }

    @AppStorage("phone.notes.kind") private var kind = Kind.all
    @AppStorage("notes.byBook") private var byBook = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var notes: [NotedBook] = []
    @State private var deck: Review?
    @State private var reviewing: Review?
    @State private var sharing: QuoteShare?
    @State private var writing: NoteItem?
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmingDelete = false
    @State private var showingStylePicker = false
    @State private var openDrawerID: String?
    @State private var path = NavigationPath()
    /// Regular width (iPhone Duo open, iPad): the list on the left, a book's notes on the right.
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(PhoneChrome.self) private var chrome
    /// The book on the right; nil until one is picked, which shows the first.
    @State private var chosen: String?
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var filter: NoteFilter {
        switch kind {
        case .plain: .plain
        case .thoughts: .thoughts
        default: .all
        }
    }

    /// The books with what the filter keeps, nothing else.
    private var shown: [NotedBook] {
        notes.compactMap { n in
            let marks = n.marks.filter(filter.keeps)
            return marks.isEmpty ? nil : NotedBook(book: n.book, detail: n.detail, marks: marks, chaptersByMarkID: n.chaptersByMarkID)
        }
    }

    var body: some View {
        Group {
            if InnerDisplay.isOn(sizeClass) {
                // iPhone Duo's inner display: the list left of the fold, a book's notes right of it.
                // 生词 keeps the whole width.
                NavigationStack(path: $path) {
                    Group {
                        if kind == .words {
                            page(split: false)
                        } else {
                            FoldSplit {
                                page(split: true, fold: true)
                            } trailing: {
                                detailColumn(inPane: true)
                            }
                            .background(YYColor.bg)
                        }
                    }
                    .navigationDestination(for: String.self) { id in
                        PhoneBookNotes(library: library, bookID: id, initialFilter: filter)
                    }
                }
            } else if sizeClass == .regular, kind != .words, !notes.isEmpty {
                // iPad. No notes in any book: the phone page, its empty state across the whole
                // screen, rather than an empty sidebar beside it.
                NavigationSplitView {
                    page(split: true)
                } detail: {
                    detailColumn(inPane: false)
                }
            } else {
                NavigationStack(path: $path) {
                    page(split: false)
                        .navigationDestination(for: String.self) { id in
                            PhoneBookNotes(library: library, bookID: id, initialFilter: filter)
                        }
                }
            }
        }
        .task(id: library.books.map(\.id)) { await loadAsync() }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { _ in Task { await loadAsync() } }
        .onChange(of: kind) { openDrawerID = nil; stopSelecting() }
        .onChange(of: byBook) { openDrawerID = nil; stopSelecting() }
        .onChange(of: selecting) { if selecting { openDrawerID = nil } }
        .onChange(of: chrome.notesPop) {
            path = NavigationPath()
            chosen = nil
            openDrawerID = nil
            stopSelecting()
        }
        .noteSheets(library: library, sharing: $sharing, writing: $writing)
        .alert(
            picked.count == 1
                ? String(localized: "删除这条标注？")
                : String(localized: "删除选中的 \(picked.count) 条标注？"),
            isPresented: $confirmingDelete
        ) {
            Button("取消", role: .cancel) {}
            Button(String(localized: "删除 (\(picked.count))"), role: .destructive) {
                removeMarks(picked.map { ($0.noted.id, $0.mark) })
                stopSelecting()
            }
        } message: {
            let thoughts = picked.filter { $0.mark.note != nil }.count
            if thoughts > 0 {
                Text("其中包含 \(thoughts) 条想法，删除后短时间内可撤销。")
            } else {
                Text("删除后短时间内可撤销。")
            }
        }
        .sheet(item: $reviewing, onDismiss: load) { review in
            MacReviewSheet(review: review, library: library) { item in
                reviewing = nil
                library.open(item.book, at: Position(section: item.mark.section, sentence: item.mark.start.sentence))
            } only: { book in
                reviewing = Review(core: library.core, book: book)
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func load() {
        Task { await loadAsync() }
    }

    private func loadAsync() async {
        let core = library.core
        let snapshot = library.books
        let raw = await NotedBook.loadRaw(core: core, books: snapshot)
        let loaded = raw.map { NotedBook(book: $0.book, marks: $0.marks, chaptersByMarkID: $0.chaptersByMarkID) }
        notes = loaded
        deck = Review(core: core)
        selected = selected.filter { id in loaded.contains { n in n.marks.contains { n.id + "/" + $0.id == id } } }
    }

    /// The list as the phone shows it; in the split, the sidebar (a book list picks the right side).
    /// `fold`: iPhone Duo's left pane, where the rows pick the book on the right as buttons.
    private func page(split: Bool, fold: Bool = false) -> some View {
        let visible = kind == .words ? [] : shown
        return Group {
            if kind == .words {
                PhoneWords(library: library, byBook: byBook)
            } else if visible.isEmpty {
                if !split { empty }
            } else if byBook {
                bookList(visible, selection: split && !fold ? chosenBinding : nil, fold: fold)
            } else {
                timeline(visible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YYColor.bg)
        .navigationTitle("笔记")
        // The title is the page's own, at the very top as on the shelf: the mark and 笔记 in 宋体,
        // 导出 and 选择 beside it. The bar only while picking, or as the split's sidebar.
        .toolbar(split ? .visible : .hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            if selecting, !split {
                // Picking: the same title row, 完成 where the buttons were.
                HStack {
                    PageTitle(symbol: "note.text", title: "笔记")
                    Button { stopSelecting() } label: {
                        Text("完成")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(YYColor.t1)
                            .padding(.horizontal, 18)
                            .frame(height: 44)
                            .background(YYColor.card, in: .capsule)
                            .overlay { Capsule().strokeBorder(YYColor.line, lineWidth: 0.5) }
                            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                    }
                    .buttonStyle(YYPressStyle(scale: 0.96))
                }
                .padding(.leading, 20)
                .padding(.trailing, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .background(YYColor.bg)
            } else if !selecting {
                VStack(spacing: 6) {
                    if !split {
                        HStack {
                            if let onOpenPlace {
                                Button(action: onOpenPlace) {
                                    ShelfPlaceTitle(symbol: "note.text", name: String(localized: "笔记"))
                                        .contentShape(.rect)
                                }
                                .buttonStyle(YYPressStyle(scale: 0.98))
                                .opacity(placeTitleHidden ? 0 : 1)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onPlaceTitleFrame?($0) }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityLabel(String(localized: "\(String(localized: "笔记"))，换一处看"))
                            } else {
                                PageTitle(symbol: "note.text", title: "笔记")
                            }
                            if kind != .words, !visible.isEmpty {
                                TopButtons {
                                    NoteExportMenu(sender: library.noteSender,
                                                   markdown: NotedBook.markdown(visible, title: kind == .thoughts ? String(localized: "语阅 · 想法") : String(localized: "语阅笔记")),
                                                   name: String(localized: "语阅笔记.md"), books: { visible.map(\.export) }) {
                                        Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40).contentShape(.rect)
                                    }
                                    .accessibilityLabel("导出")
                                    if !byBook {
                                        TopButton(title: "选择", symbol: "checkmark.circle") { withAnimation(YYMotion.layout) { selecting = true } }
                                    }
                                }
                            }
                        }
                        .padding(.leading, 20)
                        .padding(.trailing, 16)
                        .padding(.top, 14)
                    }
                    picker
                }
                .background(YYColor.bg)
            }
        }
        .toolbar {
            if kind != .words, !visible.isEmpty {
                if selecting {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { stopSelecting() } }
                } else if split {
                    ToolbarItem(placement: .primaryAction) {
                        NoteExportMenu(sender: library.noteSender,
                                       markdown: NotedBook.markdown(visible, title: kind == .thoughts ? String(localized: "语阅 · 想法") : String(localized: "语阅笔记")),
                                       name: String(localized: "语阅笔记.md"), books: { visible.map(\.export) }) {
                            Label("导出", systemImage: "square.and.arrow.up")
                        }
                    }
                    if !byBook {
                        ToolbarItem(placement: .primaryAction) {
                            Button("选择", systemImage: "checkmark.circle") { withAnimation(YYMotion.layout) { selecting = true } }
                        }
                    }
                }
            }
        }
        .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar(visible) }
        }
    }

    /// The right side of the split: the book picked, else the first; the empty note when none.
    /// `inPane`: iPhone Duo's right pane, under the list's own title.
    @ViewBuilder private func detailColumn(inPane: Bool) -> some View {
        if let id = chosenID {
            PhoneBookNotes(library: library, bookID: id, initialFilter: filter, titled: !inPane)
                .id(id)
        } else {
            empty
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(YYColor.bg)
        }
    }

    private var chosenID: String? {
        if let chosen, shown.contains(where: { $0.id == chosen }) { return chosen }
        return shown.first?.id
    }

    private var chosenBinding: Binding<String?> {
        Binding(get: { chosenID }, set: { chosen = $0 })
    }

    // MARK: Header

    private var picker: some View {
        HStack(spacing: 10) {
            Picker("筛选", selection: $kind) {
                Text("全部").tag(Kind.all)
                Text("仅划线").tag(Kind.plain)
                Text("想法").tag(Kind.thoughts)
                Text("生词").tag(Kind.words)
            }
            .pickerStyle(.segmented)
            // 生词 too: by the day they were looked up, or by book.
            Picker("排序", selection: $byBook) {
                Text("按时间").tag(false)
                Text("按书").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 128)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(YYColor.bg)
    }

    // MARK: 按时间

    private struct Day: Identifiable {
        let id: Date
        var items: [NoteItem]
    }

    private func days(from visible: [NotedBook]) -> [Day] {
        let cal = Calendar.current
        var out: [Day] = []
        let items = visible.flatMap { n in n.marks.map { NoteItem(noted: n, mark: $0) } }.sorted { $0.mark.at > $1.mark.at }
        for item in items {
            let day = cal.startOfDay(for: Notes.date(item.mark.at))
            if out.last?.id == day { out[out.count - 1].items.append(item) } else { out.append(Day(id: day, items: [item])) }
        }
        return out
    }

    private func timeline(_ visible: [NotedBook]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let deck, !selecting, kind == .all, !deck.items.isEmpty || deck.doneToday > 0 {
                    PhoneDeckCard(review: deck, library: library) { openDrawerID = nil; reviewing = deck }
                        .padding(.horizontal, 20)
                }
                ForEach(days(from: visible)) { day in
                    let dayIDs = day.items.map(\.id)
                    let dayAllSelected = !dayIDs.isEmpty && dayIDs.allSatisfy { selected.contains($0) }
                    LazyVStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Notes.dayName(day.id)).font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1)
                            Text(Notes.monthDay(day.id)).font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                            Spacer()
                            if selecting {
                                Button(dayAllSelected ? String(localized: "取消本组") : String(localized: "选本组 (\(dayIDs.count))")) {
                                    withAnimation(YYMotion.quick) {
                                        if dayAllSelected {
                                            for id in dayIDs { selected.remove(id) }
                                        } else {
                                            for id in dayIDs { selected.insert(id) }
                                        }
                                    }
                                }
                                .font(.yy(size: 12, weight: .medium))
                                .foregroundStyle(tint.accent)
                                .buttonStyle(.plain)
                            } else {
                                Text("\(day.items.count) 条").font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
                            }
                        }
                        .padding(.horizontal, 24)
                        ForEach(day.items) { item in
                            NoteRow(
                                mark: item.mark,
                                selecting: selecting,
                                selected: selected.contains(item.id),
                                open: openDrawerID == item.id,
                                onOpenChange: { isOpen in
                                    if isOpen {
                                        openDrawerID = item.id
                                    } else if openDrawerID == item.id {
                                        openDrawerID = nil
                                    }
                                },
                                onDragBegan: {
                                    if openDrawerID != nil, openDrawerID != item.id {
                                        openDrawerID = nil
                                    }
                                },
                                onToggleSelect: {
                                    withAnimation(YYMotion.quick) {
                                        if selected.contains(item.id) { selected.remove(item.id) } else { selected.insert(item.id) }
                                    }
                                },
                                onStartSelect: {
                                    withAnimation(YYMotion.layout) {
                                        selecting = true
                                        selected.insert(item.id)
                                    }
                                },
                                act: { act($0, item) }
                            ) {
                                HStack(spacing: 7) {
                                    BookCover(book: item.noted.book).frame(width: 13)
                                    Text(item.noted.book.title)
                                        .font(.yy(size: 12, weight: .semibold))
                                        .foregroundStyle(YYColor.t2)
                                        .layoutPriority(1)
                                    if let chapter = item.noted.chapter(of: item.mark) {
                                        Text("· \(chapter)").font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                                    }
                                    Spacer(minLength: 6)
                                    NoteStamp(mark: item.mark, text: Notes.time(item.mark.at), size: 11.5)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .modifier(CloseDrawerOnScroll(openDrawerID: $openDrawerID))
    }

    // MARK: 按书

    /// `selection` only in the split, where a tap shows the book on the right instead of pushing it.
    /// `fold`: iPhone Duo's left pane; the row is a button that picks the book on the right.
    private func bookList(_ visible: [NotedBook], selection: Binding<String?>?, fold: Bool = false) -> some View {
        List(selection: selection) {
            Section {
                ForEach(visible) { n in
                    if fold {
                        let on = chosenID == n.id
                        Button { chosen = n.id } label: { bookRow(n).contentShape(.rect) }
                            .buttonStyle(.plain)
                            .listRowBackground(on ? tint.accentSoft : nil)
                            .accessibilityAddTraits(on ? .isSelected : [])
                    } else {
                        NavigationLink(value: n.id) { bookRow(n) }
                    }
                }
            } header: {
                Text("\(visible.count) 本书 · \(visible.reduce(0) { $0 + $1.marks.count }) 条")
                    .font(.yy(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(YYColor.t3)
                    .textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private func bookRow(_ n: NotedBook) -> some View {
        HStack(spacing: 12) {
            BookCover(book: n.book).frame(width: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(n.book.title).font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                Text(Notes.counts(n.marks)).font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
            }
            Spacer(minLength: 8)
            Text(Notes.shortDay(Notes.date(n.latest))).font(.yy(size: 12)).foregroundStyle(YYColor.t3)
        }
        .padding(.vertical, 3)
    }

    // MARK: 选择

    private var picked: [NoteItem] {
        days(from: shown).flatMap(\.items).filter { selected.contains($0.id) }
    }

    private func selectionBar(_ visible: [NotedBook]) -> some View {
        let allItems = days(from: visible).flatMap(\.items)
        let items = allItems.filter { selected.contains($0.id) }
        let allSelected = !allItems.isEmpty && items.count == allItems.count
        let text = items.map { item in
            String(localized: "“\(item.mark.text)”") + (item.mark.note.map { "\n\($0)" } ?? "") + "\n" + String(localized: "——《\(item.noted.book.title)》")
        }
        .joined(separator: "\n\n")
        return VStack(spacing: 0) {
            Text(items.isEmpty ? String(localized: "点笔记来选") : String(localized: "选了 \(items.count) 条"))
                .font(.footnote).foregroundStyle(YYColor.t2)
                .contentTransition(.numericText())
                .animation(YYMotion.quick, value: items.count)
                .padding(.top, 8)
            HStack(spacing: 0) {
                Button {
                    withAnimation(YYMotion.quick) {
                        if allSelected { selected = [] } else { selected = Set(allItems.map(\.id)) }
                    }
                } label: { barLabel(allSelected ? String(localized: "取消全选") : String(localized: "全选"), allSelected ? "checkmark.circle.fill" : "checkmark.circle") }
                Button {
                    showingStylePicker = true
                } label: { barLabel(String(localized: "改样式"), "drop.halffull") }
                    .disabled(items.isEmpty)
                    .popover(isPresented: $showingStylePicker, arrowEdge: .bottom) {
                        BatchMarkStylePicker { style in
                            showingStylePicker = false
                            library.setMarksStyle(items.map { ($0.noted.id, $0.mark) }, style: style)
                            stopSelecting()
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                ShareLink(item: TextFile(text: NotedBook.markdown(grouped(items), title: String(localized: "语阅笔记")), name: String(localized: "语阅笔记.md")),
                          preview: SharePreview(String(localized: "选中的笔记"))) { barLabel(String(localized: "导出"), "doc.text") }
                    .disabled(items.isEmpty)
                ShareLink(item: text) { barLabel(String(localized: "分享"), "square.and.arrow.up") }
                    .disabled(items.isEmpty)
                Button {
                    confirmingDelete = true
                } label: { barLabel(String(localized: "删除"), "trash", danger: true) }
                .disabled(items.isEmpty)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
        }
        .background(.bar)
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    /// The picked notes back under their books, for 导出.
    private func grouped(_ items: [NoteItem]) -> [NotedBook] {
        var out: [NotedBook] = []
        for item in items {
            if let i = out.firstIndex(where: { $0.id == item.noted.id }) {
                out[i] = NotedBook(book: out[i].book, detail: out[i].detail, marks: out[i].marks + [item.mark], chaptersByMarkID: out[i].chaptersByMarkID)
            } else {
                out.append(NotedBook(book: item.noted.book, detail: item.noted.detail, marks: [item.mark], chaptersByMarkID: item.noted.chaptersByMarkID))
            }
        }
        return out
    }

    private func barLabel(_ title: String, _ symbol: String, danger: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.yy(size: 17))
            Text(title).font(.caption2)
        }
        .foregroundStyle(danger ? YYColor.danger : YYColor.t1)
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .contentShape(.rect)
    }

    private func stopSelecting() {
        withAnimation(YYMotion.layout) {
            selecting = false
            selected = []
        }
    }

    // MARK: Actions

    private func act(_ action: NoteAction, _ item: NoteItem) {
        openDrawerID = nil
        switch action {
        case .open:
            library.open(item.noted.id, at: Position(section: item.mark.section, sentence: item.mark.start.sentence))
        case .share: sharing = item.noted.quote(item.mark)
        case .write: writing = item
        case .copy: UIPasteboard.general.string = item.mark.text + (item.mark.note.map { "\n\n" + $0 } ?? "")
        case .delete: removeMarks([(item.noted.id, item.mark)])
        }
    }

    private func removeMarks(_ targets: [(String, Mark)]) {
        let drop = Set(targets.map { "\($0.0)/\($0.1.id)" })
        openDrawerID = nil
        withAnimation(YYMotion.layout) {
            notes = notes.compactMap { n in
                let kept = n.marks.filter { !drop.contains("\(n.id)/\($0.id)") }
                return kept.isEmpty ? nil : NotedBook(book: n.book, detail: n.detail, marks: kept, chaptersByMarkID: n.chaptersByMarkID)
            }
            library.deleteMarks(targets)
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            switch kind {
            case .thoughts:
                Label(String(localized: "暂无想法"), systemImage: "pencil.line")
            case .plain:
                Label(String(localized: "没有仅划线的标注"), systemImage: "quote.opening")
            case .all, .words:
                Label(String(localized: "暂无笔记"), systemImage: "quote.opening")
            }
        } description: {
            switch kind {
            case .thoughts:
                Text(String(localized: "划线后点“写想法”，想到的就记在这里"))
            case .plain:
                Text(String(localized: "当前所有划线都带有想法，或尚未划线"))
            case .all, .words:
                Text(String(localized: "读书时选中文字点“划线”；所有书的划线和想法都会在这里"))
            }
        }
    }
}

// MARK: - 一本书的笔记

/// The book's name as the title, inline; left off in iPhone Duo's right pane.
private struct BookNotesTitle: ViewModifier {
    let title: String
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

/// One book's notes in book order, under their chapters. The dots keep one
/// colour; 导出 takes this book; 回顾这本书 goes through its highlights.
struct PhoneBookNotes: View {
    let library: Library
    let bookID: String
    var initialFilter: NoteFilter = .all
    /// false in iPhone Duo's right pane, where the notes list's title stays.
    var titled = true
    @State private var noted: NotedBook?
    @State private var only: NoteFilter = .all
    @State private var initializedFilter = false
    @State private var reviewing: Review?
    @State private var sharing: QuoteShare?
    @State private var writing: NoteItem?
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmingDelete = false
    @State private var showingStylePicker = false
    @State private var openDrawerID: String?
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    private var visibleMarks: [Mark] {
        guard let noted else { return [] }
        return noted.marks.filter(only.keeps)
    }

    private var pickedMarks: [Mark] {
        visibleMarks.filter { selected.contains($0.id) }
    }

    var body: some View {
        Group {
            if let noted {
                let marks = visibleMarks
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 14) {
                            header(noted).padding(.horizontal, 20)
                            if !selecting { actions(noted).padding(.horizontal, 20) }
                            chips(noted.marks)
                        }
                        ForEach(noted.chapters(marks), id: \.0) { title, chMarks in
                            let chIDs = chMarks.map(\.id)
                            let chAllSelected = !chIDs.isEmpty && chIDs.allSatisfy { selected.contains($0) }
                            LazyVStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(title).font(.yy(size: 14, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                                    Spacer()
                                    if selecting {
                                        Button(chAllSelected ? String(localized: "取消本组") : String(localized: "选本组 (\(chIDs.count))")) {
                                            withAnimation(YYMotion.quick) {
                                                if chAllSelected {
                                                    for id in chIDs { selected.remove(id) }
                                                } else {
                                                    for id in chIDs { selected.insert(id) }
                                                }
                                            }
                                        }
                                        .font(.yy(size: 12, weight: .medium))
                                        .foregroundStyle(tint.accent)
                                        .buttonStyle(.plain)
                                    } else {
                                        Text("\(chMarks.count) 条").font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
                                    }
                                }
                                .padding(.horizontal, 24)
                                ForEach(chMarks, id: \.id) { mark in
                                    NoteRow(
                                        mark: mark,
                                        selecting: selecting,
                                        selected: selected.contains(mark.id),
                                        open: openDrawerID == mark.id,
                                        onOpenChange: { isOpen in
                                            if isOpen {
                                                openDrawerID = mark.id
                                            } else if openDrawerID == mark.id {
                                                openDrawerID = nil
                                            }
                                        },
                                        onDragBegan: {
                                            if openDrawerID != nil, openDrawerID != mark.id {
                                                openDrawerID = nil
                                            }
                                        },
                                        onToggleSelect: {
                                            withAnimation(YYMotion.quick) {
                                                if selected.contains(mark.id) { selected.remove(mark.id) } else { selected.insert(mark.id) }
                                            }
                                        },
                                        onStartSelect: {
                                            withAnimation(YYMotion.layout) {
                                                selecting = true
                                                selected.insert(mark.id)
                                            }
                                        },
                                        act: { act($0, NoteItem(noted: noted, mark: mark)) }
                                    ) {
                                        HStack {
                                            Spacer()
                                            NoteStamp(mark: mark, text: Notes.monthDay(Notes.date(mark.at)), size: 11.5)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                }
                .modifier(CloseDrawerOnScroll(openDrawerID: $openDrawerID))
                // A deleted highlight closes up, as the other two lists do.
                .animation(YYMotion.layout, value: marks.map(\.id))
                .toolbar {
                    if selecting {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { stopSelecting() }
                        }
                    } else {
                        ToolbarItem(placement: .primaryAction) {
                            Button("选择", systemImage: "checkmark.circle") {
                                withAnimation(YYMotion.layout) { selecting = true }
                            }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Menu("更多", systemImage: "ellipsis") {
                                Button("打开书", systemImage: "book") { library.open(noted.book, nil) }
                                Button("回顾", systemImage: "arrow.trianglehead.2.clockwise") {
                                    reviewing = Review(core: library.core, book: noted.book)
                                }
                                NoteExportMenu(sender: library.noteSender,
                                               markdown: NotedBook.markdown([noted], title: String(localized: "《\(noted.book.title)》的笔记")),
                                               name: String(localized: "\(noted.book.title) 笔记.md"), books: { [noted.export] }, book: noted.book) {
                                    Label("导出", systemImage: "square.and.arrow.up")
                                }
                            }
                        }
                    }
                }
                .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
                .safeAreaInset(edge: .bottom) {
                    if selecting { bookSelectionBar(noted) }
                }
            } else {
                ContentUnavailableView("这本书没有笔记了", systemImage: "quote.opening")
            }
        }
        .background(YYColor.bg)
        .modifier(BookNotesTitle(title: noted?.book.title ?? "", on: titled))
        .task {
            if !initializedFilter {
                only = initialFilter
                initializedFilter = true
            }
            load()
        }
        .onChange(of: only) { openDrawerID = nil; stopSelecting() }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { _ in load() }
        .noteSheets(library: library, sharing: $sharing, writing: $writing)
        .alert(
            pickedMarks.count == 1
                ? String(localized: "删除这条标注？")
                : String(localized: "删除选中的 \(pickedMarks.count) 条标注？"),
            isPresented: $confirmingDelete
        ) {
            Button("取消", role: .cancel) {}
            Button(String(localized: "删除 (\(pickedMarks.count))"), role: .destructive) {
                if let noted {
                    let targets = pickedMarks.map { (noted.id, $0) }
                    withAnimation(YYMotion.layout) { library.deleteMarks(targets) }
                }
                stopSelecting()
            }
        } message: {
            let thoughts = pickedMarks.filter { $0.note != nil }.count
            if thoughts > 0 {
                Text("其中包含 \(thoughts) 条想法，删除后短时间内可撤销。")
            } else {
                Text("删除后短时间内可撤销。")
            }
        }
        .sheet(item: $reviewing) { review in
            MacReviewSheet(review: review, library: library) { item in
                reviewing = nil
                library.open(item.book, at: Position(section: item.mark.section, sentence: item.mark.start.sentence))
            } only: { book in
                reviewing = Review(core: library.core, book: book)
            }
        }
    }

    private func load() {
        noted = NotedBook.load(library, only: [bookID]).first
        if let noted {
            let liveIDs = Set(noted.marks.map(\.id))
            selected = selected.intersection(liveIDs)
        } else {
            stopSelecting()
        }
    }

    private func stopSelecting() {
        withAnimation(YYMotion.layout) {
            selecting = false
            selected = []
        }
    }

    private func bookSelectionBar(_ noted: NotedBook) -> some View {
        let items = pickedMarks
        let allIDs = visibleMarks.map(\.id)
        let allSelected = !allIDs.isEmpty && items.count == allIDs.count
        let subset = NotedBook(book: noted.book, detail: noted.detail, marks: items, chaptersByMarkID: noted.chaptersByMarkID)
        return VStack(spacing: 0) {
            Text(items.isEmpty ? String(localized: "点笔记来选") : String(localized: "选了 \(items.count) 条"))
                .font(.footnote).foregroundStyle(YYColor.t2)
                .contentTransition(.numericText())
                .animation(YYMotion.quick, value: items.count)
                .padding(.top, 8)
            HStack(spacing: 0) {
                Button {
                    withAnimation(YYMotion.quick) {
                        if allSelected { selected = [] } else { selected = Set(allIDs) }
                    }
                } label: { bookBarLabel(allSelected ? String(localized: "取消全选") : String(localized: "全选"), allSelected ? "checkmark.circle.fill" : "checkmark.circle") }
                Button {
                    showingStylePicker = true
                } label: { bookBarLabel(String(localized: "改样式"), "drop.halffull") }
                    .disabled(items.isEmpty)
                    .popover(isPresented: $showingStylePicker, arrowEdge: .bottom) {
                        BatchMarkStylePicker { style in
                            showingStylePicker = false
                            library.setMarksStyle(items.map { (noted.id, $0) }, style: style)
                            stopSelecting()
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                ShareLink(item: TextFile(text: NotedBook.markdown([subset], title: String(localized: "《\(noted.book.title)》的笔记")), name: String(localized: "\(noted.book.title) 笔记.md")),
                          preview: SharePreview(String(localized: "选中的笔记"))) { bookBarLabel(String(localized: "导出"), "doc.text") }
                    .disabled(items.isEmpty)
                Button {
                    confirmingDelete = true
                } label: { bookBarLabel(String(localized: "删除"), "trash", danger: true) }
                .disabled(items.isEmpty)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
        }
        .background(.bar)
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private func bookBarLabel(_ title: String, _ symbol: String, danger: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.yy(size: 17))
            Text(title).font(.caption2)
        }
        .foregroundStyle(danger ? YYColor.danger : YYColor.t1)
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .contentShape(.rect)
    }

    private func header(_ n: NotedBook) -> some View {
        HStack(spacing: 14) {
            BookCover(book: n.book).frame(width: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(n.book.title).font(.yy(size: 19, weight: .bold)).foregroundStyle(YYColor.t1).lineLimit(2)
                Text([n.book.author, String(localized: "读到 \(n.book.percent)")].compactMap { $0 }.joined(separator: " · "))
                    .font(.yy(size: 12)).foregroundStyle(YYColor.t2)
                Text(Notes.counts(n.marks) + String(localized: " · 按书里的顺序")).font(.yy(size: 12)).foregroundStyle(YYColor.t2)
            }
            Spacer(minLength: 0)
        }
    }

    /// 回顾这本书 · 导出, side by side under the book; one per row, full width and 40 high,
    /// when the column is too narrow for both titles (iPhone Duo's notes pane).
    private func actions(_ n: NotedBook) -> some View {
        AdaptiveActionRowLayout(spacing: YYUI.s(8), stackedMinHeight: 40) {
            actionButtons(n)
        }
        .buttonStyle(YYButtonStyle(kind: .raised, size: .regular, wide: true))
        .labelStyle(.titleAndIcon)
    }

    private nonisolated struct AdaptiveActionRowLayout: Layout {
        var spacing: CGFloat
        var stackedMinHeight: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard !subviews.isEmpty else { return .zero }
            let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
            let totalGap = spacing * CGFloat(max(0, subviews.count - 1))
            let totalIdealWidth = ideals.reduce(0) { $0 + $1.width } + totalGap
            let maxWidth = proposal.width ?? .infinity
            if totalIdealWidth <= maxWidth + 0.5 {
                let width = maxWidth.isFinite ? maxWidth : totalIdealWidth
                let cellWidth = max(0, (width - totalGap) / CGFloat(subviews.count))
                let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height }.max() ?? 0
                return CGSize(width: width, height: height)
            } else {
                let width = maxWidth.isFinite ? maxWidth : (ideals.map(\.width).max() ?? 0)
                let heights = subviews.map {
                    max(stackedMinHeight, $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
                }
                return CGSize(width: width, height: heights.reduce(0, +) + totalGap)
            }
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard !subviews.isEmpty else { return }
            let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
            let totalGap = spacing * CGFloat(max(0, subviews.count - 1))
            let totalIdealWidth = ideals.reduce(0) { $0 + $1.width } + totalGap
            if totalIdealWidth <= bounds.width + 0.5 {
                let cellWidth = max(0, (bounds.width - totalGap) / CGFloat(subviews.count))
                var x = bounds.minX
                for subview in subviews {
                    subview.place(
                        at: CGPoint(x: x, y: bounds.minY),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: cellWidth, height: bounds.height)
                    )
                    x += cellWidth + spacing
                }
            } else {
                var y = bounds.minY
                for subview in subviews {
                    let h = max(stackedMinHeight, subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height)
                    subview.place(
                        at: CGPoint(x: bounds.minX, y: y),
                        anchor: .topLeading,
                        proposal: ProposedViewSize(width: bounds.width, height: h)
                    )
                    y += h + spacing
                }
            }
        }
    }

    @ViewBuilder private func actionButtons(_ n: NotedBook) -> some View {
        Button {
            reviewing = Review(core: library.core, book: n.book)
        } label: {
            Label("回顾", systemImage: "arrow.trianglehead.2.clockwise").lineLimit(1).fixedSize()
        }
        NoteExportMenu(sender: library.noteSender,
                       markdown: NotedBook.markdown([n], title: String(localized: "《\(n.book.title)》的笔记")),
                       name: String(localized: "\(n.book.title) 笔记.md"), books: { [n.export] }, book: n.book) {
            Label("导出", systemImage: "square.and.arrow.up").lineLimit(1).fixedSize()
        }
    }

    private func chips(_ marks: [Mark]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(.all, String(localized: "全部 \(marks.count)"))
                chip(.plain, String(localized: "仅划线 \(marks.count { $0.note == nil })"))
                chip(.thoughts, String(localized: "有想法 \(marks.count { $0.note != nil })"))
                ForEach(MarkStyle.colours + MarkStyle.lines, id: \.self) { style in
                    let n = marks.count { $0.style == style }
                    if n > 0 { chip(.style(style), "\(n)", dot: style) }
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.never)
    }

    private func chip(_ value: NoteFilter, _ text: String, dot: MarkStyle? = nil) -> some View {
        let on = only == value
        let border = scheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10)
        let shadow = scheme == .dark ? Color.black.opacity(0.28) : Color(yy: YYRGBA(51, 46, 41, 0.06))
        let idleFill = scheme == .dark ? Color.white.opacity(0.06) : YYColor.inset.opacity(0.85)
        // Capsule chip with crisp porcelain-white lifted selection, matching macOS and Android.
        return Button { withAnimation(YYMotion.layout) { only = on && value != .all ? .all : value } } label: {
            HStack(spacing: 6) {
                if let dot {
                    if dot.fills {
                        Circle().fill(dot.dot).frame(width: 9, height: 9)
                    } else {
                        MarkLineGlyph(style: dot, selected: on, size: CGSize(width: 15, height: 12))
                    }
                }
                Text(text).monospacedDigit()
            }
            .font(.yy(size: 13, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? YYColor.t1 : YYColor.t2)
            .padding(.horizontal, 13).frame(height: 30)
            .background(on ? YYColor.card : idleFill, in: .capsule)
            .overlay(Capsule().strokeBorder(on ? border : Color.clear, lineWidth: 0.5))
            .shadow(color: on ? shadow : .clear, radius: 2, y: 1)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    private func act(_ action: NoteAction, _ item: NoteItem) {
        openDrawerID = nil
        switch action {
        case .open:
            library.open(item.noted.id, at: Position(section: item.mark.section, sentence: item.mark.start.sentence))
        case .share: sharing = item.noted.quote(item.mark)
        case .write: writing = item
        case .copy: UIPasteboard.general.string = item.mark.text + (item.mark.note.map { "\n\n" + $0 } ?? "")
        case .delete:
            withAnimation(YYMotion.layout) {
                library.deleteMarks([(item.noted.id, item.mark)])
            }
        }
    }
}

// MARK: - One note

/// A highlight as the book set it, the thought under it in 楷体, and a line of where it came from.
/// Tap to go back to the page; tap ··· or swipe left to reveal the full-height action drawer.
struct NoteRow<Footer: View>: View {
    let mark: Mark
    let selecting: Bool
    var selected: Bool = false
    let open: Bool
    let onOpenChange: (Bool) -> Void
    var onDragBegan: (() -> Void)? = nil
    var onToggleSelect: (() -> Void)? = nil
    var onStartSelect: (() -> Void)? = nil
    let act: (NoteAction) -> Void
    @ViewBuilder let footer: Footer

    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    @State private var offset: CGFloat = 0
    @State private var dragStartOffset: CGFloat?

    private var tint: YYTint { YYTint.resolve(tintID) }
    private var drawerWidth: CGFloat { min(124, max(104, 108 * TextScale.shared.factor)) }
    private var drawerGap: CGFloat { 8 }
    private var revealDistance: CGFloat { drawerWidth + drawerGap }

    private var revealProgress: CGFloat {
        min(1, max(0, -offset / revealDistance))
    }

    var body: some View {
        HStack(spacing: 12) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.yy(size: 22))
                    .foregroundStyle(selected ? YYColor.ok : YYColor.t3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
                    .onTapGesture { onToggleSelect?() }
                    .transition(YYMotion.reduce ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }

            cardSurface
                .offset(x: selecting ? 0 : offset)
                .background(alignment: .trailing) {
                    if !selecting {
                        actionDrawer
                            .opacity(min(1, revealProgress * 1.35))
                            .scaleEffect(YYMotion.reduce ? 1 : (0.94 + 0.06 * revealProgress), anchor: .trailing)
                            .offset(x: YYMotion.reduce ? 0 : (1 - revealProgress) * 10)
                            .allowsHitTesting(open || revealProgress > 0.6)
                            .accessibilityHidden(!open)
                    }
                }
                .modifier(HorizontalSwipeModifier(
                    enabled: !selecting,
                    canDragRight: open || offset < -1,
                    onChanged: handleDragChanged,
                    onEnded: handleDragEnded
                ))
        }
        .padding(.horizontal, 20)
        .onChange(of: open) { _, isNowOpen in
            guard dragStartOffset == nil else { return }
            let target: CGFloat = isNowOpen ? -revealDistance : 0
            if abs(offset - target) > 0.5 {
                withAnimation(YYMotion.standard) { offset = target }
            }
        }
        .onChange(of: selecting) { _, isSelecting in
            if isSelecting {
                dragStartOffset = nil
                offset = 0
                onOpenChange(false)
            }
        }
    }

    private var cardSurface: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkText(mark: mark)
                .font(YYUI.serif(16))
                .lineSpacing(7)
                .foregroundStyle(YYColor.t1)
            if let note = mark.note {
                NoteRichText(text: note, size: 14.5, color: YYColor.t1.opacity(0.92), accent: tint.accent)
                    .padding(.leading, 11)
                    .overlay(alignment: .leading) { Rectangle().fill(tint.accent).frame(width: 1.5) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                footer
                if !selecting {
                    moreMenu
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 15)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
        .background(YYColor.card, in: .rect(cornerRadius: YYRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: YYRadius.card)
                .strokeBorder(
                    selecting && selected
                        ? tint.accent.opacity(0.65)
                        : (scheme == .dark ? Color.white.opacity(0.06) : YYColor.line),
                    lineWidth: selecting && selected ? 1.25 : 0.5
                )
        }
        .shadow(color: scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1.5, y: 1)
        .contentShape(.rect(cornerRadius: YYRadius.card))
        .onTapGesture {
            if selecting {
                onToggleSelect?()
            } else if open || offset < -1 {
                closeDrawer()
            } else {
                act(.open)
            }
        }
        .contextMenu {
            if !selecting && !open {
                noteMenuItems
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法")) {
            if !selecting { act(.write) }
        }
        .accessibilityAction(named: String(localized: "分享")) {
            if !selecting { act(.share) }
        }
        .accessibilityAction(named: String(localized: "删除")) {
            if !selecting { act(.delete) }
        }
    }

    private var moreMenu: some View {
        Menu {
            noteMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.yy(size: 12, weight: .semibold))
                .foregroundStyle(YYColor.t3)
                .frame(width: 26, height: 26)
                .background(YYColor.inset.opacity(0.75), in: .circle)
                .contentShape(Circle().inset(by: -9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("更多")
    }

    @ViewBuilder
    private var noteMenuItems: some View {
        Button("跳转至原书页面", systemImage: "book") { act(.open) }
        if let onStartSelect {
            Button("多选…", systemImage: "checkmark.circle") { onStartSelect() }
        }
        Button(mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法"), systemImage: "pencil") { act(.write) }
        Button("复制", systemImage: "doc.on.doc") { act(.copy) }
        Button("分享书摘…", systemImage: "square.and.arrow.up") { act(.share) }
        Divider()
        Button("删除划线", systemImage: "trash", role: .destructive) { act(.delete) }
    }

    private var actionDrawer: some View {
        VStack(spacing: 0) {
            drawerAction(
                mark.note == nil ? String(localized: "写想法") : String(localized: "编辑想法"),
                symbol: "square.and.pencil",
                iconColor: YYColor.t2,
                textColor: YYColor.t1
            ) { runFromDrawer(.write) }
            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 12)
            drawerAction(
                String(localized: "分享"),
                symbol: "square.and.arrow.up",
                iconColor: YYColor.t2,
                textColor: YYColor.t1
            ) { runFromDrawer(.share) }
            Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 12)
            drawerAction(
                String(localized: "删除"),
                symbol: "trash",
                iconColor: YYColor.danger,
                textColor: YYColor.danger,
                danger: true
            ) { runFromDrawer(.delete) }
        }
        .frame(width: drawerWidth)
        .frame(maxHeight: .infinity)
        .background(YYColor.card, in: .rect(cornerRadius: YYRadius.card))
        .clipShape(.rect(cornerRadius: YYRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: YYRadius.card)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.06) : YYColor.line, lineWidth: 0.5)
        }
        .shadow(color: scheme == .dark ? .clear : Color(yy: YYRGBA(51, 46, 41, 0.04)), radius: 1.5, y: 1)
    }

    private func drawerAction(
        _ title: String,
        symbol: String,
        iconColor: Color,
        textColor: Color,
        danger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: danger ? .destructive : nil, action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .symbolVariant(.none)
                    .font(.yy(size: 13.5, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 17)
                Text(title)
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(DrawerRowButtonStyle(danger: danger))
    }

    private func runFromDrawer(_ action: NoteAction) {
        if action == .delete {
            onOpenChange(false)
            act(.delete)
        } else {
            closeDrawer()
            act(action)
        }
    }

    private func closeDrawer() {
        dragStartOffset = nil
        onOpenChange(false)
        withAnimation(YYMotion.standard) { offset = 0 }
    }

    private func handleDragChanged(_ translation: CGFloat) {
        if dragStartOffset == nil {
            dragStartOffset = offset
            onDragBegan?()
        }
        let raw = (dragStartOffset ?? 0) + translation
        if raw > 0 {
            offset = (dragStartOffset ?? 0) < -1 ? rubberband(raw, limit: 24) : 0
        } else if raw < -revealDistance {
            offset = -revealDistance - rubberband(-revealDistance - raw, limit: 42)
        } else {
            offset = raw
        }
    }

    private func handleDragEnded(_ translation: CGFloat, _ velocity: CGFloat) {
        let base = dragStartOffset ?? offset
        dragStartOffset = nil
        let current = base + translation
        // Project momentum along the drag axis so a brisk flick opens or closes decisively.
        let projected = current + (velocity / 1000) * 0.992 / (1 - 0.992)
        let shouldOpen = projected < -(revealDistance * 0.48)
        let target: CGFloat = shouldOpen ? -revealDistance : 0
        if shouldOpen && !open {
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
        }
        onOpenChange(shouldOpen)
        let settle: Animation = YYMotion.reduce
            ? YYMotion.standard
            : .spring(duration: shouldOpen ? 0.30 : 0.26, bounce: shouldOpen ? 0.10 : 0.04)
        withAnimation(settle) { offset = target }
    }

    private func rubberband(_ overshoot: CGFloat, limit: CGFloat) -> CGFloat {
        guard overshoot > 0 else { return 0 }
        return (overshoot * limit * 0.55) / (limit + 0.55 * overshoot)
    }
}

private struct DrawerRowButtonStyle: ButtonStyle {
    let danger: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? (danger ? YYColor.danger.opacity(0.10) : YYColor.inset)
                    : Color.clear
            )
            .animation(.easeOut(duration: YYMotion.reduce ? 0.01 : 0.12), value: configuration.isPressed)
    }
}

/// Closes any open note action drawer as soon as the surrounding ScrollView starts scrolling.
private struct CloseDrawerOnScroll: ViewModifier {
    @Binding var openDrawerID: String?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting, openDrawerID != nil {
                    openDrawerID = nil
                }
            }
        } else {
            content
        }
    }
}

/// Horizontal-only pan recognizer for NoteRow that never steals vertical scrolling or edge back-swipes.
private struct HorizontalSwipeModifier: ViewModifier {
    let enabled: Bool
    let canDragRight: Bool
    let onChanged: (CGFloat) -> Void
    let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void
    @State private var fallbackLockedHorizontal = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(
                HorizontalSwipeGesture(
                    enabled: enabled,
                    canDragRight: canDragRight,
                    onChanged: onChanged,
                    onEnded: onEnded
                )
            )
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { value in
                        guard enabled else { return }
                        if !fallbackLockedHorizontal {
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) > abs(dy) * 1.4, canDragRight || dx < 0 else { return }
                            fallbackLockedHorizontal = true
                        }
                        onChanged(value.translation.width)
                    }
                    .onEnded { value in
                        guard fallbackLockedHorizontal else { return }
                        fallbackLockedHorizontal = false
                        let velocity = value.predictedEndTranslation.width - value.translation.width
                        onEnded(value.translation.width, velocity * 3)
                    }
            )
        }
    }
}

@available(iOS 18.0, *)
private struct HorizontalSwipeGesture: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let canDragRight: Bool
    let onChanged: (CGFloat) -> Void
    let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(enabled: enabled, canDragRight: canDragRight)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.enabled = enabled
        context.coordinator.canDragRight = canDragRight
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            recognizer.setTranslation(.zero, in: recognizer.view)
            onChanged(0)
        case .changed:
            onChanged(recognizer.translation(in: recognizer.view).x)
        case .ended, .cancelled, .failed:
            let tx = recognizer.translation(in: recognizer.view).x
            let vx = recognizer.velocity(in: recognizer.view).x
            onEnded(tx, vx)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled: Bool
        var canDragRight: Bool

        init(enabled: Bool, canDragRight: Bool) {
            self.enabled = enabled
            self.canDragRight = canDragRight
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            guard abs(v.x) > abs(v.y) * 1.25 else { return false }
            if !canDragRight && v.x > 0 { return false }
            return true
        }
    }
}

extension View {
    /// 分享书摘 and 写想法 for a list of notes.
    func noteSheets(library: Library, sharing: Binding<QuoteShare?>, writing: Binding<NoteItem?>) -> some View {
        sheet(item: sharing) { quote in
            PhoneQuoteShare(quote: quote)
        }
        .sheet(item: writing) { item in
            PhoneThoughtSheet(mark: item.mark) { text in
                let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                library.setNote(text?.isEmpty == false ? text : nil, book: item.noted.id, mark: item.mark)
                writing.wrappedValue = nil
            } cancel: {
                writing.wrappedValue = nil
            }
        }
    }
}

// MARK: - 今天回顾

/// The stack of cards on top of 按时间, set upright for the phone: how many and how long, the first
/// sentence, the books they come from, 开始.
struct PhoneDeckCard: View {
    let review: Review
    let library: Library
    let start: () -> Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("今天回顾").font(.yy(size: 15, weight: .bold)).foregroundStyle(YYColor.t1)
                Text(review.items.isEmpty ? String(localized: "已完成") : String(localized: "\(review.items.count) 条 · 约 \(review.minutes) 分钟"))
                    .font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
            }
            if let first = review.items.first {
                Text(verbatim: "“" + first.mark.text + "”")
                    .font(YYUI.serif(16))
                    .lineSpacing(6)
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(3)
                HStack(spacing: 8) {
                    HStack(spacing: -6) {
                        ForEach(covers, id: \.id) { BookCover(book: $0).frame(width: 18) }
                    }
                    Text("来自 \(covers.count) 本书").font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                    Spacer()
                    Button(action: start) {
                        Text("开始")
                            .font(.yy(size: 14, weight: .semibold))
                            .foregroundStyle(tint.onBlack)
                            .padding(.horizontal, 20).frame(height: 34)
                    }
                    .buttonStyle(YYPillChrome(role: .primary))
                }
            } else {
                Text("今日 \(review.doneToday) 条回顾已完成，保留的条目之后会继续安排回顾。")
                    .font(.yy(size: 13)).foregroundStyle(YYColor.t2)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                // The cards underneath, two edges showing.
                RoundedRectangle(cornerRadius: 16).fill(YYColor.card).opacity(0.45)
                    .padding(.horizontal, 24).offset(y: 12)
                RoundedRectangle(cornerRadius: 16).fill(YYColor.card).opacity(0.75)
                    .padding(.horizontal, 12).offset(y: 6)
                    .yyShadow(scheme == .dark ? YYShadow.ringDark : YYShadow.ringLight)
                RoundedRectangle(cornerRadius: 18).fill(YYColor.card)
                    .yyShadow(scheme == .dark ? YYShadow.ringDark : YYShadow.ringLight)
            }
        }
        .padding(.bottom, 12)
    }

    private var covers: [BookSummary] {
        var seen = Set<String>()
        return review.items.compactMap { item in
            guard seen.insert(item.book).inserted else { return nil }
            return library.books.first { $0.id == item.book }
        }
        .prefix(4).map { $0 }
    }
}

// MARK: - 书摘分享

/// 书摘分享 on the phone: the card as it will look, its colours and shape, and the system's share
/// sheet for the picture.
struct PhoneQuoteShare: View {
    let quote: QuoteShare
    @Environment(\.dismiss) private var dismiss
    @AppStorage("share.look") private var look = QuoteLook.cover
    @AppStorage("share.shape") private var shape = QuoteShape.portrait
    @State private var withNote = true
    @State private var cover: CGImage?
    @State private var picture: Image?

    private var card: QuoteCard {
        QuoteCard(quote: quote, look: look, shape: shape, withNote: withNote && quote.note != nil,
                  cover: cover, coverColor: cover.flatMap(QuoteColors.deep))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    let scale = min(1, 340 / shape.size.width)
                    card
                        .scaleEffect(scale)
                        .frame(width: shape.size.width * scale, height: shape.size.height * scale)
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                        // Another shape or look: the card grows into it rather than jumping.
                        .animation(YYMotion.standard, value: shape)
                        .animation(YYMotion.standard, value: look)
                        .animation(YYMotion.standard, value: withNote)
                        .padding(.top, 12)
                    VStack(spacing: 14) {
                        Picker("样子", selection: $look) {
                            ForEach(QuoteLook.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Picker("尺寸", selection: $shape) {
                            ForEach(QuoteShape.allCases) { Text($0.name).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if quote.note != nil {
                            Toggle("带上想法", isOn: $withNote)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 24)
            }
            .background(YYColor.bg)
            .navigationTitle("书摘分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let picture {
                        ShareLink(item: picture, subject: Text("《\(quote.title)》"), message: Text(quote.plain),
                                  preview: SharePreview(String(localized: "《\(quote.title)》书摘"), image: picture)) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .presentationDetents([.large])
        .task {
            cover = await Thumbnail.load(quote.coverPath, maxPixels: 360)
            render()
        }
        .onChange(of: look) { render() }
        .onChange(of: shape) { render() }
        .onChange(of: withNote) { render() }
    }

    private func render() {
        let r = ImageRenderer(content: card)
        r.scale = 3
        picture = r.uiImage.map { Image(uiImage: $0) }
    }
}

// MARK: - 生词

/// The 生词本 on the phone: the words kept while reading in another language, by the day they were
/// kept, with the sound, the meaning and the sentence they came from. Swipe right for 掌握了, left to
/// delete; a tap goes back to the sentence.
struct PhoneWords: View {
    let library: Library
    /// 按书: a section for each book, the most recent look-up first; else one for each day.
    var byBook = false
    @State private var words: [VocabWord] = []
    @State private var details: [String: BookDetail] = [:]
    @State private var showKnown = false
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id
    private var tint: YYTint { YYTint.resolve(tintID) }

    /// Anki or CSV, of the words shown.
    private var exportMenu: some View {
        Menu {
            ShareLink(item: TextFile(text: Vocab.anki(shown, title: source), name: String(localized: "语阅生词 Anki.txt")),
                      preview: SharePreview(String(localized: "Anki 卡片"))) { Label("Anki 卡片", systemImage: "rectangle.stack") }
            ShareLink(item: TextFile(text: Vocab.csv(shown, title: source), name: String(localized: "语阅生词.csv")),
                      preview: SharePreview(String(localized: "CSV 表格"))) { Label("CSV 表格", systemImage: "tablecells") }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 16))
                .foregroundStyle(YYColor.t1)
                .frame(width: 34, height: 32)
                .background(YYColor.card, in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(YYColor.line, lineWidth: 0.5))
        }
        .accessibilityLabel("导出")
    }

    private var learning: [VocabWord] { words.filter { !$0.known } }
    private var known: [VocabWord] { words.filter(\.known) }
    private var shown: [VocabWord] { showKnown ? known : learning }

    private struct Day: Identifiable {
        let id: Date
        var words: [VocabWord]
    }

    private struct Shelf: Identifiable {
        let id: String
        var words: [VocabWord]
    }

    private var books: [Shelf] {
        var out: [Shelf] = []
        for w in shown {
            if let i = out.firstIndex(where: { $0.id == w.book }) { out[i].words.append(w) } else { out.append(Shelf(id: w.book, words: [w])) }
        }
        return out
    }

    private var days: [Day] {
        var out: [Day] = []
        for w in shown {
            let day = Calendar.current.startOfDay(for: Notes.date(w.at))
            if out.last?.id == day { out[out.count - 1].words.append(w) } else { out.append(Day(id: day, words: [w])) }
        }
        return out
    }

    var body: some View {
        Group {
            if words.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text("暂无生词")
                    } icon: {
                        Image("vocab")
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .frame(width: 40, height: 40)
                    }
                } description: {
                    Text("读外文书时点一个词，在释义卡片里点“加入生词本”，就记在这里，带着原句")
                }
            } else {
                List {
                    Section {
                        // 导出 beside 在学 / 掌握了: the page's bar is gone, its title is the page's own.
                        HStack(spacing: 10) {
                            Picker("词汇状态", selection: $showKnown) {
                                Text("在学 \(learning.count)").tag(false)
                                Text("已掌握 \(known.count)").tag(true)
                            }
                            .pickerStyle(.segmented)
                            if !shown.isEmpty { exportMenu }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                    if shown.isEmpty {
                        Text(showKnown ? String(localized: "暂无已掌握的词。将在学的词右滑「已掌握」后移至此处") : String(localized: "已全部掌握。新查的词加入生词本后会显示在这里"))
                            .font(.footnote).foregroundStyle(YYColor.t3)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                    }
                    if byBook {
                        ForEach(books) { b in
                            Section {
                                ForEach(b.words, id: \.word) { row($0) }
                            } header: {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(title(of: b.id)).font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1).lineLimit(1)
                                    Spacer()
                                    Text("\(b.words.count) 个").font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
                                }
                                .textCase(nil)
                            }
                        }
                    } else {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.words, id: \.word) { row($0) }
                        } header: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Notes.dayName(day.id)).font(.yy(size: 15, weight: .semibold)).foregroundStyle(YYColor.t1)
                                Text(Notes.monthDay(day.id)).font(.yy(size: 12)).foregroundStyle(YYColor.t3)
                                Spacer()
                                Text("\(day.words.count) 个").font(.yy(size: 12)).monospacedDigit().foregroundStyle(YYColor.t3)
                            }
                            .textCase(nil)
                        }
                    }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .task(id: library.books.map(\.id)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .vocabChanged)) { _ in Task { await load() } }
    }

    private func load() async {
        let core = library.core
        let knownBooks = Set(details.keys)
        let fetched = await Self.fetchWordsAndDetails(core, existingBooks: knownBooks)
        guard !Task.isCancelled else { return }
        words = fetched.words
        for (id, detail) in fetched.newDetails {
            details[id] = detail
        }
    }

    @concurrent nonisolated private static func fetchWordsAndDetails(
        _ core: YuyueCore,
        existingBooks: Set<String>
    ) async -> (words: [VocabWord], newDetails: [String: BookDetail]) {
        let words = (try? core.words()) ?? []
        var newDetails: [String: BookDetail] = [:]
        for book in Set(words.map(\.book)) where !existingBooks.contains(book) {
            if Task.isCancelled { break }
            if let detail = try? core.book(id: book) {
                newDetails[book] = detail
            }
        }
        return (words, newDetails)
    }

    private func title(of book: String) -> String {
        library.books.first { $0.id == book }?.title ?? details[book]?.summary.title ?? String(localized: "已删除的书")
    }

    private func source(_ w: VocabWord) -> String {
        let title = title(of: w.book)
        guard let chapter = details[w.book]?.chapterTitle(for: w.section), chapter != title else { return title }
        return "\(title) · \(chapter)"
    }

    private func row(_ w: VocabWord) -> some View {
        let meaning = Vocab.split(meaning: w.meaning)
        let head = Text(w.word)
            .font(.custom("Georgia", fixedSize: 20 * TextScale.shared.factor).weight(.bold))
            .foregroundStyle(YYColor.t1)
        let pron = w.phonetic.map {
            Text("  " + $0).font(.yy(size: 13)).foregroundStyle(YYColor.t2)
        } ?? Text("")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 9) {
                (head + pron)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                Spacer(minLength: 8)
                Button { say(w) } label: {
                    Image(systemName: "speaker.wave.2").font(.yy(size: 13, weight: .medium)).foregroundStyle(YYColor.t1)
                        .frame(width: 32, height: 32)
                        .background(YYColor.inset, in: .circle)
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("读一遍")
            }
            if let meaning {
                (Text(meaning.pos.map { $0 + " " } ?? "").font(.custom("Georgia", fixedSize: 14 * TextScale.shared.factor)).italic().foregroundStyle(YYColor.t3)
                    + Text(meaning.text).font(.yy(size: 14)).foregroundStyle(YYColor.t1))
                    .padding(.top, 4)
            }
            if !w.context.isEmpty {
                Text(Vocab.attributed(w.context, word: w.word, accent: tint.accent, limit: 200))
                    .font(.custom("Georgia", fixedSize: 14.5 * TextScale.shared.factor)).foregroundStyle(YYColor.t2)
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 9)
            }
            Text(source(w))
                .font(.yy(size: 12, weight: .semibold)).foregroundStyle(YYColor.t3).lineLimit(1)
                .padding(.top, 10)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .listRowBackground(YYColor.card)
        .onTapGesture { open(w) }
        .swipeActions(edge: .leading) {
            Button(w.known ? String(localized: "再学一遍") : String(localized: "已掌握"), systemImage: w.known ? "arrow.uturn.backward" : "checkmark") { setKnown(w, !w.known) }
                .tint(w.known ? YYColor.warn : YYColor.ok)
        }
        .swipeActions(edge: .trailing) {
            Button("删除", systemImage: "trash", role: .destructive) {
                withAnimation(YYMotion.layout) { library.deleteWord(w.word) }
            }
            .tint(YYColor.swipeDanger)
        }
        .contextMenu {
            Button("跳转至原书句子", systemImage: "book") { open(w) }
                .disabled(!library.books.contains { $0.id == w.book && $0.available })
            Button("读一遍", systemImage: "speaker.wave.2") { say(w) }
            Button(w.known ? String(localized: "再学一遍") : String(localized: "已掌握"), systemImage: w.known ? "arrow.uturn.backward" : "checkmark") { setKnown(w, !w.known) }
            Button("复制", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = [w.word, w.phonetic, w.meaning].compactMap { $0 }.joined(separator: " ")
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) {
                withAnimation(YYMotion.layout) { library.deleteWord(w.word) }
            }
        }
    }

    private func setKnown(_ w: VocabWord, _ on: Bool) {
        withAnimation(YYMotion.layout) {
            try? library.core.setWordKnown(word: w.word, known: on)
            NotificationCenter.default.post(name: .vocabChanged, object: nil)
        }
    }

    private func open(_ w: VocabWord) {
        guard library.books.contains(where: { $0.id == w.book && $0.available }) else { return }
        library.open(w.book, at: Position(section: w.section, sentence: w.sentence))
    }

    private func say(_ w: VocabWord) {
        ForeignWordVoice.speak(w.word, language: details[w.book]?.summary.language)
    }
}

/// A text file handed to the share sheet (导出): built lazily only when exported, never in `body`.
nonisolated struct TextFile: Transferable, Sendable {
    let makeText: @MainActor @Sendable () -> String
    let name: String

    init(text: @autoclosure @escaping @MainActor @Sendable () -> String, name: String) {
        self.makeText = text
        self.name = name
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { file in
            let text = await file.makeText()
            let dir = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appending(path: file.name.replacingOccurrences(of: "/", with: "-"))
            try Data(text.utf8).write(to: url)
            return SentTransferredFile(url)
        }
    }
}
#endif
