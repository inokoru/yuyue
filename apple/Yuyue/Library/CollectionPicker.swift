import SwiftUI
import YuyueCore

/// 加入合集: the collections a book is in on top, the rest below by when they were last used.
/// Clicking a row puts the book in or takes it out at once; rows keep their place until it
/// opens again. Typing anywhere searches (pinyin and first letters too), and a name nobody
/// has yet can be made into a collection with the book already in it.
struct CollectionPicker: View {
    let library: Library
    let bookIDs: [String]
    var close: () -> Void = {}

    init(library: Library, bookID: String, close: @escaping () -> Void = {}) {
        self.library = library
        self.bookIDs = [bookID]
        self.close = close
    }

    init(library: Library, bookIDs: [String], close: @escaping () -> Void = {}) {
        self.library = library
        var seen: Set<String> = []
        self.bookIDs = bookIDs.filter { seen.insert($0).inserted }
        self.close = close
    }

    @State private var query = ""
    @State private var searching = false
    @State private var cursor: Int?
    @State private var hovered: String?
    /// The order fixed when the picker opened: the book's collections, then the others.
    @State private var inside: [String] = []
    @State private var others: [String] = []
    @FocusState private var focus: Focus?

    private enum Focus { case list, field }
    private let tint = YYTint.standard

    private var books: [BookSummary] {
        let idSet = Set(bookIDs)
        return library.books.filter { idSet.contains($0.id) }
    }

    private var book: BookSummary? { books.first }

    private var isBatch: Bool { bookIDs.count > 1 }

