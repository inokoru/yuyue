#if os(macOS)
import AppKit
import SwiftUI

/// 点词: under the word, its headword and sound, the short meaning, the
/// phrase it was met in, then 系统词典 · 本书出现 N 次, 更多释义 and 加入生词本.
struct WordCard: View {
    let model: any WordCardHost
    let lookup: WordLookup
    let readerHeight: CGFloat
    /// 完整释义 of an MDict entry, open under the short meaning.
    @AppStorage(ForeignPrefs.definitionTallKey) private var definitionTall = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(lookup.definition?.headword ?? lookup.word)
                        .font(.custom("Georgia", size: 21).weight(.bold))
                        .foregroundStyle(YYColor.t1)
                        .lineLimit(2)
                        .layoutPriority(1)
                    if let phonetic = lookup.definition?.phonetic {
                        Text(phonetic).font(.yy(size: 11.5)).foregroundStyle(YYColor.t2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if model.fullDefinitionShown, lookup.html != nil {
                    Button {
                        withAnimation(YYMotion.quick) { definitionTall.toggle() }
                    } label: {
                        Image(systemName: definitionTall ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.yy(size: 11, weight: .medium)).foregroundStyle(YYColor.t2)
                            .frame(width: 28, height: 28).background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(definitionTall ? String(localized: "恢复适中高度") : String(localized: "展开更高释义"))
                    .accessibilityLabel(definitionTall ? Text("恢复适中高度") : Text("展开更高释义"))
                }
                if ShadowingFeature.enabled {
                    Button {
                        let info = ShadowingWordInfo(
                            phonetic: lookup.definition?.phonetic,
                            meaning: lookup.definition?.line ?? lookup.definition?.meaning ?? lookup.gloss
                        )
                        let word = lookup.definition?.headword ?? lookup.word
                        let ctx = lookup.context
                        let sec = lookup.section
                        let lang = lookup.lang
                        model.closeLookup()
                        model.openSelectionShadowing(word, contextSentence: ctx, initialWordInfo: info, forceWord: true, section: sec, language: lang)
                    } label: {
                        Image(systemName: "waveform.and.mic").font(.yy(size: 11.5, weight: .medium)).foregroundStyle(YYColor.t1)
                            .frame(width: 28, height: 28).background(YYColor.inset, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "跟读这个词"))
                }
                Button { model.say(lookup.word, language: lookup.lang) } label: {
                    Image(systemName: "headphones").font(.yy(size: 12, weight: .medium)).foregroundStyle(YYColor.t1)
                        .frame(width: 28, height: 28).background(YYColor.inset, in: .circle)
                }
                .buttonStyle(.plain)
                .help("再读一遍")
            }
            if model.fullDefinitionShown, let html = lookup.html {
                DictEntryView(html: html, maxHeight: ForeignPrefs.definitionHeight(tall: definitionTall, in: readerHeight, isPhone: false))
                    .id(lookup.id)
                    .padding(.top, 8)
            } else {
                meaning.padding(.top, 6)
            }
            if let phrase {
                (Text(phrase).font(.custom("Georgia", size: 11.5)).italic().foregroundStyle(YYColor.t1))
                    .lineLimit(2)
                    .padding(.top, 4)
            }
            Divider().overlay(YYColor.line).padding(.top, 12)
            HStack(spacing: 6) {
                // The buttons keep their words; a long source gives way (it cut 加入生词本 short).
                Text(source).font(.yy(size: 10.5).monospacedDigit()).foregroundStyle(YYColor.t3).lineLimit(1)
                Spacer(minLength: 4)
                Button(lookup.html == nil ? String(localized: "更多释义") : model.fullDefinitionShown ? String(localized: "收起释义") : String(localized: "完整释义")) { more() }
                    .buttonStyle(CardButton(filled: false))
                    .fixedSize()
                Button { model.keep(!lookup.kept) } label: {
                    Label(lookup.kept ? String(localized: "在生词本里") : String(localized: "加入生词本"), systemImage: lookup.kept ? "checkmark" : "plus")
                }
                .buttonStyle(CardButton(filled: !lookup.kept))
                .fixedSize()
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
        // A little wider than `.dict` (310): 本书只出现这一次 and both buttons on one line.
        .frame(width: 350)
        .yyFloatCard(.rect(cornerRadius: 14), shadow: ForeignCardShadow.layers)
    }

    @ViewBuilder private var meaning: some View {
        if let d = lookup.definition {
            (Text(d.partOfSpeech.map { $0 + " " } ?? "").font(.custom("Georgia", size: 13)).italic().foregroundStyle(YYColor.t3)
                + Text(d.meaning).font(.yy(size: 13)).foregroundStyle(YYColor.t1))
                .fixedSize(horizontal: false, vertical: true)
        } else if let gloss = lookup.gloss {
            Text(gloss).font(.yy(size: 13)).foregroundStyle(YYColor.t1)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("系统词典里没有这个词。可以在“词典”App 的设置里打开英汉词典。")
                .font(.yy(size: 12)).foregroundStyle(YYColor.t2).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A few words either side of it in the sentence: "in possession of a good fortune".
    private var phrase: String? {
        let words = lookup.context.split(separator: " ", omittingEmptySubsequences: true)
        guard let i = words.firstIndex(where: { $0.lowercased().contains(lookup.word.lowercased()) }) else { return nil }
        let from = max(0, i - 4), to = min(words.count - 1, i + 1)
        let core = words[from ... to].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:“”\"'‘’"))
        return (from > 0 ? "…" : "") + core + (to < words.count - 1 ? "…" : "")
    }

    private var source: String {
        let from = lookup.dictionary ?? (lookup.definition != nil ? String(localized: "系统词典") : lookup.gloss != nil ? String(localized: "系统翻译") : String(localized: "词典"))
        guard let n = lookup.count, n > 0 else { return from }
        return n == 1
            ? String(localized: "\(from) · 本书只出现这一次")
            : String(localized: "\(from) · 本书出现 \(n) 次").replacingOccurrences(of: String(n), with: n.formatted())
    }

    /// The whole entry, in the system's own look-up window.
    private func more() {
        if lookup.html != nil {
            withAnimation(.snappy(duration: 0.2)) { model.fullDefinitionShown.toggle() }
            return
        }
        let word = lookup.definition?.headword ?? lookup.word
        if let url = URL(string: "dict://" + (word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word)) {
            NSWorkspace.shared.open(url)
        }
    }
}

/// 双击一句: the sentence and its translation, under where it was clicked.
struct SentenceCard: View {
    var model: (any WordCardHost)? = nil
    let item: SentenceTranslation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .font(.custom("Georgia", size: 12.5)).foregroundStyle(YYColor.t2)
                .lineSpacing(3).lineLimit(4)
            if let t = item.translated {
                Text(t).font(.yy(size: 13.5)).foregroundStyle(YYColor.t1).lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let failed = item.failed {
                Label(failed, systemImage: "exclamationmark.circle")
                    .font(.yy(size: 11.5)).foregroundStyle(YYColor.danger)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译…").font(.yy(size: 11.5)).foregroundStyle(YYColor.t3)
                }
            }
            Divider().overlay(YYColor.line).padding(.top, 2)
            HStack {
                Text(item.engineName ?? String(localized: "多引擎翻译")).font(.yy(size: 10.5)).foregroundStyle(YYColor.t3)
                Spacer()
                if let t = item.translated {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(t, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(YYColor.t2)
                            .frame(width: 26, height: 24)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "复制译文"))
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(width: 360, alignment: .leading)
        .yyFloatCard(.rect(cornerRadius: 14), shadow: ForeignCardShadow.layers)
    }
}

/// The small buttons at the foot of a card (`细笔清框`, `9pt` continuous radius).
struct CardButton: ButtonStyle {
    let filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        CardButtonBody(configuration: configuration, filled: filled)
    }
}

private struct CardButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let filled: Bool
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance.tint") private var tintID = YYTint.byDefault.id

