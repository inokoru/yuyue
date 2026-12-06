import Foundation
import SwiftUI
import YuyueCore

/// What the shelf shows: everything, one kind, one reading status or one collection.
enum ShelfFilter: Hashable, Sendable {
    case all
    case books
    /// 有声: books with a narrator's recording laid against them.
    case audio
    case status(ReadingStatus)
    case collection(String)
    /// 全部合集 (the 合集墙, on the Mac).
    case collections
    /// 笔记 and 生词本.
    case notes
    case words
    /// 播客: Audio-Magazine & Private Studio hub.
    case podcasts
    /// 远程书库: a saved OPDS / WebDAV source mounted in the Mac sidebar.
    case remote(String)

    static let prefKey = "shelf.lastPlace"

    var storageKey: String {
        switch self {
        case .all: "books"
        case .books, .status: "progress"
        case .audio: "audio"
        case .podcasts: "podcasts"
        case .notes: "notes"
        case .words: "words"
        case .collections: "collections"
        case .collection(let id): "collection:\(id)"
        case .remote(let id): "remote:\(id)"
        }
    }

    static func parse(_ raw: String?) -> ShelfFilter {
        guard let raw, !raw.isEmpty else { return .all }
        return switch raw {
        case "books": .all
        case "progress": .books
        case "audio": .audio
        case "podcasts": .podcasts
        case "notes": .notes
        case "words": .words
        case "collections": .collections
        default:
            if raw.hasPrefix("collection:"), raw.count > 11 {
                .collection(String(raw.dropFirst(11)))
            } else if raw.hasPrefix("remote:"), raw.count > 7 {
                .remote(String(raw.dropFirst(7)))
            } else {
                .all
            }
        }
    }

    static func resolveValid(_ filter: ShelfFilter, collectionIDs: Set<String>, sourceIDs: Set<String>? = nil) -> ShelfFilter {
        if case .collection(let id) = filter, !collectionIDs.contains(id) {
            return .all
        }
        if case .remote(let id) = filter, let sourceIDs, !sourceIDs.contains(id) {
            return .all
        }
        return filter
    }
}

extension ReadingStatus {
    var name: String {
        switch self {
        case .reading: String(localized: "在读")
        case .want: String(localized: "想读")
        case .finished: String(localized: "读过")
        case .paused: String(localized: "搁置")
        case .dropped: String(localized: "弃读")
        }
    }

    var symbol: String {
        switch self {
        case .reading: "book"
        case .want: "bookmark"
        case .finished: "checkmark.circle"
        case .paused: "pause.circle"
        case .dropped: "xmark.circle"
        }
    }

    /// The order 书 lists them in.
    static let shelfOrder: [ReadingStatus] = [.reading, .want, .finished, .paused, .dropped]
}

extension BookSummary {
    var author: String? { authors.first }

    /// "42%", just started still reads as started.
    var percent: String { "\(max(1, Int((progress * 100).rounded())))%" }

    /// The line under a cover: how far, or where it stands.
    var shelfNote: String {
        // Synced from another device without its file.
        if !available { return String(localized: "在别的设备上") }
        return switch status {
        case .finished: String(localized: "读完")
        case .want: String(localized: "想读")
        case .reading: progress > 0 ? percent : String(localized: "刚开始")
        case .paused: String(localized: "搁置")
        case .dropped: String(localized: "弃读")
        }
    }

    /// 还剩 4 小时 20 分 · 还没读 · 读完了
    var remaining: String {
        if !available { return String(localized: "在别的设备上") }
        let audio = format == .audio
        switch status {
        case .finished: return audio ? String(localized: "已听完") : String(localized: "已读完")
        case .want where progress == 0: return audio ? String(localized: "未开始") : String(localized: "未开始")
        default:
            let minutes = max(1, Int((Double(audio ? listenMinutes : readMinutes) * (1 - progress)).rounded()))
            let h = minutes / 60, m = minutes % 60
            if h == 0 { return String(localized: "还剩 \(m) 分") }
            return m == 0 ? String(localized: "还剩 \(h) 小时") : String(localized: "还剩 \(h) 小时 \(m) 分")
        }
    }
}