    var body: some View {
        VStack(spacing: 12) {
            Group { if searching { field } else { header } }.transition(.opacity)
            Group { if searching { results } else { groups } }.transition(.opacity)
        }
        .animation(YYMotion.quick, value: searching)
        .padding(12)
        #if os(iOS)
        // A phone sheet: across it, from the top, not floating in the middle.
        .padding(.top, YYUI.sheetGrabberTop - 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #else
        .frame(width: 320)
        #endif
        .background(YYColor.bg)
        .focusable(!searching)
        .focusEffectDisabled()
        .focused($focus, equals: .list)
        .onKeyPress(phases: .down) { key(press: $0) }
        .onAppear {
            let mine: Set<String> = Set(books.flatMap(\.collections))
            inside = library.collections.filter { mine.contains($0.id) }.map(\.id)
            others = library.collections.filter { !mine.contains($0.id) }.sorted { $0.usedAt > $1.usedAt }.map(\.id)
            focus = .list
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button { startSearch() } label: {
                Image(systemName: "magnifyingglass")
                    .font(.yy(size: 13, weight: .medium))
                    .foregroundStyle(YYColor.t1)
                    .frame(width: 30, height: 30)
                    .background(YYColor.card, in: .circle)
                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 0.5)
            }
            .accessibilityLabel(Text("找合集"))
            .buttonStyle(.plain)
            .help("找合集")
            VStack(alignment: .leading, spacing: 1) {
                Text("加入合集")
                    .font(.yy(size: 13, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .lineLimit(1)
                Text(isBatch ? String(localized: "已选 \(bookIDs.count) 本") : (book?.title ?? ""))
                    .font(.yy(size: 10.5))
                    .foregroundStyle(YYColor.t3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { startSearch() } label: {
                Text("新建合集")
                    .font(.yy(size: 12, weight: .semibold))
                    .foregroundStyle(YYColor.t1)
                    .padding(.horizontal, 13)
                    .frame(height: 30)
                    .background(YYColor.card, in: .capsule)
                    .shadow(color: .black.opacity(0.06), radius: 1.5, y: 0.5)
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    #if os(iOS)
    private static let phone = true
    #else
    private static let phone = false
    #endif

    private var field: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.yy(size: Self.phone ? 15 : 12, weight: .medium))
                .foregroundStyle(YYColor.t2)
            TextField("搜索或新建合集", text: $query)
                .textFieldStyle(.plain)
                .font(.yy(size: Self.phone ? 16 : 13))
                .focused($focus, equals: .field)
                .onKeyPress(phases: .down) { key(press: $0) }
                .onSubmit { activate() }
                .onChange(of: query) { cursor = query.isEmpty ? nil : 0 }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.yy(size: 13))
                        .foregroundStyle(YYColor.t3)
                }
                .accessibilityLabel(Text("清空"))
                .buttonStyle(.plain)
            }
        }
        #if os(iOS)
        // The phone's fields: as tall as a finger, white, a hairline — the 新建合集 dialog's.
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(YYColor.card, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(YYColor.line, lineWidth: 0.5))
        #else
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(YYColor.card, in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(tint.accent, lineWidth: 1.5))
        #endif
    }

    // MARK: Lists

    private var groups: some View {
        VStack(spacing: 12) {
            if !inside.isEmpty {
                group(inside.compactMap(collection))
            }
            if !others.isEmpty {
                ScrollView {
                    group(others.compactMap(collection))
                }
                .scrollIndicators(.never)
                .frame(height: othersHeight)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: others.count > visibleRows ? 28 : 0)
                    }
                }
            }
            if library.collections.isEmpty {
                Text("还没有合集，点右上角建一个")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
            }
        }
    }

    private let rowHeight: CGFloat = 50
    private let visibleRows = 7

    private var othersHeight: CGFloat {
        rowHeight * CGFloat(min(others.count, visibleRows)) + (others.count > visibleRows ? rowHeight / 2 : 0)
    }

    private var results: some View {
        VStack(spacing: 12) {
            let found = matches
            if !found.isEmpty {
                ScrollView {
                    group(found, offset: 0)
                }
                .scrollIndicators(.never)
                .frame(height: rowHeight * CGFloat(min(found.count, visibleRows)))
            }
            if canCreate {
                Button { create() } label: {
                    HStack(spacing: 12) {
                        tile("plus", background: tint.accentSoft, color: tint.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("新建合集“\(name)”")
                                .font(.yy(size: 13, weight: .semibold))
                                .foregroundStyle(tint.accent)
                                .lineLimit(1)
                            Text(isBatch ? String(localized: "建好就把选中的书放进去") : String(localized: "建好就把这本书放进去"))
                                .font(.yy(size: 11))
                                .foregroundStyle(YYColor.t3)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: rowHeight - 8)
                    .background(highlight(cursor == found.count), in: .rect(cornerRadius: 10))
                    .padding(4)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
            } else if found.isEmpty {
                Text("输入名称即可新建合集")
                    .font(.yy(size: 12))
                    .foregroundStyle(YYColor.t3)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
            }
        }
    }

    private func group(_ items: [BookCollection], offset: Int? = nil) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                if i > 0 {
                    Rectangle().fill(YYColor.line).frame(height: 0.5).padding(.horizontal, 16)
                }
                row(c, lit: offset.map { cursor == $0 + i } ?? false)
            }
        }
        .padding(.vertical, 0)
        .background(YYColor.card, in: .rect(cornerRadius: YYRadius.block))
    }

    private func row(_ c: BookCollection, lit: Bool) -> some View {
        let memberCount = books.filter { $0.collections.contains(c.id) }.count
        let allIn = !books.isEmpty && memberCount == books.count
        let partial = memberCount > 0 && !allIn
        let matcher = NameMatcher(query)
        return Button { toggle(c) } label: {
            HStack(spacing: 12) {
                tile(CollectionIcon.symbol(for: c), background: YYColor.inset, color: YYColor.t1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(searching ? matcher.highlighted(c.name, color: tint.accent) : AttributedString(c.name))
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(1)
                    Text("\(c.count) 本")
                        .font(.yy(size: 11).monospacedDigit())
                        .foregroundStyle(YYColor.t3)
                }
                Spacer(minLength: 0)
                if allIn || partial {
                    Image(systemName: allIn ? "checkmark" : "minus")
                        .font(.yy(size: 13, weight: .semibold))
                        .foregroundStyle(tint.accent)
                        .transition(YYMotion.reduce ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: rowHeight - 8)
            .background(highlight(lit || hovered == c.id), in: .rect(cornerRadius: 10))
            .padding(4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? c.id : (hovered == c.id ? nil : hovered) }
        .accessibilityAddTraits(allIn ? .isSelected : [])
        .accessibilityHint(allIn ? String(localized: "点击从此合集移除") : String(localized: "点击加入此合集"))
    }

    private func tile(_ symbol: String, background: Color, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.yy(size: 14, weight: .regular))
            .foregroundStyle(color)
            .frame(width: 32, height: 32)
            .background(background, in: .rect(cornerRadius: 9))
    }

    private func highlight(_ on: Bool) -> Color {
        on ? YYColor.inset.opacity(0.7) : .clear
    }

    // MARK: Data

    private func collection(_ id: String) -> BookCollection? {
        library.collections.first { $0.id == id }
    }

    private var name: String {
        query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private var matches: [BookCollection] {
        let matcher = NameMatcher(query)
        let all = (inside + others).compactMap(collection)
        return matcher.isEmpty ? all : all.filter { matcher.match($0.name) != nil }
    }

    private var canCreate: Bool {
        !name.isEmpty && !library.collections.contains { $0.name.lowercased() == name.lowercased() }
    }

    private var rowCount: Int { matches.count + (canCreate ? 1 : 0) }

    // MARK: Actions

    private func toggle(_ c: BookCollection) {
        let allIn = !books.isEmpty && books.allSatisfy { $0.collections.contains(c.id) }
        let targetInside = !allIn
        withAnimation(YYMotion.layout) {
            for id in bookIDs {
                library.setBook(id, in: c.id, targetInside)
            }
        }
    }

    private func create() {
        guard canCreate, let first = bookIDs.first, let id = library.createCollection(name, with: first) else { return }
        for extra in bookIDs.dropFirst() {
            library.setBook(extra, in: id, true)
        }
        inside.append(id)
        query = ""
        searching = false
        focus = .list
    }

    private func startSearch(with text: String = "") {
        query = text
        searching = true
        cursor = text.isEmpty ? nil : 0
        focus = .field
    }

    private func activate() {
        guard searching, let cursor else { return }
        let found = matches
        if cursor < found.count {
            toggle(found[cursor])
        } else {
            create()
        }
    }

    private func key(press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .escape:
            if searching, !query.isEmpty {
                query = ""
            } else if searching {
                searching = false
                focus = .list
            } else {
                close()
            }
            return .handled
        case .downArrow, .upArrow:
            if !searching { startSearch() }
            let n = rowCount
            guard n > 0 else { return .handled }
            let step = press.key == .downArrow ? 1 : -1
            cursor = ((cursor ?? (step > 0 ? -1 : n)) + step + n) % n
            return .handled
        case .return:
            activate()
            return .handled
        default:
            // Typing anywhere starts a search with what was typed.
            guard !searching, press.modifiers.isDisjoint(with: [.command, .control]),
                  let c = press.characters.first, c.isLetter || c.isNumber else { return .ignored }
            startSearch(with: press.characters)
            return .handled
        }
    }
}