    var body: some View {
        let tint = YYButtonPalette.tint(for: tintID)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let lift = filled
            ? YYPillLift.primary(tint: tint, scheme: scheme, hover: false, pressed: configuration.isPressed)
            : YYPillLift.secondary(scheme: scheme, onPaper: false, hover: false, pressed: configuration.isPressed)
        configuration.label
            .labelStyle(CardLabel())
            .font(.yy(size: 11, weight: .semibold))
            .foregroundStyle(filled ? YYPillLift.primaryInk(tint: tint, scheme: scheme) : YYColor.t1)
            .padding(.horizontal, 9).frame(height: 24)
            .background { YYShapeLift(shape: shape, lift: lift) }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !YYMotion.reduce ? 0.97 : 1)
            .animation(configuration.isPressed ? YYMotion.press : YYMotion.quick, value: configuration.isPressed)
    }
}

private struct CardLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.yy(size: 9.5, weight: .bold))
            configuration.title
        }
    }
}

enum ForeignCardShadow {
    static let layers = [YYShadowLayer(x: 0, y: 10, blur: 30, spread: 0, color: YYRGBA(0, 0, 0, 0.14)),
                         YYShadowLayer(x: 0, y: 1, blur: 3, spread: 0, color: YYRGBA(0, 0, 0, 0.08))]
}

