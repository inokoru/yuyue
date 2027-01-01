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

    /// Monotonic high-water mark so revisiting earlier pages doesn't wipe visible shelf/record progress.
    var displayedProgress: Double { max(progress, furthestProgress) }

    /// "42%", just started still reads as started.
    var percent: String { "\(max(1, Int((displayedProgress * 100).rounded())))%" }

    /// The line under a cover: how far, or where it stands.
    var shelfNote: String {
        // Synced from another device without its file.
        if !available { return String(localized: "在别的设备上") }
        return switch status {
        case .finished: String(localized: "读完")
        case .want: String(localized: "想读")
        case .reading: displayedProgress > 0 ? percent : String(localized: "刚开始")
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
        case .want where displayedProgress == 0: return audio ? String(localized: "未开始") : String(localized: "未开始")
        default:
            let minutes = max(1, Int((Double(audio ? listenMinutes : readMinutes) * (1 - displayedProgress)).rounded()))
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

    func theatreReadyCount(_ book: BookSummary) -> Int {
        theatreReadyCounts[book.id] ?? 0
    }

    func theatreBusyProgress(_ book: BookSummary) -> Double? {
        let worker = TheatreWorker.shared
        for (key, state) in worker.jobStates where key.hasPrefix("\(book.id):") {
            switch state {
            case .scripting(let part, let total):
                return max(0.08, min(0.24, Double(max(1, part)) / Double(max(1, total)) * 0.24))
            case .rendering(let done, let total, _):
                return max(0.24, min(0.96, 0.24 + Double(done) / Double(max(1, total)) * 0.72))
            case .retaking:
                return 0.80
            case .idle, .failed:
                continue
            }
        }
        return nil
    }

    func hasTheatre(_ book: BookSummary) -> Bool {
        theatreReadyCount(book) > 0 || theatreBusyProgress(book) != nil
    }

    /// 有声: an 有声书 of its own, a narrator's recording, or generated/generating 声剧.
    func hasAudio(_ book: BookSummary) -> Bool {
        book.format == .audio || audiobooks.audiobook(for: book.id) != nil || hasTheatre(book)
    }

    /// Under the cover: `有声 · 6 小时` until it's opened, then `有声 · 42%`, or `声剧 · 已生成 N 章`.
    func shelfNote(_ book: BookSummary) -> String {
        if book.available, book.format == .audio {
            if book.status == .finished { return String(localized: "有声 · 听完") }
            return String(localized: "有声 · ") + (book.displayedProgress > 0 ? book.percent : Audiobook.length(Double(book.listenMinutes) * 60).replacing(Self.trailingMinutesRegex, with: ""))
        }
        if book.available, let a = audiobooks.audiobook(for: book.id) {
            if book.status == .finished { return String(localized: "有声 · 听完") }
            return String(localized: "有声 · ") + (book.displayedProgress > 0 ? book.percent : Audiobook.length(a.total).replacing(Self.trailingMinutesRegex, with: ""))
        }
        if book.available {
            if theatreBusyProgress(book) != nil {
                return String(localized: "声剧 · 生成中")
            }
            let ready = theatreReadyCount(book)
            if ready > 0 {
                return String(localized: "声剧 · 已生成 \(ready) 章")
            }
        }
        return book.shelfNote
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

/// Borderless editorial status line beneath shelf titles (素签微标):
/// hairline progress bar for active reading, low-chroma micro-glyph + ink text for other states.
struct ShelfStatusTag: View {
    let status: ReadingStatus
    let text: String
    var progress: Double = 0
    var tint: YYTint = .standard
    var fontSize: CGFloat = 10.5
    @AppStorage(EInk.key) private var eink = false

    var body: some View {
        let textColor = status.shelfTextColor(eink: eink)
        let glyphColor = status.shelfGlyphColor(tint: tint, eink: eink)
        let weight: SwiftUI.Font.Weight = switch status {
        case .finished, .paused: .medium
        case .reading, .want, .dropped: .regular
        }

        HStack(spacing: 4) {
            leadingMark(color: glyphColor)
            Text(text)
                .font(.yy(size: fontSize, weight: weight))
                .monospacedDigit()
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func leadingMark(color: Color) -> some View {
        switch status {
        case .reading:
            if progress > 0 {
                let clamped = CGFloat(min(1, max(0, progress)))
                let trackWidth: CGFloat = fontSize >= 12 ? 24 : 22
                let trackHeight: CGFloat = 2.5
                Capsule()
                    .fill(YYColor.line)
                    .frame(width: trackWidth, height: trackHeight)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(color)
                            .frame(width: max(trackHeight, trackWidth * clamped), height: trackHeight)
                    }
                    .accessibilityHidden(true)
            }
        case .finished:
            Image(systemName: "checkmark")
                .font(.yy(size: max(8.5, fontSize - 1), weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        case .want:
            let d = max(7, fontSize * 0.72)
            Circle()
                .strokeBorder(color, lineWidth: 1.35)
                .frame(width: d, height: d)
                .accessibilityHidden(true)
        case .paused:
            let h = max(7, fontSize * 0.72)
            HStack(spacing: 1.8) {
                Capsule().fill(color).frame(width: 1.8, height: h)
                Capsule().fill(color).frame(width: 1.8, height: h)
            }
            .accessibilityHidden(true)
        case .dropped:
            let d = max(8.5, fontSize * 0.88)
            ZStack {
                Circle()
                    .strokeBorder(color, lineWidth: 1.25)
                Rectangle()
                    .fill(color)
                    .frame(width: d * 0.72, height: 1.2)
                    .rotationEffect(.degrees(-45))
            }
            .frame(width: d, height: d)
            .accessibilityHidden(true)
        }
    }
}

extension ReadingStatus {
    /// Subtle cover dimming for paused/dropped books so shelf state shifts read quietly without stickers on covers.
    func shelfCoverOpacity(eink: Bool = false) -> Double {
        switch self {
        case .paused: eink ? 0.80 : 0.86
        case .dropped: eink ? 0.60 : 0.68
        case .reading, .want, .finished: 1.0
        }
    }

    /// Gentle cover desaturation paired with `shelfCoverOpacity` for paused/dropped books.
    var shelfCoverSaturation: Double {
        switch self {
        case .paused: 0.72
        case .dropped: 0.26
        case .reading, .want, .finished: 1.0
        }
    }

    private static let finishedInk = Color.yyDynamic(light: YYRGBA(61, 122, 90), dark: YYRGBA(107, 179, 139))
    private static let wantInk = Color.yyDynamic(light: YYRGBA(90, 112, 132), dark: YYRGBA(142, 164, 184))
    private static let pausedInk = Color.yyDynamic(light: YYRGBA(158, 111, 52), dark: YYRGBA(207, 160, 94))
    private static let droppedInk = Color.yyDynamic(light: YYRGBA(155, 149, 142), dark: YYRGBA(120, 116, 111))

    func shelfGlyphColor(tint: YYTint, eink: Bool = false) -> Color {
        if eink {
            switch self {
            case .reading, .finished, .paused: return YYColor.t2
            case .want, .dropped: return YYColor.t3
            }
        }
        switch self {
        case .reading: return tint.accent
        case .finished: return Self.finishedInk
        case .want: return Self.wantInk
        case .paused: return Self.pausedInk
        case .dropped: return Self.droppedInk
        }
    }

    func shelfTextColor(eink: Bool = false) -> Color {
        if eink {
            switch self {
            case .finished, .paused: return YYColor.t2
            case .reading, .want, .dropped: return YYColor.t3
            }
        }
        switch self {
        case .finished: return Self.finishedInk
        case .paused: return Self.pausedInk
        case .dropped: return Self.droppedInk
        case .reading, .want: return YYColor.t3
        }
    }
}