/// The icon in front of a collection: the one the user picked, or the default book icon.
enum CollectionIcon {
    static let fallback = "books.vertical"

    static func symbol(for collection: BookCollection) -> String {
        collection.icon ?? fallback
    }

    /// 换图标: explicit icon choices offered in the picker.
    static let choices: [(symbol: String, name: String)] = [
        (fallback, String(localized: "书")),
        ("moon", String(localized: "睡前")),
        ("headphones", String(localized: "听")),
        ("sparkle", String(localized: "科幻")),
        ("globe", String(localized: "外文")),
        ("cup.and.saucer", String(localized: "闲读")),
        ("key", String(localized: "推理")),
        ("quote.opening", String(localized: "诗词")),
        ("sun.max", String(localized: "孩子")),
        ("arrow.trianglehead.2.clockwise", String(localized: "重读")),
        ("heart", String(localized: "最爱")),
        ("clock", String(localized: "历史")),
        ("eye", String(localized: "科普")),
        ("pencil", String(localized: "写作")),
    ]
}

/// 换图标 in a collection's menu: one of `CollectionIcon.choices`, or back to the one its name brings.
struct CollectionIconMenu: View {
    let collection: BookCollection
    let library: Library

    var body: some View {
        Menu {
            ForEach(CollectionIcon.choices, id: \.symbol) { c in
                Button { library.setCollectionIcon(collection.id, c.symbol) } label: {
                    Label(c.name, systemImage: c.symbol)
                }
            }
            Divider()
            Button("按名称自动匹配") { library.setCollectionIcon(collection.id, nil) }
        } label: {
            Label("换图标", systemImage: CollectionIcon.symbol(for: collection))
        }
    }
}

/// Finds names by what was typed: the characters themselves, their pinyin, or the first
/// letters of it ("kh" finds 科幻, "kehuan" and "keh" too).
struct NameMatcher {
    let query: String

    init(_ query: String) {
        self.query = query.lowercased().filter { !$0.isWhitespace }
    }

    var isEmpty: Bool { query.isEmpty }

    /// The matched characters of `name`, or nil when it doesn't match.
    func match(_ name: String) -> Range<Int>? {
        let chars = Array(name.lowercased())
        if let r = chars.firstRange(of: Array(query)) { return r }
        let syllables = chars.map(Self.pinyin)
        for start in syllables.indices {
            if let end = consume(Substring(query), syllables, from: start) {
                return start..<end
            }
        }
        return nil
    }

    /// The name with the matched characters in `color`.
    func highlighted(_ name: String, color: Color) -> AttributedString {
        var text = AttributedString(name)
        guard let r = match(name) else { return text }
        let chars = text.characters
        let lower = chars.index(chars.startIndex, offsetBy: r.lowerBound)
        let upper = chars.index(chars.startIndex, offsetBy: r.upperBound)
        text[lower..<upper].foregroundColor = color
        return text
    }

    /// Eats the query syllable by syllable: each one wholly or by its first letters.
    /// Returns where the match ends.
    private func consume(_ q: Substring, _ syllables: [String], from i: Int) -> Int? {
        if q.isEmpty { return i }
        guard i < syllables.count else { return nil }
        let s = syllables[i]
        guard let first = s.first, q.first == first else { return nil }
        var k = min(s.count, q.count)
        while k > 0 {
            if q.hasPrefix(s.prefix(k)), let end = consume(q.dropFirst(k), syllables, from: i + 1) {
                return end
            }
            k -= 1
        }
        return nil
    }

    private static var cache: [Character: String] = [:]

    private static func pinyin(_ c: Character) -> String {
        if let hit = cache[c] { return hit }
        let latin = String(c).applyingTransform(.mandarinToLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)?
            .lowercased()
            .filter(\.isLetter) ?? ""
        let out = latin.isEmpty ? String(c) : latin
        cache[c] = out
        return out
    }
}

/// A thin progress bar in the tint.
struct ProgressLine: View {
    let value: Double
    var height: CGFloat = 3

    var body: some View {
        Capsule()
            .fill(YYColor.inset)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Capsule().fill(YYTint.standard.fill).frame(width: g.size.width * min(1, max(0, value)))
                }
            }
            .accessibilityHidden(true)
    }
}

