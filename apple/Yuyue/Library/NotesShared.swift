import SwiftUI
import YuyueCore

/// Shared column metrics for 笔记 and 生词本 in the Mac shelf window, so switching between
/// them keeps the group rail and NoteCard on the exact same vertical line.
enum ShelfNotesLayout {
    static let sideWidth: CGFloat = 92
    static let columnSpacing: CGFloat = 16
    static let sideTopPadding: CGFloat = 14
}

/// The pill label of a header menu (导出) or in-place toggle (选择 / 完成), matching YYPillChrome's height, type and hover lift.
struct ShelfMenuPill: View {
    let title: LocalizedStringKey
    let systemImage: String
    var horizontalPadding: CGFloat = 13
    var minWidth: CGFloat? = nil
    var active: Bool = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.yy(size: 11, weight: .semibold))
                .frame(width: 13)
            Text(title)
        }
        .font(.yy(size: 12, weight: active ? .semibold : .regular))
        .foregroundStyle(active ? YYColor.ok : YYColor.t1)
        .padding(.horizontal, horizontalPadding)
        .frame(minWidth: minWidth)
        .frame(height: 28)
        .background {
            if active {
                Capsule()
                    .fill(YYColor.ok.opacity(scheme == .dark ? (hover ? 0.24 : 0.18) : (hover ? 0.15 : 0.10)))
                    .overlay {
                        Capsule()
                            .strokeBorder(YYColor.ok.opacity(scheme == .dark ? 0.48 : 0.36), lineWidth: 0.75)
                    }
            } else {
                YYCapsuleLift(lift: .secondary(scheme: scheme, onPaper: false, hover: hover))
            }
        }
        .contentShape(.capsule)
        .opacity(enabled ? 1 : 0.4)
        .animation(.easeOut(duration: YYMotion.reduce ? 0.01 : 0.2), value: hover)
        .animation(YYMotion.quick, value: active)
        #if os(macOS)
        .onHover { hover = $0 && enabled }
        #endif
    }
}

/// Circular icon button matching `ShelfMenuPill`'s height, hairline lift, and hover response.
struct ShelfIconCircle: View {
    let systemImage: String
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hover = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.yy(size: 12, weight: .medium))
            .foregroundStyle(YYColor.t1)
            .frame(width: 28, height: 28)
            .background { YYCapsuleLift(lift: .secondary(scheme: scheme, onPaper: false, hover: hover)) }
            .contentShape(.circle)
            .opacity(enabled ? 1 : 0.4)
            .animation(.easeOut(duration: YYMotion.reduce ? 0.01 : 0.2), value: hover)
            #if os(macOS)
            .onHover { hover = $0 && enabled }
            #endif
    }
}

/// A white card of notes, lines between them.
struct NoteCard<Content: View>: View {
    var edgeToEdge: Bool = false
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if edgeToEdge {
            // Use plain background + clipShape (NOT `.background(..., in: .rect(cornerRadius:))`)
            // so SwiftUI on macOS 26+ does not propagate the 16pt corner shape onto each row subview.
            YYDividedVStack(inset: 0) { content }
                .background(YYColor.card)
                .clipShape(.rect(cornerRadius: YYRadius.card))
                .yyShadow(scheme == .dark ? YYShadow.ringDark : YYShadow.ringLight)
        } else {
            YYDividedVStack(inset: 0) { content }
                .padding(.horizontal, 20)
                .background(YYColor.card, in: .rect(cornerRadius: YYRadius.card))
                .yyShadow(scheme == .dark ? YYShadow.ringDark : YYShadow.ringLight)
        }
    }
}

extension MarkStyle {
    /// The solid dot standing for the colour in 笔记's filters.
    var dot: Color {
        switch self {
        case .yellow: YYColor.hlY
        case .blue: YYColor.hlB
        case .pink: Color(red: 0.94, green: 0.62, blue: 0.58)
        case .wave: MarkStyle.waveInk
        case .underline, .dotted: YYTint.standard.accent
        }
    }
}

/// Dates and counts as 笔记 writes them.
/// When a note was made, a small headphone before it when it was marked by 双击耳机.
struct NoteStamp: View {
    let mark: Mark
    let text: String
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 3) {
            if mark.heard { Image(systemName: "headphones").font(.yy(size: size - 1.5)).accessibilityLabel("听书时标注") }
            Text(text).font(.yy(size: size)).monospacedDigit()
        }
        .foregroundStyle(YYColor.t3)
    }
}

enum Notes {
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// A local day as the core keeps time by it: "2026-10-16".
    static func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static var today: String { day(Date()) }

