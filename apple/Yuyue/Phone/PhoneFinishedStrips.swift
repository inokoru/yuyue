import SwiftUI
import YuyueCore

#if os(iOS)
/// 读过 on the phone: a row a year, a book a tall narrow strip — a slice down the middle of its
/// cover blurred into a field of colour, the title written down it, the day it was finished on top.
/// Touching one opens the book; holding it, the same menu as a card's.
struct PhoneFinishedStrips: View {
    let books: [BookSummary]
    let library: Library
    let show: (String) -> Void
    let read: (BookSummary) -> Void
    let pick: (BookSummary) -> Void
    let delete: (BookSummary) -> Void

    /// The year a book was finished in; one it doesn't know, the last time it was opened.
    private static func year(_ b: BookSummary) -> Int {
        Calendar.current.component(.year, from: Notes.date(b.finishedAt ?? b.openedAt ?? b.addedAt))
    }

    private var years: [(year: Int, books: [BookSummary])] {
        var order: [Int] = []
        var by: [Int: [BookSummary]] = [:]
        for b in books {
            let y = Self.year(b)
            if by[y] == nil { order.append(y) }
            by[y, default: []].append(b)
        }
        return order.sorted(by: >).map { ($0, by[$0] ?? []) }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(years, id: \.year) { group in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: String(group.year))
                        .font(YYUI.serif(19, .medium))
                        .foregroundStyle(YYColor.t1)
                    Text(String(localized: "\(group.books.count) 本"))
                        .font(.footnote)
                        .foregroundStyle(YYColor.t3)
                    Spacer()
                    let minutes = group.books.reduce(0) { $0 + $1.readMinutes + $1.listenMinutes }
                    if minutes > 0 {
                        Text(String(localized: "约 \(BookSummary.hours(minutes))"))
                            .font(.footnote)
                            .foregroundStyle(YYColor.t3)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 10)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 5) {
                        ForEach(group.books) { book in
                            Button { show(book.id) } label: { FinishedStrip(book: book) }
                                .buttonStyle(YYPressStyle(scale: 0.97))
                                .contextMenu {
                                    Button(String(localized: "翻开"), systemImage: "book") { read(book) }
                                    Divider()
                                    StatusMenuItems(book: book, library: library, pickCollection: { pick(book) }, delete: { delete(book) })
                                }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollClipDisabled()
            }
        }
        .animation(YYMotion.layout, value: books.map(\.id))
    }
}
#endif

/// One book on 读过 — and, narrower, a book on 在读 that isn't the one open, or on 书脊排列.
struct FinishedStrip: View {
    let book: BookSummary
    static let size = CGSize(width: 44, height: 232)
    private let size: CGSize
    /// On top: the day it was finished (读过), or how far (在读).
    private let note: String?
    @State private var image: CGImage?
    @State private var tone: CoverTones.Tone?
    @AppStorage(EInk.key) private var eink = false
    @AppStorage(EInk.grayscaleKey) private var einkGray = true

    private nonisolated final class StripEntry: @unchecked Sendable {
        let blurred: CGImage
        let tone: CoverTones.Tone?
        init(blurred: CGImage, tone: CoverTones.Tone?) {
            self.blurred = blurred
            self.tone = tone
        }
    }

    nonisolated(unsafe) private static let stripCache: NSCache<NSString, StripEntry> = {
        let c = NSCache<NSString, StripEntry>()
        c.countLimit = 200
        return c
    }()

    init(book: BookSummary, size: CGSize = FinishedStrip.size, note: String? = nil) {
        self.book = book
        self.size = size
        self.note = note ?? book.finishedAt.map { Notes.date($0).formatted(.dateTime.month(.defaultDigits).day()).replacingOccurrences(of: "/", with: ".") }
        if let path = book.coverPath, let hit = Self.stripCache.object(forKey: path as NSString) {
            _image = State(initialValue: hit.blurred)
            _tone = State(initialValue: hit.tone)
        }
    }

    private static let stone = Color.yyDynamic(light: YYRGBA(235, 230, 221), dark: YYRGBA(58, 53, 47))
    private static let stoneDeep = Color.yyDynamic(light: YYRGBA(214, 206, 193), dark: YYRGBA(40, 36, 32))
    private static let darkInk = Color(red: 40 / 255, green: 32 / 255, blue: 24 / 255).opacity(0.82)

    /// Light words on a dark cover, dark ones on a light cover or none.
    private var lightInk: Bool {
        guard image != nil, let t = tone else { return false }
        return t.luminance < 0.62
    }

    private var ink: Color { image == nil ? YYColor.t1 : (lightInk ? .white.opacity(0.92) : Self.darkInk) }