extension View {
    /// Layers of a shadow from the tokens without nested `AnyView` type-erasure.
    func yyShadow(_ layers: [YYShadowLayer]) -> some View {
        modifier(YYShadowModifier(layers: layers))
    }
}

private struct YYShadowModifier: ViewModifier {
    let layers: [YYShadowLayer]

    func body(content: Content) -> some View {
        if layers.count == 1 {
            apply(content, layers[0])
        } else if layers.count == 2 {
            apply(apply(content, layers[0]), layers[1])
        } else {
            layers.reduce(AnyView(content)) { view, layer in
                AnyView(apply(view, layer))
            }
        }
    }

    @ViewBuilder
    private func apply<V: View>(_ view: V, _ layer: YYShadowLayer) -> some View {
        if layer.blur == 0 && layer.spread > 0 {
            view.overlay(RoundedRectangle(cornerRadius: YYRadius.block).strokeBorder(Color(yy: layer.color), lineWidth: layer.spread))
        } else {
            view.shadow(color: Color(yy: layer.color), radius: layer.blur / 2, x: layer.x, y: layer.y)
        }
    }
}

/// An icon and text a little closer than the system's label.
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

extension Library {
    private static let trailingMinutesRegex = #/ \d+ (?:分|min)$/#

    /// 有声: an 有声书 of its own, or a narrator's recording laid against this book.
    func hasAudio(_ book: BookSummary) -> Bool { book.format == .audio || audiobooks.audiobook(for: book.id) != nil }

    /// Under the cover: `有声 · 6 小时` until it's opened, then `有声 · 42%`.
    func shelfNote(_ book: BookSummary) -> String {
        if book.available, book.format == .audio {
            if book.status == .finished { return String(localized: "有声 · 听完") }
            return String(localized: "有声 · ") + (book.progress > 0 ? book.percent : Audiobook.length(Double(book.listenMinutes) * 60).replacing(Self.trailingMinutesRegex, with: ""))
        }
        guard book.available, let a = audiobooks.audiobook(for: book.id) else { return book.shelfNote }
        if book.status == .finished { return String(localized: "有声 · 听完") }
        return String(localized: "有声 · ") + (book.progress > 0 ? book.percent : Audiobook.length(a.total).replacing(Self.trailingMinutesRegex, with: ""))
    }
}

/// The headphones on a cover with a recording.
struct AudioBadge: View {
    var body: some View {
        Image(systemName: "headphones")
            .font(.yy(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Color(red: 16 / 255, green: 18 / 255, blue: 20 / 255).opacity(0.72), in: .circle)
            .padding(5)
            .accessibilityHidden(true)
    }
}

/// Clean color-coded status pill displayed beneath the title on shelf cards (keeps book cover artwork unobstructed).
struct ShelfStatusPill: View {
    let status: ReadingStatus
    let text: String
    var tint: YYTint = .standard
    var fontSize: CGFloat = 10

    var body: some View {
        let tone = status.shelfTone(tint: tint)
        HStack(spacing: 3.5) {
            if status == .finished {
                Image(systemName: "checkmark")
                    .font(.yy(size: max(8, fontSize - 1.5), weight: .bold))
                    .foregroundStyle(tone)
            } else {
                Circle()
                    .fill(tone)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.yy(size: fontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tone)
                .lineLimit(1)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(tone.opacity(0.32), lineWidth: 0.75))
    }
}

extension ReadingStatus {
    /// Subtle cover dimming for paused/dropped books so shelf state shifts are immediately visible without stickers on covers.
    var shelfCoverOpacity: Double {
        switch self {
        case .paused: 0.74
        case .dropped: 0.56
        case .reading, .want, .finished: 1.0
        }
    }

    func shelfTone(tint: YYTint) -> Color {
        switch self {
        case .finished: YYColor.ok
        case .want: Color(red: 43 / 255, green: 108 / 255, blue: 196 / 255)
        case .paused: Color(red: 183 / 255, green: 110 / 255, blue: 18 / 255)
        case .dropped: Color(red: 181 / 255, green: 72 / 255, blue: 62 / 255)
        case .reading: tint.accent
        }
    }
}