    static func dayName(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return String(localized: "今天") }
        if cal.isDateInYesterday(day) { return String(localized: "昨天") }
        return day.formatted(.dateTime.weekday(.wide))
    }

    static func shortDay(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "今天") }
        if cal.isDateInYesterday(date) { return String(localized: "昨天") }
        return monthDay(date)
    }

    /// 10 月 13 日, spaced like the rest of the text.
    static func monthDay(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return String(localized: "\(c.month ?? 0) 月 \(c.day ?? 0) 日")
    }

    /// 8:09, as the notes list it under the day.
    static func time(_ ms: Int64) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date(ms))
        return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func counts(_ marks: [Mark]) -> String {
        let thoughts = marks.count { $0.note != nil }
        return String(localized: "划线 \(marks.count)") + (thoughts > 0 ? String(localized: " · 想法 \(thoughts)") : "")
    }
}

/// One book's highlights loaded from Core's persistent SQLite `mark_index` without N+1 scans.
nonisolated struct IndexedBookNotes: Sendable {
    let book: BookSummary
    let marks: [Mark]
    let chaptersByMarkID: [String: String]
    let latestAt: Int64
}

/// Shared Apple (macOS + iOS) access to Core's global persistent `mark_index` APIs:
/// `markIndexBooks`, `queryMarkIndex`, and `rebuildMarkIndex`.
nonisolated enum MarkIndexStore {
    static func loadBooksSync(
        core: YuyueCore,
        books: [BookSummary],
        only ids: Set<String>? = nil
    ) -> [IndexedBookNotes] {
        let available = Dictionary(
            books.filter { $0.available && (ids?.contains($0.id) ?? true) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !available.isEmpty else { return [] }

        // Single-book fast path (e.g. PhoneBookNotes / per-book export): one targeted index query.
        if let ids, ids.count == 1, let bookID = ids.first, let book = available[bookID] {
            if let page = try? core.queryMarkIndex(filter: MarkIndexFilter(bookId: bookID, sort: .readingOrder)) {
                guard !page.items.isEmpty else { return [] }
                var marks: [Mark] = []
                marks.reserveCapacity(page.items.count)
                var chapters: [String: String] = [:]
                var latest: Int64 = 0
                for item in page.items {
                    marks.append(item.mark)
                    if let ch = item.chapterTitle, !ch.isEmpty {
                        chapters[item.mark.id] = ch
                    }
                    if item.mark.at > latest { latest = item.mark.at }
                }
                return [IndexedBookNotes(book: book, marks: marks, chaptersByMarkID: chapters, latestAt: latest)]
            }
            return fallbackLoad(core: core, available: available)
        }

        // Full-library path: one aggregate book query + one flat index query, zero N+1 per-book scans.
        guard let bookSummaries = try? core.markIndexBooks(query: nil, style: nil, noteFilter: .all),
              let page = try? core.queryMarkIndex(filter: MarkIndexFilter(sort: .recent)) else {
            return fallbackLoad(core: core, available: available)
        }

        var marksByBook: [String: [Mark]] = [:]
        var chaptersByBook: [String: [String: String]] = [:]
        for item in page.items {
            guard available[item.bookId] != nil else { continue }
            marksByBook[item.bookId, default: []].append(item.mark)
            if let ch = item.chapterTitle, !ch.isEmpty {
                chaptersByBook[item.bookId, default: [:]][item.mark.id] = ch
            }
        }

        var out: [IndexedBookNotes] = []
        out.reserveCapacity(bookSummaries.count)
        for summary in bookSummaries {
            guard let book = available[summary.bookId],
                  let marks = marksByBook[summary.bookId],
                  !marks.isEmpty else { continue }
            out.append(IndexedBookNotes(
                book: book,
                marks: marks,
                chaptersByMarkID: chaptersByBook[summary.bookId] ?? [:],
                latestAt: summary.latestAt
            ))
        }
        return out
    }

    @concurrent nonisolated static func loadBooks(
        core: YuyueCore,
        books: [BookSummary],
        only ids: Set<String>? = nil
    ) async -> [IndexedBookNotes] {
        loadBooksSync(core: core, books: books, only: ids)
    }

    static func searchNotes(
        core: YuyueCore,
        booksByID: [String: BookSummary],
        query: String,
        limit: Int
    ) -> (items: [(book: BookSummary, mark: Mark, chapter: String?)], total: Int) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !booksByID.isEmpty else { return ([], 0) }
        // Request the full matching set when filtering against local available books so
        // unavailable/record-only entries never skew total count or truncate available hits.
        let filter = MarkIndexFilter(query: trimmed, sort: .recent, limit: 0, offset: 0)
        guard let page = try? core.queryMarkIndex(filter: filter) else { return ([], 0) }
        var matched: [(BookSummary, Mark, String?)] = []
        var total = 0
        for item in page.items {
            guard let book = booksByID[item.bookId] else { continue }
            total += 1
            if limit <= 0 || matched.count < limit {
                matched.append((book, item.mark, item.chapterTitle))
            }
        }
        return (matched, total)
    }

    static func totalAvailableNotes(core: YuyueCore, booksByID: [String: BookSummary]) -> Int {
        guard !booksByID.isEmpty,
              let summaries = try? core.markIndexBooks(query: nil, style: nil, noteFilter: .all) else {
            return 0
        }
        return summaries.reduce(0) { acc, item in
            booksByID[item.bookId] != nil ? acc + Int(item.totalMarks) : acc
        }
    }

    @concurrent nonisolated static func rebuild(core: YuyueCore) async -> UInt32? {
        try? core.rebuildMarkIndex()
    }

    private static func fallbackLoad(
        core: YuyueCore,
        available: [String: BookSummary]
    ) -> [IndexedBookNotes] {
        available.values.compactMap { book in
            guard let marks = try? core.marks(book: book.id), !marks.isEmpty else { return nil }
            let detail = try? core.book(id: book.id)
            var chapters: [String: String] = [:]
            if let detail {
                for m in marks {
                    if let ch = detail.chapterTitle(for: m.section), !ch.isEmpty {
                        chapters[m.id] = ch
                    }
                }
            }
            let latest = marks.map(\.at).max() ?? 0
            return IndexedBookNotes(book: book, marks: marks, chaptersByMarkID: chapters, latestAt: latest)
        }
        .sorted { $0.latestAt > $1.latestAt }
    }
}

/// Visual 3×2 highlight style picker popover (fill swatches on row 1, editorial line glyphs on row 2),
/// matching the prototype and reader swatches across macOS and iOS.
struct BatchMarkStylePicker: View {
    let onSelect: (MarkStyle) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("批量更改划线样式")
                .font(.yy(size: 12, weight: .semibold))
                .foregroundStyle(YYColor.t1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(MarkStyle.fillStyles + MarkStyle.strokeStyles, id: \.self) { style in
                    Button {
                        onSelect(style)
                    } label: {
                        HStack(spacing: 6) {
                            if MarkStyle.fillStyles.contains(style) {
                                Circle()
                                    .fill(style.swatchFill)
                                    .frame(width: 12, height: 12)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.14), lineWidth: 0.75))
                            } else {
                                MarkLineGlyph(style: style, selected: false, size: CGSize(width: 17, height: 14))
                            }
                            Text(style.name)
                                .font(.yy(size: 12))
                                .foregroundStyle(YYColor.t1)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(YYColor.bg, in: .rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(YYColor.line, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 276)
        .background(YYColor.card)
    }
}

#if os(macOS)
/// Shared frosted / Liquid Glass floating capsule container for macOS batch-selection bars
/// (bookshelf and notes), mirroring PhoneShelf's bottom selectionBar.
struct MacSelectionGlassCapsule<Content: View>: View {
    var horizontalPadding: CGFloat = 24
    var bottomPadding: CGFloat = 16
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            content
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .yyGlass(
            Capsule(),
            fill: YYColor.glass,
            line: YYColor.line,
            shadow: scheme == .dark ? 0.35 : 0.08,
            radius: 12,
            y: 4,
            interactive: true
        )
        .padding(.horizontal, horizontalPadding)
        .padding(.bottom, bottomPadding)
        .transition(YYMotion.reduce ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}

/// One icon-over-label action slot inside a macOS selection glass bar (`slotWidth == nil` stretches evenly).
struct MacSelectionDockItem: View {
    let title: String
    let symbol: String
    var danger: Bool = false
    var showMenuChevron: Bool = false
    var disabled: Bool = false
    var slotWidth: CGFloat? = 108
    @AppStorage(EInk.key) private var eink = false
    @State private var hovered = false

    private var foreground: Color {
        danger ? YYColor.danger : YYColor.t1
    }

    private var hoverFill: Color {
        guard hovered && !disabled && !eink else { return .clear }
        return danger ? YYColor.danger.opacity(0.10) : YYColor.t1.opacity(0.06)
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.yy(size: 15.5, weight: .regular))
                .frame(height: 18)
            HStack(spacing: 2) {
                Text(title)
                    .font(.yy(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if showMenuChevron {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.yy(size: 7.5, weight: .semibold))
                        .foregroundStyle(YYColor.t3)
                }
            }
        }
        .foregroundStyle(foreground)
        .opacity(disabled ? 0.38 : 1)
        .padding(.horizontal, 8)
        .frame(width: slotWidth, height: 48)
        .frame(maxWidth: slotWidth == nil ? .infinity : nil)
        .background(hoverFill, in: .capsule)
        .contentShape(.capsule)
        .animation(YYMotion.quick, value: hovered)
        .onHover { over in
            if hovered != over { hovered = over }
        }
    }
}
#endif