    var body: some View {
        let cachedEntry = book.coverPath.flatMap { Self.stripCache.object(forKey: $0 as NSString) }
        let shownImage = image ?? cachedEntry?.blurred
        let shownTone = tone ?? cachedEntry?.tone
        let isLightInk = shownImage != nil && (shownTone?.luminance ?? 1.0) < 0.62
        let shownInk: Color = shownImage == nil ? YYColor.t1 : (isLightInk ? .white.opacity(0.92) : Self.darkInk)
        ZStack(alignment: .top) {
            field(shownImage)
            VStack(spacing: 10) {
                if let note {
                    Text(verbatim: note)
                        .font(YYUI.serif(10))
                        .opacity(0.75)
                }
                title
            }
            .foregroundStyle(shownInk)
            .shadow(color: isLightInk ? .black.opacity(0.25) : .white.opacity(shownImage == nil ? 0 : 0.3), radius: 2)
            .padding(.top, 12)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.black.opacity(0.06), lineWidth: 0.5))
        .grayscale(eink && einkGray ? 1 : 0)
        .contentShape(.rect(cornerRadius: 9))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.title)
        .task(id: book.coverPath) {
            guard let path = book.coverPath else { return }
            if let hit = Self.stripCache.object(forKey: path as NSString) {
                if image == nil { image = hit.blurred }
                if tone == nil { tone = hit.tone }
                if let t = hit.tone { CoverTones.shared.set(t, for: book.id) }
                return
            }
            guard let cg = await Thumbnail.load(path, maxPixels: 96) else { return }
            let entry = await Self.prepareStrip(cg)
            guard !Task.isCancelled else { return }
            Self.stripCache.setObject(entry, forKey: path as NSString)
            withAnimation(YYMotion.standard) {
                image = entry.blurred
                tone = entry.tone
            }
            if let t = entry.tone {
                CoverTones.shared.set(t, for: book.id)
            }
        }
    }

    /// Pre-downscales the cover into a soft blurred 24×40 strip off-main so scrolling spines never
    /// run 20–50 live GPU `.blur(radius: 9)` passes per frame.
    @concurrent nonisolated private static func prepareStrip(_ cg: CGImage) async -> StripEntry {
        let tone = CoverTones.measure(cg)
        // Two-pass small downsample + upsample yields an identical smooth wash with zero runtime GPU blur.
        let tinyW = 6, tinyH = 14
        let outW = 24, outH = 56
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let blurred: CGImage = {
            guard let c1 = CGContext(data: nil, width: tinyW, height: tinyH, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: bitmapInfo) else { return cg }
            c1.interpolationQuality = .high
            // Zoom slightly into the middle (matching previous scaleEffect(1.25)).
            let srcW = CGFloat(cg.width), srcH = CGFloat(cg.height)
            let cropRect = CGRect(x: srcW * 0.1, y: srcH * 0.1, width: srcW * 0.8, height: srcH * 0.8)
            let cropped = cg.cropping(to: cropRect) ?? cg
            c1.draw(cropped, in: CGRect(x: 0, y: 0, width: tinyW, height: tinyH))
            guard let tiny = c1.makeImage(),
                  let c2 = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: bitmapInfo) else { return cg }
            c2.interpolationQuality = .high
            c2.draw(tiny, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            return c2.makeImage() ?? cg
        }()
        return StripEntry(blurred: blurred, tone: tone)
    }

    /// The cover's middle, pre-blurred into colour; warm stone when there's no cover.
    @ViewBuilder private func field(_ shownImage: CGImage?) -> some View {
        if let shownImage {
            Image(decorative: shownImage, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
        } else {
            LinearGradient(colors: [Self.stone, Self.stoneDeep], startPoint: .top, endPoint: .bottom)
        }
    }

    /// Down the strip: Chinese and Japanese a character under the next; other titles turned on their side.
    @ViewBuilder private var title: some View {
        let t = book.title.trimmingCharacters(in: .whitespaces)
        if t.unicodeScalars.contains(where: { (0x3000...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }) {
            let chars = Array(t.filter { $0 != " " })
            // As many as fit down the strip (10 on 读过's), the last turned into ︙.
            let fit = Int((size.height - 52) / 17.5)
            let shown = chars.count > fit ? Array(chars.prefix(fit - 1)) + ["︙"] : chars
            VStack(spacing: 4) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, c in
                    Text(String(c)).font(YYUI.serif(13.5))
                }
            }
        } else {
            Text(t)
                .font(YYUI.serif(13))
                .tracking(0.5)
                .lineLimit(1)
                .frame(width: size.height - 52, alignment: .leading)
                .rotationEffect(.degrees(90))
                .frame(width: size.width, height: size.height - 52)
        }
    }

    @concurrent nonisolated private static func measureTone(_ image: CGImage) async -> CoverTones.Tone? {
        CoverTones.measure(image)
    }
}