/// Puts a card under `rect` (above it when there is no room below), its left edge near the
/// rect's, clamped inside the viewport so it never clips past the window edges.
struct Beneath: ViewModifier {
    nonisolated struct Placement: Equatable {
        let origin: CGPoint
        let scaleAnchor: UnitPoint
    }

    let rect: CGRect
    let size: CGSize
    let insets: EdgeInsets
    @State private var card = CGSize(width: 330, height: 150)
    @State private var shown = false

    init(rect: CGRect, in size: CGSize, insets: EdgeInsets = .init()) {
        self.rect = rect
        self.size = size
        self.insets = insets
    }

    nonisolated static func place(rect: CGRect, card: CGSize, in size: CGSize, insets: EdgeInsets = .init()) -> Placement {
        let gap: CGFloat = 10
        let margin: CGFloat = 12

        let minX = insets.leading + margin
        let maxX = size.width - insets.trailing - card.width - margin
        let x: CGFloat
        if maxX >= minX {
            x = min(max(rect.minX - 30, minX), maxX)
        } else {
            let available = size.width - insets.leading - insets.trailing
            let centered = insets.leading + (available - card.width) / 2
            x = min(max(0, centered), max(0, size.width - card.width))
        }

        let minY = insets.top + margin
        let bottomEdge = size.height - insets.bottom - margin
        let maxY = bottomEdge - card.height
        let belowY = rect.maxY + gap
        let aboveY = rect.minY - card.height - gap

        let y: CGFloat
        let anchorY: CGFloat
        if maxY < minY {
            let available = size.height - insets.top - insets.bottom
            let centered = insets.top + (available - card.height) / 2
            y = min(max(0, centered), max(0, size.height - card.height))
            anchorY = 0.5
        } else if belowY >= minY && belowY <= maxY {
            y = belowY
            anchorY = 0
        } else if aboveY >= minY && aboveY <= maxY {
            y = aboveY
            anchorY = 1
        } else if belowY < minY {
            y = minY
            anchorY = 0.5
        } else if aboveY > maxY {
            y = maxY
            anchorY = 0.5
        } else {
            let spaceAbove = max(0, rect.minY - minY)
            let spaceBelow = max(0, bottomEdge - rect.maxY)
            y = spaceBelow >= spaceAbove ? maxY : minY
            anchorY = 0.5
        }

        let cornerInset = min(22, card.width / 2)
        let tip = min(max(rect.midX - x, cornerInset), card.width - cornerInset)
        let anchorX = card.width > 0 ? min(max(tip / card.width, 0), 1) : 0.5
        return Placement(origin: CGPoint(x: x, y: y), scaleAnchor: UnitPoint(x: anchorX, y: anchorY))
    }

    func body(content: Content) -> some View {
        let p = Self.place(rect: rect, card: card, in: size, insets: insets)
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { card = $0 }
            .scaleEffect(shown || YYMotion.reduce ? 1 : 0.92, anchor: p.scaleAnchor)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(YYMotion.standard) { shown = true } }
            .offset(x: p.origin.x, y: p.origin.y)
    }
}
#endif
